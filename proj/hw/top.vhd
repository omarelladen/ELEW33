-- Acelerador de PDI (Avalon-MM Slave) + Escrita Direta em BlockRAM + Saida VGA
-- Compativel com a entidade VGA_USER_0 (top) da placa DE2
--
-- Fluxo de operacao:
--   1) Nios II configura modo, threshold/shift, kernel 3x3 e dimensoes da imagem
--      processada (W_proc x H_proc, max 330x330) em add="00" (offset 0).
--      Ao gravar as dimensoes (ID 0x04 ou 0x05), o ponteiro de escrita da BlockRAM
--      (s_addr_cnt) e zerado automaticamente.
--   2) Para cada janela 3x3 recebida via TCP, o Nios II escreve as 3 linhas:
--        add="01" (offset  4): p00, p01, p02
--        add="10" (offset  8): p10, p11, p12
--        add="11" (offset 12): p20, p21, p22  --> dispara escrita automatica na BRAM!
--   3) No ciclo seguinte a escrita de add="11", o resultado de 8 bits (binarize ou
--      conv3x3) e truncado para 3 bits (bits 7..5), gravado direto na BlockRAM M4K
--      no endereco s_addr_cnt, e s_addr_cnt incrementa automaticamente (+1).
--
-- Leitura Avalon-MM (readdata):
--   add="00" : bits 31..16 = img_h | bits 15..0 = img_w (dimensoes processadas)
--   add="01" : contador atual de pixels gravados na BlockRAM (s_addr_cnt)
--   add="10"/"11" : debug -> "000" & shift & mode & conv_out & bin_out & pixel_out

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;


entity top is
port(
    clock      : in  std_logic;
    resetn     : in  std_logic;
    chipselect : in  std_logic;
    write_en   : in  std_logic;
    read_en    : in  std_logic;
    add        : in  std_logic_vector(1  downto 0);
    writedata  : in  std_logic_vector(31 downto 0);
    readdata   : out std_logic_vector(31 downto 0);

    h_sync     : out std_logic;
    v_sync     : out std_logic;
    r          : out std_logic_vector(9 downto 0);
    g          : out std_logic_vector(9 downto 0);
    b          : out std_logic_vector(9 downto 0);
    vgaclock   : out std_logic;
    vgablank   : out std_logic;
    vgasync    : out std_logic
);
end entity;


architecture a of top is

constant c_fb_w    : integer := 330;
constant c_fb_h    : integer := 330;
constant c_fb_size : integer := c_fb_w * c_fb_h;

component conv3x3 is
port(
    p00, p01, p02 : in  std_logic_vector(7 downto 0);
    p10, p11, p12 : in  std_logic_vector(7 downto 0);
    p20, p21, p22 : in  std_logic_vector(7 downto 0);
    k00, k01, k02 : in  std_logic_vector(7 downto 0);
    k10, k11, k12 : in  std_logic_vector(7 downto 0);
    k20, k21, k22 : in  std_logic_vector(7 downto 0);
    shift         : in  std_logic_vector(3 downto 0);
    pixel_out     : out std_logic_vector(7 downto 0)
);
end component;

component binarize is
port(
    pixel_in  : in  std_logic_vector(7 downto 0);
    threshold : in  std_logic_vector(7 downto 0);
    pixel_out : out std_logic_vector(7 downto 0)
);
end component;

component sync is
port(
    reset          : in  std_logic;
    fr_clock       : in  std_logic;
    fr_hsync       : out std_logic;
    fr_vsync       : out std_logic;
    fr_row         : out std_logic_vector(9  downto 0);
    fr_col         : out std_logic_vector(10 downto 0);
    fr_disp_enable : out std_logic
);
end component;

component pixelgen is
port(
    reset    : in  std_logic;
    fr_clock : in  std_logic;
    fr_on    : in  std_logic;
    fr_row   : in  std_logic_vector(9  downto 0);
    fr_col   : in  std_logic_vector(10 downto 0);
    img_w    : in  integer range 1 to 330 := 330;
    img_h    : in  integer range 1 to 330 := 330;
    wr_en    : in  std_logic := '0';
    wr_addr  : in  integer range 0 to (330 * 330) - 1 := 0;
    wr_data  : in  std_logic_vector(2 downto 0) := "000";
    r_out    : out std_logic_vector(9 downto 0);
    g_out    : out std_logic_vector(9 downto 0);
    b_out    : out std_logic_vector(9 downto 0);
    vgaclock : out std_logic;
    vgablank : out std_logic;
    vgasync  : out std_logic
);
end component;

signal s_reset : std_logic;

-- Registradores Avalon de configuracao e dimensoes da imagem processada
signal s_mode      : std_logic := '0';
signal s_threshold : std_logic_vector(7 downto 0) := x"80";
signal s_shift     : std_logic_vector(3 downto 0) := "0000";
signal s_img_w     : integer range 1 to c_fb_w := c_fb_w;
signal s_img_h     : integer range 1 to c_fb_h := c_fb_h;

-- Coeficientes do kernel 3x3 (int8)
signal s_k00, s_k01, s_k02 : std_logic_vector(7 downto 0) := (others => '0');
signal s_k10, s_k11, s_k12 : std_logic_vector(7 downto 0) := (others => '0');
signal s_k20, s_k21, s_k22 : std_logic_vector(7 downto 0) := (others => '0');

-- Janela 3x3 atual de pixels (uint8)
signal s_p00, s_p01, s_p02 : std_logic_vector(7 downto 0) := (others => '0');
signal s_p10, s_p11, s_p12 : std_logic_vector(7 downto 0) := (others => '0');
signal s_p20, s_p21, s_p22 : std_logic_vector(7 downto 0) := (others => '0');

-- Saidas dos blocos de PDI (8 bits)
signal s_conv_out  : std_logic_vector(7 downto 0);
signal s_bin_out   : std_logic_vector(7 downto 0);
signal s_pixel_out : std_logic_vector(7 downto 0);

-- Controle de escrita direta na BlockRAM (3 bits/pixel + auto-incremento)
signal s_win_ready : std_logic := '0';
signal s_wr_en     : std_logic := '0';
signal s_wr_addr   : integer range 0 to c_fb_size - 1 := 0;
signal s_addr_cnt  : integer range 0 to c_fb_size := 0;
signal s_pixel3    : std_logic_vector(2 downto 0) := "000";

-- Sinais internos de varredura VGA
signal s_current_row    : std_logic_vector(9  downto 0);
signal s_current_column : std_logic_vector(10 downto 0);
signal s_disp_enable    : std_logic;

signal s_readdata_mux : std_logic_vector(31 downto 0);

begin

    s_reset <= not resetn;

    conv_unit : conv3x3
    port map(
        p00       => s_p00,
        p01       => s_p01,
        p02       => s_p02,
        p10       => s_p10,
        p11       => s_p11,
        p12       => s_p12,
        p20       => s_p20,
        p21       => s_p21,
        p22       => s_p22,
        k00       => s_k00,
        k01       => s_k01,
        k02       => s_k02,
        k10       => s_k10,
        k11       => s_k11,
        k12       => s_k12,
        k20       => s_k20,
        k21       => s_k21,
        k22       => s_k22,
        shift     => s_shift,
        pixel_out => s_conv_out
    );

    bin_unit : binarize
    port map(
        pixel_in  => s_p11,  -- pixel central da janela 3x3
        threshold => s_threshold,
        pixel_out => s_bin_out
    );

    s_pixel_out <= s_conv_out when s_mode='1' else
                   s_bin_out;

    sync_def : sync
    port map(
        reset          => s_reset,
        fr_clock       => clock,
        fr_hsync       => h_sync,
        fr_vsync       => v_sync,
        fr_row         => s_current_row,
        fr_col         => s_current_column,
        fr_disp_enable => s_disp_enable
    );

    pixelgen_def : pixelgen
    port map(
        reset    => s_reset,
        fr_clock => clock,
        fr_on    => s_disp_enable,
        fr_row   => s_current_row,
        fr_col   => s_current_column,
        img_w    => s_img_w,
        img_h    => s_img_h,
        wr_en    => s_wr_en,
        wr_addr  => s_wr_addr,
        wr_data  => s_pixel3,
        r_out    => r,
        g_out    => g,
        b_out    => b,
        vgaclock => vgaclock,
        vgablank => vgablank,
        vgasync  => vgasync
    );

    process(clock, s_reset)
        variable v_dim : integer;
    begin
        if s_reset='1' then
            s_mode      <= '0';
            s_threshold <= x"80";
            s_shift     <= "0000";
            s_img_w     <= c_fb_w;
            s_img_h     <= c_fb_h;

            s_k00 <= (others => '0');
            s_k01 <= (others => '0');
            s_k02 <= (others => '0');
            s_k10 <= (others => '0');
            s_k11 <= x"01";
            s_k12 <= (others => '0');
            s_k20 <= (others => '0');
            s_k21 <= (others => '0');
            s_k22 <= (others => '0');

            s_p00 <= (others => '0');
            s_p01 <= (others => '0');
            s_p02 <= (others => '0');
            s_p10 <= (others => '0');
            s_p11 <= (others => '0');
            s_p12 <= (others => '0');
            s_p20 <= (others => '0');
            s_p21 <= (others => '0');
            s_p22 <= (others => '0');

            s_win_ready <= '0';
            s_wr_en     <= '0';
            s_wr_addr   <= 0;
            s_addr_cnt  <= 0;
            s_pixel3    <= (others => '0');

        elsif rising_edge(clock) then
            s_win_ready <= '0';
            s_wr_en     <= '0';

            -- Escreve o resultado da janela na BlockRAM e incrementa o endereco
            if s_win_ready='1' then
                if s_addr_cnt < (s_img_w * s_img_h) and s_addr_cnt < c_fb_size then
                    s_wr_addr  <= s_addr_cnt;
                    s_pixel3   <= s_pixel_out(7 downto 5);  -- trunca 8 bits -> 3 bits
                    s_wr_en    <= '1';
                    s_addr_cnt <= s_addr_cnt + 1;
                end if;
            end if;

            if chipselect='1' and write_en='1' then
                case add is
                    when "00" =>  -- REG_CFG_OFFSET
                        case writedata(31 downto 24) is
                            when x"00" =>  -- CFG_CTRL_ID
                                s_mode      <= writedata(0);
                                s_threshold <= writedata(15 downto 8);
                                s_shift     <= writedata(19 downto 16);
                                if writedata(1)='1' then
                                    s_addr_cnt <= 0;  -- reset opcional do ponteiro BRAM
                                end if;

                            when x"01" =>  -- CFG_KERNEL_ROW0_ID
                                s_k00 <= writedata(7  downto 0);
                                s_k01 <= writedata(15 downto 8);
                                s_k02 <= writedata(23 downto 16);

                            when x"02" =>  -- CFG_KERNEL_ROW1_ID
                                s_k10 <= writedata(7  downto 0);
                                s_k11 <= writedata(15 downto 8);
                                s_k12 <= writedata(23 downto 16);

                            when x"03" =>  -- CFG_KERNEL_ROW2_ID
                                s_k20 <= writedata(7  downto 0);
                                s_k21 <= writedata(15 downto 8);
                                s_k22 <= writedata(23 downto 16);

                            when x"04" =>  -- CFG_WIDTH_ID
                                -- Largura da imagem processada (1..330) + zera ponteiro BRAM
                                v_dim := to_integer(unsigned(writedata(15 downto 0)));
                                if v_dim < 1 then
                                    s_img_w <= 1;
                                elsif v_dim > c_fb_w then
                                    s_img_w <= c_fb_w;
                                else
                                    s_img_w <= v_dim;
                                end if;
                                s_addr_cnt <= 0;

                            when x"05" =>  -- CFG_HEIGHT_ID
                                -- Altura da imagem processada (1..330) + zera ponteiro BRAM
                                v_dim := to_integer(unsigned(writedata(15 downto 0)));
                                if v_dim < 1 then
                                    s_img_h <= 1;
                                elsif v_dim > c_fb_h then
                                    s_img_h <= c_fb_h;
                                else
                                    s_img_h <= v_dim;
                                end if;
                                s_addr_cnt <= 0;

                            when others =>
                                null;
                        end case;

                    when "01" =>  -- REG_WIN_ROW0_OFFSET
                        s_p00 <= writedata(7  downto 0);
                        s_p01 <= writedata(15 downto 8);
                        s_p02 <= writedata(23 downto 16);

                    when "10" =>  -- REG_WIN_ROW1_OFFSET
                        s_p10 <= writedata(7  downto 0);
                        s_p11 <= writedata(15 downto 8);
                        s_p12 <= writedata(23 downto 16);

                    when "11" =>  -- REG_WIN_ROW2_OFFSET
                        s_p20       <= writedata(7  downto 0);
                        s_p21       <= writedata(15 downto 8);
                        s_p22       <= writedata(23 downto 16);
                        s_win_ready <= '1';  -- janela 3x3 completa!

                    when others =>
                        null;
                end case;
            end if;
        end if;
    end process;

    with add select
        s_readdata_mux <= std_logic_vector(to_unsigned(s_img_h, 16)) &
                          std_logic_vector(to_unsigned(s_img_w, 16))      when "00",
                          std_logic_vector(to_unsigned(s_addr_cnt, 32))   when "01",
                          "000" & s_shift & s_mode &
                          s_conv_out & s_bin_out & s_pixel_out            when others;

    readdata <= s_readdata_mux when (chipselect='1' and read_en='1')
                else (others => 'Z');

end architecture;

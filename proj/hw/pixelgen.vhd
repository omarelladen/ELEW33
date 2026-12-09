-- DE2 - ADV7123 DAC
-- Framebuffer em BlockRAM M4K (ate 330x330 pixels, 3 bits por pixel)
-- Renderiza na regiao ativa conforme as dimensoes processadas (img_w x img_h)

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;


entity pixelgen is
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
end entity;


architecture a of pixelgen is

constant c_fb_w    : integer := 330;
constant c_fb_h    : integer := 330;
constant c_fb_size : integer := c_fb_w * c_fb_h;

-- M4K BlockRAM (108900 x 3 bits = 326700 bits)
subtype t_fb_addr is integer range 0 to c_fb_size - 1;
type    t_fb_bram is array (t_fb_addr) of std_logic_vector(2 downto 0);
signal  s_fb_bram : t_fb_bram := (others => (others => '0'));
attribute ramstyle : string;
attribute ramstyle of s_fb_bram : signal is "M4K";

signal s_rd_addr : t_fb_addr := 0;
signal s_data    : std_logic_vector(2 downto 0) := (others => '0');
signal s_fb_on   : std_logic := '0';
signal s_fb_on_d : std_logic := '0';

signal s_init_done : std_logic := '0';
signal s_init_x    : integer range 0 to c_fb_w - 1 := 0;
signal s_init_y    : integer range 0 to c_fb_h - 1 := 0;

signal s_we    : std_logic := '0';
signal s_waddr : t_fb_addr := 0;
signal s_wdata : std_logic_vector(2 downto 0) := (others => '0');

signal s_pixel_dac : std_logic_vector(9 downto 0);

begin
    -- Controle do DAC ADV7123
    vgaclock <= fr_clock;
    vgablank <= fr_on;
    vgasync  <= '0';

    -- Controle de escrita na BlockRAM (prioriza pixels processados vindos do top.vhd)
    process(fr_clock)
        variable v_init_rgb  : std_logic_vector(2 downto 0);
        variable v_init_addr : t_fb_addr;
    begin
        if rising_edge(fr_clock) then
            s_we <= '0';

            if reset='1' then
                s_init_done <= '0';
                s_init_x    <= 0;
                s_init_y    <= 0;
            elsif wr_en='1' then
                s_init_done <= '1';
                s_waddr     <= wr_addr;
                s_wdata     <= wr_data;
                s_we        <= '1';
            elsif s_init_done='0' then
                -- Padrao inicial de barras em tons de cinza no boot
                if    s_init_x < (c_fb_w*1)/8 then v_init_rgb := "000";
                elsif s_init_x < (c_fb_w*2)/8 then v_init_rgb := "001";
                elsif s_init_x < (c_fb_w*3)/8 then v_init_rgb := "010";
                elsif s_init_x < (c_fb_w*4)/8 then v_init_rgb := "011";
                elsif s_init_x < (c_fb_w*5)/8 then v_init_rgb := "100";
                elsif s_init_x < (c_fb_w*6)/8 then v_init_rgb := "101";
                elsif s_init_x < (c_fb_w*7)/8 then v_init_rgb := "110";
                else                               v_init_rgb := "111";
                end if;

                v_init_addr := s_init_y * c_fb_w + s_init_x;

                s_waddr <= v_init_addr;
                s_wdata <= v_init_rgb;
                s_we    <= '1';

                if s_init_x = c_fb_w - 1 then
                    s_init_x <= 0;
                    if s_init_y = c_fb_h - 1 then
                        s_init_y    <= 0;
                        s_init_done <= '1';
                    else
                        s_init_y <= s_init_y + 1;
                    end if;
                else
                    s_init_x <= s_init_x + 1;
                end if;
            end if;
        end if;
    end process;

    -- Inferencia da Dual-Port M4K BlockRAM (1 escrita + 1 leitura sincrona)
    process(fr_clock)
    begin
        if rising_edge(fr_clock) then
            if s_we='1' then
                s_fb_bram(s_waddr) <= s_wdata;
            end if;
            s_data <= s_fb_bram(s_rd_addr);
        end if;
    end process;

    -- Endereco de leitura limitado pelas dimensoes da imagem processada (img_w x img_h)
    process(fr_clock)
        variable v_col : integer;
        variable v_row : integer;
    begin
        if rising_edge(fr_clock) then
            v_col := to_integer(unsigned(fr_col));
            v_row := to_integer(unsigned(fr_row));

            if (fr_on='1' and v_col < img_w and v_row < img_h) then
                s_rd_addr <= v_row * img_w + v_col;
                s_fb_on   <= '1';
            else
                s_rd_addr <= 0;
                s_fb_on   <= '0';
            end if;

            s_fb_on_d <= s_fb_on;  -- atraso de 1 clock da leitura da BRAM
        end if;
    end process;

    -- Expansao de 3 bits ("000".."111") para os 10 bits do DAC VGA
    s_pixel_dac <= s_data & s_data & s_data & s_data(2) when (fr_on='1' and s_fb_on_d='1')
                   else (others => '0');

    r_out <= s_pixel_dac;
    g_out <= s_pixel_dac;
    b_out <= s_pixel_dac;

end architecture;

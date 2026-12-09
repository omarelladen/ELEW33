library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;


entity top_tb is
end entity;


architecture a of top_tb is

component top is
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
end component;

signal s_clock      : std_logic := '0';
signal s_resetn     : std_logic := '0';
signal s_chipselect : std_logic := '0';
signal s_write_en   : std_logic := '0';
signal s_read_en    : std_logic := '0';
signal s_add        : std_logic_vector(1  downto 0) := "00";
signal s_writedata  : std_logic_vector(31 downto 0) := (others => '0');
signal s_readdata   : std_logic_vector(31 downto 0);

signal s_h_sync     : std_logic;
signal s_v_sync     : std_logic;
signal s_r          : std_logic_vector(9 downto 0);
signal s_g          : std_logic_vector(9 downto 0);
signal s_b          : std_logic_vector(9 downto 0);
signal s_vgaclock   : std_logic;
signal s_vgablank   : std_logic;
signal s_vgasync    : std_logic;

signal s_finished   : std_logic := '0';

constant c_period : time := 20 ns;  -- 50 MHz

function pack_row_u8(a, b, c : integer) return std_logic_vector is
    variable v_res : std_logic_vector(31 downto 0);
begin
    v_res := x"00" &
             std_logic_vector(to_unsigned(c, 8)) &
             std_logic_vector(to_unsigned(b, 8)) &
             std_logic_vector(to_unsigned(a, 8));
    return v_res;
end function;

function pack_cfg_s8(cfg_id : std_logic_vector(7 downto 0); a, b, c : integer) return std_logic_vector is
    variable v_res : std_logic_vector(31 downto 0);
begin
    v_res := cfg_id &
             std_logic_vector(to_signed(c, 8)) &
             std_logic_vector(to_signed(b, 8)) &
             std_logic_vector(to_signed(a, 8));
    return v_res;
end function;

begin

    uut : top
    port map(
        clock      => s_clock,
        resetn     => s_resetn,
        chipselect => s_chipselect,
        write_en   => s_write_en,
        read_en    => s_read_en,
        add        => s_add,
        writedata  => s_writedata,
        readdata   => s_readdata,
        h_sync     => s_h_sync,
        v_sync     => s_v_sync,
        r          => s_r,
        g          => s_g,
        b          => s_b,
        vgaclock   => s_vgaclock,
        vgablank   => s_vgablank,
        vgasync    => s_vgasync
    );

    process
    begin
        while s_finished /= '1' loop
            s_clock <= '0';
            wait for c_period / 2;
            s_clock <= '1';
            wait for c_period / 2;
        end loop;
        wait;
    end process;

    process
        procedure avalon_write(
            constant addr : in std_logic_vector(1 downto 0);
            constant data : in std_logic_vector(31 downto 0)
        ) is
        begin
            wait until falling_edge(s_clock);
            s_chipselect <= '1';
            s_write_en   <= '1';
            s_read_en    <= '0';
            s_add        <= addr;
            s_writedata  <= data;
            wait until rising_edge(s_clock);
            wait for 2 ns;
            s_chipselect <= '0';
            s_write_en   <= '0';
        end procedure;
    begin
        s_resetn <= '0';
        wait for 35 ns;
        s_resetn <= '1';
        wait for c_period;

        -----------------------------------------------------------------------
        -- 1) Grava dimensoes processadas (4x3) no Avalon e verifica leitura
        -----------------------------------------------------------------------
        avalon_write("00", x"04000004");  -- width  = 4
        avalon_write("00", x"05000003");  -- height = 3

        wait until falling_edge(s_clock);
        s_chipselect <= '1';
        s_read_en    <= '1';
        s_add        <= "00";
        wait for 5 ns;
        assert unsigned(s_readdata(15 downto 0))  = 4
            report "Falha leitura img_w" severity error;
        assert unsigned(s_readdata(31 downto 16)) = 3
            report "Falha leitura img_h" severity error;
        s_chipselect <= '0';
        s_read_en    <= '0';

        -----------------------------------------------------------------------
        -- 2) Modo 0: Binarizacao (threshold = 90) + escrita direta na BlockRAM
        -----------------------------------------------------------------------
        avalon_write("00", x"00005A00");  -- mode=0, threshold=90, shift=0

        -- Janela 0: p11 = 120 > 90 -> 255 -> grava na BRAM[0] e incrementa cnt=1
        avalon_write("01", pack_row_u8(10,  20,  30));
        avalon_write("10", pack_row_u8(40, 120,  50));
        avalon_write("11", pack_row_u8(60,  70,  80));
        wait for c_period;

        wait until falling_edge(s_clock);
        s_chipselect <= '1';
        s_read_en    <= '1';
        s_add        <= "11";
        wait for 5 ns;
        assert s_readdata(7 downto 0) = x"FF"
            report "Falha Binarizacao > threshold" severity error;

        s_add <= "01";  -- le contador de enderecos gravados na BRAM
        wait for 5 ns;
        assert unsigned(s_readdata) = 1
            report "Falha auto-incremento BRAM (esperado 1)" severity error;
        s_chipselect <= '0';
        s_read_en    <= '0';

        -----------------------------------------------------------------------
        -- 3) Modo 1: Convolucao 3x3 Laplaciana [0 1 0; 1 -4 1; 0 1 0]
        -----------------------------------------------------------------------
        avalon_write("00", x"00000001");                   -- mode=1, shift=0
        avalon_write("00", pack_cfg_s8(x"01", 0,  1, 0));  -- Kernel L0
        avalon_write("00", pack_cfg_s8(x"02", 1, -4, 1));  -- Kernel L1
        avalon_write("00", pack_cfg_s8(x"03", 0,  1, 0));  -- Kernel L2

        -- Janela 1: vizinhos=50, centro=80 -> |200 - 320| = 120 -> grava na BRAM[1], cnt=2
        avalon_write("01", pack_row_u8(0,  50, 0));
        avalon_write("10", pack_row_u8(50, 80, 50));
        avalon_write("11", pack_row_u8(0,  50, 0));
        wait for c_period;

        wait until falling_edge(s_clock);
        s_chipselect <= '1';
        s_read_en    <= '1';
        s_add        <= "11";
        wait for 5 ns;
        assert unsigned(s_readdata(7 downto 0)) = 120
            report "Falha Convolucao Laplaciana" severity error;

        s_add <= "01";
        wait for 5 ns;
        assert unsigned(s_readdata) = 2
            report "Falha auto-incremento BRAM (esperado 2)" severity error;
        s_chipselect <= '0';
        s_read_en    <= '0';

        wait for 2 * c_period;
        s_finished <= '1';
        wait;
    end process;

end architecture;

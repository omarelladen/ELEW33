-- DE2
-- Avalon Slave (1 byte/pixel grayscale -> 3 bits) + VGA 640x480 @ 60 Hz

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

    wr_en    : in  std_logic := '0';
    wr_addr  : in  integer := 0;
    wr_data  : in  std_logic_vector(2  downto 0) := "000";

    r_out    : out std_logic_vector(9  downto 0);
    g_out    : out std_logic_vector(9  downto 0);
    b_out    : out std_logic_vector(9  downto 0);
    vgaclock : out std_logic;
    vgablank : out std_logic;
    vgasync  : out std_logic
);
end component;

signal s_reset : std_logic;

signal s_wr_addr : integer range 0 to c_fb_size - 1 := 0;
signal s_pixel3  : std_logic_vector(2 downto 0) := (others => '0');
signal s_wr_en   : std_logic := '0';

signal s_current_row    : std_logic_vector(9  downto 0);
signal s_current_column : std_logic_vector(10 downto 0);
signal s_disp_enable    : std_logic;

begin
    s_reset <= not resetn;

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
    begin
        if s_reset='1' then
            s_wr_addr <= 0;
            s_pixel3  <= (others => '0');
            s_wr_en   <= '0';
        elsif rising_edge(clock) then
            s_wr_en <= '0';  -- default
            if chipselect='1' and write_en='1' then
                if add="00" then     -- ADDR_OFFSET
                    if to_integer(unsigned(writedata)) < c_fb_size then
                        s_wr_addr <= to_integer(unsigned(writedata));
                    end if;
                elsif add="01" then  -- DATA_OFFSET
                    s_pixel3 <= writedata(7 downto 5);  -- truncate
                elsif add="10" then  -- CTRL_OFFSET
                    if writedata(0)='1' then  -- CTRL_WE_BIT
                        s_wr_en <= '1';
                    end if;
                end if;
            end if;
        end if;
    end process;

    readdata <= (others => '0') when (chipselect='1' and read_en='1')
                else (others => 'Z');

end architecture;

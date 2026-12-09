-- https://embarcados.com.br/controlador-vga-parte-2/
-- Controlador de sincronismo VGA 800x600 @ 72 Hz (clock = 50 MHz da DE2)

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;


entity sync is
port(
    reset          : in  std_logic;
    fr_clock       : in  std_logic;  -- 50 MHz
    fr_hsync       : out std_logic;
    fr_vsync       : out std_logic;
    fr_row         : out std_logic_vector(9  downto 0);
    fr_col         : out std_logic_vector(10 downto 0);
    fr_disp_enable : out std_logic
);
end entity;


architecture a of sync is

signal s_h_cmp1,
       s_h_cmp2,
       s_h_cmp3,
       s_h_cmp4,
       s_hsync_next,
       s_hsync_prior,
       s_hdataon_next,
       s_hdataon_prior : std_logic;
signal s_hcount_next,
       s_hcount_prior : unsigned(10 downto 0);

signal s_v_cmp1,
       s_v_cmp2,
       s_v_cmp3,
       s_v_cmp4,
       s_vsync_next,
       s_vsync_prior,
       s_vdataon_next,
       s_vdataon_prior : std_logic;
signal s_vcount_next,
       s_vcount_prior : unsigned(9 downto 0);

begin

    fr_hsync       <= s_hsync_prior;
    fr_vsync       <= s_vsync_prior;
    fr_row         <= std_logic_vector(s_vcount_prior);
    fr_col         <= std_logic_vector(s_hcount_prior);
    fr_disp_enable <= s_hdataon_prior and s_vdataon_prior;

    process(fr_clock, reset)
    begin
        if reset='1' then
            s_hcount_prior  <= (others => '0');
            s_vcount_prior  <= (others => '0');
            s_hsync_prior   <= '0';
            s_vsync_prior   <= '0';
            s_hdataon_prior <= '0';
            s_vdataon_prior <= '0';
        elsif rising_edge(fr_clock) then
            s_hcount_prior  <= s_hcount_next;
            s_vcount_prior  <= s_vcount_next;
            s_hsync_prior   <= s_hsync_next;
            s_vsync_prior   <= s_vsync_next;
            s_hdataon_prior <= s_hdataon_next;
            s_vdataon_prior <= s_vdataon_next;
        end if;
    end process;

    s_hcount_next <= (others => '0')  when s_h_cmp4='1' else
                     s_hcount_prior + 1;

    s_vcount_next <= (others => '0')  when (s_v_cmp4='1' and s_h_cmp4='1') else
                     s_vcount_prior + 1 when s_h_cmp4='1' else
                     s_vcount_prior;

    s_h_cmp1 <= '1' when s_hcount_prior = 799  else '0';  -- D       (800)
    s_h_cmp2 <= '1' when s_hcount_prior = 855  else '0';  -- D+E     (856)
    s_h_cmp3 <= '1' when s_hcount_prior = 975  else '0';  -- D+E+B   (976)
    s_h_cmp4 <= '1' when s_hcount_prior = 1039 else '0';  -- D+E+B+C (1040)

    s_v_cmp1 <= '1' when s_vcount_prior = 599  else '0';  -- R       (600)
    s_v_cmp2 <= '1' when s_vcount_prior = 636  else '0';  -- R+S     (637)
    s_v_cmp3 <= '1' when s_vcount_prior = 642  else '0';  -- R+S+P   (643)
    s_v_cmp4 <= '1' when s_vcount_prior = 665  else '0';  -- R+S+P+Q (666)

    s_hsync_next   <= '0' when s_h_cmp2='1' else
                      '1' when s_h_cmp3='1' else
                      s_hsync_prior;

    s_vsync_next   <= '0' when s_v_cmp2='1' else
                      '1' when s_v_cmp3='1' else
                      s_vsync_prior;

    s_hdataon_next <= '0' when s_h_cmp1='1' else
                      '1' when s_h_cmp4='1' else
                      s_hdataon_prior;

    s_vdataon_next <= '0' when s_v_cmp1='1' else
                      '1' when s_v_cmp4='1' else
                      s_vdataon_prior;

end architecture;

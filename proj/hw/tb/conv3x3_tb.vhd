library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;


entity conv3x3_tb is
end entity;


architecture a of conv3x3_tb is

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

signal s_p00, s_p01, s_p02 : std_logic_vector(7 downto 0) := (others => '0');
signal s_p10, s_p11, s_p12 : std_logic_vector(7 downto 0) := (others => '0');
signal s_p20, s_p21, s_p22 : std_logic_vector(7 downto 0) := (others => '0');

signal s_k00, s_k01, s_k02 : std_logic_vector(7 downto 0) := (others => '0');
signal s_k10, s_k11, s_k12 : std_logic_vector(7 downto 0) := (others => '0');
signal s_k20, s_k21, s_k22 : std_logic_vector(7 downto 0) := (others => '0');

signal s_shift     : std_logic_vector(3 downto 0) := "0000";
signal s_pixel_out : std_logic_vector(7 downto 0);

function to_u8(val : integer) return std_logic_vector is
begin
    return std_logic_vector(to_unsigned(val, 8));
end function;

function to_s8(val : integer) return std_logic_vector is
begin
    return std_logic_vector(to_signed(val, 8));
end function;

begin

    uut: conv3x3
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
        pixel_out => s_pixel_out
    );

    process
    begin
        -- Teste 1: Kernel identidade -> deve retornar o pixel central (142)
        s_p00 <= to_u8(10);  s_p01 <= to_u8(20);  s_p02 <= to_u8(30);
        s_p10 <= to_u8(40);  s_p11 <= to_u8(142); s_p12 <= to_u8(50);
        s_p20 <= to_u8(60);  s_p21 <= to_u8(70);  s_p22 <= to_u8(80);

        s_k00 <= to_s8(0);   s_k01 <= to_s8(0);   s_k02 <= to_s8(0);
        s_k10 <= to_s8(0);   s_k11 <= to_s8(1);   s_k12 <= to_s8(0);
        s_k20 <= to_s8(0);   s_k21 <= to_s8(0);   s_k22 <= to_s8(0);
        s_shift <= "0000";
        wait for 20 ns;
        assert unsigned(s_pixel_out) = 142
            report "Falha Teste 1 (Identidade)" severity error;

        -- Teste 2: Laplaciano [0 1 0; 1 -4 1; 0 1 0] em regiao uniforme -> 0
        s_p00 <= to_u8(100); s_p01 <= to_u8(100); s_p02 <= to_u8(100);
        s_p10 <= to_u8(100); s_p11 <= to_u8(100); s_p12 <= to_u8(100);
        s_p20 <= to_u8(100); s_p21 <= to_u8(100); s_p22 <= to_u8(100);

        s_k00 <= to_s8(0);   s_k01 <= to_s8(1);   s_k02 <= to_s8(0);
        s_k10 <= to_s8(1);   s_k11 <= to_s8(-4);  s_k12 <= to_s8(1);
        s_k20 <= to_s8(0);   s_k21 <= to_s8(1);   s_k22 <= to_s8(0);
        s_shift <= "0000";
        wait for 20 ns;
        assert unsigned(s_pixel_out) = 0
            report "Falha Teste 2 (Laplaciano uniforme)" severity error;

        -- Teste 3: Laplaciano com soma negativa (-120) -> valor absoluto = 120
        -- vizinhos = 50 (4*50=200), centro = 80 (-4*80=-320) -> soma = -120 -> |soma| = 120
        s_p01 <= to_u8(50);
        s_p10 <= to_u8(50);  s_p11 <= to_u8(80);  s_p12 <= to_u8(50);
        s_p21 <= to_u8(50);
        wait for 20 ns;
        assert unsigned(s_pixel_out) = 120
            report "Falha Teste 3 (Laplaciano valor absoluto)" severity error;

        -- Teste 4: Laplaciano com saturacao (soma = -600 -> |soma| = 600 -> 255)
        s_p01 <= to_u8(50);
        s_p10 <= to_u8(50);  s_p11 <= to_u8(200); s_p12 <= to_u8(50);
        s_p21 <= to_u8(50);
        wait for 20 ns;
        assert unsigned(s_pixel_out) = 255
            report "Falha Teste 4 (Saturacao em 255)" severity error;

        -- Teste 5: Gaussiano 3x3 [1 2 1; 2 4 2; 1 2 1] com shift=4 (/16)
        s_p00 <= to_u8(64);  s_p01 <= to_u8(64);  s_p02 <= to_u8(64);
        s_p10 <= to_u8(64);  s_p11 <= to_u8(128); s_p12 <= to_u8(64);
        s_p20 <= to_u8(64);  s_p21 <= to_u8(64);  s_p22 <= to_u8(64);

        s_k00 <= to_s8(1);   s_k01 <= to_s8(2);   s_k02 <= to_s8(1);
        s_k10 <= to_s8(2);   s_k11 <= to_s8(4);   s_k12 <= to_s8(2);
        s_k20 <= to_s8(1);   s_k21 <= to_s8(2);   s_k22 <= to_s8(1);
        s_shift <= "0100";  -- >> 4
        -- soma = 12*64 + 4*128 = 768 + 512 = 1280 -> 1280 >> 4 = 80
        wait for 20 ns;
        assert unsigned(s_pixel_out) = 80
            report "Falha Teste 5 (Gaussiano com shift=4)" severity error;

        -- Teste 6: Extremo sem overflow (9 * 255 * -128 = -293760 -> 255)
        s_p00 <= to_u8(255); s_p01 <= to_u8(255); s_p02 <= to_u8(255);
        s_p10 <= to_u8(255); s_p11 <= to_u8(255); s_p12 <= to_u8(255);
        s_p20 <= to_u8(255); s_p21 <= to_u8(255); s_p22 <= to_u8(255);

        s_k00 <= to_s8(-128); s_k01 <= to_s8(-128); s_k02 <= to_s8(-128);
        s_k10 <= to_s8(-128); s_k11 <= to_s8(-128); s_k12 <= to_s8(-128);
        s_k20 <= to_s8(-128); s_k21 <= to_s8(-128); s_k22 <= to_s8(-128);
        s_shift <= "0000";
        wait for 20 ns;
        assert unsigned(s_pixel_out) = 255
            report "Falha Teste 6 (Extremo negativo sem overflow)" severity error;

        wait;
    end process;

end architecture;

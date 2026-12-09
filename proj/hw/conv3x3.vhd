library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;


entity conv3x3 is
port(
    -- Janela 3x3 de pixels em tons de cinza (uint8: 0..255)
    p00, p01, p02 : in  std_logic_vector(7 downto 0);
    p10, p11, p12 : in  std_logic_vector(7 downto 0);
    p20, p21, p22 : in  std_logic_vector(7 downto 0);

    -- Coeficientes do kernel 3x3 com sinal (int8: -128..127)
    k00, k01, k02 : in  std_logic_vector(7 downto 0);
    k10, k11, k12 : in  std_logic_vector(7 downto 0);
    k20, k21, k22 : in  std_logic_vector(7 downto 0);

    -- Deslocamento a direita p/ normalizacao (0..15 bits)
    shift         : in  std_logic_vector(3 downto 0);

    -- Pixel resultante saturado em 8 bits (0..255)
    pixel_out     : out std_logic_vector(7 downto 0)
);
end entity;


architecture a of conv3x3 is

-- Produtos individuais: 9 bits (0..255) * 8 bits (-128..127) = 17 bits signed
signal s_m00, s_m01, s_m02 : signed(16 downto 0);
signal s_m10, s_m11, s_m12 : signed(16 downto 0);
signal s_m20, s_m21, s_m22 : signed(16 downto 0);

-- Arvore de somadores: ate 9 * 255 * (-128) = -293760 (cabe com folga em 20 bits)
signal s_row0, s_row1, s_row2 : signed(19 downto 0);
signal s_sum                  : signed(19 downto 0);

-- Valor absoluto e normalizacao por bit-shift
signal s_abs     : unsigned(19 downto 0);
signal s_shifted : unsigned(19 downto 0);

begin

    -- Multiplicadores com sinal (mapeiam nos blocos DSP 9x9 do Cyclone II)
    s_m00 <= signed('0' & p00) * signed(k00);
    s_m01 <= signed('0' & p01) * signed(k01);
    s_m02 <= signed('0' & p02) * signed(k02);

    s_m10 <= signed('0' & p10) * signed(k10);
    s_m11 <= signed('0' & p11) * signed(k11);
    s_m12 <= signed('0' & p12) * signed(k12);

    s_m20 <= signed('0' & p20) * signed(k20);
    s_m21 <= signed('0' & p21) * signed(k21);
    s_m22 <= signed('0' & p22) * signed(k22);

    -- Arvore de somadores (soma por linha + soma total)
    s_row0 <= resize(s_m00, 20) + resize(s_m01, 20) + resize(s_m02, 20);
    s_row1 <= resize(s_m10, 20) + resize(s_m11, 20) + resize(s_m12, 20);
    s_row2 <= resize(s_m20, 20) + resize(s_m21, 20) + resize(s_m22, 20);

    s_sum  <= s_row0 + s_row1 + s_row2;

    -- Valor absoluto (compativel com convertScaleAbs p/ Laplaciano/Sobel e blur)
    s_abs <= unsigned(-s_sum) when s_sum < 0 else
             unsigned(s_sum);

    -- Normalizacao por deslocamento de bits a direita
    s_shifted <= shift_right(s_abs, to_integer(unsigned(shift)));

    -- Saturacao em 8 bits [0, 255]
    pixel_out <= x"FF" when s_shifted > 255 else
                 std_logic_vector(s_shifted(7 downto 0));

end architecture;

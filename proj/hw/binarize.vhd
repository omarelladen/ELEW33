library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;


entity binarize is
port(
    pixel_in  : in  std_logic_vector(7 downto 0);
    threshold : in  std_logic_vector(7 downto 0);
    pixel_out : out std_logic_vector(7 downto 0)
);
end entity;


architecture a of binarize is
begin

    pixel_out <= x"FF" when unsigned(pixel_in) > unsigned(threshold) else
                 x"00";

end architecture;

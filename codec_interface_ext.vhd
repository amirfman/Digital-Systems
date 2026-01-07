-- codec_interface_ext.vhd
-- based on your provided codec_interface with added parallel ports for datapath integration
library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.numeric_std.all;

entity codec_interface_ext is
    generic (
        clk_in_frequency : integer := 100000000;
        LRC_frequency : integer := 100000000/2048;
        BIT_frequency: integer := 100000000/64;
        SYS_frequency : integer := 100000000/8;
        d_frequency : integer := 1
    );
    port(
        reset_n  : in  std_logic;
        enable   : in  std_logic;
        clk_in   : in  std_logic;

        -- CODEC pins (physical)
        clk_LRC  : out std_logic;
        clk_BIT  : out std_logic;
        clk_SYS  : out std_logic;
        clk_d    : out std_logic;
        DOUT     : out std_logic;   -- to CODEC serial out
        DIN      : in  std_logic;   -- from CODEC serial in

        -- EXPOSED PARALLEL PORTS for datapath integration
        PO_left  : out std_logic_vector(15 downto 0); -- captured left sample from SIPO
        PO_right : out std_logic_vector(15 downto 0); -- captured right sample from SIPO
        PI_left  : in  std_logic_vector(15 downto 0); -- parallel left to PISO
        PI_right : in  std_logic_vector(15 downto 0); -- parallel right to PISO

        -- optional clock-enables exposed for testbenches or datapath timing
        clk_en_LRC_rising_o : out std_logic;
        clk_en_BIT_rising_o : out std_logic
    );
end codec_interface_ext;

architecture rtl of codec_interface_ext is
-- keep your constants & signals (copied & slightly renamed)
constant max_LRC : integer := clk_in_frequency / LRC_frequency;
constant max_BIT : integer := clk_in_frequency / BIT_frequency;
constant max_SYS : integer := clk_in_frequency / SYS_frequency;
constant max_d : integer := clk_in_frequency / d_frequency;
constant toggle_LRC : integer := max_LRC/2;
constant toggle_BIT : integer := max_BIT/2;
constant toggle_SYS : integer := max_SYS/2;
constant toggle_d : integer := max_d/2;

signal clk_en_LRC_rising: std_logic := '0';
signal clk_en_LRC_falling: std_logic := '0';
signal clk_en_BIT_rising: std_logic := '0';
signal clk_en_BIT_falling: std_logic := '0';
signal clk_en_SYS_rising: std_logic := '0';
signal clk_en_d: std_logic := '0';

-- SIPO/PISO registers (same as your original)
signal SI_reg: std_logic_vector(31 downto 0);
signal PO_reg_left: std_logic_vector(15 downto 0);
signal PO_reg_right: std_logic_vector(15 downto 0);
signal SO_reg: std_logic_vector(31 downto 0);
signal PI_left_s: std_logic_vector(15 downto 0);
signal PI_right_s: std_logic_vector(15 downto 0);

begin

-- datapath interface (your previous loop-back example replaced by exposed ports)
PO_left  <= PO_reg_left;
PO_right <= PO_reg_right;
-- PI_left and PI_right are inputs that will be loaded into SO_reg on LRC rising (see below)
PI_left_s  <= PI_left;
PI_right_s <= PI_right;

-- original SIPO process (unchanged logic)
si_po: process (clk_in, reset_n)
begin
    if reset_n = '0' then
        SI_reg <= (others=>'0');
    elsif rising_edge(clk_in) then
        if clk_en_BIT_rising ='1' then
            SI_reg <= SI_reg(30 downto 0) & DIN;
        end if;
        if clk_en_LRC_rising = '1' then
            PO_reg_left <= SI_reg(31 downto 16);
            PO_reg_right <= SI_reg(15 downto 0);
        end if;
    end if;
end process;

-- original PISO process
pi_so: process(clk_in, reset_n)
begin
    if reset_n = '0' then
        SO_reg <= (others=>'0');
    elsif rising_edge(clk_in) then
        if clk_en_BIT_falling='1' then
            SO_reg <= SO_reg(30 downto 0) & '0';
        end if;
        if clk_en_LRC_rising = '1' then
            SO_reg(31 downto 16) <= PI_left_s;
            SO_reg(15 downto 0)  <= PI_right_s;
        end if;
    end if;
end process;

DOUT <= SO_reg(31);

-- clock control (keep exactly as your original)
clock_divider: process (clk_in, reset_n)
    variable counter_LRC : integer range 0 to max_LRC - 1;
    variable counter_BIT : integer range 0 to max_BIT - 1;
    variable counter_SYS : integer range 0 to max_SYS - 1;
    variable counter_d : integer range 0 to max_d - 1;
begin
    if reset_n='0' then
        counter_LRC := 0;
        counter_BIT := 0;
        counter_SYS := 0;
        counter_d := 0;
        clk_en_LRC_rising <= '0';
        clk_en_LRC_falling <= '0';
        clk_en_BIT_rising <= '0';
        clk_en_BIT_falling <= '0';
        clk_en_SYS_rising <= '0';
        clk_en_d <= '0';
        clk_LRC <= '1';
        clk_BIT <= '1';
        clk_SYS <= '1';
        clk_d <= '1';
    elsif rising_edge(clk_in) then
        clk_en_LRC_rising <= '0';
        clk_en_LRC_falling <= '0';
        clk_en_BIT_rising <= '0';
        clk_en_BIT_falling <= '0';
        clk_en_SYS_rising <= '0';
        clk_en_d <= '0';
        if enable = '1' then
            -- LRC
            if counter_LRC = max_LRC -1 then
                counter_LRC := 0;
                clk_en_LRC_rising <= '1';
                clk_LRC <= '1';
            elsif counter_LRC = toggle_LRC -1 then
                clk_en_LRC_falling <= '1';
                clk_LRC <='0';
                counter_LRC := counter_LRC + 1;
            else
                counter_LRC := counter_LRC + 1;
            end if;
            -- BIT
            if counter_BIT = max_BIT -1 then
                counter_BIT := 0;
                clk_en_BIT_falling <= '1';
                clk_BIT <= '0';
            elsif counter_BIT = toggle_BIT -1 then
                clk_en_BIT_rising <= '1';
                clk_BIT <='1';
                counter_BIT := counter_BIT + 1;
            else
                counter_BIT := counter_BIT + 1;
            end if;
            -- SYS
            if counter_SYS = max_SYS -1 then
                counter_SYS := 0;
                clk_en_SYS_rising <= '1';
                clk_SYS <= '1';
            elsif counter_SYS = toggle_SYS -1 then
                clk_SYS <='0';
                counter_SYS := counter_SYS + 1;
            else
                counter_SYS := counter_SYS + 1;
            end if;
            -- utility d
            if counter_d = max_d -1 then
                counter_d := 0;
                clk_en_d <= '1';
                clk_d <= '1';
            elsif counter_d = toggle_d -1 then
                clk_d <='0';
                counter_d := counter_d + 1;
            else
                counter_d := counter_d + 1;
            end if;
        end if;
    end if;
end process;

-- export a couple of debug EN signals to top-level
clk_en_LRC_rising_o <= clk_en_LRC_rising;
clk_en_BIT_rising_o <= clk_en_BIT_rising;


end rtl;

-- lab3_top.vhd
library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.numeric_std.all;

entity lab3_top is
    generic (
        DATA_WIDTH : natural := 16
    );
    port(
        -- board-level
        reset_n : in  std_logic;
        enable  : in  std_logic;
        clk_in  : in  std_logic;

        -- I/O to CODEC board
        clk_LRC  : out std_logic;
        clk_BIT  : out std_logic;
        clk_SYS  : out std_logic;
        clk_d    : out std_logic;
        DOUT     : out std_logic;
        DIN      : in  std_logic;

        -- IOM controls for left channel
        IOM_left_op   : in  std_logic_vector(2 downto 0);
        IOM_left_sat  : in  std_logic;
        IOM_left_gain : in  std_logic_vector(1 downto 0);

        -- IOM controls for right channel
        IOM_right_op   : in  std_logic_vector(2 downto 0);
        IOM_right_sat  : in  std_logic;
        IOM_right_gain : in  std_logic_vector(1 downto 0);

        -- status outputs (to IOM or LEDs / oscilloscope)
        left_P_Sat  : out std_logic;
        left_N_Sat  : out std_logic;
        left_L_H    : out std_logic;
        left_H_L    : out std_logic;

        right_P_Sat : out std_logic;
        right_N_Sat : out std_logic;
        right_L_H   : out std_logic;
        right_H_L   : out std_logic
    );
end entity;

architecture rtl of lab3_top is

    -- signals connecting to codec_interface_ext
    signal PO_left_sig  : std_logic_vector(15 downto 0);
    signal PO_right_sig : std_logic_vector(15 downto 0);
    signal PI_left_sig  : std_logic_vector(15 downto 0);
    signal PI_right_sig : std_logic_vector(15 downto 0);

    -- debug clock enables (optional)
    signal clk_en_LRC_rising_sig : std_logic;
    signal clk_en_BIT_rising_sig : std_logic;

begin

    -- Instantiate codec interface (extended)
    codec_inst: entity work.codec_interface_ext
        generic map(
            clk_in_frequency => 100000000, -- keep default or change if needed
            LRC_frequency => 100000000/2048,
            BIT_frequency => 100000000/64,
            SYS_frequency => 100000000/8,
            d_frequency => 1
        )
        port map(
            reset_n => reset_n,
            enable  => enable,
            clk_in  => clk_in,
            clk_LRC => clk_LRC,
            clk_BIT => clk_BIT,
            clk_SYS => clk_SYS,
            clk_d   => clk_d,
            DOUT    => DOUT,
            DIN     => DIN,
            PO_left => PO_left_sig,
            PO_right => PO_right_sig,
            PI_left => PI_left_sig,
            PI_right => PI_right_sig,
            clk_en_LRC_rising_o => clk_en_LRC_rising_sig,
            clk_en_BIT_rising_o => clk_en_BIT_rising_sig
        );

    -- Instantiate left channel arithmetic (channel_arith.vhd)
	left_alu: entity work.channel_arith_prof
		generic map( data_width => 16 )
		port map(
			clk       => clk_in,
			reset_n   => reset_n,
			enable    => enable,
			sample_en => clk_en_LRC_rising_sig, -- wire from codec_interface_ext

			op_vec    => IOM_left_op,
			sat_en    => IOM_left_sat,
			gain_vec  => IOM_left_gain,

			L_in      => PO_left_sig,  -- captured left sample
			R_in      => PO_right_sig, -- captured right sample

			Y_out     => PI_left_sig,  -- goes back to PISO
			P_Sat     => left_P_Sat,
			N_Sat     => left_N_Sat,
			L_H       => left_L_H,
			H_L       => left_H_L
		);

    -- Instantiate right channel arithmetic
	right_alu: entity work.channel_arith_prof
		generic map( data_width => 16 )
		port map(
			clk       => clk_in,
			reset_n   => reset_n,
			enable    => enable,
			sample_en => clk_en_LRC_rising_sig,

			op_vec    => IOM_right_op,
			sat_en    => IOM_right_sat,
			gain_vec  => IOM_right_gain,

			L_in      => PO_left_sig,
			R_in      => PO_right_sig,

			Y_out     => PI_right_sig,
			P_Sat     => right_P_Sat,
			N_Sat     => right_N_Sat,
			L_H       => right_L_H,
			H_L       => right_H_L
		);

end rtl;

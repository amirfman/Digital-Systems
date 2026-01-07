-- channel_arith_prof.vhd
-- Channel Arithmetic Unit based on professor's ALU example (adapted for Lab-3)
library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.numeric_std.all;

entity channel_arith_prof is
    generic (
        data_width : natural := 16  
    );
    port (
        clk        : in  std_logic;  -- FPGA system clock (clk_in)
        reset_n    : in  std_logic;  -- active low reset
        enable     : in  std_logic;  -- global enable
        sample_en  : in  std_logic;  -- single-cycle pulse at LRC rising (from lab2)

        -- Controls (IOM)
        op_vec     : in  std_logic_vector(2 downto 0); -- op code (see mapping below)
        sat_en     : in  std_logic;                    -- 1 = saturation enabled
        gain_vec   : in  std_logic_vector(1 downto 0); -- 00=x1,01=x2,10=/2,11=/4

        -- Parallel inputs from SIPO (signed 2's complement)
        L_in       : in  std_logic_vector(data_width-1 downto 0);
        R_in       : in  std_logic_vector(data_width-1 downto 0);

        -- Parallel output to PISO (stable at sample boundary)
        Y_out      : out std_logic_vector(data_width-1 downto 0);

        -- Status pulses (one sample wide, asserted when sample_en occurs)
        P_Sat      : out std_logic;
        N_Sat      : out std_logic;
        L_H        : out std_logic;
        H_L        : out std_logic
    );
end entity;

architecture rtl of channel_arith_prof is

    -- reuse the professor-style ALU signals / constants
    signal ALU_a   : signed(data_width-1 downto 0); -- operand a
    signal ALU_b   : signed(data_width-1 downto 0); -- operand b
    signal ALU_result : signed(data_width-1 downto 0);
    signal ALU_operation : natural range 0 to 7 := 0; -- up to 8 possible ALU operations
    signal ALU_flag_saturation      : std_logic := '0'; -- ALU internal saturation flag
    signal ALU_flag_negate_error    : std_logic := '0';
    signal ALU_flag_unknown_operation : std_logic := '0'; -- '111' op_vec reserved case (NOP)
    signal ALU_pos_sat, ALU_neg_sat : std_logic := '0';

    -- professor constants (same names as example)
    constant NOP : natural := 0;    -- no operation, sets ALU_result to zero
    constant ADD : natural := 1;    -- add, ALU_result = A + B
    constant SUB : natural := 2;    -- subtract, ALU_result = A - B
    constant MUL : natural := 3;    -- multiply (not used in your op_vec mapping)
    constant NGA : natural := 4;    -- negate A (ALU_result = -A)
    constant CPA : natural := 5;    -- copy A (ALU_result = A)

    constant Zerostring : signed(data_width-2 downto 0) := (others => '0'); -- useful for ADD/SUB saturation
    constant Onesstring  : signed(data_width-2 downto 0) := (others => '1'); -- useful for ADD/SUB saturation

    -- barrel shifter signals (shift-right only)
    signal BRL_data_in  : signed(data_width-1 downto 0);
    signal BRL_data_out : signed(data_width-1 downto 0);
    signal BRL_shift_amount : natural range 0 to data_width := 0;

    -- registers for sample alignment and status
    signal Y_reg, Y_prev : signed(data_width-1 downto 0) := (others => '0');

    -- temporary wide signals for gain and overflow detection
    signal wide_shifted : signed(data_width+1 downto 0); -- allow detect overflow on x2
    signal result_after_gain : signed(data_width-1 downto 0);
    signal P_Sat_c, N_Sat_c  : std_logic;  -- combinational saturation flags

    -- status registers (sample aligned)
    signal P_Sat_r, N_Sat_r, L_H_r, H_L_r : std_logic := '0';

begin

    ----------------------------------------------------------------
    -- Map op_vec to ALU_operation and assign ALU_a / ALU_b accordingly.
    -- OP encoding (professor mapping used):
    -- op_vec 000 => L + R  -> ADD (A=L, B=R)
    --       001 => L - R  -> SUB (A=L, B=R)
    --       010 => R - L  -> SUB (A=R, B=L)
    --       011 => L      -> CPA (A=L)
    --       100 => R      -> CPA (A=R)
    --       101 => -L     -> NGA (A=L)
    --       110 => -R     -> NGA (A=R)
    --       111 => NOP
    ----------------------------------------------------------------
    map_ops: process(op_vec, L_in, R_in)
    begin
        -- default
        ALU_a         <= (others => '0');
        ALU_b         <= (others => '0');
        ALU_operation <= NOP;

        case op_vec is
            when "000" =>  -- L + R
                ALU_a         <= signed(L_in);
                ALU_b         <= signed(R_in);
                ALU_operation <= ADD;

            when "001" =>  -- L - R
                ALU_a         <= signed(L_in);
                ALU_b         <= signed(R_in);
                ALU_operation <= SUB;

            when "010" =>  -- R - L
                ALU_a         <= signed(R_in);
                ALU_b         <= signed(L_in);
                ALU_operation <= SUB;

            when "011" =>  -- L
                ALU_a         <= signed(L_in);
                ALU_operation <= CPA;

            when "100" =>  -- R
                ALU_a         <= signed(R_in);
                ALU_operation <= CPA;

            when "101" =>  -- -L
                ALU_a         <= signed(L_in);
                ALU_operation <= NGA;

            when "110" =>  -- -R
                ALU_a         <= signed(R_in);
                ALU_operation <= NGA;

            when others => -- "111" => NOP
                ALU_operation <= NOP;
        end case;
    end process map_ops;

    ----------------------------------------------------------------
    -- ALU core (professor style, extended for sat_en + directional flags)
    ----------------------------------------------------------------
    ALU_proc: process(all)
        variable sum  : signed(data_width downto 0); -- one bit larger
        variable prod : signed(2*data_width-1 downto 0); -- multiplication doubles amount of bits
    begin
        -- defaults
        ALU_result               <= to_signed(0, data_width);
        ALU_flag_saturation      <= '0';
        ALU_flag_negate_error    <= '0';
        ALU_flag_unknown_operation <= '0';
        ALU_pos_sat              <= '0';
        ALU_neg_sat              <= '0';

        case ALU_operation is
            when NOP =>
                null;

            when ADD =>
                sum := (ALU_a(data_width-1) & ALU_a) + (ALU_b(data_width-1) & ALU_b);
                if sat_en = '1' then
                    -- saturated add
                    if sum(data_width) = sum(data_width-1) then -- no overflow
                        ALU_result <= sum(data_width-1 downto 0);
                    elsif sum(data_width) = '1' then           -- negative saturation
                        ALU_result          <= '1' & Zerostring;
                        ALU_flag_saturation <= '1';
                        ALU_neg_sat         <= '1';
                    else                                       -- positive saturation
                        ALU_result          <= '0' & Onesstring;
                        ALU_flag_saturation <= '1';
                        ALU_pos_sat         <= '1';
                    end if;
                else
                    -- unsaturated add (wrap-around)
                    ALU_result <= sum(data_width-1 downto 0);
                end if;

            when SUB =>
                sum := (ALU_a(data_width-1) & ALU_a) - (ALU_b(data_width-1) & ALU_b);
                if sat_en = '1' then
                    -- saturated subtract
                    if sum(data_width) = sum(data_width-1) then
                        ALU_result <= sum(data_width-1 downto 0);
                    elsif sum(data_width) = '1' then           -- negative saturation
                        ALU_result          <= '1' & Zerostring;
                        ALU_flag_saturation <= '1';
                        ALU_neg_sat         <= '1';
                    else                                       -- positive saturation
                        ALU_result          <= '0' & Onesstring;
                        ALU_flag_saturation <= '1';
                        ALU_pos_sat         <= '1';
                    end if;
                else
                    -- unsaturated subtract (wrap-around)
                    ALU_result <= sum(data_width-1 downto 0);
                end if;

            when MUL =>
                prod       := ALU_a * ALU_b;
                ALU_result <= prod(2*data_width-2 downto data_width-1);

            when NGA =>
                ALU_result <= - ALU_a;
                if ALU_a = ('1' & Zerostring) then
                    -- negate error (overflow); in saturated mode treat as negative saturation
                    ALU_flag_negate_error <= '1';
                    if sat_en = '1' then
                        ALU_neg_sat         <= '1';
                        ALU_flag_saturation <= '1';
                    end if;
                end if;

            when CPA =>
                ALU_result <= ALU_a;

            when others =>
                ALU_flag_unknown_operation <= '1';
                --report "unimplemented operation" severity note;
        end case;
    end process ALU_proc;

    ----------------------------------------------------------------
    -- Gain handling: use barrel shifter for right shifts (÷2, ÷4)
    -- For x2 we do an explicit left shift on a wider bus to detect overflow.
    ----------------------------------------------------------------

    BRL_data_in <= ALU_result;

    -- shift-right barrel (professor's style): handle /2 and /4
    barrel_shift: process(all)
        variable pseudo_shift_reg: signed(2*data_width -1 downto 0);
    begin
        pseudo_shift_reg := resize(BRL_data_in, data_width*2);
        -- default: no shift (x1)
        BRL_data_out    <= pseudo_shift_reg(data_width + 0 - 1 downto 0 + 0);
        BRL_shift_amount <= 0;

        case gain_vec is
            when "00" =>  -- x1
                BRL_shift_amount <= 0;
                BRL_data_out     <= pseudo_shift_reg(data_width-1 downto 0);
            when "10" =>  -- /2
                BRL_shift_amount <= 1;
                BRL_data_out     <= pseudo_shift_reg(data_width + 1 - 1 downto 1);
            when "11" =>  -- /4
                BRL_shift_amount <= 2;
                BRL_data_out     <= pseudo_shift_reg(data_width + 2 - 1 downto 2);
            when others => -- treat as x1
                BRL_shift_amount <= 0;
                BRL_data_out     <= pseudo_shift_reg(data_width-1 downto 0);
        end case;
    end process barrel_shift;

    -- handle x2 (left shift) with extended width to detect overflow for saturation
    gain_proc: process(all)
        variable extended : signed(data_width+1 downto 0);
        variable clipped  : signed(data_width-1 downto 0);
        constant MAXV : integer := 2**(data_width-1) - 1;
        constant MINV : integer := - (2**(data_width-1));
    begin
        -- default
        result_after_gain <= (others => '0');
        P_Sat_c           <= '0';
        N_Sat_c           <= '0';

        if gain_vec = "01" then  -- x2: left shift
            extended := resize(ALU_result, extended'length);
            extended := shift_left(extended, 1); -- x2
            wide_shifted <= extended;

            -- saturation or wrap:
            if sat_en = '1' then
                if extended > to_signed(MAXV, extended'length) then
                    clipped := to_signed(MAXV, data_width);
                    P_Sat_c <= '1';
                elsif extended < to_signed(MINV, extended'length) then
                    clipped := to_signed(MINV, data_width);
                    N_Sat_c <= '1';
                else
                    clipped := resize(extended, data_width);
                end if;
            else
                clipped := resize(extended, data_width);
            end if;
            result_after_gain <= clipped;
        else
            -- use BRL_data_out result (covers x1, /2, /4)
            if sat_en = '1' then
                -- check BRL_data_out against range
                if BRL_data_out > to_signed(2**(data_width-1)-1, BRL_data_out'length) then
                    result_after_gain <= to_signed(2**(data_width-1)-1, data_width);
                    P_Sat_c           <= '1';
                elsif BRL_data_out < to_signed(- (2**(data_width-1)), BRL_data_out'length) then
                    result_after_gain <= to_signed(- (2**(data_width-1)), data_width);
                    N_Sat_c           <= '1';
                else
                    result_after_gain <= resize(BRL_data_out, data_width);
                end if;
            else
                result_after_gain <= resize(BRL_data_out, data_width);
            end if;
        end if;

        -- combine with ALU-stage saturation information
        if ALU_pos_sat = '1' then
            P_Sat_c <= '1';
        end if;
        if ALU_neg_sat = '1' then
            N_Sat_c <= '1';
        end if;
    end process;

    ----------------------------------------------------------------
    -- Output register and status generation (sample aligned)
    -- Use sample_en (tie to clk_en_LRC_rising from codec_interface)
    ----------------------------------------------------------------
    ----------------------------------------------------------------
    -- Output register and status generation (sample aligned)
    -- Use sample_en (tie to clk_en_LRC_rising from codec_interface)
    ----------------------------------------------------------------
    out_reg: process(clk, reset_n)
        variable old_Y : signed(data_width-1 downto 0);
    begin
        if reset_n = '0' then
            Y_reg   <= (others => '0');
            Y_prev  <= (others => '0');
            P_Sat_r <= '0';
            N_Sat_r <= '0';
            L_H_r   <= '0';
            H_L_r   <= '0';
        elsif rising_edge(clk) then
            if enable = '1' then
                if sample_en = '1' then
                    -- capture previous Y_reg in a variable for this cycle
                    old_Y := Y_reg;

                    -- update registers
                    Y_prev <= old_Y;              -- "previous" sample
                    Y_reg  <= result_after_gain;  -- current sample
       

                    -- zero-cross detection using *old* Y and new result
                    if (old_Y <= to_signed(0, data_width)) and
                       (result_after_gain > to_signed(0, data_width)) then
                        L_H_r <= '1';
                    else
                        L_H_r <= '0';
                    end if;

                    if (old_Y >= to_signed(0, data_width)) and
                       (result_after_gain < to_signed(0, data_width)) then
                        H_L_r <= '1';
                    else
                        H_L_r <= '0';
                    end if;

                    -- latch saturation flags for this sample
                    P_Sat_r <= P_Sat_c;
                    N_Sat_r <= N_Sat_c;

                else
                    -- clear single-sample pulses outside sample boundary
                    P_Sat_r <= '0';
                    N_Sat_r <= '0';
                    L_H_r   <= '0';
                    H_L_r   <= '0';
                end if;
            end if;
        end if;
    end process out_reg;


    -- drive outputs
    Y_out <= std_logic_vector(Y_reg);
    P_Sat <= P_Sat_r;
    N_Sat <= N_Sat_r;
    L_H   <= L_H_r;
    H_L   <= H_L_r;
    
end architecture;

`default_nettype none
`include "mtr_isa_defs.vh"

// METRONOME-FI Generic Bit-Time Unit (BTU)
// - Bresenham fractional bit timer (PERIOD[15:0] + FRAC[7:0]/256)
// - Line Coder TX/RX: 00=NRZ, 01=NRZI-toggle-on-0 (USB), 10=NRZI-toggle-on-1, 11=Manchester (10BASE-T)
// - Programmable Bit-Stuffer/Unstuffer: mode 0=after N ones (USB), mode 1=after N identical bits (CAN/HDLC)
// - Differential J/K/SE0 symbol generator + edge-resynchronized DPLL sampler
module mtr_btu (
    input  wire        clk,
    input  wire        rst_n,

    // CSR Configuration
    input  wire [15:0] cfg_period,     // Cycles per bit (e.g., 40 for 1.5M USB, 6 for 10M Eth)
    input  wire [7:0]  cfg_frac,       // Fractional /256 Bresenham increment
    input  wire [1:0]  cfg_line_mode,  // 00:NRZ, 01:NRZI(0-tog), 10:NRZI(1-tog), 11:Manchester
    input  wire        cfg_pol,        // Polarity / J-state select
    input  wire        cfg_diff_en,    // 1: differential pair (D+/D-), 0: single-ended
    input  wire        cfg_stuff_en,   // 1: allow bit-stuffing when mods[1]=1
    input  wire        cfg_stuff_mode, // 0: N ones (USB), 1: N identical bits (CAN/HDLC)
    input  wire [2:0]  cfg_stuff_n,    // Run threshold (3..7; e.g., 6 for USB, 5 for CAN)
    input  wire [15:0] cfg_rx_ph,      // NRZ/NRZI RX sample point in cycles (e.g., period/2)

    // Lane SYS BTU_CTL interface (act: 0=reset, 1=drive_en, 2=drive_rel, 3=rx_arm)
    input  wire        ctl_en,
    input  wire [3:0]  ctl_act,

    // Lane TXB / RXB handshake
    input  wire        txb_req,
    input  wire [2:0]  txb_src,
    input  wire [3:0]  txb_mods,       // [0]=crc, [1]=stuff, [2]=code
    input  wire        txb_osr_bit,
    output wire        txb_ready,

    input  wire        rxb_req,
    input  wire [3:0]  rxb_mods,       // [0]=crc, [1]=unstuff
    output wire        rxb_valid,
    output wire        rxb_bit,

    // Lane WAIT / JMP status outputs
    output reg         btu_tick,
    output reg         btu_rxerr,
    output reg         btu_eop,

    // Direct streaming hook to mtr_crc
    output wire        crc_feed_en,
    output wire        crc_feed_bit,
    output wire        crc_shift_en,
    input  wire        crc_bit_in,

    // Physical pin-fabric connections (from synchronized inputs / to lane output mux)
    input  wire        rx_dp,
    input  wire        rx_dm,
    output reg         tx_drive_en,
    output reg         tx_dp,
    output reg         tx_dm
);
    wire [15:0] safe_period = (cfg_period < 16'd2) ? 16'd2 : cfg_period;
    wire [15:0] half_period = safe_period >> 1;

    wire j_dp = ~cfg_pol;
    wire j_dm =  cfg_pol;
    wire k_dp =  cfg_pol;
    wire k_dm = ~cfg_pol;

    // -------------------------------------------------------------------------
    // 1. Free-Running Bresenham Tick Generator (for WAIT BTU_TICK)
    // -------------------------------------------------------------------------
    reg [15:0] tick_cnt;
    reg [7:0]  tick_frac;
    wire [8:0] tick_frac_sum = {1'b0, tick_frac} + {1'b0, cfg_frac};

    always @(posedge clk) begin
        if (!rst_n || (ctl_en && ctl_act == 4'd0)) begin
            tick_cnt  <= 16'd1;
            tick_frac <= 8'd0;
            btu_tick  <= 1'b0;
        end else if (tick_cnt <= 16'd1) begin
            tick_cnt  <= safe_period + {15'd0, tick_frac_sum[8]};
            tick_frac <= tick_frac_sum[7:0];
            btu_tick  <= 1'b1;
        end else begin
            tick_cnt  <= tick_cnt - 16'd1;
            btu_tick  <= 1'b0;
        end
    end

    // -------------------------------------------------------------------------
    // 2. TX Engine: Line Coder + Bit-Stuffer + Differential Symbol Driver
    // -------------------------------------------------------------------------
    reg        tx_busy;
    reg [15:0] tx_cnt;
    reg [7:0]  tx_frac_acc;
    reg        tx_nrzi;
    reg        tx_sym_b;        // Second-half symbol for Manchester
    reg        tx_is_manch;
    reg        tx_stuff_pend;
    reg        tx_stuff_bit;
    reg        tx_stuff_code;
    reg [2:0]  tx_run_cnt;
    reg        tx_last_raw;

    wire       tx_slot_end = tx_busy && (tx_cnt <= 16'd1);
    wire [8:0] tx_frac_sum = {1'b0, tx_frac_acc} + {1'b0, cfg_frac};
    wire [15:0] tx_next_per = safe_period + {15'd0, tx_frac_sum[8]};

    // Stall lane for 1 bit slot automatically whenever a stuffed bit is pending
    assign txb_ready = !tx_stuff_pend && (!tx_busy || tx_slot_end);

    wire tx_accept = txb_req && txb_ready;
    wire tx_is_sym = txb_src[2]; // 4:SYM_J, 5:SYM_K, 6:SYM_SE0, 7:IDLE

    reg tx_raw_bit;
    always @(*) begin
        case (txb_src)
            3'd`TXB_SRC_OSR:     tx_raw_bit = txb_osr_bit;
            3'd`TXB_SRC_ZERO:    tx_raw_bit = 1'b0;
            3'd`TXB_SRC_ONE:     tx_raw_bit = 1'b1;
            3'd`TXB_SRC_CRC_BIT: tx_raw_bit = crc_bit_in;
            default:             tx_raw_bit = 1'b0;
        endcase
    end

    // Compute encoded half-symbols for a given data bit + code enable
    wire tx_launch_stuff = tx_slot_end && tx_stuff_pend;
    wire enc_raw         = tx_launch_stuff ? tx_stuff_bit  : tx_raw_bit;
    wire enc_code        = tx_launch_stuff ? tx_stuff_code : txb_mods[2];

    reg enc_a, enc_b, enc_nrzi_next, enc_manch;
    always @(*) begin
        enc_nrzi_next = tx_nrzi;
        enc_manch     = 1'b0;
        if (!enc_code || cfg_line_mode == 2'b00) begin
            enc_a = enc_raw ^ cfg_pol;
            enc_b = enc_a;
        end else if (cfg_line_mode == 2'b01) begin
            // NRZI toggle on 0 (USB)
            enc_nrzi_next = enc_raw ? tx_nrzi : ~tx_nrzi;
            enc_a         = enc_nrzi_next;
            enc_b         = enc_nrzi_next;
        end else if (cfg_line_mode == 2'b10) begin
            // NRZI toggle on 1
            enc_nrzi_next = enc_raw ? ~tx_nrzi : tx_nrzi;
            enc_a         = enc_nrzi_next;
            enc_b         = enc_nrzi_next;
        end else begin
            // Manchester: first half = raw ^ pol, second half = ~(raw ^ pol)
            enc_a     = enc_raw ^ cfg_pol;
            enc_b     = ~enc_a;
            enc_manch = 1'b1;
        end
    end

    // Bit-stuffer next-state
    wire [2:0] tx_run_inc = tx_run_cnt + 3'd1;

    always @(posedge clk) begin
        if (!rst_n || (ctl_en && ctl_act == 4'd0)) begin
            tx_drive_en   <= 1'b0;
            tx_busy       <= 1'b0;
            tx_cnt        <= 16'd0;
            tx_frac_acc   <= 8'd0;
            tx_nrzi       <= j_dp;
            tx_dp         <= j_dp;
            tx_dm         <= j_dm;
            tx_sym_b      <= j_dp;
            tx_is_manch   <= 1'b0;
            tx_stuff_pend <= 1'b0;
            tx_stuff_bit  <= 1'b0;
            tx_stuff_code <= 1'b0;
            tx_run_cnt    <= 3'd0;
            tx_last_raw   <= 1'b0;
        end else begin
            if (ctl_en && ctl_act == 4'd1) tx_drive_en <= 1'b1;
            if (ctl_en && ctl_act == 4'd2) tx_drive_en <= 1'b0;

            if (tx_launch_stuff) begin
                // Emit automatic stuffed bit for 1 full bit period
                tx_busy       <= 1'b1;
                tx_cnt        <= tx_next_per;
                tx_frac_acc   <= tx_frac_sum[7:0];
                tx_nrzi       <= enc_nrzi_next;
                tx_dp         <= enc_a;
                tx_dm         <= cfg_diff_en ? ~enc_a : 1'b0;
                tx_sym_b      <= enc_b;
                tx_is_manch   <= enc_manch;
                tx_stuff_pend <= 1'b0;
                tx_last_raw   <= tx_stuff_bit;
                tx_run_cnt    <= cfg_stuff_mode ? 3'd1 : 3'd0;
            end else if (tx_accept) begin
                tx_busy     <= 1'b1;
                tx_cnt      <= tx_next_per;
                tx_frac_acc <= tx_frac_sum[7:0];
                if (tx_is_sym) begin
                    tx_is_manch   <= 1'b0;
                    tx_stuff_pend <= 1'b0;
                    tx_run_cnt    <= 3'd0;
                    case (txb_src)
                        3'd`TXB_SRC_SYM_J, 3'd`TXB_SRC_IDLE: begin
                            tx_dp   <= j_dp;
                            tx_dm   <= j_dm;
                            tx_nrzi <= j_dp;
                        end
                        3'd`TXB_SRC_SYM_K: begin
                            tx_dp   <= k_dp;
                            tx_dm   <= k_dm;
                            tx_nrzi <= k_dp;
                        end
                        3'd`TXB_SRC_SYM_SE0: begin
                            tx_dp   <= 1'b0;
                            tx_dm   <= 1'b0;
                        end
                        default: ;
                    endcase
                end else begin
                    tx_nrzi     <= enc_nrzi_next;
                    tx_dp       <= enc_a;
                    tx_dm       <= cfg_diff_en ? ~enc_a : 1'b0;
                    tx_sym_b    <= enc_b;
                    tx_is_manch <= enc_manch;
                    tx_last_raw <= tx_raw_bit;

                    if (cfg_stuff_en && txb_mods[1] && (cfg_stuff_n != 3'd0)) begin
                        if (!cfg_stuff_mode) begin
                            // USB mode: stuff 0 after N consecutive 1s
                            if (tx_raw_bit) begin
                                if (tx_run_inc >= cfg_stuff_n) begin
                                    tx_stuff_pend <= 1'b1;
                                    tx_stuff_bit  <= 1'b0;
                                    tx_stuff_code <= txb_mods[2];
                                    tx_run_cnt    <= 3'd0;
                                end else begin
                                    tx_run_cnt    <= tx_run_inc;
                                end
                            end else begin
                                tx_run_cnt <= 3'd0;
                            end
                        end else begin
                            // CAN/HDLC mode: stuff ~bit after N identical bits
                            if ((tx_run_cnt == 3'd0) || (tx_raw_bit != tx_last_raw)) begin
                                tx_run_cnt <= 3'd1;
                            end else if (tx_run_inc >= cfg_stuff_n) begin
                                tx_stuff_pend <= 1'b1;
                                tx_stuff_bit  <= ~tx_raw_bit;
                                tx_stuff_code <= txb_mods[2];
                                tx_run_cnt    <= 3'd0;
                            end else begin
                                tx_run_cnt    <= tx_run_inc;
                            end
                        end
                    end else begin
                        tx_run_cnt <= 3'd0;
                    end
                end
            end else if (tx_busy) begin
                if (tx_cnt <= 16'd1) begin
                    tx_busy <= 1'b0;
                    tx_cnt  <= 16'd0;
                end else begin
                    tx_cnt <= tx_cnt - 16'd1;
                    // Manchester mid-bit transition
                    if (tx_is_manch && ((tx_cnt - 16'd1) == half_period)) begin
                        tx_dp <= tx_sym_b;
                        tx_dm <= cfg_diff_en ? ~tx_sym_b : 1'b0;
                    end
                end
            end
        end
    end

    // -------------------------------------------------------------------------
    // 3. RX Engine: Edge-Resync DPLL + Line Decoder + Bit-Unstuffer + EOP/RXERR
    // -------------------------------------------------------------------------
    reg        rx_dp_prev;
    reg        rx_locked;
    reg [15:0] rx_cnt;
    reg [7:0]  rx_frac_acc;
    reg        rx_nrzi_prev;
    reg        rx_h1;
    reg        rx_expect_stuff;
    reg [2:0]  rx_run_cnt;
    reg        rx_last_raw;
    reg        rx_buf_valid;
    reg        rx_buf_bit;
    reg        rx_unstuff_en;

    wire       rx_se0  = cfg_diff_en && !rx_dp && !rx_dm;
    wire       rx_edge = (rx_dp != rx_dp_prev);

    wire [15:0] rx_ph1     = (safe_period >= 16'd4) ? (safe_period >> 2) : 16'd1;
    wire [15:0] rx_ph2     = half_period + rx_ph1;
    wire [15:0] rx_nrz_ph  = (cfg_rx_ph == 16'd0) ? half_period : cfg_rx_ph;
    wire [8:0]  rx_fsum    = {1'b0, rx_frac_acc} + {1'b0, cfg_frac};
    wire [15:0] rx_eff_per = safe_period + {15'd0, rx_fsum[8]};

    wire        rx_manch_mode = (cfg_line_mode == 2'b11);
    wire        rx_manch_win  = (rx_cnt >= rx_ph2);                // Blank out half-bit boundary edges
    wire        rx_manch_tmo  = (rx_cnt >= (safe_period + rx_ph1 + 16'd1));
    wire        rx_manch_hit  = rx_manch_mode && rx_edge && (!rx_locked || rx_manch_win);
    wire        rx_do_resync  = !rx_manch_mode && rx_edge && !rx_se0 && (rx_cnt > 16'd1);

    wire        rx_sample_now = !rx_manch_mode && rx_locked && (rx_cnt == rx_nrz_ph);

    reg rx_dec_bit;
    always @(*) begin
        case (cfg_line_mode)
            2'b00:   rx_dec_bit = rx_dp ^ cfg_pol;
            2'b01:   rx_dec_bit = (rx_dp == rx_nrzi_prev) ? 1'b1 : 1'b0;
            2'b10:   rx_dec_bit = (rx_dp == rx_nrzi_prev) ? 1'b0 : 1'b1;
            default: rx_dec_bit = rx_h1 ^ cfg_pol;
        endcase
    end

    wire       rx_consume  = rxb_req && rx_buf_valid;
    wire [2:0] rx_run_inc  = rx_run_cnt + 3'd1;

    assign rxb_valid    = rx_buf_valid;
    assign rxb_bit      = rx_buf_bit;

    // Shared CRC stream feed (TX data bit or RX consumed data bit)
    wire tx_crc_feed = tx_accept && !tx_is_sym && txb_mods[0];
    wire rx_crc_feed = rx_consume && rxb_mods[0];
    assign crc_feed_en  = tx_crc_feed || rx_crc_feed;
    assign crc_feed_bit = tx_crc_feed ? tx_raw_bit : rx_buf_bit;
    assign crc_shift_en = tx_accept && (txb_src == 3'd`TXB_SRC_CRC_BIT);

    always @(posedge clk) begin
        if (!rst_n || (ctl_en && (ctl_act == 4'd0 || ctl_act == 4'd3))) begin
            rx_dp_prev      <= j_dp;
            rx_locked       <= 1'b0;
            rx_cnt          <= 16'd0;
            rx_frac_acc     <= 8'd0;
            rx_nrzi_prev    <= j_dp;
            rx_h1           <= 1'b0;
            rx_expect_stuff <= 1'b0;
            rx_run_cnt      <= 3'd0;
            rx_last_raw     <= 1'b0;
            rx_buf_valid    <= 1'b0;
            rx_buf_bit      <= 1'b0;
            rx_unstuff_en   <= 1'b0;
            btu_rxerr       <= 1'b0;
            btu_eop         <= 1'b0;
        end else begin
            rx_dp_prev <= rx_dp;

            if (rxb_req)
                rx_unstuff_en <= rxb_mods[1];
            if (rx_consume)
                rx_buf_valid <= 1'b0;

            if (rx_manch_mode) begin
                if (rx_manch_hit) begin
                    // Mid-bit transition: first half (rx_dp_prev) ^ cfg_pol is the decoded bit
                    rx_locked    <= 1'b1;
                    rx_cnt       <= 16'd1;
                    btu_eop      <= 1'b0;
                    rx_buf_bit   <= rx_dp_prev ^ cfg_pol;
                    rx_buf_valid <= 1'b1;
                end else if (rx_locked) begin
                    if (rx_manch_tmo) begin
                        rx_locked <= 1'b0;
                        rx_cnt    <= 16'd0;
                        btu_eop   <= 1'b1;
                    end else begin
                        rx_cnt <= rx_cnt + 16'd1;
                    end
                end
            end else if (!rx_locked) begin
                if (rx_edge && !rx_se0) begin
                    rx_locked <= 1'b1;
                    rx_cnt    <= 16'd1;
                    btu_eop   <= 1'b0;
                end
            end else begin
                // Sample bit at configured phase
                if (rx_sample_now) begin
                    if (rx_se0) begin
                        btu_eop   <= 1'b1;
                        rx_locked <= 1'b0;
                        rx_cnt    <= 16'd0;
                    end else begin
                        rx_nrzi_prev <= rx_dp;
                        if (rx_manch_mode && (rx_h1 == rx_dp)) begin
                            btu_rxerr <= 1'b1;
                        end else if (cfg_stuff_en && (rxb_req ? rxb_mods[1] : rx_unstuff_en) && (cfg_stuff_n != 3'd0) && rx_expect_stuff) begin
                            // Verify & drop stuffed bit
                            if ((!cfg_stuff_mode && rx_dec_bit != 1'b0) ||
                                ( cfg_stuff_mode && rx_dec_bit == rx_last_raw)) begin
                                btu_rxerr <= 1'b1;
                            end
                            rx_expect_stuff <= 1'b0;
                            rx_last_raw     <= rx_dec_bit;
                            rx_run_cnt      <= cfg_stuff_mode ? 3'd1 : 3'd0;
                        end else begin
                            // Normal decoded data bit -> latch for RXB
                            rx_buf_bit   <= rx_dec_bit;
                            rx_buf_valid <= 1'b1;
                            rx_last_raw  <= rx_dec_bit;

                            if (cfg_stuff_en && (rxb_req ? rxb_mods[1] : rx_unstuff_en) && (cfg_stuff_n != 3'd0)) begin
                                if (!cfg_stuff_mode) begin
                                    if (rx_dec_bit) begin
                                        if (rx_run_inc >= cfg_stuff_n) begin
                                            rx_expect_stuff <= 1'b1;
                                            rx_run_cnt      <= 3'd0;
                                        end else begin
                                            rx_run_cnt      <= rx_run_inc;
                                        end
                                    end else begin
                                        rx_run_cnt <= 3'd0;
                                    end
                                end else begin
                                    if ((rx_run_cnt == 3'd0) || (rx_dec_bit != rx_last_raw)) begin
                                        rx_run_cnt <= 3'd1;
                                    end else if (rx_run_inc >= cfg_stuff_n) begin
                                        rx_expect_stuff <= 1'b1;
                                        rx_run_cnt      <= 3'd0;
                                    end else begin
                                        rx_run_cnt      <= rx_run_inc;
                                    end
                                end
                            end else begin
                                rx_run_cnt <= 3'd0;
                            end
                        end
                    end
                end

                // DPLL counter advance / edge resync (keep advancing during SE0 so EOP samples)
                if (rx_do_resync) begin
                    rx_cnt <= 16'd1;
                end else if (rx_cnt >= rx_eff_per) begin
                    rx_cnt      <= 16'd1;
                    rx_frac_acc <= rx_fsum[7:0];
                end else begin
                    rx_cnt <= rx_cnt + 16'd1;
                end
            end
        end
    end
endmodule
`default_nettype wire

`default_nettype none

// METRONOME-FI TAPE: 60 MHz On-Chip Timestamped Logic Analyzer (512x32 SRAM)
// Record format: {delta[12:0], pins[18:0]}
//   pins[18:0] = {ext_out[5:0], ext_in[4:0], uio_in[7:0]}
//   delta == 13'h1FFF marks a timestamp continuation (8191 cycles elapsed with no edge)
module mtr_tape (
    input  wire        clk,
    input  wire        rst_n,

    input  wire [18:0] live_pins,
    input  wire        fault_active,
    input  wire        lane_trace_mark,

    // CSR Control & Trigger Configuration
    input  wire        cfg_arm,          // 1: arm/capture, 0: idle/host owns SRAM
    input  wire        cfg_clear,        // 1-cycle pulse: reset pointers & status
    input  wire [1:0]  cfg_trig_mode,    // 00: immediate, 01: pattern/mask, 10: fault_active, 11: TRACE_MARK
    input  wire [18:0] cfg_trig_mask,    // 1 = compare pin in pattern mode
    input  wire [18:0] cfg_trig_val,     // expected level in pattern mode
    input  wire [8:0]  cfg_post_cnt,     // records to capture after trigger (1..511)

    // Status readback
    output reg         triggered,
    output reg         done,
    output reg         wrapped,
    output reg  [8:0]  wr_ptr,
    output reg  [8:0]  trig_ptr,

    // Write interface to u_sram_tape
    output wire        tape_active,
    output wire        sram_we,
    output wire [8:0]  sram_addr,
    output wire [31:0] sram_din
);
    reg [18:0] prev_pins;
    reg [12:0] delta_cnt;
    reg [8:0]  post_rem;
    reg        first_sample;

    assign tape_active = cfg_arm && !done;

    wire pin_changed  = (live_pins != prev_pins);
    wire delta_ovf    = (delta_cnt == 13'h1FFF);
    wire trig_pat_hit = ((live_pins & cfg_trig_mask) == (cfg_trig_val & cfg_trig_mask));

    reg trig_now;
    always @(*) begin
        case (cfg_trig_mode)
            2'b00:   trig_now = 1'b1;
            2'b01:   trig_now = trig_pat_hit;
            2'b10:   trig_now = fault_active;
            default: trig_now = lane_trace_mark;
        endcase
    end

    wire do_record = tape_active && (first_sample || pin_changed || delta_ovf || (trig_now && !triggered));

    assign sram_we   = do_record;
    assign sram_addr = wr_ptr;
    assign sram_din  = {delta_cnt, live_pins};

    always @(posedge clk) begin
        if (!rst_n || cfg_clear) begin
            prev_pins    <= 19'd0;
            delta_cnt    <= 13'd0;
            wr_ptr       <= 9'd0;
            trig_ptr     <= 9'd0;
            post_rem     <= 9'd0;
            triggered    <= 1'b0;
            done         <= 1'b0;
            wrapped      <= 1'b0;
            first_sample <= 1'b1;
        end else if (tape_active) begin
            prev_pins <= live_pins;

            if (!triggered && trig_now) begin
                triggered <= 1'b1;
                trig_ptr  <= wr_ptr;
                post_rem  <= (cfg_post_cnt == 9'd0) ? 9'd1 : cfg_post_cnt;
            end

            if (do_record) begin
                first_sample <= 1'b0;
                delta_cnt    <= 13'd0;
                wr_ptr       <= wr_ptr + 9'd1;
                if (wr_ptr == 9'h1FF)
                    wrapped <= 1'b1;

                if (triggered) begin
                    if (post_rem <= 9'd1) begin
                        done     <= 1'b1;
                        post_rem <= 9'd0;
                    end else begin
                        post_rem <= post_rem - 9'd1;
                    end
                end
            end else begin
                delta_cnt <= delta_cnt + 13'd1;
            end
        end
    end

`ifdef FORMAL
    reg f_past_valid = 1'b0;
    always @(posedge clk) f_past_valid <= 1'b1;
    always @(*) if (!f_past_valid) assume (!rst_n);

    always @(posedge clk) begin
        // P1: Never write to SRAM when disarmed or after capture completes (TC5 host-read safety)
        if (!cfg_arm || done) begin
            assert (!tape_active);
            assert (!sram_we);
        end
        if (f_past_valid) begin
            // P2: Reset or clear cleanly zeroes pointers & flags
            if ($past(!rst_n || cfg_clear)) begin
                assert (wr_ptr == 9'd0 && trig_ptr == 9'd0 && !triggered && !done && !wrapped);
            end
            // P3: Once done, wr_ptr stays frozen until clear/reset
            if ($past(rst_n && !cfg_clear && done)) begin
                assert (done && wr_ptr == $past(wr_ptr));
            end
        end
    end
`endif
endmodule
`default_nettype wire

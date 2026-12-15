`default_nettype none

// METRONOME-FI Pin Fabric:
// - 2-FF input synchronizers + optional 3-tap majority glitch filter on P0..P12
// - Per-pin edge flags (rise/fall) shared across lanes
// - Registered push-pull / wired-AND open-drain output stage (TC3-compliant)
// - Inline unidirectional BRIDGE + cycle-exact Silicon Fault Injector
module mtr_pinfab (
    input  wire        clk,
    input  wire        rst_n,

    // Tiny Tapeout physical protocol pads (host uses ui_in[2:0], uo_out[1:0])
    input  wire [7:0]  uio_in,
    input  wire [4:0]  ext_in,        // ui_in[7:3] -> P8..P12
    output reg  [7:0]  uio_out,       // P0..P7
    output reg  [7:0]  uio_oe,        // P0..P7 (forced 0 on rst_n == 0)
    output reg  [5:0]  ext_out,       // uo_out[7:2] -> P13..P18

    // Synchronized inputs & edge flags to lanes + TAPE
    output wire [12:0] pin_sync,      // P0..P12
    output wire [12:0] pin_rise,
    output wire [12:0] pin_fall,

    // Lane 0 and Lane 1 drive buses (covering 14 output-capable pins: P0..P7, P13..P18)
    input  wire [13:0] l0_out,
    input  wire [13:0] l0_oe,
    input  wire [13:0] l1_out,
    input  wire [13:0] l1_oe,

    // CSR configuration
    input  wire [7:0]  cfg_od_en,     // Open-drain mode for P0..P7
    input  wire [12:0] cfg_filt_en,   // 3-tap majority glitch filter enable
    input  wire [13:0] cfg_owner_l1,  // 0 = Lane 0 owns pin, 1 = Lane 1 owns pin (push-pull)

    // Inline Bridge + Fault Injector CSRs & Lane trigger
    input  wire        cfg_bridge_en,
    input  wire [3:0]  cfg_bridge_src,// Input pin index (0..12) to forward
    input  wire [3:0]  cfg_bridge_dst,// Output index (0..13 -> P0..P7 or P13..P18)
    input  wire [1:0]  cfg_flt_mode,  // 00: off, 01: flip, 10: force 0, 11: force 1
    input  wire [3:0]  cfg_flt_pin,   // Target output index (0..13)
    input  wire [7:0]  cfg_flt_dur,   // Fault duration in 60 MHz cycles (1..255)
    input  wire        fault_fire,    // 1-cycle pulse from Lane SYS FAULT or host
    output wire        fault_active
);
    // 1. Input synchronization (2-FF) + optional 3-tap majority glitch filter
    wire [12:0] raw_in = {ext_in, uio_in};
    reg  [12:0] sync1, sync2, sync3, filt_prev;

    always @(posedge clk) begin
        if (!rst_n) begin
            sync1     <= 13'd0;
            sync2     <= 13'd0;
            sync3     <= 13'd0;
            filt_prev <= 13'd0;
        end else begin
            sync1     <= raw_in;
            sync2     <= sync1;
            sync3     <= sync2;
            filt_prev <= pin_sync;
        end
    end

    // Majority vote of (sync1, sync2, sync3) when filter enabled; else sync2
    wire [12:0] maj3 = (sync1 & sync2) | (sync2 & sync3) | (sync1 & sync3);
    assign pin_sync  = (cfg_filt_en & maj3) | (~cfg_filt_en & sync2);
    assign pin_rise  = pin_sync & ~filt_prev;
    assign pin_fall  = ~pin_sync & filt_prev;

    // 2. Cycle-exact Fault Injector countdown timer
    reg [7:0] flt_cnt;
    assign fault_active = (flt_cnt != 8'd0) && (cfg_flt_mode != 2'b00);

    always @(posedge clk) begin
        if (!rst_n) begin
            flt_cnt <= 8'd0;
        end else if (fault_fire && (cfg_flt_mode != 2'b00)) begin
            flt_cnt <= (cfg_flt_dur == 8'd0) ? 8'd1 : cfg_flt_dur;
        end else if (flt_cnt != 8'd0) begin
            flt_cnt <= flt_cnt - 8'd1;
        end
    end

    // Bridge source bit (safely bounded to 0..12)
    wire bridge_bit = (cfg_bridge_src < 4'd13) ? pin_sync[cfg_bridge_src] : 1'b0;
    wire [13:0] od_en_14 = {6'd0, cfg_od_en};

    // 3. Output mux + wired-AND open-drain merge + fault injection + output flops
    integer i;
    reg [13:0] next_out;
    reg [13:0] next_oe;

    always @(*) begin
        for (i = 0; i < 14; i = i + 1) begin : gen_pin_mux
            reg val_base;
            reg oe_base;
            reg val_flt;
            reg oe_flt;

            // Step A: Owner / Bridge selection
            if (cfg_bridge_en && (cfg_bridge_dst == i[3:0])) begin
                val_base = bridge_bit;
                oe_base  = 1'b1;
            end else if (od_en_14[i]) begin
                // Wired-AND open-drain: either lane pulling 0 asserts OE
                val_base = 1'b0;
                oe_base  = (l0_oe[i] & ~l0_out[i]) | (l1_oe[i] & ~l1_out[i]);
            end else begin
                // Push-pull owner mux
                val_base = cfg_owner_l1[i] ? l1_out[i] : l0_out[i];
                oe_base  = cfg_owner_l1[i] ? l1_oe[i]  : l0_oe[i];
            end

            // Step B: Inline cycle-exact fault injection
            val_flt = val_base;
            oe_flt  = oe_base;
            if (fault_active && (cfg_flt_pin == i[3:0])) begin
                if (od_en_14[i]) begin
                    // Open-drain safe faults: never drive high (out stays 0)
                    case (cfg_flt_mode)
                        2'b01: oe_flt = ~oe_base; // Invert bus state (pull/release)
                        2'b10: oe_flt = 1'b1;     // Force bus low (e.g. I2C SCL stretch)
                        2'b11: oe_flt = 1'b0;     // Force release (drop ACK / pull)
                        default: oe_flt = oe_base;
                    endcase
                end else begin
                    case (cfg_flt_mode)
                        2'b01: val_flt = ~val_base; // Bit flip / clock glitch
                        2'b10: val_flt = 1'b0;      // Stuck 0 / dropped clock pulse
                        2'b11: val_flt = 1'b1;      // Stuck 1
                        default: val_flt = val_base;
                    endcase
                end
            end

            // Hard safety clamp for open-drain pins: out is strictly 0
            next_out[i] = (od_en_14[i]) ? 1'b0 : val_flt;
            next_oe[i]  = oe_flt;
        end
    end

    always @(posedge clk) begin
        if (!rst_n) begin
            uio_out <= 8'h00;
            uio_oe  <= 8'h00;
            ext_out <= 6'h00;
        end else begin
            uio_out <= next_out[7:0];
            uio_oe  <= next_oe[7:0];
            ext_out <= next_out[13:8];
        end
    end
endmodule
`default_nettype wire

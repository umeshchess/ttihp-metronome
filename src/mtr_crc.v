`default_nettype none
`include "mtr_isa_defs.vh"

// METRONOME-FI Generic 1..32-Bit Programmable CRC Engine
// Supports LSB-first reflected (cfg_ref=1, pass reflected poly e.g. 0xA001 / 0xEDB88320)
// and MSB-first normal (cfg_ref=0, pass normal poly e.g. 0x8005 / 0x04C11DB7).
module mtr_crc (
    input  wire        clk,
    input  wire        rst_n,

    // CSR Configuration
    input  wire [31:0] cfg_poly,
    input  wire [31:0] cfg_init,
    input  wire [31:0] cfg_xorout,
    input  wire [31:0] cfg_residue,
    input  wire [5:0]  cfg_width,    // 1..32 (0 treated as 32)
    input  wire        cfg_ref,      // 1 = LSB-first reflected (USB/Ethernet), 0 = MSB-first

    // Lane CRC instruction interface
    input  wire        cmd_en,
    input  wire [2:0]  cmd_sub,
    input  wire [31:0] feed_data,

    // BTU bit-stream feed & serial CRC readout (for TXB CRC_BIT / RXB)
    input  wire        btu_feed_en,
    input  wire        btu_feed_bit,
    input  wire        btu_shift_en, // Advance serial CRC readout by 1 bit
    output wire        btu_crc_bit,  // Current output CRC bit (with XOROUT applied)

    // Lane status/value readback
    output wire [31:0] crc_value,
    output wire        crc_ok
);
    reg [31:0] state;
    reg [31:0] out_shift;

    wire [5:0]  eff_w = (cfg_width == 6'd0 || cfg_width > 6'd32) ? 6'd32 : cfg_width;
    wire [31:0] mask  = (eff_w == 6'd32) ? 32'hFFFF_FFFF : ((32'd1 << eff_w[4:0]) - 32'd1);
    wire [4:0]  msb_i = eff_w[4:0] - 5'd1;

    function [31:0] crc_step1;
        input [31:0] cur;
        input        din;
        input [31:0] poly;
        input [31:0] m;
        input [4:0]  top_i;
        input        ref_mode;
        reg          fb;
        begin
            if (ref_mode) begin
                fb        = cur[0] ^ din;
                crc_step1 = ((cur >> 1) ^ (fb ? poly : 32'd0)) & m;
            end else begin
                fb        = cur[top_i] ^ din;
                crc_step1 = ((cur << 1) ^ (fb ? poly : 32'd0)) & m;
            end
        end
    endfunction

    // 8-bit unrolled step for 1-cycle CRC FEED_BYTE
    wire [31:0] b0 = crc_step1(state, cfg_ref ? feed_data[0] : feed_data[7], cfg_poly, mask, msb_i, cfg_ref);
    wire [31:0] b1 = crc_step1(b0,    cfg_ref ? feed_data[1] : feed_data[6], cfg_poly, mask, msb_i, cfg_ref);
    wire [31:0] b2 = crc_step1(b1,    cfg_ref ? feed_data[2] : feed_data[5], cfg_poly, mask, msb_i, cfg_ref);
    wire [31:0] b3 = crc_step1(b2,    cfg_ref ? feed_data[3] : feed_data[4], cfg_poly, mask, msb_i, cfg_ref);
    wire [31:0] b4 = crc_step1(b3,    cfg_ref ? feed_data[4] : feed_data[3], cfg_poly, mask, msb_i, cfg_ref);
    wire [31:0] b5 = crc_step1(b4,    cfg_ref ? feed_data[5] : feed_data[2], cfg_poly, mask, msb_i, cfg_ref);
    wire [31:0] b6 = crc_step1(b5,    cfg_ref ? feed_data[6] : feed_data[1], cfg_poly, mask, msb_i, cfg_ref);
    wire [31:0] b7 = crc_step1(b6,    cfg_ref ? feed_data[7] : feed_data[0], cfg_poly, mask, msb_i, cfg_ref);

    wire [31:0] final_crc = (state ^ cfg_xorout) & mask;
    assign crc_value   = final_crc;
    assign crc_ok      = ((state & mask) == (cfg_residue & mask));
    assign btu_crc_bit = cfg_ref ? out_shift[0] : out_shift[msb_i];

    always @(posedge clk) begin
        if (!rst_n) begin
            state     <= 32'd0;
            out_shift <= 32'd0;
        end else begin
            if (cmd_en) begin
                case (cmd_sub)
                    3'd`CRC_SUB_INIT: begin
                        state     <= cfg_init & mask;
                        out_shift <= (cfg_init ^ cfg_xorout) & mask;
                    end
                    3'd`CRC_SUB_FEED_BIT: begin
                        state     <= crc_step1(state, feed_data[0], cfg_poly, mask, msb_i, cfg_ref);
                        out_shift <= (crc_step1(state, feed_data[0], cfg_poly, mask, msb_i, cfg_ref) ^ cfg_xorout) & mask;
                    end
                    3'd`CRC_SUB_FEED_BYTE: begin
                        state     <= b7;
                        out_shift <= (b7 ^ cfg_xorout) & mask;
                    end
                    3'd`CRC_SUB_TO_ISR: begin
                        // Snapshot finalized CRC into out_shift for TXB CRC_BIT streaming
                        out_shift <= final_crc;
                    end
                    default: ;
                endcase
            end else if (btu_feed_en) begin
                state     <= crc_step1(state, btu_feed_bit, cfg_poly, mask, msb_i, cfg_ref);
                out_shift <= (crc_step1(state, btu_feed_bit, cfg_poly, mask, msb_i, cfg_ref) ^ cfg_xorout) & mask;
            end else if (btu_shift_en) begin
                out_shift <= cfg_ref ? {1'b0, out_shift[31:1]} : {out_shift[30:0], 1'b0};
            end
        end
    end
endmodule
`default_nettype wire

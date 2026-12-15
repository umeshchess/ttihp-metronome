`default_nettype none
`include "mtr_isa_defs.vh"

// METRONOME-FI Generic 1..32-Bit Programmable CRC Engine (Lean 1-Bit Architecture)
// - cfg_ref=1 (LSB-first reflected: USB, Ethernet, Modbus, 1-Wire): write CSRs LSB-aligned
// - cfg_ref=0 (MSB-first normal: CAN): write CSRs MSB-aligned (shifted left by 32-width)
module mtr_crc (
    input  wire        clk,
    input  wire        rst_n,

    input  wire [31:0] cfg_poly,
    input  wire [31:0] cfg_init,
    input  wire [31:0] cfg_xorout,
    input  wire [31:0] cfg_residue,
    input  wire [5:0]  cfg_width,    // Kept for CSR compatibility
    input  wire        cfg_ref,      // 1 = LSB-first reflected, 0 = MSB-first

    input  wire        cmd_en,
    input  wire [2:0]  cmd_sub,
    input  wire [31:0] feed_data,

    input  wire        btu_feed_en,
    input  wire        btu_feed_bit,
    input  wire        btu_shift_en,
    output wire        btu_crc_bit,

    output wire [31:0] crc_value,
    output wire        crc_ok
);
    reg [31:0] state;
    reg [31:0] out_shift;

    function [31:0] crc_step1;
        input [31:0] cur;
        input        din;
        input [31:0] poly;
        input        ref_mode;
        reg          fb;
        begin
            if (ref_mode) begin
                fb        = cur[0] ^ din;
                crc_step1 = (cur >> 1) ^ (fb ? poly : 32'd0);
            end else begin
                fb        = cur[31] ^ din;
                crc_step1 = (cur << 1) ^ (fb ? poly : 32'd0);
            end
        end
    endfunction

    wire        s1_din  = cmd_en ? feed_data[0] : btu_feed_bit;
    wire [31:0] s1_nxt  = crc_step1(state, s1_din, cfg_poly, cfg_ref);
    wire [31:0] final_v = state ^ cfg_xorout;

    assign crc_value   = final_v;
    assign crc_ok      = (state == cfg_residue);
    assign btu_crc_bit = cfg_ref ? out_shift[0] : out_shift[31];

    always @(posedge clk) begin
        if (!rst_n) begin
            state     <= 32'd0;
            out_shift <= 32'd0;
        end else begin
            if (cmd_en) begin
                case (cmd_sub)
                    3'd`CRC_SUB_INIT: begin
                        state     <= cfg_init;
                        out_shift <= cfg_init ^ cfg_xorout;
                    end
                    3'd`CRC_SUB_FEED_BIT,
                    3'd`CRC_SUB_FEED_BYTE: begin
                        state     <= s1_nxt;
                        out_shift <= s1_nxt ^ cfg_xorout;
                    end
                    3'd`CRC_SUB_TO_ISR: begin
                        out_shift <= final_v;
                    end
                    default: ;
                endcase
            end else if (btu_feed_en) begin
                state     <= s1_nxt;
                out_shift <= s1_nxt ^ cfg_xorout;
            end else if (btu_shift_en) begin
                out_shift <= cfg_ref ? {1'b0, out_shift[31:1]} : {out_shift[30:0], 1'b0};
            end
        end
    end

    wire _unused_w = &{cfg_width, feed_data[31:1], 1'b0};
endmodule
`default_nettype wire

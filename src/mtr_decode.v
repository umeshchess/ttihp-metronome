// AUTO-GENERATED from spec/isa.yaml — DO NOT EDIT BY HAND
`default_nettype none
`include "mtr_isa_defs.vh"

module mtr_decode (
    input  wire [31:0] instr,
    output wire [3:0]  op,
    output wire [4:0]  rep,
    output wire [3:0]  ss,
    output wire [18:0] arg,
    output wire [4:0]  jmp_cond,
    output wire [4:0]  jmp_sel,
    output wire [8:0]  jmp_tgt,
    output wire        wait_pol,
    output wire [2:0]  wait_src,
    output wire [4:0]  wait_idx,
    output wire        wait_tmo,
    output wire [2:0]  sub3,
    output wire [15:0] imm16,
    output wire [4:0]  bit_cnt,
    output wire [3:0]  mods,
    output wire [3:0]  alu_op,
    output wire        alu_dst,
    output wire        alu_bsel,
    output wire [12:0] alu_b,
    output wire        is_blocking
);
    assign op       = instr[31:28];
    assign rep      = instr[27:23];
    assign ss       = instr[22:19];
    assign arg      = instr[18:0];

    assign jmp_cond = instr[18:14];
    assign jmp_sel  = instr[13:9];
    assign jmp_tgt  = instr[8:0];

    assign wait_pol = instr[18];
    assign wait_src = instr[17:15];
    assign wait_idx = instr[14:10];
    assign wait_tmo = instr[9];

    assign sub3     = instr[18:16];
    assign imm16    = instr[15:0];
    assign bit_cnt  = instr[15:11];
    assign mods     = instr[15:12];

    assign alu_op   = instr[18:15];
    assign alu_dst  = instr[14];
    assign alu_bsel = instr[13];
    assign alu_b    = instr[12:0];

    // Formal Timing Contract (TC1/TC2): exact blocking classification
    wire fifo_blk  = (op == `OP_FIFO)  && ((sub3 == 3'd1) || (sub3 == 3'd5));
    wire xlane_blk = (op == `OP_XLANE) && ((sub3 == 3'd2) || (sub3 == 3'd3));
    assign is_blocking = (op == `OP_WAIT) || (op == `OP_TXB) || (op == `OP_RXB)
                         || fifo_blk || xlane_blk;
endmodule
`default_nettype wire

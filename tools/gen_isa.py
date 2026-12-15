#!/usr/bin/env python3
"""Generate Verilog ISA constants and combinational decoder from spec/isa.yaml."""

from pathlib import Path
import yaml

ROOT = Path(__file__).resolve().parent.parent
SPEC_PATH = ROOT / "spec" / "isa.yaml"
DEFS_OUT = ROOT / "src" / "mtr_isa_defs.vh"
DEC_OUT = ROOT / "src" / "mtr_decode.v"


def generate():
    spec = yaml.safe_load(SPEC_PATH.read_text())

    # 1. Generate src/mtr_isa_defs.vh
    lines = [
        "// AUTO-GENERATED from spec/isa.yaml — DO NOT EDIT BY HAND",
        "`ifndef MTR_ISA_DEFS_VH",
        "`define MTR_ISA_DEFS_VH",
        "",
        f"`define MTR_WORD_W  {spec['word_width']}",
        f"`define MTR_IMEM_D  {spec['imem_depth']}",
        f"`define MTR_LANES   {spec['num_lanes']}",
        "",
        "// Primary Opcodes [31:28]",
    ]
    for name, info in spec["opcodes"].items():
        lines.append(f"`define OP_{name:<8} 4'h{info['code']:X}")

    for op_name, info in spec["opcodes"].items():
        for group in ("conds", "srcs", "dsts", "mops", "regs", "aops", "kinds", "subs"):
            if group in info:
                lines.append(f"\n// {op_name} {group}")
                prefix = f"{op_name}_{group[:-1].upper()}"
                for k, v in info[group].items():
                    lines.append(f"`define {prefix}_{k:<14} {v}")

    lines.append("\n`endif // MTR_ISA_DEFS_VH\n")
    DEFS_OUT.write_text("\n".join(lines))

    # 2. Generate src/mtr_decode.v (Verilog-2005 for Yosys/Icarus/Verilator)
    dec = '''// AUTO-GENERATED from spec/isa.yaml — DO NOT EDIT BY HAND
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
'''
    DEC_OUT.write_text(dec)
    print(f"Generated {DEFS_OUT.relative_to(ROOT)} and {DEC_OUT.relative_to(ROOT)}")


if __name__ == "__main__":
    generate()

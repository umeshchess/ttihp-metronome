#!/usr/bin/env python3
"""METRONOME-FI Pad-Aware Timing Compiler & Assembler (driven by spec/isa.yaml)."""

import re
import sys
from pathlib import Path
import yaml

ROOT = Path(__file__).resolve().parent.parent
SPEC = yaml.safe_load((ROOT / "spec" / "isa.yaml").read_text())

CLK_HZ = 60_000_000
CYCLE_NS = 1e9 / CLK_HZ          # 16.6667 ns
PAD_MUX_RT_NS = 10.0             # Verified Tiny Tapeout IHP pad+mux round-trip
OUT_FLOP_CYCLES = 1              # TC3: registered pad boundary
IN_SYNC_CYCLES = 2               # 2-FF input synchronizer (+1 with glitch filter)


def parse_int(tok: str) -> int:
    return int(tok, 0)


def assemble(src_text: str):
    ops = SPEC["opcodes"]
    raw_lines = []
    labels = {}
    pc = 0

    # Pass 1: strip comments, collect labels
    for lineno, raw in enumerate(src_text.splitlines(), 1):
        line = raw.split(";", 1)[0].strip()
        if not line:
            continue
        if line.endswith(":"):
            lbl = line[:-1].strip()
            if lbl in labels:
                raise ValueError(f"Line {lineno}: duplicate label '{lbl}'")
            labels[lbl] = pc
            continue
        if ":" in line:
            lbl, rest = line.split(":", 1)
            labels[lbl.strip()] = pc
            line = rest.strip()
            if not line:
                continue
        raw_lines.append((lineno, pc, line))
        pc += 1

    if pc > SPEC["imem_depth"]:
        raise ValueError(f"Program size {pc} exceeds SRAM depth {SPEC['imem_depth']}")

    # Pass 2: encode 32-bit words + static timing contract analysis
    words = []
    schedule = []
    for lineno, addr, line in raw_lines:
        rep = 0
        ss = 0
        # Extract optional trailing modifiers: rep N, side N
        m_rep = re.search(r"\brep\s+(\S+)", line, re.IGNORECASE)
        if m_rep:
            rep = parse_int(m_rep.group(1))
            if not (0 <= rep <= 31):
                raise ValueError(f"Line {lineno}: rep {rep} out of range 0..31")
            line = (line[:m_rep.start()] + line[m_rep.end():]).strip()

        m_ss = re.search(r"\bside\s+(\S+)", line, re.IGNORECASE)
        if m_ss:
            ss = parse_int(m_ss.group(1))
            if not (0 <= ss <= 15):
                raise ValueError(f"Line {lineno}: side {ss} out of range 0..15")
            line = (line[:m_ss.start()] + line[m_ss.end():]).strip()

        parts = re.split(r"[\s,]+", line.strip())
        mnem = parts[0].upper()
        args = [p for p in parts[1:] if p]

        if mnem not in ops:
            raise ValueError(f"Line {lineno}: unknown mnemonic '{mnem}'")

        op_code = ops[mnem]["code"]
        arg_bits = 0
        blocking = ops[mnem]["blocking"]

        if mnem == "JMP":
            if len(args) == 1:
                cond, sel, tgt = 0, 0, labels[args[0]] if args[0] in labels else parse_int(args[0])
            elif len(args) == 2:
                cond = ops["JMP"]["conds"][args[0].upper()]
                sel = 0
                tgt = labels[args[1]] if args[1] in labels else parse_int(args[1])
            elif len(args) == 3:
                cond = ops["JMP"]["conds"][args[0].upper()]
                sel = parse_int(args[1])
                tgt = labels[args[2]] if args[2] in labels else parse_int(args[2])
            else:
                raise ValueError(f"Line {lineno}: JMP expects [cond] [sel] target")
            arg_bits = ((cond & 0x1F) << 14) | ((sel & 0x1F) << 9) | (tgt & 0x1FF)

        elif mnem == "WAIT":
            pol = parse_int(args[0]) & 1
            src = ops["WAIT"]["srcs"][args[1].upper()]
            idx = parse_int(args[2]) if len(args) > 2 else 0
            tmo = 1 if (len(args) > 3 and args[3].upper() == "TMO") else 0
            arg_bits = (pol << 18) | ((src & 0x7) << 15) | ((idx & 0x1F) << 10) | (tmo << 9)

        elif mnem == "SET":
            dst = ops["SET"]["dsts"][args[0].upper()]
            imm = parse_int(args[1]) & 0xFFFF
            arg_bits = ((dst & 0x7) << 16) | imm

        elif mnem == "OUT":
            dst = ops["OUT"]["dsts"][args[0].upper()]
            cnt = parse_int(args[1]) & 0x1F
            arg_bits = ((dst & 0x7) << 16) | (cnt << 11)

        elif mnem == "IN":
            src = ops["IN"]["srcs"][args[0].upper()]
            cnt = parse_int(args[1]) & 0x1F
            arg_bits = ((src & 0x7) << 16) | (cnt << 11)

        elif mnem == "MOV":
            dst = ops["MOV"]["regs"][args[0].upper()]
            if len(args) == 2:
                mop, src = 0, ops["MOV"]["regs"][args[1].upper()]
            else:
                mop = ops["MOV"]["mops"][args[1].upper()]
                src = ops["MOV"]["regs"][args[2].upper()]
            arg_bits = ((dst & 0x7) << 16) | ((mop & 0x7) << 13) | ((src & 0x7) << 10)

        elif mnem == "ALU":
            aop = ops["ALU"]["aops"][args[0].upper()]
            dst = 0 if args[1].upper() == "X" else 1
            if args[2].upper() in ("X", "Y"):
                bsel, bval = 1, 0
            else:
                bsel, bval = 0, parse_int(args[2]) & 0x1FFF
            arg_bits = ((aop & 0xF) << 15) | (dst << 14) | (bsel << 13) | bval

        elif mnem == "FIFO":
            kind = ops["FIFO"]["kinds"][args[0].upper()]
            blocking = kind in (1, 5)
            arg_bits = (kind & 0x7) << 16

        elif mnem == "CRC":
            sub = ops["CRC"]["subs"][args[0].upper()]
            c_arg = parse_int(args[1]) if len(args) > 1 else 0
            arg_bits = ((sub & 0x7) << 16) | ((c_arg & 0x1F) << 10)

        elif mnem == "TXB":
            src = ops["TXB"]["srcs"][args[0].upper()]
            mods = parse_int(args[1]) if len(args) > 1 else 0
            arg_bits = ((src & 0x7) << 16) | ((mods & 0xF) << 12)

        elif mnem == "RXB":
            dst = ops["RXB"]["dsts"][args[0].upper()]
            mods = parse_int(args[1]) if len(args) > 1 else 0
            arg_bits = ((dst & 0x7) << 16) | ((mods & 0xF) << 12)

        elif mnem == "CALL":
            tgt = labels[args[0]] if args[0] in labels else parse_int(args[0])
            arg_bits = tgt & 0x1FF

        elif mnem in ("RET", "NOP"):
            arg_bits = 0

        elif mnem == "XLANE":
            kind = ops["XLANE"]["kinds"][args[0].upper()]
            idx = parse_int(args[1]) if len(args) > 1 else 0
            blocking = kind in (2, 3)
            arg_bits = ((kind & 0x7) << 16) | ((idx & 0x7) << 13)

        elif mnem == "SYS":
            sub = ops["SYS"]["subs"][args[0].upper()]
            act = parse_int(args[1]) if len(args) > 1 else 0
            arg_bits = ((sub & 0x7) << 16) | ((act & 0xF) << 12)

        word = ((op_code & 0xF) << 28) | ((rep & 0x1F) << 23) | ((ss & 0xF) << 19) | (arg_bits & 0x7FFFF)
        words.append(word)
        cyc = 1 + rep
        schedule.append((addr, word, cyc, cyc * CYCLE_NS, blocking, line))

    return words, schedule


def main():
    if len(sys.argv) < 2:
        print("Usage: mtr_asm.py <program.mtr> [-o out.hex]")
        sys.exit(1)

    src_path = Path(sys.argv[1])
    words, sched = assemble(src_path.read_text())

    out_path = Path(sys.argv[3]) if len(sys.argv) >= 4 and sys.argv[2] == "-o" else src_path.with_suffix(".hex")
    out_path.write_text("\n".join(f"{w:08x}" for w in words) + "\n")

    print(f"=== METRONOME-FI Pad-Aware Timing Report: {src_path.name} ({len(words)} words) ===")
    print(f"Clock: {CLK_HZ/1e6:.1f} MHz ({CYCLE_NS:.2f} ns/cyc) | Out-flop latency: +{OUT_FLOP_CYCLES} cyc | In-sync: +{IN_SYNC_CYCLES} cyc | Pad+Mux RT: ~{PAD_MUX_RT_NS:.1f} ns")
    print(f"{'PC':>4}  {'HEX':>8}  {'CYC':>5}  {'NS':>8}  {'CONTRACT':>9}  INSTRUCTION")
    for addr, word, cyc, ns, blk, text in sched:
        tag = "TC2:BLK" if blk else "TC1:EXACT"
        print(f"{addr:04d}  {word:08x}  {cyc:5d}  {ns:8.2f}  {tag:>9}  {text}")
    print(f"Wrote {out_path}")


if __name__ == "__main__":
    main()

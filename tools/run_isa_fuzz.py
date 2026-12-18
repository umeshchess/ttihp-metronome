#!/usr/bin/env python3
"""Constrained-random cycle-accurate differential fuzzer: spec/isa.yaml Golden ISS vs Verilator RTL."""
import random, subprocess, sys
from pathlib import Path
sys.path.insert(0, str(Path(__file__).parent))
from mtr_iss import MetronomeLaneISS, LaneConfig, load_isa_spec

def enc(op, rep, ss, arg):
    return ((op & 0xF) << 28) | ((rep & 0x1F) << 23) | ((ss & 0xF) << 19) | (arg & 0x7FFFF)

def gen_program(rng: random.Random, prog_len: int) -> tuple[list[int], LaneConfig, list[int], list[tuple]]:
    cfg = LaneConfig(
        entry_pc=0,
        out_base=rng.randint(0, 10),
        out_cnt=rng.randint(1, 6),
        set_base=rng.randint(0, 10),
        set_cnt=rng.randint(1, 6),
        in_base=rng.randint(0, 9),
        ss_base=rng.randint(0, 10),
        ss_cnt=rng.randint(0, 4),
        ss_opt=rng.randint(0, 1),
        out_right=rng.randint(0, 1),
        in_right=rng.randint(0, 1),
        pull_thresh=rng.choice([0, 1, 4, 8, 16, 24, 32]),
        push_thresh=rng.choice([0, 1, 4, 8, 16, 24, 32]),
    )
    tx_preload = [rng.getrandbits(32) for _ in range(rng.randint(0, 4))]

    imem = []
    # Leave last slot for SYS HALT so programs can terminate cleanly too
    for pc in range(prog_len - 1):
        rep = rng.choices([0, 1, 2, 3, 5, 7], weights=[60, 15, 10, 7, 4, 4])[0]
        ss  = rng.randint(0, 15)
        kind = rng.choice([
            "SET", "ALU", "ALU", "OUT", "IN", "MOV", "JMP", "WAIT", "FIFO", "CALL", "RET", "NOP"
        ])
        if kind == "SET":
            dst = rng.choice([0, 1, 2, 3, 4, 5, 6])
            imm = rng.choice([0, 1, 2, 3, 7, 15, 0xFFFF, rng.randint(0, 65535)])
            if dst == 5:  # keep timer small so WAIT TIMER doesn't stall forever
                imm = rng.randint(0, 12)
            arg = (dst << 16) | imm
            w = enc(0x2, rep, ss, arg)
        elif kind == "ALU":
            aop = rng.randint(0, 7)
            dst = rng.randint(0, 1)
            bsel = rng.randint(0, 1)
            b = rng.choice([0, 1, 31, 32, 0x1FFF, rng.randint(0, 0x1FFF)])
            arg = (aop << 15) | (dst << 14) | (bsel << 13) | b
            w = enc(0x6, rep, ss, arg)
        elif kind == "OUT":
            dst = rng.choice([0, 1, 2, 3, 4, 5])
            cnt = rng.choice([0, 1, 2, 4, 8, 13, 16, 31, rng.randint(0, 31)])
            arg = (dst << 16) | (cnt << 11)
            w = enc(0x3, rep, ss, arg)
        elif kind == "IN":
            src = rng.choice([0, 1, 2, 3, 4, 6])
            cnt = rng.choice([0, 1, 2, 4, 8, 13, 16, 31, rng.randint(0, 31)])
            arg = (src << 16) | (cnt << 11)
            w = enc(0x4, rep, ss, arg)
        elif kind == "MOV":
            dst = rng.choice([0, 1, 2, 3, 4, 5])
            mop = rng.choice([0, 1, 2])
            src = rng.choice([0, 1, 2, 3, 4, 5, 6])
            arg = (dst << 16) | (mop << 13) | (src << 10)
            w = enc(0x5, rep, ss, arg)
        elif kind == "JMP":
            cond = rng.randint(0, 16)
            sel = rng.randint(0, 15)
            tgt = rng.randint(0, prog_len - 1)
            arg = (cond << 14) | (sel << 9) | tgt
            w = enc(0x0, rep, ss, arg)
        elif kind == "WAIT":
            pol = rng.randint(0, 1)
            src = rng.choice([0, 1, 2, 3, 4, 5, 6])
            idx = rng.randint(0, 12)
            tmo = 1  # enable timeout so random WAITs exercise both match and timeout without livelock
            arg = (pol << 18) | (src << 15) | (idx << 10) | (tmo << 9)
            w = enc(0x1, rep, ss, arg)
        elif kind == "FIFO":
            fk = rng.choice([0, 1, 2, 4, 5, 6])
            arg = fk << 16
            w = enc(0x7, rep, ss, arg)
        elif kind == "CALL":
            tgt = rng.randint(0, prog_len - 1)
            w = enc(0xB, rep, ss, tgt)
        elif kind == "RET":
            w = enc(0xC, rep, ss, 0)
        else:
            w = enc(0xF, rep, ss, 0)
        imem.append(w)

    # End with SYS HALT
    imem.append(enc(0xE, 0, 0, 0))

    # Generate 150 cycles of random pin & xlane_irq stimulus
    n_cyc = 150
    stim = []
    prev_p = 0
    for _ in range(n_cyc):
        ps = rng.getrandbits(13)
        pr = ps & (~prev_p & 0x1FFF)
        pf = (~ps & 0x1FFF) & prev_p
        xi = rng.getrandbits(8)
        stim.append((ps, pr, pf, xi))
        prev_p = ps
    return imem, cfg, tx_preload, stim

def main(n_progs: int = 200, seed: int = 20261218):
    spec = load_isa_spec()
    rng = random.Random(seed)
    jobs = [gen_program(rng, rng.randint(16, 48)) for _ in range(n_progs)]

    # Write batch input file for Verilator
    with open("/tmp/fuzz_in.txt", "w") as f:
        f.write(f"{n_progs}\n")
        for imem, cfg, tx, stim in jobs:
            f.write(
                f"{len(imem)} {len(tx)} {len(stim)} "
                f"{cfg.entry_pc} {cfg.out_base} {cfg.out_cnt} {cfg.set_base} {cfg.set_cnt} "
                f"{cfg.in_base} {cfg.ss_base} {cfg.ss_cnt} {cfg.ss_opt} "
                f"{cfg.out_right} {cfg.in_right} {cfg.pull_thresh} {cfg.push_thresh}\n"
            )
            for w in imem:
                f.write(f"{w:08x}\n")
            for w in tx:
                f.write(f"{w:08x}\n")
            for ps, pr, pf, xi in stim:
                f.write(f"{ps:04x} {pr:04x} {pf:04x} {xi:02x}\n")

    # Build Verilator RTL binary on demand (clean /tmp or modified RTL)
    root = Path(__file__).resolve().parent.parent
    bin_path = Path("/tmp/obj_fuzz/Vtb_isa_fuzz")
    srcs = [
        root / "src" / "mtr_lane.v",
        root / "src" / "mtr_decode.v",
        root / "src" / "mtr_fifo.v",
        root / "test" / "tb_isa_fuzz.sv",
    ]
    deps = srcs + [root / "src" / "mtr_isa_defs.vh"]
    if not bin_path.exists() or any(d.stat().st_mtime > bin_path.stat().st_mtime for d in deps):
        subprocess.check_call(
            [
                "verilator", "-j", "0", "--binary", "--timing", "--timescale", "1ns/1ps",
                "--x-initial", "unique", "--assert", f"-I{root / 'src'}",
                "-Wno-UNUSEDSIGNAL", "-Wno-UNUSEDPARAM", "-Wno-WIDTHEXPAND", "-Wno-WIDTHTRUNC",
                "--top-module", "tb_isa_fuzz",
                *[str(src) for src in srcs],
                "-Mdir", "/tmp/obj_fuzz",
            ],
            stdout=subprocess.DEVNULL,
        )

    # Run Verilator RTL binary
    subprocess.check_call([str(bin_path)])

    # Compare every single cycle + RX FIFO against Golden ISS
    lines = Path("/tmp/fuzz_out.txt").read_text().splitlines()
    li = 0
    total_cycles = 0
    halted_progs = 0
    op_counts = [0] * 16

    for pi, (imem, cfg, tx, stim) in enumerate(jobs):
        for w in imem:
            op_counts[(w >> 28) & 0xF] += 1
        iss = MetronomeLaneISS(imem, cfg, tx, spec)
        for ci, (ps, pr, pf, xi) in enumerate(stim):
            iss.step(ps, pr, pf, xi)
            rtl_parts = lines[li].split()
            li += 1
            rtl_snap = tuple(int(x, 16) for x in rtl_parts)
            iss_snap = iss.snapshot()
            total_cycles += 1
            if rtl_snap != iss_snap:
                fields = ["pc", "x", "y", "osr", "isr", "out", "oe", "flags", "status", "halt"]
                diffs = [f"{k}: RTL=0x{r:x} ISS=0x{g:x}" for k, r, g in zip(fields, rtl_snap, iss_snap) if r != g]
                sys.exit(
                    f"[FAIL] Mismatch in prog #{pi} cycle #{ci}: {', '.join(diffs)}\n"
                    f"  cfg={cfg}\n  imem[pc]=0x{imem[iss.pc] if iss.pc < len(imem) else 0:08x}"
                )
        if iss.halted_by_sys:
            halted_progs += 1

        rx_parts = lines[li].split()
        li += 1
        assert rx_parts[0] == "RX"
        rtl_rx = [int(x, 16) for x in rx_parts[2:]]
        if rtl_rx != iss.rx_fifo:
            sys.exit(f"[FAIL] RX FIFO mismatch in prog #{pi}: RTL={rtl_rx} ISS={iss.rx_fifo}")

    print(f"[PASS] ISA Differential Fuzzer: {n_progs}/{n_progs} random programs, "
          f"{total_cycles:,} cycles, 0 mismatches (seed={seed}, halted={halted_progs})")
    print(f"       Opcode mix exercised: SET={op_counts[2]} OUT={op_counts[3]} IN={op_counts[4]} "
          f"MOV={op_counts[5]} ALU={op_counts[6]} JMP={op_counts[0]} WAIT={op_counts[1]} "
          f"FIFO={op_counts[7]} CALL={op_counts[11]} RET={op_counts[12]} SYS={op_counts[14]} NOP={op_counts[15]}")

if __name__ == "__main__":
    main()

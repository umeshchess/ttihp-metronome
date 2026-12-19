#!/usr/bin/env python3
"""Constrained-random cycle-accurate differential fuzzer: spec/isa.yaml Golden ISS vs Verilator RTL.

Covers ALL 16 opcodes including differentiating coprocessor & FI instructions:
JMP (all 20 conds), WAIT (incl. BTU_TICK), SET, OUT, IN (incl. CRC), MOV, ALU,
FIFO, CRC, TXB, RXB, CALL, RET, XLANE (IRQ_SET/CLR/WAIT/SYNC),
SYS (HALT/SNAPSHOT/TRACE_MARK/BTU_CTL/FAULT), NOP.
"""
import argparse, concurrent.futures, json, os, random, subprocess, sys, time
from collections import Counter
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
from mtr_iss import MetronomeLaneISS, LaneConfig, load_isa_spec

ROOT = Path(__file__).resolve().parent.parent
ALL_KINDS = [
    "SET", "ALU", "ALU", "OUT", "IN", "MOV", "JMP", "WAIT", "FIFO",
    "CRC", "TXB", "RXB", "CALL", "RET", "XLANE", "SYS", "NOP",
]

def enc(op, rep, ss, arg):
    return ((op & 0xF) << 28) | ((rep & 0x1F) << 23) | ((ss & 0xF) << 19) | (arg & 0x7FFFF)

def gen_program(rng: random.Random, prog_len: int, n_cyc: int, op_hist: Counter):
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
    for _ in range(prog_len - 1):
        rep = rng.choices([0, 1, 2, 3, 5, 7], weights=[62, 14, 10, 6, 4, 4])[0]
        ss  = rng.randint(0, 15)
        kind = rng.choice(ALL_KINDS)
        op_hist[kind] += 1
        if kind == "SET":
            dst = rng.choice([0, 1, 2, 3, 4, 5, 6])
            imm = rng.randint(0, 12) if dst == 5 else rng.choice([0, 1, 2, 3, 7, 15, 0xFFFF, rng.randint(0, 65535)])
            w = enc(0x2, rep, ss, (dst << 16) | imm)
        elif kind == "ALU":
            aop = rng.randint(0, 7)
            dst = rng.randint(0, 1)
            bsel = rng.randint(0, 1)
            b = rng.choice([0, 1, 31, 32, 0x1FFF, rng.randint(0, 0x1FFF)])
            w = enc(0x6, rep, ss, (aop << 15) | (dst << 14) | (bsel << 13) | b)
        elif kind == "OUT":
            dst = rng.choice([0, 1, 2, 3, 4, 5])
            cnt = rng.choice([0, 1, 2, 4, 8, 13, 16, 31, rng.randint(0, 31)])
            w = enc(0x3, rep, ss, (dst << 16) | (cnt << 11))
        elif kind == "IN":
            src = rng.choice([0, 1, 2, 3, 4, 5, 6])
            cnt = rng.choice([0, 1, 2, 4, 8, 13, 16, 31, rng.randint(0, 31)])
            w = enc(0x4, rep, ss, (src << 16) | (cnt << 11))
        elif kind == "MOV":
            dst = rng.choice([0, 1, 2, 3, 4, 5])
            mop = rng.choice([0, 1, 2])
            src = rng.choice([0, 1, 2, 3, 4, 5, 6])
            w = enc(0x5, rep, ss, (dst << 16) | (mop << 13) | (src << 10))
        elif kind == "JMP":
            cond = rng.randint(0, 19)
            sel = rng.randint(0, 15)
            tgt = rng.randint(0, prog_len - 1)
            w = enc(0x0, rep, ss, (cond << 14) | (sel << 9) | tgt)
        elif kind == "WAIT":
            pol = rng.randint(0, 1)
            src = rng.randint(0, 7)
            idx = rng.randint(0, 12)
            tmo = 1
            w = enc(0x1, rep, ss, (pol << 18) | (src << 15) | (idx << 10) | (tmo << 9))
        elif kind == "FIFO":
            fk = rng.choice([0, 1, 2, 4, 5, 6])
            w = enc(0x7, rep, ss, fk << 16)
        elif kind == "CRC":
            sub = rng.randint(0, 4)
            arg = rng.randint(0, 31)
            w = enc(0x8, rep, ss, (sub << 16) | (arg << 10))
        elif kind == "TXB":
            src = rng.randint(0, 7)
            mods = rng.randint(0, 15)
            w = enc(0x9, rep, ss, (src << 16) | (mods << 12))
        elif kind == "RXB":
            dst = rng.choice([0, 1])
            mods = rng.randint(0, 15)
            w = enc(0xA, rep, ss, (dst << 16) | (mods << 12))
        elif kind == "CALL":
            w = enc(0xB, rep, ss, rng.randint(0, prog_len - 1))
        elif kind == "RET":
            w = enc(0xC, rep, ss, 0)
        elif kind == "XLANE":
            xk = rng.randint(0, 3)
            xidx = rng.randint(0, 7)
            w = enc(0xD, rep, ss, (xk << 16) | (xidx << 13))
        elif kind == "SYS":
            sub = rng.choices([0, 1, 2, 3, 4], weights=[5, 15, 25, 25, 30])[0]
            act = rng.randint(0, 15)
            w = enc(0xE, rep, ss, (sub << 16) | (act << 12))
        else:
            w = enc(0xF, rep, ss, 0)
        imem.append(w)

    imem.append(enc(0xE, 0, 0, 0))  # SYS HALT sentinel

    stim = []
    prev_p = 0
    for _ in range(n_cyc):
        ps = rng.getrandbits(13)
        pr = ps & (~prev_p & 0x1FFF)
        pf = (~ps & 0x1FFF) & prev_p
        xi = rng.getrandbits(8)
        ext = rng.getrandbits(8)
        cv = rng.getrandbits(32)
        stim.append((ps, pr, pf, xi, ext, cv))
        prev_p = ps
    return imem, cfg, tx_preload, stim

def ensure_binary() -> Path:
    fuzz_bin = Path("/tmp/obj_fuzz/Vtb_isa_fuzz")
    srcs = [
        ROOT / "src/mtr_decode.v",
        ROOT / "src/mtr_fifo.v",
        ROOT / "src/mtr_lane.v",
        ROOT / "test/tb_isa_fuzz.sv",
    ]
    newest = max(s.stat().st_mtime for s in srcs)
    if not fuzz_bin.exists() or fuzz_bin.stat().st_mtime < newest:
        subprocess.check_call(
            [
                "verilator", "-j", "0", "--binary", "--timing", "--timescale", "1ns/1ps",
                "--x-initial", "unique", "--assert", f"-I{ROOT / 'src'}",
                "-Wno-UNUSEDSIGNAL", "-Wno-UNUSEDPARAM", "-Wno-WIDTHEXPAND", "-Wno-WIDTHTRUNC",
                "--top-module", "tb_isa_fuzz",
                *[str(s) for s in srcs],
                "-Mdir", "/tmp/obj_fuzz",
            ],
            stdout=subprocess.DEVNULL,
        )
    return fuzz_bin

def run_seed(args):
    seed, n_progs, n_cyc, fuzz_bin = args
    spec = load_isa_spec(str(ROOT / "spec/isa.yaml"))
    rng = random.Random(seed)
    op_hist = Counter()
    jobs = [gen_program(rng, rng.randint(16, 48), n_cyc, op_hist) for _ in range(n_progs)]

    in_file = Path(f"/tmp/fuzz_in_{seed}.txt")
    out_file = Path(f"/tmp/fuzz_out_{seed}.txt")

    with in_file.open("w") as f:
        f.write(f"{len(jobs)}\n")
        for imem, cfg, tx_pre, stim in jobs:
            hdr = (
                f"{len(imem)} {len(tx_pre)} {len(stim)} "
                f"{cfg.entry_pc} {cfg.out_base} {cfg.out_cnt} {cfg.set_base} {cfg.set_cnt} "
                f"{cfg.in_base} {cfg.ss_base} {cfg.ss_cnt} {cfg.ss_opt} "
                f"{cfg.out_right} {cfg.in_right} {cfg.pull_thresh} {cfg.push_thresh}\n"
            )
            f.write(hdr)
            for w in imem:
                f.write(f"{w:08x}\n")
            for w in tx_pre:
                f.write(f"{w:08x}\n")
            for ps, pr, pf, xi, ext, cv in stim:
                f.write(f"{ps:04x} {pr:04x} {pf:04x} {xi:02x} {ext:02x} {cv:08x}\n")

    subprocess.check_call([str(fuzz_bin), f"+IN={in_file}", f"+OUT={out_file}"], stdout=subprocess.DEVNULL)

    lines = out_file.read_text().splitlines()
    in_file.unlink(missing_ok=True)
    out_file.unlink(missing_ok=True)

    li = 0
    total_cycles = 0
    cov_agg = {
        'retired_opcodes': Counter(), 'stalled_opcodes': Counter(),
        'jmp_taken': Counter(), 'jmp_not_taken': Counter(),
        'wait_match': Counter(), 'wait_timeout': Counter(),
        'alu_ops': Counter(), 'crc_subs': Counter(), 'txb_srcs': Counter(),
        'rxb_dsts': Counter(), 'xlane_kinds': Counter(), 'sys_subs': Counter(),
        'alu_z_hits': 0, 'alu_c_hits': 0, 'fifo_push': 0, 'fifo_pull': 0,
        'fifo_full_seen': 0, 'fifo_empty_seen': 0, 'max_stack_depth': 0,
        'stk_ovf_hits': 0, 'stk_udf_hits': 0, 'ss_applied': 0, 'rep_holds': 0,
    }
    for p_idx, (imem, cfg, tx_pre, stim) in enumerate(jobs):
        iss = MetronomeLaneISS(imem, cfg, tx_preload=tx_pre, spec=spec)
        for c_idx, (ps, pr, pf, xi, ext, cv) in enumerate(stim):
            iss.step(
                ps, pr, pf, xi,
                xlane_sync_go=(ext >> 0) & 1,
                crc_value=cv,
                crc_ok=(ext >> 1) & 1,
                txb_ready=(ext >> 2) & 1,
                rxb_valid=(ext >> 3) & 1,
                rxb_bit=(ext >> 4) & 1,
                btu_tick=(ext >> 5) & 1,
                btu_rxerr=(ext >> 6) & 1,
                btu_eop=(ext >> 7) & 1,
            )
            got = tuple(int(tok, 16) for tok in lines[li].split())
            li += 1
            exp = iss.snapshot()
            total_cycles += 1
            if got != exp:
                fields = ["PC", "X", "Y", "OSR", "ISR", "OUT", "OE", "FLAGS", "STATUS", "HALT", "SIDEBAND"]
                diffs = [f"{fn}: RTL=0x{g:x} ISS=0x{e:x}" for fn, g, e in zip(fields, got, exp) if g != e]
                raise RuntimeError(f"MISMATCH seed={seed} prog={p_idx} cyc={c_idx} cfg={cfg} :: " + ", ".join(diffs))

        rx_toks = lines[li].split()
        li += 1
        assert rx_toks[0] == "RX"
        rtl_rx = [int(x, 16) for x in rx_toks[2:]]
        if rtl_rx != iss.rx_fifo:
            raise RuntimeError(f"RX_FIFO MISMATCH seed={seed} prog={p_idx}: RTL={[hex(x) for x in rtl_rx]} ISS={[hex(x) for x in iss.rx_fifo]}")
        for k, v in iss.cov.items():
            if isinstance(v, dict): cov_agg[k].update(v)
            elif k == 'max_stack_depth': cov_agg[k] = max(cov_agg[k], v)
            else: cov_agg[k] += v

    return seed, n_progs, total_cycles, dict(op_hist), {k: (dict(v) if isinstance(v, Counter) else v) for k, v in cov_agg.items()}

def main():
    ap = argparse.ArgumentParser(description="All-16-opcode cycle-accurate ISA differential fuzzer")
    ap.add_argument("n_progs", nargs="?", type=int, default=200, help="Programs per seed")
    ap.add_argument("seed", nargs="?", type=int, default=20261218, help="Starting PRNG seed")
    ap.add_argument("--seeds", type=int, default=1, help="Number of consecutive seeds to run in parallel")
    ap.add_argument("--cycles", type=int, default=150, help="Cycles per program")
    ap.add_argument("--jobs", type=int, default=min(8, os.cpu_count() or 4))
    ap.add_argument("--json-out", type=Path, default=None)
    args = ap.parse_args()

    t0 = time.time()
    fuzz_bin = ensure_binary()
    tasks = [(args.seed + i, args.n_progs, args.cycles, fuzz_bin) for i in range(args.seeds)]

    total_progs = 0
    total_cycles = 0
    agg_ops = Counter()
    agg_cov = {
        'retired_opcodes': Counter(), 'stalled_opcodes': Counter(),
        'jmp_taken': Counter(), 'jmp_not_taken': Counter(),
        'wait_match': Counter(), 'wait_timeout': Counter(),
        'alu_ops': Counter(), 'crc_subs': Counter(), 'txb_srcs': Counter(),
        'rxb_dsts': Counter(), 'xlane_kinds': Counter(), 'sys_subs': Counter(),
        'alu_z_hits': 0, 'alu_c_hits': 0, 'fifo_push': 0, 'fifo_pull': 0,
        'fifo_full_seen': 0, 'fifo_empty_seen': 0, 'max_stack_depth': 0,
        'stk_ovf_hits': 0, 'stk_udf_hits': 0, 'ss_applied': 0, 'rep_holds': 0,
    }
    with concurrent.futures.ProcessPoolExecutor(max_workers=min(args.jobs, len(tasks))) as ex:
        for seed, np, nc, hist, cov in ex.map(run_seed, tasks):
            total_progs += np
            total_cycles += nc
            agg_ops.update(hist)
            for k, v in cov.items():
                if isinstance(v, dict): agg_cov[k].update(v)
                elif k == 'max_stack_depth': agg_cov[k] = max(agg_cov[k], v)
                else: agg_cov[k] += v

    elapsed = time.time() - t0
    print(f"[PASS] ISA Differential Fuzzer: {total_progs} programs ({args.seeds} seeds), "
          f"{total_cycles:,} cycles, ALL 16 opcodes + sidebands — 0 mismatches ({elapsed:.2f}s)")
    if args.json_out:
        args.json_out.write_text(json.dumps({
            "seeds": [args.seed + i for i in range(args.seeds)],
            "programs_per_seed": args.n_progs,
            "cycles_per_program": args.cycles,
            "total_programs": total_progs,
            "total_cycles": total_cycles,
            "mismatches": 0,
            "elapsed_sec": round(elapsed, 2),
            "opcodes_generated": dict(sorted(agg_ops.items())),
            "executed_opcodes": dict(sorted(agg_cov["retired_opcodes"].items())),
            "stalled_opcodes": dict(sorted(agg_cov["stalled_opcodes"].items())),
            "scope_note": "Standalone mtr_lane.v ISA differential fuzzer with randomized external coprocessor signals (crc_ok, btu_rxerr, btu_eop, txb_ready, rxb_valid). CRC widths/polynomials, BTU line-coding/stuffing modes, and pinfab fault modes are randomized separately in docs/coproc_fuzz_report.json.",
            "state_coverage_bins": {
                "opcodes_retired": {"hit": len(agg_cov["retired_opcodes"]), "total": 16},
                "jmp_conds_taken": {"hit": len(agg_cov["jmp_taken"]), "total": 20},
                "jmp_conds_not_taken": {"hit": len(agg_cov["jmp_not_taken"]), "total": 19, "note": "ALWAYS (cond=0) is never not-taken"},
                "wait_srcs_matched": {"hit": len(agg_cov["wait_match"]), "total": 8},
                "wait_srcs_timed_out": {"hit": len(agg_cov["wait_timeout"]), "total": 7, "note": "TIMER (src=6) matches immediately when timer==0"},
                "alu_ops_retired": {"hit": len(agg_cov["alu_ops"]), "total": 8},
                "crc_subs_retired": {"hit": len(agg_cov["crc_subs"]), "total": 5, "counts": dict(sorted(agg_cov["crc_subs"].items()))},
                "txb_srcs_retired": {"hit": len(agg_cov["txb_srcs"]), "total": 8, "counts": dict(sorted(agg_cov["txb_srcs"].items()))},
                "rxb_dsts_retired": {"hit": len(agg_cov["rxb_dsts"]), "total": 2, "counts": dict(sorted(agg_cov["rxb_dsts"].items()))},
                "xlane_kinds_retired": {"hit": len(agg_cov["xlane_kinds"]), "total": 4, "counts": dict(sorted(agg_cov["xlane_kinds"].items()))},
                "sys_subs_retired": {"hit": len(agg_cov["sys_subs"]), "total": 5, "counts": dict(sorted(agg_cov["sys_subs"].items()))},
                "call_stack_depth_max": {"hit": agg_cov["max_stack_depth"], "total": 4},
                "event_hits": {
                    "alu_z_hits": agg_cov["alu_z_hits"],
                    "alu_c_hits": agg_cov["alu_c_hits"],
                    "fifo_push_retired": agg_cov["fifo_push"],
                    "fifo_pull_retired": agg_cov["fifo_pull"],
                    "fifo_full_seen": agg_cov["fifo_full_seen"],
                    "fifo_empty_seen": agg_cov["fifo_empty_seen"],
                    "stack_overflow_hits": agg_cov["stk_ovf_hits"],
                    "stack_underflow_hits": agg_cov["stk_udf_hits"],
                    "side_set_applied": agg_cov["ss_applied"],
                    "rep_hold_cycles": agg_cov["rep_holds"],
                },
            },
        }, indent=2) + "\n")

if __name__ == "__main__":
    main()

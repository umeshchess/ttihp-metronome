#!/usr/bin/env python3
"""Formal Yosys Equivalence Triage for Mutation Survivors.

Reads docs/yosys_mutation_200.json, synthesizes the flattened golden RTLIL once,
and runs `equiv_make` + `equiv_simple -undef` + `equiv_induct -seq 3` + `equiv_status -assert`
in parallel against every surviving mutant to separate:
  - proven_equivalent       : formally proven functionally identical to golden RTL
  - unproven : equiv_status found unproven/divergent cells (real simulation gap)
  - timeout_inconclusive    : solver timed out before concluding
"""
import argparse, concurrent.futures, json, os, re, subprocess, tempfile, time
from collections import Counter
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
RTL_FILES = [
    "src/sram_bb.v", "src/project.v", "src/mtr_host_spi.v", "src/mtr_pinfab.v",
    "src/mtr_lane.v", "src/mtr_decode.v", "src/mtr_fifo.v", "src/mtr_crc.v",
    "src/mtr_btu.v", "src/mtr_tape.v",
]

def check_one(args):
    flat_il, surv = args
    cmd_direct = re.sub(r"-ctrl\s+\S+\s+\d+\s+\d+\s+", "", surv["cmd"])
    ys = (
        f"read_rtlil {flat_il}\n"
        f"design -save gold\n"
        f"{cmd_direct}\n"
        f"opt_clean\n"
        f"design -stash gate\n"
        f"design -copy-from gold -as gold tt_um_umeshchess_metronome\n"
        f"design -copy-from gate -as gate tt_um_umeshchess_metronome\n"
        f"equiv_make gold gate equiv\n"
        f"equiv_simple -undef equiv\n"
        f"equiv_induct -seq 3 equiv\n"
        f"equiv_status -assert equiv\n"
    )
    try:
        r = subprocess.run(["yosys", "-q", "-p", ys], text=True, capture_output=True, timeout=120)
        status = "proven_equivalent" if r.returncode == 0 else "unproven"
    except subprocess.TimeoutExpired:
        status = "timeout_inconclusive"
    return surv["id"], status

def main():
    t0 = time.time()
    ap = argparse.ArgumentParser()
    ap.add_argument("--input", default="docs/yosys_mutation_200.json")
    args = ap.parse_args()
    report_path = Path(args.input) if Path(args.input).is_absolute() else (ROOT / args.input)
    data = json.loads(report_path.read_text())
    survivors = data["survivors"]

    with tempfile.TemporaryDirectory(prefix="mtr_triage_") as td:
        flat_il = Path(td) / "flat.il"
        rtl_args = " ".join(str(ROOT / f) for f in RTL_FILES)
        ys_prep = (
            f"read_verilog -I{ROOT / 'src'} {rtl_args}\n"
            f"hierarchy -check -top tt_um_umeshchess_metronome\n"
            f"proc; flatten; opt_expr; opt_clean; memory_dff; memory_map; opt_clean\n"
            f"write_rtlil {flat_il}\n"
        )
        subprocess.check_call(["yosys", "-q", "-p", ys_prep])

        workers = min(4, os.cpu_count() or 2)
        results = {}
        done = 0
        with concurrent.futures.ProcessPoolExecutor(max_workers=workers) as ex:
            for mid, status in ex.map(check_one, [(str(flat_il), s) for s in survivors]):
                results[mid] = status
                done += 1
                if done % 15 == 0 or done == len(survivors):
                    print(f"  progress: {done}/{len(survivors)} ({time.time()-t0:.1f}s)", flush=True)

    counts = Counter()
    by_file_gap = Counter()
    by_file_equiv = Counter()
    by_file_tmo = Counter()
    for s in survivors:
        st = results[s["id"]]
        s["triage"] = st
        counts[st] += 1
        if st == "proven_equivalent":
            by_file_equiv[s["module_file"]] += 1
        elif st == "unproven":
            by_file_gap[s["module_file"]] += 1
        else:
            by_file_tmo[s["module_file"]] += 1

    eff_denom = data["total"] - counts["proven_equivalent"]
    eff_pct = round(100.0 * data["killed"] / eff_denom, 1) if eff_denom else 0.0
    data["triage_summary"] = {
        "method": "yosys equiv_make + equiv_simple -undef + equiv_induct -seq 3 + equiv_status -assert (120s timeout)",
        "proven_equivalent": counts["proven_equivalent"],
        "unproven": counts["unproven"],
        "timeout_inconclusive": counts["timeout_inconclusive"],
        "lower_bound_score_excl_equiv_pct": eff_pct,
        "proven_equivalent_by_file": dict(sorted(by_file_equiv.items())),
        "unproven_by_file": dict(sorted(by_file_gap.items())),
        "timeout_inconclusive_by_file": dict(sorted(by_file_tmo.items())),
    }
    report_path.write_text(json.dumps(data, indent=2) + "\n")
    print(f"\nTriaged {len(survivors)} survivors in {time.time()-t0:.1f}s:")
    print(f"  proven_equivalent       : {counts['proven_equivalent']}")
    print(f"  unproven : {counts['unproven']}")
    print(f"  timeout_inconclusive    : {counts['timeout_inconclusive']}")
    print(f"  Effective kill rate (excl. proven-equivalent): {data['killed']}/{eff_denom} ({eff_pct}%)")
    print("  By file (proven_equivalent)      :", dict(sorted(by_file_equiv.items())))
    print("  By file (unproven):", dict(sorted(by_file_gap.items())))
    if by_file_tmo:
        print("  By file (timeout_inconclusive)   :", dict(sorted(by_file_tmo.items())))

if __name__ == "__main__":
    main()

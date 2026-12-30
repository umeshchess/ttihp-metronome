#!/usr/bin/env python3
"""Two-Stage Formal Equivalence Triage for Yosys Mutation Survivors.

Stage 1 (unconditional):
  SRAM-cut `equiv_make` + `equiv_struct` + `equiv_simple -undef` + `equiv_induct -seq 3`.

Stage 2 (reset-anchored PDR, sound via cutpoint induction):
  SRAM-cut `equiv_make` + `equiv_struct` + `equiv_miter -trigger -undef` +
  `equiv_remove -gold`, wrapped with `rst_n = 0` at cycle 0, `assert (!trigger)`
  from cycle 0 onward, `setundef -anyseq -undriven`, `setundef -init -zero`,
  and solved with SymbiYosys `abc pdr` (`aigsmt none`).

Classifications:
  - proven_equivalent : Stage 1 (induct) or Stage 2 (reset-anchored PDR) proved equivalence
  - cex_divergent     : Stage 2 PDR found a divergence trace from reset under the SRAM-cut model (upper bound on real gaps)
  - unproven          : solver timed out before proving or disproving
"""
import argparse
import concurrent.futures
import json
import os
import re
import shutil
import signal
import subprocess
import tempfile
import time
from datetime import datetime, timezone
from collections import Counter
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
RTL_FILES = [
    "src/sram_bb.v", "src/project.v", "src/mtr_host_spi.v", "src/mtr_pinfab.v",
    "src/mtr_lane.v", "src/mtr_decode.v", "src/mtr_fifo.v", "src/mtr_crc.v",
    "src/mtr_btu.v", "src/mtr_tape.v",
]

SRAM_CUT = (
    "expose -shared -cut t:RM_IHPSG13_1P_512x32_c2_bm_bist %co1\n"
    "expose -shared t:RM_IHPSG13_1P_512x32_c2_bm_bist %ci1\n"
    "delete t:RM_IHPSG13_1P_512x32_c2_bm_bist\n"
)


def run_killable(cmd, cwd=None, env=None, timeout=30):
    proc = subprocess.Popen(
        cmd,
        cwd=cwd,
        env=env,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        start_new_session=True,
    )
    try:
        out, err = proc.communicate(timeout=timeout)
        return proc.returncode, out, err, False
    except subprocess.TimeoutExpired:
        try:
            os.killpg(proc.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        out, err = proc.communicate()
        return -9, out, err, True


def check_one(task):
    flat_il, gold_il, shim_dir, surv, run_stage1, pdr_timeout = task
    mid = surv["id"]
    cmd_direct = re.sub(r"-ctrl\s+\S+\s+\d+\s+\d+\s+", "", surv["cmd"])

    env = os.environ.copy()
    if shim_dir:
        env["PATH"] = f"{shim_dir}:{env['PATH']}"

    # Optional Stage 1 (skipped in --refine-unproven mode when Stage 1 already ran)
    if run_stage1:
        ys_s1 = (
            f"read_rtlil {flat_il}\n"
            f"{cmd_direct}\n"
            f"{SRAM_CUT}"
            f"opt_clean\n"
            f"rename tt_um_umeshchess_metronome gate\n"
            f"read_rtlil {gold_il}\n"
            f"equiv_make gold gate equiv\n"
            f"equiv_struct equiv\n"
            f"equiv_simple -undef equiv\n"
            f"equiv_induct -seq 3 equiv\n"
            f"equiv_status -assert equiv\n"
        )
        rc, _, _, timed_out = run_killable(["yosys", "-q", "-p", ys_s1], env=env, timeout=45)
        if not timed_out and rc == 0:
            return mid, "proven_equivalent", "stage1_induct", None

    # Stage 2: fast equiv_struct -> equiv_miter -> reset-anchored abc pdr
    with tempfile.TemporaryDirectory(prefix=f"mtr_pdr_{mid}_") as td_s:
        td = Path(td_s)
        emiter_il = td / f"em_{mid}.il"
        ys_eq = (
            f"read_rtlil {flat_il}\n"
            f"{cmd_direct}\n"
            f"{SRAM_CUT}"
            f"opt_clean\n"
            f"rename tt_um_umeshchess_metronome gate\n"
            f"read_rtlil {gold_il}\n"
            f"equiv_make gold gate equiv\n"
            f"equiv_struct equiv\n"
            f"equiv_status equiv\n"
            f"equiv_miter -trigger -undef emiter equiv\n"
            f"design -stash all\n"
            f"design -copy-from all -as emiter emiter\n"
            f"equiv_remove -gold emiter\n"
            f"opt_expr; opt_clean -purge\n"
            f"write_rtlil {emiter_il}\n"
        )
        rc, out, err, timed_out = run_killable(["yosys", "-p", ys_eq], env=env, timeout=30)
        if timed_out:
            return mid, "unproven", "stage2_yosys_timeout", None
        if "Found a total of 0 unproven" in out:
            return mid, "proven_equivalent", "stage2_equiv_struct", None
        if rc != 0 or not emiter_il.exists():
            return mid, "unproven", "stage2_yosys_err", None

        il_txt = emiter_il.read_text()
        if "connect \\trigger 1'0" in il_txt:
            return mid, "proven_equivalent", "stage2_const0_trigger", None

        in_ports = []
        for m in re.finditer(r"^\s*wire\s+(?:width\s+(\d+)\s+)?input\s+\d+\s+\\(\S+)", il_txt, re.M):
            w = int(m.group(1)) if m.group(1) else 1
            raw_nm = m.group(2)
            safe_nm = raw_nm if re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", raw_nm) else f"p_{len(in_ports)}"
            in_ports.append((raw_nm, safe_nm, w))

        w_port_names = [sn for _, sn, _ in in_ports]
        w_decls = [f"  input [{w-1}:0] {sn};" if w > 1 else f"  input {sn};" for _, sn, w in in_ports]
        for sig in ("clk", "rst_n"):
            if sig not in w_port_names:
                w_port_names.append(sig)
                w_decls.append(f"  input {sig};")

        conns = [f".\\{rn} ({sn})" if rn != sn else f".{rn}({sn})" for rn, sn, _ in in_ports]
        wrap_sv = td / f"wrap_{mid}.sv"
        wrap_sv.write_text(
            f"module top_emiter ({', '.join(w_port_names)});\n"
            + "\n".join(w_decls) + "\n"
            + "  reg f_init = 1'b0;\n"
            + "  always @(posedge clk) f_init <= 1'b1;\n"
            + "  always @(*) begin\n"
            + "    if (!f_init) assume (!rst_n);\n"
            + "    assert (!trigger);\n"
            + "  end\n"
            + "  wire trigger;\n"
            + f"  emiter u_m ({', '.join(conns)}, .trigger(trigger));\n"
            + "endmodule\n"
        )

        sby_p = td / f"pdr_{mid}.sby"
        sby_p.write_text(
            "[options]\n"
            "mode prove\n"
            "aigsmt none\n\n"
            "[engines]\n"
            "abc pdr\n\n"
            "[script]\n"
            f"read_rtlil {emiter_il}\n"
            f"read_verilog -sv -formal {wrap_sv}\n"
            "prep -top top_emiter\n"
            "flatten\n"
            "async2sync\n"
            "techmap\n"
            "dffunmap\n"
            "setundef -anyseq -undriven\n"
            "setundef -init -zero\n"
            "opt_clean -purge\n\n"
            "[files]\n"
            f"{emiter_il}\n"
            f"{wrap_sv}\n"
        )

        rc, out, err, timed_out = run_killable(
            ["sby", "-f", str(sby_p)], cwd=td, env=env, timeout=pdr_timeout
        )
        if timed_out:
            return mid, "unproven", f"stage2_pdr_timeout_{pdr_timeout}s", None
        combo = out + "\n" + err
        if "DONE (PASS" in combo:
            return mid, "proven_equivalent", "stage2_abc_pdr_reset", None
        if "DONE (FAIL" in combo:
            mf = re.search(r"asserted in frame (\d+)|step\s+(\d+)|frame\s+(\d+)", combo)
            frame = int(next(g for g in mf.groups() if g)) if mf else None
            return mid, "cex_divergent", "stage2_abc_pdr_cex", frame
        return mid, "unproven", f"stage2_sby_err_{rc}", None


def main():
    t0 = time.time()
    ap = argparse.ArgumentParser()
    ap.add_argument("--input", default="docs/yosys_mutation_200.json")
    ap.add_argument("--refine-unproven", action="store_true",
                    help="Keep existing proven_equivalent entries and run Stage 2 PDR only on non-equivalent survivors")
    ap.add_argument("--workers", type=int, default=min(4, os.cpu_count() or 2))
    ap.add_argument("--pdr-timeout", type=int, default=45)
    args = ap.parse_args()

    report_path = Path(args.input) if Path(args.input).is_absolute() else (ROOT / args.input)
    data = json.loads(report_path.read_text())
    survivors = data["survivors"]

    to_check = []
    for s in survivors:
        if args.refine_unproven and s.get("triage") == "proven_equivalent":
            if "triage_engine" not in s:
                s["triage_engine"] = "stage1_induct"
            continue
        to_check.append(s)

    print(f"[{report_path.name}] Triaging {len(to_check)}/{len(survivors)} survivors "
          f"(workers={args.workers}, pdr_timeout={args.pdr_timeout}s)...", flush=True)

    with tempfile.TemporaryDirectory(prefix="mtr_triage_base_") as td_s:
        td = Path(td_s)
        shim_dir = ""
        if not shutil.which("yosys-abc"):
            abc_bin = shutil.which("abc")
            if not abc_bin:
                raise RuntimeError("Neither yosys-abc nor abc found in PATH")
            sdir = td / "bin"
            sdir.mkdir()
            (sdir / "yosys-abc").symlink_to(abc_bin)
            shim_dir = str(sdir)

        flat_il = td / "flat.il"
        gold_il = td / "gold.il"
        rtl_args = " ".join(RTL_FILES)
        ys_prep = (
            f"read_verilog -Isrc {rtl_args}\n"
            f"hierarchy -check -top tt_um_umeshchess_metronome\n"
            f"proc; flatten; opt_expr; opt_clean; memory_dff; memory_map; opt_clean\n"
            f"write_rtlil {flat_il}\n"
            f"{SRAM_CUT}"
            f"opt_clean\n"
            f"rename tt_um_umeshchess_metronome gold\n"
            f"write_rtlil {gold_il}\n"
        )
        subprocess.check_call(["yosys", "-q", "-p", ys_prep], cwd=ROOT)

        tasks = [
            (str(flat_il), str(gold_il), shim_dir, s, not args.refine_unproven, args.pdr_timeout)
            for s in to_check
        ]
        results = {}
        done = 0
        with concurrent.futures.ProcessPoolExecutor(max_workers=args.workers) as ex:
            for mid, status, engine, frame in ex.map(check_one, tasks):
                results[mid] = (status, engine, frame)
                done += 1
                if done % 10 == 0 or done == len(to_check):
                    print(f"  progress: {done}/{len(to_check)} ({time.time()-t0:.1f}s)", flush=True)

    counts = Counter()
    eng_counts = Counter()
    by_file = {"proven_equivalent": Counter(), "cex_divergent": Counter(), "unproven": Counter()}

    for s in survivors:
        if s["id"] in results:
            st, eng, frame = results[s["id"]]
            s["triage"] = st
            s["triage_engine"] = eng
            if frame is not None:
                s["cex_frame"] = frame
            else:
                s.pop("cex_frame", None)
        st = s.get("triage", "unproven")
        eng = s.get("triage_engine", "stage1_induct" if st == "proven_equivalent" else "unknown")
        counts[st] += 1
        eng_counts[eng] += 1
        by_file.setdefault(st, Counter())[s["module_file"]] += 1

    eff_denom = data["total"] - counts["proven_equivalent"]
    lower_pct = round(100.0 * data["killed"] / eff_denom, 1) if eff_denom else 0.0
    upper_denom = data["killed"] + counts["cex_divergent"]
    upper_pct = round(100.0 * data["killed"] / upper_denom, 1) if upper_denom else 0.0

    data["triage_summary"] = {
        "triage_git_commit": subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=Path(__file__).resolve().parent.parent, text=True).strip(),
        "triage_timestamp_utc": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "model_caveat": (
            "Stage 2 cuts the 3 SRAM hard macros; cex_divergent is an upper bound on real "
            "reachable test gaps because a counterexample may rely on memory read responses "
            "a physical SRAM cannot produce."
        ),
        "method": (
            "Two-stage formal triage: Stage 1 Yosys equiv_make + equiv_simple -undef + "
            "equiv_induct -seq 3; Stage 2 SRAM-cut equiv_struct + equiv_miter + "
            f"reset-anchored SymbiYosys abc pdr (setundef -anyseq -undriven, -init -zero, "
            f"aigsmt none, {args.pdr_timeout}s timeout)"
        ),
        "proven_equivalent": counts["proven_equivalent"],
        "cex_divergent": counts["cex_divergent"],
        "unproven": counts["unproven"],
        "timeout_inconclusive": counts["unproven"],
        "engine_breakdown": dict(sorted(eng_counts.items())),
        "lower_bound_score_excl_equiv_pct": lower_pct,
        "upper_bound_score_if_unproven_equiv_pct": upper_pct,
        "proven_equivalent_by_file": dict(sorted(by_file["proven_equivalent"].items())),
        "cex_divergent_by_file": dict(sorted(by_file["cex_divergent"].items())),
        "unproven_by_file": dict(sorted(by_file["unproven"].items())),
    }
    report_path.write_text(json.dumps(data, indent=2) + "\n")

    print(f"Done {report_path.name} in {time.time()-t0:.1f}s:")
    print(f"  proven_equivalent : {counts['proven_equivalent']}  {dict(sorted(eng_counts.items()))}")
    print(f"  cex_divergent     : {counts['cex_divergent']}  (divergent under SRAM-cut model; upper bound on real gaps)")
    print(f"  unproven (tmo)    : {counts['unproven']}")
    print(f"  Kill rate bounds  : {data['killed']}/{eff_denom} ({lower_pct}% lower) .. "
          f"{data['killed']}/{upper_denom} ({upper_pct}% upper if timeouts equiv)\n")


if __name__ == "__main__":
    main()

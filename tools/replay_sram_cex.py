#!/usr/bin/env python3
"""Replay Stage-2 SRAM-cut `abc pdr` CEX witnesses against real behavioral SRAMs in Verilator.

Separates `cex_divergent` survivors into:
  - real_sram_zero_pin     : External pins (uo_out/uio_out/uio_oe) diverge with real zero-init SRAMs
  - real_sram_preload_pin  : External pins diverge with a consistent host-preloadable real SRAM image
  - real_sram_state_only   : Real SRAM contents/A_DOUT diverge during trace, pins not yet diverged
  - sram_cut_artifact      : Witness does not reproduce on real SRAMs (relies on impossible SRAM-cut behavior)
  - extract_failed         : Stage-2 witness extraction failed or timed out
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
from collections import Counter
from datetime import datetime, timezone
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


def run_killable(cmd, cwd=None, env=None, timeout=45):
    proc = subprocess.Popen(
        cmd, cwd=cwd, env=env,
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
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


def extract_witness_one(task):
    """Run Stage-2 abc pdr (aigsmt none) and decode trace.aiw + design_aiger.ywa."""
    flat_il, gold_il, shim_dir, surv, pdr_timeout = task
    mid = surv["id"]
    cmd_direct = re.sub(r"-ctrl\s+\S+\s+\d+\s+\d+\s+", "", surv["cmd"])

    env = os.environ.copy()
    if shim_dir:
        env["PATH"] = f"{shim_dir}:{env['PATH']}"

    with tempfile.TemporaryDirectory(prefix=f"mtr_cex_{mid}_") as td_s:
        td = Path(td_s)
        em_il = td / f"em_{mid}.il"
        ys_eq = (
            f"read_rtlil {flat_il}\n"
            f"{cmd_direct}\n"
            f"{SRAM_CUT}opt_clean\n"
            f"rename tt_um_umeshchess_metronome gate\n"
            f"read_rtlil {gold_il}\n"
            f"equiv_make gold gate equiv\n"
            f"equiv_struct equiv\n"
            f"equiv_miter -trigger -undef emiter equiv\n"
            f"design -stash all\n"
            f"design -copy-from all -as emiter emiter\n"
            f"equiv_remove -gold emiter\n"
            f"opt_expr; opt_clean -purge\n"
            f"write_rtlil {em_il}\n"
        )
        rc, _, _, to = run_killable(["yosys", "-q", "-p", ys_eq], env=env, timeout=30)
        if to or rc != 0 or not em_il.exists():
            return mid, None, "yosys_err"

        il_txt = em_il.read_text()
        in_ports = []
        raw_by_safe = {}
        for m in re.finditer(r"^\s*wire\s+(?:width\s+(\d+)\s+)?input\s+\d+\s+\\(\S+)", il_txt, re.M):
            w = int(m.group(1)) if m.group(1) else 1
            rn = m.group(2)
            sn = rn if re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", rn) else f"p_{len(in_ports)}"
            in_ports.append((rn, sn, w))
            raw_by_safe[sn] = rn

        w_names = [sn for _, sn, _ in in_ports]
        w_decls = [f"  input [{w-1}:0] {sn};" if w > 1 else f"  input {sn};" for _, sn, w in in_ports]
        for sig in ("clk", "rst_n"):
            if sig not in w_names:
                w_names.append(sig)
                w_decls.append(f"  input {sig};")
        conns = [f".\\{rn} ({sn})" if rn != sn else f".{rn}({sn})" for rn, sn, _ in in_ports]

        wrap_sv = td / f"wrap_{mid}.sv"
        wrap_sv.write_text(
            f"module top_emiter ({', '.join(w_names)});\n"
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
            "[options]\nmode prove\naigsmt none\n\n"
            "[engines]\nabc pdr\n\n"
            "[script]\n"
            f"read_rtlil {em_il}\nread_verilog -sv -formal {wrap_sv}\n"
            "prep -top top_emiter\nflatten\nasync2sync\ntechmap\ndffunmap\n"
            "setundef -anyseq -undriven\nsetundef -init -zero\nopt_clean -purge\n\n"
            f"[files]\n{em_il}\n{wrap_sv}\n"
        )
        rc, out, err, to = run_killable(["sby", "-f", str(sby_p)], cwd=td, env=env, timeout=pdr_timeout)
        if to:
            return mid, None, "pdr_timeout"
        aiw = td / f"pdr_{mid}/engine_0/trace.aiw"
        ywa = td / f"pdr_{mid}/model/design_aiger.ywa"
        if not aiw.exists() or not ywa.exists():
            return mid, None, f"no_witness_rc_{rc}"

        ywa_j = json.loads(ywa.read_text())
        in_cnt = ywa_j["input_count"]
        sig_bits = {}
        for inp in ywa_j["inputs"]:
            nm = inp["path"][-1].lstrip("\\")
            canonical = raw_by_safe.get(nm, nm)
            sig_bits.setdefault(canonical, []).append((inp["offset"], inp["input"]))

        steps = []
        for raw_line in aiw.read_text().splitlines():
            line = raw_line.strip()
            if len(line) == in_cnt and set(line) <= {"0", "1", "x", "X"}:
                def get_val(name):
                    v = 0
                    for off, idx in sig_bits.get(name, []):
                        if line[idx] == "1":
                            v |= (1 << off)
                    return v
                steps.append((
                    get_val("rst_n"),
                    get_val("ui_in"),
                    get_val("uio_in"),
                    get_val("sram_l0_dout.i"),
                    get_val("sram_l1_dout.i"),
                    get_val("sram_tape_dout.i"),
                ))
        if not steps:
            return mid, None, "empty_aiw"
        return mid, steps, "ok"


def main():
    t0 = time.time()
    ap = argparse.ArgumentParser()
    ap.add_argument("--input", default="docs/yosys_mutation_btc982303.json")
    ap.add_argument("--output", default="docs/sram_cex_replay_btc982303.json")
    ap.add_argument("--workers", type=int, default=min(4, os.cpu_count() or 2))
    ap.add_argument("--pdr-timeout", type=int, default=45)
    ap.add_argument("--limit", type=int, default=0, help="0 = replay all cex_divergent")
    args = ap.parse_args()

    in_path = ROOT / args.input
    data = json.loads(in_path.read_text())
    cex_survs = [s for s in data["survivors"] if s.get("triage") == "cex_divergent"]
    if args.limit > 0:
        cex_survs = cex_survs[:args.limit]
    print(f"[1/4] Preparing RTL & extracting Stage-2 witnesses for {len(cex_survs)} cex_divergent mutants (workers={args.workers})...")

    with tempfile.TemporaryDirectory(prefix="mtr_sram_replay_") as td_s:
        td = Path(td_s)
        shim_dir = ""
        if not shutil.which("yosys-abc"):
            abc_bin = shutil.which("abc")
            sdir = td / "bin"; sdir.mkdir()
            (sdir / "yosys-abc").symlink_to(abc_bin)
            shim_dir = str(sdir)

        flat_il = td / "flat.il"
        gold_il = td / "gold.il"
        rtl_args = " ".join(RTL_FILES)
        subprocess.check_call(["yosys", "-q", "-p",
            f"read_verilog -Isrc {rtl_args}\n"
            f"hierarchy -check -top tt_um_umeshchess_metronome\n"
            f"proc; flatten; opt_expr; opt_clean; memory_dff; memory_map; opt_clean\n"
            f"write_rtlil {flat_il}\n"
            f"{SRAM_CUT}opt_clean\n"
            f"rename tt_um_umeshchess_metronome gold\n"
            f"write_rtlil {gold_il}\n"
        ], cwd=ROOT)

        # Extract Stage-2 witnesses in parallel
        witnesses = {}
        extract_status = {}
        tasks = [(str(flat_il), str(gold_il), shim_dir, s, args.pdr_timeout) for s in cex_survs]
        done = 0
        with concurrent.futures.ProcessPoolExecutor(max_workers=args.workers) as ex:
            futs = [ex.submit(extract_witness_one, t) for t in tasks]
            for fut in concurrent.futures.as_completed(futs):
                mid, steps, st = fut.result()
                done += 1
                extract_status[mid] = st
                if steps is not None:
                    witnesses[mid] = steps
                if done % 10 == 0 or done == len(tasks):
                    print(f"  Extracted {done}/{len(tasks)} ({len(witnesses)} ok) [{time.time()-t0:.1f}s]", flush=True)

        # Build single muxed Verilator binary containing all selected mutants behind mutsel (1..N)
        print(f"[2/4] Building muxed real-SRAM Verilator replay harness for {len(witnesses)} witnesses...")
        idx_to_mid = {}
        mut_cmds = []
        ctrl_bits = max(1, (len(witnesses) + 1).bit_length())
        for idx, s in enumerate([s for s in cex_survs if s["id"] in witnesses], start=1):
            idx_to_mid[idx] = s["id"]
            # Re-bind -ctrl mutsel <ctrl_bits> <idx>
            cmd_rebound = re.sub(r"-ctrl\s+\S+\s+\d+\s+\d+", f"-ctrl mutsel {ctrl_bits} {idx}", s["cmd"])
            mut_cmds.append(cmd_rebound)

        mut_ys = td / "apply_muts.ys"
        mut_v = td / "dut_mut_replay.v"
        mut_ys.write_text(
            f"read_rtlil {flat_il}\n"
            + "\n".join(mut_cmds) + "\n"
            + "opt_clean\n"
            + f"write_verilog -noattr {mut_v}\n"
        )
        subprocess.check_call(["yosys", "-q", "-s", str(mut_ys)], cwd=ROOT)

        # Discover exact flattened SRAM instance names inside mut_v
        mv_txt = mut_v.read_text()
        sram_insts = re.findall(r"RM_IHPSG13_1P_512x32_c2_bm_bist\s+(\\?\S+)\s*\(", mv_txt)
        print(f"  Found SRAM instances in elaborated netlist: {sram_insts}")
        s0_inst = next(x for x in sram_insts if "l0" in x)
        s1_inst = next(x for x in sram_insts if "l1" in x)
        st_inst = next(x for x in sram_insts if "tape" in x)

        # Write witness hex files (one line per cycle: rst_n ui_in uio_in s0_dout s1_dout st_dout)
        wdir = td / "wit"
        wdir.mkdir()
        for idx, mid in idx_to_mid.items():
            lines = [f"{r:x} {ui:02x} {uio:02x} {d0:08x} {d1:08x} {dt:08x}" for r, ui, uio, d0, d1, dt in witnesses[mid]]
            (wdir / f"w_{idx}.txt").write_text("\n".join(lines) + "\n")

        tb_sv = td / "tb_sram_replay.sv"
        tb_sv.write_text(f"""`timescale 1ns/1ps
module tb_sram_replay;
    logic clk = 1'b0;
    logic rst_n = 1'b0;
    logic ena = 1'b1;
    logic [7:0] ui_in = 8'h00;
    logic [7:0] uio_in = 8'h00;

    logic [7:0] g_uo, g_uio_out, g_uio_oe;
    logic [7:0] m_uo, m_uio_out, m_uio_oe;
    logic [{ctrl_bits-1}:0] mutsel = '0;

    tt_um_umeshchess_metronome u_gold (
        .ui_in(ui_in), .uo_out(g_uo), .uio_in(uio_in),
        .uio_out(g_uio_out), .uio_oe(g_uio_oe),
        .ena(ena), .clk(clk), .rst_n(rst_n), .mutsel({ctrl_bits}'d0)
    );
    tt_um_umeshchess_metronome u_mut (
        .ui_in(ui_in), .uo_out(m_uo), .uio_in(uio_in),
        .uio_out(m_uio_out), .uio_oe(m_uio_oe),
        .ena(ena), .clk(clk), .rst_n(rst_n), .mutsel(mutsel)
    );

    localparam int MAX_T = 2048;
    int t_len;
    logic        tr_rst [0:MAX_T-1];
    logic [7:0]  tr_ui  [0:MAX_T-1];
    logic [7:0]  tr_uio [0:MAX_T-1];
    logic [31:0] tr_d0  [0:MAX_T-1];
    logic [31:0] tr_d1  [0:MAX_T-1];
    logic [31:0] tr_dt  [0:MAX_T-1];

    logic [31:0] pre0 [0:511], pre1 [0:511], pret [0:511];
    bit          has0 [0:511], has1 [0:511], hast [0:511];
    bit          wr0  [0:511], wr1  [0:511], wrt  [0:511];

    task automatic init_srams(input bit use_pre);
        for (int a = 0; a < 512; a++) begin
            u_gold.{s0_inst}.mem[a] = use_pre ? pre0[a] : 32'd0;
            u_mut.{s0_inst}.mem[a]  = use_pre ? pre0[a] : 32'd0;
            u_gold.{s1_inst}.mem[a] = use_pre ? pre1[a] : 32'd0;
            u_mut.{s1_inst}.mem[a]  = use_pre ? pre1[a] : 32'd0;
            u_gold.{st_inst}.mem[a] = use_pre ? pret[a] : 32'd0;
            u_mut.{st_inst}.mem[a]  = use_pre ? pret[a] : 32'd0;
        end
        u_gold.{s0_inst}.A_DOUT = 32'd0; u_mut.{s0_inst}.A_DOUT = 32'd0;
        u_gold.{s1_inst}.A_DOUT = 32'd0; u_mut.{s1_inst}.A_DOUT = 32'd0;
        u_gold.{st_inst}.A_DOUT = 32'd0; u_mut.{st_inst}.A_DOUT = 32'd0;
    endtask

    function automatic bit sram_diff();
        if (u_gold.{s0_inst}.A_DOUT !== u_mut.{s0_inst}.A_DOUT) return 1'b1;
        if (u_gold.{s1_inst}.A_DOUT !== u_mut.{s1_inst}.A_DOUT) return 1'b1;
        if (u_gold.{st_inst}.A_DOUT !== u_mut.{st_inst}.A_DOUT) return 1'b1;
        for (int a = 0; a < 512; a++) begin
            if (u_gold.{s0_inst}.mem[a] !== u_mut.{s0_inst}.mem[a]) return 1'b1;
            if (u_gold.{s1_inst}.mem[a] !== u_mut.{s1_inst}.mem[a]) return 1'b1;
            if (u_gold.{st_inst}.mem[a] !== u_mut.{st_inst}.mem[a]) return 1'b1;
        end
        return 1'b0;
    endfunction

    task automatic step_clk();
        #1; clk = 1'b1; #1; clk = 1'b0; #1;
    endtask

    task automatic run_replay(input bit use_pre, output int pin_cyc, output bit state_div);
        pin_cyc = -1;
        // Reset chips cleanly
        rst_n = 1'b0; ui_in = 8'h00; uio_in = 8'h00;
        init_srams(use_pre);
        step_clk();
        init_srams(use_pre);
        for (int t = 0; t < t_len; t++) begin
            rst_n  = tr_rst[t];
            ui_in  = tr_ui[t];
            uio_in = tr_uio[t];
            #1;
            if (pin_cyc < 0 && (g_uo !== m_uo || g_uio_out !== m_uio_out || g_uio_oe !== m_uio_oe))
                pin_cyc = t;
            clk = 1'b1; #1; clk = 1'b0; #1;
            if (pin_cyc < 0 && (g_uo !== m_uo || g_uio_out !== m_uio_out || g_uio_oe !== m_uio_oe))
                pin_cyc = t;
        end
        state_div = sram_diff();
    endtask

    int idx_arg, fd, r, pin_zero, pin_pre, incon_cnt;
    bit st_zero, st_pre;
    string fname;

    initial begin
        if (!$value$plusargs("IDX=%d", idx_arg)) $fatal(1, "Missing +IDX");
        if (!$value$plusargs("WFILE=%s", fname)) $fatal(1, "Missing +WFILE");
        mutsel = idx_arg[{ctrl_bits-1}:0];

        fd = $fopen(fname, "r");
        t_len = 0;
        while (!$feof(fd) && t_len < MAX_T) begin
            r = $fscanf(fd, "%h %h %h %h %h %h\\n",
                        tr_rst[t_len], tr_ui[t_len], tr_uio[t_len],
                        tr_d0[t_len], tr_d1[t_len], tr_dt[t_len]);
            if (r == 6) t_len++;
        end
        $fclose(fd);

        // Pass 1: zero-init real SRAM replay
        run_replay(1'b0, pin_zero, st_zero);

        // Pass 2: derive consistent initial SRAM image from u_gold reads vs witness sram_*_dout
        for (int a = 0; a < 512; a++) begin
            pre0[a] = 32'd0; pre1[a] = 32'd0; pret[a] = 32'd0;
            has0[a] = 1'b0;  has1[a] = 1'b0;  hast[a] = 1'b0;
            wr0[a]  = 1'b0;  wr1[a]  = 1'b0;  wrt[a]  = 1'b0;
        end
        incon_cnt = 0;
        rst_n = 1'b0; ui_in = 8'h00; uio_in = 8'h00;
        init_srams(1'b0);
        step_clk();
        init_srams(1'b0);
        begin
            bit p_r0, p_r1, p_rt;
            logic [8:0] p_a0, p_a1, p_at;
            p_r0 = 0; p_r1 = 0; p_rt = 0; p_a0 = 0; p_a1 = 0; p_at = 0;
            for (int t = 0; t < t_len; t++) begin
                rst_n  = tr_rst[t];
                ui_in  = tr_ui[t];
                uio_in = tr_uio[t];
                #1;
                if (p_r0 && !wr0[p_a0]) begin
                    if (!has0[p_a0]) begin pre0[p_a0] = tr_d0[t]; has0[p_a0] = 1'b1; end
                    else if (pre0[p_a0] !== tr_d0[t]) incon_cnt++;
                end
                if (p_r1 && !wr1[p_a1]) begin
                    if (!has1[p_a1]) begin pre1[p_a1] = tr_d1[t]; has1[p_a1] = 1'b1; end
                    else if (pre1[p_a1] !== tr_d1[t]) incon_cnt++;
                end
                if (p_rt && !wrt[p_at]) begin
                    if (!hast[p_at]) begin pret[p_at] = tr_dt[t]; hast[p_at] = 1'b1; end
                    else if (pret[p_at] !== tr_dt[t]) incon_cnt++;
                end
                // Sample SRAM control ports before posedge
                p_r0 = u_gold.{s0_inst}.A_MEN && u_gold.{s0_inst}.A_REN;
                p_a0 = u_gold.{s0_inst}.A_ADDR;
                if (u_gold.{s0_inst}.A_MEN && u_gold.{s0_inst}.A_WEN) wr0[u_gold.{s0_inst}.A_ADDR] = 1'b1;

                p_r1 = u_gold.{s1_inst}.A_MEN && u_gold.{s1_inst}.A_REN;
                p_a1 = u_gold.{s1_inst}.A_ADDR;
                if (u_gold.{s1_inst}.A_MEN && u_gold.{s1_inst}.A_WEN) wr1[u_gold.{s1_inst}.A_ADDR] = 1'b1;

                p_rt = u_gold.{st_inst}.A_MEN && u_gold.{st_inst}.A_REN;
                p_at = u_gold.{st_inst}.A_ADDR;
                if (u_gold.{st_inst}.A_MEN && u_gold.{st_inst}.A_WEN) wrt[u_gold.{st_inst}.A_ADDR] = 1'b1;

                // Force u_gold SRAM dout to witness during discovery pass so control flow follows witness
                clk = 1'b1; #1;
                u_gold.{s0_inst}.A_DOUT = tr_d0[t];
                u_gold.{s1_inst}.A_DOUT = tr_d1[t];
                u_gold.{st_inst}.A_DOUT = tr_dt[t];
                clk = 1'b0; #1;
            end
        end

        // Pass 3: replay with derived consistent SRAM preload (zero forcing!)
        run_replay(1'b1, pin_pre, st_pre);

        $display("REPLAY idx=%0d len=%0d pin_zero=%0d st_zero=%0d pin_pre=%0d st_pre=%0d incon=%0d",
                 idx_arg, t_len, pin_zero, st_zero, pin_pre, st_pre, incon_cnt);
        $finish;
    end
endmodule
""")

        obj_dir = td / "obj_replay"
        c = subprocess.run([
            "verilator", "-j", "0", "--binary", "--timing", "--timescale", "1ns/1ps",
            "--x-initial", "0", "--top-module", "tb_sram_replay",
            "-Wno-fatal", "-Wno-TIMESCALEMOD", "-Mdir", str(obj_dir),
            str(mut_v), str(ROOT / "test/sram_model/rm_ihpsg13_1p_512x32_sim.v"), str(tb_sv),
        ], capture_output=True, text=True)
        if c.returncode != 0:
            print(c.stdout, c.stderr)
            raise RuntimeError("Verilator build failed")

        print(f"[3/4] Running real-SRAM Verilator replay on {len(idx_to_mid)} witnesses...")
        sim_bin = str(obj_dir / "Vtb_sram_replay")
        results = []
        counts = Counter()

        # First handle any extraction failures
        for s in cex_survs:
            mid = s["id"]
            if mid not in witnesses:
                counts["extract_failed"] += 1
                results.append({
                    "id": mid, "src": s.get("src"), "wire": s.get("wire"),
                    "cex_frame": s.get("cex_frame"),
                    "classification": "extract_failed",
                    "reason": extract_status.get(mid),
                })

        for idx, mid in idx_to_mid.items():
            s = next(x for x in cex_survs if x["id"] == mid)
            r = subprocess.run(
                [sim_bin, f"+IDX={idx}", f"+WFILE={wdir / f'w_{idx}.txt'}"],
                capture_output=True, text=True, timeout=30,
            )
            m = re.search(
                r"REPLAY idx=(\d+) len=(\d+) pin_zero=(-?\d+) st_zero=(\d+) pin_pre=(-?\d+) st_pre=(\d+) incon=(\d+)",
                r.stdout,
            )
            if not m:
                counts["replay_err"] += 1
                results.append({"id": mid, "classification": "replay_err", "out": r.stdout[-200:]})
                continue
            wlen = int(m.group(2))
            pin_zero, st_zero = int(m.group(3)), int(m.group(4))
            pin_pre, st_pre = int(m.group(5)), int(m.group(6))
            incon = int(m.group(7))

            if pin_zero >= 0:
                cls = "real_sram_zero_pin"
            elif pin_pre >= 0:
                cls = "real_sram_preload_pin"
            elif st_zero or st_pre:
                cls = "real_sram_state_only"
            else:
                cls = "sram_cut_artifact"

            counts[cls] += 1
            results.append({
                "id": mid,
                "src": s.get("src"),
                "wire": s.get("wire"),
                "cex_frame": s.get("cex_frame"),
                "witness_len": wlen,
                "pin_zero_cyc": pin_zero,
                "state_zero": bool(st_zero),
                "pin_preload_cyc": pin_pre,
                "state_preload": bool(st_pre),
                "sram_inconsistent_reads": incon,
                "classification": cls,
            })

        report = {
            "input_report": args.input,
            "timestamp_utc": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
            "elapsed_sec": round(time.time() - t0, 2),
            "total_cex_divergent": len(cex_survs),
            "summary": dict(counts),
            "confirmed_real_sram_total": counts["real_sram_zero_pin"] + counts["real_sram_preload_pin"] + counts["real_sram_state_only"],
            "confirmed_real_sram_pin_observable": counts["real_sram_zero_pin"] + counts["real_sram_preload_pin"],
            "note": (
                "Replays Stage-2 SRAM-cut abc pdr witnesses against real behavioral RM_IHPSG13_1P_512x32_c2_bm_bist "
                "macros in Verilator (--x-initial 0). 'sram_cut_artifact' means the specific Stage-2 SRAM-cut witness "
                "did not reproduce divergence on real SRAMs (not a formal proof that no other real-SRAM trace exists)."
            ),
            "mutants": sorted(results, key=lambda x: x["id"]),
        }
        out_path = ROOT / args.output
        out_path.write_text(json.dumps(report, indent=2) + "\n")
        print(f"\n[4/4] Done in {report['elapsed_sec']}s — wrote {out_path}")
        print(json.dumps({
            "total_cex_divergent": report["total_cex_divergent"],
            "summary": report["summary"],
            "confirmed_real_sram_pin_observable": report["confirmed_real_sram_pin_observable"],
            "confirmed_real_sram_total": report["confirmed_real_sram_total"],
        }, indent=2))


if __name__ == "__main__":
    main()

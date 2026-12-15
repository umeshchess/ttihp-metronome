#!/usr/bin/env python3
"""Targeted RTL Mutation Testing — verifies Formal + SV suites kill injected bugs."""

import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

MUTANTS = [
    (
        "M1_PINFAB_OD_CONTENTION",
        "src/mtr_pinfab.v",
        "next_out[i] = (od_en_14[i]) ? 1'b0 : val_flt;",
        "next_out[i] = val_flt;",
        ["sby", "-f", "formal/pinfab_safety.sby"],
    ),
    (
        "M2_LANE_TC1_REP_JITTER",
        "src/mtr_lane.v",
        "rep_cnt <= rep_cnt - 5'd1;",
        "rep_cnt <= rep_cnt - 5'd2;",
        ["sby", "-f", "formal/lane_tc1.sby"],
    ),
    (
        "M3_FIFO_OVERFLOW_GUARD",
        "src/mtr_fifo.v",
        "wire do_wr = wr_en && (!full || rd_en);",
        "wire do_wr = wr_en;",
        ["sby", "-f", "formal/fifo_integrity.sby"],
    ),
    (
        "M4_TAPE_DISARMED_WRITE",
        "src/mtr_tape.v",
        "assign tape_active = cfg_arm && !done;",
        "assign tape_active = 1'b1;",
        ["sby", "-f", "formal/tape_safety.sby"],
    ),
    (
        "M5_CRC_FEEDBACK_BROKEN",
        "src/mtr_crc.v",
        "fb        = cur[0] ^ din;",
        "fb        = cur[0];",
        ["bash", "-c", "verilator -j 0 --binary --timing --timescale 1ns/1ps --x-initial unique --assert -Isrc -Wno-UNUSEDSIGNAL --top-module tb_crc src/mtr_crc.v test/tb_crc.sv -Mdir /tmp/obj_mut && /tmp/obj_mut/Vtb_crc"],
    ),
]

killed = 0
for name, rel_path, old, new, cmd in MUTANTS:
    p = ROOT / rel_path
    orig = p.read_text()
    assert old in orig, f"{name}: pattern not found in {rel_path}"
    try:
        p.write_text(orig.replace(old, new, 1))
        res = subprocess.run(cmd, cwd=ROOT, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        if res.returncode != 0:
            print(f"[KILLED]   {name}")
            killed += 1
        else:
            print(f"[SURVIVED] {name}  <-- VERIFICATION GAP!")
    finally:
        p.write_text(orig)

print(f"\nMutation Score: {killed}/{len(MUTANTS)} ({100.0 * killed / len(MUTANTS):.1f}%)")
if killed != len(MUTANTS):
    raise SystemExit(1)

#!/usr/bin/env bash
set -euo pipefail

echo "=== [1/4] SymbiYosys Formal k-Induction Proofs (4/4) ==="
for sby_file in formal/pinfab_safety.sby formal/lane_tc1.sby formal/fifo_integrity.sby formal/tape_safety.sby; do
    echo "--> $sby_file"
    sby -f "$sby_file" >/dev/null
    echo "    PASS"
done

echo "=== [2/4] Verilator SystemVerilog Suites (11/11 — 12 Protocols + Target Roles + Symmetry + Robustness) ==="
VFLAGS="-j 0 --binary --timing --timescale 1ns/1ps --x-initial unique --assert -DSIM -Isrc -Wno-UNUSEDSIGNAL -Wno-UNUSEDPARAM -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC"
CHIP_SRCS="src/sram_bb.v src/project.v src/mtr_host_spi.v src/mtr_pinfab.v src/mtr_lane.v src/mtr_decode.v src/mtr_fifo.v src/mtr_crc.v src/mtr_btu.v src/mtr_tape.v test/sram_model/rm_ihpsg13_1p_512x32_sim.v"

verilator $VFLAGS --top-module tb_crc src/mtr_crc.v test/tb_crc.sv -Mdir /tmp/obj_crc >/dev/null
/tmp/obj_crc/Vtb_crc

verilator $VFLAGS --top-module tb_btu_crc src/mtr_crc.v src/mtr_btu.v test/tb_btu_crc.sv -Mdir /tmp/obj_btu >/dev/null
timeout 5 /tmp/obj_btu/Vtb_btu_crc

verilator $VFLAGS --top-module tb_top $CHIP_SRCS test/tb_top.sv -Mdir /tmp/obj_top >/dev/null
timeout 10 /tmp/obj_top/Vtb_top

verilator $VFLAGS --top-module tb_protocols $CHIP_SRCS test/tb_protocols.sv -Mdir /tmp/obj_proto >/dev/null
timeout 10 /tmp/obj_proto/Vtb_protocols

verilator $VFLAGS --top-module tb_rubric_protocols $CHIP_SRCS test/tb_rubric_protocols.sv -Mdir /tmp/obj_rubric >/dev/null
timeout 20 /tmp/obj_rubric/Vtb_rubric_protocols

verilator $VFLAGS --top-module tb_mut_killer $CHIP_SRCS test/tb_mut_killer.sv -Mdir /tmp/obj_mutk >/dev/null
timeout 20 /tmp/obj_mutk/Vtb_mut_killer

verilator $VFLAGS --top-module tb_showcase $CHIP_SRCS test/tb_showcase.sv -Mdir /tmp/obj_show >/dev/null
timeout 20 /tmp/obj_show/Vtb_showcase

verilator $VFLAGS --top-module tb_blind_protocols $CHIP_SRCS test/tb_blind_protocols.sv -Mdir /tmp/obj_blind >/dev/null
timeout 90 /tmp/obj_blind/Vtb_blind_protocols

verilator $VFLAGS --top-module tb_lane_proj_killer $CHIP_SRCS test/tb_lane_proj_killer.sv -Mdir /tmp/obj_lpk >/dev/null
timeout 30 /tmp/obj_lpk/Vtb_lane_proj_killer

verilator $VFLAGS --top-module tb_robustness $CHIP_SRCS test/tb_robustness.sv -Mdir /tmp/obj_robust >/dev/null
timeout 30 /tmp/obj_robust/Vtb_robustness

verilator $VFLAGS --top-module tb_cex_regression $CHIP_SRCS test/tb_cex_regression.sv -Mdir /tmp/obj_cexreg >/dev/null
timeout 30 /tmp/obj_cexreg/Vtb_cex_regression

echo "=== [3/4] Targeted Formal+SV RTL Mutation Check (5/5) ==="
python3 tools/run_mutation.py

echo "=== [4/4] Differential ISA Fuzzing vs Golden Python ISS ==="
python3 tools/run_isa_fuzz.py

echo "=== ALL FORMAL (4/4) + VERILATOR (11/11) + MUTATION (5/5) + ISA FUZZ PASSED ==="

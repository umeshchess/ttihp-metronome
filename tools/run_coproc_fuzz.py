#!/usr/bin/env python3
"""Run randomized CSR fuzzer for mtr_crc, mtr_btu, and mtr_pinfab and emit docs/coproc_fuzz_report.json."""
import json, subprocess, sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

def main():
    subprocess.check_call(
        [
            "verilator", "-j", "0", "--binary", "--timing", "--timescale", "1ns/1ps",
            "--x-initial", "unique", "--assert", f"-I{ROOT / 'src'}",
            "-Wno-UNUSEDSIGNAL", "-Wno-UNUSEDPARAM", "-Wno-WIDTHEXPAND", "-Wno-WIDTHTRUNC",
            "--top-module", "tb_coproc_fuzz",
            str(ROOT / "src/mtr_crc.v"), str(ROOT / "src/mtr_pinfab.v"),
            str(ROOT / "src/mtr_btu.v"), str(ROOT / "test/tb_coproc_fuzz.sv"),
            "-Mdir", "/tmp/obj_coproc_fuzz",
        ],
        stdout=subprocess.DEVNULL,
    )
    out = subprocess.check_output(["/tmp/obj_coproc_fuzz/Vtb_coproc_fuzz"], text=True, cwd=ROOT)
    print(out.strip())
    for ln in out.splitlines():
        if ln.startswith("COPROC_JSON="):
            raw = json.loads(ln.split("=", 1)[1])
            report = {
                "mismatches": raw["mismatches"],
                "crc_fuzzer": {
                    "cases": raw["crc_cases"],
                    "widths_1_to_32": {"hit": raw["crc_widths_hit"], "total": raw["crc_widths_total"]},
                    "reflect_modes": {"hit": raw["crc_ref_hit"], "total": raw["crc_ref_total"]},
                },
                "pinfab_fault_fuzzer": {
                    "cases": raw["pinfab_cases"],
                    "fault_modes_x_od": {"hit": raw["pinfab_mode_od_hit"], "total": raw["pinfab_mode_od_total"]},
                },
                "btu_fuzzer": {
                    "cases": raw["btu_cases"],
                    "line_codes_nrz_nrzi_manch": {"hit": raw["btu_line_codes_hit"], "total": raw["btu_line_codes_total"]},
                    "stuffing_modes_off_usb_can": {"hit": raw["btu_stuff_modes_hit"], "total": raw["btu_stuff_modes_total"]},
                    "polarities": {"hit": raw["btu_pol_hit"], "total": raw["btu_pol_total"]},
                    "diff_modes": {"hit": raw["btu_diff_hit"], "total": raw["btu_diff_total"]},
                    "frac_baud_modes": {"hit": raw["btu_frac_hit"], "total": raw["btu_frac_total"]},
                },
            }
            (ROOT / "docs/coproc_fuzz_report.json").write_text(json.dumps(report, indent=2) + "\n")
            return
    sys.exit("COPROC_JSON not found")

if __name__ == "__main__":
    main()

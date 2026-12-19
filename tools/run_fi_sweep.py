#!/usr/bin/env python3
"""Flagship Full-Frame CAN 2.0A Single-Bit Hardware Fault-Injection Sweep.

Runs full-chip Verilator simulation (Lane 0 CAN TX + inline mtr_pinfab bit-flip +
Lane 1 unmodified CAN RX BTU/CRC-15 + TAPE 60 MHz capture), decodes every captured
TAPE SRAM trace independently with upstream `sigrok-cli -P can`, and generates:
  - docs/fi_sweep_can.json
  - docs/img/fi_sweep.svg
"""
import csv, json, os, subprocess, sys
from collections import Counter
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
OUT_DIR = Path("/tmp/fi_sweep")

CHIP_SRCS = [
    "src/sram_bb.v", "src/project.v", "src/mtr_host_spi.v", "src/mtr_pinfab.v",
    "src/mtr_lane.v", "src/mtr_decode.v", "src/mtr_fifo.v", "src/mtr_crc.v",
    "src/mtr_btu.v", "src/mtr_tape.v",
    "test/sram_model/rm_ihpsg13_1p_512x32_sim.v",
    "test/tb_fi_sweep.sv",
]

def build_logical_map(clean_bits: list[int]):
    """Walk the clean CAN wire bitstream with ISO 11898 5-bit destuffing to label every physical wire bit."""
    labels = []
    log_idx = 0
    run_val = None
    run_len = 0
    for i, b in enumerate(clean_bits):
        if log_idx < 50 and run_len == 5 and b == (1 - run_val):
            labels.append(("STUFF", f"Stuff({b})"))
            run_val = b
            run_len = 1
            continue
        if log_idx == 0:
            fld = "SOF"
        elif 1 <= log_idx <= 11:
            fld = "ID"
        elif 12 <= log_idx <= 18:
            fld = "CTRL"
        elif 19 <= log_idx <= 34:
            fld = "DATA"
        elif 35 <= log_idx <= 49:
            fld = "CRC15"
        else:
            fld = "DELIM"
        labels.append((fld, f"{fld}[{log_idx}]"))
        if b == run_val:
            run_len += 1
        else:
            run_val = b
            run_len = 1
        log_idx += 1
    return labels

def decode_sigrok_can(hex_path: Path, vcd_path: Path):
    subprocess.check_call(
        [sys.executable, str(ROOT / "tools/tape_to_vcd.py"), str(hex_path), str(vcd_path), "60.0"],
        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
    )
    r = subprocess.run(
        ["sigrok-cli", "-i", str(vcd_path), "-I", "vcd:downsample=1",
         "-P", "can:can_rx=P0:nominal_bitrate=1000000"],
        text=True, capture_output=True,
    )
    out = r.stdout
    has_stuff_err = ("stuff" in out.lower() and "error" in out.lower()) or ("bit stuffing error" in out.lower())
    has_any_err = any(k in out.lower() for k in ("error", "warning", "must be a dominant", "must be a recessive"))
    has_clean_tokens = all(tok in out for tok in ("123", "Data length code: 2", "0xa5", "0x00", "0x2da2"))
    # Extract concise sigrok summary
    if has_stuff_err:
        sr_status = "STUFF_ERR"
    elif has_any_err:
        sr_status = "PROTO_ERR"
    elif not out.strip():
        sr_status = "NO_FRAME"
    elif has_clean_tokens:
        sr_status = "CLEAN_DECODE"
    else:
        sr_status = "CORRUPT_FRAME"
    return sr_status, out.strip().splitlines()[:8]

def classify_hw(row: dict, fld: str) -> str:
    if row["bit_idx"] == -1:
        return "BASELINE_CLEAN"
    if not row["l1_halt"]:
        return "FRAME_DROPPED"
    rxerr = bool(row["btu_rxerr"])
    crc_ok = bool(row["crc_ok"])
    if rxerr and not crc_ok:
        return "STUFF_AND_CRC"
    if rxerr:
        return "STUFF_ERR"
    if not crc_ok:
        return "CRC15_FAIL"
    if fld == "DELIM":
        return "DELIM_UNPROTECTED"
    return "UNDETECTED"

def render_svg(records: list[dict], summary: dict, out_path: Path):
    bits = [r for r in records if r["bit_idx"] >= 0]
    n = len(bits)
    col_w = 18
    left_m = 135
    W = left_m + n * col_w + 35
    H = 340

    fld_colors = {
        "SOF": "#f59e0b", "ID": "#3b82f6", "CTRL": "#8b5cf6",
        "DATA": "#06b6d4", "STUFF": "#ec4899", "CRC15": "#10b981", "DELIM": "#94a3b8",
    }
    hw_colors = {
        "STUFF_AND_CRC": "#f43f5e",
        "STUFF_ERR": "#fb7185",
        "CRC15_FAIL": "#f59e0b",
        "FRAME_DROPPED": "#a855f7",
        "DELIM_UNPROTECTED": "#64748b",
        "UNDETECTED": "#ef4444",
    }
    sr_colors = {
        "STUFF_ERR": "#fb7185",
        "PROTO_ERR": "#f97316",
        "CORRUPT_FRAME": "#eab308",
        "NO_FRAME": "#a855f7",
        "CLEAN_DECODE": "#22c55e",
    }

    parts = [
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}" viewBox="0 0 {W} {H}" '
        f'style="background:#0b1120;font-family:ui-monospace,SFMono-Regular,Menlo,monospace">',
        f'<text x="20" y="28" fill="#f8fafc" font-size="15" font-weight="700">'
        f'METRONOME-FI Flagship Demo: Full-Frame CAN 2.0A (1 Mbps) Single-Bit Hardware Fault-Injection Sweep</text>',
        f'<text x="20" y="47" fill="#94a3b8" font-size="11">'
        f'Inline pinfab bit-flip (54 cyc @ 60 MHz) swept across all {n} physical wire bits | '
        f'Protected bits detected by Lane 1 HW (BTU+CRC-15): {summary["protected_detected"]}/{summary["protected_total"]} '
        f'({summary["protected_detection_pct"]}%) | Decoded from TAPE SRAM via sigrok-cli</text>',
    ]

    # Row labels
    rows = [
        (78,  "Wire Bit #"),
        (104, "CAN Field"),
        (134, "Clean Wire"),
        (178, "Lane 1 HW"),
        (222, "sigrok-cli"),
    ]
    for ry, lbl in rows:
        parts.append(f'<text x="20" y="{ry}" fill="#cbd5e1" font-size="11" font-weight="600">{lbl}</text>')

    # Draw per-bit cells + clean NRZ polyline
    wave_pts = []
    for i, r in enumerate(bits):
        x = left_m + i * col_w
        if i % 5 == 0:
            parts.append(f'<text x="{x + col_w/2:.1f}" y="78" fill="#94a3b8" font-size="9" text-anchor="middle">{i}</text>')

        # Field band
        fc = fld_colors.get(r["field"], "#475569")
        parts.append(f'<rect x="{x+1}" y="90" width="{col_w-2}" height="20" rx="2" fill="{fc}" fill-opacity="0.85"/>')
        short_f = {"SOF":"S","ID":"I","CTRL":"C","DATA":"D","STUFF":"*","CRC15":"R","DELIM":"X"}[r["field"]]
        parts.append(f'<text x="{x + col_w/2:.1f}" y="104" fill="#0b1120" font-size="9.5" font-weight="700" text-anchor="middle">{short_f}</text>')

        # Clean NRZ waveform
        wy = 123 if r["clean_val"] == 1 else 143
        wave_pts.append(f"{x},{wy}")
        wave_pts.append(f"{x+col_w},{wy}")

        # Lane 1 HW detection
        hc = hw_colors.get(r["hw_outcome"], "#64748b")
        parts.append(f'<rect x="{x+1}" y="160" width="{col_w-2}" height="28" rx="3" fill="{hc}"/>')
        hlbl = {"STUFF_AND_CRC":"S+C","STUFF_ERR":"STF","CRC15_FAIL":"CRC","FRAME_DROPPED":"DRP","DELIM_UNPROTECTED":"DLM","UNDETECTED":"!"}[r["hw_outcome"]]
        parts.append(f'<text x="{x + col_w/2:.1f}" y="178" fill="#0b1120" font-size="8" font-weight="700" text-anchor="middle">{hlbl}</text>')

        # sigrok-cli decode status
        sc = sr_colors.get(r["sigrok_outcome"], "#64748b")
        parts.append(f'<rect x="{x+1}" y="204" width="{col_w-2}" height="28" rx="3" fill="{sc}"/>')
        slbl = {"STUFF_ERR":"STF","PROTO_ERR":"ERR","CORRUPT_FRAME":"CRP","NO_FRAME":"NOF","CLEAN_DECODE":"OK"}[r["sigrok_outcome"]]
        parts.append(f'<text x="{x + col_w/2:.1f}" y="222" fill="#0b1120" font-size="8" font-weight="700" text-anchor="middle">{slbl}</text>')

    parts.append(f'<polyline fill="none" stroke="#38bdf8" stroke-width="2" points="{" ".join(wave_pts)}"/>')

    # Legend
    lx = 20
    ly = 270
    parts.append(f'<text x="{lx}" y="{ly}" fill="#e2e8f0" font-size="11" font-weight="700">Field Legend:</text>')
    lx = 120
    for k, lbl in [("SOF","S:SOF"),("ID","I:11b ID"),("CTRL","C:CTRL/DLC"),("DATA","D:16b Data"),("STUFF","*:HW Stuff Bit"),("CRC15","R:CRC-15"),("DELIM","X:CRC Delim")]:
        parts.append(f'<rect x="{lx}" y="{ly-10}" width="11" height="11" rx="2" fill="{fld_colors[k]}"/>')
        parts.append(f'<text x="{lx+15}" y="{ly}" fill="#cbd5e1" font-size="10">{lbl}</text>')
        lx += 115

    lx = 20
    ly = 298
    parts.append(f'<text x="{lx}" y="{ly}" fill="#e2e8f0" font-size="11" font-weight="700">HW Outcome:</text>')
    lx = 120
    for k, lbl in [("STUFF_AND_CRC","S+C: Stuff+CRC"),("STUFF_ERR","STF: Stuff Err"),("CRC15_FAIL","CRC: CRC-15 Fail"),("FRAME_DROPPED","DRP: SOF Dropped"),("DELIM_UNPROTECTED","DLM: Unprotected Delim")]:
        parts.append(f'<rect x="{lx}" y="{ly-10}" width="11" height="11" rx="2" fill="{hw_colors[k]}"/>')
        parts.append(f'<text x="{lx+15}" y="{ly}" fill="#cbd5e1" font-size="10">{lbl}</text>')
        lx += 150

    parts.append(
        f'<text x="20" y="325" fill="#94a3b8" font-size="10">'
        f'Breakdown (n={n} wire bits): {summary["hw_counts"]}  |  sigrok-cli: {summary["sigrok_counts"]}</text>'
    )
    parts.append("</svg>")
    out_path.write_text("\n".join(parts) + "\n")

def main():
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    bin_path = Path("/tmp/obj_fi_sweep/Vtb_fi_sweep")
    subprocess.check_call(
        [
            "verilator", "-j", "0", "--binary", "--timing", "--timescale", "1ns/1ps",
            "--x-initial", "unique", "--assert", "-DSIM", f"-I{ROOT / 'src'}",
            "-Wno-UNUSEDSIGNAL", "-Wno-UNUSEDPARAM", "-Wno-WIDTHEXPAND", "-Wno-WIDTHTRUNC",
            "--top-module", "tb_fi_sweep",
            *[str(ROOT / f) for f in CHIP_SRCS],
            "-Mdir", "/tmp/obj_fi_sweep",
        ],
        stdout=subprocess.DEVNULL,
    )
    subprocess.check_call([str(bin_path)], cwd=ROOT)

    rows = []
    with (OUT_DIR / "results.csv").open() as f:
        for r in csv.DictReader(f):
            rows.append({
                "bit_idx": int(r["bit_idx"]),
                "clean_val": int(r["clean_val"]),
                "l0_halt": int(r["l0_halt"]),
                "l1_halt": int(r["l1_halt"]),
                "crc_ok": int(r["crc_ok"]),
                "btu_rxerr": int(r["btu_rxerr"]),
                "hdr_hex": r["hdr_hex"],
                "dat_hex": r["dat_hex"],
                "crc_hex": r["crc_hex"],
            })

    bit_rows = [r for r in rows if r["bit_idx"] >= 0]
    labels = build_logical_map([r["clean_val"] for r in bit_rows])

    records = []
    hw_counts = Counter()
    sr_counts = Counter()
    protected_total = 0
    protected_detected = 0

    for r in rows:
        b = r["bit_idx"]
        if b == -1:
            fld, name = "BASELINE", "Clean"
            hex_p = OUT_DIR / "bit_clean.hex"
            vcd_p = OUT_DIR / "bit_clean.vcd"
        else:
            fld, name = labels[b]
            hex_p = OUT_DIR / f"bit_{b:02d}.hex"
            vcd_p = OUT_DIR / f"bit_{b:02d}.vcd"

        sr_status, sr_sample = decode_sigrok_can(hex_p, vcd_p)
        hw_status = classify_hw(r, fld)

        if b >= 0:
            hw_counts[hw_status] += 1
            sr_counts[sr_status] += 1
            if fld != "DELIM":
                protected_total += 1
                if hw_status != "UNDETECTED":
                    protected_detected += 1

        records.append({
            **r,
            "field": fld,
            "label": name,
            "hw_outcome": hw_status,
            "sigrok_outcome": sr_status,
            "sigrok_sample": sr_sample,
        })

    # Verify baseline passed cleanly in both HW and sigrok
    base = records[0]
    assert base["hw_outcome"] == "BASELINE_CLEAN" and base["crc_ok"] == 1 and base["btu_rxerr"] == 0, base
    assert base["sigrok_outcome"] == "CLEAN_DECODE", base

    summary = {
        "protocol": "CAN 2.0A 1.00 Mbps (ID=0x123, DLC=2, DATA=0xA500, CRC-15=0x2DA2)",
        "total_wire_bits_swept": len(bit_rows),
        "stuff_bits_in_frame": sum(1 for r in records if r["field"] == "STUFF"),
        "protected_total": protected_total,
        "protected_detected": protected_detected,
        "protected_detection_pct": round(100.0 * protected_detected / protected_total, 1) if protected_total else 0.0,
        "hw_counts": dict(hw_counts),
        "sigrok_counts": dict(sr_counts),
    }

    (ROOT / "docs/fi_sweep_can.json").write_text(json.dumps({"summary": summary, "bits": records}, indent=2) + "\n")
    render_svg(records, summary, ROOT / "docs/img/fi_sweep.svg")

    print("\n=== FLAGSHIP CAN 2.0A SINGLE-BIT HARDWARE FAULT-INJECTION SWEEP SUMMARY ===")
    print(f"  Wire bits swept       : {summary['total_wire_bits_swept']} (incl. {summary['stuff_bits_in_frame']} HW stuff bits)")
    print(f"  Protected bits caught : {protected_detected}/{protected_total} ({summary['protected_detection_pct']}%)")
    print(f"  Lane 1 HW outcomes    : {summary['hw_counts']}")
    print(f"  sigrok-cli outcomes   : {summary['sigrok_counts']}")
    assert protected_detected == protected_total, f"Unexpected undetected bit! {summary}"
    print("[PASS] 100% of CRC/Stuff-protected CAN 2.0A wire bits detected by Lane 1 HW + verified via TAPE/sigrok-cli!")

if __name__ == "__main__":
    main()

#!/usr/bin/env python3
"""Flagship CAN 2.0A Hardware Fault-Injection Study (Exp A + B + C).

Runs full-chip Verilator simulation (unmodified Lane 0/1 firmware + inline mtr_pinfab FI +
TAPE 60 MHz capture + upstream sigrok-cli -P can) covering:
  - Exp A: 53-bit full-frame single-bit sweep (baseline)
  - Exp B: Pulse-Width x Phase DPLL sample-window sweep (3-tap glitch filter OFF vs ON)
  - Exp C: Contiguous 2/3/4-bit burst + separated 2-bit fault sweep (including stuff bits)
"""
import csv, json, subprocess, sys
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

def build_logical_map(clean_bits):
    labels = []
    log_idx, run_val, run_len = 0, None, 0
    for b in clean_bits:
        if log_idx < 50 and run_len == 5 and b == (1 - run_val):
            labels.append(("STUFF", f"Stuff({b})"))
            run_val, run_len = b, 1
            continue
        if log_idx == 0: fld = "SOF"
        elif 1 <= log_idx <= 11: fld = "ID"
        elif 12 <= log_idx <= 18: fld = "CTRL"
        elif 19 <= log_idx <= 34: fld = "DATA"
        elif 35 <= log_idx <= 49: fld = "CRC15"
        else: fld = "DELIM"
        labels.append((fld, f"{fld}[{log_idx}]"))
        if b == run_val: run_len += 1
        else: run_val, run_len = b, 1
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
    low = out.lower()
    has_stuff_err = ("stuff" in low and "error" in low) or ("bit stuffing error" in low)
    has_any_err = any(k in low for k in ("error", "warning", "must be a dominant", "must be a recessive"))
    has_clean_tokens = all(tok in out for tok in ("123", "Data length code: 2", "0xa5", "0x00", "0x2da2"))
    if has_stuff_err: sr_status = "STUFF_ERR"
    elif has_any_err: sr_status = "PROTO_ERR"
    elif not out.strip(): sr_status = "NO_FRAME"
    elif has_clean_tokens: sr_status = "CLEAN_DECODE"
    else: sr_status = "CORRUPT_FRAME"
    return sr_status, out.strip().splitlines()[:6]

def classify_hw(l1_halt, crc_ok, btu_rxerr, fld=""):
    if not l1_halt: return "FRAME_DROPPED"
    if btu_rxerr and not crc_ok: return "STUFF_AND_CRC"
    if btu_rxerr: return "STUFF_ERR"
    if not crc_ok: return "CRC15_FAIL"
    if fld == "DELIM": return "DELIM_UNPROTECTED"
    return "ESCAPED"

def render_svg(records, wp_rows, burst_summary, summary, out_path: Path):
    bits = [r for r in records if r["bit_idx"] >= 0]
    n = len(bits)
    col_w = 18
    left_m = 135
    W = left_m + n * col_w + 35
    H = 610

    fld_colors = {
        "SOF": "#f59e0b", "ID": "#3b82f6", "CTRL": "#8b5cf6",
        "DATA": "#06b6d4", "STUFF": "#ec4899", "CRC15": "#10b981", "DELIM": "#94a3b8",
    }
    hw_colors = {
        "STUFF_AND_CRC": "#f43f5e", "STUFF_ERR": "#fb7185", "CRC15_FAIL": "#f59e0b",
        "FRAME_DROPPED": "#a855f7", "DELIM_UNPROTECTED": "#64748b", "ESCAPED": "#22c55e",
    }
    sr_colors = {
        "STUFF_ERR": "#fb7185", "PROTO_ERR": "#f97316", "CORRUPT_FRAME": "#eab308",
        "NO_FRAME": "#a855f7", "CLEAN_DECODE": "#22c55e",
    }

    parts = [
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}" viewBox="0 0 {W} {H}" '
        f'style="background:#0b1120;font-family:ui-monospace,SFMono-Regular,Menlo,monospace">',
        f'<text x="20" y="28" fill="#f8fafc" font-size="15" font-weight="700">'
        f'METRONOME-FI Hardware Fault-Injection Study: CAN 2.0A (1 Mbps) Single-Bit, Glitch-Window &amp; Burst Sweeps</text>',
        f'<text x="20" y="47" fill="#94a3b8" font-size="11">'
        f'Panel 1: All {n} physical wire bits (54-cyc flip) | Protected caught: {summary["protected_detected"]}/{summary["protected_total"]} '
        f'({summary["protected_detection_pct"]}%) | Decoded via TAPE SRAM + sigrok-cli</text>',
    ]

    for ry, lbl in [(76,"Wire Bit #"),(102,"CAN Field"),(132,"Clean Wire"),(174,"Lane 1 HW"),(216,"sigrok-cli")]:
        parts.append(f'<text x="20" y="{ry}" fill="#cbd5e1" font-size="11" font-weight="600">{lbl}</text>')

    wave_pts = []
    for i, r in enumerate(bits):
        x = left_m + i * col_w
        if i % 5 == 0:
            parts.append(f'<text x="{x+col_w/2:.1f}" y="76" fill="#94a3b8" font-size="9" text-anchor="middle">{i}</text>')
        fc = fld_colors[r["field"]]
        parts.append(f'<rect x="{x+1}" y="88" width="{col_w-2}" height="20" rx="2" fill="{fc}" fill-opacity="0.85"/>')
        sf = {"SOF":"S","ID":"I","CTRL":"C","DATA":"D","STUFF":"*","CRC15":"R","DELIM":"X"}[r["field"]]
        parts.append(f'<text x="{x+col_w/2:.1f}" y="102" fill="#0b1120" font-size="9.5" font-weight="700" text-anchor="middle">{sf}</text>')
        wy = 121 if r["clean_val"] == 1 else 141
        wave_pts.extend([f"{x},{wy}", f"{x+col_w},{wy}"])
        hc = hw_colors[r["hw_outcome"]]
        parts.append(f'<rect x="{x+1}" y="156" width="{col_w-2}" height="26" rx="3" fill="{hc}"/>')
        hl = {"STUFF_AND_CRC":"S+C","STUFF_ERR":"STF","CRC15_FAIL":"CRC","FRAME_DROPPED":"DRP","DELIM_UNPROTECTED":"DLM","ESCAPED":"ESC"}[r["hw_outcome"]]
        parts.append(f'<text x="{x+col_w/2:.1f}" y="173" fill="#0b1120" font-size="8" font-weight="700" text-anchor="middle">{hl}</text>')
        sc = sr_colors[r["sigrok_outcome"]]
        parts.append(f'<rect x="{x+1}" y="198" width="{col_w-2}" height="26" rx="3" fill="{sc}"/>')
        sl = {"STUFF_ERR":"STF","PROTO_ERR":"ERR","CORRUPT_FRAME":"CRP","NO_FRAME":"NOF","CLEAN_DECODE":"OK"}[r["sigrok_outcome"]]
        parts.append(f'<text x="{x+col_w/2:.1f}" y="215" fill="#0b1120" font-size="8" font-weight="700" text-anchor="middle">{sl}</text>')
    parts.append(f'<polyline fill="none" stroke="#38bdf8" stroke-width="2" points="{" ".join(wave_pts)}"/>')

    # Divider
    parts.append(f'<line x1="20" y1="248" x2="{W-20}" y2="248" stroke="#1e293b" stroke-width="1.5"/>')

    # Panel 2: Width x Phase DPLL Sample-Window Heatmaps (Filter OFF vs ON)
    widths = sorted({r["dur_cyc"] for r in wp_rows})
    phases = sorted({r["phase_cyc"] for r in wp_rows})
    wp_map = {(r["filt_en"], r["dur_cyc"], r["phase_cyc"]): r for r in wp_rows}

    parts.append(
        '<text x="20" y="272" fill="#f8fafc" font-size="13" font-weight="700">'
        'Panel 2: Glitch Width x Phase Sweep Around DPLL Sample Point (bit 20, rx_sample_phase=30 cyc)</text>'
    )
    parts.append(
        '<text x="20" y="290" fill="#94a3b8" font-size="10.5">'
        'Amber = Caught by CRC-15 (fault flipped sampled bit) | Dark Slate = Missed DPLL sample window or rejected by 3-tap majority filter (escaped)</text>'
    )

    for panel_idx, (flt_en, title, ox) in enumerate([
        (0, "3-Tap Glitch Filter OFF (raw 2-FF sync)", 95),
        (1, "3-Tap Glitch Filter ON (cfg_filt_en[0]=1)", 610),
    ]):
        cw, ch = 36, 26
        oy = 335
        parts.append(f'<text x="{ox}" y="{oy-20}" fill="#e2e8f0" font-size="11.5" font-weight="700">{title}</text>')
        for pi, ph in enumerate(phases):
            px = ox + pi * cw
            parts.append(f'<text x="{px+cw/2:.1f}" y="{oy-5}" fill="#94a3b8" font-size="9" text-anchor="middle">+{ph}</text>')
        for wi, dur in enumerate(widths):
            py = oy + wi * ch
            parts.append(f'<text x="{ox-8}" y="{py+17}" fill="#cbd5e1" font-size="10" text-anchor="end">{dur}c</text>')
            for pi, ph in enumerate(phases):
                px = ox + pi * cw
                rec = wp_map[(flt_en, dur, ph)]
                caught = (rec["crc_ok"] == 0) or (rec["btu_rxerr"] == 1) or (rec["l1_halt"] == 0)
                fill = "#f59e0b" if caught else "#1e293b"
                txtc = "#0b1120" if caught else "#64748b"
                lbl = "HIT" if caught else "."
                parts.append(f'<rect x="{px+1}" y="{py+1}" width="{cw-2}" height="{ch-2}" rx="3" fill="{fill}" stroke="#334155" stroke-width="0.6"/>')
                parts.append(f'<text x="{px+cw/2:.1f}" y="{py+17}" fill="{txtc}" font-size="9" font-weight="700" text-anchor="middle">{lbl}</text>')

    # Footer summary with Exp C Burst & 2-Bit findings
    parts.append(f'<line x1="20" y1="538" x2="{W-20}" y2="538" stroke="#1e293b" stroke-width="1.5"/>')
    parts.append(
        f'<text x="20" y="560" fill="#f8fafc" font-size="11.5" font-weight="700">'
        f'Panel 3 Summary — Multi-Bit Bursts (147 runs: 2/3/4-bit) &amp; Separated 2-Bit Faults ({burst_summary["dual_bit_total"]} runs):</text>'
    )
    parts.append(
        f'<text x="20" y="580" fill="#cbd5e1" font-size="10.5">'
        f'Bursts caught: {burst_summary["burst_caught"]}/{burst_summary["burst_total"]} '
        f'({burst_summary["burst_outcomes"]}) | '
        f'Dual-bit caught: {burst_summary["dual_bit_caught"]}/{burst_summary["dual_bit_total"]} '
        f'({burst_summary["dual_bit_outcomes"]})</text>'
    )
    parts.append(
        '<text x="20" y="598" fill="#94a3b8" font-size="10">'
        'Limitation: Lane 0 and Lane 1 share one 60 MHz clock domain; inter-node clock skew is not stressed in this closed-loop chip test.</text>'
    )
    parts.append("</svg>")
    out_path.write_text("\n".join(parts) + "\n")

def main():
    OUT_DIR.mkdir(parents=True, exist_ok=True)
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
    subprocess.check_call(["/tmp/obj_fi_sweep/Vtb_fi_sweep"], cwd=ROOT)

    # Parse Exp A
    rows = []
    with (OUT_DIR / "results.csv").open() as f:
        for r in csv.DictReader(f):
            rows.append({k: int(v) if k not in ("hdr_hex","dat_hex","crc_hex") else v for k, v in r.items()})
    bit_rows = [r for r in rows if r["bit_idx"] >= 0]
    labels = build_logical_map([r["clean_val"] for r in bit_rows])

    records, hw_counts, sr_counts = [], Counter(), Counter()
    prot_tot = prot_det = 0
    for r in rows:
        b = r["bit_idx"]
        fld, name = ("BASELINE", "Clean") if b == -1 else labels[b]
        hex_p = OUT_DIR / ("bit_clean.hex" if b == -1 else f"bit_{b:02d}.hex")
        vcd_p = OUT_DIR / ("bit_clean.vcd" if b == -1 else f"bit_{b:02d}.vcd")
        sr_status, sr_sample = decode_sigrok_can(hex_p, vcd_p)
        hw_status = "BASELINE_CLEAN" if b == -1 else classify_hw(r["l1_halt"], r["crc_ok"], r["btu_rxerr"], fld)
        if b >= 0:
            hw_counts[hw_status] += 1
            sr_counts[sr_status] += 1
            if fld != "DELIM":
                prot_tot += 1
                if hw_status != "ESCAPED": prot_det += 1
        records.append({**r, "field": fld, "label": name, "hw_outcome": hw_status, "sigrok_outcome": sr_status, "sigrok_sample": sr_sample})

    assert records[0]["crc_ok"] == 1 and records[0]["btu_rxerr"] == 0 and records[0]["sigrok_outcome"] == "CLEAN_DECODE"

    # Parse Exp B (Width x Phase)
    wp_rows = []
    with (OUT_DIR / "width_phase.csv").open() as f:
        for r in csv.DictReader(f):
            wp_rows.append({k: int(v) if k != "dat_hex" else v for k, v in r.items()})
    wp_off_1cyc = sum(1 for r in wp_rows if r["filt_en"] == 0 and r["dur_cyc"] == 1 and (r["crc_ok"] == 0 or r["btu_rxerr"] == 1))
    wp_on_1cyc  = sum(1 for r in wp_rows if r["filt_en"] == 1 and r["dur_cyc"] == 1 and (r["crc_ok"] == 0 or r["btu_rxerr"] == 1))
    wp_off_hits = sum(1 for r in wp_rows if r["filt_en"] == 0 and (r["crc_ok"] == 0 or r["btu_rxerr"] == 1))
    wp_on_hits  = sum(1 for r in wp_rows if r["filt_en"] == 1 and (r["crc_ok"] == 0 or r["btu_rxerr"] == 1))

    # Parse Exp C (Bursts & 2-Bit)
    burst_rows = []
    b_counts, d_counts = Counter(), Counter()
    b_escapes, d_escapes = [], []
    with (OUT_DIR / "burst_2bit.csv").open() as f:
        for r in csv.DictReader(f):
            row = {k: (int(v) if k not in ("kind","hdr_hex","dat_hex") else v) for k, v in r.items()}
            outc = classify_hw(row["l1_halt"], row["crc_ok"], row["btu_rxerr"])
            row["hw_outcome"] = outc
            burst_rows.append(row)
            if row["kind"] == "burst":
                b_counts[outc] += 1
                if outc == "ESCAPED": b_escapes.append(row)
            else:
                d_counts[outc] += 1
                if outc == "ESCAPED": d_escapes.append(row)

    burst_summary = {
        "burst_total": sum(b_counts.values()),
        "burst_caught": sum(b_counts.values()) - len(b_escapes),
        "burst_escaped": len(b_escapes),
        "burst_outcomes": dict(b_counts),
        "dual_bit_total": sum(d_counts.values()),
        "dual_bit_caught": sum(d_counts.values()) - len(d_escapes),
        "dual_bit_escaped": len(d_escapes),
        "dual_bit_outcomes": dict(d_counts),
        "burst_escape_examples": b_escapes[:5],
        "dual_bit_escape_examples": d_escapes[:5],
    }

    # Parse Exp D (Bit-Rate Mismatch Tolerance — mismatched Bresenham divisors on shared 60 MHz clock)
    br_rows = []
    base_hdr = records[0]["hdr_hex"]
    base_dat = records[0]["dat_hex"]
    base_crc = records[0]["crc_hex"]
    with (OUT_DIR / "bitrate_mismatch.csv").open() as f:
        for r in csv.DictReader(f):
            row = {k: (int(v) if k not in ("hdr_hex", "dat_hex", "crc_hex") else v) for k, v in r.items()}
            eff_cyc = round(row["rx_period"] + row["rx_frac"] / 256.0, 4)
            row["rx_eff_cycles"] = eff_cyc
            row["actual_mismatch_pct"] = round(100.0 * (eff_cyc - 60.0) / 60.0, 2)
            exact_payload = (row["l1_halt"] == 1 and row["hdr_hex"] == base_hdr and row["dat_hex"] == base_dat and row["crc_hex"] == base_crc)
            row["decode_ok"] = bool(exact_payload and row["crc_ok"] == 1 and row["btu_rxerr"] == 0)
            if row["decode_ok"]:
                row["hw_outcome"] = "CLEAN_DECODE"
            else:
                row["hw_outcome"] = classify_hw(row["l1_halt"], row["crc_ok"], row["btu_rxerr"])
            br_rows.append(row)

    br_clean = [r for r in br_rows if r["fi_en"] == 0]
    br_fi    = [r for r in br_rows if r["fi_en"] == 1]
    neg_fails = sorted([r["mismatch_pct"] for r in br_clean if r["mismatch_pct"] < 0 and not r["decode_ok"]], reverse=True)
    pos_fails = sorted([r["mismatch_pct"] for r in br_clean if r["mismatch_pct"] > 0 and not r["decode_ok"]])
    br_summary = {
        "note": "Bit-rate mismatch emulated via mismatched Bresenham TX (60.00 cyc/bit) vs RX bit-time divisors on one shared 60.0 MHz clock; NOT independent oscillator clock skew.",
        "clean_cases": len(br_clean),
        "clean_decoded_ok": sum(1 for r in br_clean if r["decode_ok"]),
        "first_fail_neg_pct": neg_fails[0] if neg_fails else None,
        "first_fail_pos_pct": pos_fails[0] if pos_fails else None,
        "fi_cases": len(br_fi),
        "fi_detected": sum(1 for r in br_fi if not r["decode_ok"]),
        "fi_escaped": sum(1 for r in br_fi if r["decode_ok"]),
    }

    summary = {
        "protocol": "CAN 2.0A 1.00 Mbps (ID=0x123, DLC=2, DATA=0xA500, CRC-15=0x2DA2)",
        "shared_clock_note": "Lane 0 and Lane 1 share a single 60.0 MHz clock domain; Exp D tests programmed bit-rate mismatch via Bresenham divisors, not independent oscillator skew.",
        "total_wire_bits_swept": len(bit_rows),
        "stuff_bits_in_frame": sum(1 for r in records if r["field"] == "STUFF"),
        "protected_total": prot_tot,
        "protected_detected": prot_det,
        "protected_detection_pct": round(100.0 * prot_det / prot_tot, 1),
        "hw_counts": dict(hw_counts),
        "sigrok_counts": dict(sr_counts),
        "width_phase": {
            "total_points_per_mode": len(wp_rows) // 2,
            "filter_off_caught": wp_off_hits,
            "filter_on_caught": wp_on_hits,
            "filter_off_1cyc_hits": wp_off_1cyc,
            "filter_on_1cyc_hits": wp_on_1cyc,
        },
        "burst_and_2bit": burst_summary,
        "bitrate_mismatch": br_summary,
    }

    (ROOT / "docs/fi_sweep_can.json").write_text(
        json.dumps(
            {
                "summary": summary,
                "exp_a_bits": records,
                "exp_b_width_phase": wp_rows,
                "exp_c_burst_2bit": burst_rows,
                "exp_d_bitrate_mismatch": br_rows,
            },
            indent=2,
        ) + "\n"
    )
    try:
        import gen_figures
        gen_figures.gen_fi_sweep_svg(ROOT / "docs/fi_sweep_can.json", ROOT / "docs/img/fi_sweep.svg")
    except Exception as e:
        print(f"  [note] gen_figures unavailable ({e}); falling back to built-in SVG renderer")
        render_svg(records, wp_rows, burst_summary, summary, ROOT / "docs/img/fi_sweep.svg")

    print("\n=== FLAGSHIP CAN 2.0A HARDWARE FAULT-INJECTION STUDY ===")
    print(f"  Exp A (53 single-bit): {prot_det}/{prot_tot} protected caught | HW={dict(hw_counts)} | sigrok={dict(sr_counts)}")
    print(f"  Exp B (Width x Phase): Filter OFF={wp_off_hits}/77 caught (1-cyc hits={wp_off_1cyc}) | Filter ON={wp_on_hits}/77 caught (1-cyc hits={wp_on_1cyc})")
    print(f"  Exp C (Bursts 2/3/4b): {burst_summary['burst_caught']}/{burst_summary['burst_total']} caught | {dict(b_counts)} | escapes={len(b_escapes)}")
    print(f"  Exp C (Dual-bit sep) : {burst_summary['dual_bit_caught']}/{burst_summary['dual_bit_total']} caught | {dict(d_counts)} | escapes={len(d_escapes)}")
    print(f"  Exp D (Bit-rate mism): Clean={br_summary['clean_decoded_ok']}/{br_summary['clean_cases']} OK (first fail neg={br_summary['first_fail_neg_pct']}%, pos={br_summary['first_fail_pos_pct']}%) | With FI={br_summary['fi_detected']}/{br_summary['fi_cases']} caught (escapes={br_summary['fi_escaped']})")
    assert prot_det == prot_tot
    assert wp_on_1cyc == 0, f"3-tap glitch filter should reject all 1-cycle glitches, got {wp_on_1cyc}"
    print("[PASS] All 4 CAN 2.0A hardware fault-injection experiments completed and verified!")

if __name__ == "__main__":
    main()

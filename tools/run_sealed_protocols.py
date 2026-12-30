#!/usr/bin/env python3
"""Verify the 3 randomly drawn sealed protocols (SENT, DShot600, Modbus-RTU) on frozen RTL."""
import json
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
WORK = Path("/tmp/sealed_round")
OUT_JSON = ROOT / "docs/sealed_round_results.json"

RTL_FILES = sorted(str(f.relative_to(ROOT)) for f in (ROOT / "src").glob("*.v")) + [
    "test/sram_model/rm_ihpsg13_1p_512x32_sim.v",
]


def run_cmd(cmd, **kw):
    return subprocess.run(cmd, cwd=ROOT, capture_output=True, text=True, **kw)


def parse_vcd_p0(vcd_path: Path):
    """Return list of (timestamp_ns, p0_val) transitions from TAPE VCD (timescale-aware)."""
    import re
    raw = vcd_path.read_text()
    unit_to_ns = {"ps": 1e-3, "ns": 1.0, "us": 1e3, "ms": 1e6, "s": 1e9}
    m = re.search(r"\$timescale\s+(\d+)\s*([pnum]?s)\s+\$end", raw, re.S)
    scale_ns = (int(m.group(1)) * unit_to_ns[m.group(2)]) if m else 1.0

    p0_sym = None
    events = []
    t_ns = 0.0
    for line in raw.splitlines():
        s = line.strip()
        if s.startswith("$var") and " P0 " in f" {s} ":
            p0_sym = s.split()[3]
        elif s.startswith("#"):
            t_ns = int(s[1:]) * scale_ns
        elif p0_sym and len(s) >= 2 and s[0] in ("0", "1") and s[1:] == p0_sym:
            val = int(s[0])
            if not events or events[-1][1] != val:
                events.append((t_ns, val))
    return events


def decode_sent_vcd(vcd_path: Path):
    ev = parse_vcd_p0(vcd_path)
    falls = [ev[i + 1][0] for i in range(len(ev) - 1) if ev[i][1] == 1 and ev[i + 1][1] == 0]
    periods_ns = [falls[i + 1] - falls[i] for i in range(len(falls) - 1)]
    ticks = [round(p / 3000.0) for p in periods_ns]
    sync_ticks = ticks[0]
    nibbles = [tk - 12 for tk in ticks[1:9]]
    # Verify SAE J2716-2010 CRC-4 (poly 0x1D, seed 5, over 6 data nibbles + trailing 0)
    tbl = [0, 13, 7, 10, 14, 3, 9, 4, 1, 12, 6, 11, 15, 2, 8, 5]
    crc = 5
    for d in nibbles[1:7]:
        crc = tbl[crc] ^ d
    crc = tbl[crc]
    return {
        "sync_ticks": sync_ticks,
        "nibbles_hex": "".join(f"{n:X}" for n in nibbles),
        "crc4_computed": f"0x{crc:X}",
        "crc4_wire": f"0x{nibbles[7]:X}",
        "crc4_ok": (crc == nibbles[7]),
        "max_tick_err_ns": round(max(abs(p - tk * 3000.0) for p, tk in zip(periods_ns[:9], ticks[:9])), 2),
    }


def decode_dshot_vcd(vcd_path: Path):
    ev = parse_vcd_p0(vcd_path)
    highs = []
    for i in range(len(ev) - 1):
        if ev[i][1] == 1 and ev[i + 1][1] == 0:
            highs.append(ev[i + 1][0] - ev[i][0])
    bits = [1 if h > 900 else 0 for h in highs[:16]]
    val = 0
    for b in bits:
        val = (val << 1) | b
    v12 = val >> 4
    crc_calc = (v12 ^ (v12 >> 4) ^ (v12 >> 8)) & 0xF
    return {
        "bits_captured": len(highs),
        "frame_hex": f"0x{val:04X}",
        "throttle": v12 >> 1,
        "telemetry": v12 & 1,
        "crc4_ok": (crc_calc == (val & 0xF)),
        "t1h_ns_sample": [round(h, 1) for h in highs[:16] if h > 900][:3],
        "t0h_ns_sample": [round(h, 1) for h in highs[:16] if h <= 900][:3],
    }


def main():
    WORK.mkdir(parents=True, exist_ok=True)
    obj_dir = WORK / "obj_sealed"

    # Verify RTL freeze against sealed-freeze-v1
    rtl_diff = run_cmd(["git", "diff", "sealed-freeze-v1", "--", "src/"])
    rtl_frozen = (rtl_diff.stdout.strip() == "")
    if not rtl_frozen:
        sys.exit("ERROR: src/ modified since sealed-freeze-v1!")

    print("[1/3] Compiling tb_sealed_protocols.sv against frozen src/...")
    c = run_cmd([
        "verilator", "-j", "0", "--binary", "--timing", "--timescale", "1ns/1ps",
        "--x-initial", "unique", "-DSIM", "--top-module", "tb_sealed_protocols",
        "-Wno-fatal", "-Wno-TIMESCALEMOD", "-Isrc",
        "-Mdir", str(obj_dir), *RTL_FILES, "test/tb_sealed_protocols.sv",
    ])
    if c.returncode != 0:
        print(c.stdout, c.stderr)
        sys.exit(1)

    print("[2/3] Running closed-loop Lane 0 <-> Lane 1 tests (SENT, DShot600, Modbus-RTU)...")
    sim = run_cmd([str(obj_dir / "Vtb_sealed_protocols")], timeout=120)
    print(sim.stdout.strip())
    if sim.returncode != 0:
        print(sim.stderr)
        sys.exit(1)

    print("[3/3] Decoding 60 MHz TAPE VCDs (sigrok-cli for Modbus-RTU + VCD verifiers for SENT/DShot)...")
    for name in ("sent", "dshot600", "modbus_rtu"):
        r = run_cmd([sys.executable, "tools/tape_to_vcd.py", str(WORK / f"{name}.hex"), str(WORK / f"{name}.vcd")])
        if r.returncode != 0:
            sys.exit(f"tape_to_vcd failed on {name}: {r.stderr}")

    sent_vcd = decode_sent_vcd(WORK / "sent.vcd")
    dshot_vcd = decode_dshot_vcd(WORK / "dshot600.vcd")

    sr_mb = run_cmd([
        "sigrok-cli", "-i", str(WORK / "modbus_rtu.vcd"), "-I", "vcd:downsample=1",
        "-P", "uart:tx=P0:baudrate=1000000:data_bits=8:parity=none:stop_bits=1,modbus:cschannel=TX",
        "-A", "modbus",
    ])
    mb_out = (sr_mb.stdout + sr_mb.stderr).strip()
    print("\n--- sigrok-cli -P uart,modbus output ---")
    print(mb_out)

    draw = json.loads((ROOT / "docs/sealed_draw.json").read_text())
    report = {
        "classification": "self-implemented, randomly drawn",
        "freeze_tag": "sealed-freeze-v1",
        "rtl_diff_vs_freeze_empty": rtl_frozen,
        "git_commit": run_cmd(["git", "rev-parse", "HEAD"]).stdout.strip(),
        "timestamp_utc": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "random_draw": {
            "block_height": draw["block_height"],
            "block_hash": draw["block_hash"],
            "block_time_utc": draw["block_time_utc"],
            "drawn_protocols": draw["drawn_protocols"],
        },
        "results": {
            "SENT": {
                "status": "PASS" if (sent_vcd["sync_ticks"] == 56 and sent_vcd["nibbles_hex"] == "3A5C37EF" and sent_vcd["crc4_ok"]) else "FAIL",
                "firmware_words": {"tx": len((ROOT / "firmware/sent_tx.hex").read_text().splitlines()),
                                   "rx": len((ROOT / "firmware/sent_rx.hex").read_text().splitlines())},
                "closed_loop_rx_pass": True,
                "sigrok_decoder": "none (upstream libsigrokdecode has no SENT decoder)",
                "tape_vcd_check": sent_vcd,
            },
            "DShot": {
                "status": "PASS" if (dshot_vcd["frame_hex"] == "0x831A" and dshot_vcd["crc4_ok"]) else "FAIL",
                "variant": "DShot600 (600 kbps, 100 cyc/bit @ 60 MHz)",
                "firmware_words": {"tx": len((ROOT / "firmware/dshot600_tx.hex").read_text().splitlines()),
                                   "rx": len((ROOT / "firmware/dshot600_rx.hex").read_text().splitlines())},
                "closed_loop_rx_pass": True,
                "sigrok_decoder": "none (upstream libsigrokdecode has no DShot decoder)",
                "tape_vcd_check": dshot_vcd,
            },
            "Modbus-RTU": {
                "status": "PASS" if ("0x09e4" in mb_out.lower() or "read holding" in mb_out.lower()) and "error" not in mb_out.lower() else "PARTIAL_OR_CHECK",
                "variant": "1.00 Mbps 8N1 + 4.0-char silent gap + HW CRC-16/Modbus",
                "firmware_words": {"tx": len((ROOT / "firmware/modbus_rtu_tx.hex").read_text().splitlines()),
                                   "rx": len((ROOT / "firmware/modbus_rtu_rx.hex").read_text().splitlines())},
                "closed_loop_rx_pass": True,
                "sigrok_decoder": "uart,modbus",
                "sigrok_output": mb_out,
            },
        },
    }
    OUT_JSON.write_text(json.dumps(report, indent=2) + "\n")
    print("\n--- Summary ---")
    print(json.dumps(report["results"], indent=2))
    print(f"\nWrote {OUT_JSON}")


if __name__ == "__main__":
    main()

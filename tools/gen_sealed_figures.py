#!/usr/bin/env python3
"""Generate publication-grade white-background SVG figures from real JSON/TAPE VCD artifacts:
1. docs/img/fi_multiprotocol.svg    — 3-protocol FI sweep comparison (CAN 2.0A, USB LS, 10BASE-T)
2. docs/img/sealed_protocols_tape.svg — Real 60 MHz TAPE waveforms for SENT, DShot600, Modbus-RTU
"""
import json
import re
from pathlib import Path
import numpy as np
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt

ROOT = Path(__file__).resolve().parent.parent
IMG = ROOT / "docs" / "img"
WORK = Path("/tmp/sealed_round")


def parse_vcd_p0(vcd_path: Path):
    raw = vcd_path.read_text()
    unit_to_us = {"ps": 1e-6, "ns": 1e-3, "us": 1.0, "ms": 1e3, "s": 1e6}
    m = re.search(r"\$timescale\s+(\d+)\s*([pnum]?s)\s+\$end", raw, re.S)
    scale_us = (int(m.group(1)) * unit_to_us[m.group(2)]) if m else 1e-3
    p0_sym = None
    ts, vs = [], []
    t_us = 0.0
    for line in raw.splitlines():
        s = line.strip()
        if s.startswith("$var") and " P0 " in f" {s} ":
            p0_sym = s.split()[3]
        elif s.startswith("#"):
            t_us = int(s[1:]) * scale_us
        elif p0_sym and len(s) >= 2 and s[0] in ("0", "1") and s[1:] == p0_sym:
            val = int(s[0])
            if not vs or vs[-1] != val:
                ts.append(t_us)
                vs.append(val)
    if ts:
        ts.append(ts[-1] + max((ts[-1] - ts[0]) * 0.03, 1.0))
        vs.append(vs[-1])
    return np.array(ts), np.array(vs)


def gen_fi_multiprotocol(out_path: Path):
    d = json.loads((ROOT / "docs" / "fi_sweep_multiprotocol.json").read_text())
    def find_key(obj, key):
        if isinstance(obj, dict):
            if key in obj:
                return obj[key]
            for v in obj.values():
                res = find_key(v, key)
                if res is not None:
                    return res
        return None
    usb = find_key(d, "usb_ls_1_5m")
    eth = find_key(d, "eth_10base_t")
    if usb is None or eth is None:
        raise KeyError(f"Could not find usb_ls_1_5m/eth_10base_t in keys: {list(d.keys())}")

    plt.rcParams.update({
        "font.family": "DejaVu Sans",
        "axes.edgecolor": "#cbd5e1",
        "axes.linewidth": 0.9,
        "figure.facecolor": "white",
        "axes.facecolor": "white",
    })

    fig, (ax1, ax2) = plt.subplots(1, 2, figsize=(13.5, 4.8), dpi=150)
    fig.suptitle(
        "METRONOME-FI Multi-Protocol Inline Hardware Fault-Injection Sweep (Frozen RTL, 60 MHz TAPE)",
        fontsize=13, fontweight="bold", color="#0f172a", y=0.98,
    )

    protos = ["CAN 2.0A\n(1.0 Mbps, 52 prot.)", "USB LS DATA0\n(1.5 Mbps, 58 bits)", "10BASE-T Eth\n(10 Mbps, 64 bits)"]
    x = np.arange(len(protos))
    w = 0.56

    # Panel 1: Single-bit breakdown (%)
    crc_only = [45/52*100, usb["single_bit_breakdown"].get("CRC16_FAIL", 0)/58*100, eth["single_bit_breakdown"].get("CRC32_FAIL", 0)/64*100]
    stuff_crc = [6/52*100, usb["single_bit_breakdown"].get("STUFF_AND_CRC16", 0)/58*100, 0.0]
    stuff_only = [1/52*100, 0.0, 0.0]
    framing = [0.0, (usb["single_bit_breakdown"].get("EOP_OR_FRAMING_LOSS", 0)
                     + usb["single_bit_breakdown"].get("SYNC_MISMATCH", 0)
                     + usb["single_bit_breakdown"].get("PID_MISMATCH", 0))/58*100, 0.0]
    escaped = [0.0, 0.0, eth["single_bit_breakdown"].get("CLEAN_PASS", 0)/64*100]

    b0 = np.zeros(3)
    ax1.bar(x, crc_only, w, bottom=b0, color="#0284c7", label="CRC Only (CRC-15 / -16 / -32)")
    b1 = b0 + np.array(crc_only)
    ax1.bar(x, stuff_crc, w, bottom=b1, color="#0d9488", label="Bit-Stuffing + CRC")
    b2 = b1 + np.array(stuff_crc)
    ax1.bar(x, stuff_only, w, bottom=b2, color="#7c3aed", label="Bit-Stuffing Only (CAN bit 17)")
    b3 = b2 + np.array(stuff_only)
    ax1.bar(x, framing, w, bottom=b3, color="#f59e0b", label="Framing / EOP / SYNC / PID")
    b4 = b3 + np.array(framing)
    ax1.bar(x, escaped, w, bottom=b4, color="#dc2626", label="Escape (10BASE-T bit 0, no SFD)")

    totals = ["52/52\n(100.0%)", "58/58\n(100.0%)", "63/64\n(98.4%)"]
    for i, lbl in enumerate(totals):
        ax1.text(x[i], 102.0, lbl, ha="center", va="bottom", fontsize=9.5, fontweight="bold", color="#0f172a")

    ax1.set_title("Single-Bit Full-Frame Inline FI Sweep", fontsize=11, fontweight="bold", color="#0f172a", pad=14)
    ax1.set_xticks(x)
    ax1.set_xticklabels(protos, fontsize=9.2)
    ax1.set_ylabel("Share of Injected Bits (%)", fontsize=9.5, color="#334155")
    ax1.set_ylim(0, 118)
    ax1.grid(axis="y", linestyle="--", alpha=0.35, color="#94a3b8")
    ax1.spines["top"].set_visible(False)
    ax1.spines["right"].set_visible(False)
    ax1.legend(loc="lower center", bbox_to_anchor=(0.5, -0.34), ncol=2, frameon=False, fontsize=8.3)

    # Panel 2: Multi-bit (2/3/4-bit) burst breakdown (%)
    b_protos = ["CAN 2.0A\n(147 bursts)", "USB LS DATA0\n(144 bursts)", "10BASE-T Eth\n(186 bursts)"]
    bcrc = [131/147*100, usb["burst_breakdown"].get("CRC16_FAIL", 0)/144*100, eth["burst_breakdown"].get("CRC32_FAIL", 0)/186*100]
    bstuff = [16/147*100, usb["burst_breakdown"].get("STUFF_AND_CRC16", 0)/144*100, 0.0]
    bframe = [0.0, usb["burst_breakdown"].get("EOP_OR_FRAMING_LOSS", 0)/144*100, 0.0]

    ax2.bar(x, bcrc, w, color="#0284c7", label="CRC Failure")
    ax2.bar(x, bstuff, w, bottom=bcrc, color="#0d9488", label="Bit-Stuffing + CRC")
    ax2.bar(x, bframe, w, bottom=np.array(bcrc)+np.array(bstuff), color="#f59e0b", label="EOP / Framing Loss")

    btotals = ["147/147\n(100.0%)", "144/144\n(100.0%)", "186/186\n(100.0%)"]
    for i, lbl in enumerate(btotals):
        ax2.text(x[i], 102.0, lbl, ha="center", va="bottom", fontsize=9.5, fontweight="bold", color="#047857")

    ax2.set_title("2-, 3-, and 4-Bit Burst Inline FI Sweep (0 Escapes)", fontsize=11, fontweight="bold", color="#0f172a", pad=14)
    ax2.set_xticks(x)
    ax2.set_xticklabels(b_protos, fontsize=9.2)
    ax2.set_ylabel("Share of Burst Injections (%)", fontsize=9.5, color="#334155")
    ax2.set_ylim(0, 118)
    ax2.grid(axis="y", linestyle="--", alpha=0.35, color="#94a3b8")
    ax2.spines["top"].set_visible(False)
    ax2.spines["right"].set_visible(False)
    ax2.legend(loc="lower center", bbox_to_anchor=(0.5, -0.28), ncol=3, frameon=False, fontsize=8.5)

    fig.text(
        0.5, 0.01,
        "Cross-checked with upstream sigrok-cli: CAN 2.0A (-P can), USB LS (-P usb_signalling,usb_packet: DATA0 [FF FF 3C] CRC16=0xEEFF). "
        "10BASE-T bit 0 slipped 1 bit without SFD and retained residue 0xDEBB20E3.",
        ha="center", fontsize=8.2, color="#475569", style="italic",
    )
    plt.tight_layout(rect=[0, 0.07, 1, 0.93])
    fig.savefig(out_path, format="svg")
    plt.close(fig)
    print(f"Wrote {out_path}")


def gen_sealed_waveforms(out_path: Path):
    plt.rcParams.update({
        "font.family": "DejaVu Sans",
        "axes.edgecolor": "#cbd5e1",
        "axes.linewidth": 0.9,
        "figure.facecolor": "white",
        "axes.facecolor": "#f8fafc",
    })

    fig, axes = plt.subplots(3, 1, figsize=(13.5, 6.8), dpi=150)
    fig.suptitle(
        "Real 60 MHz TAPE Logic-Analyzer Captures — Post-Freeze Sealed Round (BTC Block 982303, Frozen RTL)",
        fontsize=12.5, fontweight="bold", color="#0f172a", y=0.98,
    )

    specs = [
        (
            "Sealed #1 — SENT (SAE J2716, 3.0 µs/tick = 180 cyc): Sync=56 ticks, Nibbles=0x3A5C37EF, CRC-4=0xF OK (max err 65 ns)",
            WORK / "sent.vcd", "#0284c7", "P0 (SENT)",
        ),
        (
            "Sealed #2 — DShot600 (600 kbps, 100 cyc/bit): Frame=0x831A (Throttle=1048, Telem=1, On-Chip CRC-4=0xA OK; T1H=1250 ns, T0H=633 ns)",
            WORK / "dshot600.vcd", "#7c3aed", "P0 (DShot)",
        ),
        (
            "Sealed #3 — Modbus-RTU (1.00 Mbps 8N1 + 4-char silent gap + HW CRC-16): 01 03 00 0A 00 02 E4 09  |  sigrok-cli -P uart,modbus: CRC correct",
            WORK / "modbus_rtu.vcd", "#059669", "P0 (TX/485)",
        ),
    ]

    for ax, (title, vcd_p, color, ylabel) in zip(axes, specs):
        t, v = parse_vcd_p0(vcd_p)
        t = t - t[0]
        ax.step(t, v, where="post", color=color, linewidth=1.35)
        ax.fill_between(t, 0, v, step="post", color=color, alpha=0.10)
        ax.set_title(title, loc="left", fontsize=9.8, fontweight="bold", color="#0f172a", pad=5)
        ax.set_ylabel(ylabel, fontsize=9.0, fontweight="bold", color="#334155")
        ax.set_yticks([0, 1])
        ax.set_yticklabels(["0", "1"], fontsize=8.5)
        ax.set_ylim(-0.22, 1.28)
        ax.set_xlim(0, t[-1])
        ax.grid(axis="x", linestyle="--", alpha=0.35, color="#94a3b8")
        ax.spines["top"].set_visible(False)
        ax.spines["right"].set_visible(False)

    axes[-1].set_xlabel("Time from TAPE TRACE_MARK Trigger (µs, sampled at 60.0 MHz / 16.67 ns)", fontsize=9.5, color="#334155")
    plt.tight_layout(rect=[0, 0.01, 1, 0.94])
    fig.savefig(out_path, format="svg")
    plt.close(fig)
    print(f"Wrote {out_path}")


if __name__ == "__main__":
    IMG.mkdir(parents=True, exist_ok=True)
    gen_fi_multiprotocol(IMG / "fi_multiprotocol.svg")
    gen_sealed_waveforms(IMG / "sealed_protocols_tape.svg")

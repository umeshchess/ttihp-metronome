#!/usr/bin/env python3
"""Declarative CSR configuration builder & decoder for METRONOME-FI.

Eliminates manual bit-packing for PINCFG, SHFCFG, BTUCFG0/1, CRC presets,
Pinfab bridge/fault injection, and TAPE logic analyzer setup.
"""
from __future__ import annotations
import argparse, json, sys
from pathlib import Path

LINE_MODES = {"nrz": 0, "nrzi0": 1, "nrzi_usb": 1, "nrzi1": 2, "manchester": 3}
FAULT_MODES = {"none": 0, "flip": 1, "stuck0": 2, "stuck1": 3}
TAPE_TRIGS = {"immediate": 0, "pattern": 1, "fault": 2, "trace_mark": 3}

CRC_PRESETS = {
    "eth32": dict(poly=0xEDB88320, init=0xFFFFFFFF, xor=0xFFFFFFFF, res=0xDEBB20E3, width=32, reflect=True),
    "usb16": dict(poly=0x0000A001, init=0x0000FFFF, xor=0x0000FFFF, res=0x0000B001, width=16, reflect=True),
    "usb5":  dict(poly=0x00000014, init=0x0000001F, xor=0x0000001F, res=0x00000006, width=5,  reflect=True),
    "can15": dict(poly=0x8B320000, init=0x00000000, xor=0x00000000, res=0x00000000, width=15, reflect=False),
}


def pincfg(
    out_base: int = 0, out_cnt: int = 1,
    set_base: int = 0, set_cnt: int = 1,
    in_base: int = 0,
    ss_base: int = 0, ss_cnt: int = 0, ss_opt: bool = False,
    out_right: bool = False, in_right: bool = False,
) -> int:
    """Pack REG_LX_PINCFG (0x1000 / 0x1100)."""
    return (
        ((1 if in_right else 0) << 29)
        | ((1 if out_right else 0) << 28)
        | ((1 if ss_opt else 0) << 27)
        | ((ss_cnt & 0x7) << 24)
        | ((ss_base & 0xF) << 20)
        | ((in_base & 0xF) << 16)
        | ((set_cnt & 0xF) << 12)
        | ((set_base & 0xF) << 8)
        | ((out_cnt & 0xF) << 4)
        | (out_base & 0xF)
    )


def decode_pincfg(val: int) -> dict:
    return {
        "out_base": val & 0xF, "out_cnt": (val >> 4) & 0xF,
        "set_base": (val >> 8) & 0xF, "set_cnt": (val >> 12) & 0xF,
        "in_base": (val >> 16) & 0xF,
        "ss_base": (val >> 20) & 0xF, "ss_cnt": (val >> 24) & 0x7,
        "ss_opt": bool((val >> 27) & 1),
        "out_right": bool((val >> 28) & 1),
        "in_right": bool((val >> 29) & 1),
    }


def shfcfg(pull_thresh: int = 32, push_thresh: int = 32, entry_pc: int = 0) -> int:
    """Pack REG_LX_SHFCFG (0x1001 / 0x1101)."""
    return ((entry_pc & 0x1FF) << 12) | ((push_thresh & 0x3F) << 6) | (pull_thresh & 0x3F)


def btucfg(
    period: int | None = None,
    baud_hz: float | None = None,
    clk_hz: float = 60_000_000.0,
    frac: int | None = None,
    line_mode: str = "nrz",
    pol: bool = False,
    diff_en: bool = False,
    stuff_en: bool = False,
    stuff_mode: str = "usb",
    stuff_n: int = 6,
    rx_ph: int | None = None,
) -> tuple[int, int]:
    """Pack (BTUCFG0, BTUCFG1) from either exact cycle period or target baud_hz."""
    if baud_hz is not None:
        exact = clk_hz / baud_hz
        period = max(2, int(exact))
        frac = int(round((exact - period) * 256)) & 0xFF
    else:
        period = max(2, int(period or 60))
        frac = int(frac or 0) & 0xFF

    lm = LINE_MODES[line_mode.lower()]
    sm = 1 if stuff_mode.lower() in ("can", "hdlc", "identical", "1") else 0
    if rx_ph is None:
        rx_ph = period // 2

    cfg0 = (
        (sm << 29)
        | ((1 if stuff_en else 0) << 28)
        | ((1 if diff_en else 0) << 27)
        | ((1 if pol else 0) << 26)
        | ((lm & 0x3) << 24)
        | ((frac & 0xFF) << 16)
        | (period & 0xFFFF)
    )
    cfg1 = ((rx_ph & 0xFFFF) << 3) | (stuff_n & 0x7)
    return cfg0, cfg1


def crccfg(
    preset: str | None = None,
    poly: int = 0, init: int = 0, xor: int = 0, res: int = 0,
    width: int = 16, reflect: bool = True,
) -> dict[int, int]:
    """Return relative offset -> value map for CRC registers (offsets 0x9..0xD)."""
    if preset:
        spec = CRC_PRESETS[preset.lower()]
        poly, init, xor, res = spec["poly"], spec["init"], spec["xor"], spec["res"]
        width, reflect = spec["width"], spec["reflect"]
    ctrl = ((1 if reflect else 0) << 6) | (width & 0x3F)
    return {0x9: poly, 0xA: init, 0xB: xor, 0xC: res, 0xD: ctrl}


def faultcfg(
    bridge_en: bool = False, bridge_src: int = 0, bridge_dst: int = 0,
    flt_mode: str = "none", flt_pin: int = 0, flt_dur: int = 0, fire: bool = False,
) -> int:
    """Pack REG_FAULT_CFG (0x0004)."""
    fm = FAULT_MODES[flt_mode.lower()]
    return (
        ((1 if fire else 0) << 24)
        | ((flt_dur & 0xFF) << 15)
        | ((flt_pin & 0xF) << 11)
        | ((fm & 0x3) << 9)
        | ((bridge_dst & 0xF) << 5)
        | ((bridge_src & 0xF) << 1)
        | (1 if bridge_en else 0)
    )


def tapecfg(arm: bool = True, clear: bool = False, trig_mode: str = "immediate", post_cnt: int = 256) -> int:
    """Pack REG_TAPE_CTRL (0x0010)."""
    tm = TAPE_TRIGS[trig_mode.lower()]
    return ((post_cnt & 0x1FF) << 4) | ((tm & 0x3) << 2) | ((1 if clear else 0) << 1) | (1 if arm else 0)


def compile_profile(cfg: dict) -> list[tuple[int, int, str]]:
    """Compile a declarative JSON/YAML protocol profile into (addr, value, comment) CSR writes."""
    writes: list[tuple[int, int, str]] = []
    if "od_mask" in cfg or "filt_mask" in cfg:
        val = ((cfg.get("filt_mask", 0) & 0x1FFF) << 8) | (cfg.get("od_mask", 0) & 0xFF)
        writes.append((0x0002, val, "OD_FILT_CFG"))
    if "owner_l1" in cfg:
        writes.append((0x0003, cfg["owner_l1"] & 0x3FFF, "OWNER_L1"))
    if "fault" in cfg:
        writes.append((0x0004, faultcfg(**cfg["fault"]), "BRIDGE_FAULT_CFG"))

    for lane_idx in (0, 1):
        key = f"lane{lane_idx}"
        if key not in cfg:
            continue
        lc = cfg[key]
        base = 0x1000 if lane_idx == 0 else 0x1100
        if "pincfg" in lc:
            writes.append((base + 0x0, pincfg(**lc["pincfg"]), f"L{lane_idx}_PINCFG"))
        if "shfcfg" in lc:
            writes.append((base + 0x1, shfcfg(**lc["shfcfg"]), f"L{lane_idx}_SHFCFG"))
        if "btu" in lc:
            b0, b1 = btucfg(**lc["btu"])
            writes.append((base + 0x7, b0, f"L{lane_idx}_BTUCFG0"))
            writes.append((base + 0x8, b1, f"L{lane_idx}_BTUCFG1"))
        if "crc" in lc:
            c = lc["crc"]
            cmap = crccfg(preset=c) if isinstance(c, str) else crccfg(**c)
            names = {0x9: "POLY", 0xA: "INIT", 0xB: "XOR", 0xC: "RES", 0xD: "CTRL"}
            for off, v in cmap.items():
                writes.append((base + off, v, f"L{lane_idx}_CRC_{names[off]}"))
    return writes


def main():
    ap = argparse.ArgumentParser(description="METRONOME-FI declarative CSR encoder/decoder")
    sub = ap.add_subparsers(dest="cmd", required=True)

    p_dec = sub.add_parser("decode-pincfg", help="Decode a 32-bit PINCFG hex register")
    p_dec.add_argument("value", help="Hex or int value (e.g. 0x30002010)")

    p_btu = sub.add_parser("btu", help="Compute BTUCFG0/1 for a target baud rate or period")
    p_btu.add_argument("--baud", type=float, default=None)
    p_btu.add_argument("--period", type=int, default=None)
    p_btu.add_argument("--mode", choices=sorted(LINE_MODES), default="nrz")
    p_btu.add_argument("--pol", action="store_true")
    p_btu.add_argument("--diff", action="store_true")
    p_btu.add_argument("--stuff", action="store_true")
    p_btu.add_argument("--stuff-mode", choices=["usb", "can"], default="usb")
    p_btu.add_argument("--stuff-n", type=int, default=6)

    p_prof = sub.add_parser("compile", help="Compile a JSON/YAML protocol profile to CSR writes")
    p_prof.add_argument("profile", type=Path)

    args = ap.parse_args()
    if args.cmd == "decode-pincfg":
        print(json.dumps(decode_pincfg(int(args.value, 0)), indent=2))
    elif args.cmd == "btu":
        b0, b1 = btucfg(
            period=args.period, baud_hz=args.baud, line_mode=args.mode,
            pol=args.pol, diff_en=args.diff, stuff_en=args.stuff,
            stuff_mode=args.stuff_mode, stuff_n=args.stuff_n,
        )
        print(f"BTUCFG0 = 0x{b0:08X}")
        print(f"BTUCFG1 = 0x{b1:08X}")
    elif args.cmd == "compile":
        import yaml
        data = yaml.safe_load(args.profile.read_text())
        for addr, val, label in compile_profile(data):
            print(f"wr32(0x{addr:04X}, 0x{val:08X})  # {label}")


if __name__ == "__main__":
    main()

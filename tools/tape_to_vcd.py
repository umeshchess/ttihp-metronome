#!/usr/bin/env python3
"""Convert METRONOME-FI TAPE 512x32 SRAM dump ({delta[12:0], pins[18:0]}) to VCD for GTKWave & sigrok-cli."""
import sys
from pathlib import Path

PINS = [f"P{i}" for i in range(8)] + [f"EXT_IN{i}" for i in range(5)] + [f"EXT_OUT{i}" for i in range(6)]
SYMS = [chr(33 + i) for i in range(len(PINS))]

def convert(hex_path: str, out_vcd: str, clk_mhz: float = 60.0, tail_us: float = 50.0):
    words = [int(l.strip(), 16) for l in Path(hex_path).read_text().splitlines() if l.strip()]
    period_ps = int(round(1e6 / clk_mhz))
    lines = [
        "$timescale 1ps $end",
        "$scope module metronome_tape $end",
    ]
    for sym, name in zip(SYMS, PINS):
        lines.append(f"$var wire 1 {sym} {name} $end")
    lines += ["$upscope $end", "$enddefinitions $end"]

    t_cyc = 0
    prev = None
    for idx, w in enumerate(words):
        delta = (w >> 19) & 0x1FFF
        pins = w & 0x7FFFF
        t_cyc += (delta + 1) if idx > 0 else 0
        lines.append(f"#{t_cyc * period_ps}")
        for bit, sym in enumerate(SYMS):
            val = (pins >> bit) & 1
            if prev is None or ((prev >> bit) & 1) != val:
                lines.append(f"{val}{sym}")
        prev = pins

    # Hold final pin state for tail_us so third-party decoders (sigrok) see stop/EOF
    if words and tail_us > 0:
        t_end_ps = t_cyc * period_ps + int(round(tail_us * 1e6))
        lines.append(f"#{t_end_ps}")

    Path(out_vcd).write_text("\n".join(lines) + "\n")
    return len(words), t_cyc

if __name__ == "__main__":
    if len(sys.argv) < 3:
        sys.exit("Usage: tape_to_vcd.py <tape_dump.hex> <out.vcd> [clk_mhz]")
    n, cyc = convert(sys.argv[1], sys.argv[2], float(sys.argv[3]) if len(sys.argv) > 3 else 60.0)
    print(f"Wrote {sys.argv[2]} ({n} TAPE records, {cyc} cycles)")

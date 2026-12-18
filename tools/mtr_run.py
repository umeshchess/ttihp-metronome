#!/usr/bin/env python3
"""1-command assemble, simulate (Golden Python ISS), and inspect waveforms for any .mtr program.

Example:
  python3 tools/mtr_run.py firmware/ws2812b_tx.mtr --tx 0xA55A3C00 --out-right 0 --pins 0 --max-cycles 2500
  python3 tools/mtr_run.py firmware/spi_master.mtr --tx 0xA5000000 --set-cnt 3 --ss-base 1 --ss-cnt 1 --pins 0,1,2 --vcd /tmp/spi.vcd
"""
from __future__ import annotations
import argparse, sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(Path(__file__).parent))

import mtr_asm
from mtr_iss import LaneConfig, MetronomeLaneISS, load_isa_spec


def render_ascii(trace: list[tuple[int, int, int]], pins: list[int], width: int = 72) -> str:
    """Compress cycle trace into a clean ASCII logic-analyzer plot."""
    if not trace:
        return "(no cycles executed)"
    total = len(trace)
    step = max(1, (total + width - 1) // width)
    cols = min(width, (total + step - 1) // step)
    lines = [f"Timeline: {total} cycles @ 60.0 MHz ({total * 1000.0 / 60.0:.2f} ns) | ~{step} cyc/col"]
    for p in pins:
        row = []
        prev = None
        for c in range(cols):
            seg = trace[c * step : min(total, (c + 1) * step)]
            vals = [((oe >> p) & 1, (out >> p) & 1) for _, out, oe in seg]
            any_oe = any(v[0] for v in vals)
            if not any_oe:
                ch = "z"
            else:
                hi = any(v[0] and v[1] for v in vals)
                lo = any(v[0] and not v[1] for v in vals)
                if hi and lo:
                    ch = "X"  # multiple transitions inside this column
                else:
                    bit = 1 if hi else 0
                    if prev is not None and prev != bit and step == 1:
                        ch = "/" if bit else "\\"
                    else:
                        ch = "‾" if bit else "_"
                    prev = bit
            row.append(ch)
        lines.append(f"  P{p:<2d} | {''.join(row)}")
    return "\n".join(lines)


def write_vcd(path: Path, trace: list[tuple[int, int, int]], pins: list[int], clk_mhz: float = 60.0):
    period_ps = round(1e6 / clk_mhz)
    with path.open("w") as f:
        f.write("$timescale 1ps $end\n$scope module mtr_iss $end\n")
        for i, p in enumerate(pins):
            sym = chr(33 + i)
            f.write(f"$var wire 1 {sym} P{p} $end\n")
        f.write("$upscope $end\n$enddefinitions $end\n")
        last = None
        for cyc, out, oe in trace:
            vals = tuple(("z" if not ((oe >> p) & 1) else ("1" if ((out >> p) & 1) else "0")) for p in pins)
            if vals != last:
                f.write(f"#{cyc * period_ps}\n")
                for i, v in enumerate(vals):
                    f.write(f"{v}{chr(33 + i)}\n")
                last = vals
        f.write(f"#{len(trace) * period_ps}\n")


def main():
    ap = argparse.ArgumentParser(description="Assemble and simulate a METRONOME-FI .mtr program on the Golden ISS")
    ap.add_argument("source", type=Path, help="Path to .mtr assembly file")
    ap.add_argument("--tx", action="append", default=[], help="TX FIFO 32-bit word (repeatable, e.g. 0xA5000000)")
    ap.add_argument("--out-base", type=int, default=0)
    ap.add_argument("--out-cnt", type=int, default=1)
    ap.add_argument("--set-base", type=int, default=0)
    ap.add_argument("--set-cnt", type=int, default=1)
    ap.add_argument("--in-base", type=int, default=0)
    ap.add_argument("--ss-base", type=int, default=0)
    ap.add_argument("--ss-cnt", type=int, default=0)
    ap.add_argument("--ss-opt", type=int, default=0)
    ap.add_argument("--out-right", type=int, default=0)
    ap.add_argument("--in-right", type=int, default=0)
    ap.add_argument("--pull-thresh", type=int, default=32)
    ap.add_argument("--push-thresh", type=int, default=32)
    ap.add_argument("--max-cycles", type=int, default=5000)
    ap.add_argument("--pins", default="0,1,2", help="Comma-separated pin numbers to plot (default: 0,1,2)")
    ap.add_argument("--vcd", type=Path, default=None, help="Optional VCD output path for GTKWave")
    args = ap.parse_args()

    words, sched = mtr_asm.assemble(args.source.read_text())
    tx_words = [int(x, 0) & 0xFFFFFFFF for x in args.tx]
    cfg = LaneConfig(
        out_base=args.out_base, out_cnt=args.out_cnt,
        set_base=args.set_base, set_cnt=args.set_cnt,
        in_base=args.in_base, ss_base=args.ss_base, ss_cnt=args.ss_cnt, ss_opt=args.ss_opt,
        out_right=args.out_right, in_right=args.in_right,
        pull_thresh=args.pull_thresh, push_thresh=args.push_thresh,
    )
    iss = MetronomeLaneISS(words, cfg, tx_preload=tx_words, spec=load_isa_spec(str(ROOT / "spec/isa.yaml")))

    trace: list[tuple[int, int, int]] = []
    prev_pins = 0
    for cyc in range(args.max_cycles):
        # Loopback driven pins so self-reading/open-drain programs observe their own outputs
        live = iss.lane_out & iss.lane_oe
        rise = (~prev_pins) & live
        fall = prev_pins & (~live)
        iss.step(live, rise, fall, 0)
        trace.append((cyc, iss.lane_out, iss.lane_oe))
        prev_pins = live
        if iss.halted_by_sys:
            break

    pins = [int(p.strip()) for p in args.pins.split(",") if p.strip()]
    print(f"=== METRONOME-FI ISS Runner: {args.source.name} ({len(words)} words) ===")
    print(f"Status: {'HALTED' if iss.halted_by_sys else 'MAX_CYCLES'} after {len(trace)} cycles | "
          f"PC={iss.pc} X=0x{iss.x:08X} Y=0x{iss.y:08X} RX_FIFO={[hex(w) for w in iss.rx_fifo]}")
    print(render_ascii(trace, pins))
    if args.vcd:
        write_vcd(args.vcd, trace, pins)
        print(f"Wrote VCD waveform to {args.vcd}")


if __name__ == "__main__":
    main()

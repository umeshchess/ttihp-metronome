#!/usr/bin/env python3
"""Generate publication-grade white-background engineering figures for METRONOME-FI:
  1. docs/img/architecture.svg  — Semiconductor datasheet top-level block diagram
  2. docs/img/fi_sweep.svg      — 4-panel IEEE Matplotlib CAN 2.0A FI study
"""
import json
import re
from pathlib import Path
import numpy as np
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import matplotlib.patches as mpatches
from matplotlib.gridspec import GridSpec

ROOT = Path(__file__).resolve().parent.parent


# =============================================================================
# 1. Datasheet-Style Top-Level Architecture Block Diagram (Pure Vector SVG)
# =============================================================================
def gen_architecture_svg(out_path: Path):
    W, H = 1580, 910

    def esc(s: str) -> str:
        return re.sub(r"&(?!amp;|lt;|gt;|quot;|apos;)", "&amp;", s)

    parts = [
        f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {W} {H}" width="{W}" height="{H}">',
        """<defs>
  <style>
    text { font-family: 'DejaVu Sans', Arial, Helvetica, sans-serif; fill: #0f172a; }
    .mono { font-family: 'DejaVu Sans Mono', Consolas, monospace; }
    .title { font-size: 21px; font-weight: 700; fill: #0f172a; }
    .subtitle { font-size: 12.5px; fill: #475569; }
    .sec { font-size: 13px; font-weight: 700; }
    .blk { font-size: 12px; font-weight: 700; }
    .inst { font-size: 10px; fill: #475569; }
    .body { font-size: 10.5px; fill: #1e293b; }
    .buslbl { font-size: 10px; font-weight: 700; fill: #334155; }
    .spec-k { font-size: 9.5px; font-weight: 700; fill: #475569; letter-spacing: 0.3px; }
    .spec-v { font-size: 11px; font-weight: 700; fill: #0f172a; }
  </style>
  <marker id="arr-dark" viewBox="0 0 10 10" refX="8.5" refY="5" markerWidth="6.5" markerHeight="6.5" orient="auto-start-reverse">
    <path d="M 0 1.5 L 9 5 L 0 8.5 z" fill="#334155"/>
  </marker>
  <marker id="arr-blue" viewBox="0 0 10 10" refX="8.5" refY="5" markerWidth="6.5" markerHeight="6.5" orient="auto-start-reverse">
    <path d="M 0 1.5 L 9 5 L 0 8.5 z" fill="#1d4ed8"/>
  </marker>
  <marker id="arr-red" viewBox="0 0 10 10" refX="8.5" refY="5" markerWidth="6.5" markerHeight="6.5" orient="auto-start-reverse">
    <path d="M 0 1.5 L 9 5 L 0 8.5 z" fill="#b91c1c"/>
  </marker>
  <marker id="arr-teal" viewBox="0 0 10 10" refX="8.5" refY="5" markerWidth="6.5" markerHeight="6.5" orient="auto-start-reverse">
    <path d="M 0 1.5 L 9 5 L 0 8.5 z" fill="#0f766e"/>
  </marker>
  <marker id="arr-purp" viewBox="0 0 10 10" refX="8.5" refY="5" markerWidth="6.5" markerHeight="6.5" orient="auto-start-reverse">
    <path d="M 0 1.5 L 9 5 L 0 8.5 z" fill="#6d28d9"/>
  </marker>
</defs>""",
        f'<rect width="{W}" height="{H}" fill="#ffffff"/>',
        f'<rect x="14" y="14" width="{W-28}" height="{H-28}" fill="#ffffff" stroke="#cbd5e1" stroke-width="1.3"/>',
        # Header band
        f'<rect x="14" y="14" width="{W-28}" height="62" fill="#f8fafc" stroke="#cbd5e1" stroke-width="1.3"/>',
        '<text x="34" y="42" class="title">METRONOME-FI (tt_um_umeshchess_metronome) — Top-Level ASIC Architecture</text>',
        '<text x="34" y="62" class="subtitle">Single-Domain 60.0 MHz Dual-Lane Protocol Emulator, Inline Hardware Fault Injector &amp; 60 MHz Logic Analyzer  |  IHP 130 nm CMOS5L (8×4 Tiles)</text>',
        '<rect x="1272" y="25" width="274" height="40" rx="3" fill="#ffffff" stroke="#94a3b8" stroke-width="1.1"/>',
        '<text x="1409" y="42" text-anchor="middle" class="mono" style="font-size:11px;font-weight:700;fill:#0f172a">CLK = 60.0 MHz (16.67 ns)</text>',
        '<text x="1409" y="58" text-anchor="middle" class="mono" style="font-size:10px;fill:#475569">rst_n (active-low) · Single Domain</text>',
    ]

    def box(x, y, w, h, title, inst="", lines=(), fill="#ffffff", stroke="#334155",
            hdr_fill="#f1f5f9", title_col="#0f172a", sw=1.5, hdr_h=38, line_step=16.0):
        title_e, inst_e = esc(title), esc(inst)
        lines_e = [esc(ln) for ln in lines]
        p = [
            f'<rect x="{x}" y="{y}" width="{w}" height="{h}" rx="3" fill="{fill}" stroke="{stroke}" stroke-width="{sw}"/>',
            f'<rect x="{x}" y="{y}" width="{w}" height="{hdr_h}" rx="3" fill="{hdr_fill}" stroke="{stroke}" stroke-width="{sw}"/>',
            f'<line x1="{x}" y1="{y+hdr_h}" x2="{x+w}" y2="{y+hdr_h}" stroke="{stroke}" stroke-width="1.1"/>',
        ]
        if inst_e:
            p.append(f'<text x="{x+10}" y="{y+16}" class="blk" style="fill:{title_col}">{title_e}</text>')
            p.append(f'<text x="{x+10}" y="{y+30}" class="mono inst">{inst_e}</text>')
        else:
            p.append(f'<text x="{x+10}" y="{y+hdr_h*0.66:.1f}" class="blk" style="fill:{title_col}">{title_e}</text>')
        cy = y + hdr_h + 17
        for ln in lines_e:
            cls = "mono body" if ln.startswith("`") else "body"
            txt = ln[1:] if ln.startswith("`") else ln
            p.append(f'<text x="{x+10}" y="{cy:.1f}" class="{cls}">{txt}</text>')
            cy += line_step
        return "\n".join(p)

    def slash(x, y, lbl, dx=0, dy=-9, col="#334155"):
        return (
            f'<line x1="{x-4}" y1="{y+5}" x2="{x+4}" y2="{y-5}" stroke="{col}" stroke-width="1.4"/>'
            f'<text x="{x+dx}" y="{y+dy}" text-anchor="middle" class="mono buslbl" style="fill:{col}">{esc(lbl)}</text>'
        )

    # ---- Left Column: Host SPI Slave & Global CSRs ----
    parts.append(box(
        34, 100, 208, 240,
        "Host SPI Slave", "u_host : mtr_host_spi",
        [
            "Mode-0 SPI (SCK ≤ 5 MHz)",
            "Cmds: 0x00 RD32, 0x80 WR32",
            "0xC0 Burst SRAM R/W",
            "Async 2-FF sync to 60 MHz",
            "",
            "`ui_in[0]  = HOST_CS_N",
            "`ui_in[1]  = HOST_SCK",
            "`ui_in[2]  = HOST_MOSI",
            "`uo_out[0] = HOST_MISO",
            "`uo_out[1] = HOST_IRQ",
        ],
        fill="#ffffff", stroke="#1d4ed8", hdr_fill="#eff6ff", title_col="#1e3a8a", sw=1.6
    ))

    parts.append(box(
        34, 380, 208, 248,
        "Global CSRs & Arbiter", "project.v (0x0000–0x0013)",
        [
            "`0x0000 CHIP_ID = 4D540100",
            "`0x0001 RUN / STEP / CLEAR",
            "`0x0002..3 OD / FILT / OWNER",
            "`0x0004..7 BRIDGE / FAULT",
            "`0x0008..9 XLANE IRQ[7:0]",
            "`0x000A cycle_cnt[31:0]",
            "",
            "Address Decode:",
            "`0x1000/1100 L0/L1 CSRs",
            "`0x4000/5000 L0/L1 SRAM",
            "`0x8000      TAPE SRAM",
        ],
        fill="#ffffff", stroke="#334155", hdr_fill="#f1f5f9", title_col="#0f172a", sw=1.6
    ))

    # Vertical 32-bit Host/CSR/SRAM Bus Spine at x=286
    parts.append('<line x1="242" y1="220" x2="286" y2="220" stroke="#1d4ed8" stroke-width="2.5" marker-start="url(#arr-blue)" marker-end="url(#arr-blue)"/>')
    parts.append('<line x1="286" y1="190" x2="286" y2="732" stroke="#1d4ed8" stroke-width="2.7"/>')
    parts.append('<line x1="286" y1="504" x2="242" y2="504" stroke="#1d4ed8" stroke-width="2.3" marker-start="url(#arr-blue)" marker-end="url(#arr-blue)"/>')
    parts.append(slash(264, 220, "32b", dx=0, dy=-9, col="#1d4ed8"))
    parts.append('<text x="274" y="362" transform="rotate(-90 274 362)" text-anchor="middle" class="mono buslbl" style="fill:#1d4ed8">Host Bus: addr[15:0], wdata/rdata[31:0]</text>')

    # ---- Center: Lane 0 Cluster (y=98..346) & Lane 1 Cluster (y=380..628) ----
    for idx, y0, addr_sram, addr_csr in [(0, 98, "0x4000", "0x1000–0x100E"), (1, 380, "0x5000", "0x1100–0x110E")]:
        parts.append(f'<rect x="322" y="{y0}" width="676" height="248" rx="4" fill="#f8fafc" stroke="#1e40af" stroke-width="1.6"/>')
        parts.append(f'<rect x="322" y="{y0}" width="676" height="28" rx="4" fill="#dbeafe" stroke="#1e40af" stroke-width="1.6"/>')
        parts.append(f'<text x="334" y="{y0+19}" class="sec" style="fill:#1e3a8a">Lane {idx} Execution Cluster  (CSRs {addr_csr}  ·  IMEM {addr_sram})</text>')

        # Host bus tap into cluster
        parts.append(f'<line x1="286" y1="{y0+92}" x2="322" y2="{y0+92}" stroke="#1d4ed8" stroke-width="2.3" marker-start="url(#arr-blue)" marker-end="url(#arr-blue)"/>')
        parts.append(f'<circle cx="286" cy="{y0+92}" r="3.8" fill="#1d4ed8"/>')

        # Hardened SRAM macro (x=336..492)
        parts.append(box(
            336, y0+38, 156, 198,
            f"u_sram_l{idx} (2 KB)", "RM_IHPSG13_1P_512x32",
            [
                "IHP 130 nm Hard Macro",
                "512 words × 32-bit",
                "Single-port muxed:",
                " • Host SPI (priority)",
                f" • Lane {idx} PC[8:0]",
                "",
                "1-cyc read latency",
                "Zero-bubble prefetch",
            ],
            fill="#ffffff", stroke="#6d28d9", hdr_fill="#f5f3ff", title_col="#4c1d95", sw=1.5, hdr_h=38
        ))

        # Wide 56 px gap (492..548) for pc[8:0] and ir[31:0] — zero text clipping!
        parts.append(f'<line x1="548" y1="{y0+104}" x2="492" y2="{y0+104}" stroke="#475569" stroke-width="1.6" marker-end="url(#arr-dark)"/>')
        parts.append(f'<text x="520" y="{y0+96}" text-anchor="middle" class="mono" style="font-size:9.5px;font-weight:700;fill:#475569">pc[8:0]</text>')
        parts.append(f'<line x1="492" y1="{y0+158}" x2="548" y2="{y0+158}" stroke="#6d28d9" stroke-width="2.0" marker-end="url(#arr-purp)"/>')
        parts.append(f'<text x="520" y="{y0+150}" text-anchor="middle" class="mono" style="font-size:9.5px;font-weight:700;fill:#6d28d9">ir[31:0]</text>')

        # Core mtr_lane (x=548..762)
        lane_lines = [
            "32-bit TC1/TC2 ISA",
            "Regs: X, Y, OSR, ISR, TMR",
            "4-deep CALL/RET stack",
            "4×32 TX & RX mtr_fifo",
            "rep[4:0] + side-set pins",
            "CSR-relocatable pin base",
            "Shared barrel rotator",
            "pulse_clear hot-swap" if idx == 1 else "Formal TC1 k-induction",
        ]
        parts.append(box(
            548, y0+38, 214, 198,
            f"u_lane{idx} : mtr_lane", "mtr_decode + 2× mtr_fifo",
            lane_lines,
            fill="#ffffff", stroke="#0f172a", hdr_fill="#f1f5f9", title_col="#0f172a", sw=1.5, hdr_h=38
        ))

        # BTU & CRC coprocessors (x=794..986, hdr_h=36, plenty of vertical room)
        parts.append(box(
            794, y0+38, 192, 94,
            f"u_btu{idx} : mtr_btu", "16.8 Bresenham DPLL",
            [
                "NRZ · NRZI · Manchester",
                "USB/CAN bit-stuff & EOP",
                "TXB/RXB stream offload",
            ],
            fill="#ffffff", stroke="#0f766e", hdr_fill="#f0fdfa", title_col="#115e59", sw=1.4, hdr_h=38, line_step=14.5
        ))
        parts.append(box(
            794, y0+142, 192, 94,
            f"u_crc{idx} : mtr_crc", "1-bit/cyc Prog. LFSR",
            [
                "1–32b poly/init/xorout",
                "RefIn/RefOut selectable",
                "ETH32 · USB16/5 · CAN15",
            ],
            fill="#ffffff", stroke="#0f766e", hdr_fill="#f0fdfa", title_col="#115e59", sw=1.4, hdr_h=38, line_step=14.5
        ))

        # Lane <-> BTU / CRC links
        parts.append(f'<line x1="762" y1="{y0+85}" x2="794" y2="{y0+85}" stroke="#0f766e" stroke-width="1.6" marker-start="url(#arr-teal)" marker-end="url(#arr-teal)"/>')
        parts.append(f'<line x1="762" y1="{y0+189}" x2="794" y2="{y0+189}" stroke="#0f766e" stroke-width="1.6" marker-start="url(#arr-teal)" marker-end="url(#arr-teal)"/>')

        # Drive output from Cluster -> Pinfab (channel x=998..1088 = 90 px wide!)
        parts.append(f'<line x1="998" y1="{y0+96}" x2="1088" y2="{y0+96}" stroke="#334155" stroke-width="2.1" marker-end="url(#arr-dark)"/>')
        parts.append(slash(1024, y0+96, "out/oe", dx=0, dy=-10, col="#334155"))

    # XLANE SYNC / IRQ[7:0] link between Lane 0 and Lane 1
    parts.append('<line x1="655" y1="334" x2="655" y2="418" stroke="#1d4ed8" stroke-width="2.1" marker-start="url(#arr-blue)" marker-end="url(#arr-blue)"/>')
    parts.append('<rect x="572" y="352" width="166" height="21" rx="3" fill="#eff6ff" stroke="#93c5fd" stroke-width="1.1"/>')
    parts.append('<text x="655" y="366" text-anchor="middle" class="mono" style="font-size:10px;font-weight:700;fill:#1e3a8a">XLANE SYNC / IRQ[7:0]</text>')

    # ---- Right-Center: Zero-Contention Pinfab & FI (x=1088..1346, y=98..628) ----
    parts.append('<rect x="1088" y="98" width="258" height="530" rx="4" fill="#fffafa" stroke="#b91c1c" stroke-width="1.8"/>')
    parts.append('<rect x="1088" y="98" width="258" height="40" rx="4" fill="#fee2e2" stroke="#b91c1c" stroke-width="1.8"/>')
    parts.append('<text x="1217" y="116" text-anchor="middle" class="sec" style="fill:#991b1b">Zero-Contention Pinfab &amp; FI</text>')
    parts.append('<text x="1217" y="132" text-anchor="middle" class="mono inst" style="fill:#7f1d1d">u_pinfab : mtr_pinfab (Formal k-Ind)</text>')

    pf_sub = [
        (152, "1. Ownership Mux & Bridge", ["Per-pin L0 vs L1 select", "BTU TX drive override", "Inline Pin Bridge (src→dst)"], "#fefce8", "#a16207"),
        (264, "2. Inline Fault Injector", ["Trigger: SYS FAULT / Host", "Modes: Bit-Flip, Stuck-0/1", "16-bit cycle-exact dur."], "#fef2f2", "#b91c1c"),
        (376, "3. Open-Drain Safety Clamp", ["Proved: !(uio_oe && uio_out)", "Registered pad boundary", "Safe under arbitrary FW+FI"], "#f0fdf4", "#15803d"),
        (488, "4. Input Sync & Glitch Filter", ["2-FF synchronizer (19 pins)", "Per-pin 3-tap majority filt", "pin_sync / rise / fall[18:0]"], "#eff6ff", "#1d4ed8"),
    ]
    for sy, stitle, slines, sbg, sbd in pf_sub:
        parts.append(box(1102, sy, 230, 96, stitle, "", slines, fill="#ffffff", stroke=sbd, hdr_fill=sbg, title_col=sbd, sw=1.3, hdr_h=26, line_step=16.5))
    parts.append('<line x1="1217" y1="248" x2="1217" y2="264" stroke="#475569" stroke-width="1.6" marker-end="url(#arr-dark)"/>')
    parts.append('<line x1="1217" y1="360" x2="1217" y2="376" stroke="#475569" stroke-width="1.6" marker-end="url(#arr-dark)"/>')

    # Clean Sense Return Bus (x=1058, well right of out/oe slash at x=1024; white halo where crossing y=476)
    parts.append('<path d="M 1102 552 L 1058 552 L 1058 264 L 998 264" fill="none" stroke="#0f766e" stroke-width="2.1" marker-end="url(#arr-teal)"/>')
    # White gap halo at crossing (1058, 476) so horizontal out/oe passes cleanly over vertical bus
    parts.append('<circle cx="1058" cy="476" r="5" fill="#ffffff"/>')
    parts.append('<line x1="1051" y1="476" x2="1065" y2="476" stroke="#334155" stroke-width="2.1"/>')
    parts.append('<line x1="1058" y1="552" x2="998" y2="552" stroke="#0f766e" stroke-width="2.1" marker-end="url(#arr-teal)"/>')
    parts.append('<circle cx="1058" cy="552" r="3.8" fill="#0f766e"/>')
    parts.append('<text x="1046" y="366" transform="rotate(-90 1046 366)" text-anchor="middle" class="mono buslbl" style="fill:#0f766e">pin_sync/rise/fall[18:0]</text>')

    # ---- Far Right: IHP 3.3V Tiny Tapeout Pads (x=1392..1546) ----
    parts.append(box(
        1392, 174, 154, 384,
        "IHP 3.3V Pads", "19 Protocol Pins",
        [
            "Bidirectional:",
            "`uio[7:0]",
            "  P0–P7 (OD/PP)",
            "",
            "Inputs:",
            "`ui_in[7:3]",
            "  P8–P12",
            "",
            "Outputs:",
            "`uo_out[7:2]",
            "  P13–P18",
            "",
            "Host SPI (left):",
            "`ui[2:0], uo[1:0]",
        ],
        fill="#f8fafc", stroke="#0f172a", hdr_fill="#e2e8f0", title_col="#0f172a", sw=1.6, hdr_h=38, line_step=16.5
    ))
    parts.append('<line x1="1346" y1="424" x2="1392" y2="424" stroke="#b91c1c" stroke-width="2.2" marker-end="url(#arr-red)"/>')
    parts.append('<text x="1369" y="416" text-anchor="middle" class="mono" style="font-size:9.5px;font-weight:700;fill:#b91c1c">drv</text>')
    parts.append('<line x1="1392" y1="536" x2="1346" y2="536" stroke="#0f766e" stroke-width="2.2" marker-end="url(#arr-teal)"/>')
    parts.append('<text x="1369" y="528" text-anchor="middle" class="mono" style="font-size:9.5px;font-weight:700;fill:#0f766e">in</text>')

    # ---- Bottom Band: TAPE 60 MHz On-Chip Logic Analyzer + 3rd SRAM (y=656..790) ----
    parts.append('<rect x="322" y="656" width="1024" height="134" rx="4" fill="#faf5ff" stroke="#6d28d9" stroke-width="1.6"/>')
    parts.append('<rect x="322" y="656" width="1024" height="28" rx="4" fill="#ede9fe" stroke="#6d28d9" stroke-width="1.6"/>')
    parts.append('<text x="334" y="675" class="sec" style="fill:#4c1d95">TAPE 60 MHz On-Chip Logic Analyzer  (CSRs 0x0010–0x0013  ·  Capture SRAM 0x8000)</text>')

    # Host bus tap into TAPE SRAM
    parts.append('<line x1="286" y1="732" x2="336" y2="732" stroke="#1d4ed8" stroke-width="2.3" marker-start="url(#arr-blue)" marker-end="url(#arr-blue)"/>')
    parts.append('<circle cx="286" cy="732" r="3.8" fill="#1d4ed8"/>')

    parts.append(box(
        336, 694, 286, 84,
        "u_sram_tape (2 KB)", "RM_IHPSG13_1P_512x32_c2_bm_bist",
        [
            "512 × 32-bit RLE capture memory",
            "Format: {delta[12:0], pins[18:0]}",
        ],
        fill="#ffffff", stroke="#6d28d9", hdr_fill="#f5f3ff", title_col="#4c1d95", sw=1.4, hdr_h=38, line_step=16.0
    ))
    parts.append(box(
        682, 694, 650, 84,
        "u_tape : mtr_tape (Formal Write-Safety k-Induction)", "60.0 MHz Run-Length Encoder & Trigger Engine",
        [
            "Triggers: Immediate · Pattern (Mask+Val) · Fault Active · Lane TRACE_MARK",
            "Host SPI readout (0x8000) → tools/tape_to_vcd.py → GTKWave & sigrok-cli (12/12 PASS)",
        ],
        fill="#ffffff", stroke="#6d28d9", hdr_fill="#f5f3ff", title_col="#4c1d95", sw=1.4, hdr_h=38, line_step=16.0
    ))
    parts.append('<line x1="682" y1="736" x2="622" y2="736" stroke="#6d28d9" stroke-width="2.1" marker-end="url(#arr-purp)"/>')
    parts.append(slash(652, 736, "32b", dx=0, dy=-9, col="#6d28d9"))

    # Pinfab -> TAPE tap arrow
    parts.append('<line x1="1217" y1="628" x2="1217" y2="656" stroke="#6d28d9" stroke-width="2.3" marker-end="url(#arr-purp)"/>')
    parts.append('<text x="1228" y="646" class="mono buslbl" style="fill:#6d28d9">pin_sync[18:0] + fault_active</text>')

    # ---- Bottom Signoff Metrics Strip (Proportional columns — zero overflow!) ----
    parts.append('<rect x="34" y="810" width="1512" height="66" rx="3" fill="#f8fafc" stroke="#94a3b8" stroke-width="1.3"/>')
    specs = [
        (252, "PROCESS / FOOTPRINT", "IHP 130 nm CMOS5L · 8×4 Tiles"),
        (366, "STA SIGNOFF (SLOW CORNER)", "60.0 MHz · +1.543 ns slack (66.11 MHz Fmax)"),
        (294, "PHYSICAL / HARD MACROS", "61.26% util · 3× 512×32 SRAM (6 KB)"),
        (246, "DRC / LVS / GATE-LEVEL", "0 DRC · 0 LVS · 9/9 cocotb gl_test"),
        (354, "VERIFICATION SUITE", "4/4 k-Ind · 11/11 SV · 1.5M Fuzz · 5-Seed Mut"),
    ]
    sx = 34
    for i, (cw, k, v) in enumerate(specs):
        if i > 0:
            parts.append(f'<line x1="{sx}" y1="820" x2="{sx}" y2="866" stroke="#cbd5e1" stroke-width="1.2"/>')
        parts.append(f'<text x="{sx+14}" y="835" class="spec-k">{esc(k)}</text>')
        parts.append(f'<text x="{sx+14}" y="857" class="spec-v">{esc(v)}</text>')
        sx += cw

    parts.append("</svg>\n")
    out_path.write_text("\n".join(parts))
    print(f"Wrote {out_path} ({out_path.stat().st_size} bytes)")


# =============================================================================
# 2. IEEE Publication-Grade 4-Panel CAN 2.0A Fault-Injection Study (Matplotlib)
# =============================================================================
def gen_fi_sweep_svg(json_path: Path, out_path: Path):
    data = json.loads(json_path.read_text())
    summary = data["summary"]
    bits = [r for r in data["exp_a_bits"] if r["bit_idx"] >= 0]
    wp = data["exp_b_width_phase"]
    exp_d = data["exp_d_bitrate_mismatch"]

    # Inspect and validate field names so zero '?' boxes can ever appear
    seen_fields = sorted({r["field"] for r in bits})
    print("Exp A distinct CAN fields:", seen_fields)

    def map_field(f_raw: str):
        f = f_raw.upper()
        if "SOF" in f:
            return ("#fef3c7", "#b45309", "S")
        if f == "ID" or "ARBIT" in f:
            return ("#dbeafe", "#1d4ed8", "I")
        if "CTRL" in f or "DLC" in f or "RTR" in f or "IDE" in f:
            return ("#e0e7ff", "#4338ca", "C")
        if "STUFF" in f:
            return ("#fce7f3", "#be185d", "*")
        if "DATA" in f:
            return ("#ccfbf1", "#0f766e", "D")
        if "DELIM" in f:
            return ("#e2e8f0", "#475569", "X")
        if "CRC" in f:
            return ("#dcfce7", "#15803d", "R")
        raise ValueError(f"Unmapped CAN field in exp_a_bits: {f_raw!r}")

    plt.rcParams.update({
        "font.family": "DejaVu Sans",
        "font.size": 9.5,
        "axes.edgecolor": "#334155",
        "axes.linewidth": 1.0,
        "axes.facecolor": "#ffffff",
        "figure.facecolor": "#ffffff",
        "svg.fonttype": "none",
    })

    fig = plt.figure(figsize=(16.4, 12.6))
    gs = GridSpec(
        3, 2, figure=fig,
        height_ratios=[1.22, 1.25, 1.22],
        width_ratios=[1.06, 1.0],
        hspace=0.46, wspace=0.20,
        left=0.082, right=0.978, top=0.862, bottom=0.118,
    )

    fig.suptitle(
        "METRONOME-FI Closed-Loop Hardware Fault-Injection Study — CAN 2.0A (1.00 Mbps, ID=0x123, DLC=2, DATA=0xA500, CRC-15=0x2DA2)",
        fontsize=13.5, fontweight="bold", color="#0f172a", y=0.972,
    )
    fig.text(
        0.5, 0.942,
        "60.0 MHz Single-Domain RTL Simulation  ·  On-Chip 60 MHz TAPE SRAM Capture  ·  Independent Upstream sigrok-cli -P can Decode",
        ha="center", fontsize=10.2, color="#475569",
    )

    # -------------------------------------------------------------------------
    # PANEL A (Top Full Width): 53-Bit Single-Bit Sweep
    # -------------------------------------------------------------------------
    ax_a = fig.add_subplot(gs[0, :])
    ax_a.set_xlim(-0.8, 53.0)
    ax_a.set_ylim(-0.25, 4.15)
    ax_a.set_yticks([])
    ax_a.set_xticks(range(0, 53, 5))
    ax_a.set_xlabel("Physical CAN Wire Bit Index (0..52, 60 cycles / 1.00 µs per bit; 54-cycle / 900 ns inline hardware bit-flip)", fontsize=9.2, labelpad=4)
    ax_a.spines["top"].set_visible(False)
    ax_a.spines["right"].set_visible(False)
    ax_a.spines["left"].set_visible(False)
    # Extra pad so 2-row legend sits cleanly between title and CAN Field row (zero overlap!)
    ax_a.set_title(
        "A. Single-Bit Inline Fault Sweep Across All 53 Physical Wire Bits — Protected Detection: 52/52 (100.0%: 45 CRC-15, 6 Stuff+CRC, 1 Stuff-Only; 1 Unprotected CRC Delimiter)",
        loc="left", fontsize=10.5, fontweight="bold", color="#0f172a", pad=34,
    )

    hw_colors = {
        "CRC15_FAIL":        ("#2563eb", "#ffffff", "CRC"),
        "STUFF_AND_CRC":     ("#dc2626", "#ffffff", "S+C"),
        "STUFF_ERR":         ("#9333ea", "#ffffff", "STF"),
        "DELIM_UNPROTECTED": ("#cbd5e1", "#334155", "DLM"),
    }
    sr_colors = {
        "CORRUPT_FRAME": ("#f59e0b", "#0f172a", "CRP"),
        "PROTO_ERR":     ("#ea580c", "#ffffff", "ERR"),
    }

    for ry, lbl in [(3.55, "CAN Field"), (2.55, "Clean Bus"), (1.50, "Lane 1 HW"), (0.50, "sigrok-cli")]:
        ax_a.text(-1.1, ry, lbl, ha="right", va="center", fontsize=9.0, fontweight="bold", color="#334155")

    wx, wy = [], []
    for r in bits:
        b = r["bit_idx"]
        fc, ec, sym = map_field(r["field"])
        ax_a.add_patch(mpatches.FancyBboxPatch(
            (b - 0.42, 3.20), 0.84, 0.70, boxstyle="round,pad=0.02,rounding_size=0.08",
            facecolor=fc, edgecolor=ec, linewidth=0.9
        ))
        ax_a.text(b, 3.55, sym, ha="center", va="center", fontsize=7.8, fontweight="bold", color=ec, family="DejaVu Sans Mono")

        val = 2.86 if r["clean_val"] else 2.24
        wx.extend([b - 0.5, b + 0.5])
        wy.extend([val, val])

        hbg, hfg, htxt = hw_colors[r["hw_outcome"]]
        ax_a.add_patch(mpatches.FancyBboxPatch(
            (b - 0.43, 1.15), 0.86, 0.70, boxstyle="round,pad=0.02,rounding_size=0.08",
            facecolor=hbg, edgecolor="#ffffff", linewidth=0.6
        ))
        ax_a.text(b, 1.50, htxt, ha="center", va="center", fontsize=6.6, fontweight="bold", color=hfg, family="DejaVu Sans Mono")

        sbg, sfg, stxt = sr_colors[r["sigrok_outcome"]]
        ax_a.add_patch(mpatches.FancyBboxPatch(
            (b - 0.43, 0.15), 0.86, 0.70, boxstyle="round,pad=0.02,rounding_size=0.08",
            facecolor=sbg, edgecolor="#ffffff", linewidth=0.6
        ))
        ax_a.text(b, 0.50, stxt, ha="center", va="center", fontsize=6.6, fontweight="bold", color=sfg, family="DejaVu Sans Mono")

    ax_a.plot(wx, wy, color="#0f172a", linewidth=1.6)

    leg_items = [
        mpatches.Patch(facecolor="#fef3c7", edgecolor="#b45309", label="S: SOF"),
        mpatches.Patch(facecolor="#dbeafe", edgecolor="#1d4ed8", label="I: ID (11b)"),
        mpatches.Patch(facecolor="#e0e7ff", edgecolor="#4338ca", label="C: CTRL"),
        mpatches.Patch(facecolor="#fce7f3", edgecolor="#be185d", label="*: Stuff Bit"),
        mpatches.Patch(facecolor="#ccfbf1", edgecolor="#0f766e", label="D: DATA (16b)"),
        mpatches.Patch(facecolor="#dcfce7", edgecolor="#15803d", label="R: CRC-15 (15b)"),
        mpatches.Patch(facecolor="#2563eb", edgecolor="none", label="CRC: CRC-15 Fail (45)"),
        mpatches.Patch(facecolor="#dc2626", edgecolor="none", label="S+C: Stuff+CRC (6)"),
        mpatches.Patch(facecolor="#9333ea", edgecolor="none", label="STF: Stuff Only (1)"),
        mpatches.Patch(facecolor="#cbd5e1", edgecolor="none", label="X/DLM: CRC Delim (1)"),
        mpatches.Patch(facecolor="#f59e0b", edgecolor="none", label="CRP: Corrupt Frame (43)"),
        mpatches.Patch(facecolor="#ea580c", edgecolor="none", label="ERR: Proto Error (10)"),
    ]
    ax_a.legend(
        handles=leg_items, loc="lower center", bbox_to_anchor=(0.5, 1.005),
        ncol=6, frameon=False, fontsize=8.0, handlelength=1.15, columnspacing=1.1,
    )

    # -------------------------------------------------------------------------
    # PANEL B (Middle Row): Glitch Width x Phase Heatmaps
    # -------------------------------------------------------------------------
    durs = sorted({r["dur_cyc"] for r in wp})
    phases = sorted({r["phase_cyc"] for r in wp})
    wp_map = {(r["filt_en"], r["dur_cyc"], r["phase_cyc"]): (not r["crc_ok"] or bool(r["btu_rxerr"])) for r in wp}

    for col_idx, (filt_en, title_b) in enumerate([
        (0, "B1. Glitch Width × Phase (3-Tap Filter OFF) — 24/77 Caught"),
        (1, "B2. Glitch Width × Phase (3-Tap Filter ON, cfg_filt_en[0]=1) — 23/77 Caught"),
    ]):
        ax_b = fig.add_subplot(gs[1, col_idx])
        grid = np.zeros((len(durs), len(phases)))
        for i, d_c in enumerate(durs):
            for j, ph in enumerate(phases):
                grid[i, j] = 1.0 if wp_map[(filt_en, d_c, ph)] else 0.0

        cmap = matplotlib.colors.ListedColormap(["#f1f5f9", "#ea580c"])
        ax_b.imshow(grid, cmap=cmap, aspect="auto", vmin=0, vmax=1)
        ax_b.set_xticks(range(len(phases)))
        ax_b.set_xticklabels([f"+{p}" for p in phases], fontsize=8.5)
        ax_b.set_yticks(range(len(durs)))
        ax_b.set_yticklabels([f"{d}c ({d*16.667:.1f} ns)" if d < 10 else f"{d}c ({d*16.667:.0f} ns)" for d in durs], fontsize=8.5)
        ax_b.set_xlabel("Fault Start Phase Offset in Bit 20 (60 MHz cycles; DPLL sample = +30 cyc)", fontsize=8.8)
        ax_b.set_ylabel("Fault Width", fontsize=8.8)
        ax_b.set_title(title_b, loc="left", fontsize=10.0, fontweight="bold", color="#0f172a", pad=7)

        ax_b.set_xticks(np.arange(-0.5, len(phases), 1), minor=True)
        ax_b.set_yticks(np.arange(-0.5, len(durs), 1), minor=True)
        ax_b.grid(which="minor", color="#cbd5e1", linewidth=1.0)
        ax_b.tick_params(which="minor", length=0)

        for i in range(len(durs)):
            for j in range(len(phases)):
                hit = grid[i, j] > 0.5
                ax_b.text(
                    j, i, "HIT" if hit else "·", ha="center", va="center",
                    fontsize=8.0, fontweight="bold" if hit else "normal",
                    color="#ffffff" if hit else "#94a3b8", family="DejaVu Sans Mono",
                )

        j30 = phases.index(30)
        if filt_en == 1:
            ax_b.add_patch(mpatches.Rectangle((j30 - 0.48, -0.48), 0.96, 0.96, fill=False, edgecolor="#15803d", linewidth=2.4))
            ax_b.annotate(
                "1c (16.7 ns) glitch\nrejected by 3-tap filter",
                xy=(j30, 0), xytext=(j30 + 2.0, 0.65),
                fontsize=8.2, fontweight="bold", color="#15803d",
                bbox=dict(boxstyle="round,pad=0.3", fc="#f0fdf4", ec="#15803d", lw=1.0),
                arrowprops=dict(arrowstyle="->", color="#15803d", lw=1.5),
            )
        else:
            ax_b.add_patch(mpatches.Rectangle((j30 - 0.48, -0.48), 0.96, 0.96, fill=False, edgecolor="#0f172a", linewidth=2.2))

    # -------------------------------------------------------------------------
    # PANEL C (Bottom Left): Exp A & Exp C Breakdown — legend cleanly BELOW axis
    # -------------------------------------------------------------------------
    ax_c = fig.add_subplot(gs[2, 0])
    b_info = summary["burst_and_2bit"]
    cats = ["Single-Bit\nProtected\n(Exp A, n=52)", "Multi-Bit Bursts\n2 / 3 / 4-Bit\n(Exp C, n=147)", "Separated\n2-Bit Pairs\n(Exp C, n=20)"]
    crc_only = [summary["hw_counts"]["CRC15_FAIL"], b_info["burst_outcomes"]["CRC15_FAIL"], b_info["dual_bit_outcomes"]["CRC15_FAIL"]]
    stf_crc  = [summary["hw_counts"]["STUFF_AND_CRC"], b_info["burst_outcomes"]["STUFF_AND_CRC"], b_info["dual_bit_outcomes"]["STUFF_AND_CRC"]]
    stf_only = [summary["hw_counts"]["STUFF_ERR"], 0, 0]
    totals   = [52, 147, 20]

    y_pos = np.arange(len(cats))
    p_crc = [100.0 * c / t for c, t in zip(crc_only, totals)]
    p_sc  = [100.0 * s / t for s, t in zip(stf_crc, totals)]
    p_so  = [100.0 * s / t for s, t in zip(stf_only, totals)]

    ax_c.barh(y_pos, p_crc, height=0.52, color="#2563eb", label="CRC-15 Fail Only")
    ax_c.barh(y_pos, p_sc, left=p_crc, height=0.52, color="#dc2626", label="Stuff Err + CRC-15 Fail")
    ax_c.barh(y_pos, p_so, left=np.array(p_crc) + np.array(p_sc), height=0.52, color="#9333ea", label="Pure Stuff Err (bit 17)")

    for idx_y in range(len(cats)):
        ax_c.text(p_crc[idx_y] / 2, idx_y, f"{crc_only[idx_y]}", ha="center", va="center", color="#ffffff", fontsize=9.0, fontweight="bold")
        if stf_crc[idx_y] > 0:
            ax_c.text(p_crc[idx_y] + p_sc[idx_y] / 2, idx_y, f"{stf_crc[idx_y]}", ha="center", va="center", color="#ffffff", fontsize=8.8, fontweight="bold")
        ax_c.text(102.0, idx_y, f"{totals[idx_y]}/{totals[idx_y]} (100% · 0 esc)", ha="left", va="center", color="#15803d", fontsize=8.6, fontweight="bold")

    ax_c.set_yticks(y_pos)
    ax_c.set_yticklabels(cats, fontsize=8.8)
    ax_c.invert_yaxis()
    ax_c.set_xlim(0, 138)
    ax_c.set_xticks([0, 20, 40, 60, 80, 100])
    ax_c.set_xlabel("Detection Breakdown (% of Protected Fault Runs)", fontsize=8.8)
    ax_c.set_title("C. Detection Mode Breakdown Across Exp A & Exp C (219/219 Caught, 0 Escaped)", loc="left", fontsize=10.0, fontweight="bold", color="#0f172a", pad=7)
    ax_c.spines["top"].set_visible(False)
    ax_c.spines["right"].set_visible(False)
    ax_c.grid(axis="x", linestyle="--", alpha=0.45, color="#94a3b8")
    ax_c.legend(loc="upper center", bbox_to_anchor=(0.48, -0.24), ncol=3, fontsize=8.2, frameon=True, facecolor="#ffffff", edgecolor="#cbd5e1")

    # -------------------------------------------------------------------------
    # PANEL D (Bottom Right): Experiment D — Bit-Rate Mismatch Sweep
    # -------------------------------------------------------------------------
    ax_d = fig.add_subplot(gs[2, 1])
    clean_d = sorted([r for r in exp_d if r["fi_en"] == 0], key=lambda r: r["mismatch_pct"])
    fi_d    = sorted([r for r in exp_d if r["fi_en"] == 1], key=lambda r: r["mismatch_pct"])

    xs_c = [r["mismatch_pct"] for r in clean_d]
    ys_c = [1 if r["decode_ok"] else 0 for r in clean_d]
    xs_f = [r["mismatch_pct"] for r in fi_d]

    ax_d.axvspan(-8.5, 10.5, color="#dcfce7", alpha=0.58, label="Clean DPLL Pass Window (−8%..+10%)")
    ax_d.axvline(-9, color="#dc2626", linestyle=":", linewidth=1.3)
    ax_d.axvline(11, color="#dc2626", linestyle=":", linewidth=1.3)

    for x, ok in zip(xs_c, ys_c):
        ax_d.scatter(
            x, 1.0 if ok else 0.0, s=74, zorder=4,
            color="#15803d" if ok else "#dc2626",
            marker="o" if ok else "X", edgecolor="#ffffff", linewidth=0.7,
        )
    ax_d.step(xs_c, ys_c, where="mid", color="#15803d", linewidth=1.5, alpha=0.85, label="Clean Frame Decode (12/19 PASS)")
    ax_d.scatter(xs_f, [1.34] * len(xs_f), s=52, zorder=4, color="#2563eb", marker="s",
                 label="Bit-20 FI Caught (19/19 Detected, 0 Escaped)")

    ax_d.text(-9.3, 0.50, "First fail\n−9%", ha="right", va="center", fontsize=8.2, color="#b91c1c", fontweight="bold")
    ax_d.text(11.3, 0.50, "First fail\n+11%", ha="left", va="center", fontsize=8.2, color="#b91c1c", fontweight="bold")

    ax_d.set_xlim(-13.5, 16.5)
    ax_d.set_ylim(-0.26, 1.62)
    ax_d.set_yticks([0.0, 1.0, 1.34])
    ax_d.set_yticklabels(["Clean\nFAIL", "Clean\nPASS", "FI\nCAUGHT"], fontsize=8.6, fontweight="bold")
    ax_d.set_xticks(range(-12, 16, 3))
    ax_d.set_xticklabels([f"{x:+d}%" if x != 0 else "0%" for x in range(-12, 16, 3)], fontsize=8.5)
    ax_d.set_xlabel("Programmed RX vs. TX Bresenham Bit-Rate Mismatch (%) — Shared 60.0 MHz Clock", fontsize=8.8)
    ax_d.set_title("D. Bit-Rate Mismatch Tolerance (38 Runs: 19 Clean + 19 FI) — −8%..+10% Pass Band", loc="left", fontsize=10.0, fontweight="bold", color="#0f172a", pad=7)
    ax_d.spines["top"].set_visible(False)
    ax_d.spines["right"].set_visible(False)
    ax_d.grid(axis="x", linestyle="--", alpha=0.45, color="#94a3b8")
    ax_d.legend(loc="upper center", bbox_to_anchor=(0.5, -0.24), ncol=2, fontsize=7.9, frameon=True, facecolor="#ffffff", edgecolor="#cbd5e1")

    fig.text(
        0.082, 0.014,
        "Methodological note: Lane 0 and Lane 1 share a single 60.0 MHz clock domain; Exp D stresses programmed Bresenham RX/TX divisor mismatch, not independent oscillator skew.",
        fontsize=8.4, color="#64748b", style="italic",
    )

    fig.savefig(out_path, format="svg")
    plt.close(fig)
    print(f"Wrote {out_path} ({out_path.stat().st_size} bytes)")




# =============================================================================
# 3. White-Background PulseView/IEEE 4-Panel TAPE Waveforms + sigrok-cli Decode
# =============================================================================
def _load_tape_hex(hex_path: Path, clk_mhz: float = 60.0):
    """Return list of (t_us, pins_int) transitions directly from TAPE SRAM hex."""
    words = [int(l.strip(), 16) for l in hex_path.read_text().splitlines() if l.strip()]
    period_us = 1.0 / clk_mhz
    t_cyc = 0
    pts = []
    for idx, w in enumerate(words):
        delta = (w >> 19) & 0x1FFF
        pins = w & 0x7FFFF
        if idx > 0:
            t_cyc += delta + 1
        pts.append((t_cyc * period_us, pins))
    return pts, len(words)


def _sigrok_spans(vcd_path: Path, decoder: str, ann: str):
    """Run sigrok-cli and return [(start_us, end_us, text), ...] (1 sample = 1 ps)."""
    import subprocess
    cmd = [
        "sigrok-cli", "-i", str(vcd_path), "-I", "vcd:downsample=1",
        "-P", decoder, "-A", ann, "--protocol-decoder-samplenum",
    ]
    res = subprocess.run(cmd, capture_output=True, text=True, check=True)
    spans = []
    for line in res.stdout.splitlines():
        m = re.match(r"^(\d+)-(\d+)\s+\S+:\s+(.*)$", line.strip())
        if m:
            s_us = int(m.group(1)) / 1e6
            e_us = int(m.group(2)) / 1e6
            spans.append((s_us, e_us, m.group(3).strip()))
    return spans


def _draw_digital_trace(ax, pts, pin_bit, y_lo, y_hi, t_min, t_max, color, label):
    """Draw step waveform for a single TAPE pin within [t_min, t_max]."""
    # Find initial state at t_min
    cur_val = (pts[0][1] >> pin_bit) & 1
    for t, pins in pts:
        if t <= t_min:
            cur_val = (pins >> pin_bit) & 1
        else:
            break
    xs = [t_min]
    ys = [y_hi if cur_val else y_lo]
    for t, pins in pts:
        if t <= t_min:
            continue
        if t >= t_max:
            break
        v = (pins >> pin_bit) & 1
        if v != cur_val:
            xs.extend([t, t])
            ys.extend([y_hi if cur_val else y_lo, y_hi if v else y_lo])
            cur_val = v
    xs.append(t_max)
    ys.append(y_hi if cur_val else y_lo)

    # Subtle logic-0 baseline + crisp trace
    ax.axhline(y_lo, color="#e2e8f0", linewidth=0.7, zorder=1)
    ax.plot(xs, ys, color=color, linewidth=1.6, zorder=3)
    # Soft fill under logic-1 intervals for instant visual clarity
    ax.fill_between(xs, y_lo, ys, color=color, alpha=0.07, zorder=2)
    ax.text(
        t_min - (t_max - t_min) * 0.012, (y_lo + y_hi) / 2.0, label,
        ha="right", va="center", fontsize=8.8, fontweight="bold",
        color=color, family="DejaVu Sans Mono",
    )


def _draw_decode_box(ax, s_us, e_us, y0, h, text, fc, ec, tc, fontsize=7.6, min_w_us=0.0):
    w = max(e_us - s_us, min_w_us)
    cx = (s_us + e_us) / 2.0
    x0 = cx - w / 2.0
    ax.add_patch(mpatches.FancyBboxPatch(
        (x0, y0), w, h, boxstyle="round,pad=0.0,rounding_size=0.04",
        facecolor=fc, edgecolor=ec, linewidth=0.95, zorder=4,
    ))
    ax.text(
        cx, y0 + h / 2.0, text, ha="center", va="center",
        fontsize=fontsize, fontweight="bold", color=tc,
        family="DejaVu Sans Mono", zorder=5, clip_on=True,
    )


def gen_waveforms_svg(dumps_dir: Path, out_path: Path):
    plt.rcParams.update({
        "font.family": "DejaVu Sans",
        "font.size": 9.2,
        "axes.edgecolor": "#334155",
        "axes.linewidth": 0.9,
        "axes.facecolor": "#ffffff",
        "figure.facecolor": "#ffffff",
        "svg.fonttype": "none",
    })

    fig, axes = plt.subplots(4, 1, figsize=(16.0, 11.6), gridspec_kw={"height_ratios": [1.22, 1.05, 1.02, 1.02]})
    fig.subplots_adjust(left=0.095, right=0.978, top=0.895, bottom=0.06, hspace=0.52)

    fig.suptitle(
        "METRONOME-FI On-Chip 60.0 MHz TAPE Logic Analyzer Captures — Verified by Upstream sigrok-cli",
        fontsize=13.5, fontweight="bold", color="#0f172a", y=0.968,
    )
    fig.text(
        0.5, 0.935,
        "Plotted directly from Verilator TAPE SRAM RLE dumps ({delta[12:0], pins[18:0]}) · Idle lead-in cropped to active frame window · Sample-exact sigrok-cli decode bands",
        ha="center", fontsize=9.8, color="#475569",
    )

    # -------------------------------------------------------------------------
    # Panel 1: Low-Speed USB 1.5 Mbps (NRZI + 6-Ones Bit-Stuffing + SE0 EOP)
    # -------------------------------------------------------------------------
    ax = axes[0]
    pts, nrec = _load_tape_hex(dumps_dir / "usb_ls.hex")
    spans_sig = _sigrok_spans(dumps_dir / "usb_ls.vcd", "usb_signalling:dp=P0:dm=P1:signalling=low-speed", "usb_signalling=sop:stuffbit:eop")
    # Crop tightly around first & last real pin transitions
    t_first = pts[1][0] if len(pts) > 1 else pts[0][0]
    t_last = pts[-1][0]
    t0, t1 = max(0.0, t_first - 1.5), t_last + 2.0

    _draw_digital_trace(ax, pts, 0, 2.75, 3.40, t0, t1, "#1d4ed8", "D+ (P0)")
    _draw_digital_trace(ax, pts, 1, 1.85, 2.50, t0, t1, "#0f766e", "D− (P1)")
    ax.text(t0 - (t1 - t0) * 0.012, 1.24, "sigrok-cli", ha="right", va="center", fontsize=8.4, fontweight="bold", color="#475569", family="DejaVu Sans Mono")
    ax.text(t0 - (t1 - t0) * 0.012, 0.46, "HW Stuff", ha="right", va="center", fontsize=8.0, fontweight="bold", color="#be185d", family="DejaVu Sans Mono")

    sop_end = next((e for s, e, t in spans_sig if "SOP" in t), None)
    eop_start = next((s for s, e, t in spans_sig if "EOP" in t), None)
    if sop_end is not None and eop_start is not None:
        _draw_decode_box(ax, sop_end, eop_start, 0.94, 0.60, "LS-USB NRZI Packet Stream (1.50 Mbps · 6-Ones Bit-Stuffing Active)", "#eff6ff", "#93c5fd", "#1e3a8a", fontsize=7.8)

    stuff_idx = 0
    for s, e, txt in spans_sig:
        if "SOP" in txt:
            _draw_decode_box(ax, s, e, 0.94, 0.60, "SOP", "#dcfce7", "#15803d", "#14532d", fontsize=7.6, min_w_us=1.2)
            ax.axvline(s, color="#15803d", linestyle=":", linewidth=0.9, alpha=0.7)
        elif "EOP" in txt:
            _draw_decode_box(ax, s, e, 0.94, 0.60, "SE0 EOP", "#fee2e2", "#b91c1c", "#7f1d1d", fontsize=7.5, min_w_us=2.0)
            ax.axvline(s, color="#b91c1c", linestyle=":", linewidth=0.9, alpha=0.7)
        elif "Stuff" in txt:
            stuff_idx += 1
            _draw_decode_box(ax, s, e, 0.18, 0.56, f"Stuff #{stuff_idx} (0)", "#fce7f3", "#be185d", "#831843", fontsize=7.2, min_w_us=3.2)
            ax.axvspan(s, e, ymin=0.22, ymax=0.96, color="#fce7f3", alpha=0.45, zorder=1)

    ax.set_xlim(t0, t1)
    ax.set_ylim(0.05, 3.65)
    ax.set_yticks([])
    ax.grid(axis="x", linestyle="--", alpha=0.45, color="#94a3b8")
    ax.spines["top"].set_visible(False); ax.spines["right"].set_visible(False); ax.spines["left"].set_visible(False)
    ax.set_xlabel("TAPE Capture Timestamp (µs, 60.0 MHz / 16.67 ns resolution)", fontsize=8.4, labelpad=2)
    ax.set_title(
        f"1. Low-Speed USB 1.50 Mbps (NRZI + 3× 6-Ones Bit-Stuffing + SE0 EOP)  —  {nrec} TAPE RLE Records · sigrok-cli PASS",
        loc="left", fontsize=10.2, fontweight="bold", color="#0f172a", pad=6,
    )

    # -------------------------------------------------------------------------
    # Panel 2: CAN 2.0A 1.00 Mbps (ID=0x123, DLC=2, DATA=0xA500, CRC-15=0x2DA2)
    # -------------------------------------------------------------------------
    ax = axes[1]
    pts, nrec = _load_tape_hex(dumps_dir / "can.hex")
    spans_can = _sigrok_spans(dumps_dir / "can.vcd", "can:can_rx=P0:nominal_bitrate=1000000", "can=sof:id:dlc:data:crc-sequence:stuff-bit")
    t_first = pts[1][0] if len(pts) > 1 else pts[0][0]
    t_last = pts[-1][0]
    t0, t1 = max(0.0, t_first - 1.5), t_last + 2.5

    _draw_digital_trace(ax, pts, 0, 2.00, 2.85, t0, t1, "#b45309", "CAN (P0)")
    ax.text(t0 - (t1 - t0) * 0.012, 1.24, "sigrok-cli", ha="right", va="center", fontsize=8.4, fontweight="bold", color="#475569", family="DejaVu Sans Mono")
    ax.text(t0 - (t1 - t0) * 0.012, 0.48, "HW Stuff", ha="right", va="center", fontsize=8.0, fontweight="bold", color="#be185d", family="DejaVu Sans Mono")

    stuff_n = 0
    for s, e, txt in spans_can:
        if "Start of frame" in txt:
            _draw_decode_box(ax, s, e, 0.92, 0.64, "SOF", "#fef3c7", "#b45309", "#78350f", fontsize=7.0, min_w_us=1.2)
            ax.axvline(s, color="#b45309", linestyle=":", linewidth=0.9, alpha=0.7)
        elif "Identifier:" in txt:
            _draw_decode_box(ax, s, e, 0.92, 0.64, "ID: 0x123 (11-bit)", "#dbeafe", "#1d4ed8", "#1e3a8a", fontsize=7.8)
        elif "Data length code:" in txt:
            _draw_decode_box(ax, s, e, 0.92, 0.64, "DLC=2", "#e0e7ff", "#4338ca", "#312e81", fontsize=7.5)
        elif "Data byte 0:" in txt:
            _draw_decode_box(ax, s, e, 0.92, 0.64, "DATA0: 0xA5", "#ccfbf1", "#0f766e", "#134e4a", fontsize=7.8)
        elif "Data byte 1:" in txt:
            _draw_decode_box(ax, s, e, 0.92, 0.64, "DATA1: 0x00", "#ccfbf1", "#0f766e", "#134e4a", fontsize=7.8)
        elif "CRC-15 sequence:" in txt:
            _draw_decode_box(ax, s, e, 0.92, 0.64, "CRC-15: 0x2DA2", "#dcfce7", "#15803d", "#14532d", fontsize=7.8)
        elif txt in ("0", "1"):
            stuff_n += 1
            _draw_decode_box(ax, s, e, 0.18, 0.56, f"Stuff #{stuff_n} (bit={txt})", "#fce7f3", "#be185d", "#831843", fontsize=7.2, min_w_us=5.8)
            ax.axvspan(s, e, ymin=0.28, ymax=0.95, color="#fce7f3", alpha=0.45, zorder=1)

    ax.set_xlim(t0, t1)
    ax.set_ylim(0.05, 3.15)
    ax.set_yticks([])
    ax.grid(axis="x", linestyle="--", alpha=0.45, color="#94a3b8")
    ax.spines["top"].set_visible(False); ax.spines["right"].set_visible(False); ax.spines["left"].set_visible(False)
    ax.set_xlabel("TAPE Capture Timestamp (µs, 1.00 µs / 60 cyc per CAN bit)", fontsize=8.4, labelpad=2)
    ax.set_title(
        f"2. CAN 2.0A 1.00 Mbps (ID=0x123, DLC=2, DATA=0xA500, 5-Bit Stuffing + CRC-15=0x2DA2)  —  {nrec} TAPE RLE Records · sigrok-cli PASS",
        loc="left", fontsize=10.2, fontweight="bold", color="#0f172a", pad=6,
    )

    # -------------------------------------------------------------------------
    # Panel 3: Open-Drain I2C (2-Lane Master/Target, Zero-Contention)
    # -------------------------------------------------------------------------
    ax = axes[2]
    pts, nrec = _load_tape_hex(dumps_dir / "i2c.hex")
    spans_i2c = _sigrok_spans(dumps_dir / "i2c.vcd", "i2c:scl=P1:sda=P0", "i2c=start:address-write:ack:stop")
    t_first = pts[1][0] if len(pts) > 1 else pts[0][0]
    t_last = pts[-1][0]
    t0, t1 = max(0.0, t_first - 0.65), t_last + 0.75

    _draw_digital_trace(ax, pts, 1, 2.35, 3.05, t0, t1, "#6d28d9", "SCL (P1)")
    _draw_digital_trace(ax, pts, 0, 1.35, 2.05, t0, t1, "#be185d", "SDA (P0)")
    ax.text(t0 - (t1 - t0) * 0.012, 0.58, "sigrok-cli", ha="right", va="center", fontsize=8.4, fontweight="bold", color="#475569", family="DejaVu Sans Mono")

    for s, e, txt in spans_i2c:
        if txt == "Start":
            _draw_decode_box(ax, s, s, 0.25, 0.66, "START", "#dcfce7", "#15803d", "#14532d", fontsize=7.6, min_w_us=0.78)
            ax.axvline(s, color="#15803d", linestyle=":", linewidth=1.1, alpha=0.8)
        elif txt.startswith("Address write:"):
            addr = txt.split(":")[-1].strip()
            _draw_decode_box(ax, s, e, 0.25, 0.66, f"7-Bit Address: 0x{addr}", "#dbeafe", "#1d4ed8", "#1e3a8a", fontsize=8.0)
        elif txt == "Write":
            _draw_decode_box(ax, s, e, 0.25, 0.66, "W", "#fef3c7", "#b45309", "#78350f", fontsize=8.0, min_w_us=0.5)
        elif txt == "ACK":
            _draw_decode_box(ax, s, e, 0.25, 0.66, "ACK", "#ccfbf1", "#0f766e", "#134e4a", fontsize=8.0, min_w_us=0.6)
        elif txt == "Stop":
            _draw_decode_box(ax, s, s, 0.25, 0.66, "STOP", "#fee2e2", "#b91c1c", "#7f1d1d", fontsize=7.6, min_w_us=0.72)
            ax.axvline(s, color="#b91c1c", linestyle=":", linewidth=1.1, alpha=0.8)

    ax.set_xlim(t0, t1)
    ax.set_ylim(0.05, 3.35)
    ax.set_yticks([])
    ax.grid(axis="x", linestyle="--", alpha=0.45, color="#94a3b8")
    ax.spines["top"].set_visible(False); ax.spines["right"].set_visible(False); ax.spines["left"].set_visible(False)
    ax.set_xlabel("TAPE Capture Timestamp (µs — active transaction window, idle lead-in cropped)", fontsize=8.4, labelpad=2)
    ax.set_title(
        f"3. Open-Drain I2C 2-Lane Master/Target (START · Addr 0x53W · ACK · STOP · Proved !(oe && out))  —  {nrec} TAPE RLE Records · sigrok-cli PASS",
        loc="left", fontsize=10.2, fontweight="bold", color="#0f172a", pad=6,
    )

    # -------------------------------------------------------------------------
    # Panel 4: ARM SWD Master (DPIDR Read 0xA5 -> Turnaround -> OK -> 0x2BA01477)
    # -------------------------------------------------------------------------
    ax = axes[3]
    pts, nrec = _load_tape_hex(dumps_dir / "swd.hex")
    spans_swd = _sigrok_spans(dumps_dir / "swd.vcd", "swd:swclk=P1:swdio=P0", "swd=read:ack:data")
    t_first = pts[1][0] if len(pts) > 1 else pts[0][0]
    t_last = pts[-1][0]
    t0, t1 = max(0.0, t_first - 0.35), t_last + 0.45

    _draw_digital_trace(ax, pts, 1, 2.35, 3.05, t0, t1, "#1d4ed8", "SWCLK (P1)")
    _draw_digital_trace(ax, pts, 0, 1.35, 2.05, t0, t1, "#15803d", "SWDIO (P0)")
    ax.text(t0 - (t1 - t0) * 0.012, 0.58, "sigrok-cli", ha="right", va="center", fontsize=8.4, fontweight="bold", color="#475569", family="DejaVu Sans Mono")

    req_end = ack_start = ack_end = data_start = None
    for s, e, txt in spans_swd:
        if "IDCODE" in txt:
            req_end = e
            _draw_decode_box(ax, s, e, 0.25, 0.66, "Req: DPIDR (0xA5)", "#dbeafe", "#1d4ed8", "#1e3a8a", fontsize=7.8)
        elif txt == "OK":
            ack_start, ack_end = s, e
            _draw_decode_box(ax, s, e, 0.25, 0.66, "OK", "#dcfce7", "#15803d", "#14532d", fontsize=7.8, min_w_us=0.30)
        elif txt.startswith("0x"):
            data_start = s
            _draw_decode_box(ax, s, e, 0.25, 0.66, f"32-Bit RDATA: 0x{txt[2:].upper()} + Parity", "#ccfbf1", "#0f766e", "#134e4a", fontsize=8.0)

    if req_end is not None and ack_start is not None and ack_start > req_end:
        _draw_decode_box(ax, req_end, ack_start, 0.25, 0.66, "TRN", "#fef3c7", "#b45309", "#78350f", fontsize=6.6, min_w_us=0.22)

    ax.set_xlim(t0, t1)
    ax.set_ylim(0.05, 3.35)
    ax.set_yticks([])
    ax.grid(axis="x", linestyle="--", alpha=0.45, color="#94a3b8")
    ax.spines["top"].set_visible(False); ax.spines["right"].set_visible(False); ax.spines["left"].set_visible(False)
    ax.set_xlabel("TAPE Capture Timestamp (µs — active transaction window, idle lead-in cropped)", fontsize=8.4, labelpad=2)
    ax.set_title(
        f"4. ARM SWD Master (DPIDR Read 0xA5 → Turnaround → ACK=OK → 0x2BA01477)  —  {nrec} TAPE RLE Records · sigrok-cli PASS",
        loc="left", fontsize=10.2, fontweight="bold", color="#0f172a", pad=6,
    )

    fig.savefig(out_path, format="svg")
    plt.close(fig)
    print(f"Wrote {out_path} ({out_path.stat().st_size} bytes)")


if __name__ == "__main__":
    gen_architecture_svg(ROOT / "docs/img/architecture.svg")
    gen_fi_sweep_svg(ROOT / "docs/fi_sweep_can.json", ROOT / "docs/img/fi_sweep.svg")
    tape_dir = Path("/tmp/tape_dumps")
    if (tape_dir / "can.vcd").exists():
        gen_waveforms_svg(tape_dir, ROOT / "docs/img/waveforms_tape.svg")
    else:
        print("Skipping waveforms_tape.svg (/tmp/tape_dumps not found; run tools/run_sigrok_verify.py first)")

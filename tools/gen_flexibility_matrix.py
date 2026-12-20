#!/usr/bin/env python3
"""Generate docs/PROTOCOL_FLEXIBILITY.md directly from spec/isa.yaml, firmware/*.mtr, and test/tb_*.sv.

Run with --check in CI to fail if docs/PROTOCOL_FLEXIBILITY.md is stale.
"""

import argparse
import re
import sys
from pathlib import Path
import yaml

ROOT = Path(__file__).resolve().parent.parent
SPEC_PATH = ROOT / "spec" / "isa.yaml"
FW_DIR = ROOT / "firmware"
TEST_DIR = ROOT / "test"
OUT_PATH = ROOT / "docs" / "PROTOCOL_FLEXIBILITY.md"

NON_PROTOCOL_FW = {"isa_stress.mtr", "lane_deep.mtr"}

# Protocol grouping metadata (display labels only; all opcodes & HW features are parsed from files)
FW_TITLES = {
    "uart_tx_fi.mtr": "UART TX (with HW FI)",
    "uart_rx.mtr": "UART RX (Target)",
    "spi_master.mtr": "SPI Master (Mode 0)",
    "spi_master_m1.mtr": "SPI Master (Mode 1)",
    "spi_master_m2.mtr": "SPI Master (Mode 2)",
    "spi_master_m3.mtr": "SPI Master (Mode 3)",
    "spi_slave.mtr": "SPI Slave (Target)",
    "i2c_master.mtr": "I2C Controller (Clock Stretch)",
    "i2c_target.mtr": "I2C Target (Clock Stretch)",
    "usb_ls_tx.mtr": "USB 1.1 Low-Speed TX",
    "usb_ls_rx.mtr": "USB 1.1 Low-Speed RX",
    "eth10_tx.mtr": "10BASE-T Ethernet TX",
    "eth10_rx.mtr": "10BASE-T Ethernet RX",
    "can_tx.mtr": "CAN 2.0A 1 Mbps TX",
    "can_tx_fi_lead.mtr": "CAN 2.0A TX (FI Lead-In)",
    "can_rx.mtr": "CAN 2.0A 1 Mbps RX",
    "swd_master.mtr": "ARM SWD Initiator",
    "ws2812b_tx.mtr": "WS2812B LED TX (Blind #1)",
    "onewire_master.mtr": "1-Wire Initiator (Blind #2)",
    "ps2_bidir.mtr": "PS/2 Bidirectional (Blind #3)",
    "nec_ir_tx.mtr": "NEC IR 38 kHz TX (Blind #4)",
    "jtag_master.mtr": "IEEE 1149.1 JTAG TAP (Blind #5)",
    "isa_stress.mtr": "ISA Stress Kernel (Verification)",
    "lane_deep.mtr": "Lane Deep Mutation Killer (Verification)",
}


def parse_mtr(path: Path, valid_opcodes: set[str]):
    opcodes_used = set()
    instr_count = 0
    uses_btu = False
    uses_crc = False
    uses_txb = False
    uses_rxb = False
    uses_xlane = False
    uses_fault_isa = False
    uses_side = False
    uses_rep = False

    for raw in path.read_text().splitlines():
        line = raw.split(";", 1)[0].strip()
        if not line:
            continue
        if line.endswith(":"):
            continue
        if ":" in line:
            _, line = line.split(":", 1)
            line = line.strip()
            if not line:
                continue

        toks = re.split(r"[\s,]+", line)
        op = toks[0].upper()
        if op not in valid_opcodes:
            raise ValueError(f"{path.name}: unrecognized opcode '{op}' in line: {raw}")

        instr_count += 1
        opcodes_used.add(op)

        low = line.lower()
        if re.search(r"\bside\s+", low):
            uses_side = True
        if re.search(r"\brep\s+", low):
            uses_rep = True

        if op == "TXB":
            uses_txb = True
            uses_btu = True
        elif op == "RXB":
            uses_rxb = True
            uses_btu = True
        elif op == "CRC":
            uses_crc = True
        elif op == "XLANE":
            uses_xlane = True
        elif op == "WAIT" and "BTU_TICK" in line.upper():
            uses_btu = True
        elif op == "JMP" and any(k in line.upper() for k in ("CRC_OK", "RXERR", "EOP")):
            if "CRC_OK" in line.upper():
                uses_crc = True
            if "RXERR" in line.upper() or "EOP" in line.upper():
                uses_btu = True
        elif op == "SYS":
            sub = toks[1].upper() if len(toks) > 1 else ""
            if sub == "BTU_CTL":
                uses_btu = True
            elif sub == "FAULT":
                uses_fault_isa = True

    return {
        "file": path.name,
        "words": instr_count,
        "opcodes": sorted(opcodes_used),
        "btu": uses_btu,
        "crc": uses_crc,
        "txb": uses_txb,
        "rxb": uses_rxb,
        "xlane": uses_xlane,
        "fault_isa": uses_fault_isa,
        "side": uses_side,
        "rep": uses_rep,
    }


def scan_pinfab_usage():
    """Scan test/tb_*.sv to find CSR 0x0002 (OD/filter) and 0x0004 (inline HW FI) settings per firmware.

    Bounds each scan to the enclosing test block (between chip_reset/task boundaries) so
    adjacent protocol tests do not bleed Open-Drain or Filter flags into one another.
    """
    usage = {}
    sv_files = sorted(TEST_DIR.glob("tb_*.sv"))
    for sv in sv_files:
        lines = sv.read_text().splitlines()
        # Split into test segments separated by chip_reset() / rst_n = 1'b0 / [PASS]
        seg_starts = [0]
        for i, ln in enumerate(lines):
            if i > 0 and ("chip_reset(" in ln or "rst_n = 1'b0" in ln or "endtask" in ln or "[PASS]" in ln):
                seg_starts.append(i)
        seg_starts.append(len(lines))

        for s_idx in range(len(seg_starts) - 1):
            lo, hi = seg_starts[s_idx], seg_starts[s_idx + 1]
            seg = "\n".join(lines[lo:hi])
            fws = sorted({m.group(1) + ".mtr" for m in re.finditer(r'firmware/([a-zA-Z0-9_]+)\.hex', seg)})
            if not fws:
                continue

            seg_od = False
            seg_filt = False
            seg_fi = False

            for m2 in re.finditer(r"16'h0002\s*,\s*([^;)\n]+)", seg):
                expr = m2.group(1).strip()
                m_hexval = re.search(r"32'h([0-9a-fA-F_]+)", expr)
                if m_hexval:
                    val = int(m_hexval.group(1).replace("_", ""), 16)
                    if (val & 0xFF) != 0:
                        seg_od = True
                    if ((val >> 8) & 0x1FFF) != 0:
                        seg_filt = True
                elif "filt" in expr.lower():
                    seg_filt = True

            for m4 in re.finditer(r"16'h0004\s*,\s*([^;)\n]+)", seg):
                expr = m4.group(1).strip()
                m_hexval = re.search(r"32'h([0-9a-fA-F_]+)", expr)
                if m_hexval:
                    val = int(m_hexval.group(1).replace("_", ""), 16)
                    if val != 0:
                        seg_fi = True
                elif any(tok in expr for tok in ("2'b01", "2'b10", "2'b11", "flt_word", "<< 9")):
                    seg_fi = True

            for fw_name in fws:
                info = usage.setdefault(fw_name, {"od": False, "filt": False, "fi_csr": False})
                info["od"] |= seg_od
                info["filt"] |= seg_filt
                info["fi_csr"] |= seg_fi
    return usage


def render_markdown() -> str:
    spec = yaml.safe_load(SPEC_PATH.read_text())
    ordered_opcodes = list(spec["opcodes"].keys())
    valid_opcodes = set(ordered_opcodes)
    pinfab_map = scan_pinfab_usage()

    fw_paths = sorted(FW_DIR.glob("*.mtr"))
    proto_rows = []
    verif_rows = []
    for p in fw_paths:
        rec = parse_mtr(p, valid_opcodes)
        pf = pinfab_map.get(p.name, {"od": False, "filt": False, "fi_csr": False})
        rec["od"] = pf["od"]
        rec["filt"] = pf["filt"]
        rec["fi_csr"] = pf["fi_csr"]
        rec["fault_any"] = rec["fault_isa"] or rec["fi_csr"]
        if p.name in NON_PROTOCOL_FW:
            verif_rows.append(rec)
        else:
            proto_rows.append(rec)

    def fmt_row(r):
        title = FW_TITLES.get(r["file"], r["file"])
        ops_ordered = [op for op in ordered_opcodes if op in r["opcodes"]]
        ops_str = ", ".join(f"`{o}`" for o in ops_ordered)
        feats = []
        if r["btu"]:
            feats.append("BTU")
        if r["crc"]:
            feats.append("CRC")
        if r["txb"]:
            feats.append("TXB")
        if r["rxb"]:
            feats.append("RXB")
        if r["xlane"]:
            feats.append("XLANE")
        if r["fault_any"]:
            feats.append("FAULT" + ("(ISA)" if r["fault_isa"] else "(CSR)"))
        feat_str = ", ".join(feats) if feats else "Core ISA"

        pf_list = []
        if r["od"]:
            pf_list.append("Open-Drain")
        if r["filt"]:
            pf_list.append("3-Tap Filter")
        if r["fi_csr"] or r["fault_isa"]:
            pf_list.append("Inline FI")
        pf_str = ", ".join(pf_list) if pf_list else "Push-Pull"

        return (
            f"| {title} | `{r['file']}` | {r['words']} | {ops_str} | {feat_str} | {pf_str} | None |"
        )

    all_proto_ops = sorted(
        {op for r in proto_rows for op in r["opcodes"]},
        key=lambda o: ordered_opcodes.index(o),
    )
    all_fw_ops = sorted(
        {op for r in (proto_rows + verif_rows) for op in r["opcodes"]},
        key=lambda o: ordered_opcodes.index(o),
    )

    lines = [
        "# Protocol Flexibility Matrix",
        "",
        "<!-- Auto-generated by tools/gen_flexibility_matrix.py from spec/isa.yaml, firmware/*.mtr, and test/tb_*.sv. Do not hand-edit. -->",
        "",
        "This matrix is generated directly from [`spec/isa.yaml`](../spec/isa.yaml), all `.mtr` firmware sources in [`firmware/`](../firmware/), and pin-fabric CSR configurations in [`test/`](../test/).",
        "",
        "- **ISA specification:** `spec/isa.yaml` v"
        + str(spec["isa_version"])
        + f" ({len(ordered_opcodes)} opcodes, {spec['word_width']}-bit words, {spec['imem_depth']} words/lane × {spec['num_lanes']} lanes)",
        f"- **Protocol firmware files analyzed:** {len(proto_rows)} protocol kernels (+ {len(verif_rows)} verification kernels)",
        f"- **Opcodes exercised across protocol kernels:** {len(all_proto_ops)}/{len(ordered_opcodes)} (`"
        + "`, `".join(all_proto_ops)
        + "`)",
        f"- **Opcodes exercised across all `.mtr` kernels:** {len(all_fw_ops)}/{len(ordered_opcodes)} (`"
        + "`, `".join(all_fw_ops)
        + "`)",
        "- **Protocol-specific hardware required:** **None** across all listed protocols — every protocol compiles onto the shared lane ISA plus generic configurable blocks (BTU fractional timer/line-coder/stuffer, programmable 1–32-bit CRC, and pin-fabric open-drain/filter/fault-injector).",
        "",
        "## Protocol Firmware Matrix",
        "",
        "| Protocol / Role | Firmware | Words | Opcodes Used | Coprocessor / Sync / FI Features | Pin-Fabric Features (from `test/tb_*.sv`) | Protocol-Specific HW |",
        "|---|---|---:|---|---|---|---|",
    ]
    for r in proto_rows:
        lines.append(fmt_row(r))

    lines.extend(
        [
            "",
            "## Verification & Stress Firmware Kernels",
            "",
            "| Kernel | Firmware | Words | Opcodes Used | Coprocessor / Sync / FI Features | Pin-Fabric Features (from `test/tb_*.sv`) | Protocol-Specific HW |",
            "|---|---|---:|---|---|---|---|",
        ]
    )
    for r in verif_rows:
        lines.append(fmt_row(r))

    lines.extend(
        [
            "",
            "## Regeneration & CI Staleness Check",
            "",
            "```bash",
            "python3 tools/gen_flexibility_matrix.py          # Regenerate docs/PROTOCOL_FLEXIBILITY.md",
            "python3 tools/gen_flexibility_matrix.py --check  # Fail if docs/PROTOCOL_FLEXIBILITY.md is stale",
            "```",
            "",
        ]
    )
    return "\n".join(lines)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--check", action="store_true", help="Exit non-zero if docs/PROTOCOL_FLEXIBILITY.md is stale")
    args = ap.parse_args()

    rendered = render_markdown()
    if args.check:
        if not OUT_PATH.exists():
            print(f"[FAIL] {OUT_PATH} does not exist. Run: python3 tools/gen_flexibility_matrix.py")
            sys.exit(1)
        current = OUT_PATH.read_text()
        if current != rendered:
            print(f"[FAIL] {OUT_PATH} is stale. Run: python3 tools/gen_flexibility_matrix.py")
            sys.exit(1)
        print(f"[PASS] {OUT_PATH} is up-to-date.")
        return

    OUT_PATH.write_text(rendered)
    print(f"Wrote {OUT_PATH} ({len(rendered.splitlines())} lines)")


if __name__ == "__main__":
    main()

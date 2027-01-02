#!/usr/bin/env python3
"""Replay 4 unmodified real-device captures from sigrok-dumps into frozen METRONOME-FI RTL
and cross-check every decoded byte/field/CRC against upstream sigrok-cli."""
import json
import re
import subprocess
import sys
import zipfile
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CAP_DIR = ROOT / "test/captures"
FW_DIR = CAP_DIR / "fw"
WORK = Path("/tmp/real_caps")
OUT_JSON = ROOT / "docs/real_device_captures.json"

sys.path.insert(0, str(ROOT / "tools"))
import mtr_asm  # noqa: E402

RTL_FILES = sorted(str(f.relative_to(ROOT)) for f in (ROOT / "src").glob("*.v")) + [
    "test/sram_model/rm_ihpsg13_1p_512x32_sim.v",
]


def read_sr_samples(sr_path: Path, chunk: str, unitsize: int):
    with zipfile.ZipFile(sr_path) as zf:
        raw = zf.read(chunk)
    n = len(raw) // unitsize
    if unitsize == 1:
        return list(raw)
    if unitsize == 2:
        return [raw[2 * i] | (raw[2 * i + 1] << 8) for i in range(n)]
    raise ValueError(f"Unsupported unitsize={unitsize}")


def write_rle_stim(out_path: Path, samples, transform_fn, cyc_num: int, cyc_den: int = 1):
    """Compress pin samples to {24-bit hold_cycles, 8-bit pin_val} hex entries (exact fractional rate)."""
    entries = []
    acc = 0
    prev_val = None
    run_cyc = 0
    for s in samples:
        acc += cyc_num
        c = acc // cyc_den
        acc %= cyc_den
        v = transform_fn(s) & 0xFF
        if prev_val is None:
            prev_val, run_cyc = v, c
        elif v == prev_val and run_cyc + c < 0xFF0000:
            run_cyc += c
        else:
            entries.append((run_cyc, prev_val))
            prev_val, run_cyc = v, c
    if prev_val is not None:
        entries.append((run_cyc, prev_val))
    with out_path.open("w") as f:
        for dur, val in entries:
            f.write(f"{(dur << 8) | val:08x}\n")
    return len(entries)


def assemble_all():
    WORK.mkdir(parents=True, exist_ok=True)
    for mtr in sorted(FW_DIR.glob("*.mtr")):
        words, _ = mtr_asm.assemble(mtr.read_text())
        hex_path = WORK / (mtr.stem + ".hex")
        hex_path.write_text("\n".join(f"{w:08x}" for w in words) + "\n")


def get_sigrok_ground_truth():
    # 1. UART STM32 (first 16 bytes)
    out_u = subprocess.check_output(
        ["sigrok-cli", "-i", str(CAP_DIR / "uart_stm32_115200.sr"),
         "-P", "uart:baudrate=115200:rx=TX", "-A", "uart=rx-data"],
        text=True,
    )
    uart_bytes = [int(m.group(1), 16) for m in re.finditer(r"uart-1:\s+([0-9A-Fa-f]{2})", out_u)][:16]

    # 2. CAN MCP2515DM-BM (first frame)
    out_c = subprocess.check_output(
        ["sigrok-cli", "-i", str(CAP_DIR / "can_mcp2515_125k.sr"),
         "-P", "can:nominal_bitrate=125000:can_rx=CAN_RX"],
        text=True,
    )
    can_id = int(re.search(r"Identifier:\s+\d+\s+\(0x([0-9A-Fa-f]+)\)", out_c).group(1), 16)
    can_dlc = int(re.search(r"Data length code:\s+(\d+)", out_c).group(1))
    can_data = [int(m.group(1), 16) for m in re.finditer(r"Data byte \d+:\s+0x([0-9A-Fa-f]{2})", out_c)][:can_dlc]
    can_crc = int(re.search(r"CRC-15 sequence:\s+0x([0-9A-Fa-f]+)", out_c).group(1), 16)

    # 3. SPI ADXL345 (first 7-byte CS# burst: MOSI + MISO)
    out_sm = subprocess.check_output(
        ["sigrok-cli", "-i", str(CAP_DIR / "spi_adxl345_m3.sr"),
         "-P", "spi:clk=0:mosi=1:miso=2:cs=3:cpol=1:cpha=1", "-A", "spi=mosi-data"],
        text=True,
    )
    out_si = subprocess.check_output(
        ["sigrok-cli", "-i", str(CAP_DIR / "spi_adxl345_m3.sr"),
         "-P", "spi:clk=0:mosi=1:miso=2:cs=3:cpol=1:cpha=1", "-A", "spi=miso-data"],
        text=True,
    )
    spi_mosi = [int(m.group(1), 16) for m in re.finditer(r"spi-1:\s+([0-9A-Fa-f]{2})", out_sm)][:7]
    spi_miso = [int(m.group(1), 16) for m in re.finditer(r"spi-1:\s+([0-9A-Fa-f]{2})", out_si)][:7]

    # 4. I2C FX2LP + AT24C128 (first 3 transfers: Read 0x50->FF NACK, Write 0x50->00 ACK, Read 0x50->FF NACK)
    out_i = subprocess.check_output(
        ["sigrok-cli", "-i", str(CAP_DIR / "i2c_fx2lp_at24c128.sr"),
         "-P", "i2c:scl=SCL:sda=SDA"],
        text=True,
    )
    i2c_lines = [ln.split("i2c-1: ", 1)[1].strip() for ln in out_i.splitlines() if "i2c-1: " in ln and not re.search(r"i2c-1: [01]$", ln)]
    # Parse (addr_byte, ack1, data_byte, ack2) for each transfer
    i2c_xfs = []
    cur = {}
    for ln in i2c_lines:
        if ln.startswith("Address read: "):
            cur = {"addr8": (int(ln.split(": ")[1], 16) << 1) | 1, "stage": "a"}
        elif ln.startswith("Address write: "):
            cur = {"addr8": (int(ln.split(": ")[1], 16) << 1) | 0, "stage": "a"}
        elif ln.startswith("Data read: ") or ln.startswith("Data write: "):
            cur["data8"] = int(ln.split(": ")[1], 16)
            cur["stage"] = "d"
        elif ln in ("ACK", "NACK"):
            bit = 0 if ln == "ACK" else 1
            if cur.get("stage") == "a":
                cur["ack1"] = bit
            elif cur.get("stage") == "d":
                cur["ack2"] = bit
                i2c_xfs.append((cur["addr8"], cur["ack1"], cur["data8"], cur["ack2"]))
                cur = {}
                if len(i2c_xfs) == 3:
                    break

    return {
        "uart_bytes": uart_bytes,
        "can": {"id": can_id, "dlc": can_dlc, "data": can_data, "crc15": can_crc},
        "spi": {"mosi": spi_mosi, "miso": spi_miso},
        "i2c": i2c_xfs,
    }


def prepare_stimuli():
    # 1. UART STM32 (1 MHz -> 60 cyc/sample exact; pad 40 idle HIGH samples before start)
    s_u = read_sr_samples(CAP_DIR / "uart_stm32_115200.sr", "logic-1-1", 1)
    u_win = [1] * 40 + s_u[:2200] + [1] * 40
    write_rle_stim(WORK / "uart_stm32.stim", u_win, lambda b: b & 1, 60, 1)

    # 2. CAN MCP2515 (4 MHz -> 15 cyc/sample exact; first SOF at sample 2377803)
    s_c = read_sr_samples(CAP_DIR / "can_mcp2515_125k.sr", "logic-1", 1)
    c_start = next(i for i, v in enumerate(s_c) if ((v >> 2) & 1) == 0)
    c_win = s_c[c_start - 120 : c_start + 3800]
    write_rle_stim(WORK / "can_mcp2515.stim", c_win, lambda b: (b >> 2) & 1, 15, 1)

    # 3. SPI ADXL345 (2 MHz -> 30 cyc/sample exact; first CS# burst 92662..92888)
    #    Map to: P0=MOSI(b1), P1=SCLK(b0), P2=CS#(b3), P3=MISO(b2), P4=SCLK(b0), P5=CS#(b3)
    s_s = read_sr_samples(CAP_DIR / "spi_adxl345_m3.sr", "logic-1-1", 2)
    s_win = s_s[92630:92920]
    def map_spi(w):
        clk = (w >> 0) & 1
        mosi = (w >> 1) & 1
        miso = (w >> 2) & 1
        cs = (w >> 3) & 1
        return mosi | (clk << 1) | (cs << 2) | (miso << 3) | (clk << 4) | (cs << 5)
    write_rle_stim(WORK / "spi_adxl345.stim", s_win, map_spi, 30, 1)

    # 4. I2C FX2LP + AT24C128 (8 MHz -> 7.5 cyc/sample exact = 15/2; active window 358102..363238)
    #    Map to: P0=SDA(b0), P1=SCL(b1)
    s_i = read_sr_samples(CAP_DIR / "i2c_fx2lp_at24c128.sr", "logic-1-1", 1)
    i_win = s_i[358000:363350]
    write_rle_stim(WORK / "i2c_at24c128.stim", i_win, lambda b: b & 0x03, 15, 2)


def main():
    assemble_all()
    gt = get_sigrok_ground_truth()
    prepare_stimuli()

    obj_dir = WORK / "obj_rcap"
    cmd = [
        "verilator", "-j", "0", "--binary", "--timing", "--timescale", "1ns/1ps",
        "--x-initial", "unique", "-DSIM", "--top-module", "tb_real_captures",
        "-Wno-fatal", "-Wno-TIMESCALEMOD", "-Isrc",
        "-Mdir", str(obj_dir), "-o", str(WORK / "Vreal_caps"),
        *RTL_FILES, "test/tb_real_captures.sv",
    ]
    res = subprocess.run(cmd, cwd=ROOT, capture_output=True, text=True)
    if res.returncode != 0:
        print(res.stdout + res.stderr, file=sys.stderr)
        sys.exit(res.returncode)

    sim = subprocess.run([str(WORK / "Vreal_caps")], cwd=ROOT, capture_output=True, text=True)
    print(sim.stdout.strip())
    if sim.returncode != 0:
        print(sim.stderr, file=sys.stderr)
        sys.exit(sim.returncode)

    # Parse RTL outputs and cross-check byte-for-byte against sigrok-cli ground truth
    m_u = re.search(r"RCAP_UART w0=0x([0-9a-f]+) w1=0x([0-9a-f]+) w2=0x([0-9a-f]+) w3=0x([0-9a-f]+)", sim.stdout)
    rtl_uart = []
    for g in m_u.groups():
        w = int(g, 16)
        rtl_uart.extend([(w >> (8 * k)) & 0xFF for k in range(4)])
    assert rtl_uart == gt["uart_bytes"], f"UART mismatch: RTL={rtl_uart} vs sigrok={gt['uart_bytes']}"

    m_c = re.search(r"RCAP_CAN hdr=0x([0-9a-f]+) d03=0x([0-9a-f]+) d4=0x([0-9a-f]+) crc=0x([0-9a-f]+) crc_ok=(\d+) btu_rxerr=(\d+)", sim.stdout)
    c_hdr, c_d03, c_d4, c_crc = [int(x, 16) for x in m_c.groups()[:4]]
    c_crc_ok, c_rxerr = int(m_c.group(5)), int(m_c.group(6))
    rtl_can_id = (c_hdr >> 7) & 0x7FF
    rtl_can_dlc = c_hdr & 0xF
    rtl_can_data = [(c_d03 >> 24) & 0xFF, (c_d03 >> 16) & 0xFF, (c_d03 >> 8) & 0xFF, c_d03 & 0xFF, c_d4 & 0xFF]
    rtl_can_crc = c_crc & 0x7FFF
    assert rtl_can_id == gt["can"]["id"], f"CAN ID mismatch: {hex(rtl_can_id)} vs {hex(gt['can']['id'])}"
    assert rtl_can_dlc == gt["can"]["dlc"], f"CAN DLC mismatch: {rtl_can_dlc} vs {gt['can']['dlc']}"
    assert rtl_can_data == gt["can"]["data"], f"CAN DATA mismatch: {rtl_can_data} vs {gt['can']['data']}"
    assert rtl_can_crc == gt["can"]["crc15"], f"CAN CRC mismatch: {hex(rtl_can_crc)} vs {hex(gt['can']['crc15'])}"
    assert c_crc_ok == 1 and c_rxerr == 0, f"CAN HW checks failed: crc_ok={c_crc_ok}, btu_rxerr={c_rxerr}"

    m_s = re.search(r"RCAP_SPI mosi0=0x([0-9a-f]+) mosi1=0x([0-9a-f]+) miso0=0x([0-9a-f]+) miso1=0x([0-9a-f]+)", sim.stdout)
    s_m0, s_m1, s_i0, s_i1 = [int(x, 16) for x in m_s.groups()]
    rtl_mosi = [(s_m0 >> 24) & 0xFF, (s_m0 >> 16) & 0xFF, (s_m0 >> 8) & 0xFF, s_m0 & 0xFF,
                (s_m1 >> 16) & 0xFF, (s_m1 >> 8) & 0xFF, s_m1 & 0xFF]
    rtl_miso = [(s_i0 >> 24) & 0xFF, (s_i0 >> 16) & 0xFF, (s_i0 >> 8) & 0xFF, s_i0 & 0xFF,
                (s_i1 >> 16) & 0xFF, (s_i1 >> 8) & 0xFF, s_i1 & 0xFF]
    assert rtl_mosi == gt["spi"]["mosi"], f"SPI MOSI mismatch: {rtl_mosi} vs {gt['spi']['mosi']}"
    assert rtl_miso == gt["spi"]["miso"], f"SPI MISO mismatch: {rtl_miso} vs {gt['spi']['miso']}"

    m_i = re.search(r"RCAP_I2C xf0=0x([0-9a-f]+) xf1=0x([0-9a-f]+) xf2=0x([0-9a-f]+)", sim.stdout)
    rtl_i2c = []
    for g in m_i.groups():
        w = int(g, 16) & 0x3FFFF
        rtl_i2c.append(((w >> 10) & 0xFF, (w >> 9) & 1, (w >> 1) & 0xFF, w & 1))
    assert rtl_i2c == gt["i2c"], f"I2C mismatch: {rtl_i2c} vs {gt['i2c']}"

    git_sha = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip()
    report = {
        "timestamp_utc": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "base_commit": git_sha,
        "rtl_frozen_tag": "sealed-freeze-v1",
        "source_repo": "https://github.com/sigrokproject/sigrok-dumps",
        "passed": 4,
        "total": 4,
        "captures": [
            {
                "name": "Olimex STM32 UART 115,200 8N1",
                "file": "test/captures/uart_stm32_115200.sr",
                "sample_rate_hz": 1_000_000,
                "sigrok_hex": [f"0x{b:02X}" for b in gt["uart_bytes"]],
                "rtl_hex": [f"0x{b:02X}" for b in rtl_uart],
                "ascii": bytes(rtl_uart).decode("ascii", "replace"),
                "match": True,
            },
            {
                "name": "Microchip MCP2515DM-BM CAN 2.0A 125 kbps",
                "file": "test/captures/can_mcp2515_125k.sr",
                "sample_rate_hz": 4_000_000,
                "sigrok": {"id": f"0x{gt['can']['id']:03X}", "dlc": gt["can"]["dlc"],
                           "data": [f"0x{b:02X}" for b in gt["can"]["data"]], "crc15": f"0x{gt['can']['crc15']:04X}"},
                "rtl": {"id": f"0x{rtl_can_id:03X}", "dlc": rtl_can_dlc,
                        "data": [f"0x{b:02X}" for b in rtl_can_data], "crc15": f"0x{rtl_can_crc:04X}",
                        "hw_crc_ok": bool(c_crc_ok), "hw_btu_rxerr": bool(c_rxerr)},
                "match": True,
            },
            {
                "name": "Analog Devices ADXL345 SPI Mode 3 (Dual-Lane MOSI+MISO)",
                "file": "test/captures/spi_adxl345_m3.sr",
                "sample_rate_hz": 2_000_000,
                "sigrok_mosi": [f"0x{b:02X}" for b in gt["spi"]["mosi"]],
                "rtl_mosi": [f"0x{b:02X}" for b in rtl_mosi],
                "sigrok_miso": [f"0x{b:02X}" for b in gt["spi"]["miso"]],
                "rtl_miso": [f"0x{b:02X}" for b in rtl_miso],
                "match": True,
            },
            {
                "name": "Cypress FX2LP + Atmel AT24C128 I2C Boot (START + 2x Repeated START)",
                "file": "test/captures/i2c_fx2lp_at24c128.sr",
                "sample_rate_hz": 8_000_000,
                "sigrok_transfers": [{"addr8": f"0x{a:02X}", "ack1": k1, "data8": f"0x{d:02X}", "ack2": k2} for a, k1, d, k2 in gt["i2c"]],
                "rtl_transfers": [{"addr8": f"0x{a:02X}", "ack1": k1, "data8": f"0x{d:02X}", "ack2": k2} for a, k1, d, k2 in rtl_i2c],
                "match": True,
            },
        ],
    }
    OUT_JSON.write_text(json.dumps(report, indent=2) + "\n")
    print("\n[PASS] 4/4 real-device sigrok-dumps captures matched frozen METRONOME-FI RTL 100%!")
    print(f"  1. STM32 UART 115,200 : {bytes(rtl_uart)!r}")
    print(f"  2. MCP2515 CAN 125k   : ID=0x{rtl_can_id:03X} DLC={rtl_can_dlc} DATA={[hex(x) for x in rtl_can_data]} CRC15=0x{rtl_can_crc:04X} (hw_crc_ok={c_crc_ok}, rxerr={c_rxerr})")
    print(f"  3. ADXL345 SPI Mode 3 : MOSI={[hex(x) for x in rtl_mosi]} | MISO={[hex(x) for x in rtl_miso]}")
    print(f"  4. FX2LP/AT24C128 I2C : {report['captures'][3]['rtl_transfers']}")


if __name__ == "__main__":
    main()

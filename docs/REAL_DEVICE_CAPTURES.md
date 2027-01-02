# Real-Device Third-Party Capture Verification

To demonstrate that **METRONOME-FI** decodes genuine off-chip silicon traffic—not only self-generated loopback waveforms—four unmodified logic-analyzer captures (`.sr`) from [`sigrokproject/sigrok-dumps`](https://github.com/sigrokproject/sigrok-dumps) are replayed directly into the **frozen `sealed-freeze-v1` RTL** (`src/` untouched) at 60.0 MHz in Verilator, and every decoded byte, header field, ACK/NACK bit, and hardware CRC check is cross-checked programmatically against upstream `sigrok-cli`.

All four `.sr` captures (~15.6 KiB total) are vendored under [`test/captures/`](../test/captures/) with full upstream attribution in [`test/captures/ATTRIBUTION.md`](../test/captures/ATTRIBUTION.md) so the suite runs offline in CI and Codespaces.

## Summary Results (4 / 4 PASS)

| # | Real Physical Hardware | Protocol & Rate | Capture Rate -> 60 MHz Scaling | METRONOME-FI HW Exercised | Verified Payload (`RTL == sigrok-cli`) |
|---|---|---|---|---|---|
| 1 | **Olimex STM32** | UART 115,200 8N1 | 1 MHz (`60` cyc/sample exact) | Fractional BTU NRZ DPLL (`period=520, frac=213/256`, `115,200.06` bps) | `"Hello World!\r\nHe"` (16 bytes exact) |
| 2 | **Microchip MCP2515DM-BM** | CAN 2.0A 125 kbps | 4 MHz (`15` cyc/sample exact) | BTU CAN DPLL (`period=480, ph=300`) + **HW bit-unstuffing** + **HW CRC-15** | `ID=0x222`, `DLC=5`, `DATA=00 11 22 33 44`, `CRC-15=0x66DA` (`crc_ok=1, btu_rxerr=0`) |
| 3 | **Analog Devices ADXL345** | SPI Mode 3 (`CPOL=1, CPHA=1`) | 2 MHz (`30` cyc/sample exact) | **Dual-lane lockstep sniffing** (Lane 0 = MOSI, Lane 1 = MISO) | MOSI `F2 00 00 00 00 00 00` \| MISO `E5 CF FF E9 00 91 FF` (7-byte 3-axis burst) |
| 4 | **Cypress FX2LP + Atmel AT24C128** | I2C EEPROM boot | 8 MHz (`7.5` cyc/sample exact Bresenham) | Edge-triggered `START` + `2× Repeated START` capture | `0xA1 (R 0x50) ACK -> 0xFF NACK`, `0xA0 (W 0x50) ACK -> 0x00 ACK`, `0xA1 (R 0x50) ACK -> 0xFF NACK` |

## Scope & Methodology

- **Frozen RTL:** Executed directly against `sealed-freeze-v1` (`git diff sealed-freeze-v1 -- src/` is empty).
- **Digital Pin Level:** All four captures are real logic-analyzer digital pin traces (e.g., MCP2515 `CAN_RX` digital pin, ADALM2000 SPI capture on ADXL345); analog transceiver PHYs remain external by design.
- **Replay Kernels:** Located in [`test/captures/fw/`](../test/captures/fw/) (`uart_115k_rx.mtr`, `can_125k_5b_rx.mtr`, `spi_m3_sniff.mtr`, `i2c_boot_sniff.mtr`) and assembled on the fly by `tools/mtr_asm.py`.
- **Machine-Readable Proof:** Generated at [`docs/real_device_captures.json`](real_device_captures.json).

## One-Command Reproduction

```bash
python3 tools/run_real_captures.py
```

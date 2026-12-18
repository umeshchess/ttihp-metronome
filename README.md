![](../../workflows/gds/badge.svg) ![](../../workflows/docs/badge.svg) ![](../../workflows/test/badge.svg) ![](../../workflows/fpga/badge.svg)

# METRONOME-FI

**Deterministic 2-Lane Microcoded Protocol Emulator, Inline Silicon Fault Injector & 60 MHz Logic Analyzer ASIC**  
*Target: Tiny Tapeout IHP 130 nm CMOS5L (`ihp-sg13cmos5l`, 8×4 tiles) · Top Module: `tt_um_umeshchess_metronome`*

- [Tiny Tapeout Datasheet (`docs/info.md`)](docs/info.md)
- [ISA Single Source of Truth (`spec/isa.yaml`)](spec/isa.yaml)
- [Pre-RTL Blind Protocol Pool (`docs/blind_protocols.txt`)](docs/blind_protocols.txt)
- [Day-1 RP2350 MicroPython Host Driver (`host/metronome_rp2350.py`)](host/metronome_rp2350.py)

---

## Overview

**METRONOME-FI** is a reprogrammable, cycle-exact protocol emulator built around two lockstep 32-bit microcoded execution lanes backed by **three hardened 512×32 IHP SRAM macros** (6 KB on-chip SRAM total):

- **Lane 0 & Lane 1 (`u_sram_l0`, `u_sram_l1`):** Independent 512×32-bit instruction memories fetching 1 instruction/cycle with zero pipeline hazards, 16-bit countdown timers, 4-deep hardware `CALL`/`RET` stacks, side-set pin control, and CSR-relocatable pin bases so the same compiled binary runs on any pin group.
- **Hardwired Bit-Timing & CRC Coprocessors (`mtr_btu`, `mtr_crc`):** Per-lane fractional baud-rate DPLL, NRZ/NRZI/Manchester line coding, USB/CAN bit-stuffing & unstuffing, and a programmable 1–32-bit reflected/non-reflected CRC engine (verified on IEEE CRC-32, USB CRC-16, and USB CRC-5).
- **Zero-Contention Pin Fabric + Inline Fault Injector (`mtr_pinfab`):** Formally proven open-drain contention freedom (`!(uio_oe[k] && uio_out[k])`), registered output boundaries, 2-FF input synchronizers with optional glitch filtering, and a cycle-exact inline fault injector (bit-flip, stuck-0, stuck-1) triggerable mid-bit via `SYS FAULT`.
- **TAPE 60 MHz Logic Analyzer (`u_sram_tape`, `mtr_tape`):** Dedicated third 512×32 SRAM capturing run-length-encoded (`{delta[12:0], pins[18:0]}`) pin transitions at full 60 MHz with pre-/post-trigger capture and `tools/tape_to_vcd.py` export to GTKWave.

---

## Signed-Off Physical Design (`ihp-sg13cmos5l`, 60.0 MHz)

Measured from LibreLane signoff run `final_signoff_60mhz_v9` (`v1.0-silicon-signed-off`):

| Metric | Value | Notes |
|---|---|---|
| **Footprint / Die Area** | 8×4 TT tiles · **1,225,260 µm²** | Core area: 1,208,170 µm² |
| **Standard Cells** | **38,538 cells** (501,634 µm²) | Core utilization: **61.3%** |
| **Hardened SRAM Macros** | **3× `RM_IHPSG13_1P_512x32_c2_bm_bist`** | 239,160 µm² total (Lane 0, Lane 1, TAPE) |
| **Clock Target** | **60.0 MHz** (16.67 ns period) | Single synchronous clock domain (`clk`) |
| **Worst Setup Slack (Slow)** | **+1.372 ns** (`1.08 V, 125 °C`) | 0 setup violations (`WNS = 0`) |
| **Typical Setup Slack** | **+7.104 ns** (`1.20 V, 25 °C`) | ~104 MHz typical Fmax |
| **Fast Setup Slack** | **+10.394 ns** (`1.32 V, -40 °C`) | 0 setup violations |
| **Worst Hold Slack** | **+0.110 ns** (all corners) | 0 hold violations |
| **Physical Signoff** | **0 DRC · 0 LVS · 0 Antenna** | KLayout DRC + Netgen LVS + TT Precheck clean |

---

## 10 Verified Protocols on Frozen Silicon (Including 5/5 Blind Protocols)

To prove true post-tapeout programmability, five protocols were pre-committed in [`docs/blind_protocols.txt`](docs/blind_protocols.txt) on **Dec 15, 2026** (commit `13f4e31`, before RTL implementation). After freezing silicon at tag `v1.0-silicon-signed-off` (`52171d0`), **all 5 blind protocols plus full-chip 10BASE-T Ethernet** were written purely in `.mtr` assembly with **zero modifications to `src/*.v`**.

| # | Protocol | Firmware | Size | Verification Method (Independent Pin-Level Checker) |
|---|---|---|---:|---|
| 1 | **1 Mbps UART TX + Inline Fault Injection** | `firmware/uart_tx_fi.mtr` | 21 w | Byte 0 clean (`0xA5`), Byte 1 bit-3 flipped (`0x5A → 0x52`) via `SYS FAULT` |
| 2 | **5.00 MHz Full-Duplex SPI Mode 0** | `firmware/spi_master.mtr` | 12 w | Independent SPI slave BFM (`MOSI=0xA5`, `MISO=0x3C`, 12 cyc/bit exact) |
| 3 | **Open-Drain I2C + Clock Stretching** | `firmware/i2c_master.mtr` | 16 w | START/STOP, `0xA6`, ACK=0, 80-cycle slave clock stretch, OD contention check |
| 4 | **1.5 Mbps Low-Speed USB (2-Lane)** | `usb_ls_tx.mtr` / `usb_ls_rx.mtr` | 21 / 19 w | Concurrent L0 TX ↔ L1 RX: NRZI, 6-ones bit-stuffing, CRC-16 (`0xB001`), SE0 EOP + TAPE |
| 5 | **10 Mbps 10BASE-T Ethernet (2-Lane)** | `eth10_tx.mtr` / `eth10_rx.mtr` | 15 / 12 w | Concurrent L0 TX ↔ L1 RX: 6 cyc/bit Manchester + IEEE 802.3 CRC-32 (`0xDEBB20E3`) |
| 6 | **Blind #1 — PS/2 Bidirectional (OD)** | `firmware/ps2_bidir.mtr` | 29 w | 105 µs inhibit + RTS Host TX (`0xED`, odd parity, ACK=0) + Device-clocked RX (`0xFA`) |
| 7 | **Blind #2 — Dallas 1-Wire (OD)** | `firmware/onewire_master.mtr` | 44 w | 480 µs Reset + 70 µs Presence detect + Write (`0xCC`) + Read (`0x5A`) on single DQ pin |
| 8 | **Blind #3 — WS2812B NeoPixel (800 kHz)** | `firmware/ws2812b_tx.mtr` | 21 w | 2× 24-bit GRB pixels (`0xA55A3C`, `0xFF0081`), exact 400/800 ns pulses (`0 ns` jitter), 55 µs latch |
| 9 | **Blind #4 — NEC Infrared (38.02 kHz)** | `firmware/nec_ir_tx.mtr` | 35 w | Raw modulated 38.02 kHz carrier (1/3 duty) + 9 ms/4.5 ms leader + 32-bit frame (`0x9768D42B`) |
| 10 | **Blind #5 — IEEE 1149.1 JTAG TAP** | `firmware/jtag_master.mtr` | 48 w | Full 16-state TAP slave: TLR→RTI→Shift-DR (32-bit `IDCODE=0x14D54001`, TDI=`0xA55A1234`) + 4-bit Shift-IR |

**Concurrent Heterogeneous Dual-Lane Proof (`test/tb_showcase.sv` & `test/test.py`):** Lane 0 executes 5 MHz full-duplex SPI on `uio[3:0]` while Lane 1 simultaneously streams the unmodified `ws2812b_tx.hex` binary relocated onto `uio[4]` via `l1_pincfg`—with **0 cycles of cross-lane jitter**, plus live hot-swapping from 10BASE-T Ethernet into SPI without pulsing `rst_n`.

---

## Verification Matrix (Claims vs. Evidence)

| Layer | Suite / Command | Result | What It Proves |
|---|---|---|---|
| **Formal Proofs (SymbiYosys + Z3)** | `formal/{pinfab_safety,lane_tc1,fifo_integrity,tape_safety}.sby` | **4/4 PASS** (k-induction) | Reset safety, open-drain contention freedom (`!(oe && out)`), non-blocking TC1 determinism, FIFO overflow/underflow bounds, TAPE disarmed write safety |
| **RTL Mutation Testing** | `python3 tools/run_mutation.py` | **5/5 KILLED (100.0%)** | Targeted bugs injected into `mtr_pinfab`, `mtr_lane`, `mtr_fifo`, `mtr_tape`, and `mtr_crc` are all caught automatically |
| **Verilator SV Suites** | `bash tools/run_verify.sh` | **6/6 PASS** (10 protocols) | Generic CRC-5/16/32, BTU loopback, SPI + 3× SRAM + UART-FI, SPI/I2C/USB+TAPE, 5/5 Blind Protocols, 10BASE-T + Concurrent Dual-Lane |
| **Cocotb RTL & Gate-Level (`gl_test`)** | `cd test && make` / CI `gl_test` | **4/4 PASS** | Post-PnR gate-level verification of 3× SRAMs, UART+FI, Open-Drain I2C + clock stretch, 2-Lane USB + TAPE, 10BASE-T Ethernet, and live hot-swap SPI \|\| WS2812B |

---

## Memory Map & Pinout Summary

Host interface is **Mode-0 SPI** (`ui_in[0]=CS_N`, `ui_in[1]=SCK <= 5 MHz`, `ui_in[2]=MOSI`, `uo_out[0]=MISO`). Commands: `0x00` Read32 (with 1 dummy byte), `0x80` Write32, `0xC0` Burst-Write (auto-incrementing SRAM loader).

| Address Range | Target | Description |
|---|---|---|
| `0x0000` | `CHIP_ID` | Read-only `0x4D540100` (`"MT"` v1.0) |
| `0x0001`–`0x0007` | Global Control | Run/clear lanes (`0x0001`), OD & glitch filter enables (`0x0002`), Lane 1 pin ownership (`0x0003`), Fault injector config (`0x0004`), Status/halt/cycle counter/XLANE IRQ (`0x0005`–`0x0007`) |
| `0x0010`–`0x0013` | TAPE Control | Arm/clear/post-count/trigger mode (`0x0010`), trigger mask/value (`0x0011`–`0x0012`), status & pointers (`0x0013`) |
| `0x1000`–`0x100E` | Lane 0 CSRs | `PINCFG`, `SHFCFG`, `TX_FIFO` (`0x1002`), `RX_FIFO` (`0x1003`), status/debug X/Y, `BTUCFG0/1`, `CRC_*` |
| `0x1100`–`0x110E` | Lane 1 CSRs | Identical register map for Lane 1 |
| `0x4000`–`0x41FF` | `u_sram_l0` | Lane 0 512×32 instruction SRAM |
| `0x5000`–`0x51FF` | `u_sram_l1` | Lane 1 512×32 instruction SRAM |
| `0x8000`–`0x81FF` | `u_sram_tape` | TAPE 512×32 60 MHz capture SRAM |

---

## Quickstart

### 1. Run Full Verification Suite (Formal + 10-Protocol Verilator + Mutation + Cocotb)

```bash
bash tools/run_verify.sh          # 4/4 SymbiYosys k-induction + 6/6 Verilator SV suites
python3 tools/run_mutation.py     # 5/5 targeted RTL mutation kill check
(cd test && make clean && make)   # 4/4 cocotb RTL/GL suite
```

### 2. Assemble Any Protocol Firmware with Pad-Aware Timing Report

```bash
python3 tools/mtr_asm.py firmware/ws2812b_tx.mtr
```

### 3. Day-1 Silicon Bring-Up on the Tiny Tapeout RP2350 Demo Board

Copy `host/metronome_rp2350.py` and `firmware/*.hex` onto the RP2350 board, then run on the MicroPython REPL:

```python
import metronome_rp2350 as mtr

m = mtr.Metronome()
m.boot(clk_hz=60_000_000)         # Sets RP2350 to 120 MHz -> exact 60.0 MHz /2 PWM clock
m.selftest()                      # Verifies 0x4D540100 ID + all 3x 512x32 SRAM macros
m.demo_uart_fi()                  # 1 Mbps UART on uio[0]: 0xA5 clean, 0x52 bit-3 faulted
m.demo_usb_ls_tape("usb.hex")     # 1.5 Mbps USB loopback + live 60 MHz TAPE capture
```

Convert any captured TAPE dump to a GTKWave waveform:

```bash
python3 tools/tape_to_vcd.py usb.hex usb.vcd 60.0
gtkwave usb.vcd
```

---

## Known Limits & Design Trade-Offs

- **Tiny Tapeout Mux & Pad Round-Trip (~10 ns):** External I/O traverses the TT multiplexer and IHP pads (~10 ns round-trip), plus 1 registered output flop and 2-FF input synchronizer (+3 cycles total internal latency). High-speed synchronous slave/master protocols account for this via the pad-aware report in `tools/mtr_asm.py` (e.g., 5 MHz SPI samples MISO cleanly after settling).
- **BTU Pad Release on Firmware Hot-Swap:** `SYS BTU_CTL, 1` engages the BTU's dedicated pad override (`tx_drive_en`). Because soft lane clear (`REG_CTRL[17:16]`) resets lane state without resetting BTU `tx_drive_en`, BTU-based programs should execute `SYS BTU_CTL, 2` before `SYS HALT` (as in `firmware/eth10_tx.mtr`) if hot-swapping to a bit-banged protocol without pulsing `rst_n`.
- **Single Clock Domain & 4-Deep Call Stack:** Both lanes, host SPI (oversampled at `<= 5 MHz`), and TAPE share one 60 MHz clock domain to guarantee lockstep determinism and avoid CDC metastability. Hardware `CALL`/`RET` nesting is bounded to 4 levels (overflow/underflow flagged in lane status).
- **External Analog / Electrical Front-Ends:** Digital 3.3 V CMOS pads require standard external Pmod passives for analog or open-drain electrical compliance (4.7 kΩ pull-ups for I2C/1-Wire/PS/2, 1.5 kΩ + 22 Ω series resistors for Low-Speed USB, transformer/comparator for 10BASE-T Ethernet).

---

## Transparency & AI Tooling Disclosure

Architecture design, ISA definition, RTL authoring, formal assertion design, physical floorplanning/timing closure on IHP CMOS5L, and protocol firmware engineering were directed and verified by the author using open-source EDA tooling (Yosys, SymbiYosys/Z3, Verilator, Icarus Verilog, cocotb, LibreLane, OpenROAD, KLayout). LLM assistance was used iteratively for testbench scaffolding, documentation editing, and debugging physical design and verification scripts; every claim, timing metric, formal proof, and protocol test in this repository is backed by reproducible automated checks executed against the signed-off RTL and gate-level netlist.

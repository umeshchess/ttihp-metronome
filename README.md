![](../../workflows/gds/badge.svg) ![](../../workflows/docs/badge.svg) ![](../../workflows/test/badge.svg) ![](../../workflows/verify/badge.svg)

# METRONOME-FI

**Deterministic 2-Lane Microcoded Protocol Emulator, Inline Hardware Fault Injector & 60 MHz Logic Analyzer ASIC**  
*Target: Tiny Tapeout IHP 130 nm CMOS5L (`ihp-sg13cmos5l`, 8×4 tiles) · Top Module: `tt_um_umeshchess_metronome`*

- [Architecture, PIO/PRU Comparison & ISA Limits (`docs/ARCHITECTURE.md`)](docs/ARCHITECTURE.md)
- [Verification, Formal Proofs & Mutation Triage (`docs/VERIFICATION.md`)](docs/VERIFICATION.md)
- [Programming Guide: New Protocol in 15 Lines (`docs/PROGRAMMING_GUIDE.md`)](docs/PROGRAMMING_GUIDE.md)
- [AI Tooling Disclosure (`docs/AI_USE.md`)](docs/AI_USE.md) · [Datasheet (`docs/info.md`)](docs/info.md) · [ISA Spec (`spec/isa.yaml`)](spec/isa.yaml) · [Blind Pool (`docs/blind_protocols.txt`)](docs/blind_protocols.txt) · [RP2350 Driver (`host/metronome_rp2350.py`)](host/metronome_rp2350.py)

![METRONOME-FI Top-Level Architecture](docs/img/architecture.svg)

---

## Overview

**METRONOME-FI** is a reprogrammable, cycle-exact protocol emulator built around two lockstep 32-bit microcoded execution lanes backed by **three hardened 512×32 IHP SRAM macros** (6 KB on-chip SRAM total):

- **Lane 0 & Lane 1 (`u_sram_l0`, `u_sram_l1`):** Independent 512×32-bit instruction memories fetching 1 instruction/cycle with zero pipeline hazards, 16-bit countdown timers, 4-deep hardware `CALL`/`RET` stacks, side-set pin control, and CSR-relocatable pin bases so the same compiled binary runs on any pin group.
- **Hardwired Bit-Timing & CRC Coprocessors (`mtr_btu`, `mtr_crc`):** Per-lane Bresenham fractional baud-rate DPLL, NRZ/NRZI/Manchester line coding, USB/CAN bit-stuffing & unstuffing, and a programmable 1–32-bit reflected/non-reflected CRC engine (verified on IEEE CRC-32, USB CRC-16, CAN CRC-15, and USB CRC-5).
- **Zero-Contention Pin Fabric + Inline Fault Injector (`mtr_pinfab`):** Formally proven open-drain contention freedom (`!(uio_oe[k] && uio_out[k])`), registered output boundaries, 2-FF input synchronizers with optional 3-tap majority glitch filtering, inline pin bridging, and a cycle-exact fault injector (bit-flip, stuck-0, stuck-1) triggerable mid-bit via `SYS FAULT` or host CSR.
- **TAPE 60 MHz Logic Analyzer (`u_sram_tape`, `mtr_tape`):** Dedicated third 512×32 SRAM capturing run-length-encoded (`{delta[12:0], pins[18:0]}`) pin transitions at full 60 MHz with immediate/pattern/fault/`TRACE_MARK` triggers and `tools/tape_to_vcd.py` export to GTKWave and `sigrok-cli`.

---

## Signed-Off Physical Design (`ihp-sg13cmos5l`, 60.0 MHz)

![METRONOME-FI GDS Layout](docs/img/gds_layout.png)

Measured directly from CI signoff run **`50403208415`** (commit `74d87a4`, current RTL including the `pulse_clear` BTU hot-swap fix; `gds`, `precheck`, `viewer`, and `gl_test` all green):

| Metric | Value | Notes |
|---|---|---|
| **Footprint / Die Area** | 8×4 TT tiles · **1,225,260 µm²** | Core area: 1,208,170 µm² |
| **Standard Cells** | **38,594 cells** (500,920 µm²) | Core utilization: **61.26%** (`2,336` sequential cells) |
| **Hardened SRAM Macros** | **3× `RM_IHPSG13_1P_512x32_c2_bm_bist`** | 239,160 µm² total (Lane 0, Lane 1, TAPE) |
| **Clock Target** | **60.0 MHz** (16.67 ns period) | Single synchronous clock domain (`clk`) |
| **Worst Setup Slack (Slow)** | **+1.543 ns** (`1.08 V, 125 °C`) | **66.11 MHz** worst-case Fmax (`WNS = 0`, 0 violations) |
| **Typical Setup Slack** | **+7.200 ns** (`1.20 V, 25 °C`) | **105.59 MHz** typical Fmax |
| **Fast Setup Slack** | **+10.367 ns** (`1.32 V, -40 °C`) | **158.66 MHz** fast Fmax |
| **Worst Hold Slack** | **+0.105 ns** (all corners) | 0 hold violations |
| **Physical Signoff** | **0 DRC · 0 LVS · 0 Antenna** | KLayout DRC + Netgen LVS + TT Precheck clean |

---

## 12 Verified Protocols (Including 5/5 Blind Protocols & Target Roles)

Five blind protocols were pre-committed in [`docs/blind_protocols.txt`](docs/blind_protocols.txt) on **Dec 15, 2026** (commit `13f4e31`, before RTL implementation) and implemented purely in `.mtr` assembly with zero protocol-specific ISA changes (only one subsequent 4-line `pulse_clear` bug fix in `src/project.v` for BTU hot-swapping, after which GDS/STA/precheck/GL were re-run). In addition to initiator/master modes, UART, SPI, and I2C are also verified in **target/slave roles** via concurrent 2-lane loopback, and 12 protocol captures are independently decoded from TAPE SRAM by third-party **`sigrok-cli`** protocol decoders.

| # | Protocol | Firmware | Size | Independent Verification (Pin BFM + `sigrok-cli` / GL) |
|---|---|---|---:|---|
| 1 | **1 Mbps UART TX/RX + Inline Fault Injection** | `uart_tx_fi.mtr` / `uart_rx.mtr` | 21 / 12 w | Byte 0 clean (`0xA5`), Byte 1 bit-3 flipped (`0x5A → 0x52`), L0↔L1 RX target, `sigrok-cli`, GL |
| 2 | **5.00 MHz Full-Duplex SPI (Modes 0–3 + Slave)** | `spi_master.mtr` / `spi_slave.mtr` | 12 / 14 w | All 4 CPOL/CPHA modes + L0↔L1 SPI Slave target (`0xA5`/`0x3C`), `sigrok-cli`, GL |
| 3 | **Open-Drain I2C Master/Target + Clock Stretch** | `i2c_master.mtr` / `i2c_target.mtr` | 16 / 22 w | START/STOP, `0xA6`, ACK=0, 80-cyc stretch, L0↔L1 target, OD safety, `sigrok-cli`, GL |
| 4 | **1.5 Mbps Low-Speed USB (2-Lane)** | `usb_ls_tx.mtr` / `usb_ls_rx.mtr` | 21 / 19 w | Bidirectional L0↔L1: NRZI, 6-ones stuffing, CRC-16 (`0xB001`), SE0 EOP + TAPE + `sigrok-cli`, GL |
| 5 | **10 Mbps 10BASE-T Ethernet (2-Lane)** | `eth10_tx.mtr` / `eth10_rx.mtr` | 15 / 12 w | Bidirectional L0↔L1: 6 cyc/bit Manchester + IEEE 802.3 CRC-32 (`0xDEBB20E3`), GL |
| 6 | **CAN 2.0A 1.00 Mbps (BTU Stuff + CRC-15)** | `can_tx.mtr` / `can_rx.mtr` | 21 / 20 w | Bidirectional L0↔L1: 5-identical-bit CAN stuffing, ID=`0x123`, DLC=2, `0xA500`, CRC-15, `sigrok-cli`, GL |
| 7 | **ARM SWD Master (Bidirectional Turnaround)** | `swd_master.mtr` | 30 w | DPIDR Read (`REQ=0xA5`, `ACK=001`, `RDATA=0x2BA01477`, odd parity), `sigrok-cli`, GL |
| 8 | **Blind #1 — PS/2 Bidirectional (OD)** | `ps2_bidir.mtr` | 29 w | 105 µs inhibit + RTS Host TX (`0xED`, odd parity, ACK=0) + Dev RX (`0xFA`), `sigrok-cli`, GL |
| 9 | **Blind #2 — Dallas 1-Wire (OD)** | `onewire_master.mtr` | 44 w | 480 µs Reset + Presence + Write (`0xCC`) + Read (`0x5A`) on single DQ pin, `sigrok-cli`, GL |
| 10 | **Blind #3 — WS2812B NeoPixel (800 kHz)** | `ws2812b_tx.mtr` | 21 w | 2× 24-bit GRB (`0xA55A3C`, `0xFF0081`), exact 400/800 ns (`0 ns` jitter), relocated on L1, GL |
| 11 | **Blind #4 — NEC Infrared (38.02 kHz)** | `nec_ir_tx.mtr` | 35 w | Full 68 ms modulated frame (`0x9768D42B`) in Verilator + 38.02 kHz 0-jitter carrier check in GL |
| 12 | **Blind #5 — IEEE 1149.1 JTAG TAP** | `jtag_master.mtr` | 48 w | Full 16-state TAP: Shift-DR (`IDCODE=0x14D54001`, `TDI=0xA55A1234`) + Shift-IR (`0x5`), `sigrok-cli`, GL |

**Concurrent Heterogeneous Dual-Lane Proof (`test/tb_showcase.sv` & `test/test.py`):** Lane 0 executes 5 MHz full-duplex SPI on `uio[3:0]` while Lane 1 simultaneously streams unmodified `ws2812b_tx.hex` relocated onto `uio[4]` via `l1_pincfg` with **0 cycles of cross-lane jitter**, plus live firmware hot-swapping from 10BASE-T/CAN into SPI/SWD via `pulse_clear` without pulsing `rst_n`.

---

## Verification Matrix (Claims vs. Evidence)

![Real TAPE 60 MHz Logic Analyzer Waveforms](docs/img/waveforms_tape.svg)

| Layer | Suite / Command | Result | What It Proves |
|---|---|---|---|
| **Formal Proofs (SymbiYosys + Z3)** | `formal/{pinfab_safety,lane_tc1,fifo_integrity,tape_safety}.sby` (CI `verify`) | **4/4 PASS** (k-induction) | Unbounded basecase + k-induction proofs: reset safety, open-drain contention freedom (`!(oe && out)`), TC1 determinism, FIFO bounds, TAPE disarmed write safety |
| **Differential ISA Fuzzing** | `python3 tools/run_isa_fuzz.py 1000 20261219 --seeds 10` (CI `verify`) | **1,500,000 cycles PASS** | 10,000 programs across 10 seeds covering **all 16 opcodes** (incl. `CRC`, `TXB`, `RXB`, `XLANE`, `SYS FAULT`) + sideband command outputs vs. golden Python ISS (`docs/isa_fuzz_report.json`) |
| **Third-Party Protocol Decoders** | `python3 tools/run_sigrok_verify.py` (CI `verify`) | **12/12 PASS** | On-chip TAPE SRAM dumps exported to VCD and decoded cleanly by upstream `sigrok-cli` |
| **Targeted Formal+SV Mutation** | `python3 tools/run_mutation.py` (CI `verify`) | **5/5 KILLED (100%)** | Hand-crafted safety/timing bugs in `mtr_pinfab`, `mtr_lane`, `mtr_fifo`, `mtr_tape`, `mtr_crc` |
| **Whole-RTL Yosys Mutation + Equivalence Triage** | `tools/run_yosys_mutate.py` + `tools/triage_survivors.py` (CI nightly) | **52.5% raw (105/200)** · **62.9% excl. equiv (105/167)** | Baseline 28.0% → 52.5% after `tb_mut_killer.sv`; Yosys `equiv_make`/`equiv_induct` triaged all 95 survivors (0 timeouts) into **33 `proven_equivalent`** and **62 `non_equivalent_test_gap`** (`docs/yosys_mutation_200.json`) |
| **Verilator SV Suites** | `bash tools/run_verify.sh` (CI `verify`) | **8/8 PASS** | Generic CRC, BTU loopback, Top/SRAM/UART-FI, SPI/I2C/USB+TAPE, Rubric targets/CAN/SWD, Dual-lane symmetry/CSR killer, 10BASE-T + concurrent dual-lane, 5/5 Blind Protocols |
| **Cocotb RTL & Gate-Level (`gl_test`)** | `cd test && make` / CI `gds` (`gl_test`) | **9/9 PASS** | Post-PnR gate-level verification of 3× SRAMs, UART+FI/RX, SPI Master/Slave, I2C+stretch, USB+TAPE, 10BASE-T, WS2812B, JTAG, PS/2, 1-Wire, NEC 38 kHz carrier, CAN 2.0A, and `pulse_clear` hot-swap into ARM SWD |

---

## Memory Map & Pinout Summary

Host interface is **Mode-0 SPI** (`ui_in[0]=CS_N`, `ui_in[1]=SCK <= 5 MHz`, `ui_in[2]=MOSI`, `uo_out[0]=MISO`). Commands: `0x00` Read32 (with 1 dummy byte), `0x80` Write32, `0xC0` Burst-Write (auto-incrementing SRAM loader).

| Address Range | Target | Description |
|---|---|---|
| `0x0000` | `CHIP_ID` | Read-only `0x4D540100` (`"MT"` v1.0) |
| `0x0001`–`0x0007` | Global Control | Run/step/clear lanes (`0x0001`), OD & glitch filter enables (`0x0002`), Lane 1 pin ownership (`0x0003`), Bridge & fault injector (`0x0004`), Status/halt/cycle counter/XLANE IRQ (`0x0005`–`0x0007`) |
| `0x0010`–`0x0013` | TAPE Control | Arm/clear/post-count/trigger mode (`0x0010`), trigger mask/value (`0x0011`–`0x0012`), status & pointers (`0x0013`) |
| `0x1000`–`0x100E` | Lane 0 CSRs | `PINCFG`, `SHFCFG`, `TX_FIFO` (`0x1002`), `RX_FIFO` (`0x1003`), status/debug X/Y, `BTUCFG0/1`, `CRC_*` |
| `0x1100`–`0x110E` | Lane 1 CSRs | Identical register map for Lane 1 |
| `0x4000`–`0x41FF` | `u_sram_l0` | Lane 0 512×32 instruction SRAM |
| `0x5000`–`0x51FF` | `u_sram_l1` | Lane 1 512×32 instruction SRAM |
| `0x8000`–`0x81FF` | `u_sram_tape` | TAPE 512×32 60 MHz capture SRAM |

---

## Quickstart

### 1. Run Full Verification Suite

```bash
bash tools/run_verify.sh                                        # 4/4 Formal + 8/8 Verilator + 5/5 Mutation + ISA Fuzz
python3 tools/run_sigrok_verify.py                              # 12/12 independent sigrok-cli TAPE decodes
python3 tools/run_isa_fuzz.py 1000 20261219 --seeds 10          # 1.5M-cycle all-16-opcode differential fuzzer
(cd test && make clean && make)                                 # 9/9 cocotb RTL/GL suite
python3 tools/run_yosys_mutate.py --count 200 --seed 20261219   # Whole-RTL 200-mutant Yosys campaign
```

### 2. Assemble & Simulate Any Protocol Firmware

```bash
python3 tools/mtr_asm.py firmware/ws2812b_tx.mtr
python3 tools/mtr_run.py firmware/spi_master.mtr --tx 0xA5000000 --set-cnt 3 --ss-base 1 --ss-cnt 1 --pins 0,1,2
```

### 3. Day-1 Hardware Bring-Up on the Tiny Tapeout RP2350 Demo Board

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

See [Section 4 of `docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md#4-what-this-isa-cannot-do-architectural-limits) for the full breakdown. In short:
- **Pad & TT Mux Round-Trip (~10 ns + 3 internal cycles):** Caps synchronous slave turnaround clocks (5 MHz SPI closes cleanly; 25 MHz single-edge SPI slave does not).
- **4-Deep Call Stack & 512 Instructions/Lane:** No recursion, no general-purpose data RAM, and host SPI is capped at `<= 5 MHz` (frame-level protocol/FI lab, not a bulk DMA streaming engine).
- **External Electrical Front-Ends:** Digital 3.3 V CMOS pads require standard external Pmod passives/transceivers for open-drain (4.7 kΩ pull-ups), Low-Speed USB, CAN, 10BASE-T Ethernet, and 5 V WS2812B/IR LEDs.
- **Gate-Level NEC IR Duration:** Full 68 ms frame (~4.05M cycles) is verified in Verilator (`tb_blind_protocols.sv`), while Icarus gate-level (`test_gl_nec_ir_38khz_carrier`) validates exact 38.02 kHz / 33.3% duty carrier synthesis on unmodified `nec_ir_tx.hex` to keep CI `gl_test` runtime compact.

---

## Transparency & AI Tooling Disclosure

See [`docs/AI_USE.md`](docs/AI_USE.md) for a detailed breakdown of what was generated with LLM assistance, what was hand-directed and verified, and the concrete bugs (including the `pulse_clear` BTU hot-swap bug and the 28%→52.5% mutation test blind spots) that independent verification caught.

![](../../workflows/gds/badge.svg) ![](../../workflows/docs/badge.svg) ![](../../workflows/test/badge.svg) ![](../../workflows/verify/badge.svg) [![Open in GitHub Codespaces](https://github.com/codespaces/badge.svg)](https://codespaces.new/umeshchess/ttihp-metronome?quickstart=1)

# METRONOME-FI

**Deterministic 2-Lane Microcoded Protocol Emulator, Inline Hardware Fault Injector & 60 MHz Logic Analyzer ASIC**  
*Target: Tiny Tapeout IHP 130 nm CMOS5L (`ihp-sg13cmos5l`, 8×4 tiles) · Top Module: `tt_um_umeshchess_metronome`*

### Reviewer Quick-Check (Competition Criteria -> Evidence)
- **Flexibility:** **15 protocols** across 5 line codes (NRZ, NRZI, Manchester, PWM-duty, open-drain) on frozen `src/` — including **5/5** pre-committed blind (`docs/blind_protocols.txt`) and **3/3** post-freeze sealed protocols drawn via Bitcoin block `982303` (`docs/SEALED_ROUND_RESULTS.md`).
- **Protocols:** UART+FI, SPI Modes 0–3 (M/S), I2C (M/S+stretch), **1.5 Mbps USB LS**, **10 Mbps 10BASE-T**, **1 Mbps CAN 2.0A**, ARM SWD, PS/2, 1-Wire, WS2812B, NEC IR, JTAG TAP, SENT, DShot600, Modbus-RTU (`docs/PROTOCOL_FLEXIBILITY.md`).
- **Uniqueness:** **60.0 MHz** closed silicon (`+1.543 ns` slow slack) with **3× hardened 512×32 SRAMs** (2 autonomous lanes + 60 MHz TAPE logic analyzer) and an **inline cycle-exact hardware fault injector** swept across CAN, USB LS, and 10BASE-T (`docs/FLAGSHIP_FI_SWEEP.md`).
- **Design & Verification:** 0 DRC/0 LVS + post-PnR `gl_test`, 4/4 SymbiYosys k-induction proofs, 1.5M-cycle all-16-opcode ISA fuzzer, upstream `sigrok-cli` decodes + **4/4 real-device `sigrok-dumps` captures** (`docs/REAL_DEVICE_CAPTURES.md`), and 6-seed Yosys mutation + real-SRAM CEX replay (`docs/VERIFICATION.md`).

```bash
# Reproduce in GitHub Codespaces (or locally after `bash tools/bootstrap_tools.sh`):
bash tools/run_verify.sh                      # 4/4 Formal + 11/11 Verilator + 5/5 Mutations + ISA Fuzz
python3 tools/run_multiprotocol_fi.py         # USB LS + 10BASE-T inline HW FI sweeps (+ sigrok-cli)
python3 tools/run_sealed_protocols.py         # 3/3 BTC-982303 sealed protocols on frozen src/
```

- [**Flagship Demo: 53-Bit CAN 2.0A Hardware Fault-Injection Sweep (`docs/FLAGSHIP_FI_SWEEP.md`)**](docs/FLAGSHIP_FI_SWEEP.md)
- [**Complete 16-Opcode ISA & CSR Reference (`docs/ISA_REFERENCE.md`)**](docs/ISA_REFERENCE.md) *(auto-generated from [`spec/isa.yaml`](spec/isa.yaml))*
- [Architecture, PIO/PRU Comparison & ISA Limits (`docs/ARCHITECTURE.md`)](docs/ARCHITECTURE.md)
- [**Protocol Flexibility Matrix (`docs/PROTOCOL_FLEXIBILITY.md`)**](docs/PROTOCOL_FLEXIBILITY.md) *(auto-generated from `spec/isa.yaml` + `firmware/*.mtr`, checked in CI)*
- [Verification, Formal Proofs, 1.5M-Cycle Fuzz & Six-Seed Mutation Audit (`docs/VERIFICATION.md`)](docs/VERIFICATION.md)
- [**Real-Device Third-Party Captures: STM32 UART, MCP2515 CAN, ADXL345 SPI, FX2LP I2C (`docs/REAL_DEVICE_CAPTURES.md`)**](docs/REAL_DEVICE_CAPTURES.md)
- [Programming Guide: New Protocol in 15 Lines (`docs/PROGRAMMING_GUIDE.md`)](docs/PROGRAMMING_GUIDE.md) · [AI Disclosure (`docs/AI_USE.md`)](docs/AI_USE.md) · [Datasheet (`docs/info.md`)](docs/info.md)

---

## Flagship Experiment: Closed-Loop Hardware Fault-Injection Sweep

**METRONOME-FI** integrates two lockstep microcoded lanes, per-lane hardwired bit-timing/stuffing/CRC engines, an **inline cycle-exact hardware fault injector** (`mtr_pinfab`), and a **dedicated 60 MHz logic analyzer SRAM** (`TAPE`) in one chip—keeping initiator and receiver firmware identical between clean and faulted runs, injecting cycle-exact pad-level faults in hardware, and capturing the resulting 60 MHz pin transitions on-chip for external decoding.

![METRONOME-FI Flagship CAN 2.0A Single-Bit Fault-Injection Sweep](docs/img/fi_sweep.svg)

**Flagship Result (`python3 tools/run_fi_sweep.py`, [`docs/FLAGSHIP_FI_SWEEP.md`](docs/FLAGSHIP_FI_SWEEP.md)):**
- **Exp A (Single-Bit Sweep):** Swept a 54-cycle (900 ns) inline hardware bit-flip across all **53 physical wire bits** of a 1.00 Mbps CAN 2.0A frame (`ID=0x123`, `DLC=2`, `DATA=0xA500`, `CRC-15=0x2DA2`, including **2 dynamic hardware stuff bits**) while Lane 1 ran unmodified `firmware/can_rx.hex` (**52/52 protected bits caught**, 0 silent corruptions).
- **Exp B (Width × Phase Glitch Sweep):** 154 points (77 filter-OFF vs. 77 filter-ON) varying pulse width and sample-point phase; 3-tap glitch filter rejected the 1-cycle glitch (`1 → 0` hits, `24 → 23` total hits).
- **Exp C (Burst & Dual-Bit Faults):** **147/147** multi-bit burst faults (`131` CRC-15, `16` Stuff+CRC) and **20/20** dual-bit faults (`14` CRC-15, `6` Stuff+CRC) caught with **0 escapes** (shared 60.0 MHz clock domain).
- **Exp D (Bit-Rate Mismatch Tolerance):** Swept programmed RX vs. TX Bresenham bit-time divisors across `-12%..+15%` on the shared 60.0 MHz clock (not oscillator skew): **12/19** clean frames decoded (`-8%..+10%`, incl. all `±1%, ±2%, ±3%, ±5%`; first failure at **`-9%`** and **`+11%`**), and **19/19** faulted runs caught with **0 escapes** (wider than ISO 11898's SJW-clamped ~1.58% spec because `mtr_btu.v` hard-resets `rx_cnt` on every edge; see `docs/FLAGSHIP_FI_SWEEP.md`).
- **52 / 52 (100.0%)** of CRC/stuff-protected bits were caught by Lane 1 hardware: **45** by CRC-15 alone, **6** by both bit-stuffing and CRC-15, and **1** (`bit 17`, a hardware stuff bit) caught **exclusively by `btu_rxerr`** while `crc_ok` stayed `1`—experimentally demonstrating why ISO 11898 requires both mechanisms. Bit `52` (the unprotected CRC delimiter) passed `crc_ok=1, btu_rxerr=0` as expected.
- All **54** runs (baseline + 53 faults) were captured in **TAPE 60 MHz SRAM** and independently decoded with upstream **`sigrok-cli -P can`** (43 `CORRUPT_FRAME`, 10 `PROTO_ERR` across all 53 faulted bits, plus 1 clean baseline).
- **Exp E (Multi-Protocol Generalization — `python3 tools/run_multiprotocol_fi.py`, `docs/fi_sweep_multiprotocol.json`):** Extended the same hardware FI + TAPE workflow to **Low-Speed USB 1.5 Mbps** (`58/58` single-bit, `144/144` bursts caught; clean `DATA0 [ FF FF 3C ] CRC16: 0xEEFF` decoded by upstream `sigrok-cli -P usb_signalling,usb_packet`) and **10BASE-T Ethernet 10 Mbps** (`63/64` single-bit—bit 0 1-bit slip without SFD retained residue `0xDEBB20E3`—and `186/186` bursts caught; no upstream `libsigrokdecode` 10BASE-T decoder).

---

## Architecture Overview

![METRONOME-FI Top-Level Architecture](docs/img/architecture.svg)

**METRONOME-FI** pairs two 32-bit microcoded execution lanes with **three hardened 512×32 IHP SRAM macros** (6 KB on-chip SRAM):

- **Lane 0 & Lane 1 (`u_sram_l0`, `u_sram_l1`):** Independent 512×32-bit instruction memories fetching 1 instruction/cycle with zero pipeline hazards, 16-bit countdown timers, 4-deep hardware `CALL`/`RET` stacks, side-set pin control, and CSR-relocatable pin bases. Full encoding & semantics in [`docs/ISA_REFERENCE.md`](docs/ISA_REFERENCE.md).
- **Hardwired Bit-Timing & CRC Coprocessors (`mtr_btu`, `mtr_crc`):** Per-lane Bresenham fractional baud-rate DPLL, NRZ/NRZI/Manchester line coding, USB/CAN bit-stuffing & unstuffing, and a programmable 1–32-bit reflected/non-reflected CRC engine (IEEE CRC-32, USB CRC-16, CAN CRC-15, USB CRC-5).
- **Zero-Contention Pin Fabric + Inline Fault Injector (`mtr_pinfab`):** Formally proven open-drain contention freedom (`!(uio_oe[k] && uio_out[k])`), registered output boundaries, 2-FF input synchronizers with optional 3-tap majority glitch filtering, inline pin bridging, and a cycle-exact fault injector (bit-flip, stuck-0, stuck-1).
- **TAPE 60 MHz Logic Analyzer (`u_sram_tape`, `mtr_tape`):** Dedicated third 512×32 SRAM capturing run-length-encoded (`{delta[12:0], pins[18:0]}`) pin transitions at 60 MHz with immediate/pattern/fault/`TRACE_MARK` triggers and `tools/tape_to_vcd.py` export to GTKWave and `sigrok-cli`.

---

## Signed-Off Physical Design (`ihp-sg13cmos5l`, 60.0 MHz)

![METRONOME-FI GDS Layout](docs/img/gds_layout.png)

Measured from CI signoff run **`50403208415`** (`74d87a4`, current frozen `src/` RTL; re-confirmed green on `8e1ebe1` CI run **`52798711237`** with `gds`, `precheck`, `viewer`, and `gl_test` all passing):

| Metric | Value | Notes |
|---|---|---|
| **Footprint / Die Area** | 8×4 TT tiles · **1,225,260 µm²** | Core area: 1,208,170 µm² |
| **Standard Cells & Utilization** | **38,594 cells** (500,920 µm²; `2,336` sequential) | **61.26%** = (500,920 µm² std cells + 239,160 µm² SRAM macros) / 1,208,170 µm² core |
| **Hardened SRAM Macros** | **3× `RM_IHPSG13_1P_512x32_c2_bm_bist`** | 239,160 µm² total (Lane 0, Lane 1, TAPE) |
| **Clock Target** | **60.0 MHz** (16.67 ns period) | Single synchronous clock domain (`clk`) |
| **Worst Setup Slack (Slow)** | **+1.543 ns** (`1.08 V, 125 °C`) | **66.11 MHz** worst-case Fmax (`WNS = 0`, 0 violations) |
| **Typical Setup Slack** | **+7.200 ns** (`1.20 V, 25 °C`) | **105.59 MHz** typical Fmax |
| **Fast Setup Slack** | **+10.367 ns** (`1.32 V, -40 °C`) | **158.66 MHz** fast Fmax |
| **Worst Hold Slack** | **+0.105 ns** (all corners) | 0 hold violations |
| **Physical Signoff** | **0 DRC · 0 LVS · 0 Antenna** | KLayout DRC + Netgen LVS + TT Precheck clean |

---

## 15 Verified Protocols (5/5 Pre-RTL Blind + 3/3 Post-Freeze Sealed Round)

Five blind protocols were pre-committed in [`docs/blind_protocols.txt`](docs/blind_protocols.txt) on **Dec 15, 2026** (commit `13f4e31`, before RTL implementation) and implemented purely in `.mtr` assembly with zero protocol-specific ISA changes (only one subsequent 4-line `pulse_clear` bug fix in `src/project.v` for BTU hot-swapping, after which GDS/STA/precheck/GL were re-run). UART, SPI, and I2C are verified in both initiator/master and **target/slave roles** via concurrent 2-lane loopback, plus 3 additional post-freeze protocols (**SENT**, **DShot600**, **Modbus-RTU**) drawn via Bitcoin block `982303` and implemented on frozen `src/` ([`docs/SEALED_ROUND_RESULTS.md`](docs/SEALED_ROUND_RESULTS.md)). Core captures (`12/12` in `run_sigrok_verify.py`) plus USB `usb_packet` and Modbus-RTU are independently decoded from TAPE SRAM by upstream **`sigrok-cli`**.

| # | Protocol | Firmware | Size | Independent Verification (Pin BFM + `sigrok-cli` / GL) |
|---|---|---|---:|---|
| 1 | **1 Mbps UART TX/RX + Inline Fault Injection** | `uart_tx_fi.mtr` / `uart_rx.mtr` | 21 / 12 w | Byte 0 clean (`0xA5`), Byte 1 bit-3 flipped (`0x5A → 0x52`), L0↔L1 RX target, `sigrok-cli`, GL |
| 2 | **5.00 MHz Full-Duplex SPI (Modes 0–3 + Slave)** | `spi_master.mtr` / `spi_slave.mtr` | 12 / 14 w | All 4 CPOL/CPHA modes + L0↔L1 SPI Slave target (`0xA5`/`0x3C`), `sigrok-cli`, GL |
| 3 | **Open-Drain I2C Master/Target + Clock Stretch** | `i2c_master.mtr` / `i2c_target.mtr` | 16 / 22 w | START/STOP, `0xA6`, ACK=0, 80-cyc stretch, L0↔L1 target, OD safety, `sigrok-cli`, GL |
| 4 | **1.5 Mbps Low-Speed USB (2-Lane)** | `usb_ls_tx.mtr` / `usb_ls_rx.mtr` | 21 / 19 w | Bidirectional L0↔L1: NRZI, 6-ones stuffing, CRC-16 (`0xB001`), SE0 EOP + TAPE + `sigrok-cli`, GL |
| 5 | **10 Mbps 10BASE-T Ethernet (2-Lane)** | `eth10_tx.mtr` / `eth10_rx.mtr` | 15 / 12 w | Bidirectional L0↔L1: 6 cyc/bit Manchester + IEEE 802.3 CRC-32 (`0xDEBB20E3`), GL |
| 6 | **CAN 2.0A 1.00 Mbps (BTU Stuff + CRC-15 + FI Sweep)** | `can_tx.mtr` / `can_rx.mtr` | 21 / 20 w | Bidirectional L0↔L1: 5-bit stuffing, CRC-15, **52/52 single-bit FI sweep**, `sigrok-cli`, GL |
| 7 | **ARM SWD Master (Bidirectional Turnaround)** | `swd_master.mtr` | 30 w | DPIDR Read (`REQ=0xA5`, `ACK=001`, `RDATA=0x2BA01477`, odd parity), `sigrok-cli`, GL |
| 8 | **Blind #1 — PS/2 Bidirectional (OD)** | `ps2_bidir.mtr` | 29 w | 105 µs inhibit + RTS Host TX (`0xED`, odd parity, ACK=0) + Dev RX (`0xFA`), `sigrok-cli`, GL |
| 9 | **Blind #2 — Dallas 1-Wire (OD)** | `onewire_master.mtr` | 44 w | 480 µs Reset + Presence + Write (`0xCC`) + Read (`0x5A`) on single DQ pin, `sigrok-cli`, GL |
| 10 | **Blind #3 — WS2812B NeoPixel (800 kHz)** | `ws2812b_tx.mtr` | 21 w | 2× 24-bit GRB (`0xA55A3C`, `0xFF0081`), exact 400/800 ns (`0 ns` jitter), relocated on L1, GL |
| 11 | **Blind #4 — NEC Infrared (38.02 kHz)** | `nec_ir_tx.mtr` | 35 w | Full 68 ms modulated frame (`0x9768D42B`) in Verilator + 38.02 kHz 0-jitter carrier check in GL |
| 12 | **Blind #5 — IEEE 1149.1 JTAG TAP** | `jtag_master.mtr` | 48 w | Full 16-state TAP: Shift-DR (`IDCODE=0x14D54001`, `TDI=0xA55A1234`) + Shift-IR (`0x5`), `sigrok-cli`, GL |
| 13 | **Sealed #1 — SENT (SAE J2716)** *(self-implemented, randomly drawn)* | `sent_tx.mtr` / `sent_rx.mtr` | 32 / 26 w | Post-`sealed-freeze-v1` BTC block `982303` draw on frozen `src/`: 3.0 µs/tick (`56`-tick Sync, `0x3A5C37EF`, J2716 CRC-4 OK), L0↔L1 + TAPE VCD |
| 14 | **Sealed #2 — DShot600 (600 kbps)** *(self-implemented, randomly drawn)* | `dshot600_tx.mtr` / `dshot600_rx.mtr` | 33 / 20 w | Post-`sealed-freeze-v1` BTC block `982303` draw on frozen `src/`: 100 cyc/bit (`1250/633 ns`), on-chip TX+RX CRC-4 (`0x831A`), L0↔L1 + TAPE VCD |
| 15 | **Sealed #3 — Modbus-RTU (1 Mbps)** *(self-implemented, randomly drawn)* | `modbus_rtu_tx.mtr` / `modbus_rtu_rx.mtr` | 33 / 20 w | Post-`sealed-freeze-v1` BTC block `982303` draw on frozen `src/`: 8N1 + 4-char gap + HW CRC-16 (`01 03 00 0A 00 02 E4 09`), L0↔L1 + `sigrok-cli -P uart,modbus` (`CRC correct`) |

---

## Verification Matrix (Claims vs. Evidence)

![Real TAPE 60 MHz Logic Analyzer Waveforms](docs/img/waveforms_tape.svg)

| Layer | Suite / Command | Result | What It Proves |
|---|---|---|---|
| **Flagship Multi-Protocol FI Sweeps** | `tools/run_fi_sweep.py` + `tools/run_multiprotocol_fi.py` (CI `verify`) | **CAN: 52/52 · USB LS: 58/58 · 10BASE-T: 63/64 (bursts 100% all 3)** | 4-exp CAN 2.0A (`-8%..+10%` rate tol., `sigrok-cli -P can`) + USB LS 1.5 Mbps (`sigrok-cli -P usb_signalling,usb_packet`) + 10BASE-T 10 Mbps (`docs/fi_sweep_can.json`, `docs/fi_sweep_multiprotocol.json`) |
| **Formal Proofs (SymbiYosys + Z3)** | `formal/{pinfab_safety,lane_tc1,fifo_integrity,tape_safety}.sby` (CI `verify`) | **4/4 PASS** (k-induction) | Unbounded basecase + k-induction proofs: reset safety, OD contention freedom (`!(oe && out)`), TC1 determinism, FIFO bounds, TAPE write safety |
| **Differential ISA Fuzzing** | `python3 tools/run_isa_fuzz.py 1000 20261219 --seeds 10` (CI `verify`) | **1,500,000 cycles PASS (0 mismatches)** | 10,000 programs (10 seeds); bins hit/total: `16/16` opcodes, `20/20` `JMP` taken, `19/19` `JMP` not-taken, `8/8` `WAIT` matched, `7/7` `WAIT` TMO, `8/8` `ALU`, `5/5` `CRC`, `8/8` `TXB`, `2/2` `RXB`, `4/4` `XLANE`, `5/5` `SYS`, `4/4` stack depth (`docs/isa_fuzz_report.json`) |
| **Coprocessor CSR Fuzzing** | `python3 tools/run_coproc_fuzz.py` | **736/736 PASS (0 mismatches)** | Randomized CRC (`500` cases: `32/32` widths, `2/2` reflect), Pinfab (`200` cases: `8/8` fault×OD), BTU (`36` cases: `3/3` line codes, `3/3` stuffing, `2/2` pol/diff/frac) (`docs/coproc_fuzz_report.json`) |
| **Third-Party Protocol Decoders** | `python3 tools/run_sigrok_verify.py` (CI `verify`) | **12/12 PASS** | On-chip TAPE SRAM dumps exported to VCD and decoded cleanly by upstream `sigrok-cli` |
| **Real-Device Third-Party Captures** | `python3 tools/run_real_captures.py` (CI `verify`) | **4/4 PASS** | Unmodified `sigrok-dumps` captures from real STM32 (UART 115.2k), MCP2515 (CAN 125k + HW unstuff/CRC-15), ADXL345 (dual-lane SPI M3), and FX2LP/AT24C128 (I2C boot) replayed into frozen `src/` and cross-checked against `sigrok-cli` ([`docs/REAL_DEVICE_CAPTURES.md`](docs/REAL_DEVICE_CAPTURES.md)) |
| **Targeted Formal+SV Mutation** | `python3 tools/run_mutation.py` (CI `verify`) | **5/5 KILLED (100%)** | Hand-crafted safety/timing bugs in `mtr_pinfab`, `mtr_lane`, `mtr_fifo`, `mtr_tape`, `mtr_crc` |
| **Whole-RTL Yosys Mutation (4 Tuned + 2 Blind Seeds, Incl. BTC Block `982303`)** | `tools/run_yosys_mutate.py` + `tools/triage_survivors.py` | **598/800 tuned (74.8%) · 142/200 blind1 (71.0%) · 143/200 BTC-982303 (71.5%) · 883/1200 all (73.6%)** | Sound SRAM-cut 2-stage triage: tuned **78.5%–79.1%**, blind `20270515` **74.7%–75.1%**, verifiable post-tag BTC-982303 seed `1283523230` **74.1%–75.3%** (`7` equiv, `47` CEX, `3` unproven), combined **77.1%–77.8%**; `mtr_pinfab.v` **34/34 non-equiv (100%)** ([`docs/SEALED_ROUND_RESULTS.md`](docs/SEALED_ROUND_RESULTS.md)) |
| **Post-Freeze Sealed Protocol Round** *(self-implemented, randomly drawn)* | `python3 tools/run_sealed_protocols.py` (CI `verify`) | **3/3 PASS** (`SENT`, `DShot600`, `Modbus-RTU`) | Drawn from pre-committed 10-protocol pool via Bitcoin mainnet block `982303` strictly after `sealed-freeze-v1` (`git diff sealed-freeze-v1 -- src/` empty); L0↔L1 + TAPE VCD + `sigrok-cli -P uart,modbus` ([`docs/SEALED_ROUND_RESULTS.md`](docs/SEALED_ROUND_RESULTS.md)) |
| **Verilator SV Suites** | `bash tools/run_verify.sh` (CI `verify`) | **11/11 PASS** | Generic CRC, BTU loopback, Top/SRAM/UART-FI, SPI/I2C/USB+TAPE, Rubric targets/CAN/SWD, Dual-lane symmetry/CSR killer, 10BASE-T + concurrent dual-lane, 5/5 Blind Protocols, `tb_lane_proj_killer`, `tb_robustness` (6 electrical/robustness scenarios), and `tb_cex_regression` (9 formal-CEX & Exp-D DPLL regression suites) |
| **Cocotb RTL & Gate-Level (`gl_test`)** | `cd test && make` / CI `gds` (`gl_test`) | **9/9 PASS** | Post-PnR gate-level verification of 3× SRAMs, UART+FI/RX, SPI Master/Slave, I2C+stretch, USB+TAPE, 10BASE-T, WS2812B, JTAG, PS/2, 1-Wire, NEC 38 kHz carrier, CAN 2.0A, and `pulse_clear` hot-swap into ARM SWD |



### GTKWave RTL Simulation Captures (`test/tb.fst`)

* **Inline Hardware Fault Injection (`mtr_pinfab`):** `fault_active` pulses high at `314.57 µs` (`cfg_flt_mode=1` bit-flip, `cfg_flt_pin=0`, `cfg_flt_dur=0x3A`), inverting pad `uio_out[0]` low mid-bit while Lane 0's pre-fault output `l0_out[0]` stays high.

![GTKWave UART Inline Fault Injection](docs/img/gtkwave_uart_fi.png)

* **Reset-Free Protocol Hot-Swap (`pulse_clear`, `rst_n = 1` throughout):** After CAN 2.0A finishes (`l1_crc_ok` rises `0→1`), `pulse_clear` resets `l0_dbg_pc` (`014→000`) and drops `btu0_tx_en` (`1→0`) at `8080.33 µs` without pulsing `rst_n`; Host SPI (`ui_in[0]`) reloads firmware and Lane 0 immediately drives the ARM SWD burst (`uio_out[1]=SWCLK`, `uio_out[0]=SWDIO`, `uio_oe[0]` turnaround).

![GTKWave Reset-Free CAN to ARM SWD Hot-Swap](docs/img/gtkwave_hotswap_swd.png)

### Verification & Hardware Evidence Status

| Stage | What It Demonstrates | Status & Evidence |
|---|---|---|
| **RTL simulation** | Cycle-accurate protocol timing across 15 protocols (incl. 5 pre-RTL blind + 3 post-freeze BTC-982303 sealed protocols & target roles), 3-protocol HW FI sweeps (CAN/USB/10BASE-T), 6 electrical/robustness scenarios, 1.5M-cycle ISA differential fuzzing, 736-case coprocessor fuzzing, and 6-seed Yosys mutation testing (4 tuned + 2 blind incl. verifiable BTC block 982303) | **Done** — [`tools/run_verify.sh`](tools/run_verify.sh) (11/11 SV suites), [`test/test.py`](test/test.py) (9/9 cocotb), [`docs/VERIFICATION.md`](docs/VERIFICATION.md), CI `verify` & `test` |
| **Formal** | Unbounded k-induction safety invariants (reset release, OD contention freedom `!(oe && out)`, TC1 determinism, FIFO bounds, TAPE write safety) plus formal `mtr_pinfab.v` mutation killing (`34/34` non-equiv across 6 seeds) and sound SRAM-cut 2-stage equivalence triage (`10` unproven—9 PDR timeouts + 1 Yosys err—across 1,200 mutants) | **Done** — `formal/{pinfab_safety,lane_tc1,fifo_integrity,tape_safety}.sby` (4/4 PASS), `formal/pinfab_formal.sv`, [`docs/VERIFICATION.md`](docs/VERIFICATION.md) |
| **Gate-level simulation** | Post-PnR IHP 130 nm standard-cell + SRAM macro netlist behavior across 3× SRAMs, all verified protocols, 38.02 kHz NEC carrier, CAN 2.0A, and `pulse_clear` hot-swap into ARM SWD | **Done** — CI `gds` → `gl_test` (`9/9 PASS` via [`test/test.py`](test/test.py)) |
| **Timing analysis** | Post-PnR Static Timing Analysis (OpenSTA) across `ihp-sg13cmos5l` PVT corners at 60.0 MHz (`16.667 ns` period) with zero setup/hold violations | **Done** — CI `gds` LibreLane signoff ([`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md)) |
| **DRC/LVS** | Clean IHP 130 nm physical design rules, antenna checks, LVS netlist-vs-layout equivalence, and Tiny Tapeout precheck (`61.26%` utilization) | **Done** — CI `gds` → `precheck` (0 DRC, 0 LVS, 0 antenna) |
| **FPGA** | Hardware prototyping on a real FPGA board (Yosys behavioral-SRAM synthesis estimate **only**: `synth_ice40` = `10,775` `SB_LUT4`, `2,529` DFFs, `2,173` `SB_CARRY`, `12` `SB_RAM40_4K` — **does not fit** iCE40UP5K `5,280` LUTs or HX8K `7,680` LUTs; `synth_ecp5` = `12,741` `LUT4`, `2,017` `TRELLIS_FF`, `1,041` `CCU2C`, `3` `DP16KD`, `32` `TRELLIS_DPR16X4` — **fits** ECP5-25F/45F/85F, exceeds ECP5-12F) | **Not done** — synthesis resource estimate only (`test/sram_model/rm_ihpsg13_1p_512x32_sim.v`); no FPGA PnR, bitstream, or board testing performed |
| **Silicon** | Post-fabrication electrical bring-up and physical lab measurement on the Tiny Tapeout IHP 130 nm shuttle | **Not done** — RTL frozen for tapeout submission; no fabricated silicon yet |

---

## Quickstart

### 1. Reproduce Full Verification Suite (Pinned OSS CAD Suite `2026-12-19`)

```bash
bash tools/run_verify.sh                                        # 4/4 Formal + 11/11 Verilator + 5/5 Mutation + ISA Fuzz
python3 tools/run_fi_sweep.py                                   # Flagship 53-bit CAN 2.0A HW fault-injection sweep + sigrok
python3 tools/run_sigrok_verify.py                              # 12/12 independent sigrok-cli TAPE decodes
python3 tools/run_isa_fuzz.py 1000 20261219 --seeds 10          # 1.5M-cycle all-16-opcode differential fuzzer
(cd test && make clean && make)                                 # 9/9 cocotb RTL/GL suite
python3 tools/run_multiprotocol_fi.py                           # USB LS 1.5 Mbps + 10BASE-T 10 Mbps HW FI sweeps
python3 tools/run_sealed_protocols.py                           # 3/3 BTC-982303 sealed protocols (SENT, DShot600, Modbus-RTU)
python3 tools/run_yosys_mutate.py --count 200 --seed 1283523230 # Verifiable BTC-982303 blind 200-mutant Yosys campaign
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

---

## Known Limits & Transparency

- **Architectural Limits:** See [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md#4-what-this-isa-cannot-do-architectural-limits) (4-deep call stack, 512 instructions/lane, ~10 ns + 3-cycle pad/mux round-trip latency, `<= 5 MHz` host SPI ceiling, external analog/OD front-ends, and simulation-only verification without an FPGA board).
- **AI Tooling Disclosure:** See [`docs/AI_USE.md`](docs/AI_USE.md) for the exact author/LLM split and the concrete bugs surfaced by verification.

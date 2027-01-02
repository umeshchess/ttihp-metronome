# METRONOME-FI Verification Methodology & Evidence

![Real TAPE 60 MHz Logic Analyzer Waveforms](img/waveforms_tape.svg)

Every architectural, timing, and protocol claim in METRONOME-FI is backed by seven reproducible verification layers—executed automatically on every push in `.github/workflows/verify.yaml` (pinned to OSS CAD Suite `2026-12-19`), `.github/workflows/test.yaml`, and `.github/workflows/gds.yaml`.

---

## 1. Flagship Closed-Loop Hardware Fault-Injection Sweep (`docs/FLAGSHIP_FI_SWEEP.md`)

`python3 tools/run_fi_sweep.py` executes 4 closed-loop Verilator experiments against unmodified `firmware/can_tx.hex` / `firmware/can_rx.hex` (1.00 Mbps CAN 2.0A, `ID=0x123`, `DLC=2`, `DATA=0xA500`, `CRC-15=0x2DA2`), capturing every single-bit run in **TAPE 60 MHz SRAM** and decoding all 54 VCDs via upstream `sigrok-cli -P can`:
* **Exp A (53 single-bit 900 ns flips):** **52/52 (100.0%)** of CRC/stuff-protected wire bits detected by Lane 1 hardware (`45` CRC-15 fails, `6` stuff+CRC fails, `1` pure stuff-error on HW stuff bit 17 where `crc_ok` remained `1`); `bit 52` (unprotected CRC delimiter) passed as expected.
* **Exp B (154-point width × phase sweep, bit 20):** 3-tap glitch filter rejects `1`-cycle (`16.7 ns`) glitches at the `+30` DPLL sample point (`24/77` caught OFF → `23/77` caught ON, `0` 1-cycle hits).
* **Exp C (147 multi-bit 2/3/4-bit bursts + 20 separated 2-bit pairs):** **147/147** bursts (`131` CRC-15, `16` stuff+CRC) and **20/20** dual-bit pairs (`14` CRC-15, `6` stuff+CRC) detected (`0` escapes).
* **Exp D (38-point programmed bit-rate mismatch `-12%..+15%`, shared 60 MHz clock):** Clean DPLL decode passes across **`-8%..+10%`** (`12/19` OK; first fail at `-9%` / `+11%`), with **19/19** bit-20 faults caught (`0` escapes).
* Full log in [`docs/fi_sweep_can.json`](fi_sweep_can.json) and 4-panel IEEE plot in [`docs/img/fi_sweep.svg`](img/fi_sweep.svg).

![METRONOME-FI 4-Experiment CAN 2.0A Fault-Injection Study](img/fi_sweep.svg)

### GTKWave RTL Waveforms (`test/tb.fst`)

* **Inline Bit-3 Fault Injection (`mtr_pinfab`):** `fault_active` inverts `uio_out[0]` mid-bit at `314.57 µs` (`cfg_flt_mode=1`, `cfg_flt_dur=0x3A`) while Lane 0's pre-fault `l0_out[0]` remains high.

![GTKWave UART Inline Fault Injection](img/gtkwave_uart_fi.png)

* **Reset-Free CAN 2.0A → ARM SWD Hot-Swap (`pulse_clear`):** `rst_n` stays `1` throughout as `pulse_clear` drops `btu0_tx_en` (`1→0`) and resets `l0_dbg_pc` (`014→000`) at `8080.33 µs`, followed by SPI reload and the ARM SWD burst on `uio_out[1:0]`.

![GTKWave Reset-Free CAN to ARM SWD Hot-Swap](img/gtkwave_hotswap_swd.png)

---

## 2. Blind-Protocol Proof of Post-RTL-Lock Programmability

Before writing RTL, five protocols were pre-committed in [`docs/blind_protocols.txt`](blind_protocols.txt) (commit `13f4e31`, Dec 15, 2026):
1. **PS/2 Bidirectional Open-Drain** (`firmware/ps2_bidir.mtr`, 29 words)
2. **Dallas 1-Wire Open-Drain** (`firmware/onewire_master.mtr`, 44 words)
3. **WS2812B 800 kHz NeoPixel** (`firmware/ws2812b_tx.mtr`, 21 words)
4. **NEC 38.02 kHz Modulated Infrared** (`firmware/nec_ir_tx.mtr`, 35 words)
5. **IEEE 1149.1 JTAG TAP Controller** (`firmware/jtag_master.mtr`, 48 words)

All 5 were implemented purely in `.mtr` assembly with zero protocol-specific ISA extensions (only one subsequent 4-line bug fix to `src/project.v` so `pulse_clear` resets BTU `tx_drive_en` on hot-swap, after which GDS/STA/precheck/GL were re-run). Every blind protocol is verified by independent pin-level BFMs (`test/tb_blind_protocols.sv`), `sigrok-cli`, and post-PnR gate-level cocotb tests (`test/test.py`).

---

## 3. Independent Third-Party Protocol Decoding (`sigrok-cli`)

`python3 tools/run_sigrok_verify.py` captures real 60 MHz pin activity inside **TAPE SRAM** (`0x8000`), exports VCDs via `tools/tape_to_vcd.py`, and decodes **12/12** protocols cleanly with upstream **`sigrok-cli`**:
* UART 1 Mbps (`0xA5`, `0x5A`), SPI Modes 0–3 (5 MHz, `0xA5`/`0x3C`), I2C Open-Drain (`0x53W`, ACK, STOP), CAN 2.0A 1 Mbps (`ID=0x123`, `0xA500`, `CRC-15=0x2DA2`), Low-Speed USB 1.5 Mbps (`SOP`, 3× `Stuff bit: 0`, `EOP`), Dallas 1-Wire (`Reset/presence: true`, `0xCC`, `0x5A`), PS/2 (`0xED`, `Parity OK`), JTAG (`SHIFT-DR`, `SHIFT-IR`), and ARM SWD (`IDCODE`, `OK`, `0x2BA01477`).
* **Real-Device Third-Party Capture Replay (`python3 tools/run_real_captures.py`, 4/4 PASS):** Replays 4 unmodified real-hardware `.sr` logic-analyzer captures from `sigrokproject/sigrok-dumps` (Olimex STM32 UART 115.2k, Microchip MCP2515DM-BM CAN 2.0A 125k with HW unstuffing + CRC-15, Analog Devices ADXL345 dual-lane SPI Mode 3, Cypress FX2LP/AT24C128 I2C boot) directly into frozen `sealed-freeze-v1` RTL and verifies 100% byte/field/CRC agreement against `sigrok-cli` ([`docs/REAL_DEVICE_CAPTURES.md`](REAL_DEVICE_CAPTURES.md)).

---

## 4. Formal Unbounded k-Induction Proofs (`SymbiYosys + Z3`)

The `formal/` directory contains **4 `.sby` proof configurations**, all running `mode prove` (basecase + k-induction with `smtbmc z3`) and all returning `successful proof by k-induction`:
* `formal/pinfab_safety.sby`: Open-drain zero-contention (`!(uio_oe[k] && uio_out[k])`) and reset safety under arbitrary firmware and active fault injection.
* `formal/lane_tc1.sby`: TC1 non-blocking timing determinism (`1 + rep` cycles), zero-bubble SRAM prefetch alignment, and call-stack bounds.
* `formal/fifo_integrity.sby`: 4-deep FIFO overflow/underflow pointer invariants.
* `formal/tape_safety.sby`: TAPE never writes to SRAM when disarmed or complete.

---

## 5. All-16-Opcode Differential ISA Fuzzing with Executed Coverage (`docs/isa_fuzz_report.json`)

`python3 tools/run_isa_fuzz.py 1000 20261219 --seeds 10 --cycles 150` matches `mtr_lane.v` cycle-for-cycle against the standalone Python ISS (`tools/mtr_iss.py`) across **10 seeds, 10,000 programs, and 1,500,000 cycles** (`0` mismatches in 8.23 s), checking both post-clock architectural state and pre-clock sideband command outputs (`crc_cmd`, `txb`, `rxb`, `xlane`, `btu_ctl`, `fault_fire`, `trace_mark`).

**Executed (Retired) Coverage Verified in `docs/isa_fuzz_report.json`:**
* **All 16 opcodes retired heavily:** `CALL` (78,763), `JMP` (44,525), `ALU` (44,100), `SYS` (25,451 — incl. 6,505 `FAULT`, 5,365 `BTU_CTL`, 5,162 `TRACE_MARK`, 5,333 `HALT`), `OUT` (22,931), `IN` (22,125), `WAIT` (22,012), `MOV` (21,686), `CRC` (21,642 across all 5 sub-ops), `NOP` (21,509), `XLANE` (21,499 across all 4 kinds), `SET` (21,414), `TXB` (20,781 across all 8 sources), `RXB` (20,541 across both dsts), `FIFO` (19,347), and `RET` (17,452).
* **Architectural state coverage:** `20/20` `JMP` conditions taken (`19/19` non-`ALWAYS` not taken), `8/8` `WAIT` sources matched (`7/7` timed out), `8/8` `ALU` ops (`24,365` zero hits, `3,988` carry hits), `FIFO` full (`14,550`) & empty (`74,843`) + `77,372` stalls, 4-deep stack depth (`59,867` overflows, `12,277` underflows), `268,190` side-set applications, and `355,556` `rep` hold cycles.

---

## 6. Six-Seed Whole-RTL Yosys Mutation Campaign (4 Tuned + 2 Blind, Incl. BTC Block 982303) & Sound Two-Stage Equivalence Triage

Whole-RTL Yosys mutation testing combining 9 full-chip Verilator suites and `formal/pinfab_formal.sv` (`tools/run_yosys_mutate.py`) plus **sound SRAM-cut two-stage formal equivalence triage** (`tools/triage_survivors.py`) was run across **4 tuned development seeds** (`800` mutants) and **1 strictly unseen blind holdout seed** (`200` mutants, `20270515`) generated and executed only after freezing all testbenches (`tb_cex_regression.sv` CEX #1–9):

* **Soundness Fix (`SRAM_CUT`):** An earlier triage revision (`c3aeca8`) used `design -copy-from` without retaining the `RM_IHPSG13_1P_512x32_c2_bm_bist` blackbox, causing `equiv_simple -undef` to treat undriven SRAM outputs as don't-cares and over-count `proven_equivalent` (`138/800`). `tools/triage_survivors.py` now cuts SRAM macro boundaries explicitly (`expose -shared -cut`) before `equiv_make`, eliminating false equivalences; all numbers below come exclusively from the corrected flow (`0` script errors across all 1,000 mutants).
* **Stage 1 (Unconditional Induction):** SRAM-cut `equiv_make` + `equiv_struct` + `equiv_simple -undef` + `equiv_induct -seq 3` + `equiv_status -assert` (proved **48** survivors unconditionally equivalent across 5 seeds).
* **Stage 2 (Reset-Anchored PDR):** For remaining survivors, SRAM-cut `equiv_miter -trigger -undef` + `equiv_remove -gold` wrapped with `rst_n = 0` at cycle 0 and `assert (!trigger)` from cycle 0 onward, solved with SymbiYosys `abc pdr` (`aigsmt none`, 45 s timeout). Stage 2 synthesized concrete divergence traces (`cex_divergent`) under the SRAM-cut model for **205** survivors, leaving only **7** 45 s PDR timeouts (`unproven`) across 1,000 mutants. Because the 3 SRAM macros are cut into unconstrained primary ports during equivalence checking, `cex_divergent` is an **upper bound** on true reachable test gaps (a counterexample may rely on memory read behavior a physical SRAM cannot produce).
* **Timeout Kill Accounting:** Simulation kills are separated into assertion/exit-code failures (`rc=1`) and sequentially re-confirmed hang kills (`:timeout`, re-run single-threaded without CPU contention). Across 1,000 mutants, **712** kills are assertion failures, **13** are `formal:pinfab_formal` counterexamples, and **15** are confirmed timeout kills (**13** across the 4 tuned seeds; **2** on the blind seed).

| Split | Seed | Raw Killed | Sim (Assert / TMO) | Formal | `proven_equivalent` | `cex_divergent` (Divergent, SRAM-cut upper bound) | `unproven` (45 s PDR TMO) | Triage-Adjusted Band (Lower .. Upper) | Report |
|---|---|---:|---:|---:|---:|---:|---:|---:|---|
| *Baseline (initial 5 SV suites)* | `20261219` | 56/200 (28.0%) | 56 | 0 | — | — | — | — | *(before killer suites)* |
| **Tuned Seed 1** | `20261219` | **156/200 (78.0%)** | 153 (150 / 3) | 3 | 4 | 38 | 2 | **79.6%–80.4%** (156/196 .. 156/194) | [`docs/yosys_mutation_200.json`](yosys_mutation_200.json) |
| **Tuned Seed 2** | `20270118` | **145/200 (72.5%)** | 140 (138 / 2) | 5 | 18 | 36 | 1 | **79.7%–80.1%** (145/182 .. 145/181) | [`docs/yosys_mutation_holdout.json`](yosys_mutation_holdout.json) |
| **Tuned Seed 3** | `20270201` | **152/200 (76.0%)** | 149 (145 / 4) | 3 | 5 | 41 | 2 | **77.9%–78.8%** (152/195 .. 152/193) | [`docs/yosys_mutation_holdout2.json`](yosys_mutation_holdout2.json) |
| **Tuned Seed 4** | `20270401` | **145/200 (72.5%)** | 143 (139 / 4) | 2 | 11 | 43 | 1 | **76.7%–77.1%** (145/189 .. 145/188) | [`docs/yosys_mutation_holdout3.json`](yosys_mutation_holdout3.json) |
| **Tuned Subtotal (4 Seeds)** | 4 tuned | **598/800 (74.8%)** | **585 (572 / 13)** | **13** | **38** | **158** | **6** | **78.5%–79.1%** (598/762 .. 598/756) | 4 tuned JSONs |
| **Blind Holdout (Frozen Suite)** | **`20270515`** | **142/200 (71.0%)** | **142 (140 / 2)** | **0** | **10** | **47** | **1** | **74.7%–75.1%** (142/190 .. 142/189) | [`docs/yosys_mutation_holdout4.json`](yosys_mutation_holdout4.json) |
| **Verifiable Blind (BTC Block `982303`)** | **`1283523230`** | **143/200 (71.5%)** | **142 (141 / 1)** | **1** | **7** | **47** | **3** *(2 TMO, 1 err)* | **74.1%–75.3%** (143/193 .. 143/190) | [`docs/yosys_mutation_btc982303.json`](yosys_mutation_btc982303.json) |
| **Combined (6 Seeds, 1,200 Mutants)** | All 6 | **883/1200 (73.6%)** | **869 (853 / 16)** | **14** | **55** | **252** | **10** | **77.1%–77.8%** (883/1145 .. 883/1135) | All 6 JSONs |

*Timeout Kill Breakdown (15 total, all sequentially re-confirmed):*
* Tuned `20261219` (`3`): `tb_lane_proj_killer` (1), `tb_rubric_protocols` (1), `tb_mut_killer` (1).
* Tuned `20270118` (`2`): `tb_showcase` (2).
* Tuned `20270201` (`4`): `tb_mut_killer` (1), `tb_protocols` (1), `tb_showcase` (2).
* Tuned `20270401` (`4`): `tb_protocols` (2), `tb_rubric_protocols` (1), `tb_showcase` (1).
* Blind `20270515` (`2`): `tb_blind_protocols` (1), `tb_protocols` (1).
* Verifiable Blind `1283523230` (`1`, BTC block `982303`): `tb_rubric_protocols` (1). Full post-freeze provenance & 3/3 randomly drawn sealed protocols (`SENT`, `DShot600`, `Modbus-RTU`) in [`docs/SEALED_ROUND_RESULTS.md`](SEALED_ROUND_RESULTS.md).

*Per-Module Breakdown, Generalization & BTU/DPLL Analysis:*
* **Tuned-to-Blind Generalization:** Seeds `20261219`–`20270401` were inspected while authoring `test/tb_cex_regression.sv` (CEX #1–9), lifting their combined raw kill rate from **492/800 (61.5%)** to **598/800 (74.8%, +106 kills)**. On the strictly unseen post-freeze blind seed (`20270515`), the suite achieved **142/200 (71.0% raw; 74.7%–75.1% triage-adjusted)**—confirming +9.5 pp generalization above the 61.5% pre-CEX baseline with only a 3.8 pp tuned-to-blind gap.
* **Safety-Critical Modules (All 5 Seeds):** `mtr_pinfab.v` is **31/32 raw, 31/31 non-equivalent (100.0%)** (27/27 on tuned seeds; 4/5 raw on blind seed where sole survivor `MUT=115` is `proven_equivalent`); `mtr_fifo.v` is **14/14 (100.0%)**; `project.v` is **149/196 (76.0%)**; `mtr_crc.v` is **26/34 (76.5%)**; `mtr_btu.v` is **101/135 (74.8%)**; `mtr_lane.v` is **357/504 (70.8%)**; `mtr_tape.v` is **7/11 (63.6%)**; `mtr_host_spi.v` is **17/28 (60.7%)**; `mtr_decode.v` is **3/9 (33.3%, 2 equiv, 4 CEX)**.
* **DPLL & Fractional BTU Targeted Fix (`CEX-Reg #9`):** Adding Experiment D ±bit-rate mismatch DPLL resync (`-6.7%`, `-3%`, `+3%`, `+6.7%`, plus `cfg_rx_ph=0`), exact single-cycle `reg_timer` Bresenham oracles (`P=10,21`, `frac=0x55,0xAB`), 64-bit edge-free fractional drift, and dual-lane Manchester EOP timeout to `test/tb_cex_regression.sv` reduced `mtr_btu.v` survivors on `20270401` from **8 → 3** (`20/23 = 87.0%`), killing `rx_do_resync` (`MUT=46`), `tick_frac` (`MUT=191`), `tick_frac_sum` (`MUT=162`), `tx_next_per` (`MUT=51`), and the tick reset guard (`MUT=9`). The 3 remaining `mtr_btu.v` survivors on `20270401` (`MUT=1` at `mtr_btu.v:310` `default` `rx_dec_bit` branch, `MUT=39` at `mtr_btu.v:352` `rx_manch_hit` branch, `MUT=165` `cnot0` on a single unexercised bit pair of `u_btu1.rx_fsum`) and the 11 on blind seed `20270515` (10 `cex_divergent`, 1 45 s PDR timeout) are predominantly single-bit `cnot0`/`cnot1` faults on high-order bits of the 16-bit period/counter/fractional adders (`tick_cnt`, `tx_frac_sum`, `safe_period`) and Manchester/NRZI lock-edge corner guards (`mtr_btu.v:352, 368–369, 430–432`).
* **Provenance Note:** The first five mutation reports (`yosys_mutation_200.json` and `holdout`–`holdout4.json`) predate the `git_commit` and `timestamp_utc` JSON provenance fields, which were added ahead of `sealed-freeze-v1` and are recorded verbatim on the verifiable post-freeze Bitcoin block `982303` blind report (`docs/yosys_mutation_btc982303.json`).
* **Real-SRAM Witness Replay (`tools/replay_sram_cex.py`, BTC-982303):** Replaying all **47/47** Stage-2 `cex_divergent` witnesses from `docs/yosys_mutation_btc982303.json` against real behavioral `RM_IHPSG13_1P_512x32_c2_bm_bist` SRAMs (`docs/sram_cex_replay_btc982303.json`) confirmed **1/47** pin-observable divergence (`MUT=97`, `src/project.v:100.45-100.62`), while **46/47** specific SRAM-cut witnesses did not reproduce on real SRAMs (`19` exhibited physically impossible inconsistent reads of the same unwritten SRAM address; `27` relied on cut-boundary ports or unconstrained initial state). This empirically confirms `cex_divergent` as a conservative upper bound (not a formal equivalence proof).
* **`tb_robustness` marginal ablation (Pre-CEX Baseline, Seed `20270401`):** Running `tools/run_yosys_mutate.py --exclude-suite tb_robustness` prior to `tb_cex_regression.sv` dropped kills from **121/200 (120 sim + 1 formal)** to **118/200 (115 sim + 3 formal)** with `0` reverse diff (**+5 unique sim kills**, **+3 net combined kills**).
---

## 7. Post-PnR Gate-Level Tests & Continuous Integration

* **Post-PnR Gate-Level (`test/test.py`, CI `gds` → `gl_test`):** **9/9 PASS** on the IHP 130 nm gate-level netlist covering 3× SRAMs, UART+FI/RX, SPI Master/Slave, I2C+clock-stretch, USB+TAPE, 10BASE-T, WS2812B, JTAG, PS/2, 1-Wire, NEC 38.02 kHz carrier, CAN 2.0A, and reset-free `pulse_clear` hot-swap into ARM SWD.
* **CI Workflows:** `.github/workflows/gds.yaml` (LibreLane GDS + Precheck + `gl_test`), `.github/workflows/test.yaml` (cocotb RTL), and `.github/workflows/verify.yaml` (pinned OSS CAD Suite `2026-12-19`: 4/4 formal + 11/11 Verilator (incl. `tb_lane_proj_killer`, `tb_robustness` & `tb_cex_regression`) + flagship CAN + USB LS + 10BASE-T FI sweeps + 3/3 sealed post-freeze protocols (`SENT`, `DShot600`, `Modbus-RTU`) + `PROTOCOL_FLEXIBILITY.md` staleness check + 12/12 `sigrok-cli` + 1.5M-cycle ISA fuzzer on every push).

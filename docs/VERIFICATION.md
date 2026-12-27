# METRONOME-FI Verification Methodology & Evidence

![Real TAPE 60 MHz Logic Analyzer Waveforms](img/waveforms_tape.svg)

Every architectural, timing, and protocol claim in METRONOME-FI is backed by seven reproducible verification layers—executed automatically on every push in `.github/workflows/verify.yaml` (pinned to OSS CAD Suite `2026-12-19`), `.github/workflows/test.yaml`, and `.github/workflows/gds.yaml`.

---

## 1. Flagship Closed-Loop Hardware Fault-Injection Sweep (`docs/FLAGSHIP_FI_SWEEP.md`)

`python3 tools/run_fi_sweep.py` runs 54 full-chip Verilator passes (1 clean baseline + 53 single-bit 900 ns hardware bit-flips across every physical wire bit of a 1 Mbps CAN 2.0A frame) while Lane 1 executes unmodified `firmware/can_rx.hex`, capturing every run in **TAPE 60 MHz SRAM** and decoding all 54 VCDs via upstream `sigrok-cli -P can`:
* **52/52 (100.0%)** of CRC/stuff-protected wire bits detected by Lane 1 hardware (`45` CRC-15 fails, `6` stuff+CRC fails, `1` pure stuff-error on HW stuff bit 17 where `crc_ok` remained `1`).
* **1** unprotected boundary bit (`bit 52`, CRC delimiter) passed `crc_ok=1, btu_rxerr=0` as expected.
* Full bit-by-bit log in [`docs/fi_sweep_can.json`](fi_sweep_can.json) and visual plot in [`docs/img/fi_sweep.svg`](img/fi_sweep.svg).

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

## 6. Four-Seed Whole-RTL Yosys Mutation Campaign & Two-Stage Equivalence Triage

Whole-RTL Yosys mutation testing combining Verilator simulation and `formal/pinfab_formal.sv` (`tools/run_yosys_mutate.py`) plus **two-stage formal equivalence triage** (`tools/triage_survivors.py`) was run on a primary seed and three independent holdout seeds:

* **Stage 1 (Unconditional Induction):** Yosys `equiv_make` + `equiv_simple -undef` + `equiv_induct -seq 3` + `equiv_status -assert` (proved **135** survivors unconditionally equivalent).
* **Stage 2 (Reset-Anchored PDR):** For the remaining `173` survivors, SRAM-cut `equiv_struct` + `equiv_miter -trigger -undef` + `equiv_remove -gold` wrapped with `rst_n = 0` at cycle 0, `assert (!trigger)` from cycle 0 onward, `setundef -anyseq -undriven`, `setundef -init -zero`, and SymbiYosys `abc pdr` (`aigsmt none`, 25 s timeout). Stage 2 resolved **121/173 (70.0%)** of Stage-1 unknowns—proving **+3** additional reset-anchored equivalents (`138` total) and synthesizing concrete reachable divergence traces (`cex_divergent`) from reset for **118** mutants, leaving **52** solver timeouts (`unproven`).

| Campaign | Seed | Raw Killed | `proven_equivalent` | `cex_divergent` (Real Gaps) | `unproven` (PDR TMO) | Effective Kill-Rate Band (Lower .. Upper) | Report |
|---|---|---:|---:|---:|---:|---:|---|
| **Baseline (initial 5 SV suites)** | `20261219` | 56/200 (28.0%) | — | — | — | — | *(before `tb_mut_killer.sv`)* |
| **Primary Seed (Sim + Formal)** | `20261219` | **126/200 (63.0%, sim 122)** | 29 | 39 | 6 | **73.7%–76.4%** (126/171 .. 126/165) | [`docs/yosys_mutation_200.json`](yosys_mutation_200.json) |
| **Holdout Seed 1 (Sim + Formal)** | `20270118` | **123/200 (61.5%, sim 116)** | 40 | 20 | 17 | **76.9%–86.0%** (123/160 .. 123/143) | [`docs/yosys_mutation_holdout.json`](yosys_mutation_holdout.json) |
| **Holdout Seed 2 (Sim + Formal)** | `20270201` | **122/200 (61.0%, sim 118)** | 36 | 31 | 11 | **74.4%–79.7%** (122/164 .. 122/153) | [`docs/yosys_mutation_holdout2.json`](yosys_mutation_holdout2.json) |
| **Holdout Seed 3 (Sim + Formal + `tb_robustness`)** | `20270401` | **121/200 (60.5%, sim 120)** | 33 | 28 | 18 | **72.5%–81.2%** (121/167 .. 121/149) | [`docs/yosys_mutation_holdout3.json`](yosys_mutation_holdout3.json) |
| **Combined (800 Mutants, 4 Seeds)** | All 4 | **492/800 (61.5%, sim 476)** | **138** | **118** | **52** | **74.3%–80.7%** (492/662 .. 492/610) | All 4 JSON files |

*Interpretation & Marginal Ablation:*
* **Tight true kill-rate interval:** Lower bound treats all `52` timeouts as real gaps (`killed / (total - proven_equivalent)` = **74.3%**); upper bound treats all `52` timeouts as equivalent (`killed / (killed + cex_divergent)` = **80.7%**). Across all four seeds, `mtr_pinfab.v` is **27/27 (100.0%)**, `mtr_fifo.v` is **12/12 (100.0%)**, and `mtr_decode.v` is **2/2 non-equivalent (100.0%)** (`6/6` survivors proven equivalent, `0` CEX, `0` TMO); remaining confirmed `cex_divergent` gaps concentrate in `mtr_lane.v` (`60`), `project.v` (`31`), `mtr_btu.v` (`15`), `mtr_host_spi.v` (`6`), `mtr_tape.v` (`3`), and `unknown` (`3`).
* **`tb_robustness` marginal ablation (Seed 3, `20270401`):** Running `tools/run_yosys_mutate.py --exclude-suite tb_robustness` dropped Seed 3 kills from **121/200 (120 sim + 1 formal)** to **118/200 (115 sim + 3 formal)** with `0` reverse diff—quantifying `tb_robustness`'s exact contribution as **9 first-kills** (suite slot 3), **+5 unique simulation kills** (2 of which overlap `formal:pinfab_formal`), and **+3 net unique combined kills** (`MUT=130` `mtr_lane.v:470`, `MUT=143` `mtr_lane.v:657`, `MUT=165` `mtr_btu.v:293`).

---

## 7. Post-PnR Gate-Level Tests & Continuous Integration

* **Post-PnR Gate-Level (`test/test.py`, CI `gds` → `gl_test`):** **9/9 PASS** on the IHP 130 nm gate-level netlist covering 3× SRAMs, UART+FI/RX, SPI Master/Slave, I2C+clock-stretch, USB+TAPE, 10BASE-T, WS2812B, JTAG, PS/2, 1-Wire, NEC 38.02 kHz carrier, CAN 2.0A, and reset-free `pulse_clear` hot-swap into ARM SWD.
* **CI Workflows:** `.github/workflows/gds.yaml` (LibreLane GDS + Precheck + `gl_test`), `.github/workflows/test.yaml` (cocotb RTL), and `.github/workflows/verify.yaml` (pinned OSS CAD Suite `2026-12-19`: 4/4 formal + 10/10 Verilator (incl. `tb_lane_proj_killer` & `tb_robustness`) + flagship 4-experiment CAN FI sweep + `PROTOCOL_FLEXIBILITY.md` staleness check + 12/12 `sigrok-cli` + 1.5M-cycle ISA fuzzer on every push).

# METRONOME-FI Verification Methodology & Evidence

![Real TAPE 60 MHz Logic Analyzer Waveforms](img/waveforms_tape.svg)

Every architectural, timing, and protocol claim in METRONOME-FI is backed by six reproducible verification layers—including third-party protocol decoders (`sigrok-cli`), unbounded SymbiYosys k-induction proofs (`sby` + Z3), a 1.5M-cycle all-16-opcode differential ISA fuzzer, a 200-mutant whole-RTL Yosys campaign with formal equivalence triage, automated CI runs (`.github/workflows/verify.yaml`), and post-PnR gate-level simulations (`gl_test`).

---

## 1. Blind-Protocol Proof of Post-RTL-Lock Programmability

Before writing RTL, five protocols were pre-committed in [`docs/blind_protocols.txt`](blind_protocols.txt) (commit `13f4e31`, Dec 15, 2026):
1. **PS/2 Bidirectional Open-Drain** (`firmware/ps2_bidir.mtr`, 29 words)
2. **Dallas 1-Wire Open-Drain** (`firmware/onewire_master.mtr`, 44 words)
3. **WS2812B 800 kHz NeoPixel** (`firmware/ws2812b_tx.mtr`, 21 words)
4. **NEC 38.02 kHz Modulated Infrared** (`firmware/nec_ir_tx.mtr`, 35 words)
5. **IEEE 1149.1 JTAG TAP Controller** (`firmware/jtag_master.mtr`, 48 words)

All 5 were implemented purely in `.mtr` assembly without adding any protocol-specific ISA extensions or hardware hooks (only one subsequent 4-line bug fix to `src/project.v` was applied so `pulse_clear` resets BTU `tx_drive_en` on hot-swap, after which all GDS, precheck, and GL tests were re-run). Every blind protocol is verified by independent pin-level BFMs (`test/tb_blind_protocols.sv`), `sigrok-cli`, and post-PnR gate-level cocotb tests (`test/test.py`).

---

## 2. Independent Third-Party Protocol Decoding (`sigrok-cli`)

`python3 tools/run_sigrok_verify.py` builds and runs `test/tb_sigrok_tape.sv`, captures real 60 MHz pin activity inside the on-chip **TAPE SRAM** (`0x8000`), exports VCDs via `tools/tape_to_vcd.py`, and feeds them into upstream **`sigrok-cli`** protocol decoders (**12/12 PASS**):
* UART 1 Mbps (`0xA5`, `0x5A`), SPI Modes 0, 1, 2, 3 (5 MHz, `0xA5`/`0x3C`), I2C Open-Drain (`0x53W`, ACK, STOP), CAN 2.0A 1 Mbps (`ID=0x123`, `0xA500`, `CRC-15=0x2DA2`), Low-Speed USB 1.5 Mbps (`SOP`, 3× `Stuff bit: 0`, `EOP`), Dallas 1-Wire (`Reset/presence: true`, `0xCC`, `0x5A`), PS/2 (`0xED`, `Parity OK`), JTAG (`SHIFT-DR`, `SHIFT-IR`), and ARM SWD (`IDCODE`, `OK`, `0x2BA01477`).

---

## 3. Formal Unbounded k-Induction Proofs (`SymbiYosys + Z3`)

The `formal/` directory contains exactly **4 `.sby` proof configurations**, all running `mode prove` (basecase + k-induction with `smtbmc z3`) and all confirmed returning `successful proof by k-induction`:
* `formal/pinfab_safety.sby`: Proves open-drain zero-contention (`!(uio_oe[k] && uio_out[k])`) and reset safety under arbitrary firmware and active fault injection.
* `formal/lane_tc1.sby`: Proves TC1 non-blocking timing determinism (`1 + rep` cycles), zero-bubble SRAM prefetch alignment, and call-stack bounds.
* `formal/fifo_integrity.sby`: Proves 4-deep FIFO overflow/underflow pointer invariants.
* `formal/tape_safety.sby`: Proves TAPE never writes to SRAM when disarmed or complete.

---

## 4. All-16-Opcode Differential ISA Fuzzing (`docs/isa_fuzz_report.json`)

`python3 tools/run_isa_fuzz.py 1000 20261219 --seeds 10 --cycles 150` compares `mtr_lane.v` cycle-for-cycle against the standalone Python ISS (`tools/mtr_iss.py`) across **10 seeds, 10,000 randomized programs, and 1,500,000 cycles** (`0` mismatches in 9.51 s):
* Exercises **all 16 opcodes**: `JMP` (all 20 conditions incl. `CRC_OK`, `RXERR`, `EOP`), `WAIT` (all 8 sources incl. `BTU_TICK`), `SET`, `OUT`, `IN` (incl. `CRC`), `MOV`, `ALU`, `FIFO`, **`CRC`**, **`TXB`**, **`RXB`**, `CALL`, `RET`, **`XLANE`** (`IRQ_SET`/`CLR`/`WAIT`/`SYNC`), **`SYS`** (`HALT`/`SNAPSHOT`/`TRACE_MARK`/`BTU_CTL`/`FAULT`), and `NOP`.
* Checks both post-clock architectural state (`PC`, `X`, `Y`, `OSR`, `ISR`, `OUT`, `OE`, `FLAGS`, `STATUS`, `HALT`, `RX_FIFO`) and pre-clock combinational sideband command outputs (`crc_cmd`, `txb`, `rxb`, `xlane`, `btu_ctl`, `fault_fire`, `trace_mark`).

---

## 5. Whole-RTL Yosys Mutation Campaign & Formal Equivalence Triage (`docs/yosys_mutation_200.json`)

We ran an automated **200-mutant whole-RTL Yosys campaign** (`seed=20261219`, simulation suites only—formal proofs were not part of the mutation harness):
* **Baseline (initial 5 SV suites):** **56/200 killed (28.0%)** — surfaced real verification blind spots where Lane 1 BTU TX, Lane 0 BTU RX, fractional DPLL accumulators, 4-deep FIFO boundaries, and debug CSRs were asymmetric across lanes.
* **After adding `test/tb_mut_killer.sv`:** **105/200 killed (52.5% raw)** on the exact same seed.
* **Empirical Yosys Equivalence Triage (`tools/triage_survivors.py`):** Every one of the **95 survivors** was checked against golden RTL via `equiv_make` + `equiv_simple -undef` + `equiv_induct -seq 3` + `equiv_status -assert` (120 s timeout, **0 timeouts**):
  * **`33` formally `proven_equivalent`** (functionally redundant mutants: `mtr_lane.v`: 26, `project.v`: 4, `mtr_crc.v`: 1, `mtr_decode.v`: 1, `unknown`: 1).
  * **`62` `non_equivalent_test_gap`** (genuine remaining simulation test gaps: `mtr_lane.v`: 25, `project.v`: 16, `mtr_btu.v`: 8, `mtr_pinfab.v`: 6, `mtr_host_spi.v`: 3, `mtr_tape.v`: 2, `unknown`: 2).
  * **Effective kill rate (excluding proven-equivalent mutants):** **105/167 (62.9%)**, with `mtr_fifo.v` (3/3), `mtr_crc.v` (5/5), and `mtr_decode.v` (1/1) at **100%** of non-equivalent mutants.
  * Each survivor's exact classification (`proven_equivalent` vs `non_equivalent_test_gap`) is recorded in [`docs/yosys_mutation_200.json`](yosys_mutation_200.json). Note that `mtr_pinfab.v`'s 6 non-equivalent simulation gaps reflect that the mutation runner executes simulation only, whereas open-drain safety properties are additionally verified by `formal/pinfab_safety.sby`.

---

## 6. Post-PnR Gate-Level Tests & Continuous Integration

* **Post-PnR Gate-Level (`test/test.py`, CI `gl_test`):** **9/9 PASS** on the IHP 130 nm gate-level netlist covering 3× SRAMs, UART+FI/RX, SPI Master/Slave, I2C+clock-stretch, USB+TAPE, 10BASE-T, WS2812B, JTAG, PS/2, 1-Wire, NEC 38.02 kHz carrier, CAN 2.0A, and reset-free `pulse_clear` hot-swap into ARM SWD.
* **CI Workflows:** `.github/workflows/gds.yaml` (LibreLane GDS + Precheck + `gl_test`), `.github/workflows/test.yaml` (cocotb RTL), and `.github/workflows/verify.yaml` (4/4 SymbiYosys formal + 8/8 Verilator + 12/12 `sigrok-cli` + 1.5M-cycle all-16-opcode ISA fuzzer on every push, plus nightly/manual 200-mutant Yosys campaign).

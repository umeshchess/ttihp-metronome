# METRONOME-FI Verification Methodology & Evidence

![Real TAPE 60 MHz Logic Analyzer Waveforms](img/waveforms_tape.svg)

Every architectural, timing, and protocol claim in METRONOME-FI is backed by five independent verification layers—including third-party protocol decoders (`sigrok-cli`), unbounded formal proofs (`sby` + Z3), a 105k-cycle differential ISA fuzzer, a 200-mutant whole-RTL Yosys campaign, and post-PnR gate-level simulations (`gl_test`).

---

## 1. Blind-Protocol Proof of Post-Tapeout Programmability

Before writing RTL, five protocols were pre-committed in [`docs/blind_protocols.txt`](blind_protocols.txt) (commit `13f4e31`, Dec 15, 2026):
1. **PS/2 Bidirectional Open-Drain** (`firmware/ps2_bidir.mtr`, 29 words)
2. **Dallas 1-Wire Open-Drain** (`firmware/onewire_master.mtr`, 44 words)
3. **WS2812B 800 kHz NeoPixel** (`firmware/ws2812b_tx.mtr`, 21 words)
4. **NEC 38.02 kHz Modulated Infrared** (`firmware/nec_ir_tx.mtr`, 35 words)
5. **IEEE 1149.1 JTAG TAP Controller** (`firmware/jtag_master.mtr`, 48 words)

All 5 were implemented purely in `.mtr` assembly after silicon freeze and verified by independent pin-level BFMs (`test/tb_blind_protocols.sv`), `sigrok-cli`, and post-PnR gate-level cocotb tests (`test/test.py`).

---

## 2. Independent Third-Party Protocol Decoding (`sigrok-cli`)

`python3 tools/run_sigrok_verify.py` builds and runs `test/tb_sigrok_tape.sv`, captures real 60 MHz pin activity inside the on-chip **TAPE SRAM** (`0x8000`), exports VCDs via `tools/tape_to_vcd.py`, and feeds them into upstream **`sigrok-cli`** protocol decoders (**12/12 PASS**):
* UART 1 Mbps (`0xA5`, `0x5A`), SPI Modes 0, 1, 2, 3 (5 MHz, `0xA5`/`0x3C`), I2C Open-Drain (`0x53W`, ACK, STOP), CAN 2.0A 1 Mbps (`ID=0x123`, `0xA500`, `CRC-15=0x2DA2`), Low-Speed USB 1.5 Mbps (`SOP`, 3× `Stuff bit: 0`, `EOP`), Dallas 1-Wire (`Reset/presence: true`, `0xCC`, `0x5A`), PS/2 (`0xED`, `Parity OK`), JTAG (`SHIFT-DR`, `SHIFT-IR`), and ARM SWD (`IDCODE`, `OK`, `0x2BA01477`).

---

## 3. Formal k-Induction Proofs (`SymbiYosys + Z3`)

All 4 formal suites pass unbounded k-induction (`bash tools/run_verify.sh`):
* `formal/pinfab_safety.sby`: Proves open-drain zero-contention (`!(uio_oe[k] && uio_out[k])`) and reset safety under arbitrary firmware and active fault injection.
* `formal/lane_tc1.sby`: Proves TC1 non-blocking timing determinism (`1 + rep` cycles) and call-stack bounds.
* `formal/fifo_integrity.sby`: Proves 4-deep FIFO overflow/underflow pointer invariants.
* `formal/tape_safety.sby`: Proves TAPE never writes to SRAM when disarmed or complete.

---

## 4. Whole-RTL Yosys Mutation Campaign (`tools/run_yosys_mutate.py`)

Rather than relying only on hand-picked mutants, we ran an automated **200-mutant whole-RTL Yosys campaign** (`seed=20261219`) across the synthesized chip netlist:
* **Baseline (original 5 suites):** **56/200 killed (28.0%)** — surfaced real verification blind spots: Lane 1 BTU TX, Lane 0 BTU RX, fractional DPLL accumulators, 4-deep FIFO boundaries, and debug CSRs were asymmetric across lanes.
* **After adding `test/tb_mut_killer.sv` (symmetric dual-lane ISA/ALU/FIFO/CSR + swapped L1→L0 USB/10BASE-T/CAN + pinfab bridge/glitch/OD-fault/TAPE-pattern):** **105/200 killed (52.5%)** on the exact same seed (`mtr_fifo.v` **100%**, `mtr_crc.v` **83.3%**, `mtr_btu.v` **70.4%**).
* All 95 remaining survivors are audited in [`docs/yosys_mutation_200.json`](yosys_mutation_200.json) (primarily upper counter/address bits, unexercised lane sub-ops, and pinfab OD clamps already killed by formal k-induction).

---

## 5. Differential ISA Fuzzing & Post-PnR Gate-Level Tests

* **ISA Fuzzer (`python3 tools/run_isa_fuzz.py`):** Compares Verilator RTL cycle-for-cycle (PC, X, Y, OSR, ISR, OUT, OE, flags, status, RX FIFO) against the standalone Python ISS (`tools/mtr_iss.py`) across randomized instruction streams — **0 mismatches** (30k–105k cycles).
* **Post-PnR Gate-Level (`test/test.py`, CI `gl_test`):** **9/9 PASS** on the IHP 130 nm gate-level netlist covering 3× SRAMs, UART+FI/RX, SPI Master/Slave, I2C+clock-stretch, USB+TAPE, 10BASE-T, WS2812B, JTAG, PS/2, 1-Wire, NEC 38.02 kHz carrier, CAN 2.0A, and reset-free `pulse_clear` hot-swap into ARM SWD.

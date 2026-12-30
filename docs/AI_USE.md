# AI Tooling Disclosure & Verification Accountability

This document details how LLM coding assistants were used during the design, implementation, and verification of **METRONOME-FI**, what was authored or directed manually, and which concrete bugs were surfaced and resolved through independent verification.

---

## 1. Division of Work

| Area | Role of Author | Role of LLM Assistance | Independent Verification Gate |
|---|---|---|---|
| **Architecture & ISA (`spec/isa.yaml`)** | Defined the dual-lane lockstep concept, 3× 512×32 SRAM layout, TC1/TC2 timing contract, BTU/CRC offload split, inline fault injector, and TAPE logic analyzer | Helped draft YAML schema, opcode bit-packing tables, and boilerplate decoder generator (`tools/gen_isa.py`) | 1.5M-cycle all-16-opcode differential fuzzer (`tools/run_isa_fuzz.py`) + 4/4 Z3 k-induction proofs |
| **Synthesizable RTL (`src/*.v`)** | Directed micro-architectural partitioning, pin-fabric safety invariants, and timing-closure refactors (1-bit CRC LFSR, shared barrel shifter, pre-SRAM arithmetic) | Accelerated iterative Verilog coding, module wiring, and STA-driven combinational path splitting | Yosys lint/synthesis, LibreLane multi-corner STA (`+1.543 ns` slow setup slack), KLayout DRC, Netgen LVS, cocotb `gl_test` |
| **Firmware (`firmware/*.mtr`)** | Selected the 5 pre-committed blind protocols (`docs/blind_protocols.txt`, Dec 15, 2026) and defined protocol timing/electrical requirements | Assisted with assembly coding and cycle-count tuning for the 12 protocol programs | Independent pin-level SV BFMs + 12/12 upstream `sigrok-cli` protocol decoders + post-PnR `gl_test` |
| **Verification & Tooling (`test/`, `formal/`, `tools/`)** | Set verification standards (k-induction, differential ISS, third-party `sigrok-cli`, whole-RTL mutation, Yosys equivalence triage) and executed all runs locally/CI | Scaffolded SystemVerilog testbenches, Python CLI tools (`mtr_asm.py`, `mtr_iss.py`, `mtr_cfg.py`, `mtr_run.py`, `run_yosys_mutate.py`, `gen_figures.py`), and SVG/Matplotlib plotting scripts | Reproducible one-command CI runs (`.github/workflows/verify.yaml`, `gds.yaml`, `test.yaml`) |
| **Documentation (`README.md`, `docs/`)** | Audited metrics against CI artifacts, reviewed technical accuracy, and enforced removal of overclaims | Drafted and edited Markdown tables, guides, and diagrams | Cross-checked line-by-line against `metrics.csv`, `isa_fuzz_report.json`, and `yosys_mutation_200.json`, `yosys_mutation_holdout.json`, `yosys_mutation_holdout2.json`, and `coproc_fuzz_report.json` |

---

## 2. Concrete Bugs Caught by Verification

LLM-accelerated RTL and testbench generation introduced several subtle bugs that only surfaced when subjected to independent formal, gate-level, and mutation checks:

1. **BTU `tx_drive_en` Stale Override on Firmware Hot-Swap (`src/project.v`):**
   - *How it was caught:* When adding the post-PnR gate-level test that hot-swaps Lane 0 from CAN 2.0A (BTU-driven) directly into ARM SWD (lane-driven) via `pulse_clear` without pulsing `rst_n`, SWDIO remained stuck under the BTU pad override.
   - *Fix:* Applied a 4-line fix in `src/project.v` so `pulse_clear` resets BTU `tx_drive_en` alongside lane state, then re-ran the full CI `gds` → `precheck` → `gl_test` flow (run `50403208415`).
2. **Asymmetric Lane & Coprocessor Test Blind Spots (Whole-RTL Mutation Campaign):**
   - *How it was caught:* Running `tools/run_yosys_mutate.py --count 200 --seed 20261219` against the initial 5 test suites yielded only **56/200 killed (28.0%)**. Inspecting survivors showed our protocol tests always ran TX on Lane 0 and RX on Lane 1, leaving Lane 1 BTU TX, Lane 0 BTU RX, fractional DPLL accumulators, 4-deep FIFO boundary flags, and debug CSRs weakly covered.
   - *Fix:* Added `test/tb_mut_killer.sv` (symmetric L0/L1 ISA/ALU/FIFO/CSR tests + swapped L1→L0 USB/10BASE-T/CAN + pinfab bridge/glitch/OD-fault/TAPE-pattern checks), raising raw kills to **105/200 (52.5%)** on the same seed. Subsequent Yosys equivalence triage (`tools/triage_survivors.py`) proved **33** survivors functionally equivalent and explicitly labeled the remaining **62** as real simulation test gaps (**105/167 = 62.9%** effective).
3. **60 MHz Timing Violations in Initial Combinational Paths:**
   - *How it was caught:* Early LibreLane STA runs on `ihp-sg13cmos5l` failed 60 MHz setup timing across the multi-bit parallel CRC XOR tree and chained `OUT`/`IN` mask+shifter paths through `sram_dout`.
   - *Fix:* Replaced the parallel CRC with a 1-bit-per-cycle programmable LFSR (`mtr_crc.v`), pre-rotated OSR/CSR masks ahead of `sram_dout`, and split 13-bit immediate arithmetic into a 4+4+5 carry-select adder (`mtr_lane.v`), achieving `+1.543 ns` slow-corner setup slack (`66.11 MHz` worst-case Fmax).
4. **Fuzzer Blind Spot on Coprocessor & Fault-Injection Opcodes:**
   - *How it was caught:* Code review noted that the initial differential fuzzer (`105k` cycles) omitted `CRC`, `TXB`, `RXB`, `XLANE`, and `SYS` (`FAULT`/`TRACE_MARK`/`BTU_CTL`).
   - *Fix:* Extended `tools/mtr_iss.py`, `test/tb_isa_fuzz.sv`, and `tools/run_isa_fuzz.py` to fuzz all **16 opcodes** plus pre-clock sideband command outputs across **10 seeds / 10,000 programs / 1,500,000 cycles** (`0` mismatches, `docs/isa_fuzz_report.json`).

---

## 3. Reproducibility

No claim in this repository depends on unverified model output. Every metric and proof can be independently re-executed via `.github/workflows/verify.yaml`, `.github/workflows/gds.yaml`, `bash tools/run_verify.sh`, `python3 tools/run_sigrok_verify.py`, `python3 tools/run_isa_fuzz.py 1000 20261219 --seeds 10`, and `python3 tools/triage_survivors.py`.

# Sealed Post-Freeze Round & Verifiable Blind Mutation Results

> **Classification:** Self-implemented, randomly drawn (not an independent third-party benchmark). The pre-committed 10-protocol pool, frozen verification suite, and post-tag Bitcoin mainnet block hash establish that neither the 3 target protocols nor the blind mutation seed were cherry-picked after freezing the RTL (`src/`).

## Cryptographic Provenance & Freeze Verification

| Field | Value |
|---|---|
| **Freeze Tag & Commit** | `sealed-freeze-v1` @ `bc93f77` (`2026-12-30T11:57:39Z`) |
| **Public Randomness Source** | Bitcoin mainnet block `982303` (`2026-12-30T12:15:21Z`, strictly post-tag) |
| **Block Hash** | `000000000000000000003a85c2684522ff93ce27d881729290830108a29818e5` ([verify on mempool.space](https://mempool.space/block/000000000000000000003a85c2684522ff93ce27d881729290830108a29818e5)) |
| **Deterministic Draw Command** | `python3 tools/sealed_draw.py <block_hash> --height 982303 --block-time 2026-12-30T12:15:21Z` |
| **Derived Blind Mutation Seed** | `1283523230` |
| **Drawn Sealed Protocols (3 of 10)** | **SENT**, **DShot**, **Modbus-RTU** |
| **RTL Freeze Check (`git diff sealed-freeze-v1 -- src/`)** | Empty (0 lines modified) |

## Part 1 — Verifiable Blind Mutation & 2-Stage Formal Triage (`seed=1283523230`)

Executed against the frozen 9-suite Verilator + `pinfab_formal` harness (`docs/yosys_mutation_btc982303.json`):

| Metric | Result | Notes |
|---|---|---|
| **Sampled Mutants** | 200 | Whole-RTL Yosys `mutate` (`400.3 s` sim + `699.6 s` formal triage) |
| **Raw Killed (Sim + Formal)** | **143 / 200 (71.5%)** | `142` simulation + `1` formal (`pinfab_formal`) |
| **Proven Equivalent (Stage 1)** | 7 | Induction-proven functionally identical |
| **`cex_divergent` (SRAM-cut upper bound)** | 47 | Stage 2 ABC PDR divergence under unconstrained SRAM-port cut model |
| **Unproven (Timeouts / Errors)** | 3 | 2 × 45 s PDR timeouts + 1 Yosys error |
| **Triage-Adjusted Kill Band** | **74.1% – 75.3%** | `143/193` (lower) to `143/190` (upper if timeouts equivalent) |
| **Per-Block Highlights** | `mtr_host_spi.v`: `7/7` (100%), `mtr_pinfab.v`: `3/3` (100%), `mtr_crc.v`: `8/9` (88.9%) | Consistent with earlier blind seed `20270515` (`74.7% – 75.1%`) |


### Real-SRAM Witness Replay Audit (`tools/replay_sram_cex.py`)

Replaying all **47 / 47** Stage-2 `abc pdr` SRAM-cut witnesses from `docs/yosys_mutation_btc982303.json` against real behavioral `RM_IHPSG13_1P_512x32_c2_bm_bist` macros in Verilator (`docs/sram_cex_replay_btc982303.json`, `191.7 s`):

- **Confirmed pin-observable on real SRAMs:** **1 / 47** (`MUT=97`, `src/project.v:100.45-100.62`, consistent host-preloadable image, `pin_preload_cyc=117`).
- **Did not reproduce on real SRAMs (`sram_cut_artifact`):** **46 / 47** (**19** explicitly relied on physically impossible multi-value reads of the same unwritten SRAM address; **27** triggered only on cut-boundary ports or unconstrained initial state).
- *Caveat:* Empirical replay of the specific Stage-2 witness confirms that `cex_divergent` is a conservative SRAM-cut upper bound, not a formal proof that no other real-SRAM distinguishing trace exists.

## Part 2 — Sealed Protocol Implementations on Frozen RTL (`3/3 PASS`)

![Real 60 MHz TAPE Waveforms — SENT, DShot600, Modbus-RTU](img/sealed_protocols_tape.svg)

All three drawn protocols were implemented strictly as `.mtr` firmware + host CSR configuration (`test/tb_sealed_protocols.sv`, `tools/run_sealed_protocols.py`, `docs/sealed_round_results.json`):

| Protocol | Target Spec | Firmware Words (TX / RX) | Closed-Loop Lane 0 ↔ Lane 1 | Independent / Waveform Verification | Status |
|---|---|---|---|---|---|
| **SENT** | SAE J2716 (`3.0 µs`/tick = `180` cyc/tick @ 60 MHz, 56-tick Sync + 8 nibbles + J2716-2010 CRC-4) | 32 / 26 | `sync = 10082 cyc` (56.0 ticks), `0x3A5C37EF` | 60 MHz TAPE VCD parser: `sync_ticks = 56`, `CRC-4 = 0xF` OK, max err `65.05 ns` *(no upstream `libsigrokdecode` decoder)* | **PASS** |
| **DShot** | DShot600 (`600 kbps` = `100` cyc/bit, `T1H=75` / `T0H=38`, on-chip 4-bit XOR checksum) | 33 / 20 | `0x831A` (throttle `1048`, telem `1`, TX+RX on-chip CRC-4 OK) | 60 MHz TAPE VCD parser: 16 bits, `T1H = 1250.0 ns`, `T0H = 633.3 ns`, `CRC-4 = 0xA` OK *(no upstream `libsigrokdecode` decoder)* | **PASS** |
| **Modbus-RTU** | `1.00 Mbps` 8N1 + `4.0`-char silent framing + HW CRC-16/Modbus (`poly=0xA001`) | 33 / 20 | `01 03 00 0A 00 02 E4 09`, HW `crc_ok = 1` | Upstream `sigrok-cli -P uart,modbus`: `Slave ID: 1`, `Function 3: Read Holding Registers`, `Start at address 0xA / 30011`, `Read 2 units of data`, `CRC correct` | **PASS** |

## Part 3 — Multi-Protocol Hardware Fault-Injection Sweep (`CAN 2.0A`, `USB LS`, `10BASE-T`)

Reproducible via `tools/run_fi_sweep.py` and `tools/run_multiprotocol_fi.py` (`docs/fi_sweep_multiprotocol.json`):

| Protocol | Bitrate | Single-Bit Sweep Detected | 2/3/4-Bit Burst Sweep Detected | Upstream `sigrok-cli` Cross-Check |
|---|---|---|---|---|
| **CAN 2.0A** | 1.00 Mbps (`60` cyc/bit) | **52 / 52 (100.0%)** protected bits | **147 / 147 (100.0%)** | `can` |
| **Low-Speed USB** (`DATA0`) | 1.50 Mbps (`40` cyc/bit) | **58 / 58 (100.0%)** (`35` CRC-16, `4` stuff+CRC-16, `15` EOP/framing, `3` SYNC, `1` PID) | **144 / 144 (100.0%)** (`111` EOP/framing, `15` stuff+CRC-16, `18` CRC-16) | `usb_signalling,usb_packet` (clean: `DATA0 [ FF FF 3C ] CRC16: 0xEEFF`) |
| **10BASE-T Ethernet** | 10.00 Mbps (`6` cyc/bit) | **63 / 64 (98.4%)** (`63` CRC-32; bit 0 slipped 1 bit without SFD and retained residue `0xDEBB20E3`) | **186 / 186 (100.0%)** (`186` CRC-32) | None *(no upstream `libsigrokdecode` 10BASE-T/Manchester decoder)* |

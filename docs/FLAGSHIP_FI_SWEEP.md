# Flagship Demo: Closed-Loop Full-Frame CAN 2.0A Single-Bit Hardware Fault-Injection Sweep

![CAN 2.0A Single-Bit Hardware Fault-Injection Sweep](img/fi_sweep.svg)

## Single-Chip Closed-Loop Experimental Setup

Running the closed-loop experiment inside one 60 MHz ASIC keeps initiator and receiver firmware identical between clean and faulted runs, applies cycle-exact pad-level fault injection in hardware without modifying firmware, and records the faulted waveforms on-chip at 60 MHz:

1. **Lane 0 (Initiator + Hardware Bit-Stuffer + CRC-15):** Transmits a real 1.00 Mbps CAN 2.0A frame (`ID=0x123`, `DLC=2`, `DATA=0xA5 0x00`, hardware `CRC-15=0x2DA2`) with ISO 11898 5-bit dynamic stuffing (`firmware/can_tx_fi_lead.mtr`, 22 instructions).
2. **Inline Hardware Fault Injector (`mtr_pinfab`, `REG 0x0004`):** Injects a cycle-exact **54-cycle (900 ns) bit-flip** directly into the pad mux on `P0` across every single physical wire bit (`0..52`) in turn—without touching either lane's firmware.
3. **Lane 1 (Unmodified Target Receiver):** Runs unmodified `firmware/can_rx.hex` (20 instructions), performing live 60 MHz DPLL recovery, hardware CAN bit-unstuffing (`btu_rxerr`), and hardware CRC-15 residue validation (`crc_ok`).
4. **TAPE 60 MHz Logic Analyzer (`u_sram_tape`) + Independent `sigrok-cli` Verification:** Captures the real faulted pad transitions in the third 512×32 SRAM on every iteration, exports VCDs via `tools/tape_to_vcd.py`, and feeds all 54 captures (clean baseline + 53 single-bit faults) into upstream **`sigrok-cli -P can`**.

---

## Measured Results (`docs/fi_sweep_can.json`)

| Metric | Value | Notes |
|---|---:|---|
| **Frame Under Test** | CAN 2.0A @ **1.00 Mbps** | `ID=0x123`, `DLC=2`, `DATA=0xA500`, `CRC-15=0x2DA2` |
| **Total Physical Wire Bits Swept** | **53 bits** | 1 SOF + 11 ID + 7 CTRL/DLC + 16 DATA + **2 HW Stuff Bits** + 15 CRC-15 + 1 CRC Delimiter |
| **Clean Baseline (`bit=-1`)** | **PASS** | Lane 1: `crc_ok=1, btu_rxerr=0` · `sigrok-cli`: `123`, `DLC: 2`, `0xa5`, `0x00`, `0x2da2` |
| **Protected Bits Detected by Lane 1 HW** | **52 / 52 (100.0%)** | **0 silent corruptions** across SOF, ID, CTRL, DATA, Stuff bits, and CRC-15 |
| **Detected via Hardware CRC-15 Only** | **45 bits** | `crc_ok=0, btu_rxerr=0` |
| **Detected via Hardware Stuff Error + CRC-15** | **6 bits** | `crc_ok=0, btu_rxerr=1` (bit flip created 6 consecutive identical bits AND broke CRC residue) |
| **Detected via Hardware Stuff Error Only** | **1 bit** (`bit 17`, HW Stuff Bit) | Flipping stuff bit 17 (`1 → 0`) caused a 6-dominant-bit violation (`btu_rxerr=1`) while leaving the destuffed payload/CRC-15 intact (`crc_ok=1`) — proving why ISO 11898 requires **both** bit-stuffing checks and CRC-15 |
| **Unprotected Boundary Bit** | **1 bit** (`bit 52`, CRC Delimiter) | Lies outside CRC-15 and bit-stuffing coverage; expectedly reports `crc_ok=1, btu_rxerr=0` in Lane 1's CRC/unstuff receiver |
| **Independent `sigrok-cli -P can` Outcomes** | **53/53 faulted** | `43` `CORRUPT_FRAME`, `10` `PROTO_ERR` (incl. bit 0 SOF violation, bit 17 stuff error, and bit 52 delimiter violation) |

---

## Reproduce in One Command

```bash
python3 tools/run_fi_sweep.py
```

Runs all 4 closed-loop Verilator experiments (~13 s, 413 total passes: 54 Exp A single-bit + 154 Exp B width×phase + 167 Exp C burst/2-bit + 38 Exp D bit-rate mismatch), exports 54 TAPE VCDs, invokes `sigrok-cli -P can` on every Exp A capture, asserts 100% protected-bit detection and 0 filtered 1-cycle hits, and regenerates `docs/fi_sweep_can.json` and `docs/img/fi_sweep.svg` (also executed automatically on every push in `.github/workflows/verify.yaml`).

---

## Experiment B: Fault Width × Sample-Point Phase Sweep (`154 points`)

Varying inline fault pulse width and phase offset across a target CAN 2.0A bit cell compares `mtr_pinfab` with the 3-tap majority glitch filter disabled vs. enabled (`77` points per mode):

| Mode | Total Points | Faults Caught | 1-Cycle Glitch Hits | Takeaway |
|---|---:|---:|---:|---|
| **3-Tap Filter OFF** | 77 | 24 | **1** | Single-cycle (16.7 ns) glitch at the DPLL sample point propagates into Lane 1 |
| **3-Tap Filter ON** | 77 | 23 | **0** | Hardware 3-tap majority filter suppresses 1-cycle glitches cleanly |

---

## Experiment C: Multi-Bit Burst & Dual-Bit Fault Sweep (`167 points`)

| Fault Class | Cases | Caught | Escaped | Breakdown |
|---|---:|---:|---:|---|
| **Multi-Bit Burst Faults** | 147 | **147 (100.0%)** | 0 | `131` `CRC15_FAIL`, `16` `STUFF_AND_CRC` |
| **Dual-Bit Faults** | 20 | **20 (100.0%)** | 0 | `14` `CRC15_FAIL`, `6` `STUFF_AND_CRC` |

---

## Experiment D: Bit-Rate Mismatch Tolerance (`38 runs`: 19 clean + 19 with FI)

> **Scope & Architecture Note (Why `-8%..+10%` Exceeds ISO 11898 ~1.58%):** Lane 0 and Lane 1 share a single 60.0 MHz clock domain; Lane 0 transmits at nominal `60.00` cycles/bit (1.00 Mbps) while Lane 1's Bresenham fractional divisor (`16'h1107` `cfg_period`/`cfg_frac` and `16'h1108` `cfg_rx_ph`) is swept across **`-12%` to `+15%`** (including `±1%, ±2%, ±3%, ±5%`), both **without FI** and **with a 54-cycle inline bit-flip on DATA bit 20**. Unlike an ISO 11898 CAN controller that clamps phase corrections to a Synchronization Jump Width (SJW, yielding ~1.58% oscillator tolerance), `src/mtr_btu.v` (`rx_do_resync`, lines 300 & 430–431) performs an **unclamped hard reset** (`rx_cnt <= 16'd1`) on every valid RX edge (`rx_cnt > 1`). Because CAN bit-stuffing guarantees an edge at least every 5 bit times and `rx_nrz_ph` samples at mid-bit (`0.50` bit), accumulated drift crosses the sampling boundary near `5 × mismatch ≈ 50%` (`-9%` / `+11%`). This gives METRONOME's generic protocol-agnostic DPLL wide steady-state bit-rate capture range, at the known trade-off of lower immunity to single-edge phase jitter than an SJW-bounded CAN-only DPLL.

### Summary (`docs/fi_sweep_can.json`)

| Condition | Cases | Decoded Cleanly | First Failure Threshold | Notes |
|---|---:|---:|---|---|
| **Without FI (Clean Frame)** | 19 | **12 / 19** (`-8%` to `+10%`) | **`-9%`** (fast RX) / **`+11%`** (slow RX) | All `±1%, ±2%, ±3%, ±5%` points decode cleanly (`crc_ok=1, btu_rxerr=0`) |
| **With Inline HW FI (DATA bit 20)** | 19 | **0 / 19** (**19/19 detected**, 0 escapes) | Caught across entire `-12%..+15%` range | `CRC15_FAIL` (`-9%..+15%`), `STUFF_AND_CRC` (`-12%, -10%`) |

### Per-Point Measured Results

| RX Bit-Rate Mismatch | RX Effective Cycles/Bit | Clean Outcome (`fi=0`) | FI Outcome (`fi=1`, bit 20) |
|---:|---:|---|---|
| `-12%` | `52.801` | `STUFF_AND_CRC` (`crc_ok=0, rxerr=1`) | `STUFF_AND_CRC` |
| `-10%` | `54.000` | `STUFF_AND_CRC` (`crc_ok=0, rxerr=1`) | `STUFF_AND_CRC` |
| **`-9%`** | `54.602` | **`CRC15_FAIL`** *(first negative failure)* | `CRC15_FAIL` |
| `-8%` | `55.199` | `CLEAN_DECODE` | `CRC15_FAIL` |
| `-5%` | `57.000` | `CLEAN_DECODE` | `CRC15_FAIL` |
| `-3%` | `58.199` | `CLEAN_DECODE` | `CRC15_FAIL` |
| `-2%` | `58.801` | `CLEAN_DECODE` | `CRC15_FAIL` |
| `-1%` | `59.398` | `CLEAN_DECODE` | `CRC15_FAIL` |
| `0%` | `60.000` | `CLEAN_DECODE` | `CRC15_FAIL` |
| `+1%` | `60.602` | `CLEAN_DECODE` | `CRC15_FAIL` |
| `+2%` | `61.199` | `CLEAN_DECODE` | `CRC15_FAIL` |
| `+3%` | `61.801` | `CLEAN_DECODE` | `CRC15_FAIL` |
| `+5%` | `63.000` | `CLEAN_DECODE` | `CRC15_FAIL` |
| `+8%` | `64.801` | `CLEAN_DECODE` | `CRC15_FAIL` |
| `+10%` | `66.000` | `CLEAN_DECODE` | `CRC15_FAIL` |
| **`+11%`** | `66.602` | **`CRC15_FAIL`** *(first positive failure)* | `CRC15_FAIL` |
| `+12%` | `67.199` | `CRC15_FAIL` | `CRC15_FAIL` |
| `+14%` | `68.398` | `CRC15_FAIL` | `CRC15_FAIL` |
| `+15%` | `69.000` | `CRC15_FAIL` | `CRC15_FAIL` |

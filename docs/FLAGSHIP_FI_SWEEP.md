# Flagship Demo: Closed-Loop Full-Frame CAN 2.0A Single-Bit Hardware Fault-Injection Sweep

![CAN 2.0A Single-Bit Hardware Fault-Injection Sweep](img/fi_sweep.svg)

## Single-Chip Closed-Loop Experimental Setup

Standard protocol emulators (RP2040 PIO, SPI/I2C bridges) generate clean traffic; external fault injectors require separate FPGAs and external logic analyzers. **METRONOME-FI** executes the **entire closed-loop security & compliance experiment inside one 60 MHz ASIC**:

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
| **Independent `sigrok-cli -P can` Outcomes** | **52/53 faulted** | `48` `CORRUPT_FRAME`, `4` `PROTO_ERR` (incl. bit 0 SOF violation & bit 17 stuff error), `1` `CLEAN_DECODE` (bit 52 delimiter) |

---

## Reproduce in One Command

```bash
python3 tools/run_fi_sweep.py
```

Runs the full 54-pass Verilator chip simulation (~2.4 s), exports 54 TAPE VCDs, invokes `sigrok-cli -P can` on every capture, asserts 100% protected-bit detection, and regenerates `docs/fi_sweep_can.json` and `docs/img/fi_sweep.svg` (also executed automatically on every push in `.github/workflows/verify.yaml`).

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

> **Scope Note:** Lane 0 and Lane 1 share a single 60.0 MHz clock domain in this on-chip loopback sweep; inter-node oscillator frequency skew is not stressed.

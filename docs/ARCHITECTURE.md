# METRONOME-FI Architecture & Physical Design Deep-Dive

![METRONOME-FI Top-Level Architecture](img/architecture.svg)

## 1. Design Philosophy: A Closed-Loop Protocol & Fault-Injection Lab on One Chip

Most programmable protocol emulators stop at generating or receiving waveforms. **METRONOME-FI** integrates four tightly coupled subsystems into a single **60.0 MHz** clock domain on an 8×4 Tiny Tapeout IHP 130 nm CMOS5L tile:

1. **Dual Lockstep Microcoded Lanes (`mtr_lane.v`, `mtr_decode.v`, `mtr_fifo.v`):** Two independent 32-bit execution engines backed by dedicated **512×32 hardened IHP SRAM macros** (`u_sram_l0`, `u_sram_l1`). Every non-blocking instruction (TC1) executes in `1 + rep` cycles with zero pipeline hazards and zero branch penalties.
2. **Hardwired Bit-Timing & CRC Coprocessors (`mtr_btu.v`, `mtr_crc.v`):** Offloads high-speed line coding (NRZ, NRZI, Manchester), Bresenham fractional baud-rate DPLL, USB/CAN bit-stuffing & unstuffing, and 1–32-bit reflected/non-reflected CRC computation—enabling **full 10 Mbps 10BASE-T RX** and **1.5 Mbps Low-Speed USB with SE0** without overflowing a 60 MHz software loop.
3. **Zero-Contention Pin Fabric + Inline Fault Injector (`mtr_pinfab.v`):** Hardware-enforced open-drain clamping (`!(uio_oe[k] && uio_out[k])`, formally proven by SymbiYosys k-induction), per-pin Lane 0/1 ownership muxing, inline pin bridging, 2-FF input synchronizers with optional 3-tap majority glitch filtering, and a cycle-exact mid-bit fault injector (`SYS FAULT`: bit-flip, stuck-0, stuck-1).
4. **TAPE 60 MHz On-Chip Logic Analyzer (`mtr_tape.v`):** A third hardened **512×32 SRAM** (`u_sram_tape`) recording run-length-encoded (`{delta[12:0], pins[18:0]}`) pin transitions at full 60 MHz with immediate, pattern, fault, and `TRACE_MARK` triggers.

---

## 2. 32-Bit Fixed-Width ISA (`spec/isa.yaml`)

All instructions are 32 bits wide and fetched in 1 cycle directly from each lane's SRAM:

| Bits | Field | Function |
|---|---|---|
| `[31:28]` | `OP[3:0]` | 16 opcodes (`JMP`, `WAIT`, `SET`, `OUT`, `IN`, `MOV`, `ALU`, `FIFO`, `TXB`, `RXB`, `CRC`, `CALL`, `RET`, `XLANE`, `SYS`, `NOP`) |
| `[27:23]` | `REP[4:0]` | Cycle repeat suffix (`0..31` → `1..32` exact cycles on any TC1 instruction) |
| `[22:19]` | `SS[3:0]` | Side-set pin output (simultaneous clock/strobe toggle with zero cycle overhead) |
| `[18:0]` | `ARGS` | Opcode-specific target PC, register/immediate, shift count, or BTU/CRC action |

Every lane has CSR-relocatable pin bases (`PINCFG`: `out_base`, `set_base`, `in_base`, `ss_base`), so an unmodified binary like `firmware/ws2812b_tx.hex` runs on `uio[0]` on Lane 0 or relocated to `uio[4]` on Lane 1 concurrently with 5 MHz SPI on `uio[3:0]` with **0 cycles of cross-lane jitter**.

---

## 3. Physical Design & 60 MHz Multi-Corner Timing Closure (`ihp-sg13cmos5l`)

![METRONOME-FI GDS Layout](img/gds_layout.png)

Closing 60.0 MHz across all corners with **three hardened `RM_IHPSG13_1P_512x32_c2_bm_bist` macros** in an 8×4 tile footprint (`1,225,260 µm²`) required three targeted RTL micro-architecture optimizations:

* **5× Smaller 1-Bit Generic CRC (`mtr_crc.v`):** Replaced parallel multi-bit XOR trees with a clean 1-bit-per-cycle programmable LFSR supporting arbitrary polynomials (1–32 bits, reflected/non-reflected), cutting CRC area ~5× while keeping 10BASE-T 10 Mbps (6 cycles/bit) and USB/CAN well within budget.
* **Shared Lane Shifter & Add/Sub Datapath (`mtr_lane.v`):** Consolidated OSR/ISR barrel shifts and X/Y/immediate ALU adders onto shared datapaths to reduce Metal3 routing congestion around the 3 SRAM macro channels.
* **Reset-Free Hot-Swap (`pulse_clear`):** Soft lane clear (`REG_CTRL[17:16]`) resets both lane state and BTU `tx_drive_en`, allowing live protocol switching (e.g., CAN 2.0A → ARM SWD or 10BASE-T → SPI) without pulsing `rst_n`.

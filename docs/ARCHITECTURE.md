# METRONOME-FI Architecture, Prior-Art Trade-Offs & Physical Design

![METRONOME-FI Top-Level Architecture](img/architecture.svg)

## 1. Design Philosophy: A Closed-Loop Protocol & Fault-Injection Lab on One Chip

Most programmable protocol emulators stop at generating or receiving waveforms. **METRONOME-FI** integrates four tightly coupled subsystems into a single **60.0 MHz** clock domain on an 8×4 Tiny Tapeout IHP 130 nm CMOS5L tile:

1. **Dual Lockstep Microcoded Lanes (`mtr_lane.v`, `mtr_decode.v`, `mtr_fifo.v`):** Two independent 32-bit execution engines backed by dedicated **512×32 hardened IHP SRAM macros** (`u_sram_l0`, `u_sram_l1`). Every non-blocking instruction (TC1) executes in `1 + rep` cycles with zero pipeline hazards and zero branch penalties.
2. **Hardwired Bit-Timing & CRC Coprocessors (`mtr_btu.v`, `mtr_crc.v`):** Offloads high-speed line coding (NRZ, NRZI, Manchester), Bresenham fractional baud-rate DPLL, USB/CAN bit-stuffing & unstuffing, and 1–32-bit reflected/non-reflected CRC computation—enabling **full 10 Mbps 10BASE-T RX** (6 cycles/bit) and **1.5 Mbps Low-Speed USB with SE0** without overflowing a 60 MHz software loop.
3. **Zero-Contention Pin Fabric + Inline Fault Injector (`mtr_pinfab.v`):** Hardware-enforced open-drain clamping (`!(uio_oe[k] && uio_out[k])`, proven by SymbiYosys k-induction), per-pin Lane 0/1 ownership muxing, inline pin bridging, 2-FF input synchronizers with optional 3-tap majority glitch filtering, and a cycle-exact mid-bit fault injector (`SYS FAULT`: bit-flip, stuck-0, stuck-1).
4. **TAPE 60 MHz On-Chip Logic Analyzer (`mtr_tape.v`):** A third hardened **512×32 SRAM** (`u_sram_tape`) recording run-length-encoded (`{delta[12:0], pins[18:0]}`) pin transitions at full 60 MHz with immediate, pattern, fault, and `TRACE_MARK` triggers.

---

## 2. Comparison with Prior Art: RP2040 PIO & TI Sitara PRU

The architecture deliberately borrows the best primitives from Raspberry Pi's **RP2040 PIO** and Texas Instruments' **PRU-ICSS**, while changing key choices to fit an ASIC-sized protocol verification & fault-injection target:

| Dimension | RP2040 PIO | TI Sitara PRU-ICSS | **METRONOME-FI (This Design)** | Why We Changed It |
|---|---|---|---|---|
| **Instruction Memory** | 32 × 16-bit shared across 4 SMs (registers/FFs) | 4–12 KB per PRU core (SRAM) | **512 × 32-bit dedicated SRAM per lane** (2× hardened macros) | 32 instructions forces host CPU intervention on multi-phase protocols (JTAG TAP, 1-Wire, ARM SWD, PS/2). Dedicated 512-word SRAM fits complete autonomous protocols with room to spare. |
| **Instruction Width & Timing** | 16-bit, 1 cyc + 0..31 delay + side-set | 32-bit RISC (5 ns/cyc, no side-set, no repeat suffix) | **32-bit, 1 cyc + `rep 0..31` + 4-bit side-set** | Keeps PIO's single-cycle side-set and delay suffix (critical for zero-jitter bit banging) while using 32 bits to carry full 16-bit immediates, 9-bit jump targets, and rich ALU/coprocessor ops without multi-instruction workarounds. |
| **Subroutines & Counters** | No `CALL`/`RET`; two 32-bit scratch regs (`X`/`Y`) | Software stack in RAM; 30× 32-bit GPRs | **4-deep hardware `CALL`/`RET` stack + 16-bit countdown timer + `X`/`Y`** | Hardware `CALL`/`RET` makes bit/byte subroutines compact (e.g., 1-Wire slots, JTAG TMS shifts), while a free-running countdown timer enables bounded `WAIT` timeouts without stalling a core forever. |
| **Line Coding, DPLL & CRC** | None (software loops or external CPU/DMA) | Optional MII/UART peripherals; mostly software | **Per-lane hardwired BTU (DPLL, NRZ/NRZI/Manch, USB/CAN stuffing) + 1–32b CRC** | At 60 MHz, 10 Mbps Manchester RX is only 6 cycles/bit and 1.5 Mbps USB requires NRZI + 6-ones stuffing + CRC-16 + SE0 detection. Software bit-banging cannot close these cleanly; offloading them to BTU/CRC keeps lane firmware under 25 words. |
| **Open-Drain & Fault Injection** | Pad mux only; software can accidentally drive high | Software GPIO control | **Hardware OD clamp (`!(oe && out)`) + cycle-exact `SYS FAULT` + inline bridge** | Open-drain safety is enforced structurally at the pad boundary (proved by k-induction) even during active fault injection, letting the chip act as an in-line bus fault injector without bus contention. |
| **Observability** | External logic analyzer required | External trace or shared DDR | **Dedicated 3rd 512×32 SRAM (`TAPE`) capturing 19 pins @ 60 MHz RLE** | Self-contained closed-loop verification: capture real on-chip pad transitions at full clock rate and decode them directly in GTKWave or `sigrok-cli`. |

---

## 3. 32-Bit Fixed-Width ISA (`spec/isa.yaml`)

All instructions are 32 bits wide and fetched in 1 cycle directly from each lane's SRAM:

| Bits | Field | Function |
|---|---|---|
| `[31:28]` | `OP[3:0]` | 16 opcodes (`JMP`, `WAIT`, `SET`, `OUT`, `IN`, `MOV`, `ALU`, `FIFO`, `TXB`, `RXB`, `CRC`, `CALL`, `RET`, `XLANE`, `SYS`, `NOP`) |
| `[27:23]` | `REP[4:0]` | Cycle repeat suffix (`0..31` → `1..32` exact cycles on any TC1 instruction) |
| `[22:19]` | `SS[3:0]` | Side-set pin output (simultaneous clock/strobe toggle with zero cycle overhead) |
| `[18:0]` | `ARGS` | Opcode-specific target PC, register/immediate, shift count, or BTU/CRC action |

Every lane has CSR-relocatable pin bases (`PINCFG`: `out_base`, `set_base`, `in_base`, `ss_base`), so an unmodified binary like `firmware/ws2812b_tx.hex` runs on `uio[0]` on Lane 0 or relocated to `uio[4]` on Lane 1 concurrently with 5 MHz SPI on `uio[3:0]` with **0 cycles of cross-lane jitter**.

---

## 4. What This ISA Cannot Do (Architectural Limits)

Being explicit about where METRONOME-FI stops is part of honest engineering:

1. **No Deep Recursion or General-Purpose Data RAM:** The hardware `CALL`/`RET` stack is strictly **4 entries deep** (overflow/underflow sets sticky status bits rather than silently corrupting memory), and there is **no scratchpad RAM**—only `X`, `Y`, `OSR`, `ISR`, `TIMER`, `FLAGS`, and 4-deep 32-bit TX/RX FIFOs. Complex stateful stacks (TCP/IP, full USB enumeration descriptors, SD-card filesystem parsing) belong on the host MCU, not inside a lane.
2. **512-Instruction Static Program Cap per Lane:** Instruction SRAM (`512×32`) has no paging or cache. While all 15 verified protocols are tiny (12–48 words each), a single lane cannot host a giant monolithic multi-protocol ROM simultaneously; switching protocols requires halting/clearing the lane and burst-loading new firmware over host SPI (`CMD=0xC0`).
3. **Pad & Tiny Tapeout Mux Round-Trip Latency (~10 ns + 3 Internal Cycles):** Every external pin traverses the TT multiplexer and IHP 3.3 V pads (~10 ns round-trip), plus 1 registered output flop and a 2-FF input synchronizer (+3 clock cycles = 50 ns internal latency at 60 MHz). A slave protocol cannot inspect an incoming clock edge and respond on the *same* nanosecond edge: synchronous slave bit rates are bounded by this ~60 ns round-trip budget (e.g., 5 MHz SPI master/slave has a 100 ns half-period and closes cleanly; a 25 MHz SPI slave with sub-20 ns MISO turnaround cannot).
4. **Host SPI Bandwidth Ceiling (<= 5 MHz, No DMA):** Because the host SPI slave is oversampled in the 60 MHz clock domain (`SCK <= 5 MHz`, ~500 KB/s practical ceiling) with 4-deep FIFOs per lane, METRONOME-FI cannot stream sustained multi-megabyte payloads (such as continuous 10BASE-T video or USB bulk transfers) without stalling between bursts. It is built for frame-level protocol emulation, compliance testing, and fault injection—not bulk data movement.
5. **No Analog Front-End or Multi-Clock CDR:** All 19 protocol pins are standard 3.3 V digital CMOS pads in one 60 MHz clock domain. Differential or high-voltage buses (CAN, 10BASE-T Ethernet, RS-485, 5 V WS2812B) require external passives/transceivers, and bit rates above ~10 Mbps Manchester (6× oversampling) or ~15 Mbps synchronous exceed the 60 MHz single-domain timing envelope.

---

## 5. Physical Design & 60 MHz Multi-Corner Timing Closure (`ihp-sg13cmos5l`)

![METRONOME-FI GDS Layout](img/gds_layout.png)

Measured from CI signoff run **`50403208415`** (commit `74d87a4`, `gds` + `precheck` + `viewer` + `gl_test` all passing; re-confirmed green on `8e1ebe1` run **`52798711237`** with frozen `src/`):

* **Footprint & Utilization:** 8×4 Tiny Tapeout tiles (`1,225,260 µm²` die, `1,208,170 µm²` core), **38,594 standard cells** (`500,920 µm²`, `2,336` sequential cells) plus **3× `RM_IHPSG13_1P_512x32_c2_bm_bist` macros** (`239,160 µm²`), giving **61.26%** = (500,920 µm² std cells + 239,160 µm² SRAM macros) / 1,208,170 µm² core.
* **Multi-Corner STA @ 60.0 MHz:** Slow corner (`1.08 V, 125 °C`) setup slack **`+1.543 ns`** (`66.11 MHz` worst-case Fmax), typical **`+7.200 ns`** (`105.59 MHz`), fast **`+10.367 ns`** (`158.66 MHz`), worst hold slack **`+0.105 ns`** (`0` setup/hold violations).
* **Physical Checks:** `0` KLayout DRC, `0` Netgen LVS, `0` Antenna, `0` Route DRC.

### Key PPA Optimizations
* **5× Smaller 1-Bit Generic CRC (`mtr_crc.v`):** Replaced parallel multi-bit XOR trees with a 1-bit-per-cycle programmable LFSR supporting arbitrary 1–32-bit polynomials (reflected/non-reflected), cutting CRC area ~5× while keeping 10BASE-T (6 cycles/bit) well within budget.
* **Shared Lane Shifter & Pre-SRAM Arithmetic (`mtr_lane.v`):** Consolidated OSR/ISR barrel shifts onto a single rotator and pre-computed FF-only arithmetic and CSR pin masks ahead of `sram_dout` arrival, removing critical-path congestion around the 3 SRAM macro channels.

### Post-Initial-GDS Bug Fix
* **BTU Hot-Swap Reset (`pulse_clear` in `src/project.v`):** Gate-level testing caught that soft-clearing a lane (`REG_CTRL[17:16]`) reset the lane core but left BTU `tx_drive_en` asserted if the previous firmware had been using the BTU (e.g., hot-swapping from CAN 2.0A directly into ARM SWD without pulsing `rst_n`). A 4-line bug fix was applied to `src/project.v` so `pulse_clear` also resets BTU `tx_drive_en`, after which the full GDS, multi-corner STA, precheck, and post-PnR `gl_test` suite were rebuilt and re-verified cleanly (CI run `50403208415`).

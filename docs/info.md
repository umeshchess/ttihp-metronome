<!---
This file is used to generate your project datasheet. Please fill in the information below and delete any unused
sections.
-->

## How it works

**METRONOME-FI** is a 2-lane lockstep microcoded protocol emulator, inline hardware fault injector, and 60 MHz logic analyzer built for the Tiny Tapeout IHP 130 nm CMOS5L (`ihp-sg13cmos5l`) 8×4 tile footprint.

- **Dual Microcoded Lanes + 3× Hardened 512×32 SRAMs:** Lane 0 (`u_sram_l0`) and Lane 1 (`u_sram_l1`) each execute 32-bit fixed-width instructions from dedicated `RM_IHPSG13_1P_512x32_c2_bm_bist` macros at 1 issue/cycle with zero pipeline hazards, 16-bit hardware timers, side-set pin outputs, 4-deep `CALL`/`RET` stacks, and CSR-relocatable pin bases.
- **Bit-Timing Unit (BTU) & Generic CRC Engine:** Each lane pairs with a Bresenham fractional-divider DPLL supporting NRZ, NRZI, and Manchester line coding, USB/CAN bit-stuffing/unstuffing, and a programmable 1–32-bit CRC engine (IEEE CRC-32, USB CRC-16, CAN CRC-15, USB CRC-5).
- **Zero-Contention Pin Fabric & Inline Fault Injector:** Hardware open-drain enforcement (`!(uio_oe[k] && uio_out[k])`, proven via SymbiYosys k-induction) prevents bus contention even under arbitrary firmware or active mid-bit fault injection (`SYS FAULT`: bit-flip, stuck-0, stuck-1). Soft lane clear (`pulse_clear`) automatically resets BTU pad overrides for reset-free firmware hot-swapping.
- **TAPE 60 MHz Logic Analyzer:** A third hardened 512×32 SRAM (`u_sram_tape`) records run-length-encoded 19-pin state transitions (`{delta[12:0], pins[18:0]}`) at 60 MHz for export to GTKWave and `sigrok-cli` via `tools/tape_to_vcd.py`.

Closed at 60.0 MHz multi-corner STA (+1.543 ns slow-corner setup slack, 66.11 MHz worst-case Fmax, 0 DRC, 0 LVS, CI signoff run `50403208415`, re-confirmed green on `8e1ebe1` run `52798711237`) and verified across **15 protocols**—including **5/5 pre-committed blind protocols** (PS/2, Dallas 1-Wire, WS2812B, NEC 38 kHz IR, IEEE 1149.1 JTAG TAP), **3/3 post-freeze sealed-round protocols** randomly drawn via Bitcoin mainnet block `982303` on frozen `src/` (SENT SAE J2716, DShot600, Modbus-RTU; self-implemented, randomly drawn), plus UART TX/RX+FI, SPI Modes 0–3 (Master & Slave), Open-Drain I2C (Master & Target + clock stretching), 1.5 Mbps Low-Speed USB, 10 Mbps 10BASE-T Ethernet, CAN 2.0A 1 Mbps, and ARM SWD—backed by 4/4 SymbiYosys k-induction proofs, 11/11 Verilator SV suites, upstream `sigrok-cli` independent decodes (12/12 core + USB `usb_packet` + Modbus-RTU), 1.5M-cycle all-16-opcode ISA differential fuzzing, 736-case coprocessor CSR fuzzing, a 6-seed whole-RTL Yosys mutation audit with sound SRAM-cut formal equivalence triage (4 tuned seeds: 598/800 raw / 78.5%–79.1% excl. equiv; frozen blind seed `20270515`: 142/200 raw / 74.7%–75.1%; verifiable post-tag BTC-982303 blind seed `1283523230`: 143/200 raw / 74.1%–75.3%; `mtr_pinfab.v` 34/34 non-equiv), multi-protocol hardware fault-injection sweeps (CAN 2.0A: 52/52 1-bit, 147/147 burst, 20/20 2-bit, `-8%..+10%` bit-rate tolerance; USB LS: 58/58 1-bit, 144/144 burst; 10BASE-T: 63/64 1-bit, 186/186 burst), and 9/9 cocotb RTL/gate-level tests.

## How to test

Connect the Tiny Tapeout RP2350 controller (or any Mode-0 SPI host with `SCK <= 5 MHz`) to the host SPI pins: `ui_in[0]=CS_N`, `ui_in[1]=SCK`, `ui_in[2]=MOSI`, and `uo_out[0]=MISO`. Set the project clock to **60.0 MHz** (120 MHz RP2350 sysclk `/2` PWM) and keep `uio_oe_pico = 0x00`.

1. **Identity & SRAM Check:** Read `0x0000` (returns `0x4D540100`) and write/read test patterns across `0x4000` (Lane 0 SRAM), `0x5000` (Lane 1 SRAM), and `0x8000` (TAPE SRAM).
2. **Load & Run Firmware:** Burst-write (`CMD=0xC0`) any assembled `firmware/*.hex` program into `0x4000` or `0x5000`, configure lane pin/shift/BTU/CRC CSRs (`0x1000`–`0x110E`) and open-drain/ownership masks (`0x0002`–`0x0003`), push TX data to `0x1002`/`0x1102`, and write the run mask to `0x0001`.
3. **Day-1 Bring-Up Script:** Copy `host/metronome_rp2350.py` and `firmware/*.hex` to the RP2350 board and run `m = Metronome(); m.boot(); m.selftest(); m.demo_uart_fi(); m.demo_usb_ls_tape("usb.hex")`.

## External hardware

- **Open-Drain Buses (I2C, Dallas 1-Wire, PS/2):** External Pmod with 4.7 kΩ pull-up resistors to 3.3 V on active `uio[7:0]` lines.
- **Low-Speed USB (1.5 Mbps):** 1.5 kΩ pull-up on D- (`uio[1]`) and 22 Ω series matching resistors on D+/D-.
- **CAN 2.0A (1 Mbps) / 10BASE-T Ethernet (10 Mbps):** External CAN transceiver (e.g., MCP2551/TJA1051) or 1:1 Ethernet magnetics / line driver and comparator Pmod.
- **WS2812B / NEC IR:** Direct 3.3 V→5 V level shifter (WS2812B) or NPN transistor + 940 nm IR LED (NEC 38 kHz IR).

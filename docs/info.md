## How it works

**METRONOME-FI** is a 2-lane lockstep microcoded protocol emulator and inline silicon fault injector built for the IHP 130nm CMOS5L 8x4 Tiny Tapeout tile footprint. Each lane fetches 32-bit instructions from a dedicated hardened 512x32 IHP SRAM macro (`RM_IHPSG13_1P_512x32_c2_bm_bist`) with zero pipeline hazards, backed by a third 512x32 SRAM macro for 60 MHz TAPE waveform capture, programmable 1–32-bit CRC, generic NRZ/NRZI/Manchester line-coding and bit-stuffing hardware, and a cycle-exact inline fault injector in the pin fabric.

## How to test

Connect the RP2350 controller to the Mode-0 SPI host port (`ui_in[0]=CS_N`, `ui_in[1]=SCK`, `ui_in[2]=MOSI`, `uo_out[0]=MISO`, SCK <= 5 MHz). Read chip ID `0x4D540100` at address `0x0000`, burst-load assembled `.hex` protocol firmware into Lane 0 (`0x4000`) or Lane 1 (`0x5000`), configure pin ownership and open-drain enables (`0x0002`–`0x0004`, `0x1000`–`0x1101`), and write the run mask (`0x0001`).

## External hardware

External Pmod with 4.7 kOhm pull-ups for open-drain I2C/1-Wire, 1.5 kOhm / 22 Ohm series resistors for Low-Speed USB (1.5 Mbps), or magnetics/comparator for 10BASE-T Ethernet.

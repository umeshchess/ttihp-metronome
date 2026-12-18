# METRONOME-FI Programming Guide: Writing a New Protocol in 15 Lines

METRONOME-FI is designed so you can synthesize a **brand-new, unplanned protocol** after tapeout in minutes—with zero RTL changes, exact 16.67 ns cycle determinism, and instant offline simulation.

---

## 1. Execution Model in 30 Seconds

Each of the two lockstep lanes executes 1 instruction/cycle at **60.0 MHz** (`16.67 ns/cycle`) from its dedicated 512×32 SRAM:

* **TC1 (Cycle-Exact Non-Blocking):** `SET`, `OUT`, `IN`, `MOV`, `ALU`, `JMP`, `CALL`, `RET`, `NOP`, and non-blocking `FIFO`/`SYS` always execute in **`1 + rep`** cycles (`rep 0..31` suffix on any instruction). Zero pipeline stalls, zero branch penalties.
* **TC2 (Event-Synchronized Blocking):** `WAIT` (pin level/edge, timer expiry, BTU tick), `FIFO PULL_BLK/PUSH_BLK`, `TXB`/`RXB` (hardware BTU/CRC streaming), and `XLANE SYNC` pause deterministically until the hardware event fires.
* **Pin Relocation:** Firmware never hardcodes physical pad numbers. `OUT PINS`, `SET PINS`, `IN PINS`, and side-set (`ss N`) automatically rotate onto whatever pin group you configure in `PINCFG`.

---

## 2. Example: Writing a 1.00 Mbps Custom Serial Protocol From Scratch

Suppose you want a custom 1 Mbps LSB-first serial frame on **any** pin (`P0` on Lane 0, or relocated to `P4` on Lane 1) with an active-low start bit, 8 data bits, and an active-high stop bit (`60 cycles/bit` at 60 MHz):

```asm
; custom_1mbps.mtr — 11 instructions, 60 cycles/bit exact (1.000 Mbps @ 60 MHz)
init:
    SET PINDIRS, 1              ; Drive output pin
    SET PINS, 1         rep 15  ; Idle high for 16 cycles
    FIFO PULL_BLK               ; Pull 32-bit word from host TX FIFO into OSR
    SET PINS, 0         rep 29  ; Start bit low (30 cyc)
    NOP                 rep 29  ; + 30 cyc = 60 cycles exact (1.000 us)
    SET X, 7                    ; Loop counter: 8 data bits (7 down to 0)
bit_lp:
    OUT PINS, 1         rep 29  ; Shift 1 LSB onto pin (30 cyc)
    NOP                 rep 28  ; + 29 cyc
    JMP X_DEC_NZ, bit_lp        ; + 1 cyc = 60 cycles/bit exact
    SET PINS, 1         rep 29  ; Stop bit high
    SYS HALT                    ; Halt lane & notify host
```

---

## 3. Assemble & Simulate in One Command (Zero Compilation Wait)

Use `tools/mtr_run.py` to assemble any `.mtr` program, execute it on the cycle-accurate Golden Python ISS (`tools/mtr_iss.py`), print an ASCII logic-analyzer waveform, and export a VCD for GTKWave:

```bash
# Run the 5 MHz SPI master and inspect MOSI (P0), SCLK (P1), CS_N (P2)
python3 tools/mtr_run.py firmware/spi_master.mtr \
    --tx 0xA5000000 --set-cnt 3 --ss-base 1 --ss-cnt 1 --pins 0,1,2 --vcd /tmp/spi.vcd

# Or inspect the 800 kHz WS2812B NeoPixel waveform
python3 tools/mtr_run.py firmware/ws2812b_tx.mtr \
    --tx 0xA55A3C00 --pins 0 --max-cycles 2500
```

Use `tools/mtr_asm.py` directly when you want the per-instruction **pad-aware timing report** (showing exact cycle counts, nanoseconds, TC1/TC2 contract, and the +3-cycle output-flop + 2-FF input synchronizer budget):

```bash
python3 tools/mtr_asm.py firmware/spi_master.mtr
```

---

## 4. Declarative CSR Configuration (No Manual Bit-Packing)

Instead of packing 32-bit hex CSRs by hand, use `tools/mtr_cfg.py` from Python or the CLI:

```bash
# Compute exact Bresenham fractional BTU registers for 1.5 Mbps Low-Speed USB (NRZI + 6-ones stuffing)
python3 tools/mtr_cfg.py btu --baud 1500000 --mode nrzi_usb --pol --diff --stuff --stuff-mode usb --stuff-n 6

# Decode any existing PINCFG register to human-readable fields
python3 tools/mtr_cfg.py decode-pincfg 0x30002010
```

Or from Python (e.g., inside a host test or RP2350 script):

```python
from tools.mtr_cfg import pincfg, shfcfg, btucfg, crccfg, faultcfg

l0_pin = pincfg(out_base=0, out_cnt=1, set_base=0, set_cnt=3, in_base=3, ss_base=1, ss_cnt=1)
l0_shf = shfcfg(pull_thresh=8, push_thresh=8)
b0, b1 = btucfg(baud_hz=1_000_000, line_mode="nrz", stuff_en=True, stuff_mode="can", stuff_n=5)
crc_regs = crccfg(preset="can15")
fi_cfg = faultcfg(flt_mode="flip", flt_pin=0, flt_dur=45)
```

---

## 5. Adding Inline Fault Injection or 60 MHz TAPE Capture

* **Cycle-Exact Mid-Bit Fault Injection:** Configure `faultcfg(flt_mode="flip", flt_pin=0, flt_dur=45)` at CSR `0x0004`, then insert a single `SYS FAULT, 0` instruction right after the target bit begins. On open-drain buses (`cfg_od_en[k] = 1`), the hardware pin fabric guarantees zero push-pull contention even during active fault injection.
* **60 MHz On-Chip Logic Analyzer (TAPE):** Arm `0x0010` before launching a lane, dump `0x8000..0x81FF` after halt, and decode with GTKWave or `sigrok-cli`:

```bash
python3 tools/tape_to_vcd.py capture.hex capture.vcd 60.0
sigrok-cli -i capture.vcd -I vcd:downsample=16667 -P uart:rx=P0:baudrate=1000000 -A uart=rx-data
```

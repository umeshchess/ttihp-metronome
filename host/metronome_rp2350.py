"""
METRONOME-FI Day-1 Silicon Bring-Up Driver for Tiny Tapeout RP2350 Demo Board.

Usage on the Tiny Tapeout MicroPython REPL (copy firmware/*.hex + this file to RP2350):
    import metronome_rp2350 as mtr
    m = mtr.Metronome()
    m.boot(clk_hz=60_000_000)
    m.selftest()
    m.demo_uart_fi()
    m.demo_usb_ls_tape("usb_capture.hex")
"""

import time

try:
    import machine
    from ttboard.demoboard import DemoBoard
    from ttboard.mode import RPMode
except ImportError:
    machine = None
    DemoBoard = None
    RPMode = None


CHIP_ID = 0x4D540100

# Global CSRs
REG_ID        = 0x0000
REG_CTRL      = 0x0001  # [1:0]=run, [17:16]=clear
REG_PIN_MODE  = 0x0002  # [7:0]=od_en, [20:8]=filt_en
REG_OWNER_L1  = 0x0003  # [13:0]=lane1 output ownership mask
REG_FAULT     = 0x0004  # [10:9]=mode, [14:11]=pin, [22:15]=dur
REG_STATUS    = 0x0005  # [15:14]=lane_halted, [13:12]=stalled, [11]=flt_act
REG_CYC_CNT   = 0x0006
REG_TAPE_CTRL = 0x0010  # [0]=arm, [1]=clear, [3:2]=trig_mode, [12:4]=post_cnt
REG_TAPE_MASK = 0x0011
REG_TAPE_VAL  = 0x0012
REG_TAPE_STAT = 0x0013  # [0]=trig, [1]=done, [2]=wrap, [16:8]=wr_ptr, [25:17]=trig_ptr

# Per-lane CSR bases (Lane 0 = 0x1000, Lane 1 = 0x1100)
LANE0_BASE = 0x1000
LANE1_BASE = 0x1100

# 3x Hardened 512x32 IHP SRAM macros
SRAM_L0   = 0x4000
SRAM_L1   = 0x5000
SRAM_TAPE = 0x8000


def mk_pincfg(ob, oc, sb, sc, ib, ssb, ssc, ssopt=0, oright=0, iright=0):
    return (
        ((iright & 1) << 29)
        | ((oright & 1) << 28)
        | ((ssopt & 1) << 27)
        | ((ssc & 7) << 24)
        | ((ssb & 0xF) << 20)
        | ((ib & 0xF) << 16)
        | ((sc & 0xF) << 12)
        | ((sb & 0xF) << 8)
        | ((oc & 0xF) << 4)
        | (ob & 0xF)
    )


class Metronome:
    """Mode-0 SPI host controller for tt_um_umeshchess_metronome."""

    def __init__(self, tt=None):
        self.tt = tt if tt is not None else DemoBoard.get()

    def boot(self, clk_hz=60_000_000, project_name="tt_um_umeshchess_metronome"):
        """Select ASIC slot, configure 60 MHz exact PWM clock, and release reset cleanly."""
        if machine is not None and clk_hz == 60_000_000:
            # 120 MHz RP2350 sysclk -> exact /2 divider for 60.000 MHz project clock
            machine.freq(120_000_000)

        if RPMode is not None:
            self.tt.mode = RPMode.ASIC_RP_CONTROL
        self.tt.uio_oe_pico.value = 0x00  # Keep RP2350 bidirs Hi-Z for ASIC/Pmod

        proj = getattr(self.tt.shuttle, project_name, None)
        if proj is not None:
            proj.enable()

        self.tt.ui_in.value = 0x01  # CS_N=1, SCK=0, MOSI=0
        self.tt.reset_project(True)
        self.tt.clock_project_PWM(clk_hz)
        time.sleep_ms(2)
        self.tt.reset_project(False)
        time.sleep_ms(2)

        chip_id = self.rd32(REG_ID)
        if chip_id != CHIP_ID:
            raise RuntimeError("Unexpected chip ID: 0x%08x (expected 0x%08x)" % (chip_id, CHIP_ID))
        print("METRONOME-FI online @ %.1f MHz | ID=0x%08x" % (clk_hz / 1e6, chip_id))
        return chip_id

    # --- Low-level Mode-0 SPI (ui_in[0]=CS_N, ui_in[1]=SCK, ui_in[2]=MOSI, uo_out[0]=MISO) ---
    def _xfer_byte(self, tx):
        ui = self.tt.ui_in
        uo = self.tt.uo_out
        rx = 0
        for b in range(7, -1, -1):
            mosi = ((tx >> b) & 1) << 2
            ui.value = mosi          # CS_N=0, SCK=0, MOSI=bit
            ui.value = mosi | 0x02   # SCK rise
            rx = (rx << 1) | (int(uo.value) & 1)
            ui.value = mosi          # SCK fall
        return rx

    def wr32(self, addr, data):
        self.tt.ui_in.value = 0x00
        self._xfer_byte(0x80)
        self._xfer_byte((addr >> 8) & 0xFF)
        self._xfer_byte(addr & 0xFF)
        self._xfer_byte((data >> 24) & 0xFF)
        self._xfer_byte((data >> 16) & 0xFF)
        self._xfer_byte((data >> 8) & 0xFF)
        self._xfer_byte(data & 0xFF)
        self.tt.ui_in.value = 0x01

    def rd32(self, addr):
        self.tt.ui_in.value = 0x00
        self._xfer_byte(0x00)
        self._xfer_byte((addr >> 8) & 0xFF)
        self._xfer_byte(addr & 0xFF)
        self._xfer_byte(0x00)  # turnaround dummy byte
        val = 0
        for _ in range(4):
            val = (val << 8) | self._xfer_byte(0x00)
        self.tt.ui_in.value = 0x01
        return val

    def burst_write(self, base_addr, words):
        """Auto-incrementing SPI burst load (CMD=0xC0) into any 512x32 SRAM macro."""
        self.tt.ui_in.value = 0x00
        self._xfer_byte(0xC0)
        self._xfer_byte((base_addr >> 8) & 0xFF)
        self._xfer_byte(base_addr & 0xFF)
        for w in words:
            self._xfer_byte((w >> 24) & 0xFF)
            self._xfer_byte((w >> 16) & 0xFF)
            self._xfer_byte((w >> 8) & 0xFF)
            self._xfer_byte(w & 0xFF)
        self.tt.ui_in.value = 0x01

    def load_hex(self, base_addr, hex_path):
        words = []
        with open(hex_path, "r") as f:
            for line in f:
                s = line.strip()
                if s:
                    words.append(int(s, 16))
        self.burst_write(base_addr, words)
        return len(words)

    def halt_clear(self, lane_mask=0x3):
        self.wr32(REG_CTRL, (lane_mask & 0x3) << 16)

    def run_lanes(self, lane_mask=0x1):
        self.wr32(REG_CTRL, lane_mask & 0x3)

    def wait_halt(self, lane_mask=0x1, timeout_ms=500):
        t0 = time.ticks_ms() if hasattr(time, "ticks_ms") else int(time.time() * 1000)
        while True:
            st = self.rd32(REG_STATUS)
            if ((st >> 14) & lane_mask) == lane_mask:
                return st
            now = time.ticks_ms() if hasattr(time, "ticks_ms") else int(time.time() * 1000)
            if (now - t0) > timeout_ms:
                raise RuntimeError("Timeout waiting for halt (status=0x%08x)" % st)

    # --- Day-1 Bench Bring-Up Utilities ---
    def selftest(self):
        """Verify Chip ID + read/write across all three 512x32 IHP SRAM macros."""
        assert self.rd32(REG_ID) == CHIP_ID
        for name, addr, pat in (
            ("SRAM_L0", SRAM_L0 + 5, 0x12345678),
            ("SRAM_L1", SRAM_L1 + 10, 0xCAFEBABE),
            ("SRAM_TAPE", SRAM_TAPE + 255, 0xDEADBEEF),
        ):
            self.wr32(addr, pat)
            got = self.rd32(addr)
            assert got == pat, "%s mismatch: 0x%08x != 0x%08x" % (name, got, pat)
        print("[PASS] Day-1 Selftest: Chip ID + all 3x 512x32 SRAM macros verified.")

    def dump_tape_hex(self, out_path=None):
        """Read captured 60 MHz TAPE records from u_sram_tape (compatible with tools/tape_to_vcd.py)."""
        st = self.rd32(REG_TAPE_STAT)
        trig = st & 1
        done = (st >> 1) & 1
        wrap = (st >> 2) & 1
        wr_ptr = (st >> 8) & 0x1FF
        trig_ptr = (st >> 17) & 0x1FF

        count = 512 if wrap else wr_ptr
        start = wr_ptr if wrap else 0
        records = [self.rd32(SRAM_TAPE + ((start + i) & 0x1FF)) for i in range(count)]

        if out_path is not None:
            with open(out_path, "w") as f:
                for w in records:
                    f.write("%08x\n" % w)
        print("TAPE: trig=%d done=%d wrap=%d trig_ptr=%d wr_ptr=%d (%d records)" % (
            trig, done, wrap, trig_ptr, wr_ptr, len(records)
        ))
        return records

    def demo_uart_fi(self, hex_path="firmware/uart_tx_fi.hex"):
        """Run 1 Mbps UART on uio[0]: Byte0=0xA5 clean, Byte1=0x5A->0x52 (bit-3 inline fault)."""
        self.halt_clear(0x3)
        self.load_hex(SRAM_L0, hex_path)
        self.wr32(LANE0_BASE + 0x0, 0x30001010)
        self.wr32(LANE0_BASE + 0x1, 0x00000208)
        self.wr32(REG_FAULT, (58 << 15) | (0 << 11) | (1 << 9))  # Bit-flip P0, 58 cyc
        self.wr32(LANE0_BASE + 0x2, 0xA5)
        self.wr32(LANE0_BASE + 0x2, 0x5A)
        self.run_lanes(0x1)
        self.wait_halt(0x1)
        print("[DONE] UART+FI complete on uio[0] (probe 1 Mbps 8N1: 0xA5 clean, 0x52 faulted).")

    def demo_usb_ls_tape(self, out_hex=None, tx_hex="firmware/usb_ls_tx.hex", rx_hex="firmware/usb_ls_rx.hex"):
        """Run autonomous 2-lane 1.5 Mbps Low-Speed USB loopback + live 60 MHz TAPE capture."""
        self.halt_clear(0x3)
        self.wr32(REG_PIN_MODE, 0x00000000)
        self.wr32(REG_OWNER_L1, 0x00000000)
        self.load_hex(SRAM_L0, tx_hex)
        self.load_hex(SRAM_L1, rx_hex)

        self.wr32(LANE0_BASE + 0x0, mk_pincfg(0, 2, 0, 2, 0, 0, 0, 0, 1, 1))
        self.wr32(LANE1_BASE + 0x0, mk_pincfg(4, 1, 4, 1, 0, 0, 0, 0, 1, 1))
        self.wr32(LANE0_BASE + 0x1, 0x00000208)
        self.wr32(LANE1_BASE + 0x1, 0x00000208)

        for base in (LANE0_BASE, LANE1_BASE):
            self.wr32(base + 0x7, 0x1D000028)       # 40 cyc/bit, NRZI, pol=1, diff=1, stuff=1
            self.wr32(base + 0x8, (20 << 3) | 6)    # rx_ph=20, stuff_n=6
            self.wr32(base + 0x9, 0x0000A001)       # USB CRC-16
            self.wr32(base + 0xA, 0x0000FFFF)
            self.wr32(base + 0xB, 0x0000FFFF)
            self.wr32(base + 0xC, 0x0000B001)
            self.wr32(base + 0xD, 0x00000050)

        self.wr32(REG_TAPE_CTRL, 0x00000002)
        self.wr32(REG_TAPE_CTRL, (24 << 4) | (3 << 2) | 1)  # TRACE_MARK trigger, 24 post records
        self.wr32(LANE0_BASE + 0x2, 0x3CA5FFFF)
        self.run_lanes(0x3)
        self.wait_halt(0x3)

        sync = self.rd32(LANE1_BASE + 0x3) >> 24
        pay  = self.rd32(LANE1_BASE + 0x3)
        crc  = self.rd32(LANE1_BASE + 0x3) >> 16
        st   = self.rd32(LANE1_BASE + 0x4)
        print("[USB-LS] SYNC=0x%02x PAY=0x%08x CRC16=0x%04x CRC_OK=%d RXERR=%d EOP=%d" % (
            sync, pay, crc, (st >> 23) & 1, (st >> 24) & 1, (st >> 25) & 1
        ))
        return self.dump_tape_hex(out_hex)

    def demo_ws2812b(self, pixels=(0xA55A3C, 0xFF0081), pin=0, hex_path="firmware/ws2812b_tx.hex"):
        """Stream 24-bit GRB NeoPixel colors on any bidir pin uio[pin] (0..7) at 800 kHz."""
        self.halt_clear(0x1)
        self.load_hex(SRAM_L0, hex_path)
        self.wr32(LANE0_BASE + 0x0, mk_pincfg(pin, 1, pin, 1, pin, 0, 0, 0, 0, 0))
        self.wr32(LANE0_BASE + 0x1, 0x00000818)
        for grb in pixels:
            self.wr32(LANE0_BASE + 0x2, (grb & 0xFFFFFF) << 8)
        self.run_lanes(0x1)
        self.wait_halt(0x1)
        print("[DONE] Streamed %d WS2812B pixels on uio[%d]." % (len(pixels), pin))

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, RisingEdge, Timer
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
HALF_SCK = 6  # 5 MHz SCK @ 60 MHz clk


def mk_pincfg(ob, oc, sb, sc, ib, ssb, ssc, ssopt, oright, iright):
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


class PadBus:
    """External Pmod pad model (pull-ups, external BFM drivers, loopback, OD safety)."""

    def __init__(self, dut, pull_en=0, od_check_mask=0):
        self.dut = dut
        self.pull_en = pull_en
        self.drv_en = 0
        self.drv_val = 0
        self.od_check_mask = od_check_mask
        self.active = True

    def update(self):
        oe = int(self.dut.uio_oe.value)
        out = int(self.dut.uio_out.value)
        if self.od_check_mask:
            assert (oe & out & self.od_check_mask) == 0, (
                f"Open-drain contention! oe={oe:#x} out={out:#x} mask={self.od_check_mask:#x}"
            )
        val = 0
        for g in range(8):
            m = 1 << g
            if oe & m:
                if (self.drv_en & m) and ((out & m) != (self.drv_val & m)):
                    raise AssertionError(f"Bus contention on uio[{g}]!")
                if out & m:
                    val |= m
            elif self.drv_en & m:
                if self.drv_val & m:
                    val |= m
            elif self.pull_en & m:
                val |= m
        self.dut.uio_in.value = val
        return val

    async def run(self):
        while self.active:
            await RisingEdge(self.dut.clk)
            await Timer(2, unit="ns")
            self.update()


async def spi_xfer(dut, tx):
    rx = 0
    for b in range(7, -1, -1):
        val = (int(dut.ui_in.value) & ~0x06) | (((tx >> b) & 1) << 2)
        dut.ui_in.value = val
        await ClockCycles(dut.clk, HALF_SCK)
        dut.ui_in.value = val | 0x02  # SCK rise
        await RisingEdge(dut.clk)
        rx = (rx << 1) | (int(dut.uo_out.value) & 1)
        await ClockCycles(dut.clk, HALF_SCK - 1)
        dut.ui_in.value = val  # SCK fall
    return rx


async def spi_write32(dut, addr, data):
    dut.ui_in.value = 0x00
    await ClockCycles(dut.clk, 4)
    await spi_xfer(dut, 0x80)
    await spi_xfer(dut, (addr >> 8) & 0xFF)
    await spi_xfer(dut, addr & 0xFF)
    for sh in (24, 16, 8, 0):
        await spi_xfer(dut, (data >> sh) & 0xFF)
    await ClockCycles(dut.clk, 4)
    dut.ui_in.value = 0x01
    await ClockCycles(dut.clk, 4)


async def spi_load_hex(dut, base_addr, rel_path):
    words = [int(x, 16) for x in (ROOT / rel_path).read_text().splitlines() if x.strip()]
    dut.ui_in.value = 0x00
    await ClockCycles(dut.clk, 4)
    await spi_xfer(dut, 0xC0)  # Burst write with auto-increment
    await spi_xfer(dut, (base_addr >> 8) & 0xFF)
    await spi_xfer(dut, base_addr & 0xFF)
    for w in words:
        for sh in (24, 16, 8, 0):
            await spi_xfer(dut, (w >> sh) & 0xFF)
    await ClockCycles(dut.clk, 4)
    dut.ui_in.value = 0x01
    await ClockCycles(dut.clk, 4)


async def spi_read32(dut, addr):
    dut.ui_in.value = 0x00
    await ClockCycles(dut.clk, 4)
    await spi_xfer(dut, 0x00)
    await spi_xfer(dut, (addr >> 8) & 0xFF)
    await spi_xfer(dut, addr & 0xFF)
    await spi_xfer(dut, 0x00)  # dummy byte
    res = 0
    for _ in range(4):
        res = (res << 8) | (await spi_xfer(dut, 0x00))
    await ClockCycles(dut.clk, 4)
    dut.ui_in.value = 0x01
    await ClockCycles(dut.clk, 4)
    return res


async def chip_reset(dut):
    cocotb.start_soon(Clock(dut.clk, 16666, unit="ps").start())
    dut.ena.value = 1
    dut.ui_in.value = 0x01
    dut.uio_in.value = 0x00
    dut.rst_n.value = 0
    await ClockCycles(dut.clk, 10)
    assert int(dut.uio_oe.value) == 0, "Reset safety: uio_oe must be 0 in reset"
    dut.rst_n.value = 1
    await ClockCycles(dut.clk, 5)


async def wait_lanes_halt(dut, mask):
    for _ in range(200):
        await ClockCycles(dut.clk, 100)
        st = await spi_read32(dut, 0x0005)
        if ((st >> 14) & mask) == mask:
            return
    raise AssertionError(f"Timeout waiting for lane halt mask {mask:#x}")


@cocotb.test()
async def test_metronome_gl_smoke(dut):
    """Test 1: Chip ID, 3x 512x32 SRAM macros, 1 Mbps UART TX + Inline Bit-3 Fault Injection."""
    await chip_reset(dut)

    assert await spi_read32(dut, 0x0000) == 0x4D540100
    for addr, pat in ((0x4005, 0x12345678), (0x500A, 0xCAFEBABE), (0x80FF, 0xDEADBEEF)):
        await spi_write32(dut, addr, pat)
        assert await spi_read32(dut, addr) == pat

    await spi_load_hex(dut, 0x4000, "firmware/uart_tx_fi.hex")
    await spi_write32(dut, 0x1000, 0x30001010)
    await spi_write32(dut, 0x1001, 0x00000208)
    await spi_write32(dut, 0x0004, (58 << 15) | (0 << 11) | (1 << 9))  # Bit-flip P0, 58 cyc
    await spi_write32(dut, 0x1002, 0xA5)
    await spi_write32(dut, 0x1002, 0x5A)

    async def recv_uart():
        while (int(dut.uio_out.value) & 1) == 0:
            await RisingEdge(dut.clk)
        while (int(dut.uio_out.value) & 1) == 1:
            await RisingEdge(dut.clk)
        await ClockCycles(dut.clk, 30)
        assert (int(dut.uio_out.value) & 1) == 0
        byte = 0
        for b in range(8):
            await ClockCycles(dut.clk, 60)
            byte |= (int(dut.uio_out.value) & 1) << b
        await ClockCycles(dut.clk, 60)
        assert (int(dut.uio_out.value) & 1) == 1
        return byte

    rx_task = cocotb.start_soon(recv_uart())
    await spi_write32(dut, 0x0001, 0x1)
    b0 = await rx_task
    b1 = await recv_uart()
    assert b0 == 0xA5, f"Expected 0xA5, got {b0:#x}"
    assert b1 == 0x52, f"Expected 0x52 (bit-3 fault), got {b1:#x}"


@cocotb.test()
async def test_gl_i2c_open_drain_stretch(dut):
    """Test 2: Open-Drain I2C + 80-cycle Target Clock Stretching + Zero-Contention Check."""
    await chip_reset(dut)
    bus = PadBus(dut, pull_en=0x03, od_check_mask=0x03)
    bus.update()
    bus_task = cocotb.start_soon(bus.run())

    await spi_write32(dut, 0x0002, 0x00000003)  # Open-drain P0(SDA), P1(SCL)
    await spi_load_hex(dut, 0x4000, "firmware/i2c_master.hex")
    await spi_write32(dut, 0x1000, mk_pincfg(0, 1, 0, 2, 0, 1, 1, 0, 0, 0))
    await spi_write32(dut, 0x1001, 0x00000048)
    await spi_write32(dut, 0x1002, 0xA6000000)

    async def wait_edge(pin, target):
        prev = (int(dut.uio_in.value) >> pin) & 1
        while True:
            await RisingEdge(dut.clk)
            await Timer(3, unit="ns")
            cur = (int(dut.uio_in.value) >> pin) & 1
            if prev != target and cur == target:
                return int(dut.uio_in.value)
            prev = cur

    async def i2c_target():
        # START: SDA fall while SCL=1
        v = await wait_edge(0, 0)
        assert (v & 2) == 2, "I2C START failed (SCL not high)"
        rx_byte = 0
        for b in range(7, -1, -1):
            v = await wait_edge(1, 1)
            rx_byte |= (v & 1) << b
        await wait_edge(1, 0)
        # Hold SCL LOW for 80 cycles (clock stretch) + pull SDA LOW (ACK)
        bus.drv_en |= 0x03
        bus.drv_val &= ~0x03
        bus.update()
        await ClockCycles(dut.clk, 80)
        bus.drv_en &= ~0x02  # Release SCL
        bus.update()
        await wait_edge(1, 1)
        await wait_edge(1, 0)
        bus.drv_en &= ~0x01  # Release SDA
        bus.update()
        # STOP: SDA rise while SCL=1
        while True:
            v = await wait_edge(0, 1)
            if v & 2:
                break
        return rx_byte

    tgt_task = cocotb.start_soon(i2c_target())
    await spi_write32(dut, 0x0001, 0x1)
    rx_byte = await tgt_task
    await wait_lanes_halt(dut, 0x1)
    ack = await spi_read32(dut, 0x1003)

    bus.active = False
    await bus_task
    assert rx_byte == 0xA6, f"I2C RX mismatch: {rx_byte:#x}"
    assert (ack & 1) == 0, f"I2C ACK mismatch: {ack:#x}"


@cocotb.test()
async def test_gl_usb_ls_and_tape(dut):
    """Test 3: Concurrent 2-Lane Low-Speed USB 1.5 Mbps + 60 MHz TAPE Logic Analyzer Capture."""
    await chip_reset(dut)
    bus = PadBus(dut)
    bus_task = cocotb.start_soon(bus.run())

    await spi_write32(dut, 0x0002, 0x00000000)
    await spi_write32(dut, 0x0003, 0x00000000)
    await spi_load_hex(dut, 0x4000, "firmware/usb_ls_tx.hex")
    await spi_load_hex(dut, 0x5000, "firmware/usb_ls_rx.hex")

    await spi_write32(dut, 0x1000, mk_pincfg(0, 2, 0, 2, 0, 0, 0, 0, 1, 1))
    await spi_write32(dut, 0x1100, mk_pincfg(4, 1, 4, 1, 0, 0, 0, 0, 1, 1))
    await spi_write32(dut, 0x1001, 0x00000208)
    await spi_write32(dut, 0x1101, 0x00000208)

    # BTU: period=40, NRZI(01), pol=1, diff=1, stuff=1; rx_ph=20, stuff_n=6
    for base in (0x1000, 0x1100):
        await spi_write32(dut, base + 0x7, 0x1D000028)
        await spi_write32(dut, base + 0x8, (20 << 3) | 6)
        await spi_write32(dut, base + 0x9, 0x0000A001)
        await spi_write32(dut, base + 0xA, 0x0000FFFF)
        await spi_write32(dut, base + 0xB, 0x0000FFFF)
        await spi_write32(dut, base + 0xC, 0x0000B001)
        await spi_write32(dut, base + 0xD, 0x00000050)

    # Clear & arm TAPE (trig_mode=11 TRACE_MARK, post_cnt=24)
    await spi_write32(dut, 0x0010, 0x00000002)
    await spi_write32(dut, 0x0010, (24 << 4) | (3 << 2) | 1)

    await spi_write32(dut, 0x1002, 0x3CA5FFFF)
    await spi_write32(dut, 0x0001, 0x00000003)  # Launch both lanes in lockstep
    await wait_lanes_halt(dut, 0x3)

    w_sync = await spi_read32(dut, 0x1103)
    w_pay = await spi_read32(dut, 0x1103)
    _w_crc = await spi_read32(dut, 0x1103)
    st = await spi_read32(dut, 0x1104)
    tape_st = await spi_read32(dut, 0x0013)

    bus.active = False
    await bus_task
    assert (w_sync >> 24) == 0x80, f"USB SYNC fail: {w_sync:#x}"
    assert w_pay == 0x3CA5FFFF, f"USB payload fail: {w_pay:#x}"
    assert (st & (1 << 23)) and not (st & (1 << 24)) and (st & (1 << 25)), f"USB status fail: {st:#x}"
    assert (tape_st & 0x3) == 0x3, f"TAPE did not trigger/finish: {tape_st:#x}"


@cocotb.test()
async def test_gl_10baset_and_dual_lane_ws2812b(dut):
    """Test 4: 10BASE-T 10 Mbps Manchester + IEEE CRC-32, plus Concurrent SPI || Relocated WS2812B."""
    await chip_reset(dut)
    bus = PadBus(dut)
    bus_task = cocotb.start_soon(bus.run())

    # --- Part A: Full-Chip 10BASE-T Ethernet (Lane 0 TX -> pad uio[0] -> Lane 1 RX) ---
    await spi_load_hex(dut, 0x4000, "firmware/eth10_tx.hex")
    await spi_load_hex(dut, 0x5000, "firmware/eth10_rx.hex")
    await spi_write32(dut, 0x0003, 0x00000000)
    await spi_write32(dut, 0x1000, mk_pincfg(0, 1, 0, 1, 0, 0, 0, 0, 1, 1))
    await spi_write32(dut, 0x1100, mk_pincfg(4, 1, 4, 1, 0, 0, 0, 0, 1, 1))
    await spi_write32(dut, 0x1001, 0x00000820)
    await spi_write32(dut, 0x1101, 0x00000820)
    for base in (0x1000, 0x1100):
        await spi_write32(dut, base + 0x7, 0x03000006)  # period=6, Manchester(11)
        await spi_write32(dut, base + 0x8, 0x00000018)  # rx_ph=3
        await spi_write32(dut, base + 0x9, 0xEDB88320)
        await spi_write32(dut, base + 0xA, 0xFFFFFFFF)
        await spi_write32(dut, base + 0xB, 0xFFFFFFFF)
        await spi_write32(dut, base + 0xC, 0xDEBB20E3)
        await spi_write32(dut, base + 0xD, 0x00000060)  # ref=1, w=32

    await spi_write32(dut, 0x1002, 0x534AD555)
    await spi_write32(dut, 0x0001, 0x00000003)
    await wait_lanes_halt(dut, 0x3)
    eth_pay = await spi_read32(dut, 0x1103)
    _eth_fcs = await spi_read32(dut, 0x1103)
    eth_st = await spi_read32(dut, 0x1104)
    assert eth_pay == 0x534AD555, f"10BASE-T payload mismatch: {eth_pay:#x}"
    assert (eth_st & (1 << 23)) and not (eth_st & (1 << 24)), f"10BASE-T CRC/RXERR fail: {eth_st:#x}"

    # --- Part B: Concurrent Heterogeneous Dual-Lane (L0: 5 MHz SPI || L1: Relocated WS2812B) ---
    await spi_write32(dut, 0x0001, 0x00030000)  # Halt & clear both lanes
    await spi_load_hex(dut, 0x4000, "firmware/spi_master.hex")
    await spi_load_hex(dut, 0x5000, "firmware/ws2812b_tx.hex")
    await spi_write32(dut, 0x0003, 0x00000010)  # Lane 1 owns P4; Lane 0 owns P0..P3
    await spi_write32(dut, 0x1000, mk_pincfg(0, 1, 0, 3, 3, 1, 1, 0, 0, 0))
    await spi_write32(dut, 0x1001, 0x00000208)
    await spi_write32(dut, 0x1100, mk_pincfg(4, 1, 4, 1, 4, 0, 0, 0, 0, 0))
    await spi_write32(dut, 0x1101, 0x00000818)
    await spi_write32(dut, 0x1002, 0xD3000000)
    await spi_write32(dut, 0x1102, 0x12ABCD00)

    async def spi_slave():
        miso = 0x6E
        mosi = 0
        while (int(dut.uio_out.value) & 4) != 0 or (int(dut.uio_oe.value) & 4) == 0:
            await RisingEdge(dut.clk)
            await Timer(3, unit="ns")
        bus.drv_en |= 1 << 3
        for b in range(7, -1, -1):
            if (miso >> b) & 1:
                bus.drv_val |= 1 << 3
            else:
                bus.drv_val &= ~(1 << 3)
            bus.update()
            while (int(dut.uio_out.value) & 2) == 0:
                await RisingEdge(dut.clk)
                await Timer(3, unit="ns")
            mosi = (mosi << 1) | (int(dut.uio_out.value) & 1)
            while (int(dut.uio_out.value) & 2) != 0:
                await RisingEdge(dut.clk)
                await Timer(3, unit="ns")
        bus.drv_en &= ~(1 << 3)
        bus.update()
        return mosi

    async def ws_decoder():
        px = 0
        for b in range(23, -1, -1):
            while (int(dut.uio_out.value) & 0x10) == 0:
                await RisingEdge(dut.clk)
                await Timer(3, unit="ns")
            hi = 0
            while (int(dut.uio_out.value) & 0x10) != 0:
                hi += 1
                await RisingEdge(dut.clk)
                await Timer(3, unit="ns")
            assert hi in (24, 48), f"WS2812B jitter during concurrent SPI: hi={hi} cyc"
            if hi == 48:
                px |= 1 << b
        return px

    t_spi = cocotb.start_soon(spi_slave())
    t_ws = cocotb.start_soon(ws_decoder())
    await spi_write32(dut, 0x0001, 0x00000003)
    mosi = await t_spi
    px = await t_ws
    await wait_lanes_halt(dut, 0x3)
    miso_rx = await spi_read32(dut, 0x1003)

    bus.active = False
    await bus_task
    assert mosi == 0xD3 and (miso_rx & 0xFF) == 0x6E, f"SPI fail: mosi={mosi:#x} miso={miso_rx:#x}"
    assert px == 0x12ABCD, f"WS2812B fail: {px:#06x}"

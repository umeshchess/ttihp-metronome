import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, RisingEdge, FallingEdge
from pathlib import Path

HALF_SCK = 6  # 5 MHz SCK @ 60 MHz clk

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
        dut.ui_in.value = val         # SCK fall
    return rx

async def spi_write32(dut, addr, data):
    dut.ui_in.value = 0x00  # CS_N low
    await ClockCycles(dut.clk, 4)
    await spi_xfer(dut, 0x80)
    await spi_xfer(dut, (addr >> 8) & 0xFF)
    await spi_xfer(dut, addr & 0xFF)
    for sh in (24, 16, 8, 0):
        await spi_xfer(dut, (data >> sh) & 0xFF)
    await ClockCycles(dut.clk, 4)
    dut.ui_in.value = 0x01  # CS_N high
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

@cocotb.test()
async def test_metronome_gl_smoke(dut):
    cocotb.start_soon(Clock(dut.clk, 16667, unit="ps").start())
    dut.ena.value = 1
    dut.ui_in.value = 0x01
    dut.uio_in.value = 0x00
    dut.rst_n.value = 0
    await ClockCycles(dut.clk, 10)
    assert int(dut.uio_oe.value) == 0, "Reset safety: uio_oe must be 0 in reset"
    dut.rst_n.value = 1
    await ClockCycles(dut.clk, 5)

    # 1. Chip ID & all 3x 512x32 SRAM macros
    assert await spi_read32(dut, 0x0000) == 0x4D540100
    for addr, pat in ((0x4005, 0x12345678), (0x500A, 0xCAFEBABE), (0x80FF, 0xDEADBEEF)):
        await spi_write32(dut, addr, pat)
        assert await spi_read32(dut, addr) == pat

    # 2. Load uart_tx_fi.hex into Lane 0 SRAM & run
    words = [int(x, 16) for x in (Path(__file__).parent.parent / "firmware/uart_tx_fi.hex").read_text().splitlines() if x.strip()]
    for i, w in enumerate(words):
        await spi_write32(dut, 0x4000 + i, w)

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
            byte |= ((int(dut.uio_out.value) & 1) << b)
        await ClockCycles(dut.clk, 60)
        assert (int(dut.uio_out.value) & 1) == 1
        return byte

    rx_task = cocotb.start_soon(recv_uart())
    await spi_write32(dut, 0x0001, 0x1)  # RUN Lane 0
    b0 = await rx_task
    b1 = await recv_uart()
    assert b0 == 0xA5, f"Expected 0xA5, got {b0:#x}"
    assert b1 == 0x52, f"Expected 0x52 (bit-3 fault), got {b1:#x}"

#!/usr/bin/env python3
"""Independent third-party protocol verification via TAPE SRAM -> VCD -> sigrok-cli."""
import subprocess, sys
from pathlib import Path
sys.path.insert(0, str(Path(__file__).parent))
import tape_to_vcd

DUMPS = Path("/tmp/tape_dumps")

# (name, hex_file, sigrok_P, sigrok_A, required_substrings, forbidden_substrings)
CHECKS = [
    ("UART 1 Mbps (8N1)", "uart.hex",
     "uart:rx=P0:baudrate=1000000", "uart=rx-data",
     ["A5", "5A"], ["error"]),
    ("SPI Mode 0 (5 MHz)", "spi_m0.hex",
     "spi:clk=P1:mosi=P0:miso=P3:cs=P2:cpol=0:cpha=0", "spi=mosi-data:miso-data",
     ["A5", "3C"], ["warning"]),
    ("SPI Mode 1 (5 MHz)", "spi_m1.hex",
     "spi:clk=P1:mosi=P0:miso=P3:cs=P2:cpol=0:cpha=1", "spi=mosi-data:miso-data",
     ["A5", "3C"], ["warning"]),
    ("SPI Mode 2 (5 MHz)", "spi_m2.hex",
     "spi:clk=P1:mosi=P0:miso=P3:cs=P2:cpol=1:cpha=0", "spi=mosi-data:miso-data",
     ["A5", "3C"], ["warning"]),
    ("SPI Mode 3 (5 MHz)", "spi_m3.hex",
     "spi:clk=P1:mosi=P0:miso=P3:cs=P2:cpol=1:cpha=1", "spi=mosi-data:miso-data",
     ["A5", "3C"], ["warning"]),
    ("I2C Open-Drain (2-Lane)", "i2c.hex",
     "i2c:scl=P1:sda=P0", "i2c=start:address-write:ack:stop",
     ["START", "Address write: 53", "ACK", "STOP"], ["NACK"]),
    ("CAN 2.0A 1 Mbps (Stuff+CRC15)", "can.hex",
     "can:can_rx=P0:nominal_bitrate=1000000", "can=id:dlc:data:crc-sequence",
     ["123", "Data length code: 2", "0xa5", "0x00", "0x2da2"], ["error"]),
    ("Low-Speed USB 1.5 Mbps", "usb_ls.hex",
     "usb_signalling:dp=P0:dm=P1:signalling=low-speed", "usb_signalling=sop:stuffbit:eop:error",
     ["SOP", "Stuff bit: 0", "EOP"], ["error"]),
    ("Dallas 1-Wire (Link+Network)", "onewire.hex",
     "onewire_link:owr=P0,onewire_network", "onewire_network",
     ["Reset/presence: true", "0xcc 'Skip ROM'", "Data: 0x5a"], []),
    ("PS/2 Host TX (Open-Drain)", "ps2.hex",
     "ps2:clk=P1:data=P0", "ps2=word:parity-ok:parity-err",
     ["Data: ed", "Parity OK"], ["Parity error"]),
    ("JTAG IEEE 1149.1", "jtag.hex",
     "jtag:tck=P2:tms=P1:tdi=P0:tdo=P3", "jtag=shift-dr:shift-ir",
     ["SHIFT-DR", "SHIFT-IR"], []),
    ("ARM SWD Master", "swd.hex",
     "swd:swclk=P1:swdio=P0", "swd=read:ack:data",
     ["IDCODE", "OK", "0x2ba01477"], ["FAULT"]),
]

def ensure_tape_dumps():
    root = Path(__file__).resolve().parent.parent
    DUMPS.mkdir(parents=True, exist_ok=True)
    needed = [DUMPS / hx for _, hx, *_ in CHECKS]
    if all(p.exists() and p.stat().st_size > 0 for p in needed):
        return
    bin_path = Path("/tmp/obj_sigrok/Vtb_sigrok_tape")
    srcs = [
        root / "test/sram_model/rm_ihpsg13_1p_512x32_sim.v",
        root / "src/sram_bb.v", root / "src/project.v", root / "src/mtr_host_spi.v",
        root / "src/mtr_pinfab.v", root / "src/mtr_lane.v", root / "src/mtr_decode.v",
        root / "src/mtr_fifo.v", root / "src/mtr_crc.v", root / "src/mtr_btu.v",
        root / "src/mtr_tape.v", root / "test/tb_sigrok_tape.sv",
    ]
    print("[sigrok] Building & running test/tb_sigrok_tape.sv to capture TAPE SRAM dumps...")
    subprocess.check_call(
        [
            "verilator", "-j", "0", "--binary", "--timing", "--timescale", "1ns/1ps",
            "--x-initial", "unique", "--assert", "-DSIM", f"-I{root / 'src'}",
            "-Wno-UNUSEDSIGNAL", "-Wno-UNUSEDPARAM", "-Wno-WIDTHEXPAND", "-Wno-WIDTHTRUNC",
            "--top-module", "tb_sigrok_tape",
            *[str(s) for s in srcs],
            "-Mdir", "/tmp/obj_sigrok",
        ],
        stdout=subprocess.DEVNULL,
    )
    subprocess.check_call([str(bin_path)], cwd=root)

def main():
    ensure_tape_dumps()
    failed = 0
    for name, hx, proto, ann, expected, forbidden in CHECKS:
        vcd = DUMPS / hx.replace(".hex", ".vcd")
        tape_to_vcd.convert(str(DUMPS / hx), str(vcd), clk_mhz=60.0, tail_us=50.0)
        cmd = ["sigrok-cli", "-i", str(vcd), "-I", "vcd:downsample=16667", "-P", proto, "-A", ann]
        res = subprocess.run(cmd, text=True, capture_output=True)
        out = (res.stdout + "\n" + res.stderr).strip()
        missing = [e for e in expected if e.lower() not in out.lower()]
        bad     = [f for f in forbidden if f.lower() in out.lower()]
        if res.returncode != 0 or missing or bad:
            failed += 1
            print(f"[FAIL] {name} | missing={missing} forbidden={bad}")
            print("       sigrok output:", " | ".join(out.splitlines()[:12]))
        else:
            summary = " | ".join(out.splitlines()[:6])
            print(f"[PASS] sigrok-cli verified {name}: {summary}")
    if failed:
        sys.exit(f"\n=== {failed}/{len(CHECKS)} sigrok-cli independent checks FAILED ===")
    print(f"\n=== ALL {len(CHECKS)}/{len(CHECKS)} PROTOCOLS INDEPENDENTLY DECODED BY THIRD-PARTY SIGROK-CLI ===")

if __name__ == "__main__":
    main()

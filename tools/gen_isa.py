#!/usr/bin/env python3
"""Generate Verilog ISA constants, combinational decoder, and docs/ISA_REFERENCE.md from spec/isa.yaml."""

from pathlib import Path
import yaml

ROOT = Path(__file__).resolve().parent.parent
SPEC_PATH = ROOT / "spec" / "isa.yaml"
DEFS_OUT = ROOT / "src" / "mtr_isa_defs.vh"
DEC_OUT = ROOT / "src" / "mtr_decode.v"
DOC_OUT = ROOT / "docs" / "ISA_REFERENCE.md"

OP_META = {
    "JMP": {
        "tc": "TC1 (1 + `rep` cycles, zero branch penalty)",
        "syntax": "JMP <cond>[, <sel>], <label|pc> [ss N] [rep N]",
        "semantics": (
            "Evaluates 5-bit condition `cond` (using 5-bit pin/flag index `sel` for `PIN_*` and `FLAG_*`). "
            "If true, sets `PC <- tgt[8:0]` (with zero-bubble SRAM prefetch); otherwise `PC <- PC + 1`. "
            "For `X_DEC_NZ` and `Y_DEC_NZ`, the branch test uses the pre-decrement value (`reg != 0`) and "
            "decrements `X` or `Y` by 1 on the same cycle if non-zero."
        ),
        "status": "Reads `ALU_Z`, `ALU_C`, `TMO`, `OSR_E`, `ISR_F`, `TX_E`, `RX_F`, `CRC_OK`, `RXERR`, `EOP`. Does not modify status flags.",
        "example": "JMP X_DEC_NZ, bit_loop   ; Loop while X != 0, decrementing X each iteration",
    },
    "WAIT": {
        "tc": "TC2 (blocks until condition met or 16-bit timer expires when `tmo=1`, then + `rep` cycles)",
        "syntax": "WAIT <pol>, <src>[, <idx>] [tmo] [ss N] [rep N]",
        "semantics": (
            "Stalls execution (`instr_stall=1`) until the selected event triggers: pin level (`PIN_LVL == pol`), "
            "pin edges (`PIN_RISE`/`PIN_FALL`/`PIN_EDGE`), software flag (`FLAG[idx] == pol`), cross-lane IRQ "
            "(`XLANE_IRQ[idx] == pol`), `TIMER == 0`, or `BTU_TICK == 1`. If `tmo=1` and `TIMER == 0` while the "
            "condition is still false, releases the stall immediately and sets `FLAG_TMO`."
        ),
        "status": "Updates `FLAG_TMO` (`status[9]`): set to `1` on timeout release, cleared to `0` on normal match.",
        "example": "WAIT 1, PIN_RISE, 1 tmo  ; Wait for rising edge on P1 or exit with TMO if TIMER==0",
    },
    "SET": {
        "tc": "TC1 (1 + `rep` cycles)",
        "syntax": "SET <dst>, <imm16> [ss N] [rep N]",
        "semantics": (
            "Writes 16-bit unsigned immediate `imm16` into `dst`. For `PINS`/`PINDIRS`, shifts `imm16[13:0]` left "
            "by `cfg_set_base` and masks to `cfg_set_cnt` bits (overriding side-set if both target the same pin). "
            "For `X`/`Y`, zero-extends to 32 bits. For `OSR`, loads `imm16` and resets `osr_cnt <- 0`. "
            "For `TIMER`, loads 16-bit free-running countdown timer. For `FLAGS`, writes `reg_flags[7:0]`."
        ),
        "status": "Updates `OSR_E` indirectly when `dst == OSR` (`osr_cnt <- 0`).",
        "example": "SET PINDIRS, 1           ; Drive out_base pin as output; SET X, 7 loads 7 into X",
    },
    "OUT": {
        "tc": "TC1 (1 + `rep` cycles)",
        "syntax": "OUT <dst>, <cnt> [ss N] [rep N]   (cnt=0 means 32 bits)",
        "semantics": (
            "Shifts `eff_cnt` (`cnt == 0 ? 32 : cnt`) bits out of `OSR` (LSB-first if `cfg_out_right=1`, "
            "MSB-first if `cfg_out_right=0`) into `dst` (`PINS`, `X`, `Y`, `NULL`, `PINDIRS`, or `ISR`), "
            "zero-filling the vacated `OSR` bits and saturating `osr_cnt <= min(32, osr_cnt + eff_cnt)`. "
            "For `PINS`/`PINDIRS`, aligns shifted bits to `cfg_out_base` masked by `cfg_out_cnt`. "
            "For `ISR`, overwrites `ISR` with the shifted value and sets `isr_cnt <- eff_cnt`."
        ),
        "status": "Updates `OSR_E` (`osr_cnt >= pull_thresh`) and, if `dst == ISR`, `ISR_F` (`isr_cnt >= push_thresh`).",
        "example": "OUT PINS, 1 ss 0 rep 5   ; Shift 1 OSR bit onto MOSI while pulling SCLK low via side-set",
    },
    "IN": {
        "tc": "TC1 (1 + `rep` cycles)",
        "syntax": "IN <src>, <cnt> [ss N] [rep N]   (cnt=0 means 32 bits)",
        "semantics": (
            "Shifts `eff_cnt` (`cnt == 0 ? 32 : cnt`) LSBs from `src` (`PINS >> cfg_in_base`, `X`, `Y`, `NULL`, "
            "`OSR`, `CRC` register value, or `RXSTAT` lane status word) into `ISR` (entering MSB-side if "
            "`cfg_in_right=1`, LSB-side if `cfg_in_right=0`), saturating `isr_cnt <= min(32, isr_cnt + eff_cnt)`."
        ),
        "status": "Updates `ISR_F` (`isr_cnt >= push_thresh`). Reads `crc_value` (`CRC`) or `status_word` (`RXSTAT`).",
        "example": "IN PINS, 1 ss 1 rep 5    ; Sample MISO on rising SCLK edge into ISR",
    },
    "MOV": {
        "tc": "TC1 (1 + `rep` cycles)",
        "syntax": "MOV <dst>, [~|::]<src> [ss N] [rep N]",
        "semantics": (
            "Copies `src` (`X`, `Y`, `OSR`, `ISR`, `PINS >> cfg_in_base`, `TIMER`, `STATUS`) through unary modifier "
            "`mop` (`NONE`, bitwise `INV` `~`, or 32-bit `BITREV` `::`) into `dst` (`X`, `Y`, `OSR`, `ISR`, `PINS`, "
            "`TIMER`). Writing `OSR` or `ISR` resets its shift counter (`osr_cnt`/`isr_cnt <- 0`). Writing `PINS` "
            "writes `val[13:0] << cfg_out_base` masked by `cfg_out_cnt`."
        ),
        "status": "Updates `OSR_E`/`ISR_F` when `dst` is `OSR`/`ISR`.",
        "example": "MOV OSR, ::X             ; Bit-reverse X into OSR (useful for LSB/MSB protocol conversion)",
    },
    "ALU": {
        "tc": "TC1 (1 + `rep` cycles)",
        "syntax": "ALU <aop>, <X|Y>, <Y|X|imm13> [ss N] [rep N]",
        "semantics": (
            "Performs 32-bit unsigned operation `aop` (`ADD`, `SUB`, `AND`, `OR`, `XOR`, `SHL`, `SHR`, `CMP`) "
            "with operand A = `Y` if `dst=1` else `X`, and operand B = opposite register (`X`/`Y`) if `bsel=1` "
            "else zero-extended 13-bit immediate `b[12:0]`. Shift ops use `B[4:0]`. Writes result to `X` or `Y` "
            "for all ops except `CMP` (which computes `A - B` for flags only)."
        ),
        "status": "Updates `ALU_Z` (`status[7]`, result == 0) and `ALU_C` (`status[8]`, carry/borrow out of bit 32; 0 for logic/shifts).",
        "example": "ALU XOR, X, 0x15         ; X <- X ^ 0x15, updating ALU_Z and clearing ALU_C",
    },
    "FIFO": {
        "tc": "TC1 for `_NB`/`_IF_*`; TC2 (blocking) for `PUSH_BLK` (if RX full) and `PULL_BLK` (if TX empty)",
        "syntax": "FIFO <PUSH_NB|PUSH_BLK|PUSH_IF_FULL|PULL_NB|PULL_BLK|PULL_IF_EMPTY> [ss N] [rep N]",
        "semantics": (
            "Transfers 32-bit words between shift registers and the 4-deep per-lane FIFOs. "
            "`PUSH_*` pushes `ISR` into `RX_FIFO` (dropping if full on `PUSH_NB`) and clears `ISR <- 0`, `isr_cnt <- 0`. "
            "`PULL_*` pops `TX_FIFO` into `OSR` (loading `0` if empty on `PULL_NB`) and clears `osr_cnt <- 0`. "
            "`PUSH_IF_FULL` and `PULL_IF_EMPTY` execute conditionally when `isr_full` / `osr_empty` is asserted."
        ),
        "status": "Updates `TX_E` (`status[5]`), `RX_F` (`status[6]`), `OSR_E` (`status[3]`), and `ISR_F` (`status[4]`).",
        "example": "FIFO PULL_BLK            ; Stall until host writes TX_FIFO, then load OSR",
    },
    "CRC": {
        "tc": "TC1 (1 + `rep` cycles)",
        "syntax": "CRC <INIT|FEED_BIT|FEED_BYTE|TO_ISR|CHECK> [ss N] [rep N]",
        "semantics": (
            "Drives the lane's programmable 1–32-bit CRC coprocessor (`mtr_crc`, configured via CSRs `CRC_POLY`, "
            "`CRC_INIT`, `CRC_XOR`, `CRC_RES`, `CRC_CTRL`). `INIT` loads `CRC_INIT`; `FEED_BIT` feeds `OSR[0]` "
            "(1 cycle); `FEED_BYTE` feeds a byte command pulse; `CHECK` compares live register against `CRC_RES`; "
            "finalized CRC value is readable via `IN CRC, <cnt>` or CSR `0x100E`/`0x110E`. Note: `TXB`/`RXB` "
            "with `mods[0]=1` also feed the CRC engine automatically per wire bit."
        ),
        "status": "Updates `CRC_OK` (`status[0]`, `(crc_reg == CRC_RES)`).",
        "example": "CRC INIT                 ; Initialize hardware CRC-15 / CRC-16 / CRC-32 engine",
    },
    "TXB": {
        "tc": "TC2 (blocks until BTU accepts bit `txb_ready=1`, then + `rep` cycles)",
        "syntax": "TXB <src>, <mods4> [ss N] [rep N]",
        "semantics": (
            "Hands one logical bit/symbol to the lane's Bit-Timing Unit (`mtr_btu`) for line-coded transmission "
            "(NRZ, NRZI, or Manchester at the configured Bresenham fractional baud rate). `src`: `OSR` (shifts out "
            "1 bit from `OSR` on accept and increments `osr_cnt`), `ZERO`, `ONE`, `CRC_BIT` (shifts next CRC MSB/LSB), "
            "`SYM_J`, `SYM_K`, `SYM_SE0` (USB single-ended zero), or `IDLE` (release/idle line). "
            "`mods[0]`: feed bit into hardware CRC; `mods[1]`: enable USB/CAN bit-stuffing; `mods[2]`: enable line coding."
        ),
        "status": "Updates `OSR_E` when `src == OSR` and `CRC_OK` when `mods[0]=1`.",
        "example": "TXB OSR, 3               ; Transmit next OSR bit with CAN/USB bit-stuffing (bit1) + CRC feed (bit0)",
    },
    "RXB": {
        "tc": "TC2 (blocks until BTU DPLL recovers a data bit `rxb_valid=1`, then + `rep` cycles)",
        "syntax": "RXB <ISR|NULL>, <mods4> [ss N] [rep N]",
        "semantics": (
            "Blocks until `mtr_btu`'s DPLL recovers and decodes the next wire bit. When `dst == ISR`, shifts `rxb_bit` "
            "into `ISR` (respecting `cfg_in_right`) and increments `isr_cnt` (saturating at 32). `dst == NULL` discards "
            "the bit while still advancing the DPLL. `mods[0]`: feed recovered bit into hardware CRC; "
            "`mods[1]`: enable USB/CAN bit-unstuffing (asserts `btu_rxerr` on stuffing violation)."
        ),
        "status": "Updates `ISR_F` when `dst == ISR`; BTU drives `CRC_OK` (`status[0]`), `RXERR` (`status[1]`), and `EOP` (`status[2]`).",
        "example": "RXB ISR, 3               ; Receive next DPLL bit into ISR with unstuffing + CRC check",
    },
    "CALL": {
        "tc": "TC1 (1 + `rep` cycles)",
        "syntax": "CALL <label|pc> [ss N] [rep N]",
        "semantics": (
            "Pushes `PC + 1` onto the 4-entry hardware return stack and jumps to `tgt[8:0]` with zero branch penalty. "
            "If the return stack is already full (`ret_sp == 4`), sets sticky `STK_OVF` and still jumps to `tgt` "
            "(without overwriting existing stack entries)."
        ),
        "status": "Sets sticky `STK_OVF` (`status[10]`) on overflow.",
        "example": "CALL send_byte           ; Push return PC onto 4-deep hardware stack and jump",
    },
    "RET": {
        "tc": "TC1 (1 + `rep` cycles)",
        "syntax": "RET [ss N] [rep N]",
        "semantics": (
            "Pops top return address from the 4-entry hardware stack into `PC` (`ret_sp <- ret_sp - 1`). "
            "If the stack is empty (`ret_sp == 0`), sets sticky `STK_UDF` and falls through to `PC + 1`."
        ),
        "status": "Sets sticky `STK_UDF` (`status[11]`) on underflow.",
        "example": "RET                      ; Return to caller in 1 cycle",
    },
    "XLANE": {
        "tc": "TC1 for `IRQ_SET`/`IRQ_CLR`; TC2 (blocking) for `IRQ_WAIT` and `SYNC`",
        "syntax": "XLANE <IRQ_SET|IRQ_CLR|IRQ_WAIT|SYNC>, <idx0..7> [ss N] [rep N]",
        "semantics": (
            "Coordinates lockstep execution between Lane 0 and Lane 1 via an 8-bit shared IRQ register (`REG 0x0007`) "
            "and a hardware barrier. `IRQ_SET`/`IRQ_CLR` set or clear `xlane_irq[idx]` in 1 cycle. "
            "`IRQ_WAIT` stalls until `xlane_irq[idx] == 1`. `SYNC` stalls until both lanes execute `XLANE SYNC` "
            "with matching `idx`, releasing both on the exact same 60 MHz clock edge."
        ),
        "status": "Reads/writes global `xlane_irq[7:0]` (also visible via host CSR `0x0005` / `0x0007`).",
        "example": "XLANE SYNC, 0            ; Lockstep barrier between Lane 0 and Lane 1 on channel 0",
    },
    "SYS": {
        "tc": "TC1 (1 + `rep` cycles; `HALT` freezes lane after retiring)",
        "syntax": "SYS <HALT|SNAPSHOT|TRACE_MARK|BTU_CTL|FAULT>[, <act4>] [ss N] [rep N]",
        "semantics": (
            "Control and instrumentation triggers. `HALT` asserts `halted_by_sys` (stopping lane execution cleanly "
            "until `pulse_clear` or reset). `SNAPSHOT` reserves a debug hook. `TRACE_MARK, act` pulses `trace_mark` "
            "for 1 cycle to trigger the TAPE 60 MHz logic analyzer (`tape_trig_mode=3`). `BTU_CTL, act` controls "
            "the lane's BTU (`act=0`: reset/arm DPLL and release pad override; `act=1`: enable BTU pad drive on "
            "`out_base` / `out_base+1`). `FAULT` fires a 1-cycle `fault_fire` pulse to `mtr_pinfab`, starting the "
            "inline hardware fault injector for `cfg_flt_dur` cycles (`REG 0x0004`) and triggering TAPE if armed "
            "in fault mode (`tape_trig_mode=2`)."
        ),
        "status": "`HALT` sets lane halt bit in `REG 0x0005`; `FAULT` asserts `fault_active` (`REG 0x0005[11]`).",
        "example": "SYS FAULT                ; Fire cycle-exact inline fault injector on configured pin/duration",
    },
    "NOP": {
        "tc": "TC1 (1 + `rep` cycles)",
        "syntax": "NOP [ss N] [rep N]",
        "semantics": (
            "Performs no register/ALU/FIFO mutation. Commonly paired with `rep N` for exact 1..32-cycle delays "
            "and/or `ss N` for zero-overhead pin toggles."
        ),
        "status": "No status flags modified.",
        "example": "NOP ss 1 rep 19          ; Set side-set pin high and hold for exactly 20 clock cycles",
    },
}


def generate_isa_doc(spec: dict):
    lines = [
        "# METRONOME-FI v1.0 Instruction Set & CSR Reference",
        "",
        "*Auto-generated from [`spec/isa.yaml`](../spec/isa.yaml) by `tools/gen_isa.py`. "
        "Any change to `spec/isa.yaml` regenerates `src/mtr_isa_defs.vh`, `src/mtr_decode.v`, and this document together.*",
        "",
        "---",
        "",
        "## 1. Machine Model & Timing Contract (TC1 / TC2)",
        "",
        f"- **Word Width:** `{spec['word_width']}`-bit fixed-width instructions, 1 issue/cycle, zero pipeline hazards, zero branch-delay slots.",
        f"- **Instruction Memory:** `{spec['num_lanes']}` lanes × `{spec['imem_depth']}`×32-bit dedicated hardened SRAM macros (`u_sram_l0`, `u_sram_l1`).",
        "- **Per-Lane Architectural State:** `PC[8:0]`, 32-bit scratch registers `X`, `Y`, 32-bit shift registers `OSR` (`osr_cnt[5:0]`) and `ISR` (`isr_cnt[5:0]`), 16-bit free-running countdown `TIMER`, 8-bit software `FLAGS`, 4-deep `TX_FIFO` / `RX_FIFO`, and 4-deep hardware `CALL`/`RET` stack (`ret_stk[0..3]`, `ret_sp[2:0]`).",
        "- **Timing Contract TC1 (Non-Blocking):** Formally proven via `formal/lane_tc1.sby` (SymbiYosys k-induction) to **never stall** and to retire in exactly **`1 + rep`** cycles (`1..32` cycles).",
        "- **Timing Contract TC2 (Blocking):** `WAIT`, `TXB`, `RXB`, `FIFO PUSH_BLK/PULL_BLK`, and `XLANE IRQ_WAIT/SYNC` stall until their hardware condition is satisfied (or `WAIT` timer expires when `tmo=1`), then hold for `rep` additional cycles.",
        "- **Side-Set (`SS[3:0]`):** Applied on the **first cycle** of every instruction (`first_cyc=1`) when `cfg_ss_cnt != 0` (and `ss[3] == 1` if `cfg_ss_opt=1`). If an instruction also writes `PINS` (`SET`/`OUT`/`MOV`), the explicit pin write overrides overlapping side-set bits on that cycle.",
        "",
        "### Top-Level 32-Bit Instruction Word Layout",
        "",
        "| Bits | Field | Width | Description |",
        "|---|---|---:|---|",
        "| `[31:28]` | `OP` | 4 | Primary opcode (`0x0`–`0xF`) |",
        "| `[27:23]` | `REP` | 5 | Extra hold cycles after execution (`0..31` → `1..32` total cycles on TC1) |",
        "| `[22:19]` | `SS` | 4 | Side-set value (`ss[3:0]`, or `{en, val[2:0]}` when `cfg_ss_opt=1`) |",
        "| `[18:0]` | `ARG` | 19 | Opcode-specific argument fields (detailed per instruction below) |",
        "",
        "### Lane Status Word (`MOV dst, STATUS` / `IN RXSTAT, cnt`)",
        "",
        "| Bit | Flag | Meaning |",
        "|---:|---|---|",
        "| `0` | `CRC_OK` | Live `mtr_crc` register equals `CRC_RES` |",
        "| `1` | `BTU_RXERR` | Sticky BTU receive framing / bit-stuffing error |",
        "| `2` | `BTU_EOP` | BTU End-of-Packet (e.g., USB SE0) detected |",
        "| `3` | `OSR_E` | `osr_cnt >= (pull_thresh == 0 ? 32 : pull_thresh)` |",
        "| `4` | `ISR_F` | `isr_cnt >= (push_thresh == 0 ? 32 : push_thresh)` |",
        "| `5` | `TX_E` | Lane `TX_FIFO` is empty |",
        "| `6` | `RX_F` | Lane `RX_FIFO` is full (4 words) |",
        "| `7` | `ALU_Z` | Last `ALU` result was zero |",
        "| `8` | `ALU_C` | Last `ALU` `ADD`/`SUB`/`CMP` carry/borrow out |",
        "| `9` | `FLAG_TMO` | Last `WAIT` exited via `TIMER == 0` timeout |",
        "| `10` | `STK_OVF` | Sticky 4-deep `CALL` stack overflow |",
        "| `11` | `STK_UDF` | Sticky 4-deep `RET` stack underflow |",
        "",
        "---",
        "",
        "## 2. Opcode Summary Table (All 16 Opcodes)",
        "",
        "| Hex | Mnemonic | Class | Argument Fields (`[18:0]`) |",
        "|---|---|---|---|",
    ]
    for name, info in spec["opcodes"].items():
        cls = "TC2 (blocking)" if info["blocking"] else "TC1 (1+rep)"
        if name in ("FIFO", "XLANE"):
            cls = "TC1 / TC2"
        args_str = ", ".join(f"`{k}[{v[0]}:{v[1]}]`" if v[0] != v[1] else f"`{k}[{v[0]}]`" for k, v in info["args"].items()) or "*(unused, 0)*"
        lines.append(f"| `0x{info['code']:X}` | **`{name}`** | {cls} | {args_str} |")

    lines += ["", "---", "", "## 3. Complete Opcode-by-Opcode Specification", ""]

    for name, info in spec["opcodes"].items():
        meta = OP_META[name]
        lines.append(f"### `0x{info['code']:X}` — `{name}`")
        lines.append("")
        lines.append(f"- **Timing Class:** {meta['tc']}")
        lines.append(f"- **Assembly Syntax:** `{meta['syntax']}`")
        # Bit encoding table
        arg_fields = [f"`[31:28]=0x{info['code']:X}`", "`[27:23]=rep`", "`[22:19]=ss`"]
        for k, v in info["args"].items():
            rng = f"[{v[0]}:{v[1]}]" if v[0] != v[1] else f"[{v[0]}]"
            arg_fields.append(f"`{rng}={k}`")
        lines.append(f"- **Encoding:** " + " | ".join(arg_fields))
        lines.append(f"- **Semantics:** {meta['semantics']}")
        lines.append(f"- **Status / Flags:** {meta['status']}")
        lines.append(f"- **Example:** `{meta['example']}`")

        # Sub-enumerations directly from YAML
        for group in ("conds", "srcs", "dsts", "mops", "regs", "aops", "kinds", "subs"):
            if group in info:
                items = ", ".join(f"`{k}={v}`" for k, v in info[group].items())
                lines.append(f"- **Enumerated `{group}`:** {items}")
        lines.append("")

    lines += [
        "---",
        "",
        "## 4. Host SPI & CSR Bitfield Reference",
        "",
        "Host interface: Mode-0 SPI (`CS_N=ui_in[0]`, `SCK=ui_in[1] <= 5 MHz`, `MOSI=ui_in[2]`, `MISO=uo_out[0]`).",
        "Commands: `0x00` Read32 (`[cmd, addr_hi, addr_lo, dummy, d3..d0]`), `0x80` Write32 (`[cmd, addr_hi, addr_lo, d3..d0]`), `0xC0` Burst-Write32 (auto-incrementing address).",
        "",
        "| Addr | Name | R/W | Bitfields |",
        "|---|---|---|---|",
        "| `0x0000` | `CHIP_ID` | R | Constant `0x4D540100` (`\"MT\"` v1.0) |",
        "| `0x0001` | `GLOBAL_CTRL` | R/W | `[1:0]=cfg_run`, `[9:8]=pulse_step` (W1P), `[17:16]=pulse_clear` (W1P; resets lane + BTU `tx_drive_en`) |",
        "| `0x0002` | `PIN_MODE` | R/W | `[7:0]=cfg_od_en` (hardware open-drain clamp on `P0..P7`), `[20:8]=cfg_filt_en` (3-tap majority glitch filter on `P0..P12`) |",
        "| `0x0003` | `PIN_OWNER` | R/W | `[13:0]=cfg_owner_l1` (`0`=Lane 0, `1`=Lane 1 push-pull ownership for `P0..P7, P13..P18`) |",
        "| `0x0004` | `BRIDGE_FAULT` | R/W | `[0]=bridge_en`, `[4:1]=bridge_src`, `[8:5]=bridge_dst`, `[10:9]=flt_mode` (`01`=flip, `10`=force0, `11`=force1), `[14:11]=flt_pin`, `[22:15]=flt_dur` (`1..255` cyc), `[24]=host_fault_fire` (W1P) |",
        "| `0x0005` | `GLOBAL_STAT` | R | `[7:0]=xlane_irq`, `[11]=fault_active`, `[13:12]=lane_stalled`, `[15:14]=lane_halted` |",
        "| `0x0006` | `CYCLE_CNT` | R | Free-running 32-bit 60 MHz clock counter |",
        "| `0x0007` | `XLANE_IRQ` | R/W | `[7:0]=xlane_irq` shared cross-lane IRQ flags |",
        "| `0x0010` | `TAPE_CTRL` | R/W | `[0]=arm`, `[1]=clear` (W1P), `[3:2]=trig_mode` (`0`=immed, `1`=pattern, `2`=fault, `3`=trace_mark), `[12:4]=post_cnt` |",
        "| `0x0011`–`0x0012` | `TAPE_TRIG` | R/W | `[18:0]=trig_mask` (`0x0011`), `[18:0]=trig_val` (`0x0012`) over `{ext_out[5:0], ext_in[4:0], uio_in[7:0]}` |",
        "| `0x0013` | `TAPE_STAT` | R | `[0]=triggered`, `[1]=done`, `[2]=wrapped`, `[16:8]=wr_ptr`, `[25:17]=trig_ptr` |",
        "| `0x1000` / `0x1100` | `L{0,1}_PINCFG` | R/W | `[3:0]=out_base`, `[7:4]=out_cnt`, `[11:8]=set_base`, `[15:12]=set_cnt`, `[19:16]=in_base`, `[23:20]=ss_base`, `[26:24]=ss_cnt`, `[27]=ss_opt`, `[28]=out_right`, `[29]=in_right` |",
        "| `0x1001` / `0x1101` | `L{0,1}_SHFCFG` | R/W | `[5:0]=pull_thresh`, `[11:6]=push_thresh`, `[20:12]=entry_pc` |",
        "| `0x1002` / `0x1102` | `L{0,1}_TX_FIFO` | W | Push 32-bit word into 4-deep Lane TX FIFO |",
        "| `0x1003` / `0x1103` | `L{0,1}_RX_FIFO` | R | Pop 32-bit word from 4-deep Lane RX FIFO |",
        "| `0x1004` / `0x1104` | `L{0,1}_STATUS` | R | `[8:0]=pc`, `[16:9]=flags`, `[19:17]=tx_lvl`, `[22:20]=rx_lvl`, `[23]=crc_ok`, `[24]=btu_rxerr`, `[25]=btu_eop` |",
        "| `0x1005`–`0x1006` | `L0_DBG_X/Y` | R | Live 32-bit `X` and `Y` register readback (`0x1105`–`0x1106` for Lane 1) |",
        "| `0x1007` / `0x1107` | `L{0,1}_BTUCFG0` | R/W | `[15:0]=bit_period` (cycles/bit), `[23:16]=frac_inc`, `[25:24]=line_code` (`0`=NRZ, `1`=NRZI, `2`=Manch), `[26]=idle_pol`, `[27]=diff_en`, `[28]=stuff_en`, `[29]=can_mode` |",
        "| `0x1008` / `0x1108` | `L{0,1}_BTUCFG1` | R/W | `[2:0]=stuff_n` (e.g. `6` for USB, `5` for CAN), `[18:3]=rx_sample_phase` |",
        "| `0x1009`–`0x100E` | `L0_CRC_*` | R/W | `POLY` (`0x1009`), `INIT` (`0x100A`), `XOR` (`0x100B`), `RES` (`0x100C`), `CTRL` (`0x100D`: `[5:0]=width`, `[6]=reflect`), `VAL` (`0x100E`, R) (`0x1109`–`0x110E` for Lane 1) |",
        "| `0x4000`–`0x41FF` | `SRAM_L0` | R/W | Lane 0 512×32 instruction memory (host access while Lane 0 stopped) |",
        "| `0x5000`–`0x51FF` | `SRAM_L1` | R/W | Lane 1 512×32 instruction memory (host access while Lane 1 stopped) |",
        "| `0x8000`–`0x81FF` | `SRAM_TAPE` | R/W | TAPE 512×32 logic analyzer capture memory (`{delta[12:0], pins[18:0]}`) |",
        "",
    ]
    DOC_OUT.write_text("\n".join(lines))


def generate():
    spec = yaml.safe_load(SPEC_PATH.read_text())

    # 1. Generate src/mtr_isa_defs.vh
    lines = [
        "// AUTO-GENERATED from spec/isa.yaml — DO NOT EDIT BY HAND",
        "`ifndef MTR_ISA_DEFS_VH",
        "`define MTR_ISA_DEFS_VH",
        "",
        f"`define MTR_WORD_W  {spec['word_width']}",
        f"`define MTR_IMEM_D  {spec['imem_depth']}",
        f"`define MTR_LANES   {spec['num_lanes']}",
        "",
        "// Primary Opcodes [31:28]",
    ]
    for name, info in spec["opcodes"].items():
        lines.append(f"`define OP_{name:<8} 4'h{info['code']:X}")

    for op_name, info in spec["opcodes"].items():
        for group in ("conds", "srcs", "dsts", "mops", "regs", "aops", "kinds", "subs"):
            if group in info:
                lines.append(f"\n// {op_name} {group}")
                prefix = f"{op_name}_{group[:-1].upper()}"
                for k, v in info[group].items():
                    lines.append(f"`define {prefix}_{k:<14} {v}")

    lines.append("\n`endif // MTR_ISA_DEFS_VH\n")
    DEFS_OUT.write_text("\n".join(lines))

    # 2. Generate src/mtr_decode.v (Verilog-2005 for Yosys/Icarus/Verilator)
    dec = '''// AUTO-GENERATED from spec/isa.yaml — DO NOT EDIT BY HAND
`default_nettype none
`include "mtr_isa_defs.vh"

module mtr_decode (
    input  wire [31:0] instr,
    output wire [3:0]  op,
    output wire [4:0]  rep,
    output wire [3:0]  ss,
    output wire [18:0] arg,
    output wire [4:0]  jmp_cond,
    output wire [4:0]  jmp_sel,
    output wire [8:0]  jmp_tgt,
    output wire        wait_pol,
    output wire [2:0]  wait_src,
    output wire [4:0]  wait_idx,
    output wire        wait_tmo,
    output wire [2:0]  sub3,
    output wire [15:0] imm16,
    output wire [4:0]  bit_cnt,
    output wire [3:0]  mods,
    output wire [3:0]  alu_op,
    output wire        alu_dst,
    output wire        alu_bsel,
    output wire [12:0] alu_b,
    output wire        is_blocking
);
    assign op       = instr[31:28];
    assign rep      = instr[27:23];
    assign ss       = instr[22:19];
    assign arg      = instr[18:0];

    assign jmp_cond = instr[18:14];
    assign jmp_sel  = instr[13:9];
    assign jmp_tgt  = instr[8:0];

    assign wait_pol = instr[18];
    assign wait_src = instr[17:15];
    assign wait_idx = instr[14:10];
    assign wait_tmo = instr[9];

    assign sub3     = instr[18:16];
    assign imm16    = instr[15:0];
    assign bit_cnt  = instr[15:11];
    assign mods     = instr[15:12];

    assign alu_op   = instr[18:15];
    assign alu_dst  = instr[14];
    assign alu_bsel = instr[13];
    assign alu_b    = instr[12:0];

    // Formal Timing Contract (TC1/TC2): exact blocking classification
    wire fifo_blk  = (op == `OP_FIFO)  && ((sub3 == 3'd1) || (sub3 == 3'd5));
    wire xlane_blk = (op == `OP_XLANE) && ((sub3 == 3'd2) || (sub3 == 3'd3));
    assign is_blocking = (op == `OP_WAIT) || (op == `OP_TXB) || (op == `OP_RXB)
                         || fifo_blk || xlane_blk;
endmodule
`default_nettype wire
'''
    DEC_OUT.write_text(dec)

    # 3. Generate docs/ISA_REFERENCE.md
    generate_isa_doc(spec)
    print(f"Generated {DEFS_OUT.relative_to(ROOT)}, {DEC_OUT.relative_to(ROOT)}, and {DOC_OUT.relative_to(ROOT)}")


if __name__ == "__main__":
    generate()

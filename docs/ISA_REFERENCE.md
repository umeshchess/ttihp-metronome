# METRONOME-FI v1.0 Instruction Set & CSR Reference

*Auto-generated from [`spec/isa.yaml`](../spec/isa.yaml) by `tools/gen_isa.py`. Any change to `spec/isa.yaml` regenerates `src/mtr_isa_defs.vh`, `src/mtr_decode.v`, and this document together.*

---

## 1. Machine Model & Timing Contract (TC1 / TC2)

- **Word Width:** `32`-bit fixed-width instructions, 1 issue/cycle, zero pipeline hazards, zero branch-delay slots.
- **Instruction Memory:** `2` lanes × `512`×32-bit dedicated hardened SRAM macros (`u_sram_l0`, `u_sram_l1`).
- **Per-Lane Architectural State:** `PC[8:0]`, 32-bit scratch registers `X`, `Y`, 32-bit shift registers `OSR` (`osr_cnt[5:0]`) and `ISR` (`isr_cnt[5:0]`), 16-bit free-running countdown `TIMER`, 8-bit software `FLAGS`, 4-deep `TX_FIFO` / `RX_FIFO`, and 4-deep hardware `CALL`/`RET` stack (`ret_stk[0..3]`, `ret_sp[2:0]`).
- **Timing Contract TC1 (Non-Blocking):** Formally proven via `formal/lane_tc1.sby` (SymbiYosys k-induction) to **never stall** and to retire in exactly **`1 + rep`** cycles (`1..32` cycles).
- **Timing Contract TC2 (Blocking):** `WAIT`, `TXB`, `RXB`, `FIFO PUSH_BLK/PULL_BLK`, and `XLANE IRQ_WAIT/SYNC` stall until their hardware condition is satisfied (or `WAIT` timer expires when `tmo=1`), then hold for `rep` additional cycles.
- **Side-Set (`SS[3:0]`):** Applied on the **first cycle** of every instruction (`first_cyc=1`) when `cfg_ss_cnt != 0` (and `ss[3] == 1` if `cfg_ss_opt=1`). If an instruction also writes `PINS` (`SET`/`OUT`/`MOV`), the explicit pin write overrides overlapping side-set bits on that cycle.

### Top-Level 32-Bit Instruction Word Layout

| Bits | Field | Width | Description |
|---|---|---:|---|
| `[31:28]` | `OP` | 4 | Primary opcode (`0x0`–`0xF`) |
| `[27:23]` | `REP` | 5 | Extra hold cycles after execution (`0..31` → `1..32` total cycles on TC1) |
| `[22:19]` | `SS` | 4 | Side-set value (`ss[3:0]`, or `{en, val[2:0]}` when `cfg_ss_opt=1`) |
| `[18:0]` | `ARG` | 19 | Opcode-specific argument fields (detailed per instruction below) |

### Lane Status Word (`MOV dst, STATUS` / `IN RXSTAT, cnt`)

| Bit | Flag | Meaning |
|---:|---|---|
| `0` | `CRC_OK` | Live `mtr_crc` register equals `CRC_RES` |
| `1` | `BTU_RXERR` | Sticky BTU receive framing / bit-stuffing error |
| `2` | `BTU_EOP` | BTU End-of-Packet (e.g., USB SE0) detected |
| `3` | `OSR_E` | `osr_cnt >= (pull_thresh == 0 ? 32 : pull_thresh)` |
| `4` | `ISR_F` | `isr_cnt >= (push_thresh == 0 ? 32 : push_thresh)` |
| `5` | `TX_E` | Lane `TX_FIFO` is empty |
| `6` | `RX_F` | Lane `RX_FIFO` is full (4 words) |
| `7` | `ALU_Z` | Last `ALU` result was zero |
| `8` | `ALU_C` | Last `ALU` `ADD`/`SUB`/`CMP` carry/borrow out |
| `9` | `FLAG_TMO` | Last `WAIT` exited via `TIMER == 0` timeout |
| `10` | `STK_OVF` | Sticky 4-deep `CALL` stack overflow |
| `11` | `STK_UDF` | Sticky 4-deep `RET` stack underflow |

---

## 2. Opcode Summary Table (All 16 Opcodes)

| Hex | Mnemonic | Class | Argument Fields (`[18:0]`) |
|---|---|---|---|
| `0x0` | **`JMP`** | TC1 (1+rep) | `cond[18:14]`, `sel[13:9]`, `tgt[8:0]` |
| `0x1` | **`WAIT`** | TC2 (blocking) | `pol[18]`, `src[17:15]`, `idx[14:10]`, `tmo[9]` |
| `0x2` | **`SET`** | TC1 (1+rep) | `dst[18:16]`, `imm[15:0]` |
| `0x3` | **`OUT`** | TC1 (1+rep) | `dst[18:16]`, `cnt[15:11]` |
| `0x4` | **`IN`** | TC1 (1+rep) | `src[18:16]`, `cnt[15:11]` |
| `0x5` | **`MOV`** | TC1 (1+rep) | `dst[18:16]`, `mop[15:13]`, `src[12:10]` |
| `0x6` | **`ALU`** | TC1 (1+rep) | `aop[18:15]`, `dst[14]`, `bsel[13]`, `b[12:0]` |
| `0x7` | **`FIFO`** | TC1 / TC2 | `kind[18:16]` |
| `0x8` | **`CRC`** | TC1 (1+rep) | `sub[18:16]`, `arg[14:10]` |
| `0x9` | **`TXB`** | TC2 (blocking) | `src[18:16]`, `mods[15:12]` |
| `0xA` | **`RXB`** | TC2 (blocking) | `dst[18:16]`, `mods[15:12]` |
| `0xB` | **`CALL`** | TC1 (1+rep) | `tgt[8:0]` |
| `0xC` | **`RET`** | TC1 (1+rep) | *(unused, 0)* |
| `0xD` | **`XLANE`** | TC1 / TC2 | `kind[18:16]`, `idx[15:13]` |
| `0xE` | **`SYS`** | TC1 (1+rep) | `sub[18:16]`, `act[15:12]` |
| `0xF` | **`NOP`** | TC1 (1+rep) | *(unused, 0)* |

---

## 3. Complete Opcode-by-Opcode Specification

### `0x0` — `JMP`

- **Timing Class:** TC1 (1 + `rep` cycles, zero branch penalty)
- **Assembly Syntax:** `JMP <cond>[, <sel>], <label|pc> [ss N] [rep N]`
- **Encoding:** `[31:28]=0x0` | `[27:23]=rep` | `[22:19]=ss` | `[18:14]=cond` | `[13:9]=sel` | `[8:0]=tgt`
- **Semantics:** Evaluates 5-bit condition `cond` (using 5-bit pin/flag index `sel` for `PIN_*` and `FLAG_*`). If true, sets `PC <- tgt[8:0]` (with zero-bubble SRAM prefetch); otherwise `PC <- PC + 1`. For `X_DEC_NZ` and `Y_DEC_NZ`, the branch test uses the pre-decrement value (`reg != 0`) and decrements `X` or `Y` by 1 on the same cycle if non-zero.
- **Status / Flags:** Reads `ALU_Z`, `ALU_C`, `TMO`, `OSR_E`, `ISR_F`, `TX_E`, `RX_F`, `CRC_OK`, `RXERR`, `EOP`. Does not modify status flags.
- **Example:** `JMP X_DEC_NZ, bit_loop   ; Loop while X != 0, decrementing X each iteration`
- **Enumerated `conds`:** `ALWAYS=0`, `X_DEC_NZ=1`, `Y_DEC_NZ=2`, `X_ZERO=3`, `Y_ZERO=4`, `PIN_HI=5`, `PIN_LO=6`, `FLAG_HI=7`, `FLAG_LO=8`, `OSR_E=9`, `ISR_F=10`, `TX_E=11`, `RX_F=12`, `TMR_EXP=13`, `ALU_Z=14`, `ALU_C=15`, `TMO=16`, `CRC_OK=17`, `RXERR=18`, `EOP=19`

### `0x1` — `WAIT`

- **Timing Class:** TC2 (blocks until condition met or 16-bit timer expires when `tmo=1`, then + `rep` cycles)
- **Assembly Syntax:** `WAIT <pol>, <src>[, <idx>] [tmo] [ss N] [rep N]`
- **Encoding:** `[31:28]=0x1` | `[27:23]=rep` | `[22:19]=ss` | `[18]=pol` | `[17:15]=src` | `[14:10]=idx` | `[9]=tmo`
- **Semantics:** Stalls execution (`instr_stall=1`) until the selected event triggers: pin level (`PIN_LVL == pol`), pin edges (`PIN_RISE`/`PIN_FALL`/`PIN_EDGE`), software flag (`FLAG[idx] == pol`), cross-lane IRQ (`XLANE_IRQ[idx] == pol`), `TIMER == 0`, or `BTU_TICK == 1`. If `tmo=1` and `TIMER == 0` while the condition is still false, releases the stall immediately and sets `FLAG_TMO`.
- **Status / Flags:** Updates `FLAG_TMO` (`status[9]`): set to `1` on timeout release, cleared to `0` on normal match.
- **Example:** `WAIT 1, PIN_RISE, 1 tmo  ; Wait for rising edge on P1 or exit with TMO if TIMER==0`
- **Enumerated `srcs`:** `PIN_LVL=0`, `PIN_RISE=1`, `PIN_FALL=2`, `PIN_EDGE=3`, `FLAG=4`, `XLANE_IRQ=5`, `TIMER=6`, `BTU_TICK=7`

### `0x2` — `SET`

- **Timing Class:** TC1 (1 + `rep` cycles)
- **Assembly Syntax:** `SET <dst>, <imm16> [ss N] [rep N]`
- **Encoding:** `[31:28]=0x2` | `[27:23]=rep` | `[22:19]=ss` | `[18:16]=dst` | `[15:0]=imm`
- **Semantics:** Writes 16-bit unsigned immediate `imm16` into `dst`. For `PINS`/`PINDIRS`, shifts `imm16[13:0]` left by `cfg_set_base` and masks to `cfg_set_cnt` bits (overriding side-set if both target the same pin). For `X`/`Y`, zero-extends to 32 bits. For `OSR`, loads `imm16` and resets `osr_cnt <- 0`. For `TIMER`, loads 16-bit free-running countdown timer. For `FLAGS`, writes `reg_flags[7:0]`.
- **Status / Flags:** Updates `OSR_E` indirectly when `dst == OSR` (`osr_cnt <- 0`).
- **Example:** `SET PINDIRS, 1           ; Drive out_base pin as output; SET X, 7 loads 7 into X`
- **Enumerated `dsts`:** `PINS=0`, `PINDIRS=1`, `X=2`, `Y=3`, `FLAGS=4`, `TIMER=5`, `OSR=6`

### `0x3` — `OUT`

- **Timing Class:** TC1 (1 + `rep` cycles)
- **Assembly Syntax:** `OUT <dst>, <cnt> [ss N] [rep N]   (cnt=0 means 32 bits)`
- **Encoding:** `[31:28]=0x3` | `[27:23]=rep` | `[22:19]=ss` | `[18:16]=dst` | `[15:11]=cnt`
- **Semantics:** Shifts `eff_cnt` (`cnt == 0 ? 32 : cnt`) bits out of `OSR` (LSB-first if `cfg_out_right=1`, MSB-first if `cfg_out_right=0`) into `dst` (`PINS`, `X`, `Y`, `NULL`, `PINDIRS`, or `ISR`), zero-filling the vacated `OSR` bits and saturating `osr_cnt <= min(32, osr_cnt + eff_cnt)`. For `PINS`/`PINDIRS`, aligns shifted bits to `cfg_out_base` masked by `cfg_out_cnt`. For `ISR`, overwrites `ISR` with the shifted value and sets `isr_cnt <- eff_cnt`.
- **Status / Flags:** Updates `OSR_E` (`osr_cnt >= pull_thresh`) and, if `dst == ISR`, `ISR_F` (`isr_cnt >= push_thresh`).
- **Example:** `OUT PINS, 1 ss 0 rep 5   ; Shift 1 OSR bit onto MOSI while pulling SCLK low via side-set`
- **Enumerated `dsts`:** `PINS=0`, `X=1`, `Y=2`, `NULL=3`, `PINDIRS=4`, `ISR=5`

### `0x4` — `IN`

- **Timing Class:** TC1 (1 + `rep` cycles)
- **Assembly Syntax:** `IN <src>, <cnt> [ss N] [rep N]   (cnt=0 means 32 bits)`
- **Encoding:** `[31:28]=0x4` | `[27:23]=rep` | `[22:19]=ss` | `[18:16]=src` | `[15:11]=cnt`
- **Semantics:** Shifts `eff_cnt` (`cnt == 0 ? 32 : cnt`) LSBs from `src` (`PINS >> cfg_in_base`, `X`, `Y`, `NULL`, `OSR`, `CRC` register value, or `RXSTAT` lane status word) into `ISR` (entering MSB-side if `cfg_in_right=1`, LSB-side if `cfg_in_right=0`), saturating `isr_cnt <= min(32, isr_cnt + eff_cnt)`.
- **Status / Flags:** Updates `ISR_F` (`isr_cnt >= push_thresh`). Reads `crc_value` (`CRC`) or `status_word` (`RXSTAT`).
- **Example:** `IN PINS, 1 ss 1 rep 5    ; Sample MISO on rising SCLK edge into ISR`
- **Enumerated `srcs`:** `PINS=0`, `X=1`, `Y=2`, `NULL=3`, `OSR=4`, `CRC=5`, `RXSTAT=6`

### `0x5` — `MOV`

- **Timing Class:** TC1 (1 + `rep` cycles)
- **Assembly Syntax:** `MOV <dst>, [~|::]<src> [ss N] [rep N]`
- **Encoding:** `[31:28]=0x5` | `[27:23]=rep` | `[22:19]=ss` | `[18:16]=dst` | `[15:13]=mop` | `[12:10]=src`
- **Semantics:** Copies `src` (`X`, `Y`, `OSR`, `ISR`, `PINS >> cfg_in_base`, `TIMER`, `STATUS`) through unary modifier `mop` (`NONE`, bitwise `INV` `~`, or 32-bit `BITREV` `::`) into `dst` (`X`, `Y`, `OSR`, `ISR`, `PINS`, `TIMER`). Writing `OSR` or `ISR` resets its shift counter (`osr_cnt`/`isr_cnt <- 0`). Writing `PINS` writes `val[13:0] << cfg_out_base` masked by `cfg_out_cnt`.
- **Status / Flags:** Updates `OSR_E`/`ISR_F` when `dst` is `OSR`/`ISR`.
- **Example:** `MOV OSR, ::X             ; Bit-reverse X into OSR (useful for LSB/MSB protocol conversion)`
- **Enumerated `mops`:** `NONE=0`, `INV=1`, `BITREV=2`
- **Enumerated `regs`:** `X=0`, `Y=1`, `OSR=2`, `ISR=3`, `PINS=4`, `TIMER=5`, `STATUS=6`

### `0x6` — `ALU`

- **Timing Class:** TC1 (1 + `rep` cycles)
- **Assembly Syntax:** `ALU <aop>, <X|Y>, <Y|X|imm13> [ss N] [rep N]`
- **Encoding:** `[31:28]=0x6` | `[27:23]=rep` | `[22:19]=ss` | `[18:15]=aop` | `[14]=dst` | `[13]=bsel` | `[12:0]=b`
- **Semantics:** Performs 32-bit unsigned operation `aop` (`ADD`, `SUB`, `AND`, `OR`, `XOR`, `SHL`, `SHR`, `CMP`) with operand A = `Y` if `dst=1` else `X`, and operand B = opposite register (`X`/`Y`) if `bsel=1` else zero-extended 13-bit immediate `b[12:0]`. Shift ops use `B[4:0]`. Writes result to `X` or `Y` for all ops except `CMP` (which computes `A - B` for flags only).
- **Status / Flags:** Updates `ALU_Z` (`status[7]`, result == 0) and `ALU_C` (`status[8]`, carry/borrow out of bit 32; 0 for logic/shifts).
- **Example:** `ALU XOR, X, 0x15         ; X <- X ^ 0x15, updating ALU_Z and clearing ALU_C`
- **Enumerated `aops`:** `ADD=0`, `SUB=1`, `AND=2`, `OR=3`, `XOR=4`, `SHL=5`, `SHR=6`, `CMP=7`

### `0x7` — `FIFO`

- **Timing Class:** TC1 for `_NB`/`_IF_*`; TC2 (blocking) for `PUSH_BLK` (if RX full) and `PULL_BLK` (if TX empty)
- **Assembly Syntax:** `FIFO <PUSH_NB|PUSH_BLK|PUSH_IF_FULL|PULL_NB|PULL_BLK|PULL_IF_EMPTY> [ss N] [rep N]`
- **Encoding:** `[31:28]=0x7` | `[27:23]=rep` | `[22:19]=ss` | `[18:16]=kind`
- **Semantics:** Transfers 32-bit words between shift registers and the 4-deep per-lane FIFOs. `PUSH_*` pushes `ISR` into `RX_FIFO` (dropping if full on `PUSH_NB`) and clears `ISR <- 0`, `isr_cnt <- 0`. `PULL_*` pops `TX_FIFO` into `OSR` (loading `0` if empty on `PULL_NB`) and clears `osr_cnt <- 0`. `PUSH_IF_FULL` and `PULL_IF_EMPTY` execute conditionally when `isr_full` / `osr_empty` is asserted.
- **Status / Flags:** Updates `TX_E` (`status[5]`), `RX_F` (`status[6]`), `OSR_E` (`status[3]`), and `ISR_F` (`status[4]`).
- **Example:** `FIFO PULL_BLK            ; Stall until host writes TX_FIFO, then load OSR`
- **Enumerated `kinds`:** `PUSH_NB=0`, `PUSH_BLK=1`, `PUSH_IF_FULL=2`, `PULL_NB=4`, `PULL_BLK=5`, `PULL_IF_EMPTY=6`

### `0x8` — `CRC`

- **Timing Class:** TC1 (1 + `rep` cycles)
- **Assembly Syntax:** `CRC <INIT|FEED_BIT|FEED_BYTE|TO_ISR|CHECK> [ss N] [rep N]`
- **Encoding:** `[31:28]=0x8` | `[27:23]=rep` | `[22:19]=ss` | `[18:16]=sub` | `[14:10]=arg`
- **Semantics:** Drives the lane's programmable 1–32-bit CRC coprocessor (`mtr_crc`, configured via CSRs `CRC_POLY`, `CRC_INIT`, `CRC_XOR`, `CRC_RES`, `CRC_CTRL`). `INIT` loads `CRC_INIT`; `FEED_BIT` feeds `OSR[0]` (1 cycle); `FEED_BYTE` feeds a byte command pulse; `CHECK` compares live register against `CRC_RES`; finalized CRC value is readable via `IN CRC, <cnt>` or CSR `0x100E`/`0x110E`. Note: `TXB`/`RXB` with `mods[0]=1` also feed the CRC engine automatically per wire bit.
- **Status / Flags:** Updates `CRC_OK` (`status[0]`, `(crc_reg == CRC_RES)`).
- **Example:** `CRC INIT                 ; Initialize hardware CRC-15 / CRC-16 / CRC-32 engine`
- **Enumerated `subs`:** `INIT=0`, `FEED_BIT=1`, `FEED_BYTE=2`, `TO_ISR=3`, `CHECK=4`

### `0x9` — `TXB`

- **Timing Class:** TC2 (blocks until BTU accepts bit `txb_ready=1`, then + `rep` cycles)
- **Assembly Syntax:** `TXB <src>, <mods4> [ss N] [rep N]`
- **Encoding:** `[31:28]=0x9` | `[27:23]=rep` | `[22:19]=ss` | `[18:16]=src` | `[15:12]=mods`
- **Semantics:** Hands one logical bit/symbol to the lane's Bit-Timing Unit (`mtr_btu`) for line-coded transmission (NRZ, NRZI, or Manchester at the configured Bresenham fractional baud rate). `src`: `OSR` (shifts out 1 bit from `OSR` on accept and increments `osr_cnt`), `ZERO`, `ONE`, `CRC_BIT` (shifts next CRC MSB/LSB), `SYM_J`, `SYM_K`, `SYM_SE0` (USB single-ended zero), or `IDLE` (release/idle line). `mods[0]`: feed bit into hardware CRC; `mods[1]`: enable USB/CAN bit-stuffing; `mods[2]`: enable line coding.
- **Status / Flags:** Updates `OSR_E` when `src == OSR` and `CRC_OK` when `mods[0]=1`.
- **Example:** `TXB OSR, 3               ; Transmit next OSR bit with CAN/USB bit-stuffing (bit1) + CRC feed (bit0)`
- **Enumerated `srcs`:** `OSR=0`, `ZERO=1`, `ONE=2`, `CRC_BIT=3`, `SYM_J=4`, `SYM_K=5`, `SYM_SE0=6`, `IDLE=7`

### `0xA` — `RXB`

- **Timing Class:** TC2 (blocks until BTU DPLL recovers a data bit `rxb_valid=1`, then + `rep` cycles)
- **Assembly Syntax:** `RXB <ISR|NULL>, <mods4> [ss N] [rep N]`
- **Encoding:** `[31:28]=0xA` | `[27:23]=rep` | `[22:19]=ss` | `[18:16]=dst` | `[15:12]=mods`
- **Semantics:** Blocks until `mtr_btu`'s DPLL recovers and decodes the next wire bit. When `dst == ISR`, shifts `rxb_bit` into `ISR` (respecting `cfg_in_right`) and increments `isr_cnt` (saturating at 32). `dst == NULL` discards the bit while still advancing the DPLL. `mods[0]`: feed recovered bit into hardware CRC; `mods[1]`: enable USB/CAN bit-unstuffing (asserts `btu_rxerr` on stuffing violation).
- **Status / Flags:** Updates `ISR_F` when `dst == ISR`; BTU drives `CRC_OK` (`status[0]`), `RXERR` (`status[1]`), and `EOP` (`status[2]`).
- **Example:** `RXB ISR, 3               ; Receive next DPLL bit into ISR with unstuffing + CRC check`
- **Enumerated `dsts`:** `ISR=0`, `NULL=1`

### `0xB` — `CALL`

- **Timing Class:** TC1 (1 + `rep` cycles)
- **Assembly Syntax:** `CALL <label|pc> [ss N] [rep N]`
- **Encoding:** `[31:28]=0xB` | `[27:23]=rep` | `[22:19]=ss` | `[8:0]=tgt`
- **Semantics:** Pushes `PC + 1` onto the 4-entry hardware return stack and jumps to `tgt[8:0]` with zero branch penalty. If the return stack is already full (`ret_sp == 4`), sets sticky `STK_OVF` and still jumps to `tgt` (without overwriting existing stack entries).
- **Status / Flags:** Sets sticky `STK_OVF` (`status[10]`) on overflow.
- **Example:** `CALL send_byte           ; Push return PC onto 4-deep hardware stack and jump`

### `0xC` — `RET`

- **Timing Class:** TC1 (1 + `rep` cycles)
- **Assembly Syntax:** `RET [ss N] [rep N]`
- **Encoding:** `[31:28]=0xC` | `[27:23]=rep` | `[22:19]=ss`
- **Semantics:** Pops top return address from the 4-entry hardware stack into `PC` (`ret_sp <- ret_sp - 1`). If the stack is empty (`ret_sp == 0`), sets sticky `STK_UDF` and falls through to `PC + 1`.
- **Status / Flags:** Sets sticky `STK_UDF` (`status[11]`) on underflow.
- **Example:** `RET                      ; Return to caller in 1 cycle`

### `0xD` — `XLANE`

- **Timing Class:** TC1 for `IRQ_SET`/`IRQ_CLR`; TC2 (blocking) for `IRQ_WAIT` and `SYNC`
- **Assembly Syntax:** `XLANE <IRQ_SET|IRQ_CLR|IRQ_WAIT|SYNC>, <idx0..7> [ss N] [rep N]`
- **Encoding:** `[31:28]=0xD` | `[27:23]=rep` | `[22:19]=ss` | `[18:16]=kind` | `[15:13]=idx`
- **Semantics:** Coordinates lockstep execution between Lane 0 and Lane 1 via an 8-bit shared IRQ register (`REG 0x0007`) and a hardware barrier. `IRQ_SET`/`IRQ_CLR` set or clear `xlane_irq[idx]` in 1 cycle. `IRQ_WAIT` stalls until `xlane_irq[idx] == 1`. `SYNC` stalls until both lanes execute `XLANE SYNC` with matching `idx`, releasing both on the exact same 60 MHz clock edge.
- **Status / Flags:** Reads/writes global `xlane_irq[7:0]` (also visible via host CSR `0x0005` / `0x0007`).
- **Example:** `XLANE SYNC, 0            ; Lockstep barrier between Lane 0 and Lane 1 on channel 0`
- **Enumerated `kinds`:** `IRQ_SET=0`, `IRQ_CLR=1`, `IRQ_WAIT=2`, `SYNC=3`

### `0xE` — `SYS`

- **Timing Class:** TC1 (1 + `rep` cycles; `HALT` freezes lane after retiring)
- **Assembly Syntax:** `SYS <HALT|SNAPSHOT|TRACE_MARK|BTU_CTL|FAULT>[, <act4>] [ss N] [rep N]`
- **Encoding:** `[31:28]=0xE` | `[27:23]=rep` | `[22:19]=ss` | `[18:16]=sub` | `[15:12]=act`
- **Semantics:** Control and instrumentation triggers. `HALT` asserts `halted_by_sys` (stopping lane execution cleanly until `pulse_clear` or reset). `SNAPSHOT` reserves a debug hook. `TRACE_MARK, act` pulses `trace_mark` for 1 cycle to trigger the TAPE 60 MHz logic analyzer (`tape_trig_mode=3`). `BTU_CTL, act` controls the lane's BTU (`act=0`: reset/arm DPLL and release pad override; `act=1`: enable BTU pad drive on `out_base` / `out_base+1`). `FAULT` fires a 1-cycle `fault_fire` pulse to `mtr_pinfab`, starting the inline hardware fault injector for `cfg_flt_dur` cycles (`REG 0x0004`) and triggering TAPE if armed in fault mode (`tape_trig_mode=2`).
- **Status / Flags:** `HALT` sets lane halt bit in `REG 0x0005`; `FAULT` asserts `fault_active` (`REG 0x0005[11]`).
- **Example:** `SYS FAULT                ; Fire cycle-exact inline fault injector on configured pin/duration`
- **Enumerated `subs`:** `HALT=0`, `SNAPSHOT=1`, `TRACE_MARK=2`, `BTU_CTL=3`, `FAULT=4`

### `0xF` — `NOP`

- **Timing Class:** TC1 (1 + `rep` cycles)
- **Assembly Syntax:** `NOP [ss N] [rep N]`
- **Encoding:** `[31:28]=0xF` | `[27:23]=rep` | `[22:19]=ss`
- **Semantics:** Performs no register/ALU/FIFO mutation. Commonly paired with `rep N` for exact 1..32-cycle delays and/or `ss N` for zero-overhead pin toggles.
- **Status / Flags:** No status flags modified.
- **Example:** `NOP ss 1 rep 19          ; Set side-set pin high and hold for exactly 20 clock cycles`

---

## 4. Host SPI & CSR Bitfield Reference

Host interface: Mode-0 SPI (`CS_N=ui_in[0]`, `SCK=ui_in[1] <= 5 MHz`, `MOSI=ui_in[2]`, `MISO=uo_out[0]`).
Commands: `0x00` Read32 (`[cmd, addr_hi, addr_lo, dummy, d3..d0]`), `0x80` Write32 (`[cmd, addr_hi, addr_lo, d3..d0]`), `0xC0` Burst-Write32 (auto-incrementing address).

| Addr | Name | R/W | Bitfields |
|---|---|---|---|
| `0x0000` | `CHIP_ID` | R | Constant `0x4D540100` (`"MT"` v1.0) |
| `0x0001` | `GLOBAL_CTRL` | R/W | `[1:0]=cfg_run`, `[9:8]=pulse_step` (W1P), `[17:16]=pulse_clear` (W1P; resets lane + BTU `tx_drive_en`) |
| `0x0002` | `PIN_MODE` | R/W | `[7:0]=cfg_od_en` (hardware open-drain clamp on `P0..P7`), `[20:8]=cfg_filt_en` (3-tap majority glitch filter on `P0..P12`) |
| `0x0003` | `PIN_OWNER` | R/W | `[13:0]=cfg_owner_l1` (`0`=Lane 0, `1`=Lane 1 push-pull ownership for `P0..P7, P13..P18`) |
| `0x0004` | `BRIDGE_FAULT` | R/W | `[0]=bridge_en`, `[4:1]=bridge_src`, `[8:5]=bridge_dst`, `[10:9]=flt_mode` (`01`=flip, `10`=force0, `11`=force1), `[14:11]=flt_pin`, `[22:15]=flt_dur` (`1..255` cyc), `[24]=host_fault_fire` (W1P) |
| `0x0005` | `GLOBAL_STAT` | R | `[7:0]=xlane_irq`, `[11]=fault_active`, `[13:12]=lane_stalled`, `[15:14]=lane_halted` |
| `0x0006` | `CYCLE_CNT` | R | Free-running 32-bit 60 MHz clock counter |
| `0x0007` | `XLANE_IRQ` | R/W | `[7:0]=xlane_irq` shared cross-lane IRQ flags |
| `0x0010` | `TAPE_CTRL` | R/W | `[0]=arm`, `[1]=clear` (W1P), `[3:2]=trig_mode` (`0`=immed, `1`=pattern, `2`=fault, `3`=trace_mark), `[12:4]=post_cnt` |
| `0x0011`–`0x0012` | `TAPE_TRIG` | R/W | `[18:0]=trig_mask` (`0x0011`), `[18:0]=trig_val` (`0x0012`) over `{ext_out[5:0], ext_in[4:0], uio_in[7:0]}` |
| `0x0013` | `TAPE_STAT` | R | `[0]=triggered`, `[1]=done`, `[2]=wrapped`, `[16:8]=wr_ptr`, `[25:17]=trig_ptr` |
| `0x1000` / `0x1100` | `L{0,1}_PINCFG` | R/W | `[3:0]=out_base`, `[7:4]=out_cnt`, `[11:8]=set_base`, `[15:12]=set_cnt`, `[19:16]=in_base`, `[23:20]=ss_base`, `[26:24]=ss_cnt`, `[27]=ss_opt`, `[28]=out_right`, `[29]=in_right` |
| `0x1001` / `0x1101` | `L{0,1}_SHFCFG` | R/W | `[5:0]=pull_thresh`, `[11:6]=push_thresh`, `[20:12]=entry_pc` |
| `0x1002` / `0x1102` | `L{0,1}_TX_FIFO` | W | Push 32-bit word into 4-deep Lane TX FIFO |
| `0x1003` / `0x1103` | `L{0,1}_RX_FIFO` | R | Pop 32-bit word from 4-deep Lane RX FIFO |
| `0x1004` / `0x1104` | `L{0,1}_STATUS` | R | `[8:0]=pc`, `[16:9]=flags`, `[19:17]=tx_lvl`, `[22:20]=rx_lvl`, `[23]=crc_ok`, `[24]=btu_rxerr`, `[25]=btu_eop` |
| `0x1005`–`0x1006` | `L0_DBG_X/Y` | R | Live 32-bit `X` and `Y` register readback (`0x1105`–`0x1106` for Lane 1) |
| `0x1007` / `0x1107` | `L{0,1}_BTUCFG0` | R/W | `[15:0]=bit_period` (cycles/bit), `[23:16]=frac_inc`, `[25:24]=line_code` (`0`=NRZ, `1`=NRZI, `2`=Manch), `[26]=idle_pol`, `[27]=diff_en`, `[28]=stuff_en`, `[29]=can_mode` |
| `0x1008` / `0x1108` | `L{0,1}_BTUCFG1` | R/W | `[2:0]=stuff_n` (e.g. `6` for USB, `5` for CAN), `[18:3]=rx_sample_phase` |
| `0x1009`–`0x100E` | `L0_CRC_*` | R/W | `POLY` (`0x1009`), `INIT` (`0x100A`), `XOR` (`0x100B`), `RES` (`0x100C`), `CTRL` (`0x100D`: `[5:0]=width`, `[6]=reflect`), `VAL` (`0x100E`, R) (`0x1109`–`0x110E` for Lane 1) |
| `0x4000`–`0x41FF` | `SRAM_L0` | R/W | Lane 0 512×32 instruction memory (host access while Lane 0 stopped) |
| `0x5000`–`0x51FF` | `SRAM_L1` | R/W | Lane 1 512×32 instruction memory (host access while Lane 1 stopped) |
| `0x8000`–`0x81FF` | `SRAM_TAPE` | R/W | TAPE 512×32 logic analyzer capture memory (`{delta[12:0], pins[18:0]}`) |

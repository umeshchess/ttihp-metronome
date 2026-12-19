#!/usr/bin/env python3
"""Standalone Cycle-Accurate Golden Reference ISS for METRONOME-FI (all 16 opcodes, driven by spec/isa.yaml)."""
from dataclasses import dataclass
from pathlib import Path
import yaml

M32 = 0xFFFFFFFF
M16 = 0xFFFF
M14 = 0x3FFF
M13 = 0x1FFF
M9  = 0x1FF

def bitrev32(v: int) -> int:
    r = 0
    for i in range(32):
        if (v >> i) & 1:
            r |= 1 << (31 - i)
    return r

def pin_mask14(base: int, cnt: int) -> int:
    m = 0
    end_b = base + cnt
    for k in range(14):
        if base <= k < end_b:
            m |= 1 << k
    return m

def load_isa_spec(path: str = "spec/isa.yaml") -> dict:
    return yaml.safe_load(Path(path).read_text())

@dataclass
class LaneConfig:
    entry_pc: int = 0
    out_base: int = 0
    out_cnt: int = 4
    set_base: int = 0
    set_cnt: int = 4
    in_base: int = 0
    ss_base: int = 0
    ss_cnt: int = 0
    ss_opt: int = 0
    out_right: int = 0
    in_right: int = 0
    pull_thresh: int = 8
    push_thresh: int = 8

class MetronomeLaneISS:
    def __init__(self, imem: list[int], cfg: LaneConfig, tx_preload: list[int] | None = None,
                 spec: dict | None = None):
        self.spec = spec or load_isa_spec()
        ins = self.spec["opcodes"]
        self.OP = {k: v["code"] for k, v in ins.items()}
        self.JMP_C = ins["JMP"]["conds"]
        self.WAIT_S = ins["WAIT"]["srcs"]
        self.SET_D = ins["SET"]["dsts"]
        self.OUT_D = ins["OUT"]["dsts"]
        self.IN_S = ins["IN"]["srcs"]
        self.MOV_M = ins["MOV"]["mops"]
        self.MOV_R = ins["MOV"]["regs"]
        self.ALU_A = ins["ALU"]["aops"]
        self.FIFO_K = ins["FIFO"]["kinds"]
        self.TXB_S = ins["TXB"]["srcs"]
        self.RXB_D = ins["RXB"]["dsts"]
        self.XLANE_K = ins["XLANE"]["kinds"]
        self.SYS_S = ins["SYS"]["subs"]

        self.imem = (imem + [0xF0000000] * 512)[:512]
        self.cfg = cfg
        self.tx_fifo: list[int] = list(tx_preload or [])[:4]
        self.rx_fifo: list[int] = []

        self.primed = 0
        self.pc = cfg.entry_pc & M9
        self.sram_dout = 0
        self.rep_cnt = 0
        self.saved_next_pc = cfg.entry_pc & M9
        self.first_cyc = 1
        self.halted_by_sys = 0

        self.lane_out = 0
        self.lane_oe = 0
        self.x = 0
        self.y = 0
        self.osr = 0
        self.isr = 0
        self.osr_cnt = 32
        self.isr_cnt = 0
        self.timer = 0
        self.flags = 0
        self.alu_z = 0
        self.alu_c = 0
        self.flag_tmo = 0
        self.ret_stk = [0, 0, 0, 0]
        self.ret_sp = 0
        self.stk_ovf = 0
        self.stk_udf = 0

        # Latched external status inputs (for status_word snapshot)
        self._crc_ok = 0
        self._btu_rxerr = 0
        self._btu_eop = 0

        # Pre-clock combinational sideband command outputs captured on last step()
        self.last_sideband = 0
        self.OP_REV = {v: k for k, v in self.OP.items()}
        self.cov = {
            'retired_opcodes': {}, 'stalled_opcodes': {}, 'jmp_taken': {}, 'jmp_not_taken': {},
            'wait_match': {}, 'wait_timeout': {}, 'alu_ops': {}, 'alu_z_hits': 0, 'alu_c_hits': 0,
            'fifo_push': 0, 'fifo_pull': 0, 'fifo_full_seen': 0, 'fifo_empty_seen': 0,
            'crc_subs': {}, 'txb_srcs': {}, 'rxb_dsts': {}, 'xlane_kinds': {}, 'sys_subs': {},
            'max_stack_depth': 0, 'stk_ovf_hits': 0, 'stk_udf_hits': 0, 'ss_applied': 0, 'rep_holds': 0,
        }

    def _osr_empty(self) -> int:
        th = 32 if self.cfg.pull_thresh == 0 else self.cfg.pull_thresh
        return int(self.osr_cnt >= th)

    def _isr_full(self) -> int:
        th = 32 if self.cfg.push_thresh == 0 else self.cfg.push_thresh
        return int(self.isr_cnt >= th)

    def status_word(self, crc_ok: int | None = None, btu_rxerr: int | None = None, btu_eop: int | None = None) -> int:
        co = self._crc_ok if crc_ok is None else (crc_ok & 1)
        re = self._btu_rxerr if btu_rxerr is None else (btu_rxerr & 1)
        eo = self._btu_eop if btu_eop is None else (btu_eop & 1)
        return (
            (self.stk_udf << 11) | (self.stk_ovf << 10) | (self.flag_tmo << 9) |
            (self.alu_c << 8) | (self.alu_z << 7) |
            (int(len(self.rx_fifo) >= 4) << 6) | (int(len(self.tx_fifo) == 0) << 5) |
            (self._isr_full() << 4) | (self._osr_empty() << 3) |
            (eo << 2) | (re << 1) | co
        )

    def snapshot(self) -> tuple:
        return (
            self.pc, self.x, self.y, self.osr, self.isr,
            self.lane_out, self.lane_oe, self.flags, self.status_word(), self.halted_by_sys,
            self.last_sideband,
        )

    def step(
        self,
        pin_sync: int,
        pin_rise: int,
        pin_fall: int,
        xlane_irq: int = 0,
        xlane_sync_go: int = 0,
        crc_value: int = 0,
        crc_ok: int = 0,
        txb_ready: int = 0,
        rxb_valid: int = 0,
        rxb_bit: int = 0,
        btu_tick: int = 0,
        btu_rxerr: int = 0,
        btu_eop: int = 0,
    ) -> None:
        self._crc_ok = crc_ok & 1
        self._btu_rxerr = btu_rxerr & 1
        self._btu_eop = btu_eop & 1

        if self.halted_by_sys:
            self.last_sideband = 0
            return

        w = self.sram_dout
        op       = (w >> 28) & 0xF
        rep      = (w >> 23) & 0x1F
        ss       = (w >> 19) & 0xF
        jmp_cond = (w >> 14) & 0x1F
        jmp_sel  = (w >> 9)  & 0x1F
        jmp_tgt  = w & 0x1FF
        wait_pol = (w >> 18) & 1
        wait_src = (w >> 15) & 0x7
        wait_idx = (w >> 10) & 0x1F
        wait_tmo = (w >> 9)  & 1
        sub3     = (w >> 16) & 0x7
        imm16    = w & 0xFFFF
        bit_cnt  = (w >> 11) & 0x1F
        mods     = (w >> 12) & 0xF
        alu_op   = (w >> 15) & 0xF
        alu_dst  = (w >> 14) & 1
        alu_bsel = (w >> 13) & 1
        alu_b    = w & 0x1FFF
        mov_mop  = (w >> 13) & 0x7
        mov_src  = (w >> 10) & 0x7
        xl_idx   = (w >> 13) & 0x7

        exec_phase = (self.primed == 1) and (self.rep_cnt == 0)
        hold_phase = (self.primed == 1) and (self.rep_cnt != 0)

        # Pack pre-clock combinational sideband commands (must match mtr_lane outputs before posedge)
        xl_set    = int(exec_phase and op == self.OP["XLANE"] and sub3 == self.XLANE_K["IRQ_SET"])
        xl_clr    = int(exec_phase and op == self.OP["XLANE"] and sub3 == self.XLANE_K["IRQ_CLR"])
        xl_sync   = int(exec_phase and op == self.OP["XLANE"] and sub3 == self.XLANE_K["SYNC"])
        crc_en    = int(exec_phase and op == self.OP["CRC"])
        txb_req   = int(exec_phase and op == self.OP["TXB"])
        txb_obit  = (self.osr & 1) if self.cfg.out_right else ((self.osr >> 31) & 1)
        rxb_req   = int(exec_phase and op == self.OP["RXB"])
        btu_en    = int(exec_phase and op == self.OP["SYS"] and sub3 == self.SYS_S["BTU_CTL"])
        flt_fire  = int(exec_phase and op == self.OP["SYS"] and sub3 == self.SYS_S["FAULT"])
        tmark     = int(exec_phase and op == self.OP["SYS"] and sub3 == self.SYS_S["TRACE_MARK"])

        self.last_sideband = (
            (xl_set << 0)
            | (xl_clr << 1)
            | (xl_sync << 2)
            | ((xl_idx if (xl_set or xl_clr or xl_sync) else 0) << 3)
            | (crc_en << 6)
            | ((sub3 if crc_en else 0) << 7)
            | (txb_req << 10)
            | ((sub3 if txb_req else 0) << 11)
            | ((mods if txb_req else 0) << 14)
            | ((txb_obit if txb_req else 0) << 18)
            | (rxb_req << 19)
            | ((mods if rxb_req else 0) << 20)
            | (btu_en << 24)
            | ((mods if btu_en else 0) << 25)
            | (flt_fire << 29)
            | (tmark << 30)
            | ((mods if tmark else 0) << 31)
        )

        # Blocking condition evaluation
        fifo_blk = (op == self.OP["FIFO"]) and (sub3 in (self.FIFO_K["PUSH_BLK"], self.FIFO_K["PULL_BLK"]))
        xl_blk   = (op == self.OP["XLANE"]) and (sub3 in (self.XLANE_K["IRQ_WAIT"], self.XLANE_K["SYNC"]))
        is_blocking = (op in (self.OP["WAIT"], self.OP["TXB"], self.OP["RXB"])) or fifo_blk or xl_blk

        # WAIT evaluation
        pvec = [pin_sync, pin_rise, pin_fall, pin_rise | pin_fall][wait_src & 3]
        wait_pin_bit = ((pvec >> wait_idx) & 1) if wait_idx < 13 else 0
        bvec = self.flags if wait_src == self.WAIT_S["FLAG"] else xlane_irq
        wait_byte_bit = ((bvec >> (wait_idx & 7)) & 1) if (wait_idx >> 3) == 0 else 0
        if wait_src == self.WAIT_S["PIN_LVL"]:
            wait_cond_met = int(wait_pin_bit == wait_pol)
        elif wait_src in (self.WAIT_S["PIN_RISE"], self.WAIT_S["PIN_FALL"], self.WAIT_S["PIN_EDGE"]):
            wait_cond_met = wait_pin_bit
        elif wait_src in (self.WAIT_S["FLAG"], self.WAIT_S["XLANE_IRQ"]):
            wait_cond_met = int(wait_byte_bit == wait_pol)
        elif wait_src == self.WAIT_S["TIMER"]:
            wait_cond_met = int(self.timer == 0)
        elif wait_src == self.WAIT_S["BTU_TICK"]:
            wait_cond_met = int(btu_tick & 1)
        else:
            wait_cond_met = 1
        wait_timed_out = int((op == self.OP["WAIT"]) and wait_tmo and (self.timer == 0) and not wait_cond_met)
        wait_stall = int((not wait_cond_met) and (not wait_timed_out))

        instr_stall = 0
        if exec_phase and is_blocking:
            if op == self.OP["WAIT"]:
                instr_stall = wait_stall
            elif op == self.OP["FIFO"]:
                instr_stall = int(
                    (sub3 == self.FIFO_K["PUSH_BLK"] and len(self.rx_fifo) >= 4) or
                    (sub3 == self.FIFO_K["PULL_BLK"] and len(self.tx_fifo) == 0)
                )
            elif op == self.OP["TXB"]:
                instr_stall = int(not (txb_ready & 1))
            elif op == self.OP["RXB"]:
                instr_stall = int(not (rxb_valid & 1))
            elif op == self.OP["XLANE"]:
                instr_stall = int(
                    (sub3 == self.XLANE_K["IRQ_WAIT"] and not ((xlane_irq >> xl_idx) & 1)) or
                    (sub3 == self.XLANE_K["SYNC"] and not (xlane_sync_go & 1))
                )

        instr_retire = exec_phase and (not instr_stall)

        # Next PC calculation
        pc_plus_1 = (self.pc + 1) & M9
        jmp_pin_bit = ((pin_sync >> jmp_sel) & 1) if jmp_sel < 13 else 0
        jmp_flag_bit = ((self.flags >> (jmp_sel & 7)) & 1) if (jmp_sel >> 3) == 0 else 0
        jmp_map = {
            self.JMP_C["ALWAYS"]: 1,
            self.JMP_C["X_DEC_NZ"]: int(self.x != 0),
            self.JMP_C["Y_DEC_NZ"]: int(self.y != 0),
            self.JMP_C["X_ZERO"]: int(self.x == 0),
            self.JMP_C["Y_ZERO"]: int(self.y == 0),
            self.JMP_C["PIN_HI"]: jmp_pin_bit,
            self.JMP_C["PIN_LO"]: 1 - jmp_pin_bit,
            self.JMP_C["FLAG_HI"]: jmp_flag_bit,
            self.JMP_C["FLAG_LO"]: 1 - jmp_flag_bit,
            self.JMP_C["OSR_E"]: self._osr_empty(),
            self.JMP_C["ISR_F"]: self._isr_full(),
            self.JMP_C["TX_E"]: int(len(self.tx_fifo) == 0),
            self.JMP_C["RX_F"]: int(len(self.rx_fifo) >= 4),
            self.JMP_C["TMR_EXP"]: int(self.timer == 0),
            self.JMP_C["ALU_Z"]: self.alu_z,
            self.JMP_C["ALU_C"]: self.alu_c,
            self.JMP_C["TMO"]: self.flag_tmo,
            self.JMP_C["CRC_OK"]: crc_ok & 1,
            self.JMP_C["RXERR"]: btu_rxerr & 1,
            self.JMP_C["EOP"]: btu_eop & 1,
        }
        jmp_taken = jmp_map.get(jmp_cond, 0)
        next_pc = pc_plus_1
        if op == self.OP["JMP"] and jmp_taken:
            next_pc = jmp_tgt
        elif op == self.OP["CALL"]:
            next_pc = jmp_tgt
        elif op == self.OP["RET"] and self.ret_sp != 0:
            next_pc = self.ret_stk[(self.ret_sp - 1) & 3]

        # SRAM fetch address (1-cycle synchronous read)
        if not self.primed:
            sram_addr = self.pc
        elif hold_phase and self.rep_cnt == 1:
            sram_addr = self.saved_next_pc
        elif instr_retire and rep == 0:
            sram_addr = next_pc
        else:
            sram_addr = self.pc
        next_sram_dout = self.imem[sram_addr]

        # Capture current status before sequential updates
        cur_status = self.status_word(crc_ok, btu_rxerr, btu_eop)
        cur_timer = self.timer
        pin_sync_shf = (pin_sync >> self.cfg.in_base) & M13
        eff_cnt = 32 if bit_cnt == 0 else bit_cnt
        cnt_mask = M32 if eff_cnt == 32 else ((1 << eff_cnt) - 1)

        # Sequential update (models posedge clk)
        if self.timer != 0:
            self.timer = (self.timer - 1) & M16

        if not self.primed:
            self.primed = 1
            self.first_cyc = 1
        elif hold_phase:
            self.cov['rep_holds'] += 1
            self.rep_cnt -= 1
            if self.rep_cnt == 0:
                self.pc = self.saved_next_pc
                self.first_cyc = 1
        else:
            ss_do = (self.first_cyc == 1) and (self.cfg.ss_cnt != 0) and ((not self.cfg.ss_opt) or bool((ss >> 3) & 1))
            ss_bits = (ss & 0x7) if self.cfg.ss_opt else ss
            ss_mask = pin_mask14(self.cfg.ss_base, self.cfg.ss_cnt)
            ss_shf = ((ss_bits << self.cfg.ss_base) & M14) & ss_mask
            lane_out_post_ss = ((self.lane_out & (~ss_mask & M14)) | ss_shf) if ss_do else self.lane_out
            if ss_do:
                self.lane_out = lane_out_post_ss

            if ss_do:
                self.cov['ss_applied'] += 1
            op_name = self.OP_REV.get(op, f'OP_{op}')
            if instr_stall:
                self.cov['stalled_opcodes'][op_name] = self.cov['stalled_opcodes'].get(op_name, 0) + 1
                self.first_cyc = 0
            else:
                self.cov['retired_opcodes'][op_name] = self.cov['retired_opcodes'].get(op_name, 0) + 1
                if op == self.OP['JMP']:
                    bk = 'jmp_taken' if jmp_taken else 'jmp_not_taken'
                    self.cov[bk][str(jmp_cond)] = self.cov[bk].get(str(jmp_cond), 0) + 1
                elif op == self.OP['WAIT']:
                    wk = 'wait_timeout' if wait_timed_out else 'wait_match'
                    self.cov[wk][str(wait_src)] = self.cov[wk].get(str(wait_src), 0) + 1
                elif op == self.OP['ALU']:
                    self.cov['alu_ops'][str(alu_op)] = self.cov['alu_ops'].get(str(alu_op), 0) + 1
                elif op == self.OP['CRC']:
                    self.cov['crc_subs'][str(sub3)] = self.cov['crc_subs'].get(str(sub3), 0) + 1
                elif op == self.OP['TXB']:
                    self.cov['txb_srcs'][str(sub3)] = self.cov['txb_srcs'].get(str(sub3), 0) + 1
                elif op == self.OP['RXB']:
                    self.cov['rxb_dsts'][str(sub3)] = self.cov['rxb_dsts'].get(str(sub3), 0) + 1
                elif op == self.OP['XLANE']:
                    self.cov['xlane_kinds'][str(sub3)] = self.cov['xlane_kinds'].get(str(sub3), 0) + 1
                elif op == self.OP['SYS']:
                    self.cov['sys_subs'][str(sub3)] = self.cov['sys_subs'].get(str(sub3), 0) + 1
                if rep != 0:
                    self.rep_cnt = rep
                    self.saved_next_pc = next_pc
                    self.first_cyc = 0
                else:
                    self.pc = next_pc
                    self.first_cyc = 1

            set_mask = pin_mask14(self.cfg.set_base, self.cfg.set_cnt)
            out_mask = pin_mask14(self.cfg.out_base, self.cfg.out_cnt)

            if op == self.OP["JMP"]:
                if jmp_cond == self.JMP_C["X_DEC_NZ"] and self.x != 0:
                    self.x = (self.x - 1) & M32
                if jmp_cond == self.JMP_C["Y_DEC_NZ"] and self.y != 0:
                    self.y = (self.y - 1) & M32

            elif op == self.OP["WAIT"]:
                if not wait_stall:
                    self.flag_tmo = wait_timed_out

            elif op == self.OP["SET"]:
                set_shf = ((imm16 & M14) << self.cfg.set_base) & set_mask
                if sub3 == self.SET_D["PINS"]:
                    self.lane_out = (lane_out_post_ss & (~set_mask & M14)) | set_shf
                elif sub3 == self.SET_D["PINDIRS"]:
                    self.lane_oe = (self.lane_oe & (~set_mask & M14)) | set_shf
                elif sub3 == self.SET_D["X"]:
                    self.x = imm16
                elif sub3 == self.SET_D["Y"]:
                    self.y = imm16
                elif sub3 == self.SET_D["FLAGS"]:
                    self.flags = imm16 & 0xFF
                elif sub3 == self.SET_D["TIMER"]:
                    self.timer = imm16
                elif sub3 == self.SET_D["OSR"]:
                    self.osr = imm16
                    self.osr_cnt = 0

            elif op == self.OP["OUT"]:
                if self.cfg.out_right:
                    out_val = self.osr & cnt_mask
                    osr_shf = 0 if eff_cnt == 32 else (self.osr >> eff_cnt)
                else:
                    out_val = self.osr if eff_cnt == 32 else ((self.osr >> (32 - eff_cnt)) & cnt_mask)
                    osr_shf = 0 if eff_cnt == 32 else ((self.osr << eff_cnt) & M32)
                out_shf14 = ((out_val & M14) << self.cfg.out_base) & out_mask
                self.osr = osr_shf
                self.osr_cnt = min(32, self.osr_cnt + eff_cnt)
                if sub3 == self.OUT_D["PINS"]:
                    self.lane_out = (lane_out_post_ss & (~out_mask & M14)) | out_shf14
                elif sub3 == self.OUT_D["X"]:
                    self.x = out_val
                elif sub3 == self.OUT_D["Y"]:
                    self.y = out_val
                elif sub3 == self.OUT_D["PINDIRS"]:
                    self.lane_oe = (self.lane_oe & (~out_mask & M14)) | out_shf14
                elif sub3 == self.OUT_D["ISR"]:
                    self.isr = out_val
                    self.isr_cnt = eff_cnt

            elif op == self.OP["IN"]:
                in_map = {
                    self.IN_S["PINS"]: pin_sync_shf,
                    self.IN_S["X"]: self.x,
                    self.IN_S["Y"]: self.y,
                    self.IN_S["NULL"]: 0,
                    self.IN_S["OSR"]: self.osr,
                    self.IN_S["CRC"]: crc_value & M32,
                    self.IN_S["RXSTAT"]: cur_status,
                }
                in_raw = in_map.get(sub3, 0)
                if eff_cnt == 32:
                    isr_shf = in_raw & M32
                elif self.cfg.in_right:
                    isr_shf = (self.isr >> eff_cnt) | (((in_raw & cnt_mask) << (32 - eff_cnt)) & M32)
                else:
                    isr_shf = ((self.isr << eff_cnt) & M32) | (in_raw & cnt_mask)
                self.isr = isr_shf
                self.isr_cnt = min(32, self.isr_cnt + eff_cnt)

            elif op == self.OP["MOV"]:
                mov_map = {
                    self.MOV_R["X"]: self.x,
                    self.MOV_R["Y"]: self.y,
                    self.MOV_R["OSR"]: self.osr,
                    self.MOV_R["ISR"]: self.isr,
                    self.MOV_R["PINS"]: pin_sync_shf,
                    self.MOV_R["TIMER"]: cur_timer,
                    self.MOV_R["STATUS"]: cur_status,
                }
                raw = mov_map.get(mov_src, 0)
                if mov_mop == self.MOV_M["INV"]:
                    val = (~raw) & M32
                elif mov_mop == self.MOV_M["BITREV"]:
                    val = bitrev32(raw)
                else:
                    val = raw
                if sub3 == self.MOV_R["X"]:
                    self.x = val
                elif sub3 == self.MOV_R["Y"]:
                    self.y = val
                elif sub3 == self.MOV_R["OSR"]:
                    self.osr = val; self.osr_cnt = 0
                elif sub3 == self.MOV_R["ISR"]:
                    self.isr = val; self.isr_cnt = 0
                elif sub3 == self.MOV_R["PINS"]:
                    mov_shf = ((val & M14) << self.cfg.out_base) & out_mask
                    self.lane_out = (lane_out_post_ss & (~out_mask & M14)) | mov_shf
                elif sub3 == self.MOV_R["TIMER"]:
                    self.timer = val & M16

            elif op == self.OP["ALU"]:
                a = self.y if alu_dst else self.x
                b = (self.x if alu_dst else self.y) if alu_bsel else alu_b
                sh = b & 31
                if alu_op == self.ALU_A["ADD"]:
                    res = a + b; c = (res >> 32) & 1; r32 = res & M32
                elif alu_op in (self.ALU_A["SUB"], self.ALU_A["CMP"]):
                    res = (a - b) & 0x1FFFFFFFF; c = (res >> 32) & 1; r32 = res & M32
                elif alu_op == self.ALU_A["AND"]:
                    c = 0; r32 = a & b
                elif alu_op == self.ALU_A["OR"]:
                    c = 0; r32 = a | b
                elif alu_op == self.ALU_A["XOR"]:
                    c = 0; r32 = a ^ b
                elif alu_op == self.ALU_A["SHL"]:
                    c = 0; r32 = (a << sh) & M32
                elif alu_op == self.ALU_A["SHR"]:
                    c = 0; r32 = a >> sh
                else:
                    c = 0; r32 = 0
                self.alu_z = int(r32 == 0)
                self.alu_c = c
                if self.alu_z: self.cov['alu_z_hits'] += 1
                if self.alu_c: self.cov['alu_c_hits'] += 1
                if alu_op != self.ALU_A["CMP"]:
                    if alu_dst: self.y = r32
                    else:       self.x = r32

            elif op == self.OP["FIFO"]:
                do_push = (
                    (sub3 == self.FIFO_K["PUSH_NB"]) or
                    (sub3 == self.FIFO_K["PUSH_BLK"] and len(self.rx_fifo) < 4) or
                    (sub3 == self.FIFO_K["PUSH_IF_FULL"] and self._isr_full())
                )
                do_pull = (
                    (sub3 == self.FIFO_K["PULL_NB"]) or
                    (sub3 == self.FIFO_K["PULL_BLK"] and len(self.tx_fifo) > 0) or
                    (sub3 == self.FIFO_K["PULL_IF_EMPTY"] and self._osr_empty())
                )
                if len(self.rx_fifo) >= 4: self.cov['fifo_full_seen'] += 1
                if len(self.tx_fifo) == 0: self.cov['fifo_empty_seen'] += 1
                if do_push:
                    self.cov['fifo_push'] += 1
                    if len(self.rx_fifo) < 4:
                        self.rx_fifo.append(self.isr)
                    self.isr = 0
                    self.isr_cnt = 0
                if do_pull:
                    self.cov['fifo_pull'] += 1
                    if len(self.tx_fifo) > 0:
                        self.osr = self.tx_fifo.pop(0)
                    else:
                        self.osr = 0
                    self.osr_cnt = 0

            elif op == self.OP["TXB"]:
                if (txb_ready & 1) and (sub3 == self.TXB_S["OSR"]):
                    self.osr = (self.osr >> 1) if self.cfg.out_right else ((self.osr << 1) & M32)
                    if self.osr_cnt < 32:
                        self.osr_cnt += 1

            elif op == self.OP["RXB"]:
                if (rxb_valid & 1) and (sub3 == self.RXB_D["ISR"]):
                    rb = rxb_bit & 1
                    self.isr = ((rb << 31) | (self.isr >> 1)) if self.cfg.in_right else (((self.isr << 1) & M32) | rb)
                    if self.isr_cnt < 32:
                        self.isr_cnt += 1

            elif op == self.OP["CALL"]:
                if self.ret_sp < 4:
                    self.ret_stk[self.ret_sp] = pc_plus_1
                    self.ret_sp += 1
                    if self.ret_sp > self.cov['max_stack_depth']: self.cov['max_stack_depth'] = self.ret_sp
                else:
                    self.stk_ovf = 1
                    self.cov['stk_ovf_hits'] += 1

            elif op == self.OP["RET"]:
                if self.ret_sp != 0:
                    self.ret_sp -= 1
                else:
                    self.stk_udf = 1
                    self.cov['stk_udf_hits'] += 1

            elif op == self.OP["SYS"]:
                if sub3 == self.SYS_S["HALT"]:
                    self.halted_by_sys = 1

        self.sram_dout = next_sram_dout

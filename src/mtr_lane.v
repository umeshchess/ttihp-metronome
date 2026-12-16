`default_nettype none
`include "mtr_isa_defs.vh"

module mtr_lane (
    input  wire        clk,
    input  wire        rst_n,

    // Run / Debug control (TC5-safe)
    input  wire        ctrl_run,        // 1 = run, 0 = halted
    input  wire        ctrl_step,       // 1-cycle single-step pulse while halted
    input  wire        ctrl_clear,      // Clear PC/FIFOs/state while halted
    input  wire [8:0]  cfg_entry_pc,    // Start PC loaded on ctrl_clear
    output reg         halted_by_sys,   // Set when lane executes SYS HALT

    // Program SRAM interface (single-port 512x32, 1-cycle read latency)
    output wire        sram_en,
    output wire [8:0]  sram_addr,
    input  wire [31:0] sram_dout,

    // Pin fabric interface
    input  wire [12:0] pin_sync,
    input  wire [12:0] pin_rise,
    input  wire [12:0] pin_fall,
    output reg  [13:0] lane_out,
    output reg  [13:0] lane_oe,

    // Lane CSR configuration
    input  wire [3:0]  cfg_out_base,
    input  wire [3:0]  cfg_out_cnt,
    input  wire [3:0]  cfg_set_base,
    input  wire [3:0]  cfg_set_cnt,
    input  wire [3:0]  cfg_in_base,
    input  wire [3:0]  cfg_ss_base,
    input  wire [2:0]  cfg_ss_cnt,
    input  wire        cfg_ss_opt,      // 1: SS[3] is enable, SS[2:0] is value
    input  wire        cfg_out_right,   // 1: shift OSR right (LSB-first), 0: left
    input  wire        cfg_in_right,    // 1: shift ISR right (LSB-first), 0: left
    input  wire [5:0]  cfg_pull_thresh, // 1..32
    input  wire [5:0]  cfg_push_thresh, // 1..32

    // Host FIFO ports
    input  wire        host_tx_wr,
    input  wire [31:0] host_tx_data,
    output wire        tx_fifo_full,
    output wire        tx_fifo_empty,
    output wire [2:0]  tx_fifo_level,
    input  wire        host_rx_rd,
    output wire [31:0] host_rx_data,
    output wire        rx_fifo_full,
    output wire        rx_fifo_empty,
    output wire [2:0]  rx_fifo_level,

    // Cross-lane IRQ & SYNC fabric
    input  wire [7:0]  xlane_irq_in,
    input  wire        xlane_sync_go,
    output wire        xlane_irq_set_en,
    output wire        xlane_irq_clr_en,
    output wire [2:0]  xlane_irq_idx,
    output wire        xlane_sync_req,
    output wire [2:0]  xlane_sync_idx,

    // Stream Codec (CRC + BTU) hook ports
    output wire        crc_cmd_en,
    output wire [2:0]  crc_cmd_sub,
    output wire [31:0] crc_feed_data,
    input  wire [31:0] crc_value,
    input  wire        crc_ok,
    output wire        txb_req,
    output wire [2:0]  txb_src,
    output wire [3:0]  txb_mods,
    output wire        txb_osr_bit,
    input  wire        txb_ready,
    output wire        rxb_req,
    output wire [3:0]  rxb_mods,
    input  wire        rxb_valid,
    input  wire        rxb_bit,
    input  wire        btu_tick,
    input  wire        btu_rxerr,
    input  wire        btu_eop,
    output wire        btu_ctl_en,
    output wire [3:0]  btu_ctl_act,

    // Inline Fault Injector & Trace / Debug outputs
    output wire        fault_fire,
    output wire        trace_mark,
    output wire [3:0]  trace_mark_val,
    output reg  [8:0]  dbg_pc,
    output wire [31:0] dbg_x,
    output wire [31:0] dbg_y,
    output wire [7:0]  dbg_flags,
    output wire        dbg_stalled
);
    // -------------------------------------------------------------------------
    // 1. Decode current SRAM instruction word
    // -------------------------------------------------------------------------
    wire [3:0]  op;
    wire [4:0]  rep;
    wire [3:0]  ss;
    wire [18:0] arg;
    wire [4:0]  jmp_cond;
    wire [4:0]  jmp_sel;
    wire [8:0]  jmp_tgt;
    wire        wait_pol;
    wire [2:0]  wait_src;
    wire [4:0]  wait_idx;
    wire        wait_tmo;
    wire [2:0]  sub3;
    wire [15:0] imm16;
    wire [4:0]  bit_cnt;
    wire [3:0]  mods;
    wire [3:0]  alu_op;
    wire        alu_dst;
    wire        alu_bsel;
    wire [12:0] alu_b;
    wire        is_blocking;

    mtr_decode u_dec (
        .instr      (sram_dout),
        .op         (op),
        .rep        (rep),
        .ss         (ss),
        .arg        (arg),
        .jmp_cond   (jmp_cond),
        .jmp_sel    (jmp_sel),
        .jmp_tgt    (jmp_tgt),
        .wait_pol   (wait_pol),
        .wait_src   (wait_src),
        .wait_idx   (wait_idx),
        .wait_tmo   (wait_tmo),
        .sub3       (sub3),
        .imm16      (imm16),
        .bit_cnt    (bit_cnt),
        .mods       (mods),
        .alu_op     (alu_op),
        .alu_dst    (alu_dst),
        .alu_bsel   (alu_bsel),
        .alu_b      (alu_b),
        .is_blocking(is_blocking)
    );

    // -------------------------------------------------------------------------
    // 2. Architectural State & FIFOs
    // -------------------------------------------------------------------------
    reg         primed;         // 0: SRAM fetch not yet valid, 1: sram_dout valid
    reg [4:0]   rep_cnt;        // Remaining extra hold cycles (TC1/TC2)
    reg [8:0]   saved_next_pc;  // Held during REP cycles
    reg         first_cyc;      // True on first cycle of an instruction (for SS)

    reg [31:0]  reg_x, reg_y, reg_osr, reg_isr;
    reg [5:0]   osr_cnt, isr_cnt;
    reg [15:0]  reg_timer;
    reg [7:0]   reg_flags;
    reg         alu_z, alu_c, flag_tmo, stk_ovf, stk_udf;

    // 4-deep call return stack
    reg [8:0]   ret_stk0, ret_stk1, ret_stk2, ret_stk3;
    reg [2:0]   ret_sp;         // 0..4

    wire        osr_empty = (osr_cnt >= ((cfg_pull_thresh == 6'd0) ? 6'd32 : cfg_pull_thresh));
    wire        isr_full  = (isr_cnt >= ((cfg_push_thresh == 6'd0) ? 6'd32 : cfg_push_thresh));

    // Internal FIFO handshakes
    wire        lane_fifo_push;
    wire        lane_fifo_pull;
    wire [31:0] tx_fifo_rd_data;

    mtr_fifo #(.WIDTH(32), .DEPTH(4)) u_tx_fifo (
        .clk    (clk),
        .rst_n  (rst_n),
        .clear  (ctrl_clear),
        .wr_en  (host_tx_wr),
        .wr_data(host_tx_data),
        .rd_en  (lane_fifo_pull),
        .rd_data(tx_fifo_rd_data),
        .full   (tx_fifo_full),
        .empty  (tx_fifo_empty),
        .level  (tx_fifo_level)
    );

    mtr_fifo #(.WIDTH(32), .DEPTH(4)) u_rx_fifo (
        .clk    (clk),
        .rst_n  (rst_n),
        .clear  (ctrl_clear),
        .wr_en  (lane_fifo_push),
        .wr_data(reg_isr),
        .rd_en  (host_rx_rd),
        .rd_data(host_rx_data),
        .full   (rx_fifo_full),
        .empty  (rx_fifo_empty),
        .level  (rx_fifo_level)
    );

    // Active execution tick (run or single-step)
    wire active_tick = (ctrl_run && !halted_by_sys) || ctrl_step;
    wire exec_phase  = active_tick && primed && (rep_cnt == 5'd0);
    wire hold_phase  = active_tick && primed && (rep_cnt != 5'd0);

    // -------------------------------------------------------------------------
    // 3. Helper functions (zero-gate bit-reverse & shifterless pin mask)
    // -------------------------------------------------------------------------
    function [31:0] bitrev32;
        input [31:0] v;
        integer k;
        begin
            for (k = 0; k < 32; k = k + 1)
                bitrev32[k] = v[31 - k];
        end
    endfunction

    function [13:0] pin_mask14;
        input [3:0] base;
        input [3:0] cnt;
        reg   [4:0] end_b;
        reg   [4:0] idx;
        integer     k;
        begin
            end_b = {1'b0, base} + {1'b0, cnt};
            for (k = 0; k < 14; k = k + 1) begin
                idx = k[4:0];
                pin_mask14[k] = (idx >= {1'b0, base}) && (idx < end_b);
            end
        end
    endfunction

    // -------------------------------------------------------------------------
    // 4. Blocking / Wait Condition Evaluation (TC2 — shared narrow muxes)
    // -------------------------------------------------------------------------
    reg [12:0] wait_pin_vec;
    always @(*) begin
        case (wait_src[1:0])
            2'd0:    wait_pin_vec = pin_sync;
            2'd1:    wait_pin_vec = pin_rise;
            2'd2:    wait_pin_vec = pin_fall;
            default: wait_pin_vec = pin_rise | pin_fall;
        endcase
    end
    wire       wait_pin_bit  = (wait_idx < 5'd13) ? wait_pin_vec[wait_idx[3:0]] : 1'b0;
    wire [7:0] wait_byte_vec = (wait_src == 3'd`WAIT_SRC_FLAG) ? reg_flags : xlane_irq_in;
    wire       wait_byte_bit = (wait_idx[4:3] == 2'd0) ? wait_byte_vec[wait_idx[2:0]] : 1'b0;

    reg wait_cond_met;
    always @(*) begin
        case (wait_src)
            3'd`WAIT_SRC_PIN_LVL:   wait_cond_met = (wait_pin_bit == wait_pol);
            3'd`WAIT_SRC_PIN_RISE,
            3'd`WAIT_SRC_PIN_FALL,
            3'd`WAIT_SRC_PIN_EDGE:  wait_cond_met = wait_pin_bit;
            3'd`WAIT_SRC_FLAG,
            3'd`WAIT_SRC_XLANE_IRQ: wait_cond_met = (wait_byte_bit == wait_pol);
            3'd`WAIT_SRC_TIMER:     wait_cond_met = (reg_timer == 16'd0);
            3'd`WAIT_SRC_BTU_TICK:  wait_cond_met = btu_tick;
            default:                wait_cond_met = 1'b1;
        endcase
    end

    wire wait_timed_out = (op == `OP_WAIT) && wait_tmo && (reg_timer == 16'd0) && !wait_cond_met;

    wire [2:0] instr_xl_idx = sram_dout[15:13];
    reg instr_stall;
    always @(*) begin
        instr_stall = 1'b0;
        if (exec_phase && is_blocking) begin
            case (op)
                `OP_WAIT:  instr_stall = !wait_cond_met && !wait_timed_out;
                `OP_FIFO:  instr_stall = ((sub3 == 3'd`FIFO_KIND_PUSH_BLK) && rx_fifo_full) ||
                                         ((sub3 == 3'd`FIFO_KIND_PULL_BLK) && tx_fifo_empty);
                `OP_TXB:   instr_stall = !txb_ready;
                `OP_RXB:   instr_stall = !rxb_valid;
                `OP_XLANE: instr_stall = ((sub3 == 3'd`XLANE_KIND_IRQ_WAIT) && !xlane_irq_in[instr_xl_idx]) ||
                                         ((sub3 == 3'd`XLANE_KIND_SYNC)     && !xlane_sync_go);
                default:   instr_stall = 1'b0;
            endcase
        end
    end

    wire instr_retire = exec_phase && !instr_stall;

    // -------------------------------------------------------------------------
    // 5. Branch / Next-PC Calculation (Fast flat path for 60 MHz STA)
    // -------------------------------------------------------------------------
    wire jmp_pin_bit  = (jmp_sel < 5'd13) ? pin_sync[jmp_sel[3:0]] : 1'b0;
    wire jmp_flag_bit = (jmp_sel[4:3] == 2'd0) ? reg_flags[jmp_sel[2:0]] : 1'b0;
    wire reg_x_zero   = (reg_x == 32'd0);
    wire reg_y_zero   = (reg_y == 32'd0);

    reg jmp_taken;
    always @(*) begin
        jmp_taken = 1'b0;
        case (jmp_cond)
            5'd`JMP_COND_ALWAYS:   jmp_taken = 1'b1;
            5'd`JMP_COND_X_DEC_NZ: jmp_taken = ~reg_x_zero;
            5'd`JMP_COND_Y_DEC_NZ: jmp_taken = ~reg_y_zero;
            5'd`JMP_COND_X_ZERO:   jmp_taken =  reg_x_zero;
            5'd`JMP_COND_Y_ZERO:   jmp_taken =  reg_y_zero;
            5'd`JMP_COND_PIN_HI:   jmp_taken =  jmp_pin_bit;
            5'd`JMP_COND_PIN_LO:   jmp_taken = ~jmp_pin_bit;
            5'd`JMP_COND_FLAG_HI:  jmp_taken =  jmp_flag_bit;
            5'd`JMP_COND_FLAG_LO:  jmp_taken = ~jmp_flag_bit;
            5'd`JMP_COND_OSR_E:    jmp_taken = osr_empty;
            5'd`JMP_COND_ISR_F:    jmp_taken = isr_full;
            5'd`JMP_COND_TX_E:     jmp_taken = tx_fifo_empty;
            5'd`JMP_COND_RX_F:     jmp_taken = rx_fifo_full;
            5'd`JMP_COND_TMR_EXP:  jmp_taken = (reg_timer == 16'd0);
            5'd`JMP_COND_ALU_Z:    jmp_taken = alu_z;
            5'd`JMP_COND_ALU_C:    jmp_taken = alu_c;
            5'd`JMP_COND_TMO:      jmp_taken = flag_tmo;
            5'd`JMP_COND_CRC_OK:   jmp_taken = crc_ok;
            5'd`JMP_COND_RXERR:    jmp_taken = btu_rxerr;
            5'd`JMP_COND_EOP:      jmp_taken = btu_eop;
            default:               jmp_taken = 1'b0;
        endcase
    end

    wire [8:0] pc_plus_1 = dbg_pc + 9'd1;
    reg  [8:0] next_pc_comb;
    always @(*) begin
        next_pc_comb = pc_plus_1;
        if (op == `OP_JMP && jmp_taken)
            next_pc_comb = jmp_tgt;
        else if (op == `OP_CALL)
            next_pc_comb = jmp_tgt;
        else if (op == `OP_RET && (ret_sp != 3'd0)) begin
            case (ret_sp[1:0] - 2'd1)
                2'd0: next_pc_comb = ret_stk0;
                2'd1: next_pc_comb = ret_stk1;
                2'd2: next_pc_comb = ret_stk2;
                default: next_pc_comb = ret_stk3;
            endcase
        end
    end

    assign sram_en = active_tick;
    assign sram_addr = !primed                          ? dbg_pc :
                       (hold_phase && rep_cnt == 5'd1)  ? saved_next_pc :
                       (instr_retire && rep == 5'd0)    ? next_pc_comb :
                                                          dbg_pc;

    // -------------------------------------------------------------------------
    // 6. Datapath: Single Shared 32-bit Rotator + Single Shared Add/Sub
    // -------------------------------------------------------------------------
    wire [5:0]  eff_cnt  = (bit_cnt == 5'd0) ? 6'd32 : {1'b0, bit_cnt};
    wire [12:0] pin_sync_shf = pin_sync >> cfg_in_base;
    wire [31:0] status_word  = {16'd0, 4'd0, stk_udf, stk_ovf, flag_tmo, alu_c, alu_z,
                                rx_fifo_full, tx_fifo_empty, isr_full, osr_empty, btu_eop, btu_rxerr, crc_ok};

    // Shared ALU + JMP X--/Y-- operands
    wire        jmp_dec_x  = (op == `OP_JMP) && (jmp_cond == 5'd`JMP_COND_X_DEC_NZ);
    wire        jmp_dec_y  = (op == `OP_JMP) && (jmp_cond == 5'd`JMP_COND_Y_DEC_NZ);
    wire        use_reg_y  = (op == `OP_JMP) ? jmp_dec_y : alu_dst;
    wire [31:0] alu_op_a   = use_reg_y ? reg_y : reg_x;
    wire [31:0] alu_op_b   = (op == `OP_JMP) ? 32'd1 :
                             alu_bsel ? (alu_dst ? reg_x : reg_y) : {19'd0, alu_b};
    wire        alu_is_sub = (op == `OP_JMP) || (alu_op == 4'd`ALU_AOP_SUB) || (alu_op == 4'd`ALU_AOP_CMP);
    wire [32:0] alu_addsub = {1'b0, alu_op_a} + {1'b0, (alu_is_sub ? ~alu_op_b : alu_op_b)} + {32'd0, alu_is_sub};

    // Unified bit-count mask for OUT / IN / ALU shift
    wire [5:0]  mask_len = (op == `OP_ALU) ? {1'b0, alu_op_b[4:0]} : eff_cnt;
    reg  [31:0] cnt_mask;
    integer     mk;
    always @(*) begin
        for (mk = 0; mk < 32; mk = mk + 1)
            cnt_mask[mk] = (mk[5:0] < mask_len);
    end
    wire [31:0] cnt_mask_hi = bitrev32(cnt_mask);

    reg [31:0] in_raw;
    always @(*) begin
        case (sub3)
            3'd`IN_SRC_PINS:   in_raw = {19'd0, pin_sync_shf};
            3'd`IN_SRC_X:      in_raw = reg_x;
            3'd`IN_SRC_Y:      in_raw = reg_y;
            3'd`IN_SRC_NULL:   in_raw = 32'd0;
            3'd`IN_SRC_OSR:    in_raw = reg_osr;
            3'd`IN_SRC_CRC:    in_raw = crc_value;
            3'd`IN_SRC_RXSTAT: in_raw = status_word;
            default:           in_raw = 32'd0;
        endcase
    end
    wire [31:0] in_bits = in_raw & cnt_mask;

    // Single shared 32-bit Barrel Right Rotator (left via zero-gate bitrev32)
    wire        rot_is_left = (op == `OP_OUT) ? !cfg_out_right :
                              (op == `OP_IN)  ? !cfg_in_right  :
                                                (alu_op == 4'd`ALU_AOP_SHL);
    wire [31:0] rot_in_raw  = (op == `OP_OUT) ? reg_osr :
                              (op == `OP_IN)  ? (cfg_in_right ? ((reg_isr & ~cnt_mask) | in_bits) : reg_isr) :
                                                alu_op_a;
    wire [4:0]  shf_amt     = (op == `OP_ALU) ? alu_op_b[4:0] : eff_cnt[4:0];

    wire [31:0] rot_pre = rot_is_left ? bitrev32(rot_in_raw) : rot_in_raw;
    wire [31:0] rot_r0  = shf_amt[0] ? {rot_pre[0],    rot_pre[31:1]} : rot_pre;
    wire [31:0] rot_r1  = shf_amt[1] ? {rot_r0[1:0],   rot_r0[31:2]}  : rot_r0;
    wire [31:0] rot_r2  = shf_amt[2] ? {rot_r1[3:0],   rot_r1[31:4]}  : rot_r1;
    wire [31:0] rot_r3  = shf_amt[3] ? {rot_r2[7:0],   rot_r2[31:8]}  : rot_r2;
    wire [31:0] rot_r4  = shf_amt[4] ? {rot_r3[15:0],  rot_r3[31:16]} : rot_r3;
    wire [31:0] rot_out = rot_is_left ? bitrev32(rot_r4) : rot_r4;

    wire [31:0] out_val = (cfg_out_right ? reg_osr : rot_out) & cnt_mask;
    wire [31:0] osr_shf = rot_out & ~(cfg_out_right ? cnt_mask_hi : cnt_mask);
    wire [31:0] isr_shf = cfg_in_right ? rot_out : ((rot_out & ~cnt_mask) | in_bits);

    // MOV source & modifier
    wire [2:0] mov_mop = sram_dout[15:13];
    wire [2:0] mov_src = sram_dout[12:10];
    reg [31:0] mov_raw, mov_val;
    always @(*) begin
        case (mov_src)
            3'd`MOV_REG_X:      mov_raw = reg_x;
            3'd`MOV_REG_Y:      mov_raw = reg_y;
            3'd`MOV_REG_OSR:    mov_raw = reg_osr;
            3'd`MOV_REG_ISR:    mov_raw = reg_isr;
            3'd`MOV_REG_PINS:   mov_raw = {19'd0, pin_sync_shf};
            3'd`MOV_REG_TIMER:  mov_raw = {16'd0, reg_timer};
            3'd`MOV_REG_STATUS: mov_raw = status_word;
            default:            mov_raw = 32'd0;
        endcase
        case (mov_mop)
            3'd`MOV_MOP_INV:    mov_val = ~mov_raw;
            3'd`MOV_MOP_BITREV: mov_val = bitrev32(mov_raw);
            default:            mov_val = mov_raw;
        endcase
    end

    // ALU result mux
    reg [32:0] alu_res;
    always @(*) begin
        alu_res = 33'd0;
        case (alu_op)
            4'd`ALU_AOP_ADD: alu_res = alu_addsub;
            4'd`ALU_AOP_SUB: alu_res = {~alu_addsub[32], alu_addsub[31:0]};
            4'd`ALU_AOP_AND: alu_res = {1'b0, alu_op_a & alu_op_b};
            4'd`ALU_AOP_OR:  alu_res = {1'b0, alu_op_a | alu_op_b};
            4'd`ALU_AOP_XOR: alu_res = {1'b0, alu_op_a ^ alu_op_b};
            4'd`ALU_AOP_SHL: alu_res = {1'b0, rot_out & ~cnt_mask};
            4'd`ALU_AOP_SHR: alu_res = {1'b0, rot_out & ~cnt_mask_hi};
            4'd`ALU_AOP_CMP: alu_res = {~alu_addsub[32], alu_addsub[31:0]};
            default:         alu_res = 33'd0;
        endcase
    end

    // FIFO & external command pulses
    assign lane_fifo_push = instr_retire && (op == `OP_FIFO) &&
                            ((sub3 == 3'd`FIFO_KIND_PUSH_NB) ||
                             (sub3 == 3'd`FIFO_KIND_PUSH_BLK) ||
                             ((sub3 == 3'd`FIFO_KIND_PUSH_IF_FULL) && isr_full));
    assign lane_fifo_pull = instr_retire && (op == `OP_FIFO) &&
                            ((sub3 == 3'd`FIFO_KIND_PULL_NB) ||
                             (sub3 == 3'd`FIFO_KIND_PULL_BLK) ||
                             ((sub3 == 3'd`FIFO_KIND_PULL_IF_EMPTY) && osr_empty));

    assign xlane_irq_set_en = instr_retire && (op == `OP_XLANE) && (sub3 == 3'd`XLANE_KIND_IRQ_SET);
    assign xlane_irq_clr_en = instr_retire && (op == `OP_XLANE) && (sub3 == 3'd`XLANE_KIND_IRQ_CLR);
    assign xlane_irq_idx    = instr_xl_idx;
    assign xlane_sync_req   = exec_phase   && (op == `OP_XLANE) && (sub3 == 3'd`XLANE_KIND_SYNC);
    assign xlane_sync_idx   = instr_xl_idx;

    assign crc_cmd_en    = instr_retire && (op == `OP_CRC);
    assign crc_cmd_sub   = sub3;
    assign crc_feed_data = reg_osr;

    assign txb_req     = exec_phase && (op == `OP_TXB);
    assign txb_src     = sub3;
    assign txb_mods    = mods;
    assign txb_osr_bit = cfg_out_right ? reg_osr[0] : reg_osr[31];

    assign rxb_req     = exec_phase && (op == `OP_RXB);
    assign rxb_mods    = mods;

    assign btu_ctl_en     = instr_retire && (op == `OP_SYS) && (sub3 == 3'd`SYS_SUB_BTU_CTL);
    assign btu_ctl_act    = mods;
    assign fault_fire     = instr_retire && (op == `OP_SYS) && (sub3 == 3'd`SYS_SUB_FAULT);
    assign trace_mark     = instr_retire && (op == `OP_SYS) && (sub3 == 3'd`SYS_SUB_TRACE_MARK);
    assign trace_mark_val = mods;

    // Side-set + single shared 14-bit pin write mask/shifter (SET / OUT / MOV)
    wire        ss_do   = exec_phase && first_cyc && (cfg_ss_cnt != 3'd0) && (!cfg_ss_opt || ss[3]);
    wire [3:0]  ss_bits = cfg_ss_opt ? {1'b0, ss[2:0]} : ss;
    wire [13:0] ss_mask = pin_mask14(cfg_ss_base, {1'b0, cfg_ss_cnt});
    wire [13:0] ss_shf  = ({10'd0, ss_bits} << cfg_ss_base) & ss_mask;
    wire [13:0] lane_out_post_ss = ss_do ? ((lane_out & ~ss_mask) | ss_shf) : lane_out;

    wire [3:0]  wr_base = (op == `OP_SET) ? cfg_set_base : cfg_out_base;
    wire [3:0]  wr_cnt  = (op == `OP_SET) ? cfg_set_cnt  : cfg_out_cnt;
    wire [13:0] wr_raw  = (op == `OP_SET) ? imm16[13:0]  :
                          (op == `OP_OUT) ? out_val[13:0] : mov_val[13:0];
    wire [13:0] wr_mask = pin_mask14(wr_base, wr_cnt);
    wire [13:0] wr_shf  = (wr_raw << wr_base) & wr_mask;

    // -------------------------------------------------------------------------
    // 7. Sequential State Update
    // -------------------------------------------------------------------------
    wire [6:0] osr_cnt_add = {1'b0, osr_cnt} + {1'b0, eff_cnt};
    wire [6:0] isr_cnt_add = {1'b0, isr_cnt} + {1'b0, eff_cnt};

    always @(posedge clk) begin
        if (!rst_n) begin
            primed        <= 1'b0;
            dbg_pc        <= 9'd0;
            rep_cnt       <= 5'd0;
            saved_next_pc <= 9'd0;
            first_cyc     <= 1'b1;
            halted_by_sys <= 1'b0;
            lane_out      <= 14'd0;
            lane_oe       <= 14'd0;
            reg_x         <= 32'd0;
            reg_y         <= 32'd0;
            reg_osr       <= 32'd0;
            reg_isr       <= 32'd0;
            osr_cnt       <= 6'd32;
            isr_cnt       <= 6'd0;
            reg_timer     <= 16'd0;
            reg_flags     <= 8'd0;
            alu_z         <= 1'b0;
            alu_c         <= 1'b0;
            flag_tmo      <= 1'b0;
            ret_sp        <= 3'd0;
            ret_stk0 <= 9'd0; ret_stk1 <= 9'd0; ret_stk2 <= 9'd0; ret_stk3 <= 9'd0;
            stk_ovf       <= 1'b0;
            stk_udf       <= 1'b0;
        end else if (ctrl_clear) begin
            primed        <= 1'b0;
            dbg_pc        <= cfg_entry_pc;
            rep_cnt       <= 5'd0;
            saved_next_pc <= cfg_entry_pc;
            first_cyc     <= 1'b1;
            halted_by_sys <= 1'b0;
            lane_out      <= 14'd0;
            lane_oe       <= 14'd0;
            osr_cnt       <= 6'd32;
            isr_cnt       <= 6'd0;
            reg_timer     <= 16'd0;
            reg_flags     <= 8'd0;
            flag_tmo      <= 1'b0;
            ret_sp        <= 3'd0;
            ret_stk0 <= 9'd0; ret_stk1 <= 9'd0; ret_stk2 <= 9'd0; ret_stk3 <= 9'd0;
            stk_ovf       <= 1'b0;
            stk_udf       <= 1'b0;
        end else if (active_tick) begin
            if (reg_timer != 16'd0)
                reg_timer <= reg_timer - 16'd1;

            if (!primed) begin
                primed    <= 1'b1;
                first_cyc <= 1'b1;
            end else if (hold_phase) begin
                rep_cnt <= rep_cnt - 5'd1;
                if (rep_cnt == 5'd1) begin
                    dbg_pc    <= saved_next_pc;
                    first_cyc <= 1'b1;
                end
            end else begin
                if (ss_do) begin
                    lane_out <= lane_out_post_ss;
                end

                if (instr_stall) begin
                    first_cyc <= 1'b0;
                end else begin
                    if (rep != 5'd0) begin
                        rep_cnt       <= rep;
                        saved_next_pc <= next_pc_comb;
                        first_cyc     <= 1'b0;
                    end else begin
                        dbg_pc    <= next_pc_comb;
                        first_cyc <= 1'b1;
                    end

                    case (op)
                        `OP_JMP: begin
                            if (jmp_dec_x && !reg_x_zero)
                                reg_x <= alu_addsub[31:0];
                            if (jmp_dec_y && !reg_y_zero)
                                reg_y <= alu_addsub[31:0];
                        end

                        `OP_WAIT: begin
                            flag_tmo <= wait_timed_out;
                        end

                        `OP_SET: begin
                            case (sub3)
                                3'd`SET_DST_PINS:    lane_out  <= (lane_out_post_ss & ~wr_mask) | wr_shf;
                                3'd`SET_DST_PINDIRS: lane_oe   <= (lane_oe & ~wr_mask) | wr_shf;
                                3'd`SET_DST_X:       reg_x     <= {16'd0, imm16};
                                3'd`SET_DST_Y:       reg_y     <= {16'd0, imm16};
                                3'd`SET_DST_FLAGS:   reg_flags <= imm16[7:0];
                                3'd`SET_DST_TIMER:   reg_timer <= imm16;
                                3'd`SET_DST_OSR:     begin reg_osr <= {16'd0, imm16}; osr_cnt <= 6'd0; end
                                default: ;
                            endcase
                        end

                        `OP_OUT: begin
                            reg_osr <= osr_shf;
                            osr_cnt <= (osr_cnt_add > 7'd32) ? 6'd32 : osr_cnt_add[5:0];
                            case (sub3)
                                3'd`OUT_DST_PINS:    lane_out <= (lane_out_post_ss & ~wr_mask) | wr_shf;
                                3'd`OUT_DST_X:       reg_x    <= out_val;
                                3'd`OUT_DST_Y:       reg_y    <= out_val;
                                3'd`OUT_DST_PINDIRS: lane_oe  <= (lane_oe & ~wr_mask) | wr_shf;
                                3'd`OUT_DST_ISR:     begin reg_isr <= out_val; isr_cnt <= eff_cnt; end
                                default: ;
                            endcase
                        end

                        `OP_IN: begin
                            reg_isr <= isr_shf;
                            isr_cnt <= (isr_cnt_add > 7'd32) ? 6'd32 : isr_cnt_add[5:0];
                        end

                        `OP_MOV: begin
                            case (sub3)
                                3'd`MOV_REG_X:     reg_x     <= mov_val;
                                3'd`MOV_REG_Y:     reg_y     <= mov_val;
                                3'd`MOV_REG_OSR:   begin reg_osr <= mov_val; osr_cnt <= 6'd0; end
                                3'd`MOV_REG_ISR:   begin reg_isr <= mov_val; isr_cnt <= 6'd0; end
                                3'd`MOV_REG_PINS:  lane_out  <= (lane_out_post_ss & ~wr_mask) | wr_shf;
                                3'd`MOV_REG_TIMER: reg_timer <= mov_val[15:0];
                                default: ;
                            endcase
                        end

                        `OP_ALU: begin
                            alu_z <= (alu_res[31:0] == 32'd0);
                            alu_c <= alu_res[32];
                            if (alu_op != 4'd`ALU_AOP_CMP) begin
                                if (alu_dst) reg_y <= alu_res[31:0];
                                else         reg_x <= alu_res[31:0];
                            end
                        end

                        `OP_FIFO: begin
                            if (lane_fifo_push) begin
                                reg_isr <= 32'd0;
                                isr_cnt <= 6'd0;
                            end
                            if (lane_fifo_pull) begin
                                reg_osr <= tx_fifo_empty ? 32'd0 : tx_fifo_rd_data;
                                osr_cnt <= 6'd0;
                            end
                        end

                        `OP_TXB: begin
                            if (sub3 == 3'd`TXB_SRC_OSR) begin
                                reg_osr <= cfg_out_right ? {1'b0, reg_osr[31:1]} : {reg_osr[30:0], 1'b0};
                                osr_cnt <= (osr_cnt < 6'd32) ? (osr_cnt + 6'd1) : 6'd32;
                            end
                        end

                        `OP_RXB: begin
                            if (sub3 == 3'd`RXB_DST_ISR) begin
                                reg_isr <= cfg_in_right ? {rxb_bit, reg_isr[31:1]} : {reg_isr[30:0], rxb_bit};
                                isr_cnt <= (isr_cnt < 6'd32) ? (isr_cnt + 6'd1) : 6'd32;
                            end
                        end

                        `OP_CALL: begin
                            if (ret_sp < 3'd4) begin
                                case (ret_sp[1:0])
                                    2'd0: ret_stk0 <= pc_plus_1;
                                    2'd1: ret_stk1 <= pc_plus_1;
                                    2'd2: ret_stk2 <= pc_plus_1;
                                    default: ret_stk3 <= pc_plus_1;
                                endcase
                                ret_sp <= ret_sp + 3'd1;
                            end else begin
                                stk_ovf <= 1'b1;
                            end
                        end

                        `OP_RET: begin
                            if (ret_sp != 3'd0)
                                ret_sp <= ret_sp - 3'd1;
                            else
                                stk_udf <= 1'b1;
                        end

                        `OP_SYS: begin
                            if (sub3 == 3'd`SYS_SUB_HALT)
                                halted_by_sys <= 1'b1;
                        end

                        default: ;
                    endcase
                end
            end
        end
    end

    assign dbg_x       = reg_x;
    assign dbg_y       = reg_y;
    assign dbg_flags   = reg_flags;
    assign dbg_stalled = instr_stall;

`ifdef FORMAL
    reg f_past_valid = 1'b0;
    always @(posedge clk) f_past_valid <= 1'b1;

    always @(posedge clk) begin
        // TC1-A: Non-blocking instructions can NEVER stall
        if (rst_n && !ctrl_clear && exec_phase && !is_blocking) begin
            assert (!instr_stall);
        end

        // TC1-E: Zero-bubble SRAM prefetch address matches next PC on exact retire cycle
        if (rst_n && !ctrl_clear && instr_retire && (rep == 5'd0)) begin
            assert (sram_addr == next_pc_comb);
        end
        if (rst_n && !ctrl_clear && hold_phase && (rep_cnt == 5'd1)) begin
            assert (sram_addr == saved_next_pc);
        end

        if (f_past_valid) begin
            // TC1-B: Non-blocking instruction with REP=0 advances PC in exactly 1 cycle
            if ($past(rst_n && !ctrl_clear && exec_phase && !is_blocking && (rep == 5'd0))) begin
                assert (rep_cnt == 5'd0);
                assert (first_cyc == 1'b1);
                assert (dbg_pc == $past(next_pc_comb));
            end

            // TC1-C: Non-blocking instruction with REP>0 loads exact REP hold cycles
            if ($past(rst_n && !ctrl_clear && exec_phase && !is_blocking && (rep != 5'd0))) begin
                assert (rep_cnt == $past(rep));
                assert (saved_next_pc == $past(next_pc_comb));
            end

            // TC1-D: Hold cycles decrement strictly by 1 with zero data-dependent jitter
            if ($past(rst_n && !ctrl_clear && hold_phase)) begin
                assert (rep_cnt == ($past(rep_cnt) - 5'd1));
                if ($past(rep_cnt) == 5'd1) begin
                    assert (dbg_pc == $past(saved_next_pc));
                    assert (first_cyc == 1'b1);
                end
            end
        end
    end
`endif
endmodule
`default_nettype wire

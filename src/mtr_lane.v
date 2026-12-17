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
    wire wait_stall     = !wait_cond_met && !wait_timed_out;

    wire [2:0] instr_xl_idx = sram_dout[15:13];
    reg instr_stall;
    always @(*) begin
        instr_stall = 1'b0;
        if (exec_phase && is_blocking) begin
            case (op)
                `OP_WAIT:  instr_stall = wait_stall;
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

    // Pre-SRAM FF-only arithmetic (ready ~4.5 ns before sram_dout arrives)
    wire        jmp_dec_x  = (op == `OP_JMP) && (jmp_cond == 5'd`JMP_COND_X_DEC_NZ);
    wire        jmp_dec_y  = (op == `OP_JMP) && (jmp_cond == 5'd`JMP_COND_Y_DEC_NZ);
    wire [31:0] reg_x_dec  = reg_x - 32'd1;
    wire [31:0] reg_y_dec  = reg_y - 32'd1;

    wire [32:0] rr_add_xy  = {1'b0, reg_x} + {1'b0, reg_y};
    wire [32:0] rr_sub_xy  = {1'b0, reg_x} - {1'b0, reg_y};
    wire [32:0] rr_sub_yx  = {1'b0, reg_y} - {1'b0, reg_x};
    wire        rr_add_z   = (rr_add_xy[31:0] == 32'd0);
    wire        rr_eq_xy   = (reg_x == reg_y);

    wire [19:0] x_hi_inc   = {1'b0, reg_x[31:13]} + 20'd1;
    wire [19:0] y_hi_inc   = {1'b0, reg_y[31:13]} + 20'd1;
    wire [19:0] x_hi_dec   = {1'b0, reg_x[31:13]} - 20'd1;
    wire [19:0] y_hi_dec   = {1'b0, reg_y[31:13]} - 20'd1;
    wire        x_hi_z     = (reg_x[31:13] == 19'd0);
    wire        y_hi_z     = (reg_y[31:13] == 19'd0);
    wire        x_hi_inc_z = (x_hi_inc[18:0] == 19'd0);
    wire        y_hi_inc_z = (y_hi_inc[18:0] == 19'd0);

    // ALU operands (decoupled from OP_JMP)
    wire [31:0] alu_op_a   = alu_dst ? reg_y : reg_x;
    wire [31:0] alu_op_b   = alu_bsel ? (alu_dst ? reg_x : reg_y) : {19'd0, alu_b};
    wire [12:0] a_lo       = alu_op_a[12:0];

    // Fast 13-bit parallel ADD & SUB (4+4+5 CSA, no alu_is_sub before adder)
    wire [4:0]  ia_0       = {1'b0, a_lo[3:0]}  + {1'b0, alu_b[3:0]};
    wire [4:0]  ia_1_0     = {1'b0, a_lo[7:4]}  + {1'b0, alu_b[7:4]};
    wire [4:0]  ia_1_1     = {1'b0, a_lo[7:4]}  + {1'b0, alu_b[7:4]}  + 5'd1;
    wire [3:0]  ia_s1      = ia_0[4] ? ia_1_1[3:0] : ia_1_0[3:0];
    wire        ia_c1      = ia_0[4] ? ia_1_1[4]   : ia_1_0[4];
    wire [5:0]  ia_2_0     = {1'b0, a_lo[12:8]} + {1'b0, alu_b[12:8]};
    wire [5:0]  ia_2_1     = {1'b0, a_lo[12:8]} + {1'b0, alu_b[12:8]} + 6'd1;
    wire [4:0]  ia_s2      = ia_c1   ? ia_2_1[4:0] : ia_2_0[4:0];
    wire        imm_add_c  = ia_c1   ? ia_2_1[5]   : ia_2_0[5];
    wire [12:0] imm_add_s  = {ia_s2, ia_s1, ia_0[3:0]};

    wire [19:0] a_hi_0     = alu_dst ? {1'b0, reg_y[31:13]} : {1'b0, reg_x[31:13]};
    wire [19:0] a_hi_inc   = alu_dst ? y_hi_inc : x_hi_inc;
    wire [19:0] a_hi_dec   = alu_dst ? y_hi_dec : x_hi_dec;
    wire [19:0] imm_add_hi = imm_add_c ? a_hi_inc : a_hi_0;
    wire        imm_add_z  = (imm_add_s == 13'd0) &&
                             (imm_add_c ? (alu_dst ? y_hi_inc_z : x_hi_inc_z) :
                                          (alu_dst ? y_hi_z     : x_hi_z));

    wire [4:0]  is_0       = {1'b0, a_lo[3:0]}  + {1'b0, ~alu_b[3:0]}  + 5'd1;
    wire [4:0]  is_1_0     = {1'b0, a_lo[7:4]}  + {1'b0, ~alu_b[7:4]};
    wire [4:0]  is_1_1     = {1'b0, a_lo[7:4]}  + {1'b0, ~alu_b[7:4]}  + 5'd1;
    wire [3:0]  is_d1      = is_0[4] ? is_1_1[3:0] : is_1_0[3:0];
    wire        is_c1      = is_0[4] ? is_1_1[4]   : is_1_0[4];
    wire [5:0]  is_2_0     = {1'b0, a_lo[12:8]} + {1'b0, ~alu_b[12:8]};
    wire [5:0]  is_2_1     = {1'b0, a_lo[12:8]} + {1'b0, ~alu_b[12:8]} + 6'd1;
    wire [4:0]  is_d2      = is_c1   ? is_2_1[4:0] : is_2_0[4:0];
    wire        imm_sub_bw = ~(is_c1 ? is_2_1[5]   : is_2_0[5]);
    wire [12:0] imm_sub_d  = {is_d2, is_d1, is_0[3:0]};
    wire [19:0] imm_sub_hi = imm_sub_bw ? a_hi_dec : a_hi_0;

    wire [32:0] alu_add_res = alu_bsel ? rr_add_xy : {imm_add_hi, imm_add_s};
    wire [32:0] alu_sub_res = alu_bsel ? (alu_dst ? rr_sub_yx : rr_sub_xy) : {imm_sub_hi, imm_sub_d};
    wire        alu_eq_z    = alu_bsel ? rr_eq_xy : ((a_lo == alu_b) && (alu_dst ? y_hi_z : x_hi_z));

    // Dedicated bit_cnt mask for OUT / IN (decoupled from OP_ALU / alu_op_b)
    reg  [31:0] cnt_mask_bc;
    integer     mk;
    always @(*) begin
        for (mk = 0; mk < 32; mk = mk + 1)
            cnt_mask_bc[mk] = (mk[5:0] < eff_cnt);
    end
    wire [31:0] cnt_mask_bc_hi = bitrev32(cnt_mask_bc);

    // Dedicated ALU shift mask & rotator (decoupled from OUT / IN)
    reg  [31:0] cnt_mask_alu;
    integer     amk;
    always @(*) begin
        for (amk = 0; amk < 32; amk = amk + 1)
            cnt_mask_alu[amk] = (amk[4:0] < alu_op_b[4:0]);
    end
    wire [31:0] cnt_mask_alu_hi = bitrev32(cnt_mask_alu);
    wire        alu_shf_left    = (alu_op == 4'd`ALU_AOP_SHL);
    wire [4:0]  alu_shf_amt     = alu_op_b[4:0];
    wire [31:0] alu_rot_pre     = alu_shf_left ? bitrev32(alu_op_a) : alu_op_a;
    wire [31:0] alu_rot_r0      = alu_shf_amt[0] ? {alu_rot_pre[0],   alu_rot_pre[31:1]} : alu_rot_pre;
    wire [31:0] alu_rot_r1      = alu_shf_amt[1] ? {alu_rot_r0[1:0],  alu_rot_r0[31:2]}  : alu_rot_r0;
    wire [31:0] alu_rot_r2      = alu_shf_amt[2] ? {alu_rot_r1[3:0],  alu_rot_r1[31:4]}  : alu_rot_r1;
    wire [31:0] alu_rot_r3      = alu_shf_amt[3] ? {alu_rot_r2[7:0],  alu_rot_r2[31:8]}  : alu_rot_r2;
    wire [31:0] alu_rot_r4      = alu_shf_amt[4] ? {alu_rot_r3[15:0], alu_rot_r3[31:16]} : alu_rot_r3;
    wire [31:0] alu_rot_out     = alu_shf_left ? bitrev32(alu_rot_r4) : alu_rot_r4;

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

    // OUT/IN Barrel Rotator driven directly by bit_cnt (no cnt_mask in front of rotator!)
    wire        io_rot_is_left = (op == `OP_OUT) ? !cfg_out_right : !cfg_in_right;
    wire [31:0] io_rot_in      = (op == `OP_OUT) ? reg_osr : reg_isr;
    wire [31:0] io_rot_pre     = io_rot_is_left ? bitrev32(io_rot_in) : io_rot_in;
    wire [31:0] io_rot_r0      = bit_cnt[0] ? {io_rot_pre[0],   io_rot_pre[31:1]} : io_rot_pre;
    wire [31:0] io_rot_r1      = bit_cnt[1] ? {io_rot_r0[1:0],  io_rot_r0[31:2]}  : io_rot_r0;
    wire [31:0] io_rot_r2      = bit_cnt[2] ? {io_rot_r1[3:0],  io_rot_r1[31:4]}  : io_rot_r1;
    wire [31:0] io_rot_r3      = bit_cnt[3] ? {io_rot_r2[7:0],  io_rot_r2[31:8]}  : io_rot_r2;
    wire [31:0] io_rot_r4      = bit_cnt[4] ? {io_rot_r3[15:0], io_rot_r3[31:16]} : io_rot_r3;
    wire [31:0] io_rot_out     = io_rot_is_left ? bitrev32(io_rot_r4) : io_rot_r4;

    // Parallel right-rotator for OP_IN (cfg_in_right==1) so cnt_mask stays out of series
    wire [31:0] in_r0 = bit_cnt[0] ? {in_raw[0],   in_raw[31:1]} : in_raw;
    wire [31:0] in_r1 = bit_cnt[1] ? {in_r0[1:0],  in_r0[31:2]}  : in_r0;
    wire [31:0] in_r2 = bit_cnt[2] ? {in_r1[3:0],  in_r1[31:4]}  : in_r1;
    wire [31:0] in_r3 = bit_cnt[3] ? {in_r2[7:0],  in_r2[31:8]}  : in_r2;
    wire [31:0] in_r4 = bit_cnt[4] ? {in_r3[15:0], in_r3[31:16]} : in_r3;

    wire [31:0] out_val = (cfg_out_right ? reg_osr : io_rot_out) & cnt_mask_bc;
    wire [31:0] osr_shf = io_rot_out & ~(cfg_out_right ? cnt_mask_bc_hi : cnt_mask_bc);
    wire [31:0] isr_shf = cfg_in_right ? ((io_rot_out & ~cnt_mask_bc_hi) | (in_r4 & cnt_mask_bc_hi))
                                       : ((io_rot_out & ~cnt_mask_bc)    | (in_raw & cnt_mask_bc));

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
            4'd`ALU_AOP_ADD: alu_res = alu_add_res;
            4'd`ALU_AOP_SUB: alu_res = alu_sub_res;
            4'd`ALU_AOP_AND: alu_res = {1'b0, alu_op_a & alu_op_b};
            4'd`ALU_AOP_OR:  alu_res = {1'b0, alu_op_a | alu_op_b};
            4'd`ALU_AOP_XOR: alu_res = {1'b0, alu_op_a ^ alu_op_b};
            4'd`ALU_AOP_SHL: alu_res = {1'b0, alu_rot_out & ~cnt_mask_alu};
            4'd`ALU_AOP_SHR: alu_res = {1'b0, alu_rot_out & ~cnt_mask_alu_hi};
            4'd`ALU_AOP_CMP: alu_res = alu_sub_res;
            default:         alu_res = 33'd0;
        endcase
    end

    // Parallel ALU zero-flag computation (decoupled from alu_res mux & rotator)
    reg alu_z_next;
    always @(*) begin
        case (alu_op)
            4'd`ALU_AOP_ADD: alu_z_next = alu_bsel ? rr_add_z : imm_add_z;
            4'd`ALU_AOP_SUB,
            4'd`ALU_AOP_CMP,
            4'd`ALU_AOP_XOR: alu_z_next = alu_eq_z;
            4'd`ALU_AOP_AND: alu_z_next = ((alu_op_a & alu_op_b) == 32'd0);
            4'd`ALU_AOP_OR:  alu_z_next = ((alu_op_a | alu_op_b) == 32'd0);
            4'd`ALU_AOP_SHL: alu_z_next = ((alu_op_a & ~cnt_mask_alu_hi) == 32'd0);
            4'd`ALU_AOP_SHR: alu_z_next = ((alu_op_a & ~cnt_mask_alu) == 32'd0);
            default:         alu_z_next = 1'b1;
        endcase
    end

    // FIFO & external command pulses (decoupled from unrelated OP_WAIT stall cone)
    assign lane_fifo_push = exec_phase && (op == `OP_FIFO) &&
                            ((sub3 == 3'd`FIFO_KIND_PUSH_NB) ||
                             ((sub3 == 3'd`FIFO_KIND_PUSH_BLK) && !rx_fifo_full) ||
                             ((sub3 == 3'd`FIFO_KIND_PUSH_IF_FULL) && isr_full));
    assign lane_fifo_pull = exec_phase && (op == `OP_FIFO) &&
                            ((sub3 == 3'd`FIFO_KIND_PULL_NB) ||
                             ((sub3 == 3'd`FIFO_KIND_PULL_BLK) && !tx_fifo_empty) ||
                             ((sub3 == 3'd`FIFO_KIND_PULL_IF_EMPTY) && osr_empty));

    assign xlane_irq_set_en = exec_phase && (op == `OP_XLANE) && (sub3 == 3'd`XLANE_KIND_IRQ_SET);
    assign xlane_irq_clr_en = exec_phase && (op == `OP_XLANE) && (sub3 == 3'd`XLANE_KIND_IRQ_CLR);
    assign xlane_irq_idx    = instr_xl_idx;
    assign xlane_sync_req   = exec_phase && (op == `OP_XLANE) && (sub3 == 3'd`XLANE_KIND_SYNC);
    assign xlane_sync_idx   = instr_xl_idx;

    assign crc_cmd_en    = exec_phase && (op == `OP_CRC);
    assign crc_cmd_sub   = sub3;
    assign crc_feed_data = reg_osr;

    assign txb_req     = exec_phase && (op == `OP_TXB);
    assign txb_src     = sub3;
    assign txb_mods    = mods;
    assign txb_osr_bit = cfg_out_right ? reg_osr[0] : reg_osr[31];

    assign rxb_req     = exec_phase && (op == `OP_RXB);
    assign rxb_mods    = mods;

    assign btu_ctl_en     = exec_phase && (op == `OP_SYS) && (sub3 == 3'd`SYS_SUB_BTU_CTL);
    assign btu_ctl_act    = mods;
    assign fault_fire     = exec_phase && (op == `OP_SYS) && (sub3 == 3'd`SYS_SUB_FAULT);
    assign trace_mark     = exec_phase && (op == `OP_SYS) && (sub3 == 3'd`SYS_SUB_TRACE_MARK);
    assign trace_mark_val = mods;

    // Side-set + single shared 14-bit pin write mask/shifter (SET / OUT / MOV)
    wire        ss_do   = exec_phase && first_cyc && (cfg_ss_cnt != 3'd0) && (!cfg_ss_opt || ss[3]);
    wire [3:0]  ss_bits = cfg_ss_opt ? {1'b0, ss[2:0]} : ss;
    wire [13:0] ss_mask = pin_mask14(cfg_ss_base, {1'b0, cfg_ss_cnt});
    wire [13:0] ss_shf  = ({10'd0, ss_bits} << cfg_ss_base) & ss_mask;
    wire [13:0] lane_out_post_ss = ss_do ? ((lane_out & ~ss_mask) | ss_shf) : lane_out;

    // Pre-SRAM CSR pin masks & pre-rotated OSR (cuts 4-stage << cfg_out_base + pin_mask14 off OP_OUT)
    wire [13:0] set_mask14 = pin_mask14(cfg_set_base, cfg_set_cnt);
    wire [13:0] out_mask14 = pin_mask14(cfg_out_base, cfg_out_cnt);
    wire [13:0] set_shf14  = (imm16[13:0] << cfg_set_base) & set_mask14;
    wire [13:0] mov_shf14  = (mov_val[13:0] << cfg_out_base) & out_mask14;

    wire [13:0] osr_shl_base = reg_osr[13:0] << cfg_out_base;
    wire [31:0] osr_pb3 = cfg_out_base[3] ? {reg_osr[23:0], reg_osr[31:24]} : reg_osr;
    wire [31:0] osr_pb2 = cfg_out_base[2] ? {osr_pb3[27:0], osr_pb3[31:28]} : osr_pb3;
    wire [31:0] osr_pb1 = cfg_out_base[1] ? {osr_pb2[29:0], osr_pb2[31:30]} : osr_pb2;
    wire [31:0] osr_pb0 = cfg_out_base[0] ? {osr_pb1[30:0], osr_pb1[31]}    : osr_pb1;

    wire [31:0] out_rl4 = bit_cnt[4] ? {osr_pb0[15:0], osr_pb0[31:16]} : osr_pb0;
    wire [31:0] out_rl3 = bit_cnt[3] ? {out_rl4[23:0], out_rl4[31:24]} : out_rl4;
    wire [31:0] out_rl2 = bit_cnt[2] ? {out_rl3[27:0], out_rl3[31:28]} : out_rl3;
    wire [31:0] out_rl1 = bit_cnt[1] ? {out_rl2[29:0], out_rl2[31:30]} : out_rl2;
    wire [13:0] out_rl0 = bit_cnt[0] ? {out_rl1[12:0], out_rl1[31]}    : out_rl1[13:0];

    reg  [13:0] out_pin_mask_shf;
    integer     pmk;
    always @(*) begin
        for (pmk = 0; pmk < 14; pmk = pmk + 1) begin
            if (pmk[5:0] >= {2'd0, cfg_out_base})
                out_pin_mask_shf[pmk] = ((pmk[5:0] - {2'd0, cfg_out_base}) < eff_cnt);
            else
                out_pin_mask_shf[pmk] = 1'b0;
        end
    end
    wire [13:0] out_shf14 = (cfg_out_right ? osr_shl_base : out_rl0) & out_pin_mask_shf & out_mask14;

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
                end

                case (op)
                        `OP_JMP: begin
                            if (jmp_dec_x && !reg_x_zero)
                                reg_x <= reg_x_dec;
                            if (jmp_dec_y && !reg_y_zero)
                                reg_y <= reg_y_dec;
                        end

                        `OP_WAIT: begin
                            if (!wait_stall)
                                flag_tmo <= wait_timed_out;
                        end

                        `OP_SET: begin
                            case (sub3)
                                3'd`SET_DST_PINS:    lane_out  <= (lane_out_post_ss & ~set_mask14) | set_shf14;
                                3'd`SET_DST_PINDIRS: lane_oe   <= (lane_oe & ~set_mask14) | set_shf14;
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
                                3'd`OUT_DST_PINS:    lane_out <= (lane_out_post_ss & ~out_mask14) | out_shf14;
                                3'd`OUT_DST_X:       reg_x    <= out_val;
                                3'd`OUT_DST_Y:       reg_y    <= out_val;
                                3'd`OUT_DST_PINDIRS: lane_oe  <= (lane_oe & ~out_mask14) | out_shf14;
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
                                3'd`MOV_REG_PINS:  lane_out  <= (lane_out_post_ss & ~out_mask14) | mov_shf14;
                                3'd`MOV_REG_TIMER: reg_timer <= mov_val[15:0];
                                default: ;
                            endcase
                        end

                        `OP_ALU: begin
                            alu_z <= alu_z_next;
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
                            if (txb_ready && (sub3 == 3'd`TXB_SRC_OSR)) begin
                                reg_osr <= cfg_out_right ? {1'b0, reg_osr[31:1]} : {reg_osr[30:0], 1'b0};
                                osr_cnt <= (osr_cnt < 6'd32) ? (osr_cnt + 6'd1) : 6'd32;
                            end
                        end

                        `OP_RXB: begin
                            if (rxb_valid && (sub3 == 3'd`RXB_DST_ISR)) begin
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

`timescale 1ns/1ps
`default_nettype none
`include "mtr_isa_defs.vh"

// METRONOME-FI CEX-Driven Semantic Regression Suite (Strict Oracles)
// Closes uncovered RTL clusters identified across 4-seed Yosys mutation + PDR triage:
//   1. Host SPI: MISO status_byte, mid-byte CS abort, mid-SPI reset, cycle_cnt
//   2. Dual-lane MSB-first OUT barrel rotators (osr_pb3..0, out_rl4..0, pin_mask14),
//      side-set (opt=0/1), MOV PINS (mov_shf14), MOV X,PINS (pin_sync_shf)
//   3. Dual-lane 32-bit ALU (rr_add_xy, rr_sub_yx, x_hi_z, imm_add_z, alu_rot_r0, reg_x_dec,
//      reg_timer), ALU Z/C & OSR_E branch checks, 4-slot FIFOs, 4-deep high-PC stack, CRC, XLANE SYNC
//   4. Dual-lane BTU: safe_period clamp, diff_en dp/dm mux (L0 & L1), pol/k_dm,
//      fractional Bresenham (tick_frac/tx_next_per/rx_frac_acc), NRZI RX resync, Manchester RX
//   5. TAPE: pattern/mask trigger, prev_pins edge, TRACE_MARK trigger, ptr & SRAM record check
module tb_cex_regression;
    logic clk = 1'b0;
    always #8.333 clk = ~clk;

    logic [7:0] ui_in, uo_out, uio_in, uio_out, uio_oe;
    logic       ena, rst_n;
    logic [7:0] ext_pull_en, ext_drv_en, ext_drv_val;
    logic [4:0] ext_in_pins;

    always @(*) begin
        for (int g = 0; g < 8; g++) begin
            if (uio_oe[g])           uio_in[g] = uio_out[g];
            else if (ext_drv_en[g])  uio_in[g] = ext_drv_val[g];
            else if (ext_pull_en[g]) uio_in[g] = 1'b1;
            else                     uio_in[g] = 1'b0;
        end
    end

    tt_um_umeshchess_metronome dut (
        .ui_in  ({ext_in_pins, ui_in[2:0]}),
        .uo_out (uo_out),
        .uio_in (uio_in),
        .uio_out(uio_out),
        .uio_oe (uio_oe),
        .ena    (ena),
        .clk    (clk),
        .rst_n  (rst_n)
    );

    // -------------------------------------------------------------------------
    // Instruction & Reference Helpers
    // -------------------------------------------------------------------------
    function automatic logic [31:0] mk_pincfg(
        input logic [3:0] ob, oc, sb, sc, ib, ssb,
        input logic [2:0] ssc, input logic ssopt, oright, iright
    );
        return {2'd0, iright, oright, ssopt, ssc, ssb, ib, sc, sb, oc, ob};
    endfunction

    function automatic logic [13:0] ref_pin_mask14(input logic [3:0] base, input logic [3:0] cnt);
        logic [13:0] m = 14'd0;
        int end_b = int'(base) + int'(cnt);
        for (int k = 0; k < 14; k++)
            if (k >= int'(base) && k < end_b) m[k] = 1'b1;
        return m;
    endfunction

    function automatic logic [31:0] ins_set(input logic [2:0] dst, input logic [15:0] imm, input logic [3:0] ss = 4'd0, input logic [4:0] rep = 5'd0);
        return {`OP_SET, rep, ss, dst, imm};
    endfunction
    function automatic logic [31:0] ins_out(input logic [2:0] dst, input logic [4:0] bc, input logic [3:0] ss = 4'd0, input logic [4:0] rep = 5'd0);
        return {`OP_OUT, rep, ss, dst, bc, 11'd0};
    endfunction
    function automatic logic [31:0] ins_in(input logic [2:0] src, input logic [4:0] bc, input logic [3:0] ss = 4'd0);
        return {`OP_IN, 5'd0, ss, src, bc, 11'd0};
    endfunction
    function automatic logic [31:0] ins_mov(input logic [2:0] dst, input logic [2:0] mop, input logic [2:0] src, input logic [3:0] ss = 4'd0);
        return {`OP_MOV, 5'd0, ss, dst, mop, src, 10'd0};
    endfunction
    function automatic logic [31:0] ins_alu(input logic [3:0] aop, input logic dst, input logic bsel, input logic [12:0] b, input logic [3:0] ss = 4'd0);
        return {`OP_ALU, 5'd0, ss, aop, dst, bsel, b};
    endfunction
    function automatic logic [31:0] ins_fifo(input logic [2:0] kind, input logic [3:0] ss = 4'd0);
        return {`OP_FIFO, 5'd0, ss, kind, 16'd0};
    endfunction
    function automatic logic [31:0] ins_jmp(input logic [4:0] cond, input logic [4:0] sel, input logic [8:0] tgt);
        return {`OP_JMP, 5'd0, 4'd0, cond, sel, tgt};
    endfunction
    function automatic logic [31:0] ins_wait(input logic pol, input logic [2:0] src, input logic [4:0] idx, input logic tmo = 1'b0);
        return {`OP_WAIT, 5'd0, 4'd0, pol, src, idx, tmo, 9'd0};
    endfunction
    function automatic logic [31:0] ins_call(input logic [8:0] tgt);
        return {`OP_CALL, 5'd0, 4'd0, 10'd0, tgt};
    endfunction
    function automatic logic [31:0] ins_ret();
        return {`OP_RET, 5'd0, 4'd0, 19'd0};
    endfunction
    function automatic logic [31:0] ins_crc(input logic [2:0] sub);
        return {`OP_CRC, 5'd0, 4'd0, sub, 16'd0};
    endfunction
    function automatic logic [31:0] ins_txb(input logic [2:0] src, input logic [3:0] mods, input logic [4:0] rep = 5'd0);
        return {`OP_TXB, rep, 4'd0, src, mods, 12'd0};
    endfunction
    function automatic logic [31:0] ins_rxb(input logic [2:0] dst, input logic [3:0] mods, input logic [4:0] rep = 5'd0);
        return {`OP_RXB, rep, 4'd0, dst, mods, 12'd0};
    endfunction
    function automatic logic [31:0] ins_xlane(input logic [2:0] kind, input logic [2:0] idx);
        return {`OP_XLANE, 5'd0, 4'd0, kind, idx, 13'd0};
    endfunction
    function automatic logic [31:0] ins_sys(input logic [2:0] sub, input logic [3:0] mods = 4'd0, input logic [3:0] ss = 4'd0);
        return {`OP_SYS, 5'd0, ss, sub, mods, 12'd0};
    endfunction
    function automatic logic [31:0] ins_nop(input logic [3:0] ss = 4'd0, input logic [4:0] rep = 5'd0);
        return {`OP_NOP, rep, ss, 19'd0};
    endfunction

    // -------------------------------------------------------------------------
    // Host SPI Tasks
    // -------------------------------------------------------------------------
    task automatic spi_xfer(input logic [7:0] tx, output logic [7:0] rx);
        rx = 8'h00;
        for (int b = 7; b >= 0; b--) begin
            ui_in[2] = tx[b];
            repeat (6) @(posedge clk);
            ui_in[1] = 1'b1;
            rx[b]    = uo_out[0];
            repeat (6) @(posedge clk);
            ui_in[1] = 1'b0;
        end
    endtask

    task automatic wr32(input logic [15:0] addr, input logic [31:0] data);
        logic [7:0] d;
        ui_in[1] = 1'b0; ui_in[0] = 1'b0;
        repeat (4) @(posedge clk);
        spi_xfer(8'h80, d);
        spi_xfer(addr[15:8], d); spi_xfer(addr[7:0], d);
        spi_xfer(data[31:24], d); spi_xfer(data[23:16], d);
        spi_xfer(data[15:8],  d); spi_xfer(data[7:0],   d);
        repeat (4) @(posedge clk);
        ui_in[0] = 1'b1;
        repeat (4) @(posedge clk);
    endtask

    task automatic rd32_status(input logic [15:0] addr, output logic [31:0] data, output logic [7:0] st_byte);
        logic [7:0] d, b3, b2, b1, b0;
        ui_in[1] = 1'b0; ui_in[0] = 1'b0;
        repeat (4) @(posedge clk);
        spi_xfer(8'h00, st_byte);
        spi_xfer(addr[15:8], d); spi_xfer(addr[7:0], d);
        spi_xfer(8'h00, d);
        spi_xfer(8'h00, b3); spi_xfer(8'h00, b2);
        spi_xfer(8'h00, b1); spi_xfer(8'h00, b0);
        data = {b3, b2, b1, b0};
        repeat (4) @(posedge clk);
        ui_in[0] = 1'b1;
        repeat (4) @(posedge clk);
    endtask

    task automatic rd32(input logic [15:0] addr, output logic [31:0] data);
        logic [7:0] st_unused;
        rd32_status(addr, data, st_unused);
    endtask

    task automatic chip_reset();
        ena = 1'b1; ui_in = 8'h01; ext_in_pins = 5'h00;
        ext_pull_en = 8'h00; ext_drv_en = 8'h00; ext_drv_val = 8'h00;
        rst_n = 1'b0;
        repeat (10) @(posedge clk);
        rst_n = 1'b1;
        repeat (5) @(posedge clk);
    endtask

    task automatic wait_halt(input logic [1:0] mask);
        logic [31:0] st;
        int guard = 0;
        do begin
            repeat (40) @(posedge clk);
            rd32(16'h0005, st);
            guard++;
            if (guard > 1500) $fatal(1, "Timeout waiting halt mask=0x%0h st=0x%08h", mask, st);
        end while ((st[15:14] & mask) != mask);
    endtask

    initial begin
        logic [31:0] r0, r1, r2, r3, c0, c1, s0, s1;
        logic [7:0]  sb;

        // =====================================================================
        // TEST 1: Host SPI (status_byte MISO, mid-byte CS abort, mid-SPI reset, cycle_cnt)
        // =====================================================================
        chip_reset();
        rd32_status(16'h0000, r0, sb);
        if (r0 !== 32'h4D54_0100) $fatal(1, "ID mismatch 0x%08h", r0);
        if (sb !== 8'h00)         $fatal(1, "Idle status_byte mismatch 0x%02h", sb);

        // Set xlane_irq bit 0 -> status_byte[2] must be 1 on MISO
        wr32(16'h0007, 32'h0000_0001);
        rd32_status(16'h0006, c0, sb);
        if (sb[2] !== 1'b1) $fatal(1, "status_byte irq bit missing: 0x%02h", sb);
        wr32(16'h0007, 32'h0000_0000);

        // Mid-byte CS abort: clock 5 bits then deassert CS, verify subsequent wr32/rd32 clean
        ui_in[1] = 1'b0; ui_in[0] = 1'b0;
        repeat (4) @(posedge clk);
        for (int b = 0; b < 5; b++) begin
            ui_in[2] = b[0];
            repeat (5) @(posedge clk);
            ui_in[1] = 1'b1;
            repeat (5) @(posedge clk);
            ui_in[1] = 1'b0;
        end
        ui_in[0] = 1'b1;
        repeat (6) @(posedge clk);
        wr32(16'h1009, 32'h04C1_1DB7);
        rd32(16'h1009, r0);
        if (r0 !== 32'h04C1_1DB7) $fatal(1, "Post-CS-abort SPI failed: 0x%08h", r0);

        rd32(16'h0006, c1);
        if (c1 <= c0) $fatal(1, "cycle_cnt did not advance: c0=%0d c1=%0d", c0, c1);

        // Mid-SPI rst_n assertion
        ui_in[0] = 1'b0;
        repeat (4) @(posedge clk);
        ui_in[2] = 1'b1; ui_in[1] = 1'b1;
        repeat (3) @(posedge clk);
        rst_n = 1'b0;
        repeat (6) @(posedge clk);
        ui_in = 8'h01;
        rst_n = 1'b1;
        repeat (5) @(posedge clk);
        rd32(16'h1009, r0);
        if (r0 !== 32'h0000_0000) $fatal(1, "Post-mid-SPI-reset CSR not cleared: 0x%08h", r0);
        $display("[PASS] CEX-Reg #1 — Host SPI status_byte, mid-byte CS abort, mid-SPI reset, cycle_cnt");

        // =====================================================================
        // TEST 2: Dual-Lane MSB-First Barrel Rotators (osr_pb3..0, out_rl4..0, pin_mask14),
        //         Side-Set (opt=0/1), MOV PINS (mov_shf14), MOV X,PINS (pin_sync_shf)
        //         With exact inline reference checks on {uo_out[7:2], uio_out[7:0]} & RX readback!
        // =====================================================================
        begin
            static int bases[5] = '{0, 1, 2, 4, 8};
            static int bcs[5]   = '{1, 2, 4, 8, 16};
            for (int lane_act = 0; lane_act < 2; lane_act++) begin
                for (int k = 0; k < 5; k++) begin
                    automatic logic [3:0]  ob    = bases[k][3:0];
                    automatic logic [4:0]  bc    = bcs[k][4:0];
                    automatic logic [3:0]  ssb   = (ob < 4'd8) ? 4'd8 : 4'd0;
                    automatic logic        ssopt = k[0];
                    automatic logic [31:0] w_osr = 32'hA5C3_69F1 ^ (32'h1357_2468 * (k + 1 + lane_act));
                    automatic logic [15:0] imem  = (lane_act == 0) ? 16'h4000 : 16'h5000;
                    automatic logic [15:0] txf   = (lane_act == 0) ? 16'h1002 : 16'h1102;
                    automatic logic [15:0] rxf   = (lane_act == 0) ? 16'h1003 : 16'h1103;
                    automatic logic [15:0] pcfg  = (lane_act == 0) ? 16'h1000 : 16'h1100;
                    automatic logic [13:0] obs14, exp_after_out, exp_after_mov;
                    automatic logic [13:0] out_m, ss_m, shf_m, out_bits, ss_bits_vec, mov_bits;
                    automatic logic [12:0] exp_pin_sync;
                    automatic int          eff_bc = (bc == 5'd0) ? 32 : int'(bc);
                    automatic logic [31:0] rot_val;

                    chip_reset();
                    // Give active lane ownership of all 14 pins so every bit (P0..P13) is observed cleanly
                    wr32(16'h0003, (lane_act == 0) ? 32'h0000_0000 : 32'h0000_3FFF);
                    // set_base=0, set_cnt=14 so SET PINDIRS enables all 14 pins; out_base=ob, out_cnt=6,
                    // in_base=ob, ss_base=ssb, ss_cnt=3, ss_opt=ssopt, out_right=0, in_right=0
                    wr32(pcfg, mk_pincfg(ob, 4'd6, 4'd0, 4'd14, ob, ssb, 3'd3, ssopt, 1'b0, 1'b0));

                    // Program:
                    //  0: SET PINDIRS 0x3FFF (all 14 pins driven)
                    //  1: PULL_BLK (load w_osr)
                    //  2: OUT PINS bc with side-set ss=4'b1101 (opt=1 -> fires 3'b101; opt=0 -> fires 3'b101)
                    //  3: NOP rep=3 (wait synchronizer settle), ss=4'b0101 (opt=1 -> skipped; opt=0 -> fires 3'b101)
                    //  4: MOV X, PINS -> reads pin_sync >> ob
                    //  5: IN X 32; PUSH_NB (records post-OUT pin_sync_shf)
                    //  6: MOV PINS, ~X with ss=4'b1010 -> exercises mov_shf14 & lane_out_post_ss
                    //  7: HALT (holds final lane_out on {uo_out[7:2], uio_out[7:0]})
                    wr32(imem + 16'd0, ins_set(`SET_DST_PINDIRS, 16'h3FFF));
                    wr32(imem + 16'd1, ins_fifo(`FIFO_KIND_PULL_BLK));
                    wr32(imem + 16'd2, ins_out(`OUT_DST_PINS, bc, 4'b1101));
                    wr32(imem + 16'd3, ins_nop(4'b0101, 5'd4));
                    wr32(imem + 16'd4, ins_mov(`MOV_REG_X, `MOV_MOP_NONE, `MOV_REG_PINS));
                    wr32(imem + 16'd5, ins_in(`IN_SRC_X, 5'd0));
                    wr32(imem + 16'd6, ins_fifo(`FIFO_KIND_PUSH_NB));
                    wr32(imem + 16'd7, ins_mov(`MOV_REG_PINS, `MOV_MOP_INV, `MOV_REG_X, 4'b1010));
                    wr32(imem + 16'd8, ins_sys(`SYS_SUB_HALT, 4'd0, 4'b0110));
                    wr32(txf, w_osr);

                    ext_in_pins = 5'b10110;
                    wr32(16'h0001, (lane_act == 0) ? 32'h0000_0001 : 32'h0000_0002);
                    wait_halt((lane_act == 0) ? 2'b01 : 2'b10);

                    // Compute exact expected state after step 2 (OUT PINS + SS) and step 3 (NOP + SS)
                    out_m = ref_pin_mask14(ob, 4'd6);
                    ss_m  = ref_pin_mask14(ssb, 4'd3);
                    shf_m = 14'd0;
                    for (int p = 0; p < 14; p++)
                        if (p >= int'(ob) && (p - int'(ob)) < eff_bc) shf_m[p] = 1'b1;
                    // MSB-first rotate left by eff_bc -> low eff_bc bits are top eff_bc bits of w_osr
                    rot_val  = (w_osr << eff_bc) | (w_osr >> (32 - eff_bc));
                    out_bits = (rot_val[13:0] << ob) & shf_m & out_m;
                    ss_bits_vec = ({10'd0, ssopt ? 4'b0101 : 4'b1101} << ssb) & ss_m;
                    exp_after_out = (ss_bits_vec & ~out_m) | out_bits;
                    // Step 3 NOP ss=4'b0101: if ssopt==0, fires 4'b0101; if ssopt==1, ss[3]==0 so skipped
                    if (!ssopt)
                        exp_after_out = (exp_after_out & ~ss_m) | (({10'd0, 4'b0101} << ssb) & ss_m);

                    // pin_sync = {ext_in_pins[4:0], uio_in[7:0]} = {ext_in_pins, exp_after_out[7:0]}
                    exp_pin_sync = {ext_in_pins, exp_after_out[7:0]} >> ob;
                    rd32(rxf, r0);
                    if (r0 !== {19'd0, exp_pin_sync})
                        $fatal(1, "L%0d k=%0d (ob=%0d bc=%0d) pin_sync/OUT mismatch: got=0x%08h exp=0x%08h",
                               lane_act, k, ob, bc, r0, {19'd0, exp_pin_sync});

                    // Step 7: MOV PINS, ~X with ss=4'b1010 (ss[3]=1 so fires in both ssopt=0 and ssopt=1)
                    exp_after_mov = (exp_after_out & ~ss_m) | (({10'd0, ssopt ? 4'b0010 : 4'b1010} << ssb) & ss_m);
                    mov_bits      = ((~{1'b0, exp_pin_sync}) << ob) & out_m;
                    exp_after_mov = (exp_after_mov & ~out_m) | mov_bits;
                    if (!ssopt)
                        exp_after_mov = (exp_after_mov & ~ss_m) | (({10'd0, 4'b0110} << ssb) & ss_m);

                    obs14 = {uo_out[7:2], uio_out[7:0]};
                    if (obs14 !== exp_after_mov)
                        $fatal(1, "L%0d k=%0d (ob=%0d bc=%0d) final pin14 mismatch: got=0x%04h exp=0x%04h",
                               lane_act, k, ob, bc, obs14, exp_after_mov);
                end
            end
        end
        $display("[PASS] CEX-Reg #2 — Dual-Lane MSB-First Barrel Rotators (exact 14-pin + pin_sync oracle)");

        // =====================================================================
        // TEST 3: Dual-Lane 32-bit ALU + Z/C/OSR_E Branches + 4-Slot FIFOs +
        //         4-Deep High-PC Stack + CRC + XLANE SYNC + dbg_flags
        // =====================================================================
        chip_reset();
        wr32(16'h1009, 32'h04C1_1DB7); wr32(16'h100A, 32'hFFFF_FFFF); wr32(16'h100B, 32'h0000_0000); wr32(16'h100D, 32'h0000_0003);
        wr32(16'h1109, 32'h04C1_1DB7); wr32(16'h110A, 32'hFFFF_FFFF); wr32(16'h110B, 32'h0000_0000); wr32(16'h110D, 32'h0000_0003);
        wr32(16'h1001, 32'h0000_0000);
        wr32(16'h1101, 32'h0000_0208); // L1 pull_thresh=8 -> exercises osr_empty

        for (int lane = 0; lane < 2; lane++) begin
            automatic logic [15:0] imem = (lane == 0) ? 16'h4000 : 16'h5000;
            automatic logic [15:0] txf  = (lane == 0) ? 16'h1002 : 16'h1102;
            wr32(txf, 32'h8000_1FFF); // slot 0
            wr32(txf, 32'h7FFF_E001); // slot 1 (sum wraps to 0, carry=1)
            wr32(txf, 32'h0000_0003); // slot 2
            wr32(txf, 32'hDEAD_BEEF); // slot 3

            //  0..3: X=0x80001FFF, Y=0x7FFFE001
            wr32(imem + 16'd0,  ins_fifo(`FIFO_KIND_PULL_BLK));
            wr32(imem + 16'd1,  ins_out(`OUT_DST_X, 5'd0));
            wr32(imem + 16'd2,  ins_fifo(`FIFO_KIND_PULL_BLK));
            wr32(imem + 16'd3,  ins_out(`OUT_DST_Y, 5'd0));
            //  4: ADD X, Y -> X=0, Z=1, C=1; verify Z and C branches!
            wr32(imem + 16'd4,  ins_alu(`ALU_AOP_ADD, 1'b0, 1'b1, 13'd0));
            wr32(imem + 16'd5,  ins_jmp(`JMP_COND_ALU_Z, 5'd0, 9'd7));
            wr32(imem + 16'd6,  ins_jmp(`JMP_COND_ALWAYS, 5'd0, 9'd400)); // fail trap
            wr32(imem + 16'd7,  ins_jmp(`JMP_COND_ALU_C, 5'd0, 9'd9));
            wr32(imem + 16'd8,  ins_jmp(`JMP_COND_ALWAYS, 5'd0, 9'd400)); // fail trap
            //  9: ADD X, 0 (imm_add_z with x_hi_z=1 -> Z=1, C=0)
            wr32(imem + 16'd9,  ins_alu(`ALU_AOP_ADD, 1'b0, 1'b0, 13'd0));
            wr32(imem + 16'd10, ins_jmp(`JMP_COND_ALU_Z, 5'd0, 9'd12));
            wr32(imem + 16'd11, ins_jmp(`JMP_COND_ALWAYS, 5'd0, 9'd400));
            // 12: SUB Y, X (rr_sub_yx -> 0x7FFFE001); SHR Y, 1 (alu_rot_r0 -> 0x3FFFF000)
            wr32(imem + 16'd12, ins_alu(`ALU_AOP_SUB, 1'b1, 1'b1, 13'd0));
            wr32(imem + 16'd13, ins_alu(`ALU_AOP_SHR, 1'b1, 1'b0, 13'd1));
            wr32(imem + 16'd14, ins_in(`IN_SRC_Y, 5'd0));
            wr32(imem + 16'd15, ins_fifo(`FIFO_KIND_PUSH_NB)); // RX slot 0
            // 16: PULL_BLK (slot 2 = 3); OUT X 32; test OSR_E branch (osr_cnt=32 >= thresh)
            wr32(imem + 16'd16, ins_fifo(`FIFO_KIND_PULL_BLK));
            wr32(imem + 16'd17, ins_out(`OUT_DST_X, 5'd0));
            wr32(imem + 16'd18, ins_jmp(`JMP_COND_OSR_E, 5'd0, 9'd20));
            wr32(imem + 16'd19, ins_jmp(`JMP_COND_ALWAYS, 5'd0, 9'd400));
            // 20: X_DEC_NZ loop (exercises reg_x_dec)
            wr32(imem + 16'd20, ins_jmp(`JMP_COND_X_DEC_NZ, 5'd0, 9'd20));
            // 21: SET TIMER 0x0042; MOV X, TIMER; IN X 32; PUSH_NB (RX slot 1)
            wr32(imem + 16'd21, ins_set(`SET_DST_TIMER, 16'hA542));
            wr32(imem + 16'd22, ins_mov(`MOV_REG_X, `MOV_MOP_NONE, `MOV_REG_TIMER));
            wr32(imem + 16'd23, ins_in(`IN_SRC_X, 5'd0));
            wr32(imem + 16'd24, ins_fifo(`FIFO_KIND_PUSH_NB));
            // 25: PULL_BLK (slot 3 = 0xDEADBEEF); CRC INIT/FEED_BYTE/TO_ISR/IN_SRC_CRC; PUSH_NB (RX slot 2)
            wr32(imem + 16'd25, ins_fifo(`FIFO_KIND_PULL_BLK));
            wr32(imem + 16'd26, ins_crc(`CRC_SUB_INIT));
            wr32(imem + 16'd27, ins_crc(`CRC_SUB_FEED_BYTE));
            wr32(imem + 16'd28, ins_crc(`CRC_SUB_TO_ISR));
            wr32(imem + 16'd29, ins_in(`IN_SRC_CRC, 5'd0));
            wr32(imem + 16'd30, ins_fifo(`FIFO_KIND_PUSH_NB));
            // 31: 4-deep high-PC CALL (260 -> 300 -> 340 -> 380)
            wr32(imem + 16'd31, ins_call(9'd260));
            // 32: XLANE SYNC idx=0
            wr32(imem + 16'd32, ins_xlane(`XLANE_KIND_SYNC, 3'd0));
            // 33: MOV X, STATUS; IN X 32; PUSH_NB (RX slot 3)
            wr32(imem + 16'd33, ins_mov(`MOV_REG_X, `MOV_MOP_NONE, `MOV_REG_STATUS));
            wr32(imem + 16'd34, ins_in(`IN_SRC_X, 5'd0));
            wr32(imem + 16'd35, ins_fifo(`FIFO_KIND_PUSH_NB));
            wr32(imem + 16'd36, ins_set(`SET_DST_FLAGS, 16'h00A5));
            wr32(imem + 16'd37, ins_sys(`SYS_SUB_HALT));

            // Fail trap at 400: sets flags=0xEE and halts
            wr32(imem + 16'd400, ins_set(`SET_DST_FLAGS, 16'h00EE));
            wr32(imem + 16'd401, ins_sys(`SYS_SUB_HALT));

            wr32(imem + 16'd260, ins_call(9'd300)); wr32(imem + 16'd261, ins_ret());
            wr32(imem + 16'd300, ins_call(9'd340)); wr32(imem + 16'd301, ins_ret());
            wr32(imem + 16'd340, ins_call(9'd380)); wr32(imem + 16'd341, ins_ret());
            wr32(imem + 16'd380, ins_ret());
        end

        wr32(16'h0001, 32'h0000_0003);
        wait_halt(2'b11);

        for (int lane = 0; lane < 2; lane++) begin
            automatic logic [15:0] base = (lane == 0) ? 16'h1000 : 16'h1100;
            rd32(base + 16'h0003, r0);
            rd32(base + 16'h0003, r1);
            rd32(base + 16'h0003, r2);
            rd32(base + 16'h0003, r3);
            rd32(base + 16'h000E, s0);
            rd32(base + 16'h0004, s1);
            if (s1[16:9] !== 8'hA5)   $fatal(1, "L%0d dbg_flags mismatch (hit fail trap?): 0x%02h", lane, s1[16:9]);
            if (r0 !== 32'h3FFF_F000) $fatal(1, "L%0d ALU/SHR mismatch: 0x%08h", lane, r0);
            if (r1 !== 32'h0000_A542) $fatal(1, "L%0d TIMER exact mismatch: got=0x%08h exp=0xA542", lane, r1);
            if (r2 !== s0)            $fatal(1, "L%0d CRC_VAL mismatch rx=0x%08h csr=0x%08h", lane, r2, s0);
            // status_word[5]=tx_fifo_empty must be 1, stk_ovf/stk_udf [11:10] must be 0
            if (r3[5] !== 1'b1 || r3[11:10] !== 2'b00)
                $fatal(1, "L%0d status_word mismatch: 0x%08h", lane, r3);
        end
        $display("[PASS] CEX-Reg #3 — Dual-Lane 32b ALU/Z/C/OSR_E, 4-Slot FIFOs, 4-Deep High-PC Stack, CRC, XLANE SYNC");

        // =====================================================================
        // TEST 4: Dual-Lane BTU (safe_period clamp, diff dp/dm mux, pol/k_dm,
        //         Bresenham frac, NRZI RX with jittered edge resync, Manchester RX)
        // =====================================================================
        chip_reset();
        // L0 owns P0..P3 (diff pair P0/P1), L1 owns P4..P7 (diff pair P4/P5)
        wr32(16'h0003, 32'h0000_00F0);
        wr32(16'h1000, mk_pincfg(4'd0, 4'd2, 4'd0, 4'd2, 4'd0, 4'd2, 3'd0, 1'b0, 1'b1, 1'b1));
        wr32(16'h1100, mk_pincfg(4'd4, 4'd2, 4'd4, 4'd2, 4'd4, 4'd6, 3'd0, 1'b0, 1'b1, 1'b1));

        // Phase 4A: Verify L0 differential TX (period=1 -> safe_period=2, frac=0x80, NRZI, pol=0, diff_en=1)
        //           and L1 differential TX (period=6, frac=0x80, Manchester, pol=1 -> k_dm=0, diff_en=1)
        //           Plus direct J / K / SE0 differential pin checks!
        wr32(16'h1007, {1'b0, 1'b1, 1'b1, 1'b0, 2'b01, 8'h80, 16'd1});
        wr32(16'h1008, {16'd0, 3'd3});
        wr32(16'h1107, {1'b0, 1'b0, 1'b1, 1'b1, 2'b11, 8'h80, 16'd6});
        wr32(16'h1108, {16'd3, 3'd5});

        // L0: reset BTU, drive_en, WAIT BTU_TICK x4 (checks safe_period + tick_frac), TXB J/K + 8 OSR bits + SE0, HALT
        wr32(16'h1002, 32'h0000_00FF); // 8 ones triggers bit-stuffing too
        wr32(16'h4000, ins_sys(`SYS_SUB_BTU_CTL, 4'd0));
        wr32(16'h4001, ins_sys(`SYS_SUB_BTU_CTL, 4'd1));
        wr32(16'h4002, ins_wait(1'b1, `WAIT_SRC_BTU_TICK, 5'd0));
        wr32(16'h4003, ins_wait(1'b1, `WAIT_SRC_BTU_TICK, 5'd0));
        wr32(16'h4004, ins_wait(1'b1, `WAIT_SRC_BTU_TICK, 5'd0));
        wr32(16'h4005, ins_wait(1'b1, `WAIT_SRC_BTU_TICK, 5'd0));
        wr32(16'h4006, ins_fifo(`FIFO_KIND_PULL_BLK));
        wr32(16'h4007, ins_txb(`TXB_SRC_SYM_J, 4'b0000));
        wr32(16'h4008, ins_txb(`TXB_SRC_SYM_K, 4'b0000));
        for (int b = 0; b < 8; b++)
            wr32(16'h4009 + b[15:0], ins_txb(`TXB_SRC_OSR, 4'b0110));
        wr32(16'h4011, ins_txb(`TXB_SRC_SYM_SE0, 4'b0000));
        wr32(16'h4012, ins_sys(`SYS_SUB_BTU_CTL, 4'd2));
        wr32(16'h4013, ins_sys(`SYS_SUB_HALT));

        // L1: reset BTU, drive_en, TXB J, TXB K (pol=1 -> J=(0,1), K=(1,0)), 4x TXB Manchester bits,
        //     drive_rel, rx_arm, 4x RXB Manchester bits -> PUSH_NB, HALT
        wr32(16'h1102, 32'h0000_000A);
        wr32(16'h5000, ins_sys(`SYS_SUB_BTU_CTL, 4'd0));
        wr32(16'h5001, ins_sys(`SYS_SUB_BTU_CTL, 4'd1));
        wr32(16'h5002, ins_txb(`TXB_SRC_SYM_J, 4'b0000));
        wr32(16'h5003, ins_txb(`TXB_SRC_SYM_K, 4'b0000));
        wr32(16'h5004, ins_fifo(`FIFO_KIND_PULL_BLK));
        for (int b = 0; b < 4; b++)
            wr32(16'h5005 + b[15:0], ins_txb(`TXB_SRC_OSR, 4'b0100));
        wr32(16'h5009, ins_sys(`SYS_SUB_BTU_CTL, 4'd2));
        wr32(16'h500A, ins_sys(`SYS_SUB_BTU_CTL, 4'd3));
        for (int b = 0; b < 4; b++)
            wr32(16'h500B + b[15:0], ins_rxb(`RXB_DST_ISR, 4'b0000));
        wr32(16'h500F, ins_fifo(`FIFO_KIND_PUSH_NB));
        wr32(16'h5010, ins_sys(`SYS_SUB_HALT));

        wr32(16'h0001, 32'h0000_0003);
        begin
            automatic int l0_seen_j = 0, l0_seen_k = 0, l0_seen_se0 = 0;
            automatic int l1_seen_j = 0, l1_seen_k = 0;
            for (int cyc = 0; cyc < 140; cyc++) begin
                @(posedge clk);
                if (uio_oe[1:0] == 2'b11) begin
                    if (uio_out[1:0] == 2'b01) l0_seen_j++;   // pol=0: dp=1,dm=0
                    if (uio_out[1:0] == 2'b10) l0_seen_k++;   // pol=0: dp=0,dm=1
                    if (uio_out[1:0] == 2'b00) l0_seen_se0++; // SE0: dp=0,dm=0
                end
                if (uio_oe[5:4] == 2'b11) begin
                    if (uio_out[5:4] == 2'b10) l1_seen_j++;   // pol=1: dp=0,dm=1
                    if (uio_out[5:4] == 2'b01) l1_seen_k++;   // pol=1: dp=1,dm=0
                end
            end
            if (!l0_seen_j || !l0_seen_k || !l0_seen_se0)
                $fatal(1, "L0 diff symbols missing: J=%0d K=%0d SE0=%0d", l0_seen_j, l0_seen_k, l0_seen_se0);
            if (!l1_seen_j || !l1_seen_k)
                $fatal(1, "L1 diff symbols missing (pol=1): J=%0d K=%0d", l1_seen_j, l1_seen_k);
        end

        // Drive 4 Manchester bits on P4 for L1 RX (pol=1 -> decoded = rx_dp_prev ^ 1)
        // Drive transitions: (0->1 => bit=1), (1->0 => bit=0), (1->0 => bit=0), (0->1 => bit=1) => LSB-first 4'b1001 in [31:28]
        ext_drv_en[4] = 1'b1;
        begin
            static logic [3:0] manch_bits = 4'b1001; // bit 0..3 sent LSB first
            for (int bi = 0; bi < 4; bi++) begin
                automatic logic first_half = manch_bits[bi] ^ 1'b1; // since pol=1
                ext_drv_val[4] = first_half;
                repeat (3) @(posedge clk);
                ext_drv_val[4] = ~first_half;
                repeat (3) @(posedge clk);
            end
        end
        ext_drv_en[4] = 1'b0;
        wait_halt(2'b11);
        rd32(16'h1103, r1);
        if (r1[31:28] !== 4'b1001)
            $fatal(1, "L1 Manchester RX mismatch: got=0x%08h exp_nibble=4'b1001", r1);

        // Phase 4B: NRZI RX with fractional period (period=8, frac=0x80, cfg_rx_ph=0) & +/-1 cycle jitter (rx_do_resync) on L0 & L1
        chip_reset();
        wr32(16'h0003, 32'h0000_00F0);
        wr32(16'h1000, mk_pincfg(4'd0, 4'd2, 4'd0, 4'd2, 4'd0, 4'd2, 3'd0, 1'b0, 1'b1, 1'b1));
        wr32(16'h1100, mk_pincfg(4'd4, 4'd2, 4'd4, 4'd2, 4'd4, 4'd6, 3'd0, 1'b0, 1'b1, 1'b1));
        // Both lanes: NRZI(01), period=8, frac=0x80, pol=0, diff_en=1, cfg_rx_ph=0
        wr32(16'h1007, {1'b0, 1'b0, 1'b1, 1'b0, 2'b01, 8'h80, 16'd8}); wr32(16'h1008, {16'd0, 3'd6});
        wr32(16'h1107, {1'b0, 1'b0, 1'b1, 1'b0, 2'b01, 8'h80, 16'd8}); wr32(16'h1108, {16'd0, 3'd6});
        for (int lane = 0; lane < 2; lane++) begin
            automatic logic [15:0] imem = (lane == 0) ? 16'h4000 : 16'h5000;
            wr32(imem + 16'd0, ins_sys(`SYS_SUB_BTU_CTL, 4'd0));
            wr32(imem + 16'd1, ins_sys(`SYS_SUB_BTU_CTL, 4'd3)); // rx_arm
            for (int b = 0; b < 8; b++)
                wr32(imem + 16'd2 + b[15:0], ins_rxb(`RXB_DST_ISR, 4'b0000));
            wr32(imem + 16'd10, ins_fifo(`FIFO_KIND_PUSH_NB));
            wr32(imem + 16'd11, ins_sys(`SYS_SUB_HALT));
        end
        // Idle J state (dp=1, dm=0) on both pairs before arming
        ext_drv_en  = 8'h33;
        ext_drv_val = 8'h11; // P0=1,P1=0 and P4=1,P5=0
        wr32(16'h0001, 32'h0000_0003);
        repeat (20) @(posedge clk);
        // Send 8-bit NRZI byte 8'hA6 (LSB-first: 0,1,1,0,0,1,0,1) with alternating 8/9 cycle bit widths
        begin
            static logic [7:0] nrzi_byte = 8'hA6;
            automatic logic cur_dp = 1'b1;
            for (int bi = 0; bi < 8; bi++) begin
                if (!nrzi_byte[bi]) cur_dp = ~cur_dp; // NRZI toggle-on-0
                ext_drv_val[0] = cur_dp; ext_drv_val[1] = ~cur_dp;
                ext_drv_val[4] = cur_dp; ext_drv_val[5] = ~cur_dp;
                repeat (8 + (bi & 1)) @(posedge clk);
            end
        end
        wait_halt(2'b11);
        rd32(16'h1003, r0);
        rd32(16'h1103, r1);
        if (r0[31:24] !== 8'hA6 || r1[31:24] !== 8'hA6)
            $fatal(1, "Dual-lane NRZI RX resync mismatch: L0=0x%08h L1=0x%08h exp_top=0xA6", r0, r1);
        $display("[PASS] CEX-Reg #4 — Dual-Lane BTU (safe_period, diff J/K/SE0, pol/k_dm, Bresenham frac, NRZI resync, Manchester RX)");

        // =====================================================================
        // TEST 5: TAPE Pattern/Mask Trigger + TRACE_MARK Trigger + SRAM Record Check
        // =====================================================================
        chip_reset();
        wr32(16'h0010, 32'h0000_0002);
        wr32(16'h0011, 32'h0000_0305); // mask: P0, P2, ext_in[0], ext_in[1]
        wr32(16'h0012, 32'h0000_0101); // val:  P0=1, P2=0, ext_in[0]=1, ext_in[1]=0
        wr32(16'h0010, {19'd0, 9'd8, 2'd1, 1'b0, 1'b1});

        ext_drv_en = 8'h05;
        ext_drv_val = 8'h00; ext_in_pins = 5'b00000;
        repeat (6) @(posedge clk);
        // Hit pattern (pins[18:0] has P0=1, ext_in[0]=1 -> 0x00101)
        ext_drv_val = 8'h01; ext_in_pins = 5'b00001;
        repeat (4) @(posedge clk);
        for (int t = 0; t < 12; t++) begin
            ext_drv_val[0] = t[0];
            repeat (3) @(posedge clk);
        end
        rd32(16'h0013, r0);
        if (!r0[0] || !r0[1]) $fatal(1, "TAPE pattern trigger/done failed: 0x%08h", r0);
        // Verify wr_ptr advanced past trig_ptr by post_cnt (8)
        begin
            automatic logic [8:0] wptr = r0[16:8];
            automatic logic [8:0] tptr = r0[25:17];
            if (wptr <= tptr) $fatal(1, "TAPE ptrs invalid: wr_ptr=%0d trig_ptr=%0d", wptr, tptr);
            wr32(16'h0010, 32'h0000_0000); // disarm
            rd32(16'h8000 + {7'd0, tptr}, r1);
            if ((r1[18:0] & 19'h00305) !== 19'h00101)
                $fatal(1, "TAPE trigger SRAM record mismatch: rec=0x%08h (pins=0x%05h)", r1, r1[18:0]);
        end

        // TRACE_MARK trigger from Lane 1
        wr32(16'h0010, 32'h0000_0002);
        wr32(16'h0010, {19'd0, 9'd4, 2'd3, 1'b0, 1'b1});
        wr32(16'h5000, ins_sys(`SYS_SUB_TRACE_MARK, 4'hA));
        wr32(16'h5001, ins_sys(`SYS_SUB_HALT));
        wr32(16'h0001, 32'h0000_0002);
        wait_halt(2'b10);
        for (int t = 0; t < 6; t++) begin
            ext_drv_val[0] = ~ext_drv_val[0];
            repeat (3) @(posedge clk);
        end
        rd32(16'h0013, r0);
        if (!r0[0] || !r0[1]) $fatal(1, "TAPE TRACE_MARK trigger/done failed: 0x%08h", r0);
        $display("[PASS] CEX-Reg #5 — TAPE Pattern/Mask + TRACE_MARK Triggers & Exact SRAM Record Check");


        // =====================================================================
        // TEST 6: Dual-Lane Right-Shift OUT/IN Rotators, Pull/Push Thresholds,
        //         MOV OSR/ISR Counter Resets, and Idle SPI MISO status_byte[7]
        // =====================================================================
        begin
            static int r_bases[6] = '{0, 1, 2, 4, 8, 11};
            static int r_bcs[6]   = '{1, 2, 4, 8, 16, 31};
            for (int lane_act = 0; lane_act < 2; lane_act++) begin
                automatic logic [15:0] imem = (lane_act == 0) ? 16'h4000 : 16'h5000;
                automatic logic [15:0] txf  = (lane_act == 0) ? 16'h1002 : 16'h1102;
                automatic logic [15:0] rxf  = (lane_act == 0) ? 16'h1003 : 16'h1103;
                automatic logic [15:0] pcfg = (lane_act == 0) ? 16'h1000 : 16'h1100;
                automatic logic [15:0] scfg = (lane_act == 0) ? 16'h1001 : 16'h1101;
                automatic logic [15:0] st_r = (lane_act == 0) ? 16'h1004 : 16'h1104;

                // 6A: Right-shift OUT (osr_shl_base, out_pin_mask_shf) & Right-shift IN (in_r0..4, isr_shf)
                for (int k = 0; k < 6; k++) begin
                    automatic logic [3:0]  ob    = r_bases[k][3:0];
                    automatic logic [4:0]  bc    = r_bcs[k][4:0];
                    automatic logic [31:0] w_osr = 32'hD6B5_A3C9 ^ (32'h0918_2736 * (k + 1 + lane_act));
                    automatic logic [31:0] w_x   = 32'hF1E2_D3C4 ^ (32'h1122_3344 * (k + 1));
                    automatic logic [31:0] w_y   = 32'h5A6B_7C8D ^ (32'h0102_0304 * (k + 1));
                    automatic logic [13:0] out_m, shf_m, exp_pins, obs14;
                    automatic logic [31:0] exp_isr;

                    chip_reset();
                    wr32(16'h0003, (lane_act == 0) ? 32'h0000_0000 : 32'h0000_3FFF);
                    // out_right=1, in_right=1, out_cnt=6, set_base=0, set_cnt=14
                    wr32(pcfg, mk_pincfg(ob, 4'd6, 4'd0, 4'd14, 4'd0, 4'd0, 3'd0, 1'b0, 1'b1, 1'b1));
                    wr32(txf, w_x);
                    wr32(txf, w_y);
                    wr32(txf, w_osr);

                    wr32(imem + 16'd0,  ins_set(`SET_DST_PINDIRS, 16'h3FFF));
                    wr32(imem + 16'd1,  ins_fifo(`FIFO_KIND_PULL_BLK));
                    wr32(imem + 16'd2,  ins_out(`OUT_DST_X, 5'd0));
                    wr32(imem + 16'd3,  ins_fifo(`FIFO_KIND_PULL_BLK));
                    wr32(imem + 16'd4,  ins_out(`OUT_DST_Y, 5'd0));
                    wr32(imem + 16'd5,  ins_mov(`MOV_REG_ISR, `MOV_MOP_NONE, `MOV_REG_Y));
                    wr32(imem + 16'd6,  ins_in(`IN_SRC_X, bc));
                    wr32(imem + 16'd7,  ins_fifo(`FIFO_KIND_PUSH_NB));
                    wr32(imem + 16'd8,  ins_fifo(`FIFO_KIND_PULL_BLK));
                    wr32(imem + 16'd9,  ins_out(`OUT_DST_PINS, bc));
                    wr32(imem + 16'd10, ins_sys(`SYS_SUB_HALT));

                    wr32(16'h0001, (lane_act == 0) ? 32'h0000_0001 : 32'h0000_0002);
                    wait_halt((lane_act == 0) ? 2'b01 : 2'b10);

                    exp_isr = (w_y >> bc) | (w_x << (32 - int'(bc)));
                    rd32(rxf, r0);
                    if (r0 !== exp_isr)
                        $fatal(1, "L%0d right-IN k=%0d (bc=%0d) mismatch: got=0x%08h exp=0x%08h",
                               lane_act, k, bc, r0, exp_isr);

                    out_m = ref_pin_mask14(ob, 4'd6);
                    shf_m = 14'd0;
                    for (int p = 0; p < 14; p++)
                        if (p >= int'(ob) && (p - int'(ob)) < int'(bc)) shf_m[p] = 1'b1;
                    exp_pins = (w_osr[13:0] << ob) & shf_m & out_m;
                    obs14    = {uo_out[7:2], uio_out[7:0]};
                    if (obs14 !== exp_pins)
                        $fatal(1, "L%0d right-OUT k=%0d (ob=%0d bc=%0d) mismatch: got=0x%04h exp=0x%04h",
                               lane_act, k, ob, bc, obs14, exp_pins);
                end

                // 6B: Exact pull_thresh=16 / push_thresh=16 boundary & MOV OSR/ISR counter resets
                chip_reset();
                wr32(scfg, {11'd0, 9'd0, 6'd16, 6'd16});
                wr32(txf, 32'hCAFE_BABE);
                wr32(imem + 16'd0,  ins_fifo(`FIFO_KIND_PULL_BLK));
                wr32(imem + 16'd1,  ins_out(`OUT_DST_NULL, 5'd16));      // osr_cnt=16 -> empty
                wr32(imem + 16'd2,  ins_jmp(`JMP_COND_OSR_E, 5'd0, 9'd4));
                wr32(imem + 16'd3,  ins_jmp(`JMP_COND_ALWAYS, 5'd0, 9'd40));
                wr32(imem + 16'd4,  ins_mov(`MOV_REG_OSR, `MOV_MOP_NONE, `MOV_REG_X)); // osr_cnt <= 0
                wr32(imem + 16'd5,  ins_jmp(`JMP_COND_OSR_E, 5'd0, 9'd40)); // must NOT jump
                wr32(imem + 16'd6,  ins_out(`OUT_DST_NULL, 5'd15));      // osr_cnt=15 < 16
                wr32(imem + 16'd7,  ins_jmp(`JMP_COND_OSR_E, 5'd0, 9'd40)); // must NOT jump
                wr32(imem + 16'd8,  ins_out(`OUT_DST_NULL, 5'd1));       // osr_cnt=16 >= 16
                wr32(imem + 16'd9,  ins_jmp(`JMP_COND_OSR_E, 5'd0, 9'd11));
                wr32(imem + 16'd10, ins_jmp(`JMP_COND_ALWAYS, 5'd0, 9'd40));
                wr32(imem + 16'd11, ins_in(`IN_SRC_X, 5'd16));           // isr_cnt=16 -> full
                wr32(imem + 16'd12, ins_jmp(`JMP_COND_ISR_F, 5'd0, 9'd14));
                wr32(imem + 16'd13, ins_jmp(`JMP_COND_ALWAYS, 5'd0, 9'd40));
                wr32(imem + 16'd14, ins_mov(`MOV_REG_ISR, `MOV_MOP_NONE, `MOV_REG_Y)); // isr_cnt <= 0
                wr32(imem + 16'd15, ins_jmp(`JMP_COND_ISR_F, 5'd0, 9'd40)); // must NOT jump
                wr32(imem + 16'd16, ins_in(`IN_SRC_X, 5'd15));           // isr_cnt=15 < 16
                wr32(imem + 16'd17, ins_jmp(`JMP_COND_ISR_F, 5'd0, 9'd40)); // must NOT jump
                wr32(imem + 16'd18, ins_in(`IN_SRC_X, 5'd1));            // isr_cnt=16 >= 16
                wr32(imem + 16'd19, ins_jmp(`JMP_COND_ISR_F, 5'd0, 9'd21));
                wr32(imem + 16'd20, ins_jmp(`JMP_COND_ALWAYS, 5'd0, 9'd40));
                wr32(imem + 16'd21, ins_set(`SET_DST_FLAGS, 16'h005A));
                wr32(imem + 16'd22, ins_sys(`SYS_SUB_HALT));
                wr32(imem + 16'd40, ins_set(`SET_DST_FLAGS, 16'h00EE));
                wr32(imem + 16'd41, ins_sys(`SYS_SUB_HALT));

                wr32(16'h0001, (lane_act == 0) ? 32'h0000_0001 : 32'h0000_0002);
                wait_halt((lane_act == 0) ? 2'b01 : 2'b10);
                rd32(st_r, s1);
                if (s1[16:9] !== 8'h5A)
                    $fatal(1, "L%0d OSR/ISR thresh or MOV reset failed: flags=0x%02h", lane_act, s1[16:9]);
            end

            // 6C: Idle SPI MISO must live-track status_byte[7] (lane_halted[1]) while CS stays high
            chip_reset();
            wr32(16'h5000, ins_nop(4'd0, 5'd20));
            wr32(16'h5001, ins_sys(`SYS_SUB_HALT));
            wr32(16'h0001, 32'h0000_0002); // CS returns high at end of wr32
            // Right after starting, Lane 1 is still in NOP rep=20 -> lane_halted[1] == 0
            if (uo_out[0] !== 1'b0)
                $fatal(1, "Idle SPI MISO expected 0 while L1 running, got %b", uo_out[0]);
            repeat (35) @(posedge clk); // CS stays high throughout; L1 halts
            if (uo_out[0] !== 1'b1)
                $fatal(1, "Idle SPI MISO failed to track lane_halted[1]=1 while CS high (mtr_host_spi.v:99)");
        end
        $display("[PASS] CEX-Reg #6 — Dual-Lane Right-Shift Rotators, OSR/ISR Thresh+Reset, Idle SPI MISO");

        // =====================================================================
        // TEST 7: Dual-Lane 32b Walking-1 ALU Z-Flags + Truth Table + Borrows,
        //         Non-Reflected & Reflected CRC-32 + CRC_OK, Staggered XLANE SYNC & L1 IRQ Clr
        // =====================================================================
        begin
            // 7A: 32-bit walking-1 OR/XOR/AND/SHL/SHR Z-flag sweep + bit-truth + reg_x_dec/rr_sub_yx
            chip_reset();
            for (int lane = 0; lane < 2; lane++) begin
                automatic logic [15:0] imem = (lane == 0) ? 16'h4000 : 16'h5000;
                automatic logic [15:0] txf  = (lane == 0) ? 16'h1002 : 16'h1102;
                wr32(txf, 32'h8000_0000); // slot 0: SHR walking-1 seed
                wr32(txf, 32'hA5A5_5A5A); // slot 1: truth-table A
                wr32(txf, 32'h3C3C_C3C3); // slot 2: truth-table B
                wr32(txf, 32'h0001_0000); // slot 3: X_DEC_NZ borrow across bit 16

                // First verify OR(0,0) -> Z=1 (catches const1 on alu_z_next OR)
                wr32(imem + 16'd0,  ins_set(`SET_DST_X, 16'd0));
                wr32(imem + 16'd1,  ins_set(`SET_DST_Y, 16'd0));
                wr32(imem + 16'd2,  ins_alu(`ALU_AOP_OR, 1'b0, 1'b1, 13'd0));
                wr32(imem + 16'd3,  ins_jmp(`JMP_COND_ALU_Z, 5'd0, 9'd5));
                wr32(imem + 16'd4,  ins_jmp(`JMP_COND_ALWAYS, 5'd0, 9'd60));
                // Walking-1 loop in Y (1 << 0 .. 1 << 31) checking OR/XOR/AND/SHL Z-flags on every bit
                wr32(imem + 16'd5,  ins_set(`SET_DST_Y, 16'd1));
                wr32(imem + 16'd6,  ins_set(`SET_DST_X, 16'd0));
                wr32(imem + 16'd7,  ins_alu(`ALU_AOP_OR,  1'b0, 1'b1, 13'd0)); // X=Y, Z=0
                wr32(imem + 16'd8,  ins_jmp(`JMP_COND_ALU_Z, 5'd0, 9'd60));
                wr32(imem + 16'd9,  ins_alu(`ALU_AOP_AND, 1'b0, 1'b1, 13'd0)); // X=Y&Y=Y, Z=0
                wr32(imem + 16'd10, ins_jmp(`JMP_COND_ALU_Z, 5'd0, 9'd60));
                wr32(imem + 16'd11, ins_alu(`ALU_AOP_XOR, 1'b0, 1'b1, 13'd0)); // X=Y^Y=0, Z=1
                wr32(imem + 16'd12, ins_jmp(`JMP_COND_ALU_Z, 5'd0, 9'd14));
                wr32(imem + 16'd13, ins_jmp(`JMP_COND_ALWAYS, 5'd0, 9'd60));
                wr32(imem + 16'd14, ins_alu(`ALU_AOP_AND, 1'b0, 1'b1, 13'd0)); // 0&Y=0, Z=1
                wr32(imem + 16'd15, ins_jmp(`JMP_COND_ALU_Z, 5'd0, 9'd17));
                wr32(imem + 16'd16, ins_jmp(`JMP_COND_ALWAYS, 5'd0, 9'd60));
                wr32(imem + 16'd17, ins_alu(`ALU_AOP_SHL, 1'b1, 1'b0, 13'd1)); // Y <<= 1
                wr32(imem + 16'd18, ins_jmp(`JMP_COND_ALU_Z, 5'd0, 9'd20));
                wr32(imem + 16'd19, ins_jmp(`JMP_COND_ALWAYS, 5'd0, 9'd6));

                // Walking-1 SHR loop from 0x8000_0000 down to 0, counting iterations in Y (must hit 32)
                wr32(imem + 16'd20, ins_fifo(`FIFO_KIND_PULL_BLK));
                wr32(imem + 16'd21, ins_out(`OUT_DST_X, 5'd0));
                wr32(imem + 16'd22, ins_set(`SET_DST_Y, 16'd0));
                wr32(imem + 16'd23, ins_alu(`ALU_AOP_ADD, 1'b1, 1'b0, 13'd1)); // Y++
                wr32(imem + 16'd24, ins_alu(`ALU_AOP_SHR, 1'b0, 1'b0, 13'd1)); // X >>= 1
                wr32(imem + 16'd25, ins_jmp(`JMP_COND_ALU_Z, 5'd0, 9'd27));
                wr32(imem + 16'd26, ins_jmp(`JMP_COND_ALWAYS, 5'd0, 9'd23));
                wr32(imem + 16'd27, ins_in(`IN_SRC_Y, 5'd0));
                wr32(imem + 16'd28, ins_fifo(`FIFO_KIND_PUSH_NB)); // RX slot 0 == 32

                // Multi-bit SHR cnt_mask_alu check (16, 8, 4, 2, 1) + 32b XOR/OR/AND/rr_sub_yx
                wr32(imem + 16'd29, ins_fifo(`FIFO_KIND_PULL_BLK));
                wr32(imem + 16'd30, ins_out(`OUT_DST_X, 5'd0)); // 0xA5A5_5A5A
                wr32(imem + 16'd31, ins_fifo(`FIFO_KIND_PULL_BLK));
                wr32(imem + 16'd32, ins_out(`OUT_DST_Y, 5'd0)); // 0x3C3C_C3C3
                wr32(imem + 16'd33, ins_alu(`ALU_AOP_XOR, 1'b0, 1'b1, 13'd0)); // X = 0x9999_9999
                wr32(imem + 16'd34, ins_in(`IN_SRC_X, 5'd0));
                wr32(imem + 16'd35, ins_fifo(`FIFO_KIND_PUSH_NB)); // RX slot 1 == 0x9999_9999
                wr32(imem + 16'd36, ins_alu(`ALU_AOP_SUB, 1'b1, 1'b1, 13'd0)); // Y = Y - X (rr_sub_yx)
                wr32(imem + 16'd37, ins_in(`IN_SRC_Y, 5'd0));
                wr32(imem + 16'd38, ins_fifo(`FIFO_KIND_PUSH_NB)); // RX slot 2 == 0x3C3C_C3C3 - 0x9999_9999
                // SHR X (0x9999_9999) by 31 -> 1 (Z=0), then by 1 -> 0 (Z=1)
                wr32(imem + 16'd39, ins_alu(`ALU_AOP_SHR, 1'b0, 1'b0, 13'd31));
                wr32(imem + 16'd40, ins_jmp(`JMP_COND_ALU_Z, 5'd0, 9'd60));
                wr32(imem + 16'd41, ins_alu(`ALU_AOP_SHR, 1'b0, 1'b0, 13'd1));
                wr32(imem + 16'd42, ins_jmp(`JMP_COND_ALU_Z, 5'd0, 9'd44));
                wr32(imem + 16'd43, ins_jmp(`JMP_COND_ALWAYS, 5'd0, 9'd60));
                // reg_x_dec borrow across bit 16: X = 0x0001_0000 -> X_DEC_NZ -> X = 0x0000_FFFF
                wr32(imem + 16'd44, ins_fifo(`FIFO_KIND_PULL_BLK));
                wr32(imem + 16'd45, ins_out(`OUT_DST_X, 5'd0));
                wr32(imem + 16'd46, ins_jmp(`JMP_COND_X_DEC_NZ, 5'd0, 9'd48));
                wr32(imem + 16'd47, ins_jmp(`JMP_COND_ALWAYS, 5'd0, 9'd60));
                wr32(imem + 16'd48, ins_in(`IN_SRC_X, 5'd0));
                wr32(imem + 16'd49, ins_fifo(`FIFO_KIND_PUSH_NB)); // RX slot 3 == 0x0000_FFFF
                wr32(imem + 16'd50, ins_set(`SET_DST_FLAGS, 16'h00A7));
                wr32(imem + 16'd51, ins_sys(`SYS_SUB_HALT));
                wr32(imem + 16'd60, ins_set(`SET_DST_FLAGS, 16'h00EE));
                wr32(imem + 16'd61, ins_sys(`SYS_SUB_HALT));
            end
            wr32(16'h0001, 32'h0000_0003);
            wait_halt(2'b11);
            for (int lane = 0; lane < 2; lane++) begin
                automatic logic [15:0] base = (lane == 0) ? 16'h1000 : 16'h1100;
                rd32(base + 16'h0003, r0);
                rd32(base + 16'h0003, r1);
                rd32(base + 16'h0003, r2);
                rd32(base + 16'h0003, r3);
                rd32(base + 16'h0004, s1);
                if (s1[16:9] !== 8'hA7)                       $fatal(1, "L%0d walking-1 ALU trap: flags=0x%02h", lane, s1[16:9]);
                if (r0 !== 32'd32)                            $fatal(1, "L%0d SHR loop count mismatch: %0d", lane, r0);
                if (r1 !== 32'h9999_9999)                     $fatal(1, "L%0d XOR mismatch: 0x%08h", lane, r1);
                if (r2 !== (32'h3C3C_C3C3 - 32'h9999_9999))   $fatal(1, "L%0d rr_sub_yx mismatch: 0x%08h", lane, r2);
                if (r3 !== 32'h0000_FFFF)                     $fatal(1, "L%0d reg_x_dec borrow mismatch: 0x%08h", lane, r3);
            end

            // 7B: Full 32-bit CRC bit-feed (cfg_ref=0 on L0, cfg_ref=1 on L1, then swapped) + CRC_OK check
            for (int ref_pass = 0; ref_pass < 2; ref_pass++) begin
                automatic logic [31:0] poly = 32'h04C1_1DB7;
                automatic logic [31:0] init_v = 32'hFFFF_FFFF;
                automatic logic [31:0] xor_v  = 32'hA55A_5AA5;
                automatic logic [31:0] data_w = 32'hA5C3_69F1;
                automatic logic [31:0] exp_st[2];
                for (int lane = 0; lane < 2; lane++) begin
                    automatic logic rm = (lane == 0) ? ref_pass[0] : ~ref_pass[0];
                    automatic logic [31:0] st_c = init_v;
                    for (int b = 0; b < 32; b++) begin
                        if (rm) st_c = (st_c >> 1) ^ ((st_c[0] ^ data_w[b]) ? poly : 32'd0);
                        else    st_c = (st_c << 1) ^ ((st_c[31] ^ data_w[b]) ? poly : 32'd0);
                    end
                    exp_st[lane] = st_c;
                end
                chip_reset();
                for (int lane = 0; lane < 2; lane++) begin
                    automatic logic rm = (lane == 0) ? ref_pass[0] : ~ref_pass[0];
                    automatic logic [15:0] base = (lane == 0) ? 16'h1000 : 16'h1100;
                    automatic logic [15:0] imem = (lane == 0) ? 16'h4000 : 16'h5000;
                    wr32(base + 16'h0009, poly);
                    wr32(base + 16'h000A, init_v);
                    wr32(base + 16'h000B, xor_v);
                    wr32(base + 16'h000C, exp_st[lane]); // exact residue
                    wr32(base + 16'h000D, {25'd0, rm, 6'd32});
                    wr32(base + 16'h0002, data_w);
                    wr32(imem + 16'd0, ins_fifo(`FIFO_KIND_PULL_BLK));
                    wr32(imem + 16'd1, ins_crc(`CRC_SUB_INIT));
                    wr32(imem + 16'd2, ins_set(`SET_DST_Y, 16'd31));
                    wr32(imem + 16'd3, ins_crc(`CRC_SUB_FEED_BIT));
                    wr32(imem + 16'd4, ins_out(`OUT_DST_NULL, 5'd1));
                    wr32(imem + 16'd5, ins_jmp(`JMP_COND_Y_DEC_NZ, 5'd0, 9'd3));
                    wr32(imem + 16'd6, ins_jmp(`JMP_COND_CRC_OK, 5'd0, 9'd8));
                    wr32(imem + 16'd7, ins_jmp(`JMP_COND_ALWAYS, 5'd0, 9'd20));
                    wr32(imem + 16'd8, ins_set(`SET_DST_FLAGS, 16'h00C3));
                    wr32(imem + 16'd9, ins_sys(`SYS_SUB_HALT));
                    wr32(imem + 16'd20, ins_set(`SET_DST_FLAGS, 16'h00EE));
                    wr32(imem + 16'd21, ins_sys(`SYS_SUB_HALT));
                end
                wr32(16'h0001, 32'h0000_0003);
                wait_halt(2'b11);
                for (int lane = 0; lane < 2; lane++) begin
                    automatic logic [15:0] base = (lane == 0) ? 16'h1000 : 16'h1100;
                    rd32(base + 16'h000E, r0);
                    rd32(base + 16'h0004, s1);
                    if (r0 !== (exp_st[lane] ^ xor_v) || s1[16:9] !== 8'hC3)
                        $fatal(1, "L%0d CRC ref_pass=%0d mismatch: got=0x%08h exp=0x%08h flags=0x%02h",
                               lane, ref_pass, r0, exp_st[lane] ^ xor_v, s1[16:9]);
                end
            end

            // 7C: Staggered XLANE SYNC (L1 arrives first -> l1_sync_req) + L1 IRQ_SET/IRQ_CLR all 8 bits
            chip_reset();
            wr32(16'h4000, ins_nop(4'd0, 5'd18));                  // L0 delayed
            wr32(16'h4001, ins_xlane(`XLANE_KIND_SYNC, 3'd0));
            wr32(16'h4002, ins_xlane(`XLANE_KIND_IRQ_WAIT, 3'd7)); // exercises mtr_decode.v:54
            wr32(16'h4003, ins_sys(`SYS_SUB_HALT));

            wr32(16'h5000, ins_xlane(`XLANE_KIND_SYNC, 3'd0));     // L1 arrives first (l1_sync_req=1)
            for (int i = 0; i < 8; i++)
                wr32(16'h5001 + i[15:0], ins_xlane(`XLANE_KIND_IRQ_SET, i[2:0]));
            wr32(16'h5009, ins_sys(`SYS_SUB_HALT));

            wr32(16'h0001, 32'h0000_0003);
            wait_halt(2'b11);
            rd32(16'h0007, r0);
            if (r0[7:0] !== 8'hFF) $fatal(1, "L1 IRQ_SET[0..7] mismatch: 0x%02h", r0[7:0]);

            // Now clear all 8 bits from L1 (exercises project.v:586 l1_irq_clr across all indices)
            wr32(16'h0001, 32'h0000_0000);
            for (int i = 0; i < 8; i++)
                wr32(16'h5000 + i[15:0], ins_xlane(`XLANE_KIND_IRQ_CLR, i[2:0]));
            wr32(16'h5008, ins_sys(`SYS_SUB_HALT));
            wr32(16'h0001, 32'h0002_0000); // pulse_clear[1]
            wr32(16'h0001, 32'h0000_0002);
            wait_halt(2'b10);
            rd32(16'h0007, r0);
            if (r0[7:0] !== 8'h00) $fatal(1, "L1 IRQ_CLR[0..7] failed (project.v:586): 0x%02h", r0[7:0]);
        end
        $display("[PASS] CEX-Reg #7 — 32b Walking-1 ALU Z-Flags, Ref/Non-Ref CRC-32, Staggered XLANE SYNC & L1 IRQ Clr");

        // =====================================================================
        // TEST 8: Swapped-Polarity Dual-Lane BTU, Walking-1 TAPE prev_pins[18:0],
        //         and Non-Zero-to-Reset Full State Scrub
        // =====================================================================
        begin
            // 8A: L0 pol=1 + L1 pol=0 (kills u_btu1.k_dm, btu1_vec, tick_frac, tx_next_per)
            chip_reset();
            wr32(16'h0003, 32'h0000_00F0);
            wr32(16'h1000, mk_pincfg(4'd0, 4'd2, 4'd0, 4'd2, 4'd0, 4'd2, 3'd0, 1'b0, 1'b1, 1'b1));
            wr32(16'h1100, mk_pincfg(4'd4, 4'd2, 4'd4, 4'd2, 4'd4, 4'd6, 3'd0, 1'b0, 1'b1, 1'b1));
            // L0: pol=1, diff_en=1, NRZI, frac=0x55, period=4; L1: pol=0, diff_en=1, NRZI, frac=0xAA, period=4
            wr32(16'h1007, {1'b0, 1'b1, 1'b1, 1'b1, 2'b01, 8'h55, 16'd4}); wr32(16'h1008, {16'd0, 3'd3});
            wr32(16'h1107, {1'b0, 1'b1, 1'b1, 1'b0, 2'b01, 8'hAA, 16'd4}); wr32(16'h1108, {16'd0, 3'd3});
            for (int lane = 0; lane < 2; lane++) begin
                automatic logic [15:0] imem = (lane == 0) ? 16'h4000 : 16'h5000;
                automatic logic [15:0] txf  = (lane == 0) ? 16'h1002 : 16'h1102;
                wr32(txf, 32'h0000_00A5);
                wr32(imem + 16'd0, ins_sys(`SYS_SUB_BTU_CTL, 4'd0));
                wr32(imem + 16'd1, ins_sys(`SYS_SUB_BTU_CTL, 4'd1));
                for (int t = 0; t < 6; t++)
                    wr32(imem + 16'd2 + t[15:0], ins_wait(1'b1, `WAIT_SRC_BTU_TICK, 5'd0));
                wr32(imem + 16'd8,  ins_fifo(`FIFO_KIND_PULL_BLK));
                wr32(imem + 16'd9,  ins_txb(`TXB_SRC_SYM_J, 4'b0000));
                wr32(imem + 16'd10, ins_txb(`TXB_SRC_SYM_K, 4'b0000));
                for (int b = 0; b < 6; b++)
                    wr32(imem + 16'd11 + b[15:0], ins_txb(`TXB_SRC_OSR, 4'b0100));
                wr32(imem + 16'd17, ins_txb(`TXB_SRC_SYM_SE0, 4'b0000));
                wr32(imem + 16'd18, ins_sys(`SYS_SUB_BTU_CTL, 4'd2));
                wr32(imem + 16'd19, ins_sys(`SYS_SUB_HALT));
            end
            wr32(16'h0001, 32'h0000_0003);
            begin
                automatic int l0_j = 0, l0_k = 0, l0_se0 = 0;
                automatic int l1_j = 0, l1_k = 0, l1_se0 = 0;
                for (int cyc = 0; cyc < 180; cyc++) begin
                    @(posedge clk);
                    if (uio_oe[1:0] == 2'b11) begin
                        if (uio_out[1:0] == 2'b10) l0_j++;   // pol=1: dp=0,dm=1
                        if (uio_out[1:0] == 2'b01) l0_k++;   // pol=1: dp=1,dm=0
                        if (uio_out[1:0] == 2'b00) l0_se0++;
                    end
                    if (uio_oe[5:4] == 2'b11) begin
                        if (uio_out[5:4] == 2'b01) l1_j++;   // pol=0: dp=1,dm=0
                        if (uio_out[5:4] == 2'b10) l1_k++;   // pol=0: dp=0,dm=1
                        if (uio_out[5:4] == 2'b00) l1_se0++;
                    end
                end
                if (!l0_j || !l0_k || !l0_se0)
                    $fatal(1, "L0 swapped-pol BTU missing: J=%0d K=%0d SE0=%0d", l0_j, l0_k, l0_se0);
                if (!l1_j || !l1_k || !l1_se0)
                    $fatal(1, "L1 swapped-pol BTU missing (u_btu1.k_dm/btu1_vec): J=%0d K=%0d SE0=%0d", l1_j, l1_k, l1_se0);
            end
            wait_halt(2'b11);

            // 8B: Walking-1 TAPE prev_pins[18:0] check across all 19 bits
            chip_reset();
            ext_drv_en  = 8'hFF;
            ext_drv_val = 8'h00;
            ext_in_pins = 5'h00;
            wr32(16'h0010, 32'h0000_0002); // pulse_tape_clr
            wr32(16'h0010, {19'd0, 9'd16, 2'd3, 1'b0, 1'b1}); // arm (TRACE_MARK mode, pre-trigger loop)
            repeat (4) @(posedge clk);

            for (int b = 0; b < 8; b++) begin
                automatic logic [8:0] w0, wi, w1, w2;
                rd32(16'h0013, r0); w0 = r0[16:8];
                repeat (10) @(posedge clk);
                rd32(16'h0013, r0); wi = r0[16:8];
                if (wi !== w0) $fatal(1, "TAPE spurious write while static (uio bit %0d): %0d -> %0d", b, w0, wi);
                ext_drv_val[b] = 1'b1; repeat (4) @(posedge clk);
                rd32(16'h0013, r0); w1 = r0[16:8];
                if (w1 !== (w0 + 9'd1)) $fatal(1, "TAPE missed uio[%0d] rise: %0d -> %0d", b, w0, w1);
                ext_drv_val[b] = 1'b0; repeat (4) @(posedge clk);
                rd32(16'h0013, r0); w2 = r0[16:8];
                if (w2 !== (w0 + 9'd2)) $fatal(1, "TAPE missed uio[%0d] fall: %0d -> %0d", b, w1, w2);
            end
            for (int b = 0; b < 5; b++) begin
                automatic logic [8:0] w0, wi, w1, w2;
                rd32(16'h0013, r0); w0 = r0[16:8];
                repeat (10) @(posedge clk);
                rd32(16'h0013, r0); wi = r0[16:8];
                if (wi !== w0) $fatal(1, "TAPE spurious write while static (ui_in bit %0d): %0d -> %0d", b, w0, wi);
                ext_in_pins[b] = 1'b1; repeat (4) @(posedge clk);
                rd32(16'h0013, r0); w1 = r0[16:8];
                if (w1 !== (w0 + 9'd1)) $fatal(1, "TAPE missed ext_in[%0d] rise: %0d -> %0d", b, w0, w1);
                ext_in_pins[b] = 1'b0; repeat (4) @(posedge clk);
                rd32(16'h0013, r0); w2 = r0[16:8];
                if (w2 !== (w0 + 9'd2)) $fatal(1, "TAPE missed ext_in[%0d] fall: %0d -> %0d", b, w1, w2);
            end
            // Walk ext_out[5:0] (P8..P13) via Lane 0 SET PINS
            begin
                automatic logic [8:0] w0, w_end;
                wr32(16'h0003, 32'h0000_0000);
                wr32(16'h1000, mk_pincfg(4'd8, 4'd6, 4'd8, 4'd6, 4'd0, 4'd0, 3'd0, 1'b0, 1'b1, 1'b1));
                wr32(16'h4000, ins_set(`SET_DST_PINDIRS, 16'h003F));
                for (int b = 0; b < 6; b++) begin
                    wr32(16'h4001 + 16'(b*2), ins_set(`SET_DST_PINS, (16'd1 << b), 4'd0, 5'd3));
                    wr32(16'h4002 + 16'(b*2), ins_set(`SET_DST_PINS, 16'd0, 4'd0, 5'd3));
                end
                wr32(16'h400D, ins_sys(`SYS_SUB_HALT));
                rd32(16'h0013, r0); w0 = r0[16:8];
                wr32(16'h0001, 32'h0000_0001);
                wait_halt(2'b01);
                rd32(16'h0013, r0); w_end = r0[16:8];
                if (w_end !== (w0 + 9'd12))
                    $fatal(1, "TAPE ext_out[5:0] walk count mismatch: %0d -> %0d (exp +12)", w0, w_end);
            end

            // 8C: Non-zero-to-reset full state scrub (kills mtr_lane.v:606 reset mux faults)
            wr32(16'h0010, 32'h0000_0000); // disarm TAPE from 8B
            wr32(16'h0001, 32'h0003_0000); // stop + pulse_clear both BEFORE loading IMEM/TX FIFOs
            wr32(16'h0003, 32'h0000_0000); // L0 owns all 14 pins
            wr32(16'h1000, mk_pincfg(4'd0, 4'd14, 4'd0, 4'd14, 4'd0, 4'd0, 3'd0, 1'b0, 1'b1, 1'b1));
            wr32(16'h1100, mk_pincfg(4'd0, 4'd14, 4'd0, 4'd14, 4'd0, 4'd0, 3'd0, 1'b0, 1'b1, 1'b1));
            wr32(16'h0007, 32'h0000_00FF);
            wr32(16'h0011, 32'h0007_FFFF);
            wr32(16'h1002, 32'hDEAD_BEEF);
            wr32(16'h1102, 32'hBEEF_CAFE);
            for (int lane = 0; lane < 2; lane++) begin
                automatic logic [15:0] imem = (lane == 0) ? 16'h4000 : 16'h5000;
                wr32(imem + 16'd0, ins_fifo(`FIFO_KIND_PULL_BLK));
                wr32(imem + 16'd1, ins_out(`OUT_DST_X, 5'd0));
                wr32(imem + 16'd2, ins_set(`SET_DST_Y, 16'hFFFF));
                wr32(imem + 16'd3, ins_set(`SET_DST_FLAGS, 16'h00FF));
                wr32(imem + 16'd4, ins_set(`SET_DST_PINDIRS, 16'h3FFF));
                wr32(imem + 16'd5, ins_set(`SET_DST_PINS, 16'h3FFF));
                wr32(imem + 16'd6, ins_sys(`SYS_SUB_HALT));
            end
            wr32(16'h0001, 32'h0000_0003);
            wait_halt(2'b11);
            if (uo_out[7:2] !== 6'h3F || uio_oe !== 8'hFF)
                $fatal(1, "Pre-reset pins not driven high: uo_out[7:2]=0x%02h uio_oe=0x%02h", uo_out[7:2], uio_oe);
            // Assert rst_n=0 while every register/pin/halted flag is non-zero
            chip_reset();
            if (uo_out[7:2] !== 6'd0 || uio_oe !== 8'd0)
                $fatal(1, "Post-reset pins not zeroed: uo_out[7:2]=0x%02h uio_oe=0x%02h", uo_out[7:2], uio_oe);
            rd32(16'h0005, r0); if (r0 !== 32'd0) $fatal(1, "Post-reset 0x0005 non-zero: 0x%08h", r0);
            rd32(16'h0007, r0); if (r0 !== 32'd0) $fatal(1, "Post-reset 0x0007 non-zero: 0x%08h", r0);
            rd32(16'h0011, r0); if (r0 !== 32'd0) $fatal(1, "Post-reset 0x0011 non-zero: 0x%08h", r0);
            for (int lane = 0; lane < 2; lane++) begin
                automatic logic [15:0] base = (lane == 0) ? 16'h1000 : 16'h1100;
                rd32(base + 16'h0004, r0);
                rd32(base + 16'h0005, r1);
                rd32(base + 16'h0006, r2);
                if (r0[16:0] !== 17'd0 || r1 !== 32'd0 || r2 !== 32'd0)
                    $fatal(1, "L%0d post-reset scrub failed: st=0x%08h x=0x%08h y=0x%08h", lane, r0, r1, r2);
            end
        end
        $display("[PASS] CEX-Reg #8 — Swapped-Pol BTU, Walking-1 TAPE prev_pins[18:0], Non-Zero-to-Reset Scrub");


        // =====================================================================
        // TEST 9: Dual-Lane BTU Fractional Exact-Cycle Oracles, Experiment D
        //         +/-Bit-Rate Mismatch DPLL Resync, 64-Bit Edge-Free Drift,
        //         and Dual-Lane Manchester RX + EOP Timeout
        // =====================================================================
        begin
            // 9A: Exact reg_timer oracles for tick_frac / tick_frac_sum & tx_next_per / tx_frac_acc
            static int p_list[2]  = '{10, 21};
            static int f0_list[2] = '{8'h55, 8'hAB};
            static int f1_list[2] = '{8'hAB, 8'h55};
            for (int pass = 0; pass < 2; pass++) begin
                automatic int p_val = p_list[pass];
                automatic int fr[2];
                automatic int exp_t01[2], exp_t12[2], exp_t23[2];
                automatic int exp_x01[2], exp_x12[2];
                fr[0] = f0_list[pass];
                fr[1] = f1_list[pass];

                // Compute exact reference Bresenham sums
                for (int lane = 0; lane < 2; lane++) begin
                    automatic int acc = 0, s = 0, d01 = 0, d12 = 0, d23 = 0, x01 = 0, x12 = 0;
                    for (int k = 0; k < 25; k++) begin
                        s   = acc + fr[lane];
                        acc = s & 8'hFF;
                        if (k < 3)       d01 += p_val + (s >> 8);
                        else if (k < 9)  d12 += p_val + (s >> 8);
                        else             d23 += p_val + (s >> 8);
                        if (k < 3)       x01 += p_val + (s >> 8);
                        else if (k < 16) x12 += p_val + (s >> 8);
                    end
                    exp_t01[lane] = d01 + 1; // t0 at C0+1, t1 at C3+2
                    exp_t12[lane] = d12;     // t1 at C3+2, t2 at C9+2
                    exp_t23[lane] = d23;     // t2 at C9+2, t3 at C25+2
                    exp_x01[lane] = x01 + 1; // x0 at T0+1, x1 at T3+2
                    exp_x12[lane] = x12;     // x1 at T3+2, x2 at T16+2
                end

                // Sub-run 1: WAIT BTU_TICK exact timing
                chip_reset();
                wr32(16'h1007, {1'b0, 1'b0, 1'b0, 1'b0, 2'b00, fr[0][7:0], p_val[15:0]});
                wr32(16'h1107, {1'b0, 1'b0, 1'b0, 1'b0, 2'b00, fr[1][7:0], p_val[15:0]});
                for (int lane = 0; lane < 2; lane++) begin
                    automatic logic [15:0] imem = (lane == 0) ? 16'h4000 : 16'h5000;
                    wr32(imem + 16'd0,  ins_sys(`SYS_SUB_BTU_CTL, 4'd0));
                    wr32(imem + 16'd1,  ins_set(`SET_DST_TIMER, 16'hFFFF));
                    wr32(imem + 16'd2,  ins_wait(1'b1, `WAIT_SRC_BTU_TICK, 5'd0));
                    wr32(imem + 16'd3,  ins_mov(`MOV_REG_X, `MOV_MOP_NONE, `MOV_REG_TIMER));
                    wr32(imem + 16'd4,  ins_in(`IN_SRC_X, 5'd0));
                    wr32(imem + 16'd5,  ins_fifo(`FIFO_KIND_PUSH_NB));
                    wr32(imem + 16'd6,  ins_set(`SET_DST_Y, 16'd2));  // 3 ticks
                    wr32(imem + 16'd7,  ins_wait(1'b1, `WAIT_SRC_BTU_TICK, 5'd0));
                    wr32(imem + 16'd8,  ins_jmp(`JMP_COND_Y_DEC_NZ, 5'd0, 9'd7));
                    wr32(imem + 16'd9,  ins_mov(`MOV_REG_X, `MOV_MOP_NONE, `MOV_REG_TIMER));
                    wr32(imem + 16'd10, ins_in(`IN_SRC_X, 5'd0));
                    wr32(imem + 16'd11, ins_fifo(`FIFO_KIND_PUSH_NB));
                    wr32(imem + 16'd12, ins_set(`SET_DST_Y, 16'd5));  // 6 ticks
                    wr32(imem + 16'd13, ins_wait(1'b1, `WAIT_SRC_BTU_TICK, 5'd0));
                    wr32(imem + 16'd14, ins_jmp(`JMP_COND_Y_DEC_NZ, 5'd0, 9'd13));
                    wr32(imem + 16'd15, ins_mov(`MOV_REG_X, `MOV_MOP_NONE, `MOV_REG_TIMER));
                    wr32(imem + 16'd16, ins_in(`IN_SRC_X, 5'd0));
                    wr32(imem + 16'd17, ins_fifo(`FIFO_KIND_PUSH_NB));
                    wr32(imem + 16'd18, ins_set(`SET_DST_Y, 16'd15)); // 16 ticks
                    wr32(imem + 16'd19, ins_wait(1'b1, `WAIT_SRC_BTU_TICK, 5'd0));
                    wr32(imem + 16'd20, ins_jmp(`JMP_COND_Y_DEC_NZ, 5'd0, 9'd19));
                    wr32(imem + 16'd21, ins_mov(`MOV_REG_X, `MOV_MOP_NONE, `MOV_REG_TIMER));
                    wr32(imem + 16'd22, ins_in(`IN_SRC_X, 5'd0));
                    wr32(imem + 16'd23, ins_fifo(`FIFO_KIND_PUSH_NB));
                    wr32(imem + 16'd24, ins_sys(`SYS_SUB_HALT));
                end
                wr32(16'h0001, 32'h0000_0003);
                wait_halt(2'b11);
                for (int lane = 0; lane < 2; lane++) begin
                    automatic logic [15:0] rxf = (lane == 0) ? 16'h1003 : 16'h1103;
                    rd32(rxf, r0); rd32(rxf, r1); rd32(rxf, r2); rd32(rxf, r3);
                    if (int'(r0 - r1) !== exp_t01[lane] || int'(r1 - r2) !== exp_t12[lane] || int'(r2 - r3) !== exp_t23[lane])
                        $fatal(1, "L%0d BTU tick_frac mismatch pass=%0d: got=(%0d,%0d,%0d) exp=(%0d,%0d,%0d)",
                               lane, pass, int'(r0-r1), int'(r1-r2), int'(r2-r3),
                               exp_t01[lane], exp_t12[lane], exp_t23[lane]);
                end

                // Sub-run 2: TXB exact slot timing (tx_next_per & tx_frac_acc)
                chip_reset();
                wr32(16'h0003, 32'h0000_00F0);
                wr32(16'h1000, mk_pincfg(4'd0, 4'd2, 4'd0, 4'd2, 4'd0, 4'd2, 3'd0, 1'b0, 1'b1, 1'b1));
                wr32(16'h1100, mk_pincfg(4'd4, 4'd2, 4'd4, 4'd2, 4'd4, 4'd6, 3'd0, 1'b0, 1'b1, 1'b1));
                wr32(16'h1007, {1'b0, 1'b0, 1'b0, 1'b0, 2'b00, fr[0][7:0], p_val[15:0]});
                wr32(16'h1107, {1'b0, 1'b0, 1'b0, 1'b0, 2'b00, fr[1][7:0], p_val[15:0]});
                for (int lane = 0; lane < 2; lane++) begin
                    automatic logic [15:0] imem = (lane == 0) ? 16'h4000 : 16'h5000;
                    wr32(imem + 16'd0,  ins_sys(`SYS_SUB_BTU_CTL, 4'd0));
                    wr32(imem + 16'd1,  ins_sys(`SYS_SUB_BTU_CTL, 4'd1));
                    wr32(imem + 16'd2,  ins_set(`SET_DST_TIMER, 16'hFFFF));
                    wr32(imem + 16'd3,  ins_txb(`TXB_SRC_ONE, 4'b0000));
                    wr32(imem + 16'd4,  ins_mov(`MOV_REG_X, `MOV_MOP_NONE, `MOV_REG_TIMER));
                    wr32(imem + 16'd5,  ins_in(`IN_SRC_X, 5'd0));
                    wr32(imem + 16'd6,  ins_fifo(`FIFO_KIND_PUSH_NB));
                    wr32(imem + 16'd7,  ins_set(`SET_DST_Y, 16'd2));  // 3 more TXBs
                    wr32(imem + 16'd8,  ins_txb(`TXB_SRC_ZERO, 4'b0000));
                    wr32(imem + 16'd9,  ins_jmp(`JMP_COND_Y_DEC_NZ, 5'd0, 9'd8));
                    wr32(imem + 16'd10, ins_mov(`MOV_REG_X, `MOV_MOP_NONE, `MOV_REG_TIMER));
                    wr32(imem + 16'd11, ins_in(`IN_SRC_X, 5'd0));
                    wr32(imem + 16'd12, ins_fifo(`FIFO_KIND_PUSH_NB));
                    wr32(imem + 16'd13, ins_set(`SET_DST_Y, 16'd12)); // 13 more TXBs
                    wr32(imem + 16'd14, ins_txb(`TXB_SRC_ONE, 4'b0000));
                    wr32(imem + 16'd15, ins_jmp(`JMP_COND_Y_DEC_NZ, 5'd0, 9'd14));
                    wr32(imem + 16'd16, ins_mov(`MOV_REG_X, `MOV_MOP_NONE, `MOV_REG_TIMER));
                    wr32(imem + 16'd17, ins_in(`IN_SRC_X, 5'd0));
                    wr32(imem + 16'd18, ins_fifo(`FIFO_KIND_PUSH_NB));
                    wr32(imem + 16'd19, ins_sys(`SYS_SUB_BTU_CTL, 4'd2));
                    wr32(imem + 16'd20, ins_sys(`SYS_SUB_HALT));
                end
                wr32(16'h0001, 32'h0000_0003);
                wait_halt(2'b11);
                for (int lane = 0; lane < 2; lane++) begin
                    automatic logic [15:0] rxf = (lane == 0) ? 16'h1003 : 16'h1103;
                    rd32(rxf, r0); rd32(rxf, r1); rd32(rxf, r2);
                    if (int'(r0 - r1) !== exp_x01[lane] || int'(r1 - r2) !== exp_x12[lane])
                        $fatal(1, "L%0d BTU tx_next_per mismatch pass=%0d: got=(%0d,%0d) exp=(%0d,%0d)",
                               lane, pass, int'(r0-r1), int'(r1-r2), exp_x01[lane], exp_x12[lane]);
                end
            end

            // 9B: Experiment D +/-Bit-Rate Mismatch DPLL Resync (kills rx_do_resync & rx_nrz_ph on both lanes)
            // Sender drives 32'hA569_965A at nominal 60 cyc/bit; RX sweeps -6.7%, -3%, +3%, +6.7%, and ph=0 auto-half
            begin
                static int d_per[5] = '{56,  58,  61,  64,  64};
                static int d_frc[5] = '{ 0,  51, 205,   0,   0};
                static int d_ph[5]  = '{28,  29,  31,  32,   0};
                static logic [31:0] pat32 = 32'hA569_965A;
                for (int idx = 0; idx < 5; idx++) begin
                    chip_reset();
                    wr32(16'h0003, 32'h0000_00F0);
                    wr32(16'h1000, mk_pincfg(4'd0, 4'd2, 4'd0, 4'd2, 4'd0, 4'd2, 3'd0, 1'b0, 1'b1, 1'b1));
                    wr32(16'h1100, mk_pincfg(4'd4, 4'd2, 4'd4, 4'd2, 4'd4, 4'd6, 3'd0, 1'b0, 1'b1, 1'b1));
                    // NRZ (2'b00), pol=0 (idle j_dp=1), diff_en=0
                    wr32(16'h1007, {1'b0, 1'b0, 1'b0, 1'b0, 2'b00, d_frc[idx][7:0], d_per[idx][15:0]});
                    wr32(16'h1008, {d_ph[idx][15:0], 3'd0});
                    wr32(16'h1107, {1'b0, 1'b0, 1'b0, 1'b0, 2'b00, d_frc[idx][7:0], d_per[idx][15:0]});
                    wr32(16'h1108, {d_ph[idx][15:0], 3'd0});
                    for (int lane = 0; lane < 2; lane++) begin
                        automatic logic [15:0] imem = (lane == 0) ? 16'h4000 : 16'h5000;
                        wr32(imem + 16'd0, ins_sys(`SYS_SUB_BTU_CTL, 4'd0));
                        wr32(imem + 16'd1, ins_sys(`SYS_SUB_BTU_CTL, 4'd3)); // rx_arm
                        wr32(imem + 16'd2, ins_rxb(`RXB_DST_NULL, 4'b0000)); // discard start bit
                        wr32(imem + 16'd3, ins_set(`SET_DST_Y, 16'd31));
                        wr32(imem + 16'd4, ins_rxb(`RXB_DST_ISR, 4'b0000));
                        wr32(imem + 16'd5, ins_jmp(`JMP_COND_Y_DEC_NZ, 5'd0, 9'd4));
                        wr32(imem + 16'd6, ins_fifo(`FIFO_KIND_PUSH_NB));
                        wr32(imem + 16'd7, ins_sys(`SYS_SUB_HALT));
                    end
                    ext_drv_en  = 8'h11; // P0 & P4
                    ext_drv_val = 8'h11; // idle high
                    wr32(16'h0001, 32'h0000_0003);
                    repeat (30) @(posedge clk);
                    // Start bit (0) for 60 cycles
                    ext_drv_val = 8'h00;
                    repeat (60) @(posedge clk);
                    // 32 data bits LSB-first at 60 cycles/bit
                    for (int b = 0; b < 32; b++) begin
                        ext_drv_val[0] = pat32[b];
                        ext_drv_val[4] = pat32[b];
                        repeat (60) @(posedge clk);
                    end
                    ext_drv_val = 8'h11;
                    wait_halt(2'b11);
                    rd32(16'h1003, r0);
                    rd32(16'h1103, r1);
                    if (r0 !== pat32 || r1 !== pat32)
                        $fatal(1, "Exp-D DPLL mismatch idx=%0d (per=%0d frac=%0d ph=%0d): L0=0x%08h L1=0x%08h exp=0x%08h",
                               idx, d_per[idx], d_frc[idx], d_ph[idx], r0, r1, pat32);
                end
            end

            // 9C: 64-Bit Edge-Free Fractional Drift (kills rx_fsum / rx_frac_acc / rx_eff_per on both lanes)
            begin
                static int fr_list[2] = '{8'hAA, 8'h55};
                static logic [15:0] tail16 = 16'hA569;
                for (int fp = 0; fp < 2; fp++) begin
                    automatic int fval = fr_list[fp];
                    automatic int acc = 0, s = 0, bit_cyc = 0;
                    chip_reset();
                    wr32(16'h0003, 32'h0000_00F0);
                    wr32(16'h1000, mk_pincfg(4'd0, 4'd2, 4'd0, 4'd2, 4'd0, 4'd2, 3'd0, 1'b0, 1'b1, 1'b1));
                    wr32(16'h1100, mk_pincfg(4'd4, 4'd2, 4'd4, 4'd2, 4'd4, 4'd6, 3'd0, 1'b0, 1'b1, 1'b1));
                    wr32(16'h1007, {1'b0, 1'b0, 1'b0, 1'b0, 2'b00, fval[7:0], 16'd6});
                    wr32(16'h1008, {16'd3, 3'd0});
                    wr32(16'h1107, {1'b0, 1'b0, 1'b0, 1'b0, 2'b00, fval[7:0], 16'd6});
                    wr32(16'h1108, {16'd3, 3'd0});
                    for (int lane = 0; lane < 2; lane++) begin
                        automatic logic [15:0] imem = (lane == 0) ? 16'h4000 : 16'h5000;
                        wr32(imem + 16'd0, ins_sys(`SYS_SUB_BTU_CTL, 4'd0));
                        wr32(imem + 16'd1, ins_sys(`SYS_SUB_BTU_CTL, 4'd3));
                        wr32(imem + 16'd2, ins_set(`SET_DST_Y, 16'd47));     // discard 48 zeros
                        wr32(imem + 16'd3, ins_rxb(`RXB_DST_NULL, 4'b0000));
                        wr32(imem + 16'd4, ins_jmp(`JMP_COND_Y_DEC_NZ, 5'd0, 9'd3));
                        wr32(imem + 16'd5, ins_set(`SET_DST_Y, 16'd31));     // capture 16 zeros + tail16
                        wr32(imem + 16'd6, ins_rxb(`RXB_DST_ISR, 4'b0000));
                        wr32(imem + 16'd7, ins_jmp(`JMP_COND_Y_DEC_NZ, 5'd0, 9'd6));
                        wr32(imem + 16'd8, ins_fifo(`FIFO_KIND_PUSH_NB));
                        wr32(imem + 16'd9, ins_sys(`SYS_SUB_HALT));
                    end
                    ext_drv_en  = 8'h11;
                    ext_drv_val = 8'h11; // idle high
                    wr32(16'h0001, 32'h0000_0003);
                    repeat (20) @(posedge clk);
                    // Drive 64 edge-free 0s + 16 tail bits using exact Bresenham (6 + frac/256)
                    for (int b = 0; b < 80; b++) begin
                        automatic logic bv = (b < 64) ? 1'b0 : tail16[b - 64];
                        s       = acc + fval;
                        acc     = s & 8'hFF;
                        bit_cyc = 6 + (s >> 8);
                        ext_drv_val[0] = bv;
                        ext_drv_val[4] = bv;
                        repeat (bit_cyc) @(posedge clk);
                    end
                    ext_drv_val = 8'h11;
                    wait_halt(2'b11);
                    rd32(16'h1003, r0);
                    rd32(16'h1103, r1);
                    if (r0 !== {tail16, 16'h0000} || r1 !== {tail16, 16'h0000})
                        $fatal(1, "BTU rx_fsum 64b drift mismatch frac=0x%02h: L0=0x%08h L1=0x%08h exp=0x%08h",
                               fval, r0, r1, {tail16, 16'h0000});
                end
            end

            // 9D: Dual-Lane Manchester RX + Idle Timeout EOP (kills rx_manch_hit / rx_manch_tmo / btu_eop on L0 & L1)
            chip_reset();
            wr32(16'h0003, 32'h0000_00F0);
            wr32(16'h1000, mk_pincfg(4'd0, 4'd2, 4'd0, 4'd2, 4'd0, 4'd2, 3'd0, 1'b0, 1'b1, 1'b1));
            wr32(16'h1100, mk_pincfg(4'd4, 4'd2, 4'd4, 4'd2, 4'd4, 4'd6, 3'd0, 1'b0, 1'b1, 1'b1));
            // L0 pol=0, L1 pol=1, Manchester (2'b11), period=8
            wr32(16'h1007, {1'b0, 1'b0, 1'b0, 1'b0, 2'b11, 8'h00, 16'd8}); wr32(16'h1008, 32'd0);
            wr32(16'h1107, {1'b0, 1'b0, 1'b0, 1'b1, 2'b11, 8'h00, 16'd8}); wr32(16'h1108, 32'd0);
            for (int lane = 0; lane < 2; lane++) begin
                automatic logic [15:0] imem = (lane == 0) ? 16'h4000 : 16'h5000;
                wr32(imem + 16'd0, ins_sys(`SYS_SUB_BTU_CTL, 4'd0));
                wr32(imem + 16'd1, ins_sys(`SYS_SUB_BTU_CTL, 4'd3));
                wr32(imem + 16'd2, ins_set(`SET_DST_Y, 16'd3));
                wr32(imem + 16'd3, ins_rxb(`RXB_DST_ISR, 4'b0000));
                wr32(imem + 16'd4, ins_jmp(`JMP_COND_Y_DEC_NZ, 5'd0, 9'd3));
                wr32(imem + 16'd5, ins_fifo(`FIFO_KIND_PUSH_NB));
                wr32(imem + 16'd6, ins_jmp(`JMP_COND_EOP, 5'd0, 9'd8));
                wr32(imem + 16'd7, ins_jmp(`JMP_COND_ALWAYS, 5'd0, 9'd6));
                wr32(imem + 16'd8, ins_sys(`SYS_SUB_HALT));
            end
            ext_drv_en  = 8'h11;
            ext_drv_val = 8'h01; // L0 idle=1 (pol=0), L1 idle=0 (pol=1)
            wr32(16'h0001, 32'h0000_0003);
            repeat (16) @(posedge clk);
            begin
                static logic [3:0] mb = 4'b1001;
                for (int bi = 0; bi < 4; bi++) begin
                    ext_drv_val[0] = mb[bi];
                    ext_drv_val[4] = mb[bi] ^ 1'b1;
                    repeat (4) @(posedge clk);
                    ext_drv_val[0] = ~mb[bi];
                    ext_drv_val[4] = mb[bi];
                    repeat (4) @(posedge clk);
                end
            end
            // Hold line static so rx_manch_tmo fires btu_eop on both lanes
            repeat (24) @(posedge clk);
            wait_halt(2'b11);
            rd32(16'h1003, r0); rd32(16'h1004, s0);
            rd32(16'h1103, r1); rd32(16'h1104, s1);
            if (r0[31:28] !== 4'b1001 || !s0[25])
                $fatal(1, "L0 Manchester RX/EOP mismatch: r0=0x%08h st=0x%08h", r0, s0);
            if (r1[31:28] !== 4'b1001 || !s1[25])
                $fatal(1, "L1 Manchester RX/EOP mismatch: r1=0x%08h st=0x%08h", r1, s1);
        end
        $display("[PASS] CEX-Reg #9 — BTU Exact Bresenham Oracles, Exp-D +/-Bitrate DPLL Resync, 64b Drift, Manch EOP");

        $display("=== ALL CEX-REGRESSION TESTS PASSED (9/9) ===");
        $finish;
    end
endmodule
`default_nettype wire

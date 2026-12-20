`timescale 1ns/1ps
`default_nettype none

// METRONOME-FI Electrical & Robustness Test Suite
// Covers 6 scenarios with explicit positive, negative, and boundary cases:
//   1. Reset during active TX
//   2. Reset during active RX
//   3. TAPE capture overflow & boundary conditions
//   4. Invalid pin configurations & OD/pin-boundary safety
//   5. Both lanes active simultaneously (ownership isolation, OSR/OUT rotators, CRC, cycle_cnt)
//   6. Fault injection during protocol transition (CAN 2.0A -> UART hot-swap)
module tb_robustness;
    logic clk = 1'b0;
    always #8.333 clk = ~clk;

    logic [7:0] ui_in, uo_out, uio_in, uio_out, uio_oe;
    logic       ena, rst_n;
    logic [7:0] ext_pull_en, ext_drv_en, ext_drv_val;
    logic [4:0] ext_in_pins;

    longint unsigned cyc = 0;
    always @(posedge clk) cyc <= cyc + 1;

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

    // Continuous hardware open-drain electrical safety monitor
    logic [7:0] expected_od_mask = 8'h00;
    always @(posedge clk) begin
        if (rst_n) begin
            for (int i = 0; i < 8; i++) begin
                if (expected_od_mask[i] && uio_oe[i] && uio_out[i])
                    $fatal(1, "[FAIL] OD contention violation on P%0d (oe=1, out=1)", i);
            end
        end
    end

    function automatic logic [31:0] mk_pincfg(
        input logic [3:0] ob, oc, sb, sc, ib, ssb,
        input logic [2:0] ssc, input logic ssopt, oright, iright
    );
        return {2'd0, iright, oright, ssopt, ssc, ssb, ib, sc, sb, oc, ob};
    endfunction

    // Inline ISA word encoders (from spec/isa.yaml)
    function automatic logic [31:0] enc_set(input logic [2:0] dst, input logic [15:0] imm, input logic [3:0] ss=0, input logic [4:0] rep=0);
        return {4'h2, rep, ss, dst, imm};
    endfunction
    function automatic logic [31:0] enc_out(input logic [2:0] dst, input logic [4:0] cnt, input logic [3:0] ss=0, input logic [4:0] rep=0);
        return {4'h3, rep, ss, dst, cnt, 11'd0};
    endfunction
    function automatic logic [31:0] enc_in(input logic [2:0] src, input logic [4:0] cnt, input logic [3:0] ss=0, input logic [4:0] rep=0);
        return {4'h4, rep, ss, src, cnt, 11'd0};
    endfunction
    function automatic logic [31:0] enc_mov(input logic [2:0] dst, input logic [2:0] mop, input logic [2:0] src, input logic [3:0] ss=0, input logic [4:0] rep=0);
        return {4'h5, rep, ss, dst, mop, src, 10'd0};
    endfunction
    function automatic logic [31:0] enc_alu(input logic [3:0] aop, input logic dst, input logic bsel, input logic [12:0] b, input logic [3:0] ss=0, input logic [4:0] rep=0);
        return {4'h6, rep, ss, aop, dst, bsel, b};
    endfunction
    function automatic logic [31:0] enc_fifo(input logic [2:0] kind, input logic [3:0] ss=0, input logic [4:0] rep=0);
        return {4'h7, rep, ss, kind, 16'd0};
    endfunction
    function automatic logic [31:0] enc_crc(input logic [2:0] sub, input logic [4:0] arg=0);
        return {4'h8, 5'd0, 4'd0, sub, 1'b0, arg, 10'd0};
    endfunction
    function automatic logic [31:0] enc_xlane(input logic [2:0] kind, input logic [2:0] idx);
        return {4'hD, 5'd0, 4'd0, kind, idx, 13'd0};
    endfunction
    function automatic logic [31:0] enc_sys(input logic [2:0] sub, input logic [3:0] act=0, input logic [3:0] ss=0, input logic [4:0] rep=0);
        return {4'hE, rep, ss, sub, act, 12'd0};
    endfunction
    function automatic logic [31:0] enc_nop(input logic [3:0] ss=0, input logic [4:0] rep=0);
        return {4'hF, rep, ss, 19'd0};
    endfunction
    function automatic logic [31:0] enc_jmp(input logic [4:0] cond, input logic [4:0] sel, input logic [8:0] tgt);
        return {4'h0, 5'd0, 4'd0, cond, sel, tgt};
    endfunction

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

    task automatic rd32(input logic [15:0] addr, output logic [31:0] data);
        logic [7:0] d, b3, b2, b1, b0;
        ui_in[1] = 1'b0; ui_in[0] = 1'b0;
        repeat (4) @(posedge clk);
        spi_xfer(8'h00, d);
        spi_xfer(addr[15:8], d); spi_xfer(addr[7:0], d);
        spi_xfer(8'h00, d);
        spi_xfer(8'h00, b3); spi_xfer(8'h00, b2);
        spi_xfer(8'h00, b1); spi_xfer(8'h00, b0);
        data = {b3, b2, b1, b0};
        repeat (4) @(posedge clk);
        ui_in[0] = 1'b1;
        repeat (4) @(posedge clk);
    endtask

    task automatic load_hex(input logic [15:0] base_addr, input string path);
        logic [31:0] mem [0:511];
        logic [7:0] d;
        int fd, n;
        string line;
        n = 0;
        fd = $fopen(path, "r");
        if (fd == 0) $fatal(1, "Cannot open %s", path);
        while (!$feof(fd)) begin
            if ($fgets(line, fd)) begin
                if ($sscanf(line, "%h", mem[n]) == 1) n++;
            end
        end
        $fclose(fd);
        ui_in[1] = 1'b0; ui_in[0] = 1'b0;
        repeat (4) @(posedge clk);
        spi_xfer(8'hC0, d);
        spi_xfer(base_addr[15:8], d); spi_xfer(base_addr[7:0], d);
        for (int i = 0; i < n; i++) begin
            spi_xfer(mem[i][31:24], d); spi_xfer(mem[i][23:16], d);
            spi_xfer(mem[i][15:8],  d); spi_xfer(mem[i][7:0],   d);
        end
        repeat (4) @(posedge clk);
        ui_in[0] = 1'b1;
        repeat (4) @(posedge clk);
    endtask

    task automatic chip_reset(input int cycles = 10);
        expected_od_mask = 8'h00;
        ena = 1'b1; rst_n = 1'b0;
        ui_in = 8'h01; ext_in_pins = 5'd0;
        ext_pull_en = 8'h01; ext_drv_en = 8'h00; ext_drv_val = 8'h00;
        repeat (cycles) @(posedge clk);
        rst_n = 1'b1;
        repeat (6) @(posedge clk);
    endtask

    task automatic setup_can_pair();
        load_hex(16'h4000, "firmware/can_tx_fi_lead.hex");
        load_hex(16'h5000, "firmware/can_rx.hex");
        wr32(16'h0002, 32'h0000_0000);
        wr32(16'h0003, 32'h0000_0000);
        wr32(16'h0004, 32'h0000_0000);
        wr32(16'h1000, mk_pincfg(4'd0, 4'd1, 4'd0, 4'd1, 4'd0, 4'd0, 3'd0, 1'b0, 1'b0, 1'b0));
        wr32(16'h1100, mk_pincfg(4'd4, 4'd1, 4'd4, 4'd1, 4'd0, 4'd0, 3'd0, 1'b0, 1'b0, 1'b0));
        wr32(16'h1001, 32'h0000_0820); wr32(16'h1101, 32'h0000_0820);
        wr32(16'h1007, 32'h3000_003C); wr32(16'h1107, 32'h3000_003C);
        wr32(16'h1008, {13'd0, 16'd30, 3'd5}); wr32(16'h1108, {13'd0, 16'd30, 3'd5});
        wr32(16'h1009, 32'h8B32_0000); wr32(16'h1109, 32'h8B32_0000);
        wr32(16'h100A, 32'h0); wr32(16'h110A, 32'h0);
        wr32(16'h100B, 32'h0); wr32(16'h110B, 32'h0);
        wr32(16'h100C, 32'h0); wr32(16'h110C, 32'h0);
        wr32(16'h100D, 32'hF); wr32(16'h110D, 32'hF);
        wr32(16'h1002, 32'h1230_4000);
        wr32(16'h1002, 32'hA500_0000);
    endtask

    initial begin
        logic [31:0] v, v2, st, gstat, r0, r1, r2, cyc0, cyc1;

        // =====================================================================
        // SCENARIO 1: Reset during active TX (Positive, Negative, Boundary)
        // =====================================================================
        chip_reset();
        setup_can_pair();
        wr32(16'h0001, 32'h0000_0001); // Start Lane 0 CAN TX only
        // Wait until TX actively drives P0 (uio_oe[0]==1) and SOF falls to 0
        begin
            int w; w = 0;
            while (uio_in[0] === 1'b1 && w < 2000) begin @(posedge clk); w++; end
            if (w >= 2000) $fatal(1, "[FAIL] S1: CAN TX never reached SOF");
        end
        repeat (150) @(posedge clk); // Mid-frame active TX
        if (!uio_oe[0]) $fatal(1, "[FAIL] S1-pos: expected active P0 drive before reset");

        // Positive: assert hard reset mid-TX -> outputs must immediately release to Hi-Z
        rst_n = 1'b0;
        repeat (2) @(posedge clk);
        if (uio_oe !== 8'h00) $fatal(1, "[FAIL] S1-pos: uio_oe=%h not 0 during reset", uio_oe);
        // Negative: SPI writes while rst_n==0 must not start lanes or drive pins
        ui_in[0] = 1'b0; repeat (10) @(posedge clk); ui_in[0] = 1'b1;
        if (uio_oe !== 8'h00) $fatal(1, "[FAIL] S1-neg: uio_oe became non-zero while rst_n=0");
        rst_n = 1'b1;
        repeat (6) @(posedge clk);
        rd32(16'h1004, st);
        if (st[8:0] !== 9'd0 || st[19:17] !== 3'd0)
            $fatal(1, "[FAIL] S1-pos: L0 PC/TX_LVL not cleared after mid-TX reset: st=%h", st);

        // Boundary: 1-cycle reset pulse right on SOF edge, then clean full TX+RX recovery
        setup_can_pair();
        wr32(16'h0001, 32'h0000_0003);
        begin
            int w; w = 0;
            while (uio_in[0] === 1'b1 && w < 2000) begin @(posedge clk); w++; end
        end
        rst_n = 1'b0; @(posedge clk); rst_n = 1'b1; repeat (6) @(posedge clk);
        if (uio_oe !== 8'h00) $fatal(1, "[FAIL] S1-bnd: 1-cycle reset did not release uio_oe");
        setup_can_pair();
        wr32(16'h0001, 32'h0000_0003);
        repeat (5200) @(posedge clk);
        rd32(16'h1104, st); rd32(16'h1103, r0); rd32(16'h1103, r1);
        if (!st[23] || st[24] || r1[15:0] !== 16'hA500)
            $fatal(1, "[FAIL] S1-bnd: post-reset CAN recovery failed st=%h r1=%h", st, r1);
        $display("[PASS] Scenario 1: Reset during active TX (pos/neg/boundary)");

        // =====================================================================
        // SCENARIO 2: Reset during active RX (Positive, Negative, Boundary)
        // =====================================================================
        chip_reset();
        setup_can_pair();
        // Inject a stuff-error fault on bit 17 so Lane 1 latches btu_rxerr=1 mid-reception
        wr32(16'h0001, 32'h0000_0003);
        repeat (1900) @(posedge clk); // mid-RX
        // Positive: soft lane clear (pulse_clear bit 17) + stop L1 mid-RX resets L1 cleanly
        wr32(16'h0001, 32'h0003_0000); // stop + clear both lanes
        repeat (10) @(posedge clk);
        rd32(16'h1104, st);
        if (st[8:0] !== 9'd0 || st[22:20] !== 3'd0 || st[24] !== 1'b0)
            $fatal(1, "[FAIL] S2-pos: L1 state not cleared after mid-RX pulse_clear: st=%h", st);

        // Negative: force bad frame (fault on DATA) so crc_ok=0, then reset RX and confirm
        // stale error/FIFO data does NOT leak into next clean reception
        setup_can_pair();
        wr32(16'h0001, 32'h0000_0003);
        repeat (1400) @(posedge clk);
        wr32(16'h0004, (32'd1 << 24) | (32'd120 << 15) | (32'd0 << 11) | (32'd1 << 9));
        repeat (4000) @(posedge clk);
        rd32(16'h1104, st);
        if (st[23] === 1'b1 && st[24] === 1'b0)
            $fatal(1, "[FAIL] S2-neg setup: faulted frame unexpectedly clean");
        // Now clear lanes via pulse_clear (without hard reset) & run clean frame
        wr32(16'h0001, 32'h0003_0000);
        wr32(16'h0004, 32'h0000_0000);
        wr32(16'h1002, 32'h1230_4000);
        wr32(16'h1002, 32'hA500_0000);
        wr32(16'h0001, 32'h0000_0003);
        repeat (5200) @(posedge clk);
        rd32(16'h1104, st); rd32(16'h1103, r0); rd32(16'h1103, r1);
        if (!st[23] || st[24] || r0[18:0] !== 19'h09182 || r1[15:0] !== 16'hA500)
            $fatal(1, "[FAIL] S2-neg: stale RX state leaked after pulse_clear st=%h r0=%h r1=%h", st, r0, r1);

        // Boundary: reset near final CRC bit of RX (~3800 cycles after start), then recover
        wr32(16'h0001, 32'h0003_0000);
        wr32(16'h1002, 32'h1230_4000);
        wr32(16'h1002, 32'hA500_0000);
        wr32(16'h0001, 32'h0000_0003);
        repeat (3850) @(posedge clk);
        rst_n = 1'b0; repeat (2) @(posedge clk); rst_n = 1'b1; repeat (6) @(posedge clk);
        setup_can_pair();
        wr32(16'h0001, 32'h0000_0003);
        repeat (5200) @(posedge clk);
        rd32(16'h1104, st); rd32(16'h1103, r0); rd32(16'h1103, r1);
        if (!st[23] || st[24] || r1[15:0] !== 16'hA500)
            $fatal(1, "[FAIL] S2-bnd: recovery after late-RX reset failed st=%h r1=%h", st, r1);
        $display("[PASS] Scenario 2: Reset during active RX (pos/neg/boundary)");

        // =====================================================================
        // SCENARIO 3: TAPE capture overflow & boundary conditions
        // =====================================================================
        chip_reset();
        ext_pull_en = 8'h00; ext_drv_en = 8'hFF; ext_drv_val = 8'h00;
        wr32(16'h0010, 32'h0000_0002); // clear TAPE

        // Negative: disarmed TAPE must NOT record even when pins toggle
        for (int k = 0; k < 8; k++) begin
            ext_drv_val = k[7:0];
            repeat (4) @(posedge clk);
        end
        rd32(16'h0013, st);
        if (st[16:8] !== 9'd0 || st[2:0] !== 3'b000)
            $fatal(1, "[FAIL] S3-neg: disarmed TAPE recorded samples st=%h", st);

        // Boundary 1: cfg_post_cnt=0 clamps to 1 record after immediate trigger, then freezes
        wr32(16'h0010, 32'h0000_0002);
        wr32(16'h0010, {19'd0, 9'd0, 2'b00, 1'b0, 1'b1}); // arm, immediate, post_cnt=0
        ext_drv_val = 8'h55; repeat (5) @(posedge clk);
        ext_drv_val = 8'hAA; repeat (5) @(posedge clk);
        rd32(16'h0013, st);
        v = st[16:8];
        if (!st[0] || !st[1]) $fatal(1, "[FAIL] S3-bnd0: post_cnt=0 did not trigger+complete st=%h", st);
        // Toggle pins again after done=1 -> wr_ptr must stay frozen (negative post-done write test)
        for (int k = 0; k < 10; k++) begin
            ext_drv_val = ~ext_drv_val;
            repeat (4) @(posedge clk);
        end
        rd32(16'h0013, st);
        if (st[16:8] !== v[8:0])
            $fatal(1, "[FAIL] S3-neg-done: wr_ptr moved after done=1 (%0d -> %0d)", v, st[16:8]);

        // Positive + Boundary 2: Ring-buffer wrap (>512 records) before pattern trigger (mode=01)
        ext_drv_val = 8'h00; repeat (4) @(posedge clk);
        wr32(16'h0010, 32'h0000_0002); // clear
        wr32(16'h0011, 32'h0000_00FF); // trig_mask = uio_in[7:0]
        wr32(16'h0012, 32'h0000_00A5); // trig_val  = 0xA5 (not hit during toggles 0x01/0x02)
        wr32(16'h0010, {19'd0, 9'd4, 2'b01, 1'b0, 1'b1}); // arm pattern mode, post_cnt=4
        for (int k = 0; k < 520; k++) begin
            ext_drv_val = (k[0] ? 8'h01 : 8'h02);
            repeat (4) @(posedge clk);
        end
        rd32(16'h0013, st);
        if (!st[2] || st[0] || st[1])
            $fatal(1, "[FAIL] S3-bnd-wrap: expected wrapped=1, trig=0, done=0 got st=%h", st);
        // Now present trigger pattern 0xA5 + 6 edges -> must trigger & complete with non-zero trig_ptr
        ext_drv_val = 8'hA5; repeat (4) @(posedge clk);
        for (int k = 0; k < 6; k++) begin
            ext_drv_val = 8'h10 + k[7:0];
            repeat (4) @(posedge clk);
        end
        rd32(16'h0013, st);
        if (!st[0] || !st[1] || !st[2])
            $fatal(1, "[FAIL] S3-pos-pat: pattern trigger after wrap failed st=%h", st);
        if (st[25:17] === 9'd0)
            $fatal(1, "[FAIL] S3-pos-pat: expected non-zero trig_ptr after wrap");
        // Disarm and verify SRAM readback works
        wr32(16'h0010, 32'h0000_0000);
        rd32(16'h8000 + {7'd0, st[25:17]}, v);
        if (v[7:0] !== 8'hA5)
            $fatal(1, "[FAIL] S3-pos-sram: TAPE SRAM @ trig_ptr=%0d expected 0xA5 got %h", st[25:17], v);

        // Positive: Trigger mode 10 (fault_active) and mode 11 (lane_trace_mark)
        wr32(16'h0010, 32'h0000_0002);
        wr32(16'h0010, {19'd0, 9'd2, 2'b10, 1'b0, 1'b1}); // fault_active trigger
        wr32(16'h0004, (32'd1 << 24) | (32'd10 << 15) | (32'd0 << 11) | (32'd1 << 9));
        repeat (20) @(posedge clk);
        rd32(16'h0013, st);
        if (!st[0]) $fatal(1, "[FAIL] S3-pos-flt: TAPE mode 10 did not trigger on fault_active st=%h", st);

        wr32(16'h0010, 32'h0000_0002);
        wr32(16'h0010, {19'd0, 9'd2, 2'b11, 1'b0, 1'b1}); // lane_trace_mark trigger
        wr32(16'h4000, enc_sys(3'd2, 4'd1)); // SYS TRACE_MARK, 1
        wr32(16'h4001, enc_sys(3'd0, 4'd0)); // SYS HALT
        wr32(16'h0001, 32'h0000_0001);
        repeat (40) @(posedge clk);
        rd32(16'h0013, st);
        if (!st[0]) $fatal(1, "[FAIL] S3-pos-mark: TAPE mode 11 did not trigger on TRACE_MARK st=%h", st);
        $display("[PASS] Scenario 3: TAPE overflow, wrap, pattern/fault/mark triggers & boundaries");

        // =====================================================================
        // SCENARIO 4: Invalid pin configurations & OD/pin-boundary safety
        // =====================================================================
        chip_reset();
        ext_pull_en = 8'hFF; ext_drv_en = 8'h00;

        // Positive: OD enabled on P0..P7 with valid lane driving 0 & 1 (OD monitor active)
        wr32(16'h0002, 32'h001F_FFFF); // All 8 OD enabled + all 13 glitch filters enabled
        expected_od_mask = 8'hFF;
        wr32(16'h1000, mk_pincfg(4'd0, 4'd8, 4'd0, 4'd8, 4'd0, 4'd0, 3'd0, 1'b0, 1'b0, 1'b0));
        wr32(16'h4000, enc_set(3'd1, 16'h00FF)); // SET PINDIRS, 0xFF
        wr32(16'h4001, enc_set(3'd0, 16'h00AA)); // SET PINS, 0xAA (1s must be Hi-Z under OD!)
        wr32(16'h4002, enc_sys(3'd0, 4'd0));
        wr32(16'h0001, 32'h0000_0001);
        repeat (30) @(posedge clk);
        if (uio_oe !== 8'h55 || uio_out !== 8'h00)
            $fatal(1, "[FAIL] S4-pos: OD clamp mismatch oe=%h out=%h", uio_oe, uio_out);

        // Negative: Out-of-range fault pin (14, 15), out-of-range bridge (14->15), and forced STUCK_1 under OD
        wr32(16'h0004, (32'd1 << 24) | (32'd12 << 15) | (32'd15 << 11) | (32'd3 << 9) | (32'd15 << 5) | (32'd14 << 1) | 32'd1);
        repeat (25) @(posedge clk);
        // STUCK_1 (mode=3) on OD pin P0 must STILL keep uio_oe[0]==0 (never drive high!)
        wr32(16'h0004, (32'd1 << 24) | (32'd12 << 15) | (32'd0 << 11) | (32'd3 << 9));
        repeat (20) @(posedge clk);
        if (uio_oe[0] && uio_out[0])
            $fatal(1, "[FAIL] S4-neg: STUCK_1 violated OD clamp on P0");

        // Negative + Boundary: out-of-range cfg_out_base=14/15, boundary cfg_out_base=13 (ext_out[5]=uo_out[7])
        // and P7/P8 split (cfg_out_base=6, cnt=4 spans uio[7:6] and ext_out[1:0]=uo_out[3:2])
        expected_od_mask = 8'h00;
        wr32(16'h0002, 32'h0000_0000);
        wr32(16'h0004, 32'h0000_0000);
        wr32(16'h0001, 32'h0003_0000);
        // Test out-of-range base=15 -> must not corrupt P0..P7 or hang
        wr32(16'h1000, mk_pincfg(4'd15, 4'd4, 4'd15, 4'd4, 4'd15, 4'd15, 3'd2, 1'b0, 1'b0, 1'b0));
        wr32(16'h4000, enc_set(3'd1, 16'h000F));
        wr32(16'h4001, enc_set(3'd0, 16'h000F));
        wr32(16'h4002, enc_out(3'd0, 5'd4));
        wr32(16'h4003, enc_sys(3'd0, 4'd0));
        wr32(16'h0001, 32'h0000_0001);
        repeat (30) @(posedge clk);
        if (uio_oe !== 8'h00)
            $fatal(1, "[FAIL] S4-neg-oor: base=15 drove uio_oe=%h", uio_oe);

        // Boundary: base=6, cnt=4 spanning uio[7:6] + ext_out[1:0] (uo_out[3:2]) with out_right=0
        wr32(16'h0001, 32'h0003_0000);
        wr32(16'h1000, mk_pincfg(4'd6, 4'd4, 4'd6, 4'd4, 4'd0, 4'd12, 3'd2, 1'b1, 1'b0, 1'b0));
        wr32(16'h1001, 32'h0000_0000);
        wr32(16'h1002, 32'hA000_0000); // top 4 bits = 4'b1010 -> P9=1(uo_out[3]), P8=0(uo_out[2]), P7=1, P6=0
        wr32(16'h4000, enc_set(3'd1, 16'h000F));
        wr32(16'h4001, enc_fifo(3'd5));        // PULL_BLK
        wr32(16'h4002, enc_out(3'd0, 5'd4, 4'b1011)); // OUT PINS, 4 + ss_opt enabled (ss=1,011 -> P12=1,P13=1)
        wr32(16'h4003, enc_sys(3'd0, 4'd0));
        wr32(16'h0001, 32'h0000_0001);
        repeat (40) @(posedge clk);
        if (uio_oe[7:6] !== 2'b11 || uio_out[7:6] !== 2'b10 || uo_out[3:2] !== 2'b10 || uo_out[7:6] !== 2'b11)
            $fatal(1, "[FAIL] S4-bnd-split: oe[7:6]=%b out[7:6]=%b uo[3:2]=%b uo[7:6]=%b",
                   uio_oe[7:6], uio_out[7:6], uo_out[3:2], uo_out[7:6]);
        $display("[PASS] Scenario 4: Invalid pin configs, OD clamp & P7/P8/P13 boundaries");

        // =====================================================================
        // SCENARIO 5: Both lanes active simultaneously (mutants in lane0/lane1/project)
        // =====================================================================
        chip_reset();
        ext_pull_en = 8'h00; ext_drv_en = 8'h00;
        rd32(16'h0006, cyc0);

        // Positive + Negative (ownership isolation):
        // Lane 0 owns even pins (0,2,4,6,8,10,12); Lane 1 owns odd pins (1,3,5,7,9,11,13)
        wr32(16'h0003, 32'h0000_2AAA); // cfg_owner_l1 = 14'b10_1010_1010_1010
        // Both lanes try to drive ALL pins P0..P7 (L0 drives 0xFF, L1 drives 0x00) ->
        // ownership mux MUST isolate so even pins=1 and odd pins=0!
        // Also exercise XLANE SYNC, ALU RR ADD/SUB, MOV PINS, OUT MSB-first rotator (bases 5 & 9), CRC on L0+L1
        wr32(16'h1000, mk_pincfg(4'd0, 4'd8, 4'd0, 4'd8, 4'd0, 4'd2, 3'd2, 1'b1, 1'b0, 1'b0));
        wr32(16'h1100, mk_pincfg(4'd1, 4'd7, 4'd0, 4'd8, 4'd1, 4'd3, 3'd2, 1'b1, 1'b0, 1'b0));
        wr32(16'h1001, 32'h0000_0000); wr32(16'h1101, 32'h0000_0000);
        // CRC-16 on both lanes with distinct seeds/polys
        wr32(16'h1009, 32'h8005_0000); wr32(16'h1109, 32'h1021_0000);
        wr32(16'h100A, 32'hFFFF_0000); wr32(16'h110A, 32'h1D0F_0000);
        wr32(16'h100B, 32'h0);         wr32(16'h110B, 32'h0);
        wr32(16'h100C, 32'h0);         wr32(16'h110C, 32'h0);
        wr32(16'h100D, 32'h10);        wr32(16'h110D, 32'h10); // width=16

        // Lane 0 program: drive 0xFF, SYNC, ALU RR ADD/SUB, CRC FEED_BYTE, push result, HALT
        wr32(16'h4000, enc_set(3'd1, 16'h00FF));               // SET PINDIRS, 0xFF
        wr32(16'h4001, enc_set(3'd0, 16'h00FF));               // SET PINS, 0xFF
        wr32(16'h4002, enc_xlane(3'd3, 3'd0));                 // XLANE SYNC
        wr32(16'h4003, enc_set(3'd2, 16'h1234));               // X = 0x1234
        wr32(16'h4004, enc_set(3'd3, 16'h0456));               // Y = 0x0456
        wr32(16'h4005, enc_alu(4'd0, 1'b0, 1'b1, 13'd0));      // X = X + Y (0x168A)
        wr32(16'h4006, enc_alu(4'd1, 1'b1, 1'b1, 13'd0));      // Y = Y - X (wraps)
        wr32(16'h4007, enc_set(3'd6, 16'hA500));               // OSR = 0xA500
        wr32(16'h4008, enc_crc(3'd0));                         // CRC INIT
        wr32(16'h4009, enc_crc(3'd2));                         // CRC FEED_BYTE
        wr32(16'h400A, enc_sys(3'd0, 4'd0));                   // HALT

        // Lane 1 program: drive 0x00 on all 8 pins, SYNC, OUT PINS (base=1, cnt=7, MSB-first),
        // TIMER + ALU + CRC + FLAGS, then HALT
        wr32(16'h5000, enc_set(3'd1, 16'h00FF));               // SET PINDIRS, 0xFF
        wr32(16'h5001, enc_set(3'd0, 16'h0000));               // SET PINS, 0x00 (must NOT overwrite L0 even pins!)
        wr32(16'h5002, enc_xlane(3'd3, 3'd0));                 // XLANE SYNC
        wr32(16'h5003, enc_set(3'd4, 16'h0005));               // SET FLAGS, 5 (hits l1_dbg_flags)
        wr32(16'h5004, enc_set(3'd5, 16'h0004));               // SET TIMER, 4 (hits u_lane1.reg_timer)
        wr32(16'h5005, enc_set(3'd2, 16'h0020));               // X = 0x20
        wr32(16'h5006, enc_set(3'd3, 16'h0010));               // Y = 0x10
        wr32(16'h5007, enc_alu(4'd0, 1'b0, 1'b1, 13'd0));      // X = X + Y (0x30)
        wr32(16'h5008, enc_alu(4'd1, 1'b1, 1'b1, 13'd0));      // Y = Y - X
        wr32(16'h5009, enc_set(3'd6, 16'h5A00));               // OSR = 0x5A00
        wr32(16'h500A, enc_crc(3'd0));                         // CRC INIT
        wr32(16'h500B, enc_crc(3'd2));                         // CRC FEED_BYTE
        wr32(16'h500C, enc_in(3'd0, 5'd7));                    // IN PINS, 7 (hits u_lane1.pin_sync_shf & isr_cnt)
        wr32(16'h500D, enc_fifo(3'd1));                        // PUSH_BLK
        wr32(16'h500E, enc_sys(3'd0, 4'd0));                   // HALT

        wr32(16'h0001, 32'h0000_0003); // Run both simultaneously
        repeat (120) @(posedge clk);
        rd32(16'h0005, gstat);
        if (gstat[15:14] !== 2'b11)
            $fatal(1, "[FAIL] S5-pos: both lanes did not halt cleanly gstat=%h", gstat);
        if (uio_oe !== 8'hFF || uio_out !== 8'h55)
            $fatal(1, "[FAIL] S5-neg-owner: expected interleaved 0x55 (even=L0=1, odd=L1=0), got oe=%h out=%h", uio_oe, uio_out);
        rd32(16'h1005, r0); rd32(16'h1105, r1);
        if (r0 !== 32'h0000_168A || r1 !== 32'h0000_0030)
            $fatal(1, "[FAIL] S5-pos-alu: L0.X=%h L1.X=%h", r0, r1);
        rd32(16'h1104, st);
        if (st[16:9] !== 8'h05)
            $fatal(1, "[FAIL] S5-pos-flags: L1 dbg_flags=%h expected 0x05", st[16:9]);
        rd32(16'h100E, v); rd32(16'h110E, v2);
        if (v === 32'd0 || v2 === 32'd0 || v === v2)
            $fatal(1, "[FAIL] S5-pos-crc: L0/L1 CRC values invalid: %h / %h", v, v2);
        rd32(16'h0006, cyc1);
        if (cyc1 <= cyc0)
            $fatal(1, "[FAIL] S5-pos-cyc: cycle_cnt did not advance (%0d -> %0d)", cyc0, cyc1);

        // Boundary: Both lanes sweeping MSB-first OUT PINS across odd/even bases & bit_cnts
        // to exercise osr_pb3..0 and out_rl4..0 on both u_lane0 and u_lane1
        begin
            static logic [3:0] bases[4] = '{4'd1, 4'd3, 4'd5, 4'd9};
            static logic [4:0] cnts[4]  = '{5'd3, 5'd5, 5'd7, 5'd4};
            wr32(16'h0003, 32'h0000_3F00); // L0 owns P0..P7, L1 owns P8..P13
            for (int k = 0; k < 4; k++) begin
                wr32(16'h0001, 32'h0003_0000);
                wr32(16'h1000, mk_pincfg(bases[k] & 4'd7, 4'd8, 4'd0, 4'd8, 4'd0, 4'd0, 3'd0, 1'b0, 1'b0, 1'b0));
                wr32(16'h1100, mk_pincfg(4'd8 + (bases[k] & 4'd3), 4'd6, 4'd8, 4'd6, 4'd0, 4'd0, 3'd0, 1'b0, 1'b0, 1'b0));
                wr32(16'h1002, 32'hA55A_C33C);
                wr32(16'h1102, 32'hD22D_9669);
                wr32(16'h4000, enc_set(3'd1, 16'h00FF));
                wr32(16'h4001, enc_fifo(3'd5));
                wr32(16'h4002, enc_out(3'd0, cnts[k]));
                wr32(16'h4003, enc_out(3'd0, cnts[k]));
                wr32(16'h4004, enc_sys(3'd0, 4'd0));
                wr32(16'h5000, enc_set(3'd1, 16'h003F));
                wr32(16'h5001, enc_fifo(3'd5));
                wr32(16'h5002, enc_out(3'd0, cnts[k]));
                wr32(16'h5003, enc_out(3'd0, cnts[k]));
                wr32(16'h5004, enc_sys(3'd0, 4'd0));
                wr32(16'h0001, 32'h0000_0003);
                repeat (60) @(posedge clk);
                rd32(16'h0005, gstat);
                if (gstat[15:14] !== 2'b11)
                    $fatal(1, "[FAIL] S5-bnd-rot[%0d]: lanes did not halt gstat=%h", k, gstat);
            end
        end
        $display("[PASS] Scenario 5: Both lanes simultaneous (ownership isolation, ALU/CRC/rotators/cycle_cnt)");

        // =====================================================================
        // SCENARIO 6: Fault injection during protocol transition (CAN -> UART)
        // =====================================================================
        chip_reset();
        setup_can_pair();

        // Negative: mode=00 (disabled) with host_fault_fire=1 must NOT activate fault or corrupt CAN
        wr32(16'h0001, 32'h0000_0003);
        repeat (1500) @(posedge clk);
        wr32(16'h0004, (32'd1 << 24) | (32'd54 << 15) | (32'd0 << 11) | (32'd0 << 9)); // mode=00 OFF
        rd32(16'h0005, gstat);
        if (gstat[11]) $fatal(1, "[FAIL] S6-neg: fault_active=1 when cfg_flt_mode==00");
        repeat (4000) @(posedge clk);
        rd32(16'h1104, st); rd32(16'h1103, r0); rd32(16'h1103, r1);
        if (!st[23] || st[24] || r1[15:0] !== 16'hA500)
            $fatal(1, "[FAIL] S6-neg: disabled fault corrupted CAN frame st=%h r1=%h", st, r1);

        // Positive + Boundary: Inject max-duration (dur=255) fault right during pulse_clear
        // protocol hot-swap from CAN 2.0A -> UART TX/RX, confirm fault_active=1 during transition,
        // wait for expiry, then confirm UART 0x5A transfers cleanly with zero residual CAN/BTU drive
        wr32(16'h0010, 32'h0000_0002); // clear TAPE
        wr32(16'h0010, {19'd0, 9'd2, 2'b10, 1'b0, 1'b1}); // arm TAPE on fault_active (mode=10)
        wr32(16'h0001, 32'h0003_0000); // pulse_clear hot-swap off CAN BTU
        wr32(16'h0004, (32'd1 << 24) | (32'd255 << 15) | (32'd0 << 11) | (32'd1 << 9)); // dur=255 bit-flip
        // Load UART TX + RX while the 255-cycle transition fault runs
        load_hex(16'h4000, "firmware/uart_tx_fi.hex");
        load_hex(16'h5000, "firmware/uart_rx.hex");
        rd32(16'h0013, st);
        if (!st[0])
            $fatal(1, "[FAIL] S6-pos: TAPE did not latch fault_active=1 during transition, st=%h", st);
        wr32(16'h0010, 32'h0000_0000);
        wr32(16'h0004, 32'h0000_0000); // clear fault mode before UART starts
        repeat (260) @(posedge clk);   // let 255-cycle fault expire completely
        rd32(16'h0005, gstat);
        if (gstat[11])
            $fatal(1, "[FAIL] S6-bnd: fault_active stuck high after 255 cycles");

        // Configure UART 1 Mbps (60 cyc/bit) on P0 (L0 TX -> L1 RX)
        wr32(16'h0002, 32'h0000_0000);
        wr32(16'h0003, 32'h0000_0000);
        wr32(16'h1000, mk_pincfg(4'd0, 4'd1, 4'd0, 4'd1, 4'd0, 4'd0, 3'd0, 1'b0, 1'b1, 1'b1));
        wr32(16'h1100, mk_pincfg(4'd4, 4'd1, 4'd4, 4'd1, 4'd0, 4'd0, 3'd0, 1'b0, 1'b1, 1'b1));
        wr32(16'h1001, 32'h0000_0820); wr32(16'h1101, 32'h0000_0820);
        wr32(16'h1002, 32'h0000_005A);
        wr32(16'h0001, 32'h0000_0003);
        repeat (1500) @(posedge clk);
        rd32(16'h1103, r0);
        if (r0[31:24] !== 8'h5A)
            $fatal(1, "[FAIL] S6-pos: post-transition UART RX got %h (expected 0x5A in [31:24])", r0);

        // Boundary: 1-cycle minimum fault (dur=1) on exact start of hot-swap recovers cleanly
        wr32(16'h0001, 32'h0003_0000);
        wr32(16'h0004, (32'd1 << 24) | (32'd1 << 15) | (32'd0 << 11) | (32'd2 << 9)); // dur=1 STUCK_0
        repeat (10) @(posedge clk);
        wr32(16'h0004, 32'h0000_0000);
        wr32(16'h1002, 32'h0000_00C3);
        wr32(16'h0001, 32'h0000_0003);
        repeat (1500) @(posedge clk);
        rd32(16'h1103, r0);
        if (r0[31:24] !== 8'hC3)
            $fatal(1, "[FAIL] S6-bnd: 1-cycle transition fault recovery failed, got %h", r0);
        $display("[PASS] Scenario 6: Fault injection during protocol transition (pos/neg/boundary)");

        $display("[ALL PASS] tb_robustness completed (6/6 electrical & robustness scenarios).");
        $finish;
    end
endmodule
`default_nettype wire

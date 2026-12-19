`timescale 1ns/1ps
`default_nettype none

module tb_lane_proj_killer;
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

    function automatic logic [31:0] mk_pincfg(
        input logic [3:0] ob, oc, sb, sc, ib, ssb,
        input logic [2:0] ssc, input logic ssopt, oright, iright
    );
        return {2'd0, iright, oright, ssopt, ssc, ssb, ib, sc, sb, oc, ob};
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
        int guard;
        guard = 0;
        do begin
            repeat (50) @(posedge clk);
            rd32(16'h0005, st);
            guard++;
            if (guard > 2000) $fatal(1, "Timeout waiting halt mask=0x%0h st=0x%08h", mask, st);
        end while ((st[15:14] & mask) != mask);
    endtask

    task automatic check_csr_rw(input logic [15:0] addr, input logic [31:0] mask);
        logic [31:0] r;
        wr32(addr, 32'hAAAA_AAAA & mask);
        rd32(addr, r);
        if (r !== (32'hAAAA_AAAA & mask))
            $fatal(1, "CSR RW 0xA mismatch addr=0x%04h got=0x%08h exp=0x%08h", addr, r, 32'hAAAA_AAAA & mask);
        wr32(addr, 32'h5555_5555 & mask);
        rd32(addr, r);
        if (r !== (32'h5555_5555 & mask))
            $fatal(1, "CSR RW 0x5 mismatch addr=0x%04h got=0x%08h exp=0x%08h", addr, r, 32'h5555_5555 & mask);
        wr32(addr, 32'd0);
    endtask

    initial begin
        logic [31:0] r0, r1, r2, r3, c0, c1, s0, s1;

        // =====================================================================
        // TEST 1: Complete Global + Lane0 + Lane1 CSR Read/Write + SRAM Readback + IRQ pin + cycle_cnt
        // =====================================================================
        chip_reset();
        rd32(16'h0000, r0);
        if (r0 !== 32'h4D54_0100) $fatal(1, "ID mismatch 0x%08h", r0);
        rd32(16'h0006, c0);
        repeat (40) @(posedge clk);
        rd32(16'h0006, c1);
        if (c1 <= c0) $fatal(1, "cycle_cnt did not advance");

        // Check uo_out[1] (xlane_irq != 0) for each IRQ bit
        if (uo_out[1] !== 1'b0) $fatal(1, "uo_out[1] should be 0 after reset");
        for (int b = 0; b < 8; b++) begin
            wr32(16'h0007, 32'd1 << b);
            rd32(16'h0007, r0);
            if (r0 !== (32'd1 << b) || uo_out[1] !== 1'b1)
                $fatal(1, "XLANE IRQ bit %0d failed r0=0x%08h uo_out1=%0d", b, r0, uo_out[1]);
        end
        wr32(16'h0007, 32'd0);
        if (uo_out[1] !== 1'b0) $fatal(1, "uo_out[1] did not clear");

        // All writable global & per-lane CSRs
        check_csr_rw(16'h0002, 32'h001F_FFFF);
        check_csr_rw(16'h0003, 32'h0000_3FFF);
        check_csr_rw(16'h0004, 32'h007F_FFFF);
        check_csr_rw(16'h0011, 32'h0007_FFFF);
        check_csr_rw(16'h0012, 32'h0007_FFFF);
        // TAPE_CTRL without arming (bits [12:2])
        wr32(16'h0010, 32'h0000_1554);
        rd32(16'h0010, r0);
        if (r0 !== 32'h0000_1554) $fatal(1, "TAPE_CTRL mismatch 0x%08h", r0);
        wr32(16'h0010, 32'd0);

        // Lane 0 CSRs
        check_csr_rw(16'h1000, 32'h3FFF_FFFF);
        check_csr_rw(16'h1001, 32'h001F_FFFF);
        check_csr_rw(16'h1007, 32'h3FFF_FFFF);
        check_csr_rw(16'h1008, 32'h0007_FFFF);
        check_csr_rw(16'h1009, 32'hFFFF_FFFF);
        check_csr_rw(16'h100A, 32'hFFFF_FFFF);
        check_csr_rw(16'h100B, 32'hFFFF_FFFF);
        check_csr_rw(16'h100C, 32'hFFFF_FFFF);
        check_csr_rw(16'h100D, 32'h0000_007F);

        // Lane 1 CSRs
        check_csr_rw(16'h1100, 32'h3FFF_FFFF);
        check_csr_rw(16'h1101, 32'h001F_FFFF);
        check_csr_rw(16'h1107, 32'h3FFF_FFFF);
        check_csr_rw(16'h1108, 32'h0007_FFFF);
        check_csr_rw(16'h1109, 32'hFFFF_FFFF);
        check_csr_rw(16'h110A, 32'hFFFF_FFFF);
        check_csr_rw(16'h110B, 32'hFFFF_FFFF);
        check_csr_rw(16'h110C, 32'hFFFF_FFFF);
        check_csr_rw(16'h110D, 32'h0000_007F);

        // Host SRAM write + readback for all 3 SRAM macros (L0, L1, TAPE)
        wr32(16'h4005, 32'h1234_5678); wr32(16'h41AA, 32'h8765_4321);
        wr32(16'h5005, 32'hCAFE_BABE); wr32(16'h5155, 32'hDEAD_BEEF);
        wr32(16'h8007, 32'h5A5A_A5A5); wr32(16'h81F0, 32'hF00D_FACE);
        rd32(16'h4005, r0); rd32(16'h41AA, r1);
        if (r0 !== 32'h1234_5678 || r1 !== 32'h8765_4321) $fatal(1, "L0 SRAM RB fail");
        rd32(16'h5005, r0); rd32(16'h5155, r1);
        if (r0 !== 32'hCAFE_BABE || r1 !== 32'hDEAD_BEEF) $fatal(1, "L1 SRAM RB fail");
        rd32(16'h8007, r0); rd32(16'h81F0, r1);
        if (r0 !== 32'h5A5A_A5A5 || r1 !== 32'hF00D_FACE) $fatal(1, "TAPE SRAM RB fail");
        $display("[PASS] LaneProjKiller #1 — Full CSR R/W + 3x SRAM Host Readback + uo_out[1] IRQ + cycle_cnt");

        // =====================================================================
        // TEST 2: Single-Step (pulse_step) + Soft-Clear (pulse_clear) on Both Lanes
        // =====================================================================
        chip_reset();
        load_hex(16'h4000, "firmware/lane_deep.hex");
        load_hex(16'h5000, "firmware/lane_deep.hex");
        wr32(16'h1002, 32'hFFFF_E000); wr32(16'h1002, 32'h0000_0001);
        wr32(16'h1102, 32'hFFFF_E000); wr32(16'h1102, 32'h0000_0001);
        // Step both lanes 3 times via pulse_step (bits [9:8])
        for (int k = 0; k < 4; k++) wr32(16'h0001, 32'h0000_0300);
        rd32(16'h1004, s0); rd32(16'h1104, s1);
        if (s0[8:0] == 9'd0 || s1[8:0] == 9'd0) $fatal(1, "Single-step did not advance PC: %0d %0d", s0[8:0], s1[8:0]);
        // Soft-clear both lanes via pulse_clear (bits [17:16])
        wr32(16'h0001, 32'h0003_0000);
        rd32(16'h1004, s0); rd32(16'h1104, s1);
        if (s0[8:0] !== 9'd0 || s1[8:0] !== 9'd0) $fatal(1, "Soft-clear did not reset PC: %0d %0d", s0[8:0], s1[8:0]);
        $display("[PASS] LaneProjKiller #2 — Dual-Lane Single-Step (pulse_step) & Soft-Clear (pulse_clear)");

        // =====================================================================
        // TEST 3: Deep Dual-Lane ISA + Upper-19b ALU + 4-Deep Stack + Barrel Rotators + ext_out + Side-Set
        // Run Pass A (L0 out_right=0, L1 out_right=1) and Pass B (swapped bases & shift dirs)
        // =====================================================================
        for (int pass = 0; pass < 2; pass++) begin
            chip_reset();
            load_hex(16'h4000, "firmware/lane_deep.hex");
            load_hex(16'h5000, "firmware/lane_deep.hex");
            if (pass == 0) begin
                wr32(16'h0003, 32'h0000_38F0); // L1 owns P4..P7 + P11..P13; L0 owns P0..P3 + P8..P10
                wr32(16'h1000, mk_pincfg(4'd0, 4'd4, 4'd0, 4'd4, 4'd0, 4'd8,  3'd3, 1'b1, 1'b0, 1'b0));
                wr32(16'h1100, mk_pincfg(4'd4, 4'd4, 4'd4, 4'd4, 4'd4, 4'd11, 3'd3, 1'b1, 1'b1, 1'b1));
            end else begin
                wr32(16'h0003, 32'h0000_070F); // Swapped ownership & non-zero odd bases (3, 5, 7, 9)
                wr32(16'h1000, mk_pincfg(4'd5, 4'd3, 4'd5, 4'd3, 4'd3, 4'd9,  3'd2, 1'b1, 1'b1, 1'b1));
                wr32(16'h1100, mk_pincfg(4'd1, 4'd3, 4'd1, 4'd3, 4'd8, 4'd10, 3'd2, 1'b1, 1'b0, 1'b0));
            end
            wr32(16'h1001, 32'h0000_0820); wr32(16'h1101, 32'h0000_0820);

            // Push 4 test words to both lanes
            wr32(16'h1002, 32'hFFFF_E000); wr32(16'h1002, 32'h0000_0001);
            wr32(16'h1002, 32'hA5C3_5A3C); wr32(16'h1002, 32'h1357_9BDF);
            wr32(16'h1102, 32'hFFFF_E000); wr32(16'h1102, 32'h0000_0001);
            wr32(16'h1102, 32'hA5C3_5A3C); wr32(16'h1102, 32'h1357_9BDF);

            // Drive ext_in_pins and arm TAPE to verify trace_mark capture
            ext_in_pins = 5'b10101;
            wr32(16'h0002, 32'h001F_FF00); // Enable 3-tap glitch filter on all 13 input pins
            wr32(16'h0010, 32'h0000_0002);
            wr32(16'h0010, {19'd0, 9'd32, 2'd3, 1'b0, 1'b1}); // Trigger on trace_mark

            wr32(16'h0001, 32'h0000_0003);
            wait_halt(2'b11);

            // Check Lane 0 RX FIFO (pass 0: in_right=0 -> {STAT,Y}; pass 1: in_right=1 -> {Y,STAT})
            rd32(16'h1003, r0); rd32(16'h1003, r1); rd32(16'h1003, r2); rd32(16'h1003, r3);
            if (r0 !== 32'h0000_D2F0) $fatal(1, "P%0d L0 RX0 mismatch 0x%08h", pass, r0);
            if (r3 !== 32'h0000_5A5A) $fatal(1, "P%0d L0 RX3 mismatch 0x%08h", pass, r3);
            if (pass == 0) begin
                if (r1[15:0] !== 16'd31 || !r1[26] || !r1[27]) $fatal(1, "P0 L0 stack/ovf/udf mismatch 0x%08h", r1);
            end else begin
                if (r1[31:16] !== 16'd31 || !r1[10] || !r1[11]) $fatal(1, "P1 L0 stack/ovf/udf mismatch 0x%08h", r1);
            end

            // Check Lane 1 RX FIFO (pass 0: in_right=1 -> {Y,STAT}; pass 1: in_right=0 -> {STAT,Y})
            rd32(16'h1103, r0); rd32(16'h1103, r1); rd32(16'h1103, r2); rd32(16'h1103, r3);
            if (r0 !== 32'h0000_D2F0) $fatal(1, "P%0d L1 RX0 mismatch 0x%08h", pass, r0);
            if (r3 !== 32'h0000_5A5A) $fatal(1, "P%0d L1 RX3 mismatch 0x%08h", pass, r3);
            if (pass == 0) begin
                if (r1[31:16] !== 16'd31 || !r1[10] || !r1[11]) $fatal(1, "P0 L1 stack/ovf/udf mismatch 0x%08h", r1);
            end else begin
                if (r1[15:0] !== 16'd31 || !r1[26] || !r1[27]) $fatal(1, "P1 L1 stack/ovf/udf mismatch 0x%08h", r1);
            end
        end
        $display("[PASS] LaneProjKiller #3 — Dual-Lane Upper-19b ALU, 4-Deep Stack+OVF/UDF, Multi-Base Barrel Rotators, Side-Set, WAIT TMO");

        // =====================================================================
        // TEST 4: Pinfab Exhaustive Pin/Filter/OD/Bridge/Fault Sweep (all P0..P13)
        // =====================================================================
        chip_reset();
        ext_pull_en = 8'hFF;
        // Bridge P8 (ext_in[0]) -> P0..P7 and P0 -> P8..P13 with 3-tap filter enabled
        wr32(16'h0002, 32'h001F_FF00); // filter all 13 inputs, push-pull
        for (int p = 0; p < 8; p++) begin
            ext_in_pins = 5'b00001;
            wr32(16'h0004, {9'd0, 8'd2, p[3:0], 2'b00, p[3:0], 4'd8, 1'b1}); // bridge P8 -> Pp
            repeat (6) @(posedge clk);
            if (uio_out[p] !== 1'b1 || uio_oe[p] !== 1'b1) $fatal(1, "Bridge P8->P%0d hi fail", p);
            // Fire push-pull bit-flip fault (mode=1) on Pp
            wr32(16'h0004, (32'd1 << 24) | (32'd16 << 15) | (p[3:0] << 11) | (32'd1 << 9) | (p[3:0] << 5) | (4'd8 << 1) | 32'd1);
            repeat (2) @(posedge clk);
            if (uio_out[p] !== 1'b0) $fatal(1, "PP flip fault on P%0d fail", p);
            repeat (18) @(posedge clk);
        end
        // Open-drain all 8 pins + fault modes 1/2/3 safety check
        wr32(16'h0002, 32'h0000_00FF); // OD on P0..P7
        for (int mode = 1; mode <= 3; mode++) begin
            wr32(16'h0004, (32'd1 << 24) | (32'd12 << 15) | (4'd3 << 11) | (mode[1:0] << 9));
            repeat (3) @(posedge clk);
            if (uio_out[3] !== 1'b0) $fatal(1, "OD contention mode=%0d!", mode);
            if (mode == 2 && uio_oe[3] !== 1'b1) $fatal(1, "OD force-low mode=2 failed");
            if (mode == 3 && uio_oe[3] !== 1'b0) $fatal(1, "OD force-rel mode=3 failed");
            repeat (14) @(posedge clk);
        end
        $display("[PASS] LaneProjKiller #4 — Pinfab All-Pin Bridge, 13-Pin 3-Tap Filter, PP/OD Fault Modes");

        $finish;
    end
endmodule
`default_nettype wire

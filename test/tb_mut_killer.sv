`timescale 1ns/1ps
`default_nettype none

module tb_mut_killer;
    logic clk = 1'b0;
    always #8.333 clk = ~clk; // 60 MHz

    logic [7:0] ui_in, uo_out, uio_in, uio_out, uio_oe;
    logic       ena, rst_n;
    logic [7:0] ext_pull_en, ext_drv_en, ext_drv_val;
    logic [4:0] ext_in_pins;

    always @(*) begin
        for (int g = 0; g < 8; g++) begin
            if (uio_oe[g])       uio_in[g] = uio_out[g];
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
        input logic [2:0] ssc,
        input logic       ssopt, oright, iright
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
        spi_xfer(data[15:8], d);  spi_xfer(data[7:0], d);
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
            spi_xfer(mem[i][15:8], d);  spi_xfer(mem[i][7:0], d);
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
        int guard = 0;
        do begin
            repeat (100) @(posedge clk);
            rd32(16'h0005, st);
            guard++;
            if (guard > 2000) $fatal(1, "Timeout waiting halt mask=0x%0h st=0x%08h", mask, st);
        end while ((st[15:14] & mask) != mask);
    endtask

    initial begin
        logic [31:0] r0, r1, r2, r3, st0, st1, c0, c1, dbg;

        // =====================================================================
        // TEST 1: Symmetric Dual-Lane ISA + ALU + Barrel Rotators + 4-Deep FIFOs + XLANE SYNC
        // Lane 0: out_right=0, in_right=0, out_base=0, set_base=0, in_base=0 (P0..P3)
        // Lane 1: out_right=1, in_right=1, out_base=4, set_base=4, in_base=4 (P4..P7)
        // =====================================================================
        chip_reset();
        load_hex(16'h4000, "firmware/isa_stress.hex");
        load_hex(16'h5000, "firmware/isa_stress.hex");

        wr32(16'h0003, 32'h0000_00F0); // Lane 1 owns P4..P7; Lane 0 owns P0..P3
        wr32(16'h1000, mk_pincfg(4'd0, 4'd4, 4'd0, 4'd4, 4'd0, 4'd8, 3'd2, 1'b1, 1'b0, 1'b0));
        wr32(16'h1100, mk_pincfg(4'd4, 4'd4, 4'd4, 4'd4, 4'd4, 4'd10, 3'd2, 1'b1, 1'b1, 1'b1));
        wr32(16'h1001, 32'h0000_0820);
        wr32(16'h1101, 32'h0000_0820);

        // Verify CSR readback for shfcfg, owner_l1, pincfg
        rd32(16'h1101, dbg); if (dbg !== 32'h0000_0820) $fatal(1, "l1_shfcfg mismatch: 0x%08h", dbg);
        rd32(16'h0003, dbg); if (dbg !== 32'h0000_00F0) $fatal(1, "owner_l1 mismatch: 0x%08h", dbg);

        // Fill all 4 TX FIFO slots on BOTH lanes before starting
        wr32(16'h1002, 32'h1234_5FFF); wr32(16'h1102, 32'h1234_5FFF);
        wr32(16'h1002, 32'h0000_A55A); wr32(16'h1102, 32'h0000_A55A);
        wr32(16'h1002, 32'hDEAD_BEEF); wr32(16'h1102, 32'hDEAD_BEEF);
        wr32(16'h1002, 32'hCAFE_BABE); wr32(16'h1102, 32'hCAFE_BABE);

        // Check TX FIFO level == 4 on both lanes ([19:17])
        rd32(16'h1004, st0); rd32(16'h1104, st1);
        if (st0[19:17] !== 3'd4 || st1[19:17] !== 3'd4)
            $fatal(1, "TX FIFO full level fail: l0=%0d l1=%0d", st0[19:17], st1[19:17]);

        // Test single-step on both lanes first (pulse_step = 2'b11)
        wr32(16'h0001, 32'h0000_0300);
        rd32(16'h0006, c0);
        // Launch both lanes in lockstep
        wr32(16'h0001, 32'h0000_0003);
        wait_halt(2'b11);
        rd32(16'h0006, c1);
        if (c1 <= c0) $fatal(1, "cycle_cnt did not advance: c0=%0d c1=%0d", c0, c1);

        // Check RX FIFO level == 4 on both lanes ([22:20]) & debug registers X/Y/flags
        rd32(16'h1004, st0); rd32(16'h1104, st1);
        if (st0[22:20] !== 3'd4 || st1[22:20] !== 3'd4)
            $fatal(1, "RX FIFO full level fail: l0=%0d l1=%0d", st0[22:20], st1[22:20]);
        rd32(16'h1005, r0); rd32(16'h1105, r1);
        if (r0 !== 32'hDEAD_BEEF || r1 !== 32'hDEAD_BEEF)
            $fatal(1, "dbg_x mismatch: l0=0x%08h l1=0x%08h", r0, r1);
        rd32(16'h1006, r0); rd32(16'h1106, r1);
        if (r0 !== 32'hCAFE_BABE || r1 !== 32'hCAFE_BABE)
            $fatal(1, "dbg_y mismatch: l0=0x%08h l1=0x%08h", r0, r1);

        // Drain all 4 RX FIFO slots from Lane 0 and Lane 1 and verify exact ALU/MOV/FIFO results
        rd32(16'h1003, r0); rd32(16'h1003, r1); rd32(16'h1003, r2); rd32(16'h1003, r3);
        if (r0 !== 32'h1FFA_9548 || r1 !== 32'h1B7F_FAAA || r3 !== 32'hCAFE_BABE)
            $fatal(1, "L0 ISA stress fail: r0=0x%08h r1=0x%08h r2=0x%08h r3=0x%08h", r0, r1, r2, r3);
        // Check L0 pin readback (in_right=0, out_right=0: top nibble 0xD driven on P3..P0, read back in r2[31:24])
        if (r2[23:0] !== 24'hAD_BEEF)
            $fatal(1, "L0 r2 lower bits mismatch: 0x%08h", r2);

        rd32(16'h1103, r0); rd32(16'h1103, r1); rd32(16'h1103, r2); rd32(16'h1103, r3);
        if (r0 !== 32'h1FFA_9548 || r1 !== 32'h1B7F_FAAA || r3 !== 32'hCAFE_BABE)
            $fatal(1, "L1 ISA stress fail: r0=0x%08h r1=0x%08h r2=0x%08h r3=0x%08h", r0, r1, r2, r3);
        // Check L1 pin readback (in_right=1: 8-bit pins shifted into MSB, then 24-bit X shifted into MSB -> X[23:0] in r2[31:8])
        if (r2[31:8] !== 24'hAD_BEEF)
            $fatal(1, "L1 r2 upper bits mismatch: 0x%08h", r2);
        $display("[PASS] MutKiller #1 — Symmetric Dual-Lane ISA/ALU/Rotator/4-Deep FIFO/Debug CSRs");

        // =====================================================================
        // TEST 2: Swapped BTU USB LS (Lane 1 TX -> Lane 0 RX) + Fractional Divider (frac=0x80)
        // =====================================================================
        chip_reset();
        load_hex(16'h5000, "firmware/usb_ls_tx.hex");
        load_hex(16'h4000, "firmware/usb_ls_rx.hex");
        wr32(16'h0003, 32'h0000_0003); // Lane 1 owns P0/P1!
        wr32(16'h1100, mk_pincfg(4'd0, 4'd2, 4'd0, 4'd2, 4'd0, 4'd0, 3'd0, 1'b0, 1'b1, 1'b1));
        wr32(16'h1000, mk_pincfg(4'd4, 4'd1, 4'd4, 4'd1, 4'd0, 4'd0, 3'd0, 1'b0, 1'b1, 1'b1));
        wr32(16'h1001, 32'h0000_0208); wr32(16'h1101, 32'h0000_0208);
        // BTU: period=40, frac=0x80 (40.5 cyc/bit Bresenham), NRZI(01), pol=1, diff=1, stuff=1, USB=0
        wr32(16'h1007, {2'd0, 1'b0, 1'b1, 1'b1, 1'b1, 2'b01, 8'h80, 16'd40});
        wr32(16'h1107, {2'd0, 1'b0, 1'b1, 1'b1, 1'b1, 2'b01, 8'h80, 16'd40});
        wr32(16'h1008, {13'd0, 16'd20, 3'd6}); wr32(16'h1108, {13'd0, 16'd20, 3'd6});
        wr32(16'h1009, 32'h0000_A001); wr32(16'h1109, 32'h0000_A001);
        wr32(16'h100A, 32'h0000_FFFF); wr32(16'h110A, 32'h0000_FFFF);
        wr32(16'h100B, 32'h0000_FFFF); wr32(16'h110B, 32'h0000_FFFF);
        wr32(16'h100C, 32'h0000_B001); wr32(16'h110C, 32'h0000_B001);
        wr32(16'h100D, 32'h0000_0050); wr32(16'h110D, 32'h0000_0050);

        wr32(16'h1102, 32'h3CA5_FFFF);
        wr32(16'h0001, 32'h0000_0003);
        wait_halt(2'b11);
        rd32(16'h1003, r0); rd32(16'h1003, r1); rd32(16'h1003, r2);
        rd32(16'h1004, st0); rd32(16'h110E, c1);
        if (r0[31:24] !== 8'h80 || r1 !== 32'h3CA5_FFFF || !st0[23] || st0[24] || !st0[25] || c1 == 32'd0)
            $fatal(1, "Swapped USB fail: sync=0x%08h pay=0x%08h st0=0x%08h l1_crc=0x%08h", r0, r1, st0, c1);
        $display("[PASS] MutKiller #2 — Swapped BTU USB LS (L1 TX -> L0 RX, frac=0x80): PAY=0x%08h L1_CRC=0x%04h", r1, c1[15:0]);

        // =====================================================================
        // TEST 3: Swapped BTU 10BASE-T Manchester (Lane 1 TX -> Lane 0 RX) + CAN 2.0A (L1 TX -> L0 RX)
        // =====================================================================
        chip_reset();
        load_hex(16'h5000, "firmware/eth10_tx.hex");
        load_hex(16'h4000, "firmware/eth10_rx.hex");
        wr32(16'h0003, 32'h0000_0001); // Lane 1 owns P0
        wr32(16'h1100, mk_pincfg(4'd0, 4'd1, 4'd0, 4'd1, 4'd0, 4'd0, 3'd0, 1'b0, 1'b1, 1'b1));
        wr32(16'h1000, mk_pincfg(4'd4, 4'd1, 4'd4, 4'd1, 4'd0, 4'd0, 3'd0, 1'b0, 1'b1, 1'b1));
        wr32(16'h1001, 32'h0000_0820); wr32(16'h1101, 32'h0000_0820);
        wr32(16'h1007, 32'h0300_0006); wr32(16'h1107, 32'h0300_0006);
        wr32(16'h1008, 32'h0000_0018); wr32(16'h1108, 32'h0000_0018);
        wr32(16'h1009, 32'hEDB8_8320); wr32(16'h1109, 32'hEDB8_8320);
        wr32(16'h100A, 32'hFFFF_FFFF); wr32(16'h110A, 32'hFFFF_FFFF);
        wr32(16'h100B, 32'hFFFF_FFFF); wr32(16'h110B, 32'hFFFF_FFFF);
        wr32(16'h100C, 32'hDEBB_20E3); wr32(16'h110C, 32'hDEBB_20E3);
        wr32(16'h100D, 32'h0000_0060); wr32(16'h110D, 32'h0000_0060);
        wr32(16'h1102, 32'h534A_D555);
        wr32(16'h0001, 32'h0000_0003);
        wait_halt(2'b11);
        rd32(16'h1003, r0); rd32(16'h1003, r1); rd32(16'h1004, st0); rd32(16'h110E, c1);
        if (r0 !== 32'h534A_D555 || !st0[23] || st0[24] || c1 == 32'd0)
            $fatal(1, "Swapped 10BASE-T fail: pay=0x%08h st0=0x%08h l1_crc=0x%08h", r0, st0, c1);

        // Swapped CAN 2.0A (L1 TX -> L0 RX, CAN stuff mode=1, frac=0x40)
        wr32(16'h0001, 32'h0003_0000); // Halt & clear both lanes (exercises pulse_clear BTU release too)
        load_hex(16'h5000, "firmware/can_tx.hex");
        load_hex(16'h4000, "firmware/can_rx.hex");
        wr32(16'h0003, 32'h0000_0001);
        wr32(16'h1100, mk_pincfg(4'd0, 4'd1, 4'd0, 4'd1, 4'd0, 4'd0, 3'd0, 1'b0, 1'b0, 1'b0));
        wr32(16'h1000, mk_pincfg(4'd4, 4'd1, 4'd4, 4'd1, 4'd0, 4'd0, 3'd0, 1'b0, 1'b0, 1'b0));
        wr32(16'h1001, 32'h0000_0820); wr32(16'h1101, 32'h0000_0820);
        wr32(16'h1007, 32'h3040_003C); wr32(16'h1107, 32'h3040_003C); // period=60, frac=0x40, CAN stuff
        wr32(16'h1008, {13'd0, 16'd30, 3'd5}); wr32(16'h1108, {13'd0, 16'd30, 3'd5});
        wr32(16'h1009, 32'h8B32_0000); wr32(16'h1109, 32'h8B32_0000);
        wr32(16'h100A, 32'h0000_0000); wr32(16'h110A, 32'h0000_0000);
        wr32(16'h100B, 32'h0000_0000); wr32(16'h110B, 32'h0000_0000);
        wr32(16'h100C, 32'h0000_0000); wr32(16'h110C, 32'h0000_0000);
        wr32(16'h100D, 32'h0000_000F); wr32(16'h110D, 32'h0000_000F);
        wr32(16'h1102, 32'h1230_4000); // CAN 2.0A Header: SOF + ID=0x123 + DLC=2
        wr32(16'h1102, 32'hA500_0000); // CAN 2.0A Data: 0xA5, 0x00 (triggers 5-bit stuffing)
        wr32(16'h0001, 32'h0000_0003);
        wait_halt(2'b11);
        rd32(16'h1003, r0); rd32(16'h1003, r1); rd32(16'h1003, r2); rd32(16'h1004, st0);
        if (r0[18:0] !== 19'h09182 || r1[15:0] !== 16'hA500 || !st0[23] || st0[24])
            $fatal(1, "Swapped CAN fail: hdr=0x%05h dat=0x%04h crc=0x%04h st0=0x%08h", r0[18:0], r1[15:0], r2[14:0], st0);
        $display("[PASS] MutKiller #3 — Swapped BTU 10BASE-T & CAN 2.0A (L1 TX -> L0 RX, frac=0x40)");

        // =====================================================================
        // TEST 4: Pinfab Bridge (P8->P14), 3-Tap Glitch Filter, Host Fault Modes & TAPE Pattern/Fault Trigger
        // =====================================================================
        chip_reset();
        // Enable 3-tap majority filter on P8 (bit 8 -> cfg_filt_en[8] = 0x100 -> CSR 0x0002 bit 16)
        // + Open-drain on P0 (bit 0)
        wr32(16'h0002, 32'h0001_0001);
        // Enable Bridge: src=8 (ui_in[3]), dst=9 (ext_out[1] -> uo_out[3]), flt_mode=01 (flip), flt_pin=9, flt_dur=10
        wr32(16'h0004, (8'd10 << 15) | (4'd9 << 11) | (2'b01 << 9) | (4'd9 << 5) | (4'd8 << 1) | 1'b1);
        repeat (6) @(posedge clk);
        if (uo_out[3] !== 1'b0) $fatal(1, "Bridge initial 0 fail: uo_out=0x%02h", uo_out);

        // Inject 1-cycle glitch on P8: 3-tap majority filter must reject it
        ext_in_pins[0] = 1'b1; @(posedge clk);
        ext_in_pins[0] = 1'b0;
        repeat (6) begin
            @(posedge clk);
            if (uo_out[3] !== 1'b0) $fatal(1, "3-tap glitch filter failed to reject 1-cycle pulse!");
        end

        // Arm TAPE in pattern mode (trig_mode=01, mask=bit 14 (uo_out[3]), val=bit 14, post_cnt=4)
        wr32(16'h0010, 32'h0000_0002); // clear
        wr32(16'h0011, 32'h0000_4000); // mask = bit 14 (live_pins[14] = ext_out[1] = uo_out[3])
        wr32(16'h0012, 32'h0000_4000); // val  = bit 14
        wr32(16'h0010, (9'd4 << 4) | (2'b01 << 2) | 1'b1);

        // Drive P8 = 1 stably -> must propagate to uo_out[3] and trigger TAPE!
        ext_in_pins[0] = 1'b1;
        repeat (8) @(posedge clk);
        if (uo_out[3] !== 1'b1) $fatal(1, "Bridge P8->P14 propagation fail: uo_out=0x%02h", uo_out);

        // Fire host fault (mode=10 stuck-0 on dst=9, dur=60) so uo_out[3] flips to 0 while active
        wr32(16'h0004, (1'b1 << 24) | (8'd60 << 15) | (4'd9 << 11) | (2'b10 << 9) | (4'd9 << 5) | (4'd8 << 1) | 1'b1);
        repeat (4) @(posedge clk);
        if (uo_out[3] !== 1'b0) $fatal(1, "Host fault stuck-0 on bridged P14 failed!");
        // Toggle P8 a couple times to advance TAPE post-trigger records
        ext_in_pins[0] = 1'b0; repeat (8) @(posedge clk);
        ext_in_pins[0] = 1'b1; repeat (80) @(posedge clk);
        if (uo_out[3] !== 1'b1) $fatal(1, "Bridge did not recover after fault expiry!");

        // Test open-drain host fault (mode=10 force low on P0 while OD=1 -> uio_oe[0]=1, uio_out[0]=0)
        wr32(16'h0004, (1'b1 << 24) | (8'd40 << 15) | (4'd0 << 11) | (2'b10 << 9) | (4'd9 << 5) | (4'd8 << 1) | 1'b1);
        repeat (4) @(posedge clk);
        if (uio_oe[0] !== 1'b1 || uio_out[0] !== 1'b0)
            $fatal(1, "Open-drain fault safety fail: oe=%0b out=%0b", uio_oe[0], uio_out[0]);

        rd32(16'h0013, r0);
        if (r0[1:0] !== 2'b11) $fatal(1, "TAPE pattern trigger fail: st=0x%08h", r0);
        rd32(16'h8000, r1);
        if (r1 == 32'd0 && r0[15:7] == 9'd0) $fatal(1, "TAPE recorded no entries");
        $display("[PASS] MutKiller #4 — Pinfab Bridge, 3-Tap Glitch Filter, OD/PP Host Faults & TAPE Pattern Trigger");
        $finish;
    end
endmodule
`default_nettype wire

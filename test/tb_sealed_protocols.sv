`timescale 1ns/1ps
`default_nettype none

interface tt_seal_if (input logic clk);
    logic [7:0] ui_in;
    logic [7:0] uo_out;
    logic [7:0] uio_in;
    logic [7:0] uio_out;
    logic [7:0] uio_oe;
    logic       ena;
    logic       rst_n;
    logic [7:0] ext_pull_en;
endinterface

module tb_sealed_protocols;
    logic clk = 1'b0;
    always #8.333 clk = ~clk; // 60.0 MHz

    tt_seal_if tif(clk);

    always @(*) begin
        for (int g = 0; g < 8; g++) begin
            if (tif.uio_oe[g])           tif.uio_in[g] = tif.uio_out[g];
            else if (tif.ext_pull_en[g]) tif.uio_in[g] = 1'b1;
            else                         tif.uio_in[g] = 1'b0;
        end
    end

    tt_um_umeshchess_metronome dut (
        .ui_in(tif.ui_in), .uo_out(tif.uo_out),
        .uio_in(tif.uio_in), .uio_out(tif.uio_out), .uio_oe(tif.uio_oe),
        .ena(tif.ena), .clk(clk), .rst_n(tif.rst_n)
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
            tif.ui_in[2] = tx[b];
            repeat (6) @(posedge clk);
            tif.ui_in[1] = 1'b1;
            rx[b]        = tif.uo_out[0];
            repeat (6) @(posedge clk);
            tif.ui_in[1] = 1'b0;
        end
    endtask

    task automatic wr32(input logic [15:0] addr, input logic [31:0] data);
        logic [7:0] d;
        tif.ui_in[1] = 1'b0; tif.ui_in[0] = 1'b0;
        repeat (4) @(posedge clk);
        spi_xfer(8'h80, d);
        spi_xfer(addr[15:8], d); spi_xfer(addr[7:0], d);
        spi_xfer(data[31:24], d); spi_xfer(data[23:16], d);
        spi_xfer(data[15:8],  d); spi_xfer(data[7:0],   d);
        repeat (4) @(posedge clk);
        tif.ui_in[0] = 1'b1;
        repeat (4) @(posedge clk);
    endtask

    task automatic rd32(input logic [15:0] addr, output logic [31:0] data);
        logic [7:0] d, b3, b2, b1, b0;
        tif.ui_in[1] = 1'b0; tif.ui_in[0] = 1'b0;
        repeat (4) @(posedge clk);
        spi_xfer(8'h00, d);
        spi_xfer(addr[15:8], d); spi_xfer(addr[7:0], d);
        spi_xfer(8'h00, d);
        spi_xfer(8'h00, b3); spi_xfer(8'h00, b2);
        spi_xfer(8'h00, b1); spi_xfer(8'h00, b0);
        data = {b3, b2, b1, b0};
        repeat (4) @(posedge clk);
        tif.ui_in[0] = 1'b1;
        repeat (4) @(posedge clk);
    endtask

    task automatic load_hex(input logic [15:0] base_addr, input string path);
        logic [31:0] mem [0:511];
        logic [7:0] d;
        int n;
        for (int i = 0; i < 512; i++) mem[i] = 32'hFFFF_FFFF;
        $readmemh(path, mem);
        n = 0;
        while (n < 512 && mem[n] !== 32'hFFFF_FFFF) n++;
        tif.ui_in[1] = 1'b0; tif.ui_in[0] = 1'b0;
        repeat (4) @(posedge clk);
        spi_xfer(8'hC0, d);
        spi_xfer(base_addr[15:8], d); spi_xfer(base_addr[7:0], d);
        for (int i = 0; i < n; i++) begin
            spi_xfer(mem[i][31:24], d); spi_xfer(mem[i][23:16], d);
            spi_xfer(mem[i][15:8],  d); spi_xfer(mem[i][7:0],   d);
        end
        repeat (4) @(posedge clk);
        tif.ui_in[0] = 1'b1;
        repeat (4) @(posedge clk);
    endtask

    task automatic chip_reset(input logic [7:0] pull_en);
        tif.ena = 1'b1; tif.rst_n = 1'b0;
        tif.ui_in = 8'h01; tif.ext_pull_en = pull_en;
        repeat (10) @(posedge clk);
        tif.rst_n = 1'b1;
        repeat (6) @(posedge clk);
    endtask

    task automatic wait_halt(input logic [1:0] mask, input int max_polls);
        logic [31:0] gs;
        for (int p = 0; p < max_polls; p++) begin
            rd32(16'h0005, gs);
            if ((gs[15:14] & mask) == mask) return;
            repeat (200) @(posedge clk);
        end
        rd32(16'h0005, gs);
        $fatal(1, "Timeout waiting for halt mask=%b (gstat=0x%08h)", mask, gs);
    endtask

    task automatic dump_tape(input string path);
        logic [31:0] st, w;
        int nrec, fd;
        wr32(16'h0010, 32'h0000_0000);
        rd32(16'h0013, st);
        nrec = st[16:8];
        if (st[2]) nrec = 512;
        fd = $fopen(path, "w");
        for (int i = 0; i < nrec; i++) begin
            rd32(16'h8000 + i[15:0], w);
            $fwrite(fd, "%08x\n", w);
        end
        $fclose(fd);
    endtask

    initial begin
        logic [31:0] r0, r1, st1;

        // =====================================================================
        // SEALED PROTOCOL 1: SENT (SAE J2716, 3.0 us tick = 180 cyc/tick)
        // Frame: Status=0x3, Data=[A,5,C,3,7,E], J2716-2010 CRC-4=0xF -> 0x3A5C37EF
        // =====================================================================
        chip_reset(8'h01); // pull-up idle HIGH on P0
        load_hex(16'h4000, "firmware/sent_tx.hex");
        load_hex(16'h5000, "firmware/sent_rx.hex");
        wr32(16'h0002, 32'h0000_0000);
        wr32(16'h0003, 32'h0000_0000); // Lane 0 owns P0
        wr32(16'h1000, mk_pincfg(4'd0, 4'd1, 4'd0, 4'd1, 4'd0, 4'd0, 3'd0, 1'b0, 1'b0, 1'b0));
        wr32(16'h1100, mk_pincfg(4'd4, 4'd1, 4'd4, 4'd1, 4'd0, 4'd0, 3'd0, 1'b0, 1'b0, 1'b0));
        wr32(16'h1001, 32'h0000_0820); wr32(16'h1101, 32'h0000_0820); // OSR=32, ISR=32
        wr32(16'h1007, 32'h0000_00B4); // BTU period = 180 cyc (3.000 us tick)
        wr32(16'h1002, 32'h3A5C_37EF);
        wr32(16'h0010, 32'h0000_0002);
        wr32(16'h0010, {19'd0, 9'd250, 2'd0, 1'b1, 1'b1}); // arm TAPE on TRACE_MARK
        wr32(16'h0001, 32'h0000_0003);
        wait_halt(2'b11, 400);
        rd32(16'h1103, r0); // Sync period in cycles (~10080)
        rd32(16'h1103, r1); // Packed 8 nibbles
        dump_tape("/tmp/sealed_round/sent.hex");
        if (r0 < 32'd10070 || r0 > 32'd10090 || r1 !== 32'h3A5C_37EF)
            $fatal(1, "[FAIL] SENT: sync_cyc=%0d (exp ~10080) nibbles=0x%08h (exp 0x3a5c37ef)", r0, r1);
        $display("[PASS] Sealed #1 — SENT (SAE J2716 3.0us/tick): sync=%0d cyc (56.0 ticks), nibbles=0x%08h", r0, r1);

        // =====================================================================
        // SEALED PROTOCOL 2: DShot600 (600 kbps, 100 cyc/bit, on-chip CRC-4)
        // Input 12-bit: throttle=1048 (0x418), telem=1 -> 0x831; expected frame=0x831A
        // =====================================================================
        chip_reset(8'h00); // idle LOW
        load_hex(16'h4000, "firmware/dshot600_tx.hex");
        load_hex(16'h5000, "firmware/dshot600_rx.hex");
        wr32(16'h0002, 32'h0000_0000);
        wr32(16'h0003, 32'h0000_0000);
        wr32(16'h1000, mk_pincfg(4'd0, 4'd1, 4'd0, 4'd1, 4'd0, 4'd0, 3'd0, 1'b0, 1'b0, 1'b0));
        wr32(16'h1100, mk_pincfg(4'd4, 4'd1, 4'd4, 4'd1, 4'd0, 4'd0, 3'd0, 1'b0, 1'b0, 1'b0));
        wr32(16'h1001, 32'h0000_0820); wr32(16'h1101, 32'h0000_0820);
        wr32(16'h1002, 32'h0000_0831); // 12-bit {throttle=1048, telem=1}; TX computes CRC-4=0xA
        wr32(16'h0010, 32'h0000_0002);
        wr32(16'h0010, {19'd0, 9'd250, 2'd0, 1'b1, 1'b1});
        wr32(16'h0001, 32'h0000_0003);
        wait_halt(2'b11, 200);
        rd32(16'h1103, r0); // 16-bit received frame
        rd32(16'h1103, r1); // on-chip XOR checksum residual (0 = OK)
        dump_tape("/tmp/sealed_round/dshot600.hex");
        if (r0[15:0] !== 16'h831A || r1 !== 32'd0)
            $fatal(1, "[FAIL] DShot600: frame=0x%04h (exp 0x831a) crc_res=%0d", r0[15:0], r1);
        $display("[PASS] Sealed #2 — DShot600 (600 kbps, 100 cyc/bit): frame=0x%04h (throttle=1048, telem=1, crc4=0xA, rx_chk=OK)", r0[15:0]);

        // =====================================================================
        // SEALED PROTOCOL 3: Modbus-RTU (1 Mbps 8N1 + 4-char gap + HW CRC-16/Modbus)
        // Request: Addr=0x01, FC=0x03 (Read Holding Regs), Start=0x000A, Qty=0x0002
        // Expected CRC-16/Modbus: 0x09E4 -> bytes on wire: 01 03 00 0A 00 02 E4 09
        // =====================================================================
        chip_reset(8'h01); // pull-up idle HIGH
        load_hex(16'h4000, "firmware/modbus_rtu_tx.hex");
        load_hex(16'h5000, "firmware/modbus_rtu_rx.hex");
        wr32(16'h0002, 32'h0000_0000);
        wr32(16'h0003, 32'h0000_0000);
        wr32(16'h1000, mk_pincfg(4'd0, 4'd1, 4'd0, 4'd1, 4'd0, 4'd0, 3'd0, 1'b0, 1'b1, 1'b1));
        wr32(16'h1100, mk_pincfg(4'd4, 4'd1, 4'd4, 4'd1, 4'd0, 4'd0, 3'd0, 1'b0, 1'b1, 1'b1));
        wr32(16'h1001, 32'h0000_0820); wr32(16'h1101, 32'h0000_0820);
        // BTU: period=60 (1 Mbps), NRZ(00), pol=0 (idle HIGH), diff=0, stuff=0
        wr32(16'h1007, 32'h0000_003C); wr32(16'h1107, 32'h0000_003C);
        wr32(16'h1008, {13'd0, 16'd30, 3'd0}); wr32(16'h1108, {13'd0, 16'd30, 3'd0});
        // HW CRC-16/Modbus: poly=0xA001, init=0xFFFF, xorout=0x0000, residue=0x0000, ref=1 (bit6=1, width=16)
        wr32(16'h1009, 32'h0000_A001); wr32(16'h1109, 32'h0000_A001);
        wr32(16'h100A, 32'h0000_FFFF); wr32(16'h110A, 32'h0000_FFFF);
        wr32(16'h100B, 32'h0000_0000); wr32(16'h110B, 32'h0000_0000);
        wr32(16'h100C, 32'h0000_0000); wr32(16'h110C, 32'h0000_0000);
        wr32(16'h100D, 32'h0000_0050); wr32(16'h110D, 32'h0000_0050);
        wr32(16'h1002, 32'h0A00_0301); // Bytes 0..3: 01 03 00 0A
        wr32(16'h1002, 32'h0000_0200); // Bytes 4..5: 00 02
        wr32(16'h0010, 32'h0000_0002);
        wr32(16'h0010, {19'd0, 9'd250, 2'd0, 1'b1, 1'b1});
        wr32(16'h0001, 32'h0000_0003);
        wait_halt(2'b11, 200);
        rd32(16'h1103, r0);
        rd32(16'h1103, r1);
        rd32(16'h1104, st1);
        dump_tape("/tmp/sealed_round/modbus_rtu.hex");
        if (r0 !== 32'h0A00_0301 || r1 !== 32'h09E4_0200 || !st1[23])
            $fatal(1, "[FAIL] Modbus-RTU: w0=0x%08h w1=0x%08h crc_ok=%0d", r0, r1, st1[23]);
        $display("[PASS] Sealed #3 — Modbus-RTU (1 Mbps 8N1 + 4-char gap + HW CRC-16): frame=01 03 00 0A 00 02 E4 09, crc_ok=1");
        $finish;
    end
endmodule

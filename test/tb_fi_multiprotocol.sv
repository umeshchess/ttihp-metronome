`timescale 1ns/1ps
`default_nettype none

interface tt_mfi_if (input logic clk);
    logic [7:0] ui_in;
    logic [7:0] uo_out;
    logic [7:0] uio_in;
    logic [7:0] uio_out;
    logic [7:0] uio_oe;
    logic       ena;
    logic       rst_n;
    logic [7:0] ext_pull_en;
endinterface

module tb_fi_multiprotocol;
    logic clk = 1'b0;
    always #8.333 clk = ~clk; // 60.0 MHz

    tt_mfi_if tif(clk);
    longint unsigned cyc = 0;
    always @(posedge clk) cyc <= cyc + 1;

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

    task automatic chip_reset();
        tif.ena = 1'b1; tif.rst_n = 1'b0;
        tif.ui_in = 8'h01; tif.ext_pull_en = 8'h00;
        repeat (10) @(posedge clk);
        tif.rst_n = 1'b1;
        repeat (6) @(posedge clk);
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

    // -------------------------------------------------------------------------
    // Setup 1: Low-Speed USB 1.5 Mbps (40 cyc/bit, NRZI + 6-ones stuff + CRC-16)
    // -------------------------------------------------------------------------
    task automatic setup_usb_run();
        chip_reset();
        load_hex(16'h4000, "firmware/usb_ls_tx_fi_lead.hex");
        load_hex(16'h5000, "firmware/usb_ls_rx_fi.hex");
        wr32(16'h0002, 32'h0000_0000);
        wr32(16'h0003, 32'h0000_0000); // Lane 0 owns P0/P1
        wr32(16'h1000, mk_pincfg(4'd0, 4'd2, 4'd0, 4'd2, 4'd0, 4'd0, 3'd0, 1'b0, 1'b1, 1'b1));
        wr32(16'h1100, mk_pincfg(4'd4, 4'd1, 4'd4, 4'd1, 4'd0, 4'd0, 3'd0, 1'b0, 1'b1, 1'b1));
        wr32(16'h1001, 32'h0000_0208); wr32(16'h1101, 32'h0000_0208);
        wr32(16'h1007, {2'd0, 1'b0, 1'b1, 1'b1, 1'b1, 2'b01, 8'd0, 16'd40});
        wr32(16'h1107, {2'd0, 1'b0, 1'b1, 1'b1, 1'b1, 2'b01, 8'd0, 16'd40});
        wr32(16'h1008, {13'd0, 16'd20, 3'd6});
        wr32(16'h1108, {13'd0, 16'd20, 3'd6});
        wr32(16'h1009, 32'h0000_A001); wr32(16'h1109, 32'h0000_A001);
        wr32(16'h100A, 32'h0000_FFFF); wr32(16'h110A, 32'h0000_FFFF);
        wr32(16'h100B, 32'h0000_FFFF); wr32(16'h110B, 32'h0000_FFFF);
        wr32(16'h100C, 32'h0000_B001); wr32(16'h110C, 32'h0000_B001);
        wr32(16'h100D, 32'h0000_0050); wr32(16'h110D, 32'h0000_0050);
        wr32(16'h1002, 32'h3CFF_FFC3); // 32-bit payload (triggers 2 HW 6-ones stuff bits)
        wr32(16'h0010, 32'h0000_0002); // clear TAPE
        wr32(16'h0010, {19'd0, 9'd250, 2'd0, 1'b1, 1'b1}); // arm TAPE on TRACE_MARK
    endtask

    // -------------------------------------------------------------------------
    // Setup 2: 10BASE-T Ethernet 10 Mbps (6 cyc/bit, Manchester + IEEE CRC-32)
    // -------------------------------------------------------------------------
    task automatic setup_eth_run();
        chip_reset();
        load_hex(16'h4000, "firmware/eth10_tx_fi_lead.hex");
        load_hex(16'h5000, "firmware/eth10_rx.hex");
        wr32(16'h0002, 32'h0000_0000);
        wr32(16'h0003, 32'h0000_0000); // Lane 0 owns P0
        wr32(16'h1000, mk_pincfg(4'd0, 4'd1, 4'd0, 4'd1, 4'd0, 4'd0, 3'd0, 1'b0, 1'b1, 1'b1));
        wr32(16'h1100, mk_pincfg(4'd4, 4'd1, 4'd4, 4'd1, 4'd0, 4'd0, 3'd0, 1'b0, 1'b1, 1'b1));
        wr32(16'h1001, 32'h0000_0820); wr32(16'h1101, 32'h0000_0820);
        wr32(16'h1007, 32'h0300_0006); wr32(16'h1107, 32'h0300_0006);
        wr32(16'h1008, 32'h0000_0018); wr32(16'h1108, 32'h0000_0018);
        wr32(16'h1009, 32'hEDB8_8320); wr32(16'h1109, 32'hEDB8_8320);
        wr32(16'h100A, 32'hFFFF_FFFF); wr32(16'h110A, 32'hFFFF_FFFF);
        wr32(16'h100B, 32'hFFFF_FFFF); wr32(16'h110B, 32'hFFFF_FFFF);
        wr32(16'h100C, 32'hDEBB_20E3); wr32(16'h110C, 32'hDEBB_20E3);
        wr32(16'h100D, 32'h0000_0060); wr32(16'h110D, 32'h0000_0060);
        wr32(16'h1002, 32'h534A_D555);
        wr32(16'h0010, 32'h0000_0002); // clear TAPE
        wr32(16'h0010, {19'd0, 9'd250, 2'd0, 1'b1, 1'b1}); // arm TAPE on TRACE_MARK
    endtask

    initial begin
        longint unsigned t_start, t_sop_rel, t_flt_lat, t0, t_fire_wait;
        int fd;
        logic [31:0] st, gstat, r0, r1, r2, flt_word;
        logic prev_p0;
        string dump_path;

        // Calibrate SPI fault latency on P0
        setup_usb_run();
        wr32(16'h0001, 32'h3);
        repeat (40) @(posedge clk);
        prev_p0 = tif.uio_in[0];
        fork
            begin
                t0 = cyc;
                wr32(16'h0004, (32'd1 << 24) | (32'd6 << 15) | (32'd0 << 11) | (32'd1 << 9));
            end
            begin
                while (tif.uio_in[0] === prev_p0 && (cyc - t0) < 2000) @(posedge clk);
                t_flt_lat = cyc - t0;
            end
        join

        // =====================================================================
        // PART 1: Low-Speed USB 1.5 Mbps (58 wire bits: 8 SYNC + 32 PAY + 2 STUFF + 16 CRC16)
        // =====================================================================
        setup_usb_run();
        wr32(16'h0001, 32'h3);
        t_start = cyc;
        repeat (40) @(posedge clk); // let SYS BTU_CTL, 1 drive J-idle before watching SOP edge
        prev_p0 = tif.uio_in[0];
        while (tif.uio_in[0] === prev_p0 && (cyc - t_start) < 2000) @(posedge clk);
        t_sop_rel = cyc - t_start;
        if (t_sop_rel <= t_flt_lat + 20)
            $fatal(1, "[USB-FI] Bad calibration: t_sop_rel=%0d <= t_flt_lat=%0d", t_sop_rel, t_flt_lat);
        while ((cyc - t_start) < 4200) @(posedge clk);
        rd32(16'h0005, gstat);
        rd32(16'h1104, st);
        rd32(16'h1103, r0); rd32(16'h1103, r1); rd32(16'h1103, r2);
        dump_tape("/tmp/fi_multi/usb_clean.hex");

        fd = $fopen("/tmp/fi_multi/usb_single.csv", "w");
        $fwrite(fd, "bit_idx,l0_halt,l1_halt,crc_ok,btu_rxerr,btu_eop,sync_hex,pay_hex,crc_hex\n");
        $fwrite(fd, "-1,%0d,%0d,%0d,%0d,%0d,%02x,%08x,%04x\n",
                gstat[14], gstat[15], st[23], st[24], st[25], r0[31:24], r1, r2[31:16]);
        $display("[USB-FI] Calibrated: t_sop_rel=%0d t_flt_lat=%0d clean_pay=0x%08x crc_ok=%0d", t_sop_rel, t_flt_lat, r1, st[23]);

        // Single-bit sweep across all 58 wire bits (flip P0 for 36 cycles = 90% of 40-cyc bit)
        flt_word = (32'd1 << 24) | (32'd36 << 15) | (32'd0 << 11) | (32'd1 << 9);
        for (int b = 0; b < 58; b++) begin
            setup_usb_run();
            wr32(16'h0001, 32'h3);
            t_start = cyc;
            t_fire_wait = (t_sop_rel + longint'(b) * 40 + 2) - t_flt_lat;
            while ((cyc - t_start) < t_fire_wait) @(posedge clk);
            wr32(16'h0004, flt_word);
            while ((cyc - t_start) < 4200) @(posedge clk);
            rd32(16'h0005, gstat);
            rd32(16'h1104, st);
            r0 = 0; r1 = 0; r2 = 0;
            if (gstat[15]) begin rd32(16'h1103, r0); rd32(16'h1103, r1); rd32(16'h1103, r2); end
            $sformat(dump_path, "/tmp/fi_multi/usb_bit_%02d.hex", b);
            dump_tape(dump_path);
            $fwrite(fd, "%0d,%0d,%0d,%0d,%0d,%0d,%02x,%08x,%04x\n",
                    b, gstat[14], gstat[15], st[23], st[24], st[25], r0[31:24], r1, r2[31:16]);
        end
        $fclose(fd);

        // USB LS Burst sweep: 2-bit, 3-bit, 4-bit bursts across payload+CRC (bits 8..54)
        fd = $fopen("/tmp/fi_multi/usb_burst.csv", "w");
        $fwrite(fd, "burst_bits,start_bit,l1_halt,crc_ok,btu_rxerr,btu_eop\n");
        for (int blen = 2; blen <= 4; blen++) begin
            int dur = blen * 40 - 4;
            for (int b = 8; b <= 58 - blen; b++) begin
                setup_usb_run();
                wr32(16'h0001, 32'h3);
                t_start = cyc;
                t_fire_wait = (t_sop_rel + longint'(b) * 40 + 2) - t_flt_lat;
                while ((cyc - t_start) < t_fire_wait) @(posedge clk);
                wr32(16'h0004, (32'd1 << 24) | (dur[7:0] << 15) | (32'd0 << 11) | (32'd1 << 9));
                while ((cyc - t_start) < 4200) @(posedge clk);
                rd32(16'h0005, gstat);
                rd32(16'h1104, st);
                $fwrite(fd, "%0d,%0d,%0d,%0d,%0d,%0d\n", blen, b, gstat[15], st[23], st[24], st[25]);
            end
        end
        $fclose(fd);

        // =====================================================================
        // PART 2: 10BASE-T Ethernet 10 Mbps (64 wire bits: 32 PAY + 32 IEEE CRC-32)
        // =====================================================================
        setup_eth_run();
        wr32(16'h0001, 32'h3);
        t_start = cyc;
        repeat (40) @(posedge clk); // let SYS BTU_CTL, 1 drive idle j_dp before watching SOP edge
        prev_p0 = tif.uio_in[0];
        while (tif.uio_in[0] === prev_p0 && (cyc - t_start) < 2000) @(posedge clk);
        t_sop_rel = cyc - t_start;
        if (t_sop_rel <= t_flt_lat + 20)
            $fatal(1, "[ETH-FI] Bad calibration: t_sop_rel=%0d <= t_flt_lat=%0d", t_sop_rel, t_flt_lat);
        while ((cyc - t_start) < 2200) @(posedge clk);
        rd32(16'h0005, gstat);
        rd32(16'h1104, st);
        rd32(16'h1103, r0); rd32(16'h1103, r1);
        dump_tape("/tmp/fi_multi/eth_clean.hex");

        fd = $fopen("/tmp/fi_multi/eth_single.csv", "w");
        $fwrite(fd, "bit_idx,l0_halt,l1_halt,crc_ok,btu_rxerr,pay_hex,fcs_hex\n");
        $fwrite(fd, "-1,%0d,%0d,%0d,%0d,%08x,%08x\n",
                gstat[14], gstat[15], st[23], st[24], r0, r1);
        $display("[ETH-FI] Calibrated: t_sop_rel=%0d t_flt_lat=%0d clean_pay=0x%08x crc_ok=%0d", t_sop_rel, t_flt_lat, r0, st[23]);

        // Single-bit sweep across all 64 wire bits (flip P0 for 5 cycles across 6-cyc Manchester bit)
        flt_word = (32'd1 << 24) | (32'd3 << 15) | (32'd0 << 11) | (32'd1 << 9);
        for (int b = 0; b < 64; b++) begin
            setup_eth_run();
            wr32(16'h0001, 32'h3);
            t_start = cyc;
            t_fire_wait = (t_sop_rel + longint'(b) * 6 - 3) - t_flt_lat;
            while ((cyc - t_start) < t_fire_wait) @(posedge clk);
            wr32(16'h0004, flt_word);
            while ((cyc - t_start) < 2200) @(posedge clk);
            rd32(16'h0005, gstat);
            rd32(16'h1104, st);
            r0 = 0; r1 = 0;
            if (gstat[15]) begin rd32(16'h1103, r0); rd32(16'h1103, r1); end
            $sformat(dump_path, "/tmp/fi_multi/eth_bit_%02d.hex", b);
            dump_tape(dump_path);
            $fwrite(fd, "%0d,%0d,%0d,%0d,%0d,%08x,%08x\n",
                    b, gstat[14], gstat[15], st[23], st[24], r0, r1);
        end
        $fclose(fd);

        // 10BASE-T Burst sweep: 2-bit, 3-bit, 4-bit bursts across all 64 bits
        fd = $fopen("/tmp/fi_multi/eth_burst.csv", "w");
        $fwrite(fd, "burst_bits,start_bit,l1_halt,crc_ok,btu_rxerr\n");
        for (int blen = 2; blen <= 4; blen++) begin
            int dur = blen * 6 - 1;
            for (int b = 0; b <= 64 - blen; b++) begin
                setup_eth_run();
                wr32(16'h0001, 32'h3);
                t_start = cyc;
                t_fire_wait = (t_sop_rel + longint'(b) * 6 - 3) - t_flt_lat;
                while ((cyc - t_start) < t_fire_wait) @(posedge clk);
                wr32(16'h0004, (32'd1 << 24) | (dur[7:0] << 15) | (32'd0 << 11) | (32'd1 << 9));
                while ((cyc - t_start) < 2200) @(posedge clk);
                rd32(16'h0005, gstat);
                rd32(16'h1104, st);
                $fwrite(fd, "%0d,%0d,%0d,%0d,%0d\n", blen, b, gstat[15], st[23], st[24]);
            end
        end
        $fclose(fd);

        $display("[MULTI-FI] All USB LS & 10BASE-T sweeps complete.");
        $finish;
    end
endmodule

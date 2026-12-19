`timescale 1ns/1ps
`default_nettype none

interface tt_fi_if (input logic clk);
    logic [7:0] ui_in;
    logic [7:0] uo_out;
    logic [7:0] uio_in;
    logic [7:0] uio_out;
    logic [7:0] uio_oe;
    logic       ena;
    logic       rst_n;
    logic [7:0] ext_pull_en;
endinterface

module tb_fi_sweep;
    logic clk = 1'b0;
    always #8.333 clk = ~clk; // 60.0 MHz

    tt_fi_if tif(clk);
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
        tif.ui_in = 8'h01; tif.ext_pull_en = 8'h01;
        repeat (10) @(posedge clk);
        tif.rst_n = 1'b1;
        repeat (6) @(posedge clk);
    endtask

    task automatic setup_can_run();
        chip_reset();
        load_hex(16'h4000, "firmware/can_tx_fi_lead.hex");
        load_hex(16'h5000, "firmware/can_rx.hex");
        wr32(16'h0003, 32'h0000_0000);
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
        wr32(16'h1002, 32'h1230_4000); // SOF(0)+ID(0x123)+CTRL+DLC(2)
        wr32(16'h1002, 32'hA500_0000); // DATA 0xA5, 0x00 (triggers CAN 5-bit stuffing)
        // Arm TAPE: immediate trigger, post_cnt=250
        wr32(16'h0010, 32'h0000_0002); // clear
        wr32(16'h0010, {19'd0, 9'd250, 2'd0, 1'b0, 1'b1}); // arm
    endtask

    task automatic dump_tape(input string path);
        logic [31:0] st, w;
        int nrec, fd;
        wr32(16'h0010, 32'h0000_0000); // disarm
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
        longint unsigned t_start, t_sof_rel, t_wr_start, t_wr_len;
        longint unsigned t_fire_wait, t_now;
        int fd_log, wire_bits, rx_halted;
        logic [31:0] st, gstat, r0, r1, r2, flt_word;
        logic [63:0] clean_wire;
        string dump_path;

        // Measure exact cycle duration of one wr32() call (from call to bus_wr strobe)
        setup_can_run();
        t_wr_start = cyc;
        wr32(16'h0004, 32'h0000_0000);
        t_wr_len = cyc - t_wr_start;

        // ---------------------------------------------------------------------
        // Pass 0: Clean baseline — measure exact SOF offset & sample clean wire bits
        // ---------------------------------------------------------------------
        setup_can_run();
        wr32(16'h0001, 32'h3);
        t_start = cyc;
        while (tif.uio_in[0] === 1'b1 && (cyc - t_start) < 2000) @(posedge clk);
        t_sof_rel = cyc - t_start;
        // Sample 64 physical wire bit periods centered at +30 cycles
        clean_wire = 64'd0;
        repeat (30) @(posedge clk);
        for (int b = 0; b < 64; b++) begin
            clean_wire[b] = tif.uio_in[0];
            repeat (60) @(posedge clk);
        end
        // Wait for both lanes to halt
        repeat (1000) @(posedge clk);
        rd32(16'h0005, gstat);
        rd32(16'h1104, st);
        rd32(16'h1103, r0); rd32(16'h1103, r1); rd32(16'h1103, r2);
        dump_tape("/tmp/fi_sweep/bit_clean.hex");

        // Count active wire bits up to CRC delimiter (last dominant bit + 1 delimiter)
        // Expected: 50 logical bits (19 hdr + 16 data + 15 crc) + stuff bits + 1 CRC delim
        // Find last 0 bit within first 62 bits; frame ends right after CRC15 (followed by 10 recessive 1s)
        wire_bits = 54;
        for (int b = 61; b >= 45; b--) begin
            if (clean_wire[b] == 1'b0) begin
                wire_bits = b + 2; // include CRC delimiter right after last dominant bit
                break;
            end
        end

        fd_log = $fopen("/tmp/fi_sweep/results.csv", "w");
        $fwrite(fd_log, "bit_idx,clean_val,l0_halt,l1_halt,crc_ok,btu_rxerr,hdr_hex,dat_hex,crc_hex,t_sof_rel,t_wr_len\n");
        $fwrite(fd_log, "-1,1,%0d,%0d,%0d,%0d,%05x,%04x,%04x,%0d,%0d\n",
                gstat[14], gstat[15], st[23], st[24], r0[18:0], r1[15:0], r2[14:0], t_sof_rel, t_wr_len);
        $display("[FI-SWEEP] Baseline clean: t_sof_rel=%0d t_wr_len=%0d wire_bits=%0d crc_ok=%0d rxerr=%0d hdr=%05h dat=%04h crc=%04h",
                 t_sof_rel, t_wr_len, wire_bits, st[23], st[24], r0[18:0], r1[15:0], r2[14:0]);

        // ---------------------------------------------------------------------
        // Pass 1..wire_bits: Inject 54-cycle bit-flip centered on EVERY wire bit
        // ---------------------------------------------------------------------
        // REG 0x0004: flt_mode=01(flip), flt_pin=0, flt_dur=54 (bits [22:15]), host_fault_fire=1 (bit 24)
        flt_word = (32'd1 << 24) | (32'd54 << 15) | (32'd0 << 11) | (32'd1 << 9);

        for (int b = 0; b < wire_bits; b++) begin
            setup_can_run();
            wr32(16'h0001, 32'h3);
            t_start = cyc;

            // Target fault_fire to land 3 cycles into wire bit `b` (covers cyc +3..+57 of the 60-cyc bit)
            // wr32 bus_wr triggers ~12 cycles before wr32 returns (after last SPI byte + 4 cyc CS hold + 4 cyc gap)
            t_fire_wait = (t_sof_rel + longint'(b) * 60 + 15) - t_wr_len;
            while ((cyc - t_start) < t_fire_wait) @(posedge clk);
            wr32(16'h0004, flt_word);

            // Wait for frame to finish (up to 4800 cycles after start)
            while ((cyc - t_start) < 4800) @(posedge clk);
            rd32(16'h0005, gstat);
            rd32(16'h1104, st);
            r0 = 32'd0; r1 = 32'd0; r2 = 32'd0;
            if (gstat[15]) begin
                rd32(16'h1103, r0);
                rd32(16'h1103, r1);
                rd32(16'h1103, r2);
            end
            $sformat(dump_path, "/tmp/fi_sweep/bit_%02d.hex", b);
            dump_tape(dump_path);
            $fwrite(fd_log, "%0d,%0d,%0d,%0d,%0d,%0d,%05x,%04x,%04x,%0d,%0d\n",
                    b, clean_wire[b], gstat[14], gstat[15], st[23], st[24], r0[18:0], r1[15:0], r2[14:0], t_sof_rel, t_wr_len);
        end

        $fclose(fd_log);
        $display("[FI-SWEEP] Completed %0d single-bit hardware fault injections + baseline.", wire_bits);
        $finish;
    end
endmodule
`default_nettype wire

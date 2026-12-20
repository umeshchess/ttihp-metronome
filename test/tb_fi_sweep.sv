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

    task automatic setup_can_run_rxdiv(
        input logic        filt_p0,
        input logic [15:0] rx_period,
        input logic [7:0]  rx_frac,
        input logic [15:0] rx_ph
    );
        chip_reset();
        load_hex(16'h4000, "firmware/can_tx_fi_lead.hex");
        load_hex(16'h5000, "firmware/can_rx.hex");
        wr32(16'h0002, {11'd0, 12'd0, filt_p0, 8'h00}); // bit 8 = 3-tap glitch filter on P0
        wr32(16'h0003, 32'h0000_0000);
        wr32(16'h1000, mk_pincfg(4'd0, 4'd1, 4'd0, 4'd1, 4'd0, 4'd0, 3'd0, 1'b0, 1'b0, 1'b0));
        wr32(16'h1100, mk_pincfg(4'd4, 4'd1, 4'd4, 4'd1, 4'd0, 4'd0, 3'd0, 1'b0, 1'b0, 1'b0));
        wr32(16'h1001, 32'h0000_0820); wr32(16'h1101, 32'h0000_0820);
        wr32(16'h1007, 32'h3000_003C);
        wr32(16'h1107, {8'h30, rx_frac, rx_period});
        wr32(16'h1008, {13'd0, 16'd30, 3'd5});
        wr32(16'h1108, {13'd0, rx_ph, 3'd5});
        wr32(16'h1009, 32'h8B32_0000); wr32(16'h1109, 32'h8B32_0000);
        wr32(16'h100A, 32'h0); wr32(16'h110A, 32'h0);
        wr32(16'h100B, 32'h0); wr32(16'h110B, 32'h0);
        wr32(16'h100C, 32'h0); wr32(16'h110C, 32'h0);
        wr32(16'h100D, 32'hF); wr32(16'h110D, 32'hF);
        wr32(16'h1002, 32'h1230_4000); // SOF(0)+ID(0x123)+CTRL+DLC(2)
        wr32(16'h1002, 32'hA500_0000); // DATA 0xA5, 0x00 (triggers 2 HW stuff bits)
        wr32(16'h0010, 32'h0000_0002); // clear TAPE
        wr32(16'h0010, {19'd0, 9'd250, 2'd0, 1'b0, 1'b1}); // arm TAPE
    endtask

    task automatic setup_can_run(input logic filt_p0);
        setup_can_run_rxdiv(filt_p0, 16'd60, 8'd0, 16'd30);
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
        longint unsigned t_start, t_sof_rel, t_flt_lat, t0, t_fire_wait, t_fire2;
        int fd_log, fd_wp, fd_burst, wire_bits;
        logic [31:0] st, gstat, r0, r1, r2, flt_word;
        logic [63:0] clean_wire;
        string dump_path;

        // Calibrate exact cycle latency from wr32(0x0004) call to P0 pad flip
        setup_can_run(1'b0);
        wr32(16'h0001, 32'h3);
        repeat (40) @(posedge clk); // P0 is driven recessive 1 during idle lead-in
        fork
            begin
                t0 = cyc;
                wr32(16'h0004, (32'd1 << 24) | (32'd6 << 15) | (32'd0 << 11) | (32'd1 << 9));
            end
            begin
                while (tif.uio_in[0] === 1'b1) @(posedge clk);
                t_flt_lat = cyc - t0;
            end
        join

        // ---------------------------------------------------------------------
        // Pass 0: Clean baseline
        // ---------------------------------------------------------------------
        setup_can_run(1'b0);
        wr32(16'h0001, 32'h3);
        t_start = cyc;
        while (tif.uio_in[0] === 1'b1 && (cyc - t_start) < 2000) @(posedge clk);
        t_sof_rel = cyc - t_start;
        clean_wire = 64'd0;
        repeat (30) @(posedge clk);
        for (int b = 0; b < 64; b++) begin
            clean_wire[b] = tif.uio_in[0];
            repeat (60) @(posedge clk);
        end
        repeat (1000) @(posedge clk);
        rd32(16'h0005, gstat);
        rd32(16'h1104, st);
        rd32(16'h1103, r0); rd32(16'h1103, r1); rd32(16'h1103, r2);
        dump_tape("/tmp/fi_sweep/bit_clean.hex");

        wire_bits = 53;
        for (int b = 61; b >= 45; b--) begin
            if (clean_wire[b] == 1'b0) begin
                wire_bits = b + 2;
                break;
            end
        end

        fd_log = $fopen("/tmp/fi_sweep/results.csv", "w");
        $fwrite(fd_log, "bit_idx,clean_val,l0_halt,l1_halt,crc_ok,btu_rxerr,hdr_hex,dat_hex,crc_hex,t_sof_rel,t_flt_lat\n");
        $fwrite(fd_log, "-1,1,%0d,%0d,%0d,%0d,%05x,%04x,%04x,%0d,%0d\n",
                gstat[14], gstat[15], st[23], st[24], r0[18:0], r1[15:0], r2[14:0], t_sof_rel, t_flt_lat);
        $display("[FI-SWEEP] Calibrated: t_sof_rel=%0d t_flt_lat=%0d wire_bits=%0d", t_sof_rel, t_flt_lat, wire_bits);

        // ---------------------------------------------------------------------
        // Exp A: Single-bit full-frame sweep (53 wire bits, dur=54, phase=+3)
        // ---------------------------------------------------------------------
        flt_word = (32'd1 << 24) | (32'd54 << 15) | (32'd0 << 11) | (32'd1 << 9);
        for (int b = 0; b < wire_bits; b++) begin
            setup_can_run(1'b0);
            wr32(16'h0001, 32'h3);
            t_start = cyc;
            t_fire_wait = (t_sof_rel + longint'(b) * 60 + 3) - t_flt_lat;
            while ((cyc - t_start) < t_fire_wait) @(posedge clk);
            wr32(16'h0004, flt_word);
            while ((cyc - t_start) < 4800) @(posedge clk);
            rd32(16'h0005, gstat);
            rd32(16'h1104, st);
            r0 = 0; r1 = 0; r2 = 0;
            if (gstat[15]) begin rd32(16'h1103, r0); rd32(16'h1103, r1); rd32(16'h1103, r2); end
            $sformat(dump_path, "/tmp/fi_sweep/bit_%02d.hex", b);
            dump_tape(dump_path);
            $fwrite(fd_log, "%0d,%0d,%0d,%0d,%0d,%0d,%05x,%04x,%04x,%0d,%0d\n",
                    b, clean_wire[b], gstat[14], gstat[15], st[23], st[24], r0[18:0], r1[15:0], r2[14:0], t_sof_rel, t_flt_lat);
        end
        $fclose(fd_log);

        // ---------------------------------------------------------------------
        // Exp B: Pulse Width x Phase Sweep around DPLL sample point (bit 20, DATA)
        //        Comparing 3-tap majority glitch filter OFF (0) vs ON (1)
        // ---------------------------------------------------------------------
        begin
            static int widths[7] = '{1, 2, 3, 5, 10, 20, 40};
            static int phases[11] = '{0, 10, 20, 26, 28, 30, 32, 34, 38, 45, 52};
            int dur, ph;
            fd_wp = $fopen("/tmp/fi_sweep/width_phase.csv", "w");
            $fwrite(fd_wp, "filt_en,dur_cyc,phase_cyc,l1_halt,crc_ok,btu_rxerr,dat_hex\n");
            for (int flt = 0; flt < 2; flt++) begin
                for (int wi = 0; wi < 7; wi++) begin
                    for (int pi = 0; pi < 11; pi++) begin
                        dur = widths[wi];
                        ph  = phases[pi];
                        setup_can_run(flt[0]);
                        wr32(16'h0001, 32'h3);
                        t_start = cyc;
                        t_fire_wait = (t_sof_rel + 20 * 60 + ph) - t_flt_lat;
                        while ((cyc - t_start) < t_fire_wait) @(posedge clk);
                        wr32(16'h0004, (32'd1 << 24) | (dur[7:0] << 15) | (32'd0 << 11) | (32'd1 << 9));
                        while ((cyc - t_start) < 4800) @(posedge clk);
                        rd32(16'h0005, gstat);
                        rd32(16'h1104, st);
                        r0 = 0; r1 = 0;
                        if (gstat[15]) begin rd32(16'h1103, r0); rd32(16'h1103, r1); end
                        $fwrite(fd_wp, "%0d,%0d,%0d,%0d,%0d,%0d,%04x\n",
                                flt, dur, ph, gstat[15], st[23], st[24], r1[15:0]);
                    end
                end
            end
            $fclose(fd_wp);
        end

        // ---------------------------------------------------------------------
        // Exp C: Multi-Bit Contiguous Bursts (2/3/4 bits) + Separated 2-Bit Faults
        // ---------------------------------------------------------------------
        begin
            static int b_durs[3] = '{114, 174, 234};
            static int b1_list[4] = '{2, 8, 17, 22};
            static int d_list[5]  = '{12, 15, 18, 22, 26};
            int dur, nbits, b1, b2;
            fd_burst = $fopen("/tmp/fi_sweep/burst_2bit.csv", "w");
            $fwrite(fd_burst, "kind,start_bit,param,l1_halt,crc_ok,btu_rxerr,hdr_hex,dat_hex\n");

            // Contiguous bursts across frame (every bit 0..48 for 2-bit, 3-bit, 4-bit -> 147 runs)
            for (int di = 0; di < 3; di++) begin
                dur = b_durs[di];
                nbits = di + 2;
                for (int b = 0; b <= 48; b++) begin
                    setup_can_run(1'b0);
                    wr32(16'h0001, 32'h3);
                    t_start = cyc;
                    t_fire_wait = (t_sof_rel + longint'(b) * 60 + 3) - t_flt_lat;
                    while ((cyc - t_start) < t_fire_wait) @(posedge clk);
                    wr32(16'h0004, (32'd1 << 24) | (dur[7:0] << 15) | (32'd0 << 11) | (32'd1 << 9));
                    while ((cyc - t_start) < 4800) @(posedge clk);
                    rd32(16'h0005, gstat);
                    rd32(16'h1104, st);
                    r0 = 0; r1 = 0;
                    if (gstat[15]) begin rd32(16'h1103, r0); rd32(16'h1103, r1); end
                    $fwrite(fd_burst, "burst,%0d,%0d,%0d,%0d,%0d,%05x,%04x\n",
                            b, nbits, gstat[15], st[23], st[24], r0[18:0], r1[15:0]);
                end
            end

            // Separated 2-bit faults (20 pairs)
            for (int i = 0; i < 4; i++) begin
                for (int j = 0; j < 5; j++) begin
                    b1 = b1_list[i];
                    b2 = b1 + d_list[j];
                    if (b2 < 52) begin
                        setup_can_run(1'b0);
                        wr32(16'h0001, 32'h3);
                        t_start = cyc;
                        t_fire_wait = (t_sof_rel + longint'(b1) * 60 + 3) - t_flt_lat;
                        while ((cyc - t_start) < t_fire_wait) @(posedge clk);
                        wr32(16'h0004, (32'd1 << 24) | (32'd54 << 15) | (32'd0 << 11) | (32'd1 << 9));
                        t_fire2 = (t_sof_rel + longint'(b2) * 60 + 3) - t_flt_lat;
                        while ((cyc - t_start) < t_fire2) @(posedge clk);
                        wr32(16'h0004, (32'd1 << 24) | (32'd54 << 15) | (32'd0 << 11) | (32'd1 << 9));
                        while ((cyc - t_start) < 4800) @(posedge clk);
                        rd32(16'h0005, gstat);
                        rd32(16'h1104, st);
                        r0 = 0; r1 = 0;
                        if (gstat[15]) begin rd32(16'h1103, r0); rd32(16'h1103, r1); end
                        $fwrite(fd_burst, "dual_bit,%0d,%0d,%0d,%0d,%0d,%05x,%04x\n",
                                b1, b2, gstat[15], st[23], st[24], r0[18:0], r1[15:0]);
                    end
                end
            end
            $fclose(fd_burst);
        end

        // ---------------------------------------------------------------------
        // Exp D: Bit-Rate Mismatch Tolerance (shared 60 MHz clock; mismatched
        //        Bresenham TX vs RX bit-time divisors, with & without FI)
        //        Sweeps -10..-1, 0, +1..+10 percent (incl. +/-1, 2, 3, 5%)
        // ---------------------------------------------------------------------
        begin
            // Signed RX period mismatch % relative to TX nominal 60.00 cycles/bit
            // RX_cycles = 60 * (1 + pct/100) encoded as (period + frac/256)
            static int pcts[19]   = '{-12, -10,  -9,  -8,  -5,  -3,  -2,  -1,   0,   1,   2,   3,   5,   8,  10,  11,  12,  14,  15};
            static int rx_per[19] = '{ 52,  54,  54,  55,  57,  58,  58,  59,  60,  60,  61,  61,  63,  64,  66,  66,  67,  68,  69};
            static int rx_frc[19] = '{205,   0, 154,  51,   0,  51, 205, 102,   0, 154,  51, 205,   0, 205,   0, 154,  51, 102,   0};
            static int rx_phs[19] = '{ 26,  27,  27,  28,  28,  29,  29,  30,  30,  30,  31,  31,  31,  32,  33,  33,  34,  34,  34};
            int fd_br;
            fd_br = $fopen("/tmp/fi_sweep/bitrate_mismatch.csv", "w");
            $fwrite(fd_br, "mismatch_pct,rx_period,rx_frac,rx_ph,fi_en,l0_halt,l1_halt,crc_ok,btu_rxerr,hdr_hex,dat_hex,crc_hex\n");
            for (int fi = 0; fi < 2; fi++) begin
                for (int idx = 0; idx < 19; idx++) begin
                    setup_can_run_rxdiv(1'b0, rx_per[idx][15:0], rx_frc[idx][7:0], rx_phs[idx][15:0]);
                    wr32(16'h0001, 32'h3);
                    t_start = cyc;
                    if (fi == 1) begin
                        // Inject 54-cycle bit flip on DATA bit 20
                        t_fire_wait = (t_sof_rel + 20 * 60 + 3) - t_flt_lat;
                        while ((cyc - t_start) < t_fire_wait) @(posedge clk);
                        wr32(16'h0004, (32'd1 << 24) | (32'd54 << 15) | (32'd0 << 11) | (32'd1 << 9));
                    end
                    while ((cyc - t_start) < 5600) @(posedge clk);
                    rd32(16'h0005, gstat);
                    rd32(16'h1104, st);
                    r0 = 0; r1 = 0; r2 = 0;
                    if (gstat[15]) begin rd32(16'h1103, r0); rd32(16'h1103, r1); rd32(16'h1103, r2); end
                    $fwrite(fd_br, "%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%05x,%04x,%04x\n",
                            pcts[idx], rx_per[idx], rx_frc[idx], rx_phs[idx], fi,
                            gstat[14], gstat[15], st[23], st[24], r0[18:0], r1[15:0], r2[14:0]);
                end
            end
            $fclose(fd_br);
        end

        $display("[FI-SWEEP] All 4 experiments completed (Exp A: %0d bits, Exp B: 154 width/phase, Exp C: 167 burst/2-bit, Exp D: 38 bitrate mismatch).", wire_bits);
        $finish;
    end
endmodule
`default_nettype wire

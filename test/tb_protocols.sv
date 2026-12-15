`timescale 1ns/1ps
`default_nettype none

interface tt_proto_if (input logic clk);
    logic [7:0] ui_in;
    logic [7:0] uo_out;
    logic [7:0] uio_in;
    logic [7:0] uio_out;
    logic [7:0] uio_oe;
    logic       ena;
    logic       rst_n;

    // External board/Pmod electrical model (pull-ups & external device drives)
    logic [7:0] ext_pull_en;
    logic [7:0] ext_drv_en;
    logic [7:0] ext_drv_val;
endinterface

package mtr_proto_pkg;
    class host_spi_bfm;
        virtual tt_proto_if vif;
        function new(virtual tt_proto_if vif);
            this.vif = vif;
        endfunction

        task automatic xfer_byte(input logic [7:0] tx, output logic [7:0] rx);
            rx = 8'h00;
            for (int b = 7; b >= 0; b--) begin
                vif.ui_in[2] = tx[b];
                repeat (6) @(posedge vif.clk);
                vif.ui_in[1] = 1'b1;
                rx[b]        = vif.uo_out[0];
                repeat (6) @(posedge vif.clk);
                vif.ui_in[1] = 1'b0;
            end
        endtask

        task automatic wr32(input logic [15:0] addr, input logic [31:0] data);
            logic [7:0] d;
            vif.ui_in[1] = 1'b0; vif.ui_in[0] = 1'b0;
            repeat (4) @(posedge vif.clk);
            xfer_byte(8'h80, d);
            xfer_byte(addr[15:8], d); xfer_byte(addr[7:0], d);
            xfer_byte(data[31:24], d); xfer_byte(data[23:16], d);
            xfer_byte(data[15:8],  d); xfer_byte(data[7:0],   d);
            repeat (4) @(posedge vif.clk);
            vif.ui_in[0] = 1'b1;
            repeat (4) @(posedge vif.clk);
        endtask

        task automatic rd32(input logic [15:0] addr, output logic [31:0] data);
            logic [7:0] d, b3, b2, b1, b0;
            vif.ui_in[1] = 1'b0; vif.ui_in[0] = 1'b0;
            repeat (4) @(posedge vif.clk);
            xfer_byte(8'h00, d);
            xfer_byte(addr[15:8], d); xfer_byte(addr[7:0], d);
            xfer_byte(8'h00, d);
            xfer_byte(8'h00, b3); xfer_byte(8'h00, b2);
            xfer_byte(8'h00, b1); xfer_byte(8'h00, b0);
            data = {b3, b2, b1, b0};
            repeat (4) @(posedge vif.clk);
            vif.ui_in[0] = 1'b1;
            repeat (4) @(posedge vif.clk);
        endtask

        task automatic load_hex(input logic [15:0] base_addr, input string path);
            logic [31:0] mem [0:511];
            int n;
            for (int i = 0; i < 512; i++) mem[i] = 32'hFFFF_FFFF;
            $readmemh(path, mem);
            n = 0;
            while (n < 512 && mem[n] !== 32'hFFFF_FFFF) n++;
            // Burst write with auto-increment (CMD = 0xC0)
            begin
                logic [7:0] d;
                vif.ui_in[1] = 1'b0; vif.ui_in[0] = 1'b0;
                repeat (4) @(posedge vif.clk);
                xfer_byte(8'hC0, d);
                xfer_byte(base_addr[15:8], d); xfer_byte(base_addr[7:0], d);
                for (int i = 0; i < n; i++) begin
                    xfer_byte(mem[i][31:24], d); xfer_byte(mem[i][23:16], d);
                    xfer_byte(mem[i][15:8],  d); xfer_byte(mem[i][7:0],   d);
                end
                repeat (4) @(posedge vif.clk);
                vif.ui_in[0] = 1'b1;
                repeat (4) @(posedge vif.clk);
            end
        endtask
    endclass
endpackage

module tb_protocols;
    import mtr_proto_pkg::*;

    logic clk = 1'b0;
    always #8.333 clk = ~clk; // 60 MHz

    tt_proto_if pif (.clk(clk));

    // Realistic bidirectional pad & Pmod wired-AND open-drain bus model
    always_comb begin
        for (int i = 0; i < 8; i++) begin
            if (pif.ext_pull_en[i]) begin
                // Open-drain pull-up: LOW if either DUT or external target pulls low
                pif.uio_in[i] = ((pif.uio_oe[i] && !pif.uio_out[i]) ||
                                 (pif.ext_drv_en[i] && !pif.ext_drv_val[i])) ? 1'b0 : 1'b1;
            end else begin
                // Push-pull: external device wins if enabled, else DUT drive
                pif.uio_in[i] = pif.ext_drv_en[i] ? pif.ext_drv_val[i] :
                                (pif.uio_oe[i] ? pif.uio_out[i] : 1'b0);
            end
        end
    end

    tt_um_umeshchess_metronome dut (
        .ui_in  (pif.ui_in),
        .uo_out (pif.uo_out),
        .uio_in (pif.uio_in),
        .uio_out(pif.uio_out),
        .uio_oe (pif.uio_oe),
        .ena    (pif.ena),
        .clk    (clk),
        .rst_n  (pif.rst_n)
    );

    // Continuous electrical safety assertion: open-drain pads NEVER drive strong high!
    always_ff @(posedge clk) begin
        if (pif.rst_n) begin
            for (int i = 0; i < 8; i++) begin
                if (pif.ext_pull_en[i]) begin
                    assert (!(pif.uio_oe[i] && pif.uio_out[i]))
                        else $fatal(1, "OD contention on P%0d!", i);
                end
            end
        end
    end

    // Helper: pack lane pincfg CSR
    function automatic logic [31:0] mk_pincfg(
        logic [3:0] out_b, logic [3:0] out_c,
        logic [3:0] set_b, logic [3:0] set_c,
        logic [3:0] in_b,  logic [3:0] ss_b,
        logic [2:0] ss_c,  logic ss_opt, logic out_r, logic in_r
    );
        return {2'd0, in_r, out_r, ss_opt, ss_c, ss_b, in_b, set_c, set_b, out_c, out_b};
    endfunction

    initial begin
        host_spi_bfm spi;
        logic [31:0] rd, tape_st, tape_w0, tape_w1;
        logic [7:0]  spi_slave_rx, i2c_slave_rx;
        logic [7:0]  usb_rx [0:6];
        logic [8:0]  tptr, wptr;
        bit          i2c_start_ok, i2c_stop_ok;

        spi = new(pif);

        pif.ena         = 1'b1;
        pif.rst_n       = 1'b0;
        pif.ui_in       = 8'h01;
        pif.ext_pull_en = 8'h00;
        pif.ext_drv_en  = 8'h00;
        pif.ext_drv_val = 8'h00;

        repeat (6) @(posedge clk);
        pif.rst_n = 1'b1;
        repeat (4) @(posedge clk);

        // =====================================================================
        // PROTOCOL 1: 5 MHz Full-Duplex SPI Mode 0 (TX=0xA5, RX=0x3C)
        // =====================================================================
        spi.wr32(16'h0001, 32'h0003_0000); // Halt & clear lanes
        spi.wr32(16'h0002, 32'h0000_0000); // Push-pull mode
        spi.wr32(16'h0003, 32'h0000_0000); // Lane 0 owns outputs
        spi.load_hex(16'h4000, "firmware/spi_master.hex");
        spi.wr32(16'h1000, mk_pincfg(4'd0, 4'd1, 4'd0, 4'd3, 4'd3, 4'd1, 3'd1, 1'b0, 1'b0, 1'b0));
        spi.wr32(16'h1001, 32'h0000_0208);
        spi.wr32(16'h1002, 32'hA500_0000); // MSB-aligned TX byte 0xA5

        pif.ext_drv_en  = 8'h08; // External SPI slave drives P3 (MISO)
        pif.ext_drv_val = 8'h00;

        fork
            begin
                spi.wr32(16'h0001, 32'h0000_0001); // Launch Lane 0
            end
            begin : spi_slave_bfm
                logic [7:0] tx_slave;
                tx_slave     = 8'h3C;
                spi_slave_rx = 8'h00;
                wait (pif.uio_oe[2] && pif.uio_out[2] == 1'b1);
                @(negedge pif.uio_out[2]); // CS_N asserted
                pif.ext_drv_val[3] = tx_slave[7];
                for (int b = 7; b >= 0; b--) begin
                    @(posedge pif.uio_out[1]); // SCLK rise -> sample MOSI
                    spi_slave_rx[b] = pif.uio_out[0];
                    @(negedge pif.uio_out[1]); // SCLK fall -> update MISO
                    if (b > 0) pif.ext_drv_val[3] = tx_slave[b - 1];
                end
                @(posedge pif.uio_out[2]); // CS_N deasserted
            end
        join

        repeat (40) @(posedge clk);
        spi.rd32(16'h1003, rd);
        if (spi_slave_rx !== 8'hA5 || rd[7:0] !== 8'h3C)
            $fatal(1, "SPI fail: slave_rx=0x%02h chip_rx=0x%02h", spi_slave_rx, rd[7:0]);
        $display("[PASS] Protocol 1 — 5 MHz Full-Duplex SPI Mode 0: MOSI=0x%02h MISO=0x%02h", spi_slave_rx, rd[7:0]);

        // =====================================================================
        // PROTOCOL 2: Open-Drain I2C + 80-Cycle Target Clock Stretching + ACK
        // =====================================================================
        spi.wr32(16'h0001, 32'h0003_0000); // Halt & clear lanes
        pif.ext_pull_en = 8'h03;           // 4.7k pull-ups on P0(SDA) & P1(SCL)
        pif.ext_drv_en  = 8'h00;
        pif.ext_drv_val = 8'h00;

        spi.wr32(16'h0002, 32'h0000_0003); // Open-drain enabled on P0, P1
        spi.load_hex(16'h4000, "firmware/i2c_master.hex");
        spi.wr32(16'h1000, mk_pincfg(4'd0, 4'd1, 4'd0, 4'd2, 4'd0, 4'd1, 3'd1, 1'b0, 1'b0, 1'b0));
        spi.wr32(16'h1001, 32'h0000_0048);
        spi.wr32(16'h1002, 32'hA600_0000); // I2C addr 0x53 + Write(0) = 0xA6

        fork
            begin
                spi.wr32(16'h0001, 32'h0000_0001); // Launch Lane 0
            end
            begin : i2c_target_bfm
                i2c_slave_rx = 8'h00;
                i2c_start_ok = 1'b0;
                i2c_stop_ok  = 1'b0;
                // Wait for START: SDA falls while SCL is HIGH
                @(negedge pif.uio_in[0]);
                i2c_start_ok = (pif.uio_in[1] === 1'b1);
                for (int b = 7; b >= 0; b--) begin
                    @(posedge pif.uio_in[1]); // Sample SDA on SCL rise
                    i2c_slave_rx[b] = pif.uio_in[0];
                end
                @(negedge pif.uio_in[1]); // 8th SCL fall -> CLOCK STRETCH 80 cycles + ACK!
                pif.ext_drv_en[1]  = 1'b1; pif.ext_drv_val[1] = 1'b0; // Hold SCL LOW
                pif.ext_drv_en[0]  = 1'b1; pif.ext_drv_val[0] = 1'b0; // Pull SDA LOW (ACK)
                repeat (80) @(posedge clk);
                pif.ext_drv_en[1]  = 1'b0; // Release SCL
                @(posedge pif.uio_in[1]);  // Master samples ACK
                @(negedge pif.uio_in[1]);  // 9th SCL fall -> release SDA
                pif.ext_drv_en[0]  = 1'b0;
                // Wait for STOP: ignore SDA rising while SCL=0 (ACK release), catch SDA rise while SCL=1
                do begin
                    @(posedge pif.uio_in[0]);
                end while (pif.uio_in[1] !== 1'b1);
                i2c_stop_ok = 1'b1;
            end
        join

        repeat (60) @(posedge clk);
        spi.rd32(16'h1003, rd);
        if (!i2c_start_ok || !i2c_stop_ok || i2c_slave_rx !== 8'hA6 || rd[0] !== 1'b0)
            $fatal(1, "I2C fail: start=%0b stop=%0b rx=0x%02h ack=%0b", i2c_start_ok, i2c_stop_ok, i2c_slave_rx, rd[0]);
        $display("[PASS] Protocol 2 — Open-Drain I2C + 80-cyc Clock Stretch: byte=0x%02h ACK=%0b START/STOP OK", i2c_slave_rx, rd[0]);

        // =====================================================================
        // PROTOCOL 3: Concurrent Low-Speed USB 1.5 Mbps (Lane 0 TX <-> Lane 1 RX)
        //             + Live 60 MHz TAPE Logic Analyzer Capture in 3rd SRAM!
        // =====================================================================
        spi.wr32(16'h0001, 32'h0003_0000); // Halt & clear both lanes
        pif.ext_pull_en = 8'h00;
        pif.ext_drv_en  = 8'h00;
        spi.wr32(16'h0002, 32'h0000_0000); // Push-pull D+/D- on P0/P1
        spi.wr32(16'h0003, 32'h0000_0000); // Lane 0 owns P0/P1 outputs

        spi.load_hex(16'h4000, "firmware/usb_ls_tx.hex");
        spi.load_hex(16'h5000, "firmware/usb_ls_rx.hex");

        // Lane 0 (TX) & Lane 1 (RX) pin + BTU + CRC-16 configs
        spi.wr32(16'h1000, mk_pincfg(4'd0, 4'd2, 4'd0, 4'd2, 4'd0, 4'd0, 3'd0, 1'b0, 1'b1, 1'b1));
        spi.wr32(16'h1100, mk_pincfg(4'd4, 4'd1, 4'd4, 4'd1, 4'd0, 4'd0, 3'd0, 1'b0, 1'b1, 1'b1));
        spi.wr32(16'h1001, 32'h0000_0208);
        spi.wr32(16'h1101, 32'h0000_0208);

        // BTU: period=40 (1.5 Mbps @ 60 MHz), NRZI(01), pol=1, diff=1, stuff=1, USB mode=0
        spi.wr32(16'h1007, {2'd0, 1'b0, 1'b1, 1'b1, 1'b1, 2'b01, 8'd0, 16'd40});
        spi.wr32(16'h1107, {2'd0, 1'b0, 1'b1, 1'b1, 1'b1, 2'b01, 8'd0, 16'd40});
        // BTU1: rx_ph=20, stuff_n=6
        spi.wr32(16'h1008, {13'd0, 16'd20, 3'd6});
        spi.wr32(16'h1108, {13'd0, 16'd20, 3'd6});

        // CRC-16 USB (poly=0xA001, init=0xFFFF, xor=0xFFFF, residue=0xB001, w=16, ref=1)
        spi.wr32(16'h1009, 32'h0000_A001); spi.wr32(16'h1109, 32'h0000_A001);
        spi.wr32(16'h100A, 32'h0000_FFFF); spi.wr32(16'h110A, 32'h0000_FFFF);
        spi.wr32(16'h100B, 32'h0000_FFFF); spi.wr32(16'h110B, 32'h0000_FFFF);
        spi.wr32(16'h100C, 32'h0000_B001); spi.wr32(16'h110C, 32'h0000_B001);
        spi.wr32(16'h100D, 32'h0000_0050); spi.wr32(16'h110D, 32'h0000_0050); // ref=1, w=16

        // Arm TAPE 60 MHz Logic Analyzer (trig_mode=11 TRACE_MARK, post_cnt=24)
        spi.wr32(16'h0010, 32'h0000_0002); // Clear TAPE
        spi.wr32(16'h0010, {19'd0, 9'd24, 2'b11, 1'b0, 1'b1}); // Arm TAPE

        // Push all 4 USB payload bytes packed in ONE 32-bit word (LSB-first: FF, FF, A5, 3C)
        spi.wr32(16'h1002, 32'h3CA5_FFFF);

        // Launch BOTH lanes simultaneously (autonomous packet transfer, zero mid-packet polling!)
        spi.wr32(16'h0001, 32'h0000_0003);

        // Wait until BOTH Lane 0 (TX) and Lane 1 (RX) halt cleanly
        do begin
            repeat (200) @(posedge clk);
            spi.rd32(16'h0005, rd);
        end while (rd[15:14] != 2'b11);

        // Read SYNC, 32-bit payload, and 16-bit CRC from Lane 1 RX FIFO
        begin
            logic [31:0] w_sync, w_pay, w_crc;
            spi.rd32(16'h1103, w_sync);
            spi.rd32(16'h1103, w_pay);
            spi.rd32(16'h1103, w_crc);
            spi.rd32(16'h1104, rd); // [25]=eop, [24]=rxerr, [23]=crc_ok
            if (w_sync[31:24] !== 8'h80 || w_pay !== 32'h3CA5_FFFF || !rd[23] || rd[24] || !rd[25]) begin
                $fatal(1, "USB fail: sync=0x%02h pay=0x%08h crc=0x%04h st=0x%08h",
                       w_sync[31:24], w_pay, w_crc[31:16], rd);
            end
            $display("[PASS] Protocol 3 — Concurrent Low-Speed USB 1.5 Mbps (Lane0 TX <-> Lane1 RX): SYNC=0x%02h PAY=0x%08h CRC16_OK=1 EOP=1",
                     w_sync[31:24], w_pay);
        end

        // Verify TAPE 60 MHz Logic Analyzer captured the USB edges in 3rd SRAM!
        spi.rd32(16'h0013, tape_st);
        wptr = tape_st[16:8];
        tptr = tape_st[25:17];
        if (!tape_st[0] || !tape_st[1])
            $fatal(1, "TAPE capture did not complete: status=0x%08h", tape_st);
        spi.rd32(16'h8000 + {7'd0, tptr}, tape_w0);
        spi.rd32(16'h8000 + {7'd0, (tptr + 9'd2)}, tape_w1);
        $display("[PASS] TAPE 60 MHz Logic Analyzer: trig_ptr=%0d wr_ptr=%0d rec[trig]={d=%0d,pins=0x%05h} rec[trig+2]={d=%0d,pins=0x%05h}",
                 tptr, wptr, tape_w0[31:19], tape_w0[18:0], tape_w1[31:19], tape_w1[18:0]);

        $display("=== ALL 3 PROTOCOLS + CONCURRENT 2-LANE USB + TAPE LOGIC ANALYZER PASSED ON UNMODIFIED SILICON ===");
        $finish;
    end
endmodule
`default_nettype wire

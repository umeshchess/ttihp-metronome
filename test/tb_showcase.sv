`timescale 1ns/1ps
`default_nettype none

interface tt_show_if (input logic clk);
    logic [7:0] ui_in;
    logic [7:0] uo_out;
    logic [7:0] uio_in;
    logic [7:0] uio_out;
    logic [7:0] uio_oe;
    logic       ena;
    logic       rst_n;
    logic [7:0] ext_drv_en;
    logic [7:0] ext_drv_val;
endinterface

module tb_showcase;
    logic clk = 1'b0;
    always #8.333 clk = ~clk; // 60.0 MHz

    tt_show_if sif(clk);

    genvar g;
    generate
        for (g = 0; g < 8; g = g + 1) begin : gen_pad
            always @(*) begin
                if (sif.uio_oe[g] && sif.ext_drv_en[g] && (sif.uio_out[g] !== sif.ext_drv_val[g]))
                    $fatal(1, "BUS CONTENTION on uio[%0d]!", g);
                if (sif.uio_oe[g])          sif.uio_in[g] = sif.uio_out[g];
                else if (sif.ext_drv_en[g]) sif.uio_in[g] = sif.ext_drv_val[g];
                else                        sif.uio_in[g] = 1'b0;
            end
        end
    endgenerate

    tt_um_umeshchess_metronome dut (
        .ui_in(sif.ui_in), .uo_out(sif.uo_out),
        .uio_in(sif.uio_in), .uio_out(sif.uio_out), .uio_oe(sif.uio_oe),
        .ena(sif.ena), .clk(clk), .rst_n(sif.rst_n)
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
            sif.ui_in[2] = tx[b];
            repeat (6) @(posedge clk);
            sif.ui_in[1] = 1'b1;
            rx[b]        = sif.uo_out[0];
            repeat (6) @(posedge clk);
            sif.ui_in[1] = 1'b0;
        end
    endtask

    task automatic wr32(input logic [15:0] addr, input logic [31:0] data);
        logic [7:0] d;
        sif.ui_in[1] = 1'b0; sif.ui_in[0] = 1'b0;
        repeat (4) @(posedge clk);
        spi_xfer(8'h80, d);
        spi_xfer(addr[15:8], d); spi_xfer(addr[7:0], d);
        spi_xfer(data[31:24], d); spi_xfer(data[23:16], d);
        spi_xfer(data[15:8],  d); spi_xfer(data[7:0],   d);
        repeat (4) @(posedge clk);
        sif.ui_in[0] = 1'b1;
        repeat (4) @(posedge clk);
    endtask

    task automatic rd32(input logic [15:0] addr, output logic [31:0] data);
        logic [7:0] d, b3, b2, b1, b0;
        sif.ui_in[1] = 1'b0; sif.ui_in[0] = 1'b0;
        repeat (4) @(posedge clk);
        spi_xfer(8'h00, d);
        spi_xfer(addr[15:8], d); spi_xfer(addr[7:0], d);
        spi_xfer(8'h00, d);
        spi_xfer(8'h00, b3); spi_xfer(8'h00, b2);
        spi_xfer(8'h00, b1); spi_xfer(8'h00, b0);
        data = {b3, b2, b1, b0};
        repeat (4) @(posedge clk);
        sif.ui_in[0] = 1'b1;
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
        sif.ui_in[1] = 1'b0; sif.ui_in[0] = 1'b0;
        repeat (4) @(posedge clk);
        spi_xfer(8'hC0, d);
        spi_xfer(base_addr[15:8], d); spi_xfer(base_addr[7:0], d);
        for (int i = 0; i < n; i++) begin
            spi_xfer(mem[i][31:24], d); spi_xfer(mem[i][23:16], d);
            spi_xfer(mem[i][15:8],  d); spi_xfer(mem[i][7:0],   d);
        end
        repeat (4) @(posedge clk);
        sif.ui_in[0] = 1'b1;
        repeat (4) @(posedge clk);
    endtask

    task automatic chip_reset();
        sif.ena         = 1'b1;
        sif.ui_in       = 8'h01;
        sif.ext_drv_en  = 8'h00;
        sif.ext_drv_val = 8'h00;
        sif.rst_n       = 1'b0;
        repeat (10) @(posedge clk);
        sif.rst_n       = 1'b1;
        repeat (10) @(posedge clk);
    endtask

    initial begin
        logic [31:0] st, w_pay, w_fcs, r_spi;
        logic [7:0]  spi_slave_rx;
        logic [23:0] ws_px;

        // =====================================================================
        // SHOWCASE A: Full-Chip 10BASE-T Ethernet (10.00 Mbps Manchester + CRC32)
        // Lane 0 TX -> pad uio[0] -> Lane 1 RX
        // =====================================================================
        chip_reset();
        load_hex(16'h4000, "firmware/eth10_tx.hex");
        load_hex(16'h5000, "firmware/eth10_rx.hex");

        wr32(16'h0003, 32'h0000_0000); // Lane 0 owns uio[0]
        wr32(16'h1000, mk_pincfg(4'd0, 4'd1, 4'd0, 4'd1, 4'd0, 4'd0, 3'd0, 1'b0, 1'b1, 1'b1));
        wr32(16'h1100, mk_pincfg(4'd4, 4'd1, 4'd4, 4'd1, 4'd0, 4'd0, 3'd0, 1'b0, 1'b1, 1'b1));
        wr32(16'h1001, 32'h0000_0820);
        wr32(16'h1101, 32'h0000_0820);

        // BTU: period=6 (10.00 Mbps @ 60 MHz), Manchester(11), pol=0, diff=0, stuff=0
        wr32(16'h1007, 32'h0300_0006); wr32(16'h1107, 32'h0300_0006);
        wr32(16'h1008, 32'h0000_0018); wr32(16'h1108, 32'h0000_0018); // rx_ph=3

        // Hardware IEEE 802.3 CRC-32
        wr32(16'h1009, 32'hEDB8_8320); wr32(16'h1109, 32'hEDB8_8320);
        wr32(16'h100A, 32'hFFFF_FFFF); wr32(16'h110A, 32'hFFFF_FFFF);
        wr32(16'h100B, 32'hFFFF_FFFF); wr32(16'h110B, 32'hFFFF_FFFF);
        wr32(16'h100C, 32'hDEBB_20E3); wr32(16'h110C, 32'hDEBB_20E3);
        wr32(16'h100D, 32'h0000_0060); wr32(16'h110D, 32'h0000_0060); // ref=1, w=32

        // Payload (LSB-first): 0x55, 0xD5, 0x4A ('J'), 0x53 ('S')
        wr32(16'h1002, 32'h534A_D555);
        wr32(16'h0001, 32'h0000_0003); // Launch both lanes in lockstep

        do begin
            repeat (100) @(posedge clk);
            rd32(16'h0005, st);
        end while (st[15:14] != 2'b11);

        rd32(16'h1103, w_pay);
        rd32(16'h1103, w_fcs);
        rd32(16'h1104, st); // [24]=rxerr, [23]=crc_ok
        if (w_pay !== 32'h534A_D555 || !st[23] || st[24])
            $fatal(1, "10BASE-T fail: pay=0x%08h fcs=0x%08h st=0x%08h", w_pay, w_fcs, st);
        $display("[PASS] Protocol #10 — Full-Chip 10BASE-T Ethernet (10.00 Mbps Manchester): PAY=0x%08h FCS=0x%08h CRC32_OK=1 RXERR=0", w_pay, w_fcs);

        // =====================================================================
        // SHOWCASE B: Concurrent Heterogeneous Dual-Lane Execution
        // Lane 0: 5 MHz SPI Mode 0 on uio[3:0]
        // Lane 1: Pin-Relocated WS2812B 800 kHz on uio[4] (same unmodified .hex!)
        // =====================================================================
        chip_reset();
        load_hex(16'h4000, "firmware/spi_master.hex");
        load_hex(16'h5000, "firmware/ws2812b_tx.hex");

        wr32(16'h0003, 32'h0000_0010); // Lane 1 owns uio[4]; Lane 0 owns uio[3:0]
        // Lane 0 SPI: out=P0(MOSI), set=P0..P2(MOSI/SCLK/CS_N), in=P3(MISO), ss=P1(SCLK), MSB-first
        wr32(16'h1000, mk_pincfg(4'd0, 4'd1, 4'd0, 4'd3, 4'd3, 4'd1, 3'd1, 1'b0, 1'b0, 1'b0));
        wr32(16'h1001, 32'h0000_0208);
        // Lane 1 WS2812B relocated to P4 (out_base=4, set_base=4), MSB-first!
        wr32(16'h1100, mk_pincfg(4'd4, 4'd1, 4'd4, 4'd1, 4'd4, 4'd0, 3'd0, 1'b0, 1'b0, 1'b0));
        wr32(16'h1101, 32'h0000_0818);

        wr32(16'h1002, 32'hD300_0000); // SPI MOSI = 0xD3
        wr32(16'h1102, 32'h12AB_CD00); // WS2812B GRB = 0x12ABCD

        fork
            begin : spi_slave_bfm
                logic [7:0] miso_byte;
                miso_byte = 8'h6E;
                spi_slave_rx = 8'h00;
                @(negedge sif.uio_out[2]); // CS_N asserted
                sif.ext_drv_en[3] = 1'b1;
                for (int b = 7; b >= 0; b--) begin
                    sif.ext_drv_val[3] = miso_byte[b];
                    @(posedge sif.uio_out[1]); // SCLK rise
                    spi_slave_rx[b] = sif.uio_out[0];
                    @(negedge sif.uio_out[1]); // SCLK fall
                end
                @(posedge sif.uio_out[2]);
                sif.ext_drv_en[3] = 1'b0;
            end
            begin : ws_lane1_bfm
                int hi_c, lo_c;
                ws_px = 24'd0;
                for (int b = 23; b >= 0; b--) begin
                    while (sif.uio_in[4] == 1'b0) @(posedge clk);
                    hi_c = 0; while (sif.uio_in[4] == 1'b1) begin hi_c++; @(posedge clk); end
                    lo_c = 0; while (sif.uio_in[4] == 1'b0 && lo_c < 200) begin lo_c++; @(posedge clk); end
                    if (hi_c == 48)      ws_px[b] = 1'b1; // EXACT 48 cyc = 800.0 ns
                    else if (hi_c == 24) ws_px[b] = 1'b0; // EXACT 24 cyc = 400.0 ns
                    else $fatal(1, "Lane 1 WS2812B jitter detected during concurrent SPI: hi=%0d cyc", hi_c);
                end
            end
            begin
                wr32(16'h0001, 32'h0000_0003); // Launch BOTH heterogeneous protocols simultaneously!
                do begin
                    repeat (100) @(posedge clk);
                    rd32(16'h0005, st);
                end while (st[15:14] != 2'b11);
            end
        join

        rd32(16'h1003, r_spi);
        if (spi_slave_rx !== 8'hD3 || r_spi[7:0] !== 8'h6E || ws_px !== 24'h12ABCD)
            $fatal(1, "Concurrent dual-lane fail: spi_mosi=0x%02h spi_miso=0x%02h ws=0x%06h", spi_slave_rx, r_spi[7:0], ws_px);
        $display("[PASS] Concurrent Heterogeneous Dual-Lane: L0=SPI(MOSI=0x%02h,MISO=0x%02h) || L1=Relocated WS2812B(0x%06h, 0 cyc jitter)", spi_slave_rx, r_spi[7:0], ws_px);

        $display("=== FULL-CHIP 10BASE-T + HETEROGENEOUS DUAL-LANE SHOWCASE PASSED ===");
        $finish;
    end
endmodule
`default_nettype wire

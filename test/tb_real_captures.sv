`timescale 1ns/1ps
`default_nettype none

interface tt_rcap_if (input logic clk);
    logic [7:0] ui_in;
    logic [7:0] uo_out;
    logic [7:0] uio_in;
    logic [7:0] uio_out;
    logic [7:0] uio_oe;
    logic       ena;
    logic       rst_n;
    logic [7:0] ext_val;
endinterface

module tb_real_captures;
    logic clk = 1'b0;
    always #8.333 clk = ~clk; // 60.0 MHz

    tt_rcap_if tif(clk);

    always @(*) begin
        for (int g = 0; g < 8; g++) begin
            if (tif.uio_oe[g]) tif.uio_in[g] = tif.uio_out[g];
            else               tif.uio_in[g] = tif.ext_val[g];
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

    task automatic chip_reset(input logic [7:0] init_ext);
        tif.ena     = 1'b1;
        tif.rst_n   = 1'b0;
        tif.ui_in   = 8'h01; // CS_N=1
        tif.ext_val = init_ext;
        repeat (20) @(posedge clk);
        tif.rst_n   = 1'b1;
        repeat (10) @(posedge clk);
    endtask

    // Waveform stimulus buffer: each entry is {24-bit hold_cycles, 8-bit pin_val}
    logic [31:0] stim [0:16383];

    task automatic replay_stim(input string stim_path, input logic [1:0] halt_mask, input int max_tail_cyc);
        int fd, n, cyc;
        logic [31:0] entry, st;
        logic [23:0] dur;
        logic [7:0]  pval;
        n = 0;
        fd = $fopen(stim_path, "r");
        if (fd == 0) $fatal(1, "Cannot open stimulus file: %s", stim_path);
        while (!$feof(fd) && n < 16384) begin
            if ($fscanf(fd, "%h\n", entry) == 1) begin
                stim[n] = entry;
                n++;
            end
        end
        $fclose(fd);

        for (int i = 0; i < n; i++) begin
            dur  = stim[i][31:8];
            pval = stim[i][7:0];
            tif.ext_val = pval;
            repeat (dur) @(posedge clk);
        end

        // Wait for lane(s) to halt (GSTAT 0x0005 bits [15:14])
        cyc = 0;
        while (cyc < max_tail_cyc) begin
            rd32(16'h0005, st);
            if ((st[15:14] & halt_mask) == halt_mask) return;
            repeat (100) @(posedge clk);
            cyc += 100;
        end
        rd32(16'h0005, st);
        begin logic [31:0] s0, s1, x1, y1; rd32(16'h1004, s0); rd32(16'h1104, s1); rd32(16'h1105, x1); rd32(16'h1106, y1);
        $fatal(1, "Timeout halt_mask=%b %s GSTAT=0x%08h L0_ST=0x%08h L1_ST=0x%08h(pc=%0d rxlvl=%0d) X1=%0d Y1=%0d", halt_mask, stim_path, st, s0, s1, s1[8:0], s1[22:20], x1, y1); end
    endtask

    initial begin
        logic [31:0] r0, r1, r2, r3, st1;

        // =====================================================================
        // 1. REAL CAPTURE: Olimex STM32 UART 115,200 8N1 ("Hello World!\r\nHe")
        // =====================================================================
        chip_reset(8'h01); // P0=TX idle HIGH
        load_hex(16'h5000, "/tmp/real_caps/uart_115k_rx.hex");
        wr32(16'h0002, 32'h0000_0000);
        wr32(16'h0003, 32'h0000_0000);
        wr32(16'h1100, mk_pincfg(4'd4, 4'd1, 4'd4, 4'd1, 4'd0, 4'd0, 3'd0, 1'b0, 1'b0, 1'b1)); // iright=1
        wr32(16'h1101, 32'h0000_0000);
        wr32(16'h1107, 32'h00D5_0208); // period=520, frac=213 (115,200.06 bps @ 60 MHz), NRZ
        wr32(16'h1108, {13'd0, 16'd260, 3'd0});
        wr32(16'h0001, 32'h0000_0002); // Start Lane 1
        replay_stim("/tmp/real_caps/uart_stm32.stim", 2'b10, 20000);
        rd32(16'h1103, r0); rd32(16'h1103, r1); rd32(16'h1103, r2); rd32(16'h1103, r3);
        $display("RCAP_UART w0=0x%08h w1=0x%08h w2=0x%08h w3=0x%08h", r0, r1, r2, r3);

        // =====================================================================
        // 2. REAL CAPTURE: Microchip MCP2515DM-BM CAN 2.0A 125 kbps (ID 0x222)
        // =====================================================================
        chip_reset(8'h01); // P0=CAN_RX idle recessive HIGH
        load_hex(16'h5000, "/tmp/real_caps/can_125k_5b_rx.hex");
        wr32(16'h0002, 32'h0000_0000);
        wr32(16'h0003, 32'h0000_0000);
        wr32(16'h1100, mk_pincfg(4'd4, 4'd1, 4'd4, 4'd1, 4'd0, 4'd0, 3'd0, 1'b0, 1'b0, 1'b0)); // MSB-first
        wr32(16'h1101, 32'h0000_0820);
        wr32(16'h1107, 32'h3000_01E0); // period=480 (125 kbps @ 60 MHz), CAN stuff_en=1, mode=1
        wr32(16'h1108, {13'd0, 16'd300, 3'd5}); // sample at 62.5%, stuff_n=5
        wr32(16'h1109, 32'h8B32_0000); // CAN CRC-15 poly
        wr32(16'h110A, 32'h0); wr32(16'h110B, 32'h0); wr32(16'h110C, 32'h0); wr32(16'h110D, 32'hF);
        wr32(16'h0001, 32'h0000_0002); // Start Lane 1
        replay_stim("/tmp/real_caps/can_mcp2515.stim", 2'b10, 40000);
        rd32(16'h1103, r0); rd32(16'h1103, r1); rd32(16'h1103, r2); rd32(16'h1103, r3);
        rd32(16'h1104, st1);
        $display("RCAP_CAN hdr=0x%08h d03=0x%08h d4=0x%08h crc=0x%08h crc_ok=%0d btu_rxerr=%0d",
                 r0, r1, r2, r3, st1[23], st1[24]);

        // =====================================================================
        // 3. REAL CAPTURE: Analog Devices ADXL345 SPI Mode 3 (Dual-Lane MOSI+MISO)
        //    Pin map: P0=MOSI, P1=SCLK, P2=CS#, P3=MISO, P4=SCLK, P5=CS#
        // =====================================================================
        chip_reset(8'h36); // SCLK=1, CS#=1 on both lanes
        load_hex(16'h4000, "/tmp/real_caps/spi_m3_sniff.hex");
        load_hex(16'h5000, "/tmp/real_caps/spi_m3_sniff.hex");
        wr32(16'h0002, 32'h0000_0000);
        wr32(16'h0003, 32'h0000_0000);
        wr32(16'h1000, mk_pincfg(4'd6, 4'd1, 4'd6, 4'd1, 4'd0, 4'd0, 3'd0, 1'b0, 1'b0, 1'b0)); // L0: in_base=0
        wr32(16'h1100, mk_pincfg(4'd7, 4'd1, 4'd7, 4'd1, 4'd3, 4'd0, 3'd0, 1'b0, 1'b0, 1'b0)); // L1: in_base=3
        wr32(16'h1001, 32'h0); wr32(16'h1101, 32'h0);
        wr32(16'h0001, 32'h0000_0003); // Start BOTH lanes in lockstep
        replay_stim("/tmp/real_caps/spi_adxl345.stim", 2'b11, 20000);
        rd32(16'h1003, r0); rd32(16'h1003, r1); // Lane 0 = MOSI
        rd32(16'h1103, r2); rd32(16'h1103, r3); // Lane 1 = MISO
        $display("RCAP_SPI mosi0=0x%08h mosi1=0x%08h miso0=0x%08h miso1=0x%08h", r0, r1, r2, r3);

        // =====================================================================
        // 4. REAL CAPTURE: Cypress FX2LP + Atmel AT24C128 I2C Boot (START + 2x Sr)
        //    Pin map: P0=SDA, P1=SCL
        // =====================================================================
        chip_reset(8'h03); // SDA=1, SCL=1 idle
        load_hex(16'h5000, "/tmp/real_caps/i2c_boot_sniff.hex");
        wr32(16'h0002, 32'h0000_0000);
        wr32(16'h0003, 32'h0000_0000);
        wr32(16'h1100, mk_pincfg(4'd4, 4'd1, 4'd4, 4'd1, 4'd0, 4'd0, 3'd0, 1'b0, 1'b0, 1'b0)); // L1: in_base=0
        wr32(16'h1101, 32'h0);
        wr32(16'h0001, 32'h0000_0002); // Start Lane 1
        replay_stim("/tmp/real_caps/i2c_at24c128.stim", 2'b10, 40000);
        rd32(16'h1103, r0); rd32(16'h1103, r1); rd32(16'h1103, r2);
        $display("RCAP_I2C xf0=0x%08h xf1=0x%08h xf2=0x%08h", r0, r1, r2);

        $display("PASS: all 4 real-device capture replays completed.");
        $finish;
    end
endmodule

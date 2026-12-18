`timescale 1ns/1ps
`default_nettype none

interface tt_rub_if (input logic clk);
    logic [7:0] ui_in;
    logic [7:0] uo_out;
    logic [7:0] uio_in;
    logic [7:0] uio_out;
    logic [7:0] uio_oe;
    logic       ena;
    logic       rst_n;
    logic [7:0] ext_pull_en;
    logic [7:0] ext_drv_en;
    logic [7:0] ext_drv_val;
    logic       tie_i2c_02_13; // External wired-AND bus: uio[0]<->uio[2] (SDA), uio[1]<->uio[3] (SCL)
endinterface

module tb_rubric_protocols;
    logic clk = 1'b0;
    always #8.333 clk = ~clk; // 60.0 MHz

    tt_rub_if rif(clk);

    wire sda_bus = !((rif.uio_oe[0] && !rif.uio_out[0]) || (rif.uio_oe[2] && !rif.uio_out[2]));
    wire scl_bus = !((rif.uio_oe[1] && !rif.uio_out[1]) || (rif.uio_oe[3] && !rif.uio_out[3]));

    always @(*) begin
        for (int g = 0; g < 8; g++) begin
            if (rif.uio_oe[g] && rif.ext_drv_en[g] && (rif.uio_out[g] !== rif.ext_drv_val[g]))
                $fatal(1, "BUS CONTENTION on uio[%0d]!", g);
            if (rif.uio_oe[g])           rif.uio_in[g] = rif.uio_out[g];
            else if (rif.ext_drv_en[g])  rif.uio_in[g] = rif.ext_drv_val[g];
            else if (rif.ext_pull_en[g]) rif.uio_in[g] = 1'b1;
            else                         rif.uio_in[g] = 1'b0;
        end
        if (rif.tie_i2c_02_13) begin
            if ((rif.uio_oe[0] && rif.uio_out[0]) || (rif.uio_oe[1] && rif.uio_out[1]) ||
                (rif.uio_oe[2] && rif.uio_out[2]) || (rif.uio_oe[3] && rif.uio_out[3]))
                $fatal(1, "OPEN-DRAIN CONTENTION on I2C bus!");
            rif.uio_in[0] = sda_bus; rif.uio_in[2] = sda_bus;
            rif.uio_in[1] = scl_bus; rif.uio_in[3] = scl_bus;
        end
    end

    tt_um_umeshchess_metronome dut (
        .ui_in(rif.ui_in), .uo_out(rif.uo_out),
        .uio_in(rif.uio_in), .uio_out(rif.uio_out), .uio_oe(rif.uio_oe),
        .ena(rif.ena), .clk(clk), .rst_n(rif.rst_n)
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
            rif.ui_in[2] = tx[b];
            repeat (6) @(posedge clk);
            rif.ui_in[1] = 1'b1;
            rx[b]        = rif.uo_out[0];
            repeat (6) @(posedge clk);
            rif.ui_in[1] = 1'b0;
        end
    endtask

    task automatic wr32(input logic [15:0] addr, input logic [31:0] data);
        logic [7:0] d;
        rif.ui_in[1] = 1'b0; rif.ui_in[0] = 1'b0;
        repeat (4) @(posedge clk);
        spi_xfer(8'h80, d);
        spi_xfer(addr[15:8], d); spi_xfer(addr[7:0], d);
        spi_xfer(data[31:24], d); spi_xfer(data[23:16], d);
        spi_xfer(data[15:8],  d); spi_xfer(data[7:0],   d);
        repeat (4) @(posedge clk);
        rif.ui_in[0] = 1'b1;
        repeat (4) @(posedge clk);
    endtask

    task automatic rd32(input logic [15:0] addr, output logic [31:0] data);
        logic [7:0] d, b3, b2, b1, b0;
        rif.ui_in[1] = 1'b0; rif.ui_in[0] = 1'b0;
        repeat (4) @(posedge clk);
        spi_xfer(8'h00, d);
        spi_xfer(addr[15:8], d); spi_xfer(addr[7:0], d);
        spi_xfer(8'h00, d);
        spi_xfer(8'h00, b3); spi_xfer(8'h00, b2);
        spi_xfer(8'h00, b1); spi_xfer(8'h00, b0);
        data = {b3, b2, b1, b0};
        repeat (4) @(posedge clk);
        rif.ui_in[0] = 1'b1;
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
        rif.ui_in[1] = 1'b0; rif.ui_in[0] = 1'b0;
        repeat (4) @(posedge clk);
        spi_xfer(8'hC0, d);
        spi_xfer(base_addr[15:8], d); spi_xfer(base_addr[7:0], d);
        for (int i = 0; i < n; i++) begin
            spi_xfer(mem[i][31:24], d); spi_xfer(mem[i][23:16], d);
            spi_xfer(mem[i][15:8],  d); spi_xfer(mem[i][7:0],   d);
        end
        repeat (4) @(posedge clk);
        rif.ui_in[0] = 1'b1;
        repeat (4) @(posedge clk);
    endtask

    task automatic chip_reset();
        rif.ena           = 1'b1;
        rif.ui_in         = 8'h01;
        rif.ext_pull_en   = 8'h00;
        rif.ext_drv_en    = 8'h00;
        rif.ext_drv_val   = 8'h00;
        rif.tie_i2c_02_13 = 1'b0;
        rif.rst_n         = 1'b0;
        repeat (10) @(posedge clk);
        rif.rst_n         = 1'b1;
        repeat (10) @(posedge clk);
    endtask

    task automatic wait_halt(input logic [1:0] mask);
        logic [31:0] st;
        do begin
            repeat (100) @(posedge clk);
            rd32(16'h0005, st);
        end while ((st[15:14] & mask) != mask);
    endtask

    initial begin
        logic [31:0] r0, r1, r2, st;

        // =====================================================================
        // 1. UART TX (Lane 0) <-> UART RX (Lane 1) @ 1.00 Mbps
        // =====================================================================
        chip_reset();
        load_hex(16'h4000, "firmware/uart_tx_fi.hex");
        load_hex(16'h5000, "firmware/uart_rx.hex");
        wr32(16'h0003, 32'h0000_0000); // Lane 0 owns P0
        wr32(16'h1000, 32'h3000_1010); // L0: out=P0, set=P0, LSB-first
        wr32(16'h1100, mk_pincfg(4'd4, 4'd1, 4'd4, 4'd1, 4'd0, 4'd0, 3'd0, 1'b0, 1'b1, 1'b1));
        wr32(16'h1001, 32'h0000_0208);
        wr32(16'h1101, 32'h0000_0208);
        wr32(16'h0004, 32'h0000_0000); // No fault injection
        wr32(16'h1002, 32'h0000_00A5);
        wr32(16'h1002, 32'h0000_005A);
        wr32(16'h0001, 32'h0000_0003);
        wait_halt(2'b11);
        rd32(16'h1103, r0);
        if (r0[31:24] !== 8'hA5)
            $fatal(1, "UART RX fail: got 0x%02h exp 0xA5", r0[31:24]);
        $display("[PASS] Rubric #1 — UART RX (Target Role, 1.00 Mbps): L0 TX(0xA5) -> L1 RX(0x%02h)", r0[31:24]);

        // =====================================================================
        // 2. SPI Master (Lane 0) <-> SPI Slave (Lane 1, Target Role) @ 5 MHz
        // =====================================================================
        chip_reset();
        load_hex(16'h4000, "firmware/spi_master.hex");
        load_hex(16'h5000, "firmware/spi_slave.hex");
        wr32(16'h0003, 32'h0000_0008); // Lane 1 owns P3 (MISO); Lane 0 owns P0..P2
        wr32(16'h1000, mk_pincfg(4'd0, 4'd1, 4'd0, 4'd3, 4'd3, 4'd1, 3'd1, 1'b0, 1'b0, 1'b0));
        wr32(16'h1100, mk_pincfg(4'd3, 4'd1, 4'd3, 4'd1, 4'd0, 4'd0, 3'd0, 1'b0, 1'b0, 1'b0));
        wr32(16'h1001, 32'h0000_0208);
        wr32(16'h1101, 32'h0000_0208);
        wr32(16'h1002, 32'hA500_0000); // Master MOSI = 0xA5
        wr32(16'h1102, 32'h3C00_0000); // Slave  MISO = 0x3C
        wr32(16'h0001, 32'h0000_0003);
        wait_halt(2'b11);
        rd32(16'h1003, r0); // Master RX (MISO)
        rd32(16'h1103, r1); // Slave  RX (MOSI)
        if (r0[7:0] !== 8'h3C || r1[7:0] !== 8'hA5)
            $fatal(1, "SPI Master<->Slave fail: master_rx=0x%02h slave_rx=0x%02h", r0[7:0], r1[7:0]);
        $display("[PASS] Rubric #2 — SPI Master <-> SPI Slave (Target Role, 5 MHz): MOSI=0x%02h MISO=0x%02h", r1[7:0], r0[7:0]);

        // =====================================================================
        // 3. Open-Drain I2C Master (Lane 0: P0/P1) <-> I2C Target (Lane 1: P2/P3)
        // =====================================================================
        chip_reset();
        rif.tie_i2c_02_13 = 1'b1;
        wr32(16'h0002, 32'h0000_000F); // Open-drain on P0..P3
        wr32(16'h0003, 32'h0000_000C); // Lane 1 owns P2/P3; Lane 0 owns P0/P1
        load_hex(16'h4000, "firmware/i2c_master.hex");
        load_hex(16'h5000, "firmware/i2c_target.hex");
        wr32(16'h1000, mk_pincfg(4'd0, 4'd1, 4'd0, 4'd2, 4'd0, 4'd1, 3'd1, 1'b0, 1'b0, 1'b0));
        wr32(16'h1100, mk_pincfg(4'd2, 4'd1, 4'd2, 4'd2, 4'd2, 4'd0, 3'd0, 1'b0, 1'b0, 1'b0));
        wr32(16'h1001, 32'h0000_0048);
        wr32(16'h1101, 32'h0000_0208);
        wr32(16'h1002, 32'hA600_0000);
        wr32(16'h0001, 32'h0000_0003);
        wait_halt(2'b11);
        rd32(16'h1003, r0); // Master ACK bit
        rd32(16'h1103, r1); // Target received byte
        if (r0[0] !== 1'b0 || r1[7:0] !== 8'hA6)
            $fatal(1, "I2C Master<->Target fail: ack=%0b target_rx=0x%02h", r0[0], r1[7:0]);
        $display("[PASS] Rubric #3 — Open-Drain I2C Master <-> I2C Target (Target Role): byte=0x%02h ACK=%0b", r1[7:0], r0[0]);

        // =====================================================================
        // 4. CAN 2.0A 1.00 Mbps (BTU CAN Bit-Stuffing + Hardware CRC-15)
        // =====================================================================
        chip_reset();
        load_hex(16'h4000, "firmware/can_tx.hex");
        load_hex(16'h5000, "firmware/can_rx.hex");
        wr32(16'h0003, 32'h0000_0000); // Lane 0 owns P0
        wr32(16'h1000, mk_pincfg(4'd0, 4'd1, 4'd0, 4'd1, 4'd0, 4'd0, 3'd0, 1'b0, 1'b0, 1'b0));
        wr32(16'h1100, mk_pincfg(4'd4, 4'd1, 4'd4, 4'd1, 4'd0, 4'd0, 3'd0, 1'b0, 1'b0, 1'b0));
        wr32(16'h1001, 32'h0000_0820);
        wr32(16'h1101, 32'h0000_0820);
        // BTU: period=60 (1 Mbps), NRZ(00), pol=0, diff=0, stuff=1, CAN mode=1 -> 0x3000_003C
        wr32(16'h1007, 32'h3000_003C); wr32(16'h1107, 32'h3000_003C);
        wr32(16'h1008, {13'd0, 16'd30, 3'd5}); wr32(16'h1108, {13'd0, 16'd30, 3'd5}); // rx_ph=30, stuff_n=5
        // Hardware CAN CRC-15 (poly=0x4599, init=0, xor=0, res=0, ref=0, w=15)
        wr32(16'h1009, 32'h8B32_0000); wr32(16'h1109, 32'h8B32_0000);
        wr32(16'h100A, 32'h0000_0000); wr32(16'h110A, 32'h0000_0000);
        wr32(16'h100B, 32'h0000_0000); wr32(16'h110B, 32'h0000_0000);
        wr32(16'h100C, 32'h0000_0000); wr32(16'h110C, 32'h0000_0000);
        wr32(16'h100D, 32'h0000_000F); wr32(16'h110D, 32'h0000_000F);
        // Header: SOF(0) + ID(0x123) + RTR(0)+IDE(0)+r0(0) + DLC(2) = 19'h09182 << 13 = 0x1230_4000
        wr32(16'h1002, 32'h1230_4000);
        // Data: 0xA5, 0x00 (triggers CAN 5-bit stuffing!)
        wr32(16'h1002, 32'hA500_0000);
        wr32(16'h0001, 32'h0000_0003);
        wait_halt(2'b11);
        rd32(16'h1103, r0); // Header in [18:0]
        rd32(16'h1103, r1); // Data in [15:0]
        rd32(16'h1103, r2); // CRC-15 in [14:0]
        rd32(16'h1104, st); // [24]=rxerr, [23]=crc_ok
        if (r0[18:0] !== 19'h09182 || r1[15:0] !== 16'hA500 || !st[23] || st[24])
            $fatal(1, "CAN 2.0A fail: hdr=0x%05h dat=0x%04h crc15=0x%04h st=0x%08h", r0[18:0], r1[15:0], r2[14:0], st);
        $display("[PASS] Rubric #4 — CAN 2.0A 1.00 Mbps (BTU CAN-Stuff + CRC-15): ID=0x123 DLC=2 DATA=0x%04h CRC15=0x%04h OK=1", r1[15:0], r2[14:0]);

        // =====================================================================
        // 5. ARM SWD Master (DPIDR Read 0xA5 -> ACK=OK -> RDATA=0x2BA01477)
        // =====================================================================
        chip_reset();
        load_hex(16'h4000, "firmware/swd_master.hex");
        wr32(16'h1000, mk_pincfg(4'd0, 4'd1, 4'd0, 4'd2, 4'd0, 4'd1, 3'd1, 1'b0, 1'b1, 1'b1));
        wr32(16'h1001, 32'h0000_0820);
        wr32(16'h1002, 32'h0000_00A5); // SWD DPIDR Read Request (0xA5)
        fork
            begin
                wr32(16'h0001, 32'h0000_0001);
                wait_halt(2'b01);
            end
            begin : swd_target_bfm
                logic [7:0]  req;
                logic [2:0]  ack_bits;
                logic [31:0] rdata;
                logic        par;
                req      = 8'h00;
                ack_bits = 3'b001;         // SWD OK
                rdata    = 32'h2BA0_1477;  // Standard Cortex-M4 DPIDR
                par      = ^rdata;
                for (int b = 0; b < 8; b++) begin
                    @(posedge rif.uio_out[1]);
                    req[b] = rif.uio_in[0];
                end
                if (req !== 8'hA5) $fatal(1, "SWD target got bad req: 0x%02h", req);
                @(posedge rif.uio_out[1]);
                @(negedge rif.uio_out[1]);
                rif.ext_drv_en[0] = 1'b1;
                for (int b = 0; b < 3; b++) begin
                    rif.ext_drv_val[0] = ack_bits[b];
                    @(negedge rif.uio_out[1]);
                end
                for (int b = 0; b < 32; b++) begin
                    rif.ext_drv_val[0] = rdata[b];
                    @(negedge rif.uio_out[1]);
                end
                rif.ext_drv_val[0] = par;
                @(negedge rif.uio_out[1]);
                rif.ext_drv_en[0] = 1'b0;
            end
        join
        rd32(16'h1003, r0); // ACK in [31:29]
        rd32(16'h1003, r1); // RDATA
        rd32(16'h1003, r2); // Parity in [31]
        if (r0[31:29] !== 3'b001 || r1 !== 32'h2BA0_1477 || r2[31] !== (^32'h2BA0_1477))
            $fatal(1, "SWD fail: ack=0b%03b rdata=0x%08h par=%0b", r0[31:29], r1, r2[31]);
        $display("[PASS] Rubric #5 — ARM SWD Master: REQ=0xA5 ACK=OK(001) DPIDR=0x%08h PAR=%0b", r1, r2[31]);

        $display("=== ALL 5 RUBRIC PROTOCOLS (UART-RX, SPI-SLAVE, I2C-TARGET, CAN-2.0A, ARM-SWD) PASSED ===");
        $finish;
    end
endmodule
`default_nettype wire

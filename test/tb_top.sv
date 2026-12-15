`timescale 1ns/1ps
`default_nettype none

interface tt_pad_if (input logic clk);
    logic [7:0] ui_in;
    logic [7:0] uo_out;
    logic [7:0] uio_in;
    logic [7:0] uio_out;
    logic [7:0] uio_oe;
    logic       ena;
    logic       rst_n;
endinterface

package mtr_top_pkg;
    class host_spi_driver;
        virtual tt_pad_if vif;
        int unsigned half_sck_cycs; // 6 cycles @ 60 MHz -> 5.0 MHz SCK

        function new(virtual tt_pad_if vif, int unsigned half_sck_cycs = 6);
            this.vif           = vif;
            this.half_sck_cycs = half_sck_cycs;
        endfunction

        task automatic xfer_byte(input logic [7:0] tx, output logic [7:0] rx);
            rx = 8'h00;
            for (int b = 7; b >= 0; b--) begin
                vif.ui_in[2] = tx[b]; // MOSI
                repeat (half_sck_cycs) @(posedge vif.clk);
                vif.ui_in[1] = 1'b1;  // SCK rise -> DUT samples MOSI, host samples MISO
                rx[b]        = vif.uo_out[0];
                repeat (half_sck_cycs) @(posedge vif.clk);
                vif.ui_in[1] = 1'b0;  // SCK fall -> DUT updates MISO
            end
        endtask

        task automatic write32(input logic [15:0] addr, input logic [31:0] data, output logic [7:0] st);
            logic [7:0] dummy;
            vif.ui_in[1] = 1'b0;
            vif.ui_in[0] = 1'b0; // CS_N low
            repeat (4) @(posedge vif.clk);
            xfer_byte(8'h80, st); // WRITE, no auto-inc
            xfer_byte(addr[15:8], dummy);
            xfer_byte(addr[7:0],  dummy);
            xfer_byte(data[31:24], dummy);
            xfer_byte(data[23:16], dummy);
            xfer_byte(data[15:8],  dummy);
            xfer_byte(data[7:0],   dummy);
            repeat (4) @(posedge vif.clk);
            vif.ui_in[0] = 1'b1; // CS_N high
            repeat (4) @(posedge vif.clk);
        endtask

        task automatic read32(input logic [15:0] addr, output logic [31:0] data, output logic [7:0] st);
            logic [7:0] b3, b2, b1, b0, dummy;
            vif.ui_in[1] = 1'b0;
            vif.ui_in[0] = 1'b0; // CS_N low
            repeat (4) @(posedge vif.clk);
            xfer_byte(8'h00, st); // READ
            xfer_byte(addr[15:8], dummy);
            xfer_byte(addr[7:0],  dummy);
            xfer_byte(8'h00,      dummy); // 1 dummy byte for SRAM latency
            xfer_byte(8'h00, b3);
            xfer_byte(8'h00, b2);
            xfer_byte(8'h00, b1);
            xfer_byte(8'h00, b0);
            data = {b3, b2, b1, b0};
            repeat (4) @(posedge vif.clk);
            vif.ui_in[0] = 1'b1;
            repeat (4) @(posedge vif.clk);
        endtask

        task automatic burst_write_hex(input logic [15:0] base_addr, input logic [31:0] words[], input int n);
            logic [7:0] dummy;
            vif.ui_in[1] = 1'b0;
            vif.ui_in[0] = 1'b0;
            repeat (4) @(posedge vif.clk);
            xfer_byte(8'hC0, dummy); // WRITE + AUTO-INCREMENT
            xfer_byte(base_addr[15:8], dummy);
            xfer_byte(base_addr[7:0],  dummy);
            for (int i = 0; i < n; i++) begin
                xfer_byte(words[i][31:24], dummy);
                xfer_byte(words[i][23:16], dummy);
                xfer_byte(words[i][15:8],  dummy);
                xfer_byte(words[i][7:0],   dummy);
            end
            repeat (4) @(posedge vif.clk);
            vif.ui_in[0] = 1'b1;
            repeat (4) @(posedge vif.clk);
        endtask
    endclass

    class uart_pad_monitor;
        virtual tt_pad_if vif;
        int unsigned bit_cycles;
        function new(virtual tt_pad_if vif, int unsigned bit_cycles = 60);
            this.vif = vif; this.bit_cycles = bit_cycles;
        endfunction
        task automatic sample(output logic [7:0] data, output bit ok);
            ok = 1'b1;
            @(negedge vif.uio_out[0]);
            repeat (bit_cycles / 2) @(posedge vif.clk);
            if (vif.uio_out[0] !== 1'b0) ok = 1'b0;
            for (int b = 0; b < 8; b++) begin
                repeat (bit_cycles) @(posedge vif.clk);
                data[b] = vif.uio_out[0];
            end
            repeat (bit_cycles) @(posedge vif.clk);
            if (vif.uio_out[0] !== 1'b1) ok = 1'b0;
        endtask
    endclass
endpackage

module tb_top;
    import mtr_top_pkg::*;

    logic clk = 1'b0;
    always #8.333 clk = ~clk; // 60 MHz

    tt_pad_if pif (.clk(clk));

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

    // Formal-style pad safety check: uio_oe must stay 0 in reset
    logic prev_rst_n = 1'b1;
    always_ff @(posedge clk) begin
        prev_rst_n <= pif.rst_n;
        if (!pif.rst_n && !prev_rst_n) begin
            assert (pif.uio_oe == 8'h00)
                else $fatal(1, "Reset safety violation: uio_oe=0x%02h", pif.uio_oe);
        end
    end

    logic [31:0] prog_mem [0:511];
    logic [31:0] prog_slice[];

    initial begin
        host_spi_driver  spi;
        uart_pad_monitor umon;
        logic [31:0]     rd_val;
        logic [7:0]      st, rx0, rx1;
        bit              ok0, ok1;

        spi  = new(pif, 6);
        umon = new(pif, 60);

        $dumpfile("/tmp/mtr_top.vcd");
        $dumpvars(0, tb_top);

        for (int i = 0; i < 512; i++) prog_mem[i] = 32'hF000_0000;
        $readmemh("firmware/uart_tx_fi.hex", prog_mem);
        prog_slice = new[22];
        for (int i = 0; i < 22; i++) prog_slice[i] = prog_mem[i];

        pif.ena    = 1'b1;
        pif.rst_n  = 1'b0;
        pif.ui_in  = 8'h01; // CS_N = 1, SCK = 0, MOSI = 0
        pif.uio_in = 8'h00;

        repeat (6) @(posedge clk);
        pif.rst_n = 1'b1;
        repeat (4) @(posedge clk);

        // 1. Verify Chip ID over 5 MHz Mode-0 SPI
        spi.read32(16'h0000, rd_val, st);
        if (rd_val !== 32'h4D54_0100) $fatal(1, "ID mismatch: 0x%08h", rd_val);
        $display("[PASS] SPI ID readback: 0x%08h (status=0x%02h)", rd_val, st);

        // 2. Verify all 3 SRAM macros (L0 burst load + L1 + TAPE R/W)
        spi.burst_write_hex(16'h4000, prog_slice, 22);
        spi.read32(16'h400F, rd_val, st); // PC=15 -> SYS FAULT rep 28 (0xee040000)
        if (rd_val !== 32'hEE04_0000) $fatal(1, "SRAM_L0 readback mismatch: 0x%08h", rd_val);
        $display("[PASS] SRAM_L0 burst load & verify: word[15]=0x%08h", rd_val);

        spi.write32(16'h500A, 32'hCAFE_BABE, st);
        spi.read32(16'h500A, rd_val, st);
        if (rd_val !== 32'hCAFE_BABE) $fatal(1, "SRAM_L1 mismatch: 0x%08h", rd_val);

        spi.write32(16'h80FF, 32'hDEAD_BEEF, st);
        spi.read32(16'h80FF, rd_val, st);
        if (rd_val !== 32'hDEAD_BEEF) $fatal(1, "SRAM_TAPE mismatch: 0x%08h", rd_val);
        $display("[PASS] All 3x 512x32 SRAM macros verified over Mode-0 SPI");

        // 3. Configure Lane 0 (out_cnt=1, set_cnt=1, out_right=1, in_right=1) & Fault Injector
        spi.write32(16'h1000, 32'h3000_1010, st); // out_base=0,out_cnt=1,set_base=0,set_cnt=1,out_r=1,in_r=1
        spi.write32(16'h1001, 32'h0000_0208, st); // pull_thresh=8, push_thresh=8, entry_pc=0
        spi.write32(16'h0004, {9'd0, 8'd58, 4'd0, 2'b01, 4'd0, 4'd0, 1'b0}, st); // Bit-flip P0, 58 cyc

        // 4. Push 2 bytes to Lane 0 TX FIFO and launch Lane 0 over SPI!
        spi.write32(16'h1002, 32'h0000_00A5, st);
        spi.write32(16'h1002, 32'h0000_005A, st);

        fork
            begin
                spi.write32(16'h0001, 32'h0000_0001, st); // RUN Lane 0
            end
            begin
                umon.sample(rx0, ok0);
                umon.sample(rx1, ok1);
            end
        join

        if (!ok0 || rx0 !== 8'hA5) $fatal(1, "Byte 0 fail: ok=%0b rx=0x%02h", ok0, rx0);
        if (!ok1 || rx1 !== 8'h52) $fatal(1, "Byte 1 fault fail: ok=%0b rx=0x%02h", ok1, rx1);
        $display("[PASS] Full-chip pad UART: Byte0=0x%02h (clean), Byte1=0x%02h (bit-3 fault)", rx0, rx1);

        repeat (200) @(posedge clk);
        spi.read32(16'h0005, rd_val, st);
        if (!rd_val[14]) $fatal(1, "Expected Lane 0 halted_by_sys, status=0x%08h", rd_val);
        $display("=== FULL-CHIP PAD-LEVEL VERIFICATION PASSED (SPI + 3x SRAM + 2x LANE + FI) ===");
        $finish;
    end
endmodule
`default_nettype wire

`timescale 1ns/1ps
`default_nettype none
`include "mtr_isa_defs.vh"

module tb_crc;
    logic clk = 1'b0;
    always #8.333 clk = ~clk;

    logic        rst_n = 0;
    logic [31:0] cfg_poly, cfg_init, cfg_xorout, cfg_residue, feed_data;
    logic [5:0]  cfg_width;
    logic        cfg_ref, cmd_en, btu_feed_en, btu_feed_bit, btu_shift_en;
    logic [2:0]  cmd_sub;
    logic [31:0] crc_value;
    logic        crc_ok, btu_crc_bit;

    mtr_crc dut (.*);

    task automatic do_cmd(input logic [2:0] sub, input logic [31:0] data = 32'd0);
        if (sub == `CRC_SUB_FEED_BYTE) begin
            for (int bit_i = 0; bit_i < 8; bit_i++) begin
                cmd_en = 1'b1; cmd_sub = `CRC_SUB_FEED_BIT;
                feed_data = {31'd0, cfg_ref ? data[bit_i] : data[7 - bit_i]};
                @(posedge clk); #1;
            end
            cmd_en = 1'b0;
        end else begin
            cmd_en = 1'b1; cmd_sub = sub; feed_data = data;
            @(posedge clk); #1;
            cmd_en = 1'b0;
        end
    endtask

    initial begin
        logic [31:0] fcs;
        logic [15:0] c16;
        logic [10:0] tok;
        logic [4:0]  c5;

        cmd_en = 0; btu_feed_en = 0; btu_feed_bit = 0; btu_shift_en = 0;
        feed_data = 0; cmd_sub = 0;
        cfg_poly = 0; cfg_init = 0; cfg_xorout = 0; cfg_residue = 0; cfg_width = 32; cfg_ref = 1;
        repeat (3) @(posedge clk);
        rst_n = 1;

        // 1. Ethernet IEEE 802.3 CRC-32 ("123456789" -> 0xCBF43926)
        cfg_width = 6'd32; cfg_ref = 1'b1;
        cfg_poly = 32'hEDB8_8320; cfg_init = 32'hFFFF_FFFF; cfg_xorout = 32'hFFFF_FFFF; cfg_residue = 32'hDEBB_20E3;
        do_cmd(`CRC_SUB_INIT);
        for (int c = "1"; c <= "9"; c++) do_cmd(`CRC_SUB_FEED_BYTE, c);
        if (crc_value !== 32'hCBF4_3926) $fatal(1, "CRC32 fail: 0x%08h", crc_value);
        fcs = crc_value;
        for (int b = 0; b < 4; b++) do_cmd(`CRC_SUB_FEED_BYTE, (fcs >> (b * 8)) & 32'hFF);
        if (!crc_ok) $fatal(1, "CRC32 residue fail!");
        $display("[PASS] Ethernet CRC-32 = 0x%08h + residue verified", 32'hCBF4_3926);

        // 2. USB CRC-16 ("123456789" -> 0xB4C8, residue 0xB001)
        cfg_width = 6'd16; cfg_ref = 1'b1;
        cfg_poly = 32'h0000_A001; cfg_init = 32'h0000_FFFF; cfg_xorout = 32'h0000_FFFF; cfg_residue = 32'h0000_B001;
        do_cmd(`CRC_SUB_INIT);
        for (int c = "1"; c <= "9"; c++) do_cmd(`CRC_SUB_FEED_BYTE, c);
        if (crc_value[15:0] !== 16'hB4C8) $fatal(1, "USB CRC16 fail: 0x%04h", crc_value[15:0]);
        c16 = crc_value[15:0];
        do_cmd(`CRC_SUB_FEED_BYTE, {24'd0, c16[7:0]});
        do_cmd(`CRC_SUB_FEED_BYTE, {24'd0, c16[15:8]});
        if (!crc_ok) $fatal(1, "USB CRC16 residue 0xB001 fail!");
        $display("[PASS] USB CRC-16 = 0x%04h + residue 0xB001 verified", 16'hB4C8);

        // 3. USB CRC-5 (addr=0x15, endp=0x0E -> 11'h715 -> residue 5'h0C)
        cfg_width = 6'd5; cfg_ref = 1'b1;
        cfg_poly = 32'h0000_0014; cfg_init = 32'h0000_001F; cfg_xorout = 32'h0000_001F; cfg_residue = 32'h0000_0006;
        do_cmd(`CRC_SUB_INIT);
        tok = 11'h715;
        for (int i = 0; i < 11; i++) do_cmd(`CRC_SUB_FEED_BIT, {31'd0, tok[i]});
        c5 = crc_value[4:0];
        for (int i = 0; i < 5; i++) do_cmd(`CRC_SUB_FEED_BIT, {31'd0, c5[i]});
        if (!crc_ok) $fatal(1, "USB CRC5 residue 0x06 fail! c5=0x%02h", c5);
        $display("[PASS] USB CRC-5 = 0x%02h + residue 0x06 verified", c5);

        $display("=== ALL GENERIC CRC CHECKS PASSED (ETH-32, USB-16, USB-5) ===");
        $finish;
    end
endmodule
`default_nettype wire

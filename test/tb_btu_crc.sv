`timescale 1ns/1ps
`default_nettype none
`include "mtr_isa_defs.vh"

module tb_btu_crc;
    logic clk = 1'b0;
    always #8.333 clk = ~clk;

    logic        rst_n = 0;
    logic [15:0] cfg_period, cfg_rx_ph;
    logic [7:0]  cfg_frac;
    logic [1:0]  cfg_line_mode;
    logic        cfg_pol, cfg_diff_en, cfg_stuff_en, cfg_stuff_mode;
    logic [2:0]  cfg_stuff_n;

    logic [31:0] crc_poly, crc_init, crc_xorout, crc_residue;
    logic [5:0]  crc_width;
    logic        crc_ref;

    // TX side
    logic        tx_ctl_en, tx_req, tx_osr_bit, tx_ready, tx_drive_en, wire_dp, wire_dm;
    logic [3:0]  tx_ctl_act, tx_mods;
    logic [2:0]  tx_src;
    logic        tx_crc_cmd_en, tx_crc_feed_en, tx_crc_feed_bit, tx_crc_shift_en, tx_crc_bit, tx_crc_ok;
    logic [2:0]  tx_crc_cmd_sub;
    logic [31:0] tx_crc_val;

    // RX side
    logic        rx_ctl_en, rx_req, rx_valid, rx_bit, rx_err, rx_eop;
    logic [3:0]  rx_ctl_act, rx_mods;
    logic        rx_crc_cmd_en, rx_crc_feed_en, rx_crc_feed_bit, rx_crc_shift_en, rx_crc_bit, rx_crc_ok;
    logic [2:0]  rx_crc_cmd_sub;
    logic [31:0] rx_crc_val;

    mtr_crc u_tx_crc (
        .clk(clk), .rst_n(rst_n),
        .cfg_poly(crc_poly), .cfg_init(crc_init), .cfg_xorout(crc_xorout),
        .cfg_residue(crc_residue), .cfg_width(crc_width), .cfg_ref(crc_ref),
        .cmd_en(tx_crc_cmd_en), .cmd_sub(tx_crc_cmd_sub), .feed_data(32'd0),
        .btu_feed_en(tx_crc_feed_en), .btu_feed_bit(tx_crc_feed_bit),
        .btu_shift_en(tx_crc_shift_en), .btu_crc_bit(tx_crc_bit),
        .crc_value(tx_crc_val), .crc_ok(tx_crc_ok)
    );

    mtr_btu u_tx_btu (
        .clk(clk), .rst_n(rst_n),
        .cfg_period(cfg_period), .cfg_frac(cfg_frac), .cfg_line_mode(cfg_line_mode),
        .cfg_pol(cfg_pol), .cfg_diff_en(cfg_diff_en), .cfg_stuff_en(cfg_stuff_en),
        .cfg_stuff_mode(cfg_stuff_mode), .cfg_stuff_n(cfg_stuff_n), .cfg_rx_ph(cfg_rx_ph),
        .ctl_en(tx_ctl_en), .ctl_act(tx_ctl_act),
        .txb_req(tx_req), .txb_src(tx_src), .txb_mods(tx_mods), .txb_osr_bit(tx_osr_bit), .txb_ready(tx_ready),
        .rxb_req(1'b0), .rxb_mods(4'd0), .rxb_valid(), .rxb_bit(),
        .btu_tick(), .btu_rxerr(), .btu_eop(),
        .crc_feed_en(tx_crc_feed_en), .crc_feed_bit(tx_crc_feed_bit),
        .crc_shift_en(tx_crc_shift_en), .crc_bit_in(tx_crc_bit),
        .rx_dp(1'b0), .rx_dm(1'b0),
        .tx_drive_en(tx_drive_en), .tx_dp(wire_dp), .tx_dm(wire_dm)
    );

    mtr_crc u_rx_crc (
        .clk(clk), .rst_n(rst_n),
        .cfg_poly(crc_poly), .cfg_init(crc_init), .cfg_xorout(crc_xorout),
        .cfg_residue(crc_residue), .cfg_width(crc_width), .cfg_ref(crc_ref),
        .cmd_en(rx_crc_cmd_en), .cmd_sub(rx_crc_cmd_sub), .feed_data(32'd0),
        .btu_feed_en(rx_crc_feed_en), .btu_feed_bit(rx_crc_feed_bit),
        .btu_shift_en(rx_crc_shift_en), .btu_crc_bit(rx_crc_bit),
        .crc_value(rx_crc_val), .crc_ok(rx_crc_ok)
    );

    mtr_btu u_rx_btu (
        .clk(clk), .rst_n(rst_n),
        .cfg_period(cfg_period), .cfg_frac(cfg_frac), .cfg_line_mode(cfg_line_mode),
        .cfg_pol(cfg_pol), .cfg_diff_en(cfg_diff_en), .cfg_stuff_en(cfg_stuff_en),
        .cfg_stuff_mode(cfg_stuff_mode), .cfg_stuff_n(cfg_stuff_n), .cfg_rx_ph(cfg_rx_ph),
        .ctl_en(rx_ctl_en), .ctl_act(rx_ctl_act),
        .txb_req(1'b0), .txb_src(3'd0), .txb_mods(4'd0), .txb_osr_bit(1'b0), .txb_ready(),
        .rxb_req(rx_req), .rxb_mods(rx_mods), .rxb_valid(rx_valid), .rxb_bit(rx_bit),
        .btu_tick(), .btu_rxerr(rx_err), .btu_eop(rx_eop),
        .crc_feed_en(rx_crc_feed_en), .crc_feed_bit(rx_crc_feed_bit),
        .crc_shift_en(rx_crc_shift_en), .crc_bit_in(rx_crc_bit),
        .rx_dp(wire_dp), .rx_dm(wire_dm),
        .tx_drive_en(), .tx_dp(), .tx_dm()
    );

    task automatic tx_send(input logic [2:0] src, input logic [3:0] mods, input logic b = 1'b0);
        tx_req = 1'b1; tx_src = src; tx_mods = mods; tx_osr_bit = b;
        do @(posedge clk); while (!tx_ready);
        #1;
        tx_req = 1'b0;
    endtask

    task automatic rx_recv_byte(input logic [3:0] mods, output logic [7:0] outb);
        outb = 8'h00;
        for (int i = 0; i < 8; i++) begin
            rx_req = 1'b1; rx_mods = mods;
            do @(posedge clk); while (!rx_valid);
            outb[i] = rx_bit;
            #1;
            rx_req = 1'b0;
        end
    endtask

    initial begin
        logic [7:0] usb_pay [0:3];
        logic [7:0] usb_rx  [0:5];
        logic [7:0] eth_pay [0:3];
        logic [7:0] eth_rx  [0:7];
        logic [7:0] sync_rx;

        tx_ctl_en = 0; tx_ctl_act = 0; tx_req = 0; tx_src = 0; tx_mods = 0; tx_osr_bit = 0;
        rx_ctl_en = 0; rx_ctl_act = 0; rx_req = 0; rx_mods = 0;
        tx_crc_cmd_en = 0; tx_crc_cmd_sub = 0; rx_crc_cmd_en = 0; rx_crc_cmd_sub = 0;

        // =====================================================================
        // TEST 1: Low-Speed USB 1.5 Mbps (NRZI + 6-ones stuffing + CRC16 + SE0)
        // =====================================================================
        cfg_period = 16'd40; cfg_frac = 8'd0; cfg_line_mode = 2'b01; cfg_pol = 1'b1;
        cfg_diff_en = 1'b1; cfg_stuff_en = 1'b1; cfg_stuff_mode = 1'b0; cfg_stuff_n = 3'd6;
        cfg_rx_ph = 16'd20;
        crc_width = 6'd16; crc_ref = 1'b1;
        crc_poly = 32'h0000_A001; crc_init = 32'h0000_FFFF; crc_xorout = 32'h0000_FFFF; crc_residue = 32'h0000_B001;

        rst_n = 0; repeat (4) @(posedge clk); rst_n = 1; @(posedge clk);
        tx_crc_cmd_en = 1; tx_crc_cmd_sub = `CRC_SUB_INIT;
        rx_crc_cmd_en = 1; rx_crc_cmd_sub = `CRC_SUB_INIT;
        @(posedge clk); #1;
        tx_crc_cmd_en = 0; rx_crc_cmd_en = 0;

        // Payload includes 0xFF, 0xFF (16 consecutive 1s -> forces 2 hardware stuffed bits!)
        usb_pay[0] = 8'hFF; usb_pay[1] = 8'hFF; usb_pay[2] = 8'hA5; usb_pay[3] = 8'h3C;

        fork
            begin
                // SYNC byte 0x80 (no CRC, no stuff, NRZI coded)
                for (int i = 0; i < 8; i++)
                    tx_send(`TXB_SRC_OSR, 4'b0100, (8'h80 >> i) & 1'b1);
                // 4 payload bytes (CRC + stuff + NRZI)
                for (int n = 0; n < 4; n++)
                    for (int i = 0; i < 8; i++)
                        tx_send(`TXB_SRC_OSR, 4'b0111, usb_pay[n][i]);
                // 16 CRC bits (stuff + NRZI, no self-CRC feed)
                for (int i = 0; i < 16; i++)
                    tx_send(`TXB_SRC_CRC_BIT, 4'b0110, 1'b0);
                // EOP: 2x SE0 + 1x J
                tx_send(`TXB_SRC_SYM_SE0, 4'b0000);
                tx_send(`TXB_SRC_SYM_SE0, 4'b0000);
                tx_send(`TXB_SRC_SYM_J,   4'b0000);
            end
            begin
                rx_recv_byte(4'b0000, sync_rx); // SYNC
                for (int n = 0; n < 6; n++)
                    rx_recv_byte(4'b0011, usb_rx[n]); // 4 payload + 2 CRC bytes (unstuff + CRC)
            end
        join

        repeat (120) @(posedge clk);
        if (sync_rx !== 8'h80) $fatal(1, "USB SYNC fail: 0x%02h", sync_rx);
        for (int n = 0; n < 4; n++)
            if (usb_rx[n] !== usb_pay[n]) $fatal(1, "USB payload[%0d] fail: got 0x%02h exp 0x%02h", n, usb_rx[n], usb_pay[n]);
        if (!rx_crc_ok || rx_err || !rx_eop)
            $fatal(1, "USB status fail: crc_ok=%0b rx_err=%0b eop=%0b", rx_crc_ok, rx_err, rx_eop);
        $display("[PASS] Low-Speed USB 1.5 Mbps loopback: SYNC=0x%02h, 0xFFFF stuffed/unstuffed, CRC16 residue OK, EOP=1", sync_rx);

        // =====================================================================
        // TEST 2: 10BASE-T Ethernet 10 Mbps (Manchester 6 cyc/bit + CRC32)
        // =====================================================================
        cfg_period = 16'd6; cfg_frac = 8'd0; cfg_line_mode = 2'b11; cfg_pol = 1'b0;
        cfg_diff_en = 1'b0; cfg_stuff_en = 1'b0; cfg_stuff_n = 3'd0; cfg_rx_ph = 16'd3;
        crc_width = 6'd32; crc_ref = 1'b1;
        crc_poly = 32'hEDB8_8320; crc_init = 32'hFFFF_FFFF; crc_xorout = 32'hFFFF_FFFF; crc_residue = 32'hDEBB_20E3;

        rst_n = 0; repeat (4) @(posedge clk); rst_n = 1; @(posedge clk);
        tx_crc_cmd_en = 1; tx_crc_cmd_sub = `CRC_SUB_INIT;
        rx_crc_cmd_en = 1; rx_crc_cmd_sub = `CRC_SUB_INIT;
        @(posedge clk); #1;
        tx_crc_cmd_en = 0; rx_crc_cmd_en = 0;

        eth_pay[0] = 8'h55; eth_pay[1] = 8'hD5; eth_pay[2] = 8'h4A; eth_pay[3] = 8'h53;

        fork
            begin
                for (int n = 0; n < 4; n++)
                    for (int i = 0; i < 8; i++)
                        tx_send(`TXB_SRC_OSR, 4'b0101, eth_pay[n][i]);
                for (int i = 0; i < 32; i++)
                    tx_send(`TXB_SRC_CRC_BIT, 4'b0100, 1'b0);
            end
            begin
                for (int n = 0; n < 8; n++)
                    rx_recv_byte(4'b0001, eth_rx[n]);
            end
        join

        repeat (20) @(posedge clk);
        for (int n = 0; n < 4; n++)
            if (eth_rx[n] !== eth_pay[n]) $fatal(1, "ETH payload[%0d] fail: got 0x%02h exp 0x%02h", n, eth_rx[n], eth_pay[n]);
        if (!rx_crc_ok || rx_err)
            $fatal(1, "ETH status fail: crc_ok=%0b rx_err=%0b", rx_crc_ok, rx_err);
        $display("[PASS] 10BASE-T Ethernet 10 Mbps Manchester loopback: payload + IEEE CRC-32 residue OK, rx_err=0");

        $display("=== ALL BTU + CRC LOOPBACK TESTS PASSED (USB 1.5M + 10BASE-T ETH) ===");
        $finish;
    end
endmodule
`default_nettype wire

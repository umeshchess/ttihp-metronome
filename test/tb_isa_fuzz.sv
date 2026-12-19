`timescale 1ns/1ps
`default_nettype none

module tb_isa_fuzz;
    logic clk = 1'b0;
    always #5 clk = ~clk;

    logic        rst_n;
    logic        ctrl_run, ctrl_step, ctrl_clear;
    logic [8:0]  cfg_entry_pc;
    logic        halted_by_sys;

    logic        sram_en;
    logic [8:0]  sram_addr;
    logic [31:0] sram_dout;
    logic [31:0] imem [0:511];

    always @(posedge clk) begin
        if (sram_en) sram_dout <= imem[sram_addr];
    end

    logic [12:0] pin_sync, pin_rise, pin_fall;
    logic [13:0] lane_out, lane_oe;

    logic [3:0]  cfg_out_base, cfg_out_cnt, cfg_set_base, cfg_set_cnt, cfg_in_base, cfg_ss_base;
    logic [2:0]  cfg_ss_cnt;
    logic        cfg_ss_opt, cfg_out_right, cfg_in_right;
    logic [5:0]  cfg_pull_thresh, cfg_push_thresh;

    logic        host_tx_wr, host_rx_rd;
    logic [31:0] host_tx_data, host_rx_data;
    logic        tx_fifo_full, tx_fifo_empty, rx_fifo_full, rx_fifo_empty;
    logic [2:0]  tx_fifo_level, rx_fifo_level;

    logic [7:0]  xlane_irq_in;
    logic        xlane_sync_go;
    logic        xlane_irq_set_en, xlane_irq_clr_en, xlane_sync_req;
    logic [2:0]  xlane_irq_idx, xlane_sync_idx;

    logic        crc_cmd_en;
    logic [2:0]  crc_cmd_sub;
    logic [31:0] crc_feed_data, crc_value;
    logic        crc_ok;

    logic        txb_req, txb_osr_bit, txb_ready;
    logic [2:0]  txb_src;
    logic [3:0]  txb_mods;
    logic        rxb_req, rxb_valid, rxb_bit;
    logic [3:0]  rxb_mods;

    logic        btu_tick, btu_rxerr, btu_eop;
    logic        btu_ctl_en, fault_fire, trace_mark;
    logic [3:0]  btu_ctl_act, trace_mark_val;

    logic [8:0]  dbg_pc;
    logic [31:0] dbg_x, dbg_y;
    logic [7:0]  dbg_flags;
    logic        dbg_stalled;

    mtr_lane dut (
        .clk(clk), .rst_n(rst_n),
        .ctrl_run(ctrl_run), .ctrl_step(ctrl_step), .ctrl_clear(ctrl_clear),
        .cfg_entry_pc(cfg_entry_pc), .halted_by_sys(halted_by_sys),
        .sram_en(sram_en), .sram_addr(sram_addr), .sram_dout(sram_dout),
        .pin_sync(pin_sync), .pin_rise(pin_rise), .pin_fall(pin_fall),
        .lane_out(lane_out), .lane_oe(lane_oe),
        .cfg_out_base(cfg_out_base), .cfg_out_cnt(cfg_out_cnt),
        .cfg_set_base(cfg_set_base), .cfg_set_cnt(cfg_set_cnt),
        .cfg_in_base(cfg_in_base), .cfg_ss_base(cfg_ss_base),
        .cfg_ss_cnt(cfg_ss_cnt), .cfg_ss_opt(cfg_ss_opt),
        .cfg_out_right(cfg_out_right), .cfg_in_right(cfg_in_right),
        .cfg_pull_thresh(cfg_pull_thresh), .cfg_push_thresh(cfg_push_thresh),
        .host_tx_wr(host_tx_wr), .host_tx_data(host_tx_data),
        .tx_fifo_full(tx_fifo_full), .tx_fifo_empty(tx_fifo_empty), .tx_fifo_level(tx_fifo_level),
        .host_rx_rd(host_rx_rd), .host_rx_data(host_rx_data),
        .rx_fifo_full(rx_fifo_full), .rx_fifo_empty(rx_fifo_empty), .rx_fifo_level(rx_fifo_level),
        .xlane_irq_in(xlane_irq_in), .xlane_sync_go(xlane_sync_go),
        .xlane_irq_set_en(xlane_irq_set_en), .xlane_irq_clr_en(xlane_irq_clr_en),
        .xlane_irq_idx(xlane_irq_idx),
        .xlane_sync_req(xlane_sync_req), .xlane_sync_idx(xlane_sync_idx),
        .crc_cmd_en(crc_cmd_en), .crc_cmd_sub(crc_cmd_sub), .crc_feed_data(crc_feed_data),
        .crc_value(crc_value), .crc_ok(crc_ok),
        .txb_req(txb_req), .txb_src(txb_src), .txb_mods(txb_mods),
        .txb_osr_bit(txb_osr_bit), .txb_ready(txb_ready),
        .rxb_req(rxb_req), .rxb_mods(rxb_mods), .rxb_valid(rxb_valid), .rxb_bit(rxb_bit),
        .btu_tick(btu_tick), .btu_rxerr(btu_rxerr), .btu_eop(btu_eop),
        .btu_ctl_en(btu_ctl_en), .btu_ctl_act(btu_ctl_act),
        .fault_fire(fault_fire), .trace_mark(trace_mark), .trace_mark_val(trace_mark_val),
        .dbg_pc(dbg_pc), .dbg_x(dbg_x), .dbg_y(dbg_y),
        .dbg_flags(dbg_flags), .dbg_stalled(dbg_stalled)
    );

    wire [34:0] sideband_pack = {
        (trace_mark ? trace_mark_val : 4'd0),
        trace_mark,
        fault_fire,
        (btu_ctl_en ? btu_ctl_act : 4'd0),
        btu_ctl_en,
        (rxb_req ? rxb_mods : 4'd0),
        rxb_req,
        (txb_req ? txb_osr_bit : 1'b0),
        (txb_req ? txb_mods : 4'd0),
        (txb_req ? txb_src : 3'd0),
        txb_req,
        (crc_cmd_en ? crc_cmd_sub : 3'd0),
        crc_cmd_en,
        ((xlane_irq_set_en || xlane_irq_clr_en || xlane_sync_req) ? xlane_irq_idx : 3'd0),
        xlane_sync_req,
        xlane_irq_clr_en,
        xlane_irq_set_en
    };

    initial begin
        string in_path, out_path;
        int fin, fout, n_progs, n_ins, n_tx, n_cyc, rc;
        logic [31:0] w, cv;
        logic [12:0] ps, pr, pf;
        logic [7:0]  xi;
        logic [7:0]  ext_bits;
        logic [34:0] sb_pre;
        int c_ep, c_ob, c_oc, c_sb, c_sc, c_ib, c_ssb, c_ssc, c_sso, c_or, c_ir, c_pt, c_pht;

        if (!$value$plusargs("IN=%s", in_path))   in_path  = "/tmp/fuzz_in.txt";
        if (!$value$plusargs("OUT=%s", out_path)) out_path = "/tmp/fuzz_out.txt";

        fin  = $fopen(in_path, "r");
        fout = $fopen(out_path, "w");
        if (fin == 0 || fout == 0) $fatal(1, "Failed to open fuzz I/O files");

        rc = $fscanf(fin, "%d\n", n_progs);
        for (int p = 0; p < n_progs; p++) begin
            rc = $fscanf(fin, "%d %d %d %d %d %d %d %d %d %d %d %d %d %d %d %d\n",
                         n_ins, n_tx, n_cyc,
                         c_ep, c_ob, c_oc, c_sb, c_sc, c_ib, c_ssb, c_ssc, c_sso, c_or, c_ir, c_pt, c_pht);
            cfg_entry_pc    = c_ep[8:0];
            cfg_out_base    = c_ob[3:0];  cfg_out_cnt     = c_oc[3:0];
            cfg_set_base    = c_sb[3:0];  cfg_set_cnt     = c_sc[3:0];
            cfg_in_base     = c_ib[3:0];  cfg_ss_base     = c_ssb[3:0];
            cfg_ss_cnt      = c_ssc[2:0]; cfg_ss_opt      = c_sso[0];
            cfg_out_right   = c_or[0];    cfg_in_right    = c_ir[0];
            cfg_pull_thresh = c_pt[5:0];  cfg_push_thresh = c_pht[5:0];

            for (int i = 0; i < 512; i++) imem[i] = 32'hF000_0000;
            for (int i = 0; i < n_ins; i++) begin
                rc = $fscanf(fin, "%h\n", w);
                imem[i] = w;
            end

            rst_n = 1'b0; ctrl_run = 1'b0; ctrl_step = 1'b0; ctrl_clear = 1'b0;
            host_tx_wr = 1'b0; host_tx_data = 32'd0; host_rx_rd = 1'b0;
            pin_sync = 13'd0; pin_rise = 13'd0; pin_fall = 13'd0; xlane_irq_in = 8'd0;
            xlane_sync_go = 1'b0; crc_value = 32'd0; crc_ok = 1'b0;
            txb_ready = 1'b0; rxb_valid = 1'b0; rxb_bit = 1'b0;
            btu_tick = 1'b0; btu_rxerr = 1'b0; btu_eop = 1'b0;
            sram_dout = 32'd0;
            repeat (2) @(posedge clk);
            rst_n = 1'b1;
            @(negedge clk);
            ctrl_clear = 1'b1;
            @(posedge clk);
            @(negedge clk);
            ctrl_clear = 1'b0;

            for (int i = 0; i < n_tx; i++) begin
                rc = $fscanf(fin, "%h\n", w);
                host_tx_wr = 1'b1; host_tx_data = w;
                @(posedge clk);
                @(negedge clk);
            end
            host_tx_wr = 1'b0;

            ctrl_run = 1'b1;
            for (int c = 0; c < n_cyc; c++) begin
                rc = $fscanf(fin, "%h %h %h %h %h %h\n", ps, pr, pf, xi, ext_bits, cv);
                pin_sync      = ps;
                pin_rise      = pr;
                pin_fall      = pf;
                xlane_irq_in  = xi;
                xlane_sync_go = ext_bits[0];
                crc_ok        = ext_bits[1];
                txb_ready     = ext_bits[2];
                rxb_valid     = ext_bits[3];
                rxb_bit       = ext_bits[4];
                btu_tick      = ext_bits[5];
                btu_rxerr     = ext_bits[6];
                btu_eop       = ext_bits[7];
                crc_value     = cv;
                #1;
                sb_pre = sideband_pack;
                @(posedge clk);
                #1;
                $fwrite(fout, "%03x %08x %08x %08x %08x %04x %04x %02x %08x %01x %09x\n",
                        dbg_pc, dbg_x, dbg_y, dut.reg_osr, dut.reg_isr,
                        lane_out, lane_oe, dbg_flags, dut.status_word, halted_by_sys, sb_pre);
                @(negedge clk);
            end
            ctrl_run = 1'b0;

            $fwrite(fout, "RX %0d", rx_fifo_level);
            while (!rx_fifo_empty) begin
                $fwrite(fout, " %08x", host_rx_data);
                host_rx_rd = 1'b1;
                @(posedge clk);
                @(negedge clk);
                host_rx_rd = 1'b0;
            end
            $fwrite(fout, "\n");
        end
        $fclose(fin);
        $fclose(fout);
        $finish;
    end
endmodule
`default_nettype wire

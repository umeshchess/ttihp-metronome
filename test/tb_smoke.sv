`timescale 1ns/1ps
`default_nettype none

interface mtr_if (input logic clk);
    logic        rst_n;
    logic        ctrl_run;
    logic        host_tx_wr;
    logic [31:0] host_tx_data;
    logic [7:0]  uio_out;
    logic [7:0]  uio_oe;
    logic        fault_fire;
    logic        fault_active;
    logic        halted_by_sys;
endinterface

package mtr_tb_pkg;
    class uart_txn;
        logic [7:0] data;
        bit         start_ok;
        bit         stop_ok;
        bit         fault_seen;

        function string sprint();
            return $sformatf("data=0x%02h start_ok=%0b stop_ok=%0b fault_seen=%0b",
                             data, start_ok, stop_ok, fault_seen);
        endfunction
    endclass

    class uart_monitor;
        virtual mtr_if vif;
        uart_txn       rx_q[$];
        int unsigned   bit_cycles;

        function new(virtual mtr_if vif, int unsigned bit_cycles = 60);
            this.vif        = vif;
            this.bit_cycles = bit_cycles;
        endfunction

        task automatic sample_byte(output uart_txn tr);
            tr = new();
            tr.fault_seen = 1'b0;

            @(negedge vif.uio_out[0]);
            repeat (bit_cycles / 2) @(posedge vif.clk);
            tr.start_ok = (vif.uio_out[0] === 1'b0);

            for (int b = 0; b < 8; b++) begin
                repeat (bit_cycles) @(posedge vif.clk);
                tr.data[b] = vif.uio_out[0];
                if (vif.fault_active) tr.fault_seen = 1'b1;
            end

            repeat (bit_cycles) @(posedge vif.clk);
            tr.stop_ok = (vif.uio_out[0] === 1'b1);
            rx_q.push_back(tr);
        endtask
    endclass

    class uart_scoreboard;
        int unsigned pass_cnt = 0;
        int unsigned fail_cnt = 0;

        function void check(uart_txn tr, logic [7:0] exp_data, bit exp_fault, string tag);
            if (!tr.start_ok || !tr.stop_ok || tr.data !== exp_data || tr.fault_seen !== exp_fault) begin
                $error("[SB FAIL] %s: got (%s) expected data=0x%02h fault=%0b",
                       tag, tr.sprint(), exp_data, exp_fault);
                fail_cnt++;
            end else begin
                $display("[SB PASS] %s: %s", tag, tr.sprint());
                pass_cnt++;
            end
        endfunction
    endclass
endpackage

module tb_smoke;
    import mtr_tb_pkg::*;

    logic clk = 1'b0;
    always #8.333 clk = ~clk; // 60 MHz

    mtr_if mif (.clk(clk));

    // Behavioral 512x32 1-cycle-latency SRAM (matches IHP RM_IHPSG13_1P_512x32)
    logic [31:0] imem [0:511];
    logic [31:0] sram_dout;
    logic        sram_en;
    logic [8:0]  sram_addr;

    always_ff @(posedge clk) begin
        if (sram_en) sram_dout <= imem[sram_addr];
    end

    logic [12:0] pin_sync, pin_rise, pin_fall;
    logic [13:0] l0_out, l0_oe;
    logic [5:0]  ext_out;

    mtr_pinfab u_pinfab (
        .clk           (clk),
        .rst_n         (mif.rst_n),
        .uio_in        (8'h00),
        .ext_in        (5'h00),
        .uio_out       (mif.uio_out),
        .uio_oe        (mif.uio_oe),
        .ext_out       (ext_out),
        .pin_sync      (pin_sync),
        .pin_rise      (pin_rise),
        .pin_fall      (pin_fall),
        .l0_out        (l0_out),
        .l0_oe         (l0_oe),
        .l1_out        (14'd0),
        .l1_oe         (14'd0),
        .cfg_od_en     (8'h00),
        .cfg_filt_en   (13'd0),
        .cfg_owner_l1  (14'd0),
        .cfg_bridge_en (1'b0),
        .cfg_bridge_src(4'd0),
        .cfg_bridge_dst(4'd0),
        .cfg_flt_mode  (2'b01),   // Bit-flip fault
        .cfg_flt_pin   (4'd0),    // P0 (UART TX)
        .cfg_flt_dur   (8'd58),   // Strictly inside bit 3 (58 cycles)
        .fault_fire    (mif.fault_fire),
        .fault_active  (mif.fault_active)
    );

    mtr_lane u_lane0 (
        .clk             (clk),
        .rst_n           (mif.rst_n),
        .ctrl_run        (mif.ctrl_run),
        .ctrl_step       (1'b0),
        .ctrl_clear      (1'b0),
        .cfg_entry_pc    (9'd0),
        .halted_by_sys   (mif.halted_by_sys),
        .sram_en         (sram_en),
        .sram_addr       (sram_addr),
        .sram_dout       (sram_dout),
        .pin_sync        (pin_sync),
        .pin_rise        (pin_rise),
        .pin_fall        (pin_fall),
        .lane_out        (l0_out),
        .lane_oe         (l0_oe),
        .cfg_out_base    (4'd0),
        .cfg_out_cnt     (4'd1),
        .cfg_set_base    (4'd0),
        .cfg_set_cnt     (4'd1),
        .cfg_in_base     (4'd0),
        .cfg_ss_base     (4'd0),
        .cfg_ss_cnt      (3'd0),
        .cfg_ss_opt      (1'b0),
        .cfg_out_right   (1'b1),
        .cfg_in_right    (1'b1),
        .cfg_pull_thresh (6'd8),
        .cfg_push_thresh (6'd8),
        .host_tx_wr      (mif.host_tx_wr),
        .host_tx_data    (mif.host_tx_data),
        .tx_fifo_full    (),
        .tx_fifo_empty   (),
        .tx_fifo_level   (),
        .host_rx_rd      (1'b0),
        .host_rx_data    (),
        .rx_fifo_full    (),
        .rx_fifo_empty   (),
        .rx_fifo_level   (),
        .xlane_irq_in    (8'd0),
        .xlane_sync_go   (1'b1),
        .xlane_irq_set_en(),
        .xlane_irq_clr_en(),
        .xlane_irq_idx   (),
        .xlane_sync_req  (),
        .xlane_sync_idx  (),
        .crc_cmd_en      (),
        .crc_cmd_sub     (),
        .crc_feed_data   (),
        .crc_value       (32'd0),
        .crc_ok          (1'b0),
        .txb_req         (),
        .txb_src         (),
        .txb_mods        (),
        .txb_osr_bit     (),
        .txb_ready       (1'b1),
        .rxb_req         (),
        .rxb_mods        (),
        .rxb_valid       (1'b0),
        .rxb_bit         (1'b0),
        .btu_tick        (1'b0),
        .btu_rxerr       (1'b0),
        .btu_eop         (1'b0),
        .btu_ctl_en      (),
        .btu_ctl_act     (),
        .fault_fire      (mif.fault_fire),
        .trace_mark      (),
        .trace_mark_val  (),
        .dbg_pc          (),
        .dbg_x           (),
        .dbg_y           (),
        .dbg_flags       (),
        .dbg_stalled     ()
    );

    // SV Assertion: TC3 reset safety — uio_oe must stay 0 while rst_n is low
    logic prev_rst_n = 1'b1;
    always_ff @(posedge clk) begin
        prev_rst_n <= mif.rst_n;
        if (!mif.rst_n && !prev_rst_n) begin
            assert (mif.uio_oe == 8'h00)
                else $fatal(1, "Reset safety violation: uio_oe=0x%02h while rst_n=0", mif.uio_oe);
        end
    end

    initial begin
        uart_monitor    mon;
        uart_scoreboard sb;
        uart_txn        tr0, tr1;

        mon = new(mif, 60);
        sb  = new();
        $dumpfile("/tmp/mtr_smoke.vcd");
        $dumpvars(0, tb_smoke);

        for (int i = 0; i < 512; i++) imem[i] = 32'hF000_0000;
        $readmemh("firmware/uart_tx_fi.hex", imem);

        mif.rst_n        = 1'b0;
        mif.ctrl_run     = 1'b0;
        mif.host_tx_wr   = 1'b0;
        mif.host_tx_data = 32'd0;

        repeat (4) @(posedge clk);
        mif.rst_n = 1'b1;
        @(posedge clk);

        // Drive two TX words into Lane 0 FIFO
        mif.host_tx_wr = 1'b1; mif.host_tx_data = 32'h0000_00A5; @(posedge clk);
        mif.host_tx_wr = 1'b1; mif.host_tx_data = 32'h0000_005A; @(posedge clk);
        mif.host_tx_wr = 1'b0;

        mif.ctrl_run = 1'b1;

        mon.sample_byte(tr0);
        sb.check(tr0, 8'hA5, 1'b0, "UART_BYTE0_CLEAN");

        mon.sample_byte(tr1);
        sb.check(tr1, 8'h52, 1'b1, "UART_BYTE1_BIT3_FAULT");

        wait (mif.halted_by_sys);
        if (sb.fail_cnt != 0) $fatal(1, "Smoke test failed (%0d errors)", sb.fail_cnt);
        $display("=== SV SMOKE PASS (%0d/%0d) — RTL(.v) + TB(.sv) + FAULT INJECTOR VERIFIED ===",
                 sb.pass_cnt, sb.pass_cnt + sb.fail_cnt);
        $finish;
    end
endmodule
`default_nettype wire

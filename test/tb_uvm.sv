`timescale 1ns/1ps
`default_nettype none

interface tt_uvm_if (input logic clk);
    logic [7:0] ui_in;
    logic [7:0] uo_out;
    logic [7:0] uio_in;
    logic [7:0] uio_out;
    logic [7:0] uio_oe;
    logic       ena;
    logic       rst_n;
    logic       armed;
endinterface

package mtr_uvm_pkg;
    import uvm_pkg::*;
    `include "uvm_macros.svh"

    class mtr_uart_item extends uvm_sequence_item;
        rand logic [7:0] byte0;
        rand logic [7:0] byte1;
        rand bit         inject_fault;

        // Observed fields
        logic [7:0] obs_byte0;
        logic [7:0] obs_byte1;
        bit         frame_ok;

        `uvm_object_utils_begin(mtr_uart_item)
            `uvm_field_int(byte0,        UVM_ALL_ON)
            `uvm_field_int(byte1,        UVM_ALL_ON)
            `uvm_field_int(inject_fault, UVM_ALL_ON)
            `uvm_field_int(obs_byte0,    UVM_ALL_ON)
            `uvm_field_int(obs_byte1,    UVM_ALL_ON)
        `uvm_object_utils_end

        function new(string name = "mtr_uart_item");
            super.new(name);
        endfunction
    endclass

    class mtr_uart_seq extends uvm_sequence #(mtr_uart_item);
        `uvm_object_utils(mtr_uart_seq)
        int unsigned num_runs = 6;

        function new(string name = "mtr_uart_seq");
            super.new(name);
        endfunction

        task body();
            mtr_uart_item req;
            for (int i = 0; i < num_runs; i++) begin
                req = mtr_uart_item::type_id::create($sformatf("req_%0d", i));
                start_item(req);
                if (!req.randomize()) `uvm_fatal("SEQ", "Randomization failed")
                finish_item(req);
            end
        endtask
    endclass

    class mtr_driver extends uvm_driver #(mtr_uart_item);
        `uvm_component_utils(mtr_driver)
        virtual tt_uvm_if vif;
        uvm_analysis_port #(mtr_uart_item) exp_ap;
        logic [31:0] prog_mem [0:511];

        function new(string name, uvm_component parent);
            super.new(name, parent);
            exp_ap = new("exp_ap", this);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db#(virtual tt_uvm_if)::get(this, "", "vif", vif))
                `uvm_fatal("DRV", "vif not found")
            for (int i = 0; i < 512; i++) prog_mem[i] = 32'hF000_0000;
            $readmemh("firmware/uart_tx_fi.hex", prog_mem);
        endfunction

        task automatic spi_xfer(input logic [7:0] tx, output logic [7:0] rx);
            rx = 8'h00;
            for (int b = 7; b >= 0; b--) begin
                vif.ui_in[2] = tx[b];
                repeat (6) @(posedge vif.clk);
                vif.ui_in[1] = 1'b1;
                rx[b] = vif.uo_out[0];
                repeat (6) @(posedge vif.clk);
                vif.ui_in[1] = 1'b0;
            end
        endtask

        task automatic spi_wr32(input logic [15:0] addr, input logic [31:0] data);
            logic [7:0] d;
            vif.ui_in[1] = 1'b0; vif.ui_in[0] = 1'b0;
            repeat (4) @(posedge vif.clk);
            spi_xfer(8'h80, d);
            spi_xfer(addr[15:8], d); spi_xfer(addr[7:0], d);
            spi_xfer(data[31:24], d); spi_xfer(data[23:16], d);
            spi_xfer(data[15:8],  d); spi_xfer(data[7:0],   d);
            repeat (4) @(posedge vif.clk);
            vif.ui_in[0] = 1'b1;
            repeat (4) @(posedge vif.clk);
        endtask

        task run_phase(uvm_phase phase);
            mtr_uart_item req;
            vif.armed = 1'b0; vif.ena = 1'b1; vif.ui_in = 8'h01; vif.uio_in = 8'h00; vif.rst_n = 1'b0;
            repeat (6) @(posedge vif.clk);
            vif.rst_n = 1'b1;
            repeat (4) @(posedge vif.clk);

            // Load firmware once over Mode-0 SPI
            for (int i = 0; i < 22; i++) spi_wr32(16'h4000 + i[15:0], prog_mem[i]);
            spi_wr32(16'h1000, 32'h3000_1010);
            spi_wr32(16'h1001, 32'h0000_0208);

            forever begin
                seq_item_port.get_next_item(req);
                // Halt + clear Lane 0 PC/FIFOs cleanly between randomized transactions
                vif.armed = 1'b0;
                spi_wr32(16'h0001, 32'h0001_0000);
                // Configure fault injector mode: 01 = bit-flip if inject_fault, else 00 = off
                spi_wr32(16'h0004, {9'd0, 8'd58, 4'd0, (req.inject_fault ? 2'b01 : 2'b00), 4'd0, 4'd0, 1'b0});
                spi_wr32(16'h1002, {24'd0, req.byte0});
                spi_wr32(16'h1002, {24'd0, req.byte1});
                exp_ap.write(req);
                vif.armed = 1'b1;
                spi_wr32(16'h0001, 32'h0000_0001); // RUN Lane 0
                repeat (1600) @(posedge vif.clk);   // Wait for 2 UART frames + halt
                seq_item_port.item_done();
            end
        endtask
    endclass

    class mtr_monitor extends uvm_monitor;
        `uvm_component_utils(mtr_monitor)
        virtual tt_uvm_if vif;
        uvm_analysis_port #(mtr_uart_item) obs_ap;

        function new(string name, uvm_component parent);
            super.new(name, parent);
            obs_ap = new("obs_ap", this);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db#(virtual tt_uvm_if)::get(this, "", "vif", vif))
                `uvm_fatal("MON", "vif not found")
        endfunction

        task automatic sample_byte(output logic [7:0] data, output bit ok);
            ok = 1'b1;
            @(negedge vif.uio_out[0]);
            repeat (30) @(posedge vif.clk);
            if (vif.uio_out[0] !== 1'b0) ok = 1'b0;
            for (int b = 0; b < 8; b++) begin
                repeat (60) @(posedge vif.clk);
                data[b] = vif.uio_out[0];
            end
            repeat (60) @(posedge vif.clk);
            if (vif.uio_out[0] !== 1'b1) ok = 1'b0;
        endtask

        task run_phase(uvm_phase phase);
            mtr_uart_item tr;
            bit ok0, ok1;
            @(posedge vif.rst_n);
            forever begin
                wait (vif.armed === 1'b1 && vif.uio_out[0] === 1'b1);
                tr = mtr_uart_item::type_id::create("obs");
                sample_byte(tr.obs_byte0, ok0);
                sample_byte(tr.obs_byte1, ok1);
                tr.frame_ok = ok0 && ok1;
                obs_ap.write(tr);
                wait (vif.armed === 1'b0);
            end
        endtask
    endclass

    `uvm_analysis_imp_decl(_exp)
    `uvm_analysis_imp_decl(_obs)

    class mtr_scoreboard extends uvm_scoreboard;
        `uvm_component_utils(mtr_scoreboard)
        uvm_analysis_imp_exp #(mtr_uart_item, mtr_scoreboard) exp_imp;
        uvm_analysis_imp_obs #(mtr_uart_item, mtr_scoreboard) obs_imp;
        mtr_uart_item exp_q[$];
        int unsigned pass_cnt = 0;
        int unsigned fail_cnt = 0;

        function new(string name, uvm_component parent);
            super.new(name, parent);
            exp_imp = new("exp_imp", this);
            obs_imp = new("obs_imp", this);
        endfunction

        function void write_exp(mtr_uart_item tr);
            mtr_uart_item c = new();
            c.byte0 = tr.byte0; c.byte1 = tr.byte1; c.inject_fault = tr.inject_fault;
            exp_q.push_back(c);
        endfunction

        function void write_obs(mtr_uart_item obs);
            mtr_uart_item exp;
            logic [7:0] exp_b1;
            if (exp_q.size() == 0) begin
                `uvm_error("SB", "Unexpected observed UART pair")
                fail_cnt++;
                return;
            end
            exp    = exp_q.pop_front();
            exp_b1 = exp.inject_fault ? (exp.byte1 ^ 8'h08) : exp.byte1;
            if (!obs.frame_ok || obs.obs_byte0 !== exp.byte0 || obs.obs_byte1 !== exp_b1) begin
                `uvm_error("SB", $sformatf("MISMATCH: exp=(0x%02h,0x%02h fi=%0b) obs=(0x%02h,0x%02h ok=%0b)",
                           exp.byte0, exp_b1, exp.inject_fault, obs.obs_byte0, obs.obs_byte1, obs.frame_ok))
                fail_cnt++;
            end else begin
                `uvm_info("SB", $sformatf("PASS #%0d: b0=0x%02h b1=0x%02h (fi=%0b)",
                          pass_cnt + 1, obs.obs_byte0, obs.obs_byte1, exp.inject_fault), UVM_LOW)
                pass_cnt++;
            end
        endfunction

        function void report_phase(uvm_phase phase);
            if (fail_cnt != 0 || pass_cnt == 0 || exp_q.size() != 0)
                `uvm_fatal("SB", $sformatf("UVM SCOREBOARD FAILED: pass=%0d fail=%0d pending=%0d",
                           pass_cnt, fail_cnt, exp_q.size()))
            `uvm_info("SB", $sformatf("=== UVM SCOREBOARD PASSED (%0d/%0d RANDOMIZED TRANSACTIONS) ===",
                      pass_cnt, pass_cnt), UVM_NONE)
        endfunction
    endclass

    class mtr_env extends uvm_env;
        `uvm_component_utils(mtr_env)
        uvm_sequencer #(mtr_uart_item) sqr;
        mtr_driver                     drv;
        mtr_monitor                    mon;
        mtr_scoreboard                 sb;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            sqr = uvm_sequencer#(mtr_uart_item)::type_id::create("sqr", this);
            drv = mtr_driver::type_id::create("drv", this);
            mon = mtr_monitor::type_id::create("mon", this);
            sb  = mtr_scoreboard::type_id::create("sb", this);
        endfunction

        function void connect_phase(uvm_phase phase);
            drv.seq_item_port.connect(sqr.seq_item_export);
            drv.exp_ap.connect(sb.exp_imp);
            mon.obs_ap.connect(sb.obs_imp);
        endfunction
    endclass

    class mtr_smoke_uvm_test extends uvm_test;
        `uvm_component_utils(mtr_smoke_uvm_test)
        mtr_env env;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            env = mtr_env::type_id::create("env", this);
        endfunction

        task run_phase(uvm_phase phase);
            mtr_uart_seq seq = mtr_uart_seq::type_id::create("seq");
            phase.raise_objection(this);
            seq.start(env.sqr);
            phase.drop_objection(this);
        endtask
    endclass
endpackage

module tb_uvm;
    import uvm_pkg::*;
    import mtr_uvm_pkg::*;

    logic clk = 1'b0;
    always #8.333 clk = ~clk;

    tt_uvm_if uif (.clk(clk));

    tt_um_umeshchess_metronome dut (
        .ui_in  (uif.ui_in),
        .uo_out (uif.uo_out),
        .uio_in (uif.uio_in),
        .uio_out(uif.uio_out),
        .uio_oe (uif.uio_oe),
        .ena    (uif.ena),
        .clk    (clk),
        .rst_n  (uif.rst_n)
    );

    initial begin
        uvm_config_db#(virtual tt_uvm_if)::set(null, "*", "vif", uif);
        run_test("mtr_smoke_uvm_test");
    end
endmodule
`default_nettype wire

`timescale 1ns/1ps
`default_nettype none

interface tt_sr_if (input logic clk);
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
    logic       tie_i2c_02_13;
endinterface

module tb_sigrok_tape;
    logic clk = 1'b0;
    always #8.333 clk = ~clk; // 60.0 MHz

    tt_sr_if tif(clk);

    wire sda_bus = !((tif.uio_oe[0] && !tif.uio_out[0]) || (tif.uio_oe[2] && !tif.uio_out[2]));
    wire scl_bus = !((tif.uio_oe[1] && !tif.uio_out[1]) || (tif.uio_oe[3] && !tif.uio_out[3]));

    always @(*) begin
        for (int g = 0; g < 8; g++) begin
            if (tif.uio_oe[g] && tif.ext_drv_en[g] && (tif.uio_out[g] !== tif.ext_drv_val[g]))
                $fatal(1, "BUS CONTENTION on uio[%0d]!", g);
            if (tif.uio_oe[g])           tif.uio_in[g] = tif.uio_out[g];
            else if (tif.ext_drv_en[g])  tif.uio_in[g] = tif.ext_drv_val[g];
            else if (tif.ext_pull_en[g]) tif.uio_in[g] = 1'b1;
            else                         tif.uio_in[g] = 1'b0;
        end
        if (tif.tie_i2c_02_13) begin
            tif.uio_in[0] = sda_bus; tif.uio_in[2] = sda_bus;
            tif.uio_in[1] = scl_bus; tif.uio_in[3] = scl_bus;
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

    task automatic chip_reset();
        tif.ena           = 1'b1;
        tif.ui_in         = 8'h01;
        tif.ext_pull_en   = 8'h00;
        tif.ext_drv_en    = 8'h00;
        tif.ext_drv_val   = 8'h00;
        tif.tie_i2c_02_13 = 1'b0;
        tif.rst_n         = 1'b0;
        repeat (10) @(posedge clk);
        tif.rst_n         = 1'b1;
        repeat (10) @(posedge clk);
    endtask

    task automatic arm_tape();
        wr32(16'h0010, 32'h0000_0002); // Clear TAPE
        wr32(16'h0010, {19'd0, 9'd500, 2'b00, 1'b0, 1'b1}); // Immediate trig, 500 records
    endtask

    task automatic dump_tape(input string out_path);
        logic [31:0] st, w;
        int cnt, fd;
        wr32(16'h0010, 32'h0000_0000); // Disarm TAPE (keeps wr_ptr intact)
        rd32(16'h0013, st);
        cnt = st[2] ? 512 : int'(st[16:8]);
        fd = $fopen(out_path, "w");
        if (fd == 0) $fatal(1, "Cannot open %s", out_path);
        for (int i = 0; i < cnt; i++) begin
            rd32(16'h8000 + i[15:0], w);
            $fwrite(fd, "%08x\n", w);
        end
        $fclose(fd);
        $display("[TAPE] Dumped %0d records -> %s (wrap=%0b)", cnt, out_path, st[2]);
    endtask

    task automatic wait_halt(input logic [1:0] mask);
        logic [31:0] st;
        do begin
            repeat (100) @(posedge clk);
            rd32(16'h0005, st);
        end while ((st[15:14] & mask) != mask);
    endtask

    // Generic SPI Mode 0..3 verification + TAPE dump
    task automatic run_spi_mode(input int mode, input string fw_hex, input string dump_path);
        logic cpol, cpha;
        logic [31:0] r0;
        cpol = mode[1];
        cpha = mode[0];
        chip_reset();
        tif.ext_pull_en = 8'h04 | (cpol ? 8'h02 : 8'h00); // Idle CS_N=1, SCLK=CPOL
        load_hex(16'h4000, fw_hex);
        wr32(16'h1000, mk_pincfg(4'd0, 4'd1, 4'd0, 4'd3, 4'd3, 4'd1, 3'd1, 1'b0, 1'b0, 1'b0));
        wr32(16'h1001, 32'h0000_0208);
        wr32(16'h1002, 32'hA500_0000);
        arm_tape();
        fork
            begin
                wr32(16'h0001, 32'h1);
                wait_halt(2'b01);
            end
            begin : spi_bfm
                logic [7:0] tx_b, rx_b;
                logic prev_sclk, sclk, sample_edge, shift_edge;
                int bit_i;
                tx_b = 8'h3C;
                rx_b = 8'h00;
                bit_i = 7;
                while (tif.uio_in[2] !== 1'b0) @(posedge clk); // CS_N low
                tif.ext_drv_en[3]  = 1'b1;
                tif.ext_drv_val[3] = cpha ? 1'b0 : tx_b[7];
                prev_sclk = cpol;
                while (tif.uio_in[2] === 1'b0) begin
                    @(posedge clk);
                    sclk = tif.uio_in[1];
                    sample_edge = (cpol ^ cpha) ? (prev_sclk && !sclk) : (!prev_sclk && sclk);
                    shift_edge  = (cpol ^ cpha) ? (!prev_sclk && sclk) : (prev_sclk && !sclk);
                    if (cpha) begin
                        if (shift_edge && bit_i >= 0) tif.ext_drv_val[3] = tx_b[bit_i];
                        if (sample_edge && bit_i >= 0) begin
                            rx_b[bit_i] = tif.uio_in[0];
                            bit_i--;
                        end
                    end else begin
                        if (sample_edge && bit_i >= 0) begin
                            rx_b[bit_i] = tif.uio_in[0];
                            bit_i--;
                        end
                        if (shift_edge && bit_i >= 0) tif.ext_drv_val[3] = tx_b[bit_i];
                    end
                    prev_sclk = sclk;
                end
                tif.ext_drv_en[3] = 1'b0;
                if (rx_b !== 8'hA5) $fatal(1, "SPI Mode %0d slave MOSI fail: got 0x%02h", mode, rx_b);
            end
        join
        rd32(16'h1003, r0);
        if (r0[7:0] !== 8'h3C) $fatal(1, "SPI Mode %0d master MISO fail: got 0x%02h", mode, r0[7:0]);
        $display("[PASS] SPI Mode %0d (CPOL=%0b CPHA=%0b): MOSI=0xA5 MISO=0x%02h", mode, cpol, cpha, r0[7:0]);
        dump_tape(dump_path);
    endtask

    initial begin
        // 1. UART 1 Mbps (0xA5, 0x5A)
        chip_reset();
        load_hex(16'h4000, "firmware/uart_tx_fi.hex");
        wr32(16'h1000, 32'h3000_1010);
        wr32(16'h1001, 32'h0000_0208);
        wr32(16'h0004, 32'h0000_0000);
        wr32(16'h1002, 32'h0000_00A5);
        wr32(16'h1002, 32'h0000_005A);
        arm_tape();
        wr32(16'h0001, 32'h1);
        wait_halt(2'b01);
        dump_tape("/tmp/tape_dumps/uart.hex");

        // 2..5. SPI Modes 0, 1, 2, 3
        run_spi_mode(0, "firmware/spi_master.hex",    "/tmp/tape_dumps/spi_m0.hex");
        run_spi_mode(1, "firmware/spi_master_m1.hex", "/tmp/tape_dumps/spi_m1.hex");
        run_spi_mode(2, "firmware/spi_master_m2.hex", "/tmp/tape_dumps/spi_m2.hex");
        run_spi_mode(3, "firmware/spi_master_m3.hex", "/tmp/tape_dumps/spi_m3.hex");

        // 6. Open-Drain I2C Master <-> I2C Target (0xA6 + ACK)
        chip_reset();
        tif.tie_i2c_02_13 = 1'b1;
        wr32(16'h0002, 32'h0000_000F);
        wr32(16'h0003, 32'h0000_000C);
        load_hex(16'h4000, "firmware/i2c_master.hex");
        load_hex(16'h5000, "firmware/i2c_target.hex");
        wr32(16'h1000, mk_pincfg(4'd0, 4'd1, 4'd0, 4'd2, 4'd0, 4'd1, 3'd1, 1'b0, 1'b0, 1'b0));
        wr32(16'h1100, mk_pincfg(4'd2, 4'd1, 4'd2, 4'd2, 4'd2, 4'd0, 3'd0, 1'b0, 1'b0, 1'b0));
        wr32(16'h1001, 32'h0000_0048);
        wr32(16'h1101, 32'h0000_0208);
        wr32(16'h1002, 32'hA600_0000);
        arm_tape();
        wr32(16'h0001, 32'h3);
        wait_halt(2'b11);
        dump_tape("/tmp/tape_dumps/i2c.hex");

        // 7. CAN 2.0A 1 Mbps (ID=0x123, DLC=2, DATA=0xA5 0x00, CRC15=0x2DA2)
        chip_reset();
        tif.ext_pull_en = 8'h01; // CAN bus idle recessive (1)
        load_hex(16'h4000, "firmware/can_tx.hex");
        load_hex(16'h5000, "firmware/can_rx.hex");
        wr32(16'h1000, mk_pincfg(4'd0, 4'd1, 4'd0, 4'd1, 4'd0, 4'd0, 3'd0, 1'b0, 1'b0, 1'b0));
        wr32(16'h1100, mk_pincfg(4'd4, 4'd1, 4'd4, 4'd1, 4'd0, 4'd0, 3'd0, 1'b0, 1'b0, 1'b0));
        wr32(16'h1001, 32'h0000_0820); wr32(16'h1101, 32'h0000_0820);
        wr32(16'h1007, 32'h3000_003C); wr32(16'h1107, 32'h3000_003C);
        wr32(16'h1008, {13'd0, 16'd30, 3'd5}); wr32(16'h1108, {13'd0, 16'd30, 3'd5});
        wr32(16'h1009, 32'h8B32_0000); wr32(16'h1109, 32'h8B32_0000);
        wr32(16'h100A, 32'h0); wr32(16'h110A, 32'h0);
        wr32(16'h100B, 32'h0); wr32(16'h110B, 32'h0);
        wr32(16'h100C, 32'h0); wr32(16'h110C, 32'h0);
        wr32(16'h100D, 32'hF); wr32(16'h110D, 32'hF);
        wr32(16'h1002, 32'h1230_4000);
        wr32(16'h1002, 32'hA500_0000);
        arm_tape();
        wr32(16'h0001, 32'h3);
        wait_halt(2'b11);
        dump_tape("/tmp/tape_dumps/can.hex");

        // 8. Low-Speed USB 1.5 Mbps (NRZI + 6-bit stuffing + CRC-16 + SE0 EOP)
        chip_reset();
        tif.ext_pull_en = 8'h02; // USB LS idle J (D+=0, D-=1)
        load_hex(16'h4000, "firmware/usb_ls_tx.hex");
        load_hex(16'h5000, "firmware/usb_ls_rx.hex");
        wr32(16'h1000, mk_pincfg(4'd0, 4'd2, 4'd0, 4'd2, 4'd0, 4'd0, 3'd0, 1'b0, 1'b1, 1'b1));
        wr32(16'h1100, mk_pincfg(4'd4, 4'd1, 4'd4, 4'd1, 4'd0, 4'd0, 3'd0, 1'b0, 1'b1, 1'b1));
        wr32(16'h1001, 32'h0000_0208); wr32(16'h1101, 32'h0000_0208);
        wr32(16'h1007, {2'd0, 1'b0, 1'b1, 1'b1, 1'b1, 2'b01, 8'd0, 16'd40});
        wr32(16'h1107, {2'd0, 1'b0, 1'b1, 1'b1, 1'b1, 2'b01, 8'd0, 16'd40});
        wr32(16'h1008, {13'd0, 16'd20, 3'd6}); wr32(16'h1108, {13'd0, 16'd20, 3'd6});
        wr32(16'h1009, 32'h0000_A001); wr32(16'h1109, 32'h0000_A001);
        wr32(16'h100A, 32'h0000_FFFF); wr32(16'h110A, 32'h0000_FFFF);
        wr32(16'h100B, 32'h0000_FFFF); wr32(16'h110B, 32'h0000_FFFF);
        wr32(16'h100C, 32'h0000_B001); wr32(16'h110C, 32'h0000_B001);
        wr32(16'h100D, 32'h0000_0050); wr32(16'h110D, 32'h0000_0050);
        wr32(16'h1002, 32'h3CA5_FFFF);
        arm_tape();
        wr32(16'h0001, 32'h3);
        wait_halt(2'b11);
        dump_tape("/tmp/tape_dumps/usb_ls.hex");

        // 9. Dallas 1-Wire (Reset + Presence + TX 0xCC + RX 0x5A)
        chip_reset();
        tif.ext_pull_en = 8'h01;
        wr32(16'h0002, 32'h0000_0001);
        load_hex(16'h4000, "firmware/onewire_master.hex");
        wr32(16'h1000, 32'h3000_1010);
        wr32(16'h1001, 32'h0000_0208);
        wr32(16'h1002, 32'h0000_00CC);
        arm_tape();
        fork
            begin : ow_bfm
                logic [7:0] tx_resp;
                tx_resp = 8'h5A;
                while (tif.uio_in[0] == 1'b1) @(posedge clk);
                while (tif.uio_in[0] == 1'b0) @(posedge clk);
                repeat (1800) @(posedge clk);
                tif.ext_drv_en[0] = 1'b1; tif.ext_drv_val[0] = 1'b0;
                repeat (7200) @(posedge clk);
                tif.ext_drv_en[0] = 1'b0;
                @(posedge clk);
                for (int b = 0; b < 8; b++) begin
                    while (tif.uio_in[0] == 1'b1) @(posedge clk);
                    repeat (1800) @(posedge clk);
                    while (tif.uio_in[0] == 1'b0) @(posedge clk);
                end
                for (int b = 0; b < 8; b++) begin
                    while (tif.uio_in[0] == 1'b1) @(posedge clk);
                    if (!tx_resp[b]) begin
                        repeat (240) @(posedge clk);
                        tif.ext_drv_en[0] = 1'b1; tif.ext_drv_val[0] = 1'b0;
                        repeat (1600) @(posedge clk);
                        tif.ext_drv_en[0] = 1'b0;
                        @(posedge clk);
                    end else begin
                        while (tif.uio_in[0] == 1'b0) @(posedge clk);
                    end
                    repeat (600) @(posedge clk);
                end
            end
            begin
                wr32(16'h0001, 32'h1);
                wait_halt(2'b01);
            end
        join
        dump_tape("/tmp/tape_dumps/onewire.hex");

        // 10. PS/2 Bidirectional (Host TX 0xED + Device RX 0xFA)
        chip_reset();
        tif.ext_pull_en = 8'h03;
        wr32(16'h0002, 32'h0000_0003);
        load_hex(16'h4000, "firmware/ps2_bidir.hex");
        wr32(16'h1000, 32'h3000_2010);
        wr32(16'h1001, 32'h0000_02C9);
        wr32(16'h1002, 32'h0000_01ED);
        arm_tape();
        fork
            begin : ps2_bfm
                logic [10:0] dev_frame;
                while (tif.uio_in[1] == 1'b1) @(posedge clk);
                while (tif.uio_in[1] == 1'b0) @(posedge clk);
                repeat (600) @(posedge clk);
                for (int i = 0; i < 10; i++) begin
                    tif.ext_drv_en[1] = 1'b1; tif.ext_drv_val[1] = 1'b0;
                    repeat (1200) @(posedge clk);
                    tif.ext_drv_en[1] = 1'b0;
                    repeat (1200) @(posedge clk);
                end
                tif.ext_drv_en[0] = 1'b1; tif.ext_drv_val[0] = 1'b0;
                repeat (300) @(posedge clk);
                tif.ext_drv_en[1] = 1'b1; tif.ext_drv_val[1] = 1'b0;
                repeat (1200) @(posedge clk);
                tif.ext_drv_en[1] = 1'b0;
                repeat (600) @(posedge clk);
                tif.ext_drv_en[0] = 1'b0;
                repeat (1500) @(posedge clk);
                dev_frame = {1'b1, 1'b1, 8'hFA, 1'b0};
                for (int i = 0; i < 11; i++) begin
                    tif.ext_drv_en[0]  = !dev_frame[i];
                    tif.ext_drv_val[0] = 1'b0;
                    repeat (600) @(posedge clk);
                    tif.ext_drv_en[1] = 1'b1; tif.ext_drv_val[1] = 1'b0;
                    repeat (1200) @(posedge clk);
                    tif.ext_drv_en[1] = 1'b0;
                    repeat (600) @(posedge clk);
                end
                tif.ext_drv_en[0] = 1'b0;
            end
            begin
                wr32(16'h0001, 32'h1);
                wait_halt(2'b01);
            end
        join
        dump_tape("/tmp/tape_dumps/ps2.hex");

        // 11. JTAG TAP (IR=0x5, DR=0xA55A1234 / IDCODE=0x14D54001)
        chip_reset();
        load_hex(16'h4000, "firmware/jtag_master.hex");
        wr32(16'h1000, 32'h3123_3010);
        wr32(16'h1001, 32'h0000_0820);
        wr32(16'h1002, 32'hA55A_1234);
        wr32(16'h1002, 32'h0000_0005);
        arm_tape();
        fork
            begin : jtag_bfm
                typedef enum logic [3:0] {
                    TLR, RTI, SEL_DR, CAP_DR, SHF_DR, EX1_DR, PAU_DR, EX2_DR, UPD_DR,
                    SEL_IR, CAP_IR, SHF_IR, EX1_IR, PAU_IR, EX2_IR, UPD_IR
                } tap_e;
                tap_e st;
                logic [31:0] dr_shf;
                logic [3:0]  ir_shf;
                logic prev_tck, tms, tdi;
                bit saw_dr, saw_ir;
                st = TLR; prev_tck = 0; saw_dr = 0; saw_ir = 0;
                tif.ext_drv_en[3] = 1'b1; tif.ext_drv_val[3] = 1'b0;
                while (!(saw_dr && saw_ir && st == RTI)) begin
                    @(posedge clk);
                    if (!prev_tck && tif.uio_in[2]) begin
                        tms = tif.uio_in[1]; tdi = tif.uio_in[0];
                        case (st)
                            TLR:    st = tms ? TLR    : RTI;
                            RTI:    st = tms ? SEL_DR : RTI;
                            SEL_DR: st = tms ? SEL_IR : CAP_DR;
                            CAP_DR: begin dr_shf = 32'h14D5_4001; st = tms ? EX1_DR : SHF_DR; end
                            SHF_DR: begin dr_shf = {tdi, dr_shf[31:1]}; st = tms ? EX1_DR : SHF_DR; end
                            EX1_DR: st = tms ? UPD_DR : PAU_DR;
                            UPD_DR: begin saw_dr = 1; st = tms ? SEL_DR : RTI; end
                            SEL_IR: st = tms ? TLR    : CAP_IR;
                            CAP_IR: begin ir_shf = 4'b1001; st = tms ? EX1_IR : SHF_IR; end
                            SHF_IR: begin ir_shf = {tdi, ir_shf[3:1]}; st = tms ? EX1_IR : SHF_IR; end
                            EX1_IR: st = tms ? UPD_IR : PAU_IR;
                            UPD_IR: begin saw_ir = 1; st = tms ? SEL_DR : RTI; end
                            default: st = TLR;
                        endcase
                    end else if (prev_tck && !tif.uio_in[2]) begin
                        if (st == SHF_DR)      tif.ext_drv_val[3] = dr_shf[0];
                        else if (st == SHF_IR) tif.ext_drv_val[3] = ir_shf[0];
                        else                   tif.ext_drv_val[3] = 1'b0;
                    end
                    prev_tck = tif.uio_in[2];
                end
                tif.ext_drv_en[3] = 1'b0;
            end
            begin
                wr32(16'h0001, 32'h1);
                wait_halt(2'b01);
            end
        join
        dump_tape("/tmp/tape_dumps/jtag.hex");

        // 12. ARM SWD Master (DPIDR Read 0xA5 -> ACK OK -> 0x2BA01477)
        chip_reset();
        tif.ext_pull_en = 8'h01; // SWDIO pull-up
        load_hex(16'h4000, "firmware/swd_master.hex");
        wr32(16'h1000, mk_pincfg(4'd0, 4'd1, 4'd0, 4'd2, 4'd0, 4'd1, 3'd1, 1'b0, 1'b1, 1'b1));
        wr32(16'h1001, 32'h0000_0820);
        wr32(16'h1002, 32'h0000_00A5);
        arm_tape();
        fork
            begin : swd_bfm
                logic [2:0] ack_b;
                logic [31:0] rdata;
                logic par;
                ack_b = 3'b001; rdata = 32'h2BA0_1477; par = ^rdata;
                for (int b = 0; b < 8; b++) @(posedge tif.uio_out[1]);
                @(posedge tif.uio_out[1]);
                @(negedge tif.uio_out[1]);
                tif.ext_drv_en[0] = 1'b1;
                for (int b = 0; b < 3; b++) begin
                    tif.ext_drv_val[0] = ack_b[b]; @(negedge tif.uio_out[1]);
                end
                for (int b = 0; b < 32; b++) begin
                    tif.ext_drv_val[0] = rdata[b]; @(negedge tif.uio_out[1]);
                end
                tif.ext_drv_val[0] = par; @(negedge tif.uio_out[1]);
                tif.ext_drv_en[0] = 1'b0;
            end
            begin
                wr32(16'h0001, 32'h1);
                wait_halt(2'b01);
            end
        join
        dump_tape("/tmp/tape_dumps/swd.hex");

        $finish;
    end
endmodule
`default_nettype wire

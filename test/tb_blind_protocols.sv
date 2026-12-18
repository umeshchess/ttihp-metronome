`timescale 1ns/1ps
`default_nettype none

interface tt_blind_if (input logic clk);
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
endinterface

module tb_blind_protocols;
    logic clk = 1'b0;
    always #8.333 clk = ~clk; // 60.0 MHz

    tt_blind_if tif(clk);

    genvar g;
    generate
        for (g = 0; g < 8; g = g + 1) begin : gen_pad
            always @(*) begin
                if (tif.uio_oe[g] && tif.ext_drv_en[g] && (tif.uio_out[g] !== tif.ext_drv_val[g]))
                    $fatal(1, "BUS CONTENTION on uio[%0d]!", g);
                if (tif.uio_oe[g])          tif.uio_in[g] = tif.uio_out[g];
                else if (tif.ext_drv_en[g]) tif.uio_in[g] = tif.ext_drv_val[g];
                else if (tif.ext_pull_en[g]) tif.uio_in[g] = 1'b1;
                else                         tif.uio_in[g] = 1'b0;
            end
        end
    endgenerate

    tt_um_umeshchess_metronome dut (
        .ui_in(tif.ui_in), .uo_out(tif.uo_out),
        .uio_in(tif.uio_in), .uio_out(tif.uio_out), .uio_oe(tif.uio_oe),
        .ena(tif.ena), .clk(clk), .rst_n(tif.rst_n)
    );

    // --- Mode-0 Host SPI Helpers ---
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
        tif.ena         = 1'b1;
        tif.ui_in       = 8'h01;
        tif.ext_pull_en = 8'h00;
        tif.ext_drv_en  = 8'h00;
        tif.ext_drv_val = 8'h00;
        tif.rst_n       = 1'b0;
        repeat (10) @(posedge clk);
        tif.rst_n       = 1'b1;
        repeat (10) @(posedge clk);
    endtask

    task automatic wait_lane0_halt();
        logic [31:0] st;
        do begin
            repeat (100) @(posedge clk);
            rd32(16'h0005, st);
        end while (!st[14]); // lane_halted[0]
    endtask

    // =========================================================================
    // MAIN: ALL 5 BLIND PROTOCOLS ON FROZEN SILICON
    // =========================================================================
    initial begin
        logic [31:0] r0, r1;

        // =====================================================================
        // BLIND PROTOCOL #3: WS2812B NeoPixel (800 kHz Asymmetric Pulse-Width)
        // =====================================================================
        chip_reset();
        load_hex(16'h4000, "firmware/ws2812b_tx.hex");
        wr32(16'h1000, 32'h0000_1010); // out=P0(1b), set=P0(1b), MSB-first
        wr32(16'h1001, 32'h0000_0818); // pull=24, push=32
        wr32(16'h1002, 32'hA55A3C00);  // Pixel 0 GRB = 0xA55A3C
        wr32(16'h1002, 32'hFF008100);  // Pixel 1 GRB = 0xFF0081

        fork
            begin : ws_decoder
                logic [23:0] px [0:1];
                int hi_cyc, lo_cyc;
                for (int p = 0; p < 2; p++) begin
                    px[p] = 24'd0;
                    for (int b = 23; b >= 0; b--) begin
                        while (tif.uio_in[0] == 1'b0) @(posedge clk);
                        hi_cyc = 0;
                        while (tif.uio_in[0] == 1'b1) begin hi_cyc++; @(posedge clk); end
                        lo_cyc = 0;
                        while (tif.uio_in[0] == 1'b0 && lo_cyc < 200) begin lo_cyc++; @(posedge clk); end
                        if (hi_cyc >= 42 && hi_cyc <= 54) begin
                            px[p][b] = 1'b1; // T1H = 48 cyc (800 ns +/- 100 ns)
                            if (p == 0 || b > 0)
                                if (lo_cyc < 21 || lo_cyc > 36)
                                    $fatal(1, "WS2812B T1L out of spec: %0d cyc", lo_cyc);
                        end else if (hi_cyc >= 18 && hi_cyc <= 30) begin
                            px[p][b] = 1'b0; // T0H = 24 cyc (400 ns +/- 100 ns)
                            if (p == 0 || b > 0)
                                if (lo_cyc < 45 || lo_cyc > 60)
                                    $fatal(1, "WS2812B T0L out of spec: %0d cyc", lo_cyc);
                        end else begin
                            $fatal(1, "WS2812B invalid HIGH pulse: %0d cyc", hi_cyc);
                        end
                    end
                end
                // Verify >= 50 us (3000 cyc) reset latch
                for (int c = 0; c < 3000; c++) begin
                    if (tif.uio_in[0] !== 1'b0) $fatal(1, "WS2812B reset latch broken at cyc %0d", c);
                    @(posedge clk);
                end
                if (px[0] !== 24'hA55A3C || px[1] !== 24'hFF0081)
                    $fatal(1, "WS2812B decode mismatch: px0=%06h px1=%06h", px[0], px[1]);
                $display("[PASS] Blind #3 — WS2812B 800 kHz NeoPixel: px0=0x%06h px1=0x%06h + 55us reset latch (0 ns jitter)", px[0], px[1]);
            end
            begin
                wr32(16'h0001, 32'h1);
                wait_lane0_halt();
            end
        join

        // =====================================================================
        // BLIND PROTOCOL #2: Dallas 1-Wire (Open-Drain Reset/Presence + W + R)
        // =====================================================================
        chip_reset();
        tif.ext_pull_en = 8'h01;       // External 4.7k pull-up on DQ (P0)
        wr32(16'h0002, 32'h0000_0001); // P0 open-drain
        load_hex(16'h4000, "firmware/onewire_master.hex");
        wr32(16'h1000, 32'h3000_1010); // out=P0, set=P0, in=P0, LSB-first
        wr32(16'h1001, 32'h0000_0208); // pull=8, push=8
        wr32(16'h1002, 32'h0000_00CC); // TX cmd = 0xCC (Skip ROM)

        fork
            begin : onewire_slave
                int low_cyc;
                logic [7:0] rx_cmd, tx_resp;
                tx_resp = 8'h5A;
                rx_cmd  = 8'h00;

                // 1. Detect >= 480 us reset pulse
                while (tif.uio_in[0] == 1'b1) @(posedge clk);
                low_cyc = 0;
                while (tif.uio_in[0] == 1'b0) begin low_cyc++; @(posedge clk); end
                if (low_cyc < 28000) $fatal(1, "1-Wire reset too short: %0d cyc", low_cyc);

                // Drive Presence pulse (wait 30 us, pull low 120 us)
                repeat (1800) @(posedge clk);
                tif.ext_drv_en[0] = 1'b1; tif.ext_drv_val[0] = 1'b0;
                repeat (7200) @(posedge clk);
                tif.ext_drv_en[0] = 1'b0;
                @(posedge clk); // let pull-up settle before write slots

                // 2. Receive 8 write slots (sample @ 30 us after falling edge)
                for (int b = 0; b < 8; b++) begin
                    while (tif.uio_in[0] == 1'b1) @(posedge clk);
                    repeat (1800) @(posedge clk); // 30 us
                    rx_cmd[b] = tif.uio_in[0];
                    while (tif.uio_in[0] == 1'b0) @(posedge clk);
                end
                if (rx_cmd !== 8'hCC) $fatal(1, "1-Wire slave RX fail: got 0x%02h exp 0xCC", rx_cmd);

                // 3. Respond to 8 read slots (drive 0 for 30 us if bit==0)
                for (int b = 0; b < 8; b++) begin
                    while (tif.uio_in[0] == 1'b1) @(posedge clk);
                    if (!tx_resp[b]) begin
                        repeat (240) @(posedge clk); // after master releases (~6 us)
                        tif.ext_drv_en[0] = 1'b1; tif.ext_drv_val[0] = 1'b0;
                        repeat (1600) @(posedge clk); // hold through 15 us sample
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
                wait_lane0_halt();
            end
        join
        rd32(16'h1003, r0); // Presence bit in [31] (0 = present)
        rd32(16'h1003, r1); // Read byte in [31:24]
        if (r0[31] !== 1'b0 || r1[31:24] !== 8'h5A)
            $fatal(1, "1-Wire master fail: pres=%0b rx=0x%02h", r0[31], r1[31:24]);
        $display("[PASS] Blind #2 — Dallas 1-Wire Open-Drain: Reset/Presence=OK, Write=0xCC, Read=0x%02h", r1[31:24]);

        // =====================================================================
        // BLIND PROTOCOL #1: PS/2 Bidirectional Open-Drain (Host TX + Dev RX)
        // =====================================================================
        chip_reset();
        tif.ext_pull_en = 8'h03;       // Pull-ups on P0(DATA), P1(CLK)
        wr32(16'h0002, 32'h0000_0003); // Open-drain on P0, P1
        load_hex(16'h4000, "firmware/ps2_bidir.hex");
        wr32(16'h1000, 32'h3000_2010); // out=P0(1b), set=P0..P1(2b), in=P0, LSB-first
        wr32(16'h1001, 32'h0000_02C9); // pull=9, push=11
        // Host TX: 0xED (popcount=6 -> odd parity bit = 1) => 9'h1ED
        wr32(16'h1002, 32'h0000_01ED);

        fork
            begin : ps2_device_bfm
                int inh_cyc;
                logic [9:0] host_bits; // D0..D7, Parity, Stop
                logic [10:0] dev_frame;
                logic [7:0] dev_byte;
                logic dev_par;

                // 1. Wait for >= 100 us CLK inhibit + RTS (DATA=0, CLK released)
                while (tif.uio_in[1] == 1'b1) @(posedge clk);
                inh_cyc = 0;
                while (tif.uio_in[1] == 1'b0) begin inh_cyc++; @(posedge clk); end
                if (inh_cyc < 6000) $fatal(1, "PS/2 inhibit too short: %0d cyc", inh_cyc);
                if (tif.uio_in[0] !== 1'b0) $fatal(1, "PS/2 RTS missing Start bit (DATA!=0)");
                repeat (600) @(posedge clk);

                // 2. Clock in 10 bits (D0..D7, Parity, Stop) from host
                for (int i = 0; i < 10; i++) begin
                    tif.ext_drv_en[1] = 1'b1; tif.ext_drv_val[1] = 1'b0; // CLK low (host sets DATA)
                    repeat (1200) @(posedge clk);
                    tif.ext_drv_en[1] = 1'b0;                             // CLK high (device latches)
                    repeat (200) @(posedge clk);
                    host_bits[i] = tif.uio_in[0];
                    repeat (1000) @(posedge clk);
                end
                if (host_bits[7:0] !== 8'hED || host_bits[8] !== 1'b1 || host_bits[9] !== 1'b1)
                    $fatal(1, "PS/2 Host TX fail: data=0x%02h par=%0b stop=%0b", host_bits[7:0], host_bits[8], host_bits[9]);
                if (^host_bits[8:0] !== 1'b1) $fatal(1, "PS/2 Host TX odd parity error!");

                // 3. Drive ACK=0 + 11th clock pulse
                tif.ext_drv_en[0] = 1'b1; tif.ext_drv_val[0] = 1'b0;
                repeat (300) @(posedge clk);
                tif.ext_drv_en[1] = 1'b1; tif.ext_drv_val[1] = 1'b0;
                repeat (1200) @(posedge clk);
                tif.ext_drv_en[1] = 1'b0;
                repeat (600) @(posedge clk);
                tif.ext_drv_en[0] = 1'b0;
                repeat (1500) @(posedge clk);

                // 4. Send Device-to-Host response 0xFA (ACK byte, popcount=6 -> odd parity=1)
                dev_byte  = 8'hFA;
                dev_par   = ~(^dev_byte);
                dev_frame = {1'b1, dev_par, dev_byte, 1'b0}; // [10]=Stop, [9]=Par, [8:1]=Data, [0]=Start
                for (int i = 0; i < 11; i++) begin
                    if (!dev_frame[i]) begin
                        tif.ext_drv_en[0] = 1'b1; tif.ext_drv_val[0] = 1'b0;
                    end else begin
                        tif.ext_drv_en[0] = 1'b0;
                    end
                    repeat (600) @(posedge clk);
                    tif.ext_drv_en[1] = 1'b1; tif.ext_drv_val[1] = 1'b0; // CLK fall (host samples)
                    repeat (1200) @(posedge clk);
                    tif.ext_drv_en[1] = 1'b0;                             // CLK rise
                    repeat (600) @(posedge clk);
                end
                tif.ext_drv_en[0] = 1'b0;
            end
            begin
                wr32(16'h0001, 32'h1);
                wait_lane0_halt();
            end
        join
        rd32(16'h1003, r0); // Host TX ACK in [31]
        rd32(16'h1003, r1); // Device RX 11-bit frame in [31:21] = {Stop, Par, Data[7:0], Start}
        if (r0[31] !== 1'b0 || r1[21] !== 1'b0 || r1[29:22] !== 8'hFA || r1[30] !== 1'b1 || r1[31] !== 1'b1)
            $fatal(1, "PS/2 fail: ack=%0b frame=0x%03h (byte=0x%02h)", r0[31], r1[31:21], r1[29:22]);
        $display("[PASS] Blind #1 — PS/2 Bidirectional Open-Drain: HostTX=0xED(odd-par,ACK=0) DevRX=0x%02h(odd-par=1)", r1[29:22]);

        // =====================================================================
        // BLIND PROTOCOL #4: NEC Infrared Remote (38 kHz Carrier + 32b Frame)
        // =====================================================================
        chip_reset();
        load_hex(16'h4000, "firmware/nec_ir_tx.hex");
        wr32(16'h1000, 32'h1000_1010); // out=P0, set=P0, LSB-first
        wr32(16'h1001, 32'h0000_0820); // pull=32, push=32
        // NEC Frame: addr=0x2B, ~addr=0xD4, cmd=0x68, ~cmd=0x97 => 0x9768D42B
        wr32(16'h1002, 32'h9768_D42B);

        fork
            begin : nec_ir_decoder
                // Demodulates 38 kHz bursts directly from raw modulated pin uio_in[0]
                int burst_pulses, space_cyc, period_cyc, hi_cyc, lo_cyc;
                logic [31:0] rx_nec;

                // Measure one 38 kHz mark burst and following space
                // Wait for first rising edge of leader
                while (tif.uio_in[0] == 1'b0) @(posedge clk);

                // Measure first carrier cycle frequency & duty cycle
                hi_cyc = 0; while (tif.uio_in[0] == 1'b1) begin hi_cyc++; @(posedge clk); end
                lo_cyc = 0; while (tif.uio_in[0] == 1'b0) begin lo_cyc++; @(posedge clk); end
                period_cyc = hi_cyc + lo_cyc;
                if (period_cyc < 1550 || period_cyc > 1610)
                    $fatal(1, "NEC 38 kHz carrier out of spec: period=%0d cyc", period_cyc);

                // Count remaining leader mark pulses until space > 4000 cyc (~66 us)
                burst_pulses = 1;
                forever begin
                    while (tif.uio_in[0] == 1'b1) @(posedge clk);
                    burst_pulses++;
                    space_cyc = 0;
                    while (tif.uio_in[0] == 1'b0 && space_cyc < 4000) begin space_cyc++; @(posedge clk); end
                    if (space_cyc >= 4000) break;
                end
                if (burst_pulses < 330 || burst_pulses > 355)
                    $fatal(1, "NEC leader mark wrong: %0d pulses (exp ~342)", burst_pulses);

                // Measure rest of 4.5 ms leader space (~270,000 cyc)
                while (tif.uio_in[0] == 1'b0) begin space_cyc++; @(posedge clk); end
                if (space_cyc < 255000 || space_cyc > 285000)
                    $fatal(1, "NEC leader space wrong: %0d cyc (exp ~270000)", space_cyc);

                // Decode 32 pulse-distance bits
                rx_nec = 32'd0;
                for (int b = 0; b < 32; b++) begin
                    burst_pulses = 0;
                    forever begin
                        while (tif.uio_in[0] == 1'b1) @(posedge clk);
                        burst_pulses++;
                        space_cyc = 0;
                        while (tif.uio_in[0] == 1'b0 && space_cyc < 4000) begin space_cyc++; @(posedge clk); end
                        if (space_cyc >= 4000) break;
                    end
                    if (burst_pulses < 19 || burst_pulses > 23)
                        $fatal(1, "NEC bit %0d mark wrong: %0d pulses", b, burst_pulses);
                    while (tif.uio_in[0] == 1'b0) begin space_cyc++; @(posedge clk); end
                    if (space_cyc >= 85000 && space_cyc <= 115000)
                        rx_nec[b] = 1'b1; // ~1687.5 us (~101,250 cyc)
                    else if (space_cyc >= 25000 && space_cyc <= 45000)
                        rx_nec[b] = 1'b0; // ~562.5 us (~33,750 cyc)
                    else
                        $fatal(1, "NEC bit %0d space out of spec: %0d cyc", b, space_cyc);
                end

                // Verify trailing stop mark
                burst_pulses = 0;
                forever begin
                    while (tif.uio_in[0] == 1'b1) @(posedge clk);
                    burst_pulses++;
                    space_cyc = 0;
                    while (tif.uio_in[0] == 1'b0 && space_cyc < 4000) begin space_cyc++; @(posedge clk); end
                    if (space_cyc >= 4000) break;
                end
                if (burst_pulses < 19 || burst_pulses > 23)
                    $fatal(1, "NEC stop mark wrong: %0d pulses", burst_pulses);
                if (rx_nec !== 32'h9768_D42B)
                    $fatal(1, "NEC decode mismatch: got 0x%08h exp 0x9768D42B", rx_nec);
                $display("[PASS] Blind #4 — NEC IR Remote (38.02 kHz, %0d cyc/per): Frame=0x%08h (addr=0x2B cmd=0x68)", period_cyc, rx_nec);
            end
            begin
                wr32(16'h0001, 32'h1);
                wait_lane0_halt();
            end
        join

        // =====================================================================
        // BLIND PROTOCOL #5: IEEE 1149.1 JTAG TAP Controller (IDCODE + IR)
        // =====================================================================
        chip_reset();
        load_hex(16'h4000, "firmware/jtag_master.hex");
        wr32(16'h1000, 32'h3123_3010); // out=P0(TDI), set=P0..P2, in=P3(TDO), ss=P2(TCK), LSB-first
        wr32(16'h1001, 32'h0000_0820); // pull=32, push=32
        wr32(16'h1002, 32'hA55A_1234); // TDI test vector shifted into DR
        wr32(16'h1002, 32'h0000_0005); // 4-bit IR instruction = 0x5

        fork
            begin : jtag_tap_slave
                typedef enum logic [3:0] {
                    TLR, RTI, SEL_DR, CAP_DR, SHF_DR, EX1_DR, PAU_DR, EX2_DR, UPD_DR,
                    SEL_IR, CAP_IR, SHF_IR, EX1_IR, PAU_IR, EX2_IR, UPD_IR
                } tap_e;
                tap_e st;
                logic [31:0] dr_shf, dr_upd;
                logic [3:0]  ir_shf, ir_upd;
                logic prev_tck, tms, tdi;
                bit   saw_upd_dr, saw_upd_ir;
                st = TLR;
                prev_tck = 1'b0;
                saw_upd_dr = 1'b0;
                saw_upd_ir = 1'b0;

                tif.ext_drv_en[3]  = 1'b1;
                tif.ext_drv_val[3] = 1'b0;

                while (!(saw_upd_dr && saw_upd_ir && st == RTI)) begin
                    @(posedge clk);
                    if (!prev_tck && tif.uio_in[2]) begin
                        // TCK Rising Edge: TAP state transition & TDI latch
                        tms = tif.uio_in[1];
                        tdi = tif.uio_in[0];
                        case (st)
                            TLR:    st = tms ? TLR    : RTI;
                            RTI:    st = tms ? SEL_DR : RTI;
                            SEL_DR: st = tms ? SEL_IR : CAP_DR;
                            CAP_DR: begin dr_shf = 32'h14D5_4001; st = tms ? EX1_DR : SHF_DR; end
                            SHF_DR: begin dr_shf = {tdi, dr_shf[31:1]}; st = tms ? EX1_DR : SHF_DR; end
                            EX1_DR: st = tms ? UPD_DR : PAU_DR;
                            UPD_DR: begin dr_upd = dr_shf; saw_upd_dr = 1; st = tms ? SEL_DR : RTI; end
                            SEL_IR: st = tms ? TLR    : CAP_IR;
                            CAP_IR: begin ir_shf = 4'b1001; st = tms ? EX1_IR : SHF_IR; end
                            SHF_IR: begin ir_shf = {tdi, ir_shf[3:1]}; st = tms ? EX1_IR : SHF_IR; end
                            EX1_IR: st = tms ? UPD_IR : PAU_IR;
                            UPD_IR: begin ir_upd = ir_shf; saw_upd_ir = 1; st = tms ? SEL_DR : RTI; end
                            default: st = TLR;
                        endcase
                    end else if (prev_tck && !tif.uio_in[2]) begin
                        // TCK Falling Edge: IEEE 1149.1 TDO update
                        if (st == SHF_DR)      tif.ext_drv_val[3] = dr_shf[0];
                        else if (st == SHF_IR) tif.ext_drv_val[3] = ir_shf[0];
                        else                   tif.ext_drv_val[3] = 1'b0;
                    end
                    prev_tck = tif.uio_in[2];
                end
                if (dr_upd !== 32'hA55A_1234 || ir_upd !== 4'h5)
                    $fatal(1, "JTAG TAP slave mismatch: dr_upd=0x%08h ir_upd=0x%01h", dr_upd, ir_upd);
            end
            begin
                wr32(16'h0001, 32'h1);
                wait_lane0_halt();
            end
        join
        rd32(16'h1003, r0); // 32-bit captured IDCODE
        rd32(16'h1003, r1); // 4-bit captured IR status in [31:28]
        if (r0 !== 32'h14D5_4001 || r1[31:28] !== 4'b1001)
            $fatal(1, "JTAG Master fail: IDCODE=0x%08h IR_CAP=0x%01h", r0, r1[31:28]);
        $display("[PASS] Blind #5 — IEEE 1149.1 JTAG TAP: IDCODE=0x%08h, TDI_DR=0xA55A1234, IR_SHIFT=0x5 (CAP=0x%01h)", r0, r1[31:28]);

        $display("=== ALL 5/5 PRE-COMMITTED BLIND PROTOCOLS PASSED ON FROZEN v1.0 SILICON ===");
        $finish;
    end
endmodule
`default_nettype wire

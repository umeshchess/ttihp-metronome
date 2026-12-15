`default_nettype none

module tt_um_umeshchess_metronome (
    input  wire [7:0] ui_in,    // [2:0] SPI CS_n/SCK/MOSI, [7:3] P8..P12 inputs
    output wire [7:0] uo_out,   // [0] SPI MISO, [1] HOST_IRQ, [7:2] P13..P18 outputs
    input  wire [7:0] uio_in,   // P0..P7 bidirectional inputs
    output wire [7:0] uio_out,  // P0..P7 bidirectional outputs
    output wire [7:0] uio_oe,   // P0..P7 output enables (0 on rst_n == 0)
    input  wire       ena,      // Always 1 when selected
    input  wire       clk,      // 60 MHz Tiny Tapeout clock
    input  wire       rst_n     // Active-low reset
);
    // -------------------------------------------------------------------------
    // 1. Host SPI Frontend & Global CSRs
    // -------------------------------------------------------------------------
    wire        bus_wr, bus_rd;
    wire [15:0] bus_addr;
    wire [31:0] bus_wdata;
    wire [31:0] bus_rdata;
    wire        spi_miso;

    reg  [1:0]  cfg_run;
    reg  [1:0]  pulse_step;
    reg  [1:0]  pulse_clear;
    reg  [7:0]  cfg_od_en;
    reg  [12:0] cfg_filt_en;
    reg  [13:0] cfg_owner_l1;
    reg         cfg_bridge_en;
    reg  [3:0]  cfg_bridge_src;
    reg  [3:0]  cfg_bridge_dst;
    reg  [1:0]  cfg_flt_mode;
    reg  [3:0]  cfg_flt_pin;
    reg  [7:0]  cfg_flt_dur;
    reg         host_fault_fire;
    reg  [7:0]  xlane_irq;
    reg  [31:0] cycle_cnt;

    // Per-lane CSRs (0 = Lane 0, 1 = Lane 1)
    reg  [29:0] l0_pincfg, l1_pincfg;
    reg  [20:0] l0_shfcfg, l1_shfcfg;

    wire [1:0]  lane_halted;
    wire [1:0]  lane_stalled;
    wire        fault_active;

    wire [7:0] status_byte = {
        lane_halted[1], lane_halted[0],
        lane_stalled[1], lane_stalled[0],
        fault_active, (xlane_irq != 8'd0),
        cfg_run[1], cfg_run[0]
    };

    mtr_host_spi u_host (
        .clk        (clk),
        .rst_n      (rst_n),
        .spi_cs_n   (ui_in[0]),
        .spi_sck    (ui_in[1]),
        .spi_mosi   (ui_in[2]),
        .spi_miso   (spi_miso),
        .status_byte(status_byte),
        .bus_wr     (bus_wr),
        .bus_rd     (bus_rd),
        .bus_addr   (bus_addr),
        .bus_wdata  (bus_wdata),
        .bus_rdata  (bus_rdata)
    );

    // -------------------------------------------------------------------------
    // 2. Pin Fabric + Inline Silicon Fault Injector
    // -------------------------------------------------------------------------
    wire [12:0] pin_sync, pin_rise, pin_fall;
    wire [13:0] l0_out, l0_oe, l1_out, l1_oe;
    wire [5:0]  ext_out;
    wire        l0_fault_fire, l1_fault_fire;

    mtr_pinfab u_pinfab (
        .clk           (clk),
        .rst_n         (rst_n),
        .uio_in        (uio_in),
        .ext_in        (ui_in[7:3]),
        .uio_out       (uio_out),
        .uio_oe        (uio_oe),
        .ext_out       (ext_out),
        .pin_sync      (pin_sync),
        .pin_rise      (pin_rise),
        .pin_fall      (pin_fall),
        .l0_out        (l0_out),
        .l0_oe         (l0_oe),
        .l1_out        (l1_out),
        .l1_oe         (l1_oe),
        .cfg_od_en     (cfg_od_en),
        .cfg_filt_en   (cfg_filt_en),
        .cfg_owner_l1  (cfg_owner_l1),
        .cfg_bridge_en (cfg_bridge_en),
        .cfg_bridge_src(cfg_bridge_src),
        .cfg_bridge_dst(cfg_bridge_dst),
        .cfg_flt_mode  (cfg_flt_mode),
        .cfg_flt_pin   (cfg_flt_pin),
        .cfg_flt_dur   (cfg_flt_dur),
        .fault_fire    (l0_fault_fire | l1_fault_fire | host_fault_fire),
        .fault_active  (fault_active)
    );

    assign uo_out = {ext_out, (xlane_irq != 8'd0), spi_miso};

    // -------------------------------------------------------------------------
    // 3. Two Lockstep Execution Lanes + Cross-Lane IRQ/SYNC
    // -------------------------------------------------------------------------
    wire        l0_sram_en, l1_sram_en;
    wire [8:0]  l0_sram_addr, l1_sram_addr;
    wire [31:0] sram_l0_dout, sram_l1_dout, sram_tape_dout;

    wire [31:0] l0_rx_data, l1_rx_data;
    wire [2:0]  l0_tx_lvl, l0_rx_lvl, l1_tx_lvl, l1_rx_lvl;
    wire [8:0]  l0_dbg_pc, l1_dbg_pc;
    wire [31:0] l0_dbg_x, l0_dbg_y, l1_dbg_x, l1_dbg_y;
    wire [7:0]  l0_dbg_flags, l1_dbg_flags;

    wire        l0_irq_set, l0_irq_clr, l1_irq_set, l1_irq_clr;
    wire [2:0]  l0_irq_idx, l1_irq_idx;
    wire        l0_sync_req, l1_sync_req;
    wire [2:0]  l0_sync_idx, l1_sync_idx;

    wire xlane_sync_go = l0_sync_req && l1_sync_req && (l0_sync_idx == l1_sync_idx);

    wire l0_tx_wr = bus_wr && (bus_addr == 16'h1002);
    wire l0_rx_rd = bus_rd && (bus_addr == 16'h1003);
    wire l1_tx_wr = bus_wr && (bus_addr == 16'h1102);
    wire l1_rx_rd = bus_rd && (bus_addr == 16'h1103);

    mtr_lane u_lane0 (
        .clk             (clk),
        .rst_n           (rst_n),
        .ctrl_run        (cfg_run[0]),
        .ctrl_step       (pulse_step[0]),
        .ctrl_clear      (pulse_clear[0]),
        .cfg_entry_pc    (l0_shfcfg[20:12]),
        .halted_by_sys   (lane_halted[0]),
        .sram_en         (l0_sram_en),
        .sram_addr       (l0_sram_addr),
        .sram_dout       (sram_l0_dout),
        .pin_sync        (pin_sync),
        .pin_rise        (pin_rise),
        .pin_fall        (pin_fall),
        .lane_out        (l0_out),
        .lane_oe         (l0_oe),
        .cfg_out_base    (l0_pincfg[3:0]),
        .cfg_out_cnt     (l0_pincfg[7:4]),
        .cfg_set_base    (l0_pincfg[11:8]),
        .cfg_set_cnt     (l0_pincfg[15:12]),
        .cfg_in_base     (l0_pincfg[19:16]),
        .cfg_ss_base     (l0_pincfg[23:20]),
        .cfg_ss_cnt      (l0_pincfg[26:24]),
        .cfg_ss_opt      (l0_pincfg[27]),
        .cfg_out_right   (l0_pincfg[28]),
        .cfg_in_right    (l0_pincfg[29]),
        .cfg_pull_thresh (l0_shfcfg[5:0]),
        .cfg_push_thresh (l0_shfcfg[11:6]),
        .host_tx_wr      (l0_tx_wr),
        .host_tx_data    (bus_wdata),
        .tx_fifo_full    (),
        .tx_fifo_empty   (),
        .tx_fifo_level   (l0_tx_lvl),
        .host_rx_rd      (l0_rx_rd),
        .host_rx_data    (l0_rx_data),
        .rx_fifo_full    (),
        .rx_fifo_empty   (),
        .rx_fifo_level   (l0_rx_lvl),
        .xlane_irq_in    (xlane_irq),
        .xlane_sync_go   (xlane_sync_go),
        .xlane_irq_set_en(l0_irq_set),
        .xlane_irq_clr_en(l0_irq_clr),
        .xlane_irq_idx   (l0_irq_idx),
        .xlane_sync_req  (l0_sync_req),
        .xlane_sync_idx  (l0_sync_idx),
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
        .fault_fire      (l0_fault_fire),
        .trace_mark      (),
        .trace_mark_val  (),
        .dbg_pc          (l0_dbg_pc),
        .dbg_x           (l0_dbg_x),
        .dbg_y           (l0_dbg_y),
        .dbg_flags       (l0_dbg_flags),
        .dbg_stalled     (lane_stalled[0])
    );

    mtr_lane u_lane1 (
        .clk             (clk),
        .rst_n           (rst_n),
        .ctrl_run        (cfg_run[1]),
        .ctrl_step       (pulse_step[1]),
        .ctrl_clear      (pulse_clear[1]),
        .cfg_entry_pc    (l1_shfcfg[20:12]),
        .halted_by_sys   (lane_halted[1]),
        .sram_en         (l1_sram_en),
        .sram_addr       (l1_sram_addr),
        .sram_dout       (sram_l1_dout),
        .pin_sync        (pin_sync),
        .pin_rise        (pin_rise),
        .pin_fall        (pin_fall),
        .lane_out        (l1_out),
        .lane_oe         (l1_oe),
        .cfg_out_base    (l1_pincfg[3:0]),
        .cfg_out_cnt     (l1_pincfg[7:4]),
        .cfg_set_base    (l1_pincfg[11:8]),
        .cfg_set_cnt     (l1_pincfg[15:12]),
        .cfg_in_base     (l1_pincfg[19:16]),
        .cfg_ss_base     (l1_pincfg[23:20]),
        .cfg_ss_cnt      (l1_pincfg[26:24]),
        .cfg_ss_opt      (l1_pincfg[27]),
        .cfg_out_right   (l1_pincfg[28]),
        .cfg_in_right    (l1_pincfg[29]),
        .cfg_pull_thresh (l1_shfcfg[5:0]),
        .cfg_push_thresh (l1_shfcfg[11:6]),
        .host_tx_wr      (l1_tx_wr),
        .host_tx_data    (bus_wdata),
        .tx_fifo_full    (),
        .tx_fifo_empty   (),
        .tx_fifo_level   (l1_tx_lvl),
        .host_rx_rd      (l1_rx_rd),
        .host_rx_data    (l1_rx_data),
        .rx_fifo_full    (),
        .rx_fifo_empty   (),
        .rx_fifo_level   (l1_rx_lvl),
        .xlane_irq_in    (xlane_irq),
        .xlane_sync_go   (xlane_sync_go),
        .xlane_irq_set_en(l1_irq_set),
        .xlane_irq_clr_en(l1_irq_clr),
        .xlane_irq_idx   (l1_irq_idx),
        .xlane_sync_req  (l1_sync_req),
        .xlane_sync_idx  (l1_sync_idx),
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
        .fault_fire      (l1_fault_fire),
        .trace_mark      (),
        .trace_mark_val  (),
        .dbg_pc          (l1_dbg_pc),
        .dbg_x           (l1_dbg_x),
        .dbg_y           (l1_dbg_y),
        .dbg_flags       (l1_dbg_flags),
        .dbg_stalled     (lane_stalled[1])
    );

    // -------------------------------------------------------------------------
    // 4. Three Hardened IHP CMOS5L 512x32 SRAM Macros (TC5-safe host muxing)
    // -------------------------------------------------------------------------
    wire sel_sram_l0   = (bus_addr[15:9] == 7'b0100_000); // 0x4000..0x41FF
    wire sel_sram_l1   = (bus_addr[15:9] == 7'b0101_000); // 0x5000..0x51FF
    wire sel_sram_tape = (bus_addr[15:9] == 7'b1000_000); // 0x8000..0x81FF

    wire l0_active = cfg_run[0] || pulse_step[0];
    wire l1_active = cfg_run[1] || pulse_step[1];

    wire        s0_men  = l0_active ? l0_sram_en   : (sel_sram_l0 && (bus_wr || bus_rd));
    wire        s0_wen  = l0_active ? 1'b0         : (sel_sram_l0 && bus_wr);
    wire        s0_ren  = l0_active ? l0_sram_en   : (sel_sram_l0 && bus_rd);
    wire [8:0]  s0_addr = l0_active ? l0_sram_addr : bus_addr[8:0];

    wire        s1_men  = l1_active ? l1_sram_en   : (sel_sram_l1 && (bus_wr || bus_rd));
    wire        s1_wen  = l1_active ? 1'b0         : (sel_sram_l1 && bus_wr);
    wire        s1_ren  = l1_active ? l1_sram_en   : (sel_sram_l1 && bus_rd);
    wire [8:0]  s1_addr = l1_active ? l1_sram_addr : bus_addr[8:0];

    wire        st_men  = sel_sram_tape && (bus_wr || bus_rd);
    wire        st_wen  = sel_sram_tape && bus_wr;
    wire        st_ren  = sel_sram_tape && bus_rd;

    RM_IHPSG13_1P_512x32_c2_bm_bist u_sram_l0 (
        .A_CLK(clk), .A_MEN(s0_men), .A_WEN(s0_wen), .A_REN(s0_ren),
        .A_ADDR(s0_addr), .A_DIN(bus_wdata), .A_DLY(1'b1), .A_DOUT(sram_l0_dout),
        .A_BM(32'hFFFF_FFFF),
        .A_BIST_CLK(1'b0), .A_BIST_EN(1'b0), .A_BIST_MEN(1'b0), .A_BIST_WEN(1'b0),
        .A_BIST_REN(1'b0), .A_BIST_ADDR(9'd0), .A_BIST_DIN(32'd0), .A_BIST_BM(32'd0)
    );

    RM_IHPSG13_1P_512x32_c2_bm_bist u_sram_l1 (
        .A_CLK(clk), .A_MEN(s1_men), .A_WEN(s1_wen), .A_REN(s1_ren),
        .A_ADDR(s1_addr), .A_DIN(bus_wdata), .A_DLY(1'b1), .A_DOUT(sram_l1_dout),
        .A_BM(32'hFFFF_FFFF),
        .A_BIST_CLK(1'b0), .A_BIST_EN(1'b0), .A_BIST_MEN(1'b0), .A_BIST_WEN(1'b0),
        .A_BIST_REN(1'b0), .A_BIST_ADDR(9'd0), .A_BIST_DIN(32'd0), .A_BIST_BM(32'd0)
    );

    RM_IHPSG13_1P_512x32_c2_bm_bist u_sram_tape (
        .A_CLK(clk), .A_MEN(st_men), .A_WEN(st_wen), .A_REN(st_ren),
        .A_ADDR(bus_addr[8:0]), .A_DIN(bus_wdata), .A_DLY(1'b1), .A_DOUT(sram_tape_dout),
        .A_BM(32'hFFFF_FFFF),
        .A_BIST_CLK(1'b0), .A_BIST_EN(1'b0), .A_BIST_MEN(1'b0), .A_BIST_WEN(1'b0),
        .A_BIST_REN(1'b0), .A_BIST_ADDR(9'd0), .A_BIST_DIN(32'd0), .A_BIST_BM(32'd0)
    );

    // -------------------------------------------------------------------------
    // 5. CSR Register Read / Write Logic
    // -------------------------------------------------------------------------
    reg [31:0] csr_rdata_q;
    reg [1:0]  rd_src_q; // 0: CSR, 1: SRAM_L0, 2: SRAM_L1, 3: SRAM_TAPE

    assign bus_rdata = (rd_src_q == 2'd1) ? sram_l0_dout   :
                       (rd_src_q == 2'd2) ? sram_l1_dout   :
                       (rd_src_q == 2'd3) ? sram_tape_dout :
                                            csr_rdata_q;

    always @(posedge clk) begin
        if (!rst_n) begin
            cfg_run         <= 2'b00;
            pulse_step      <= 2'b00;
            pulse_clear     <= 2'b00;
            cfg_od_en       <= 8'h00;
            cfg_filt_en     <= 13'd0;
            cfg_owner_l1    <= 14'd0;
            cfg_bridge_en   <= 1'b0;
            cfg_bridge_src  <= 4'd0;
            cfg_bridge_dst  <= 4'd0;
            cfg_flt_mode    <= 2'b00;
            cfg_flt_pin     <= 4'd0;
            cfg_flt_dur     <= 8'd0;
            host_fault_fire <= 1'b0;
            xlane_irq       <= 8'h00;
            cycle_cnt       <= 32'd0;
            l0_pincfg       <= 30'h3000_0000; // out_right=1, in_right=1
            l1_pincfg       <= 30'h3000_0000;
            l0_shfcfg       <= 21'd0;
            l1_shfcfg       <= 21'd0;
            csr_rdata_q     <= 32'd0;
            rd_src_q        <= 2'd0;
        end else begin
            cycle_cnt       <= cycle_cnt + 32'd1;
            pulse_step      <= 2'b00;
            pulse_clear     <= 2'b00;
            host_fault_fire <= 1'b0;

            // Cross-lane IRQ updates
            if (l0_irq_set) xlane_irq[l0_irq_idx] <= 1'b1;
            if (l0_irq_clr) xlane_irq[l0_irq_idx] <= 1'b0;
            if (l1_irq_set) xlane_irq[l1_irq_idx] <= 1'b1;
            if (l1_irq_clr) xlane_irq[l1_irq_idx] <= 1'b0;

            if (bus_wr) begin
                case (bus_addr)
                    16'h0001: begin
                        cfg_run     <= bus_wdata[1:0];
                        pulse_step  <= bus_wdata[9:8];
                        pulse_clear <= bus_wdata[17:16];
                    end
                    16'h0002: begin
                        cfg_od_en   <= bus_wdata[7:0];
                        cfg_filt_en <= bus_wdata[20:8];
                    end
                    16'h0003: cfg_owner_l1 <= bus_wdata[13:0];
                    16'h0004: begin
                        cfg_bridge_en   <= bus_wdata[0];
                        cfg_bridge_src  <= bus_wdata[4:1];
                        cfg_bridge_dst  <= bus_wdata[8:5];
                        cfg_flt_mode    <= bus_wdata[10:9];
                        cfg_flt_pin     <= bus_wdata[14:11];
                        cfg_flt_dur     <= bus_wdata[22:15];
                        host_fault_fire <= bus_wdata[24];
                    end
                    16'h0007: xlane_irq <= bus_wdata[7:0];
                    16'h1000: l0_pincfg <= bus_wdata[29:0];
                    16'h1001: l0_shfcfg <= bus_wdata[20:0];
                    16'h1100: l1_pincfg <= bus_wdata[29:0];
                    16'h1101: l1_shfcfg <= bus_wdata[20:0];
                    default: ;
                endcase
            end

            if (bus_rd) begin
                if (sel_sram_l0)        rd_src_q <= 2'd1;
                else if (sel_sram_l1)   rd_src_q <= 2'd2;
                else if (sel_sram_tape) rd_src_q <= 2'd3;
                else                    rd_src_q <= 2'd0;

                case (bus_addr)
                    16'h0000: csr_rdata_q <= 32'h4D54_0100; // "MT" v1.0
                    16'h0001: csr_rdata_q <= {30'd0, cfg_run};
                    16'h0002: csr_rdata_q <= {11'd0, cfg_filt_en, cfg_od_en};
                    16'h0003: csr_rdata_q <= {18'd0, cfg_owner_l1};
                    16'h0004: csr_rdata_q <= {9'd0, cfg_flt_dur, cfg_flt_pin, cfg_flt_mode,
                                              cfg_bridge_dst, cfg_bridge_src, cfg_bridge_en};
                    16'h0005: csr_rdata_q <= {16'd0, lane_halted, lane_stalled, fault_active, 3'd0, xlane_irq};
                    16'h0006: csr_rdata_q <= cycle_cnt;
                    16'h0007: csr_rdata_q <= {24'd0, xlane_irq};
                    16'h1000: csr_rdata_q <= {2'd0, l0_pincfg};
                    16'h1001: csr_rdata_q <= {11'd0, l0_shfcfg};
                    16'h1003: csr_rdata_q <= l0_rx_data;
                    16'h1004: csr_rdata_q <= {9'd0, l0_rx_lvl, l0_tx_lvl, l0_dbg_flags, l0_dbg_pc};
                    16'h1005: csr_rdata_q <= l0_dbg_x;
                    16'h1006: csr_rdata_q <= l0_dbg_y;
                    16'h1100: csr_rdata_q <= {2'd0, l1_pincfg};
                    16'h1101: csr_rdata_q <= {11'd0, l1_shfcfg};
                    16'h1103: csr_rdata_q <= l1_rx_data;
                    16'h1104: csr_rdata_q <= {9'd0, l1_rx_lvl, l1_tx_lvl, l1_dbg_flags, l1_dbg_pc};
                    16'h1105: csr_rdata_q <= l1_dbg_x;
                    16'h1106: csr_rdata_q <= l1_dbg_y;
                    default:  csr_rdata_q <= 32'd0;
                endcase
            end
        end
    end

    wire _unused = &{ena, 1'b0};
endmodule
`default_nettype wire

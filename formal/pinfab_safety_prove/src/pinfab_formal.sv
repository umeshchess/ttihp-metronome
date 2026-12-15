`default_nettype none

module pinfab_formal (
    input  wire        clk,
    input  wire        rst_n,
    input  wire [7:0]  uio_in,
    input  wire [4:0]  ext_in,
    input  wire [13:0] l0_out,
    input  wire [13:0] l0_oe,
    input  wire [13:0] l1_out,
    input  wire [13:0] l1_oe,
    input  wire [7:0]  cfg_od_en,
    input  wire [12:0] cfg_filt_en,
    input  wire [13:0] cfg_owner_l1,
    input  wire        cfg_bridge_en,
    input  wire [3:0]  cfg_bridge_src,
    input  wire [3:0]  cfg_bridge_dst,
    input  wire [1:0]  cfg_flt_mode,
    input  wire [3:0]  cfg_flt_pin,
    input  wire [7:0]  cfg_flt_dur,
    input  wire        fault_fire
);
    wire [7:0]  uio_out, uio_oe;
    wire [5:0]  ext_out;
    wire [12:0] pin_sync, pin_rise, pin_fall;
    wire        fault_active;

    mtr_pinfab u_dut (
        .clk           (clk),
        .rst_n         (rst_n),
        .uio_in        (uio_in),
        .ext_in        (ext_in),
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
        .fault_fire    (fault_fire),
        .fault_active  (fault_active)
    );

    reg f_past_valid = 1'b0;
    always @(posedge clk) f_past_valid <= 1'b1;

    integer k;
    always @(posedge clk) begin
        if (f_past_valid) begin
            // P1 (TC3 Reset Safety): Pad outputs & OE strictly 0 after reset
            if (!$past(rst_n)) begin
                assert (uio_oe  == 8'h00);
                assert (uio_out == 8'h00);
                assert (ext_out == 6'h00);
                assert (!fault_active);
            end

            // P2 (Open-Drain Bus Contention Freedom): Even under arbitrary lane drives
            // AND active inline fault injection, an open-drain pin NEVER drives high!
            if ($past(rst_n)) begin
                for (k = 0; k < 8; k = k + 1) begin
                    if ($past(cfg_od_en[k])) begin
                        assert (uio_out[k] == 1'b0);
                        assert (!(uio_oe[k] && uio_out[k]));
                    end
                end
            end

            // P3 (Fault Injector Activation): Firing with valid mode activates next cycle
            if ($past(rst_n && fault_fire && (cfg_flt_mode != 2'b00)) && (cfg_flt_mode != 2'b00)) begin
                assert (fault_active);
            end
        end
    end
endmodule
`default_nettype wire

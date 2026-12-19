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

    wire [12:0] raw_in = {ext_in, uio_in};
    reg [2:0] f_past_cnt = 3'd0;
    always @(posedge clk) begin
        if (f_past_cnt < 3'd4) f_past_cnt <= f_past_cnt + 3'd1;
    end

    // Reference combinational next_out / next_oe for P5
    wire        ref_br_bit = (cfg_bridge_src < 4'd13) ? pin_sync[cfg_bridge_src] : 1'b0;
    wire [13:0] ref_od14   = {6'd0, cfg_od_en};
    reg  [13:0] ref_next_out, ref_next_oe;
    integer i;
    always @(*) begin
        for (i = 0; i < 14; i = i + 1) begin
            reg vb, ob, vf, of;
            if (cfg_bridge_en && (cfg_bridge_dst == i[3:0])) begin
                vb = ref_br_bit;
                ob = 1'b1;
            end else if (ref_od14[i]) begin
                vb = 1'b0;
                ob = (l0_oe[i] & ~l0_out[i]) | (l1_oe[i] & ~l1_out[i]);
            end else begin
                vb = cfg_owner_l1[i] ? l1_out[i] : l0_out[i];
                ob = cfg_owner_l1[i] ? l1_oe[i]  : l0_oe[i];
            end
            vf = vb;
            of = ob;
            if (fault_active && (cfg_flt_pin == i[3:0])) begin
                if (ref_od14[i]) begin
                    case (cfg_flt_mode)
                        2'b01:   of = ~ob;
                        2'b10:   of = 1'b1;
                        2'b11:   of = 1'b0;
                        default: of = ob;
                    endcase
                end else begin
                    case (cfg_flt_mode)
                        2'b01:   vf = ~vb;
                        2'b10:   vf = 1'b0;
                        2'b11:   vf = 1'b1;
                        default: vf = vb;
                    endcase
                end
            end
            ref_next_out[i] = ref_od14[i] ? 1'b0 : vf;
            ref_next_oe[i]  = of;
        end
    end

    integer k;
    always @(posedge clk) begin
        if (f_past_cnt >= 3'd1) begin
            // P1: Reset safety
            if (!$past(rst_n)) begin
                assert (uio_oe  == 8'h00);
                assert (uio_out == 8'h00);
                assert (ext_out == 6'h00);
                assert (!fault_active);
            end

            // P2: Open-drain zero-contention safety
            if ($past(rst_n)) begin
                for (k = 0; k < 8; k = k + 1) begin
                    if ($past(cfg_od_en[k])) begin
                        assert (uio_out[k] == 1'b0);
                        assert (!(uio_oe[k] && uio_out[k]));
                    end
                end
                // P4b: Edge detector functional invariant
                assert (pin_rise == (pin_sync & ~$past(pin_sync)));
                assert (pin_fall == (~pin_sync & $past(pin_sync)));
                // P5: Exact output/OE mux + bridge + OD + fault functional invariant
                assert (uio_out == $past(ref_next_out[7:0]));
                assert (uio_oe  == $past(ref_next_oe[7:0]));
                assert (ext_out == $past(ref_next_out[13:8]));
            end

            // P3: Fault injector activation
            if ($past(rst_n && fault_fire && (cfg_flt_mode != 2'b00)) && (cfg_flt_mode != 2'b00)) begin
                assert (fault_active);
            end
        end

        // P4a: 2-FF sync & 3-tap majority filter functional invariant
        if (f_past_cnt >= 3'd3) begin
            if ($past(rst_n, 1) && $past(rst_n, 2) && $past(rst_n, 3)) begin
                assert (pin_sync == (
                    (cfg_filt_en & (($past(raw_in,1) & $past(raw_in,2)) |
                                    ($past(raw_in,2) & $past(raw_in,3)) |
                                    ($past(raw_in,1) & $past(raw_in,3)))) |
                    (~cfg_filt_en & $past(raw_in,2))
                ));
            end
        end
    end
endmodule
`default_nettype wire

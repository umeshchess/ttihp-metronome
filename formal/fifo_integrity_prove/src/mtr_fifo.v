`default_nettype none

module mtr_fifo #(
    parameter WIDTH = 32,
    parameter DEPTH = 4
) (
    input  wire             clk,
    input  wire             rst_n,
    input  wire             clear,
    input  wire             wr_en,
    input  wire [WIDTH-1:0] wr_data,
    input  wire             rd_en,
    output wire [WIDTH-1:0] rd_data,
    output wire             full,
    output wire             empty,
    output wire [2:0]       level
);
    reg [WIDTH-1:0] mem [0:DEPTH-1];
    reg [1:0]       wr_ptr;
    reg [1:0]       rd_ptr;
    reg [2:0]       cnt;

    assign full    = (cnt == DEPTH[2:0]);
    assign empty   = (cnt == 3'd0);
    assign level   = cnt;
    assign rd_data = mem[rd_ptr];

    wire do_wr = wr_en && (!full || rd_en);
    wire do_rd = rd_en && !empty;

    always @(posedge clk) begin
        if (!rst_n || clear) begin
            wr_ptr <= 2'd0;
            rd_ptr <= 2'd0;
            cnt    <= 3'd0;
        end else begin
            if (do_wr) begin
                mem[wr_ptr] <= wr_data;
                wr_ptr      <= wr_ptr + 2'd1;
            end
            if (do_rd) begin
                rd_ptr <= rd_ptr + 2'd1;
            end
            case ({do_wr, do_rd})
                2'b10:   cnt <= cnt + 3'd1;
                2'b01:   cnt <= cnt - 3'd1;
                default: cnt <= cnt;
            endcase
        end
    end

`ifdef FORMAL
    reg f_past_valid = 1'b0;
    always @(posedge clk) f_past_valid <= 1'b1;
    always @(*) if (!f_past_valid) assume (!rst_n);

    wire [1:0] ptr_diff = wr_ptr - rd_ptr;

    always @(posedge clk) begin
        if (f_past_valid) begin
            // Invariant 1: count never exceeds DEPTH
            assert (cnt <= DEPTH[2:0]);
            // Invariant 2: flags strictly match count
            assert (full  == (cnt == DEPTH[2:0]));
            assert (empty == (cnt == 3'd0));
            // Invariant 3: pointer difference always equals cnt mod 4
            assert (ptr_diff == cnt[1:0]);
            // Invariant 4: reset/clear zeros all pointers & count next cycle
            if ($past(!rst_n || clear)) begin
                assert (cnt == 3'd0 && wr_ptr == 2'd0 && rd_ptr == 2'd0);
            end
            // Invariant 5: full without read never overflows; empty without write never underflows
            if ($past(rst_n && !clear && full && wr_en && !rd_en)) begin
                assert (cnt == DEPTH[2:0] && wr_ptr == $past(wr_ptr));
            end
            if ($past(rst_n && !clear && empty && rd_en && !wr_en)) begin
                assert (cnt == 3'd0 && rd_ptr == $past(rd_ptr));
            end
        end
    end
`endif
endmodule
`default_nettype wire

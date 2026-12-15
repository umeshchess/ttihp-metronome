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
endmodule
`default_nettype wire

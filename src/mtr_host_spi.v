`default_nettype none

// METRONOME-FI Mode-0 SPI Slave Host Loader (SCK <= 5 MHz @ 60 MHz clk)
// Frame: [CMD] [ADDR_H] [ADDR_L] [WDATA... (big-endian 32b)]
//        or    [ADDR_H] [ADDR_L] [DUMMY] [RDATA... (big-endian 32b)]
// CMD[7]=1: Write, CMD[7]=0: Read | CMD[6]=1: Auto-increment word address
module mtr_host_spi (
    input  wire        clk,
    input  wire        rst_n,

    input  wire        spi_cs_n,
    input  wire        spi_sck,
    input  wire        spi_mosi,
    output reg         spi_miso,

    input  wire [7:0]  status_byte,

    output reg         bus_wr,
    output reg         bus_rd,
    output reg  [15:0] bus_addr,
    output reg  [31:0] bus_wdata,
    input  wire [31:0] bus_rdata
);
    localparam [2:0] ST_CMD    = 3'd0;
    localparam [2:0] ST_ADDR_H = 3'd1;
    localparam [2:0] ST_ADDR_L = 3'd2;
    localparam [2:0] ST_WDATA  = 3'd3;
    localparam [2:0] ST_DUMMY  = 3'd4;
    localparam [2:0] ST_RDATA  = 3'd5;

    // 2-FF input synchronizers
    reg cs_s1, cs_s2;
    reg sck_s1, sck_s2, sck_prev;
    reg mosi_s1, mosi_s2;

    always @(posedge clk) begin
        if (!rst_n) begin
            cs_s1    <= 1'b1; cs_s2    <= 1'b1;
            sck_s1   <= 1'b0; sck_s2   <= 1'b0; sck_prev <= 1'b0;
            mosi_s1  <= 1'b0; mosi_s2  <= 1'b0;
        end else begin
            cs_s1    <= spi_cs_n; cs_s2    <= cs_s1;
            sck_s1   <= spi_sck;  sck_s2   <= sck_s1; sck_prev <= sck_s2;
            mosi_s1  <= spi_mosi; mosi_s2  <= mosi_s1;
        end
    end

    wire cs_active = !cs_s2;
    wire sck_rise  = cs_active &&  sck_s2 && !sck_prev;
    wire sck_fall  = cs_active && !sck_s2 &&  sck_prev;

    reg [2:0]  state;
    reg [2:0]  bit_cnt;
    reg [1:0]  sub_byte;
    reg        cmd_wr;
    reg        cmd_autoinc;
    reg [7:0]  rx_shift;
    reg [23:0] wr_buf;
    reg [7:0]  tx_shift;
    reg [31:0] tx_word;
    reg        rd_cap_d1;

    wire [7:0] rx_byte = {rx_shift[6:0], mosi_s2};

    reg [7:0] rdata_byte;
    always @(*) begin
        case (sub_byte)
            2'd0:    rdata_byte = tx_word[31:24];
            2'd1:    rdata_byte = tx_word[23:16];
            2'd2:    rdata_byte = tx_word[15:8];
            default: rdata_byte = tx_word[7:0];
        endcase
    end

    always @(posedge clk) begin
        if (!rst_n) begin
            state       <= ST_CMD;
            bit_cnt     <= 3'd0;
            sub_byte    <= 2'd0;
            cmd_wr      <= 1'b0;
            cmd_autoinc <= 1'b0;
            rx_shift    <= 8'd0;
            wr_buf      <= 24'd0;
            tx_shift    <= 8'd0;
            tx_word     <= 32'd0;
            spi_miso    <= 1'b0;
            bus_wr      <= 1'b0;
            bus_rd      <= 1'b0;
            bus_addr    <= 16'd0;
            bus_wdata   <= 32'd0;
            rd_cap_d1   <= 1'b0;
        end else begin
            bus_wr    <= 1'b0;
            bus_rd    <= 1'b0;
            rd_cap_d1 <= bus_rd;
            if (rd_cap_d1)
                tx_word <= bus_rdata;

            if (!cs_active) begin
                state    <= ST_CMD;
                bit_cnt  <= 3'd0;
                sub_byte <= 2'd0;
                spi_miso <= status_byte[7];
                tx_shift <= {status_byte[6:0], 1'b0};
            end else begin
                if (sck_rise) begin
                    rx_shift <= rx_byte;
                    if (bit_cnt != 3'd7) begin
                        bit_cnt <= bit_cnt + 3'd1;
                    end else begin
                        bit_cnt <= 3'd0;
                        case (state)
                            ST_CMD: begin
                                cmd_wr      <= rx_byte[7];
                                cmd_autoinc <= rx_byte[6];
                                state       <= ST_ADDR_H;
                            end
                            ST_ADDR_H: begin
                                bus_addr[15:8] <= rx_byte;
                                state          <= ST_ADDR_L;
                            end
                            ST_ADDR_L: begin
                                bus_addr[7:0] <= rx_byte;
                                sub_byte      <= 2'd0;
                                if (cmd_wr) begin
                                    state <= ST_WDATA;
                                end else begin
                                    bus_rd <= 1'b1;
                                    state  <= ST_DUMMY;
                                end
                            end
                            ST_WDATA: begin
                                case (sub_byte)
                                    2'd0: begin wr_buf[23:16] <= rx_byte; sub_byte <= 2'd1; end
                                    2'd1: begin wr_buf[15:8]  <= rx_byte; sub_byte <= 2'd2; end
                                    2'd2: begin wr_buf[7:0]   <= rx_byte; sub_byte <= 2'd3; end
                                    default: begin
                                        bus_wdata <= {wr_buf, rx_byte};
                                        bus_wr    <= 1'b1;
                                        sub_byte  <= 2'd0;
                                    end
                                endcase
                            end
                            ST_DUMMY: begin
                                sub_byte <= 2'd0;
                                state    <= ST_RDATA;
                            end
                            ST_RDATA: begin
                                if (sub_byte != 2'd3) begin
                                    sub_byte <= sub_byte + 2'd1;
                                end else begin
                                    sub_byte <= 2'd0;
                                    if (cmd_autoinc) begin
                                        bus_addr <= bus_addr + 16'd1;
                                        bus_rd   <= 1'b1;
                                    end
                                end
                            end
                            default: state <= ST_CMD;
                        endcase
                    end
                end else if (bus_wr && cmd_autoinc) begin
                    bus_addr <= bus_addr + 16'd1;
                end

                if (sck_fall) begin
                    if (bit_cnt == 3'd0) begin
                        if (state == ST_RDATA) begin
                            spi_miso <= rdata_byte[7];
                            tx_shift <= {rdata_byte[6:0], 1'b0};
                        end else begin
                            spi_miso <= 1'b0;
                            tx_shift <= 8'h00;
                        end
                    end else begin
                        spi_miso <= tx_shift[7];
                        tx_shift <= {tx_shift[6:0], 1'b0};
                    end
                end
            end
        end
    end
endmodule
`default_nettype wire

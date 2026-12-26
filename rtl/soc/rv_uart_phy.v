// rv_uart_phy.v - simple 8N1 UART serializer/deserializer for rv_uart (16550)
// CLKS_PER_BIT = f_clk / baud (50 MHz / 115200 = 434).
module rv_uart_phy #(
    parameter integer CLKS_PER_BIT = 434
) (
    input  wire       clk,
    input  wire       rst,
    // parallel side (rv_uart)
    input  wire       tx_vld,
    input  wire [7:0] tx_data,
    output reg        tx_busy,
    output reg        rx_vld,
    output reg  [7:0] rx_data,
    // serial pins
    output reg        txd,
    input  wire       rxd,
    // debug snapshot: {rx_vld, rx_in}
    output wire [1:0] dbg
);
    localparam [15:0] CPB = CLKS_PER_BIT[15:0];
    localparam [15:0] CPB_HALF = (CLKS_PER_BIT / 2);

    // ---------------- TX ----------------
    localparam [1:0] T_IDLE = 2'd0, T_START = 2'd1, T_DATA = 2'd2, T_STOP = 2'd3;
    reg [1:0]  tstate;
    reg [15:0] tcnt;
    reg [2:0]  tbit;
    reg [7:0]  tshift;

    always @(posedge clk) begin
        if (rst) begin
            tstate  <= T_IDLE;
            tx_busy <= 1'b0;
            txd     <= 1'b1;
            tcnt    <= 16'd0;
            tbit    <= 3'd0;
            tshift  <= 8'd0;
        end else begin
            case (tstate)
                T_IDLE: begin
                    txd     <= 1'b1;
                    tx_busy <= 1'b0;
                    if (tx_vld) begin
                        tshift  <= tx_data;
                        tx_busy <= 1'b1;
                        txd     <= 1'b0;               // start bit
                        tcnt    <= CPB - 16'd1;
                        tstate  <= T_START;
                    end
                end
                T_START: begin
                    if (tcnt == 16'd0) begin
                        tstate <= T_DATA;
                        tbit   <= 3'd0;
                        txd    <= tshift[0];
                        tcnt   <= CPB - 16'd1;
                    end else begin
                        tcnt <= tcnt - 16'd1;
                    end
                end
                T_DATA: begin
                    if (tcnt == 16'd0) begin
                        if (tbit == 3'd7) begin
                            txd    <= 1'b1;            // stop bit
                            tcnt   <= CPB - 16'd1;
                            tstate <= T_STOP;
                        end else begin
                            tbit   <= tbit + 3'd1;
                            txd    <= tshift[tbit + 3'd1];
                            tcnt   <= CPB - 16'd1;
                        end
                    end else begin
                        tcnt <= tcnt - 16'd1;
                    end
                end
                T_STOP: begin
                    if (tcnt == 16'd0) begin
                        tstate  <= T_IDLE;
                        tx_busy <= 1'b0;
                    end else begin
                        tcnt <= tcnt - 16'd1;
                    end
                end
                default: tstate <= T_IDLE;
            endcase
        end
    end

    // ---------------- RX ----------------
    reg [1:0] rx_sync;
    always @(posedge clk) rx_sync <= {rx_sync[0], rxd};
    wire rx_in = rx_sync[1];
    assign dbg = {rx_vld, rx_in};

    localparam [1:0] R_IDLE = 2'd0, R_START = 2'd1, R_DATA = 2'd2, R_STOP = 2'd3;
    reg [1:0]  rstate;
    reg [15:0] rcnt;
    reg [2:0]  rbit;
    reg [7:0]  rshift;

    always @(posedge clk) begin
        if (rst) begin
            rstate  <= R_IDLE;
            rx_vld  <= 1'b0;
            rx_data <= 8'd0;
            rcnt    <= 16'd0;
            rbit    <= 3'd0;
            rshift  <= 8'd0;
        end else begin
            rx_vld <= 1'b0;
            case (rstate)
                R_IDLE: begin
                    if (!rx_in) begin
                        rstate <= R_START;
                        // Verify the start bit at its centre: 0.5 bit after
                        // the falling edge.  (Was CPB+CPB_HALF, i.e. 1.5 bit,
                        // which sampled data bit 0 as the start bit and
                        // shifted/dropped every received byte.)
                        rcnt   <= CPB_HALF - 16'd1;
                    end
                end
                R_START: begin
                    if (rcnt == 16'd0) begin
                        if (!rx_in) begin
                            rstate <= R_DATA;
                            rbit   <= 3'd0;
                            rcnt   <= CPB - 16'd1;
                        end else begin
                            rstate <= R_IDLE;
                        end
                    end else begin
                        rcnt <= rcnt - 16'd1;
                    end
                end
                R_DATA: begin
                    if (rcnt == 16'd0) begin
                        if (rbit == 3'd7) begin
                            // rshift[6:0] holds bits 6..0; rx_in is bit 7.
                            // (Was rshift[7:1]: dropped bit 0 and shifted.)
                            rx_data <= {rx_in, rshift[6:0]};
                            rstate  <= R_STOP;
                            rcnt    <= CPB - 16'd1;
                        end else begin
                            rshift[rbit] <= rx_in;
                            rbit         <= rbit + 3'd1;
                            rcnt         <= CPB - 16'd1;
                        end
                    end else begin
                        rcnt <= rcnt - 16'd1;
                    end
                end
                R_STOP: begin
                    if (rcnt == 16'd0) begin
                        if (rx_in) rx_vld <= 1'b1;
                        rstate <= R_IDLE;
                    end else begin
                        rcnt <= rcnt - 16'd1;
                    end
                end
                default: rstate <= R_IDLE;
            endcase
        end
    end
endmodule

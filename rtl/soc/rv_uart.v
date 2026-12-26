// rv_uart.v - minimal 16550A compatible UART
// Register map (reg-shift 0, byte addressed):
//   0 RBR/THR/DLL  1 IER/DLM  2 IIR/FCR  3 LCR  4 MCR  5 LSR  6 MSR  7 SCR
module rv_uart (
    input  wire        clk,
    input  wire        rst,
    input  wire [7:0]  addr,
    input  wire        we,
    input  wire        re,
    input  wire [3:0]  be,
    input  wire [31:0] wdata,
    output reg  [31:0] rdata,
    input  wire        rx_vld,
    input  wire [7:0]  rx_data,
    input  wire        tx_busy,
    output reg         tx_vld,
    output reg  [7:0]  tx_data,
    output wire        irq,
    // Debug snapshot for rv_axi_ctrl (read-only):
    //   [7:0]   lsr
    //   [15:8]  ier
    //   [19:16] tx_hold
    //   [20]    lcr[7] (DLAB)
    //   [25:21] rx_count
    //   [26]    rx_irq
    //   [27]    thre_irq
    //   [28]    tx_busy
    //   [29]    rx_ready
    //   [31:30] unused (rv_soc_zynq overrides with PHY rx_vld/rx_in)
    output wire [31:0] dbg
);
    reg [7:0] dll, dlm, ier, fcr, lcr, mcr, scr;
    reg [7:0] rx_fifo [0:15];
    reg [3:0] rx_rptr, rx_wptr;
    reg [4:0] rx_count;
    reg [3:0] tx_hold;

    wire [2:0] ridx = addr[2:0];
    wire [7:0] wb   = wdata >> {addr[1:0], 3'b000};

    wire rx_ready  = (rx_count != 5'd0);
    wire thre      = (tx_hold == 4'd0) && !tx_busy;
    wire rx_irq    = ier[0] && rx_ready;
    wire thre_irq  = ier[1] && thre;
    // This UART has a 1-byte TX holding register (no TX FIFO).  Do NOT
    // advertise the 16550 FIFO bits in IIR (0xC0): the Linux 8250 driver
    // would then use tx_loadsz=16 and burst-write 16 THR bytes per THRE
    // interrupt, dropping all but one on real hardware (the simulation PHY
    // has tx_busy tied low, which masked this).  Reporting IIR[7:6]=00 makes
    // the driver fall back to 16450 single-byte mode (tx_loadsz=1).
    wire [7:0] iir = rx_irq   ? 8'h04 :
                     thre_irq ? 8'h02 : 8'h01;
    wire [7:0] lsr = {1'b0, thre, thre, 4'b0000, rx_ready};

    assign irq = rx_irq || thre_irq;
    assign dbg = {2'b00, rx_ready, tx_busy, thre_irq, rx_irq, rx_count,
                  lcr[7], tx_hold, ier, lsr};

    reg [7:0] rb;
    always @(*) begin
        case (ridx)
            3'd0: rb = lcr[7] ? dll : (rx_ready ? rx_fifo[rx_rptr] : 8'h00);
            3'd1: rb = lcr[7] ? dlm : ier;
            3'd2: rb = iir;
            3'd3: rb = lcr;
            3'd4: rb = mcr;
            3'd5: rb = lsr;
            3'd6: rb = 8'h00;
            default: rb = scr;
        endcase
        rdata = {4{rb}};
    end

    wire pop  = re && (ridx == 3'd0) && !lcr[7] && rx_ready;
    wire push = rx_vld && ((rx_count < 5'd16) || pop);

    always @(posedge clk) begin
        if (rst) begin
            dll <= 8'd0; dlm <= 8'd0; ier <= 8'd0; fcr <= 8'd0;
            lcr <= 8'd0; mcr <= 8'd0; scr <= 8'd0;
            rx_rptr <= 4'd0; rx_wptr <= 4'd0; rx_count <= 5'd0;
            tx_vld <= 1'b0; tx_data <= 8'd0; tx_hold <= 4'd0;
        end else begin
            tx_vld <= 1'b0;
            if (tx_hold != 4'd0) tx_hold <= tx_hold - 4'd1;

            if (push) begin
                rx_fifo[rx_wptr] <= rx_data;
                rx_wptr <= rx_wptr + 4'd1;
            end
            if (pop) rx_rptr <= rx_rptr + 4'd1;
            if (push && !pop)      rx_count <= rx_count + 5'd1;
            else if (pop && !push) rx_count <= rx_count - 5'd1;

            if (we) begin
                case (ridx)
                    3'd0: begin
                        if (lcr[7]) dll <= wb;
                        else begin
                            tx_data <= wb;
                            tx_vld  <= 1'b1;
                            tx_hold <= 4'd2;
                        end
                    end
                    3'd1: if (lcr[7]) dlm <= wb; else ier <= wb & 8'h0F;
                    3'd2: begin
                        fcr <= wb;
                        if (wb[1]) begin
                            rx_rptr <= 4'd0; rx_wptr <= 4'd0; rx_count <= 5'd0;
                        end
                    end
                    3'd3: lcr <= wb;
                    3'd4: mcr <= wb;
                    3'd7: scr <= wb;
                    default: ;
                endcase
            end
        end
    end
endmodule

// rv_axi_ctrl.v - AXI4-Lite control/status slave for the Zynq port.
//
// Register map (byte offsets, 32-bit words):
//   0x00 CTRL     RW  bit0: start (1 = release RISC-V core reset)
//                     bit1: force_rst (1 = hold core in reset, overrides start)
//   0x04 STATUS   RO  bit0: core running (start && !force_rst)
//                     bit1: test_finish
//                     bit3:2 test_code
//                     bit4: dbg_trap
//   0x08 DBG_PC   RO  core fetch PC
//   0x0C ID       RO  0x52563332 ("RV32")
//   0x10 SCRATCH  RW  scratch register
//   0x14 UART_DBG RO  rv_uart snapshot: [7:0] lsr [15:8] ier [19:16] tx_hold
//                     [20] lcr[7] [25:21] rx_count [26] rx_irq [27] thre_irq
//                     [28] tx_busy [29] rx_ready [30] phy rx_in [31] phy rx_vld
//   0x18 PLIC_DBG RO  rv_plic snapshot: [4:0] claim1 [7:5] thresh1 [10:8] prio10
//                     [11] enable1[10] [12] claimed[10] [13] irq_seip [14] src[10]
module rv_axi_ctrl (
    input  wire        clk,
    input  wire        rst_n,

    // AXI4-Lite slave (32-bit data, 6-bit byte address)
    input  wire [5:0]  s_axi_awaddr,
    input  wire        s_axi_awvalid,
    output wire        s_axi_awready,
    input  wire [31:0] s_axi_wdata,
    input  wire [3:0]  s_axi_wstrb,
    input  wire        s_axi_wvalid,
    output wire        s_axi_wready,
    output wire [1:0]  s_axi_bresp,
    output reg         s_axi_bvalid,
    input  wire        s_axi_bready,
    input  wire [5:0]  s_axi_araddr,
    input  wire        s_axi_arvalid,
    output wire        s_axi_arready,
    output reg  [31:0] s_axi_rdata,
    output wire [1:0]  s_axi_rresp,
    output reg         s_axi_rvalid,
    input  wire        s_axi_rready,

    // Core control / status
    output wire        core_start,
    input  wire        test_finish,
    input  wire [1:0]  test_code,
    input  wire        dbg_trap,
    input  wire [31:0] dbg_pc,
    input  wire [31:0] dbg_uart,
    input  wire [31:0] dbg_plic
);
    reg        aw_seen, w_seen;
    reg [5:0]  awaddr_q;
    reg [31:0] wdata_q;
    reg [3:0]  wstrb_q;

    reg        ctrl_start;
    reg        ctrl_force_rst;
    reg [31:0] scratch_q;

    assign s_axi_awready = !s_axi_bvalid && !aw_seen;
    assign s_axi_wready  = !s_axi_bvalid && !w_seen;
    assign s_axi_bresp   = 2'b00;
    assign s_axi_arready = !s_axi_rvalid;
    assign s_axi_rresp   = 2'b00;

    wire wr_commit = aw_seen && w_seen && !s_axi_bvalid;

    function [31:0] apply_strb;
        input [31:0] old;
        input [31:0] newv;
        input [3:0]  strb;
        integer k;
        begin
            for (k = 0; k < 4; k = k + 1)
                apply_strb[8*k +: 8] = strb[k] ? newv[8*k +: 8] : old[8*k +: 8];
        end
    endfunction

    reg [31:0] ctrl_word;
    always @(*) begin
        ctrl_word = {30'd0, ctrl_force_rst, ctrl_start};
    end

    reg [31:0] status_word;
    always @(*) begin
        status_word = {27'd0, dbg_trap, test_code, test_finish,
                       (ctrl_start && !ctrl_force_rst)};
    end

    reg [31:0] rdata_mux;
    always @(*) begin
        case (s_axi_araddr[5:2])
            4'd0: rdata_mux = ctrl_word;
            4'd1: rdata_mux = status_word;
            4'd2: rdata_mux = dbg_pc;
            4'd3: rdata_mux = 32'h5256_3332; // "RV32"
            4'd4: rdata_mux = scratch_q;
            4'd5: rdata_mux = dbg_uart;
            4'd6: rdata_mux = dbg_plic;
            default: rdata_mux = 32'd0;
        endcase
    end

    always @(posedge clk) begin
        if (!rst_n) begin
            aw_seen        <= 1'b0;
            w_seen         <= 1'b0;
            awaddr_q       <= 6'd0;
            wdata_q        <= 32'd0;
            wstrb_q        <= 4'd0;
            s_axi_bvalid   <= 1'b0;
            s_axi_rvalid   <= 1'b0;
            s_axi_rdata    <= 32'd0;
            ctrl_start     <= 1'b0;
            ctrl_force_rst <= 1'b0;
            scratch_q      <= 32'd0;
        end else begin
            // Write channel
            if (s_axi_awvalid && s_axi_awready) begin
                awaddr_q <= s_axi_awaddr;
                aw_seen  <= 1'b1;
            end
            if (s_axi_wvalid && s_axi_wready) begin
                wdata_q <= s_axi_wdata;
                wstrb_q <= s_axi_wstrb;
                w_seen  <= 1'b1;
            end
            if (wr_commit) begin
                s_axi_bvalid <= 1'b1;
                aw_seen      <= 1'b0;
                w_seen       <= 1'b0;
                case (awaddr_q[5:2])
                    4'd0: begin
                        if (wstrb_q[0]) begin
                            ctrl_start     <= wdata_q[0];
                            ctrl_force_rst <= wdata_q[1];
                        end
                    end
                    4'd4: scratch_q <= apply_strb(scratch_q, wdata_q, wstrb_q);
                    default: ;
                endcase
            end else if (s_axi_bvalid && s_axi_bready) begin
                s_axi_bvalid <= 1'b0;
            end

            // Read channel
            if (s_axi_arvalid && s_axi_arready) begin
                s_axi_rdata  <= rdata_mux;
                s_axi_rvalid <= 1'b1;
            end else if (s_axi_rvalid && s_axi_rready) begin
                s_axi_rvalid <= 1'b0;
            end
        end
    end

    assign core_start = ctrl_start && !ctrl_force_rst;
endmodule

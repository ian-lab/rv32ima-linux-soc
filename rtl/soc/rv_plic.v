// rv_plic.v - Platform-Level Interrupt Controller (SiFive PLIC compatible)
// Sources 1..31, 2 contexts: context 0 = M-mode (irq_meip), context 1 = S-mode (irq_seip).
// Register map (within 64 MB window):
//   0x000000 + 4*id    priority (3 bits)
//   0x001000           pending (read-only)
//   0x002000 + 0x80*c  enable (c = context)
//   0x200000 + 0x1000*c  threshold
//   0x200004 + 0x1000*c  claim (read) / complete (write)
module rv_plic #(
    parameter integer NUM_SRC = 31
) (
    input  wire        clk,
    input  wire        rst,
    input  wire [23:0] addr,
    input  wire        we,
    input  wire        re,
    input  wire [3:0]  be,
    input  wire [31:0] wdata,
    output reg  [31:0] rdata,
    input  wire [31:0] src,
    output wire        irq_meip,
    output wire        irq_seip,
    // Debug snapshot for rv_axi_ctrl (read-only):
    //   [4:0] claim1, [7:5] thresh1, [10:8] prio[10],
    //   [11] enable1[10], [12] claimed[10], [13] irq_seip, [14] src[10]
    output wire [31:0] dbg
);
    localparam [31:0] SRC_MASK = 32'hFFFF_FFFE;

    reg [2:0]  prio [0:31];
    reg [31:0] enable0;
    reg [31:0] enable1;
    reg [2:0]  thresh0;
    reg [2:0]  thresh1;
    reg [31:0] claimed;

    wire [31:0] pending = src & ~claimed;
    wire [31:0] pend0   = pending & enable0;
    wire [31:0] pend1   = pending & enable1;

    function [4:0] best_src;
        input [31:0] pe;
        input [2:0]  thr;
        integer i;
        reg [2:0] bp;
        begin
            best_src = 5'd0;
            bp = thr;
            for (i = 1; i <= NUM_SRC; i = i + 1) begin
                if (pe[i] && (prio[i] > bp)) begin
                    bp = prio[i];
                    best_src = i[4:0];
                end
            end
        end
    endfunction

    wire [4:0] claim0 = best_src(pend0, thresh0);
    wire [4:0] claim1 = best_src(pend1, thresh1);

    assign irq_meip = (claim0 != 5'd0);
    assign irq_seip = (claim1 != 5'd0);
    assign dbg = {17'd0, src[10], irq_seip, claimed[10], enable1[10],
                  prio[10], thresh1, claim1};

    integer k;
    always @(posedge clk) begin
        if (rst) begin
            for (k = 0; k < 32; k = k + 1) prio[k] <= 3'd0;
            enable0 <= 32'd0;
            enable1 <= 32'd0;
            thresh0 <= 3'd0;
            thresh1 <= 3'd0;
            claimed <= 32'd0;
        end else begin
            // Claim read side effect (load from claim register)
            if (re && addr == 24'h200004 && claim0 != 5'd0)
                claimed[claim0] <= 1'b1;
            if (re && addr == 24'h201004 && claim1 != 5'd0)
                claimed[claim1] <= 1'b1;

            if (we) begin
                if (addr[23:12] == 12'h000) begin
                    if (addr[1:0] == 2'b00 && addr[7:2] != 6'd0 &&
                        addr[7:2] <= NUM_SRC)
                        prio[addr[7:2]] <= wdata[2:0];
                end else if (addr == 24'h002000) begin
                    enable0 <= wdata & SRC_MASK;
                end else if (addr == 24'h002080) begin
                    enable1 <= wdata & SRC_MASK;
                end else if (addr == 24'h200000) begin
                    thresh0 <= wdata[2:0];
                end else if (addr == 24'h200004) begin
                    if (wdata[4:0] != 5'd0)
                        claimed[wdata[4:0]] <= 1'b0;
                end else if (addr == 24'h201000) begin
                    thresh1 <= wdata[2:0];
                end else if (addr == 24'h201004) begin
                    if (wdata[4:0] != 5'd0)
                        claimed[wdata[4:0]] <= 1'b0;
                end
            end
        end
    end

    always @(*) begin
        rdata = 32'd0;
        if (addr[23:12] == 12'h000) begin
            if (addr[1:0] == 2'b00 && addr[7:2] != 6'd0 &&
                addr[7:2] <= NUM_SRC)
                rdata = {29'd0, prio[addr[7:2]]};
        end else if (addr == 24'h001000) begin
            rdata = pending;
        end else if (addr == 24'h002000) begin
            rdata = enable0;
        end else if (addr == 24'h002080) begin
            rdata = enable1;
        end else if (addr == 24'h200000) begin
            rdata = {29'd0, thresh0};
        end else if (addr == 24'h200004) begin
            rdata = {27'd0, claim0};
        end else if (addr == 24'h201000) begin
            rdata = {29'd0, thresh1};
        end else if (addr == 24'h201004) begin
            rdata = {27'd0, claim1};
        end
    end
endmodule

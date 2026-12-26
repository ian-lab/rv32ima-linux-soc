// rv_clint.v - CLINT (Core-Local Interruptor) for the RV32IMA SoC
// Register map (standard SiFive CLINT layout, 64 KB window):
//   0x0000        msip      (1 word, bit0 drives irq_msip)
//   0x4000/0x4004 mtimecmp  (64-bit compare, two 32-bit halves)
//   0xBFF8/0xBFFC mtime     (64-bit counter, increments every cycle)
module rv_clint (
    input  wire        clk,
    input  wire        rst,
    input  wire [15:0] addr,
    input  wire        we,
    input  wire [3:0]  be,
    input  wire [31:0] wdata,
    output reg  [31:0] rdata,
    output wire        irq_msip,
    output wire        irq_mtip,
    output wire [63:0] mtime_o
);
    reg [63:0] mtime;
    reg [63:0] mtimecmp;
    reg        msip;

    assign mtime_o  = mtime;
    assign irq_msip = msip;
    assign irq_mtip = (mtime >= mtimecmp);

    always @(posedge clk) begin
        if (rst) begin
            mtime    <= 64'd0;
            mtimecmp <= 64'hFFFF_FFFF_FFFF_FFFF;
            msip     <= 1'b0;
        end else begin
            mtime <= mtime + 64'd1;
            if (we) begin
                if (addr == 16'h0000 && be[0])
                    msip <= wdata[0];
                if (addr == 16'h4000) begin
                    if (be[0]) mtimecmp[7:0]   <= wdata[7:0];
                    if (be[1]) mtimecmp[15:8]  <= wdata[15:8];
                    if (be[2]) mtimecmp[23:16] <= wdata[23:16];
                    if (be[3]) mtimecmp[31:24] <= wdata[31:24];
                end
                if (addr == 16'h4004) begin
                    if (be[0]) mtimecmp[39:32] <= wdata[7:0];
                    if (be[1]) mtimecmp[47:40] <= wdata[15:8];
                    if (be[2]) mtimecmp[55:48] <= wdata[23:16];
                    if (be[3]) mtimecmp[63:56] <= wdata[31:24];
                end
                if (addr == 16'hBFF8) begin
                    if (be[0]) mtime[7:0]   <= wdata[7:0];
                    if (be[1]) mtime[15:8]  <= wdata[15:8];
                    if (be[2]) mtime[23:16] <= wdata[23:16];
                    if (be[3]) mtime[31:24] <= wdata[31:24];
                end
                if (addr == 16'hBFFC) begin
                    if (be[0]) mtime[39:32] <= wdata[7:0];
                    if (be[1]) mtime[47:40] <= wdata[15:8];
                    if (be[2]) mtime[55:48] <= wdata[23:16];
                    if (be[3]) mtime[63:56] <= wdata[31:24];
                end
            end
        end
    end

    always @(*) begin
        case (addr)
            16'h0000: rdata = {31'd0, msip};
            16'h4000: rdata = mtimecmp[31:0];
            16'h4004: rdata = mtimecmp[63:32];
            16'hBFF8: rdata = mtime[31:0];
            16'hBFFC: rdata = mtime[63:32];
            default:  rdata = 32'd0;
        endcase
    end
endmodule

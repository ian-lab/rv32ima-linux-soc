// rv_soc.v - minimal RV32IMA Linux SoC
// Address map:
//   0x0000_0000 - 0x0000_FFFF  Boot ROM (64 KB, read-only)
//   0x0010_0000 - 0x0010_00FF  sifive,test1 syscon (finish / reset)
//   0x0200_0000 - 0x0200_FFFF  CLINT (msip, mtimecmp, mtime)
//   0x0C00_0000 - 0x0FFF_FFFF  PLIC (31 sources, M + S contexts)
//   0x1000_0000 - 0x1000_00FF  UART 16550A (IRQ 10)
//   0x8000_0000 - 0x81FF_FFFF  RAM (32 MB)
`include "rv_defs.vh"

module rv_soc #(
    parameter [31:0]  RESET_VEC = 32'h0000_0000,
    parameter integer RAM_AW    = 25
) (
    input  wire        clk,
    input  wire        rst,

    // UART
    output wire        uart_tx_vld,
    output wire [7:0]  uart_tx_data,
    input  wire        uart_rx_vld,
    input  wire [7:0]  uart_rx_data,

    // sifive,test1
    output wire        test_finish,
    output wire [1:0]  test_code,

    // Debug
    output wire [31:0] dbg_pc,
    output wire        dbg_trap
);
    localparam integer RAM_WORDS = 1 << (RAM_AW - 2);
    localparam integer ROM_WORDS = 16384; // 64 KB

    // ------------------------------------------------------------------
    // Core interconnect
    // ------------------------------------------------------------------
    wire [31:0] imem_addr;
    wire [31:0] imem_rdata;
    wire [31:0] dmem_addr;
    wire [31:0] dmem_wdata;
    wire [31:0] dmem_rdata;
    wire [3:0]  dmem_be;
    wire        dmem_we;
    wire        dmem_re;

    wire        irq_msip, irq_mtip, irq_meip, irq_seip;
    wire [63:0] mtime;

    rv_core #(.RESET_VEC(RESET_VEC)) u_core (
        .clk         (clk),
        .rst         (rst),
        .imem_addr   (imem_addr),
        .imem_rdata  (imem_rdata),
        .dmem_addr   (dmem_addr),
        .dmem_wdata  (dmem_wdata),
        .dmem_be     (dmem_be),
        .dmem_we     (dmem_we),
        .dmem_re     (dmem_re),
        .dmem_rdata  (dmem_rdata),
        .irq_msip    (irq_msip),
        .irq_mtip    (irq_mtip),
        .irq_meip    (irq_meip),
        .irq_seip    (irq_seip),
        .mtime_i     (mtime),
        .dbg_pc      (dbg_pc),
        .dbg_trap    (dbg_trap)
    );

    // ------------------------------------------------------------------
    // Address decode
    // ------------------------------------------------------------------
    wire sel_ram   = (dmem_addr[31:25] == 7'b1000000);
    wire sel_rom   = (dmem_addr[31:16] == 16'h0000);
    wire sel_test  = (dmem_addr[31:8]  == 24'h001000);
    wire sel_clint = (dmem_addr[31:16] == 16'h0200);
    wire sel_plic  = (dmem_addr[31:24] == 8'h0C);
    wire sel_uart  = (dmem_addr[31:8]  == 24'h100000);

    wire if_ram    = (imem_addr[31:25] == 7'b1000000);
    wire if_rom    = (imem_addr[31:16] == 16'h0000);

    // ------------------------------------------------------------------
    // RAM (32 MB) and Boot ROM (64 KB)
    // ------------------------------------------------------------------
    reg [31:0] ram [0:RAM_WORDS-1];
    reg [31:0] rom [0:ROM_WORDS-1];

    wire [31:0] ram_iword = ram[imem_addr[RAM_AW-1:2]];
    wire [31:0] ram_dword = ram[dmem_addr[RAM_AW-1:2]];
    wire [31:0] rom_iword = rom[imem_addr[15:2]];
    wire [31:0] rom_dword = rom[dmem_addr[15:2]];

    wire [RAM_AW-3:0] ram_waddr = dmem_addr[RAM_AW-1:2];

    always @(posedge clk) begin
        if (sel_ram && dmem_we) begin
            if (dmem_be[0]) ram[ram_waddr][7:0]   <= dmem_wdata[7:0];
            if (dmem_be[1]) ram[ram_waddr][15:8]  <= dmem_wdata[15:8];
            if (dmem_be[2]) ram[ram_waddr][23:16] <= dmem_wdata[23:16];
            if (dmem_be[3]) ram[ram_waddr][31:24] <= dmem_wdata[31:24];
        end
    end

    assign imem_rdata = if_ram ? ram_iword :
                        if_rom ? rom_iword : 32'd0;

    // ------------------------------------------------------------------
    // CLINT
    // ------------------------------------------------------------------
    wire [31:0] clint_rdata;
    rv_clint u_clint (
        .clk       (clk),
        .rst       (rst),
        .addr      (dmem_addr[15:0]),
        .we        (sel_clint && dmem_we),
        .be        (dmem_be),
        .wdata     (dmem_wdata),
        .rdata     (clint_rdata),
        .irq_msip  (irq_msip),
        .irq_mtip  (irq_mtip),
        .mtime_o   (mtime)
    );

    // ------------------------------------------------------------------
    // PLIC (UART is interrupt source 10)
    // ------------------------------------------------------------------
    wire [31:0] plic_rdata;
    wire [31:0] plic_src = 32'h0000_0400; // bit 10 = UART
    wire        uart_irq;

    rv_plic u_plic (
        .clk      (clk),
        .rst      (rst),
        .addr     (dmem_addr[23:0]),
        .we       (sel_plic && dmem_we),
        .re       (sel_plic && dmem_re),
        .be       (dmem_be),
        .wdata    (dmem_wdata),
        .rdata    (plic_rdata),
        .src      (plic_src & {32{uart_irq}}),
        .irq_meip (irq_meip),
        .irq_seip (irq_seip)
    );

    // ------------------------------------------------------------------
    // UART 16550A
    // ------------------------------------------------------------------
    wire [31:0] uart_rdata;
    rv_uart u_uart (
        .clk     (clk),
        .rst     (rst),
        .addr    (dmem_addr[7:0]),
        .we      (sel_uart && dmem_we),
        .re      (sel_uart && dmem_re),
        .be      (dmem_be),
        .wdata   (dmem_wdata),
        .rdata   (uart_rdata),
        .rx_vld  (uart_rx_vld),
        .rx_data (uart_rx_data),
        .tx_busy (1'b0),
        .tx_vld  (uart_tx_vld),
        .tx_data (uart_tx_data),
        .irq     (uart_irq)
    );

    // ------------------------------------------------------------------
    // sifive,test1 (finish / reset)
    // ------------------------------------------------------------------
    reg       test_finish_q;
    reg [1:0] test_code_q;
    assign test_finish = test_finish_q;
    assign test_code   = test_code_q;

    always @(posedge clk) begin
        if (rst) begin
            test_finish_q <= 1'b0;
            test_code_q   <= 2'd0;
        end else if (sel_test && dmem_we && (dmem_addr[7:2] == 6'd0)) begin
            case (dmem_wdata[15:0])
                16'h5555: begin test_finish_q <= 1'b1; test_code_q <= 2'd0; end
                16'h3333: begin test_finish_q <= 1'b1; test_code_q <= 2'd1; end
                16'h7777: begin test_finish_q <= 1'b1; test_code_q <= 2'd2; end
                default: ;
            endcase
        end
    end

    // ------------------------------------------------------------------
    // Read data mux
    // ------------------------------------------------------------------
    assign dmem_rdata = sel_ram   ? ram_dword  :
                        sel_clint ? clint_rdata :
                        sel_plic  ? plic_rdata :
                        sel_uart  ? uart_rdata :
                        sel_rom   ? rom_dword  : 32'd0;

    // dmem_re is only consumed by side-effect peripherals
    wire unused_ok = &{1'b0, dmem_re, sel_test};
endmodule

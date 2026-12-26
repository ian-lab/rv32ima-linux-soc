// rv_soc_zynq.v - self-developed RV32IMA Linux SoC for the Zynq-7020 PL.
//
// Address map (RISC-V physical):
//   0x0000_0000 - 0x0000_0FFF  Boot ROM (4 KB BRAM, initialized from bootrom.mem)
//   0x0010_0000 - 0x0010_00FF  sifive,test1 syscon (finish / reset)
//   0x0200_0000 - 0x0200_FFFF  CLINT (msip, mtimecmp, mtime)
//   0x0C00_0000 - 0x0FFF_FFFF  PLIC (31 sources, M + S contexts)
//   0x1000_0000 - 0x1000_00FF  UART 16550A (IRQ 10)
//   0x8000_0000 - 0x81FF_FFFF  RAM (32 MB) -> AXI4 master -> PS DDR at DDR_BASE
//
// The core runs on a gated clock; rv_cache stalls it on cache misses / AXI
// waits and presents a zero-wait interface to the core.
`include "rv_defs.vh"

module rv_soc_zynq #(
    parameter [31:0]  DDR_BASE     = 32'h1000_0000,
    parameter integer SERIAL_PHY   = 0,
    parameter integer CLKS_PER_BIT = 434,
    parameter integer ROM_AW       = 12
) (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        start_i,

    // UART (parallel side, used in simulation when SERIAL_PHY=0)
    output wire        uart_tx_vld,
    output wire [7:0]  uart_tx_data,
    input  wire        uart_rx_vld,
    input  wire [7:0]  uart_rx_data,

    // UART serial pins (used on board when SERIAL_PHY=1)
    output wire        uart_txd,
    input  wire        uart_rxd,

    // sifive,test1
    output wire        test_finish,
    output wire [1:0]  test_code,

    // Debug
    output wire [31:0] dbg_pc,
    output wire        dbg_trap,
    output wire [31:0] dbg_uart,
    output wire [31:0] dbg_plic,

    // AXI4 master (32-bit)
    output wire [31:0] m_axi_awaddr,
    output wire [7:0]  m_axi_awlen,
    output wire [2:0]  m_axi_awsize,
    output wire [1:0]  m_axi_awburst,
    output wire [3:0]  m_axi_awid,
    output wire        m_axi_awvalid,
    input  wire        m_axi_awready,
    output wire [31:0] m_axi_wdata,
    output wire [3:0]  m_axi_wstrb,
    output wire        m_axi_wlast,
    output wire        m_axi_wvalid,
    input  wire        m_axi_wready,
    input  wire [1:0]  m_axi_bresp,
    input  wire        m_axi_bvalid,
    output wire        m_axi_bready,
    output wire [31:0] m_axi_araddr,
    output wire [7:0]  m_axi_arlen,
    output wire [2:0]  m_axi_arsize,
    output wire [1:0]  m_axi_arburst,
    output wire [3:0]  m_axi_arid,
    output wire        m_axi_arvalid,
    input  wire        m_axi_arready,
    input  wire [31:0] m_axi_rdata,
    input  wire [1:0]  m_axi_rresp,
    input  wire        m_axi_rlast,
    input  wire        m_axi_rvalid,
    output wire        m_axi_rready
);
    localparam integer ROM_WORDS = 1 << (ROM_AW - 2);

    // ------------------------------------------------------------------
    // Reset synchronizer
    // ------------------------------------------------------------------
    reg [1:0] rst_sync = 2'b11;
    always @(posedge clk) rst_sync <= {rst_sync[0], ~rst_n};
    wire rst_pl   = rst_sync[1];
    wire rst_core = rst_pl | ~start_i;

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
    wire        ptw_re, ptw_we;
    wire        sel_gate;
    wire        cache_ptw_re;

    wire        irq_msip, irq_mtip, irq_meip, irq_seip;
    wire [63:0] mtime;

    wire        core_ce;
    wire        test_finish_q;
    wire [1:0]  test_code_q;

    // Core clock gate: running during reset, frozen after shutdown
    wire core_clk_en = rst_core ? 1'b1 :
                       (test_finish_q ? 1'b0 : core_ce);
    wire core_clk;
    rv_clk_gate u_cg (.clk(clk), .en(core_clk_en), .gclk(core_clk));

    rv_core #(.RESET_VEC(32'h0000_0000)) u_core (
        .clk         (core_clk),
        .rst         (rst_core),
        .imem_addr   (imem_addr),
        .imem_rdata  (imem_rdata),
        .dmem_addr   (dmem_addr),
        .dmem_wdata  (dmem_wdata),
        .dmem_be     (dmem_be),
        .dmem_we     (dmem_we),
        .dmem_re     (dmem_re),
        .dmem_rdata  (dmem_rdata),
        .ptw_re      (ptw_re),
        .ptw_we      (ptw_we),
        .irq_msip    (irq_msip),
        .irq_mtip    (irq_mtip),
        .irq_meip    (irq_meip),
        .irq_seip    (irq_seip),
        .mtime_i     (mtime),
        .dbg_pc      (dbg_pc),
        .dbg_trap    (dbg_trap)
    );

    // Peripheral strobes only take effect in cycles where the core advances
    wire core_run = core_ce && !rst_core && !test_finish_q;

    // ------------------------------------------------------------------
    // Address decode
    // ------------------------------------------------------------------
    wire d_ram    = (dmem_addr[31:25] == 7'b1000000);
    wire i_ram    = (imem_addr[31:25] == 7'b1000000);
    wire sel_rom  = (dmem_addr[31:ROM_AW] == 0);
    wire if_rom   = (imem_addr[31:ROM_AW] == 0);
    wire sel_test = (dmem_addr[31:8]  == 24'h001000);
    wire sel_clint= (dmem_addr[31:16] == 16'h0200);
    wire sel_plic = (dmem_addr[31:24] == 8'h0C);
    wire sel_uart = (dmem_addr[31:8]  == 24'h100000);

    // ------------------------------------------------------------------
    // Boot ROM (4 KB BRAM)
    // ------------------------------------------------------------------
    reg [31:0] rom [0:ROM_WORDS-1];
`ifdef SYNTHESIS
    initial $readmemh("bootrom.mem", rom);
`endif
    wire [31:0] rom_iword = rom[imem_addr[ROM_AW-1:2]];
    wire [31:0] rom_dword = rom[dmem_addr[ROM_AW-1:2]];

    // ------------------------------------------------------------------
    // Cache + AXI master
    // ------------------------------------------------------------------
    wire [31:0] cache_imem_rdata;
    wire [31:0] cache_dmem_rdata;

    // ------------------------------------------------------------------
    // Uncached boot-gate window: 0x81FF_FF00 - 0x81FF_FFFF
    //
    // The PS loader writes a "go" magic word into DDR (0x11FF_FF00 on the
    // AXI/DDR side) once the RISC-V images are in place.  The boot ROM polls
    // that word.  It must NOT be served from the D-cache, so loads from this
    // 256-byte window are routed through the cache's uncached PTW read path
    // (single-beat AXI read, no cache fill).  This releases the RISC-V core
    // without any PS->PL GP0 transaction (the GP0 control slave stays as an
    // optional status interface only).
    // ------------------------------------------------------------------
    assign sel_gate = (dmem_addr[31:8] == 24'h81FFFF);
    assign cache_ptw_re = ptw_re | (sel_gate & dmem_re & ~dmem_we);

    rv_cache #(.DDR_BASE(DDR_BASE)) u_cache (
        .clk            (clk),
        .rst            (rst_core),
        .imem_addr      (imem_addr),
        .imem_rdata_ram (cache_imem_rdata),
        .dmem_addr      (dmem_addr),
        .dmem_wdata     (dmem_wdata),
        .dmem_be        (dmem_be),
        .dmem_we        (dmem_we),
        .dmem_re        (dmem_re),
        .ptw_re         (cache_ptw_re),
        .ptw_we         (ptw_we),
        .dmem_rdata_ram (cache_dmem_rdata),
        .core_ce        (core_ce),
        .m_axi_awaddr   (m_axi_awaddr),
        .m_axi_awlen    (m_axi_awlen),
        .m_axi_awsize   (m_axi_awsize),
        .m_axi_awburst  (m_axi_awburst),
        .m_axi_awid     (m_axi_awid),
        .m_axi_awvalid  (m_axi_awvalid),
        .m_axi_awready  (m_axi_awready),
        .m_axi_wdata    (m_axi_wdata),
        .m_axi_wstrb    (m_axi_wstrb),
        .m_axi_wlast    (m_axi_wlast),
        .m_axi_wvalid   (m_axi_wvalid),
        .m_axi_wready   (m_axi_wready),
        .m_axi_bresp    (m_axi_bresp),
        .m_axi_bvalid   (m_axi_bvalid),
        .m_axi_bready   (m_axi_bready),
        .m_axi_araddr   (m_axi_araddr),
        .m_axi_arlen    (m_axi_arlen),
        .m_axi_arsize   (m_axi_arsize),
        .m_axi_arburst  (m_axi_arburst),
        .m_axi_arid     (m_axi_arid),
        .m_axi_arvalid  (m_axi_arvalid),
        .m_axi_arready  (m_axi_arready),
        .m_axi_rdata    (m_axi_rdata),
        .m_axi_rresp    (m_axi_rresp),
        .m_axi_rlast    (m_axi_rlast),
        .m_axi_rvalid   (m_axi_rvalid),
        .m_axi_rready   (m_axi_rready)
    );

    assign imem_rdata = i_ram ? cache_imem_rdata :
                        if_rom ? rom_iword : 32'd0;

    // ------------------------------------------------------------------
    // CLINT
    // ------------------------------------------------------------------
    wire [31:0] clint_rdata;
    rv_clint u_clint (
        .clk       (clk),
        .rst       (rst_pl),
        .addr      (dmem_addr[15:0]),
        .we        (sel_clint && dmem_we && core_run),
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
        .rst      (rst_pl),
        .addr     (dmem_addr[23:0]),
        .we       (sel_plic && dmem_we && core_run),
        .re       (sel_plic && dmem_re && core_run),
        .be       (dmem_be),
        .wdata    (dmem_wdata),
        .rdata    (plic_rdata),
        .src      (plic_src & {32{uart_irq}}),
        .irq_meip (irq_meip),
        .irq_seip (irq_seip),
        .dbg      (dbg_plic)
    );

    // ------------------------------------------------------------------
    // UART 16550A (+ optional serial PHY)
    // ------------------------------------------------------------------
    wire [31:0] uart_rdata;
    wire        uart_tx_vld_i;
    wire [7:0]  uart_tx_data_i;
    wire        uart_rx_vld_i;
    wire [7:0]  uart_rx_data_i;
    wire        uart_phy_busy;
    wire [31:0] uart_dbg_i;
    wire [1:0]  phy_dbg;
    // UART debug word: [31:30]={rx_vld, rx_in} from the serial PHY (0 in sim)
    assign dbg_uart = {phy_dbg, uart_dbg_i[29:0]};

    rv_uart u_uart (
        .clk     (clk),
        .rst     (rst_pl),
        .addr    (dmem_addr[7:0]),
        .we      (sel_uart && dmem_we && core_run),
        .re      (sel_uart && dmem_re && core_run),
        .be      (dmem_be),
        .wdata   (dmem_wdata),
        .rdata   (uart_rdata),
        .rx_vld  (uart_rx_vld_i),
        .rx_data (uart_rx_data_i),
        .tx_busy (uart_phy_busy),
        .tx_vld  (uart_tx_vld_i),
        .tx_data (uart_tx_data_i),
        .irq     (uart_irq),
        .dbg     (uart_dbg_i)
    );

    generate
        if (SERIAL_PHY == 0) begin : g_sim
            assign uart_tx_vld    = uart_tx_vld_i;
            assign uart_tx_data   = uart_tx_data_i;
            assign uart_rx_vld_i  = uart_rx_vld;
            assign uart_rx_data_i = uart_rx_data;
            assign uart_txd       = 1'b1;
            assign uart_phy_busy  = 1'b0;
            assign phy_dbg        = 2'b00;
        end else begin : g_phy
            rv_uart_phy #(.CLKS_PER_BIT(CLKS_PER_BIT)) u_phy (
                .clk     (clk),
                .rst     (rst_pl),
                .tx_vld  (uart_tx_vld_i),
                .tx_data (uart_tx_data_i),
                .tx_busy (uart_phy_busy),
                .rx_vld  (uart_rx_vld_i),
                .rx_data (uart_rx_data_i),
                .txd     (uart_txd),
                .rxd     (uart_rxd),
                .dbg     (phy_dbg)
            );
            assign uart_tx_vld  = 1'b0;
            assign uart_tx_data = 8'd0;
        end
    endgenerate

    // ------------------------------------------------------------------
    // sifive,test1 (finish / reset)
    // ------------------------------------------------------------------
    reg       test_finish_r;
    reg [1:0] test_code_r;
    assign test_finish_q = test_finish_r;
    assign test_code_q   = test_code_r;
    assign test_finish   = test_finish_r;
    assign test_code     = test_code_r;

    always @(posedge clk) begin
        if (rst_pl) begin
            test_finish_r <= 1'b0;
            test_code_r   <= 2'd0;
        end else if (sel_test && dmem_we && core_run && (dmem_addr[7:2] == 6'd0)) begin
            case (dmem_wdata[15:0])
                16'h5555: begin test_finish_r <= 1'b1; test_code_r <= 2'd0; end
                16'h3333: begin test_finish_r <= 1'b1; test_code_r <= 2'd1; end
                16'h7777: begin test_finish_r <= 1'b1; test_code_r <= 2'd2; end
                default: ;
            endcase
        end
    end

    // ------------------------------------------------------------------
    // Read data mux
    // ------------------------------------------------------------------
    assign dmem_rdata = sel_gate ? cache_dmem_rdata :
                        d_ram ? cache_dmem_rdata :
                        sel_clint ? clint_rdata :
                        sel_plic  ? plic_rdata :
                        sel_uart  ? uart_rdata :
                        sel_rom   ? rom_dword : 32'd0;

    wire unused_ok = &{1'b0, uart_rxd, dmem_re};
endmodule

// rv_cache.v - I/D cache + posted write buffer + AXI4 master for the Zynq port.
//
// The core runs on a gated clock (rv_clk_gate) and still sees a zero-wait
// memory interface.  core_ce is deasserted while a cache line is being
// fetched, a page-table walker access is in flight, or the write buffer is
// full.
//
// Caches: I-cache 8 KB direct-mapped, 16-byte lines (4 words);
//         D-cache 32 KB direct-mapped, 16-byte lines (4 words).
//   I-cache: read-only, snooped (invalidated/updated) on stores and PTW writes.
//   D-cache: write-through, no write-allocate, direct-mapped.
// Page-table walker accesses bypass the caches (uncached AXI single beats)
// and invalidate matching cache lines after a PTE write (A/D update).
//
// Write buffer: 8-entry FIFO of posted writes.  A store commits into the
// FIFO in one cycle; the AXI master drains the FIFO with posted write
// transactions (AW/W only, B responses are counted and collected in the
// background).  The core only stalls when the FIFO is full.  Cache fills and
// page-table accesses are ordered against pending writes by comparing line
// addresses, so a read never overtakes a pending write to the same line.
`include "rv_defs.vh"

module rv_cache #(
    parameter [31:0] DDR_BASE = 32'h1000_0000
) (
    input  wire        clk,
    input  wire        rst,

    // Core instruction fetch
    input  wire [31:0] imem_addr,
    output wire [31:0] imem_rdata_ram,

    // Core data access
    input  wire [31:0] dmem_addr,
    input  wire [31:0] dmem_wdata,
    input  wire [3:0]  dmem_be,
    input  wire        dmem_we,
    input  wire        dmem_re,
    input  wire        ptw_re,
    input  wire        ptw_we,
    output wire [31:0] dmem_rdata_ram,
    output wire        core_ce,

    // AXI4 master (32-bit data)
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
    localparam integer LINES = 512;      // I-cache: 512 lines x 16 B = 8 KB
    localparam integer WORDS = 2048;     // I-cache words
    localparam integer DLINES = 2048;    // D-cache: 2048 lines x 16 B = 32 KB
    localparam integer DWORDS = 8192;    // D-cache words (4 words/line)
    localparam integer WB_DEPTH = 8;     // write buffer entries / outstanding writes

    // ------------------------------------------------------------------
    // Cache storage
    // ------------------------------------------------------------------
    reg [31:0] ic_data [0:WORDS-1];
    reg [18:0] ic_tag  [0:LINES-1];
    reg [LINES-1:0] ic_valid;

    reg [31:0] dc_data [0:DWORDS-1];
    reg [16:0] dc_tag  [0:DLINES-1];
    reg [DLINES-1:0] dc_valid;

    wire i_ram = (imem_addr[31:25] == 7'b1000000);
    wire d_ram = (dmem_addr[31:25] == 7'b1000000);

    wire [8:0]  i_idx = imem_addr[12:4];
    wire [1:0]  i_wd  = imem_addr[3:2];
    wire [18:0] i_tag = imem_addr[31:13];
    wire [31:0] ic_word = ic_data[{i_idx, i_wd}];
    wire        i_hit = i_ram && ic_valid[i_idx] && (ic_tag[i_idx] == i_tag);

    wire [10:0] d_idx = dmem_addr[14:4];
    wire [1:0]  d_wd  = dmem_addr[3:2];
    wire [16:0] d_tag = dmem_addr[31:15];
    wire        d_hit = d_ram && dc_valid[d_idx] && (dc_tag[d_idx] == d_tag);
    wire [12:0] d_hit_addr = {d_idx, d_wd};
    wire [31:0] dc_word = dc_data[d_hit_addr];

    // ------------------------------------------------------------------
    // Write buffer FIFO (shift register, entry 0 is the oldest)
    // ------------------------------------------------------------------
    reg [31:0] wb_addr_q [0:WB_DEPTH-1];
    reg [31:0] wb_data_q [0:WB_DEPTH-1];
    reg [3:0]  wb_strb_q [0:WB_DEPTH-1];
    reg [3:0]  wb_cnt;
    wire wb_empty = (wb_cnt == 4'd0);
    wire wb_full  = (wb_cnt == 4'd8);

    // 16 B line addresses of posted writes whose B response is still outstanding
    reg [27:0] ow_line_q [0:WB_DEPTH-1];
    reg [3:0]  ow_cnt;

    // ------------------------------------------------------------------
    // Control FSM / AXI engine state
    // ------------------------------------------------------------------
    localparam [2:0] C_RUN = 3'd0, C_IFILL = 3'd1, C_DFILL = 3'd2,
                     C_PTWR = 3'd3, C_PTWW = 3'd4;
    localparam [2:0] A_IDLE = 3'd0, A_AR = 3'd1, A_R = 3'd2,
                     A_AW = 3'd3, A_W = 3'd4, A_B = 3'd5;
    localparam [2:0] K_NONE = 3'd0, K_WB = 3'd1, K_IFILL = 3'd2,
                     K_DFILL = 3'd3, K_PTWR = 3'd4, K_PTWW = 3'd5;

    reg [2:0]  cstate;
    reg [31:0] ifill_addr, dfill_addr, ptw_addr_q, ptw_wdata_q;
    reg        ptw_served, ptw_wr_served, snoop_done;

    reg [2:0]  astate;
    reg [2:0]  op_kind;
    reg [31:0] op_addr;
    reg [2:0]  op_beat;
    reg [31:0] op_wdata;
    reg [3:0]  op_wstrb;
    reg [31:0] ptw_rdata;

    // Does any pending write (FIFO or outstanding) target the same 16 B line?
    function wb_conflict;
        input [31:0] a;
        integer k;
        reg hit;
        begin
            hit = 1'b0;
            for (k = 0; k < WB_DEPTH; k = k + 1) begin
                if ((k < wb_cnt) && (wb_addr_q[k][31:4] == a[31:4]))
                    hit = 1'b1;
                if ((k < ow_cnt) && (ow_line_q[k] == a[31:4]))
                    hit = 1'b1;
            end
            wb_conflict = hit;
        end
    endfunction

    // ------------------------------------------------------------------
    // Request classification (combinational)
    // ------------------------------------------------------------------
    wire ptw_rd_req = ptw_re && !ptw_served;
    wire ptw_wr_req = ptw_we && !ptw_wr_served;

    wire d_is_store = dmem_we && !ptw_we;
    wire d_is_load  = dmem_re && !ptw_re;
    wire d_ram_store = d_is_store && d_ram;
    wire d_ram_load  = d_is_load && d_ram;

    wire d_need_fill = d_ram_load && !d_hit;
    wire d_wb_wait   = d_ram_store && wb_full;
    wire snoop_hit_i = d_ram_store && i_hit &&
                       (dmem_addr[31:4] == imem_addr[31:4]);
    wire snoop_wait  = snoop_hit_i && !snoop_done;
    wire i_need_fill = i_ram && !i_hit;

    wire run_stall = ptw_rd_req || ptw_wr_req || d_need_fill ||
                     d_wb_wait || snoop_wait || i_need_fill;

    assign core_ce = (cstate == C_RUN) && !run_stall;

    wire snoop_do = (cstate == C_RUN) && !core_ce &&
                    !ptw_wr_req && !ptw_rd_req && snoop_wait;

    // Stores are write-through with no write-allocate: a store hit updates
    // the D-cache line, a store miss goes straight to the write buffer.
    wire store_commit = core_ce && d_ram_store;
    wire store_dc_we  = store_commit && d_hit;

    // ------------------------------------------------------------------
    // AXI handshake / completion
    // ------------------------------------------------------------------
    wire r_fire = (astate == A_R) && m_axi_rvalid && m_axi_rready;
    wire b_fire = (astate == A_B) && m_axi_bvalid && m_axi_bready;

    wire ptw_rd_done = r_fire && m_axi_rlast && (op_kind == K_PTWR);
    wire ptw_wr_done = b_fire && (op_kind == K_PTWW);
    wire ifill_done  = r_fire && m_axi_rlast && (op_kind == K_IFILL);
    wire dfill_done  = r_fire && m_axi_rlast && (op_kind == K_DFILL);

    // Posted write bookkeeping: pop the FIFO when the AXI engine picks the
    // entry up, and pop the outstanding-address FIFO on each B response.
    wire read_busy = (cstate == C_PTWR) || (cstate == C_PTWW) ||
                     (cstate == C_IFILL) || (cstate == C_DFILL);
    wire wb_pop    = (astate == A_IDLE) && !read_busy && !wb_empty &&
                     (ow_cnt < 4'd8);
    wire ow_pop    = m_axi_bvalid && m_axi_bready && (ow_cnt != 4'd0);

    // ------------------------------------------------------------------
    // Control FSM
    // ------------------------------------------------------------------
    always @(posedge clk) begin
        if (rst) begin
            cstate        <= C_RUN;
            ptw_served    <= 1'b0;
            ptw_wr_served <= 1'b0;
            snoop_done    <= 1'b0;
            ifill_addr    <= 32'd0;
            dfill_addr    <= 32'd0;
            ptw_addr_q    <= 32'd0;
            ptw_wdata_q   <= 32'd0;
        end else begin
            case (cstate)
                C_RUN: begin
                    if (core_ce) begin
                        snoop_done    <= 1'b0;
                        ptw_served    <= 1'b0;
                        ptw_wr_served <= 1'b0;
                    end else begin
                        if (ptw_wr_req) begin
                            // PTE writes wait until all posted writes are
                            // fully acknowledged (they share AXI ID 0).
                            if (wb_empty && (ow_cnt == 4'd0)) begin
                                cstate      <= C_PTWW;
                                ptw_addr_q  <= dmem_addr;
                                ptw_wdata_q <= dmem_wdata;
                            end
                        end else if (ptw_rd_req) begin
                            if (!wb_conflict(dmem_addr)) begin
                                cstate     <= C_PTWR;
                                ptw_addr_q <= dmem_addr;
                            end
                        end else if (snoop_do) begin
                            snoop_done <= 1'b1;
                        end else if (d_need_fill) begin
                            if (!wb_conflict(dmem_addr)) begin
                                cstate     <= C_DFILL;
                                dfill_addr <= dmem_addr;
                            end
                        end else if (d_wb_wait) begin
                            // stay in C_RUN until the write buffer drains
                        end else if (i_need_fill) begin
                            if (!wb_conflict(imem_addr)) begin
                                cstate     <= C_IFILL;
                                ifill_addr <= imem_addr;
                            end
                        end
                    end
                end
                C_PTWR: if (ptw_rd_done) begin
                    ptw_served <= 1'b1;
                    cstate     <= C_RUN;
                end
                C_PTWW: if (ptw_wr_done) begin
                    ptw_wr_served <= 1'b1;
                    cstate        <= C_RUN;
                end
                C_IFILL: if (ifill_done) cstate <= C_RUN;
                C_DFILL: if (dfill_done) cstate <= C_RUN;
                default: cstate <= C_RUN;
            endcase
        end
    end

    // ------------------------------------------------------------------
    // Write buffer FIFO update
    // ------------------------------------------------------------------
    integer wi;
    always @(posedge clk) begin
        if (rst) begin
            wb_cnt <= 4'd0;
            for (wi = 0; wi < WB_DEPTH; wi = wi + 1) begin
                wb_addr_q[wi] <= 32'd0;
                wb_data_q[wi] <= 32'd0;
                wb_strb_q[wi] <= 4'd0;
            end
        end else begin
            if (wb_pop) begin
                for (wi = 0; wi < WB_DEPTH - 1; wi = wi + 1) begin
                    wb_addr_q[wi] <= wb_addr_q[wi + 1];
                    wb_data_q[wi] <= wb_data_q[wi + 1];
                    wb_strb_q[wi] <= wb_strb_q[wi + 1];
                end
            end
            if (store_commit) begin
                if (wb_pop) begin
                    wb_addr_q[wb_cnt - 4'd1] <= dmem_addr;
                    wb_data_q[wb_cnt - 4'd1] <= dmem_wdata;
                    wb_strb_q[wb_cnt - 4'd1] <= dmem_be;
                end else begin
                    wb_addr_q[wb_cnt] <= dmem_addr;
                    wb_data_q[wb_cnt] <= dmem_wdata;
                    wb_strb_q[wb_cnt] <= dmem_be;
                end
            end
            wb_cnt <= wb_cnt + (store_commit ? 4'd1 : 4'd0)
                             - (wb_pop ? 4'd1 : 4'd0);
        end
    end

    // Outstanding posted-write line address FIFO
    integer oi;
    always @(posedge clk) begin
        if (rst) begin
            ow_cnt <= 4'd0;
            for (oi = 0; oi < WB_DEPTH; oi = oi + 1)
                ow_line_q[oi] <= 28'd0;
        end else begin
            if (ow_pop) begin
                for (oi = 0; oi < WB_DEPTH - 1; oi = oi + 1)
                    ow_line_q[oi] <= ow_line_q[oi + 1];
            end
            if (wb_pop) begin
                if (ow_pop)
                    ow_line_q[ow_cnt - 4'd1] <= wb_addr_q[0][31:4];
                else
                    ow_line_q[ow_cnt] <= wb_addr_q[0][31:4];
            end
            ow_cnt <= ow_cnt + (wb_pop ? 4'd1 : 4'd0)
                             - (ow_pop ? 4'd1 : 4'd0);
        end
    end

    // ------------------------------------------------------------------
    // AXI engine
    // ------------------------------------------------------------------
    always @(posedge clk) begin
        if (rst) begin
            astate   <= A_IDLE;
            op_kind  <= K_NONE;
            op_addr  <= 32'd0;
            op_beat  <= 3'd0;
            op_wdata <= 32'd0;
            op_wstrb <= 4'd0;
            ptw_rdata<= 32'd0;
        end else begin
            case (astate)
                A_IDLE: begin
                    if (cstate == C_PTWR) begin
                        astate   <= A_AR;
                        op_kind  <= K_PTWR;
                        op_addr  <= ptw_addr_q;
                        op_beat  <= 3'd0;
                    end else if (cstate == C_PTWW) begin
                        astate   <= A_AW;
                        op_kind  <= K_PTWW;
                        op_addr  <= ptw_addr_q;
                        op_wdata <= ptw_wdata_q;
                        op_wstrb <= 4'hF;
                    end else if (cstate == C_IFILL) begin
                        astate   <= A_AR;
                        op_kind  <= K_IFILL;
                        op_addr  <= {ifill_addr[31:4], 4'b0000};
                        op_beat  <= 3'd0;
                    end else if (cstate == C_DFILL) begin
                        astate   <= A_AR;
                        op_kind  <= K_DFILL;
                        op_addr  <= {dfill_addr[31:4], 4'b0000};
                        op_beat  <= 3'd0;
                    end else if (wb_pop) begin
                        astate   <= A_AW;
                        op_kind  <= K_WB;
                        op_addr  <= wb_addr_q[0];
                        op_wdata <= wb_data_q[0];
                        op_wstrb <= wb_strb_q[0];
                    end
                end
                A_AR: if (m_axi_arready) astate <= A_R;
                A_R: begin
                    if (r_fire) begin
                        if (op_kind == K_PTWR) ptw_rdata <= m_axi_rdata;
                        if (m_axi_rlast) begin
                            astate <= A_IDLE;
                        end else begin
                            op_beat <= op_beat + 3'd1;
                        end
                    end
                end
                A_AW: if (m_axi_awready) astate <= A_W;
                A_W:  if (m_axi_wready) begin
                    // Posted writes do not wait for B; PTW writes do.
                    if (op_kind == K_PTWW) astate <= A_B;
                    else                   astate <= A_IDLE;
                end
                A_B:  if (m_axi_bvalid) astate <= A_IDLE;
                default: astate <= A_IDLE;
            endcase
        end
    end

    // ------------------------------------------------------------------
    // Cache data writes (single write port per cache)
    // ------------------------------------------------------------------
    wire fill_i_beat = (astate == A_R) && r_fire && (op_kind == K_IFILL);
    wire fill_d_beat = (astate == A_R) && r_fire && (op_kind == K_DFILL);

    wire [10:0] ic_wr_addr = fill_i_beat ? {op_addr[12:4], op_beat[1:0]}
                                         : {i_idx, i_wd};
    wire [31:0] ic_wr_data = fill_i_beat ? m_axi_rdata : dmem_wdata;
    wire [3:0]  ic_wr_be   = fill_i_beat ? 4'hF : dmem_be;
    wire        ic_wr_en   = fill_i_beat || snoop_do;

    always @(posedge clk) begin
        if (ic_wr_en) begin
            if (ic_wr_be[0]) ic_data[ic_wr_addr][7:0]   <= ic_wr_data[7:0];
            if (ic_wr_be[1]) ic_data[ic_wr_addr][15:8]  <= ic_wr_data[15:8];
            if (ic_wr_be[2]) ic_data[ic_wr_addr][23:16] <= ic_wr_data[23:16];
            if (ic_wr_be[3]) ic_data[ic_wr_addr][31:24] <= ic_wr_data[31:24];
        end
    end

    wire [12:0] dc_wr_addr = fill_d_beat ? {op_addr[14:4], op_beat[1:0]}
                                         : d_hit_addr;
    wire [31:0] dc_wr_data = fill_d_beat ? m_axi_rdata : dmem_wdata;
    wire [3:0]  dc_wr_be   = fill_d_beat ? 4'hF : dmem_be;
    wire        dc_wr_en   = fill_d_beat || store_dc_we;

    always @(posedge clk) begin
        if (dc_wr_en) begin
            if (dc_wr_be[0]) dc_data[dc_wr_addr][7:0]   <= dc_wr_data[7:0];
            if (dc_wr_be[1]) dc_data[dc_wr_addr][15:8]  <= dc_wr_data[15:8];
            if (dc_wr_be[2]) dc_data[dc_wr_addr][23:16] <= dc_wr_data[23:16];
            if (dc_wr_be[3]) dc_data[dc_wr_addr][31:24] <= dc_wr_data[31:24];
        end
    end

    // ------------------------------------------------------------------
    // Cache tag / valid updates
    // ------------------------------------------------------------------
    always @(posedge clk) begin
        if (ifill_done) ic_tag[ifill_addr[12:4]] <= ifill_addr[31:13];
    end
    always @(posedge clk) begin
        if (dfill_done)
            dc_tag[dfill_addr[14:4]] <= dfill_addr[31:15];
    end

    always @(posedge clk) begin
        if (rst) begin
            ic_valid <= {LINES{1'b0}};
            dc_valid <= {DLINES{1'b0}};
        end else begin
            if (ifill_done) begin
                ic_valid[ifill_addr[12:4]] <= 1'b1;
            end
            if (dfill_done)
                dc_valid[dfill_addr[14:4]] <= 1'b1;
            if (ptw_wr_done) begin
                if (ic_valid[ptw_addr_q[12:4]] &&
                    (ic_tag[ptw_addr_q[12:4]] == ptw_addr_q[31:13]))
                    ic_valid[ptw_addr_q[12:4]] <= 1'b0;
                if (dc_valid[ptw_addr_q[14:4]] &&
                    (dc_tag[ptw_addr_q[14:4]] == ptw_addr_q[31:15]))
                    dc_valid[ptw_addr_q[14:4]] <= 1'b0;
            end
        end
    end

    // ------------------------------------------------------------------
    // AXI4 master outputs
    // ------------------------------------------------------------------
    wire [31:0] op_axi_addr = DDR_BASE + (op_addr - 32'h8000_0000);
    // AXI4 byte lanes are relative to the aligned bus word: always drive a
    // word-aligned address and let WSTRB select the byte lanes.
    wire [31:0] op_axi_addr_w = {op_axi_addr[31:2], 2'b00};

    assign m_axi_araddr  = op_axi_addr_w;
    assign m_axi_arlen   = (op_kind == K_DFILL) ? 8'd3 :
                           (op_kind == K_IFILL) ? 8'd3 : 8'd0;
    assign m_axi_arsize  = 3'b010;   // 4 bytes
    assign m_axi_arburst = 2'b01;    // INCR
    assign m_axi_arid    = 4'd0;
    assign m_axi_arvalid = (astate == A_AR);

    assign m_axi_awaddr  = op_axi_addr_w;
    assign m_axi_awlen   = 8'd0;
    assign m_axi_awsize  = 3'b010;
    assign m_axi_awburst = 2'b01;
    assign m_axi_awid    = 4'd0;
    assign m_axi_awvalid = (astate == A_AW);

    assign m_axi_wdata   = op_wdata;
    assign m_axi_wstrb   = op_wstrb;
    assign m_axi_wlast   = 1'b1;
    assign m_axi_wvalid  = (astate == A_W);

    assign m_axi_bready  = (astate == A_B) || (ow_cnt != 4'd0);
    assign m_axi_rready  = (astate == A_R);

    // ------------------------------------------------------------------
    // Read data towards the core
    // ------------------------------------------------------------------
    assign imem_rdata_ram = ic_word;
    assign dmem_rdata_ram = ptw_served ? ptw_rdata : dc_word;

    wire unused_ok = &{1'b0, m_axi_bresp, m_axi_rresp, m_axi_awlen};
endmodule

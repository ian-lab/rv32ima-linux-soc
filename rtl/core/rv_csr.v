// rv_csr.v - CSR file, privilege state and trap/return state updates
`include "rv_defs.vh"
module rv_csr (
    input  wire        clk,
    input  wire        rst,

    // CSR instruction port (read is combinational, write commits at MEM)
    input  wire [11:0] csr_raddr_i,
    output reg  [31:0] csr_rdata_o,
    input  wire [11:0] csr_waddr_i,
    input  wire        csr_we_i,
    input  wire [31:0] csr_wdata_i,

    // Trap entry (commit)
    input  wire        trap_i,
    input  wire        trap_to_s_i,
    input  wire        trap_irq_i,
    input  wire [4:0]  trap_code_i,
    input  wire [31:0] trap_tval_i,
    input  wire [31:0] trap_epc_i,
    input  wire [1:0]  trap_from_priv_i,

    // Trap return (commit)
    input  wire        mret_i,
    input  wire        sret_i,

    // Retire (for minstret)
    input  wire        instret_i,

    // Interrupt inputs
    input  wire        irq_msip_i,
    input  wire        irq_mtip_i,
    input  wire        irq_meip_i,
    input  wire        irq_seip_i,
    input  wire [63:0] mtime_i,

    // State outputs
    output wire [1:0]  priv_o,
    output wire [31:0] mstatus_o,
    output wire [31:0] medeleg_o,
    output wire [31:0] mideleg_o,
    output wire [31:0] mie_o,
    output wire [31:0] mip_o,
    // Software-writable mip bits only (SSIP/STIP/SEIP), without the
    // hardware-driven pending bits.  Used for read-modify-write of mip.
    output wire [31:0] mip_sw_o,
    output wire [31:0] mtvec_o,
    output wire [31:0] stvec_o,
    output wire [31:0] mepc_o,
    output wire [31:0] sepc_o,
    output wire [31:0] mcounteren_o,
    output wire [31:0] scounteren_o,
    output wire [31:0] satp_o,
    output wire [63:0] mcycle_o,
    output wire [63:0] minstret_o,
    output wire [63:0] pmpcfg_o,
    output wire [255:0] pmpaddr_o
);
    reg [1:0]  priv_q;
    reg [31:0] mstatus_q;
    reg [31:0] medeleg_q, mideleg_q, mie_q, mip_sw_q;
    reg [31:0] mtvec_q, stvec_q;
    reg [31:0] mscratch_q, sscratch_q;
    reg [31:0] mepc_q, sepc_q;
    reg [31:0] mcause_q, scause_q;
    reg [31:0] mtval_q, stval_q;
    reg [31:0] mcounteren_q, scounteren_q;
    reg [31:0] mcountinhibit_q;
    reg [31:0] satp_q;
    reg [31:0] pmpcfg0_q, pmpcfg1_q;
    reg [31:0] pmpaddr_q [0:7];
    reg [63:0] mcycle_q, minstret_q;

    wire [31:0] mip_val;
    wire [31:0] mie_val;
    wire [31:0] mstatus_mie, mstatus_sie;
    integer i;
    integer j;

    // PMP configuration byte WARL: keep L, A, X, W, R; reserved bits read 0.
    // R=0,W=1 is reserved and is forced to W=0.
    function [7:0] pmp_cfg_warl;
        input [7:0] v;
        reg r, w, x;
        begin
            r = v[0];
            w = v[1];
            x = v[2];
            if (!r && w) w = 1'b0;
            pmp_cfg_warl = {v[7], 2'b00, v[4:3], x, w, r};
        end
    endfunction

    function [7:0] pmp_cfg_byte;
        input [2:0] idx;
        begin
            if (idx < 3'd4)
                pmp_cfg_byte = pmpcfg0_q[idx*8 +: 8];
            else
                pmp_cfg_byte = pmpcfg1_q[(idx - 3'd4)*8 +: 8];
        end
    endfunction

    // pmpaddr[i] is locked if entry i is locked, or if entry i+1 is locked
    // and uses TOR addressing (its base is pmpaddr[i]).
    function pmpaddr_locked;
        input [2:0] idx;
        reg [7:0] c, cn;
        begin
            c = pmp_cfg_byte(idx);
            pmpaddr_locked = c[7];
            if (idx < 3'd7) begin
                cn = pmp_cfg_byte(idx + 3'd1);
                if (cn[7] && (cn[4:3] == 2'b01))
                    pmpaddr_locked = 1'b1;
            end
        end
    endfunction

    // mip: software-writable SSIP/STIP/SEIP, hardware MSIP/MTIP/MEIP, OR'ed SEIP
    assign mip_val = {20'd0,
                      irq_meip_i,            // 11 MEIP
                      1'b0,                  // 10
                      (mip_sw_q[9] | irq_seip_i), // 9 SEIP
                      1'b0,                  // 8
                      irq_mtip_i,            // 7 MTIP
                      1'b0,                  // 6
                      mip_sw_q[5],           // 5 STIP
                      1'b0,                  // 4
                      irq_msip_i,            // 3 MSIP
                      1'b0,                  // 2
                      mip_sw_q[1],           // 1 SSIP
                      1'b0};                 // 0
    assign mie_val = mie_q;

    assign priv_o       = priv_q;
    assign mstatus_o    = mstatus_q;
    assign medeleg_o    = medeleg_q;
    assign mideleg_o    = mideleg_q;
    assign mie_o        = mie_val;
    assign mip_o        = mip_val;
    assign mip_sw_o     = mip_sw_q & 32'h0000_0222;
    assign mtvec_o      = mtvec_q;
    assign stvec_o      = stvec_q;
    assign mepc_o       = mepc_q;
    assign sepc_o       = sepc_q;
    assign mcounteren_o = mcounteren_q;
    assign scounteren_o = scounteren_q;
    assign satp_o       = satp_q;
    assign mcycle_o     = mcycle_q;
    assign minstret_o   = minstret_q;

    genvar pg;
    generate
        for (pg = 0; pg < 8; pg = pg + 1) begin : gen_pmp_out
            assign pmpaddr_o[pg*32 +: 32] = pmpaddr_q[pg];
        end
    endgenerate
    assign pmpcfg_o = {pmpcfg1_q, pmpcfg0_q};

    // S-mode views
    wire [31:0] sstatus_view = mstatus_q & 32'h000C0122;
    wire [31:0] sie_view     = mie_q & mideleg_q;
    wire [31:0] sip_view     = mip_val & mideleg_q;

    // Combinational CSR read
    always @(*) begin
        csr_rdata_o = 32'd0;
        case (csr_raddr_i)
            `CSR_SSTATUS:     csr_rdata_o = sstatus_view;
            `CSR_SIE:         csr_rdata_o = sie_view;
            `CSR_STVEC:       csr_rdata_o = stvec_q;
            `CSR_SCOUNTEREN:  csr_rdata_o = scounteren_q;
            `CSR_SSCRATCH:    csr_rdata_o = sscratch_q;
            `CSR_SEPC:        csr_rdata_o = sepc_q;
            `CSR_SCAUSE:      csr_rdata_o = scause_q;
            `CSR_STVAL:       csr_rdata_o = stval_q;
            `CSR_SIP:         csr_rdata_o = sip_view;
            `CSR_SATP:        csr_rdata_o = satp_q;

            `CSR_MSTATUS:     csr_rdata_o = mstatus_q;
            `CSR_MISA:        csr_rdata_o = 32'h4014_1101; // RV32 I+M+A+S+U, MXL=1
            `CSR_MEDELEG:     csr_rdata_o = medeleg_q;
            `CSR_MIDELEG:     csr_rdata_o = mideleg_q;
            `CSR_MIE:         csr_rdata_o = mie_val;
            `CSR_MTVEC:       csr_rdata_o = mtvec_q;
            `CSR_MCOUNTEREN:  csr_rdata_o = mcounteren_q;
            `CSR_MCOUNTINHIBIT: csr_rdata_o = mcountinhibit_q;
            `CSR_MSCRATCH:    csr_rdata_o = mscratch_q;
            `CSR_MEPC:        csr_rdata_o = mepc_q;
            `CSR_MCAUSE:      csr_rdata_o = mcause_q;
            `CSR_MTVAL:       csr_rdata_o = mtval_q;
            `CSR_MIP:         csr_rdata_o = mip_val;

            `CSR_PMPCFG0:     csr_rdata_o = pmpcfg0_q;
            12'h3A1:          csr_rdata_o = pmpcfg1_q;
            12'h3B0:          csr_rdata_o = pmpaddr_q[0];
            12'h3B1:          csr_rdata_o = pmpaddr_q[1];
            12'h3B2:          csr_rdata_o = pmpaddr_q[2];
            12'h3B3:          csr_rdata_o = pmpaddr_q[3];
            12'h3B4:          csr_rdata_o = pmpaddr_q[4];
            12'h3B5:          csr_rdata_o = pmpaddr_q[5];
            12'h3B6:          csr_rdata_o = pmpaddr_q[6];
            12'h3B7:          csr_rdata_o = pmpaddr_q[7];

            `CSR_MCYCLE:      csr_rdata_o = mcycle_q[31:0];
            `CSR_MCYCLEH:     csr_rdata_o = mcycle_q[63:32];
            `CSR_MINSTRET:    csr_rdata_o = minstret_q[31:0];
            `CSR_MINSTRETH:   csr_rdata_o = minstret_q[63:32];
            `CSR_CYCLE:       csr_rdata_o = mcycle_q[31:0];
            `CSR_CYCLEH:      csr_rdata_o = mcycle_q[63:32];
            `CSR_TIME:        csr_rdata_o = mtime_i[31:0];
            `CSR_TIMEH:       csr_rdata_o = mtime_i[63:32];
            `CSR_INSTRET:     csr_rdata_o = minstret_q[31:0];
            `CSR_INSTRETH:    csr_rdata_o = minstret_q[63:32];

            `CSR_MVENDORID:   csr_rdata_o = 32'd0;
            `CSR_MARCHID:     csr_rdata_o = 32'd0;
            `CSR_MIMPID:      csr_rdata_o = 32'd0;
            `CSR_MHARTID:     csr_rdata_o = 32'd0;
            default:          csr_rdata_o = 32'd0;
        endcase
    end

    // Sequential state update
    always @(posedge clk) begin
        if (rst) begin
            priv_q          <= `PRIV_M;
            mstatus_q       <= 32'd0;
            medeleg_q       <= 32'd0;
            mideleg_q       <= 32'd0;
            mie_q           <= 32'd0;
            mip_sw_q        <= 32'd0;
            mtvec_q         <= 32'd0;
            stvec_q         <= 32'd0;
            mscratch_q      <= 32'd0;
            sscratch_q      <= 32'd0;
            mepc_q          <= 32'd0;
            sepc_q          <= 32'd0;
            mcause_q        <= 32'd0;
            scause_q        <= 32'd0;
            mtval_q         <= 32'd0;
            stval_q         <= 32'd0;
            mcounteren_q    <= 32'd0;
            scounteren_q    <= 32'd0;
            mcountinhibit_q <= 32'd0;
            satp_q          <= 32'd0;
            pmpcfg0_q       <= 32'd0;
            pmpcfg1_q       <= 32'd0;
            for (i = 0; i < 8; i = i + 1)
                pmpaddr_q[i] <= 32'd0;
            mcycle_q        <= 64'd0;
            minstret_q      <= 64'd0;
        end else begin
            // Counters
            if (!mcountinhibit_q[0])
                mcycle_q <= mcycle_q + 64'd1;
            if (instret_i && !mcountinhibit_q[2])
                minstret_q <= minstret_q + 64'd1;

            // Trap entry / return / CSR write (mutually exclusive by construction)
            if (trap_i) begin
                if (trap_to_s_i) begin
                    sepc_q        <= {trap_epc_i[31:2], 2'b00};
                    scause_q      <= {trap_irq_i, 26'd0, trap_code_i};
                    stval_q       <= trap_tval_i;
                    mstatus_q[5]  <= mstatus_q[1];   // SPIE <= SIE
                    mstatus_q[1]  <= 1'b0;           // SIE  <= 0
                    mstatus_q[8]  <= trap_from_priv_i[0]; // SPP
                    priv_q        <= `PRIV_S;
                end else begin
                    mepc_q        <= {trap_epc_i[31:2], 2'b00};
                    mcause_q      <= {trap_irq_i, 26'd0, trap_code_i};
                    mtval_q       <= trap_tval_i;
                    mstatus_q[7]  <= mstatus_q[3];   // MPIE <= MIE
                    mstatus_q[3]  <= 1'b0;           // MIE  <= 0
                    mstatus_q[12:11] <= trap_from_priv_i; // MPP
                    priv_q        <= `PRIV_M;
                end
            end else if (mret_i) begin
                priv_q         <= mstatus_q[12:11];
                mstatus_q[12:11] <= `PRIV_U;
                mstatus_q[3]   <= mstatus_q[7];      // MIE <= MPIE
                mstatus_q[7]   <= 1'b1;              // MPIE <= 1
            end else if (sret_i) begin
                priv_q         <= {1'b0, mstatus_q[8]};
                mstatus_q[8]   <= 1'b0;              // SPP <= U
                mstatus_q[1]   <= mstatus_q[5];      // SIE <= SPIE
                mstatus_q[5]   <= 1'b1;              // SPIE <= 1
            end else if (csr_we_i) begin
                case (csr_waddr_i)
                    `CSR_SSTATUS: begin
                        mstatus_q <= (mstatus_q & ~32'h000C0122) |
                                     (csr_wdata_i & 32'h000C0122);
                    end
                    `CSR_SIE: begin
                        mie_q <= (mie_q & ~mideleg_q) |
                                 (csr_wdata_i & mideleg_q & 32'h0000_0AAA);
                    end
                    `CSR_STVEC:    stvec_q <= {csr_wdata_i[31:2],
                                             (csr_wdata_i[1:0] == 2'b01) ? 2'b01 : 2'b00};
                    `CSR_SCOUNTEREN: scounteren_q <= csr_wdata_i & 32'h0000_0007;
                    `CSR_SSCRATCH: sscratch_q <= csr_wdata_i;
                    `CSR_SEPC:     sepc_q <= {csr_wdata_i[31:2], 2'b00};
                    `CSR_SCAUSE:   scause_q <= csr_wdata_i;
                    `CSR_STVAL:    stval_q <= csr_wdata_i;
                    `CSR_SIP: begin
                        // Only SSIP is writable through sip
                        mip_sw_q[1] <= csr_wdata_i[1] & mideleg_q[1];
                    end
                    `CSR_SATP:     satp_q <= csr_wdata_i;

                    `CSR_MSTATUS: begin
                        mstatus_q <= csr_wdata_i & 32'h007E_19AA;
                    end
                    `CSR_MEDELEG:  medeleg_q <= csr_wdata_i & 32'h0000_B3FF;
                    `CSR_MIDELEG:  mideleg_q <= csr_wdata_i & 32'h0000_0222;
                    `CSR_MIE:      mie_q <= csr_wdata_i & 32'h0000_0AAA;
                    `CSR_MTVEC: begin
                        mtvec_q <= {csr_wdata_i[31:2],
                                   (csr_wdata_i[1:0] == 2'b01) ? 2'b01 : 2'b00};
                    end
                    `CSR_MCOUNTEREN: mcounteren_q <= csr_wdata_i & 32'h0000_0007;
                    `CSR_MCOUNTINHIBIT: mcountinhibit_q <= csr_wdata_i & 32'h0000_0005;
                    `CSR_MSCRATCH: mscratch_q <= csr_wdata_i;
                    `CSR_MEPC:     mepc_q <= {csr_wdata_i[31:2], 2'b00};
                    `CSR_MCAUSE:   mcause_q <= csr_wdata_i;
                    `CSR_MTVAL:    mtval_q <= csr_wdata_i;
                    `CSR_MIP:      mip_sw_q <= csr_wdata_i & 32'h0000_0222;

                    `CSR_PMPCFG0: begin
                        for (j = 0; j < 4; j = j + 1) begin
                            if (!pmpcfg0_q[j*8 + 7])
                                pmpcfg0_q[j*8 +: 8] <= pmp_cfg_warl(csr_wdata_i[j*8 +: 8]);
                        end
                    end
                    12'h3A1: begin
                        for (j = 0; j < 4; j = j + 1) begin
                            if (!pmpcfg1_q[j*8 + 7])
                                pmpcfg1_q[j*8 +: 8] <= pmp_cfg_warl(csr_wdata_i[j*8 +: 8]);
                        end
                    end
                    12'h3B0: if (!pmpaddr_locked(3'd0)) pmpaddr_q[0] <= csr_wdata_i;
                    12'h3B1: if (!pmpaddr_locked(3'd1)) pmpaddr_q[1] <= csr_wdata_i;
                    12'h3B2: if (!pmpaddr_locked(3'd2)) pmpaddr_q[2] <= csr_wdata_i;
                    12'h3B3: if (!pmpaddr_locked(3'd3)) pmpaddr_q[3] <= csr_wdata_i;
                    12'h3B4: if (!pmpaddr_locked(3'd4)) pmpaddr_q[4] <= csr_wdata_i;
                    12'h3B5: if (!pmpaddr_locked(3'd5)) pmpaddr_q[5] <= csr_wdata_i;
                    12'h3B6: if (!pmpaddr_locked(3'd6)) pmpaddr_q[6] <= csr_wdata_i;
                    12'h3B7: if (!pmpaddr_locked(3'd7)) pmpaddr_q[7] <= csr_wdata_i;

                    `CSR_MCYCLE:   mcycle_q[31:0]   <= csr_wdata_i;
                    `CSR_MCYCLEH:  mcycle_q[63:32]  <= csr_wdata_i;
                    `CSR_MINSTRET: minstret_q[31:0] <= csr_wdata_i;
                    `CSR_MINSTRETH:minstret_q[63:32]<= csr_wdata_i;
                    default: ;
                endcase
            end
        end
    end
endmodule

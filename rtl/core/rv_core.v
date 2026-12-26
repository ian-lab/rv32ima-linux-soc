// rv_core.v - self-developed RV32IMA core (3-stage IF/EX/MEM)
// Supports RV32I, Zicsr, Zifencei, Zicntr, M/A extensions, M/S/U privilege,
// PMP (8 entries, TOR/NA4/NAPOT, lock) and Sv32 paging with a small TLB.
`include "rv_defs.vh"

module rv_core #(
    parameter [31:0] RESET_VEC = 32'h8000_0000
) (
    input  wire        clk,
    input  wire        rst,

    // Instruction memory: combinational read at imem_addr
    output wire [31:0] imem_addr,
    input  wire [31:0] imem_rdata,

    // Data memory: combinational read, write committed on posedge when dmem_we
    output wire [31:0] dmem_addr,
    output wire [31:0] dmem_wdata,
    output wire [3:0]  dmem_be,
    output wire        dmem_we,
    output wire        dmem_re,
    input  wire [31:0] dmem_rdata,

    // Page-table walker memory access indicators (for external cache/AXI bridge)
    output wire        ptw_re,
    output wire        ptw_we,

    // Interrupt and timer inputs
    input  wire        irq_msip,
    input  wire        irq_mtip,
    input  wire        irq_meip,
    input  wire        irq_seip,
    input  wire [63:0] mtime_i,

    // Debug
    output wire [31:0] dbg_pc,
    output wire        dbg_trap
);
    localparam [1:0] WB_ALU  = 2'd0;
    localparam [1:0] WB_PC4  = 2'd1;
    localparam [1:0] WB_CSR  = 2'd2;
    localparam [1:0] WB_LOAD = 2'd3;

    localparam [2:0] W_IDLE  = 3'd0;
    localparam [2:0] W_L1    = 3'd1;
    localparam [2:0] W_L0    = 3'd2;
    localparam [2:0] W_WRITE = 3'd3;

    localparam integer TLB_N = 8;

    // ------------------------------------------------------------------
    // PC / IF stage
    // ------------------------------------------------------------------
    reg [31:0] pc;
    assign dbg_pc    = pc;

    reg        ex_valid;
    reg [31:0] ex_pc;
    reg [31:0] ex_instr;
    reg [31:0] ex_paddr;
    reg        ex_inj;
    reg [3:0]  ex_inj_cause;
    reg [31:0] ex_inj_tval;
    reg        ex_pred_taken;
    reg        ex_exc;
    reg [3:0]  ex_cause;
    reg [31:0] ex_tval;

    // ------------------------------------------------------------------
    // EX -> MEM pipeline registers
    // ------------------------------------------------------------------
    reg        m_valid;
    reg [31:0] m_pc;
    reg [4:0]  m_rd;
    reg        m_rd_we;
    reg [1:0]  m_wb_sel;
    reg [31:0] m_result;
    reg        m_is_load, m_is_store;
    reg        m_is_amo, m_is_lr, m_is_sc;
    reg [4:0]  m_amo_funct5;
    reg [1:0]  m_mem_size;
    reg        m_mem_unsigned;
    reg [31:0] m_addr;
    reg [31:0] m_wdata_raw;
    reg        m_exc;
    reg [3:0]  m_cause;
    reg [31:0] m_tval;
    reg        m_csr_we;
    reg [11:0] m_csr_addr;
    reg [31:0] m_csr_wdata;
    reg        m_serialize;
    reg        m_mret, m_sret;
    reg        m_sfence;
    reg [31:0] m_ret_target;

    // ------------------------------------------------------------------
    // Instruction fields
    // ------------------------------------------------------------------
    wire [6:0]  opcode = ex_instr[6:0];
    wire [4:0]  rd     = ex_instr[11:7];
    wire [2:0]  funct3 = ex_instr[14:12];
    wire [4:0]  rs1    = ex_instr[19:15];
    wire [4:0]  rs2    = ex_instr[24:20];
    wire [6:0]  funct7 = ex_instr[31:25];

    wire [31:0] imm_i = {{20{ex_instr[31]}}, ex_instr[31:20]};
    wire [31:0] imm_s = {{20{ex_instr[31]}}, ex_instr[31:25], ex_instr[11:7]};
    wire [31:0] imm_b = {{19{ex_instr[31]}}, ex_instr[31], ex_instr[7],
                         ex_instr[30:25], ex_instr[11:8], 1'b0};
    wire [31:0] imm_u = {ex_instr[31:12], 12'b0};
    wire [31:0] imm_j = {{11{ex_instr[31]}}, ex_instr[31], ex_instr[19:12],
                         ex_instr[20], ex_instr[30:21], 1'b0};

    // ------------------------------------------------------------------
    // CSR interface
    // ------------------------------------------------------------------
    wire [11:0] csr_addr = ex_instr[31:20];
    wire [31:0] csr_rdata;
    wire [1:0]  priv;
    wire [31:0] mstatus, medeleg, mideleg, mie, mip;
    wire [31:0] mip_sw;
    wire [31:0] mtvec, stvec, mepc, sepc;
    wire [31:0] mcounteren, scounteren, satp;
    wire [63:0] mcycle, minstret;
    wire [63:0] pmpcfg;
    wire [255:0] pmpaddr;

    // ------------------------------------------------------------------
    // Register file with MEM -> EX forwarding
    // ------------------------------------------------------------------
    wire [31:0] rf_rdata1, rf_rdata2;
    wire [31:0] mem_fwd_data;
    wire        mem_fwd_en;
    wire        rf_we;

    rv_regfile u_rf (
        .clk    (clk),
        .rst    (rst),
        .we     (rf_we),
        .waddr  (m_rd),
        .wdata  (mem_fwd_data),
        .raddr1 (rs1),
        .rdata1 (rf_rdata1),
        .raddr2 (rs2),
        .rdata2 (rf_rdata2)
    );

    wire [31:0] rs1_val = (mem_fwd_en && (rs1 != 5'd0) && (m_rd == rs1)) ?
                          mem_fwd_data : rf_rdata1;
    wire [31:0] rs2_val = (mem_fwd_en && (rs2 != 5'd0) && (m_rd == rs2)) ?
                          mem_fwd_data : rf_rdata2;

    // ------------------------------------------------------------------
    // Decode
    // ------------------------------------------------------------------
    reg [3:0]  alu_op;
    reg [1:0]  alu_a_sel;   // 0: rs1, 1: pc, 2: zero
    reg        alu_b_imm;
    reg [2:0]  imm_type;    // 0: I, 1: S, 2: B, 3: U, 4: J
    reg        dec_reg_we;
    reg [1:0]  dec_wb_sel;
    reg        is_load, is_store;
    reg [1:0]  dec_mem_size;
    reg        dec_mem_unsigned;
    reg        is_branch, is_jal, is_jalr;
    reg        is_csr;
    reg        is_ecall, is_ebreak, is_mret, is_sret, is_wfi;
    reg        is_sfence;
    reg        is_fence, is_fencei;
    reg        dec_illegal;

    // RV32M decode
    reg        is_mul;
    reg [1:0]  dec_mul_hi;      // 0: low, 1: ss, 2: su, 3: uu
    reg        is_div, div_signed, div_is_rem;

    // RV32A decode
    reg        is_amo, is_lr, is_sc;
    reg [4:0]  dec_amo_funct5;
    reg        alu_b_zero;

    always @(*) begin
        alu_op           = `ALU_ADD;
        alu_a_sel        = 2'd0;
        alu_b_imm        = 1'b0;
        alu_b_zero       = 1'b0;
        imm_type         = 3'd0;
        dec_reg_we       = 1'b0;
        dec_wb_sel       = WB_ALU;
        is_load          = 1'b0;
        is_store         = 1'b0;
        dec_mem_size     = 2'd0;
        dec_mem_unsigned = 1'b0;
        is_branch        = 1'b0;
        is_jal           = 1'b0;
        is_jalr          = 1'b0;
        is_csr           = 1'b0;
        is_ecall         = 1'b0;
        is_ebreak        = 1'b0;
        is_mret          = 1'b0;
        is_sret          = 1'b0;
        is_wfi           = 1'b0;
        is_sfence        = 1'b0;
        is_fence         = 1'b0;
        is_fencei        = 1'b0;
        dec_illegal      = 1'b0;
        is_mul           = 1'b0;
        dec_mul_hi       = 2'd0;
        is_div           = 1'b0;
        div_signed       = 1'b0;
        div_is_rem       = 1'b0;
        is_amo           = 1'b0;
        is_lr            = 1'b0;
        is_sc            = 1'b0;
        dec_amo_funct5   = 5'd0;

        case (opcode)
            `OPC_LUI: begin
                alu_a_sel  = 2'd2;
                alu_b_imm  = 1'b1;
                imm_type   = 3'd3;
                dec_reg_we = 1'b1;
            end
            `OPC_AUIPC: begin
                alu_a_sel  = 2'd1;
                alu_b_imm  = 1'b1;
                imm_type   = 3'd3;
                dec_reg_we = 1'b1;
            end
            `OPC_JAL: begin
                is_jal     = 1'b1;
                dec_reg_we = 1'b1;
                dec_wb_sel = WB_PC4;
                imm_type   = 3'd4;
            end
            `OPC_JALR: begin
                if (funct3 == 3'b000) begin
                    is_jalr    = 1'b1;
                    dec_reg_we = 1'b1;
                    dec_wb_sel = WB_PC4;
                    alu_op     = `ALU_ADD;
                    alu_a_sel  = 2'd0;
                    alu_b_imm  = 1'b1;
                    imm_type   = 3'd0;
                end else begin
                    dec_illegal = 1'b1;
                end
            end
            `OPC_BRANCH: begin
                imm_type = 3'd2;
                case (funct3)
                    3'b000, 3'b001, 3'b100, 3'b101, 3'b110, 3'b111:
                        is_branch = 1'b1;
                    default: dec_illegal = 1'b1;
                endcase
            end
            `OPC_LOAD: begin
                alu_a_sel  = 2'd0;
                alu_b_imm  = 1'b1;
                alu_op     = `ALU_ADD;
                imm_type   = 3'd0;
                dec_reg_we = 1'b1;
                dec_wb_sel = WB_LOAD;
                case (funct3)
                    3'b000: begin is_load = 1'b1; dec_mem_size = 2'd0; dec_mem_unsigned = 1'b0; end
                    3'b001: begin is_load = 1'b1; dec_mem_size = 2'd1; dec_mem_unsigned = 1'b0; end
                    3'b010: begin is_load = 1'b1; dec_mem_size = 2'd2; dec_mem_unsigned = 1'b0; end
                    3'b100: begin is_load = 1'b1; dec_mem_size = 2'd0; dec_mem_unsigned = 1'b1; end
                    3'b101: begin is_load = 1'b1; dec_mem_size = 2'd1; dec_mem_unsigned = 1'b1; end
                    default: dec_illegal = 1'b1;
                endcase
            end
            `OPC_STORE: begin
                alu_a_sel = 2'd0;
                alu_b_imm = 1'b1;
                alu_op    = `ALU_ADD;
                imm_type  = 3'd1;
                case (funct3)
                    3'b000: begin is_store = 1'b1; dec_mem_size = 2'd0; end
                    3'b001: begin is_store = 1'b1; dec_mem_size = 2'd1; end
                    3'b010: begin is_store = 1'b1; dec_mem_size = 2'd2; end
                    default: dec_illegal = 1'b1;
                endcase
            end
            `OPC_OPIMM: begin
                alu_a_sel  = 2'd0;
                alu_b_imm  = 1'b1;
                imm_type   = 3'd0;
                dec_reg_we = 1'b1;
                case (funct3)
                    3'b000: alu_op = `ALU_ADD;
                    3'b010: alu_op = `ALU_SLT;
                    3'b011: alu_op = `ALU_SLTU;
                    3'b100: alu_op = `ALU_XOR;
                    3'b110: alu_op = `ALU_OR;
                    3'b111: alu_op = `ALU_AND;
                    3'b001: begin
                        if (funct7 == 7'b0000000) alu_op = `ALU_SLL;
                        else dec_illegal = 1'b1;
                    end
                    3'b101: begin
                        if (funct7 == 7'b0000000)      alu_op = `ALU_SRL;
                        else if (funct7 == 7'b0100000) alu_op = `ALU_SRA;
                        else dec_illegal = 1'b1;
                    end
                    default: dec_illegal = 1'b1;
                endcase
            end
            `OPC_OP: begin
                alu_a_sel  = 2'd0;
                alu_b_imm  = 1'b0;
                dec_reg_we = 1'b1;
                case (funct7)
                    7'b0000000: begin
                        case (funct3)
                            3'b000: alu_op = `ALU_ADD;
                            3'b001: alu_op = `ALU_SLL;
                            3'b010: alu_op = `ALU_SLT;
                            3'b011: alu_op = `ALU_SLTU;
                            3'b100: alu_op = `ALU_XOR;
                            3'b101: alu_op = `ALU_SRL;
                            3'b110: alu_op = `ALU_OR;
                            3'b111: alu_op = `ALU_AND;
                            default: dec_illegal = 1'b1;
                        endcase
                    end
                    7'b0100000: begin
                        case (funct3)
                            3'b000: alu_op = `ALU_SUB;
                            3'b101: alu_op = `ALU_SRA;
                            default: dec_illegal = 1'b1;
                        endcase
                    end
                    7'b0000001: begin
                        // RV32M
                        case (funct3)
                            3'b000: begin is_mul = 1'b1; dec_mul_hi = 2'd0; end // MUL
                            3'b001: begin is_mul = 1'b1; dec_mul_hi = 2'd1; end // MULH
                            3'b010: begin is_mul = 1'b1; dec_mul_hi = 2'd2; end // MULHSU
                            3'b011: begin is_mul = 1'b1; dec_mul_hi = 2'd3; end // MULHU
                            3'b100: begin is_div = 1'b1; div_signed = 1'b1; div_is_rem = 1'b0; end // DIV
                            3'b101: begin is_div = 1'b1; div_signed = 1'b0; div_is_rem = 1'b0; end // DIVU
                            3'b110: begin is_div = 1'b1; div_signed = 1'b1; div_is_rem = 1'b1; end // REM
                            3'b111: begin is_div = 1'b1; div_signed = 1'b0; div_is_rem = 1'b1; end // REMU
                            default: dec_illegal = 1'b1;
                        endcase
                    end
                    default: dec_illegal = 1'b1;
                endcase
            end
            `OPC_AMO: begin
                if (funct3 == 3'b010) begin
                    case (funct7[6:2])
                        5'b00010: begin
                            if (rs2 == 5'd0) begin
                                is_amo = 1'b1; is_lr = 1'b1;
                            end else dec_illegal = 1'b1;
                        end
                        5'b00011: begin is_amo = 1'b1; is_sc = 1'b1; end
                        5'b00001, 5'b00000, 5'b00100, 5'b01100, 5'b01000,
                        5'b10000, 5'b10100, 5'b11000, 5'b11100:
                            is_amo = 1'b1;
                        default: dec_illegal = 1'b1;
                    endcase
                    if (is_amo) begin
                        alu_a_sel  = 2'd0;
                        alu_b_zero = 1'b1;
                        alu_op     = `ALU_ADD;
                        dec_reg_we = 1'b1;
                        dec_wb_sel = WB_LOAD;
                        dec_amo_funct5 = funct7[6:2];
                    end
                end else begin
                    dec_illegal = 1'b1;
                end
            end
            `OPC_MISC_MEM: begin
                case (funct3)
                    3'b000: is_fence  = 1'b1;
                    3'b001: is_fencei = 1'b1;
                    default: dec_illegal = 1'b1;
                endcase
            end
            `OPC_SYSTEM: begin
                case (funct3)
                    3'b000: begin
                        if ((funct7 == 7'b0001001) && (rd == 5'd0)) begin
                            is_sfence = 1'b1;
                        end else if ((rs1 == 5'd0) && (rd == 5'd0)) begin
                            case (ex_instr[31:20])
                                12'h000: is_ecall  = 1'b1;
                                12'h001: is_ebreak = 1'b1;
                                12'h302: is_mret   = 1'b1;
                                12'h102: is_sret   = 1'b1;
                                12'h105: is_wfi    = 1'b1;
                                default: dec_illegal = 1'b1;
                            endcase
                        end else begin
                            dec_illegal = 1'b1;
                        end
                    end
                    3'b001, 3'b010, 3'b011, 3'b101, 3'b110, 3'b111: begin
                        is_csr     = 1'b1;
                        dec_reg_we = 1'b1;
                        dec_wb_sel = WB_CSR;
                    end
                    default: dec_illegal = 1'b1;
                endcase
            end
            default: dec_illegal = 1'b1;
        endcase
    end

    // Immediate mux
    reg [31:0] imm_val;
    always @(*) begin
        case (imm_type)
            3'd0: imm_val = imm_i;
            3'd1: imm_val = imm_s;
            3'd2: imm_val = imm_b;
            3'd3: imm_val = imm_u;
            default: imm_val = imm_j;
        endcase
    end

    // ALU
    wire [31:0] alu_a = (alu_a_sel == 2'd1) ? ex_pc :
                        (alu_a_sel == 2'd2) ? 32'd0 : rs1_val;
    wire [31:0] alu_b = alu_b_zero ? 32'd0 : (alu_b_imm ? imm_val : rs2_val);
    wire [31:0] alu_y;
    rv_alu u_alu (.op(alu_op), .a(alu_a), .b(alu_b), .y(alu_y));

    // ------------------------------------------------------------------
    // RV32M: multiply (pipelined: 1 EX stall cycle) and divide (iterative)
    // The combinational multiplier result is captured into mul_q before it
    // can reach any EX/MEM pipeline register, breaking the long DSP -> ALU
    // result path that limited FCLK_CLK0 timing closure.
    // ------------------------------------------------------------------
    reg [31:0] mul_q;
    reg        mul_pending;
    wire signed [32:0] mul_a_s = {rs1_val[31], rs1_val};
    wire signed [32:0] mul_b_s = {rs2_val[31], rs2_val};
    wire signed [65:0] mul_ss  = mul_a_s * mul_b_s;
    wire signed [65:0] mul_su  = mul_a_s * $signed({1'b0, rs2_val});
    wire        [63:0] mul_uu  = rs1_val * rs2_val;
    wire [31:0] mul_res = (dec_mul_hi == 2'd0) ? mul_uu[31:0] :
                          (dec_mul_hi == 2'd1) ? mul_ss[63:32] :
                          (dec_mul_hi == 2'd2) ? mul_su[63:32] :
                                                 mul_uu[63:32];

    wire div_by_zero = (rs2_val == 32'd0);

    reg        div_busy;
    reg        div_done;
    reg [4:0]  div_cnt;
    reg [31:0] div_q, div_r, div_d;
    reg        div_neg_q, div_neg_r, div_is_rem_q;

    // Radix-256 restoring divider: eight quotient bits per cycle (4 iterations)
    // Each stage subtracts the divisor and keeps the difference when the
    // trial remainder is >= divisor; the borrow out of the 34-bit subtractor
    // is the quotient bit.  The chain is register-to-register (div_q/div_r ->
    // div_q/div_r) and does not interact with the EX ALU/multiply path.
    wire [32:0] div_d33   = {1'b0, div_d};

    wire [32:0] div_rem0  = {div_r, div_q[31]};
    wire [33:0] div_sub0  = {1'b0, div_rem0} - {1'b0, div_d33};
    wire        div_ge0   = !div_sub0[33];
    wire [32:0] div_rem1  = div_ge0 ? div_sub0[32:0] : div_rem0;

    wire [32:0] div_rem1s = {div_rem1[31:0], div_q[30]};
    wire [33:0] div_sub1  = {1'b0, div_rem1s} - {1'b0, div_d33};
    wire        div_ge1   = !div_sub1[33];
    wire [32:0] div_rem2  = div_ge1 ? div_sub1[32:0] : div_rem1s;

    wire [32:0] div_rem2s = {div_rem2[31:0], div_q[29]};
    wire [33:0] div_sub2  = {1'b0, div_rem2s} - {1'b0, div_d33};
    wire        div_ge2   = !div_sub2[33];
    wire [32:0] div_rem3  = div_ge2 ? div_sub2[32:0] : div_rem2s;

    wire [32:0] div_rem3s = {div_rem3[31:0], div_q[28]};
    wire [33:0] div_sub3  = {1'b0, div_rem3s} - {1'b0, div_d33};
    wire        div_ge3   = !div_sub3[33];
    wire [32:0] div_rem4  = div_ge3 ? div_sub3[32:0] : div_rem3s;

    wire [32:0] div_rem4s = {div_rem4[31:0], div_q[27]};
    wire [33:0] div_sub4  = {1'b0, div_rem4s} - {1'b0, div_d33};
    wire        div_ge4   = !div_sub4[33];
    wire [32:0] div_rem5  = div_ge4 ? div_sub4[32:0] : div_rem4s;

    wire [32:0] div_rem5s = {div_rem5[31:0], div_q[26]};
    wire [33:0] div_sub5  = {1'b0, div_rem5s} - {1'b0, div_d33};
    wire        div_ge5   = !div_sub5[33];
    wire [32:0] div_rem6  = div_ge5 ? div_sub5[32:0] : div_rem5s;

    wire [32:0] div_rem6s = {div_rem6[31:0], div_q[25]};
    wire [33:0] div_sub6  = {1'b0, div_rem6s} - {1'b0, div_d33};
    wire        div_ge6   = !div_sub6[33];
    wire [32:0] div_rem7  = div_ge6 ? div_sub6[32:0] : div_rem6s;

    wire [32:0] div_rem7s = {div_rem7[31:0], div_q[24]};
    wire [33:0] div_sub7  = {1'b0, div_rem7s} - {1'b0, div_d33};
    wire        div_ge7   = !div_sub7[33];
    wire [32:0] div_rem8  = div_ge7 ? div_sub7[32:0] : div_rem7s;

    wire [31:0] div_abs_a = (div_signed && rs1_val[31]) ? (32'd0 - rs1_val) : rs1_val;
    wire [31:0] div_abs_b = (div_signed && rs2_val[31]) ? (32'd0 - rs2_val) : rs2_val;

    wire [31:0] div_fin_q = div_neg_q ? (32'd0 - div_q) : div_q;
    wire [31:0] div_fin_r = div_neg_r ? (32'd0 - div_r) : div_r;
    wire [31:0] ex_div_val = div_by_zero ? (div_is_rem ? rs1_val : 32'hFFFF_FFFF) :
                             div_is_rem  ? div_fin_r : div_fin_q;

    // Branch condition
    reg branch_cond;
    always @(*) begin
        case (funct3)
            3'b000: branch_cond = (rs1_val == rs2_val);
            3'b001: branch_cond = (rs1_val != rs2_val);
            3'b100: branch_cond = ($signed(rs1_val) <  $signed(rs2_val));
            3'b101: branch_cond = ($signed(rs1_val) >= $signed(rs2_val));
            3'b110: branch_cond = (rs1_val <  rs2_val);
            3'b111: branch_cond = (rs1_val >= rs2_val);
            default: branch_cond = 1'b0;
        endcase
    end

    wire [31:0] jal_target    = ex_pc + imm_j;
    wire [31:0] branch_target = ex_pc + imm_b;
    wire [31:0] jalr_target   = {alu_y[31:1], 1'b0};
    wire [31:0] ex_target     = is_jalr ? jalr_target :
                                is_jal  ? jal_target : branch_target;
    wire        ex_redirect   = ex_valid && !ex_exc &&
                                (is_jal || is_jalr || (is_branch && branch_cond));

    // Branch prediction outcome:
    //   ex_redirect && !ex_pred_taken : actually taken, predicted not taken
    //   !ex_redirect && ex_pred_taken : predicted taken, actually not taken
    wire        ex_redirect_flush = ex_redirect && !ex_pred_taken;
    wire        ex_pred_miss      = ex_valid && !ex_exc && ex_pred_taken && !ex_redirect;

    // ------------------------------------------------------------------
    // IF-stage static branch prediction
    //   JAL and backward conditional branches are predicted taken.
    //   The predicted target is fetched speculatively and the branch's
    //   outcome is verified in EX; a correct prediction costs 0 cycles,
    //   a misprediction costs the same 1-cycle flush as before.
    // ------------------------------------------------------------------
    wire [6:0]  if_op    = imem_rdata[6:0];
    wire [2:0]  if_f3    = imem_rdata[14:12];
    wire [31:0] if_imm_b = {{19{imem_rdata[31]}}, imem_rdata[31], imem_rdata[7],
                            imem_rdata[30:25], imem_rdata[11:8], 1'b0};
    wire [31:0] if_imm_j = {{11{imem_rdata[31]}}, imem_rdata[31], imem_rdata[19:12],
                            imem_rdata[20], imem_rdata[30:21], 1'b0};
    wire        if_is_jal = (if_op == `OPC_JAL);
    wire        if_is_br  = (if_op == `OPC_BRANCH) &&
                            (if_f3 != 3'b010) && (if_f3 != 3'b011);
    wire [31:0] if_btarget = pc + (if_is_jal ? if_imm_j : if_imm_b);
    wire        if_pred_taken = (if_is_jal || (if_is_br && imem_rdata[31])) &&
                                (if_btarget[1:0] == 2'b00);

    // CSR instruction datapath
    wire        csr_is_imm     = funct3[2];
    wire [31:0] csr_src        = csr_is_imm ? {27'd0, rs1} : rs1_val;
    wire        csr_write_form = (funct3[1:0] == 2'b01);
    wire        csr_set_form   = (funct3[1:0] == 2'b10);
    wire        csr_do_write   = is_csr && (csr_write_form || (rs1 != 5'd0));
    // Read-modify-write of mip (csrs/csrc) must operate on the software
    // writable bits only.  Using csr_rdata (which ORs in the hardware
    // pending bits MEIP/MTIP/SEIP) would latch a currently asserted
    // hardware interrupt into mip_sw_q forever: e.g. OpenSBI's
    // csr_clear(CSR_MIP, MIP_STIP) while a UART SEIP is pending would set
    // mip_sw_q[9] and cause an endless external-interrupt storm.
    wire [31:0] csr_rmw_base   = (csr_addr == `CSR_MIP) ? mip_sw : csr_rdata;
    wire [31:0] csr_wdata      = csr_write_form ? csr_src :
                                 csr_set_form   ? (csr_rmw_base | csr_src) :
                                                  (csr_rmw_base & ~csr_src);

    // CSR existence / permission check
    function csr_valid;
        input [11:0] a;
        begin
            case (a)
                `CSR_SSTATUS, `CSR_SIE, `CSR_STVEC, `CSR_SCOUNTEREN,
                `CSR_SSCRATCH, `CSR_SEPC, `CSR_SCAUSE, `CSR_STVAL,
                `CSR_SIP, `CSR_SATP,
                `CSR_MSTATUS, `CSR_MISA, `CSR_MEDELEG, `CSR_MIDELEG,
                `CSR_MIE, `CSR_MTVEC, `CSR_MCOUNTEREN, `CSR_MCOUNTINHIBIT,
                `CSR_MSCRATCH, `CSR_MEPC, `CSR_MCAUSE, `CSR_MTVAL, `CSR_MIP,
                12'h3A0, 12'h3A1,
                12'h3B0, 12'h3B1, 12'h3B2, 12'h3B3,
                12'h3B4, 12'h3B5, 12'h3B6, 12'h3B7,
                `CSR_MCYCLE, `CSR_MCYCLEH, `CSR_MINSTRET, `CSR_MINSTRETH,
                `CSR_CYCLE, `CSR_TIME, `CSR_INSTRET,
                `CSR_CYCLEH, `CSR_TIMEH, `CSR_INSTRETH,
                `CSR_MVENDORID, `CSR_MARCHID, `CSR_MIMPID, `CSR_MHARTID:
                    csr_valid = 1'b1;
                default: csr_valid = 1'b0;
            endcase
        end
    endfunction

    reg csr_illegal;
    reg [4:0] csr_cnt_bit;
    always @(*) begin
        csr_illegal = 1'b0;
        csr_cnt_bit = 5'd31;
        if (is_csr) begin
            if (!csr_valid(csr_addr)) csr_illegal = 1'b1;
            if (csr_addr[9:8] == 2'b10) csr_illegal = 1'b1;
            if (priv < csr_addr[9:8]) csr_illegal = 1'b1;
            if (csr_do_write && (csr_addr[11:10] == 2'b11)) csr_illegal = 1'b1;
            if ((csr_addr == `CSR_SATP) && (priv == `PRIV_S) && mstatus[20])
                csr_illegal = 1'b1;
            // User counter visibility
            case (csr_addr)
                `CSR_CYCLE, `CSR_CYCLEH: csr_cnt_bit = 5'd0;
                `CSR_TIME,  `CSR_TIMEH:  csr_cnt_bit = 5'd1;
                `CSR_INSTRET, `CSR_INSTRETH: csr_cnt_bit = 5'd2;
                default: csr_cnt_bit = 5'd31;
            endcase
            if (csr_cnt_bit != 5'd31) begin
                if ((priv < `PRIV_M) && !mcounteren[csr_cnt_bit]) csr_illegal = 1'b1;
                if ((priv < `PRIV_S) && !scounteren[csr_cnt_bit]) csr_illegal = 1'b1;
            end
        end
    end

    // Load/store alignment check
    wire ld_misaligned = is_load &&
                         (((dec_mem_size == 2'd1) && alu_y[0]) ||
                          ((dec_mem_size == 2'd2) && (alu_y[1:0] != 2'b00)));
    wire st_misaligned = is_store &&
                         (((dec_mem_size == 2'd1) && alu_y[0]) ||
                          ((dec_mem_size == 2'd2) && (alu_y[1:0] != 2'b00)));
    wire amo_misaligned = is_amo && (rs1_val[1:0] != 2'b00);

    // ------------------------------------------------------------------
    // PMP access checker (8 entries)
    // req = {x, w, r}
    // ------------------------------------------------------------------
    function pmp_ok;
        input [31:0] addr;
        input [1:0]  mode;
        input [2:0]  req;
        reg matched, allow, hit;
        reg [7:0] cfg;
        reg [1:0] A;
        reg [31:0] paddr, pmp_prev;
        reg [63:0] addr64, base64, top64, mask64, pmp64;
        reg [31:0] pmpsave;
        reg found_zero;
        integer i, k, t;
        begin
            addr64   = {32'd0, addr};
            matched  = 1'b0;
            allow    = 1'b0;
            pmp_prev = 32'd0;
            for (i = 0; i < 8; i = i + 1) begin
                cfg   = pmpcfg[i*8 +: 8];
                A     = cfg[4:3];
                paddr = pmpaddr[i*32 +: 32];
                hit   = 1'b0;
                if (A == 2'b01) begin
                    // TOR: [prev pmpaddr << 2, pmpaddr << 2)
                    base64 = {30'd0, pmp_prev, 2'b00};
                    top64  = {30'd0, paddr, 2'b00};
                    hit    = (addr64 >= base64) && (addr64 < top64);
                end else if (A == 2'b10) begin
                    // NA4
                    base64 = {30'd0, paddr, 2'b00};
                    hit    = (addr64 >= base64) && (addr64 < (base64 + 64'd4));
                end else if (A == 2'b11) begin
                    // NAPOT
                    found_zero = 1'b0;
                    t = 0;
                    for (k = 0; k < 32; k = k + 1) begin
                        if (!found_zero && !paddr[k]) begin
                            t = k;
                            found_zero = 1'b1;
                        end
                    end
                    if (!found_zero) begin
                        // all ones: whole address space
                        hit = 1'b1;
                    end else begin
                        mask64 = (64'd1 << (t + 3)) - 64'd1;
                        pmp64  = {32'd0, paddr};
                        base64 = (pmp64 & ~((64'd1 << t) - 64'd1)) << 2;
                        hit    = ((addr64 & ~mask64) == (base64 & ~mask64));
                    end
                end
                if (!matched && hit) begin
                    matched = 1'b1;
                    if ((mode == `PRIV_M) && !cfg[7]) begin
                        allow = 1'b1;
                    end else begin
                        allow = (req[2] ? cfg[2] : 1'b1) &&
                                (req[1] ? cfg[1] : 1'b1) &&
                                (req[0] ? cfg[0] : 1'b1);
                    end
                end
                pmp_prev = paddr;
            end
            if (!matched)
                allow = (mode == `PRIV_M);
            pmp_ok = allow;
        end
    endfunction

    // ------------------------------------------------------------------
    // Sv32 TLB (separate small I/D TLBs)
    // ------------------------------------------------------------------
    wire [19:0] i_vpn = pc[31:12];
    wire [19:0] d_vpn = m_addr[31:12];
    wire        vm_on = satp[31];
    wire        fetch_translate = vm_on && (priv != `PRIV_M);
    wire        data_translate  = vm_on && (priv != `PRIV_M);
    wire        sum_bit = mstatus[18];
    wire        mxr_bit = mstatus[19];

    // Data access permission requirements
    wire d_req_r = m_is_load || (m_is_amo && !m_is_sc);
    wire d_req_w = m_is_store || (m_is_amo && !m_is_lr);
    wire d_is_store_cause = m_is_store || (m_is_amo && !m_is_lr);

    // ITLB storage
    reg [TLB_N-1:0] itlb_valid;
    reg [19:0] itlb_vpn  [0:TLB_N-1];
    reg [8:0]  itlb_asid [0:TLB_N-1];
    reg [21:0] itlb_ppn  [0:TLB_N-1];
    reg [TLB_N-1:0] itlb_super, itlb_u, itlb_x, itlb_g;
    reg [2:0]  itlb_wr_idx;

    // DTLB storage
    reg [TLB_N-1:0] dtlb_valid;
    reg [19:0] dtlb_vpn  [0:TLB_N-1];
    reg [8:0]  dtlb_asid [0:TLB_N-1];
    reg [21:0] dtlb_ppn  [0:TLB_N-1];
    reg [TLB_N-1:0] dtlb_super, dtlb_u, dtlb_r, dtlb_w, dtlb_x, dtlb_g, dtlb_d;
    reg [2:0]  dtlb_wr_idx;

    // Instruction TLB lookup
    reg        i_tlb_allow, i_tlb_deny;
    reg [31:0] i_tlb_pa;
    integer    ii;
    always @(*) begin
        i_tlb_allow = 1'b0;
        i_tlb_deny  = 1'b0;
        i_tlb_pa    = pc;
        for (ii = 0; ii < TLB_N; ii = ii + 1) begin
            if (itlb_valid[ii] &&
                (itlb_super[ii] ? (i_vpn[19:10] == itlb_vpn[ii][19:10])
                                : (i_vpn == itlb_vpn[ii])) &&
                (itlb_g[ii] || (itlb_asid[ii] == satp[30:22]))) begin
                if (itlb_x[ii] && ((priv == `PRIV_U) ? itlb_u[ii] : !itlb_u[ii])) begin
                    i_tlb_allow = 1'b1;
                    i_tlb_pa    = itlb_super[ii] ? {itlb_ppn[ii][19:10], pc[21:12], pc[11:0]}
                                                 : {itlb_ppn[ii][19:0], pc[11:0]};
                end else begin
                    i_tlb_deny = 1'b1;
                end
            end
        end
    end

    // Data TLB lookup
    reg        d_tlb_allow, d_tlb_deny;
    reg [31:0] d_tlb_pa;
    reg        d_u_ok, d_r_ok, d_w_ok;
    always @(*) begin
        d_tlb_allow = 1'b0;
        d_tlb_deny  = 1'b0;
        d_tlb_pa    = m_addr;
        d_u_ok = 1'b0; d_r_ok = 1'b0; d_w_ok = 1'b0;
        for (ii = 0; ii < TLB_N; ii = ii + 1) begin
            if (dtlb_valid[ii] &&
                (dtlb_super[ii] ? (d_vpn[19:10] == dtlb_vpn[ii][19:10])
                                : (d_vpn == dtlb_vpn[ii])) &&
                (dtlb_g[ii] || (dtlb_asid[ii] == satp[30:22]))) begin
                d_u_ok = (priv == `PRIV_U) ? dtlb_u[ii] : (!dtlb_u[ii] || sum_bit);
                d_r_ok = dtlb_r[ii] || (mxr_bit && dtlb_x[ii]);
                d_w_ok = dtlb_w[ii];
                if (d_u_ok && (!d_req_r || d_r_ok) && (!d_req_w || d_w_ok)) begin
                    if (d_req_w && !dtlb_d[ii]) begin
                        // D bit not yet set: treat as miss and re-walk
                        d_tlb_deny = 1'b0;
                    end else begin
                        d_tlb_allow = 1'b1;
                        d_tlb_pa = dtlb_super[ii] ? {dtlb_ppn[ii][19:10], m_addr[21:12], m_addr[11:0]}
                                                  : {dtlb_ppn[ii][19:0], m_addr[11:0]};
                    end
                end else begin
                    d_tlb_deny = 1'b1;
                end
            end
        end
    end

    // ------------------------------------------------------------------
    // Sv32 page-table walker
    // ------------------------------------------------------------------
    reg [2:0]  w_state;
    reg        w_is_d, w_is_fetch, w_write;
    reg        w_req_r, w_req_w;
    reg [31:0] w_va;
    reg [1:0]  w_priv;
    reg        w_sum, w_mxr;
    reg [21:0] w_root;
    reg [8:0]  w_asid;
    reg [21:0] w_next_ppn;
    reg [31:0] w_pte, w_pte_addr;
    reg [21:0] w_leaf_ppn;
    reg        w_leaf_super, w_leaf_u, w_leaf_r, w_leaf_w, w_leaf_x, w_leaf_g, w_leaf_d;
    reg        d_fault_pending;
    reg [3:0]  d_fault_cause;
    reg [31:0] d_fault_tval;
    reg        i_fault_pending;
    reg [31:0] i_fault_va;
    reg        ifault_wait;

    // Walker PTE read/write indicators for external memory subsystem
    assign ptw_re = (w_state == W_L1) || (w_state == W_L0);
    assign ptw_we = (w_state == W_WRITE);

    function pte_perm_ok;
        input r, w, x, u;
        input is_fetch, req_r, req_w;
        input [1:0] mode;
        input sum, mxr;
        reg u_ok, p_ok;
        begin
            if (mode == `PRIV_U)
                u_ok = u;
            else if (mode == `PRIV_S) begin
                if (is_fetch) u_ok = !u;
                else          u_ok = !u || sum;
            end else
                u_ok = 1'b1;
            if (is_fetch)
                p_ok = x;
            else
                p_ok = (!req_r || r || (mxr && x)) && (!req_w || w);
            pte_perm_ok = u_ok && p_ok;
        end
    endfunction

    // PTE fields (valid in W_L1 / W_L0 when dmem_rdata is the PTE)
    wire [31:0] wp = dmem_rdata;
    wire        wp_v = wp[0];
    wire        wp_r = wp[1];
    wire        wp_w = wp[2];
    wire        wp_x = wp[3];
    wire        wp_u = wp[4];
    wire        wp_g = wp[5];
    wire        wp_a = wp[6];
    wire        wp_d = wp[7];
    wire [21:0] wp_ppn = wp[31:10];

    wire wp_invalid = !wp_v || (!wp_r && wp_w);
    wire wp_leaf    = wp_r || wp_x;
    wire wp_perm    = pte_perm_ok(wp_r, wp_w, wp_x, wp_u, w_is_fetch,
                                  w_req_r, w_req_w, w_priv, w_sum, w_mxr);
    wire wp_super_bad = (w_state == W_L1) && (wp_ppn[9:0] != 10'd0);
    wire wp_need_write = !wp_a || (w_write && !wp_d);

    wire w_fault_comb =
        ((w_state == W_L1) && (wp_invalid || (wp_leaf && (wp_super_bad || !wp_perm)))) ||
        ((w_state == W_L0) && (wp_invalid || !wp_leaf || !wp_perm));
    wire w_go_l0 = (w_state == W_L1) && !wp_invalid && !wp_leaf;
    wire w_go_write =
        ((w_state == W_L1) && !wp_invalid && wp_leaf && !wp_super_bad && wp_perm && wp_need_write) ||
        ((w_state == W_L0) && !wp_invalid && wp_leaf && wp_perm && wp_need_write);
    wire w_direct_fill =
        ((w_state == W_L1) && !wp_invalid && wp_leaf && !wp_super_bad && wp_perm && !wp_need_write) ||
        ((w_state == W_L0) && !wp_invalid && wp_leaf && wp_perm && !wp_need_write);
    wire w_fill_en = w_direct_fill || (w_state == W_WRITE);

    wire [3:0] w_fault_cause = w_is_fetch ? `CAUSE_INSTR_PAGE :
                               (w_write ? `CAUSE_STORE_PAGE : `CAUSE_LOAD_PAGE);

    wire [21:0] w_fill_ppn   = (w_state == W_WRITE) ? w_leaf_ppn : wp_ppn;
    wire        w_fill_super = (w_state == W_WRITE) ? w_leaf_super : (w_state == W_L1);
    wire        w_fill_u     = (w_state == W_WRITE) ? w_leaf_u : wp_u;
    wire        w_fill_r     = (w_state == W_WRITE) ? w_leaf_r : wp_r;
    wire        w_fill_w     = (w_state == W_WRITE) ? w_leaf_w : wp_w;
    wire        w_fill_x     = (w_state == W_WRITE) ? w_leaf_x : wp_x;
    wire        w_fill_g     = (w_state == W_WRITE) ? w_leaf_g : wp_g;
    wire        w_fill_d     = (w_state == W_WRITE) ? w_leaf_d : wp_d;

    wire [31:0] ptw_addr = (w_state == W_L1) ? {w_root[19:0], w_va[31:22], 2'b00} :
                           (w_state == W_L0) ? {w_next_ppn[19:0], w_va[21:12], 2'b00} :
                           (w_state == W_WRITE) ? w_pte_addr : 32'd0;

    // Data access classification / MMU stalls
    wire d_access = m_valid && !m_exc && (m_is_load || m_is_store || m_is_amo);
    wire d_need_trans = d_access && data_translate;
    wire d_tlb_deny_fault = d_need_trans && d_tlb_deny;
    wire d_miss = d_need_trans && !d_tlb_allow && !d_tlb_deny && !d_fault_pending;
    wire mem_mmu_stall = d_miss || ((w_state != W_IDLE) && w_is_d);
    wire [31:0] d_phys = (data_translate && d_tlb_allow) ? d_tlb_pa : m_addr;

    // PMP checks
    wire fetch_pmp_ok = pmp_ok(ex_paddr, priv, 3'b100);
    wire d_pmp_ok = pmp_ok(d_phys, priv, {1'b0, d_req_w, d_req_r});
    wire mem_pmp_fault = m_valid && !m_exc && !d_fault_pending && !d_tlb_deny_fault &&
                         !mem_mmu_stall && (m_is_load || m_is_store || m_is_amo) &&
                         !d_pmp_ok;

    wire d_mem_fault = d_fault_pending || d_tlb_deny_fault || mem_pmp_fault;
    wire [3:0] d_mem_fault_cause =
        d_fault_pending ? d_fault_cause :
        d_tlb_deny_fault ? (d_is_store_cause ? `CAUSE_STORE_PAGE : `CAUSE_LOAD_PAGE) :
                           (d_is_store_cause ? `CAUSE_STORE_ACCESS : `CAUSE_LOAD_ACCESS);
    wire [31:0] d_mem_fault_tval = d_fault_pending ? d_fault_tval : m_addr;
    wire m_exc_eff = m_exc || d_mem_fault;
    wire [3:0] m_cause_eff = d_mem_fault ? d_mem_fault_cause : m_cause;
    wire [31:0] m_tval_eff = d_mem_fault ? d_mem_fault_tval : m_tval;

    // Instruction fetch physical address
    wire [31:0] if_paddr = (fetch_translate && i_tlb_allow) ? i_tlb_pa : pc;
    wire        if_tlb_deny = fetch_translate && i_tlb_deny;
    assign imem_addr = if_paddr;

    // Exception detection (all exceptions are committed in MEM)
    always @(*) begin
        ex_exc   = 1'b0;
        ex_cause = `CAUSE_ILLEGAL_INSTR;
        ex_tval  = ex_instr;
        if (ex_inj) begin
            ex_exc   = 1'b1;
            ex_cause = ex_inj_cause;
            ex_tval  = ex_inj_tval;
        end else if (!fetch_pmp_ok) begin
            ex_exc   = 1'b1;
            ex_cause = `CAUSE_INSTR_ACCESS;
            ex_tval  = ex_pc;
        end else if (dec_illegal || csr_illegal) begin
            ex_exc   = 1'b1;
            ex_cause = `CAUSE_ILLEGAL_INSTR;
            ex_tval  = ex_instr;
        end else if (is_ecall) begin
            ex_exc   = 1'b1;
            ex_cause = (priv == `PRIV_U) ? `CAUSE_ECALL_U :
                       (priv == `PRIV_S) ? `CAUSE_ECALL_S : `CAUSE_ECALL_M;
            ex_tval  = 32'd0;
        end else if (is_ebreak) begin
            ex_exc   = 1'b1;
            ex_cause = `CAUSE_BREAKPOINT;
            ex_tval  = ex_pc;
        end else if (is_mret && (priv != `PRIV_M)) begin
            ex_exc   = 1'b1;
            ex_cause = `CAUSE_ILLEGAL_INSTR;
            ex_tval  = ex_instr;
        end else if (is_sret && ((priv == `PRIV_U) ||
                                 ((priv == `PRIV_S) && mstatus[22]))) begin
            ex_exc   = 1'b1;
            ex_cause = `CAUSE_ILLEGAL_INSTR;
            ex_tval  = ex_instr;
        end else if (is_sfence && ((priv == `PRIV_U) ||
                                   ((priv == `PRIV_S) && mstatus[20]))) begin
            ex_exc   = 1'b1;
            ex_cause = `CAUSE_ILLEGAL_INSTR;
            ex_tval  = ex_instr;
        end else if (is_wfi && (priv < `PRIV_M) && mstatus[21]) begin
            ex_exc   = 1'b1;
            ex_cause = `CAUSE_ILLEGAL_INSTR;
            ex_tval  = ex_instr;
        end else if ((is_jal || is_jalr || (is_branch && branch_cond)) &&
                     (ex_target[1:0] != 2'b00)) begin
            ex_exc   = 1'b1;
            ex_cause = `CAUSE_INSTR_MISALIGNED;
            ex_tval  = ex_target;
        end else if (ld_misaligned) begin
            ex_exc   = 1'b1;
            ex_cause = `CAUSE_LOAD_MISALIGNED;
            ex_tval  = alu_y;
        end else if (st_misaligned) begin
            ex_exc   = 1'b1;
            ex_cause = `CAUSE_STORE_MISALIGNED;
            ex_tval  = alu_y;
        end else if (amo_misaligned) begin
            ex_exc   = 1'b1;
            ex_cause = `CAUSE_STORE_MISALIGNED;
            ex_tval  = rs1_val;
        end
    end

    // EX results
    wire [31:0] ex_pc_plus4 = ex_pc + 32'd4;
    wire [31:0] ex_result   = (dec_wb_sel == WB_PC4) ? ex_pc_plus4 :
                              (dec_wb_sel == WB_CSR) ? csr_rdata :
                              (dec_wb_sel == WB_LOAD) ? alu_y :
                              is_mul ? mul_q :
                              is_div ? ex_div_val : alu_y;
    wire        ex_rd_we    = dec_reg_we && (rd != 5'd0);
    wire        ex_csr_we   = is_csr && csr_do_write && !ex_exc;
    wire        ex_serialize = is_csr || is_mret || is_sret || is_fencei || is_sfence;
    wire [31:0] ex_ret_target = is_mret ? mepc : sepc;

    // ------------------------------------------------------------------
    // MEM stage
    // ------------------------------------------------------------------
    // Load data extraction
    wire [31:0] ld_shift = dmem_rdata >> {m_addr[1:0], 3'b000};
    wire [7:0]  ld_byte  = ld_shift[7:0];
    wire [15:0] ld_half = m_addr[1] ? dmem_rdata[31:16] : dmem_rdata[15:0];
    reg  [31:0] m_load_data;
    always @(*) begin
        case (m_mem_size)
            2'd0: m_load_data = m_mem_unsigned ? {24'd0, ld_byte} :
                                                  {{24{ld_byte[7]}}, ld_byte};
            2'd1: m_load_data = m_mem_unsigned ? {16'd0, ld_half} :
                                                  {{16{ld_half[15]}}, ld_half};
            default: m_load_data = dmem_rdata;
        endcase
    end

    // Store byte lanes
    reg [31:0] m_store_wdata;
    reg [3:0]  m_store_be;
    always @(*) begin
        m_store_wdata = m_wdata_raw;
        m_store_be    = 4'b0000;
        if (m_is_store) begin
            case (m_mem_size)
                2'd0: begin
                    m_store_be    = 4'b0001 << m_addr[1:0];
                    m_store_wdata = m_wdata_raw << (8 * m_addr[1:0]);
                end
                2'd1: begin
                    m_store_be    = m_addr[1] ? 4'b1100 : 4'b0011;
                    m_store_wdata = m_wdata_raw << (m_addr[1] ? 16 : 0);
                end
                default: begin
                    m_store_be    = 4'b1111;
                    m_store_wdata = m_wdata_raw;
                end
            endcase
        end
    end

    // ------------------------------------------------------------------
    // RV32A: AMO read-modify-write in MEM (combinational read, write at posedge)
    // ------------------------------------------------------------------
    wire [31:0] amo_old = dmem_rdata;
    wire signed [31:0] amo_a_s = $signed(amo_old);
    wire signed [31:0] amo_b_s = $signed(m_wdata_raw);
    reg  [31:0] amo_new;
    always @(*) begin
        case (m_amo_funct5)
            5'b00001: amo_new = m_wdata_raw;                                   // AMOSWAP
            5'b00000: amo_new = amo_old + m_wdata_raw;                         // AMOADD
            5'b00100: amo_new = amo_old ^ m_wdata_raw;                         // AMOXOR
            5'b01100: amo_new = amo_old & m_wdata_raw;                         // AMOAND
            5'b01000: amo_new = amo_old | m_wdata_raw;                         // AMOOR
            5'b10000: amo_new = (amo_a_s < amo_b_s) ? amo_old : m_wdata_raw;   // AMOMIN
            5'b10100: amo_new = (amo_a_s > amo_b_s) ? amo_old : m_wdata_raw;   // AMOMAX
            5'b11000: amo_new = (amo_old < m_wdata_raw) ? amo_old : m_wdata_raw; // AMOMINU
            5'b11100: amo_new = (amo_old > m_wdata_raw) ? amo_old : m_wdata_raw; // AMOMAXU
            default:  amo_new = m_wdata_raw;
        endcase
    end

    reg        resv_valid;
    reg [29:0] resv_addr;
    wire       sc_fail = !(resv_valid && (resv_addr == d_phys[31:2]));
    wire       amo_we  = m_is_amo && !m_is_lr && !(m_is_sc && sc_fail);

    // Interrupt selection (standard priority: MEI, MSI, MTI, SEI, SSI, STI)
    function [4:0] pick_irq;
        input [31:0] p;
        begin
            if (p[11])      pick_irq = {1'b1, `IRQ_MEI};
            else if (p[3])  pick_irq = {1'b1, `IRQ_MSI};
            else if (p[7])  pick_irq = {1'b1, `IRQ_MTI};
            else if (p[9])  pick_irq = {1'b1, `IRQ_SEI};
            else if (p[1])  pick_irq = {1'b1, `IRQ_SSI};
            else if (p[5])  pick_irq = {1'b1, `IRQ_STI};
            else            pick_irq = 5'd0;
        end
    endfunction

    wire [31:0] pending   = mip & mie;
    wire [31:0] pending_m = pending & ~mideleg;
    wire [31:0] pending_s = pending &  mideleg;
    wire        m_irq_en  = (priv != `PRIV_M) || mstatus[3];
    wire        s_irq_en  = (priv == `PRIV_U) || ((priv == `PRIV_S) && mstatus[1]);
    wire [4:0]  m_irq_sel = pick_irq(pending_m);
    wire [4:0]  s_irq_sel = pick_irq(pending_s);
    wire        m_irq_ok  = m_irq_sel[4] && m_irq_en;
    wire        s_irq_ok  = s_irq_sel[4] && s_irq_en;
    wire        irq_ok    = m_irq_ok || s_irq_ok;
    wire        irq_to_s  = !m_irq_ok && s_irq_ok;
    wire [3:0]  irq_code  = m_irq_ok ? m_irq_sel[3:0] : s_irq_sel[3:0];

    wire        irq_take   = m_valid && !m_exc_eff && irq_ok && !mem_mmu_stall;
    wire        exc_take   = m_valid && m_exc_eff;
    wire        trap_taken = exc_take || irq_take;
    wire        trap_irq   = irq_take;
    wire [3:0]  trap_code  = exc_take ? m_cause_eff : irq_code;
    wire        trap_to_s  = exc_take ? ((priv != `PRIV_M) && medeleg[{1'b0, m_cause_eff}]) : irq_to_s;
    wire [31:0] trap_tval  = exc_take ? m_tval_eff : 32'd0;
    wire [31:0] tvec       = trap_to_s ? stvec : mtvec;
    wire        tvec_vect  = (tvec[1:0] == 2'b01);
    wire [31:0] trap_target = {tvec[31:2], 2'b00} +
                              ((trap_irq && tvec_vect) ? {26'd0, trap_code, 2'b00} : 32'd0);

    wire        serialize_commit = m_valid && !m_exc_eff && !irq_take &&
                                   m_serialize && !mem_mmu_stall;
    wire        mret_commit      = serialize_commit && m_mret;
    wire        sret_commit      = serialize_commit && m_sret;
    wire        csr_commit_we    = m_valid && m_csr_we && !m_exc_eff &&
                                   !irq_take && !mem_mmu_stall;
    wire        mem_event        = trap_taken || serialize_commit;
    wire        instret          = m_valid && !trap_taken && !mem_mmu_stall;

    // TLB flush on satp write or sfence.vma commit
    wire        tlb_flush = (csr_commit_we && (m_csr_addr == `CSR_SATP)) ||
                            (serialize_commit && m_sfence);

    // Multi-cycle divide / pipelined multiply control
    wire div_start   = ex_valid && !ex_exc && is_div && !div_by_zero &&
                       !div_busy && !div_done && !mem_event;
    wire div_advance = ex_valid && !ex_exc && is_div && div_done && !mem_event;
    wire ex_stall_mul = ex_valid && !ex_exc && is_mul && !mul_pending &&
                        !mem_event;
    wire ex_stall_div = ex_valid && !ex_exc && is_div && !div_by_zero &&
                        !div_done && !mem_event;
    wire ex_stall    = ex_stall_div || ex_stall_mul;
    wire inject_fault = (i_fault_pending || ifault_wait) && !ex_stall;

    // Instruction fetch MMU stall
    wire fetch_advance = !mem_event && !ex_stall && !ex_redirect_flush &&
                         !ex_pred_miss && !(ex_valid && ex_exc) && !mem_mmu_stall;
    wire i_miss = fetch_translate && !i_tlb_allow && !i_tlb_deny &&
                  fetch_advance && !i_fault_pending;
    wire if_mmu_stall = i_miss || ((w_state != W_IDLE) && !w_is_d);

    assign mem_fwd_en   = m_valid && m_rd_we && !mem_mmu_stall;
    assign mem_fwd_data = m_is_amo ? (m_is_sc ? {31'd0, sc_fail} : amo_old) :
                          (m_wb_sel == WB_LOAD) ? m_load_data : m_result;
    assign rf_we        = m_valid && m_rd_we && !m_exc_eff && !trap_taken &&
                          !mem_mmu_stall;

    wire [31:0] m_paddr_eff = (data_translate && d_tlb_allow) ? d_tlb_pa : m_addr;
    assign dmem_addr  = (w_state != W_IDLE) ? ptw_addr : m_paddr_eff;
    assign dmem_wdata = (w_state == W_WRITE) ? w_pte :
                        m_is_amo ? (m_is_sc ? m_wdata_raw : amo_new) : m_store_wdata;
    assign dmem_be    = (w_state == W_WRITE) ? 4'b1111 :
                        m_is_amo ? 4'b1111 : m_store_be;
    wire   mem_store_we = m_valid && !m_exc_eff && !trap_taken && !mem_mmu_stall &&
                          (m_is_store || amo_we);
    assign dmem_we    = (w_state == W_WRITE) ? 1'b1 : mem_store_we;
    assign dmem_re    = m_valid && !m_exc_eff && !trap_taken && !mem_mmu_stall &&
                        (m_is_load || m_is_amo) &&
                        (w_state == W_IDLE);

    assign dbg_trap = trap_taken;

    wire [31:0] redirect_pc = trap_taken ? trap_target :
                              serialize_commit ?
                                  ((m_mret || m_sret) ? m_ret_target : (m_pc + 32'd4)) :
                              ex_redirect ? ex_target : (pc + 32'd4);

    // ------------------------------------------------------------------
    // CSR file
    // ------------------------------------------------------------------
    rv_csr u_csr (
        .clk            (clk),
        .rst            (rst),
        .csr_raddr_i    (csr_addr),
        .csr_rdata_o    (csr_rdata),
        .csr_waddr_i    (m_csr_addr),
        .csr_we_i       (csr_commit_we),
        .csr_wdata_i    (m_csr_wdata),
        .trap_i         (trap_taken),
        .trap_to_s_i    (trap_to_s),
        .trap_irq_i     (trap_irq),
        .trap_code_i    ({1'b0, trap_code}),
        .trap_tval_i    (trap_tval),
        .trap_epc_i     (m_pc),
        .trap_from_priv_i(priv),
        .mret_i         (mret_commit),
        .sret_i         (sret_commit),
        .instret_i      (instret),
        .irq_msip_i     (irq_msip),
        .irq_mtip_i     (irq_mtip),
        .irq_meip_i     (irq_meip),
        .irq_seip_i     (irq_seip),
        .mtime_i        (mtime_i),
        .priv_o         (priv),
        .mstatus_o      (mstatus),
        .medeleg_o      (medeleg),
        .mideleg_o      (mideleg),
        .mie_o          (mie),
        .mip_o          (mip),
        .mip_sw_o       (mip_sw),
        .mtvec_o        (mtvec),
        .stvec_o        (stvec),
        .mepc_o         (mepc),
        .sepc_o         (sepc),
        .mcounteren_o   (mcounteren),
        .scounteren_o   (scounteren),
        .satp_o         (satp),
        .mcycle_o       (mcycle),
        .minstret_o     (minstret),
        .pmpcfg_o       (pmpcfg),
        .pmpaddr_o      (pmpaddr)
    );

    // ------------------------------------------------------------------
    // Sequential pipeline control
    // ------------------------------------------------------------------
    always @(posedge clk) begin
        if (rst) begin
            pc            <= RESET_VEC;
            ex_valid      <= 1'b0;
            ex_pc         <= 32'd0;
            ex_instr      <= 32'd0;
            ex_paddr      <= 32'd0;
            ex_inj        <= 1'b0;
            ex_inj_cause  <= 4'd0;
            ex_inj_tval   <= 32'd0;
            ex_pred_taken <= 1'b0;
            m_valid       <= 1'b0;
            m_pc          <= 32'd0;
            m_rd          <= 5'd0;
            m_rd_we       <= 1'b0;
            m_wb_sel      <= 2'd0;
            m_result      <= 32'd0;
            m_is_load     <= 1'b0;
            m_is_store    <= 1'b0;
            m_is_amo      <= 1'b0;
            m_is_lr       <= 1'b0;
            m_is_sc       <= 1'b0;
            m_amo_funct5  <= 5'd0;
            m_mem_size    <= 2'd0;
            m_mem_unsigned<= 1'b0;
            m_addr        <= 32'd0;
            m_wdata_raw   <= 32'd0;
            m_exc         <= 1'b0;
            m_cause       <= 4'd0;
            m_tval        <= 32'd0;
            m_csr_we      <= 1'b0;
            m_csr_addr    <= 12'd0;
            m_csr_wdata   <= 32'd0;
            m_serialize   <= 1'b0;
            m_mret        <= 1'b0;
            m_sret        <= 1'b0;
            m_sfence      <= 1'b0;
            m_ret_target  <= 32'd0;
            mul_q         <= 32'd0;
            mul_pending   <= 1'b0;
        end else if (mem_mmu_stall) begin
            // Data translation walk in progress: freeze entire pipeline
        end else if (mem_event) begin
            // MEM instruction commits / traps; kill EX and redirect
            m_valid       <= 1'b0;
            ex_valid      <= 1'b0;
            ex_pred_taken <= 1'b0;
            pc            <= redirect_pc;
            mul_pending   <= 1'b0;
        end else if (inject_fault) begin
            // Instruction fetch page fault for i_fault_va.  The instruction
            // held in EX (if any) still has to commit first, so advance it
            // into MEM and inject the fault into EX; the fault then drains
            // through MEM and takes the trap with mepc = i_fault_va.
            m_valid <= ex_valid;
            if (ex_valid) begin
                m_pc           <= ex_pc;
                m_rd           <= rd;
                m_rd_we        <= ex_rd_we;
                m_wb_sel       <= dec_wb_sel;
                m_result       <= ex_result;
                m_is_load      <= is_load;
                m_is_store     <= is_store;
                m_is_amo       <= is_amo;
                m_is_lr        <= is_lr;
                m_is_sc        <= is_sc;
                m_amo_funct5   <= dec_amo_funct5;
                m_mem_size     <= dec_mem_size;
                m_mem_unsigned <= dec_mem_unsigned;
                m_addr         <= alu_y;
                m_wdata_raw    <= rs2_val;
                m_exc          <= ex_exc;
                m_cause        <= ex_cause;
                m_tval         <= ex_tval;
                m_csr_we       <= ex_csr_we;
                m_csr_addr     <= csr_addr;
                m_csr_wdata    <= csr_wdata;
                m_serialize    <= ex_serialize;
                m_mret         <= is_mret;
                m_sret         <= is_sret;
                m_sfence       <= is_sfence;
                m_ret_target   <= ex_ret_target;
            end else begin
                m_pc           <= 32'd0;
                m_rd           <= 5'd0;
                m_rd_we        <= 1'b0;
                m_wb_sel       <= 2'd0;
                m_result       <= 32'd0;
                m_is_load      <= 1'b0;
                m_is_store     <= 1'b0;
                m_is_amo       <= 1'b0;
                m_is_lr        <= 1'b0;
                m_is_sc        <= 1'b0;
                m_amo_funct5   <= 5'd0;
                m_mem_size     <= 2'd0;
                m_mem_unsigned <= 1'b0;
                m_addr         <= 32'd0;
                m_wdata_raw    <= 32'd0;
                m_exc          <= 1'b0;
                m_cause        <= 4'd0;
                m_tval         <= 32'd0;
                m_csr_we       <= 1'b0;
                m_csr_addr     <= 12'd0;
                m_csr_wdata    <= 32'd0;
                m_serialize    <= 1'b0;
                m_mret         <= 1'b0;
                m_sret         <= 1'b0;
                m_sfence       <= 1'b0;
                m_ret_target   <= 32'd0;
            end
            ex_valid      <= 1'b1;
            ex_pc         <= i_fault_va;
            ex_paddr      <= i_fault_va;
            ex_instr      <= 32'd0;
            ex_inj        <= 1'b1;
            ex_inj_cause  <= `CAUSE_INSTR_PAGE;
            ex_inj_tval   <= i_fault_va;
            ex_pred_taken <= 1'b0;
            pc            <= i_fault_va + 32'd4;
            mul_pending   <= 1'b0;
        end else if (if_mmu_stall) begin
            // Instruction translation walk: hold IF/EX, drain MEM
            m_valid  <= 1'b0;
        end else if (ex_stall) begin
            // Multi-cycle instruction in EX: MEM drains, EX and IF hold
            m_valid  <= 1'b0;
            if (ex_stall_mul) begin
                mul_q       <= mul_res;
                mul_pending <= 1'b1;
            end
        end else begin
            // Advance EX -> MEM
            m_valid     <= ex_valid;
            mul_pending <= 1'b0;
            if (ex_valid) begin
                m_pc           <= ex_pc;
                m_rd           <= rd;
                m_rd_we        <= ex_rd_we;
                m_wb_sel       <= dec_wb_sel;
                m_result       <= ex_result;
                m_is_load      <= is_load;
                m_is_store     <= is_store;
                m_is_amo       <= is_amo;
                m_is_lr        <= is_lr;
                m_is_sc        <= is_sc;
                m_amo_funct5   <= dec_amo_funct5;
                m_mem_size     <= dec_mem_size;
                m_mem_unsigned <= dec_mem_unsigned;
                m_addr         <= alu_y;
                m_wdata_raw    <= rs2_val;
                m_exc          <= ex_exc;
                m_cause        <= ex_cause;
                m_tval         <= ex_tval;
                m_csr_we       <= ex_csr_we;
                m_csr_addr     <= csr_addr;
                m_csr_wdata    <= csr_wdata;
                m_serialize    <= ex_serialize;
                m_mret         <= is_mret;
                m_sret         <= is_sret;
                m_sfence       <= is_sfence;
                m_ret_target   <= ex_ret_target;
            end else begin
                m_pc           <= 32'd0;
                m_rd           <= 5'd0;
                m_rd_we        <= 1'b0;
                m_wb_sel       <= 2'd0;
                m_result       <= 32'd0;
                m_is_load      <= 1'b0;
                m_is_store     <= 1'b0;
                m_is_amo       <= 1'b0;
                m_is_lr        <= 1'b0;
                m_is_sc        <= 1'b0;
                m_amo_funct5   <= 5'd0;
                m_mem_size     <= 2'd0;
                m_mem_unsigned <= 1'b0;
                m_addr         <= 32'd0;
                m_wdata_raw    <= 32'd0;
                m_exc          <= 1'b0;
                m_cause        <= 4'd0;
                m_tval         <= 32'd0;
                m_csr_we       <= 1'b0;
                m_csr_addr     <= 12'd0;
                m_csr_wdata    <= 32'd0;
                m_serialize    <= 1'b0;
                m_mret         <= 1'b0;
                m_sret         <= 1'b0;
                m_sfence       <= 1'b0;
                m_ret_target   <= 32'd0;
            end

            // IF/EX advance or branch redirect
            if (ex_redirect_flush) begin
                // mispredict: actually taken, predicted not taken
                ex_valid      <= 1'b0;
                ex_pred_taken <= 1'b0;
                pc            <= ex_target;
            end else if (ex_pred_miss) begin
                // mispredict: predicted taken, actually not taken
                ex_valid      <= 1'b0;
                ex_pred_taken <= 1'b0;
                pc            <= ex_pc + 32'd4;
            end else if (if_tlb_deny) begin
                ex_valid      <= 1'b1;
                ex_pc         <= pc;
                ex_paddr      <= pc;
                ex_instr      <= 32'd0;
                ex_inj        <= 1'b1;
                ex_inj_cause  <= `CAUSE_INSTR_PAGE;
                ex_inj_tval   <= pc;
                ex_pred_taken <= 1'b0;
                pc            <= pc + 32'd4;
            end else begin
                ex_valid      <= 1'b1;
                ex_pc         <= pc;
                ex_paddr      <= if_paddr;
                ex_instr      <= imem_rdata;
                ex_inj        <= 1'b0;
                ex_inj_cause  <= 4'd0;
                ex_inj_tval   <= 32'd0;
                ex_pred_taken <= if_pred_taken;
                pc            <= if_pred_taken ? if_btarget : (pc + 32'd4);
            end
        end
    end

    // Hold an instruction-fetch page fault while a multi-cycle divide is
    // still occupying EX (i_fault_pending is a single-cycle pulse).
    always @(posedge clk) begin
        if (rst)
            ifault_wait <= 1'b0;
        else if (mem_event)
            ifault_wait <= 1'b0;
        else if (i_fault_pending)
            ifault_wait <= !inject_fault;
        else if (inject_fault)
            ifault_wait <= 1'b0;
    end

    // ------------------------------------------------------------------
    // Sv32 walker + TLB update
    // ------------------------------------------------------------------
    always @(posedge clk) begin
        if (rst) begin
            w_state        <= W_IDLE;
            w_is_d         <= 1'b0;
            w_is_fetch     <= 1'b0;
            w_write        <= 1'b0;
            w_req_r        <= 1'b0;
            w_req_w        <= 1'b0;
            w_va           <= 32'd0;
            w_priv         <= `PRIV_M;
            w_sum          <= 1'b0;
            w_mxr          <= 1'b0;
            w_root         <= 22'd0;
            w_asid         <= 9'd0;
            w_next_ppn     <= 22'd0;
            w_pte          <= 32'd0;
            w_pte_addr     <= 32'd0;
            w_leaf_ppn     <= 22'd0;
            w_leaf_super   <= 1'b0;
            w_leaf_u       <= 1'b0;
            w_leaf_r       <= 1'b0;
            w_leaf_w       <= 1'b0;
            w_leaf_x       <= 1'b0;
            w_leaf_g       <= 1'b0;
            w_leaf_d       <= 1'b0;
            d_fault_pending<= 1'b0;
            d_fault_cause  <= 4'd0;
            d_fault_tval   <= 32'd0;
            i_fault_pending<= 1'b0;
            i_fault_va     <= 32'd0;
            itlb_valid     <= {TLB_N{1'b0}};
            dtlb_valid     <= {TLB_N{1'b0}};
            itlb_super     <= {TLB_N{1'b0}};
            itlb_u         <= {TLB_N{1'b0}};
            itlb_x         <= {TLB_N{1'b0}};
            itlb_g         <= {TLB_N{1'b0}};
            dtlb_super     <= {TLB_N{1'b0}};
            dtlb_u         <= {TLB_N{1'b0}};
            dtlb_r         <= {TLB_N{1'b0}};
            dtlb_w         <= {TLB_N{1'b0}};
            dtlb_x         <= {TLB_N{1'b0}};
            dtlb_g         <= {TLB_N{1'b0}};
            dtlb_d         <= {TLB_N{1'b0}};
            itlb_wr_idx    <= 3'd0;
            dtlb_wr_idx    <= 3'd0;
        end else begin
            d_fault_pending <= 1'b0;
            i_fault_pending <= 1'b0;

            case (w_state)
                W_IDLE: begin
                    if (d_miss) begin
                        w_is_d     <= 1'b1;
                        w_is_fetch <= 1'b0;
                        w_va       <= m_addr;
                        w_write    <= d_req_w;
                        w_req_r    <= d_req_r;
                        w_req_w    <= d_req_w;
                        w_priv     <= priv;
                        w_sum      <= mstatus[18];
                        w_mxr      <= mstatus[19];
                        w_root     <= satp[21:0];
                        w_asid     <= satp[30:22];
                        w_state    <= W_L1;
                    end else if (i_miss) begin
                        w_is_d     <= 1'b0;
                        w_is_fetch <= 1'b1;
                        w_va       <= pc;
                        w_write    <= 1'b0;
                        w_req_r    <= 1'b0;
                        w_req_w    <= 1'b0;
                        w_priv     <= priv;
                        w_sum      <= mstatus[18];
                        w_mxr      <= mstatus[19];
                        w_root     <= satp[21:0];
                        w_asid     <= satp[30:22];
                        w_state    <= W_L1;
                    end
                end
                W_L1, W_L0: begin
                    if (w_fault_comb) begin
                        if (w_is_d) begin
                            d_fault_pending <= 1'b1;
                            d_fault_cause   <= w_fault_cause;
                            d_fault_tval    <= w_va;
                        end else begin
                            i_fault_pending <= 1'b1;
                            i_fault_va      <= w_va;
                        end
                        w_state <= W_IDLE;
                    end else if (w_go_l0) begin
                        w_next_ppn <= wp_ppn;
                        w_state    <= W_L0;
                    end else if (w_go_write) begin
                        w_pte        <= wp | 32'h0000_0040 |
                                        (w_write ? 32'h0000_0080 : 32'h0000_0000);
                        w_pte_addr   <= ptw_addr;
                        w_leaf_ppn   <= wp_ppn;
                        w_leaf_super <= (w_state == W_L1);
                        w_leaf_u     <= wp_u;
                        w_leaf_r     <= wp_r;
                        w_leaf_w     <= wp_w;
                        w_leaf_x     <= wp_x;
                        w_leaf_g     <= wp_g;
                        w_leaf_d     <= w_write ? 1'b1 : wp_d;
                        w_state      <= W_WRITE;
                    end else begin
                        // direct TLB fill
                        w_state <= W_IDLE;
                    end
                end
                W_WRITE: begin
                    w_state <= W_IDLE;
                end
                default: w_state <= W_IDLE;
            endcase

            // TLB fill
            if (w_fill_en) begin
                if (w_is_d) begin
                    dtlb_valid[dtlb_wr_idx] <= 1'b1;
                    dtlb_vpn[dtlb_wr_idx]   <= w_va[31:12];
                    dtlb_asid[dtlb_wr_idx]  <= w_asid;
                    dtlb_ppn[dtlb_wr_idx]   <= w_fill_ppn;
                    dtlb_super[dtlb_wr_idx] <= w_fill_super;
                    dtlb_u[dtlb_wr_idx]     <= w_fill_u;
                    dtlb_r[dtlb_wr_idx]     <= w_fill_r;
                    dtlb_w[dtlb_wr_idx]     <= w_fill_w;
                    dtlb_x[dtlb_wr_idx]     <= w_fill_x;
                    dtlb_g[dtlb_wr_idx]     <= w_fill_g;
                    dtlb_d[dtlb_wr_idx]     <= w_fill_d;
                    dtlb_wr_idx             <= dtlb_wr_idx + 3'd1;
                end else begin
                    itlb_valid[itlb_wr_idx] <= 1'b1;
                    itlb_vpn[itlb_wr_idx]   <= w_va[31:12];
                    itlb_asid[itlb_wr_idx]  <= w_asid;
                    itlb_ppn[itlb_wr_idx]   <= w_fill_ppn;
                    itlb_super[itlb_wr_idx] <= w_fill_super;
                    itlb_u[itlb_wr_idx]     <= w_fill_u;
                    itlb_x[itlb_wr_idx]     <= w_fill_x;
                    itlb_g[itlb_wr_idx]     <= w_fill_g;
                    itlb_wr_idx             <= itlb_wr_idx + 3'd1;
                end
            end

            // TLB flush (sfence.vma / satp write)
            if (tlb_flush) begin
                itlb_valid  <= {TLB_N{1'b0}};
                dtlb_valid  <= {TLB_N{1'b0}};
                itlb_wr_idx <= 3'd0;
                dtlb_wr_idx <= 3'd0;
            end
        end
    end

    // ------------------------------------------------------------------
    // Load reservation for LR/SC
    // ------------------------------------------------------------------
    always @(posedge clk) begin
        if (rst) begin
            resv_valid <= 1'b0;
            resv_addr  <= 30'd0;
        end else if (trap_taken) begin
            resv_valid <= 1'b0;
        end else if (m_valid && !m_exc && !mem_mmu_stall) begin
            if (m_is_lr) begin
                resv_valid <= 1'b1;
                resv_addr  <= d_phys[31:2];
            end else if (m_is_amo || m_is_store) begin
                resv_valid <= 1'b0;
            end
        end
    end

    // ------------------------------------------------------------------
    // Iterative restoring divider (radix-256, 4 iterations)
    // ------------------------------------------------------------------
    always @(posedge clk) begin
        if (rst) begin
            div_busy      <= 1'b0;
            div_done      <= 1'b0;
            div_cnt       <= 5'd0;
            div_q         <= 32'd0;
            div_r         <= 32'd0;
            div_d         <= 32'd0;
            div_neg_q     <= 1'b0;
            div_neg_r     <= 1'b0;
            div_is_rem_q  <= 1'b0;
        end else if (mem_event) begin
            div_busy <= 1'b0;
            div_done <= 1'b0;
        end else begin
            if (div_advance)
                div_done <= 1'b0;
            if (div_start) begin
                div_busy     <= 1'b1;
                div_done     <= 1'b0;
                div_cnt      <= 5'd0;
                div_q        <= div_abs_a;
                div_d        <= div_abs_b;
                div_r        <= 32'd0;
                div_neg_q    <= div_signed && (rs1_val[31] ^ rs2_val[31]);
                div_neg_r    <= div_signed && rs1_val[31];
                div_is_rem_q <= div_is_rem;
            end else if (div_busy) begin
                div_r <= div_rem8[31:0];
                div_q <= {div_q[23:0], div_ge0, div_ge1, div_ge2, div_ge3,
                                       div_ge4, div_ge5, div_ge6, div_ge7};
                if (div_cnt == 5'd3) begin
                    div_busy <= 1'b0;
                    div_done <= 1'b1;
                end else begin
                    div_cnt <= div_cnt + 5'd1;
                end
            end
        end
    end
endmodule

// rv_defs.vh - shared definitions for the self-developed RV32IMA core
`ifndef RV_DEFS_VH
`define RV_DEFS_VH

// Opcodes
`define OPC_LUI      7'b0110111
`define OPC_AUIPC    7'b0010111
`define OPC_JAL      7'b1101111
`define OPC_JALR     7'b1100111
`define OPC_BRANCH   7'b1100011
`define OPC_LOAD     7'b0000011
`define OPC_STORE    7'b0100011
`define OPC_OPIMM    7'b0010011
`define OPC_OP       7'b0110011
`define OPC_MISC_MEM 7'b0001111
`define OPC_SYSTEM   7'b1110011
`define OPC_AMO      7'b0101111

// ALU operations
`define ALU_ADD   4'd0
`define ALU_SUB   4'd1
`define ALU_SLL   4'd2
`define ALU_SLT   4'd3
`define ALU_SLTU  4'd4
`define ALU_XOR   4'd5
`define ALU_SRL   4'd6
`define ALU_SRA   4'd7
`define ALU_OR    4'd8
`define ALU_AND   4'd9

// Privilege modes
`define PRIV_U 2'd0
`define PRIV_S 2'd1
`define PRIV_M 2'd3

// Exception causes
`define CAUSE_INSTR_MISALIGNED 4'd0
`define CAUSE_INSTR_ACCESS     4'd1
`define CAUSE_ILLEGAL_INSTR    4'd2
`define CAUSE_BREAKPOINT       4'd3
`define CAUSE_LOAD_MISALIGNED  4'd4
`define CAUSE_LOAD_ACCESS      4'd5
`define CAUSE_STORE_MISALIGNED 4'd6
`define CAUSE_STORE_ACCESS     4'd7
`define CAUSE_ECALL_U          4'd8
`define CAUSE_ECALL_S          4'd9
`define CAUSE_ECALL_M          4'd11
`define CAUSE_INSTR_PAGE       4'd12
`define CAUSE_LOAD_PAGE        4'd13
`define CAUSE_STORE_PAGE       4'd15

// Interrupt codes
`define IRQ_SSI 4'd1
`define IRQ_MSI 4'd3
`define IRQ_STI 4'd5
`define IRQ_MTI 4'd7
`define IRQ_SEI 4'd9
`define IRQ_MEI 4'd11

// CSR addresses
`define CSR_SSTATUS     12'h100
`define CSR_SIE         12'h104
`define CSR_STVEC       12'h105
`define CSR_SCOUNTEREN  12'h106
`define CSR_SSCRATCH    12'h140
`define CSR_SEPC        12'h141
`define CSR_SCAUSE      12'h142
`define CSR_STVAL       12'h143
`define CSR_SIP         12'h144
`define CSR_SATP        12'h180

`define CSR_MSTATUS     12'h300
`define CSR_MISA        12'h301
`define CSR_MEDELEG     12'h302
`define CSR_MIDELEG     12'h303
`define CSR_MIE         12'h304
`define CSR_MTVEC       12'h305
`define CSR_MCOUNTEREN  12'h306
`define CSR_MCOUNTINHIBIT 12'h320
`define CSR_MSCRATCH    12'h340
`define CSR_MEPC        12'h341
`define CSR_MCAUSE      12'h342
`define CSR_MTVAL       12'h343
`define CSR_MIP         12'h344

`define CSR_PMPCFG0     12'h3A0
`define CSR_PMPADDR0    12'h3B0

`define CSR_MCYCLE      12'hB00
`define CSR_MINSTRET    12'hB02
`define CSR_MCYCLEH     12'hB80
`define CSR_MINSTRETH   12'hB82

`define CSR_CYCLE       12'hC00
`define CSR_TIME        12'hC01
`define CSR_INSTRET     12'hC02
`define CSR_CYCLEH      12'hC80
`define CSR_TIMEH       12'hC81
`define CSR_INSTRETH    12'hC82

`define CSR_MVENDORID   12'hF11
`define CSR_MARCHID     12'hF12
`define CSR_MIMPID      12'hF13
`define CSR_MHARTID     12'hF14

`endif

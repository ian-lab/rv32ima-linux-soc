# test_csr.S - CSR read/write forms, masks, counters
.include "test_macros.h"

.section .text.init
.globl _start
_start:
    # ---- CSR read/write forms on mscratch ----
    li t0, 0x12345678
    csrw mscratch, t0
    csrr t1, mscratch
    CHECK t1, 0x12345678, 0x301

    li t0, 0xAAAA5555
    csrrw t1, mscratch, t0
    CHECK t1, 0x12345678, 0x302
    csrr t2, mscratch
    CHECK t2, 0xAAAA5555, 0x303

    li t0, 0x0000000F
    csrrs t1, mscratch, t0
    CHECK t1, 0xAAAA5555, 0x304
    csrr t2, mscratch
    CHECK t2, 0xAAAA555F, 0x305

    li t0, 0x00000005
    csrrc t1, mscratch, t0
    CHECK t1, 0xAAAA555F, 0x306
    csrr t2, mscratch
    CHECK t2, 0xAAAA555A, 0x307

    csrrwi t1, mscratch, 0x1F
    CHECK t1, 0xAAAA555A, 0x308
    csrr t2, mscratch
    CHECK t2, 0x1F, 0x309

    csrrci t1, mscratch, 0x0F
    CHECK t1, 0x1F, 0x30A
    csrr t2, mscratch
    CHECK t2, 0x10, 0x30B

    csrrsi t1, mscratch, 0x05
    CHECK t1, 0x10, 0x30C
    csrr t2, mscratch
    CHECK t2, 0x15, 0x30D

    # rs1 = x0 -> pure read, no write
    csrrs t1, mscratch, x0
    CHECK t1, 0x15, 0x30E
    csrrc t1, mscratch, x0
    CHECK t1, 0x15, 0x30F
    csrrsi t1, mscratch, 0
    CHECK t1, 0x15, 0x310
    csrrci t1, mscratch, 0
    CHECK t1, 0x15, 0x311

    # ---- mstatus / sstatus masks ----
    csrw mstatus, x0
    li t0, 0xFFFFFFFF
    csrw mstatus, t0
    csrr t1, mstatus
    CHECK t1, 0x007E19AA, 0x312
    csrw mstatus, x0
    csrw sstatus, t0
    csrr t1, sstatus
    CHECK t1, 0x000C0122, 0x313
    csrr t2, mstatus
    CHECK t2, 0x000C0122, 0x314
    csrw mstatus, x0
    csrw sstatus, x0

    # ---- misa ----
    csrr t1, misa
    CHECK t1, 0x40141101, 0x315

    # ---- delegation / interrupt enables ----
    li t0, 0x222
    csrw mideleg, t0
    csrr t1, mideleg
    CHECK t1, 0x222, 0x316
    li t0, 0xFFFFFFFF
    csrw mie, t0
    csrr t1, mie
    CHECK t1, 0xAAA, 0x317
    csrw sie, t0
    csrr t1, sie
    CHECK t1, 0x222, 0x318
    csrw sie, x0
    csrr t1, mie
    CHECK t1, 0x888, 0x319
    csrw mie, x0
    csrw mideleg, x0

    # ---- mip software bits ----
    csrw mip, x0
    li t0, 0xFFFFFFFF
    csrw mip, t0
    csrr t1, mip
    CHECK t1, 0x222, 0x31A
    csrw mip, x0
    csrr t1, mip
    CHECK t1, 0, 0x31B

    # ---- counters ----
    csrr t0, mcycle
    csrr t1, mcycle
    bgtu t1, t0, 1f
    FAIL 0x31C
1:  csrr t0, minstret
    nop
    nop
    csrr t1, minstret
    bgtu t1, t0, 1f
    FAIL 0x31D
1:  csrr t0, time
    nop
    nop
    csrr t1, time
    bgtu t1, t0, 1f
    FAIL 0x31E
1:  csrr t0, mcycleh
    csrr t0, minstreth
    csrr t0, timeh

    # mcountinhibit stops mcycle
    li t0, 1
    csrw mcountinhibit, t0
    csrr t1, mcycle
    csrr t2, mcycle
    CHECK_REG t2, t1, 0x31F
    csrw mcountinhibit, x0
    csrr t1, mcycle
    csrr t2, mcycle
    bgtu t2, t1, 1f
    FAIL 0x320
1:
    # ---- medeleg mask ----
    li t0, 0xFFFFFFFF
    csrw medeleg, t0
    csrr t1, medeleg
    CHECK t1, 0x0000B3FF, 0x321
    csrw medeleg, x0

    # ---- PMP CSRs readback ----
    li t0, 0x1F1F1F1F
    csrw pmpcfg0, t0
    csrr t1, pmpcfg0
    CHECK t1, 0x1F1F1F1F, 0x322
    li t0, 0x12345678
    csrw pmpaddr0, t0
    csrr t1, pmpaddr0
    CHECK t1, 0x12345678, 0x323

    # ---- tvec / epc alignment ----
    li t0, 0x80000003
    csrw mtvec, t0
    csrr t1, mtvec
    CHECK t1, 0x80000000, 0x324
    li t0, 0x80000001
    csrw mtvec, t0
    csrr t1, mtvec
    CHECK t1, 0x80000001, 0x325
    li t0, 0x80000123
    csrw mepc, t0
    csrr t1, mepc
    CHECK t1, 0x80000120, 0x326

    PASS

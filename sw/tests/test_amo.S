# test_amo.S - RV32A: AMO operations, LR/SC
.include "test_macros.h"

.section .text.init
.globl _start
_start:
    li s0, DATA
    addi s1, s0, 4
    addi s2, s0, 8
    addi s3, s0, 12
    addi s4, s0, 16
    addi s5, s0, 20

    # ---- AMOADD ----
    li t0, 100
    sw t0, 0(s0)
    li t1, 23
    amoadd.w a0, t1, (s0)
    CHECK a0, 100, 0x701
    lw t2, 0(s0)
    CHECK t2, 123, 0x702

    # ---- AMOSWAP ----
    li t1, 0x12345678
    amoswap.w a0, t1, (s0)
    CHECK a0, 123, 0x703
    lw t2, 0(s0)
    CHECK t2, 0x12345678, 0x704

    # ---- AMOXOR / AMOAND / AMOOR ----
    li t1, 0x0000FFFF
    amoxor.w a0, t1, (s0)
    CHECK a0, 0x12345678, 0x705
    lw t2, 0(s0)
    CHECK t2, 0x1234A987, 0x706

    li t1, 0x0F0F0F0F
    amoand.w a0, t1, (s0)
    CHECK a0, 0x1234A987, 0x707
    lw t2, 0(s0)
    CHECK t2, 0x02040907, 0x708

    li t1, 0x10000000
    amoor.w a0, t1, (s0)
    CHECK a0, 0x02040907, 0x709
    lw t2, 0(s0)
    CHECK t2, 0x12040907, 0x70A

    # ---- AMOMIN / AMOMAX (signed) ----
    li t0, -5
    sw t0, 4(s0)
    li t1, 3
    amomin.w a0, t1, (s1)      # min(-5, 3) = -5
    CHECK a0, -5, 0x70B
    lw t2, 0(s1)
    CHECK t2, -5, 0x70C
    li t1, -9
    amomax.w a0, t1, (s1)      # max(-5, -9) = -5
    CHECK a0, -5, 0x70D
    lw t2, 0(s1)
    CHECK t2, -5, 0x70E
    li t1, 10
    amomin.w a0, t1, (s1)
    lw t2, 0(s1)
    CHECK t2, -5, 0x70F
    li t1, 10
    amomax.w a0, t1, (s1)
    lw t2, 0(s1)
    CHECK t2, 10, 0x710

    # ---- AMOMINU / AMOMAXU (unsigned) ----
    li t0, 5
    sw t0, 8(s0)
    li t1, -1                  # 0xFFFFFFFF, larger unsigned
    amominu.w a0, t1, (s2)     # min(5, 0xFFFFFFFF) = 5
    CHECK a0, 5, 0x711
    lw t2, 0(s2)
    CHECK t2, 5, 0x712
    li t1, -1
    amomaxu.w a0, t1, (s2)     # max(5, 0xFFFFFFFF) = 0xFFFFFFFF
    CHECK a0, 5, 0x713
    lw t2, 0(s2)
    CHECK t2, -1, 0x714
    li t1, 7
    amominu.w a0, t1, (s2)     # min(0xFFFFFFFF, 7) = 7
    lw t2, 0(s2)
    CHECK t2, 7, 0x715

    # ---- AMO with rd = x0 still updates memory ----
    li t1, 1
    amoadd.w x0, t1, (s2)
    lw t2, 0(s2)
    CHECK t2, 8, 0x716
    CHECK x0, 0, 0x717

    # ---- AMO result forwarding into following instruction ----
    li t0, 50
    sw t0, 12(s0)
    li t1, 8
    amoadd.w a1, t1, (s3)      # a1 = 50
    addi a2, a1, 1
    CHECK a2, 51, 0x718

    # ---- LR / SC success ----
    li t0, 0x100
    sw t0, 16(s0)
    lr.w a0, (s4)
    CHECK a0, 0x100, 0x720
    li t1, 0x200
    sc.w a1, t1, (s4)
    CHECK a1, 0, 0x721
    lw t2, 0(s4)
    CHECK t2, 0x200, 0x722

    # ---- SC without reservation fails ----
    li t1, 0x300
    sc.w a1, t1, (s4)
    CHECK a1, 1, 0x723
    lw t2, 0(s4)
    CHECK t2, 0x200, 0x724

    # ---- SC to a different address fails ----
    lr.w a0, (s4)
    li t1, 0x400
    sc.w a1, t1, (s5)
    CHECK a1, 1, 0x725
    lw t2, 0(s5)
    CHECK t2, 0, 0x726

    # ---- SC after a store (reservation invalidated) fails ----
    lr.w a0, (s4)
    li t1, 0x55
    sw t1, 0(s5)
    li t1, 0x500
    sc.w a1, t1, (s4)
    CHECK a1, 1, 0x727
    lw t2, 0(s4)
    CHECK t2, 0x200, 0x728

    # ---- LR/SC pair again to prove reservation works after failures ----
    lr.w a0, (s4)
    addi a0, a0, 1
    sc.w a1, a0, (s4)
    CHECK a1, 0, 0x729
    lw t2, 0(s4)
    CHECK t2, 0x201, 0x72A

    # ---- LR/SC with rd = x0 ----
    lr.w x0, (s4)
    li t1, 0x600
    sc.w x0, t1, (s4)
    lw t2, 0(s4)
    CHECK t2, 0x600, 0x72B

    PASS

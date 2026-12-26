# test_arith.S - RV32I arithmetic, logic, branches, jumps, forwarding
.include "test_macros.h"

.section .text.init
.globl _start
_start:
    # ---- R-type ALU ----
    li a0, 5
    li a1, -3
    add  a2, a0, a1
    CHECK a2, 2, 0x101
    sub  a2, a0, a1
    CHECK a2, 8, 0x102

    li a0, 1
    slli a0, a0, 31
    li a1, 1
    srl  a2, a0, a1
    CHECK a2, 0x40000000, 0x103
    sra  a2, a0, a1
    CHECK a2, 0xC0000000, 0x104

    li a0, -16
    li a1, 2
    sra  a2, a0, a1
    CHECK a2, -4, 0x105
    srl  a2, a0, a1
    CHECK a2, 0x3FFFFFFC, 0x106

    li a0, -1
    li a1, 0
    slt  a2, a0, a1
    CHECK a2, 1, 0x107
    sltu a2, a0, a1
    CHECK a2, 0, 0x108

    li a0, 0x12345678
    li a1, 0x0F0F0F0F
    xor  a2, a0, a1
    CHECK a2, 0x1D3B5977, 0x109
    or   a2, a0, a1
    CHECK a2, 0x1F3F5F7F, 0x10A
    and  a2, a0, a1
    CHECK a2, 0x02040608, 0x10B

    # ---- I-type ALU ----
    li a0, 100
    addi a2, a0, -50
    CHECK a2, 50, 0x110
    slti a2, a0, 101
    CHECK a2, 1, 0x111
    slti a2, a0, 100
    CHECK a2, 0, 0x112
    sltiu a2, a0, 101
    CHECK a2, 1, 0x113
    li a0, -1
    sltiu a2, a0, 1
    CHECK a2, 0, 0x114
    li a0, 0x00FF00F5
    xori a2, a0, -1
    CHECK a2, 0xFF00FF0A, 0x115
    ori a2, a0, 0x0F0
    CHECK a2, 0x00FF00F5, 0x116
    andi a2, a0, 0x0F0
    CHECK a2, 0x000000F0, 0x117

    li a0, 1
    slli a2, a0, 31
    CHECK a2, 0x80000000, 0x118
    li a0, 0x80000000
    srli a2, a0, 31
    CHECK a2, 1, 0x119
    srai a2, a0, 31
    CHECK a2, 0xFFFFFFFF, 0x11A

    # ---- LUI / AUIPC ----
    lui a2, 0x12345
    CHECK a2, 0x12345000, 0x120
    lui a2, 0xFFFFF
    CHECK a2, 0xFFFFF000, 0x121
1:  auipc a2, 0
    la a3, 1b
    CHECK_REG a2, a3, 0x122

    # ---- x0 is hardwired zero ----
    li a0, 0x1234
    add x0, a0, a0
    CHECK x0, 0, 0x123
    addi x0, x0, 7
    CHECK x0, 0, 0x124

    # ---- EX/MEM forwarding chains ----
    li a0, 7
    add a0, a0, a0
    add a0, a0, a0
    addi a0, a0, 1
    CHECK a0, 29, 0x130
    li a0, 1
    add a0, a0, a0
    add a0, a0, a0
    add a0, a0, a0
    add a0, a0, a0
    CHECK a0, 16, 0x131

    # ---- load-use ----
    li t0, DATA
    li t1, 0x12345678
    sw t1, 0(t0)
    lw t2, 0(t0)
    add t3, t2, t2
    CHECK t3, 0x2468ACF0, 0x132
    li t1, 42
    sw t1, 4(t0)
    lw t2, 4(t0)
    beq t2, t1, 1f
    FAIL 0x133
1:

    # ---- conditional branches ----
    li a0, 1
    li a1, 2
    beq a0, a1, .Lb_fail
    bne a0, a1, 1f
    j .Lb_fail
1:  blt a0, a1, 1f
    j .Lb_fail
1:  bge a1, a0, 1f
    j .Lb_fail
1:  bltu a0, a1, 1f
    j .Lb_fail
1:  bgeu a1, a0, 1f
    j .Lb_fail
1:  li a0, -1
    li a1, 0
    blt a0, a1, 1f
    j .Lb_fail
1:  bltu a0, a1, .Lb_fail
    bgeu a0, a1, 1f
    j .Lb_fail
1:  bge a0, a1, .Lb_fail
    blt a1, a0, .Lb_fail

    # loop: sum 1..100
    li a0, 0
    li a1, 100
1:  add a0, a0, a1
    addi a1, a1, -1
    bnez a1, 1b
    CHECK a0, 5050, 0x140
    j .Lb_done

.Lb_fail:
    FAIL 0x141
.Lb_done:

    # ---- JAL / JALR ----
    jal ra, 1f
2:  j 3f
1:  la a2, 2b
    CHECK_REG ra, a2, 0x150
    jalr x0, 0(ra)
3:
    # jalr clears bit 0 of target
    la a0, 1f
    addi a0, a0, 1
    jalr ra, 0(a0)
2:  j .Lb_fail2
1:  la a2, 2b
    CHECK_REG ra, a2, 0x151
    j 3f
.Lb_fail2:
    FAIL 0x152
3:

    PASS

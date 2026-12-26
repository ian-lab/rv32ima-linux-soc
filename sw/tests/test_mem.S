# test_mem.S - load/store widths, sign/zero extension, byte lanes
.include "test_macros.h"

.section .text.init
.globl _start
_start:
    li t0, DATA
    li t1, 0xDEADBEEF
    sw t1, 0(t0)
    lw t2, 0(t0)
    CHECK t2, 0xDEADBEEF, 0x501

    # signed byte loads
    lb t2, 0(t0)
    CHECK t2, 0xFFFFFFEF, 0x502
    lb t2, 1(t0)
    CHECK t2, 0xFFFFFFBE, 0x503
    lb t2, 2(t0)
    CHECK t2, 0xFFFFFFAD, 0x504
    lb t2, 3(t0)
    CHECK t2, 0xFFFFFFDE, 0x505

    # unsigned byte loads
    lbu t2, 0(t0)
    CHECK t2, 0x000000EF, 0x506
    lbu t2, 1(t0)
    CHECK t2, 0x000000BE, 0x507
    lbu t2, 2(t0)
    CHECK t2, 0x000000AD, 0x508
    lbu t2, 3(t0)
    CHECK t2, 0x000000DE, 0x509

    # halfword loads
    lh t2, 0(t0)
    CHECK t2, 0xFFFFBEEF, 0x50A
    lhu t2, 0(t0)
    CHECK t2, 0x0000BEEF, 0x50B
    lh t2, 2(t0)
    CHECK t2, 0xFFFFDEAD, 0x50C
    lhu t2, 2(t0)
    CHECK t2, 0x0000DEAD, 0x50D

    # byte store lanes
    li t1, 0x11
    sb t1, 1(t0)
    lw t2, 0(t0)
    CHECK t2, 0xDEAD11EF, 0x50E
    li t1, 0x22
    sb t1, 0(t0)
    lw t2, 0(t0)
    CHECK t2, 0xDEAD1122, 0x50F
    li t1, 0x33
    sb t1, 3(t0)
    lw t2, 0(t0)
    CHECK t2, 0x33AD1122, 0x510

    # halfword store lanes
    li t1, 0x4455
    sh t1, 2(t0)
    lw t2, 0(t0)
    CHECK t2, 0x44551122, 0x511
    li t1, 0x6677
    sh t1, 0(t0)
    lw t2, 0(t0)
    CHECK t2, 0x44556677, 0x512

    # negative offsets and addressing
    addi t0, t0, 16
    li t1, 0xCAFEBABE
    sw t1, -8(t0)
    lw t2, -8(t0)
    CHECK t2, 0xCAFEBABE, 0x513
    lw t2, 8(t0)          # DATA + 24, untouched
    CHECK t2, 0, 0x514

    # back-to-back store then load to different addresses
    li t0, DATA
    li t1, 0x01020304
    sw t1, 32(t0)
    li t3, 0x05060708
    sw t3, 36(t0)
    lw t2, 36(t0)
    CHECK t2, 0x05060708, 0x515
    lw t2, 32(t0)
    CHECK t2, 0x01020304, 0x516

    # lw into rd=0 must not change x0
    lw x0, 32(t0)
    CHECK x0, 0, 0x517

    PASS

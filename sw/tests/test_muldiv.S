# test_muldiv.S - RV32M multiply/divide/remainder, including corner cases
.include "test_macros.h"

.section .text.init
.globl _start
_start:
    # ---- MUL ----
    li a0, 7
    li a1, 6
    mul a2, a0, a1
    CHECK a2, 42, 0x601
    li a0, -7
    li a1, 6
    mul a2, a0, a1
    CHECK a2, -42, 0x602
    li a0, 0x12345678
    li a1, 0x00010000
    mul a2, a0, a1
    CHECK a2, 0x56780000, 0x603
    # MUL low bits same for signed/unsigned
    li a0, -1
    li a1, -1
    mul a2, a0, a1
    CHECK a2, 1, 0x604
    # dependent chain (forwarding through MUL)
    li a0, 3
    mul a0, a0, a0        # 9
    mul a0, a0, a0        # 81
    mul a2, a0, a0        # 6561
    CHECK a2, 6561, 0x605

    # ---- MULH / MULHU / MULHSU ----
    li a0, 0x80000000
    li a1, 0x80000000
    mulh a2, a0, a1       # (-2^31)*(-2^31)=2^62 -> hi = 0x40000000
    CHECK a2, 0x40000000, 0x610
    mulhu a2, a0, a1      # 2^31*2^31=2^62 -> hi = 0x40000000
    CHECK a2, 0x40000000, 0x611
    li a0, -1
    li a1, -1
    mulh a2, a0, a1       # 1 -> hi 0
    CHECK a2, 0, 0x612
    mulhu a2, a0, a1      # (2^32-1)^2 = 2^64 - 2^33 + 1 -> hi = 0xFFFFFFFE
    CHECK a2, 0xFFFFFFFE, 0x613
    mulhsu a2, a0, a1     # -1 * (2^32-1) = -(2^32-1) = -0xFFFFFFFF -> hi = -1 = 0xFFFFFFFF
    CHECK a2, 0xFFFFFFFF, 0x614
    li a0, -1
    li a1, 2
    mulhsu a2, a0, a1     # -2 -> hi = -1
    CHECK a2, 0xFFFFFFFF, 0x615
    li a0, 0x7FFFFFFF
    li a1, 0x7FFFFFFF
    mulh a2, a0, a1       # (2^31-1)^2 = 2^62 - 2^32 + 1 -> hi = 0x3FFFFFFF
    CHECK a2, 0x3FFFFFFF, 0x616
    li a0, 0x00000002
    li a1, 0x00000003
    mulh a2, a0, a1
    CHECK a2, 0, 0x617
    li a0, 0xFFFFFFFF
    li a1, 0x00000002
    mulhsu a2, a0, a1     # -1*2 = -2 -> hi = -1
    CHECK a2, 0xFFFFFFFF, 0x618

    # ---- DIV / DIVU ----
    li a0, 100
    li a1, 7
    div a2, a0, a1
    CHECK a2, 14, 0x620
    rem a2, a0, a1
    CHECK a2, 2, 0x621
    li a0, -100
    li a1, 7
    div a2, a0, a1        # -14 (trunc toward zero)
    CHECK a2, -14, 0x622
    rem a2, a0, a1        # -2 (sign of dividend)
    CHECK a2, -2, 0x623
    li a0, 100
    li a1, -7
    div a2, a0, a1
    CHECK a2, -14, 0x624
    rem a2, a0, a1
    CHECK a2, 2, 0x625
    li a0, -100
    li a1, -7
    div a2, a0, a1
    CHECK a2, 14, 0x626
    rem a2, a0, a1
    CHECK a2, -2, 0x627

    # unsigned
    li a0, 0xFFFFFF9C     # 4294967196
    li a1, 7
    divu a2, a0, a1
    CHECK a2, 613566742, 0x628
    remu a2, a0, a1
    CHECK a2, 2, 0x629
    li a0, 0xFFFFFFFF
    li a1, 2
    divu a2, a0, a1
    CHECK a2, 0x7FFFFFFF, 0x62A
    remu a2, a0, a1
    CHECK a2, 1, 0x62B

    # divide by zero
    li a0, 12345
    li a1, 0
    div a2, a0, a1
    CHECK a2, -1, 0x630
    rem a2, a0, a1
    CHECK a2, 12345, 0x631
    li a0, -12345
    divu a2, a0, a1
    CHECK a2, -1, 0x632
    remu a2, a0, a1
    CHECK a2, -12345, 0x633

    # signed overflow: INT_MIN / -1
    li a0, 0x80000000
    li a1, -1
    div a2, a0, a1
    CHECK a2, 0x80000000, 0x634
    rem a2, a0, a1
    CHECK a2, 0, 0x635

    # ---- results feed into following instructions ----
    li a0, 1000
    li a1, 33
    div a2, a0, a1        # 30
    rem a3, a0, a1        # 10
    add a4, a2, a3
    CHECK a4, 40, 0x640
    mul a4, a2, a1
    add a4, a4, a3
    CHECK a4, 1000, 0x641

    # divide with operands produced by preceding ALU ops (forwarding into stall start)
    li a0, 500
    addi a0, a0, 500      # 1000
    li a1, 33
    div a2, a0, a1
    CHECK a2, 30, 0x642

    # consecutive divides
    li a0, 1000
    li a1, 10
    div a2, a0, a1        # 100
    div a3, a2, a1        # 10
    div a4, a3, a1        # 1
    CHECK a4, 1, 0x643

    PASS

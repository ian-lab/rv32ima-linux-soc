# test_macros.h - common definitions for rv_core bare-metal tests
# Testbench devices (see tb/core/sim_main.cpp)
.equ TOHOST,       0x8000F000
.equ PUTC,         0x8000F004
.equ MTIMECMP_LO,  0x8000F008
.equ MTIMECMP_HI,  0x8000F00C
.equ IRQ_MSIP,     0x8000F010
.equ IRQ_MEIP,     0x8000F014
.equ IRQ_SEIP,     0x8000F018
.equ DATA,         0x80004000

# Write 1 to tohost -> PASS
.macro PASS
    li t0, TOHOST
    li t1, 1
    sw t1, 0(t0)
99: j 99b
.endm

# Write code to tohost -> FAIL
.macro FAIL code
    li t0, TOHOST
    li t1, \code
    sw t1, 0(t0)
98: j 98b
.endm

# Check register == constant (clobbers t6)
.macro CHECK reg, val, code
    li t6, \val
    beq \reg, t6, 97f
    FAIL \code
97:
.endm

# Check two registers equal
.macro CHECK_REG r1, r2, code
    beq \r1, \r2, 96f
    FAIL \code
96:
.endm

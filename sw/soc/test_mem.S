# test_mem.S - byte/word store and RAM readback test for the cached Zynq SoC
.equ UART, 0x10000000
.equ TEST, 0x00100000

.macro PUTC ch
    li   t0, UART
    li   t1, \ch
    sb   t1, 0(t0)
.endm

    .section .text.init
    .globl _start
_start:
    la   s0, scratch
    # clear
    sw   zero, 0(s0)
    sw   zero, 4(s0)
    sw   zero, 8(s0)
    sw   zero, 12(s0)

    # 1) SB 0x80 to lane 3 of word at offset 4
    li   t1, 0x80
    sb   t1, 7(s0)
    lw   t2, 4(s0)
    PUTC '1'
    mv   a0, t2
    jal  ra, puthex
    PUTC '\n'

    # 2) SB 0x02 to lane 3 of word at offset 8
    li   t1, 0x02
    sb   t1, 11(s0)
    lw   t2, 8(s0)
    PUTC '2'
    mv   a0, t2
    jal  ra, puthex
    PUTC '\n'

    # 3) SW 0x80000000 then readback
    li   t1, 0x80000000
    sw   t1, 12(s0)
    lw   t2, 12(s0)
    PUTC '3'
    mv   a0, t2
    jal  ra, puthex
    PUTC '\n'

    # 4) byte-by-byte copy of 12-byte struct from rodata to scratch2
    la   a0, srcstruct
    la   a1, scratch2
    li   a2, 12
1:  lbu  t1, 0(a0)
    sb   t1, 0(a1)
    addi a0, a0, 1
    addi a1, a1, 1
    addi a2, a2, -1
    bnez a2, 1b
    la   s1, scratch2
    lw   a0, 4(s1)
    PUTC '4'
    jal  ra, puthex
    PUTC '\n'
    lw   a0, 8(s1)
    PUTC '5'
    jal  ra, puthex
    PUTC '\n'

    li   t0, TEST
    li   t1, 0x5555
    sh   t1, 0(t0)
9:  j    9b

puthex:
    mv   t3, a0
    li   t4, 8
1:  srli t1, t3, 28
    andi t1, t1, 0xF
    li   t2, 10
    blt  t1, t2, 2f
    addi t1, t1, 87
    j    3f
2:  addi t1, t1, 48
3:  li   t2, UART
    sb   t1, 0(t2)
    slli t3, t3, 4
    addi t4, t4, -1
    bnez t4, 1b
    ret

    .section .data
    .align 4
srcstruct:
    .word 0x00000012, 0x80000000, 0x00000000
scratch:
    .space 16
scratch2:
    .space 16

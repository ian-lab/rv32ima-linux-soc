# test_smode.S - S-mode payload jumped to by OpenSBI at 0x80400000
# Verifies a0 (hartid), a1 (FDT address), direct UART access and sifive_test.
    .section .text.init
    .globl _start
_start:
    # print "S-mode OK\n"
    la   t0, msg
1:
    lbu  t1, 0(t0)
    beqz t1, 2f
    li   t2, 0x10000000
    sb   t1, 0(t2)
    addi t0, t0, 1
    j    1b
2:
    # print "a0=" hex
    la   t0, s_a0
    call puts
    mv   t0, a0
    call puthex
    la   t0, s_a1
    call puts
    mv   t0, a1
    call puthex
    la   t0, nl
    call puts

    # sanity: a0 == 0 (hartid), a1 == 0x81f00000 (FDT)
    bnez a0, fail
    li   t3, 0x81f00000
    bne  a1, t3, fail

    li   t0, 0x00100000
    li   t1, 0x5555
    sh   t1, 0(t0)
3:
    j    3b

fail:
    li   t0, 0x00100000
    li   t1, 0x3333
    sh   t1, 0(t0)
4:
    j    4b

# t0 = string ptr (must preserve a0/a1? we use t regs only)
puts:
    mv   t5, t0
5:
    lbu  t1, 0(t5)
    beqz t1, 6f
    li   t2, 0x10000000
    sb   t1, 0(t2)
    addi t5, t5, 1
    j    5b
6:
    ret

# t0 = value, print 8 hex digits
puthex:
    li   t3, 8
    li   t4, 0x10000000
7:
    srli t1, t0, 28
    slli t1, t1, 28
    srli t1, t1, 28
    li   t2, 10
    blt  t1, t2, 8f
    addi t1, t1, 39
8:
    addi t1, t1, 48
    sb   t1, 0(t4)
    slli t0, t0, 4
    addi t3, t3, -1
    bnez t3, 7b
    ret

    .section .rodata
msg:
    .asciz "S-mode OK\n"
s_a0:
    .asciz "a0="
s_a1:
    .asciz " a1="
nl:
    .asciz "\n"

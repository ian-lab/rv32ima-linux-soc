# hello.S - minimal SoC smoke test: print to UART, then sifive_test PASS
    .section .text.init
    .globl _start
_start:
    la   t0, msg
1:
    lbu  t1, 0(t0)
    beqz t1, 2f
    li   t2, 0x10000000
    sb   t1, 0(t2)
    addi t0, t0, 1
    j    1b
2:
    li   t0, 0x00100000
    li   t1, 0x5555
    sh   t1, 0(t0)
3:
    j    3b

    .section .rodata
msg:
    .asciz "Hello from rv_soc UART!\n"

# test_soc.S - SoC peripheral integration test
# Exercises: UART output, CLINT mtime, timer interrupt, MSIP interrupt,
# PLIC M-mode context (UART THRE source 10), PLIC S-mode context via SEI.
.equ UART,   0x10000000
.equ CLINT,  0x02000000
.equ PLIC,   0x0C000000
.equ TEST,   0x00100000

.macro FAILN code
    li   t0, UART
    li   t1, 0x46            # 'F'
    sb   t1, 0(t0)
    li   t1, \code + 0x30
    sb   t1, 0(t0)
    li   t1, 10
    sb   t1, 0(t0)
    li   t0, TEST
    li   t1, 0x3333
    sh   t1, 0(t0)
99: j    99b
.endm

.macro PUTS label
    la   a0, \label
    jal  ra, puts
.endm

.macro PUTC ch
    li   t0, UART
    li   t1, \ch
    sb   t1, 0(t0)
.endm

    .section .text.init
    .globl _start
_start:
    # Interrupt counters / cause snapshots: the boot ROM leaves s0-s3 in
    # whatever state its gate-poll loop used, so initialise them explicitly.
    li   s0, 0
    li   s1, 0
    li   s2, 0
    li   s3, 0
    li   s4, 0
    li   s5, 0

    # PMP: entry 0 NAPOT full space RWX (needed before entering S mode)
    li   t0, -1
    csrw pmpaddr0, t0
    li   t0, 0x1F
    csrw pmpcfg0, t0

    la   t0, trap_handler
    csrw mtvec, t0

    PUTS str_banner

    # ---------------- Test 1: mtime increments ----------------
    li   t0, CLINT + 0xBFF8
    lw   t1, 0(t0)
    nop
    nop
    nop
    lw   t2, 0(t0)
    bgtu t2, t1, 1f
    FAILN 1
1:  PUTC '1'

    # ---------------- Test 2: CLINT timer interrupt ----------------
    li   t0, CLINT + 0xBFF8
    lw   t1, 0(t0)
    addi t1, t1, 200
    li   t0, CLINT + 0x4000
    sw   t1, 0(t0)           # mtimecmp lo
    sw   zero, 4(t0)         # mtimecmp hi
    li   t0, 0x80            # MTIE
    csrs mie, t0
    li   t0, 8               # MIE
    csrs mstatus, t0
    li   t4, 100000
2:  bnez s0, 3f
    addi t4, t4, -1
    bnez t4, 2b
    FAILN 2
3:  li   t0, 0x80000007
    bne  s4, t0, 4f
    j    5f
4:  FAILN 3
5:  li   t0, 0x80
    csrc mie, t0
    PUTC '2'

    # ---------------- Test 3: CLINT MSIP interrupt ----------------
    li   t0, CLINT
    li   t1, 1
    sw   t1, 0(t0)           # msip = 1
    nop
    nop
    csrr t2, mip
    andi t2, t2, 8
    beqz t2, 6f
    j    7f
6:  FAILN 4
7:  li   t0, 8
    csrs mie, t0
    li   t4, 100000
8:  bnez s1, 9f
    addi t4, t4, -1
    bnez t4, 8b
    FAILN 5
9:  li   t0, 0x80000003
    bne  s4, t0, 10f
    j    11f
10: FAILN 6
11: li   t0, 8
    csrc mie, t0
    PUTC '3'

    # ---------------- Test 4: PLIC M-mode (UART THRE, src 10) --------
    li   t0, PLIC
    li   t1, 1
    sw   t1, 40(t0)          # priority[10] = 1
    li   t1, 0x400           # enable ctx0 bit 10
    li   t0, PLIC + 0x2000
    sw   t1, 0(t0)
    li   t0, PLIC + 0x200000
    sw   zero, 0(t0)         # threshold0 = 0
    li   t0, 0x800           # MEIE
    csrs mie, t0
    li   t0, UART
    li   t1, 2
    sb   t1, 1(t0)           # IER = THRE enable
    li   t4, 100000
12: bnez s2, 13f
    addi t4, t4, -1
    bnez t4, 12b
    FAILN 7
13: li   t0, 10
    bne  s3, t0, 14f
    j    15f
14: FAILN 8
15: li   t0, 0x8000000B
    bne  s4, t0, 16f
    j    17f
16: FAILN 9
17: csrr t0, mip
    li   t1, 0x800
    and  t0, t0, t1
    beqz t0, 19f
    FAILN 10
19: li   t0, 0x800
    csrc mie, t0
    PUTC '4'

    # ---------------- Test 5: PLIC S-mode context via SEI ------------
    li   t0, PLIC + 0x2080
    li   t1, 0x400
    sw   t1, 0(t0)           # enable ctx1 bit 10
    li   t0, PLIC + 0x201000
    sw   zero, 0(t0)         # threshold1 = 0
    li   t0, 0x200
    csrs mideleg, t0         # delegate SEI
    csrs sie, t0             # sie.SEIE
    la   t0, s_trap
    csrw stvec, t0
    li   t0, 0x1800
    csrc mstatus, t0         # clear MPP
    li   t0, 0x800
    csrs mstatus, t0         # MPP = S (01)
    li   t0, 0x80
    csrs mstatus, t0         # MPIE = 1
    la   t0, s_entry
    csrw mepc, t0
    mret

s_entry:
    li   t0, 2
    csrs sstatus, t0         # SIE = 1
    li   t0, UART
    li   t1, 2
    sb   t1, 1(t0)           # IER = THRE enable (from S mode)
    li   t4, 100000
20: bnez s5, 21f
    addi t4, t4, -1
    bnez t4, 20b
    FAILN 11
s_done:
21: PUTC '5'
    PUTS str_done
    li   t0, TEST
    li   t1, 0x5555
    sh   t1, 0(t0)
22: j    22b

    # ---------------- M-mode trap handler ----------------
    .align 2
trap_handler:
    csrr t0, mcause
    blt  t0, x0, 30f         # interrupt
    FAILN 12
30: li   t1, 0x7ff
    and  t0, t0, t1
    li   t1, 7
    beq  t0, t1, isr_timer
    li   t1, 3
    beq  t0, t1, isr_msip
    li   t1, 11
    beq  t0, t1, isr_mext
    mv   a0, t0
    jal  ra, puthex
    FAILN 13

isr_timer:
    addi s0, s0, 1
    csrr s4, mcause
    li   t0, CLINT + 0x4000
    li   t1, -1
    sw   t1, 0(t0)
    sw   t1, 4(t0)
    mret

isr_msip:
    addi s1, s1, 1
    csrr s4, mcause
    li   t0, CLINT
    sw   zero, 0(t0)
    mret

isr_mext:
    addi s2, s2, 1
    csrr s4, mcause
    li   t0, PLIC + 0x200004
    lw   t1, 0(t0)           # claim ctx0
    mv   s3, t1
    li   t2, UART
    sb   zero, 1(t2)         # IER = 0
    sw   t1, 0(t0)           # complete
    mret

    # ---------------- S-mode trap handler (SEI from PLIC ctx1) --------
    .align 2
s_trap:
    csrr t0, scause
    li   t1, 0x80000009
    beq  t0, t1, s_isr
    FAILN 14
s_isr:
    li   t0, PLIC + 0x201004
    lw   t1, 0(t0)           # claim ctx1
    li   t2, 10
    beq  t1, t2, 40f
    FAILN 15
40: li   t2, UART
    sb   zero, 1(t2)         # IER = 0
    sw   t1, 0(t0)           # complete
    li   t0, 1
    mv   s5, t0
    la   t0, s_done
    csrw sepc, t0
    sret

    # ---------------- helpers ----------------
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

puts:
    lbu  t1, 0(a0)
    beqz t1, 9f
    li   t2, UART
    sb   t1, 0(t2)
    addi a0, a0, 1
    j    puts
9:  ret

    .section .rodata
str_banner:
    .asciz "SOC test start\n"
str_done:
    .asciz "SOC test done\n"

# test_irq.S - machine timer/software/external interrupts, S-mode delegated SSI
.include "test_macros.h"

.section .data
.align 2
irq_count:  .word 0
irq_cause:  .word 0
irq_epc:    .word 0
irq_tval:   .word 0
s_irq_count: .word 0
s_irq_cause: .word 0

.section .text.init
.globl _start
_start:
    # PMP entry 0: whole address space, RWX for S/U (NAPOT, unlocked)
    li t0, -1
    csrw pmpaddr0, t0
    li t0, 0x1F
    csrw pmpcfg0, t0
    la t0, m_irq
    csrw mtvec, t0
    la t0, irq_count
    sw zero, 0(t0)
    sw zero, 4(t0)
    sw zero, 8(t0)
    sw zero, 12(t0)
    li t0, 0xAAA
    csrw mie, t0
    csrsi mstatus, 8          # MIE = 1

    # ---- 1. machine software interrupt via irq_msip pin ----
    li t0, IRQ_MSIP
    li t1, 1
    sw t1, 0(t0)
    nop
    nop
    nop
    nop
    la s2, irq_count
    lw s0, 0(s2)
    CHECK s0, 1, 0x401
    lw s0, 4(s2)
    CHECK s0, 0x80000003, 0x402

    # ---- 2. machine external interrupt via irq_meip pin ----
    li t0, IRQ_MEIP
    li t1, 1
    sw t1, 0(t0)
    nop
    nop
    nop
    nop
    lw s0, 0(s2)
    CHECK s0, 2, 0x403
    lw s0, 4(s2)
    CHECK s0, 0x8000000B, 0x404

    # ---- 3. machine timer interrupt ----
    csrr s1, time
    addi s1, s1, 100
    li t0, MTIMECMP_HI
    sw zero, 0(t0)
    li t0, MTIMECMP_LO
    sw s1, 0(t0)
    li s3, 20000
1:  lw s4, 0(s2)
    li s5, 3
    beq s4, s5, 2f
    addi s3, s3, -1
    bnez s3, 1b
    FAIL 0x405
2:  lw s0, 4(s2)
    CHECK s0, 0x80000007, 0x406

    # ---- 4. pending interrupt is not taken while MIE = 0 ----
    csrci mstatus, 8
    li t0, IRQ_MSIP
    li t1, 1
    sw t1, 0(t0)
    nop
    nop
    nop
    nop
    lw s0, 0(s2)
    CHECK s0, 3, 0x407
    csrsi mstatus, 8
    nop
    nop
    nop
    nop
    lw s0, 0(s2)
    CHECK s0, 4, 0x408

    # ---- 5. SSI delegated to S-mode ----
    li t0, 0x222
    csrw mideleg, t0
    la t0, s_irq
    csrw stvec, t0
    la t0, s_irq_count
    sw zero, 0(t0)
    la t0, s_irq_cause
    sw zero, 0(t0)
    li t0, 0x002
    csrw sie, t0
    csrsi sstatus, 2          # SIE = 1
    li t0, 0x1800
    csrc mstatus, t0
    li t0, 0x0800
    csrs mstatus, t0          # MPP = S
    la t0, s_entry
    csrw mepc, t0
    mret
s_entry:
    csrsi sip, 2              # raise SSIP
    nop
    nop
    nop
    nop
    la t0, s_irq_count
    lw t2, 0(t0)
    CHECK t2, 1, 0x409
    la t0, s_irq_cause
    lw t2, 0(t0)
    CHECK t2, 0x80000001, 0x40A
    PASS

.align 2
m_irq:
    csrr t0, mcause
    la t1, irq_cause
    sw t0, 0(t1)
    csrr t0, mepc
    sw t0, 4(t1)
    csrr t0, mtval
    sw t0, 8(t1)
    # clear all interrupt sources
    li t2, IRQ_MSIP
    sw zero, 0(t2)
    li t2, IRQ_MEIP
    sw zero, 0(t2)
    li t2, MTIMECMP_HI
    li t3, -1
    sw t3, 0(t2)
    li t2, MTIMECMP_LO
    sw t3, 0(t2)
    la t1, irq_count
    lw t0, 0(t1)
    addi t0, t0, 1
    sw t0, 0(t1)
    mret

.align 2
s_irq:
    csrr t0, scause
    la t1, s_irq_cause
    sw t0, 0(t1)
    csrci sip, 2
    la t1, s_irq_count
    lw t0, 0(t1)
    addi t0, t0, 1
    sw t0, 0(t1)
    sret

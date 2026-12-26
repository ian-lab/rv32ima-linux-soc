# test_trap.S - exceptions, privilege transitions, delegation
.include "test_macros.h"

.section .data
.align 2
trap_cause:  .word 0
trap_epc:    .word 0
trap_tval:   .word 0
trap_status: .word 0
resume_pc:   .word 0
trap_count:  .word 0

.section .text.init
.globl _start
_start:
    # PMP entry 0: whole address space, RWX for S/U (NAPOT, unlocked)
    li t0, -1
    csrw pmpaddr0, t0
    li t0, 0x1F
    csrw pmpcfg0, t0
    la t0, m_trap
    csrw mtvec, t0
    la t0, resume_pc
    sw zero, 0(t0)
    la t0, trap_count
    sw zero, 0(t0)

    # ---- 1. ecall from M ----
1:  ecall
    la t0, trap_cause
    lw s0, 0(t0)
    lw s1, 4(t0)
    lw s2, 8(t0)
    lw s3, 12(t0)
    CHECK s0, 11, 0x201
    la t2, 1b
    CHECK_REG s1, t2, 0x202
    CHECK s2, 0, 0x203
    srli t2, s3, 11
    andi t2, t2, 3
    CHECK t2, 3, 0x204

    # ---- 2. ebreak ----
2:  ebreak
    la t0, trap_cause
    lw s0, 0(t0)
    lw s1, 4(t0)
    lw s2, 8(t0)
    CHECK s0, 3, 0x205
    la t2, 2b
    CHECK_REG s1, t2, 0x206
    CHECK_REG s2, t2, 0x207

    # ---- 3. illegal instruction ----
    .word 0xFFFFFFFF
    la t0, trap_cause
    lw s0, 0(t0)
    lw s2, 8(t0)
    CHECK s0, 2, 0x208
    CHECK s2, 0xFFFFFFFF, 0x209

    # ---- 4. misaligned load ----
    li t0, DATA
    addi t0, t0, 1
    lw t1, 0(t0)
    la t0, trap_cause
    lw s0, 0(t0)
    lw s2, 8(t0)
    CHECK s0, 4, 0x20A
    li t2, DATA+1
    CHECK_REG s2, t2, 0x20B

    # ---- 5. misaligned store ----
    li t0, DATA
    addi t0, t0, 2
    sw t1, 0(t0)
    la t0, trap_cause
    lw s0, 0(t0)
    lw s2, 8(t0)
    CHECK s0, 6, 0x20C
    li t2, DATA+2
    CHECK_REG s2, t2, 0x20D

    # ---- 6. misaligned jump target ----
    la t0, 3f
    addi t0, t0, 2
    jalr ra, 0(t0)
3:  la t0, trap_cause
    lw s0, 0(t0)
    lw s2, 8(t0)
    CHECK s0, 0, 0x20E
    la t2, 3b
    addi t2, t2, 2
    CHECK_REG s2, t2, 0x20F

    # ---- 7. mret to S-mode ----
    li t0, 0x1800
    csrc mstatus, t0
    li t0, 0x0800
    csrs mstatus, t0
    la t0, s_entry
    csrw mepc, t0
    mret
s_entry:
    # ecall from S -> cause 9, MPP = S
    ecall
    la t0, trap_cause
    lw s0, 0(t0)
    lw s3, 12(t0)
    CHECK s0, 9, 0x210
    srli t2, s3, 11
    andi t2, t2, 3
    CHECK t2, 1, 0x211

    # sscratch is accessible in S
    li t0, 0xCAFEBABE
    csrw sscratch, t0
    csrr t1, sscratch
    CHECK t1, 0xCAFEBABE, 0x212

    # mstatus is not accessible in S -> illegal
    csrr t1, mstatus
    la t0, trap_cause
    lw s0, 0(t0)
    CHECK s0, 2, 0x213

    # cycle not enabled in mcounteren -> illegal; resume in M
    la t0, resume_pc
    la t1, m_after_counter
    sw t1, 0(t0)
    csrr t1, cycle
m_after_counter:
    la t0, trap_cause
    lw s0, 0(t0)
    CHECK s0, 2, 0x214

    # ---- 8. counter visibility ----
    li t0, 1
    csrw mcounteren, t0
    li t0, 0x1800
    csrc mstatus, t0
    li t0, 0x0800
    csrs mstatus, t0
    la t0, s_entry2
    csrw mepc, t0
    mret
s_entry2:
    la t0, trap_count
    lw s8, 0(t0)
    csrr t1, cycle            # legal now
    la t0, trap_count
    lw t2, 0(t0)
    CHECK_REG t2, s8, 0x215
    # time still disabled -> illegal, resume in M
    la t0, resume_pc
    la t1, m_after_time
    sw t1, 0(t0)
    csrr t1, time
m_after_time:
    la t0, trap_cause
    lw s0, 0(t0)
    CHECK s0, 2, 0x216

    # ---- 9. sret to U-mode ----
    la t0, resume_pc
    la t1, m_after_u
    sw t1, 0(t0)
    li t0, 0x100
    csrc sstatus, t0          # SPP = 0 -> U
    la t0, u_entry
    csrw sepc, t0
    sret
u_entry:
    ecall                     # cause 8, handler resumes in M
m_after_u:
    la t0, trap_cause
    lw s0, 0(t0)
    lw s3, 12(t0)
    CHECK s0, 8, 0x217
    srli t2, s3, 11
    andi t2, t2, 3
    CHECK t2, 0, 0x218

    # ---- 10. delegation: ecall from S handled by S ----
    li t0, 0x200
    csrw medeleg, t0
    la t0, s_trap
    csrw stvec, t0
    li t0, 0x1800
    csrc mstatus, t0
    li t0, 0x0800
    csrs mstatus, t0
    la t0, s_del_entry
    csrw mepc, t0
    mret
s_del_entry:
    li s4, 0
1:  ecall
    CHECK s4, 9, 0x220
    la t2, 1b
    CHECK_REG s5, t2, 0x221
    andi t2, s7, 0x100
    CHECK t2, 0x100, 0x222
    CHECK s6, 0, 0x223
    PASS

.align 2
m_trap:
    la t0, trap_cause
    csrr t1, mcause
    sw t1, 0(t0)
    csrr t1, mepc
    sw t1, 4(t0)
    csrr t1, mtval
    sw t1, 8(t0)
    csrr t1, mstatus
    sw t1, 12(t0)
    lw t2, 16(t0)
    beqz t2, .Lskip
    sw zero, 16(t0)
    li t1, 0x1800
    csrs mstatus, t1          # MPP = M
    li t1, 0x80
    csrs mstatus, t1          # MPIE = 1
    csrw mepc, t2
    j .Ldone
.Lskip:
    lw t1, 4(t0)
    addi t1, t1, 4
    csrw mepc, t1
.Ldone:
    lw t1, 20(t0)
    addi t1, t1, 1
    sw t1, 20(t0)
    mret

.align 2
s_trap:
    csrr s4, scause
    csrr s5, sepc
    csrr s6, stval
    csrr s7, sstatus
    addi t0, s5, 4
    csrw sepc, t0
    sret

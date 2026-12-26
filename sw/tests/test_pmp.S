# test_pmp.S - PMP matching (NAPOT/NA4/TOR), lock, M bypass, S/U enforcement
.include "test_macros.h"

.section .data
.align 2
pmp_cause:  .word 0
pmp_epc:    .word 0
pmp_tval:   .word 0
pmp_status: .word 0
pmp_resume: .word 0
pmp_count:  .word 0

.section .text.init
.globl _start
_start:
    la t0, m_trap
    csrw mtvec, t0
    la t0, pmp_resume
    sw zero, 0(t0)
    la t0, pmp_count
    sw zero, 0(t0)

    # Program 8 PMP entries:
    #  e0: NAPOT 4KB @0x80005000, no RWX (deny)
    #  e1: NA4  4B   @0x80004100, no RWX (deny)
    #  e2: OFF (unused)
    #  e3: OFF, addr = TOR base 0x80006000
    #  e4: TOR top 0x80007000, no RWX (deny [0x6000,0x7000))
    #  e5: NA4 @0x80004200, locked, no RWX (also denies M-mode)
    #  e6: OFF
    #  e7: NAPOT whole space, RWX (S/U fallback allow)
    li t0, 0x200015FF
    csrw pmpaddr0, t0
    li t0, 0x20001040
    csrw pmpaddr1, t0
    csrw pmpaddr2, zero
    li t0, 0x20001800
    csrw pmpaddr3, t0
    li t0, 0x20001C00
    csrw pmpaddr4, t0
    li t0, 0x20001080
    csrw pmpaddr5, t0
    csrw pmpaddr6, zero
    li t0, -1
    csrw pmpaddr7, t0

    li t0, 0x00001018
    csrw pmpcfg0, t0
    li t0, 0x1F009008
    csrw pmpcfg1, t0
    csrr t1, pmpcfg0
    CHECK t1, 0x00001018, 0x501
    csrr t1, pmpcfg1
    CHECK t1, 0x1F009008, 0x502

    # Locked entry 5 must ignore pmpaddr5 and cfg writes
    li t0, 0x12345678
    csrw pmpaddr5, t0
    csrr t1, pmpaddr5
    CHECK t1, 0x20001080, 0x503
    li t0, 0x1F001F08       # tries to change e5 byte to 0x1F
    csrw pmpcfg1, t0
    csrr t1, pmpcfg1
    CHECK t1, 0x1F009008, 0x504

    # M-mode load from locked deny region -> load access fault (5)
    li t0, 0x80004200
    lw t1, 0(t0)
    la t0, pmp_cause
    lw s0, 0(t0)
    CHECK s0, 5, 0x505
    la t0, pmp_tval
    lw s0, 0(t0)
    CHECK s0, 0x80004200, 0x506

    # Enter S-mode
    li t0, 0x1800
    csrc mstatus, t0
    li t0, 0x0800
    csrs mstatus, t0
    la t0, s_entry
    csrw mepc, t0
    mret

s_entry:
    # Allowed load/store via catch-all entry 7
    li t0, DATA
    li t1, 0x55AA1234
    sw t1, 0(t0)
    lw t2, 0(t0)
    CHECK t2, 0x55AA1234, 0x507

    # Denied NAPOT load -> cause 5
    li t0, 0x80005000
    lw t1, 0(t0)
    la t0, pmp_cause
    lw s0, 0(t0)
    CHECK s0, 5, 0x508
    la t0, pmp_tval
    lw s0, 0(t0)
    CHECK s0, 0x80005000, 0x509

    # Denied NAPOT store -> cause 7
    li t0, 0x80005000
    sw t1, 0(t0)
    la t0, pmp_cause
    lw s0, 0(t0)
    CHECK s0, 7, 0x50A

    # Denied NA4 load at 0x80004100
    li t0, 0x80004100
    lw t1, 0(t0)
    la t0, pmp_cause
    lw s0, 0(t0)
    CHECK s0, 5, 0x50B
    la t0, pmp_tval
    lw s0, 0(t0)
    CHECK s0, 0x80004100, 0x50C

    # TOR region [0x80006000,0x80007000): base and last word denied
    li t0, 0x80006000
    lw t1, 0(t0)
    la t0, pmp_cause
    lw s0, 0(t0)
    CHECK s0, 5, 0x50D
    li t0, 0x80006FFC
    lw t1, 0(t0)
    la t0, pmp_cause
    lw s0, 0(t0)
    CHECK s0, 5, 0x50E

    # First word above TOR top is allowed by entry 7
    li t0, 0x80007000
    lw t1, 0(t0)
    la t0, pmp_count
    lw s0, 0(t0)
    CHECK s0, 6, 0x50F

    # Instruction access fault when jumping into denied NAPOT region
    la t0, pmp_resume
    la t1, s_after_ifetch
    sw t1, 0(t0)
    li t0, 0x80005000
    jr t0

s_after_ifetch:
    la t0, pmp_cause
    lw s0, 0(t0)
    CHECK s0, 1, 0x510
    la t0, pmp_epc
    lw s0, 0(t0)
    CHECK s0, 0x80005000, 0x511
    la t0, pmp_tval
    lw s0, 0(t0)
    CHECK s0, 0x80005000, 0x512
    la t0, pmp_count
    lw s0, 0(t0)
    CHECK s0, 7, 0x513
    PASS

.align 2
m_trap:
    la t0, pmp_cause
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

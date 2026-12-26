# test_csrrw_s.S - S-mode csrrw with rd == rs1 on sscratch
.include "test_macros.h"

.section .text.init
.globl _start
_start:
    la t0, trap_handler
    csrw mtvec, t0
    li t0, 0xCAFEBABE
    csrw sscratch, t0
    li tp, 0x12345678
    li t0, 0x1800
    csrc mstatus, t0
    li t0, 0x0800
    csrs mstatus, t0
    la t0, s_entry
    csrw mepc, t0
    mret

s_entry:
    csrrw tp, sscratch, tp
    CHECK tp, 0xCAFEBABE, 0x101
    csrr t1, sscratch
    CHECK t1, 0x12345678, 0x102
    PASS

trap_handler:
    csrr t0, mcause
    li t1, TOHOST
    sw t0, 0(t1)
99: j 99b

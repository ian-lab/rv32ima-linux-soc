# test_mip_rmw.S - csrs/csrc/csrw on mip must only modify the software
# writable bits (SSIP/STIP/SEIP) and must never latch a hardware pending
# interrupt into mip_sw_q.  Regression for the bug where
# csr_clear(CSR_MIP, MIP_STIP) executed while UART SEIP was asserted set
# mip.SEIP permanently (endless external-interrupt storm in Linux).
.include "test_macros.h"

.section .text.init
.globl _start
_start:
    # start from clean software pending bits
    li t0, 0x222
    csrc mip, t0

    # drive hardware SEIP (bit 9) high via the testbench device
    li t1, IRQ_SEIP
    li t2, 1
    sw t2, 0(t1)

    # csrs STIP while SEIP is asserted: only STIP may be latched
    li t0, 0x20
    csrs mip, t0
    csrr t3, mip
    CHECK t3, 0x220, 0x401

    # csrc STIP while SEIP is still asserted: must clear STIP and must not
    # latch SEIP into the software register
    csrc mip, t0
    csrr t4, mip
    CHECK t4, 0x200, 0x402

    # drop the hardware SEIP source: mip must now read 0
    # (nops: the MMIO store commits in MEM, the csrr reads mip in EX)
    sw zero, 0(t1)
    nop
    nop
    nop
    csrr t5, mip
    CHECK t5, 0, 0x403

    # csrrw (write form) with SEIP asserted must not latch it either
    sw t2, 0(t1)
    nop
    nop
    csrw mip, x0
    sw zero, 0(t1)
    nop
    nop
    nop
    csrr t5, mip
    CHECK t5, 0, 0x404

    # and SEIP itself is software-writable from M-mode
    li t0, 0x200
    csrs mip, t0
    csrr t3, mip
    CHECK t3, 0x200, 0x405
    csrc mip, t0
    csrr t5, mip
    CHECK t5, 0, 0x406

    PASS

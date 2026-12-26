# bootrom.S - Boot ROM at 0x00000000
#
# Sets up the initial register state expected by OpenSBI (a0 = hartid,
# a1 = FDT address), prints a short banner on the PL 16550A UART, then
# waits for the PS-written "RVGO" gate word in the uncached window
# (0x81FF_FF00, a single DDR word written by the PS loader through its own
# DDR port) before jumping to the firmware image at 0x80000000.
#
# The gate replaces the old PS->PL GP0 control-register release: on this
# MicroZus-20 board the PS loader never has to touch the PL GP0 aperture,
# so the boot flow has no dependency on the PS->PL AXI path at all.
#
# UART 16550A @ 0x1000_0000: THR = 0x00, LSR = 0x05 (bit5 THRE).
    .section .text.init
    .globl _start
_start:
    li   a0, 0
    li   a1, 0x81F00000
    li   s0, 0x10000000          # 16550 UART base
    li   s1, 0x81FFFF00          # PS gate word (uncached window)
    li   s2, 0x474F5652          # "RVGO" (little-endian bytes R V G O)
    li   s4, 0x52564C44          # "RVLD": loader started (fresh boot marker)
    li   s3, 0x80000000          # OpenSBI entry
    li   t3, 0x81FFFF10          # debug progress mirror (DDR 0x11FFFF10..)

    # Progress markers written through the gate window (single AXI writes to
    # DDR 0x11FFFF10..): 1=core started, 2=banner printed, 3=gate seen,
    # 4=jumping to OpenSBI.  Readable from JTAG via the PS DDR view.
    li   t0, 0x11111111
    sw   t0, 0(t3)

    la   t0, msg_wait
1:  lbu  t1, 0(t0)
    beqz t1, 2f
    mv   a2, t1
    jal  ra, putc
    addi t0, t0, 1
    j    1b
2:
    li   t0, 0x22222222
    sw   t0, 4(t3)
# The gate word may still hold the "RVGO" magic from the previous run (DDR is
# not cleared between FPGA reconfigurations).  Require a fresh two-phase
# handshake so the core never boots stale images: the PS loader first writes
# "RVLD" (about to copy), then "RVGO" once all images are in DDR.
7:  lw   t1, 0(s1)
    bne  t1, s4, 7b
8:  lw   t1, 0(s1)
    bne  t1, s2, 8b
    li   t0, 0x33333333
    sw   t0, 8(t3)

    la   t0, msg_go
4:  lbu  t1, 0(t0)
    beqz t1, 5f
    mv   a2, t1
    jal  ra, putc
    addi t0, t0, 1
    j    4b
5:  li   t0, 0x44444444
    sw   t0, 12(t3)
    jr   s3

# putc: a2 = byte; waits for LSR.THRE then writes THR.  Clobbers t2 only.
putc:
6:  lbu  t2, 5(s0)
    andi t2, t2, 0x20
    beqz t2, 6b
    sw   a2, 0(s0)
    ret

    .section .rodata
msg_wait:
    .asciz "\r\n[BOOT] RV32 wait for PS magic @0x81FFFF00 ...\r\n"
msg_go:
    .asciz "[BOOT] magic ok, jumping to 0x80000000\r\n"

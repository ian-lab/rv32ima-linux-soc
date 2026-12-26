# test_vm.S - Sv32 paging: 4KB pages, superpage, permissions, A/D update, sfence.vma
.include "test_macros.h"

.equ ROOT,   0x80004000
.equ L0_ID,  0x80005000
.equ L0_ALT, 0x80006000

.section .data
.align 2
vm_cause:  .word 0
vm_epc:    .word 0
vm_tval:   .word 0
vm_status: .word 0
vm_resume: .word 0
vm_count:  .word 0

.section .text.init
.globl _start
_start:
    la t0, m_trap
    csrw mtvec, t0
    la t0, vm_resume
    sw zero, 0(t0)
    la t0, vm_count
    sw zero, 0(t0)

    # PMP entry 0: whole address space RWX for S/U
    li t0, -1
    csrw pmpaddr0, t0
    li t0, 0x1F
    csrw pmpcfg0, t0

    # ---- build root page table (1024 entries) ----
    li t0, ROOT
    li t1, 1024
    li t2, 0
1:  sw t2, 0(t0)
    addi t0, t0, 4
    addi t1, t1, -1
    bnez t1, 1b

    # ---- L0_ID: identity map 0x80000000..0x800FFFFF, A=D=0 initially ----
    li t0, L0_ID
    li t1, 0x80000
    li t2, 256
2:  slli t3, t1, 10
    ori  t3, t3, 0x0F        # V R W X
    sw   t3, 0(t0)
    addi t0, t0, 4
    addi t1, t1, 1
    addi t2, t2, -1
    bnez t2, 2b

    # ---- L0_ALT for VA 0x50000000.. ----
    li t0, L0_ALT
    li t1, 0x2000200F        # [0] 0x50000000 -> 0x80008000 RWX
    sw t1, 0(t0)
    li t1, 0x20002403        # [1] 0x50001000 -> 0x80009000 R only
    sw t1, 4(t0)
    li t1, 0x20002809        # [2] 0x50002000 -> 0x8000A000 X only
    sw t1, 8(t0)
    li t1, 0x20002C17        # [3] 0x50003000 -> 0x8000B000 RW, U=1
    sw t1, 12(t0)
    sw zero, 16(t0)          # [4] 0x50004000 invalid
    li t1, 0x2000300F        # [5] 0x50005000 -> 0x8000C000 RWX
    sw t1, 20(t0)

    # ---- root entries ----
    li t0, 0x80004400        # &root[256]
    li t1, 0x200000CF        # 4MB superpage VA 0x40000000 -> PA 0x80000000
    sw t1, 0(t0)
    li t0, 0x80004800        # &root[512]
    li t1, 0x20001401        # non-leaf -> L0_ID (PPN 0x80005)
    sw t1, 0(t0)
    li t0, 0x80004500        # &root[320]
    li t1, 0x20001801        # non-leaf -> L0_ALT (PPN 0x80006)
    sw t1, 0(t0)

    # ---- enable Sv32 in S-mode and enter S ----
    li t0, 0x80080004        # MODE=Sv32, PPN=0x80004
    csrw satp, t0
    sfence.vma
    li t0, 0x1800
    csrc mstatus, t0
    li t0, 0x0800
    csrs mstatus, t0
    la t0, s_entry
    csrw mepc, t0
    mret

s_entry:
    # 1. identity load/store and hardware A/D update
    li t0, 0x80008000
    li t1, 0x11223344
    sw t1, 0(t0)
    lw t2, 0(t0)
    CHECK t2, 0x11223344, 0x601
    li t0, 0x80005020        # L0_ID[8] for page 0x80008000
    lw t1, 0(t0)
    CHECK t1, 0x200020CF, 0x602

    # 2. 4MB superpage: VA 0x40000000 -> PA 0x80000000
    li t0, 0x40000000
    lw t1, 0(t0)
    li t0, 0x80000000
    lw t2, 0(t0)
    CHECK_REG t1, t2, 0x603
    li t0, 0x40008000
    li t1, 0xA5A5F00D
    sw t1, 0(t0)
    li t0, 0x80008000
    lw t2, 0(t0)
    CHECK t2, 0xA5A5F00D, 0x604

    # 3. non-identity 4KB mapping: VA 0x50000000 -> PA 0x80008000
    li t0, 0x50000000
    lw t1, 0(t0)
    CHECK t1, 0xA5A5F00D, 0x605
    li t1, 0xDEADBEEF
    sw t1, 0(t0)
    li t0, 0x80008000
    lw t2, 0(t0)
    CHECK t2, 0xDEADBEEF, 0x606
    li t0, L0_ALT
    lw t1, 0(t0)
    CHECK t1, 0x200020CF, 0x607

    # 4. store to read-only page -> store page fault (15)
    li t0, 0x50001000
    sw t1, 0(t0)
    la t0, vm_cause
    lw s0, 0(t0)
    CHECK s0, 15, 0x608
    la t0, vm_tval
    lw s0, 0(t0)
    CHECK s0, 0x50001000, 0x609

    # 5. load from execute-only page: fault, then OK with MXR
    li t0, 0x50002000
    lw t1, 0(t0)
    la t0, vm_cause
    lw s0, 0(t0)
    CHECK s0, 13, 0x60A
    la t0, vm_tval
    lw s0, 0(t0)
    CHECK s0, 0x50002000, 0x60B
    li t0, 0x80000           # MXR
    csrs sstatus, t0
    li t0, 0x50002000
    lw t1, 0(t0)
    CHECK t1, 0, 0x60C
    li t0, 0x80000
    csrc sstatus, t0

    # 6. U=1 page from S-mode: fault with SUM=0, OK with SUM=1
    li t0, 0x50003000
    lw t1, 0(t0)
    la t0, vm_cause
    lw s0, 0(t0)
    CHECK s0, 13, 0x60D
    la t0, vm_tval
    lw s0, 0(t0)
    CHECK s0, 0x50003000, 0x60E
    li t0, 0x40000           # SUM
    csrs sstatus, t0
    li t0, 0x50003000
    lw t1, 0(t0)
    CHECK t1, 0, 0x60F
    li t0, 0x40000
    csrc sstatus, t0

    # 7. invalid PTE -> load page fault
    li t0, 0x50004000
    lw t1, 0(t0)
    la t0, vm_cause
    lw s0, 0(t0)
    CHECK s0, 13, 0x610
    la t0, vm_tval
    lw s0, 0(t0)
    CHECK s0, 0x50004000, 0x611

    # 8. instruction page fault on non-executable page
    la t0, vm_resume
    la t1, s_after_ifault
    sw t1, 0(t0)
    li t0, 0x50001000
    jr t0
s_after_ifault:
    la t0, vm_cause
    lw s0, 0(t0)
    CHECK s0, 12, 0x612
    la t0, vm_epc
    lw s0, 0(t0)
    CHECK s0, 0x50001000, 0x613
    la t0, vm_tval
    lw s0, 0(t0)
    CHECK s0, 0x50001000, 0x614

    # 9. sfence.vma invalidates stale translation
    li t0, 0x8000C000
    li t1, 0x11111111
    sw t1, 0(t0)
    li t0, 0x8000D000
    li t1, 0x22222222
    sw t1, 0(t0)
    li t0, 0x50005000
    lw t1, 0(t0)
    CHECK t1, 0x11111111, 0x615
    li t0, L0_ALT+20
    li t1, 0x2000340F        # remap 0x50005000 -> PA 0x8000D000
    sw t1, 0(t0)
    li t0, 0x50005000
    lw t1, 0(t0)
    CHECK t1, 0x11111111, 0x616
    sfence.vma
    li t0, 0x50005000
    lw t1, 0(t0)
    CHECK t1, 0x22222222, 0x617

    # 10. misaligned superpage -> load page fault
    li t0, 0x80004404        # &root[257]
    li t1, 0x200004CF        # superpage with ppn[9:0] != 0
    sw t1, 0(t0)
    li t0, 0x40400000
    lw t1, 0(t0)
    la t0, vm_cause
    lw s0, 0(t0)
    CHECK s0, 13, 0x618

    # 11. fall-through into non-executable page: the instruction in EX
    #     (last word of the executable page) must still commit before the
    #     instruction page fault is taken.
    li s1, 0
    li t0, 0x80008FFC
    li t1, 0x00148493        # addi s1, s1, 1
    sw t1, 0(t0)
    fence.i
    la t0, vm_resume
    la t1, s_after_ifault2
    sw t1, 0(t0)
    li t0, 0x50000FFC
    jr t0
s_after_ifault2:
    CHECK s1, 1, 0x61A
    la t0, vm_cause
    lw s0, 0(t0)
    CHECK s0, 12, 0x61B
    la t0, vm_epc
    lw s0, 0(t0)
    CHECK s0, 0x50001000, 0x61C

    # 12. predicted-taken JAL into non-executable page: the JAL must still
    #     commit (write ra) before the instruction page fault is taken.
    li t0, 0x80008FF4
    li t1, 0x00C000EF        # jal ra, +0xC  (VA 0x50000FF4 -> 0x50001000)
    sw t1, 0(t0)
    fence.i
    la t0, vm_resume
    la t1, s_after_ifault3
    sw t1, 0(t0)
    li ra, 0
    li t0, 0x50000FF4
    jr t0
s_after_ifault3:
    CHECK ra, 0x50000FF8, 0x61D
    la t0, vm_cause
    lw s0, 0(t0)
    CHECK s0, 12, 0x61E
    la t0, vm_epc
    lw s0, 0(t0)
    CHECK s0, 0x50001000, 0x61F

    la t0, vm_count
    lw s0, 0(t0)
    CHECK s0, 8, 0x619
    PASS

.align 2
m_trap:
    la t0, vm_cause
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

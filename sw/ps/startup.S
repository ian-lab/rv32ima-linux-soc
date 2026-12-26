/* startup.S - minimal Cortex-A9 bare-metal startup for the PS image loader.
 *
 * Keeps MMU, L1 caches and L2 cache OFF so that every store goes straight to
 * DDR and is immediately visible to the PL master on S_AXI_HP0.
 */
    .syntax unified
    .arm

    .section .vectors, "ax", %progbits
    .global _vector_table
_vector_table:
    b _start
    b .
    b .
    b .
    b .
    b .
    b .
    b .

    .section .boot, "ax", %progbits
    .global _start
_start:
    /* Vector base */
    ldr r0, =_vector_table
    mcr p15, 0, r0, c12, c0, 0

    /* Invalidate TLBs, I-cache, branch predictor, D-cache */
    mov r0, #0
    mcr p15, 0, r0, c8, c7, 0       /* invalidate TLBs */
    mcr p15, 0, r0, c7, c5, 0       /* invalidate I-cache */
    mcr p15, 0, r0, c7, c5, 6       /* invalidate branch predictor array */
    bl  invalidate_dcache

    /* Disable MMU, alignment check and L1 caches */
    mrc p15, 0, r0, c1, c0, 0
    bic r0, r0, #0x1                /* M: MMU */
    bic r0, r0, #0x2                /* A: alignment check */
    bic r0, r0, #0x4                /* C: D-cache */
    bic r0, r0, #0x800              /* Z: branch prediction */
    bic r0, r0, #0x1000             /* I: I-cache */
    mcr p15, 0, r0, c1, c0, 0
    dsb
    isb

    /* Disable L2 cache if it was left enabled by FSBL: clean+invalidate all
     * ways, wait for completion, then clear the enable bit. */
    ldr r4, =0xF8F02000
    ldr r0, [r4, #0x100]            /* L2CC control */
    tst r0, #0x1
    beq l2_done
    ldr r1, =0x0000FFFF
    str r1, [r4, #0x7FC]            /* clean and invalidate by way */
l2_poll:
    ldr r1, [r4, #0x730]            /* cache sync */
    cmp r1, #0
    bne l2_poll
    ldr r0, [r4, #0x100]
    bic r0, r0, #0x1
    str r0, [r4, #0x100]
    dsb
l2_done:

    /* SVC mode stack */
    ldr sp, =__stack_top

    /* Clear BSS */
    ldr r0, =__bss_start
    ldr r1, =__bss_end
    mov r2, #0
1:  cmp r0, r1
    strlo r2, [r0], #4
    blo 1b

    bl  main
2:  wfe
    b   2b

/* Invalidate entire D-cache (by set/way), ARMv7-A */
invalidate_dcache:
    mrc p15, 1, r0, c0, c0, 1       /* CLIDR */
    ands r3, r0, #0x7000000
    mov r3, r3, lsr #23
    beq finished
    mov r10, #0
loop1:
    add r2, r10, r10, lsr #1
    mov r1, r0, lsr r2
    and r1, r1, #7
    cmp r1, #2
    blt skip
    mcr p15, 2, r10, c0, c0, 0      /* CSSELR */
    isb
    mrc p15, 1, r1, c0, c0, 0       /* CCSIDR */
    and r2, r1, #7
    add r2, r2, #4
    ldr r4, =0x3ff
    ands r4, r4, r1, lsr #3
    clz r5, r4
    ldr r7, =0x7fff
    ands r7, r7, r1, lsr #13
loop2:
    mov r9, r4
loop3:
    orr r11, r10, r9, lsl r5
    orr r11, r11, r7, lsl r2
    mcr p15, 0, r11, c7, c6, 2      /* invalidate by set/way */
    subs r9, r9, #1
    bge loop3
    subs r7, r7, #1
    bge loop2
skip:
    add r10, r10, #2
    cmp r3, r10
    bgt loop1
finished:
    mov r10, #0
    mcr p15, 2, r10, c0, c0, 0
    dsb
    isb
    bx lr

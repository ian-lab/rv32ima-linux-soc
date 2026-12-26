/* lscript_fsbl.ld - low OCM linker script for the PS first-stage loader.
 * The FSBL must fit in OCM because it runs before DDR is calibrated.
 * Zynq-7000 OCM is 256 KB, but only 192 KB (0x0000_0000..0x0002_FFFF) is
 * mapped at the low address (the other 64 KB is at 0xFFFF_0000), so the
 * usable region here is 0x30000. Stack top is 0x2F000; the last 32 bytes
 * (0x2FFE0..) hold the JTAG handshake words written by fsbl_main.c.
 */
ENTRY(_start)

MEMORY
{
    OCM (rwx) : ORIGIN = 0x00000000, LENGTH = 0x00030000
}

SECTIONS
{
    .text : {
        *(.vectors)
        *(.boot)
        *(.text*)
    } > OCM

    .rodata : {
        *(.rodata*)
    } > OCM

    .data : {
        *(.data*)
    } > OCM

    .bss (NOLOAD) : {
        __bss_start = .;
        *(.bss*)
        *(COMMON)
        __bss_end = .;
    } > OCM

    . = ALIGN(16);
    __stack_top = 0x0002F000;

    ASSERT(. <= 0x0002E000, "FSBL too large for low OCM (192 KB)")
}

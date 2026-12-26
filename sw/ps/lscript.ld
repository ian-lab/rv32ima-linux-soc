/* lscript.ld - linker script for the PS loader (Cortex-A9, bare metal)
 * Loaded at DDR 0x1800_0000 (384 MB into the 1 GB DDR), far above the
 * RISC-V images which are mapped to DDR 0x1000_0000 - 0x1200_0000
 * (RISC-V 0x8000_0000 - 0x8200_0000). Keeping the loader out of the way
 * lets the RISC-V core overwrite 0x1000_0000 with its kernel image without
 * corrupting the loader that started it. Stack sits near DDR + 512 MB.
 */
ENTRY(_start)

MEMORY
{
    DDR (rwx) : ORIGIN = 0x18000000, LENGTH = 0x07F00000
}

SECTIONS
{
    .text : {
        *(.vectors)
        *(.boot)
        *(.text*)
    } > DDR

    .rodata : {
        *(.rodata*)
    } > DDR

    .data : {
        *(.data*)
    } > DDR

    .bss (NOLOAD) : {
        __bss_start = .;
        *(.bss*)
        *(COMMON)
        __bss_end = .;
    } > DDR

    . = ALIGN(16);
    __stack_top = 0x1FF00000;
}

/* blob.S - embeds the packed RISC-V images (rv_images.bin) into the PS ELF. */
    .section .rodata, "a", %progbits
    .align 4
    .global rv_blob_start
    .global rv_blob_end
rv_blob_start:
    .incbin "rv_images.bin"
rv_blob_end:

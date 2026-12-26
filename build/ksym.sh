#!/bin/bash
. "$(dirname "${BASH_SOURCE[0]}")/../scripts/rv_env.sh"
# Map RISC-V kernel virtual PCs (0xC0xxxxxx) to symbols using vmlinux.
KDIR=${RV_BUILDROOT}/output/build/linux-6.1.44
BIN=${RV_TOOLCHAIN}/bin
VML=$KDIR/vmlinux
if [ ! -f "$VML" ]; then echo "NO VMLINUX"; ls "$KDIR" | head; exit 1; fi
echo "--- kernel text base ---"
$BIN/riscv-none-elf-nm -n "$VML" | grep -E " (_stext|_text|_sdata|__start_rodata|_etext)$" | head
echo "--- symbols for PCs ---"
for pc in "$@"; do
    $BIN/riscv-none-elf-addr2line -f -e "$VML" "$pc" 2>/dev/null | tr '\n' ' '
    echo " <- $pc"
done

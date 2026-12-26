#!/bin/bash
. "$(dirname "${BASH_SOURCE[0]}")/../scripts/rv_env.sh"
# Resolve given RISC-V PCs against Linux vmlinux and OpenSBI fw_jump.elf.
VML=${RV_BUILDROOT}/output/build/linux-6.1.44/vmlinux
OSBI=${RV_BUILDROOT}/output/build/opensbi-1.2/build/platform/generic/firmware/fw_jump.elf
BIN=${RV_TOOLCHAIN}/bin
for pc in "$@"; do
    v=${pc#0x}; v=${v#0X}
    case "$v" in
        C0*|c0*) bin="$VML" ;;
        *) bin="$OSBI" ;;
    esac
    sym=$($BIN/riscv-none-elf-addr2line -f -e "$bin" "0x$v" 2>/dev/null | tr '\n' ' ')
    echo "$pc -> $sym"
done

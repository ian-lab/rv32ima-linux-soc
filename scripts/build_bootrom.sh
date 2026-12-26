#!/usr/bin/env bash
. "$(dirname "${BASH_SOURCE[0]}")/../scripts/rv_env.sh"
# build_bootrom.sh - assemble sw/boot/bootrom.S into images/bootrom.bin
# (the PL Boot ROM image; rtl/soc/bootrom.mem is regenerated from it by
# scripts/make_zynq_images.sh).
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export PATH="${RV_TOOLCHAIN}/bin:${RV_P0}/dtc-1.7.0:${RV_P0}/install/bin:$PATH"
GCC="${RISCV_GCC:-riscv-none-elf-gcc}"
OBJCOPY="${RISCV_OBJCOPY:-riscv-none-elf-objcopy}"
OUT="${TMPDIR:-/tmp}/bootrom.elf"
"$GCC" -march=rv32ima_zicsr_zifencei -mabi=ilp32 -nostdlib -nostartfiles \
    -mno-relax -T "$ROOT/sw/boot/link.ld" -o "$OUT" "$ROOT/sw/boot/bootrom.S"
"$OBJCOPY" -O binary "$OUT" "$ROOT/images/bootrom.bin"
ls -l "$ROOT/images/bootrom.bin"

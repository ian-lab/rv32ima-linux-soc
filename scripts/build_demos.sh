#!/usr/bin/env bash
. "$(dirname "${BASH_SOURCE[0]}")/../scripts/rv_env.sh"
# build_demos.sh - cross-compile the rv_soc userspace demo programs.
# Output: ${1:-<root>/build/demos}/{rvbench,mmu_stress,irq_lat}
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BR=${RV_BUILDROOT}
export PATH="$BR/output/host/bin:/usr/bin:/bin"
OUT="${1:-$ROOT/build/demos}"
mkdir -p "$OUT"
for src in "$ROOT"/sw/demo/*.c; do
    name="$(basename "$src" .c)"
    riscv32-buildroot-linux-musl-gcc -Os -s -static -Wall -Wextra \
        -o "$OUT/$name" "$src"
done
ls -l "$OUT"

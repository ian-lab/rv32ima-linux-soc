#!/usr/bin/env bash
. "$(dirname "${BASH_SOURCE[0]}")/../scripts/rv_env.sh"
# build_initramfs.sh - rebuild images/initramfs.cpio.gz with BusyBox, musl
# libc and the sw/demo programs (rvbench / mmu_stress / irq_lat / demo).
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BR=${RV_BUILDROOT}
DEMOS="${DEMOS_DIR:-$ROOT/build/demos}"
OUT="${1:-$ROOT/images/initramfs.cpio.gz}"
bash "$ROOT/scripts/build_demos.sh" "$DEMOS"
env -i PATH=/usr/bin:/bin python3 "$ROOT/scripts/make_initramfs.py" \
    "$OUT" "$BR/output/target/bin/busybox" "$BR/output/target/lib/libc.so" "$DEMOS"

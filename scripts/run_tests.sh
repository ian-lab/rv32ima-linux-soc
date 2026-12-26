#!/usr/bin/env bash
. "$(dirname "${BASH_SOURCE[0]}")/../scripts/rv_env.sh"
# run_tests.sh - compile bare-metal tests and run them on the Verilator model
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GCC="${RISCV_GCC:-riscv-none-elf-gcc}"
OBJCOPY="${RISCV_OBJCOPY:-riscv-none-elf-objcopy}"
BUILD="${RV_SIM_BUILD:-/tmp/rv-core-sim}"
SIM="$BUILD/obj/rv_core_sim"
OUT="$BUILD/tests"

if [ ! -x "$SIM" ] || [ "${REBUILD:-0}" = "1" ]; then
    "$ROOT/scripts/build_sim.sh"
fi
mkdir -p "$OUT"

PATTERN="${1:-test_*.S}"
FAILED=0
TOTAL=0
for src in "$ROOT"/sw/tests/$PATTERN; do
    name="$(basename "$src" .S)"
    TOTAL=$((TOTAL + 1))
    "$GCC" -march=rv32ima_zicsr_zifencei -mabi=ilp32 -nostdlib -nostartfiles \
        -mno-relax -T "$ROOT/sw/tests/link.ld" -I "$ROOT/sw/tests" \
        -o "$OUT/$name.elf" "$src"
    "$OBJCOPY" -O binary "$OUT/$name.elf" "$OUT/$name.bin"
    if "$SIM" +bin="$OUT/$name.bin" ${SIM_ARGS:-}; then
        echo "  [OK]   $name"
    else
        echo "  [FAIL] $name"
        FAILED=$((FAILED + 1))
    fi
done
echo "Summary: $((TOTAL - FAILED))/$TOTAL passed"
[ "$FAILED" -eq 0 ]

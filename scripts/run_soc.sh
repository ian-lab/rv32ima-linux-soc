#!/usr/bin/env bash
. "$(dirname "${BASH_SOURCE[0]}")/../scripts/rv_env.sh"
# run_soc.sh - compile sw/soc tests and run them on the Verilator rv_soc model
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GCC="${RISCV_GCC:-riscv-none-elf-gcc}"
OBJCOPY="${RISCV_OBJCOPY:-riscv-none-elf-objcopy}"
BUILD="${RV_SOC_BUILD:-/tmp/rv-soc-sim}"
SIM="$BUILD/obj/rv_soc_sim"
OUT="$BUILD/tests"

if [ ! -x "$SIM" ] || [ "${REBUILD:-0}" = "1" ]; then
    "$ROOT/scripts/build_soc.sh"
fi
mkdir -p "$OUT"

# Boot ROM stub (sets a0/a1 and jumps to 0x80000000)
"$GCC" -march=rv32ima_zicsr_zifencei -mabi=ilp32 -nostdlib -nostartfiles \
    -mno-relax -T "$ROOT/sw/boot/link.ld" \
    -o "$OUT/bootrom.elf" "$ROOT/sw/boot/bootrom.S"
"$OBJCOPY" -O binary "$OUT/bootrom.elf" "$OUT/bootrom.bin"

PATTERN="${1:-test_*.S}"
FAILED=0
TOTAL=0
for src in "$ROOT"/sw/soc/$PATTERN; do
    name="$(basename "$src" .S)"
    TOTAL=$((TOTAL + 1))
    "$GCC" -march=rv32ima_zicsr_zifencei -mabi=ilp32 -nostdlib -nostartfiles \
        -mno-relax -T "$ROOT/sw/tests/link.ld" -I "$ROOT/sw/tests" \
        -o "$OUT/$name.elf" "$src"
    "$OBJCOPY" -O binary "$OUT/$name.elf" "$OUT/$name.bin"
    if "$SIM" +rom="$OUT/bootrom.bin" +bin="$OUT/$name.bin" +max_cycles="${MAX_CYCLES:-2000000}" ${SIM_ARGS:-}; then
        echo "  [OK]   $name"
    else
        echo "  [FAIL] $name"
        FAILED=$((FAILED + 1))
    fi
done
echo "Summary: $((TOTAL - FAILED))/$TOTAL passed"
[ "$FAILED" -eq 0 ]

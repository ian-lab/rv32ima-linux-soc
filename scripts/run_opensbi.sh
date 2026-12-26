#!/usr/bin/env bash
. "$(dirname "${BASH_SOURCE[0]}")/../scripts/rv_env.sh"
# run_opensbi.sh - build an S-mode payload, load OpenSBI + DTB + payload and run
# Usage: run_opensbi.sh [payload.S] [extra sim args...]
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GCC="${RISCV_GCC:-riscv-none-elf-gcc}"
OBJCOPY="${RISCV_OBJCOPY:-riscv-none-elf-objcopy}"
BUILD="${RV_SOC_BUILD:-/tmp/rv-soc-sim}"
SIM="$BUILD/obj/rv_soc_sim"
OUT="$BUILD/tests"
FW="$BUILD/fw_jump.bin"
DTB="$BUILD/rv_soc.dtb"

if [ ! -x "$SIM" ]; then "$ROOT/scripts/build_soc.sh"; fi
mkdir -p "$OUT"

# Boot ROM stub
"$GCC" -march=rv32ima_zicsr_zifencei -mabi=ilp32 -nostdlib -nostartfiles \
    -mno-relax -T "$ROOT/sw/boot/link.ld" \
    -o "$OUT/bootrom.elf" "$ROOT/sw/boot/bootrom.S"
"$OBJCOPY" -O binary "$OUT/bootrom.elf" "$OUT/bootrom.bin"

PAYLOAD="${1:-$ROOT/sw/soc/test_smode.S}"
shift || true
if [ -f "$PAYLOAD" ]; then
    name="$(basename "$PAYLOAD" .S)"
    "$GCC" -march=rv32ima_zicsr_zifencei -mabi=ilp32 -nostdlib -nostartfiles \
        -mno-relax -T "$ROOT/sw/soc/smode_link.ld" -I "$ROOT/sw/tests" \
        -o "$OUT/$name.elf" "$PAYLOAD"
    "$OBJCOPY" -O binary "$OUT/$name.elf" "$OUT/$name.bin"
    PAYLOAD="$OUT/$name.bin"
fi

# Rebuild DTB from dts if dtc available and dts newer
if command -v dtc >/dev/null 2>&1 && [ "$ROOT/sw/dts/rv_soc.dts" -nt "$DTB" ]; then
    dtc -I dts -O dtb -o "$DTB" "$ROOT/sw/dts/rv_soc.dts"
fi

exec "$SIM" +rom="$OUT/bootrom.bin" +bios="$FW" +dtb="$DTB" \
    +bin="$PAYLOAD" +bin_addr=0x80400000 \
    +max_cycles="${MAX_CYCLES:-12000000}" "$@"

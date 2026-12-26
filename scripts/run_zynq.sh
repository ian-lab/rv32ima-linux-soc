#!/usr/bin/env bash
. "$(dirname "${BASH_SOURCE[0]}")/../scripts/rv_env.sh"
# run_zynq.sh - run SoC smoke tests / OpenSBI / Linux on the Zynq Verilator model
# Usage:
#   run_zynq.sh [hello|test_soc|all]        (default: all sw/soc tests)
#   run_zynq.sh opensbi [payload.S]
#   run_zynq.sh linux [extra sim args...]
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export PATH="${RV_TOOLCHAIN}/bin:${RV_BUILDROOT}/output/host/bin:$PATH"
GCC="${RISCV_GCC:-riscv-none-elf-gcc}"
OBJCOPY="${RISCV_OBJCOPY:-riscv-none-elf-objcopy}"
BUILD="${RV_ZYNQ_BUILD:-/tmp/rv-zynq-sim}"
SIM="$BUILD/obj/rv_zynq_sim"
OUT="$BUILD/tests"
BR=${RV_BUILDROOT}

if [ ! -x "$SIM" ] || [ "${REBUILD:-0}" = "1" ]; then
    "$ROOT/scripts/build_zynq_sim.sh"
fi
mkdir -p "$OUT"

build_bootrom() {
    "$GCC" -march=rv32ima_zicsr_zifencei -mabi=ilp32 -nostdlib -nostartfiles \
        -mno-relax -T "$ROOT/sw/boot/link.ld" \
        -o "$OUT/bootrom.elf" "$ROOT/sw/boot/bootrom.S"
    "$OBJCOPY" -O binary "$OUT/bootrom.elf" "$OUT/bootrom.bin"
}

build_bootrom

MODE="${1:-all}"
shift || true

case "$MODE" in
opensbi)
    FW="$BUILD/fw_jump.bin"
    DTB="$BUILD/rv_soc.dtb"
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
    if command -v dtc >/dev/null 2>&1 && [ "$ROOT/sw/dts/rv_soc.dts" -nt "$DTB" ]; then
        dtc -I dts -O dtb -o "$DTB" "$ROOT/sw/dts/rv_soc.dts"
    fi
    exec "$SIM" +rom="$OUT/bootrom.bin" +bios="$FW" +dtb="$DTB" \
        +bin="$PAYLOAD" +bin_addr=0x80400000 \
        +max_cycles="${MAX_CYCLES:-12000000}" "$@"
    ;;
linux)
    KERNEL="${KERNEL:-$BR/output/build/linux-6.1.44/arch/riscv/boot/Image}"
    INITRD="$BUILD/initramfs.cpio.gz"
    INITRD_ADDR=0x81900000
    DTB="$BUILD/rv_soc_linux.dtb"
    DEMOS="$BUILD/demos"
    env -i PATH=/usr/bin:/bin:${RV_BUILDROOT}/output/host/bin \
        bash "$ROOT/scripts/build_demos.sh" "$DEMOS" >/dev/null
    env -i PATH=/usr/bin:/bin python3 "$ROOT/scripts/make_initramfs.py" \
        "$INITRD" "$BR/output/target/bin/busybox" "$BR/output/target/lib/libc.so" \
        "$DEMOS" >/dev/null
    INITRD_SIZE=$(stat -c %s "$INITRD")
    INITRD_END=$(printf '0x%08x' $(( INITRD_ADDR + INITRD_SIZE )))
    SED_DTS="$BUILD/rv_soc_linux.dts"
    sed -E "s/(linux,initrd-end = <)0x[0-9a-fA-F]+(>;)/\1${INITRD_END}\2/" \
        "$ROOT/sw/dts/rv_soc.dts" > "$SED_DTS"
    dtc -I dts -O dtb -o "$DTB" "$SED_DTS" 2>/dev/null
    exec "$SIM" +rom="$OUT/bootrom.bin" +bios="$BUILD/fw_jump.bin" +dtb="$DTB" \
        +kernel="$KERNEL" +kernel_addr=0x80400000 \
        +initrd="$INITRD" +initrd_addr="$INITRD_ADDR" \
        +max_cycles="${MAX_CYCLES:-800000000}" "$@"
    ;;
all|hello|test_soc|test_*)
    if [ "$MODE" = "all" ]; then PATTERN="test_*.S"; else PATTERN="$MODE.S"; fi
    FAILED=0
    TOTAL=0
    for src in "$ROOT"/sw/soc/$PATTERN; do
        name="$(basename "$src" .S)"
        TOTAL=$((TOTAL + 1))
        "$GCC" -march=rv32ima_zicsr_zifencei -mabi=ilp32 -nostdlib -nostartfiles \
            -mno-relax -T "$ROOT/sw/tests/link.ld" -I "$ROOT/sw/tests" \
            -o "$OUT/$name.elf" "$src"
        "$OBJCOPY" -O binary "$OUT/$name.elf" "$OUT/$name.bin"
        if "$SIM" +rom="$OUT/bootrom.bin" +bin="$OUT/$name.bin" \
            +max_cycles="${MAX_CYCLES:-2000000}" ${SIM_ARGS:-} "$@"; then
            echo "  [OK]   $name"
        else
            echo "  [FAIL] $name"
            FAILED=$((FAILED + 1))
        fi
    done
    echo "Summary: $((TOTAL - FAILED))/$TOTAL passed"
    [ "$FAILED" -eq 0 ]
    ;;
*)
    echo "unknown mode: $MODE" >&2
    exit 2
    ;;
esac

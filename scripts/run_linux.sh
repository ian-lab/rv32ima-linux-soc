#!/usr/bin/env bash
. "$(dirname "${BASH_SOURCE[0]}")/../scripts/rv_env.sh"
# run_linux.sh - build DTB with initrd bounds and boot Linux under OpenSBI on rv_soc
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export PATH="${RV_TOOLCHAIN}/bin:${RV_BUILDROOT}/output/host/bin:$PATH"
BUILD="${RV_SOC_BUILD:-/tmp/rv-soc-sim}"
SIM="$BUILD/obj/rv_soc_sim"
BR=${RV_BUILDROOT}
KERNEL="${KERNEL:-$BR/output/build/linux-6.1.44/arch/riscv/boot/Image}"
INITRD="$BUILD/initramfs.cpio.gz"
INITRD_ADDR=0x81900000
OUT="$BUILD/tests"
DTB="$BUILD/rv_soc_linux.dtb"

if [ ! -x "$SIM" ]; then "$ROOT/scripts/build_soc.sh"; fi
mkdir -p "$OUT" "$BUILD"

# Boot ROM
riscv-none-elf-gcc -march=rv32ima_zicsr_zifencei -mabi=ilp32 -nostdlib -nostartfiles \
    -mno-relax -T "$ROOT/sw/boot/link.ld" \
    -o "$OUT/bootrom.elf" "$ROOT/sw/boot/bootrom.S"
riscv-none-elf-objcopy -O binary "$OUT/bootrom.elf" "$OUT/bootrom.bin"

# Minimal initramfs (rebuild when sources change)
if [ ! -f "$INITRD" ] || [ "$ROOT/scripts/make_initramfs.py" -nt "$INITRD" ]; then
    env -i PATH=/usr/bin:/bin python3 "$ROOT/scripts/make_initramfs.py" \
        "$INITRD" "$BR/output/target/bin/busybox" "$BR/output/target/lib/libc.so"
fi

# Generate DTB with actual initrd end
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

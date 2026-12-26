#!/usr/bin/env bash
. "$(dirname "${BASH_SOURCE[0]}")/../scripts/rv_env.sh"
# make_zynq_images.sh - prepare the images embedded in the PS loader blob
#
# Inputs (override with env vars):
#   IMAGES_DIR  default <root>/images
#   FW          OpenSBI fw_jump.bin (default $IMAGES_DIR/fw_jump.bin)
#   KERNEL      Linux Image        (default $IMAGES_DIR/Image)
#   INITRD      initramfs cpio.gz  (default $IMAGES_DIR/initramfs.cpio.gz)
#
# Outputs:
#   rtl/soc/bootrom.mem      Boot ROM contents for BRAM init (from images/bootrom.bin)
#   images/rv_soc_linux.dtb  DTB with linux,initrd-end patched to the actual initrd size
#   sw/ps/rv_images.bin      blob embedded into the PS loader ELF
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export PATH="${RV_TOOLCHAIN}/bin:${RV_P0}/dtc-1.7.0:${RV_P0}/install/bin:$PATH"
IMAGES="${IMAGES_DIR:-$ROOT/images}"
FW="${FW:-$IMAGES/fw_jump.bin}"
KERNEL="${KERNEL:-$IMAGES/Image}"
INITRD="${INITRD:-$IMAGES/initramfs.cpio.gz}"
BOOTROM_BIN="${BOOTROM_BIN:-$IMAGES/bootrom.bin}"
DTB="${DTB:-$IMAGES/rv_soc_linux.dtb}"
INITRD_ADDR=0x81900000

# Boot ROM binary + $readmemh file
if [ -f "$BOOTROM_BIN" ]; then
    python3 "$ROOT/scripts/make_bootrom_mem.py" "$BOOTROM_BIN" "$ROOT/rtl/soc/bootrom.mem"
fi

# DTB with actual initrd bounds. The PL runs from PS FCLK_CLK0 = 38.095238 MHz
# (533.333/14) on the MicroZus-20 board (the Verilator model still uses 50 MHz),
# so patch timebase-frequency for the hardware blob as well.
INITRD_SIZE=$(stat -c %s "$INITRD")
INITRD_END=$(printf '0x%08x' $(( INITRD_ADDR + INITRD_SIZE )))
SED_DTS="$(dirname "$DTB")/rv_soc_linux.dts"
sed -E "s/(linux,initrd-end = <)0x[0-9a-fA-F]+(>;)/\1${INITRD_END}\2/" \
    "$ROOT/sw/dts/rv_soc.dts" \
    | sed 's/timebase-frequency = <50000000>;/timebase-frequency = <38095238>;/' \
    > "$SED_DTS"
if command -v dtc >/dev/null 2>&1; then
    dtc -I dts -O dtb -o "$DTB" "$SED_DTS" 2>/dev/null
else
    echo "WARNING: dtc not found, using existing $DTB" >&2
fi

# PS loader blob
python3 "$ROOT/scripts/make_ps_blob.py" "$ROOT/sw/ps/rv_images.bin" \
    "$FW" "$KERNEL" "$INITRD" "$DTB"
ls -l "$ROOT/sw/ps/rv_images.bin"

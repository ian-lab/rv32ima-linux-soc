#!/usr/bin/env bash
. "$(dirname "${BASH_SOURCE[0]}")/../scripts/rv_env.sh"
# build_ps_app.sh - build the PS (Cortex-A9) bare-metal images with the Xilinx
# SDK arm-none-eabi toolchain:
#
#   sw/ps/fsbl.elf      first stage, runs from OCM (0x0000_0000):
#                       startup.S + fsbl_main.c + ps7_init.c
#                       -> ps7_init(), ps7_post_config(), UART1 log, handshake
#   sw/ps/rv_loader.elf loader, runs from DDR 0x1800_0000:
#                       startup.S + main.c + blob.S (rv_images.bin)
#                       -> copies the RISC-V images to DDR 0x1000_0000 and
#                          releases the RISC-V core through the AXI-Lite regs
#
# Requires sw/ps/ps7_init.c/.h (exported by fpga/build_zynq.tcl from the BD)
# and sw/ps/rv_images.bin (scripts/make_zynq_images.sh).
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PS_DIR="$ROOT/sw/ps"

find_arm_gcc() {
    if [ -n "${ARM_GCC:-}" ] && [ -x "$ARM_GCC" ]; then echo "$ARM_GCC"; return; fi
    for c in \
        "${RV_SDK}/gnu/aarch32/lin/gcc-arm-none-eabi/bin/arm-none-eabi-gcc" \
        "/d/Xilinx/SDK/2018.3/gnu/aarch32/nt/gcc-arm-none-eabi/bin/arm-none-eabi-gcc.exe" \
        "/mnt/d/Xilinx/SDK/2018.3/gnu/aarch32/nt/gcc-arm-none-eabi/bin/arm-none-eabi-gcc" \
        "/c/Xilinx/SDK/2018.3/gnu/aarch32/nt/gcc-arm-none-eabi/bin/arm-none-eabi-gcc.exe" \
        "$(command -v arm-none-eabi-gcc || true)"; do
        if [ -n "$c" ] && [ -x "$c" ]; then echo "$c"; return; fi
    done
    return 1
}

ARM_GCC="$(find_arm_gcc || true)"
if [ -z "$ARM_GCC" ]; then
    echo "ERROR: arm-none-eabi-gcc not found (set ARM_GCC=...)" >&2
    exit 1
fi
ARM_OBJCOPY="${ARM_OBJCOPY:-$(dirname "$ARM_GCC")/arm-none-eabi-objcopy}"

if [ ! -f "$PS_DIR/ps7_init.c" ] || [ ! -f "$PS_DIR/ps7_init.h" ]; then
    echo "ERROR: sw/ps/ps7_init.c/.h missing - run fpga/build_zynq.tcl first" >&2
    exit 1
fi
if [ ! -f "$PS_DIR/rv_images.bin" ]; then
    "$ROOT/scripts/make_zynq_images.sh"
fi

CFLAGS="-mcpu=cortex-a9 -marm -mfloat-abi=soft -O2 \
    -ffreestanding -fno-builtin -nostdlib -nostartfiles \
    -fno-strict-aliasing -Wno-pointer-to-int-cast -Wno-int-to-pointer-cast"

cd "$PS_DIR"

echo "== building fsbl.elf (OCM 0x0000_0000) =="
"$ARM_GCC" $CFLAGS -Wall \
    -T lscript_fsbl.ld \
    -Wl,--build-id=none -Wl,-Map=fsbl.map \
    -o fsbl.elf \
    startup.S fsbl_main.c ps7_init.c -lgcc

echo "== building rv_loader.elf (DDR 0x1800_0000) =="
"$ARM_GCC" $CFLAGS -Wall -Wextra \
    -T lscript.ld \
    -Wl,--build-id=none -Wl,-Map=rv_loader.map \
    -o rv_loader.elf \
    startup.S main.c blob.S

"$ARM_OBJCOPY" -O binary rv_loader.elf rv_loader.bin
ls -l fsbl.elf rv_loader.elf rv_loader.bin

# Portable toolchain / SDK environment for the RV32IMA Linux SoC project.
# Source this file from build scripts; override any variable via the environment
# or via scripts/rv_env.local.sh (gitignored, machine-specific).
#
#   RV_TOOLCHAIN  - directory containing xpack-riscv-none-elf-gcc
#   RV_XILINX     - Xilinx installation root (Vivado / SDK 2018.3)
#   RV_SDK        - Xilinx SDK root (default: $RV_XILINX/SDK/2018.3)
#   RV_VIVADO     - Vivado root (default: $RV_XILINX/Vivado/2018.3)
#   RV_BUILDROOT  - Buildroot checkout used for Linux/OpenSBI images
#   RV_P0         - workspace containing dtc and prebuilt host tools
#   RV_USB_BUSID  - usbipd bus ID of the FTDI JTAG adapter (Windows side)
#   RV_COM_PORT   - COM port of the CH340 USB-TTL console (Windows side)

_RV_ENV_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RV_TOOLCHAIN="${RV_TOOLCHAIN:-$HOME/toolchains/xpack-riscv-none-elf-gcc-15.2.0-1}"
RV_XILINX="${RV_XILINX:-$HOME/Xilinx}"
RV_SDK="${RV_SDK:-$RV_XILINX/SDK/2018.3}"
RV_VIVADO="${RV_VIVADO:-$RV_XILINX/Vivado/2018.3}"
RV_BUILDROOT="${RV_BUILDROOT:-$HOME/p0/buildroot-2024.02.9}"
RV_P0="${RV_P0:-$HOME/p0}"
RV_USB_BUSID="${RV_USB_BUSID:-<USB_BUSID>}"
RV_COM_PORT="${RV_COM_PORT:-COM4}"

[ -f "$_RV_ENV_DIR/rv_env.local.sh" ] && . "$_RV_ENV_DIR/rv_env.local.sh"
export RV_TOOLCHAIN RV_XILINX RV_SDK RV_VIVADO RV_BUILDROOT RV_P0 RV_USB_BUSID RV_COM_PORT

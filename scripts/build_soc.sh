#!/usr/bin/env bash
. "$(dirname "${BASH_SOURCE[0]}")/../scripts/rv_env.sh"
# build_soc.sh - build the Verilator model of rv_soc
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERILATOR="${VERILATOR:-verilator}"
BUILD="${RV_SOC_BUILD:-/tmp/rv-soc-sim}"
SRC="$BUILD/src"
OBJ="$BUILD/obj"

rm -rf "$SRC" "$OBJ"
mkdir -p "$SRC" "$OBJ"
cp "$ROOT"/rtl/core/*.v "$ROOT"/rtl/core/*.vh "$SRC/"
cp "$ROOT"/rtl/soc/*.v "$SRC/"
cp "$ROOT"/tb/soc/soc_main.cpp "$SRC/"

(
    cd "$BUILD"
    "$VERILATOR" --cc --exe \
        -O2 --x-assign unique --x-initial unique --public-flat-rw \
        -CFLAGS "-O3 -march=native" \
        -Wno-fatal -Wno-DECLFILENAME -Wno-UNUSED -Wno-VARHIDDEN -Wno-WIDTH \
        --top-module rv_soc \
        -Mdir obj \
        +incdir+src \
        src/rv_soc.v \
        src/rv_core.v \
        src/rv_csr.v \
        src/rv_alu.v \
        src/rv_regfile.v \
        src/rv_clint.v \
        src/rv_plic.v \
        src/rv_uart.v \
        src/soc_main.cpp \
        -o rv_soc_sim
    make -C obj -f Vrv_soc.mk -j4
)

echo "SOC_SIM=$OBJ/rv_soc_sim"

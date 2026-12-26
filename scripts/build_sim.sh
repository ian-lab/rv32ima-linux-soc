#!/usr/bin/env bash
. "$(dirname "${BASH_SOURCE[0]}")/../scripts/rv_env.sh"
# build_sim.sh - build the Verilator model of rv_core
# The workspace path contains spaces, which GNU Make cannot handle, so the
# sources are staged into a space-free build directory under /tmp.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERILATOR="${VERILATOR:-verilator}"
BUILD="${RV_SIM_BUILD:-/tmp/rv-core-sim}"
SRC="$BUILD/src"
OBJ="$BUILD/obj"

rm -rf "$BUILD"
mkdir -p "$SRC" "$OBJ"
cp "$ROOT"/rtl/core/*.v "$ROOT"/rtl/core/*.vh "$SRC/"
cp "$ROOT"/tb/core/sim_main.cpp "$SRC/"

(
    cd "$BUILD"
    "$VERILATOR" --cc --exe \
        -O2 --x-assign unique --x-initial unique \
        -Wno-fatal -Wno-DECLFILENAME -Wno-UNUSED -Wno-VARHIDDEN \
        --top-module rv_core \
        -Mdir obj \
        +incdir+src \
        src/rv_core.v \
        src/rv_csr.v \
        src/rv_alu.v \
        src/rv_regfile.v \
        src/sim_main.cpp \
        -o rv_core_sim
    make -C obj -f Vrv_core.mk -j4
)

echo "SIM=$OBJ/rv_core_sim"

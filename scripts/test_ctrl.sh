#!/usr/bin/env bash
. "$(dirname "${BASH_SOURCE[0]}")/../scripts/rv_env.sh"
# test_ctrl.sh - build and run the Verilator test for rv_axi_ctrl
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD="${RV_CTRL_BUILD:-/tmp/rv-ctrl-sim}"
rm -rf "$BUILD"
mkdir -p "$BUILD"
cd "$BUILD"
cp "$ROOT/rtl/soc/rv_axi_ctrl.v" .
cp "$ROOT/tb/soc/ctrl_main.cpp" .
verilator --cc --exe -O2 --x-assign unique --x-initial unique \
    -Wno-fatal -Wno-DECLFILENAME -Wno-UNUSED \
    --top-module rv_axi_ctrl -Mdir obj rv_axi_ctrl.v ctrl_main.cpp -o ctrl_sim
make -C obj -f Vrv_axi_ctrl.mk -j4 >/dev/null
./obj/ctrl_sim

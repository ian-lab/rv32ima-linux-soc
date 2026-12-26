#!/usr/bin/env bash
. "$(dirname "${BASH_SOURCE[0]}")/../scripts/rv_env.sh"
# test_uart_phy.sh - build and run the Verilator loopback test for rv_uart_phy
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD="${RV_PHY_BUILD:-/tmp/rv-phy-sim}"
rm -rf "$BUILD"
mkdir -p "$BUILD"
cd "$BUILD"
cp "$ROOT/rtl/soc/rv_uart_phy.v" .
cp "$ROOT/tb/soc/uart_phy_main.cpp" .
verilator --cc --exe -O2 --x-assign unique --x-initial unique \
    -Wno-fatal -Wno-DECLFILENAME -Wno-UNUSED \
    -GCLKS_PER_BIT=16 \
    --top-module rv_uart_phy -Mdir obj rv_uart_phy.v uart_phy_main.cpp -o uart_phy_sim
make -C obj -f Vrv_uart_phy.mk -j4 >/dev/null
./obj/uart_phy_sim

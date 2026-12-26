#!/bin/bash
. "$(dirname "${BASH_SOURCE[0]}")/../scripts/rv_env.sh"
# Rebuild the MicroZus-20 bitstream (synthesis + impl + bitgen) with Vivado 2018.3.
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1
source ${RV_VIVADO}/settings64.sh
export RV_DO_IMPL=1
vivado -mode batch -source fpga/build_zynq.tcl \
    -log /tmp/vivado_build4.log -journal /tmp/vivado_build4.jou \
    > /tmp/vivado_build4.out 2>&1
echo "VIVADO_EXIT=$?"
grep -a -E "Bitgen Completed|ERROR|CRITICAL WARNING" /tmp/vivado_build4.out | tail -10
ls -la fpga/proj/rv_zynq.runs/impl_1/rv_soc_bd_wrapper.bit

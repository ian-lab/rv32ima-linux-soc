#!/bin/bash
. "$(dirname "${BASH_SOURCE[0]}")/../scripts/rv_env.sh"
export LD_LIBRARY_PATH=${RV_SDK}/lib/lnx64.o
export PATH=${RV_SDK}/bin:/usr/local/bin:/usr/bin:/bin
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TCL="${1:-$ROOT/build/dump_stack.tcl}"
pkill -9 hw_server 2>/dev/null
pkill -9 -f lnx64.o/hw_server 2>/dev/null
sleep 1
ipcrm -a 2>/dev/null
rm -f /tmp/digilent-adept2-*
chmod 666 /dev/bus/usb/001/* 2>/dev/null
sleep 2
setsid nohup hw_server -s tcp::3212 > /tmp/hw_dbg.log 2>&1 < /dev/null &
for i in 1 2 3 4 5 6; do
    sleep 2
done
timeout 120 ${RV_SDK}/bin/loader -exec rdi_xsdb "$TCL" > /tmp/run_tcl.out 2>&1
grep -aE "^M[0-9A-F]+:|^[A-Z0-9_]+ *=|TARGET|ERR|error|===|^  " /tmp/run_tcl.out | tail -150
pkill -9 hw_server 2>/dev/null
ipcrm -a 2>/dev/null
rm -f /tmp/digilent-adept2-*

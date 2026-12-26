#!/bin/bash
. "$(dirname "${BASH_SOURCE[0]}")/../scripts/rv_env.sh"
export LD_LIBRARY_PATH=${RV_SDK}/lib/lnx64.o
export PATH=${RV_SDK}/bin:/usr/local/bin:/usr/bin:/bin
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
pkill -9 hw_server 2>/dev/null
pkill -9 -f lnx64.o/hw_server 2>/dev/null
sleep 1
ipcrm -a 2>/dev/null
rm -f /tmp/digilent-adept2-*
chmod 666 /dev/bus/usb/001/* 2>/dev/null
sleep 2
echo "lsusb: $(lsusb | grep 0403)"
setsid nohup hw_server -s tcp::3212 > /tmp/hw_dbg.log 2>&1 < /dev/null &
for i in 1 2 3 4 5 6; do
    sleep 2
    segs=$(ls /tmp/digilent-adept2-* 2>/dev/null | wc -l)
    usb=$(lsusb | grep -c 0403)
    echo "seg=$segs usb=$usb"
done
timeout 90 ${RV_SDK}/bin/loader -exec rdi_xsdb "$ROOT/build/check_now.tcl" 2>&1 | grep -aE "TARGET|^[A-Z0-9]+ *=|^S[0-9]+ |ERR|ERROR|error" | tail -60
pkill -9 hw_server 2>/dev/null
ipcrm -a 2>/dev/null
rm -f /tmp/digilent-adept2-*

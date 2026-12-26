#!/bin/bash
. "$(dirname "${BASH_SOURCE[0]}")/../scripts/rv_env.sh"
# sim_demo_test.sh - boot Linux on the Verilator Zynq model, wait for the
# shell prompt, run `demo --quick` over the simulated UART RX path, then
# power off.  Log: /tmp/zynq_demo.log
set -u
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LOG=/tmp/zynq_demo.log
FIFO=/tmp/simdemo.fifo
rm -f "$LOG" "$FIFO"
mkfifo "$FIFO"

(
    exec 3>"$FIFO"
    for i in $(seq 1 300); do
        if grep -q "~ #" "$LOG" 2>/dev/null; then break; fi
        sleep 2
    done
    sleep 3
    echo "[FEED] prompt seen, sending demo --quick" >&2
    printf 'demo --quick\r' >&3
    # wait until the suite finishes (or timeout)
    for i in $(seq 1 180); do
        if grep -q "demo suite done" "$LOG" 2>/dev/null; then break; fi
        sleep 2
    done
    sleep 3
    echo "[FEED] sending poweroff -f" >&2
    printf 'poweroff -f\r' >&3
    sleep 5
    exec 3>&-
) &
FEEDER=$!

cd "$ROOT" || exit 1
MAX_CYCLES=1500000000 bash scripts/run_zynq.sh linux +stdin <"$FIFO" >"$LOG" 2>&1
RC=$?
wait $FEEDER 2>/dev/null
echo "SIM_RC=$RC"
grep -aE "demos:|demo suite|^--- |rvbench:|sieve\(|matmul\(|crc32\(|divmod\(|mmu_stress:|fault-in|mprotect|fork x|irq_lat:|Power down|error|Error|panic" "$LOG" | tail -40

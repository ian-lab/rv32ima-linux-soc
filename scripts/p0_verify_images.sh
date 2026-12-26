#!/usr/bin/env bash
. "$(dirname "${BASH_SOURCE[0]}")/../scripts/rv_env.sh"
BASE=${RV_P0}
BR=$BASE/buildroot-2024.02.9
OUT=$BR/output
KB=$OUT/build/linux-6.1.44
HOST=$OUT/host/bin/riscv32-buildroot-linux-musl
echo "=== rebuild log finish ==="
grep -n 'done\|rc=\|Error' "$BASE/rebuild-kernel.log" | tail -4
echo "=== kernel config (must be unset) ==="
grep -E '^# CONFIG_(EFI|FPU|RISCV_ISA_C|SMP) is not set' "$KB/.config"
echo "=== kernel object ISA attributes ==="
for o in "$KB/arch/riscv/kernel/head.o" "$KB/kernel/sched/core.o" "$KB/mm/memory.o"; do
    [ -f "$o" ] && echo "$(basename "$o"): $("$HOST-readelf" -A "$o" 2>/dev/null | grep Tag_RISCV_arch | sed 's/.*: //')"
done
echo "=== vmlinux disassembly scan (compressed / FP mnemonics) ==="
"$HOST-objdump" -d "$KB/vmlinux" > /tmp/vmlinux.dis 2>/dev/null
echo "total insns: $(grep -cE '^\s*[0-9a-f]+:\s' /tmp/vmlinux.dis)"
echo "compressed (c.*): $(grep -cE '^\s*[0-9a-f]+:\s+c\.' /tmp/vmlinux.dis)"
echo "fp (f*): $(grep -cE '^\s*[0-9a-f]+:\s+f[a-z]' /tmp/vmlinux.dis)"
echo "=== userland ISA attributes ==="
echo "busybox: $("$HOST-readelf" -A "$OUT/target/bin/busybox" 2>/dev/null | grep Tag_RISCV_arch | sed 's/.*: //')"
echo "libc:    $("$HOST-readelf" -A "$OUT/target/lib/libc.so" 2>/dev/null | grep Tag_RISCV_arch | sed 's/.*: //')"
echo "opensbi: $("$HOST-readelf" -A "$OUT/images/fw_jump.elf" 2>/dev/null | grep Tag_RISCV_arch | sed 's/.*: //')"
echo "=== images ==="
ls -lh "$OUT/images/"
echo "=== kernel cmdline check ==="
grep -m1 -o 'march=[^ ]*' "$KB/arch/riscv/kernel/.head.o.cmd" 2>/dev/null || grep -m1 -o 'march=[^ ]*' "$KB/kernel/sched/.core.o.cmd" 2>/dev/null || true

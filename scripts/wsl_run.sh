#!/usr/bin/env bash
. "$(dirname "${BASH_SOURCE[0]}")/../scripts/rv_env.sh"
# wsl_run.sh - entry point executed inside AlmaLinux-8 (sets toolchain paths)
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TC=${RV_TOOLCHAIN}/bin
export RISCV_GCC="$TC/riscv-none-elf-gcc"
export RISCV_OBJCOPY="$TC/riscv-none-elf-objcopy"
exec "$ROOT/scripts/run_tests.sh" "$@"

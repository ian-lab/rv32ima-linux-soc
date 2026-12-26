#!/usr/bin/env bash
. "$(dirname "${BASH_SOURCE[0]}")/../scripts/rv_env.sh"
# p0_buildroot_patch.sh - local Buildroot 2024.02.9 tweaks for RV32IMA soft-float:
#  1) musl 1.2.4 -> 1.2.5 (first musl release with riscv32 port)
#  2) allow BR2_RISCV_32 in musl arch supports
set -e
BR=${RV_BUILDROOT}
cd "$BR"

# --- 1. bump musl version ---
sed -i 's/^MUSL_VERSION = 1\.2\.4$/MUSL_VERSION = 1.2.5/' package/musl/musl.mk
if ! grep -q 'musl-1.2.5.tar.gz' package/musl/musl.hash; then
    cp package/musl/musl.hash package/musl/musl.hash.orig
    COPYRIGHT_SHA=$(tar -xzf dl/musl/musl-1.2.5.tar.gz -O musl-1.2.5/COPYRIGHT | sha256sum | cut -d' ' -f1)
    cat > package/musl/musl.hash <<EOF
# From https://musl.libc.org/releases/musl-1.2.5.tar.gz.sha256
sha256  a9a118bbe84d8764da0ea0d28b3ab3fae8477fc7e4085d90102b8596fc7c75e4  musl-1.2.5.tar.gz
sha256  ${COPYRIGHT_SHA}  COPYRIGHT
EOF
    echo "musl.hash updated (COPYRIGHT sha256=$COPYRIGHT_SHA)"
fi

# --- 2. allow riscv32 ---
if ! grep -q 'default y if BR2_RISCV_32' package/musl/Config.in; then
    sed -i 's/^\tdefault y if BR2_RISCV_64$/\tdefault y if BR2_RISCV_64\n\tdefault y if BR2_RISCV_32/' package/musl/Config.in
    echo "musl Config.in: riscv32 enabled"
fi

echo "--- musl.mk version ---"
grep '^MUSL_VERSION' package/musl/musl.mk
echo "--- musl Config.in riscv lines ---"
grep -n 'RISCV' package/musl/Config.in
echo "--- musl.hash ---"
cat package/musl/musl.hash

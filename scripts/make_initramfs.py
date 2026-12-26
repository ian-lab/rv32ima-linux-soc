#!/usr/bin/env python3
"""Create a minimal gzip-compressed newc cpio initramfs for rv_soc."""
import gzip
import os
import struct
import sys


def newc_entry(name, mode, data=b"", ino=0, rdev=(0, 0)):
    namez = name.encode() + b"\0"
    hdr = b"070701" + b"".join(
        f"{x:08x}".encode()
        for x in (
            ino,
            mode,
            0,  # uid
            0,  # gid
            1 if mode & 0o170000 == 0o040000 else 1,
            0,  # mtime
            len(data),
            0,  # devmajor
            0,  # devminor
            rdev[0],
            rdev[1],
            len(namez),
            0,  # check
        )
    )
    out = hdr + namez
    out += b"\0" * ((4 - len(out) % 4) % 4)
    out += data
    out += b"\0" * ((4 - len(data) % 4) % 4)
    return out


def main():
    out_path, busybox, libc = sys.argv[1], sys.argv[2], sys.argv[3]
    demos_dir = sys.argv[4] if len(sys.argv) > 4 else ""
    entries = []
    ino = 1

    def add_dir(path):
        nonlocal ino
        entries.append(newc_entry(path, 0o040755, b"", ino))
        ino += 1

    def add_file(path, mode, data):
        nonlocal ino
        entries.append(newc_entry(path, 0o100000 | mode, data, ino))
        ino += 1

    def add_link(path, target):
        nonlocal ino
        entries.append(newc_entry(path, 0o120777, target.encode(), ino))
        ino += 1

    def add_dev(path, mode, major, minor):
        nonlocal ino
        entries.append(newc_entry(path, 0o020000 | mode, b"", ino, (major, minor)))
        ino += 1

    for d in ["dev", "proc", "sys", "tmp", "root", "bin", "sbin", "lib", "etc",
              "usr", "usr/bin", "usr/sbin", "var", "mnt", "demo"]:
        add_dir(d)

    add_dev("dev/console", 0o600, 5, 1)
    add_dev("dev/null", 0o666, 1, 3)
    add_dev("dev/zero", 0o666, 1, 5)
    add_dev("dev/tty", 0o666, 5, 0)

    add_file("bin/busybox", 0o755, open(busybox, "rb").read())
    add_file("lib/libc.so", 0o755, open(libc, "rb").read())
    add_link("lib/ld-musl-riscv32-sf.so.1", "libc.so")

    applets = ["sh", "ls", "cat", "echo", "mount", "umount", "mkdir", "mdev",
               "dmesg", "poweroff", "reboot", "halt", "sleep", "ps", "free",
               "uname", "grep", "chmod", "stty", "kill", "pidof", "head", "wc",
               "init", "true", "false", "test", "printf", "dd", "hexdump", "vi"]
    for a in applets:
        add_link("bin/" + a, "busybox")

    add_file("etc/passwd", 0o644, b"root:x:0:0:root:/root:/bin/sh\n")
    add_file("etc/group", 0o644, b"root:x:0:\n")
    add_file("etc/hostname", 0o644, b"rv_soc\n")

    # Optional userspace demo suite (compiled by scripts/build_demos.sh)
    demo_names = []
    if demos_dir and os.path.isdir(demos_dir):
        for name in ["rvbench", "mmu_stress", "irq_lat"]:
            p = os.path.join(demos_dir, name)
            if os.path.isfile(p):
                add_file("demo/" + name, 0o755, open(p, "rb").read())
                demo_names.append(name)
    run_all = b"""#!/bin/sh
# run_all.sh [--quick] - run the bundled rv_soc userspace demos
QUICK=""
for a in "$@"; do
    case "$a" in --quick|-q) QUICK="--quick" ;; esac
done
echo "=== rv_soc demo suite ==="
for t in %s; do
    echo
    echo "--- $t ---"
    /demo/$t $QUICK
done
echo
echo "=== demo suite done ==="
""" % " ".join(demo_names).encode()
    add_file("demo/run_all.sh", 0o755, run_all)
    add_file("bin/demo", 0o755,
             b"#!/bin/sh\nexec /demo/run_all.sh \"$@\"\n")

    init = b"""#!/bin/sh
mount -t proc proc /proc
mount -t sysfs sysfs /sys
mount -t devtmpfs devtmpfs /dev 2>/dev/null
echo "=== rv_soc Linux userspace ready ==="
uname -a
echo "demos: demo  or  /demo/run_all.sh [--quick]  (rvbench, mmu_stress, irq_lat)"
exec /bin/sh -i
"""
    add_file("init", 0o755, init)

    trailer = newc_entry("TRAILER!!!", 0, b"", 0)
    blob = b"".join(entries) + trailer
    with gzip.open(out_path, "wb", compresslevel=9) as f:
        f.write(blob)
    print(f"initramfs: {out_path} ({os.path.getsize(out_path)} bytes gz, {len(blob)} bytes raw)")


if __name__ == "__main__":
    main()

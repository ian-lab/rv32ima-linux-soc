#!/usr/bin/env python3
"""Boot the Buildroot image on qemu-system-riscv32, log in, run checks, poweroff."""
import os
import select
import subprocess
import sys
import time

BASE = os.environ.get("RV_P0", os.path.join(os.path.expanduser("~"), "p0"))
IMG = os.path.join(BASE, "buildroot-2024.02.9/output/images")
QEMU = os.path.join(BASE, "install/bin/qemu-system-riscv32")
LOG = os.path.join(BASE, "qemu-boot.log")

cmd = [
    QEMU, "-M", "virt", "-m", "128M",
    "-bios", os.path.join(IMG, "fw_jump.elf"),
    "-kernel", os.path.join(IMG, "Image"),
    "-append", "rootwait root=/dev/vda ro console=ttyS0",
    "-drive", "file=%s,format=raw,id=hd0" % os.path.join(IMG, "rootfs.ext2"),
    "-device", "virtio-blk-device,drive=hd0",
    "-nographic",
]

proc = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                        stderr=subprocess.STDOUT, bufsize=0)
logf = open(LOG, "wb")
buf = b""
stage = 0
deadline = time.time() + 150

def send(s):
    sys.stdout.write("[send] %r\n" % s)
    sys.stdout.flush()
    proc.stdin.write(s.encode())
    proc.stdin.flush()

steps = [
    (b"login:", "root\n"),
    (b"# ", "echo P0_SHELL_OK\n"),
    (b"P0_SHELL_OK", "uname -a\n"),
    (b"Linux buildroot", "cat /proc/cpuinfo\n"),
    (b"isa", "cat /proc/version\n"),
    (b"GNU ld", "ls -l /\n"),
    (b"bin", "poweroff -f\n"),
]

while time.time() < deadline:
    r, _, _ = select.select([proc.stdout], [], [], 0.5)
    if r:
        data = os.read(proc.stdout.fileno(), 4096)
        if not data:
            break
        logf.write(data)
        logf.flush()
        buf += data
        sys.stdout.write(data.decode("utf-8", "replace"))
        sys.stdout.flush()
        if stage < len(steps) and steps[stage][0] in buf:
            send(steps[stage][1])
            stage += 1
            buf = b""
    if proc.poll() is not None:
        break

if proc.poll() is None:
    proc.kill()
    print("\n[timeout] killed qemu")
logf.close()
print("\n=== stage reached: %d/%d, qemu rc=%s ===" % (stage, len(steps), proc.returncode))
sys.exit(0 if stage >= len(steps) - 1 else 1)

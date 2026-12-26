#!/usr/bin/env python3
"""Drive an interactive Linux boot on rv_soc_sim: wait for shell prompt, run commands, poweroff."""
import os
import select
import subprocess
import sys
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ZYNQ = os.environ.get("ZYNQ", "0") == "1"
BUILD = os.environ.get("RV_ZYNQ_BUILD" if ZYNQ else "RV_SOC_BUILD",
                       "/tmp/rv-zynq-sim" if ZYNQ else "/tmp/rv-soc-sim")
SIM = os.path.join(BUILD, "obj", "rv_zynq_sim" if ZYNQ else "rv_soc_sim")
BR = os.environ.get("RV_BUILDROOT", os.path.join(os.path.expanduser("~"), "p0/buildroot-2024.02.9"))
KERNEL = os.path.join(BR, "output/build/linux-6.1.44/arch/riscv/boot/Image")
INITRD = os.path.join(BUILD, "initramfs.cpio.gz")
DTB = os.path.join(BUILD, "rv_soc_linux.dtb")
BOOTROM = os.path.join(BUILD, "tests", "bootrom.bin")
FW = os.path.join(BUILD, "fw_jump.bin")

PROMPT = b"~ # "


def main():
    max_cycles = os.environ.get("MAX_CYCLES", "2500000000" if ZYNQ else "1500000000")
    cmd = [
        SIM, "+rom=" + BOOTROM, "+bios=" + FW, "+dtb=" + DTB,
        "+kernel=" + KERNEL, "+kernel_addr=0x80400000",
        "+initrd=" + INITRD, "+initrd_addr=0x81900000",
        "+max_cycles=" + max_cycles, "+stdin",
    ]
    p = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                         stderr=subprocess.STDOUT, bufsize=0)
    buf = b""
    t0 = time.time()

    def pump(slice_timeout):
        nonlocal buf
        r, _, _ = select.select([p.stdout], [], [], slice_timeout)
        if r:
            chunk = os.read(p.stdout.fileno(), 4096)
            if not chunk:
                return False
            sys.stdout.write(chunk.decode("utf-8", "replace"))
            sys.stdout.flush()
            buf += chunk
        if p.poll() is not None:
            rest = p.stdout.read()
            if rest:
                sys.stdout.write(rest.decode("utf-8", "replace"))
                sys.stdout.flush()
                buf += rest
            return False
        return True

    def wait_for(marker, timeout):
        nonlocal buf
        deadline = time.time() + timeout
        while marker not in buf:
            if time.time() >= deadline:
                return False
            if not pump(min(0.5, max(0.0, deadline - time.time()))):
                return marker in buf
        buf = b""
        return True

    def send(text):
        try:
            p.stdin.write(text.encode() + b"\n")
            p.stdin.flush()
        except BrokenPipeError:
            pass

    ok = True
    # 1. Wait for the interactive shell prompt.
    if not wait_for(PROMPT, 600):
        print("\n[FAIL] shell prompt not reached")
        ok = False
    else:
        print("\n[OK] shell prompt reached")

    checks = [
        ("uname -a", b"Linux "),
        ("cat /proc/cpuinfo", b"sv32"),
        ("echo HELLO_FROM_USERSPACE", b"HELLO_FROM_USERSPACE"),
    ]
    if ok:
        for command, marker in checks:
            send(command)
            if not wait_for(marker, 60):
                print(f"\n[FAIL] no '{marker.decode()}' after '{command}'")
                ok = False
                break
            if not wait_for(PROMPT, 60):
                print(f"\n[FAIL] prompt not returned after '{command}'")
                ok = False
                break
            print(f"[OK] {command}")

    if ok:
        send("poweroff -f")
        deadline = time.time() + 120
        while time.time() < deadline and p.poll() is None:
            pump(0.5)

    try:
        rc = p.wait(timeout=10)
    except subprocess.TimeoutExpired:
        p.kill()
        rc = -9
    print(f"\n--- sim exit code {rc}, elapsed {time.time()-t0:.1f}s ---")
    return 0 if (ok and rc == 0) else 1


if __name__ == "__main__":
    sys.exit(main())

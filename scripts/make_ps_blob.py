#!/usr/bin/env python3
"""Pack RISC-V firmware images into a blob embedded in the PS loader ELF.

Blob layout (little-endian):
  offset 0  : magic  'R','V','I','M'
  offset 4  : version u32 = 1
  offset 8  : count u32
  offset 12 : reserved u32 = 0
  offset 16 : count * { dst u32, offset u32, size u32 }   (offset from blob start)
  data      : each segment padded to a 4-byte boundary

Destination addresses are PS physical DDR addresses (== PL HP0 AXI addresses).
The RISC-V core maps 0x8000_0000 to AXI/DDR 0x1000_0000 (DDR_BASE in
rv_zynq_top / rv_cache), so each image lives at DDR_BASE + (RV - 0x8000_0000):
  OpenSBI fw_jump : 0x1000_0000  (RISC-V 0x8000_0000)
  Linux Image     : 0x1040_0000  (RISC-V 0x8040_0000)
  initramfs       : 0x1190_0000  (RISC-V 0x8190_0000)
  DTB             : 0x11F0_0000  (RISC-V 0x81F0_0000)
The PS loader also writes the "RVGO" gate word to DDR 0x11FF_FF00
(RISC-V 0x81FF_FF00, uncached window polled by the boot ROM).
"""
import struct
import sys

SEGMENTS = [
    ("fw_jump", 0x10000000),
    ("kernel",  0x10400000),
    ("initrd",  0x11900000),
    ("dtb",     0x11F00000),
]

def align4(n):
    return (n + 3) & ~3

def main():
    if len(sys.argv) != 6:
        print("usage: make_ps_blob.py <out.bin> <fw_jump.bin> <kernel_Image> <initrd> <dtb>")
        return 2
    out_path = sys.argv[1]
    paths = sys.argv[2:]
    datas = []
    for name, dst in SEGMENTS:
        with open(paths[len(datas)], "rb") as f:
            d = f.read()
        datas.append((name, dst, d))

    count = len(datas)
    header_size = 16 + 12 * count
    cur = align4(header_size)
    entries = []
    payload = bytearray()
    for name, dst, d in datas:
        pad = align4(len(d)) - len(d)
        entries.append((dst, cur, len(d)))
        payload += d + b"\x00" * pad
        print("  %-8s dst=0x%08x size=%-8d offset=0x%x" % (name, dst, len(d), cur))
        cur += align4(len(d))

    with open(out_path, "wb") as f:
        f.write(b"RVIM")
        f.write(struct.pack("<III", 1, count, 0))
        for dst, off, size in entries:
            f.write(struct.pack("<III", dst, off, size))
        pad = align4(header_size) - header_size
        f.write(b"\x00" * pad)
        f.write(payload)
    print("wrote %s (%d bytes)" % (out_path, cur))
    return 0

if __name__ == "__main__":
    sys.exit(main())

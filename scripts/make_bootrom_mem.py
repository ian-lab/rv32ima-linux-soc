#!/usr/bin/env python3
"""Convert bootrom.bin into a 32-bit word $readmemh file (little-endian, 4 KB)."""
import sys

def main():
    if len(sys.argv) != 3:
        print("usage: make_bootrom_mem.py <bootrom.bin> <bootrom.mem>")
        return 2
    src, dst = sys.argv[1], sys.argv[2]
    with open(src, "rb") as f:
        data = f.read()
    if len(data) > 4096:
        print("ERROR: bootrom too large (%d > 4096)" % len(data))
        return 1
    data = data + b"\x00" * (4096 - len(data))
    words = []
    for i in range(0, 4096, 4):
        w = data[i] | (data[i + 1] << 8) | (data[i + 2] << 16) | (data[i + 3] << 24)
        words.append("%08x" % w)
    with open(dst, "w") as f:
        f.write("\n".join(words) + "\n")
    print("wrote %s (%d words, %d bytes payload)" % (dst, len(words), len(data.rstrip(b"\x00"))))
    return 0

if __name__ == "__main__":
    sys.exit(main())

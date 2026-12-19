#!/usr/bin/env python3
"""Find GSL touch firmware tables in a kernel image.
GSL firmware = array of struct { u32 offset; u32 val; } where offset is a page-register write (0xf0)
or a register 0x00..0x7c (multiple of 4). Prints candidate runs; writes each as a silead-format .fw
(the mainline silead driver uses exactly this {u32 offset, u32 val} little-endian layout)."""
import struct, sys, os

data = open(sys.argv[1], "rb").read()
outdir = sys.argv[2]; os.makedirs(outdir, exist_ok=True)

def ok(off):
    o, v = struct.unpack_from("<II", data, off)
    return o == 0xF0 or (o <= 0x7C and o % 4 == 0)

runs = []
for align in range(0, 8, 4):          # tables are 4-byte aligned; entries 8 bytes
    i = align; start = None; n = 0
    while i + 8 <= len(data):
        if ok(i):
            if start is None: start, n = i, 0
            n += 1
        else:
            if start is not None and n >= 500:
                runs.append((start, n))
            start = None
        i += 8
    if start is not None and n >= 500: runs.append((start, n))

runs = sorted(set(runs))
for k, (start, n) in enumerate(runs):
    blob = data[start:start + n * 8]
    pages = sum(1 for j in range(n) if struct.unpack_from("<I", blob, j * 8)[0] == 0xF0)
    first = [struct.unpack_from("<II", blob, j * 8) for j in range(3)]
    name = f"{outdir}/cand{k}_off{start:#x}_n{n}.fw"
    open(name, "wb").write(blob)
    print(f"cand{k}: file offset {start:#x}, {n} entries ({n*8} bytes), {pages} page selects, first {[(hex(a), hex(b)) for a, b in first]}")
print(f"{len(runs)} candidate tables")

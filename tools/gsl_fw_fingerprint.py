#!/usr/bin/env python3
"""Find a few chip-memory addresses (page, offset) that tell the 7 candidate GSL firmwares apart.
usage: gsl_fw_fingerprint.py dir   -> prints addresses and each candidate's expected values (JSON too)"""
import glob, json, struct, sys, os
d = sys.argv[1]
mem = {}
for path in sorted(glob.glob(f"{d}/fw-*.fw")):
    data = open(path, "rb").read(); page = 0; m = {}
    for i in range(0, len(data), 8):
        o, v = struct.unpack_from("<II", data, i)
        if o == 0xF0: page = v
        else: m[(page, o)] = v
    mem[os.path.basename(path)] = m
names = list(mem)
common = set.intersection(*(set(m) for m in mem.values()))
# greedily choose addresses that split the candidates until every candidate is unique
chosen, groups = [], [names]
for addr in sorted(common):
    if all(len(g) == 1 for g in groups): break
    new = []
    for g in groups:
        by = {}
        for n in g: by.setdefault(mem[n][addr], []).append(n)
        new.extend(by.values())
    if len(new) > len(groups):
        chosen.append(addr); groups = new
# add two more for confidence
for addr in sorted(common):
    if len(chosen) >= len(names) + 1: break
    if addr not in chosen and len({mem[n][addr] for n in names}) == len(names): chosen.append(addr)
print("distinguishing addresses (page, offset):", [(hex(p), hex(o)) for p, o in chosen])
for n in names:
    print(f"{n:24s}", " ".join(f"{mem[n][a]:08x}" for a in chosen))
json.dump({"addrs": chosen, "expect": {n: [mem[n][a] for a in chosen] for n in names}},
          open(f"{d}/fingerprint.json", "w"))

#!/usr/bin/env python3
"""Split trimmed GSL tables wherever a new firmware starts ({0xf0,0x2} after page numbers went higher),
dedupe by hash, write fw-<hash>.fw files. usage: gsl_fw_split.py dir"""
import glob, hashlib, struct, sys, os
d = sys.argv[1]; seen = {}
for path in sorted(glob.glob(f"{d}/trimmed-*.fw")):
    data = open(path, "rb").read()
    ents = [struct.unpack_from("<II", data, i) for i in range(0, len(data), 8)]
    starts = [0]; maxpage = 0
    for i, (o, v) in enumerate(ents):
        if o == 0xF0:
            if v == 0x2 and maxpage > 0x10 and i > 0: starts.append(i); maxpage = 0
            maxpage = max(maxpage, v)
    starts.append(len(ents))
    for a, b in zip(starts, starts[1:]):
        part = ents[a:b]
        while part and part[-1] == (0, 0): part = part[:-1]
        blob = b"".join(struct.pack("<II", o, v) for o, v in part)
        h = hashlib.sha256(blob).hexdigest()[:12]
        src = f"{os.path.basename(path)}[{a}:{b}]"
        if h in seen: seen[h][1].append(src); continue
        out = f"{d}/fw-{h}.fw"; open(out, "wb").write(blob)
        seen[h] = (len(part), [src])
for h, (n, srcs) in seen.items():
    print(f"fw-{h}.fw  {n} entries  from {', '.join(srcs)}")

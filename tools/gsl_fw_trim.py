#!/usr/bin/env python3
"""Trim a candidate GSL table to the real firmware: first page-select (0xf0) entry .. last non-zero entry.
usage: gsl_fw_trim.py in.fw out.fw"""
import struct, sys, hashlib
d = open(sys.argv[1], "rb").read()
ents = [struct.unpack_from("<II", d, i) for i in range(0, len(d) - 7, 8)]
first = next(i for i, (o, v) in enumerate(ents) if o == 0xF0)
last = max(i for i, (o, v) in enumerate(ents) if (o, v) != (0, 0))
fw = ents[first:last + 1]
pages = sorted({v for o, v in fw if o == 0xF0})
blob = b"".join(struct.pack("<II", o, v) for o, v in fw)
open(sys.argv[2], "wb").write(blob)
print(f"entries {len(fw)} ({len(blob)} bytes), page selects {sum(o == 0xF0 for o, v in fw)}, "
      f"pages {pages[0]:#x}..{pages[-1]:#x} ({len(pages)} distinct), first {fw[0][0]:#x}={fw[0][1]:#x}, "
      f"sha256 {hashlib.sha256(blob).hexdigest()[:16]}")

#!/usr/bin/env python3
"""Resolve phandle numbers in a dtc-decompiled .dts to node paths.

usage: dtph.py FILE.dts 0x80 0xd9 ...
"""
import re
import sys

path_stack, ph = [], {}
open_re = re.compile(r'^\s*(?:[\w-]+:\s*)*([^\s{]+)\s*\{\s*$')
with open(sys.argv[1], encoding='utf-8', errors='replace') as f:
    for line in f:
        m = open_re.match(line)
        if m:
            path_stack.append(m.group(1))
            continue
        if line.strip() == '};':
            if path_stack:
                path_stack.pop()
            continue
        m = re.match(r'^\s*phandle\s*=\s*<(0x[0-9a-f]+)>;', line)
        if m:
            ph[int(m.group(1), 16)] = '/' + '/'.join(s for s in path_stack if s != '/')
for a in sys.argv[2:]:
    print(f'{a:8s} -> {ph.get(int(a, 16), "?")}')

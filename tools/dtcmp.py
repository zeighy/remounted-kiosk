#!/usr/bin/env python3
"""Compare two flattened (dtc-decompiled) device trees by node path.

usage: dtcmp.py A.dts B.dts [--props PATH_SUBSTR ...]
Prints nodes whose enabled-state differs, nodes only in one tree, and
(optionally) full property diffs for nodes whose path contains PATH_SUBSTR.
"""
import re
import sys


def parse(path):
    nodes = {}
    stack = []
    open_re = re.compile(r'^\s*(?:[\w-]+:\s*)*([^\s{]+)\s*\{\s*$')
    prop_re = re.compile(r'^\s*([^\s=;]+)\s*(?:=\s*(.*))?;\s*$')
    with open(path, encoding='utf-8', errors='replace') as f:
        for line in f:
            if line.strip().startswith(('/dts-v1/', '/memreserve/')):
                continue
            m = open_re.match(line)
            if m:
                name = m.group(1)
                stack.append(name)
                p = '/' + '/'.join(s for s in stack if s != '/')
                nodes.setdefault(p, {})
                continue
            if line.strip() == '};':
                if stack:
                    stack.pop()
                continue
            m = prop_re.match(line)
            if m and stack:
                p = '/' + '/'.join(s for s in stack if s != '/')
                nodes[p][m.group(1)] = (m.group(2) or '').strip()
    return nodes


def enabled(props):
    st = props.get('status', '"okay"').strip('"')
    return st in ('okay', 'ok')


def compat(props):
    return props.get('compatible', '').replace('\\0', ' ')[:70]


def main():
    a_path, b_path = sys.argv[1], sys.argv[2]
    want = sys.argv[sys.argv.index('--props') + 1:] if '--props' in sys.argv else []
    a, b = parse(a_path), parse(b_path)
    interesting = lambda p: p.count('/') <= 3 and not p.startswith(('/__', '/aliases', '/pinctrl/'))

    print(f'## enabled in A ({a_path}) but disabled/missing in B ({b_path})')
    for p in sorted(a):
        if interesting(p) and enabled(a[p]) and 'compatible' in a[p] and (p not in b or not enabled(b[p])):
            print(f'  {p:60s} {compat(a[p])}  {"(missing in B)" if p not in b else ""}')
    print(f'\n## enabled in B but disabled/missing in A')
    for p in sorted(b):
        if interesting(p) and enabled(b[p]) and 'compatible' in b[p] and (p not in a or not enabled(a[p])):
            print(f'  {p:60s} {compat(b[p])}  {"(missing in A)" if p not in a else ""}')
    for w in want:
        for p in sorted(set(a) | set(b)):
            if w in p:
                print(f'\n## props: {p}')
                pa, pb = a.get(p, {}), b.get(p, {})
                for k in sorted(set(pa) | set(pb)):
                    va, vb = pa.get(k), pb.get(k)
                    if va != vb:
                        print(f'  {k}:\n    A: {(va or "-")[:160]}\n    B: {(vb or "-")[:160]}')


if __name__ == '__main__':
    main()

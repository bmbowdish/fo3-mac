#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Braden Bowdish
"""Map FNV globals to Fallout 3: for each FNV data address, the FNV functions whose code holds it (relocated
operands) are searched for in Fallout3.exe (match_fnv's wildcard matching, from the function start); where one
matches uniquely, the dword at the same offset in the FO3 copy is the FO3 address.
usage: map_global.py FalloutNV.exe FNV_funcs.txt Fallout3.exe HEXADDR..."""
import re, sys, bisect, lief, capstone
fnv, ffuncs, fo3 = sys.argv[1:4]; targets = [int(x, 16) for x in sys.argv[4:]]
def load(p):
    b = lief.parse(p); base = b.optional_header.imagebase; rel = set()
    for r in b.relocations:
        for e in r.entries:
            if int(e.type) == 3: rel.add(base + e.address)
    return b, base, rel
A, ab, arel = load(fnv); B, bb, _ = load(fo3)
starts = []; sizes = {}
for l in open(ffuncs):
    f = l.split("#")[0].split()
    if f: a = int(f[0], 16); starts.append(a); sizes[a] = int(f[1], 0)
starts.sort()
at = A.get_section(".text"); atb = bytes(at.content); ata = ab + at.virtual_address
bt = B.get_section(".text"); btb = bytes(bt.content); bta = bb + bt.virtual_address
md = capstone.Cs(capstone.CS_ARCH_X86, capstone.CS_MODE_32)
def pattern(a, n):
    raw = atb[a - ata:a - ata + n]; rel = set()
    for ins in md.disasm(raw, a):
        if ins.size >= 5 and (ins.bytes[0] in (0xE8, 0xE9) or (ins.bytes[0] == 0x0F and 0x80 <= ins.bytes[1] <= 0x8F)):
            rel.update(range(ins.address + ins.size - 4, ins.address + ins.size))
    pat = b""; i = 0
    while i < n:
        if a + i in arel: pat += b"...."; i += 4
        elif a + i in rel: pat += b"."; i += 1
        else: pat += re.escape(raw[i:i + 1]); i += 1
    return pat
for t in targets:
    sites = [r for r in arel if ata <= r < ata + len(atb) and int.from_bytes(atb[r - ata:r - ata + 4], "little") == t]
    res = {}
    for s in sorted(sites)[:40]:
        k = bisect.bisect_right(starts, s) - 1
        if k < 0: continue
        fa = starts[k]; off = s - fa
        for n in (max(off + 4, 32), max(off + 4, 64) + 32, off + 4 + 128):
            hits = [m.start() for m in re.finditer(pattern(fa, min(n, sizes.get(fa, n) if sizes.get(fa, 0) > off + 4 else n)), btb, re.S)]
            if len(hits) == 1:
                v = int.from_bytes(btb[hits[0] + off:hits[0] + off + 4], "little")
                res.setdefault(v, []).append("%08x@%08x" % (fa, bta + hits[0])); break
    print("%08x -> %s" % (t, "; ".join("%08x (%d: %s)" % (v, len(w), " ".join(w[:3])) for v, w in res.items()) or "NONE"))

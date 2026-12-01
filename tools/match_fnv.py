#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Braden Bowdish
"""Find FNV code in Fallout3.exe: for each "ADDR ..." line of a FNV list file, the bytes at ADDR in FalloutNV.exe
(relocated dwords as wildcards) are searched for in Fallout3.exe's .text. Prints "FNVADDR -> FO3ADDR(s)".
usage: match_fnv.py FalloutNV.exe Fallout3.exe LISTFILE [NBYTES]"""
import re, sys, lief
fnv, fo3, lst = sys.argv[1:4]
nb = int(sys.argv[4]) if len(sys.argv) > 4 else 48
def load(p):
    b = lief.parse(p); base = b.optional_header.imagebase
    relocs = set()
    for r in b.relocations:
        for e in r.entries:
            if int(e.type) == 3: relocs.add(base + e.address)
    return b, base, relocs
A, abase, arel = load(fnv); B, bbase, _ = load(fo3)
def rd(b, base, va, n): return bytes(b.get_content_from_virtual_address(va, n))
t = B.get_section(".text"); tb = bytes(t.content); tva = bbase + t.virtual_address
for line in open(lst):
    f = line.split("#")[0].split()
    if not f: continue
    a = int(f[0], 16); n = nb
    raw = rd(A, abase, a, n); pat = b""; i = 0
    rel = set()   # rel32 operands of calls and jumps: wildcards too
    import capstone
    for ins in capstone.Cs(capstone.CS_ARCH_X86, capstone.CS_MODE_32).disasm(raw, a):
        if ins.size >= 5 and (ins.bytes[0] in (0xE8, 0xE9) or (ins.bytes[0] == 0x0F and 0x80 <= ins.bytes[1] <= 0x8F)):
            rel.update(range(ins.address + ins.size - 4, ins.address + ins.size))
    while i < n:
        if a + i in rel: pat += b"."; i += 1; continue
        if any(a + i - k in arel for k in range(4) if a + i - k >= a) and (a + i) in arel:
            pat += b"...." ; i += 4
        elif any((a + i - k) in arel for k in range(1, 4)): pat += b"."; i += 1
        else: pat += re.escape(raw[i:i+1]); i += 1
    hits = [tva + m.start() for m in re.finditer(pat, tb, re.S)]
    print("%08x -> %s  %s" % (a, " ".join("%08x" % h for h in hits[:40]) or "NONE", " ".join(f[1:])))

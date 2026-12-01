#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Braden Bowdish
"""Functions (from a funcs list) whose code holds a given absolute address: xref.py EXE FUNCS HEXADDR..."""
import sys, bisect, lief
b = lief.parse(sys.argv[1]); base = b.optional_header.imagebase
starts = sorted(int(l.split()[0], 16) for l in open(sys.argv[2]) if l.strip() and not l.startswith("#"))
sizes = {int(l.split()[0], 16): int(l.split()[1]) for l in open(sys.argv[2]) if l.strip() and not l.startswith("#")}
t = b.get_section(".text"); tb = bytes(t.content); ta = base + t.virtual_address
rel = [base + e.address for r in b.relocations for e in r.entries if int(e.type) == 3]
for x in sys.argv[3:]:
    v = int(x, 16); out = set()
    for r in rel:
        if ta <= r < ta + len(tb) and int.from_bytes(tb[r - ta:r - ta + 4], "little") == v:
            k = bisect.bisect_right(starts, r) - 1
            out.add((starts[k], sizes[starts[k]]) if k >= 0 else (r, 0))
    print(x, " ".join("%08x(%d)" % o for o in sorted(out)))

#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Braden Bowdish
"""Disassemble an exe at a VA: xdis.py EXE HEXADDR [COUNT]"""
import sys, lief, capstone
b = lief.parse(sys.argv[1]); a = int(sys.argv[2], 16); n = int(sys.argv[3]) if len(sys.argv) > 3 else 40
md = capstone.Cs(capstone.CS_ARCH_X86, capstone.CS_MODE_32)
code = bytes(b.get_content_from_virtual_address(a, n * 8))
for i, ins in enumerate(md.disasm(code, a)):
    if i >= n: break
    print("%08x  %-8s %s" % (ins.address, ins.mnemonic, ins.op_str))

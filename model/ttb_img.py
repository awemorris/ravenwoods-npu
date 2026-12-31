#!/usr/bin/python3
#
# Lumiere GPU
# Copyright (C) 2026 Awe Morris
#
# SPDX-License-Identifier: Zlib
#
"""
ttb_img.py: a test of a whole job as memory images.

  in.hex      the memory before the job (descriptor, extent table, plan,
              weights, inputs; the outputs and the status block are 0)
  expect.hex  the memory after the job
  mask.hex    the same shape as expect.hex: ff = compare this byte,
              00 = do not compare (values that depend on the timing: the
              cycle count, the bubble count and the position of the first
              saturation in the status block)
  job.txt     the address of the descriptor, the parameters, the answer

A hex file is for $readmemh into a memory of bytes: "@<address>" starts a
region, then one byte per token, 16 in a line.  The bytes between the
regions are not memory (an access there is a bus error).
"""
import os

import ttb_enc as E

LOOSE = ('cycles', 'bubbles', 'sat_pos')


def copy(mem):
    """the regions of a memory image as a list of (base, bytes)"""
    return [(base, bytes(b)) for base, b in mem.reg]


def write_hex(path, regions):
    with open(path, 'w') as f:
        for base, b in sorted(regions):
            f.write('@%x\n' % base)
            for i in range(0, len(b), 16):
                f.write(' '.join('%02x' % x for x in b[i:i + 16]) + '\n')


def write_job(out, before, after, desc, status, cf, answer, note=''):
    """before, after: copy(mem) before and after the job"""
    os.makedirs(out, exist_ok=True)
    write_hex(os.path.join(out, 'in.hex'), before)
    write_hex(os.path.join(out, 'expect.hex'), after)
    mask = []
    for base, b in after:
        m = bytearray(b'\xff' * len(b))
        if base <= status < base + len(b):
            for name, off, n in E.STATUS:
                if name in LOOSE:
                    m[status - base + off:status - base + off + n] = bytes(n)
        mask.append((base, bytes(m)))
    write_hex(os.path.join(out, 'mask.hex'), mask)
    with open(os.path.join(out, 'job.txt'), 'w') as f:
        f.write('descriptor 0x%x\nstatus 0x%x\n' % (desc, status))
        f.write('answer result %d fault %d\n' % tuple(answer))
        for k in sorted(cf):
            f.write('%s %s\n' % (k, cf[k]))
        if note:
            f.write(note + '\n')


def read_hex(path):
    regions, cur = [], None
    for line in open(path):
        line = line.strip()
        if line.startswith('@'):
            cur = (int(line[1:], 16), bytearray())
            regions.append(cur)
        elif line:
            cur[1].extend(int(x, 16) for x in line.split())
    return [(base, bytes(b)) for base, b in regions]


def compare(expect, mask, got):
    """the number of bytes of got that differ from expect where the mask is ff"""
    bad = 0
    for (base, e), (_, m), (base2, g) in zip(sorted(expect), sorted(mask), sorted(got)):
        assert base == base2 and len(e) == len(g)
        bad += sum(1 for x, y, k in zip(e, g, m) if k and x != y)
    return bad

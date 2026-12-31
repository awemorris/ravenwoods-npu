#!/usr/bin/python3
#
# Lumiere GPU
# Copyright (C) 2026 Awe Morris
#
# SPDX-License-Identifier: Zlib
#
"""
ttb_vec.py: test vectors for the first TTB modules (number formats, PE,
conversions, binary32 arithmetic).

This file is the reference for the TTB number rules.
Everything is computed with Python integers, so the results do not depend
on the host's floating point.

Output, in the directory given by --out, for each vector set <name>:
  <name>.hex  one record per line, one hex word, for $readmemh.  The fields
              are packed from the most significant bit in the order of the
              header comment.  Inputs come first, expected outputs last.
  <name>.vh   localparams: VEC_<NAME>_N (records), VEC_<NAME>_W (bits of a
              record), VEC_<NAME>_<FIELD>_LSB and VEC_<NAME>_<FIELD>_W.

A testbench reads the file, drives the inputs and compares the outputs
after the latency of the module.  It does not compute expected values.

Every set holds the directed cases first (always the same) and then
--n random records made from --seed.

Sets:
  hsplit        FP16 word -> sign, significand, exponent (all words)
  h2f           FP16 -> binary32 (all words)
  wfmt          one weight of one column -> column input
  pe_w<W>       a PE, one record per cycle (W = SA_ACC_W)
  acc2f_w<W>    drained sum and exponent -> binary32
  f2h16         binary32 -> FP16 with saturation and the NaN rule
  fadd fmul     binary32 add / subtract, multiply
  fdiv fsqrt    binary32 divide, square root (used from the edge unit)

binary32 rule used by every operation here: an operand whose exponent
field is 0 counts as a zero of its sign.  A result is rounded to nearest
even to 24 bits as if the exponent had no limit; then a result whose
exponent field would be 255 or more is an infinity and one whose field
would be 0 or less is a zero of the sign of the result.  An exact zero
from a sum of two nonzero values is +0.  Every NaN result is 0x7FC00000.
"""
import argparse
import math
import os
import random

QNAN = 0x7FC00000
INF = 0x7F800000


# ---------------------------------------------------------------- binary32

def f_unpack(u):
    return u >> 31, (u >> 23) & 255, u & 0x7FFFFF


def f_round(s, m, x):
    """(-1)^s * m * 2^x (m > 0, any length) to binary32."""
    n = m.bit_length()
    if n > 24:
        sh = n - 24
        q = m >> sh
        r = m & ((1 << sh) - 1)
        half = 1 << (sh - 1)
        if r > half or (r == half and (q & 1)):
            q += 1
        if q == 1 << 24:
            q >>= 1
            sh += 1
        x += sh
    else:
        q = m << (24 - n)
        x -= 24 - n
    e = x + 150
    if e >= 255:
        return s << 31 | INF
    if e <= 0:
        return s << 31
    return s << 31 | e << 23 | (q & 0x7FFFFF)


def fadd(a, b, sub=0):
    b ^= sub << 31
    sa, ea, fa = f_unpack(a)
    sb, eb, fb = f_unpack(b)
    nan_a, nan_b = ea == 255 and fa != 0, eb == 255 and fb != 0
    inf_a, inf_b = ea == 255 and fa == 0, eb == 255 and fb == 0
    if nan_a or nan_b or (inf_a and inf_b and sa != sb):
        return QNAN
    if inf_a:
        return sa << 31 | INF
    if inf_b:
        return sb << 31 | INF
    if ea == 0 and eb == 0:
        return (sa & sb) << 31
    if ea == 0:
        return b
    if eb == 0:
        return a
    lo = min(ea, eb)
    va = (fa | 0x800000) << (ea - lo)
    vb = (fb | 0x800000) << (eb - lo)
    v = (-va if sa else va) + (-vb if sb else vb)
    if v == 0:
        return 0
    return f_round(int(v < 0), abs(v), lo - 150)


def fmul(a, b):
    sa, ea, fa = f_unpack(a)
    sb, eb, fb = f_unpack(b)
    s = sa ^ sb
    nan_a, nan_b = ea == 255 and fa != 0, eb == 255 and fb != 0
    inf_a, inf_b = ea == 255 and fa == 0, eb == 255 and fb == 0
    za, zb = ea == 0, eb == 0
    if nan_a or nan_b or ((inf_a or inf_b) and (za or zb)):
        return QNAN
    if inf_a or inf_b:
        return s << 31 | INF
    if za or zb:
        return s << 31
    return f_round(s, (fa | 0x800000) * (fb | 0x800000), ea + eb - 300)


def fdiv(a, b):
    sa, ea, fa = f_unpack(a)
    sb, eb, fb = f_unpack(b)
    s = sa ^ sb
    nan_a, nan_b = ea == 255 and fa != 0, eb == 255 and fb != 0
    inf_a, inf_b = ea == 255 and fa == 0, eb == 255 and fb == 0
    za, zb = ea == 0, eb == 0
    if nan_a or nan_b or (inf_a and inf_b) or (za and zb):
        return QNAN
    if inf_a or zb:
        return s << 31 | INF
    if za or inf_b:
        return s << 31
    q, r = divmod((fa | 0x800000) << 30, fb | 0x800000)
    return f_round(s, q << 1 | (r != 0), ea - eb - 31)


def fsqrt(a):
    s, e, f = f_unpack(a)
    if e == 255 and f != 0:
        return QNAN
    if e == 0:
        return s << 31
    if s:
        return QNAN
    if e == 255:
        return INF
    m = f | 0x800000
    x = e - 150
    if x & 1:
        m <<= 1
        x -= 1
    m <<= 52
    x -= 52
    r = math.isqrt(m)
    return f_round(0, r << 1 | (r * r != m), x // 2 - 1)


def h2f(h):
    s, e, f = h >> 15, (h >> 10) & 31, h & 1023
    if e == 31:
        return QNAN if f else s << 31 | INF
    if e == 0:
        if f == 0:
            return s << 31
        n = f.bit_length()
        return s << 31 | (n + 102) << 23 | ((f << (24 - n)) & 0x7FFFFF)
    return s << 31 | (e + 112) << 23 | f << 13


def f2h16(u, pass_neginf=0):
    """binary32 -> (FP16, saturated, nan)."""
    s, e, f = f_unpack(u)
    if e == 255 and f != 0:
        return 0, 0, 1
    if u == 0xFF800000 and pass_neginf:
        return 0xFC00, 0, 0
    if e == 0:
        return s << 15, 0, 0
    if (u & 0x7FFFFFFF) > 0x477FE000:               # more than 65504
        return s << 15 | 0x7BFF, 1, 0
    m = f | 0x800000
    x = e - 150
    sh = max(13, -24 - x)                           # 11 bits, or down to 2^-24
    q = m >> sh
    r = m & ((1 << sh) - 1)
    half = 1 << (sh - 1)
    if r > half or (r == half and (q & 1)):
        q += 1
    x += sh
    if q == 0:
        return s << 15, 0, 0
    n = q.bit_length()
    ev = n - 1 + x
    if ev < -14:
        return s << 15 | q, 0, 0                    # x is -24 here
    if n > 11:
        q >>= n - 11
    else:
        q <<= 11 - n
    return s << 15 | (ev + 15) << 10 | (q & 1023), 0, 0


def acc2f(S, E, W):
    """Sum S (W bits, two's complement) times 2^E -> binary32."""
    if S >> (W - 1):
        S -= 1 << W
    if S == 0:
        return 0
    return f_round(int(S < 0), abs(S), E)


# ------------------------------------------------- number formats, the PE

def hsplit(h):
    """FP16 -> (sign, significand 11, exponent 5).  The exponent is the
    field, with 1 for the field 0; the value is sig * 2^(exp - 25)."""
    e = (h >> 10) & 31
    return h >> 15, (h & 1023) | (1024 if e else 0), e if e else 1


FMT_I8S, FMT_I8U, FMT_F16, FMT_BF16, FMT_F32A, FMT_F32B = range(6)


def wfmt(fmt, raw, cmax, z):
    """One weight -> (sign, significand 12, shift 6, nan/inf flag).

    raw: the weight (8, 16 or 32 bits).  cmax: the largest exponent of the
    column (signed).  z: the zero point (8 bits; INT8 only).
    """
    if fmt in (FMT_I8S, FMT_I8U):
        q, zz = raw & 255, z & 255
        if fmt == FMT_I8S:
            q -= 256 if q & 128 else 0
            zz -= 256 if zz & 128 else 0
        d = q - zz
        return int(d < 0), abs(d), 0, 0
    if fmt == FMT_F16:
        s, e, f = raw >> 15, (raw >> 10) & 31, raw & 1023
        special = e == 31
        sig = f | (1024 if e else 0)
        ex = e - 15 if e else -14
    else:
        if fmt == FMT_BF16:
            raw <<= 16
        s, e, f = f_unpack(raw)
        special = e == 255
        sig = f | (0x800000 if e else 0)
        ex = e - 127 if e else -126
        if fmt == FMT_BF16:
            sig >>= 16
        elif fmt == FMT_F32A:
            sig >>= 12
        else:
            sig &= 0xFFF
    if special:
        return s, 0, 63, int(fmt != FMT_F32B)
    d = cmax - ex
    if d >= 63:
        return s, 0, 63, 0
    assert d >= 0, "the column exponent is smaller than a weight's"
    return s, sig, d, 0


OP_NOP, OP_MAC, OP_DRN, OP_CLR = range(4)


class Pe:
    """A PE, cycle by cycle (every cycle advances).

    step() takes the inputs of one cycle and returns the sum that is
    visible in that cycle, whether it is known, and the row input that
    xo_* shows in that cycle (None in the first cycle).  An op of cycle n
    is in the sum at the head of cycle n + 3: P1 (product, t) is taken at
    the end of cycle n, P2 (the placed product) at the end of cycle n + 1,
    the sum at the end of cycle n + 2.  DRN and CLR set the sum to 0.  The
    row input of cycle n is on xo_* in cycle n + 1, whatever the op.
    """

    def __init__(self, W):
        self.W = W
        self.mask = (1 << W) - 1
        self.p1 = None
        self.p2 = None
        self.acc = 0
        self.known = False
        self.xo = None

    def step(self, op, xs, xm, xsh, ws, wm, wsh, tsh, g):
        vis, known, xo = self.acc, self.known, self.xo
        if self.p2 is not None:
            op2, sg, val = self.p2
            if op2 == OP_MAC:
                self.acc = (self.acc - val if sg else self.acc + val) & self.mask
            elif op2 in (OP_DRN, OP_CLR):
                self.acc = 0
                self.known = True
        if self.p1 is not None:
            op1, sg, p, t, g1 = self.p1
            val = (p << (g1 - t)) & self.mask if t <= g1 else p >> (t - g1)
            self.p2 = (op1, sg, val)
        self.p1 = (op, xs ^ ws, xm * wm, xsh + wsh + tsh, g)
        self.xo = (xs, xm, xsh)
        return vis, known, xo


# ------------------------------------------------------------ vector files

class Vec:
    def __init__(self, name, fields, note=""):
        self.name = name
        self.fields = fields                       # [(name, width)], MSB first
        self.width = sum(w for _, w in fields)
        self.rows = []
        self.note = note

    def add(self, *vals):
        assert len(vals) == len(self.fields), (self.name, vals)
        word = 0
        for v, (fn, w) in zip(vals, self.fields):
            v = int(v)
            if v < 0:
                v += 1 << w
            assert 0 <= v < 1 << w, (self.name, fn, v)
            word = word << w | v
        self.rows.append(word)

    def write(self, out, seed, n_directed):
        digits = (self.width + 3) // 4
        up = self.name.upper()
        with open(os.path.join(out, self.name + ".hex"), "w") as f:
            f.write("// %s: %d records of %d bits, the first %d directed, seed %d\n"
                    % (self.name, len(self.rows), self.width, n_directed, seed))
            f.write("// fields from the MSB: "
                    + " ".join("%s[%d]" % fw for fw in self.fields) + "\n")
            if self.note:
                f.write("// " + self.note + "\n")
            for word in self.rows:
                f.write("%0*x\n" % (digits, word))
        with open(os.path.join(out, self.name + ".vh"), "w") as f:
            f.write("// made by ttb_vec.py; fields of %s.hex\n" % self.name)
            f.write("localparam VEC_%s_N = %d;\n" % (up, len(self.rows)))
            f.write("localparam VEC_%s_W = %d;\n" % (up, self.width))
            lsb = self.width
            for fn, w in self.fields:
                lsb -= w
                f.write("localparam VEC_%s_%s_LSB = %d;\n" % (up, fn.upper(), lsb))
                f.write("localparam VEC_%s_%s_W = %d;\n" % (up, fn.upper(), w))


def f32_of(s, e, f):
    return s << 31 | e << 23 | f


F_EDGE = [0x00000000, 0x80000000, 0x00000001, 0x807FFFFF, 0x00800000, 0x80800000,
          0x00800001, 0x00FFFFFF, 0x01000000, 0x3F7FFFFF, 0x3F800000, 0xBF800000,
          0x3F800001, 0x3FFFFFFF, 0x40000000, 0x7F7FFFFF, 0xFF7FFFFF, 0x7F7FFFFE,
          0x7F000000, 0x7F800000, 0xFF800000, 0x7FC00000, 0xFFC00000, 0x7F800001,
          0x7FFFFFFF, 0x477FE000, 0x477FE001, 0x477FF000, 0x477FEFFF, 0xC77FE000,
          0xC77FE001, 0x33000000, 0x33000001, 0x32FFFFFF, 0x33800000, 0x33C00000,
          0x38800000, 0x387FFFFF, 0x38800001, 0x387FC000, 0x387FE000, 0x4B800000,
          0x4B000000, 0x3F000000, 0x3E800000, 0x3F800002, 0x3F800003, 0x41200000,
          0x1F800000, 0x20000000, 0x1FFFFFFF, 0x00C00000, 0x80C00000, 0x5F000000]


def rnd_f32(rng, near=None):
    """A binary32 word.  near: an exponent field to stay close to."""
    k = rng.random()
    if k < 0.03:
        return rng.choice(F_EDGE)
    s = rng.getrandbits(1)
    if near is not None and k < 0.75:
        e = min(254, max(1, near + rng.randint(-26, 26)))
    elif k < 0.80:
        e = rng.choice((0, 1, 2, 254, 255))
    else:
        e = rng.randint(1, 254)
    f = rng.getrandbits(23)
    if rng.random() < 0.35:                         # few low bits: exact ties
        f &= ~((1 << rng.randint(1, 23)) - 1)
    if rng.random() < 0.1:                          # a run of ones: carries
        f |= (1 << rng.randint(1, 23)) - 1
    return f32_of(s, e, f)


def gen_hsplit(rng, n):
    v = Vec("hsplit", [("h", 16), ("sign", 1), ("sig", 11), ("exp", 5)])
    for h in range(65536):
        v.add(h, *hsplit(h))
    return v, 65536


def gen_h2f(rng, n):
    v = Vec("h2f", [("h", 16), ("f", 32)])
    for h in range(65536):
        v.add(h, h2f(h))
    return v, 65536


def wfmt_exp(fmt, raw):
    """(exponent of a weight, the exponent field is all ones)."""
    if fmt == FMT_F16:
        e = (raw >> 10) & 31
        return (e - 15 if e else -14), e == 31
    if fmt == FMT_BF16:
        raw <<= 16
    e = (raw >> 23) & 255
    return (e - 127 if e else -126), e == 255


def gen_wfmt(rng, n):
    v = Vec("wfmt", [("fmt", 3), ("raw", 32), ("cmax", 16), ("z", 8),
                     ("sign", 1), ("sig", 12), ("sh", 6), ("flag", 1)],
            "fmt: 0 I8S 1 I8U 2 F16 3 BF16 4 F32A (first pass) 5 F32B (second pass)")

    def put(fmt, raw, d, z=0):
        ex, special = wfmt_exp(fmt, raw) if fmt > FMT_I8U else (0, True)
        cmax = max(-32768, min(32767, d if special else ex + d))
        v.add(fmt, raw, cmax, z, *wfmt(fmt, raw, cmax, z))

    for fmt in (FMT_I8S, FMT_I8U):
        for q in (0, 1, 127, 128, 255):
            for z in (0, 1, 127, 128, 255):
                put(fmt, q, 0, z)
                put(fmt, q, -32768, z)
    h_edge = (0x0000, 0x8000, 0x0001, 0x03FF, 0x0400, 0x8400, 0x3C00, 0x7BFF,
              0xFBFF, 0x7C00, 0xFC00, 0x7E00, 0x7C01, 0x0200)
    for raw in h_edge:
        for d in (0, 1, 61, 62, 63, 64, 100):
            put(FMT_F16, raw, d)
    b_edge = (0x0000, 0x8000, 0x0001, 0x007F, 0x0080, 0x3F80, 0xBF80, 0x7F7F,
              0x7F80, 0xFF80, 0x7FC0, 0x7F81)
    for raw in b_edge:
        for d in (0, 1, 62, 63, 64):
            put(FMT_BF16, raw, d)
    for raw in F_EDGE + [0x3F800FFF, 0x3F801000, 0x3FFFF000, 0x00000FFF, 0x00001000]:
        for d in (0, 1, 62, 63, 64, 300):
            for fmt in (FMT_F32A, FMT_F32B):
                put(fmt, raw, d)
    nd = len(v.rows)
    for _ in range(n):
        fmt = rng.randrange(6)
        if fmt <= FMT_I8U:
            put(fmt, rng.getrandbits(8), rng.randint(-32768, 32767), rng.getrandbits(8))
            continue
        if fmt == FMT_F16:
            raw = rng.choice(h_edge) if rng.random() < 0.05 else rng.getrandbits(16)
        elif fmt == FMT_BF16:
            raw = rnd_f32(rng) >> 16
        else:
            raw = rnd_f32(rng)
        k = rng.random()
        put(fmt, raw, rng.randint(0, 30) if k < 0.7 else rng.randint(55, 70) if k < 0.9
            else rng.randint(0, 400))
    return v, nd


def gen_pe(rng, n, W):
    v = Vec("pe_w%d" % W,
            [("op", 2), ("xs", 1), ("xm", 11), ("xsh", 6), ("ws", 1), ("wm", 12),
             ("wsh", 6), ("tsh", 4), ("g", 6), ("chk", 1), ("acc", W), ("xo", 18)],
            "one record per cycle; op: 0 NOP 1 MAC 2 DRN 3 CLR; acc is the sum "
            "visible in the cycle of the record, to compare when chk is 1; xo is "
            "{sign, significand, shift} on xo_* in the cycle of the record, to "
            "compare in every record but the first")
    pe = Pe(W)

    def cyc(op, xs=0, xm=0, xsh=0, ws=0, wm=0, wsh=0, tsh=0, g=0):
        acc, known, xo = pe.step(op, xs, xm, xsh, ws, wm, wsh, tsh, g)
        xo = 0 if xo is None else xo[0] << 17 | xo[1] << 6 | xo[2]
        v.add(op, xs, xm, xsh, ws, wm, wsh, tsh, g, int(known), acc if known else 0, xo)

    def idle(k=4):
        for _ in range(k):
            cyc(OP_NOP)

    def rx():
        """a row input of any value"""
        return rng.getrandbits(1), rng.getrandbits(11), rng.getrandbits(6)

    cyc(OP_CLR)
    idle()
    for g in (0, 1, 5, 20, 37, 62, 63):                 # t around G
        for t in (g - 1, g, g + 1, g + 22, g + 23, g + 24, 0, 141):
            if not 0 <= t <= 141:
                continue
            xsh = min(t, 63)
            wsh = min(t - xsh, 63)
            tsh = t - xsh - wsh
            for xs, ws in ((0, 0), (1, 0), (0, 1), (1, 1)):
                cyc(OP_MAC, xs, 2047, xsh, ws, 4095, wsh, tsh, g)
                cyc(OP_MAC, xs, 1025, xsh, ws, 2049, wsh, tsh, g)
                cyc(OP_MAC, xs, 1, xsh, ws, 1, wsh, tsh, g)
    idle()
    cyc(OP_CLR)
    for _ in range(40):                                 # wrap of the sum
        cyc(OP_MAC, 0, 2047, 0, 0, 4095, 0, 0, 63)
    for _ in range(80):
        cyc(OP_MAC, 1, 2047, 0, 0, 4095, 0, 0, 63)
    idle()
    cyc(OP_MAC, 0, 1500, 3, 1, 3000, 2, 0, 30)          # DRN right after MAC: the sum with the product, then 0
    cyc(OP_DRN, 1, 2047, 63)
    idle()
    cyc(OP_MAC, 0, 1500, 3, 0, 3000, 2, 0, 30)          # MAC right after DRN: the new sum starts from 0
    cyc(OP_MAC, 1, 1200, 1, 0, 2500, 4, 0, 30)
    cyc(OP_DRN, 0, 1, 0)
    cyc(OP_MAC, 0, 1100, 2, 0, 2100, 3, 0, 30)
    cyc(OP_MAC, 0, 1300, 0, 1, 2300, 1, 0, 30)
    idle()
    cyc(OP_MAC, 0, 1700, 2, 0, 2700, 2, 0, 28)          # DRN, DRN, NOP, CLR and MAC in a row
    cyc(OP_DRN, 0, 1024, 5)
    cyc(OP_DRN, 1, 0, 0)
    cyc(OP_NOP, 1, 2047, 63)
    cyc(OP_CLR, 0, 1365, 42)
    cyc(OP_MAC, 1, 1024, 0, 1, 2048, 0, 12, 40)
    idle()
    for op in (OP_NOP, OP_MAC, OP_DRN, OP_CLR):         # xo takes the row input with every op
        for x in ((0, 0, 0), (1, 2047, 63), (0, 1365, 21), (1, 682, 42), (0, 1, 1), (1, 1024, 32)):
            cyc(op, x[0], x[1], x[2], 0, 2048, 0, 0, 30)
    idle()
    cyc(OP_CLR)
    idle()
    nd = len(v.rows)
    left = n
    while left > 0:
        kind = rng.random()
        g = rng.randint(0, 63)
        tsh = rng.choice((0, 0, 0, 12, 12, rng.randint(0, 15)))
        k = min(left, rng.randint(1, 300))
        left -= k
        if kind < 0.75:                                 # groups: MACs, then one DRN; the next group follows at once or later
            for _ in range(k):
                if rng.random() < 0.6:
                    xsh, wsh = rng.randint(0, 12), rng.randint(0, 12)
                else:
                    xsh, wsh = rng.randint(0, 63), rng.randint(0, 63)
                xm = rng.choice((0, rng.randint(1, 1023), rng.randint(1024, 2047),
                                 rng.randint(1024, 2047)))
                wm = rng.choice((0, rng.randint(1, 255), rng.randint(2048, 4095),
                                 rng.randint(0, 4095)))
                cyc(OP_MAC, rng.getrandbits(1), xm, xsh, rng.getrandbits(1), wm, wsh, tsh, g)
            for _ in range(rng.choice((0, 0, 0, 1, 2, 5))):
                cyc(OP_NOP, *rx())
            cyc(OP_DRN, *rx())
            for _ in range(rng.choice((0, 0, 0, 1, 3))):
                cyc(rng.choice((OP_NOP, OP_NOP, OP_DRN)), *rx())
            left -= 4
        else:                                           # any op, any field
            for _ in range(k):
                cyc(rng.choice((OP_NOP, OP_MAC, OP_MAC, OP_MAC, OP_DRN, OP_CLR)),
                    rng.getrandbits(1), rng.getrandbits(11), rng.getrandbits(6),
                    rng.getrandbits(1), rng.getrandbits(12), rng.getrandbits(6),
                    rng.getrandbits(4), rng.getrandbits(6))
    idle()
    return v, nd


def gen_acc2f(rng, n, W):
    v = Vec("acc2f_w%d" % W, [("s", W), ("e", 18), ("f", 32)],
            "the value is s (two's complement) times 2^e (e signed)")

    def put(S, E):
        S &= (1 << W) - 1
        v.add(S, E, acc2f(S, E, W))

    top = 1 << (W - 1)
    for S in (0, 1, -1, 2, 3, top - 1, -top, -top + 1, 0xFFFFFF, 0x1000000, 0x1000001,
              0x1000002, 0x1000003, 0x1FFFFFF, 0x3FFFFFD, 0x3FFFFFE, 0x3FFFFFF,
              -0x1000001, -0x1000003, -0x1FFFFFF):
        for E in (0, -10, -40, -149, -150, 100, 127, 128, -131072, 131071):
            put(S, E)
        n_ = (abs(S) if S else 1).bit_length()
        for dE in range(-3, 4):                         # around the two ends
            put(S, -126 - (n_ - 1) + dE)
            put(S, 128 - (n_ - 1) + dE)
    nd = len(v.rows)
    for _ in range(n):
        nb = rng.randint(1, W - 1)
        S = rng.getrandbits(nb) | 1 << (nb - 1)
        if nb > 26 and rng.random() < 0.5:              # close to a tie
            S = (S >> (nb - 24) << (nb - 24)) + (1 << (nb - 25)) + rng.randint(-2, 2)
        if rng.random() < 0.5:
            S = -S
        k = rng.random()
        if k < 0.8:
            E = rng.randint(-170, 60) - (0 if rng.random() < 0.5 else nb)
        elif k < 0.9:
            E = rng.choice((-126, 128)) - nb + rng.randint(-2, 2)
        else:
            E = rng.randint(-131072, 131071)
        put(S, E)
    return v, nd


def gen_f2h16(rng, n):
    v = Vec("f2h16", [("f", 32), ("pass", 1), ("h", 16), ("sat", 1), ("nan", 1)],
            "pass: write minus infinity as it is")

    def put(u, p):
        v.add(u, p, *f2h16(u, p))

    for u in F_EDGE:
        put(u, 0)
        put(u, 1)
    for h in (0x0001, 0x0002, 0x03FF, 0x0400, 0x0401, 0x3BFF, 0x3C00, 0x7BFE, 0x7BFF):
        f = h2f(h)
        for d in (-0x1001, -0x1000, -0xFFF, -1, 0, 1, 0xFFF, 0x1000, 0x1001):
            for s in (0, 0x80000000):
                put(((f + d) & 0x7FFFFFFF) | s, 0)
    nd = len(v.rows)
    for _ in range(n):
        k = rng.random()
        if k < 0.6:
            u = f32_of(rng.getrandbits(1), rng.randint(100, 144), rng.getrandbits(23))
            if rng.random() < 0.5:
                u &= ~((1 << rng.randint(10, 14)) - 1)
                if rng.random() < 0.5:
                    u |= 0x1000
        elif k < 0.8:
            u = (h2f(rng.getrandbits(16)) + rng.randint(-2, 2)) & 0xFFFFFFFF
        else:
            u = rnd_f32(rng)
        put(u, rng.getrandbits(1))
    return v, nd


def gen_f2(rng, n, name, fn, sub):
    fields = [("a", 32), ("b", 32)] + ([("sub", 1)] if sub else []) + [("r", 32)]
    v = Vec(name, fields)

    def put(a, b, s=0):
        if sub:
            v.add(a, b, s, fn(a, b, s))
        else:
            v.add(a, b, fn(a, b))

    for a in F_EDGE:
        for b in F_EDGE:
            put(a, b)
            if sub:
                put(a, b, 1)
    if name == "fmul":                                  # a product that rounds up to the smallest normal number
        for a, b in ((0x20000001, 0x1FFFFFFE), (0x1FFFFFFE, 0x20000001), (0xA0000001, 0x1FFFFFFE)):
            put(a, b)
    nd = len(v.rows)
    for _ in range(n):
        a = rnd_f32(rng)
        ea = (a >> 23) & 255
        k = rng.random()
        if name == "fadd":
            b = rnd_f32(rng, ea)
            if k < 0.1:                                 # cancel to a few bits
                b = ((a ^ 0x80000000) + rng.randint(-3, 3)) & 0xFFFFFFFF
        elif name == "fmul":
            b = rnd_f32(rng, (127 - ea + rng.choice((0, 0, -127, 127))) % 256 if k < 0.5 else None)
        else:
            b = rnd_f32(rng, (ea + rng.choice((0, 0, -127, 127))) % 256 if k < 0.5 else None)
        put(a, b, rng.getrandbits(1))
    return v, nd


def gen_fsqrt(rng, n):
    v = Vec("fsqrt", [("a", 32), ("r", 32)])
    for a in F_EDGE + [0x40800000, 0x41100000, 0x3F800001]:
        v.add(a, fsqrt(a))
    nd = len(v.rows)
    for _ in range(n):
        a = rnd_f32(rng)
        k = rng.random()
        if k < 0.3:                                     # squares: exact results
            m = rng.getrandbits(12) | 0x800
            a = f_round(0, m * m, 2 * rng.randint(-60, 60))
        elif k < 0.8:
            a &= 0x7FFFFFFF
        v.add(a, fsqrt(a))
    return v, nd


def main():
    ap = argparse.ArgumentParser(description="test vectors for the first TTB modules")
    ap.add_argument("--out", default="vec", help="output directory")
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--n", type=int, default=100000, help="random records in a set")
    ap.add_argument("--acc-w", default="48,61,80", help="values of SA_ACC_W")
    ap.add_argument("--only", default="", help="names of sets, separated by commas")
    a = ap.parse_args()
    os.makedirs(a.out, exist_ok=True)
    sets = [("hsplit", gen_hsplit), ("h2f", gen_h2f), ("wfmt", gen_wfmt)]
    for w in (int(x) for x in a.acc_w.split(",")):
        assert 48 <= w <= 80
        sets.append(("pe_w%d" % w, lambda r, n, w=w: gen_pe(r, n, w)))
        sets.append(("acc2f_w%d" % w, lambda r, n, w=w: gen_acc2f(r, n, w)))
    sets += [("f2h16", gen_f2h16),
             ("fadd", lambda r, n: gen_f2(r, n, "fadd", fadd, True)),
             ("fmul", lambda r, n: gen_f2(r, n, "fmul", fmul, False)),
             ("fdiv", lambda r, n: gen_f2(r, n, "fdiv", fdiv, False)),
             ("fsqrt", gen_fsqrt)]
    only = set(x for x in a.only.split(",") if x)
    for i, (name, gen) in enumerate(sets):
        if only and name not in only:
            continue
        rng = random.Random(a.seed * 1000 + i)
        v, nd = gen(rng, a.n)
        v.write(a.out, a.seed, nd)
        print("%-12s %8d records (%d directed), %d bits" % (name, len(v.rows), nd, v.width))


if __name__ == "__main__":
    main()

#!/usr/bin/python3
#
# Lumiere GPU
# Copyright (C) 2026 Awe Morris
#
# SPDX-License-Identifier: Zlib
#
"""
ttb_vec4.py: a model of ttb_divsqrt, of ttb_unit and of ttb_tile with the
edge unit, and test vectors for them.

The unit is modelled at its ports, one cycle of the array clock in which
the tile advances at a time (Unit.step).  The values that the unit shows
in a cycle (Unit.o) are registers: they were made at the end of the cycle
before.

Codes of the ops of the unit: 1 LIN, 2 GLU, 3 YAC, 4 RES, 5 RES2, 6 NSTAT,
7 NORMAP, 8 SCORE, 9 EXP, 10 CHK, 11 PV, 12 ROT, 13 ROUND, 14 LSTAT.
Flags: bit 0 F0, 1 F1, 2 F2, 3 F3.
"""
import argparse
import os
import random
import struct

from ttb_vec import Vec, f_unpack, f_round, fadd, fmul, fdiv, fsqrt, h2f, f2h16, acc2f, hsplit, QNAN, INF
from ttb_vec2 import (Tile, T_NOP, T_CLR, T_LOAD, T_CONST, CLR_ALL, CLR_SUMS, CLR_MARKS, blank, log2, bus_fields, bus_vals,
                      bus_tok, word_fields, word_vals)

U_LIN, U_GLU, U_YAC, U_RES, U_RES2, U_NSTAT, U_NORMAP, U_SCORE, U_EXP, U_CHK, U_PV, U_ROT, U_ROUND, U_LSTAT = range(1, 15)
F0, F1, F2, F3 = 1, 2, 4, 8
ST_SAT, ST_NAN, ST_ZSUM = 1, 2, 4

ONE, NINF32, NINF16 = 0x3F800000, 0xFF800000, 0xFC00
REGS = ('SA', 'SB', 'mu', 'cf', 'mx', 'sp', 'M', 'Sg', 'a', 'b')
T2I = [round(2.0 ** (-i / 32.0) * 65536) for i in range(33)]
E2 = [f_round(0, T2I[i], -16) for i in range(33)]
D2 = [f_round(1, T2I[i] - T2I[i + 1], -16) for i in range(32)]
WIDE = (U_YAC, U_RES2, U_PV)                        # the read A is a plane of binary32 (two words)


def isnan(u):
    return (u & 0x7F800000) == 0x7F800000 and (u & 0x7FFFFF) != 0


def i2f(n):
    return 0 if n == 0 else f_round(int(n < 0), abs(n), 0)


def ffloor(u):
    """the integer part of a binary32 that is not negative"""
    e = (u >> 23) & 255
    if e < 127:
        return 0
    m, sh = (u & 0x7FFFFF) | 0x800000, e - 150
    return m << sh if sh >= 0 else m >> -sh


def fscale(u, k):
    """u * 2^k: k is added to the exponent field"""
    s, e, f = f_unpack(u)
    if e == 0:
        return s << 31
    if e == 255:
        return u
    e += k
    return s << 31 | INF if e >= 255 else (s << 31 if e <= 0 else s << 31 | e << 23 | f)


def fval(u):
    """a key that orders binary32 values that are not NaN (-0 and +0 are equal)"""
    return -(u & 0x7FFFFFFF) if u >> 31 else u


def hval(h):
    return -(h & 0x7FFF) if h >> 15 else h


def pow2neg(t, lim=0x42200000):
    """2^-t (lim: 40.0; another value in a wrong unit)"""
    if isnan(t):
        return QNAN
    if not t >> 31 and t >= lim:
        return 0
    if t >> 31 or (t >> 23) & 255 == 0:
        t = 0
    k = ffloor(t)
    fx = fmul(fadd(t, i2f(k), 1), 0x42000000)
    i = min(ffloor(fx), 31)
    return fscale(fadd(E2[i], fmul(D2[i], fadd(fx, i2f(i), 1))), -k)


def ftab(ft, y, lo, kraw, mut=None):
    """the table of the function: T[i] + D[i] * g"""
    if isnan(y):
        return QNAN
    u = fadd(y, lo, 1)
    if isnan(u) and mut != 'tab_nan_512':
        return QNAN
    t = fscale(u, (kraw & 0xFF) - (256 if kraw & 0x80 else 0))
    if t >> 31 or (t >> 23) & 255 == 0:
        t = 0
    elif t >= 0x44000000:
        t = 0x44000000
    i = min(ffloor(t), 511)
    t0, t1 = ft[i] & 0x1FFFF, ft[i + 1] & 0x1FFFF
    d = 0 if t1 == t0 else f_round(int(t1 < t0), abs(t1 - t0), -16)
    return fadd(f_round(0, t0, -16) if t0 else 0, fmul(d, fadd(t, i2f(i), 1)))


def fround(z, away, lo, hi):
    """ROUND: clamp(rint(z), lo, hi) as a binary32; z is not NaN"""
    s, e, fr = f_unpack(z)
    m, x = (fr | 0x800000, e - 150) if e else (0, 0)
    if e == 255:
        n = 1 << 20
    elif x >= 0:
        n = m << x
    else:
        n, rem, half = (m >> -x, m & ((1 << -x) - 1), 1 << (-x - 1)) if -x < 64 else (0, 0, 1)
        n += int(rem > half or (rem == half and (away or n & 1)))
    lo, hi = (ffloor(q & 0x7FFFFFFF) * (-1 if q >> 31 else 1) for q in (lo, hi))
    return i2f(max(lo, min(hi, -n if s else n)))


def divsqrt(mode, f1, a, b, c, d, e, mut=None):
    """ttb_divsqrt.  mode 0 (NSTAT): a = SA, b = SB, c = d, d = eps, e = mu -> (mu', coefficient, 0).
    mode 1 (the last CHK): a = sum, b = a, c = b -> (a', b', the sum is zero)."""
    if mode == 0:
        dm, var = fdiv(a, c), fdiv(b, c)
        if f1:
            var = fadd(var, fmul(dm, dm), 1)
        if var >> 31 and not isnan(var) and mut != 'var_neg_kept':
            var = 0
        return (fadd(e, dm) if f1 else 0), fdiv(ONE, fsqrt(fadd(var, d))), 0
    if (a >> 23) & 255 == 0:                        # the sum is zero (an exponent field of 0)
        return 0, 0, 1
    r = fdiv(ONE, a)
    return fmul(b, r), fmul(c, r), 0


def sx18(v):
    return v - (1 << 18) if v >> 17 else v


class Unit:
    """ttb_unit at its ports"""

    EMPTY = dict(r2=None, w1=None, w2=None, e1=None, e2=None, stat=0)

    def __init__(self, C, NT, NGRP, NCONST, W, LD, LDIV, tile_id, mut=None):
        self.C, self.NT, self.NGRP, self.NCONST, self.W, self.LD, self.LDIV = C, NT, NGRP, NCONST, W, LD, LDIV
        self.id = tile_id
        self.mut = mut
        self.ntok = 0
        self.reg = [[dict.fromkeys(REGS, 0) for _ in range(C)] for _ in range(NGRP)]
        self.cv = [0] * NCONST
        self.ft = [0] * 513
        self.t = 0
        self.div_until = -1
        self.reset()

    def reset(self):
        """the valid marks and the states; the row registers and the tables stay"""
        m = self.mut if hasattr(self, 'fr') else None       # (a wrong unit keeps one thing over a reset in the middle)
        if m != 'rst_keeps_frames':
            self.fr, self.outq = {}, {}
            self.o = dict(self.EMPTY)
        if m != 'rst_keeps_eff':
            self.eff = {}
        if m != 'rst_keeps_rot':
            self.rot = None                         # the first frame of a pair of ROT, taken with the token before
        if m != 'rst_keeps_ls':
            self.ls = None                          # a word of LSTAT on its way: (token, frame)
            self.ls_until = -1
        if m != 'rst_keeps_div':
            self.div_until = -1
        if m != 'rst_keeps_sweep':
            self.sw = None
        self.plim = {'pow_32': 0x42000000, 'pow_126': 0x42FC0000}.get(self.mut, 0x42200000)

    # ---- the checks of the state of the unit for the token of this cycle (f: its frame for this tile, or None)
    def bad(self, f):
        t = self.t
        if self.rot is not None:
            g = self.rot
            if f is None or f['op'] != U_ROT or not f['fl'] & F3 or f['idx'] != g['idx'] or f['grp'] != g['grp']:
                return 1
        elif f is not None and f['op'] == U_ROT and f['fl'] & F3 and self.mut != 'rot_second_alone':
            return 1
        if f is None:
            return 0
        if t < self.ls_until and self.mut != 'lstat_not_busy':
            return 1
        if f['op'] in (U_NSTAT, U_CHK) and t < self.div_until:
            if not (self.mut == 'chk_short_free' and f['op'] == U_CHK and not f['fl'] & F1):
                return 1
        return 0

    def _out(self, t):
        return self.outq.setdefault(t, dict(self.EMPTY))

    def step(self, f, ux, q, cw=None, kill=0, clr_all=0, word=None):
        """The edge at the end of a cycle in which the tile advances.
        f: the frame that the tile takes with this token (None: no frame, a bad token, a frame of another tile).
        ux = (sum, E): the value of the drain seen in this cycle.  q[macro][slot]: the exit registers at this edge.
        cw = (table, address, value): a write of a constant.  kill: CLR (all, sums).  word: the C values of LOAD."""
        t, C, LD = self.t, self.C, self.LD
        self.t += 1
        if kill:
            self.fr, self.outq = {}, {}
            if self.mut != 'kill_keeps_effects':
                self.eff = {}
            if self.mut == 'kill_frees_div':
                self.div_until = -1
            self.rot = self.ls = None
            if self.mut != 'kill_keeps_ls':
                self.ls_until = -1
            self.o = dict(self.EMPTY)
            if clr_all:
                self.sw = 0
                return
        else:
            # ---- the values that come back from the memory and from the drain
            g = self.fr.get(t - 1)
            if g:
                for nm in ('ra', 'rb'):
                    if g[nm]:
                        g[nm + '0'] = q[g[nm][0]][g[nm][1]]
            g = self.fr.get(t - 2)
            if g and g['wide']:
                g['ra1'] = q[g['ra'][0]][g['ra'][1]]
            g = self.fr.get(t - 3)
            if g and g['ud']:
                g['v'] = acc2f(ux[0], sx18(ux[1]), self.W)
            # ---- the frame of this token: the row registers and the constants of this cycle
            if f is not None:
                self._take(t, f, word, cw)
            elif self.rot is not None:
                self.fr.pop(self.rot['u'], None)    # the pair is not completed
                self.rot = None
            if self.ls is not None:                 # the row i of a word of LSTAT is a frame of the token u + i
                u, g = self.ls
                i = t - u
                tok = g['grp'] * self.NT * C + self.id * C + i
                if tok < (g['ntok'] if self.mut == 'lstat_ntok_u' else self.ntok) or self.mut == 'lstat_no_live':
                    Ri = self.reg[g['grp']][i]
                    mu = self.reg[g['grp']][0 if self.mut == 'lstat_mu_row0' else i]['mu']
                    uu = fadd(h2f(g['words'][i]), mu, 1) if g['fl'] & F1 else h2f(g['words'][i])
                    self.eff.setdefault(t + LD, []).append(lambda Ri=Ri, uu=uu, fi=g['fl'] & F2: self._stats(Ri, uu, fi))
                if i == C - 1:
                    self.ls = None
        # ---- the sweep of CLR (all): one word of every table with every token
        if self.sw is not None:
            if self.sw < self.NGRP:
                self.reg[self.sw] = [dict.fromkeys(REGS, 0) for _ in range(C)]
            if self.sw < self.NCONST:
                self.cv[self.sw] = 0
            if self.sw < 513:
                self.ft[self.sw] = 0
            self.sw += 1
            if self.sw >= max(self.NGRP, self.NCONST, 513) - (1 if self.mut == 'sweep_short' else 0):
                self.sw = None
        if kill and self.mut != 'kill_keeps_effects':
            return
        # ---- the row registers that change at this edge
        for fn in self.eff.pop(t, ()):
            fn()
        # ---- the frame that writes with the next token
        g = self.fr.pop(t + 1 - LD, None)
        if g:
            self._compute(g)
        if cw is not None:
            tab, a, d = cw
            if self.mut == 'const_wrap':
                a = (a - 512 if a >= 513 else a) if tab else a % self.NCONST
            if a < (513 if tab else self.NCONST):
                (self.ft if tab else self.cv)[a] = d & 0xFFFFFFFF
        self.o = self.outq.pop(t + 1, None) or dict(self.EMPTY)

    @staticmethod
    def _stats(R, uu, first):
        if first:
            R['SA'] = R['SB'] = 0
        R['SA'], R['SB'] = fadd(R['SA'], uu), fadd(R['SB'], fmul(uu, uu))

    def _take(self, t, f, word, cw=None):
        C, op = self.C, f['op']
        if op == U_LSTAT:
            self.ls = (t, dict(f, words=list(word), ntok=self.ntok))
            self.ls_until = t + C
            return
        r = f['idx'] % C
        if self.mut == 'const_new_value' and cw is not None and cw[0] == 0 and cw[1] < self.NCONST:
            self.cv[cw[1]] = cw[2]
        g = dict(f, u=t, r=r, reg=dict(self.reg[f['grp']][r]), cval=[self.cv[c] for c in f['c']],
                 tok=f['grp'] * self.NT * C + self.id * C + r, wide=op in WIDE and bool(f['ra']), ntok=self.ntok)
        g['live'] = g['tok'] < self.ntok or self.mut == 'no_live'
        self.fr[t] = g
        if op == U_NSTAT or op == U_CHK:
            if (op == U_NSTAT or f['fl'] & F1) and not (self.mut == 'dead_no_div' and not g['live']):
                self.div_until = t + self.LDIV
        if g['wide']:
            m, s, a = f['ra']
            self._out(t + 1)['r2'] = (m, s, a + 1)
        if op == U_ROT:
            if f['fl'] & F3:
                g['first'], self.rot = self.rot, None
            else:
                self.rot = g
        return

    def _compute(self, f):
        C, LD, LDIV = self.C, self.LD, self.LDIV
        u, op, fl, r, live, reg, c = f['u'], f['op'], f['fl'], f['r'], f['live'], f['reg'], f['cval']
        R = self.reg[f['grp']][r]

        def later(when, fn):
            if live:
                self.eff.setdefault(when, []).append(fn)

        def rd16(g, nm):
            return (g.get(nm + '0', 0) >> (16 * r)) & 0xFFFF

        def rd32(g, nm):
            return rd16(g, nm) | ((g.get(nm + '1', 0) >> (16 * r)) & 0xFFFF) << 16

        def to16(v, when, ninf=0):
            h, sat, nan = f2h16(v, ninf)
            if live and (sat or nan):
                self._out(when)['stat'] |= sat * ST_SAT | nan * ST_NAN
            return h

        def wr16(g, h, when, port='w1', eport='e1'):
            if g['w'] and live:
                m, s, a = g['w']
                self._out(when)[port] = (m, s, a, r, h)
            elif not g['w'] and self.mut == 'w0_no_update':
                return
            ev, n, clr = g['en']
            if ev and (clr or live) and not (self.mut == 'dead_no_clr' and not live):
                self._out(when)[eport] = (n, r, clr, int(live), hsplit(h)[2])

        def wr32(v):
            if f['w'] and live:
                m, s, a = f['w']
                self._out(u + LD)['w1'] = (m, s, a, r, v & 0xFFFF)
                self._out(u + LD + 1)['w2'] = (m, s, a + 1, r, v >> 16)
            if self.mut == 'yac_ev' and f['en'][0]:
                self._out(u + LD)['e1'] = (f['en'][1], r, f['en'][2], int(live), 0)

        if f['ud']:
            v = f.get('v', 0)
        mut = self.mut
        if op in (0, 15) and mut == 'op0_lin':
            op, v = U_LIN, 0
        if op == U_LIN:
            y = fadd(fmul(v, c[0]), c[1])
            if fl & F0:
                y = fmul(y, ftab(self.ft, y, c[2], c[3], self.mut))
            wr16(f, to16(y, u + LD), u + LD)
        elif op == U_GLU:
            if mut == 'ord_glu':
                wr16(f, to16(fmul(v, fmul(c[0], h2f(rd16(f, 'ra')))), u + LD), u + LD)
            else:
                wr16(f, to16(fmul(fmul(v, c[0]), h2f(rd16(f, 'ra'))), u + LD), u + LD)
        elif op == U_YAC:
            acc = 0 if fl & F0 and self.mut != 'yac_first_reads' else rd32(f, 'ra')
            wr32(fadd(fadd(fmul(v, c[0]), acc), c[1]) if mut == 'ord_yac' else fadd(fadd(fmul(v, c[0]), c[1]), acc))
        elif op in (U_RES, U_RES2):
            if op == U_RES:
                x = h2f(rd16(f, 'ra'))
                y = fadd(fadd(fmul(v, c[0]), x), c[1]) if mut == 'ord_res' else fadd(fadd(fmul(v, c[0]), c[1]), x)
            elif mut == 'ord_res2':
                y = fadd(fadd(fmul(v, c[0]), h2f(rd16(f, 'rb'))), rd32(f, 'ra'))
            else:
                y = fadd(fadd(fmul(v, c[0]), rd32(f, 'ra')), h2f(rd16(f, 'rb')))
            h = to16(y, u + LD)
            wr16(f, h, u + LD)
            if fl & F0:
                hh = y if self.mut == 'stats_pre16' else h2f(h)
                uu = fadd(hh, reg['mu'], 1) if fl & F1 else hh
                later(u + LD, lambda: self._stats(R, uu, fl & F2))
        elif op == U_NSTAT:
            mu2, cfv, _ = divsqrt(0, int(bool(fl & F1)), reg['SA'], reg['SB'], c[0], c[1], reg['mu'], self.mut)
            later(u + LDIV, lambda: R.update(mu=mu2, cf=cfv))
        elif op == U_NORMAP:
            if mut == 'ord_normap':
                y = fadd(fmul(fmul(fadd(h2f(rd16(f, 'ra')), reg['mu'], 1), reg['cf']), c[0]), c[1])
            else:
                y = fadd(fmul(fadd(h2f(rd16(f, 'ra')), reg['mu'], 1), fmul(reg['cf'], c[0])), c[1])
            wr16(f, to16(y, u + LD), u + LD)
        elif op == U_SCORE:
            s = fmul(v, c[0])
            m16 = rd16(f, 'rb') if fl & F0 else None
            if m16 is not None:
                s = fadd(s, h2f(m16))
            nt = self.ntok if mut == 'score_ntok_late' else f['ntok']
            if f['key'] >= (nt & 0xFFFF if mut == 'ntok16' else nt) or (fl & F1 and f['key'] > f['tok']) or m16 == NINF16:
                h = NINF16
            elif mut == 'score_inf' and s & 0x7FFFFFFF == INF:
                h = 0xFC00 if s >> 31 else 0x7C00
            else:
                h = to16(s, u + LD)
            wr16(f, h, u + LD)

            def fx():
                if fl & F2:
                    R['mx'] = NINF16
                if hval(h) > hval(R['mx']):
                    R['mx'] = h
            later(u + LD, fx)
        elif op == U_EXP:
            s16 = rd16(f, 'ra')
            p32 = pow2neg(fadd(h2f(reg['mx']), h2f(s16), 1), self.plim)
            h = 0 if s16 == NINF16 else to16(p32, u + LD)
            wr16(f, h, u + LD)

            def fx():
                if fl & F2:
                    R['sp'] = 0
                R['sp'] = fadd(R['sp'], p32 if self.mut == 'exp_sum_pre16' and s16 != NINF16 else h2f(h))
            later(u + LD, fx)
        elif op == U_CHK:
            mc, sc, M, Sg = h2f(reg['mx']), reg['sp'], reg['M'], reg['Sg']
            cd = mc == NINF32
            if fl & F0:
                M2, a, b, S2 = mc, 0, 0 if cd else ONE, sc
            else:
                md = M == NINF32
                M2 = mc if fval(mc) > fval(M) else M
                a = 0 if md else pow2neg(fadd(M2, M, 1), self.plim)
                b = 0 if cd else pow2neg(fadd(M2, mc, 1), self.plim)
                S2 = fadd(fmul(Sg, a), fmul(sc, b))
            if fl & F1:
                a, b, z = divsqrt(1, 0, S2, a, b, 0, 0)
                if z and live:
                    self._out(u + LDIV)['stat'] |= ST_ZSUM
            if fl & F1 and mut == 'chk_last_keeps_M':
                later(u + LDIV, lambda: R.update(a=a, b=b))
            else:
                later(u + (LDIV if fl & F1 else LD), lambda: R.update(M=M2, a=a, b=b, Sg=S2))
        elif op == U_PV:
            y = fadd(fmul(v, reg['b']), fmul(0 if fl & F0 else rd32(f, 'ra'), reg['a']))
            if fl & F1:
                wr16(f, to16(y, u + LD), u + LD)
            else:
                wr32(y)
        elif op == U_ROT and fl & F3:
            g = f.get('first')                      # the two frames: g (token u - 1) and f (token u)
            if g is None:
                return
            q0, cc, q1, ss = (h2f(rd16(x, nm)) for x, nm in ((g, 'ra'), (g, 'rb'), (f, 'ra'), (f, 'rb')))
            if mut == 'rot_ntok_first':
                live = g['live']
            f2, g2 = dict(f, live=live), dict(g)
            dl = -1 if self.mut == 'rot_early' else 0
            wr16(g2, to16(fadd(fmul(q0, cc), fmul(q1, ss), 1), u + LD), u + LD + dl, 'w2' if not dl else 'w1', 'e2' if not dl else 'e1')
            wr16(f2, to16(fadd(fmul(q0, ss), fmul(q1, cc)), u + LD + 1), u + LD + 1, 'w2', 'e2')
        elif op == U_ROUND:
            z = fadd(fmul(v, c[0]), c[1])
            wr16(f, to16(z if isnan(z) else fround(z, fl & F0 and self.mut != 'round_even_only', c[2], c[3]), u + LD), u + LD)


class TileU(Tile):
    """ttb_tile with the edge unit"""

    def __init__(self, cf, tile_id, mut=None):
        super().__init__(cf['C'], cf['FR'], cf['MACC'], cf['NMEM'], cf['AW'], cf['NEXP'], cf['W'], tile_id)
        self.cf = cf
        self.umut = mut
        self._phase = 'req'
        self._inchk = False
        self.unit = Unit(cf['C'], cf['NT'], cf['NGRP'], cf['NCONST'], cf['W'], cf['LD'], cf['LDIV'], tile_id, mut)
        self.stat = 0

    T = property(lambda self: self.unit.ntok, lambda self, v: setattr(self.unit, 'ntok', v))

    def reset(self):
        super().reset()
        self.unit.reset()
        if getattr(self, 'umut', None) != 'rst_keeps_stat' or not hasattr(self, 'stat'):
            self.stat = 0

    def _frame_of(self, R):
        """the frame of the unit that this tile takes with the token"""
        uo = R.get('uo')
        if not uo:
            return None
        if uo['op'] == U_LSTAT and not (R['op'] == T_LOAD and (R['tile'] == self.id or self.umut == 'lstat_any_tile')):
            return None
        return uo

    @staticmethod
    def _kill(R):
        return R['op'] == T_CLR and R['x'] in (CLR_ALL, CLR_SUMS)

    def _requests(self, R):
        rq = super()._requests(R)
        if self.umut == 'bad_starts_writes' and self._phase == 'req':
            self._phase = 'chk'
            rb = self._really_bad(R)
            self._phase = 'req'
            if rb:
                rq = []
        else:
            rb = 0
        if self._kill(R) and self.umut != 'kill_starts_writes':
            return rq
        uo = self._frame_of(R)
        if uo and (uo['op'] != U_LSTAT or self.umut == 'lstat_reads') and not rb:
            for nm in ('ra', 'rb'):
                if uo[nm] and not (nm == 'rb' and self._inchk and self.umut == 'rb_not_checked'):
                    rq.append((uo[nm][0], uo[nm][1], 0, uo[nm][2], 0))
        o = self.unit.o
        if o['r2']:
            m, s, a = o['r2']
            rq.append((m, s, 0, a, 0))
        for w in (o['w1'], None if self._inchk and self.umut == 'w2_not_checked' else o['w2']):
            if w:
                m, s, a, row, d = w
                rq.append((m, s, 1, a, (d << (16 * row), 0xFFFF << (16 * row))))
        return rq

    def _bad(self, R):
        if self.umut == 'bad_starts_writes' and self._phase == 'req':
            return 0                                # wrong: the writes of the unit start with a bad token, too
        return self._really_bad(R)

    def _really_bad(self, R):
        self._inchk = True
        b = super()._bad(R)
        self._inchk = False
        if b:
            return 1
        if self._kill(R) and self.umut != 'kill_checks_unit':
            return 0
        uo = self._frame_of(R)
        if uo:
            for nm in ('ra', 'rb', 'w'):
                if uo[nm] and (uo[nm][0] >= self.NMEM or uo[nm][1] >= self.MACC) and self.umut != 'w_slot_late':
                    return 1
            if (uo['en'][0] or self.umut == 'en_without_ev') and uo['en'][1] >= self.NEXP:
                return 1
        o = self.unit.o
        nupd = int(R['op'] == T_LOAD and R['tile'] == self.id and bool(R['exp'][0]) and self.umut != 'load_not_counted') \
            + bool(o['e1']) + bool(o['e2'])
        if nupd > 1 and self.umut != 'two_table_updates':
            return 1
        return self.unit.bad(uo)

    def _sample(self, m, sl, we, a, data):
        if we and isinstance(data, tuple):
            self.mem[m][a] = (self.mem[m].get(a, 0) & ~data[1]) | (data[0] & data[1])
        else:
            super()._sample(m, sl, we, a, data)

    def edge(self, beat, up_bus, dn_i, up_i, err_i=0, stat_i=0):
        st = self.stat
        self._phase = 'req'
        super().edge(beat, up_bus, dn_i, up_i, err_i, stat_i)
        if beat == self.FR - 1:
            self.stat_up = stat_i | st

    def _advance(self, R):
        C, mut = self.C, self.umut
        self._phase = 'adv'
        bad = self._bad(R)
        kill = self._kill(R) and not bad
        uo = None if (bad and mut != 'frame_on_bad') or kill else self._frame_of(R)
        if bad and uo and any(uo[nm] and (uo[nm][0] >= self.NMEM or uo[nm][1] >= self.MACC) for nm in ('ra', 'rb', 'w')):
            uo = None                               # (the wrong tile: only frames that it can carry out)
        o, ux, unit = self.unit.o, self.ux, self.unit

        def table():
            for e in (o['e1'], o['e2']):
                if e:
                    n, row, clr, live, ex = e
                    if n >= self.NEXP:
                        continue                    # (a wrong tile only)
                    if clr:
                        self.exp[n][row] = 1
                    if live:
                        self.exp[n][row] = max(self.exp[n][row], ex)

        upd = (not kill or mut == 'kill_updates_table') and (not bad or mut == 'bad_updates_table')
        if upd and mut == 'table_before_read':
            table()
        super()._advance(R)
        if mut == 'ux_new':
            ux = self.ux
        if upd and mut != 'table_before_read':     # after the reads of this token: they see the value of the cycle
            table()
        if R['op'] == T_CLR and not bad and mut == 'pulse_wins':
            self.stat = 0
        if not kill and not (bad and mut == 'no_stat_on_bad'):
            self.stat |= o['stat']
        if R['op'] == T_CLR and (not bad or mut == 'bad_clr_clears_stat') and mut != 'pulse_wins' \
                and not (mut == 'clr_all_keeps_stat' and R['x'] == CLR_ALL) and not (mut == 'clr_sums_keeps_stat' and R['x'] == CLR_SUMS):
            self.stat = 0
        cw = None
        if (not bad or mut == 'const_on_bad') and R['op'] == T_CONST:
            cw = (R['x'], R['col'][2] & (0x1FF if mut == 'const_9bit' else 0x3FF), (R['col'][0] | R['col'][1] << 19) & 0xFFFFFFFF)
        word = [R['col'][i] & 0xFFFF for i in range(C)] if uo and uo['op'] == U_LSTAT else None
        unit.step(uo, ux[1:], self.q, cw, kill, int(kill and R['x'] == CLR_ALL), word)


# ------------------------------------------------------------------ values for the vectors

def f32(x):
    return struct.unpack('<I', struct.pack('<f', x))[0]


SPECIAL = (0, 0x80000000, INF, 0x80000000 | INF, QNAN, 0x477FE000, 0x477FE001, 0xC77FE001, 0x00800000, 0x007FFFFF,
           0x3F800000, 0xBF800000, 0x42200000, 0x421FFFFF, 0x44000000, 0x43FFFFFF, 0x33000000, 0x7F7FFFFF)


def rnd32(rng):
    k = rng.random()
    if k < 0.12:
        return rng.choice(SPECIAL)
    if k < 0.25:
        return rng.getrandbits(32)
    return rng.getrandbits(1) << 31 | rng.randrange(112, 142) << 23 | rng.getrandbits(23)


def rnd16(rng):
    k = rng.random()
    if k < 0.1:
        return rng.choice((0, 0x8000, 0x7C00, 0xFC00, 0x7E00, 0x7BFF, 0xFBFF, 0x0001, 0x03FF, 0x0400, 0x3C00))
    if k < 0.2:
        return rng.getrandbits(16)
    return rng.getrandbits(1) << 15 | rng.randrange(8, 23) << 10 | rng.getrandbits(10)


def enc_v(u, W):
    """a sum and an E of the drain that the unit turns into the binary32 u (u is not NaN)"""
    s, e, f = f_unpack(u)
    mask = (1 << W) - 1
    if e == 0:
        return (-1 & mask, -200 & 0x3FFFF) if s else (0, 0)
    m, x = (1 << 23, 200) if e == 255 else (f | 0x800000, e - 150)
    return (-m if s else m) & mask, x & 0x3FFFF


# ------------------------------------------------------------------ ttb_divsqrt

DS_FIELDS = [("mode", 1), ("f1", 1), ("a", 32), ("b", 32), ("c", 32), ("d", 32), ("e", 32), ("r0", 32), ("r1", 32), ("z", 1)]


def gen_divsqrt(rng, n):
    v = Vec("divsqrt", DS_FIELDS, "mode 0: a = SA, b = SB, c = d, d = eps, e = mu -> r0 = mu, r1 = the coefficient.  "
            "mode 1: a = the sum, b = a, c = b -> r0 = a, r1 = b, z = the sum is zero")
    F = f32

    def add(mode, f1, a, b=0, c=0, d=0, e=0):
        v.add(mode, f1, a, b, c, d, e, *divsqrt(mode, f1, a, b, c, d, e))

    for f1 in (0, 1):
        for a, b, c, d, e in ((F(12.0), F(50.0), F(4.0), F(1e-5), F(0.25)), (F(3.0), F(2.9999998), F(3.0), F(1e-6), 0),
                              (F(3.0), F(3.0), F(3.0), 0, F(-1.5)), (0, 0, F(8.0), 0, 0), (0, 0x80000000, F(8.0), 0, 0),
                              (0, 0, F(8.0), F(1e-12), F(7.0)), (F(1.0), F(1.0), 0, F(1e-5), 0), (0, 0, 0, F(1e-5), 0),
                              (QNAN, F(1.0), F(4.0), F(1e-5), 0), (F(1.0), QNAN, F(4.0), F(1e-5), 0),
                              (INF, F(1.0), F(4.0), F(1e-5), 0), (F(1.0), INF, F(4.0), F(1e-5), 0),
                              (F(1.0), F(1.0), INF, F(1e-5), F(2.0)), (F(1.0), F(1.0), F(4.0), F(-1.0), 0),
                              (F(1.0), F(1.0), F(4.0), QNAN, 0), (F(1.0), F(1.0), F(4.0), INF, 0),
                              (F(1.0), F(1.0), F(4.0), F(1e-5), QNAN), (F(1e20), F(1e38), F(2.0), F(1e-5), F(1e20)),
                              (F(1e-20), F(1e-38), F(2.0), 0, 0), (0x007FFFFF, 0x007FFFFF, F(1.0), 0x007FFFFF, 0x007FFFFF),
                              (F(-6.0), F(9.0), F(4.0), F(1e-5), F(1.5)), (F(6.0), F(9.0), F(-4.0), F(1e-5), 0)):
            add(0, f1, a, b, c, d, e)
    for a in (0, 0x80000000, 0x007FFFFF, 0x80000001, 0x00800000, F(1.0), F(3.0), F(1e-30), F(1e30), INF, 0x80000000 | INF, QNAN, F(-2.0)):
        for b, c in ((F(1.0), F(1.0)), (0, F(0.5)), (F(0.25), 0), (QNAN, F(1.0)), (F(1.0), INF)):
            add(1, 0, a, b, c)
    nd = len(v.rows)
    for _ in range(n):
        if rng.random() < 0.5:
            if rng.random() < 0.7:
                cnt = rng.choice((4, 8, 16, 64, 192, 384, 768, 1024, 3))
                add(0, rng.getrandbits(1), rnd32(rng), rnd32(rng) & 0x7FFFFFFF, i2f(cnt), f32(rng.choice((1e-5, 1e-6, 1e-12, 1e-3))), rnd32(rng))
            else:
                add(0, rng.getrandbits(1), *(rnd32(rng) for _ in range(5)))
        else:
            add(1, 0, rnd32(rng), rnd32(rng), rnd32(rng))
    return v, nd


# ------------------------------------------------------------------ ttb_unit at its ports

UD_OPS = (U_LIN, U_GLU, U_YAC, U_RES, U_RES2, U_SCORE, U_PV, U_ROUND)
READ_A = {U_GLU: 16, U_YAC: 32, U_RES: 16, U_RES2: 32, U_NORMAP: 16, U_EXP: 16, U_PV: 32, U_ROT: 16}
READ_B = (U_RES2, U_SCORE, U_ROT)
NO_WRITE = (U_NSTAT, U_CHK, U_LSTAT)
WRITE32 = (U_YAC, U_PV)
OP_NAMES = "1 LIN, 2 GLU, 3 YAC, 4 RES, 5 RES2, 6 NSTAT, 7 NORMAP, 8 SCORE, 9 EXP, 10 CHK, 11 PV, 12 ROT, 13 ROUND, 14 LSTAT"


def unit_fields(C, W, AW, EW, NMEM, MACC):
    acc = lambda p, a: [(p + "_v", 1), (p + "_m", 2), (p + "_s", 2)] + ([(p + "_a", AW)] if a else [])
    f = [("rst", 1), ("adv", 1), ("kill", 1), ("clr_all", 1), ("f_o", 1), ("f_v", 1), ("ud", 1), ("idx", 2 * log2(C)),
         ("op", 4), ("fl", 4), ("grp", 6)] + acc("ra", 1) + acc("rb", 0) + acc("w", 1)
    f += [("ev", 1), ("en", EW), ("eclr", 1), ("c0", 8), ("c1", 8), ("c2", 8), ("c3", 8), ("key", 16), ("word", C * 16),
          ("ux_s", W), ("ux_e", 18)]
    f += [("q_m%d_s%d" % (m, s), C * 16) for m in range(NMEM) for s in range(MACC)]
    f += [("cw_v", 1), ("cw_tab", 1), ("cw_a", 10), ("cw_d", 32), ("ntok", 32), ("bad", 1), ("r2_v", 1), ("r2_m", 2),
          ("r2_s", 2), ("r2_a", AW)]
    for p in ("w1", "w2"):
        f += [(p + "_v", 1), (p + "_m", 2), (p + "_s", 2), (p + "_a", AW), (p + "_row", log2(C)), (p + "_d", 16)]
    for p in ("e1", "e2"):
        f += [(p + "_v", 1), (p + "_n", EW), (p + "_row", log2(C)), (p + "_clr", 1), (p + "_max", 1), (p + "_e", 5)]
    return f + [("st", 3)]


def unit_out_vals(bad, o):
    v = [bad] + ([1] + list(o['r2']) if o['r2'] else [0, 0, 0, 0])
    for p in ('w1', 'w2'):
        v += [1] + list(o[p]) if o[p] else [0] * 6
    for p in ('e1', 'e2'):
        v += [1] + list(o[p]) if o[p] else [0] * 6
    return v + [o['stat']]


class UDrv:
    """builds a run of the unit: frames, values from the memory and from the drain, constants"""

    def __init__(self, rng, C, MACC, W=61, LD=16, LDIV=192, NT=3, tid=1, NGRP=4, NCONST=32, AW=6, NEXP=8, ntok=None, mut=None):
        self.rng, self.C, self.MACC, self.W, self.LD, self.LDIV, self.AW, self.NEXP = rng, C, MACC, W, LD, LDIV, AW, NEXP
        self.NT, self.tid, self.NGRP, self.NCONST = NT, tid, NGRP, NCONST
        self.NMEM = 3 if MACC == 1 else 2
        self.EW = log2(NEXP)
        self.combos = [(m, s) for m in range(self.NMEM) for s in range(MACC)]
        self.par = (C, NT, NGRP, NCONST, W, LD, LDIV, tid)
        self.ntok = (NGRP - 1) * NT * C + tid * C + C // 2 if ntok is None else ntok     # the last group: half of the rows
        self.it, self.qs, self.uxs = {}, {}, {}
        self.SWEEP = max(NGRP, NCONST, 513)
        self.n = 0
        self.fields = unit_fields(C, W, AW, self.EW, self.NMEM, MACC)

    def item(self, t):
        return self.it.setdefault(t, {})

    def const(self, a, d, tab=0, t=None):
        """a write of a constant with the token t (the next free token when t is None)"""
        if t is None:
            t, self.n = self.n, self.n + 1
        self.item(t)['cw'] = (tab, a, d & 0xFFFFFFFF)
        return t

    def frame(self, t, op, fl=0, row=0, grp=0, c=(0, 0, 0, 0), key=0, v=None, a=None, b=None, en=None, take=1, col=None, w=1):
        """a frame with the token t.  v: the binary32 that the drain gives; a, b: the values that the reads give"""
        rng, C = self.rng, self.C
        ud = int(op in UD_OPS)
        col = rng.randrange(C) if col is None else col
        f = dict(op=op, fl=fl, ud=ud, idx=col * C + row if ud else row, grp=grp, ra=None, rb=None, w=None,
                 en=en if en is not None else (0, 0, 0), c=tuple(c), key=key)
        if op in READ_A and (a is not None or not (op in WRITE32 and fl & F0)):
            m, s = self.combos[t % 2]
            f['ra'] = (m, s, rng.randrange((1 << self.AW) - 1))
            a = (rnd32(rng) if READ_A[op] == 32 else rnd16(rng)) if a is None else a
            self.qs[(t + 1, m, s, row)] = a & 0xFFFF
            if READ_A[op] == 32:
                self.qs[(t + 2, m, s, row)] = a >> 16
        if op in READ_B and (b is not None or not (op == U_SCORE and not fl & F0)):
            m, s = self.combos[2]
            f['rb'] = (m, s, rng.randrange(1 << self.AW))
            self.qs[(t + 1, m, s, row)] = rnd16(rng) if b is None else b
        if op not in NO_WRITE and w:
            m, s = rng.choice(self.combos)
            f['w'] = (m, s, rng.randrange((1 << self.AW) - 1))
            if en is None and not (op in WRITE32 and not (op == U_PV and fl & F1)):
                f['en'] = (rng.getrandbits(1), rng.randrange(self.NEXP), int(rng.random() < 0.2))
        if ud:
            v = rnd32(rng) if v is None else v
            self.uxs[t + 3] = enc_v(0 if isnan(v) else v, self.W)
        self.item(t).update(f=f, take=take)
        self.n = max(self.n, t + 1)
        return t

    def lstat(self, t, words, fl=F0, grp=0, take=1):
        f = dict(op=U_LSTAT, fl=fl, ud=0, idx=0, grp=grp, ra=None, rb=None, w=None, en=(0, 0, 0), c=(0, 0, 0, 0), key=0)
        self.item(t).update(f=f, take=take, word=list(words))
        self.n = max(self.n, t + 1)

    def kill(self, t=None, clr_all=0):
        if t is None:
            t, self.n = self.n, self.n + 1
        self.item(t).update(kill=1, clr_all=clr_all)
        self.n = max(self.n, t + 1)
        return t

    def gap(self, n):
        self.n += n
        return self.n

    def reset(self, t):
        """the reset just before the token t"""
        self.item(t)['rst'] = 1
        self.n = max(self.n, t)

    def run(self, v, bubble=0.0, reset=True, mut=None):
        """write the records of the tokens 0 .. n - 1 (and of the bubbles between them)"""
        rng, C = random.Random(self.rng.random()), self.C
        unit = Unit(*self.par, mut=mut)
        ntok = self.ntok
        nf = len(self.fields)
        if reset:
            v.add(*([1] + [0] * (nf - 1)))
        accv = lambda x, a: ([1, x[0], x[1]] + ([x[2]] if a else [])) if x else [0, 0, 0] + ([0] if a else [])
        added = {}                                  # (register, group, row): the token of the last frame that adds to it
        for t in range(self.n + self.LDIV + 4):
            if self.it.get(t, {}).get('rst'):
                v.add(*([1] + [0] * (nf - 1)))
                unit.reset()
            while rng.random() < bubble:
                q = [rng.getrandbits(C * 16) for _ in self.combos]
                v.add(*([0] * 30 + [rng.getrandbits(C * 16), rng.getrandbits(self.W), rng.getrandbits(18)] + q
                        + [0, 0, 0, 0, ntok] + unit_out_vals(unit.bad(None), unit.o)))
            it = self.it.get(t, {})
            f, kill, cw = it.get('f'), it.get('kill', 0), it.get('cw')
            ntok = unit.ntok = it.get('ntok', ntok)
            bad = unit.bad(f)
            take = int(f is not None and not bad and not kill and it.get('take', 1))
            if take:                                # additions to one register of one row are C tokens apart or more
                for reg, row, tt in acc_regs(f, t, C):
                    k = (reg, f['grp'], row)
                    assert k not in added or tt - added[k] >= C, (t, k, added[k])
                    added[k] = tt
            q = []
            for m, s in self.combos:
                word = rng.getrandbits(C * 16)
                for r in range(C):
                    if (t, m, s, r) in self.qs:
                        word = word & ~(0xFFFF << (16 * r)) | self.qs[(t, m, s, r)] << (16 * r)
                q.append(word)
            ux = self.uxs.get(t) or (rng.getrandbits(self.W), rng.getrandbits(18))
            word = it.get('word') or [rng.getrandbits(16) for _ in range(C)]
            g = f or dict(op=0, fl=0, ud=0, idx=0, grp=0, ra=None, rb=None, w=None, en=(0, 0, 0), c=(0, 0, 0, 0), key=0)
            v.add(*([0, 1, kill, it.get('clr_all', 0), int(f is not None), take, g['ud'], g['idx'], g['op'], g['fl'], g['grp']]
                    + accv(g['ra'], 1) + accv(g['rb'], 0) + accv(g['w'], 1) + list(g['en'][:2]) + [g['en'][2]] + list(g['c'])
                    + [g['key'], sum(x << (16 * i) for i, x in enumerate(word)), ux[0], ux[1]] + q
                    + ([1] + list(cw) if cw else [0, 0, 0, 0]) + [ntok] + unit_out_vals(bad, unit.o)))
            qm = [[0] * self.MACC for _ in range(self.NMEM)]
            for (m, s), x in zip(self.combos, q):
                qm[m][s] = x
            unit.step(f if take else None, ux, qm, cw, kill, it.get('clr_all', 0), word)
        return unit


def acc_regs(f, t, C):
    """the row registers that a frame adds to: (register, row, token)"""
    op = f['op']
    if op in (U_RES, U_RES2) and f['fl'] & F0:
        return [('S', f['idx'] % C, t)]
    if op == U_SCORE:
        return [('mx', f['idx'] % C, t)]
    if op == U_EXP:
        return [('sp', f['idx'] % C, t)]
    if op == U_LSTAT:
        return [('S', i, t + i) for i in range(C)]
    return []


CP = dict(one=0, zero=1, mone=2, half=3, two=4, nan=5, inf=6, eps=7, d3=8, c100=9, big=10, lo=11, k6=12, eighth=13,
          im2047=14, i2047=15, im3=16, i5=17, k127=18, km128=19, ninf=20, tiny=21, i0=22, d1=23, milli=24, e30=25, em30=26)
CPV = dict(one=f32(1.0), zero=0, mone=f32(-1.0), half=f32(0.5), two=f32(2.0), nan=QNAN, inf=INF, eps=f32(1e-5), d3=f32(3.0),
           c100=f32(100.0), big=f32(65504.0), lo=f32(-4.0), k6=6, eighth=f32(0.125), im2047=f32(-2047.0), i2047=f32(2047.0),
           im3=f32(-3.0), i5=f32(5.0), k127=127, km128=0x80, ninf=0x80000000 | INF, tiny=f32(1e-12), i0=0, d1=f32(1.0),
           milli=f32(0.001), e30=f32(1e30), em30=f32(1e-30))
INT_CONST = (14, 15, 16, 17, 22)                    # addresses that hold integers (lo and hi of ROUND)


def unit_setup(D):
    """CLR (all) and its sweep, then the constants and the table of the function; returns the table"""
    rng = D.rng
    D.kill(clr_all=1)
    D.gap(516)
    for nm, a in CP.items():
        D.const(a, CPV[nm])
    for a in range(len(CP), D.NCONST):
        D.const(a, rnd32(rng))
    T = [0] + sorted(rng.randrange(65537) for _ in range(511)) + [65536]
    T[5], T[6] = T[6], T[5]                         # one step down
    for j, x in enumerate(T):
        D.const(j, x | rng.getrandbits(15) << 17, tab=1)
    return T


def unit_directed(D):
    """the cases that the specification names; C is 4 or more"""
    C, LD, LDIV, F = D.C, D.LD, D.LDIV, f32
    c = lambda *names: tuple(CP[n] for n in names) + (0,) * (4 - len(names))
    unit_setup(D)
    D.gap(2)

    def nx(k=1):
        t = D.n
        D.n += k
        return t

    # ---- LIN: the plain case, the saturation, NaN, the zero with a sign, the table of the function
    for v, cc in ((F(2.0), c('half', 'one')), (F(40000.0), c('two', 'zero')), (F(-40000.0), c('two', 'zero')),
                  (F(32752.0), c('two', 'zero')), (F(1.0), c('nan', 'zero')), (F(1.0), c('one', 'nan')), (F(1.0), c('inf', 'ninf')),
                  (F(-1e-30), c('tiny', 'zero')), (0x80000000, c('one', 'zero')), (F(1.0), c('one', 'mone')), (F(3e-5), c('one', 'zero')),
                  (F(1.0), c('inf', 'zero')), (F(-1.0), c('inf', 'zero')), (F(6e-8), c('half', 'zero'))):
        D.frame(nx(), U_LIN, row=0, c=cc, v=v, en=(1, 1, 0))
    for y in (-4.0, -4.0 + 1 / 64, -4.0 + 1 / 128, -5.0, 3.984375, 3.99, 4.0, 4.5, 0.0, 1.0 / 3, -3.92, -3.91, 1e-30, 1e30):
        D.frame(nx(), U_LIN, fl=F0, row=1, c=c('one', 'zero', 'lo', 'k6'), v=F(y), en=(1, 2, int(y == -4.0)))
    for v, cc in ((F(1.0), c('inf', 'zero', 'lo', 'k6')), (F(-1.0), c('inf', 'zero', 'lo', 'k6')), (F(1.0), c('nan', 'zero', 'lo', 'k6')),
                  (F(1.0), c('inf', 'zero', 'inf', 'k6')), (F(1.0), c('one', 'zero', 'nan', 'k6')), (F(1.0), c('one', 'zero', 'ninf', 'k6')),
                  (F(-3.0), c('one', 'zero', 'lo', 'k127')), (F(-3.0), c('one', 'zero', 'lo', 'km128')), (F(1e30), c('one', 'zero', 'lo', 'km128')),
                  (F(-4.0), c('one', 'zero', 'lo', 'k127')), (F(2.0), c('one', 'zero', 'zero', 'k6')), (F(8.0), c('one', 'zero', 'zero', 'k6'))):
        D.frame(nx(), U_LIN, fl=F0, row=2, c=cc, v=v)
    # ---- ROUND: the halves in both directions, the ends, the special values
    for fl in (0, F0):
        for z in (0.5, 1.5, 2.5, -0.5, -1.5, -2.5, 0.49999997, -0.4, 2046.5, 2047.5, -2047.5, 3000.0, -3000.0, 1e30, 8388609.0, 0.0):
            D.frame(nx(), U_ROUND, fl=fl, row=3, c=c('one', 'zero', 'im2047', 'i2047'), v=F(z))
        for v, cc in ((F(1.0), c('nan', 'zero', 'im3', 'i5')), (F(1.0), c('inf', 'zero', 'im3', 'i5')), (F(-1.0), c('inf', 'zero', 'im3', 'i5')),
                      (0x80000000, c('one', 'zero', 'im3', 'i5')), (F(7.0), c('one', 'zero', 'im3', 'i5')), (F(-7.0), c('one', 'zero', 'im3', 'i5')),
                      (F(1.0), c('one', 'zero', 'i5', 'im3')), (F(4.5), c('one', 'zero', 'i0', 'i5')), (F(1.0), c('one', 'half', 'im3', 'i5'))):
            D.frame(nx(), U_ROUND, fl=fl, row=0, c=cc, v=v)
    # ---- GLU, YAC (the first chunk and a later one), RES2
    for v, a in ((F(2.0), 0x4000), (F(2.0), 0x7C00), (0, 0x7C00), (F(300.0), 0x7BFF), (F(1.0), 0x7E00), (F(-1.0), 0x0001), (F(1.0), 0x8000)):
        D.frame(nx(), U_GLU, row=1, c=c('half'), v=v, a=a)
    for fl, v, a in ((F0, F(1.0), None), (F0, F(1.0), F(64.0)), (0, F(1.0), F(2.5)), (0, F(1e30), F(3e38)), (0, F(1.0), 0x80000000 | INF), (0, F(1.0), QNAN),
                     (0, F(-2.0), F(2.0)), (F0, F(1.0), None), (0, F(1.0), 0x007FFFFF), (0, F(1e-38), F(1e-38))):
        D.frame(nx(), U_YAC, fl=fl, row=2, c=c('one', 'zero'), v=v, a=a)
    for v, a, b in ((F(1.0), F(2.0), 0x4200), (F(1.0), F(70000.0), 0x3C00), (F(1.0), QNAN, 0x3C00), (F(1.0), F(-1.0), 0x0000),
                    (F(1.0), F(1.0), 0xFC00)):
        D.frame(nx(), U_RES2, row=3, c=c('one'), v=v, a=a, b=b, en=(1, 3, 0))
    # ---- the statistics: RES with the flags, NSTAT, NORMAP; then with the mean
    for rnd in range(3):
        g, r = rnd % D.NGRP, rnd % C
        fl1 = F0 | (F1 if rnd else 0)
        for i, (v, a) in enumerate(((F(1.0), 0x3C00), (F(2.0), 0x4000), (F(-3.0), 0x4200), (F(100000.0), 0x0000) if rnd == 2 else (F(0.5), 0x3800))):
            D.frame(nx(C), U_RES, fl=fl1 | (F2 if i == 0 else 0), row=r, grp=g, c=c('one', 'zero'), v=v, a=a, en=(1, 4, int(i == 0)))
        D.gap(LD)
        D.frame(nx(), U_NSTAT, fl=F1 if rnd else 0, row=r, grp=g, c=c('d3', 'eps'))
        D.gap(LDIV)
        for a in (0x3C00, 0x4000, 0xC200, 0x7C00, 0x0000):
            D.frame(nx(), U_NORMAP, row=r, grp=g, c=c('two', 'half'), a=a, en=(1, 5, 0))
        D.frame(nx(), U_NORMAP, row=(r + 1) % C, grp=g, c=c('two', 'half'), a=0x3C00)
    # a variance that comes out negative, a variance of zero with no epsilon
    for vals, cc in (((F(0.1), F(0.1), F(0.1)), c('d3', 'eps')), ((F(1.0), F(1.0), F(1.0)), c('d3', 'zero')), ((0, 0, 0), c('d3', 'zero'))):
        for i, v in enumerate(vals):
            D.frame(nx(C), U_RES, fl=F0 | (F2 if i == 0 else 0), row=1, grp=1, c=c('one', 'zero'), v=v, a=0)
        D.gap(LD)
        D.frame(nx(), U_NSTAT, fl=F1, row=1, grp=1, c=cc)
        D.gap(LDIV)
        D.frame(nx(), U_NORMAP, row=1, grp=1, c=c('one', 'zero'), a=0x4000)
    # ---- LSTAT: a word of LOAD, with and without the mean; the frame in the C tokens after it is refused
    for fl in (F0 | F2, F0 | F1, F0 | F1 | F2):
        D.lstat(nx(), [0x3C00, 0x4000, 0xC200, 0x7BFF][:C] + [0x3800] * (C - 4), fl=fl, grp=0)
        D.frame(nx(), U_NORMAP, row=0, c=c('one', 'zero'), a=0x3C00)                       # refused
        D.gap(C - 2)
        D.lstat(nx(), [0x3C00] * C, fl=F0, grp=0)
        D.lstat(D.n + C - 2, [0x4000] * C, fl=F0, grp=0)                                   # refused
        D.gap(C + LD)
        for r in range(C):
            D.frame(nx(), U_NSTAT, fl=F1, row=r, grp=0, c=c('d3', 'eps'), take=int(r == 0))  # the second is refused: busy
            D.gap(LDIV if r == 0 else 0)
        D.frame(nx(), U_NORMAP, row=0, c=c('one', 'zero'), a=0x3C00)
    D.gap(LDIV)
    for r, x in ((0, F(1.0)), (1, F(5.0))):
        D.frame(nx(), U_RES, fl=F0 | F2, row=r, grp=2, c=c('one', 'zero'), v=x, a=0)
    D.gap(LD)
    for r in (0, 1):
        D.frame(nx(), U_NSTAT, fl=F1, row=r, grp=2, c=c('d1', 'eps'))
        D.gap(LDIV)
    D.lstat(nx(), [0x4400] * C, fl=F0 | F1 | F2, grp=2)
    D.gap(C + LD)
    for r in (0, 1):
        D.frame(nx(), U_NSTAT, fl=0, row=r, grp=2, c=c('d1', 'eps'))
        D.gap(LDIV)
        D.frame(nx(), U_NORMAP, row=r, grp=2, c=c('one', 'zero'), a=0x4400)
    # ---- the attention: SCORE (the masks), EXP, CHK, PV; one chunk, then three chunks; a row with all keys masked
    def chunk(r, g, keys, first, last, mfl=0):
        for i, (v, key, m) in enumerate(keys):
            D.frame(nx(C), U_SCORE, fl=mfl | (F2 if i == 0 else 0) | (F0 if m is not None else 0), row=r, grp=g, c=c('half'),
                    key=key, v=v, b=m, en=(1, 6, int(i == 0)))
        D.gap(LD)
        for i, (v, key, m) in enumerate(keys):
            D.frame(nx(C), U_EXP, fl=F2 if i == 0 else 0, row=r, grp=g, a=None if v is None else f2h16(fmul(v, F(0.5)))[0])
        D.gap(LD)
        t = D.frame(nx(), U_CHK, fl=(F0 if first else 0) | (F1 if last else 0), row=r, grp=g)
        D.gap(LDIV if last else LD)
        for i in range(2):
            D.frame(nx(), U_PV, fl=(F0 if first else 0) | (F1 if last else 0), row=r, grp=g, v=F(1.0 + i), a=F(0.75))
        if last:                                    # the values of a and b in binary32
            D.frame(nx(), U_PV, fl=F0, row=r, grp=g, v=F(1.0), a=F(64.0))
            D.frame(nx(), U_PV, fl=0, row=r, grp=g, v=0, a=F(1.0))
        return t

    tk = lambda r, g: g * D.NT * C + D.tid * C + r
    chunk(0, 0, [(F(2.0), 0, None), (F(4.0), 1, None), (F(-6.0), 2, None), (F(200000.0), 3, None)], 1, 1)
    chunk(1, 0, [(F(2.0), 0, 0x3C00), (F(4.0), 1, 0xFC00), (F(1.0), 2, 0x7C00), (QNAN, 3, 0xFC00)], 1, 1)
    chunk(1, 0, [(F(3.0), 0, None), (F(-36.5), 1, None), (F(-37.3), 2, None), (F(-38.1), 3, None), (F(-0.7), 4, None)], 1, 1)
    D.frame(nx(C), U_SCORE, fl=F2, row=1, grp=0, c=c('half'), key=0, v=F(2.0), b=0xFC00)                 # the read is not used
    chunk(1, 0, [(F(2.0), tk(1, 0) - 1, None), (F(4.0), tk(1, 0), None), (F(9.0), tk(1, 0) + 1, None), (F(1.0), D.ntok, None)], 1, 1, F1)
    chunk(2, 0, [(F(2.0), D.ntok, None), (F(4.0), D.ntok + 1, None), (F(1.0), 0xFFFF, None)], 1, 1)      # all masked: the sum is zero
    chunk(2, 0, [(F(100.0), 0, None), (F(10.0), 1, None), (0x80000000, 2, None), (0, 3, None)], 1, 1)   # t of 40 and more
    for i, keys in enumerate(([(F(2.0), 0, None), (F(3.0), 1, None)], [(F(30.0), 2, None), (F(1.0), D.ntok, None)],
                              [(F(1.0), D.ntok, None)], [(F(-8.0), 3, None), (F(29.0), 4, None)])):
        chunk(3, 1, keys, i == 0, i == 3)
    chunk(0, 1, [(F(1.0), D.ntok, None)], 1, 0)
    chunk(0, 1, [(F(1.0), D.ntok, None)], 0, 1)                                                           # both chunks masked
    # a CHK that is not the last one while the divider runs is refused, too
    D.frame(nx(), U_CHK, fl=F0 | F1, row=0, grp=0)
    D.frame(nx(), U_CHK, fl=F0, row=1, grp=0)
    D.frame(D.n + LDIV - 3, U_NSTAT, row=1, grp=0, c=c('d3', 'eps'))
    D.frame(D.n, U_NSTAT, row=1, grp=0, c=c('d3', 'eps'))
    D.gap(LDIV)
    # ---- ROT: pairs; the first frame alone, the second alone, another row, another op after the first
    for q0, cc, q1, ss in ((0x3C00, 0x3800, 0x4000, 0x3A00), (0x7BFF, 0x3C00, 0x7BFF, 0x3C00), (0x7C00, 0x0000, 0x3C00, 0x3C00),
                           (0x8000, 0x3C00, 0x0000, 0x3C00), (0x3C00, 0x3C00, 0x3C00, 0xBC00)):
        t = nx(2)
        D.frame(t, U_ROT, row=1, a=q0, b=cc, en=(1, 7, 1))
        D.frame(t + 1, U_ROT, fl=F3, row=1, a=q1, b=ss, en=(1, 7, 0))
    D.gap(2)
    D.frame(nx(), U_ROT, row=2, a=0x3C00, b=0x3C00)
    D.gap(3)                                                                                              # the token after it has no frame
    D.frame(nx(), U_ROT, fl=F3, row=2, a=0x3C00, b=0x3C00)                                                # the second alone
    D.gap(2)
    t = nx(2)
    D.frame(t, U_ROT, row=2, a=0x3C00, b=0x3C00)
    D.frame(t + 1, U_ROT, fl=F3, row=3, a=0x3C00, b=0x3C00)                                               # another row
    D.gap(2)
    t = nx(2)
    D.frame(t, U_ROT, row=2, grp=0, a=0x3C00, b=0x3C00)
    D.frame(t + 1, U_ROT, fl=F3, row=2, grp=1, a=0x3C00, b=0x3C00)                                        # another group
    D.gap(2)
    t = nx(2)
    D.frame(t, U_ROT, row=2, a=0x3C00, b=0x3C00)
    D.frame(t + 1, U_NORMAP, row=2, c=c('one', 'zero'), a=0x3C00)                                         # another op
    D.gap(2)
    t = nx(3)
    D.frame(t, U_ROT, row=2, a=0x3C00, b=0x3C00)
    D.frame(t + 1, U_ROT, fl=F3, row=2, a=0x4000, b=0x3C00, take=0)                                       # the tile does not take it
    D.frame(t + 2, U_ROT, fl=F3, row=2, a=0x4000, b=0x3C00)
    D.gap(LD + 4)
    # ---- rows without a token: no write, no register, no status; the table is only cleared
    g, r = D.NGRP - 1, C - 1
    for op, kw in ((U_LIN, dict(c=c('big', 'big'), v=F(4.0))), (U_YAC, dict(fl=F0, c=c('one', 'zero'), v=F(1.0))),
                   (U_RES, dict(fl=F0 | F2, c=c('one', 'zero'), v=F(5.0), a=0x3C00)), (U_SCORE, dict(fl=F2, c=c('one'), v=F(1.0))),
                   (U_EXP, dict(fl=F2, a=0x3C00)), (U_ROUND, dict(c=c('nan', 'zero', 'im3', 'i5'), v=F(1.0)))):
        for clr in (0, 1):
            D.frame(nx(C), op, row=r, grp=g, en=(1, 2, clr), **{k: v for k, v in kw.items() if k != 'en'})
    t = nx(2)
    D.frame(t, U_ROT, row=r, grp=g, a=0x3C00, b=0x3C00, en=(1, 7, 1))
    D.frame(t + 1, U_ROT, fl=F3, row=r, grp=g, a=0x3C00, b=0x3C00, en=(1, 7, 0))
    D.lstat(nx(), [0x4400] * C, fl=F0 | F2, grp=g)
    D.gap(C + LD)
    D.frame(nx(), U_NSTAT, row=r, grp=g, c=c('d1', 'zero'))
    D.gap(LDIV)
    D.frame(nx(), U_CHK, fl=F0 | F1, row=r, grp=g)
    D.gap(LDIV)
    D.item(nx())['ntok'] = D.ntok + 1000            # another job: the row has a token now; its registers did not change
    D.frame(nx(), U_NSTAT, row=r, grp=g, c=c('d1', 'eps'))
    D.gap(LDIV)
    D.frame(nx(), U_NORMAP, row=r, grp=g, c=c('one', 'zero'), a=0x4400)
    D.frame(nx(), U_EXP, row=r, grp=g, a=0xC000)
    D.gap(LD)
    D.frame(nx(), U_CHK, fl=F0 | F1, row=r, grp=g)
    D.gap(LDIV)
    D.frame(nx(), U_PV, fl=F0, row=r, grp=g, v=F(1.0))
    D.item(nx())['ntok'] = D.ntok
    # ---- a constant is read with the value of the cycle of the frame; a write beyond the table is dropped
    t = nx(3)
    D.const(30, f32(3.0), t=t)
    D.frame(t + 1, U_LIN, row=0, c=(CP['one'], 30, 0, 0), v=F(1.0))
    D.const(30, f32(7.0), t=t + 1)
    D.frame(t + 2, U_LIN, row=0, c=(CP['one'], 30, 0, 0), v=F(1.0))
    D.const(D.NCONST, f32(9.0), t=nx())
    D.const(D.NCONST + 1, f32(9.0), t=nx())
    D.const(513, 0x1FFFF, tab=1, t=nx())
    D.const(600, 0x1FFFF, tab=1, t=nx())
    D.const(1023, 0x1FFFF, tab=1, t=nx())
    D.frame(nx(), U_LIN, fl=F0, row=0, c=c('one', 'zero', 'lo', 'k6'), v=F(4.0))
    for tt in (0.5, 1.5, 87.5, 88.5, 510.5, 511.5):                                                       # points inside the steps
        D.frame(nx(), U_LIN, fl=F0, row=0, c=c('one', 'zero', 'lo', 'k6'), v=F(-4.0 + tt / 64))
    D.gap(LD + 2)
    # ---- CLR (sums) with frames on their way; a division that it drops still keeps the divider busy
    for back in (1, 3, LD - 1, LD + 1, LD):
        t = nx(LD + 4)
        D.frame(t, U_YAC, fl=0, row=1, c=c('one', 'zero'), v=F(1.0), a=F(2.0))
        D.frame(t + 1, U_RES, fl=F0 | F2, row=2, c=c('one', 'zero'), v=F(1.0 + back), a=0x3C00, en=(1, 1, 1))
        D.kill(t + 1 + back)
    t = nx(4)
    D.frame(t, U_NSTAT, row=2, c=c('d3', 'eps'))
    D.kill(t + 2)
    D.frame(t + 3, U_NSTAT, row=2, c=c('d3', 'eps'))                                                      # refused: busy
    D.frame(t + LDIV, U_NSTAT, fl=F1, row=2, c=c('d3', 'eps'))
    D.frame(t + LDIV + 2, U_NORMAP, row=2, c=c('one', 'zero'), a=0x4000)                                 # the division that was dropped
    D.gap(LDIV)
    D.frame(nx(), U_NORMAP, row=2, c=c('one', 'zero'), a=0x4000)
    D.gap(LD + 2)
    t = nx(4)
    D.lstat(t, [0x3C00] * C, fl=F0 | F2)
    D.kill(t + 2)
    D.frame(t + 3, U_NORMAP, row=0, c=c('one', 'zero'), a=0x4000)                                         # the word is dropped: taken
    D.gap(LD + 4)
    t = nx(4)                                                                                             # the divider has started
    D.frame(t, U_NSTAT, row=2, c=c('d3', 'eps'))
    D.kill(t + LD + 3)
    D.frame(t + LD + 5, U_NSTAT, row=2, c=c('d3', 'eps'))                                                 # refused: busy
    D.frame(t + LDIV, U_NSTAT, fl=F1, row=2, c=c('d3', 'eps'))
    D.frame(t + LDIV + 2, U_NORMAP, row=2, c=c('one', 'zero'), a=0x4000)
    D.gap(LDIV)
    D.frame(nx(), U_NORMAP, row=2, c=c('one', 'zero'), a=0x4000)
    D.gap(LD + 2)
    t = nx(2)
    D.frame(t, U_ROT, row=1, a=0x3C00, b=0x3C00)
    D.kill(t + 1)
    D.frame(D.n, U_ROT, fl=F3, row=1, a=0x3C00, b=0x3C00)                                                 # the second alone
    D.gap(LD + 4)
    # ---- the order of the operations of a formula (every bracket is rounded once)
    D.frame(nx(), U_RES, row=0, c=c('one', 'milli'), v=F(60000.0), a=h16(-60000.0), en=(1, 1, 0))
    D.frame(nx(), U_RES2, row=1, c=c('one'), v=F(60000.0), a=F(0.001), b=h16(-60000.0), en=(1, 1, 0))
    D.frame(nx(), U_YAC, row=2, c=c('one', 'milli'), v=F(60000.0), a=F(-60000.0))
    D.frame(nx(), U_GLU, row=3, c=c('e30'), v=F(1e30), a=0x0000)
    D.frame(nx(), U_RES, fl=F0 | F2, row=2, grp=2, c=c('one', 'zero'), v=0, a=0)                         # the sums are 0
    D.gap(LD)
    D.frame(nx(), U_NSTAT, row=2, grp=2, c=c('d1', 'em30'))
    D.gap(LDIV)
    D.frame(nx(), U_NORMAP, row=2, grp=2, c=c('e30', 'half'), a=0x0000)
    # ---- SCORE: an infinite score that is not masked; a number of tokens of 65536 and more
    for cs in ('inf', 'ninf'):
        D.frame(nx(C), U_SCORE, fl=F2, row=3, grp=2, c=c(cs), key=0, v=F(1.0), en=(1, 6, 0))
    t = nx(C + 2)
    D.item(t)['ntok'] = 0x10005
    D.frame(t + 1, U_SCORE, fl=F2, row=0, grp=2, c=c('half'), key=7, v=F(2.0))
    D.item(t + 2)['ntok'] = D.ntok
    # ---- SCORE: the number of tokens is that of the token of the frame; it goes down to the key with the next token
    t = nx(LD + 3)
    D.frame(t, U_SCORE, fl=F2, row=0, grp=2, c=c('half'), key=7, v=F(2.0))
    D.item(t + 1)['ntok'] = 7
    D.item(t + LD + 2)['ntok'] = D.ntok
    # ---- a frame with no write; planes of binary32 with ev; the ops 0 and 15
    D.frame(nx(), U_LIN, row=0, c=c('big', 'big'), v=F(4.0), en=(1, 3, 1), w=0)
    D.frame(nx(), U_YAC, fl=F0, row=0, c=c('one', 'zero'), v=F(1.0), en=(1, 2, 1))
    D.frame(nx(), U_PV, fl=F0, row=0, v=F(1.0), en=(1, 2, 1))
    D.frame(nx(), 0, row=0, en=(1, 1, 1))
    D.frame(nx(), 15, row=0, en=(1, 1, 1))
    D.gap(LD + 2)
    # ---- the number of tokens changes between the two frames of ROT, and inside a word of LSTAT
    g = D.NGRP - 1
    for first, second in ((D.ntok, tk(0, g)), (tk(0, g), D.ntok)):
        t = nx(4)
        D.item(t)['ntok'] = first
        D.frame(t, U_ROT, row=0, grp=g, a=0x3C00, b=0x3C00, en=(1, 7, 1))
        D.item(t + 1)['ntok'] = second
        D.frame(t + 1, U_ROT, fl=F3, row=0, grp=g, a=0x4000, b=0x3C00, en=(1, 7, 0))
        D.item(t + 2)['ntok'] = D.ntok
    D.gap(LD)
    t = nx(C)
    D.lstat(t, [0x4000] * C, fl=F0 | F2, grp=g)
    D.item(t + 1)['ntok'] = tk(1, g)                # from the row 1 on, the rows have no token
    D.item(t + C)['ntok'] = D.ntok
    D.gap(LD + 1)
    for r in (0, 1):
        D.frame(nx(), U_NSTAT, row=r, grp=g, c=c('d1', 'eps'))
        D.gap(LDIV)
        D.frame(nx(), U_NORMAP, row=r, grp=g, c=c('one', 'zero'), a=0x4400)
    # ---- NSTAT of a row without a token keeps the divider busy as any other
    t = nx(5)
    D.frame(t, U_NSTAT, row=C - 1, grp=g, c=c('d1', 'eps'))
    D.frame(t + 3, U_NSTAT, row=0, grp=0, c=c('d1', 'eps'))                                               # refused
    D.gap(LDIV)
    # ---- CHK after the last chunk: the largest value and the sum of the last chunk are there
    chunk(3, 0, [(F(4.0), 0, None)], 1, 1)
    chunk(3, 0, [(F(6.0), 1, None), (F(2.0), 2, None)], 0, 1)
    # ---- 2^-t at 40 and next to it, in the two factors of CHK (PV shows them in binary32)
    for dlt in (40.0, 39.96875, 35.0, 40.03125):
        chunk(2, 1, [(F(0.0), 0, None)], 1, 0)
        chunk(2, 1, [(F(2 * dlt), 1, None)], 0, 0)
        D.frame(nx(), U_PV, fl=0, row=2, grp=1, v=0, a=F(2.0 ** 40))
        chunk(2, 1, [(F(0.0), 2, None)], 0, 0)
        D.frame(nx(), U_PV, fl=0, row=2, grp=1, v=F(2.0 ** 40), a=0)
    D.gap(LD + 2)
    # ---- the reset in the middle: frames, updates, the word of LSTAT, the first frame of ROT and the divider are dropped
    t = nx(LD + 6)
    D.frame(t, U_LIN, row=0, c=c('one', 'two'), v=F(1.0), en=(1, 1, 1))
    D.frame(t + 1, U_YAC, fl=F0, row=1, c=c('one', 'two'), v=F(1.0))
    D.reset(t + 4)
    D.frame(t + 4, U_LIN, row=2, c=c('one', 'half'), v=F(1.0))                                            # the frame right after it
    for back in (LD, LD + 1):                                                                             # just before the update, just after
        t = nx(LD + 4)
        D.frame(t, U_RES, fl=F0 | F2, row=1, grp=1, c=c('one', 'zero'), v=F(3.0 + back), a=0, en=(1, 4, 1))
        D.reset(t + back)
        D.frame(nx(), U_NSTAT, row=1, grp=1, c=c('d1', 'eps'))
        D.gap(LDIV)
        D.frame(nx(), U_NORMAP, row=1, grp=1, c=c('one', 'zero'), a=0x4000)
    t = nx(4)
    D.lstat(t, [0x4200] * C, fl=F0 | F2, grp=1)
    D.reset(t + 2)
    D.frame(t + 2, U_NORMAP, row=0, grp=1, c=c('one', 'zero'), a=0x4000)                                  # taken: the word is dropped
    D.gap(LD + 2)
    D.frame(nx(), U_NSTAT, row=0, grp=1, c=c('d1', 'eps'))
    D.gap(LDIV)
    D.frame(nx(), U_NORMAP, row=0, grp=1, c=c('one', 'zero'), a=0x4000)
    t = nx(4)
    D.frame(t, U_ROT, row=1, a=0x3C00, b=0x3C00)
    D.reset(t + 1)
    D.frame(t + 1, U_ROT, fl=F3, row=1, a=0x3C00, b=0x3C00)                                               # the second alone: refused
    D.gap(LD + 4)
    t = nx(8)
    D.frame(t, U_NSTAT, row=1, grp=1, c=c('d3', 'eps'))
    D.reset(t + 5)
    D.frame(t + 5, U_NSTAT, fl=F1, row=1, grp=1, c=c('d1', 'eps'))                                        # taken: the divider is free
    D.gap(LDIV)
    D.frame(nx(), U_NORMAP, row=1, grp=1, c=c('one', 'zero'), a=0x4000)
    D.gap(LD + 2)
    t = D.kill(clr_all=1)                                                                                 # the sweep stops: the words 0 to 8
    D.reset(t + 10)                                                                                       # are cleared, the others stay
    D.n = t + 10
    D.frame(nx(), U_LIN, row=0, c=(CP['c100'], CP['d3'], 0, 0), v=F(1.0))
    for nm in ('one', 'zero', 'mone', 'half', 'two', 'nan', 'inf', 'eps', 'd3'):
        D.const(CP[nm], CPV[nm])
    for tt in (8.5, 9.5):
        D.frame(nx(), U_LIN, fl=F0, row=0, c=c('one', 'zero', 'lo', 'k6'), v=F(-4.0 + tt / 64))
    D.gap(LD + 2)
    # ---- CLR (all): the sweep (no frame and no write of a constant until it is over), then the cleared words are read
    D.frame(nx(), U_RES, fl=F0 | F2, row=0, grp=1, c=c('one', 'zero'), v=F(2.0), a=0x3C00)
    D.gap(LD + 2)
    D.frame(nx(), U_NSTAT, fl=F1, row=0, grp=1, c=c('d1', 'eps'))
    D.gap(LDIV + 2)
    t = D.kill(clr_all=1)
    D.kill(t + 400, clr_all=1)                                                                            # the sweep starts again
    t = D.n = t + 400 + D.SWEEP + 1
    D.frame(nx(), U_NORMAP, row=0, grp=1, c=(CP['d3'], D.NCONST - 1, 0, 0), a=0x4000)                     # the registers and the constants are 0
    D.frame(nx(), U_LIN, row=0, c=(CP['d3'], CP['one'], 0, 0), v=F(1.0))
    for nm in ('one', 'lo', 'k6'):
        D.const(CP[nm], CPV[nm])
    D.frame(nx(), U_LIN, fl=F0, row=0, c=c('one', 'zero', 'lo', 'k6'), v=F(4.0))                         # the last word of the table
    D.frame(nx(), U_NORMAP, row=0, grp=D.NGRP - 1, c=c('one', 'zero'), a=0x4000)


def unit_random(D, n):
    """n tokens of frames that keep the rules, with some that do not"""
    rng, C, LD, LDIV = D.rng, D.C, D.LD, D.LDIV
    unit_setup(D)
    t = D.gap(2)
    end = t + n
    div_free = ls_free = tab_free = 0
    acc_free = {}                                   # (register, group, row): the first token that may add to it again
    ops = [U_LIN] * 4 + [U_GLU, U_YAC, U_YAC, U_RES, U_RES, U_RES2, U_NSTAT, U_NORMAP, U_NORMAP, U_SCORE, U_SCORE, U_EXP,
                         U_EXP, U_CHK, U_PV, U_PV, U_ROT, U_ROT, U_ROUND, U_LSTAT]
    while t < end:
        k = rng.random()
        if k < 0.25:
            t += rng.randrange(1, 4)
            continue
        if k < 0.33:
            a = rng.randrange(D.NCONST + 2)
            D.const(a, i2f(rng.randrange(-2047, 2048)) if a in INT_CONST else rnd32(rng), t=t)
            if rng.random() < 0.5:
                t += 1
                continue
        elif k < 0.345 and t >= tab_free:           # not while a frame that uses the table is on its way
            D.const(rng.randrange(520), rng.getrandbits(32), tab=1, t=t)
            tab_free = t + 1
        elif k < 0.36:
            ca = int(rng.random() < 0.15)
            D.kill(t, clr_all=ca)
            ls_free = 0
            t += 1 + ca * D.SWEEP                     # no frame and no write of a constant during the sweep
            continue
        op = rng.choice(ops)
        legal = rng.random() > 0.06
        row, grp = rng.randrange(C), rng.randrange(D.NGRP)
        fl = rng.getrandbits(3)
        if legal and t < ls_free:
            t = ls_free
        if op == U_LSTAT:
            if any(t + i < acc_free.get(('S', grp, i), 0) for i in range(C)):
                t += 1
                continue
            for i in range(C):
                acc_free[('S', grp, i)] = t + i + C
            D.lstat(t, [rnd16(rng) for _ in range(C)], fl=F0 | (fl & (F1 | F2)), grp=grp)
            ls_free = t + C
            t += 1 if not legal else C
            continue
        if op in (U_NSTAT, U_CHK):
            if legal and t < div_free:
                op = U_NORMAP
            elif op == U_NSTAT or fl & F1:
                div_free = max(div_free, t + LDIV) if t >= div_free else div_free
        cc = tuple(rng.randrange(D.NCONST) for _ in range(4))
        if op == U_ROUND:
            cc = cc[:2] + (rng.choice(INT_CONST), rng.choice(INT_CONST))
        if op == U_ROT:
            D.frame(t, op, fl=fl & 7, row=row, grp=grp, c=cc)
            if legal:
                D.frame(t + 1, op, fl=fl & 7 | F3, row=row, grp=grp, c=cc)
            elif rng.random() < 0.5:
                D.frame(t + 1, op, fl=fl & 7 | F3, row=(row + 1) % C, grp=grp, c=cc)
            t += 2
            continue
        if not legal and rng.random() < 0.3:
            op, fl = U_ROT, fl | F3
        regs = acc_regs(dict(op=op, fl=fl, idx=row, grp=grp), t, C)
        if any(t < acc_free.get((reg, grp, r), 0) for reg, r, _ in regs):
            op = U_LIN                              # too soon after an addition to the same register: another op
        else:
            for reg, r, _ in regs:
                acc_free[(reg, grp, r)] = t + C
        if op == U_LIN and fl & F0:
            if t < tab_free:
                fl &= ~F0                           # the table is written with this token
            else:
                tab_free = t + LD
        D.frame(t, op, fl=fl, row=row, grp=grp, c=cc, key=rng.randrange(D.ntok + 8), take=int(rng.random() > 0.02))
        t += 1
    D.n = t


UNIT_MUTANTS = ("rot_second_alone", "lstat_not_busy", "chk_short_free", "lstat_no_live", "lstat_mu_row0", "no_live",
                "tab_nan_512", "var_neg_kept", "yac_first_reads", "stats_pre16", "exp_sum_pre16", "round_even_only",
                "dead_no_clr", "kill_keeps_effects", "kill_frees_div", "const_new_value", "rot_early", "sweep_short",
                "rst_keeps_frames", "rst_keeps_eff", "rst_keeps_rot", "rst_keeps_ls", "rst_keeps_div", "rst_keeps_sweep",
                "kill_keeps_ls", "lstat_ntok_u", "const_wrap", "dead_no_div", "w0_no_update", "yac_ev", "op0_lin",
                "ord_glu", "ord_yac", "ord_res", "ord_res2", "ord_normap", "ntok16", "score_inf", "pow_32", "pow_126",
                "chk_last_keeps_M", "rot_ntok_first", "score_ntok_late")


def unit_name(C, MACC, LD, LDIV):
    return "unit_c%d_m%d" % (C, MACC) + ("" if (LD, LDIV) == (16, 192) else "_ld%d_%d" % (LD, LDIV))


def gen_unit(rng, C, MACC, n, LD=16, LDIV=192):
    """the fixed records, the same with bubbles, then random records"""
    D = UDrv(rng, C, MACC, LD=LD, LDIV=LDIV)
    v = Vec(unit_name(C, MACC, LD, LDIV), D.fields,
            "SA_C %d, SA_NT 3, tile_id 1, SA_NGRP 4, SA_NCONST 32, SA_MEM_AW 6, SA_NEXP 8, SA_NMEM %d, SA_MACC %d, SA_ACC_W 61, "
            "SA_LD %d, SA_LDIV %d.  rst = 1: the reset, outputs not compared.  ops: %s" % (C, D.NMEM, MACC, LD, LDIV, OP_NAMES))
    unit_directed(D)
    D.run(v)
    nd = len(v.rows)
    D.run(v, bubble=0.3)
    D2 = UDrv(rng, C, MACC, LD=LD, LDIV=LDIV)
    unit_random(D2, n)
    D2.run(v, bubble=0.15)
    return v, nd, D


def decode(v):
    pos, lsb = [], v.width
    for fn, w in v.fields:
        lsb -= w
        pos.append((fn, lsb, (1 << w) - 1))
    return lambda i: dict((fn, (v.rows[i] >> lsb) & m) for fn, lsb, m in pos)


def replay_unit(v, n, D, mut=None):
    """Give the inputs of the first n records of a unit set to a unit (a wrong one with mut) and count the
    records whose outputs differ."""
    C = D.C
    rec = decode(v)
    unit = Unit(*D.par, mut=mut)
    nout = len(unit_out_vals(0, Unit.EMPTY))
    outw = sum(w for _, w in v.fields[-nout:])
    bad, first = 0, None
    for i in range(n):
        d = rec(i)
        if d['rst']:
            unit.reset()
            continue
        unit.ntok = d['ntok']
        f = None
        if d['f_o']:
            acc = lambda p, a: (d[p + '_m'], d[p + '_s'], d[p + '_a'] if a else 0) if d[p + '_v'] else None
            f = dict(op=d['op'], fl=d['fl'], ud=d['ud'], idx=d['idx'], grp=d['grp'], ra=acc('ra', 1), rb=acc('rb', 0), w=acc('w', 1),
                     en=(d['ev'], d['en'], d['eclr']), c=(d['c0'], d['c1'], d['c2'], d['c3']), key=d['key'])
        out = Vec("o", v.fields[-nout:])
        out.add(*unit_out_vals(unit.bad(f), unit.o))
        if out.rows[0] != v.rows[i] & ((1 << outw) - 1):
            bad += 1
            first = i if first is None else first
        if d['adv']:
            q = [[d['q_m%d_s%d' % (m, s)] for s in range(D.MACC)] for m in range(D.NMEM)]
            word = [(d['word'] >> (16 * r)) & 0xFFFF for r in range(C)]
            unit.step(f if d['f_v'] else None, (d['ux_s'], d['ux_e']), q, (d['cw_tab'], d['cw_a'], d['cw_d']) if d['cw_v'] else None,
                      d['kill'], d['clr_all'], word)
    return bad, first


# ------------------------------------------------------------------ ttb_tile with the unit

U4_NAMES = (["u_op", "u_fl", "u_grp"] + [p + x for p in ("ra", "rb", "w") for x in ("_v", "_m", "_s", "_a")]
            + ["u_ev", "u_en", "u_eclr", "c0", "c1", "c2", "c3", "key"])


def bus4_fields(pre, C, AW, EW, NL):
    acc = lambda p: [(pre + p + "_v", 1), (pre + p + "_m", 2), (pre + p + "_s", 2), (pre + p + "_a", AW)]
    return (bus_fields(pre, C, AW, EW, NL) + [(pre + "u_op", 4), (pre + "u_fl", 4), (pre + "u_grp", 6)] + acc("ra") + acc("rb")
            + acc("w") + [(pre + "u_ev", 1), (pre + "u_en", EW), (pre + "u_eclr", 1), (pre + "c0", 8), (pre + "c1", 8),
                          (pre + "c2", 8), (pre + "c3", 8), (pre + "key", 16)])


def bus4_vals(b, C, NL):
    if b is None:
        return bus_vals(None, C, NL) + [0] * 23
    uo = b.get('uo')
    v = bus_vals(dict(b, u=(uo['ud'], uo['idx']) if uo else None), C, NL)
    if not uo:
        return v + list(b.get('uoj') or [0] * 23)
    acc = lambda x: [1, x[0], x[1], x[2]] if x else [0, 0, 0, 0]
    return v + [uo['op'], uo['fl'], uo['grp']] + acc(uo['ra']) + acc(uo['rb']) + acc(uo['w']) + list(uo['en'][:2]) \
        + [uo['en'][2]] + list(uo['c']) + [uo['key']]


def bus4_tok(d, pre, C, NL):
    b = bus_tok(d, pre, C, NL)
    if b is None:
        return None
    b['uo'] = None
    if not d[pre + 'u_v']:
        uj = [d[pre + n] for n in U4_NAMES]
        if any(uj):
            b['uoj'] = uj
    if d[pre + 'u_v']:
        acc = lambda p: (d[pre + p + '_m'], d[pre + p + '_s'], d[pre + p + '_a']) if d[pre + p + '_v'] else None
        b['uo'] = dict(op=d[pre + 'u_op'], fl=d[pre + 'u_fl'], ud=d[pre + 'u_ud'], idx=d[pre + 'u_idx'], grp=d[pre + 'u_grp'],
                       ra=acc('ra'), rb=acc('rb'), w=acc('w'), en=(d[pre + 'u_ev'], d[pre + 'u_en'], d[pre + 'u_eclr']),
                       c=tuple(d[pre + 'c%d' % k] for k in range(4)), key=d[pre + 'key'])
    return b


def tile4_fields(C, AW, EW, NL):
    f = [("rst", 1), ("beat", 2), ("ntok", 32)] + bus4_fields("i_", C, AW, EW, NL) + word_fields("dn_i", C) + word_fields("up_i", C)
    f += [("err_i", 1), ("stat_i", 4)] + bus4_fields("o_", C, AW, EW, NL) + word_fields("dn_o", C) + word_fields("up_o", C)
    return f + [("err_o", 1), ("stat_o", 4)]


def tile4_record(v, t, C, NL, beat, b, dn_i, up_i, err_i, stat_i):
    """one record: the inputs of this cycle of the fast clock and the outputs seen in it; then the edge"""
    o = t.out()
    v.add(*([0, beat, t.T] + bus4_vals(b, C, NL) + word_vals(dn_i) + word_vals(up_i) + [err_i, stat_i]
            + bus4_vals(o['bus'], C, NL) + word_vals(o['dn_o']) + word_vals(o['up_o']) + [o['err'], o['stat']]))
    t.edge(beat, b, dn_i, up_i, err_i, stat_i)


def tile4_reset(v, t, FR):
    t.reset()
    for beat in range(FR):
        v.add(*([1, beat] + [0] * (len(v.fields) - 2)))


def replay_tile4(v, n, cf, tile_id=1, mut=None):
    """Give the inputs of the first n records of a tile set to a tile (a wrong one with mut) and count the
    records whose outputs differ."""
    C, FR = cf['C'], cf['FR']
    NL = 1 if FR == 1 else 2
    rec = decode(v)
    t = TileU(cf, tile_id, mut)
    v2 = Vec(v.name, v.fields)
    bad, first = 0, None
    for i in range(n):
        d = rec(i)
        if d['rst']:
            if d['beat'] == 0:
                tile4_reset(v2, t, FR)
            continue
        t.T = d['ntok']
        word = lambda pre: (d[pre + '_kind'], d[pre + '_data']) if d[pre + '_v'] else None
        tile4_record(v2, t, C, NL, d['beat'], bus4_tok(d, 'i_', C, NL), word('dn_i'), word('up_i'), d['err_i'], d['stat_i'])
        if v2.rows[-1] != v.rows[i]:
            bad += 1
            first = i if first is None else first
    return bad, first




TILE_MUTANTS = ("w_slot_late", "two_table_updates", "bad_updates_table", "kill_checks_unit", "kill_starts_writes",
                "bad_starts_writes", "lstat_any_tile", "const_on_bad", "pulse_wins", "frame_on_bad", "en_without_ev",
                "table_before_read", "ux_new", "no_stat_on_bad", "kill_updates_table", "load_not_counted", "rb_not_checked",
                "w2_not_checked", "clr_all_keeps_stat", "clr_sums_keeps_stat", "bad_clr_clears_stat", "const_9bit", "lstat_reads",
                "rst_keeps_stat")
SA_LF = 3


class TDrv:
    """builds a run of a tile: tokens by their numbers; the accesses of a frame find free slots"""

    def __init__(self, C, FR, MACC, LD=16, LDIV=192, W=61, tid=1, NEXP=8):
        NMEM = 3 if MACC == 1 else 2
        self.cf = dict(C=C, FR=FR, MACC=MACC, NMEM=NMEM, AW=6, NEXP=NEXP, W=W, NT=3, NGRP=4, NCONST=32, LD=LD, LDIV=LDIV)
        self.C, self.FR, self.NL, self.tid, self.LD, self.LDIV = C, FR, 1 if FR == 1 else 2, tid, LD, LDIV
        self.MACC, self.NMEM, self.NEXP, self.EW = MACC, NMEM, NEXP, log2(NEXP)
        self.items = []
        self.n = 0
        self.busy = 0                               # the last token with a write or an update of a frame
        self.used, self.eocc, self.rsts, self.ntoks = set(), set(), set(), {}
        self.added = {}                             # (register, group, row): the token of the last frame that adds to it
        self.ntok = 3 * 3 * C + tid * C + C // 2    # the last group: half of the rows of this tile
        self.NCLR = max(1 << 6, NEXP, 4, 32, 513) + 3
        self.rng = random.Random(4711)
        self.fields = tile4_fields(C, 6, self.EW, self.NL)

    # ---- tokens
    def at(self, i):
        while len(self.items) <= i:
            b = blank(self.C, self.NL)
            b['uo'] = None
            self.items.append(b)
        return self.items[i]

    def nx(self, k=1):
        i = self.n
        self.at(i + k - 1)
        self.n += k
        return i

    def gap(self, k):
        self.at(self.n + k - 1)
        self.n += k
        return self.n

    def sync(self, k=1):
        """past the last write of the frames so far"""
        self.n = max(self.n, self.busy + 1) + k
        self.at(self.n)
        return self.n

    # ---- slots
    def slot(self, toks, m, tmp=()):
        for s in range(self.MACC):
            if all((t, m, s) not in self.used and (t, m, s) not in tmp for t in toks):
                return s
        return None

    def take(self, toks, m, s):
        for t in toks:
            assert (t, m, s) not in self.used, (t, m, s)
            self.used.add((t, m, s))

    # ---- the tokens of the array
    def clr(self, x, i=None):
        i = self.nx() if i is None else i
        self.at(i).update(op=T_CLR, x=x)
        return i

    def const(self, a, d, tab=0, i=None):
        i = self.nx() if i is None else i
        self.at(i).update(op=T_CONST, x=tab, col=[d & 0x7FFFF, (d >> 19) & 0x1FFF, a] + [0] * (self.C - 3))
        return i

    def load(self, m, a, words, en=None, st=None, tile=None, grp=0, i=None, s=None):
        """LOAD of a word; en = (table, clr); st: the flags of the statistics"""
        mine = tile is None
        if i is None:
            i = self.n
            while self.at(i)['op'] != T_NOP or self.at(i)['uo'] is not None or (mine and self.slot((i,), m) is None) \
                    or (en and i in self.eocc):
                i += 1
            self.n = i + 1
            if mine and st is not None:
                for r in range(self.C):
                    assert i + r - self.added.get(('S', grp, r), -10 ** 9) >= self.C, (i, grp, r)
                    self.added[('S', grp, r)] = i + r
        if s is None:
            s = self.slot((i,), m) if mine else 0
            if mine:
                self.take((i,), m, s)
                if en:
                    self.eocc.add(i)
        self.at(i).update(op=T_LOAD, tile=self.tid if mine else tile, acc=(m, s, a), exp=(1, en[0], en[1]) if en else (0, 0, 0),
                          col=list(words))
        if st is not None:
            self.at(i)['uo'] = dict(op=U_LSTAT, fl=st, ud=0, idx=0, grp=grp, ra=None, rb=None, w=None, en=(0, 0, 0),
                                    c=(0, 0, 0, 0), key=0)
        return i

    def rd(self, m, a, i=None):
        """a read of the return path from the memory, with the first token from i on that has room"""
        i = self.n if i is None else i
        while True:
            b = self.at(i)
            lane = 0 if b['rt'][0] is None else self.NL - 1
            s = self.slot((i,), m)
            if b['rt'][lane] is None and s is not None:
                break
            i += 1
        self.take((i,), m, s)
        b['rt'][lane] = dict(v=1, tile=self.tid, kind=0 if lane == 0 else 2, exp=0, m=m, s=s, a=a)
        self.n = max(self.n, i + 1)
        return i

    def rde(self, n, i=None):
        """a read of the return path from the table of the largest exponents"""
        i = self.n if i is None else i
        while self.at(i)['rt'][self.NL - 1] is not None:
            i += 1
        self.at(i)['rt'][self.NL - 1] = dict(v=1, tile=self.tid, kind=1, exp=1, m=0, s=0, a=n)
        self.n = max(self.n, i + 1)
        return i

    def feed(self, i, m, a, n):
        s = self.slot((i,), m)
        self.take((i,), m, s)
        self.at(i)['fd'] = (m, s, a, n)

    # ---- the frames of the unit
    def wtoks(self, i, op, fl):
        LD = self.LD
        if op == U_ROT:
            return (i + LD + 1,)
        if op == U_YAC or (op == U_PV and not fl & F1):
            return (i + LD, i + LD + 1)
        return (i + LD,)

    def raw(self, i, op, fl=0, row=0, grp=0, ra=None, rb=None, w=None, en=(0, 0, 0), c=(0, 0, 0, 0), key=0, idx=None):
        """a frame as it is given: ra, rb, w = (macro, slot, address), en = (ev, table, clr); no slot is kept"""
        ud = int(op in UD_OPS)
        idx = row if idx is None else idx
        self.at(i).update(uo=dict(op=op, fl=fl, ud=ud, idx=idx, grp=grp, ra=ra, rb=rb, w=w, en=tuple(en), c=tuple(c), key=key),
                          u=(ud, idx))
        self.n = max(self.n, i + 1)
        if w:
            self.busy = max(self.busy, self.wtoks(i, op, fl)[-1])
        self.busy = max(self.busy, i + (self.LDIV if op in (U_NSTAT, U_CHK) else self.LD))
        return i

    def plan(self, i, op, fl, ra, rb, w, en):
        b = self.at(i)
        if b['uo'] is not None or b['op'] == T_CLR:
            return None
        wide = op in WIDE and ra is not None
        need = []
        if ra:
            need.append(('ra', ra, (i, i + 1) if wide else (i,)))
        if rb:
            need.append(('rb', rb, (i,)))
        if w:
            need.append(('w', w, self.wtoks(i, op, fl)))
        got, tmp = {}, set()
        for nm, (m, a), toks in need:
            s = self.slot(toks, m, tmp)
            if s is None:
                return None
            tmp.update((t, m, s) for t in toks)
            got[nm] = (m, s, a)
        et = None
        if en:
            et = self.wtoks(i, op, fl)[0]
            if et in self.eocc:
                return None
        return got, tmp, et

    def op(self, op, fl=0, row=0, grp=0, ra=None, rb=None, w=None, en=None, c=(0, 0, 0, 0), key=0, idx=None, i=None, exact=False):
        """a frame that keeps the rules, with the first token from i on where its accesses find slots.
        ra, rb, w = (macro, address); en = (table, clr).  Returns the token."""
        i = self.n if i is None else i
        regs = [(reg, grp, r) for reg, r, _ in acc_regs(dict(op=op, fl=fl, idx=row if idx is None else idx, grp=grp), 0, self.C)]
        while True:
            pl = self.plan(i, op, fl, ra, rb, w, en)
            if pl and all(i - self.added.get(k, -10 ** 9) >= self.C for k in regs):
                break
            assert not exact, (i, op)
            i += 1
        for k in regs:
            self.added[k] = i
        got, tmp, et = pl
        self.used |= tmp
        if et is not None:
            self.eocc.add(et)
        self.raw(i, op, fl, row, grp, got.get('ra'), got.get('rb'), got.get('w'), (1, en[0], en[1]) if en else (0, 0, 0), c, key, idx)
        self.last = got
        return i

    def rot(self, row, grp, q0, cc, q1, ss, w0, w1, en=None, c=(0, 0, 0, 0)):
        """a pair of ROT with two tokens that follow each other"""
        i = self.n
        while True:
            a = self.plan(i, U_ROT, 0, q0, cc, w0, en)
            if a:
                self.used |= a[1]
                if a[2] is not None:
                    self.eocc.add(a[2])
                b = self.plan(i + 1, U_ROT, F3, q1, ss, w1, (en[0], 0) if en else None)
                if b:
                    break
                self.used -= a[1]
                self.eocc.discard(a[2])
            i += 1
        self.used |= b[1]
        if b[2] is not None:
            self.eocc.add(b[2])
        e = lambda clr: (1, en[0], clr) if en else (0, 0, 0)
        self.raw(i, U_ROT, 0, row, grp, a[0].get('ra'), a[0].get('rb'), a[0].get('w'), e(en[1] if en else 0), c)
        self.raw(i + 1, U_ROT, F3, row, grp, b[0].get('ra'), b[0].get('rb'), b[0].get('w'), e(0), c)
        return i

    # ---- the records
    def run(self, v, rng=None, bubble=0.0, mut=None):
        C, FR, NL = self.C, self.FR, self.NL
        t = TileU(self.cf, self.tid, mut)
        t.T = self.ntok
        tile4_reset(v, t, FR)
        for i, b in enumerate(self.items[:self.n + 4]):
            if i in self.rsts:
                tile4_reset(v, t, FR)
            t.T = self.ntoks.get(i, t.T)
            if rng is not None and b['uo'] is None and rng.random() < 0.2:
                b = dict(b, uoj=self._ujunk(rng))
            while rng is not None and rng.random() < bubble:
                for beat in range(FR):
                    tile4_record(v, t, C, NL, beat, None, self._junk(rng), self._junk(rng), 0, 0)
            for beat in range(FR):
                dn_i = up_i = None
                err_i = stat_i = 0
                if rng is not None:
                    up_i = self._junk(rng)
                    if not (beat < NL and t.lane.ent[beat] is not None):
                        dn_i = self._junk(rng)
                    err_i = int(rng.random() < 0.001)
                    stat_i = rng.getrandbits(4) if rng.random() < 0.005 else 0
                tile4_record(v, t, C, NL, beat, b, dn_i, up_i, err_i, stat_i)
        return t

    def _junk(self, rng):
        return (rng.randrange(3), rng.getrandbits(self.C * 16)) if rng.random() < 0.03 else None

    def _ujunk(self, rng):
        acc = lambda: [rng.getrandbits(1), rng.getrandbits(2), rng.getrandbits(2), rng.getrandbits(6)]
        return ([rng.getrandbits(4), rng.getrandbits(4), rng.getrandbits(6)] + acc() + acc() + acc()
                + [rng.getrandbits(1), rng.getrandbits(self.EW), rng.getrandbits(1)] + [rng.getrandbits(8) for _ in range(4)]
                + [rng.getrandbits(16)])


XP = {24: f32(1.5), 25: f32(-2.25), 26: f32(0.0625), 27: f32(7.0), 28: f32(1e30), 29: f32(-0.5), 30: f32(3.25), 31: f32(100.0)}


def h16(x):
    return struct.unpack('<H', struct.pack('<e', x))[0]


def tile_directed(D):
    """the cases of ttb_tile with the unit that the specification names"""
    C, LD, LDIV, MACC, NMEM, NEXP, tid = D.C, D.LD, D.LDIV, D.MACC, D.NMEM, D.NEXP, D.tid
    rng = D.rng
    MA, MB, MC = 0, 1, NMEM - 1
    nadr = [0] * NMEM
    c = lambda *xs: tuple(CP[x] if isinstance(x, str) else x for x in xs) + (0,) * (4 - len(xs))
    tb = lambda k: k % NEXP

    def adr(m, k=1):
        a = nadr[m]
        nadr[m] += k
        assert nadr[m] <= 64
        return a

    def wd(base, step=0.25):
        return [h16(base + step * r) for r in range(C)]

    def look(*planes, tabs=()):
        """past the writes so far, read the words and the tables back"""
        D.sync()
        for m, a in planes:
            D.rd(m, a)
        for n in tabs:
            D.rde(tb(n))
        D.gap(1)

    def marks():
        D.clr(CLR_MARKS)
        D.gap(1)

    # ---- CLR (all) and its sweep; the constants and the table of the function
    D.clr(CLR_ALL)
    D.gap(D.NCLR)
    for nm, a in CP.items():
        D.const(a, CPV[nm])
    for a, x in XP.items():
        D.const(a, x)
    for j in range(513):
        D.const(j, min(65536, 96 * j + (j * j) // 8), tab=1)
    D.gap(1)

    # ---- planes by LOAD, read back
    X = [adr(MA) for _ in range(4)]
    for k, a in enumerate(X):
        D.load(MA, a, wd(1.0 + k, 0.5), en=(tb(0), int(k == 0)))
    RT = [adr(MC) for _ in range(2)]                # cos and sin for ROT
    D.load(MC, RT[0], wd(0.8, -0.05))
    D.load(MC, RT[1], wd(0.6, 0.05))
    look(*[(MA, a) for a in X], (MC, RT[0]), (MC, RT[1]), tabs=(0,))

    # ---- a group of MAC and DRN: the frames take the sums (LIN), every row and column
    k0 = D.nx(SA_LF + 3)
    for i in range(3):
        D.feed(k0 + i, MA, X[i], tb(0))
        D.at(k0 + SA_LF + i).update(op=1, g=30, sh=0, col=[rng.getrandbits(1) << 18 | rng.randint(1, 4095) << 6 | rng.randint(0, 6)
                                                                    for _ in range(C)])
    dr = D.nx(1)
    D.at(dr).update(op=2, g=30, cexp=1, col=[rng.randint(-4, 4) & 0x7FFFF for _ in range(C)])
    for i in range(2):                              # the MAC tokens of the next group follow the DRN at once
        D.feed(dr + 1 + i - SA_LF, MA, X[i + 1], tb(0))
        D.at(dr + 1 + i).update(op=1, g=28, sh=0, col=[rng.getrandbits(1) << 18 | rng.randint(1, 4095) << 6 | rng.randint(0, 6)
                                                       for _ in range(C)])
    Y = adr(MB, C)
    for n in range(C * C):
        D.op(U_LIN, row=n % C, w=(MB, Y + n // C), en=(tb(1), int(n < C)), c=c(26, 'zero'), idx=n, i=dr + 1 + n, exact=True)
    dr = D.nx(1)                                    # its DRN comes after the last frame of the group before
    D.at(dr).update(op=2, g=28, cexp=1, col=[rng.randint(-4, 4) & 0x7FFFF for _ in range(C)])
    Y2 = adr(MB, C)
    for n in range(C * C):
        D.op(U_LIN, row=n % C, w=(MB, Y2 + n // C), en=(tb(1), 0), c=c(26, 'zero'), idx=n, i=dr + 1 + n, exact=True)
    look(*[(MB, Y + j) for j in range(C)], *[(MB, Y2 + j) for j in range(C)], tabs=(1,))
    D.clr(CLR_SUMS)                                 # from here on the drain gives 0: the frames write their constants
    D.gap(2)

    # ---- RES with the statistics, NSTAT, NORMAP
    Z = adr(MB, 3)
    for r in range(C):
        for k in range(3):
            D.op(U_RES, fl=F0 | (F2 if k == 0 else 0), row=r, ra=(MA, X[k]), w=(MB, Z + k), en=(tb(2), int(k == 0)), c=c('one', 'half'))
    D.sync()
    for r, fl in ((0, 0), (C - 1, F1)):
        i = D.op(U_NSTAT, fl=fl, row=r, c=c('d3', 'eps'))
        D.n = i + LDIV
    N = adr(MC, 3)
    for r in (0, 1, C - 1):                         # the row 1 has no NSTAT: its factor is 0
        for k in range(3):
            D.op(U_NORMAP, row=r, ra=(MB, Z + k), w=(MC, N + k), en=(tb(3), int(k == 0)), c=c(24, 'half'))
    look(*[(MB, Z + k) for k in range(3)], *[(MC, N + k) for k in range(3)], tabs=(2, 3))

    # ---- planes of binary32: YAC (first and next), RES2
    P, Q, R2 = adr(MB, 2), adr(MB, 2), adr(MB)
    for r in range(C):
        D.op(U_YAC, fl=F0, row=r, w=(MB, P), c=c('one', 24 + r % 8))
    D.sync()
    for r in range(C):
        D.op(U_YAC, row=r, ra=(MB, P), w=(MB, Q), c=c('one', 'half'))
    D.sync()
    for r in range(C):
        D.op(U_RES2, row=r, ra=(MB, Q), rb=(MA, X[0]), w=(MB, R2), en=(tb(4), int(r == 0)), c=c('one'))
    look((MB, P), (MB, P + 1), (MB, Q), (MB, Q + 1), (MB, R2), tabs=(4,))

    # ---- SCORE, EXP, CHK (the last chunk), PV: the rows 0 and 1 of the group 1
    S, PR, PVW = adr(MB, 3), adr(MC, 3), adr(MB)
    for r in (0, 1):
        for k in range(3):
            D.op(U_SCORE, fl=F0 | (F2 if k == 0 else 0), row=r, grp=1, rb=(MA, X[k]), w=(MB, S + k), en=(tb(5), int(k == 0 and r == 0)),
                 c=c('one'), key=k)
    D.sync()
    for r in (0, 1):
        for k in range(3):
            D.op(U_EXP, fl=F2 if k == 0 else 0, row=r, grp=1, ra=(MB, S + k), w=(MC, PR + k))
    D.sync()
    for r in (0, 1):
        i = D.op(U_CHK, fl=F0 | F1, row=r, grp=1)
        D.n = i + LDIV
    D.gap(1)
    for r in (0, 1):
        D.op(U_PV, fl=F0 | F1, row=r, grp=1, w=(MB, PVW), c=c('one'))
    look(*[(MB, S + k) for k in range(3)], *[(MC, PR + k) for k in range(3)], (MB, PVW), tabs=(5,))

    # ---- ROT: a pair for every row
    RA, RB = adr(MB), adr(MB)
    for r in range(C):
        D.rot(r, 0, (MA, X[0]), (MC, RT[0]), (MA, X[2]), (MC, RT[1]), (MB, RA), (MB, RB), en=(tb(6), int(r == 0)))
    look((MB, RA), (MB, RB), tabs=(6,))

    # ---- a read of the table with the token of its update: the value before the update
    T0 = adr(MB)
    i = D.op(U_LIN, row=0, w=(MB, T0), en=(tb(3), 1), c=c('one', 31))
    D.rde(tb(3), i=i + LD)
    D.rde(tb(3), i=i + LD + 1)
    i = D.op(U_LIN, row=1, w=(MB, T0), en=(tb(3), 0), c=c('one', 27))
    D.feed(i + LD, MA, X[0], tb(3))                 # a feed read takes the table with the same token, too
    D.at(i + LD + SA_LF).update(op=1, g=30, sh=0, col=[1 << 6] * C)
    dr = D.n = i + LD + SA_LF + 1
    D.at(dr).update(op=2, g=30, cexp=1, col=[0] * C)
    D.n += 1
    for r in range(C):
        D.op(U_LIN, row=r, w=(MB, T0), c=c('one', 'zero'), idx=r, i=dr + 1 + r, exact=True)
    look((MB, T0), tabs=(3,))
    D.clr(CLR_SUMS)
    D.gap(2)

    # ==== the tokens that are refused, and the edges of the rules ====
    E1 = adr(MB, 3)
    # a pair of ROT and a frame that writes FP16 right after it: two updates of the table with one token
    i = D.rot(0, 0, (MA, X[0]), (MC, RT[0]), (MA, X[2]), (MC, RT[1]), (MB, E1), (MB, E1 + 1), en=(tb(6), 1))
    s = D.slot((i + 2 + LD,), MC)
    D.raw(i + 2, U_LIN, row=1, w=(MC, s, adr(MC)), en=(1, tb(1), 0), c=c('one', 24))
    look((MB, E1), (MB, E1 + 1), (MC, nadr[MC] - 1), tabs=(6, 1))
    marks()
    # the same without the updates of the table: no clash
    i = D.rot(0, 0, (MA, X[0]), (MC, RT[0]), (MA, X[2]), (MC, RT[1]), (MB, E1), (MB, E1 + 1))
    s = D.slot((i + 2 + LD,), MC)
    D.raw(i + 2, U_LIN, row=1, w=(MC, s, nadr[MC] - 1), en=(1, tb(1), 0), c=c('one', 24))
    look((MB, E1), (MB, E1 + 1), (MC, nadr[MC] - 1), tabs=(1,))
    # a macro or a slot that the tile does not have, with the token of the frame
    B = adr(MB)
    outs = [(3, 0)] + ([(0, MACC)] if MACC < 4 else [])
    for m, s in outs:
        D.raw(D.gap(2), U_LIN, row=0, w=(m, s, B), c=c('one', 24))
        D.raw(D.gap(2), U_RES, row=0, ra=(m, s, X[0]), w=(MB, 0, B), c=c('one', 24))
        D.raw(D.gap(2), U_SCORE, fl=F0, row=0, rb=(m, s, X[0]), w=(MB, 0, B), c=c('one'))
        look((MB, B))
        marks()
    # the number of a table of exponents: checked only with ev
    D.raw(D.gap(2), U_LIN, row=0, w=(MB, 0, B), en=(0, (1 << D.EW) - 1, 1), c=c('one', 24))
    look((MB, B))
    if NEXP < 1 << D.EW:
        D.raw(D.gap(2), U_LIN, row=1, w=(MB, 0, B), en=(1, NEXP, 0), c=c('one', 27))
        look((MB, B))
        marks()
    # the write of a frame and a read of the same token with the same macro and slot
    i = D.op(U_LIN, row=0, w=(MB, B), c=c('one', 27))
    m, s, _ = D.last['w']
    D.at(i + LD)['rt'][0] = dict(v=1, tile=tid, kind=0, exp=0, m=m, s=s, a=Y)
    look((MB, B))
    marks()
    # the read of a frame and the write of an earlier frame
    i = D.op(U_LIN, row=0, w=(MB, B), c=c('one', 30))
    m, s, _ = D.last['w']
    D.raw(i + LD, U_RES, row=1, ra=(m, s, Y), w=(MC, D.slot((i + 2 * LD,), MC), N), c=c('one', 27))
    look((MB, B), (MC, N))
    marks()
    # the second word of a plane of binary32 and a LOAD with the next token
    i = D.op(U_YAC, row=0, ra=(MB, P), w=(MB, Q), c=c('one', 'two'))
    m, s, _ = D.last['ra']
    D.load(m, B, wd(9.0), i=i + 1, s=s)
    look((MB, Q), (MB, Q + 1), (MB, B))
    marks()

    # a LOAD that updates the table and the write of a frame that updates it, with one token
    i = D.op(U_LIN, row=0, w=(MB, B), en=(tb(1), 0), c=c('one', 30))
    D.load(MA, X[3], wd(11.0), en=(tb(7), 0), i=i + LD)
    look((MB, B), (MA, X[3]), tabs=(1, 7))
    marks()
    # the read B of a frame and a read of the return path with the same macro and slot
    i = D.gap(2)
    D.raw(i, U_SCORE, fl=F0, row=0, rb=(MA, 0, X[0]), w=(MB, D.slot((i + LD,), MB), B), c=c('one'))
    D.at(i)['rt'][0] = dict(v=1, tile=tid, kind=0, exp=0, m=MA, s=0, a=X[1])
    look((MB, B))
    marks()
    # the high word of a write of binary32 and a LOAD with the same token, macro and slot
    i = D.op(U_YAC, fl=F0, row=0, w=(MB, Q), c=c('one', 'two'))
    m, s, _ = D.last['w']
    D.load(m, B, wd(12.0), i=i + LD + 1, s=s)
    look((MB, Q), (MB, Q + 1), (MB, B))
    marks()

    # ---- LOAD with the statistics
    L = [adr(MA) for _ in range(3)]
    i = D.load(MA, L[0], wd(2.0, 1.0), en=(tb(7), 1), st=F0 | F2, grp=2)
    D.n = i + C
    i = D.load(MA, L[1], wd(-1.0, 0.75), en=(tb(7), 0), st=F0, grp=2)
    D.n = i + C
    D.gap(LD + 1)
    for r in (0, C - 1):
        i = D.op(U_NSTAT, row=r, grp=2, c=c('two', 'eps'))
        D.n = i + LDIV
    LN = adr(MB, 2)
    for r in (0, 1, C - 1):
        for k in range(2):
            D.op(U_NORMAP, row=r, grp=2, ra=(MA, L[k]), w=(MB, LN + k), c=c('one', 'zero'))
    look((MB, LN), (MB, LN + 1), tabs=(7,))
    # with the mean taken off (the mean of the rows 0 and C - 1 is there now), into the group 3
    i = D.load(MA, L[2], wd(4.0, 0.5), st=F0 | F1 | F2, grp=2)
    D.n = i + C
    # a LOAD of another tile with the flags: this tile takes nothing, the next token may carry a frame
    i = D.load(MA, L[2], wd(7.0), st=F0 | F2, grp=2, tile=tid + 1)
    D.op(U_LIN, row=0, w=(MB, B), c=c('one', 29), i=i + 1, exact=True)
    look((MB, B), (MA, L[2]))
    # a frame within C tokens of the word, and a second word within C tokens: refused
    i = D.load(MA, L[2], wd(5.0, 0.5), st=F0 | F2, grp=2)
    D.raw(i + 1, U_LIN, row=1, w=(MB, D.slot((i + 1 + LD,), MB), B), c=c('one', 31))
    D.load(MA, L[2], wd(6.0), st=F0, grp=2, i=i + 2, s=D.slot((i + 2,), MA))
    D.n = i + C
    look((MB, B), (MA, L[2]))
    marks()
    # the frame of the statistics does not use its accesses (no read, no clash); a macro that is not there is refused
    i = D.load(MA, L[2], wd(8.0), st=F0 | F2, grp=3)
    ms = D.at(i)['acc'][:2]
    D.at(i)['uo'].update(ra=(ms[0], ms[1], 1), rb=(ms[0], ms[1], 2), w=(ms[0], ms[1], 3))
    D.n = i + C
    i = D.load(MA, L[2], wd(9.0), st=F0 | F2, grp=3)
    D.at(i)['uo'].update(ra=(3, 0, 0))
    D.n = i + C
    look((MA, L[2]))
    marks()
    # the flags with a token that is not a LOAD: nothing
    i = D.nx()
    D.at(i).update(uo=dict(op=U_LSTAT, fl=F0 | F2, ud=0, idx=0, grp=2, ra=None, rb=None, w=None, en=(0, 0, 0), c=(0, 0, 0, 0), key=0),
                   u=(0, 0))
    D.op(U_LIN, row=0, w=(MB, B), c=c('one', 25), i=i + 1, exact=True)
    D.sync()
    i = D.op(U_NSTAT, row=1, grp=2, c=c('one', 'eps'))
    D.n = i + LDIV
    for r in (0, 1):
        D.op(U_NORMAP, row=r, grp=2, ra=(MA, L[2]), w=(MB, LN), c=c('one', 'zero'))
    look((MB, B), (MB, LN))

    # ---- the divider is busy
    i = D.op(U_NSTAT, row=0, c=c('d3', 'eps'))
    D.raw(i + 5, U_NSTAT, row=1, c=c('d3', 'eps'))
    D.raw(i + 7, U_CHK, row=1, grp=1)
    D.op(U_LIN, row=0, w=(MB, B), c=c('one', 24), i=i + 9)
    D.raw(i + LDIV - 1, U_CHK, fl=F0, row=1, grp=1)
    D.op(U_CHK, fl=F0, row=1, grp=1, i=i + LDIV, exact=True)
    D.op(U_NSTAT, row=1, c=c('d3', 'eps'), i=i + LDIV + 1, exact=True)
    D.n = i + 2 * LDIV + 2
    D.op(U_NORMAP, row=1, ra=(MB, Z), w=(MC, N), c=c(24, 'half'))
    look((MB, B), (MC, N))
    marks()

    # ---- ROT: the frames of a pair
    rota = dict(ra=(MA, 0, X[0]), rb=(MC, 0, RT[0]))
    i = D.gap(2)
    D.raw(i, U_ROT, row=0, w=(MB, 0, E1), **rota)                            # the first alone: the next token is refused
    D.raw(i + 4, U_ROT, fl=F3, row=0, w=(MB, 0, E1 + 1), **rota)             # the second alone
    D.raw(i + 8, U_ROT, row=0, w=(MB, 0, E1), **rota)                        # another row
    D.raw(i + 9, U_ROT, fl=F3, row=1, w=(MB, 0, E1 + 1), **rota)
    D.raw(i + 12, U_ROT, row=0, w=(MB, 0, E1), **rota)                       # another group
    D.raw(i + 13, U_ROT, fl=F3, row=0, grp=1, w=(MB, 0, E1 + 1), **rota)
    D.raw(i + 16, U_ROT, row=0, w=(MB, 0, E1), **rota)                       # the second is another op
    D.raw(i + 17, U_LIN, row=0, w=(MB, 0, E1 + 1), c=c('one', 24))
    D.n = i + 20
    look((MB, E1), (MB, E1 + 1))
    marks()
    i = D.gap(2)
    D.raw(i, U_ROT, row=0, w=(MB, 0, E1), **rota)                            # CLR (sums) after the first: not refused
    D.clr(CLR_SUMS, i=i + 1)
    D.raw(i + 2, U_ROT, fl=F3, row=0, w=(MB, 0, E1 + 1), **rota)             # then the second is alone
    D.n = i + 4
    look((MB, E1), (MB, E1 + 1))
    marks()

    # ---- CLR (sums) and the writes of the frames
    K = adr(MB, 6)
    i = D.op(U_LIN, row=0, w=(MB, K), c=c('one', 24))                        # with the token of the write: not written
    D.clr(CLR_SUMS, i=i + LD)
    D.n = i + LD + 2
    i = D.op(U_LIN, row=0, w=(MB, K), en=(tb(4), 1), c=c('one', 28))         # and the table is not updated
    D.clr(CLR_SUMS, i=i + LD)
    D.n = i + LD + 2
    i = D.op(U_YAC, fl=F0, row=0, w=(MB, K + 1), c=c('one', 27))             # between the two words
    D.clr(CLR_SUMS, i=i + LD + 1)
    D.n = i + LD + 3
    i = D.op(U_LIN, row=0, w=(MB, K + 3), c=c('one', 24))                    # one token before the write
    D.clr(CLR_SUMS, i=i + LD - 1)
    D.n = i + LD + 2
    i = D.op(U_LIN, row=1, w=(MB, K + 3), c=c('one', 27))                    # one token after the write, with a read
    D.clr(CLR_SUMS, i=i + LD + 1)
    D.rd(MA, X[1], i=i + LD + 1)
    D.n = i + LD + 3
    i = D.clr(CLR_SUMS)                                                      # a frame with the token of CLR: not taken
    D.raw(i, U_LIN, row=2, w=(MB, D.slot((i + LD,), MB), K + 3), c=c('one', 30))
    D.raw(i + 1, U_ROT, fl=F3, row=0, w=(MB, 0, K + 4), **rota)              # (the next token is refused: no pair)
    D.n = i + 3
    look(*[(MB, K + k) for k in range(5)], tabs=(4,))
    marks()
    i = D.op(U_NSTAT, row=1, grp=2, c=c('two', 'eps'))                       # the divider: the result is dropped, the
    D.clr(CLR_SUMS, i=i + LD + 3)                                            # divider stays busy
    D.raw(i + LDIV - 1, U_NSTAT, row=0, grp=2, c=c('two', 'eps'))
    D.op(U_NSTAT, row=C - 1, grp=2, c=c('one', 'eps'), i=i + LDIV, exact=True)
    D.n = i + 2 * LDIV + 1
    for r in (0, 1, C - 1):
        D.op(U_NORMAP, row=r, grp=2, ra=(MA, L[0]), w=(MB, K + 5), c=c('one', 'zero'))
    look((MB, K + 5))
    marks()

    # ---- the marks of the status
    M = adr(MB, 2)
    D.op(U_LIN, row=0, w=(MB, M), c=c('one', 28))                            # a saturation
    D.sync()
    marks()
    D.op(U_LIN, row=0, w=(MB, M), c=c('one', 28))                            # CLR (sums) clears the mark, too
    D.sync()
    D.gap(2)
    D.clr(CLR_SUMS)
    D.gap(2)
    D.op(U_LIN, row=0, w=(MB, M), c=c('one', 28))                            # a CLR that is refused does not
    D.sync()
    D.gap(2)
    i = D.clr(CLR_MARKS)
    D.at(i)['rt'][0] = dict(v=1, tile=tid, kind=0, exp=0, m=3, s=0, a=0)
    D.gap(3)
    marks()
    D.op(U_LIN, row=1, w=(MB, M), c=c('one', 'nan'))                         # NaN
    D.sync()
    marks()
    i = D.op(U_LIN, row=2, w=(MB, M), c=c('one', 28))                        # CLR (marks) with the token of the mark
    D.clr(CLR_MARKS, i=i + LD)
    D.n = i + LD + 3
    i = D.op(U_LIN, row=3, w=(MB, M), c=c('one', 28))                        # a refused token with the token of the mark
    D.at(i + LD).update(op=6)
    D.n = i + LD + 3
    look((MB, M))
    marks()
    for k in range(2):                                                       # the sum of a chunk is 0
        D.op(U_SCORE, fl=F2 if k == 0 else 0, row=0, grp=2, w=(MB, M + 1), c=c('one'), key=0xFFF0)
    D.sync()
    for k in range(2):
        D.op(U_EXP, fl=F2 if k == 0 else 0, row=0, grp=2, ra=(MB, M + 1), w=(MB, M + 1))
    D.sync()
    i = D.op(U_CHK, fl=F0 | F1, row=0, grp=2)
    D.n = i + LDIV + 3
    look((MB, M + 1))
    marks()

    # ---- rows with no token
    G = adr(MB)
    D.load(MA, L[2], wd(1000.0, 1000.0), en=(tb(2), 1))
    for r in range(C):
        D.op(U_LIN, row=r, grp=3, w=(MB, G), en=(tb(2), 1), c=c('one', 24 + r % 4))
    D.op(U_LIN, row=0, grp=3, w=(MB, G), c=c('one', 28))                     # (a saturation of a live row, of a dead row)
    D.op(U_LIN, row=C - 1, grp=3, w=(MB, G), c=c('one', 28))
    look((MB, G), tabs=(2,))
    i = D.gap(2)
    D.ntoks[i] = tid * C + 1                                                 # only the row 0 of the group 0 has a token
    for r in range(C):
        D.op(U_LIN, row=r, w=(MB, G), en=(tb(2), 0), c=c('one', 30))
    D.sync()
    D.ntoks[D.n] = D.ntok
    look((MB, G), tabs=(2,))
    marks()

    # ---- the constants
    Kc = 23
    D.const(Kc, f32(2.5))
    i = D.op(U_LIN, row=0, w=(MB, G), c=c('one', Kc))                        # the token after the write: the new value
    D.const(Kc, f32(4.5), i=i + 1)
    D.op(U_LIN, row=1, w=(MB, G), c=c('one', Kc), i=i + 1, exact=True)       # the token of the write: the old value
    D.op(U_LIN, row=2, w=(MB, G), c=c('one', Kc), i=i + 2)                   # the next one: the new value
    i = D.gap(2)
    D.const(Kc, f32(6.5), i=i)                                               # a refused token writes no constant
    D.at(i)['rt'][0] = dict(v=1, tile=tid, kind=0, exp=0, m=3, s=0, a=0)
    D.const(40, f32(8.5), i=i + 1)                                           # out of the table: nothing
    D.const(600, 123, tab=1, i=i + 2)
    D.n = i + 3
    D.op(U_LIN, row=3, w=(MB, G), c=c('one', Kc))
    D.op(U_LIN, fl=F0, row=0, w=(MB, G), c=c('one', 'zero', 'lo', 'k6'))      # the table of the function
    look((MB, G))
    marks()
    D.const(512, 65536, tab=1)                                               # the last word of the table, then beyond it
    D.const(513, 0, tab=1)
    D.const(1023, 0, tab=1)
    D.const(Kc, f32(-4.0 + 0.5 / 64))
    D.op(U_LIN, fl=F0, row=1, w=(MB, G), c=c('one', Kc, 'lo', 'k6'))         # inside the first step of the table
    D.const(Kc, f32(-4.0 + 511.5 / 64))
    D.op(U_LIN, fl=F0, row=2, w=(MB, G), c=c('one', Kc, 'lo', 'k6'))         # inside the last step
    look((MB, G))

    # ---- CLR (sums) and the two updates of the table by a pair of ROT: the first, the second, past both
    ET = tb(4)
    rotp = ((MA, X[1]), (MC, RT[0]), (MA, X[3]), (MC, RT[1]))
    for off in (1, 2, 3):
        D.load(MB, E1, wd(1 / 64, 0), en=(ET, 1))
        D.sync()
        i = D.rot(0, 0, *rotp, (MB, E1 + 1), (MB, E1 + 2), en=(ET, 0))
        D.clr(CLR_SUMS, i=i + LD + off)
        D.n = i + LD + off + 2
        look((MB, E1 + 1), (MB, E1 + 2), tabs=(4,))
    # the second read of a wide frame with CLR (sums): a read of the same macro and slot gets its own word
    for lane in (0, 1):
        i = D.op(U_YAC, row=0, ra=(MA, X[1]), w=(MB, E1), c=c('one', 'zero'))
        m, s, _ = D.last['ra']
        D.clr(CLR_SUMS, i=i + 1)
        if lane == 0:
            D.at(i + 1)['rt'][0] = dict(v=1, tile=tid, kind=0, exp=0, m=m, s=s, a=X[3])
        else:
            D.at(i + 1)['fd'] = (m, s, X[3], ET)
        D.n = i + 4
        look((MB, E1))
    # LOAD with an update of the table: with neither, the first, the second update of a pair of ROT, past both
    for off in (0, 1, 2, 3):
        i = D.rot(0, 0, *rotp, None, None, en=(ET, 0))
        D.at(i + LD + off).update(op=T_LOAD, tile=tid, acc=(MB, 0, E1), exp=(1, tb(3), 1), col=wd(5.0 + off))
        D.n = i + LD + off + 4
        look((MB, E1), tabs=(3, 4))
        marks()
    # the second of a pair of ROT with the same row and another column number
    i = D.gap(2)
    D.raw(i, U_ROT, row=1, w=(MB, 0, E1 + 1), **rota)
    D.raw(i + 1, U_ROT, fl=F3, row=1, w=(MB, 0, E1 + 2), idx=1 + C, **rota)
    D.n = i + 4
    look((MB, E1 + 1), (MB, E1 + 2))
    marks()

    # ---- CLR (all) clears the mark of the status
    D.op(U_LIN, row=0, w=(MB, M), c=c('one', 28))
    D.sync()
    D.gap(2)
    D.clr(CLR_ALL)
    D.gap(D.NCLR)
    for nm, a in CP.items():
        D.const(a, CPV[nm])
    for a, x in XP.items():
        D.const(a, x)
    D.gap(1)

    # ---- the reset clears the mark of the status
    D.op(U_LIN, row=0, w=(MB, M), c=c('one', 28))
    D.sync()
    D.gap(2)
    i = D.gap(2)
    D.rsts.add(i)
    D.gap(4)
    D.clr(CLR_ALL)
    D.gap(D.NCLR)
    for nm, a in CP.items():
        D.const(a, CPV[nm])
    for a, x in XP.items():
        D.const(a, x)
    D.gap(1)

    # ---- the reset with frames on their way, then CLR (all)
    D.op(U_LIN, row=0, w=(MB, G), c=c('one', 24))
    D.op(U_NSTAT, row=0, c=c('d3', 'eps'))
    D.op(U_YAC, fl=F0, row=1, w=(MB, P), c=c('one', 27))
    i = D.gap(LD - 2)
    D.rsts.add(i)
    D.clr(CLR_ALL)
    D.gap(D.NCLR)
    D.const(0, f32(1.0))
    D.const(1, f32(3.0))
    D.gap(1)
    for r in range(C):
        D.op(U_LIN, row=r, w=(MB, G), en=(tb(0), 1), c=(0, 1, 0, 0))
    look((MB, G), (MB, P), (MB, P + 1), (MA, X[0]), tabs=(0, 2))
    D.gap(4)


def tile4_name(C, FR, MACC, NEXP, LD, LDIV):
    return "tile4_c%d_fr%d_m%d" % (C, FR, MACC) + ("" if NEXP == 8 else "_n%d" % NEXP) + ("" if (LD, LDIV) == (16, 192) else "_ld%d_%d" % (LD, LDIV))


def tile4_note(cf, tid, more=""):
    return ("SA_C %d, TTB_FR %d, SA_MACC %d, SA_NMEM %d, SA_MEM_AW %d, SA_NEXP %d, SA_ACC_W %d, SA_NT %d, tile_id %d, SA_NGRP %d, "
            "SA_NCONST %d, SA_LD %d, SA_LDIV %d.  rst = 1: the reset, outputs not compared.%s"
            % (cf['C'], cf['FR'], cf['MACC'], cf['NMEM'], cf['AW'], cf['NEXP'], cf['W'], cf['NT'], tid, cf['NGRP'], cf['NCONST'],
               cf['LD'], cf['LDIV'], more))


def gen_tile4(rng, C, FR, MACC, NEXP=8, LD=16, LDIV=192):
    """the fixed records, then the same tokens with bubbles, words on the lanes and fields of no frame filled"""
    D = TDrv(C, FR, MACC, LD=LD, LDIV=LDIV, NEXP=NEXP)
    tile_directed(D)
    v = Vec(tile4_name(C, FR, MACC, NEXP, LD, LDIV), D.fields, tile4_note(D.cf, D.tid))
    D.run(v)
    nd = len(v.rows)
    D.run(v, rng=rng, bubble=0.3)
    return v, nd, D


def sets():
    out = [("divsqrt", {})]
    for C, MACC, LD, LDIV in ((4, 2, 16, 192), (4, 1, 16, 192), (4, 4, 16, 192), (8, 2, 16, 192), (8, 1, 16, 192), (16, 2, 16, 192),
                              (4, 2, 20, 200)):
        out.append(("unit", dict(C=C, MACC=MACC, LD=LD, LDIV=LDIV)))
    for C, FR, MACC, NEXP, LD, LDIV in ((4, 4, 2, 8, 16, 192), (4, 1, 1, 5, 16, 192), (4, 2, 1, 8, 16, 192), (4, 2, 2, 8, 16, 192),
                                        (4, 4, 1, 8, 16, 192), (4, 4, 4, 8, 16, 192), (8, 4, 2, 8, 16, 192), (8, 1, 1, 8, 16, 192),
                                        (4, 4, 2, 8, 20, 200)):
        out.append(("tile", dict(C=C, FR=FR, MACC=MACC, NEXP=NEXP, LD=LD, LDIV=LDIV)))
    return out


def main():
    ap = argparse.ArgumentParser(description="test vectors for ttb_divsqrt, ttb_unit and ttb_tile with the unit")
    ap.add_argument("--out", default="vec4")
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--n", type=int, default=20000, help="tokens of the random part of a unit set; records of divsqrt / 4")
    ap.add_argument("--only", default="", help="divsqrt, unit or tile")
    ap.add_argument("--wrong", action="store_true",
                    help="give the fixed records of every unit and tile set to wrong models and count the records that differ")
    a = ap.parse_args()
    os.makedirs(a.out, exist_ok=True)
    for i, (kind, par) in enumerate(sets(), 1):
        if a.only and a.only != kind:
            continue
        rng = random.Random(a.seed * 1000 + i)
        if kind == "divsqrt":
            v, nd = gen_divsqrt(rng, a.n * 4)
        elif kind == "unit":
            v, nd, D = gen_unit(rng, par['C'], par['MACC'], a.n, par['LD'], par['LDIV'])
        else:
            v, nd, D = gen_tile4(rng, **par)
        v.write(a.out, a.seed, nd)
        print("%-28s %8d records (%d fixed), %d bits" % (v.name, len(v.rows), nd, v.width), flush=True)
        if not a.wrong or kind == "divsqrt":
            continue
        if kind == "unit":
            print("    the right unit on all records: %d differ" % replay_unit(v, len(v.rows), D)[0])
            for mut in UNIT_MUTANTS:
                bad, first = replay_unit(v, nd, D, mut)
                print("    %-20s %6d of the fixed records differ, the first is %s" % (mut, bad, first), flush=True)
        else:
            print("    the right tile on all records: %d differ" % replay_tile4(v, len(v.rows), D.cf, D.tid)[0])
            for mut in TILE_MUTANTS:
                bad, first = replay_tile4(v, nd, D.cf, D.tid, mut)
                print("    %-20s %6d of the fixed records differ, the first is %s" % (mut, bad, first), flush=True)


if __name__ == "__main__":
    main()

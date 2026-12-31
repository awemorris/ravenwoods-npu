#!/usr/bin/python3
#
# Lumiere GPU
# Copyright (C) 2026 Awe Morris
#
# SPDX-License-Identifier: Zlib
#
"""
ttb_vec5.py: a model of ttb_xpose and of ttb_loader, and test vectors for
them.

Sets (C = SA_C, FR = TTB_FR, L = TTB_LINE, DL = LD_DLY):
  xpose_c<C>                      ttb_xpose alone; one record is one cycle
                                  of the array clock
  loader_c<C>_fr<FR>_l<L>_dl<DL>  ttb_loader; one record is one cycle of the
                                  fast clock

A record holds the inputs of the cycle and the outputs seen in it.  The
files have the form of ttb_vec.py (<name>.hex and <name>.vh).

Codes.  ld_src: 0 none, 1 DRAM, 2 REPLAY, 3 WORD, 4 TKEY, 5 constant,
6 LOAD, 7 CEXP.  ld_fmt: 0 INT8 signed, 1 INT8 unsigned, 2 FP16, 3 BF16,
4 FP32 first pass, 5 FP32 second pass; with CEXP also 6 the base of K,
7 the largest of V.  Kind of a word of the lanes: 0 data, 1 exponent,
2 STORE.
"""
import argparse
import os
import random
import struct

from ttb_vec import Vec, hsplit, wfmt
from ttb_vec3 import TopBuf, K_DATA, K_EXP, K_STORE

SRC_NONE, SRC_DRAM, SRC_REPLAY, SRC_WORD, SRC_TKEY, SRC_CONST, SRC_LOAD, SRC_CEXP = range(8)
NB = (1, 1, 2, 2, 4, 4, 0, 0)               # bytes of a weight
FRAC = (0, 0, 10, 7, 11, 11)                # fraction bits of a weight


def log2(n):
    return n.bit_length() - 1


# ------------------------------------------------------------------ ttb_xpose
class XPose:
    """The transposer: a plane that is loaded and a plane that is read."""

    def __init__(self, C, mut=None):
        self.C, self.mut = C, mut
        self.ld = [0] * C
        self.tk = [0] * C
        self.q = [0] * C
        self.reset()

    def reset(self):
        self.n = 0
        self.tv = 0
        self.qc = 0                             # q was made by a token (the vectors compare it)
        if self.mut == 'rst_keeps_tv':
            self.tv = getattr(self, 'tv_old', 0)
        if self.mut == 'rst_keeps_n':
            self.n = getattr(self, 'n_old', 0)

    def out(self):
        return dict(q=list(self.q), full=int(self.n == self.C), tv=self.tv, qc=self.qc)

    def edge(self, clr, v, ld, d, first, sel):
        """one edge of the array clock"""
        C, m = self.C, self.mut
        self.qc = 0
        if clr:
            if m != 'clr_keeps_n':
                self.n = 0
            if m != 'clr_keeps_tv':
                self.tv = 0
        elif v:
            def load():
                if self.n < C:
                    self.ld[self.n] = d
                    self.n += 1
                elif m == 'full_overwrites':
                    self.ld[C - 1] = d
            if ld and m == 'load_before_swap':
                load()
            if first:
                if self.n == C or m == 'notfull_swaps':
                    self.tk = list(self.ld)
                    self.tv = 1
                else:
                    self.tv = 0
                if m != 'first_keeps_n':
                    self.n = 0
            if ld and m != 'load_before_swap':
                load()
            if self.tv or m == 'q_no_gate':
                if m == 'sel_is_cnt':
                    sel = self.n % C
                if m == 'sel_word':
                    self.q = [(self.tk[sel] >> (16 * j)) & 0xFFFF for j in range(C)]
                else:
                    self.q = [(self.tk[j] >> (16 * sel)) & 0xFFFF for j in range(C)]
            else:
                self.q = [0] * C
            self.qc = 1
        self.tv_old, self.n_old = self.tv, self.n


XPOSE_MUTANTS = ('first_keeps_n', 'load_before_swap', 'notfull_swaps', 'full_overwrites', 'sel_word', 'sel_is_cnt',
                 'clr_keeps_tv', 'clr_keeps_n', 'rst_keeps_tv', 'rst_keeps_n', 'q_no_gate')


def xpose_fields(C):
    RW = log2(C)
    return [("rst", 1), ("clr", 1), ("v", 1), ("ld", 1), ("d", C * 16), ("first", 1), ("sel", RW),
            ("qc", 1), ("q", C * 16), ("full", 1), ("tv", 1)]


class XDrv:
    def __init__(self, C, rng):
        self.C, self.rng = C, rng
        self.rec = []                           # the inputs of every cycle

    def put(self, rst=0, clr=0, v=0, ld=0, d=None, first=0, sel=None):
        r = self.rng
        self.rec.append(dict(rst=rst, clr=clr, v=v, ld=ld, d=r.getrandbits(self.C * 16) if d is None else d, first=first,
                             sel=r.randrange(self.C) if sel is None else sel))

    def fill(self, n=None, **kw):
        for _ in range(self.C if n is None else n):
            self.put(v=1, ld=1, **kw)

    def read_all(self, first=1):
        for s in range(self.C):
            self.put(v=1, first=first if s == 0 else 0, sel=s)


def xpose_directed(D):
    C = D.C
    D.put(rst=1)
    D.put(v=1, sel=0)                           # nothing was loaded: zeros
    D.put(v=1, first=1, sel=1)                  # an empty plane is not turned over
    D.fill()
    D.put()
    D.read_all()
    D.read_all(first=0)                         # the plane stays
    # a load with the token that turns the plane over goes into the new plane
    D.fill()
    D.put(v=1, ld=1, first=1, sel=0)
    D.fill(C - 1)
    D.put(v=1, sel=C - 1)
    D.read_all()
    # the first without a full plane: C - 1 words, then with the C-th word in the same token
    D.fill(C - 1)
    D.put(v=1, first=1, sel=0)
    D.read_all(first=0)
    D.fill(C - 1)
    D.put(v=1, ld=1, first=1, sel=0)
    D.read_all(first=0)
    D.fill(C - 1)
    D.read_all()
    # a load into a full plane is dropped
    D.fill()
    D.put(v=1, ld=1, d=(1 << (C * 16)) - 1)
    D.put(v=1, ld=1, d=0)
    D.read_all()
    # loads and reads in the same tokens (two planes)
    D.fill()
    for s in range(C):
        D.put(v=1, ld=1, first=int(s == 0), sel=s)
    D.read_all()
    # the same; the column that is read is not the count of the loads
    D.fill()
    for s in range(C):
        D.put(v=1, ld=1, first=int(s == 0), sel=C - 1 - s)
    for s in range(C):
        D.put(v=1, ld=int(s < C - 1), first=int(s == 0), sel=(s + 2) % C)
    D.read_all(first=0)
    # cycles without a token change nothing; the fields are random
    D.fill(C // 2)
    for _ in range(3):
        D.put(v=0, ld=1, first=1)
    D.fill(C - C // 2)
    D.put(v=0, first=1)
    D.read_all()
    # clr: the plane that is read, the plane that is loaded, both; with a token in the same cycle
    D.fill()
    D.put(v=1, first=1, sel=0)
    D.fill(C - 1)
    D.put(clr=1)
    D.put(v=1, sel=0)
    D.fill(1)
    D.put(v=1, first=1, sel=0)
    D.fill()
    D.put(clr=1, v=1, ld=1, first=1, sel=0)
    D.read_all()
    D.fill()
    D.read_all()
    # the reset in the middle
    D.fill(C - 1)
    D.put(rst=1)
    D.fill(1)
    D.put(v=1, first=1, sel=0)
    D.fill()
    D.put(v=1, first=1, sel=0)
    D.put(rst=1)
    D.put(v=1, sel=0)
    D.fill()
    D.read_all()


def xpose_random(D, n):
    r, C = D.rng, D.C
    for _ in range(n):
        x = r.random()
        if x < 0.004:
            D.put(rst=1)
        elif x < 0.012:
            D.put(clr=1, v=r.getrandbits(1), ld=r.getrandbits(1), first=r.getrandbits(1))
        elif x < 0.15:
            D.put(v=0, ld=r.getrandbits(1), first=r.getrandbits(1))
        else:
            D.put(v=1, ld=int(r.random() < 0.6), first=int(r.random() < 0.12))


def xpose_run(C, rec, mut=None):
    x = XPose(C, mut)
    v = Vec("xpose_c%d" % C, xpose_fields(C),
            "rst = 1: hold the reset in this cycle, do not compare.  Compare q only when qc is 1; full and tv always.")
    for i in rec:
        if i['rst']:
            x.reset()
            v.add(1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
            continue
        o = x.out()
        q = sum(w << (16 * j) for j, w in enumerate(o['q'])) if o['qc'] else 0
        v.add(0, i['clr'], i['v'], i['ld'], i['d'], i['first'], i['sel'], o['qc'], q, o['full'], o['tv'])
        x.edge(i['clr'], i['v'], i['ld'], i['d'], i['first'], i['sel'])
    return v


def gen_xpose(rng, n, C):
    D = XDrv(C, rng)
    xpose_directed(D)
    nd = len(D.rec)
    xpose_random(D, n)
    return xpose_run(C, D.rec), nd, D.rec


# ------------------------------------------------------------------ ttb_loader
LD0 = dict(src=0, fmt=0, first=0, last=0, rew=0, w0pop=0, epop=0, edst=0, vclr=0, tksel=0, tkfirst=0, io=0, ca=0, store=0)


class Loader:
    """ttb_loader at its ports, one edge of the fast clock at a time."""

    def __init__(self, cf, mut=None):
        self.cf, self.mut = cf, mut
        self.C, self.FR = cf['C'], cf['FR']
        self.NL = 1 if self.FR == 1 else 2
        self.cmax, self.z = [0] * self.C, [0] * self.C
        self.rp = bytearray(cf['REPLAY'])
        self.wf, self.inf, self.of = bytearray(), bytearray(), bytearray()
        self.rp_len = self.rp_ok = self.rpos = 0
        self.kbase, self.vmax, self.ring = [1] * self.C, 1, 0
        self.top = TopBuf(self.C, self.FR, cf['TOPBUF'])
        self.xp = XPose(self.C)
        self.err = self.rng = self.wpos = 0
        self.pipe = [None] * (cf['DLY'] + 1)
        self.ok = (0, 0, 0)
        self.fl_prev = self.fl_cont = 0
        self.prev = None                        # the token of the cycle before (None: a bubble)
        self.reset()

    def clear(self, rst):
        m = self.mut
        k = 'rst_keeps_' if rst else 'flush_keeps_'
        if m != k + 'fifo':
            self.wf, self.inf, self.of = bytearray(), bytearray(), bytearray()
            self.wpos = 0
        if m != k + 'replay':
            self.rp_len = self.rp_ok = self.rpos = 0
        if m != k + 'kbase':
            self.kbase = [1] * self.C
        if m != k + 'vmax':
            self.vmax = 1
        if m != k + 'ring':
            self.ring = 0
        if m != k + 'err':
            self.err = self.rng = 0
        if m != k + 'pipe':
            self.pipe = [None] * (self.cf['DLY'] + 1)
        if m != k + 'ok':
            self.ok = (0, 0, 0)
        if m != k + 'top':
            self.top = TopBuf(self.C, self.FR, self.cf['TOPBUF'])
        if m != k + 'xpose':
            if rst:
                self.xp.reset()
            else:
                self.xp.edge(1, 0, 0, 0, 0, 0)

    def reset(self):
        self.head = dict(w=0, i=0, ofree=0, ring=0, wd=0, idn=0)
        self.clear(True)

    def out(self):
        L = self.cf['LINE']
        e = self.pipe[0]
        line = bytes(self.of[:L]) + (b'\xff' if self.mut == 'of_line_no_pad' else b'\0') * (L - min(L, len(self.of)))
        return dict(col_v=int(e is not None), col=e[0] if e else [0] * self.C, wnan=e[1] if e else 0,
                    w_ok=self.ok[0], in_ok=self.ok[1], out_ok=self.ok[2], err=self.err, rng=self.rng,
                    wf_cnt=len(self.wf), if_cnt=len(self.inf), of_cnt=len(self.of), of_line=line)

    def hcol(self, word, base):
        sg, sig, e = hsplit(word)
        d = base - e
        sh = d & 63 if self.mut == 'hcol_no_clamp' else min(max(d, 0), 63)
        return sg << 18 | sig << 6 | sh

    def fmtcols(self, fmt, raw, nb, cmax, z):
        col, flag = [], 0
        for j in range(self.C):
            try:
                sg, sig, sh, bad = wfmt(fmt, int.from_bytes(raw[nb * j:nb * (j + 1)], 'little'), cmax[j], z[j])
            except AssertionError:
                if not (self.mut or self.xp.mut):
                    raise
                sg, sig, sh, bad = 1, 0xFFF, 0, 1       # a wrong model reads what the right one does not
            if self.mut == 'wnan_f32b' and fmt == 5 and ((raw[nb * j + 3] << 1 | raw[nb * j + 2] >> 7) & 255) == 255:
                bad = 1
            flag |= bad
            col.append(sg << 18 | sig << 6 | sh)
        return col, flag

    def token(self, ld):
        """the token of this cycle (the values before the edge); returns (entry of the pipe, pop_w0, pop_e)"""
        C, NL, m, cf = self.C, self.NL, self.mut, self.cf
        h = self.head
        heads = self.top.out()[0]
        src, fmt = ld['src'], ld['fmt']
        nb = NB[fmt]
        col, flag = [0] * C, 0
        bad = out = 0                           # ld_err, ld_rng of this token
        kbase, vmax = list(self.kbase), self.vmax
        kb_use, vm_use = self.kbase, self.vmax

        def take(fifo, n, cnt, done):
            nonlocal bad, out
            if m == 'take_cur':
                cnt = len(fifo)
            if m == 'load_rng_wdone' and fifo is self.inf:
                done = h['wd']
            if m == 'w_rng_idone' and fifo is self.wf:
                done = h['idn']
            if n > cnt:
                if (done and m != 'rng_as_err') or m == 'err_as_rng':
                    out = 1
                else:
                    bad = 1
                return None
            b = bytes(fifo[:n])
            del fifo[:n]
            if fifo is self.wf:
                room = cf['LINE'] - self.wpos % cf['LINE']
                if m == 'take_cross_zero' and n > room:
                    b = b[:room] + bytes(n - room)
                self.wpos += n
            return b

        wd = h['wd'] if m != 'done_now' else self.now_done[0]
        idn = h['idn'] if m != 'done_now' else self.now_done[1]
        xfirst = int((src == SRC_TKEY or m == 'tkfirst_any') and ld['tkfirst'])
        full = self.xp.out()['full']
        pw = int(ld['w0pop'] or (src == SRC_WORD and m != 'w0_word_flag'))
        pe = ld['epop']
        if m == 'w0pop_src_lim' and src not in (SRC_NONE, SRC_WORD, SRC_TKEY):
            pw = 0
        if m == 'epop_src_lim' and src in (SRC_DRAM, SRC_REPLAY, SRC_CONST):
            pe = 0
        if m == 'rewind_any' and ld['rew'] and src != SRC_REPLAY:
            self.rpos = 0
        if m == 'first_any' and ld['first'] and src != SRC_DRAM:
            self.rp_len = self.rp_ok = 0
        if m == 'last_any' and ld['last'] and src != SRC_DRAM:
            self.rp_ok = 1
        w_ok = heads[0] is not None and heads[0][0] == K_DATA
        le = 0 if m == 'epop_lane0' else NL - 1
        e_ok = heads[le] is not None and heads[le][0] == K_EXP and not (NL == 1 and pw and m != 'nl1_double_ok')
        xld = 0
        if src == SRC_DRAM:
            hdr = (2 * C + (C if fmt < 2 else 0)) if (ld['first'] or m == 'hdr_every_token') else 0
            b = take(self.wf, hdr + nb * C, h['w'], wd)
            if b is not None:
                if ld['first']:
                    if m == 'hdr_be':
                        self.cmax = [int.from_bytes(b[2 * j:2 * j + 2], 'big', signed=True) for j in range(C)]
                    else:
                        self.cmax = [int.from_bytes(b[2 * j:2 * j + 2], 'little', signed=True) for j in range(C)]
                    if fmt < 2 and m != 'z_not_loaded':
                        self.z = list(b[2 * C:3 * C])
                    if m != 'first_keeps_replay':
                        self.rp_len = 0
                    if m != 'first_keeps_ok':
                        self.rp_ok = 0
                raw = b[hdr:]
                if self.rp_len + nb * C > cf['REPLAY']:
                    bad = 1
                else:
                    self.rp[self.rp_len:self.rp_len + nb * C] = raw
                    self.rp_len += nb * C
                    if ld['last']:
                        self.rp_ok = 1
                    col, flag = self.fmtcols(fmt, raw, nb, self.cmax, self.z)
        elif src == SRC_REPLAY:
            p = 0 if ((ld['rew'] or m == 'rewind_always') and m != 'rewind_ignored') else self.rpos
            if (not self.rp_ok and m != 'replay_no_ok') or (p + nb * C > self.rp_len and m != 'replay_no_len'):
                bad = 1
            else:
                raw = bytes(self.rp[p:p + nb * C])
                self.rpos = p + nb * C
                col, flag = self.fmtcols(fmt, raw, nb, [0] * C if m == 'replay_cmax0' else self.cmax,
                                         [0] * C if m == 'replay_z0' else self.z)
                if m == 'wnan_replay_none':
                    flag = 0
        elif src == SRC_WORD:
            if w_ok:
                base = None
                if m == 'word_new_kbase' and pe and e_ok and not ld['edst']:
                    base = [(heads[le][1] >> (16 * j)) & 31 for j in range(C)]
                col = [self.hcol((heads[0][1] >> (16 * j)) & 0xFFFF,
                                 self.vmax if m == 'word_vmax' else (base or kb_use)[j]) for j in range(C)]
        elif src == SRC_CEXP:
            if fmt < 6:
                fr = FRAC[fmt] if not (m == 'cexp_frac' and fmt == 3) else 10
                cv = [(0 if fmt < 2 and m != 'cexp_int8_cmax' else self.cmax[j] - fr) for j in range(C)]
                if m == 'cexp_wrap16':
                    cv = [((v + 0x8000) & 0xFFFF) - 0x8000 for v in cv]
            else:
                off = 24 if m == 'cexp_k_24' else 25
                cv = [(kb_use[j] if fmt == 6 else vm_use) - off for j in range(C)]
            col = [v & 0x7FFFF for v in cv]
        elif src == SRC_CONST:
            b = take(self.wf, 4, h['w'], wd)
            if b is not None:
                w = int.from_bytes(b, 'little')
                if m == 'const_split_16':
                    col[0], col[1] = w & 0xFFFF, w >> 16
                else:
                    col[0], col[1] = w & 0x7FFFF, w >> 19
                col[1 if m == 'const_ca_col1' else 2] |= ld['ca']
        elif src == SRC_LOAD:
            b = take(self.inf, 2 * C, h['i'], idn)
            if b is not None:
                col = [int.from_bytes(b[2 * r:2 * r + 2], 'little') for r in range(C)]
                if m == 'load_be':
                    col.reverse()
        # the takes from the top buffer
        if m == 'double_pop_no_e' and pw and pe:
            pe = 0
        if pw:
            if not w_ok:
                bad = 1
            elif src != SRC_WORD:
                if full and not xfirst and m != 'overlap_ok':
                    bad = 1
                else:
                    xld = 1
        if pe:
            if not e_ok:
                bad = 1
            else:
                ex = [(heads[le][1] >> (16 * j)) & 31 for j in range(C)]
                if ld['edst'] and m != 'edst_ignored':
                    if m == 'vmax_overwrite':
                        vmax = max(ex)
                    else:
                        vmax = max([1 if (ld['vclr'] and m != 'vclr_ignored') else self.vmax] + ex)
                elif m == 'kbase_fold':
                    kbase = [max(a, b) for a, b in zip(self.kbase, ex)]
                else:
                    kbase = ex
        if m == 'vclr_any' and ld['vclr'] and not (pe and e_ok and ld['edst']):
            vmax = 1
        if xfirst and not full and m != 'notfull_ok':
            bad = 1
        # the transposer
        self.xp.edge(0, 1, xld, heads[0][1] if xld else 0, xfirst, ld['tksel'])
        if src == SRC_TKEY:
            q = self.xp.out()['q']
            vm = vmax if m == 'tkey_new_vmax' else vm_use
            col = [self.hcol(q[j], self.kbase[j] if m == 'tkey_kbase' else vm) for j in range(C)]
        if m == 'cexp_new_base' and src == SRC_CEXP and fmt >= 6:
            col = [((kbase[j] if fmt == 6 else vmax) - 25) & 0x7FFFF for j in range(C)]
        p = self.prev
        if p is not None and p['src'] == SRC_CEXP and self.pipe[-1] is not None and pe and e_ok:
            # wrong: the column values of the token before take the base that this token writes
            if m == 'cexp_late_kbase' and p['fmt'] == 6 and not ld['edst']:
                self.pipe[-1] = ([(kbase[j] - 25) & 0x7FFFF for j in range(C)], self.pipe[-1][1])
            if m == 'cexp_late_vmax' and p['fmt'] == 7 and ld['edst']:
                self.pipe[-1] = ([(vmax - 25) & 0x7FFFF] * C, self.pipe[-1][1])
        self.kbase, self.vmax = kbase, vmax
        if m == 'double_pop_no_w' and pw and pe:
            pw = 0
        if bad or out:
            if out and (not bad or m == 'both_flags'):
                self.rng = 1
            if bad:
                self.err = 1
            return ([0] * C, 0), pw, pe
        return (col, flag), pw, pe

    def edge(self, beat, i):
        """one edge of the fast clock.  i: flush, ld (None in a bubble), in_w, wf_push, wf_done, if_push, if_done, of_pop"""
        cf, C, m = self.cf, self.C, self.mut
        L = cf['LINE']
        last = beat == self.FR - 1
        if beat == 0:
            self.head = dict(w=len(self.wf), i=len(self.inf), ofree=cf['OFIFO'] - len(self.of), ring=self.ring,
                             wd=i['wf_done'], idn=i['if_done'])
        self.now_done = (i['wf_done'], i['if_done'])
        flush = i['flush']
        if beat == 0:
            self.fl_cont = self.fl_prev
        if last:
            self.fl_prev = flush
        ld = i['ld'] if last and not flush else None
        if m == 'flush_first_cycle' and self.fl_cont:
            flush = 0                           # only the first cycle of the emptying empties
        if ld is None and last and not flush and m == 'pop_on_bubble' and i.get('ldx'):
            ld = i['ldx']
        store, terr = self.top.out()[1], self.top.out()[2]
        w0, i0, o0 = len(self.wf), len(self.inf), len(self.of)
        e0, g0 = self.err, self.rng
        entry, pw, pe = None, 0, 0
        if ld is not None:
            entry, pw, pe = self.token(ld)
        if last:
            self.prev = ld
        self.top.edge(beat, 0, i['in_w'], pw, pe)
        late = beat == 0 and self.fl_cont and not i['flush']    # the first edge after the emptying
        if late and m == 'flush_late_top':      # wrong: the top buffer is emptied on that edge, too
            self.top = TopBuf(self.C, self.FR, self.cf['TOPBUF'])
        if terr and m != 'top_err_ignored':
            self.err = 1
        # the output FIFO: the DMA takes a line, a STORE word comes in
        if i['of_pop']:
            del self.of[:L if m != 'of_pop_whole' else max(L, len(self.of))]
        if store is not None:
            if self.ring > 0 and m != 'ring_no_dec' and not (m == 'ring_dec_lost' and ld is not None and ld['store']):
                self.ring -= 1
            full_cnt = len(self.of) if m == 'of_full_after_pop' else o0
            if full_cnt + 2 * C > cf['OFIFO']:
                if m != 'of_overflow_ok':
                    self.err = 1
            else:
                self.of += store.to_bytes(2 * C, 'little')
        # the pushes of the DMA
        for fifo, key, c0, depth in ((self.wf, 'wf_push', w0, cf['FIFO']), (self.inf, 'if_push', i0, cf['IFIFO'])):
            if i[key] is not None:
                cnt = len(fifo) if m == 'wf_full_after_take' else c0
                if cnt + L > depth:
                    self.err = 1
                else:
                    fifo += i[key]
        if late and m == 'flush_late_fifo':     # wrong: the FIFOs are emptied on that edge, too
            self.wf, self.inf = bytearray(), bytearray()
            self.wpos = 0
        if last:
            h = self.head
            if m == 'ok_now':
                h = dict(w=len(self.wf), i=len(self.inf), ofree=cf['OFIFO'] - len(self.of), ring=self.ring,
                         wd=i['wf_done'], idn=i['if_done'])
            if m == 'ok_after_take':
                h = dict(h, w=h['w'] - (w0 - len(self.wf)) if len(self.wf) < w0 else h['w'])
            s = int(ld is not None and ld['store'])
            if m == 'store_on_bubble' and ld is None and not i['flush'] and i.get('ldx'):
                s = i['ldx']['store']
            if m == 'store_src0_only' and ld is not None and ld['src'] != SRC_NONE:
                s = 0
            ring = 0 if m == 'out_ok_no_ring' else h['ring']
            if m == 'out_ok_no_s':
                s = 0
            mar = 1 if m == 'out_ok_plus1' else 2
            self.ok = (int(h['w'] >= 16 * C or (h['wd'] and m != 'ok_no_done')),
                       int(h['i'] >= 8 * C or (h['idn'] and m != 'ok_no_done')),
                       int(h['ofree'] >= (ring + s + mar) * 2 * C))
            if ld is not None and ld['store'] and not (m == 'ring_inc_lost' and store is not None) and not (
                    m == 'store_src0_only' and ld['src'] != SRC_NONE):
                self.ring += 1
            if m == 'dly_plus1':
                self.pipe2 = getattr(self, 'pipe2', None)
                entry, self.pipe2 = self.pipe2, entry
            self.pipe = self.pipe[1:] + [entry]
        if (e0 or g0) and m != 'flags_not_frozen':
            self.err, self.rng = e0, g0         # the first flag stays alone until the loader is emptied
        elif self.err and m not in ('both_flags', 'flags_not_frozen'):
            self.rng = 0
        if flush:
            keep = (self.wf, self.inf) if m == 'push_in_flush_kept' else None
            self.clear(False)
            if keep and (i['wf_push'] is not None or i['if_push'] is not None):
                self.wf, self.inf = keep


LOADER_MUTANTS = (
    'take_cur', 'take_cross_zero', 'rng_as_err', 'err_as_rng', 'both_flags', 'flags_not_frozen', 'done_now', 'w0_word_flag', 'epop_lane0',
    'double_pop_no_e', 'double_pop_no_w', 'edst_ignored',
    'hdr_be', 'hdr_every_token', 'z_not_loaded', 'first_keeps_replay', 'first_keeps_ok', 'rewind_ignored', 'rewind_always',
    'replay_no_ok', 'replay_no_len', 'replay_cmax0', 'replay_z0',
    'wnan_f32b', 'wnan_replay_none', 'word_new_kbase', 'word_vmax', 'tkey_new_vmax', 'tkey_kbase', 'cexp_new_base',
    'cexp_frac', 'cexp_int8_cmax', 'cexp_k_24', 'const_split_16', 'const_ca_col1', 'load_be', 'hcol_no_clamp',
    'overlap_ok', 'notfull_ok', 'vmax_overwrite', 'vclr_ignored', 'kbase_fold', 'top_err_ignored',
    'of_pop_whole', 'of_line_no_pad', 'ring_no_dec', 'ring_inc_lost', 'ring_dec_lost', 'of_full_after_pop', 'of_overflow_ok',
    'wf_full_after_take',
    'ok_now', 'ok_after_take', 'ok_no_done', 'out_ok_no_ring', 'out_ok_no_s', 'out_ok_plus1', 'dly_plus1',
    'pop_on_bubble', 'push_in_flush_kept',
    'flush_keeps_fifo', 'flush_keeps_replay', 'flush_keeps_kbase', 'flush_keeps_vmax', 'flush_keeps_ring',
    'flush_keeps_err', 'flush_keeps_pipe', 'flush_keeps_ok', 'flush_keeps_top', 'flush_keeps_xpose',
    'rst_keeps_fifo', 'rst_keeps_replay', 'rst_keeps_kbase', 'rst_keeps_vmax', 'rst_keeps_ring',
    'rst_keeps_err', 'rst_keeps_pipe', 'rst_keeps_ok', 'rst_keeps_top', 'rst_keeps_xpose',
    'store_src0_only', 'store_on_bubble', 'w0pop_src_lim', 'epop_src_lim', 'load_rng_wdone', 'w_rng_idone',
    'flush_first_cycle', 'rewind_any', 'vclr_any', 'first_any', 'last_any', 'tkfirst_any', 'cexp_wrap16',
    'flush_late_top', 'flush_late_fifo', 'cexp_late_kbase', 'cexp_late_vmax',
    'x:first_keeps_n', 'x:load_before_swap', 'x:sel_word', 'x:sel_is_cnt', 'x:q_no_gate')


def loader_fields(cf):
    C, L = cf['C'], cf['LINE']
    RW = log2(C)
    f = [("rst", 1), ("beat", 2), ("flush", 1), ("ld_v", 1), ("ld_src", 3), ("ld_fmt", 3), ("ld_first", 1), ("ld_last", 1),
         ("ld_rewind", 1), ("ld_w0_pop", 1), ("ld_e_pop", 1), ("ld_e_dst", 1), ("ld_vmax_clr", 1), ("ld_tkey_sel", RW),
         ("ld_tkey_first", 1), ("ld_io", 2), ("ld_ca", 10), ("ld_store", 1),
         ("in_v", 1), ("in_kind", 2), ("in_data", C * 16),
         ("wf_push", 1), ("wf_line", L * 8), ("wf_done", 1), ("if_push", 1), ("if_line", L * 8), ("if_done", 1), ("of_pop", 1),
         ("col_v", 1)]
    f += [("col%d" % j, 19) for j in range(C)]
    f += [("wnan", 1), ("ld_w_ok", 1), ("ld_in_ok", 1), ("ld_out_ok", 1), ("ld_err", 1), ("ld_rng", 1),
          ("wf_cnt", 16), ("if_cnt", 16), ("of_cnt", 16), ("of_line", L * 8)]
    return f


LD_KEYS = ('src', 'fmt', 'first', 'last', 'rew', 'w0pop', 'epop', 'edst', 'vclr', 'tksel', 'tkfirst', 'io', 'ca', 'store')


def loader_run(cf, rec, name, mut=None):
    """rec: the inputs of every cycle of the fast clock -> the vector"""
    xm = None
    if mut and mut.startswith('x:'):
        xm, mut = mut[2:], None
    t = Loader(cf, mut)
    t.xp.mut = xm
    C, L, FR = cf['C'], cf['LINE'], cf['FR']
    note = ("SA_C %d, TTB_FR %d, TTB_LINE %d, LD_DLY %d, SA_FIFO_BYTES %d, SA_IFIFO_BYTES %d, SA_OFIFO_BYTES %d, "
            "SA_REPLAY_BYTES %d, SA_TOPBUF %d.  rst = 1: the reset, outputs not compared.  flush = 1: outputs not "
            "compared.  When ld_err or ld_rng of a record is 1, compare only ld_err and ld_rng.  Compare col<j> and "
            "wnan only when col_v is 1."
            % (C, FR, L, cf['DLY'], cf['FIFO'], cf['IFIFO'], cf['OFIFO'], cf['REPLAY'], cf['TOPBUF']))
    v = Vec(name, loader_fields(cf), note)
    nf = len(v.fields)
    for i in rec:
        if i['rst']:
            if i['beat'] == 0:
                t.reset()
            v.add(*([1, i['beat']] + [0] * (nf - 2)))
            continue
        o = t.out()
        ld = i['ld'] or i.get('ldx') or LD0
        w = i['in_w']
        dead = o['err'] or o['rng']
        vals = [0, i['beat'], i['flush'], int(i['ld'] is not None)] + [ld[k] for k in LD_KEYS]
        vals += [int(w is not None), w[0] if w else 0, w[1] if w else 0]
        for key, dn in (('wf_push', 'wf_done'), ('if_push', 'if_done')):
            vals += [int(i[key] is not None), int.from_bytes(i[key] or b'', 'little'), i[dn]]
        vals += [i['of_pop']]
        if i['flush']:
            vals += [0] * (1 + C + 10)
        elif dead:
            vals += [0] * (1 + C + 4) + [o['err'], o['rng'], 0, 0, 0, 0]
        else:
            cv = o['col_v']
            vals += [cv] + [c if cv else 0 for c in o['col']] + [o['wnan'] if cv else 0, o['w_ok'], o['in_ok'], o['out_ok'],
                                                               0, 0, o['wf_cnt'], o['if_cnt'], o['of_cnt'],
                                                               int.from_bytes(o['of_line'], 'little')]
        v.add(*vals)
        t.edge(i['beat'], i)
    return v


def f16(x):
    return struct.unpack('<H', struct.pack('<e', x))[0]


def f32(x):
    return struct.unpack('<I', struct.pack('<f', x))[0]


class LDrv:
    """Makes the inputs of a loader, one cycle of the array clock at a time, and follows the state with a model.

    The streams of the weights and of the input are whole lines; when the last line of a stream was pushed, the end
    of the stream (wf_done, if_done) is given, as the DMA does.
    """

    def __init__(self, cf, rng):
        self.cf, self.rng = cf, rng
        self.C, self.FR, self.L = cf['C'], cf['FR'], cf['LINE']
        self.NL = 1 if self.FR == 1 else 2
        self.rec = []
        self.t = Loader(cf)                     # follows the inputs (to know the counts and the flags)
        self.wq, self.iq = bytearray(), bytearray()     # lines that the DMA has not pushed yet
        self.ws, self.isb = bytearray(), bytearray()    # the streams of the script
        self.wend = self.iend = False           # the stream ends when its queue is empty
        self.wdone = self.idone = 0             # the ends given by hand
        self.auto = True
        self.hold = False                       # the automatic DMA takes no line of the output
        self.script = []
        self.bub = 0.15

    # ---- one cycle of the array clock
    def cyc(self, ld=None, arr=None, flush=0, wpush=None, ipush=None, opop=None, rst=0, ldx=None):
        """arr: {beat: (kind, data)}; wpush, ipush, opop: sets of beats (None: the automatic DMA)"""
        FR, L, t = self.FR, self.L, self.t
        if rst:
            for b in range(FR):
                self.rec.append(dict(rst=1, beat=b))
            t.reset()
            return
        if ld is not None:
            # the flags that have no meaning on this token get any value
            g, r = ld, self.rng
            ld = dict(LD0, **ld)
            src = ld['src']
            free = {}
            if src in (SRC_NONE, SRC_WORD, SRC_TKEY, SRC_CONST, SRC_LOAD):
                free['fmt'] = r.randrange(8)
            if src != SRC_DRAM:
                free['first'], free['last'] = r.getrandbits(1), r.getrandbits(1)
            if src != SRC_REPLAY:
                free['rew'] = r.getrandbits(1)
            if not ld['epop']:
                free['edst'] = r.getrandbits(1)
            if not (ld['epop'] and ld['edst']):
                free['vclr'] = r.getrandbits(1)
            if src != SRC_TKEY:
                free['tkfirst'], free['tksel'] = r.getrandbits(1), r.randrange(self.C)
            if src != SRC_CONST:
                free['ca'] = r.getrandbits(10)
            for key, val in free.items():
                if key not in g:
                    ld[key] = val
        for b in range(FR):
            i = dict(rst=0, beat=b, flush=flush, ld=ld, ldx=ldx, in_w=(arr or {}).get(b), wf_push=None, if_push=None,
                     wf_done=int(self.wdone or (self.wend and not self.wq)),
                     if_done=int(self.idone or (self.iend and not self.iq)), of_pop=0)
            for key, q, fifo, depth, sel in (('wf_push', self.wq, t.wf, self.cf['FIFO'], wpush),
                                             ('if_push', self.iq, t.inf, self.cf['IFIFO'], ipush)):
                if sel is None:
                    go = self.auto and len(q) >= L and len(fifo) + L <= depth and not flush and self.rng.random() < 0.7
                else:
                    go = b in sel
                if go:
                    i[key] = bytes(q[:L]) + bytes(L - min(L, len(q)))
                    del q[:L]
            if opop is None:
                i['of_pop'] = int(self.auto and not self.hold and len(t.of) >= L and not flush and self.rng.random() < 0.5)
            else:
                i['of_pop'] = int(b in opop)
            self.rec.append(i)
            t.edge(b, i)

    def idle(self, n=1, **kw):
        for _ in range(n):
            self.cyc(**kw)

    @property
    def dead(self):
        return self.t.err or self.t.rng

    def job(self):
        """the loader is emptied; the streams start again"""
        self.wq, self.iq, self.ws, self.isb = bytearray(), bytearray(), bytearray(), bytearray()
        self.wend = self.iend = False
        self.wdone = self.idone = 0
        self.script = []
        self.idle(1, flush=1)
        self.idle(1)

    def recover(self):
        """after an error: bubbles, then the loader is emptied"""
        assert self.dead, "an error was expected"
        self.idle(2)
        self.job()

    # ---- values
    def weights(self, fmt, n, special=0.0):
        """a group of n tokens: the header and the weights as bytes"""
        C, r = self.C, self.rng
        nb = NB[fmt]
        cols = [[] for _ in range(C)]
        raw = []
        for _ in range(n):
            for j in range(C):
                x = r.random()
                if fmt < 2:
                    w = r.getrandbits(8) if x > special else r.choice((0, 127, 128, 255))
                elif fmt == 2:
                    w = r.getrandbits(16) if x > special else r.choice((0x7C00, 0xFC00, 0x7E00, 0, 0x8000, 1, 0x03FF, 0x0400, 0x7BFF))
                elif fmt == 3:
                    w = r.getrandbits(16) if x > special else r.choice((0x7F80, 0xFF80, 0x7FC0, 0, 0x8000, 1, 0x007F, 0x0080, 0x7F7F))
                else:
                    w = r.getrandbits(32) if x > special else r.choice((0x7F800000, 0xFF800000, 0x7FC00000, 0, 0x80000000, 1,
                                                                         0x007FFFFF, 0x00800000, 0x7F7FFFFF, 0x00000FFF))
                    if x > special and r.random() < 0.5:        # exponents close to each other
                        w = (w & 0x807FFFFF) | (r.randrange(100, 140) << 23)
                cols[j].append(w)
                raw.append(w.to_bytes(nb, 'little'))
        hdr = b''
        for j in range(C):
            ex = []
            for w in cols[j]:
                if fmt == 2:
                    e, f = (w >> 10) & 31, w & 1023
                    if e != 31 and (e or f):
                        ex.append(e - 15 if e else -14)
                elif fmt >= 3:
                    ww = w << 16 if fmt == 3 else w
                    e, f = (ww >> 23) & 255, ww & 0x7FFFFF
                    if e != 255 and (e or f):
                        ex.append(e - 127 if e else -126)
            cm = max(ex) if ex else 0
            if fmt >= 2 and r.random() < 0.15:
                cm += r.choice((1, 3, 62, 63, 64, 200))
            if fmt < 2:
                cm = r.randrange(-5, 6)
            hdr += cm.to_bytes(2, 'little', signed=True)
        if fmt < 2:
            hdr += bytes(r.choice((r.getrandbits(8), 0, 127, 128, 255)) for _ in range(C))
        return hdr, b''.join(raw)

    def word(self, vals=None):
        C, r = self.C, self.rng
        if vals is None:
            vals = [r.choice((r.getrandbits(16), r.getrandbits(16), f16(r.uniform(-4, 4)), 0, 0x8000, 0x7C00, 0x0001, 0x7FFF))
                    for _ in range(C)]
        return sum((v & 0xFFFF) << (16 * j) for j, v in enumerate(vals))

    def expw(self, vals=None):
        r = self.rng
        return sum(((r.getrandbits(11) << 5) | v) << (16 * j)
                   for j, v in enumerate([r.randrange(32) for _ in range(self.C)] if vals is None else vals))

    # ---- the script: tokens that wait for ld_*_ok as the sequencer does
    def S(self, ld=None, need=None, arr=None):
        self.script.append((ld, need, arr))

    def group(self, fmt, n, special=0.0, last=True, **kw):
        hdr, raw = self.weights(fmt, n, special)
        self.ws += hdr + raw
        for k in range(n):
            self.S(dict(src=SRC_DRAM, fmt=fmt, first=int(k == 0), last=int(last and k == n - 1), **kw), 'w')

    def replay(self, fmt, n, rew=True):
        for k in range(n):
            self.S(dict(src=SRC_REPLAY, fmt=fmt, rew=int(rew and k == 0)))

    def cexp(self, fmt, **kw):
        self.S(dict(src=SRC_CEXP, fmt=fmt, **kw))

    def const(self, ca, val=None, **kw):
        self.ws += (self.rng.getrandbits(32) if val is None else val).to_bytes(4, 'little')
        self.S(dict(src=SRC_CONST, ca=ca, **kw), 'w')

    def load(self, vals=None, **kw):
        self.isb += (self.word(vals)).to_bytes(2 * self.C, 'little')
        self.S(dict(src=SRC_LOAD, **kw), 'i')

    def arrive(self, kind, data=None, ld=None, beat=None):
        """a word arrives on its lane in a cycle (with a token, if given)"""
        if data is None:
            data = self.expw() if kind == K_EXP else self.word()
        if beat is None:
            beat = 0 if kind == K_DATA else self.NL - 1
        self.S(ld, None, {beat: (kind, data)})

    def kset(self, vals=None):
        """an exponent word arrives and becomes the base of K"""
        self.arrive(K_EXP, self.expw(vals))
        self.S(dict(epop=1, edst=0))

    def vfold(self, vals=None, clr=1):
        self.arrive(K_EXP, self.expw(vals))
        self.S(dict(epop=1, edst=1, vclr=clr))

    def xfill(self, n=None):
        """data words arrive and are loaded into the transposer"""
        for k in range(self.C if n is None else n):
            self.arrive(K_DATA)
            self.S(dict(w0pop=1))

    def tkeys(self, first=1, n=None):
        for s in range(self.C if n is None else n):
            self.S(dict(src=SRC_TKEY, tkfirst=int(first and s == 0), tksel=s))

    def store(self, n=1):
        """a STORE read is given when ld_out_ok allows it; the word arrives two cycles later"""
        for k in range(n):
            self.S(dict(store=1), 'o')
            self.S()
            self.arrive(K_STORE)

    def run(self, end=True, expect=None):
        """runs the script.  end: the streams end after their last line.  expect: 'err', 'rng' or None.

        The streams are whole lines: a script that is to end well gets constants and input tokens at its end until
        its streams fill their last lines; a script that is to end with an error gets bytes of any value.
        """
        r, L = self.rng, self.L
        if expect:
            self.ws += bytes(r.getrandbits(8) for _ in range(-len(self.ws) % L))
            self.isb += bytes(r.getrandbits(8) for _ in range(-len(self.isb) % L))
        else:
            while len(self.ws) % L:
                self.const(r.getrandbits(10))
            while len(self.isb) % L:
                self.load()
        self.wq += self.ws
        self.iq += self.isb
        self.ws, self.isb = bytearray(), bytearray()
        self.wend = self.iend = end
        ok = dict(w=0, i=1, o=2)
        for ld, need, arr in self.script:
            n = 0
            while True:
                wait = need in ok and not self.t.ok[ok[need]]
                if wait and need != 'o' and not (self.wq if need == 'w' else self.iq) and n >= 3:
                    wait = False                # every line is in and the end is not given: the token is given anyway
                if not wait and (need == 'now' or r.random() >= self.bub):
                    break
                assert n < 400, "ld_*_ok does not come"
                ldx = dict(LD0, src=r.randrange(8), fmt=r.randrange(6), first=1, last=1, rew=1, w0pop=1, epop=1, edst=1,
                           vclr=1, tkfirst=1, store=1, ca=r.getrandbits(10), tksel=r.randrange(self.C)) if r.random() < 0.3 else None
                self.cyc(arr=arr, ldx=ldx)
                arr = None
                n += 1
            assert not self.dead, "an error before the end of the script (token %d of %d)" % (self.script.index((ld, need, arr)), len(self.script))
            self.cyc(ld=ld, arr=arr)
        self.script = []
        self.idle(self.cf['DLY'] + 2)
        if expect:
            assert (self.t.rng and not self.t.err) if expect == 'rng' else self.t.err, "the script ends without " + expect
            self.recover()
        else:
            assert not self.dead, "an error at the end of the script"


def loader_directed(D):
    C, FR, L, NL, r = D.C, D.FR, D.L, D.NL, D.rng
    cf = D.cf
    sb = NL - 1
    D.cyc(rst=1)
    D.idle(2)
    # ---- the weights: every format; the header, the zero points, the values of the columns for DRN
    for fmt in (0, 1, 2, 3, 4):
        f2 = 5 if fmt == 4 else fmt
        D.group(fmt, 4, special=0.3)
        D.cexp(fmt)
        D.S()
        D.replay(f2, 4)
        D.cexp(f2)
        D.replay(fmt, 2)
        D.replay(fmt, 2, rew=False)             # goes on from the position
        D.replay(f2, 1)                         # and back to the head
    D.group(2, 3, special=1.0)                  # only special values
    D.group(4, 3, special=1.0)
    D.replay(5, 3)
    D.group(0, 3, special=1.0)
    D.group(1, 3, special=1.0)
    D.cexp(1)
    D.group(1, 1)                               # a group of one token
    D.replay(1, 1)
    D.group(3, 3)
    D.replay(3, 3)
    for ca, val in ((0, None), (1, 0xFFFFFFFF), (513, 0x00080000), (1023, 0x0007FFFF), (0x2AA, None), (0x155, 0), (600, None)):
        D.const(ca, val)
    D.replay(3, 3)                              # a constant does not touch the store
    D.cexp(3)
    D.run()
    # a group that is not closed (no last): REPLAY is refused
    D.job()
    D.group(2, 3, last=False)
    D.replay(2, 1)
    D.run(expect='err')
    # REPLAY past the end of the group
    D.group(3, 3)
    D.replay(3, 3)
    D.replay(3, 1, rew=False)
    D.run(expect='err')
    # REPLAY with the size of another format: eight tokens of 1 byte read a group of two tokens of 4 bytes, not a ninth
    D.group(0, 1)
    D.group(4, 2)
    D.replay(0, 8)
    D.replay(0, 1, rew=False)
    D.run(expect='err')
    # REPLAY after the loader was emptied; after the reset
    D.group(0, 3)
    D.run()
    D.job()
    D.replay(0, 1)
    D.run(expect='err')
    D.group(0, 3)
    D.run()
    D.cyc(rst=1)
    D.idle(1)
    D.replay(0, 1)
    D.run(expect='err')
    # a new group empties the store: REPLAY of the old group in the middle of the new one
    D.group(2, 3)
    D.group(2, 2, last=False)
    D.replay(2, 1)
    D.run(expect='err')
    # the store is exactly full, then one token more
    n = cf['REPLAY'] // (4 * C)
    D.group(4, n)
    D.replay(5, n)
    D.cexp(4)
    D.group(4, n + 1)
    D.run(expect='err')
    # ---- the takes of the weights and the count, with the pushes given by hand
    D.auto = False

    def line(junk=True):
        return bytes(r.getrandbits(8) for _ in range(L)) if junk else bytes(L)

    def push(b, data=None, **kw):
        D.wq += line() if data is None else data
        D.cyc(wpush={b}, **kw)

    def drain(unit=4):
        """takes constants until less than unit bytes are left"""
        while len(D.t.wf) >= max(unit, 4):
            D.cyc(ld=dict(src=SRC_CONST, ca=1))
    # a group whose takes cross the ends of the lines; a line pushed in every beat
    hdr, raw = D.weights(4, 5)
    stream = hdr + raw + line()
    for k in range(0, len(stream) - L + 1, L):
        push((k // L) % FR, stream[k:k + L])
    D.idle(1)
    for k in range(5):
        D.cyc(ld=dict(src=SRC_DRAM, fmt=4, first=int(k == 0), last=int(k == 4)))
    D.replay(5, 5)
    D.run(end=False)
    drain()
    # bytes pushed with the last edge of the cycle before are there; bytes pushed in the cycle of the take are not
    push(FR - 1)
    D.cyc(ld=dict(src=SRC_CONST, ca=5))
    drain()
    for b in range(FR - 1):
        push(b, ld=dict(src=SRC_CONST, ca=6))
        D.recover()
    # the header is there and the weights are not: nothing is taken
    hdr, raw = D.weights(4, 1)
    if len(hdr + raw) > L:
        push(0, (hdr + raw)[:L])
        D.idle(1)
        D.cyc(ld=dict(src=SRC_DRAM, fmt=4, first=1))
        D.recover()
    else:
        push(0)
        drain(4 * C)
        while len(D.t.wf) > 2 * C:
            D.cyc(ld=dict(src=SRC_CONST, ca=1))
        D.cyc(ld=dict(src=SRC_DRAM, fmt=4, first=1))
        D.recover()
    # the same past the end of the stream: ld_rng; the end is given at the head of the cycle of the take, or after it
    for when in (0, 1, 2):
        push(0)
        drain(4 * C)
        if when == 0:
            D.wdone = 1
            D.cyc(ld=dict(src=SRC_DRAM, fmt=2, first=1))            # the end is there at the head of the cycle
            assert D.t.rng and not D.t.err
        elif when == 1 and FR > 1:
            D.cyc(ld=dict(src=SRC_DRAM, fmt=2, first=1))
            for k in range(1, FR):
                D.rec[-k]['wf_done'] = 1                             # the end comes after the head of the cycle: ld_err
            D.refollow()
            assert D.t.err
        else:
            D.cyc(ld=dict(src=SRC_DRAM, fmt=2, first=1))            # no end: ld_err
            assert D.t.err
        D.recover()
    # a constant at the end of the stream: the last four bytes are taken, the next take is past the end
    push(0)
    D.wdone = 1
    D.idle(2)
    for k in range(L // 4):
        D.cyc(ld=dict(src=SRC_CONST, ca=k))
    D.idle(2)
    assert not D.dead
    D.cyc(ld=dict(src=SRC_CONST, ca=1))
    assert D.t.rng and not D.t.err
    D.recover()
    # ld_w_ok: the level, the count of the head of the cycle before, the takes, the end of the stream
    D.idle(3)
    for k in range((16 * C + L - 1) // L + 1):
        push(r.randrange(FR))
        D.idle(3)
    D.cyc(ld=dict(src=SRC_CONST, ca=0))
    D.idle(3)
    while len(D.t.wf) >= 16 * C:                # the takes bring the count under the level
        D.cyc(ld=dict(src=SRC_CONST, ca=0))
    D.idle(3)
    push(FR - 1)                                # over the level again, with a take in the next cycle
    D.cyc(ld=dict(src=SRC_CONST, ca=0))
    D.idle(3)
    drain(16 * C)
    D.idle(2)
    D.wdone = 1                                 # under the level, with the end of the stream
    D.idle(3)
    D.wdone = 0
    D.idle(3)
    D.job()
    D.idle(2)
    # a push into a full FIFO; with the edge of a take (the room is counted before the take)
    for k in range(cf['FIFO'] // L):
        push(k % FR)
    D.idle(1)
    push(FR - 1, ld=dict(src=SRC_CONST, ca=0))
    D.recover()
    for k in range(cf['FIFO'] // L):            # the take of the same edge makes the room: the room is counted before it
        push(0)
    D.idle(1)
    for k in range(L // 4 - 1):
        D.cyc(ld=dict(src=SRC_CONST, ca=k))
    push(FR - 1, ld=dict(src=SRC_CONST, ca=0))
    D.recover()
    for k in range(cf['FIFO'] // L):
        push(0)
    D.idle(1)
    for k in range(L // 4):
        D.cyc(ld=dict(src=SRC_CONST, ca=k))
    push(0)                                     # room again: a line goes in
    D.idle(2)
    assert not D.dead
    push(0)
    D.recover()
    # ---- the input: LOAD, ld_in_ok, the end
    D.auto = True
    for k in range(3 * L // (2 * C) + 5):
        D.load()
    D.load([0xFFFF, 0, 0x8000, 0x0001] * (C // 4))
    D.run()
    assert not D.iq and not D.t.inf
    D.S(dict(src=SRC_LOAD))                     # past the end
    D.run(expect='rng')
    # ld_rng, then the condition of ld_err: the first flag stays alone; the other way round; both with one token
    D.auto = False
    D.wdone = D.idone = 1
    D.idle(2)
    D.cyc(ld=dict(src=SRC_CONST, ca=1))
    D.idle(2)
    assert D.t.rng and not D.t.err
    D.cyc(ld=dict(epop=1))
    D.idle(2)
    assert D.t.rng and not D.t.err
    D.recover()
    D.wdone = D.idone = 1
    D.idle(2)
    D.cyc(ld=dict(epop=1))
    D.idle(2)
    D.cyc(ld=dict(src=SRC_LOAD))
    D.idle(2)
    assert D.t.err and not D.t.rng
    D.recover()
    D.wdone = D.idone = 1
    D.idle(2)
    D.cyc(ld=dict(src=SRC_LOAD, epop=1))
    D.idle(2)
    assert D.t.err and not D.t.rng
    D.recover()
    D.wdone = D.idone = 0
    D.auto = True
    D.auto = False
    D.idle(2)
    D.cyc(ld=dict(src=SRC_LOAD))                # empty and no end: ld_err
    D.recover()
    for b in range(FR - 1):                     # came in the cycle of the take: refused
        D.iq += line()
        D.cyc(ipush={b}, ld=dict(src=SRC_LOAD))
        D.recover()
    D.iq += line()
    D.cyc(ipush={FR - 1})                       # with the last edge of the cycle before: taken
    D.cyc(ld=dict(src=SRC_LOAD))
    D.idle(2)
    assert not D.dead
    for k in range((8 * C + L - 1) // L + 1):   # ld_in_ok: the level
        D.iq += line()
        D.cyc(ipush={r.randrange(FR)})
        D.idle(3)
    while len(D.t.inf) >= 8 * C:
        D.cyc(ld=dict(src=SRC_LOAD))
    D.idle(3)
    D.idone = 1
    D.idle(3)
    D.idone = 0
    D.job()
    for k in range(cf['IFIFO'] // L + 1):
        D.iq += line()
        D.cyc(ipush={0})                        # one line too many
    D.recover()
    D.auto = True
    # ---- the base of K and WORD
    D.arrive(K_DATA)
    D.S(dict(src=SRC_WORD, w0pop=1))            # the base is 1 after the loader was emptied
    D.cexp(6)
    D.cexp(7)
    D.kset([31] * C)
    D.arrive(K_DATA, D.word([0x7BFF, 0x0001, 0x8000, 0x7C00] * (C // 4)))
    D.S(dict(src=SRC_WORD, w0pop=1))
    D.cexp(6)
    D.kset(list(range(C)))
    D.arrive(K_DATA)
    D.S(dict(src=SRC_WORD))                     # WORD takes the word without the flag, too
    D.cexp(6)
    D.kset([(5 * j + 3) % 32 for j in range(C)])
    D.arrive(K_DATA, D.word([f16(1.0)] * C))
    D.S(dict(src=SRC_WORD, w0pop=1))            # every column has its own base
    D.cexp(6)
    # a new base with the token of a WORD or of the value of the columns: the token uses the old base
    D.arrive(K_DATA, D.word([0x3C00] * C))
    if NL == 2:
        D.arrive(K_DATA, D.word([0x3C00] * C))
        D.arrive(K_EXP, D.expw([20] * C))
        D.S(dict(src=SRC_WORD, w0pop=1, epop=1, edst=0))
    else:
        D.S(dict(src=SRC_WORD, w0pop=1))
        D.arrive(K_EXP, D.expw([20] * C))
        D.S(dict(epop=1, edst=0))
        D.arrive(K_DATA, D.word([0x3C00] * C))
    D.S(dict(src=SRC_WORD, w0pop=1))
    D.arrive(K_EXP, D.expw([3] * C))
    D.S(dict(src=SRC_CEXP, fmt=6, epop=1, edst=0))
    D.cexp(6)
    # the base smaller than the exponent of a value: the shift stops at 0
    D.kset([1] * C)
    D.arrive(K_DATA, D.word([0x7BFF, 0x0400] * (C // 2)))
    D.S(dict(src=SRC_WORD, w0pop=1))
    if FR > 1:                                  # a word that arrives in the cycle of its take (not with one clock)
        D.S(dict(src=SRC_WORD, w0pop=1), 'now', {0: (K_DATA, D.word())})
    # ---- the largest of V, the transposer and TKEY
    D.tkeys(first=0, n=2)                       # no plane yet: zeros
    D.vfold([5] * C)
    D.vfold([9] + [2] * (C - 1), clr=0)
    D.vfold([7] * C, clr=0)
    D.cexp(7)
    D.xfill()
    D.tkeys()
    D.vfold([1] * (C - 1) + [30], clr=1)
    D.cexp(7)
    D.tkeys(first=0)
    D.vfold([4] * C, clr=1)                     # clr: the old value is dropped
    D.cexp(7)
    D.vfold([0] * C, clr=0)                     # a field of 0 does not lower it
    D.cexp(7)
    D.vfold([0] * C, clr=1)                     # cleared to 1; the field 0 is smaller than 1
    D.cexp(7)
    D.vfold([0, 2] + [0] * (C - 2), clr=1)
    D.cexp(7)
    # a new largest with the token of TKEY and of the value of the columns: the old value
    for k in range(C):                          # a plane of values with small exponents
        D.arrive(K_DATA, D.word([0x3C00 + 0x400 * ((j + k) % 3) + j for j in range(C)]))
        D.S(dict(w0pop=1))
    D.arrive(K_EXP, D.expw([25] * C))
    D.S(dict(src=SRC_TKEY, tkfirst=1, tksel=1, epop=1, edst=1, vclr=1))
    D.tkeys(first=0, n=2)
    D.arrive(K_EXP, D.expw([2] * C))
    D.S(dict(src=SRC_CEXP, fmt=7, epop=1, edst=1, vclr=0))
    D.cexp(7)
    # the base of K is not folded; the largest of V and the base of K are two things
    D.kset([6] * C)
    D.kset([2] * C)
    D.cexp(6)
    D.cexp(7)
    D.arrive(K_DATA, D.word([f16(1.0)] * C))
    D.S(dict(src=SRC_WORD, w0pop=1))
    D.tkeys(first=0, n=1)
    # the second plane is loaded while the first one is read
    D.xfill()
    for s in range(C):
        D.arrive(K_DATA)
        D.S(dict(src=SRC_TKEY, tkfirst=int(s == 0), tksel=s, w0pop=1))
    D.tkeys()
    # the same; the column that is read is not the count of the loads
    D.xfill()
    for s in range(C):
        D.arrive(K_DATA)
        D.S(dict(src=SRC_TKEY, tkfirst=int(s == 0), tksel=C - 1 - s, w0pop=1))
    D.tkeys()
    # the load with the token that turns the planes goes into the new plane
    D.xfill()
    D.arrive(K_DATA)
    D.S(dict(src=SRC_TKEY, tkfirst=1, tksel=0, w0pop=1))
    D.xfill(C - 1)
    D.tkeys()
    # the flag to turn the planes with another source: nothing
    D.xfill()
    D.S(dict(src=SRC_NONE, tkfirst=1))
    D.S(dict(src=SRC_CEXP, fmt=7, tkfirst=1))
    D.S(dict(src=SRC_TKEY, tksel=1))
    D.tkeys()
    D.run()
    # the planes overlap: a load into a full plane
    D.xfill()
    D.arrive(K_DATA)
    D.S(dict(w0pop=1))
    D.run(expect='err')
    # the planes are turned before the plane is full: C - 1 words; the C-th word with the same token
    D.xfill(C - 1)
    D.S(dict(src=SRC_TKEY, tkfirst=1, tksel=0))
    D.run(expect='err')
    D.xfill(C - 1)
    D.arrive(K_DATA)
    D.S(dict(src=SRC_TKEY, tkfirst=1, tksel=0, w0pop=1))
    D.run(expect='err')
    # ---- the takes from the top buffer that are wrong
    D.S(dict(src=SRC_WORD, w0pop=1))            # empty
    D.run(expect='err')
    D.S(dict(epop=1))
    D.run(expect='err')
    D.S(dict(w0pop=1))
    D.run(expect='err')
    if NL == 1:
        D.arrive(K_EXP)
        D.S(dict(w0pop=1))                      # the kind is wrong
        D.run(expect='err')
        D.arrive(K_DATA)
        D.S(dict(epop=1))
        D.run(expect='err')
        D.arrive(K_DATA)
        D.arrive(K_EXP)
        D.S(dict(src=SRC_WORD, w0pop=1, epop=1))                    # two takes with one lane
        D.run(expect='err')
        D.S(dict(src=SRC_WORD, w0pop=1), 'now', {0: (K_DATA, D.word())})    # arrives with the edge of the take
        D.run(expect='err')
    else:
        D.arrive(K_DATA)
        D.S(dict(src=SRC_WORD, w0pop=1, epop=1))                    # the data word is there, the exponent word is not
        D.run(expect='err')
        D.arrive(K_EXP)
        D.S(dict(src=SRC_WORD, w0pop=1, epop=1, edst=1))            # the exponent word is there, the data word is not
        D.run(expect='err')
        D.arrive(K_EXP)
        D.S(dict(w0pop=1, epop=1, edst=0))                           # the same with a load of the transposer
        D.run(expect='err')
        D.arrive(K_DATA)
        D.arrive(K_EXP)
        D.S(dict(src=SRC_WORD, w0pop=1, epop=1, edst=0))            # both there: two takes with one token
        D.cexp(6)
        D.arrive(K_DATA)
        D.S(dict(src=SRC_WORD, w0pop=1))
        D.arrive(K_EXP)
        D.S(dict(epop=1, edst=0))
        D.cexp(6)
        D.arrive(K_DATA)
        D.arrive(K_EXP)
        D.S(dict(w0pop=1, epop=1, edst=1, vclr=1))                   # the same with a load of the transposer
        D.cexp(7)
        D.arrive(K_EXP)
        D.S(dict(epop=1, edst=0))
        D.cexp(6)
        D.run()
    # a word that the top buffer refuses (a STORE word in a wrong beat, a word in a beat without a lane)
    if FR > 1:
        D.cyc(arr={0: (K_STORE, D.word())})
        D.idle(2)
        D.recover()
    if FR == 4:
        D.cyc(arr={2: (K_DATA, D.word())})
        D.idle(2)
        D.recover()
    # the top buffer overflows
    for k in range(cf['TOPBUF'] + 1):
        D.cyc(arr={0: (K_DATA, D.word())})
    D.idle(2)
    D.recover()
    # ---- STORE and the output, with the takes of the DMA given by hand
    D.auto = False

    def sto(n=1, tok=True, pop_edge=False):
        """a STORE word: its token, the word two cycles later; pop_edge: the DMA takes a line with the edge at which it goes in"""
        for k in range(n):
            if tok:
                D.cyc(ld=dict(store=1), opop=set())
                D.cyc(opop=set())
            if pop_edge and sb + 1 < FR:
                D.cyc(arr={sb: (K_STORE, D.word())}, opop={sb + 1})
            else:
                D.cyc(arr={sb: (K_STORE, D.word())}, opop=set())
                if pop_edge:
                    D.cyc(opop={0})
    D.idle(3, opop=set())
    sto(1)
    D.idle(2, opop=set())
    nw = L // (2 * C)
    sto(nw - 1)
    D.cyc(opop={0})                             # exactly one line
    D.idle(2, opop=set())
    sto(1)
    D.cyc(opop={FR - 1})                        # less than a line: the rest, filled with zeros
    D.idle(2, opop=set())
    D.cyc(opop={0})                             # nothing there
    D.idle(2, opop=set())
    sto(nw)
    sto(1, pop_edge=True)                       # a word goes in with the edge at which the DMA takes a line
    D.idle(2, opop=set())
    D.cyc(opop={0})
    D.idle(2, opop=set())
    # ld_out_ok: the words on their way and the room
    tot = cf['OFIFO'] // (2 * C)
    for k in range(tot):
        D.cyc(ld=dict(store=1), opop=set())
        D.cyc(opop=set())
    D.idle(2, opop=set())
    for k in range(tot):
        D.cyc(arr={sb: (K_STORE, D.word())}, opop=set())
        D.cyc(opop=set())
    D.idle(2, opop=set())
    for k in range(cf['OFIFO'] // L):
        D.cyc(opop={0})
        D.idle(2, opop=set())
    # the token of a STORE counts from the next cycle on; tokens in cycles that follow each other
    for k in range(tot - 4):
        D.cyc(ld=dict(store=1), opop=set())
    D.idle(3, opop=set())
    D.cyc(ld=dict(store=1), opop=set())
    D.cyc(ld=dict(store=1), opop=set())
    D.idle(3, opop=set())
    D.cyc(ldx=dict(LD0, store=1), opop=set())   # ld_store in a cycle without a token does not count
    D.idle(2, opop=set())
    for k in range(tot - 2):
        D.cyc(arr={sb: (K_STORE, D.word())}, opop=set())
    D.idle(3, opop=set())
    for k in range(cf['OFIFO'] // L):
        D.cyc(opop={0})
    D.idle(3, opop=set())
    assert not D.dead
    # a STORE word with no token before it: the count of the words on their way stays 0
    sto(1, tok=False)
    D.idle(3, opop=set())
    D.cyc(opop={0})
    D.idle(2, opop=set())
    # the output FIFO is full: a word more; with the edge of a take of the DMA (the room is counted before the take)
    sto(tot)
    assert not D.dead
    sto(1)
    D.idle(2, opop=set())
    D.recover()
    sto(tot)
    sto(1, pop_edge=True)
    D.idle(2, opop=set())
    D.recover()
    # a token of a STORE and a STORE word that goes in, with the same edge (with one clock)
    for pre in (tot - 3, tot - 4):
        D.job()
        sto(pre, tok=False)
        D.cyc(ld=dict(store=1), opop=set())
        D.cyc(opop=set())
        D.cyc(arr={sb: (K_STORE, D.word())}, opop=set())
        D.cyc(ld=dict(store=1), opop=set())
        D.idle(3, opop=set())
        D.cyc(arr={sb: (K_STORE, D.word())}, opop=set())
        D.idle(3, opop=set())
        assert not D.dead
    D.job()
    # ---- flags on tokens on which they have no meaning do nothing
    D.auto = True
    D.group(2, 4)
    D.replay(2, 2)
    D.S(dict(rew=1, first=1, last=0, vclr=1))
    D.cexp(2, rew=1, first=1, last=0)
    D.const(5, rew=1, first=1, last=0)
    D.load(rew=1, first=1, last=0)
    D.arrive(K_DATA)
    D.S(dict(src=SRC_WORD, rew=1, first=1, last=0))
    D.replay(2, 1, rew=False)                   # goes on from the position: the third token of the group
    D.cexp(2)
    D.vfold([20] * C)
    D.S(dict(vclr=1))                           # nothing is taken: the largest of V stays
    D.cexp(7)
    D.arrive(K_EXP, D.expw([3] * C))
    D.S(dict(epop=1, edst=0, vclr=1))           # the word goes to the bases of K: the largest of V stays
    D.cexp(7)
    D.cexp(6)
    D.group(2, 4)
    D.replay(2, 2)
    D.group(3, 4, rew=1)                        # DRAM with the flag of the head: the position stays
    D.replay(3, 1, rew=False)
    D.run()
    D.job()
    D.group(2, 3, last=False)                   # a group that is not closed; the flag of the last on other tokens
    D.S(dict(last=1, first=0))
    D.cexp(2, last=1, first=0)
    D.const(9, last=1, first=0)
    D.S(dict(src=SRC_REPLAY, fmt=2, rew=1, last=1))
    D.run(expect='err')
    # the column exponents at the ends of their 16 bits (in the header of a group of INT8): the value of the columns
    # keeps its sign in 19 bits
    for cm in (-32768, 32767):
        D.ws += cm.to_bytes(2, 'little', signed=True) * C + bytes(r.getrandbits(8) for _ in range(C + 3 * C))
        for k in range(3):
            D.S(dict(src=SRC_DRAM, fmt=0, first=int(k == 0), last=int(k == 2)), 'w')
        D.cexp(2)
        D.cexp(3)
        D.cexp(4)
        D.cexp(0)
    # ---- the takes of the top buffer and the STORE reads ride on tokens of every source
    def carriers():
        """one round of tokens of the sources that take from a stream or from the store, as [ld, need]"""
        hdr, raw = D.weights(2, 3)
        D.ws += hdr + raw
        out = [[dict(src=SRC_DRAM, fmt=2, first=int(k == 0), last=int(k == 2)), 'w'] for k in range(3)]
        out += [[dict(src=SRC_REPLAY, fmt=2, rew=int(k == 0)), None] for k in range(2)]
        D.ws += r.getrandbits(32).to_bytes(4, 'little')
        out.append([dict(src=SRC_CONST, ca=r.getrandbits(10)), 'w'])
        D.isb += D.word().to_bytes(2 * C, 'little')
        out.append([dict(src=SRC_LOAD), 'i'])
        out.append([dict(src=SRC_CEXP, fmt=2), None])
        return out
    n = 0
    while n < C:                                # data words go into the transposer
        for ld, need in carriers():
            if n < C:
                D.arrive(K_DATA)
                ld['w0pop'] = 1
                n += 1
            D.S(ld, need)
    D.tkeys()
    for k, (ld, need) in enumerate(carriers()): # exponent words: the bases of K, the largest of V
        D.arrive(K_EXP)
        ld.update(epop=1, edst=k & 1, vclr=1)
        D.S(ld, need)
        D.cexp(6)
        D.cexp(7)
    D.run()
    D.job()
    D.hold = True
    n = 0
    while n < tot - 1:                          # STORE reads: as many as the output FIFO holds less one
        rnd = carriers()
        D.arrive(K_DATA)
        rnd.append([dict(src=SRC_WORD), None])
        for ld, need in rnd:
            if n < tot - 1:
                ld['store'] = 1
                n += 1
            D.S(ld, need)
    D.run(end=False)
    D.idle(2)
    assert not D.t.ok[2] and D.t.ring == tot - 1
    for k in range(tot - 1):
        D.cyc(arr={sb: (K_STORE, D.word())}, opop=set())
    D.idle(2, opop=set())
    D.hold = False
    for k in range(cf['OFIFO'] // L + 1):
        D.cyc(opop={0})
    D.idle(2)
    assert not D.dead
    # ---- a stream is short: only the end of that stream counts
    D.job()
    D.auto = False
    for wd, idn, src, exp in ((1, 0, SRC_LOAD, (1, 0)), (0, 1, SRC_LOAD, (0, 1)), (0, 1, SRC_CONST, (1, 0)), (1, 0, SRC_CONST, (0, 1))):
        D.wdone, D.idone = wd, idn
        D.idle(2, opop=set())
        D.cyc(ld=dict(src=src, ca=1), opop=set())
        D.idle(2, opop=set())
        assert (D.t.err, D.t.rng) == exp
        D.recover()
    # ---- a cycle without a token: the fields are random, nothing is taken
    D.auto = True
    D.arrive(K_DATA)
    D.arrive(K_EXP, D.expw([11] * C))
    D.group(2, 3)
    D.load()
    D.run(end=False)
    for k in range(4):
        D.cyc(ldx=dict(LD0, src=1 + k % 7, fmt=r.randrange(6), first=1, last=1, rew=1, w0pop=1, epop=1,
                       edst=r.getrandbits(1), vclr=1, tksel=r.randrange(C), tkfirst=1, ca=r.getrandbits(10), store=1))
    D.replay(2, 3)
    D.S(dict(src=SRC_WORD, w0pop=1))
    D.S(dict(epop=1, edst=0))
    D.cexp(6)
    D.run(end=False)
    D.idle(3)
    # ---- the loader is emptied: everything, with words and lines that come in during it
    def state():
        D.kset([9] * C)
        D.vfold([8] * C)
        D.xfill()
        D.tkeys()
        D.xfill(C - 1)
        D.group(3, 3)
        D.load()
        D.arrive(K_DATA)
        D.arrive(K_EXP)
        for k in range(tot + 2):
            D.S(dict(store=1))
        D.arrive(K_STORE)
        D.run(end=False)

    def after():
        D.cexp(6)
        D.cexp(7)
        D.tkeys(first=0, n=2)
        D.arrive(K_DATA, D.word([0x3C00 + j for j in range(C)]))
        D.S(dict(src=SRC_WORD, w0pop=1))
        D.arrive(K_EXP, D.expw([13] * C))
        D.S(dict(epop=1, edst=0))
        D.cexp(6)
        D.xfill()
        D.tkeys()
        D.run()
        D.cyc(arr={sb: (K_STORE, D.word())}, opop=set())
        D.idle(3, opop=set())
        D.cyc(opop={0})
        D.idle(1)
        D.replay(3, 1)
        D.run(expect='err')
        D.S(dict(src=SRC_CONST, ca=0))
        D.run(end=False, expect='err')
        D.S(dict(src=SRC_LOAD))
        D.run(end=False, expect='err')
    state()
    D.auto = False
    D.wq += line() + line()
    D.iq += line() + line()
    D.cyc(flush=1, wpush={0}, ipush={FR - 1}, arr={0: (K_DATA, D.word())}, opop=set())
    D.wq, D.iq = bytearray(), bytearray()
    D.idle(3, opop=set())
    D.auto = True
    after()
    # the emptying lasts three cycles: lines, words and tokens come in every one of them
    state()
    D.auto = False
    for k in range(3):
        D.wq += line()
        D.iq += line()
        D.cyc(flush=1, wpush={k % FR}, ipush={FR - 1 - k % FR}, opop=set(),
              arr={sb: (K_STORE, D.word())} if k == 1 else {0: (K_DATA, D.word())},
              ld=dict(src=SRC_CEXP, fmt=6) if k else None)
    D.wq, D.iq = bytearray(), bytearray()
    D.idle(3, opop=set())
    D.auto = True
    after()
    # a word and lines that come in the first cycle after the emptying (one cycle and three cycles of it) stay:
    # the lines on the beat 0, the data word on the beat 0, the exponent word on the beat of its lane
    for nfl in (1, 3):
        for kind in (K_DATA, K_EXP):
            state()
            D.auto = False
            D.wq, D.iq = bytearray(), bytearray()
            D.wend = D.iend = False
            D.idle(nfl, flush=1, opop=set())
            hdr, raw = D.weights(2, 1)
            nw = (len(hdr) + len(raw) + L - 1) // L
            D.wq += (hdr + raw + line() * nw)[:nw * L]
            D.iq += line()
            wd = D.word([0x3C00 + 3 * j for j in range(C)]) if kind == K_DATA else D.expw([5 + j % 9 for j in range(C)])
            D.cyc(wpush={0}, ipush={0}, arr={0 if kind == K_DATA else sb: (kind, wd)}, opop=set())
            for _ in range(nw - 1):
                D.cyc(wpush={0}, opop=set())
            D.idle(1, opop=set())
            D.cyc(ld=dict(src=SRC_DRAM, fmt=2, first=1, last=1), opop=set())
            D.cyc(ld=dict(src=SRC_LOAD), opop=set())
            if kind == K_DATA:
                D.cyc(ld=dict(src=SRC_WORD, w0pop=1), opop=set())
            else:
                D.cyc(ld=dict(epop=1, edst=0), opop=set())
                D.cyc(ld=dict(src=SRC_CEXP, fmt=6), opop=set())
            D.idle(cf['DLY'] + 2, opop=set())
            assert not D.dead
            D.wq, D.iq = bytearray(), bytearray()
            D.auto = True
            D.job()
    # the token right after the token that sends the bases of K (the largest of V) as column values takes a new base
    # (a new largest): the column values are those of before; the next column values are the new ones
    D.kset([7 + j % 5 for j in range(C)])
    D.vfold([6] * C)
    D.arrive(K_EXP, D.expw([15 + j % 7 for j in range(C)]))
    D.S()
    D.S(dict(src=SRC_CEXP, fmt=6), 'now')
    D.S(dict(epop=1, edst=0), 'now')
    D.S(dict(src=SRC_CEXP, fmt=6), 'now')
    D.arrive(K_EXP, D.expw([21] * C))
    D.S()
    D.S(dict(src=SRC_CEXP, fmt=7), 'now')
    D.S(dict(epop=1, edst=1, vclr=1), 'now')
    D.S(dict(src=SRC_CEXP, fmt=7), 'now')
    D.arrive(K_EXP, D.expw([3] * C))
    D.S()
    D.S(dict(src=SRC_CEXP, fmt=7), 'now')
    D.S(dict(epop=1, edst=1, vclr=0), 'now')
    D.S(dict(src=SRC_CEXP, fmt=7), 'now')
    D.arrive(K_EXP, D.expw([2] * C))
    D.S()
    D.S(dict(src=SRC_CEXP, fmt=7), 'now')
    D.S(dict(epop=1, edst=1, vclr=1), 'now')
    D.S(dict(src=SRC_CEXP, fmt=7), 'now')
    D.run(end=False)
    D.job()
    # a token in the cycle in which the loader is emptied does nothing
    D.group(2, 3)
    D.run(end=False)
    D.cyc(flush=1, ld=dict(src=SRC_REPLAY, fmt=2, rew=1))
    D.idle(3)
    D.job()
    # a token in the cycle before: its output does not come
    D.cyc(ld=dict(src=SRC_CEXP, fmt=6))
    D.cyc(flush=1)
    D.idle(3)
    # an error and the emptying: the flags go away
    D.S(dict(epop=1))
    D.run(expect='err')
    D.idle(2)
    # ---- the reset in the middle
    state()
    D.idle(4)
    D.cyc(rst=1)
    D.wq, D.iq = bytearray(), bytearray()
    D.wend = D.iend = False
    D.idle(3)
    after()
    # the reset with a token on its way to the output
    D.group(2, 3)
    D.run(end=False)
    D.cyc(ld=dict(src=SRC_REPLAY, fmt=2, rew=1))
    D.cyc(rst=1)
    D.idle(3)
    D.job()
    # the reset with ld_w_ok and ld_out_ok at 1
    D.auto = False
    for k in range((16 * C + L - 1) // L):
        D.wq += line()
        D.cyc(wpush={0}, opop=set())
    D.idle(3, opop=set())
    assert D.t.ok[0] and D.t.ok[2]
    D.cyc(rst=1)
    D.idle(3, opop=set())
    # the reset after an error
    D.cyc(ld=dict(epop=1), opop=set())
    D.idle(2, opop=set())
    assert D.t.err
    D.cyc(rst=1)
    D.idle(3, opop=set())
    D.wdone = 1
    D.idle(2, opop=set())
    D.cyc(ld=dict(src=SRC_CONST, ca=3), opop=set())
    D.idle(2, opop=set())
    assert D.t.rng and not D.t.err
    D.cyc(rst=1)
    D.wdone = 0
    D.idle(3, opop=set())
    assert not D.dead
    D.auto = True
    D.job()


def loader_random(D, n):
    """jobs of tokens as a sequencer gives them (it waits for ld_*_ok); some jobs end with a wrong token"""
    C, FR, L, NL, r = D.C, D.FR, D.L, D.NL, D.rng
    cf = D.cf
    D.auto = True
    t0 = len(D.rec)
    while len(D.rec) - t0 < n * FR:
        D.bub = r.choice((0.0, 0.15, 0.5))
        grp = None
        xn = 0
        for _ in range(r.randrange(3, 30)):
            y = r.random()
            if y < 0.28:
                fmt = r.choice((0, 1, 2, 3, 4))
                k = min(r.randrange(1, 7), cf['REPLAY'] // (4 * C))
                D.group(fmt, k, special=r.choice((0, 0, 0.1)))
                D.cexp(fmt)
                grp = (fmt, k)
            elif y < 0.40 and grp:
                D.replay(5 if grp[0] == 4 and r.random() < 0.7 else grp[0], r.randrange(1, grp[1] + 1))
            elif y < 0.48:
                for _ in range(r.randrange(1, 5)):
                    D.const(r.getrandbits(10))
            elif y < 0.58:
                for _ in range(r.randrange(1, 6)):
                    D.load()
            elif y < 0.68:
                D.arrive(K_DATA)
                if r.random() < 0.5:
                    D.S()
                D.S(dict(src=SRC_WORD, w0pop=r.getrandbits(1)))
            elif y < 0.76:
                if r.random() < 0.5:
                    D.kset()
                else:
                    D.vfold(clr=r.getrandbits(1))
            elif y < 0.84:
                D.xfill()
                for s in range(C):
                    D.S(dict(src=SRC_TKEY, tkfirst=int(s == 0), tksel=r.randrange(C)))
            elif y < 0.90:
                D.cexp(r.choice((6, 7)))
            elif y < 0.96:
                D.store(r.randrange(1, 4))
            else:
                D.S(dict(src=SRC_TKEY, tksel=r.randrange(C)))
        y = r.random()
        if y < 0.25:                            # a wrong token at the end of the job
            bad = r.choice((dict(src=SRC_WORD, w0pop=1), dict(epop=1), dict(src=SRC_REPLAY, fmt=5, rew=0), dict(w0pop=1),
                            dict(src=SRC_TKEY, tkfirst=1), 'load', 'const'))
            if bad == 'load':
                D.run()
                D.S(dict(src=SRC_LOAD))
                D.run(expect='rng')
            elif bad == 'const':
                D.run()
                D.idle(r.randrange(3))
                while len(D.t.wf) >= 4:
                    D.cyc(ld=dict(src=SRC_CONST, ca=1))
                D.cyc(ld=dict(src=SRC_CONST, ca=2))
                D.idle(2)
                assert D.t.rng and not D.t.err
                D.recover()
            else:
                if bad.get('src') == SRC_REPLAY:
                    D.group(2, 2, last=False)
                D.S(bad)
                D.run(expect='err')
        else:
            D.run()
            if y < 0.3:
                D.cyc(rst=1)
                D.idle(1)
            D.job()


def refollow(D):
    """follow the records again with a new model (after a record was changed by hand)"""
    D.t = Loader(D.cf)
    for i in D.rec:
        if i['rst']:
            if i['beat'] == 0:
                D.t.reset()
        else:
            D.t.edge(i['beat'], i)


LDrv.refollow = refollow


def gen_loader(rng, n, cf, name):
    D = LDrv(cf, rng)
    loader_directed(D)
    nd = len(D.rec)
    loader_random(D, n)
    return loader_run(cf, D.rec, name), nd, D.rec


def loader_cf(C, FR, L, DLY, alt=0):
    """alt: 1 = depths that are not powers of 2, 2 = full path depths"""
    if alt == 1:
        return dict(C=C, FR=FR, LINE=L, DLY=DLY, FIFO=7 * L, IFIFO=3 * L, OFIFO=5 * L, REPLAY=48 * C, TOPBUF=2 * C + 10)
    if alt == 2:
        return dict(C=C, FR=FR, LINE=L, DLY=DLY, FIFO=1024, IFIFO=512, OFIFO=512, REPLAY=16384, TOPBUF=25)
    return dict(C=C, FR=FR, LINE=L, DLY=DLY, FIFO=512, IFIFO=256, OFIFO=256, REPLAY=64 * C, TOPBUF=2 * C + 10)


LOADER_SETS = ((4, 4, 64, 1, 0), (4, 1, 64, 1, 0), (4, 2, 32, 1, 0), (8, 4, 64, 1, 0), (8, 1, 32, 1, 0), (16, 4, 64, 1, 0),
               (4, 4, 64, 2, 0), (8, 2, 64, 2, 0), (4, 2, 64, 1, 1))
LOADER_EXTRA_SETS = ((8, 1, 64, 1, 2), (16, 4, 32, 1, 0))


def differ(a, b, nd):
    """the number of the first nd records that differ, and the first of them"""
    d = [k for k in range(min(nd, len(a.rows), len(b.rows))) if a.rows[k] != b.rows[k]]
    return len(d), (d[0] if d else None)


def main():
    ap = argparse.ArgumentParser(description="test vectors for ttb_xpose and ttb_loader")
    ap.add_argument("--out", default="vec5", help="output directory")
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--n", type=int, default=6000, help="cycles of the array clock of the random part of a set")
    ap.add_argument("--only", default="", help="xpose, loader, or extra")
    ap.add_argument("--wrong", action="store_true", help="also run models with one wrong behaviour each on the fixed records")
    a = ap.parse_args()
    os.makedirs(a.out, exist_ok=True)
    k = 0
    if a.only in ("", "xpose"):
        for C in (4, 8, 16):
            k += 1
            v, nd, rec = gen_xpose(random.Random(a.seed * 1000 + k), 4 * a.n, C)
            v.write(a.out, a.seed, nd)
            print("%-30s %8d records (%d fixed), %d bits" % (v.name, len(v.rows), nd, v.width), flush=True)
            if a.wrong:
                print("    the right model on all records: %d differ" % differ(v, xpose_run(C, rec), len(rec))[0])
                for m in XPOSE_MUTANTS:
                    print("    %-22s %4d of the fixed records differ, the first is %s" % ((m,) + differ(v, xpose_run(C, rec, m), nd)))
    if a.only in ("", "loader", "extra"):
        sets = LOADER_EXTRA_SETS if a.only == "extra" else (LOADER_SETS + LOADER_EXTRA_SETS)
        if a.only == "extra":
            k += 3 + len(LOADER_SETS)
        for C, FR, L, DL, alt in sets:
            k += 1
            cf = loader_cf(C, FR, L, DL, alt)
            sfx = "_alt" if alt == 1 else ("_path" if alt == 2 else "")
            name = "loader_c%d_fr%d_l%d_dl%d%s" % (C, FR, L, DL, sfx)
            v, nd, rec = gen_loader(random.Random(a.seed * 1000 + 100 + k), a.n, cf, name)
            v.write(a.out, a.seed, nd)
            print("%-30s %8d records (%d fixed), %d bits" % (v.name, len(v.rows), nd, v.width), flush=True)
            if a.wrong:
                print("    the right model on all records: %d differ" % differ(v, loader_run(cf, rec, name), len(rec))[0])
                for m in LOADER_MUTANTS:
                    print("    %-22s %4d of the fixed records differ, the first is %s"
                          % ((m,) + differ(v, loader_run(cf, rec, name, m), nd)), flush=True)


if __name__ == "__main__":
    main()

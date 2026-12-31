#!/usr/bin/python3
#
# Lumiere GPU
# Copyright (C) 2026 Awe Morris
#
# SPDX-License-Identifier: Zlib
#
"""
ttb_plan.py: plans for the tests of the whole TTB.  It lays the standard
block (normalization, attention with chunks of keys, MLP with chunks) of a
given shape on the tokens, with the constants, the inputs (LOAD) and the
outputs (STORE), and writes the memory image of a job: plan pages, weight
image, input buffer, extent table, descriptor.

The model data are integers (the bits of the weights as they are handed
out).  This is a tool for tests: it places every item with a simple search
and makes no attempt to make the plan short.
"""
import math

from ttb_vec import wfmt, wfmt_exp, f_round, FMT_I8S, FMT_F16, FMT_BF16, FMT_F32A, FMT_F32B
import ttb_enc as E
from ttb_enc import F0, F1, F2, F3

MACRO = dict(x=0, Q=0, P=0, h=1, o=1, S=1, rot=1, y32=1, p32=1, K=2, V=2, V1=2, A=2)
EXPP = ('x', 'h', 'o', 'Q', 'K', 'V', 'P', 'A', 'V1')
WIDE = ('y32', 'p32')
FMT = dict(i8=FMT_I8S, f16=FMT_F16, bf16=FMT_BF16, f32=FMT_F32A)
NB = dict(i8=1, f16=2, bf16=2, f32=4)
C_CS, C_EPS, C_D, C_LO, C_K, CB = 0, 1, 2, 3, 4, 8


def i2f(n):
    return 0 if n == 0 else f_round(int(n < 0), abs(n), 0)


class Plan:
    def __init__(s, cf, sh, md, mm=(0, 1, 2), slk=None, only_store=False, ahead=False):
        """ahead: the projections of the next head are computed while CHK of a head runs"""
        s.ahead = ahead and sh['h'] > 1
        s.cf, s.sh, s.md, s.mm = cf, sh, md, mm
        s.only_store = only_store
        C, NT = cf['C'], cf['NT']
        s.C, s.NT, s.LF, s.LD, s.LDIV = C, NT, cf['LF'], cf['LD'], cf['LDIV']
        s.NL = 1 if cf['FR'] == 1 else 2
        s.T, s.d, s.h, s.D, s.ch, s.Ts = sh['T'], sh['d'], sh['h'], sh['D'], sh['ch'], sh['Ts']
        s.dh = s.d // s.h
        s.R = NT * C
        s.F = -(-s.T // s.R)
        s.ln = sh['kind'] == 'vit'
        s.fmt = sh['wfmt']
        s.lead = 2 * NT + 2 + cf['LR']
        s.slk = 2 * C if slk is None else slk
        size = dict(x=s.d, h=s.d, o=s.d, Q=s.dh, K=s.dh, V=s.dh, rot=s.dh, S=s.Ts, P=s.Ts, A=s.ch, y32=2 * s.d, p32=2 * s.dh, V1=s.dh if s.ahead else 0)
        top = [0, 0, 0]
        s.base, s.size = {}, size
        for pl, n in size.items():
            pm = mm[MACRO[pl]]
            s.base[pl] = top[pm]
            top[pm] += n * s.F
        assert max(top) <= 1 << cf['AW'], 'the planes do not fit the macro'
        assert (len(EXPP) - (not s.ahead)) * s.F <= cf['NEXP'] and s.F <= cf['NGRP']
        s.n = 0
        s.tok, s.uop, s.ret = {}, {}, {}
        s.occ = {}
        s.eocc = set()
        s.ready = {}
        s.seqfree = s.bufdone = s.cfree = 0
        s.lastL = [-1] * s.NL
        s.wgt, s.inp = bytearray(), bytearray()
        s.nstore = 0
        s.build()

    # ---- places
    def pm(s, pl):
        return s.mm[MACRO[pl]]

    def addr(s, pl, st, idx):
        return s.base[pl] + st * s.size[pl] + idx * (2 if pl in WIDE else 1)

    def en(s, pl, st):
        return EXPP.index(pl) * s.F + st

    def slot(s, pl, toks):
        """a slot of the macro that is free at all the tokens, or None"""
        pm = s.pm(pl)
        for sl in range(s.cf['MACC']):
            if all(sl not in s.occ.get((pm, t), ()) for t in toks):
                return sl
        return None

    def take(s, pl, toks, sl):
        for t in toks:
            s.occ.setdefault((s.pm(pl), t), set()).add(sl)

    def emit(s, item=None):
        if item:
            s.tok[s.n] = [item]
        s.n += 1

    def until(s, t):
        s.n = max(s.n, t)

    def const(s, vals, a=CB, tab=0):
        if not tab:
            s.until(s.cfree)
        for i, v in enumerate(vals):
            s.emit(dict(k='CONST', tab=tab, a=a + i))
            s.wgt += int(v).to_bytes(4, 'little')

    def mac(s, pl, st, idx, G, **kw):
        LF = s.LF
        while True:
            sl = s.slot(pl, [s.n - LF])
            if s.n - LF >= s.ready.get((pl, st), 0) and sl is not None:
                break
            s.n += 1
        s.take(pl, [s.n - LF], sl)
        it = dict(k='MAC', g=G, tsh=0, src=E.SRC_DRAM, fmt=0, first=0, last=0, rew=0, w0pop=0, tkf=0, sel=0,
                  fd=(s.pm(pl), sl, s.addr(pl, st, idx), s.en(pl, st)))
        it.update(kw)
        s.emit(it)

    def drn(s, fmt, G):
        s.until(s.bufdone)
        t0 = s.n
        for j in range(1):                          # W1: one token
            s.emit(dict(k='DRN', g=G, fmt=fmt, cexp=int(j == 0)))
        return t0

    def usched(s, earliest, specs):
        """specs: unit items of consecutive tokens, each with 'acc' = {name: (plane, fold, index, [offsets])}"""
        t = max(earliest, 0)
        while True:
            got = []
            ok = all((t + i) not in s.uop for i in range(len(specs)))
            eup = [t + i + s.LD + int(sp.get('op') == E.U_ROT) for i, sp in enumerate(specs) if sp.get('en', (0,))[0]]
            if ok and (len(set(eup)) < len(eup) or any(q in s.eocc for q in eup)):
                ok = False                          # one update of the table of the exponents in a token
            if ok:
                for i, sp in enumerate(specs):
                    for nm, (pl, st, idx, offs) in sp.get('acc', {}).items():
                        toks = [t + i + o for o in offs]
                        sl = s.slot(pl, toks)
                        if sl is None:
                            ok = False
                            break
                        s.take(pl, toks, sl)
                        got.append((pl, toks, sl, i, nm, st, idx))
                    if not ok:
                        break
            if ok:
                break
            for pl, toks, sl, _, _, _, _ in got:
                for q in toks:
                    s.occ[(s.pm(pl), q)].discard(sl)
            t += 1
        s.eocc.update(eup)
        for i, sp in enumerate(specs):
            it = dict(k='U', ud=0, op=0, fl=0, idx=0, grp=0, ra=None, rb=None, w=None, en=(0, 0, 0), c=(0, 0, 0, 0), key=0)
            it.update({k: v for k, v in sp.items() if k != 'acc'})
            for pl, toks, sl, j, nm, st, idx in got:
                if j == i:
                    it[nm] = (s.pm(pl), sl, s.addr(pl, st, idx))
            s.uop[t + i] = [it]
        return t

    def fetch(s, g, pl, st, idx, kind):
        exp = kind == E.K_EXP
        lane = 0 if kind == E.K_DATA else s.NL - 1
        L = max(s.lastL[lane] + 1, s.ready.get((pl, st), 0), s.n - s.lead - s.slk, 0)
        sl = 0
        if not exp:
            while s.slot(pl, [L]) is None:
                L += 1
            sl = s.slot(pl, [L])
            s.take(pl, [L], sl)
        s.until(L + s.lead)
        s.ret.setdefault(L, []).append(dict(k='RD', lane=lane, tile=g, kind=kind, exp=int(exp), m=0 if exp else s.pm(pl), s=sl,
                                            a=s.en(pl, st) if exp else s.addr(pl, st, idx), io=0))
        s.lastL[lane] = L
        return L

    def pop(s, kind, n=1, vclr=0):
        for i in range(n):
            s.emit(dict(k='POP', kind=kind, vclr=int(vclr and i == 0)))

    # ---- one group of the weights: the head and the bytes of every token
    def group(s, W, k0, k1, c0):
        C, fmt = s.C, FMT[s.fmt]
        cmax = []
        for j in range(C):
            ex = [wfmt_exp(fmt, W[k][c0 + j]) for k in range(k0, k1)] if s.fmt != 'i8' else []
            nz = [e for (e, sp), k in zip(ex, range(k0, k1)) if not sp and (W[k][c0 + j] & (0x7FFF if s.fmt != 'f32' else 0x7FFFFFFF))]
            cmax.append(max(nz) if nz else 0)
        if s.fmt == 'f32':
            wb = 12
        else:
            wb = max(1, max(wfmt(fmt, W[k][c0 + j] & (0xFF if s.fmt == 'i8' else 0xFFFFFFFF), cmax[j], 0)[1]
                            for k in range(k0, k1) for j in range(C))).bit_length()
        head = b''.join(int(v).to_bytes(2, 'little', signed=True) for v in cmax) + (bytes(C) if s.fmt == 'i8' else b'')
        rows = [b''.join((W[k][c0 + j] & ((1 << (8 * NB[s.fmt])) - 1)).to_bytes(NB[s.fmt], 'little') for j in range(C))
                for k in range(k0, k1)]
        return head, rows, s.cf['W'] - 1 - 11 - wb - math.ceil(math.log2(max(k1 - k0, 2)))

    def drain(s, t0, mk):
        vis = 0
        for j in range(s.C):
            for r in range(s.C):
                sp = mk(r, j)
                sp.update(ud=1, idx=j * s.C + r)
                t = s.usched(t0 + j + 1, [sp])
                vis = max(vis, t + s.LD + (2 if any(len(a[3]) > 1 and a[3][0] for a in sp['acc'].values()) else 1))
                s.last_frame = max(s.last_frame, t)
        s.bufdone = max(s.bufdone, s.last_frame + 1)
        return vis

    def linear(s, W, pl, k0, k1, j0, j1, mk, consts, dst=None, koff=0):
        """consts(col) -> (c0, c1).  mk(st, r, j, col) -> a unit item with 'acc'."""
        C, fmt = s.C, FMT[s.fmt]
        vis = 0
        for c0 in range(j0, j1, C):
            head, rows, G = s.group(W, k0, k1, c0)
            for st in range(s.F):
                for ps in range(2 if s.fmt == 'f32' else 1):
                    dram = st == 0 and ps == 0
                    for k in range(k0, k1):
                        s.mac(pl, st, k - koff, G, tsh=12 * ps, src=E.SRC_DRAM if dram else E.SRC_REPLAY, fmt=fmt + ps,
                              first=int(dram and k == k0), last=int(dram and k == k1 - 1), rew=int(not dram and k == k0))
                        if dram:
                            s.wgt += (head if k == k0 else b'') + rows[k - k0]
                if st == 0:
                    s.until(s.bufdone)
                    cc = [consts(c0 + j) for j in range(C)]
                    s.const([a for a, _ in cc] + [b for _, b in cc])
                t0 = s.drn(fmt, G)
                vis = max(vis, s.drain(t0, lambda r, j, st=st, c0=c0: mk(st, r, j, c0 + j)))
                s.cfree = s.last_frame + 1
                if dst:
                    s.ready[(dst, st)] = vis
        return vis

    def passes(s, earliest, specs, per=1):
        """items of a pass, 'per' tokens each, in the order given"""
        vis = 0
        for i in range(0, len(specs), per):
            t = s.usched(earliest, specs[i:i + per])
            s.last_frame = max(s.last_frame, t + per - 1)
            vis = max(vis, t + s.LD + 2 * per - 1)
        return vis

    def seq(s, earliest, sp):
        t = s.usched(max(earliest, s.seqfree), [sp])
        s.seqfree = t + s.LDIV
        s.last_frame = max(s.last_frame, t)
        return t + s.LDIV + 1

    # ---- the whole plan
    def build(s):
        C, NT, F, d, dh, md = s.C, s.NT, s.F, s.d, s.dh, s.md
        s.last_frame = 0
        if not s.only_store:
            s.const([md['cs'], md['eps'], i2f(d), md['tab']['lo'], md['tab']['k'] & 0xFFFFFFFF], a=0)
            s.const(md['tab']['T'], a=0, tab=1)
            iv = -(-C // NT)
            for pl, src, stat in (('x', md['x0'], 1), ('rot', md.get('rot'), 0)):
                if src is None:
                    continue
                for st in range(F):
                    for k in range(s.size[pl]):
                        for g in range(NT):
                            while s.slot(pl, [s.n]) is None:
                                s.n += 1
                            sl = s.slot(pl, [s.n])
                            s.take(pl, [s.n], sl)
                            s.emit(dict(k='LOAD', tile=g, acc=(s.pm(pl), sl, s.addr(pl, st, k)), io=0,
                                        exp=(stat, s.en('x', st) if stat else 0, int(stat and k == 0)), st=stat, mu=int(stat and s.ln),
                                        fi=int(stat and k == 0), grp=st if stat else 0))
                            for r in range(C):
                                tk = st * s.R + g * C + r
                                s.inp += int(src[tk][k] if tk < s.T else md['junk'][(tk * 31 + k) % len(md['junk'])]).to_bytes(2, 'little')
                            s.n += iv - 1
                    s.ready[(pl, st)] = s.n + s.LD + C + 1
            s.seqfree = s.n + s.LD + C + 1
            for b in range(len(md['blks'])):
                s.block(md['blks'][b])
        last = 0
        for st in range(F):
            for k in range(d):
                for g in range(NT):
                    last = s.fetch(g, 'x', st, k, E.K_STORE)
                    s.nstore += 1
        s.n_tok = max(s.n, last + 1, max(s.uop, default=0) + 1)

    def block(s, m):
        C, NT, F, d, dh, LD, ln = s.C, s.NT, s.F, s.d, s.dh, s.LD, s.ln
        X = lambda pl, st, idx, offs: (pl, st, idx, offs)
        rd, wr, rd2, wr2 = [0], [LD], [0, 1], [LD, LD + 1]
        cab = (CB, CB + C, 0, 0)

        def cadr(j):
            return (CB + j, CB + C + j, C_LO, C_K)

        def norm(g, e):
            t = max(s.ready.get(('x', st), 0) for st in range(F))
            for st in range(F):
                for r in range(C):
                    t2 = s.seq(t, dict(op=E.U_NSTAT, fl=F1 if ln else 0, idx=r, grp=st, c=(C_D, C_EPS, 0, 0)))
                vis = 0
                for e0 in range(0, d, C):
                    s.until(max(s.last_frame + 1, s.bufdone))
                    s.cfree = max(s.cfree, s.last_frame + 1)
                    s.const(g[e0:e0 + C] + e[e0:e0 + C])
                    sp = [dict(op=E.U_NORMAP, idx=r, grp=st, c=(CB + k - e0, CB + C + k - e0, 0, 0), en=(1, s.en('h', st), int(k == 0)),
                               acc=dict(ra=X('x', st, k, rd), w=X('h', st, k, wr))) for k in range(e0, e0 + C) for r in range(C)]
                    vis = s.passes(max(t2, s.n), sp)
                    s.cfree = s.last_frame + 1
                s.ready[('h', st)] = vis

        norm(m['g1'], m['e1'])

        def vpl(hd):
            return 'V1' if s.ahead and hd & 1 else 'V'

        def proj(hd):
            c0 = hd * dh
            for nm, pl in (('q', 'Q'), ('k', 'K'), ('v', vpl(hd))):
                s.linear(m[nm], 'h', 0, d, c0, c0 + dh,
                         lambda st, r, j, col, pl=pl, c0=c0: dict(op=E.U_LIN, grp=st, c=cadr(j), en=(1, s.en(pl, st), int(col == c0)),
                                                                   acc=dict(w=X(pl, st, col - c0, wr))),
                         lambda col, nm=nm: (m['s' + nm][col], m['b' + nm][col]), dst=pl)
                if not ln and nm != 'v':
                    for st in range(F):
                        sp = []
                        for i in range(0, dh, 2):
                            for r in range(C):
                                sp.append(dict(op=E.U_ROT, idx=r, grp=st, en=(1, s.en(pl, st), int(i == 0)),
                                               acc=dict(ra=X(pl, st, i, rd), rb=X('rot', st, i, rd), w=X(pl, st, i, [LD + 1]))))
                                sp.append(dict(op=E.U_ROT, fl=F3, idx=r, grp=st, en=(1, s.en(pl, st), 0),
                                               acc=dict(ra=X(pl, st, i + 1, rd), rb=X('rot', st, i + 1, rd), w=X(pl, st, i + 1, [LD + 1]))))
                        s.ready[(pl, st)] = s.passes(s.ready[(pl, st)], sp, per=2)

        for hd in range(s.h):
            c0 = hd * dh
            if not s.ahead or hd == 0:
                proj(hd)
            for st in range(F):
                for g in range(NT):
                    s.fetch(g, vpl(hd), st, 0, E.K_EXP)
            s.pop(E.POP_V, F * NT, vclr=1)
            nch = -(-s.T // s.Ts)
            for qs in range(F):
                for chk in range(nch):
                    kl, kh = chk * s.Ts, min(s.T, (chk + 1) * s.Ts)
                    vis = 0
                    G = s.cf['W'] - 1 - 11 - 11 - math.ceil(math.log2(max(dh, 2)))
                    for kg in range(kl // C, -(-kh // C)):
                        ks, g = divmod(kg, NT)
                        s.fetch(g, 'K', ks, 0, E.K_EXP)
                        s.pop(E.POP_K)
                        for i in range(dh):
                            s.fetch(g, 'K', ks, i, E.K_DATA)
                            s.mac('Q', qs, i, G, src=E.SRC_WORD, w0pop=1)
                        t0 = s.drn(E.FMT_KBASE, G)
                        vis = max(vis, s.drain(t0, lambda r, j, kg=kg, kl=kl: dict(
                            op=E.U_SCORE, fl=(F1 if not ln else 0) | (F2 if kg * C == kl and j == 0 else 0), grp=qs,
                            c=(C_CS, 0, 0, 0), key=kg * C + j, acc=dict(w=X('S', qs, kg * C + j - kl, wr)))))
                    s.ready[('S', qs)] = vis
                    sp = [dict(op=E.U_EXP, fl=F2 if a == 0 else 0, idx=r, grp=qs, en=(1, s.en('P', qs), int(a == 0)),
                               acc=dict(ra=X('S', qs, a, rd), w=X('P', qs, a, wr))) for a in range(kh - kl) for r in range(C)]
                    vis = s.passes(vis, sp)
                    s.ready[('P', qs)] = vis
                    last = chk == nch - 1
                    for r in range(C):
                        t2 = s.seq(vis, dict(op=E.U_CHK, fl=(F0 if chk == 0 else 0) | (F1 if last else 0), idx=r, grp=qs))
                    if s.ahead and last and qs == F - 1 and hd + 1 < s.h:
                        proj(hd + 1)
                    Gp = s.cf['W'] - 1 - 11 - 11 - math.ceil(math.log2(max(kh - kl, 2)))
                    visw = 0
                    for cg in range(0, dh, C):
                        for kg in range(kl // C, -(-kh // C)):
                            ks, g = divmod(kg, NT)
                            for c in range(C):
                                s.fetch(g, vpl(hd), ks, cg + c, E.K_DATA)
                            s.pop(E.POP_X, C)
                            first = 1
                            for r in range(C):
                                if kl <= kg * C + r < kh:
                                    s.mac('P', qs, kg * C + r - kl, Gp, src=E.SRC_TKEY, tkf=first, sel=r)
                                    first = 0
                        s.until(t2)
                        t0 = s.drn(E.FMT_VMAX, Gp)

                        def pv(r, j, cg=cg, chk=chk, last=last):
                            col, hc = c0 + cg + j, cg + j
                            acc = {} if chk == 0 else dict(ra=X('p32', qs, hc, rd2))
                            if last:
                                acc['w'] = X('o', qs, col, wr)
                            else:
                                acc['w'] = X('p32', qs, hc, wr2)
                            return dict(op=E.U_PV, fl=(F0 if chk == 0 else 0) | (F1 if last else 0), grp=qs,
                                        en=(int(last), s.en('o', qs), int(col == 0)), acc=acc)
                        visw = max(visw, 1 + s.drain(t0, pv))
                    s.ready[('o', qs)] = visw
                    if not last:
                        s.until(visw)
        st_fl = F0 | (F1 if ln else 0)
        s.linear(m['o'], 'o', 0, d, 0, d,
                 lambda st, r, j, col: dict(op=E.U_RES, fl=st_fl | (F2 if col == 0 else 0), grp=st, c=cadr(j),
                                            acc=dict(ra=X('x', st, col, rd), w=X('x', st, col, wr))),
                 lambda col: (m['so'][col], m['bo'][col]), dst='x')
        norm(m['g2'], m['e2'])
        nc = s.D // s.ch
        for c in range(nc):
            a0 = c * s.ch
            s.linear(m['w1'], 'h', 0, d, a0, a0 + s.ch,
                     lambda st, r, j, col, a0=a0: dict(op=E.U_LIN, fl=F0, grp=st, c=cadr(j), en=(1, s.en('A', st), int(col == a0)),
                                                       acc=dict(w=X('A', st, col - a0, wr))),
                     lambda col: (m['sw1'][col], m['bw1'][col]), dst='A')
            if not ln:
                s.linear(m['w3'], 'h', 0, d, a0, a0 + s.ch,
                         lambda st, r, j, col, a0=a0: dict(op=E.U_GLU, grp=st, c=cadr(j), en=(1, s.en('A', st), int(col == a0)),
                                                           acc=dict(ra=X('A', st, col - a0, rd), w=X('A', st, col - a0, wr))),
                         lambda col: (m['sw3'][col], 0), dst='A')
            if nc == 1:
                s.linear(m['w2'], 'A', a0, a0 + s.ch, 0, d,
                         lambda st, r, j, col: dict(op=E.U_RES, fl=st_fl | (F2 if col == 0 else 0), grp=st, c=cadr(j),
                                                    acc=dict(ra=X('x', st, col, rd), w=X('x', st, col, wr))),
                         lambda col: (m['sw2'][col], m['bw2'][col]), dst='x', koff=a0)
            elif c < nc - 1:
                s.linear(m['w2'], 'A', a0, a0 + s.ch, 0, d,
                         lambda st, r, j, col, c=c: dict(op=E.U_YAC, fl=F0 if c == 0 else 0, grp=st, c=cadr(j),
                                                         acc=dict(w=X('y32', st, col, wr2), **({} if c == 0 else dict(ra=X('y32', st, col, rd2))))),
                         lambda col, c=c: (m['sw2'][col], m['bw2'][col] if c == 0 else 0), koff=a0)
            else:
                s.linear(m['w2'], 'A', a0, a0 + s.ch, 0, d,
                         lambda st, r, j, col: dict(op=E.U_RES2, fl=st_fl | (F2 if col == 0 else 0), grp=st, c=cadr(j),
                                                    acc=dict(ra=X('y32', st, col, rd2), rb=X('x', st, col, rd), w=X('x', st, col, wr))),
                         lambda col: (m['sw2'][col], 0), dst='x', koff=a0)

    # ---- the memory image of a job
    def pages(s):
        cf = s.cf
        head = [E.pack(E.PLAN_W1, dict(magic=E.PLAN_MAGIC, t=s.T)),
                E.pack(E.PLAN_W2, dict(c=s.C, nt=s.NT, lf=s.LF, ld=s.LD, ldiv=s.LDIV, lr=cf['LR'], fr=cf['FR'], macc=cf['MACC'],
                                       nmem=cf['NMEM'], ver=1)),
                E.pack(E.PLAN_W3, dict(aw=cf['AW'], ngrp=cf['NGRP'], nexp=cf['NEXP'], nconst=cf['NCONST'])),
                E.pack(E.PLAN_W4, dict(accw=cf['W'], pagew=cf['PAGE_W']))]
        return E.make_pages(s.tok, s.uop, s.ret, s.n_tok, head, s.C, s.NL, s.NT, cf['PAGE_W'])


def pad(b, line):
    return bytes(b) + bytes(-len(b) % line)


def job_image(mem, base, cf, pages, wgt, inp, out_bytes, flags=0, limit=0, split=1):
    """put a job into the memory image; returns the addresses.  split: the number of the extents of a stream"""
    line = cf['LINE']
    a = base
    blob = b''.join(int(w).to_bytes(8, 'little') for pg in pages for w in pg)
    rows = []
    where = {}
    for kind, data in ((0, pad(blob, line)), (1, pad(wgt, line)), (2, pad(inp, line)), (3, bytes(-(-out_bytes // line) * line))):
        n = len(data) // line
        cuts = [0] + [n * i // split for i in range(1, split)] + [n] if kind else [0, n]
        where[kind] = []
        for i in range(len(cuts) - 1):
            part = data[cuts[i] * line:cuts[i + 1] * line]
            if not part and i:
                continue
            mem.add(a, part)
            rows.append(dict(addr=a, bytes=len(part), kind=kind))
            where[kind].append((a, len(part)))
            a += len(part) + 4 * line                # a gap that is not memory
    table = mem.add(a, pad(b''.join(bytes(E.pack_bytes(E.EXTENT, r, 16)) for r in rows), line))
    a += len(rows) * 16 + 2 * line
    a += -a % 64                                 # the status block and the descriptor are on 64-byte boundaries
    status = mem.add(a, bytes(2 * line) if line < 64 else bytes(64))
    a += 2 * line
    a += -a % 64
    cnt = [sum(1 for r in rows if r['kind'] == k) for k in range(4)]
    desc = mem.add(a, E.pack_bytes(E.DESC, dict(magic=E.DESC_MAGIC, ver=1, flags=flags, state=E.ST_READY, status=status, limit=limit,
                                                table=table, n_plan=cnt[0], n_wgt=cnt[1], n_in=cnt[2], n_out=cnt[3]), 64))
    return dict(desc=desc, status=status, table=table, out=where[3], end=a + 2 * line, where=where)

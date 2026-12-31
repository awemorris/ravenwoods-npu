#!/usr/bin/python3
#
# Lumiere GPU
# Copyright (C) 2026 Awe Morris
#
# SPDX-License-Identifier: Zlib
#
"""
ttb_vec5b.py: random plan generator for ttb_seq covering LOOP, ENDL, NOP,
RD with bk=1, multi-page plans, and trailing pages after END.
"""
import argparse
import os
import random
import sys

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), '..', '..', '..'))
sys.dont_write_bytecode = True
sys.path.insert(0, os.path.join(ROOT, 'model'))
sys.path.insert(0, os.path.join(ROOT, 'rtl', 'ttb', 'tb'))

import path as P
import ttb_enc as E
import ttb_sys as S
from ttb_vec import Vec
from ttb_vec4 import bus4_fields, bus4_vals


class _StubTile:
    err_up = 0
    stat_up = 0


class _Rec(S.Sys):
    def __init__(self, cf):
        self.cf = cf
        self.C, self.NT, self.FR = cf['C'], cf['NT'], 1
        self.NL = 1
        self.tiles = [_StubTile()]
        self.pg_seen = []
        self.rec = []
        self.cyc = 0
        self.pg_free = 0
        self.store_ring = 0
        self.pg_req = 0

    def more(self, k):
        return False

    def tick(self, *a):
        raise RuntimeError('unexpected bubble in reference expansion')

    def emit(self, tok, ld=None, wait=None):
        self.rec.append((tok, dict(self.LD0, **(ld or {}))))


def make_plan(out_dir, name, seed, C, NT, PW, NPG, mode='all'):
    R = random.Random(seed)
    cf = P.hw(C, NT, 1, 1, PW)
    nconst = cf['NCONST']
    ntok_val = R.randint(1, 250)

    def acc(n1, ks, half=0, v=1):
        if not v:
            return dict(v=0, m=R.randrange(4), s=R.randrange(4), a=R.randrange(1 << 20),
                        sn=R.randrange(-512, 512), s1=R.randrange(-2048, 2048), s2=R.randrange(-2048, 2048))
        while True:
            sn = R.choice([0, 1, -1, R.randrange(-512, 512), R.randrange(-20, 20)])
            s1 = R.choice([0, 1, -1, R.randrange(-2048, 2048), R.randrange(-60, 60)])
            s2 = R.choice([0, 3, R.randrange(-2048, 2048), R.randrange(-60, 60)])
            k1 = ks[-1] - 1 if ks else 0
            k2 = ks[-2] - 1 if len(ks) > 1 else 0
            lo = hi = 0
            for s, rng in ((sn, n1), (s1, (0, k1)), (s2, (0, k2))):
                v2 = [s * x for x in rng]
                lo += min(v2)
                hi += max(v2)
            hi += 1 + half
            if hi - max(lo, -(1 << 30)) < 4096:
                a0 = max(0, -lo)
                a1 = 4095 - hi
                if a1 >= a0:
                    return dict(v=1, m=R.randrange(3), s=0, a=R.choice([a0, a1, R.randint(a0, a1)]), sn=sn, s1=s1, s2=s2)

    def cnt(big):
        return R.choice([1, 1, 2, 3, C, 2 * C, R.randint(1, 40)] + ([R.randint(1, 200)] if big else []))

    def iv():
        return R.choice([0, 0, 0, 0, 1, 2, 15, R.randrange(16)])

    def dd():
        return R.choice([0, 0, 0, 1, 2, 3, R.randrange(20), R.choice([255, R.randrange(256)])])

    def one(tr, ks):
        big = not ks
        n = cnt(big)
        if tr == 0:
            op = R.choice(['MAC'] * 4 + ['DRN', 'NOP', 'CONST', 'LOAD', 'LOAD', 'POP', 'WAIT'])
            if op == 'WAIT':
                return E.instr('WAIT', w=R.choice([0, 1, 2, R.randrange(300)]))
            if op == 'MAC':
                return E.instr('MAC', d=dd(), n=n, iv=iv(), ext=[acc((0, n - 1), ks)],
                               g=R.randrange(64), tsh=R.randrange(16), src=R.randint(1, 4), fmt=R.randrange(6),
                               first=R.randrange(2), last=R.randrange(2), rew=R.randrange(2), w0pop=R.randrange(2),
                               tkf=R.randrange(2), sel=R.randrange(16), en=R.randrange(64))
            if op == 'DRN':
                return E.instr('DRN', d=dd(), n=1, iv=iv(), g=R.randrange(64), fmt=R.randrange(8))
            if op == 'NOP':
                return E.instr('NOP', d=dd(), n=n, iv=iv())
            if op == 'CONST':
                t = R.randrange(2)
                lim = 513 if t else nconst
                if n < lim:
                    return E.instr('CONST', d=dd(), n=n, iv=iv(), tab=t, a=R.randrange(lim - n))
                return E.instr('NOP', n=1)
            if op == 'LOAD':
                ti = R.randrange(NT)
                tn = R.randint(0, NT - ti)
                j = (n - 1) // max(tn, 1)
                return E.instr('LOAD', d=dd(), n=n, iv=iv(),
                               ext=[acc((0, j), ks), dict(tile=ti, tn=tn, grp=R.randrange(4))],
                               ev=R.randrange(2), eclr=R.randrange(2), en=R.randrange(64),
                               st=int(R.random() < 0.1), mu=R.randrange(2), fi=R.randrange(2))
            return E.instr('POP', d=dd(), n=n, iv=iv(), kind=R.randrange(3), vclr=R.randrange(2))
        if R.random() < 0.15:
            return E.instr('WAIT', w=R.choice([0, 1, 2, R.randrange(200)]))
        if tr == 1:
            op = R.choice(['UD', 'UD', 'UP', 'UP', 'U1'])
            if op == 'U1':
                i0 = R.randrange(C)
                n = R.randint(1, C - i0)
                return E.instr('U1', d=dd(), n=n, iv=iv(),
                               ext=[dict(c0=R.randrange(nconst), c1=R.randrange(nconst),
                                         c2=R.randrange(nconst), c3=R.randrange(nconst),
                                         cs=R.randrange(256), key=R.randrange(65536), i0=i0)],
                               uop=R.choice([6, 10]), fl=R.randrange(8), grp=R.randrange(4),
                               ev=0, eclr=R.randrange(2), en=R.randrange(64))
            u = R.choice(E.UOPS[op])
            fl = R.randrange(8)
            rot = (u == E.U_ROT)
            st = 2 * C if rot else C
            i0 = R.choice([0, 0, R.randrange(min(256, st * 4)), R.randrange(st)])
            j0, j1 = i0 // st, (i0 + n - 1) // st
            if j1 >= nconst:
                n = max(1, (nconst - 1) * st - i0)
                j1 = (i0 + n - 1) // st
            need = (u in E.NEED_A or (u in (3, 11) and not (fl & 1)), u in E.NEED_B or (u == 8 and (fl & 1)), True)
            e = [acc((j0, j1), ks, half=int(rot), v=int(x)) for x in need]
            cs = R.randrange(256)
            cvals = [R.randrange(max(1, nconst - j1)) if (cs >> k) & 1 else R.randrange(nconst) for k in range(4)]
            return E.instr(op, d=dd(), n=n, iv=iv(),
                           ext=e + [dict(c0=cvals[0], c1=cvals[1], c2=cvals[2], c3=cvals[3],
                                         cs=cs, key=R.randrange(60000), i0=i0)],
                           uop=u, fl=fl, grp=R.randrange(4), ev=R.randrange(2), eclr=R.randrange(2), en=R.randrange(64))
        ti = R.randrange(NT)
        tn = R.randint(0, NT - ti)
        j = (n - 1) // max(tn, 1)
        return E.instr('RD', d=dd(), n=n, iv=iv(), ext=[acc((0, j), ks), dict(tile=ti, tn=tn)],
                       kind=R.randrange(3), src=R.randrange(2), bk=int(R.random() < 0.25))

    def seg(tr):
        if R.random() < 0.35 and mode != 'flat':
            k = R.choice([1, 2, 3, R.randint(1, 20)])
            if R.random() < 0.5:
                k2 = R.choice([1, 2, 3, R.randint(1, 10)])
                w = E.instr('LOOP', k=k2)
                for _ in range(R.randrange(2)):
                    w += one(tr, [k2])
                w += E.instr('LOOP', k=k)
                for _ in range(R.choice([0, 1, 1, 2])):
                    w += one(tr, [k2, k])
                w += E.instr('ENDL')
                for _ in range(R.randrange(2)):
                    w += one(tr, [k2])
                return w + E.instr('ENDL')
            w = E.instr('LOOP', k=k)
            for _ in range(R.choice([0, 1, 1, 2, 3])):
                w += one(tr, [k])
            return w + E.instr('ENDL')
        return one(tr, [])

    def track(tr, x0, lim, xmax, ban):
        w = []
        c = x0
        for _ in range(R.choice([0, 1, 3, 10, 40, 150])):
            s = seg(tr)
            if len(w) + len(s) > lim:
                continue
            try:
                its, c2, _ = E.expand(w + s, x0, C, 1, tr)
            except ValueError:
                continue
            if c2 > xmax or any(len(v) > 1 for v in its.values()) or any(t < x0 or t in ban for t in its):
                continue
            w += s
            c = c2
        return w, c

    def head():
        return [
            E.pack(E.PLAN_W1, dict(magic=E.PLAN_MAGIC, t=ntok_val)),
            E.pack(E.PLAN_W2, dict(c=C, nt=NT, lf=3, ld=16, ldiv=192, lr=4, fr=1, macc=1, nmem=3, ver=1)),
            E.pack(E.PLAN_W3, dict(aw=12, ngrp=4, nexp=64, nconst=nconst)),
            E.pack(E.PLAN_W4, dict(accw=61, pagew=PW)),
        ]

    m = _Rec(cf)
    pages = []
    x0 = 0
    while len(pages) < NPG:
        h = 1 + (4 if not pages else 0)
        room = PW - h
        wt, ct = track(0, x0, room * R.choice([1, 2, 3]) // 4 - 2, x0 + 2500, ())
        its, _, _ = E.expand(wt, x0, C, 1, 0)
        ban = {t for t, v in its.items() if v[0]['k'] == 'LOAD' and v[0]['st']}
        xm = max(ct, x0 + R.choice([4, 50, 1500]))
        wu, cu = track(1, x0, (room - len(wt) - 2) * R.choice([1, 2, 3]) // 3, xm, ban)
        wr, cr = track(2, x0, room - len(wt) - len(wu) - 2, xm, ())
        x = max(ct, cu, cr, x0 + 4) + R.choice([0, 0, 0, 1, 30])
        if x > ct:
            wt = wt + E.instr('WAIT', w=x - ct)
        last = (len(pages) == NPG - 1)
        wt = wt + E.instr('END' if last else 'NEXT')
        if h + len(wt) + len(wu) + len(wr) > PW:
            continue
        pg = [E.pack(E.PAGE_HEAD, dict(tok=len(wt), uop=len(wu), ret=len(wr), magic=E.PAGE_MAGIC))]
        if not pages:
            pg += head()
        pg += wt + wu + wr
        pg += [0] * (PW - len(pg))
        k = len(m.pg_seen)
        m.page_in(b''.join(v.to_bytes(8, 'little') for v in pg))
        assert len(m.pg_seen) == k + 1
        pages.append(pg)
        x0 = x

    m.plan(0)
    m.emit(m.token(op=S.T_CLR, x=S.CLR_SUMS))

    os.makedirs(out_dir, exist_ok=True)
    fields = list(bus4_fields('', C, 12, 6, 1)) + list(P.LDF)
    v, k = Vec('seq_' + name, fields, ''), Vec('mask_' + name, fields)
    for tok, ld in m.rec:
        st = int(any(r is not None and r['kind'] == 2 for r in tok['rt']))
        t = dict(tok, col=[0] * C)
        if t['uo'] and t['uo'].get('fl', 0) > 15:
            t['uo'] = dict(t['uo'], fl=t['uo']['fl'] & 15)
        v.add(*(bus4_vals(t, C, 1) + [ld[n] for n, _ in P.LDF[:-2]] + [tok.get('ca', 0) if ld['src'] == 5 else 0, st]))
        u = P.used(tok, ld, C, 1)
        k.add(*[(1 << w) - 1 if n in u else 0 for n, w in fields])
    v.write(out_dir, 0, 0)
    k.write(out_dir, 0, 0)
    if mode == 'tail':
        pages.append([0xDEAD] * PW)
    elif mode == 'tail0':
        pages.append([0] * PW)
    with open(os.path.join(out_dir, 'pages_%s.hex' % name), 'w') as f:
        for p in pages:
            for w in p:
                f.write('%016x\n' % w)
    with open(os.path.join(out_dir, 'seq_%s.txt' % name), 'w') as f:
        f.write('pages %d\nntok %d\n' % (len(pages), ntok_val))
    print('%s: tokens=%d pages=%d ntok=%d mode=%s' % (name, len(m.rec), len(pages), ntok_val, mode))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--out', required=True)
    ap.add_argument('--name', required=True)
    ap.add_argument('--seed', type=int, default=1)
    ap.add_argument('--c', type=int, default=8)
    ap.add_argument('--nt', type=int, default=1)
    ap.add_argument('--pw', type=int, default=256)
    ap.add_argument('--npg', type=int, default=3)
    ap.add_argument('--mode', default='all', choices=('all', 'flat', 'tail', 'tail0'))
    a = ap.parse_args()
    make_plan(a.out, a.name, a.seed, a.c, a.nt, a.pw, a.npg, a.mode)


if __name__ == '__main__':
    main()

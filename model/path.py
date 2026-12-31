#!/usr/bin/python3
"""
path.py: whole jobs for the first path of the RTL.

  path.py images <out> [job ...]   memory images (ttb_img.py) of whole jobs
  path.py seq <out> [set ...]      the tokens of the sequencer of whole plans

The delays are those of the RTL: SA_LD 16, SA_LDIV 192, SA_LR 4 (LD_DLY 1).
Every job is compared with the numpy reference, and run a second time with
bubbles; the answers are the same bytes.
"""
import os
import sys
import time

import chk_sys as K
import numpy as np
import ttb_enc as E
import ttb_img as IMG
import ttb_plan as PL
import ttb_sys as S
import v33_cycle as V
from ttb_vec import Vec
from ttb_vec4 import bus4_fields, bus4_vals

BASE = 0x80100000
LR = 4


def hw(C, NT, FR, MACC, page_w=1024):
    return dict(C=C, NT=NT, FR=FR, MACC=MACC, NMEM=3 if MACC == 1 else 2, AW=12, NEXP=64, NGRP=4, NCONST=64, W=61, LF=3, LD=16,
                LDIV=192, LR=LR, PAGE_W=page_w, LINE=64, FIFO=1024, IFIFO=512, OFIFO=512, REPLAY=16384, TOPBUF=2 * NT + 2 * C + LR + 3)


SMALL = dict(kind='vit', d=16, h=2, D=32, ch=16, Ts=8, wfmt='f16')
LLM = dict(kind='llm', d=16, h=2, D=32, ch=16, wfmt='bf16', Ts=8)
JOBS = {        # C, NT, FR, MACC, shape, T, words of a page
    'mini': (8, 1, 1, 1, SMALL, 3, 1024),
    'path': (8, 1, 1, 1, dict(kind='vit', d=128, h=4, D=256, ch=128, Ts=8, wfmt='f16'), 8, 1024),
    'mini4': (4, 1, 1, 1, SMALL, 3, 1024),
    'llm': (8, 1, 1, 1, LLM, 11, 1024),
    'f32': (8, 1, 1, 1, dict(SMALL, wfmt='f32'), 7, 256),
    'i8': (8, 1, 1, 1, dict(SMALL, wfmt='i8'), 5, 256),
    'llm4t2': (4, 2, 1, 1, LLM, 13, 256),
}


def build(name, seed=0):
    """name+: the same job with the projections of the next head ahead"""
    C, NT, FR, MACC, kd, T, pw = JOBS[name.rstrip('+')]
    cf = hw(C, NT, FR, MACC, pw)
    cfg = V.Cfg(T=T, C=C, NT=NT, nblk=1, Lf=3, Ld=16, Ldiv=192, Lr=LR, **kd)
    md = V.mkmodel(cfg, seed)
    sh = dict(kind=cfg.kind, T=T, d=cfg.d, h=cfg.h, D=cfg.D, ch=cfg.ch, Ts=cfg.Ts, wfmt=cfg.wfmt)
    pl = PL.Plan(cf, sh, K.conv(cfg, md), mm=(0, 1, 2) if cf['NMEM'] == 3 else (0, 1, 1), ahead=name.endswith('+'))
    ref = np.ascontiguousarray(V.golden(cfg, md), np.float16).view(np.uint16)
    return cf, pl, T, ref


class Rec(S.Sys):
    """records the tokens and the loader fields of the job"""
    rec = None

    def emit(self, tok, ld=None, wait=lambda: False):
        S.Sys.emit(self, tok, ld, wait)
        if self.rec is not None:
            self.rec.append((tok, dict(self.LD0, **(ld or {}))))


def job(name, cls=S.Sys):
    cf, pl, T, ref = build(name)
    mem = S.Mem()
    img = PL.job_image(mem, BASE, cf, pl.pages(), pl.wgt, pl.inp, pl.nstore * 2 * cf['C'])
    before = IMG.copy(mem)
    m = cls(cf, mem, seed=1)
    if cls is Rec:
        m.rec = []
    res = m.run(img['desc'])
    bad = K.compare(K.outwords(mem, img, pl, cf), ref, T, pl.d) if res[0] == 0 else -1
    assert res == (0, 0) and bad == 0, (name, res, bad, m.log[-3:])
    return cf, pl, mem, img, before, m


def images(out, names):
    for name in names:
        t0 = time.time()
        d = os.path.join(out, name)
        cf, pl, mem, img, before, m = job(name)
        IMG.write_job(d, before, IMG.copy(mem), img['desc'], img['status'], cf, (0, 0))
        st = E.unpack_bytes(E.STATUS, mem.read(img['status'], 64))
        with open(os.path.join(d, 'job.txt'), 'a') as f:
            for k, n in enumerate(('plan', 'wgt', 'in', 'out')):
                for a, b in img['where'][k]:
                    f.write('%s 0x%x %d\n' % (n, a, b))
            f.write('model_cycles %d\nmodel_bubbles %d\ntokens %d\n' % (st['cycles'], st['bubbles'], pl.n_tok))
        m2 = S.Mem()
        for a, b in IMG.read_hex(d + '/in.hex'):
            m2.add(a, b)
        r2 = S.Sys(cf, m2, seed=7, bubble=0.4).run(img['desc'])
        diff = IMG.compare(IMG.read_hex(d + '/expect.hex'), IMG.read_hex(d + '/mask.hex'), IMG.copy(m2))
        assert r2 == (0, 0) and diff == 0, (r2, diff)
        print('%s: right; tokens %d pages %d weights %d B inputs %d B cycles %d bubbles %d (%.0f s)' % (
            name, pl.n_tok, len(pl.pages()), len(pl.wgt), len(pl.inp), st['cycles'], st['bubbles'], time.time() - t0), flush=True)


LDF = (('src', 3), ('fmt', 3), ('first', 1), ('last', 1), ('rew', 1), ('w0pop', 1), ('epop', 1), ('edst', 1), ('vclr', 1),
       ('tksel', 4), ('tkfirst', 1), ('ca', 10), ('store', 1))


def used(tok, ld, C, NL):
    """the fields of a record that are compared"""
    u = {'v', 'op', 'cexp', 'fd_v', 'u_v'} | {'rt%d_v' % l for l in range(NL)} | {'src', 'w0pop', 'epop', 'store'}
    op = tok['op']
    if op == 1:
        u |= {'g', 'sh'}
    if op == 2:
        u |= {'g'}
    if op in (3, 5):
        u |= {'x'}
    if op == 4:
        u |= {'tile', 'm', 's', 'a', 'ev'} | ({'en', 'eclr'} if tok['exp'][0] else set())
    if tok['fd']:
        u |= {'fd_m', 'fd_s', 'fd_a', 'fd_n'}
    uo = tok['uo']
    if uo:
        u |= {'u_ud', 'u_idx', 'u_op', 'u_fl', 'u_grp', 'ra_v', 'rb_v', 'w_v', 'u_ev'} | ({'u_en', 'u_eclr'} if uo['en'][0] else set())
        for a in ('ra', 'rb', 'w'):
            if uo[a]:
                u |= {a + '_m', a + '_s', a + '_a'}
        if uo['op'] != E.U_LSTAT:
            u |= {'c0', 'c1', 'c2', 'c3'} | ({'key'} if uo['op'] == E.U_SCORE else set())
    for l in range(NL):
        r = tok['rt'][l]
        if r:
            u |= {'rt%d_%s' % (l, n) for n in ('tile', 'kind', 'exp', 'a') + (() if r['exp'] else ('m', 's'))}
    s = ld['src']
    if s in (E.SRC_DRAM, E.SRC_REPLAY, E.SRC_CEXP):
        u.add('fmt')
    if s == E.SRC_DRAM:
        u |= {'first', 'last'}
    if s == E.SRC_REPLAY:
        u.add('rew')
    if s == E.SRC_TKEY:
        u |= {'tksel', 'tkfirst'}
    if s == E.SRC_CONST:
        u.add('ca')
    if ld['epop']:
        u.add('edst')
        if ld['edst']:
            u.add('vclr')
    return u


def seq(out, names):
    os.makedirs(out, exist_ok=True)
    for name in names:
        cf, pl, mem, img, before, m = job(name, Rec)
        C, NL = cf['C'], 1 if cf['FR'] == 1 else 2
        EW = max(1, (cf['NEXP'] - 1).bit_length())
        fields = [f for f in bus4_fields('', C, cf['AW'], EW, NL)] + list(LDF)
        v, k = Vec('seq_' + name, fields, 'one record is one token, in the order of issue; bubbles are not recorded'), Vec('mask_' + name, fields)
        for tok, ld in m.rec:
            st = int(any(r is not None and r['kind'] == E.K_STORE for r in tok['rt']))
            t = dict(tok, col=[0] * C)
            ca = tok.get('ca', 0) if ld['src'] == E.SRC_CONST else 0
            row = bus4_vals(t, C, NL) + [ld[n] for n, _ in LDF[:-2]] + [ca, st]
            u = used(tok, ld, C, NL)
            v.add(*row)
            k.add(*[(1 << w) - 1 if n in u else 0 for n, w in fields])
        v.write(out, 0, 0)
        k.write(out, 0, 0)
        pg = pl.pages()
        with open(os.path.join(out, 'pages_%s.hex' % name), 'w') as f:
            f.write('// %d pages of %d words of 64 bits\n' % (len(pg), cf['PAGE_W']))
            for p in pg:
                for w in list(p) + [0] * (cf['PAGE_W'] - len(p)):
                    f.write('%016x\n' % w)
        with open(os.path.join(out, 'seq_%s.txt' % name), 'w') as f:
            f.write('pages %d\n' % len(pg) + ''.join('%s %s\n' % (a, cf[a]) for a in sorted(cf)))
        print('%s: %d tokens of the plan, %d records, %d pages' % (name, pl.n_tok, len(m.rec), len(pg)), flush=True)


if __name__ == '__main__':
    what, out, names = sys.argv[1], sys.argv[2], sys.argv[3:]
    {'images': images, 'seq': seq}[what](out, names or list(JOBS))

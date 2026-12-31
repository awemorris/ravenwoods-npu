# v2 の cycle の model。出力を置く形、FP16 の活性、行と列の指数で揃えた 48 bit の和、tile ごとの端の unit（FP32）。
# 時間の単位は token（泡は tile の完全な 1 cycle の停止なので、token の順で書いた時刻は泡で変わらない）。
import numpy as np, sys, time
from collections import Counter
import os
import v32_num
if os.environ.get('SA_ACC'): v32_num.ACC_BITS = int(os.environ['SA_ACC']) - 1
from v32_num import *
ACC_BITS = v32_num.ACC_BITS
np.seterr(all='ignore')
MACRO = {'x': 0, 'Q': 0, 'P': 0, 'h': 1, 'o': 1, 'S': 1, 'rot': 1, 'K': 2, 'V': 2, 'A': 2, 'y32': 1, 'p32': 1}
S16 = W16                                     # FP16 の面に書く規則（飽和・NaN → 0、status）
NINF = F16(-np.inf)

class Cfg:
    def __init__(s, **k):
        s.kind = 'vit'; s.T = 13; s.C = 4; s.NT = 4; s.d = 32; s.h = 2; s.D = 64; s.ch = 32; s.Ts = 64
        s.Lf = 2; s.Ld = 6; s.Ldiv = 8; s.Lr = 0; s.ring = True; s.tinyw = 0.0; s.deadq = (); s.xscale = 1.0; s.garbage = True; s.wfmt = 'f16'; s.nblk = 2; s.SLK = None; s.waits = True; s.eps = F32(1e-5)
        s.__dict__.update(k)
        s.R = s.NT * s.C; s.F = -(-s.T // s.R); s.dh = s.d // s.h; s.SLK = 2 * s.C if s.SLK is None else s.SLK
        s.cs = F32(np.log2(np.e) / np.sqrt(s.dh)); s.causal = s.kind == 'llm'

# ---------------- model（乱数。形だけを使う） ----------------
def mkw(rng, din, dout, fmt, sc, tiny=0.0):
    w = rng.normal(0, sc, (din, dout))
    if tiny and fmt in ('bf16', 'f32'):                                # 列の最大より 2^-63 以上小さい重みを混ぜる（別の乱数。他の形の値は変えない）
        r2 = np.random.default_rng(din * 1000 + dout); w = w * np.where(r2.random((din, dout)) < tiny, 2.0 ** -r2.integers(60, 85, (din, dout)), 1.0)
    w *= np.exp(rng.normal(0, 1.0, (din, dout)) * (rng.random((din, dout)) < .1))      # 桁の違う重みを混ぜる
    if fmt == 'f16': return w.astype(F16)
    if fmt == 'bf16': return (w.astype(F32).view(np.uint32) & 0xffff0000).view(F32)
    if fmt == 'i8': return np.clip(np.round(w / sc * 40), -128, 127).astype(np.int64)
    if fmt == 'f32': return w.astype(F32)
    raise ValueError
def mkmodel(cf, seed=0):
    rng = np.random.default_rng(seed); d, D = cf.d, cf.D; blks = []
    for b in range(cf.nblk):
        m = {}
        for nm, (a, c) in dict(q=(d, d), k=(d, d), v=(d, d), o=(d, d), w1=(d, D), w2=(D, d)).items():
            m[nm] = mkw(rng, a, c, cf.wfmt, 1 / np.sqrt(a), cf.tinyw)
            m['b' + nm] = F32(rng.normal(0, .1, c).astype(F16)) if cf.kind == 'vit' else np.zeros(c, F32)
            m['s' + nm] = F32(1 / np.sqrt(a) / 40 * rng.uniform(.5, 2, c)) if cf.wfmt == 'i8' else np.ones(c, F32)
        if cf.kind == 'llm': m['w3'] = mkw(rng, d, D, cf.wfmt, 1 / np.sqrt(d), cf.tinyw); m['sw3'] = np.ones(D, F32)
        for n in ('g1', 'g2'): m[n] = F32(rng.normal(1, .2, d).astype(F16))
        for n in ('e1', 'e2'): m[n] = F32(rng.normal(0, .1, d).astype(F16)) if cf.kind == 'vit' else np.zeros(d, F32)
        blks.append(m)
    x0 = rng.normal(0, 1, (cf.T, d)) * cf.xscale; x0[:, 3] *= 30                                    # 外れ値の channel
    pos = np.arange(cf.T)[:, None] * (10000.0 ** (-np.arange(cf.dh // 2) / (cf.dh // 2)))[None, :]
    rot = np.zeros((cf.T, cf.dh), F16); rot[:, 0::2] = np.cos(pos); rot[:, 1::2] = np.sin(pos)
    return dict(blks=blks, x0=x0.astype(F16), rot=rot)
def wgroup(W, fmt, k0, k1, j0, j1):
    if fmt == 'f32':                                               # 上 12 bit と下 12 bit。列の基準と shift は共通
        s, hi, e, wf = wparts(W[k0:k1, j0:j1], 'f32hi'); _, lo, _, _ = wparts(W[k0:k1, j0:j1], 'f32lo'); ec = colexp(hi * 4096 + lo, e, 0)
        sh = np.maximum(ec[None, :] - e, 0); far = sh >= 63; FARW[0] += int(far.sum())           # 列の最大との差が 63 以上の重みは仮数 0（公開の §3.1）
        return s, (np.where(far, 0, hi), np.where(far, 0, lo)), np.minimum(sh, 63), ec, wf, 12
    s, sig, e, wf = wparts(W[k0:k1, j0:j1], fmt); ec = colexp(sig, e, 0)
    sh = np.maximum(ec[None, :] - e, 0); far = (sh >= 63) & (sig != 0); FARW[0] += int(far.sum())
    return s, np.where(far, 0, sig), np.minimum(sh, 63), ec, wf, int(max(1, sig.max())).bit_length()
FARW = [0]
def pexp_of(a):
    _, sig, e = parts16(a); return np.max(np.where(sig != 0, e, -14), axis=-1)

# ---------------- 端の unit の式（model と参照が共有） ----------------
def f_lin(v, c1, actk, c0=F32(1)): return S16(act(F32(F32(v * c0) + c1), actk))
def f_mul(v, a, c0=F32(1)): return S16(F32(v * c0) * F32(a))
def f_res(v, c1, xo, c0=F32(1)): return S16(F32(F32(F32(v * c0) + c1) + F32(xo)))
def f_res2(v, yv, xo, c0=F32(1)): return S16(F32(F32(F32(v * c0) + F32(yv)) + F32(xo)))
def f_score(v, cs): return S16(F32(v) * cs)
def f_normap(x, mu, rstd, g, b): return S16(F32(F32(F32(x) - mu) * F32(rstd * g)) + b)
def f_pvacc(v, b, o, a): return S16(F32(F32(v) * b) + F32(F32(o) * a))
def f_rot(q0, q1, c, s): return S16(F32(F32(q0) * F32(c)) - F32(F32(q1) * F32(s))), S16(F32(F32(q0) * F32(s)) + F32(F32(q1) * F32(c)))
def f_yac(v, c1, yo, c0=F32(1)): return F32(F32(F32(v * c0) + c1) + F32(yo))                # chunk の途中の和は FP32 で置く
def f_pv32(v, b, o32, a): return F32(F32(F32(v) * b) + F32(F32(o32) * a))
def f_nstat(mu, SA, SB, d, eps, ln):
    dm = F32(SA / F32(d)); var = F32(SB / F32(d)) - (F32(dm * dm) if ln else F32(0)); var = np.where(var < 0, F32(0), var).astype(F32)   # 負の分散は 0（NaN はそのまま）
    return (F32(mu + dm) if ln else F32(mu * 0)), F32(F32(1) / np.sqrt(F32(var + eps)))
# ---------------- plan を作る ----------------
class Build:
    def __init__(s, cf, md):
        s.cf, s.md = cf, md; s.n = 0; s.main = []; s.bytes = []; s.uops = {}; s.launch = {}; s.occ = {}; s.rocc = {}
        s.ready = {}; s.seqfree = 0; s.lastL = -1; s.lastArr = -1; s.st = Counter(); s.wid = 0; s.words = {}; s.bufdone = 0
        s.nop(cf.Lf, 'start')
        for b in range(cf.nblk): s.block(b)
        s.nop(max(0, max(s.uops) + 1 - s.n) + cf.Ld + 4, 'end')
    # --- 基本 ---
    def emit(s, tok, nb=0): s.main.append(tok); s.bytes.append(nb); s.n += 1
    def nop(s, k, why):
        for _ in range(k): s.emit(('NOP',)); s.st[why] += 1
    def until(s, t, why):
        if s.cf.waits: s.nop(max(0, t - s.n), why)
    def free(s, m, t): return (m, t) not in s.occ and (m, t) not in s.rocc
    def rd(s, pl, st): return s.ready.get((pl, st), 0) if s.cf.waits else 0
    def mac(s, pl, st, idx, w, G, nb=0, tsh=0):
        cf = s.cf; m = MACRO[pl]
        while s.n - cf.Lf < s.rd(pl, st) or (cf.waits and not s.free(m, s.n - cf.Lf)): s.nop(1, 'feed')
        s.occ[(m, s.n - cf.Lf)] = s.occ.get((m, s.n - cf.Lf), 0) + 1; s.st['MAC'] += 1
        s.emit(('MAC', pl, st, idx, w, G, tsh), nb)
    def drn(s):
        s.until(s.bufdone, 'buf')                                   # 前の組の抜いた値を処理し終えてから
        t0 = s.n
        for j in range(s.cf.C): s.emit(('DRN', j)); s.st['DRN'] += 1
        return t0
    def usched(s, earliest, acc, fn, nsl=1, why=None):
        """端の unit の op を置く。acc = [(macro, offset)] の読み書き。fn は model の実行の時に呼ぶ。"""
        t = max(earliest, 0) if s.cf.waits else max(earliest, 0)
        while True:
            if all((t + i) not in s.uops for i in range(nsl)) and (not s.cf.waits or all(s.free(m, t + o) for m, o in acc)): break
            t += 1
        for i in range(nsl): s.uops[t + i] = fn if i == 0 else None
        for m, o in acc: s.occ[(m, t + o)] = s.occ.get((m, t + o), 0) + 1
        return t
    def fetch(s, g, pl, st, idx, exps=False):
        cf = s.cf; lead = (2 * cf.NT if cf.ring else 2 * g) + 2 + cf.Lr; m = MACRO[pl]      # ring: 往復は全 tile で 2·NT
        L = max(s.lastL + 1, s.lastArr + 1 - lead, s.rd(pl, st), s.n - lead - cf.SLK, 0)
        while cf.waits and not exps and ((m, L) in s.occ or g in s.rocc.get((m, L), ())): L += 1
        s.until(L + lead, 'ret')
        s.wid += 1; s.launch.setdefault(L, []).append((s.wid, g, pl, st, idx, exps)); s.words[s.wid] = [L + lead, s.n]
        if not exps: s.rocc.setdefault((m, L), set()).add(g)
        s.lastL, s.lastArr = L, L + lead
        return s.wid
    # --- 抜いた値の処理（組ごと）。kind ごとに SRAM の使い方が違う ---
    def drain(s, t0, st, mk, acc, last=False):
        """t0 = DRN の最初の token。mk(r, j) が op を作る。戻りは書き先が見える時刻。"""
        cf = s.cf; vis = 0
        for j in range(cf.C):
            for r in range(cf.C):
                t = s.usched(t0 + j + 1, acc, mk(r, j)); vis = max(vis, t + cf.Ld + 1)
        s.bufdone = max(s.bufdone, vis - cf.Ld)
        return vis
    def epass(s, earliest, items, acc, nsl=1):
        vis = 0
        for it in items:
            t = s.usched(earliest, acc, it, nsl); vis = max(vis, t + cf_Ld(s) + nsl)
        return vis
    def seq(s, earliest, fn):
        t = s.usched(max(earliest, s.seqfree), [], fn); s.seqfree = t + s.cf.Ldiv
        return t + s.cf.Ldiv + 1
    # --- 線形の層（1 つの行列の列 j0..j1、入力 k0..k1 を面 pl から） ---
    def linear(s, W, pl, k0, k1, j0, j1, mkop, acc, dst=None, koff=0):
        cf = s.cf; fmt = cf.wfmt; nbw = {'i8': 1, 'f16': 2, 'bf16': 2, 'f32': 4}[fmt]; vis = 0
        for c0 in range(j0, j1, cf.C):
            sg, sig, shw, ec, wf, wb = wgroup(W, fmt, k0, k1, c0, c0 + cf.C); G = gseg(k1 - k0, wb)
            for st in range(cf.F):
                for ps, sg1 in enumerate(sig if fmt == 'f32' else (sig,)):       # FP32 は同じ組を 2 回流す（2 回目は積を 12 bit 下に置く）
                    for k in range(k0, k1):
                        s.mac(pl, st, k - koff, ('W', sg[k - k0], sg1[k - k0], shw[k - k0]), G, nb=cf.C * nbw if st == 0 and ps == 0 else 0, tsh=12 * ps)
                t0 = s.drn()
                vis = max(vis, s.drain(t0, st, lambda r, j, st=st, c0=c0, ec=ec, wf=wf, G=G: mkop(st, r, j, c0 + j, int(ec[j]) - wf - G - 10), acc))
                if dst: s.ready[(dst, st)] = vis
        return vis
    # --- 1 block ---
    def block(s, b):
        cf, m = s.cf, s.md['blks'][b]; C, d, dh, F = cf.C, cf.d, cf.dh, cf.F; ln = cf.kind == 'vit'
        M0, M1, M2 = 0, 1, 2
        def norm(g, e):
            t = max(s.ready.get(('x', st), 0) for st in range(F)); vis = 0
            for st in range(F):
                for r in range(C): t2 = s.seq(t, ('NSTAT', st, r, ln))
                its = [('NORMAP', st, r, k, g[k], e[k]) for k in range(d) for r in range(C)]
                vis = s.epass(t2, its, [(M0, 0), (M1, cf.Ld)]); s.ready[('h', st)] = vis
        norm(m['g1'], m['e1'])
        for hd in range(cf.h):
            c0 = hd * dh
            for nm, pl in (('q', 'Q'), ('k', 'K'), ('v', 'V')):
                s.linear(m[nm], 'h', 0, d, c0, c0 + dh, lambda st, r, j, col, E, pl=pl, nm=nm, c0=c0: ('LIN', st, r, j, E, m['b' + nm][col], None, pl, col - c0, col == c0, m['s' + nm][col]), [(MACRO[pl], cf.Ld)], dst=pl)
                if cf.kind == 'llm' and nm != 'v':
                    for st in range(F):
                        its = [('ROT', st, r, pl, i) for i in range(0, dh, 2) for r in range(C)]
                        s.ready[(pl, st)] = s.epass(s.ready[(pl, st)], its, [(MACRO[pl], 0), (M1, 0), (MACRO[pl], 1), (M1, 1), (MACRO[pl], cf.Ld + 1), (MACRO[pl], cf.Ld + 2)], nsl=2)
            erefs = [s.fetch(g, 'V', st, 0, exps=True) for st in range(F) for g in range(cf.NT)]
            nch = -(-cf.T // cf.Ts)
            for qs in range(F):
                for chk in range(nch):
                    kl, kh = chk * cf.Ts, min(cf.T, (chk + 1) * cf.Ts); vis = 0
                    # QK: key の組（set ks、tile g）ごと
                    for kg in range(kl // C, -(-kh // C)):
                        ks, g = divmod(kg, cf.NT); eid = s.fetch(g, 'K', ks, 0, exps=True); G = gseg(dh, 11)
                        for i in range(dh):
                            wd = s.fetch(g, 'K', ks, i); s.mac('Q', qs, i, ('K', wd, eid), G)
                        t0 = s.drn()
                        vis = max(vis, s.drain(t0, qs, lambda r, j, kg=kg, eid=eid, G=G, kl=kl: ('SCORE', qs, r, j, -10 - G, eid, kg * C + j, kg * C + j - kl, kg * C == kl and j == 0), [(M1, cf.Ld)]))
                    s.ready[('S', qs)] = vis
                    # exp の pass（要素の順、行は交互）
                    its = [('EXP', qs, r, a, a == 0) for a in range(kh - kl) for r in range(C)]
                    vis = s.epass(vis, its, [(M1, 0), (M0, cf.Ld)]); s.ready[('P', qs)] = vis
                    last = chk == nch - 1
                    for r in range(C): t2 = s.seq(vis, ('CHK', qs, r, chk == 0, last))
                    # PV
                    Gp = gseg(kh - kl, 11); visw = 0
                    for cg in range(0, dh, C):
                        for kg in range(kl // C, -(-kh // C)):
                            ks, g = divmod(kg, cf.NT); ids = [s.fetch(g, 'V', ks, cg + c) for c in range(C)]
                            for r in range(C):
                                if kl <= kg * C + r < kh: s.mac('P', qs, kg * C + r - kl, ('V', tuple(ids), r, tuple(erefs)), Gp)
                        s.until(t2, 'recip'); t0 = s.drn()
                        acc = ([] if chk == 0 else [(M1, 0), (M1, 1)]) + ([(M1, cf.Ld)] if last else [(M1, cf.Ld), (M1, cf.Ld + 1)])   # 途中の chunk は FP32（2 語）
                        visw = max(visw, 1 + s.drain(t0, qs, lambda r, j, cg=cg, Gp=Gp, chk=chk, c0=c0, last=last: ('PV', qs, r, j, -10 - Gp - 10, tuple(erefs), c0 + cg + j, chk == 0, c0 + cg + j == 0, last, cg + j), acc))
                    s.ready[('o', qs)] = visw
                    if not last: s.until(visw, 'chunk')
        # 出力の重み、残差
        def res(first, lastc, stat): return lambda st, r, j, col, E: ('RES', st, r, j, E, m[first][col] if first else F32(0), col, stat)
        s.linear(m['o'], 'o', 0, d, 0, d, lambda st, r, j, col, E: ('RES', st, r, j, E, m['bo'][col], col, ln, m['so'][col]), [(M0, 0), (M0, cf.Ld)], dst='x')
        norm(m['g2'], m['e2'])
        nc = cf.D // cf.ch
        for c in range(nc):
            a0 = c * cf.ch; akt = 'gelu' if ln else 'silu'
            s.linear(m['w1'], 'h', 0, d, a0, a0 + cf.ch, lambda st, r, j, col, E, a0=a0: ('LIN', st, r, j, E, m['bw1'][col], akt, 'A', col - a0, col == a0, m['sw1'][col]), [(M2, cf.Ld)], dst='A')
            if not ln:
                s.linear(m['w3'], 'h', 0, d, a0, a0 + cf.ch, lambda st, r, j, col, E, a0=a0: ('GLU', st, r, j, E, col - a0, col == a0, m['sw3'][col]), [(M2, 0), (M2, cf.Ld)], dst='A')
            if nc == 1:
                s.linear(m['w2'], 'A', a0, a0 + cf.ch, 0, d, lambda st, r, j, col, E: ('RES', st, r, j, E, m['bw2'][col], col, ln, m['sw2'][col]), [(M0, 0), (M0, cf.Ld)], dst='x', koff=a0)
            elif c < nc - 1:
                s.linear(m['w2'], 'A', a0, a0 + cf.ch, 0, d, lambda st, r, j, col, E, c=c: ('YAC', st, r, j, E, m['bw2'][col] if c == 0 else F32(0), col, c == 0, m['sw2'][col]), [(M1, cf.Ld), (M1, cf.Ld + 1)] if c == 0 else [(M1, 0), (M1, 1), (M1, cf.Ld), (M1, cf.Ld + 1)], koff=a0)
            else:
                s.linear(m['w2'], 'A', a0, a0 + cf.ch, 0, d, lambda st, r, j, col, E: ('RES2', st, r, j, E, col, ln, m['sw2'][col]), [(M1, 0), (M1, 1), (M0, 0), (M0, cf.Ld)], dst='x', koff=a0)
def cf_Ld(s): return s.cf.Ld

# ---------------- 実行（値と、SRAM の port の検査） ----------------
class Eng:
    def __init__(s, cf, md, B):
        s.cf, s.md, s.B = cf, md, B; C, NT, F = cf.C, cf.NT, cf.F
        sz = dict(x=cf.d, h=cf.d, o=cf.d, Q=cf.dh, K=cf.dh, V=cf.dh, rot=cf.dh, S=cf.Ts, P=cf.Ts, A=cf.ch)
        s.mem = {k: np.zeros((F, NT, C, n), F16) for k, n in sz.items()}
        s.pexp = {k: np.full((F, NT, C), -14, np.int64) for k in sz}
        s.mem['y32'] = np.zeros((F, NT, C, cf.d), F32); s.mem['p32'] = np.zeros((F, NT, C, cf.dh), F32)
        z = lambda v=0: np.full((F, NT, C), v, F32)
        s.mu, s.rstd, s.SA, s.SB, s.sum, s.inv, s.ca, s.cb, s.M, s.Sg = z(), z(), z(), z(), z(), z(), z(), z(), z(), z()
        s.mx = np.full((F, NT, C), NINF, F16)
        tt = np.arange(F * NT * C).reshape(F, NT, C); s.tok = tt
        for nm, src in (('x', md['x0']), ('rot', md['rot'])):
            fl = s.mem[nm].reshape(F * NT * C, -1); fl[:cf.T] = src
        u = F32(md['x0']) ; SA = np.cumsum(u, axis=1, dtype=F32)[:, -1]; SB = np.cumsum(u * u, axis=1, dtype=F32)[:, -1]   # 読み込みの時の統計
        s.SA.reshape(-1)[:cf.T] = SA; s.SB.reshape(-1)[:cf.T] = SB
        s.acc = acc_zeros((NT, C, C)); s.buf = acc_zeros((NT, C, C)); s.eb = np.zeros((NT, C), np.int64)
        s.pend = {}; s.top = {}; s.cache = {}; s.conf = 0; s.late = 0; s.maxacc = 0
        if cf.garbage:                                              # token の居ない行: SRAM と行の register は不定（Inf・NaN の並びも入る）
            g = np.random.default_rng(99)
            for k, a in s.mem.items():
                fl = a.reshape(F * NT * C, -1)[cf.T:]; n = fl.size
                if a.dtype == F16: fl[:] = g.integers(0, 65536, n, dtype=np.uint16).view(F16).reshape(fl.shape)
                else: fl[:] = g.integers(0, 2 ** 32, n, dtype=np.uint32).view(F32).reshape(fl.shape)
            for a in (s.mu, s.rstd, s.SA, s.SB, s.sum, s.ca, s.cb, s.M, s.Sg): a.reshape(-1)[cf.T:] = np.nan
            s.mx.reshape(-1)[cf.T:] = np.nan
    def vm(s, st, r): return s.tok[st][:, r] < s.cf.T
    def wr(s, t, fn): s.pend.setdefault(t, []).append(fn)
    def setp(s, pl, st, r, idx, val, clr):
        vm = s.vm(st, r)
        def f():
            if clr: s.pexp[pl][st][:, r] = -14                       # clr は全ての行に効く。更新は token の居る行だけ
            s.mem[pl][st][vm, r, idx] = val[vm]; _, sig, e = parts16(val)
            s.pexp[pl][st][vm, r] = np.maximum(s.pexp[pl][st][:, r], np.where(sig != 0, e, -14))[vm]
        return f
    def run(s):
        cf, B = s.cf, s.B; C = cf.C; N = len(B.main); feedq = {}
        for (m, t), c in B.occ.items():
            if c > 1 or (m, t) in B.rocc: s.conf += 1
        for t in range(N):
            for f in s.pend.pop(t, ()): f()
            for wid, g, pl, st, idx, exps in B.launch.get(t, ()):
                s.top[wid] = s.pexp[pl][st][g].copy() if exps else s.mem[pl][st][g, :, idx].copy()
            if t + cf.Lf < N and B.main[t + cf.Lf][0] == 'MAC':
                _, pl, st, idx, w, G, tsh = B.main[t + cf.Lf]
                sg, sig, e = parts16(s.mem[pl][st][:, :, idx]); feedq[t + cf.Lf] = (sg, sig, np.maximum(s.pexp[pl][st] - e, 0), s.pexp[pl][st].copy())
            op = B.uops.get(t)
            if op is not None: s.unit(t, op)
            tk = B.main[t]
            if tk[0] == 'MAC':
                _, pl, st, idx, w, G, tsh = tk; sg, sig, shx, er = feedq.pop(t)
                if w[0] == 'W': ws, wsig, wsh = w[1], w[2], w[3]
                elif w[0] == 'K':
                    if B.words[w[1]][0] > t or w[1] not in s.top or w[2] not in s.top: s.late += 1
                    z = np.zeros(C, F16); ws, wsig, we = parts16(s.top.get(w[1], z)); wsh = np.maximum(s.top.get(w[2], np.zeros(C, np.int64)) - we, 0)
                else:
                    if max(B.words[i][0] for i in w[1]) > t or any(i not in s.top for i in w[1]): s.late += 1
                    v = np.array([s.top.get(i, np.zeros(C, F16))[w[2]] for i in w[1]], F16); ws, wsig, we = parts16(v); wsh = np.maximum(s.eref(w[3]) - we, 0)
                p = pshift(sig[:, :, None] * wsig[None, None, :], shx[:, :, None] + wsh[None, None, :] + tsh, G)
                s.acc += sg[:, :, None] * ws[None, None, :] * p; s.eb = er; s.maxacc = max(s.maxacc, int(np.abs(s.acc).max()))
            elif tk[0] == 'DRN':
                s.buf[:, :, tk[1]] = s.acc[:, :, 0]; s.acc[:, :, :-1] = s.acc[:, :, 1:]; s.acc[:, :, -1] = 0
                if tk[1] == 0: s.ebs = s.eb.copy()
        for t in sorted(s.pend):
            for f in s.pend[t]: f()
    def eref(s, ids):
        if ids not in s.cache: s.cache[ids] = int(max(s.top.get(i, np.full(1, -14)).max() for i in ids))
        return s.cache[ids]
    def unit(s, t, op):
        FL.mask = s.vm(op[1], op[2]); s.unit1(t, op); FL.mask = None
    def unit1(s, t, op):
        cf = s.cf; k = op[0]; st, r = op[1], op[2]; L = t + cf.Ld + 1; mem = s.mem; vm = s.vm(st, r)
        def setr(a, v): a[st][vm, r] = (np.zeros(vm.shape, a.dtype) + v)[vm]
        if k in ('LIN', 'GLU', 'RES', 'SCORE', 'PV', 'YAC', 'RES2'):
            j = op[3]; v = to_f32(s.buf[:, r, j], s.ebs[:, r] + op[4])
        if k == 'LIN':
            _, _, _, _, _, c1, akt, pl, idx, clr, c0 = op; s.wr(L, s.setp(pl, st, r, idx, f_lin(v, c1, akt, c0), clr))
        elif k == 'GLU':
            idx, clr = op[5], op[6]; s.wr(L, s.setp('A', st, r, idx, f_mul(v, mem['A'][st][:, r, idx], op[7]), clr))
        elif k == 'YAC':
            _, _, _, _, _, c1, col, first, c0 = op
            y = f_yac(v, c1, F32(0) if first else mem['y32'][st][:, r, col], c0)
            def f(y=y, col=col): mem['y32'][st][vm, r, col] = y[vm]
            s.wr(L + 1, f)
        elif k in ('RES', 'RES2'):
            if k == 'RES': _, _, _, _, _, c1, col, stat, c0 = op; y = f_res(v, c1, mem['x'][st][:, r, col], c0)
            else: _, _, _, _, _, col, stat, c0 = op; y = f_res2(v, mem['y32'][st][:, r, col], mem['x'][st][:, r, col], c0)
            def f(y=y, col=col, stat=stat):
                mem['x'][st][vm, r, col] = y[vm]
                if stat is not None:
                    if col == 0: setr(s.SA, 0); setr(s.SB, 0)
                    u = F32(F32(y) - (s.mu[st][:, r] if stat else F32(0))); setr(s.SA, F32(s.SA[st][:, r] + u)); setr(s.SB, F32(s.SB[st][:, r] + F32(u * u)))
            s.wr(L, f)
        elif k == 'SCORE':
            _, _, _, _, _, eid, key, a, first = op; v = to_f32(s.buf[:, r, j], s.ebs[:, r] + op[4] + int(s.top.get(eid, np.zeros(cf.C, np.int64))[j]) - 10)
            y = f_score(v, cf.cs); tk = s.tok[st][:, r]
            y = np.where((key >= cf.T) | (cf.causal & (key > tk)) | np.isin(tk, list(cf.deadq)), NINF, y)      # mask の −∞ は飽和の例外（status を立てない）
            def f(y=y, a=a, first=first):
                if first: setr(s.mx, NINF)
                mem['S'][st][vm, r, a] = y[vm]; setr(s.mx, np.maximum(s.mx[st][:, r], y))
            s.wr(L, f)
        elif k == 'EXP':
            a, clr = op[3], op[4]; p = exp_p(s.mx[st][:, r], mem['S'][st][:, r, a])
            def f(p=p, a=a, clr=clr):
                if clr: setr(s.sum, 0)
                setr(s.sum, F32(s.sum[st][:, r] + F32(p))); s.setp('P', st, r, a, p, clr)()
            s.wr(L, f)
        elif k == 'CHK':
            first, last = op[3], op[4]; mc = F32(s.mx[st][:, r]); sc = s.sum[st][:, r].copy()
            M2, a, b, S2 = chk(first, last, s.M[st][:, r], s.Sg[st][:, r], mc, sc)
            def f(M2=M2, a=a, b=b, S2=S2): setr(s.M, M2); setr(s.ca, a); setr(s.cb, b); setr(s.Sg, S2)
            s.wr(t + cf.Ldiv + 1, f)
        elif k == 'PV':
            _, _, _, _, _, erefs, col, first, clr, last, hc = op; v = to_f32(s.buf[:, r, j], s.ebs[:, r] + op[4] + s.eref(erefs))
            y = f_pv32(v, s.cb[st][:, r], F32(0) if first else mem['p32'][st][:, r, hc], s.ca[st][:, r])
            if last: s.wr(L, s.setp('o', st, r, col, S16(y), clr))                    # 最後の chunk だけ FP16 の面に書く（行の指数もここで取る）
            else:
                def f(y=y, hc=hc): mem['p32'][st][vm, r, hc] = y[vm]
                s.wr(L + 1, f)
        elif k == 'NSTAT':
            mu, rs = f_nstat(s.mu[st][:, r], s.SA[st][:, r], s.SB[st][:, r], cf.d, cf.eps, op[3])
            def f(mu=mu, rs=rs): setr(s.mu, mu); setr(s.rstd, rs)
            s.wr(t + cf.Ldiv + 1, f)
        elif k == 'NORMAP':
            _, _, _, idx, g, e = op; s.wr(L, s.setp('h', st, r, idx, f_normap(mem['x'][st][:, r, idx], s.mu[st][:, r], s.rstd[st][:, r], g, e), idx == 0))
        elif k == 'ROT':
            pl, i = op[3], op[4]; y0, y1 = f_rot(mem[pl][st][:, r, i], mem[pl][st][:, r, i + 1], mem['rot'][st][:, r, i], mem['rot'][st][:, r, i + 1])
            s.wr(L + 1, s.setp(pl, st, r, i, y0, i == 0)); s.wr(L + 2, s.setp(pl, st, r, i + 1, y1, False))

# ---------------- 参照（同じ式を、普通の順で） ----------------
def g_lin(X, W, fmt, k0, k1, j0, j1):
    sx, gx, ex = parts16(X); er = pexp_of(X); out = np.zeros((X.shape[0], j1 - j0), F32)
    sg, sig, shw, ec, wf, wb = wgroup(W, fmt, k0, k1, j0, j1); G = gseg(k1 - k0, wb); t = np.maximum(er[:, None] - ex, 0)[:, :, None] + shw[None]
    if fmt == 'f32': p = pshift(gx[:, :, None] * sig[0][None], t, G) + pshift(gx[:, :, None] * sig[1][None], t + 12, G)
    else: p = pshift(gx[:, :, None] * sig[None], t, G)
    S = np.sum(sx[:, :, None] * sg[None] * p, axis=1)
    return to_f32(S, (er[:, None] - 10 - G) + (ec[None, :] - wf))
def g_fp(X, Kt, G):                                             # X [T,n] と Kt [n, m]（FP16）。列の基準は列ごと
    sx, gx, ex = parts16(X); er = pexp_of(X); sk, gk, ek = parts16(Kt); ec = np.max(np.where(gk != 0, ek, -14), axis=0)
    p = pshift(gx[:, :, None] * gk[None], np.maximum(er[:, None] - ex, 0)[:, :, None] + np.maximum(ec[None] - ek, 0)[None], G)
    return np.sum(sx[:, :, None] * sk[None] * p, axis=1), er, ec
def golden(cf, md):
    T, d, dh, C = cf.T, cf.d, cf.dh, cf.C; ln = cf.kind == 'vit'; fmt = cf.wfmt
    x = md['x0'].copy(); u = F32(x); SA = np.cumsum(u, 1, dtype=F32)[:, -1]; SB = np.cumsum(u * u, 1, dtype=F32)[:, -1]; mu = np.zeros(T, F32)
    def colgroups(X, W, k0, k1, j0, j1): return np.concatenate([g_lin(X, W, fmt, k0, k1, c, c + C) for c in range(j0, j1, C)], 1)
    def stats(xn, mu):
        u = F32(F32(xn) - (mu[:, None] if ln else F32(0))); return np.cumsum(u, 1, dtype=F32)[:, -1], np.cumsum(F32(u * u), 1, dtype=F32)[:, -1]
    for m in md['blks']:
        for half in (0, 1):
            mu, rstd = f_nstat(mu, SA, SB, d, cf.eps, ln)
            h = f_normap(x, mu[:, None], rstd[:, None], m['g2' if half else 'g1'][None], m['e2' if half else 'e1'][None])
            if half == 0:
                o = np.zeros((T, d), F16)
                for hd in range(cf.h):
                    c0 = hd * dh; q, k, v = [f_lin(colgroups(h, m[n], 0, d, c0, c0 + dh), m['b' + n][None, c0:c0 + dh], None, m['s' + n][None, c0:c0 + dh]) for n in 'qkv']
                    if not ln:
                        for a in (q, k): a[:, 0::2], a[:, 1::2] = f_rot(a[:, 0::2], a[:, 1::2], md['rot'][:, 0::2], md['rot'][:, 1::2])
                    S, er, ec = g_fp(q, k.T.copy(), gseg(dh, 11)); sc = f_score(to_f32(S, er[:, None] - 10 - gseg(dh, 11) + ec[None] - 10), cf.cs)
                    if cf.causal: sc = np.where(np.arange(T)[None] > np.arange(T)[:, None], NINF, sc)
                    if cf.deadq: sc[list(cf.deadq), :] = NINF
                    eref = int(pexp_of(v).max()); M = Sg = None; o32 = np.zeros((T, dh), F32)
                    for kl in range(0, T, cf.Ts):
                        kh = min(T, kl + cf.Ts); s_ = sc[:, kl:kh]; mc = s_.max(1); P = exp_p(mc[:, None], s_); sm = np.cumsum(F32(P), 1, dtype=F32)[:, -1]
                        Gp = gseg(kh - kl, 11); sx, gx, ex = parts16(P); er = pexp_of(P); sv, gv, ev = parts16(v[kl:kh])
                        p = pshift(gx[:, :, None] * gv[None], np.maximum(er[:, None] - ex, 0)[:, :, None] + np.maximum(eref - ev, 0)[None], Gp)
                        vv = to_f32(np.sum(sx[:, :, None] * sv[None] * p, 1), er[:, None] - 10 - Gp + eref - 10); mc = F32(mc)
                        M, a, b, Sg = chk(kl == 0, kh == T, M, Sg, mc, sm)
                        o32 = f_pv32(vv, b[:, None], F32(0) if kl == 0 else o32, a[:, None])
                    o[:, c0:c0 + dh] = S16(o32)
                x = f_res(colgroups(o, m['o'], 0, d, 0, d), m['bo'][None], x, m['so'][None])
            else:
                nc = cf.D // cf.ch
                for c, a0 in enumerate(range(0, cf.D, cf.ch)):
                    A = f_lin(colgroups(h, m['w1'], 0, d, a0, a0 + cf.ch), m['bw1'][None, a0:a0 + cf.ch], 'gelu' if ln else 'silu', m['sw1'][None, a0:a0 + cf.ch])
                    if not ln: A = f_mul(colgroups(h, m['w3'], 0, d, a0, a0 + cf.ch), A)
                    v2 = colgroups(A, m['w2'], a0, a0 + cf.ch, 0, d)
                    if nc == 1: x = f_res(v2, m['bw2'][None], x, m['sw2'][None])
                    elif c < nc - 1: y = f_yac(v2, m['bw2'][None] if c == 0 else F32(0), F32(0) if c == 0 else y, m['sw2'][None])
                    else: x = f_res2(v2, y, x, m['sw2'][None])
            SA, SB = stats(x, mu)
    return x
def ideal(cf, md, plain16=False):
    """独立の参照。float64 の正確な計算か、普通の FP16 の計算（FP16 の活性、FP32 の和、正確な関数）。"""
    from math import erf
    Q = (lambda a: F16(F32(a))) if plain16 else (lambda a: a); f = F32 if plain16 else F64
    def mm(a, b): return np.matmul(f(a), f(b), dtype=f)
    T, d, dh = cf.T, cf.d, cf.dh; ln = cf.kind == 'vit'; x = Q(md['x0'].astype(F64))
    for m0 in md['blks']:
        m = dict(m0)
        for n in ('q', 'k', 'v', 'o', 'w1', 'w2', 'w3'):
            if n in m: m[n] = F64(m[n]) * F64(m['s' + n])[None, :]
        for half in (0, 1):
            xf = f(x); g, e = (m['g2'], m['e2']) if half else (m['g1'], m['e1'])
            if ln: h = (xf - xf.mean(1, keepdims=True)) / np.sqrt(xf.var(1, keepdims=True) + f(cf.eps)) * f(g) + f(e)
            else: h = xf / np.sqrt((xf * xf).mean(1, keepdims=True) + f(cf.eps)) * f(g)
            h = Q(h)
            if half == 0:
                o = np.zeros((T, d), F64)
                for hd in range(cf.h):
                    sl = slice(hd * dh, (hd + 1) * dh); q, k, v = [Q(mm(h, m[n][:, sl]) + f(m['b' + n][sl])) for n in 'qkv']
                    if not ln:
                        c, s_ = f(md['rot'][:, 0::2]), f(md['rot'][:, 1::2])
                        for a in (q, k):
                            a0, a1 = f(a[:, 0::2]), f(a[:, 1::2]); a[:, 0::2], a[:, 1::2] = Q(a0 * c - a1 * s_), Q(a0 * s_ + a1 * c)
                    sc = Q(mm(q, f(k).T) / f(np.sqrt(dh)))
                    if cf.causal: sc = np.where(np.arange(T)[None] > np.arange(T)[:, None], -np.inf, sc)
                    p = np.exp(f(sc) - f(sc).max(1, keepdims=True)); p = Q(p / p.sum(1, keepdims=True, dtype=f))
                    if cf.deadq: p[list(cf.deadq), :] = 0                 # 全ての key が mask された行は出力 0 と置く（設計の規則）
                    o[:, sl] = Q(mm(p, v))
                x = Q(mm(Q(o), m['o']) + f(m['bo']) + f(x))
            else:
                a = mm(h, m['w1']) + f(m['bw1'])
                if ln: A = Q(a * 0.5 * (1 + np.vectorize(erf)(F64(a) / 2 ** .5)))
                else: A = Q(Q(a / (1 + np.exp(-F64(a)))).astype(f) * mm(h, m['w3']))
                x = Q(mm(A, m['w2']) + f(m['bw2']) + f(x))
    return F64(x)

# ---------------- 重みの FIFO（実時間。泡の数だけを数える） ----------------
def fifo_sim(byts, S, rho, gap=(0, 1), init_full=True):
    """byts[n] = token n が FIFO から取る byte。rho = 途切れの外の供給（byte/cycle、1/1024 の刻み）。gap = (長さ, 周期)。"""
    U = 1024; lvl = S * U if init_full else 0; bub = 0; t = 0; r = int(rho * U)
    for nb in byts:
        while True:
            if t % gap[1] >= gap[0]: lvl = min(S * U, lvl + r)
            t += 1
            if lvl >= nb * U: lvl -= nb * U; break
            bub += 1
    return bub, t

def ncount(cf, nblk=None):
    """plan の token の数の式（1 frame）。前景で行う pass と、抜いた値の処理が次の組に間に合わない時の待ちを含む。"""
    C, d, dh, F, T, Ld, Ldiv = cf.C, cf.d, cf.dh, cf.F, cf.T, cf.Ld, cf.Ldiv; llm = cf.kind == 'llm'
    wp = getattr(cf, 'wpass', 2 if cf.wfmt == 'f32' else 1)                                        # FP32 の重みは 2 回に分けて流す
    nu = getattr(cf, 'NU', 1)                                           # tile の端の unit の数（1 より多い時は cycle の model で確かめていない）
    grp = lambda din, cpv: din + C + max(0, -(-cpv * C * C // nu) + 1 - din - C)
    lin = lambda dout, din, cpv: F * (dout // C) * grp(din * wp, cpv)
    tail = lambda cpv: cpv * C * C + Ld                                  # 最後の組の処理が終わるまで
    norm = F * (C * Ldiv + C * d) + tail(2)
    nch = -(-T // cf.Ts); att = 0
    for chk in range(nch):
        nk = min(T, (chk + 1) * cf.Ts) - chk * cf.Ts; ng = -(-nk // C)
        att += F * (ng * grp(dh, 1) + 2 * ng * (dh // C + 1) + tail(1) + C * nk + max(Ld, C * Ldiv - nk) + (dh // C) * grp(nk, 1 if chk == 0 else 2) + (tail(2) if chk < nch - 1 else 0))
    rot = 2 * F * (2 * dh * C + Ld) if llm else 0
    head = 3 * lin(dh, d, 1) + tail(1) + rot + att
    mlp = (cf.D // cf.ch) * (lin(cf.ch, d, 1) + (lin(cf.ch, d, 2) if llm else 0) + tail(2 if llm else 1) + lin(d, cf.ch, 2))
    blk = 2 * norm + cf.h * head + tail(1) + lin(d, d, 2) + mlp
    return (cf.nblk if nblk is None else nblk) * blk
def run(cf, seed=0, verbose=True, tag=''):
    md = mkmodel(cf, seed); t0 = time.time(); B = Build(cf, md); E = Eng(cf, md, B); FL.reset(); E.run(); fm = FL.get(); FL.reset()
    xs = E.mem['x'].reshape(-1, cf.d)[:cf.T]; ref = golden(cf, md); fg = FL.get(); FL.reset(); E.flags = (fm, fg)
    same = bool(np.array_equal(xs.view(np.uint16), ref.view(np.uint16))) and fm == fg
    N = len(B.main); st = B.st; live = sorted((a, c) for a, c in B.words.values())
    tb = max((sum(1 for a, c in live if a <= t <= c) for t in set(a for a, _ in live)), default=0)
    if verbose:
        print(f"    式の token の数 {ncount(cf)}（model との差 {(ncount(cf)/N-1)*100:+.1f} %）")
        ex = ideal(cf, md); p16 = ideal(cf, md, True); nr = np.linalg.norm(ex - F64(md['x0']))
        print(f"{tag}: 参照と一致={same}  token {N}（MAC {st['MAC']}、DRN {st['DRN']}、待ち feed {st['feed']}・buf {st['buf']}・ret {st['ret']}・recip {st['recip']}・chunk {st['chunk']}・他 {st['start']+st['end']}）"
              f"  port の衝突 {E.conf}  遅れた語 {E.late}  上の buffer の最大 {tb} 語  和の最大 2^{__import__('math').log2(max(int(E.maxacc),1)):.1f}  unit の稼働 {len(B.uops)/N*100:.0f}%  {time.time()-t0:.1f}s")
        print(f"    status（飽和・NaN・Σp=0）: model {fm}、参照 {fg}")
        print(f"    block の更新に対する差: この設計 {np.linalg.norm(F64(xs)-ex)/nr:.2e}、普通の FP16 の計算 {np.linalg.norm(p16-ex)/nr:.2e}")
    return same, N, B, E

if __name__ == '__main__':
    print(f"和の幅 {ACC_BITS + 1} bit（和の持ち方: {'Python の整数' if wide() else 'int64'}）")
    print("== 1. ViT の形（LayerNorm・bias・GELU、mask 無し、T が C の倍数でない）。FP16 の重み")
    run(Cfg(kind='vit', T=13, C=4, NT=4, d=32, h=2, D=64, ch=32), tag='V1 T13 R16 C4 Lf2 Ld6')
    run(Cfg(kind='vit', T=13, C=4, NT=4, d=32, h=2, D=64, ch=32, Lf=3, Ld=10, Ldiv=28, Lr=2), tag='V2 同 Lf3 Ld10 Ldiv28 Lr2')
    run(Cfg(kind='vit', T=21, C=8, NT=3, d=48, h=3, D=96, ch=48, wfmt='i8'), tag='V3 T21 R24 C8 INT8 の重み')
    print("== 2. LLM の形（RMSNorm・RoPE・SwiGLU・causal）。BF16 の重み、key の chunk、行の折り返し")
    run(Cfg(kind='vit', T=13, C=4, NT=4, d=32, h=2, D=96, ch=32), tag='V5 MLP の chunk 3 つ')
    run(Cfg(kind='llm', T=14, C=4, NT=4, d=32, h=2, D=48, ch=24, wfmt='bf16', Ts=8), tag='L1 T14 R16 C4 chunk 8')
    run(Cfg(kind='llm', T=14, C=4, NT=2, d=32, h=2, D=48, ch=24, wfmt='bf16', Ts=16), tag='L2 T14 R8（折り返し 2 回）')
    run(Cfg(kind='llm', T=22, C=4, NT=2, d=32, h=2, D=48, ch=24, wfmt='bf16', Ts=8, Lf=3, Ld=9, Lr=3), tag='L3 T22 R8（折り返し 3 回）chunk 8 Lf3 Ld9 Lr3')
    run(Cfg(kind='vit', T=22, C=4, NT=2, d=32, h=2, D=64, ch=32), tag='V4 ViT T22 R8（折り返し 3 回）')
    print("== 2b. FP32 の重み（上 12 bit・下 12 bit の 2 回）")
    run(Cfg(kind='vit', T=13, C=4, NT=4, d=32, h=2, D=64, ch=32, wfmt='f32', Lf=3, Ld=10, Ldiv=28), tag='V6 ViT FP32 の重み')
    run(Cfg(kind='llm', T=14, C=4, NT=2, d=32, h=2, D=48, ch=24, wfmt='f32', Ts=8), tag='L4 LLM FP32 の重み、折り返し 2 回、chunk 8')
    print("== 2c. 版 3.1: mask と特別な値")
    run(Cfg(kind='llm', T=14, C=4, NT=4, d=32, h=2, D=48, ch=24, wfmt='bf16', Ts=4), tag='M1 causal、key の chunk 4（後ろの chunk が全て mask される行が 10 行）')
    run(Cfg(kind='vit', T=13, C=4, NT=4, d=32, h=2, D=64, ch=32, Ts=8, deadq=(2, 7)), tag='M2 ViT、key の chunk 8、全ての key が mask された行 2 つ（Σp = 0）')
    run(Cfg(kind='llm', T=14, C=4, NT=4, d=32, h=2, D=48, ch=24, wfmt='bf16', Ts=8, deadq=(5,)), tag='M3 causal ＋ chunk ＋ 全て mask された行 1 つ')
    run(Cfg(kind='vit', T=13, C=4, NT=4, d=32, h=2, D=64, ch=32, xscale=1800.0), tag='M4 ViT、入力を 1800 倍（入力に Inf が入り、飽和と NaN の規則が働く）')
    run(Cfg(kind='llm', T=14, C=4, NT=4, d=32, h=2, D=48, ch=24, wfmt='bf16', Ts=8, xscale=3000.0), tag='M5 LLM、入力を 3000 倍（同上）')
    print("== 2d. 版 3.2: 列の最大より 2^-63 以上小さい重み（shift 63 以上は仮数 0）")
    FARW[0] = 0; run(Cfg(kind='llm', T=14, C=4, NT=4, d=32, h=2, D=48, ch=24, wfmt='bf16', Ts=8, tinyw=.05), tag='W1 LLM、BF16 の重みの 5 % を 2^-60〜2^-85 倍'); print(f"    仮数を 0 にした重み（延べ） {FARW[0]}")
    FARW[0] = 0; run(Cfg(kind='vit', T=13, C=4, NT=4, d=32, h=2, D=64, ch=32, wfmt='f32', Lf=3, Ld=10, Ldiv=28, tinyw=.05), tag='W2 ViT、FP32 の重みの 5 % を同じ倍率'); print(f"    仮数を 0 にした重み（延べ） {FARW[0]}")
    print("== 3. 規則を壊す")
    import v32_num as N_
    print(f"戻りの読み: {'一番下まで下ろして戻す（往復 2·NT）' if Cfg().ring else 'tile ごとに合流（往復 2g）'}")
    keep = N_.exp_p, N_.chk
    def exp_bad(mx, s): return W16(pow2neg(F32(F32(mx) - F32(s))))                       # 「s = −∞ なら p = 0」を外し、binary32 の規則のまま
    globals()['exp_p'] = exp_bad
    for kw, tag in ((dict(kind='llm', T=14, C=4, NT=4, d=32, h=2, D=48, ch=24, wfmt='bf16', Ts=8), 'L1 で EXP の −∞ の規則を外す'),):
        cf = Cfg(**kw); md = mkmodel(cf, 0); FL.reset(); ref = golden(cf, md); fg = FL.get(); ex = ideal(cf, md); nr = np.linalg.norm(ex - F64(md['x0']))
        bad = int(np.sum(np.any(np.isnan(F64(ref)) | (np.abs(F64(ref) - ex) > 0.05 * np.abs(ex) + 0.05), axis=1)))
        print(f"{tag}: status {fg}、正確な計算と大きく違う行 {bad} / {cf.T}")
    globals()['exp_p'] = keep[0]
    def fifo_formula(byts, rho, gap):
        U = 1024; r = int(rho * U); best = 0; cur = 0
        for t, nb in enumerate(byts):
            sup = r if t % gap[1] >= gap[0] else 0; cur = max(cur - sup, 0) + nb * U; best = max(best, cur)
        return -(-best // U)
    for kw, tag in ((dict(kind='vit', T=13, C=4, NT=4, d=32, h=2, D=64, ch=32, waits=False), 'V1 待ち無し'),
                    (dict(kind='llm', T=14, C=4, NT=4, d=32, h=2, D=48, ch=24, wfmt='bf16', Ts=8, waits=False), 'L1 待ち無し')):
        same, N, B, E = run(Cfg(**kw), verbose=False); print(f"{tag}: 参照と一致={same}  port の衝突 {E.conf}  遅れた語 {E.late}  token {N}")
    same, N, B, E = run(Cfg(kind='llm', T=14, C=4, NT=4, d=32, h=2, D=48, ch=24, wfmt='bf16', Ts=8, garbage=False), verbose=False)
    print(f"L1、token の居ない行を 0 で始める（不定の中身に依らない事の確かめ）: 参照と一致={same}")

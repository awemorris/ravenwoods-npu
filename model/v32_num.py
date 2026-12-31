# 版 3.2 の数の定義（版 3.1 と同じ規則。61 bit を超える和を Python の整数で持てるようにした）（cycle の model と参照が共有する）。公開の文書の §3 の規則を、binary32 の演算 1 つごとの丸めで書いた物。
# FP16 の活性、行と列の指数で揃えた固定小数点の和（幅は ACC_BITS + 1。既定 61 bit）。
import numpy as np, os, math
from math import erf
F16, F64 = np.float16, np.float64
# 版 3.5: 端の unit の binary32 は、指数の field が 0 以下になる結果を同じ符号の 0 にし、NaN は 7FC00000 にそろえる（lib の加算・乗算と同じ）。
# F32(...) は演算 1 つごとに掛かるので、ここで結果を直す（入力は全て、直した結果か、面・定数から来る）。STAT は 0 にした数。
_TINY = np.float32(2.0 ** -126)
STAT = dict(flush=0, edge=0)
class _F32:
    dtype = np.dtype(np.float32)
    def __call__(self, x):
        x = np.float32(x); ax = np.abs(x); den = (ax < _TINY) & (ax > 0)
        if np.any(den):
            STAT['flush'] += int(np.count_nonzero(den)); x = np.where(den, np.copysign(np.float32(0), x), x)
        nan = np.isnan(x)
        if np.any(nan): x = np.where(nan, np.float32(np.nan), x)
        STAT['edge'] += int(np.count_nonzero(ax == _TINY))
        return x[()] if isinstance(x, np.ndarray) and x.ndim == 0 else x
F32 = _F32()
ACC_BITS = 60          # 符号を除く和の bit（SA_ACC_W − 1）
FORCE_WIDE = bool(os.environ.get('SA_WIDE'))
def wide(): return ACC_BITS > 60 or FORCE_WIDE          # 広い和は Python の整数（object の配列）。int64 は使わない
def acc_zeros(shape): return np.zeros(shape, object if wide() else np.int64)

def parts16(a):
    """FP16 -> (符号 ±1, 仮数 0..2047, 指数 e)。値 = 符号 × 仮数 × 2^(e-10)。非正規化数は e=-14。"""
    u = np.ascontiguousarray(a, dtype=F16).view(np.uint16).astype(np.int64)
    be = (u >> 10) & 31; fr = u & 1023
    sig = np.where(be == 0, fr, fr | 1024); e = np.where(be == 0, -14, be - 15)
    return np.where(u >> 15, -1, 1), sig, e

def wparts(w, fmt):
    """重み -> (符号, 仮数, 指数 e, 仮数の小数の bit 数 wf)。値 = 符号 × 仮数 × 2^(e-wf)。値は変えない。"""
    if fmt == 'i8':
        w = np.asarray(w, dtype=np.int64); return np.sign(w) + (w == 0), np.abs(w), np.zeros_like(w), 0
    if fmt == 'f16':
        s, sig, e = parts16(w); return s, sig, e, 10
    u = np.ascontiguousarray(w, dtype=F32).view(np.uint32).astype(np.int64)
    be = (u >> 23) & 255; fr = u & 0x7fffff
    sig = np.where(be == 0, fr, fr | 0x800000); e = np.where(be == 0, -126, be - 127)
    s = np.where(u >> 31, -1, 1)
    if fmt == 'bf16':
        assert np.all(sig & 0xffff == 0); return s, sig >> 16, e, 7
    if fmt == 'f32hi': return s, sig >> 12, e, 11
    if fmt == 'f32lo': return s, sig & 0xfff, e, 23
    raise ValueError(fmt)

def colexp(sig, e, axis):
    return np.max(np.where(sig != 0, e, -200), axis=axis)

def gseg(n, wbits):
    return int(ACC_BITS - 11 - wbits - int(np.ceil(np.log2(max(n, 2)))))

def pshift(p, t, G):
    t = np.minimum(t, G + 40)
    if wide():
        p = np.asarray(p).astype(object); l = np.asarray(np.maximum(G - t, 0)).astype(object); r = np.asarray(np.maximum(t - G, 0)).astype(object)
        return np.where(t <= G, p << l, p >> r)
    return np.where(t <= G, p << np.maximum(G - t, 0), p >> np.maximum(t - G, 0))

def _bitlen(a):
    hi = a >> 31
    return np.where(hi > 0, 31 + np.frexp(hi.astype(F64))[1], np.frexp(a.astype(F64))[1]).astype(np.int64)
def _tof(S, E):
    S = int(S); E = int(E)
    if S == 0: return 0.0
    a = abs(S); sh = max(a.bit_length() - 24, 0); q = a >> sh; rem = a - (q << sh); half = (1 << sh) >> 1
    if sh > 0 and (rem > half or (rem == half and (q & 1))): q += 1
    v = math.inf if sh + E > 1000 else math.ldexp(q, sh + E)
    if v < 2.0 ** -126: STAT['flush'] += 1; v = 0.0
    return v if S > 0 else -v
_tofv = np.frompyfunc(_tof, 2, 1)
def to_f32(S, E):
    """和（整数）× 2^E を binary32 に 1 回で丸める（最近接偶数。float64 を通さない）。広い和は Python の整数で、幅の上限は無い。"""
    if wide() or (isinstance(S, np.ndarray) and S.dtype == object): return F32(np.asarray(_tofv(S, E), dtype=F64))
    S = np.asarray(S, dtype=np.int64); E = np.asarray(E, dtype=np.int64) + np.zeros_like(S)
    a = np.abs(S); nb = _bitlen(a)
    sh = np.clip(nb - 24, 0, 62)                                       # 落とす bit の数（24 bit に丸めるだけ。指数の下の端は見ない）
    q = a >> sh; rem = a - (q << sh); half = (np.int64(1) << sh) >> 1
    q = q + ((sh > 0) & ((rem > half) | ((rem == half) & ((q & 1) == 1))))
    v = np.sign(S) * np.ldexp(q.astype(F64), (sh + E).astype(np.int64)); den = (np.abs(v) < 2.0 ** -126) & (S != 0)
    if np.any(den): STAT['flush'] += int(np.count_nonzero(den & (np.abs(v) > 0))); v = np.where(den, np.copysign(0.0, np.sign(S).astype(F64)), v)
    return F32(v)

# ---- status（飽和・NaN・Σp = 0）。mask があれば、その行だけ数える ----
class FL:
    sat = False; nan = False; zs = False; mask = None
    @staticmethod
    def reset(): FL.sat = FL.nan = FL.zs = False; FL.mask = None
    @staticmethod
    def get(): return (bool(FL.sat), bool(FL.nan), bool(FL.zs))
def _hit(m):
    if FL.mask is not None: m = m & np.broadcast_to(FL.mask.reshape(FL.mask.shape + (1,) * (m.ndim - FL.mask.ndim)), m.shape) if m.ndim >= FL.mask.ndim else m & FL.mask.any()
    return bool(np.any(m))
def W16(a):
    """FP16 の面に書く: NaN は 0（status）、絶対値が 65504 を超える値（±Inf を含む）は ±65504（status）、他は最近接偶数で丸める。"""
    a = np.asarray(a, dtype=F32); n = np.isnan(a); s = np.abs(a) > F32(65504)
    if n.any(): FL.nan |= _hit(n)
    if s.any(): FL.sat |= _hit(s)
    return np.where(n, F32(0), np.clip(a, F32(-65504), F32(65504))).astype(F16)

# ---- 2^-t（EXP と CHK が共有）。32 区間の折れ線。表は 2^-16 の刻み ----
_T2I = np.round(2.0 ** (-np.arange(33) / 32.0) * 65536).astype(np.int64)
_T2 = F32(_T2I / 65536.0); _D2 = F32((_T2I[1:] - _T2I[:-1]) / 65536.0)
def pow2neg(t):
    """2^-t（binary32）。t >= 40 は 0。NaN は NaN のまま（黙って 0 にしない）。"""
    t = np.asarray(t, dtype=F32); nan = np.isnan(t); big = t >= F32(40)
    tt = np.where(nan | big, F32(0), np.maximum(t, F32(0))); k = np.floor(tt)
    f = F32(F32(tt - k) * F32(32)); i = np.minimum(f.astype(np.int64), 31); g = F32(f - i.astype(F32))
    v = np.ldexp(F32(_T2[i] + F32(_D2[i] * g)), -k.astype(np.int64)).astype(F32)
    return np.where(nan, F32(np.nan), np.where(big, F32(0), v)).astype(F32)
def exp_p(mx, s):
    """EXP: p = 2^-(最大 − s)。s = −∞ なら p = 0（NaN にしない、status も立てない）。結果は FP16。"""
    mx = F32(mx); s = F32(s); dead = np.isneginf(s)
    t = F32(np.where(dead, F32(0), mx) - np.where(dead, F32(0), s))
    return W16(np.where(dead, F32(0), pow2neg(t)))
def chk(first, last, M, Sg, mc, sc):
    """CHK: chunk の合成の係数 a・b と、新しい最大 M・Σ。最後の chunk では 1/Σ を掛ける。"""
    mc = F32(mc); sc = F32(sc); cd = np.isneginf(mc)
    if first: M2 = mc; a = np.zeros_like(sc); b = np.where(cd, F32(0), F32(1)).astype(F32); S2 = sc
    else:
        M = F32(M); md = np.isneginf(M); M2 = np.maximum(M, mc)
        a = np.where(md, F32(0), pow2neg(F32(np.where(md, F32(0), M2) - np.where(md, F32(0), M)))).astype(F32)
        b = np.where(cd, F32(0), pow2neg(F32(np.where(cd, F32(0), M2) - np.where(cd, F32(0), mc)))).astype(F32)
        S2 = F32(F32(F32(Sg) * a) + F32(sc * b))
    if last:
        z = S2 == 0
        if z.any(): FL.zs |= _hit(z)
        r = F32(F32(1) / np.where(z, F32(1), S2)); a = np.where(z, F32(0), F32(a * r)).astype(F32); b = np.where(z, F32(0), F32(b * r)).astype(F32)
    return M2, a, b, S2

# ---- 関数の表（端の unit）。513 点、x = lo + j / 2^k。値は 2^-16 の刻み ----
def _tab(fn, lo, k):
    x = lo + np.arange(513) / 2.0 ** k; ti = np.round(fn(x) * 65536).astype(np.int64)
    return F32(ti / 65536.0), F32((ti[1:] - ti[:-1]) / 65536.0), lo, k
TAB = dict(gelu=_tab(np.vectorize(lambda x: 0.5 * (1 + erf(x / 2 ** 0.5))), -8.0, 5), silu=_tab(lambda x: 1 / (1 + np.exp(-x)), -16.0, 4))
def pwl(kind, y):
    T, D, lo, k = TAB[kind]; y = np.asarray(y, dtype=F32); nan = np.isnan(y)
    t = np.ldexp(F32(y - F32(lo)), k).astype(F32); tt = np.where(nan, F32(0), np.clip(t, F32(0), F32(512)))
    i = np.minimum(np.floor(tt).astype(np.int64), 511); g = F32(tt - i.astype(F32))
    return np.where(nan, F32(np.nan), F32(T[i] + F32(D[i] * g))).astype(F32)
def act(v, kind):
    """関数つきの LIN: y × 表(y)（binary32 の積）。"""
    if kind is None: return F32(v)
    return F32(F32(v) * pwl(kind, v))


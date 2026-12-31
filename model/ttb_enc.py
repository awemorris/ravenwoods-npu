#!/usr/bin/python3
#
# Lumiere GPU
# Copyright (C) 2026 Awe Morris
#
# SPDX-License-Identifier: Zlib
#
"""
ttb_enc.py: the bit layouts of the TTB (instructions, page and plan heads,
job descriptor, extent rows, status block), the expansion of an instruction
into the items of the tokens, and the packing of items into pages.

All fields are listed from bit 0 upward.  One instruction is one head word
and a fixed number of following words (NEXT) that depends on the opcode.
"""

HEAD = (('opc', 5), ('d', 8), ('n', 12), ('iv', 4), ('p', 35))
ACC = (('v', 1), ('m', 2), ('s', 2), ('a', 20), ('sn', 10), ('s1', 12), ('s2', 12))
AUX = (('tile', 8), ('tn', 8), ('grp', 6))
MISC = (('c0', 8), ('c1', 8), ('c2', 8), ('c3', 8), ('cs', 8), ('key', 16), ('i0', 8))
P = dict(
    MAC=(('g', 6), ('tsh', 4), ('src', 3), ('fmt', 3), ('first', 1), ('last', 1), ('rew', 1), ('w0pop', 1),
         ('tkf', 1), ('sel', 4), ('en', 10)),
    DRN=(('g', 6), ('fmt', 3)),
    NOP=(),
    CONST=(('tab', 1), ('a', 10)),
    LOAD=(('io', 2), ('ev', 1), ('eclr', 1), ('en', 10), ('st', 1), ('mu', 1), ('fi', 1)),
    POP=(('kind', 2), ('vclr', 1)),
    NEXT=(), END=(),
    UD=(('uop', 4), ('fl', 8), ('grp', 6), ('ev', 1), ('eclr', 1), ('en', 10)),
    UP=(('uop', 4), ('fl', 8), ('grp', 6), ('ev', 1), ('eclr', 1), ('en', 10)),
    U1=(('uop', 4), ('fl', 8), ('grp', 6), ('ev', 1), ('eclr', 1), ('en', 10)),
    RD=(('kind', 2), ('src', 1), ('io', 2), ('bk', 1)),
    LOOP=(('k', 16),), ENDL=(), WAIT=(('w', 32),))
OPC = dict(MAC=1, DRN=2, NOP=3, CONST=4, LOAD=5, POP=6, NEXT=7, END=8, UD=9, UP=10, U1=11, RD=12, LOOP=13,
           ENDL=14, WAIT=15)
OPN = {v: k for k, v in OPC.items()}
EXT = dict(MAC=(ACC,), LOAD=(ACC, AUX), UD=(ACC, ACC, ACC, MISC), UP=(ACC, ACC, ACC, MISC), U1=(MISC,),
           RD=(ACC, AUX))
TRACK = dict(MAC=0, DRN=0, NOP=0, CONST=0, LOAD=0, POP=0, NEXT=0, END=0, UD=1, UP=1, U1=1, RD=2)
SIGNED = ('sn', 's1', 's2')

# ld_src, ld_fmt (CEXP only: 6 the base of K, 7 the largest of V), unit ops, flags, kinds
SRC_NONE, SRC_DRAM, SRC_REPLAY, SRC_WORD, SRC_TKEY, SRC_CONST, SRC_LOAD, SRC_CEXP = range(8)
FMT_KBASE, FMT_VMAX = 6, 7
U_LIN, U_GLU, U_YAC, U_RES, U_RES2, U_NSTAT, U_NORMAP, U_SCORE, U_EXP, U_CHK, U_PV, U_ROT, U_ROUND, U_LSTAT = range(1, 15)
F0, F1, F2, F3 = 1, 2, 4, 8                     # see the table of the flags in the specification
K_DATA, K_EXP, K_STORE = range(3)
POP_X, POP_K, POP_V = range(3)

PAGE_HEAD = (('tok', 16), ('uop', 16), ('ret', 16), ('magic', 16))
PAGE_MAGIC = 0x5450
PLAN_MAGIC = 0x4E4C5054                         # 'TPLN'
# the plan head: four words after the page head of the page 0
PLAN_W1 = (('magic', 32), ('t', 32))
PLAN_W2 = (('c', 8), ('nt', 8), ('lf', 8), ('ld', 8), ('ldiv', 8), ('lr', 8), ('fr', 4), ('macc', 4), ('nmem', 4), ('ver', 4))
PLAN_W3 = (('aw', 8), ('ngrp', 16), ('nexp', 16), ('nconst', 16))
PLAN_W4 = (('accw', 8), ('pagew', 16))
PLAN_WORDS = 4                                  # the words of the plan head (after the page head of the page 0)

DESC_MAGIC, STAT_MAGIC = 0x4A425454, 0x53425454  # 'TTBJ', 'TTBS'
ST_READY, ST_RUNNING, ST_DONE, ST_FAULT = 1, 2, 3, 4
DESC = (('magic', 0, 4), ('ver', 4, 2), ('flags', 6, 2), ('state', 8, 4), ('status', 16, 8), ('limit', 24, 4),
        ('warn', 28, 4), ('table', 32, 8), ('n_plan', 40, 2), ('n_wgt', 42, 2), ('n_in', 44, 2), ('n_out', 46, 2))
EXTENT = (('addr', 0, 8), ('bytes', 8, 4), ('kind', 12, 1))
STATUS = (('magic', 0, 4), ('result', 4, 4), ('fault', 8, 4), ('sticky', 12, 4), ('cycles', 16, 8), ('bubbles', 24, 8),
          ('sat_pos', 32, 8), ('plan_pos', 40, 8), ('fault_addr', 48, 8))
FL_KEEP = 1
FK_MMU, FK_BUS, FK_DESC, FK_RANGE, FK_PLAN, FK_LIMIT = range(1, 7)
SB_SAT, SB_NAN, SB_ZS, SB_WNAN, SB_WARN = 1, 2, 4, 8, 16


def width(tab):
    return sum(w for _, w in tab)


def pack(tab, d):
    v = sh = 0
    for name, w in tab:
        x = d.get(name, 0)
        if name in SIGNED:
            assert -(1 << (w - 1)) <= x < (1 << (w - 1)), (name, x)
            x &= (1 << w) - 1
        assert 0 <= x < (1 << w), (name, x, w)
        v |= x << sh
        sh += w
    assert sh <= 64
    return v


def unpack(tab, v):
    d = {}
    for name, w in tab:
        x = v & ((1 << w) - 1)
        if name in SIGNED and x >> (w - 1):
            x -= 1 << w
        d[name] = x
        v >>= w
    return d


def pack_bytes(tab, d, size):
    b = bytearray(size)
    for name, off, n in tab:
        b[off:off + n] = int(d.get(name, 0)).to_bytes(n, 'little')
    return b


def unpack_bytes(tab, b):
    return {name: int.from_bytes(b[off:off + n], 'little') for name, off, n in tab}


def instr(op, d=0, n=1, iv=0, ext=(), **p):
    """an instruction as a list of words"""
    tabs = EXT.get(op, ())
    ext = list(ext) + [{}] * (len(tabs) - len(ext))
    return [pack(HEAD, dict(opc=OPC[op], d=d, n=n, iv=iv, p=pack(P[op], p)))] + [pack(t, e or {}) for t, e in zip(tabs, ext)]


def items_of(op, h, p, ext, c, i1, i2, first_iter, C, NL):
    """the items of one instruction: [(token, item)].  c is the cursor."""
    out = []
    n, iv, d = h['n'], h['iv'], h['d']

    def addr(e, ic, half=0):
        return (e['m'], e['s'], e['a'] + e['sn'] * ic + e['s1'] * i1 + e['s2'] * i2 + half) if e['v'] else None

    if op == 'RD' and p['bk']:
        c -= 1
    for i in range(n):
        t = c + d + i * (iv + 1)
        if op == 'MAC':
            it = dict(k='MAC', g=p['g'], tsh=p['tsh'], src=p['src'], fmt=p['fmt'], first=int(p['first'] and i == 0),
                      last=int(p['last'] and i == n - 1), rew=int(p['rew'] and i == 0), w0pop=p['w0pop'],
                      tkf=int(p['tkf'] and i == 0), sel=(p['sel'] + i) % C, fd=addr(ext[0], i) + (p['en'],))
        elif op == 'DRN':
            it = dict(k='DRN', g=p['g'], fmt=p['fmt'], cexp=int(i == 0))
        elif op == 'NOP':
            continue
        elif op == 'CONST':
            it = dict(k='CONST', tab=p['tab'], a=p['a'] + i)
        elif op == 'LOAD':
            a = ext[1]
            ic = i // max(a['tn'], 1)
            f = int(ic == 0 and first_iter)
            it = dict(k='LOAD', tile=a['tile'] + i % max(a['tn'], 1), acc=addr(ext[0], ic), io=p['io'],
                      exp=(p['ev'], p['en'], p['eclr'] & f), st=p['st'], mu=p['mu'], fi=p['fi'] & f, grp=a['grp'])
        elif op == 'POP':
            it = dict(k='POP', kind=p['kind'], vclr=int(p['vclr'] and i == 0))
        elif op in ('UD', 'UP', 'U1'):
            m = ext[-1]
            rot = op == 'UP' and p['uop'] == U_ROT
            ii = m['i0'] + i
            if op == 'U1':
                if ii >= C:
                    raise ValueError('a row of U1 out of the tile')
                ic, row, half = 0, ii, 0
            elif rot:
                ic, row, half = ii // (2 * C), (ii // 2) % C, ii % 2
            else:
                ic, row, half = ii // C, ii % C, 0
            f = ic == 0 and first_iter
            fl = (p['fl'] & ~F3 | (F3 if half else 0)) if rot else p['fl']
            if not f:
                fl &= ~F2
            ac = [addr(e, ic, half) for e in ext[:3]] if op != 'U1' else [None] * 3
            it = dict(k='U', ud=int(op == 'UD'), op=p['uop'], fl=fl, idx=(ic % C) * C + row if op == 'UD' else row,
                      grp=p['grp'], ra=ac[0], rb=ac[1], w=ac[2], en=(p['ev'], p['en'], p['eclr'] & int(f)),
                      c=tuple(m['c%d' % k] + (ic if (m['cs'] >> k) & 1 else 0) for k in range(4)), key=m['key'] + (ic if p['uop'] == U_SCORE else 0))
        elif op == 'RD':
            a = ext[1]
            ic = i // max(a['tn'], 1)
            m, s, ad = addr(ext[0], ic)
            it = dict(k='RD', lane=0 if p['kind'] == K_DATA else NL - 1, tile=a['tile'] + i % max(a['tn'], 1),
                      kind=p['kind'], exp=p['src'], m=m, s=s, a=ad, io=p['io'])
        out.append((t, it))
    last = c + d + (n - 1) * (iv + 1)
    return out, last + 1


NEED_A = (U_GLU, U_RES, U_RES2, U_NORMAP, U_EXP, U_ROT)
NEED_B = (U_RES2, U_ROT)
UOPS = dict(UD=(U_LIN, U_GLU, U_YAC, U_RES, U_RES2, U_SCORE, U_PV, U_ROUND), UP=(U_NORMAP, U_EXP, U_ROT),
            U1=(U_NSTAT, U_CHK))


def check(op, h, p, ext, C):
    """what the sequencer refuses in one instruction (a fault of the plan)"""
    if op in ('LOOP', 'ENDL', 'WAIT', 'NEXT', 'END'):
        if op == 'LOOP' and p['k'] == 0:
            raise ValueError('a loop of 0 times')
        return
    if h['n'] == 0:
        raise ValueError('n = 0')
    if op == 'MAC' and not (SRC_DRAM <= p['src'] <= SRC_TKEY and p['fmt'] <= 5):
        raise ValueError('the source or the format of a MAC')
    if op == 'DRN' and h['n'] != 1:
        raise ValueError('a DRN that is not one token')
    if op in ('MAC', 'LOAD', 'RD') and not ext[0]['v']:
        raise ValueError('no address')
    if op in ('POP', 'RD') and p['kind'] == 3:
        raise ValueError('the kind')
    if op in UOPS and p['uop'] not in UOPS[op]:
        raise ValueError('the op of the unit')
    if op in ('LOAD', 'RD') and p['io']:
        raise ValueError('io without the rq bridge')
    if op in ('UD', 'UP'):
        u, m = p['uop'], ext[3]
        first = bool(p['fl'] & F0)
        need = (u in NEED_A or (u in (U_YAC, U_PV) and not first), u in NEED_B or (u == U_SCORE and first), True)
        if any(n and not e['v'] for n, e in zip(need, ext[:3])):
            raise ValueError('an access that the op needs')


def expand(words, c, C, NL, track=None):
    """one track of one page -> ({token: [items]}, cursor, 'NEXT' / 'END' / None)"""
    items = {}
    pc = 0
    loops = []
    while pc < len(words):
        h = unpack(HEAD, words[pc])
        op = OPN.get(h['opc'])
        if op is None:
            raise ValueError('an unknown opcode')
        tabs = EXT.get(op, ())
        if pc + 1 + len(tabs) > len(words):
            raise ValueError('an instruction that is cut')
        if track is not None and op in TRACK and TRACK[op] != track:
            raise ValueError('an instruction of another track')
        ext = [unpack(t, w) for t, w in zip(tabs, words[pc + 1:pc + 1 + len(tabs)])]
        pc += 1 + len(tabs)
        p = unpack(P[op], h['p'])
        check(op, h, p, ext, C)
        if op == 'LOOP':
            if len(loops) == 2:
                raise ValueError('three loops')
            loops.append([pc, p['k'], 0])
        elif op == 'ENDL':
            lp = loops[-1]
            lp[2] += 1
            if lp[2] < lp[1]:
                pc = lp[0]
            else:
                loops.pop()
        elif op == 'WAIT':
            c += p['w']
            if c >> 48:
                raise ValueError('a cursor of 2^48 or more')
        elif op in ('NEXT', 'END'):
            if loops:
                raise ValueError('a loop that is not closed')
            return items, c, op
        else:
            i1 = loops[-1][2] if loops else 0
            i2 = loops[-2][2] if len(loops) > 1 else 0
            its, c = items_of(op, h, p, ext, c, i1, i2, all(lp[2] == 0 for lp in loops), C, NL)
            if c >> 48:
                raise ValueError('a cursor of 2^48 or more')
            for t, it in its:
                items.setdefault(t, []).append(it)
    if loops:
        raise ValueError('a loop that is not closed')
    return items, c, None


# ------------------------------------------------------------ packing items

def _acc(a, sn=0):
    return dict(v=1, m=a[0], s=a[1], a=a[2], sn=sn) if a else {}


def _cand(it, nxt, C, NT, variant):
    """an instruction (op, p, ext) that gives 'it' as its first item"""
    k = it['k']
    if k == 'MAC':
        sn = (nxt['fd'][2] - it['fd'][2]) if nxt and nxt['k'] == 'MAC' else 0
        p = dict(g=it['g'], tsh=it['tsh'], src=it['src'], fmt=it['fmt'], first=it['first'], last=0,
                 rew=it['rew'], w0pop=it['w0pop'], tkf=it['tkf'], sel=it['sel'], en=it['fd'][3])
        return 'MAC', p, [_acc(it['fd'], sn if -512 <= sn < 512 else 0)]
    if k == 'DRN':
        return 'DRN', dict(g=it['g'], fmt=it['fmt']), []
    if k == 'CONST':
        return 'CONST', dict(tab=it['tab'], a=it['a']), []
    if k == 'LOAD':
        p = dict(io=it['io'], ev=it['exp'][0], en=it['exp'][1], eclr=it['exp'][2], st=it['st'], mu=it['mu'], fi=it['fi'])
        return 'LOAD', p, [_acc(it['acc'], 1), dict(tile=it['tile'], tn=NT if variant else 1, grp=it['grp'])]
    if k == 'POP':
        return 'POP', dict(kind=it['kind'], vclr=it['vclr']), []
    if k == 'RD':
        return 'RD', dict(kind=it['kind'], src=it['exp'], io=it['io']), [_acc((it['m'], it['s'], it['a']), 1),
                                                                    dict(tile=it['tile'], tn=NT if variant else 1)]
    raise ValueError(k)


def _u_cands(it, far, C):
    """candidates (op, p, ext, most items) for an item of the unit"""
    u1 = it['op'] in (U_NSTAT, U_CHK)
    rot = it['op'] == U_ROT
    op = 'UD' if it['ud'] else ('U1' if u1 else 'UP')
    p = dict(uop=it['op'], fl=it['fl'] & ~F3 if rot else it['fl'], grp=it['grp'], ev=it['en'][0], en=it['en'][1], eclr=it['en'][2])
    i0 = it['idx'] if not rot else 2 * it['idx'] + (1 if it['fl'] & F3 else 0)
    half = i0 % 2 if rot else 0
    ic0 = i0 // C if it['ud'] else 0
    misc = dict(c0=it['c'][0], c1=it['c'][1], c2=it['c'][2], c3=it['c'][3], cs=0, key=it['key'] - (ic0 if it['op'] == U_SCORE else 0), i0=i0)
    sub = lambda a: (a[0], a[1], a[2] - half) if a else None
    rest = (2 * C if rot else C) - (i0 % C if it['ud'] else i0)
    if u1:
        return [(op, p, [misc], rest)]
    plain = (op, p, [_acc(sub(it['ra'])), _acc(sub(it['rb'])), _acc(sub(it['w'])), misc], rest)
    if i0 != 0 or far is None:
        return [plain]
    sn = [0, 0, 0]
    cs = 0
    for q, nm in enumerate(('ra', 'rb', 'w')):
        if it[nm] and far[nm] and -512 <= far[nm][2] - it[nm][2] < 512:
            sn[q] = far[nm][2] - it[nm][2]
    for q in range(4):
        if far['c'][q] == it['c'][q] + 1:
            cs |= 1 << q
    return [(op, p, [_acc(it['ra'], sn[0]), _acc(it['rb'], sn[1]), _acc(it['w'], sn[2]), dict(misc, cs=cs)], None), plain]


def _same(got, want):
    """the same item at the same token; `sel` counts only when the column words come from the transpose unit"""
    if got == want:
        return True
    a, b = got[1], want[1]
    return (got[0] == want[0] and a['k'] == b['k'] == 'MAC' and a['src'] == b['src'] != SRC_TKEY and
            dict(a, sel=0) == dict(b, sel=0))


def encode_track(items, lo, hi, C, NL, NT):
    """the items {token: [item]} with lo <= token < hi -> words.  Runs with one interval and one step are
    found by trying an instruction and comparing what it expands to."""
    seq = [(t, it) for t in sorted(k for k in items if lo <= k < hi) for it in items[t]]
    words = []
    c = lo
    i = 0
    while i < len(seq):
        t, it = seq[i]
        nxt = seq[i + 1] if i + 1 < len(seq) else None
        k = it['k']
        if t - c > 255:
            words += instr('WAIT', w=t - c - 255)
            c = t - 255
        if k == 'U':
            step = 2 * C if it['op'] == U_ROT else C
            far = seq[i + step][1] if i + step < len(seq) and seq[i + step][1]['k'] == 'U' else None
            cands = _u_cands(it, far, C)
        else:
            cands = [_cand(it, nxt[1] if nxt else None, C, NT, v) + (None,) for v in ((1, 0) if k in ('LOAD', 'RD') else (0,))]
        iv = (nxt[0] - t - 1) if nxt and 0 <= nxt[0] - t - 1 < 16 else 0
        best = None
        for op, p, ext, nmax in cands:
            tabs = EXT.get(op, ())
            exu = [unpack(tb, pack(tb, e)) for tb, e in zip(tabs, ext)]
            pu = unpack(P[op], pack(P[op], p))
            d = t - c
            if op == 'RD' and d < 0:
                d, pu['bk'] = d + 1, 1
            lim = 1 if op == 'DRN' else min(4095, len(seq) - i, nmax or 4095)
            its, _ = items_of(op, dict(n=lim, iv=iv, d=d), pu, exu, c, 0, 0, True, C, NL)
            n = 0
            while n < lim:
                want = seq[i + n]
                if op == 'MAC' and want[1].get('last') and want[1]['k'] == 'MAC':
                    if _same((its[n][0], dict(its[n][1], last=1)), want):
                        n += 1
                        pu['last'] = 1
                    break
                if not _same(its[n], want):
                    break
                n += 1
            if n and (best is None or n > best[0]):
                best = (n, op, dict(pu), exu, d)
        assert best is not None, ('an item that no instruction gives', it)
        n, op, pu, exu, d = best
        assert op != 'DRN' or n == 1, 'a DRN group is cut'
        words += instr(op, d=d, n=n, iv=iv, ext=exu, **pu)
        c = seq[i + n - 1][0] + 1
        i += n
    return words, c


def wait_to(c, x):
    return instr('WAIT', w=x - c) if x > c else []


def make_pages(tok, uop, ret, n_tok, plan_head, C, NL, NT, page_w, first_span=512):
    """items of the three tracks -> pages (lists of page_w words).  n_tok: the number of the tokens."""
    pages = []
    x0 = 0
    span = first_span
    while True:
        while True:
            x1 = min(x0 + span, n_tok)
            # do not cut a DRN group or a pair of ROT
            while x1 < n_tok and (any(it['k'] == 'DRN' and not it['cexp'] for it in tok.get(x1, ())) or
                                  any(it['k'] == 'U' and it['op'] == U_ROT and it['fl'] & F3 for it in uop.get(x1, ()))):
                x1 -= 1
            wt, ct = encode_track(tok, x0, x1, C, NL, NT)
            wt += wait_to(ct, x1) + instr('END' if x1 == n_tok else 'NEXT')
            wu, _ = encode_track(uop, x0, x1, C, NL, NT)
            wr, _ = encode_track(ret, x0, x1, C, NL, NT)
            head = 1 + (PLAN_WORDS if not pages else 0)
            if head + len(wt) + len(wu) + len(wr) <= page_w:
                break
            span = max(span // 2, 2 * C)
        pg = [pack(PAGE_HEAD, dict(tok=len(wt), uop=len(wu), ret=len(wr), magic=PAGE_MAGIC))]
        if not pages:
            pg += plan_head
        pg += wt + wu + wr
        pages.append(pg + [0] * (page_w - len(pg)))
        if x1 == n_tok:
            return pages
        x0 = x1
        span *= 2


def split_page(pg, first):
    h = unpack(PAGE_HEAD, pg[0])
    o = 1 + PLAN_WORDS if first else 1
    return (h, pg[o:o + h['tok']], pg[o + h['tok']:o + h['tok'] + h['uop']],
            pg[o + h['tok'] + h['uop']:o + h['tok'] + h['uop'] + h['ret']])


def selftest_loops(C=4, NL=2):
    """LOOP ... ENDL (two levels) against the same instructions written out"""
    import random
    rng = random.Random(5)
    bad = 0
    for trial in range(200):
        k1, k2 = rng.randint(1, 4), rng.randint(1, 5)

        def body(i1, i2, base):
            w = []
            for a0, s1, s2, n in base:
                w += instr('MAC', d=rng_d[len(w) % 7], n=n, iv=n % 3, g=30, en=3, src=SRC_DRAM,
                           ext=[dict(v=1, m=1, s=0, a=a0 + s1 * i1 + s2 * i2, sn=1, s1=0, s2=0)])
                w += instr('RD', d=1, n=2, kind=1, ext=[dict(v=1, m=0, s=1, a=a0 + 7 + s1 * i1 + s2 * i2, sn=2), dict(tile=0, tn=1, grp=0)])
            w += instr('DRN', n=1, g=30)
            w += instr('WAIT', w=3)
            return w

        rng_d = [rng.randint(0, 5) for _ in range(7)]
        base = [(rng.randint(0, 900), rng.randint(-40, 40), rng.randint(-300, 300), rng.randint(1, 6)) for _ in range(rng.randint(1, 3))]
        base = [(a0 + 2000, s1, s2, n) for a0, s1, s2, n in base]
        looped = instr('LOOP', k=k2) + instr('LOOP', k=k1)
        for a0, s1, s2, n in base:
            looped += instr('MAC', d=rng_d[(len(looped) - 2) % 7], n=n, iv=n % 3, g=30, en=3, src=SRC_DRAM,
                            ext=[dict(v=1, m=1, s=0, a=a0, sn=1, s1=s1, s2=s2)])
            looped += instr('RD', d=1, n=2, kind=1, ext=[dict(v=1, m=0, s=1, a=a0 + 7, sn=2, s1=s1, s2=s2), dict(tile=0, tn=1, grp=0)])
        looped += instr('DRN', n=1, g=30) + instr('WAIT', w=3) + instr('ENDL') + instr('ENDL') + instr('END')
        flat = []
        for i2 in range(k2):
            for i1 in range(k1):
                flat += body(i1, i2, base)
        flat += instr('END')
        a = expand(looped, 10, C, NL)
        b = expand(flat, 10, C, NL)
        if a != b:
            bad += 1
    return bad


if __name__ == '__main__':
    print('loops: 200 trials, %d differ' % selftest_loops())

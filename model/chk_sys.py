#!/usr/bin/python3
# Ldiv = 28 is a condition of this small test of values; the RTL needs 143 or more (default 192).  Do not take token counts from here.
# Check of the whole-block model (ttb_sys.py): the standard block of a small shape, values through the fields only,
# against the numpy reference (golden) of the value model.  Also jobs after an abort and after an error.
import sys, os, time
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(HERE, '..', 'rtl', 'ttb', 'tb'))
import numpy as np
import v32_num
import v33_cycle as V
import ttb_enc as E
import ttb_sys as S
import ttb_plan as PL

assert [int(x) for x in v32_num._T2I] == S.T2I

def u32(a): return [int(x) for x in np.asarray(a, np.float32).reshape(-1).view(np.uint32)]
def conv(cfg, md):
    out = dict(blks=[], cs=u32(cfg.cs)[0], eps=u32(cfg.eps)[0])
    for m in md['blks']:
        o = {}
        for k, v in m.items():
            if k in ('q', 'k', 'v', 'o', 'w1', 'w2', 'w3'):
                if cfg.wfmt == 'f16': a = np.ascontiguousarray(v, np.float16).view(np.uint16)
                elif cfg.wfmt == 'bf16': a = np.ascontiguousarray(v, np.float32).view(np.uint32) >> 16
                elif cfg.wfmt == 'f32': a = np.ascontiguousarray(v, np.float32).view(np.uint32)
                else: a = np.asarray(v, np.int64) & 0xFF
                o[k] = [[int(x) for x in row] for row in a]
            else: o[k] = u32(v)
        out['blks'].append(o)
    out['x0'] = [[int(x) for x in r] for r in np.ascontiguousarray(md['x0'], np.float16).view(np.uint16)]
    if cfg.kind == 'llm': out['rot'] = [[int(x) for x in r] for r in np.ascontiguousarray(md['rot'], np.float16).view(np.uint16)]
    T, D, lo, k = v32_num.TAB['gelu' if cfg.kind == 'vit' else 'silu']
    out['tab'] = dict(T=[int(round(float(x) * 65536)) for x in T], lo=u32(lo)[0], k=int(k))
    g = np.random.default_rng(5); out['junk'] = [int(x) for x in g.integers(0, 65536, 257)]
    return out

def hw(C, NT, FR, MACC, aw=12, page_w=1024, line=64):
    NMEM = 3 if MACC == 1 else 2
    LR = 2
    return dict(C=C, NT=NT, FR=FR, MACC=MACC, NMEM=NMEM, AW=aw, NEXP=64, NGRP=8, NCONST=64, W=61, LF=3, LD=10, LDIV=28, LR=LR,
                PAGE_W=page_w, LINE=line, FIFO=1024, IFIFO=512, OFIFO=512, REPLAY=16384, TOPBUF=2 * NT + 2 * C + LR + 3)

KINDS = {'vit': dict(kind='vit', d=16, h=2, D=32, ch=16, Ts=8), 'f32': dict(kind='vit', d=16, h=2, D=32, ch=16, Ts=64, wfmt='f32'),
         'llm': dict(kind='llm', d=16, h=2, D=24, ch=12, wfmt='bf16', Ts=8), 'i8': dict(kind='vit', d=16, h=2, D=16, ch=16, Ts=64, wfmt='i8')}

def setup(C, NT, FR, MACC, kn, T, seed=0, plkw={}, **hwkw):
    kd = dict(KINDS[kn])
    if kn == 'llm' and C == 8: kd.update(D=32, ch=16)
    cfg = V.Cfg(T=T, C=C, NT=NT, nblk=1, Lf=3, Ld=10, Ldiv=28, Lr=2, **kd)
    md = V.mkmodel(cfg, seed)
    cf = hw(C, NT, FR, MACC, **hwkw)
    mm = (0, 1, 2) if cf['NMEM'] == 3 else (0, 1, 1)
    sh = dict(kind=cfg.kind, T=T, d=cfg.d, h=cfg.h, D=cfg.D, ch=cfg.ch, Ts=cfg.Ts, wfmt=cfg.wfmt)
    pl = PL.Plan(cf, sh, conv(cfg, md), mm=mm, **plkw)
    v32_num.FL.reset(); ref = V.golden(cfg, md); fg = v32_num.FL.get(); v32_num.FL.reset()
    want = bytearray()
    r16 = np.ascontiguousarray(ref, np.float16).view(np.uint16)
    return cfg, cf, pl, r16, fg

def outwords(mem, img, pl, cf):
    data = b''.join(mem.read(a, n) for a, n in img['out'])
    C, NT = cf['C'], cf['NT']; got = {}; i = 0
    for st in range(pl.F):
        for k in range(pl.d):
            for g in range(NT):
                for r in range(C):
                    got[(st * pl.R + g * C + r, k)] = int.from_bytes(data[i:i + 2], 'little'); i += 2
    return got

def compare(got, r16, T, d):
    return sum(1 for t in range(T) for k in range(d) if got[(t, k)] != int(r16[t, k]))

def one(C, NT, FR, MACC, kn, T, bubble=0.0, seed=0, split=1, verbose=True, **hwkw):
    t0 = time.time()
    cfg, cf, pl, r16, fg = setup(C, NT, FR, MACC, kn, T, seed, **hwkw)
    pages = pl.pages()
    mem = S.Mem(); img = PL.job_image(mem, 0x10000, cf, pages, pl.wgt, pl.inp, pl.nstore * 2 * C, split=split)
    sysm = S.Sys(cf, mem, seed=seed + 1, bubble=bubble)
    res = sysm.run(img['desc'])
    st = E.unpack_bytes(E.STATUS, mem.read(img['status'], 64)); ds = E.unpack_bytes(E.DESC, mem.read(img['desc'], 64))
    bad = compare(outwords(mem, img, pl, cf), r16, T, pl.d) if res[0] == 0 else -1
    flags = (bool(st['sticky'] & 1), bool(st['sticky'] & 2), bool(st['sticky'] & 4))
    ok = res == (0, 0) and bad == 0 and ds['state'] == E.ST_DONE and st['result'] == 0 and flags == fg
    if verbose:
        print(f"C {C} tiles {NT} FR {FR} MACC {MACC} {kn} T {T} bubble {bubble} split {split}: answer {res} values {T * pl.d} wrong {bad} "
              f"status flags {flags} reference {fg} state {ds['state']} tokens {pl.n_tok} pages {len(pages)} weights {len(pl.wgt)} B "
              f"cycles {st['cycles']} bubbles {st['bubbles']} {'OK' if ok else 'NG'} {time.time() - t0:.0f}s {sysm.log[-3:] if not ok else ''}", flush=True)
    return ok

def _run(c):
    try: return one(**c)
    except Exception as e:
        import traceback; print('FAILED', c, type(e).__name__, e, traceback.format_exc()[-600:], flush=True); return False

def image(out, C, NT, FR, MACC, kn, T, bubble=0.0, seed=0, split=1, **hwkw):
    """a job as memory images (ttb_img.py); the images are run again with other bubbles and compared under the mask"""
    import ttb_img as IMG
    cfg, cf, pl, r16, fg = setup(C, NT, FR, MACC, kn, T, seed, **hwkw)
    mem = S.Mem(); img = PL.job_image(mem, 0x10000, cf, pl.pages(), pl.wgt, pl.inp, pl.nstore * 2 * C, split=split)
    before = IMG.copy(mem)
    res = S.Sys(cf, mem, seed=seed + 1, bubble=bubble).run(img['desc'])
    bad = compare(outwords(mem, img, pl, cf), r16, T, pl.d)
    IMG.write_job(out, before, IMG.copy(mem), img['desc'], img['status'], cf, res)
    exp, mask = IMG.read_hex(out + '/expect.hex'), IMG.read_hex(out + '/mask.hex')
    diffs = []
    for b2 in (0.0, 0.4):
        m2 = S.Mem()
        for base, b in IMG.read_hex(out + '/in.hex'): m2.add(base, b)
        r2 = S.Sys(cf, m2, seed=seed + 7, bubble=b2).run(img['desc'])
        diffs.append((r2, IMG.compare(exp, mask, IMG.copy(m2))))
    print(f"{out}: answer {res} wrong against the reference {bad}; run again from in.hex: {diffs}", flush=True)
    return res == (0, 0) and bad == 0 and all(r == (0, 0) and d == 0 for r, d in diffs)

def mutants(C, NT, FR, MACC, kn, T, seed=0):
    """the comparison must fail when the circuit and the plan do not agree, or when an input byte changes"""
    cfg, cf, pl, r16, fg = setup(C, NT, FR, MACC, kn, T, seed)
    pages = pl.pages()
    def run(cf2=None, flip=None):
        mem = S.Mem(); img = PL.job_image(mem, 0x10000, cf, pages, pl.wgt, pl.inp, pl.nstore * 2 * C)
        if flip:
            a, n = img['where'][flip[0]][0]; b = bytearray(mem.read(a + flip[1], 1)); b[0] ^= flip[2]; mem.write(a + flip[1], b)
        res = S.Sys(cf2 or cf, mem, seed=seed + 1).run(img['desc'])
        return res, (compare(outwords(mem, img, pl, cf), r16, T, pl.d) if res[0] == 0 else -1)
    out = [('as specified', run())]
    for k in ('LD', 'LDIV', 'LR', 'LF'):
        for dlt in (1, -1):
            out.append(('circuit %s %+d' % (k, dlt), run(cf2=dict(cf, **{k: cf[k] + dlt}))))
    out.append(('one bit of the weights (byte 1)', run(flip=(1, 1, 0x80))))
    out.append(('one bit of the weights (middle)', run(flip=(1, (len(pl.wgt) // 2) | 3, 0x40))))
    out.append(('one bit of the inputs', run(flip=(2, 5, 0x04))))
    ok = True
    for name, (res, bad) in out:
        good = res == (0, 0) and bad == 0
        want = name == 'as specified'
        free = name in ('circuit LDIV -1', 'circuit LR +1', 'circuit LR -1')   # a divider that ends early, and counts of waiting tokens: not wrong
        ok &= free or good == want
        print(f"    {name}: answer {res} wrong {bad} -> {'passes' if good else 'fails'} {'(either is right)' if free else 'OK' if good == want else 'NG'}", flush=True)
    return ok

if __name__ == '__main__':
    what = sys.argv[1]
    if what == 'mut':
        C, NT, FR, MACC = (int(x) for x in sys.argv[2:6])
        print('all right' if mutants(C, NT, FR, MACC, sys.argv[6], int(sys.argv[7])) else 'NOT all right')
    if what == 'image':
        C, NT, FR, MACC = (int(x) for x in sys.argv[3:7])
        image(sys.argv[2], C, NT, FR, MACC, sys.argv[7], int(sys.argv[8]), split=2)
    if what == 'one':
        C, NT, FR, MACC = (int(x) for x in sys.argv[2:6]); kn = sys.argv[6]; T = int(sys.argv[7])
        one(C, NT, FR, MACC, kn, T, bubble=float(sys.argv[8]) if len(sys.argv) > 8 else 0.0)
    if what == 'matrix':
        from multiprocessing import Pool
        cases = []
        PAIRS = ((1, 1), (2, 1), (2, 2), (4, 1), (4, 2), (4, 4))
        i = 0
        for C in (4, 8):
            for NT in (1, 2, 3):
                for kn in ('vit', 'f32', 'llm', 'i8'):
                    for FR, MACC in PAIRS:
                        i += 1
                        T = {4: (10, 13, 7), 8: (21, 11, 17)}[C][i % 3]
                        cases.append(dict(C=C, NT=NT, FR=FR, MACC=MACC, kn=kn, T=T, bubble=(0.0, 0.3, 0.7)[i % 3], split=1 + i % 3,
                                          page_w=(1024, 128, 256)[i % 3], line=(64, 32)[i % 2], seed=i % 5))
        sel = sys.argv[2] if len(sys.argv) > 2 else ''
        if sel: cases = [c for c in cases if str(c['C']) in sel.split(',')]
        if len(sys.argv) > 3: cases = [c for c in cases if c['kn'] in sys.argv[3].split(',')]
        with Pool(4) as p: res = p.map(_run, cases, chunksize=1)
        print('all right: %d of %d' % (sum(res), len(res)))

def patch(pages, C, NL, pred, change, track=0):
    """change the first instruction of a track for which pred(op, p) holds; returns new pages"""
    out = [list(pg) for pg in pages]
    for pi, pg in enumerate(out):
        h = E.unpack(E.PAGE_HEAD, pg[0]); o = 1 + E.PLAN_WORDS if pi == 0 else 1
        lo = o + (0, h['tok'], h['tok'] + h['uop'])[track]; hi = lo + (h['tok'], h['uop'], h['ret'])[track]
        pc = lo
        while pc < hi:
            hd = E.unpack(E.HEAD, pg[pc]); op = E.OPN.get(hd['opc']); p = E.unpack(E.P[op], hd['p'])
            if pred(op, p):
                change(p); hd['p'] = E.pack(E.P[op], p); pg[pc] = E.pack(E.HEAD, hd); return out
            pc += 1 + len(E.EXT.get(op, ()))
    raise ValueError('no such instruction')

def scen(C, NT, FR, MACC, kn, T, seed=0, verbose=True):
    t0 = time.time(); log = []; ok = True
    cfg, cf, pl, r16, fg = setup(C, NT, FR, MACC, kn, T, seed)
    NL = 1 if FR == 1 else 2
    pages = pl.pages(); nout = pl.nstore * 2 * C
    mem = S.Mem(); base = [0x10000]
    def image(pg=pages, wgt=pl.wgt, inp=pl.inp, **kw):
        img = PL.job_image(mem, base[0], cf, pg, wgt, inp, nout, **kw); base[0] = img['end'] + 0x1000 - img['end'] % 0x1000; return img
    sysm = S.Sys(cf, mem, seed=seed + 1, bubble=0.2)
    def state(img): return E.unpack_bytes(E.DESC, mem.read(img['desc'], 64))['state']
    def stat(img): return E.unpack_bytes(E.STATUS, mem.read(img['status'], 64))
    def good(tag, plan=pl, flags=0):
        nonlocal ok
        pg = plan.pages() if plan is not pl else pages
        img = image(pg, plan.wgt, plan.inp, flags=flags); res = sysm.run(img['desc'])
        bad = compare(outwords(mem, img, pl, cf), r16, T, pl.d) if res[0] == 0 else -1
        o = res == (0, 0) and bad == 0 and state(img) == E.ST_DONE and stat(img)['result'] == 0
        ok &= o; log.append('%s: next job answer %s wrong %d %s' % (tag, res, bad, 'OK' if o else 'NG')); return img
    def expect(tag, res, want, img, st_want, wrote=True):
        nonlocal ok
        sb = stat(img)
        o = res == want and state(img) == st_want and ((sb['magic'] == E.STAT_MAGIC and sb['result'] == want[0] and sb['fault'] == want[1]) if wrote else sb['magic'] == 0)
        ok &= o; log.append('%s: answer %s state %d status %s %s' % (tag, res, state(img), (sb['result'], sb['fault']) if wrote else 'not written', 'OK' if o else 'NG'))
    first = good('first job')
    total = stat(first)['cycles']
    for frac in (0.02, 0.3, 0.6, 0.97):                     # abort at several places (the start CLR, the plan, the STORE words)
        img = image(); res = sysm.run(img['desc'], abort_at=int(total * frac)); expect('abort at %.2f' % frac, res, (2, 0), img, E.ST_FAULT)
        good('after the abort at %.2f' % frac)
    img = image(); res = sysm.run(img['desc'], abort_at=int(total * 0.5), no_mem=True); expect('abort that does not write', res, (2, 0), img, E.ST_RUNNING, wrote=False)
    good('after the abort that does not write')
    # errors
    def bad_const(p): p['a'] = 1000
    def bad_pop(p): p['kind'] = E.POP_K
    cases = [('constant address out of range (t_err)', dict(pg=patch(pages, C, NL, lambda op, p: op == 'CONST' and p['tab'] == 0 and p['a'] == PL.CB, bad_const)), E.FK_PLAN),
             ('take of the wrong kind (ld_err)', dict(pg=patch(pages, C, NL, lambda op, p: op == 'POP' and p['kind'] == E.POP_X, bad_pop)), E.FK_PLAN),
             ('unknown opcode', dict(pg=[pages[0][:6] + [pages[0][6] & ~31] + pages[0][7:]] + pages[1:]), E.FK_PLAN),
             ('weights shorter than the plan (range)', dict(wgt=pl.wgt[:len(pl.wgt) // 2 // 64 * 64]), E.FK_RANGE),
             ('inputs shorter than the plan (range)', dict(inp=pl.inp[:64]), E.FK_RANGE),
             ('time limit', dict(limit=2), E.FK_LIMIT)]
    for tag, kw, kind in cases:
        img = image(**kw); res = sysm.run(img['desc']); expect(tag, res, (3, kind), img, E.ST_FAULT)
        good('after: ' + tag)
    img = image(split=3)                                     # a bus error: the second extent of the weights is not memory
    row = img['table'] + 16 * 2
    mem.write(row, (int.from_bytes(mem.read(row, 8), 'little') + 0x40000000).to_bytes(8, 'little'))
    res = sysm.run(img['desc']); expect('bus error', res, (3, E.FK_BUS), img, E.ST_FAULT); good('after the bus error')
    img = image(); mem.write(img['table'] + 16 + 12, bytes([3]))    # the kind of a row is wrong
    res = sysm.run(img['desc']); expect('extent table', res, (3, E.FK_RANGE), img, E.ST_FAULT); good('after the extent table')
    # KEEP
    cfg2, cf2, pl2, _, _ = setup(C, NT, FR, MACC, kn, T, seed, plkw=dict(only_store=True))
    img = image(pl2.pages(), b'', b'', flags=E.FL_KEEP); res = sysm.run(img['desc'])
    bad = compare(outwords(mem, img, pl, cf), r16, T, pl.d) if res[0] == 0 else -1
    o = res == (0, 0) and bad == 0; ok &= o; log.append('KEEP job that only stores: answer %s wrong %d %s' % (res, bad, 'OK' if o else 'NG'))
    img = image(); sysm.run(img['desc'], abort_at=int(total * 0.4))
    img = image(pl2.pages(), b'', b'', flags=E.FL_KEEP); res = sysm.run(img['desc']); expect('KEEP after an abort', res, (4, 0), img, E.ST_FAULT)
    img = image(pl2.pages(), b'', b''); res = sysm.run(img['desc'])       # without KEEP: the old values must not be read
    data = b''.join(mem.read(a, n) for a, n in img['out'])[:nout]
    o = res == (0, 0) and not any(data); ok &= o; log.append('job without KEEP that only stores: answer %s, all zero %s %s' % (res, not any(data), 'OK' if o else 'NG'))
    good('after that')
    # not READY, wrong magic
    before = bytes(mem.read(first['desc'], 64)) + bytes(mem.read(first['status'], 64))
    res = sysm.run(first['desc']); o = res == (1, 0) and before == bytes(mem.read(first['desc'], 64)) + bytes(mem.read(first['status'], 64))
    ok &= o; log.append('not READY: answer %s, memory unchanged %s' % (res, 'OK' if o else 'NG'))
    img = image(); mem.write(img['desc'], b'XXXX'); before = bytes(mem.read(img['desc'], 64))
    res = sysm.run(img['desc']); o = res == (3, E.FK_DESC) and before == bytes(mem.read(img['desc'], 64)) and stat(img)['magic'] == 0
    ok &= o; log.append('wrong magic: answer %s, memory unchanged %s' % (res, 'OK' if o else 'NG')); good('after the wrong magic')
    if verbose:
        print(f"== C {C} tiles {NT} FR {FR} MACC {MACC} {kn} T {T}: {'all OK' if ok else 'NG'} ({len(log)} checks, {time.time() - t0:.0f}s)")
        for l in log: print('   ', l)
        sys.stdout.flush()
    return ok

def _scen(c):
    try: return scen(**c)
    except Exception as e:
        import traceback; print('FAILED', c, type(e).__name__, e, traceback.format_exc()[-900:], flush=True); return False

if __name__ == '__main__' and sys.argv[1] == 'scen':
    from multiprocessing import Pool
    cs = [dict(C=4, NT=2, FR=4, MACC=2, kn='vit', T=10), dict(C=4, NT=1, FR=1, MACC=1, kn='llm', T=7), dict(C=4, NT=3, FR=2, MACC=2, kn='f32', T=13),
          dict(C=8, NT=2, FR=4, MACC=4, kn='llm', T=21), dict(C=4, NT=2, FR=2, MACC=1, kn='i8', T=10), dict(C=8, NT=1, FR=4, MACC=1, kn='vit', T=11)]
    if len(sys.argv) > 2: cs = cs[:int(sys.argv[2])]
    with Pool(2) as p: res = p.map(_scen, cs, chunksize=1)
    print('all right: %d of %d' % (sum(res), len(res)))

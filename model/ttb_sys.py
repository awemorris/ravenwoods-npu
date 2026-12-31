#!/usr/bin/python3
#
# Lumiere GPU
# Copyright (C) 2026 Awe Morris
#
# SPDX-License-Identifier: Zlib
#
"""
ttb_sys.py: a model of the whole TTB.  A job is started with the address of
its descriptor; the plan, the weights and the inputs are read from a memory
image through the DMA, the sequencer turns the instructions into tokens, the
loader makes the column inputs, the tiles (ttb_vec2.Tile with the edge unit)
run on the fast clock, the words of the return path come back through the
lanes and the top buffer, and the outputs and the status block are written
to the memory image.  Values pass between the parts only in the fields of
the token, of the column inputs, of the lanes and of the FIFOs.

Not modelled one to one: the bus is served once in a cycle of the array
clock, a page of the plan is one request, the extent table is read at the
start of the job.
"""
import random
from collections import deque

from ttb_vec import hsplit, wfmt
from ttb_vec2 import Tile, blank, T_NOP, T_MAC, T_DRN, T_CLR, T_LOAD, T_CONST, CLR_ALL, CLR_SUMS, CLR_MARKS
from ttb_vec3 import TopBuf
import ttb_enc as E
from ttb_enc import F0, F1, F2, F3

from ttb_vec4 import TileU, T2I


class Fault(Exception):
    def __init__(self, kind, addr=0, result=3):
        Exception.__init__(self, kind)
        self.kind, self.addr, self.result = kind, addr, result


class Mem:
    """the memory image: regions of bytes; an address outside the regions answers with an error"""

    def __init__(self):
        self.reg = []

    def add(self, base, data):
        self.reg.append((base, bytearray(data)))
        return base

    def find(self, addr, n):
        for base, b in self.reg:
            if base <= addr and addr + n <= base + len(b):
                return b, addr - base
        return None, 0

    def read(self, addr, n):
        b, o = self.find(addr, n)
        return None if b is None else bytes(b[o:o + n])

    def write(self, addr, data):
        b, o = self.find(addr, len(data))
        if b is None:
            return False
        b[o:o + len(data)] = data
        return True


class Sys:
    def __init__(self, cf, mem, seed=0, bubble=0.0, lat=(1, 3)):
        self.cf, self.mem = cf, mem
        self.C, self.NT, self.FR = cf['C'], cf['NT'], cf['FR']
        self.NL = 1 if self.FR == 1 else 2
        self.rng = random.Random(seed)
        self.bubble, self.lat = bubble, lat
        self.tiles = [TileU(cf, g) for g in range(self.NT)]
        self.top = TopBuf(self.C, self.FR, cf['TOPBUF'])
        self.owner = None
        self.cyc = 0
        self.log = []
        self.empty()

    # ------------------------------------------------------------ the loader side
    def empty(self):
        self.wf, self.inf, self.of = bytearray(), bytearray(), bytearray()
        self.rp, self.rp_ok, self.rpos = bytearray(), False, 0
        self.cmax, self.z, self.kbase, self.vmax = [0] * self.C, [0] * self.C, [1] * self.C, 1
        self.xl, self.xt = [], []
        self.pg = {}
        self.top_clr = 1
        self.ld_err = 0
        self.prev = dict(w=0, i=0, osp=0, wd=False, idn=False)
        self.okc = dict(self.prev)
        self.store_ring = 0

    def lderr(self, why):
        self.ld_err = 1
        self.log.append('ld_err: ' + why)

    def fmtcols(self, fmt, raw, nb):
        col = []
        for j in range(self.C):
            sg, sig, sh, bad = wfmt(fmt, int.from_bytes(raw[nb * j:nb * (j + 1)], 'little'), self.cmax[j], self.z[j])
            if bad:
                self.sticky |= E.SB_WNAN
            col.append(sg << 18 | sig << 6 | sh)
        return col

    def take(self, fifo, n, done, what):
        if len(fifo) < n:
            if done:
                raise Fault(E.FK_RANGE)
            self.lderr('a take from the empty ' + what)
            return bytes(n)
        b = bytes(fifo[:n])
        del fifo[:n]
        return b

    def hcol(self, word, base):
        sg, sig, e = hsplit(word)
        return sg << 18 | sig << 6 | min(max(base - e, 0), 63)

    def loader(self, tok, ld):
        """the column inputs of the token (into tok['col']); returns the takes from the top buffer"""
        C = self.C
        heads = self.top.out()[0]
        src, fmt = ld['src'], ld['fmt']
        nb = (1, 1, 2, 2, 4, 4, 0, 0)[fmt]
        col = [0] * C
        pw = pe = 0
        if src == E.SRC_DRAM:
            if ld['first']:
                hdr = self.take(self.wf, 2 * C, self.w_done, 'weight FIFO')
                self.cmax = [int.from_bytes(hdr[2 * j:2 * j + 2], 'little', signed=True) for j in range(C)]
                if fmt < 2:
                    self.z = list(self.take(self.wf, C, self.w_done, 'weight FIFO'))
                self.rp, self.rp_ok = bytearray(), False
            raw = self.take(self.wf, nb * C, self.w_done, 'weight FIFO')
            self.rp += raw
            if len(self.rp) > self.cf['REPLAY']:
                self.lderr('a group larger than the replay store')
            if ld['last']:
                self.rp_ok = True
            col = self.fmtcols(fmt, raw, nb)
        elif src == E.SRC_REPLAY:
            if ld['rew']:
                self.rpos = 0
            raw = bytes(self.rp[self.rpos:self.rpos + nb * C])
            self.rpos += nb * C
            if not self.rp_ok or len(raw) < nb * C:
                self.lderr('REPLAY of a store that is not filled')
                raw = bytes(nb * C)
            col = self.fmtcols(fmt, raw, nb)
        elif src == E.SRC_WORD:
            if heads[0] is None or heads[0][0] != E.K_DATA:
                self.lderr('WORD without a data word')
            else:
                col = [self.hcol((heads[0][1] >> (16 * j)) & 0xFFFF, self.kbase[j]) for j in range(C)]
            pw = 1
        elif src == E.SRC_TKEY:
            if ld['tkfirst']:
                if len(self.xl) != C:
                    self.lderr('TKEY of a plane that is not full')
                self.xt, self.xl = self.xl + [0] * (C - len(self.xl)), []
            col = [self.hcol((self.xt[j] >> (16 * ld['tksel'])) & 0xFFFF, self.vmax) for j in range(C)] if self.xt else col
        elif src == E.SRC_CEXP:
            if fmt < 6:
                cv = [0 if fmt < 2 else self.cmax[j] - (10, 7, 11, 11)[fmt - 2] for j in range(C)]
            else:
                cv = [(self.kbase[j] if fmt == 6 else self.vmax) - 25 for j in range(C)]
            col = [v & 0x7FFFF for v in cv]
        elif src == E.SRC_CONST:
            w = int.from_bytes(self.take(self.wf, 4, self.w_done, 'weight FIFO'), 'little')
            col[0], col[1], col[2] = w & 0x7FFFF, w >> 19, tok['ca']     # the value, and the address in the frame 2
        elif src == E.SRC_LOAD:
            b = self.take(self.inf, 2 * C, self.i_done, 'input FIFO')
            col = [int.from_bytes(b[2 * r:2 * r + 2], 'little') for r in range(C)]
        if ld['w0pop'] and src != E.SRC_WORD:
            if heads[0] is None or heads[0][0] != E.K_DATA:
                self.lderr('a take without a data word')
            elif len(self.xl) >= C:
                self.lderr('the planes of the transposer overlap')
            else:
                self.xl.append(heads[0][1])
            pw = 1
        if ld['epop']:
            h = heads[self.NL - 1]
            if h is None or h[0] != E.K_EXP or (self.NL == 1 and pw):
                self.lderr('a take without an exponent word')
            else:
                ex = [(h[1] >> (16 * j)) & 31 for j in range(C)]
                if ld['edst']:
                    self.vmax = max([1 if ld['vclr'] else self.vmax] + ex)
                else:
                    self.kbase = ex
            pe = 1
        tok['col'] = col
        return pw, pe

    # ------------------------------------------------------------ one cycle of the array clock
    def tick(self, tok=None, ld=None):
        C = self.C
        cur = dict(w=len(self.wf), i=len(self.inf), osp=self.cf['OFIFO'] - len(self.of), wd=self.w_done, idn=self.i_done)
        self.okc, self.prev = self.prev, cur
        pw = pe = 0
        if tok is not None:
            pw, pe = self.loader(tok, ld)
            self.ntok += 1
        elif self.running:
            self.nbub += 1
        for beat in range(self.FR):
            o = [t.out() for t in self.tiles]
            self.top.edge(beat, self.top_clr, o[0]['up_o'], pw, pe)
            for g, t in enumerate(self.tiles):
                last = g == self.NT - 1
                t.edge(beat, tok if g == 0 else o[g - 1]['bus'], o[g - 1]['dn_o'] if g else None,
                       o[g]['dn_o'] if last else o[g + 1]['up_o'], 0 if last else o[g + 1]['err'],
                       0 if last else o[g + 1]['stat'])
            _, store, terr = self.top.out()
            if terr and not self.top_clr:
                self.lderr('the top buffer')
            if store is not None:
                self.store_ring -= 1
                if not self.top_clr:
                    self.of += store.to_bytes(2 * C, 'little')
                    if len(self.of) > self.cf['OFIFO']:
                        self.lderr('the output FIFO is full')
        self.cyc += 1
        self.dma()
        if self.running:
            self.run_cyc += 1
            if not self.stopping:
                if self.abort_at is not None and self.run_cyc >= self.abort_at:
                    raise Fault(0, result=2)
                if self.run_cyc > self.limit * 1024:
                    raise Fault(E.FK_LIMIT)
                if self.warn and self.run_cyc > self.warn * 1024:
                    self.sticky |= E.SB_WARN

    # ------------------------------------------------------------ the DMA
    def start_streams(self, rows):
        self.ext = {k: [] for k in range(4)}
        for r in rows:
            self.ext[r['kind']].append([r['addr'], r['bytes']])
        self.spos = {k: [0, 0] for k in range(4)}  # the row and the offset in it
        self.pend = []                              # requests on the bus: [due, kind, addr, n, data]
        self.due = {}
        self.out_w = 0
        self.w_done = self.i_done = False
        self.w_fly = self.i_fly = 0
        self.pg_req = 0                             # pages asked
        self.pg_free = 0                            # pages that all the tracks have left

    def next_addr(self, k, n):
        while self.spos[k][0] < len(self.ext[k]):
            row, off = self.spos[k]
            addr, size = self.ext[k][row]
            if off + n <= size:
                self.spos[k][1] += n
                return addr + off
            self.spos[k] = [row + 1, 0]
        return None

    def more(self, k):
        row, off = self.spos[k]
        return any(off < size if i == row else True for i, (_, size) in enumerate(self.ext[k]) if i >= row)

    def issue(self, kind, addr, n, data=None, scale=1):
        d = max(self.due.get(kind, 0), self.cyc + scale * self.rng.randint(*self.lat))
        self.due[kind] = d
        self.pend.append([d, kind, addr, n, data])

    def dma(self):
        LINE = self.cf['LINE']
        for rq in [r for r in self.pend if r[0] <= self.cyc]:
            self.pend.remove(rq)
            _, kind, addr, n, data = rq
            if data is not None:
                ok = self.mem.write(addr, data)
            else:
                b = self.mem.read(addr, n)
                ok = b is not None
            if not ok:
                if self.stopping:
                    continue
                raise Fault(E.FK_BUS, addr)
            if self.stopping:
                continue
            if kind == 'W':
                self.wf += b
                self.w_fly -= n
                self.w_done = not self.more(1) and self.w_fly == 0
            elif kind == 'I':
                self.inf += b
                self.i_fly -= n
                self.i_done = not self.more(2) and self.i_fly == 0
            elif kind == 'P':
                self.page_in(b)
            elif kind == 'S':
                self.sync = b if data is None else True
        if self.stopping or not self.streaming:
            return
        pw = self.cf['PAGE_W'] * 8
        if self.pg_req - self.pg_free < 2 and self.more(0):
            a = self.next_addr(0, pw)
            if a is None:
                raise Fault(E.FK_RANGE)
            self.pg_req += 1
            self.issue('P', a, pw, scale=pw // LINE)
        elif len(self.of) >= LINE:
            a = self.next_addr(3, LINE)
            if a is None:
                raise Fault(E.FK_RANGE)
            self.issue('O', a, LINE, bytes(self.of[:LINE]))
            del self.of[:LINE]
        elif self.cf['IFIFO'] - len(self.inf) - self.i_fly >= LINE and self.more(2):
            self.i_fly += LINE
            self.issue('I', self.next_addr(2, LINE), LINE)
        elif self.cf['FIFO'] - len(self.wf) - self.w_fly >= LINE and self.more(1):
            self.w_fly += LINE
            self.issue('W', self.next_addr(1, LINE), LINE)
        if not self.more(1) and self.w_fly == 0:
            self.w_done = True
        if not self.more(2) and self.i_fly == 0:
            self.i_done = True

    def io(self, addr, n=0, data=None):
        """one read or write on the bus, waited for (bubbles)"""
        self.sync = None
        self.issue('S', addr, n, data)
        while self.sync is None:
            self.tick()
        return self.sync

    def page_in(self, b):
        if self.pg_seen and self.pg_seen[-1]['end'] == 'END':
            return                                      # a page after the last one is not looked at
        idx = len(self.pg_seen)
        words = [int.from_bytes(b[8 * i:8 * i + 8], 'little') for i in range(len(b) // 8)]
        h, wt, wu, wr = E.split_page(words, idx == 0)
        if h['magic'] != E.PAGE_MAGIC or (1 + E.PLAN_WORDS if idx == 0 else 1) + h['tok'] + h['uop'] + h['ret'] > len(words):
            raise Fault(E.FK_PLAN)
        if idx == 0:
            ph = E.unpack(E.PLAN_W1, words[1])
            if ph['magic'] != E.PLAN_MAGIC:
                raise Fault(E.FK_PLAN)
            cf = self.cf
            w2, w3 = E.unpack(E.PLAN_W2, words[2]), E.unpack(E.PLAN_W3, words[3])
            same = dict(c=cf['C'], nt=cf['NT'], lf=cf['LF'], ld=cf['LD'], ldiv=cf['LDIV'], lr=cf['LR'], fr=cf['FR'],
                        macc=cf['MACC'], nmem=cf['NMEM'], ver=1)
            w4 = E.unpack(E.PLAN_W4, words[4])
            if any(w2[k] != v for k, v in same.items()) or w4['accw'] != cf['W'] or w4['pagew'] != cf['PAGE_W']:
                raise Fault(E.FK_PLAN)                  # a plan made for another circuit
            if w3['aw'] > cf['AW'] or w3['ngrp'] > cf['NGRP'] or w3['nexp'] > cf['NEXP'] or w3['nconst'] > cf['NCONST']:
                raise Fault(E.FK_PLAN)
            for t in self.tiles:
                t.T = ph['t']
        x0 = self.pg_seen[-1]['x'] if self.pg_seen else 0
        try:
            tk, x, end = E.expand(wt, x0, self.C, self.NL, 0)
            uo, _, _ = E.expand(wu, x0, self.C, self.NL, 1)
            rt, _, _ = E.expand(wr, x0, self.C, self.NL, 2)
        except (ValueError, IndexError, TypeError):
            raise Fault(E.FK_PLAN)
        if end is None:
            raise Fault(E.FK_PLAN)
        cf = self.cf
        if end == 'NEXT' and x - x0 < cf['LF'] + 1:
            raise Fault(E.FK_PLAN)                      # a page too short to hand over
        if any(not x0 <= k < x for k in list(uo) + list(rt)):
            raise Fault(E.FK_PLAN)                      # an item of UOP or RET out of the page
        for its in list(tk.values()) + list(uo.values()) + list(rt.values()):
            for it in its:
                k = it['k']
                acc = {'MAC': [it['fd'][:3]] if k == 'MAC' else [], 'LOAD': [it.get('acc')], 'RD': [(0, 0, it.get('a'))],
                       'U': [it.get('ra'), it.get('rb'), it.get('w')]}.get(k, [])
                if any(a is not None and not 0 <= a[2] < (1 << cf['AW']) for a in acc):
                    raise Fault(E.FK_PLAN)              # an address out of the macro
                if k == 'U':                            # the second word of a binary32
                    two = [it['ra']] if it['op'] in (E.U_YAC, E.U_RES2, E.U_PV) else []
                    two += [it['w']] if it['op'] == E.U_YAC or (it['op'] == E.U_PV and not it['fl'] & F1) else []
                    if any(a is not None and a[2] + 1 >= (1 << cf['AW']) for a in two):
                        raise Fault(E.FK_PLAN)
                if k == 'CONST' and it['a'] >= (513 if it['tab'] else cf['NCONST']):
                    raise Fault(E.FK_PLAN)
                if k in ('LOAD', 'RD') and it['tile'] >= self.NT:
                    raise Fault(E.FK_PLAN)
                if (k == 'U' or (k == 'LOAD' and it['st'])) and it['grp'] >= cf['NGRP']:
                    raise Fault(E.FK_PLAN)
                if k == 'U' and any(c >= cf['NCONST'] for c in it['c']):
                    raise Fault(E.FK_PLAN)
        self.pg_seen.append(dict(tok=tk, uop=uo, ret=rt, x=x, end=end, x0=x0))

    # ------------------------------------------------------------ the job
    def token(self, **kw):
        t = blank(self.C, self.NL)
        t.update(uo=None, **kw)
        return t

    LD0 = dict(src=0, fmt=0, first=0, last=0, rew=0, w0pop=0, epop=0, edst=0, vclr=0, tksel=0, tkfirst=0, io=0)

    def run(self, desc_addr, session=0, abort_at=None, no_mem=False):
        """one request; returns (result, fault kind)"""
        self.running = self.stopping = self.streaming = False
        self.abort_at, self.limit, self.warn = abort_at, 1 << 30, 0
        self.ntok = self.nbub = self.run_cyc = 0
        self.sticky = 0
        self.sat_pos = self.plan_pos = 0
        self.pend, self.due = [], {}
        self.w_done = self.i_done = False
        self.pg_seen = []
        self.empty()
        self.top_clr = 0
        d = None
        wrote = False
        try:
            b = self.io(desc_addr, 64)
            d = E.unpack_bytes(E.DESC, b)
            if d['magic'] != E.DESC_MAGIC or d['ver'] != 1:
                raise Fault(E.FK_DESC)
            if d['state'] != E.ST_READY:
                return self.answer(1, 0)
            if d['status'] % 64 or d['table'] % 16:
                raise Fault(E.FK_DESC)
            self.io(desc_addr, data=bytes(E.pack_bytes(E.DESC, dict(d, state=E.ST_RUNNING), 64)[:32]))
            wrote = True
            self.running = True
            self.limit = d['limit'] or (1 << 30)
            self.warn = d['warn']
            keep = d['flags'] & E.FL_KEEP
            if keep and self.owner != session:
                raise Fault(0, result=4)
            self.owner_was, self.owner = self.owner, None
            nrow = d['n_plan'] + d['n_wgt'] + d['n_in'] + d['n_out']
            rows = []
            for i in range(nrow):
                r = E.unpack_bytes(E.EXTENT, self.io(d['table'] + 16 * i, 16))
                want = 0 if i < d['n_plan'] else 1 if i < d['n_plan'] + d['n_wgt'] else 2 if i < nrow - d['n_out'] else 3
                if r['kind'] != want or r['addr'] % self.cf['LINE'] or r['bytes'] % self.cf['LINE']:
                    raise Fault(E.FK_RANGE)
                if want == 0 and r['bytes'] % (8 * self.cf['PAGE_W']):
                    raise Fault(E.FK_RANGE)             # a row of the plan that is not whole pages
                rows.append(r)
            self.start_streams(rows)
            self.streaming = True
            self.plan(keep)
            self.finish(desc_addr, d, session)
            return self.answer(0, 0)
        except Fault as f:
            return self.fault(f, desc_addr, d, wrote and not no_mem)

    def emit(self, tok, ld=None, wait=lambda: False):
        while wait() or (self.bubble and self.rng.random() < self.bubble):
            self.tick()
        self.tick(tok, dict(self.LD0, **(ld or {})))
        self.check()

    def check(self):
        if self.ld_err:
            raise Fault(E.FK_PLAN)
        if self.cyc >= self.err_from and self.tiles[0].err_up:
            raise Fault(E.FK_PLAN)
        st = self.tiles[0].stat_up
        if st & 1 and not self.sticky & E.SB_SAT:
            self.sat_pos = self.ntok
        self.sticky |= st & 7

    def plan(self, keep):
        cf, C, NT, NL = self.cf, self.C, self.NT, self.NL
        LF = cf['LF']
        self.err_from = 1 << 60
        self.emit(self.token(op=T_CLR, x=CLR_MARKS if keep else CLR_ALL))
        self.err_from = self.cyc + 2 * NT + 2
        nclr = 2 * NT + 2 + (0 if keep else max(1 << cf['AW'], cf['NEXP'], cf['NGRP'], cf['NCONST'], 513))
        for _ in range(nclr):
            self.emit(self.token())
        p, tp, up = 0, 0, 0                         # the physical token, the pages of TOK and of UOP and RET
        pipe = deque([None] * LF)
        while True:
            if tp >= len(self.pg_seen):             # the page is not here yet
                if not self.more(0) and self.pg_req == len(self.pg_seen):
                    raise Fault(E.FK_RANGE)
                self.tick()
                continue
            pg = self.pg_seen[tp]
            if p >= pg['x'] and pg['end'] == 'NEXT':
                tp += 1
                continue
            ended = p >= pg['x']
            if ended and p >= pg['x'] + LF:
                break
            n = p - LF
            while self.pg_seen[up]['end'] == 'NEXT' and n >= self.pg_seen[up]['x']:
                up += 1
                self.pg_free += 1                   # all the tracks have left the page
            its = [] if ended else pg['tok'].get(p, [])
            if len(its) > 1 or len(self.pg_seen[up]['uop'].get(n, ())) > 1:
                raise Fault(E.FK_PLAN)
            cur = pipe[0]
            tok = self.token()
            ld = {}
            need = None
            if its and its[0]['k'] == 'MAC':
                tok['fd'] = its[0]['fd']
            if cur:
                k = cur['k']
                if k == 'MAC':
                    tok.update(op=T_MAC, g=cur['g'], sh=cur['tsh'])
                    ld = dict(src=cur['src'], fmt=cur['fmt'], first=cur['first'], last=cur['last'], rew=cur['rew'],
                              w0pop=cur['w0pop'], tkfirst=cur['tkf'], tksel=cur['sel'])
                    need = 'w' if cur['src'] == E.SRC_DRAM else None
                elif k == 'DRN':
                    tok.update(op=T_DRN, g=cur['g'], cexp=cur['cexp'])
                    if cur['cexp']:
                        ld = dict(src=E.SRC_CEXP, fmt=cur['fmt'])
                elif k == 'CONST':
                    tok.update(op=T_CONST, x=cur['tab'], ca=cur['a'])
                    ld, need = dict(src=E.SRC_CONST), 'w'
                elif k == 'LOAD':
                    tok.update(op=T_LOAD, tile=cur['tile'], acc=cur['acc'], exp=cur['exp'])
                    ld, need = dict(src=E.SRC_LOAD, io=cur['io']), 'i'
                    if cur['st']:
                        tok['uo'] = dict(op=E.U_LSTAT, fl=F0 | (F1 if cur['mu'] else 0) | (F2 if cur['fi'] else 0), idx=0,
                                         ud=0, grp=cur['grp'], ra=None, rb=None, w=None, en=(0, 0, 0), c=(0, 0, 0, 0), key=0)
                elif k == 'POP':
                    ld = dict(w0pop=1) if cur['kind'] == E.POP_X else dict(epop=1, edst=int(cur['kind'] == E.POP_V), vclr=cur['vclr'])
            if n >= 0:
                u = self.pg_seen[up]['uop'].get(n)
                if u:
                    if tok['uo']:
                        raise Fault(E.FK_PLAN)
                    tok['uo'] = u[0]
                    tok['u'] = (u[0]['ud'], u[0]['idx'])
                nst = 0
                for r in self.pg_seen[up]['ret'].get(n, ()):
                    if tok['rt'][r['lane']] is not None:
                        raise Fault(E.FK_PLAN)
                    tok['rt'][r['lane']] = dict(tile=r['tile'], kind=r['kind'], exp=r['exp'], m=r['m'], s=r['s'], a=r['a'])
                    nst += r['kind'] == E.K_STORE
            else:
                nst = 0
            wait = lambda: ((need == 'w' and not (self.okc_next('w') >= 16 * C or self.okc_next('wd'))) or
                            (need == 'i' and not (self.okc_next('i') >= 8 * C or self.okc_next('idn'))) or
                            (nst and self.okc_next('osp') < (self.store_ring + 2) * 2 * C))
            self.plan_pos = max(n, 0)
            self.emit(tok, ld, wait)
            self.store_ring += nst
            pipe.popleft()
            pipe.append(its[0] if its else None)
            p += 1
        for _ in range(2 * NT + 2 + cf['LR'] + cf['LD'] + cf['LDIV']):
            self.emit(self.token())
        self.streaming_stop = True

    def okc_next(self, k):
        """the count that decides the token of the next cycle: ld_*_ok is one cycle old when the
        sequencer decides, and the decision is one cycle before the token, so this is the count at the
        head of the cycle two before the token"""
        return self.okc[k]

    def finish(self, desc_addr, d, session):
        self.sticky |= self.tiles[0].stat_up & 7
        self.emit(self.token(op=T_CLR, x=CLR_SUMS))
        self.stopping_streams()
        while self.pend:
            self.tick()
        self.streaming = False
        if self.of:
            LINE = self.cf['LINE']
            data = bytes(self.of) + bytes(-len(self.of) % LINE)
            for o in range(0, len(data), LINE):
                a = self.next_addr(3, LINE)
                if a is None:
                    raise Fault(E.FK_RANGE)
                self.io(a, data=data[o:o + LINE])
        self.empty_all()
        self.io(d['status'], data=self.status(0, 0, 0))
        self.io(desc_addr, data=bytes(E.pack_bytes(E.DESC, dict(d, state=E.ST_DONE), 64)[:32]))
        self.owner = session

    def stopping_streams(self):
        for k in (0, 1, 2):
            self.spos[k] = [len(self.ext[k]), 0]

    def empty_all(self):
        self.top_clr = 1
        self.tick()
        self.empty()

    def status(self, result, kind, addr):
        return bytes(E.pack_bytes(E.STATUS, dict(magic=E.STAT_MAGIC, result=result, fault=kind, sticky=self.sticky,
                                                 cycles=self.run_cyc, bubbles=self.nbub, sat_pos=self.sat_pos,
                                                 plan_pos=self.plan_pos, fault_addr=addr), 64))

    def fault(self, f, desc_addr, d, can_write):
        self.stopping = True
        self.streaming = False
        for _ in range(2 * self.NT + 2 + self.cf['LR']):
            self.tick()
        while self.pend:
            self.tick()
        self.empty_all()
        self.owner = None
        self.stopping = False
        self.running = False
        if can_write and d is not None and f.kind != E.FK_DESC:
            try:
                self.io(d['status'], data=self.status(f.result, f.kind, f.addr))
                self.io(desc_addr, data=bytes(E.pack_bytes(E.DESC, dict(d, state=E.ST_FAULT), 64)[:32]))
            except Fault:
                pass
        return self.answer(f.result, f.kind)

    def answer(self, result, kind):
        self.running = False
        self.log.append('answer %d kind %d cycles %d tokens %d bubbles %d' % (result, kind, self.run_cyc, self.ntok, self.nbub))
        return result, kind

#!/usr/bin/python3
#
# Lumiere GPU
# Copyright (C) 2026 Awe Morris
#
# SPDX-License-Identifier: Zlib
#
"""
ttb_vec2.py: a model of ttb_tile (the edge unit is an empty box) and of
ttb_array, and test vectors for them.

One record is one cycle of the fast clock: the inputs of that cycle and the
outputs (registers) seen in that cycle.  The token bus changes only at the
head of a cycle of the array clock (beat 0).

Sets:
  tile_c<C>_fr<FR>_m<MACC>_w<W>[_n<NEXP>]   ttb_tile  (SA_NMEM is 3 for MACC = 1, else 2)
  array_c<C>_t<NT>_fr<FR>_m<MACC>           ttb_array (SA_ACC_W = 61)
Both use SA_MEM_AW = 6, SA_NEXP = 8 (or the number after _n), SA_LF = 3 and
a unit field of 2 + 2*log2(C) bits {u_v, u_ud, u_idx}.

A tile set starts with fixed records (their number is in the header of the
file) and has the field rst: while rst = 1 (one cycle of the array clock)
the reset is held and the outputs are not compared.

Codes.  tk_op: 0 NOP, 1 MAC, 2 DRN, 3 CLR, 4 LOAD, 5 CONST.  tk_x for CLR:
0 all, 1 sums, 2 marks.  rt_kind: 0 data, 1 exponent, 2 STORE.

--wrong gives the fixed records of each tile set to tiles with one wrong
behaviour each and prints how many records tell them from the right tile.
"""
import argparse
import os
import random

from ttb_vec import Vec, Pe, hsplit, OP_NOP, OP_MAC, OP_DRN, OP_CLR
from ttb_vec3 import Lane

T_NOP, T_MAC, T_DRN, T_CLR, T_LOAD, T_CONST = range(6)
CLR_ALL, CLR_SUMS, CLR_MARKS = range(3)
SA_LF = 3


def log2(n):
    return (n - 1).bit_length()


class Tile:
    """ttb_tile, one edge of the fast clock at a time."""

    def __init__(self, C, FR, MACC, NMEM, AW, NEXP, W, tile_id, mut=None):
        self.C, self.FR, self.MACC, self.NMEM, self.AW, self.NEXP, self.W = C, FR, MACC, NMEM, AW, NEXP, W
        self.id = tile_id
        self.mut = mut                              # a wrong tile, to see that the vectors catch it
        self.step = FR // MACC
        self.NL = 1 if FR == 1 else 2
        self.R = None                               # the token register
        self.pe = [[Pe(W) for _ in range(C)] for _ in range(C)]
        self.f1 = self.f2 = self.f3 = None          # feed
        self.rowexp = [1] * C                       # the row exponents of the last row inputs
        self.dl = [(OP_NOP, 0, 0)] * C              # dl[k]: {op, tok_sh, G} of the token k tokens before (k = 1..C-1)
        self.cd = [[0] * j for j in range(C)]       # cd[j][k-1]: the frame of the column j of the token k tokens before
        self.d1 = self.d2 = None                    # drain
        self.tk = None                              # the column that the buffer takes next
        self.buf = [[0] * C for _ in range(C)]      # buf[column][row]
        self.bv = [0] * C                           # the columns of the buffer that hold a sum
        self.cpv = 0                                # the copies hold the values of a first DRN
        self.cp = dict(rowexp=[1] * C, g=0, colv=[0] * C)
        self.sw = None                              # the address that the sweep of CLR (all) writes next
        self.u1 = self.u2 = None                    # the unit box
        self.ux = (0, 0, 0)
        self.rt1 = None                             # a word on its way to the lane entry
        self.exp = [[1] * C for _ in range(NEXP)]
        self.mem = [dict() for _ in range(NMEM)]
        self.q = [[0] * MACC for _ in range(NMEM)]
        self.ev = {}                                # edge number -> actions on the memory
        self.t = 0
        self.sticky = 0
        self.err_up = 0
        self.stat_up = 0
        self.lane = Lane(C, FR)
        self.advanced = False                       # the last array edge moved the tile (for checks)

    def reset(self):
        """the reset: the valid marks, the states and the sticky bits; the data stay"""
        C = self.C
        self.R = self.f1 = self.f2 = self.f3 = self.d1 = self.d2 = self.u1 = self.u2 = self.rt1 = None
        for row in self.pe:
            for p in row:
                p.p1 = p.p2 = None                  # the ops on their way; the sums stay
        self.ux = (0, 0, 0)
        self.bv, self.cpv = [0] * C, 0
        if self.mut != 'rst_keeps_take':
            self.tk = None
        if self.mut != 'rst_keeps_dl':              # the ops on their way to the columns; tok_sh, G and the frames stay
            self.dl = [(OP_NOP, sh, g) for _, sh, g in self.dl]
        self.ev = {}
        self.sw = None
        self.sticky = self.err_up = self.stat_up = 0
        ent = self.lane.ent
        self.lane = Lane(C, self.FR)
        if self.mut == 'reset_keeps_entry':
            self.lane.ent = ent

    # ---- outputs seen in the cycle before the next edge
    def out(self):
        dn_o, up_o, _ = self.lane.out()
        return dict(bus=self.R, dn_o=dn_o, up_o=up_o, ux=self.ux, err=self.err_up, stat=self.stat_up)

    def _rts(self, R):
        """the reads of the return path that this tile starts: (lane, read)"""
        return [(l, rt) for l, rt in enumerate(R.get('rt') or ()) if rt and rt.get('v', 1) and rt['tile'] == self.id]

    def _requests(self, R):
        """the memory accesses that the token starts: (macro, slot, write, addr, data)"""
        rq = []
        if R.get('fd'):
            m, sl, a, _ = R['fd']
            rq.append((m, sl, 0, a, 0))
        for _, rt in self._rts(R):
            if not rt['exp']:
                rq.append((rt['m'], rt['s'], 0, rt['a'], 0))
        if R['op'] == T_LOAD and R['tile'] == self.id:
            m, sl, a = R['acc']
            rq.append((m, sl, 1, a, sum((R['col'][r] & 0xFFFF) << (16 * r) for r in range(self.C))))
        return rq

    def _bad(self, R):
        if R['op'] > T_CONST:
            return 1
        if R['op'] == T_CLR and R['x'] == 3 and self.mut != 'x3_is_marks':
            return 1
        if self.mut == 'unused_fields':             # wrong: fields that are not used are checked, too
            fj = R.get('fd') or R.get('fdj')
            if (fj and (fj[0] >= self.NMEM or fj[1] >= self.MACC or fj[3] >= self.NEXP)) or R['exp'][1] >= self.NEXP:
                return 1
            if R['acc'][0] >= self.NMEM or R['acc'][1] >= self.MACC:
                return 1
            if any(rt and (rt['a'] >= self.NEXP if rt['exp'] else rt['m'] >= self.NMEM or rt['s'] >= self.MACC)
                   for rt in R.get('rt') or ()):
                return 1
        if self.mut == 'table_read_slot' and any(rt['exp'] and (rt['m'] >= self.NMEM or rt['s'] >= self.MACC)
                                                  for _, rt in self._rts(R)):
            return 1
        if self.mut == 'en_without_ev' and R['op'] == T_LOAD and R['tile'] == self.id and R['exp'][1] >= self.NEXP:
            return 1
        rq = self._requests(R)
        seen = set()
        for m, sl, _, a, _ in rq:
            if m >= self.NMEM or sl >= self.MACC or (m, sl) in seen:
                return 1
            seen.add((m, sl))
        if R.get('fd') and R['fd'][3] >= self.NEXP:
            return 1
        for _, rt in self._rts(R):
            if rt['exp']:
                a = rt['a'] & ((1 << log2(self.NEXP)) - 1) if self.mut == 'rt_low_bits' else rt['a']
                if a >= self.NEXP:
                    return 1
        if R['op'] == T_LOAD and R['tile'] == self.id and R['exp'][0] and R['exp'][1] >= self.NEXP:
            return 1
        return 0

    def _sample(self, m, sl, we, a, data):
        if we:
            self.mem[m][a] = data
        else:
            val = self.mem[m].get(a, 0)
            if self.MACC == 1:
                self.q[m][0] = val
            else:
                self.ev.setdefault(self.t + self.step, []).append(lambda: self.q[m].__setitem__(sl, val))

    def edge(self, beat, up_bus, dn_i, up_i, err_i=0, stat_i=0):
        C, FR, R = self.C, self.FR, self.R
        load = [None] * self.NL
        later = []
        # the accesses of the token in R start at the edge TTB_FR - 1 (TTB_FR for SA_MACC = 1)
        if R is not None and not self._bad(R) and beat == (FR - 1 if self.MACC == 1 else FR - 2):
            for m, sl, we, a, data in self._requests(R):
                if sl == 0:
                    later.append((m, sl, we, a, data))
                else:
                    self.ev.setdefault(self.t + sl * self.step, []).append(
                        lambda m=m, sl=sl, we=we, a=a, data=data: self._sample(m, sl, we, a, data))
        if R is not None and self.sw is not None and self.sw < (1 << self.AW) and beat == (FR - 1 if self.MACC == 1 else FR - 2):
            for m in range(self.NMEM):               # the sweep: one word of every macro, on the edge of the slot 0
                later.append((m, 0, 1, self.sw, 0))
        _, _, lane_err = self.lane.out()
        if self.mut == 'lane_err_last_beat' and beat != FR - 1:
            lane_err = 0
        if beat == FR - 1:                           # an edge of the array clock
            for lane, kind, src in self.rt1 or ():   # not stalled by bubbles
                load[lane] = (kind, src[1] if src[0] == 'w' else self.q[src[1]][src[2]])
            self.rt1 = None
            self.err_up = self.sticky | err_i
            self.stat_up = stat_i
            if lane_err:
                self.sticky = 1
            self.advanced = R is not None
            if R is not None:
                self._advance(R)
            elif self.mut == 'dl_moves_in_bubble':   # wrong: the delay stages count cycles, not tokens
                self.dl = [self.dl[0], (OP_NOP, 0, 0)] + self.dl[1:C - 1]
                self.cd = [([0] + c[:-1]) if c else c for c in self.cd]
            self.R = up_bus
        elif lane_err:
            self.sticky = 1
        self.lane.edge(beat, load, dn_i, up_i)
        for a in later:
            self._sample(*a)
        for f in self.ev.pop(self.t, ()):            # slots 1.. are taken in, slot registers are loaded
            f()
        self.t += 1

    def _advance(self, R):
        C = self.C
        op = R['op']
        bad = self._bad(R)
        if bad:
            self.sticky = 1
            if not (self.mut == 'bad_runs' and op in (T_MAC, T_DRN, T_CLR)):
                op = T_NOP
        # ---- the sweep of CLR (all): one word of the table with every token
        if self.sw is not None and not (self.mut == 'sweep_waits_bad' and bad) \
                and not (self.mut == 'sweep_stops_clr' and op == T_CLR and R['x'] != CLR_ALL):
            if self.sw < self.NEXP and self.mut != 'sweep_no_table':
                self.exp[self.sw] = [1] * C
            self.sw += 1
            if self.sw >= max(1 << self.AW, self.NEXP) - (1 if self.mut == 'sweep_short' else 0):
                self.sw = None
        # ---- the column that the buffer takes on this edge: the DRN of two tokens before starts from the column 0
        tk = self.tk
        if self.d2 is not None and not (self.mut == 'drn_no_restart' and tk is not None):
            tk = 0
        if self.d2 is not None and not self.d2['first'] and self.mut == 'cexp0_no_take':
            tk = self.tk
        pause = self.mut == 'take_waits_bad' and bad         # wrong: a refused token stops the buffer for a token
        if pause:
            self.tk, tk = tk, None
        # ---- the unit box: the value of the slot of two cycles before
        if self.u2 is not None and self.u2[0]:
            j, r = divmod(self.u2[1], C)
            val, bv, cp, cpv = self.buf[j][r], self.bv[j], self.cp, self.cpv
            if self.mut == 'u2_new_column' and tk is not None and (j == tk or self.d2 is not None):
                if j == tk:
                    val, bv = self.pe[r][j].acc, 1
                if self.d2 is not None and self.d2['first']:
                    cp, cpv = self.d2, 1
            if self.mut == 'no_valid':
                bv = cpv = 1
            if self.mut == 'no_copy_valid':
                cpv = 1
            e = (cp['rowexp'][r] + cp['colv'][j] - cp['g'] - 25) & 0x3FFFF
            self.ux = (1, val if bv else 0, e if bv and cpv else 0)
        else:
            self.ux = (0, 0, 0)
        # ---- PE: the column 0 works on this token, the column j on the token of j tokens before
        peop = op if op in (T_MAC, T_DRN) else OP_NOP
        kill = op == T_CLR and R['x'] in (CLR_ALL, CLR_SUMS)
        mut = self.mut
        x0 = self.f3 if self.f3 is not None else [(0, 0, 0)] * C     # x_v = 0: the row inputs are 0
        if tk is not None:
            src = tk
            if mut == 'take_next_column':
                src = min(tk + 1, C - 1)
            if mut == 'take_column0':
                src = 0
            for r in range(C):
                self.buf[tk][r] = self.pe[r][src].acc
            self.bv[tk] = 1
            if mut == 'take_all_at_once' and tk == 0:
                for j in range(1, C):
                    for r in range(C):
                        self.buf[j][r] = self.pe[r][j].acc
                    self.bv[j] = 1
                tk = C - 1
        for r in range(C):
            xo = [p.xo or (0, 0, 0) for p in self.pe[r]]            # the values of this cycle
            for j in range(C):
                if j == 0 or mut == 'op_no_delay':
                    opj, shj, gj = peop, R['sh'], R['g']
                else:
                    opj, shj, gj = self.dl[j]
                if j and mut == 'shg_no_delay':
                    shj, gj = R['sh'], R['g']
                if kill:
                    opj = OP_CLR
                w = R['col'][j] if j == 0 or mut == 'col_no_delay' else self.cd[j][j - 1]
                x = x0[r] if j == 0 or mut == 'row_no_delay' else xo[j - 1]
                self.pe[r][j].step(opj, x[0], x[1], x[2], w >> 18, (w >> 6) & 0xFFF, w & 63, shj, gj)
        dop = peop
        if mut == 'bad_runs_later' and bad and R['op'] in (T_MAC, T_DRN):
            dop = R['op']                           # wrong: a refused MAC or DRN still goes to the later columns
        if not (mut == 'dl_waits_bad' and bad):
            self.dl = [self.dl[0], (dop, R['sh'], R['g'])] + self.dl[1:C - 1]
            self.cd = [([R['col'][j]] + c[:-1]) if c else c for j, c in enumerate(self.cd)]
        if kill and mut != 'clr_keeps_dl':          # the ops on their way to the columns are dropped
            self.dl = [(OP_NOP, sh, g) for _, sh, g in self.dl]
        if tk is not None:
            self.tk = tk + 1 if tk < C - 1 else None
        # ---- drain: the copies of the row exponents, G and the column values
        if self.d2 is not None and (self.d2['first'] or mut == 'cexp0_copies'):
            self.cpv = 1
            self.cp = dict(rowexp=list(self.rowexp) if mut == 'copy_at_d2' else self.d2['rowexp'],
                           g=self.d2['g'], colv=self.d2['colv'])
        self.d2 = self.d1
        self.d1 = None
        if op == T_DRN:
            sx = lambda v: v - (1 << 19) if v >> 18 else v
            self.d1 = dict(first=R['cexp'], g=R['g'], colv=[sx(v) for v in R['col']], rowexp=list(self.rowexp))
        self.u2 = self.u1
        self.u1 = R.get('u') if not bad or self.mut == 'bad_frame' else None
        # ---- feed
        self.f3 = None
        if self.f2 is not None:
            word, ew = self.f2
            self.f3 = []
            for r in range(C):
                sg, sig, e = hsplit((word >> (16 * r)) & 0xFFFF)
                self.f3.append((sg, sig, max(ew[r] - e, 0)))
            self.rowexp = list(ew)
        self.f2 = None
        if self.f1 is not None:                      # the word that the memory gave for the read of the token before
            m, sl, ew = self.f1
            self.f2 = (self.q[m][sl], ew)
        self.f1 = None
        late_f1 = None
        if not bad and R.get('fd'):
            m, sl, a, n = R['fd']
            self.f1 = (m, sl, list(self.exp[n]))
            late_f1 = n
        # ---- the read of the return path
        for lane, rt in self._rts(R):
            if not bad:
                if rt['exp']:
                    src = ('w', sum(self.exp[rt['a'] % self.NEXP][r] << (16 * r) for r in range(C)))
                else:
                    src = ('q', rt['m'], rt['s'])
                self.rt1 = (self.rt1 or []) + [(lane, rt['kind'], src)]
        # ---- LOAD: the exponent table (the memory write started above)
        if op == T_LOAD and R['tile'] == self.id and R['exp'][0]:
            _, n, clr = R['exp']
            for r in range(C):
                e = hsplit(R['col'][r] & 0xFFFF)[2]
                self.exp[n][r] = max(1 if clr else self.exp[n][r], e)
            if self.mut == 'f1_after_load' and late_f1 == n:
                self.f1 = self.f1[:2] + (list(self.exp[n]),)
        # ---- CLR
        if op == T_CLR:
            self.sticky = 0
            if R['x'] in (CLR_ALL, CLR_SUMS):
                keep = self.f3 if self.mut == 'clr_keeps_f3' else None
                self.f1 = self.f2 = self.f3 = self.d1 = self.d2 = self.u1 = self.u2 = None
                self.f3 = keep
                if self.mut == 'clr_kills_read':
                    self.rt1 = None
                self.ux = (0, 0, 0)
                if self.mut != 'no_valid':
                    self.bv, self.cpv = [0] * C, 0
                    self.rowexp = [1] * C
                    if self.mut != 'kill_keeps_take':
                        self.tk = None
            if R['x'] == CLR_ALL:
                if self.mut == 'sweep_all_ends' and self.sw is not None:
                    self.sw = None
                else:
                    self.clr_all()

    def clr_all(self):
        """CLR (all) starts the sweep; it is over after max(2^SA_MEM_AW, SA_NEXP) tokens"""
        self.sw = 0


class Array:
    """ttb_array: SA_NT tiles; the lane of the lowest tile turns back up."""

    def __init__(self, C, NT, FR, MACC, NMEM, AW, NEXP, W):
        self.NT = NT
        self.tiles = [Tile(C, FR, MACC, NMEM, AW, NEXP, W, g) for g in range(NT)]

    def out(self):
        o = [t.out() for t in self.tiles]
        return dict(up_o=o[0]['up_o'], err=o[0]['err'], stat=o[0]['stat'], ux=[x['ux'] for x in o], bus=o[-1]['bus'])

    def edge(self, beat, top_bus):
        o = [t.out() for t in self.tiles]
        for g, t in enumerate(self.tiles):
            last = g == self.NT - 1
            t.edge(beat, top_bus if g == 0 else o[g - 1]['bus'], o[g - 1]['dn_o'] if g else None,
                   o[g]['dn_o'] if last else o[g + 1]['up_o'], 0 if last else o[g + 1]['err'], 0 if last else o[g + 1]['stat'])


# ------------------------------------------------------------ plans

def blank(C, NL):
    return dict(op=T_NOP, g=0, sh=0, cexp=0, tile=0, x=0, acc=(0, 0, 0), exp=(0, 0, 0), col=[0] * C,
                fd=None, u=None, rt=[None] * NL)


class Plan:
    """A random plan of the shape of linear layers: LOAD words into a plane,
    MAC with feed reads SA_LF tokens before, one DRN, unit slots, reads of
    the return path.  The MAC tokens of a group may follow the DRN of the
    group before at once; the slot of a value of the column j is j + 1
    tokens after the DRN or later; a DRN comes after the last slot of the
    group before.  It keeps what the tiles should give (groups, reads)."""

    def __init__(self, rng, C, NT, FR, MACC, NMEM, AW, NEXP, ngroups):
        self.C, self.NT, self.MACC, self.NMEM = C, NT, MACC, NMEM
        self.NL = NL = 1 if FR == 1 else 2
        self.rng = rng
        self.tok = {}
        self.used = set()
        self.groups = []
        self.reads = [[] for _ in range(NL)]        # per lane, in the order of the tokens: (token, tile, kind, word or None)
        nclr = (1 << AW) + 2 * NT + 2
        self.at(0).update(op=T_CLR, x=CLR_ALL)
        k = 1 + nclr
        per = (1 << AW) // 16
        planes = [dict(m=i % NMEM, base=16 * ((i // NMEM) % per), n=i % NEXP, d=0, data=None, ready=0)
                  for i in range(min(NEXP, NMEM * per, 6))]
        last_ud = 0
        for gi in range(ngroups):
            pl = rng.choice(planes)
            if pl['data'] is None or rng.random() < 0.3:
                d = pl['d'] = rng.randint(3, 12)
                pl['data'] = [[None] * d for _ in range(NT)]
                for g in range(NT):
                    for idx in range(d):
                        while True:
                            sl = self.slot(k, pl['m'])
                            if sl is not None and self.at(k)['op'] == T_NOP:
                                break
                            k += 1
                        words = [self.rnd_h(rng) for _ in range(C)]
                        self.at(k).update(op=T_LOAD, tile=g, acc=(pl['m'], sl, pl['base'] + idx),
                                          exp=(1, pl['n'], int(idx == 0)), col=words)
                        pl['data'][g][idx] = words
                        k += 1 + (rng.randint(1, 3) if rng.random() < 0.1 else 0)
                pl['ready'] = k
            d = pl['d']
            k0 = max(k, pl['ready'] + SA_LF)
            while True:
                sls = [self.slot(k0 + i - SA_LF, pl['m'], peek=True) for i in range(d)]
                if None not in sls and all(self.at(k0 + i)['op'] == T_NOP for i in range(d)):
                    break
                k0 += 1
            G = rng.randint(24, 40)
            sh = rng.choice((0, 0, 12))
            ws = []
            for i in range(d):
                sl = self.slot(k0 + i - SA_LF, pl['m'])
                self.at(k0 + i - SA_LF)['fd'] = (pl['m'], sl, pl['base'] + i, pl['n'])
                w = [(rng.getrandbits(1), rng.getrandbits(12), rng.randint(0, 20) if rng.random() < 0.9 else rng.randint(0, 63))
                     for _ in range(C)]
                ws.append(w)
                self.at(k0 + i).update(op=T_MAC, g=G, sh=sh, col=[a << 18 | b << 6 | c for a, b, c in w])
            drn0 = max(k0 + d, last_ud + 1) + rng.choice((0, 0, 1, 2))
            colv = [rng.randint(-300, 300) for _ in range(C)]
            self.at(drn0).update(op=T_DRN, g=G, cexp=1, col=[v & 0x7FFFF for v in colv])
            u = drn0 + 1 + rng.choice((0, 0, 1, 3))
            iv = rng.choice((1, 1, 2))
            if rng.random() < 0.4:                  # a few values only: the next group comes close behind
                idxs = sorted(rng.sample(range(C * C), rng.randint(1, min(C * C, d + 1))))
            else:
                idxs = list(range(C * C))
            slots = []
            for idx in idxs:
                u = max(u, drn0 + idx // C + 1)     # the column j is in the buffer j + 1 tokens after the DRN
                self.at(u)['u'] = (1, idx)
                slots.append(u)
                u += iv
            last_ud = slots[-1]
            self.groups.append(dict(data=[[list(w) for w in pl['data'][g]] for g in range(NT)], ws=ws, G=G, sh=sh,
                                    colv=colv, idxs=idxs, slots=slots))
            # reads of the return path while the planes do not change
            for kk in range(k0, drn0 + 1):
                for l in range(NL):
                    if rng.random() < 0.25:
                        ready = [p for p in planes if p['data'] is not None]
                        p2 = rng.choice(ready)
                        g = rng.randrange(NT)
                        if l == 0 and NL == 2:
                            kind = 0
                        else:
                            kind = rng.choice((0, 1, 2) if NL == 1 else (1, 2))
                        if kind == 1:
                            word = 0
                            for r in range(C):
                                e = max(hsplit(wd[r])[2] for wd in p2['data'][g])
                                word |= e << (16 * r)
                            self.at(kk)['rt'][l] = dict(tile=g, kind=1, exp=1, m=0, s=0, a=p2['n'])
                        else:
                            sl = self.slot(kk, p2['m'])
                            if sl is None:
                                continue
                            idx = rng.randrange(16)             # past the loaded words the memory holds 0 or older words
                            if idx >= p2['d']:
                                self.at(kk)['rt'][l] = dict(tile=g, kind=kind, exp=0, m=p2['m'], s=sl, a=p2['base'] + idx)
                                self.reads[l].append((kk, g, kind, None))
                                continue
                            word = sum(p2['data'][g][idx][r] << (16 * r) for r in range(C))
                            self.at(kk)['rt'][l] = dict(tile=g, kind=kind, exp=0, m=p2['m'], s=sl, a=p2['base'] + idx)
                        self.reads[l].append((kk, g, kind, word))
            k = drn0 + 1
            if rng.random() < 0.15:                 # a CLR (marks) now and then
                while self.at(k)['op'] != T_NOP:
                    k += 1
                self.at(k).update(op=T_CLR, x=CLR_MARKS)
                k += 1
        self.n = max(max(self.tok), last_ud) + 2 * NT + 12

    @staticmethod
    def rnd_h(rng):
        k = rng.random()
        if k < 0.05:
            return rng.choice((0, 0x8000, 1, 0x3FF, 0x400, 0x7BFF, 0x7C00, 0xFC00, 0x7E00, 0xFBFF))
        if k < 0.75:                                # exponents close to each other
            return rng.getrandbits(1) << 15 | rng.randint(10, 20) << 10 | rng.getrandbits(10)
        return rng.getrandbits(16)

    def at(self, k):
        if k not in self.tok:
            self.tok[k] = blank(self.C, self.NL)
        return self.tok[k]

    def slot(self, k, m, peek=False):
        free = [sl for sl in range(self.MACC) if (k, m, sl) not in self.used]
        if not free:
            return None
        if peek:
            return free[0]
        sl = self.rng.choice(free)
        self.used.add((k, m, sl))
        return sl

    def stream(self, rng, p):
        """the tokens in order, with bubbles (None) of probability p before each"""
        for k in range(self.n):
            while rng.random() < p:
                yield None
            if p and rng.random() < 0.01:
                for _ in range(rng.randrange(30)):
                    yield None
            yield self.tok.get(k) or blank(self.C, self.NL)


def free_run(rng, C, NT, FR, MACC, NMEM, AW, NEXP, n):
    """Tokens in any order (they do not keep the rules of a plan): MAC with any G and tok_sh, with and without a feed
    read SA_LF tokens before, DRN at any distance with cexp = 1 and 0, CLR (sums, marks), slots of any value at any
    time, reads of the return path.  Starts with CLR (all), its sweep and a few planes; yields tokens and bubbles."""
    NL = 1 if FR == 1 else 2
    tok = [blank(C, NL) for _ in range((1 << AW) + 2 * NT + 3)]
    tok[0].update(op=T_CLR, x=CLR_ALL)
    planes = [(i % NMEM, 8 * i, i % NEXP) for i in range(min(NEXP, 2 * NMEM, 4))]
    for m, base, ne in planes:
        for g in range(NT):
            for idx in range(8):
                b = blank(C, NL)
                b.update(op=T_LOAD, tile=g, acc=(m, 0, base + idx), exp=(1, ne, int(idx == 0)),
                         col=[Plan.rnd_h(rng) for _ in range(C)])
                tok.append(b)
    tok += [blank(C, NL) for _ in range(2)]
    feeds = {}
    k0 = len(tok)
    for k in range(k0, k0 + n):
        b = blank(C, NL)
        x = rng.random()
        if x < 0.5:
            b.update(op=T_MAC, g=rng.randint(20, 44) if rng.random() < 0.9 else rng.randint(0, 63),
                     sh=rng.choice((0, 0, 12, rng.randint(0, 15))),
                     col=[rng.getrandbits(1) << 18 | rng.getrandbits(12) << 6 | (rng.randint(0, 20) if rng.random() < 0.9
                                                                                 else rng.randint(0, 63)) for _ in range(C)])
        elif x < 0.64:
            b.update(op=T_DRN, g=rng.randint(20, 44), cexp=int(rng.random() < 0.8),
                     col=[rng.randint(-300, 300) & 0x7FFFF for _ in range(C)])
        elif x < 0.66:
            b.update(op=T_CLR, x=CLR_SUMS)
        elif x < 0.68:
            b.update(op=T_CLR, x=CLR_MARKS)
        used = set()
        if rng.random() < 0.6:                      # a feed read; the token SA_LF tokens later may be a MAC or not
            m, base, ne = rng.choice(planes)
            sl = rng.randrange(MACC)
            b['fd'] = (m, sl, base + rng.randrange(8), ne)
            used.add((m, sl))
        if rng.random() < 0.5:
            b['u'] = (int(rng.random() < 0.9), rng.randrange(C * C))
        for l in range(NL):
            if rng.random() < 0.1:
                m, base, ne = rng.choice(planes)
                g = rng.randrange(NT)
                if l == NL - 1 and rng.random() < 0.5:
                    b['rt'][l] = dict(tile=g, kind=1, exp=1, m=0, s=0, a=ne)
                else:
                    sl = rng.randrange(MACC)
                    if (m, sl) in used:
                        continue
                    used.add((m, sl))
                    b['rt'][l] = dict(tile=g, kind=0 if l == 0 and NL == 2 else rng.choice((0, 2) if NL == 1 else (2,)),
                                      exp=0, m=m, s=sl, a=base + rng.randrange(8))
        tok.append(b)
    tok += [blank(C, NL) for _ in range(2 * NT + 12)]
    p = rng.choice((0.0, 0.2, 0.5))
    for b in tok:
        while rng.random() < p:
            yield None
        yield b


# ------------------------------------------------------------ vector files

def bus_fields(pre, C, AW, EW, NL):
    f = [("v", 1), ("op", 3), ("g", 6), ("sh", 4), ("cexp", 1), ("tile", 8), ("x", 2), ("m", 2), ("s", 2), ("a", AW),
         ("ev", 1), ("en", EW), ("eclr", 1), ("col", C * 19), ("fd_v", 1), ("fd_m", 2), ("fd_s", 2), ("fd_a", AW),
         ("fd_n", EW), ("u_v", 1), ("u_ud", 1), ("u_idx", 2 * log2(C))]
    for l in range(NL):
        f += [("rt%d_%s" % (l, n), w) for n, w in (("v", 1), ("tile", 8), ("kind", 2), ("exp", 1), ("m", 2), ("s", 2), ("a", AW))]
    return [(pre + n, w) for n, w in f]


def bus_vals(b, C, NL):
    if b is None:
        return [0] * (22 + 7 * NL)
    fd = b['fd'] or b.get('fdj') or (0, 0, 0, 0)
    u = b['u'] or b.get('uj') or (0, 0)
    v = [1, b['op'], b['g'], b['sh'], b['cexp'], b['tile'], b['x'], b['acc'][0], b['acc'][1], b['acc'][2],
         b['exp'][0], b['exp'][1], b['exp'][2], sum(c << (19 * j) for j, c in enumerate(b['col'])),
         int(b['fd'] is not None), fd[0], fd[1], fd[2], fd[3], int(b['u'] is not None), u[0], u[1]]
    for l in range(NL):
        rt = b['rt'][l]
        v += [0] * 7 if rt is None else [rt.get('v', 1), rt['tile'], rt['kind'], rt['exp'], rt['m'], rt['s'], rt['a']]
    return v


def bus_tok(d, pre, C, NL):
    """the token of the fields of a record (the reverse of bus_vals)"""
    g = lambda n: d[pre + n]
    if not g('v'):
        return None
    b = blank(C, NL)
    b.update(op=g('op'), g=g('g'), sh=g('sh'), cexp=g('cexp'), tile=g('tile'), x=g('x'), acc=(g('m'), g('s'), g('a')),
             exp=(g('ev'), g('en'), g('eclr')), col=[(g('col') >> (19 * j)) & 0x7FFFF for j in range(C)])
    fd = (g('fd_m'), g('fd_s'), g('fd_a'), g('fd_n'))
    if g('fd_v'):
        b['fd'] = fd
    elif any(fd):
        b['fdj'] = fd
    u = (g('u_ud'), g('u_idx'))
    if g('u_v'):
        b['u'] = u
    elif any(u):
        b['uj'] = u
    for l in range(NL):
        rt = dict((n, g('rt%d_%s' % (l, n))) for n in ('v', 'tile', 'kind', 'exp', 'm', 's', 'a'))
        if any(rt.values()):
            b['rt'][l] = rt
    return b


def word_fields(pre, C):
    return [(pre + "_v", 1), (pre + "_kind", 2), (pre + "_data", C * 16)]


def word_vals(w):
    return [0, 0, 0] if w is None else [1, w[0], w[1]]


def tile_fields(C, W, AW, EW, NL):
    f = [("rst", 1), ("beat", 2)] + bus_fields("i_", C, AW, EW, NL) + word_fields("dn_i", C) + word_fields("up_i", C)
    f += [("err_i", 1), ("stat_i", 4)] + bus_fields("o_", C, AW, EW, NL) + word_fields("dn_o", C) + word_fields("up_o", C)
    return f + [("ux_v", 1), ("ux_s", W), ("ux_e", 18), ("err_o", 1), ("stat_o", 4)]


def tile_record(v, t, C, NL, beat, b, dn_i, up_i, err_i, stat_i):
    """one record: the inputs of this cycle of the fast clock and the outputs seen in it; then the edge"""
    o = t.out()
    v.add(*([0, beat] + bus_vals(b, C, NL) + word_vals(dn_i) + word_vals(up_i) + [err_i, stat_i]
            + bus_vals(o['bus'], C, NL) + word_vals(o['dn_o']) + word_vals(o['up_o'])
            + list(o['ux']) + [o['err'], o['stat']]))
    t.edge(beat, b, dn_i, up_i, err_i, stat_i)


def tile_reset(v, t, FR):
    """the reset is held for one cycle of the array clock; the outputs of these records are not compared"""
    t.reset()
    for beat in range(FR):
        v.add(*([1, beat] + [0] * (len(v.fields) - 2)))


def directed(C, FR, MACC, NMEM, AW, NEXP, tid):
    """The fixed records at the head of a tile set.  Returns a list: a token,
    None (a bubble) or 'rst'.  A token may carry '_hit' (lanes: put a word
    into dn_i on the beat where the entry word of that lane leaves), '_dn'
    and '_up' ({beat: word})."""
    NL = 1 if FR == 1 else 2
    EW = log2(NEXP)
    N = max(1 << AW, NEXP)
    LAST = (1 << AW) - 1
    rng = random.Random(4711)
    tok, pre, used = {}, {}, set()
    k = [0]

    def at(i):
        if i not in tok:
            tok[i] = blank(C, NL)
        return tok[i]

    def sl(i, m, want=None):
        free = [x for x in range(MACC) if (i, m, x) not in used]
        x = want if want is not None else free[0]
        assert x in free, (i, m, want)
        used.add((i, m, x))
        return x

    def put(**kw):
        at(k[0]).update(kw)
        k[0] += 1
        return k[0] - 1

    def nops(n=1):
        for _ in range(n):
            at(k[0])
            k[0] += 1

    def bub(n=1, i=None):
        pre.setdefault(k[0] if i is None else i, []).extend([None] * n)

    def words(lo, hi):
        return [rng.getrandbits(1) << 15 | rng.randint(lo, hi) << 10 | rng.getrandbits(10) for _ in range(C)]

    def load(m, a, w, n=None, eclr=0, i=None, tile=tid):
        i = k[0] if i is None else i
        at(i).update(op=T_LOAD, tile=tile, acc=(m, sl(i, m) if tile == tid else 0, a),
                     exp=(int(n is not None), n or 0, eclr), col=list(w))
        if i == k[0]:
            k[0] += 1
        return i

    def rd(i, m, a, lane=None, kind=None, want=None):
        """a read of the return path from the memory"""
        lane = (0 if at(i)['rt'][0] is None else NL - 1) if lane is None else lane
        assert at(i)['rt'][lane] is None
        kind = (0 if lane == 0 else 2) if kind is None else kind
        at(i)['rt'][lane] = dict(tile=tid, kind=kind, exp=0, m=m, s=sl(i, m, want), a=a)

    def rde(i, n, lane=None):
        """a read of the return path from the table of the largest exponents"""
        lane = NL - 1 if lane is None else lane
        assert at(i)['rt'][lane] is None
        at(i)['rt'][lane] = dict(tile=tid, kind=1, exp=1, m=0, s=0, a=n)

    def feed(i, pl, idx):
        assert at(i)['fd'] is None
        at(i)['fd'] = (pl['m'], sl(i, pl['m']), pl['base'] + idx, pl['n'])

    def plane(pl, lo, hi, eclr=1):
        for idx in range(pl['d']):
            load(pl['m'], pl['base'] + idx, words(lo, hi), pl['n'], int(eclr and idx == 0))

    def mac(i, G, sh):
        assert at(i)['op'] == T_NOP
        at(i).update(op=T_MAC, g=G, sh=sh,
                     col=[rng.getrandbits(1) << 18 | rng.randint(1, 4095) << 6 | rng.randint(0, 12) for _ in range(C)])

    def group(pl, G=30, sh=0, d=None):
        """feed reads and the MAC tokens SA_LF tokens after them; returns the first token after"""
        d = pl['d'] if d is None else d
        k0 = k[0]
        for i in range(d):
            feed(k0 + i, pl, i)
            mac(k0 + SA_LF + i, G, sh)
        k[0] = k0 + SA_LF + d
        return k[0]

    def colvs():
        return [rng.randint(-300, 300) for _ in range(C)]

    def drn(i, cexp=1, G=30):
        """a DRN token; it carries column values whatever cexp is"""
        assert at(i)['op'] == T_NOP
        at(i).update(op=T_DRN, g=G, cexp=int(cexp), col=[v & 0x7FFFF for v in colvs()])
        k[0] = max(k[0], i + 1)
        return i

    def frame(i, idx):
        assert at(i)['u'] is None, i
        at(i)['u'] = (1, idx)
        k[0] = max(k[0], i + 1)

    def frames(i0, idxs=None):
        """slots in the tokens from i0 on, whatever the buffer holds then"""
        idxs = range(C * C) if idxs is None else idxs
        for n, idx in enumerate(idxs):
            frame(i0 + n, idx)

    def take(d, idxs=None, start=None):
        """slots for values of the DRN of the token d: the column j from the token d + j + 1 on"""
        i = d + 1 if start is None else start
        for idx in (range(C * C) if idxs is None else idxs):
            i = max(i, d + idx // C + 1)
            while at(i)['u'] is not None:
                i += 1
            frame(i, idx)
            i += 1

    def drain(G=30, some=None, cexp=1):
        d = drn(k[0], cexp, G)
        take(d, some)
        nops(3)
        return d

    def clr(x, **kw):
        return put(op=T_CLR, x=x, **kw)

    def sweep(done=0, bubbles=False):
        """the NOP tokens until the sweep of CLR (all) is over (done: tokens since the CLR)"""
        for n in range(done, N):
            if bubbles and n % 7 == 3:
                bub(1 + n % 3)
            if bubbles and n == N // 2:
                bub(11)
            nops()

    A = dict(m=0, base=8, n=1 % NEXP, d=3)
    B = dict(m=1, base=16, n=2 % NEXP, d=2)
    X = dict(m=NMEM - 1, base=24, n=3 % NEXP, d=1)        # a place for LOAD tokens of the tests

    def planes():
        plane(A, 13, 16)
        plane(B, 19, 22)

    def readall(i):
        """the last address and the address 0 of every macro, then every word of the table"""
        for m in range(NMEM):
            rd(i, m, LAST, lane=0, want=0)
            if NL == 2:
                rd(i + 1, m, 0, lane=1, want=MACC - 1)
            else:
                rd(i + 1, m, 0, lane=0, want=MACC - 1)
            i += 2
        for n in range(NEXP):
            rde(i + n, n)
        k[0] = max(k[0], i + NEXP)
        nops(3)

    def preload():
        for m in range(NMEM):
            load(m, LAST, words(17, 25), NEXP - 1, 1)
            load(m, 0, words(17, 25), 0, 1)

    # 1. CLR (all): exactly N tokens later every word is 0 and every table value is 1
    preload()
    clr(CLR_ALL)
    sweep()
    readall(k[0])
    preload()
    clr(CLR_ALL)
    sweep(bubbles=True)
    readall(k[0])
    preload()                                               # a refused token and CLR (sums, marks) in the sweep: it goes on
    c = clr(CLR_ALL)
    nops(5)
    put(op=6)
    nops(3)
    clr(CLR_SUMS)
    nops(2)
    put(op=T_CLR, x=3)
    nops(2)
    clr(CLR_MARKS)
    sweep(k[0] - c - 1)
    readall(k[0])
    preload()                                               # CLR (all) in the sweep: it starts again from the address 0
    clr(CLR_ALL)
    nops(5)
    clr(CLR_ALL)
    sweep()
    readall(k[0])
    planes()

    # 2. CLR (sums): the sums are 0, the memory and the table stay
    group(A)
    nops(C)
    clr(CLR_SUMS)
    drain()
    rd(k[0], A['m'], A['base'])
    rde(k[0] + 1, A['n'])
    rd(k[0] + 2, B['m'], B['base'] + 1)
    rde(k[0] + 3, B['n'])
    nops(5)
    group(A)
    drain()

    # 3. CLR (all, sums) while a feed read, a MAC, a DRN or a slot is on its way
    for x in (CLR_SUMS, CLR_ALL):
        # feed reads in F3, F2, F1 and one on the CLR token itself: the MAC tokens after get row inputs of 0;
        # reads after the CLR give row inputs again from the fourth token after it
        c = k[0] + 3
        for i in range(3):
            feed(c - 3 + i, A, i)
        feed(c, A, 0)
        k[0] = c
        clr(x)
        if x == CLR_SUMS:
            for i in range(2):
                feed(c + 1 + i, B, i)
        for i in range(5 if x == CLR_SUMS else 4):
            mac(k[0], 30, 0)
            k[0] += 1
        drain()
        if x == CLR_ALL:
            sweep(k[0] - c - 1)
            planes()
        # MAC tokens on their way to the later columns; a DRN right after the CLR gives 0 in every column
        group(A)
        c = clr(x)
        d = drn(k[0], 1, 29)
        take(d)
        nops(3)
        if x == CLR_ALL:
            sweep(k[0] - c - 1)
            planes()
        # a DRN on its way to the later columns and in D1, in D2, with the buffer at the column 1: no DRN after the
        # CLR, the slots of every column give 0; reads of the return path on their way and on the CLR token go on
        for off in ((1, 2, 3) if x == CLR_SUMS else (2, 3)):
            group(A)
            d = drn(k[0], 1, 28)
            rd(d, B['m'], B['base'], lane=0)
            if NL == 2:
                rde(d, A['n'])
            k[0] = d + off
            c = clr(x)
            rde(c, B['n'])
            frames(k[0])
            nops(3)
            if x == CLR_ALL:
                sweep(k[0] - c - 1)
                planes()
        # slots in U2 and U1, a value in ux, and a slot on the CLR token itself
        group(A)
        drain()
        u = k[0]
        frames(u, (0, 1, 2))
        frame(u + 3, 3)
        k[0] = u + 3
        c = clr(x)
        frames(k[0], (0, C * C - 1))
        nops(4)
        if x == CLR_ALL:
            sweep(k[0] - c - 1)
            planes()

    # 4. slots after CLR and before any DRN; the slot of a column one token early; a DRN with no feed read since the
    #    CLR; DRN with cexp = 0; CLR with x = 3
    group(B)
    drain(some=(0, C + 1))
    clr(CLR_SUMS)
    frames(k[0], (0, C * C - 1))
    d = drn(k[0], 1, 21)                                    # no feed read since the CLR: the row exponents are 1
    frame(d + 1, C)                                         # the column 1 one token early: it has no valid bit yet
    frame(d + 2, C + 1)
    frame(d + C - 1, (C - 1) * C)                           # the last column one token early
    frame(d + C, (C - 1) * C + 1)
    nops(4)
    group(A)                                                # the same with the values of a group in the buffer
    drain()
    group(B)
    d = drn(k[0], 1, 23)
    frame(d + 1, C + 2)                                     # the value of the group before, with the new copies
    frame(d + 2, C + 2)
    frame(d + C - 1, (C - 1) * C + 1)
    frame(d + C, (C - 1) * C + 1)
    nops(4)
    clr(CLR_SUMS)
    group(A)                                                # cexp = 0 after CLR: the sums come, E is 0
    d = drn(k[0], 0, 26)
    take(d, (0, 1, C, C + 1, 2 * C, C * C - 1))
    nops(3)
    group(B)
    drain(G=31)
    group(A)                                                # cexp = 0 after a DRN with cexp = 1: new sums, the copies stay
    d = drn(k[0], 0, 19)
    take(d, (0, 1, C, C * C - 1))
    nops(3)
    group(A)                                                # CLR with x = 3 is refused: nothing is cleared
    nops(1)
    put(op=T_CLR, x=3)
    drain()
    clr(CLR_MARKS)

    # 5. tokens that the tile must refuse: a number out of range, two requests of one slot
    def refuse(i, how):
        if how == 0:
            at(i).pop('fd', None)
            at(i)['fd'] = (NMEM, 0, 1, 0)
        elif how == 1 and MACC < 4:
            at(i)['fd'] = (0, MACC, 1, 0)
        else:
            m = at(i)['fd'][0] if at(i)['fd'] else (at(i)['acc'][0] if at(i)['op'] == T_LOAD else 0)
            s2 = at(i)['fd'][1] if at(i)['fd'] else (at(i)['acc'][1] if at(i)['op'] == T_LOAD else 0)
            lane = NL - 1
            at(i)['rt'][lane] = dict(tile=tid, kind=0 if NL == 1 else 2, exp=0, m=m, s=s2, a=5)
            if at(i)['fd'] is None and at(i)['op'] != T_LOAD:
                at(i)['fd'] = (m, s2, 6, 0)

    for how in (0, 1, 2):
        # MAC
        k0 = k[0]
        group(A)
        refuse(k0 + SA_LF + 1, how)
        drain()
        clr(CLR_MARKS)
        i = put(u=(1, how + 1))                             # a slot on a refused token does not start
        refuse(i, how)
        nops(5)
        clr(CLR_MARKS)
        # DRN with cexp = 1: the buffer keeps the values of the DRN before; then a good DRN takes the sums
        group(B)
        d = drn(k[0], 1, 25)
        refuse(d, how)
        take(d, (0, 1, C, C * C - 1))
        nops(3)
        drain(33)
        clr(CLR_MARKS)
        # DRN with cexp = 0
        group(A)
        d = drn(k[0], 0, 20)
        refuse(d, how)
        take(d, (0, C + 1, C * C - 1))
        nops(3)
        clr(CLR_MARKS)
        drain(27)
        # refused tokens while a MAC and a DRN are on their way to the later columns and while the buffer takes them
        group(A)
        i = put()
        refuse(i, how)
        d = drn(k[0], 1, 24)
        i = put()
        refuse(i, how)
        nops(1)
        i = put()
        refuse(i, how)
        take(d, start=k[0])
        nops(3)
        clr(CLR_MARKS)
        # CLR: marks, sums, all
        nops(2)
        c = clr(CLR_MARKS)
        refuse(c, how)
        nops(3)
        clr(CLR_MARKS)
        group(A)
        nops(1)
        c = clr(CLR_SUMS)
        refuse(c, how)
        drain()
        clr(CLR_MARKS)
        c = clr(CLR_ALL)
        refuse(c, how)
        nops(4)
        clr(CLR_MARKS)
        rd(k[0], A['m'], A['base'] + 1)
        rde(k[0] + 1, A['n'])
        nops(5)
        # LOAD with ev = 1
        i = load(B['m'], B['base'], words(24, 28), B['n'], 1)
        refuse(i, how)
        nops(2)
        clr(CLR_MARKS)
        rd(k[0], B['m'], B['base'])
        rde(k[0] + 1, B['n'])
        nops(5)

    # 6. the numbers of the table; fields that the token does not use
    over = [NEXP] + ([(1 << EW) - 1] if (1 << EW) - 1 > NEXP else [])
    for a in [NEXP, (1 << EW) | 1, LAST]:
        if NEXP <= a <= LAST:
            rde(k[0], a)
            nops(4)
            clr(CLR_MARKS)
    for a in over:
        if a < (1 << EW):                                   # fd_n and en past the last word
            k0 = k[0]
            group(A, d=1)
            at(k0)['fd'] = at(k0)['fd'][:3] + (a,)
            drain(some=(0, 1))
            clr(CLR_MARKS)
            i = load(X['m'], X['base'], words(20, 24), a, 1)
            nops(2)
            clr(CLR_MARKS)
            rd(k[0], X['m'], X['base'])
            nops(4)
    hi = (1 << EW) - 1
    put(fdj=(3, 3, LAST, hi), uj=(1, C * C - 1), acc=(3, 3, LAST), exp=(1, hi, 1), tile=tid)
    put(op=T_LOAD, tile=tid + 1, acc=(3, 3, A['base']), exp=(1, hi, 1), col=words(20, 24), fdj=(NMEM, MACC % 4, 3, hi))
    i = put(op=T_MAC, g=30, acc=(3, 3, 0), exp=(1, hi, 0), tile=tid, fdj=(3, 0, 0, hi), col=[0] * C)
    at(i)['rt'][0] = dict(v=1, tile=tid + 1, kind=1, exp=1, m=3, s=3, a=LAST)
    at(i)['rt'][NL - 1] = dict(v=1, tile=tid + 2, kind=0, exp=0, m=3, s=3, a=LAST) if NL == 2 else at(i)['rt'][0]
    i = put(acc=(3, 3, 1), exp=(1, hi, 1), tile=tid)
    for l in range(NL):
        at(i)['rt'][l] = dict(v=0, tile=tid, kind=2, exp=1 - l, m=3, s=3, a=LAST)
    nops(4)
    i = k[0]                                                # m and s of a read of the table, en of a LOAD without ev
    rde(i, A['n'])
    at(i)['rt'][NL - 1].update(m=3, s=3)
    load(X['m'], X['base'] + 1, words(20, 24), i=i + 1)
    at(i + 1)['exp'] = (0, hi, 1)
    k[0] = i + 2
    nops(4)
    rd(k[0], A['m'], A['base'])
    rde(k[0] + 1, A['n'])
    rd(k[0] + 2, X['m'], X['base'])
    rd(k[0] + 3, X['m'], X['base'] + 1)
    nops(6)

    # 7. LOAD with ev = 1, a feed read and a read of the table of the same word in one token
    for eclr, lo, hi2 in ((0, 24, 27), (1, 3, 6), (0, 9, 12), (1, 20, 23)):
        i = k[0]
        feed(i, A, 0)
        mac(i + SA_LF, 30, 0)
        feed(i + 1, A, 1)
        mac(i + SA_LF + 1, 30, 0)
        load(X['m'], X['base'], words(lo, hi2), A['n'], eclr, i=i)
        rde(i, A['n'])
        k[0] = i + SA_LF + 2
        drain()
        rde(k[0], A['n'])
        nops(4)
    plane(A, 13, 16)

    # 8. a slot in the token of a DRN (the value and the copies of the DRN before), and in the token after it
    group(A, 27)
    drain(27)
    group(B, 35, 12)
    d = drn(k[0], 1, 35)
    frame(d, 0)
    frame(d + 1, 0)
    take(d, range(1, C * C))
    nops(3)

    # 9. a feed read 3, 2 and 1 tokens before a DRN; the MAC of the next group uses the read of 2 and of 1 tokens before
    for gap in (3, 2, 1):
        group(A)
        i = k[0]
        feed(i, B, 0)
        d = drn(i + gap, 1, 30)
        if gap < 3:
            mac(i + SA_LF, 32, 0)
            k[0] = i + SA_LF + 1
        take(d, (0, 1, C, C * C - 1))
        nops(3)
        if gap < 3:
            drain(32)

    # 10. a word from above on the beat where the entry word of a lane leaves
    for l in range(NL):
        for nb in (0, 2):
            i = k[0]
            if l == NL - 1:
                rde(i, A['n'], lane=l)
            else:
                rd(i, A['m'], A['base'], lane=l)
            at(i)['_hit'] = [l]
            k[0] = i + 1
            bub(nb)
            nops(4)
            clr(CLR_MARKS)
            nops(2)
    for beat in range(FR):                                  # words that meet no entry word
        i = put()
        at(i)['_dn'] = {beat: (beat % 3, rng.getrandbits(C * 16))}
        at(i)['_up'] = {FR - 1 - beat: (2 - beat % 3, rng.getrandbits(C * 16))}
    nops(2 * FR + 2)

    # 11. the reset while things are on their way; then the work starts again from CLR (all)
    i = put(fd=(NMEM, 0, 1, 0))                             # the mark is up
    group(A)
    nops(1)
    i = k[0]
    feed(i - 2, B, 0)
    feed(i - 1, B, 1)
    feed(i, A, 0)
    feed(i + 1, A, 1)
    feed(i + 2, A, 2)
    drn(i - 1, 1, 30)                                       # the buffer has taken the column 0; the DRN and the MAC
    mac(i, 30, 0)                                           # tokens are on their way to the later columns
    mac(i + 1, 30, 0)
    mac(i + 2, 30, 0)
    frame(i, 0)
    frame(i + 1, 1)
    frame(i + 2, 2)
    rd(i, B['m'], B['base'] + 1, lane=0)                   # this word is in the entry of the lane at the reset
    rd(i + 1, B['m'], B['base'], lane=0)
    if NL == 2:
        rde(i, A['n'], lane=1)
        rde(i + 1, B['n'], lane=1)
        rde(i + 2, A['n'], lane=1)
    rd(i + 2, B['m'], B['base'] + 1, lane=0)
    at(i + 2)['_up'] = {0: (0, rng.getrandbits(C * 16))}
    at(i + 2)['_dn'] = {FR - 1: (0, rng.getrandbits(C * 16))}
    k[0] = i + 3
    pre.setdefault(k[0], []).append('rst')
    nops(1)
    bub(2)
    frames(k[0], (0, C, C * C - 1))                         # no column of the buffer is valid
    nops(C)
    d = drn(k[0], 1, 30)                                    # the sums as they were at the reset: no op on its way came
    take(d)
    nops(2 * FR + 4)
    clr(CLR_ALL)
    sweep()
    readall(k[0])
    planes()
    group(A)
    drain()
    clr(CLR_MARKS)
    nops(2)

    # 12. the columns work one token later each
    k0 = k[0]                                               # every token with its own row inputs, column inputs, tok_sh, G
    for n in range(3):
        feed(k0 + n, A, n)
    for n in range(2):
        feed(k0 + 3 + n, B, n)
    for n, (G, sh) in enumerate(((30, 0), (26, 12), (37, 3), (22, 0), (33, 15))):
        mac(k0 + SA_LF + n, G, sh)
    k[0] = k0 + SA_LF + 5
    drain(29)
    t = k[0] + SA_LF                                        # the MAC tokens of the next group right after the DRN
    ds = []
    for pl, G in ((A, 30), (B, 34), (A, 27), (B, 36), (A, 31)):
        for n in range(pl['d']):
            feed(t + n - SA_LF, pl, n)
            mac(t + n, G, 0)
        ds.append(drn(t + pl['d'], 1, G))
        t = ds[-1] + 1
    for gi, d in enumerate(ds):                             # values of every group, each while its column holds it
        nxt = ds[gi + 1] if gi + 1 < len(ds) else None
        for n in range(C):
            j = (n + gi) % C
            for u in range(d + j + 1, (nxt + j if nxt is not None else d + 4 * C) + 1):
                if at(u)['u'] is None:
                    frame(u, j * C + (j + gi) % C)
                    break
    nops(3)
    k0 = k[0]                                               # bubbles between the tokens of a group and after its DRN
    group(A, 31, 12)
    for n, i in enumerate(range(k0 + SA_LF, k[0])):
        bub(1 + n, i)
    d = drn(k[0], 1, 31)
    bub(2, d)
    for j in range(C):
        bub(1 + j % 2, d + 1 + j)
    take(d)
    nops(3)
    for gap in (1, 2, C - 1):                               # two DRN tokens less than SA_C tokens apart
        group(A)
        d = drn(k[0], 1, 30)
        if gap > 1:
            feed(d - 2, B, 0)
            mac(d + 1, 28, 0)
        d2 = drn(d + gap, 1, 25)
        frame(d + 1, 0)                                     # the column 0 of the first DRN
        take(d2, start=d2 + 1 if gap > 1 else d2 + 2)
        nops(3)
    group(A)                                                # MAC and DRN on their way at CLR (sums); MAC tokens right
    d = drn(k[0], 1, 30)                                    # after the CLR and from the fourth token after it
    feed(d - 2, B, 0)
    feed(d - 1, B, 1)
    mac(d + 1, 28, 0)
    mac(d + 2, 28, 0)
    k[0] = d + 3
    c = clr(CLR_SUMS)
    for n in range(3):
        feed(c + 1 + n, A, n)
    for n in range(6):
        mac(c + 1 + n, 31, 0)
    k[0] = c + 7
    drain(31)
    clr(CLR_MARKS)
    nops(2)

    out = []
    for i in range(k[0]):
        out.extend(pre.get(i, ()))
        out.append(tok.get(i) or blank(C, NL))
    return out


def drive_tile(v, t, C, FR, NL, items, rng=None):
    """items: tokens, None (bubbles) and 'rst'; rng adds words on the lanes and marks from below"""
    hit = set()
    for b in items:
        if b == 'rst':
            tile_reset(v, t, FR)
            hit.clear()
            continue
        if b is not None:
            hit.update(b.get('_hit', ()))
        err_i = int(rng is not None and rng.random() < 0.002)
        stat_i = rng.getrandbits(4) if rng is not None and rng.random() < 0.01 else 0
        for beat in range(FR):
            dn_i = (b or {}).get('_dn', {}).get(beat)
            up_i = (b or {}).get('_up', {}).get(beat)
            if beat in hit and beat < NL and t.lane.ent[beat] is not None:
                dn_i = (1, (1 << (C * 16)) - 1 - beat)
                hit.discard(beat)
            if rng is not None:
                if rng.random() < 0.03 and not (beat < NL and t.lane.ent[beat] is not None and rng.random() < 0.98):
                    dn_i = (rng.randrange(3), rng.getrandbits(C * 16))
                if rng.random() < 0.03:
                    up_i = (rng.randrange(3), rng.getrandbits(C * 16))
            tile_record(v, t, C, NL, beat, b, dn_i, up_i, err_i, stat_i)


def tile_name(C, FR, MACC, W, NEXP):
    return "tile_c%d_fr%d_m%d_w%d" % (C, FR, MACC, W) + ("" if NEXP == 8 else "_n%d" % NEXP)


def gen_tile(rng, C, FR, MACC, W, ngroups, AW=6, NEXP=8, tile_id=1, NT=3):
    NMEM = 3 if MACC == 1 else 2
    NL = 1 if FR == 1 else 2
    EW = log2(NEXP)
    v = Vec(tile_name(C, FR, MACC, W, NEXP), tile_fields(C, W, AW, EW, NL),
            "ttb_tile with tile_id = %d, SA_NMEM = %d, SA_MEM_AW = %d, SA_NEXP = %d; one record per cycle of the fast clock"
            % (tile_id, NMEM, AW, NEXP))
    t = Tile(C, FR, MACC, NMEM, AW, NEXP, W, tile_id)
    drive_tile(v, t, C, FR, NL, directed(C, FR, MACC, NMEM, AW, NEXP, tile_id))
    nd = len(v.rows)
    hi = (1 << EW) - 1
    for p in (0.0, 0.3, 0.7):
        plan = Plan(rng, C, NT, FR, MACC, NMEM, AW, NEXP, ngroups)
        items = []
        for b in plan.stream(rng, p):
            if b is not None and b['op'] == T_NOP and rng.random() < 0.004:      # a token that the tile must refuse
                b = dict(b)
                k = rng.randrange(5)
                if k == 0:
                    b['op'] = rng.choice((6, 7))
                elif k == 1:
                    b['fd'] = (NMEM, 0, 1, 0)
                elif k == 2:
                    b['fd'] = (0, MACC, 1, 0) if MACC < 4 else (3, 0, 1, 0)
                elif k == 3:
                    b['fd'] = (0, 0, 1, 0)
                    b['op'], b['tile'], b['acc'] = T_LOAD, tile_id, (0, 0, 2)
                else:
                    b['rt'] = list(b['rt'])
                    b['rt'][NL - 1] = dict(tile=tile_id, kind=1, exp=1, m=0, s=0, a=rng.randint(NEXP, (1 << AW) - 1))
            elif b is not None and b['op'] in (T_NOP, T_MAC, T_DRN) and rng.random() < 0.02:   # fields that are not used
                b = dict(b)
                b['acc'] = (rng.randrange(4), rng.randrange(4), rng.getrandbits(AW))
                b['exp'] = (rng.getrandbits(1), rng.randint(0, hi), rng.getrandbits(1))
                b['tile'] = rng.getrandbits(8)
                if b['fd'] is None:
                    b['fdj'] = (rng.randrange(4), rng.randrange(4), rng.getrandbits(AW), rng.randint(0, hi))
                if b['u'] is None:
                    b['uj'] = (rng.getrandbits(1), rng.getrandbits(2 * log2(C)))
            items.append(b)
        drive_tile(v, t, C, FR, NL, items, rng)
    drive_tile(v, t, C, FR, NL, list(free_run(rng, C, NT, FR, MACC, NMEM, AW, NEXP, 40 * ngroups)), rng)
    return v, nd


def replay_tile(v, n, C, FR, MACC, W, AW=6, NEXP=8, tile_id=1, mut=None):
    """Give the inputs of the first n records of a tile set to a tile (a wrong
    one with mut) and count the records whose outputs differ."""
    NMEM = 3 if MACC == 1 else 2
    NL = 1 if FR == 1 else 2
    pos, lsb = [], v.width
    for fn, w in v.fields:
        lsb -= w
        pos.append((fn, lsb, (1 << w) - 1))
    t = Tile(C, FR, MACC, NMEM, AW, NEXP, W, tile_id, mut)
    v2 = Vec(v.name, v.fields)
    bad, first = 0, None
    for i in range(n):
        d = dict((fn, (v.rows[i] >> lsb) & m) for fn, lsb, m in pos)
        if d['rst']:
            if d['beat'] == 0:
                tile_reset(v2, t, FR)
            continue
        word = lambda pre: (d[pre + '_kind'], d[pre + '_data']) if d[pre + '_v'] else None
        tile_record(v2, t, C, NL, d['beat'], bus_tok(d, 'i_', C, NL), word('dn_i'), word('up_i'), d['err_i'], d['stat_i'])
        if v2.rows[-1] != v.rows[i]:
            bad += 1
            first = i if first is None else first
    return bad, first


MUTANTS = ("sweep_no_table", "sweep_short", "clr_keeps_f3", "bad_runs", "f1_after_load", "u2_new_column",
           "copy_at_d2", "no_valid", "unused_fields", "rt_low_bits", "lane_err_last_beat",
           "kill_keeps_take", "no_copy_valid", "x3_is_marks", "table_read_slot", "en_without_ev", "sweep_waits_bad",
           "sweep_stops_clr", "sweep_all_ends", "bad_frame", "clr_kills_read", "reset_keeps_entry",
           "op_no_delay", "row_no_delay", "col_no_delay", "shg_no_delay", "dl_moves_in_bubble", "dl_waits_bad",
           "bad_runs_later", "clr_keeps_dl", "rst_keeps_dl", "rst_keeps_take", "take_next_column", "take_column0",
           "take_all_at_once", "take_waits_bad", "drn_no_restart", "cexp0_no_take", "cexp0_copies")


def array_record(v, a, NT, C, NL, FR, b):
    """the records of one cycle of the array clock"""
    for beat in range(FR):
        o = a.out()
        vals = [beat] + bus_vals(b, C, NL) + word_vals(o['up_o'])
        for g in range(NT):
            vals += list(o['ux'][g])
        v.add(*(vals + [o['err'], o['stat']]))
        a.edge(beat, b)


def gen_array(rng, C, NT, FR, MACC, ngroups, W=61, AW=6, NEXP=8):
    NMEM = 3 if MACC == 1 else 2
    NL = 1 if FR == 1 else 2
    EW = log2(NEXP)
    fields = [("beat", 2)] + bus_fields("i_", C, AW, EW, NL) + word_fields("up_o", C)
    for g in range(NT):
        fields += [("ux%d_v" % g, 1), ("ux%d_s" % g, W), ("ux%d_e" % g, 18)]
    fields += [("err_o", 1), ("stat_o", 4)]
    v = Vec("array_c%d_t%d_fr%d_m%d" % (C, NT, FR, MACC), fields,
            "ttb_array with SA_NT = %d, SA_NMEM = %d, SA_MEM_AW = %d, SA_NEXP = %d, SA_ACC_W = %d; one record per cycle of the fast clock"
            % (NT, NMEM, AW, NEXP, W))
    a = Array(C, NT, FR, MACC, NMEM, AW, NEXP, W)
    for p in (0.0, 0.3, 0.7):
        plan = Plan(rng, C, NT, FR, MACC, NMEM, AW, NEXP, ngroups)
        for b in plan.stream(rng, p):
            array_record(v, a, NT, C, NL, FR, b)
    for b in free_run(rng, C, NT, FR, MACC, NMEM, AW, NEXP, 40 * ngroups):
        array_record(v, a, NT, C, NL, FR, b)
    return v, 0


PAIRS = ((1, 1), (2, 1), (2, 2), (4, 1), (4, 2), (4, 4))


def sets(groups):
    """the sets: (name, kind, parameters, generator)"""
    out = []
    for C in (4, 8):
        for FR, MACC in PAIRS:
            for W in ((48, 61, 80) if (C, FR, MACC) == (4, 4, 2) else (61,)):
                out.append(("tile", dict(C=C, FR=FR, MACC=MACC, W=W, NEXP=8), groups))
            for NT in (1, 2, 3):
                out.append(("array", dict(C=C, NT=NT, FR=FR, MACC=MACC), max(1, groups // 2)))
    out.append(("tile", dict(C=4, FR=4, MACC=2, W=61, NEXP=5), groups))
    out.append(("tile", dict(C=16, FR=4, MACC=2, W=61, NEXP=8), max(1, groups // 6)))
    out.append(("array", dict(C=16, NT=2, FR=4, MACC=2), max(1, groups // 12)))
    return out


def main():
    ap = argparse.ArgumentParser(description="test vectors for ttb_tile and ttb_array")
    ap.add_argument("--out", default="vec2")
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--groups", type=int, default=60, help="groups in a plan (three plans in a set)")
    ap.add_argument("--only", default="", help="tile or array")
    ap.add_argument("--wrong", action="store_true",
                    help="give the fixed records of every tile set to wrong tiles and count the records that differ")
    a = ap.parse_args()
    os.makedirs(a.out, exist_ok=True)
    for i, (kind, par, groups) in enumerate(sets(a.groups), 1):
        if a.only and a.only != kind:
            continue
        rng = random.Random(a.seed * 1000 + i)
        if kind == "tile":
            v, nd = gen_tile(rng, par['C'], par['FR'], par['MACC'], par['W'], groups, NEXP=par['NEXP'])
        else:
            v, nd = gen_array(rng, par['C'], par['NT'], par['FR'], par['MACC'], groups)
        v.write(a.out, a.seed, nd)
        print("%-26s %8d records (%d fixed), %d bits" % (v.name, len(v.rows), nd, v.width))
        if kind == "tile" and a.wrong:
            rp = dict(C=par['C'], FR=par['FR'], MACC=par['MACC'], W=par['W'], NEXP=par['NEXP'])
            same = replay_tile(v, len(v.rows), **rp)
            print("    the right tile on all records: %d differ" % same[0])
            for mut in MUTANTS:
                bad, first = replay_tile(v, nd, mut=mut, **rp)
                print("    %-20s %6d of the fixed records differ, the first is %s" % (mut, bad, first))


if __name__ == "__main__":
    main()

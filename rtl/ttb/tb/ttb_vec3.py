#!/usr/bin/python3
#
# Lumiere GPU
# Copyright (C) 2026 Awe Morris
#
# SPDX-License-Identifier: Zlib
#
"""
ttb_vec3.py: test vectors for ttb_lane and ttb_topbuf.

One record is one cycle of the fast clock.  A record holds the inputs of
that cycle and the outputs seen in that cycle (the outputs are registers,
so they show the state made by the edges before the cycle).  The files
have the form of ttb_vec.py (<name>.hex and <name>.vh).

Sets (C = SA_C, FR = TTB_FR; the number of lanes is 1 for FR = 1, else 2):
  lane_c<C>_fr<FR>            ttb_lane
  topbuf_c<C>_fr<FR>_d<D>     ttb_topbuf with SA_TOPBUF = D words

A word on a lane is {valid, kind[2], data[C*16]}; kind: 0 data, 1 exponent,
2 STORE.  In the records the kind and the data of a word that is not valid
are 0; compare them only when the word is valid.

The first record of a set is the state just after the release of the reset;
the beat starts from 0.  The vector ports of the modules (ent_*, head_*) hold
lane 0 in the low bits; a set has one group of fields for each lane.
"""
import argparse
import os
import random

from ttb_vec import Vec

K_DATA, K_EXP, K_STORE = 0, 1, 2


class Lane:
    def __init__(self, C, FR):
        self.FR = FR
        self.NL = 1 if FR == 1 else 2
        self.ent = [None] * self.NL                 # (kind, data) or None
        self.dn = [None] * FR
        self.up = [None] * FR
        self.err = 0

    def out(self):
        return self.dn[-1], self.up[-1], self.err

    def edge(self, beat, load, dn_i, up_i):
        """load: per lane None or (kind, data).  dn_i, up_i: None or (kind, data)."""
        put = None
        for l in range(self.NL):
            if self.ent[l] is not None and beat == l:
                put = l
        err = 0
        first = dn_i
        if put is not None:
            if dn_i is not None:
                err = 1
            first = self.ent[put]
        for l in range(self.NL):
            if load[l] is not None:
                if self.ent[l] is not None and put != l:
                    err = 1
                self.ent[l] = load[l]
            elif put == l:
                self.ent[l] = None
        self.dn = [first] + self.dn[:-1]
        self.up = [up_i] + self.up[:-1]
        self.err = err


class TopBuf:
    def __init__(self, C, FR, depth):
        self.FR = FR
        self.NL = 1 if FR == 1 else 2
        self.depth = depth
        self.q = [[] for _ in range(self.NL)]
        self.store = None
        self.err = 0

    def out(self):
        heads = [(q[0] if q else None) for q in self.q]
        return heads, self.store, self.err

    def edge(self, beat, clr, in_w, pop_w0, pop_e):
        err = 0
        store = None
        old = [list(q) for q in self.q]             # the state before the edge
        le = self.NL - 1
        took = [False] * self.NL
        if beat == self.FR - 1:
            if pop_w0:
                if old[0] and old[0][0][0] == K_DATA:
                    self.q[0].pop(0)
                    took[0] = True
                else:
                    err = 1
            if pop_e:
                if old[le] and old[le][0][0] == K_EXP and not took[le]:
                    self.q[le].pop(0)
                    took[le] = True
                else:
                    err = 1
        if in_w is not None:
            if in_w[0] == K_STORE:                  # a STORE word does not enter the FIFO
                if beat == le:
                    store = in_w[1]
                else:
                    err = 1
            elif beat >= self.NL or len(old[beat]) >= self.depth:
                err = 1
            else:
                self.q[beat].append(in_w)
        if clr:
            self.q = [[] for _ in range(self.NL)]
            err = 0
            store = None
        self.store = store
        self.err = err


def wfields(prefix, C):
    return [(prefix + "_v", 1), (prefix + "_kind", 2), (prefix + "_data", C * 16)]


def wvals(w):
    return (0, 0, 0) if w is None else (1, w[0], w[1])


def rnd_word(rng, C, kinds=(K_DATA, K_DATA, K_EXP, K_STORE)):
    return rng.choice(kinds), rng.getrandbits(C * 16)


def gen_lane(rng, n, C, FR):
    NL = 1 if FR == 1 else 2
    fields = [("rst", 1), ("beat", 2)]
    for l in range(NL):
        fields += [("ent%d_load" % l, 1), ("ent%d_kind" % l, 2), ("ent%d_data" % l, C * 16)]
    fields += wfields("dn_i", C) + wfields("up_i", C) + wfields("dn_o", C) + wfields("up_o", C)
    fields += [("err", 1)]
    v = Vec("lane_c%d_fr%d" % (C, FR), fields, "one record per cycle of the fast clock")
    m = Lane(C, FR)
    state = dict(t=0)

    def rst():
        """the reset, held for TTB_FR cycles from beat 0; the outputs of these records are not compared"""
        nonlocal m
        while state["t"] % FR != 0:
            cyc()
        m = Lane(C, FR)
        for b in range(FR):
            v.add(*([1, b] + [0] * (len(fields) - 2)))
            state["t"] += 1

    def cyc(load=None, dn_i=None, up_i=None):
        load = load or [None] * NL
        beat = state["t"] % FR
        dn_o, up_o, err = m.out()
        vals = [0, beat]
        for l in range(NL):
            vals += [0, 0, 0] if load[l] is None else [1, load[l][0], load[l][1]]
        vals += wvals(dn_i) + wvals(up_i) + wvals(dn_o) + wvals(up_o) + (err,)
        v.add(*vals)
        m.edge(beat, load, dn_i, up_i)
        state["t"] += 1

    def idle(k):
        for _ in range(k):
            cyc()

    def at_last_beat():
        while state["t"] % FR != FR - 1:
            cyc()

    idle(2 * FR)
    for l in range(NL):                                 # one word from each lane
        at_last_beat()
        load = [None] * NL
        load[l] = (K_DATA + l, (1 << (C * 16)) - 1 - l)
        cyc(load)
        idle(3 * FR)
    at_last_beat()                                      # every lane in the same cycle
    cyc([(K_DATA, 0x1234), (K_EXP, 0x5678)][:NL])
    idle(3 * FR)
    for _ in range(3):                                  # back to back
        at_last_beat()
        cyc([(K_DATA, 0xA), (K_STORE, 0xB)][:NL])
    idle(3 * FR)
    for b in range(FR):                                 # pass through, both ways
        while state["t"] % FR != b:
            cyc()
        cyc(None, (K_DATA, b + 1), (K_EXP, b + 100))
    idle(3 * FR)
    at_last_beat()                                      # a word from above on the beat of the entry: err
    cyc([(K_DATA, 0x77)] + [None] * (NL - 1))
    cyc(None, (K_STORE, 0x99), None)
    idle(3 * FR)
    if FR > 1:                                          # an entry written over before it went out: err
        for l in range(NL):
            b = l                                       # in at the edge of beat l, out at the next edge of beat l
            b2 = (l + 1) % FR                           # a second load before that: the first word is lost
            while state["t"] % FR != b:
                cyc()
            load = [None] * NL
            load[l] = (K_DATA, 0x100 + l)
            cyc(load)
            while state["t"] % FR != b2:
                cyc()
            load = [None] * NL
            load[l] = (K_EXP, 0x200 + l)
            cyc(load)
            idle(3 * FR)
    at_last_beat()                                      # a load on the edge that puts the entry: no err
    cyc([(K_DATA, 0x300)] + [None] * (NL - 1))
    while state["t"] % FR != 0:
        cyc()
    cyc([(K_DATA, 0x301)] + [None] * (NL - 1))
    idle(3 * FR)
    at_last_beat()                                      # the reset with words in the entries and on both ways
    cyc([(K_DATA, 0x400), (K_EXP, 0x401)][:NL], (K_DATA, 0x402), (K_EXP, 0x403))
    rst()
    idle(3 * FR)
    for b in range(FR):                                 # words on every stage of both ways, then the reset
        while state["t"] % FR != b:
            cyc()
        cyc(None, (K_DATA, 0x410 + b), (K_EXP, 0x420 + b))
    rst()
    idle(3 * FR)
    if FR == 1:                                         # the reset while err is 1
        cyc([(K_DATA, 0x430)])
        cyc(None, (K_STORE, 0x431), None)
    else:
        while state["t"] % FR != FR - 2:
            cyc()
        cyc([(K_DATA, 0x430)] + [None] * (NL - 1))
        cyc([(K_DATA, 0x431)] + [None] * (NL - 1))
    rst()
    idle(2 * FR)
    at_last_beat()                                      # the lane works after the reset
    cyc([(K_DATA, 0x440), (K_EXP, 0x441)][:NL])
    idle(3 * FR)
    nd = len(v.rows)
    for _ in range(n):
        beat = state["t"] % FR
        load = [None] * NL
        if (beat == FR - 1 and rng.random() < 0.5) or rng.random() < 0.02:
            for l in range(NL):
                if rng.random() < 0.6:
                    load[l] = rnd_word(rng, C)
        # a word from above only on a beat where no entry word goes out in this cycle
        dn_i = None
        if rng.random() < 0.4 and (not (beat < NL and m.ent[beat] is not None) or rng.random() < 0.03):
            dn_i = rnd_word(rng, C)
        up_i = rnd_word(rng, C) if rng.random() < 0.4 else None
        cyc(load, dn_i, up_i)
        if rng.random() < 0.0005:
            rst()
    idle(2 * FR)
    return v, nd


def gen_topbuf(rng, n, C, FR, depth):
    NL = 1 if FR == 1 else 2
    fields = [("rst", 1), ("beat", 2), ("clr", 1)] + wfields("in", C) + [("pop_w0", 1), ("pop_e", 1)]
    for l in range(NL):
        fields += wfields("head%d" % l, C)
    fields += [("store_v", 1), ("store_data", C * 16), ("err", 1)]
    v = Vec("topbuf_c%d_fr%d_d%d" % (C, FR, depth), fields,
            "one record per cycle of the fast clock; pop_w0 and pop_e hold their value "
            "for a whole cycle of the array clock")
    m = TopBuf(C, FR, depth)
    state = dict(t=0, pw=0, pe=0)

    def rst():
        """the reset, held for TTB_FR cycles from beat 0; the outputs of these records are not compared"""
        nonlocal m
        to_beat(0)
        m = TopBuf(C, FR, depth)
        for b in range(FR):
            v.add(*([1, b] + [0] * (len(fields) - 2)))
            state["t"] += 1

    def cyc(in_w=None, clr=0, pops=None):
        beat = state["t"] % FR
        if beat == 0:
            state["pw"], state["pe"] = pops if pops else (0, 0)
        heads, store, err = m.out()
        vals = [0, beat, clr] + list(wvals(in_w)) + [state["pw"], state["pe"]]
        for l in range(NL):
            vals += wvals(heads[l])
        vals += [0, 0] if store is None else [1, store]
        vals.append(err)
        v.add(*vals)
        m.edge(beat, clr, in_w, state["pw"], state["pe"])
        state["t"] += 1

    def idle(k=FR):
        for _ in range(k):
            cyc()

    def to_beat(b):
        while state["t"] % FR != b:
            cyc()

    def ac(arr=None, pops=None, clr_beat=None):
        """one cycle of the array clock: arr = {beat: word}"""
        to_beat(0)
        for b in range(FR):
            cyc((arr or {}).get(b), 1 if b == clr_beat else 0, pops)

    le = NL - 1
    kl = K_DATA if NL == 1 else K_EXP                   # a kind that the last lane may hold
    pl = (1, 0) if NL == 1 else (0, 1)                  # the take for that kind
    idle(2 * FR)
    ac(clr_beat=0)
    ac({0: (K_DATA, 0x11)})                             # a data word, then take it
    ac(pops=(1, 0))
    idle(2 * FR)
    ac({le: (K_EXP, 0x22)})                             # an exponent word, then take it
    ac(pops=(0, 1))
    idle(2 * FR)
    ac({le: (K_STORE, 0x33)})                           # a STORE word goes out at once
    idle(2 * FR)
    ac({le: (K_EXP, 0x40)})                             # E1, four STORE words, E2; E1 and E2 taken in two tokens
    for i in range(4):
        ac({le: (K_STORE, 0x41 + i)})
    ac({le: (K_EXP, 0x45)})
    ac(pops=(0, 1))
    ac(pops=(0, 1))
    idle(2 * FR)
    if NL == 1:                                         # the same with data words
        ac({0: (K_DATA, 0x50)})
        for i in range(4):
            ac({0: (K_STORE, 0x51 + i)})
        ac({0: (K_DATA, 0x55)})
        ac(pops=(1, 0))
        ac(pops=(1, 0))
        idle(2 * FR)
    ac({le: (K_STORE, 0x58)}, pops=pl)                  # a STORE word between two takes of an empty buffer: err, STORE kept
    idle(2 * FR)
    ac(pops=(1, 0))                                     # take from an empty buffer: err
    ac(pops=(0, 1))
    idle(2 * FR)
    if NL == 1:                                         # the wrong kind at the head: err
        ac({0: (K_DATA, 0x60)})
        ac(pops=(0, 1))
        ac(clr_beat=0)
        ac({0: (K_EXP, 0x61)})
        ac(pops=(1, 0))
        ac(clr_beat=0)
        ac({0: (K_DATA, 0x62)})                         # two takes of one head in one token: err, one word leaves
        ac({0: (K_EXP, 0x63)})
        ac(pops=(1, 1))
        ac(clr_beat=0)
    else:
        ac({0: (K_EXP, 0x60)})
        ac(pops=(1, 0))
        ac(clr_beat=0)
        ac({1: (K_DATA, 0x61)})
        ac(pops=(0, 1))
        ac(clr_beat=0)
        ac({0: (K_DATA, 0x62), 1: (K_EXP, 0x63)})       # both lanes in one token
        ac(pops=(1, 1))
        ac({0: (K_STORE, 0x64)})                        # a STORE word on the beat of lane 0: dropped, err
    if FR > NL:
        ac({NL: (K_STORE, 0x65)})                       # a STORE word on a beat with no lane: dropped, err
        ac({NL: (K_DATA, 0x66)})                        # a word on a beat with no lane: err
    idle(2 * FR)
    ac(clr_beat=0)
    for i in range(depth + 2):                          # fill lane 0 and two more: err
        ac({0: (K_DATA, 0x100 + i)})
    idle(2 * FR)
    for i in range(depth):                              # take all, in order
        ac(pops=(1, 0))
    idle(2 * FR)
    if FR <= 2:                                         # full, and a word arrives at the edge of a take: err, the word is lost
        for i in range(depth):
            ac({le: (kl, 0x200 + i)})
        ac({le: (kl, 0x2FF)}, pops=pl)
        for i in range(depth):
            ac(pops=pl)
        idle(2 * FR)
    ac({le: (kl, 0x70)}, pops=pl)                       # a word and a take in one token (taken only if it came on an earlier edge)
    ac(pops=pl)
    idle(2 * FR)
    ac(pops=(1, 0), clr_beat=FR - 1)                    # clr and an error at one edge: err = 0
    ac({0: (K_DATA, 0x71)}, clr_beat=0)                 # clr and a word at one edge: the word is lost
    ac({le: (K_STORE, 0x72)}, clr_beat=le)              # clr and a STORE word at one edge: no store
    idle(2 * FR)
    ac(clr_beat=0)
    for i in range(depth):                              # the last lane full, then STORE words: they go out, no err
        ac({le: (kl, 0x300 + i)})
    ac({le: (K_STORE, 0x3A0)})
    ac({le: (K_STORE, 0x3A1)}, pops=pl)                 # and with a take in the same token
    for i in range(depth):
        ac(pops=pl)
    idle(2 * FR)
    ac({0: (K_DATA, 0x500), le: (kl, 0x501)} if NL == 2 else {0: (K_DATA, 0x500)})   # the reset with words in the buffer
    ac({le: (K_STORE, 0x502)})                          # ... right after a STORE word
    rst()
    idle(2 * FR)
    ac({0: (K_DATA, 0x510)})
    ac(pops=(0, 1) if NL == 2 else (0, 0))              # the reset while err is 1 (a take from an empty lane)
    if NL == 1:
        ac(pops=(0, 1))
    rst()
    idle(2 * FR)
    ac({0: (K_DATA, 0x520)})                            # the buffer works after the reset
    ac(pops=(1, 0))
    idle(2 * FR)
    ac(clr_beat=0)
    nd = len(v.rows)
    for _ in range(n):
        beat = state["t"] % FR
        in_w = None
        if beat < NL and rng.random() < 0.45 and len(m.q[beat]) < depth - (0 if rng.random() < 0.01 else 1):
            if NL == 1:
                in_w = rnd_word(rng, C)
            elif beat == 0:
                in_w = rnd_word(rng, C, (K_DATA,))
            else:
                in_w = rnd_word(rng, C, (K_EXP, K_EXP, K_STORE))
        if rng.random() < 0.004:                        # now and then a word of any kind on any beat
            in_w = rnd_word(rng, C)
        pops = None
        if beat == 0:
            pw = pe = 0
            h0 = m.q[0][0][0] if m.q[0] else None
            hl = m.q[le][0][0] if m.q[le] else None
            if h0 == K_DATA and rng.random() < 0.6:
                pw = 1
            if hl == K_EXP and rng.random() < 0.6 and not (NL == 1 and pw):
                pe = 1
            if rng.random() < 0.003:                    # now and then a wrong take
                pw, pe = rng.getrandbits(1), rng.getrandbits(1)
            pops = (pw, pe)
        cyc(in_w, 1 if rng.random() < 0.001 else 0, pops)
        if rng.random() < 0.0005:
            rst()
    idle(2 * FR)
    return v, nd


def main():
    ap = argparse.ArgumentParser(description="test vectors for ttb_lane and ttb_topbuf")
    ap.add_argument("--out", default="vec3", help="output directory")
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--n", type=int, default=100000, help="random records in a set (a third of it for SA_C = 16)")
    ap.add_argument("--c", default="4,8,16", help="values of SA_C")
    ap.add_argument("--fr", default="1,2,4", help="values of TTB_FR")
    ap.add_argument("--depth", type=int, default=0,
                    help="SA_TOPBUF (default: 2*C + 10, the value for SA_NT = 2 and SA_LR = 3)")
    a = ap.parse_args()
    os.makedirs(a.out, exist_ok=True)
    i = 0
    for C in (int(x) for x in a.c.split(",")):
        for FR in (int(x) for x in a.fr.split(",")):
            depth = a.depth or 2 * C + 10
            n = a.n if C < 16 else max(1, a.n // 3)
            for gen in (lambda r: gen_lane(r, n, C, FR), lambda r: gen_topbuf(r, n, C, FR, depth)):
                i += 1
                v, nd = gen(random.Random(a.seed * 1000 + i))
                v.write(a.out, a.seed, nd)
                print("%-22s %8d records (%d directed), %d bits" % (v.name, len(v.rows), nd, v.width))


if __name__ == "__main__":
    main()

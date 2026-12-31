#!/usr/bin/env python3
"""Checks the formulas of sizing.py against direct simulations.

Steps and bytes, supply, output units, FIFO, time and the boundary between
models are covered.  The on-chip memory (live_peak, layer_values) is not.

Part 1 compares each formula with a model that does what the text says: a
cycle-by-cycle machine with a loader that stops, a memory bus with refresh and
page openings, a two-stage drain and an enumeration of the multiplications.
Part 2 leaves one term out of a formula at a time and shows that the same kind
of random case then finds a violation.

Usage: check_sizing.py [--seed N] [--scale K]
K multiplies the number of random cases.  The exit status is 1 if a statement
of part 1 is violated or was never tested.  All quantities are int or
fractions.Fraction.  A "cycle" lasts 1/f; D seconds are Dc = D*f cycles.
"""
import argparse
import math
import os
import random
import sys
from collections import namedtuple
from fractions import Fraction

# The calculator lies beside this file; python -I does not look there by itself.
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import sizing
from sizing import Array, Fifo, Memory, ceil_div, down, endop, matmul


# ---------------------------------------------------------------- tallies

class Tally:
    """Counts the cases of one statement and keeps the smallest violations."""

    def __init__(self, label, text, unit=''):
        self.label, self.text, self.unit = label, text, unit
        self.cases = self.skipped = self.violations = 0
        self.margin = None
        self.samples = []
        self.notes = []

    def add(self, ok, margin=None, **case):
        """Records one case; returns None."""
        self.cases += 1
        if margin is not None and (self.margin is None or margin < self.margin):
            self.margin = margin
        if not ok:
            self.violations += 1
            text = ', '.join('%s=%r' % item for item in case.items())
            self.samples = sorted(self.samples + [(len(text), text)])[:3]

    def skip(self):
        """Records a case that does not test the statement; returns None."""
        self.skipped += 1

    def passed(self):
        """Returns True if the statement was tested and never violated."""
        return self.cases > 0 and not self.violations

    def report(self):
        """Prints the result; returns None."""
        margin = '-' if self.margin is None else '%s %s' % (down(self.margin, 3), self.unit)
        print('%-4s %-62s cases %6d  skipped %6d  violations %4d  smallest margin %s'
              % (self.label, self.text, self.cases, self.skipped, self.violations, margin))
        for note in self.notes:
            print('       %s' % note)
        for _, text in self.samples:
            print('       violated: %s' % text)


class Weak:
    """Counts how often a weakened formula is found to be false."""

    def __init__(self, label, text):
        self.label, self.text = label, text
        self.cases = self.caught = 0

    def add(self, caught):
        """Records one case; returns None."""
        self.cases += 1
        self.caught += bool(caught)

    def passed(self):
        """Returns True if the formula was tried at all."""
        return self.cases > 0

    def report(self):
        """Prints the result; returns None."""
        status = '' if self.caught else '  not caught (open)'
        print('%-4s %-78s cases %6d  violations %6d%s'
              % (self.label, self.text, self.cases, self.caught, status))


def weaknesses(*pairs):
    """Returns the Weak counters for (label, text) pairs, by label."""
    return {label: Weak(label, text) for label, text in pairs}


# ---------------------------------------------------------------- random choices

def chance(rng, p):
    """Returns True with probability p, an int or a Fraction."""
    return rng.randrange(p.denominator) < p.numerator


def draw_seed(rng):
    """Returns the seed of a generator of its own."""
    return rng.randrange(2**32)


# ---------------------------------------------------------------- frames

WIDTHS = (0, 0, 0, 1, 2, 3, 5, 8)


def draw_width(rng, fractions):
    """Returns the weight bytes of a step, sometimes a fraction of a byte."""
    if fractions and chance(rng, Fraction(3, 20)):
        return Fraction(rng.choice([1, 5, 7, 11]), rng.choice([2, 3, 4]))
    return rng.choice(WIDTHS)


def draw_frame(rng, fractions=True):
    """Returns a frame of blocks (cycles, bytes per cycle, 0) as sizing.frame does;
    it has at least one weight byte."""
    fr = []
    for _ in range(rng.choice([1, 1, 2, 3, 4, 5, 6, 8])):
        w = draw_width(rng, fractions)
        n = rng.choice([1, 1, 2, 3, 5])
        if not w and chance(rng, Fraction(3, 10)):
            n = rng.randint(8, 40)
        fr.append((n, w, 0))
    if chance(rng, Fraction(1, 5)):
        fr.insert(0, (rng.randint(1, 20), 0, 0))
    if chance(rng, Fraction(1, 5)):
        fr.append((rng.randint(1, 20), 0, 0))
    if not any(w for _, w, _ in fr):
        fr.insert(rng.randrange(len(fr) + 1), (rng.randint(1, 4), rng.choice([1, 3, 8]), 0))
    return fr


def draw_pulsed_frame(rng):
    """Returns a frame in which long pauses alternate with heavy steps."""
    w = rng.choice([3, 5, 8, 13])
    fr = []
    for _ in range(rng.randint(2, 4)):
        fr.append((rng.randint(5, 40), 0, 0))
        fr.append((rng.randint(1, 12), rng.choice([w, w, 1, 2]), 0))
    return fr


def draw_heavy_frame(rng):
    """Returns a row of equal steps, each with many bytes."""
    w = rng.choice([5, 8, 13, 21, 29, Fraction(15, 2), Fraction(31, 4)])
    return [(rng.randint(2, 20), w, 0)]


def draw_heavy_case(rng):
    """Returns a setting with the worst supply and a rate near or below the bytes of
    a heavy step, so that the memory is waited for at almost every step."""
    fr = draw_heavy_frame(rng)
    line = rng.choice([1, 1, 2, 4, 8])
    latency = Fraction(rng.choice([0, 0, rng.randint(0, 40)]), 4)
    return Case('worst', fr, line, math.ceil(sizing.max_width(fr)), 1, rng.choice([0, 0, 1, 2]),
                Fraction(rng.randint(5, 40), rng.randint(1, 8)), latency, None)


def steps_of(fr):
    """Returns the steps (cycles, bytes) of a frame: one step for every cycle that
    takes weights, one step for a whole pause."""
    out = []
    for n, w, _ in fr:
        out += [(1, w)] * n if w else [(n, 0)]
    return out


def draw_line_and_level(rng, fr):
    """Returns (line, H) with H at least the largest step."""
    line = rng.choice([1, 1, 2, 4, 8, 16])
    level = max(1, math.ceil(sizing.max_width(fr)))
    if chance(rng, Fraction(2, 5)):
        level += rng.randint(0, 12)
    return line, level


def draw_clock(rng):
    """Returns a clock."""
    return rng.choice([1, 1, 2, Fraction(3, 2), Fraction(7, 3), Fraction(1, 3), 5])


def draw_rate(rng, fr, line):
    """Returns a rate in bytes per cycle: small, a few lines, or exactly the
    average of the frame."""
    pick = rng.randrange(20)
    if pick < 3:
        return Fraction(line * rng.choice([1, 2, 4]))
    if pick < 6:
        return Fraction(sizing.frame_bytes(fr)) / sizing.frame_cycles(fr)
    return Fraction(rng.randint(1, 12), rng.randint(1, 6))


def draw_late(rng):
    """Returns a latency in cycles, zero in a third of the cases."""
    return rng.choice([Fraction(0), Fraction(rng.randint(0, 40), 4), Fraction(rng.randint(0, 40), 4)])


# ---------------------------------------------------------------- the machine

Run = namedtuple('Run', 'ends clipped spare')


def machine(steps, H, S, line, supply, prefill=0, cap=20000):
    """Returns the cycle in which every step that ran ended, whether the loader
    ever had no room for something offered before the last end, and the smallest
    room left over in those cycles.

    In cycle t the loader takes what is offered, rounded down to the whole lines
    that fit: q(t) = q(t-1) + min(offer, floor(room / line) * line) with room =
    rho(steps that ended before t) + S - q(t-1).  The bytes a(t) = q(g(t)) are
    usable.  The next step starts in the first cycle t, not before the end of the
    step before it, with a(t) >= nu = min(rho before it + H, W); a step without
    weights needs nothing.  A step that starts in cycle s ends in cycle s + d.
    The run stops early when no line fits and no step can ever start again."""
    total = sum(w for _, w in steps)
    rho = [0]
    for _, w in steps:
        rho.append(rho[-1] + w)
    nu = [min(rho[k] + H, total) if w else 0 for k, (_, w) in enumerate(steps)]
    ends, history = [], []
    q, done, k, end = prefill, 0, 0, 0
    clipped, spare = False, None
    for t in range(cap):
        while done < len(ends) and ends[done] < t:
            done += 1
        offer = supply.offer(t, q)
        room = rho[done] + S - q
        x = min(offer, (room // line) * line)
        clipped = clipped or x < offer
        q += x
        left = rho[done] + S - q
        spare = left if spare is None else min(spare, left)
        supply.taken(t, x, q, left)
        history.append(q)
        g = supply.usable(t)
        if k < len(steps) and t >= end and (history[g] if g >= 0 else prefill) >= nu[k]:
            end = t + steps[k][0]
            ends.append(end)
            k += 1
        if t >= end:
            if k == len(steps):
                break
            if done == k and q < nu[k] and rho[done] + S - q < line:
                break
    return Run(ends, clipped, spare)


def finish(run, steps):
    """Returns the end cycle of the last step, or None if it never ran."""
    return run.ends[-1] if len(run.ends) == len(steps) else None


def late(end, bound_cycles):
    """Returns True if the machine did not finish within `bound_cycles`."""
    return end is None or end > bound_cycles


def margin_of(end, bound_cycles):
    """Returns bound minus machine in cycles, or None if it never finished."""
    return None if end is None else bound_cycles - end


# ---------------------------------------------------------------- supplies

class Delay:
    """g(t): the largest of t - least - (0..Dc cycles) seen so far, or t - least - Dc."""

    def __init__(self, Dc, rng=None, least=0):
        self.Dc, self.rng, self.least, self.g = Dc, rng, least, []

    def __call__(self, t):
        """Returns g(t)."""
        if self.rng is None:
            return t - self.least - self.Dc
        while len(self.g) <= t:
            u = len(self.g)
            now = u - self.least - self.rng.randint(0, self.Dc)
            self.g.append(max(now, self.g[-1]) if self.g else now)
        return self.g[t]


class Pattern:
    """An offer that repeats with a period, whatever the loader does."""

    def __init__(self, period, Dc, rng=None):
        self.period, self.usable = period, Delay(Dc, rng)

    def offer(self, t, q):
        """Returns the bytes offered in cycle t."""
        return self.period[t % len(self.period)]

    def taken(self, t, x, q, left):
        """Returns None; the pattern does not depend on the loader."""


def draw_pattern(rng, line):
    """Returns a periodic offer in multiples of line with at least one line."""
    idle = Fraction(rng.randrange(10), 10)
    period = [0 if chance(rng, idle) else line * rng.choice([1, 1, 1, 2, 4])
              for _ in range(rng.randint(1, 30))]
    period[rng.randrange(len(period))] = line * rng.choice([1, 2])
    return period


def least_latency(period, Bc):
    """Returns the least latency in cycles for which the periodic offer holds
    Bc (delta - latency) bytes in every window of delta cycles; Bc must not
    exceed the average, so that two periods contain the worst window."""
    most, lowest, offered = Fraction(0), Fraction(0), 0
    for t, r in enumerate(period * 2, 1):
        offered += r
        v = t - offered / Bc
        most = max(most, v - lowest)
        lowest = min(lowest, v)
    return most


class Worst:
    """The least that the promise (Bc, late) allows: after every cycle in which no
    line fitted, and from the start, nothing beyond it, rounded up to lines."""

    def __init__(self, Bc, latency, line, Dc, base=0):
        self.Bc, self.latency, self.line, self.base = Bc, latency, line, base
        self.full = -1
        self.usable = Delay(Dc)

    def offer(self, t, q):
        """Returns the bytes offered in cycle t."""
        owed = max(0, math.ceil(self.Bc * (t - self.full - self.latency) / self.line))
        return max(0, self.base + owed * self.line - q)

    def taken(self, t, x, q, left):
        """Returns None; notes a cycle that left no room for a line."""
        if left < self.line:
            self.full, self.base = t, q


class Bucket:
    """At most Bc * delta + burst bytes in any window of delta cycles, and data
    that is usable no sooner than Dc cycles after it was requested."""

    def __init__(self, Bc, burst, line, Dc, rng, lazy):
        self.Bc, self.line, self.rng, self.lazy = Bc, line, rng, lazy
        self.cap = self.level = burst + Bc
        self.usable = Delay(3, rng, Dc) if lazy else Delay(Dc)

    def offer(self, t, q):
        """Returns the bytes offered in cycle t."""
        if self.lazy and chance(self.rng, Fraction(1, 5)):
            return 0
        return (self.level // self.line) * self.line

    def taken(self, t, x, q, left):
        """Returns None; refills the bucket."""
        self.level = min(self.cap, self.level - x + self.Bc)


class Steady:
    """A supply with a(t) >= B (t/f - lam - D) and q(t) <= B t/f + burst, cycle t
    included, that jumps between the two limits."""

    def __init__(self, Bc, latency, burst, line, Dc, rng, lazy):
        self.Bc, self.latency, self.burst, self.line, self.rng = Bc, latency, burst, line, rng
        self.high = False
        self.usable = Delay(Dc, rng if lazy else None)

    def offer(self, t, q):
        """Returns the bytes offered in cycle t."""
        if chance(self.rng, Fraction(1, 10)):
            self.high = not self.high
        if self.high:
            target = math.floor((self.Bc * t + self.burst) / self.line)
        else:
            target = math.ceil(max(0, self.Bc * (t - self.latency)) / self.line)
        return max(0, target * self.line - q)

    def taken(self, t, x, q, left):
        """Returns None; the limits do not depend on the loader."""


# ---------------------------------------------------------------- formulas written out again

def recursion(steps, B, lam, D, f, fifo, prefill=0, own_width=False, after=False,
              every=False, whole_lines=False):
    """Returns the recursion (25) of sizing-proof.md over steps (cycles, bytes), written
    out with a maximum over the earlier steps i for each step k that takes
    bytes: Omega = max(x_i - (omega_i + S - line)/B) over the i with
    omega_i + S - line < omega_k + H; x_k = max(x_(k-1), delta +
    (omega_k + H)/B + Omega) + tau_k.  `every` counts all earlier steps (also
    right, but larger).  `own_width` uses w for H, `after` uses omega + w in
    Omega and `whole_lines` leaves out steps after which less than a line is
    missing (all wrong)."""
    delta = lam + D + 1 / Fraction(f)
    room = fifo.S - fifo.line
    x, used, earlier = Fraction(0), Fraction(0), []
    for d, w in steps:
        if w:
            need = used + (w if own_width else fifo.level)
            Omega = max([-Fraction(prefill) / B]
                        + [y - (u + room) / B for u, y in earlier
                           if every or u + room + (fifo.line if whole_lines else 0) < need])
            x = max(x, delta + need / B + Omega)
        x += Fraction(d) / f
        earlier.append((used + (w if after else 0), x))
        used += w
    return x


def whole_cycle_bound(steps, H, S, line, Bc, latency, Dc):
    """Returns the end in cycles of the recursion with every data time rounded up
    to a whole cycle, in its form with one term for each earlier step."""
    total = sum(w for _, w in steps)
    before, ends, end = [0], [], 0
    for _, w in steps:
        before.append(before[-1] + w)
    for k, (d, w) in enumerate(steps):
        start = end
        if w:
            nu = min(before[k] + H, total)
            start = max(start, Dc + math.ceil(latency + nu / Bc) - 1)
            for i in range(k):
                missing = nu - before[i] - (S - line)
                if missing > 0:
                    start = max(start, ends[i] + Dc + math.ceil(latency + missing / Bc))
        end = start + d
        ends.append(end)
    return end


def run_values(steps, B, f):
    """Returns v with v[j] - v[i] = B c/f - W for the run of steps i..j-1."""
    v = [Fraction(0)]
    for d, w in steps:
        v.append(v[-1] + Fraction(B * d) / f - w)
    return v


def worst_run(steps, B, f):
    """Returns the largest B c/f - W over all non-empty runs of steps."""
    v = run_values(steps, B, f)
    best, lowest = None, v[0]
    for j in range(1, len(v)):
        value = v[j] - lowest
        best = value if best is None or value > best else best
        lowest = min(lowest, v[j])
    return best


def all_runs(steps, B, f):
    """Returns the largest B c/f - W by trying every non-empty run."""
    v = run_values(steps, B, f)
    return max(v[j] - v[i] for j in range(1, len(v)) for i in range(j))


def rule_holds(steps, B, f, S0, one=1):
    """Returns True if (c(I) + one)/f <= (W(I) + S0)/B for every run I."""
    return all_runs(steps, B, f) <= S0 - Fraction(B * one) / f


def disjoint_excess(steps, B, f, S0):
    """Returns the largest single excess E(I) = (c+1)/f - (W + S0)/B, or zero."""
    return max(Fraction(0), worst_run(steps, B, f) / B - (S0 / B - Fraction(1) / f))


# ---------------------------------------------------------------- 1: counting

def chunks(n, size):
    """Returns the ranges that cut 0..n-1 into pieces of `size`."""
    return [range(i, min(i + size, n)) for i in range(0, n, size)]


def enumerate_matrix(op, a):
    """Returns (cycles, triples, weight uses, drain times, F, G) by listing every
    multiplication of a matrix operation."""
    cycles, triples, uses, drains = 0, [], set(), []
    groups, rows = chunks(op.p, a.C), chunks(op.n, a.Ra)
    for head in range(op.copies):
        for group in groups:
            for number, tokens in enumerate(rows):
                for inner in range(op.m):
                    cycles += 1
                    for token in tokens:
                        for out in group:
                            triples.append((head, token, out, inner))
                    for out in group:
                        uses.add((head, out, inner) if a.replay else (head, number, out, inner))
                values = len(tokens) * len(group) * op.slots
                drains.append(output_cycles(values, a.U))
    return cycles, triples, len(uses), drains, len(rows), len(groups)


def output_cycles(values, U):
    """Returns the cycles the output units need for `values` slots, by counting."""
    cycles = 0
    while values > 0:
        values -= U
        cycles += 1
    return cycles


def drained(m, drains):
    """Returns (cycles, waited) of the array and the output units with one spare set
    of registers: passes of m cycles, then drains[i] cycles of the output units."""
    t, work, spare, i, waited = 0, 0, 0, 0, False
    while True:
        if i < len(drains) and work == m and not spare:
            spare, work, i = drains[i], 0, i + 1
        if i == len(drains) and not spare:
            return t, waited
        if i < len(drains):
            if work < m:
                work += 1
            else:
                waited = True
        spare = max(0, spare - 1)
        t += 1


def draw_array(rng):
    """Returns a small array."""
    return Array(Ra=rng.randint(1, 4), C=rng.randint(1, 4), U=rng.randint(1, 5), f=None,
                 tail=rng.randint(0, 3), replay=chance(rng, Fraction(1, 2)))


def draw_matrix(rng):
    """Returns a small matrix operation, sometimes without weights."""
    return matmul('op', rng.randint(1, 8), rng.randint(1, 6), rng.randint(1, 8),
                  copies=rng.randint(1, 3), wbytes=rng.choice([0, 1, 2, 3]),
                  slots=rng.randint(1, 3))


def check_counts(rng, count):
    """Returns the tallies of totals, passes and blocks."""
    matrix = Tally('1a', 'totals, passes, blocks of a matrix operation; use', 'cycles')
    output = Tally('1b', 'blocks and totals of an output-unit operation', 'cycles')
    for _ in range(count):
        op, a = draw_matrix(rng), draw_array(rng)
        cycles, triples, uses, drains, F, G = enumerate_matrix(op, a)
        bl, t = sizing.blocks(op, a), sizing.totals(op, a)
        passes = sizing.passes(op, a)
        real = uses * op.wbytes
        total = sum(n for n, _ in bl)
        direct, _ = drained(op.m, drains)
        use = Fraction(op.n, F * a.Ra) * Fraction(op.p, G * a.C)
        reads = op.copies * G * (1 if a.replay else F)
        ok = (len(triples) == len(set(triples)) == op.n * op.m * op.p * op.copies == t['macs']
              and passes == (F, G, max(drains), max(op.m, max(drains)))
              and cycles == op.copies * F * G * op.m
              and use == Fraction(t['macs'], a.Ra * a.C * cycles)
              and t['cycles'] == total and t['bytes'] == sum(n * w for n, w in bl)
              and t['bytes'] >= real and (op.p % a.C or t['bytes'] == real)
              and sum(n for n, w in bl if w) == (reads * op.m if op.wbytes else 0)
              and all(w in (0, a.C * op.wbytes) for _, w in bl)
              and total - a.tail >= direct)
        matrix.add(ok, total - a.tail - direct, op=op, array=a)

        values = rng.randint(1, 30)
        op = endop('end', values, rng.randint(1, 3), rng.choice([0, 1, 7, 12]))
        bl, t = sizing.blocks(op, a), sizing.totals(op, a)
        need = output_cycles(values * op.slots, a.U)
        ok = (sum(n for n, _ in bl) == need + a.tail == t['cycles']
              and sum(n * w for n, w in bl) == op.wbytes == t['bytes'] and t['macs'] == 0)
        output.add(ok, sum(n for n, _ in bl) - need - a.tail, op=op, array=a)
    return [matrix, output]


# ---------------------------------------------------------------- 2: drained passes

def check_drain(rng, count):
    """Returns the tallies of the drained-pass formulas."""
    length = Tally('2a', 'eq:line  m + (N-1) max(m,z) + z, z = ceil(Ra C k / U)', 'cycles')
    wait = Tally('2b', 'eq:drain  never waits iff C k / m <= U / Ra (N >= 2)')
    weak = weaknesses(('s', 'drained passes counted as N max(m, z), the last drain left out'))
    other = 0
    for _ in range(count):
        m, N, Ra, C, k = (rng.randint(1, 12), rng.randint(1, 8), rng.randint(1, 6),
                          rng.randint(1, 6), rng.randint(1, 3))
        product = Ra * C * k
        U = rng.choice([u for u in range(1, product + 1) if product % u == 0]
                       if chance(rng, Fraction(7, 10)) else list(range(1, 20)))
        if chance(rng, Fraction(3, 10)):
            m = max(1, ceil_div(product, U))
        z = ceil_div(product, U)
        cycles, waited = drained(m, [z] * N)
        formula = m + (N - 1) * max(m, z) + z
        length.add(cycles == formula, formula - cycles, m=m, N=N, z=z)
        if N >= 2:
            other += product % U != 0
            wait.add(waited != (Fraction(C * k, m) <= Fraction(U, Ra)), None,
                     m=m, N=N, Ra=Ra, C=C, k=k, U=U)
        else:
            wait.skip()
        weak['s'].add(cycles > N * max(m, z))
    wait.notes.append('z is rounded up to whole cycles, so the condition also holds where Ra C k is'
                      ' not a multiple of U (%d of the cases)' % other)
    return [length, wait] + list(weak.values())


# ---------------------------------------------------------------- 3: the supply

def draw_memory(rng, line):
    """Returns a memory with up to two kinds of refresh, page openings and other
    traffic; periods are long enough that a postponed burst is over in time."""
    peak = Fraction(rng.randint(1, 8), rng.choice([1, 1, 2]))
    data = []
    for _ in range(rng.choice([0, 1, 1, 1, 2])):
        data.append((line * rng.choice([1, 2, 3, 4, 8]), Fraction(rng.randint(1, 12), 2),
                     rng.choice([1, 2])))
    timed = []
    losses = [(rng.randint(1, 6), rng.randint(1, 5)) for _ in range(rng.choice([0, 1, 1, 2]))]
    busy = sum(loss * cnt for loss, cnt in losses) + line / peak + sum(cnt * y for _, y, cnt in data)
    for loss, cnt in losses:
        period = math.ceil(2 * busy) + rng.randint(0, 60)
        timed.append((Fraction(period), Fraction(loss), cnt))
    others = []
    if chance(rng, Fraction(1, 2)):
        u = sum(loss / period for period, loss, _ in timed)
        best = (1 - u) / (1 / peak + sum(y / size for size, y, _ in data))
        others.append((best * rng.choice([Fraction(1, 10), Fraction(1, 3), Fraction(1, 2)]),
                       line * rng.choice([1, 2, 4, 8])))
    return Memory(peak, timed, data, others, 0)


def bus(rng, mem, line, count):
    """Returns (done, marks): the completion times of `count` weight lines and the
    ends of refresh events.  Lines go one at a time at the peak rate; a refresh is
    postponed up to count - 1 times and then served in one burst; a page costs its
    opening before its first byte, and the one in use may be closed at the start;
    other traffic is served first from a token
    bucket."""
    t, done, marks = Fraction(0), [], []
    pos = line * rng.randrange(24)
    early = rng.choice([0, 0, Fraction(1, 5)])
    eager = rng.choice([0, Fraction(1, 2), 1])
    hold = chance(rng, Fraction(1, 2))
    due = [Fraction(rng.randint(0, int(period))) for period, _, _ in mem.time_losses]
    pending = [0] * len(due)
    rate, burst = mem.others[0] if mem.others else (0, 0)
    tokens, last, serving = Fraction(burst), Fraction(0), False
    first = pos

    def transfer():
        """Returns the duration of the next line, page openings included."""
        # A page is a multiple of line, so a page starts only where a line does.
        opened = sum(loss for size, loss, cnt in mem.data_losses
                     if pos % size == 0 or (cnt > 1 and pos == first))
        return Fraction(line) / mem.peak + opened

    while len(done) < count:
        served = False
        for i, (period, loss, limit) in enumerate(mem.time_losses):
            while due[i] <= t:
                pending[i] += 1
                due[i] += period
            if pending[i] and (pending[i] >= limit or chance(rng, early)):
                number = pending[i] if chance(rng, Fraction(4, 5)) or pending[i] >= limit else 1
                for _ in range(number):
                    t += loss
                    marks.append(t)
                pending[i] -= number
                served = True
        if served:
            continue
        tokens = min(burst, tokens + rate * (t - last))
        last = t
        if hold:
            serving = tokens >= burst or (serving and tokens >= line)
        else:
            serving = tokens >= line and chance(rng, eager)
        if serving and tokens >= line:
            t += transfer()
            pos += line
            tokens -= line
            continue
        t += transfer()
        pos += line
        done.append(t)
    return done, marks


def window_deficit(done, marks, line, B):
    """Returns the largest B delta - bytes over all windows that open at time 0, a
    completion or the end of an event and close just before a completion."""
    opens = sorted([Fraction(0)] + done + marks)
    best, finished, i, deficit = None, 0, 0, None
    for j, close in enumerate(done):
        while i < len(opens) and opens[i] < close:
            while finished < len(done) and done[finished] <= opens[i]:
                finished += 1
            value = line * finished - B * opens[i]
            best = value if best is None or value > best else best
            i += 1
        value = B * close - line * j + best
        deficit = value if deficit is None or value > deficit else deficit
    return deficit


def weak_latencies(mem, line, B, lam):
    """Returns the latencies of the wrong supply formulas that apply to `mem`."""
    out = {}
    if any(cnt > 1 for _, _, cnt in mem.time_losses):
        less = [(period, loss, cnt - 1) if cnt > 1 else (period, loss, cnt)
                for period, loss, cnt in mem.time_losses]
        out['l'] = sizing.supply(mem._replace(time_losses=less), line)[1]
    out['m'] = sizing.supply(mem, 0)[1]
    if any(loss for _, loss, _ in mem.data_losses):
        u = sum(loss / period for period, loss, _ in mem.time_losses)
        first = B + sum(rate for rate, _ in mem.others)
        out['n'] = lam - first / B * sum(loss for _, loss, _ in mem.data_losses) / (1 - u)
    if mem.others:
        out['o'] = sizing.supply(mem._replace(others=[]), line)[1]
    return out


def check_supply(rng, count):
    """Returns the tallies of the supply formula."""
    tally = Tally('3', 'eq:supply, eq:others  bytes >= B (delta - lam) in every window', 'bytes')
    weak = weaknesses(('l', 'supply with one postponed refresh less'),
                      ('m', 'supply without the unfinished line'),
                      ('n', 'supply with one page opening less'),
                      ('o', 'other traffic subtracted from the rate, lam left as without it'))
    for _ in range(count):
        line = rng.choice([4, 8, 64])
        mem = draw_memory(rng, line)
        B, lam = sizing.supply(mem, line)
        seed = draw_seed(rng)
        done, marks = bus(random.Random(seed), mem, line, 50)
        deficit = window_deficit(done, marks, line, B)
        tally.add(deficit <= B * lam, B * lam - deficit, mem=mem, line=line, bus_seed=seed)
        for label, latency in weak_latencies(mem, line, B, lam).items():
            weak[label].add(deficit > B * latency)
    return [tally] + list(weak.values())


# ---------------------------------------------------------------- 4: the frame time

Case = namedtuple('Case', 'kind fr line level f Dc Bc latency period')


def draw_case(rng, kind, fr):
    """Returns a setting with a supply of the given kind ('random' or 'worst')."""
    line, level = draw_line_and_level(rng, fr)
    f, Dc = draw_clock(rng), rng.choice([0, 0, 1, 2, 4, 6])
    if kind == 'worst':
        return Case(kind, fr, line, level, f, Dc, draw_rate(rng, fr, line), draw_late(rng), None)
    period = draw_pattern(rng, line)
    Bc = Fraction(sum(period), len(period)) * rng.choice(
        [Fraction(1, 2), Fraction(3, 4), Fraction(9, 10), 1, 1])
    return Case(kind, fr, line, level, f, Dc, Bc, least_latency(period, Bc), period)


def seconds(case):
    """Returns (B, lam, D) of a case."""
    return case.Bc * case.f, case.latency / case.f, Fraction(case.Dc) / case.f


def make_supply(case, seed, prefill=0):
    """Returns the supply of a case; a random one delays data by 0..Dc cycles,
    drawn from `seed`."""
    if case.kind == 'worst':
        return Worst(case.Bc, case.latency, case.line, case.Dc, prefill)
    return Pattern(case.period, case.Dc, random.Random(seed))


def draw_size(rng, case):
    """Returns a FIFO size near the least one for which frame_time exists."""
    B, lam, D = seconds(case)
    need = case.line + case.level + sizing.max_width(case.fr) + B * (lam + D + 1 / Fraction(case.f))
    extra = rng.choice([-case.line, 0, 0, 0, 1, case.line, 3 * case.line, rng.randint(0, 60)])
    return max(math.ceil(need) + extra, case.level + case.line)


def check_bound(rng, count):
    """Returns the tallies of frame_limit and eq:rec."""
    tallies = [Tally('4a', 'frame_limit >= machine, supply with random gaps and delays', 'cycles'),
               Tally('4b', 'frame_limit >= machine, worst supply of the promise', 'cycles')]
    order = Tally('4c', 'frame_time, which counts every earlier step, >= frame_limit', 'cycles')
    weak = weaknesses(('a', 'eq:rec without the rounding to whole cycles (lam - 1/f)'),
                      ('b', 'eq:rec with S instead of S - line'),
                      ('c', 'eq:rec with H replaced by the bytes of the step'),
                      ('d', 'eq:rec with D = 0'),
                      ('e', 'eq:rec with lam = 0'),
                      ('f', 'eq:rec with the bytes after the step in Omega'),
                      ('z', 'eq:rec that leaves out steps after which less than a line is missing'))
    exact = tried = small = 0
    sums = [[0, Fraction(0), Fraction(0)] for _ in range(4)]   # number, sum, largest
    for i in range(count):
        kind = 'worst' if i % 2 else 'random'
        case = draw_case(rng, kind, draw_pulsed_frame(rng) if i % 8 >= 6 else draw_frame(rng))
        B, lam, D = seconds(case)
        S = draw_size(rng, case)
        if i % 4 >= 2:             # any size with which the machine can finish
            S = rng.randint(case.level + case.line, S)
        prefill = rng.choice([0, 0, case.line * rng.randint(0, int(S // case.line))])
        fifo = Fifo(S, case.line, case.level)
        tally = tallies[i % 2]
        t = sizing.frame_limit(case.fr, B, lam, D, case.f, fifo, prefill)
        simple = sizing.frame_time(case.fr, B, lam, D, case.f, fifo, prefill)
        steps = steps_of(case.fr)
        if simple is None:
            small += 1
            order.skip()
            every = recursion(steps, B, lam, D, case.f, fifo, prefill, every=True)
        else:
            every = simple
            order.add(simple >= t, (simple - t) * case.f, case=case, S=S, prefill=prefill)
        seed = draw_seed(rng)
        run = machine(steps, case.level, S, case.line, make_supply(case, seed, prefill), prefill,
                      cap=math.ceil(t * case.f) + 2)
        end = finish(run, steps)
        tally.add(not late(end, t * case.f), margin_of(end, t * case.f),
                  case=case, S=S, prefill=prefill, supply_seed=seed, bound=t, end=end)
        if kind == 'worst' and not prefill and end is not None:
            tried += 1
            exact += end == whole_cycle_bound(steps, case.level, S, case.line, case.Bc,
                                              case.latency, case.Dc)
            for total, value in ((sums[2 * (simple is None)], t),
                                 (sums[2 * (simple is None) + 1], every)):
                ratio = value * case.f / end
                total[:] = [total[0] + 1, total[1] + ratio, max(total[2], ratio)]
        cycle = 1 / Fraction(case.f)
        wrong = {
            'a': sizing.frame_limit(case.fr, B, lam - cycle, D, case.f, fifo, prefill),
            'b': sizing.frame_limit(case.fr, B, lam, D, case.f, Fifo(S, 0, case.level), prefill),
            'c': recursion(steps, B, lam, D, case.f, fifo, prefill, own_width=True),
            'd': sizing.frame_limit(case.fr, B, lam, 0, case.f, fifo, prefill),
            'e': sizing.frame_limit(case.fr, B, 0, D, case.f, fifo, prefill),
            'f': recursion(steps, B, lam, D, case.f, fifo, prefill, after=True),
            'z': recursion(steps, B, lam, D, case.f, fifo, prefill, whole_lines=True)}
        for label, value in wrong.items():
            weak[label].add(late(end, value * case.f))
    tallies[0].notes.append('%d cases of 4a and 4b have S0 < B/f' % small)
    tallies[1].notes.append('the bound with data times rounded up to whole cycles equals the'
                            ' machine in %d of %d cases with prefill 0 (information)'
                            % (exact, tried))
    for (n, total, largest), text in zip(sums, ('S0 >= B/f', 'S0 >= B/f, every step counted',
                                                'S0 < B/f', 'S0 < B/f, every step counted')):
        tallies[1].notes.append('bound / machine, %s: %s on average, at most %s, %d cases'
                                ' (information)' % (text, sizing.up(total / max(n, 1), 3),
                                                    sizing.up(largest, 2), n))
    return tallies + [order] + list(weak.values())


# ---------------------------------------------------------------- 5: the closed form

def check_closed(rng, count):
    """Returns the tallies of closed_bound."""
    tally = Tally('5', 'closed_bound >= frame_time >= frame_limit >= machine', 'cycles')
    weak = weaknesses(('k', 'excess of the worst single run instead of a sum over disjoint runs'))
    several = 0
    for i in range(count):
        pulsed = i % 2 == 0
        fr = draw_pulsed_frame(rng) if pulsed else draw_frame(rng)
        case = draw_case(rng, 'worst' if i % 4 < 3 else 'random', fr)
        B, lam, D = seconds(case)
        S = draw_size(rng, case)
        fifo = Fifo(S, case.line, case.level)
        t = sizing.frame_time(fr, B, lam, D, case.f, fifo)
        if t is None:
            tally.skip()
            continue
        closed, excess = sizing.closed_bound(fr, B, lam, D, case.f, fifo)
        limit = sizing.frame_limit(fr, B, lam, D, case.f, fifo)
        steps = steps_of(fr)
        seed = draw_seed(rng)
        run = machine(steps, case.level, S, case.line, make_supply(case, seed),
                      cap=math.ceil(closed * case.f) + 2)
        end = finish(run, steps)
        ok = closed >= t >= limit and not late(end, limit * case.f)
        tally.add(ok, (closed - t) * case.f, case=case, S=S, supply_seed=seed, closed=closed,
                  bound=t, end=end)
        wmax = sizing.max_width(fr)
        S0 = sizing.slack0(B, lam, D, fifo, wmax)
        single = disjoint_excess(steps, B, case.f, S0)
        several += excess > single
        weak['k'].add(late(end, ((sizing.frame_bytes(fr) + S - case.line - wmax) / B + single)
                           * case.f))
    tally.notes.append('a sum over several runs exceeded the worst single run in %d cases' % several)
    return [tally] + list(weak.values())


# ---------------------------------------------------------------- 6: the sizing rule

def rule_bound(W, S, line, wmax, B, without=''):
    """Returns (W + S - line - w*)/B, the time the sizing rule promises; `without`
    leaves out 'line' or 'width' (both wrong)."""
    return (W + S - (0 if without == 'line' else line) - (0 if without == 'width' else wmax)) / B


def at_least_clock(rng, case):
    """Returns (case, S) with a random FIFO size and the least clock that
    clock_for_condition finds for it, or None if there is none."""
    B, lam, D = seconds(case)
    wmax = sizing.max_width(case.fr)
    S0 = Fraction(rng.randint(1, 60), rng.choice([1, 2, 4]))
    S = max(math.ceil(S0 + case.line + case.level + wmax + B * (lam + D)), case.level + case.line)
    S0 = sizing.slack0(B, lam, D, Fifo(S, case.line, case.level), wmax)
    found = sizing.clock_for_condition(case.fr, B, S0) if S0 > 0 else None
    if found is None:
        return None
    f = found[0]
    return case._replace(kind='worst', f=f, Dc=math.ceil(D * f), Bc=B / f, latency=lam * f,
                         period=None), S


def weaken_rule(weak, case, seed):
    """Records in `weak` the four rules with one term left out, each with the
    least FIFO it claims to be enough; returns None."""
    B, lam, D = seconds(case)
    f, line, level = case.f, case.line, case.level
    steps = steps_of(case.fr)
    W, wmax = sizing.frame_bytes(case.fr), sizing.max_width(case.fr)
    size = all_runs(steps, B, f) + level + wmax + line + B * (lam + D + 1 / Fraction(f))
    claims = {'g': (size - B / Fraction(f), ''),
              'h': (size - wmax, 'width'),
              'i': (size - level, ''),
              'j': (size - line, 'line')}
    for label, (claimed, without) in claims.items():
        S = max(math.ceil(claimed), level + line)
        T = rule_bound(W, S, line, wmax, B, without)
        run = machine(steps, level, S, line, make_supply(case, seed), cap=math.ceil(T * f) + 2)
        weak[label].add(late(finish(run, steps), T * f))


def check_rule(rng, count):
    """Returns the tallies of the sizing rule and its solution for S."""
    tally = Tally('6', 'eq:rule, eq:noloss  rule => machine ends by (W + S - line - w*)/B', 'cycles')
    weak = weaknesses(('g', 'rule with c(I) instead of c(I) + 1'),
                      ('h', 'rule without w* in S0 and in the time'),
                      ('i', 'rule without H'),
                      ('j', 'rule without line in S0 and in the time'))
    variants = ('exact size', 'fifo_no_loss', 'clock_for_condition')
    built = dict.fromkeys(variants, 0)
    for i in range(count):
        # Every fifth case is a row of heavy steps: the weakened rules fail where
        # the memory is waited for again and again.
        heavy = i % 5 == 4
        if heavy:
            case = draw_heavy_case(rng)
        else:
            fr = draw_pulsed_frame(rng) if i % 3 == 0 else draw_frame(rng)
            case = draw_case(rng, 'worst' if i % 4 < 3 else 'random', fr)
        variant = 'exact size' if heavy else variants[i // 4 % 3]
        B, lam, D = seconds(case)
        line, level = case.line, case.level
        steps = steps_of(case.fr)
        wmax = sizing.max_width(case.fr)
        if variant == 'exact size':
            size = (all_runs(steps, B, case.f) + level + wmax + line
                    + B * (lam + D + 1 / Fraction(case.f)))
            extra = rng.choice([0, 0, 0, 0, line, rng.randint(0, 30)])
            S = max(math.ceil(size) + extra, level + line)
        elif variant == 'fifo_no_loss':
            S = max(sizing.fifo_no_loss(case.fr, B, lam, D, case.f, line, level), level + line)
        else:
            found = at_least_clock(rng, case)
            if found is None:
                tally.skip()
                continue
            case, S = found
        f = case.f
        seed = draw_seed(rng)
        S0 = sizing.slack0(B, lam, D, Fifo(S, line, level), wmax)
        if not rule_holds(steps, B, f, S0):
            tally.skip()
        else:
            built[variant] += 1
            T = rule_bound(sizing.frame_bytes(case.fr), S, line, wmax, B)
            run = machine(steps, level, S, line, make_supply(case, seed), cap=math.ceil(T * f) + 2)
            end = finish(run, steps)
            tally.add(not late(end, T * f), margin_of(end, T * f),
                      case=case, S=S, supply_seed=seed, bound=T, end=end)
        if variant == 'exact size':
            weaken_rule(weak, case, seed)
    tally.notes.append('cases by how S or f was built: %s'
                       % ', '.join('%s %d' % item for item in built.items()))
    return [tally] + list(weak.values())


def check_fullmin(rng, count):
    """Returns the tallies of eq:fullmin, the limit that does not contain S.  Its
    conditions are the S of eq:noloss and S >= H + line; the least such S is the
    hardest case, so half of the cases use it."""
    tally = Tally('6b', 'eq:fullmin  S of eq:noloss => frame_limit, machine <= its limit',
                  'cycles')
    weak = weaknesses(('w', 'eq:fullmin without H'),
                      ('x', 'eq:fullmin with D = 0'),
                      ('y', 'eq:fullmin with S = H + line, below eq:noloss'))
    for i in range(count):
        if i % 5 == 4:
            case = draw_heavy_case(rng)
        else:
            fr = draw_pulsed_frame(rng) if i % 3 == 0 else draw_frame(rng)
            case = draw_case(rng, 'worst' if i % 4 < 3 else 'random', fr)
        B, lam, D = seconds(case)
        f, line, level = case.f, case.line, case.level
        steps = steps_of(case.fr)
        delta = lam + D + 1 / Fraction(f)
        worst = all_runs(steps, B, f)
        size = worst + level + sizing.max_width(case.fr) + line + B * delta
        least = max(math.ceil(size), level + line)
        S = least + (rng.choice([1, line, rng.randint(1, 200)]) if i % 2 else 0)
        T = (sizing.frame_bytes(case.fr) + level + worst) / B + delta
        seed = draw_seed(rng)

        def end_with(S, limit):
            run = machine(steps, level, S, line, make_supply(case, seed),
                          cap=math.ceil(limit * f) + 2)
            return finish(run, steps)

        end = end_with(S, T)
        x = recursion(steps, B, lam, D, f, Fifo(S, line, level), every=True)
        tally.add(x <= T and not late(end, T * f), margin_of(end, T * f), case=case, S=S,
                  supply_seed=seed, bound=T, recursion=x, end=end)
        weak['w'].add(late(end, (T - level / B) * f))
        weak['x'].add(late(end, (T - D) * f))
        if least > level + line:
            weak['y'].add(late(end_with(level + line, T), T * f))
    return [tally] + list(weak.values())


# ---------------------------------------------------------------- 7, 8: runs and clocks

def check_critical(rng, count):
    """Returns the tallies of critical."""
    single = Tally('7a', 'critical = largest B c/f - W over all runs, and the run it names')
    periodic = Tally('7b', 'critical(periodic) = all runs of four copies of the frame')
    for _ in range(count):
        fr = draw_frame(rng)
        f = draw_clock(rng)
        B = f * draw_rate(rng, fr, 1)
        steps = steps_of(fr)
        need, i, j, cycles, size = sizing.critical(fr, B, f)
        truth = max(Fraction(0), all_runs(steps, B, f))
        ok = need == truth
        if ok and i is not None:
            part = fr[i:j + 1]
            ok = (cycles == sum(n for n, _, _ in part)
                  and size == sum(n * w for n, w, _ in part) and B * cycles / f - size == need)
        single.add(ok, None, fr=fr, B=B, f=f, got=need, truth=truth)
        if B * sizing.frame_cycles(fr) / f > sizing.frame_bytes(fr):
            try:
                sizing.critical(fr, B, f, periodic=True)
                periodic.add(False, None, fr=fr, B=B, f=f, got='no error')
            except ValueError:
                periodic.skip()
            continue
        need = sizing.critical(fr, B, f, periodic=True)[0]
        truth = max(Fraction(0), all_runs(steps * 4, B, f))
        periodic.add(need == truth, None, fr=fr, B=B, f=f, got=need, truth=truth)
    return [single, periodic]


def check_clock(rng, count):
    """Returns the tally of clock_for_condition."""
    tally = Tally('8', 'clock_for_condition: least f with the rule and S0 >= B/f')
    for _ in range(count):
        fr = draw_frame(rng)
        B = Fraction(rng.randint(1, 12), rng.randint(1, 6))
        S0 = Fraction(rng.randint(-2, 120), rng.choice([1, 2, 4]))
        found = sizing.clock_for_condition(fr, B, S0)
        if S0 <= 0:
            tally.add(found is None, None, fr=fr, B=B, S0=S0, got=found)
            continue
        f = found[0]
        steps = steps_of(fr)
        holds = rule_holds(steps, B, f, S0) and S0 >= B / f
        low = f * (1 - Fraction(1, 10**6))
        ok = holds and not (rule_holds(steps, B, low, S0) and S0 >= B / low)
        tally.add(ok, None, fr=fr, B=B, S0=S0, f=f, holds_at_f=holds)
    return [tally]


# ---------------------------------------------------------------- 9, 10: the other bounds

def check_recursion(rng, count):
    """Returns the tallies of the two programs for eq:rec and of its behaviour in S."""
    short = Tally('9a', 'frame_time of blocks = frame_time of single steps (S0 >= B/f)')
    simple = Tally('9b', 'frame_time = the recursion with every earlier step, written out')
    written = Tally('9c', 'frame_limit = eq:rec written out step by step')
    larger = Tally('9d', 'frame_limit does not grow with S')
    for _ in range(count):
        fr = draw_frame(rng)
        case = draw_case(rng, 'worst', fr)
        B, lam, D = seconds(case)
        S = draw_size(rng, case)
        fifo = Fifo(S, case.line, case.level)
        prefill = rng.choice([0, 0, case.line * rng.randint(0, int(S // case.line))])
        steps = steps_of(fr)
        t = sizing.frame_time(fr, B, lam, D, case.f, fifo, prefill)
        if t is None:
            short.skip()
            simple.skip()
        else:
            flat = [(1, w, 0) for n, w, _ in fr for _ in range(n)]
            u = sizing.frame_time(flat, B, lam, D, case.f, fifo, prefill)
            short.add(t == u, None, case=case, S=S, prefill=prefill, blocks=t, single=u)
            u = recursion(steps, B, lam, D, case.f, fifo, prefill, every=True)
            simple.add(t == u, None, case=case, S=S, prefill=prefill, blocks=t, written=u)
        S = rng.randint(case.level + case.line, S)
        prefill = min(prefill, S // case.line * case.line)
        fifo = Fifo(S, case.line, case.level)
        t = sizing.frame_limit(fr, B, lam, D, case.f, fifo, prefill)
        u = recursion(steps, B, lam, D, case.f, fifo, prefill)
        written.add(t == u, None, case=case, S=S, prefill=prefill, program=t, written=u)
        more = S + rng.randint(1, 80)
        u = sizing.frame_limit(fr, B, lam, D, case.f, Fifo(more, case.line, case.level), prefill)
        larger.add(u <= t, (t - u) * case.f, case=case, S=S, more=more, prefill=prefill)
    return [short, simple, written, larger]

def check_low(rng, count):
    """Returns the tally of frame_time_low."""
    tally = Tally('10', 'frame_time_low <= machine, supply limited to Bhi delta + burst', 'cycles')
    weak = weaknesses(('t', 'frame_time_low with the latency lam of a promise added to D'))
    for i in range(count):
        fr = draw_frame(rng)
        line, level = draw_line_and_level(rng, fr)
        f, Dc = draw_clock(rng), rng.choice([0, 0, 1, 2, 4, 6])
        Bc = draw_rate(rng, fr, line)
        burst = line * rng.choice([1, 1, 2, 4]) + rng.choice([0, 0, 1])
        S = level + line + rng.choice([0, 1, line, rng.randint(0, 60)])
        B, D = Bc * f, Fraction(Dc) / f
        seed, lazy = draw_seed(rng), i % 3 == 0
        supply = Bucket(Bc, burst, line, Dc, random.Random(seed), lazy)
        steps = steps_of(fr)
        end = finish(machine(steps, level, S, line, supply), steps)
        if end is None:
            tally.skip()
            continue
        fifo = Fifo(S, line, level)
        low = sizing.frame_time_low(fr, B, burst, D, f, fifo)
        tally.add(low * f <= end, end - low * f, fr=fr, line=line, level=level, f=f, Dc=Dc,
                  B=B, burst=burst, S=S, supply_seed=seed, lazy=lazy, low=low, end=end)
        lam = Fraction(rng.randint(1, 40), 4) / f
        weak['t'].add(sizing.frame_time_low(fr, B, burst, D + lam, f, fifo) * f > end)
    return [tally] + list(weak.values())


# ---------------------------------------------------------------- 11, 12: finishing and never stopping

def check_live(rng, count):
    """Returns the tally of fifo_live."""
    tally = Tally('11', 'fifo_live: S >= H + line always finishes (S = H + line in half)')
    weak = weaknesses(('p', 'finishing with S = H + line - 1 (line > 1)'))
    for i in range(count):
        fr = draw_frame(rng)
        case = draw_case(rng, 'worst' if i % 4 < 2 else 'random', fr)
        line, level = case.line, case.level
        steps = steps_of(fr)
        S = sizing.fifo_live(line, level) + (0 if i % 2 else rng.randint(1, 30))
        # A line arrives at least once per period, or within line/rate after a full cycle.
        slowest = len(case.period) if case.period else line / case.Bc + case.latency
        W = sizing.frame_bytes(fr)
        cap = sizing.frame_cycles(fr) + math.ceil(
            (len(steps) + W / line + 2) * (slowest + case.Dc + W / case.Bc + 4))
        seed = draw_seed(rng)
        end = finish(machine(steps, level, S, line, make_supply(case, seed), cap=cap), steps)
        tally.add(end is not None, None, case=case, S=S, supply_seed=seed, cap=cap)
        if line > 1:
            # With whole bytes in every step H + line - 1 is already enough,
            # because whole lines reach past rho + H.  The last byte matters only
            # when a step takes a fraction of a byte.
            run = machine(steps, level, level + line - 1, line, make_supply(case, seed), cap=cap)
            weak['p'].add(finish(run, steps) is None)
    return [tally] + list(weak.values())


def check_never_stop(rng, count):
    """Returns the tally of fifo_never_stop."""
    tally = Tally('12', 'fifo_never_stop: the loader always has room until the last end', 'bytes')
    weak = weaknesses(('q', 'fifo_never_stop with the burst replaced by one line'),
                      ('r', 'fifo_never_stop without w*'))
    for i in range(count):
        fr = draw_pulsed_frame(rng) if i % 3 == 0 else draw_frame(rng)
        line, level = draw_line_and_level(rng, fr)
        f, Dc = draw_clock(rng), rng.choice([0, 0, 1, 2, 4])
        Bc, latency = draw_rate(rng, fr, line), draw_late(rng)
        burst = line * rng.choice([1, 2, 4, 8]) + rng.choice([0, 0, 3])
        B, lam, D = Bc * f, latency / f, Fraction(Dc) / f
        steps = steps_of(fr)

        def run(S):
            """Returns the run with FIFO size S, the same supply every time."""
            supply = Steady(Bc, latency, burst, line, Dc, random.Random(seed), lazy)
            return machine(steps, level, S, line, supply)

        seed, lazy = draw_seed(rng), i % 4 == 0
        S = sizing.fifo_never_stop(fr, B, lam, D, f, line, level, burst)
        got = run(S)
        tally.add(not got.clipped and finish(got, steps) is not None, got.spare, fr=fr, line=line,
                  level=level, f=f, Dc=Dc, B=B, lam=lam, burst=burst, S=S, supply_seed=seed, lazy=lazy)
        wmax = sizing.max_width(fr)
        base = sizing.critical(fr, B, f)[0] + level + B * (lam + D + 1 / Fraction(f))
        if burst > line:
            weak['q'].add(run(line * ceil_div(base + wmax + line, line)).clipped)
        weak['r'].add(run(line * ceil_div(base + burst, line)).clipped)
    return [tally] + list(weak.values())


# ---------------------------------------------------------------- 13: the searches

def draw_ops(rng):
    """Returns a short list of small operations with at least one weight byte."""
    ops = []
    for _ in range(rng.randint(1, 3)):
        if chance(rng, Fraction(3, 10)):
            ops.append(endop('end', rng.randint(1, 12), rng.randint(1, 2), rng.choice([0, 5, 9])))
        else:
            ops.append(draw_matrix(rng))
    ops.append(matmul('weights', rng.randint(1, 4), rng.randint(1, 3), rng.randint(1, 4),
                      wbytes=rng.randint(1, 3)))
    rng.shuffle(ops)
    return ops


def check_searches(rng, count):
    """Returns the tallies of min_fifo and min_clock."""
    size = Tally('13a', 'min_fifo: meets the limit, one line less does not; machine meets it',
                 'cycles')
    clock = Tally('13b', 'min_clock: meets the limit, one step less does not; machine meets it',
                  'cycles')
    for _ in range(count):
        fr = draw_frame(rng)
        case = draw_case(rng, 'worst', fr)
        B, lam, D = seconds(case)
        line, level, f = case.line, case.level, case.f
        reference = sizing.fifo_full_rate(fr, B, lam, D, f, line, level) + line * rng.randint(0, 12)
        if rng.randint(0, 1):
            reference = rng.randint(level + line, reference)
        limit = sizing.frame_limit(fr, B, lam, D, f, Fifo(reference, line, level))
        limit += rng.choice([0, 0, Fraction(rng.randint(1, 8), 2) / f])
        S = sizing.min_fifo(fr, B, lam, D, f, line, level, limit)
        if S is None:
            size.skip()
        else:
            t = sizing.frame_limit(fr, B, lam, D, f, Fifo(S, line, level))
            less = sizing.frame_limit(fr, B, lam, D, f, Fifo(S - line, line, level))
            steps = steps_of(fr)
            run = machine(steps, level, S, line, make_supply(case, 0),
                          cap=math.ceil(limit * f) + 2)
            end = finish(run, steps)
            ok = (S % line == 0 and t is not None and t <= limit
                  and (less is None or less > limit) and not late(end, limit * f))
            size.add(ok, margin_of(end, limit * f), case=case, limit=limit, S=S)
        check_min_clock(rng, clock)
    return [size, clock]


def check_min_clock(rng, tally):
    """Records one case of min_clock in `tally`; returns None."""
    ops, a = draw_ops(rng), draw_array(rng)
    fr = sizing.frame(ops, a)
    line, level = draw_line_and_level(rng, fr)
    B = Fraction(rng.randint(1, 24), rng.randint(1, 4))
    lam = Fraction(rng.randint(0, 20), 4) / rng.randint(1, 4)
    D = Fraction(rng.randint(0, 6), rng.randint(1, 4))
    step = Fraction(1, rng.choice([1, 4, 10]))
    reference = step * rng.randint(1, 40)
    S = sizing.fifo_full_rate(fr, B, lam, D, reference, line, level) + line * rng.randint(0, 8)
    if rng.randint(0, 1):
        S = rng.randint(level + line, S)
    fifo = Fifo(S, line, level)
    limit = sizing.frame_limit(fr, B, lam, sizing.whole(D, reference), reference, fifo)
    if limit is None:
        tally.skip()
        return
    f = sizing.min_clock(ops, a, B, lam, D, fifo, limit, step)
    if f is None:
        tally.skip()
        return
    t = sizing.frame_limit(fr, B, lam, sizing.whole(D, f), f, fifo)
    less = None if f == step else sizing.frame_limit(fr, B, lam, sizing.whole(D, f - step),
                                                    f - step, fifo)
    steps = steps_of(fr)
    supply = Worst(B / f, lam * f, line, math.ceil(D * f))
    end = finish(machine(steps, level, S, line, supply, cap=math.ceil(limit * f) + 2), steps)
    ok = (f % step == 0 and t is not None and t <= limit and (less is None or less > limit)
          and not late(end, limit * f))
    tally.add(ok, margin_of(end, limit * f), ops=ops, array=a, line=line, level=level, B=B,
              lam=lam, D=D, S=S, limit=limit, step=step, f=f)


# ---------------------------------------------------------------- 14, 15: the class and late frames

def layer_counts(d, heads, mlp, T, form, k):
    """Returns (weights, MACs) of one layer of T tokens, matrix by matrix."""
    matrices = [(d, 3 * d), (d, d), (d, mlp), (mlp, d)]
    weights = sum(m * p for m, p in matrices)
    macs = sum(T * m * p for m, p in matrices)
    dh = d // heads
    if form == 'softmax':
        macs += heads * (T * dh * T + T * T * dh)
    else:
        macs += 2 * T * k * d
    return weights, macs


def check_class(rng, count):
    """Returns the tallies of crossover and deadline_tokens."""
    cross = Tally('14a', 'crossover: most tokens with weight time >= arithmetic time', 'tokens')
    most = Tally('14b', 'deadline_tokens: most tokens whose arithmetic fits', 'tokens')
    weak = weaknesses(('v', 'crossover with the attention term kappa left out'))
    for _ in range(count):
        heads = rng.randint(1, 4)
        d, mlp = heads * rng.randint(1, 6), rng.randint(1, 40)
        form = rng.choice(['softmax', 'window', 'linear'])
        k = d // heads if form == 'linear' else rng.randint(1, 30)
        wbytes, reads = rng.randint(1, 3), rng.randint(1, 3)
        B = Fraction(rng.randint(1, 40), rng.randint(1, 4))
        weights = layer_counts(d, heads, mlp, 1, form, k)[0]
        P = B * rng.randint(1, 250) / (wbytes * reads) * rng.choice([1, Fraction(4, 3)])
        a = Fraction(4 * d + 2 * mlp, d)
        got = sizing.crossover(d, a, wbytes, reads, P, B, form, k)
        weight_time = weights * wbytes * reads / B
        T = 0
        while layer_counts(d, heads, mlp, T + 1, form, k)[1] / P <= weight_time:
            T += 1
        cross.add(got == T, got - T, d=d, heads=heads, mlp=mlp, wbytes=wbytes, reads=reads,
                  P=P, B=B, form=form, k=k, got=got, truth=T)
        weak['v'].add(math.floor(wbytes * reads * P / B) != T)

        layers = rng.randint(1, 12)
        limit = Fraction(rng.randint(1, 400), 7) * layers * layer_counts(d, heads, mlp, 1, form, k)[1] / P
        got = sizing.deadline_tokens(d, a, layers, P, limit, form, k)
        T = 0
        while layers * layer_counts(d, heads, mlp, T + 1, form, k)[1] / P <= limit:
            T += 1
        most.add(got == T, got - T, d=d, heads=heads, mlp=mlp, layers=layers, P=P, limit=limit,
                 form=form, k=k, got=got, truth=T)
    return [cross, most] + list(weak.values())


def check_kappa(rng, count):
    """Returns the tally of the attention length that counts idle rows."""
    tally = Tally('14c', 'kappa in cycles, against the counted steps of attention')
    for i in range(count):
        form = ('softmax', 'window', 'linear')[i % 3]
        C, Ra = rng.randint(1, 8), rng.randint(1, 60)
        dh, window = C * rng.randint(1, 9), C * rng.randint(1, 9)
        T = window * rng.randint(1, 9)
        # The two products as (rows, inner length, columns), and how often.
        products, copies = {
            'softmax': ([(T, dh, T), (T, T, dh)], 1),
            'window': ([(window, dh, window), (window, window, dh)], T // window),
            'linear': ([(dh, T, dh), (T, dh, dh)], 1)}[form]
        cycles = copies * sum(len(chunks(n, Ra)) * m * len(chunks(p, C)) for n, m, p in products)
        busy = Fraction(T, len(chunks(T, Ra)))
        # At the rate of busy * C MACs per cycle these cycles are 2 T kappa dh MACs.
        real = cycles * busy * C / (2 * T * dh)
        k = sizing.kappa_array(form, T, dh, Ra, window)
        tally.add(k == real, k - real, form=form, C=C, Ra=Ra, dh=dh, window=window, tokens=T)
    return [tally]


def check_late(rng, count):
    """Returns the tallies of the lateness recursion."""
    follows = Tally('15a', 'eq:late  lateness = max(0, lateness + X - Lp)')
    recover = Tally('15b', 'on time again after ceil(eps / (Lp - X)) frames')
    weak = weaknesses(('u', 'floor instead of ceil for the frames after a disturbance'))
    for _ in range(count):
        Lp = Fraction(rng.randint(2, 30), rng.randint(1, 3))
        times = [Lp * Fraction(rng.randint(1, 16), 10) for _ in range(rng.randint(1, 20))]
        start = end = lateness = Fraction(0)
        ok = True
        for n, X in enumerate(times):
            start = max(n * Lp, end)
            ok = ok and start - n * Lp == lateness
            end = start + X
            lateness = max(0, lateness + X - Lp)
        ok = ok and max(len(times) * Lp, end) - len(times) * Lp == lateness
        follows.add(ok, None, Lp=Lp, times=times)

        X = Lp * Fraction(rng.randint(1, 19), 20)
        eps = (Lp - X) * rng.choice([Fraction(rng.randint(1, 40), 4), rng.randint(1, 8)])
        n, start = 0, eps
        while start > n * Lp:
            n += 1
            start = max(n * Lp, start + X)
        recover.add(n == ceil_div(eps, Lp - X), None, Lp=Lp, X=X, eps=eps, frames=n)
        weak['u'].add(n != math.floor(eps / (Lp - X)))
    return [follows, recover] + list(weak.values())


# ---------------------------------------------------------------- 16: monotonicity

def check_monotone(rng, count):
    """Returns the tally of the monotonicity of the machine."""
    tally = Tally('16', 'more supply, less latency, shorter steps or larger S: no end is later',
                  'cycles')
    for i in range(count):
        line = rng.choice([1, 2, 4, 8])
        steps = [(rng.choice([1, 1, 2, 5, 20]), draw_width(rng, True))
                 for _ in range(rng.randint(1, 12))]
        level = max(1, math.ceil(max(w for _, w in steps))) + rng.choice([0, 0, 5])
        S = level + line + rng.choice([0, 1, line, rng.randint(0, 30)])
        Dc = rng.choice([0, 1, 3, 6])
        period = draw_pattern(rng, line)
        seed, seed2 = draw_seed(rng), draw_seed(rng)
        better = ('supply', 'latency', 'steps', 'size')[i % 4]
        period2, steps2, S2, Dc2 = period, steps, S, Dc
        if better == 'supply':
            period2 = [r + line * rng.choice([0, 0, 1, 3]) for r in period]
        elif better == 'steps':
            steps2 = [(max(1, d - rng.choice([0, 0, 1, 4, 19])), w) for d, w in steps]
        elif better == 'size':
            S2 = S + rng.choice([1, line, rng.randint(1, 40)])
        slow = Pattern(period, Dc, random.Random(seed))
        fast = Pattern(period2, Dc2, random.Random(seed))
        if better == 'latency':
            # g'(t) is the larger of g(t) and another delay sequence.
            other = Delay(Dc, random.Random(seed2))
            fast.usable = lambda t, a=Delay(Dc, random.Random(seed)), b=other: max(a(t), b(t))
        first = machine(steps, level, S, line, slow).ends
        second = machine(steps2, level, S2, line, fast).ends
        ok = len(second) >= len(first) and all(y <= x for x, y in zip(first, second))
        margin = min((x - y for x, y in zip(first, second)), default=None)
        tally.add(ok, margin, better=better, steps=steps, level=level, line=line, S=S, Dc=Dc,
                  period=period, delay_seed=seed, faster_delay_seed=seed2, faster_steps=steps2,
                  faster_period=period2, faster_S=S2)
    return [tally]


# ---------------------------------------------------------------- main

CHECKS = [(check_counts, 4000), (check_drain, 8000), (check_supply, 4000),
          (check_bound, 24000), (check_closed, 8000), (check_rule, 9000),
          (check_fullmin, 9000), (check_critical, 4000), (check_clock, 4000),
          (check_recursion, 6000), (check_low, 8000), (check_live, 6000),
          (check_never_stop, 8000), (check_searches, 1500), (check_class, 4000), (check_kappa, 6000),
          (check_late, 8000), (check_monotone, 8000)]


def main():
    """Runs all checks and prints both parts; returns the exit status."""
    parser = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    parser.add_argument('--seed', type=int, default=1)
    parser.add_argument('--scale', type=int, default=1)
    args = parser.parse_args()
    results = []
    for check, count in CHECKS:
        rng = random.Random('%d %s' % (args.seed, check.__name__))
        results += check(rng, count * args.scale)
    print('seed %d, scale %d' % (args.seed, args.scale))
    print('Part 1: the formulas against the simulations')
    for result in results:
        if isinstance(result, Tally):
            result.report()
    print('Part 2: weakened formulas, each must be found false')
    for result in sorted((r for r in results if isinstance(r, Weak)), key=lambda r: r.label):
        result.report()
    passed = all(result.passed() for result in results)
    print('PASS' if passed else 'FAIL')
    return 0 if passed else 1


if __name__ == '__main__':
    raise SystemExit(main())

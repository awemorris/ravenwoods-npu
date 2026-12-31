#!/usr/bin/env python3
"""The small example of recursion (25), and checks of the cycle boundaries.

1. Prints the example table: four steps, two capacities.
2. Checks the condition for a loader that never stops when the space of a task
   that ends at e can be used by the loader from cycle e + v on.  Theorems 2
   and 3 are the case v = 1; for another v, R(A + D) becomes R(A + D + v - 1).
3. Checks the rule for D, D = ceil(f T) + v, with a memory bus in seconds,
   where T is the fixed time between the loader and the bus and between the bus
   and the use.  With one cycle less a violation is found.

Usage: cycle_boundary.py [--seed N] [--cases N].  All numbers are exact.
"""
import argparse
import math
import random
import sys
from fractions import Fraction as F


def recursion(steps, S, H, line, B, f, delta):
    """Equation (25).  Returns rows (x, Omega, omega) of the steps, omega before
    the step; Omega is None for a step that takes no bytes."""
    x, om, rows = F(0), 0, []
    for length, w in steps:
        Om = None
        if w > 0:
            Om = max([F(0)] + [y - F(o + S - line) / B for y, _, o in rows
                               if o + S - line < om + H])
            x = max(x, delta + F(om + H) / B + Om)
        x += F(length) / f
        rows.append((x, Om, om))
        om += w
    return rows


def closed(steps, S, H, r, g, v, horizon):
    """Loader that requests r(t) if it fits, and tasks as early as possible.

    r(t) is the amount that can be requested in cycle t, g(t) the last cycle
    whose requests can be used in cycle t.  Returns (ends, first stop or None,
    number of stops up to the end of the last task).
    """
    used, need, total = [0], [], 0
    for _, w in steps:
        need.append(total + H if w > 0 else 0)
        total += w
        used.append(total)
    need = [max(need[:k + 1]) for k in range(len(need))]
    need = [min(n, total) for n in need]
    q, ends, free_at, stops = [], [], 0, []
    for t in range(horizon):
        done = sum(1 for e in ends if e + v <= t)
        if done == len(steps):
            return ends, stops
        have = q[-1] if q else 0
        want = have + r(t)
        fit = used[done] + S
        if fit < want:
            stops.append(t)
        q.append(min(want, max(fit, have)))
        k = len(ends)
        if k < len(steps) and t >= free_at:
            arrived = q[g(t)] if g(t) >= 0 else 0
            if arrived >= need[k]:
                free_at = t + steps[k][0]
                ends.append(free_at)
    return None, stops


def table():
    steps = [(3, 0), (3, 0), (1, 3), (1, 3)]
    H, line, B, f = 3, 1, 1, 1
    delta = F(1)            # lambda = 0, D = 0, one cycle
    print('Example of (25): H = 3 bytes, lines of 1 byte, B = 1 byte per cycle,')
    print('lambda = D = 0, f = 1, so delta = 1 cycle')
    result = {}
    for S in (4, 8):
        rows = recursion(steps, S, H, line, B, f, delta)
        # A byte requested in one cycle can be used in the next.
        # The space of a step can be used from the cycle after its last one, v = 0.
        ends, stops = closed(steps, S, H, lambda t: 1, lambda t: t - 1, 0, 100)
        result[S] = (rows, ends, len(stops))
        print(' S = %d' % S)
        print('  step  cycles bytes | omega Omega  x | end in the simulation')
        for k, ((length, w), (x, Om, om)) in enumerate(zip(steps, rows)):
            print('  %4d  %6d %5d | %5s %5s %2s | %d'
                  % (k + 1, length, w, om, '-' if Om is None else Om, x, ends[k]))
        print('  cycles in which the loader stops: %d' % result[S][2])
        assert all(e <= x for e, (x, _, _) in zip(ends, rows))
    return result


def check_condition(rng, cases):
    """The least capacity without a stop, by simulation and by the formula."""
    bad, seen = 0, {}
    for _ in range(cases):
        n = rng.randint(1, 5)
        steps = [(rng.randint(1, 4), rng.choice([0, 1, 1, 2, 3])) for _ in range(n)]
        wmax = max(w for _, w in steps)
        H = wmax + rng.randint(0, 2)
        v = rng.randint(0, 3)
        lat = rng.randint(1, 4)
        supply = [rng.choice([0, 1, 1, 2]) for _ in range(400)]
        r = lambda t: supply[t]
        g = lambda t: t - lat
        R = [0]
        for a in supply:
            R.append(R[-1] + a)
        cum = lambda t: R[t + 1] if t >= 0 else 0      # requested by cycle t
        big = 10 ** 9
        ends, _ = closed(steps, big, H, r, g, v, 390)
        if ends is None:
            continue
        # First cycles in which the need of each task is there.
        total = sum(w for _, w in steps)
        used, need, hold = [0], [], 0
        for _, w in steps:
            if w > 0:
                hold = max(hold, min(used[-1] + H, total))
            need.append(hold)
            used.append(used[-1] + w)
        A = [next(t for t in range(390) if cum(g(t)) >= x) for x in need]
        least = 0
        for k in range(n):
            for j in range(k + 1):
                length = sum(d for d, _ in steps[j:k + 1])
                least = max(least, cum(A[j] + length + v - 1) - used[k])
        # The loader is watched through cycle e_n + v - 1.
        for S in {least, least - 1}:
            if S < max(x - u for x, u in zip(need, used)):
                continue
            run, stops = closed(steps, S, H, r, g, v, 390)
            ok = run is not None and (not stops) == (S >= least)
            seen[v] = seen.get(v, 0) + 1
            bad += not ok
    print('Condition with visibility v: %d comparisons (%s), %d wrong'
          % (sum(seen.values()), ', '.join('v = %d: %d' % i for i in sorted(seen.items())), bad))
    return bad == 0 and len(seen) == 4


def bus_run(steps, S, H, line, B, f, T1, T2, v):
    """A loader and an array in cycles with a bus in seconds.  End times."""
    total = sum(w for _, w in steps)
    lines = -(-total // line)
    used, need = [0], []
    for _, w in steps:
        need.append(min(used[-1] + H, total) if w > 0 else 0)
        used.append(used[-1] + w)
    sent, usable, bus = 0, [], F(0)
    ends, t, free_at = [], 0, 0
    while len(ends) < len(steps):
        done = sum(1 for e in ends if e + v <= t)
        while sent < lines and (sent + 1) * line <= used[done] + S:
            bus = max(bus, F(t) / f + T1) + F(line) / B
            usable.append(bus + T2)
            sent += 1
        k = len(ends)
        if t >= free_at:
            there = line * sum(1 for u in usable if u <= F(t) / f)
            if there >= need[k]:
                free_at = t + steps[k][0]
                ends.append(free_at)
        t += 1
        if t > 100000:
            raise RuntimeError('the machine hangs')
    return ends


def check_delay(rng, cases):
    bad, short, tight = 0, 0, 0
    for _ in range(cases):
        n = rng.randint(1, 6)
        steps = [(rng.randint(1, 4), rng.choice([0, 2, 5, 9])) for _ in range(n)]
        line = rng.choice([1, 2, 4])
        H = max(w for _, w in steps) + rng.randint(0, 3)
        S = H + line + rng.randint(0, 12)
        B, f = F(rng.randint(1, 24), rng.choice([1, 2, 3])), F(rng.randint(1, 3))
        T1, T2 = F(rng.randint(0, 9), 4), F(rng.randint(0, 9), 4)
        v = rng.randint(0, 2)
        lam = F(line) / B           # a line counts when it is complete
        ends = bus_run(steps, S, H, line, B, f, T1, T2, v)
        for cut in (0, 1):
            D = math.ceil(f * (T1 + T2)) + v - cut
            delta = lam + (D + 1) / f
            rows = recursion(steps, S, H, line, B, f, delta)
            late = any(F(e) / f > x for e, (x, _, _) in zip(ends, rows))
            if cut:
                short += late
            else:
                bad += late
                tight += F(ends[-1]) / f == rows[-1][0]
    print('D = ceil(f T) + v: %d cases, %d later than the limit, %d equal to it'
          % (cases, bad, tight))
    print('  with one cycle less: %d later than the limit' % short)
    return bad == 0 and short > 0


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--seed', type=int, default=1)
    ap.add_argument('--cases', type=int, default=20000)
    args = ap.parse_args()
    rng = random.Random(args.seed)
    table()
    ok = check_condition(rng, args.cases)
    ok = check_delay(rng, args.cases) and ok
    print('PASS' if ok else 'FAIL')
    return 0 if ok else 1


if __name__ == '__main__':
    sys.exit(main())

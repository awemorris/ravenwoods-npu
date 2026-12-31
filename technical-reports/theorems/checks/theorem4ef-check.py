#!/usr/bin/env python3
"""Checks of theorems 4E and 4F and of the splitting lemma.

4E: a task needs `nu[k]` words delivered to start and leaves `rho[k]` words
    released when it ends; storage is reserved when a read is issued (q) and
    the words are usable when they are delivered (a, a <= q).
4F: the loader stops issuing when the storage is fully reserved.
"""
import random

H = 400

def arrivals(rng):
    """r[t]: words the memory can issue in cycle t; g(t) <= t: issued by g(t) is delivered by t."""
    r = [rng.choice([0, 0, 1, 2, 4]) for _ in range(H)]
    g, x = [], -1
    lag = rng.randint(0, 5)
    for t in range(H):
        x = max(x, t - lag - rng.randint(0, 2)); g.append(min(x, t))
    return r, g

def at(q, i): return q[i] if i >= 0 else 0

def opened(r, g):
    q, c = [], 0
    for x in r: c += x; q.append(c)
    return q, [at(q, g[t]) for t in range(H)]

def tasks(rng, top):
    n = rng.randint(1, top); d = [rng.randint(1, 5) for _ in range(n)]
    nu, rho, a, b = [], [], 0, 0
    for _ in range(n):
        a += rng.choice([0, 1, 2, 3, 5]); nu.append(a)
        b = max(b, a - rng.choice([0, 0, 1, 3, 6])); rho.append(b)
    return n, d, nu, rho

def greedy(d, nu, a):
    e, ends = 0, []
    for x, y in zip(d, nu):
        while a[e] < y: e += 1
        e += x; ends.append(e)
    return ends

def released(rho, ends, t):
    return max([0] + [p for p, e in zip(rho, ends) if e < t])

def need(n, d, nu, rho, q, a):
    best = 0
    for j in range(n):
        e = next(t for t in range(H) if a[t] >= nu[j])
        for k in range(j, n):
            e += d[k]; best = max(best, q[e] - (rho[k-1] if k else 0))
    return best

def closed(d, nu, rho, r, g, S):
    """Cycle-by-cycle machine with a loader that stops.  Returns ends, issued, first stop."""
    q, ends, k, free, end, stop = [], [], 0, 0, 0, None
    n = len(d)
    for t in range(H):
        cap = released(rho, ends, t) + S
        want = at(q, t - 1) + r[t]
        if want > cap and stop is None: stop = t
        q.append(min(want, cap))
        a = at(q, g[t])
        if k < n and t >= end and a >= nu[k]:
            end = t + d[k]; ends.append(end); k += 1
    return ends, q, stop

rng = random.Random(41); c = dict(e=0, late=0, never=0, stops=0, mono=0, live=0, dead=0, split=0)
for _ in range(4000):
    n, d, nu, rho = tasks(rng, 9); r, g = arrivals(rng); q, a = opened(r, g)
    if a[H - 100] < nu[-1]: continue
    ends = greedy(d, nu, a); m = need(n, d, nu, rho, q, a)
    big = max(q[t] - released(rho, ends, t) for t in range(ends[-1] + 1))
    assert max(big, 0) == m; c['e'] += 1
    # any later schedule needs at least as much
    e, late = 0, []
    for x, y in zip(d, nu):
        while a[e] < y: e += 1
        e += rng.randint(0, 3) + x; late.append(e)
    assert max(q[t] - released(rho, late, t) for t in range(late[-1] + 1)) >= m or m == 0; c['late'] += 1
    least = max(y - (rho[k-1] if k else 0) for k, y in enumerate(nu))
    prev = None
    for S in range(0, m + 3):
        ce, cq, stop = closed(d, nu, rho, r, g, S)
        done = len(ce) == n
        # the loader never stops up to the last end  <=>  S >= need
        if S >= m:
            assert done and ce == ends and (stop is None or stop > ends[-1]); c['never'] += 1
        else:
            assert stop is not None and stop <= ends[-1]; c['stops'] += 1
        # the run completes  <=>  one task fits
        if S >= least and sum(r[H//2:]) > nu[-1] + 50 and done: c['live'] += 1
        if S < least: assert not done; c['dead'] += 1
        assert done == (S >= least)
        assert all(x >= y for x, y in zip(ce, ends))
        if prev is not None:
            assert len(ce) >= len(prev) and all(x <= y for x, y in zip(ce, prev)); c['mono'] += 1
        prev = ce

# splitting a task never needs more storage (release = weight of the task)
for _ in range(3000):
    r, g = arrivals(rng); q, a = opened(r, g)
    fine = [[(rng.choice([0, 1, 2, 3]), rng.randint(1, 3)) for _ in range(rng.randint(1, 4))] for _ in range(rng.randint(1, 5))]
    def total(xs):
        out, s = [], 0
        for x in xs: s += x; out.append(s)
        return out
    wc = [sum(w for w, _ in p) for p in fine]; dc = [sum(x for _, x in p) for p in fine]
    wf = [w for p in fine for w, _ in p]; df = [x for p in fine for _, x in p]
    if a[H - 100] < sum(wc): continue
    assert need(len(wf), df, total(wf), total(wf), q, a) <= need(len(wc), dc, total(wc), total(wc), q, a); c['split'] += 1
print(c, "mismatch 0")

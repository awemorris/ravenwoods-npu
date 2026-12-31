#!/usr/bin/env python3
"""Check of the clocked form of theorem 4: whole tasks, integer cycles, any arrival pattern."""
import random
from fractions import Fraction as F

def setup(rng, small):
    n = rng.randint(1, 4 if small else 12)
    w = [rng.choice([0, 1, 2, 3, 5]) for _ in range(n)]
    d = [rng.randint(1, 3 if small else 6) for _ in range(n)]
    a, total = [], 0                                  # a[t]: words that arrived by cycle t
    while total < sum(w) or len(a) < 200:
        total += rng.choice([0, 0, 1, 2, 4]); a.append(total)
    return n, w, d, a

def formula(n, w, d, a):
    """max over j <= k of a(A_j + D_j..k) - omega_(k-1)."""
    om = [0]
    for x in w: om.append(om[-1] + x)
    best = 0
    for j in range(1, n + 1):
        e = next(t for t in range(len(a)) if a[t] >= om[j])
        for k in range(j, n + 1):
            e += d[k-1]; best = max(best, a[e] - om[k-1])
    return best

def occupancy(w, a, ends):
    """The largest storage in use, looked at in every cycle up to the last end."""
    big = 0
    for t in range(ends[-1] + 1):
        big = max(big, a[t] - sum(x for x, e in zip(w, ends) if e < t))
    return big

def greedy(w, d, a):
    e, om, ends = 0, 0, []
    for x, y in zip(w, d):
        om += x
        while a[e] < om: e += 1
        e += y; ends.append(e)
    return ends

def every(w, d, a, slack):
    """All schedules whose tasks start at most `slack` cycles later than they could."""
    out = [(0, 0, [])]
    for x, y in zip(w, d):
        new = []
        for e, om, ends in out:
            s = e
            while a[s] < om + x: s += 1
            for z in range(slack + 1): new.append((s + z + y, om + x, ends + [s + z + y]))
        out = new
    return [o[2] for o in out]

rng = random.Random(4); g = b = s = 0
for _ in range(3000):
    n, w, d, a = setup(rng, False)
    assert occupancy(w, a, greedy(w, d, a)) == formula(n, w, d, a); g += 1
for _ in range(400):
    n, w, d, a = setup(rng, True); need = formula(n, w, d, a)
    for ends in every(w, d, a, 3):
        assert occupancy(w, a, ends) >= need; b += 1
for _ in range(1500):                                 # the two-sided bound against the continuous form
    n = rng.randint(1, 12); w = [rng.choice([0, 1, 2, 3, 5]) for _ in range(n)]
    d = [rng.randint(1, 6) for _ in range(n)]; B = F(rng.randint(1, 9), rng.randint(1, 4))
    lam, beta = F(rng.randint(0, 6)), F(rng.randint(0, 6)); a = []
    for t in range(400):
        x = B * t + F(rng.randint(-8, 8), 8) * (lam if rng.random() < .5 else beta)
        a.append(max(a[-1] if a else F(0), min(max(x, B * t - lam), B * t + beta)))
    if a[-1] < sum(w): continue
    cont = max([F(0)] + [B * sum(d[j:k]) - sum(w[j:k]) for j in range(n) for k in range(j + 1, n + 1)])
    got = formula(n, w, d, a)
    assert cont - lam - beta <= got <= cont + 2 * max(w) + lam + beta + B; s += 1
print("greedy = formula", g, "; no schedule beats it", b, "; two-sided bound", s, "; mismatch 0")

#!/usr/bin/env python3
"""Exact (rational) check of theorem 4: an event-driven greedy run against the closed forms."""
import random
from fractions import Fraction as F

def greedy(W, O, B, P, frames):
    """Run at full speed while weights wait; return (largest wait, finish time of each process)."""
    t = q = big = F(0)
    ends = []
    for _ in range(frames):
        for w, o in zip(W, O):
            left = F(1)                       # the part of this process still to do
            while left > 0:
                if o == 0 and q > 0:          # no arithmetic: the waiting weights go at once
                    d = min(left, q / w); q -= d * w; left -= d; continue
                if q == 0 and w * P >= B * o: # the arrival is the limit; nothing waits
                    t += left * w / B; left = F(0); continue
                rate = P / o                  # full speed, in processes per second
                dq = B - w * rate
                dt = left / rate
                if dq < 0: dt = min(dt, q / -dq)
                t += dt; q += dq * dt; left -= rate * dt
                big = max(big, q)
            ends.append(t)
    return big, ends

def need(W, O, B, P, frames, stop=None):
    """max over intervals of (B*o - P*w)/P, the storage that the theorem asks for."""
    g = low = best = F(0)
    for _ in range(frames):
        for w, o in zip(W, O):
            g += B * o - P * w; low = min(low, g); best = max(best, g - low)
        if stop is not None and best > stop * P: break
    return best / P

def finite(W, O, S):
    """The supremum from one frame's worth of intervals and the average; None is infinity."""
    n = len(W); best = F(sum(O), sum(W))
    for j in range(n):
        w = o = 0
        for k in range(j, j + n - 1):
            w += W[k % n]; o += O[k % n]
            if w + S == 0:
                if o: return None
            else: best = max(best, F(o) / (w + S))
    return best

random.seed(4); runs = tau = tight = infinite = 0
for case in range(2000):
    n = random.randint(1, 6)
    W = [random.choice([0, 0, 1, 2, 3, 7]) for _ in range(n)]
    O = [random.choice([0, 1, 2, 5, 11]) for _ in range(n)]
    W = [w if w or o else 1 for w, o in zip(W, O)]
    if sum(W) == 0 or sum(O) == 0: continue
    B = F(random.randint(1, 5)); S = F(random.randint(0, 12), 2)
    sup = finite(W, O, S)
    if sup is None: infinite += 1; continue
    P = B * sup                               # exactly at the bound
    big, ends = greedy(W, O, B, P, 6)
    assert big == need(W, O, B, P, 6) and big <= S, (W, O, B, S)
    w = 0; k = 0                              # every frame ends by nL + S/B
    for f in range(6):
        for i in range(n):
            w += W[i]; assert w / B <= ends[k] <= (w + S) / B; k += 1
    # the closed form of the finish time: tau(s) = max_r [w(r)/B + (o(s)-o(r))/P]
    cw, co = [F(0)], [F(0)]
    for f in range(6):
        for i in range(n): cw.append(cw[-1] + W[i]); co.append(co[-1] + O[i])
    for s in range(1, len(cw)):
        assert ends[s-1] == max(cw[r] / B + (co[s] - co[r]) / P for r in range(s + 1)); tau += 1
    less = P * F(99, 100)                     # 1 % less must overflow in the long run
    assert need(W, O, B, less, 5000, S) > S; tight += 1; runs += 1
print("cases", runs, "finish times", tau, "1% less overflows", tight, "infinite (S=0, W=0)", infinite, "mismatch 0")

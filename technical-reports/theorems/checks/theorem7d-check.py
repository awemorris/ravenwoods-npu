#!/usr/bin/python3
"""A random check of the proposed theorem 7D (the discrete form of the FIFO theorem).

The machine is the one of theorem 4F: tasks k = 0 .. n-1 with durations d[k]; task k starts when the task
before it has ended and nu[k] words are delivered; when it ends, rho[k] words are released.  The loader issues
q(t) = min(q(t-1) + r[t], released(t) + S), q(-1) = I0; delivered a(t) = q(g(t)), -1 <= g(t) <= t.
The schedule without bubbles is s[0] = s0, s[k+1] = s[k] + d[k].

Claim: every task starts at s[k]  <=>  for every k,  nu[k] <= I0 + R(g(s[k]))  and, for every cycle
0 <= u <= g(s[k]),  nu[k] - rho[last task that ends before u on the schedule] <= S + R(g(s[k])) - R(u).
"""
import random

H = 260

def R_of(r):
    out, c = [], 0
    for x in r:
        c += x; out.append(c)
    return lambda t: out[t] if t >= 0 else 0

def machine(d, nu, rho, r, g, S, I0, s0):
    """returns the starts"""
    q, ends, starts, k, end = [], [], [], 0, s0
    n = len(d)
    for t in range(H):
        rel = max([0] + [p for p, e in zip(rho, ends) if e < t])
        q.append(min((q[t - 1] if t else I0) + r[t], rel + S))
        a = q[g[t]] if g[t] >= 0 else I0
        if k < n and t >= end and a >= nu[k]:
            starts.append(t); end = t + d[k]; ends.append(end); k += 1
    return starts

def claim(d, nu, rho, r, g, S, I0, s0):
    R = R_of(r)
    s, t = [], s0
    for x in d:
        s.append(t); t += x
    sched_end = [a + b for a, b in zip(s, d)]
    for k in range(len(d)):
        gk = g[s[k]]
        if nu[k] > I0 + R(gk):
            return False
        for u in range(0, gk + 1):
            rel = max([0] + [p for p, e in zip(rho, sched_end) if e < u])
            if nu[k] - rel > S + R(gk) - R(u):
                return False
    return True, s

rng = random.Random(7)
cnt = dict(on_time=0, late=0, bad=0, first_only=0, second_only=0)
for it in range(60000):
    n = rng.randint(1, 8)
    d = [rng.randint(1, 5) for _ in range(n)]
    nu, rho, a, b = [], [], 0, 0
    for _ in range(n):
        a += rng.choice([0, 1, 2, 3, 5]); nu.append(a)
        b = max(b, a - rng.choice([0, 0, 1, 3, 6])); rho.append(b)
    hi = rng.choice([1, 2, 4, 8])
    r = [rng.choice([0, 1, hi]) for _ in range(H)]
    g, x, lag = [], -1, rng.randint(0, 4)
    for t in range(H):
        x = max(x, t - lag - rng.randint(0, 2)); g.append(min(x, t))
    S = rng.randint(1, 14)
    I0 = rng.randint(0, min(S, 6))
    s0 = rng.randint(0, 12)
    if s0 + sum(d) >= H - 2:
        continue
    starts = machine(d, nu, rho, r, g, S, I0, s0)
    c = claim(d, nu, rho, r, g, S, I0, s0)
    want = c[1] if c else None
    on_time = c is not False and starts == want
    really = len(starts) == len(d) and all(starts[k] == s0 + sum(d[:k]) for k in range(len(d)))
    if bool(c) != really:
        cnt['bad'] += 1
        if cnt['bad'] <= 3:
            print('MISMATCH', dict(d=d, nu=nu, rho=rho, S=S, I0=I0, s0=s0, starts=starts, claim=bool(c)))
    cnt['on_time' if really else 'late'] += 1
print(cnt)
print('PASS' if cnt['bad'] == 0 and cnt['on_time'] > 500 and cnt['late'] > 500 else 'FAIL')

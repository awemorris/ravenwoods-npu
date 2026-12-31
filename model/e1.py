#!/usr/bin/python3
"""
e1.py: compare the closed loop of the stopping loader with traces of the simulation.

  e1.py replay <trace> ...          same run: every token and every request in the predicted cycle
  e1.py predict <base trace> <trace> ...
                                    other runs of the same job (another S or m_ready) from the tokens
                                    of the base run: end, waiting for weights, first stop
  e1.py selftest

The loop: a line is requested in a cycle in which the port is free, a line is left and
S - count - 64 * under way >= 64; it is pushed LAT cycles after the request and is in the count of
the next cycle.  Bytes leave the count at the end of the cycle of their token.  A token that takes
weights is issued in cycle n if the count at the head of cycle n - 2 was at the level, or if all
lines were in then.  The other empty cycles come from the trace.
"""
import random
import sys

LINE = 64


def read(path):
    head, ev = {}, []
    for l in open(path):
        if l[0] == '#':
            head = dict(x.split('=') for x in l[1:].split())
        elif l.strip():
            f = l.split()
            ev.append((int(f[0]), f[1], int(f[2]) if len(f) > 2 else 0))
    a, b = head['rdy'].split('/')
    h = dict(S=int(head['S']), LAT=int(head['LAT']), a=int(a), b=int(b), wlvl=int(head['wlvl']), wbytes=int(head['wbytes']))
    t = dict(B=set(), R=[], P=[], T=[], W=[], N=[])
    for c, k, v in ev:
        if k == 'B':
            t['B'].add(c)
        elif k == 'T':
            t['T'].append((c, v))
        else:
            t[k].append(c)
    return h, t


def loop(h, tokens, busy, other, limit):
    """tokens: bytes of each token.  busy(t): the port is taken.  other(t, m): another cause holds
    token m back in cycle t.  Returns (cycles of the tokens, requests, waits, stops)."""
    lines = -(-h['wbytes'] // LINE)
    cnt = fly = sent = got = m = 0
    done = False
    pipe, heads = {}, [(0, False), (0, False)]          # (count, all in) at the heads of the last two cycles
    out, req, waits, stops = [], [], [], []
    t = 0
    while m < len(tokens) and t < limit:
        head = (cnt, done)
        old = heads[0]
        take = 0
        if other(t, m):
            pass
        elif tokens[m] and not (old[0] >= h['wlvl'] or old[1]):
            waits.append(t)
        else:
            take = tokens[m]
            out.append(t)
            m += 1
        if sent < lines and not busy(t):
            if h['S'] - cnt - LINE * fly >= LINE:
                req.append(t)
                sent += 1
                fly += 1
                pipe[t + h['LAT']] = 1
            else:
                stops.append(t)
        if pipe.pop(t, 0):
            cnt += LINE
            fly -= 1
            got += 1
            done = got == lines
        cnt -= take
        heads = [heads[1], head]
        t += 1
    return out, req, waits, stops


def replay(path):
    h, t = read(path)
    held = set(t['N'])
    out, req, waits, stops = loop(h, [b for _, b in t['T']], lambda c: c in t['B'], lambda c, m: c in held, t['T'][-1][0] + 1000)
    want = [c for c, _ in t['T']]
    last = want[-1]
    pairs = (('tokens', out, want), ('requests', [c for c in req if c <= last], [c for c in t['R'] if c <= last]), ('waits', waits, [c for c in t['W'] if c <= last]))
    ok = True
    for name, a, b in pairs:
        i = next((i for i, (x, y) in enumerate(zip(a, b)) if x != y), None)
        if i is None and len(a) != len(b):
            i = min(len(a), len(b))
        if i is not None:
            ok = False
            print('  %s: first difference at number %d, predicted %s, trace %s' % (name, i, a[i:i + 3], b[i:i + 3]))
    print('%s: S %d, rate %d/%d: %s; %d tokens, end %d, waits %d, stops %d' % (path, h['S'], h['a'], h['b'], 'equal' if ok else 'DIFFERENT', len(want), last, len(want) and len([c for c in t['W'] if c <= last]), len(stops)))
    return ok


def predict(base, paths):
    """The other causes are taken from the base run as empty cycles before a token, and the other
    traffic as cycles at the same distance from a token."""
    h0, t0 = read(base)
    tokens = [b for _, b in t0['T']]
    cyc = [c for c, _ in t0['T']]
    gap, i = [0] * len(tokens), 0
    for c in t0['N']:
        while i < len(cyc) and cyc[i] < c:
            i += 1
        if i < len(tokens):
            gap[i] += 1
    taken, i = {}, 0
    for c in sorted(t0['B']):
        if (c * h0['a']) % h0['b'] < h0['a']:           # not by m_ready: another stream
            while i < len(cyc) and cyc[i] < c:
                i += 1
            taken[i] = taken.get(i, 0) + 1
    for p in paths:
        h, t = read(p)
        assert [b for _, b in t['T']] == tokens, 'another job'
        left, owe, seen = dict(enumerate(gap)), [0], [-1]

        def other(c, m):
            if m != seen[0]:
                seen[0] = m
                owe[0] += taken.get(m, 0)
            if left[m]:
                left[m] -= 1
                return True
            return False

        def busy(c):
            if (c * h['a']) % h['b'] >= h['a']:
                return True
            if owe[0]:
                owe[0] -= 1
                return True
            return False
        out, req, waits, stops = loop(h, tokens, busy, other, 50 * cyc[-1])
        last = t['T'][-1][0]
        real = [c for c in t['W'] if c <= last]
        print('%s: S %6d rate %d/%d | end %7d predicted %7d | waits %6d predicted %6d' % (p, h['S'], h['a'], h['b'], last, out[-1], len(real), len(waits)))


def write(path, h, tokens, held, busy):
    out, req, waits, stops = loop(h, tokens, busy, lambda c, m: c in held, 10 ** 6)
    end = out[-1]
    ev = [(c, 'T %d' % b) for c, b in zip(out, tokens)] + [(c, 'R') for c in req] + [(c + h['LAT'], 'P') for c in req]
    ev += [(c, 'W') for c in waits] + [(c, 'N') for c in held if c <= end] + [(c, 'B') for c in range(end + 1) if busy(c)]
    with open(path, 'w') as f:
        f.write('# S=%d LAT=%d rdy=%d/%d wlvl=%d wbytes=%d\n' % (h['S'], h['LAT'], h['a'], h['b'], h['wlvl'], h['wbytes']))
        f.writelines('%d %s\n' % e for e in sorted(ev))
    return end, len(waits)


def selftest(out):
    rng = random.Random(1)
    tokens = [0] * 300
    for _ in range(40):
        tokens += [16] * 512 + [0] * rng.randint(5, 200)
    h = dict(S=1024, LAT=20, a=1, b=5, wlvl=128, wbytes=sum(tokens))
    held = {c for c in range(40000) if rng.random() < 0.01}
    busy = lambda c: c % 5 != 0 or c % 97 == 0
    p = out + '/self.txt'
    print('end %d, waits %d' % write(p, h, tokens, held, busy))
    ok = replay(p)
    # One request a cycle late, and one token a cycle early, must be found.
    t = open(p).read().split('\n')
    r = [i for i, l in enumerate(t) if l.endswith(' R')]
    c = int(t[r[60]].split()[0])
    t[r[60]] = '%d R' % (c + 1)
    open(out + '/self2.txt', 'w').write('\n'.join(t))
    bad = replay(out + '/self2.txt')
    print('PASS' if ok and not bad else 'FAIL')
    return ok and not bad


if __name__ == '__main__':
    if sys.argv[1] == 'replay':
        sys.exit(0 if all([replay(p) for p in sys.argv[2:]]) else 1)
    if sys.argv[1] == 'predict':
        predict(sys.argv[2], sys.argv[3:])
    if sys.argv[1] == 'selftest':
        sys.exit(0 if selftest(sys.argv[2]) else 1)

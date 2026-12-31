#!/usr/bin/env python3
"""Sizing calculator for a row/column matrix array that streams its weights through a FIFO.

Units are bytes, seconds and Hz; "cycles" are array cycles; rates are bytes/s.
All quantities are int or fractions.Fraction; no float is used anywhere.
Every division that gives a count is rounded up (ceil).  In print, upper bounds
on time, loads and needed rates are rounded up in the last digit; lower bounds
on time, the time available and guaranteed rates are rounded down.

Symbols: Ra rows and C columns of the array, U output-unit slots per cycle,
f clock, L deadline (`deadline`), T number of tokens (`tokens`), K layers
(`layers`), B guaranteed rate, lam supply latency, D issue-to-use latency (a
whole number of array cycles, see `whole`), S FIFO size, W weight bytes of one
frame.
"""
import math
from collections import deque, namedtuple
from fractions import Fraction

# kind 'mat': n rows of tokens, inner length m, p outputs, `copies` heads,
# wbytes per weight (0 = the column operand comes from on-chip memory).
# kind 'end': n values for the output units only, wbytes = total weight bytes.
# kind 'wait': n cycles in which the array waits (used for divisions only).
Op = namedtuple('Op', 'name kind n m p copies wbytes slots')
Array = namedtuple('Array', 'Ra C U f tail replay')
Fifo = namedtuple('Fifo', 'S line level')
# time_losses: (period, loss, count), at most `count` events ahead of the average;
# data_losses: (bytes, loss, count), count 1 if the page stays open while the reads
# pause and 2 if it may be closed; others: (rate, burst).  A page is a whole number of lines.
Memory = namedtuple('Memory', 'peak time_losses data_losses others latency')


def ceil_div(a, b):
    """Returns ceil(a / b), exact."""
    return math.ceil(Fraction(a) / b)


def whole(D, f):
    """Returns D rounded up to a whole number of cycles of the clock f, in seconds."""
    return ceil_div(D * f, 1) / Fraction(f)


def matmul(name, n, m, p, copies=1, wbytes=0, slots=1):
    """Returns a matrix operation (exact description)."""
    return Op(name, 'mat', n, m, p, copies, wbytes, slots)


def endop(name, values, slots=1, wbytes=0):
    """Returns an operation of the output units only (exact description)."""
    return Op(name, 'end', values, 0, 0, 1, wbytes, slots)


# ---------------------------------------------------------------- supply

def supply(mem, line):
    """Returns (B, lam): a lower bound on the rate and an upper bound on the latency."""
    u = sum(Fraction(loss) / period for period, loss, _ in mem.time_losses)
    c = Fraction(1) / mem.peak + sum(Fraction(loss) / size for size, loss, _ in mem.data_losses)
    L = (Fraction(line) / mem.peak
         + sum(count * loss for _, loss, count in mem.time_losses)
         + sum(count * loss for _, loss, count in mem.data_losses))
    if u >= 1:
        raise ValueError('time losses leave no bandwidth')
    B1, lam1 = (1 - u) / c, L / (1 - u)
    B = B1 - sum(rate for rate, _ in mem.others)
    if B <= 0:
        raise ValueError('other traffic leaves no bandwidth')
    return B, (B1 * lam1 + sum(burst for _, burst in mem.others)) / B


# ---------------------------------------------------------------- schedule

def passes(op, a):
    """Returns (F, G, z, length) of a matrix operation, exact."""
    F, G = ceil_div(op.n, a.Ra), ceil_div(op.p, a.C)
    z = ceil_div(min(op.n, a.Ra) * min(op.p, a.C) * op.slots, a.U)
    return F, G, z, max(op.m, z)


def blocks(op, a):
    """Returns the run-length list of (cycles, weight bytes per cycle); an upper bound."""
    if op.kind == 'wait':
        return [(op.n, 0)]
    if op.kind == 'end':
        t = ceil_div(op.n * op.slots, a.U)
        return [(t, Fraction(op.wbytes, t)), (a.tail, 0)]
    F, G, z, length = passes(op, a)
    out = []
    if not op.wbytes:
        out.append((op.copies * F * G * length, 0))
    else:
        first = [(op.m, a.C * op.wbytes), (length - op.m, 0)]
        if a.replay:
            group = first + ([((F - 1) * length, 0)] if F > 1 else [])
        else:
            group = first * F
        out = [b for b in group if b[0]] * (op.copies * G)
    out.append((z + a.tail, 0))
    return out


def totals(op, a):
    """Returns cycles, weight bytes (upper bounds) and MACs (exact) of one operation."""
    bl = blocks(op, a)
    return {'cycles': sum(n for n, _ in bl),
            'bytes': int(sum(n * w for n, w in bl)),
            'macs': op.n * op.m * op.p * op.copies if op.kind == 'mat' else 0}


def frame(ops, a):
    """Returns the flat list of (cycles, bytes per cycle, operation index); an upper bound."""
    return [(n, w, i) for i, op in enumerate(ops) for n, w in blocks(op, a) if n]


def frame_cycles(fr):
    """Returns the number of array cycles of a frame."""
    return sum(n for n, _, _ in fr)


def frame_bytes(fr):
    """Returns the weight bytes of a frame."""
    q = math.lcm(*{w.denominator for _, w, _ in fr})
    return Fraction(sum(n * w.numerator * (q // w.denominator) for n, w, _ in fr), q)


def max_width(fr):
    """Returns the largest number of bytes one cycle takes."""
    return max(w for _, w in {(0, w) for _, w, _ in fr})


def with_level(fifo, fr):
    """Returns fifo with its level raised to the largest step, H >= w*."""
    return fifo._replace(level=max(fifo.level, math.ceil(max_width(fr))))


# ---------------------------------------------------------------- frame time
# The frame is evaluated in integers: time in ticks of 1/Z s, bytes in 1/Q.

Grid = namedtuple('Grid', 'Z Q cyc unit blocks')


def grid(fr, B, f, times=(), amounts=()):
    """Returns the frame on an integer time grid (exact); `cyc` and `unit` are
    the ticks of one cycle and of 1/Q byte at rate B."""
    Q = math.lcm(*{w.denominator for _, w, _ in fr}, *{Fraction(v).denominator for v in amounts})
    cyc = 1 / Fraction(f)
    unit = Fraction(1, Q) / B
    Z = math.lcm(cyc.denominator, unit.denominator, *{Fraction(t).denominator for t in times})
    return Grid(Z, Q, int(cyc * Z), int(unit * Z),
                [(n, w.numerator * (Q // w.denominator)) for n, w, _ in fr])


def frame_limit(fr, B, lam, D, f, fifo, prefill=0):
    """Returns the upper bound of the recursion on the frame time, step by step,
    or None if S < H + line.  An earlier step counts only if a step needs bytes
    beyond the space that it frees."""
    if fifo.S < fifo.level + fifo.line:
        return None
    La = lam + D + 1 / Fraction(f)
    g = grid(fr, B, f, times=(La,), amounts=(prefill,))
    tc, a = g.cyc, int(La * g.Z)
    per_byte = g.Q * g.unit
    lvl, room = fifo.level * per_byte, (fifo.S - fifo.line) * per_byte
    x, om, M = 0, 0, int(-Fraction(prefill) * per_byte)
    ends = deque()                 # (delivery ticks up to the space of a step, lost time)
    for n, ws in g.blocks:
        if not ws:
            x += n * tc            # the last of them frees the same space latest
            ends.append((om + room, x - om - room))
            continue
        w = ws * g.unit
        for _ in range(n):
            need = om + lvl
            while ends and ends[0][0] < need:
                M = max(M, ends.popleft()[1])
            x = max(x, a + need + M) + tc
            ends.append((om + room, x - om - room))
            om += w
    return Fraction(x, g.Z)


def frame_time(fr, B, lam, D, f, fifo, prefill=0):
    """Returns the simpler, never smaller bound that counts every earlier step,
    or None if the FIFO is too small to run at the full rate (S0 < B/f).  Only
    the first and the last of equal steps are evaluated."""
    La = lam + D + 1 / Fraction(f)
    room = fifo.S - fifo.line
    if room - fifo.level - max_width(fr) < B * La:
        return None
    g = grid(fr, B, f, times=(La,), amounts=(prefill,))
    tc, a = g.cyc, int(La * g.Z)
    per_byte = g.Q * g.unit
    lvl, room = fifo.level * per_byte, room * per_byte
    x, om, M = 0, 0, int(-Fraction(prefill) * per_byte)   # om: delivery ticks of consumed bytes
    for n, ws in g.blocks:
        if not ws:
            x += n * tc
            M = max(M, x - om - room)
            continue
        w = ws * g.unit
        y = max(x, a + om + lvl + M) + tc
        M = max(M, y - om - room)
        if n > 1:
            last = om + (n - 1) * w
            x = max(y + (n - 1) * tc, a + last + lvl + M + tc)
            M = max(M, x - last - room)
        else:
            x = y
        om += n * w
    return Fraction(x, g.Z)


def frame_time_low(fr, Bhi, burst, D, f, fifo):
    """Returns a lower bound on the frame time for any supply that delivers at
    most Bhi*dt + burst bytes in any window dt."""
    g = grid(fr, Bhi, f, times=(D,))
    tc, d = g.cyc, int(D * g.Z)
    per_byte = g.Q * g.unit
    lvl, size, extra = fifo.level * per_byte, fifo.S * per_byte, burst * per_byte
    total = sum(n * ws for n, ws in g.blocks) * g.unit
    x, om, M = 0, 0, None

    def arrival(consumed):
        need = min(consumed + lvl, total) - extra
        return d - tc + need if M is None else max(d - tc, M) + need

    def lift(value):
        return value if M is None else max(M, value)

    for n, ws in g.blocks:
        if not ws:
            x += n * tc
            M = lift(x - om - size)
            continue
        w = ws * g.unit
        y = max(x, arrival(om)) + tc
        M = lift(y - om - size)
        if n > 1:
            last = om + (n - 1) * w
            x = max(y + (n - 1) * tc, arrival(last) + tc)
            M = lift(x - last - size)
        else:
            x = y
        om += n * w
    return Fraction(x, g.Z)


def slack0(B, lam, D, fifo, wmax):
    """Returns the usable FIFO S0 in bytes (exact; may be negative)."""
    return fifo.S - fifo.line - fifo.level - wmax - B * (lam + D)


def closed_bound(fr, B, lam, D, f, fifo):
    """Returns (total, excess): an upper bound on the frame time in closed form;
    it applies only where frame_time is not None."""
    wmax = max_width(fr)
    penalty = slack0(B, lam, D, fifo, wmax) / B - 1 / Fraction(f)
    g = grid(fr, B, f, times=(penalty,))
    pen = int(penalty * g.Z)
    out, ins = 0, None
    for n, ws in g.blocks:
        start = out - pen
        ins = (start if ins is None else max(start, ins)) + n * g.cyc - n * ws * g.unit
        out = max(out, ins)
    excess = Fraction(out, g.Z)
    return (frame_bytes(fr) + fifo.S - fifo.line - wmax) / B + excess, excess


def best_run(values):
    """Returns (sum, i, j): the non-empty run with the largest sum, exact."""
    best = cur = start = None
    for k, v in enumerate(values):
        if cur is None or cur < 0:
            cur, start = v, k
        else:
            cur += v
        if best is None or cur > best[0]:
            best = (cur, start, k)
    return best


def critical(fr, B, f, periodic=False):
    """Returns (need, i, j, cycles, bytes) of the run of blocks i..j with the
    largest B*cycles/f - bytes (exact)."""
    g = grid(fr, B, f)
    bl = g.blocks
    if periodic:
        if sum(n * g.cyc for n, _ in bl) > sum(n * ws * g.unit for n, ws in bl):
            raise ValueError('a periodic run needs B*cycles/f <= W')
        bl = bl + bl
    value, i, j = best_run([n * g.cyc - n * ws * g.unit for n, ws in bl])
    if value <= 0:
        return 0, None, None, 0, 0
    run = bl[i:j + 1]
    return (B * Fraction(value, g.Z), i, j, sum(n for n, _ in run),
            Fraction(sum(n * ws for n, ws in run), g.Q))


def clock_for_condition(fr, B, S0):
    """Returns (f, (i, j)): the least clock with S0 >= B/f and (c(I)+1)/f <=
    (w(I)+S0)/B for every run I of steps (exact), and the deciding run of
    blocks; None if S0 <= 0.  With S0 >= B/f no run that ends inside a block
    decides."""
    if S0 <= 0:
        return None
    g = grid(fr, 1, 1, amounts=(S0,))
    s0 = int(S0 * g.Q)
    r = Fraction((frame_cycles(fr) + 1) * g.Q, sum(n * ws for n, ws in g.blocks) + s0)
    deciding = (0, len(fr) - 1)
    while True:
        num, den = r.numerator, r.denominator
        value, i, j = best_run([n * (den * g.Q - num * ws) for n, ws in g.blocks])
        if value + den * g.Q - num * s0 <= 0:
            return max(B * r, B / Fraction(S0)), deciding
        run = g.blocks[i:j + 1]
        r = Fraction((sum(n for n, _ in run) + 1) * g.Q, sum(n * ws for n, ws in run) + s0)
        deciding = (i, j)


# ---------------------------------------------------------------- searches

def least_true(fits, lo, doublings):
    """Returns the least integer k >= lo with fits(k) for a monotone predicate,
    or None if doubling finds no upper end.  k = 0 is never tried."""
    if lo > 0 and fits(lo):
        return lo
    hi = max(2 * lo, 1)
    for _ in range(doublings):
        if fits(hi):
            break
        hi *= 2
    else:
        if not fits(hi):
            return None
    while hi - lo > 1:
        mid = (lo + hi) // 2
        lo, hi = (lo, mid) if fits(mid) else (mid, hi)
    return hi


def min_clock(ops, a, B, lam, D, fifo, limit, step=100000):
    """Returns a multiple of `step` Hz whose upper bound meets `limit`, or None.
    One step less does not meet it; because D is rounded up to whole cycles, a
    clock further below may."""
    fr = frame(ops, a)

    def fits_with(bound):
        def fits(k):
            t = bound(fr, B, lam, whole(D, k * step), k * step, fifo)
            return t is not None and t <= limit
        return fits

    fits = fits_with(frame_limit)
    lo = math.floor(Fraction(frame_cycles(fr)) / limit / step)
    k = least_true(fits_with(frame_time), lo, 20)      # never too small, and quick
    if k is None:
        k = least_true(fits, lo, 20)
        return None if k is None else k * step
    back = 1
    while k - back > lo and fits(k - back):
        k, back = k - back, 2 * back
    low = max(k - back, lo)
    if low > 0 and low < k and fits(low):
        return low * step
    while k - low > 1:
        mid = (low + k) // 2
        low, k = (low, mid) if fits(mid) else (mid, k)
    return k * step


def fifo_full_rate(fr, B, lam, D, f, line, level):
    """Returns the least FIFO (a multiple of line) for which frame_time exists (exact)."""
    return line * ceil_div(line + level + max_width(fr) + B * (lam + D + 1 / Fraction(f)), line)


def min_fifo(fr, B, lam, D, f, line, level, limit):
    """Returns the least FIFO (a multiple of line) whose upper bound meets `limit`, or None."""
    def fits(k):
        t = frame_limit(fr, B, lam, D, f, Fifo(k * line, line, level))
        return t is not None and t <= limit

    k = least_true(fits, ceil_div(fifo_live(line, level), line), 40)
    return None if k is None else k * line


def fifo_live(line, level):
    """Returns a FIFO size with which the loader never gets stuck (sufficient)."""
    return level + line


def fifo_no_loss(fr, B, lam, D, f, line, level):
    """Returns a sufficient FIFO for which the closed bound has no excess."""
    total = (critical(fr, B, f)[0] + level + max_width(fr) + line
             + B * (lam + D + 1 / Fraction(f)))
    return line * ceil_div(total, line)


def fifo_never_stop(fr, B, lam, D, f, line, level, burst):
    """Returns a sufficient FIFO size that also absorbs a supply burst."""
    total = (critical(fr, B, f)[0] + level + max_width(fr) + burst
             + B * (lam + D + 1 / Fraction(f)))
    return line * ceil_div(total, line)


# ---------------------------------------------------------------- on-chip memory

def live_peak(values):
    """Returns (peak bytes, operation index, names alive there), exact."""
    best = (0, 0, [])
    for k in range(min(v[2] for v in values), max(v[3] for v in values) + 1):
        alive = [v for v in values if v[2] <= k <= v[3]]
        size = sum(v[1] for v in alive)
        if size > best[0]:
            best = (size, k, [v[0] for v in alive])
    return best


def first_fit(values):
    """Returns the height of a largest-first, lowest-address placement (an upper
    bound on the memory needed)."""
    placed = []
    for _, size, first, last in sorted(values, key=lambda v: -v[1]):
        address = 0
        for low, high in sorted((p[0], p[1]) for p in placed if p[2] <= last and first <= p[3]):
            if address + size <= low:
                break
            address = max(address, high)
        placed.append((address, address + size, first, last))
    return max(p[1] for p in placed)


def layer_values(d, heads, mlp, tokens, R, form, bv=2, window=None):
    """Returns the live values of one layer as (name, bytes, first, last).
    The heads are computed one after the other, so both products of attention
    see all of Q, K and V.  The result takes the place of the Q (linear
    attention: of the K) that its head no longer needs."""
    dh, full = d // heads, tokens * d * bv
    if form == 'linear':
        middle = ('KtV', heads * dh * (dh + 1) * 4)
        kept, reused = 'Q', 'K, then the result'
    else:
        side = tokens if form == 'softmax' else window
        middle = ('scores (one head, resident rows)', min(side, R) * side * bv)
        kept, reused = 'K', 'Q, then the result'
    return [('residual', full, 0, 8),
            ('normalised input', full, 0, 1),
            (reused, full, 1, 5),
            (kept, full, 1, 3),
            ('V', full, 1, 3),
            (middle[0], middle[1], 2, 3),
            ('normalised 2', full, 6, 7),
            ('hidden', tokens * mlp * bv, 7, 8)]


# ---------------------------------------------------------------- attention forms

def kappa(form, tokens, dh, window=None):
    """Returns the ideal effective attention length."""
    return {'softmax': tokens, 'window': min(tokens, window or tokens), 'linear': dh}[form]


def kappa_array(form, tokens, dh, Ra, window=None):
    """Returns the effective attention length with the idle rows of the array
    counted (exact if all columns are full).  Windows are computed one after the
    other, and the last one is complete."""
    busy = Fraction(tokens, ceil_div(tokens, Ra))    # rows that hold a token, on average
    if form == 'softmax':
        return tokens
    if form == 'window':
        return ceil_div(min(tokens, window), Ra) * busy
    return (dh + ceil_div(dh, Ra) * busy) / 2


def largest(holds, hi):
    """Returns the largest integer in 0..hi with holds(n), for a monotone predicate."""
    lo = 0
    while lo < hi:
        mid = (lo + hi + 1) // 2
        lo, hi = (mid, hi) if holds(mid) else (lo, mid - 1)
    return lo


def crossover(d, a, wbytes, reads, P, B, form, k):
    """Returns the largest token count at which reading weights takes at least as
    long as the arithmetic (exact in the ideal model)."""
    N0 = Fraction(wbytes * reads * P) / B
    return largest(lambda n: n * (a * d + 2 * (n if form == 'softmax' else k)) <= N0 * a * d,
                   math.floor(N0))


def deadline_tokens(d, a, layers, P, limit, form, k):
    """Returns the most tokens whose arithmetic alone fits `limit` (an upper bound)."""
    budget = Fraction(P) * limit
    return largest(lambda n: layers * n * d * (a * d + 2 * (n if form == 'softmax' else k)) <= budget,
                   math.floor(budget / (layers * d * a * d)))


def attention_share(d, a, K):
    """Returns the share of attention in the MACs of a layer (exact)."""
    return Fraction(2 * K) / (a * d + 2 * K)


# ---------------------------------------------------------------- model

def vit(layers, d, heads, mlp, patches, patch_values, classes, wbytes,
        form='softmax', window=None):
    """Returns the operations of a vision transformer (exact description).
    A bias is one more inner step whose input is the constant one."""
    tokens, dh = patches + 1, d // heads
    norm = 2 * d * wbytes
    head_ops = [matmul('patch embed', patches, patch_values + 1, d, wbytes=wbytes),
                endop('position', tokens * d, 1, tokens * d * wbytes + d * wbytes)]
    if form == 'softmax':
        attention = [matmul('scores', tokens, dh, tokens, copies=heads, slots=2),
                     matmul('mix', tokens, tokens, dh, copies=heads)]
    elif form == 'linear':
        attention = [matmul('KtV', dh, tokens, dh + 1, copies=heads),
                     matmul('Q(KtV)', tokens, dh, dh + 1, copies=heads)]
    elif form == 'window':
        copies = heads * ceil_div(tokens, window)
        attention = [matmul('scores', window, dh, window, copies=copies, slots=2),
                     matmul('mix', window, window, dh, copies=copies)]
    else:
        raise ValueError('unknown attention form')
    layer_ops = ([endop('norm 1', tokens * d, 1, norm),
                  matmul('Q K V', tokens, d + 1, 3 * d, wbytes=wbytes)]
                 + attention
                 + [endop('scale', tokens * d),
                    matmul('project', tokens, d + 1, d, wbytes=wbytes),
                    endop('norm 2', tokens * d, 1, norm),
                    matmul('MLP up', tokens, d + 1, mlp, wbytes=wbytes),
                    matmul('MLP down', tokens, mlp + 1, d, wbytes=wbytes)])
    tail_ops = [endop('norm 3', tokens * d, 1, norm)]
    if classes:
        tail_ops.append(matmul('head', 1, d + 1, classes, wbytes=wbytes))
    return {'head_ops': head_ops, 'layer_ops': layer_ops, 'tail_ops': tail_ops,
            'ops': head_ops + layer_ops * layers + tail_ops}


def with_divisions(ops, a, cycles, share):
    """Returns ops with the waits for divisions: serial dividers of `cycles` cycles,
    each for `share` rows.  Softmax: the reciprocals may use the first pass of the
    product with V.  Linear attention: they may use the groups before the last one
    (an upper bound).  Normalization: only the tail of the operation before it may be
    used if all tokens are in the rows; with F > 1 the first rows are ready long before."""
    out = []
    for op in ops:
        F, wait = ceil_div(op.n, a.Ra), 0
        if op.name == 'mix':
            wait = op.copies * F * max(0, share * cycles - op.m)
        elif op.name == 'Q(KtV)':
            wait = op.copies * F * max(0, share * cycles - (ceil_div(op.p, a.C) - 1) * op.m)
        elif op.name.startswith('norm') and ceil_div(out[-1].n, a.Ra) == 1:
            wait = max(0, share * cycles - a.tail)
        out += ([Op('divisions', 'wait', wait, 0, 0, 1, 0, 1)] if wait else []) + [op]
    return out


# ---------------------------------------------------------------- cases (edit here)

def cases():
    """Returns the example cases; all constants of the examples are here."""
    us, ns, KiB = Fraction(1, 10**6), Fraction(1, 10**9), 1024
    # A hypothetical memory system, the same for all cases.
    mem = Memory(peak=6400000000,
                 time_losses=[(Fraction(78, 10) * us, Fraction(38, 100) * us, 9)],
                 data_losses=[(2048, 30 * ns, 2)],
                 others=[(200000000, 4096)],
                 latency=Fraction(4, 10) * us)

    def case(title, layers, d, heads, mlp, patches, patch_values, classes, wbytes, form,
             array, sizes, deadline, outside, window=None):
        return {'title': title,
                'model': vit(layers, d, heads, mlp, patches, patch_values, classes, wbytes,
                             form, window),
                'layers': layers, 'd': d, 'heads': heads, 'mlp': mlp, 'tokens': patches + 1,
                'form': form, 'window': window, 'wbytes': wbytes, 'array': array,
                'fifo': Fifo(S=64 * KiB, line=64, level=128),
                'S_list': [KiB * s for s in sizes], 'mem': mem,
                'deadline': deadline, 'outside': outside}

    small = Array(Ra=208, C=16, U=104, f=None, tail=32, replay=True)
    large = Array(Ra=512, C=16, U=256, f=None, tail=32, replay=True)
    ms = Fraction(1, 1000)
    return [case('A: ViT-B/16, 197 tokens', 12, 768, 12, 3072, 196, 768, 1000, 2, 'softmax',
                 small, [32, 64, 128, 256, 512], Fraction(1, 30), Fraction(2, 10) * ms),
            case('B: ViT-S/14, 3937 tokens, softmax attention', 12, 384, 6, 1536, 3936, 588, 0, 2,
                 'softmax', large, [32, 64, 256, 2048], Fraction(1, 10), 1 * ms),
            case('C: same sizes, linear attention', 12, 384, 6, 1536, 3936, 588, 0, 2,
                 'linear', large, [32, 64, 256, 2048], Fraction(1, 10), 1 * ms)]


# ---------------------------------------------------------------- evaluation

def round_clock(f):
    """Returns f rounded up to a multiple of 10 MHz."""
    return 10**7 * ceil_div(f, 10**7)


def evaluate(case):
    """Returns the main numbers of one case (times: `time`, `closed` are upper
    bounds, `time_low` is a lower bound)."""
    mem, fifo, ops = case['mem'], case['fifo'], case['model']['ops']
    arr, D, tokens, form = case['array'], mem.latency, case['tokens'], case['form']
    B, lam = supply(mem, fifo.line)
    fr = frame(ops, arr)
    fifo = with_level(fifo, fr)
    cycles, W, wmax = frame_cycles(fr), frame_bytes(fr), max_width(fr)
    Ta = case['deadline'] - case['outside']
    fmin = min_clock(ops, arr, B, lam, D, fifo, Ta)
    f = round_clock(fmin if fmin is not None else Fraction(cycles) / Ta)
    arr, D = arr._replace(f=f), whole(D, f)

    def bounds(q):
        t = frame_limit(fr, B, lam, D, f, q)
        closed = None if frame_time(fr, B, lam, D, f, q) is None else closed_bound(fr, B, lam, D, f, q)
        return {'S': q.S, 'S0': slack0(B, lam, D, q, wmax), 'time': t,
                'time_low': frame_time_low(fr, mem.peak, q.line, D, f, q),
                'closed': None if closed is None else closed[0],
                'excess': None if closed is None else closed[1]}

    rows = []
    for S in case['S_list']:
        q = fifo._replace(S=S)
        rows.append(dict(bounds(q), min_clock=min_clock(ops, arr, B, lam, mem.latency, q, Ta)))

    def timed(array=arr, rate=B, clock=f, q=fifo):
        fr = frame(ops, array)
        return frame_limit(fr, rate, lam, whole(mem.latency, clock), clock, with_level(q, fr))

    helps = [('bandwidth x1.1', timed(rate=B * Fraction(11, 10))),
             ('clock x1.1', timed(clock=f * Fraction(11, 10))),
             ('FIFO x2', timed(q=fifo._replace(S=2 * fifo.S))),
             ('columns x2', timed(array=arr._replace(C=2 * arr.C))),
             ('rows x2', timed(array=arr._replace(Ra=2 * arr.Ra))),
             ('output slots x2', timed(array=arr._replace(U=2 * arr.U)))]

    output = 0
    for op in ops:
        if op.kind == 'end':
            output += totals(op, arr)['cycles']
        else:
            F, G, z, length = passes(op, arr)
            output += op.copies * F * G * (length - op.m) + z + arr.tail

    d, heads, window, R = case['d'], case['heads'], case['window'], arr.Ra
    dh = d // heads
    a = Fraction(4 * d + 2 * case['mlp'], d)
    busy = Fraction(tokens, ceil_div(tokens, R))
    P = busy * arr.C * f    # what the array does, not its peak
    reads = 1 if arr.replay else ceil_div(tokens, R)
    K = kappa(form, tokens, dh, window)
    Ka = kappa_array(form, tokens, dh, R, window)
    values = layer_values(d, heads, case['mlp'], tokens, R, form, window=window)
    stores = [op.m * arr.C * op.wbytes for op in ops
              if arr.replay and op.kind == 'mat' and op.wbytes and passes(op, arr)[0] > 1]

    main_point = bounds(fifo)
    return dict(
        main_point, rate=P, fifo=fifo, weights_decide=W / B >= Fraction(cycles) / f, B=B, lam=lam, peak=mem.peak, W=W, cycles=cycles,
        macs=sum(totals(op, arr)['macs'] for op in ops), Ta=Ta, f=f, f_min=fmin,
        array=arr, frame=fr, wmax=wmax, output_cycles=output, rows=rows, helps=helps,
        fifo_live=fifo_live(fifo.line, fifo.level),
        fifo_full=fifo_full_rate(fr, B, lam, D, f, fifo.line, fifo.level),
        fifo_min=min_fifo(fr, B, lam, D, f, fifo.line, fifo.level, Ta),
        fifo_no_loss=fifo_no_loss(fr, B, lam, D, f, fifo.line, fifo.level),
        critical=critical(fr, B, f), live=live_peak(values), first_fit=first_fit(values),
        replay_store=max(stores, default=0), N0=Fraction(case['wbytes'] * reads * P) / B,
        kappa=K, kappa_array=Ka, share=attention_share(d, a, K),
        Nstar=crossover(d, a, case['wbytes'], reads, P, B, form, K),
        Nstar_array=crossover(d, a, case['wbytes'], reads, P, B, form, Ka),
        deadline_tokens=deadline_tokens(d, a, case['layers'], R * arr.C * f, Ta, form, K))


# ---------------------------------------------------------------- printing

def fixed(x, digits, rounding):
    """Returns x as a decimal string, rounded by `rounding`; '-' for None."""
    if x is None:
        return '-'
    scale = 10**digits
    v = rounding(Fraction(x) * scale)
    whole, part = divmod(abs(v), scale)
    return ('-' if v < 0 else '') + str(whole) + ('.%0*d' % (digits, part) if digits else '')


def up(x, digits=2):
    """Returns x rounded up (times and loads)."""
    return fixed(x, digits, math.ceil)


def down(x, digits=2):
    """Returns x rounded down (rates and sizes that are available)."""
    return fixed(x, digits, math.floor)


def op_label(case, index):
    """Returns the name of operation `index`, with its layer number."""
    model = case['model']
    k = index - len(model['head_ops'])
    n = len(model['layer_ops'])
    name = model['ops'][index].name
    return '%s [layer %d]' % (name, k // n + 1) if 0 <= k < n * case['layers'] else name


def print_operations(case, r):
    """Prints table 1; returns None."""
    model, a = case['model'], r['array']
    print('1. Operations (layer operations once, repeated %d times)' % case['layers'])
    print('  %-12s %5s %5s %10s %12s %14s %7s  %s'
          % ('name', 'F', 'G', 'cycles', 'weight B', 'MACs', 'use %', 'decided by'))
    for op in model['head_ops'] + model['layer_ops'] + model['tail_ops']:
        t = totals(op, a)
        F, G, decided = '-', '-', 'output'
        if op.kind == 'mat':
            F, G, _, length = passes(op, a)
            if length <= op.m:
                decided = 'memory' if t['bytes'] / r['B'] > Fraction(t['cycles'], a.f) else 'array'
        use = Fraction(100 * t['macs'], a.Ra * a.C * t['cycles'])
        print('  %-12s %5s %5s %10d %12d %14d %7s  %s'
              % (op.name, F, G, t['cycles'], t['bytes'], t['macs'], up(use, 1), decided))


def print_totals(case, r):
    """Prints table 2; returns None."""
    Ta, f = r['Ta'], r['f']
    print('2. Totals and loads')
    print('  weight bytes W %d   MACs %d   cycles %d' % (r['W'], r['macs'], r['cycles']))
    print('  B %s GB/s (peak %s GB/s)   lam %s us'
          % (down(r['B'] / 10**9, 3), down(Fraction(r['peak'], 10**9), 3), up(r['lam'] * 10**6, 3)))
    print('  time available %s ms (deadline %s ms, outside %s ms)'
          % (down(Ta * 1000, 3), down(case['deadline'] * 1000, 3), up(case['outside'] * 1000, 3)))
    print('  load: memory %s %%   array %s %%   of which output units %s %%'
          % (up(100 * r['W'] / (r['B'] * Ta), 1), up(100 * r['cycles'] / (f * Ta), 1),
             up(100 * r['output_cycles'] / (f * Ta), 1)))
    print('  needed weight rate %s GB/s   needed clock %s MHz'
          % (up(r['W'] / Ta / 10**9, 3), up(r['cycles'] / Ta / 10**6, 1)))


def print_fifo(case, r):
    """Prints table 3; returns None."""
    def ms(t):
        return up(None if t is None else t * 1000, 3)

    def mhz(f):
        return up(None if f is None else Fraction(f, 10**6), 1)

    note = '' if r['f_min'] is not None else ' (no clock meets the deadline; from cycles/time)'
    print('3. FIFO against time at %s MHz%s' % (mhz(r['f']), note))
    print('  %9s %10s %11s %11s %11s %10s %10s'
          % ('S B', 'S0 B', 'upper ms', 'lower ms', 'closed ms', 'excess ms', 'min MHz'))
    for row in r['rows']:
        print('  %9d %10s %11s %11s %11s %10s %10s'
              % (row['S'], down(row['S0'], 0), ms(row['time']),
                 down(row['time_low'] * 1000, 3),
                 ms(row['closed']), ms(row['excess']), mhz(row['min_clock'])))
    print('  FIFO bytes: live %d, full rate %d, meets time %s, no loss %s'
          % (r['fifo_live'], r['fifo_full'], r['fifo_min'] if r['fifo_min'] else '-',
             r['fifo_no_loss'] if r['weights_decide'] else '- (the arithmetic decides)'))
    need, i, j, cycles, size = r['critical']
    if i is None:
        print('  critical run: none')
    else:
        fr = r['frame']
        print('  critical run: %s .. %s' % (op_label(case, fr[i][2]), op_label(case, fr[j][2])))
        print('    %d cycles, %s weight bytes, supply runs ahead by %s bytes'
              % (cycles, down(size, 0), up(need, 0)))


def print_helps(case, r):
    """Prints table 4; returns None."""
    base = r['time']
    print('4. One change at a time, S %d B (base %s ms)'
          % (case['fifo'].S, up(None if base is None else base * 1000, 3)))
    for name, t in r['helps']:
        if t is None:
            print('  %-16s FIFO too small to finish' % name)
        else:
            change = None if base is None else 100 * (t - base) / base
            print('  %-16s %11s ms %8s %%' % (name, up(t * 1000, 3), up(change, 2)))


def print_memory(case, r):
    """Prints table 5; returns None."""
    size, index, names = r['live']
    print('5. On-chip memory')
    print('  live peak %d B at layer operation %d (%s)'
          % (size, index, case['model']['layer_ops'][index].name))
    print('    alive: %s' % ', '.join(names))
    print('  first fit %d B   replay store %d B' % (r['first_fit'], r['replay_store']))


def print_class(case, r):
    """Prints table 6; returns None."""
    tokens = case['tokens']

    def side(limit):
        return 'weights' if tokens <= limit else 'arithmetic'

    print('6. Class (%s, %d tokens)' % (case['form'], tokens))
    print('  MACs/s that the array does: %s G' % down(r['rate'] / 10**9, 1))
    print('  T0 %s   attention share %s %% (kappa %s)'
          % (down(r['N0'], 1), up(100 * r['share'], 1), up(r['kappa'], 0)))
    print('  crossover T*: ideal %d (%s side), on this array %d (%s side, kappa %s)'
          % (r['Nstar'], side(r['Nstar']), r['Nstar_array'], side(r['Nstar_array']),
             up(r['kappa_array'], 1)))
    print('  most tokens for the time available, arithmetic only: %d' % r['deadline_tokens'])


def report(case):
    """Prints the report of one case; returns None."""
    r = evaluate(case)
    a = r['array']
    print('=== %s ===' % case['title'])
    print('array %d x %d, %d output slots, tail %d, replay %s; FIFO %d B, line %d, level %d'
          % (a.Ra, a.C, a.U, a.tail, 'yes' if a.replay else 'no',
             r['fifo'].S, r['fifo'].line, r['fifo'].level))
    for table in (print_operations, print_totals, print_fifo, print_helps,
                  print_memory, print_class, print_divisions):
        table(case, r)


def print_divisions(case, r):
    """Prints what the divisions add, which the examples leave out; returns None."""
    mem, a = case['mem'], r['array']
    print('  divisions, not counted above (the clock is that for the FIFO of the case):')
    for cycles, share in ((28, 2), (98, 2), (192, 2), (192, 1)):
        ops = with_divisions(case['model']['ops'], a, cycles, share)
        fr = frame(ops, a)
        t = frame_limit(fr, r['B'], r['lam'], whole(mem.latency, a.f), a.f, r['fifo'])
        f = min_clock(ops, a, r['B'], r['lam'], mem.latency, r['fifo'], r['Ta'])
        print('    %3d cycles, %d rows per divider: %d steps, frame at most %s ms, least clock %s MHz'
              % (cycles, share, frame_cycles(fr), up(t * 1000, 3), up(Fraction(f, 10**6), 1)))


def main():
    """Prints the report of all cases; returns None."""
    for number, case in enumerate(cases()):
        if number:
            print()
        report(case)


if __name__ == '__main__':
    main()

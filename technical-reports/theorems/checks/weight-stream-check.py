# Weight stream at BW, layers (Ops, W); smallest P so that at most S bytes ever wait.
# Compares the closed form with a direct simulation of periodic frames.
import random
def closed(L, BW, S, frames=6):
    M = L*frames; best = 0
    for j in range(len(L)):
        o = w = 0
        for k in range(j, len(M)):
            o += M[k][0]; w += M[k][1]
            if w+S == 0:
                if o: return float('inf')
            else: best = max(best, o/(w+S))
    return BW*best
def backlog(L, BW, P, frames=6):   # largest waiting amount
    t = 0; used = 0; worst = 0
    for o, w in L*frames:
        r = o/P                     # compute time; weights are used evenly over the layer
        t0 = max(t, used/BW)
        end = max(t0+r, (used+w)/BW)   # cannot pass the arrival
        t = end; used += w
        worst = max(worst, BW*t-used)
    return worst
random.seed(1); bad = 0
for n in range(3000):
    L = [(random.choice([0,1,5,40])*random.random()+.01, random.choice([0,1,3,10])*random.random()) for _ in range(random.randint(2,9))]
    if sum(w for _, w in L) == 0: continue
    BW = random.uniform(.5,3); S = random.choice([.1,.5,2,10])*random.random()+.01
    P = closed(L,BW,S)
    if backlog(L,BW,P*1.0001) > S*1.001+1e-9 or backlog(L,BW,P*.99) <= S: bad += 1
print('random cases that disagree:', bad)
# S = 0 with no weightless layer is the simple form max_i
L = [(random.random(),random.random()+.1) for _ in range(9)]
print('S=0 equals max(Ops/W):', abs(closed(L,1,0)-max(o/w for o,w in L)) < 1e-12)
# example: 12 layers, d=2048, 1000 tokens, 32 heads, INT8
d=2048; T=1000; h=32; Lay=[]; Red=[]
for i in range(12):
    Lay += [(3*d*d*T,3*d*d),(2*T*T*d,0),(d*d*T,d*d),(8*d*d*T,8*d*d)]
    Red += [(0,3*d*d),(h*T*T,0),(0,d*d),(0,8*d*d)]
W=sum(w for _,w in Lay)
for ms in (33.3,):
    BW=W/(ms/1e3); print('weights MB',W/1e6,'BW GB/s',BW/1e9,'average TOPS',2*sum(o for o,_ in Lay)/(ms/1e3)/1e12)
    for S in (0.5e6,1e6,2e6,4e6,8e6,16e6): print('buffer MB',S/1e6,'SA TOPS',round(2*closed(Lay,BW,S)/1e12,1),'softmax G/s',round(closed(Red,BW,S)/1e9,1))

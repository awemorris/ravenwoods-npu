#!/usr/bin/python3
"""e1_limit.py <trace> ...: the limit of the frame time by recursion (25) of technical-reports/theorems/sizing-proof.md, and by the simpler form that counts every earlier step."""
import sys,re
import os; sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import e1
K=1000; LINE=64
def lam_of(s,P):
    lam=0; m=-K
    for i,c in enumerate(s,1):
        lam=max(lam,c*K-i*P-m); m=min(m,c*K-i*P)
    return lam
def run(h,t,P,lam,tight):
    H,S=h['wlvl'],h['S']; delta=lam+(h['LAT']+3)*K; held=t['N']; hi=0; x=Om=om=bad=0; q=[]; qi=0
    def step():
        nonlocal Om
        if tight: q.append((om+S-LINE,x))
        else: Om=max(Om,x-(om+S-LINE)*P//LINE)
    for c,w in t['T']:
        while hi<len(held) and held[hi]<c: x+=K; hi+=1; step()
        if w:
            need=om+H
            while tight and qi<len(q) and q[qi][0]<need:
                Om=max(Om,q[qi][1]-q[qi][0]*P//LINE); qi+=1
            x=max(x,delta+need*P//LINE+Om+1)
        x+=K; step(); om+=w; bad+=(c+1)*K>x
    return x/K,bad
viol=n=0
print('    S rate lat |   end | every step   | (25)    ratio | S with S0 >= B/f')
for p in sorted(sys.argv[1:],key=lambda p:[int(v) for v in re.findall(r'\d+',p.split('/')[-1])]):
    n+=1; h,t=e1.read(p); last=t['T'][-1][0]+1; b=h['b']/h['a']; s=[c for c in range(last) if c not in t['B']]
    A=[];B=[]
    for f in (1.0,1.01,1.03,1.05,1.12,1.3,1.5,2.0,4.0,12.0):
        P=int(b*f*K); lam=lam_of(s,P)
        x,bad=run(h,t,P,lam,False); A.append(x); viol+=bad
        x,bad=run(h,t,P,lam,True); B.append((x,f,lam/K)); viol+=bad
    x,f,l=min(B)
    print('%5d 1/%-2d %3d | %5d | %12.0f | %7.0f %.3f (f %.2f lam %4.0f) | need S>= %.0f'%(h['S'],h['b'],h['LAT'],last,min(A),x,x/last,f,l,(l+h['LAT']+3)*64/(b*f)+h['wlvl']+64+16),flush=True)
print('violations',viol,'of',n*20,'checks')

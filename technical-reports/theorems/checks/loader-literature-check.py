#!/usr/bin/env python3
"""Compares the stopping loader of theorem 4F with the literature.

1. The cycle-by-cycle recursion is the largest solution of
   x <= R, x(t)-x(s) <= R(t)-R(s), x <= Pi(x)+S (Le Boudec and Thiran, (4.33)),
   found by successive approximation from above.
2. A token-free circuit in the graph of single weights and tasks exists exactly
   if nu_k - rho_(k-1) > S for some k.
3. Fixed holding times cannot describe a supply
   that is lost when it is not used.
"""
import random
INF=10**9
def rel(q,g,nu,rho,d,T):
    """Pi: totals requested -> total released, tasks that ended before t; also ends"""
    n=len(d); e=[0]*n; prev=0
    a=[q[g[t]] for t in range(T)]
    for m in range(n):
        s=next((t for t in range(prev,T) if a[t]>=nu[m]),INF)
        e[m]=s+d[m] if s<INF else INF
        prev=e[m]
        if prev>=INF:
            for k in range(m,n): e[k]=INF
            break
    y=[max([rho[m] for m in range(n) if e[m]<t],default=0) for t in range(T)]
    return y,e
def rec(r,g,nu,rho,d,S,T):
    """the recursion of the text, cycle by cycle"""
    q=[]; n=len(d); m=0; busy=-1; ends=[INF]*n; k=0; last=0
    for t in range(T):
        done=sum(1 for x in ends if x<t)
        lim=(rho[done-1] if done else 0)+S
        q.append(min((q[-1] if q else 0)+r[t],lim))
        # start as early as possible
        if k<n and (k==0 or ends[k-1]<=t) and q[g[t]]>=nu[k]:
            ends[k]=t+d[k]; k+=1
    return q,ends
def maxsol(r,g,nu,rho,d,S,T):
    """largest solution of x<=R, x(t)-x(s)<=R(t)-R(s), x<=Pi(x)+S by successive approximation from above"""
    R=[];c=0
    for v in r: c+=v; R.append(c)
    x=R[:]
    while True:
        y,_=rel(x,g,nu,rho,d,T)
        z=[min(x[t],y[t]+S) for t in range(T)]
        p=0; w=[]
        for t in range(T): p=min(z[t],p+r[t]); w.append(p)
        if w==x: return x,rel(x,g,nu,rho,d,T)[1]
        x=w
def circuit(nu,rho,S):
    """token-free circuit in the precedence graph of single weights and ends"""
    n=len(nu); W=max(nu); adj={}
    def add(a,b): adj.setdefault(a,[]).append(b)
    for i in range(2,W+1): add(('x',i-1),('x',i))
    for k in range(n):
        if k: add(('E',k-1),('E',k))
        if nu[k]>0: add(('x',nu[k]),('E',k))
    for i in range(1,W+1):
        if i>S:
            k=next((k for k in range(n) if rho[k]>=i-S),None)
            if k is None: return True   # released by no task of the frame
            add(('E',k),('x',i))
    col={}
    def dfs(u):
        col[u]=1
        for v in adj.get(u,[]):
            if col.get(v)==1 or (v not in col and dfs(v)): return True
        col[u]=2; return False
    return any(u not in col and dfs(u) for u in list(adj))
rng=random.Random(1); N=5000; dead=0
for c in range(N):
    n=rng.randint(1,5); d=[rng.randint(1,4) for _ in range(n)]
    w=[rng.randint(0,4) for _ in range(n)]; om=[];s=0
    for v in w: s+=v; om.append(s)
    rho=[];p=0
    for m in range(n): p=max(p,om[m]-rng.randint(0,2)); rho.append(p)
    nu=[];p=0
    for m in range(n): p=max(p,om[m]+rng.randint(0,2)); nu.append(p)
    T=160
    r=[rng.choice([0,0,1,2,3]) for _ in range(T)]
    if rng.random()<.5:
        a=rng.randint(0,10); 
        for t in range(a,a+rng.randint(1,30)): r[t]=0
    g=[];p=0
    for t in range(T): p=min(t,max(p,t-rng.randint(0,5))); g.append(p)
    prev=None
    live=max([nu[k]-(rho[k-1] if k else 0) for k in range(n)])
    for S in range(0,10):
        q,e=rec(r,g,nu,rho,d,S,T); x,f=maxsol(r,g,nu,rho,d,S,T)
        assert q==x and e==f,(c,S)
        assert (e[-1]<INF)==(live<=S)
        assert circuit(nu,rho,S)==(live>S) if max(nu)>0 else True,(nu,rho,S)
        dead+=e[-1]>=INF
        if prev: assert all(a<=b for a,b in zip(e,prev))
        prev=e
print('cases',N,'x 10 capacities; not finishing',dead)
# fixed holding times cannot describe a lost supply
r=[1,1,1]+[0]*7+[1]*40; T=len(r); g=list(range(T))
for S in (3,2,1):
    q,e=rec(r,g,[1,2,3],[1,2,3],[2,2,2],S,T)
    print('S',S,'request of weight 1,2,3 in cycle',[next(t for t in range(T) if q[t]>=i) for i in (1,2,3)],'ends',e)

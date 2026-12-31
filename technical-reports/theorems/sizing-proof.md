---
title: "大きさの式の証明（定理 7〜10）"
---

sizing rule（大きさの式）と時間の限りを、止まる loader の機械（`theorem4-proof.md` の定理 4F）から導く。文は Lean に在る（`lean/RavenwoodsNpu/Lateness.lean`、`lean-mathlib/RavenwoodsNpuMathlib/Sizing.lean`）。この文書は、式の一覧、手の証明、Lean の仮定との対応である。step の番号は Lean に合わせて 0 から数える。

## 0. 式の一覧

式の番号 (12)・(13)・(20)〜(25) は、Lean の comment と検査の program が使う番号である（間の番号は、この文書に無い式の物）。

| 記号 | 意味 |
| --- | --- |
| $S$、$\ell$ | 重みの FIFO の byte 数、1 回の読み（line）の byte 数 |
| $w^{*}$、$H$ | 一番大きい step が使う byte 数、step を始める前に FIFO に在るべき byte 数（$H\ge w^{*}$） |
| $f$ | 配列の clock |
| $B$、$\lambda$ | 供給の約束: 要求がいつも待っている長さ $\Delta$ の窓で、終わった line が $B(\Delta-\lambda)$ byte 以上 |
| $D$ | loader と bus の間、bus と使う所の間の固定の遅れ（cycle に切り上げる） |
| $\delta$ | $\lambda+D+1/f$ |
| $c(I)$、$W(I)$ | 連続した step の区間 $I$ の cycle の数と、使う重みの byte 数。$W$ は 1 frame の合計 |

**供給の約束。** $B_{pk}$ は最大の速さ、$t_x$・$P_x$ は refresh のような周期の event の長さと周期、$t_y$・$p_y$ は page の開きのような $p_y$ byte ごとの event の長さ、$J_x$・$J_y$ は余分に数える回数、$u=\sum t_x/P_x<1$。

$$B'=\frac{1-u}{1/B_{pk}+\sum t_y/p_y},\qquad \lambda'=\frac{\ell/B_{pk}+\sum J_xt_x+\sum J_yt_y}{1-u}\tag{12}$$

他の利用者が先に使い、どの窓でも $B_o\Delta+\sigma_o$ byte 以下なら（$B_o<B'$）

$$B=B'-B_o,\qquad \lambda=(B'\lambda'+\sigma_o)/B .\tag{13}$$

**sizing rule。** $S\ge H+\ell$ とし、使える容量を $S_0=S-\ell-H-w^{*}-B(\lambda+D)$ と置く。連続した step の全ての区間 $I$ で

$$\frac{c(I)+1}{f}\ \le\ \frac{W(I)+S_0}{B}\tag{20}$$

なら、空の FIFO から始まる frame の最後の step は、始まりから次の時間までに終わる。

$$\frac{W+S-\ell-w^{*}}{B}\tag{21}$$

(20) を $S$ について解くと

$$S\ \ge\ \max_I\Bigl[\frac{B\,c(I)}{f}-W(I)\Bigr]+H+w^{*}+\ell+B\delta\tag{22}$$

で、これを満たす全ての $S$ で、最後の step は次の時間までに終わる。

$$\frac{W+H}{B}+\delta+\max_I\Bigl[\frac{c(I)}{f}-\frac{W(I)}{B}\Bigr]\tag{23}$$

(20) が破れる時は、$E(I)=\frac{c(I)+1}{f}-\frac{W(I)+S_0}{B}$ と置き、互いに重ならない区間の集まりについての最大を足す。

$$\frac{W+S-\ell-w^{*}}{B}+\max\sum_jE(I_j)\tag{24}$$

もっと狭い限りは、step を順に見る再帰で出る。step $k$ の長さを $d_k$、最初の $k$ 個の step が使う byte 数を $\rho_k$ とする。重みを使う step では

$$x_k=d_k+\max\bigl(x_{k-1},\ \delta+(\rho_k+H)/B+\Omega_k\bigr),\quad \Omega_k=\max\bigl(0,\ \max_{i<k,\ \rho_i+S-\ell<\rho_k+H}[x_{i}-(\rho_{i}+S-\ell)/B]\bigr)\tag{25}$$

重みを使わない step では $x_k=x_{k-1}+d_k$。最後の $x$ が、約束を守る全ての memory での frame の時間の上の限りである。

**成り立つための条件。**

- (i) line が入る間、loader を止める物が他に無い（特に、出している要求の数に別の限りが無い）。
- (ii) $B$ と $\lambda$ は、終わった line を数える。
- (iii) $D$ は、step を始めるかを決める時に見る残りの数の古さを含む。1 cycle でも含める。
- (iv) FIFO は byte ごとに空く。line ごとなら、$S$ から line 1 つを引く。
- (v) 重みを使わない step は、$H$ を待たない。
- (vi) loader は frame と共に始まり、最後の line の余りは捨てる。

## 1. 機械と記号

定理 4F と同じ。$q(t)$ は cycle $t$ までに要求した量、$m(t)$ は cycle $t$ より前に終わった step の数、$\rho_j$ は最初の $j$ 個の step が使う量。

$$q(t)=\min\bigl(q(t-1)+r_t,\ \rho_{m(t)}+S\bigr)$$

step $k$ は、前の step が終わり、$\nu_k\le q(g(t))$ となる最初の cycle $t$ に始まり、$t+d_k$ に終わる。

**約束 β。** cycle $s,\dots,s+m-1$ の全部で、要求の後も空きが残る（$q(u)<\rho_{m(u)}+S$）なら、その間に $\beta(m)$ 以上が要求される。それ以外の窓には何も約束しない。0 節の「要求がいつも待っている窓」の事である。

## 2. 定理 7（遅れの上限）

$\beta$ は減らない。$x\le\beta(\iota(x))$ となる $\iota$、$t-D\le g(t)\le t$（まだ何も届いていない間は $g(t)=-1$、$q(-1)=0$）、$\nu_k\le\rho_k+S$ を仮定する。Lean の `g t` は $g(t)+1$ で、要求が届き終わった cycle の数である。数 $u_k$ が次を満たすとする。

$$u_k\ \ge\ d_k+\max\Bigl(u_{k-1},\ D+\iota(\nu_k),\ \max_{i<k,\ \rho_i+S<\nu_k}\bigl[u_i+D+\iota(\nu_k-\rho_i-S)\bigr]\Bigr)$$

$\nu_k=0$ の step には、$u_{k-1}$ の項だけを求める。この時、どの step も始まり、$u_k$ までに終わる。

**証明。** $k$ についての強い帰納法。$V=u_k-d_k$ とする。$k$ より前の step は $V$ までに終わっている（帰納法と $u_{k-1}\le V$）。だから、cycle $V$ で $\nu_k\le q(g(V))$ なら、$k$ は $V$ までに始まる。$\nu_k=0$ なら明らか。$\nu_k>0$ とし、$T=g(V)\ge V-D$、$q(T)<\nu_k$ と仮定する。$T$ 以前で空きが残らなかった最後の cycle を $\theta$ とする。

- *無い時*: 窓は cycle $0,\dots,T$ の全部。$q(T)\ge\beta(T+1)\ge\beta(\iota(\nu_k))\ge\nu_k$。矛盾。
- *在る時*: $j=m(\theta)$ と置くと $q(\theta)=\rho_j+S$。$q(\theta)\le q(T)<\nu_k\le\rho_k+S$ なので $j<k$。step $j$ は $\theta$ より前に終わっていないので、$\theta\le(j\text{ の終わり})\le u_j$。よって $T-\theta\ge V-D-u_j\ge\iota(\nu_k-\rho_j-S)$。$\theta$ の後の窓に約束を使うと $q(T)\ge\rho_j+S+\beta(T-\theta)\ge\nu_k$。矛盾。∎

## 3. 定理 8（単調性）

step の列と量が同じで、どの step も長くなく、どの cycle の $r_t$ も小さくなく、$g(t)$ も小さくなく、$S$ も小さくない機械では、始まる step は全部始まり、始まりも終わりも遅くならない。証明は定理 4F の 4 と同じ、cycle についての帰納法。

$r_t$ は cycle ごとに比べる。合計 $R(t)$ だけが大きい supply では成り立たない（止まっている間に来た分は失われるため）。

## 4. 定理 9（sizing rule）

量は実数の byte、時間は cycle、$B$ は 1 cycle あたりの byte、$\lambda$ は cycle。機械は line で数える: 要る量は $\lceil\nu_k/\ell\rceil$ line、上限は $\lfloor(\rho_j+S)/\ell\rfloor$ line。「入る line の数だけ要求する」loader は、この数え方で 1 節の機械と同じになる（$q$ が line の倍数だから、$\lfloor(\rho_j+S-q)/\ell\rfloor=\lfloor(\rho_j+S)/\ell\rfloor-q/\ell$）。だから定理 7 を、容量 0、$\rho'_j=\lfloor(\rho_j+S)/\ell\rfloor$ の機械に使える。

約束は、要求が待つ $m$ cycle の窓で $B(m-\lambda)$ byte 以上。line では $\beta(m)=\lceil B(m-\lambda)/\ell\rceil$（負なら 0）。$\iota(x)$ は $x\le\beta(m)$ となる最小の $m$。

**(a) 待ちの長さ。** $\delta=\lambda+D+1$。

- $\iota(\lceil\nu_k/\ell\rceil)\le\lceil\lambda+\nu_k/B\rceil<\lambda+\nu_k/B+1$。
- $\lceil a\rceil-\lfloor b\rfloor\le\lceil a-b+1\rceil$ なので、$\iota(\lceil\nu_k/\ell\rceil-\lfloor(\rho_i+S)/\ell\rfloor)\le\lceil\lambda+(\nu_k-\rho_i-S+\ell)/B\rceil$（中が負なら 0）。

中が負の時の 0 は、$\delta$ の 1 と $\lambda\ge0$ だけでは覆えない事が在る。その時は、待ちの始まりは step $i$ の終わりの $D$ 後までなので、$i$ の後の計算の途中として扱うか、$\nu_k-\rho_i-S+\ell>0$ を示す（$\rho'_i<\lceil\nu_k/\ell\rceil$ から $\nu_k>\ell\lfloor(\rho_i+S)/\ell\rfloor>\rho_i+S-\ell$ なので、いつも正である）。

**(b) 不変量。** 最小の $u$ を取る。どの $k$ にも、$j\le k$ と、最初の $j$ 個の step の中の、互いに重ならない run の列 $l$ が在って、

$$u_k\ \le\ \frac{\rho_j+H}{B}+\delta+\sum_{I\in l}E(I)+c(j,k+1),\qquad E(I)=c(I)+1-\frac{W(I)+S_0}{B}.$$

まず、不変量から次が出る。$l$ に run $(j,k+1)$ を足した列 $l'$ について

$$u_k\ \le\ \frac{\rho_{k+1}+S-\ell-w^{*}}{B}+\sum_{I\in l'}E(I).\qquad(*)$$

（$c(j,k+1)=E(j,k+1)-1+(\rho_{k+1}-\rho_j+S_0)/B$ を入れ、$S_0=S-\ell-H-w^{*}-B(\lambda+D)$ を使う。）

不変量の証明は $k$ についての強い帰納法で、$u_k-d_k$ がどの項で決まるかで分ける。

- 0（$k=0$、$\nu_0=0$）: $j=0$、$l=[\,]$。$H,\delta\ge0$。
- $u_{k-1}$: 同じ $j$ と $l$、$c$ に $d_k$ を足す。
- $D+\iota(\nu_k)$: $j=k$、$l=[\,]$。$\nu_k\le\rho_k+H$。
- $u_i+D+\iota(\cdot)$: $(*)$ を $i$ に使い、$j=k$、$l=l'$（$i$ までの run なので、最初の $i+1\le k$ 個の中に在る）。$\rho_{i+1}-\rho_i\le w^{*}$ と $\nu_k\le\rho_k+H$ から、$S$ と $\ell$ は消えて、残りは $(\rho_k+H)/B+\delta+\sum_{l'}E$ 以下。

**(c) 結論。** 最後の step に $(*)$ を使うと excess の式 (24)。rule はどの $E$ も 0 以下という意味なので (21)。列は空でないので、$S$ が (22) の大きさなら、どの $E$ も $M/B+1-S_0/B\le0$ 以下で、1 つだけを残して $(W+S-\ell-w^{*})/B+M/B+1-S_0/B=(W+H)/B+\delta+M/B$。これが (23)。∎

**(d) 再帰の式 (25)。** 実数 $x_k$ が $x_k\ge d_k+\max\bigl(x_{k-1},\ \delta+(\rho_k+H)/B+\max(0,\ \max_{i\in A_k}[x_i-(\rho_i+S-\ell)/B])\bigr)$、$A_k=\{i<k:\ \rho_i+S-\ell<\rho_k+H\}$ を満たす（重みの無い step は $x_{k-1}$ の項だけ）なら、step $k$ は $x_k$ までに終わる。最小の $u$ について $u_k\le x_k$ を、(a) を使って $k$ の強い帰納法で示すだけでよい。loader が止まっていた場合の $i$ では、足りない line の数 $z=\lceil\nu_k/\ell\rceil-\lfloor(\rho_i+S)/\ell\rfloor$ が 1 以上なので、$0\le(z-1)\ell<\nu_k-\rho_i-S+\ell$。だから $i\in A_k$ で、$A_k$ の外の $i$ の項は要らない。(25) の $\Omega_k$ は、内側の最大値である。

$A_k$ を全ての $i<k$ に広げても正しい（値は小さくならない）が、$S$ が小さい時は step ごとに $\delta$ が足されて使えない大きさになる。$S$ を大きくすると、どの項も小さくなり $A_k$ は広がらないので、$x_k$ は $S$ について増えない（$k$ の帰納法。Lean には無い）。

## 5. Lean の仮定との対応

| この文書 | Lean |
| --- | --- |
| $S\ge H+\ell$ | `Frame.Ok.room` |
| $H\ge w^{*}$、$\nu_k=\min(\rho_{k-1}+H,W)$、重みの無い step は 0（0 節の (v)） | `Frame.Ok.level`、`Frame.need` |
| 1 cycle より長い step は、重みを取らない待ち | 仮定しない。長い step が重みを取ってもよい（その重みは始まる前に要り、終わりに放す） |
| step の幅 $w$ は分数でもよい | `w : ℕ → ℝ` |
| loader は入る line を全部要求する（0 節の (i)） | `Frame.plant` の `rel` と `issued_eq`。空きが在る cycle の要求が約束に数えられる |
| $B$ と $\lambda$ は、要求がいつも待つ窓だけの約束で、終わった line を数える（0 節の (ii)） | `Promise.window`。line の数で書いてある |
| $D$ は、要求してから使えるまで。数の古さを含み、cycle の整数倍（0 節の (iii)） | `Promise.use`、`D : ℕ` |
| FIFO は byte ごとに空く（0 節の (iv)）。step が終わった次の cycle から見える | `rel` は実数の $\rho_j$ から作る。`done` は `end < t` を数える |
| loader は frame と共に始まり、最後の line の残りは捨てる（0 節の (vi)） | cycle 0 から、要求 0 で始まる。1 frame だけを見る |
| 操作の途中の境界 | run は step の列なので、どの境界でもよい |

**Lean に入らない物**: $D$ の秒からの切り上げ、$c$ と $W$ を操作の形から数える式、等しい step をまとめて飛ばす計算の近道、frame の始めに byte が在る場合。

## 6. 定理 10（約束を memory の data から出す）

式 (12)・(13)。文は `lean-mathlib/RavenwoodsNpuMathlib/Supply.lean`。時間は実数の秒。

**模型。** bus を使う物を、使っている時刻の集合で表す。line $k$ の転送、line $k$ の前か途中の $y$ 類の page の開き、$x$ 類の timed event、他の利用者。求める事は、要求が待つ時刻には、bus がこのどれかに使われている事（`used`）だけである。集合が重なってもよい（重なりは約束を悪くしない）。line は番号の順に 1 つずつ動く: line $k$ に使う時刻では、$k$ より前は全部終わり、$k$ は終わっていない（`At`）。

$$\kappa=\frac1{B_{pk}}+\sum_y\frac{t_y}{p_y},\quad u=\sum_x\frac{t_x}{P_x},\quad B'=\frac{1-u}{\kappa},\quad \lambda'=\frac{\ell/B_{pk}+\sum J_xt_x+\sum J_yt_y}{1-u}.$$

**数え上げ。** $[a,c)$ の全部で要求が待つとし、$\Delta=c-a$、その間に終わった line を $N$、$X=N\ell$ とする。

1. 窓の中の時刻に動いている line の番号は、$n(a)$ から $n(c)$ まで（$n(s)$ は $s$ までに終わった数）。$N+1$ 個。転送は合わせて $(N+1)\ell/B_{pk}$ 以下。
2. $y$ 類の開き: $N+1$ 個の続いた番号の中に、$K$ の倍数（ずれ $\varphi$ つき）は $\lfloor N/K\rfloor+1$ 個以下なので、$X/p_y+1$ 回以下。controller が page を閉じた物は、その前に要求の待たない時刻 $v$ が在る。番号が $n(a)$ より大きい line なら $a<v<c$ で、窓の全部で要求が待つ事に反する。だから番号 $n(a)$ の 1 回だけで、$X/p_y+2$ 以下。
3. timed event: 時間の合計が $(\Delta/P_x+J_x)t_x$ 以下。他の利用者: $(B_o\Delta+\sigma_o)\kappa$ 以下。
4. $[a,c)$ はこれらの集合で覆われるので、測度の劣加法性から
$$\Delta\le\kappa X+\frac{\ell}{B_{pk}}+\sum_yJ_yt_y+u\Delta+\sum_xJ_xt_x+(B_o\Delta+\sigma_o)\kappa .$$
$\kappa$ で割ると $X\ge B'(\Delta-\lambda')-(B_o\Delta+\sigma_o)$（`window_count`）。$B_o=\sigma_o=0$ が (12)、$B_o<B'$ なら書き直して (13)。∎

**周期の event（`timed_periodic`）。** $k$ 番目が $\varphi+(k-e)P$ から $\varphi+(k+l)P$ までの間に始まり、長さ $t\le P$ なら、どの窓でも時間の合計は $(\Delta/P+e+l+1)t$ 以下。*証明*: 窓に触る番号が $i$ から $j$ までで $m=j-i+1$ とする。$m\le1$ なら明らか。$m\ge2$ とし、両端の重なりを $\alpha,\beta\le t$ とする。合計は $(m-2)t+\alpha+\beta$ 以下で、$\Delta\ge s_j-s_i-t+\alpha+\beta\ge(m-1-e-l)P-t+\alpha+\beta$。右辺は $mt-(t-\alpha-\beta)t/P$ 以上なので、$2t-\alpha-\beta\ge(t-\alpha-\beta)t/P$ を示せばよい。$t-\alpha-\beta\le0$ なら左が 0 以上、正なら $t/P\le1$ から。∎

**回数ではなく時間で数える。** 窓に触る event の*回数*は $\Delta/P+1$ を超える事が在る（終わりかけの event から始まり、次の event の始まりで終わる短い窓では 2 回）。成り立つのは時間の合計の方である。

**秒から cycle へ（`promise`）。** cycle $t$ を $[t/f,(t+1)/f)$ とし、要求の後も line が入る cycle では、その間ずっと要求が待ち、数える line はその間に終わった物とする（`Joined`）。cycle $s,\dots,s+m-1$ の窓は $[s/f,(s+m)/f)$ なので、$B$ を $B/f$、$\lambda$ を $\lambda f$ にした定理 9 の約束が出る。$D$ は cycle の整数。定理 9 の時間を $f$ で割ると、(20)〜(25) が秒の形で出る。

| この文書 | Lean |
| --- | --- |
| $t_x$、$P_x$、$J_x$: 平均より $J_x$ 回だけ先に来る | `timed_len`（時間の合計）。周期の event から `timed_periodic` で出る |
| $t_y$ を $p_y$ byte ごとに、$p_y$ は line の整数倍 | `opening_len`、`opening_why`、`page` |
| page が開いたままなら $J_y=1$、閉じるなら 2 | `Jy`。閉じる時は、要求の待たない時刻の後の最初の line だけ |
| 終わっていない line は 1 つまで | `At` |
| 要求がいつも待つ窓 | `Set.Ico a c ⊆ b.waits` |
| 他の利用者は先に使い、どの窓でも $B_o\Delta+\sigma_o$ byte 以下。重みの列の byte で数える | `other_len`: 時間が $(B_o\Delta+\sigma_o)\kappa$ 以下。重みの line の page を開き直させる時間も含む |
| $u<1$、$B_o<B'$ | `hu`、`hBo` |

**要求済みで未完了の line。** loader は要求の時に FIFO の場所を取る。模型は、終わった line の数だけを上限 $\rho+S$ と比べる。loader が入る line を全部すぐに要求するなら（0 節の (i)）、「終わった line の後にもう 1 つ入る」事と「要求が待っている」事は同じなので、$S$ から引く物は無い。要求の数に別の限りが在る loader では、同じではない。空きが見えるまでが 1 cycle より長い分は $D$ に入れる（0 節の (iii)）。空きが見えてから最初の要求が memory に届くまでの $n$ cycle も $D$ に足す。待ちは、最後に line が入らなかった cycle の後の窓 1 つで決まり、その窓の始まりが $n$ 遅れるだけだからである（手の議論で、Lean の外。無作為の 2 万件で、$D+n$ の限りを超えた物は 0、$D+n-1$ では 16）。line ごとに要求が遅れる loader では成り立たず（同じ試験で半分以上が超える）、その遅れは $p_y=\ell$ の data event に数える。`Joined` は仮定で、RTL がこれを満たす事は示していない。

**見落としやすい仮定**: $J_y=1$ は、重みの先頭が page の先頭に在る事も要る。そうでないと、frame の最初の line で 1 回余分に開く（$J_y=2$）。Lean では、最初の line の前も「要求の待たない時刻の後」である。

**例**（`SupplyExamples.lean`）: refresh・他の利用者・page の開きの在る bus で、仮定が全部同時に成り立つ（`ex_all` は frame と sizing rule まで含む）。この bus の実際の速さは $B$ と同じで（`ex_rate`）、$B$ はこれより大きくできない。

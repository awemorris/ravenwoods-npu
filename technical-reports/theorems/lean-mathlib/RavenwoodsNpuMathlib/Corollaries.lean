import RavenwoodsNpuMathlib.Theorem4

/-!
# Corollaries 1 to 4 of theorem 4

Frames are numbered from `0`: frame `n` is the tasks `n*N, ..., (n+1)*N - 1`.
-/

open Finset Set

namespace Continuous4

variable {B P S : ℝ} {W O : ℕ → ℝ} {N : ℕ}

/-! ### Corollary 1: the delay is bounded -/

/-- Under the three conditions, the first `m` frames are done at the time
`m * L + S / B`, where `L` is the time in which the weights of a frame arrive. -/
theorem frames_done (hB : 0 < B) (hP : 0 < P) (hS : 0 ≤ S)
    (hW : ∀ i, 0 ≤ W i) (hO : ∀ i, 0 ≤ O i) (hWO : ∀ i, 0 < W i + O i) (h : Periodic N W O)
    {σ : ℝ → ℝ} (hσ : IsSchedule σ) (h2 : Stored B S W σ) (h3 : Speed P O σ) (m : ℕ) :
    ((m * N : ℕ) : ℝ) ≤ σ (m * ((∑ i ∈ range N, W i) / B) + S / B) := by
  set T := m * ((∑ i ∈ range N, W i) / B) + S / B with hT
  have hL := h.posW
  have hT0 : 0 ≤ T := by positivity
  have hBT : B * T = m * (∑ i ∈ range N, W i) + S := by rw [hT]; field_simp
  have hw : cum W ((m * N : ℕ) : ℝ) = m * ∑ i ∈ range N, W i := by
    rw [cum_nat, sum_frames h.perW]
  by_contra hc
  rw [not_le] at hc
  -- the operations left at `T` need some time, and the storage gives none
  have e1 := h2 T hT0
  have e2 := cum_strict hW hO hWO (hσ.nonneg T hT0) hc
  set δ := cum O ((m * N : ℕ) : ℝ) - cum O (σ T) with hδ
  have hδ0 : 0 < δ := by linarith
  have hx : 0 < δ / (2 * P) := by positivity
  have e3 := h3 T (T + δ / (2 * P)) hT0 (by linarith)
  have e4 : P * (T + δ / (2 * P) - T) = δ / 2 := by field_simp; ring
  have e5 : σ (T + δ / (2 * P)) ≤ ((m * N : ℕ) : ℝ) := by
    by_contra hc'
    have := cum_mono hO (Nat.cast_nonneg (m * N)) (not_le.1 hc').le
    linarith
  have e6 := cum_mono hW (hσ.nonneg _ (by linarith)) e5
  have e7 := h2 (T + δ / (2 * P)) (by linarith)
  nlinarith [mul_pos hB hx]

/-- **Corollary 1.**  Under the three conditions, frame `n` does not start before
`n * L`, and it has ended at `(n+1) * L + S / B`, which is `L + S / B` later. -/
theorem corollary1 (hB : 0 < B) (hP : 0 < P) (hS : 0 ≤ S)
    (hW : ∀ i, 0 ≤ W i) (hO : ∀ i, 0 ≤ O i) (hWO : ∀ i, 0 < W i + O i) (h : Periodic N W O)
    {σ : ℝ → ℝ} (hσ : IsSchedule σ) (h1 : Causal B W σ) (h2 : Stored B S W σ)
    (h3 : Speed P O σ) (n : ℕ) :
    let L := (∑ i ∈ range N, W i) / B
    (∀ t, 0 ≤ t → t < n * L → σ t < ((n * N : ℕ) : ℝ)) ∧
      (((n+1) * N : ℕ) : ℝ) ≤ σ (n * L + (L + S / B)) := by
  intro L
  constructor
  · intro t ht htn
    by_contra hc
    have e1 := cum_mono hW (Nat.cast_nonneg (n * N)) (not_lt.1 hc)
    rw [cum_nat, sum_frames h.perW] at e1
    have e2 := h1 t ht
    have e3 : B * (n * L) = n * ∑ i ∈ range N, W i := by simp only [L]; field_simp
    nlinarith
  · have := frames_done hB hP hS hW hO hWO h hσ h2 h3 (n+1)
    have e : ((n+1 : ℕ) : ℝ) * ((∑ i ∈ range N, W i) / B) + S / B = n * L + (L + S / B) := by
      simp only [L]; push_cast; ring
    rwa [e] at this

/-! ### Corollary 2: finitely many runs decide -/

theorem sum_window {f : ℕ → ℝ} (h : ∀ i, f (i + N) = f i) (j : ℕ) :
    ∑ i ∈ range N, f (j + i) = ∑ i ∈ range N, f i := by
  induction j with
  | zero => simp
  | succ j ih =>
    have e1 := sum_range_succ (fun i => f (j + i)) N
    have e2 := sum_range_succ' (fun i => f (j + i)) N
    simp only [h, add_zero] at e1 e2
    have e3 : ∑ i ∈ range N, f (j + 1 + i) = ∑ i ∈ range N, f (j + (i + 1)) :=
      sum_congr rfl fun i _ => by congr 1; ring
    linarith

/-- A run of `n * N + m` tasks is `n` frames and `m` tasks. -/
theorem sum_run {f : ℕ → ℝ} (h : ∀ i, f (i + N) = f i) (j n m : ℕ) :
    ∑ i ∈ range (n * N + m), f (j + i)
      = n * ∑ i ∈ range N, f i + ∑ i ∈ range m, f (j % N + i) := by
  have h' : ∀ i, f (j + (i + N)) = f (j + i) := fun i => by rw [← add_assoc, h]
  rw [sum_range_add, sum_frames (f := fun i => f (j + i)) h', sum_window h]
  congr 1
  refine sum_congr rfl fun i _ => ?_
  have e1 := add_frames h (n + j / N) (j % N + i)
  rw [← e1]
  congr 1
  have := Nat.mod_add_div j N
  rw [add_mul, mul_comm (j / N)]; omega

theorem sum_Icc_range (f : ℕ → ℝ) (j k : ℕ) :
    ∑ i ∈ Finset.Icc j k, f i = ∑ i ∈ range (k + 1 - j), f (j + i) := by
  have : Finset.Icc j k = Finset.Ico j (k+1) := by ext; simp
  rw [this, sum_Ico_eq_sum_range]

/-- For repeating frames, (b) says the same as its average and its runs of at
most `N - 1` tasks that start in the first frame. -/
theorem condB_iff_finite (hP : 0 ≤ P) (hS : 0 ≤ S) (h : Periodic N W O) :
    CondB B P S W O ↔
      B * ∑ i ∈ range N, O i ≤ P * ∑ i ∈ range N, W i ∧
      ∀ j k, j ≤ k → j < N → k + 1 < j + N →
        B * ∑ i ∈ Finset.Icc j k, O i ≤ P * (∑ i ∈ Finset.Icc j k, W i + S) := by
  have hN : 0 < N := by
    rcases Nat.eq_zero_or_pos N with rfl | h0
    · simpa using h.posW
    · exact h0
  constructor
  · refine fun hb => ⟨?_, fun j k hjk _ _ => hb j k hjk⟩
    by_contra hc
    have hd : 0 < B * ∑ i ∈ range N, O i - P * ∑ i ∈ range N, W i := by linarith
    obtain ⟨n, hn⟩ := exists_nat_gt
      (P * S / (B * ∑ i ∈ range N, O i - P * ∑ i ∈ range N, W i))
    have hn0 : 0 < n := by
      have : (0:ℝ) < n := lt_of_le_of_lt (div_nonneg (mul_nonneg hP hS) hd.le) hn
      exact_mod_cast this
    rw [div_lt_iff₀ hd] at hn
    have e := hb 0 (n * N - 1) (Nat.zero_le _)
    have hnN : n * N - 1 + 1 - 0 = n * N + 0 := by
      have := Nat.mul_pos hn0 hN
      omega
    rw [sum_Icc_range, sum_Icc_range, hnN, sum_run h.perO, sum_run h.perW] at e
    simp only [range_zero, sum_empty, add_zero] at e
    nlinarith
  · rintro ⟨havg, hshort⟩ j k hjk
    rw [sum_Icc_range, sum_Icc_range]
    have hdm := Nat.div_add_mod' (k + 1 - j) N
    rw [← hdm, sum_run h.perO, sum_run h.perW]
    set n := (k + 1 - j) / N
    have hmN := Nat.mod_lt (k + 1 - j) hN
    set m := (k + 1 - j) % N
    have hn : (0:ℝ) ≤ n := Nat.cast_nonneg n
    have e1 := mul_le_mul_of_nonneg_left havg hn
    have e2 : B * ∑ i ∈ range m, O (j % N + i) ≤ P * (∑ i ∈ range m, W (j % N + i) + S) := by
      rcases Nat.eq_zero_or_pos m with h0 | h0
      · rw [h0]; simpa using mul_nonneg hP hS
      · have hj := Nat.mod_lt j hN
        have := hshort (j % N) (j % N + m - 1) (by omega) hj (by omega)
        rw [sum_Icc_range, sum_Icc_range,
          show j % N + m - 1 + 1 - j % N = m by omega] at this
        exact this
    linarith

theorem sum_pos_of_eq_zero (hW : ∀ i, 0 ≤ W i) (hO : ∀ i, 0 ≤ O i) (hWO : ∀ i, 0 < W i + O i)
    (hS : 0 ≤ S) {j k : ℕ} (hjk : j ≤ k) (h0 : ∑ i ∈ Finset.Icc j k, W i + S = 0) :
    0 < ∑ i ∈ Finset.Icc j k, O i := by
  have h1 : W j ≤ ∑ i ∈ Finset.Icc j k, W i :=
    single_le_sum (fun i _ => hW i) (Finset.mem_Icc.2 ⟨le_rfl, hjk⟩)
  have h2 : O j ≤ ∑ i ∈ Finset.Icc j k, O i :=
    single_le_sum (fun i _ => hO i) (Finset.mem_Icc.2 ⟨le_rfl, hjk⟩)
  linarith [hWO j, hW j]

/-- **Corollary 2.**  The supremum in (c) is the largest of the average and the
ratios of the runs of at most `N - 1` tasks that start in the first frame. -/
theorem corollary2 (hS : 0 ≤ S)
    (hW : ∀ i, 0 ≤ W i) (hO : ∀ i, 0 ≤ O i) (hWO : ∀ i, 0 < W i + O i) (h : Periodic N W O) :
    (⨆ (j : ℕ) (k : ℕ) (_ : j ≤ k),
      ratio (∑ i ∈ Finset.Icc j k, O i) (∑ i ∈ Finset.Icc j k, W i + S)) =
    max (ratio (∑ i ∈ range N, O i) (∑ i ∈ range N, W i))
      (⨆ (j : ℕ) (k : ℕ) (_ : j ≤ k ∧ j < N ∧ k + 1 < j + N),
        ratio (∑ i ∈ Finset.Icc j k, O i) (∑ i ∈ Finset.Icc j k, W i + S)) := by
  refine eq_of_forall_ge_iff fun c => ?_
  rcases eq_or_ne c ⊤ with rfl | hc
  · simp
  obtain ⟨p, hp, rfl⟩ : ∃ p : ℝ, 0 ≤ p ∧ c = ENNReal.ofReal p :=
    ⟨c.toReal, ENNReal.toReal_nonneg, (ENNReal.ofReal_toReal hc).symm⟩
  have key : ∀ {x y : ℝ}, 0 ≤ y → (y = 0 → 0 < x) →
      (ratio x y ≤ ENNReal.ofReal p ↔ 1 * x ≤ p * y) := fun hy hxy => by
    simpa using mul_ratio_le_iff one_pos hp hy hxy
  have hnn : ∀ j k, 0 ≤ ∑ i ∈ Finset.Icc j k, W i + S := fun j k =>
    add_nonneg (sum_nonneg fun i _ => hW i) hS
  have hb := condB_iff_finite (B := 1) hp hS h
  simp only [CondB] at hb
  simp only [max_le_iff, iSup_le_iff]
  rw [key h.posW.le fun h0 => absurd h0 h.posW.ne']
  constructor
  · intro H
    have := hb.1 fun j k hjk =>
      (key (hnn j k) (sum_pos_of_eq_zero hW hO hWO hS hjk)).1 (H j k hjk)
    exact ⟨this.1, fun j k hj =>
      (key (hnn j k) (sum_pos_of_eq_zero hW hO hWO hS hj.1)).2 (this.2 j k hj.1 hj.2.1 hj.2.2)⟩
  · rintro ⟨H1, H2⟩ j k hjk
    refine (key (hnn j k) (sum_pos_of_eq_zero hW hO hWO hS hjk)).2 (hb.2 ⟨H1, ?_⟩ j k hjk)
    exact fun j k hjk hj hk =>
      (key (hnn j k) (sum_pos_of_eq_zero hW hO hWO hS hjk)).1 (H2 j k ⟨hjk, hj, hk⟩)

/-! ### Corollary 3: the smallest storage for a given speed -/

/-- `g k = B * (O 0 + ... + O (k-1)) - P * (W 0 + ... + W (k-1))`. -/
noncomputable def gap (B P : ℝ) (W O : ℕ → ℝ) (k : ℕ) : ℝ :=
  B * ∑ i ∈ range k, O i - P * ∑ i ∈ range k, W i

/-- `(1 / P) * sup_{j ≤ k} (g k - g j)`. -/
noncomputable def minStorage (B P : ℝ) (W O : ℕ → ℝ) : ℝ :=
  1 / P * ⨆ p : {p : ℕ × ℕ // p.1 ≤ p.2}, (gap B P W O p.1.2 - gap B P W O p.1.1)

theorem condB_iff_gap (hP : 0 < P) (hS : 0 ≤ S) :
    CondB B P S W O ↔ ∀ j k, j ≤ k → gap B P W O k - gap B P W O j ≤ P * S := by
  constructor
  · intro hb j k hjk
    have := gap_le hb hP hS (Nat.cast_nonneg j) (Nat.cast_le.2 hjk)
    simpa only [cum_nat, gap] using this
  · intro hg j k hjk
    have := hg j (k+1) (by omega)
    rw [sum_Icc_eq _ hjk, sum_Icc_eq _ hjk, cum_nat, cum_nat, cum_nat, cum_nat]
    simp only [gap] at this
    linarith

/-- When the average speed is enough, the gaps have an upper bound. -/
theorem gap_bdd (h : Periodic N W O)
    (havg : B * ∑ i ∈ range N, O i ≤ P * ∑ i ∈ range N, W i) :
    BddAbove (Set.range fun p : {p : ℕ × ℕ // p.1 ≤ p.2} =>
      gap B P W O p.1.2 - gap B P W O p.1.1) := by
  have hN : 0 < N := by
    rcases Nat.eq_zero_or_pos N with rfl | h0
    · simpa using h.posW
    · exact h0
  let f : ℕ → ℝ := fun i => B * O i - P * W i
  have hper : ∀ i, f (i + N) = f i := fun i => by simp only [f, h.perW, h.perO]
  have habs : ∀ i, |f (i + N)| = |f i| := fun i => by rw [hper]
  have hg : ∀ k, gap B P W O k = ∑ i ∈ range k, f i := fun k => by
    simp only [gap, f, sum_sub_distrib, mul_sum]
  refine ⟨∑ i ∈ range N, |f i|, ?_⟩
  rintro _ ⟨⟨⟨j, k⟩, hjk⟩, rfl⟩
  simp only at hjk ⊢
  rw [hg, hg, ← sum_Ico_eq_sub _ hjk, sum_Ico_eq_sum_range, ← Nat.div_add_mod' (k - j) N,
    sum_run hper]
  have e1 : ∑ i ∈ range N, f i ≤ 0 := by rw [← hg]; simp only [gap]; linarith
  have e2 : ((k - j) / N : ℕ) * ∑ i ∈ range N, f i ≤ 0 :=
    mul_nonpos_of_nonneg_of_nonpos (Nat.cast_nonneg _) e1
  have e3 : ∑ i ∈ range ((k - j) % N), f (j % N + i) ≤ ∑ i ∈ range N, |f (j % N + i)| :=
    (sum_le_sum fun i _ => le_abs_self _).trans
      (sum_le_sum_of_subset_of_nonneg (range_mono (Nat.mod_lt _ hN).le) fun i _ _ => abs_nonneg _)
  rw [sum_window (f := fun i => |f i|) habs] at e3
  linarith

/-- **Corollary 3.**  If `P` covers the average, `minStorage` is the smallest
storage with which some schedule satisfies the conditions.  Otherwise no storage
is enough. -/
theorem corollary3 (hB : 0 < B) (hP : 0 < P)
    (hW : ∀ i, 0 ≤ W i) (hO : ∀ i, 0 ≤ O i) (hWO : ∀ i, 0 < W i + O i) (h : Periodic N W O) :
    (B * ((∑ i ∈ range N, O i) / ∑ i ∈ range N, W i) ≤ P →
      IsLeast {S | 0 ≤ S ∧ CondA B P S W O} (minStorage B P W O)) ∧
    (P < B * ((∑ i ∈ range N, O i) / ∑ i ∈ range N, W i) →
      ∀ S, 0 ≤ S → ¬ CondA B P S W O) := by
  have hab : ∀ {S}, 0 ≤ S → (CondA B P S W O ↔ CondB B P S W O) := fun hS =>
    (theorem4_periodic hB hP hS hW hO hWO h).1
  constructor
  · intro havg
    rw [← mul_div_assoc, div_le_iff₀ h.posW] at havg
    have hbdd := gap_bdd h havg
    have h0 : 0 ≤ minStorage B P W O := by
      refine mul_nonneg (by positivity) ?_
      simpa using le_ciSup hbdd ⟨(0, 0), le_rfl⟩
    refine ⟨⟨h0, (hab h0).2 ((condB_iff_gap hP h0).2 fun j k hjk => ?_)⟩, ?_⟩
    · have e : P * minStorage B P W O = ⨆ p : {p : ℕ × ℕ // p.1 ≤ p.2},
          (gap B P W O p.1.2 - gap B P W O p.1.1) := by
        unfold minStorage; field_simp
      rw [e]
      exact le_ciSup hbdd ⟨(j, k), hjk⟩
    · rintro S ⟨hS, hA⟩
      have hg := (condB_iff_gap hP hS).1 ((hab hS).1 hA)
      have : Nonempty {p : ℕ × ℕ // p.1 ≤ p.2} := ⟨⟨(0, 0), le_rfl⟩⟩
      have := ciSup_le (f := fun p : {p : ℕ × ℕ // p.1 ≤ p.2} =>
        gap B P W O p.1.2 - gap B P W O p.1.1) fun p => hg p.1.1 p.1.2 p.2
      unfold minStorage
      rw [one_div, inv_mul_le_iff₀ hP]
      exact this
  · intro hlt S hS hA
    rw [← mul_div_assoc, lt_div_iff₀ h.posW] at hlt
    linarith [((condB_iff_finite hP.le hS h).1 ((hab hS).1 hA)).1]

/-! ### Corollary 4: no storage -/

/-- **Corollary 4.**  With `S = 0` and all `W i > 0`, the condition is
`P ≥ B * O i / W i` for each task.  With one `W i = 0`, no `P` is enough. -/
theorem corollary4 (hB : 0 < B) (hP : 0 < P)
    (hW : ∀ i, 0 ≤ W i) (hO : ∀ i, 0 ≤ O i) (hWO : ∀ i, 0 < W i + O i) (hdiv : Unbounded W) :
    ((∀ i, 0 < W i) → (CondA B P 0 W O ↔ ∀ i, B * (O i / W i) ≤ P)) ∧
    ((∃ i, W i = 0) → ¬ CondA B P 0 W O) := by
  have hab := (theorem4 hB hP le_rfl hW hO hWO hdiv).1
  constructor
  · intro hpos
    rw [hab]
    have hi : ∀ i, B * (O i / W i) ≤ P ↔ B * O i ≤ P * W i := fun i => by
      rw [← mul_div_assoc, div_le_iff₀ (hpos i)]
    simp only [hi]
    constructor
    · intro hb i; simpa using hb i i le_rfl
    · intro hall j k _
      rw [add_zero, mul_sum, mul_sum]
      exact sum_le_sum fun i _ => hall i
  · rintro ⟨i, hi⟩ hA
    have h1 := hab.1 hA i i le_rfl
    have h2 := hWO i
    simp only [Finset.Icc_self, sum_singleton, hi, add_zero, mul_zero, zero_add] at h1 h2
    linarith [mul_pos hB h2]

end Continuous4

#print axioms Continuous4.corollary1
#print axioms Continuous4.corollary2
#print axioms Continuous4.corollary3
#print axioms Continuous4.corollary4

import RavenwoodsNpuMathlib.Progress

/-!
# Theorem 4: when a storage of size `S` is enough (continuous form)

Task `i` (`i = 0, 1, 2, ...`) uses `W i` weights and does `O i` operations.
Weights arrive at the constant speed `B`, at most `P` operations are done per
unit of time, and at most `S` weights can wait.  `cum W s` and `cum O s` are the
weights used and the operations done up to the progress `s`.
-/

open Finset Set

namespace Continuous4

/-- A schedule gives the progress at each time `t ≥ 0`.  It starts at `0` and
never decreases.  It need not be continuous. -/
structure IsSchedule (σ : ℝ → ℝ) : Prop where
  nonneg : ∀ t, 0 ≤ t → 0 ≤ σ t
  mono : ∀ t₁ t₂, 0 ≤ t₁ → t₁ ≤ t₂ → σ t₁ ≤ σ t₂
  zero : σ 0 = 0

/-- Condition 1: weights are used only after they arrive. -/
def Causal (B : ℝ) (W : ℕ → ℝ) (σ : ℝ → ℝ) : Prop :=
  ∀ t, 0 ≤ t → cum W (σ t) ≤ B * t

/-- Condition 2: the weights that wait fit in the storage. -/
def Stored (B S : ℝ) (W : ℕ → ℝ) (σ : ℝ → ℝ) : Prop :=
  ∀ t, 0 ≤ t → B * t - cum W (σ t) ≤ S

/-- Condition 3: at most `P` operations are done per unit of time. -/
def Speed (P : ℝ) (O : ℕ → ℝ) (σ : ℝ → ℝ) : Prop :=
  ∀ t₁ t₂, 0 ≤ t₁ → t₁ ≤ t₂ → cum O (σ t₂) - cum O (σ t₁) ≤ P * (t₂ - t₁)

/-- (a) Some schedule satisfies the conditions 1, 2 and 3. -/
def CondA (B P S : ℝ) (W O : ℕ → ℝ) : Prop :=
  ∃ σ, IsSchedule σ ∧ Causal B W σ ∧ Stored B S W σ ∧ Speed P O σ

/-- (b) The inequality for every run of tasks `j..k`. -/
def CondB (B P S : ℝ) (W O : ℕ → ℝ) : Prop :=
  ∀ j k, j ≤ k → B * ∑ i ∈ Finset.Icc j k, O i ≤ P * (∑ i ∈ Finset.Icc j k, W i + S)

/-- A ratio in `[0, ∞]`, where a ratio with denominator `0` is `∞`. -/
noncomputable def ratio (x y : ℝ) : ENNReal := if y = 0 then ⊤ else ENNReal.ofReal (x / y)

/-- (c) `P ≥ B * sup_{j ≤ k} (O j + ... + O k) / (W j + ... + W k + S)`. -/
def CondC (B P S : ℝ) (W O : ℕ → ℝ) : Prop :=
  ENNReal.ofReal B * (⨆ (j : ℕ) (k : ℕ) (_ : j ≤ k),
      ratio (∑ i ∈ Finset.Icc j k, O i) (∑ i ∈ Finset.Icc j k, W i + S))
    ≤ ENNReal.ofReal P

/-- The weights of the tasks add up beyond any bound. -/
def Unbounded (W : ℕ → ℝ) : Prop := ∀ c : ℝ, ∃ n : ℕ, c ≤ ∑ i ∈ range n, W i

variable {B P S : ℝ} {W O : ℕ → ℝ}

/-! ### (b) ⇔ (c) -/

theorem mul_ratio_le_iff (hB : 0 < B) (hP : 0 ≤ P) {x y : ℝ} (hy : 0 ≤ y)
    (hxy : y = 0 → 0 < x) :
    ENNReal.ofReal B * ratio x y ≤ ENNReal.ofReal P ↔ B * x ≤ P * y := by
  unfold ratio
  split
  · next h =>
    have h1 : ENNReal.ofReal B * ⊤ = ⊤ := ENNReal.mul_top (by simpa using hB)
    rw [h1, h]
    constructor
    · intro h2; exact absurd (top_le_iff.1 h2) ENNReal.ofReal_ne_top
    · intro h2; nlinarith [mul_pos hB (hxy h)]
  · next h =>
    have hy' : 0 < y := lt_of_le_of_ne hy (Ne.symm h)
    rw [← ENNReal.ofReal_mul hB.le, ENNReal.ofReal_le_ofReal_iff hP, ← mul_div_assoc,
      div_le_iff₀ hy']

/-- **Theorem 4, (b) ⇔ (c).** -/
theorem condB_iff_condC (hB : 0 < B) (hP : 0 < P) (hS : 0 ≤ S)
    (hW : ∀ i, 0 ≤ W i) (hO : ∀ i, 0 ≤ O i) (hWO : ∀ i, 0 < W i + O i) :
    CondB B P S W O ↔ CondC B P S W O := by
  unfold CondB CondC
  simp only [ENNReal.mul_iSup, iSup_le_iff]
  refine forall_congr' fun j => forall_congr' fun k => forall_congr' fun hjk => ?_
  have hWs : 0 ≤ ∑ i ∈ Finset.Icc j k, W i := sum_nonneg fun i _ => hW i
  refine (mul_ratio_le_iff hB hP.le (by linarith) fun h0 => ?_).symm
  have h1 : W j ≤ ∑ i ∈ Finset.Icc j k, W i :=
    single_le_sum (fun i _ => hW i) (Finset.mem_Icc.2 ⟨le_rfl, hjk⟩)
  have h2 : O j ≤ ∑ i ∈ Finset.Icc j k, O i :=
    single_le_sum (fun i _ => hO i) (Finset.mem_Icc.2 ⟨le_rfl, hjk⟩)
  linarith [hWO j, hW j]

/-! ### (a) ⇒ (b) -/

/-- Under the conditions 1 and 3, the progress `s` is not reached before the
weights up to `r` have arrived and the operations from `r` to `s` are done. -/
theorem reach_lower (hB : 0 < B) (hP : 0 < P)
    (hW : ∀ i, 0 ≤ W i) (hO : ∀ i, 0 ≤ O i) {σ : ℝ → ℝ} (hσ : IsSchedule σ)
    (h1 : Causal B W σ) (h3 : Speed P O σ) {r s t : ℝ} (hr : 0 ≤ r) (hrs : r ≤ s)
    (ht : 0 ≤ t) (hst : s ≤ σ t) :
    cum W r / B + (cum O s - cum O r) / P ≤ t := by
  -- while `σ` is at most `r`, the work from `r` to `s` is still to be done
  have work : ∀ t₁, 0 ≤ t₁ → t₁ ≤ t → σ t₁ ≤ r → t₁ + (cum O s - cum O r) / P ≤ t := by
    intro t₁ h0 hle hσr
    have e1 := h3 t₁ t h0 hle
    have e2 := cum_mono hO (hσ.nonneg _ h0) hσr
    have e3 := cum_mono hO (hr.trans hrs) hst
    have : (cum O s - cum O r) / P ≤ t - t₁ := by
      rw [div_le_iff₀ hP]; nlinarith
    linarith
  have start : cum W r ≤ B * t := (cum_mono hW hr (hrs.trans hst)).trans (h1 t ht)
  rcases (div_nonneg (cum_nonneg hW hr) hB.le).eq_or_lt with h0 | h0
  · rw [← h0]
    exact work 0 le_rfl ht (hσ.zero.le.trans hr)
  · suffices h : ∀ t₁, 0 ≤ t₁ → t₁ < cum W r / B → t₁ ≤ t - (cum O s - cum O r) / P by
      have : cum W r / B ≤ t - (cum O s - cum O r) / P := by
        by_contra hc
        obtain ⟨x, hx1, hx2⟩ := exists_between (max_lt (not_le.1 hc) h0)
        have := h x ((le_max_right _ _).trans hx1.le) hx2
        linarith [le_max_left (t - (cum O s - cum O r) / P) 0]
      linarith
    intro t₁ h0' hlt
    rw [lt_div_iff₀ hB] at hlt
    have hle : t₁ ≤ t := by nlinarith
    have hσr : σ t₁ ≤ r := by
      by_contra hc
      have e1 := cum_mono hW hr (not_le.1 hc).le
      have e2 := h1 t₁ h0'
      nlinarith
    linarith [work t₁ h0' hle hσr]

/-- **Theorem 4, (a) ⇒ (b).** -/
theorem condB_of_condA (hB : 0 < B) (hP : 0 < P) (hS : 0 ≤ S)
    (hW : ∀ i, 0 ≤ W i) (hO : ∀ i, 0 ≤ O i) (h : CondA B P S W O) : CondB B P S W O := by
  obtain ⟨σ, hσ, h1, h2, h3⟩ := h
  intro j k hjk
  rw [sum_Icc_eq _ hjk, sum_Icc_eq _ hjk]
  have hj : (0:ℝ) ≤ (j:ℝ) := Nat.cast_nonneg j
  have hjk' : (j:ℝ) ≤ ((k+1 : ℕ):ℝ) := by exact_mod_cast (by omega : j ≤ k+1)
  -- any time after `(cum W s + S) / B` is late enough to have reached `s`
  have late : ∀ t, (cum W ((k+1 : ℕ):ℝ) + S) / B < t →
      cum W j / B + (cum O ((k+1 : ℕ):ℝ) - cum O j) / P ≤ t := by
    intro t ht
    have ht0 : 0 ≤ t :=
      (div_nonneg (add_nonneg (cum_nonneg hW (hj.trans hjk')) hS) hB.le).trans ht.le
    refine reach_lower hB hP hW hO hσ h1 h3 hj hjk' ht0 ?_
    by_contra hc
    have e1 := cum_mono hW (hσ.nonneg t ht0) (not_le.1 hc).le
    have e2 := h2 t ht0
    rw [div_lt_iff₀ hB] at ht
    nlinarith
  have key := le_of_forall_gt_imp_ge_of_dense late
  rw [div_add_div _ _ hB.ne' hP.ne', div_le_div_iff₀ (mul_pos hB hP) hB] at key
  have : B * (cum W j * P + B * (cum O ((k+1 : ℕ):ℝ) - cum O j))
      ≤ B * ((cum W ((k+1 : ℕ):ℝ) + S) * P) := by linarith
  linarith [le_of_mul_le_mul_left this hB]

/-! ### The time at which the full speed reaches the progress `s` -/

/-- `tau s = max_{0 ≤ r ≤ s} (cum W r / B + (cum O s - cum O r) / P)`. -/
noncomputable def tau (B P : ℝ) (W O : ℕ → ℝ) (s : ℝ) : ℝ :=
  sSup ((fun r => cum W r / B + (cum O s - cum O r) / P) '' Icc 0 s)

/-- The supremum in `tau` is a maximum. -/
theorem tau_spec (B P : ℝ) (W O : ℕ → ℝ) {s : ℝ} (hs : 0 ≤ s) :
    (∃ r, 0 ≤ r ∧ r ≤ s ∧ tau B P W O s = cum W r / B + (cum O s - cum O r) / P) ∧
    ∀ r, 0 ≤ r → r ≤ s → cum W r / B + (cum O s - cum O r) / P ≤ tau B P W O s := by
  have hc : ContinuousOn (fun r => cum W r / B + (cum O s - cum O r) / P) (Icc 0 s) := by
    have h1 := (cum_continuousOn W).mono (Icc_subset_Ici_self : Icc 0 s ⊆ Ici 0)
    have h2 := (cum_continuousOn O).mono (Icc_subset_Ici_self : Icc 0 s ⊆ Ici 0)
    fun_prop
  have hK := isCompact_Icc.image_of_continuousOn hc
  constructor
  · obtain ⟨r, hr, h⟩ := hK.sSup_mem ((Set.nonempty_Icc.2 hs).image _)
    exact ⟨r, hr.1, hr.2, h.symm⟩
  · intro r h0 hr
    exact le_csSup hK.bddAbove ⟨r, ⟨h0, hr⟩, rfl⟩

theorem le_tau (B P : ℝ) (W O : ℕ → ℝ) {s : ℝ} (hs : 0 ≤ s) : cum W s / B ≤ tau B P W O s := by
  simpa using (tau_spec B P W O hs).2 s hs le_rfl

theorem tau_zero (B P : ℝ) (W O : ℕ → ℝ) : tau B P W O 0 = 0 := by
  obtain ⟨r, h0, h1, h⟩ := (tau_spec B P W O le_rfl).1
  obtain rfl : r = 0 := le_antisymm h1 h0
  simpa [cum_zero] using h

/-- The inequality (★). -/
theorem tau_step (B P : ℝ) (W O : ℕ → ℝ) {s s' : ℝ} (hs : 0 ≤ s) (h : s ≤ s') :
    tau B P W O s + (cum O s' - cum O s) / P ≤ tau B P W O s' := by
  obtain ⟨r, h0, h1, e⟩ := (tau_spec B P W O hs).1
  have := (tau_spec B P W O (hs.trans h)).2 r h0 (h1.trans h)
  rw [e]
  calc _ = cum W r / B + (cum O s' - cum O r) / P := by ring
    _ ≤ _ := this

theorem tau_mono (hP : 0 < P) (hO : ∀ i, 0 ≤ O i) {s s' : ℝ} (hs : 0 ≤ s) (h : s ≤ s') :
    tau B P W O s ≤ tau B P W O s' := by
  have h1 := tau_step B P W O hs h
  have h2 : 0 ≤ (cum O s' - cum O s) / P :=
    div_nonneg (sub_nonneg.2 (cum_mono hO hs h)) hP.le
  linarith

/-- `tau` grows no faster than `cum W / B + cum O / P`. -/
theorem tau_growth (hB : 0 < B) (hP : 0 < P) (hW : ∀ i, 0 ≤ W i) (hO : ∀ i, 0 ≤ O i)
    {s s' : ℝ} (hs : 0 ≤ s) (h : s ≤ s') :
    tau B P W O s' - tau B P W O s
      ≤ (cum W s' / B + cum O s' / P) - (cum W s / B + cum O s / P) := by
  obtain ⟨r, h0, h1, e⟩ := (tau_spec B P W O (hs.trans h)).1
  have hWm : cum W s / B ≤ cum W s' / B := by gcongr; exact cum_mono hW hs h
  rw [e, sub_div]
  rcases le_total r s with hr | hr
  · have := (tau_spec B P W O hs).2 r h0 hr
    rw [sub_div] at this
    linarith
  · have e1 : cum W r / B ≤ cum W s' / B := by gcongr; exact cum_mono hW h0 h1
    have e2 : cum O s / P ≤ cum O r / P := by gcongr; exact cum_mono hO hs hr
    have := le_tau B P W O hs
    linarith

theorem tau_continuousOn (hB : 0 < B) (hP : 0 < P) (hW : ∀ i, 0 ≤ W i) (hO : ∀ i, 0 ≤ O i) :
    ContinuousOn (tau B P W O) (Ici 0) := by
  have hc : ContinuousOn (fun s => cum W s / B + cum O s / P) (Ici 0) := by
    have h1 := cum_continuousOn W
    have h2 := cum_continuousOn O
    fun_prop
  rw [Metric.continuousOn_iff] at hc ⊢
  intro b hb ε hε
  obtain ⟨δ, hδ, h⟩ := hc b hb ε hε
  refine ⟨δ, hδ, fun a ha hab => lt_of_le_of_lt ?_ (h a ha hab)⟩
  rw [Real.dist_eq, Real.dist_eq]
  rcases le_total a b with hle | hle
  · have e1 := tau_mono (B := B) (W := W) hP hO ha hle
    have e2 := tau_growth hB hP hW hO ha hle
    rw [abs_sub_comm, abs_of_nonneg (by linarith), abs_sub_comm]
    exact e2.trans (le_abs_self _)
  · have e1 := tau_mono (B := B) (W := W) hP hO hb hle
    have e2 := tau_growth hB hP hW hO hb hle
    rw [abs_of_nonneg (by linarith)]
    exact e2.trans (le_abs_self _)

/-! ### The full speed schedule -/

/-- `sigma t = max {s ≥ 0 | tau s ≤ t}`. -/
noncomputable def sigma (B P : ℝ) (W O : ℕ → ℝ) (t : ℝ) : ℝ :=
  sSup {s | 0 ≤ s ∧ tau B P W O s ≤ t}

theorem exists_tau_gt (hB : 0 < B) (hdiv : Unbounded W) (t : ℝ) :
    ∃ s, 0 ≤ s ∧ t < tau B P W O s := by
  obtain ⟨n, hn⟩ := hdiv (B * (t + 1))
  refine ⟨n, Nat.cast_nonneg n, ?_⟩
  have h1 := le_tau B P W O (Nat.cast_nonneg n : (0:ℝ) ≤ n)
  rw [cum_nat, div_le_iff₀ hB] at h1
  by_contra hc
  nlinarith [not_lt.1 hc]

theorem sigma_bdd (hB : 0 < B) (hP : 0 < P) (hO : ∀ i, 0 ≤ O i) (hdiv : Unbounded W) (t : ℝ) :
    BddAbove {s | 0 ≤ s ∧ tau B P W O s ≤ t} := by
  obtain ⟨x, hx0, hx⟩ := exists_tau_gt (P := P) (O := O) hB hdiv t
  refine ⟨x, fun s hs => ?_⟩
  by_contra hc
  linarith [tau_mono (B := B) (W := W) hP hO hx0 (not_le.1 hc).le, hs.2]

theorem le_sigma (hB : 0 < B) (hP : 0 < P) (hO : ∀ i, 0 ≤ O i) (hdiv : Unbounded W) {s t : ℝ}
    (hs : 0 ≤ s) (h : tau B P W O s ≤ t) : s ≤ sigma B P W O t :=
  le_csSup (sigma_bdd hB hP hO hdiv t) ⟨hs, h⟩

theorem sigma_nonneg (hB : 0 < B) (hP : 0 < P) (hO : ∀ i, 0 ≤ O i) (hdiv : Unbounded W) {t : ℝ}
    (ht : 0 ≤ t) : 0 ≤ sigma B P W O t :=
  le_sigma hB hP hO hdiv le_rfl (by rwa [tau_zero])

/-- The full speed schedule reaches the progress `sigma t` exactly at `t`. -/
theorem tau_sigma (hB : 0 < B) (hP : 0 < P) (hW : ∀ i, 0 ≤ W i) (hO : ∀ i, 0 ≤ O i)
    (hdiv : Unbounded W) {t : ℝ} (ht : 0 ≤ t) : tau B P W O (sigma B P W O t) = t := by
  obtain ⟨x, hx0, hx⟩ := exists_tau_gt (P := P) (O := O) hB hdiv t
  -- `t` is a value of `tau`
  obtain ⟨m, hm, hmt⟩ := intermediate_value_Icc hx0
    ((tau_continuousOn hB hP hW hO).mono Icc_subset_Ici_self)
    (show t ∈ Icc (tau B P W O 0) (tau B P W O x) from ⟨by rwa [tau_zero], hx.le⟩)
  have h1 : t ≤ tau B P W O (sigma B P W O t) := by
    rw [← hmt] at *
    exact tau_mono hP hO hm.1 (le_sigma hB hP hO hdiv hm.1 le_rfl)
  -- the supremum belongs to the set, which is closed
  have hcl : IsClosed {s | 0 ≤ s ∧ tau B P W O s ≤ t} :=
    (tau_continuousOn hB hP hW hO).preimage_isClosed_of_isClosed isClosed_Ici isClosed_Iic
  have h2 := hcl.csSup_mem ⟨0, le_rfl, by rwa [tau_zero]⟩ (sigma_bdd hB hP hO hdiv t)
  exact le_antisymm h2.2 h1

theorem sigma_isSchedule (hB : 0 < B) (hP : 0 < P) (hW : ∀ i, 0 ≤ W i) (hO : ∀ i, 0 ≤ O i)
    (hWO : ∀ i, 0 < W i + O i) (hdiv : Unbounded W) : IsSchedule (sigma B P W O) where
  nonneg _ ht := sigma_nonneg hB hP hO hdiv ht
  mono t₁ t₂ h0 h := le_sigma hB hP hO hdiv (sigma_nonneg hB hP hO hdiv h0)
    ((tau_sigma hB hP hW hO hdiv h0).le.trans h)
  zero := by
    have h0 := sigma_nonneg (P := P) (O := O) hB hP hO hdiv (le_refl (0:ℝ))
    by_contra hne
    have hpos := lt_of_le_of_ne h0 (Ne.symm hne)
    have h1 := tau_sigma hB hP hW hO hdiv (le_refl (0:ℝ))
    have h2 := le_tau B P W O h0
    have h3 := (tau_spec B P W O h0).2 0 le_rfl h0
    have h4 := cum_strict hW hO hWO le_rfl hpos
    simp only [cum_zero, zero_div, sub_zero, zero_add, h1] at h2 h3 h4
    rw [div_le_iff₀ hB] at h2
    rw [div_le_iff₀ hP] at h3
    linarith

theorem sigma_causal (hB : 0 < B) (hP : 0 < P) (hW : ∀ i, 0 ≤ W i) (hO : ∀ i, 0 ≤ O i)
    (hdiv : Unbounded W) : Causal B W (sigma B P W O) := by
  intro t ht
  have h := le_tau B P W O (sigma_nonneg (P := P) (O := O) hB hP hO hdiv ht)
  rw [tau_sigma hB hP hW hO hdiv ht, div_le_iff₀ hB] at h
  linarith

theorem sigma_speed (hB : 0 < B) (hP : 0 < P) (hW : ∀ i, 0 ≤ W i) (hO : ∀ i, 0 ≤ O i)
    (hdiv : Unbounded W) : Speed P O (sigma B P W O) := by
  intro t₁ t₂ h0 h
  have hs := sigma_nonneg (P := P) (O := O) hB hP hO hdiv h0
  have hle : sigma B P W O t₁ ≤ sigma B P W O t₂ :=
    le_sigma hB hP hO hdiv hs ((tau_sigma hB hP hW hO hdiv h0).le.trans h)
  have e := tau_step B P W O hs hle
  rw [tau_sigma hB hP hW hO hdiv h0, tau_sigma hB hP hW hO hdiv (h0.trans h)] at e
  have : (cum O (sigma B P W O t₂) - cum O (sigma B P W O t₁)) / P ≤ t₂ - t₁ := by linarith
  rw [div_le_iff₀ hP] at this
  linarith

/-- The lemma on real `r ≤ s`, for `B * cum O - P * cum W`. -/
theorem gap_le (hb : CondB B P S W O) (hP : 0 < P) (hS : 0 ≤ S) {r s : ℝ} (hr : 0 ≤ r)
    (hrs : r ≤ s) :
    (B * cum O s - P * cum W s) - (B * cum O r - P * cum W r) ≤ P * S := by
  rw [← cum_sub, ← cum_sub]
  refine cum_diff_le _ _ (fun j k hjk => ?_) hr hrs
  rcases hjk.eq_or_lt with rfl | hlt
  · simpa using mul_nonneg hP.le hS
  · obtain ⟨k, rfl⟩ : ∃ m, k = m + 1 := ⟨k - 1, by omega⟩
    have h := hb j k (by omega)
    rw [sum_Icc_eq _ (by omega), sum_Icc_eq _ (by omega)] at h
    rw [cum_sub, cum_sub]
    linarith

theorem sigma_stored (hB : 0 < B) (hP : 0 < P) (hS : 0 ≤ S) (hW : ∀ i, 0 ≤ W i)
    (hO : ∀ i, 0 ≤ O i) (hdiv : Unbounded W) (hb : CondB B P S W O) :
    Stored B S W (sigma B P W O) := by
  intro t ht
  have hs := sigma_nonneg (P := P) (O := O) hB hP hO hdiv ht
  obtain ⟨r, h0, h1, e⟩ := (tau_spec B P W O hs).1
  rw [tau_sigma hB hP hW hO hdiv ht] at e
  have hg := gap_le hb hP hS h0 h1
  have e' : P * (B * t) = P * cum W r + B * (cum O (sigma B P W O t) - cum O r) := by
    generalize sigma B P W O t = x at e ⊢
    rw [e]; field_simp
  refine le_of_mul_le_mul_left ?_ hP
  linarith

/-- **Theorem 4, (b) ⇒ (a).** -/
theorem condA_of_condB (hB : 0 < B) (hP : 0 < P) (hS : 0 ≤ S)
    (hW : ∀ i, 0 ≤ W i) (hO : ∀ i, 0 ≤ O i) (hWO : ∀ i, 0 < W i + O i) (hdiv : Unbounded W)
    (hb : CondB B P S W O) : CondA B P S W O :=
  ⟨sigma B P W O, sigma_isSchedule hB hP hW hO hWO hdiv, sigma_causal hB hP hW hO hdiv,
    sigma_stored hB hP hS hW hO hdiv hb, sigma_speed hB hP hW hO hdiv⟩

/-- **Theorem 4.**  (a) ⇔ (b) and (b) ⇔ (c). -/
theorem theorem4 (hB : 0 < B) (hP : 0 < P) (hS : 0 ≤ S)
    (hW : ∀ i, 0 ≤ W i) (hO : ∀ i, 0 ≤ O i) (hWO : ∀ i, 0 < W i + O i) (hdiv : Unbounded W) :
    (CondA B P S W O ↔ CondB B P S W O) ∧ (CondB B P S W O ↔ CondC B P S W O) :=
  ⟨⟨condB_of_condA hB hP hS hW hO, condA_of_condB hB hP hS hW hO hWO hdiv⟩,
    condB_iff_condC hB hP hS hW hO hWO⟩

/-- **Proposition 5.**  A schedule `σ` that satisfies the conditions 1 and 3 does
not reach any progress `s` before `tau s`.  So it is never ahead of `sigma`, and
at least as many weights wait. -/
theorem proposition5 (hB : 0 < B) (hP : 0 < P)
    (hW : ∀ i, 0 ≤ W i) (hO : ∀ i, 0 ≤ O i) (hdiv : Unbounded W)
    {σ : ℝ → ℝ} (hσ : IsSchedule σ) (h1 : Causal B W σ) (h3 : Speed P O σ) :
    (∀ s t, 0 ≤ s → 0 ≤ t → s ≤ σ t → tau B P W O s ≤ t) ∧
    ∀ t, 0 ≤ t → σ t ≤ sigma B P W O t ∧
      B * t - cum W (sigma B P W O t) ≤ B * t - cum W (σ t) := by
  have key : ∀ s t, 0 ≤ s → 0 ≤ t → s ≤ σ t → tau B P W O s ≤ t := by
    intro s t hs ht hst
    obtain ⟨r, h0, hr, e⟩ := (tau_spec B P W O hs).1
    rw [e]
    exact reach_lower hB hP hW hO hσ h1 h3 h0 hr ht hst
  refine ⟨key, fun t ht => ?_⟩
  have hle := le_sigma hB hP hO hdiv (hσ.nonneg t ht) (key _ t (hσ.nonneg t ht) ht le_rfl)
  exact ⟨hle, by linarith [cum_mono hW (hσ.nonneg t ht) hle]⟩

/-- If any schedule satisfies the three conditions, the full speed one does. -/
theorem sigma_is_enough (hB : 0 < B) (hP : 0 < P)
    (hW : ∀ i, 0 ≤ W i) (hO : ∀ i, 0 ≤ O i) (hdiv : Unbounded W)
    {σ : ℝ → ℝ} (hσ : IsSchedule σ) (h1 : Causal B W σ) (h2 : Stored B S W σ)
    (h3 : Speed P O σ) : Stored B S W (sigma B P W O) := fun t ht =>
  (((proposition5 hB hP hW hO hdiv hσ h1 h3).2 t ht).2).trans (h2 t ht)

/-! ### Periodic tasks -/

/-- Frames of `N` tasks that repeat, with a positive weight per frame. -/
structure Periodic (N : ℕ) (W O : ℕ → ℝ) : Prop where
  perW : ∀ i, W (i + N) = W i
  perO : ∀ i, O (i + N) = O i
  posW : 0 < ∑ i ∈ range N, W i

theorem add_frames {f : ℕ → ℝ} {N : ℕ} (h : ∀ i, f (i + N) = f i) (n i : ℕ) :
    f (i + n * N) = f i := by
  induction n generalizing i with
  | zero => simp
  | succ n ih => rw [Nat.succ_mul, ← add_assoc, h, ih]

theorem sum_frames {f : ℕ → ℝ} {N : ℕ} (h : ∀ i, f (i + N) = f i) (n : ℕ) :
    ∑ i ∈ range (n * N), f i = n * ∑ i ∈ range N, f i := by
  induction n with
  | zero => simp
  | succ n ih =>
    rw [Nat.succ_mul, sum_range_add, ih]
    simp only [add_comm (n * N), add_frames h]
    push_cast; ring

/-- The weights of repeating frames add up beyond any bound. -/
theorem Periodic.unbounded {N : ℕ} (h : Periodic N W O) : Unbounded W := by
  intro c
  obtain ⟨n, hn⟩ := exists_nat_ge (c / ∑ i ∈ range N, W i)
  exact ⟨n * N, by rw [sum_frames h.perW]; exact (div_le_iff₀ h.posW).1 hn⟩

/-- **Theorem 4** for repeating frames. -/
theorem theorem4_periodic {N : ℕ} (hB : 0 < B) (hP : 0 < P) (hS : 0 ≤ S)
    (hW : ∀ i, 0 ≤ W i) (hO : ∀ i, 0 ≤ O i) (hWO : ∀ i, 0 < W i + O i) (h : Periodic N W O) :
    (CondA B P S W O ↔ CondB B P S W O) ∧ (CondB B P S W O ↔ CondC B P S W O) :=
  theorem4 hB hP hS hW hO hWO h.unbounded

/-! ### The growth of `cum W` cannot be dropped -/

/-- With `W i = O i = 1 / 2^(i+1)` and `B = P = 1`, all the other assumptions and
(b) hold for every `S ≥ 0`, and (a) fails. -/
theorem unbounded_is_needed {S : ℝ} (hS : 0 ≤ S) :
    let W : ℕ → ℝ := fun i => (1/2) ^ (i+1)
    (∀ i, 0 < W i) ∧ CondB 1 1 S W W ∧ ¬ CondA 1 1 S W W := by
  intro W
  have hpos : ∀ i, 0 < W i := fun i => by positivity
  refine ⟨hpos, fun j k _ => by linarith, ?_⟩
  rintro ⟨σ, hσ, -, h2, -⟩
  have hsum : ∀ n, ∑ i ∈ range n, W i = 1 - (1/2) ^ n := by
    intro n
    induction n with
    | zero => simp
    | succ n ih => rw [sum_range_succ, ih]; simp only [W]; ring
  have ht : 0 ≤ S + 2 := by linarith
  obtain ⟨n, hn⟩ := exists_nat_ge (σ (S+2))
  have e1 := cum_mono (fun i => (hpos i).le) (hσ.nonneg _ ht) hn
  rw [cum_nat, hsum] at e1
  have e2 := h2 _ ht
  have e3 : (0:ℝ) < (1/2) ^ n := by positivity
  linarith

end Continuous4

#print axioms Continuous4.condB_iff_condC
#print axioms Continuous4.condB_of_condA
#print axioms Continuous4.condA_of_condB
#print axioms Continuous4.theorem4
#print axioms Continuous4.proposition5
#print axioms Continuous4.sigma_is_enough
#print axioms Continuous4.Periodic.unbounded
#print axioms Continuous4.theorem4_periodic
#print axioms Continuous4.unbounded_is_needed

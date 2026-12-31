import Mathlib

/-!
# Piecewise linear totals

`cum f` is the total of `f` up to a real progress `s`: it is `0` at `0`, and on
each interval `[i, i+1]` it is linear with slope `f i`.  Tasks are numbered from
`0`, so `f i` here is the amount of task `i+1` when tasks are numbered from `1`.
-/

open Finset Set

namespace Continuous4

/-- The total of `f` up to the progress `s`. -/
noncomputable def cum (f : ℕ → ℝ) (s : ℝ) : ℝ :=
  ∑ i ∈ range ⌊s⌋₊, f i + (s - ⌊s⌋₊) * f ⌊s⌋₊

theorem cum_nat (f : ℕ → ℝ) (n : ℕ) : cum f n = ∑ i ∈ range n, f i := by simp [cum]

theorem cum_zero (f : ℕ → ℝ) : cum f 0 = 0 := by simpa using cum_nat f 0

/-- `cum f` is linear with slope `f i` on `[i, i+1]`, both ends included. -/
theorem cum_piece (f : ℕ → ℝ) (i : ℕ) {s : ℝ} (h1 : (i:ℝ) ≤ s) (h2 : s ≤ i + 1) :
    cum f s = cum f i + (s - i) * f i := by
  rcases h2.lt_or_eq with h | h
  · have : ⌊s⌋₊ = i := (Nat.floor_eq_iff (by linarith [(Nat.cast_nonneg i : (0:ℝ) ≤ i)])).2 ⟨h1, h⟩
    rw [cum_nat, cum, this]
  · have : s = ((i+1 : ℕ) : ℝ) := by push_cast; exact h
    rw [this, cum_nat, cum_nat, sum_range_succ]
    push_cast; ring

/-- The two properties above determine `cum f` on `[0, ∞)`. -/
theorem cum_unique (f : ℕ → ℝ) (F : ℝ → ℝ) (h0 : F 0 = 0)
    (h : ∀ i : ℕ, ∀ s : ℝ, (i:ℝ) ≤ s → s ≤ i + 1 → F s = F i + (s - i) * f i) :
    ∀ s, 0 ≤ s → F s = cum f s := by
  have hn : ∀ n : ℕ, F n = cum f n := by
    intro n
    induction n with
    | zero => simpa [cum_zero] using h0
    | succ n ih =>
      have e1 := h n ((n+1 : ℕ) : ℝ) (by push_cast; linarith) (by push_cast; linarith)
      have e2 := cum_piece f n (s := ((n+1 : ℕ) : ℝ)) (by push_cast; linarith)
        (by push_cast; linarith)
      rw [e1, e2, ih]
  intro s hs
  have h1 := Nat.floor_le hs
  have h2 := (Nat.lt_floor_add_one s).le
  rw [h _ s h1 h2, cum_piece f _ h1 h2, hn]

theorem cum_sub (f g : ℕ → ℝ) (b p s : ℝ) :
    cum (fun i => b * f i - p * g i) s = b * cum f s - p * cum g s := by
  simp only [cum, sum_sub_distrib, ← mul_sum]; ring

theorem cum_mono {f : ℕ → ℝ} (hf : ∀ i, 0 ≤ f i) {r s : ℝ} (hr : 0 ≤ r) (h : r ≤ s) :
    cum f r ≤ cum f s := by
  have hs := hr.trans h
  have r1 := Nat.floor_le hr
  have r2 := (Nat.lt_floor_add_one r).le
  have s1 := Nat.floor_le hs
  have s2 := (Nat.lt_floor_add_one s).le
  rcases (Nat.floor_mono h).eq_or_lt with e | e
  · rw [← e] at s1 s2
    have e1 := cum_piece f _ r1 r2
    have e2 := cum_piece f _ s1 s2
    nlinarith [hf ⌊r⌋₊]
  · have h1 : cum f r ≤ cum f ((⌊r⌋₊ + 1 : ℕ) : ℝ) := by
      rw [cum_piece f _ r1 r2, cum_nat, cum_nat, sum_range_succ]
      nlinarith [hf ⌊r⌋₊]
    have h2 : cum f ((⌊r⌋₊ + 1 : ℕ) : ℝ) ≤ cum f (⌊s⌋₊ : ℝ) := by
      rw [cum_nat, cum_nat]
      exact sum_le_sum_of_subset_of_nonneg (range_mono e) fun i _ _ => hf i
    have h3 : cum f (⌊s⌋₊ : ℝ) ≤ cum f s := by
      rw [cum_piece f _ s1 s2]; nlinarith [hf ⌊s⌋₊]
    linarith

theorem cum_nonneg {f : ℕ → ℝ} (hf : ∀ i, 0 ≤ f i) {s : ℝ} (hs : 0 ≤ s) : 0 ≤ cum f s := by
  simpa [cum_zero] using cum_mono hf le_rfl hs

/-- When no two totals are flat together, their sum grows strictly. -/
theorem cum_strict {f g : ℕ → ℝ} (hf : ∀ i, 0 ≤ f i) (hg : ∀ i, 0 ≤ g i)
    (hfg : ∀ i, 0 < f i + g i) {r s : ℝ} (hr : 0 ≤ r) (h : r < s) :
    cum f r + cum g r < cum f s + cum g s := by
  have r1 := Nat.floor_le hr
  have r2 := Nat.lt_floor_add_one r
  set m := min s (⌊r⌋₊ + 1) with hm
  have hrm : r < m := lt_min h r2
  have hms : m ≤ s := min_le_left _ _
  have hm1 : m ≤ ⌊r⌋₊ + 1 := min_le_right _ _
  have f1 := cum_mono hf (hr.trans hrm.le) hms
  have g1 := cum_mono hg (hr.trans hrm.le) hms
  have f2 := cum_piece f _ r1 r2.le
  have g2 := cum_piece g _ r1 r2.le
  have f3 := cum_piece f ⌊r⌋₊ (r1.trans hrm.le) hm1
  have g3 := cum_piece g ⌊r⌋₊ (r1.trans hrm.le) hm1
  nlinarith [mul_pos (sub_pos.2 hrm) (hfg ⌊r⌋₊)]

theorem cum_continuousOn (f : ℕ → ℝ) : ContinuousOn (cum f) (Ici 0) := by
  have piece : ∀ i : ℕ, ContinuousOn (cum f) (Icc (i:ℝ) (i+1)) := fun i =>
    (show ContinuousOn (fun s : ℝ => cum f i + (s - i) * f i) (Icc (i:ℝ) (i+1)) by
      fun_prop).congr fun s hs => cum_piece f i hs.1 hs.2
  have upto : ∀ n : ℕ, ContinuousOn (cum f) (Icc (0:ℝ) n) := by
    intro n
    induction n with
    | zero => simp
    | succ n ih =>
      have : Icc (0:ℝ) ((n+1 : ℕ):ℝ) = Icc (0:ℝ) n ∪ Icc (n:ℝ) (n+1) := by
        rw [Icc_union_Icc_eq_Icc (Nat.cast_nonneg n) (by linarith)]; push_cast; rfl
      rw [this]
      exact ih.union_of_isClosed (piece n) isClosed_Icc isClosed_Icc
  intro s hs
  obtain ⟨n, hn⟩ := exists_nat_gt s
  refine ((upto n) s ⟨hs, hn.le⟩).mono_of_mem_nhdsWithin ?_
  rw [← Ici_inter_Iic]
  exact Filter.inter_mem self_mem_nhdsWithin (mem_nhdsWithin_of_mem_nhds (Iic_mem_nhds hn))

/-- **Lemma.**  If the total grows by at most `C` between any two integers, it
grows by at most `C` between any two real numbers. -/
theorem cum_diff_le (f : ℕ → ℝ) (C : ℝ)
    (h : ∀ j k : ℕ, j ≤ k → cum f k - cum f j ≤ C) {r s : ℝ} (hr : 0 ≤ r) (hrs : r ≤ s) :
    cum f s - cum f r ≤ C := by
  have hC : 0 ≤ C := by simpa using h 0 0 le_rfl
  have r1 := Nat.floor_le hr
  have r2 := (Nat.lt_floor_add_one r).le
  have s1 := Nat.floor_le (hr.trans hrs)
  have s2 := (Nat.lt_floor_add_one s).le
  have next : ∀ i : ℕ, cum f ((i+1 : ℕ):ℝ) = cum f i + f i := fun i => by
    rw [cum_nat, cum_nat, sum_range_succ]
  have fr := cum_piece f _ r1 r2
  have fs := cum_piece f _ s1 s2
  rcases (Nat.floor_mono hrs).eq_or_lt with e | e
  · -- both in one interval
    rw [← e] at fs s1 s2
    have h1 := h ⌊r⌋₊ (⌊r⌋₊ + 1) (by omega)
    rw [next] at h1
    rcases le_total 0 (f ⌊r⌋₊) with hp | hp <;> nlinarith
  · -- a linear function is extreme at an end of its interval
    obtain ⟨j, hj, hj'⟩ : ∃ j : ℕ, j ≤ ⌊r⌋₊ + 1 ∧ cum f j ≤ cum f r := by
      rcases le_total 0 (f ⌊r⌋₊) with hp | hp
      · exact ⟨⌊r⌋₊, by omega, by rw [fr]; nlinarith⟩
      · exact ⟨⌊r⌋₊ + 1, le_rfl, by rw [fr, next]; nlinarith⟩
    obtain ⟨k, hk, hk'⟩ : ∃ k : ℕ, ⌊s⌋₊ ≤ k ∧ cum f s ≤ cum f k := by
      rcases le_total 0 (f ⌊s⌋₊) with hp | hp
      · exact ⟨⌊s⌋₊ + 1, by omega, by rw [fs, next]; nlinarith⟩
      · exact ⟨⌊s⌋₊, le_rfl, by rw [fs]; nlinarith⟩
    linarith [h j k (by omega)]

theorem sum_Icc_eq (f : ℕ → ℝ) {j k : ℕ} (h : j ≤ k) :
    ∑ i ∈ Finset.Icc j k, f i = cum f ((k+1 : ℕ):ℝ) - cum f j := by
  have : Finset.Icc j k = Finset.Ico j (k+1) := by ext; simp
  rw [this, sum_Ico_eq_sub _ (by omega), cum_nat, cum_nat]

end Continuous4

import Mathlib

/-!
# Proposition 6: the clocked form against the continuous form

Time is a natural number (a cycle) and amounts of weights are real numbers.
Tasks `0, 1, ..., n-1` run one at a time and in order.  Task `m` needs the
weights `w m` and takes `d m` cycles, and `a t` is the amount of weights that
arrived by cycle `t`.

`FirstArrival`, `Valid`, `Fits` and `Condition` are the definitions of the same
names in the plain Lean file `lean/RavenwoodsNpu/Theorem4.lean`, line by line.
The only change is that `a` and `w` have real values.  `total w k` is
`sum w k` there, and `span d j k` is `sum d (k+1) - sum d j`.
-/

open Finset

namespace Clocked

/-- `total w k = w 0 + ... + w (k-1)`. -/
noncomputable def total (w : ℕ → ℝ) (k : ℕ) : ℝ := ∑ i ∈ range k, w i

/-- `span d j k = d j + ... + d k`: the cycles that tasks `j..k` take. -/
def span (d : ℕ → ℕ) (j k : ℕ) : ℕ := ∑ i ∈ Icc j k, d i

/-- The weights of the tasks that ended before cycle `t`: they are released. -/
noncomputable def released (w : ℕ → ℝ) (e : ℕ → ℕ) (n t : ℕ) : ℝ :=
  ∑ i ∈ range n, if e i < t then w i else 0

/-- `A k` is the first cycle by which the weights of tasks `0..k` have all arrived. -/
def FirstArrival (a w : ℕ → ℝ) (A : ℕ → ℕ) (n : ℕ) : Prop :=
  ∀ k, k < n → total w (k+1) ≤ a (A k) ∧ ∀ t, total w (k+1) ≤ a t → A k ≤ t

/-- `s` gives the start of each task.  A task starts after its weights have
arrived and after the task before it ended.  It may start later. -/
def Valid (a w : ℕ → ℝ) (d s : ℕ → ℕ) (n : ℕ) : Prop :=
  ∀ k, k < n → total w (k+1) ≤ a (s k) ∧ ∀ i, i + 1 = k → s i + d i ≤ s k

/-- In every cycle up to the end of the last task, what arrived and is not yet
released fits in a storage of size `S`. -/
def Fits (a w : ℕ → ℝ) (d s : ℕ → ℕ) (n : ℕ) (S : ℝ) : Prop :=
  ∀ k, k < n → ∀ t, t ≤ s k + d k →
    a t ≤ S + released w (fun i => s i + d i) n t

/-- The condition of the clocked theorem, for every run of tasks `j..k`. -/
def Condition (a w : ℕ → ℝ) (d A : ℕ → ℕ) (n : ℕ) (S : ℝ) : Prop :=
  ∀ j k, j ≤ k → k < n → a (A j + span d j k) ≤ S + total w k

/-- Start as early as possible. -/
def greedy (d A : ℕ → ℕ) : ℕ → ℕ
  | 0     => A 0
  | k + 1 => max (greedy d A k + d k) (A (k+1))

/-! ### Finite sums -/

theorem total_succ (w : ℕ → ℝ) (k : ℕ) : total w (k+1) = total w k + w k :=
  sum_range_succ _ _

theorem total_mono {w : ℕ → ℝ} (hw : ∀ i, 0 ≤ w i) {m n : ℕ} (h : m ≤ n) :
    total w m ≤ total w n :=
  sum_le_sum_of_subset_of_nonneg (range_mono h) fun i _ _ => hw i

theorem span_self (d : ℕ → ℕ) (k : ℕ) : span d k k = d k := by simp [span]

theorem span_succ (d : ℕ → ℕ) {j k : ℕ} (h : j ≤ k) :
    span d j (k+1) = span d j k + d (k+1) := by
  unfold span
  rw [Finset.sum_Icc_succ_top (by omega)]

/-! ### The clocked theorem for real amounts -/

theorem ends_mono {a w : ℕ → ℝ} {d s : ℕ → ℕ} {n : ℕ} (hv : Valid a w d s n) {i k : ℕ}
    (h : i ≤ k) : k < n → s i + d i ≤ s k + d k := by
  induction k, h using Nat.le_induction with
  | base => intro _; exact le_rfl
  | succ k _ ih =>
    intro hk
    have h1 := ih (by omega)
    have h2 := (hv (k+1) hk).2 k rfl
    omega

/-- If no task from `k` on has ended before `t`, at most the first `k` are released. -/
theorem released_le {w : ℕ → ℝ} (hw : ∀ i, 0 ≤ w i) (e : ℕ → ℕ) {k t n : ℕ} (hk : k ≤ n)
    (h : ∀ i, k ≤ i → i < n → t ≤ e i) : released w e n t ≤ total w k := by
  unfold released total
  rw [← sum_subset (range_mono hk)]
  · refine sum_le_sum fun i _ => ?_
    split
    · exact le_rfl
    · exact hw i
  · intro i hi hik
    simp only [mem_range, not_lt] at hi hik
    rw [ite_eq_right (by have := h i hik hi; omega)]

/-- If the first `k` tasks have ended before `t`, at least they are released. -/
theorem le_released {w : ℕ → ℝ} (hw : ∀ i, 0 ≤ w i) (e : ℕ → ℕ) {k t n : ℕ} (hk : k ≤ n)
    (h : ∀ i, i < k → e i < t) : total w k ≤ released w e n t := by
  unfold released total
  calc ∑ i ∈ range k, w i = ∑ i ∈ range k, (if e i < t then w i else 0) :=
        sum_congr rfl fun i hi => by rw [ite_eq_left (h i (mem_range.1 hi))]
    _ ≤ _ := sum_le_sum_of_subset_of_nonneg (range_mono hk) fun i _ _ => by
        split
        · exact hw i
        · exact le_rfl

/-- Every valid schedule ends task `k` no earlier than `A j + d j + ... + d k`. -/
theorem end_lower {a w : ℕ → ℝ} {d s A : ℕ → ℕ} {n : ℕ}
    (hA : FirstArrival a w A n) (hv : Valid a w d s n) {j k : ℕ} (h : j ≤ k) :
    k < n → A j + span d j k ≤ s k + d k := by
  induction k, h using Nat.le_induction with
  | base =>
    intro hj
    have := (hA j hj).2 _ (hv j hj).1
    rw [span_self]; omega
  | succ k hjk ih =>
    intro hk
    have h1 := ih (by omega)
    have h2 := (hv (k+1) hk).2 k rfl
    rw [span_succ d hjk]; omega

/-- The greedy end is one of the values `A j + d j + ... + d k`. -/
theorem greedy_end (d A : ℕ → ℕ) (k : ℕ) :
    ∃ j, j ≤ k ∧ greedy d A k + d k = A j + span d j k := by
  induction k with
  | zero => exact ⟨0, le_rfl, by simp [greedy, span_self]⟩
  | succ k ih =>
    obtain ⟨j, hj, he⟩ := ih
    rcases le_total (A (k+1)) (greedy d A k + d k) with h | h
    · refine ⟨j, by omega, ?_⟩
      rw [span_succ d hj, greedy, max_eq_left h]; omega
    · refine ⟨k+1, le_rfl, ?_⟩
      rw [span_self, greedy, max_eq_right h]

theorem greedy_valid {a w : ℕ → ℝ} {d A : ℕ → ℕ} {n : ℕ}
    (ha : Monotone a) (hA : FirstArrival a w A n) : Valid a w d (greedy d A) n := by
  intro k hk
  cases k with
  | zero => exact ⟨(hA 0 hk).1, fun i h => by omega⟩
  | succ k =>
    refine ⟨(hA (k+1) hk).1.trans (ha (le_max_right _ _)), ?_⟩
    intro i hi
    obtain rfl : i = k := by omega
    exact le_max_left _ _

theorem necessary {a w : ℕ → ℝ} {d s A : ℕ → ℕ} {n : ℕ} {S : ℝ}
    (ha : Monotone a) (hw : ∀ i, 0 ≤ w i) (hA : FirstArrival a w A n)
    (hv : Valid a w d s n) (hf : Fits a w d s n S) : Condition a w d A n S := by
  intro j k hj hk
  have h1 := ha (end_lower hA hv hj hk)
  have h2 := hf k hk _ le_rfl
  have h3 := released_le hw (fun i => s i + d i) (t := s k + d k) hk.le
    (fun i hi hn => ends_mono hv hi hn)
  linarith

theorem sufficient {a w : ℕ → ℝ} {d A : ℕ → ℕ} {n : ℕ} {S : ℝ}
    (ha : Monotone a) (hw : ∀ i, 0 ≤ w i)
    (hc : Condition a w d A n S) : Fits a w d (greedy d A) n S := by
  intro k hk t ht
  classical
  have hex : ∃ m, t ≤ greedy d A m + d m := ⟨k, ht⟩
  have hmk : Nat.find hex ≤ k := Nat.find_min' hex ht
  obtain ⟨j, hj, he⟩ := greedy_end d A (Nat.find hex)
  have h1 := hc j _ hj (by omega)
  have h2 := le_released hw (fun i => greedy d A i + d i) (k := Nat.find hex) (t := t) (n := n)
    (by omega) (fun i hi => not_le.1 (Nat.find_min hex hi))
  have h3 := ha (Nat.find_spec hex)
  rw [he] at h3
  linarith

/-- **Theorem 4D for real amounts.** -/
theorem theorem4D {a w : ℕ → ℝ} {d A : ℕ → ℕ} {n : ℕ} {S : ℝ}
    (ha : Monotone a) (hw : ∀ i, 0 ≤ w i) (hA : FirstArrival a w A n) :
    (∃ s, Valid a w d s n ∧ Fits a w d s n S) ↔ Condition a w d A n S :=
  ⟨fun ⟨_, hv, hf⟩ => necessary ha hw hA hv hf,
   fun hc => ⟨greedy d A, greedy_valid ha hA, sufficient ha hw hc⟩⟩

/-! ### The two smallest storages -/

/-- The pairs `(j, k)` with `j ≤ k < n`. -/
def runs (n : ℕ) : Finset (ℕ × ℕ) := (range n ×ˢ range n).filter fun p => p.1 ≤ p.2

theorem mem_runs {n : ℕ} {p : ℕ × ℕ} : p ∈ runs n ↔ p.1 ≤ p.2 ∧ p.2 < n := by
  simp only [runs, mem_filter, mem_product, mem_range]; omega

/-- `S` is a smallest storage of the clocked form: some valid schedule fits in
`S`, and in no smaller storage does any valid schedule fit. -/
def IsMinStorage (a w : ℕ → ℝ) (d : ℕ → ℕ) (n : ℕ) (S : ℝ) : Prop :=
  IsLeast {S | ∃ s, Valid a w d s n ∧ Fits a w d s n S} S

/-- The value of the continuous form for the same tasks, when task `m` counts as
`P * d m` operations: `max 0 (max_{j ≤ k} (B * (d j + ... + d k) - (w j + ... + w k)))`. -/
noncomputable def contStorage (B : ℝ) (w : ℕ → ℝ) (d : ℕ → ℕ) (n : ℕ) : ℝ :=
  (runs n).fold max 0 fun p => B * span d p.1 p.2 - ∑ i ∈ Icc p.1 p.2, w i

/-- The largest `w m`, `m < n` (`0` when `n = 0`). -/
noncomputable def largest (w : ℕ → ℝ) (n : ℕ) : ℝ := (range n).fold max 0 w

theorem sum_Icc_eq (w : ℕ → ℝ) {j k : ℕ} (h : j ≤ k) :
    ∑ i ∈ Icc j k, w i = total w (k+1) - total w j := by
  have : Icc j k = Ico j (k+1) := by ext; simp
  rw [this, sum_Ico_eq_sub _ (by omega)]; rfl

/-- The first arrivals exist when all the weights arrive in the end. -/
theorem firstArrival_exists {a w : ℕ → ℝ} {n : ℕ}
    (h : ∀ k, k < n → ∃ t, total w (k+1) ≤ a t) : ∃ A, FirstArrival a w A n := by
  classical
  refine ⟨fun k => if hk : k < n then Nat.find (h k hk) else 0, fun k hk => ?_⟩
  simp only [dite_eq_left hk]
  exact ⟨Nat.find_spec (h k hk), fun t ht => Nat.find_min' _ ht⟩

/-- With at least one task and arrivals as below, the smallest storage exists. -/
theorem minStorage_exists {a w : ℕ → ℝ} {d A : ℕ → ℕ} {n : ℕ} (hn : 0 < n)
    (ha : Monotone a) (hw : ∀ i, 0 ≤ w i) (hA : FirstArrival a w A n) :
    ∃ S, 0 ≤ S ∧ IsMinStorage a w d n S := by
  refine ⟨(runs n).fold max 0 fun p => a (A p.1 + span d p.1 p.2) - total w p.2,
    (Finset.le_fold_max _).2 (Or.inl le_rfl), ?_, ?_⟩
  · refine (theorem4D ha hw hA).2 fun j k hj hk => ?_
    have : a (A j + span d j k) - total w k ≤ (runs n).fold max 0 fun p =>
        a (A p.1 + span d p.1 p.2) - total w p.2 :=
      (Finset.le_fold_max _).2 (Or.inr ⟨(j, k), mem_runs.2 ⟨hj, hk⟩, le_rfl⟩)
    linarith
  · intro S hS
    have hc := (theorem4D ha hw hA).1 hS
    refine (Finset.fold_max_le _).2 ⟨?_, fun p hp => ?_⟩
    · have h1 := hc 0 0 le_rfl hn
      have h2 := (hA 0 hn).1
      have h3 := ha (Nat.le_add_right (A 0) (span d 0 0))
      have h4 := total_mono hw (Nat.zero_le (0+1))
      simp only [total, range_zero, sum_empty] at h1 h4
      have h5 : 0 ≤ total w (0+1) := h4
      linarith
    · have := hc p.1 p.2 (mem_runs.1 hp).1 (mem_runs.1 hp).2
      linarith

/-- **Proposition 6.**  The weights arrive at `B` per cycle, at most `lam` late
and at most `bet` early.  Then the smallest storage `SD` of the clocked form and
the value of the continuous form differ at most as stated. -/
theorem proposition6 {a w : ℕ → ℝ} {d : ℕ → ℕ} {n : ℕ} {B lam bet SD : ℝ}
    (ha : Monotone a) (hw : ∀ i, 0 ≤ w i) (hB : 0 < B) (hlam : 0 ≤ lam) (hbet : 0 ≤ bet)
    (hlo : ∀ t : ℕ, B * t - lam ≤ a t) (hhi : ∀ t : ℕ, a t ≤ B * t + bet)
    (hSD : IsMinStorage a w d n SD) :
    contStorage B w d n - lam - bet ≤ SD ∧
      SD ≤ contStorage B w d n + 2 * largest w n + lam + bet + B := by
  obtain ⟨A, hA⟩ : ∃ A, FirstArrival a w A n := firstArrival_exists fun k _ => by
    obtain ⟨t, ht⟩ := exists_nat_ge ((total w (k+1) + lam) / B)
    refine ⟨t, ?_⟩
    rw [div_le_iff₀ hB] at ht
    linarith [hlo t]
  have hc := (theorem4D ha hw hA).1 hSD.1
  constructor
  · suffices h : contStorage B w d n ≤ SD + lam + bet by linarith
    refine (Finset.fold_max_le _).2 ⟨?_, fun p hp => ?_⟩
    · -- there is at least one task, otherwise no storage is the smallest
      have hn : 0 < n := by
        rcases Nat.eq_zero_or_pos n with rfl | h
        · exfalso
          have : SD ≤ SD - 1 :=
            hSD.2 ⟨fun _ => 0, fun k hk => by omega, fun k hk => by omega⟩
          linarith
        · exact h
      obtain ⟨S, h0, hS⟩ := minStorage_exists (d := d) hn ha hw hA
      have : S = SD := hS.unique hSD
      linarith
    · obtain ⟨hj, hk⟩ := mem_runs.1 hp
      have h1 := hc p.1 p.2 hj hk
      have h2 := hlo (A p.1 + span d p.1 p.2)
      have h3 := (hA p.1 (by omega)).1
      have h4 := hhi (A p.1)
      have h5 := hw p.1
      have h6 := hw p.2
      rw [total_succ] at h3
      rw [sum_Icc_eq w hj, total_succ]
      push_cast at h2
      nlinarith
  · refine hSD.2 ((theorem4D ha hw hA).2 fun j k hj hk => ?_)
    have h1 : B * span d j k - ∑ i ∈ Icc j k, w i ≤ contStorage B w d n :=
      (Finset.le_fold_max _).2 (Or.inr ⟨(j, k), mem_runs.2 ⟨hj, hk⟩, le_rfl⟩)
    have h2 : w j ≤ largest w n :=
      (Finset.le_fold_max _).2 (Or.inr ⟨j, mem_range.2 (by omega), le_rfl⟩)
    have h3 : w k ≤ largest w n :=
      (Finset.le_fold_max _).2 (Or.inr ⟨k, mem_range.2 hk, le_rfl⟩)
    have h4 := hhi (A j + span d j k)
    have h5 : B * A j ≤ total w (j+1) + lam + B := by
      rcases Nat.eq_zero_or_pos (A j) with h0 | h0
      · have := total_mono hw (Nat.zero_le (j+1))
        simp only [total, range_zero, sum_empty] at this
        rw [h0]
        have h6 : 0 ≤ total w (j+1) := this
        push_cast; linarith
      · have h6 : a (A j - 1) < total w (j+1) := by
          by_contra hcon
          have := (hA j (by omega)).2 _ (not_lt.1 hcon)
          omega
        have h7 := hlo (A j - 1)
        rw [Nat.cast_sub h0] at h7
        push_cast at h7
        linarith
    rw [sum_Icc_eq w hj, total_succ] at h1
    rw [total_succ] at h5
    push_cast at h4
    linarith

end Clocked

#print axioms Clocked.theorem4D
#print axioms Clocked.minStorage_exists
#print axioms Clocked.proposition6

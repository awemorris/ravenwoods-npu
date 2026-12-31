import RavenwoodsNpuMathlib.Proposition6
import RavenwoodsNpuMathlib.Corollaries

/-!
# Small examples

They show that the assumptions of the theorems can hold together, and that the
conditions are neither always true nor always false.
-/

open Finset

namespace Continuous4

/-- The weights `4, 0, 4` of a frame of three tasks. -/
def exW (i : ℕ) : ℝ := if i % 3 = 1 then 0 else 4

/-- The operations `4, 6, 2` of a frame of three tasks. -/
def exO (i : ℕ) : ℝ := if i % 3 = 0 then 4 else if i % 3 = 1 then 6 else 2

theorem exW_nonneg (i : ℕ) : 0 ≤ exW i := by unfold exW; split <;> norm_num

theorem exO_pos (i : ℕ) : 0 < exO i := by unfold exO; split <;> [skip; split] <;> norm_num

theorem ex_pos (i : ℕ) : 0 < exW i + exO i := by linarith [exW_nonneg i, exO_pos i]

theorem ex_periodic : Periodic 3 exW exO where
  perW i := by simp [exW]
  perO i := by simp [exO]
  posW := by norm_num [exW, sum_range_succ]

/-- With `B = 1`, the three conditions can be met exactly when `P ≥ 3/2` (the
average), `6 ≤ P * S` (the task without weights) and `10 ≤ P * (4 + S)` (that
task and the one before it). The other short runs follow from these. -/
theorem ex_iff {P S : ℝ} (hP : 0 < P) (hS : 0 ≤ S) :
    CondA 1 P S exW exO ↔ 12 ≤ P * 8 ∧ 6 ≤ P * S ∧ 10 ≤ P * (4 + S) := by
  rw [(theorem4_periodic one_pos hP hS exW_nonneg (fun i => (exO_pos i).le) ex_pos ex_periodic).1,
    condB_iff_finite hP.le hS ex_periodic]
  have sW : ∑ i ∈ range 3, exW i = 8 := by norm_num [exW, sum_range_succ]
  have sO : ∑ i ∈ range 3, exO i = 12 := by norm_num [exO, sum_range_succ]
  rw [sW, sO, one_mul]
  refine and_congr_right fun havg => ?_
  constructor
  · intro H
    have h1 := H 1 1 le_rfl (by omega) (by omega)
    have h2 := H 0 1 (by omega) (by omega) (by omega)
    simp only [sum_Icc_range] at h1 h2
    norm_num [exW, exO, sum_range_succ] at h1 h2
    exact ⟨h1, h2⟩
  · rintro ⟨h1, h2⟩ j k hjk hj hk
    have hPS := mul_nonneg hP.le hS
    simp only [sum_Icc_range]
    obtain ⟨m, rfl⟩ : ∃ m, k = j + m := ⟨k - j, by omega⟩
    have hm : m < 2 := by omega
    rw [show j + m + 1 - j = m + 1 by omega]
    interval_cases j <;> interval_cases m <;>
      norm_num [exW, exO, sum_range_succ] <;> linarith

/-- No storage: no speed is enough. -/
theorem ex_S0 {P : ℝ} (hP : 0 < P) : ¬ CondA 1 P 0 exW exO := by
  rw [ex_iff hP le_rfl]; rintro ⟨-, h, -⟩; linarith

/-- `S = 2`: the speed `3` is needed and enough. -/
theorem ex_S2 {P : ℝ} (hP : 0 < P) : CondA 1 P 2 exW exO ↔ 3 ≤ P := by
  rw [ex_iff hP (by norm_num)]
  constructor
  · rintro ⟨-, h, -⟩; linarith
  · intro h; exact ⟨by linarith, by linarith, by linarith⟩

/-- `S ≥ 4`: the average speed `3/2` is needed and enough. -/
theorem ex_S4 {P S : ℝ} (hP : 0 < P) (hS : 4 ≤ S) : CondA 1 P S exW exO ↔ 3/2 ≤ P := by
  rw [ex_iff hP (by linarith)]
  constructor
  · rintro ⟨h, -, -⟩; linarith
  · intro h; exact ⟨by linarith, by nlinarith, by nlinarith⟩

end Continuous4

namespace Clocked

/-- Two tasks of 2 weights and 3 cycles each, with 1 weight per cycle: the clocked
form needs 6, the continuous form 2, and proposition 6 allows 2 to 7. -/
theorem ex_prop6 :
    let a : ℕ → ℝ := fun t => t
    let w : ℕ → ℝ := fun _ => 2
    let d : ℕ → ℕ := fun _ => 3
    IsMinStorage a w d 2 6 ∧ contStorage 1 w d 2 = 2 ∧ largest w 2 = 2 ∧
      contStorage 1 w d 2 - 0 - 0 ≤ 6 ∧
      6 ≤ contStorage 1 w d 2 + 2 * largest w 2 + 0 + 0 + 1 := by
  intro a w d
  have ha : Monotone a := fun _ _ h => Nat.cast_le.2 h
  have hw : ∀ i, 0 ≤ w i := fun _ => by norm_num [w]
  have htot : ∀ k, total w k = 2 * k := fun k => by simp [total, w, mul_comm]
  have hspan : ∀ j k, span d j k = (k + 1 - j) * 3 := fun j k => by simp [span, d]
  have hA : FirstArrival a w (fun k => 2 * (k+1)) 2 := by
    intro k _
    rw [htot]
    refine ⟨by simp only [a]; push_cast; exact le_rfl, fun t ht => ?_⟩
    simp only [a] at ht
    exact_mod_cast ht
  have hmin : IsMinStorage a w d 2 6 := by
    constructor
    · refine (theorem4D ha hw hA).2 fun j k hjk hk => ?_
      rw [hspan, htot]
      interval_cases k <;> interval_cases j <;> norm_num [a]
    · intro S hS
      have := (theorem4D ha hw hA).1 hS 0 1 (by omega) (by omega)
      rw [hspan, htot] at this
      norm_num [a] at this
      linarith
  have hr : runs 2 = {(0,0), (0,1), (1,1)} := by decide
  have hc : contStorage 1 w d 2 = 2 := by
    unfold contStorage
    rw [hr]
    simp only [hspan, w]
    norm_num [Finset.fold_insert]
  have hl : largest w 2 = 2 := by
    unfold largest
    rw [show range 2 = {0, 1} by decide]
    norm_num [w, Finset.fold_insert]
  have h6 := proposition6 (B := 1) (lam := 0) (bet := 0) ha hw one_pos le_rfl le_rfl
    (fun t => by simp [a]) (fun t => by simp [a]) hmin
  exact ⟨hmin, hc, hl, h6⟩

end Clocked

#print axioms Continuous4.ex_S0
#print axioms Continuous4.ex_S2
#print axioms Continuous4.ex_S4
#print axioms Clocked.ex_prop6

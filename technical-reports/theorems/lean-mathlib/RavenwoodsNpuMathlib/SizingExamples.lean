import RavenwoodsNpuMathlib.Sizing
import RavenwoodsNpu.LatenessExamples

/-!
  A small example for theorem 9.  It shows that the assumptions about the frame,
  the promise of the memory and the sizing rule can hold together.
-/

open Finset

namespace Sizing

/-- Three steps of one cycle, each taking one byte, and a FIFO of 4 lines of one
    byte. -/
def exFrame : Frame where
  n := 3
  d := fun _ => 1
  w := fun _ => 1
  S := 4
  line := 1
  H := 1
  wmax := 1

theorem ex_frame_ok : exFrame.Ok where
  d_pos _ _ := le_refl 1
  w_nonneg _ := zero_le_one
  w_le _ := le_refl _
  line_pos := one_pos
  level := le_refl _
  room := by show (1 : ℝ) + 1 ≤ 4; norm_num

/-- The memory delivers one line in every cycle, at once. -/
theorem ex_frame_promise : Promise exFrame (fun _ => 1) (fun t => t + 1) 1 0 0 where
  B_pos := one_pos
  lam_nonneg := le_refl 0
  use t := ⟨le_refl (t+1), le_refl (t+1)⟩
  window s m h := by
    have hkeep : Keeps (exFrame.plant (fun _ => 1) (fun t => t + 1)) 0 (fun m => m) :=
      keeps_unit fun _ => rfl
    have h1 := hkeep s m fun u h1 h2 => by
      have h3 := h u h1 h2
      show issued (exFrame.plant (fun _ => 1) (fun t => t + 1)) 0 u + 1
        ≤ ⌊(exFrame.used (done (exFrame.plant (fun _ => 1) (fun t => t + 1)) 0 u) + exFrame.S)
            / exFrame.line⌋₊
      apply Nat.le_floor
      rw [le_div_iff₀ (show (0 : ℝ) < exFrame.line from one_pos)]
      exact_mod_cast h3
    have h4 : (before (issued (exFrame.plant (fun _ => 1) (fun t => t + 1)) 0) s : ℝ) + m
        ≤ before (issued (exFrame.plant (fun _ => 1) (fun t => t + 1)) 0) (s + m) := by
      exact_mod_cast h1
    show (1 : ℝ) * (m - 0) ≤ (_ - _) * 1
    linarith

/-- The sizing rule holds, with equality for every run. -/
theorem ex_frame_rule : ∀ i j, i < j → j ≤ exFrame.n →
    (exFrame.cycles i j + 1 : ℝ) ≤ (exFrame.bytes i j + exFrame.S0 1 0 0) / 1 := by
  intro i j hij _
  have hc : exFrame.cycles i j = j - i := by
    show ∑ _x ∈ Ico i j, 1 = j - i
    rw [sum_const, Nat.card_Ico, smul_eq_mul, mul_one]
  have hb : exFrame.bytes i j = ((j - i : ℕ) : ℝ) := by
    show ∑ _x ∈ Ico i j, (1 : ℝ) = ((j - i : ℕ) : ℝ)
    rw [sum_const, Nat.card_Ico, nsmul_eq_mul, mul_one]
  have hS : exFrame.S0 1 0 0 = 1 := by
    show (4 : ℝ) - 1 - 1 - 1 - 1 * (0 + ((0 : ℕ) : ℝ)) = 1
    norm_num
  rw [hc, hb, hS, div_one]

/-- So the example frame ends no later than cycle 5. -/
theorem ex_frame_ends : EndsBy exFrame (fun _ => 1) (fun t => t + 1) 5 := by
  have h := theorem9 ex_frame_ok ex_frame_promise ex_frame_rule
  have h5 : (exFrame.used exFrame.n + exFrame.S - exFrame.line - exFrame.wmax) / 1 = (5 : ℝ) := by
    have hu : exFrame.used exFrame.n = 3 := by
      show ∑ _x ∈ range 3, (1 : ℝ) = 3
      norm_num
    rw [hu]
    show ((3 : ℝ) + 4 - 1 - 1) / 1 = 5
    norm_num
  rwa [h5] at h

end Sizing

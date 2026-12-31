import RavenwoodsNpuMathlib.Supply
import RavenwoodsNpuMathlib.SizingExamples

/-!
  An example for theorem 10 in which all its assumptions hold, with refresh, pages
  and another user, and in which the rate that it gives is the real one.  Every
  five seconds the bus is used for: refresh, the other user, opening a page, and
  two lines of one byte, for one second each.
-/

open MeasureTheory

namespace Supply

noncomputable def exMemory : Memory Unit Unit where
  line := 1
  peak := 1
  t := fun _ => 1
  P := fun _ => 5
  J := fun _ => 1
  τ := fun _ => 1
  page := fun _ => 2
  mayClose := fun _ => false
  Bo := 2 / 15
  σo := 2 / 3

/-- When line `k` is complete: lines `2 j` and `2 j + 1` are moved from `5 j + 3`
    to `5 j + 5`. -/
noncomputable def exFin (k : ℕ) : ℝ := 5 * (k / 2 : ℕ) + 4 + (k % 2 : ℕ)

noncomputable def exBus : Bus Unit Unit where
  fin := exFin
  count := fun s => 2 * ⌊s / 5⌋₊ + if 4 ≤ s - 5 * ⌊s / 5⌋₊ then 1 else 0
  waits := Set.Ici 0
  move := fun k => Set.Ico (exFin k - 1) (exFin k)
  opening := fun _ k => if 2 ∣ k then Set.Ico (exFin k - 2) (exFin k - 1) else ∅
  timed := fun _ => ⋃ k : ℤ, Set.Ico (5 * (k : ℝ)) (5 * k + 1)
  other := ⋃ k : ℤ, Set.Ico (5 * (k : ℝ) + 1) (5 * k + 1 + 1)

/-- The lines are complete at least one second apart. -/
theorem exFin_succ (n : ℕ) : exFin n + 1 ≤ exFin (n + 1) := by
  unfold exFin
  rcases Nat.mod_two_eq_zero_or_one n with h | h
  · rw [show (n + 1) / 2 = n / 2 by omega, show (n + 1) % 2 = 1 by omega, h]
    push_cast
    linarith
  · rw [show (n + 1) / 2 = n / 2 + 1 by omega, show (n + 1) % 2 = 0 by omega, h]
    push_cast
    linarith

theorem exFin_lt {i k : ℕ} (h : i < k) : exFin i + 1 ≤ exFin k := by
  have h' : i + 1 ≤ k := h
  clear h
  induction k, h' using Nat.le_induction with
  | base => exact exFin_succ i
  | succ n _ ih => linarith [exFin_succ n]

/-- Before the first line of a page, the bus is idle for the other three seconds. -/
theorem exFin_even {i k : ℕ} (he : 2 ∣ k) (h : i < k) : exFin i + 2 ≤ exFin k := by
  unfold exFin
  have h1 : ((i / 2 : ℕ) : ℝ) + 1 ≤ (k / 2 : ℕ) := by
    exact_mod_cast (show i / 2 + 1 ≤ k / 2 by omega)
  have h2 : ((i % 2 : ℕ) : ℝ) ≤ 1 := by exact_mod_cast (show i % 2 ≤ 1 by omega)
  have h3 : (0 : ℝ) ≤ (k % 2 : ℕ) := Nat.cast_nonneg _
  linarith

/-- The count of the example is the number of lines that are complete. -/
theorem ex_count (k : ℕ) (s : ℝ) : k < exBus.count s ↔ exBus.fin k ≤ s := by
  show k < 2 * ⌊s / 5⌋₊ + (if 4 ≤ s - 5 * ⌊s / 5⌋₊ then 1 else 0) ↔ exFin k ≤ s
  obtain ⟨j, i, hi, rfl⟩ : ∃ j i, i < 2 ∧ k = 2 * j + i :=
    ⟨k / 2, k % 2, Nat.mod_lt _ two_pos, (Nat.div_add_mod k 2).symm⟩
  have e : exFin (2 * j + i) = 5 * j + 4 + i := by
    unfold exFin
    rw [show (2 * j + i) / 2 = j by omega, show (2 * j + i) % 2 = i by omega]
  have hi0 : (0 : ℝ) ≤ i := Nat.cast_nonneg _
  have hi1 : (i : ℝ) ≤ 1 := by exact_mod_cast (show i ≤ 1 by omega)
  have hj : (0 : ℝ) ≤ j := Nat.cast_nonneg _
  rw [e]
  rcases lt_or_ge s 0 with hs | hs
  · rw [Nat.floor_of_nonpos (show s / 5 ≤ 0 by linarith), Nat.cast_zero,
      ite_eq_right (show ¬(4 ≤ s - 5 * 0) by linarith)]
    exact ⟨fun h => by omega, fun h => by linarith⟩
  have h1 : (⌊s / 5⌋₊ : ℝ) ≤ s / 5 := Nat.floor_le (by positivity)
  have h2 : s / 5 < ⌊s / 5⌋₊ + 1 := Nat.lt_floor_add_one _
  set q := ⌊s / 5⌋₊
  rcases lt_trichotomy j q with h | h | h
  · have : (j : ℝ) + 1 ≤ q := by exact_mod_cast h
    exact ⟨fun _ => by linarith, fun _ => by split <;> omega⟩
  · rw [h]
    rcases (show i = 0 ∨ i = 1 by omega) with rfl | rfl
    · rw [Nat.cast_zero, add_zero]
      split
      · exact ⟨fun _ => by linarith, fun _ => by omega⟩
      · exact ⟨fun _ => by omega, fun _ => by linarith⟩
    · rw [Nat.cast_one]
      exact ⟨fun _ => by split at * <;> omega, fun _ => by linarith⟩
  · have : (q : ℝ) + 1 ≤ j := by exact_mod_cast h
    exact ⟨fun _ => by split at * <;> omega, fun _ => by linarith⟩

theorem ex_memory_ok : exMemory.Ok := by
  exact
    { line_pos := one_pos
      peak_pos := one_pos
      t_nonneg := fun _ => zero_le_one
      P_pos := fun _ => by show (0 : ℝ) < 5; norm_num
      J_nonneg := fun _ => zero_le_one
      τ_nonneg := fun _ => zero_le_one
      page_pos := fun _ => by show 1 ≤ 2; omega
      Bo_nonneg := by show (0 : ℝ) ≤ 2 / 15; norm_num
      σo_nonneg := by show (0 : ℝ) ≤ 2 / 3; norm_num }

theorem ex_bus_ok : exBus.Ok exMemory := by
  have period : ∀ (φ a c : ℝ), a ≤ c →
      volume ((⋃ k : ℤ, Set.Ico (5 * (k : ℝ) + φ) (5 * k + φ + 1)) ∩ Set.Ico a c)
        ≤ ENNReal.ofReal (((c - a) / 5 + (0 + 0 + 1)) * 1) := fun φ a c hac =>
    timed_periodic (s := fun k : ℤ => 5 * (k : ℝ) + φ) (P := 5) (t := 1) (e := 0) (l := 0) (φ := φ)
      zero_le_one (by norm_num) (by norm_num) le_rfl le_rfl
      (fun k => ⟨le_of_eq (by ring), le_of_eq (by ring)⟩) a c hac
  refine
    { count_iff := ex_count
      move_at := fun k s h =>
        ⟨fun i hi => show exFin i ≤ s by linarith [exFin_lt hi, h.1], h.2⟩
      move_len := fun k => ?_
      opening_at := fun _ k s h => ?_
      opening_len := fun _ k => ?_
      opening_why := fun _ => ⟨0, fun k s h => ?_⟩
      timed_len := fun _ a c hac => ?_
      other_len := fun a c hac => ?_
      used := fun s hs => ?_ }
  · show volume (Set.Ico (exFin k - 1) (exFin k)) ≤ ENNReal.ofReal (1 / 1)
    rw [Real.volume_Ico, sub_sub_cancel, div_one]
  · change s ∈ (if 2 ∣ k then Set.Ico (exFin k - 2) (exFin k - 1) else ∅) at h
    split at h
    · next he => exact ⟨fun i hi => show exFin i ≤ s by linarith [exFin_even he hi, h.1],
        show s < exFin k by linarith [h.2]⟩
    · exact h.elim
  · show volume (if 2 ∣ k then Set.Ico (exFin k - 2) (exFin k - 1) else ∅) ≤ ENNReal.ofReal 1
    split
    · rw [Real.volume_Ico]
      exact le_of_eq (by congr 1; ring)
    · simp
  · change s ∈ (if 2 ∣ k then Set.Ico (exFin k - 2) (exFin k - 1) else ∅) at h
    split at h
    · next he => exact .inl he
    · exact h.elim
  · have h := period 0 a c hac
    simp only [add_zero] at h
    refine h.trans_eq ?_
    show _ = ENNReal.ofReal (((c - a) / 5 + 1) * 1)
    rw [zero_add]
  · refine (period 1 a c hac).trans_eq ?_
    have hκ : exMemory.κ = 3 / 2 := by norm_num [Memory.κ, exMemory]
    rw [hκ]
    show _ = ENNReal.ofReal ((2 / 15 * (c - a) + 2 / 3) * (3 / 2))
    congr 1
    ring
  · -- the five seconds of one period, one after the other
    change (0 : ℝ) ≤ s at hs
    have h1 : (⌊s / 5⌋₊ : ℝ) ≤ s / 5 := Nat.floor_le (by positivity)
    have h2 : s / 5 < ⌊s / 5⌋₊ + 1 := Nat.lt_floor_add_one _
    set q := ⌊s / 5⌋₊
    have e0 : exFin (2 * q) = 5 * q + 4 := by
      unfold exFin
      rw [show 2 * q / 2 = q by omega, show 2 * q % 2 = 0 by omega, Nat.cast_zero, add_zero]
    have e1 : exFin (2 * q + 1) = 5 * q + 4 + 1 := by
      unfold exFin
      rw [show (2 * q + 1) / 2 = q by omega, show (2 * q + 1) % 2 = 1 by omega, Nat.cast_one]
    rcases lt_or_ge s (5 * q + 1) with h | h3
    · refine .inr (.inr (.inr ⟨(), Set.mem_iUnion.mpr ⟨(q : ℤ), ?_⟩⟩))
      rw [Int.cast_natCast]
      exact ⟨by linarith, h⟩
    rcases lt_or_ge s (5 * q + 1 + 1) with h | h4
    · refine .inl (Set.mem_iUnion.mpr ⟨(q : ℤ), ?_⟩)
      rw [Int.cast_natCast]
      exact ⟨h3, h⟩
    rcases lt_or_ge s (5 * q + 3) with h | h5
    · refine .inr (.inr (.inl ⟨(), 2 * q, ?_⟩))
      show s ∈ if 2 ∣ 2 * q then Set.Ico (exFin (2 * q) - 2) (exFin (2 * q) - 1) else ∅
      rw [ite_eq_left (dvd_mul_right 2 q), e0]
      exact ⟨by linarith, by linarith⟩
    refine .inr (.inl ?_)
    rcases lt_or_ge s (5 * q + 4) with h | h6
    · refine ⟨2 * q, ?_⟩
      show s ∈ Set.Ico (exFin (2 * q) - 1) (exFin (2 * q))
      rw [e0]
      exact ⟨by linarith, h⟩
    · refine ⟨2 * q + 1, ?_⟩
      show s ∈ Set.Ico (exFin (2 * q + 1) - 1) (exFin (2 * q + 1))
      rw [e1]
      exact ⟨by linarith, by linarith⟩

/-- The rates of equations (12) and (13), and the delays. -/
theorem ex_values : exMemory.u = 1 / 5 ∧ exMemory.B' = 8 / 15 ∧ exMemory.lam' = 15 / 4 ∧
    exMemory.B = 2 / 5 ∧ exMemory.lam = 20 / 3 := by
  norm_num [Memory.u, Memory.B', Memory.B, Memory.lam, Memory.lam', Memory.κ, Memory.Jy, exMemory]

/-- The bus moves two lines in every five seconds, so that no larger rate than
    `B = 2 / 5` could be promised. -/
theorem ex_rate (n : ℕ) : (exBus.count (5 * n) : ℝ) * exMemory.line = exMemory.B * (5 * n) := by
  have hc : exBus.count (5 * n) = 2 * n := by
    show 2 * ⌊5 * (n : ℝ) / 5⌋₊ + (if 4 ≤ 5 * (n : ℝ) - 5 * ⌊5 * (n : ℝ) / 5⌋₊ then 1 else 0)
      = 2 * n
    rw [mul_div_cancel_left₀ _ (by norm_num : (5 : ℝ) ≠ 0), Nat.floor_natCast, sub_self,
      ite_eq_right (by norm_num), add_zero]
  rw [hc, ex_values.2.2.2.1, show exMemory.line = 1 from rfl]
  push_cast
  ring

/-- The bus fits to the machine of theorem 9, with a clock of one cycle per second. -/
theorem ex_joined (F : Sizing.Frame) (g : ℕ → ℕ) :
    Joined F (fun t => exBus.count ((t + 1) / 1) - exBus.count (t / 1)) g exBus 1 := by
  exact
    { waits := fun t _ s hs => (div_nonneg (Nat.cast_nonneg t) zero_le_one).trans hs.1
      counts := fun _ _ => rfl }

/-- Three steps of one byte and one cycle each, and a FIFO of 12 lines. -/
def exFrame12 : Sizing.Frame := { Sizing.exFrame with S := 12 }

theorem ex_frame12_ok : exFrame12.Ok where
  d_pos _ _ := le_refl 1
  w_nonneg _ := zero_le_one
  w_le _ := le_refl _
  line_pos := one_pos
  level := le_refl _
  room := by show (1 : ℝ) + 1 ≤ 12; norm_num

/-- **All assumptions hold together.**  Frame, memory, bus, machine and sizing rule
    of theorem 10; the last step ends no later than 32.5 seconds after the start. -/
theorem ex_all : EndsBySeconds exFrame12
    (fun t => exBus.count ((t + 1) / 1) - exBus.count (t / 1))
    (fun t => t + 1) 1 (65 / 2) := by
  obtain ⟨hu, hB', -, hB, hlam⟩ := ex_values
  have hrule := rule_seconds (D := 0) ex_frame12_ok ex_memory_ok ex_bus_ok
    (by rw [hu]; norm_num) (by rw [hB']; show (2 / 15 : ℝ) < 8 / 15; norm_num) one_pos rfl
    (ex_joined exFrame12 fun t => t + 1) (fun t => ⟨le_refl (t+1), le_refl (t+1)⟩) (by
      intro i j hij _
      have hc : exFrame12.cycles i j = j - i := by
        show ∑ _x ∈ Finset.Ico i j, 1 = j - i
        simp
      have hw : exFrame12.bytes i j = (j : ℝ) - i := by
        show ∑ _x ∈ Finset.Ico i j, (1 : ℝ) = j - i
        simp [Nat.cast_sub hij.le]
      have hS : S0s exFrame12 exMemory.B exMemory.lam 0 1 = 19 / 3 := by
        rw [hB, hlam]
        show (12 : ℝ) - 1 - 1 - 1 - 2 / 5 * (20 / 3 + ((0 : ℕ) : ℝ) / 1) = 19 / 3
        norm_num
      have h1 : (i : ℝ) + 1 ≤ j := by exact_mod_cast hij
      rw [hc, hw, hS, hB, Nat.cast_sub hij.le, div_one, le_div_iff₀ (by norm_num)]
      linarith)
  have hT : (exFrame12.used exFrame12.n + exFrame12.S - exFrame12.line - exFrame12.wmax)
      / exMemory.B = 65 / 2 := by
    rw [hB]
    show ((∑ _x ∈ Finset.range 3, (1 : ℝ)) + 12 - 1 - 1) / (2 / 5) = 65 / 2
    norm_num
  rwa [hT] at hrule

end Supply

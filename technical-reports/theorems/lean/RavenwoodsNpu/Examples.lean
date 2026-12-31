import RavenwoodsNpu.Theorem4F

/-
  Small examples.  They show that the assumptions can hold together, that the
  conditions are neither always true nor always false, and that some weaker
  statements are false.
-/

/-- Two tasks of 3 cycles.  Each needs 2 more words, and releases 2 when it ends.
    The loader can issue one word per cycle, delivered one cycle later. -/
def exPlant : Plant where
  n := 2
  d := fun _ => 3
  need := fun k => 2 * (k + 1)
  rel := fun k => 2 * k
  r := fun _ => 1
  g := fun t => t

theorem sum_one (n : Nat) : sum (fun _ => 1) n = n := by
  induction n with
  | zero => rfl
  | succ n ih => simp only [sum, ih]

theorem ex_supply (t : Nat) : exPlant.supply t = t + 1 := sum_one (t+1)

theorem ex_good : exPlant.Good where
  d_pos _ _ := by show 1 ≤ 3; omega
  rel_mono x y h := by show 2 * x ≤ 2 * y; omega
  g_le t := by show t ≤ t + 1; omega
  g_mono _ _ h := h
  g_grows c := ⟨c, Nat.le_refl c⟩
  supply_grows c := ⟨c, by rw [ex_supply]; omega⟩

theorem ex_ready : FirstReady exPlant.delivered exPlant.need (fun k => 2 * (k + 1)) 2 := by
  have h : ∀ t, exPlant.delivered t = t := fun t => by
    cases t with
    | zero => rfl
    | succ t => exact ex_supply t
  intro k _
  refine ⟨?_, fun t ht => ?_⟩
  · rw [h]; exact Nat.le_refl (2 * (k + 1))
  · rw [h] at ht; exact ht

/-- The loader never stops exactly when `S ≥ 7`. -/
theorem ex_neverStops (S : Nat) : NeverStops exPlant S ↔ 7 ≤ S := by
  rw [theorem4F_2 ex_good ex_ready]
  constructor
  · intro h
    have := h 0 1 (by omega) (by decide)
    rw [ex_supply] at this
    have h2 : 2 * (0 + 1) + (6 - 0) + 1 ≤ S + 2 * 1 := this
    omega
  · intro hS j k hjk hk
    have hk' : k < 2 := hk
    rw [ex_supply]
    show 2 * (j + 1) + (sum (fun _ => 3) (k+1) - sum (fun _ => 3) j) + 1 ≤ S + 2 * k
    have h3 : ∀ m, sum (fun _ => 3) m = 3 * m := fun m => by
      induction m with
      | zero => rfl
      | succ m ih => simp only [sum, ih]; omega
    rw [h3, h3]; omega

/-- All tasks end exactly when `S ≥ 2`. -/
theorem ex_completes (S : Nat) : Completes exPlant S ↔ 2 ≤ S := by
  rw [theorem4F_3 ex_good]
  constructor
  · intro h; have : 2 * (0 + 1) ≤ 2 * 0 + S := h 0 (by decide); omega
  · intro hS k _; show 2 * (k + 1) ≤ 2 * k + S; omega

/-- The machine can be run.  With `S = 7` and with `S = 2` the second task starts
    in cycle 5 and in cycle 8. -/
theorem ex_run : StartsAt exPlant 7 1 5 ∧ StartsAt exPlant 2 1 8 := by
  unfold StartsAt; decide

/-- With `S = 6` the loader stops, and still no task ends later. -/
theorem ex_stops_not_late :
    ¬ NeverStops exPlant 6 ∧ StartsAt exPlant 6 0 2 ∧ StartsAt exPlant 6 1 5 := by
  refine ⟨by rw [ex_neverStops]; omega, ?_⟩
  unfold StartsAt; decide

/-- One task of 1 cycle that needs 1 word.  One word per cycle, which can be
    used 2 cycles after it was requested, so nothing is there in the first 2. -/
def exLatency : Plant where
  n := 1
  d := fun _ => 1
  need := fun _ => 1
  rel := fun k => k
  r := fun _ => 1
  g := fun t => t - 1

theorem ex_latency_good : exLatency.Good where
  d_pos _ _ := Nat.le_refl 1
  rel_mono _ _ h := h
  g_le t := by show t - 1 ≤ t + 1; omega
  g_mono x y h := by show x - 1 ≤ y - 1; omega
  g_grows c := ⟨c + 1, by show c ≤ c + 1 - 1; omega⟩
  supply_grows c := ⟨c, by show c ≤ sum (fun _ => 1) (c + 1); rw [sum_one]; omega⟩

theorem ex_latency_ready : FirstReady exLatency.delivered exLatency.need (fun _ => 2) 1 := by
  have h : ∀ t, exLatency.delivered t = t - 1 := fun t => by
    show before exLatency.supply (t - 1) = t - 1
    cases t - 1 with
    | zero => rfl
    | succ m => exact sum_one (m+1)
  intro k _
  refine ⟨?_, fun t ht => ?_⟩
  · rw [h]; exact Nat.le_refl 1
  · rw [h] at ht
    have : 1 ≤ t - 1 := ht
    show 2 ≤ t; omega

/-- The task starts in cycle 2, with a storage of 2 words and of 4. -/
theorem ex_latency_starts : StartsAt exLatency 2 0 2 ∧ StartsAt exLatency 4 0 2 := by
  unfold StartsAt; decide

/-- The loader never stops exactly when `S ≥ 4`: it goes on requesting while the
    first word is on its way. -/
theorem ex_latency_neverStops (S : Nat) : NeverStops exLatency S ↔ 4 ≤ S := by
  rw [theorem4F_2 ex_latency_good ex_latency_ready]
  constructor
  · intro h
    have h1 : sum (fun _ => 1) 4 ≤ S + 0 := h 0 0 (Nat.le_refl 0) Nat.one_pos
    rw [sum_one] at h1; omega
  · intro hS j k hjk hk
    have hk' : k < 1 := hk
    have h1 : k = 0 := by omega
    have h2 : j = 0 := by omega
    subst h1; subst h2
    show sum (fun _ => 1) 4 ≤ S + 0
    rw [sum_one]; omega

/-- Lemma 7 has no converse: one task of 4 words and 2 cycles, cut into two of
    2 words and 1 cycle, needs 4 instead of 8 when 2 words arrive per cycle. -/
theorem ex_lemma7 :
    MinStorage (fun t => 2 * t) (fun _ => 2) (fun _ => 1) 2 4 ∧
    MinStorage (fun t => 2 * t) (group (fun _ => 2) (fun k => 2 * k))
      (group (fun _ => 1) (fun k => 2 * k)) 1 8 := by
  have ha : ∀ x y, x ≤ y → 2 * x ≤ 2 * y := fun x y h => by omega
  have h2 : ∀ m, sum (fun _ => 2) m = 2 * m := fun m => by
    induction m with
    | zero => rfl
    | succ m ih => simp only [sum, ih]; omega
  have hA : FirstArrival (fun t => 2 * t) (fun _ => 2) (fun k => k + 1) 2 := by
    intro k _; rw [h2]; exact ⟨Nat.le_refl _, fun t ht => by
      have : 2 * (k + 1) ≤ 2 * t := ht
      show k + 1 ≤ t; omega⟩
  have hB : FirstArrival (fun t => 2 * t) (group (fun _ => 2) (fun k => 2 * k))
      (fun _ => 2) 1 := by
    intro k hk
    have : k = 0 := by omega
    subst this
    exact ⟨by decide, fun t ht => by
      have : 4 ≤ 2 * t := ht
      show 2 ≤ t; omega⟩
  refine ⟨⟨(theorem4 ha hA).2 ?_, fun S h => ?_⟩, (theorem4 ha hB).2 ?_, fun S h => ?_⟩
  · intro j k hjk hk
    rw [sum_one, sum_one, h2]; simp only; omega
  · have : 2 * (0 + 1 + (1 - 0)) ≤ S + 0 := (theorem4 ha hA).1 h 0 0 (by omega) (by omega)
    omega
  · intro j k hjk hk
    have h1 : k = 0 := by omega
    have h2 : j = 0 := by omega
    subst h1; subst h2; decide
  · have : 2 * (2 + (2 - 0)) ≤ S + 0 := (theorem4 ha hB).1 h 0 0 (by omega) (by omega)
    omega

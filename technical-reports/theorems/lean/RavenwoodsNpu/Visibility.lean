import RavenwoodsNpu.Theorem4E

/-
  Theorem 4E for a circuit in which the space of a task that ends at `e` can be
  used from cycle `e + v` on.  Theorem 4E itself is the case v = 1.  A counter
  that changes at the end of the last cycle of the task has v = 0.
-/

/-- In every cycle before `s k + d k + v`, what was issued and is not yet
    released is at most `S`.  In cycle `t` the tasks with `e + v ≤ t` are released. -/
def FitsV (v : Nat) (q rel d s : Nat → Nat) (n S : Nat) : Prop :=
  ∀ k, k < n → ∀ t, t < s k + d k + v →
    q t ≤ S + rel (ended (fun i => s i + d i) (t + 1 - v) n)

/-- The condition of theorem 4E with `v - 1` more cycles. -/
def ConditionV (v : Nat) (q rel d A : Nat → Nat) (n S : Nat) : Prop :=
  ∀ j k, j ≤ k → k < n → q (A j + (sum d (k+1) - sum d j) + v - 1) ≤ S + rel k

/-- `e < t + 1 - v` says that the task ended at least `v` cycles before `t`. -/
theorem visible_iff (e t v : Nat) : e < t + 1 - v ↔ e + v ≤ t := by omega

theorem ended_zero (e : Nat → Nat) (n : Nat) : ended e 0 n = 0 := by
  apply Nat.le_antisymm _ (Nat.zero_le _)
  apply Nat.le_of_not_lt
  intro h
  obtain ⟨i, _, _, h3⟩ := (lt_ended e 0 0 n).1 h
  omega

theorem fitsV_iff {v : Nat} {q rel d s : Nat → Nat} {n S : Nat}
    (hq : ∀ x y, x ≤ y → q x ≤ q y) (hd : ∀ k, k < n → 0 < d k) :
    FitsV v q rel d s n S ↔ FitsE (fun t => q (t + v - 1)) rel d s n S := by
  constructor
  · intro h k hk t ht
    by_cases h0 : t + v = 0
    · have : t = 0 := by omega
      subst this
      have hv : v = 0 := by omega
      subst hv
      have h1 := h k hk 0 (by have := hd k hk; omega)
      have h2 : ended (fun i => s i + d i) (0 + 1 - 0) n = 0 := by
        apply Nat.le_antisymm _ (Nat.zero_le _)
        apply Nat.le_of_not_lt
        intro hlt
        obtain ⟨i, _, hi, h3⟩ := (lt_ended _ _ _ _).1 hlt
        have := hd i hi
        omega
      rw [h2] at h1
      rw [ended_zero]
      exact h1
    · have h1 := h k hk (t + v - 1) (by omega)
      have h2 : t + v - 1 + 1 - v = t := by omega
      rw [h2] at h1
      exact h1
  · intro h k hk t ht
    have h1 := h k hk (t + 1 - v) (by omega)
    have h2 := hq t (t + 1 - v + v - 1) (by omega)
    exact Nat.le_trans h2 h1

/-- **Theorem 4E with a visibility of `v` cycles.** -/
theorem theorem4E_visible {v : Nat} {q a need rel d A : Nat → Nat} {n S : Nat}
    (hq : ∀ x y, x ≤ y → q x ≤ q y) (ha : ∀ x y, x ≤ y → a x ≤ a y)
    (hr : ∀ x y, x ≤ y → rel x ≤ rel y) (hd : ∀ k, k < n → 0 < d k)
    (hA : FirstReady a need A n) :
    (∃ s, ValidE a need d s n ∧ FitsV v q rel d s n S) ↔ ConditionV v q rel d A n S := by
  have h := theorem4E (q := fun t => q (t + v - 1)) (rel := rel) (d := d) (S := S)
    (fun x y hxy => hq _ _ (by omega)) ha hr hA
  refine Iff.trans ⟨?_, ?_⟩ h
  · intro ⟨s, hv, hf⟩; exact ⟨s, hv, (fitsV_iff hq hd).1 hf⟩
  · intro ⟨s, hv, hf⟩; exact ⟨s, hv, (fitsV_iff hq hd).2 hf⟩

import RavenwoodsNpu.Lateness

/-
  Small examples for theorems 7 and 8.  The assumptions of theorem 7 can hold
  together and a limit can be reached.  In theorem 8 it is not enough to compare
  the totals of the two supplies.
-/

/-- A loader that can issue one word in every cycle keeps the promise of `m`
    words in any `m` cycles. -/
theorem keeps_unit {p : Plant} {S : Nat} (hr : ∀ t, p.r t = 1) :
    Keeps p S (fun m => m) := by
  intro s m
  induction m with
  | zero => intro _; exact Nat.le_refl _
  | succ m ih =>
    intro h
    have h1 : before (issued p S) s + m ≤ before (issued p S) (s + m) :=
      ih fun u h1 h2 => h u h1 (by omega)
    have h2 := h (s + m) (by omega) (by omega)
    have h3 := issued_eq p S (s + m)
    rw [hr] at h3
    show before (issued p S) s + (m + 1) ≤ issued p S (s + m)
    omega

/-- Two tasks of 3 cycles.  The first needs nothing and releases 1 word.  The
    second needs 2 words.  One word per cycle, delivered at once. -/
def exTight : Plant where
  n := 2
  d := fun _ => 3
  need := fun k => 2 * k
  rel := fun k => k
  r := fun _ => 1
  g := fun t => t + 1

theorem ex_tight_keeps : Keeps exTight 1 (fun m => m) := keeps_unit fun _ => rfl

/-- The limits `3` and `7` satisfy theorem 7 with a storage of 1 word. -/
theorem ex_tight_limits : Limits exTight 1 0 (fun x => x) (fun k => 3 + 4 * k) where
  alone k _ := by show 3 ≤ 3 + 4 * k; omega
  after k _ := by show 3 + 4 * k + 3 ≤ 3 + 4 * (k + 1); omega
  first k _ h := by
    have h' : 0 < 2 * k := h
    show 0 + 2 * k + 3 ≤ 3 + 4 * k; omega
  stop i k hik hk _ := by
    have hk' : k < 2 := hk
    have h1 : k = 1 := by omega
    have h2 : i = 0 := by omega
    subst h1; subst h2
    show 3 + 4 * 0 + 0 + (2 * 1 - (0 + 1)) + 3 ≤ 3 + 4 * 1; omega

/-- All assumptions of theorem 7 hold for these numbers. -/
theorem ex_tight_bound :
    ∀ k, k < exTight.n → ∃ t, StartsAt exTight 1 k t ∧ t + exTight.d k ≤ 3 + 4 * k :=
  theorem7 (D := 0) (β := fun m => m) (inv := fun x => x) (u := fun k => 3 + 4 * k)
    (fun _ _ => by show 1 ≤ 3; omega) (fun _ _ h => h)
    (fun t => ⟨Nat.le_refl (t+1), Nat.le_refl (t+1)⟩) (fun _ _ h => h) (fun x => Nat.le_refl x)
    ex_tight_keeps (fun k hk => by have hk' : k < 2 := hk; show 2 * k ≤ k + 1; omega)
    ex_tight_limits

/-- The limit of the last task is reached: it starts in cycle 4 and ends in cycle 7. -/
theorem ex_tight_reached : StartsAt exTight 1 1 4 ∧ 4 + exTight.d 1 = 3 + 4 * 1 := by
  unfold StartsAt; decide

/-- The same two tasks.  One word can be issued in cycle 0, one in cycle 4 and
    one in every cycle from cycle 9 on. -/
def exSpread : Plant :=
  { exTight with r := fun t => if t = 0 ∨ t = 4 ∨ 9 ≤ t then 1 else 0 }

/-- As `exSpread`, but two words can be issued in cycle 0 and none in cycle 4. -/
def exBurst : Plant :=
  { exTight with r := fun t => if t = 0 then 2 else if 9 ≤ t then 1 else 0 }

theorem ex_spread_sum (n : Nat) : sum exSpread.r (n + 9) = 2 + n := by
  induction n with
  | zero => decide
  | succ n ih =>
    have h : exSpread.r (n + 9) = 1 := by
      show (if n + 9 = 0 ∨ n + 9 = 4 ∨ 9 ≤ n + 9 then 1 else 0) = 1
      rw [ite_eq_left (by omega)]
    show sum exSpread.r (n + 9) + exSpread.r (n + 9) = 2 + (n + 1)
    omega

theorem ex_burst_sum (n : Nat) : sum exBurst.r (n + 9) = 2 + n := by
  induction n with
  | zero => decide
  | succ n ih =>
    have h : exBurst.r (n + 9) = 1 := by
      show (if n + 9 = 0 then 2 else if 9 ≤ n + 9 then 1 else 0) = 1
      rw [ite_eq_right (by omega), ite_eq_left (by omega)]
    show sum exBurst.r (n + 9) + exBurst.r (n + 9) = 2 + (n + 1)
    omega

theorem ex_spread_good : exSpread.Good where
  d_pos _ _ := by show 1 ≤ 3; omega
  rel_mono _ _ h := h
  g_le t := Nat.le_refl (t+1)
  g_mono _ _ h := Nat.succ_le_succ h
  g_grows c := ⟨c, Nat.le_succ c⟩
  supply_grows c := ⟨c + 8, by
    show c ≤ sum exSpread.r (c + 9); rw [ex_spread_sum]; omega⟩

theorem ex_burst_good : exBurst.Good where
  d_pos _ _ := by show 1 ≤ 3; omega
  rel_mono _ _ h := h
  g_le t := Nat.le_refl (t+1)
  g_mono _ _ h := Nat.succ_le_succ h
  g_grows c := ⟨c, Nat.le_succ c⟩
  supply_grows c := ⟨c + 8, by
    show c ≤ sum exBurst.r (c + 9); rw [ex_burst_sum]; omega⟩

/-- By every cycle the total supply of `exBurst` is at least that of `exSpread`. -/
theorem ex_total_supply : ∀ t, exSpread.supply t ≤ exBurst.supply t
  | 0 => by decide
  | 1 => by decide
  | 2 => by decide
  | 3 => by decide
  | 4 => by decide
  | 5 => by decide
  | 6 => by decide
  | 7 => by decide
  | n + 8 => by
    show sum exSpread.r (n + 9) ≤ sum exBurst.r (n + 9)
    rw [ex_spread_sum, ex_burst_sum]; exact Nat.le_refl _

/-- Still the second task starts later with `exBurst`, in cycle 9 and not in
    cycle 4: what the loader cannot issue while it is stopped is lost.  Theorem 8
    needs the two supplies to be compared cycle by cycle. -/
theorem ex_total_not_enough : StartsAt exSpread 1 1 4 ∧ StartsAt exBurst 1 1 9 := by
  unfold StartsAt; decide

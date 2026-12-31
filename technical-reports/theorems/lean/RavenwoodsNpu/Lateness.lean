import RavenwoodsNpu.Theorem4F

/-
  Theorem 7: how late the machine of theorem 4F can be, and theorem 8: a better
  supply, shorter tasks or a larger storage never make a task end later.
  No Mathlib.
-/

variable {p : Plant} {S : Nat}

/-- The promise of the supply, as seen in one run of the machine.  In any window
    of `m` cycles at whose cycles there is room left after the loader has issued,
    at least `β m` is issued.  Nothing is promised for other windows. -/
def Keeps (p : Plant) (S : Nat) (β : Nat → Nat) : Prop :=
  ∀ s m, (∀ u, s ≤ u → u < s + m → issued p S u < p.rel (done p S u) + S) →
    before (issued p S) s + β m ≤ before (issued p S) (s + m)

/-- The numbers `u k` are large enough to be limits of the ends.  `inv x` is a
    number of cycles in which the promise covers the amount `x`, and `D` the
    number of cycles from issue to use.  The least such numbers are
    `u k = d k + max (u (k-1), D + inv (need k), max over i < k with
     rel i + S < need k of (u i + D + inv (need k - (rel i + S))))`,
    where the last two count only if `need k` is not zero. -/
structure Limits (p : Plant) (S D : Nat) (inv u : Nat → Nat) : Prop where
  alone : ∀ k, k < p.n → p.d k ≤ u k
  after : ∀ k, k + 1 < p.n → u k + p.d (k+1) ≤ u (k+1)
  first : ∀ k, k < p.n → 0 < p.need k → D + inv (p.need k) + p.d k ≤ u k
  stop : ∀ i k, i < k → k < p.n → p.rel i + S < p.need k →
    u i + D + inv (p.need k - (p.rel i + S)) + p.d k ≤ u k

/-! ### Lemmas that need only that `rel` never decreases -/

private theorem issued_succ' (hrel : ∀ x y, x ≤ y → p.rel x ≤ p.rel y) (t : Nat) :
    issued p S t ≤ issued p S (t+1) := by
  have h1 := theorem4F_1 p S t
  have h2 := hrel _ _ (done_succ p S t)
  rw [issued_eq p S (t+1)]
  simp only [before]; omega

private theorem issued_mono' (hrel : ∀ x y, x ≤ y → p.rel x ≤ p.rel y) {t t' : Nat}
    (h : t ≤ t') : issued p S t ≤ issued p S t' := by
  induction t' with
  | zero => have : t = 0 := by omega
            subst this; exact Nat.le_refl _
  | succ t' ih =>
    by_cases ht : t = t' + 1
    · subst ht; exact Nat.le_refl _
    · exact Nat.le_trans (ih (by omega)) (issued_succ' hrel t')

/-- Either every cycle up to `T` has the property `P`, or there is a last one
    without it. -/
private theorem all_or_last (P : Nat → Prop) (T : Nat) :
    (∀ x, x ≤ T → P x) ∨ ∃ y, y ≤ T ∧ ¬ P y ∧ ∀ x, y < x → x ≤ T → P x := by
  induction T with
  | zero =>
    by_cases h : P 0
    · refine Or.inl fun x hx => ?_
      have : x = 0 := by omega
      subst this; exact h
    · exact Or.inr ⟨0, Nat.le_refl _, h, fun x h1 h2 => by omega⟩
  | succ T ih =>
    by_cases h : P (T+1)
    · cases ih with
      | inl h1 =>
        refine Or.inl fun x hx => ?_
        by_cases hx' : x = T + 1
        · subst hx'; exact h
        · exact h1 x (by omega)
      | inr h1 =>
        obtain ⟨y, hy, hn, ha⟩ := h1
        refine Or.inr ⟨y, by omega, hn, fun x h2 h3 => ?_⟩
        by_cases hx' : x = T + 1
        · subst hx'; exact h
        · exact ha x h2 (by omega)
    · exact Or.inr ⟨T+1, Nat.le_refl _, h, fun x h1 h2 => by omega⟩

/-- The limits of the ends never decrease. -/
theorem Limits.mono {D : Nat} {inv u : Nat → Nat} (hu : Limits p S D inv u) :
    ∀ {i k : Nat}, i ≤ k → k < p.n → u i ≤ u k := by
  intro i k
  induction k with
  | zero => intro h _; have : i = 0 := by omega
            subst this; exact Nat.le_refl _
  | succ k ih =>
    intro h hk
    by_cases hi : i = k + 1
    · subst hi; exact Nat.le_refl _
    · have h1 := ih (by omega) (by omega)
      have h2 := hu.after k hk
      omega

/-- **Theorem 7.**  If the supply keeps its promise `β`, what was issued can be
    used `D` cycles later, and the storage has room for each task alone, then
    every task starts, and task `k` ends no later than `u k`. -/
theorem theorem7 {D : Nat} {β inv u : Nat → Nat}
    (hd : ∀ k, k < p.n → 1 ≤ p.d k)
    (hrel : ∀ x y, x ≤ y → p.rel x ≤ p.rel y)
    (hg : ∀ t, p.g t ≤ t + 1 ∧ t + 1 ≤ p.g t + D)
    (hβ : ∀ x y, x ≤ y → β x ≤ β y) (hinv : ∀ x, x ≤ β (inv x))
    (hsup : Keeps p S β)
    (hroom : ∀ k, k < p.n → p.need k ≤ p.rel k + S)
    (hu : Limits p S D inv u) :
    ∀ k, k < p.n → ∃ t, StartsAt p S k t ∧ t + p.d k ≤ u k := by
  intro k
  induction k using Nat.strongRecOn with
  | _ k ih =>
  intro hk
  have hdu := hu.alone k hk
  obtain ⟨V, hV⟩ : ∃ V, V + p.d k = u k := ⟨u k - p.d k, by omega⟩
  -- the tasks before `k` have ended by cycle `V`
  have prev : ∀ i, i < k →
      i < (run p S V).started ∧ (run p S V).start i + p.d i ≤ V := by
    intro i hi
    obtain ⟨t, ht, hte⟩ := ih i hi (by omega)
    have h1 : u i ≤ u (k-1) := hu.mono (by omega) (by omega)
    have h2 := hu.after (k-1) (by omega)
    rw [show k - 1 + 1 = k by omega] at h2
    have h3 := hd i (by omega)
    have h4 := started_mono p S (show t + 1 ≤ V by omega)
    have h5 : i < (run p S V).started := by have := ht.2; omega
    have h6 := startsAt_unique ht (startsAt_start p S V i h5)
    exact ⟨h5, by omega⟩
  -- what task `k` needs is delivered by cycle `V`
  have ready : p.need k ≤ before (issued p S) (p.g V) := by
    apply Nat.le_of_not_lt
    intro hlow
    have hpos : 0 < p.need k := by omega
    have hfirst := hu.first k hk hpos
    have hgV := hg V
    -- something has arrived: the requests of the cycles up to `T`
    obtain ⟨T, hT⟩ : ∃ T, p.g V = T + 1 := ⟨p.g V - 1, by omega⟩
    rw [hT] at hlow hgV
    simp only [before] at hlow
    cases all_or_last (fun x => issued p S x < p.rel (done p S x) + S) T with
    | inl hall =>
      -- the loader never stopped
      have h1 : before (issued p S) 0 + β (T + 1)
          ≤ before (issued p S) (0 + (T + 1)) :=
        hsup 0 (T + 1) fun x _ hx => hall x (by omega)
      rw [Nat.zero_add] at h1
      simp only [before, Nat.zero_add] at h1
      have h2 := hβ (inv (p.need k)) (T + 1) (by omega)
      have h3 := hinv (p.need k)
      omega
    | inr hlast =>
      -- `y` is the last cycle in which the loader stopped
      obtain ⟨y, hy, hstop, hafter⟩ := hlast
      have h1 := theorem4F_1 p S y
      have hfull : issued p S y = p.rel (done p S y) + S := by omega
      have hle := issued_mono' (S := S) hrel hy
      have hroomk := hroom k hk
      have hj : done p S y < k := by
        apply Nat.lt_of_not_le
        intro h
        have := hrel _ _ h
        omega
      -- the task that was running had not ended
      have hyu : y ≤ u (done p S y) := by
        obtain ⟨t, ht, hte⟩ := ih _ hj (by omega)
        apply Nat.le_of_not_lt
        intro h
        have h4 := started_mono p S (show t + 1 ≤ y by omega)
        have h5 : done p S y < (run p S y).started := by have := ht.2; omega
        have h6 := startsAt_unique ht (startsAt_start p S y _ h5)
        have := (lt_done p S y (done p S y)).2 ⟨_, Nat.le_refl _, h5, by omega⟩
        omega
      have hs := hu.stop _ k hj hk (by omega)
      have h7 : before (issued p S) (y+1) + β (T - y)
          ≤ before (issued p S) (y + 1 + (T - y)) :=
        hsup (y+1) (T - y) fun x hx1 hx2 => hafter x (by omega) (by omega)
      rw [show y + 1 + (T - y) = T + 1 by omega] at h7
      simp only [before] at h7
      have h8 := hβ (inv (p.need k - (p.rel (done p S y) + S))) (T - y) (by omega)
      have h9 := hinv (p.need k - (p.rel (done p S y) + S))
      omega
  -- so task `k` has started by cycle `V`
  have hstarted : k < (run p S (V+1)).started := by
    have h1 : k ≤ (run p S V).started := by
      apply Nat.le_of_not_lt
      intro h
      have := (prev _ h).1
      omega
    by_cases h2 : (run p S V).started = k
    · have h3 := started_succ (S := S) (hg V).1
      have hfree : (run p S V).free p V = true := (free_iff _ _ _).2 fun i hi =>
        (prev i (by omega)).2
      rw [ite_eq_left ⟨by omega, hfree, by rw [h2]; exact ready⟩] at h3
      omega
    · have := (started_le p S V).1
      omega
  refine ⟨_, startsAt_start p S (V+1) k hstarted, ?_⟩
  have := start_lt p S (V+1) k hstarted
  omega

/-- Plant `p'` is not worse than `p`: the same tasks with the same amounts, none
    of them longer, in every cycle at least the same supply, and no larger delay. -/
structure NotWorse (p p' : Plant) : Prop where
  n_eq : p'.n = p.n
  need_eq : p'.need = p.need
  rel_eq : p'.rel = p.rel
  d_le : ∀ k, p'.d k ≤ p.d k
  r_le : ∀ t, p.r t ≤ p'.r t
  g_le : ∀ t, p.g t ≤ p'.g t

/-- The invariant of theorem 8 over the cycles, as in `compare` of theorem 4F. -/
private theorem compare_plants {p' : Plant} {S' : Nat} (hp : p.Good) (hp' : p'.Good)
    (h : NotWorse p p') (hS : S ≤ S') : ∀ t,
    (run p S t).started ≤ (run p' S' t).started ∧
    (∀ u, u < t → issued p S u ≤ issued p' S' u) ∧
    ∀ i, i < (run p S t).started → (run p' S' t).start i ≤ (run p S t).start i := by
  intro t
  induction t with
  | zero => exact ⟨Nat.le_refl _, fun u h => by omega, fun i _ => Nat.le_refl _⟩
  | succ t ih =>
    obtain ⟨h1, h2, h3⟩ := ih
    have hdone : done p S t ≤ done p' S' t := by
      apply Nat.le_of_not_lt; intro hlt
      obtain ⟨i, i1, i2, i3⟩ := (lt_done _ _ _ _).1 hlt
      have := h3 i i2
      have := h.d_le i
      have := (lt_done p' S' t (done p' S' t)).2 ⟨i, i1, by omega, by omega⟩
      omega
    have hq : ∀ u, u < t + 1 → issued p S u ≤ issued p' S' u := by
      intro u hu
      by_cases hut : u = t
      · subst hut
        have e1 : before (issued p S) u ≤ before (issued p' S') u := by
          cases u with
          | zero => exact Nat.le_refl _
          | succ u => exact h2 u (by omega)
        have e2 := hp.rel_mono _ _ hdone
        have e3 := h.r_le u
        rw [issued_eq p S u, issued_eq p' S' u, h.rel_eq]; omega
      · exact h2 u (by omega)
    have a1 := started_le p S t
    have a2 := started_le p' S' t
    have hstart : (run p S (t+1)).started = (run p S t).started + 1 →
        (run p S t).started < (run p' S' (t+1)).started := by
      intro hs
      by_cases hlt : (run p S t).started < (run p' S' t).started
      · omega
      · have heq : (run p' S' t).started = (run p S t).started := by omega
        obtain ⟨b1, b2, b3⟩ := startsAt_ready hp ⟨rfl, hs⟩
        have b4 := started_succ (S := S') (hp'.g_le t)
        have b5 : before (issued p S) (p.g t) ≤ before (issued p' S') (p.g t) :=
          before_le fun u hu => hq u (by have := hp.g_le t; omega)
        have b5' : before (issued p' S') (p.g t) ≤ before (issued p' S') (p'.g t) :=
          before_mono (fun _ _ h => issued_mono hp' S' h) (h.g_le t)
        have b6 : (run p' S' t).free p' t = true := (free_iff _ _ _).2 fun i hi => by
          have := (free_iff _ _ _).1 b2 i (by omega)
          have := h3 i (by omega)
          have := h.d_le i
          omega
        have b7 : p'.need (run p' S' t).started ≤ before (issued p' S') (p'.g t) := by
          rw [heq, h.need_eq]; omega
        have b8 : (run p' S' t).started < p'.n := by rw [heq, h.n_eq]; exact b1
        rw [ite_eq_left ⟨b8, b6, b7⟩] at b4
        omega
    refine ⟨?_, hq, fun i hi => ?_⟩
    · by_cases hs : (run p S (t+1)).started = (run p S t).started + 1
      · have := hstart hs; omega
      · omega
    · by_cases hi' : i < (run p S t).started
      · rw [(start_succ p S t).1 i hi', (start_succ p' S' t).1 i (by omega)]
        exact h3 i hi'
      · have hs : (run p S (t+1)).started = (run p S t).started + 1 := by omega
        have hii : i = (run p S t).started := by omega
        subst hii
        rw [(start_succ p S t).2 hs]
        have := start_lt p' S' (t+1) _ (hstart hs)
        omega

/-- **Theorem 8.**  Every task that starts still starts with a plant that is not
    worse and a storage that is not smaller, and it neither starts nor ends later. -/
theorem theorem8 {p' : Plant} {S' : Nat} (hp : p.Good) (hp' : p'.Good) (h : NotWorse p p')
    (hS : S ≤ S') {k t : Nat} (hk : StartsAt p S k t) :
    ∃ t', StartsAt p' S' k t' ∧ t' ≤ t ∧ t' + p'.d k ≤ t + p.d k := by
  obtain ⟨h1, _, h3⟩ := compare_plants hp hp' h hS (t+1)
  have hlt : k < (run p S (t+1)).started := by rw [hk.2]; omega
  have h4 := startsAt_unique hk (startsAt_start p S (t+1) k hlt)
  have h5 := h3 k hlt
  have h6 := h.d_le k
  exact ⟨_, startsAt_start p' S' (t+1) k (by omega), by omega, by omega⟩

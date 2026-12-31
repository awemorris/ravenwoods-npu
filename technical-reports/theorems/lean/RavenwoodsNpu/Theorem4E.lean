import RavenwoodsNpu.Theorem4

/-
  Theorem 4E and Lemma 7.  Plain Lean 4, no Mathlib.

  Theorem 4E separates four amounts that are the same in theorem 4D:
    `q t`    what was issued (reserved in the storage) by cycle t,
    `a t`    what was delivered by cycle t,
    `need k` the total that must be delivered before task k starts,
    `rel k`  the total that is released once the first k tasks have ended.
  Tasks are 0, 1, ..., n-1, so `need k` is nu_{k+1} and `rel k` is rho_k when
  tasks are numbered from 1.
-/

/-- The last `m ≤ n` such that task `m-1` ended before cycle `t`; 0 if there is none. -/
def ended (e : Nat → Nat) (t : Nat) : Nat → Nat
  | 0     => 0
  | n + 1 => if e n < t then n + 1 else ended e t n

/-- `A k` is the first cycle by which what task k needs has been delivered. -/
def FirstReady (a need A : Nat → Nat) (n : Nat) : Prop :=
  ∀ k, k < n → need k ≤ a (A k) ∧ ∀ t, need k ≤ a t → A k ≤ t

/-- A task starts after what it needs was delivered and after the task before it
    ended.  It may start later. -/
def ValidE (a need d s : Nat → Nat) (n : Nat) : Prop :=
  ∀ k, k < n → need k ≤ a (s k) ∧ ∀ i, i + 1 = k → s i + d i ≤ s k

/-- In every cycle up to the end of the last task, what was issued and is not
    yet released is at most `S`. -/
def FitsE (q rel d s : Nat → Nat) (n S : Nat) : Prop :=
  ∀ k, k < n → ∀ t, t ≤ s k + d k → q t ≤ S + rel (ended (fun i => s i + d i) t n)

/-- The condition of theorem 4E, for every run of tasks j..k. -/
def ConditionE (q rel d A : Nat → Nat) (n S : Nat) : Prop :=
  ∀ j k, j ≤ k → k < n → q (A j + (sum d (k+1) - sum d j)) ≤ S + rel k

/-- `ended` is more than `k` exactly when some task from k on ended before `t`. -/
theorem lt_ended (e : Nat → Nat) (t k : Nat) :
    ∀ n, k < ended e t n ↔ ∃ i, k ≤ i ∧ i < n ∧ e i < t := by
  intro n
  induction n with
  | zero => simp [ended]
  | succ n ih =>
    unfold ended
    split
    · next h =>
      constructor
      · intro hk; exact ⟨n, by omega, by omega, h⟩
      · intro ⟨i, h1, h2, _⟩; omega
    · next h =>
      rw [ih]
      constructor
      · intro ⟨i, h1, h2, h3⟩; exact ⟨i, h1, by omega, h3⟩
      · intro ⟨i, h1, h2, h3⟩
        refine ⟨i, h1, ?_, h3⟩
        by_cases hi : i = n
        · subst hi; exact absurd h3 h
        · omega

theorem ended_le (e : Nat → Nat) (t n : Nat) : ended e t n ≤ n := by
  by_cases h : n < ended e t n
  · obtain ⟨i, h1, h2, _⟩ := (lt_ended e t n n).1 h; omega
  · omega

theorem endsE_mono {a need d s : Nat → Nat} {n : Nat} (hv : ValidE a need d s n) :
    ∀ {i k : Nat}, i ≤ k → k < n → s i + d i ≤ s k + d k := by
  intro i k
  induction k with
  | zero => intro h _; have : i = 0 := by omega
            subst this; exact Nat.le_refl _
  | succ k ih =>
    intro h hk
    by_cases hi : i = k + 1
    · subst hi; exact Nat.le_refl _
    · have h1 := ih (by omega) (by omega)
      have h2 := (hv (k+1) hk).2 k rfl
      omega

/-- Every valid schedule ends task k no earlier than `A j + d j + ... + d k`. -/
theorem endE_lower {a need d s A : Nat → Nat} {n : Nat}
    (hA : FirstReady a need A n) (hv : ValidE a need d s n) :
    ∀ {j k : Nat}, j ≤ k → k < n → A j + (sum d (k+1) - sum d j) ≤ s k + d k := by
  intro j k
  induction k with
  | zero =>
    intro h hk; have : j = 0 := by omega
    subst this
    have := (hA 0 hk).2 _ (hv 0 hk).1
    simp only [sum]; omega
  | succ k ih =>
    intro h hk
    by_cases hj : j = k + 1
    · subst hj
      have := (hA (k+1) hk).2 _ (hv (k+1) hk).1
      simp only [sum]; omega
    · have h1 := ih (by omega) (by omega)
      have h2 := (hv (k+1) hk).2 k rfl
      have h3 := sum_mono d (show j ≤ k + 1 by omega)
      simp only [sum] at h1 h3 ⊢; omega

/-- The greedy schedule of `Theorem4.lean`, for the first ready cycles `A`. -/
theorem greedy_validE {a need d A : Nat → Nat} {n : Nat}
    (ha : ∀ x y, x ≤ y → a x ≤ a y) (hA : FirstReady a need A n) :
    ValidE a need d (greedy d A) n := by
  intro k hk
  cases k with
  | zero => exact ⟨(hA 0 hk).1, fun i h => by omega⟩
  | succ k =>
    refine ⟨Nat.le_trans (hA (k+1) hk).1 (ha _ _ (Nat.le_max_right _ _)), ?_⟩
    intro i hi
    have : i = k := by omega
    subst this; exact Nat.le_max_left _ _

/-- The greedy schedule is never behind any valid schedule. -/
theorem greedyE_first {a need d s A : Nat → Nat} {n : Nat}
    (hA : FirstReady a need A n) (hv : ValidE a need d s n) {k : Nat} (hk : k < n) :
    greedy d A k + d k ≤ s k + d k := by
  obtain ⟨j, hj, he⟩ := greedy_end d A k
  rw [he]; exact endE_lower hA hv hj hk

theorem necessaryE {q a need rel d s A : Nat → Nat} {n S : Nat}
    (hq : ∀ x y, x ≤ y → q x ≤ q y) (hr : ∀ x y, x ≤ y → rel x ≤ rel y)
    (hA : FirstReady a need A n)
    (hv : ValidE a need d s n) (hf : FitsE q rel d s n S) : ConditionE q rel d A n S := by
  intro j k hj hk
  have h1 := hq _ _ (endE_lower hA hv hj hk)
  have h2 := hf k hk _ (Nat.le_refl _)
  have h3 : ended (fun i => s i + d i) (s k + d k) n ≤ k := by
    apply Nat.le_of_not_lt
    intro h
    obtain ⟨i, hi, hn, he⟩ := (lt_ended _ _ _ _).1 h
    have := endsE_mono hv hi hn
    omega
  have h4 := hr _ _ h3
  omega

theorem sufficientE {q rel d A : Nat → Nat} {n S : Nat}
    (hq : ∀ x y, x ≤ y → q x ≤ q y) (hr : ∀ x y, x ≤ y → rel x ≤ rel y)
    (hc : ConditionE q rel d A n S) : FitsE q rel d (greedy d A) n S := by
  intro k hk t ht
  obtain ⟨m, hm, htm, hb⟩ := first_end (fun i => greedy d A i + d i) t k ht
  obtain ⟨j, hj, he⟩ := greedy_end d A m
  have h1 := hc j m hj (by omega)
  have h2 : m ≤ ended (fun i => greedy d A i + d i) t n := by
    cases m with
    | zero => omega
    | succ m => exact (lt_ended _ _ _ _).2 ⟨m, Nat.le_refl _, by omega, hb m (by omega)⟩
  have h3 := hq _ _ htm
  have h4 := hr _ _ h2
  simp only [he] at h3
  omega

/-- **Theorem 4E.**  Some valid schedule keeps the reserved amount within `S` if
    and only if the condition holds. -/
theorem theorem4E {q a need rel d A : Nat → Nat} {n S : Nat}
    (hq : ∀ x y, x ≤ y → q x ≤ q y) (ha : ∀ x y, x ≤ y → a x ≤ a y)
    (hr : ∀ x y, x ≤ y → rel x ≤ rel y) (hA : FirstReady a need A n) :
    (∃ s, ValidE a need d s n ∧ FitsE q rel d s n S) ↔ ConditionE q rel d A n S :=
  ⟨fun ⟨_, hv, hf⟩ => necessaryE hq hr hA hv hf,
   fun hc => ⟨greedy d A, greedy_validE ha hA, sufficientE hq hr hc⟩⟩

/-- If everything needed is delivered in the end, the first ready cycles exist. -/
theorem firstReady_exists {a need : Nat → Nat} {n : Nat}
    (h : ∀ k, k < n → ∃ t, need k ≤ a t) : ∃ A, FirstReady a need A n := by
  have h1 : ∀ k, ∃ m, k < n → need k ≤ a m ∧ ∀ t, need k ≤ a t → m ≤ t := by
    intro k
    by_cases hk : k < n
    · obtain ⟨t, ht⟩ := h k hk
      obtain ⟨m, _, hm, hb⟩ := first_end a _ t ht
      refine ⟨m, fun _ => ⟨hm, fun x hx => ?_⟩⟩
      by_cases hlt : x < m
      · have := hb x hlt; omega
      · omega
    · exact ⟨0, fun hk' => absurd hk' hk⟩
  exact ⟨fun k => Classical.choose (h1 k), fun k hk => Classical.choose_spec (h1 k) hk⟩

/-! Theorem 4D is the case `q = a`, `need k = w 0 + ... + w k`,
    `rel k = w 0 + ... + w (k-1)`. -/

/-- In a valid schedule the released weights are those of the tasks up to the
    last one that ended. -/
theorem released_eq {a w d s : Nat → Nat} {n : Nat} (hv : Valid a w d s n) (t : Nat) :
    released w (fun i => s i + d i) n t = sum w (ended (fun i => s i + d i) t n) := by
  apply Nat.le_antisymm
  · refine released_le w _ _ t n fun i hi hn => Nat.le_of_not_lt fun h => ?_
    have := (lt_ended (fun i => s i + d i) t _ n).2 ⟨i, hi, hn, h⟩
    omega
  · refine le_released w _ _ t n (ended_le _ _ _) fun i hi => ?_
    obtain ⟨m, h1, h2, h3⟩ := (lt_ended _ _ _ _).1 hi
    have := ends_mono hv h1 h2
    omega

theorem fits_iff_fitsE {a w d s : Nat → Nat} {n S : Nat} (hv : Valid a w d s n) :
    Fits a w d s n S ↔ FitsE a (sum w) d s n S := by
  unfold Fits FitsE
  simp only [released_eq hv]

/-- The statement of `theorem4`, proved from theorem 4E. -/
theorem theorem4D_of_4E {a w d A : Nat → Nat} {n S : Nat}
    (ha : ∀ x y, x ≤ y → a x ≤ a y) (hA : FirstArrival a w A n) :
    (∃ s, Valid a w d s n ∧ Fits a w d s n S) ↔ Condition a w d A n S := by
  have h := theorem4E (q := a) (need := fun k => sum w (k+1)) (rel := sum w) (d := d) (S := S)
    ha ha (fun _ _ h => sum_mono w h) hA
  refine Iff.trans ⟨?_, ?_⟩ h
  · intro ⟨s, hv, hf⟩; exact ⟨s, hv, (fits_iff_fitsE hv).1 hf⟩
  · intro ⟨s, hv, hf⟩; exact ⟨s, hv, (fits_iff_fitsE (a := a) hv).2 hf⟩

/-! ### Lemma 7: smaller tasks never need more storage

  The small tasks are 0, 1, ..., c n - 1.  Large task k is the small tasks
  c k, ..., c (k+1) - 1 taken together. -/

/-- The total of `f` over the small tasks of large task `k`. -/
def group (f c : Nat → Nat) (k : Nat) : Nat := sum f (c (k+1)) - sum f (c k)

theorem sum_group (f c : Nat → Nat) (h0 : c 0 = 0) (hc : ∀ k, c k ≤ c (k+1)) :
    ∀ n, sum (group f c) n = sum f (c n) := by
  intro n
  induction n with
  | zero => simp [sum, h0]
  | succ n ih =>
    have := sum_mono f (hc n)
    simp only [sum, ih, group]; omega

theorem cuts_mono {c : Nat → Nat} (hc : ∀ k, c k ≤ c (k+1)) {i k : Nat} (h : i ≤ k) :
    c i ≤ c k := by
  induction k with
  | zero => have : i = 0 := by omega
            subst this; exact Nat.le_refl _
  | succ k ih =>
    by_cases hi : i = k + 1
    · subst hi; exact Nat.le_refl _
    · exact Nat.le_trans (ih (by omega)) (hc k)

/-- Every small task lies in a large one. -/
theorem in_group {c : Nat → Nat} (h0 : c 0 = 0) {i : Nat} :
    ∀ n, i < c n → ∃ k, k < n ∧ c k ≤ i ∧ i < c (k+1) := by
  intro n
  induction n with
  | zero => intro h; omega
  | succ n ih =>
    intro h
    by_cases hi : i < c n
    · obtain ⟨k, hk, r⟩ := ih hi; exact ⟨k, by omega, r⟩
    · exact ⟨n, by omega, by omega, h⟩

/-- **Lemma 7.**  A storage that is enough for the large tasks is enough for the
    small ones. -/
theorem lemma7 {a w d c : Nat → Nat} {n S : Nat}
    (ha : ∀ x y, x ≤ y → a x ≤ a y) (h0 : c 0 = 0) (hc : ∀ k, c k ≤ c (k+1))
    (h : ∃ s, Valid a (group w c) (group d c) s n ∧ Fits a (group w c) (group d c) s n S) :
    ∃ s, Valid a w d s (c n) ∧ Fits a w d s (c n) S := by
  obtain ⟨s, hv, hf⟩ := h
  have hw := sum_group w c h0 hc
  have hd := sum_group d c h0 hc
  obtain ⟨A, hA⟩ := firstArrival_exists (n := n) fun k hk => ⟨s k, (hv k hk).1⟩
  obtain ⟨A', hA'⟩ : ∃ A', FirstArrival a w A' (c n) := firstArrival_exists fun i hi => by
    obtain ⟨k, hk, h1, h2⟩ := in_group h0 n hi
    refine ⟨A k, Nat.le_trans (sum_mono w (show i + 1 ≤ c (k+1) by omega)) ?_⟩
    rw [← hw]; exact (hA k hk).1
  have hcond := necessary ha hA hv hf
  refine (theorem4 ha hA').2 fun j k hjk hk => ?_
  obtain ⟨x, hx, x1, x2⟩ := in_group h0 n (show j < c n by omega)
  obtain ⟨y, hy, y1, y2⟩ := in_group h0 n hk
  have hxy : x ≤ y := by
    apply Nat.le_of_not_lt; intro hlt
    have := cuts_mono hc (show y + 1 ≤ x by omega); omega
  have e1 := hcond x y hxy hy
  rw [hw, hd, hd] at e1
  have e2 : A' j ≤ A x := (hA' j (by omega)).2 _ (by
    refine Nat.le_trans (sum_mono w (show j + 1 ≤ c (x+1) by omega)) ?_
    rw [← hw]; exact (hA x hx).1)
  have e3 := sum_mono d x1
  have e4 := sum_mono d (show k + 1 ≤ c (y+1) by omega)
  have e5 := sum_mono w y1
  have e6 := ha (A' j + (sum d (k+1) - sum d j)) (A x + (sum d (c (y+1)) - sum d (c x))) (by omega)
  omega

/-- `S` is the smallest storage in which some valid schedule fits. -/
def MinStorage (a w d : Nat → Nat) (n S : Nat) : Prop :=
  (∃ s, Valid a w d s n ∧ Fits a w d s n S) ∧
    ∀ S', (∃ s, Valid a w d s n ∧ Fits a w d s n S') → S ≤ S'

/-- Lemma 7 for the smallest storages. -/
theorem lemma7_min {a w d c : Nat → Nat} {n small large : Nat}
    (ha : ∀ x y, x ≤ y → a x ≤ a y) (h0 : c 0 = 0) (hc : ∀ k, c k ≤ c (k+1))
    (h1 : MinStorage a w d (c n) small) (h2 : MinStorage a (group w c) (group d c) n large) :
    small ≤ large :=
  h1.2 _ (lemma7 ha h0 hc h2.1)

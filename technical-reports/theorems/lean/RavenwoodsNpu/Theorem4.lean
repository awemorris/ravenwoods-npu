/-
  Theorem 4, clocked form.  Plain Lean 4, no Mathlib.

  Tasks 0, 1, ..., n-1 run one at a time and in order.  Task k needs the
  weights `w k` and takes `d k` cycles.  `a t` is the amount of weights that
  arrived by cycle t: any function that never decreases.
-/

/-- `sum f n = f 0 + f 1 + ... + f (n-1)`. -/
def sum (f : Nat → Nat) : Nat → Nat
  | 0     => 0
  | n + 1 => sum f n + f n

/-- The weights of the tasks that ended before cycle `t`: they are released. -/
def released (w e : Nat → Nat) (n t : Nat) : Nat :=
  sum (fun i => if e i < t then w i else 0) n

/-- `A k` is the first cycle by which the weights of tasks 0..k have all arrived. -/
def FirstArrival (a w A : Nat → Nat) (n : Nat) : Prop :=
  ∀ k, k < n → sum w (k+1) ≤ a (A k) ∧ ∀ t, sum w (k+1) ≤ a t → A k ≤ t

/-- `s` gives the start of each task.  A task starts after its weights have
    arrived and after the task before it ended.  It may start later. -/
def Valid (a w d s : Nat → Nat) (n : Nat) : Prop :=
  ∀ k, k < n → sum w (k+1) ≤ a (s k) ∧ ∀ i, i + 1 = k → s i + d i ≤ s k

/-- In every cycle up to the end of the last task, what arrived and is not yet
    released fits in a storage of size `S`. -/
def Fits (a w d s : Nat → Nat) (n S : Nat) : Prop :=
  ∀ k, k < n → ∀ t, t ≤ s k + d k →
    a t ≤ S + released w (fun i => s i + d i) n t

/-- The condition of the theorem, for every run of tasks j..k. -/
def Condition (a w d A : Nat → Nat) (n S : Nat) : Prop :=
  ∀ j k, j ≤ k → k < n → a (A j + (sum d (k+1) - sum d j)) ≤ S + sum w k

/-- Start as early as possible. -/
def greedy (d A : Nat → Nat) : Nat → Nat
  | 0     => A 0
  | k + 1 => max (greedy d A k + d k) (A (k+1))

theorem sum_mono (f : Nat → Nat) {m n : Nat} (h : m ≤ n) : sum f m ≤ sum f n := by
  induction n with
  | zero => have : m = 0 := by omega
            subst this; exact Nat.le_refl _
  | succ n ih =>
    by_cases hm : m = n + 1
    · subst hm; exact Nat.le_refl _
    · have := ih (by omega)
      simp only [sum]; omega

/-- In a valid schedule the ends never go backwards. -/
theorem ends_mono {a w d s : Nat → Nat} {n : Nat} (hv : Valid a w d s n) :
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

/-- If no task from k on has ended before `t`, at most the first k are released. -/
theorem released_le (w e : Nat → Nat) (k t : Nat) :
    ∀ n, (∀ i, k ≤ i → i < n → t ≤ e i) → released w e n t ≤ sum w k := by
  intro n
  induction n with
  | zero => intro _; simp [released, sum]
  | succ n ih =>
    intro h
    have h1 := ih (fun i a b => h i a (by omega))
    simp only [released, sum] at h1 ⊢
    by_cases hk : k ≤ n
    · have := h n hk (by omega)
      rw [ite_eq_right (by omega)]; omega
    · -- here n < k, so the whole sum is at most `sum w (n+1)`
      have key : ∀ m, sum (fun i => if e i < t then w i else 0) m ≤ sum w m := by
        intro m
        induction m with
        | zero => exact Nat.le_refl _
        | succ m ihm => simp only [sum]; split <;> omega
      have h2 := key (n+1)
      have h3 := sum_mono w (show n + 1 ≤ k by omega)
      simp only [sum] at h2 h3; omega

/-- If the first k tasks have ended before `t`, at least they are released. -/
theorem le_released (w e : Nat → Nat) (k t : Nat) :
    ∀ n, k ≤ n → (∀ i, i < k → e i < t) → sum w k ≤ released w e n t := by
  intro n
  induction n with
  | zero => intro h _; have : k = 0 := by omega
            subst this; simp [sum]
  | succ n ih =>
    intro h he
    by_cases hk : k = n + 1
    · subst hk
      have key : ∀ m, m ≤ n + 1 →
          sum w m ≤ sum (fun i => if e i < t then w i else 0) m := by
        intro m
        induction m with
        | zero => intro _; exact Nat.le_refl _
        | succ m ihm =>
          intro hm
          have h1 := ihm (by omega)
          simp only [sum]; rw [ite_eq_left (he m (by omega))]; omega
      exact key (n+1) (Nat.le_refl _)
    · have h1 := ih (by omega) he
      simp only [released, sum] at h1 ⊢; omega

/-- Every valid schedule ends task k no earlier than `A j + d j + ... + d k`. -/
theorem end_lower {a w d s A : Nat → Nat} {n : Nat}
    (hA : FirstArrival a w A n) (hv : Valid a w d s n) :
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

/-- The greedy end is one of the values `A j + d j + ... + d k`. -/
theorem greedy_end (d A : Nat → Nat) :
    ∀ k, ∃ j, j ≤ k ∧ greedy d A k + d k = A j + (sum d (k+1) - sum d j) := by
  intro k
  induction k with
  | zero => exact ⟨0, Nat.le_refl _, by simp [greedy, sum]⟩
  | succ k ih =>
    obtain ⟨j, hj, he⟩ := ih
    by_cases h : A (k+1) ≤ greedy d A k + d k
    · refine ⟨j, by omega, ?_⟩
      have h3 := sum_mono d (show j ≤ k + 1 by omega)
      simp only [greedy, Nat.max_eq_left h]
      simp only [sum] at he h3 ⊢; omega
    · refine ⟨k+1, Nat.le_refl _, ?_⟩
      simp only [greedy, Nat.max_eq_right (Nat.le_of_not_le h)]
      simp only [sum]; omega

theorem greedy_valid {a w d A : Nat → Nat} {n : Nat}
    (ha : ∀ x y, x ≤ y → a x ≤ a y) (hA : FirstArrival a w A n) :
    Valid a w d (greedy d A) n := by
  intro k hk
  cases k with
  | zero => exact ⟨(hA 0 hk).1, fun i h => by omega⟩
  | succ k =>
    refine ⟨Nat.le_trans (hA (k+1) hk).1 (ha _ _ (Nat.le_max_right _ _)), ?_⟩
    intro i hi
    have : i = k := by omega
    subst this; exact Nat.le_max_left _ _

/-- The greedy schedule is never behind any valid schedule. -/
theorem greedy_first {a w d s A : Nat → Nat} {n : Nat}
    (hA : FirstArrival a w A n) (hv : Valid a w d s n) {k : Nat} (hk : k < n) :
    greedy d A k + d k ≤ s k + d k := by
  obtain ⟨j, hj, he⟩ := greedy_end d A k
  rw [he]; exact end_lower hA hv hj hk

/-- Necessary: any valid schedule that fits gives the condition. -/
theorem necessary {a w d s A : Nat → Nat} {n S : Nat}
    (ha : ∀ x y, x ≤ y → a x ≤ a y) (hA : FirstArrival a w A n)
    (hv : Valid a w d s n) (hf : Fits a w d s n S) : Condition a w d A n S := by
  intro j k hj hk
  have h1 := ha _ _ (end_lower hA hv hj hk)
  have h2 := hf k hk _ (Nat.le_refl _)
  have h3 := released_le w (fun i => s i + d i) k (s k + d k) n
    (fun i hi hn => ends_mono hv hi hn)
  omega

/-- Among the first k+1 ends there is a first one that is not before `t`. -/
theorem first_end (e : Nat → Nat) (t : Nat) :
    ∀ k, t ≤ e k → ∃ m, m ≤ k ∧ t ≤ e m ∧ ∀ i, i < m → e i < t := by
  intro k
  induction k with
  | zero => intro h; exact ⟨0, Nat.le_refl _, h, fun i hi => by omega⟩
  | succ k ih =>
    intro h
    by_cases hx : ∃ i, i ≤ k ∧ t ≤ e i
    · obtain ⟨i, hi, hti⟩ := hx
      by_cases hk : t ≤ e k
      · obtain ⟨m, hm, r⟩ := ih hk; exact ⟨m, by omega, r⟩
      · -- strong induction is not needed: search below i
        have go : ∀ b, (∃ i, i < b ∧ t ≤ e i) →
            ∃ m, m < b ∧ t ≤ e m ∧ ∀ i, i < m → e i < t := by
          intro b
          induction b with
          | zero => intro ⟨i, hi, _⟩; omega
          | succ b ihb =>
            intro ⟨i, hi, hte⟩
            by_cases hy : ∃ i, i < b ∧ t ≤ e i
            · obtain ⟨m, hm, r⟩ := ihb hy; exact ⟨m, by omega, r⟩
            · have hib : i = b := by
                by_cases h' : i < b
                · exact absurd ⟨i, h', hte⟩ hy
                · omega
              subst hib
              exact ⟨i, by omega, hte, fun x hx' => by
                by_cases h' : t ≤ e x
                · exact absurd ⟨x, hx', h'⟩ hy
                · omega⟩
        obtain ⟨m, hm, r⟩ := go (k+1) ⟨i, by omega, hti⟩
        exact ⟨m, by omega, r⟩
    · exact ⟨k+1, Nat.le_refl _, h, fun i hi => by
        by_cases h' : t ≤ e i
        · exact absurd ⟨i, by omega, h'⟩ hx
        · omega⟩

/-- Sufficient: under the condition the greedy schedule fits. -/
theorem sufficient {a w d A : Nat → Nat} {n S : Nat}
    (ha : ∀ x y, x ≤ y → a x ≤ a y)
    (hc : Condition a w d A n S) : Fits a w d (greedy d A) n S := by
  intro k hk t ht
  obtain ⟨m, hm, htm, hb⟩ := first_end (fun i => greedy d A i + d i) t k ht
  obtain ⟨j, hj, he⟩ := greedy_end d A m
  have h1 := hc j m hj (by omega)
  have h2 := le_released w (fun i => greedy d A i + d i) m t n (by omega) hb
  have h3 := ha _ _ htm
  simp only [he] at h3
  omega

/-- **Theorem 4, clocked form.**  A storage of size `S` is enough for some
    valid schedule if and only if the condition holds. -/
theorem theorem4 {a w d A : Nat → Nat} {n S : Nat}
    (ha : ∀ x y, x ≤ y → a x ≤ a y) (hA : FirstArrival a w A n) :
    (∃ s, Valid a w d s n ∧ Fits a w d s n S) ↔ Condition a w d A n S :=
  ⟨fun ⟨_, hv, hf⟩ => necessary ha hA hv hf,
   fun hc => ⟨greedy d A, greedy_valid ha hA, sufficient ha hc⟩⟩

/-- If any valid schedule fits, the greedy one fits too. -/
theorem greedy_is_enough {a w d s A : Nat → Nat} {n S : Nat}
    (ha : ∀ x y, x ≤ y → a x ≤ a y) (hA : FirstArrival a w A n)
    (hv : Valid a w d s n) (hf : Fits a w d s n S) : Fits a w d (greedy d A) n S :=
  sufficient ha (necessary ha hA hv hf)

/-- If all the weights arrive in the end, the first arrivals exist. -/
theorem firstArrival_exists {a w : Nat → Nat} {n : Nat}
    (h : ∀ k, k < n → ∃ t, sum w (k+1) ≤ a t) : ∃ A, FirstArrival a w A n := by
  have h1 : ∀ k, ∃ m, k < n → sum w (k+1) ≤ a m ∧ ∀ t, sum w (k+1) ≤ a t → m ≤ t := by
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

#print axioms theorem4
#print axioms greedy_is_enough
#print axioms greedy_first
#print axioms firstArrival_exists

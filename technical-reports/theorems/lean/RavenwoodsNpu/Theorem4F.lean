import RavenwoodsNpu.Theorem4E

/-
  Theorem 4F: a loader that stops when the storage is full.  No Mathlib.

  The machine is a recursion over the cycles.  In cycle t the loader issues up
  to `r t`, but never reserves more than `S`.  By cycle t everything issued before
  cycle `g t` has been delivered.  Tasks start as early as possible.
-/

/-- The tasks and the supply. -/
structure Plant where
  /-- the number of tasks -/
  n : Nat
  /-- the cycles of each task -/
  d : Nat → Nat
  /-- `need k` must be delivered before task k starts -/
  need : Nat → Nat
  /-- `rel k` is released once the first k tasks have ended -/
  rel : Nat → Nat
  /-- what the loader can issue in cycle t when it does not stop -/
  r : Nat → Nat
  /-- what was issued before cycle `g t` is delivered by cycle t; 0 if nothing is -/
  g : Nat → Nat

/-- What the machine knows at the beginning of a cycle. -/
structure State where
  /-- `issued u` is the total issued by cycle u, for the cycles that are over -/
  issued : Nat → Nat
  /-- the number of tasks that have started -/
  started : Nat
  /-- `start i` is the cycle in which task i started, for `i < started` -/
  start : Nat → Nat

/-- The total issued before cycle `t`. -/
def before (q : Nat → Nat) : Nat → Nat
  | 0     => 0
  | t + 1 => q t

theorem before_le {q q' : Nat → Nat} {n : Nat} (h : ∀ u, u < n → q u ≤ q' u) :
    before q n ≤ before q' n := by
  cases n with
  | zero => exact Nat.le_refl _
  | succ n => exact h n (Nat.lt_succ_self n)

theorem before_mono {q : Nat → Nat} (hq : ∀ x y, x ≤ y → q x ≤ q y) {m n : Nat}
    (h : m ≤ n) : before q m ≤ before q n := by
  cases m with
  | zero => exact Nat.zero_le _
  | succ m =>
    cases n with
    | zero => omega
    | succ n => exact hq m n (by omega)

/-- The number of tasks that ended before cycle `t`. -/
def State.done (p : Plant) (t : Nat) (x : State) : Nat :=
  ended (fun i => x.start i + p.d i) t x.started

/-- What the loader may have issued in total by cycle `t`. -/
def State.limit (p : Plant) (S t : Nat) (x : State) : Nat := p.rel (x.done p t) + S

/-- The task that started last has ended by cycle `t`. -/
def State.free (p : Plant) (t : Nat) (x : State) : Bool :=
  match x.started with
  | 0     => true
  | k + 1 => x.start k + p.d k ≤ t

/-- The totals issued, after the loader has issued in cycle `t`. -/
def State.issue (p : Plant) (S t : Nat) (x : State) : Nat → Nat := fun u =>
  if u = t then min (before x.issued t + p.r t) (x.limit p S t) else x.issued u

/-- One cycle: the loader issues, then the next task starts if it can. -/
def step (p : Plant) (S t : Nat) (x : State) : State :=
  if x.started < p.n ∧ x.free p t = true ∧ p.need x.started ≤ before (x.issue p S t) (p.g t) then
    { issued := x.issue p S t
      started := x.started + 1
      start := fun i => if i = x.started then t else x.start i }
  else { issued := x.issue p S t, started := x.started, start := x.start }

/-- The state at the beginning of each cycle. -/
def run (p : Plant) (S : Nat) : Nat → State
  | 0     => { issued := fun _ => 0, started := 0, start := fun _ => 0 }
  | t + 1 => step p S t (run p S t)

/-- The total issued by cycle `t`. -/
def issued (p : Plant) (S t : Nat) : Nat := (run p S (t+1)).issued t

/-- The number of tasks that ended before cycle `t`. -/
def done (p : Plant) (S t : Nat) : Nat := (run p S t).done p t

/-- The loader stops in cycle `t`: it could issue more than the storage allows. -/
def Stops (p : Plant) (S t : Nat) : Prop :=
  p.rel (done p S t) + S < before (issued p S) t + p.r t

/-- Task `k` starts in cycle `t`; it ends in cycle `t + d k`. -/
def StartsAt (p : Plant) (S k t : Nat) : Prop :=
  (run p S t).started = k ∧ (run p S (t+1)).started = k + 1

/-- All tasks end. -/
def Completes (p : Plant) (S : Nat) : Prop := ∃ t, done p S t = p.n

/-- The loader does not stop in any cycle up to the end of the last task (in no
    cycle at all, if some task never ends). -/
def NeverStops (p : Plant) (S : Nat) : Prop := ∀ t, done p S t < p.n → ¬ Stops p S t

/-- The total supply by cycle `t`, when the loader does not stop. -/
def Plant.supply (p : Plant) (t : Nat) : Nat := sum p.r (t+1)

/-- The total delivered by cycle `t`, when the loader does not stop. -/
def Plant.delivered (p : Plant) (t : Nat) : Nat := before p.supply (p.g t)

/-- The assumptions of theorem 4F. -/
structure Plant.Good (p : Plant) : Prop where
  d_pos : ∀ k, k < p.n → 1 ≤ p.d k
  rel_mono : ∀ x y, x ≤ y → p.rel x ≤ p.rel y
  g_le : ∀ t, p.g t ≤ t + 1
  g_mono : ∀ x y, x ≤ y → p.g x ≤ p.g y
  g_grows : ∀ c, ∃ t, c ≤ p.g t
  supply_grows : ∀ c, ∃ t, c ≤ p.supply t

variable {p : Plant} {S : Nat}

/-! ### The equations of the machine -/

theorem step_issued (p : Plant) (S t : Nat) (x : State) :
    (step p S t x).issued = x.issue p S t := by
  unfold step; split <;> rfl

theorem run_issued (p : Plant) (S : Nat) {u : Nat} :
    ∀ {t}, u < t → (run p S t).issued u = issued p S u := by
  intro t
  induction t with
  | zero => intro h; omega
  | succ t ih =>
    intro h
    by_cases hu : u = t
    · subst hu; rfl
    · rw [← ih (by omega)]
      show (step p S t (run p S t)).issued u = _
      rw [step_issued]; exact ite_eq_right hu

theorem before_issued (p : Plant) (S t : Nat) :
    before (run p S t).issued t = before (issued p S) t := by
  cases t with
  | zero => rfl
  | succ t => exact run_issued p S (Nat.lt_succ_self t)

/-- The equation of the loader. -/
theorem issued_eq (p : Plant) (S t : Nat) :
    issued p S t = min (before (issued p S) t + p.r t) (p.rel (done p S t) + S) := by
  rw [← before_issued]
  show (step p S t (run p S t)).issued t = _
  rw [step_issued]; exact ite_eq_left rfl

/-- The rule for the start of a task. -/
theorem started_succ (hg : p.g t ≤ t + 1) :
    (run p S (t+1)).started =
      if (run p S t).started < p.n ∧ (run p S t).free p t = true ∧
          p.need (run p S t).started ≤ before (issued p S) (p.g t)
      then (run p S t).started + 1 else (run p S t).started := by
  have key : before ((run p S t).issue p S t) (p.g t) = before (issued p S) (p.g t) := by
    cases hm : p.g t with
    | zero => rfl
    | succ m =>
      show (run p S t).issue p S t m = issued p S m
      by_cases h : m = t
      · subst h; show _ = (step p S m (run p S m)).issued m; rw [step_issued]
      · rw [← run_issued p S (show m < t by omega)]; exact ite_eq_right h
  show (step p S t (run p S t)).started = _
  unfold step
  rw [key]
  split <;> rfl

theorem started_le (p : Plant) (S t : Nat) :
    (run p S t).started ≤ (run p S (t+1)).started ∧
      (run p S (t+1)).started ≤ (run p S t).started + 1 := by
  show _ ≤ (step p S t (run p S t)).started ∧ (step p S t (run p S t)).started ≤ _
  unfold step
  split <;> simp

theorem start_succ (p : Plant) (S t : Nat) :
    (∀ i, i < (run p S t).started → (run p S (t+1)).start i = (run p S t).start i) ∧
    ((run p S (t+1)).started = (run p S t).started + 1 →
      (run p S (t+1)).start (run p S t).started = t) := by
  show (∀ i, i < _ → (step p S t (run p S t)).start i = _) ∧
    ((step p S t (run p S t)).started = _ → (step p S t (run p S t)).start _ = t)
  unfold step
  split
  · refine ⟨fun i hi => ?_, fun _ => ?_⟩
    · exact ite_eq_right (by omega)
    · simp
  · refine ⟨fun i _ => rfl, fun h => ?_⟩
    exact absurd (show (run p S t).started = (run p S t).started + 1 from h) (by omega)

theorem started_le_n (p : Plant) (S : Nat) : ∀ t, (run p S t).started ≤ p.n := by
  intro t
  induction t with
  | zero => exact Nat.zero_le _
  | succ t ih =>
    show (step p S t (run p S t)).started ≤ _
    unfold step
    split
    · next h => exact h.1
    · exact ih

theorem started_mono (p : Plant) (S : Nat) {t : Nat} :
    ∀ {t'}, t ≤ t' → (run p S t).started ≤ (run p S t').started := by
  intro t'
  induction t' with
  | zero => intro h; have : t = 0 := by omega
            subst this; exact Nat.le_refl _
  | succ t' ih =>
    intro h
    by_cases ht : t = t' + 1
    · subst ht; exact Nat.le_refl _
    · exact Nat.le_trans (ih (by omega)) (started_le p S t').1

/-- Tasks that have started, started before this cycle. -/
theorem start_lt (p : Plant) (S : Nat) :
    ∀ t i, i < (run p S t).started → (run p S t).start i < t := by
  intro t
  induction t with
  | zero => intro i h; exact absurd h (Nat.not_lt_zero _)
  | succ t ih =>
    intro i h
    by_cases hi : i < (run p S t).started
    · rw [(start_succ p S t).1 i hi]; have := ih i hi; omega
    · have h1 := (started_le p S t).2
      have h2 : i = (run p S t).started := by omega
      subst h2
      rw [(start_succ p S t).2 (by omega)]; omega

theorem done_le (p : Plant) (S t : Nat) : done p S t ≤ (run p S t).started := ended_le _ _ _

theorem lt_done (p : Plant) (S t k : Nat) :
    k < done p S t ↔
      ∃ i, k ≤ i ∧ i < (run p S t).started ∧ (run p S t).start i + p.d i < t :=
  lt_ended _ _ _ _

theorem done_succ (p : Plant) (S t : Nat) : done p S t ≤ done p S (t+1) := by
  apply Nat.le_of_not_lt; intro h
  obtain ⟨i, h1, h2, h3⟩ := (lt_done _ _ _ _).1 h
  have := (lt_done p S (t+1) (done p S (t+1))).2
    ⟨i, h1, Nat.lt_of_lt_of_le h2 (started_le p S t).1, by
      rw [(start_succ p S t).1 i h2]; omega⟩
  omega

theorem done_mono (p : Plant) (S : Nat) {t t' : Nat} (h : t ≤ t') :
    done p S t ≤ done p S t' := by
  induction t' with
  | zero => have : t = 0 := by omega
            subst this; exact Nat.le_refl _
  | succ t' ih =>
    by_cases ht : t = t' + 1
    · subst ht; exact Nat.le_refl _
    · exact Nat.le_trans (ih (by omega)) (done_succ p S t')

theorem free_iff (p : Plant) (t : Nat) (x : State) :
    x.free p t = true ↔ ∀ i, i + 1 = x.started → x.start i + p.d i ≤ t := by
  unfold State.free
  split
  · next h => simp [h]
  · next k h =>
    simp only [decide_eq_true_eq, h]
    constructor
    · intro h1 i hi; have : i = k := by omega
      subst this; exact h1
    · intro h1; exact h1 k rfl

/-- The starts seen in any state are those of `StartsAt`. -/
theorem startsAt_start (p : Plant) (S : Nat) :
    ∀ t i, i < (run p S t).started → StartsAt p S i ((run p S t).start i) := by
  intro t
  induction t with
  | zero => intro i h; exact absurd h (Nat.not_lt_zero _)
  | succ t ih =>
    intro i h
    by_cases hi : i < (run p S t).started
    · rw [(start_succ p S t).1 i hi]; exact ih i hi
    · have h1 := (started_le p S t).2
      have h2 : i = (run p S t).started := by omega
      have h3 : (run p S (t+1)).started = (run p S t).started + 1 := by omega
      subst h2
      rw [(start_succ p S t).2 h3]; exact ⟨rfl, h3⟩

/-- A task starts at most once. -/
theorem startsAt_unique {k t t' : Nat} (h : StartsAt p S k t) (h' : StartsAt p S k t') :
    t = t' := by
  have key : ∀ {x y}, StartsAt p S k x → StartsAt p S k y → ¬ x < y := by
    intro x y hx hy hlt
    have := started_mono p S (show x + 1 ≤ y by omega)
    have := hx.2; have := hy.1; omega
  have := key h h'; have := key h' h; omega

/-- When task `k` starts, what it needs is delivered and the task before it has ended. -/
theorem startsAt_ready (hp : p.Good) {k t : Nat} (h : StartsAt p S k t) :
    k < p.n ∧ (run p S t).free p t = true ∧ p.need k ≤ before (issued p S) (p.g t) := by
  obtain ⟨h1, h2⟩ := h
  have h3 := started_succ (S := S) (hp.g_le t)
  rw [h2] at h3
  split at h3
  · next h => rw [h1] at h; exact h
  · omega

/-! ### Part 1 -/

/-- **Theorem 4F, part 1.**  The reserved amount is never more than `S`. -/
theorem theorem4F_1 (p : Plant) (S t : Nat) : issued p S t ≤ S + p.rel (done p S t) := by
  rw [issued_eq]; omega

theorem issued_succ (hp : p.Good) (S t : Nat) : issued p S t ≤ issued p S (t+1) := by
  have h1 := theorem4F_1 p S t
  have h2 := hp.rel_mono _ _ (done_succ p S t)
  rw [issued_eq p S (t+1)]
  simp only [before]; omega

/-- What was issued never decreases. -/
theorem issued_mono (hp : p.Good) (S : Nat) {t t' : Nat} (h : t ≤ t') :
    issued p S t ≤ issued p S t' := by
  induction t' with
  | zero => have : t = 0 := by omega
            subst this; exact Nat.le_refl _
  | succ t' ih =>
    by_cases ht : t = t' + 1
    · subst ht; exact Nat.le_refl _
    · exact Nat.le_trans (ih (by omega)) (issued_succ hp S t')

theorem before_supply (p : Plant) (t : Nat) : before p.supply t + p.r t = p.supply t := by
  cases t <;> simp [before, Plant.supply, sum]

theorem issued_le_supply (p : Plant) (S : Nat) : ∀ t, issued p S t ≤ p.supply t := by
  intro t
  have h := issued_eq p S t
  have h1 := before_supply p t
  induction t with
  | zero => simp only [before] at h h1; omega
  | succ t ih =>
    have := ih (issued_eq p S t) (before_supply p t)
    simp only [before] at h h1; omega

theorem supply_mono (p : Plant) {t t' : Nat} (h : t ≤ t') : p.supply t ≤ p.supply t' :=
  sum_mono p.r (by omega)

/-- What is there by cycle `t` was issued by cycle `t`. -/
theorem before_issued_le (hp : p.Good) (S t : Nat) :
    before (issued p S) (p.g t) ≤ issued p S t :=
  before_mono (fun _ _ h => issued_mono hp S h) (hp.g_le t)

theorem before_issued_le_delivered (p : Plant) (S t : Nat) :
    before (issued p S) (p.g t) ≤ p.delivered t :=
  before_le fun u _ => issued_le_supply p S u

theorem delivered_mono (hp : p.Good) : ∀ x y, x ≤ y → p.delivered x ≤ p.delivered y :=
  fun x y h => before_mono (fun _ _ h => supply_mono p h) (hp.g_mono x y h)

/-! ### Part 3 -/

theorem done_eq_n (h : (run p S t).started = p.n) : ∃ t', done p S t' = p.n := by
  cases hn : p.n with
  | zero => exact ⟨0, Nat.le_antisymm (Nat.le_trans (done_le p S 0) (Nat.le_refl 0)) (Nat.zero_le _)⟩
  | succ m =>
    have hlt : m < (run p S t).started := by omega
    let e := (run p S t).start m + p.d m
    refine ⟨t + e + 1, Nat.le_antisymm ?_ ?_⟩
    · have := done_le p S (t+e+1); have := started_le_n p S (t+e+1); omega
    · have h1 := startsAt_start p S t m hlt
      have h2 : m < (run p S (t+e+1)).started :=
        Nat.lt_of_lt_of_le hlt (started_mono p S (by omega))
      have h3 := startsAt_unique h1 (startsAt_start p S _ m h2)
      refine (lt_done p S _ m).2 ⟨m, Nat.le_refl _, h2, ?_⟩
      rw [← h3]; show e < _; omega

/-- All tasks end if and only if each task starts in some cycle. -/
theorem completes_iff : Completes p S ↔ ∀ k, k < p.n → ∃ t, StartsAt p S k t := by
  constructor
  · intro ⟨t, ht⟩ k hk
    exact ⟨_, startsAt_start p S t k (by have := done_le p S t; omega)⟩
  · intro h
    cases hn : p.n with
    | zero => exact done_eq_n (p := p) (S := S) (t := 0) (by rw [hn]; rfl)
    | succ m =>
      obtain ⟨t, ht⟩ := h m (by omega)
      exact done_eq_n (t := t+1) (by rw [ht.2, hn])

/-- If the storage has room for task `k`, then after `k` starts the next one comes. -/
theorem next_starts (hp : p.Good) {k t₀ : Nat} (hk : k < p.n) (hfit : p.need k ≤ p.rel k + S)
    (h0 : (run p S t₀).started = k) : ∃ t, StartsAt p S k t := by
  apply Classical.byContradiction
  intro hno
  have stay : ∀ x, (run p S (t₀ + x)).started = k := by
    intro x
    induction x with
    | zero => exact h0
    | succ x ih =>
      have h1 := started_le p S (t₀ + x)
      by_cases h : (run p S (t₀ + x + 1)).started = k + 1
      · exact absurd ⟨_, ih, h⟩ hno
      · show (run p S (t₀ + x + 1)).started = k
        omega
  -- from `T` on, the first `k` tasks have ended
  obtain ⟨T, hT0, hT⟩ : ∃ T, t₀ ≤ T ∧ ∀ t, T ≤ t →
      (run p S t).free p t = true ∧ done p S t = k := by
    cases k with
    | zero =>
      refine ⟨t₀, Nat.le_refl _, fun t ht => ?_⟩
      have h1 := stay (t - t₀)
      rw [show t₀ + (t - t₀) = t by omega] at h1
      have h2 := done_le p S t
      exact ⟨(free_iff _ _ _).2 fun i hi => by omega, by omega⟩
    | succ m =>
      let e := (run p S t₀).start m + p.d m
      refine ⟨t₀ + e + 1, by omega, fun t ht => ?_⟩
      have h1 := stay (t - t₀)
      rw [show t₀ + (t - t₀) = t by omega] at h1
      have h2 := done_le p S t
      have h3 := startsAt_unique (startsAt_start p S t₀ m (by omega))
        (startsAt_start p S t m (by omega))
      have h4 : (run p S t).start m + p.d m < t := by rw [← h3]; show e < t; omega
      refine ⟨(free_iff _ _ _).2 fun i hi => ?_, ?_⟩
      · have : i = m := by omega
        subst this; omega
      · have := (lt_done p S t m).2 ⟨m, Nat.le_refl _, by omega, h4⟩
        omega
  -- the loader reaches what task `k` needs
  obtain ⟨u, hu⟩ : ∃ u, p.need k ≤ issued p S u := by
    apply Classical.byContradiction
    intro hlow
    have low : ∀ u, issued p S u < p.need k := fun u =>
      Nat.lt_of_not_le fun h => hlow ⟨u, h⟩
    have grow : ∀ x, p.supply (T + x) ≤ p.supply T + issued p S (T + x) := by
      intro x
      induction x with
      | zero => simp
      | succ x ih =>
        have h1 := low (T + x + 1)
        have h2 := issued_eq p S (T + x + 1)
        have h3 := before_supply p (T + x + 1)
        rw [(hT (T + x + 1) (by omega)).2] at h2
        simp only [before] at h2 h3
        show p.supply (T + x + 1) ≤ p.supply T + issued p S (T + x + 1)
        omega
    obtain ⟨t, ht⟩ := hp.supply_grows (p.supply T + p.need k)
    have h1 := grow t
    have h2 := low (T + t)
    have h3 := supply_mono p (show t ≤ T + t by omega)
    omega
  -- and it is delivered
  obtain ⟨t, ht⟩ := hp.g_grows (u+1)
  have h1 := hp.g_mono t (T + t) (by omega)
  have h2 : issued p S u ≤ before (issued p S) (p.g (T + t)) :=
    before_mono (fun _ _ h => issued_mono hp S h) (show u + 1 ≤ p.g (T + t) by omega)
  have h3 : (run p S (T + t)).started = k := by
    have := stay (T + t - t₀)
    rwa [show t₀ + (T + t - t₀) = T + t by omega] at this
  have h4 := started_succ (S := S) (hp.g_le (T + t))
  rw [ite_eq_left ⟨by omega, (hT _ (by omega)).1, by rw [h3]; omega⟩, h3] at h4
  exact hno ⟨_, h3, h4⟩

/-- **Theorem 4F, part 3.**  All tasks end if and only if the storage has room
    for each task alone. -/
theorem theorem4F_3 (hp : p.Good) :
    Completes p S ↔ ∀ k, k < p.n → p.need k ≤ p.rel k + S := by
  rw [completes_iff]
  constructor
  · intro h k hk
    obtain ⟨t, ht⟩ := h k hk
    have h1 := (startsAt_ready hp ht).2.2
    have h2 := before_issued_le hp S t
    have h3 := theorem4F_1 p S t
    have h4 := hp.rel_mono _ _ (done_le p S t)
    rw [ht.1] at h4; omega
  · intro h k
    induction k with
    | zero => intro hk; exact next_starts hp hk (h 0 hk) (t₀ := 0) rfl
    | succ k ih =>
      intro hk
      obtain ⟨t, ht⟩ := ih (by omega)
      exact next_starts hp hk (h _ hk) ht.2

/-! ### Part 4 -/

theorem compare (hp : p.Good) {S S' : Nat} (hS : S ≤ S') : ∀ t,
    (run p S t).started ≤ (run p S' t).started ∧
    (∀ u, u < t → issued p S u ≤ issued p S' u) ∧
    ∀ i, i < (run p S t).started → (run p S' t).start i ≤ (run p S t).start i := by
  intro t
  induction t with
  | zero => exact ⟨Nat.le_refl _, fun u h => by omega, fun i _ => Nat.le_refl _⟩
  | succ t ih =>
    obtain ⟨h1, h2, h3⟩ := ih
    have hdone : done p S t ≤ done p S' t := by
      apply Nat.le_of_not_lt; intro h
      obtain ⟨i, i1, i2, i3⟩ := (lt_done _ _ _ _).1 h
      have := h3 i i2
      have := (lt_done p S' t (done p S' t)).2 ⟨i, i1, by omega, by omega⟩
      omega
    have hq : ∀ u, u < t + 1 → issued p S u ≤ issued p S' u := by
      intro u hu
      by_cases hut : u = t
      · subst hut
        have e1 : before (issued p S) u ≤ before (issued p S') u := by
          cases u with
          | zero => exact Nat.le_refl _
          | succ u => exact h2 u (by omega)
        have e2 := hp.rel_mono _ _ hdone
        rw [issued_eq p S u, issued_eq p S' u]; omega
      · exact h2 u (by omega)
    have a1 := started_le p S t
    have a2 := started_le p S' t
    have hstart : (run p S (t+1)).started = (run p S t).started + 1 →
        (run p S t).started < (run p S' (t+1)).started := by
      intro hs
      by_cases hlt : (run p S t).started < (run p S' t).started
      · omega
      · have heq : (run p S' t).started = (run p S t).started := by omega
        obtain ⟨b1, b2, b3⟩ := startsAt_ready hp ⟨rfl, hs⟩
        have b4 := started_succ (S := S') (hp.g_le t)
        have b5 : before (issued p S) (p.g t) ≤ before (issued p S') (p.g t) :=
          before_le fun u hu => hq u (by have := hp.g_le t; omega)
        have b6 : (run p S' t).free p t = true := (free_iff _ _ _).2 fun i hi => by
          have := (free_iff _ _ _).1 b2 i (by omega)
          have := h3 i (by omega)
          omega
        have b7 : p.need (run p S' t).started ≤ before (issued p S') (p.g t) := by
          rw [heq]; omega
        rw [ite_eq_left ⟨by omega, b6, b7⟩] at b4
        omega
    refine ⟨?_, hq, fun i hi => ?_⟩
    · by_cases hs : (run p S (t+1)).started = (run p S t).started + 1
      · have := hstart hs; omega
      · omega
    · by_cases hi' : i < (run p S t).started
      · rw [(start_succ p S t).1 i hi', (start_succ p S' t).1 i (by omega)]
        exact h3 i hi'
      · have hs : (run p S (t+1)).started = (run p S t).started + 1 := by omega
        have hii : i = (run p S t).started := by omega
        subst hii
        rw [(start_succ p S t).2 hs]
        have := start_lt p S' (t+1) _ (hstart hs)
        omega

/-- **Theorem 4F, part 4.**  With a larger storage every task that starts still
    starts, and no later. -/
theorem theorem4F_4 (hp : p.Good) {S S' k t : Nat} (hS : S ≤ S') (h : StartsAt p S k t) :
    ∃ t', t' ≤ t ∧ StartsAt p S' k t' := by
  obtain ⟨h1, _, h3⟩ := compare hp hS (t+1)
  have hk : k < (run p S (t+1)).started := by rw [h.2]; omega
  have h4 := startsAt_unique h (startsAt_start p S (t+1) k hk)
  refine ⟨_, ?_, startsAt_start p S' (t+1) k (by omega)⟩
  exact Nat.le_trans (h3 k hk) (Nat.le_of_eq h4.symm)

theorem greedy_mono (p : Plant) (A : Nat → Nat) {i k : Nat}
    (h : i ≤ k) : greedy p.d A i ≤ greedy p.d A k := by
  induction k with
  | zero => have : i = 0 := by omega
            subst this; exact Nat.le_refl _
  | succ k ih =>
    by_cases hi : i = k + 1
    · subst hi; exact Nat.le_refl _
    · have := ih (by omega)
      simp only [greedy]; omega

/-- **Theorem 4F, part 4, without a limit.**  No task starts before the greedy
    schedule of a loader that never stops. -/
theorem theorem4F_4_open (hp : p.Good) {A : Nat → Nat}
    (hA : FirstReady p.delivered p.need A p.n) :
    ∀ {k t : Nat}, StartsAt p S k t → greedy p.d A k ≤ t := by
  intro k
  induction k with
  | zero =>
    intro t h
    obtain ⟨h1, _, h3⟩ := startsAt_ready hp h
    exact (hA 0 h1).2 t (Nat.le_trans h3 (before_issued_le_delivered p S t))
  | succ k ih =>
    intro t h
    obtain ⟨h1, h2, h3⟩ := startsAt_ready hp h
    have e1 := (hA _ h1).2 t (Nat.le_trans h3 (before_issued_le_delivered p S t))
    have e2 := (free_iff _ _ _).1 h2 k h.1.symm
    have e3 := ih (startsAt_start p S t k (by have := h.1; omega))
    simp only [greedy]; omega

/-! ### Part 2 -/

/-- The first ready cycles of theorem 4F exist. -/
theorem Plant.Good.ready_exists (hp : p.Good) :
    ∃ A, FirstReady p.delivered p.need A p.n := firstReady_exists fun k _ => by
  obtain ⟨u, hu⟩ := hp.supply_grows (p.need k)
  obtain ⟨t, ht⟩ := hp.g_grows (u+1)
  exact ⟨t, Nat.le_trans hu (before_mono (fun _ _ h => supply_mono p h) ht)⟩

/-- As long as nothing was held back, the machine follows the greedy schedule. -/
theorem follows (hp : p.Good) {A : Nat → Nat} (hA : FirstReady p.delivered p.need A p.n) :
    ∀ t, (∀ u, u < t → done p S u < p.n → issued p S u = p.supply u) →
      (∀ i, i < (run p S t).started → (run p S t).start i = greedy p.d A i) ∧
      ((run p S t).started < p.n → t ≤ greedy p.d A (run p S t).started) := by
  intro t
  induction t with
  | zero => intro _; exact ⟨fun i h => absurd h (Nat.not_lt_zero _), fun _ => Nat.zero_le _⟩
  | succ t ih =>
    intro hq
    obtain ⟨h1, h2⟩ := ih fun u hu => hq u (by omega)
    have hbase := started_le p S t
    by_cases hs : (run p S (t+1)).started = (run p S t).started + 1
    · -- task `k` starts in cycle `t`
      have hst : StartsAt p S (run p S t).started t := ⟨rfl, hs⟩
      have hk := (startsAt_ready hp hst).1
      have e1 := theorem4F_4_open hp hA hst
      have e2 := h2 hk
      refine ⟨fun i hi => ?_, fun hn => ?_⟩
      · by_cases hi' : i < (run p S t).started
        · rw [(start_succ p S t).1 i hi']; exact h1 i hi'
        · have : i = (run p S t).started := by omega
          subst this
          rw [(start_succ p S t).2 hs]; omega
      · rw [hs]
        have := hp.d_pos _ hk
        simp only [greedy]; omega
    · have hs' : (run p S (t+1)).started = (run p S t).started := by omega
      refine ⟨fun i hi => ?_, fun hn => ?_⟩
      · rw [(start_succ p S t).1 i (by omega)]; exact h1 i (by omega)
      · rw [hs'] at hn ⊢
        have e1 := h2 hn
        -- in the greedy cycle the task would have started
        by_cases ht : t = greedy p.d A (run p S t).started
        · exfalso
          have hv := greedy_validE (d := p.d) (delivered_mono hp) hA _ hn
          rw [← ht] at hv
          have e2 := started_succ (S := S) (hp.g_le t)
          have e3 : before (issued p S) (p.g t) = before p.supply (p.g t) := by
            have hle := hp.g_le t
            cases hm : p.g t with
            | zero => rfl
            | succ m =>
              exact hq m (by omega) (by
                have := done_mono p S (show m ≤ t by omega); have := done_le p S t; omega)
          have e4 : (run p S t).free p t = true := (free_iff _ _ _).2 fun i hi => by
            rw [h1 i (by omega)]; exact hv.2 i hi
          have e5 : p.need (run p S t).started ≤ before (issued p S) (p.g t) := by
            rw [e3]; exact hv.1
          rw [ite_eq_left ⟨hn, e4, e5⟩] at e2
          omega
        · omega

/-- When nothing was held back, tasks end as in the greedy schedule. -/
theorem done_eq (hp : p.Good) {A : Nat → Nat} (hA : FirstReady p.delivered p.need A p.n) {t : Nat}
    (hq : ∀ u, u < t → done p S u < p.n → issued p S u = p.supply u) :
    done p S t = ended (fun i => greedy p.d A i + p.d i) t p.n := by
  obtain ⟨h1, h2⟩ := follows hp hA t hq
  have hn := started_le_n p S t
  apply Nat.le_antisymm
  · apply Nat.le_of_not_lt; intro h
    obtain ⟨i, i1, i2, i3⟩ := (lt_done _ _ _ _).1 h
    rw [h1 i i2] at i3
    have := (lt_ended (fun i => greedy p.d A i + p.d i) t _ p.n).2 ⟨i, i1, by omega, i3⟩
    omega
  · apply Nat.le_of_not_lt; intro h
    obtain ⟨i, i1, i2, i3⟩ := (lt_ended _ _ _ _).1 h
    by_cases hi : i < (run p S t).started
    · have := (lt_done p S t (done p S t)).2 ⟨i, i1, hi, by rw [h1 i hi]; exact i3⟩
      omega
    · have e1 := h2 (by omega)
      have e2 := greedy_mono p A (show (run p S t).started ≤ i by omega)
      omega

theorem not_stops_iff (p : Plant) (S t : Nat) (h : before (issued p S) t = before p.supply t) :
    (¬ Stops p S t ↔ p.supply t ≤ S + p.rel (done p S t)) ∧
    (¬ Stops p S t → issued p S t = p.supply t) := by
  have h1 := issued_eq p S t
  have h2 := before_supply p t
  unfold Stops
  constructor
  · omega
  · intro h3; omega

theorem before_eq (h : ∀ u, u < t → done p S u < p.n → issued p S u = p.supply u)
    (hd : done p S t < p.n) : before (issued p S) t = before p.supply t := by
  cases t with
  | zero => rfl
  | succ t => exact h t (by omega) (by have := done_succ p S t; omega)

/-- If the loader never stops, it issues the whole supply. -/
theorem issued_of_neverStops (h : NeverStops p S) :
    ∀ t u, u < t → done p S u < p.n → issued p S u = p.supply u := by
  intro t
  induction t with
  | zero => intro u hu; omega
  | succ t ih =>
    intro u hu hd
    by_cases hut : u = t
    · subst hut
      exact (not_stops_iff p S u (before_eq ih hd)).2 (h u hd)
    · exact ih u (by omega) hd

/-- **Theorem 4F, part 2.**  The loader never stops up to the end of the last
    task if and only if the condition of theorem 4E holds for the full supply. -/
theorem theorem4F_2 (hp : p.Good) {A : Nat → Nat} (hA : FirstReady p.delivered p.need A p.n) :
    NeverStops p S ↔ ConditionE p.supply p.rel p.d A p.n S := by
  have hmono : ∀ x y, x ≤ y → p.supply x ≤ p.supply y := fun _ _ h => supply_mono p h
  constructor
  · intro h
    refine necessaryE hmono hp.rel_mono hA (greedy_validE (d := p.d) (delivered_mono hp) hA) ?_
    intro k hk t ht
    have hq := issued_of_neverStops h
    have e1 := done_eq hp hA (hq t)
    have e2 : done p S t < p.n := by
      apply Nat.lt_of_le_of_lt _ hk
      rw [e1]
      apply Nat.le_of_not_lt; intro hlt
      obtain ⟨i, i1, i2, i3⟩ := (lt_ended _ _ _ _).1 hlt
      have := endsE_mono (greedy_validE (d := p.d) (delivered_mono hp) hA) i1 i2
      omega
    rw [← e1]
    exact (not_stops_iff p S t (before_eq (hq t) e2)).1.1 (h t e2)
  · intro hc
    have hf := sufficientE hmono hp.rel_mono hc
    have key : ∀ t, (∀ u, u < t → done p S u < p.n → issued p S u = p.supply u) →
        done p S t < p.n → ¬ Stops p S t := by
      intro t hq hd
      have e1 := done_eq hp hA hq
      refine (not_stops_iff p S t (before_eq hq hd)).1.2 ?_
      rw [e1] at hd ⊢
      refine hf _ hd t (Nat.le_of_not_lt fun hlt => ?_)
      have := (lt_ended (fun i => greedy p.d A i + p.d i) t _ p.n).2 ⟨_, Nat.le_refl _, hd, hlt⟩
      omega
    have all : ∀ t u, u < t → done p S u < p.n → issued p S u = p.supply u := by
      intro t
      induction t with
      | zero => intro u hu; omega
      | succ t ih =>
        intro u hu hd
        by_cases hut : u = t
        · subst hut
          exact (not_stops_iff p S u (before_eq ih hd)).2 (key u ih hd)
        · exact ih u (by omega) hd
    exact fun t => key t (all t)

/-- **Theorem 4F, part 2, the ends.**  If the loader never stops, every task
    starts exactly when the greedy schedule of the full supply starts it. -/
theorem theorem4F_2_starts (hp : p.Good) {A : Nat → Nat}
    (hA : FirstReady p.delivered p.need A p.n) (h : NeverStops p S) {k : Nat} (hk : k < p.n) :
    StartsAt p S k (greedy p.d A k) := by
  obtain ⟨h1, h2⟩ := follows hp hA (greedy p.d A k + 1) (issued_of_neverStops h _)
  have hlt : k < (run p S (greedy p.d A k + 1)).started := by
    apply Nat.lt_of_not_le; intro hle
    have e1 := h2 (by omega)
    have e2 := greedy_mono p A hle
    omega
  rw [← h1 k hlt]; exact startsAt_start p S _ k hlt

/-- The loader never stops exactly when all tasks end and it does not stop in any
    cycle up to the last end `t + d m`. -/
theorem neverStops_iff_last (hp : p.Good) {m : Nat} (hm : p.n = m + 1) :
    NeverStops p S ↔ ∃ t, StartsAt p S m t ∧ ∀ u, u ≤ t + p.d m → ¬ Stops p S u := by
  have last : ∀ {t}, StartsAt p S m t → ∀ u, (done p S u < p.n ↔ u ≤ t + p.d m) := by
    intro t ht u
    constructor
    · intro hd
      apply Nat.le_of_not_lt; intro hlt
      have h1 : m < (run p S u).started := by
        have := started_mono p S (show t + 1 ≤ u by omega); have := ht.2; omega
      have h2 := startsAt_unique ht (startsAt_start p S u m h1)
      have := (lt_done p S u m).2 ⟨m, Nat.le_refl _, h1, by omega⟩
      omega
    · intro hu
      apply Nat.lt_of_not_le; intro hle
      obtain ⟨i, i1, i2, i3⟩ := (lt_done p S u m).1 (by omega)
      have := started_le_n p S u
      have him : i = m := by omega
      subst him
      have := startsAt_unique ht (startsAt_start p S u i i2)
      omega
  constructor
  · intro h
    obtain ⟨A, hA⟩ := hp.ready_exists
    have hs := theorem4F_2_starts hp hA h (show m < p.n by omega)
    exact ⟨_, hs, fun u hu => h u ((last hs u).2 hu)⟩
  · intro ⟨t, ht, h⟩ u hd
    exact h u ((last ht u).1 hd)

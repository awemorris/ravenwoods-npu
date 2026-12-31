import Mathlib
import RavenwoodsNpu.Lateness

/-!
  Theorem 9: the sizing rule.  Weights, storage and lines are real numbers of
  bytes; the machine is the one of theorem 4F, counted in lines.  Time is counted
  in cycles, so `B` is bytes per cycle, and `lam` and the ends are cycles.
-/

open Finset

namespace Sizing

/-- The steps of one frame and the FIFO. -/
structure Frame where
  /-- the number of steps -/
  n : ℕ
  /-- the cycles of each step -/
  d : ℕ → ℕ
  /-- the bytes that each step takes from the FIFO -/
  w : ℕ → ℝ
  /-- the size of the FIFO -/
  S : ℝ
  /-- the size of a line -/
  line : ℝ
  /-- the level: the bytes that must be present before a step that takes weights -/
  H : ℝ
  /-- a bound of the bytes of a step -/
  wmax : ℝ

variable (F : Frame)

/-- The bytes that the first `k` steps take. -/
noncomputable def Frame.used (k : ℕ) : ℝ := ∑ i ∈ range k, F.w i

/-- What must have been delivered before step `k`: the level, but not more than
    the rest of the frame; nothing for a step without weights. -/
noncomputable def Frame.need (k : ℕ) : ℝ :=
  if F.w k = 0 then 0 else min (F.used k + F.H) (F.used F.n)

/-- The machine: the loader requests whole lines, `r t` in cycle t if there is
    room, and never more than the lines that fit.  Everything is counted in lines. -/
noncomputable def Frame.plant (r g : ℕ → ℕ) : Plant where
  n := F.n
  d := F.d
  need := fun k => ⌈F.need k / F.line⌉₊
  rel := fun k => ⌊(F.used k + F.S) / F.line⌋₊
  r := r
  g := g

/-- The assumptions about the frame.  `S ≥ H + line` is the one that the sizing document
    states for the whole section. -/
structure Frame.Ok : Prop where
  d_pos : ∀ k, k < F.n → 1 ≤ F.d k
  w_nonneg : ∀ k, 0 ≤ F.w k
  w_le : ∀ k, F.w k ≤ F.wmax
  line_pos : 0 < F.line
  level : F.wmax ≤ F.H
  room : F.H + F.line ≤ F.S

/-- The promise of the memory: in any window of `m` cycles in which requests always
    wait (a line fits after the loader has requested), at least `B (m - lam)`
    bytes are requested, in whole lines, and what was requested in a cycle can be
    used `D` cycles later at the latest, and never before it is requested. -/
structure Promise (r g : ℕ → ℕ) (B lam : ℝ) (D : ℕ) : Prop where
  B_pos : 0 < B
  lam_nonneg : 0 ≤ lam
  use : ∀ t, g t ≤ t + 1 ∧ t + 1 ≤ g t + D
  window : ∀ s m, (∀ u, s ≤ u → u < s + m →
      (issued (F.plant r g) 0 u + 1 : ℝ) * F.line ≤ F.used (done (F.plant r g) 0 u) + F.S) →
    B * (m - lam) ≤ ((before (issued (F.plant r g) 0) (s + m) : ℝ)
      - before (issued (F.plant r g) 0) s) * F.line

/-- The cycles and the bytes of the run of the steps `i, ..., j-1`. -/
def Frame.cycles (i j : ℕ) : ℕ := ∑ x ∈ Ico i j, F.d x
noncomputable def Frame.bytes (i j : ℕ) : ℝ := ∑ x ∈ Ico i j, F.w x

/-- The usable FIFO. -/
noncomputable def Frame.S0 (B lam : ℝ) (D : ℕ) : ℝ :=
  F.S - F.line - F.H - F.wmax - B * (lam + D)

/-- The excess of a run, in cycles. -/
noncomputable def Frame.excess (B lam : ℝ) (D : ℕ) (I : ℕ × ℕ) : ℝ :=
  F.cycles I.1 I.2 + 1 - (F.bytes I.1 I.2 + F.S0 B lam D) / B

/-- `l` is a list of disjoint, not empty runs of the first `m` steps, in order. -/
def Runs (m : ℕ) (l : List (ℕ × ℕ)) : Prop :=
  (∀ I ∈ l, I.1 < I.2 ∧ I.2 ≤ m) ∧ l.Pairwise (fun I J => I.2 ≤ J.1)

/-- All steps end, the last one no later than `T`. -/
def EndsBy (r g : ℕ → ℕ) (T : ℝ) : Prop :=
  ∀ k, k < F.n → ∃ t, StartsAt (F.plant r g) 0 k t ∧ ((t + F.d k : ℕ) : ℝ) ≤ T

variable {F} {r g : ℕ → ℕ} {B lam : ℝ} {D : ℕ}

/-! ### The amounts of the frame -/

theorem Frame.used_succ (F : Frame) (k : ℕ) : F.used (k+1) = F.used k + F.w k :=
  sum_range_succ _ _

theorem Frame.used_mono (hF : F.Ok) {i j : ℕ} (h : i ≤ j) : F.used i ≤ F.used j :=
  sum_le_sum_of_subset_of_nonneg (range_mono h) (fun x _ _ => hF.w_nonneg x)

theorem Frame.used_nonneg (hF : F.Ok) (k : ℕ) : 0 ≤ F.used k :=
  sum_nonneg fun x _ => hF.w_nonneg x

theorem Frame.wmax_nonneg (hF : F.Ok) : 0 ≤ F.wmax := (hF.w_nonneg 0).trans (hF.w_le 0)

theorem Frame.H_nonneg (hF : F.Ok) : 0 ≤ F.H := (F.wmax_nonneg hF).trans hF.level

theorem Frame.S_nonneg (hF : F.Ok) : 0 ≤ F.S := by
  have := F.H_nonneg hF; have := hF.line_pos; have := hF.room; linarith

theorem Frame.need_nonneg (hF : F.Ok) (k : ℕ) : 0 ≤ F.need k := by
  unfold Frame.need
  split
  · exact le_refl 0
  · exact le_min (add_nonneg (F.used_nonneg hF k) (F.H_nonneg hF)) (F.used_nonneg hF _)

theorem Frame.need_le (hF : F.Ok) (k : ℕ) : F.need k ≤ F.used k + F.H := by
  unfold Frame.need
  split
  · exact add_nonneg (F.used_nonneg hF k) (F.H_nonneg hF)
  · exact min_le_left _ _

/-- What a step with weights takes is present when it starts. -/
theorem need_covers (hF : F.Ok) {k : ℕ} (hk : k < F.n) (hw : F.w k ≠ 0) :
    F.used (k+1) ≤ F.need k := by
  unfold Frame.need
  rw [ite_eq_right hw]
  refine le_min ?_ (F.used_mono hF hk)
  rw [F.used_succ]
  have := hF.w_le k; have := hF.level
  linarith

/-- The storage has room for each step alone. -/
theorem Frame.plant_room (hF : F.Ok) (k : ℕ) :
    (F.plant r g).need k ≤ (F.plant r g).rel k + 0 := by
  show ⌈F.need k / F.line⌉₊ ≤ ⌊(F.used k + F.S) / F.line⌋₊ + 0
  have hl := hF.line_pos
  have h0 : 0 ≤ F.need k / F.line := div_nonneg (F.need_nonneg hF k) hl.le
  have h1 : F.need k / F.line + 1 ≤ (F.used k + F.S) / F.line := by
    rw [div_add_one hl.ne']
    apply div_le_div_of_nonneg_right _ hl.le
    have := F.need_le hF k; have := hF.room
    linarith
  calc ⌈F.need k / F.line⌉₊ ≤ ⌊F.need k / F.line⌋₊ + 1 := Nat.ceil_le_floor_add_one _
    _ = ⌊F.need k / F.line + 1⌋₊ := (Nat.floor_add_one h0).symm
    _ ≤ ⌊(F.used k + F.S) / F.line⌋₊ + 0 := Nat.floor_le_floor h1

theorem Frame.plant_rel_mono (hF : F.Ok) {x y : ℕ} (h : x ≤ y) :
    (F.plant r g).rel x ≤ (F.plant r g).rel y := by
  show ⌊(F.used x + F.S) / F.line⌋₊ ≤ ⌊(F.used y + F.S) / F.line⌋₊
  apply Nat.floor_le_floor
  apply div_le_div_of_nonneg_right _ hF.line_pos.le
  have := F.used_mono hF h
  linarith

/-! ### The promise in lines -/

/-- The lines that the memory promises in a window of `m` cycles. -/
noncomputable def Frame.beta (F : Frame) (B lam : ℝ) (m : ℕ) : ℕ :=
  ⌈B * (m - lam) / F.line⌉₊

theorem Frame.beta_mono (hF : F.Ok) (hB : 0 < B) {x y : ℕ} (h : x ≤ y) :
    F.beta B lam x ≤ F.beta B lam y := by
  apply Nat.ceil_le_ceil
  apply div_le_div_of_nonneg_right _ hF.line_pos.le
  have h' : (x : ℝ) ≤ y := by exact_mod_cast h
  exact mul_le_mul_of_nonneg_left (by linarith) hB.le

/-- A window that is longer than `lam + (x - 1) line / B` covers `x` lines. -/
theorem Frame.le_beta (hF : F.Ok) (hB : 0 < B) {x m : ℕ}
    (h : lam + ((x : ℝ) - 1) * F.line / B < m) : x ≤ F.beta B lam m := by
  have hl := hF.line_pos
  have h1 : (x : ℝ) - 1 < B * (m - lam) / F.line := by
    rw [lt_div_iff₀ hl]
    have h2 : ((x : ℝ) - 1) * F.line / B < m - lam := by linarith
    rw [div_lt_iff₀ hB] at h2
    linarith
  cases x with
  | zero => exact Nat.zero_le _
  | succ x =>
    push_cast at h1
    exact Nat.lt_ceil.mpr (by linarith)

theorem Frame.beta_covers (hF : F.Ok) (hB : 0 < B) (lam : ℝ) (x : ℕ) :
    ∃ m, x ≤ F.beta B lam m := by
  obtain ⟨m, hm⟩ := exists_nat_gt (lam + ((x : ℝ) - 1) * F.line / B)
  exact ⟨m, F.le_beta hF hB hm⟩

/-- The least number of cycles in which the promise covers `x` lines. -/
noncomputable def Frame.inv (hF : F.Ok) (hB : 0 < B) (lam : ℝ) (x : ℕ) : ℕ :=
  Nat.find (F.beta_covers hF hB lam x)

theorem Frame.beta_inv (hF : F.Ok) (hB : 0 < B) (x : ℕ) :
    x ≤ F.beta B lam (F.inv hF hB lam x) :=
  Nat.find_spec (F.beta_covers hF hB lam x)

theorem Frame.inv_le (hF : F.Ok) (hB : 0 < B) (hlam : 0 ≤ lam) {x : ℕ} {y : ℝ} (hx : 1 ≤ x)
    (hy : ((x : ℝ) - 1) * F.line < y) : (F.inv hF hB lam x : ℝ) ≤ lam + y / B + 1 := by
  have hx' : (1 : ℝ) ≤ x := by exact_mod_cast hx
  set a := lam + ((x : ℝ) - 1) * F.line / B with ha
  have ha0 : 0 ≤ a :=
    add_nonneg hlam (div_nonneg (mul_nonneg (by linarith) hF.line_pos.le) hB.le)
  have h1 : F.inv hF hB lam x ≤ ⌊a⌋₊ + 1 :=
    Nat.find_le (F.le_beta hF hB (by push_cast; exact Nat.lt_floor_add_one a))
  have h2 : (F.inv hF hB lam x : ℝ) ≤ (⌊a⌋₊ : ℝ) + 1 := by exact_mod_cast h1
  have h3 := Nat.floor_le ha0
  have h4 : ((x : ℝ) - 1) * F.line / B ≤ y / B := div_le_div_of_nonneg_right hy.le hB.le
  linarith

/-- The machine of the frame keeps the promise, counted in lines. -/
theorem Frame.plant_keeps (hF : F.Ok) (h : Promise F r g B lam D) :
    Keeps (F.plant r g) 0 (F.beta B lam) := by
  intro s m hroom
  have hl := hF.line_pos
  have hrel : ∀ x y, x ≤ y → (F.plant r g).rel x ≤ (F.plant r g).rel y :=
    fun x y hxy => F.plant_rel_mono hF hxy
  have hw := h.window s m fun u h1 h2 => by
    have h3 : issued (F.plant r g) 0 u + 1
        ≤ ⌊(F.used (done (F.plant r g) 0 u) + F.S) / F.line⌋₊ := hroom u h1 h2
    have h4 := (Nat.le_floor_iff (div_nonneg
      (add_nonneg (F.used_nonneg hF _) (F.S_nonneg hF)) hl.le)).mp h3
    rw [le_div_iff₀ hl] at h4
    exact_mod_cast h4
  have hmono : before (issued (F.plant r g) 0) s ≤ before (issued (F.plant r g) 0) (s + m) := by
    have step : ∀ t, before (issued (F.plant r g) 0) t ≤ before (issued (F.plant r g) 0) (t+1) := by
      intro t
      cases t with
      | zero => exact Nat.zero_le _
      | succ t =>
        show issued (F.plant r g) 0 t ≤ issued (F.plant r g) 0 (t+1)
        have h1 := theorem4F_1 (F.plant r g) 0 t
        have h2 := hrel _ _ (done_succ (F.plant r g) 0 t)
        rw [issued_eq (F.plant r g) 0 (t+1)]
        simp only [before]; omega
    exact monotone_nat_of_le_succ step (Nat.le_add_right s m)
  have h5 : F.beta B lam m ≤ before (issued (F.plant r g) 0) (s + m)
      - before (issued (F.plant r g) 0) s := by
    apply Nat.ceil_le.mpr
    rw [div_le_iff₀ hl, Nat.cast_sub hmono]
    exact hw
  omega

/-! ### The least limits of the ends -/

/-- The least numbers of theorem 7, for a machine with capacity 0. -/
def limit (p : Plant) (D : ℕ) (inv : ℕ → ℕ) (k : ℕ) : ℕ :=
  p.d k + max (if _h : 0 < k then limit p D inv (k-1) else 0)
    (max (if 0 < p.need k then D + inv (p.need k) else 0)
      ((range k).attach.sup fun i =>
        if p.rel i.1 + 0 < p.need k
        then limit p D inv i.1 + D + inv (p.need k - (p.rel i.1 + 0)) else 0))
termination_by k
decreasing_by
  · omega
  · exact mem_range.mp i.2

theorem limit_eq (p : Plant) (D : ℕ) (inv : ℕ → ℕ) (k : ℕ) :
    limit p D inv k =
      p.d k + max (if 0 < k then limit p D inv (k-1) else 0)
        (max (if 0 < p.need k then D + inv (p.need k) else 0)
          ((range k).sup fun i =>
            if p.rel i + 0 < p.need k
            then limit p D inv i + D + inv (p.need k - (p.rel i + 0)) else 0)) := by
  rw [limit, sup_attach (range k) (fun i => if p.rel i + 0 < p.need k
    then limit p D inv i + D + inv (p.need k - (p.rel i + 0)) else 0)]
  simp only [dite_eq_ite]

theorem limit_limits (p : Plant) (D : ℕ) (inv : ℕ → ℕ) : Limits p 0 D inv (limit p D inv) where
  alone k _ := by rw [limit_eq]; omega
  after k _ := by
    rw [limit_eq p D inv (k+1), ite_eq_left (Nat.succ_pos k), Nat.add_sub_cancel]
    omega
  first k _ h := by rw [limit_eq p D inv k, ite_eq_left h]; omega
  stop i k hik _ h := by
    have h1 := le_sup (f := fun i => if p.rel i + 0 < p.need k
      then limit p D inv i + D + inv (p.need k - (p.rel i + 0)) else 0) (mem_range.mpr hik)
    rw [ite_eq_left h] at h1
    rw [limit_eq p D inv k]
    omega

/-! ### The runs -/

theorem Runs.nil (m : ℕ) : Runs m [] := ⟨by simp, List.Pairwise.nil⟩

theorem Runs.weaken {m m' : ℕ} {l : List (ℕ × ℕ)} (h : Runs m l) (hm : m ≤ m') : Runs m' l :=
  ⟨fun I hI => ⟨(h.1 I hI).1, (h.1 I hI).2.trans hm⟩, h.2⟩

theorem Runs.snoc {j m : ℕ} {l : List (ℕ × ℕ)} (h : Runs j l) (hjm : j < m) :
    Runs m (l ++ [(j, m)]) := by
  refine ⟨fun I hI => ?_, ?_⟩
  · rcases List.mem_append.mp hI with hI | hI
    · exact ⟨(h.1 I hI).1, (h.1 I hI).2.trans hjm.le⟩
    · rw [List.mem_singleton.mp hI]; exact ⟨hjm, le_refl _⟩
  · refine List.pairwise_append.mpr ⟨h.2, List.pairwise_singleton _ _, fun I hI J hJ => ?_⟩
    rw [List.mem_singleton.mp hJ]; exact (h.1 I hI).2

/-- The invariant of the proof for the end `x` of step `k`. -/
def Frame.Bounded (F : Frame) (B lam : ℝ) (D k : ℕ) (x : ℝ) : Prop :=
  ∃ j ≤ k, ∃ l, Runs j l ∧
    x ≤ (F.used j + F.H) / B + (lam + D + 1) + (l.map (F.excess B lam D)).sum
      + F.cycles j (k+1)

/-- Close the last run of the invariant. -/
theorem Frame.Bounded.close (hB : 0 < B) {k : ℕ} {x : ℝ} (h : F.Bounded B lam D k x) :
    ∃ l, l ≠ [] ∧ Runs (k+1) l ∧
      x ≤ (F.used (k+1) + F.S - F.line - F.wmax) / B + (l.map (F.excess B lam D)).sum := by
  obtain ⟨j, hj, l, hl, hx⟩ := h
  refine ⟨l ++ [(j, k+1)], by simp, hl.snoc (by omega), le_trans hx (le_of_eq ?_)⟩
  have hb : F.bytes j (k+1) = F.used (k+1) - F.used j :=
    sum_Ico_eq_sub _ (by omega)
  simp only [List.map_append, List.map_cons, List.map_nil, List.sum_append, List.sum_cons,
    List.sum_nil, add_zero, Frame.excess, Frame.S0, hb]
  field_simp
  ring

/-- The invariant holds for the least limits. -/
theorem Frame.limit_bounded (hF : F.Ok) (h : Promise F r g B lam D) (k : ℕ) :
    F.Bounded B lam D k (limit (F.plant r g) D (F.inv hF h.B_pos lam) k) := by
  have hB := h.B_pos
  have hl := hF.line_pos
  have hlam := h.lam_nonneg
  have hD : (0 : ℝ) ≤ D := Nat.cast_nonneg D
  induction k using Nat.strongRecOn with
  | _ k ih =>
  set p := F.plant r g with hp
  set inv := F.inv hF hB lam with hinv
  have hcyc : F.cycles k (k+1) = F.d k := by
    unfold Frame.cycles
    rw [sum_Ico_succ_top (le_refl k), Ico_self, sum_empty, zero_add]
  have hpd : p.d k = F.d k := rfl
  -- the step alone
  have alone : limit p D inv k = F.d k → F.Bounded B lam D k (limit p D inv k) := by
    intro e
    refine ⟨k, le_refl k, [], Runs.nil k, ?_⟩
    have h1 : 0 ≤ (F.used k + F.H) / B :=
      div_nonneg (add_nonneg (F.used_nonneg hF k) (F.H_nonneg hF)) hB.le
    rw [e, hcyc]
    simp only [List.map_nil, List.sum_nil, add_zero]
    linarith
  have hmax := limit_eq p D inv k
  rw [hpd] at hmax
  set a := (if 0 < k then limit p D inv (k-1) else 0) with ha
  set b := (if 0 < p.need k then D + inv (p.need k) else 0) with hb
  set f : ℕ → ℕ := fun i => if p.rel i + 0 < p.need k
    then limit p D inv i + D + inv (p.need k - (p.rel i + 0)) else 0 with hf
  rcases max_choice a (max b ((range k).sup f)) with h1 | h1
  · -- the step before
    rw [h1] at hmax
    by_cases hk : 0 < k
    · rw [ha, ite_eq_left hk] at hmax
      obtain ⟨j, hj, l, hr, hx⟩ := ih (k-1) (by omega)
      rw [show k - 1 + 1 = k by omega] at hx
      refine ⟨j, by omega, l, hr, ?_⟩
      have hc : F.cycles j (k+1) = F.cycles j k + F.d k := by
        unfold Frame.cycles
        exact sum_Ico_succ_top (by omega) _
      rw [hmax, hc]
      push_cast
      linarith
    · apply alone
      rw [ha, ite_eq_right hk] at hmax
      omega
  · rw [h1] at hmax
    rcases max_choice b ((range k).sup f) with h2 | h2
    · -- what the step needs
      rw [h2] at hmax
      by_cases hn : 0 < p.need k
      · rw [hb, ite_eq_left hn] at hmax
        refine ⟨k, le_refl k, [], Runs.nil k, ?_⟩
        have hν : p.need k = ⌈F.need k / F.line⌉₊ := rfl
        have hx : ((p.need k : ℝ) - 1) * F.line < F.need k := by
          have h3 := Nat.ceil_lt_add_one (div_nonneg (F.need_nonneg hF k) hl.le)
          rw [← hν] at h3
          have h4 : (p.need k : ℝ) - 1 < F.need k / F.line := by linarith
          exact (lt_div_iff₀ hl).mp h4
        have h5 : (inv (p.need k) : ℝ) ≤ lam + F.need k / B + 1 :=
          F.inv_le hF hB hlam hn hx
        have h6 : F.need k / B ≤ (F.used k + F.H) / B :=
          div_le_div_of_nonneg_right (F.need_le hF k) hB.le
        rw [hmax, hcyc]
        simp only [List.map_nil, List.sum_nil, add_zero]
        push_cast
        linarith
      · apply alone
        rw [hb, ite_eq_right hn] at hmax
        omega
    · -- the loader had stopped
      rw [h2] at hmax
      rcases (range k).eq_empty_or_nonempty with he | hne
      · apply alone
        rw [he, sup_empty] at hmax
        simpa using hmax
      obtain ⟨i, hi, hs⟩ := exists_mem_eq_sup (range k) hne f
      rw [hs] at hmax
      have hik : i < k := mem_range.mp hi
      by_cases hc : p.rel i + 0 < p.need k
      swap
      · apply alone
        simp only [hf, ite_eq_right hc] at hmax
        omega
      simp only [hf, ite_eq_left hc] at hmax
      obtain ⟨l, _, hr, hx⟩ := (ih i hik).close hB
      refine ⟨k, le_refl k, l, hr.weaken (by omega), ?_⟩
      have hν : p.need k = ⌈F.need k / F.line⌉₊ := rfl
      have hρ : p.rel i = ⌊(F.used i + F.S) / F.line⌋₊ := rfl
      set z := p.need k - (p.rel i + 0) with hz
      have hz1 : 1 ≤ z := by omega
      have hzc : (z : ℝ) = (p.need k : ℝ) - p.rel i := by
        rw [hz, Nat.add_zero, Nat.cast_sub (by omega)]
      have hy : ((z : ℝ) - 1) * F.line < F.need k - F.used i - F.S + F.line := by
        have h3 := Nat.ceil_lt_add_one (div_nonneg (F.need_nonneg hF k) hl.le)
        rw [← hν] at h3
        have h4 := Nat.lt_floor_add_one ((F.used i + F.S) / F.line)
        rw [← hρ] at h4
        have h5 : (z : ℝ) - 1 < F.need k / F.line - (F.used i + F.S) / F.line + 1 := by
          rw [hzc]; linarith
        have h6 := mul_lt_mul_of_pos_right h5 hl
        have h7 : (F.need k / F.line - (F.used i + F.S) / F.line + 1) * F.line
            = F.need k - F.used i - F.S + F.line := by
          field_simp
          ring
        linarith
      have h8 : (inv z : ℝ) ≤ lam + (F.need k - F.used i - F.S + F.line) / B + 1 :=
        F.inv_le hF hB hlam hz1 hy
      have h9 : (F.need k - F.used i - F.S + F.line) / B
          + (F.used (i+1) + F.S - F.line - F.wmax) / B ≤ (F.used k + F.H) / B := by
        rw [← add_div]
        apply div_le_div_of_nonneg_right _ hB.le
        rw [F.used_succ]
        have := F.need_le hF k
        have := hF.w_le i
        linarith
      rw [hmax, hcyc]
      push_cast
      linarith

private theorem sum_map_nonpos {α : Type*} {f : α → ℝ} {l : List α} (h : ∀ x ∈ l, f x ≤ 0) :
    (l.map f).sum ≤ 0 := by
  induction l with
  | nil => simp
  | cons a l ih =>
    rw [List.map_cons, List.sum_cons]
    have h1 := h a List.mem_cons_self
    have h2 := ih fun x hx => h x (List.mem_cons_of_mem _ hx)
    linarith

/-- Theorem 7 for the machine of the frame, with the least limits. -/
theorem Frame.ends_by_limit (hF : F.Ok) (h : Promise F r g B lam D) {k : ℕ} (hk : k < F.n) :
    ∃ t, StartsAt (F.plant r g) 0 k t ∧
      t + F.d k ≤ limit (F.plant r g) D (F.inv hF h.B_pos lam) k :=
  theorem7 (p := F.plant r g) (S := 0) (D := D) (β := F.beta B lam) (inv := F.inv hF h.B_pos lam)
    (u := limit (F.plant r g) D (F.inv hF h.B_pos lam)) hF.d_pos
    (fun _ _ hxy => F.plant_rel_mono hF hxy) h.use (fun _ _ hxy => F.beta_mono hF h.B_pos hxy)
    (fun x => F.beta_inv hF h.B_pos x) (F.plant_keeps hF h) (fun j _ => F.plant_room hF j)
    (limit_limits _ _ _) k hk

/-- The numbers `x k` obey the recursion of `sizing-proof.md`, or are larger.  `used i` are
    the bytes before step `i`, and `lam + D + 1` is the delay.  The last field is
    asked only for the earlier steps `i` whose space the needs of step `k` reach; the
    document collects them in one running maximum. -/
structure Frame.Times (F : Frame) (B lam : ℝ) (D : ℕ) (x : ℕ → ℝ) : Prop where
  alone : ∀ k, k < F.n → F.d k ≤ x k
  after : ∀ k, k + 1 < F.n → x k + F.d (k+1) ≤ x (k+1)
  first : ∀ k, k < F.n → F.w k ≠ 0 → lam + D + 1 + (F.used k + F.H) / B + F.d k ≤ x k
  stop : ∀ i k, i < k → k < F.n → F.w k ≠ 0 → F.used i + F.S - F.line < F.used k + F.H →
    lam + D + 1 + (F.used k + F.H) / B + (x i - (F.used i + F.S - F.line) / B) + F.d k ≤ x k

/-- **Theorem 9, the recursion.**  Step `k` ends no later than `x k`. -/
theorem theorem9_recursion (hF : F.Ok) (h : Promise F r g B lam D) {x : ℕ → ℝ}
    (hx : F.Times B lam D x) :
    ∀ k, k < F.n → ∃ t, StartsAt (F.plant r g) 0 k t ∧ ((t + F.d k : ℕ) : ℝ) ≤ x k := by
  have hB := h.B_pos
  have hl := hF.line_pos
  have hlam := h.lam_nonneg
  set p := F.plant r g with hp
  set inv := F.inv hF hB lam with hinv
  -- the least limits of theorem 7 are not larger than `x`
  have key : ∀ k, k < F.n → (limit p D inv k : ℝ) ≤ x k := by
    intro k
    induction k using Nat.strongRecOn with
    | _ k ih =>
    intro hk
    have hpd : p.d k = F.d k := rfl
    have hν : p.need k = ⌈F.need k / F.line⌉₊ := rfl
    -- a step for which the machine needs something takes weights
    have weights : 0 < p.need k → F.w k ≠ 0 := by
      intro hn hw
      rw [hν, Frame.need, ite_eq_left hw, zero_div, Nat.ceil_zero] at hn
      exact Nat.lt_irrefl 0 hn
    have alone : limit p D inv k = F.d k → (limit p D inv k : ℝ) ≤ x k := by
      intro e
      rw [e]
      exact hx.alone k hk
    have hmax := limit_eq p D inv k
    rw [hpd] at hmax
    set a := (if 0 < k then limit p D inv (k-1) else 0) with ha
    set b := (if 0 < p.need k then D + inv (p.need k) else 0) with hb
    set f : ℕ → ℕ := fun i => if p.rel i + 0 < p.need k
      then limit p D inv i + D + inv (p.need k - (p.rel i + 0)) else 0 with hf
    rcases max_choice a (max b ((range k).sup f)) with h1 | h1
    · -- the step before
      rw [h1] at hmax
      by_cases hk0 : 0 < k
      · rw [ha, ite_eq_left hk0] at hmax
        have h2 := ih (k-1) (by omega) (by omega)
        have h3 := hx.after (k-1) (by omega)
        rw [show k - 1 + 1 = k by omega] at h3
        rw [hmax]
        push_cast
        linarith
      · apply alone
        rw [ha, ite_eq_right hk0] at hmax
        omega
    · rw [h1] at hmax
      rcases max_choice b ((range k).sup f) with h2 | h2
      · -- what the step needs
        rw [h2] at hmax
        by_cases hn : 0 < p.need k
        · rw [hb, ite_eq_left hn] at hmax
          have hy : ((p.need k : ℝ) - 1) * F.line < F.need k := by
            have h3 := Nat.ceil_lt_add_one (div_nonneg (F.need_nonneg hF k) hl.le)
            rw [← hν] at h3
            have h4 : (p.need k : ℝ) - 1 < F.need k / F.line := by linarith
            exact (lt_div_iff₀ hl).mp h4
          have h5 : (inv (p.need k) : ℝ) ≤ lam + F.need k / B + 1 :=
            F.inv_le hF hB hlam hn hy
          have h6 : F.need k / B ≤ (F.used k + F.H) / B :=
            div_le_div_of_nonneg_right (F.need_le hF k) hB.le
          have h7 := hx.first k hk (weights hn)
          rw [hmax]
          push_cast
          linarith
        · apply alone
          rw [hb, ite_eq_right hn] at hmax
          omega
      · -- the loader had stopped
        rw [h2] at hmax
        rcases (range k).eq_empty_or_nonempty with he | hne
        · apply alone
          rw [he, sup_empty] at hmax
          simpa using hmax
        obtain ⟨i, hi, hs⟩ := exists_mem_eq_sup (range k) hne f
        rw [hs] at hmax
        have hik : i < k := mem_range.mp hi
        by_cases hc : p.rel i + 0 < p.need k
        swap
        · apply alone
          simp only [hf, ite_eq_right hc] at hmax
          omega
        simp only [hf, ite_eq_left hc] at hmax
        have hρ : p.rel i = ⌊(F.used i + F.S) / F.line⌋₊ := rfl
        set z := p.need k - (p.rel i + 0) with hz
        have hz1 : 1 ≤ z := by omega
        have hzc : (z : ℝ) = (p.need k : ℝ) - p.rel i := by
          rw [hz, Nat.add_zero, Nat.cast_sub (by omega)]
        have hy : ((z : ℝ) - 1) * F.line < F.need k - F.used i - F.S + F.line := by
          have h3 := Nat.ceil_lt_add_one (div_nonneg (F.need_nonneg hF k) hl.le)
          rw [← hν] at h3
          have h4 := Nat.lt_floor_add_one ((F.used i + F.S) / F.line)
          rw [← hρ] at h4
          have h5 : (z : ℝ) - 1 < F.need k / F.line - (F.used i + F.S) / F.line + 1 := by
            rw [hzc]; linarith
          have h6 := mul_lt_mul_of_pos_right h5 hl
          have h7 : (F.need k / F.line - (F.used i + F.S) / F.line + 1) * F.line
              = F.need k - F.used i - F.S + F.line := by
            field_simp
            ring
          linarith
        have h8 : (inv z : ℝ) ≤ lam + (F.need k - F.used i - F.S + F.line) / B + 1 :=
          F.inv_le hF hB hlam hz1 hy
        have h9 : (F.need k - F.used i - F.S + F.line) / B
            ≤ (F.used k + F.H) / B - (F.used i + F.S - F.line) / B := by
          rw [← sub_div]
          apply div_le_div_of_nonneg_right _ hB.le
          have := F.need_le hF k
          linarith
        have h10 := ih i hik (by omega)
        have h12 : 0 ≤ ((z : ℝ) - 1) * F.line :=
          mul_nonneg (sub_nonneg.mpr (by exact_mod_cast hz1)) hl.le
        have h11 := hx.stop i k hik hk (weights (by omega)) (by linarith [F.need_le hF k])
        rw [hmax]
        push_cast
        linarith
  intro k hk
  obtain ⟨t, ht, hte⟩ := F.ends_by_limit hF h hk
  refine ⟨t, ht, le_trans ?_ (key k hk)⟩
  exact_mod_cast hte

/-- **Theorem 9, the excess.**  There are disjoint runs such that the frame ends no
    later than `(W + S - line - wmax) / B` and the sum of their excesses. -/
theorem theorem9_excess (hF : F.Ok) (hn : 0 < F.n) (h : Promise F r g B lam D) :
    ∃ l, l ≠ [] ∧ Runs F.n l ∧
      EndsBy F r g ((F.used F.n + F.S - F.line - F.wmax) / B
        + (l.map (F.excess B lam D)).sum) := by
  have hB := h.B_pos
  set p := F.plant r g with hp
  set inv := F.inv hF hB lam with hinv
  have hlim := limit_limits p D inv
  obtain ⟨l, hne, hr, hx⟩ := (F.limit_bounded hF h (F.n - 1)).close hB
  rw [show F.n - 1 + 1 = F.n by omega] at hr hx
  refine ⟨l, hne, hr, fun k hk => ?_⟩
  obtain ⟨t, ht, hte⟩ := F.ends_by_limit hF h hk
  refine ⟨t, ht, le_trans ?_ hx⟩
  have h1 : limit p D inv k ≤ limit p D inv (F.n - 1) :=
    hlim.mono (by omega) (show F.n - 1 < F.n by omega)
  exact_mod_cast le_trans hte h1

/-- **Theorem 9, the sizing rule.** -/
theorem theorem9 (hF : F.Ok) (h : Promise F r g B lam D)
    (rule : ∀ i j, i < j → j ≤ F.n →
      (F.cycles i j + 1 : ℝ) ≤ (F.bytes i j + F.S0 B lam D) / B) :
    EndsBy F r g ((F.used F.n + F.S - F.line - F.wmax) / B) := by
  intro k hk
  obtain ⟨l, _, hr, he⟩ := theorem9_excess hF (by omega) h
  have h1 : (l.map (F.excess B lam D)).sum ≤ 0 := by
    apply sum_map_nonpos
    intro I hI
    exact sub_nonpos.mpr (rule _ _ (hr.1 I hI).1 (hr.1 I hI).2)
  obtain ⟨t, ht, hte⟩ := he k hk
  exact ⟨t, ht, by linarith⟩

/-- **Theorem 9, the least time.**  `M` is at least `B c - W` for every run, and the
    FIFO has the size of the solution of the rule for `S`. -/
theorem theorem9_least (hF : F.Ok) (h : Promise F r g B lam D) {M : ℝ}
    (hM : ∀ i j, i < j → j ≤ F.n → B * F.cycles i j - F.bytes i j ≤ M)
    (size : M + F.H + F.wmax + F.line + B * (lam + D + 1) ≤ F.S) :
    EndsBy F r g ((F.used F.n + F.H) / B + (lam + D + 1) + M / B) := by
  intro k hk
  have hB := h.B_pos
  obtain ⟨l, hne, hr, he⟩ := theorem9_excess hF (by omega) h
  -- every excess is at most `M / B + 1 - S0 / B`, which is not positive
  have hS0 : M + B ≤ F.S0 B lam D := by
    unfold Frame.S0
    linarith
  have hneg : M / B + 1 - F.S0 B lam D / B ≤ 0 := by
    have h1 := div_le_div_of_nonneg_right hS0 hB.le
    rw [add_div, div_self hB.ne'] at h1
    linarith
  have hexc : ∀ I ∈ l, F.excess B lam D I ≤ M / B + 1 - F.S0 B lam D / B := by
    intro I hI
    have h1 := hM _ _ (hr.1 I hI).1 (hr.1 I hI).2
    have h2 : (F.cycles I.1 I.2 : ℝ) ≤ (M + F.bytes I.1 I.2) / B := by
      rw [le_div_iff₀ hB]
      linarith
    rw [add_div] at h2
    unfold Frame.excess
    rw [add_div]
    linarith
  have hsum : (l.map (F.excess B lam D)).sum ≤ M / B + 1 - F.S0 B lam D / B := by
    cases l with
    | nil => exact absurd rfl hne
    | cons I rest =>
      have h1 : (rest.map (F.excess B lam D)).sum ≤ 0 := by
        apply sum_map_nonpos
        intro J hJ
        exact (hexc J (List.mem_cons_of_mem _ hJ)).trans hneg
      have h2 := hexc I List.mem_cons_self
      rw [List.map_cons, List.sum_cons]
      linarith
  have key : (F.used F.n + F.S - F.line - F.wmax) / B + (M / B + 1 - F.S0 B lam D / B)
      = (F.used F.n + F.H) / B + (lam + D + 1) + M / B := by
    unfold Frame.S0
    field_simp
    ring
  obtain ⟨t, ht, hte⟩ := he k hk
  exact ⟨t, ht, by linarith⟩

end Sizing

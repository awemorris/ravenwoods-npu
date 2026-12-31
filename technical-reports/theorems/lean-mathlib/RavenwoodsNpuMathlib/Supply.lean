import RavenwoodsNpuMathlib.Sizing

/-!
  Theorem 10: the promise of the memory from its data.  Time is a real number of
  seconds.  A bus moves the weights line by line; refresh, page openings and other
  users take it away.  In a window in which requests always wait the bus is always
  in use, and counting what uses it gives the rate and the delay.  The last part
  changes seconds to cycles and connects the result with theorem 9.
-/

open Finset MeasureTheory

namespace Supply

/-- The data of a memory.  `X` are the kinds of timed events, `Y` the kinds of
    data events. -/
structure Memory (X Y : Type*) where
  /-- the size of a line, in bytes -/
  line : ℝ
  /-- the peak rate, in bytes per second -/
  peak : ℝ
  /-- a timed event: its length, its period, and how many can come ahead of the average -/
  t : X → ℝ
  P : X → ℝ
  J : X → ℝ
  /-- a data event: its length, and the lines after which it comes again (`p_y` is
      `page y * line` bytes) -/
  τ : Y → ℝ
  page : Y → ℕ
  /-- the controller may close the page while no request waits -/
  mayClose : Y → Bool
  /-- the other users: rate and burst, in bytes of the weight stream -/
  Bo : ℝ
  σo : ℝ

variable {X Y : Type*} [Fintype X] [Fintype Y]

structure Memory.Ok (M : Memory X Y) : Prop where
  line_pos : 0 < M.line
  peak_pos : 0 < M.peak
  t_nonneg : ∀ x, 0 ≤ M.t x
  P_pos : ∀ x, 0 < M.P x
  J_nonneg : ∀ x, 0 ≤ M.J x
  τ_nonneg : ∀ y, 0 ≤ M.τ y
  page_pos : ∀ y, 1 ≤ M.page y
  Bo_nonneg : 0 ≤ M.Bo
  σo_nonneg : 0 ≤ M.σo

/-- `J_y`: one, or two if the page can be closed. -/
def Memory.Jy (M : Memory X Y) (y : Y) : ℝ := if M.mayClose y then 2 else 1

/-- The part of the time that timed events take. -/
noncomputable def Memory.u (M : Memory X Y) : ℝ := ∑ x, M.t x / M.P x

/-- The seconds per byte, page openings included. -/
noncomputable def Memory.κ (M : Memory X Y) : ℝ :=
  1 / M.peak + ∑ y, M.τ y / (M.page y * M.line)

/-- Equation (12) of `sizing-proof.md`. -/
noncomputable def Memory.B' (M : Memory X Y) : ℝ := (1 - M.u) / M.κ
noncomputable def Memory.lam' (M : Memory X Y) : ℝ :=
  (M.line / M.peak + ∑ x, M.J x * M.t x + ∑ y, M.Jy y * M.τ y) / (1 - M.u)

/-- Equation (13) of `sizing-proof.md`. -/
noncomputable def Memory.B (M : Memory X Y) : ℝ := M.B' - M.Bo
noncomputable def Memory.lam (M : Memory X Y) : ℝ := (M.B' * M.lam' + M.σo) / M.B

/-- What happens on the bus.  Sets are the times at which the bus is used for
    something; the lines are numbered in the order in which they are moved. -/
structure Bus (X Y : Type*) where
  /-- when line `k` is complete -/
  fin : ℕ → ℝ
  /-- the number of lines that are complete at a time -/
  count : ℝ → ℕ
  /-- the times at which a request for weights waits -/
  waits : Set ℝ
  move : ℕ → Set ℝ
  /-- the opening of kind `y` before or during line `k`; empty if there is none -/
  opening : Y → ℕ → Set ℝ
  timed : X → Set ℝ
  other : Set ℝ

/-- Line `k` is the one in progress at time `s`: all before it are complete, and it
    is not. -/
def Bus.At (b : Bus X Y) (k : ℕ) (s : ℝ) : Prop := (∀ i, i < k → b.fin i ≤ s) ∧ s < b.fin k

/-- The rules that the bus obeys. -/
structure Bus.Ok (b : Bus X Y) (M : Memory X Y) : Prop where
  count_iff : ∀ k s, k < b.count s ↔ b.fin k ≤ s
  /-- one line at a time, at the peak rate -/
  move_at : ∀ k s, s ∈ b.move k → b.At k s
  move_len : ∀ k, volume (b.move k) ≤ ENNReal.ofReal (M.line / M.peak)
  opening_at : ∀ y k s, s ∈ b.opening y k → b.At k s
  opening_len : ∀ y k, volume (b.opening y k) ≤ ENNReal.ofReal (M.τ y)
  /-- a page is opened for its first line, or, if the controller may close it, for
      the first line after a time at which no request waited -/
  opening_why : ∀ y, ∃ φ : ℕ, ∀ k s, s ∈ b.opening y k →
    M.page y ∣ k + φ ∨ M.mayClose y ∧ ∃ v, v ∉ b.waits ∧ v ≤ s ∧ ∀ i, i < k → b.fin i ≤ v
  /-- the time that timed events of one kind take from any window -/
  timed_len : ∀ x a c, a ≤ c →
    volume (b.timed x ∩ Set.Ico a c) ≤ ENNReal.ofReal (((c - a) / M.P x + M.J x) * M.t x)
  /-- the time of the other users: at most `Bo Δ + σo` bytes in any window -/
  other_len : ∀ a c, a ≤ c →
    volume (b.other ∩ Set.Ico a c) ≤ ENNReal.ofReal ((M.Bo * (c - a) + M.σo) * M.κ)
  /-- while a request waits, the bus is used for one of these -/
  used : ∀ s, s ∈ b.waits →
    s ∈ b.other ∨ (∃ k, s ∈ b.move k) ∨ (∃ y k, s ∈ b.opening y k) ∨ ∃ x, s ∈ b.timed x

variable {M : Memory X Y} {b : Bus X Y}

/-- **The time that periodic events take.**  Event `k` starts at most `e` periods
    before and at most `l` periods after its regular time.  Then the condition
    `timed_len` holds with `J = e + l + 1`; a strictly periodic event has `J = 1`. -/
theorem timed_periodic {s : ℤ → ℝ} {P t e l φ : ℝ} (ht : 0 ≤ t) (htP : t ≤ P) (hP : 0 < P)
    (he : 0 ≤ e) (hl : 0 ≤ l)
    (hs : ∀ k : ℤ, φ + (k - e) * P ≤ s k ∧ s k ≤ φ + (k + l) * P) (a c : ℝ) (hac : a ≤ c) :
    volume ((⋃ k, Set.Ico (s k) (s k + t)) ∩ Set.Ico a c)
      ≤ ENNReal.ofReal (((c - a) / P + (e + l + 1)) * t) := by
  have hfin : {k : ℤ | s k < c ∧ a < s k + t}.Finite := by
    apply Set.Finite.subset (Set.finite_Icc ⌊(a - t - φ) / P - l⌋ ⌈(c - φ) / P + e⌉)
    rintro k ⟨h1, h2⟩
    have h3 : (k : ℝ) - e < (c - φ) / P := by
      rw [lt_div_iff₀ hP]; linarith [(hs k).1]
    have h4 : (a - t - φ) / P < k + l := by
      rw [div_lt_iff₀ hP]; linarith [(hs k).2]
    refine ⟨?_, ?_⟩
    · have : ((⌊(a - t - φ) / P - l⌋ : ℤ) : ℝ) ≤ k := (Int.floor_le _).trans (by linarith)
      exact_mod_cast this
    · have : (k : ℝ) ≤ ((⌈(c - φ) / P + e⌉ : ℤ) : ℝ) := le_trans (by linarith) (Int.le_ceil _)
      exact_mod_cast this
  set T := hfin.toFinset with hT
  have hcover : (⋃ k, Set.Ico (s k) (s k + t)) ∩ Set.Ico a c
      ⊆ ⋃ k ∈ T, Set.Ico (s k) (s k + t) ∩ Set.Ico a c := by
    rintro x ⟨hx, hxW⟩
    obtain ⟨k, hk⟩ := Set.mem_iUnion.mp hx
    have : k ∈ T := hfin.mem_toFinset.mpr ⟨hk.1.trans_lt hxW.2, hxW.1.trans_lt hk.2⟩
    exact Set.mem_iUnion₂_of_mem this ⟨hk, hxW⟩
  have hΔ : 0 ≤ (c - a) / P := div_nonneg (by linarith) hP.le
  refine (measure_mono hcover).trans ?_
  rcases T.eq_empty_or_nonempty with he0 | hne
  · simp [he0]
  set i := T.min' hne with hi
  set j := T.max' hne with hj
  have hij : i ≤ j := T.min'_le _ (T.max'_mem hne)
  have hT' : ∀ k ∈ T, i ≤ k ∧ k ≤ j := fun k hk => ⟨T.min'_le k hk, T.le_max' k hk⟩
  rcases hij.eq_or_lt with h | h
  · -- one event
    have hsub : (⋃ k ∈ T, Set.Ico (s k) (s k + t) ∩ Set.Ico a c) ⊆ Set.Ico (s i) (s i + t) := by
      refine Set.iUnion₂_subset fun k hk => ?_
      have := hT' k hk
      rw [show k = i by omega]
      exact Set.inter_subset_left
    refine (measure_mono hsub).trans ?_
    rw [Real.volume_Ico, add_sub_cancel_left]
    exact ENNReal.ofReal_le_ofReal (le_mul_of_one_le_left ht (by linarith))
  -- the first event, the last one, and those between them
  have hi' : s i < c ∧ a < s i + t := hfin.mem_toFinset.mp (T.min'_mem hne)
  have hj' : s j < c ∧ a < s j + t := hfin.mem_toFinset.mp (T.max'_mem hne)
  set α := min t (s i + t - a) with hα
  set β := min t (c - s j) with hβ
  have hα0 : 0 ≤ α := le_min ht (by linarith [hi'.2])
  have hβ0 : 0 ≤ β := le_min ht (by linarith [hj'.1])
  have hsub : (⋃ k ∈ T, Set.Ico (s k) (s k + t) ∩ Set.Ico a c)
      ⊆ Set.Ico (max (s i) a) (s i + t)
        ∪ (⋃ k ∈ Finset.Ioo i j, Set.Ico (s k) (s k + t))
        ∪ Set.Ico (s j) (min (s j + t) c) := by
    refine Set.iUnion₂_subset fun k hk x hx => ?_
    have := hT' k hk
    rcases (show k = i ∨ k = j ∨ i < k ∧ k < j by omega) with rfl | rfl | hk'
    · exact .inl (.inl ⟨max_le hx.1.1 hx.2.1, hx.1.2⟩)
    · exact .inr ⟨hx.1.1, lt_min hx.1.2 hx.2.2⟩
    · exact .inl (.inr (Set.mem_iUnion₂_of_mem (Finset.mem_Ioo.mpr hk') hx.1))
  have hfirst : volume (Set.Ico (max (s i) a) (s i + t)) = ENNReal.ofReal α := by
    rw [Real.volume_Ico, ← min_sub_sub_left, add_sub_cancel_left]
  have hlast : volume (Set.Ico (s j) (min (s j + t) c)) = ENNReal.ofReal β := by
    rw [Real.volume_Ico, ← min_sub_sub_right, add_sub_cancel_left]
  have hcast : (((j - i - 1).toNat : ℕ) : ℝ) = (j : ℝ) - i - 1 := by
    have h1 : (((j - i - 1).toNat : ℕ) : ℤ) = j - i - 1 := Int.toNat_of_nonneg (by omega)
    exact_mod_cast h1
  have hmid : volume (⋃ k ∈ Finset.Ioo i j, Set.Ico (s k) (s k + t))
      ≤ ENNReal.ofReal (((j : ℝ) - i - 1) * t) := by
    refine (measure_biUnion_finset_le _ _).trans ?_
    simp only [Real.volume_Ico, add_sub_cancel_left, Finset.sum_const, Int.card_Ioo]
    rw [← ENNReal.ofReal_nsmul, nsmul_eq_mul, hcast]
  have hn0 : 0 ≤ ((j : ℝ) - i - 1) * t := by
    rw [← hcast]; exact mul_nonneg (Nat.cast_nonneg _) ht
  refine (measure_mono hsub).trans ((measure_union_le _ _).trans
    ((add_le_add ((measure_union_le _ _).trans (add_le_add hfirst.le hmid)) hlast.le).trans ?_))
  rw [← ENNReal.ofReal_add hα0 hn0, ← ENNReal.ofReal_add (add_nonneg hα0 hn0) hβ0]
  apply ENNReal.ofReal_le_ofReal
  have h1 : α ≤ t := min_le_left _ _
  have h2 : β ≤ t := min_le_left _ _
  have h3 : α ≤ s i + t - a := min_le_right _ _
  have h4 : β ≤ c - s j := min_le_right _ _
  have h5 : (j : ℝ) - i - e - l - (t - α - β) / P ≤ (c - a) / P := by
    rw [le_div_iff₀ hP, sub_mul, div_mul_cancel₀ _ hP.ne']
    linarith [(hs j).1, (hs i).2]
  have h6 : (t - α - β) / P * t ≤ 2 * t - α - β := by
    rw [div_mul_eq_mul_div, div_le_iff₀ hP]
    rcases le_total (t - α - β) 0 with h7 | h7
    · exact (mul_nonpos_of_nonpos_of_nonneg h7 ht).trans (mul_nonneg (by linarith) hP.le)
    · exact mul_le_mul (by linarith) htP ht (by linarith)
  have h8 := mul_le_mul_of_nonneg_right h5 ht
  linarith

/-! ### The parts of the count -/

omit [Fintype X] [Fintype Y] in
theorem Memory.Jy_nonneg (M : Memory X Y) (y : Y) : 0 ≤ M.Jy y := by
  unfold Memory.Jy
  split <;> norm_num

omit [Fintype X] in
/-- A byte takes some time. -/
theorem Memory.Ok.κ_pos (hM : M.Ok) : 0 < M.κ :=
  add_pos_of_pos_of_nonneg (one_div_pos.mpr hM.peak_pos) <| sum_nonneg fun y _ =>
    div_nonneg (hM.τ_nonneg y) (mul_nonneg (Nat.cast_nonneg _) hM.line_pos.le)

/-- The delay of equation (13) is not negative. -/
theorem Memory.Ok.lam_nonneg (hM : M.Ok) (hu : M.u < 1) (hBo : M.Bo < M.B') : 0 ≤ M.lam := by
  have h1 : 0 ≤ M.lam' := by
    refine div_nonneg (add_nonneg (add_nonneg (div_nonneg hM.line_pos.le hM.peak_pos.le) ?_) ?_)
      (sub_pos.mpr hu).le
    · exact sum_nonneg fun x _ => mul_nonneg (hM.J_nonneg x) (hM.t_nonneg x)
    · exact sum_nonneg fun y _ => mul_nonneg (M.Jy_nonneg y) (hM.τ_nonneg y)
  exact div_nonneg (add_nonneg (mul_nonneg (hM.Bo_nonneg.trans hBo.le) h1) hM.σo_nonneg)
    (sub_pos.mpr hBo).le

omit [Fintype X] in
/-- A later time has no fewer complete lines. -/
theorem Bus.Ok.count_mono (hb : b.Ok M) : Monotone b.count := by
  intro s s' h
  refine Nat.le_of_not_lt fun hlt => ?_
  have h1 := (hb.count_iff _ _).mp hlt
  exact Nat.lt_irrefl _ ((hb.count_iff _ _).mpr (h1.trans h))

omit [Fintype X] in
/-- The line in progress at a time of a window is one of those from the number at its
    start to the number at its end. -/
theorem Bus.Ok.at_mem (hb : b.Ok M) {k : ℕ} {s a c : ℝ} (h : b.At k s) (hs : s ∈ Set.Ico a c) :
    k ∈ Finset.Icc (b.count a) (b.count c) := by
  refine Finset.mem_Icc.mpr ⟨Nat.le_of_not_lt fun hk => ?_, Nat.le_of_not_lt fun hk => ?_⟩
  · exact absurd h.2 (not_lt.mpr (((hb.count_iff _ _).mp hk).trans hs.1))
  · exact Nat.lt_irrefl _ ((hb.count_iff _ _).mpr ((h.1 _ hk).trans hs.2.le))

/-- Of `N + 1` numbers in a row, at most `N / p + 1` are multiples of `p`, after any
    shift `φ`. -/
theorem card_dvd_le (p φ n N : ℕ) :
    ((Finset.Icc n (n + N)).filter fun k => p ∣ k + φ).card ≤ N / p + 1 := by
  set T := (Finset.Icc n (n + N)).filter fun k => p ∣ k + φ with hT
  rcases T.eq_empty_or_nonempty with h | h
  · simp [h]
  have mem : ∀ k ∈ T, (n ≤ k ∧ k ≤ n + N) ∧ p ∣ k + φ := fun k hk => by
    simpa [hT] using hk
  have hi := mem _ (T.min'_mem h)
  have dvd : ∀ k ∈ T, p ∣ k - T.min' h := fun k hk => by
    have := Nat.dvd_sub (mem k hk).2 hi.2
    rwa [Nat.add_sub_add_right] at this
  have : T.card ≤ (range (N / p + 1)).card := by
    refine card_le_card_of_injOn (fun k => (k - T.min' h) / p) (fun k hk => ?_)
      (fun x hx y hy hxy => ?_)
    · have h1 := (mem k hk).1
      exact mem_range.mpr (Nat.lt_succ_of_le (Nat.div_le_div_right (by omega)))
    · have h1 : (x - T.min' h) / p * p = (y - T.min' h) / p * p := congrArg (· * p) hxy
      rw [Nat.div_mul_cancel (dvd x hx), Nat.div_mul_cancel (dvd y hy)] at h1
      have h2 := T.min'_le x hx
      have h3 := T.min'_le y hy
      omega
  simpa using this

omit [Fintype X] in
/-- The openings of one kind in a window in which requests always wait: at most one
    for every `page y` lines, and `J_y` more. -/
theorem Bus.Ok.openings_le (hb : b.Ok M) (hM : M.Ok) {a c : ℝ} (hac : a ≤ c)
    (hw : Set.Ico a c ⊆ b.waits) (y : Y) :
    volume (⋃ k ∈ Finset.Icc (b.count a) (b.count c), b.opening y k ∩ Set.Ico a c)
      ≤ ENNReal.ofReal ((((b.count c : ℝ) - b.count a) / M.page y + M.Jy y) * M.τ y) := by
  obtain ⟨φ, hφ⟩ := hb.opening_why y
  obtain ⟨N, hN⟩ := Nat.exists_eq_add_of_le (hb.count_mono hac)
  set T := ((Finset.Icc (b.count a) (b.count c)).filter fun k => M.page y ∣ k + φ)
    ∪ (if M.mayClose y then {b.count a} else ∅) with hT
  have hsub : (⋃ k ∈ Finset.Icc (b.count a) (b.count c), b.opening y k ∩ Set.Ico a c)
      ⊆ ⋃ k ∈ T, b.opening y k := by
    refine Set.iUnion₂_subset fun k hk s hs => ?_
    refine Set.mem_iUnion₂_of_mem (i := k) ?_ hs.1
    rcases hφ k s hs.1 with h | ⟨hm, v, hv, hvs, hfin⟩
    · exact mem_union_left _ (mem_filter.mpr ⟨hk, h⟩)
    -- the page was closed: only the first line of the window can come after that
    have hk0 : k = b.count a := by
      refine Nat.le_antisymm (Nat.le_of_not_lt fun hlt => hv (hw ?_)) (Finset.mem_Icc.mp hk).1
      have h1 : a < b.fin (b.count a) :=
        lt_of_not_ge fun h => Nat.lt_irrefl _ ((hb.count_iff _ _).mpr h)
      exact ⟨h1.le.trans (hfin _ hlt), hvs.trans_lt hs.2.2⟩
    refine mem_union_right _ ?_
    rw [ite_eq_left hm]
    exact mem_singleton.mpr hk0
  have hcard : (T.card : ℝ) ≤ ((b.count c : ℝ) - b.count a) / M.page y + M.Jy y := by
    have h1 : T.card ≤ N / M.page y + 1 + (if M.mayClose y then 1 else 0) := by
      refine (card_union_le _ _).trans (Nat.add_le_add ?_ ?_)
      · rw [hN]; exact card_dvd_le _ _ _ _
      · split <;> simp
    have h2 : (T.card : ℝ) ≤ ((N / M.page y : ℕ) : ℝ) + M.Jy y := by
      refine (Nat.cast_le.mpr h1).trans_eq ?_
      unfold Memory.Jy
      split <;> push_cast <;> ring
    have h3 : (N : ℝ) = (b.count c : ℝ) - b.count a := by
      rw [hN, Nat.cast_add, add_sub_cancel_left]
    have h4 := Nat.cast_div_le (α := ℝ) (m := N) (n := M.page y)
    rw [h3] at h4
    linarith
  refine (measure_mono hsub).trans ((measure_biUnion_finset_le _ _).trans ?_)
  refine (sum_le_card_nsmul _ _ _ fun k _ => hb.opening_len y k).trans ?_
  rw [← ENNReal.ofReal_nsmul, nsmul_eq_mul]
  exact ENNReal.ofReal_le_ofReal (mul_le_mul_of_nonneg_right hcard (hM.τ_nonneg y))

/-- **Theorem 10, the count.**  In a window in which requests always wait. -/
theorem window_count (hM : M.Ok) (hb : b.Ok M) (hu : M.u < 1) {a c : ℝ} (hac : a ≤ c)
    (hw : Set.Ico a c ⊆ b.waits) :
    M.B' * ((c - a) - M.lam') - (M.Bo * (c - a) + M.σo)
      ≤ ((b.count c : ℝ) - b.count a) * M.line := by
  have hn : b.count a ≤ b.count c := hb.count_mono hac
  have hl := hM.line_pos
  have hp := hM.peak_pos
  have hκ := hM.κ_pos
  have hcover : Set.Ico a c ⊆ (b.other ∩ Set.Ico a c)
      ∪ (⋃ k ∈ Finset.Icc (b.count a) (b.count c), b.move k)
      ∪ (⋃ y, ⋃ k ∈ Finset.Icc (b.count a) (b.count c), b.opening y k ∩ Set.Ico a c)
      ∪ ⋃ x, b.timed x ∩ Set.Ico a c := by
    intro s hs
    rcases hb.used s (hw hs) with h | ⟨k, h⟩ | ⟨y, k, h⟩ | ⟨x, h⟩
    · exact .inl (.inl (.inl ⟨h, hs⟩))
    · exact .inl (.inl (.inr (Set.mem_iUnion₂_of_mem (hb.at_mem (hb.move_at _ _ h) hs) h)))
    · exact .inl (.inr (Set.mem_iUnion.mpr
        ⟨y, Set.mem_iUnion₂_of_mem (hb.at_mem (hb.opening_at _ _ _ h) hs) ⟨h, hs⟩⟩))
    · exact .inr (Set.mem_iUnion.mpr ⟨x, h, hs⟩)
  have hN : (0 : ℝ) ≤ (b.count c : ℝ) - b.count a := sub_nonneg.mpr (Nat.cast_le.mpr hn)
  have hother0 : 0 ≤ (M.Bo * (c - a) + M.σo) * M.κ :=
    mul_nonneg (add_nonneg (mul_nonneg hM.Bo_nonneg (sub_nonneg.mpr hac)) hM.σo_nonneg) hκ.le
  have hmove0 : 0 ≤ ((b.count c : ℝ) - b.count a + 1) * (M.line / M.peak) :=
    mul_nonneg (by linarith) (div_nonneg hl.le hp.le)
  have hmove : volume (⋃ k ∈ Finset.Icc (b.count a) (b.count c), b.move k)
      ≤ ENNReal.ofReal (((b.count c : ℝ) - b.count a + 1) * (M.line / M.peak)) := by
    refine (measure_biUnion_finset_le _ _).trans ((Finset.sum_le_card_nsmul _ _ _
      fun k _ => hb.move_len k).trans_eq ?_)
    rw [← ENNReal.ofReal_nsmul, nsmul_eq_mul, Nat.card_Icc,
      Nat.cast_sub (by omega : b.count a ≤ b.count c + 1), Nat.cast_add_one, sub_add_eq_add_sub]
  have hopen0 : ∀ y,
      0 ≤ (((b.count c : ℝ) - b.count a) / M.page y + M.Jy y) * M.τ y := fun y =>
    mul_nonneg (add_nonneg (div_nonneg hN (Nat.cast_nonneg _)) (M.Jy_nonneg y)) (hM.τ_nonneg y)
  have hopen : volume (⋃ y, ⋃ k ∈ Finset.Icc (b.count a) (b.count c),
        b.opening y k ∩ Set.Ico a c)
      ≤ ENNReal.ofReal
        (∑ y, (((b.count c : ℝ) - b.count a) / M.page y + M.Jy y) * M.τ y) := by
    rw [ENNReal.ofReal_sum_of_nonneg fun y _ => hopen0 y]
    exact (measure_iUnion_fintype_le _ _).trans
      (sum_le_sum fun y _ => hb.openings_le hM hac hw y)
  have htimed0 : ∀ x, 0 ≤ ((c - a) / M.P x + M.J x) * M.t x := fun x =>
    mul_nonneg (add_nonneg (div_nonneg (sub_nonneg.mpr hac) (hM.P_pos x).le) (hM.J_nonneg x))
      (hM.t_nonneg x)
  have htimed : volume (⋃ x, b.timed x ∩ Set.Ico a c)
      ≤ ENNReal.ofReal (∑ x, ((c - a) / M.P x + M.J x) * M.t x) := by
    rw [ENNReal.ofReal_sum_of_nonneg fun x _ => htimed0 x]
    exact (measure_iUnion_fintype_le _ _).trans (sum_le_sum fun x _ => hb.timed_len x a c hac)
  have h := (measure_mono (μ := volume) hcover).trans ((measure_union_le _ _).trans (add_le_add
    ((measure_union_le _ _).trans (add_le_add
      ((measure_union_le _ _).trans (add_le_add (hb.other_len a c hac) hmove)) hopen)) htimed))
  have hopens := sum_nonneg fun y (_ : y ∈ univ) => hopen0 y
  have htimes := sum_nonneg fun x (_ : x ∈ univ) => htimed0 x
  rw [Real.volume_Ico, ← ENNReal.ofReal_add hother0 hmove0,
    ← ENNReal.ofReal_add (add_nonneg hother0 hmove0) hopens,
    ← ENNReal.ofReal_add (add_nonneg (add_nonneg hother0 hmove0) hopens) htimes,
    ENNReal.ofReal_le_ofReal_iff (add_nonneg (add_nonneg (add_nonneg hother0 hmove0) hopens)
      htimes)] at h
  have eT : ∑ x, ((c - a) / M.P x + M.J x) * M.t x = (c - a) * M.u + ∑ x, M.J x * M.t x := by
    rw [Memory.u, mul_sum, ← sum_add_distrib]
    exact sum_congr rfl fun x _ => by ring
  have eY : ∑ y, (((b.count c : ℝ) - b.count a) / M.page y + M.Jy y) * M.τ y
      = ((b.count c : ℝ) - b.count a) * M.line * (M.κ - 1 / M.peak)
        + ∑ y, M.Jy y * M.τ y := by
    rw [Memory.κ, add_sub_cancel_left, mul_sum, ← sum_add_distrib]
    refine sum_congr rfl fun y _ => ?_
    have : (M.page y : ℝ) ≠ 0 := Nat.cast_ne_zero.mpr (Nat.one_le_iff_ne_zero.mp (hM.page_pos y))
    field_simp
  have elam : (1 - M.u) * M.lam'
      = M.line / M.peak + ∑ x, M.J x * M.t x + ∑ y, M.Jy y * M.τ y :=
    mul_div_cancel₀ _ (sub_pos.mpr hu).ne'
  have key : M.B' * ((c - a) - M.lam')
      ≤ M.Bo * (c - a) + M.σo + ((b.count c : ℝ) - b.count a) * M.line := by
    rw [Memory.B', div_mul_eq_mul_div, div_le_iff₀ hκ, mul_sub (1 - M.u), elam]
    rw [eT, eY] at h
    linear_combination h
  linarith

/-- **Theorem 10, equation (12).**  Without other users. -/
theorem supply_alone (hM : M.Ok) (hb : b.Ok M) (hu : M.u < 1) (hBo : M.Bo = 0) (hσ : M.σo = 0)
    {a c : ℝ} (hac : a ≤ c) (hw : Set.Ico a c ⊆ b.waits) :
    M.B' * ((c - a) - M.lam') ≤ ((b.count c : ℝ) - b.count a) * M.line := by
  have h := window_count hM hb hu hac hw
  rw [hBo, hσ] at h
  simpa using h

/-- **Theorem 10, equation (13).**  With other users that are served first. -/
theorem supply (hM : M.Ok) (hb : b.Ok M) (hu : M.u < 1) (hBo : M.Bo < M.B')
    {a c : ℝ} (hac : a ≤ c) (hw : Set.Ico a c ⊆ b.waits) :
    M.B * ((c - a) - M.lam) ≤ ((b.count c : ℝ) - b.count a) * M.line := by
  have hB : 0 < M.B := sub_pos.mpr hBo
  have h := window_count hM hb hu hac hw
  have e : M.B * M.lam = M.B' * M.lam' + M.σo := mul_div_cancel₀ _ hB.ne'
  have e' : M.B * ((c - a) - M.lam)
      = M.B' * ((c - a) - M.lam') - (M.Bo * (c - a) + M.σo) := by
    rw [mul_sub, e, Memory.B]; ring
  linarith

/-! ### From seconds to cycles -/

open Sizing

variable {F : Frame} {r g : ℕ → ℕ} {D : ℕ} {f : ℝ}

/-- The machine and the bus fit together: cycle `t` is the time from `t / f` to
    `(t + 1) / f`.  In a cycle in which a line fits after the loader has requested,
    a request waits all the time, and the lines counted are those completed.
    The lines are counted when the bus has finished with them.  A loader that
    requests every line that fits always has the next line waiting, so lines under
    way need no room of their own; a fixed time between a request and the bus, or
    between the bus and the use, belongs to `D`. -/
structure Joined (F : Frame) (r g : ℕ → ℕ) (b : Bus X Y) (f : ℝ) : Prop where
  waits : ∀ t, (issued (F.plant r g) 0 t + 1 : ℝ) * F.line
      ≤ F.used (done (F.plant r g) 0 t) + F.S → Set.Ico (t / f : ℝ) ((t + 1) / f) ⊆ b.waits
  counts : ∀ t, (issued (F.plant r g) 0 t + 1 : ℝ) * F.line
      ≤ F.used (done (F.plant r g) 0 t) + F.S → r t = b.count ((t + 1) / f) - b.count (t / f)

/-- **Theorem 10, the promise in cycles.** -/
theorem promise (hF : F.Ok) (hM : M.Ok) (hb : b.Ok M) (hu : M.u < 1) (hBo : M.Bo < M.B')
    (hf : 0 < f) (hline : M.line = F.line) (hj : Joined F r g b f)
    (huse : ∀ t, g t ≤ t + 1 ∧ t + 1 ≤ g t + D) :
    Promise F r g (M.B / f) (M.lam * f) D := by
  have hB : 0 < M.B := sub_pos.mpr hBo
  refine ⟨div_pos hB hf, mul_nonneg (hM.lam_nonneg hu hBo) hf.le, huse, fun s m hroom => ?_⟩
  -- in the window the loader never stops, and it gets the lines that are completed
  have step : ∀ k ≤ m,
      before (issued (F.plant r g) 0) (s + k) + b.count ((s : ℝ) / f)
          = before (issued (F.plant r g) 0) s + b.count (((s + k : ℕ) : ℝ) / f)
        ∧ Set.Ico ((s : ℝ) / f) (((s + k : ℕ) : ℝ) / f) ⊆ b.waits := by
    intro k
    induction k with
    | zero => simp
    | succ k ih =>
      intro hk
      obtain ⟨h1, h2⟩ := ih (by omega)
      have hr := hroom (s + k) (by omega) (by omega)
      have hw := hj.waits _ hr
      have hc := hj.counts _ hr
      have hi : issued (F.plant r g) 0 (s + k)
          = before (issued (F.plant r g) 0) (s + k) + r (s + k) := by
        have h3 : issued (F.plant r g) 0 (s + k) + 1
            ≤ ⌊(F.used (done (F.plant r g) 0 (s + k)) + F.S) / F.line⌋₊ := by
          apply Nat.le_floor
          rw [le_div_iff₀ hF.line_pos]
          exact_mod_cast hr
        have h4 : issued (F.plant r g) 0 (s + k)
            = min (before (issued (F.plant r g) 0) (s + k) + r (s + k))
              (⌊(F.used (done (F.plant r g) 0 (s + k)) + F.S) / F.line⌋₊ + 0) :=
          issued_eq (F.plant r g) 0 (s + k)
        omega
      have hmono := hb.count_mono (show (((s + k : ℕ)) : ℝ) / f ≤ (((s + k : ℕ) : ℝ) + 1) / f by
        gcongr; linarith)
      rw [show s + (k + 1) = s + k + 1 from rfl, Nat.cast_add_one (s + k)]
      refine ⟨?_, Set.Ico_subset_Ico_union_Ico.trans (Set.union_subset h2 hw)⟩
      show issued (F.plant r g) 0 (s + k) + _ = _
      omega
  obtain ⟨h1, h2⟩ := step m le_rfl
  have h := supply hM hb hu hBo (a := (s : ℝ) / f) (c := ((s + m : ℕ) : ℝ) / f)
    (by gcongr; omega) h2
  have h1' : (before (issued (F.plant r g) 0) (s + m) : ℝ) + b.count ((s : ℝ) / f)
      = before (issued (F.plant r g) 0) s + b.count (((s + m : ℕ) : ℝ) / f) := by
    exact_mod_cast h1
  have e : M.B / f * (m - M.lam * f)
      = M.B * ((((s + m : ℕ) : ℝ) / f - (s : ℝ) / f) - M.lam) := by
    rw [Nat.cast_add]; field_simp; ring
  rw [e, ← hline, show (before (issued (F.plant r g) 0) (s + m) : ℝ)
      - before (issued (F.plant r g) 0) s
      = (b.count (((s + m : ℕ) : ℝ) / f) : ℝ) - b.count ((s : ℝ) / f) by linarith]
  exact h

/-- All steps end, the last one no later than `T` seconds after the start. -/
def EndsBySeconds (F : Frame) (r g : ℕ → ℕ) (f T : ℝ) : Prop :=
  ∀ k, k < F.n → ∃ t, StartsAt (F.plant r g) 0 k t ∧ ((t + F.d k : ℕ) : ℝ) / f ≤ T

/-- The usable FIFO, with `B` in bytes per second and `lam` in seconds. -/
noncomputable def S0s (F : Frame) (B lam : ℝ) (D : ℕ) (f : ℝ) : ℝ :=
  F.S - F.line - F.H - F.wmax - B * (lam + D / f)

/-- The usable FIFO is the same in cycles and in seconds. -/
theorem S0_seconds (F : Frame) (B lam : ℝ) (D : ℕ) {f : ℝ} (hf : f ≠ 0) :
    F.S0 (B / f) (lam * f) D = S0s F B lam D f := by
  unfold Frame.S0 S0s
  field_simp

/-- The change from cycles to seconds. -/
theorem EndsBySeconds.of_cycles {T : ℝ} (hf : 0 < f) (h : EndsBy F r g T) :
    EndsBySeconds F r g f (T / f) := by
  intro k hk
  obtain ⟨t, ht, hte⟩ := h k hk
  exact ⟨t, ht, div_le_div_of_nonneg_right hte hf.le⟩

/-- **The sizing rule in seconds, from the data of the memory.**  Equations (20)
    and (21) of `sizing-proof.md`. -/
theorem rule_seconds (hF : F.Ok) (hM : M.Ok) (hb : b.Ok M) (hu : M.u < 1) (hBo : M.Bo < M.B')
    (hf : 0 < f) (hline : M.line = F.line) (hj : Joined F r g b f)
    (huse : ∀ t, g t ≤ t + 1 ∧ t + 1 ≤ g t + D)
    (hrule : ∀ i j, i < j → j ≤ F.n →
      (F.cycles i j + 1 : ℝ) / f ≤ (F.bytes i j + S0s F M.B M.lam D f) / M.B) :
    EndsBySeconds F r g f ((F.used F.n + F.S - F.line - F.wmax) / M.B) := by
  have hB : 0 < M.B := sub_pos.mpr hBo
  have h := theorem9 hF (promise hF hM hb hu hBo hf hline hj huse) fun i j hij hjn => by
    have h1 := hrule i j hij hjn
    rw [div_le_div_iff₀ hf hB] at h1
    rw [S0_seconds F M.B M.lam D hf.ne', div_div_eq_mul_div, le_div_iff₀ hB]
    exact h1
  have h' := EndsBySeconds.of_cycles hf h
  rwa [div_div, div_mul_cancel₀ _ hf.ne'] at h'

/-- **The least time in seconds.**  Equations (22) and (23) of `sizing-proof.md`. -/
theorem least_seconds (hF : F.Ok) (hM : M.Ok) (hb : b.Ok M) (hu : M.u < 1) (hBo : M.Bo < M.B')
    (hf : 0 < f) (hline : M.line = F.line) (hj : Joined F r g b f)
    (huse : ∀ t, g t ≤ t + 1 ∧ t + 1 ≤ g t + D) {m : ℝ}
    (hm : ∀ i j, i < j → j ≤ F.n → M.B * F.cycles i j / f - F.bytes i j ≤ m)
    (size : m + F.H + F.wmax + F.line + M.B * (M.lam + D / f + 1 / f) ≤ F.S) :
    EndsBySeconds F r g f ((F.used F.n + F.H) / M.B + (M.lam + D / f + 1 / f) + m / M.B) := by
  have h := theorem9_least hF (promise hF hM hb hu hBo hf hline hj huse) (M := m)
    (fun i j hij hjn => by rw [div_mul_eq_mul_div]; exact hm i j hij hjn)
    (by
      rw [show M.B / f * (M.lam * f + D + 1) = M.B * (M.lam + D / f + 1 / f) by field_simp]
      exact size)
  have h' := EndsBySeconds.of_cycles hf h
  rwa [show ((F.used F.n + F.H) / (M.B / f) + (M.lam * f + D + 1) + m / (M.B / f)) / f
      = (F.used F.n + F.H) / M.B + (M.lam + D / f + 1 / f) + m / M.B by
    field_simp] at h'

/-- **The excess in seconds.**  Equation (24) of `sizing-proof.md`. -/
theorem excess_seconds (hF : F.Ok) (hn : 0 < F.n) (hM : M.Ok) (hb : b.Ok M) (hu : M.u < 1)
    (hBo : M.Bo < M.B') (hf : 0 < f) (hline : M.line = F.line) (hj : Joined F r g b f)
    (huse : ∀ t, g t ≤ t + 1 ∧ t + 1 ≤ g t + D) :
    ∃ l, l ≠ [] ∧ Runs F.n l ∧
      EndsBySeconds F r g f ((F.used F.n + F.S - F.line - F.wmax) / M.B
        + (l.map fun I => (F.cycles I.1 I.2 + 1 : ℝ) / f
            - (F.bytes I.1 I.2 + S0s F M.B M.lam D f) / M.B).sum) := by
  obtain ⟨l, hne, hr, he⟩ :=
    theorem9_excess hF hn (promise hF hM hb hu hBo hf hline hj huse)
  refine ⟨l, hne, hr, ?_⟩
  have h := EndsBySeconds.of_cycles hf he
  have e : (l.map (F.excess (M.B / f) (M.lam * f) D)).sum / f
      = (l.map fun I => (F.cycles I.1 I.2 + 1 : ℝ) / f
          - (F.bytes I.1 I.2 + S0s F M.B M.lam D f) / M.B).sum := by
    rw [div_eq_mul_inv, ← List.sum_map_mul_right]
    congr 1
    refine List.map_congr_left fun I _ => ?_
    rw [Frame.excess, S0_seconds F M.B M.lam D hf.ne']
    field_simp
  rwa [add_div, div_div, div_mul_cancel₀ _ hf.ne', e] at h

/-- The recursion (25) of `sizing-proof.md`, in seconds. -/
structure TimesSeconds (F : Frame) (B lam : ℝ) (D : ℕ) (f : ℝ) (x : ℕ → ℝ) : Prop where
  alone : ∀ k, k < F.n → F.d k / f ≤ x k
  after : ∀ k, k + 1 < F.n → x k + F.d (k+1) / f ≤ x (k+1)
  first : ∀ k, k < F.n → F.w k ≠ 0 →
    lam + D / f + 1 / f + (F.used k + F.H) / B + F.d k / f ≤ x k
  stop : ∀ i k, i < k → k < F.n → F.w k ≠ 0 → F.used i + F.S - F.line < F.used k + F.H →
    lam + D / f + 1 / f + (F.used k + F.H) / B + (x i - (F.used i + F.S - F.line) / B)
      + F.d k / f ≤ x k

/-- **The recursion in seconds.** -/
theorem recursion_seconds (hF : F.Ok) (hM : M.Ok) (hb : b.Ok M) (hu : M.u < 1)
    (hBo : M.Bo < M.B') (hf : 0 < f) (hline : M.line = F.line) (hj : Joined F r g b f)
    (huse : ∀ t, g t ≤ t + 1 ∧ t + 1 ≤ g t + D) {x : ℕ → ℝ} (hx : TimesSeconds F M.B M.lam D f x) :
    ∀ k, k < F.n → ∃ t, StartsAt (F.plant r g) 0 k t ∧ ((t + F.d k : ℕ) : ℝ) / f ≤ x k := by
  have hx' : F.Times (M.B / f) (M.lam * f) D (fun k => x k * f) := by
    refine ⟨fun k hk => (div_le_iff₀ hf).mp (hx.alone k hk), fun k hk => ?_,
      fun k hk hw => ?_, fun i k hik hk hw hc => ?_⟩
    · have h := mul_le_mul_of_nonneg_right (hx.after k hk) hf.le
      rwa [add_mul, div_mul_cancel₀ _ hf.ne'] at h
    · have h := mul_le_mul_of_nonneg_right (hx.first k hk hw) hf.le
      have e : (M.lam + D / f + 1 / f + (F.used k + F.H) / M.B + F.d k / f) * f
          = M.lam * f + D + 1 + (F.used k + F.H) / (M.B / f) + F.d k := by
        field_simp
      linarith
    · have h := mul_le_mul_of_nonneg_right (hx.stop i k hik hk hw hc) hf.le
      have e : (M.lam + D / f + 1 / f + (F.used k + F.H) / M.B
            + (x i - (F.used i + F.S - F.line) / M.B) + F.d k / f) * f
          = M.lam * f + D + 1 + (F.used k + F.H) / (M.B / f)
            + (x i * f - (F.used i + F.S - F.line) / (M.B / f)) + F.d k := by
        field_simp
      linarith
  intro k hk
  obtain ⟨t, ht, hte⟩ :=
    theorem9_recursion hF (promise hF hM hb hu hBo hf hline hj huse) hx' k hk
  exact ⟨t, ht, (div_le_iff₀ hf).mpr hte⟩

end Supply

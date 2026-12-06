import HeavyQueue.Refine
open Aeneas Aeneas.Std Result

/-! The properties of heavy-queue's decision, proved about `decide.may_start`, the Rust
function of src/decide.rs as Aeneas translates it. The queue is `tickets.val`, in queue order;
`tickets.val[k]!` is its ticket `k`. The words (`running`, `lim`, `candidate`, `urgent`,
`repoLoad`) are defined in Spec.lean. -/

namespace heavy_queue.spec
open heavy_queue

variable {tickets : Slice Ticket} {machine : Usize} {now : Option U64}

theorem ok_of_spec {α : Type} {m : Result α} {p : α → Prop} (h : m ⦃ x => p x ⦄) :
    ∃ v, m = ok v ∧ p v := by
  cases m with
  | ret r => exact ⟨r, rfl, by simpa using h⟩
  | vis i k => simp at h
  | div => simp at h

theorem index_lt_of_ok {index : Usize} {b : Bool}
    (h : decide.may_start tickets index machine now = ok b) : index.val < tickets.length := by
  by_contra hge
  simp only [decide.may_start, Slice.index_usize] at h
  split at h
  · simp at h
  · rename_i x hx
    simp only [Slice.length] at hge
    rw [Slice.getElem?_Usize_eq] at hx
    exact hge (List.getElem?_eq_some_iff.mp hx).1

theorem starts_of_ok {index : Usize} {b : Bool}
    (h : decide.may_start tickets index machine now = ok b) :
    (b = true ↔ starts machine now tickets.val index.val) := by
  obtain ⟨v, hv, hp⟩ := ok_of_spec (may_start_spec tickets index machine now (index_lt_of_ok h))
  rw [h] at hv
  have hvb := congrArg Result.match hv
  simp only [Result.match.ok, MatchResult.ok.injEq] at hvb
  subst hvb; exact hp

/-! ## Totality -/

/-- On an index inside the queue, `may_start` returns: no overflow, no index out of bounds, no
endless loop. -/
theorem total (index : Usize) (hi : index.val < tickets.length) :
    ∃ b, decide.may_start tickets index machine now = ok b := by
  obtain ⟨v, hv, -⟩ := ok_of_spec (may_start_spec tickets index machine now hi)
  exact ⟨v, hv⟩

/-! ## (1) Never past the limit -/

/-- An exclusive ticket starts only at the head of the queue, with nothing ahead of it. -/
theorem exclusive_only_at_head {i : Usize}
    (h : decide.may_start tickets i machine now = ok true)
    (hx : tickets.val[i.val]!.exclusive = true) : i.val = 0 := by
  have := (starts_of_ok h).mp rfl
  unfold starts at this
  rwa [if_pos hx] at this

/-- No ticket starts while an exclusive ticket is ahead of it. -/
theorem never_passes_exclusive {i : Usize}
    (h : decide.may_start tickets i machine now = ok true) :
    ∀ q < i.val, tickets.val[q]!.exclusive = false := by
  have hs := (starts_of_ok h).mp rfl
  unfold starts at hs
  split at hs
  · intro q hq; omega
  · split at hs
    · exact hs.2
    · intro q hq; exact hs.1.2.2.2.1 q (by omega)

/-- A ticket that writes its repository starts only while fewer tickets run than its own
limit (at most the machine-wide one), and only if it has not started yet. -/
theorem within_limit {i : Usize}
    (h : decide.may_start tickets i machine now = ok true)
    (hx : tickets.val[i.val]!.exclusive = false) (hr : tickets.val[i.val]!.repo.isSome) :
    running machine tickets.val < lim machine tickets.val[i.val]! ∧
      lim machine tickets.val[i.val]! ≤ machine.val ∧ tickets.val[i.val]!.started = false := by
  have hs := (starts_of_ok h).mp rfl
  obtain ⟨r, hr'⟩ := Option.isSome_iff_exists.mp hr
  simp only [starts, hx, hr', Bool.false_eq_true, ite_false] at hs
  refine ⟨hs.1.2.2.2.2, ?_, hs.1.2.1⟩
  unfold lim limOf; split <;> omega

/-- An older copy's ticket (no repository) starts only within its own limit by position, as
its owner decides. -/
theorem legacy_within_position {i : Usize}
    (h : decide.may_start tickets i machine now = ok true)
    (hx : tickets.val[i.val]!.exclusive = false) (hr : tickets.val[i.val]!.repo = none) :
    i.val < lim machine tickets.val[i.val]! := by
  have hs := (starts_of_ok h).mp rfl
  simp only [starts, hx, hr, Bool.false_eq_true, ite_false] at hs
  exact hs.1

/-- At most one ticket that writes its repository may start at a time; with the start lock,
each start adds one running ticket while the count is below the limit. -/
theorem one_at_a_time {i j : Usize}
    (hi : decide.may_start tickets i machine now = ok true)
    (hj : decide.may_start tickets j machine now = ok true)
    (hxi : tickets.val[i.val]!.exclusive = false) (hri : tickets.val[i.val]!.repo.isSome)
    (hxj : tickets.val[j.val]!.exclusive = false) (hrj : tickets.val[j.val]!.repo.isSome) :
    i.val = j.val := by
  have si := (starts_of_ok hi).mp rfl
  have sj := (starts_of_ok hj).mp rfl
  obtain ⟨r, hr⟩ := Option.isSome_iff_exists.mp hri
  obtain ⟨s, hs⟩ := Option.isSome_iff_exists.mp hrj
  simp only [starts, hxi, hr, hxj, hs, Bool.false_eq_true, ite_false] at si sj
  exact before_antisymm (si.2 _ sj.1) (sj.2 _ si.1)

/-! ## (2) A free slot is used -/

/-- An exclusive ticket at the head of the queue starts. -/
theorem head_exclusive_starts (h0 : 0 < tickets.length)
    (hx : tickets.val[0]!.exclusive = true) :
    decide.may_start tickets 0#usize machine now = ok true := by
  obtain ⟨v, hv⟩ := total (machine := machine) (now := now) 0#usize (by simpa using h0)
  have := starts_of_ok hv
  have hs : starts machine now tickets.val (0#usize).val := by
    unfold starts; rw [if_pos (by simpa using hx)]; simp
  rw [hv, this.mpr hs]

/-- When some waiting ticket that writes its repository, with no exclusive ticket at or ahead
of it, has room under its own limit, some such ticket starts. -/
theorem some_candidate_starts {j : Nat}
    (hc : candidate machine tickets.val (running machine tickets.val) j) :
    ∃ i : Usize, decide.may_start tickets i machine now = ok true ∧
      candidate machine tickets.val (running machine tickets.val) i.val := by
  obtain ⟨run, -, hrun⟩ := ok_of_spec (running_count_spec tickets machine)
  obtain ⟨o, -, ho⟩ := ok_of_spec (chosen_spec tickets machine now run)
  rw [hrun] at ho
  cases o with
  | none => exact absurd hc (ho j)
  | some b =>
    obtain ⟨hcb, hmin⟩ := ho
    obtain ⟨v, hv⟩ := total (machine := machine) (now := now) b hcb.1
    refine ⟨b, ?_, hcb⟩
    have hx : tickets.val[b.val]!.exclusive = false := hcb.2.2.2.1 b.val (Nat.le_refl _)
    obtain ⟨r, hr⟩ := Option.isSome_iff_exists.mp hcb.2.2.1
    have hs : starts machine now tickets.val b.val := by
      simp only [starts, hx, hr, Bool.false_eq_true, ite_false]
      exact ⟨hcb, hmin⟩
    rw [hv, (starts_of_ok hv).mpr hs]

theorem runningFrom_zero {ts : List Ticket}
    (h : ∀ k (hk : k < ts.length), isRunning machine k ts[k] = false) (p : Nat) :
    runningFrom machine ts p = 0 := by
  rw [runningFrom]
  split
  · rename_i hp
    rw [h p hp, runningFrom_zero h (p + 1)]
    simp
  · rfl
termination_by ts.length - p

/-- A queue where nothing runs, every ticket writes its repository and every limit is at least
one: some ticket starts. -/
theorem idle_queue_starts (h0 : 0 < tickets.length)
    (hall : ∀ k < tickets.length, tickets.val[k]!.started = false ∧
      tickets.val[k]!.repo.isSome ∧ 1 ≤ lim machine tickets.val[k]!) :
    ∃ i : Usize, decide.may_start tickets i machine now = ok true := by
  by_cases hx : tickets.val[0]!.exclusive = true
  · exact ⟨0#usize, head_exclusive_starts h0 hx⟩
  · have hzero : running machine tickets.val = 0 := by
      apply runningFrom_zero
      intro k hk
      have := hall k hk
      rw [get_bang _ _ hk] at this
      simp [isRunning, this.1, Option.isSome_iff_ne_none.mp this.2.1]
    have hc : candidate machine tickets.val (running machine tickets.val) 0 := by
      refine ⟨h0, (hall 0 h0).1, (hall 0 h0).2.1, fun q hq => ?_, ?_⟩
      · have : q = 0 := by omega
        subst this; simpa using hx
      · rw [hzero]; exact (hall 0 h0).2.2
    obtain ⟨i, hi, -⟩ := some_candidate_starts (now := now) hc
    exact ⟨i, hi⟩

/-! ## (3) Priority and aged tickets first, in queue order -/

/-- If any candidate is urgent (a priority ticket, or one whose owner ages it that has waited
AGED_SECONDS), the ticket that starts is urgent too. -/
theorem urgent_first {i : Usize} {j : Nat}
    (h : decide.may_start tickets i machine now = ok true)
    (hxi : tickets.val[i.val]!.exclusive = false) (hri : tickets.val[i.val]!.repo.isSome)
    (hc : candidate machine tickets.val (running machine tickets.val) j)
    (hu : urgent now tickets.val[j]! = true) : urgent now tickets.val[i.val]! = true := by
  have si := (starts_of_ok h).mp rfl
  obtain ⟨r, hr⟩ := Option.isSome_iff_exists.mp hri
  simp only [starts, hxi, hr, Bool.false_eq_true, ite_false] at si
  have hb := si.2 j hc
  unfold before rank at hb
  by_contra hn
  simp only [hu, hn, Bool.false_eq_true, ite_true, ite_false] at hb
  omega

/-- Among urgent candidates, the earliest in the queue starts. -/
theorem urgent_in_queue_order {i : Usize} {j : Nat}
    (h : decide.may_start tickets i machine now = ok true)
    (hxi : tickets.val[i.val]!.exclusive = false) (hri : tickets.val[i.val]!.repo.isSome)
    (hc : candidate machine tickets.val (running machine tickets.val) j) (hj : j ≠ i.val)
    (hui : urgent now tickets.val[i.val]! = true) (huj : urgent now tickets.val[j]! = true) :
    i.val < j := by
  have si := (starts_of_ok h).mp rfl
  obtain ⟨r, hr⟩ := Option.isSome_iff_exists.mp hri
  simp only [starts, hxi, hr, Bool.false_eq_true, ite_false] at si
  have hb := si.2 j hc
  unfold before rank at hb
  simp only [hui, huj, ite_true] at hb
  omega

/-! ## (4) Fair order between repositories -/

/-- Among candidates that are not urgent, the one whose repository runs the fewest tickets
starts, the earlier one first among equals. -/
theorem fewest_running_repository_first {i : Usize} {j : Nat}
    (h : decide.may_start tickets i machine now = ok true)
    (hxi : tickets.val[i.val]!.exclusive = false) (hri : tickets.val[i.val]!.repo.isSome)
    (hc : candidate machine tickets.val (running machine tickets.val) j) (hj : j ≠ i.val)
    (hui : urgent now tickets.val[i.val]! = false) (huj : urgent now tickets.val[j]! = false) :
    repoLoad machine tickets.val tickets.val[i.val]! < repoLoad machine tickets.val tickets.val[j]! ∨
      (repoLoad machine tickets.val tickets.val[i.val]! = repoLoad machine tickets.val tickets.val[j]! ∧
        i.val < j) := by
  have si := (starts_of_ok h).mp rfl
  obtain ⟨r, hr⟩ := Option.isSome_iff_exists.mp hri
  simp only [starts, hxi, hr, Bool.false_eq_true, ite_false] at si
  have hb := si.2 j hc
  unfold before rank at hb
  simp only [hui, huj, Bool.false_eq_true, ite_false] at hb
  omega

end heavy_queue.spec

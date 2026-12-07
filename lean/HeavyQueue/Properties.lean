import HeavyQueue.Refine
open Aeneas Aeneas.Std Result

/-! The properties of heavy-queue's decision. `may_start_spec` (Refine.lean) says that
`decide.may_start`, the Rust function of src/decide.rs as Aeneas translates it, returns on every
index inside the queue (no overflow, no index out of bounds, no endless loop) and answers `true`
exactly when `starts` holds. The lemmas below are about `starts`, and `may_start_implies` turns
each into a statement about the code. The words (`running`, `lim`, `tierOf`, `loadOf`,
`hasRoom`, `kindFree`, `runKind`, `candidate`, `prioAllowed`, `before`) are defined in Spec.lean. -/

namespace heavy_queue.spec
open heavy_queue

/-- Any property of `starts` holds of a ticket `may_start` lets start. -/
theorem may_start_implies (tickets : Slice Ticket) (index machine : Usize) (now : Option U64)
    (last : Bool) (hi : index.val < tickets.length) (P : Prop)
    (hP : starts machine now last tickets.val index.val → P) :
    decide.may_start tickets index machine now last ⦃ b => b = true → P ⦄ := by
  refine WP.spec_mono (may_start_spec tickets index machine now last hi) ?_
  intro b hb hbt
  exact hP (hb.mp hbt)

section
variable {machine : Usize} {now : Option U64} {last : Bool} {ts : List Ticket}

/-- Shorthand for the candidates of one decision. -/
abbrev cands (machine : Usize) (now : Option U64) (last : Bool) (ts : List Ticket) (k : Nat) : Prop :=
  candidate machine now ts (running machine ts) (prioAllowed machine now ts (running machine ts) last) k

theorem starts_fair {i : Nat} (hs : starts machine now last ts i) (hx : ts[i]!.exclusive = false)
    {r : Usize} (hr : ts[i]!.repo = some r) :
    cands machine now last ts i ∧ ∀ k, cands machine now last ts k → before machine now ts i k := by
  simp only [starts, hx, hr, Bool.false_eq_true, ite_false] at hs
  exact hs

theorem tier_zero_iff (t : Ticket) : tierOf now t = 0 ↔ t.priority = true := by
  unfold tierOf
  cases t.priority <;> simp
  split <;> simp

/-! ## (1) Never past the limit -/

/-- An exclusive ticket starts only at the head of the queue. -/
theorem exclusive_only_at_head {i : Nat} (hs : starts machine now last ts i)
    (hx : ts[i]!.exclusive = true) : i = 0 := by
  simp only [starts, hx, ite_true] at hs
  exact hs

/-- No ticket starts while an exclusive ticket is ahead of it. -/
theorem never_passes_exclusive {i : Nat} (hs : starts machine now last ts i) :
    ∀ q < i, ts[q]!.exclusive = false := by
  intro q hq
  cases hx : ts[i]!.exclusive
  · cases hr : ts[i]!.repo with
    | none =>
      simp only [starts, hx, hr, Bool.false_eq_true, ite_false] at hs
      exact hs.2 q hq
    | some r =>
      exact (starts_fair hs hx hr).1.1.2.2.2.1 q (by scalar_tac)
  · have := exclusive_only_at_head hs hx
    scalar_tac

/-- A ticket that writes its repository starts only while fewer tickets run than its own limit
(at most the machine-wide one), and only if it has not started. -/
theorem within_limit {i : Nat} (hs : starts machine now last ts i) (hx : ts[i]!.exclusive = false)
    {r : Usize} (hr : ts[i]!.repo = some r) :
    running machine ts < lim machine ts[i]! ∧ lim machine ts[i]! ≤ machine.val ∧ ts[i]!.started = false := by
  have hc := (starts_fair hs hx hr).1.1
  refine ⟨hc.2.2.2.2.1, ?_, hc.2.1⟩
  unfold lim limOf
  split <;> scalar_tac

/-- 元帥 msg_cb335872c5c3. A ticket of a kind starts only while no running ticket is of that kind.
With `one_at_a_time`, one decision starts at most one ticket, so at most one of a kind runs. -/
theorem one_per_kind {i : Nat} (hs : starts machine now last ts i) (hx : ts[i]!.exclusive = false)
    {r : Usize} (hr : ts[i]!.repo = some r) {c : Usize} (hk : ts[i]!.kind = some c) :
    runKind machine ts c = 0 := by
  have hf := (starts_fair hs hx hr).1.1.2.2.2.2.2
  simp only [kindFree, hk] at hf
  exact hf

/-- An older copy's ticket starts only within its own limit by position. -/
theorem legacy_within_position {i : Nat} (hs : starts machine now last ts i)
    (hx : ts[i]!.exclusive = false) (hr : ts[i]!.repo = none) : i < lim machine ts[i]! := by
  simp only [starts, hx, hr, Bool.false_eq_true, ite_false] at hs
  exact hs.1

/-- At most one ticket that writes its repository may start at a time. -/
theorem one_at_a_time {i j : Nat} (hi : starts machine now last ts i) (hj : starts machine now last ts j)
    (hxi : ts[i]!.exclusive = false) {r : Usize} (hri : ts[i]!.repo = some r)
    (hxj : ts[j]!.exclusive = false) {s : Usize} (hrj : ts[j]!.repo = some s) : i = j := by
  have fi := starts_fair hi hxi hri
  have fj := starts_fair hj hxj hrj
  exact before_antisymm (fi.2 _ fj.1) (fj.2 _ fi.1)

/-- A priority ticket starts only when priority tickets may take a slot: fewer than
`machine - 1` run, and with one slot, not right after a priority start while a ticket that
waited AGED waits. -/
theorem priority_within_share {i : Nat} (hs : starts machine now last ts i) (hx : ts[i]!.exclusive = false)
    {r : Usize} (hr : ts[i]!.repo = some r) (hp : ts[i]!.priority = true) :
    prioAllowed machine now ts (running machine ts) last :=
  (starts_fair hs hx hr).1.2 ((tier_zero_iff _).mpr hp)

/-! ## (3) and (4) The order: tier, then repository load (queue order alone for tickets that
waited AGED), then queue position -/

/-- The ticket that starts comes no later than any candidate in (tier, load, position). -/
theorem least_key_first {i j : Nat} (hs : starts machine now last ts i) (hx : ts[i]!.exclusive = false)
    {r : Usize} (hr : ts[i]!.repo = some r) (hc : cands machine now last ts j) : before machine now ts i j :=
  (starts_fair hs hx hr).2 j hc

/-- Informal proof. A ticket `a` that waited AGED and has room is a candidate whatever the priority
share, since it is not a priority ticket. The ticket that starts comes no later than `a`, so its
tier is 0 (a priority ticket) or 1; in tier 1 the load is 0 for both, so it is ahead of `a` in the
queue. -/
theorem aged_passed_only_by_priority_or_older {i a : Nat} (hs : starts machine now last ts i)
    (hx : ts[i]!.exclusive = false) {r : Usize} (hr : ts[i]!.repo = some r)
    (ha : hasRoom machine ts (running machine ts) a) (hta : tierOf now ts[a]! = 1) (hne : a ≠ i) :
    ts[i]!.priority = true ∨ (tierOf now ts[i]! = 1 ∧ i < a) := by
  have hca : cands machine now last ts a := ⟨ha, fun h0 => by scalar_tac⟩
  have hb := least_key_first hs hx hr hca
  unfold before loadOf at hb
  rw [hta] at hb
  by_cases h0 : tierOf now ts[i]! = 0
  · exact Or.inl ((tier_zero_iff _).mp h0)
  · right
    have h1 : tierOf now ts[i]! = 1 := by scalar_tac
    rw [h1] at hb
    simp only [ite_true] at hb
    exact ⟨h1, by scalar_tac⟩

/-- 元帥 msg_0e210c9356a1. With two slots or more, while a ticket that is not a priority ticket
waits with room and none of them runs, the last free slot does not go to a priority ticket.
(Informal proof: then priority tickets may not take a slot, by the definition of `prioAllowed`.) -/
theorem last_slot_kept_for_others {i a : Nat} (hs : starts machine now last ts i)
    (hx : ts[i]!.exclusive = false) {r : Usize} (hr : ts[i]!.repo = some r) (hm : 2 ≤ machine.val)
    (hnone : othersRunning machine ts = 0) (ha : hasRoom machine ts (running machine ts) a)
    (hta : tierOf now ts[a]! ≠ 0) (hlast : machine.val ≤ running machine ts + 1) :
    ts[i]!.priority = false := by
  cases hp : ts[i]!.priority
  · rfl
  · have hal := priority_within_share hs hx hr hp
    simp only [prioAllowed, hm, ite_true] at hal
    rcases hal with h | h | h
    · exact absurd ⟨a, ha, by simp only [sought, Bool.false_eq_true, ite_false]; exact hta⟩ h
    · scalar_tac
    · scalar_tac

/-- With priority tickets at their share, the ticket that starts is not a priority ticket. -/
theorem no_priority_past_share {i : Nat} (hs : starts machine now last ts i) (hx : ts[i]!.exclusive = false)
    {r : Usize} (hr : ts[i]!.repo = some r) (hfull : ¬ prioAllowed machine now ts (running machine ts) last) :
    ts[i]!.priority = false := by
  cases hp : ts[i]!.priority
  · rfl
  · exact absurd (priority_within_share hs hx hr hp) hfull

end

/-! ## (2) A free slot is used -/

/-- The code's `allowed` is `prioAllowed`. -/
theorem allowed_iff {tickets : Slice Ticket} {machine run orun : Usize} {now : Option U64} {last ow aw al : Bool}
    (hrun : run.val = running machine tickets.val)
    (how : ow = true ↔ waitingFor machine now tickets.val run.val false)
    (haw : aw = true ↔ waitingFor machine now tickets.val run.val true)
    (horun : orun.val = othersRunning machine tickets.val)
    (hal : al = true ↔ (if 2 ≤ machine.val then ¬ (ow = true) ∨ 0 < orun.val ∨ run.val + 1 < machine.val
      else ¬ (last = true ∧ aw = true))) :
    (al = true) ↔ prioAllowed machine now tickets.val (running machine tickets.val) last := by
  rw [hal]
  unfold prioAllowed
  rw [← hrun, ← horun]
  split
  · rw [how]
  · rw [haw]

/-- Informal proof. Run the code's pieces on the queue: `chosen` returns the least candidate,
which exists when any candidate does, and `may_start` lets it start. The ticket that starts is a
candidate itself. -/
theorem some_candidate_starts (tickets : Slice Ticket) (machine : Usize) (now : Option U64) (last : Bool)
    {j : Nat} (hc : candidate machine now tickets.val (running machine tickets.val)
      (prioAllowed machine now tickets.val (running machine tickets.val) last) j) :
    ∃ i : Usize, i.val < tickets.length ∧
      candidate machine now tickets.val (running machine tickets.val)
        (prioAllowed machine now tickets.val (running machine tickets.val) last) i.val ∧
      decide.may_start tickets i machine now last ⦃ b => b = true ⦄ := by
  obtain ⟨run, hrun⟩ := WP.spec_exists (running_count_spec tickets machine)
  obtain ⟨ow, how⟩ := WP.spec_exists (waiting_spec tickets machine now run false)
  obtain ⟨aw, haw⟩ := WP.spec_exists (waiting_spec tickets machine now run true)
  obtain ⟨orun, horun⟩ := WP.spec_exists (others_running_spec tickets machine)
  -- A candidate has room, so fewer tickets run than the machine-wide limit.
  have hroom : run.val + 1 ≤ Usize.max := by
    have hl := hc.1.2.2.2.2.1
    have hlm : lim machine tickets.val[j]! ≤ machine.val := by
      unfold lim limOf
      split <;> scalar_tac
    rw [← hrun] at hl
    scalar_tac
  obtain ⟨al, hal⟩ := WP.spec_exists (priority_allowed_spec machine run orun last ow aw hroom)
  have hal' := allowed_iff hrun how haw horun hal
  obtain ⟨o, ho⟩ := WP.spec_exists (chosen_spec tickets machine now run al)
  rw [hrun] at ho
  cases o with
  | none =>
    exact absurd ((candidate_congr hal').mpr hc) (ho j)
  | some b =>
    obtain ⟨hcb, hmin⟩ := ho
    have hcb' := (candidate_congr hal').mp hcb
    have hbl : b.val < tickets.length := hcb'.1.1
    refine ⟨b, hbl, hcb', ?_⟩
    have hx : tickets.val[b.val]!.exclusive = false := hcb'.1.2.2.2.1 b.val (Nat.le_refl _)
    obtain ⟨r, hr⟩ := Option.isSome_iff_exists.mp hcb'.1.2.2.1
    have hs : starts machine now last tickets.val b.val := by
      simp only [starts, hx, hr, Bool.false_eq_true, ite_false]
      refine ⟨hcb', ?_⟩
      intro k hk
      exact hmin k ((candidate_congr hal').mpr hk)
    refine WP.spec_mono (may_start_spec tickets b machine now last hbl) ?_
    intro v hv
    exact hv.mpr hs

/-- 元帥 msg_cb335872c5c3. A ticket whose kind runs does not hold the queue: while one waits, a
ticket that is not a priority ticket and has room (of another kind, or of none) means some ticket
starts, and it is not the waiting one. (Informal proof: the ticket with room is a candidate
whatever the priority share; `some_candidate_starts` gives a candidate that starts, and the waiting
ticket is no candidate, since its kind is not free.) -/
theorem kind_does_not_block_others (tickets : Slice Ticket) (machine : Usize) (now : Option U64) (last : Bool)
    {a j : Nat} {c : Usize} (hka : tickets.val[a]!.kind = some c) (hbusy : 0 < runKind machine tickets.val c)
    (hj : hasRoom machine tickets.val (running machine tickets.val) j) (hpj : tickets.val[j]!.priority = false) :
    ∃ i : Usize, i.val < tickets.length ∧ i.val ≠ a ∧
      decide.may_start tickets i machine now last ⦃ b => b = true ⦄ := by
  have hcj : candidate machine now tickets.val (running machine tickets.val)
      (prioAllowed machine now tickets.val (running machine tickets.val) last) j :=
    ⟨hj, fun h0 => by rw [(tier_zero_iff _).mp h0] at hpj; exact absurd hpj Bool.true_ne_false⟩
  obtain ⟨i, hil, hci, hstart⟩ := some_candidate_starts tickets machine now last hcj
  refine ⟨i, hil, ?_, hstart⟩
  intro hia
  have hf := hci.1.2.2.2.2.2
  rw [hia] at hf
  simp only [kindFree, hka] at hf
  exact absurd hf (Nat.pos_iff_ne_zero.mp hbusy)

/-- An exclusive ticket at the head of the queue starts. -/
theorem head_exclusive_starts (tickets : Slice Ticket) (machine : Usize) (now : Option U64) (last : Bool)
    (h0 : 0 < tickets.length) (hx : tickets.val[0]!.exclusive = true) :
    decide.may_start tickets 0#usize machine now last ⦃ b => b = true ⦄ := by
  refine WP.spec_mono (may_start_spec tickets 0#usize machine now last (by simpa using h0)) ?_
  intro v hv
  apply hv.mpr
  have h0' : (0#usize).val = 0 := by simp
  rw [h0']
  simp only [starts, hx, ite_true]

end heavy_queue.spec

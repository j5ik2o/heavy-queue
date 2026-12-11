import HeavyQueue.Spec
open Aeneas Aeneas.Std Result

/-! What each function of the translated `decide` module computes, in the words of `Spec`.
The loops are translated with `-loops-to-rec`, so each loop is a recursive function, and its
lemma is proved by recursion on the positions left (`termination_by`). -/

namespace heavy_queue.spec
open heavy_queue

/-! ## Small functions -/

-- `limit`: the request when it is below the machine-wide limit, the machine-wide limit otherwise.
@[step]
theorem limit_spec (machine : Usize) (r : Option Usize) :
    decide.limit machine r ⦃ x => x.val = limOf machine r ⦄ := by
  unfold decide.limit limOf
  cases r with
  | none => simp
  | some a =>
    simp only
    split
    · simp; scalar_tac
    · simp; scalar_tac

-- `is_running`: started, or an older copy's ticket inside its own limit by position.
@[step]
theorem is_running_spec (t : Ticket) (p machine : Usize) :
    decide.is_running t p machine ⦃ b => b = isRunning machine p.val t ⦄ := by
  unfold decide.is_running isRunning lim
  by_cases hs : t.started
  · simp [hs]
  · cases hr : t.repo with
    | none =>
      simp only [hs, Bool.false_eq_true, ite_false]
      step with limit_spec as ⟨x, hx⟩
      simp [hx]
    | some _ => simp [hs]

-- The constant is 3600 * 2^22.
@[step]
theorem aged_ticks : decide.AGED_TICKS ⦃ x => x.val = AGED ⦄ := by
  unfold decide.AGED_TICKS decide.TICKS_PER_SECOND
  step*
  simp only [x_post, i_post, AGED, Nat.shiftLeft_eq]
  scalar_tac

-- `is_aged`: the owner ages the ticket, `now` is known and `enqueued + AGED ≤ now`.
@[step]
theorem is_aged_spec (t : Ticket) (now : Option U64) :
    decide.is_aged t now ⦃ b => b = aged now t ⦄ := by
  unfold decide.is_aged aged
  cases ha : t.ages <;> cases now <;> simp
  rename_i n
  split
  · step*
  · simp only [WP.spec_ok, false_eq_decide_iff, not_le]
    scalar_tac

theorem tier_priority_val : decide.TIER_PRIORITY.val = 0 := by
  unfold decide.TIER_PRIORITY
  rfl

theorem tier_aged_val : decide.TIER_AGED.val = 1 := by
  unfold decide.TIER_AGED
  rfl

theorem tier_other_val : decide.TIER_OTHER.val = 2 := by
  unfold decide.TIER_OTHER
  rfl

-- `tier`: 0 for priority, 1 for aged, 2 for the rest.
@[step]
theorem tier_spec (t : Ticket) (now : Option U64) :
    decide.tier t now ⦃ x => x.val = tierOf now t ⦄ := by
  unfold decide.tier tierOf
  split
  · rename_i hp
    simp [hp, tier_priority_val]
  · rename_i hp
    step with is_aged_spec as ⟨b, hb⟩
    split
    · rename_i hb'
      simp [hp, ← hb, hb', tier_aged_val]
    · rename_i hb'
      simp [hp, ← hb, hb', tier_other_val]

theorem get_bang (ts : List Ticket) (i : Nat) (h : i < ts.length) : ts[i]! = ts[i] := by
  simp [h]

/-! ## Counting loops -/

theorem runningFrom_at (machine : Usize) (ts : List Ticket) (p : Nat) (h : p < ts.length) :
    runningFrom machine ts p =
      (if isRunning machine p ts[p] then 1 else 0) + runningFrom machine ts (p + 1) := by
  rw [runningFrom]
  simp [h]

theorem runningFrom_end (machine : Usize) (ts : List Ticket) (p : Nat) (h : ts.length ≤ p) :
    runningFrom machine ts p = 0 := by
  rw [runningFrom]
  simp only [show ¬ p < ts.length by scalar_tac, ↓reduceDIte]

/- `running_count_loop`: a call at `position` adds the mark of that ticket to `count` and goes on
from `position + 1`; at the end it returns `count`. So it returns `count` plus the marks from
`position` on. `count ≤ position < length` keeps the additions from overflowing. -/
theorem running_count_loop_spec (tickets : Slice Ticket) (machine count position : Usize)
    (hp : position.val ≤ tickets.length) (hc : count.val ≤ position.val) :
    decide.running_count_loop tickets machine count position
      ⦃ r => r.val = count.val + runningFrom machine tickets.val position.val ⦄ := by
  unfold decide.running_count_loop
  dsimp only
  split
  · have hql : position.val < tickets.length := by scalar_tac
    have hrun := runningFrom_at machine tickets.val position.val hql
    step with Slice.index_usize_spec as ⟨t, ht⟩
    step with is_running_spec as ⟨b, hb⟩
    rw [← ht, ← hb] at hrun
    split
    · rename_i htrue
      simp only [htrue, ite_true] at hrun
      step*
    · rename_i hfalse
      simp only [Bool.not_eq_true] at hfalse
      simp only [hfalse, Bool.false_eq_true, ite_false] at hrun
      step*
  · rw [runningFrom_end _ _ _ (by scalar_tac)]
    simp
termination_by tickets.length - position.val
decreasing_by all_goals scalar_tac

@[step]
theorem running_count_spec (tickets : Slice Ticket) (machine : Usize) :
    decide.running_count tickets machine ⦃ r => r.val = running machine tickets.val ⦄ := by
  unfold decide.running_count running
  refine WP.spec_mono (running_count_loop_spec tickets machine 0#usize 0#usize (by simp) (by simp)) ?_
  intro r hr
  simpa using hr

theorem runInFrom_at (machine : Usize) (ts : List Ticket) (r : Usize) (p : Nat) (h : p < ts.length) :
    runInFrom machine ts r p =
      (if isRunning machine p ts[p] && inRepo r ts[p] then 1 else 0) + runInFrom machine ts r (p + 1) := by
  rw [runInFrom]
  simp [h]

theorem runInFrom_end (machine : Usize) (ts : List Ticket) (r : Usize) (p : Nat) (h : ts.length ≤ p) :
    runInFrom machine ts r p = 0 := by
  rw [runInFrom]
  simp only [show ¬ p < ts.length by scalar_tac, ↓reduceDIte]

/- `running_in_repo_loop`: as `running_count_loop`, counting only the running tickets whose
repository is `repo`. -/
theorem running_in_repo_loop_spec (tickets : Slice Ticket) (machine repo count position : Usize)
    (hp : position.val ≤ tickets.length) (hc : count.val ≤ position.val) :
    decide.running_in_repo_loop tickets machine repo count position
      ⦃ r => r.val = count.val + runInFrom machine tickets.val repo position.val ⦄ := by
  unfold decide.running_in_repo_loop
  dsimp only
  split
  · have hql : position.val < tickets.length := by scalar_tac
    have hrun := runInFrom_at machine tickets.val repo position.val hql
    step with Slice.index_usize_spec as ⟨t, ht⟩
    step with is_running_spec as ⟨b, hb⟩
    rw [← ht, ← hb] at hrun
    -- The new count is `count` plus the mark, whichever branch computes it.
    have hstep : (if b = true then
        (match t.repo with
          | none => ok count
          | some other => if other = repo then count + 1#usize else ok count)
        else ok count) ⦃ c => c.val = count.val + (if b && inRepo repo t then 1 else 0) ⦄ := by
      split
      · rename_i htrue
        cases hr : t.repo with
        | none => simp [htrue, inRepo, hr]
        | some other =>
          simp only
          split
          · rename_i hother
            step*
            simp [htrue, inRepo, hr, hother]
            scalar_tac
          · rename_i hother
            simp [htrue, inRepo, hr, hother]
      · rename_i hfalse
        simp only [Bool.not_eq_true] at hfalse
        simp [hfalse]
    step with hstep as ⟨count1, hcount1⟩
    -- The mark is 0 or 1; past this point only that matters.
    have hm : (if (b && inRepo repo t) = true then 1 else 0) ≤ 1 := by split <;> simp
    generalize (if (b && inRepo repo t) = true then 1 else 0) = m at hrun hcount1 hm
    step*
  · rw [runInFrom_end _ _ _ _ (by scalar_tac)]
    simp
termination_by tickets.length - position.val
decreasing_by all_goals scalar_tac

@[step]
theorem running_in_repo_spec (tickets : Slice Ticket) (machine repo : Usize) :
    decide.running_in_repo tickets machine repo ⦃ r => r.val = runIn machine tickets.val repo ⦄ := by
  unfold decide.running_in_repo runIn
  refine WP.spec_mono
    (running_in_repo_loop_spec tickets machine repo 0#usize 0#usize (by simp) (by simp)) ?_
  intro r hr
  simpa using hr

theorem runOthersInFrom_at (machine : Usize) (ts : List Ticket) (r : Usize) (p : Nat) (h : p < ts.length) :
    runOthersInFrom machine ts r p =
      (if isRunning machine p ts[p] && !ts[p].priority && inRepo r ts[p] then 1 else 0) +
        runOthersInFrom machine ts r (p + 1) := by
  rw [runOthersInFrom]
  simp [h]

theorem runOthersInFrom_end (machine : Usize) (ts : List Ticket) (r : Usize) (p : Nat) (h : ts.length ≤ p) :
    runOthersInFrom machine ts r p = 0 := by
  rw [runOthersInFrom]
  simp only [show ¬ p < ts.length by scalar_tac, ↓reduceDIte]

/- `running_others_in_repo_loop`: as `running_in_repo_loop`, skipping priority tickets. -/
theorem running_others_in_repo_loop_spec (tickets : Slice Ticket) (machine repo count position : Usize)
    (hp : position.val ≤ tickets.length) (hc : count.val ≤ position.val) :
    decide.running_others_in_repo_loop tickets machine repo count position
      ⦃ r => r.val = count.val + runOthersInFrom machine tickets.val repo position.val ⦄ := by
  unfold decide.running_others_in_repo_loop
  dsimp only
  split
  · have hql : position.val < tickets.length := by scalar_tac
    have hrun := runOthersInFrom_at machine tickets.val repo position.val hql
    step with Slice.index_usize_spec as ⟨t, ht⟩
    step with is_running_spec as ⟨b, hb⟩
    rw [← ht, ← hb] at hrun
    have hstep : (if b = true then
        (if t.priority = true then ok count else
          (match t.repo with
            | none => ok count
            | some other => if other = repo then count + 1#usize else ok count))
        else ok count) ⦃ c => c.val = count.val + (if b && !t.priority && inRepo repo t then 1 else 0) ⦄ := by
      split
      · rename_i htrue
        split
        · rename_i hpt
          simp [htrue, hpt]
        · rename_i hpt
          cases hr : t.repo with
          | none => simp [htrue, hpt, inRepo, hr]
          | some other =>
            simp only
            split
            · rename_i hother
              step*
              simp [htrue, hpt, inRepo, hr, hother]
              scalar_tac
            · rename_i hother
              simp [htrue, hpt, inRepo, hr, hother]
      · rename_i hfalse
        simp only [Bool.not_eq_true] at hfalse
        simp [hfalse]
    step with hstep as ⟨count1, hcount1⟩
    have hm : (if (b && !t.priority && inRepo repo t) = true then 1 else 0) ≤ 1 := by split <;> simp
    generalize (if (b && !t.priority && inRepo repo t) = true then 1 else 0) = m at hrun hcount1 hm
    step*
  · rw [runOthersInFrom_end _ _ _ _ (by scalar_tac)]
    simp
termination_by tickets.length - position.val
decreasing_by all_goals scalar_tac

@[step]
theorem running_others_in_repo_spec (tickets : Slice Ticket) (machine repo : Usize) :
    decide.running_others_in_repo tickets machine repo ⦃ r => r.val = runOthersIn machine tickets.val repo ⦄ := by
  unfold decide.running_others_in_repo runOthersIn
  refine WP.spec_mono
    (running_others_in_repo_loop_spec tickets machine repo 0#usize 0#usize (by simp) (by simp)) ?_
  intro r hr
  simpa using hr

theorem kindFrom_at (machine : Usize) (ts : List Ticket) (c : Usize) (p : Nat) (h : p < ts.length) :
    kindFrom machine ts c p =
      (if isRunning machine p ts[p] && inKind c ts[p] then 1 else 0) + kindFrom machine ts c (p + 1) := by
  rw [kindFrom]
  simp [h]

theorem kindFrom_end (machine : Usize) (ts : List Ticket) (c : Usize) (p : Nat) (h : ts.length ≤ p) :
    kindFrom machine ts c p = 0 := by
  rw [kindFrom]
  simp only [show ¬ p < ts.length by scalar_tac, ↓reduceDIte]

/- `running_of_kind_loop`: as `running_in_repo_loop`, counting the running tickets of kind `kind`. -/
theorem running_of_kind_loop_spec (tickets : Slice Ticket) (machine kind count position : Usize)
    (hp : position.val ≤ tickets.length) (hc : count.val ≤ position.val) :
    decide.running_of_kind_loop tickets machine kind count position
      ⦃ r => r.val = count.val + kindFrom machine tickets.val kind position.val ⦄ := by
  unfold decide.running_of_kind_loop
  dsimp only
  split
  · have hql : position.val < tickets.length := by scalar_tac
    have hrun := kindFrom_at machine tickets.val kind position.val hql
    step with Slice.index_usize_spec as ⟨t, ht⟩
    step with is_running_spec as ⟨b, hb⟩
    rw [← ht, ← hb] at hrun
    have hstep : (if b = true then
        (match t.kind with
          | none => ok count
          | some other => if other = kind then count + 1#usize else ok count)
        else ok count) ⦃ c => c.val = count.val + (if b && inKind kind t then 1 else 0) ⦄ := by
      split
      · rename_i htrue
        cases hk : t.kind with
        | none => simp [htrue, inKind, hk]
        | some other =>
          simp only
          split
          · rename_i hother
            step*
            simp [htrue, inKind, hk, hother]
            scalar_tac
          · rename_i hother
            simp [htrue, inKind, hk, hother]
      · rename_i hfalse
        simp only [Bool.not_eq_true] at hfalse
        simp [hfalse]
    step with hstep as ⟨count1, hcount1⟩
    have hm : (if (b && inKind kind t) = true then 1 else 0) ≤ 1 := by split <;> simp
    generalize (if (b && inKind kind t) = true then 1 else 0) = m at hrun hcount1 hm
    step*
  · rw [kindFrom_end _ _ _ _ (by scalar_tac)]
    simp
termination_by tickets.length - position.val
decreasing_by all_goals scalar_tac

@[step]
theorem running_of_kind_spec (tickets : Slice Ticket) (machine kind : Usize) :
    decide.running_of_kind tickets machine kind ⦃ r => r.val = runKind machine tickets.val kind ⦄ := by
  unfold decide.running_of_kind runKind
  refine WP.spec_mono
    (running_of_kind_loop_spec tickets machine kind 0#usize 0#usize (by simp) (by simp)) ?_
  intro r hr
  simpa using hr

-- `kind_free`: no kind, or no running ticket of the kind.
@[step]
theorem kind_free_spec (tickets : Slice Ticket) (machine : Usize) (t : Ticket) :
    decide.kind_free tickets machine t ⦃ b => b = true ↔ kindFree machine tickets.val t ⦄ := by
  unfold decide.kind_free kindFree
  cases hk : t.kind with
  | none => simp
  | some c =>
    simp only
    step with running_of_kind_spec as ⟨n, hn⟩
    simp only [WP.spec_ok, decide_eq_true_eq]
    rw [← hn]
    constructor
    · intro h
      rw [h]
      rfl
    · intro h
      scalar_tac

/-! ## `exclusive_before` -/

theorem no_exclusive_succ {ts : List Ticket} {q : Nat} (hno : ∀ r < q, ts[r]!.exclusive = false)
    (hx : ts[q]!.exclusive = false) : ∀ r < q + 1, ts[r]!.exclusive = false := by
  intro r hr
  rcases Nat.lt_or_ge r q with h | h
  · exact hno r h
  · have : r = q := by scalar_tac
    subst this
    exact hx

/- `exclusive_before_loop`: it answers true at the first exclusive ticket before `index`, and
false at `index`. With no exclusive ticket before `position`, true means some ticket before
`index` is exclusive. -/
theorem exclusive_before_loop_spec (tickets : Slice Ticket) (index position : Usize)
    (hi : index.val ≤ tickets.length) (hp : position.val ≤ index.val)
    (hno : ∀ q < position.val, tickets.val[q]!.exclusive = false) :
    decide.exclusive_before_loop tickets index position
      ⦃ b => b = true ↔ ∃ q < index.val, tickets.val[q]!.exclusive = true ⦄ := by
  unfold decide.exclusive_before_loop
  split
  · have hql : position.val < tickets.length := by scalar_tac
    step with Slice.index_usize_spec as ⟨t, ht⟩
    have hget : tickets.val[position.val]! = t := by rw [get_bang _ _ hql, ht]
    split
    · rename_i hx
      simp only [WP.spec_ok, true_iff]
      refine ⟨position.val, by scalar_tac, ?_⟩
      rw [hget]
      exact hx
    · rename_i hx
      have hx' : tickets.val[position.val]!.exclusive = false := by rw [hget]; simpa using hx
      have hno' := no_exclusive_succ hno hx'
      step*
  · simp only [WP.spec_ok, Bool.false_eq_true, false_iff, not_exists, not_and]
    intro q hq hqx
    rw [hno q (by scalar_tac)] at hqx
    exact Bool.false_ne_true hqx
termination_by index.val - position.val
decreasing_by all_goals scalar_tac

@[step]
theorem exclusive_before_spec (tickets : Slice Ticket) (index : Usize) (hi : index.val ≤ tickets.length) :
    decide.exclusive_before tickets index
      ⦃ b => b = true ↔ ∃ q < index.val, tickets.val[q]!.exclusive = true ⦄ := by
  unfold decide.exclusive_before
  exact exclusive_before_loop_spec tickets index 0#usize hi (by simp) (by simp)

/-! ## Priority tickets running, and tickets that waited AGED with room -/

theorem othersFrom_at (machine : Usize) (ts : List Ticket) (p : Nat) (h : p < ts.length) :
    othersFrom machine ts p =
      (if isRunning machine p ts[p] && !ts[p].priority then 1 else 0) + othersFrom machine ts (p + 1) := by
  rw [othersFrom]
  simp [h]

theorem othersFrom_end (machine : Usize) (ts : List Ticket) (p : Nat) (h : ts.length ≤ p) :
    othersFrom machine ts p = 0 := by
  rw [othersFrom]
  simp only [show ¬ p < ts.length by scalar_tac, ↓reduceDIte]

/- `others_running_loop`: as `running_count_loop`, counting only running tickets that are not
priority tickets. -/
theorem others_running_loop_spec (tickets : Slice Ticket) (machine count position : Usize)
    (hp : position.val ≤ tickets.length) (hc : count.val ≤ position.val) :
    decide.others_running_loop tickets machine count position
      ⦃ r => r.val = count.val + othersFrom machine tickets.val position.val ⦄ := by
  unfold decide.others_running_loop
  dsimp only
  split
  · have hql : position.val < tickets.length := by scalar_tac
    have hrun := othersFrom_at machine tickets.val position.val hql
    step with Slice.index_usize_spec as ⟨t, ht⟩
    step with is_running_spec as ⟨b, hb⟩
    rw [← ht, ← hb] at hrun
    have hstep : (if b = true then (if t.priority = true then ok count else count + 1#usize) else ok count)
        ⦃ c => c.val = count.val + (if b && !t.priority then 1 else 0) ⦄ := by
      split
      · rename_i hbt
        split
        · rename_i hpt
          simp [hbt, hpt]
        · rename_i hpt
          step*
      · rename_i hbf
        simp only [Bool.not_eq_true] at hbf
        simp [hbf]
    step with hstep as ⟨count1, hcount1⟩
    have hm : (if (b && !t.priority) = true then 1 else 0) ≤ 1 := by split <;> simp
    generalize (if (b && !t.priority) = true then 1 else 0) = m at hrun hcount1 hm
    step*
  · rw [othersFrom_end _ _ _ (by scalar_tac)]
    simp
termination_by tickets.length - position.val
decreasing_by all_goals scalar_tac

@[step]
theorem others_running_spec (tickets : Slice Ticket) (machine : Usize) :
    decide.others_running tickets machine ⦃ r => r.val = othersRunning machine tickets.val ⦄ := by
  unfold decide.others_running othersRunning
  refine WP.spec_mono (others_running_loop_spec tickets machine 0#usize 0#usize (by simp) (by simp)) ?_
  intro r hr
  simpa using hr

-- `has_room`: waiting, room under its own limit, a repository, and a free kind.
@[step]
theorem has_room_spec (tickets : Slice Ticket) (t : Ticket) (machine running : Usize) :
    decide.has_room tickets t machine running
      ⦃ b => b = true ↔ (t.started = false ∧ running.val < lim machine t ∧ t.repo.isSome ∧
        kindFree machine tickets.val t) ⦄ := by
  unfold decide.has_room
  split
  · rename_i hs
    simp [hs]
  · rename_i hs
    step with limit_spec as ⟨l, hl⟩
    have hl' : l.val = lim machine t := hl
    split
    · rename_i hge
      simp only [WP.spec_ok, Bool.false_eq_true, false_iff, not_and]
      intro _ hlt
      scalar_tac
    · rename_i hlt
      have hroom : running.val < lim machine t := by scalar_tac
      cases hr : t.repo with
      | none => simp [hs, hroom]
      | some r =>
        simp only
        refine WP.spec_mono (kind_free_spec tickets machine t) ?_
        intro b hb
        simp [hs, hroom, hb]

theorem hasRoom_at {machine : Usize} {ts : List Ticket} {run q : Nat}
    (hno : ∀ r < q, ts[r]!.exclusive = false) (hx : ts[q]!.exclusive = false) (hql : q < ts.length) :
    hasRoom machine ts run q ↔ (ts[q]!.started = false ∧ run < lim machine ts[q]! ∧ ts[q]!.repo.isSome ∧
      kindFree machine ts ts[q]!) := by
  unfold hasRoom
  constructor
  · rintro ⟨_, hs, hr, _, hl, hk⟩
    exact ⟨hs, hl, hr, hk⟩
  · rintro ⟨hs, hl, hr, hk⟩
    refine ⟨hql, hs, hr, ?_, hl, hk⟩
    intro r hr'
    exact no_exclusive_succ hno hx r (by scalar_tac)

theorem hasRoom_before_exclusive {machine : Usize} {ts : List Ticket} {run k q : Nat}
    (hk : hasRoom machine ts run k) (hx : ts[q]!.exclusive = true) : k < q := by
  rcases Nat.lt_or_ge k q with h | h
  · exact h
  · have := hk.2.2.2.1 q h
    rw [this] at hx
    exact absurd hx Bool.false_ne_true

-- `sought`: the tier of tickets that waited AGED, or every tier but priority.
@[step]
theorem sought_spec (lv : Usize) (agedOnly : Bool) :
    decide.sought lv agedOnly ⦃ b => b = true ↔ sought agedOnly lv.val ⦄ := by
  unfold decide.sought sought
  have h0 := tier_priority_val
  have h1 := tier_aged_val
  cases agedOnly
  · simp only [Bool.false_eq_true, ite_false, WP.spec_ok, bne_iff_ne, ne_eq]
    constructor
    · intro h h'
      apply h
      scalar_tac
    · intro h h'
      apply h
      rw [h', h0]
  · simp only [ite_true, WP.spec_ok, decide_eq_true_eq]
    constructor
    · intro h
      rw [h, h1]
    · intro h
      scalar_tac

/- `waiting_loop`: it answers true at the first sought ticket with room, and false at an exclusive
ticket or the end. With none such before `position`, true means one exists. -/
theorem waiting_loop_spec (tickets : Slice Ticket) (machine : Usize) (now : Option U64)
    (running : Usize) (agedOnly : Bool) (position : Usize) (hp : position.val ≤ tickets.length)
    (hno : ∀ q < position.val, tickets.val[q]!.exclusive = false)
    (hnone : ∀ q < position.val,
      ¬ (hasRoom machine tickets.val running.val q ∧ sought agedOnly (tierOf now tickets.val[q]!))) :
    decide.waiting_loop tickets machine now running agedOnly position
      ⦃ b => b = true ↔ waitingFor machine now tickets.val running.val agedOnly ⦄ := by
  unfold decide.waiting_loop
  dsimp only
  split
  · have hql : position.val < tickets.length := by scalar_tac
    step with Slice.index_usize_spec as ⟨t, ht⟩
    have hget : tickets.val[position.val]! = t := by rw [get_bang _ _ hql, ht]
    split
    · rename_i hx
      have hx' : tickets.val[position.val]!.exclusive = true := by rw [hget]; exact hx
      simp only [WP.spec_ok, Bool.false_eq_true, false_iff]
      rintro ⟨k, hk, htk⟩
      exact hnone k (hasRoom_before_exclusive hk hx') ⟨hk, htk⟩
    · rename_i hx
      have hx' : tickets.val[position.val]!.exclusive = false := by rw [hget]; simpa using hx
      have hroom := hasRoom_at (machine := machine) (run := running.val) hno hx' hql
      rw [hget] at hroom
      have hno' := no_exclusive_succ hno hx'
      step with has_room_spec as ⟨b, hb⟩
      split
      · rename_i hbt
        step with tier_spec as ⟨lv, hlv⟩
        step with sought_spec as ⟨so, hso⟩
        split
        · rename_i heq
          simp only [WP.spec_ok, true_iff]
          refine ⟨position.val, hroom.mpr (hb.mp hbt), ?_⟩
          rw [hget, ← hlv]
          exact hso.mp heq
        · rename_i hne
          have hnone' : ∀ q < position.val + 1,
              ¬ (hasRoom machine tickets.val running.val q ∧ sought agedOnly (tierOf now tickets.val[q]!)) := by
            intro q hq
            rcases Nat.lt_or_ge q position.val with h | h
            · exact hnone q h
            · have : q = position.val := by scalar_tac
              subst this
              rintro ⟨_, htq⟩
              apply hne
              rw [hget, ← hlv] at htq
              exact hso.mpr htq
          step*
          intro q hq
          exact hnone' q (by scalar_tac)
      · rename_i hbf
        have hnone' : ∀ q < position.val + 1,
            ¬ (hasRoom machine tickets.val running.val q ∧ sought agedOnly (tierOf now tickets.val[q]!)) := by
          intro q hq
          rcases Nat.lt_or_ge q position.val with h | h
          · exact hnone q h
          · have : q = position.val := by scalar_tac
            subst this
            rintro ⟨hq', _⟩
            exact hbf (hb.mpr (hroom.mp hq'))
        step*
        intro q hq
        exact hnone' q (by scalar_tac)
  · simp only [WP.spec_ok, Bool.false_eq_true, false_iff]
    rintro ⟨k, hk, htk⟩
    exact hnone k (by have := hk.1; scalar_tac) ⟨hk, htk⟩
termination_by tickets.length - position.val
decreasing_by all_goals scalar_tac

@[step]
theorem waiting_spec (tickets : Slice Ticket) (machine : Usize) (now : Option U64) (running : Usize)
    (agedOnly : Bool) :
    decide.waiting tickets machine now running agedOnly
      ⦃ b => b = true ↔ waitingFor machine now tickets.val running.val agedOnly ⦄ := by
  unfold decide.waiting
  exact waiting_loop_spec tickets machine now running agedOnly 0#usize (by simp) (by simp) (by simp)

-- `priority_allowed`: with two slots or more, unless another ticket waits with none of them running
-- and only one slot is left; with one slot, turns with tickets that waited AGED.
@[step]
theorem priority_allowed_spec (machine running others : Usize) (last ow aw : Bool)
    (hr : running.val + 1 ≤ Usize.max) :
    decide.priority_allowed machine running others last ow aw
      ⦃ b => b = true ↔ (if 2 ≤ machine.val then ¬ (ow = true) ∨ 0 < others.val ∨ running.val + 1 < machine.val
        else ¬ (last = true ∧ aw = true)) ⦄ := by
  unfold decide.priority_allowed
  split
  · rename_i hm
    have h2 : 2 ≤ machine.val := by scalar_tac
    simp only [h2, ite_true]
    cases ow
    · simp
    · simp only [ite_true, not_true_eq_false, false_or]
      split
      · rename_i ho
        simp only [WP.spec_ok, true_iff]
        left
        scalar_tac
      · rename_i ho
        step*
  · rename_i hm
    have h2 : ¬ 2 ≤ machine.val := by scalar_tac
    cases last <;> cases aw <;> simp [h2]

-- `eligible`: a priority ticket competes only when `allowed`.
@[step]
theorem eligible_spec (lv : Usize) (allowed : Bool) :
    decide.eligible lv allowed ⦃ b => b = true ↔ (lv.val = 0 → allowed = true) ⦄ := by
  unfold decide.eligible
  have h0 := tier_priority_val
  split
  · rename_i h
    have : lv.val = 0 := by rw [h, h0]
    simp [this]
  · rename_i h
    have : lv.val ≠ 0 := by
      intro h'
      apply h
      scalar_tac
    simp [this]

-- `load`: zero in the aged tier, the repository's running tickets in the priority tier, and those
-- of them that are not priority tickets in the last tier.
@[step]
theorem load_spec (tickets : Slice Ticket) (machine lv repo : Usize) :
    decide.load tickets machine lv repo
      ⦃ x => x.val = if lv.val = 1 then 0 else if lv.val = 0 then runIn machine tickets.val repo
        else runOthersIn machine tickets.val repo ⦄ := by
  unfold decide.load
  have h1 := tier_aged_val
  have h0 := tier_priority_val
  split
  · rename_i h
    have : lv.val = 1 := by rw [h, h1]
    simp [this]
  · rename_i h
    have hn1 : lv.val ≠ 1 := by
      intro h'
      apply h
      scalar_tac
    split
    · rename_i h'
      have hz : lv.val = 0 := by rw [h', h0]
      refine WP.spec_mono (running_in_repo_spec tickets machine repo) ?_
      intro x hx
      simp [hz, hx]
    · rename_i h'
      have hn0 : lv.val ≠ 0 := by
        intro h''
        apply h'
        scalar_tac
      refine WP.spec_mono (running_others_in_repo_spec tickets machine repo) ?_
      intro x hx
      simp [hn0, hx]

/-! ## The loop of `chosen`

Informal proof. The loop walks the queue and keeps the best candidate so far: the least in
(tier, load, position). It stops at the first exclusive ticket, past which no ticket has room, or
at the end. The invariant `ChosenInv` says that no exclusive ticket was passed, and that the kept
ticket (if any) is a candidate whose tier and load are the kept pair and that comes no later than
every candidate seen. Each step skips the ticket (`inv_skip`), takes it when its pair is smaller
(`inv_take`), or keeps the best (`inv_keep`). -/

def ChosenInv (machine : Usize) (now : Option U64) (ts : List Ticket) (run : Nat) (allowed : Bool)
    (best : Option Usize) (bt bl : Usize) (q : Nat) : Prop :=
  q ≤ ts.length ∧ (∀ r < q, ts[r]!.exclusive = false) ∧
  match best with
  | none => ∀ k < q, ¬ candidate machine now ts run (allowed = true) k
  | some b => b.val < q ∧ candidate machine now ts run (allowed = true) b.val ∧
      tierOf now ts[b.val]! = bt.val ∧ loadOf machine now ts b.val = bl.val ∧
      ∀ k < q, candidate machine now ts run (allowed = true) k → before machine now ts b.val k

def ChosenPost (machine : Usize) (now : Option U64) (ts : List Ticket) (run : Nat) (allowed : Bool)
    (o : Option Usize) : Prop :=
  match o with
  | none => ∀ k, ¬ candidate machine now ts run (allowed = true) k
  | some b => candidate machine now ts run (allowed = true) b.val ∧
      ∀ k, candidate machine now ts run (allowed = true) k → before machine now ts b.val k

section
variable {machine : Usize} {now : Option U64} {ts : List Ticket} {run : Nat} {allowed : Bool}

theorem inv_skip {best : Option Usize} {bt bl : Usize} {q : Nat}
    (hinv : ChosenInv machine now ts run allowed best bt bl q) (hql : q < ts.length)
    (hx : ts[q]!.exclusive = false) (hnc : ¬ candidate machine now ts run (allowed = true) q) :
    ChosenInv machine now ts run allowed best bt bl (q + 1) := by
  obtain ⟨_, hno, hb⟩ := hinv
  refine ⟨by scalar_tac, no_exclusive_succ hno hx, ?_⟩
  cases best with
  | none =>
    intro k hk hc
    rcases Nat.lt_or_ge k q with h | h
    · exact hb k h hc
    · have : k = q := by scalar_tac
      subst this
      exact hnc hc
  | some b =>
    obtain ⟨hbq, hcb, htb, hlb, hmin⟩ := hb
    refine ⟨by scalar_tac, hcb, htb, hlb, ?_⟩
    intro k hk hc
    rcases Nat.lt_or_ge k q with h | h
    · exact hmin k h hc
    · have : k = q := by scalar_tac
      subst this
      exact absurd hc hnc

theorem inv_take {best : Option Usize} {bt bl lv c : Usize} {q : Nat}
    (hinv : ChosenInv machine now ts run allowed best bt bl q) (hql : q < ts.length)
    (hx : ts[q]!.exclusive = false) (hc : candidate machine now ts run (allowed = true) q)
    (htq : tierOf now ts[q]! = lv.val) (hlq : loadOf machine now ts q = c.val)
    (hbetter : ∀ b, best = some b → lv.val < bt.val ∨ (lv.val = bt.val ∧ c.val < bl.val))
    (p : Usize) (hp : p.val = q) :
    ChosenInv machine now ts run allowed (some p) lv c (q + 1) := by
  obtain ⟨_, hno, hb⟩ := hinv
  refine ⟨by scalar_tac, no_exclusive_succ hno hx, by scalar_tac, ?_, ?_, ?_, ?_⟩
  · rw [hp]
    exact hc
  · rw [hp]
    exact htq
  · rw [hp]
    exact hlq
  · intro k hk hck
    rw [hp]
    rcases Nat.lt_or_ge k q with h | h
    · cases best with
      | none => exact absurd hck (hb k h)
      | some b =>
        have hlt := hbetter b rfl
        obtain ⟨_, _, htb, hlb, hmin⟩ := hb
        have hbk := hmin k h hck
        unfold before at hbk ⊢
        scalar_tac
    · have : k = q := by scalar_tac
      subst this
      unfold before
      scalar_tac

theorem inv_keep {b : Usize} {bt bl lv c : Usize} {q : Nat}
    (hinv : ChosenInv machine now ts run allowed (some b) bt bl q) (hql : q < ts.length)
    (hx : ts[q]!.exclusive = false)
    (htq : tierOf now ts[q]! = lv.val) (hlq : loadOf machine now ts q = c.val)
    (hworse : ¬ (lv.val < bt.val ∨ (lv.val = bt.val ∧ c.val < bl.val))) :
    ChosenInv machine now ts run allowed (some b) bt bl (q + 1) := by
  obtain ⟨_, hno, hbq, hcb, htb, hlb, hmin⟩ := hinv
  refine ⟨by scalar_tac, no_exclusive_succ hno hx, by scalar_tac, hcb, htb, hlb, ?_⟩
  intro k hk hck
  rcases Nat.lt_or_ge k q with h | h
  · exact hmin k h hck
  · have : k = q := by scalar_tac
    subst this
    unfold before
    scalar_tac

theorem post_at_exclusive {best : Option Usize} {bt bl : Usize} {q : Nat}
    (hinv : ChosenInv machine now ts run allowed best bt bl q)
    (hx : ts[q]!.exclusive = true) : ChosenPost machine now ts run allowed best := by
  obtain ⟨_, _, hb⟩ := hinv
  cases best with
  | none => exact fun k hc => hb k (hasRoom_before_exclusive hc.1 hx) hc
  | some b =>
    obtain ⟨_, hcb, _, _, hmin⟩ := hb
    exact ⟨hcb, fun k hc => hmin k (hasRoom_before_exclusive hc.1 hx) hc⟩

theorem post_at_end {best : Option Usize} {bt bl : Usize} {q : Nat}
    (hinv : ChosenInv machine now ts run allowed best bt bl q)
    (hq : ts.length ≤ q) : ChosenPost machine now ts run allowed best := by
  obtain ⟨_, _, hb⟩ := hinv
  cases best with
  | none => exact fun k hc => hb k (by have := hc.1.1; scalar_tac) hc
  | some b =>
    obtain ⟨_, hcb, _, _, hmin⟩ := hb
    exact ⟨hcb, fun k hc => hmin k (by have := hc.1.1; scalar_tac) hc⟩

end

/- One step of `chosen_loop` for a ticket `q` with room: it competes when `eligible`, and is taken
when its (tier, load) is less than the kept pair. -/
theorem chosen_update_spec (tickets : Slice Ticket) (machine : Usize) (now : Option U64)
    (running : Usize) (allowed : Bool) (best : Option Usize) (bt bl q : Usize) (t : Ticket) (r : Usize)
    (ht : tickets.val[q.val]! = t) (hrepo : t.repo = some r)
    (hinv : ChosenInv machine now tickets.val running.val allowed best bt bl q.val)
    (hql : q.val < tickets.length) (hx : t.exclusive = false)
    (hroom : hasRoom machine tickets.val running.val q.val) :
    (do
      let level ← decide.tier t now
      let b ← decide.eligible level allowed
      if b = true then do
        let count ← decide.load tickets machine level r
        let better ←
          match best with
          | none => ok true
          | some _ =>
            if level < bt then ok true
            else if level = bt then ok (decide (count < bl)) else ok false
        if better = true then ok (some q, level, count) else ok (best, bt, bl)
      else ok (best, bt, bl))
    ⦃ s => ChosenInv machine now tickets.val running.val allowed s.1 s.2.1 s.2.2 (q.val + 1) ⦄ := by
  have hx' : tickets.val[q.val]!.exclusive = false := by rw [ht]; exact hx
  step with tier_spec as ⟨lv, hlv⟩
  have htq : tierOf now tickets.val[q.val]! = lv.val := by rw [ht, hlv]
  step with eligible_spec as ⟨e, he⟩
  split
  · rename_i het
    have hc : candidate machine now tickets.val running.val (allowed = true) q.val :=
      ⟨hroom, fun h0 => he.mp het (by rw [← htq]; exact h0)⟩
    step with load_spec as ⟨c, hcv⟩
    have hlq : loadOf machine now tickets.val q.val = c.val := by
      unfold loadOf repoLoad repoOthersLoad
      rw [htq, hcv, ht, hrepo]
    cases best with
    | none =>
      step*
      exact inv_take hinv hql hx' hc htq hlq (by simp) q rfl
    | some b =>
      simp only
      split
      · rename_i hlt
        step*
        exact inv_take hinv hql hx' hc htq hlq (fun _ _ => Or.inl (by scalar_tac)) q rfl
      · rename_i hge
        split
        · rename_i heq
          step* <;> simp only [decide_eq_true_eq] at * <;>
            first
            | exact inv_take hinv hql hx' hc htq hlq (fun _ _ => Or.inr ⟨by scalar_tac, by scalar_tac⟩) q rfl
            | exact inv_keep hinv hql hx' htq hlq (by scalar_tac)
        · rename_i hne
          step*
          refine inv_keep hinv hql hx' htq hlq ?_
          scalar_tac
  · rename_i hef
    simp only [WP.spec_ok]
    refine inv_skip hinv hql hx' ?_
    intro hc
    exact hef (he.mpr (fun h0 => hc.2 (by rw [htq]; exact h0)))

/- `chosen_loop`: by recursion on the positions left, with `ChosenInv` as the precondition. -/
theorem chosen_loop_spec (tickets : Slice Ticket) (machine : Usize) (now : Option U64)
    (running : Usize) (allowed : Bool) (best : Option Usize) (bt bl position : Usize)
    (hinv : ChosenInv machine now tickets.val running.val allowed best bt bl position.val) :
    decide.chosen_loop tickets machine now running allowed best bt bl position
      ⦃ o => ChosenPost machine now tickets.val running.val allowed o ⦄ := by
  unfold decide.chosen_loop
  dsimp only
  split
  · have hql : position.val < tickets.length := by scalar_tac
    step with Slice.index_usize_spec as ⟨t, ht⟩
    have hget : tickets.val[position.val]! = t := by rw [get_bang _ _ hql, ht]
    split
    · rename_i hx
      simp only [WP.spec_ok]
      exact post_at_exclusive hinv (by rw [hget]; exact hx)
    · rename_i hx
      have hx' : tickets.val[position.val]!.exclusive = false := by rw [hget]; simpa using hx
      have hroomiff := hasRoom_at (machine := machine) (run := running.val) hinv.2.1 hx' hql
      rw [hget] at hroomiff
      step with has_room_spec as ⟨b, hb⟩
      have hnext : (if b = true then
            match t.repo with
            | none => ok (best, bt, bl)
            | some repo => do
              let level ← decide.tier t now
              let b ← decide.eligible level allowed
              if b = true then do
                let count ← decide.load tickets machine level repo
                let better ←
                  match best with
                  | none => ok true
                  | some _ =>
                    if level < bt then ok true
                    else if level = bt then ok (decide (count < bl)) else ok false
                if better = true then ok (some position, level, count) else ok (best, bt, bl)
              else ok (best, bt, bl)
          else ok (best, bt, bl))
          ⦃ s => ChosenInv machine now tickets.val running.val allowed s.1 s.2.1 s.2.2 (position.val + 1) ⦄ := by
        split
        · rename_i hbt
          have hroom : hasRoom machine tickets.val running.val position.val := hroomiff.mpr (hb.mp hbt)
          cases hrepo : t.repo with
          | none =>
            have := (hb.mp hbt).2.2.1
            simp [hrepo] at this
          | some r =>
            exact chosen_update_spec tickets machine now running allowed best bt bl position t r hget hrepo
              hinv hql (by simpa using hx) hroom
        · rename_i hbf
          simp only [WP.spec_ok]
          refine inv_skip hinv hql hx' ?_
          intro hc
          exact hbf (hb.mpr (hroomiff.mp hc.1))
      step with hnext as ⟨best1, bt1, bl1, hinv1⟩
      step*
  · simp only [WP.spec_ok]
    exact post_at_end hinv (by scalar_tac)
termination_by tickets.length - position.val
decreasing_by all_goals scalar_tac

@[step]
theorem chosen_spec (tickets : Slice Ticket) (machine : Usize) (now : Option U64) (running : Usize)
    (allowed : Bool) :
    decide.chosen tickets machine now running allowed
      ⦃ o => ChosenPost machine now tickets.val running.val allowed o ⦄ := by
  unfold decide.chosen
  apply chosen_loop_spec
  unfold ChosenInv
  simp

theorem before_antisymm {machine : Usize} {now : Option U64} {ts : List Ticket} {a b : Nat}
    (h1 : before machine now ts a b) (h2 : before machine now ts b a) : a = b := by
  unfold before at h1 h2
  scalar_tac

theorem candidate_congr {machine : Usize} {now : Option U64} {ts : List Ticket} {run k : Nat} {p q : Prop}
    (h : p ↔ q) : candidate machine now ts run p k ↔ candidate machine now ts run q k := by
  unfold candidate
  rw [h]

/-! ## `may_start` -/

/- Informal proof. An exclusive ticket answers `index = 0`. An older copy's ticket answers by
its position and the exclusive tickets ahead. Any other ticket answers false when its own limit is
full, which `starts` also says since a candidate needs room; otherwise the code computes whether
priority tickets may take a slot (`priority_allowed`, from `others_running` and `waiting`),
and whether `chosen` returns this ticket; `chosen` returns the least candidate,
and two least candidates are the same ticket. -/
theorem may_start_spec (tickets : Slice Ticket) (index machine : Usize) (now : Option U64) (last : Bool)
    (hi : index.val < tickets.length) :
    decide.may_start tickets index machine now last
      ⦃ b => (b = true ↔ starts machine now last tickets.val index.val) ⦄ := by
  unfold decide.may_start
  step with Slice.index_usize_spec as ⟨own, hown⟩
  have hget : tickets.val[index.val]! = own := by rw [get_bang _ _ hi, hown]
  by_cases hx : own.exclusive = true
  · have hst : starts machine now last tickets.val index.val ↔ index.val = 0 := by
      simp only [starts, hget, hx, ite_true]
    simp only [hx, ite_true, WP.spec_ok, decide_eq_true_eq, hst]
    constructor
    · intro h
      subst h
      simp
    · intro h
      scalar_tac
  · simp only [hx, Bool.false_eq_true, ite_false]
    cases hrepo : own.repo with
    | none =>
      have hst : starts machine now last tickets.val index.val ↔
          (index.val < lim machine own ∧ ∀ q < index.val, tickets.val[q]!.exclusive = false) := by
        simp only [starts, hget, hx, hrepo, Bool.false_eq_true, ite_false]
      rw [hst]
      simp only
      step with limit_spec as ⟨l, hl⟩
      split
      · rename_i hlt
        step with exclusive_before_spec as ⟨b, hb⟩
        have hlt' : index.val < lim machine own := by
          unfold lim
          rw [← hl]
          scalar_tac
        constructor
        · intro hnb
          have hb' : b = false := by simpa using hnb
          refine ⟨hlt', ?_⟩
          intro q hq
          cases hqx : tickets.val[q]!.exclusive
          · rfl
          · have := hb.mpr ⟨q, hq, hqx⟩
            rw [hb'] at this
            exact absurd this Bool.false_ne_true
        · rintro ⟨_, hno⟩
          have hb' : b = false := by
            cases hbv : b
            · rfl
            · obtain ⟨q, hq, hqx⟩ := hb.mp hbv
              rw [hno q hq] at hqx
              exact absurd hqx Bool.false_ne_true
          simp [hb']
      · rename_i hge
        simp only [WP.spec_ok, Bool.false_eq_true, false_iff, not_and]
        intro h
        unfold lim at h
        rw [← hl] at h
        scalar_tac
    | some r =>
      have hst : starts machine now last tickets.val index.val ↔
          (candidate machine now tickets.val (running machine tickets.val)
              (prioAllowed machine now tickets.val (running machine tickets.val) last) index.val ∧
            ∀ k, candidate machine now tickets.val (running machine tickets.val)
                (prioAllowed machine now tickets.val (running machine tickets.val) last) k →
              before machine now tickets.val index.val k) := by
        simp only [starts, hget, hx, hrepo, Bool.false_eq_true, ite_false]
      rw [hst]
      simp only
      step with running_count_spec as ⟨run, hrun⟩
      step with limit_spec as ⟨l, hl⟩
      split
      · rename_i hge
        simp only [WP.spec_ok, Bool.false_eq_true, false_iff, not_and]
        intro hc
        have hroom := hc.1.2.2.2.2.1
        rw [hget, ← hrun] at hroom
        unfold lim at hroom
        rw [← hl] at hroom
        scalar_tac
      · rename_i hlt
        step with waiting_spec as ⟨ow, how⟩
        step with waiting_spec as ⟨aw, haw⟩
        step with others_running_spec as ⟨orun, horun⟩
        have hlm : l.val ≤ machine.val := by
          rw [hl]
          unfold limOf
          split <;> scalar_tac
        step with priority_allowed_spec as ⟨al, hal⟩
        -- The code's `allowed` is `prioAllowed`.
        have hal' : (al = true) ↔ prioAllowed machine now tickets.val (running machine tickets.val) last := by
          rw [hal]
          unfold prioAllowed
          rw [← hrun, ← horun]
          split
          · rw [how]
          · rw [haw]
        step with chosen_spec as ⟨o, ho⟩
        rw [hrun] at ho
        cases o with
        | none =>
          unfold ChosenPost at ho
          simp only [WP.spec_ok, Bool.false_eq_true, false_iff, not_and]
          intro hc
          exact (ho index.val ((candidate_congr hal').mpr hc)).elim
        | some p =>
          unfold ChosenPost at ho
          obtain ⟨hcp, hminp⟩ := ho
          simp only [WP.spec_ok, decide_eq_true_eq]
          constructor
          · intro h
            subst h
            refine ⟨(candidate_congr hal').mp hcp, ?_⟩
            intro k hk
            exact hminp k ((candidate_congr hal').mpr hk)
          · rintro ⟨hci, hmini⟩
            have := before_antisymm (hminp _ ((candidate_congr hal').mpr hci))
              (hmini _ ((candidate_congr hal').mp hcp))
            scalar_tac

end heavy_queue.spec

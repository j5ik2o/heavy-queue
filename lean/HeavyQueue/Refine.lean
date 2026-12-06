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

-- `is_urgent`: priority, or aged with `now` known and `enqueued + AGED ≤ now`.
@[step]
theorem is_urgent_spec (t : Ticket) (now : Option U64) :
    decide.is_urgent t now ⦃ b => b = urgent now t ⦄ := by
  unfold decide.is_urgent urgent
  cases hp : t.priority <;> cases ha : t.ages <;> cases now <;> simp
  rename_i n
  split
  · step*
  · simp only [WP.spec_ok, false_eq_decide_iff, not_le]
    scalar_tac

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

/-! ## The loop of `chosen`

Informal proof. The loop walks the queue and keeps the best candidate so far: the one with the
least (rank, position). It stops at the first exclusive ticket, past which no ticket is a
candidate, or at the end. The invariant `ChosenInv` says that no exclusive ticket was passed, and
that the kept ticket (if any) is a candidate whose rank is the kept `(urgent, count)` and that
comes no later than every candidate seen. Each step skips the ticket (`inv_skip`), takes it when
its rank is smaller (`inv_take`), or keeps the best (`inv_keep`). -/

def keptRank (bu : Bool) (bc : Usize) : Nat := if bu then 0 else 1 + bc.val

def ChosenInv (machine : Usize) (now : Option U64) (ts : List Ticket) (run : Nat)
    (best : Option Usize) (bu : Bool) (bc : Usize) (q : Nat) : Prop :=
  q ≤ ts.length ∧ (∀ r < q, ts[r]!.exclusive = false) ∧
  match best with
  | none => ∀ k < q, ¬ candidate machine ts run k
  | some b => b.val < q ∧ candidate machine ts run b.val ∧
      rank machine now ts b.val = keptRank bu bc ∧
      ∀ k < q, candidate machine ts run k → before machine now ts b.val k

def ChosenPost (machine : Usize) (now : Option U64) (ts : List Ticket) (run : Nat)
    (o : Option Usize) : Prop :=
  match o with
  | none => ∀ k, ¬ candidate machine ts run k
  | some b => candidate machine ts run b.val ∧
      ∀ k, candidate machine ts run k → before machine now ts b.val k

section
variable {machine : Usize} {now : Option U64} {ts : List Ticket} {run : Nat}

theorem candidate_before_exclusive {k q : Nat} (hc : candidate machine ts run k)
    (hx : ts[q]!.exclusive = true) : k < q := by
  rcases Nat.lt_or_ge k q with h | h
  · exact h
  · have := hc.2.2.2.1 q h
    rw [this] at hx
    exact absurd hx Bool.false_ne_true

theorem candidate_at {q : Nat} (hno : ∀ r < q, ts[r]!.exclusive = false)
    (hx : ts[q]!.exclusive = false) (hql : q < ts.length) :
    candidate machine ts run q ↔
      (ts[q]!.started = false ∧ ts[q]!.repo.isSome ∧ run < lim machine ts[q]!) := by
  unfold candidate
  constructor
  · rintro ⟨_, hs, hr, _, hl⟩
    exact ⟨hs, hr, hl⟩
  · rintro ⟨hs, hr, hl⟩
    refine ⟨hql, hs, hr, ?_, hl⟩
    intro r hr'
    exact no_exclusive_succ hno hx r (by scalar_tac)

theorem inv_skip {best : Option Usize} {bu : Bool} {bc : Usize} {q : Nat}
    (hinv : ChosenInv machine now ts run best bu bc q) (hql : q < ts.length)
    (hx : ts[q]!.exclusive = false) (hnc : ¬ candidate machine ts run q) :
    ChosenInv machine now ts run best bu bc (q + 1) := by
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
    obtain ⟨hbq, hcb, hrb, hmin⟩ := hb
    refine ⟨by scalar_tac, hcb, hrb, ?_⟩
    intro k hk hc
    rcases Nat.lt_or_ge k q with h | h
    · exact hmin k h hc
    · have : k = q := by scalar_tac
      subst this
      exact absurd hc hnc

theorem inv_take {best : Option Usize} {bu u : Bool} {bc c : Usize} {q : Nat}
    (hinv : ChosenInv machine now ts run best bu bc q) (hql : q < ts.length)
    (hx : ts[q]!.exclusive = false) (hc : candidate machine ts run q)
    (hbetter : ∀ b, best = some b → rank machine now ts q < keptRank bu bc)
    (hrank : rank machine now ts q = keptRank u c) (p : Usize) (hp : p.val = q) :
    ChosenInv machine now ts run (some p) u c (q + 1) := by
  obtain ⟨_, hno, hb⟩ := hinv
  refine ⟨by scalar_tac, no_exclusive_succ hno hx, by scalar_tac, ?_, ?_, ?_⟩
  · rw [hp]
    exact hc
  · rw [hp]
    exact hrank
  · intro k hk hck
    rw [hp]
    rcases Nat.lt_or_ge k q with h | h
    · cases best with
      | none => exact absurd hck (hb k h)
      | some b =>
        have hlt := hbetter b rfl
        obtain ⟨_, _, hrb, hmin⟩ := hb
        have hbk := hmin k h hck
        unfold before at hbk ⊢
        left
        scalar_tac
    · have : k = q := by scalar_tac
      subst this
      unfold before
      right
      exact ⟨rfl, Nat.le_refl _⟩

theorem inv_keep {b : Usize} {bu : Bool} {bc : Usize} {q : Nat}
    (hinv : ChosenInv machine now ts run (some b) bu bc q) (hql : q < ts.length)
    (hx : ts[q]!.exclusive = false) (hworse : ¬ rank machine now ts q < keptRank bu bc) :
    ChosenInv machine now ts run (some b) bu bc (q + 1) := by
  obtain ⟨_, hno, hbq, hcb, hrb, hmin⟩ := hinv
  refine ⟨by scalar_tac, no_exclusive_succ hno hx, by scalar_tac, hcb, hrb, ?_⟩
  intro k hk hck
  rcases Nat.lt_or_ge k q with h | h
  · exact hmin k h hck
  · have : k = q := by scalar_tac
    subst this
    unfold before
    scalar_tac

theorem post_at_exclusive {best : Option Usize} {bu : Bool} {bc : Usize} {q : Nat}
    (hinv : ChosenInv machine now ts run best bu bc q)
    (hx : ts[q]!.exclusive = true) : ChosenPost machine now ts run best := by
  obtain ⟨_, _, hb⟩ := hinv
  cases best with
  | none => exact fun k hc => hb k (candidate_before_exclusive hc hx) hc
  | some b =>
    obtain ⟨_, hcb, _, hmin⟩ := hb
    exact ⟨hcb, fun k hc => hmin k (candidate_before_exclusive hc hx) hc⟩

theorem post_at_end {best : Option Usize} {bu : Bool} {bc : Usize} {q : Nat}
    (hinv : ChosenInv machine now ts run best bu bc q)
    (hq : ts.length ≤ q) : ChosenPost machine now ts run best := by
  obtain ⟨_, _, hb⟩ := hinv
  cases best with
  | none => exact fun k hc => hb k (by have := hc.1; scalar_tac) hc
  | some b =>
    obtain ⟨_, hcb, _, hmin⟩ := hb
    exact ⟨hcb, fun k hc => hmin k (by have := hc.1; scalar_tac) hc⟩

end

/- One step of `chosen_loop` for a candidate `q`: it compares `q` with the kept ticket by rank,
computed without adding 1, and takes `q` when its rank is smaller. -/
theorem chosen_update_spec (tickets : Slice Ticket) (machine : Usize) (now : Option U64)
    (running : Usize) (best : Option Usize) (bu : Bool) (bc q : Usize) (t : Ticket) (r : Usize)
    (ht : tickets.val[q.val]! = t) (hrepo : t.repo = some r)
    (hinv : ChosenInv machine now tickets.val running.val best bu bc q.val)
    (hql : q.val < tickets.length) (hx : t.exclusive = false)
    (hc : candidate machine tickets.val running.val q.val) :
    (do
      let urgent ← decide.is_urgent t now
      let count ← if urgent then ok 0#usize else decide.running_in_repo tickets machine r
      let better ←
        match best with
        | none => ok true
        | some _ =>
          if urgent then ok (decide ¬bu = true)
          else if bu then ok false else ok (decide (count < bc))
      if better then ok (some q, urgent, count) else ok (best, bu, bc))
    ⦃ s => ChosenInv machine now tickets.val running.val s.1 s.2.1 s.2.2 (q.val + 1) ⦄ := by
  have hx' : tickets.val[q.val]!.exclusive = false := by rw [ht]; exact hx
  step with is_urgent_spec as ⟨u, hu⟩
  have hrank : ∀ count : Usize, (u = false → count.val = runIn machine tickets.val r) →
      rank machine now tickets.val q.val = keptRank u count := by
    intro count hcount
    unfold rank keptRank repoLoad
    rw [ht, hrepo, ← hu]
    cases u
    · simp [hcount rfl]
    · simp
  have hcount : (if u = true then ok 0#usize else decide.running_in_repo tickets machine r)
      ⦃ c => rank machine now tickets.val q.val = keptRank u c ⦄ := by
    split
    · rename_i hut
      simp only [WP.spec_ok]
      exact hrank 0#usize (by simp [hut])
    · refine WP.spec_mono (running_in_repo_spec tickets machine r) ?_
      intro c hc'
      exact hrank c (fun _ => hc')
  step with hcount as ⟨c, hrk⟩
  cases best with
  | none =>
    step*
    exact inv_take hinv hql hx' hc (by simp) hrk q rfl
  | some b =>
    -- With `u` and `bu` known, each comparison is a literal or `c < bc`.
    cases u <;> cases bu <;> simp
    · split
      · simp only [WP.spec_ok]
        refine inv_take hinv hql hx' hc ?_ hrk q rfl
        intro _ _
        rw [hrk]
        simp only [keptRank, Bool.false_eq_true, ite_false]
        scalar_tac
      · simp only [WP.spec_ok]
        refine inv_keep hinv hql hx' ?_
        rw [hrk]
        simp only [keptRank, Bool.false_eq_true, ite_false, not_lt]
        scalar_tac
    · refine inv_keep hinv hql hx' ?_
      rw [hrk]
      simp only [keptRank, Bool.false_eq_true, ite_false, ite_true, not_lt]
      scalar_tac
    · refine inv_take hinv hql hx' hc ?_ hrk q rfl
      intro _ _
      rw [hrk]
      simp only [keptRank, Bool.false_eq_true, ite_false, ite_true]
      scalar_tac
    · refine inv_keep hinv hql hx' ?_
      rw [hrk]
      simp only [keptRank, ite_true, not_lt]
      scalar_tac

/- `chosen_loop`: by recursion on the positions left, with `ChosenInv` as the precondition. -/
theorem chosen_loop_spec (tickets : Slice Ticket) (machine : Usize) (now : Option U64)
    (running : Usize) (best : Option Usize) (bu : Bool) (bc position : Usize)
    (hinv : ChosenInv machine now tickets.val running.val best bu bc position.val) :
    decide.chosen_loop tickets machine now running best bu bc position
      ⦃ o => ChosenPost machine now tickets.val running.val o ⦄ := by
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
      have hcand := candidate_at (machine := machine) (run := running.val) hinv.2.1 hx' hql
      rw [hget] at hcand
      -- One step leaves the invariant at `position + 1`, whatever the ticket is.
      have hnext : (if t.started = true then ok (best, bu, bc) else do
          let i1 ← decide.limit machine t.requested
          if running < i1 then
            match t.repo with
            | none => ok (best, bu, bc)
            | some repo => do
              let urgent ← decide.is_urgent t now
              let count ← if urgent = true then ok 0#usize else decide.running_in_repo tickets machine repo
              let better ←
                match best with
                | none => ok true
                | some _ =>
                  if urgent = true then ok (decide ¬bu = true)
                  else if bu = true then ok false else ok (decide (count < bc))
              if better = true then ok (some position, urgent, count) else ok (best, bu, bc)
          else ok (best, bu, bc))
          ⦃ s => ChosenInv machine now tickets.val running.val s.1 s.2.1 s.2.2 (position.val + 1) ⦄ := by
        split
        · rename_i hs
          simp only [WP.spec_ok]
          refine inv_skip hinv hql hx' ?_
          intro hc
          have := (hcand.mp hc).1
          simp [hs] at this
        · rename_i hs
          step with limit_spec as ⟨l, hl⟩
          split
          · rename_i hr
            have hrl : running.val < lim machine t := by
              unfold lim
              rw [← hl]
              scalar_tac
            cases hrepo : t.repo with
            | none =>
              simp only [WP.spec_ok]
              refine inv_skip hinv hql hx' ?_
              intro hc
              have := (hcand.mp hc).2.1
              simp [hrepo] at this
            | some r =>
              have hc : candidate machine tickets.val running.val position.val :=
                hcand.mpr ⟨by simpa using hs, by simp [hrepo], hrl⟩
              exact chosen_update_spec tickets machine now running best bu bc position t r hget hrepo
                hinv hql (by simpa using hx) hc
          · rename_i hr
            simp only [WP.spec_ok]
            refine inv_skip hinv hql hx' ?_
            intro hc
            have hl' := (hcand.mp hc).2.2
            unfold lim at hl'
            rw [← hl] at hl'
            scalar_tac
      step with hnext as ⟨best1, bu1, bc1, hinv1⟩
      step*
  · simp only [WP.spec_ok]
    exact post_at_end hinv (by scalar_tac)
termination_by tickets.length - position.val
decreasing_by all_goals scalar_tac

@[step]
theorem chosen_spec (tickets : Slice Ticket) (machine : Usize) (now : Option U64) (running : Usize) :
    decide.chosen tickets machine now running ⦃ o => ChosenPost machine now tickets.val running.val o ⦄ := by
  unfold decide.chosen
  apply chosen_loop_spec
  unfold ChosenInv
  simp

theorem before_antisymm {machine : Usize} {now : Option U64} {ts : List Ticket} {a b : Nat}
    (h1 : before machine now ts a b) (h2 : before machine now ts b a) : a = b := by
  unfold before at h1 h2
  scalar_tac

/-! ## `may_start` -/

/- Informal proof. An exclusive ticket answers `index = 0`. An older copy's ticket answers by
its position and the exclusive tickets ahead (`exclusive_before_spec`). Any other ticket answers
false when its own limit is full, which `starts` also says since a candidate needs room, and
otherwise whether `chosen` returns it; `chosen` returns the least candidate (`chosen_spec`), and
two least candidates are the same ticket (`before_antisymm`). -/
theorem may_start_spec (tickets : Slice Ticket) (index machine : Usize) (now : Option U64)
    (hi : index.val < tickets.length) :
    decide.may_start tickets index machine now
      ⦃ b => (b = true ↔ starts machine now tickets.val index.val) ⦄ := by
  unfold decide.may_start
  step with Slice.index_usize_spec as ⟨own, hown⟩
  have hget : tickets.val[index.val]! = own := by rw [get_bang _ _ hi, hown]
  by_cases hx : own.exclusive = true
  · have hst : starts machine now tickets.val index.val ↔ index.val = 0 := by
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
      have hst : starts machine now tickets.val index.val ↔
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
      have hst : starts machine now tickets.val index.val ↔
          (candidate machine tickets.val (running machine tickets.val) index.val ∧
            ∀ k, candidate machine tickets.val (running machine tickets.val) k →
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
        have hroom := hc.2.2.2.2
        rw [hget, ← hrun] at hroom
        unfold lim at hroom
        rw [← hl] at hroom
        scalar_tac
      · rename_i hlt
        step with chosen_spec as ⟨o, ho⟩
        rw [hrun] at ho
        cases o with
        | none =>
          unfold ChosenPost at ho
          simp only [WP.spec_ok, Bool.false_eq_true, false_iff, not_and]
          exact fun hc => absurd hc (ho index.val)
        | some p =>
          unfold ChosenPost at ho
          obtain ⟨hcp, hminp⟩ := ho
          simp only [WP.spec_ok, decide_eq_true_eq]
          constructor
          · intro h
            subst h
            exact ⟨hcp, hminp⟩
          · rintro ⟨hci, hmini⟩
            have := before_antisymm (hminp _ hci) (hmini _ hcp)
            scalar_tac

end heavy_queue.spec

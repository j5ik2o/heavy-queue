import HeavyQueue.Spec
open Aeneas Aeneas.Std Result

/-! What each function of the translated `decide` module computes, in the words of `Spec`. -/

namespace heavy_queue.spec
open heavy_queue

@[step]
theorem limit_spec (machine : Usize) (r : Option Usize) :
    decide.limit machine r ⦃ x => x.val = limOf machine r ⦄ := by
  unfold decide.limit limOf
  cases r with
  | none => simp
  | some a =>
    simp only
    split
    · rename_i h; have : a.val < machine.val := h; simp; omega
    · rename_i h; have : ¬ a.val < machine.val := h; simp; omega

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

theorem runningFrom_at (machine : Usize) (ts : List Ticket) (p : Nat) (h : p < ts.length) :
    runningFrom machine ts p =
      (if isRunning machine p ts[p] then 1 else 0) + runningFrom machine ts (p + 1) := by
  rw [runningFrom]; simp [h]

theorem runningFrom_end (machine : Usize) (ts : List Ticket) (p : Nat) (h : ts.length ≤ p) :
    runningFrom machine ts p = 0 := by
  rw [runningFrom]; simp; omega

theorem running_count_loop_spec (tickets : Slice Ticket) (machine count position : Usize)
    (hp : position.val ≤ tickets.length) (hc : count.val ≤ position.val) :
    decide.running_count_loop tickets machine count position
      ⦃ r => r.val = count.val + runningFrom machine tickets.val position.val ⦄ := by
  unfold decide.running_count_loop
  apply loop.spec_decr_nat (fun (s : Usize × Usize) => tickets.length - s.2.val)
    (fun s => s.2.val ≤ tickets.length ∧ s.1.val ≤ s.2.val ∧
      s.1.val + runningFrom machine tickets.val s.2.val =
        count.val + runningFrom machine tickets.val position.val)
  · rintro ⟨c, q⟩ ⟨hq, hcq, heq⟩
    simp only at hq hcq heq ⊢
    unfold decide.running_count_loop.body
    dsimp only
    split
    · rename_i hlt
      have hql : q.val < tickets.length := by simpa using hlt
      have hmax := Slice.length_ineq tickets
      have hrun := runningFrom_at machine tickets.val q.val hql
      step*
      split
      · rename_i hb
        have hr : isRunning machine q.val tickets.val[q.val] = true := by
          rw [← t_post, ← b_post]; exact hb
        simp only [hrun, hr, ite_true] at heq
        step*
        rw [position1_post, count1_post]
        refine ⟨by omega, by omega, by omega, by omega⟩
      · rename_i hb
        have hr : isRunning machine q.val tickets.val[q.val] = false := by
          rw [← t_post, ← b_post]; simpa using hb
        rw [hrun, hr] at heq
        step*
    · rename_i hge
      have hge' : tickets.length ≤ q.val := by simp at hge; omega
      rw [runningFrom_end _ _ _ hge'] at heq
      simp; omega
  · exact ⟨hp, hc, rfl⟩

@[step]
theorem running_count_spec (tickets : Slice Ticket) (machine : Usize) :
    decide.running_count tickets machine ⦃ r => r.val = running machine tickets.val ⦄ := by
  unfold decide.running_count running
  have := running_count_loop_spec tickets machine 0#usize 0#usize (by simp) (by simp)
  simpa using this

theorem runInFrom_at (machine : Usize) (ts : List Ticket) (r : Usize) (p : Nat) (h : p < ts.length) :
    runInFrom machine ts r p =
      (if isRunning machine p ts[p] && inRepo r ts[p] then 1 else 0) + runInFrom machine ts r (p + 1) := by
  rw [runInFrom]; simp [h]

theorem runInFrom_end (machine : Usize) (ts : List Ticket) (r : Usize) (p : Nat) (h : ts.length ≤ p) :
    runInFrom machine ts r p = 0 := by
  rw [runInFrom]; simp; omega

theorem running_in_repo_loop_spec (tickets : Slice Ticket) (machine repo count position : Usize)
    (hp : position.val ≤ tickets.length) (hc : count.val ≤ position.val) :
    decide.running_in_repo_loop tickets machine repo count position
      ⦃ r => r.val = count.val + runInFrom machine tickets.val repo position.val ⦄ := by
  unfold decide.running_in_repo_loop
  apply loop.spec_decr_nat (fun (s : Usize × Usize) => tickets.length - s.2.val)
    (fun s => s.2.val ≤ tickets.length ∧ s.1.val ≤ s.2.val ∧
      s.1.val + runInFrom machine tickets.val repo s.2.val =
        count.val + runInFrom machine tickets.val repo position.val)
  · rintro ⟨c, q⟩ ⟨hq, hcq, heq⟩
    simp only at hq hcq heq ⊢
    unfold decide.running_in_repo_loop.body
    dsimp only
    split
    · rename_i hlt
      have hql : q.val < tickets.length := by simpa using hlt
      have hmax := Slice.length_ineq tickets
      have hrun := runInFrom_at machine tickets.val repo q.val hql
      step*
      rw [← ticket_post] at hrun
      rw [← b_post] at hrun
      split
      · rename_i hb
        split
        · rename_i hrepo
          have : inRepo repo ticket = false := by simp [inRepo, hrepo]
          simp only [hb, this, Bool.and_false, Bool.false_eq_true, ite_false, Nat.zero_add] at hrun
          rw [hrun] at heq
          step*
        · rename_i other hrepo
          split
          · rename_i hother
            have : inRepo repo ticket = true := by simp [inRepo, hrepo, hother]
            simp only [hb, this, Bool.and_self, ite_true] at hrun
            rw [hrun] at heq
            step*
            rw [position1_post, count1_post]
            refine ⟨by omega, by omega, by omega, by omega⟩
          · rename_i hother
            have : inRepo repo ticket = false := by simp [inRepo, hrepo, hother]
            simp only [hb, this, Bool.and_false, Bool.false_eq_true, ite_false, Nat.zero_add] at hrun
            rw [hrun] at heq
            step*
      · rename_i hb
        simp only [Bool.not_eq_true] at hb
        simp only [hb, Bool.false_and, Bool.false_eq_true, ite_false, Nat.zero_add] at hrun
        rw [hrun] at heq
        step*
    · rename_i hge
      have hge' : tickets.length ≤ q.val := by simp at hge; omega
      rw [runInFrom_end _ _ _ _ hge'] at heq
      simp; omega
  · exact ⟨hp, hc, rfl⟩

@[step]
theorem running_in_repo_spec (tickets : Slice Ticket) (machine repo : Usize) :
    decide.running_in_repo tickets machine repo ⦃ r => r.val = runIn machine tickets.val repo ⦄ := by
  unfold decide.running_in_repo runIn
  have := running_in_repo_loop_spec tickets machine repo 0#usize 0#usize (by simp) (by simp)
  simpa using this

theorem get_bang (ts : List Ticket) (i : Nat) (h : i < ts.length) : ts[i]! = ts[i] := by
  simp [h]

theorem exclusive_before_loop_spec (tickets : Slice Ticket) (index position : Usize)
    (hi : index.val ≤ tickets.length) (hp : position.val ≤ index.val)
    (hno : ∀ q < position.val, tickets.val[q]!.exclusive = false) :
    decide.exclusive_before_loop tickets index position
      ⦃ b => b = true ↔ ∃ q < index.val, tickets.val[q]!.exclusive = true ⦄ := by
  unfold decide.exclusive_before_loop
  apply loop.spec_decr_nat (fun (s : Usize) => index.val - s.val)
    (fun s => s.val ≤ index.val ∧ ∀ q < s.val, tickets.val[q]!.exclusive = false)
  · rintro q ⟨hq, hnoq⟩
    unfold decide.exclusive_before_loop.body
    split
    · rename_i hlt
      have hql : q.val < tickets.length := by scalar_tac
      have hqi : q.val < index.val := by scalar_tac
      step*
      · rename_i hx
        simp only [true_iff]
        exact ⟨q.val, hqi, by rw [get_bang _ _ hql, ← t_post]; exact hx⟩
      · rename_i hx
        refine ⟨by omega, fun r hr => ?_, by omega⟩
        rcases Nat.lt_or_ge r q.val with h | h
        · exact hnoq r h
        · have : r = q.val := by omega
          subst this; rw [get_bang _ _ hql, ← t_post]; simpa using hx
    · rename_i hge
      have hge' : index.val ≤ q.val := by scalar_tac
      simp only [WP.spec_ok, Bool.false_eq_true, false_iff, not_exists, not_and]
      intro r hr hx
      have := hnoq r (by omega)
      simp_all
  · exact ⟨hp, hno⟩

@[step]
theorem exclusive_before_spec (tickets : Slice Ticket) (index : Usize) (hi : index.val ≤ tickets.length) :
    decide.exclusive_before tickets index
      ⦃ b => b = true ↔ ∃ q < index.val, tickets.val[q]!.exclusive = true ⦄ := by
  unfold decide.exclusive_before
  exact exclusive_before_loop_spec tickets index 0#usize hi (by simp) (by simp)

@[step]
theorem aged_ticks : decide.AGED_TICKS ⦃ x => x.val = AGED ⦄ := by
  unfold decide.AGED_TICKS decide.TICKS_PER_SECOND
  step*
  rw [x_post, i_post]
  simp only [AGED, U64.size, U64.numBits, UScalarTy.numBits, Nat.shiftLeft_eq]
  norm_num

@[step]
theorem is_urgent_spec (t : Ticket) (now : Option U64) :
    decide.is_urgent t now ⦃ b => b = urgent now t ⦄ := by
  unfold decide.is_urgent urgent
  cases hp : t.priority <;> cases ha : t.ages <;> cases now <;> simp
  rename_i n
  split
  · rename_i hle
    step*
  · rename_i hlt
    simp [hlt]

/-! The loop of `chosen`. -/

/-- Step to the end of one branch of the loop body. -/
macro "leaf" : tactic => `(tactic| (
  step*
  try simp only [↓reduceIte, decide_true, decide_false, Bool.not_true, Bool.not_false,
    Bool.false_eq_true, not_true_eq_false, not_false_eq_true]
  try step*))

def keptRank (bu : Bool) (bc : Usize) : Nat := if bu then 0 else 1 + bc.val

def ChosenInv (machine : Usize) (now : Option U64) (ts : List Ticket) (run : Nat)
    (s : Option Usize × Bool × Usize × Usize) : Prop :=
  s.2.2.2.val ≤ ts.length ∧ (∀ q < s.2.2.2.val, ts[q]!.exclusive = false) ∧
  match s.1 with
  | none => ∀ k < s.2.2.2.val, ¬ candidate machine ts run k
  | some b => b.val < s.2.2.2.val ∧ candidate machine ts run b.val ∧
      rank machine now ts b.val = keptRank s.2.1 s.2.2.1 ∧
      ∀ k < s.2.2.2.val, candidate machine ts run k → before machine now ts b.val k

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
  by_contra h
  have := hc.2.2.2.1 q (by omega)
  simp_all

theorem candidate_at {q : Nat} (hno : ∀ r < q, ts[r]!.exclusive = false)
    (hx : ts[q]!.exclusive = false) (hql : q < ts.length) :
    candidate machine ts run q ↔
      (ts[q]!.started = false ∧ ts[q]!.repo.isSome ∧ run < lim machine ts[q]!) := by
  unfold candidate
  constructor
  · rintro ⟨_, hs, hr, _, hl⟩; exact ⟨hs, hr, hl⟩
  · rintro ⟨hs, hr, hl⟩
    refine ⟨hql, hs, hr, fun r hr => ?_, hl⟩
    rcases Nat.lt_or_ge r q with h | h
    · exact hno r h
    · have : r = q := by omega
      subst this; exact hx

theorem no_exclusive_succ {q : Nat} (hno : ∀ r < q, ts[r]!.exclusive = false)
    (hx : ts[q]!.exclusive = false) : ∀ r < q + 1, ts[r]!.exclusive = false := by
  intro r hr
  rcases Nat.lt_or_ge r q with h | h
  · exact hno r h
  · have : r = q := by omega
    subst this; exact hx

theorem inv_skip {best : Option Usize} {bu : Bool} {bc q : Usize}
    (hinv : ChosenInv machine now ts run (best, bu, bc, q)) (hql : q.val < ts.length)
    (hx : ts[q.val]!.exclusive = false) (hnc : ¬ candidate machine ts run q.val)
    (p : Usize) (hp : p.val = q.val + 1) : ChosenInv machine now ts run (best, bu, bc, p) := by
  unfold ChosenInv at hinv ⊢
  dsimp only at hinv ⊢
  obtain ⟨_, hno, hb⟩ := hinv
  refine ⟨by omega, hp ▸ no_exclusive_succ hno hx, ?_⟩
  cases best with
  | none =>
    intro k hk hc
    rcases Nat.lt_or_ge k q.val with h | h
    · exact hb k h hc
    · have : k = q.val := by omega
      subst this; exact hnc hc
  | some b =>
    obtain ⟨hbq, hcb, hrb, hmin⟩ := hb
    refine ⟨by omega, hcb, hrb, fun k hk hc => ?_⟩
    rcases Nat.lt_or_ge k q.val with h | h
    · exact hmin k h hc
    · have : k = q.val := by omega
      subst this; exact absurd hc hnc

theorem inv_take {best : Option Usize} {bu u : Bool} {bc c q : Usize}
    (hinv : ChosenInv machine now ts run (best, bu, bc, q)) (hql : q.val < ts.length)
    (hx : ts[q.val]!.exclusive = false) (hc : candidate machine ts run q.val)
    (hbetter : ∀ b, best = some b → rank machine now ts q.val < keptRank bu bc)
    (hrank : rank machine now ts q.val = keptRank u c)
    (p : Usize) (hp : p.val = q.val + 1) : ChosenInv machine now ts run (some q, u, c, p) := by
  unfold ChosenInv at hinv ⊢
  dsimp only at hinv ⊢
  obtain ⟨_, hno, hb⟩ := hinv
  refine ⟨by omega, hp ▸ no_exclusive_succ hno hx, by omega, hc, hrank, fun k hk hck => ?_⟩
  rcases Nat.lt_or_ge k q.val with h | h
  · cases best with
    | none => exact absurd hck (hb k h)
    | some b =>
      have hlt := hbetter b rfl
      obtain ⟨_, _, hrb, hmin⟩ := hb
      have := hmin k h hck
      unfold before at this ⊢
      omega
  · have : k = q.val := by omega
    subst this; unfold before; omega

theorem inv_keep {b : Usize} {bu : Bool} {bc q : Usize}
    (hinv : ChosenInv machine now ts run (some b, bu, bc, q)) (hql : q.val < ts.length)
    (hx : ts[q.val]!.exclusive = false)
    (hworse : ¬ rank machine now ts q.val < keptRank bu bc)
    (p : Usize) (hp : p.val = q.val + 1) : ChosenInv machine now ts run (some b, bu, bc, p) := by
  unfold ChosenInv at hinv ⊢
  dsimp only at hinv ⊢
  obtain ⟨_, hno, hbq, hcb, hrb, hmin⟩ := hinv
  refine ⟨by omega, hp ▸ no_exclusive_succ hno hx, by omega, hcb, hrb, fun k hk hck => ?_⟩
  rcases Nat.lt_or_ge k q.val with h | h
  · exact hmin k h hck
  · have : k = q.val := by omega
    subst this; unfold before; omega

theorem post_at_exclusive {best : Option Usize} {bu : Bool} {bc q : Usize}
    (hinv : ChosenInv machine now ts run (best, bu, bc, q))
    (hx : ts[q.val]!.exclusive = true) : ChosenPost machine now ts run best := by
  unfold ChosenInv at hinv
  dsimp only at hinv
  unfold ChosenPost
  obtain ⟨_, _, hb⟩ := hinv
  cases best with
  | none => exact fun k hc => hb k (candidate_before_exclusive hc hx) hc
  | some b =>
    obtain ⟨_, hcb, _, hmin⟩ := hb
    exact ⟨hcb, fun k hc => hmin k (candidate_before_exclusive hc hx) hc⟩

theorem post_at_end {best : Option Usize} {bu : Bool} {bc q : Usize}
    (hinv : ChosenInv machine now ts run (best, bu, bc, q))
    (hq : ts.length ≤ q.val) : ChosenPost machine now ts run best := by
  unfold ChosenInv at hinv
  dsimp only at hinv
  unfold ChosenPost
  obtain ⟨_, _, hb⟩ := hinv
  cases best with
  | none => exact fun k hc => hb k (by have := hc.1; omega) hc
  | some b =>
    obtain ⟨_, hcb, _, hmin⟩ := hb
    exact ⟨hcb, fun k hc => hmin k (by have := hc.1; omega) hc⟩

end

theorem chosen_loop_spec (tickets : Slice Ticket) (machine : Usize) (now : Option U64)
    (running : Usize) (best : Option Usize) (bu : Bool) (bc position : Usize)
    (hinv : ChosenInv machine now tickets.val running.val (best, bu, bc, position)) :
    decide.chosen_loop tickets machine now running best bu bc position
      ⦃ o => ChosenPost machine now tickets.val running.val o ⦄ := by
  unfold decide.chosen_loop
  apply loop.spec_decr_nat
    (fun (s : Option Usize × Bool × Usize × Usize) => tickets.length - s.2.2.2.val)
    (ChosenInv machine now tickets.val running.val)
  · rintro ⟨best, bu, bc, q⟩ hinv
    unfold decide.chosen_loop.body
    dsimp only
    split
    · rename_i hlt
      have hql : q.val < tickets.length := by simpa using hlt
      have hmax := Slice.length_ineq tickets
      step with Slice.index_usize_spec as ⟨ticket, hticket⟩
      have hget : tickets.val[q.val]! = ticket := by rw [get_bang _ _ hql, hticket]
      split
      · rename_i hx
        simp only [WP.spec_ok]
        exact post_at_exclusive hinv (by rw [hget]; exact hx)
      · rename_i hx
        have hx' : tickets.val[q.val]!.exclusive = false := by rw [hget]; simpa using hx
        have hno : ∀ r < q.val, tickets.val[r]!.exclusive = false := hinv.2.1
        have hcand := candidate_at (machine := machine) (run := running.val) hno hx' hql
        rw [hget] at hcand
        by_cases hs : ticket.started = true
        · simp only [hs, ite_true]
          step*
          refine ⟨inv_skip hinv hql hx' (fun hc => ?_) position1 position1_post, by (try simp only); omega⟩
          have := (hcand.mp hc).1; simp_all
        · simp only [hs, Bool.false_eq_true, ite_false]
          step with limit_spec as ⟨i1, hi1⟩
          by_cases hr : running < i1
          · have hrl : running.val < lim machine ticket := by
              simp only [lim, ← hi1]; scalar_tac
            simp only [hr, ite_true]
            cases hrepo : ticket.repo with
            | none =>
              simp only
              step*
              refine ⟨inv_skip hinv hql hx' (fun hc => ?_) position1 position1_post, by (try simp only); omega⟩
              have := (hcand.mp hc).2.1; simp_all
            | some r =>
              have hc : candidate machine tickets.val running.val q.val :=
                hcand.mpr ⟨by simpa using hs, by simp [hrepo], hrl⟩
              simp only
              step with is_urgent_spec as ⟨u, hu⟩
              have hrank : ∀ count : Usize, (u = false → count.val = runIn machine tickets.val r) →
                  rank machine now tickets.val q.val = keptRank u count := by
                intro count hcount
                cases u <;> simp_all [rank, keptRank, repoLoad]
              cases u with
              | true =>
                have hrk := hrank 0#usize (by simp)
                try simp only [ite_true]
                cases best with
                | none =>
                  try simp only [ite_true]
                  leaf
                  exact ⟨inv_take hinv hql hx' hc (by simp) hrk position1 position1_post, by (try simp only); omega⟩
                | some b =>
                  cases bu with
                  | true =>
                    try simp only [ite_true, Bool.not_true, decide_false, Bool.false_eq_true, ite_false]
                    leaf
                    exact ⟨inv_keep hinv hql hx' (by simp [hrk, keptRank]) position1 position1_post,
                      by (try simp only); omega⟩
                  | false =>
                    try simp only [ite_true, Bool.not_false, decide_true, Bool.false_eq_true, ite_false]
                    leaf
                    exact ⟨inv_take hinv hql hx' hc (by simp [hrk, keptRank]) hrk position1 position1_post,
                      by (try simp only); omega⟩
              | false =>
                try simp only [Bool.false_eq_true, ite_false]
                step with running_in_repo_spec as ⟨count, hcount⟩
                have hrk := hrank count (fun _ => hcount)
                cases best with
                | none =>
                  try simp only [ite_true]
                  leaf
                  exact ⟨inv_take hinv hql hx' hc (by simp) hrk position1 position1_post, by (try simp only); omega⟩
                | some b =>
                  cases bu with
                  | true =>
                    try simp only [ite_true, Bool.false_eq_true, ite_false]
                    leaf
                    exact ⟨inv_keep hinv hql hx' (by simp [hrk, keptRank]) position1 position1_post,
                      by (try simp only); omega⟩
                  | false =>
                    try simp only [Bool.false_eq_true, ite_false]
                    by_cases hlt' : count < bc
                    · simp only [hlt', decide_true, ite_true]
                      leaf
                      exact ⟨inv_take hinv hql hx' hc (by simp [hrk, keptRank]; scalar_tac) hrk position1
                        position1_post, by (try simp only); omega⟩
                    · simp only [hlt', decide_false, Bool.false_eq_true, ite_false]
                      leaf
                      exact ⟨inv_keep hinv hql hx' (by simp [hrk, keptRank]; scalar_tac) position1
                        position1_post, by (try simp only); omega⟩
          · simp only [hr, ite_false]
            step*
            refine ⟨inv_skip hinv hql hx' (fun hc => ?_) position1 position1_post, by (try simp only); omega⟩
            have hl := (hcand.mp hc).2.2
            simp only [lim, ← hi1] at hl
            scalar_tac
    · rename_i hge
      have hge' : tickets.length ≤ q.val := by simp at hge; omega
      simp only [WP.spec_ok]
      exact post_at_end hinv hge'
  · exact hinv

@[step]
theorem chosen_spec (tickets : Slice Ticket) (machine : Usize) (now : Option U64) (running : Usize) :
    decide.chosen tickets machine now running ⦃ o => ChosenPost machine now tickets.val running.val o ⦄ := by
  unfold decide.chosen
  apply chosen_loop_spec
  unfold ChosenInv
  simp

theorem before_antisymm {machine : Usize} {now : Option U64} {ts : List Ticket} {a b : Nat}
    (h1 : before machine now ts a b) (h2 : before machine now ts b a) : a = b := by
  unfold before at h1 h2; omega

/-- `may_start` answers `true` exactly when `starts` holds. -/
theorem may_start_spec (tickets : Slice Ticket) (index machine : Usize) (now : Option U64)
    (hi : index.val < tickets.length) :
    decide.may_start tickets index machine now
      ⦃ b => (b = true ↔ starts machine now tickets.val index.val) ⦄ := by
  unfold decide.may_start
  step with Slice.index_usize_spec as ⟨own, hown⟩
  have hget : tickets.val[index.val]! = own := by rw [get_bang _ _ hi, hown]
  unfold starts
  rw [hget]
  by_cases hx : own.exclusive = true
  · simp only [hx, ite_true, WP.spec_ok, decide_eq_true_eq]
    constructor
    · intro h; subst h; simp
    · intro h; scalar_tac
  · simp only [hx, Bool.false_eq_true, ite_false]
    cases hrepo : own.repo with
    | none =>
      simp only
      step with limit_spec as ⟨l, hl⟩
      have hl' : l.val = lim machine own := hl
      by_cases hlt : index < l
      · simp only [hlt, ite_true]
        step with exclusive_before_spec as ⟨b, hb⟩
        try simp only [WP.spec_ok]
        have hlt' : index.val < lim machine own := by scalar_tac
        constructor
        · intro hnb
          refine ⟨hlt', fun q hq => ?_⟩
          by_contra hq'
          have : b = true := hb.mpr ⟨q, hq, by simpa using hq'⟩
          simp_all
        · rintro ⟨_, hno⟩
          have : b = false := by
            by_contra hbt
            obtain ⟨q, hq, hqx⟩ := hb.mp (by simpa using hbt)
            simp_all
          simp [this]
      · simp only [hlt, ite_false, WP.spec_ok, Bool.false_eq_true, false_iff, not_and]
        intro h; scalar_tac
    | some r =>
      simp only
      step with running_count_spec as ⟨run, hrun⟩
      step with limit_spec as ⟨l, hl⟩
      have hl' : l.val = lim machine own := hl
      by_cases hge : run >= l
      · simp only [hge, ite_true, WP.spec_ok, Bool.false_eq_true, false_iff, not_and]
        intro hc
        have := hc.2.2.2.2
        rw [hget, ← hrun] at this
        scalar_tac
      · simp only [hge, ite_false]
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
          · intro h; subst h; exact ⟨hcp, hminp⟩
          · rintro ⟨hci, hmini⟩
            have := before_antisymm (hminp _ hci) (hmini _ hcp)
            scalar_tac

end heavy_queue.spec

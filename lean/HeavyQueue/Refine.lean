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

end heavy_queue.spec

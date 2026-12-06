import HeavyQueue.Decide
open Aeneas Aeneas.Std Result

/-! The words the theorems use, written as plain functions on the list of tickets.
Positions are list indices; `ts[k]!` is ticket `k`. -/

namespace heavy_queue.spec
open heavy_queue

abbrev Ticket := decide.Ticket

instance : Inhabited Ticket :=
  ⟨{ exclusive := false, started := false, repo := none, requested := none,
     priority := false, ages := false, enqueued := 0#u64 }⟩

/-- `effective_slots`: the machine-wide limit, lowered by a request. -/
def limOf (machine : Usize) (requested : Option Usize) : Nat :=
  match requested with
  | none => machine.val
  | some r => min r.val machine.val

/-- The limit of ticket `t`. -/
def lim (machine : Usize) (t : Ticket) : Nat := limOf machine t.requested

/-- Ticket `t` at position `p` counts as running: it started, or it is an older copy's
ticket inside its own limit. -/
def isRunning (machine : Usize) (p : Nat) (t : Ticket) : Bool :=
  t.started || (t.repo.isNone && decide (p < lim machine t))

/-- How many tickets at positions `p` and after count as running. -/
def runningFrom (machine : Usize) (ts : List Ticket) (p : Nat) : Nat :=
  if h : p < ts.length then
    (if isRunning machine p ts[p] then 1 else 0) + runningFrom machine ts (p + 1)
  else 0
termination_by ts.length - p

/-- How many tickets count as running. -/
def running (machine : Usize) (ts : List Ticket) : Nat := runningFrom machine ts 0

def inRepo (r : Usize) (t : Ticket) : Bool :=
  match t.repo with
  | some o => decide (o = r)
  | none => false

/-- How many running tickets at positions `p` and after belong to repository `r`. -/
def runInFrom (machine : Usize) (ts : List Ticket) (r : Usize) (p : Nat) : Nat :=
  if h : p < ts.length then
    (if isRunning machine p ts[p] && inRepo r ts[p] then 1 else 0) + runInFrom machine ts r (p + 1)
  else 0
termination_by ts.length - p

/-- How many running tickets belong to repository `r` (`per_repo[r]`). -/
def runIn (machine : Usize) (ts : List Ticket) (r : Usize) : Nat := runInFrom machine ts r 0

/-- AGED_SECONDS in ticks of 2^-22 seconds. -/
def AGED : Nat := 3600 * 2 ^ 22

/-- A priority ticket, or one whose owner ages it and that has waited AGED. Written as an
addition, since `Nat` subtraction stops at zero. -/
def urgent (now : Option U64) (t : Ticket) : Bool :=
  t.priority || (t.ages && match now with
    | none => false
    | some n => decide (t.enqueued.val + AGED ≤ n.val))

/-- The running tickets of `t`'s repository. -/
def repoLoad (machine : Usize) (ts : List Ticket) (t : Ticket) : Nat :=
  match t.repo with
  | some r => runIn machine ts r
  | none => 0

/-- The rank of `may_start`: 0 when urgent, otherwise 1 + the repository's running tickets. -/
def rank (machine : Usize) (now : Option U64) (ts : List Ticket) (k : Nat) : Nat :=
  if urgent now ts[k]! then 0 else 1 + repoLoad machine ts ts[k]!

/-- Ticket `k` is one the fair order may choose, given `run` running tickets: it waits, writes a
repository, no exclusive ticket is at or ahead of it, and its own limit leaves room. -/
def candidate (machine : Usize) (ts : List Ticket) (run : Nat) (k : Nat) : Prop :=
  k < ts.length ∧ ts[k]!.started = false ∧ ts[k]!.repo.isSome ∧
  (∀ q ≤ k, ts[q]!.exclusive = false) ∧ run < lim machine ts[k]!

/-- `a` comes no later than `b` in the order (rank, position). -/
def before (machine : Usize) (now : Option U64) (ts : List Ticket) (a b : Nat) : Prop :=
  rank machine now ts a < rank machine now ts b ∨
  (rank machine now ts a = rank machine now ts b ∧ a ≤ b)

/-- The rule `may_start` must follow, said declaratively. -/
def starts (machine : Usize) (now : Option U64) (ts : List Ticket) (i : Nat) : Prop :=
  if ts[i]!.exclusive then i = 0
  else match ts[i]!.repo with
    | none => i < lim machine ts[i]! ∧ ∀ q < i, ts[q]!.exclusive = false
    | some _ =>
      candidate machine ts (running machine ts) i ∧
      ∀ k, candidate machine ts (running machine ts) k → before machine now ts i k

end heavy_queue.spec

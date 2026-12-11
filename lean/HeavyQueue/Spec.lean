import HeavyQueue.Decide
open Aeneas Aeneas.Std Result

/-! The words the theorems use, written as plain functions on the list of tickets.
Positions are list indices; `ts[k]!` is ticket `k`. -/

namespace heavy_queue.spec
open heavy_queue

abbrev Ticket := decide.Ticket

instance : Inhabited Ticket :=
  ⟨{ exclusive := false, started := false, repo := none, kind := none, requested := none,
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

/-- How many running tickets at positions `p` and after are not priority tickets and belong to
repository `r`. -/
def runOthersInFrom (machine : Usize) (ts : List Ticket) (r : Usize) (p : Nat) : Nat :=
  if h : p < ts.length then
    (if isRunning machine p ts[p] && !ts[p].priority && inRepo r ts[p] then 1 else 0) +
      runOthersInFrom machine ts r (p + 1)
  else 0
termination_by ts.length - p

/-- How many running tickets of repository `r` are not priority tickets. -/
def runOthersIn (machine : Usize) (ts : List Ticket) (r : Usize) : Nat := runOthersInFrom machine ts r 0

def inKind (c : Usize) (t : Ticket) : Bool :=
  match t.kind with
  | some o => decide (o = c)
  | none => false

/-- How many running tickets at positions `p` and after are of kind `c`. -/
def kindFrom (machine : Usize) (ts : List Ticket) (c : Usize) (p : Nat) : Nat :=
  if h : p < ts.length then
    (if isRunning machine p ts[p] && inKind c ts[p] then 1 else 0) + kindFrom machine ts c (p + 1)
  else 0
termination_by ts.length - p

/-- How many running tickets are of kind `c`. -/
def runKind (machine : Usize) (ts : List Ticket) (c : Usize) : Nat := kindFrom machine ts c 0

/-- No running ticket is of `t`'s kind (元帥 msg_cb335872c5c3: one of a kind at a time). -/
def kindFree (machine : Usize) (ts : List Ticket) (t : Ticket) : Prop :=
  match t.kind with
  | none => True
  | some c => runKind machine ts c = 0

/-- AGED_SECONDS in ticks of 2^-22 seconds. -/
def AGED : Nat := 3600 * 2 ^ 22

/-- The owner ages the ticket and it has waited AGED. Written as an addition, since `Nat`
subtraction stops at zero. -/
def aged (now : Option U64) (t : Ticket) : Bool :=
  t.ages && match now with
    | none => false
    | some n => decide (t.enqueued.val + AGED ≤ n.val)

/-- The tier: 0 for a priority ticket, 1 for one that waited AGED, 2 for the rest. -/
def tierOf (now : Option U64) (t : Ticket) : Nat :=
  if t.priority then 0 else if aged now t then 1 else 2

/-- How many tickets at positions `p` and after run and are not priority tickets. -/
def othersFrom (machine : Usize) (ts : List Ticket) (p : Nat) : Nat :=
  if h : p < ts.length then
    (if isRunning machine p ts[p] && !ts[p].priority then 1 else 0) + othersFrom machine ts (p + 1)
  else 0
termination_by ts.length - p

/-- How many running tickets are not priority tickets. -/
def othersRunning (machine : Usize) (ts : List Ticket) : Nat := othersFrom machine ts 0

/-- The running tickets of `t`'s repository. -/
def repoLoad (machine : Usize) (ts : List Ticket) (t : Ticket) : Nat :=
  match t.repo with
  | some r => runIn machine ts r
  | none => 0

/-- The running tickets of `t`'s repository that are not priority tickets. -/
def repoOthersLoad (machine : Usize) (ts : List Ticket) (t : Ticket) : Nat :=
  match t.repo with
  | some r => runOthersIn machine ts r
  | none => 0

/-- What the order compares inside a tier: nothing in the tier of tickets that waited AGED, which
goes by queue order alone; the repository's running tickets in the priority tier; and in the last
tier only those of them that are not priority tickets (元帥 msg_b61c9b41b546). -/
def loadOf (machine : Usize) (now : Option U64) (ts : List Ticket) (k : Nat) : Nat :=
  if tierOf now ts[k]! = 1 then 0
  else if tierOf now ts[k]! = 0 then repoLoad machine ts ts[k]!
  else repoOthersLoad machine ts ts[k]!

/-- Ticket `k` waits, writes a repository, no exclusive ticket is at or ahead of it, its own
limit leaves room, given `run` running tickets, and no ticket of its kind runs. -/
def hasRoom (machine : Usize) (ts : List Ticket) (run : Nat) (k : Nat) : Prop :=
  k < ts.length ∧ ts[k]!.started = false ∧ ts[k]!.repo.isSome ∧
  (∀ q ≤ k, ts[q]!.exclusive = false) ∧ run < lim machine ts[k]! ∧ kindFree machine ts ts[k]!

/-- The tiers `waiting` looks for: the tier of tickets that waited AGED, or every tier but priority. -/
def sought (agedOnly : Bool) (level : Nat) : Prop :=
  if agedOnly then level = 1 else level ≠ 0

/-- A sought ticket waits with room. -/
def waitingFor (machine : Usize) (now : Option U64) (ts : List Ticket) (run : Nat) (agedOnly : Bool) : Prop :=
  ∃ k, hasRoom machine ts run k ∧ sought agedOnly (tierOf now ts[k]!)

/-- Priority tickets may take a slot. With two slots or more: no other ticket waits, or one of
them already runs, or a slot stays free after the priority ticket. With one slot: not right after
a priority start (`last`) while a ticket that waited AGED waits. -/
def prioAllowed (machine : Usize) (now : Option U64) (ts : List Ticket) (run : Nat) (last : Bool) : Prop :=
  if 2 ≤ machine.val then
    ¬ waitingFor machine now ts run false ∨ 0 < othersRunning machine ts ∨ run + 1 < machine.val
  else ¬ (last = true ∧ waitingFor machine now ts run true)

/-- Ticket `k` may be chosen: it has room, and when it is a priority ticket, priority tickets may
take a slot (`al`). -/
def candidate (machine : Usize) (now : Option U64) (ts : List Ticket) (run : Nat) (al : Prop) (k : Nat) : Prop :=
  hasRoom machine ts run k ∧ (tierOf now ts[k]! = 0 → al)

/-- `a` comes no later than `b` in the order (tier, load, position). -/
def before (machine : Usize) (now : Option U64) (ts : List Ticket) (a b : Nat) : Prop :=
  tierOf now ts[a]! < tierOf now ts[b]! ∨
  (tierOf now ts[a]! = tierOf now ts[b]! ∧
    (loadOf machine now ts a < loadOf machine now ts b ∨
      (loadOf machine now ts a = loadOf machine now ts b ∧ a ≤ b)))

/-- The rule `may_start` must follow, said declaratively. -/
def starts (machine : Usize) (now : Option U64) (last : Bool) (ts : List Ticket) (i : Nat) : Prop :=
  if ts[i]!.exclusive then i = 0
  else match ts[i]!.repo with
    | none => i < lim machine ts[i]! ∧ ∀ q < i, ts[q]!.exclusive = false
    | some _ =>
      candidate machine now ts (running machine ts) (prioAllowed machine now ts (running machine ts) last) i ∧
      ∀ k, candidate machine now ts (running machine ts) (prioAllowed machine now ts (running machine ts) last) k →
        before machine now ts i k

end heavy_queue.spec

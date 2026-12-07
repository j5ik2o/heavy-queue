"""Run the decider's pass (start what may start, until nothing more may) with kind tickets over
queues that change between passes, and print what each scenario shows.

Usage: python3 -I scripts/simulate_kinds.py
"""

from __future__ import annotations

import dataclasses
import random
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "oracle"))

import check_pr_queue_rules as old  # noqa: E402
import kind_rule  # noqa: E402
import tiered_rule  # noqa: E402

AGED = old.AGED_SECONDS
NOW = 1_000_000.0


def ticket(name, repo, priority=False, waited=60.0, started=False, exclusive=False, now=NOW):
    return old.Ticket(name, 1, "/w", now - waited, exclusive, None, False, started, repo,
                      priority="bug:#1" if priority else None, ages=True)


def run_pass(tickets, machine, state, kinds, now=NOW, exclusive_kinds=False):
    """`exclusive_kinds` is today's rule: every kind ticket is an exclusive one."""
    started = []
    if exclusive_kinds:
        tickets[:] = [dataclasses.replace(t, exclusive=True) if t.name in kinds else t for t in tickets]
    while True:
        i = next((i for i in range(len(tickets)) if not tickets[i].started and kind_rule.may_start(
            tickets, i, machine, now, state["last_priority"], {} if exclusive_kinds else kinds)), None)
        if i is None:
            return started
        tickets[i] = dataclasses.replace(tickets[i], started=True)
        state["last_priority"] = bool(tickets[i].priority)
        started.append(tickets[i].name)


def tonight(exclusive_kinds: bool) -> tuple[int, int]:
    """19:39 on 12/7, limit 5: a stream of plain tickets with a Lean or Apalache ticket every
    fourth; each run lasts 1 to 4 passes. Returns (passes with no start while tickets waited and a
    slot was free, longest wait of a plain ticket in passes)."""
    rng = random.Random(1207)
    queue, kinds, state, idle, longest, born = [], {}, {"last_priority": False}, 0, 0, {}
    ends = {}
    for step in range(300):
        now = NOW + 60 * step
        queue = [t for t in queue if not (t.started and ends[t.name] <= step)]
        for n in range(rng.randint(0, 2)):
            name = f"t{step}.{n}"
            kind = rng.choice((None, None, None, "lean", "apalache"))
            if kind:
                kinds[name] = kind
            queue.append(ticket(name, rng.choice(("fraktor", "takt", "fraktory")), now=now, waited=0))
            born[name] = step
        got = run_pass(queue, 5, state, kinds, now=now, exclusive_kinds=exclusive_kinds)
        for name in got:
            ends[name] = step + rng.randint(1, 4)
            if name not in kinds:
                longest = max(longest, step - born[name])
        running = sum(1 for t in queue if t.started)
        if not got and running < 5 and any(not t.started for t in queue):
            idle += 1
    return idle, longest


def priority_stream(guard: str) -> str:
    """Limit 5. "A" is a Lean ticket that waited two hours. A priority Lean ticket arrives at every
    pass and every run ends before the next pass. Does A start?"""
    state, kinds = {"last_priority": False}, {"A": "lean"}
    queue, starts = [ticket("A", "fraktor", waited=2 * AGED)], []
    for step in range(20):
        queue = [t for t in queue if not t.started]
        name = f"P{step}"
        kinds[name] = "lean"
        queue.append(ticket(name, "fraktor", priority=True, waited=1))
        if guard == "no priority kind":
            queue = [dataclasses.replace(t, priority=None) if t.name.startswith("P") else t for t in queue]
        starts += run_pass(queue, 5, state, kinds)
    return f"A starts at start {starts.index('A')}" if "A" in starts else f"A never starts in {len(starts)} starts"


def main() -> int:
    print("== 12/7 19:39 shape, limit 5, one ticket in four is Lean or Apalache, 300 passes")
    for label, exclusive in (("today (kind tickets are exclusive)", True), ("kind tickets", False)):
        idle, longest = tonight(exclusive)
        print(f"  {label}: passes with a free slot, waiting tickets and no start {idle}; longest wait of a plain ticket {longest} passes")
    print("== a priority Lean ticket arrives at every pass; A is a Lean ticket that waited 2 hours")
    for guard in ("none", "no priority kind"):
        print(f"  {guard}: {priority_stream(guard)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())

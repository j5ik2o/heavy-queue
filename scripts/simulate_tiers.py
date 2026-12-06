"""Run the decider's pass (start what may start, until nothing more may) over queues that change
between passes, with the pinned rule and the tiered rule, and print what each scenario shows.

Usage: python3 -I scripts/simulate_tiers.py
"""

from __future__ import annotations

import dataclasses
import random
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "oracle"))

import check_pr_queue_rules as old  # noqa: E402
import tiered_rule as new  # noqa: E402

AGED = old.AGED_SECONDS
NOW = 1_000_000.0


def ticket(name: str, repo: str, priority: bool = False, waited: float = 60.0, started: bool = False):
    return old.Ticket(name, 1, "/w", NOW - waited, False, None, False, started, repo,
                      priority="bug:#1" if priority else None, ages=True)


def pass_old(tickets, machine, now=NOW):
    started = []
    while True:
        i = next((i for i in range(len(tickets)) if not tickets[i].started and old.may_start(tickets, i, machine, now)), None)
        if i is None:
            return started
        tickets[i] = dataclasses.replace(tickets[i], started=True)
        started.append(tickets[i].name)


def pass_new(tickets, machine, state, now=NOW, aged_order="per_repo"):
    started = []
    while True:
        i = next((i for i in range(len(tickets)) if not tickets[i].started
                  and new.may_start(tickets, i, machine, now, state["last_priority"], aged_order=aged_order)), None)
        if i is None:
            return started
        tickets[i] = dataclasses.replace(tickets[i], started=True)
        state["last_priority"] = bool(tickets[i].priority)
        started.append(tickets[i].name)


def shape_0405() -> None:
    print("== 04:05: limit 4, fraktor runs 1, two priority tickets, three other repositories")
    for label, waited in (("others queued later, not aged", 60.0), ("others queued earlier and aged", 2 * AGED)):
        queue = [ticket("fraktor-running", "fraktor", started=True)]
        others = [ticket(f"other{i}", f"repo{i}", waited=waited) for i in range(3)]
        prio = [ticket("salp-2", "fraktor", priority=True, waited=600), ticket("madtom-2", "fraktor", priority=True, waited=600)]
        order = queue + (others + prio if waited > AGED else prio + others)
        print(f"  {label}: old starts {pass_old(list(order), 4)}; "
              f"tiered starts {pass_new(list(order), 4, {'last_priority': False})}")


def alternation_at_limit_one() -> None:
    print("== limit 1: priority and aged tickets keep coming; the order of starts")
    for rule in ("old", "tiered"):
        state, queue, order = {"last_priority": False}, [], []
        for step in range(8):
            queue = [t for t in queue if not t.started]
            queue += [ticket(f"p{step}", "fraktor", priority=True, waited=10), ticket(f"a{step}", f"r{step}", waited=2 * AGED)]
            queue.sort(key=lambda t: t.enqueued)
            got = pass_old(queue, 1) if rule == "old" else pass_new(queue, 1, state)
            order += got
        print(f"  {rule}: {' '.join(order)}")


def per_repo_starvation(aged_order: str) -> list[str]:
    """Limit 2. fraktor always runs a priority ticket (the priority cap is 1). "A" (fraktor) waited
    over an hour; other repositories keep supplying tickets that waited over an hour."""
    state, queue, starts = {"last_priority": True}, [ticket("A", "fraktor", waited=3 * AGED)], []
    for step in range(10):
        queue = [t for t in queue if not t.started]
        queue.append(ticket(f"P{step}", "fraktor", priority=True, waited=1))
        queue.append(ticket(f"G{step}", f"g{step}", waited=2 * AGED))
        queue.sort(key=lambda t: t.enqueued)
        starts += pass_new(queue, 2, state, aged_order=aged_order)
        # Every run ends before the next pass.
    return starts


def random_adversary(aged_order: str, seed: int, steps: int = 400) -> int:
    """Random arrivals and ends; returns the longest wait, in passes, of a ticket that waited over an hour."""
    rng = random.Random(seed)
    state, queue, now, waited_since, longest = {"last_priority": False}, [], NOW, {}, 0
    machine = rng.choice((1, 2, 3, 4))
    for step in range(steps):
        now += 60
        queue = [t for t in queue if not (t.started and rng.random() < 0.5)]
        for _ in range(rng.randint(0, 2)):
            queue.append(old.Ticket(f"t{step}-{rng.random():.6f}", 1, "/w", now, False, None, False, False,
                                    rng.choice(("fraktor", "takt", "other")),
                                    priority="bug:#1" if rng.random() < 0.4 else None, ages=True))
        pass_new(queue, machine, state, now=now, aged_order=aged_order)
        for t in queue:
            if not t.started and new.aged(t, now):
                waited_since.setdefault(t.name, step)
                longest = max(longest, step - waited_since[t.name])
    return longest


def main() -> int:
    shape_0405()
    alternation_at_limit_one()
    print("== limit 2, per-repository order in the over-an-hour tier: does A start?")
    for order in ("per_repo", "oldest"):
        starts = per_repo_starvation(order)
        print(f"  {order}: A {'starts at ' + str(starts.index('A')) if 'A' in starts else 'never starts'}; starts {' '.join(starts[:14])} …")
    print("== random arrivals and ends, 300 runs: longest wait in passes of a ticket over an hour")
    for order in ("per_repo", "oldest"):
        print(f"  {order}: {max(random_adversary(order, seed) for seed in range(300))}")
    return 0


if __name__ == "__main__":
    sys.exit(main())

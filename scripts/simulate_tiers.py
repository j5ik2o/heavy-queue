"""Run the decider's pass (start what may start, until nothing more may) over queues that change
between passes, with the pinned rule and the tiered rule, and print what each scenario shows.
Exits 1 when a ticket that is not a priority one waits AGED in the saturated scenario.

Usage: python3 -I scripts/simulate_tiers.py
"""

from __future__ import annotations

import dataclasses
import random
import statistics
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "oracle"))

import check_pr_queue_rules as old  # noqa: E402
import kind_rule  # noqa: E402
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


# The 2026-12-11 shape (report-heavy-queue-lean-starvation.md §6.4): limit 4, one pass a minute,
# fraktor sends priority tickets almost all the time. Per minute: arrivals, repository, priority,
# kind, minutes it runs.
SATURATED = {
    "Fprio": (0.8, "fraktor", True, None, (1, 4)),
    "Flean": (0.08, "fraktor", False, "lean", (1, 3)),
    "Fplain": (0.05, "fraktor", False, None, (1, 4)),
    "Oplain": (0.5, "other", False, None, (1, 4)),
    "Olean": (0.08, "other", False, "lean", (1, 3)),
}


def saturated(seed: int, passes: int = 1500, machine: int = 4) -> dict[str, list[int]]:
    """Minutes each ticket waited, by class; a ticket still waiting at the end counts what it waited so far."""
    rng = random.Random(seed)
    queue, kinds, born, ends, waits = [], {}, {}, {}, {}
    for step in range(passes):
        now = NOW + 60 * step
        queue = [t for t in queue if not (t.started and ends[t.name] <= step)]
        for cls, (rate, repo, priority, kind, _) in SATURATED.items():
            for k in range(sum(1 for _ in range(4) if rng.random() < rate / 4)):
                name = f"{cls}{step}.{k}"
                queue.append(old.Ticket(name, 1, "/w", now, False, None, False, False,
                                        repo if repo != "other" else rng.choice(("a", "b", "c")),
                                        priority="x:#1" if priority else None, ages=True))
                if kind:
                    kinds[name] = kind
                born[name] = (step, cls)
        while (i := new.next_index(queue, machine, now, False, kind_rule.blocked(queue, machine, kinds))) is not None:
            queue[i] = dataclasses.replace(queue[i], started=True)
            start, cls = born[queue[i].name]
            waits.setdefault(cls, []).append(step - start)
            ends[queue[i].name] = step + rng.randint(*SATURATED[cls][4])
    for t in queue:
        if not t.started:
            start, cls = born[t.name]
            waits.setdefault(cls, []).append(passes - start)
    return waits


def saturated_by_fraktor_priority() -> bool:
    """fraktor's tickets that are not priority ones leave the AGED floor, and no class reaches it."""
    print("== 12/11 shape, limit 4, 5 seeds x 1500 passes of a minute: minutes waited p50/p95/max")
    waits: dict[str, list[int]] = {}
    for seed in range(5):
        for cls, got in saturated(seed).items():
            waits.setdefault(cls, []).extend(got)
    aged_passes = int(AGED // 60)
    ok = True
    for cls, got in sorted(waits.items()):
        p95 = sorted(got)[int(0.95 * len(got)) - 1]
        print(f"  {cls}: n={len(got)} {statistics.median(got):.0f}/{p95}/{max(got)}")
        ok &= max(got) < aged_passes and not (cls.startswith("F") and cls != "Fprio" and p95 >= aged_passes)
    print(f"  {'every class starts before it waits AGED' if ok else 'a ticket waited AGED'}")
    return ok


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
    return 0 if saturated_by_fraktor_priority() else 1


if __name__ == "__main__":
    sys.exit(main())

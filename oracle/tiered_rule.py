"""The tiered rule of 2026-12-07 (元帥, msg_eb12bafbaab8), written from its text as a reference for
the Rust decision. It reuses the pinned rule's Ticket and limits.

1. Tiers: priority, then waited over AGED_SECONDS, then the rest. Inside a tier, the ticket whose
   repository runs the fewest tickets first, the earlier one among equals; the waited-over tier
   goes by queue position alone (元帥 msg_07be4ba44e69, option a), so none of it waits forever.
   `aged_order="per_repo"` keeps the per-repository order there (option b, for the simulation).
   In the last tier only the repository's running tickets that are not priority tickets count, so
   a repository's own priority tickets do not hold back its other tickets (元帥 msg_b61c9b41b546).
2. With two slots or more, the last free slot is kept for a ticket that is not a priority ticket
   only while such a ticket waits and none of them runs, so at least one of them can run;
   otherwise priority tickets may use every slot (元帥 msg_ba34bf024aad and msg_0e210c9356a1).
   With `machine == 1`, a priority ticket does not start right after a priority start while a
   ticket that waited over AGED_SECONDS waits (`last_priority` is the class of the decider's last
   start).
3. Exclusive tickets and tickets of older copies (no repository) are judged as before.
"""

from __future__ import annotations

from collections import Counter
from collections.abc import Sequence

from check_pr_queue_rules import AGED_SECONDS, Ticket, effective_slots


def aged(ticket: Ticket, now: float | None) -> bool:
    return ticket.ages and now is not None and now - ticket.enqueued >= AGED_SECONDS


def tier(ticket: Ticket, now: float | None) -> int:
    return 0 if ticket.priority else 1 if aged(ticket, now) else 2


def next_index(
    tickets: Sequence[Ticket], machine: int, now: float | None, last_priority: bool,
    skip: frozenset[str] = frozenset(), aged_order: str = "oldest",
) -> int | None:
    def limit(ticket: Ticket) -> int:
        return effective_slots(machine, ticket.requested)

    running = [
        t for position, t in enumerate(tickets) if t.started or (t.repo is None and position < limit(t))
    ]
    per_repo = Counter(t.repo for t in running)
    others_per_repo = Counter(t.repo for t in running if not t.priority)
    candidates = []
    for position, t in enumerate(tickets):
        if t.exclusive:
            break
        if t.started or t.repo is None or t.name in skip or len(running) >= limit(t):
            continue
        candidates.append((tier(t, now), position, t))
    others_waiting = any(level != 0 for level, _, _ in candidates)
    aged_waiting = any(level == 1 for level, _, _ in candidates)
    others_running = sum(1 for t in running if not t.priority)

    def allowed(level: int) -> bool:
        if level != 0:
            return True
        if machine >= 2:
            return not others_waiting or others_running > 0 or len(running) + 1 < machine
        return not (last_priority and aged_waiting)

    keys = []
    for level, position, t in candidates:
        if not allowed(level):
            continue
        if level == 1 and aged_order == "oldest":
            load = 0
        elif level == 2:
            load = others_per_repo[t.repo]
        else:
            load = per_repo[t.repo]
        keys.append(((level, load, position), position))
    return min(keys)[1] if keys else None


def may_start(
    tickets: Sequence[Ticket], index: int, machine: int, now: float | None, last_priority: bool,
    skip: frozenset[str] = frozenset(), aged_order: str = "oldest",
) -> bool:
    def limit(ticket: Ticket) -> int:
        return effective_slots(machine, ticket.requested)

    own = tickets[index]
    if own.exclusive:
        return index == 0
    if own.repo is None:
        ahead = tickets[:index]
        return len(ahead) < limit(own) and not any(t.exclusive for t in ahead)
    running = [t for position, t in enumerate(tickets) if t.started or (t.repo is None and position < limit(t))]
    if len(running) >= limit(own):
        return False
    return next_index(tickets, machine, now, last_priority, skip, aged_order) == index

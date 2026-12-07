"""Kind tickets (元帥 msg_cb335872c5c3), written from its text as a reference for the Rust decision.

A ticket may name a kind (`heavy-queue run --kind lean|apalache`). Two tickets of one kind never
run at once; tickets of other kinds and tickets of no kind run beside them up to the limit. A
ticket whose kind runs waits without holding anything: the others pass it. Everything else is the
tiered rule (tiered_rule.py), unchanged.

Written as the tiered rule's `skip`: a waiting ticket whose kind already runs is never chosen and
does not count as waiting. This is a different formulation from the check inside src/decide.rs.
"""

from __future__ import annotations

from collections.abc import Mapping, Sequence

import tiered_rule
from check_pr_queue_rules import Ticket, effective_slots


def running_kinds(tickets: Sequence[Ticket], machine: int, kinds: Mapping[str, str]) -> set[str]:
    return {
        kinds[t.name] for position, t in enumerate(tickets)
        if t.name in kinds and (t.started or (t.repo is None and position < effective_slots(machine, t.requested)))
    }


def blocked(tickets: Sequence[Ticket], machine: int, kinds: Mapping[str, str]) -> frozenset[str]:
    busy = running_kinds(tickets, machine, kinds)
    return frozenset(t.name for t in tickets if not t.started and kinds.get(t.name) in busy)


def may_start(
    tickets: Sequence[Ticket], index: int, machine: int, now: float | None, last_priority: bool,
    kinds: Mapping[str, str], skip: frozenset[str] = frozenset(),
) -> bool:
    own = tickets[index]
    if own.exclusive or own.repo is None:
        return tiered_rule.may_start(tickets, index, machine, now, last_priority, skip)
    return tiered_rule.may_start(tickets, index, machine, now, last_priority, skip | blocked(tickets, machine, kinds))

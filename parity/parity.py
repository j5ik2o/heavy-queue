"""Compare the Rust decision with the reference rules on random queues, at every index: the kind
rule (oracle/kind_rule.py), which on queues with no kind ticket is the tiered rule
(oracle/tiered_rule.py), which on plain queues must answer as the pinned rule.

Usage: python3 -I parity/parity.py <decide-cases binary> [cases per generator]
Set HEAVY_QUEUE_PARITY_SKIP_INSTALLED=1 to verify only the repository snapshot without comparing
against ~/.local/lib/heavy-queue/check_pr_queue_rules.py.
"""

from __future__ import annotations

import dataclasses
import hashlib
import os
import random
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
ORACLE = ROOT / "oracle"
INSTALLED = Path.home() / ".local/lib/heavy-queue/check_pr_queue_rules.py"
sys.path.insert(0, str(ORACLE))

import check_pr_queue_rules as rules  # noqa: E402
import kind_rule  # noqa: E402
import tiered_rule  # noqa: E402
from check_pr_queue_test import mixed_queues  # noqa: E402

REAL_NOW = 1_796_567_479.233888


def sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def pinned() -> None:
    expected = (ORACLE / "check_pr_queue_rules.py.sha256").read_text().strip()
    got = sha256(ORACLE / "check_pr_queue_rules.py")
    assert got == expected, f"oracle snapshot changed: {got}"
    if os.environ.get("HEAVY_QUEUE_PARITY_SKIP_INSTALLED") == "1":
        return
    if INSTALLED.exists():
        installed = sha256(INSTALLED)
        assert installed == expected, f"{INSTALLED} drifted from the snapshot ({installed}); re-pin before comparing"


def broad_queues(count: int, seed: int):
    """Exclusive tickets, requests 0, -1 and above the limit, now=None, four repositories, empty
    priorities, and waits within a millisecond of AGED_SECONDS on present-day clock values."""
    chooser = random.Random(seed)
    edges = (0.0, 2.0 ** -22, -(2.0 ** -22), 0.0005, -0.0005, 0.001, -0.001)
    for _ in range(count):
        now = REAL_NOW + chooser.random() * 1000
        tickets = []
        for position in range(chooser.randint(1, 10)):
            waited = chooser.choice((
                60.0, 2 * rules.AGED_SECONDS, rules.AGED_SECONDS + chooser.choice(edges), -5.0,
                chooser.random() * 2 * rules.AGED_SECONDS,
            ))
            repo = chooser.choice((None, "o/a", "o/b", "o/c", "github.com:x/y"))
            tickets.append(rules.Ticket(
                f"{position:02d}", 1, "/w", now - waited,
                exclusive=chooser.random() < 0.1,
                requested=chooser.choice((None, None, None, 0, 1, 2, 9, -1)),
                legacy=False,
                started=chooser.random() < 0.3,
                repo=repo,
                priority=chooser.choice((None, None, None, "bug:#1", "")),
                ages=chooser.random() < 0.7,
            ))
        yield tickets, chooser.randint(0, 6), None if chooser.random() < 0.15 else now


def priority_queues(count: int, seed: int):
    """Only priority tickets wait (some tickets of either kind run); then the same queue with a
    ticket that is not a priority ticket queued last."""
    chooser = random.Random(seed)
    for _ in range(count):
        now = REAL_NOW + chooser.random() * 1000
        tickets = []
        for position in range(chooser.randint(1, 8)):
            started = chooser.random() < 0.4
            tickets.append(rules.Ticket(
                f"{position:02d}", 1, "/w", now - chooser.choice((60.0, 2 * rules.AGED_SECONDS)),
                exclusive=False, requested=chooser.choice((None, None, 1, 9)), legacy=False, started=started,
                repo=chooser.choice(("o/a", "o/b", "o/c")),
                priority="bug:#1" if (not started or chooser.random() < 0.5) else None, ages=True,
            ))
        machine, last = chooser.randint(1, 5), chooser.random() < 0.5
        yield tickets, machine, now, last
        late = rules.Ticket("99", 1, "/w", now - chooser.choice((60.0, 2 * rules.AGED_SECONDS)), False, None,
                            False, False, chooser.choice(("o/a", "o/d")), ages=True)
        yield tickets + [late], machine, now, last


def kind_queues(count: int, seed: int):
    """Lean and Apalache tickets, some running, beside plain, priority, aged, exclusive and older
    copies' tickets; a kind ticket may also be a priority one (the decider drops that priority at
    the boundary, the rule still answers for it)."""
    chooser = random.Random(seed)
    for tickets, machine, now in broad_queues(count, seed):
        kinds = {t.name: chooser.choice(("lean", "apalache")) for t in tickets if chooser.random() < 0.5}
        yield tickets, machine, now, kinds


def kind_slot_queues(count: int, seed: int):
    """The last free slot, with only priority tickets running (one of them Lean): a Lean ticket that
    is not a priority one waits behind its running kind, and a priority ticket waits. The waiting
    Lean ticket cannot start, so it must not keep the last slot from the priority ticket."""
    chooser = random.Random(seed)
    for _ in range(count):
        now = REAL_NOW + chooser.random() * 1000
        machine = chooser.randint(2, 4)
        tickets, kinds = [], {}
        for position in range(machine - 1):
            tickets.append(rules.Ticket(f"{position:02d}", 1, "/w", now - 60, False, None, False, True,
                                        chooser.choice(("o/a", "o/b")), priority="bug:#1", ages=True))
        kinds[tickets[0].name] = "lean"
        waiting = [
            rules.Ticket("50", 1, "/w", now - chooser.choice((60.0, 2 * rules.AGED_SECONDS)), False, None, False, False,
                         "o/c", ages=True),
            rules.Ticket("51", 1, "/w", now - 30, False, None, False, False, "o/d", priority="bug:#2", ages=True),
        ]
        kinds["50"] = "lean"
        chooser.shuffle(waiting)
        yield tickets + waiting, machine, now, kinds


def text(value: str | None) -> str:
    return "-" if value is None else "x" + value.encode().hex()


def line(tickets, machine: int, now: float | None, skip: frozenset[str] = frozenset(), last: bool = False,
         kinds: dict[str, str] | None = None) -> str:
    kinds = kinds or {}
    fields = [str(machine), "-" if now is None else repr(now), str(int(last)), str(len(tickets))]
    for t in tickets:
        fields += [
            str(int(t.exclusive)), str(int(t.started)), text(t.repo), text(kinds.get(t.name)),
            "-" if t.requested is None else str(t.requested), text(t.priority), str(int(t.ages)), repr(t.enqueued), str(int(t.name in skip)),
        ]
    return " ".join(fields)


def plain(tickets, now) -> bool:
    """No priority ticket and none that waited AGED_SECONDS: the tiered rule must answer as the pinned one."""
    return not any(t.priority or tiered_rule.aged(t, now) for t in tickets)


def main() -> int:
    pinned()
    binary, count = sys.argv[1], int(sys.argv[2]) if len(sys.argv) > 2 else 20000
    chooser = random.Random(2289)
    cases = [("mixed_queues", (*c, frozenset(), False, {})) for c in mixed_queues(rules, 3000, seed=1504)]
    for seed in range(5):
        cases += [(f"broad:{seed}", (*c, frozenset(), chooser.random() < 0.5, {})) for c in broad_queues(count, seed)]
    for seed in range(5, 7):
        cases += [
            (f"skip:{seed}", (t, m, now, frozenset(x.name for x in t if chooser.random() < 0.3), chooser.random() < 0.5, {}))
            for t, m, now in broad_queues(count, seed)
        ]
    cases += [("priority-only", (t, m, now, frozenset(), last, {})) for t, m, now, last in priority_queues(count, 7)]
    for seed in range(8, 11):
        cases += [
            (f"kind:{seed}", (t, m, now, frozenset(x.name for x in t if chooser.random() < 0.1), chooser.random() < 0.5, k))
            for t, m, now, k in kind_queues(count, seed)
        ]
    cases += [(f"kind-slot:11", (t, m, now, frozenset(), chooser.random() < 0.5, k)) for t, m, now, k in kind_slot_queues(2000, 11)]
    # The kind rule is the reference; with no kind ticket the tiered rule must agree with it, and on
    # plain queues the pinned rule too.
    expected, unpinned, untiered = [], 0, 0
    for _, (t, m, now, skip, last, kinds) in cases:
        answer = [kind_rule.may_start(t, i, m, now, last, kinds, skip) for i in range(len(t))]
        if not kinds and answer != [tiered_rule.may_start(t, i, m, now, last, skip) for i in range(len(t))]:
            untiered += 1
        if plain(t, now) and not kinds:
            pinned_answer = [rules.may_start(t, i, m, now, skip) for i in range(len(t))]
            if pinned_answer != answer:
                unpinned += 1
        expected.append(" ".join("1" if a else "0" for a in answer))
    feed = "\n".join(line(t, m, now, skip, last, kinds) for _, (t, m, now, skip, last, kinds) in cases) + "\n"
    got = subprocess.run([binary], input=feed, capture_output=True, text=True, check=True).stdout.splitlines()
    assert len(got) == len(cases), (len(got), len(cases))
    mismatches = [(name, case, e, g) for (name, case), e, g in zip(cases, expected, got) if e != g]
    starts = sum(e.count("1") for e in expected)
    indices = sum(len(case[0]) for _, case in cases)
    plain_cases = sum(1 for _, (t, _, now, _, _, kinds) in cases if plain(t, now) and not kinds)
    kind_cases = [(name, case) for name, case in cases if case[5]]
    blocked = sum(1 for _, (t, m, _, _, _, kinds) in kind_cases if kind_rule.blocked(t, m, kinds))
    print(f"cases {len(cases)} indices {indices} starts {starts} mismatches {len(mismatches)}")
    print(f"kind cases {len(kind_cases)}, of which a waiting ticket's kind runs: {blocked}")
    print(f"cases with no kind ticket where the kind reference differs from the tiered one: {untiered}")
    print(f"plain cases {plain_cases}, where the tiered reference differs from the pinned rule: {unpinned}")
    for name, case, e, g in mismatches[:5]:
        print(f"{name}: reference {e} rust {g}\n  {line(*case)}")
    return 1 if mismatches or unpinned or untiered else 0


if __name__ == "__main__":
    sys.exit(main())

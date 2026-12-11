"""Break the rule in src/decide.rs one way at a time and run each copy through the same steps:
extract with Charon and Aeneas, check the Lean proofs, compare with the Python rule.

Usage: python3 -I scripts/mutants.py [name...]   (results in target/mutants/RESULTS.md)

STEPS (default "lean,parity") picks the steps: "lean" extracts and builds the proofs (Charon,
Aeneas and lake: a Lean ticket), "parity" compares with the reference and checks the properties
(cargo: a plain ticket). Run each in its own ticket and read both RESULTS-<steps>.md.
"""

from __future__ import annotations

import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
WORK = ROOT / "target" / "mutants"

MUTANTS = [
    ("M0", "baseline: no change", None, None),
    ("M1", "one past the limit: `>=` to `>` in may_start and in has_room",
     [("if running >= limit(machine, own.requested)", "if running > limit(machine, own.requested)"),
      ("if ticket.started || running >= limit(machine, ticket.requested) {", "if ticket.started || running > limit(machine, ticket.requested) {")], None),
    ("M1a", "one past the limit in may_start only (chosen still checks each candidate's limit)",
     [("if running >= limit(machine, own.requested)", "if running > limit(machine, own.requested)")], None),
    ("M2", "the last slot is never used by priority, even when only priority waits",
     [("!others_waiting || others_running > 0 || running + 1 < machine", "running + 1 < machine")], None),
    ("M2b", "a freed slot goes to priority while another ticket waits and none of them runs",
     [("!others_waiting || others_running > 0 || running + 1 < machine", "true")], None),
    ("M3", "no turns at one slot", [("!(last_priority && aged_waiting)", "true")], None),
    ("M4", "priority and aged tickets in one tier", [("        TIER_AGED\n    } else {\n        TIER_OTHER", "        TIER_PRIORITY\n    } else {\n        TIER_OTHER")], None),
    ("M5", "per-repository order in the aged tier", [("    if level == TIER_AGED {\n        0\n    } else if", "    if false {\n        0\n    } else if")], None),
    ("M6", "ties go to the later ticket", [("level == best_tier && count < best_load", "level == best_tier && count <= best_load")], None),
    ("M7", "an exclusive ticket no longer stops the order",
     [("        let ticket = &tickets[position];\n        if ticket.exclusive {\n            break;\n        }\n", "        let ticket = &tickets[position];\n")], None),
    ("M8", "repository load ignored",
     [("        running_in_repo(tickets, machine, repo)\n    } else {\n        running_others_in_repo(tickets, machine, repo)\n    }\n}",
       "        0\n    } else {\n        0\n    }\n}")], None),
    ("D1", "the last tier counts the repository's priority tickets too (the rule before msg_b61c9b41b546)",
     [("        running_others_in_repo(tickets, machine, repo)\n    }\n}", "        running_in_repo(tickets, machine, repo)\n    }\n}")], None),
    ("D2", "the priority tier counts only the repository's tickets that are not priority tickets",
     [("    } else if level == TIER_PRIORITY {\n        running_in_repo(tickets, machine, repo)",
       "    } else if level == TIER_PRIORITY {\n        running_others_in_repo(tickets, machine, repo)")], None),
    ("D3", "running_others_in_repo counts priority tickets",
     [("if is_running(ticket, position, machine) && !ticket.priority {\n            match ticket.repo {",
       "if is_running(ticket, position, machine) {\n            match ticket.repo {")], None),
    ("M9", "older copy's ticket one past its position limit",
     [("None => index < limit(machine, own.requested) && !exclusive_before(tickets, index),",
       "None => index <= limit(machine, own.requested) && !exclusive_before(tickets, index),")], None),
    ("K1", "two of a kind: a ticket whose kind runs may start",
     [("Some(kind) => running_of_kind(tickets, machine, kind) == 0,", "Some(_) => true,")], None),
    ("K2", "a waiting ticket whose kind runs stops the order, as an exclusive ticket does",
     [("        let ticket = &tickets[position];\n        if ticket.exclusive {\n            break;\n        }\n        if has_room(",
       "        let ticket = &tickets[position];\n        if ticket.exclusive || (!ticket.started && !kind_free(tickets, machine, ticket)) {\n            break;\n        }\n        if has_room(")], None),
    ("K3", "a ticket whose kind runs still counts as waiting (holds the last slot from priority tickets)",
     [("if has_room(tickets, ticket, machine, running) && sought(", "if has_room(&[], ticket, machine, running) && sought(")], None),
    ("K4", "the kind counts only started tickets, not older copies' tickets inside their limit",
     [("        if is_running(ticket, position, machine) {\n            match ticket.kind {",
       "        if ticket.started {\n            match ticket.kind {")], None),
]


def run(command: str, cwd: Path) -> tuple[int, str]:
    done = subprocess.run(["bash", "-c", command], cwd=cwd, capture_output=True, text=True)
    return done.returncode, done.stdout + done.stderr


def failing_theorems(log: str, lean: Path) -> list[str]:
    names = []
    for file, line in re.findall(r"error: (HeavyQueue/\w+\.lean):(\d+):", log):
        text = (lean / file).read_text().splitlines()[: int(line)]
        owner = next((m.group(1) for l in reversed(text) if (m := re.match(r"(?:theorem|def) (\S+)", l))), "?")
        names.append(f"{Path(file).stem}.{owner}")
    return sorted(set(names))


def main() -> int:
    chosen = set(sys.argv[1:])
    steps = set(os.environ.get("STEPS", "lean,parity").split(","))
    rows = []
    for name, what, edits, _ in MUTANTS:
        if chosen and name not in chosen:
            continue
        copy = WORK / name
        shutil.rmtree(copy, ignore_errors=True)
        shutil.copytree(ROOT, copy, ignore=shutil.ignore_patterns("target", ".lake", "spool", "spool-lean", ".git", "vendor"))
        source = copy / "src" / "decide.rs"
        text = source.read_text()
        for old, new in edits or []:
            assert text.count(old) == 1, f"{name}: {old!r} found {text.count(old)} times"
            text = text.replace(old, new)
        source.write_text(text)
        lean, summary, props, example = "not run", "not run", "not run", ""
        if "lean" in steps:
            lean = lean_step(copy)
        if "parity" in steps:
            summary, props, example = parity_step(copy)
        rows.append((name, what, lean, f"{summary}; properties: {props}", example))
        print(name, rows[-1][2], "|", rows[-1][3], flush=True)
    report = ["| mutant | change | Lean | Python parity; properties on random queues |", "|---|---|---|---|"]
    report += [f"| {n} | {w} | {p} | {s} |" for n, w, p, s, _ in rows]
    report += ["", "Counterexamples (the first mismatch per mutant):", ""]
    report += [f"- {n}:\n\n```\n{e}\n```" for n, _, _, _, e in rows if e]
    (WORK / f"RESULTS-{'-'.join(sorted(steps))}.md").write_text("\n".join(report) + "\n")
    return 0


def lean_step(copy: Path) -> str:
    code, log = run(f"OUT={copy}/target/extract scripts/extract.sh", copy)
    if code != 0:
        return "extraction failed: " + log[-300:].replace("\n", " ")
    shutil.copy(copy / "target/extract/Decide.lean", copy / "lean/HeavyQueue/Decide.lean")
    changed = (copy / "lean/HeavyQueue/Decide.lean").read_text() != (ROOT / "lean/HeavyQueue/Decide.lean").read_text()
    code, log = run("bash ../scripts/setup-lean.sh >/dev/null && lake build 2>&1", copy / "lean")
    (copy / "lean.log").write_text(log)
    proof = "proofs hold" if code == 0 else "proofs fail: " + ", ".join(failing_theorems(log, copy / "lean"))
    return f"{'Lean changed' if changed else 'Lean unchanged'}; {proof}"


def parity_step(copy: Path) -> tuple[str, str, str]:
    code, log = run("unset CARGO_TARGET_DIR; cargo build -q --release --bin decide-cases 2>&1 && "
                    "python3 -I parity/parity.py target/release/decide-cases 4000", copy)
    (copy / "parity.log").write_text(log)
    lines = log.strip().splitlines()
    summary = next((l for l in lines if l.startswith("cases ")), lines[-1] if lines else "")
    at = next((n for n, l in enumerate(lines) if ": reference " in l), None)
    example = "\n".join(lines[at:at + 2]) if at is not None else ""
    code, log = run("cargo build -q --release --bin check-properties 2>&1 && "
                    "target/release/check-properties 100000", copy)
    (copy / "properties.log").write_text(log)
    broken = [l.split(":")[0].removeprefix("broken ") for l in log.splitlines() if l.startswith("broken ")]
    examples = [l for l in log.splitlines() if l.startswith("broken ")][:1]
    props = "none broken" if code == 0 else ", ".join(broken)
    return summary, props, example + ("\n  " + examples[0] if examples else "")

if __name__ == "__main__":
    sys.exit(main())

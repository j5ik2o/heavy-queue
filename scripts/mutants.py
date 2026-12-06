"""Break the rule in src/decide.rs one way at a time and run each copy through the same steps:
extract with Charon and Aeneas, check the Lean proofs, compare with the Python rule.

Usage: python3 -I scripts/mutants.py [name...]   (results in target/mutants/RESULTS.md)
"""

from __future__ import annotations

import re
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
WORK = ROOT / "target" / "mutants"

MUTANTS = [
    ("M0", "baseline: no change", None, None),
    ("M1", "one past the limit: `>=` to `>` in may_start and `<` to `<=` in chosen",
     [("if running >= limit(machine, own.requested)", "if running > limit(machine, own.requested)"),
      ("if !ticket.started && running < limit(machine, ticket.requested)",
       "if !ticket.started && running <= limit(machine, ticket.requested)")], None),
    ("M1a", "one past the limit in may_start only (chosen still checks each candidate's limit)",
     [("if running >= limit(machine, own.requested)", "if running > limit(machine, own.requested)")], None),
    ("M1b", "one past the limit in chosen only (may_start still checks its own limit)",
     [("if !ticket.started && running < limit(machine, ticket.requested)",
       "if !ticket.started && running <= limit(machine, ticket.requested)")], None),
    ("M2", "priority ignored", [("    if ticket.priority {\n        return true;\n    }\n", "")], None),
    ("M3", "aged tickets skipped: waiting AGED_TICKS no longer makes a ticket urgent",
     [("    if !ticket.ages {", "    if true {")], None),
    ("M4", "ties go to the later ticket", [("!best_urgent && count < best_count", "!best_urgent && count <= best_count")], None),
    ("M5", "an exclusive ticket no longer stops the fair order",
     [("        if ticket.exclusive {\n            break;\n        }\n", "")], None),
    ("M6", "repository load ignored", [("let count = if urgent { 0 } else { running_in_repo(tickets, machine, repo) };",
                                        "let count = if urgent { 0 } else { 0 };")], None),
    ("M7", "older copy's ticket one past its position limit",
     [("None => index < limit(machine, own.requested) && !exclusive_before(tickets, index),",
       "None => index <= limit(machine, own.requested) && !exclusive_before(tickets, index),")], None),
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
    rows = []
    for name, what, edits, _ in MUTANTS:
        if chosen and name not in chosen:
            continue
        copy = WORK / name
        shutil.rmtree(copy, ignore_errors=True)
        shutil.copytree(ROOT, copy, ignore=shutil.ignore_patterns("target", ".lake", "spool", ".git"))
        source = copy / "src" / "decide.rs"
        text = source.read_text()
        for old, new in edits or []:
            assert text.count(old) == 1, f"{name}: {old!r} found {text.count(old)} times"
            text = text.replace(old, new)
        source.write_text(text)
        code, log = run(f"OUT={copy}/target/extract scripts/extract.sh", copy)
        if code != 0:
            rows.append((name, what, "extraction failed", "", log[-300:]))
            continue
        shutil.copy(copy / "target/extract/Decide.lean", copy / "lean/HeavyQueue/Decide.lean")
        changed = (copy / "lean/HeavyQueue/Decide.lean").read_text() != (ROOT / "lean/HeavyQueue/Decide.lean").read_text()
        code, log = run("lake build 2>&1", copy / "lean")
        (copy / "lean.log").write_text(log)
        proof = "proofs hold" if code == 0 else "proofs fail: " + ", ".join(failing_theorems(log, copy / "lean"))
        code, log = run("unset CARGO_TARGET_DIR; cargo build -q --release --bin decide-cases 2>&1 && "
                        "python3 -I parity/parity.py target/release/decide-cases 4000", copy)
        (copy / "parity.log").write_text(log)
        lines = log.strip().splitlines()
        summary = next((l for l in lines if l.startswith("cases ")), lines[-1] if lines else "")
        example = "\n".join(lines[lines.index(summary) + 1:][:2]) if summary in lines else ""
        code, log = run("cargo build -q --release --bin check-properties 2>&1 && "
                        "target/release/check-properties 100000", copy)
        (copy / "properties.log").write_text(log)
        broken = [l.split(":")[0].removeprefix("broken ") for l in log.splitlines() if l.startswith("broken ")]
        examples = [l for l in log.splitlines() if l.startswith("broken ")][:1]
        props = "none broken" if code == 0 else ", ".join(broken)
        rows.append((name, what, f"{'Lean changed' if changed else 'Lean unchanged'}; {proof}", f"{summary}; properties: {props}",
                     example + ("\n  " + examples[0] if examples else "")))
        print(name, rows[-1][2], "|", rows[-1][3], flush=True)
    report = ["| mutant | change | Lean | Python parity; properties on random queues |", "|---|---|---|---|"]
    report += [f"| {n} | {w} | {p} | {s} |" for n, w, p, s, _ in rows]
    report += ["", "Counterexamples (the first mismatch per mutant):", ""]
    report += [f"- {n}:\n\n```\n{e}\n```" for n, _, _, _, e in rows if e]
    (WORK / "RESULTS.md").write_text("\n".join(report) + "\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())

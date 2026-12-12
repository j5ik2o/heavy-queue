#!/usr/bin/env python3
"""Summarize hourly queue wait times (median, max, count) from decider-events.log.

Usage:
  scripts/wait-stats.py [LOG_FILE ...]
  scripts/wait-stats.py -                 # read from stdin

With no arguments, reads `decider-events.log` from HEAVY_QUEUE_DIR,
FRAKTOR_CHECK_PR_QUEUE_DIR, or ~/.cache/fraktor-rs/check-pr-queue.
Older lines without `waited_s=` and non-`start` events are ignored.
"""

from __future__ import annotations

import os
import re
import statistics
import sys
from collections import defaultdict
from pathlib import Path
from typing import Iterable

START_LINE = re.compile(
    r"^(?P<hour>\d{4}-\d\d-\d\dT\d\d):\d\d:\d\d(?P<tz>[+-]\d\d:\d\d)\s+start\s+.*\bwaited_s=(?P<waited>\d+)\s*$"
)


def default_log_path() -> Path:
    for name in ("HEAVY_QUEUE_DIR", "FRAKTOR_CHECK_PR_QUEUE_DIR"):
        value = os.environ.get(name)
        if value:
            return Path(value) / "decider-events.log"
    return Path.home() / ".cache/fraktor-rs/check-pr-queue/decider-events.log"


def collect_hourly(lines: Iterable[str]) -> dict[str, list[int]]:
    buckets: dict[str, list[int]] = defaultdict(list)
    for line in lines:
        match = START_LINE.match(line)
        if match is None:
            continue
        hour = f"{match.group('hour')}:00{match.group('tz')}"
        buckets[hour].append(int(match.group("waited")))
    return dict(buckets)


def format_median(value: int | float) -> str:
    if isinstance(value, int) or value.is_integer():
        return str(int(value))
    return f"{value:.1f}"


def summarize(lines: Iterable[str]) -> list[tuple[str, int, str, int]]:
    buckets = collect_hourly(lines)
    rows: list[tuple[str, int, str, int]] = []
    for hour in sorted(buckets):
        waits = buckets[hour]
        rows.append((hour, len(waits), format_median(statistics.median(waits)), max(waits)))
    return rows


def format_table(rows: list[tuple[str, int, str, int]]) -> str:
    out = [f"{'hour':<22}  {'count':>5}  {'median_s':>8}  {'max_s':>6}"]
    for hour, count, median_s, max_s in rows:
        out.append(f"{hour:<22}  {count:>5}  {median_s:>8}  {max_s:>6}")
    return "\n".join(out) + "\n"


def iter_lines(args: list[str]) -> Iterable[str]:
    if not args:
        path = default_log_path()
        with path.open(encoding="utf-8") as handle:
            yield from handle
        return
    for arg in args:
        if arg == "-":
            yield from sys.stdin
        else:
            with Path(arg).open(encoding="utf-8") as handle:
                yield from handle


def main(argv: list[str] | None = None) -> int:
    args = sys.argv[1:] if argv is None else argv
    if any(arg in ("-h", "--help") for arg in args):
        print(__doc__.strip())
        return 0
    rows = summarize(iter_lines(args))
    sys.stdout.write(format_table(rows))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

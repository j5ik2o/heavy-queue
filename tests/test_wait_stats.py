"""Tests for scripts/wait-stats.py."""

from __future__ import annotations

import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SCRIPT = ROOT / "scripts" / "wait-stats.py"


class WaitStatsTest(unittest.TestCase):
    def run_script(self, *args: str, stdin: str | None = None) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            [sys.executable, str(SCRIPT), *args],
            input=stdin,
            capture_output=True,
            text=True,
            check=True,
        )

    def test_summarizes_hourly_median_max_and_count_ignoring_old_and_non_start_lines(self) -> None:
        sample = "\n".join([
            # Old format without waited_s: ignored
            '2026-12-12T08:01:00+09:00 start 1.ticket wt reason="fair order" running=0 limit=3',
            # Hour 08: waits 10, 30, 120 -> count=3, median=30, max=120
            '2026-12-12T08:05:00+09:00 start 2.ticket wt reason="fair order" running=0 limit=3 queued_at=2026-12-12T08:04:50+09:00 waited_s=10',
            '2026-12-12T08:15:00+09:00 start 3.ticket wt reason="priority" running=1 limit=3 queued_at=2026-12-12T08:14:30+09:00 waited_s=30',
            '2026-12-12T08:59:59+09:00 start 4.ticket wt reason="fair order" running=2 limit=3 queued_at=2026-12-12T08:57:59+09:00 waited_s=120',
            # Non-start events: ignored
            '2026-12-12T08:30:00+09:00 take-back 5.ticket wt reason="no running marker 30 s after the start; the start goes to the next ticket" running=3 limit=3 queued_at=2026-12-12T08:00:00+09:00 waited_s=1800',
            '2026-12-12T08:40:00+09:00 skip 6.ticket wt reason="chosen 10 s without starting; its owner judges itself" running=2 limit=3 queued_at=2026-12-12T08:35:00+09:00 waited_s=300',
            # Hour 09: waits 20, 41 -> count=2, median=30.5, max=41
            '2026-12-12T09:00:00+09:00 start 7.ticket wt reason="fair order" running=0 limit=3 queued_at=2026-12-12T08:59:40+09:00 waited_s=20',
            '2026-12-12T09:10:00+09:00 start 8.ticket wt reason="waited over an hour" running=1 limit=3 queued_at=2026-12-12T09:09:19+09:00 waited_s=41',
        ]) + "\n"
        with tempfile.TemporaryDirectory() as tmp:
            log = Path(tmp) / "decider-events.log"
            log.write_text(sample, encoding="utf-8")
            result = self.run_script(str(log))
        lines = result.stdout.splitlines()
        self.assertEqual(len(lines), 3, result.stdout)
        self.assertEqual(lines[0].split(), ["hour", "count", "median_s", "max_s"])
        self.assertEqual(lines[1].split(), ["2026-12-12T08:00+09:00", "3", "30", "120"])
        self.assertEqual(lines[2].split(), ["2026-12-12T09:00+09:00", "2", "30.5", "41"])

    def test_reads_stdin(self) -> None:
        line = '2026-12-12T10:00:00+09:00 start 1.ticket wt reason="fair order" running=0 limit=3 queued_at=2026-12-12T10:00:00+09:00 waited_s=0\n'
        result = self.run_script("-", stdin=line)
        lines = result.stdout.splitlines()
        self.assertEqual(lines[1].split(), ["2026-12-12T10:00+09:00", "1", "0", "0"])


if __name__ == "__main__":
    unittest.main()

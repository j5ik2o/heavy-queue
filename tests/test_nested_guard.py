"""Fail-first and regression tests for nested heavy-queue run guard (Issue #8).

Usage: HEAVY_QUEUE_DECIDER=target/release/heavy-queue-decider python3 -m unittest tests/test_nested_guard.py
"""

from __future__ import annotations

import json
import os
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CLIENT = ROOT / "client" / "heavy_queue.py"
DECIDER = Path(os.environ.get("HEAVY_QUEUE_DECIDER") or ROOT / "target" / "release" / "heavy-queue-decider")
TIMEOUT = 15.0


class NestedGuardTest(unittest.TestCase):
    def setUp(self) -> None:
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.workspace = Path(temporary.name)
        self.queue = self.workspace / "queue"
        self.config = self.workspace / "slots"
        self.config.write_text("1\n", encoding="utf-8")
        self.repo = self.workspace / "repo"
        self.repo.mkdir()
        subprocess.run(["git", "init", "-q"], cwd=self.repo, check=True)
        subprocess.run(
            ["git", "remote", "add", "origin", "https://example.invalid/o/nested.git"],
            cwd=self.repo,
            check=True,
        )

    def clean_env(self, extra: dict[str, str] | None = None) -> dict[str, str]:
        strip = {
            "HEAVY_QUEUE_SLOTS",
            "HEAVY_QUEUE_HELD",
            "HEAVY_QUEUE_ACTIVE",
            "HEAVY_QUEUE_TICKET_ID",
            "FRAKTOR_CHECK_PR_SLOTS",
            "FRAKTOR_CHECK_PR_QUEUE_DIR",
        }
        env = {k: v for k, v in os.environ.items() if k not in strip}
        env.update(
            HEAVY_QUEUE_DIR=str(self.queue),
            HEAVY_QUEUE_CONFIG=str(self.config),
            HEAVY_QUEUE_DECIDER=str(DECIDER),
        )
        if extra:
            env.update(extra)
        return env

    def test_child_receives_active_and_ticket_id_env(self) -> None:
        script = (
            "import json, os; "
            "print(json.dumps({"
            "'active': os.environ.get('HEAVY_QUEUE_ACTIVE'), "
            "'ticket_id': os.environ.get('HEAVY_QUEUE_TICKET_ID'), "
            "'held': os.environ.get('HEAVY_QUEUE_HELD')"
            "}))"
        )
        done = subprocess.run(
            [sys.executable, str(CLIENT), "run", "--", sys.executable, "-c", script],
            env=self.clean_env(),
            cwd=self.repo,
            capture_output=True,
            text=True,
            timeout=TIMEOUT,
        )
        self.assertEqual(done.returncode, 0, done.stderr)
        data = json.loads(done.stdout.strip())
        self.assertEqual(data["active"], "1")
        self.assertTrue(data["ticket_id"] and data["ticket_id"].endswith(".ticket"), data)
        self.assertEqual(data["ticket_id"], Path(data["held"]).name)

    def test_nested_run_is_refused_immediately_with_slots_1(self) -> None:
        inner = [sys.executable, str(CLIENT), "run", "--", sys.executable, "-c", "print('ran-inner')"]
        started = time.monotonic()
        done = subprocess.run(
            [sys.executable, str(CLIENT), "run", "--", *inner],
            env=self.clean_env(),
            cwd=self.repo,
            capture_output=True,
            text=True,
            timeout=TIMEOUT,
        )
        elapsed = time.monotonic() - started
        self.assertEqual(done.returncode, 2, (done.stdout, done.stderr))
        self.assertNotIn("ran-inner", done.stdout)
        self.assertIn("入れ子", done.stderr)
        self.assertIn("--allow-nested", done.stderr)
        self.assertLess(elapsed, 5.0)

    def test_nested_run_with_active_env_only_fails_immediately_without_waiting(self) -> None:
        # Even if HEAVY_QUEUE_HELD is unset (e.g. stripped by a wrapper), HEAVY_QUEUE_ACTIVE=1
        # must prevent entering the queue and deadlocking on a full slot=1 queue.
        started = time.monotonic()
        done = subprocess.run(
            [sys.executable, str(CLIENT), "run", "--", sys.executable, "-c", "print('should-not-run')"],
            env=self.clean_env({
                "HEAVY_QUEUE_ACTIVE": "1",
                "HEAVY_QUEUE_TICKET_ID": "00000000000000000001-99999.ticket",
            }),
            cwd=self.repo,
            capture_output=True,
            text=True,
            timeout=TIMEOUT,
        )
        elapsed = time.monotonic() - started
        self.assertEqual(done.returncode, 2, (done.stdout, done.stderr))
        self.assertNotIn("should-not-run", done.stdout)
        self.assertIn("00000000000000000001-99999.ticket", done.stderr)
        self.assertIn("--allow-nested", done.stderr)
        self.assertLess(elapsed, 5.0)
        tickets = list(self.queue.glob("*.ticket")) if self.queue.is_dir() else []
        self.assertEqual(tickets, [])

    def test_allow_nested_permits_intentional_nested_run_with_slots_1(self) -> None:
        inner = [
            sys.executable,
            str(CLIENT),
            "run",
            "--allow-nested",
            "--",
            sys.executable,
            "-c",
            "print('allowed-inner')",
        ]
        done = subprocess.run(
            [sys.executable, str(CLIENT), "run", "--", *inner],
            env=self.clean_env(),
            cwd=self.repo,
            capture_output=True,
            text=True,
            timeout=TIMEOUT,
        )
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertIn("allowed-inner", done.stdout)

    def test_allow_nested_still_enforces_kind_rule(self) -> None:
        inner = [
            sys.executable,
            str(CLIENT),
            "run",
            "--allow-nested",
            "--kind",
            "lean",
            "--",
            sys.executable,
            "-c",
            "print('inner-lean')",
        ]
        refused = subprocess.run(
            [sys.executable, str(CLIENT), "run", "--", *inner],
            env=self.clean_env(),
            cwd=self.repo,
            capture_output=True,
            text=True,
            timeout=TIMEOUT,
        )
        self.assertEqual(refused.returncode, 2, refused.stderr)
        self.assertIn("外側の heavy-queue run に --kind lean を付けてください", refused.stderr)

        allowed = subprocess.run(
            [sys.executable, str(CLIENT), "run", "--kind", "lean", "--", *inner],
            env=self.clean_env(),
            cwd=self.repo,
            capture_output=True,
            text=True,
            timeout=TIMEOUT,
        )
        self.assertEqual(allowed.returncode, 0, allowed.stderr)
        self.assertIn("inner-lean", allowed.stdout)

    def test_allow_nested_without_held_env_reuses_slot_via_ticket_id(self) -> None:
        # Even if a wrapper strips HEAVY_QUEUE_HELD while keeping HEAVY_QUEUE_ACTIVE and
        # HEAVY_QUEUE_TICKET_ID, --allow-nested resolves the live ticket in the queue and
        # stays inside the parent's slot instead of deadlocking on slots=1.
        wrapper = (
            "import os, subprocess, sys; "
            "env = {k: v for k, v in os.environ.items() if k != 'HEAVY_QUEUE_HELD'}; "
            "rc = subprocess.call([sys.executable, sys.argv[1], 'run', '--allow-nested', '--', "
            "sys.executable, '-c', 'print(\"reused-via-ticket-id\")'], env=env); "
            "sys.exit(rc)"
        )
        done = subprocess.run(
            [sys.executable, str(CLIENT), "run", "--", sys.executable, "-c", wrapper, str(CLIENT)],
            env=self.clean_env(),
            cwd=self.repo,
            capture_output=True,
            text=True,
            timeout=TIMEOUT,
        )
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertIn("reused-via-ticket-id", done.stdout)

    def test_stale_active_env_with_gone_held_ticket_does_not_block(self) -> None:
        # A background child that outlived heavy-queue run retains HEAVY_QUEUE_ACTIVE=1 and
        # HEAVY_QUEUE_HELD, but the ticket file is gone/unlocked; a later run must succeed.
        stale_ticket = self.queue / "00000000000000000001-99999.ticket"
        done = subprocess.run(
            [sys.executable, str(CLIENT), "run", "--", sys.executable, "-c", "print('stale-ok')"],
            env=self.clean_env({
                "HEAVY_QUEUE_ACTIVE": "1",
                "HEAVY_QUEUE_HELD": str(stale_ticket),
                "HEAVY_QUEUE_TICKET_ID": stale_ticket.name,
            }),
            cwd=self.repo,
            capture_output=True,
            text=True,
            timeout=TIMEOUT,
        )
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertIn("stale-ok", done.stdout)

    def test_status_works_inside_active_ticket(self) -> None:
        inner = [sys.executable, str(CLIENT), "status"]
        done = subprocess.run(
            [sys.executable, str(CLIENT), "run", "--", *inner],
            env=self.clean_env(),
            cwd=self.repo,
            capture_output=True,
            text=True,
            timeout=TIMEOUT,
        )
        self.assertEqual(done.returncode, 0, done.stderr)


if __name__ == "__main__":
    unittest.main()

"""Isolated end-to-end tests for stall detection (issue #9).

Usage: HEAVY_QUEUE_DECIDER=target/release/heavy-queue-decider python3 -m unittest tests/test_stall_detect.py
"""

from __future__ import annotations

import json
import os
import stat
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CLIENT = ROOT / "client" / "heavy_queue.py"
DECIDER = Path(os.environ.get("HEAVY_QUEUE_DECIDER") or ROOT / "target" / "release" / "heavy-queue-decider").resolve()

# Child command: creates a started file, sleeps with near-zero CPU, optionally burns CPU
# when a busy file appears, and exits 0 when a release file appears.
SLEEPER = """
import os, sys, time
state_dir = sys.argv[1]
open(os.path.join(state_dir, "child-started"), "w").close()
release = os.path.join(state_dir, "release")
busy = os.path.join(state_dir, "busy")
busy_done = os.path.join(state_dir, "busy-done")
while not os.path.exists(release):
    if os.path.exists(busy) and not os.path.exists(busy_done):
        end = time.process_time() + 1.5
        x = 0
        while time.process_time() < end:
            x += 1
        open(busy_done, "w").close()
    time.sleep(0.2)
"""

NOTIFY_SCRIPT = """#!{python}
import json, os, sys
out_path = sys.argv[1]
payload = {{
    k: os.environ.get(k)
    for k in (
        "HEAVY_QUEUE_EVENT",
        "HEAVY_QUEUE_TICKET",
        "HEAVY_QUEUE_PID",
        "HEAVY_QUEUE_WORKTREE",
        "HEAVY_QUEUE_STALL_ELAPSED_SECONDS",
        "HEAVY_QUEUE_STALL_CPU_DELTA_SECONDS",
        "HEAVY_QUEUE_DIR",
    )
}}
with open(out_path, "a", encoding="utf-8") as fh:
    fh.write(json.dumps(payload) + "\\n")
"""


def wait_until(condition, timeout: float = 15.0, message: str = "timed out") -> None:
    deadline = time.monotonic() + timeout
    while not condition():
        if time.monotonic() > deadline:
            raise AssertionError(message)
        time.sleep(0.05)


class StallDetectTest(unittest.TestCase):
    def setUp(self) -> None:
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.workspace = Path(temporary.name)
        self.queue = self.workspace / "queue"
        self.config = self.workspace / "slots"
        self.config.write_text("3\n", encoding="utf-8")
        self.state_dir = self.workspace / "state"
        self.state_dir.mkdir()
        self.children: list[subprocess.Popen] = []
        self.decider_proc: subprocess.Popen | None = None
        self.addCleanup(self.cleanup_processes)

    def cleanup_processes(self) -> None:
        (self.state_dir / "release").touch()
        for proc in self.children:
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait()
        if self.decider_proc is not None and self.decider_proc.poll() is None:
            self.decider_proc.terminate()
            try:
                self.decider_proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                self.decider_proc.kill()
                self.decider_proc.wait()

    def base_env(self, **extra: str) -> dict[str, str]:
        env = {
            k: v
            for k, v in os.environ.items()
            if k not in (
                "HEAVY_QUEUE_SLOTS",
                "HEAVY_QUEUE_HELD",
                "HEAVY_QUEUE_STALL_SECONDS",
                "HEAVY_QUEUE_STALL_CPU_SECONDS",
                "HEAVY_QUEUE_STALL_NOTIFY_CMD",
                "FRAKTOR_CHECK_PR_SLOTS",
                "FRAKTOR_CHECK_PR_QUEUE_DIR",
            )
        }
        env.update(
            HEAVY_QUEUE_DIR=str(self.queue),
            HEAVY_QUEUE_CONFIG=str(self.config),
            HEAVY_QUEUE_DECIDER=str(DECIDER),
        )
        env.update(extra)
        return env

    def start_decider(self, **extra_env: str) -> subprocess.Popen:
        log = self.workspace / "decider.stderr"
        fh = log.open("w", encoding="utf-8")
        self.addCleanup(fh.close)
        proc = subprocess.Popen(
            [str(DECIDER), "run"],
            env=self.base_env(**extra_env),
            stdout=fh,
            stderr=fh,
        )
        self.decider_proc = proc
        wait_until(
            lambda: (self.queue / ".decider.lock").exists() and (self.queue / ".decider.lock").read_text().strip().isdigit(),
            message="decider did not acquire .decider.lock",
        )
        return proc

    def status(self) -> str:
        result = subprocess.run(
            [sys.executable, str(CLIENT), "status"],
            env=self.base_env(),
            capture_output=True,
            text=True,
            check=True,
        )
        return result.stdout

    def stalled_events(self) -> list[str]:
        events_log = self.queue / "decider-events.log"
        if not events_log.exists():
            return []
        return [line for line in events_log.read_text(encoding="utf-8").splitlines() if " stalled " in line]

    def make_notify_script(self) -> tuple[Path, Path]:
        out = self.workspace / "notifications.jsonl"
        script = self.workspace / "notify.py"
        script.write_text(NOTIFY_SCRIPT.format(python=sys.executable), encoding="utf-8")
        script.chmod(script.stat().st_mode | stat.S_IXUSR)
        return script, out

    def start_sleeper(self, cwd: Path | None = None) -> subprocess.Popen:
        worktree = cwd or (self.workspace / "repo")
        worktree.mkdir(parents=True, exist_ok=True)
        proc = subprocess.Popen(
            [sys.executable, str(CLIENT), "run", "--", sys.executable, "-c", SLEEPER, str(self.state_dir)],
            env=self.base_env(),
            cwd=worktree,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        self.children.append(proc)
        wait_until(lambda: (self.state_dir / "child-started").exists(), message="sleeper did not start")
        return proc

    def test_sleeping_child_is_detected_logged_shown_in_status_notified_and_kept_alive(self) -> None:
        script, notify_out = self.make_notify_script()
        self.start_decider(
            HEAVY_QUEUE_STALL_SECONDS="2",
            HEAVY_QUEUE_STALL_CPU_SECONDS="0.5",
            HEAVY_QUEUE_STALL_NOTIFY_CMD=f"{script} {notify_out}",
        )
        proc = self.start_sleeper()

        # Before threshold: normal status, no stalled event, no notification.
        early_status = self.status()
        self.assertIn("実行中", early_status)
        self.assertNotIn("止まっている見込み", early_status)
        self.assertEqual(self.stalled_events(), [])
        self.assertFalse(notify_out.exists())

        # After threshold: exactly one stalled event, status shows stalled + elapsed,
        # notification fired once, process still alive (never auto-killed).
        wait_until(lambda: len(self.stalled_events()) >= 1, timeout=12.0, message="stalled event never logged")
        wait_until(lambda: notify_out.exists() and len(notify_out.read_text(encoding="utf-8").splitlines()) >= 1, timeout=5.0, message="notify hook never fired")

        # Wait a bit longer to verify deduplication (no repeated log/notify spam) and survival.
        time.sleep(1.2)
        events = self.stalled_events()
        self.assertEqual(len(events), 1, f"expected 1 stalled event, got: {events}")
        self.assertIn('reason="', events[0])

        stalled_status = self.status()
        self.assertIn("止まっている見込み", stalled_status)
        self.assertRegex(stalled_status, r"止まっている見込み.*\d+秒")

        notifications = [json.loads(line) for line in notify_out.read_text(encoding="utf-8").splitlines()]
        self.assertEqual(len(notifications), 1, f"expected 1 notification, got: {notifications}")
        self.assertEqual(notifications[0]["HEAVY_QUEUE_EVENT"], "stalled")
        self.assertEqual(notifications[0]["HEAVY_QUEUE_PID"], str(proc.pid))
        self.assertEqual(notifications[0]["HEAVY_QUEUE_DIR"], str(self.queue))
        self.assertGreaterEqual(float(notifications[0]["HEAVY_QUEUE_STALL_ELAPSED_SECONDS"]), 2.0)

        # Must never auto-kill the running ticket or its child.
        self.assertIsNone(proc.poll(), "stalled process was unexpectedly terminated")

        # Release and verify clean exit.
        (self.state_dir / "release").touch()
        self.assertEqual(proc.wait(timeout=10), 0)
        wait_until(lambda: "実行中も順番待ちもありません" in self.status(), timeout=5.0)

    def test_cpu_recovery_clears_stalled_state_and_allows_redetection(self) -> None:
        self.start_decider(
            HEAVY_QUEUE_STALL_SECONDS="2",
            HEAVY_QUEUE_STALL_CPU_SECONDS="0.5",
        )
        proc = self.start_sleeper()

        wait_until(lambda: len(self.stalled_events()) == 1, timeout=12.0, message="initial stall not detected")
        self.assertIn("止まっている見込み", self.status())

        # Wake up child to burn > 0.5s CPU.
        (self.state_dir / "busy").touch()
        wait_until(lambda: (self.state_dir / "busy-done").exists(), timeout=10.0, message="busy burst did not finish")
        wait_until(lambda: "止まっている見込み" not in self.status(), timeout=10.0, message="stalled state did not clear after CPU recovery")

        # Child goes back to sleep -> should be detected as stalled a second time.
        wait_until(lambda: len(self.stalled_events()) == 2, timeout=12.0, message="second stall after recovery not detected")
        self.assertIsNone(proc.poll())

        (self.state_dir / "release").touch()
        self.assertEqual(proc.wait(timeout=10), 0)

    def test_stall_detection_disabled_when_threshold_is_zero(self) -> None:
        self.start_decider(HEAVY_QUEUE_STALL_SECONDS="0")
        proc = self.start_sleeper()

        time.sleep(2.5)
        self.assertEqual(self.stalled_events(), [])
        self.assertNotIn("止まっている見込み", self.status())
        self.assertIsNone(proc.poll())

        (self.state_dir / "release").touch()
        self.assertEqual(proc.wait(timeout=10), 0)

    def test_notify_cmd_does_not_allow_shell_injection(self) -> None:
        script, notify_out = self.make_notify_script()
        pwned = self.workspace / "pwned"
        tricky_dir = self.workspace / f"wt;$(touch {pwned.name})"
        tricky_dir.mkdir()

        self.start_decider(
            HEAVY_QUEUE_STALL_SECONDS="2",
            HEAVY_QUEUE_STALL_CPU_SECONDS="0.5",
            HEAVY_QUEUE_STALL_NOTIFY_CMD=f"{script} {notify_out}",
        )
        proc = self.start_sleeper(cwd=tricky_dir)

        wait_until(lambda: notify_out.exists() and len(notify_out.read_text(encoding="utf-8").splitlines()) >= 1, timeout=12.0)
        self.assertFalse(pwned.exists(), "shell injection occurred via worktree path")
        notifications = [json.loads(line) for line in notify_out.read_text(encoding="utf-8").splitlines()]
        self.assertEqual(notifications[0]["HEAVY_QUEUE_WORKTREE"], str(tricky_dir.resolve()))

        (self.state_dir / "release").touch()
        self.assertEqual(proc.wait(timeout=10), 0)


if __name__ == "__main__":
    unittest.main()

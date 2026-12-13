"""The resident decider with real processes: the new client, and copies of the Python versions
that judge themselves (tests/historical/<commit>), in one queue.

Usage: HEAVY_QUEUE_DECIDER=target/release/heavy-queue-decider python3 -m unittest tests/test_decider.py
"""

from __future__ import annotations

import fcntl
import json
import os
import re
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from datetime import datetime
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CLIENT = ROOT / "client" / "heavy_queue.py"
DECIDER = Path(os.environ.get("HEAVY_QUEUE_DECIDER") or ROOT / "target" / "release" / "heavy-queue-decider")
HISTORICAL = ROOT / "tests" / "historical"
# The rule without aging (c37e905e4 to 11ac39c49), and the current rule before the stall skip.
WITHOUT_AGING, BEFORE_SKIP, CURRENT, POSITIONAL = "11ac39c49", "16ea8ef87", "f46d01bee", "4e4f0ec2c"
# A short command: marks itself running while it runs, then finished.
SHORT = (
    "import os, sys, time\n"
    "d, name = sys.argv[1], sys.argv[2]\n"
    "open(os.path.join(d, 'running-' + name), 'w').close()\n"
    "time.sleep(0.4)\n"
    "os.remove(os.path.join(d, 'running-' + name))\n"
    "open(os.path.join(d, 'finished-' + name), 'w').close()\n"
)
WORK = (
    "import os, sys, time\n"
    "log, name = sys.argv[1], sys.argv[2]\n"
    "open(log, 'a').write(name + '\\n')\n"
    "release = os.path.join(os.path.dirname(log), 'release-' + name)\n"
    "while not os.path.exists(release):\n"
    "    time.sleep(0.05)\n"
    "open(os.path.join(os.path.dirname(log), 'done-' + name), 'w').close()\n"
)
TIMEOUT = 30.0
STALL_SECONDS = 10.0
START_UNCONFIRMED, TAKEN_BACK = 30.0, 60.0


def wait_until(condition, timeout: float = TIMEOUT) -> None:
    deadline = time.monotonic() + timeout
    while not condition():
        if time.monotonic() > deadline:
            raise AssertionError("timed out")
        time.sleep(0.05)


class DeciderTest(unittest.TestCase):
    def setUp(self) -> None:
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.workspace = Path(temporary.name)
        self.queue = self.workspace / "queue"
        self.log = self.workspace / "started.log"
        self.config = self.workspace / "slots"
        self.processes: dict[str, subprocess.Popen] = {}
        self.addCleanup(self.stop_decider)
        self.addCleanup(self.release_all)

    def env(self, slots: int | None = None) -> dict[str, str]:
        env = {
            k: v for k, v in os.environ.items()
            if k not in ("HEAVY_QUEUE_SLOTS", "HEAVY_QUEUE_HELD", "FRAKTOR_CHECK_PR_SLOTS", "FRAKTOR_CHECK_PR_QUEUE_DIR")
        }
        env.update(HEAVY_QUEUE_DIR=str(self.queue), HEAVY_QUEUE_CONFIG=str(self.config), HEAVY_QUEUE_DECIDER=str(DECIDER))
        if slots is not None:
            env["HEAVY_QUEUE_SLOTS"] = str(slots)
        return env

    def set_machine_limit(self, slots: int) -> None:
        self.config.write_text(f"{slots}\n", encoding="utf-8")

    def repository(self, name: str) -> Path:
        path = self.workspace / "repos" / name
        if not path.exists():
            path.mkdir(parents=True)
            subprocess.run(["git", "init", "-q"], cwd=path, check=True)
            subprocess.run(["git", "remote", "add", "origin", f"https://example.invalid/o/{name}.git"], cwd=path, check=True)
        return path

    def tickets(self) -> list[Path]:
        return sorted(self.queue.glob("*.ticket")) if self.queue.is_dir() else []

    def start(
        self, name: str, repo: str = "a", slots: int | None = None, copy: str | None = None, flags: tuple[str, ...] = (),
    ) -> subprocess.Popen:
        """Queue a run of `name` with the new client, or with the historical copy `copy`."""
        expected = len(self.tickets()) + 1
        entry = CLIENT if copy is None else HISTORICAL / copy / "check_pr_queue.py"
        with (self.workspace / f"stderr-{name}").open("w") as stderr:
            process = subprocess.Popen(
                [sys.executable, str(entry), "run", *flags, "--", sys.executable, "-c", WORK, str(self.log), name],
                env=self.env(slots), cwd=self.repository(repo), stderr=stderr,
            )
        self.processes[name] = process
        wait_until(lambda: len(self.tickets()) == expected)
        return process

    def started(self) -> list[str]:
        return self.log.read_text().split() if self.log.exists() else []

    def release(self, name: str) -> None:
        (self.workspace / f"release-{name}").touch()

    def release_all(self) -> None:
        for name, process in self.processes.items():
            self.release(name)
        for process in self.processes.values():
            try:
                process.wait(timeout=1)
            except subprocess.TimeoutExpired:
                # A queue process passes SIGTERM on to its command, so no command is left behind.
                process.terminate()
                process.wait(timeout=TIMEOUT)

    def decider_pid(self) -> int | None:
        lock = self.queue / ".decider.lock"
        try:
            handle = lock.open("a")
        except OSError:
            return None
        with handle:
            try:
                fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                # The holder truncates the file before it writes its pid: 0 until it has.
                text = lock.read_text().strip()
                return int(text) if text else 0
        return None

    def held_decider_pid(self) -> int:
        """The pid of the decider that holds the lock, once it has written it (never 0 or less:
        os.kill(0) or os.kill(-1) would signal this test's group or every process of the user)."""
        wait_until(lambda: (self.decider_pid() or 0) > 0)
        pid = self.decider_pid()
        assert pid is not None and pid > 0, pid
        return pid

    def stop_decider(self) -> None:
        if self.decider_pid() is None:
            return
        os.kill(self.held_decider_pid(), signal.SIGKILL)
        wait_until(lambda: self.decider_pid() is None)

    def status(self) -> str:
        return subprocess.run(
            [str(DECIDER), "status"], env=self.env(), capture_output=True, text=True, timeout=TIMEOUT, check=True,
        ).stdout

    def decider_pass(self) -> list[str]:
        return subprocess.run(
            [str(DECIDER), "pass"], env=self.env(), capture_output=True, text=True, timeout=TIMEOUT, check=True,
        ).stdout.split()

    def write_ticket(self, number: int, record: dict) -> Path:
        self.queue.mkdir(exist_ok=True)
        path = self.queue / f"{number:020d}-{record['pid']}.ticket"
        path.write_text(json.dumps(record), encoding="utf-8")
        return path

    def hold(self, path: Path) -> None:
        handle = path.open("rb")
        fcntl.flock(handle, fcntl.LOCK_EX)
        self.addCleanup(handle.close)

    def hold_still(self, seconds: float, expected: list[str]) -> None:
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            self.assertEqual(self.started(), expected)
            time.sleep(0.1)

    # Tonight's stall: a copy without aging waits for a ticket whose own limit is full, while the
    # current rule waits for that copy's ticket. Two of three slots stay free.

    def stalled_queue(self, current: str | None) -> None:
        self.set_machine_limit(3)
        self.start("r0", repo="a", copy=current)
        wait_until(lambda: self.started() == ["r0"])
        self.start("low", repo="c", slots=1, copy=current)
        self.start("older", repo="b", copy=WITHOUT_AGING)
        self.start("current", repo="b", copy=current)

    def test_tonights_stall_holds_among_copies_that_judge_themselves(self) -> None:
        self.stalled_queue(current=BEFORE_SKIP)
        self.hold_still(2 * STALL_SECONDS, ["r0"])

    def test_tonights_stall_clears_when_the_decider_judges(self) -> None:
        self.stalled_queue(current=None)
        began = time.monotonic()
        wait_until(lambda: "current" in self.started(), timeout=STALL_SECONDS + TIMEOUT)
        self.assertGreaterEqual(time.monotonic() - began, STALL_SECONDS - 1)
        self.assertEqual(self.started(), ["r0", "current"])
        # "low" asked for one slot, so it waits until nothing runs; the older copy still waits for it.
        self.release("r0")
        self.release("current")
        wait_until(lambda: "low" in self.started())

    # A chosen ticket whose owner is alive but never begins its command (stopped, say) kept the
    # only slot for two hours on 2026-12-06.

    def stopped_while_chosen(self, copy: str | None) -> subprocess.Popen:
        self.set_machine_limit(1)
        self.start("a", copy=copy)
        wait_until(lambda: self.started() == ["a"])
        stopped = self.start("b", copy=copy)
        os.kill(stopped.pid, signal.SIGSTOP)
        self.addCleanup(lambda: stopped.poll() is None and os.kill(stopped.pid, signal.SIGCONT))
        self.start("c", copy=copy)
        self.release("a")
        return stopped

    def test_a_stopped_chosen_owner_holds_the_queue_among_copies_that_judge_themselves(self) -> None:
        self.stopped_while_chosen(copy=BEFORE_SKIP)
        self.hold_still(2 * STALL_SECONDS, ["a"])

    def test_a_start_whose_command_never_begins_is_taken_back_and_the_slot_reused(self) -> None:
        stopped = self.stopped_while_chosen(copy=None)
        began = time.monotonic()
        wait_until(lambda: "c" in self.started(), timeout=START_UNCONFIRMED + TIMEOUT)
        self.assertGreaterEqual(time.monotonic() - began, START_UNCONFIRMED - 5)
        self.assertEqual(self.started(), ["a", "c"])
        os.kill(stopped.pid, signal.SIGCONT)
        self.release("c")
        wait_until(lambda: self.started() == ["a", "c", "b"], timeout=TAKEN_BACK + TIMEOUT)

    def test_a_new_ticket_ages_and_waits_for_the_decider(self) -> None:
        self.set_machine_limit(1)
        self.start("a")
        wait_until(lambda: self.started() == ["a"])
        record = json.loads(self.tickets()[0].read_text())
        self.assertEqual((record["ages"], record["decider"], record["confirms"]), (True, True, True))
        self.assertIsNotNone(self.decider_pid())

    def test_a_restarted_decider_keeps_the_running_and_waiting_tickets(self) -> None:
        self.set_machine_limit(1)
        self.start("a")
        wait_until(lambda: self.started() == ["a"])
        self.start("b")
        first = self.held_decider_pid()
        os.kill(first, signal.SIGKILL)
        # The waiting client starts a new decider; it finds "a" running from its marker.
        wait_until(lambda: (pid := self.decider_pid()) is not None and pid > 0 and pid != first)
        self.hold_still(2.0, ["a"])
        self.assertEqual(len(self.tickets()), 2)
        self.release("a")
        wait_until(lambda: self.started() == ["a", "b"])

    def test_a_ticket_of_a_killed_owner_is_dropped_and_its_slot_reused(self) -> None:
        self.set_machine_limit(1)
        owner = self.start("a")
        wait_until(lambda: self.started() == ["a"])
        self.start("b")
        owner.send_signal(signal.SIGKILL)
        wait_until(lambda: self.started() == ["a", "b"])
        self.assertEqual(len(self.tickets()), 1)
        # The command of a killed owner goes on (docs/design/heavy-queue.md); end it here.
        self.release("a")
        wait_until(lambda: (self.workspace / "done-a").exists())

    def resident(self) -> subprocess.Popen:
        process = subprocess.Popen([str(DECIDER), "run"], env=self.env(), stderr=subprocess.DEVNULL)
        self.addCleanup(process.wait, TIMEOUT)
        self.addCleanup(process.kill)
        return process

    def test_the_events_log_has_one_line_per_start_with_the_running_count_and_limit(self) -> None:
        self.set_machine_limit(2)
        self.client_ticket(0, "prio-1", "o/fraktor", 60, priority="bug:#1")
        self.client_ticket(1, "other", "o/takt", 2 * 3600)
        self.decider_pass()
        lines = (self.queue / "decider-events.log").read_text().splitlines()
        self.assertEqual(len(lines), 2, lines)
        iso = r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d[+-]\d\d:\d\d"
        first = re.fullmatch(
            rf"({iso}) start \S+-100\.ticket prio-1 reason=\"priority\" running=0 limit=2 queued_at=({iso}) waited_s=(\d+)",
            lines[0],
        )
        second = re.fullmatch(
            rf"({iso}) start \S+-101\.ticket other reason=\"waited over an hour\" running=1 limit=2 queued_at=({iso}) waited_s=(\d+)",
            lines[1],
        )
        self.assertIsNotNone(first, lines[0])
        self.assertIsNotNone(second, lines[1])
        for match, expected in ((first, 60), (second, 2 * 3600)):
            assert match is not None
            started_at = datetime.fromisoformat(match.group(1))
            queued_at = datetime.fromisoformat(match.group(2))
            waited_s = int(match.group(3))
            self.assertEqual(waited_s, int((started_at - queued_at).total_seconds()))
            self.assertLessEqual(abs(waited_s - expected), 5, match.group(0))

    def test_events_log_records_wait_time_for_kind_and_take_back(self) -> None:
        self.set_machine_limit(2)
        unconfirmed = self.write_ticket(0, {
            "pid": 100, "worktree": "stuck", "enqueued": time.time() - 120, "exclusive": False,
            "requested": None, "repo": "o/a", "priority": None, "ages": True, "decider": True, "confirms": True,
        })
        self.hold(unconfirmed)
        marker = self.queue / (unconfirmed.name + ".started")
        marker.touch()
        began = time.time() - (START_UNCONFIRMED + 10)
        os.utime(marker, (began, began))
        self.client_ticket(1, "lean-1", "o/b", 90)
        self.write_kind(1, "lean")
        self.decider_pass()
        lines = (self.queue / "decider-events.log").read_text().splitlines()
        self.assertEqual(len(lines), 2, lines)
        iso = r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d[+-]\d\d:\d\d"
        take_back = re.fullmatch(
            rf"({iso}) take-back \S+-100\.ticket stuck "
            rf'reason="no running marker 30 s after the start; the start goes to the next ticket" '
            rf"running=1 limit=2 queued_at=({iso}) waited_s=(\d+)",
            lines[0],
        )
        kind_start = re.fullmatch(
            rf"({iso}) start \S+-101\.ticket lean-1 reason=\"fair order\" running=0 limit=2 queued_at=({iso}) waited_s=(\d+)",
            lines[1],
        )
        self.assertIsNotNone(take_back, lines[0])
        self.assertIsNotNone(kind_start, lines[1])
        for match, expected in ((take_back, 120), (kind_start, 90)):
            assert match is not None
            event_at = datetime.fromisoformat(match.group(1))
            queued_at = datetime.fromisoformat(match.group(2))
            waited_s = int(match.group(3))
            self.assertEqual(waited_s, int((event_at - queued_at).total_seconds()))
            self.assertLessEqual(abs(waited_s - expected), 5, match.group(0))

    def test_a_second_on_demand_decider_exits_at_once(self) -> None:
        self.set_machine_limit(1)
        self.start("a")
        wait_until(lambda: self.decider_pid() is not None)
        second = subprocess.run([str(DECIDER), "run", "--idle-exit", "60"], env=self.env(), timeout=TIMEOUT)
        self.assertEqual(second.returncode, 0)

    def test_the_resident_decider_takes_over_from_an_on_demand_one_while_tickets_wait(self) -> None:
        self.set_machine_limit(1)
        self.start("a")
        wait_until(lambda: self.started() == ["a"])
        self.start("b")
        on_demand = self.decider_pid()
        resident = self.resident()
        wait_until(lambda: self.decider_pid() == resident.pid)
        self.assertNotEqual(on_demand, resident.pid)
        self.hold_still(1.0, ["a"])
        self.release("a")
        wait_until(lambda: self.started() == ["a", "b"])
        self.assertEqual(self.decider_pid(), resident.pid)

    def test_a_second_resident_decider_exits_at_once(self) -> None:
        self.queue.mkdir()
        first = self.resident()
        wait_until(lambda: self.decider_pid() == first.pid)
        second = subprocess.run([str(DECIDER), "run"], env=self.env(), timeout=TIMEOUT)
        self.assertEqual(second.returncode, 0)
        self.assertEqual(self.decider_pid(), first.pid)

    def test_new_runs_and_the_copies_waiting_at_cutover_all_finish_within_the_limit(self) -> None:
        self.set_machine_limit(2)
        self.queue.mkdir()
        runs = []
        for number in range(12):
            copy = [None, CURRENT, POSITIONAL][number % 3]
            entry = CLIENT if copy is None else HISTORICAL / copy / "check_pr_queue.py"
            runs.append(subprocess.Popen(
                [sys.executable, str(entry), "run", "--", sys.executable, "-c", SHORT, str(self.workspace), f"r{number}"],
                env=self.env(), cwd=self.repository("abc"[number % 2]), stderr=subprocess.DEVNULL,
            ))
            time.sleep(0.05)
        most = 0
        deadline = time.monotonic() + 3 * TIMEOUT
        while any(run.poll() is None for run in runs):
            self.assertLess(time.monotonic(), deadline, "a run never finished")
            most = max(most, len(list(self.workspace.glob("running-*"))))
            time.sleep(0.02)
        self.assertEqual([run.returncode for run in runs], [0] * 12)
        self.assertEqual(len(list(self.workspace.glob("finished-*"))), 12)
        self.assertLessEqual(most, 2)
        self.assertGreaterEqual(most, 1)

    def test_status_names_the_decider_and_the_tickets(self) -> None:
        self.set_machine_limit(1)
        self.start("a")
        wait_until(lambda: self.started() == ["a"])
        self.start("b")
        listing = self.status()
        self.assertIn(f"判定役: pid {self.decider_pid()}", listing)
        self.assertIn("実行中: pid", listing)
        self.assertIn("順番待ち 1 番目: pid", listing)

    # The tiered rule (元帥 2026-12-07): priority, then waited over an hour, then the rest.

    def client_ticket(self, number: int, name: str, repo: str, waited: float, priority: str | None = None) -> Path:
        path = self.write_ticket(number, {
            "pid": 100 + number, "worktree": name, "enqueued": time.time() - waited, "exclusive": False,
            "requested": None, "repo": repo, "priority": priority, "ages": True, "decider": True,
        })
        self.hold(path)
        return path

    def granted(self) -> list[str]:
        return [json.loads(p.read_text())["worktree"] for p in self.tickets() if (self.queue / (p.name + ".started")).exists()]

    def test_the_0405_queue_starts_the_priority_tickets_first_and_still_an_aged_one(self) -> None:
        self.set_machine_limit(4)
        running = self.client_ticket(0, "fraktor-running", "o/fraktor", 600)
        (self.queue / (running.name + ".started")).touch()
        for number, repo in enumerate(("o/a", "o/b", "o/c"), start=1):
            self.client_ticket(number, f"aged-{repo[-1]}", repo, 2 * 3600)
        self.client_ticket(4, "salp-2", "o/fraktor", 600, priority="bug:#1609")
        self.client_ticket(5, "madtom-2", "o/fraktor", 600, priority="bug:#1604")
        self.decider_pass()
        self.assertEqual(sorted(self.granted()), sorted(["fraktor-running", "salp-2", "madtom-2", "aged-a"]))

    def test_at_one_slot_priority_and_aged_tickets_take_turns(self) -> None:
        self.set_machine_limit(1)
        for number in range(3):
            self.client_ticket(2 * number, f"aged-{number}", f"o/r{number}", 2 * 3600)
            self.client_ticket(2 * number + 1, f"prio-{number}", "o/fraktor", 60, priority="bug:#1")
        order = []
        for _ in range(6):
            self.decider_pass()
            started = [p for p in self.tickets() if (self.queue / (p.name + ".started")).exists()]
            self.assertEqual(len(started), 1)
            order.append(json.loads(started[0].read_text())["worktree"])
            # The run ends: its owner removes the ticket and the marker.
            (self.queue / (started[0].name + ".started")).unlink()
            started[0].unlink()
        self.assertEqual([name.split("-")[0] for name in order], ["prio", "aged", "prio", "aged", "prio", "aged"])

    def started_ticket(self, number: int, name: str, repo: str, priority: str | None = None) -> None:
        path = self.client_ticket(number, name, repo, 60, priority)
        (self.queue / (path.name + ".started")).touch()

    def test_with_others_already_running_priority_takes_the_free_slots(self) -> None:
        self.set_machine_limit(4)
        self.started_ticket(0, "other-running-a", "o/a")
        self.started_ticket(1, "other-running-b", "o/b")
        self.client_ticket(2, "other-c", "o/c", 60)
        self.client_ticket(3, "other-d", "o/d", 60)
        self.client_ticket(4, "prio-1", "o/fraktor", 60, priority="bug:#1")
        self.client_ticket(5, "prio-2", "o/fraktor", 60, priority="bug:#2")
        self.decider_pass()
        self.assertEqual(sorted(self.granted()), ["other-running-a", "other-running-b", "prio-1", "prio-2"])

    def test_only_priority_waiting_uses_every_slot_and_a_later_ticket_gets_the_next_one(self) -> None:
        self.set_machine_limit(2)
        first = self.client_ticket(0, "prio-1", "o/fraktor", 60, priority="bug:#1")
        self.client_ticket(1, "prio-2", "o/fraktor", 60, priority="bug:#2")
        self.client_ticket(2, "prio-3", "o/fraktor", 60, priority="bug:#3")
        self.decider_pass()
        self.assertEqual(sorted(self.granted()), ["prio-1", "prio-2"])
        self.client_ticket(3, "other", "o/takt", 60)
        # One priority run ends: the freed slot goes to the ticket that is not a priority ticket.
        (self.queue / (first.name + ".started")).unlink()
        first.unlink()
        self.decider_pass()
        self.assertEqual(sorted(self.granted()), ["other", "prio-2"])

    def test_a_repository_running_only_priority_tickets_starts_its_lean_ticket_before_a_later_one(self) -> None:
        # 元帥 msg_b61c9b41b546: outside the priority tier a repository's own priority tickets are no load.
        self.set_machine_limit(4)
        self.started_ticket(0, "fraktor-prio-1", "o/fraktor", priority="bug:#1")
        self.started_ticket(1, "fraktor-prio-2", "o/fraktor", priority="bug:#2")
        self.started_ticket(2, "other-running", "o/other")
        self.client_ticket(3, "fraktor-lean", "o/fraktor", 21 * 60)
        self.write_kind(3, "lean")
        self.client_ticket(4, "other-later", "o/other", 18 * 60)
        self.decider_pass()
        self.assertEqual(sorted(self.granted()), ["fraktor-lean", "fraktor-prio-1", "fraktor-prio-2", "other-running"])

    # Kind tickets (元帥 msg_cb335872c5c3): one of a kind at a time, and the others pass the one that waits.

    def test_a_second_lean_run_waits_while_apalache_and_plain_runs_pass_it(self) -> None:
        self.set_machine_limit(5)
        self.start("lean-1", repo="a", flags=("--kind", "lean"))
        wait_until(lambda: self.started() == ["lean-1"])
        self.start("lean-2", repo="b", flags=("--kind", "lean"))
        self.start("apalache-1", repo="c", flags=("--kind", "apalache"))
        self.start("plain-1", repo="d")
        wait_until(lambda: sorted(self.started()) == ["apalache-1", "lean-1", "plain-1"])
        self.hold_still(1.0, self.started())
        self.assertIn("[種類 lean]", self.status())
        self.release("lean-1")
        wait_until(lambda: "lean-2" in self.started())
        self.assertEqual(self.started()[-1], "lean-2")

    def test_a_restarted_decider_still_keeps_a_second_lean_waiting(self) -> None:
        self.set_machine_limit(3)
        self.start("lean-1", repo="a", flags=("--kind", "lean"))
        wait_until(lambda: self.started() == ["lean-1"])
        self.start("lean-2", repo="b", flags=("--kind", "lean"))
        os.kill(self.held_decider_pid(), signal.SIGKILL)
        # The client starts a new decider, which reads the running Lean ticket from its marker.
        wait_until(lambda: (self.decider_pid() or 0) > 0)
        self.start("plain", repo="c")
        wait_until(lambda: sorted(self.started()) == ["lean-1", "plain"])
        self.hold_still(1.0, self.started())
        self.release("lean-1")
        wait_until(lambda: "lean-2" in self.started())

    def test_the_head_lean_ticket_does_not_stop_the_queue_behind_it(self) -> None:
        self.set_machine_limit(3)
        self.started_ticket(0, "lean-running", "o/a")
        self.write_kind(0, "lean")
        self.client_ticket(1, "lean-waiting", "o/b", 2 * 3600)
        self.write_kind(1, "lean")
        self.client_ticket(2, "plain", "o/c", 60)
        self.decider_pass()
        self.assertEqual(sorted(self.granted()), ["lean-running", "plain"])

    def test_a_hand_written_kind_ticket_with_a_priority_is_judged_without_it(self) -> None:
        self.set_machine_limit(1)
        self.client_ticket(0, "plain", "o/a", 60)
        self.client_ticket(1, "lean-priority", "o/b", 60, priority="bug:#1")
        self.write_kind(1, "lean")
        self.decider_pass()
        self.assertEqual(self.granted(), ["plain"])
        self.assertNotIn("[優先", self.status())

    def write_kind(self, number: int, kind: str) -> None:
        path = next(p for p in self.tickets() if p.name.startswith(f"{number:020d}-"))
        record = json.loads(path.read_text())
        record["kind"] = kind
        # Rewritten in place, as the owner's lock is on this inode.
        with path.open("r+") as handle:
            handle.write(json.dumps(record))

    def test_a_nested_kind_run_needs_a_parent_of_that_kind(self) -> None:
        self.set_machine_limit(2)
        repo = self.repository("a")
        for outer, inner, code in (((), ("--kind", "lean"), 2), (("--kind", "lean"), ("--kind", "lean"), 0),
                                   (("--kind", "apalache"), ("--kind", "lean"), 2), (("--kind", "lean"), (), 0)):
            nested = [sys.executable, str(CLIENT), "run", *inner, "--", sys.executable, "-c", "pass"]
            done = subprocess.run(
                [sys.executable, str(CLIENT), "run", *outer, "--", *nested],
                env=self.env(), cwd=repo, capture_output=True, text=True, timeout=TIMEOUT,
            )
            self.assertEqual(done.returncode, code, (outer, inner, done.stderr))
            if code:
                self.assertIn("外側の heavy-queue run に --kind lean を付けてください", done.stderr)

    def test_kind_is_refused_with_priority_or_exclusive(self) -> None:
        for flags in (("--kind", "lean", "--priority", "bug:#1"), ("--kind", "apalache", "--exclusive"), ("--kind", "tla",)):
            done = subprocess.run(
                [sys.executable, str(CLIENT), "run", *flags, "--", "true"],
                env=self.env(), capture_output=True, text=True, timeout=TIMEOUT,
            )
            self.assertEqual(done.returncode, 2, (flags, done.stderr))
        self.assertEqual(self.tickets(), [])

    # Ported from the Python copy's tests of its ticket module (oracle/check_pr_queue_test.py).

    def test_positional_tickets_are_rewritten_in_place_under_their_owner_lock(self) -> None:
        positional = self.write_ticket(1, {"pid": 11, "worktree": "/w", "enqueued": 0, "exclusive": False, "requested": 3})
        fair = self.write_ticket(2, {"pid": 12, "worktree": "/w", "enqueued": 0, "exclusive": False,
                                     "requested": None, "repo": "o/r"})
        before_fair, inode = fair.read_bytes(), positional.stat().st_ino
        self.hold(positional)
        self.hold(fair)
        self.decider_pass()
        self.assertEqual(positional.stat().st_ino, inode)
        self.assertEqual(
            json.loads(positional.read_text(encoding="utf-8")),
            {"pid": 11, "worktree": "/w", "enqueued": 0, "exclusive": False, "limit": 3},
        )
        self.assertEqual(fair.read_bytes(), before_fair)

    def test_the_mixed_copy_deadlock_of_1858_clears_once_positional_tickets_are_marked(self) -> None:
        self.set_machine_limit(3)
        for number, record in enumerate([
            {"pid": 21, "requested": None, "repo": "o/fraktor"},
            {"pid": 22, "requested": None, "repo": "o/fraktor"},
            {"pid": 25, "requested": None, "repo": "o/fraktor"},
            {"pid": 26, "requested": None, "repo": "o/fraktor"},
            {"pid": 23, "requested": 3},
            {"pid": 24, "requested": None, "repo": "o/other"},
        ]):
            self.hold(self.write_ticket(number, {"worktree": "/w", "enqueued": 0, "exclusive": False, **record}))
        (self.queue / f"{0:020d}-21.ticket.started").touch()
        self.decider_pass()
        listing = self.status()
        self.assertIn("開始するところ（自分で判定する版の持ち主。", next(l for l in listing.splitlines() if "pid 24 " in l))
        self.assertEqual(json.loads((self.queue / f"{4:020d}-23.ticket").read_text())["limit"], 3)

    def test_a_marked_positional_ticket_keeps_the_limit_its_owner_waits_by(self) -> None:
        self.set_machine_limit(2)
        self.hold(self.write_ticket(1, {"pid": 41, "worktree": "/w", "enqueued": 0, "exclusive": False,
                                        "requested": 1, "repo": "o/a", "ages": True, "decider": True}))
        self.hold(self.write_ticket(2, {"pid": 42, "worktree": "/w", "enqueued": 0, "exclusive": False, "requested": 1}))
        self.assertEqual(self.decider_pass(), [f"{1:020d}-41.ticket"])

    def test_status_shows_when_a_running_ticket_began_apart_from_when_it_queued(self) -> None:
        ticket = self.write_ticket(1, {"pid": os.getpid(), "worktree": "/marked", "enqueued": 0, "requested": None, "repo": "r"})
        began = 3 * 3600 + 25 * 60 + 7
        marker = self.queue / (ticket.name + ".started")
        marker.touch()
        os.utime(marker, (began, began))
        self.hold(ticket)
        clock = lambda s: time.strftime("%H:%M:%S", time.localtime(s))  # noqa: E731
        self.assertIn(f"実行中: pid {os.getpid()} /marked（{clock(0)} に並び、{clock(began)} から実行）", self.status())

    def test_install_switches_the_link_without_loading_an_agent(self) -> None:
        lib, bin_dir, agents = (self.workspace / name for name in ("lib", "bin", "agents"))
        dirs = {"HEAVY_QUEUE_LIB": str(lib), "HEAVY_QUEUE_BIN": str(bin_dir), "HEAVY_QUEUE_AGENTS": str(agents)}
        subprocess.run(["bash", str(ROOT / "scripts/install.sh"), "--no-service"], env={**os.environ, **dirs},
                       check=True, capture_output=True, timeout=TIMEOUT)
        link = bin_dir / "heavy-queue"
        self.assertEqual(link.resolve(), (lib / "heavy_queue.py").resolve())
        expected_unit = "heavy-queue-decider.service" if sys.platform.startswith("linux") else "local.heavy-queue.decider.plist"
        self.assertTrue((agents / expected_unit).exists())
        # The installed link finds the decider beside itself: no variable, and not on PATH.
        env = {k: v for k, v in self.env(1).items() if k != "HEAVY_QUEUE_DECIDER"}
        env["PATH"] = os.pathsep.join(
            d for d in env.get("PATH", "").split(os.pathsep) if d and not (Path(d) / "heavy-queue-decider").exists()
        )
        self.set_machine_limit(1)
        result = subprocess.run([str(link), "run", "--", sys.executable, "-c", "raise SystemExit(4)"],
                                env=env, capture_output=True, text=True, timeout=TIMEOUT)
        self.assertEqual((result.returncode, result.stderr), (4, ""))
        self.assertEqual(self.tickets(), [])
        listing = subprocess.run([str(link), "status"], env=env, capture_output=True, text=True, timeout=TIMEOUT)
        self.assertEqual(listing.returncode, 0, listing.stderr)
        self.assertIn("heavy-queue の同時実行の上限: 1", listing.stdout)


if __name__ == "__main__":
    unittest.main()

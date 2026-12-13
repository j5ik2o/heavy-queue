"""scripts/install.sh keeps the version it replaces, and scripts/rollback.sh goes back to that
version, never to the Python copy without --kind (check_pr_queue.py).

Each test copies the two scripts into a scratch checkout with a stand-in decider, so no build is needed.
Usage: python3 -m unittest tests/test_rollback.py
"""

from __future__ import annotations

import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
TIMEOUT = 30.0


class RollbackTest(unittest.TestCase):
    def setUp(self) -> None:
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.workspace = Path(temporary.name)
        self.checkout = self.workspace / "checkout"
        for path in ("scripts/install.sh", "scripts/rollback.sh", "launchd/local.heavy-queue.decider.plist.in"):
            (self.checkout / path).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(ROOT / path, self.checkout / path)
        self.lib, self.bin, self.agents = (self.workspace / name for name in ("lib", "bin", "agents"))
        self.lib.mkdir()
        (self.lib / "check_pr_queue.py").write_text("# the Python copy without --kind\n")
        self.link = self.bin / "heavy-queue"
        self.plist = self.agents / "local.heavy-queue.decider.plist"
        stubs = self.workspace / "stubs"
        stubs.mkdir()
        launchctl = stubs / "launchctl"
        launchctl.write_text('#!/bin/sh\necho "$*" >> "$LAUNCHCTL_LOG"\n'
                             '[ "$1" = bootstrap ] && [ -n "${LAUNCHCTL_FAIL:-}" ] && exit 5\nexit 0\n')
        launchctl.chmod(0o755)
        if shutil.which("plutil") is None:
            plutil = stubs / "plutil"
            plutil.write_text("#!/bin/sh\nexit 0\n")
            plutil.chmod(0o755)
        self.launchctl_log = self.workspace / "launchctl.log"
        self.stub_env = {
            "HEAVY_QUEUE_OS": "Darwin",
            "PATH": f"{stubs}{os.pathsep}{os.environ['PATH']}",
            "LAUNCHCTL_LOG": str(self.launchctl_log),
        }

    def build(self, version: str) -> None:
        decider = self.checkout / "target/release/heavy-queue-decider"
        decider.parent.mkdir(parents=True, exist_ok=True)
        decider.write_text(f"#!/bin/sh\necho decider {version}\n")
        decider.chmod(0o755)
        client = self.checkout / "client/heavy_queue.py"
        client.parent.mkdir(parents=True, exist_ok=True)
        client.write_text(f"# client {version}\n")

    def script(self, name: str, *args: str, **env: str) -> subprocess.CompletedProcess[str]:
        dirs = {"HEAVY_QUEUE_LIB": str(self.lib), "HEAVY_QUEUE_BIN": str(self.bin), "HEAVY_QUEUE_AGENTS": str(self.agents)}
        return subprocess.run(["bash", str(self.checkout / "scripts" / name), *args],
                              env={**os.environ, **dirs, **self.stub_env, **env}, cwd=self.workspace,
                              capture_output=True, text=True, timeout=TIMEOUT)

    def launchctl_calls(self) -> list[str]:
        return self.launchctl_log.read_text().splitlines() if self.launchctl_log.exists() else []

    def install(self, version: str) -> None:
        self.build(version)
        result = self.script("install.sh", "--no-launchd")
        self.assertEqual(result.returncode, 0, result.stderr)

    def installed(self) -> tuple[Path, str, str]:
        return (self.link.resolve(), (self.bin / "heavy-queue-decider").read_text(),
                (self.lib / "heavy_queue.py").read_text())

    def assert_installed(self, version: str, plist: bool = True) -> None:
        self.assertEqual(self.installed(),
                         ((self.lib / "heavy_queue.py").resolve(), f"#!/bin/sh\necho decider {version}\n", f"# client {version}\n"))
        self.assertEqual(self.plist.exists(), plist)

    def test_rollback_restores_the_previous_decider_and_client_and_keeps_the_kind_client_linked(self) -> None:
        self.install("v1")
        self.install("v2")
        result = self.script("rollback.sh", "--no-launchd")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assert_installed("v1")

    def test_a_second_rollback_stops_and_changes_nothing(self) -> None:
        self.install("v1")
        self.install("v2")
        self.assertEqual(self.script("rollback.sh", "--no-launchd").returncode, 0)
        result = self.script("rollback.sh", "--no-launchd")
        self.assertNotEqual(result.returncode, 0)
        self.assert_installed("v1")

    def test_reinstalling_the_same_build_keeps_the_version_before_it(self) -> None:
        self.install("v1")
        self.install("v2")
        self.install("v2")
        self.assertEqual(self.script("rollback.sh", "--no-launchd").returncode, 0)
        self.assert_installed("v1")

    def test_rollback_without_a_previous_version_stops_and_changes_nothing(self) -> None:
        self.install("v1")
        result = self.script("rollback.sh", "--no-launchd")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("cargo build --release", result.stderr)
        self.assert_installed("v1")

    def test_rollback_refuses_an_unknown_argument(self) -> None:
        self.install("v1")
        self.install("v2")
        result = self.script("rollback.sh", "--legacy-python-without-kind")
        self.assertEqual(result.returncode, 2)
        self.assert_installed("v2")

    def test_rollback_reloads_the_agent_from_the_installed_plist(self) -> None:
        self.install("v1")
        self.install("v2")
        result = self.script("rollback.sh")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assert_installed("v1")
        uid = os.getuid()
        self.assertEqual(self.launchctl_calls(),
                         [f"bootout gui/{uid}/local.heavy-queue.decider", f"bootstrap gui/{uid} {self.plist}"])

    def test_rollback_without_the_plist_stops_and_changes_nothing(self) -> None:
        self.install("v1")
        self.install("v2")
        self.plist.unlink()
        result = self.script("rollback.sh")
        self.assertNotEqual(result.returncode, 0)
        self.assert_installed("v2", plist=False)
        self.assertEqual(self.launchctl_calls(), [])

    def test_a_rollback_whose_reload_failed_can_be_run_again(self) -> None:
        self.install("v1")
        self.install("v2")
        self.assertNotEqual(self.script("rollback.sh", LAUNCHCTL_FAIL="1").returncode, 0)
        result = self.script("rollback.sh")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assert_installed("v1")

    def test_rollback_with_relative_directories_links_the_client_by_its_full_path(self) -> None:
        relative = {"HEAVY_QUEUE_LIB": "lib", "HEAVY_QUEUE_BIN": "bin", "HEAVY_QUEUE_AGENTS": "agents"}
        for version in ("v1", "v2"):
            self.build(version)
            self.assertEqual(self.script("install.sh", "--no-launchd", **relative).returncode, 0)
        result = self.script("rollback.sh", "--no-launchd", **relative)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assert_installed("v1")


if __name__ == "__main__":
    unittest.main()

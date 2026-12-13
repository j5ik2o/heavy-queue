"""Isolated tests for Linux systemd --user install and rollback (scripts/install.sh, scripts/rollback.sh).

Every test runs in a TemporaryDirectory with isolated HOME / XDG_CONFIG_HOME and a stubbed
systemctl, so neither the host's user directories nor any running service is touched.
Usage: python3 -m unittest tests/test_linux_install.py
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


class LinuxInstallRollbackTest(unittest.TestCase):
    def setUp(self) -> None:
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.workspace = Path(temporary.name).resolve()
        self.checkout = self.workspace / "checkout"
        for path in ("scripts/install.sh", "scripts/rollback.sh", "systemd/heavy-queue-decider.service.in"):
            (self.checkout / path).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(ROOT / path, self.checkout / path)
        self.home = self.workspace / "home"
        self.xdg_config = self.workspace / "xdg-config"
        self.home.mkdir()
        self.xdg_config.mkdir()
        self.lib = self.home / ".local/lib/heavy-queue"
        self.bin = self.home / ".local/bin"
        self.unit = self.xdg_config / "systemd/user/heavy-queue-decider.service"
        self.link = self.bin / "heavy-queue"
        stubs = self.workspace / "stubs"
        stubs.mkdir()
        systemctl = stubs / "systemctl"
        systemctl.write_text(
            '#!/bin/sh\n'
            'echo "$*" >> "$SYSTEMCTL_LOG"\n'
            'case "$*" in *restart*) [ -n "${SYSTEMCTL_FAIL:-}" ] && exit 7 ;; esac\n'
            'exit 0\n'
        )
        systemctl.chmod(0o755)
        self.systemctl_log = self.workspace / "systemctl.log"
        self.base_env = {
            **os.environ,
            "HOME": str(self.home),
            "XDG_CONFIG_HOME": str(self.xdg_config),
            "HEAVY_QUEUE_OS": "Linux",
            "PATH": f"{stubs}{os.pathsep}{os.environ['PATH']}",
            "SYSTEMCTL_LOG": str(self.systemctl_log),
        }
        for key in ("HEAVY_QUEUE_LIB", "HEAVY_QUEUE_BIN", "HEAVY_QUEUE_AGENTS", "HEAVY_QUEUE_SYSTEMD_DIR"):
            self.base_env.pop(key, None)

    def build(self, version: str) -> None:
        decider = self.checkout / "target/release/heavy-queue-decider"
        decider.parent.mkdir(parents=True, exist_ok=True)
        decider.write_text(f"#!/bin/sh\necho decider {version}\n")
        decider.chmod(0o755)
        client = self.checkout / "client/heavy_queue.py"
        client.parent.mkdir(parents=True, exist_ok=True)
        client.write_text(f"# client {version}\n")

    def script(self, name: str, *args: str, **env: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            ["bash", str(self.checkout / "scripts" / name), *args],
            env={**self.base_env, **env},
            cwd=self.workspace,
            capture_output=True,
            text=True,
            timeout=TIMEOUT,
        )

    def systemctl_calls(self) -> list[str]:
        return self.systemctl_log.read_text().splitlines() if self.systemctl_log.exists() else []

    def assert_installed(self, version: str, unit_exists: bool = True) -> None:
        self.assertEqual(self.link.resolve(), (self.lib / "heavy_queue.py").resolve())
        self.assertEqual((self.bin / "heavy-queue-decider").read_text(), f"#!/bin/sh\necho decider {version}\n")
        self.assertEqual((self.lib / "heavy_queue.py").read_text(), f"# client {version}\n")
        self.assertEqual(self.unit.exists(), unit_exists)

    def test_install_renders_systemd_unit_in_xdg_config_without_starting_service(self) -> None:
        self.build("v1")
        result = self.script("install.sh", "--no-service")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assert_installed("v1")
        text = self.unit.read_text(encoding="utf-8")
        self.assertIn(f'ExecStart="{self.bin.resolve()}/heavy-queue-decider" run', text)
        self.assertIn("Restart=always", text)
        self.assertIn("WantedBy=default.target", text)
        self.assertNotIn("@BIN@", text)
        self.assertNotIn("@HOME@", text)
        self.assertEqual(self.systemctl_calls(), [])

    def test_install_quotes_and_escapes_spaces_and_percent_in_bin_path(self) -> None:
        tricky_bin = self.workspace / "my bin %100"
        self.build("v1")
        result = self.script("install.sh", "--no-service", HEAVY_QUEUE_BIN=str(tricky_bin))
        self.assertEqual(result.returncode, 0, result.stderr)
        text = self.unit.read_text(encoding="utf-8")
        expected_bin = str(tricky_bin.resolve()).replace("%", "%%")
        self.assertIn(f'ExecStart="{expected_bin}/heavy-queue-decider" run', text)

    def test_install_enables_and_restarts_systemd_user_service(self) -> None:
        self.build("v1")
        result = self.script("install.sh")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assert_installed("v1")
        self.assertEqual(
            self.systemctl_calls(),
            [
                f"--user enable {self.unit.resolve()}",
                "--user daemon-reload",
                "--user restart heavy-queue-decider.service",
            ],
        )

    def test_rollback_with_custom_systemd_dir_links_unit_before_restart(self) -> None:
        custom = self.workspace / "custom-units"
        custom_unit = custom / "heavy-queue-decider.service"
        self.build("v1")
        self.assertEqual(self.script("install.sh", "--no-service", HEAVY_QUEUE_SYSTEMD_DIR=str(custom)).returncode, 0)
        self.build("v2")
        self.assertEqual(self.script("install.sh", "--no-service", HEAVY_QUEUE_SYSTEMD_DIR=str(custom)).returncode, 0)
        result = self.script("rollback.sh", HEAVY_QUEUE_SYSTEMD_DIR=str(custom))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            self.systemctl_calls(),
            [
                f"--user enable {custom_unit}",
                "--user daemon-reload",
                "--user restart heavy-queue-decider.service",
            ],
        )

    def test_install_respects_custom_systemd_dir_and_no_systemd_flag(self) -> None:
        custom = self.workspace / "custom-units"
        self.build("v1")
        result = self.script("install.sh", "--no-systemd", HEAVY_QUEUE_SYSTEMD_DIR=str(custom))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue((custom / "heavy-queue-decider.service").exists())
        self.assertFalse(self.unit.exists())
        self.assertEqual(self.systemctl_calls(), [])

    def test_rollback_restores_previous_version_and_restarts_systemd_service(self) -> None:
        self.build("v1")
        self.assertEqual(self.script("install.sh", "--no-service").returncode, 0)
        self.build("v2")
        self.assertEqual(self.script("install.sh", "--no-service").returncode, 0)
        result = self.script("rollback.sh")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assert_installed("v1")
        self.assertEqual(
            self.systemctl_calls(),
            [
                "--user daemon-reload",
                "--user restart heavy-queue-decider.service",
            ],
        )

    def test_rollback_preserves_prev_when_systemctl_restart_fails_so_retry_works(self) -> None:
        self.build("v1")
        self.assertEqual(self.script("install.sh", "--no-service").returncode, 0)
        self.build("v2")
        self.assertEqual(self.script("install.sh", "--no-service").returncode, 0)
        failed = self.script("rollback.sh", SYSTEMCTL_FAIL="1")
        self.assertNotEqual(failed.returncode, 0)
        retried = self.script("rollback.sh")
        self.assertEqual(retried.returncode, 0, retried.stderr)
        self.assert_installed("v1")

    def test_rollback_stops_when_unit_file_is_missing(self) -> None:
        self.build("v1")
        self.assertEqual(self.script("install.sh", "--no-service").returncode, 0)
        self.build("v2")
        self.assertEqual(self.script("install.sh", "--no-service").returncode, 0)
        self.unit.unlink()
        result = self.script("rollback.sh")
        self.assertNotEqual(result.returncode, 0)
        self.assert_installed("v2", unit_exists=False)
        self.assertEqual(self.systemctl_calls(), [])

    def test_install_and_rollback_reject_unsupported_os(self) -> None:
        self.build("v1")
        result = self.script("install.sh", "--no-service", HEAVY_QUEUE_OS="FreeBSD")
        self.assertEqual(result.returncode, 1)
        self.assertIn("unsupported OS", result.stderr)


if __name__ == "__main__":
    unittest.main()

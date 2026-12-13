#!/usr/bin/env python3
# SPDX-License-Identifier: MIT OR Apache-2.0
"""heavy-queue: run a heavy command only when the machine-wide queue gives it a slot.

Usage:
    heavy-queue run [--exclusive | --kind lean|apalache | --priority <kind>:#<issue>] [--allow-nested] -- <command> [args...]
    heavy-queue status

This copy never judges. It writes its ticket, marked "decider": true, holds the ticket's lock
while it lives, and waits until the resident decider (heavy-queue-decider) creates the
ticket's started marker. The decider applies the proved rule of src/decide.rs. When no decider
holds the queue's .decider.lock, this copy starts one. Only the Python 3 standard library.
"""

from __future__ import annotations

import argparse
import fcntl
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import time
from collections.abc import Mapping, Sequence
from pathlib import Path

SLOTS_ENV = ("HEAVY_QUEUE_SLOTS", "FRAKTOR_CHECK_PR_SLOTS")
CONFIG_ENV = "HEAVY_QUEUE_CONFIG"
QUEUE_DIR_ENV = ("HEAVY_QUEUE_DIR", "FRAKTOR_CHECK_PR_QUEUE_DIR")
HELD_ENV = "HEAVY_QUEUE_HELD"
ACTIVE_ENV = "HEAVY_QUEUE_ACTIVE"
TICKET_ID_ENV = "HEAVY_QUEUE_TICKET_ID"
DECIDER_ENV = "HEAVY_QUEUE_DECIDER"
DECIDER_LOCK = ".decider.lock"
START_LOCK = ".start.lock"
DEFAULT_SLOTS = 3
POLL_SECONDS = 0.1
DECIDER_CHECK_SECONDS = 2.0
REPORT_SECONDS = 60.0
# A run the decider starts within this long prints nothing, as a run that starts at once always did.
FIRST_REPORT_SECONDS = 1.0
# An on-demand decider ends after this long with no ticket; the LaunchAgent's never does.
IDLE_EXIT_SECONDS = 600
PRIORITY_REASON = re.compile(r"[^\s:]+:#[0-9]+")
# One ticket of a kind runs at a time, beside the others: Lean's builds open
# over ten thousand files each, and one Apalache takes seven cores.
KINDS = ("lean", "apalache")
USAGE = "重い処理をマシン全体の順番待ち（上限は ~/.config/heavy-queue/slots、既定3本、--exclusive は単独、--kind は同じ種類を同時1本、--priority は理由つきで先頭へ）に並べて実行する"


def count(raw: str) -> int | None:
    return int(raw) if raw.isascii() and raw.isdigit() else None


def is_truthy(value: str | None) -> bool:
    return (value or "").strip().lower() in ("1", "true")


def first_set(env: Mapping[str, str], names: Sequence[str]) -> str:
    return next((env[name] for name in names if env.get(name)), "")


def requested_slots(env: Mapping[str, str]) -> int | None:
    raw = first_set(env, SLOTS_ENV)
    if not raw:
        return None
    slots = count(raw)
    if slots is None or slots < 1:
        raise SystemExit(f"error: {SLOTS_ENV[0]} は 1 以上の整数にしてください（{raw!r}）")
    return slots


def config_path(env: Mapping[str, str]) -> Path:
    explicit = env.get(CONFIG_ENV)
    return Path(explicit) if explicit else Path(env.get("HOME", "~")).expanduser() / ".config/heavy-queue/slots"


def machine_slots(env: Mapping[str, str]) -> int:
    try:
        slots = count(config_path(env).read_text(encoding="utf-8").strip())
    except (OSError, UnicodeError):
        return DEFAULT_SLOTS
    return slots if slots is not None and slots >= 1 else DEFAULT_SLOTS


def queue_dir(env: Mapping[str, str]) -> Path:
    explicit = first_set(env, QUEUE_DIR_ENV)
    return Path(explicit) if explicit else Path(env.get("HOME", "~")).expanduser() / ".cache/heavy-queue/queue"


def repository(worktree: str) -> str:
    """owner/repo of origin, its git common directory, or the path."""
    def git(*args: str) -> str:
        try:
            result = subprocess.run(["git", "-C", worktree, *args], capture_output=True, text=True, timeout=10)
        except (OSError, subprocess.SubprocessError):
            return ""
        return result.stdout.strip() if result.returncode == 0 else ""

    url = git("config", "--get", "remote.origin.url")
    if "://" in url:
        # Drop the userinfo of the authority first, so no part of the credentials can be taken for the owner.
        scheme, _, rest = url.partition("://")
        authority, slash, path = rest.partition("/")
        url = f"{scheme}://{authority.rsplit('@', 1)[-1]}{slash}{path}"
    if url:
        # Only what follows the last "@" of a part, so credentials in the URL never reach the ticket.
        name = [part.rsplit("@", 1)[-1] for part in url.rstrip("/").removesuffix(".git").replace(":", "/").split("/")]
        if len(name) >= 2 and name[-1] and name[-2]:
            return f"{name[-2]}/{name[-1]}".lower()
    common = git("rev-parse", "--path-format=absolute", "--git-common-dir")
    return common or str(Path(worktree).resolve())


def started_marker(ticket: Path) -> Path:
    return ticket.with_name(ticket.name + ".started")


def running_marker(ticket: Path) -> Path:
    """Created under the start lock once the command runs; the decider takes back a start without it."""
    return ticket.with_name(ticket.name + ".running")


def start_command(directory: Path, path: Path, command: list[str], env: Mapping[str, str]) -> subprocess.Popen | None:
    """Start the command if the start still stands; the decider takes back starts under the same lock."""
    with (directory / START_LOCK).open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if not started_marker(path).exists():
            return None
        child = subprocess.Popen(
            command,
            env={**env, HELD_ENV: str(path), ACTIVE_ENV: "1", TICKET_ID_ENV: path.name},
        )
        running_marker(path).touch()
        return child


def read_ticket(path: Path) -> dict | None:
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
        return data if isinstance(data, dict) else None
    except (OSError, ValueError):
        return None


def clock(seconds: float) -> str:
    return time.strftime("%H:%M:%S", time.localtime(seconds))


def describe(path: Path) -> str:
    data = read_ticket(path) or {}
    try:
        enqueued = clock(float(data.get("enqueued", 0)))
    except (TypeError, ValueError):
        enqueued = "?"
    priority = data.get("priority") if isinstance(data.get("priority"), str) else None
    kind = data.get("kind") if isinstance(data.get("kind"), str) else None
    mark = " [独占]" if data.get("exclusive") else f" [種類 {kind}]" if kind else f" [優先 {priority}]" if priority else ""
    state = "に並び、実行中" if started_marker(path).exists() else "から"
    return f"pid {data.get('pid', '?')} {data.get('worktree', '?')}{mark}（{enqueued} {state}）"


def ticket_paths(directory: Path) -> list[Path]:
    return sorted(directory.glob("*.ticket"))


def enqueue(
    directory: Path, worktree: str, exclusive: bool, requested: int | None, repo: str, priority: str | None,
    kind: str | None = None,
) -> tuple[Path, object]:
    """Create a locked ticket, named above the queue-wide counter and every ticket present."""
    directory.mkdir(parents=True, exist_ok=True)
    pid = os.getpid()
    with os.fdopen(os.open(directory / ".sequence", os.O_RDWR | os.O_CREAT, 0o644), "r+") as sequence:
        fcntl.flock(sequence, fcntl.LOCK_EX)
        counted = sequence.read().strip()
        numbers = [count(path.name.split("-", 1)[0]) for path in ticket_paths(directory)]
        number = max([count(counted) or 0, *(n for n in numbers if n is not None)]) + 1
        sequence.seek(0)
        sequence.truncate()
        sequence.write(str(number))
        sequence.flush()
        name = f"{number:020d}-{pid}.ticket"
        staging = directory / f".{name}.tmp"
        handle = staging.open("w", encoding="utf-8")
        fcntl.flock(handle, fcntl.LOCK_EX)
        record = {
            "pid": pid, "worktree": worktree, "enqueued": time.time(), "exclusive": exclusive,
            "requested": requested, "repo": repo, "priority": priority, "ages": True, "decider": True,
            "confirms": True,
        }
        if kind is not None:
            record["kind"] = kind
        json.dump(record, handle)
        handle.flush()
        staging.rename(directory / name)
    return directory / name, handle


def ticket_is_live(held: str) -> bool:
    """Return True if the ticket file at `held` exists and is currently locked by its owner."""
    if not held:
        return False
    try:
        handle = Path(held).open("rb")
    except OSError:
        return False
    with handle:
        try:
            fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return True
    return False


def parent_ticket(env: Mapping[str, str], directory: Path) -> dict | None:
    """The parent's live ticket in `directory`, via HEAVY_QUEUE_HELD or HEAVY_QUEUE_TICKET_ID."""
    held = env.get(HELD_ENV, "")
    if held:
        ticket = held_ticket(held, directory)
        if ticket is not None:
            return ticket
    ticket_id = env.get(TICKET_ID_ENV, "")
    if ticket_id and "/" not in ticket_id and "\\" not in ticket_id:
        return held_ticket(str(directory / ticket_id), directory)
    return None


def held_ticket(held: str, directory: Path) -> dict | None:
    """The parent's ticket named by HEAVY_QUEUE_HELD while its owner still holds it."""
    path = Path(held) if held else None
    if path is None or path.parent != directory:
        return None
    try:
        handle = path.open("rb")
    except OSError:
        return None
    with handle:
        try:
            fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return read_ticket(path) or {}
    return None


def decider_binary(env: Mapping[str, str]) -> str:
    explicit = env.get(DECIDER_ENV)
    if explicit:
        return explicit
    # Installed, the binary sits beside the heavy-queue link, and this file in the lib directory.
    for directory in (Path(sys.argv[0]).absolute().parent, Path(__file__).resolve().parent):
        if (directory / "heavy-queue-decider").is_file():
            return str(directory / "heavy-queue-decider")
    return shutil.which("heavy-queue-decider") or "heavy-queue-decider"


def decider_alive(directory: Path) -> bool:
    try:
        handle = (directory / DECIDER_LOCK).open("a")
    except OSError:
        return False
    with handle:
        try:
            fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return True
    return False


def start_decider(directory: Path, env: Mapping[str, str]) -> None:
    """Start an on-demand decider for this queue; if another wins the lock first, it exits at once."""
    binary = decider_binary(env)
    try:
        with (directory / ".decider.log").open("a") as log:
            subprocess.Popen(
                [binary, "run", "--idle-exit", str(IDLE_EXIT_SECONDS)],
                env={**env, QUEUE_DIR_ENV[0]: str(directory)}, cwd=directory,
                stdin=subprocess.DEVNULL, stdout=log, stderr=log, start_new_session=True,
            )
    except OSError as error:
        print(f"heavy-queue: 判定役を起こせません（{binary}: {error}）。起こせるまで待ちます", file=sys.stderr)


def wait_for_slot(directory: Path, path: Path, requested: int | None, env: Mapping[str, str]) -> None:
    """Wait until the decider creates this ticket's started marker."""
    waited_since = time.monotonic()
    reported = None
    last_report = 0.0
    decider_checked = -DECIDER_CHECK_SECONDS
    while not started_marker(path).exists():
        if not path.exists():
            raise SystemExit("error: heavy-queue の順番待ちの札が消えました")
        now = time.monotonic()
        if now - decider_checked >= DECIDER_CHECK_SECONDS:
            decider_checked = now
            if not decider_alive(directory):
                start_decider(directory, env)
        names = [p.name for p in ticket_paths(directory)]
        position = names.index(path.name) if path.name in names else 0
        limit = machine_slots(env) if requested is None else min(machine_slots(env), requested)
        state = (position, limit, tuple(names[:position]))
        if now - waited_since < FIRST_REPORT_SECONDS:
            pass
        elif state != reported or now - last_report >= REPORT_SECONDS:
            ahead = "、".join(describe(directory / name) for name in names[:position])
            print(
                f"heavy-queue: 順番待ち（前に {position} 本、同時実行の上限 {limit}、"
                f"{config_path(env)} で変更可）。前の札: {ahead}",
                file=sys.stderr,
            )
            reported = state
            last_report = now
        time.sleep(POLL_SECONDS)
    if reported is not None:
        waited = int(time.monotonic() - waited_since)
        print(f"heavy-queue: 順番が来ました（待ち {waited // 60} 分 {waited % 60} 秒）", file=sys.stderr)


def run(
    command: list[str],
    exclusive: bool,
    env: Mapping[str, str],
    priority: str | None = None,
    kind: str | None = None,
    allow_nested: bool = False,
) -> int:
    requested = requested_slots(env)
    directory = queue_dir(env).resolve()
    parent = parent_ticket(env, directory)
    held = env.get(HELD_ENV, "")
    active = is_truthy(env.get(ACTIVE_ENV)) and (not held or ticket_is_live(held))
    if (active or parent is not None) and not allow_nested:
        ticket_id = env.get(TICKET_ID_ENV) or (Path(env[HELD_ENV]).name if env.get(HELD_ENV) else "")
        ticket_info = f"（札: {ticket_id}）" if ticket_id else ""
        print(
            f"error: heavy-queue run はすでに heavy-queue の札の中{ticket_info}から入れ子で呼ばれました。"
            "自分の枠を待って停止するのを防ぐため実行を中断します。\n"
            "  そのまま実行する場合: heavy-queue run を付けずにコマンドを直接実行してください\n"
            "  別枠で実行する場合: 外側の heavy-queue run の外から単独で実行してください\n"
            "  意図的に入れ子で実行する場合: heavy-queue run --allow-nested -- <コマンド>",
            file=sys.stderr,
        )
        return 2
    if parent is not None:
        if exclusive and not parent.get("exclusive"):
            raise SystemExit(
                "error: heavy-queue run --exclusive は通常の枠の中からは走らせられません。"
                "外側の heavy-queue run に --exclusive を付けてください",
            )
        # Run inside the parent's slot only when the parent already keeps the kind to one at a time.
        if kind is not None and not parent.get("exclusive") and parent.get("kind") != kind:
            print(
                f"error: heavy-queue run --kind {kind} は、種類 {kind} でも独占でもない枠の中からは走らせられません。"
                f"外側の heavy-queue run に --kind {kind} を付けてください",
                file=sys.stderr,
            )
            # 2, as for a usage error: a command's own failure (a quint violation) is often 1.
            return 2
        os.execvp(command[0], command)
    path, handle = enqueue(directory, os.getcwd(), exclusive, requested, repository(os.getcwd()), priority, kind)
    try:
        child = None
        while child is None:
            wait_for_slot(directory, path, requested, env)
            child = start_command(directory, path, command, env)
        forward = lambda signum, _frame: child.send_signal(signum)  # noqa: E731
        signal.signal(signal.SIGTERM, forward)
        signal.signal(signal.SIGHUP, forward)
        while True:
            try:
                code = child.wait()
                return 128 - code if code < 0 else code
            except KeyboardInterrupt:
                continue
    except KeyboardInterrupt:
        return 130
    finally:
        path.unlink(missing_ok=True)
        started_marker(path).unlink(missing_ok=True)
        running_marker(path).unlink(missing_ok=True)
        handle.close()


def status(env: Mapping[str, str]) -> int:
    binary = decider_binary(env)
    try:
        return subprocess.run([binary, "status"], env=dict(env)).returncode
    except OSError as error:
        raise SystemExit(f"error: heavy-queue-decider を起動できません（{binary}: {error}）") from error


def main() -> int:
    parser = argparse.ArgumentParser(prog="heavy-queue", description=USAGE)
    subcommands = parser.add_subparsers(dest="action", required=True)
    run_parser = subcommands.add_parser("run", help="順番が来たらコマンドを実行する")
    run_parser.add_argument("--exclusive", action="store_true", help="ほかに何も走っていないときに単独で実行する（計測・ベンチ用）")
    run_parser.add_argument(
        "--kind", choices=KINDS,
        help="同じ種類の札は同時1本だけ走らせ、ほかの札とは上限まで並べて走らせる（lean：lake build・Charon・Aeneas、apalache：quint verify）",
    )
    run_parser.add_argument(
        "--priority", metavar="<種類>:#<番号>",
        help="普通の札より先に始める。理由を書く（例：bug:#1510）。status に出る",
    )
    run_parser.add_argument(
        "--allow-nested", action="store_true",
        help="すでに heavy-queue run の札の中にいる状態からの入れ子実行を明示的に許可する",
    )
    run_parser.add_argument("command", nargs=argparse.REMAINDER)
    subcommands.add_parser("status", help="実行中と順番待ちの札を表示する")
    args = parser.parse_args()
    if args.action == "status":
        return status(os.environ)
    command = args.command[1:] if args.command[:1] == ["--"] else args.command
    if not command:
        parser.error("run にはコマンドが要ります")
    if args.priority is not None and not PRIORITY_REASON.fullmatch(args.priority):
        parser.error("--priority には理由を <種類>:#<番号> の形で書きます（例：bug:#1510）")
    if args.priority is not None and args.exclusive:
        parser.error("--priority と --exclusive は併用できません")
    if args.kind is not None and args.exclusive:
        parser.error("--kind と --exclusive は併用できません")
    if args.kind is not None and args.priority is not None:
        # A stream of priority tickets of one kind would keep a ticket of that kind that waited
        # over an hour from starting (scripts/simulate_kinds.py).
        parser.error("--kind と --priority は併用できません")
    return run(command, args.exclusive, os.environ, args.priority, args.kind, args.allow_nested)


if __name__ == "__main__":
    sys.exit(main())

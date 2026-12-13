# heavy-queue

[日本語](README.md) (authoritative)

A machine-wide queue for heavy commands (builds, test suites, formal verification, etc.) that limits concurrency according to system load.

When multiple worktrees or repositories run heavy commands at the same time, they contend for CPU and memory and slow everything down. `heavy-queue` puts them into a single machine-wide queue judged by one resident decider, enforcing the concurrency limit while balancing per-repository fairness, priority runs, and per-kind serialization. It also includes `heavy-queue-remote-check` (plus Quint and Lean wrappers) to offload repository checks to throwaway Docker containers on remote hosts.

`heavy-queue` supports both macOS (`launchd`) and Linux (`systemd --user`). See [docs/linux-support.md](docs/linux-support.md) for Linux setup and operations.

## How It Works

### Resident Decider and Tickets

`heavy-queue` splits its work into a resident decider (`heavy-queue-decider`, Rust standard library only) and a waiting client (`heavy-queue` / `client/heavy_queue.py`, Python 3 standard library only).

- **Tickets**: Calling `heavy-queue run` creates a sequentially numbered ticket file `<20-digit-seq>-<pid>.ticket` in the queue directory (default: `~/.cache/heavy-queue/queue`) and waits while holding an `flock` on it. The client never decides its own turn.
- **Resident decider**: On macOS, a LaunchAgent (`local.heavy-queue.decider`) keeps `heavy-queue-decider run` running. It holds `.decider.lock` and runs a decision pass every 250 ms under `.start.lock`:
  - Drops tickets whose owners have died (unlocked tickets).
  - Rereads the concurrency limit file.
  - Creates `<ticket>.started` for each ticket eligible to start.
- **Start confirmation and take-back**: When the client sees `.started`, it acquires `.start.lock`, starts its command, and creates `<ticket>.running`. If a ticket still has no `.running` marker 30 seconds after `.started` is created (for example, an owner stopped with `SIGSTOP`), the decider revokes `.started`, passes over that ticket for 60 seconds, and gives the slot to the next ticket.
- **On-demand decider**: For queues without a resident decider (such as tests using a separate queue directory or manual setups), a waiting client starts `heavy-queue-decider run --idle-exit 600` within 2 seconds. It exits after 10 minutes with no tickets, and yields within 250 ms if a resident decider starts.

### Scheduling Rules (Tiers, Fairness, Priority, Kinds, and Last-Slot Rule)

The decision logic lives in `may_start` (`src/decide.rs`). Waiting tickets are chosen in three tiers:

1. **Priority tier (`--priority`)**: Starts ahead of regular tickets. Within this tier, repositories with fewer currently running tickets go first; ties break by queue order.
2. **Aged tier (waited over 60 minutes)**: Tickets that have waited at least 3,600 seconds. Within this tier, tickets start strictly in queue order (oldest first) regardless of repository so no aged ticket starves.
3. **Regular tier**: Repositories with fewer currently running non-priority tickets go first; ties break by queue order.

To prevent priority tickets from starving non-priority tickets, the **last-slot rule** applies:

- **When the limit is 2 or more**: While any non-priority ticket is waiting and none of them is running, the last free slot is kept for a non-priority ticket (priority tickets only start while at least one free slot remains). If at least one non-priority ticket is already running, or no non-priority ticket is waiting, priority tickets may use all slots.
- **When the limit is 1**: If the decider's last start was a priority ticket (recorded in `.decider.last-priority`) and an aged ticket is waiting, the next slot does not go to a priority ticket—priority and aged tickets take turns.

A **kind (`--kind lean` / `--kind apalache`)** ticket runs at most one ticket of that kind at a time. While one ticket of a kind runs, later tickets of the same kind wait while other kinds and regular tickets continue to start up to the concurrency limit.

An **exclusive (`--exclusive`)** ticket starts only when it reaches the head of the queue. No ticket behind an exclusive ticket may pass it.

## Installation and Rollback

### heavy-queue Core

Build the Rust release binary first, then run `scripts/install.sh` (`launchd` on macOS, `systemd --user` on Linux; see [docs/linux-support.md](docs/linux-support.md) for Linux details):

```sh
cargo build --release
bash scripts/install.sh
```

`scripts/install.sh` installs the following files and loads the LaunchAgent:

| Destination | Contents |
|---|---|
| `~/.local/bin/heavy-queue-decider` | Decider binary |
| `~/.local/lib/heavy-queue/heavy_queue.py` | Client script |
| `~/.local/bin/heavy-queue` | Symlink to `heavy_queue.py` |
| `~/Library/LaunchAgents/local.heavy-queue.decider.plist` | Resident decider LaunchAgent (generated from `launchd/local.heavy-queue.decider.plist.in`) |

You can override destinations with `HEAVY_QUEUE_BIN`, `HEAVY_QUEUE_LIB`, and `HEAVY_QUEUE_AGENTS`. Passing `--no-launchd` writes the plist without calling `launchctl` (without a resident agent, clients spawn an on-demand decider automatically, or you can run `heavy-queue-decider run` directly).

To roll back to the previous installed pair saved in `$HEAVY_QUEUE_LIB/prev`:

```sh
bash scripts/rollback.sh
```

`rollback.sh` restores the previous `heavy-queue-decider` and `heavy_queue.py` and reloads the LaunchAgent (`--no-launchd` skips the reload).

### heavy-queue-remote-check

After installing `heavy-queue`, install the remote check wrapper:

```sh
bash remote-check/install.sh
```

This installs `~/.local/lib/heavy-queue-remote-check/` and symlinks `heavy-queue-remote-check`, `heavy-queue-quint-verify`, and `heavy-queue-lean-verify` into `~/.local/bin/`, and creates commented templates for `~/.config/heavy-queue-remote-check/hosts` and `repos` if missing. Add your remote hosts to `hosts`, then build the container images on each host once per tag through the dedicated remote queue:

```sh
HEAVY_QUEUE_DIR=~/.cache/heavy-queue-remote-check/queue \
HEAVY_QUEUE_CONFIG=~/.config/heavy-queue-remote-check/slots \
  heavy-queue run -- ~/.local/lib/heavy-queue-remote-check/image.sh build
```

Use `image.sh` for inspection and cleanup:

- `image.sh inventory`: List images, volumes, containers, and builder cache on each host
- `image.sh clean`: Remove old image tags and builder cache (keeps volumes)
- `image.sh cache-reset`: Remove unused cache volumes
- `image.sh purge`: Remove the builder, all image tags, volumes, and remote state directory

## Usage

### Running Commands (`run`)

```sh
# Run through the regular queue
heavy-queue run -- cargo test

# Run exclusively when nothing else is running (benchmarks / measurements)
heavy-queue run --exclusive -- cargo bench

# Run at most one ticket of a kind at a time alongside other jobs
heavy-queue run --kind lean -- lake build
heavy-queue run --kind apalache -- quint verify specs/model.qnt

# Run ahead of regular tickets (reason in <kind>:#<number> format is required)
heavy-queue run --priority bug:#1510 -- cargo test
```

The `--priority` reason is shown in `heavy-queue status`. `--exclusive`, `--kind`, and `--priority` cannot be combined with one another.

### Checking Queue Status (`status`)

```sh
heavy-queue status
```

Prints the concurrency limit, config and queue paths, decider PID, running and waiting tickets (PID, worktree, enqueued time, start time), and any `cargo` / `rustc` processes running outside the queue.

### Environment Variables

| Variable | Default | Purpose |
|---|---|---|
| `HEAVY_QUEUE_DIR` | `~/.cache/heavy-queue/queue` | Queue directory (legacy alias: `FRAKTOR_CHECK_PR_QUEUE_DIR`) |
| `HEAVY_QUEUE_CONFIG` | `~/.config/heavy-queue/slots` | Concurrency limit file |
| `HEAVY_QUEUE_SLOTS` | unset | Lower the concurrency limit for this run only (integer >= 1; legacy alias: `FRAKTOR_CHECK_PR_SLOTS`) |
| `HEAVY_QUEUE_DECIDER` | auto-detected | Explicit path to `heavy-queue-decider` |
| `HEAVY_QUEUE_STALL_SECONDS` | `900` (15 min) | Seconds of near-zero child CPU activity before a running ticket is marked stalled (`0` disables) |
| `HEAVY_QUEUE_STALL_CPU_SECONDS` | `0.5` | Cumulative child CPU delta (seconds) at or below which a ticket counts as inactive |
| `HEAVY_QUEUE_STALL_NOTIFY_CMD` | unset | Optional command invoked asynchronously once per stall detection (executed directly without a shell; metadata passed via `HEAVY_QUEUE_*` env vars) |

`HEAVY_QUEUE_CONFIG` is read by the decider. The LaunchAgent's resident decider reads the default `~/.config/heavy-queue/slots`.

### Remote Execution (`heavy-queue-remote-check`)

Runs a repository's check for `HEAD` inside a throwaway Docker container on a remote host, falling back to the local `heavy-queue` when remote execution is unavailable. Configure the command and image via `.heavy-queue/remote-check.toml` (`command` and `image`) at `HEAD` or via environment variables (`HQRC_COMMAND` and `HQRC_IMAGE_NAME` / `HQRC_DEFAULT_IMAGE`).

```sh
# Run from inside a worktree (configured via .heavy-queue/remote-check.toml)
heavy-queue-remote-check --all

# Specify repository path and priority reason
heavy-queue-remote-check --repo /path/to/worktree --priority bug:#1510

# Inspect the remote queue, host memory, and running containers
heavy-queue-remote-check status
```

- **Separate queue from local runs**: Waits in `~/.cache/heavy-queue-remote-check/queue` with limit `~/.config/heavy-queue-remote-check/slots` (sum of host slots in `hosts`), so remote runs never hold a local queue slot.
- **Host configuration**: List one host per line in `~/.config/heavy-queue-remote-check/hosts` as `<ssh host> <slots> <volume yes|no> [options...]`. Supported options include `cpus=`, `memory=`, `quint_memory=`, `quint_heap_mib=`, `lean_memory=`, `mode=shared|dedicated`, and `inference=<container>`.
- **Isolation and resource limits**: Only commits not in `origin/main` are sent as a `git bundle` over stdin. No host directories, keys, tokens, or Docker sockets are passed to the container. Containers run with `--cap-drop ALL`, `no-new-privileges`, and defaults `--cpus 8 --memory 6g --memory-swap 6g --pids-limit 8192`, `HQRC_JOBS=4`, timeout 3,600 s (configurable via `HQRC_MEMORY_GIB`, `HQRC_FLOOR_GIB`, `HQRC_CPUS`, `HQRC_JOBS`, `HQRC_TIMEOUT_S`).
- **Automatic local fallback**: Releases the remote ticket and queues locally via `heavy-queue run` when any of the following occurs (refused with exit 75 if `HQRC_NO_LOCAL_FALLBACK=1`, if `HQRC_LOCAL_PAUSE_FILE` is set with `active=true`, or if free disk space is below `HQRC_LOCAL_MIN_FREE_GIB`):
  - The worktree has uncommitted or untracked files.
  - `HQRC_LOCAL_ONLY=1` (legacy alias: `FRAKTOR_CHECK_PR_LOCAL=1`) is set.
  - `hosts` is empty, or every host fails SSH, lacks free memory, has all slots busy past `HQRC_BUSY_WAIT_MAX_S` (default 300 s), is missing the image, or does not have its configured inference container running (`inference=` / `HQRC_INFERENCE`).
  - SSH drops mid-run, host free memory falls below the floor (default 6 GiB) and the watcher stops the container, container setup (clone, etc.) fails, or the container is OOM-killed.
- Once the container emits a result line (`heavy-queue-remote-check: exit <N>`), that exit code is final; a failed check is never rerun locally.

See [remote-check/README.md](remote-check/README.md) for more details.

## Concurrency Limit Configuration

Write a single positive integer to `~/.config/heavy-queue/slots`. If the file is missing or invalid, the limit defaults to `3`.

The decider rereads this file on every 250 ms pass, so changes take effect immediately without restarting the decider. An external load watcher can dynamically adjust this file based on system load.

## What Not to Do

### Do Not Nest Calls (#8)

Do not call `heavy-queue-remote-check` or another `heavy-queue run` from inside `heavy-queue run`.

After waiting in its separate remote queue, `heavy-queue-remote-check` clears `HEAVY_QUEUE_HELD` when falling back locally and queues in the local queue. If it was invoked from inside `heavy-queue run`, it waits for the local slot held by its own outer ticket and deadlocks—blocking the entire queue when the limit is 1. Always invoke `heavy-queue-remote-check` directly, never wrapped in `heavy-queue run` (detecting nested calls and failing immediately is tracked in [#8](https://github.com/j5ik2o/heavy-queue/issues/8)).

Calling `heavy-queue run --exclusive` or `heavy-queue run --kind <kind>` from inside a regular `heavy-queue run` slot also fails with an error.

### Do Not Kill by Pattern

Do not use pattern-based kills such as `pkill -f`. They can hit the decider or tickets belonging to other worktrees.

In addition, sending `SIGKILL` to a ticket owner (`heavy-queue`) releases its lock so the decider drops the ticket, while leaving the child command running outside the queue. To stop a specific job, find its PID with `heavy-queue status` and send `SIGTERM` (`kill <pid>`). The owner forwards `SIGTERM` / `SIGHUP` to its child command and cleans up the ticket.

## Correctness of the Decision Logic

The decision logic (`src/decide.rs`) is isolated as a pure module with no I/O and verified by both formal proofs and randomized parity testing. See [REPORT.md](REPORT.md) for the full report.

- **Lean 4 + Aeneas proofs (`lean/`)**: `src/decide.rs` is translated via Charon and Aeneas (`-loops-to-rec`) into `lean/HeavyQueue/Decide.lean`, and properties are proved in `lean/HeavyQueue/Spec.lean`, `Refine.lean`, and `Properties.lean`:
  - Main refinement theorem `may_start_spec`: For every in-bounds index, `may_start` terminates without overflow, out-of-bounds access, or infinite loops, and returns `true` if and only if `starts` holds.
  - Concurrency limits: `within_limit`, `one_at_a_time`, `exclusive_only_at_head`, `never_passes_exclusive`, `legacy_within_position`.
  - Priority, kinds, and last-slot rule: `priority_within_share`, `no_priority_past_share`, `last_slot_kept_for_others`, `kind_at_most_one`, `kind_does_not_block_others`.
  - Ordering and aged-ticket protection: `least_key_first`, `aged_passed_only_by_priority_or_older`.
  - Progress: `some_candidate_starts`, `head_exclusive_starts`.
  - Only standard Lean axioms (`propext`, `Classical.choice`, `Quot.sound`) are used, with no `sorry` or `native_decide` (`lean/Axioms.lean`).
- **Oracle and parity checks (`oracle/`, `parity/`)**: `oracle/tiered_rule.py` and `oracle/kind_rule.py` provide an independent Python reference written from the specification, alongside the `sha256`-pinned previous Python rule (`oracle/check_pr_queue_rules.py`). `parity/parity.py` compares Rust (`decide-cases`) against the reference across randomized queues with zero mismatches.
- **Property checks and mutation testing**: `src/bin/check-properties.rs` independently checks the theorem statements on randomized queues in Rust. `scripts/mutants.py` injects single-point faults into `src/decide.rs` and verifies that every semantically changing mutant is caught by Lean, `parity.py`, and `check-properties` (results in `results/`).
- **Outside the proof**: File I/O, `flock`, `ps` parsing, decider restarts, and coexistence with older self-judging copies are verified by `cargo test`, `tests/pass_property.rs`, and `tests/test_decider.py` (real-process tests).

## Logs and Troubleshooting

### Log Locations

| Log | Path | Contents |
|---|---|---|
| Decider event log | `~/.cache/heavy-queue/queue/decider-events.log` | One line per `start`, `skip`, `take-back`, or `stalled`. Rotates to `.1` past 10 MB (located inside `HEAVY_QUEUE_DIR` if overridden) |
| Resident decider stderr | `~/Library/Logs/heavy-queue-decider.log` | Error output from the macOS LaunchAgent `heavy-queue-decider` |
| On-demand decider log | `<queue-dir>/.decider.log` | Output from a client-spawned on-demand decider |
| remote-check event log | `~/.local/state/heavy-queue-remote-check/events.log` | Remote run starts, completions, host skips, and local fallback reasons |
| remote-check output | `~/.cache/heavy-queue/remote-check-logs/<time>-<worktree>-remote-<pid>.log` | Combined stdout/stderr for each remote run (`HQRC_LOG_DIR`, legacy alias `FRAKTOR_CHECK_PR_LOG_DIR`) |

### Troubleshooting (Finding Stalled Tickets)

1. **Check the queue and decider**:
   ```sh
   heavy-queue status
   ```
   If it reports that no decider is running, inspect `launchctl print gui/$(id -u)/local.heavy-queue.decider` and `~/Library/Logs/heavy-queue-decider.log`.
2. **Inspect a running ticket that has not finished**:
   The decider periodically observes the cumulative CPU time of each running ticket's child processes. When the CPU delta stays at or below `HEAVY_QUEUE_STALL_CPU_SECONDS` (default `0.5` s) for at least `HEAVY_QUEUE_STALL_SECONDS` (default `900` s), it marks the ticket as stalled in `heavy-queue status` with the inactive duration, logs one `stalled` line to `decider-events.log`, and optionally invokes `HEAVY_QUEUE_STALL_NOTIFY_CMD` once. The decider never automatically kills tickets, and clears the stalled state once CPU activity resumes.
   Inspect the PID shown by `heavy-queue status` and send `SIGTERM` if you want to stop it:
   ```sh
   ps -o pid,ppid,stat,pcpu,etime,command -p <pid>
   ps -Ao pid,ppid,stat,pcpu,etime,command | awk -v p=<pid> '$2 == p'
   ```
3. **Trace recent decisions**:
   ```sh
   tail -n 30 ~/.cache/heavy-queue/queue/decider-events.log
   ```
   Shows which tickets were started, skipped, or taken back, along with the reason (`priority`, `waited over an hour`, `fair order`, `exclusive ticket at the head of the queue`, etc.).

## License

Dual-licensed under either of:

- MIT License ([LICENSE-MIT](LICENSE-MIT))
- Apache License, Version 2.0 ([LICENSE-APACHE](LICENSE-APACHE))

at your option.

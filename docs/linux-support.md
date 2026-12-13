# Linux support (`systemd --user`)

`heavy-queue` runs on Linux with `systemd --user` as the resident decider manager.

## Prerequisites

- Rust toolchain (`cargo`, `rustc`)
- Python 3 (standard library only)
- `systemd` user session (`systemctl --user`) for resident mode, or `--no-service` for on-demand mode

## Build and install

```bash
cargo build --release --bin heavy-queue-decider
bash scripts/install.sh
```

`scripts/install.sh` detects `Linux` via `uname -s` and installs:

- `~/.local/bin/heavy-queue-decider` (decider binary)
- `~/.local/lib/heavy-queue/heavy_queue.py` (client script)
- `~/.local/bin/heavy-queue` (symlink to `heavy_queue.py`)
- `${XDG_CONFIG_HOME:-~/.config}/systemd/user/heavy-queue-decider.service` (rendered from `systemd/heavy-queue-decider.service.in`)

It then runs:

```bash
systemctl --user enable "${XDG_CONFIG_HOME:-~/.config}/systemd/user/heavy-queue-decider.service"
systemctl --user daemon-reload
systemctl --user restart heavy-queue-decider.service
```

### Installing without `systemd`

In containers or headless environments without a `systemd --user` bus, pass `--no-service` (or `--no-systemd`):

```bash
bash scripts/install.sh --no-service
```

This writes the binaries, symlink, and unit file without invoking `systemctl`. Clients automatically spawn an on-demand decider when no resident decider holds `.decider.lock`.

### Custom directories

Override install destinations with environment variables:

- `HEAVY_QUEUE_BIN` (default `~/.local/bin`)
- `HEAVY_QUEUE_LIB` (default `~/.local/lib/heavy-queue`)
- `HEAVY_QUEUE_SYSTEMD_DIR` (default `${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user`)

## Operations

Check service status and logs:

```bash
systemctl --user status heavy-queue-decider.service
journalctl --user -u heavy-queue-decider.service -n 50 --no-pager
heavy-queue status
```

To keep the user service running after logout on a headless Linux server, enable linger once:

```bash
loginctl enable-linger "$USER"
```

## Rollback

To restore the previous decider and client pair saved by `scripts/install.sh`:

```bash
bash scripts/rollback.sh
```

Use `--no-service` (or `--no-systemd`) to skip `systemctl --user daemon-reload` and `restart`.

#!/usr/bin/env bash
# Put back the decider and client that scripts/install.sh last replaced ($lib/prev), keep
# ~/.local/bin/heavy-queue on heavy_queue.py, and reload the resident service (LaunchAgent on macOS,
# systemd --user on Linux); --no-service (or --no-launchd / --no-systemd) skips the reload.
# It never goes back to check_pr_queue.py: that copy has no --kind and would run kind tickets side by side.
# Without a kept pair it changes nothing and exits 1. The kept pair is used up, so a second run also stops.
set -euo pipefail
unset CDPATH
os="${HEAVY_QUEUE_OS:-$(uname -s)}"
lib="${HEAVY_QUEUE_LIB:-$HOME/.local/lib/heavy-queue}"
bin="${HEAVY_QUEUE_BIN:-$HOME/.local/bin}"
reload_service=true
case "$#:${1:-}" in
  0:) ;;
  1:--no-launchd|1:--no-systemd|1:--no-service) reload_service=false ;;
  *) echo "usage: scripts/rollback.sh [--no-service|--no-launchd|--no-systemd]" >&2; exit 2 ;;
esac
case "$os" in
  Darwin)
    service_dir="${HEAVY_QUEUE_AGENTS:-$HOME/Library/LaunchAgents}"
    service_file="$service_dir/local.heavy-queue.decider.plist"
    ;;
  Linux)
    default_systemd_dir="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
    service_dir="${HEAVY_QUEUE_SYSTEMD_DIR:-${HEAVY_QUEUE_AGENTS:-$default_systemd_dir}}"
    service_file="$service_dir/heavy-queue-decider.service"
    ;;
  *)
    echo "error: unsupported OS: $os (expected Darwin or Linux)" >&2
    exit 1
    ;;
esac
lib="$(cd "$lib" && pwd)"; bin="$(cd "$bin" && pwd)"
prev="$lib/prev"
if [ ! -f "$prev/heavy-queue-decider" ] || [ ! -f "$prev/heavy_queue.py" ]; then
  cat >&2 <<MSG
error: $prev holds no previous decider and client; nothing was changed.
scripts/install.sh keeps them only when it replaces an installed pair, and a rollback uses them up.
To go back, install the earlier commit:
  git checkout <earlier commit> && cargo build --release && bash scripts/install.sh
MSG
  exit 1
fi
if $reload_service && [ ! -f "$service_file" ]; then
  echo "error: $service_file is missing; nothing was changed. Run scripts/install.sh from the earlier commit instead." >&2
  exit 1
fi
cp "$prev/heavy-queue-decider" "$bin/.heavy-queue-decider.tmp" && mv -f "$bin/.heavy-queue-decider.tmp" "$bin/heavy-queue-decider"
install -m 0755 "$prev/heavy_queue.py" "$lib/.heavy_queue.py.tmp" && mv -f "$lib/.heavy_queue.py.tmp" "$lib/heavy_queue.py"
ln -sfn "$lib/heavy_queue.py" "$bin/.heavy-queue.tmp" && mv -f "$bin/.heavy-queue.tmp" "$bin/heavy-queue"
if $reload_service; then
  case "$os" in
    Darwin)
      launchctl bootout "gui/$(id -u)/local.heavy-queue.decider" 2>/dev/null || true
      launchctl bootstrap "gui/$(id -u)" "$service_file"
      ;;
    Linux)
      if [ "$service_dir" != "$default_systemd_dir" ]; then
        systemctl --user enable "$service_file"
      fi
      systemctl --user daemon-reload
      systemctl --user restart heavy-queue-decider.service
      ;;
  esac
fi
rm -rf "$prev"
echo "heavy-queue: $bin/heavy-queue -> $lib/heavy_queue.py and $bin/heavy-queue-decider are the previous version, service $service_file (reloaded: $reload_service)"

#!/usr/bin/env bash
# Put back the decider and client that scripts/install.sh last replaced ($lib/prev), keep
# ~/.local/bin/heavy-queue on heavy_queue.py, and reload the LaunchAgent; --no-launchd skips the reload.
# It never goes back to check_pr_queue.py: that copy has no --kind and would run kind tickets side by side.
# Without a kept pair it changes nothing and exits 1. The kept pair is used up, so a second run also stops.
set -euo pipefail
unset CDPATH
lib="${HEAVY_QUEUE_LIB:-$HOME/.local/lib/heavy-queue}"
bin="${HEAVY_QUEUE_BIN:-$HOME/.local/bin}"
agents="${HEAVY_QUEUE_AGENTS:-$HOME/Library/LaunchAgents}"
launchd=true
case "$#:${1:-}" in
  0:) ;;
  1:--no-launchd) launchd=false ;;
  *) echo "usage: scripts/rollback.sh [--no-launchd]" >&2; exit 2 ;;
esac
lib="$(cd "$lib" && pwd)"; bin="$(cd "$bin" && pwd)"
prev="$lib/prev"
plist="$agents/local.heavy-queue.decider.plist"
if [ ! -f "$prev/heavy-queue-decider" ] || [ ! -f "$prev/heavy_queue.py" ]; then
  cat >&2 <<MSG
error: $prev holds no previous decider and client; nothing was changed.
scripts/install.sh keeps them only when it replaces an installed pair, and a rollback uses them up.
To go back, install the earlier commit:
  git checkout <earlier commit> && cargo build --release && bash scripts/install.sh
MSG
  exit 1
fi
if $launchd && [ ! -f "$plist" ]; then
  echo "error: $plist is missing; nothing was changed. Run scripts/install.sh from the earlier commit instead." >&2
  exit 1
fi
cp "$prev/heavy-queue-decider" "$bin/.heavy-queue-decider.tmp" && mv -f "$bin/.heavy-queue-decider.tmp" "$bin/heavy-queue-decider"
install -m 0755 "$prev/heavy_queue.py" "$lib/.heavy_queue.py.tmp" && mv -f "$lib/.heavy_queue.py.tmp" "$lib/heavy_queue.py"
ln -sfn "$lib/heavy_queue.py" "$bin/.heavy-queue.tmp" && mv -f "$bin/.heavy-queue.tmp" "$bin/heavy-queue"
if $launchd; then
  launchctl bootout "gui/$(id -u)/local.heavy-queue.decider" 2>/dev/null || true
  launchctl bootstrap "gui/$(id -u)" "$plist"
fi
rm -rf "$prev"
echo "heavy-queue: $bin/heavy-queue -> $lib/heavy_queue.py and $bin/heavy-queue-decider are the previous version, agent $plist (reloaded: $launchd)"

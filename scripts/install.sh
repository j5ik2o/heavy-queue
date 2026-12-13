#!/usr/bin/env bash
# Install the decider and the client: ~/.local/bin/heavy-queue-decider, ~/.local/lib/heavy-queue/heavy_queue.py,
# ~/.local/bin/heavy-queue -> that client, and the LaunchAgent that keeps one decider running.
# HEAVY_QUEUE_LIB, HEAVY_QUEUE_BIN and HEAVY_QUEUE_AGENTS change the directories; --no-launchd only writes the plist.
# The decider and client this replaces stay as a pair in $lib/prev for scripts/rollback.sh.
set -euo pipefail
unset CDPATH
root="$(cd "$(dirname "$0")/.." && pwd)"
lib="${HEAVY_QUEUE_LIB:-$HOME/.local/lib/heavy-queue}"
bin="${HEAVY_QUEUE_BIN:-$HOME/.local/bin}"
agents="${HEAVY_QUEUE_AGENTS:-$HOME/Library/LaunchAgents}"
launchd=true
[ "${1:-}" = "--no-launchd" ] && launchd=false
mkdir -p "$lib" "$bin" "$agents"
lib="$(cd "$lib" && pwd)"; bin="$(cd "$bin" && pwd)"
decider="$root/target/release/heavy-queue-decider"
[ -x "$decider" ] || { echo "error: build first: cargo build --release" >&2; exit 1; }
prev="$lib/prev"
# Reinstalling the same build keeps the pair before it. The pair is moved in by one rename, so it is never half old.
if [ -f "$bin/heavy-queue-decider" ] && [ -f "$lib/heavy_queue.py" ] &&
   ! { cmp -s "$decider" "$bin/heavy-queue-decider" && cmp -s "$root/client/heavy_queue.py" "$lib/heavy_queue.py"; }; then
  rm -rf "$lib/.prev.tmp" && mkdir "$lib/.prev.tmp"
  cp -p "$bin/heavy-queue-decider" "$lib/heavy_queue.py" "$lib/.prev.tmp/"
  rm -rf "$prev" && mv "$lib/.prev.tmp" "$prev"
fi
# Each file is replaced by a rename, so a run that starts meanwhile reads whole files.
cp "$decider" "$bin/.heavy-queue-decider.tmp" && mv -f "$bin/.heavy-queue-decider.tmp" "$bin/heavy-queue-decider"
install -m 0755 "$root/client/heavy_queue.py" "$lib/.heavy_queue.py.tmp" && mv -f "$lib/.heavy_queue.py.tmp" "$lib/heavy_queue.py"
plist="$agents/local.heavy-queue.decider.plist"
sed -e "s|@BIN@|$bin|g" -e "s|@HOME@|$HOME|g" "$root/launchd/local.heavy-queue.decider.plist.in" > "$plist.tmp"
if command -v plutil >/dev/null 2>&1; then
  plutil -lint "$plist.tmp" >/dev/null
fi
mv -f "$plist.tmp" "$plist"
# The resident decider starts before any run waits for it; an on-demand one gives way to it.
if $launchd; then
  launchctl bootout "gui/$(id -u)/local.heavy-queue.decider" 2>/dev/null || true
  launchctl bootstrap "gui/$(id -u)" "$plist"
fi
ln -sfn "$lib/heavy_queue.py" "$bin/.heavy-queue.tmp" && mv -f "$bin/.heavy-queue.tmp" "$bin/heavy-queue"
echo "heavy-queue: $bin/heavy-queue -> $lib/heavy_queue.py, decider $bin/heavy-queue-decider, agent $plist (loaded: $launchd)"

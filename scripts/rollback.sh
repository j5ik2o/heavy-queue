#!/usr/bin/env bash
# Point heavy-queue back at the Python copy that judges itself, and stop the LaunchAgent.
# The decider binary stays: runs that already wait for it start an on-demand decider, which ends
# 10 minutes after the queue has no ticket. Remove the binary once `heavy-queue status` lists
# no ticket of the decider's clients.
set -euo pipefail
unset CDPATH
lib="${HEAVY_QUEUE_LIB:-$HOME/.local/lib/heavy-queue}"
bin="${HEAVY_QUEUE_BIN:-$HOME/.local/bin}"
agents="${HEAVY_QUEUE_AGENTS:-$HOME/Library/LaunchAgents}"
[ -f "$lib/check_pr_queue.py" ] || { echo "error: $lib/check_pr_queue.py is missing" >&2; exit 1; }
ln -sfn "$lib/check_pr_queue.py" "$bin/.heavy-queue.tmp" && mv -f "$bin/.heavy-queue.tmp" "$bin/heavy-queue"
if [ "${1:-}" != "--no-launchd" ]; then
  launchctl bootout "gui/$(id -u)/local.heavy-queue.decider" 2>/dev/null || true
fi
rm -f "$agents/local.heavy-queue.decider.plist"
echo "heavy-queue: $bin/heavy-queue -> $lib/check_pr_queue.py; the LaunchAgent is gone; $bin/heavy-queue-decider stays"

#!/usr/bin/env bash
# After the cutover: check the installed decider on the machine's queue, read-only except one
# `heavy-queue run -- true` from this repository (a ticket of another repository than fraktor-rs).
set -uo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
queue="${HEAVY_QUEUE_DIR:-$HOME/.cache/fraktor-rs/check-pr-queue}"
os="${HEAVY_QUEUE_OS:-$(uname -s)}"
label=local.heavy-queue.decider
unit=heavy-queue-decider.service
failed=0
check() { if eval "$2"; then echo "ok: $1"; else echo "FAILED: $1"; failed=1; fi; }
sha256_file() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | cut -c1-16
  else
    shasum -a 256 "$1" | cut -c1-16
  fi
}
check "heavy-queue links to the new client" '[ "$(readlink ~/.local/bin/heavy-queue)" = "$HOME/.local/lib/heavy-queue/heavy_queue.py" ]'
if [ "$os" = "Linux" ]; then
  agent_pid=$(systemctl --user show -p MainPID --value "$unit" 2>/dev/null || true)
  [ "${agent_pid:-0}" = "0" ] && agent_pid=""
  check "the systemd user service runs (pid ${agent_pid:-none})" '[ -n "$agent_pid" ] && systemctl --user is-active --quiet "$unit"'
else
  agent_pid=$(launchctl print "gui/$(id -u)/$label" 2>/dev/null | awk '/^\tpid = /{print $3}')
  check "the LaunchAgent runs (pid ${agent_pid:-none})" '[ -n "$agent_pid" ] && launchctl print "gui/$(id -u)/$label" | grep -q "state = running"'
fi
check "the agent's decider holds the queue (status names pid $agent_pid)" 'heavy-queue status | sed -n 2p | grep -q "判定役: pid $agent_pid"'
echo "info: installed decider sha256 $(sha256_file ~/.local/bin/heavy-queue-decider 2>/dev/null)"
before=$(wc -l < "$queue/decider-events.log" 2>/dev/null || echo 0)
t0=$(date +%s)
check "a run from another repository than fraktor-rs gets a slot and ends 0" '(cd "$root" && timeout 1800 heavy-queue run -- true)'
echo "info: that run waited $(( $(date +%s) - t0 )) s"
check "the run's start is in decider-events.log" '[ "$(wc -l < "$queue/decider-events.log" 2>/dev/null || echo 0)" -gt "$before" ] && tail -n +$((before + 1)) "$queue/decider-events.log" | grep -q " start .* $root "'
echo "--- decider-events.log (last 10)"; tail -10 "$queue/decider-events.log" 2>/dev/null
echo "--- status"; heavy-queue status
echo "--- agent log"
if [ "$os" = "Linux" ]; then
  journalctl --user -u "$unit" -n 5 --no-pager 2>/dev/null
else
  tail -5 "$HOME/Library/Logs/heavy-queue-decider.log" 2>/dev/null
fi
exit $failed

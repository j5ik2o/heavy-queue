#!/usr/bin/env bash
# Step 4 of the cutover on a queue of its own: load the LaunchAgent under another label with
# HEAVY_QUEUE_DIR and HEAVY_QUEUE_CONFIG in target/launchd-trial, check it, then unload it.
# The machine's queue (~/.cache/fraktor-rs/check-pr-queue) and its agent are never touched.
set -uo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
trial="$root/target/launchd-trial"
label=local.heavy-queue.decider.trial
domain="gui/$(id -u)"
launchctl bootout "$domain/$label" 2>/dev/null
rm -rf "$trial" && mkdir -p "$trial/queue" "$trial/bin"
cp "$root/target/release/heavy-queue-decider" "$trial/bin/"
echo 1 > "$trial/slots"
export HEAVY_QUEUE_DIR="$trial/queue" HEAVY_QUEUE_CONFIG="$trial/slots" HEAVY_QUEUE_DECIDER="$trial/bin/heavy-queue-decider"
unset HEAVY_QUEUE_SLOTS FRAKTOR_CHECK_PR_SLOTS FRAKTOR_CHECK_PR_QUEUE_DIR HEAVY_QUEUE_HELD
sed -e "s|@BIN@|$trial/bin|g" -e "s|@HOME@|$HOME|g" -e "s|local.heavy-queue.decider<|$label<|" \
    -e "s|$HOME/Library/Logs/heavy-queue-decider.log|$trial/decider.log|" \
    -e "s|  <key>RunAtLoad</key>|  <key>EnvironmentVariables</key>\n  <dict>\n    <key>HEAVY_QUEUE_DIR</key>\n    <string>$trial/queue</string>\n    <key>HEAVY_QUEUE_CONFIG</key>\n    <string>$trial/slots</string>\n  </dict>\n  <key>RunAtLoad</key>|" \
    "$root/launchd/local.heavy-queue.decider.plist.in" > "$trial/$label.plist"
plutil -lint "$trial/$label.plist" || exit 1
failed=0
check() { if eval "$2"; then echo "ok: $1"; else echo "FAILED: $1"; failed=1; fi; }
lock_pid() { cat "$trial/queue/.decider.lock" 2>/dev/null | tr -d '[:space:]'; }
agent_pid() { launchctl print "$domain/$label" 2>/dev/null | awk '/^\tpid = /{print $3}'; }
wait_for() { for _ in $(seq 1 ${2:-100}); do eval "$1" && return 0; sleep 0.2; done; return 1; }

# A run holds the only slot and a second one waits, under a decider the first run started.
python3 "$root/client/heavy_queue.py" run -- sleep 25 & holder=$!
wait_for '[ -n "$(lock_pid)" ]'
on_demand=$(lock_pid)
python3 "$root/client/heavy_queue.py" run -- true & waiter=$!
sleep 1
check "a run started an on-demand decider (pid $on_demand)" '[ -n "$on_demand" ]'

launchctl bootstrap "$domain" "$trial/$label.plist"
check "launchd runs the agent" 'wait_for "[ -n \"\$(agent_pid)\" ]"'
first=$(agent_pid)
check "the agent's decider took over from the on-demand one (lock pid = launchd pid $first)" 'wait_for "[ \"\$(lock_pid)\" = \"$first\" ]"'
check "launchctl print says running" 'launchctl print "$domain/$label" | grep -q "state = running"'
check "status names the agent's pid" '"$trial/bin/heavy-queue-decider" status | sed -n 2p | grep -q "判定役: pid $first"'
check "the waiting run still waits while the slot is held" 'kill -0 $waiter 2>/dev/null'

kill "$first"
check "launchd starts the decider again after it is killed" 'wait_for "p=\$(agent_pid); [ -n \"\$p\" ] && [ \"\$p\" != \"$first\" ]" 150'
second=$(agent_pid)
check "the restarted decider holds the lock (pid $second)" 'wait_for "[ \"\$(lock_pid)\" = \"$second\" ]"'
kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
check "the waiting run got the freed slot and ended 0" 'wait "$waiter"'
check "a new run starts at once and ends 0" 'timeout 10 python3 "$root/client/heavy_queue.py" run -- true'
"$trial/bin/heavy-queue-decider" status > "$trial/status.txt"
check "the queue is empty afterwards" 'grep -q "実行中も順番待ちもありません" "$trial/status.txt"'
check "the agent's log has no error" '! grep -qi "error\|panic" "$trial/decider.log" 2>/dev/null'

launchctl bootout "$domain/$label"
check "the agent is unloaded" '! launchctl print "$domain/$label" >/dev/null 2>&1'
check "no trial decider is left" 'wait_for "! pgrep -f \"$trial/bin/heavy-queue-decider\" >/dev/null"'
check "the machine's queue has no agent of ours" '! launchctl print "$domain/local.heavy-queue.decider" >/dev/null 2>&1'
exit $failed

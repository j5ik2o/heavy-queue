#!/usr/bin/env bash
# Wait for the cutover's conditions: target repo main runs `heavy-queue run` from check_pr.sh, and
# the queue holds at most 5 tickets. Also ends when main changes how it queues, to look again.
set -u
repo="${TARGET_REPO:?set TARGET_REPO to a target repository checkout}"
queue="${HEAVY_QUEUE_DIR:-$HOME/.cache/heavy-queue/queue}"
files="scripts/check_pr.sh scripts/check_pr_queue.py"
git -C "$repo" fetch -q origin main
# What main runs to queue: the queue call in check_pr.sh, and check_pr_queue.py.
queue_call() { git -C "$repo" show origin/main:scripts/check_pr.sh 2>/dev/null | grep -n "check_pr_queue\|heavy-queue run"; git -C "$repo" rev-parse origin/main:scripts/check_pr_queue.py 2>/dev/null; }
start=$(queue_call)
while :; do
  git -C "$repo" fetch -q origin main 2>/dev/null
  now=$(queue_call)
  script=$(git -C "$repo" show origin/main:scripts/check_pr.sh 2>/dev/null)
  tickets=$(ls "$queue"/*.ticket 2>/dev/null | wc -l | tr -d ' ')
  if grep -q "heavy-queue run" <<<"$script" && ! grep -q "check_pr_queue.py run" <<<"$script" && [ "$tickets" -le 5 ]; then
    echo "ready: main $(git -C "$repo" rev-parse --short origin/main) calls heavy-queue run; tickets $tickets"; exit 0
  fi
  if [ "$now" != "$start" ]; then
    echo "changed: main $(git -C "$repo" rev-parse --short origin/main) changed the queue scripts; tickets $tickets"; exit 0
  fi
  sleep 120
done

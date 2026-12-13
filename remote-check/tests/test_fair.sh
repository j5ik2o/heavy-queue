#!/bin/bash
# The shared remote list with the real heavy-queue client and decider (only ssh is fake):
# a repository listed in repos never has more than its limit running, and the decider
# starts the repository with fewer running first, ahead of an older ticket.
# Usage: bash remote-check/tests/test_fair.sh   (needs heavy-queue and heavy-queue-decider on PATH)
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
repo_root="$(cd "$here/.." && pwd -P)"
if command -v heavy-queue >/dev/null 2>&1; then
  real="$(command -v heavy-queue)"
  real_exec="\"$real\""
elif [ -f "$repo_root/client/heavy_queue.py" ]; then
  real="$repo_root/client/heavy_queue.py"
  real_exec="python3 \"$real\""
else
  echo "heavy-queue is not found" >&2; exit 2
fi
decider="${HEAVY_QUEUE_DECIDER:-}"
if [ -z "$decider" ]; then
  if [ -x "$repo_root/target/debug/heavy-queue-decider" ]; then
    decider="$repo_root/target/debug/heavy-queue-decider"
  elif [ -x "$(dirname "$(readlink -f "$real")")/heavy-queue-decider" ]; then
    decider="$(dirname "$(readlink -f "$real")")/heavy-queue-decider"
  else
    decider="$(command -v heavy-queue-decider 2>/dev/null || true)"
  fi
fi
[ -x "$decider" ] || { echo "heavy-queue-decider is not found" >&2; exit 2; }
tmp="$(mktemp -d)"
cleanup() { # the on-demand deciders of the test's lists hold their .decider.lock and write their PID in it
  for lock in "$tmp"/queue/.decider.lock "$tmp"/repo-*/.decider.lock; do
    [ -f "$lock" ] || continue
    pid="$(python3 -c '
import fcntl, sys
with open(sys.argv[1], "r") as f:
    try:
        fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        print(f.read().strip())
' "$lock" 2>/dev/null || true)"
    case "$pid" in
      ''|*[!0-9]*) ;;
      *) kill "$pid" 2>/dev/null || true ;;
    esac
  done
  rm -rf "$tmp"
}
trap cleanup EXIT
fails=0

mkdir -p "$tmp/bin" "$tmp/config"
cat > "$tmp/bin/heavy-queue" <<EOF
#!/bin/bash
# Only the remote lists are real here; the local queue must not be reached.
[ -n "\${HEAVY_QUEUE_DIR:-}" ] || { echo "local fallback" >> "\$FAKE_LOG"; exit 99; }
HEAVY_QUEUE_DECIDER="$decider" exec $real_exec "\$@"
EOF
cat > "$tmp/bin/ssh" <<'EOF'
#!/bin/bash
cmd="${*: -1}"
if [[ "$cmd" == awk* ]]; then echo 20; exit 0; fi
cat > /dev/null
cmd="${cmd% }"; id="${cmd##* }"
echo "start $id" >> "$FAKE_LOG"
v="FAKE_SLEEP_$id"; sleep "${!v:-1}"
echo "end $id" >> "$FAKE_LOG"
echo "heavy-queue-remote-check: exit 0"
EOF
chmod +x "$tmp/bin/heavy-queue" "$tmp/bin/ssh"
printf 'host2 1 yes\nhost1 1 no\n' > "$tmp/config/hosts"

for name in alpha beta; do
  r="$tmp/$name"
  git init -q -b main "$r"
  git -C "$r" -c user.name=t -c user.email=t@t commit -q --allow-empty -m base
  git -C "$r" remote add origin "git@github.com:example/$name.git"
  git -C "$r" update-ref refs/remotes/origin/main HEAD
  git -C "$r" -c user.name=t -c user.email=t@t commit -q --allow-empty -m change
done

check() { # repo id
  (cd "$tmp/$1" && PATH="$tmp/bin:$PATH" HQRC_CONFIG_DIR="$tmp/config" HQRC_STATE_DIR="$tmp/state" \
    HQRC_QUEUE_DIR="$tmp/queue" HQRC_LOG_DIR="$tmp/logs" HQRC_LOCAL_ONLY='' HQRC_DEFAULT_IMAGE=rust \
    "$here/heavy-queue-remote-check" "$2" >/dev/null 2>&1)
}
before() { # a b: the line "a" comes before the line "b" in the log
  local la lb
  la=$(grep -nx "$1" "$FAKE_LOG" | cut -d: -f1); lb=$(grep -nx "$2" "$FAKE_LOG" | cut -d: -f1)
  [ -n "$la" ] && [ -n "$lb" ] && [ "$la" -lt "$lb" ]
}
most_at_once() { # most runs between start and end at any time, of ids matching $1
  awk -v p="$1" '$2 ~ p { n += ($1 == "start") ? 1 : -1; if (n > m) m = n } END { print m + 0 }' "$FAKE_LOG"
}
expect() { # name condition...
  local name=$1; shift
  if "$@"; then echo "ok   $name"; else echo "FAIL $name"; sed 's/^/     /' "$FAKE_LOG"; fails=$((fails + 1)); fi
}

# beta is limited to 1. B1 and B2 (alpha) take both slots; B3 queues before F1.
export FAKE_LOG="$tmp/fair.log"; : > "$FAKE_LOG"
printf 'example/beta 1\n' > "$tmp/config/repos"
export FAKE_SLEEP_B1=4 FAKE_SLEEP_B2=9 FAKE_SLEEP_B3=1 FAKE_SLEEP_F1=3 FAKE_SLEEP_F2=1
check alpha B1 & check alpha B2 &
sleep 1.5; check alpha B3 &
sleep 1; check beta F1 &
sleep 0.5; check beta F2 &
wait
expect "every run finished remotely" [ "$(grep -c '^end ' "$FAKE_LOG")" = 5 ]
expect "the local queue was never used" [ "$(grep -c 'local fallback' "$FAKE_LOG")" = 0 ]
expect "at most 2 at once (the hosts' slots)" [ "$(most_at_once .)" -le 2 ]
expect "at most 1 beta at once (its limit)" [ "$(most_at_once '^F')" = 1 ]
expect "beta, with none running, starts before the older alpha ticket" before "start F1" "start B3"
expect "F2 waits for F1 to end" before "end F1" "start F2"

# Control: without the limit, the two beta runs overlap.
export FAKE_LOG="$tmp/control.log"; : > "$FAKE_LOG"
rm "$tmp/config/repos"
export FAKE_SLEEP_F1=3 FAKE_SLEEP_F2=3
check beta F1 & sleep 0.5; check beta F2 &
wait
expect "control: without repos, 2 beta runs at once" [ "$(most_at_once '^F')" = 2 ]

# Control: the same timing with the late run from alpha; queue order wins and B3 goes first.
export FAKE_LOG="$tmp/order.log"; : > "$FAKE_LOG"
export FAKE_SLEEP_B1=4 FAKE_SLEEP_B2=9 FAKE_SLEEP_B3=1 FAKE_SLEEP_B4=1
check alpha B1 & check alpha B2 &
sleep 1.5; check alpha B3 &
sleep 1; check alpha B4 &
wait
expect "control: within one repository the older ticket starts first" before "start B3" "start B4"

[ $fails = 0 ] && echo "all passed" || { echo "$fails failed"; exit 1; }

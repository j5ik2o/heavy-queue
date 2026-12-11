#!/bin/bash
# Tests of rc=75 (all slots busy) wait-and-retry, HQRC_NO_LOCAL_FALLBACK,
# FRAKTOR_LOCAL_RUST_PAUSE_FILE guard, and HQRC_LOCAL_MIN_FREE_GIB disk guard.
# Usage: bash remote-check/tests/test_fallback_guards.sh
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
fails=0

mkdir -p "$tmp/bin" "$tmp/config" "$tmp/state" "$tmp/logs"
cat > "$tmp/bin/heavy-queue" <<'EOF'
#!/bin/bash
[ "$1" = run ] || exit 2; shift
[ "$1" = --priority ] && shift 2
[ "$1" = -- ] && shift
echo "queue ${HEAVY_QUEUE_DIR:-mac}" >> "$FAKE_LOG"
# FAKE_BREAK_DISPATCH=1: the dispatch step cannot write its reason back (disk full, file gone).
[ "${FAKE_BREAK_DISPATCH:-}" = 1 ] && [ -n "${HQRC_DISPATCH:-}" ] && export HQRC_DISPATCH="$FAKE_COUNT_DIR/gone/result"
exec "$@"
EOF

cat > "$tmp/bin/df" <<'EOF'
#!/bin/bash
# Fake df -Pk: FAKE_DF_GIB controls Available KiB ("fail" exits 1).
if [ "${FAKE_DF_GIB:-300}" = fail ]; then
  exit 1
fi
kib=$(( ${FAKE_DF_GIB:-300} * 1048576 ))
printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\n'
printf '/dev/disk3s1 2097152000 0 %s 50%% /System/Volumes/Data\n' "$kib"
EOF

cat > "$tmp/bin/ssh" <<'EOF'
#!/bin/bash
host=""; for a in "$@"; do case "$a" in -o|-n) ;; *) [ -z "$host" ] && [ "${prev:-}" != -o ] && host=$a ;; esac; prev=$a; done
cmd="${*: -1}"
if [[ "$cmd" == awk* ]]; then
  v="FAKE_MEM_$host"; [ "${!v:-}" = cut ] && exit 255; echo "${!v:-20}"; exit 0
fi
cat > /dev/null
count_file="$FAKE_COUNT_DIR/$host.count"
n=0
[ -f "$count_file" ] && n="$(cat "$count_file")"
n=$((n + 1))
printf '%s\n' "$n" > "$count_file"
echo "ran $host #$n" >> "$FAKE_LOG"
v="FAKE_MODE_$host"
case "${!v:-ok}" in
  ok) echo "heavy-queue-remote-check: exit 0"; exit 0 ;;
  busy) exit 75 ;;
  busy_then_ok)
    if [ "$n" -le 1 ]; then exit 75; fi
    echo "heavy-queue-remote-check: exit 0"; exit 0 ;;
  no_image) exit 77 ;;
  cut) exit 255 ;;
esac
EOF
chmod +x "$tmp/bin/heavy-queue" "$tmp/bin/df" "$tmp/bin/ssh"

repo="$tmp/repo"
git init -q -b main "$repo"
mkdir -p "$repo/scripts"
printf '#!/bin/bash\necho "local check_pr LOCAL=$FRAKTOR_CHECK_PR_LOCAL args=$*"\nexit 0\n' > "$repo/scripts/check_pr.sh"
git -C "$repo" add -A && git -C "$repo" -c user.name=t -c user.email=t@t commit -qm base
git -C "$repo" remote add origin git@github.com:example/repo.git
git -C "$repo" update-ref refs/remotes/origin/main HEAD
echo change > "$repo/a" && git -C "$repo" add a && git -C "$repo" -c user.name=t -c user.email=t@t commit -qm change
printf 'spark2 1 yes\nspark1 1 no\n' > "$tmp/config/hosts"

pause_active="$tmp/pause-active.json"
printf '{"active": true, "reason": "disk emergency item 1799"}\n' > "$pause_active"
pause_inactive="$tmp/pause-inactive.json"
printf '{"active": false, "reason": "resumed"}\n' > "$pause_inactive"
pause_bad="$tmp/pause-bad.json"
printf '{not valid json\n' > "$pause_bad"

run_case() { # name expected_rc expected_patterns...
  local name=$1 want=$2; shift 2
  local cdir="$tmp/counts-$RANDOM"
  mkdir -p "$cdir"
  : > "$tmp/fake.log"
  local out rc all ok=1
  out="$(cd "$repo" && PATH="$tmp/bin:$PATH" FAKE_LOG="$tmp/fake.log" FAKE_COUNT_DIR="$cdir" \
    HQRC_CONFIG_DIR="$tmp/config" HQRC_STATE_DIR="$tmp/state" HQRC_QUEUE_DIR="$tmp/queue" \
    FRAKTOR_CHECK_PR_LOCAL="${CASE_LOCAL:-}" FRAKTOR_CHECK_PR_LOG_DIR="$tmp/logs" \
    "$here/heavy-queue-remote-check" --all 2>&1)"
  rc=$?
  all="$out
$(cat "$tmp/fake.log")"
  [ "$rc" = "$want" ] || ok=0
  for s in "$@"; do
    if [[ "$s" == !* ]]; then
      [[ "$all" != *"${s#!}"* ]] || ok=0
    else
      [[ "$all" == *"$s"* ]] || ok=0
    fi
  done
  if [ "$ok" = 1 ]; then
    echo "ok   $name"
  else
    echo "FAIL $name (rc=$rc want $want)"
    printf '%s\n' "$all" | sed 's/^/     /'
    fails=$((fails + 1))
  fi
  rm -rf "$cdir"
}

export FAKE_MEM_spark2=20 FAKE_MEM_spark1=16

# 1. rc=75 wait-and-retry succeeds when Spark frees up (never falls back to Mac).
FAKE_MODE_spark2=busy_then_ok FAKE_MODE_spark1=busy \
  HQRC_BUSY_WAIT_MAX_S=5 HQRC_BUSY_BACKOFF_MIN_S=1 HQRC_BUSY_BACKOFF_MAX_S=2 HQRC_BUSY_JITTER_S=0 \
  FRAKTOR_LOCAL_RUST_PAUSE_FILE="$pause_inactive" FAKE_DF_GIB=300 \
  run_case "rc=75 waits and retries until Spark frees up without Mac fallback" 0 \
    "ran spark2 #1" "ran spark1 #1" "busy-wait" "ran spark2 #2" "done repo=" "!local check_pr" "!queue mac"

# 2. rc=75 exhausts HQRC_BUSY_WAIT_MAX_S and falls back to Mac when guards allow.
FAKE_MODE_spark2=busy FAKE_MODE_spark1=busy \
  HQRC_BUSY_WAIT_MAX_S=2 HQRC_BUSY_BACKOFF_MIN_S=1 HQRC_BUSY_BACKOFF_MAX_S=1 HQRC_BUSY_JITTER_S=0 \
  FRAKTOR_LOCAL_RUST_PAUSE_FILE="$pause_inactive" FAKE_DF_GIB=300 \
  run_case "rc=75 falls back to Mac only after HQRC_BUSY_WAIT_MAX_S expires" 0 \
    "busy-wait" "ran spark2 #2" "every host busy after" "local check_pr LOCAL=1" "queue mac"

# 3. Negative control: mixed rc=77 (missing image) + rc=75 does NOT busy-wait.
FAKE_MODE_spark2=no_image FAKE_MODE_spark1=busy \
  HQRC_BUSY_WAIT_MAX_S=5 HQRC_BUSY_BACKOFF_MIN_S=1 HQRC_BUSY_JITTER_S=0 \
  FRAKTOR_LOCAL_RUST_PAUSE_FILE="$pause_inactive" FAKE_DF_GIB=300 \
  run_case "negative control: mixed rc=77 + rc=75 skips busy-wait and falls back" 0 \
    "!busy-wait" "every host refused" "local check_pr LOCAL=1"

# 4. Negative control: ssh failure + rc=75 does NOT busy-wait.
FAKE_MEM_spark2=cut FAKE_MODE_spark1=busy \
  HQRC_BUSY_WAIT_MAX_S=5 HQRC_BUSY_BACKOFF_MIN_S=1 HQRC_BUSY_JITTER_S=0 \
  FRAKTOR_LOCAL_RUST_PAUSE_FILE="$pause_inactive" FAKE_DF_GIB=300 \
  run_case "negative control: ssh failure + rc=75 skips busy-wait and falls back" 0 \
    "!busy-wait" "spark2:ssh" "local check_pr LOCAL=1"

# 5. HQRC_NO_LOCAL_FALLBACK=1 refuses Mac fallback after busy timeout.
FAKE_MODE_spark2=busy FAKE_MODE_spark1=busy \
  HQRC_BUSY_WAIT_MAX_S=1 HQRC_BUSY_BACKOFF_MIN_S=1 HQRC_BUSY_JITTER_S=0 \
  HQRC_NO_LOCAL_FALLBACK=1 FRAKTOR_LOCAL_RUST_PAUSE_FILE="$pause_inactive" FAKE_DF_GIB=300 \
  run_case "HQRC_NO_LOCAL_FALLBACK=1 refuses Mac fallback with rc=75" 75 \
    "refused-local" "HQRC_NO_LOCAL_FALLBACK=1" "!local check_pr" "!queue mac"

# 6. Pause file active=true refuses Mac local fallback.
FAKE_MODE_spark2=busy FAKE_MODE_spark1=busy \
  HQRC_BUSY_WAIT_MAX_S=0 FRAKTOR_LOCAL_RUST_PAUSE_FILE="$pause_active" FAKE_DF_GIB=300 \
  run_case "pause file active=true refuses Mac fallback with rc=75" 75 \
    "refused-local" "active=true" "disk emergency item 1799" "!local check_pr" "!queue mac"

# 7. Negative control: pause file active=false allows Mac local fallback.
FAKE_MODE_spark2=busy FAKE_MODE_spark1=busy \
  HQRC_BUSY_WAIT_MAX_S=0 FRAKTOR_LOCAL_RUST_PAUSE_FILE="$pause_inactive" FAKE_DF_GIB=300 \
  run_case "negative control: pause file active=false allows Mac fallback" 0 \
    "local check_pr LOCAL=1" "queue mac" "!refused-local"

# 8. Negative control: missing pause file allows Mac local fallback.
FAKE_MODE_spark2=busy FAKE_MODE_spark1=busy \
  HQRC_BUSY_WAIT_MAX_S=0 FRAKTOR_LOCAL_RUST_PAUSE_FILE="$tmp/nonexistent-pause.json" FAKE_DF_GIB=300 \
  run_case "negative control: missing pause file allows Mac fallback" 0 \
    "local check_pr LOCAL=1" "queue mac" "!refused-local"

# 9. Malformed pause file fails closed (refuses Mac local fallback).
FAKE_MODE_spark2=busy FAKE_MODE_spark1=busy \
  HQRC_BUSY_WAIT_MAX_S=0 FRAKTOR_LOCAL_RUST_PAUSE_FILE="$pause_bad" FAKE_DF_GIB=300 \
  run_case "malformed pause file fails closed and refuses Mac fallback" 75 \
    "refused-local" "invalid JSON" "!local check_pr" "!queue mac"

# 10. Disk free space below default 150 GiB refuses Mac local fallback.
FAKE_MODE_spark2=busy FAKE_MODE_spark1=busy \
  HQRC_BUSY_WAIT_MAX_S=0 FRAKTOR_LOCAL_RUST_PAUSE_FILE="$pause_inactive" FAKE_DF_GIB=149 \
  run_case "free disk 149GiB < default 150GiB refuses Mac fallback with rc=75" 75 \
    "refused-local" "free disk 149GiB < 150GiB" "!local check_pr" "!queue mac"

# 11. Negative control: disk free space at exact default 150 GiB allows Mac local fallback.
FAKE_MODE_spark2=busy FAKE_MODE_spark1=busy \
  HQRC_BUSY_WAIT_MAX_S=0 FRAKTOR_LOCAL_RUST_PAUSE_FILE="$pause_inactive" FAKE_DF_GIB=150 \
  run_case "negative control: free disk 150GiB == default 150GiB allows Mac fallback" 0 \
    "local check_pr LOCAL=1" "queue mac" "!refused-local"

# 12. Disk check failure fails closed.
FAKE_MODE_spark2=busy FAKE_MODE_spark1=busy \
  HQRC_BUSY_WAIT_MAX_S=0 FRAKTOR_LOCAL_RUST_PAUSE_FILE="$pause_inactive" FAKE_DF_GIB=fail \
  run_case "df failure fails closed and refuses Mac fallback" 75 \
    "refused-local" "could not determine free disk space" "!local check_pr" "!queue mac"

# 13. Normal Spark success path is NOT blocked by pause file, low Mac disk, or HQRC_NO_LOCAL_FALLBACK.
FAKE_MODE_spark2=ok FAKE_MODE_spark1=ok \
  HQRC_NO_LOCAL_FALLBACK=1 FRAKTOR_LOCAL_RUST_PAUSE_FILE="$pause_active" FAKE_DF_GIB=10 \
  run_case "normal Spark success is unaffected by pause file, low Mac disk, or HQRC_NO_LOCAL_FALLBACK" 0 \
    "ran spark2 #1" "done repo=" "!refused-local" "!local check_pr"

# 14. Spark retry success path is NOT blocked even when Mac pause + low disk + no-local-fallback are all set.
FAKE_MODE_spark2=busy_then_ok FAKE_MODE_spark1=busy \
  HQRC_BUSY_WAIT_MAX_S=5 HQRC_BUSY_BACKOFF_MIN_S=1 HQRC_BUSY_JITTER_S=0 \
  HQRC_NO_LOCAL_FALLBACK=1 FRAKTOR_LOCAL_RUST_PAUSE_FILE="$pause_active" FAKE_DF_GIB=10 \
  run_case "rc=75 retry succeeds on Spark even while Mac fallback is fully guarded" 0 \
    "busy-wait" "ran spark2 #2" "done repo=" "!refused-local" "!local check_pr"

# 15. Invalid numeric guard settings fail fast with rc=2.
HQRC_LOCAL_MIN_FREE_GIB=nope \
  run_case "invalid HQRC_LOCAL_MIN_FREE_GIB is refused with rc=2" 2 \
    "is not a non-negative integer" "!ran " "!local check_pr"
HQRC_BUSY_WAIT_MAX_S=-1 \
  run_case "negative HQRC_BUSY_WAIT_MAX_S is refused with rc=2" 2 \
    "is not a non-negative integer" "!ran " "!local check_pr"

# 16. A reason the dispatch step cannot hand back is no pass: it never ran the check.
FAKE_MODE_spark2=busy FAKE_MODE_spark1=busy FAKE_BREAK_DISPATCH=1 \
  HQRC_BUSY_WAIT_MAX_S=0 FRAKTOR_LOCAL_RUST_PAUSE_FILE="$pause_inactive" FAKE_DF_GIB=300 \
  run_case "an unwritable dispatch reason fails closed instead of exit 0" 70 \
    "ran spark2 #1" "could not be handed back" "!local check_pr" "!queue mac" "!done repo="

[ "$fails" = 0 ] && echo "all passed" || { echo "$fails failed"; exit 1; }

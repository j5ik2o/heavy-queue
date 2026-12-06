#!/bin/bash
# Tests of the Mac entry's decisions with a fake ssh and a fake heavy-queue.
# Usage: bash remote-check/tests/test_entry.sh
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
fails=0

mkdir -p "$tmp/bin" "$tmp/config" "$tmp/state" "$tmp/logs"
cat > "$tmp/bin/heavy-queue" <<'EOF'
#!/bin/bash
# fake: run [--priority p] -- cmd...; records which list it was asked for
[ "$1" = run ] || exit 2; shift
[ "$1" = --priority ] && { echo "priority $2" >> "$FAKE_LOG"; shift 2; }
[ "$1" = -- ] && shift
echo "queue ${HEAVY_QUEUE_DIR:-mac}" >> "$FAKE_LOG"
exec "$@"
EOF
cat > "$tmp/bin/ssh" <<'EOF'
#!/bin/bash
# fake: the last argument is the remote command
host=""; for a in "$@"; do case "$a" in -o|-n) ;; *) [ -z "$host" ] && [ "${prev:-}" != -o ] && host=$a ;; esac; prev=$a; done
cmd="${*: -1}"
if [[ "$cmd" == awk* ]]; then
  v="FAKE_MEM_$host"; [ "${!v:-}" = cut ] && exit 255; echo "${!v:-20}"; exit 0
fi
cat > /dev/null
echo "ran $host" >> "$FAKE_LOG"
v="FAKE_MODE_$host"
case "${!v:-ok}" in
  ok) echo "heavy-queue-remote-check: exit 0"; exit 0 ;;
  fail3) echo "check output"; echo "heavy-queue-remote-check: exit 3"; exit 3 ;;
  cut) echo "partial"; exit 255 ;;
  busy) exit 75 ;;
  floor) exit 79 ;;
  setup) echo "heavy-queue-remote-check: setup clone"; exit 90 ;;
esac
EOF
chmod +x "$tmp/bin/heavy-queue" "$tmp/bin/ssh"

repo="$tmp/repo"
git init -q -b main "$repo"
mkdir -p "$repo/scripts"
printf '#!/bin/bash\necho "local check_pr LOCAL=$FRAKTOR_CHECK_PR_LOCAL QUEUED=$FRAKTOR_CHECK_PR_QUEUED args=$*"\nexit 0\n' > "$repo/scripts/check_pr.sh"
git -C "$repo" add -A && git -C "$repo" -c user.name=t -c user.email=t@t commit -qm base
git -C "$repo" remote add origin git@github.com:example/repo.git
git -C "$repo" update-ref refs/remotes/origin/main HEAD
echo change > "$repo/a" && git -C "$repo" add a && git -C "$repo" -c user.name=t -c user.email=t@t commit -qm change

printf 'spark2 1 yes\nspark1 1 no\n' > "$tmp/config/hosts"

run() { # name expected_rc expected_in_log... ; env set by caller
  local name=$1 want=$2; shift 2
  : > "$tmp/fake.log"
  out="$(cd "$repo" && PATH="$tmp/bin:$PATH" FAKE_LOG="$tmp/fake.log" HQRC_CONFIG_DIR="$tmp/config" HQRC_STATE_DIR="$tmp/state" \
    HQRC_QUEUE_DIR="$tmp/queue" FRAKTOR_CHECK_PR_LOCAL='' FRAKTOR_CHECK_PR_LOG_DIR="$tmp/logs" \
    "$here/heavy-queue-remote-check" --all 2>&1)"
  rc=$?
  all="$out
$(cat "$tmp/fake.log")"
  local ok=1
  [ "$rc" = "$want" ] || ok=0
  for s in "$@"; do
    if [[ "$s" == !* ]]; then [[ "$all" != *"${s#!}"* ]] || ok=0; else [[ "$all" == *"$s"* ]] || ok=0; fi
  done
  if [ $ok = 1 ]; then echo "ok   $name"; else echo "FAIL $name (rc=$rc want $want)"; echo "$all" | sed 's/^/     /'; fails=$((fails + 1)); fi
}

export FAKE_MEM_spark2=17 FAKE_MEM_spark1=15
run "pass on the host with more memory" 0 "ran spark2" "!ran spark1" "!local check_pr" "queue $tmp/queue"
FAKE_MODE_spark2=fail3 run "a failing check is final, never rerun on the Mac" 3 "ran spark2" "!ran spark1" "!local check_pr"
FAKE_MODE_spark2=busy run "a busy host passes to the next" 0 "ran spark2" "ran spark1" "!local check_pr"
FAKE_MODE_spark2=busy FAKE_MODE_spark1=busy run "every host busy falls back to the Mac list" 0 "local check_pr LOCAL=1 QUEUED=1 args=--all" "queue mac"
FAKE_MODE_spark2=cut run "ssh cut mid-run falls back" 0 "ssh to spark2 cut" "local check_pr"
FAKE_MODE_spark2=floor run "memory floor falls back" 0 "memory floor on spark2" "local check_pr"
FAKE_MODE_spark2=setup run "setup failure falls back" 0 "no result line" "local check_pr"
FAKE_MEM_spark2=cut FAKE_MEM_spark1=11 run "no reachable host with memory falls back" 0 "spark2:ssh" "spark1:mem=11GiB" "!ran " "local check_pr"
echo dirty > "$repo/untracked"
run "untracked files fall back" 0 "uncommitted or untracked" "!ran " "local check_pr"
rm "$repo/untracked"
grep -q "fallback" "$tmp/state/events.log" && echo "ok   decisions are logged" || { echo "FAIL decisions are logged"; fails=$((fails + 1)); }

[ $fails = 0 ] && echo "all passed" || { echo "$fails failed"; exit 1; }

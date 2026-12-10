#!/bin/bash
# Tests of heavy-queue-quint-verify with a fake ssh, a fake heavy-queue and a fake quint.
# Usage: bash remote-check/tests/test_quint.sh
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
fails=0

mkdir -p "$tmp/bin" "$tmp/config" "$tmp/state" "$tmp/logs"
cat > "$tmp/bin/heavy-queue" <<'EOF'
#!/bin/bash
# fake: run [--kind k | --exclusive | --priority p] -- cmd...; --help lists --kind unless FAKE_NO_KIND=1
[ "$1" = run ] || exit 2; shift
if [ "$1" = --help ]; then [ "${FAKE_NO_KIND:-}" = 1 ] && echo "--exclusive --priority" || echo "--exclusive --kind --priority"; exit 0; fi
case "$1" in
  --kind|--priority) echo "flag $1 $2" >> "$FAKE_LOG"; shift 2 ;;
  --exclusive) echo "flag $1" >> "$FAKE_LOG"; shift ;;
esac
[ "$1" = -- ] && shift
echo "queue ${HEAVY_QUEUE_DIR:-mac}" >> "$FAKE_LOG"
exec "$@"
EOF
cat > "$tmp/bin/quint" <<'EOF'
#!/bin/bash
echo "local quint $* LOCAL=$HQRC_LOCAL"
EOF
cat > "$tmp/bin/ssh" <<'EOF'
#!/bin/bash
host=""; for a in "$@"; do case "$a" in -o|-n) ;; *) [ -z "$host" ] && [ "${prev:-}" != -o ] && host=$a ;; esac; prev=$a; done
cmd="${*: -1}"
if [[ "$cmd" == awk* ]]; then echo 20; exit 0; fi
cat > /dev/null
printf '%s' "$cmd" > "$FAKE_REMOTE"
echo "ran $host" >> "$FAKE_LOG"
v="FAKE_MODE_$host"
case "${!v:-ok}" in
  ok) echo "The outcome is: NoError"; echo "heavy-queue-remote-check: exit 0"; exit 0 ;;
  violation) echo "The outcome is: Error"; echo "heavy-queue-remote-check: exit 1"; exit 1 ;;
  busy) exit 75 ;;
esac
EOF
chmod +x "$tmp/bin/"*

repo="$tmp/repo"
git init -q -b main "$repo"
mkdir -p "$repo/specs" "$repo/.heavy-queue"
echo 'module m {}' > "$repo/specs/m.qnt"
printf 'command = "echo other check"\nimage = "fraktor-rs"\n' > "$repo/.heavy-queue/remote-check.toml"
git -C "$repo" add -A && git -C "$repo" -c user.name=t -c user.email=t@t commit -qm base
git -C "$repo" remote add origin https://github.com/example/specs.git
git -C "$repo" update-ref refs/remotes/origin/main HEAD
printf 'spark2 1 yes\nspark1 1 no\n' > "$tmp/config/hosts"

run() { # name expected_rc expected_in_output...
  local name=$1 want=$2; shift 2
  : > "$tmp/fake.log"; : > "$tmp/remote"
  out="$(cd "$repo" && PATH="$tmp/bin:$PATH" FAKE_LOG="$tmp/fake.log" FAKE_REMOTE="$tmp/remote" HQRC_CONFIG_DIR="$tmp/config" \
    HQRC_STATE_DIR="$tmp/state" HQRC_QUEUE_DIR="$tmp/queue" FRAKTOR_CHECK_PR_LOG_DIR="$tmp/logs" \
    HQRC_BUSY_WAIT_MAX_S="${HQRC_BUSY_WAIT_MAX_S:-0}" \
    FRAKTOR_LOCAL_RUST_PAUSE_FILE="${FRAKTOR_LOCAL_RUST_PAUSE_FILE-$tmp/no-pause.json}" \
    HQRC_LOCAL_MIN_FREE_GIB="${HQRC_LOCAL_MIN_FREE_GIB:-0}" \
    "$here/heavy-queue-quint-verify" ${ARGS---invariant=safe specs/m.qnt} 2>&1)"
  rc=$?
  all="$out
$(cat "$tmp/fake.log")
remote: $(cat "$tmp/remote")"
  local ok=1
  [ "$rc" = "$want" ] || ok=0
  for s in "$@"; do
    if [[ "$s" == !* ]]; then [[ "$all" != *"${s#!}"* ]] || ok=0; else [[ "$all" == *"$s"* ]] || ok=0; fi
  done
  if [ $ok = 1 ]; then echo "ok   $name"; else echo "FAIL $name (rc=$rc want $want)"; echo "$all" | sed 's/^/     /'; fails=$((fails + 1)); fi
}

quint_image="$("$here/image-ref.sh" quint)"
run "verify runs on Spark in the quint image" 0 "ran spark2" "NoError" "queue $tmp/queue" \
  "$quint_image 4 6 --runner example.specs" "ran on spark, exit 0, wall " "!local quint" "!other check"
remote="$(cat "$tmp/remote")"
if [[ "$remote" == *" -- "*" $(printf '%q' 'quint verify --apalache-version=0.62.4 "$@"') --invariant=safe specs/m.qnt "* ]]; then
  echo "ok   the command is quint verify with the caller's args, over the HEAD's setting"
else echo "FAIL the command is quint verify with the caller's args"; echo "$remote" | tail -c 300; fails=$((fails + 1)); fi
[[ "$remote" == *"spark-entry 1 yes 8 6 "* ]] && echo "ok   8 GiB for Apalache by default" || { echo "FAIL memory"; fails=$((fails + 1)); }
FAKE_MODE_spark2=violation run "a violation on Spark is final, never rerun on the Mac" 1 "ran spark2" "!ran spark1" "!local quint" "ran on spark, exit 1"
FAKE_MODE_spark2=busy FAKE_MODE_spark1=busy run "Spark busy: the Mac runs it as a kind ticket" 0 \
  "flag --kind apalache" "queue mac" "local quint verify --apalache-version=0.62.4 --invariant=safe specs/m.qnt LOCAL=1" "ran on mac, exit 0" "!flag --exclusive"
FAKE_NO_KIND=1 FAKE_MODE_spark2=busy FAKE_MODE_spark1=busy run "a heavy-queue without --kind: the Mac runs it exclusive" 0 \
  "flag --exclusive" "local quint verify" "!flag --kind"
echo 'module m { val x = 1 }' > "$repo/specs/m.qnt"
run "an uncommitted spec runs on the Mac, on the worktree as is" 0 "uncommitted or untracked" "flag --kind apalache" "!ran spark" "ran on mac"
git -C "$repo" checkout -q specs/m.qnt
echo 'module n {}' > "$repo/specs/n.qnt"
run "an untracked spec runs on the Mac" 0 "uncommitted or untracked" "ran on mac"
rm "$repo/specs/n.qnt"
echo notes > "$repo/notes.txt"; echo x >> "$repo/.heavy-queue/remote-check.toml"
run "other uncommitted files still run on Spark" 0 "ran spark2" "ran on spark" "!uncommitted"
rm "$repo/notes.txt"; git -C "$repo" checkout -q .heavy-queue/remote-check.toml
run "after fallbacks of the same repository, a Spark run still says spark" 0 "ran spark2" "ran on spark, exit 0"
ARGS="" run "no args: usage" 2 "usage: heavy-queue-quint-verify" "!queue "

[ $fails = 0 ] && echo "all passed" || { echo "$fails failed"; exit 1; }

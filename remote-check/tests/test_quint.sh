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
echo "queue ${HEAVY_QUEUE_DIR:-local}" >> "$FAKE_LOG"
exec "$@"
EOF
# The verdict lines are quint's own (cliReporting.js), plain or coloured by chalk.
cat > "$tmp/bin/quint" <<'EOF'
#!/bin/bash
[ "$1" = --version ] && { echo "${FAKE_QUINT_VERSION:-0.35.0}"; exit 0; }
echo "${FAKE_QUINT_NAME:-local} quint $* LOCAL=$HQRC_LOCAL JVM_ARGS=${JVM_ARGS-unset}"
case "${FAKE_QUINT:-ok}" in
  ok) echo "[ok] No violation found (12ms)." ;;
  color) printf '\033[32m[ok]\033[39m No violation found \033[90m(12ms).\033[39m\n' ;;
  silent) ;;
  banner) echo "Output directory: _apalache-out/server/x"; echo "The Apalache server is running on port 8822. Press Ctrl-C to stop." ;;
  violation) echo "[violation] Found an issue (34ms)."; exit 1 ;;
  violation-rc0) echo "[violation] Found an issue (34ms)." ;;
  ok-and-error) echo "[ok] No violation found (12ms)."; echo "[error] Runtime error (3ms)." ;;
  quoted-ok) echo "the spec says [ok] No violation found" ;;
  observed) echo "[observed] Observed reachedTwo, which stopped the run (40ms)." ;;
  ok-then-violation) echo "[ok] No violation found (12ms)."; echo "[violation] Found an issue (34ms)." ;;
  orphan) sleep 60 2>/dev/null & echo "[ok] No violation found (12ms)." ;;
esac
EOF
# FAKE_TEE=fail: the copy misses its last line (a disk that fills up), and tee exits 1.
cat > "$tmp/bin/tee" <<'EOF'
#!/bin/bash
[ "${FAKE_TEE:-}" = fail ] || PATH=/usr/bin:/bin exec tee "$@"
: > "$1"; held=""; n=0
while IFS= read -r line; do printf '%s\n' "$line"; [ $n = 0 ] || printf '%s\n' "$held" >> "$1"; held=$line; n=1; done
exit 1
EOF
# FAKE_SED=fail: the wrapper's ANSI filter stops before its last line and fails.
cat > "$tmp/bin/sed" <<'EOF'
#!/bin/bash
if [ "${FAKE_SED:-}" = fail ] && [[ "$*" == *$'\x1b'* ]]; then PATH=/usr/bin:/bin sed '$d' "${*: -1}"; exit 1; fi
PATH=/usr/bin:/bin exec sed "$@"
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
  ok) echo "heavy-queue-quint-verify: quint 0.35.0"; echo "The outcome is: NoError"; echo "[ok] No violation found (12ms)."; echo "heavy-queue-remote-check: exit 0"; exit 0 ;;
  silent) echo "heavy-queue-quint-verify: quint 0.35.0"; echo "The Apalache server is running on port 8822. Press Ctrl-C to stop."; echo "heavy-queue-remote-check: exit 0"; exit 0 ;;
  ok-then-cut) echo "heavy-queue-quint-verify: quint 0.35.0"; echo "[ok] No violation found (12ms)."; exit 255 ;;
  violation) echo "heavy-queue-quint-verify: quint 0.35.0"; echo "The outcome is: Error"; echo "[violation] Found an issue (34ms)."; echo "heavy-queue-remote-check: exit 1"; exit 1 ;;
  busy) exit 75 ;;
esac
EOF
chmod +x "$tmp/bin/"*

repo="$tmp/repo"
git init -q -b main "$repo"
mkdir -p "$repo/specs" "$repo/.heavy-queue"
echo 'module m {}' > "$repo/specs/m.qnt"
printf 'command = "echo other check"\nimage = "rust"\n' > "$repo/.heavy-queue/remote-check.toml"
git -C "$repo" add -A && git -C "$repo" -c user.name=t -c user.email=t@t commit -qm base
git -C "$repo" remote add origin https://github.com/example/specs.git
git -C "$repo" update-ref refs/remotes/origin/main HEAD
printf 'host2 1 yes\nhost1 1 no\n' > "$tmp/config/hosts"

run() { # name expected_rc expected_in_output...
  local name=$1 want=$2; shift 2
  : > "$tmp/fake.log"; : > "$tmp/remote"
  out="$(cd "$repo" && PATH="$tmp/bin:$PATH" FAKE_LOG="$tmp/fake.log" FAKE_REMOTE="$tmp/remote" HQRC_CONFIG_DIR="$tmp/config" \
    HQRC_STATE_DIR="$tmp/state" HQRC_QUEUE_DIR="$tmp/queue" HQRC_LOG_DIR="$tmp/logs" \
    HQRC_BUSY_WAIT_MAX_S="${HQRC_BUSY_WAIT_MAX_S:-0}" \
    HQRC_LOCAL_PAUSE_FILE="${HQRC_LOCAL_PAUSE_FILE-}" \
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

for v in QUINT_VERSION APALACHE_VERSION; do
  pin="$(sed -n "s/^$v=.*:-\([^}]*\).*/\1/p" "$here/heavy-queue-quint-verify")" arg="$(sed -n "s/^ARG $v=//p" "$here/images/quint/Dockerfile")"
  if [ -n "$pin" ] && [ "$pin" = "$arg" ]; then echo "ok   $v $pin is the image's"; else echo "FAIL $v: '$pin' here, '$arg' in images/quint"; fails=$((fails + 1)); fi
done
quint_image="$("$here/image-ref.sh" quint)"
run "verify runs remotely in the quint image" 0 "ran host2" "NoError" "queue $tmp/queue" \
  "$quint_image 4 6 --runner example.specs" "ran on remote, exit 0, wall " "!local quint" "!other check"
remote="$(cat "$tmp/remote")"
if [[ "$remote" == *" -- "*'\nJVM_ARGS=-Xmx${HQRC_QUINT_HEAP_MIB:-3072}m "$q" verify --apalache-version=0.62.4 "$@"'"' --invariant=safe specs/m.qnt "* ]]; then
  echo "ok   the command is quint verify with the caller's args, over the HEAD's setting"
else echo "FAIL the command is quint verify with the caller's args"; echo "$remote" | tail -c 300; fails=$((fails + 1)); fi
[[ "$remote" == *"spark-entry 1 yes 4 6 "* ]] && echo "ok   4 GiB for Apalache by default" || { echo "FAIL memory"; fails=$((fails + 1)); }

# The remote command, replayed through spark-entry.sh with a fake docker: what the container gets.
mkdir -p "$tmp/remote-host/bin" "$tmp/remote-host/home"
printf '#!/bin/bash\nexit 0\n' > "$tmp/remote-host/bin/flock"
cat > "$tmp/remote-host/bin/docker" <<'EOF'
#!/bin/bash
case "$1" in
  inspect) echo true ;;
  run) printf '%s\n' "$@" > "$FAKE_DOCKER_ARGS" ;;
esac
exit 0
EOF
chmod +x "$tmp/remote-host/bin/"*
printf 'MemAvailable:   33554432 kB\n' > "$tmp/remote-host/meminfo"
container() { # name: replays $tmp/remote, then checks --memory against the -Xmx the container's command resolves
  # (HQRC_QUINT_HEAP_MIB given to the container, else the default written in the command)
  local name=$1 args mem swap xmx
  : > "$tmp/remote-host/docker.args"
  PATH="$tmp/remote-host/bin:$PATH" HOME="$tmp/remote-host/home" HQRC_MEMINFO="$tmp/remote-host/meminfo" FAKE_DOCKER_ARGS="$tmp/remote-host/docker.args" \
    bash -c "$(cat "$tmp/remote")" </dev/null >/dev/null 2>&1
  args="$(cat "$tmp/remote-host/docker.args")"
  mem="$(printf '%s\n' "$args" | awk 'p { print; exit } $0 == "--memory" { p = 1 }')"
  swap="$(printf '%s\n' "$args" | awk 'p { print; exit } $0 == "--memory-swap" { p = 1 }')"
  xmx="$(printf '%s\n' "$args" | sed -n 's/^HQRC_QUINT_HEAP_MIB=\([0-9][0-9]*\)$/\1/p')"
  [ -n "$xmx" ] || xmx="$(printf '%s\n' "$args" | sed -n 's/^JVM_ARGS=-Xmx\${HQRC_QUINT_HEAP_MIB:-\([0-9][0-9]*\)}m .*verify .*/\1/p')"
  container_mem=${mem%g} container_xmx=$xmx
  if [[ "$mem" =~ ^[0-9]+g$ ]] && [ "$swap" = "$mem" ] && [[ "$xmx" =~ ^[0-9]+$ ]] && [ $((xmx + 1024)) -le $((${mem%g} * 1024)) ]; then
    echo "ok   $name: --memory $mem, -Xmx${xmx}m leaves 1 GiB or more under it"
  else echo "FAIL $name: --memory '$mem' --memory-swap '$swap' -Xmx '$xmx'"; printf '%s\n' "$args" | sed 's/^/     /' | head -40; fails=$((fails + 1)); fi
}
container "the default reaches the container"
[ "$container_mem/$container_xmx" = 4/3072 ] && echo "ok   defaults: 4 GiB, -Xmx3072m" || { echo "FAIL defaults: $container_mem GiB, -Xmx$container_xmx"; fails=$((fails + 1)); }
HQRC_MEMORY_GIB=8 run "a larger HQRC_MEMORY_GIB raises the heap with it" 0 "spark-entry 1 yes 8 6 " "ran on remote"
container "HQRC_MEMORY_GIB=8 reaches the container"
[ "$container_mem/$container_xmx" = 8/7168 ] && echo "ok   HQRC_MEMORY_GIB=8: 8 GiB, -Xmx7168m" || { echo "FAIL HQRC_MEMORY_GIB=8: $container_mem GiB, -Xmx$container_xmx"; fails=$((fails + 1)); }
HQRC_QUINT_HEAP_MIB=2048 run "HQRC_QUINT_HEAP_MIB sets a smaller heap" 0 "spark-entry 1 yes 4 6 " "ran on remote"
container "HQRC_QUINT_HEAP_MIB=2048 reaches the container"
[ "$container_mem/$container_xmx" = 4/2048 ] && echo "ok   HQRC_QUINT_HEAP_MIB=2048: 4 GiB, -Xmx2048m" || { echo "FAIL HQRC_QUINT_HEAP_MIB=2048: $container_mem GiB, -Xmx$container_xmx"; fails=$((fails + 1)); }
for bad in "HQRC_QUINT_HEAP_MIB=3073" "HQRC_QUINT_HEAP_MIB=4096" "HQRC_MEMORY_GIB=8 HQRC_QUINT_HEAP_MIB=8192" "HQRC_MEMORY_GIB=1" \
    "HQRC_QUINT_HEAP_MIB=255" "HQRC_QUINT_HEAP_MIB=1g" "HQRC_QUINT_HEAP_MIB=1;x" "HQRC_MEMORY_GIB=4g"; do
  o="$(export $bad; run "refused before any queue or ssh: $bad" 2 "heavy-queue-quint-verify: refused" "!queue " "!ran " "!local quint")"
  echo "$o"; [[ "$o" != FAIL* ]] || fails=$((fails + 1))
done
FAKE_MODE_host2=violation run "a violation remotely is final, never rerun locally" 1 "ran host2" "!ran host1" "!local quint" "ran on remote, exit 1"
FAKE_MODE_host2=busy FAKE_MODE_host1=busy run "remote busy: local runs it as a kind ticket" 0 \
  "flag --kind apalache" "queue local" "local quint verify --apalache-version=0.62.4 --invariant=safe specs/m.qnt LOCAL=1 JVM_ARGS=-Xmx3072m" "ran on local, exit 0" "!flag --exclusive"
FAKE_NO_KIND=1 FAKE_MODE_host2=busy FAKE_MODE_host1=busy run "a heavy-queue without --kind: local runs it exclusive" 0 \
  "flag --exclusive" "local quint verify" "!flag --kind"
echo 'module m { val x = 1 }' > "$repo/specs/m.qnt"
run "an uncommitted spec runs locally, on the worktree as is" 0 "uncommitted or untracked" "flag --kind apalache" "!ran host" "ran on local"
git -C "$repo" checkout -q specs/m.qnt
echo 'module n {}' > "$repo/specs/n.qnt"
run "an untracked spec runs locally" 0 "uncommitted or untracked" "ran on local"
rm "$repo/specs/n.qnt"
echo notes > "$repo/notes.txt"; echo x >> "$repo/.heavy-queue/remote-check.toml"
run "other uncommitted files still run remotely" 0 "ran host2" "ran on remote" "!uncommitted"
rm "$repo/notes.txt"; git -C "$repo" checkout -q .heavy-queue/remote-check.toml
run "after fallbacks of the same repository, a remote run still says remote" 0 "ran host2" "ran on remote, exit 0"
# quint can end with exit 0 and no verdict (an unhandled rejection after it starts Apalache), so exit 0 alone is no pass.
FAKE_MODE_host2=busy FAKE_MODE_host1=busy FAKE_QUINT=silent run "local: quint exits 0 with no output: fails closed" 70 "ran on local" "no verdict line"
FAKE_MODE_host2=busy FAKE_MODE_host1=busy FAKE_QUINT=banner run "local: only the Apalache banner, exit 0: fails closed" 70 "running on port 8822" "no verdict line"
FAKE_MODE_host2=busy FAKE_MODE_host1=busy FAKE_QUINT=violation-rc0 run "local: [violation] with exit 0 fails closed" 70 "[violation] Found an issue" "no verdict line"
FAKE_MODE_host2=busy FAKE_MODE_host1=busy FAKE_QUINT=ok-and-error run "local: [ok] next to [error] with exit 0 fails closed" 70 "no verdict line"
FAKE_MODE_host2=busy FAKE_MODE_host1=busy FAKE_QUINT=quoted-ok run "local: [ok] not at the start of a line is no verdict" 70 "no verdict line"
FAKE_MODE_host2=busy FAKE_MODE_host1=busy FAKE_QUINT=violation run "local: a violation keeps quint's exit 1" 1 "[violation] Found an issue" "ran on local, exit 1" "!no verdict line"
FAKE_MODE_host2=busy FAKE_MODE_host1=busy FAKE_QUINT=observed run "local: [observed] of --observation passes" 0 "ran on local, exit 0" "!no verdict line"
FAKE_MODE_host2=busy FAKE_MODE_host1=busy FAKE_QUINT=color run "local: a coloured [ok] passes" 0 "No violation found" "ran on local, exit 0" "!no verdict line"
FAKE_MODE_host2=ok-then-cut FAKE_QUINT=silent run "an [ok] of a remote run cut before its result is not the verdict of the local run" 70 \
  "ssh to host2 cut" "ran on local" "no verdict line"
FAKE_MODE_host2=silent run "remote: quint exits 0 in the container with no verdict: fails closed" 70 "ran host2" "!ran host1" "!local quint" "no verdict line"
for a in --help --version "--out r.json" "--verbosity 0" --verbosity=0 --out=r.json; do
  ARGS="$a specs/m.qnt" run "$a hides the verdict: refused before any run" 2 "hides quint's verdict" "!queue " "!ran host"
done
ARGS="--verbosity=1 specs/m.qnt" run "--verbosity=1 still prints the verdict and runs" 0 "ran host2" "ran on remote, exit 0"
FAKE_MODE_host2=busy FAKE_MODE_host1=busy run "the run says which quint and version ran" 0 "heavy-queue-quint-verify: quint 0.35.0 (quint)" "!(quint), not the"
FAKE_MODE_host2=busy FAKE_MODE_host1=busy FAKE_QUINT_VERSION=0.32.0 run "a quint other than images/quint says so" 0 "quint 0.32.0 (quint), not the 0.35.0 of images/quint" "ran on local, exit 0"
mkdir -p "$repo/node_modules/.bin" && cp "$tmp/bin/quint" "$repo/node_modules/.bin/quint"
FAKE_MODE_host2=busy FAKE_MODE_host1=busy FAKE_QUINT_NAME=repo run "local runs the repository's node_modules/.bin/quint first" 0 \
  "quint 0.35.0 (node_modules/.bin/quint)" "repo quint verify --apalache-version=0.62.4 --invariant=safe specs/m.qnt" "!local quint verify"
rm -rf "$repo/node_modules"
FAKE_MODE_host2=busy FAKE_MODE_host1=busy FAKE_TEE=fail FAKE_QUINT=ok-then-violation run "a copy that tee could not finish is no verdict" 70 "[violation] Found an issue" "no verdict line"
FAKE_MODE_host2=busy FAKE_MODE_host1=busy FAKE_SED=fail FAKE_QUINT=ok-then-violation run "a verdict filter that fails is no verdict" 70 "[violation] Found an issue" "no verdict line"
t_orphan=$SECONDS
FAKE_MODE_host2=busy FAKE_MODE_host1=busy FAKE_QUINT=orphan run "a child that outlives quint and holds its stdout (an Apalache left behind) does not hold the run" 0 "ran on local, exit 0"
if [ $((SECONDS - t_orphan)) -lt 20 ]; then echo "ok   ...and the run ends in $((SECONDS - t_orphan))s"; else echo "FAIL the run waited $((SECONDS - t_orphan))s for the child"; fails=$((fails + 1)); fi
ARGS="" run "no args: usage" 2 "usage: heavy-queue-quint-verify" "!queue "

[ $fails = 0 ] && echo "all passed" || { echo "$fails failed"; exit 1; }

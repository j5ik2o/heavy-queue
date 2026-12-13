#!/bin/bash
# Tests of the hosts file's per-host options (columns 4 and on), dedicated mode,
# inference container guard, and rootless Docker kache ACL, with a fake ssh, heavy-queue,
# quint and docker.
# Usage: bash remote-check/tests/test_hosts.sh
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
fails=0

mkdir -p "$tmp/bin" "$tmp/config" "$tmp/state" "$tmp/logs"
cat > "$tmp/bin/heavy-queue" <<'EOF'
#!/bin/bash
[ "$1" = run ] || exit 2; shift
if [ "$1" = --help ]; then echo "--exclusive --kind --priority"; exit 0; fi
case "$1" in --kind|--priority) shift 2 ;; --exclusive) shift ;; esac
[ "$1" = -- ] && shift
echo "queue ${HEAVY_QUEUE_DIR:-local}" >> "$FAKE_LOG"
# FAKE_EDIT_HOSTS: a line is added to the hosts file while the run waits in the remote list
[ -n "${FAKE_EDIT_HOSTS:-}" ] && [ -n "${HEAVY_QUEUE_DIR:-}" ] && printf '%s\n' "$FAKE_EDIT_HOSTS" >> "$FAKE_HOSTS"
exec "$@"
EOF
cat > "$tmp/bin/quint" <<'EOF'
#!/bin/bash
[ "$1" = --version ] && { echo 0.35.0; exit 0; }
echo "local quint JVM_ARGS=${JVM_ARGS-unset}"; echo "[ok] No violation found (12ms)."
EOF
cat > "$tmp/bin/ssh" <<'EOF'
#!/bin/bash
host=""; for a in "$@"; do case "$a" in -o|-n) ;; *) [ -z "$host" ] && [ "${prev:-}" != -o ] && host=$a ;; esac; prev=$a; done
cmd="${*: -1}"
if [[ "$cmd" == awk* ]]; then echo "probe $host" >> "$FAKE_LOG"; v="FAKE_MEM_$host"; echo "${!v:-40}"; exit 0; fi
cat > /dev/null
printf '%s' "$cmd" > "$FAKE_REMOTE"
echo "ran $host" >> "$FAKE_LOG"
echo "heavy-queue-quint-verify: quint 0.35.0"; echo "[ok] No violation found (12ms)."; echo "heavy-queue-remote-check: exit 0"
EOF
chmod +x "$tmp/bin/"*

repo="$tmp/repo"
git init -q -b main "$repo"
mkdir -p "$repo/scripts" "$repo/specs"
printf '#!/bin/bash\necho "local check_pr"\n' > "$repo/scripts/check_pr.sh"
echo 'module m {}' > "$repo/specs/m.qnt"
git -C "$repo" add -A && git -C "$repo" -c user.name=t -c user.email=t@t commit -qm base
git -C "$repo" remote add origin git@github.com:example/repo.git
git -C "$repo" update-ref refs/remotes/origin/main HEAD
echo change > "$repo/a" && git -C "$repo" add a && git -C "$repo" -c user.name=t -c user.email=t@t commit -qm change

hosts() { printf '%s\n' "$@" > "$tmp/config/hosts"; }
run() { # entry name expected_rc expected_in_output... (entry: check | quint)
  local entry=$1 name=$2 want=$3; shift 3
  : > "$tmp/fake.log"; : > "$tmp/remote"
  local cmd=("$here/heavy-queue-remote-check" --all)
  [ "$entry" = quint ] && cmd=("$here/heavy-queue-quint-verify" --invariant=safe specs/m.qnt)
  out="$(cd "$repo" && PATH="$tmp/bin:$PATH" FAKE_LOG="$tmp/fake.log" FAKE_REMOTE="$tmp/remote" FAKE_HOSTS="$tmp/config/hosts" \
    HQRC_CONFIG_DIR="$tmp/config" HQRC_STATE_DIR="$tmp/state" HQRC_QUEUE_DIR="$tmp/queue" HQRC_LOCAL_ONLY='' \
    HQRC_LOG_DIR="$tmp/logs" HQRC_DEFAULT_IMAGE=rust HQRC_BUSY_WAIT_MAX_S=0 HQRC_LOCAL_PAUSE_FILE='' \
    HQRC_LOCAL_MIN_FREE_GIB=0 /bin/bash "${cmd[@]}" 2>&1)"
  rc=$?
  all="$out
$(cat "$tmp/fake.log")
remote: $(sed -n 's/^\(.*\) -- .*/\1/p' "$tmp/remote" | sed 's/bash -c .* spark-entry /bash -c <entry> spark-entry /' | head -c 600)"
  local ok=1
  [ "$rc" = "$want" ] || ok=0
  for s in "$@"; do
    if [[ "$s" == !* ]]; then [[ "$all" != *"${s#!}"* ]] || ok=0; else [[ "$all" == *"$s"* ]] || ok=0; fi
  done
  if [ $ok = 1 ]; then echo "ok   $name"; else echo "FAIL $name (rc=$rc want $want)"; echo "$all" | sed 's/^/     /'; fails=$((fails + 1)); fi
}
check_img="$("$here/image-ref.sh" rust)" quint_img="$("$here/image-ref.sh" quint)"
worker='worker1 3 yes cpus=10 memory=12 quint_memory=12 quint_heap_mib=8192 mode=dedicated'

# --- Backward compatibility: three columns keep the defaults ---
hosts 'host2 1 yes'
run check "3 columns: check keeps 6 GiB, 8 cpus" 0 "ran host2" \
  "remote: bash -c <entry> spark-entry 1 yes 6 6 8 3600 $check_img 4 6" "!HQRC_HOST_MODE" "!HQRC_QUINT_HEAP_MIB"
run quint "3 columns: quint keeps 4 GiB and -Xmx3072m" 0 "ran host2" \
  "remote: HQRC_QUINT_HEAP_MIB=3072 bash -c <entry> spark-entry 1 yes 4 6 8 3600 $quint_img 4 6 --runner" "!HQRC_HOST_MODE"

# --- Per-host options ---
hosts "$worker"
run check "options: check gets the host's memory and cpus, and dedicated mode" 0 "ran worker1" \
  "remote: HQRC_HOST_MODE=dedicated bash -c <entry> spark-entry 3 yes 12 6 10 3600 $check_img 4 6" "!HQRC_QUINT_HEAP_MIB"
run quint "options: quint gets quint_memory, quint_heap_mib, cpus and dedicated mode" 0 "ran worker1" \
  "remote: HQRC_HOST_MODE=dedicated HQRC_QUINT_HEAP_MIB=8192 bash -c <entry> spark-entry 3 yes 12 6 10 3600 $quint_img 4 6 --runner"
FAKE_MEM_worker1=17 run check "options: the host's memory is what the free memory is checked against (17 < 12 + 6)" 0 \
  "worker1:mem=17GiB" "!ran worker1" "local check_pr"
hosts 'worker1 3 yes quint_memory=12'
run quint "quint_memory alone: the heap leaves 1 GiB (11264)" 0 "HQRC_QUINT_HEAP_MIB=11264 bash -c <entry> spark-entry 3 yes 12 6 8 " "!HQRC_HOST_MODE"
run check "quint_memory alone does not change a check's memory" 0 "spark-entry 3 yes 6 6 8 3600 $check_img"
hosts 'worker1 3 yes lean_memory=12'
run check "lean_memory does not change a check's memory" 0 "spark-entry 3 yes 6 6 8 3600 $check_img"
run quint "lean_memory does not change a quint run's memory or heap" 0 "HQRC_QUINT_HEAP_MIB=3072 bash -c <entry> spark-entry 3 yes 4 6 8 "
hosts 'worker1 3 yes quint_memory=12 quint_heap_mib=11264'
run quint "a heap that leaves exactly 1 GiB is taken" 0 "HQRC_QUINT_HEAP_MIB=11264 bash -c <entry> spark-entry 3 yes 12 6 "
hosts 'worker1 3 yes mode=shared cpus=10 inference=llm-srv   # a trailing comment'
run check "mode=shared, inference= and a trailing comment" 0 "HQRC_INFERENCE=llm-srv bash -c <entry> spark-entry 3 yes 6 6 10 3600 " "!HQRC_HOST_MODE"
hosts 'host2 1 yes' "$worker"
FAKE_MEM_host2=30 FAKE_MEM_worker1=50 run quint "hosts of both kinds: each gets its own settings (worker1 first, more memory)" 0 "ran worker1" "!ran host2" \
  "HQRC_HOST_MODE=dedicated HQRC_QUINT_HEAP_MIB=8192 bash -c <entry> spark-entry 3 yes 12 6 10 "
hosts 'host2 0 yes' "$worker"
run check "a line with slots 0 and options is not used" 0 "ran worker1" "!probe host2"

# --- Fail closed: an option that is not understood refuses the run before any list or ssh ---
for bad in 'cpus=0' 'cpus=x' 'cpus=1.5' 'memory=12g' 'memory=0' 'quint_memory=-1' 'quint_heap_mib=abc' 'mode=bogus' 'mode=' \
    'inference=-bad' 'inference=' 'foo=1' 'cpus' '=10' 'cpus=10 cpus=8' 'quint_heap_mib=8192' 'quint_memory=8 quint_heap_mib=8192' \
    'quint_memory=12 quint_heap_mib=11265' 'quint_memory=4 quint_heap_mib=255' 'quint_memory=12 quint_heap_mib=0' \
    'lean_memory=0' 'lean_memory=8g' 'lean_memory=x'; do
  hosts "worker1 3 yes $bad"
  run check "refused, check: $bad" 2 "heavy-queue-remote-check: refused" "hosts" "!queue " "!probe " "!ran " "!local check_pr"
  run quint "refused, quint: $bad" 2 "refused" "!queue " "!probe " "!ran worker1" "!local quint"
done
hosts 'worker1 3 cpus=10'
run check "refused: an option where the volume column goes" 2 "refused" "!queue " "!ran "
hosts 'host2 1 yes' 'worker1 0 yes foo=1'
run check "refused: a bad option on a line with slots 0 is not ignored either" 2 "refused" "!queue " "!ran "
hosts 'host2 1 yes'
FAKE_EDIT_HOSTS='worker1 3 yes memory=lots' run check "a bad option written while the run waits: refused at dispatch, not run locally" 2 \
  "queue $tmp/queue" "refused" "!ran " "!local check_pr" "!queue local"

# --- spark-entry.sh on the host: inference guard, dedicated mode, rootless kache ACL ---
mkdir -p "$tmp/host/bin" "$tmp/host/home"
printf '#!/bin/bash\nexit 0\n' > "$tmp/host/bin/flock"
cat > "$tmp/host/bin/docker" <<'EOF'
#!/bin/bash
case "$1" in
  inspect) echo "${FAKE_INFERENCE:-true}" ;;
  info) [ "${FAKE_ROOTLESS:-}" = 1 ] && printf '%s\n' name=seccomp,profile=builtin name=rootless name=cgroupns ;;  # one per line, as --format {{println .}}
  run) printf '%s\n' "$@" > "$FAKE_DOCKER_ARGS"; echo "heavy-queue-remote-check: exit 0" ;;
esac
exit 0
EOF
printf '#!/bin/bash\necho "0: $1 231072 65536"\n' > "$tmp/host/bin/getsubids"
printf '#!/bin/bash\nprintf "%%s\\n" "$*" >> "$FAKE_SETFACL"\n' > "$tmp/host/bin/setfacl"
chmod +x "$tmp/host/bin/"*
printf 'MemAvailable:   33554432 kB\n' > "$tmp/host/meminfo"
entry() { # name expected_rc env... -- expected_in_docker_args_or_setfacl...
  local name=$1 want=$2; shift 2
  local envs=()
  while [ "$1" != -- ]; do envs+=("$1"); shift; done; shift
  : > "$tmp/host/docker.args"; : > "$tmp/host/setfacl.log"
  env PATH="$tmp/host/bin:$PATH" HOME="$tmp/host/home" HQRC_MEMINFO="$tmp/host/meminfo" FAKE_DOCKER_ARGS="$tmp/host/docker.args" \
    FAKE_SETFACL="$tmp/host/setfacl.log" ${envs[@]+"${envs[@]}"} \
    bash "$here/spark-entry.sh" 3 no 12 6 10 3600 heavy-queue-remote-check:test 4 6 -- https://github.com/example/repo b h </dev/null >"$tmp/host/out" 2>&1
  local rc=$? all ok=1
  all="$(cat "$tmp/host/out" "$tmp/host/docker.args" "$tmp/host/setfacl.log")"
  [ "$rc" = "$want" ] || ok=0
  for s in "$@"; do
    if [[ "$s" == !* ]]; then [[ "$all" != *"${s#!}"* ]] || ok=0; else [[ "$all" == *"$s"* ]] || ok=0; fi
  done
  if [ $ok = 1 ]; then echo "ok   $name"; else echo "FAIL $name (rc=$rc want $want)"; echo "$all" | sed 's/^/     /' | head -40; fails=$((fails + 1)); fi
}
entry "default without HQRC_INFERENCE: no inference container checked" 0 FAKE_INFERENCE=false -- "--memory" "12g" "!is not running"
entry "HQRC_INFERENCE set: a stopped inference container gives rc=78" 78 FAKE_INFERENCE=false HQRC_INFERENCE=llm-srv -- "llm-srv is not running" "!--memory"
entry "dedicated mode: skips HQRC_INFERENCE check" 0 FAKE_INFERENCE=false HQRC_INFERENCE=llm-srv HQRC_HOST_MODE=dedicated -- "--memory" "12g" "--cpus" "!is not running"
printf 'MemAvailable:   12582912 kB\n' > "$tmp/host/meminfo"
entry "dedicated mode still keeps the free memory floor (12 < 12 + 6): rc=76" 76 HQRC_HOST_MODE=dedicated -- "MemAvailable 12GiB" "!--memory"
printf 'MemAvailable:   33554432 kB\n' > "$tmp/host/meminfo"
entry "the quint heap reaches the container" 0 HQRC_QUINT_HEAP_MIB=8192 -- "HQRC_QUINT_HEAP_MIB=8192"
entry "no quint heap, none in the container" 0 -- "!HQRC_QUINT_HEAP_MIB"
entry "a quint heap that is not a number: rc=2, no container" 2 HQRC_QUINT_HEAP_MIB='8192;x' -- "!--memory"
entry "rootful Docker: the kache ACL names uid 1001" 0 -- "u:1001:rwx" "!u:232072"
entry "rootless Docker: the kache ACL names runner's uid on the host (subuid start + 1000)" 0 FAKE_ROOTLESS=1 -- "u:$(id -u):rwx,u:232072:rwx" "d:u:$(id -u):rwx,d:u:232072:rwx"
entry "no --cpuset-cpus on any host" 0 HQRC_HOST_MODE=dedicated -- "!--cpuset" "!--device-"

# --- The quint command reads the heap the host gives, and the local default when it has none ---
hosts 'host2 1 yes'
run quint "the command takes HQRC_QUINT_HEAP_MIB, with the default heap when there is none" 0 "ran host2"
if grep -q 'JVM_ARGS=-Xmx${HQRC_QUINT_HEAP_MIB:-3072}m "$q" verify' "$tmp/remote"; then echo "ok   the command's heap is \${HQRC_QUINT_HEAP_MIB:-3072}"
else echo "FAIL the command's heap"; tail -c 300 "$tmp/remote"; fails=$((fails + 1)); fi
# --- End to end: a dedicated host's line, its ssh command replayed through spark-entry.sh ---
hosts "$worker"
run quint "quint on the dedicated host's line" 0 "ran worker1"
: > "$tmp/host/docker.args"
PATH="$tmp/host/bin:$PATH" HOME="$tmp/host/home" HQRC_MEMINFO="$tmp/host/meminfo" FAKE_DOCKER_ARGS="$tmp/host/docker.args" \
  FAKE_SETFACL="$tmp/host/setfacl.log" FAKE_INFERENCE=false bash -c "$(cat "$tmp/remote")" </dev/null >/dev/null 2>&1
d="$(tr '\n' ' ' < "$tmp/host/docker.args")"
if [[ "$d" == *"--cpus 10 --memory 12g --memory-swap 12g "* && "$d" == *"-e HQRC_QUINT_HEAP_MIB=8192 "* && "$d" == *'JVM_ARGS=-Xmx${HQRC_QUINT_HEAP_MIB:-3072}m'* ]]; then
  echo "ok   dedicated host quint container: --cpus 10 --memory 12g, -Xmx8192m, no inference container needed"
else echo "FAIL dedicated host quint container"; echo "     ${d:0:600}"; fails=$((fails + 1)); fi
run check "check on the dedicated host's line" 0 "ran worker1"
: > "$tmp/host/docker.args"
PATH="$tmp/host/bin:$PATH" HOME="$tmp/host/home" HQRC_MEMINFO="$tmp/host/meminfo" FAKE_DOCKER_ARGS="$tmp/host/docker.args" \
  FAKE_SETFACL="$tmp/host/setfacl.log" FAKE_INFERENCE=false bash -c "$(cat "$tmp/remote")" </dev/null >/dev/null 2>&1
d="$(tr '\n' ' ' < "$tmp/host/docker.args")"
if [[ "$d" == *"--cpus 10 --memory 12g --memory-swap 12g "* && "$d" != *HQRC_QUINT_HEAP_MIB* && "$d" == *"--mount type=volume,src=heavy-queue-remote-check-cache-1,dst=/cache"* ]]; then
  echo "ok   dedicated host check container: --cpus 10 --memory 12g, its volume, no heap"
else echo "FAIL dedicated host check container"; echo "     ${d:0:600}"; fails=$((fails + 1)); fi

[ $fails = 0 ] && echo "all passed" || { echo "$fails failed"; exit 1; }

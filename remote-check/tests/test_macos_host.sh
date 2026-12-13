#!/bin/bash
# Tests of a host that runs Docker Desktop on macOS (Mac Studio): it has no /proc/meminfo and no
# flock(1). The free memory is the Docker Desktop VM's, read through a container, and the slot
# lock is perl's flock on the same open file. A fake docker stands in; the locks are real.
# Usage: bash remote-check/tests/test_macos_host.sh
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
fails=0

mkdir -p "$tmp/bin" "$tmp/home"
cat > "$tmp/bin/docker" <<'EOF'
#!/bin/bash
case "$1" in
  inspect|info) exit 0 ;;
  image) [ -z "${FAKE_NO_IMAGE:-}" ]; exit ;;
  exec) exit 1 ;;  # no container of that name is running yet when the run is admitted
  run)
    case " $* " in
      *" --entrypoint cat "*" /proc/meminfo "*)
        echo "meminfo $*" >> "$FAKE_LOG"
        [ -n "${FAKE_VM_KIB:-}" ] || exit 125
        printf 'MemTotal: 65724928 kB\nMemAvailable: %s kB\n' "$FAKE_VM_KIB"; exit 0 ;;
    esac
    echo "container $*" >> "$FAKE_LOG"; echo "heavy-queue-remote-check: exit 0" ;;
esac
exit 0
EOF
chmod +x "$tmp/bin/docker"

check() { # name ok_condition_rc
  if [ "$2" = 0 ]; then echo "ok   $1"; else echo "FAIL $1"; sed 's/^/     /' "$tmp/out" "$tmp/fake.log" | head -30; fails=$((fails + 1)); fi
}
entry() { # slots env... ; the host has no /proc/meminfo (HQRC_MEMINFO names a missing file)
  local slots=$1; shift
  : > "$tmp/fake.log"
  env PATH="$tmp/bin:$PATH" HOME="$tmp/home" FAKE_LOG="$tmp/fake.log" HQRC_MEMINFO="$tmp/no-such-meminfo" HQRC_HOST_MODE=dedicated "$@" \
    bash "$here/spark-entry.sh" "$slots" no 12 6 6 3600 heavy-queue-remote-check:test 4 6 -- https://github.com/example/repo b h </dev/null >"$tmp/out" 2>&1 9>&-
}

# --- Free memory: the Docker Desktop VM's, read in a container of the run's image ---
entry 2 FAKE_VM_KIB=41943040; rc=$?
[ "$rc" = 0 ] && grep -q 'MemAvailable 40GiB' "$tmp/out" && grep -q 'meminfo .*heavy-queue-remote-check:test' "$tmp/fake.log" \
  && grep -q '^container .*--memory 12g' "$tmp/fake.log"
check "no /proc/meminfo: the VM's MemAvailable (40 GiB) admits a 12 GiB run" $?
entry 2 FAKE_VM_KIB=16777216; rc=$?
[ "$rc" = 76 ] && grep -q 'MemAvailable 16GiB' "$tmp/out" && ! grep -q '^container ' "$tmp/fake.log"
check "no /proc/meminfo: the VM's 16 GiB < 12 + 6 refuses with rc=76" $?
entry 2; rc=$?
[ "$rc" = 76 ] && grep -q 'free memory' "$tmp/out" && ! grep -q '^container ' "$tmp/fake.log"
check "free memory that cannot be read refuses with rc=76, never admits" $?

# --- The slot lock without flock(1): a held slot is busy, a released one is taken ---
state="$tmp/home/.cache/heavy-queue-remote-check"; mkdir -p "$state"
exec 9>"$state/slot-1.lock"
perl -MFcntl=:flock -e 'open(my $f, ">&=", 9) or exit 1; flock($f, LOCK_EX | LOCK_NB) or exit 1'
check "a run that has ended leaves its slot free at once (its watcher's sleep does not hold the lock)" $?
entry 1 FAKE_VM_KIB=41943040; rc=$?
[ "$rc" = 75 ] && grep -q 'all 1 slots busy' "$tmp/out" && ! grep -q '^container ' "$tmp/fake.log"
check "slot 1 held by another process: rc=75" $?
entry 2 FAKE_VM_KIB=41943040; rc=$?
[ "$rc" = 0 ] && grep -q 'slot 2,' "$tmp/out"
check "slot 1 held: the run takes slot 2" $?
exec 9>&-
entry 1 FAKE_VM_KIB=41943040; rc=$?
[ "$rc" = 0 ] && grep -q 'slot 1,' "$tmp/out"
check "slot 1 released: the run takes it" $?

# --- The Mac's probe, run for real on a host without /proc/meminfo: the VM's free memory picks the host ---
cat > "$tmp/bin/heavy-queue" <<'EOF'
#!/bin/bash
[ "$1" = run ] || exit 2; shift
case "$1" in --kind|--priority) shift 2 ;; --exclusive) shift ;; esac
[ "$1" = -- ] && shift
exec "$@"
EOF
cat > "$tmp/bin/ssh" <<'EOF'
#!/bin/bash
host=""; for a in "$@"; do case "$a" in -o|-n) ;; *) [ -z "$host" ] && [ "${prev:-}" != -o ] && host=$a ;; esac; prev=$a; done
cmd="${*: -1}"
# busy: a Linux host whose slots are all taken. studio: the probe runs here, as on the host, with
# /proc/meminfo made missing where the test machine has one.
if [[ "$cmd" == awk* ]]; then
  echo "probe $host" >> "$FAKE_LOG"
  [ "$host" = busy ] && { echo 40; exit 0; }
  exec bash -c "${cmd/\/proc\/meminfo//no-such-meminfo}"
fi
cat > /dev/null
[ "$host" = busy ] && { echo "all 1 slots busy" >&2; exit 75; }
echo "ran $host" >> "$FAKE_LOG"; echo "heavy-queue-remote-check: exit 0"
EOF
chmod +x "$tmp/bin/heavy-queue" "$tmp/bin/ssh"
repo="$tmp/repo"
git init -q -b main "$repo"
mkdir -p "$repo/scripts" "$tmp/config"
printf '#!/bin/bash\necho "local check_pr"\n' > "$repo/scripts/check_pr.sh"
git -C "$repo" add -A && git -C "$repo" -c user.name=t -c user.email=t@t commit -qm base
git -C "$repo" remote add origin git@github.com:example/repo.git
git -C "$repo" update-ref refs/remotes/origin/main HEAD
echo 'studio 2 yes cpus=6 memory=12 mode=dedicated' > "$tmp/config/hosts"
mac() { # FAKE_VM_KIB or empty, env...
  local kib=$1; shift
  : > "$tmp/fake.log"
  (cd "$repo" && env PATH="$tmp/bin:$PATH" FAKE_LOG="$tmp/fake.log" FAKE_VM_KIB="$kib" HQRC_CONFIG_DIR="$tmp/config" HQRC_STATE_DIR="$tmp/state" \
    HQRC_QUEUE_DIR="$tmp/queue" FRAKTOR_CHECK_PR_LOG_DIR="$tmp/logs" HQRC_BUSY_WAIT_MAX_S=0 HQRC_NO_LOCAL_FALLBACK=1 "$@" \
    FRAKTOR_LOCAL_RUST_PAUSE_FILE="$tmp/no-pause.json" HQRC_LOCAL_MIN_FREE_GIB=0 bash "$here/heavy-queue-remote-check" --core-only) >"$tmp/out" 2>&1
}
mac 41943040; rc=$?
[ "$rc" = 0 ] && grep -q 'host=studio mem=40GiB' "$tmp/out" && grep -q '^ran studio' "$tmp/fake.log" \
  && grep -q "meminfo .*--pull never --network none .*$("$here/image-ref.sh" fraktor-rs)" "$tmp/fake.log"
check "the Mac reads the VM's 40 GiB through the run's image and runs there" $?
mac ""; rc=$?
[ "$rc" = 75 ] && grep -q 'studio:ssh' "$tmp/out" && ! grep -q '^ran' "$tmp/fake.log"
check "the image is there but the free memory cannot be read: skipped like a host that does not answer" $?
mac 41943040 FAKE_NO_IMAGE=1; rc=$?
[ "$rc" = 75 ] && grep -q 'studio:no-image' "$tmp/out" && ! grep -q '^ran' "$tmp/fake.log" && ! grep -q '^meminfo' "$tmp/fake.log"
check "no image of the run on the host (quint, lean): skipped as not a host for this run, no container started" $?
printf '%s\n' 'busy 1 yes mode=dedicated' 'studio 2 yes cpus=6 memory=12 mode=dedicated' > "$tmp/config/hosts"
mac 41943040 FAKE_NO_IMAGE=1 HQRC_BUSY_WAIT_MAX_S=3 HQRC_BUSY_BACKOFF_MIN_S=1 HQRC_BUSY_BACKOFF_MAX_S=1 HQRC_BUSY_JITTER_S=0; rc=$?
[ "$rc" = 75 ] && grep -q 'busy-wait' "$tmp/out" && grep -q 'every host busy after' "$tmp/out" && ! grep -q '^ran' "$tmp/fake.log"
check "a host without the run's image does not cancel the wait for the busy hosts" $?

[ $fails = 0 ] && echo "all passed" || { echo "$fails failed"; exit 1; }

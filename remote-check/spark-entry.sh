#!/bin/bash
# Runs on the Spark host for one check, sent over ssh by heavy-queue-remote-check
# (nothing is installed on the host). stdin is the git bundle; it goes straight
# into the container. Everything that keeps the host safe lives here, so it still
# holds when the ssh session from the Mac is cut:
#   - admission: at most <slots> containers of this tool on the host (flock),
#     and MemAvailable >= container memory + floor;
#   - a watcher that kills the container when MemAvailable drops below the floor;
#   - the container is removed when this script ends for any reason;
#   - a hard timeout on the container.
# Exit codes other than the container's: 75 busy, 76 low memory, 77 no image,
# 78 inference container not running, 79 stopped by the memory floor, 2 a bad HQRC_QUINT_HEAP_MIB.
# The host's options in the Mac's hosts file arrive as variables:
#   HQRC_HOST_MODE=dedicated  a host with no inference container: that check is skipped (any
#                             other value keeps it); the free memory checks stay
#   HQRC_QUINT_HEAP_MIB=<n>   given to the container, where heavy-queue-quint-verify's command
#                             reads it for Apalache's -Xmx
# Docker may be rootful (Spark) or rootless (the AMD host); see the kache ACL below. On Docker Desktop
# (Mac Studio) the host is macOS: the containers share the VM's memory, which only a container can
# read, and there is no flock(1), so the slot lock is perl's flock(2) on the same open file.
# Usage: spark-entry.sh <slots> <volume yes|no> <memory GiB> <floor GiB> <cpus>
#        <timeout s> <image> <jobs> <watch floor GiB> [--runner <repo key> <script>]
#        -- <inner.sh or runner script args...>
# The watch floor is the floor the watcher uses (the same as <floor> except in tests).
# Without --runner the container runs the image's inner.sh (fraktor-rs). With it, the
# container runs <script> (runner.sh, sent by the Mac) and the volume is the
# repository's own, heavy-queue-remote-check-cache-<repo key>-<slot>.
set -uo pipefail
slots=$1 volume=$2 mem=$3 floor=$4 cpus=$5 limit=$6 image=$7 jobs=$8 watch_floor=$9
shift 9
repo_key="" runner=""
if [ "${1:-}" = --runner ]; then
  repo_key=$2 runner=$3
  shift 3
fi
[ "${1:-}" = -- ] && shift
label=heavy-queue-remote-check
state=$HOME/.cache/heavy-queue-remote-check
mkdir -p "$state"

say() { echo "heavy-queue-remote-check[$(hostname -s)]: $*" >&2; }
meminfo() {
  cat "${HQRC_MEMINFO:-/proc/meminfo}" 2>/dev/null && return
  docker exec "$name" cat /proc/meminfo 2>/dev/null && return
  docker run --rm --pull never --network none --entrypoint cat "$image" /proc/meminfo 2>/dev/null
}
avail_gib() { meminfo | awk '/^MemAvailable/{printf "%d", $2/1048576}'; }
lock_nb() {
  if command -v flock >/dev/null 2>&1; then flock -n "$1"; return; fi
  perl -MFcntl=:flock -e 'open(my $f, ">&=", $ARGV[0]) or exit 1; flock($f, LOCK_EX | LOCK_NB) or exit 1' "$1"
}

heap_env=()
if [ -n "${HQRC_QUINT_HEAP_MIB:-}" ]; then
  [[ "$HQRC_QUINT_HEAP_MIB" =~ ^[1-9][0-9]{0,6}$ ]] || { say "HQRC_QUINT_HEAP_MIB='$HQRC_QUINT_HEAP_MIB' is not a number of MiB"; exit 2; }
  heap_env=(-e "HQRC_QUINT_HEAP_MIB=$HQRC_QUINT_HEAP_MIB")
fi
[ "${HQRC_HOST_MODE:-spark}" = dedicated ] || for inference in ${HQRC_INFERENCE:-spark-ds41f}; do
  if [ "$(docker inspect -f '{{.State.Running}}' "$inference" 2>/dev/null)" != true ]; then
    say "$inference is not running; not starting here"
    exit 78
  fi
done
docker image inspect "$image" >/dev/null 2>&1 || { say "image $image missing"; exit 77; }

slot=""
for i in $(seq 1 "$slots"); do
  exec {fd}>"$state/slot-$i.lock"
  if lock_nb "$fd"; then slot=$i; break; fi
  exec {fd}>&-
done
[ -n "$slot" ] || { say "all $slots slots busy"; exit 75; }
name=$label-slot$slot
# Holding the slot's lock, any container of that name is a leftover of ours.
docker rm -f "$name" >/dev/null 2>&1

a=$(avail_gib)
if ! [[ "$a" =~ ^[0-9]+$ ]]; then
  say "cannot read the free memory; not starting here"
  exit 76
fi
if [ "$a" -lt $((mem + floor)) ]; then
  say "MemAvailable ${a}GiB < ${mem}GiB + floor ${floor}GiB"
  exit 76
fi
say "slot $slot, MemAvailable ${a}GiB, container $name"

cleanup() { docker rm -f "$name" >/dev/null 2>&1; [ -n "${watch:-}" ] && kill "$watch" 2>/dev/null; }
trap cleanup EXIT
trap 'exit 129' HUP INT TERM PIPE

kache_is_disabled() {
  case "${HQRC_KACHE_DISABLED:-}" in
    1|true|TRUE) return 0 ;;
    *) return 1 ;;
  esac
}

volume_args=()
if [ "$volume" = yes ]; then
  cache=$label-cache-${repo_key:+$repo_key-}$slot
  docker volume inspect "$cache" >/dev/null 2>&1 \
    || docker volume create --label "$label=1" "$cache" >/dev/null
  volume_args=(--mount "type=volume,src=$cache,dst=/cache")
fi
kache_args=()
if [ -z "$runner" ]; then
  # fraktor-rs path only (other repos via --runner stay untouched)
  if kache_is_disabled; then
    kache_args+=(-e "KACHE_DISABLED=${HQRC_KACHE_DISABLED}")
  else
    hqrc_kache_dir="${HQRC_KACHE_LOCAL_DIR:-$HOME/.cache/fraktor-hqrc-kache}"
    mkdir -p "$hqrc_kache_dir"
    if command -v setfacl >/dev/null 2>&1; then
      host_uid="$(id -u)"
      # The image's runner is uid 1001. Under rootful Docker that is uid 1001 on the host too;
      # under rootless Docker the container's uid n (n >= 1) is the host's subordinate uid
      # <start> + n - 1, so the ACL names that one (uid 1001 there would leave the cache unwritable).
      runner_uid=1001
      # Read whole before matching: grep -q in a pipe can end before docker and fail under pipefail.
      security="$(docker info --format '{{range .SecurityOptions}}{{println .}}{{end}}' 2>/dev/null)"
      if [[ $'\n'"$security"$'\n' == *$'\n'name=rootless$'\n'* ]]; then
        sub_start="$(getsubids "$(id -un)" 2>/dev/null | awk 'NR == 1 { print $3 }')"
        [[ "$sub_start" =~ ^[0-9]+$ ]] || sub_start="$(awk -F: -v n="$(id -un)" -v u="$host_uid" '$1 == n || $1 == u { print $2; exit }' /etc/subuid 2>/dev/null)"
        if [[ "$sub_start" =~ ^[0-9]+$ ]]; then runner_uid=$((sub_start + 1000)); else say "rootless Docker without a subuid range for $(id -un); kache's cache stays in the container"; fi
      fi
      chmod 0770 "$hqrc_kache_dir" 2>/dev/null || true
      setfacl -m "u:${host_uid}:rwx,u:${runner_uid}:rwx,g::rwx,o::---,m::rwx" \
        -m "d:u:${host_uid}:rwx,d:u:${runner_uid}:rwx,d:g::rwx,d:o::---,d:m::rwx" \
        "$hqrc_kache_dir" 2>/dev/null || true
    fi
    kache_args+=(
      -v "${hqrc_kache_dir}:/var/cache/hqrc-kache:rw"
      -e "HQRC_KACHE_LOCAL_MOUNT=/var/cache/hqrc-kache"
    )
    kache_remote_dir="${HQRC_KACHE_REMOTE_DIR:-$HOME/.cache/fraktor-kache-remote}"
    if [ -d "$kache_remote_dir" ]; then
      # Read-only reference to CI remote cache (RW mount strictly forbidden)
      kache_args+=(
        -v "${kache_remote_dir}:/var/cache/kache-remote:ro"
        -e "KACHE_REMOTE_MOUNT=/var/cache/kache-remote"
        -e "KACHE_REMOTE_READONLY=1"
      )
    fi
  fi
fi
if [ -n "$runner" ]; then
  run_args=(bash -c "$runner" heavy-queue-remote-check-runner)
else
  run_args=(bash /usr/local/bin/heavy-queue-remote-check-inner)
fi

(
  # The watcher's sleep outlives a kill of this subshell; it must not keep the slot locked.
  exec {fd}>&-
  while sleep 10; do
    a=$(avail_gib)
    [[ "$a" =~ ^[0-9]+$ ]] || continue
    if [ "$a" -lt "$watch_floor" ]; then
      echo "floor" > "$state/slot-$slot.stopped"
      say "MemAvailable ${a}GiB < floor ${watch_floor}GiB; killing $name"
      docker kill "$name" >/dev/null 2>&1
      exit
    fi
  done
) &
watch=$!
rm -f "$state/slot-$slot.stopped"

docker run -i --rm --name "$name" --label "$label=1" \
  --cpus "$cpus" --memory "${mem}g" --memory-swap "${mem}g" --pids-limit 8192 \
  --cap-drop ALL --security-opt no-new-privileges \
  -e "HQRC_JOBS=$jobs" "${heap_env[@]+"${heap_env[@]}"}" "${volume_args[@]+"${volume_args[@]}"}" "${kache_args[@]+"${kache_args[@]}"}" \
  --entrypoint timeout "$image" --signal=KILL "$limit" "${run_args[@]}" "$@"
rc=$?
if [ -f "$state/slot-$slot.stopped" ]; then
  rm -f "$state/slot-$slot.stopped"
  exit 79
fi
exit "$rc"

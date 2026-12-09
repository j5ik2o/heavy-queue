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
# 78 inference container not running, 79 stopped by the memory floor.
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
avail_gib() { awk '/^MemAvailable/{printf "%d", $2/1048576}' "${HQRC_MEMINFO:-/proc/meminfo}"; }

for inference in ${HQRC_INFERENCE:-spark-ds41f}; do
  if [ "$(docker inspect -f '{{.State.Running}}' "$inference" 2>/dev/null)" != true ]; then
    say "$inference is not running; not starting here"
    exit 78
  fi
done
docker image inspect "$image" >/dev/null 2>&1 || { say "image $image missing"; exit 77; }

slot=""
for i in $(seq 1 "$slots"); do
  exec {fd}>"$state/slot-$i.lock"
  if flock -n "$fd"; then slot=$i; break; fi
  exec {fd}>&-
done
[ -n "$slot" ] || { say "all $slots slots busy"; exit 75; }
name=$label-slot$slot
# Holding the slot's lock, any container of that name is a leftover of ours.
docker rm -f "$name" >/dev/null 2>&1

a=$(avail_gib)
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
      chmod 0770 "$hqrc_kache_dir" 2>/dev/null || true
      setfacl -m "u:${host_uid}:rwx,u:1001:rwx,g::rwx,o::---,m::rwx" \
        -m "d:u:${host_uid}:rwx,d:u:1001:rwx,d:g::rwx,d:o::---,d:m::rwx" \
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
  while sleep 10; do
    a=$(avail_gib)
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
  -e "HQRC_JOBS=$jobs" "${volume_args[@]+"${volume_args[@]}"}" "${kache_args[@]+"${kache_args[@]}"}" \
  --entrypoint timeout "$image" --signal=KILL "$limit" "${run_args[@]}" "$@"
rc=$?
if [ -f "$state/slot-$slot.stopped" ]; then
  rm -f "$state/slot-$slot.stopped"
  exit 79
fi
exit "$rc"

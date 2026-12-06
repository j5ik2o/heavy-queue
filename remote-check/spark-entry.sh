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
#        <timeout s> <image> <jobs> <watch floor GiB> -- <inner.sh args...>
# The watch floor is the floor the watcher uses (the same as <floor> except in tests).
set -uo pipefail
slots=$1 volume=$2 mem=$3 floor=$4 cpus=$5 limit=$6 image=$7 jobs=$8 watch_floor=$9
shift 9
[ "${1:-}" = -- ] && shift
label=heavy-queue-remote-check
state=$HOME/.cache/heavy-queue-remote-check
mkdir -p "$state"

say() { echo "heavy-queue-remote-check[$(hostname -s)]: $*" >&2; }
avail_gib() { awk '/^MemAvailable/{printf "%d", $2/1048576}' /proc/meminfo; }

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

volume_args=()
if [ "$volume" = yes ]; then
  docker volume inspect "$label-cache-$slot" >/dev/null 2>&1 \
    || docker volume create --label "$label=1" "$label-cache-$slot" >/dev/null
  volume_args=(--mount "type=volume,src=$label-cache-$slot,dst=/cache")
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
  -e "HQRC_JOBS=$jobs" "${volume_args[@]}" \
  --entrypoint timeout "$image" --signal=KILL "$limit" bash /usr/local/bin/heavy-queue-remote-check-inner "$@"
rc=$?
if [ -f "$state/slot-$slot.stopped" ]; then
  rm -f "$state/slot-$slot.stopped"
  exit 79
fi
exit "$rc"

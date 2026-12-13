#!/usr/bin/env bash
# Watch the queue for the first hour after the cutover (元帥 msg_c490a8f5d712): every INTERVAL
# seconds, count the started tickets of each kind in the queue directory and read
# kern.num_files, as one line of a TSV; at the end, print the most of each kind at once, how many
# tickets of each kind started while it watched (by ticket name), and the highest kern.num_files.
# It keeps watching past the seconds until at least MIN_APALACHE apalache tickets have started
# (元帥 msg_6fb955dff955: at least 3). It reads files and sysctl only (no ps, no lsof) and changes nothing.
# Usage: scripts/watch-kinds.sh [seconds (3600)] [interval (5)] [MIN_APALACHE (0)] > watch.tsv
#   HEAVY_QUEUE_DIR picks the queue (default ~/.cache/fraktor-rs/check-pr-queue).
# Exit 1 when a kind ever had two started tickets at once.
set -uo pipefail
duration=${1:-3600} interval=${2:-5} min_apalache=${3:-0}
queue="${HEAVY_QUEUE_DIR:-$HOME/.cache/fraktor-rs/check-pr-queue}"
num_files() {
  if [ -r /proc/sys/fs/file-nr ]; then
    awk '{print $1}' /proc/sys/fs/file-nr
  else
    sysctl -n kern.num_files 2>/dev/null || echo -1
  fi
}
printf 'time\tlean\tapalache\tkern.num_files\n'
max_lean=0 max_apalache=0 max_files=0
seen_lean=" " seen_apalache=" "
end=$((SECONDS + duration))
while [ $SECONDS -lt "$end" ] || [ "$(wc -w <<< "$seen_apalache")" -lt "$min_apalache" ]; do
  lean=0 apalache=0
  for marker in "$queue"/*.ticket.started; do
    [ -e "$marker" ] || continue
    ticket=${marker%.started}
    case "$(cat "$ticket" 2>/dev/null)" in
      *'"kind": "lean"'*) lean=$((lean + 1)); [[ "$seen_lean" == *" ${ticket##*/} "* ]] || seen_lean="$seen_lean${ticket##*/} " ;;
      *'"kind": "apalache"'*) apalache=$((apalache + 1)); [[ "$seen_apalache" == *" ${ticket##*/} "* ]] || seen_apalache="$seen_apalache${ticket##*/} " ;;
    esac
  done
  files=$(num_files)
  printf '%s\t%s\t%s\t%s\n' "$(date +%FT%T%z)" "$lean" "$apalache" "$files"
  [ "$lean" -gt "$max_lean" ] && max_lean=$lean
  [ "$apalache" -gt "$max_apalache" ] && max_apalache=$apalache
  [ "$files" -gt "$max_files" ] && max_files=$files
  sleep "$interval"
done
echo "most at once: lean $max_lean, apalache $max_apalache; started while watched: lean $(wc -w <<< "$seen_lean"), apalache $(wc -w <<< "$seen_apalache"); highest kern.num_files $max_files" >&2
[ "$max_lean" -le 1 ] && [ "$max_apalache" -le 1 ]

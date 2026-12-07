#!/usr/bin/env bash
# Watch the queue for the first hour after the cutover (元帥 msg_c490a8f5d712): every INTERVAL
# seconds, count the started tickets of each kind in the queue directory and read
# kern.num_files, as one line of a TSV; at the end, print the most of each kind at once and the
# highest kern.num_files. It reads files and sysctl only (no ps, no lsof) and changes nothing.
# Usage: scripts/watch-kinds.sh [seconds (3600)] [interval (5)] > watch.tsv
#   HEAVY_QUEUE_DIR picks the queue (default ~/.cache/fraktor-rs/check-pr-queue).
# Exit 1 when a kind ever had two started tickets at once.
set -uo pipefail
duration=${1:-3600} interval=${2:-5}
queue="${HEAVY_QUEUE_DIR:-$HOME/.cache/fraktor-rs/check-pr-queue}"
num_files() { sysctl -n kern.num_files 2>/dev/null || echo -1; }
printf 'time\tlean\tapalache\tkern.num_files\n'
max_lean=0 max_apalache=0 max_files=0
end=$((SECONDS + duration))
while [ $SECONDS -lt "$end" ]; do
  lean=0 apalache=0
  for marker in "$queue"/*.ticket.started; do
    [ -e "$marker" ] || continue
    ticket=${marker%.started}
    case "$(cat "$ticket" 2>/dev/null)" in
      *'"kind": "lean"'*) lean=$((lean + 1)) ;;
      *'"kind": "apalache"'*) apalache=$((apalache + 1)) ;;
    esac
  done
  files=$(num_files)
  printf '%s\t%s\t%s\t%s\n' "$(date +%FT%T%z)" "$lean" "$apalache" "$files"
  [ "$lean" -gt "$max_lean" ] && max_lean=$lean
  [ "$apalache" -gt "$max_apalache" ] && max_apalache=$apalache
  [ "$files" -gt "$max_files" ] && max_files=$files
  sleep "$interval"
done
echo "most at once: lean $max_lean, apalache $max_apalache; highest kern.num_files $max_files" >&2
[ "$max_lean" -le 1 ] && [ "$max_apalache" -le 1 ]

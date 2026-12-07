#!/bin/bash
# Run inside one `heavy-queue run`: execute each spool/*.job as it appears, exit after IDLE seconds without one.
set -u
SPOOL=$(cd "${SPOOL:-$(dirname "$0")/../spool}" && pwd)
IDLE=${IDLE:-900}
last=$(date +%s)
echo "worker $$ started $(date)" >> "$SPOOL/worker.log"
while :; do
  job=$(ls "$SPOOL"/*.job 2>/dev/null | head -1)
  if [ -n "$job" ]; then
    name=${job%.job}
    mv "$job" "$name.running"
    bash "$name.running" > "$name.out" 2>&1
    echo $? > "$name.rc"
    last=$(date +%s)
  elif [ $(( $(date +%s) - last )) -ge "$IDLE" ]; then
    echo "worker $$ idle exit $(date)" >> "$SPOOL/worker.log"; exit 0
  else
    sleep 2
  fi
done

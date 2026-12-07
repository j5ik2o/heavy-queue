#!/bin/bash
# Submit a command to the slot worker and wait for it: scripts/job.sh <name> <command...>
set -u
SPOOL=$(cd "${SPOOL:-$(dirname "$0")/../spool}" && pwd)
name=$1; shift
rm -f "$SPOOL/$name".{out,rc,running}
printf '%s\n' "cd $(pwd)" "$*" > "$SPOOL/$name.job.tmp" && mv "$SPOOL/$name.job.tmp" "$SPOOL/$name.job"
while [ ! -f "$SPOOL/$name.rc" ]; do sleep 2; done
cat "$SPOOL/$name.out"; exit "$(cat "$SPOOL/$name.rc")"

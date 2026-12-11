#!/bin/bash
# Runs inside the throwaway container for a repository whose HEAD has
# .heavy-queue/remote-check.toml. The Mac sends this script with every run, so it
# is not part of any image, and fraktor-rs's image and inner.sh stay as they are.
# Reads a git bundle on stdin, rebuilds the caller's HEAD on top of the public
# repository, and runs the configured command in its top directory as
#   HQRC_LOCAL=1 bash -c "<command>" heavy-queue-remote-check [args...]
# which is how the Mac runs it when it falls back.
# Usage: runner.sh <clone-url> <base-sha> <head-sha> <command> [args...]
# The last line is the sentinel the Mac side reads:
#   heavy-queue-remote-check: exit <N>     the command ran and returned N
#   heavy-queue-remote-check: setup <why>  it never ran; the Mac side falls back
# A command that finds it cannot run in this image (heavy-queue-lean-verify, when the image's
# prebaked Lean is not the project's) writes why to $HQRC_SETUP_REASON_FILE: that is a setup line.
set -uo pipefail
url=$1 base=$2 head=$3 command=$4
shift 4
setup_failed() { echo "heavy-queue-remote-check: setup $1"; exit 90; }

t0=$(date +%s)
work=$HOME/work
mkdir -p "$work" || setup_failed mkdir
cat > "$work/head.bundle" || setup_failed read-bundle
git clone -q "$url" "$work/repo" || setup_failed clone
cd "$work/repo" || setup_failed cd
git cat-file -e "$base^{commit}" 2>/dev/null || git fetch -q origin "$base" || setup_failed fetch-base
git update-ref refs/remotes/origin/main "$base" || setup_failed update-ref
if [ "$head" != "$base" ]; then
  git fetch -q "$work/head.bundle" HEAD || setup_failed fetch-bundle
  [ "$(git rev-parse FETCH_HEAD)" = "$head" ] || setup_failed bundle-head-mismatch
fi
git -c advice.detachedHead=false checkout -q --detach "$head" || setup_failed checkout

# The volume belongs to this repository and one slot. The build output stays at the
# repository's own target/ (only its storage is the volume); CARGO_TARGET_DIR is
# never set, as fixtures that run cargo metadata inherit it (fraktor-rs #1491).
if [ -d /cache ] && [ -w /cache ]; then
  mkdir -p /cache/registry /cache/git /cache/target /cache/npm /cache/uv "$HOME/.cargo" || setup_failed cache
  size_gib=$(du -s --block-size=1G /cache/target 2>/dev/null | cut -f1)
  if [ "${size_gib:-0}" -gt "${HQRC_TARGET_CAP_GIB:-120}" ]; then
    echo "heavy-queue-remote-check: target ${size_gib}GiB > cap, cleared"
    rm -rf /cache/target && mkdir -p /cache/target
  fi
  rm -rf "$HOME/.cargo/registry" "$HOME/.cargo/git"
  ln -s /cache/registry "$HOME/.cargo/registry" && ln -s /cache/git "$HOME/.cargo/git" || setup_failed cache-link
  [ -e target ] || ln -s /cache/target target || setup_failed target-link
  export npm_config_cache=/cache/npm UV_CACHE_DIR=/cache/uv
fi
echo "heavy-queue-remote-check: head $(git rev-parse --short HEAD) base $(git rev-parse --short "$base") setup $(($(date +%s) - t0))s"

unset CARGO_TARGET_DIR
reason_file=$work/setup-reason
rm -f "$reason_file"
HQRC_LOCAL=1 HQRC_SETUP_REASON_FILE=$reason_file bash -c "$command" heavy-queue-remote-check "$@"
rc=$?
if [ -s "$reason_file" ]; then
  echo "heavy-queue-remote-check: setup $(head -n 1 "$reason_file")"
  exit 90
fi
oom=$(awk '$1=="oom_kill"{print $2}' /sys/fs/cgroup/memory.events 2>/dev/null)
if [ "${oom:-0}" != 0 ]; then
  echo "heavy-queue-remote-check: setup oom-kill-$oom"
  exit 91
fi
echo "heavy-queue-remote-check: exit $rc"
exit "$rc"

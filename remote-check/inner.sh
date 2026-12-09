#!/bin/bash
# Runs inside the throwaway container. Reads a git bundle on stdin, rebuilds the
# caller's HEAD on top of the public repository, and runs scripts/check_pr.sh.
# Usage: inner.sh <clone-url> <base-sha> <head-sha> [check_pr.sh args...]
# The last line is the sentinel the Mac side reads:
#   heavy-queue-remote-check: exit <N>     check_pr.sh ran and returned N
#   heavy-queue-remote-check: setup <why>  it never ran; the Mac side falls back
set -uo pipefail
url=$1 base=$2 head=$3
shift 3
setup_failed() { echo "heavy-queue-remote-check: setup $1"; exit 90; }

t0=$(date +%s)
work=$HOME/work
mkdir -p "$work" || setup_failed mkdir
cat > "$work/head.bundle" || setup_failed read-bundle
git clone -q "$url" "$work/repo" || setup_failed clone
cd "$work/repo" || setup_failed cd
git cat-file -e "$base^{commit}" 2>/dev/null || git fetch -q origin "$base" || setup_failed fetch-base
# check_pr.sh picks its scope from the merge-base with origin/main; use the caller's.
git update-ref refs/remotes/origin/main "$base" || setup_failed update-ref
if [ "$head" != "$base" ]; then
  git fetch -q "$work/head.bundle" HEAD || setup_failed fetch-bundle
  [ "$(git rev-parse FETCH_HEAD)" = "$head" ] || setup_failed bundle-head-mismatch
fi
git -c advice.detachedHead=false checkout -q --detach "$head" || setup_failed checkout
cp -a "$HOME/pekko-v2.0.0" pekko || setup_failed pekko

if [ -d /cache ] && [ -w /cache ]; then
  mkdir -p /cache/registry /cache/git /cache/target /cache/npm /cache/uv || setup_failed cache
  # One slot per volume; drop the build output once it outgrows the cap.
  size_gib=$(du -s --block-size=1G /cache/target 2>/dev/null | cut -f1)
  if [ "${size_gib:-0}" -gt "${HQRC_TARGET_CAP_GIB:-120}" ]; then
    echo "heavy-queue-remote-check: target ${size_gib}GiB > cap, cleared"
    rm -rf /cache/target && mkdir -p /cache/target
  fi
  rm -rf "$HOME/.cargo/registry" "$HOME/.cargo/git"
  ln -s /cache/registry "$HOME/.cargo/registry" && ln -s /cache/git "$HOME/.cargo/git" || setup_failed cache-link
  # The build output stays at the repository's own target/, as on the Mac, and only
  # its storage is the cache: CARGO_TARGET_DIR is inherited by the cargo metadata
  # that tests run in their fixtures, which then land inside that target directory
  # and are not scanned (fraktor-rs #1491; #1623 failed this way before).
  ln -s /cache/target target || setup_failed target-link
  export npm_config_cache=/cache/npm UV_CACHE_DIR=/cache/uv
fi
npm ci --no-audit --no-fund >/dev/null 2>&1 || setup_failed npm-ci
echo "heavy-queue-remote-check: head $(git rev-parse --short HEAD) base $(git rev-parse --short "$base") setup $(($(date +%s) - t0))s"

kache_is_disabled() {
  case "${KACHE_DISABLED:-}" in
    1|true|TRUE) return 0 ;;
    *) return 1 ;;
  esac
}

kache_bin="${HQRC_KACHE_BIN:-/usr/local/bin/kache}"
kache_engine_bin="${HQRC_KACHE_ENGINE_BIN:-/usr/local/bin/kache-engine}"
if ! kache_is_disabled && [ -x "$kache_bin" ] && [ -x "$kache_engine_bin" ]; then
  kache_local_dir="${HQRC_KACHE_LOCAL_MOUNT:-/tmp/kache-local}"
  if ! mkdir -p "$kache_local_dir" 2>/dev/null || [ ! -w "$kache_local_dir" ]; then
    kache_local_dir="/tmp/kache-local"
    mkdir -p "$kache_local_dir"
  fi
  kache_runtime_dir="${HQRC_KACHE_RUNTIME_DIR:-/tmp/kache-runtime}"
  kache_config_file="${HQRC_KACHE_CONFIG_FILE:-/tmp/kache-config.toml}"
  mkdir -p "$kache_runtime_dir"
  {
    printf '[cache]\n'
    printf 'local_store = "%s"\n' "$kache_local_dir"
    printf 'local_max_size = "30GiB"\n'
    printf 'runtime_dir = "%s"\n' "$kache_runtime_dir"
    if [ -n "${KACHE_REMOTE_MOUNT:-}" ] && [ -d "${KACHE_REMOTE_MOUNT}" ]; then
      printf 'remote_key_listing = false\n'
      printf 'remote_readonly = true\n'
      printf '\n[cache.remote]\n'
      printf 'type = "filesystem"\n'
      printf 'path = "%s"\n' "$KACHE_REMOTE_MOUNT"
      printf 'prefix = "artifacts"\n'
    fi
  } > "$kache_config_file"
  export KACHE_CONFIG="$kache_config_file"
  export KACHE_CACHE_DIR="$kache_local_dir"
  export KACHE_RUNTIME_DIR="$kache_runtime_dir"
  export RUSTC_WRAPPER="$kache_bin"
else
  unset RUSTC_WRAPPER
fi

# The container has no machine queue; check_pr.sh must not look for one.
# check_pr.sh (>= #2062) rejects FRAKTOR_CHECK_PR_QUEUED=1 without --core-only
# (it refuses to bypass the host entrypoint). The repo's own queue path also
# passes --core-only (scripts/check_pr.sh:177), so mirror it here.
unset CARGO_TARGET_DIR
core=()
case " $* " in *" --core-only "*) ;; *) core=(--core-only) ;; esac
FRAKTOR_CHECK_PR_QUEUED=1 FRAKTOR_JOBS="${HQRC_JOBS:-2}" bash scripts/check_pr.sh "${core[@]+"${core[@]}"}" "$@"
rc=$?
if [ -x "$kache_bin" ]; then
  "$kache_bin" daemon stop >/dev/null 2>&1 || true
fi
oom=$(awk '$1=="oom_kill"{print $2}' /sys/fs/cgroup/memory.events 2>/dev/null)
if [ "${oom:-0}" != 0 ]; then
  echo "heavy-queue-remote-check: setup oom-kill-$oom"
  exit 91
fi
echo "heavy-queue-remote-check: exit $rc"
exit "$rc"

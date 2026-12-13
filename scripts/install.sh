#!/usr/bin/env bash
# Install the decider and the client: ~/.local/bin/heavy-queue-decider, ~/.local/lib/heavy-queue/heavy_queue.py,
# ~/.local/bin/heavy-queue -> that client, and the resident service (LaunchAgent on macOS, systemd --user on Linux).
# HEAVY_QUEUE_LIB, HEAVY_QUEUE_BIN, HEAVY_QUEUE_AGENTS (macOS), and HEAVY_QUEUE_SYSTEMD_DIR (Linux) change the directories.
# --no-service (or --no-launchd / --no-systemd) only writes the unit/plist without starting or reloading it.
# The decider and client this replaces stay as a pair in $lib/prev for scripts/rollback.sh.
set -euo pipefail
unset CDPATH
root="$(cd "$(dirname "$0")/.." && pwd)"
os="${HEAVY_QUEUE_OS:-$(uname -s)}"
lib="${HEAVY_QUEUE_LIB:-$HOME/.local/lib/heavy-queue}"
bin="${HEAVY_QUEUE_BIN:-$HOME/.local/bin}"
start_service=true
case "$#:${1:-}" in
  0:) ;;
  1:--no-launchd|1:--no-systemd|1:--no-service) start_service=false ;;
  *) echo "usage: scripts/install.sh [--no-service|--no-launchd|--no-systemd]" >&2; exit 2 ;;
esac
case "$os" in
  Darwin)
    service_dir="${HEAVY_QUEUE_AGENTS:-$HOME/Library/LaunchAgents}"
    ;;
  Linux)
    service_dir="${HEAVY_QUEUE_SYSTEMD_DIR:-${HEAVY_QUEUE_AGENTS:-${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user}}"
    ;;
  *)
    echo "error: unsupported OS: $os (expected Darwin or Linux)" >&2
    exit 1
    ;;
esac
mkdir -p "$lib" "$bin" "$service_dir"
lib="$(cd "$lib" && pwd)"; bin="$(cd "$bin" && pwd)"; service_dir="$(cd "$service_dir" && pwd)"
decider="$root/target/release/heavy-queue-decider"
[ -x "$decider" ] || { echo "error: build first: cargo build --release" >&2; exit 1; }
prev="$lib/prev"
# Reinstalling the same build keeps the pair before it. The pair is moved in by one rename, so it is never half old.
if [ -f "$bin/heavy-queue-decider" ] && [ -f "$lib/heavy_queue.py" ] &&
   ! { cmp -s "$decider" "$bin/heavy-queue-decider" && cmp -s "$root/client/heavy_queue.py" "$lib/heavy_queue.py"; }; then
  rm -rf "$lib/.prev.tmp" && mkdir "$lib/.prev.tmp"
  cp -p "$bin/heavy-queue-decider" "$lib/heavy_queue.py" "$lib/.prev.tmp/"
  rm -rf "$prev" && mv "$lib/.prev.tmp" "$prev"
fi
# Each file is replaced by a rename, so a run that starts meanwhile reads whole files.
cp "$decider" "$bin/.heavy-queue-decider.tmp" && mv -f "$bin/.heavy-queue-decider.tmp" "$bin/heavy-queue-decider"
install -m 0755 "$root/client/heavy_queue.py" "$lib/.heavy_queue.py.tmp" && mv -f "$lib/.heavy_queue.py.tmp" "$lib/heavy_queue.py"
case "$os" in
  Darwin)
    service_file="$service_dir/local.heavy-queue.decider.plist"
    sed -e "s|@BIN@|$bin|g" -e "s|@HOME@|$HOME|g" "$root/launchd/local.heavy-queue.decider.plist.in" > "$service_file.tmp"
    if command -v plutil >/dev/null 2>&1; then
      plutil -lint "$service_file.tmp" >/dev/null
    fi
    mv -f "$service_file.tmp" "$service_file"
    # The resident decider starts before any run waits for it; an on-demand one gives way to it.
    if $start_service; then
      launchctl bootout "gui/$(id -u)/local.heavy-queue.decider" 2>/dev/null || true
      launchctl bootstrap "gui/$(id -u)" "$service_file"
    fi
    ;;
  Linux)
    service_file="$service_dir/heavy-queue-decider.service"
    shopt -u patsub_replacement 2>/dev/null || true
    systemd_bin="$bin"
    systemd_bin="${systemd_bin//\\/\\\\}"
    systemd_bin="${systemd_bin//\"/\\\"}"
    systemd_bin="${systemd_bin//%/%%}"
    tpl="$(cat "$root/systemd/heavy-queue-decider.service.in")"
    tpl="${tpl//@BIN@/$systemd_bin}"
    tpl="${tpl//@HOME@/$HOME}"
    printf '%s\n' "$tpl" > "$service_file.tmp"
    if [ ! -s "$service_file.tmp" ] || grep -q '@[A-Z_]*@' "$service_file.tmp"; then
      rm -f "$service_file.tmp"
      echo "error: generated systemd unit is invalid: $service_file" >&2
      exit 1
    fi
    mv -f "$service_file.tmp" "$service_file"
    if $start_service; then
      systemctl --user enable "$service_file"
      systemctl --user daemon-reload
      systemctl --user restart heavy-queue-decider.service
    fi
    ;;
esac
ln -sfn "$lib/heavy_queue.py" "$bin/.heavy-queue.tmp" && mv -f "$bin/.heavy-queue.tmp" "$bin/heavy-queue"
echo "heavy-queue: $bin/heavy-queue -> $lib/heavy_queue.py, decider $bin/heavy-queue-decider, service $service_file (loaded: $start_service)"

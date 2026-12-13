#!/bin/bash
# Installs heavy-queue-remote-check for the current user (Linux and macOS):
#   ~/.local/lib/heavy-queue-remote-check/  the scripts, the Dockerfile and images/
#   ~/.local/bin/heavy-queue-remote-check   a link to the entry
#   ~/.config/heavy-queue-remote-check/hosts and repos  written only when missing
# The version it replaces stays in ~/.local/lib/heavy-queue-remote-check.prev for rollback.sh.
# An image's tag is the hash of what goes into it (image-ref.sh), so a change of a
# Dockerfile or of inner.sh asks for `image.sh build` on the hosts.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
lib="$HOME/.local/lib/heavy-queue-remote-check"
config_dir="$HOME/.config/heavy-queue-remote-check"
command -v heavy-queue >/dev/null || { echo "heavy-queue is not installed" >&2; exit 1; }
if [ -d "$lib" ]; then
  rm -rf "$lib.prev" && cp -Rp "$lib" "$lib.prev"
fi
mkdir -p "$lib" "$HOME/.local/bin" "$config_dir"
install -m 0755 "$here/heavy-queue-remote-check" "$here/heavy-queue-quint-verify" "$here/heavy-queue-lean-verify" "$here/spark-entry.sh" "$here/inner.sh" "$here/runner.sh" \
  "$here/origin.sh" "$here/image.sh" "$here/image-ref.sh" "$lib/"
install -m 0644 "$here/Dockerfile" "$lib/"
rm -rf "$lib/images"
[ -d "$here/images" ] && cp -R "$here/images" "$lib/images"
ln -sfn "$lib/heavy-queue-remote-check" "$HOME/.local/bin/heavy-queue-remote-check"
ln -sfn "$lib/heavy-queue-quint-verify" "$HOME/.local/bin/heavy-queue-quint-verify"
ln -sfn "$lib/heavy-queue-lean-verify" "$HOME/.local/bin/heavy-queue-lean-verify"
if [ ! -s "$config_dir/hosts" ]; then
  cat > "$config_dir/hosts" <<'HOSTS'
# <ssh host> <slots> <keep a build volume: yes|no> [options...]
# options after the third column, for that host only (see remote-check/README.md):
#   cpus=<n> memory=<GiB> quint_memory=<GiB> quint_heap_mib=<n> lean_memory=<GiB>
#   mode=shared|dedicated inference=<container>
# Example:
# build-host-1 2 yes
# build-host-2 2 no mode=dedicated
HOSTS
fi
if [ ! -s "$config_dir/repos" ]; then
  cat > "$config_dir/repos" <<'REPOS'
# <owner/repo> <max concurrent runs on remote hosts>   (unlisted repos have no per-repo cap)
# Example:
# owner/repo 1
REPOS
fi
echo "installed: images $("$lib/image-ref.sh" --all | paste -sd ' ' -); hosts in $config_dir/hosts, limits in $config_dir/repos"
echo "next: edit $config_dir/hosts, then run $lib/image.sh build   (once per tag, on each host)"

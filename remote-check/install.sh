#!/bin/bash
# Installs heavy-queue-remote-check for this user on the Mac:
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
# <ssh host> <slots> <keep a build volume: yes|no>   (spark3 and spark4 run CI; never list them)
# options after the third column, for that host only (README): cpus= memory= quint_memory= quint_heap_mib= lean_memory= mode=spark|dedicated
spark2 2 yes
spark1 2 no
HOSTS
fi
if [ ! -s "$config_dir/repos" ]; then
  cat > "$config_dir/repos" <<'REPOS'
# <owner/repo> <most of its runs at once on Spark>   (a repository not listed has no limit of its own)
ideo-plus/fraktory 1
REPOS
fi
echo "installed: images $("$lib/image-ref.sh" --all | paste -sd ' ' -); hosts in $config_dir/hosts, limits in $config_dir/repos"
echo "next: $lib/image.sh build   (once per tag, on each host)"

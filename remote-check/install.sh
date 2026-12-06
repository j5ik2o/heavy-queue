#!/bin/bash
# Installs heavy-queue-remote-check for this user on the Mac:
#   ~/.local/lib/heavy-queue-remote-check/  the scripts, the Dockerfile and IMAGE_TAG
#   ~/.local/bin/heavy-queue-remote-check   a link to the entry
#   ~/.config/heavy-queue-remote-check/hosts  written only when missing
# The image tag is the hash of what goes into the image, so a change of the
# Dockerfile or inner.sh asks for `image.sh build` on the hosts.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
lib="$HOME/.local/lib/heavy-queue-remote-check"
config_dir="$HOME/.config/heavy-queue-remote-check"
command -v heavy-queue >/dev/null || { echo "heavy-queue is not installed" >&2; exit 1; }
mkdir -p "$lib" "$HOME/.local/bin" "$config_dir"
install -m 0755 "$here/heavy-queue-remote-check" "$here/spark-entry.sh" "$here/inner.sh" "$here/image.sh" "$lib/"
install -m 0644 "$here/Dockerfile" "$lib/"
cat "$here/Dockerfile" "$here/inner.sh" | shasum -a 256 | cut -c1-12 > "$lib/IMAGE_TAG"
ln -sfn "$lib/heavy-queue-remote-check" "$HOME/.local/bin/heavy-queue-remote-check"
if [ ! -s "$config_dir/hosts" ]; then
  cat > "$config_dir/hosts" <<'HOSTS'
# <ssh host> <slots> <keep a build volume: yes|no>   (spark3 and spark4 run CI; never list them)
spark2 2 yes
spark1 2 no
HOSTS
fi
echo "installed: image tag $(cat "$lib/IMAGE_TAG"); hosts in $config_dir/hosts"
echo "next: $lib/image.sh build   (once per tag, on each host)"

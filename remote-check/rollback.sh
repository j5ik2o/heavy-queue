#!/bin/bash
# Puts back the version install.sh replaced last (~/.local/lib/heavy-queue-remote-check.prev).
# The config (hosts, repos) stays: a version without repository settings ignores repos.
# Images stay on the hosts; `image.sh clean` of the restored version drops the ones it does not use.
set -euo pipefail
lib="$HOME/.local/lib/heavy-queue-remote-check"
[ -d "$lib.prev" ] || { echo "nothing to roll back to: $lib.prev is missing" >&2; exit 1; }
rm -rf "$lib.undone"
mv "$lib" "$lib.undone" && mv "$lib.prev" "$lib" && rm -rf "$lib.undone"
ln -sfn "$lib/heavy-queue-remote-check" "$HOME/.local/bin/heavy-queue-remote-check"
# A version from before heavy-queue-quint-verify has no such entry: drop its link.
if [ -x "$lib/heavy-queue-quint-verify" ]; then
  ln -sfn "$lib/heavy-queue-quint-verify" "$HOME/.local/bin/heavy-queue-quint-verify"
else
  rm -f "$HOME/.local/bin/heavy-queue-quint-verify"
fi
echo "rolled back: $lib is the version before the last install"

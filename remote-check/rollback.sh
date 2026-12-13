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
for bin in heavy-queue-quint-verify heavy-queue-lean-verify; do
  if [ -x "$lib/$bin" ]; then
    ln -sfn "$lib/$bin" "$HOME/.local/bin/$bin"
  else
    rm -f "$HOME/.local/bin/$bin"
  fi
done
echo "rolled back: $lib is the version before the last install"

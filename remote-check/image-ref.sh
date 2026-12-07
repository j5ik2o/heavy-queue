#!/bin/bash
# Prints the image reference for an image name, or every "<name> <reference>" with --all.
#   fraktor-rs  Dockerfile + inner.sh here, tagged by their hash (the tag fraktor-rs has always used)
#   <name>      images/<name>/Dockerfile here, tagged <name>-<hash of that Dockerfile>
# Exits 1 for a name this tool does not build, so a repository's setting can only pick these.
set -euo pipefail
here="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd -P)"
label=heavy-queue-remote-check

ref() {
  case "$1" in
    fraktor-rs) echo "$label:$(cat "$here/Dockerfile" "$here/inner.sh" | shasum -a 256 | cut -c1-12)" ;;
    *)
      [[ "$1" =~ ^[a-z0-9][a-z0-9-]*$ ]] && [ -f "$here/images/$1/Dockerfile" ] || return 1
      echo "$label:$1-$(shasum -a 256 < "$here/images/$1/Dockerfile" | cut -c1-12)" ;;
  esac
}

if [ "${1:-}" = --all ]; then
  echo "fraktor-rs $(ref fraktor-rs)"
  for d in "$here"/images/*/; do
    [ -f "$d/Dockerfile" ] || continue
    name="$(basename "$d")"
    r="$(ref "$name")" && echo "$name $r"
  done
else
  ref "${1:?usage: image-ref.sh <name> | --all}"
fi

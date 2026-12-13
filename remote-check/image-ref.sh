#!/bin/bash
# Prints the image reference for an image name, or every "<name> <reference>" with --all.
#   rust        Dockerfile + inner.sh here, tagged by their hash
#               (includes HQRC_EXTRA_APT_PACKAGES / HQRC_RUST_TARGETS when set)
#   <name>      images/<name>/Dockerfile here, tagged <name>-<hash of that Dockerfile>
# Exits 1 for a name this tool does not build, so a repository's setting can only pick these.
set -euo pipefail
here="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd -P)"
label=heavy-queue-remote-check

sha256_12() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum | cut -c1-12
  else
    shasum -a 256 | cut -c1-12
  fi
}

ref() {
  case "$1" in
    rust)
      if [ -n "${HQRC_EXTRA_APT_PACKAGES:-}" ] || [ -n "${HQRC_RUST_TARGETS:-}" ]; then
        echo "$label:$({ cat "$here/Dockerfile" "$here/inner.sh"; printf '\nEXTRA_APT_PACKAGES=%s\nRUST_TARGETS=%s\n' "${HQRC_EXTRA_APT_PACKAGES:-}" "${HQRC_RUST_TARGETS:-}"; } | sha256_12)"
      else
        echo "$label:$(cat "$here/Dockerfile" "$here/inner.sh" | sha256_12)"
      fi ;;
    *)
      [[ "$1" =~ ^[a-z0-9][a-z0-9-]*$ ]] && [ -f "$here/images/$1/Dockerfile" ] || return 1
      echo "$label:$1-$(sha256_12 < "$here/images/$1/Dockerfile")" ;;
  esac
}

if [ "${1:-}" = --all ]; then
  echo "rust $(ref rust)"
  for d in "$here"/images/*/; do
    [ -f "$d/Dockerfile" ] || continue
    name="$(basename "$d")"
    r="$(ref "$name")" && echo "$name $r"
  done
else
  ref "${1:?usage: image-ref.sh <name> | --all}"
fi

#!/usr/bin/env bash
# Link lean/vendor/ to an Aeneas installation whose Lean backend and Mathlib are already built:
# AENEAS_PILOT (default ~/lean-pilot-20261206) holds tools/aeneas/backends/lean and lean/.lake/packages.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
pilot="${AENEAS_PILOT:-$HOME/lean-pilot-20261206}"
mkdir -p "$root/lean/vendor"
ln -sfn "$pilot/tools/aeneas/backends/lean" "$root/lean/vendor/aeneas"
ln -sfn "$pilot/lean/.lake/packages" "$root/lean/vendor/packages"
echo "lean/vendor -> $pilot"

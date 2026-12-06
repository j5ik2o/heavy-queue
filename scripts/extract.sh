#!/bin/bash
# Translate src/decide.rs to lean/HeavyQueue/Decide.lean with the Aeneas pilot's Charon and Aeneas.
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
export PATH=$HOME/lean-pilot-20261206/tools/aeneas:$PATH
unset CARGO_TARGET_DIR
OUT=${OUT:-$ROOT/target/extract}
rm -rf "$OUT" && mkdir -p "$OUT"
cd "$ROOT"
charon cargo --preset aeneas --start-from 'heavy_queue::decide::may_start' --dest-file "$OUT/decide.llbc" -- --lib > "$OUT/charon.log" 2>&1 || { cat "$OUT/charon.log"; exit 1; }
aeneas -backend lean -all-computable -loops-to-rec -dest "$OUT" "$OUT/decide.llbc" > "$OUT/aeneas.log" 2>&1 || { cat "$OUT/aeneas.log"; exit 1; }
ls "$OUT"

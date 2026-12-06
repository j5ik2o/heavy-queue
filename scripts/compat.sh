#!/bin/bash
# Run the current Python copy's tests (oracle/check_pr_queue_test.py) against the new client and decider.
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
unset CARGO_TARGET_DIR
cargo build -q --release --bin heavy-queue-decider || exit 1
export HEAVY_QUEUE_UNDER_TEST=$ROOT/client/heavy_queue.py HEAVY_QUEUE_DECIDER=$ROOT/target/release/heavy-queue-decider
cd "$ROOT/oracle" && python3 -m unittest check_pr_queue_test "$@" 2>&1

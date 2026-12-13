#!/bin/bash
# Integration tests for nested invocation guard (Issue #8) across
# heavy-queue run, heavy-queue-remote-check, heavy-queue-quint-verify, and heavy-queue-lean-verify.
# All runs stay inside an isolated mktemp directory with slots=1.
# Usage: bash remote-check/tests/test_nested.sh
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
root="$(cd "$here/.." && pwd -P)"
decider="${HEAVY_QUEUE_DECIDER:-$root/target/release/heavy-queue-decider}"
[ -x "$decider" ] || { echo "FAIL: heavy-queue-decider not found at $decider (build release binary first)" >&2; exit 1; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
fails=0

# Isolate HOME completely so local fallback (which unsets HEAVY_QUEUE_DIR / HEAVY_QUEUE_CONFIG)
# never touches the real user's ~/.config or ~/.cache.
fake_home="$tmp/home"
mkdir -p "$fake_home/.config/heavy-queue" "$tmp/bin" "$tmp/config" "$tmp/state" "$tmp/queue" "$tmp/logs"
printf '1\n' > "$fake_home/.config/heavy-queue/slots"

# Real heavy-queue client wrapper in PATH.
cat > "$tmp/bin/heavy-queue" <<EOF
#!/bin/bash
exec python3 "$root/client/heavy_queue.py" "\$@"
EOF
chmod +x "$tmp/bin/heavy-queue"

# Fake ssh for remote-host tests.
cat > "$tmp/bin/ssh" <<'EOF'
#!/bin/bash
if [ "${1:-}" = -G ]; then
  exit 1
fi
cmd="${*: -1}"
if [[ "$cmd" == awk* ]]; then
  echo 32
  exit 0
fi
cat > /dev/null
echo "ssh-ran" >> "$FAKE_LOG"
case "${FAKE_SSH_MODE:-check}" in
  check)
    echo "heavy-queue-remote-check: exit 0"
    ;;
  quint)
    echo "heavy-queue-quint-verify: quint 0.35.0 (quint)"
    echo "[ok] No violation found (10ms)."
    echo "heavy-queue-remote-check: exit 0"
    ;;
  lean)
    echo "heavy-queue-lean-verify: lean 4.0.0 in lean, LEAN_NUM_THREADS=4"
    echo "Build completed successfully."
    echo "heavy-queue-lean-verify: lake build exit 0"
    echo "heavy-queue-remote-check: exit 0"
    ;;
esac
exit 0
EOF
chmod +x "$tmp/bin/ssh"

# Isolated git repository with remote-check.toml, a .qnt file, and a minimal Lean dir.
repo="$tmp/repo"
git init -q -b main "$repo"
mkdir -p "$repo/.heavy-queue" "$repo/specs" "$repo/lean"
cat > "$repo/.heavy-queue/remote-check.toml" <<'EOF'
command = "echo local-check-ran"
image = "rust"
EOF
printf 'module m {}\n' > "$repo/specs/m.qnt"
printf 'leanprover/lean4:v4.0.0\n' > "$repo/lean/lean-toolchain"
printf '{"packages":[]}\n' > "$repo/lean/lake-manifest.json"
git -C "$repo" add -A
git -C "$repo" -c user.name=t -c user.email=t@t commit -qm base
git -C "$repo" remote add origin git@github.com:example/nested-repo.git
git -C "$repo" update-ref refs/remotes/origin/main HEAD

run_env() {
  env -u HEAVY_QUEUE_SLOTS -u HEAVY_QUEUE_HELD -u HEAVY_QUEUE_ACTIVE -u HEAVY_QUEUE_TICKET_ID \
    -u FRAKTOR_CHECK_PR_SLOTS -u FRAKTOR_CHECK_PR_QUEUE_DIR \
    HOME="$fake_home" \
    PATH="$tmp/bin:$PATH" \
    HEAVY_QUEUE_DECIDER="$decider" \
    HQRC_CONFIG_DIR="$tmp/config" \
    HQRC_STATE_DIR="$tmp/state" \
    HQRC_QUEUE_DIR="$tmp/queue" \
    HQRC_LOG_DIR="$tmp/logs" \
    HQRC_LOCAL_PAUSE_FILE="" \
    HQRC_LOCAL_MIN_FREE_GIB=0 \
    FAKE_LOG="$tmp/fake.log" \
    "$@"
}

check_case() { # name want_rc cmd...
  local name=$1 want=$2; shift 2
  : > "$tmp/fake.log"
  local t0=$SECONDS out rc=0
  out="$(cd "$repo" && run_env "$@" 2>&1)" || rc=$?
  local wall=$((SECONDS - t0))
  local all="$out
$(cat "$tmp/fake.log")"
  local ok=1
  [ "$rc" -eq "$want" ] || ok=0
  for pat in "${EXPECT[@]}"; do
    if [[ "$pat" == !* ]]; then
      [[ "$all" != *"${pat#!}"* ]] || ok=0
    else
      [[ "$all" == *"$pat"* ]] || ok=0
    fi
  done
  if [ "$ok" = 1 ]; then
    echo "ok   $name (${wall}s)"
  else
    echo "FAIL $name (rc=$rc want $want, ${wall}s)"
    printf '%s\n' "$all" | sed 's/^/     /'
    fails=$((fails + 1))
  fi
}

# 1. Fail-first repro: heavy-queue run (slots=1) -> heavy-queue-remote-check (no hosts -> local fallback path)
rm -f "$tmp/config/hosts" "$tmp/config/repos"
EXPECT=("入れ子" "nohup heavy-queue-remote-check" "--allow-nested" "!local-check-ran")
check_case "nested heavy-queue-remote-check (local fallback path) fails immediately" 2 \
  heavy-queue run -- "$here/heavy-queue-remote-check"

# 2. Nested heavy-queue-remote-check with remote host configured still fails before ssh
printf 'host1 1 no\n' > "$tmp/config/hosts"
EXPECT=("入れ子" "nohup heavy-queue-remote-check" "--allow-nested" "!ssh-ran")
check_case "nested heavy-queue-remote-check (remote host configured) fails before ssh" 2 \
  heavy-queue run -- "$here/heavy-queue-remote-check"

# 3. --allow-nested permits local fallback inside heavy-queue run with slots=1 without deadlock
rm -f "$tmp/config/hosts"
EXPECT=("local-check-ran")
check_case "heavy-queue-remote-check --allow-nested succeeds on local fallback with slots=1" 0 \
  heavy-queue run -- "$here/heavy-queue-remote-check" --allow-nested

# 4. --allow-nested permits remote run (including per-repo gate) inside heavy-queue run
printf 'host1 1 no\n' > "$tmp/config/hosts"
printf 'example/nested-repo 1\n' > "$tmp/config/repos"
EXPECT=("ssh-ran" "!入れ子")
check_case "heavy-queue-remote-check --allow-nested succeeds remotely with per-repo gate" 0 \
  heavy-queue run -- "$here/heavy-queue-remote-check" --allow-nested

# 5. Non-nested heavy-queue-remote-check with per-repo gate works with real heavy-queue client
EXPECT=("ssh-ran" "!入れ子")
check_case "normal heavy-queue-remote-check with per-repo gate does not trip nested guard" 0 \
  "$here/heavy-queue-remote-check"

# 6. Nested heavy-queue-quint-verify fails immediately; --allow-nested succeeds remotely
EXPECT=("入れ子" "--allow-nested" "!ssh-ran")
check_case "nested heavy-queue-quint-verify fails immediately" 2 \
  heavy-queue run -- "$here/heavy-queue-quint-verify" -- specs/m.qnt

EXPECT=("ssh-ran" "ran on remote, exit 0")
check_case "heavy-queue-quint-verify --allow-nested succeeds" 0 \
  env FAKE_SSH_MODE=quint heavy-queue run -- "$here/heavy-queue-quint-verify" --allow-nested -- specs/m.qnt

# 7. Nested heavy-queue-lean-verify fails immediately; --allow-nested succeeds remotely
EXPECT=("入れ子" "--allow-nested" "!ssh-ran")
check_case "nested heavy-queue-lean-verify fails immediately" 2 \
  heavy-queue run -- "$here/heavy-queue-lean-verify" --dir lean -- Dummy

EXPECT=("ssh-ran" "ran on remote, exit 0")
check_case "heavy-queue-lean-verify --allow-nested succeeds" 0 \
  env FAKE_SSH_MODE=lean heavy-queue run -- "$here/heavy-queue-lean-verify" --allow-nested --dir lean -- Dummy

# 8. Stale HEAVY_QUEUE_ACTIVE=1 with a gone HEAVY_QUEUE_HELD ticket does not block independent runs
stale_ticket="$tmp/queue/00000000000000000001-99999.ticket"
EXPECT=("ssh-ran" "!入れ子")
check_case "stale HEAVY_QUEUE_ACTIVE with gone HEAVY_QUEUE_HELD does not block remote-check" 0 \
  env HEAVY_QUEUE_ACTIVE=1 HEAVY_QUEUE_HELD="$stale_ticket" HEAVY_QUEUE_TICKET_ID="00000000000000000001-99999.ticket" \
  "$here/heavy-queue-remote-check"

EXPECT=("ssh-ran" "ran on remote, exit 0")
check_case "stale HEAVY_QUEUE_ACTIVE with gone HEAVY_QUEUE_HELD does not block quint-verify" 0 \
  env FAKE_SSH_MODE=quint HEAVY_QUEUE_ACTIVE=1 HEAVY_QUEUE_HELD="$stale_ticket" HEAVY_QUEUE_TICKET_ID="00000000000000000001-99999.ticket" \
  "$here/heavy-queue-quint-verify" -- specs/m.qnt

EXPECT=("ssh-ran" "ran on remote, exit 0")
check_case "stale HEAVY_QUEUE_ACTIVE with gone HEAVY_QUEUE_HELD does not block lean-verify" 0 \
  env FAKE_SSH_MODE=lean HEAVY_QUEUE_ACTIVE=1 HEAVY_QUEUE_HELD="$stale_ticket" HEAVY_QUEUE_TICKET_ID="00000000000000000001-99999.ticket" \
  "$here/heavy-queue-lean-verify" --dir lean -- Dummy

[ "$fails" = 0 ] && echo "all passed" || exit 1

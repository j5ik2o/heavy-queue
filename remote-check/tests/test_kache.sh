#!/bin/bash
# Tests of kache two-tier separated cache, other-repo non-interference,
# KACHE_DISABLED kill-switch propagation, and inner.sh --core-only handling.
# Usage: bash remote-check/tests/test_kache.sh
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
fails=0

mkdir -p "$tmp/bin"
cat > "$tmp/bin/flock" <<'EOF'
#!/bin/bash
exit 0
EOF
cat > "$tmp/bin/docker" <<'EOF'
#!/bin/bash
case "$1" in
  inspect) echo "true"; exit 0 ;;
  image) exit 0 ;;
  rm) exit 0 ;;
  volume) exit 0 ;;
  run)
    printf '%s\n' "$@" > "$FAKE_DOCKER_ARGS"
    exit 0 ;;
esac
exit 0
EOF
cat > "$tmp/bin/npm" <<'EOF'
#!/bin/bash
exit 0
EOF
cat > "$tmp/bin/kache" <<'EOF'
#!/bin/bash
echo "kache $*" >> "$FAKE_KACHE_LOG"
exit 0
EOF
cat > "$tmp/bin/kache-engine" <<'EOF'
#!/bin/bash
exit 0
EOF
chmod +x "$tmp/bin/flock" "$tmp/bin/docker" "$tmp/bin/npm" "$tmp/bin/kache" "$tmp/bin/kache-engine"

meminfo="$tmp/meminfo"
printf 'MemAvailable:   33554432 kB\n' > "$meminfo"

assert_file() { # name file expected_patterns... (!pat = must not match)
  local name=$1 file=$2; shift 2
  local content ok=1
  content="$(cat "$file" 2>/dev/null || true)"
  for s in "$@"; do
    if [[ "$s" == !* ]]; then
      [[ "$content" != *"${s#!}"* ]] || ok=0
    else
      [[ "$content" == *"$s"* ]] || ok=0
    fi
  done
  if [ "$ok" = 1 ]; then
    echo "ok   $name"
  else
    echo "FAIL $name"
    printf '%s\n' "$content" | sed 's/^/     /'
    fails=$((fails + 1))
  fi
}

# --- 1. spark-entry.sh: fraktor-rs path (L1 RW + L2 RO when CI cache exists) ---
home1="$tmp/home1"
mkdir -p "$home1/.cache/fraktor-kache-remote"
args1="$tmp/docker1.args"
PATH="$tmp/bin:$PATH" HOME="$home1" HQRC_MEMINFO="$meminfo" FAKE_DOCKER_ARGS="$args1" HQRC_KACHE_DISABLED="" \
  bash "$here/spark-entry.sh" 1 no 6 6 8 3600 heavy-queue-remote-check:test 4 6 -- https://github.com/example/repo base head </dev/null >/dev/null 2>&1
assert_file "spark-entry fraktor-rs mounts L1 RW and L2 RO (never L2 RW)" "$args1" \
  "$home1/.cache/fraktor-hqrc-kache:/var/cache/hqrc-kache:rw" \
  "HQRC_KACHE_LOCAL_MOUNT=/var/cache/hqrc-kache" \
  "$home1/.cache/fraktor-kache-remote:/var/cache/kache-remote:ro" \
  "KACHE_REMOTE_MOUNT=/var/cache/kache-remote" \
  "KACHE_REMOTE_READONLY=1" \
  "!fraktor-kache-remote:/var/cache/kache-remote:rw" \
  "!KACHE_DISABLED="

# --- 2. spark-entry.sh: fraktor-rs path (L1 only when CI cache absent) ---
home2="$tmp/home2"
mkdir -p "$home2/.cache"
args2="$tmp/docker2.args"
PATH="$tmp/bin:$PATH" HOME="$home2" HQRC_MEMINFO="$meminfo" FAKE_DOCKER_ARGS="$args2" HQRC_KACHE_DISABLED="" \
  bash "$here/spark-entry.sh" 1 no 6 6 8 3600 heavy-queue-remote-check:test 4 6 -- https://github.com/example/repo base head </dev/null >/dev/null 2>&1
assert_file "spark-entry fraktor-rs mounts L1 only when CI cache absent" "$args2" \
  "$home2/.cache/fraktor-hqrc-kache:/var/cache/hqrc-kache:rw" \
  "HQRC_KACHE_LOCAL_MOUNT=/var/cache/hqrc-kache" \
  "!fraktor-kache-remote" \
  "!KACHE_REMOTE_MOUNT"

# --- 3. Negative control: other repo (--runner) gets zero kache mounts or env ---
args3="$tmp/docker3.args"
PATH="$tmp/bin:$PATH" HOME="$home1" HQRC_MEMINFO="$meminfo" FAKE_DOCKER_ARGS="$args3" HQRC_KACHE_DISABLED="" \
  bash "$here/spark-entry.sh" 1 no 6 6 8 3600 heavy-queue-remote-check:test 4 6 --runner ideo-plus.fraktory "echo runner" -- https://github.com/ideo-plus/fraktory base head "true" </dev/null >/dev/null 2>&1
assert_file "negative control: --runner (fraktory) has no kache mounts or env" "$args3" \
  "!fraktor-hqrc-kache" \
  "!fraktor-kache-remote" \
  "!HQRC_KACHE_" \
  "!KACHE_" \
  "!RUSTC_WRAPPER"

# --- 4. Negative control: KACHE_DISABLED=1 / true / TRUE in spark-entry.sh ---
for val in 1 true TRUE; do
  args_dis="$tmp/docker_dis_${val}.args"
  PATH="$tmp/bin:$PATH" HOME="$home1" HQRC_MEMINFO="$meminfo" FAKE_DOCKER_ARGS="$args_dis" HQRC_KACHE_DISABLED="$val" \
    bash "$here/spark-entry.sh" 1 no 6 6 8 3600 heavy-queue-remote-check:test 4 6 -- https://github.com/example/repo base head </dev/null >/dev/null 2>&1
  assert_file "negative control: spark-entry HQRC_KACHE_DISABLED=$val propagates and skips mounts" "$args_dis" \
    "KACHE_DISABLED=$val" \
    "!fraktor-hqrc-kache" \
    "!fraktor-kache-remote" \
    "!KACHE_REMOTE_MOUNT"
done

# --- 5. inner.sh tests (L1+L2 RO config, --core-only, daemon stop, kill switch) ---
repo="$tmp/repo"
git init -q -b main "$repo"
mkdir -p "$repo/scripts"
cat > "$repo/scripts/check_pr.sh" <<'EOF'
#!/bin/bash
echo "CHECK_PR_ARGS=$*"
echo "CHECK_PR_RUSTC_WRAPPER=${RUSTC_WRAPPER-unset}"
echo "CHECK_PR_KACHE_CONFIG=${KACHE_CONFIG-unset}"
echo "CHECK_PR_KACHE_CACHE_DIR=${KACHE_CACHE_DIR-unset}"
echo "CHECK_PR_KACHE_DISABLED=${KACHE_DISABLED-unset}"
if [ -n "${KACHE_CONFIG:-}" ] && [ -f "$KACHE_CONFIG" ]; then
  echo "---KACHE_CONFIG---"
  cat "$KACHE_CONFIG"
  echo "---END_KACHE_CONFIG---"
fi
exit 0
EOF
git -C "$repo" add -A && git -C "$repo" -c user.name=t -c user.email=t@t commit -qm base
base_sha="$(git -C "$repo" rev-parse HEAD)"
echo change > "$repo/a" && git -C "$repo" add a && git -C "$repo" -c user.name=t -c user.email=t@t commit -qm change
head_sha="$(git -C "$repo" rev-parse HEAD)"
public="$tmp/public.git"
git clone -q --bare "$repo" "$public"
git -C "$public" update-ref refs/heads/main "$base_sha"
bundle="$tmp/head.bundle"
git -C "$repo" bundle create -q "$bundle" HEAD~1..HEAD 2>/dev/null

run_inner() { # tag extra_env... -- inner_args...
  local tag=$1; shift
  local ih="$tmp/ihome-$tag"
  mkdir -p "$ih/pekko-v2.0.0"
  local klog="$tmp/kache-$tag.log"
  local kcfg="$tmp/kcfg-$tag.toml"
  local krun="$tmp/krun-$tag"
  : > "$klog"
  local env_args=()
  while [ $# -gt 0 ] && [ "$1" != -- ]; do
    env_args+=("$1"); shift
  done
  [ "${1:-}" = -- ] && shift
  env PATH="$tmp/bin:$PATH" HOME="$ih" FAKE_KACHE_LOG="$klog" \
    HQRC_KACHE_BIN="$tmp/bin/kache" HQRC_KACHE_ENGINE_BIN="$tmp/bin/kache-engine" \
    HQRC_KACHE_RUNTIME_DIR="$krun" HQRC_KACHE_CONFIG_FILE="$kcfg" \
    "${env_args[@]+"${env_args[@]}"}" \
    bash "$here/inner.sh" "$public" "$base_sha" "$head_sha" "$@" < "$bundle" > "$tmp/inner-$tag.out" 2>&1
}

l1_dir="$tmp/l1"
l2_dir="$tmp/l2"
mkdir -p "$l1_dir" "$l2_dir"

run_inner l1l2 "HQRC_KACHE_LOCAL_MOUNT=$l1_dir" "KACHE_REMOTE_MOUNT=$l2_dir" -- --all
assert_file "inner.sh enables kache with L1 RW + L2 RO, passes --core-only" "$tmp/inner-l1l2.out" \
  "CHECK_PR_ARGS=--core-only --all" \
  "CHECK_PR_RUSTC_WRAPPER=$tmp/bin/kache" \
  "local_store = \"$l1_dir\"" \
  'local_max_size = "30GiB"' \
  "remote_key_listing = false" \
  "remote_readonly = true" \
  'type = "filesystem"' \
  "path = \"$l2_dir\"" \
  'prefix = "artifacts"' \
  "heavy-queue-remote-check: exit 0"
assert_file "inner.sh stops kache daemon after check_pr.sh" "$tmp/kache-l1l2.log" "kache daemon stop"

run_inner core_dedup "HQRC_KACHE_LOCAL_MOUNT=$l1_dir" -- --core-only --all
assert_file "inner.sh does not duplicate --core-only" "$tmp/inner-core_dedup.out" \
  "CHECK_PR_ARGS=--core-only --all" \
  "!--core-only --core-only" \
  "![cache.remote]"

idx=0
for val in 1 true TRUE; do
  idx=$((idx + 1))
  run_inner "dis_${idx}" "KACHE_DISABLED=$val" "RUSTC_WRAPPER=/preexisting/wrapper" "HQRC_KACHE_LOCAL_MOUNT=$l1_dir" "KACHE_REMOTE_MOUNT=$l2_dir" --
  assert_file "negative control: inner.sh KACHE_DISABLED=$val unsets RUSTC_WRAPPER" "$tmp/inner-dis_${idx}.out" \
    "CHECK_PR_RUSTC_WRAPPER=unset" \
    "CHECK_PR_KACHE_CONFIG=unset" \
    "CHECK_PR_KACHE_DISABLED=$val" \
    "heavy-queue-remote-check: exit 0"
done

if [ "$fails" = 0 ]; then
  echo "all passed"
else
  echo "$fails failed"
  exit 1
fi

#!/bin/bash
# Tests for the rust-armv5te cross-testing image and EXTRA_APT_PACKAGES / RUST_TARGETS build args.
# Usage: bash remote-check/tests/test_armv5te_image.sh
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
fails=0

sha256_12() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum | cut -c1-12
  else
    shasum -a 256 | cut -c1-12
  fi
}

pass() { echo "ok   $1"; }
fail() { echo "FAIL $1"; [ -n "${2:-}" ] && echo "$2" | sed 's/^/     /'; fails=$((fails + 1)); }

armv5te_df="$here/images/rust-armv5te/Dockerfile"
base_df="$here/Dockerfile"

# 1. image-ref.sh resolves rust-armv5te and includes it in --all.
expected_armv5te="heavy-queue-remote-check:rust-armv5te-$(sha256_12 < "$armv5te_df")"
actual_armv5te="$("$here/image-ref.sh" rust-armv5te)"
if [ "$actual_armv5te" = "$expected_armv5te" ]; then
  pass "image-ref.sh rust-armv5te matches Dockerfile hash"
else
  fail "image-ref.sh rust-armv5te mismatch" "expected=$expected_armv5te actual=$actual_armv5te"
fi

all_refs="$("$here/image-ref.sh" --all)"
if [[ "$all_refs" == *"rust-armv5te $expected_armv5te"* ]]; then
  pass "image-ref.sh --all lists rust-armv5te"
else
  fail "image-ref.sh --all missing rust-armv5te" "$all_refs"
fi

# 2. image-ref.sh rust keeps default hash when unset and changes when build args are set.
default_rust="$("$here/image-ref.sh" rust)"
expected_default_rust="heavy-queue-remote-check:$(cat "$base_df" "$here/inner.sh" | sha256_12)"
if [ "$default_rust" = "$expected_default_rust" ]; then
  pass "image-ref.sh rust default hash unchanged"
else
  fail "image-ref.sh rust default hash changed" "expected=$expected_default_rust actual=$default_rust"
fi

custom_rust="$(HQRC_EXTRA_APT_PACKAGES="gcc-arm-linux-gnueabi qemu-user" HQRC_RUST_TARGETS="armv5te-unknown-linux-gnueabi" "$here/image-ref.sh" rust)"
if [ "$custom_rust" != "$default_rust" ] && [[ "$custom_rust" =~ ^heavy-queue-remote-check:[0-9a-f]{12}$ ]]; then
  pass "image-ref.sh rust hash incorporates HQRC_EXTRA_APT_PACKAGES and HQRC_RUST_TARGETS"
else
  fail "image-ref.sh rust custom hash invalid" "default=$default_rust custom=$custom_rust"
fi

# 3. Dockerfile configuration assertions.
base_content="$(cat "$base_df")"
if [[ "$base_content" == *'ARG EXTRA_APT_PACKAGES=""'* ]] \
  && [[ "$base_content" == *'ARG RUST_TARGETS=""'* ]] \
  && [[ "$base_content" == *'${EXTRA_APT_PACKAGES}'* ]] \
  && [[ "$base_content" != *'gcc-arm-linux-gnueabi'* ]] \
  && [[ "$base_content" != *'qemu-user'* ]]; then
  pass "default Dockerfile stays lean with generic EXTRA_APT_PACKAGES and RUST_TARGETS ARGs"
else
  fail "default Dockerfile missing generic ARGs or unexpectedly contains armv5te packages"
fi

armv5te_content="$(cat "$armv5te_df")"
for required in \
  'gcc-arm-linux-gnueabi' \
  'libc6-dev-armel-cross' \
  'qemu-user' \
  'ARG RUST_TARGETS="armv5te-unknown-linux-gnueabi"' \
  'CARGO_TARGET_ARMV5TE_UNKNOWN_LINUX_GNUEABI_LINKER=arm-linux-gnueabi-gcc' \
  'CARGO_TARGET_ARMV5TE_UNKNOWN_LINUX_GNUEABI_RUNNER=qemu-arm' \
  'QEMU_LD_PREFIX=/usr/arm-linux-gnueabi' \
  'rustup target list --installed | grep -qx "armv5te-unknown-linux-gnueabi"'
do
  if [[ "$armv5te_content" == *"$required"* ]]; then
    pass "rust-armv5te Dockerfile contains: $required"
  else
    fail "rust-armv5te Dockerfile missing: $required"
  fi
done

# 4. image.sh build passes --build-arg for rust when set and builds rust-armv5te cleanly.
mkdir -p "$tmp/bin" "$tmp/config"
echo 'host1 1 no' > "$tmp/config/hosts"
cat > "$tmp/bin/ssh" <<'EOF'
#!/bin/bash
exec bash -c "${*: -1}"
EOF
cat > "$tmp/bin/docker" <<'EOF'
#!/bin/bash
echo "docker $*" >> "$FAKE_LOG"
case "$1 $2" in
  "images --filter") printf '%s\n' $FAKE_IMAGES ;;
  "buildx build") for a in "$@"; do ctx=$a; done; echo "context $(cd "$ctx" && ls | tr '\n' ' ')" >> "$FAKE_LOG" ;;
esac
exit 0
EOF
chmod +x "$tmp/bin/"*

: > "$tmp/log"
PATH="$tmp/bin:$PATH" FAKE_LOG="$tmp/log" HQRC_CONFIG_DIR="$tmp/config" \
  HQRC_EXTRA_APT_PACKAGES="gcc-arm-linux-gnueabi qemu-user" \
  HQRC_RUST_TARGETS="armv5te-unknown-linux-gnueabi" \
  bash "$here/image.sh" build host1 > "$tmp/out" 2>&1
rc=$?
log="$(cat "$tmp/log" "$tmp/out")"
if [ "$rc" -eq 0 ] \
  && [[ "$log" == *"--build-arg EXTRA_APT_PACKAGES=gcc-arm-linux-gnueabi qemu-user --build-arg RUST_TARGETS=armv5te-unknown-linux-gnueabi -t $custom_rust"* ]] \
  && [[ "$log" == *"-t $expected_armv5te"* ]]; then
  pass "image.sh build passes EXTRA_APT_PACKAGES/RUST_TARGETS to rust and builds rust-armv5te"
else
  fail "image.sh build with custom args failed" "rc=$rc"$'\n'"$log"
fi

# 5. image.sh clean with custom build args keeps both the custom and default rust tags.
: > "$tmp/log"
PATH="$tmp/bin:$PATH" FAKE_LOG="$tmp/log" HQRC_CONFIG_DIR="$tmp/config" \
  FAKE_IMAGES="$default_rust $custom_rust $expected_armv5te heavy-queue-remote-check:stale" \
  HQRC_EXTRA_APT_PACKAGES="gcc-arm-linux-gnueabi qemu-user" \
  HQRC_RUST_TARGETS="armv5te-unknown-linux-gnueabi" \
  bash "$here/image.sh" clean host1 > "$tmp/out" 2>&1
rc=$?
log="$(cat "$tmp/log" "$tmp/out")"
if [ "$rc" -eq 0 ] \
  && [[ "$log" == *"docker rmi heavy-queue-remote-check:stale"* ]] \
  && [[ "$log" != *"docker rmi $default_rust"* ]] \
  && [[ "$log" != *"docker rmi $custom_rust"* ]] \
  && [[ "$log" != *"docker rmi $expected_armv5te"* ]]; then
  pass "image.sh clean with custom build args keeps both default and custom rust tags"
else
  fail "image.sh clean with custom build args failed" "rc=$rc"$'\n'"$log"
fi

# 6. image.sh rejects shell metacharacters in HQRC_EXTRA_APT_PACKAGES / HQRC_RUST_TARGETS.
if PATH="$tmp/bin:$PATH" HQRC_CONFIG_DIR="$tmp/config" \
  HQRC_EXTRA_APT_PACKAGES='qemu-user;rm -rf /' \
  bash "$here/image.sh" build host1 >/dev/null 2>&1; then
  fail "image.sh accepted invalid HQRC_EXTRA_APT_PACKAGES"
else
  pass "image.sh rejects invalid HQRC_EXTRA_APT_PACKAGES"
fi

if PATH="$tmp/bin:$PATH" HQRC_CONFIG_DIR="$tmp/config" \
  HQRC_EXTRA_APT_PACKAGES='qemu-user\n' \
  bash "$here/image.sh" build host1 >/dev/null 2>&1; then
  fail "image.sh accepted backslash in HQRC_EXTRA_APT_PACKAGES"
else
  pass "image.sh rejects backslash in HQRC_EXTRA_APT_PACKAGES"
fi

if PATH="$tmp/bin:$PATH" HQRC_CONFIG_DIR="$tmp/config" \
  HQRC_RUST_TARGETS='armv5te$(id)' \
  bash "$here/image.sh" build host1 >/dev/null 2>&1; then
  fail "image.sh accepted invalid HQRC_RUST_TARGETS"
else
  pass "image.sh rejects invalid HQRC_RUST_TARGETS"
fi

[ $fails = 0 ] && echo "all passed" || { echo "$fails failed"; exit 1; }

#!/bin/bash
# image.sh against a fake ssh that runs the host's script here, with a fake docker.
# Usage: bash remote-check/tests/test_image.sh
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
fails=0

copy="$tmp/remote-check"; cp -R "$here" "$copy"
mkdir -p "$copy/images/demo"; echo 'FROM scratch' > "$copy/images/demo/Dockerfile"
mkdir -p "$tmp/bin" "$tmp/config"; echo 'spark9 1 no' > "$tmp/config/hosts"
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
  "volume ls") printf '%s\n' $FAKE_VOLUMES ;;
  "volume rm") [[ " $FAKE_IN_USE " == *" $3 "* ]] && exit 1 ;;
esac
exit 0
EOF
chmod +x "$tmp/bin/"*

fraktor="$("$copy/image-ref.sh" fraktor-rs)" demo="$("$copy/image-ref.sh" demo)"
run() { # action: runs image.sh, the log of docker calls in $log
  : > "$tmp/log"
  PATH="$tmp/bin:$PATH" FAKE_LOG="$tmp/log" HQRC_CONFIG_DIR="$tmp/config" bash "$copy/image.sh" "$1" > "$tmp/out" 2>&1
  log="$(cat "$tmp/log" "$tmp/out")"
}
expect() { # name pattern... (a leading ! means absent)
  local name=$1 ok=1; shift
  for s in "$@"; do
    if [[ "$s" == !* ]]; then [[ "$log" != *"${s#!}"* ]] || ok=0; else [[ "$log" == *"$s"* ]] || ok=0; fi
  done
  if [ $ok = 1 ]; then echo "ok   $name"; else echo "FAIL $name"; echo "$log" | sed 's/^/     /'; fails=$((fails + 1)); fi
}

fraktor_hash="$(cat "$here/Dockerfile" "$here/inner.sh" | if command -v sha256sum >/dev/null 2>&1; then sha256sum; else shasum -a 256; fi | cut -c1-12)"
[ "$fraktor" = "heavy-queue-remote-check:$fraktor_hash" ] \
  && echo "ok   fraktor-rs keeps the tag of Dockerfile + inner.sh" || { echo "FAIL fraktor-rs tag $fraktor"; fails=$((fails + 1)); }

run build
expect "build makes every image in the named builder" \
  "-t $fraktor" "context Dockerfile inner.sh" "-t $demo" "context Dockerfile " "--builder heavy-queue-remote-check"

export FAKE_IMAGES="$fraktor $demo heavy-queue-remote-check:old heavy-queue-remote-check:demo-0000"
run clean
expect "clean keeps every current image and only the old cache" \
  "docker rmi heavy-queue-remote-check:old" "docker rmi heavy-queue-remote-check:demo-0000" \
  "!docker rmi $fraktor" "!docker rmi $demo" "buildx prune --builder heavy-queue-remote-check -af --filter until=168h" \
  "!volume rm"

export FAKE_VOLUMES="heavy-queue-remote-check-cache-1 heavy-queue-remote-check-cache-example.other-1" \
  FAKE_IN_USE="heavy-queue-remote-check-cache-1"
run cache-reset
expect "cache-reset removes the volumes not in use" "removed heavy-queue-remote-check-cache-example.other-1" \
  "kept heavy-queue-remote-check-cache-1 (in use)" "!rmi" "!prune"

# Each Dockerfile builds on Spark (arm64) and on the AMD host (amd64): every download that names an
# architecture sits in an arm of `case "$(dpkg --print-architecture)"`, the arm64 pins are the ones
# Spark has always used, and any other architecture stops the build.
for f in Dockerfile images/quint/Dockerfile; do
  d="$(cat "$here/$f")"
  ok=1
  [[ "$d" == *'case "$(dpkg --print-architecture)" in'* ]] || ok=0
  [[ "$d" == *'arm64)'* && "$d" == *'amd64)'* ]] || ok=0
  [[ "$d" == *'*) echo "unsupported architecture'*'exit 1'* ]] || ok=0
  # Outside the case arms, no line but a comment names an architecture.
  outside="$(awk '/case "\$\(dpkg --print-architecture\)" in/ { c = 1 } c && /esac/ { c = 0; next } !c && !/^#/' "$here/$f" | grep -nE 'arm64|aarch64|x64|x86_64|amd64')" && ok=0
  if [ $ok = 1 ]; then echo "ok   $f picks its downloads by architecture (arm64, amd64, else stop)"
  else echo "FAIL $f picks its downloads by architecture"; echo "$outside" | sed 's/^/     /'; fails=$((fails + 1)); fi
done
d="$(cat "$here/Dockerfile")"
for pin in KACHE_SHA256_ARM64=183f6c69006fe37741bd0c2deb56747815349f7760695262dbca71b1bb83de93 \
    KACHE_SHA256_AMD64=af8c4f205bde66cf650efd35d9d912f9d631e3a19cbe410850600186cb9d00f1 \
    RUSTUP_INIT_SHA256_ARM64=9f608c142e0e38a78957d0661ba1dfaf0b6fb37184cfaa4b9a0aa57af6184282 \
    RUSTUP_INIT_SHA256_AMD64=b1c8cb14e30889e7e2999e6b69e62d9e9b9ffc0f4df8180564d306d9680e6c55; do
  if [[ "$d" == *"ARG $pin"* ]]; then echo "ok   Dockerfile pins ${pin%%=*}"; else echo "FAIL Dockerfile pins $pin"; fails=$((fails + 1)); fi
done

[ $fails = 0 ] && echo "all passed" || { echo "$fails failed"; exit 1; }

# Throwaway Rust container with armv5te-unknown-linux-gnueabi cross-compilation
# and qemu-user execution support for heavy-queue-remote-check.
# Supports arm64 and amd64: architecture-specific downloads are selected via
# `dpkg --print-architecture`, and any other architecture stops the build.
# Nothing secret is built in. Bump versions by editing the ARGs below.
FROM ubuntu:24.04@sha256:168a88cc61bdd95c8f871e3903d4e0a525e340c2b28a70dadd6d1503ecc7c391
ARG RUSTUP_VERSION=1.29.3
ARG RUSTUP_INIT_SHA256_ARM64=9f608c142e0e38a78957d0661ba1dfaf0b6fb37184cfaa4b9a0aa57af6184282
ARG RUSTUP_INIT_SHA256_AMD64=b1c8cb14e30889e7e2999e6b69e62d9e9b9ffc0f4df8180564d306d9680e6c55
ARG RUST_STABLE=1.100.1
ARG RUST_TARGETS="armv5te-unknown-linux-gnueabi"
ARG EXTRA_APT_PACKAGES=""
ENV DEBIAN_FRONTEND=noninteractive LANG=C.UTF-8
# /etc/heavy-queue-remote-check-arch keeps the picks for the rustup step that runs as runner.
RUN case "$(dpkg --print-architecture)" in \
      arm64) printf '%s\n' "triple=aarch64 rustup_sha=${RUSTUP_INIT_SHA256_ARM64}" ;; \
      amd64) printf '%s\n' "triple=x86_64 rustup_sha=${RUSTUP_INIT_SHA256_AMD64}" ;; \
      *) echo "unsupported architecture $(dpkg --print-architecture)" >&2; exit 1 ;; \
    esac > /etc/heavy-queue-remote-check-arch
RUN apt-get update && apt-get install -y --no-install-recommends \
      ca-certificates curl git jq unzip xz-utils zstd zip file \
      build-essential pkg-config libssl-dev python3 python3-venv \
      gcc-arm-linux-gnueabi libc6-dev-armel-cross qemu-user \
      ${EXTRA_APT_PACKAGES} \
 && rm -rf /var/lib/apt/lists/* \
 && arm-linux-gnueabi-gcc --version \
 && qemu-arm --version
RUN useradd -m -s /bin/bash runner && mkdir -p /cache && chown runner:runner /cache
USER runner
ENV HOME=/home/runner USER=runner LOGNAME=runner PATH=/home/runner/.cargo/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
    RUSTUP_AUTO_INSTALL=0 RUSTUP_TOOLCHAIN=${RUST_STABLE} \
    CARGO_TARGET_ARMV5TE_UNKNOWN_LINUX_GNUEABI_LINKER=arm-linux-gnueabi-gcc \
    CARGO_TARGET_ARMV5TE_UNKNOWN_LINUX_GNUEABI_RUNNER=qemu-arm \
    QEMU_LD_PREFIX=/usr/arm-linux-gnueabi
# RUSTUP_TOOLCHAIN overrides the repository's rust-toolchain.toml so every run uses
# the release pinned here and no toolchain is downloaded at runtime.
RUN . /etc/heavy-queue-remote-check-arch \
 && curl -fsSL -o /tmp/rustup-init https://static.rust-lang.org/rustup/archive/${RUSTUP_VERSION}/${triple}-unknown-linux-gnu/rustup-init \
 && echo "${rustup_sha}  /tmp/rustup-init" | sha256sum -c - \
 && chmod +x /tmp/rustup-init && /tmp/rustup-init -y --no-update-default-toolchain --profile minimal --default-toolchain ${RUST_STABLE} -c clippy,rustfmt \
 && if [ -n "${RUST_TARGETS}" ]; then rustup target add ${RUST_TARGETS}; fi \
 && rm /tmp/rustup-init \
 && rustc --version | grep -q "^rustc ${RUST_STABLE} " && cargo clippy --version && cargo fmt --version \
 && rustup target list --installed | grep -qx "armv5te-unknown-linux-gnueabi"
WORKDIR /home/runner

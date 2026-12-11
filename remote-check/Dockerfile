# Throwaway container for fraktor-rs's scripts/check_pr.sh (heavy-queue-remote-check).
# The base, the Rust toolchain and its pins follow ideo-plus/actions-runner's
# image (the runner of the PR's CI check), plus what that job installs per run
# (node, uv) and what check_pr.sh reads locally (the thumbv7em target, Pekko
# v2.0.0's source). Nothing secret is built in. A bump is an edit of the ARGs.
# It builds on Spark (arm64) and on the AMD host (amd64): the downloads that name an
# architecture are picked by `dpkg --print-architecture`, and any other one stops the build.
FROM ubuntu:24.04@sha256:168a88cc61bdd95c8f871e3903d4e0a525e340c2b28a70dadd6d1503ecc7c391
ARG RUSTUP_VERSION=1.29.3
ARG RUSTUP_INIT_SHA256_ARM64=9f608c142e0e38a78957d0661ba1dfaf0b6fb37184cfaa4b9a0aa57af6184282
ARG RUSTUP_INIT_SHA256_AMD64=b1c8cb14e30889e7e2999e6b69e62d9e9b9ffc0f4df8180564d306d9680e6c55
ARG RUST_STABLE=1.100.1
ARG NODE_VERSION=22.12.0
ARG UV_VERSION=0.8.0
ARG PEKKO_COMMIT=9fbd2283b1cf701c90a1223bf621942c191db61f
ARG KACHE_VERSION=2.5.1
ARG KACHE_SHA256_ARM64=183f6c69006fe37741bd0c2deb56747815349f7760695262dbca71b1bb83de93
ARG KACHE_SHA256_AMD64=af8c4f205bde66cf650efd35d9d912f9d631e3a19cbe410850600186cb9d00f1
ENV DEBIAN_FRONTEND=noninteractive LANG=C.UTF-8
# /etc/heavy-queue-remote-check-arch keeps the picks for the rustup step that runs as runner.
RUN case "$(dpkg --print-architecture)" in \
      arm64) printf '%s\n' "node=arm64 triple=aarch64 kache_sha=${KACHE_SHA256_ARM64} rustup_sha=${RUSTUP_INIT_SHA256_ARM64}" ;; \
      amd64) printf '%s\n' "node=x64 triple=x86_64 kache_sha=${KACHE_SHA256_AMD64} rustup_sha=${RUSTUP_INIT_SHA256_AMD64}" ;; \
      *) echo "unsupported architecture $(dpkg --print-architecture)" >&2; exit 1 ;; \
    esac > /etc/heavy-queue-remote-check-arch
RUN . /etc/heavy-queue-remote-check-arch \
 && apt-get update && apt-get install -y --no-install-recommends \
      ca-certificates curl git jq unzip xz-utils zstd zip file \
      build-essential pkg-config libssl-dev python3 python3-venv \
 && rm -rf /var/lib/apt/lists/* \
 && curl -fsSL https://nodejs.org/dist/v${NODE_VERSION}/node-v${NODE_VERSION}-linux-${node}.tar.xz | tar xJ -C /usr/local --strip-components=1 \
 && curl -fsSL https://github.com/astral-sh/uv/releases/download/${UV_VERSION}/uv-${triple}-unknown-linux-gnu.tar.gz | tar xz -C /usr/local/bin --strip-components=1 \
 && curl -fsSL -o /tmp/kache.tar.gz \
      "https://github.com/kunobi-ninja/kache/releases/download/v${KACHE_VERSION}/kache-${triple}-unknown-linux-musl.tar.gz" \
 && echo "${kache_sha}  /tmp/kache.tar.gz" | sha256sum -c - \
 && tar -xzf /tmp/kache.tar.gz -C /usr/local/bin kache kache-engine \
 && chmod 0755 /usr/local/bin/kache /usr/local/bin/kache-engine \
 && rm /tmp/kache.tar.gz \
 && /usr/local/bin/kache --version && /usr/local/bin/kache-engine --version \
 && node --version && uv --version
RUN useradd -m -s /bin/bash runner && mkdir -p /cache && chown runner:runner /cache
USER runner
ENV HOME=/home/runner USER=runner LOGNAME=runner PATH=/home/runner/.cargo/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
    RUSTUP_AUTO_INSTALL=0 RUSTUP_TOOLCHAIN=${RUST_STABLE}
# RUSTUP_TOOLCHAIN overrides the repository's rust-toolchain.toml (`channel =
# "stable"`), so every run uses the release pinned here and no other is fetched.
RUN . /etc/heavy-queue-remote-check-arch \
 && curl -fsSL -o /tmp/rustup-init https://static.rust-lang.org/rustup/archive/${RUSTUP_VERSION}/${triple}-unknown-linux-gnu/rustup-init \
 && echo "${rustup_sha}  /tmp/rustup-init" | sha256sum -c - \
 && chmod +x /tmp/rustup-init && /tmp/rustup-init -y --no-update-default-toolchain --profile minimal --default-toolchain ${RUST_STABLE} -c clippy,rustfmt -t thumbv7em-none-eabihf \
 && rm /tmp/rustup-init \
 && rustc --version | grep -q "^rustc ${RUST_STABLE} " && cargo clippy --version && cargo fmt --version \
 && git clone -q --depth 1 --branch v2.0.0 https://github.com/apache/pekko /home/runner/pekko-v2.0.0 \
 && test "$(git -C /home/runner/pekko-v2.0.0 rev-parse HEAD)" = "${PEKKO_COMMIT}"
COPY inner.sh /usr/local/bin/heavy-queue-remote-check-inner
WORKDIR /home/runner

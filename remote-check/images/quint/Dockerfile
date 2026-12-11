# Throwaway container for `quint verify` (heavy-queue-quint-verify). Quint and Apalache are
# the versions fraktor-rs's CI pins (.github/workflows/quint-verify.yml: quint-version,
# apalache-version), fetched at build time so a run needs no download: the build runs one
# `quint verify` that unpacks that Apalache into ~/.quint, and one that finds a violation, for which
# quint fetches its Rust evaluator to print the trace. Apalache 0.62 needs Java 21. A bump is an edit of the ARGs and
# of APALACHE_VERSION in heavy-queue-quint-verify. Nothing secret is built in. It builds on Spark (arm64)
# and on the AMD host (amd64): node is picked by `dpkg --print-architecture`; quint, Apalache (a JVM
# program) and the JRE of apt need no pick, and quint fetches the Rust evaluator of the platform it runs on.
FROM ubuntu:24.04@sha256:168a88cc61bdd95c8f871e3903d4e0a525e340c2b28a70dadd6d1503ecc7c391
ARG NODE_VERSION=22.12.0
ARG QUINT_VERSION=0.35.0
ARG APALACHE_VERSION=0.62.4
ENV DEBIAN_FRONTEND=noninteractive LANG=C.UTF-8
RUN case "$(dpkg --print-architecture)" in \
      arm64) node=arm64 ;; \
      amd64) node=x64 ;; \
      *) echo "unsupported architecture $(dpkg --print-architecture)" >&2; exit 1 ;; \
    esac \
 && apt-get update && apt-get install -y --no-install-recommends \
      ca-certificates curl git xz-utils openjdk-21-jre-headless \
 && rm -rf /var/lib/apt/lists/* \
 && curl -fsSL https://nodejs.org/dist/v${NODE_VERSION}/node-v${NODE_VERSION}-linux-${node}.tar.xz | tar xJ -C /usr/local --strip-components=1 \
 && npm install -g --no-fund --no-audit @informalsystems/quint@${QUINT_VERSION} \
 && quint --version | grep -qx "${QUINT_VERSION}" && java -version
RUN useradd -m -s /bin/bash runner && mkdir -p /cache && chown runner:runner /cache
USER runner
ENV HOME=/home/runner USER=runner LOGNAME=runner
# Apalache writes _apalache-out/ in the working directory.
WORKDIR /home/runner
RUN mkdir -p /tmp/probe && printf 'module probe {\n  var x: int\n  action init = x'"'"' = 0\n  action step = x'"'"' = x + 1\n  val ok = x >= 0\n  val small = x < 1\n}\n' > /tmp/probe/probe.qnt \
 && cd /tmp/probe && quint verify --apalache-version=${APALACHE_VERSION} --invariant=ok --max-steps=2 /tmp/probe/probe.qnt \
 && test -x /home/runner/.quint/apalache-dist-${APALACHE_VERSION}/apalache/bin/apalache-mc \
 && ! quint verify --apalache-version=${APALACHE_VERSION} --invariant=small --max-steps=2 /tmp/probe/probe.qnt \
 && ls -d /home/runner/.quint/rust-evaluator-* && cd /home/runner && rm -rf /tmp/probe

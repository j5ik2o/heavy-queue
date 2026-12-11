# Throwaway container for `lake build` and the axiom audit of a Lean 4 project that requires the
# Aeneas Lean backend (heavy-queue-lean-verify). Its parts are those of fraktor-ng-rs's CI
# (.github/workflows/lean-verify.yml, AENEAS_RELEASE_TAG and its SHA-256s): the Aeneas release
# (aeneas, charon, charon-driver and backends/lean), the prebuilt backend (lean-build), Lean v4.36.0
# by elan, and the packages of the backend's lake manifest (Mathlib fc4f59e and its deps) with
# Mathlib's cache, so a run fetches nothing. fraktor-ng-rs, ideo-plus/worksteal and heavy-queue's
# own lean/ pin that toolchain and that Mathlib. A bump is an edit of the ARGs.
# It builds on the AMD host (amd64; the x86_64 release comes from fraktor-rs's mirror, as in its CI)
# and on Spark (arm64; upstream, as in its CI; not built here yet). Nothing secret is built in.
# Charon's nightly Rust (rust-toolchain in the release) is not here: a run cannot translate Rust.
FROM ubuntu:24.04@sha256:168a88cc61bdd95c8f871e3903d4e0a525e340c2b28a70dadd6d1503ecc7c391
ARG ELAN_VERSION=v4.5.0
ARG ELAN_SHA256_AMD64=797beeb1244d07a6887942f85b32b5c03339c5a69adbb24ffa6ca747eb6bd5e4
ARG ELAN_SHA256_ARM64=bcbd317af7c5b6a14c55cbaa601045f4bd2513ec36ae38cc0764bd894e270695
ARG LEAN_TOOLCHAIN=leanprover/lean4:v4.36.0
ARG MATHLIB_REV=fc4f59e577feb1a4956671bc04ac18aaaf8cd842
ARG AENEAS_RELEASE_TAG=nightly-2026.12.04-bdd300b
ARG AENEAS_SHA256_AMD64=6cba7e7f82ac6b013419de71f91c769463ad94729e56fb0f9f784cbd5308174d
ARG AENEAS_LEAN_BUILD_SHA256_AMD64=a606103049c98e63c1a11d2833b2dc3550315919f005fea7cb3edf54243ea01f
ARG AENEAS_SHA256_ARM64=4eb4a3a79fb09be7754cd2f13e0c4acf76ed848c56b62de2b78bbb5316789685
ARG AENEAS_LEAN_BUILD_SHA256_ARM64=b6f406a39cd49e9e69c72cb789c324e801110131a7d60bad7a656a24f9f246bf
ENV DEBIAN_FRONTEND=noninteractive LANG=C.UTF-8
# /etc/heavy-queue-remote-check-arch keeps the picks for the steps that run as runner.
RUN case "$(dpkg --print-architecture)" in \
      amd64) printf '%s\n' "triple=x86_64 elan_sha=${ELAN_SHA256_AMD64} aeneas_sha=${AENEAS_SHA256_AMD64} lean_build_sha=${AENEAS_LEAN_BUILD_SHA256_AMD64} aeneas_base=https://github.com/ideo-plus/fraktor-rs/releases/download/aeneas-mirror-${AENEAS_RELEASE_TAG}" ;; \
      arm64) printf '%s\n' "triple=aarch64 elan_sha=${ELAN_SHA256_ARM64} aeneas_sha=${AENEAS_SHA256_ARM64} lean_build_sha=${AENEAS_LEAN_BUILD_SHA256_ARM64} aeneas_base=https://github.com/AeneasVerif/aeneas/releases/download/${AENEAS_RELEASE_TAG}" ;; \
      *) echo "unsupported architecture $(dpkg --print-architecture)" >&2; exit 1 ;; \
    esac > /etc/heavy-queue-remote-check-arch \
 && apt-get update && apt-get install -y --no-install-recommends ca-certificates curl git python3 xz-utils zstd \
 && rm -rf /var/lib/apt/lists/*
RUN useradd -m -s /bin/bash runner && mkdir -p /cache /opt/lean-prebaked && chown runner:runner /cache /opt/lean-prebaked
USER runner
ENV HOME=/home/runner USER=runner LOGNAME=runner ELAN_HOME=/home/runner/.elan \
    PATH=/home/runner/.elan/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
RUN . /etc/heavy-queue-remote-check-arch && cd /tmp \
 && curl -fsSL -o elan.tar.gz "https://github.com/leanprover/elan/releases/download/${ELAN_VERSION}/elan-${triple}-unknown-linux-gnu.tar.gz" \
 && echo "${elan_sha}  elan.tar.gz" | sha256sum -c - \
 && tar xzf elan.tar.gz && ./elan-init -y --no-modify-path --default-toolchain "${LEAN_TOOLCHAIN}" \
 && rm -f elan.tar.gz elan-init && lean --version
# The release as fraktor-ng-rs's CI unpacks it into tools/lean/.aeneas.
RUN . /etc/heavy-queue-remote-check-arch && a=/opt/lean-prebaked/aeneas && mkdir -p "$a/backends/lean/.lake/build" && cd /tmp \
 && curl -fsSL -o aeneas.tar.gz "${aeneas_base}/aeneas-linux-${triple}.tar.gz" \
 && curl -fsSL -o lean-build.tar.gz "${aeneas_base}/lean-build-aeneas-${triple}-unknown-linux-gnu.tar.gz" \
 && printf '%s  aeneas.tar.gz\n%s  lean-build.tar.gz\n' "${aeneas_sha}" "${lean_build_sha}" | sha256sum -c - \
 && tar xzf aeneas.tar.gz -C "$a" && tar xzf lean-build.tar.gz -C "$a/backends/lean/.lake/build" && rm -f aeneas.tar.gz lean-build.tar.gz \
 && test "$(tr -d '[:space:]' < "$a/backends/lean/lean-toolchain")" = "${LEAN_TOOLCHAIN}" \
 && "$a/aeneas" -version && echo "${AENEAS_RELEASE_TAG}" > "$a/release-tag"
# The packages: a project that requires the backend as fraktor-ng-rs's tools/lean does, with the
# backend's manifest as its own, so Lake takes those revisions; then Mathlib's cache.
WORKDIR /opt/lean-prebaked/project
RUN echo "${LEAN_TOOLCHAIN}" > lean-toolchain \
 && printf 'import Lake\nopen Lake DSL\nrequire aeneas from "../aeneas/backends/lean"\npackage probe\nlean_lib Probe {}\nlean_lib ProbeSorry {}\nlean_lib ProbeFalse {}\n' > lakefile.lean \
 && python3 - <<'PY'
import json
backend = json.load(open("../aeneas/backends/lean/lake-manifest.json"))
packages = [{"type": "path", "scope": "", "name": "aeneas", "manifestFile": "lake-manifest.json",
             "inherited": False, "dir": "../aeneas/backends/lean", "configFile": "lakefile.lean"}]
packages += [dict(p, inherited=True) for p in backend["packages"]]
json.dump({"version": backend["version"], "packagesDir": ".lake/packages", "packages": packages,
           "name": "probe", "lakeDir": ".lake"}, open("lake-manifest.json", "w"), indent=1)
PY
RUN grep -q "\"rev\": \"${MATHLIB_REV}\"" lake-manifest.json \
 && lake exe cache get \
 && test "$(git -C .lake/packages/mathlib rev-parse HEAD)" = "${MATHLIB_REV}"
# Probes pin what heavy-queue-lean-verify reads of Lean 4.36's own output: Lake's success line, the
# warning of a `sorry` that still exits 0, a false theorem that fails, and #print axioms.
RUN printf 'import Aeneas\ntheorem probe_ok (a b : Prop) (h : a = b) : b = a := h.symm\ntheorem probe_ext (a b : Prop) (h : a <-> b) : a = b := propext h\n' > Probe.lean \
 && printf 'theorem probe_sorry : 1 = 2 := sorry\n' > ProbeSorry.lean \
 && printf 'theorem probe_false : 1 = 2 := by decide\n' > ProbeFalse.lean \
 && printf 'import Probe\n#print axioms probe_ok\n#print axioms probe_ext\n' > Axioms.lean \
 && env -u CI lake build Probe 2>&1 | tee /tmp/ok.log && grep -Eq '^Build completed successfully' /tmp/ok.log \
 && env -u CI lake env lean Axioms.lean 2>&1 | tee /tmp/ax.log \
 && grep -q "'probe_ok' does not depend on any axioms" /tmp/ax.log && grep -q "'probe_ext' depends on axioms: \[propext\]" /tmp/ax.log \
 && env -u CI lake build ProbeSorry 2>&1 | tee /tmp/sorry.log && grep -q 'declaration uses .sorry.' /tmp/sorry.log \
 && ! env -u CI lake build ProbeFalse \
 && rm -rf .lake/build Probe*.lean Axioms.lean /tmp/*.log
# heavy-queue-lean-verify links these into the checked-out project (only when HQRC_LEAN_PREBAKED is set).
# The other names are those fraktor-ng-rs's self-hosted runner gives its prebaked layer.
ENV HQRC_LEAN_PREBAKED=/opt/lean-prebaked LEAN_TOOLCHAIN_PREBAKED=${LEAN_TOOLCHAIN} \
    AENEAS_PREBAKED_DIR=/opt/lean-prebaked/aeneas AENEAS_TAG_PREBAKED=${AENEAS_RELEASE_TAG} \
    LEAN_PACKAGES_PREBAKED_DIR=/opt/lean-prebaked/project/.lake/packages
WORKDIR /home/runner

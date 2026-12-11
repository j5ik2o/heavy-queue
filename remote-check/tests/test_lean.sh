#!/bin/bash
# Tests of heavy-queue-lean-verify with a fake ssh, a fake heavy-queue and a fake lake and lean.
# Runs the entries under /bin/bash (3.2 on the Mac) with set -u, as they run there.
# Usage: bash remote-check/tests/test_lean.sh
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
fails=0

mkdir -p "$tmp/bin" "$tmp/config" "$tmp/state" "$tmp/logs"
cat > "$tmp/bin/heavy-queue" <<'EOF'
#!/bin/bash
# fake: run [--kind k | --exclusive | --priority p] -- cmd...; --help lists --kind unless FAKE_NO_KIND=1
[ "$1" = run ] || exit 2; shift
if [ "$1" = --help ]; then [ "${FAKE_NO_KIND:-}" = 1 ] && echo "--exclusive --priority" || echo "--exclusive --kind --priority"; exit 0; fi
case "$1" in
  --kind|--priority) echo "flag $1 $2" >> "$FAKE_LOG"; shift 2 ;;
  --exclusive) echo "flag $1" >> "$FAKE_LOG"; shift ;;
esac
[ "$1" = -- ] && shift
echo "queue ${HEAVY_QUEUE_DIR:-mac}" >> "$FAKE_LOG"
exec "$@"
EOF
# The lines are Lean 4.36's and Lake's own, as images/lean's probes pin them.
cat > "$tmp/bin/lean" <<'EOF'
#!/bin/bash
[ "$1" = --version ] && { echo "Lean (version 4.36.0, x86_64-unknown-linux-gnu, Release)"; exit 0; }
echo "unexpected lean $*"; exit 9
EOF
cat > "$tmp/bin/lake" <<'EOF'
#!/bin/bash
echo "lake $* in $(basename "$PWD") CI=${CI-unset} LOCAL=${HQRC_LOCAL-unset} THREADS=${LEAN_NUM_THREADS-unset} HELD=${HEAVY_QUEUE_HELD-unset}" >> "$FAKE_LOG"
if [ "$1 $2" = "env lean" ]; then
  case "${FAKE_AXIOMS:-std}" in
    std) echo "'a' depends on axioms: [propext, Classical.choice, Quot.sound]"; echo "'b' does not depend on any axioms" ;;
    sorry) echo "'a' depends on axioms: [propext, sorryAx]" ;;
    other) echo "'a' depends on axioms: [propext, Lean.ofReduceBool]" ;;
    # Lean wraps a long list over lines, as #print axioms does for long names (fraktor-ng-rs's FsmTransition).
    wrapped) printf "'a.long' depends on axioms: [propext,\n Classical.choice,\n Quot.sound]\n" ;;
    wrapped-other) printf "'a.long' depends on axioms: [propext,\n Lean.ofReduceBool,\n Quot.sound]\n" ;;
    wrapped-open) printf "'a.very.long.name'\n depends on axioms: [propext,\n Lean.ofReduceBool]\n" ;;
    unterminated) printf "'a.long' depends on axioms: [propext,\n" ;;
    none) ;;
    fail) echo "Axioms.lean:1:0: error: unknown constant"; exit 1 ;;
  esac
  exit 0
fi
case "${FAKE_LAKE:-ok}" in
  ok) echo "✔ [12/12] Built Proofs (2.1s)"; echo "Build completed successfully (12 jobs)." ;;
  sorry) echo "⚠ [11/12] Built Proofs (2.1s)"; echo "warning: Proofs.lean:3:8: declaration uses \`sorry\`"; echo "Build completed successfully (12 jobs)." ;;
  stderr) echo "Build completed successfully (12 jobs)." >&2 ;;
  silent) ;;
  fail) echo "✖ [11/12] Building Proofs"; echo "error: Proofs.lean:3:2: unsolved goals"; echo "error: build failed"; exit 1 ;;
esac
EOF
# FAKE_AWK=fail: the verdict's awk dies without a word (it cannot read the copy, say).
cat > "$tmp/bin/awk" <<'EOF'
#!/bin/bash
if [ "${FAKE_AWK:-}" = fail ] && [[ "$*" == *"heavy-queue-lean-verify: lean "* ]]; then exit 2; fi
exec /usr/bin/awk "$@"
EOF
cat > "$tmp/bin/ssh" <<'EOF'
#!/bin/bash
host=""; for a in "$@"; do case "$a" in -o|-n) ;; *) [ -z "$host" ] && [ "${prev:-}" != -o ] && host=$a ;; esac; prev=$a; done
cmd="${*: -1}"
if [[ "$cmd" == awk* ]]; then echo 40; exit 0; fi
cat > /dev/null
printf '%s' "$cmd" > "$FAKE_REMOTE"
echo "ran $host" >> "$FAKE_LOG"
m="heavy-queue-lean-verify: lean Lean (version 4.36.0, x86_64-unknown-linux-gnu, Release) in lean, LEAN_NUM_THREADS=4"
v="FAKE_MODE_$host"
case "${!v:-ok}" in
  ok) echo "$m"; echo "Build completed successfully (12 jobs)."; echo "heavy-queue-lean-verify: lake build exit 0"
      echo "heavy-queue-lean-verify: axioms Axioms.lean"; echo "'a' depends on axioms: [propext]"; echo "heavy-queue-lean-verify: axioms Axioms.lean exit 0"
      echo "heavy-queue-remote-check: exit 0"; exit 0 ;;
  sorry) echo "$m"; echo "warning: Proofs.lean:3:8: declaration uses \`sorry\`"; echo "Build completed successfully (12 jobs)."
      echo "heavy-queue-lean-verify: lake build exit 0"; echo "heavy-queue-lean-verify: axioms Axioms.lean"; echo "'a' depends on axioms: [propext]"
      echo "heavy-queue-lean-verify: axioms Axioms.lean exit 0"; echo "heavy-queue-remote-check: exit 0"; exit 0 ;;
  empty) echo "heavy-queue-remote-check: exit 0"; exit 0 ;;
  fail) echo "$m"; echo "error: build failed"; echo "heavy-queue-lean-verify: lake build exit 1"; echo "heavy-queue-remote-check: exit 1"; exit 1 ;;
  setup) echo "heavy-queue-remote-check: setup lean-prebaked mathlib abc, the image has fc4f59e"; exit 90 ;;
  ok-then-cut) echo "$m"; echo "Build completed successfully (12 jobs)."; exit 255 ;;
  busy) exit 75 ;;
esac
EOF
chmod +x "$tmp/bin/"*

repo="$tmp/repo"
git init -q -b main "$repo"
mkdir -p "$repo/lean" "$repo/.heavy-queue" "$repo/src"
echo 'leanprover/lean4:v4.36.0' > "$repo/lean/lean-toolchain"
cat > "$repo/lean/lake-manifest.json" <<'EOF'
{"version": "1.3.0", "packagesDir": ".lake/packages",
 "packages": [{"type": "path", "name": "aeneas", "dir": ".aeneas/backends/lean", "inherited": false},
              {"type": "git", "name": "mathlib", "rev": "fc4f59e", "inherited": true},
              {"type": "git", "name": "batteries", "rev": "b4b25a3", "inherited": true}],
 "name": "p", "lakeDir": ".lake"}
EOF
echo '#print axioms a' > "$repo/lean/Axioms.lean"
echo 'fn main() {}' > "$repo/src/main.rs"
printf 'command = "echo other check"\nimage = "fraktor-rs"\n' > "$repo/.heavy-queue/remote-check.toml"
git -C "$repo" add -A && git -C "$repo" -c user.name=t -c user.email=t@t commit -qm base
git -C "$repo" remote add origin https://github.com/example/proofs.git
git -C "$repo" update-ref refs/remotes/origin/main HEAD
printf 'spark2 1 yes\nspark1 1 no\n' > "$tmp/config/hosts"

run() { # name expected_rc expected_in_output...   (ARGS: the entry's args)
  local name=$1 want=$2; shift 2
  : > "$tmp/fake.log"; : > "$tmp/remote"
  out="$(cd "$repo" && PATH="$tmp/bin:$PATH" FAKE_LOG="$tmp/fake.log" FAKE_REMOTE="$tmp/remote" HQRC_CONFIG_DIR="$tmp/config" \
    HQRC_STATE_DIR="$tmp/state" HQRC_QUEUE_DIR="$tmp/queue" FRAKTOR_CHECK_PR_LOG_DIR="$tmp/logs" CI=true \
    HQRC_BUSY_WAIT_MAX_S="${HQRC_BUSY_WAIT_MAX_S:-0}" \
    FRAKTOR_LOCAL_RUST_PAUSE_FILE="${FRAKTOR_LOCAL_RUST_PAUSE_FILE-$tmp/no-pause.json}" \
    HQRC_LOCAL_MIN_FREE_GIB="${HQRC_LOCAL_MIN_FREE_GIB:-0}" \
    env ${RUN_ENV[@]+"${RUN_ENV[@]}"} /bin/bash "$here/heavy-queue-lean-verify" ${ARGS---dir lean --axioms Axioms.lean -- Proofs} 2>&1)"
  rc=$?
  all="$out
$(cat "$tmp/fake.log")
remote: $(cat "$tmp/remote")"
  local ok=1
  [ "$rc" = "$want" ] || ok=0
  for s in "$@"; do
    if [[ "$s" == !* ]]; then [[ "$all" != *"${s#!}"* ]] || ok=0; else [[ "$all" == *"$s"* ]] || ok=0; fi
  done
  if [ $ok = 1 ]; then echo "ok   $name"; else echo "FAIL $name (rc=$rc want $want)"; echo "$all" | sed 's/^/     /'; fails=$((fails + 1)); fi
}

lean_image="$("$here/image-ref.sh" lean)"
# --- On the remote host ---
run "lake build runs remotely in the lean image" 0 "ran spark2" "queue $tmp/queue" \
  "$lean_image 4 6 --runner example.proofs" "ran on remote, exit 0, wall " "!lake build Proofs in" "!other check"
remote="$(cat "$tmp/remote")"
[[ "$remote" == *"spark-entry 1 yes 8 6 "* ]] && echo "ok   8 GiB for Lean by default" || { echo "FAIL memory"; echo "${remote:0:300}"; fails=$((fails + 1)); }
[[ "$remote" == *" Proofs "* && "$remote" != *"echo other check"* ]] \
  && echo "ok   the command is the lean one with the caller's args, over the HEAD's setting" \
  || { echo "FAIL the command"; fails=$((fails + 1)); }
FAKE_MODE_spark2=sorry run "a sorry with exit 0 is not a pass (70)" 70 "declaration uses" "counted as a failure" "ran on remote, exit 70"
FAKE_MODE_spark2=empty run "exit 0 with no output of a run is not a pass (70)" 70 "counted as a failure" "!ran on remote, exit 0"
FAKE_MODE_spark2=fail run "a failing build is final, not rerun on the Mac" 1 "ran spark2" "ran on remote, exit 1" "!queue mac"
FAKE_MODE_spark2=setup run "the image cannot serve the project: setup, so the Mac runs it" 0 \
  "setup lean-prebaked mathlib abc" "flag --kind lean" "queue mac" "lake build Proofs in lean" "ran on mac, exit 0"
FAKE_MODE_spark2=ok-then-cut run "a run cut off: the Mac's run is the one judged" 0 "flag --kind lean" "queue mac" "ran on mac, exit 0"
FAKE_MODE_spark2=busy FAKE_MODE_spark1=busy FAKE_NO_KIND=1 run "every host busy, heavy-queue without --kind: --exclusive" 0 \
  "flag --exclusive" "queue mac" "ran on mac, exit 0"
FAKE_MODE_spark2=busy FAKE_MODE_spark1=busy HQRC_NO_LOCAL_FALLBACK=1 run "every host busy and no local fallback: 75" 75 \
  "local fallback refused" "!queue mac" "!lake build Proofs in"

# --- On the Mac (the same command, through heavy-queue run --kind lean) ---
printf 'spark2 0 yes\n' > "$tmp/config/hosts"
run "no host: the Mac runs lake build in the lean dir, CI unset, 4 threads" 0 "flag --kind lean" "queue mac" \
  "lake build Proofs in lean CI=unset LOCAL=1 THREADS=4" "lake env lean Axioms.lean in lean CI=unset" "ran on mac, exit 0" "!ran spark"
grep -q "HELD=unset" "$tmp/fake.log" && echo "ok   the Mac's run writes no ticket of its own" || { echo "FAIL ticket on the Mac"; fails=$((fails + 1)); }
FAKE_LAKE=sorry run "Mac: a sorry with exit 0 is 70" 70 "declaration uses" "counted as a failure"
FAKE_LAKE=silent run "Mac: no success line from Lake is 70" 70 "counted as a failure"
FAKE_LAKE=stderr run "Mac: Lake's lines on stderr are read too" 0 "ran on mac, exit 0"
FAKE_LAKE=fail run "Mac: a failing build is its exit, the axioms do not run" 1 "lake build exit 1" "!lake env lean"
FAKE_AXIOMS=sorry run "Mac: sorryAx in the axioms is 70" 70 "Axioms.lean: sorryAx"
FAKE_AXIOMS=other run "Mac: an axiom past the three standard ones is 70" 70 "the axiom Lean.ofReduceBool is not"
FAKE_AXIOMS=none run "Mac: an axioms file that prints no axiom line is 70" 70 "counted as a failure"
FAKE_AXIOMS=wrapped run "Mac: a list Lean wraps over lines, of the three standard axioms, passes" 0 "ran on mac, exit 0"
FAKE_AXIOMS=wrapped-other run "Mac: an axiom past the three on a wrapped line is 70" 70 "the axiom Lean.ofReduceBool is not"
FAKE_AXIOMS=wrapped-open run "Mac: a list that starts on the line after the name is read too" 70 "the axiom Lean.ofReduceBool is not"
FAKE_AXIOMS=unterminated run "Mac: a list that never closes is 70" 70 "a list of axioms that does not close"
FAKE_AWK=fail run "Mac: the verdict failing to run is not a pass (70)" 70 "the verdict could not be read" "counted as a failure"
FAKE_AXIOMS=fail run "Mac: an axioms file that fails is its exit" 1 "axioms Axioms.lean exit 1"
ARGS="--dir lean -- Proofs" run "Mac: no --axioms, the build alone is judged" 0 "ran on mac, exit 0" "!lake env lean"
LEAN_NUM_THREADS=2 run "Mac: the caller's LEAN_NUM_THREADS is kept" 0 "THREADS=2"

# --- In the lean image: the prebaked Lean is linked in, and the slot is the lean ticket ---
mkdir -p "$tmp/prebaked/aeneas/backends/lean" "$tmp/prebaked/project/.lake/packages"
cat > "$tmp/prebaked/project/lake-manifest.json" <<'EOF'
{"version": "1.3.0", "packages": [{"type": "path", "name": "aeneas", "dir": "../aeneas/backends/lean"},
 {"type": "git", "name": "mathlib", "rev": "fc4f59e"}, {"type": "git", "name": "batteries", "rev": "b4b25a3"}]}
EOF
image_env=(HQRC_LEAN_PREBAKED="$tmp/prebaked" LEAN_TOOLCHAIN_PREBAKED=leanprover/lean4:v4.36.0 HQRC_SETUP_REASON_FILE="$tmp/setup")
in_image() { # run in the image's environment (the vars the image and runner.sh set)
  rm -f "$tmp/setup"; rm -rf "$repo/lean/.aeneas" "$repo/lean/.lake" "$tmp/home"; mkdir -p "$tmp/home"
  RUN_ENV=(HOME="$tmp/home" "${image_env[@]}"); "$@"; RUN_ENV=()
}
RUN_ENV=()
HQRC_JOBS=6 in_image run "image: links .aeneas and .lake/packages, writes a lean ticket, HQRC_JOBS threads" 0 \
  "lake build Proofs in lean CI=unset LOCAL=1 THREADS=6 HELD=" "ran on mac, exit 0"
[ "$(readlink "$repo/lean/.aeneas")" = "$tmp/prebaked/aeneas" ] && [ "$(readlink "$repo/lean/.lake/packages")" = "$tmp/prebaked/project/.lake/packages" ] \
  && echo "ok   .aeneas is the release root, .lake/packages the prebaked packages" || { echo "FAIL links"; ls -la "$repo/lean" "$repo/lean/.lake" 2>&1 | sed 's/^/     /'; fails=$((fails + 1)); }
held="$(sed -n 's/.*HELD=\([^ ]*\).*/\1/p' "$tmp/fake.log" | head -1)"
if [ -f "$held" ] && [ -f "$held.started" ] && grep -q '"kind": "lean"' "$held"; then echo "ok   the ticket is one heavyQueueGuard takes (\"kind\": \"lean\" and .started)"
else echo "FAIL the ticket ($held)"; fails=$((fails + 1)); fi
rm -rf "$repo/lean/.aeneas" "$repo/lean/.lake"
sed -i.bak 's/"rev": "fc4f59e"/"rev": "0000000"/' "$tmp/prebaked/project/lake-manifest.json"
in_image run "image: a Mathlib the image does not have is a setup reason, nothing runs" 90 "!lake build Proofs in" "!ran on mac, exit 0"
grep -q "mathlib fc4f59e, the image has 0000000" "$tmp/setup" && echo "ok   the setup reason names the package" || { echo "FAIL setup reason: $(cat "$tmp/setup" 2>&1)"; fails=$((fails + 1)); }
mv "$tmp/prebaked/project/lake-manifest.json.bak" "$tmp/prebaked/project/lake-manifest.json"
image_env=(HQRC_LEAN_PREBAKED="$tmp/prebaked" LEAN_TOOLCHAIN_PREBAKED=leanprover/lean4:v4.35.0 HQRC_SETUP_REASON_FILE="$tmp/setup")
in_image run "image: another toolchain is a setup reason" 90 "!lake build Proofs in"
grep -q "lean-toolchain leanprover/lean4:v4.36.0, the image has leanprover/lean4:v4.35.0" "$tmp/setup" \
  && echo "ok   the setup reason names the toolchain" || { echo "FAIL toolchain reason: $(cat "$tmp/setup" 2>&1)"; fails=$((fails + 1)); }
rm -rf "$repo/lean/.aeneas" "$repo/lean/.lake"
# heavy-queue's own lean/: the backend at vendor/aeneas and packagesDir vendor/packages.
image_env=(HQRC_LEAN_PREBAKED="$tmp/prebaked" LEAN_TOOLCHAIN_PREBAKED=leanprover/lean4:v4.36.0 HQRC_SETUP_REASON_FILE="$tmp/setup")
mkdir -p "$repo/vlean" && cp "$repo/lean/lean-toolchain" "$repo/vlean/"
sed -e 's|"packagesDir": ".lake/packages"|"packagesDir": "vendor/packages"|' -e 's|"dir": ".aeneas/backends/lean"|"dir": "vendor/aeneas"|' \
  "$repo/lean/lake-manifest.json" > "$repo/vlean/lake-manifest.json"
git -C "$repo" add vlean && git -C "$repo" -c user.name=t -c user.email=t@t commit -qm vendor
ARGS="--dir vlean -- HeavyQueue" in_image run "image: the vendor/ layout of heavy-queue's lean/" 0 "lake build HeavyQueue in vlean" "ran on mac, exit 0"
[ "$(readlink "$repo/vlean/vendor/aeneas")" = "$tmp/prebaked/aeneas/backends/lean" ] && [ "$(readlink "$repo/vlean/vendor/packages")" = "$tmp/prebaked/project/.lake/packages" ] \
  && echo "ok   vendor/aeneas is the backend, vendor/packages the prebaked packages" || { echo "FAIL vendor links"; fails=$((fails + 1)); }
rm -rf "$repo/vlean/vendor"
printf 'spark2 1 yes\nspark1 1 no\n' > "$tmp/config/hosts"

# --- Refused before anything runs ---
for a in "-- Proofs" "--dir nowhere -- Proofs" "--dir lean --axioms Missing.lean -- Proofs" "--dir lean -- --help" "--dir lean -- -h" \
    "--dir lean -- --version" "--dir lean -- -q" "--dir lean -- --quiet" "--dir lean -- --no-build"; do
  ARGS="$a" run "refused: $a" 2 "refused" "!ran spark" "!queue " "!lake build Proofs in"
done

# --- Which uncommitted files send the run to the Mac ---
echo 'fn main() { }' > "$repo/src/main.rs"
run "an uncommitted file outside the lean dir: still remote" 0 "ran spark2" "!queue mac"
git -C "$repo" checkout -q -- src/main.rs
echo 'theorem t : True := trivial' > "$repo/lean/New.lean"
run "an untracked file in the lean dir: the Mac, on the worktree as is" 0 "queue mac" "flag --kind lean" "!ran spark"
rm -f "$repo/lean/New.lean"

# --- hosts: lean_memory ---
printf 'ai 4 yes cpus=10 memory=12 quint_memory=12 quint_heap_mib=8192 lean_memory=12 mode=dedicated\n' > "$tmp/config/hosts"
run "lean_memory and cpus of the host, dedicated mode" 0 "ran ai" "HQRC_HOST_MODE=dedicated bash -c " "spark-entry 4 yes 12 6 10 3600 $lean_image"
printf 'ai 4 yes cpus=10 memory=12 mode=dedicated\n' > "$tmp/config/hosts"
run "no lean_memory: the entry's 8 GiB, not the check's memory" 0 "ran ai" "spark-entry 4 yes 8 6 10 3600 $lean_image"
HQRC_MEMORY_GIB=10 run "HQRC_MEMORY_GIB sets Lean's memory on hosts without lean_memory" 0 "spark-entry 4 yes 10 6 10 "
HQRC_MEMORY_GIB=0 run "refused: HQRC_MEMORY_GIB=0" 2 "refused" "!ran ai"
for bad in 'lean_memory=0' 'lean_memory=12g' 'lean_memory=x' 'lean_memory=12 lean_memory=8'; do
  printf 'ai 4 yes %s\n' "$bad" > "$tmp/config/hosts"
  run "refused, lean: $bad" 2 "refused" "!queue " "!ran ai" "!lake build Proofs in"
done

[ $fails = 0 ] && echo "all passed" || { echo "$fails failed"; exit 1; }

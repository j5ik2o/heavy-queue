#!/bin/bash
# Tests of the local entry's decisions with a fake ssh and a fake heavy-queue.
# Usage: bash remote-check/tests/test_entry.sh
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

mkdir -p "$tmp/bin" "$tmp/config" "$tmp/state" "$tmp/logs"
cat > "$tmp/bin/heavy-queue" <<'EOF'
#!/bin/bash
# fake: run [--priority p] -- cmd...; records which list it was asked for
[ "$1" = run ] || exit 2; shift
[ "$1" = --priority ] && { echo "priority $2" >> "$FAKE_LOG"; shift 2; }
[ "$1" = -- ] && shift
echo "queue ${HEAVY_QUEUE_DIR:-local}" >> "$FAKE_LOG"
# FAKE_CLEAR_HOSTS: every line of the hosts file is commented out while the run waits in the remote list
[ -n "${FAKE_CLEAR_HOSTS:-}" ] && [ -n "${HEAVY_QUEUE_DIR:-}" ] && sed -i.bak 's/^/#/' "$FAKE_CLEAR_HOSTS"
exec "$@"
EOF
cat > "$tmp/bin/ssh" <<'EOF'
#!/bin/bash
# fake: the last argument is the remote command; -G prints the hostname FAKE_SSH_G gives ("fail": exit 255)
if [ "$1" = -G ]; then
  [ "$2" = -- ] && shift
  echo "ssh-G $2" >> "$FAKE_LOG"
  [ "${FAKE_SSH_G:-}" = fail ] && exit 255
  echo "user git"; echo "hostname ${FAKE_SSH_G:-$2}"; echo "port 22"; exit 0
fi
host=""; for a in "$@"; do case "$a" in -o|-n) ;; *) [ -z "$host" ] && [ "${prev:-}" != -o ] && host=$a ;; esac; prev=$a; done
cmd="${*: -1}"
if [[ "$cmd" == awk* ]]; then
  echo "probe $host" >> "$FAKE_LOG"
  v="FAKE_MEM_$host"; [ "${!v:-}" = cut ] && exit 255; echo "${!v:-20}"; exit 0
fi
cat > /dev/null
printf '%s' "$cmd" > "$FAKE_REMOTE"
echo "ran $host" >> "$FAKE_LOG"
v="FAKE_MODE_$host"
case "${!v:-ok}" in
  ok) echo "heavy-queue-remote-check: exit 0"; exit 0 ;;
  fail3) echo "check output"; echo "heavy-queue-remote-check: exit 3"; exit 3 ;;
  cut) echo "partial"; exit 255 ;;
  busy) exit 75 ;;
  floor) exit 79 ;;
  setup) echo "heavy-queue-remote-check: setup clone"; exit 90 ;;
esac
EOF
chmod +x "$tmp/bin/heavy-queue" "$tmp/bin/ssh"

repo="$tmp/repo"
git init -q -b main "$repo"
mkdir -p "$repo/scripts"
printf '#!/bin/bash\necho "local check_pr LOCAL=$HQRC_LOCAL args=$*"\nexit 0\n' > "$repo/scripts/check_pr.sh"
git -C "$repo" add -A && git -C "$repo" -c user.name=t -c user.email=t@t commit -qm base
git -C "$repo" remote add origin git@github.com:example/repo.git
git -C "$repo" update-ref refs/remotes/origin/main HEAD
echo change > "$repo/a" && git -C "$repo" add a && git -C "$repo" -c user.name=t -c user.email=t@t commit -qm change

printf 'host2 1 yes\nhost1 1 no\n' > "$tmp/config/hosts"

run() { # name expected_rc expected_in_log... ; env set by caller
  local name=$1 want=$2; shift 2
  : > "$tmp/fake.log"; : > "$tmp/remote"
  out="$(cd "${RUN_REPO:-$repo}" && PATH="$tmp/bin:$PATH" FAKE_LOG="$tmp/fake.log" FAKE_REMOTE="$tmp/remote" HQRC_CONFIG_DIR="$tmp/config" HQRC_STATE_DIR="$tmp/state" \
    HQRC_QUEUE_DIR="$tmp/queue" HQRC_LOCAL_ONLY='' HQRC_LOG_DIR="$tmp/logs" \
    HQRC_DEFAULT_IMAGE="${TEST_DEFAULT_IMAGE-rust}" \
    HQRC_BUSY_WAIT_MAX_S="${HQRC_BUSY_WAIT_MAX_S:-0}" \
    HQRC_LOCAL_PAUSE_FILE="${HQRC_LOCAL_PAUSE_FILE-}" \
    HQRC_LOCAL_MIN_FREE_GIB="${HQRC_LOCAL_MIN_FREE_GIB:-0}" \
    "${RUN_ENTRY:-$here/heavy-queue-remote-check}" --all 2>&1)"
  rc=$?
  all="$out
$(cat "$tmp/fake.log")
remote: $(sed -n 's/.*spark-entry //p' "$tmp/remote" | head -c 400)"
  local ok=1
  [ "$rc" = "$want" ] || ok=0
  for s in "$@"; do
    if [[ "$s" == !* ]]; then [[ "$all" != *"${s#!}"* ]] || ok=0; else [[ "$all" == *"$s"* ]] || ok=0; fi
  done
  if [ $ok = 1 ]; then echo "ok   $name"; else echo "FAIL $name (rc=$rc want $want)"; echo "$all" | sed 's/^/     /'; fails=$((fails + 1)); fi
}

export FAKE_MEM_host2=17 FAKE_MEM_host1=15
TEST_DEFAULT_IMAGE="" run "unconfigured repo without HQRC_DEFAULT_IMAGE is refused" 2 "no check configured" "!ran " "!queue "
run "pass on the host with more memory" 0 "ran host2" "!ran host1" "!local check_pr" "queue $tmp/queue"
FAKE_MODE_host2=fail3 run "a failing check is final, never rerun locally" 3 "ran host2" "!ran host1" "!local check_pr"
FAKE_MODE_host2=busy run "a busy host passes to the next" 0 "ran host2" "ran host1" "!local check_pr"
FAKE_MODE_host2=busy FAKE_MODE_host1=busy run "every host busy falls back to the local queue" 0 "local check_pr LOCAL=1 args=--all" "queue local"
FAKE_MODE_host2=cut run "ssh cut mid-run falls back" 0 "ssh to host2 cut" "local check_pr"
FAKE_MODE_host2=floor run "memory floor falls back" 0 "memory floor on host2" "local check_pr"
FAKE_MODE_host2=setup run "setup failure falls back" 0 "no result line" "local check_pr"
FAKE_MEM_host2=cut FAKE_MEM_host1=11 run "no reachable host with memory falls back" 0 "host2:ssh" "host1:mem=11GiB" "!ran " "local check_pr"
echo dirty > "$repo/untracked"
run "untracked files fall back" 0 "uncommitted or untracked" "!ran " "local check_pr"
rm "$repo/untracked"
grep -q "fallback" "$tmp/state/events.log" && echo "ok   decisions are logged" || { echo "FAIL decisions are logged"; fails=$((fails + 1)); }
run "with HQRC_DEFAULT_IMAGE=rust and no setting: uses rust image, no runner" 0 "remote: 1 yes 6 6 8 3600 $("$here/image-ref.sh" rust) 4 6 -- https://github.com/example/repo" "!--runner"

# No host with a slot (missing, empty, blank or commented lines, slots 0): straight to local,
# without the remote list, its slots file or a probe of any host.
no_host() { # name expected_rc hosts_content|missing expected...
  local name=$1 want=$2 content=$3; shift 3
  rm -f "$tmp/config/hosts" "$tmp/config/slots"
  [ "$content" = missing ] || printf '%b' "$content" > "$tmp/config/hosts"
  run "$name" "$want" "!queue $tmp/queue" "!probe " "!ran " "$@"
  [ ! -e "$tmp/config/slots" ] && echo "ok   $name: no remote slots file" || { echo "FAIL $name: remote slots file written"; fails=$((fails + 1)); }
}
no_host "hosts missing: local at once" 0 missing "no usable host" "queue local" "local check_pr"
no_host "hosts empty: local at once" 0 "" "no usable host" "queue local" "local check_pr"
no_host "hosts blank lines only: local at once" 0 "\n   \n\t\n" "no usable host" "queue local" "local check_pr"
no_host "hosts all commented out: local at once" 0 "# host2 3 yes\n  #host1 3 no\n" "no usable host" "queue local" "local check_pr"
no_host "hosts with slots 0 only: local at once" 0 "host2 0 yes\nhost1 0 no\n" "no usable host" "queue local" "local check_pr"
HQRC_NO_LOCAL_FALLBACK=1 no_host "hosts all commented out and no local fallback: rc=75 at once" 75 "# host2 3 yes\n" \
  "no usable host" "local fallback refused" "!queue local" "!local check_pr"
printf 'host2 0 yes\nhost1 1 no\n' > "$tmp/config/hosts"
run "a host with slots 0 is never probed or used" 0 "queue $tmp/queue" "!probe host2" "!ran host2" "probe host1" "ran host1"
printf 'host2 1 yes\nhost1 1 no\n' > "$tmp/config/hosts"
FAKE_CLEAR_HOSTS="$tmp/config/hosts" run "hosts commented out while waiting in the remote list: the dispatch falls back" 0 \
  "queue $tmp/queue" "no usable host" "queue local" "local check_pr" "!probe " "!ran " "!unbound"
printf 'host2 1 yes\nhost1 1 no\n' > "$tmp/config/hosts"
run "control: hosts with slots go through the remote list" 0 "queue $tmp/queue" "probe host2" "ran host2" "!queue local" "!no usable host"

# A repository whose HEAD has .heavy-queue/remote-check.toml.
other="$tmp/other"
git clone -q "$repo" "$other"
git -C "$other" remote set-url origin https://github.com/Example/Other.git
git -C "$other" update-ref refs/remotes/origin/main "$(git -C "$repo" rev-parse HEAD~1)"
setting() { # writes and commits the setting
  mkdir -p "$other/.heavy-queue"; printf '%s\n' "$@" > "$other/.heavy-queue/remote-check.toml"
  git -C "$other" add -A && git -C "$other" -c user.name=t -c user.email=t@t commit -qm setting
}
setting '# check' 'command = "echo configured LOCAL=$HQRC_LOCAL args=$*"  # same on both' "image = 'rust'"
cmd='echo configured LOCAL=$HQRC_LOCAL args=$*'
export RUN_REPO="$other"
TEST_DEFAULT_IMAGE="" run "a setting sends the runner, its command and image" 0 "ran host2" \
  "remote: 1 yes 6 6 8 3600 $("$here/image-ref.sh" rust) 4 6 --runner example.other " "!local check_pr"
remote="$(cat "$tmp/remote")"
if [[ "$remote" == *"$(printf '%q ' --runner example.other "$(cat "$here/runner.sh")")-- "*" $(printf '%q' "$cmd") --all "* ]]; then
  echo "ok   the runner script and the command are what is sent"; else echo "FAIL the runner script and the command are what is sent"; fails=$((fails + 1)); fi
FAKE_MODE_host2=busy FAKE_MODE_host1=busy run "the local fallback runs the same command" 0 "configured LOCAL=1 args=--all" "queue local" "!local check_pr"
echo dirty > "$other/untracked"
run "a dirty worktree runs HEAD's command locally" 0 "uncommitted or untracked" "configured LOCAL=1 args=--all" "!ran "
rm "$other/untracked"
HQRC_LOCAL=1 run "a call from inside a check is refused" 2 "called from inside a check" "!ran " "!configured" "!queue "
printf 'host2 1 yes\nhost1 1 no\n' > "$tmp/config/hosts"
printf '# <owner/repo> <limit>\nexample/other 1\n' > "$tmp/config/repos"
run "a listed repository waits in its own list, then the shared one" 0 "queue $tmp/repo-example.other
queue $tmp/queue" "ran host2"
RUN_REPO="$repo" run "an unlisted repository waits only in the shared list" 0 "!queue $tmp/repo-" "queue $tmp/queue"
printf 'example/other 0\n' > "$tmp/config/repos"
run "a limit that is not 1 or more is refused, not ignored" 2 "is not a whole number of 1 or more" "!ran " "!queue "
rm "$tmp/config/repos"

# A name under images/ is an image this tool builds; any other name is refused.
copy="$tmp/copy"; cp -R "$here" "$copy"; mkdir -p "$copy/images/demo"; echo 'FROM scratch' > "$copy/images/demo/Dockerfile"
demo="heavy-queue-remote-check:demo-$(sha256_12 < "$copy/images/demo/Dockerfile")"
setting 'command = "true"' 'image = "demo"'
RUN_ENTRY="$copy/heavy-queue-remote-check" run "image picks an image under images/" 0 "$demo 4 6 --runner example.other"
for bad in 'image = "Demo/../x"' 'image = "nope"'; do
  setting 'command = "true"' "$bad"
  RUN_ENTRY="$copy/heavy-queue-remote-check" run "refused: $bad" 2 "not one this tool builds" "!ran " "!queue "
done
for bad in 'command = "a \\" b"' 'commmand = "x"' 'command = ""' 'command = "x"
command = "y"' 'image = "rust"'; do
  setting "$(printf "$bad")"
  run "refused, never check_pr.sh: $bad" 2 "remote-check.toml at HEAD" "!ran " "!queue " "!local check_pr"
done
unset RUN_REPO

# The origin as a Host alias of ~/.ssh/config: ssh -G tells whether it is github.com.
run "git@github.com: is GitHub without asking ssh" 0 "ran host2" "-- https://github.com/example/repo.git " "!ssh-G"
git -C "$repo" remote set-url origin https://github.com/example/repo
run "https://github.com/ is GitHub without asking ssh" 0 "ran host2" "-- https://github.com/example/repo " "!ssh-G"
git -C "$repo" remote set-url origin ssh://git@my-gh.example/Example/Repo.git
FAKE_SSH_G=github.com run "an alias that resolves to github.com runs remotely" 0 "ssh-G my-gh.example" "ran host2" \
  "-- https://github.com/Example/Repo.git " "!local check_pr"
printf 'example/repo 1\n' > "$tmp/config/repos"
FAKE_SSH_G=github.com run "its limit in repos is keyed by owner/repo" 0 "queue $tmp/repo-example.repo
queue $tmp/queue" "ran host2"
rm "$tmp/config/repos"
run "an alias that resolves elsewhere falls back" 0 "is not a GitHub repository (ssh resolves my-gh.example to my-gh.example)" \
  "!ran " "local check_pr"
FAKE_SSH_G=fail run "ssh -G failing falls back, not taken for GitHub" 0 "ssh -G my-gh.example gave no hostname" "!ran " "local check_pr"
git -C "$repo" remote set-url origin git@github.com:example/repo.git

# runner.sh on its own: the command runs at HEAD in the top directory, with no CARGO_TARGET_DIR.
public="$tmp/public.git"; git clone -q --bare "$repo" "$public"
git -C "$public" update-ref refs/heads/main "$(git -C "$repo" rev-parse HEAD~1)"
bundle="$tmp/head.bundle"; git -C "$repo" bundle create -q "$bundle" HEAD~1..HEAD 2>/dev/null
runner() { HOME="$tmp/home-$1" CARGO_TARGET_DIR=/elsewhere bash "$here/runner.sh" "$public" "$(git -C "$repo" rev-parse HEAD~1)" "$(git -C "$repo" rev-parse HEAD)" "$2" --all < "$bundle" 2>&1; }
out="$(runner a 'echo "in $(basename "$PWD") at $(git rev-parse --short HEAD) a=$(cat a) LOCAL=$HQRC_LOCAL CTD=${CARGO_TARGET_DIR-unset} args=$*"')"
if [[ "$out" == *"in repo at $(git -C "$repo" rev-parse --short HEAD) a=change LOCAL=1 CTD=unset args=--all"* && "$out" == *"heavy-queue-remote-check: exit 0" ]]; then
  echo "ok   runner.sh runs the command at HEAD"; else echo "FAIL runner.sh runs the command at HEAD"; echo "$out" | sed 's/^/     /'; fails=$((fails + 1)); fi
out="$(runner c 'printf "%s\\n" "image lacks X" > "$HQRC_SETUP_REASON_FILE"; exit 90')"; rc=$?
if [ $rc = 90 ] && [[ "$out" == *"heavy-queue-remote-check: setup image lacks X" ]] && [[ "$out" != *"heavy-queue-remote-check: exit"* ]]; then
  echo "ok   runner.sh: a command that writes HQRC_SETUP_REASON_FILE never ran (setup, local runs it)"
else echo "FAIL runner.sh setup reason (rc=$rc)"; echo "$out" | sed 's/^/     /'; fails=$((fails + 1)); fi
out="$(runner d 'exit 0')"; rc=$?
if [ $rc = 0 ] && [[ "$out" == *"heavy-queue-remote-check: exit 0" ]]; then echo "ok   runner.sh: no setup reason, the exit line"
else echo "FAIL runner.sh without setup reason (rc=$rc)"; fails=$((fails + 1)); fi
out="$(runner b 'exit 3')"; rc=$?
if [ $rc = 3 ] && [[ "$out" == *"heavy-queue-remote-check: exit 3" ]]; then
  echo "ok   runner.sh reports the command's exit"; else echo "FAIL runner.sh reports the command's exit (rc=$rc)"; echo "$out" | sed 's/^/     /'; fails=$((fails + 1)); fi

# KACHE_DISABLED kill-switch propagation (default image path only; --runner path untouched).
check_remote_kache() {
  local name=$1 repo_dir=$2 kache_val=$3 want_sub=$4 forbid_sub=$5
  : > "$tmp/fake.log"; : > "$tmp/remote"
  (cd "$repo_dir" && PATH="$tmp/bin:$PATH" FAKE_LOG="$tmp/fake.log" FAKE_REMOTE="$tmp/remote" HQRC_CONFIG_DIR="$tmp/config" HQRC_STATE_DIR="$tmp/state" \
    HQRC_QUEUE_DIR="$tmp/queue" HQRC_LOCAL_ONLY='' HQRC_LOG_DIR="$tmp/logs" HQRC_DEFAULT_IMAGE=rust KACHE_DISABLED="$kache_val" \
    "$here/heavy-queue-remote-check" --all >/dev/null 2>&1)
  local rc=$? remote
  remote="$(cat "$tmp/remote")"
  local ok=1
  [ "$rc" = 0 ] || ok=0
  [ -z "$want_sub" ] || [[ "$remote" == *"$want_sub"* ]] || ok=0
  [ -z "$forbid_sub" ] || [[ "$remote" != *"$forbid_sub"* ]] || ok=0
  if [ $ok = 1 ]; then echo "ok   $name"; else echo "FAIL $name (rc=$rc)"; echo "     remote: ${remote:0:300}"; fails=$((fails + 1)); fi
}
check_remote_kache "KACHE_DISABLED=1 propagates HQRC_KACHE_DISABLED=1 on default image path" "$repo" "1" "HQRC_KACHE_DISABLED=1 bash -c " ""
check_remote_kache "KACHE_DISABLED=true propagates HQRC_KACHE_DISABLED=true on default image path" "$repo" "true" "HQRC_KACHE_DISABLED=true bash -c " ""
check_remote_kache "KACHE_DISABLED=TRUE propagates HQRC_KACHE_DISABLED=TRUE on default image path" "$repo" "TRUE" "HQRC_KACHE_DISABLED=TRUE bash -c " ""
check_remote_kache "KACHE_DISABLED=0 does not disable kache on default image path" "$repo" "0" "" "HQRC_KACHE_DISABLED="
check_remote_kache "KACHE_DISABLED unset does not pass HQRC_KACHE_DISABLED" "$repo" "" "" "HQRC_KACHE_DISABLED="
setting 'command = "true"' 'image = "rust"'
check_remote_kache "other repo (--runner) ignores KACHE_DISABLED and stays untouched" "$other" "1" "--runner example.other " "HQRC_KACHE_DISABLED="

# Default-image local fallback without scripts/check_pr.sh matches inner.sh (HQRC_INNER_COMMAND or cargo test).
nocpr="$tmp/nocpr"
git init -q -b main "$nocpr"
git -C "$nocpr" -c user.name=t -c user.email=t@t commit -q --allow-empty -m base
git -C "$nocpr" remote add origin git@github.com:example/nocpr.git
git -C "$nocpr" update-ref refs/remotes/origin/main HEAD
cat > "$tmp/bin/cargo" <<'EOF'
#!/bin/bash
echo "local cargo $*"
exit 0
EOF
chmod +x "$tmp/bin/cargo"
FAKE_MODE_host2=busy FAKE_MODE_host1=busy RUN_REPO="$nocpr" \
  run "default image fallback without check_pr.sh runs cargo test" 0 "local cargo test --all" "queue local"
FAKE_MODE_host2=busy FAKE_MODE_host1=busy RUN_REPO="$nocpr" HQRC_INNER_COMMAND='echo inner LOCAL=$HQRC_LOCAL args=$*' \
  run "default image fallback with HQRC_INNER_COMMAND runs it" 0 "inner LOCAL=1 args=--all" "queue local"

[ $fails = 0 ] && echo "all passed" || { echo "$fails failed"; exit 1; }

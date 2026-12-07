#!/bin/bash
# The table of origins: the ssh host asked about, the clone URL on GitHub and the key of repos.
# Usage: bash remote-check/tests/test_origin.sh
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
. "$here/origin.sh"
fails=0

# origin | hostname ssh -G gives for its host | ssh host asked | clone URL | key of repos ("-" = none)
table=(
  # fraktor-rs's worktrees, as before: no ssh -G, the same URL and key
  "https://github.com/j5ik2o/fraktor-ng-rs|-|-|https://github.com/j5ik2o/fraktor-ng-rs|j5ik2o/fraktor-ng-rs"
  "https://github.com/j5ik2o/fraktor-ng-rs.git|-|-|https://github.com/j5ik2o/fraktor-ng-rs.git|j5ik2o/fraktor-ng-rs"
  "git@github.com:j5ik2o/fraktor-ng-rs.git|-|github.com|https://github.com/j5ik2o/fraktor-ng-rs.git|j5ik2o/fraktor-ng-rs"
  "git@github.com:j5ik2o/fraktor-ng-rs|ssh.github.com|github.com|https://github.com/j5ik2o/fraktor-ng-rs|j5ik2o/fraktor-ng-rs"
  # a Host alias of ~/.ssh/config that resolves to github.com (fraktory's worktrees)
  "ssh://git@j5ik2o.github.com/ideo-plus/fraktory.git|github.com|j5ik2o.github.com|https://github.com/ideo-plus/fraktory.git|ideo-plus/fraktory"
  "ssh://git@j5ik2o.github.com:22/ideo-plus/fraktory.git|github.com|j5ik2o.github.com|https://github.com/ideo-plus/fraktory.git|ideo-plus/fraktory"
  "ssh://j5ik2o.github.com/Ideo-Plus/Fraktory|GitHub.com|j5ik2o.github.com|https://github.com/Ideo-Plus/Fraktory|ideo-plus/fraktory"
  "git@j5ik2o.github.com:ideo-plus/fraktory.git|github.com|j5ik2o.github.com|https://github.com/ideo-plus/fraktory.git|ideo-plus/fraktory"
  "j5ik2o.github.com:ideo-plus/fraktory.git|github.com|j5ik2o.github.com|https://github.com/ideo-plus/fraktory.git|ideo-plus/fraktory"
  "ssh://git@github.com/ideo-plus/fraktory.git|-|github.com|https://github.com/ideo-plus/fraktory.git|ideo-plus/fraktory"
  # not GitHub: the Mac
  "git@j5ik2o.github.com:ideo-plus/fraktory.git|j5ik2o.github.com|j5ik2o.github.com|-|-"
  "ssh://git@gitlab.example/o/r.git|gitlab.example|gitlab.example|-|-"
  "git@gitlab.com:o/r.git|gitlab.com|gitlab.com|-|-"
  "https://gitlab.com/o/r|-|-|-|-"
  "https://user@github.com/o/r|-|-|-|-"
  "http://github.com/o/r|-|-|-|-"
  "file:///srv/git/r.git|-|-|-|-"
  "/srv/git/r.git|-|-|-|-"
  "ssh://-oProxyCommand=x/o/r|-|-|-|-"
  "-oProxyCommand=x:o/r|-|-|-|-"
)
for row in "${table[@]}"; do
  IFS='|' read -r origin resolved want_host want_url want_key <<< "$row"
  [ "$resolved" = - ] && resolved=""
  host="$(origin_ssh_host "$origin")"
  if path="$(github_path "$origin" "$resolved")"; then
    url="https://github.com/$path" key="$(repo_name_of "$path")"
  else
    url=- key=-
  fi
  got="${host:--}|$url|$key"
  if [ "$got" = "$want_host|$want_url|$want_key" ]; then
    echo "ok   $origin (ssh -G gives ${resolved:-nothing}) -> $url $key"
  else
    echo "FAIL $origin (ssh -G gives ${resolved:-nothing}): got $got, want $want_host|$want_url|$want_key"
    fails=$((fails + 1))
  fi
done

[ $fails = 0 ] && echo "all passed" || { echo "$fails failed"; exit 1; }

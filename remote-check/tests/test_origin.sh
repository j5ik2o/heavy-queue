#!/bin/bash
# The table of origins: the ssh host asked about, the clone URL on GitHub and the key of repos.
# Usage: bash remote-check/tests/test_origin.sh
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
. "$here/origin.sh"
fails=0

# origin | hostname ssh -G gives for its host | ssh host asked | clone URL | key of repos ("-" = none)
table=(
  # Standard GitHub URLs: no ssh -G needed
  "https://github.com/example/alpha|-|-|https://github.com/example/alpha|example/alpha"
  "https://github.com/example/alpha.git|-|-|https://github.com/example/alpha.git|example/alpha"
  "git@github.com:example/alpha.git|-|github.com|https://github.com/example/alpha.git|example/alpha"
  "git@github.com:example/alpha|ssh.github.com|github.com|https://github.com/example/alpha|example/alpha"
  # A Host alias of ~/.ssh/config that resolves to github.com
  "ssh://git@my-gh.example/example/beta.git|github.com|my-gh.example|https://github.com/example/beta.git|example/beta"
  "ssh://git@my-gh.example:22/example/beta.git|github.com|my-gh.example|https://github.com/example/beta.git|example/beta"
  "ssh://my-gh.example/Example/Beta|GitHub.com|my-gh.example|https://github.com/Example/Beta|example/beta"
  "git@my-gh.example:example/beta.git|github.com|my-gh.example|https://github.com/example/beta.git|example/beta"
  "my-gh.example:example/beta.git|github.com|my-gh.example|https://github.com/example/beta.git|example/beta"
  "ssh://git@github.com/example/beta.git|-|github.com|https://github.com/example/beta.git|example/beta"
  # Not GitHub: local fallback
  "git@my-gh.example:example/beta.git|my-gh.example|my-gh.example|-|-"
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

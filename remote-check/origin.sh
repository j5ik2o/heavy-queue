# shellcheck shell=bash
# Sourced by heavy-queue-remote-check and its tests: what an origin URL names on GitHub.
# These functions only read their arguments; the caller asks ssh for a host's hostname.

lower() { printf '%s' "$1" | tr 'A-Z' 'a-z'; }

# The ssh host of an ssh origin, ssh://[user@]<host>[:port]/<path> or [user@]<host>:<path>;
# nothing for any other origin. A host that starts with "-" is not one: it would read as an option.
origin_ssh_host() { # <origin>
  if [[ "$1" =~ ^ssh://([^/@]+@)?([^-/:@][^/:@]*)(:[0-9]+)?/. ]]; then
    printf '%s\n' "${BASH_REMATCH[2]}"
  elif [[ "$1" != *://* && "$1" =~ ^([^/@:]+@)?([^-/:@][^/:@]*):[^/] ]]; then
    printf '%s\n' "${BASH_REMATCH[2]}"
  fi
}

# The <owner>/<repo>[.git] of an origin on GitHub: https://github.com/<path>, or an ssh origin
# whose host is github.com or resolves to it (<resolved> is what `ssh -G <host>` gives as its
# hostname; unused for the other forms). Fails for an origin anywhere else.
github_path() { # <origin> <resolved hostname>
  local origin=$1 host
  case "$origin" in
    https://github.com/?*) printf '%s\n' "${origin#https://github.com/}"; return 0 ;;
  esac
  host="$(origin_ssh_host "$origin")"
  [ -n "$host" ] || return 1
  [ "$(lower "$host")" = github.com ] || [ "$(lower "$2")" = github.com ] || return 1
  if [[ "$origin" == ssh://* ]]; then
    origin=${origin#ssh://*/}
  else
    origin=${origin#*:}
  fi
  [ -n "$origin" ] && printf '%s\n' "$origin"
}

# owner/repo as heavy-queue names the repository of a ticket, from github_path's output; the
# key of a limit in repos and, with "." for "/", of the volume names on remote hosts.
repo_name_of() { # <path on GitHub>
  printf '%s' "$1" | sed 's|/*$||; s|\.git$||' | tr 'A-Z' 'a-z'
}

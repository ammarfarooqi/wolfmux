#!/bin/bash
# map-git.sh — git for an act of the Map runs below the tmux server, not below the Mac app.
#
# git starts programs that the project names: hooks, filters, fsmonitor. Every agent can write those into .git. Below the
# app they would have the app's macOS rights (screen recording, folders). So "teamctl map act" and "teamctl map team"
# call map_git_on, and from there on $GIT_BIN is map_git, for every git call and not only for the known bad ones.
# In a terminal nothing calls map_git_on. A new process does not inherit it: an act starts no second teamctl for git.

MAP_GIT_SECONDS=300 # for one git call; a hook that hangs would hold the team's lock for ever

map_git_on() {
  [ "$GIT_BIN" != map_git ] || return 0
  MAP_GIT_REAL="$GIT_BIN"
  GIT_BIN=map_git
}

# map_git <git argument>... — like git, with the caller's directory and environment, but with nothing on stdin. It gives
# 125 when git could not be run, as without a tmux server, and 124 when it was stopped at the limit. It never falls back
# to a git below the app.
map_git() {
  local box code="" command
  box="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/wolfmux-map-git.XXXXXX")" || return 125
  if {
    printf '%s\0' "$MAP_GIT_SECONDS" "$PWD" "$(($# + 1))" "$MAP_GIT_REAL" "$@"
    compgen -e | while IFS= read -r name; do printf '%s=%s\0' "$name" "${!name}"; done
  } >"$box/ask" && : >"$box/out" && : >"$box/err" && : >"$box/code"; then
    # The words of git go through the file alone: tmux would expand a #(...) in them. In the two paths "#" is doubled.
    command="/usr/bin/env -i /usr/bin/perl $(_map_git_quoted "$WOLFMUX_HOME/map/map-git.pl") $(_map_git_quoted "$box")"
    # Opened before git runs: what a program puts in the place of these files is not read.
    {
      tmx run-shell "$command" >/dev/null 2>&1 </dev/null || true
      /bin/cat <&7 || true
      /bin/cat <&8 >&2 || true
      IFS= read -r code <&9 || true
    } 7<"$box/out" 8<"$box/err" 9<"$box/code"
  fi
  /bin/rm -rf "$box"
  case "$code" in
    "")
      printf 'git could not be run through the tmux server of Wolfmux.\n' >&2
      return 125
      ;;
    late)
      printf 'git did not end within %s seconds and was stopped.\n' "$MAP_GIT_SECONDS" >&2
      return 124
      ;;
  esac
  return "$code"
}

_map_git_quoted() { printf "'%s'" "$(printf '%s' "$1" | /usr/bin/sed "s/'/'\\\\''/g; s/#/##/g")"; }

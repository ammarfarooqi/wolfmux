#!/bin/bash
# get.sh — one-line installer for wolfmux (macOS).
#
#   curl -fsSL https://raw.githubusercontent.com/ammarfarooqi/wolfmux/main/get.sh | bash
#   curl -fsSL .../get.sh | bash -s -- --version v1.29.5     # pin a tag
#   curl -fsSL .../get.sh | bash -s -- --ref main            # the main branch, not a release
#
# It checks the machine, clones wolfmux into ~/.wolfmux/src (or updates the clone that is
# already there), checks out the newest release tag (vX.Y.Z) and runs ./install.sh from it. It installs no tools and never uses sudo.
# The only thing it ever deletes is its own half-made clone, the src.new.* folder that run made.
#
# Everything is in functions and the only call is the last line, so a download that stops
# half way runs nothing. Must stay correct under /bin/bash 3.2.
set -euo pipefail

usage() {
  cat <<'EOF'
get.sh: install or update wolfmux (macOS) in ~/.wolfmux/src

  curl -fsSL https://raw.githubusercontent.com/ammarfarooqi/wolfmux/main/get.sh | bash
  curl -fsSL https://raw.githubusercontent.com/ammarfarooqi/wolfmux/main/get.sh | bash -s -- [options] [-- install.sh options]

Options:
  --version <tag>   install that release (for example v1.29.5)
  --ref <ref>       install a tag, branch or commit (for example: main)
  (no option)       install the newest release, the highest vX.Y.Z tag
  -h, --help        show this help

Options after "--" go to ./install.sh (for example: -- --no-path).
EOF
}

say() { printf '%s\n' "$*"; }
die() { # <exit code> <line...>
  local code="$1"
  shift
  printf 'get.sh: %s\n' "$1" >&2
  shift
  [ "$#" -eq 0 ] || printf '  %s\n' "$@" >&2
  exit "$code"
}

# /usr/bin/git on a Mac without the Command Line Tools is a stub: it is on PATH, but running
# it only opens an install window. So ask xcode-select instead of running it.
have_git() {
  local path
  path="$(command -v git 2>/dev/null)" || return 1
  [ "$path" != "${WOLFMUX_GET_STUB_GIT:-/usr/bin/git}" ] || xcode-select -p >/dev/null 2>&1
}

check_machine() {
  [ "$(uname -s)" = Darwin ] || die 69 "wolfmux runs on macOS only (this is $(uname -s))."
  local missing="" brew=""
  have_git || missing="$missing git"
  command -v tmux >/dev/null 2>&1 || missing="$missing tmux"
  command -v jq >/dev/null 2>&1 || missing="$missing jq"
  [ -n "$missing" ] || return 0
  {
    say "get.sh: missing tools:$missing"
    say "Nothing was installed. Get them, then run this again:"
    case "$missing" in *" git"*) say "  git:   xcode-select --install" ;; esac
    case "$missing" in *" tmux"*) brew="$brew tmux" ;; esac
    case "$missing" in *" jq"*) brew="$brew jq" ;; esac
    if [ -n "$brew" ]; then
      say "  run:   brew install$brew"
      command -v brew >/dev/null 2>&1 || say "  Homebrew is not on your PATH; install it first: https://brew.sh"
    fi
  } >&2
  exit 69
}

# The half-made clone of this run, removed on any exit. Global: the trap outlives main's locals.
NEW_CLONE=""
cleanup() {
  case "$NEW_CLONE" in
    */.wolfmux/src.new.*) /bin/rm -rf "$NEW_CLONE" ;;
  esac
}

# Prints the commit <ref> means in the clone <dir>: a tag, else a branch of origin, else a commit id.
resolve_ref() { # <dir> <ref>
  git -C "$1" rev-parse --verify --quiet "refs/tags/$2^{commit}" && return 0
  git -C "$1" rev-parse --verify --quiet "refs/remotes/origin/$2^{commit}" && return 0
  case "$2" in *[!0-9a-f]*) return 1 ;; esac
  [ "${#2}" -ge 7 ] || return 1
  git -C "$1" rev-parse --verify --quiet "$2^{commit}"
}

# Prints the highest release tag in <dir>: exactly vX.Y.Z, digits only, compared as numbers.
newest_tag() { # <dir>
  git -C "$1" tag --list 'v*' | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' |
    sort -t. -k1.2,1n -k2,2n -k3,3n | tail -n 1
}

# An empty <ref> means the newest release tag. No such tag: stop, never fall back to main.
checkout_ref() { # <dir> <ref>
  local commit
  if [ -z "$2" ]; then
    set -- "$1" "$(newest_tag "$1")"
    [ -n "$2" ] || die 66 "no release tag (vX.Y.Z) found. Nothing was installed." \
      "To install the main branch instead: add --ref main"
    say "Installing release $2"
  fi
  commit="$(resolve_ref "$1" "$2")" || die 66 "no tag, branch or commit called '$2'. Nothing was installed."
  git -C "$1" checkout --quiet --detach "$commit" </dev/null || die 1 "could not check out '$2' in $1."
}

# The clone at <dest> is ours to update only if it is a real folder, cloned from <url>, with
# no edits in it. Anything else is left exactly as it is.
update_clone() { # <dest> <url> <ref>
  local dest="$1" url="$2" origin changes
  [ ! -L "$dest" ] && [ -d "$dest/.git" ] ||
    die 73 "$dest exists and is not a wolfmux clone made by get.sh." "Move it away, then run this again."
  origin="$(git -C "$dest" config --get remote.origin.url)" || origin=""
  [ "$origin" = "$url" ] ||
    die 73 "$dest was cloned from somewhere else: ${origin:-unknown}" "Move it away, then run this again."
  # get.sh always leaves a detached HEAD, so a branch means somebody else made or uses this clone.
  ! git -C "$dest" symbolic-ref -q HEAD >/dev/null ||
    die 73 "$dest is on a branch, so it is not a get.sh clone." "Move it away, then run this again."
  changes="$(git -C "$dest" status --porcelain)" || die 1 "git status failed in $dest."
  [ -z "$changes" ] ||
    die 73 "$dest has local changes, so it was not updated." "See them: git -C \"$dest\" status"
  say "Updating $dest"
  git -C "$dest" fetch --quiet --force --prune --tags origin </dev/null || die 1 "could not fetch from $url."
  checkout_ref "$dest" "$3"
}

new_clone() { # <dest> <url> <ref>
  NEW_CLONE="$(mktemp -d "$1.new.XXXXXX")" || die 73 "could not make a folder next to $1."
  say "Cloning wolfmux into $1"
  git clone --quiet "$2" "$NEW_CLONE" </dev/null || die 1 "could not clone $2."
  checkout_ref "$NEW_CLONE" "$3"
  [ ! -e "$1" ] && [ ! -L "$1" ] || die 73 "$1 appeared while cloning; run again."
  /bin/mv "$NEW_CLONE" "$1"
  NEW_CLONE=""
}

main() {
  [ "$(id -u)" -ne 0 ] || die 77 "Do not run get.sh as root or with sudo."
  local ref=""
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --ref | --version)
        [ "$#" -ge 2 ] || die 64 "$1 needs a value."
        [ -n "$2" ] || die 64 "$1 needs a value."
        ref="$2"
        shift 2
        ;;
      -h | --help)
        usage
        return 0
        ;;
      --)
        shift
        break
        ;;
      *) die 64 "unknown option: $1 (see --help)" ;;
    esac
  done
  # What is left in "$@" goes to install.sh.
  case "$ref" in -* | *[[:space:]]*) die 64 "not a usable ref: '$ref'" ;; esac

  # install.sh honours WOLFMUX_INSTALL_HOME, so the clone follows it.
  local home="${WOLFMUX_INSTALL_HOME:-${HOME:-}}"
  case "$home" in /?*) ;; *) die 78 "HOME is not set to a folder." ;; esac
  # WOLFMUX_GET_REPO is for the tests and for forks.
  local url="${WOLFMUX_GET_REPO:-https://github.com/ammarfarooqi/wolfmux.git}"
  local dest="$home/.wolfmux/src"

  check_machine
  # A caller's git environment must not point our commands at another repository.
  unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
  export GIT_TERMINAL_PROMPT=0

  /bin/mkdir -p "$home/.wolfmux"
  trap cleanup EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM HUP
  if [ -e "$dest" ] || [ -L "$dest" ]; then
    update_clone "$dest" "$url" "$ref"
  else
    new_clone "$dest" "$url" "$ref"
  fi

  local arg no_path=0
  for arg in ${1+"$@"}; do
    [ "$arg" != --no-path ] || no_path=1
  done

  say "Running install.sh"
  local rc=0
  /bin/bash "$dest/install.sh" "$@" </dev/null || rc=$?
  [ "$rc" -eq 0 ] || die "$rc" "install.sh failed (exit $rc). The clone is in $dest."

  say
  say "wolfmux is installed. Next:"
  local teamctl=teamctl
  if [ "$no_path" -eq 1 ]; then
    teamctl="~/bin/teamctl" # PATH was left alone, so the bare name would not be found
  else
    say "  - open a new terminal"
  fi
  say "  - $teamctl doctor                          # no \"!! WARNING !!\" lines = ready"
  say "  - cd /path/to/your/project && $teamctl start"
  say "To update later, run the same one-line command again."
}

{ main "$@"; }

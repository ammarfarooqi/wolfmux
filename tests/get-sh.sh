#!/bin/bash
# get-sh.sh — get.sh clones, updates and installs into a fake HOME from a local file://
# source. No network, nothing of yours is read or written, no team is started.
#
#   tests/get-sh.sh
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/wolfmux-getsh.XXXXXX")"
[ -d "$WORK" ] || exit 1
WORK="$(cd "$WORK" && pwd -P)"
trap '/bin/rm -rf "$WORK"' EXIT
SOCKETS="WOLFMUX_TMUX_SOCKET=wolfmux-test-getsh-$$ WOLFMUX_LEGACY_SOCKET=wolfmux-test-getsh-old-$$"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
unset WOLFMUX_INSTALL_HOME WOLFMUX_INSTALL_FORCE WOLFMUX_MIGRATING TMUX

passed=0
failed=0
check() { # <description> <command string>
  if eval "$2" >/dev/null 2>&1; then
    passed=$((passed + 1))
    printf '  pass  %s\n' "$1"
  else
    failed=$((failed + 1))
    printf '  FAIL  %s\n' "$1"
  fi
}

SRC="$WORK/source"
URL="file://$SRC"
LOG="$WORK/log"
FLAGS="-- --no-path --no-codex-rules --no-notifier-app"
/bin/mkdir -p "$SRC"
/bin/cp -R "$REPO/bin" "$REPO/config" "$REPO/claude" "$REPO/codex" "$REPO/install.sh" "$REPO/get.sh" "$SRC/"
(
  cd "$SRC" || exit 1
  git init -q && git symbolic-ref HEAD refs/heads/main && git add -A && git commit -qm one && git tag v0.0.1
) >/dev/null 2>&1 || { echo "could not build the source repo" >&2; exit 1; }

# get <home> [args...] — runs get.sh from the file; sets $RC, output in $LOG
get() {
  local h="$1"
  shift
  env HOME="$h" WOLFMUX_GET_REPO="$URL" $SOCKETS /bin/bash "$REPO/get.sh" "$@" >"$LOG" 2>&1
  RC=$?
}
head_of() { git -C "$1" rev-parse HEAD; }

# 1. a fresh install, piped into bash the way the one-liner does it
H="$WORK/home1"
/bin/mkdir -p "$H"
cat "$REPO/get.sh" | env HOME="$H" WOLFMUX_GET_REPO="$URL" $SOCKETS /bin/bash -s -- $FLAGS >"$LOG" 2>&1
RC=$?
D="$H/.wolfmux/src"
check "fresh install exits 0" '[ $RC -eq 0 ]'
check "clone is in ~/.wolfmux/src" '[ -d "$D/.git" ]'
check "install.sh ran" '[ -x "$H/bin/teamctl" ] && [ -d "$H/.config/wolfmux/lib" ]'
check "next steps are printed" 'grep -q "teamctl doctor" "$LOG" && grep -q "teamctl start" "$LOG"'
check "with --no-path the next steps use ~/bin/teamctl" 'grep -q "^  - ~/bin/teamctl doctor" "$LOG" && ! grep -qx "  - open a new terminal" "$LOG"'
check "no half-made clone is left" '[ -z "$(ls -d "$H"/.wolfmux/src.new.* 2>/dev/null)" ]'

check "a fresh install with one tag installs that tag" '[ "$(head_of "$D")" = "$(git -C "$SRC" rev-parse v0.0.1)" ] && grep -q "Installing release v0.0.1" "$LOG"'

# 2. run again after a new commit on main (no new tag): the default stays on the tag; --ref main moves
(cd "$SRC" && echo two >two.txt && git add -A && git commit -qm two) >/dev/null 2>&1
get "$H" $FLAGS
check "re-run exits 0" '[ $RC -eq 0 ]'
check "main ahead of the tag: the default stays on the tag" '[ "$(head_of "$D")" = "$(git -C "$SRC" rev-parse v0.0.1)" ] && [ "$(head_of "$D")" != "$(head_of "$SRC")" ]'
get "$H" --ref main $FLAGS
check "--ref main moves to the new commit" '[ $RC -eq 0 ] && [ "$(head_of "$D")" = "$(head_of "$SRC")" ]'

# 3. pinned tag, then back to main
get "$H" --version v0.0.1 $FLAGS
check "--version pins the tag" '[ $RC -eq 0 ] && [ "$(head_of "$D")" = "$(git -C "$SRC" rev-parse v0.0.1)" ]'
get "$H" --ref main $FLAGS
check "--ref main comes back" '[ $RC -eq 0 ] && [ "$(head_of "$D")" = "$(head_of "$SRC")" ]'
get "$H" --ref no-such-ref $FLAGS
check "unknown ref is refused" '[ $RC -eq 66 ] && grep -q "no-such-ref" "$LOG"'
get "$WORK/home-ref" --ref no-such-ref $FLAGS
check "unknown ref on a fresh home leaves no clone" '[ $RC -eq 66 ] && [ -z "$(ls -A "$WORK/home-ref/.wolfmux")" ]'

# 3b. the default is the newest vX.Y.Z tag: new clone and update
HT="$WORK/home-tag"
/bin/mkdir -p "$HT"
get "$HT" $FLAGS
check "new clone, main ahead of the tag: installs the tag, not main" '[ $RC -eq 0 ] && [ "$(head_of "$HT/.wolfmux/src")" = "$(git -C "$SRC" rev-parse v0.0.1)" ]'
(cd "$SRC" && git tag v1.29.9) >/dev/null 2>&1
get "$HT" $FLAGS
check "update: a new tag is picked up" '[ $RC -eq 0 ] && [ "$(head_of "$HT/.wolfmux/src")" = "$(git -C "$SRC" rev-parse v1.29.9)" ] && grep -q "Installing release v1.29.9" "$LOG"'
(cd "$SRC" && echo ten >ten.txt && git add -A && git commit -qm ten && git tag v1.29.10 &&
  echo rc >rc.txt && git add -A && git commit -qm rc && git tag v2.0.0-rc1 &&
  echo more >more.txt && git add -A && git commit -qm more) >/dev/null 2>&1
get "$HT" $FLAGS
check "update: v1.29.10 beats v1.29.9 and v2.0.0-rc1 is ignored" '[ $RC -eq 0 ] && [ "$(head_of "$HT/.wolfmux/src")" = "$(git -C "$SRC" rev-parse v1.29.10)" ] && grep -q "Installing release v1.29.10$" "$LOG"'
HT2="$WORK/home-tag2"
/bin/mkdir -p "$HT2"
get "$HT2" $FLAGS
check "new clone: v1.29.10 beats v1.29.9 and v2.0.0-rc1 is ignored" '[ $RC -eq 0 ] && [ "$(head_of "$HT2/.wolfmux/src")" = "$(git -C "$SRC" rev-parse v1.29.10)" ]'
get "$HT2" --ref main $FLAGS
check "--ref main still gives main" '[ $RC -eq 0 ] && [ "$(head_of "$HT2/.wolfmux/src")" = "$(head_of "$SRC")" ]'
get "$HT2" --version v2.0.0-rc1 $FLAGS
check "--version can still ask for an -rc tag" '[ $RC -eq 0 ] && [ "$(head_of "$HT2/.wolfmux/src")" = "$(git -C "$SRC" rev-parse v2.0.0-rc1)" ]'
# no tag at all (only an -rc one): stop, install nothing, do not fall back to main
NOTAG="$WORK/notag"
/bin/cp -R "$SRC" "$NOTAG"
(cd "$NOTAG" && git tag -d v0.0.1 v1.29.9 v1.29.10) >/dev/null 2>&1
HN="$WORK/home-notag"
/bin/mkdir -p "$HN"
env HOME="$HN" WOLFMUX_GET_REPO="file://$NOTAG" $SOCKETS /bin/bash "$REPO/get.sh" $FLAGS >"$LOG" 2>&1
RC=$?
check "no release tag: stops, says so, installs nothing, leaves no clone" '[ $RC -eq 66 ] && grep -q "no release tag" "$LOG" && [ -z "$(ls -A "$HN/.wolfmux")" ] && [ ! -e "$HN/bin" ]'
env HOME="$HN" WOLFMUX_GET_REPO="file://$NOTAG" $SOCKETS /bin/bash "$REPO/get.sh" --ref main $FLAGS >"$LOG" 2>&1
RC=$?
check "no release tag: --ref main still works" '[ $RC -eq 0 ] && [ "$(head_of "$HN/.wolfmux/src")" = "$(head_of "$NOTAG")" ]'
(cd "$NOTAG" && git tag -d v2.0.0-rc1) >/dev/null 2>&1
env HOME="$HN" WOLFMUX_GET_REPO="file://$NOTAG" $SOCKETS /bin/bash "$REPO/get.sh" $FLAGS >"$LOG" 2>&1
RC=$?
check "no release tag on an update: stops and leaves the clone as it was" '[ $RC -eq 66 ] && [ "$(head_of "$HN/.wolfmux/src")" = "$(head_of "$NOTAG")" ]'
get "$HT" --ref "" $FLAGS
check "an empty --ref is refused" '[ $RC -eq 64 ]'

# 4. what is already there is never overwritten
echo mine >>"$D/install.sh"
get "$H" $FLAGS
check "local changes stop the update and stay" '[ $RC -eq 73 ] && grep -qx mine "$D/install.sh"'
H2="$WORK/home2"
/bin/mkdir -p "$H2/.wolfmux/src"
echo keep >"$H2/.wolfmux/src/file"
get "$H2" $FLAGS
check "a folder that is not our clone is refused and kept" '[ $RC -eq 73 ] && [ -f "$H2/.wolfmux/src/file" ]'
H3="$WORK/home3"
/bin/mkdir -p "$H3/.wolfmux"
git clone -q "$SRC" "$H3/.wolfmux/src"
git -C "$H3/.wolfmux/src" checkout -q --detach # so only the origin check can refuse it
get "$H3" $FLAGS
check "a clone of another origin is refused" '[ $RC -eq 73 ] && [ ! -e "$H3/bin" ]'

H7="$WORK/home7"
/bin/mkdir -p "$H7/.wolfmux"
git clone -q "$URL" "$H7/.wolfmux/src"
get "$H7" $FLAGS
check "a clone on a branch is refused" '[ $RC -eq 73 ] && grep -q "on a branch" "$LOG" && [ ! -e "$H7/bin" ]'

# A symlink to a clean, detached clone of the same origin: only the symlink check can refuse it.
OTHER="$WORK/other-clone"
git clone -q "$URL" "$OTHER"
git -C "$OTHER" checkout -q --detach
before="$(head_of "$OTHER")"
(cd "$SRC" && echo three >three.txt && git add -A && git commit -qm three) >/dev/null 2>&1
H8="$WORK/home8"
/bin/mkdir -p "$H8/.wolfmux"
ln -s "$OTHER" "$H8/.wolfmux/src"
get "$H8" $FLAGS
check "a symlinked clone is refused and not moved" '[ $RC -eq 73 ] && [ "$(head_of "$OTHER")" = "$before" ] && [ ! -e "$H8/bin" ]'

get "$H" --ref --upload-pack=x $FLAGS
check "an option-looking ref is refused" '[ $RC -eq 64 ]'

# 5. failures install nothing
env HOME="$WORK/home4" WOLFMUX_GET_REPO="file://$WORK/nothing-here" $SOCKETS /bin/bash "$REPO/get.sh" >"$LOG" 2>&1
RC=$?
check "a failed clone exits non-zero and leaves no clone" '[ $RC -ne 0 ] && [ -z "$(ls -A "$WORK/home4/.wolfmux")" ]'

# A PATH with only the basics: git, tmux and jq are missing.
FAKE="$WORK/fakebin"
/bin/mkdir -p "$FAKE"
ln -s /bin/bash "$FAKE/bash"
ln -s /usr/bin/uname "$FAKE/uname"
ln -s /usr/bin/id "$FAKE/id"
env HOME="$WORK/home5" PATH="$FAKE" /bin/bash "$REPO/get.sh" >"$LOG" 2>&1
RC=$?
check "missing tools are named" '[ $RC -eq 69 ] && grep -q "missing tools: git tmux jq" "$LOG"'
check "it says how to get them" 'grep -q "xcode-select --install" "$LOG" && grep -q "brew install tmux jq" "$LOG"'
check "nothing is written when tools are missing" '[ ! -e "$WORK/home5" ]'

# git is the "stub" and xcode-select fails, as on a Mac without the Command Line Tools.
STUB="$WORK/stubbin"
/bin/mkdir -p "$STUB"
ln -s /bin/bash "$STUB/bash"
ln -s /usr/bin/uname "$STUB/uname"
ln -s /usr/bin/id "$STUB/id"
printf '#!/bin/bash\nexit 0\n' >"$STUB/git"
printf '#!/bin/bash\nexit 1\n' >"$STUB/xcode-select"
chmod +x "$STUB/git" "$STUB/xcode-select"
env HOME="$WORK/home9" PATH="$STUB" WOLFMUX_GET_STUB_GIT="$STUB/git" /bin/bash "$REPO/get.sh" >"$LOG" 2>&1
RC=$?
check "a git stub without the Command Line Tools counts as missing" '[ $RC -eq 69 ] && grep -q "missing tools: git tmux jq" "$LOG"'

ROOTFAKE="$WORK/rootbin"
/bin/mkdir -p "$ROOTFAKE"
printf '#!/bin/bash\necho 0\n' >"$ROOTFAKE/id"
chmod +x "$ROOTFAKE/id"
env HOME="$WORK/home10" PATH="$ROOTFAKE:$PATH" WOLFMUX_GET_REPO="$URL" $SOCKETS /bin/bash "$REPO/get.sh" $FLAGS >"$LOG" 2>&1
RC=$?
check "root is refused" '[ $RC -eq 77 ] && [ ! -e "$WORK/home10" ]'

/bin/rm "$FAKE/uname"
printf '#!/bin/bash\necho Linux\n' >"$FAKE/uname"
chmod +x "$FAKE/uname"
env HOME="$WORK/home6" PATH="$FAKE" /bin/bash "$REPO/get.sh" >"$LOG" 2>&1
RC=$?
check "not macOS is refused" '[ $RC -eq 69 ] && grep -q "macOS only" "$LOG"'

# 6. a download cut off anywhere before the end runs nothing
size=$(wc -c <"$REPO/get.sh")
cut_ran=0
for short in 3 12 40 200 900; do
  head -c $((size - short)) "$REPO/get.sh" |
    env HOME="$WORK/home-cut" WOLFMUX_GET_REPO="$URL" $SOCKETS /bin/bash >/dev/null 2>&1
  [ ! -e "$WORK/home-cut" ] || cut_ran=1
done
check "a half download does nothing" '[ $cut_ran -eq 0 ]'

echo "result: $passed passed, $failed failed"
[ "$failed" -eq 0 ]

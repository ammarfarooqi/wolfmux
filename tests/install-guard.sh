#!/bin/bash
# install-guard.sh — install.sh refuses a tree that mixes the old and the new history, or holds
# a conflict marker (t117). Everything runs on a throwaway copy of the source and a throwaway
# WOLFMUX_INSTALL_HOME; nothing of yours is read or written, no team is started.
#
#   tests/install-guard.sh
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/wolfmux-iguard.XXXXXX")"
[ -d "$WORK" ] || exit 1
trap '/bin/rm -rf "$WORK"' EXIT
SOCKETS="WOLFMUX_TMUX_SOCKET=wolfmux-test-iguard-$$ WOLFMUX_LEGACY_SOCKET=wolfmux-test-iguard-old-$$"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t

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

n=0
new_src() { # prints a fresh copy of what install.sh reads, as a git repo with one commit
  n=$((n + 1))
  local s="$WORK/src$n"
  /bin/mkdir -p "$s"
  /bin/cp -R "$REPO/bin" "$REPO/config" "$REPO/claude" "$REPO/codex" "$REPO/install.sh" "$s/"
  ( cd "$s" && git init -q && git add -A && git commit -qm base ) >/dev/null 2>&1
  printf '%s' "$s"
}
# run_install <src> <log> [env...] — installs into a fresh home, sets $HOME_N and $RC
run_install() {
  local s="$1" log="$2"
  shift 2
  HOME_N="$WORK/home$n-$RANDOM"
  env WOLFMUX_INSTALL_HOME="$HOME_N" $SOCKETS "$@" "$s/install.sh" --no-path --no-codex-rules --no-notifier-app >"$log" 2>&1
  RC=$?
}
home_files() { [ -d "$1" ] && find "$1" -type f | wc -l | tr -d ' ' || echo 0; }

# 1. clean tree installs
S="$(new_src)"
run_install "$S" "$WORK/l1.log"
check "clean tree installs" "[ $RC -eq 0 ] && [ -x '$HOME_N/bin/teamctl' ]"
CLEAN_FILES="$(home_files "$HOME_N")"

# 2. conflict marker in an installed file
S="$(new_src)"
printf '<<<<<<< HEAD\nold\n=======\nnew\n>>>>>>> origin/main\n' >>"$S/config/wolfmux/lib/common.sh"
run_install "$S" "$WORK/l2.log"
check "conflict marker: refused" "[ $RC -ne 0 ]"
check "conflict marker: the message names the file and line" "grep -q 'config/wolfmux/lib/common.sh:[0-9]' '$WORK/l2.log'"
check "conflict marker: the message gives the fix" "grep -q 'git reset --hard origin' '$WORK/l2.log' && grep -q 'rewritten on 2026-12-08' '$WORK/l2.log'"
check "conflict marker: nothing was copied" "[ \"\$(home_files '$HOME_N')\" = 0 ]"

# 3. marker in bin/ too
S="$(new_src)"
printf '>>>>>>> abc\n' >>"$S/bin/teamctl"
run_install "$S" "$WORK/l3.log"
check "conflict marker in bin/: refused" "[ $RC -ne 0 ] && grep -q 'bin/teamctl:' '$WORK/l3.log'"

# 4. a lone ======= line is fine
S="$(new_src)"
printf '# notes\n=======\n' >>"$S/config/wolfmux/lib/common.sh"
run_install "$S" "$WORK/l4.log"
check "a lone ======= line does not refuse" "[ $RC -eq 0 ]"

# 5. MERGE_HEAD present
S="$(new_src)"
git -C "$S" rev-parse HEAD >"$S/.git/MERGE_HEAD"
run_install "$S" "$WORK/l5.log"
check "open merge: refused, nothing copied" "[ $RC -ne 0 ] && grep -q 'merge, rebase or cherry-pick' '$WORK/l5.log' && [ \"\$(home_files '$HOME_N')\" = 0 ]"

# 6. unmerged path
S="$(new_src)"
(
  cd "$S" || exit 1
  git checkout -qb side && echo a >f && git add f && git commit -qm a
  git checkout -q - && echo b >f && git add f && git commit -qm b
  git merge side >/dev/null 2>&1
  true
) >/dev/null 2>&1
run_install "$S" "$WORK/l6.log"
check "unmerged paths (conflicting merge): refused" "[ $RC -ne 0 ]"

# 7. old commit an ancestor of HEAD / present but not an ancestor
S="$(new_src)"
OLD="$(git -C "$S" rev-parse HEAD)"
( cd "$S" && echo x >g && git add g && git commit -qm next ) >/dev/null 2>&1
run_install "$S" "$WORK/l7.log" WOLFMUX_OLD_HISTORY_COMMIT="$OLD"
check "old commit below HEAD: refused, names it, nothing copied" "[ $RC -ne 0 ] && grep -q 'before the rewrite' '$WORK/l7.log' && [ \"\$(home_files '$HOME_N')\" = 0 ]"
S="$(new_src)"
( cd "$S" && git checkout -qb other && echo y >h && git add h && git commit -qm other && OTHER="$(git rev-parse HEAD)" && git checkout -q - && printf '%s' "$OTHER" >"$WORK/other.id" ) >/dev/null 2>&1
run_install "$S" "$WORK/l8.log" WOLFMUX_OLD_HISTORY_COMMIT="$(cat "$WORK/other.id")"
check "old commit present but not an ancestor: installs" "[ $RC -eq 0 ]"
run_install "$S" "$WORK/l8b.log" WOLFMUX_OLD_HISTORY_COMMIT=0123456789abcdef0123456789abcdef01234567
check "old commit absent: installs" "[ $RC -eq 0 ]"

# 9. no .git: only the marker check
S="$(new_src)"
/bin/rm -rf "$S/.git"
run_install "$S" "$WORK/l9.log" WOLFMUX_OLD_HISTORY_COMMIT=0123
check "tarball (no .git): installs" "[ $RC -eq 0 ]"
S="$(new_src)"
/bin/rm -rf "$S/.git"
printf '<<<<<<< x\n' >>"$S/bin/claude-glm"
run_install "$S" "$WORK/l9b.log"
check "tarball (no .git) with a marker: refused" "[ $RC -ne 0 ]"

# 10. force
S="$(new_src)"
printf '<<<<<<< x\n' >>"$S/bin/claude-glm"
run_install "$S" "$WORK/l10.log" WOLFMUX_INSTALL_FORCE=1
check "WOLFMUX_INSTALL_FORCE=1: installs and says it skipped the checks" "[ $RC -eq 0 ] && grep -q 'WOLFMUX_INSTALL_FORCE=1: the tree checks were skipped' '$WORK/l10.log'"

# 11. same files as a clean install
S="$(new_src)"
run_install "$S" "$WORK/l11.log" WOLFMUX_INSTALL_FORCE=1
check "forced and clean installs copy the same number of files" "[ \"\$(home_files '$HOME_N')\" = '$CLEAN_FILES' ]"

echo
echo "result: $passed passed, $failed failed"
[ "$failed" -eq 0 ]

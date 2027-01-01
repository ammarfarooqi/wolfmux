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
export PATH="$PATH:/opt/homebrew/bin:/usr/local/bin" # install.sh wants tmux and jq; a contract check has a bare PATH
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
  local s
  s="$(mktemp -d "$WORK/src.XXXXXX")" # not a counter: this runs in a subshell, a counter would reset
  n=$RANDOM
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

# The upgrades of part 15 take the longest, so they run beside the parts below; part 15 judges them.
#
# An upgrade while teamctl is in use (t647): teams call teamctl all the time, hooks included, so no
# call may fail while install.sh runs: neither for a library that is not there yet, nor for a file
# that is half written. The old version is the last one without the map (lib/map.sh is new since then).
OLD_COMMIT=8a1ccb5
UPGRADES=3
LOOPS="help guard help"
# The files after which install.sh is stopped (SIGSTOP) for the time of two calls. A call needs up to
# a second to get to its libraries, longer than the 0.4 s in which the old install.sh had teamctl
# without lib/map.sh: loops alone mostly missed it.
HOLD_AFTER="bin/teamctl lib/agents.sh lib/map.sh" # each is new or changed since the old version
INSTALL_FLAGS="--no-path --no-codex-rules --no-notifier-app"
OLD_SRC="$WORK/old-src"
OLD_HOME="$WORK/old-home"
UP="$WORK/up" # UP/<round>: the upgraded home, .log, .rc; UP/calls: one line per teamctl call
/bin/mkdir -p "$OLD_SRC" "$UP/calls"
git -C "$REPO" archive "$OLD_COMMIT" bin config claude codex install.sh 2>/dev/null | tar -x -C "$OLD_SRC" 2>/dev/null

install_into() { # <src> <home> <log>
  env WOLFMUX_INSTALL_HOME="$2" $SOCKETS "$1/install.sh" $INSTALL_FLAGS >"$3" 2>&1
}
in_home() { # <home> <command...> — the command as somebody whose wolfmux lives in that home
  local h="$1"
  shift
  # run from an agent's pane, the calls must not reach that agent's team
  env -u WOLFMUX_RUN_DIR -u WOLFMUX_TEAM -u TMUX -u TMUX_PANE \
    HOME="$h" WOLFMUX_HOME="$h/.config/wolfmux" WOLFMUX_BIN_DIR="$h/bin" WOLFMUX_DATA="$h/.wolfmux" $SOCKETS "$@"
}
HOOK_JSON='{"tool_name":"Read","tool_input":{"file_path":"/x"},"cwd":"/"}'
BROKEN='missing |syntax error|command not found|unbound variable|No such file'
one_call() { # <home> <help|guard> <results file> — adds one line: "ok" or "bad <exit code> <first error>"
  local err rc
  if [ "$2" = help ]; then
    err="$(in_home "$1" "$1/bin/teamctl" help 2>&1 >/dev/null </dev/null)"
  else # what the PreToolUse hook runs, with a harmless call
    err="$(printf '%s' "$HOOK_JSON" | in_home "$1" "$1/bin/teamctl" _guard 2>&1 >/dev/null)"
  fi
  rc=$?
  if [ "$rc" -ne 0 ] || printf '%s' "$err" | grep -qE "$BROKEN"; then
    printf 'bad %s %s\n' "$rc" "$(printf '%s' "$err" | grep -E "$BROKEN" | head -1 | sed "s|$1|~|g")" >>"$3"
  else
    echo ok >>"$3"
  fi
}
call_loop() { # <home> <help|guard> <results file> <stop file>
  while [ ! -e "$4" ]; do one_call "$1" "$2" "$3"; done
}
hold_after() { # <installer pid> <home> <log> <file> <results file> — two calls while install.sh stands still
  until grep -q "installed: .*/$4\$" "$3" 2>/dev/null; do
    kill -0 "$1" 2>/dev/null || return 0
    sleep 0.02
  done
  kill -STOP "$1" 2>/dev/null || return 0
  one_call "$2" help "$5" &
  one_call "$2" guard "$5"
  wait $!
  kill -CONT "$1"
}
upgrade_in_use() { # <src> <round> — upgrades a copy of the old home while loops call its teamctl
  local h="$UP/$2" kind file i=0 pids="" installer
  /bin/cp -Rp "$OLD_HOME" "$h"
  for kind in $LOOPS; do
    i=$((i + 1))
    call_loop "$h" "$kind" "$UP/calls/$2-$i" "$UP/$2.stop" &
    pids="$pids $!"
    sleep 0.2 # out of step, or all of them would start their calls together and miss a short window
  done
  env WOLFMUX_INSTALL_HOME="$h" $SOCKETS "$1/install.sh" $INSTALL_FLAGS >"$UP/$2.log" 2>&1 &
  installer=$!
  file="$(printf '%s\n' $HOLD_AFTER | sed -n "$2p")" # another file in every round
  hold_after "$installer" "$h" "$UP/$2.log" "$file" "$UP/calls/$2-held"
  wait "$installer"
  echo $? >"$UP/$2.rc"
  : >"$UP/$2.stop"
  # shellcheck disable=SC2086
  wait $pids
}
upgrades() { # <src>
  local round
  install_into "$OLD_SRC" "$OLD_HOME" "$WORK/old.log" || return 1
  for round in $(seq 1 "$UPGRADES"); do upgrade_in_use "$1" "$round"; done
}
UPGRADES_PID=""
if [ -f "$OLD_SRC/install.sh" ]; then
  upgrades "$(new_src)" &
  UPGRADES_PID=$!
fi

# 1. clean tree installs
S="$(new_src)"
run_install "$S" "$WORK/l1.log"
check "clean tree installs" "[ $RC -eq 0 ] && [ -x '$HOME_N/bin/teamctl' ]"
check "clean tree omits the Breaker test module" "[ ! -e '$HOME_N/.config/wolfmux/map/test_breaker.py' ]"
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

# 12. rebase in progress, cherry-pick in progress, unmerged paths without MERGE_HEAD
S="$(new_src)"
/bin/mkdir -p "$S/.git/rebase-merge"
run_install "$S" "$WORK/l12.log"
check "rebase in progress: refused, nothing copied" "[ $RC -ne 0 ] && grep -q 'merge, rebase or cherry-pick' '$WORK/l12.log' && [ \"\$(home_files '$HOME_N')\" = 0 ]"
S="$(new_src)"
git -C "$S" rev-parse HEAD >"$S/.git/CHERRY_PICK_HEAD"
run_install "$S" "$WORK/l13.log"
check "cherry-pick in progress: refused, nothing copied" "[ $RC -ne 0 ] && grep -q 'merge, rebase or cherry-pick' '$WORK/l13.log' && [ \"\$(home_files '$HOME_N')\" = 0 ]"
S="$(new_src)"
(
  cd "$S" || exit 1
  git checkout -qb side && echo a >f && git add f && git commit -qm a
  git checkout -q - && echo b >f && git add f && git commit -qm b
  git merge side >/dev/null 2>&1
  /bin/rm -f .git/MERGE_HEAD .git/MERGE_MSG .git/MERGE_MODE
  true
) >/dev/null 2>&1
check "setup: unmerged paths remain without MERGE_HEAD" "[ ! -e '$S/.git/MERGE_HEAD' ] && [ -n \"\$(git -C '$S' diff --name-only --diff-filter=U)\" ]"
run_install "$S" "$WORK/l14.log"
check "unmerged paths without MERGE_HEAD: refused" "[ $RC -ne 0 ] && grep -q 'merge, rebase or cherry-pick' '$WORK/l14.log'"

# 13. a marker in claude/ and in codex/ (both are installed from)
S="$(new_src)"
printf '<<<<<<< x\n' >>"$S/codex/wolfmux.rules.template"
run_install "$S" "$WORK/l15.log"
check "conflict marker in codex/: refused" "[ $RC -ne 0 ] && grep -q 'codex/wolfmux.rules.template:' '$WORK/l15.log'"
S="$(new_src)"
printf '<<<<<<< x\n' >>"$S/claude/permissions.json"
run_install "$S" "$WORK/l16.log"
check "conflict marker in claude/: refused" "[ $RC -ne 0 ] && grep -q 'refusing.*claude/permissions.json:' '$WORK/l16.log'"

# 14. a tarball unpacked INSIDE another repository that has an open merge: installs, never judged by it
OUTER="$WORK/outer"
/bin/mkdir -p "$OUTER"
( cd "$OUTER" && git init -q && echo o >o && git add o && git commit -qm o ) >/dev/null 2>&1
git -C "$OUTER" rev-parse HEAD >"$OUTER/.git/MERGE_HEAD"
S="$OUTER/wolfmux"
/bin/mkdir -p "$S"
/bin/cp -R "$REPO/bin" "$REPO/config" "$REPO/claude" "$REPO/codex" "$REPO/install.sh" "$S/"
run_install "$S" "$WORK/l17.log"
check "tarball inside another repo with an open merge: installs" "[ $RC -eq 0 ] && ! grep -q 'refusing' '$WORK/l17.log'"
# the same enclosed folder still gets the marker check
printf '<<<<<<< x\n' >>"$S/bin/teamctl"
run_install "$S" "$WORK/l18.log"
check "tarball inside another repo: marker still refused, reset text not about this case" "[ $RC -ne 0 ] && grep -q 'bin/teamctl:' '$WORK/l18.log'"
# a git worktree of a clean repo (.git is a file) still counts as its own top
S="$(new_src)"
git -C "$S" worktree add -q "$WORK/wt" -b wtb >/dev/null 2>&1
git -C "$WORK/wt" rev-parse HEAD >/dev/null 2>&1 && git -C "$S" rev-parse HEAD >"$WORK/wt.head"
GD="$(git -C "$WORK/wt" rev-parse --git-dir)"
cp "$WORK/wt.head" "$GD/MERGE_HEAD"
run_install "$WORK/wt" "$WORK/l19.log"
check "git worktree with an open merge: refused" "[ $RC -ne 0 ] && grep -q 'merge, rebase or cherry-pick' '$WORK/l19.log'"

# 15. the upgrades that ran beside all this
check "upgrade: the old version $OLD_COMMIT is in this clone (needs the full history)" "[ -n '$UPGRADES_PID' ]"
if [ -n "$UPGRADES_PID" ]; then
  wait "$UPGRADES_PID"
  check "upgrade: the old version installs, without lib/map.sh" "[ -x '$OLD_HOME/bin/teamctl' ] && [ ! -e '$OLD_HOME/.config/wolfmux/lib/map.sh' ]"
  total="$(cat "$UP"/calls/* | wc -l | tr -d ' ')"
  bad="$(cat "$UP"/calls/* | grep -c '^bad')"
  echo "  $UPGRADES upgrades, $total teamctl calls meanwhile, $bad failed"
  cat "$UP"/calls/* | grep '^bad' | sort | uniq -c | head -5
  check "upgrade: every upgrade succeeds" "[ \"\$(cat '$UP'/*.rc | grep -c '^0\$')\" = $UPGRADES ]"
  check "upgrade: install.sh was held once in every upgrade" "[ \"\$(cat '$UP'/calls/*-held | wc -l | tr -d ' ')\" = $((UPGRADES * 2)) ]"
  check "upgrade: enough calls ran to mean something" "[ $total -ge $((UPGRADES * 5)) ]"
  check "upgrade: no teamctl call fails while install.sh runs" "[ $bad -eq 0 ]"
  # the loops can miss a short window by luck; the order cannot
  check "upgrade: bin/teamctl is the last file to go in" "grep 'installed: ' '$UP/1.log' | tail -1 | grep -q '/bin/teamctl\$'"
  H="$UP/1"
  check "upgrade: no temporary file stays behind" "[ -z \"\$(find '$H' -name '.wolfmux-install.*')\" ]"
  check "upgrade: the modes are 755 for teamctl and 644 for a library" "[ \"\$(stat -f %Lp '$H/bin/teamctl')\" = 755 ] && [ \"\$(stat -f %Lp '$H/.config/wolfmux/lib/map.sh')\" = 644 ]"
  check "upgrade: the previous teamctl is kept, not executable" "[ \"\$(find '$H/.wolfmux/backups' -path '*/bin/teamctl' -perm 600 | wc -l | tr -d ' ')\" = 1 ]"
  # the state in between: the new libraries under the old teamctl
  /bin/cp -p "$OLD_HOME/bin/teamctl" "$H/bin/teamctl"
  one_call "$H" help "$WORK/mix"
  one_call "$H" guard "$WORK/mix"
  check "upgrade: the old teamctl works with the new libraries" "[ \"\$(grep -c '^ok' '$WORK/mix')\" = 2 ]"
fi

echo
echo "result: $passed passed, $failed failed"
[ "$failed" -eq 0 ]

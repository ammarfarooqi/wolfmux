#!/bin/bash
# tests/operator.sh — lib/operator.sh: operator_is_human reads the process tree, never the
# environment; operator_confirm reads one word from the terminal, never from stdin. Standalone: the
# ps table, the pane pids and the terminal are function seams, so no tmux and no real tty.
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/wm-operator.XXXXXX")"
WORK="$(cd -P "$WORK" && pwd -P)"
export WOLFMUX_HOME="$REPO/config/wolfmux"
export WOLFMUX_DATA="$WORK/data"
unset BASH_ENV ENV

for module in provider-env common; do
  # shellcheck source=/dev/null
  . "$WOLFMUX_HOME/lib/$module.sh"
done
# shellcheck source=/dev/null
. "$WOLFMUX_HOME/lib/operator.sh"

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
cleanup() { /bin/rm -rf "$WORK"; }
trap cleanup EXIT

ME=$$
TERMINAL="1 0 /sbin/launchd
500 1 /System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal
600 500 login -pf someone
700 600 -zsh"
TMUXSRV="1 0 /sbin/launchd
400 1 /opt/homebrew/bin/tmux -L wolfmux new-session -d
410 400 -zsh"

walk() { # <table> <self> [<panes>] — the exit code of _op_walk
  local rc=0
  printf '%s\n' "$1" | OP_PANES="${3:-}" _op_walk "$2" || rc=$?
  printf '%s\n' "$rc"
}

echo "== 1. the walk"
check "Terminal > login > zsh > teamctl: human (0)" '[ "$(walk "$TERMINAL
900 700 /bin/bash /usr/local/bin/teamctl cto grant ." 900)" = 0 ]'
check "iTerm2 and sshd are anchors too" '[ "$(walk "1 0 launchd
50 1 /Applications/iTerm.app/Contents/MacOS/iTerm2
51 50 -zsh
52 51 bash teamctl" 52)" = 0 ] && [ "$(walk "1 0 launchd
60 1 /usr/sbin/sshd -D
61 60 sshd-session: me
62 61 -bash
63 62 bash teamctl" 63)" = 0 ]'
check "a Wolfmux pane pid among the parents: 1" '[ "$(walk "$TMUXSRV
900 410 bash teamctl" 900 "410")" = 1 ]'
check "a pane pid wins even below an anchor" '[ "$(walk "$TERMINAL
900 700 bash teamctl" 900 "300
700")" = 1 ]'
check "claude among the parents: 2" '[ "$(walk "$TERMINAL
800 700 /Users/x/.local/bin/claude --settings {}
850 800 /bin/bash -c teamctl
900 850 bash teamctl" 900)" = 2 ]'
check "node running claude, and codex: 2" '[ "$(walk "$TERMINAL
800 700 node /usr/local/bin/claude
900 800 bash teamctl" 900)" = 2 ] && [ "$(walk "$TERMINAL
800 700 /opt/homebrew/bin/codex exec
900 800 bash teamctl" 900)" = 2 ]'
check "the npm package path of claude-code: 2" '[ "$(walk "$TERMINAL
800 700 node /x/lib/node_modules/@anthropic-ai/claude-code/cli.js
900 800 bash teamctl" 900)" = 2 ]'
check "detached with (cmd &): parent launchd, no anchor: 4" '[ "$(walk "1 0 /sbin/launchd
900 1 bash teamctl" 900)" = 4 ]'
check "a plain (non-Wolfmux) tmux server is no anchor: 4" '[ "$(walk "1 0 launchd
400 1 tmux -L mine new -d
410 400 -zsh
900 410 bash teamctl" 900)" = 4 ]'
check "script(1) gives a tty but no anchor: 4" '[ "$(walk "1 0 launchd
300 1 script -q /dev/null bash teamctl
900 300 bash teamctl" 900)" = 4 ]'
check "the caller is not in the table: 3" '[ "$(walk "$TERMINAL" 900)" = 3 ]'
check "a parent loop: 3" '[ "$(walk "1 0 launchd
901 902 bash
902 901 bash" 901)" = 3 ]'
check "a garbage table: 3" '[ "$(walk "pid ppid args
x y z" 900)" = 3 ]'

echo "== 2. operator_is_human ignores the environment"
_op_pane_pids() { printf '%s\n' "${STUB_PANES:-}"; }
_op_ps_table() { printf '%s\n' "$STUB_TABLE"; }
STUB_TABLE="$TMUXSRV
$ME 410 bash teamctl"
STUB_PANES=410
check "in an agent pane: not human" '! operator_is_human && printf "%s\n" "$OPERATOR_WHY" | grep -q "Wolfmux pane"'
check "TEAM_ROLE and TMUX_PANE unset change nothing (the env -u bypass)" '(unset TEAM_ROLE TMUX_PANE TMUX BEADS_ACTOR WOLFMUX_TEAM; ! operator_is_human)'
check "a TMUX_TMPDIR or WOLFMUX_TMUX_SOCKET of the agent's choosing changes nothing here" '(TMUX_TMPDIR=/nowhere WOLFMUX_TMUX_SOCKET=bogus; ! operator_is_human)'
STUB_TABLE="$TERMINAL
$ME 700 bash teamctl"
STUB_PANES=""
check "in a Terminal window: human" 'operator_is_human'
check "TEAM_ROLE set in a Terminal window changes nothing either way" '(TEAM_ROLE=lead TMUX_PANE=%3; operator_is_human)'
check "BASH_ENV set: not human (a script ran before this code)" '(BASH_ENV=/tmp/x; ! operator_is_human) && (BASH_ENV=/tmp/x; operator_is_human; printf "%s\n" "$OPERATOR_WHY") | grep -q BASH_ENV'
STUB_TABLE="$TERMINAL
800 700 /Users/x/.local/bin/claude
$ME 800 bash teamctl"
check "under claude in a Terminal window: not human" '! operator_is_human && printf "%s\n" "$OPERATOR_WHY" | grep -q "agent CLI"'
STUB_TABLE="1 0 launchd
$ME 1 bash teamctl"
check "detached: not human, and says so" '! operator_is_human && printf "%s\n" "$OPERATOR_WHY" | grep -q "detached"'
STUB_TABLE=""
check "ps fails: not human" '! operator_is_human && printf "%s\n" "$OPERATOR_WHY" | grep -q "could not be read"'

echo "== 2b. operator_in_check_run (t53 fix 1)"
cwalk() { local rc=0; printf '%s\n' "$1" | _op_check_walk "$2" || rc=$?; printf '%s\n' "$rc"; }
LEADPANE="$TMUXSRV
500 410 /bin/bash /x/teamctl verify t5
510 500 /usr/bin/perl -e \\012use strict; WOLFMUX_CHECK_RUNNER 600 /tmp/out /bin/bash -c -- npm test
520 510 /bin/bash -c -- npm test"
check "a check below the runner's perl: 0" '[ "$(cwalk "$LEADPANE
900 520 env TEAM_ROLE=lead teamctl accept t5" 900)" = 0 ]'
check "the lead's own command beside it: 1" '[ "$(cwalk "$LEADPANE
900 410 bash teamctl accept t5" 900)" = 1 ]'
check "the marker in a non-perl argv (a note text) does not count" '[ "$(cwalk "$TMUXSRV
900 410 bash teamctl note t5 WOLFMUX_CHECK_RUNNER" 900)" = 1 ]'
check "the caller missing from the table: not 1 (fail closed)" '[ "$(cwalk "$TMUXSRV" 900)" = 3 ]'
STUB_TABLE="$LEADPANE
$ME 520 bash teamctl accept"
check "operator_in_check_run: 0 below the runner, whatever the environment" '(unset WOLFMUX_IN_CHECK; operator_in_check_run)'
STUB_TABLE="$TERMINAL
$ME 700 bash teamctl"
check "operator_in_check_run: 1 in a Terminal window" '! operator_in_check_run'
STUB_TABLE=""
check "operator_in_check_run: ps fails: 0 (fail closed)" 'operator_in_check_run'
check "operator_refuse_in_check dies 77 then" '(operator_refuse_in_check accept); [ $? = 77 ]'

echo "== 3. the tmux binaries"
check "a relative TMUX_BIN is not asked" '! (TMUX_BIN=tmux _op_tmux_bins | grep -qx tmux)'
check "an absolute TMUX_BIN is asked as an extra" '(TMUX_BIN=/bin/sh; _op_tmux_bins | grep -qx /bin/sh)'

echo "== 4. operator_confirm"
TTYF="$WORK/tty"
_op_tty() { printf '%s\n' "$TTYF"; }
printf 'yes\n' >"$TTYF"
check "yes on the terminal: 0" 'operator_confirm "cto grant x"'
check "the question went to the terminal, not stdout" 'out="$(printf "yes\n" >"$TTYF"; operator_confirm "cto grant x")"; [ -z "$out" ]'
printf 'no\n' >"$TTYF"
check "no on the terminal: 1" '! operator_confirm "cto grant x"'
printf 'YES\n' >"$TTYF"
check "YES is not yes: 1" '! operator_confirm "cto grant x"'
printf '\n' >"$TTYF"
check "an empty line: 1" '! operator_confirm "cto grant x"'
TTYF="$WORK/no/such/tty"
check "no terminal: 1, and stdin is never read" '! (printf "yes\n" | operator_confirm "cto grant x")'
check "no terminal: says so on stderr" '(operator_confirm "cto grant x" 2>&1 >/dev/null) | grep -q "no terminal\|there is none here"'
unset -f _op_tty
. "$WOLFMUX_HOME/lib/operator.sh"
_op_pane_pids() { printf '%s\n' "${STUB_PANES:-}"; }
_op_ps_table() { printf '%s\n' "$STUB_TABLE"; }
if ! (: </dev/tty) 2>/dev/null; then
  check "the real /dev/tty is absent here: yes on stdin is refused" '! (printf "yes\n" | operator_confirm x)'
fi

echo "== 5. operator_require"
TTYF="$WORK/tty"
_op_tty() { printf '%s\n' "$TTYF"; }
STUB_TABLE="$TERMINAL
$ME 700 bash teamctl"
printf 'yes\n' >"$TTYF"
check "human and confirmed: passes" '(operator_require "cto grant x")'
printf 'no\n' >"$TTYF"
check "human, not confirmed: 77" '(operator_require "cto grant x"); [ $? = 77 ]'
printf 'yes\n' >"$TTYF"
STUB_TABLE="$TMUXSRV
$ME 410 bash teamctl"
STUB_PANES=410
check "an agent pane, even with yes on a terminal: 77, and the reason" '(operator_require "cto grant x"); [ $? = 77 ] && (operator_require "cto grant x" 2>&1) | grep -q "human.s alone.*Wolfmux pane"'

echo "== 6. operator_send_guard (security fixes 3 and 4)"
# caller_resolve/caller_require_proven (lib/policy.sh) stubbed: STUB_ROLE is the claim, STUB_NOT_HERE
# a failed pane proof (for a WOLFMUX_ROOT of another project the team's session does not match)
caller_resolve() { CALLER_RESOLVED=1 CALLER_ROLE="${STUB_ROLE:-}" CALLER_TEAM="${STUB_TEAM:-default}" CALLER_NOT_HERE="${STUB_NOT_HERE:-}" IDENTITY_SESSION="${STUB_SESSION:-}"; }
caller_require_proven() { caller_resolve; [ -z "$CALLER_NOT_HERE" ] || die "claims but not in its pane: $CALLER_NOT_HERE" 77; }
tm_session_root() { [ "$1" = team-fe ] && printf '/code/fe\n'; }
STUB_TABLE="$TERMINAL
$ME 700 bash teamctl"
STUB_PANES=""
check "the human's terminal, no claim: sender is the human" 'operator_send_guard && [ "$OPERATOR_SENDER" = human ]'
check "WOLFMUX_HUMAN names the human" '(WOLFMUX_HUMAN=ammar; operator_send_guard && [ "$OPERATOR_SENDER" = ammar ])'
STUB_TABLE="$TMUXSRV
$ME 410 bash teamctl"
STUB_PANES=410
check "no claim from an agent pane (env -u TEAM_ROLE -u TMUX_PANE): 77" '(operator_send_guard); [ $? = 77 ]'
check "...and it says why" '(operator_send_guard 2>&1) | grep -q "no agent identity is the human.s.*Wolfmux pane"'
STUB_ROLE=lead STUB_TEAM=fe STUB_SESSION=team-fe
check "a proven agent: its team identity, never BEADS_ACTOR" '(BEADS_ACTOR=ceo; operator_send_guard && [ "$OPERATOR_SENDER" = fe.lead ])'
check "a proven default-team lead is plain lead" '(STUB_TEAM=default; operator_send_guard && [ "$OPERATOR_SENDER" = lead ])'
check "a claim that fails the pane proof (another project loaded): 77" '(STUB_NOT_HERE="session team-x, not team-fe"; operator_send_guard); [ $? = 77 ]'
check "operator_caller_root: the root of the pane's session" '[ "$(operator_caller_root)" = /code/fe ]'
check "operator_caller_root ignores WOLFMUX_ROOT" '[ "$(WOLFMUX_ROOT=/elsewhere operator_caller_root)" = /code/fe ]'
check "operator_caller_root: none without a proven claim" '(STUB_ROLE=""; ! operator_caller_root) && (STUB_NOT_HERE=x; ! operator_caller_root)'
STUB_ROLE="" STUB_TEAM="" STUB_SESSION=""

echo
echo "operator: $passed passed, $failed failed"
[ "$failed" -eq 0 ]

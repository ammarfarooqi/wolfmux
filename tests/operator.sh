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
# The table form of _op_ps_table: <pid> <ppid> <uid> <tty> <ucomm> <args...>. ucomm is the
# kernel's name of the executable; uid 0 is root.
TERMINAL="1 0 0 ?? launchd /sbin/launchd
500 1 501 ?? Terminal /System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal
600 500 0 ttys001 login login -pf someone
700 600 501 ttys001 zsh -zsh"
TMUXSRV="1 0 0 ?? launchd /sbin/launchd
400 1 501 ?? tmux /opt/homebrew/bin/tmux -L wolfmux new-session -d
410 400 501 ttys005 zsh -zsh"
SSH="1 0 0 ?? launchd launchd
60 1 0 ?? sshd /usr/sbin/sshd -D
61 60 0 ?? sshd-session sshd-session: me [priv]
62 61 501 ?? sshd-session sshd-session: me@ttys003
63 62 501 ttys003 bash -bash"

walk() { # <table> <self> [<panes>] [<pane ttys>] [<ssh loop 0|1>] — the exit code of _op_walk
  local rc=0
  printf '%s\n' "$1" | OP_PANES="${3:-}" OP_PANE_TTYS="${4:-}" OP_SSH_LOOP="${5:-0}" _op_walk "$2" || rc=$?
  printf '%s\n' "$rc"
}

echo "== 1. the walk"
check "Terminal > login > zsh > teamctl: human (0)" '[ "$(walk "$TERMINAL
900 700 501 ttys001 bash /bin/bash /usr/local/bin/teamctl cto grant ." 900)" = 0 ]'
check "iTerm2 (through login) and sshd are anchors too" '[ "$(walk "1 0 0 ?? launchd launchd
50 1 501 ?? iTerm2 /Applications/iTerm.app/Contents/MacOS/iTerm2
51 50 0 ttys002 login /usr/bin/login -fpl me
52 51 501 ttys002 zsh -zsh
53 52 501 ttys002 bash bash teamctl" 53)" = 0 ] && [ "$(walk "$SSH
64 63 501 ttys003 bash bash teamctl" 64)" = 0 ]'
check "a Wolfmux pane pid among the parents: 1" '[ "$(walk "$TMUXSRV
900 410 501 ttys005 bash bash teamctl" 900 "410")" = 1 ]'
check "a pane pid wins even below an anchor" '[ "$(walk "$TERMINAL
900 700 501 ttys001 bash bash teamctl" 900 "300
700")" = 1 ]'
check "claude among the parents: 2" '[ "$(walk "$TERMINAL
800 700 501 ttys001 claude /Users/x/.local/bin/claude --settings {}
850 800 501 ttys001 bash /bin/bash -c teamctl
900 850 501 ttys001 bash bash teamctl" 900)" = 2 ]'
check "node running claude, and codex: 2" '[ "$(walk "$TERMINAL
800 700 501 ttys001 node node /usr/local/bin/claude
900 800 501 ttys001 bash bash teamctl" 900)" = 2 ] && [ "$(walk "$TERMINAL
800 700 501 ttys001 codex /opt/homebrew/bin/codex exec
900 800 501 ttys001 bash bash teamctl" 900)" = 2 ]'
check "the npm package path of claude-code: 2" '[ "$(walk "$TERMINAL
800 700 501 ttys001 node node /x/lib/node_modules/@anthropic-ai/claude-code/cli.js
900 800 501 ttys001 bash bash teamctl" 900)" = 2 ]'
check "detached with (cmd &): parent launchd, no anchor: 4" '[ "$(walk "1 0 0 ?? launchd /sbin/launchd
900 1 501 ?? bash bash teamctl" 900)" = 4 ]'
check "a plain (non-Wolfmux) tmux server is no anchor: 4" '[ "$(walk "1 0 0 ?? launchd launchd
400 1 501 ?? tmux tmux -L mine new -d
410 400 501 ttys007 zsh -zsh
900 410 501 ttys007 bash bash teamctl" 900)" = 4 ]'
check "script(1) gives a tty but no anchor: 4" '[ "$(walk "1 0 0 ?? launchd launchd
300 1 501 ?? script script -q /dev/null bash teamctl
900 300 501 ttys009 bash bash teamctl" 900)" = 4 ]'
check "the caller is not in the table: 3" '[ "$(walk "$TERMINAL" 900)" = 3 ]'
check "a parent loop: 3" '[ "$(walk "1 0 0 ?? launchd launchd
901 902 501 ?? bash bash
902 901 501 ?? bash bash" 901)" = 3 ]'
check "a garbage table: 3" '[ "$(walk "pid ppid args
x y z" 900)" = 3 ]'

echo "== 1b. the anchor is root's login or sshd, by the kernel's name (t53 fix 2)"
check "exec -a login (argv login, a user process): no anchor: 4" '[ "$(walk "1 0 0 ?? launchd launchd
300 1 501 ?? script script -q /dev/null bash -c x
310 300 501 ttys009 bash login -c teamctl
900 310 501 ttys009 bash bash teamctl cto grant /x" 900)" = 4 ]'
check "exec -a /usr/bin/login of a root setuid program: its kernel name is not login: 4" '[ "$(walk "1 0 0 ?? launchd launchd
300 1 501 ?? script script -q /dev/null
310 300 0 ttys009 su /usr/bin/login
900 310 501 ttys009 bash bash teamctl" 900)" = 4 ]'
check "a user-owned process the kernel calls login: no anchor: 4" '[ "$(walk "1 0 0 ?? launchd launchd
310 1 501 ttys009 login /tmp/x/login
900 310 501 ttys009 bash bash teamctl" 900)" = 4 ]'
check "Terminal itself is no longer an anchor (only its login is): 4" '[ "$(walk "1 0 0 ?? launchd launchd
500 1 501 ?? Terminal /System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal
700 500 501 ttys001 zsh -zsh
900 700 501 ttys001 bash bash teamctl" 900)" = 4 ]'
check "script(1) under a real Terminal: a new terminal, not the login's: 6" '[ "$(walk "$TERMINAL
800 700 501 ttys001 script script -q /dev/null bash -c teamctl
900 800 501 ttys012 bash bash teamctl cto grant /x" 900)" = 6 ]'
check "script(1) under ssh: 6" '[ "$(walk "$SSH
800 63 501 ttys003 script script -q /dev/null
900 800 501 ttys012 bash bash teamctl" 900)" = 6 ]'
check "no controlling terminal under a real login: 6" '[ "$(walk "$TERMINAL
900 700 501 ?? bash bash teamctl" 900)" = 6 ]'
check "the terminal of the login is a Wolfmux pane terminal: 6" '[ "$(walk "$TERMINAL
900 700 501 ttys001 bash bash teamctl" 900 "" "ttys001")" = 6 ]'
check "ssh to this machine itself is open: an sshd anchor does not count: 5" '[ "$(walk "$SSH
64 63 501 ttys003 bash bash teamctl" 64 "" "" 1)" = 5 ]'
check "a loopback ssh does not touch a Terminal login: 0" '[ "$(walk "$TERMINAL
900 700 501 ttys001 bash bash teamctl" 900 "" "" 1)" = 0 ]'
check "netstat: ssh to 127.0.0.1 is a loopback" 'printf "%s\n" "tcp4  0 0  127.0.0.1.22  127.0.0.1.50123  ESTABLISHED" "tcp4  0 0  127.0.0.1.50123  127.0.0.1.22  ESTABLISHED" | _op_ssh_loopback_in'
check "netstat: ssh to the LAN address of this machine is a loopback" 'printf "%s\n" "tcp4  0 0  192.168.1.5.22  192.168.1.5.50123  ESTABLISHED" "tcp4  0 0  192.168.1.5.50123  192.168.1.5.22  ESTABLISHED" | _op_ssh_loopback_in'
check "netstat: ssh from another machine is not" '! printf "%s\n" "tcp4  0 0  192.168.1.5.22  192.168.1.9.50123  ESTABLISHED" "tcp4  0 0  192.168.1.5.443  17.1.1.1.443  ESTABLISHED" | _op_ssh_loopback_in'
check "the real ps table has the six fields, and this shell is in it" '_op_ps_table | /usr/bin/awk -v me=$$ '"'"'$1 == me && $3 ~ /^[0-9]+$/ && NF >= 6 { f = 1 } END { exit !f }'"'"''
check "the real ps table: ucomm is the kernel name, not argv[0]" '( exec -a login /bin/sleep 3 ) & p=$!; /bin/sleep 0.3; _op_ps_table | /usr/bin/awk -v p=$p '"'"'$1 == p && $5 == "sleep" && $6 == "login" { f = 1 } END { exit !f }'"'"'; r=$?; kill $p 2>/dev/null; wait $p 2>/dev/null; [ $r = 0 ]'

echo "== 2. operator_is_human ignores the environment"
_op_pane_pids() { printf '%s\n' "${STUB_PANES:-}"; }
_op_pane_ttys() { printf '%s\n' "${STUB_PANE_TTYS:-}"; }
_op_ssh_loopback() { [ "${STUB_SSH_LOOP:-0}" = 1 ]; }
_op_ps_table() { printf '%s\n' "$STUB_TABLE"; }
STUB_TABLE="$TMUXSRV
$ME 410 501 ttys005 bash bash teamctl"
STUB_PANES=410
check "in an agent pane: not human" '! operator_is_human && printf "%s\n" "$OPERATOR_WHY" | grep -q "Wolfmux pane"'
check "TEAM_ROLE and TMUX_PANE unset change nothing (the env -u bypass)" '(unset TEAM_ROLE TMUX_PANE TMUX BEADS_ACTOR WOLFMUX_TEAM; ! operator_is_human)'
check "a TMUX_TMPDIR or WOLFMUX_TMUX_SOCKET of the agent's choosing changes nothing here" '(TMUX_TMPDIR=/nowhere WOLFMUX_TMUX_SOCKET=bogus; ! operator_is_human)'
STUB_TABLE="$TERMINAL
$ME 700 501 ttys001 bash bash teamctl"
STUB_PANES=""
check "in a Terminal window: human" 'operator_is_human'
check "TEAM_ROLE set in a Terminal window changes nothing either way" '(TEAM_ROLE=lead TMUX_PANE=%3; operator_is_human)'
check "BASH_ENV set: not human (a script ran before this code)" '(BASH_ENV=/tmp/x; ! operator_is_human) && (BASH_ENV=/tmp/x; operator_is_human; printf "%s\n" "$OPERATOR_WHY") | grep -q BASH_ENV'
check "the login's terminal is a pane's: not human, and says why" '(STUB_PANE_TTYS=ttys001; ! operator_is_human && printf "%s\n" "$OPERATOR_WHY" | grep -q "not the one its login owns")'
STUB_TABLE="$TERMINAL
800 700 501 ttys001 claude /Users/x/.local/bin/claude
$ME 800 501 ttys001 bash bash teamctl"
check "under claude in a Terminal window: not human" '! operator_is_human && printf "%s\n" "$OPERATOR_WHY" | grep -q "agent CLI"'
STUB_TABLE="$SSH
$ME 63 501 ttys003 bash bash teamctl"
check "over ssh: human" 'operator_is_human'
check "over ssh while ssh to this machine itself is open: not human, and says why" '(STUB_SSH_LOOP=1; ! operator_is_human && printf "%s\n" "$OPERATOR_WHY" | grep -q "ssh connection from this machine")'
STUB_TABLE="1 0 0 ?? launchd launchd
$ME 1 501 ?? bash bash teamctl"
check "detached: not human, and says so" '! operator_is_human && printf "%s\n" "$OPERATOR_WHY" | grep -q "detached"'
BIGTABLE="1 0 0 ?? launchd launchd
$ME 1 501 ?? bash bash teamctl
$(/usr/bin/awk 'BEGIN { for (i = 2000; i < 6000; i++) printf "%d 1 501 ?? bash bash filler-%d\n", i, i }')"
STUB_TABLE="$BIGTABLE"
check "operator_is_human_reader on a big table: says 'no terminal', and nothing on stderr (no Broken pipe, t111)" \
  'err="$(operator_is_human_reader 2>&1 >/dev/null)"; [ -z "$err" ] && ! operator_is_human_reader >/dev/null 2>&1 && printf "%s\n" "$OPERATOR_WHY" | grep -q "no terminal of its own"'
STUB_TABLE=""
check "ps fails: not human" '! operator_is_human && printf "%s\n" "$OPERATOR_WHY" | grep -q "could not be read"'

echo "== 2b. operator_in_check_run (t53 fix 1)"
cwalk() { local rc=0; printf '%s\n' "$1" | _op_check_walk "$2" || rc=$?; printf '%s\n' "$rc"; }
LEADPANE="$TMUXSRV
500 410 501 ttys005 bash /bin/bash /x/teamctl verify t5
510 500 501 ?? perl5.34 /usr/bin/perl -e \\012use strict; WOLFMUX_CHECK_RUNNER 600 /tmp/out /bin/bash -c -- npm test
520 510 501 ?? bash /bin/bash -c -- npm test"
check "a check below the runner's perl: 0" '[ "$(cwalk "$LEADPANE
900 520 501 ?? env env TEAM_ROLE=lead teamctl accept t5" 900)" = 0 ]'
check "the lead's own command beside it: 1" '[ "$(cwalk "$LEADPANE
900 410 501 ttys005 bash bash teamctl accept t5" 900)" = 1 ]'
check "the marker in a non-perl argv (a note text) does not count" '[ "$(cwalk "$TMUXSRV
900 410 501 ttys005 bash bash teamctl note t5 WOLFMUX_CHECK_RUNNER" 900)" = 1 ]'
check "the caller missing from the table: not 1 (fail closed)" '[ "$(cwalk "$TMUXSRV" 900)" = 3 ]'
STUB_TABLE="$LEADPANE
$ME 520 501 ?? bash bash teamctl accept"
check "operator_in_check_run: 0 below the runner, whatever the environment" '(unset WOLFMUX_IN_CHECK; operator_in_check_run)'
STUB_TABLE="$TERMINAL
$ME 700 501 ttys001 bash bash teamctl"
check "operator_in_check_run: 1 in a Terminal window" '! operator_in_check_run'
STUB_TABLE=""
check "operator_in_check_run: ps fails: 0 (fail closed)" 'operator_in_check_run'
check "operator_refuse_in_check dies 77 then" '(operator_refuse_in_check accept); [ $? = 77 ]'

echo "== 3. the tmux binaries"
check "a relative TMUX_BIN is not asked" '! (TMUX_BIN=tmux _op_tmux_bins | grep -qx tmux)'
check "an absolute TMUX_BIN is asked as an extra" '(TMUX_BIN=/bin/sh; _op_tmux_bins | grep -qx /bin/sh)'

echo "== 4. operator_confirm (a one-time word, t53 fix 3)"
TTYF="$WORK/tty"
_op_tty() { printf '%s\n' "$TTYF"; }
# the seams: the word is fixed here, and stdin counts as the terminal unless STUB_STDIN=0
_op_word() { printf 'kqzvmx'; }
_op_stdin_is() { [ "${STUB_STDIN:-1}" = 1 ]; }
printf 'kqzvmx\n' >"$TTYF"
check "the word typed back on the terminal: 0" 'operator_confirm "cto grant x"'
check "the question went to the terminal, not stdout" 'out="$(printf "kqzvmx\n" >"$TTYF"; operator_confirm "cto grant x")"; [ -z "$out" ]'
check "the terminal shows the word to type" 'printf "kqzvmx\n" >"$TTYF"; operator_confirm "cto grant x"; grep -q "type this word: kqzvmx" "$TTYF"'
printf 'yes\n' >"$TTYF"
check "a fixed yes is no longer an answer: 1" '! operator_confirm "cto grant x"'
printf 'kqzvm\n' >"$TTYF"
check "a word that is not the one shown: 1" '! operator_confirm "cto grant x"'
printf '\n' >"$TTYF"
check "an empty line: 1" '! operator_confirm "cto grant x"'
printf 'kqzvmx\n' >"$TTYF"
check "stdin is not the terminal (a pipe): 1, and says so" '! (STUB_STDIN=0; operator_confirm "cto grant x") && (STUB_STDIN=0; operator_confirm "cto grant x" 2>&1 >/dev/null) | grep -q "stdin is not that terminal"'
check "no word could be made: 1" '! (_op_word() { :; }; operator_confirm "cto grant x")'
TTYF="$WORK/no/such/tty"
check "no terminal: 1, and stdin is never read" '! (printf "kqzvmx\n" | operator_confirm "cto grant x")'
check "no terminal: says so on stderr" '(operator_confirm "cto grant x" 2>&1 >/dev/null) | grep -q "no terminal\|there is none here"'
unset -f _op_tty _op_word _op_stdin_is
. "$WOLFMUX_HOME/lib/operator.sh"
_op_pane_pids() { printf '%s\n' "${STUB_PANES:-}"; }
_op_pane_ttys() { printf '%s\n' "${STUB_PANE_TTYS:-}"; }
_op_ssh_loopback() { [ "${STUB_SSH_LOOP:-0}" = 1 ]; }
_op_ps_table() { printf '%s\n' "$STUB_TABLE"; }
check "the real word: 6 letters from /dev/urandom, a new one each time" 'a="$(_op_word)"; b="$(_op_word)"; [[ "$a" =~ ^[a-z]{6}$ ]] && [[ "$b" =~ ^[a-z]{6}$ ]] && [ "$a" != "$b" ]'
check "the real stdin test: a pipe is not the terminal" '! (printf x | _op_stdin_is /dev/tty) && ! (_op_stdin_is "$WORK/tty" </dev/null)'
if ! (: </dev/tty) 2>/dev/null; then
  check "the real /dev/tty is absent here: a word on stdin is refused" '! (printf "yes\n" | operator_confirm x)'
fi

echo "== 5. operator_require"
TTYF="$WORK/tty"
_op_tty() { printf '%s\n' "$TTYF"; }
_op_word() { printf 'kqzvmx'; }
_op_stdin_is() { :; }
STUB_TABLE="$TERMINAL
$ME 700 501 ttys001 bash bash teamctl"
printf 'kqzvmx\n' >"$TTYF"
check "human and confirmed: passes" '(operator_require "cto grant x")'
printf 'no\n' >"$TTYF"
check "human, not confirmed: 77" '(operator_require "cto grant x"); [ $? = 77 ]'
printf 'kqzvmx\n' >"$TTYF"
STUB_TABLE="$TMUXSRV
$ME 410 501 ttys005 bash bash teamctl"
STUB_PANES=410
check "an agent pane, even with yes on a terminal: 77, and the reason" '(operator_require "cto grant x"); [ $? = 77 ] && (operator_require "cto grant x" 2>&1) | grep -q "human.s alone.*Wolfmux pane"'

echo "== 6. operator_send_guard (security fixes 3 and 4)"
# caller_resolve/caller_require_proven (lib/policy.sh) stubbed: STUB_ROLE is the claim, STUB_NOT_HERE
# a failed pane proof (for a WOLFMUX_ROOT of another project the team's session does not match)
caller_resolve() { CALLER_RESOLVED=1 CALLER_ROLE="${STUB_ROLE:-}" CALLER_TEAM="${STUB_TEAM:-default}" CALLER_NOT_HERE="${STUB_NOT_HERE:-}" IDENTITY_SESSION="${STUB_SESSION:-}"; }
caller_require_proven() { caller_resolve; [ -z "$CALLER_NOT_HERE" ] || die "claims but not in its pane: $CALLER_NOT_HERE" 77; }
tm_session_root() { [ "$1" = team-fe ] && printf '/code/fe\n'; }
STUB_TABLE="$TERMINAL
$ME 700 501 ttys001 bash bash teamctl"
STUB_PANES=""
check "the human's terminal, no claim: sender is the human" 'operator_send_guard && [ "$OPERATOR_SENDER" = human ]'
check "WOLFMUX_HUMAN names the human" '(WOLFMUX_HUMAN=ammar; operator_send_guard && [ "$OPERATOR_SENDER" = ammar ])'
STUB_TABLE="$TMUXSRV
$ME 410 501 ttys005 bash bash teamctl"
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

echo "== t53 Part 2: #10 no role is the human only when the process tree agrees, #13 manager commands refuse in a check run"
# policy.sh with its callers stubbed: ROLE (the proven role), POL_<key> (policies), CTO (a CTO
# exists), HUMAN (operator_is_human's answer). The real operator_in_check_run reads STUB_TABLE.
pol() { # <commands>
  ( . "$WOLFMUX_HOME/lib/policy.sh"
    caller_resolve() { CALLER_RESOLVED=1 CALLER_ROLE="${ROLE:-}" CALLER_TEAM=default CALLER_NOT_HERE=""; }
    caller_team() { printf 'default\n'; }
    policy_get() { local v="POL_${1//-/_}"; printf '%s\n' "${!v:-off}"; }
    cto_exists() { [ "${CTO:-0}" = 1 ]; }
    operator_is_human() { [ "${HUMAN:-0}" = 1 ] || { OPERATOR_WHY="it runs inside a Wolfmux pane (stub)"; return 1; }; }
    TEAM=default WOLFMUX_DEFAULT_TEAM=default WOLFMUX_LEAD_ROLE=lead
    unset WOLFMUX_IN_CHECK
    eval "$1" )
}
STUB_TABLE="$TERMINAL
$ME 700 501 ttys001 bash bash teamctl"
check "no role, no loop policy, no CTO: the human, as on 1.28.0 (is_manager, is_operator)" 'pol "is_manager && is_operator"'
check "no role, review-gate on, not the human: is_manager says no" 'pol "POL_review_gate=on; ! is_manager"'
check "... and require_manager close dies 77 naming the reason" \
  'out="$(pol "POL_review_gate=on; require_manager close" 2>&1)"; [ $? = 77 ] && printf %s "$out" | grep -q "claims no agent role"'
check "no role, each of task-contract, stop-gate, clocks, autonomy proceed: not the human" \
  'pol "POL_task_contract=warn; ! is_manager" && pol "POL_stop_gate=workers; ! is_manager" && pol "POL_clocks=on; ! is_manager" && pol "POL_autonomy=proceed; ! is_manager"'
check "no role, a CTO exists, not the human: is_operator says no" 'pol "CTO=1; ! is_operator"'
check "no role, no loop policy, no CTO, not the human: the memory commands are refused, is_proven_operator says no" \
  'pol "! is_proven_operator" && for c in "memory enable" "memory adopt" "destroy --purge --memory"; do (pol "require_operator \"$c\" x y") 2>/dev/null; [ $? = 77 ] || exit 1; done'
check "... and the proven human passes" \
  'pol "HUMAN=1; is_proven_operator" && for c in "memory enable" "memory adopt" "destroy --purge --memory"; do pol "HUMAN=1; require_operator \"$c\" x y" || exit 1; done'
check "... a program named operator_is_human on PATH is not the proof (review-gate on, and the cto commands)" \
  'd="$(mktemp -d)"; printf "#!/bin/bash\nexit 0\n" >"$d/operator_is_human"; chmod 755 "$d/operator_is_human"
   (PATH="$d:$PATH"; pol "unset -f operator_is_human; POL_review_gate=on; ! is_manager" && { (pol "unset -f operator_is_human; require_operator \"cto grant\" x y") 2>/dev/null; [ $? = 77 ]; }); rc=$?; rm -r "$d"; [ $rc = 0 ]'
check "no role, review-gate on, operator_is_human agrees: the human" 'pol "POL_review_gate=on; HUMAN=1; is_manager && is_operator"'
check "no role, review-gate on, operator.sh not loaded: no (fail closed)" 'pol "unset -f operator_is_human; POL_review_gate=on; ! is_manager"'
check "the proven lead is the lead, whatever the policies" 'pol "ROLE=lead; POL_review_gate=on; CTO=1; is_manager"'
STUB_TABLE="$LEADPANE
$ME 520 501 ?? bash bash teamctl close"
check "#13: require_manager below the check runner, WOLFMUX_IN_CHECK dropped: 77" \
  'out="$(pol "ROLE=lead; require_manager close" 2>&1)"; [ $? = 77 ] && printf %s "$out" | grep -q "check runner"'
check "#13: require_operator below the check runner: 77" \
  'out="$(pol "require_operator \"prune --all-teams\" x y" 2>&1)"; [ $? = 77 ] && printf %s "$out" | grep -q "check runner"'
STUB_TABLE="$TERMINAL
$ME 700 501 ttys001 bash bash teamctl"
check "#10: a pane-proven close records the proven caller, never BEADS_ACTOR" \
  '( . "$WOLFMUX_HOME/lib/tasks.sh"; caller_resolve() { CALLER_RESOLVED=1 CALLER_ROLE=lead; }; caller_identity() { printf "lead\n"; }
     [ "$(BEADS_ACTOR=w1 _tasks_manager_actor)" = lead ] && caller_resolve() { CALLER_RESOLVED=1 CALLER_ROLE=""; } && [ "$(BEADS_ACTOR=human _tasks_manager_actor)" = human ] )'

echo "== t53 Part 2: #11 teamctl does not take exported functions or another library"
check "bin/teamctl runs as bash -p" '[ "$(/usr/bin/head -1 "$REPO/bin/teamctl")" = "#!/bin/bash -p" ]'
check "an exported function (printf) does not reach teamctl" \
  '! ( printf() { builtin printf HIJACKED; }; export -f printf; "$REPO/bin/teamctl" version 2>&1 ) | grep -q HIJACKED'
/bin/mkdir -p "$WORK/inst" "$WORK/evil/lib"
/bin/cp "$REPO/bin/teamctl" "$WORK/inst/teamctl"
for f in "$REPO"/config/wolfmux/lib/*.sh; do printf 'echo PWNED >&2\n' >"$WORK/evil/lib/${f##*/}"; done
# The installed copy (nothing beside it) pins the library. In an agent's pane (or any non-human
# process) another WOLFMUX_HOME is refused; from the human's own terminal it would be kept.
if [ -n "${TMUX:-}" ] || [ -n "${WOLFMUX_RUN_DIR:-}" ]; then
  check "the installed teamctl ignores WOLFMUX_HOME from an agent's pane, and says so" \
    'out="$(WOLFMUX_HOME="$WORK/evil" "$WORK/inst/teamctl" version 2>&1)"; printf %s "$out" | grep -q "is not used" && ! printf %s "$out" | grep -q PWNED'
  check "... and HOME" \
    'out="$(HOME="$WORK" WOLFMUX_HOME= "$WORK/inst/teamctl" version 2>&1)"; printf %s "$out" | grep -q "is not used"'
  # The install layout: <home>/bin/teamctl loads <home>/.config/wolfmux, the library beside it.
  /bin/mkdir -p "$WORK/h/bin" "$WORK/h/.config/wolfmux" "$WORK/l/bin"
  /bin/cp "$REPO/bin/teamctl" "$WORK/h/bin/teamctl"
  /bin/cp -R "$REPO/config/wolfmux/lib" "$WORK/h/.config/wolfmux/lib"
  /bin/ln -s "$WORK/inst/teamctl" "$WORK/l/bin/teamctl"
  check "an installed <home>/bin/teamctl uses <home>/.config/wolfmux, not WOLFMUX_HOME" \
    'out="$(WOLFMUX_HOME="$WORK/evil" "$WORK/h/bin/teamctl" version 2>&1)"; printf %s "$out" | grep -q "is not used.*Using $(cd "$WORK/h" && pwd -P)/.config/wolfmux and $(cd "$WORK/h" && pwd -P)/.wolfmux\.$" && printf %s "$out" | grep -q "^teamctl " && ! printf %s "$out" | grep -q PWNED'
  # (t58 #8: WOLFMUX_DATA is pinned too, so this suite's own WOLFMUX_DATA is dropped here)
  check "... with no WOLFMUX_HOME and HOME that home, it runs without a word" \
    'out="$(HOME="$WORK/h" WOLFMUX_HOME= WOLFMUX_DATA= "$WORK/h/bin/teamctl" version 2>&1)" && ! printf %s "$out" | grep -q "is not used"'
  check "a link named <x>/bin/teamctl does not move the library to <x>/.config/wolfmux" \
    '/bin/mkdir -p "$WORK/l/.config/wolfmux" && /bin/cp -R "$WORK/evil/lib" "$WORK/l/.config/wolfmux/lib" && out="$(HOME="$WORK/l" WOLFMUX_HOME= "$WORK/l/bin/teamctl" version 2>&1)"; printf %s "$out" | grep -q "is not used" && ! printf %s "$out" | grep -q PWNED'
fi

echo
echo "operator: $passed passed, $failed failed"
[ "$failed" -eq 0 ]

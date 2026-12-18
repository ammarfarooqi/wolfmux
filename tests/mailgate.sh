#!/bin/bash
# mailgate.sh: who may read whose mail, and the read-only teamctl wait / mail --peek (t83, #106).
#
# Each [gate] check reproduces a read of somebody else's mail that v1.29.4 allowed: `teamctl mail
# <role>`, `mail <team>.<role>`, a forged BEADS_ACTOR, `show <message-id>`, `inbox <role>`. The
# rule (lib/mailwait.sh): an agent reads its own; a lead looks, read-only, at the roles of its own
# team; the human reads all. [wait] checks are the new command. [keep] passes before and after.
#
# Fully isolated: its own tmux server, state directory, git repository and ~/.claude, stub agents,
# the native store. Agents' commands run inside their own panes (tests/in-pane: the real pane
# proof). Run it from a plain terminal, or detached from any agent pane: started from an agent's
# pane, a bare teamctl is that agent. A short TMPDIR: TMPDIR=/tmp/mg tests/mailgate.sh
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/wolfmux-mailgate.XXXXXX")"
export WOLFMUX_HOME="$REPO/config/wolfmux"
export WOLFMUX_BIN_DIR="$REPO/bin"
export WOLFMUX_DATA="$WORK/data"
export WOLFMUX_TMUX_SOCKET="wolfmux-mgtest-$$"
export WOLFMUX_LAUNCHER_FABLE="$REPO/tests/stub-agent"
export WOLFMUX_CLAUDE_PROJECTS="$WORK/claude-projects"
export WOLFMUX_CODEX_SESSIONS="$WORK/codex-sessions"
export WOLFMUX_NOTIFY=off WOLFMUX_SPLASH=off WOLFMUX_HUMAN=human
unset WOLFMUX_ROOT TEAM_ROLE BEADS_ACTOR WOLFMUX_IDENTITY WOLFMUX_METERED TMUX TMUX_PANE WOLFMUX_STORE BEADS_DIR
unset WOLFMUX_TEAM WOLFMUX_TEAM_ARG WOLFMUX_SESSION WOLFMUX_WORKTREE WOLFMUX_BRANCH WOLFMUX_MODEL WOLFMUX_EXTRA_SETTINGS WOLFMUX_RUN_DIR
unset BASH_ENV ENV

# teamctl: you, at your own terminal, but a process with no terminal anchor (this suite runs
# detached), so operator_is_human says no. human: a COPY of the tree whose operator.sh says yes
# (tests/anywhere.sh does the same). as <role> [team]: that agent, from inside its own pane.
teamctl() { "$REPO/tests/in-pane" "$@"; }
HTREE="$WORK/tree"
/bin/mkdir -p "$HTREE"
/bin/cp -R "$REPO/bin" "$REPO/config" "$HTREE/"
printf '\noperator_is_human() { return 0; }\noperator_is_human_reader() { return 0; }\noperator_confirm() { return 0; }\n' >>"$HTREE/config/wolfmux/lib/operator.sh"
human() { WOLFMUX_HOME="$HTREE/config/wolfmux" WOLFMUX_BIN_DIR="$HTREE/bin" "$HTREE/bin/teamctl" "$@" </dev/null; }
as() { local who="$1"; shift; BEADS_ACTOR="$who" WOLFMUX_IDENTITY="$who" TEAM_ROLE="$who" "$REPO/tests/in-pane" "$@"; }
# as_other <role>: an agent of team "other"
as_other() { local who="$1"; shift; BEADS_ACTOR="other.$who" WOLFMUX_IDENTITY="other.$who" TEAM_ROLE="$who" WOLFMUX_TEAM=other "$REPO/tests/in-pane" "$@"; }

passed=0
failed=0
check() { # <description> <command string>
  if eval "$2" >"$WORK/last.out" 2>&1; then
    passed=$((passed + 1))
    printf '  pass  %s\n' "$1"
  else
    failed=$((failed + 1))
    printf '  FAIL  %s\n' "$1"
    [ -z "${MG_DEBUG:-}" ] || sed 's/^/        /' "$WORK/last.out" | head -12
  fi
}

cleanup() {
  tmux -L "$WOLFMUX_TMUX_SOCKET" kill-server >/dev/null 2>&1
  /bin/rm -f "${TMUX_TMPDIR:-/tmp}/tmux-$(id -u)/$WOLFMUX_TMUX_SOCKET"
  /bin/rm -rf "$WORK"
}
trap cleanup EXIT

export CLAUDE_CONFIG_DIR="$WORK/claude-home"
/bin/mkdir -p "$CLAUDE_CONFIG_DIR"
printf '{}\n' >"$CLAUDE_CONFIG_DIR/settings.json"
PROJECT="$WORK/project"
/bin/mkdir -p "$PROJECT"
cd "$PROJECT" || exit 1
git init -q -b main
echo "hello" >README.md
git add -A
git -c user.name=test -c user.email=test@example.invalid commit -qm "initial commit"

# unread <identity>: the subjects of its unread mail, read as the human (read-only)
unread() { human --team default mail "$1" --peek 2>/dev/null; }
mid() { grep -Eo '\bm[0-9]+\b' | head -1; }

echo "== setup: team default (lead, qa, docs) and team other (lead), stub agents, native store =="
teamctl start fable --no-attach >/dev/null 2>&1
sleep 1
teamctl spawn qa fable --no-kickoff >/dev/null 2>&1
teamctl spawn docs fable --no-kickoff >/dev/null 2>&1
human start fable --team other --no-attach >/dev/null 2>&1
sleep 2
as docs send lead "Lead secret" "for the lead only" >/dev/null 2>&1
as docs send qa "Qa secret" "for qa only" >/dev/null 2>&1
LQ="$(as lead send docs "Docs secret" "lead to docs" 2>/dev/null | mid)"
as_other lead send other.lead "Other secret" "the other team's" >/dev/null 2>&1
human send other.lead "Other secret 2" "from the human" >/dev/null 2>&1
sleep 1
check "[keep] setup: the messages are stored (the human sees them)" \
  'unread lead | grep -q "Lead secret" && unread qa | grep -q "Qa secret" && unread other.lead | grep -q "Other secret" && [ -n "$LQ" ]'

echo "== the read gate =="
check "[keep] an agent reads its own mail" 'as qa mail --peek | grep -q "Qa secret"'
check "[gate] a worker may not read the lead's mail: teamctl mail lead (exit 77)" \
  'out="$(as qa mail lead 2>&1)"; [ $? -eq 77 ] && ! printf "%s" "$out" | grep -q "Lead secret"'
check "[gate] ... nor with --peek or --json" \
  'as qa mail lead --peek >/dev/null 2>&1; a=$?; as qa mail lead --json >/dev/null 2>&1; b=$?; [ $a -eq 77 ] && [ $b -eq 77 ]'
check "[gate] ... and the lead's mail is still unread afterwards" 'unread lead | grep -q "Lead secret"'
check "[gate] a worker may not read another team's mail: teamctl mail other.lead (exit 77)" \
  'out="$(as qa mail other.lead 2>&1)"; [ $? -eq 77 ] && ! printf "%s" "$out" | grep -q "Other secret"'
check "[gate] a forged BEADS_ACTOR=lead in qa's pane reads qa's mail, not the lead's, and marks nothing of the lead's" \
  'out="$(BEADS_ACTOR=lead WOLFMUX_IDENTITY=lead TEAM_ROLE=qa "$REPO/tests/in-pane" mail --peek 2>&1)"; ! printf "%s" "$out" | grep -q "Lead secret" && BEADS_ACTOR=lead WOLFMUX_IDENTITY=lead TEAM_ROLE=qa "$REPO/tests/in-pane" mail >/dev/null 2>&1; unread lead | grep -q "Lead secret"'
check "[gate] a claim without the pane (env -u TMUX_PANE) is refused, not taken for the human" \
  'out="$(env -u TMUX_PANE TEAM_ROLE=qa BEADS_ACTOR=qa "$REPO/bin/teamctl" --team default mail lead 2>&1)"; [ $? -eq 77 ] && ! printf "%s" "$out" | grep -q "Lead secret"'
check "[gate] no role at all and no human terminal (a detached process) may not read the lead's mail" \
  'out="$(env -u TEAM_ROLE -u BEADS_ACTOR -u TMUX_PANE "$REPO/bin/teamctl" --team default mail lead 2>&1)"; [ $? -eq 77 ] && ! printf "%s" "$out" | grep -q "Lead secret"'
check "[keep] the lead may look at a worker of its own team, and it stays unread for that worker" \
  'as docs send qa "Qa secret 2" "for qa only" >/dev/null 2>&1; as lead mail qa | grep -q "Qa secret 2" && unread qa | grep -q "Qa secret 2"'
check "[gate] the lead may not read another team's lead (exit 77)" \
  'out="$(as lead mail other.lead 2>&1)"; [ $? -eq 77 ] && ! printf "%s" "$out" | grep -q "Other secret"'
check "[gate] the lead may not read the human's mail (exit 77)" \
  'as lead mail human >/dev/null 2>&1; [ $? -eq 77 ]'
check "[keep] the human reads anyone's mail and marks nothing read for them" \
  'human --team default mail lead | grep -q "Lead secret" && unread lead | grep -q "Lead secret"'

echo "== show <message-id> =="
check "[gate] a worker may not show a message between the lead and another worker (exit 77)" \
  'out="$(as qa show "$LQ" 2>&1)"; [ $? -eq 77 ] && ! printf "%s" "$out" | grep -q "Docs secret"'
check "[keep] a party to the thread shows it" 'as docs show "$LQ" | grep -q "Docs secret"'
check "[keep] the lead shows a message of its own team" 'as lead show "$LQ" | grep -q "Docs secret"'
OM="$(unread other.lead | mid)"
check "[gate] another team's lead may not show it (exit 77)" \
  'as_other lead show "$LQ" >/dev/null 2>&1; [ $? -eq 77 ]'
echo "== send --re <message-id>: a reply grants nothing =="
check "[gate] a worker may not reply to a message it may not see: send --re (exit 77), nothing written" \
  'out="$(as qa send lead "Probe reply" "x" --re "$LQ" 2>&1)"; [ $? -eq 77 ] && ! printf "%s" "$out" | grep -q "Docs secret" && ! unread lead | grep -q "Probe reply"'
check "[gate] ... and show of that message is still refused afterwards (exit 77, no body)" \
  'out="$(as qa show "$LQ" 2>&1)"; [ $? -eq 77 ] && ! printf "%s" "$out" | grep -q "Docs secret"'
check "[gate] across teams: a worker may not reply to another team's message, nor show it after" \
  'as qa send lead "Probe reply 2" "x" --re "$OM" >/dev/null 2>&1; [ $? -eq 77 ] && ! unread lead | grep -q "Probe reply 2" && out="$(as qa show "$OM" 2>&1)"; [ $? -eq 77 ] && ! printf "%s" "$out" | grep -q "Other secret"'
check "[keep] a party replies with --re, and still shows the thread" \
  'as docs send lead "Docs answer" "ok" --re "$LQ" >/dev/null 2>&1 && unread lead | grep -q "Docs answer" && as docs show "$LQ" | grep -q "Docs secret"'
HR="$(human --team default send qa "Human aside" "to qa in that thread" --re "$LQ" 2>/dev/null | mid)"
check "[gate] being sent a reply makes no party: qa shows the reply it got, never the message it answers" \
  '[ -n "$HR" ] && out="$(as qa show "$HR" 2>&1)" && printf "%s" "$out" | grep -q "to qa in that thread" && ! printf "%s" "$out" | grep -q "Docs secret" && out="$(as qa show "$LQ" 2>&1)"; [ $? -eq 77 ] && ! printf "%s" "$out" | grep -q "Docs secret"'
check "[gate] ... and show --json of the reply carries only qa's own messages" \
  'out="$(as qa show "$HR" --json 2>/dev/null)" && [ -n "$out" ] && ! printf "%s" "$out" | grep -q "Docs secret"'
check "[gate] claim of a message id is refused and prints no body (says it is a message)" \
  'out="$(as qa claim "$LQ" 2>&1)"; [ $? -ne 0 ] && ! printf "%s" "$out" | grep -q "lead to docs" && printf "%s" "$out" | grep -q "is a message"'
check "[keep] tasks stay open to the team: a worker shows a task of the lead's" \
  'T="$(as lead task docs "Open task" -d "visible to the team" 2>/dev/null | grep -Eo "\bt[0-9]+\b" | head -1)"; [ -n "$T" ] && as qa show "$T" | grep -q "Open task"'

# t83 round 2 #1: in a managed project the CTO lead writes as the bare name "cto" and a remote
# party as "<project>:<team>.<role>". Neither is a name of this project's default team, so the
# default lead is no party to their mail by team. Stored directly: the CTO is not running here.
put_msg() { # <sender> <recipient> <subject> <body>: prints the new id
  /bin/bash -c 'for m in provider-env common registry tmuxctl worktree beads policy store; do . "$WOLFMUX_HOME/lib/$m.sh" || exit 1; done
    WOLFMUX_TEAM_ARG=default; load_project && store_msg_create "$1" "$2" "$3" "$4" ""' _ "$@" 2>>"$WORK/put.err" | mid
}
CO="$(put_msg cto other.lead "Cto to other" "cto secret for other")"
CH="$(put_msg cto human "Cto to human" "cto secret for the human")"
RX="$(put_msg "elsewhere:lead" other.lead "Remote to other" "remote secret")"
check "[keep] setup: the cto and remote messages are stored" '[ -n "$CO" ] && [ -n "$CH" ] && [ -n "$RX" ] || { cat "$WORK/put.err"; false; }'
check "[gate] the default lead may not show a cto -> other.lead message (exit 77, no body)" \
  'out="$(as lead show "$CO" 2>&1)"; [ $? -eq 77 ] && ! printf "%s" "$out" | grep -q "cto secret"'
check "[gate] the default lead may not show a cto -> human message (exit 77, no body)" \
  'out="$(as lead show "$CH" 2>&1)"; [ $? -eq 77 ] && ! printf "%s" "$out" | grep -q "cto secret"'
check "[gate] the default lead may not show a <project>:lead -> other.lead message, no dot (exit 77)" \
  'out="$(as lead show "$RX" 2>&1)"; [ $? -eq 77 ] && ! printf "%s" "$out" | grep -q "remote secret"'
check "[keep] the other team's lead, the addressee, shows the cto message" 'as_other lead show "$CO" | grep -q "cto secret"'
# final pass #1: mail <identity> has the same two names; a lead may not look at mail TO them.
put_msg other.lead cto "To the cto" "for the cto only" >/dev/null
put_msg other.lead "elsewhere:lead" "To elsewhere" "for elsewhere only" >/dev/null
check "[gate] the default lead may not read mail addressed to cto (77, no body), with or without --peek, and it stays unread" \
  'o1="$(as lead mail cto --peek 2>&1)"; r1=$?; o2="$(as lead mail cto 2>&1)"; r2=$?
   [ "$r1" -eq 77 ] && [ "$r2" -eq 77 ] && ! printf "%s%s" "$o1" "$o2" | grep -q "for the cto only" && unread cto | grep -q "To the cto"'
check "[gate] ... nor mail addressed to a <project>:<role> name (refused, no body)" \
  'o="$(as lead mail "elsewhere:lead" --peek 2>&1)"; [ $? -ne 0 ] && ! printf "%s" "$o" | grep -q "for elsewhere only"'

echo "== inbox <role> (notices) =="
check "[gate] a worker may not read the lead's notices (exit 77)" 'as qa inbox lead >/dev/null 2>&1; [ $? -eq 77 ]'
check "[gate] a worker may not run inbox --all (exit 77)" 'as qa inbox --all >/dev/null 2>&1; [ $? -eq 77 ]'
check "[gate] a bare teamctl inbox in a worker's pane shows its own notices, not the lead's" \
  'as docs send qa "Seed notice" x >/dev/null 2>&1; sleep 1; as qa inbox --json --keep | jq -e "length > 0 and all(.[]; .role == \"qa\")"'
check "[gate] the lead looking at a worker's notices does not mark them seen" \
  'before="$(human --team default inbox qa --json --keep | jq "[.[] | select(.new)] | length")"; as lead inbox qa >/dev/null 2>&1; after="$(human --team default inbox qa --json --keep | jq "[.[] | select(.new)] | length")"; [ "$before" -ge 1 ] && [ "$before" = "$after" ]'

echo "== mail --peek and teamctl wait =="
spool_count() { find "$WOLFMUX_DATA/state" -path "*/run/$1/mail/new/*.json" -not -path "*/teams/*" | wc -l | tr -d ' '; }
inbox_lines() { find "$WOLFMUX_DATA/state" -path "*/inbox/$1*" -not -path "*/teams/*" -type f -exec cat {} + 2>/dev/null | wc -l | tr -d ' '; }
check "[keep] mail --peek shows a message twice and marks nothing read" \
  'o1="$(as qa mail --peek)"; o2="$(as qa mail --peek)"; printf "%s" "$o1" | grep -q "Qa secret" && printf "%s" "$o2" | grep -q "Qa secret"'
check "[wait] mail --peek files no notice and moves no spool file" \
  'n1="$(inbox_lines qa)"; s1="$(spool_count qa)"; as qa mail --peek >/dev/null; [ "$(inbox_lines qa)" = "$n1" ] && [ "$(spool_count qa)" = "$s1" ]'
check "[wait] nothing arrives: exit 124 at the timeout, nothing printed" \
  's=$(date +%s); out="$(as qa wait --timeout 3s 2>/dev/null)"; rc=$?; e=$(( $(date +%s) - s )); [ $rc -eq 124 ] && [ -z "$out" ] && [ $e -ge 3 ] && [ $e -le 12 ]'
WB="$WORK/wait.out"
( as qa wait --timeout 60s >"$WB" 2>&1; echo "rc=$?" >>"$WB" ) &
sleep 3
WM="$(as lead send qa "Wake up" "the body stays out of wait" 2>/dev/null | mid)"
wait
check "[wait] a message sent while waiting: exit 0, ONE header line with id, sender, subject" \
  'grep -q "rc=0" "$WB" && [ "$(grep -c "Wake up" "$WB")" = 1 ] && grep -q "$WM  from lead: Wake up" "$WB"'
check "[wait] the header carries no body" '! grep -q "the body stays out of wait" "$WB"'
check "[wait] wait marks nothing read and moves no spool file: the body still comes through the hook" \
  'unread qa | grep -q "Wake up" && [ "$(spool_count qa)" -ge 1 ]'
check "[wait] --from: a message from someone else does not end it" \
  '( sleep 2; as docs send qa "Noise" "x" >/dev/null 2>&1 ) & out="$(as qa wait --from lead --timeout 6s 2>/dev/null)"; rc=$?; wait; [ $rc -eq 124 ] && [ -z "$out" ]'
check "[wait] no spool file (as for a Codex agent) and no rescan due: the notice file ends the wait within seconds" \
  'sd="$(find "$WOLFMUX_DATA/state" -path "*/run/docs/mail/new" -type d -not -path "*/teams/*" | head -1)"; if [ -n "$sd" ] && chmod a-w "$sd"; then ( sleep 2; as lead send docs "No spool" x >/dev/null 2>&1 ) & s=$SECONDS; out="$(WOLFMUX_WAIT_RESCAN=9999 as docs wait --timeout 40s 2>/dev/null)"; rc=$?; e=$((SECONDS - s)); wait; chmod u+w "$sd"; echo "rc=$rc e=$e out=$out"; [ $rc -eq 0 ] && printf "%s" "$out" | grep -q "No spool" && [ "$e" -le 12 ] && ! grep -rqs "No spool" "$sd"; else false; fi'
check "[wait] --count 2 waits for two" \
  '( sleep 2; as lead send qa "One" x >/dev/null 2>&1; sleep 2; as docs send qa "Two" x >/dev/null 2>&1 ) & out="$(as qa wait --count 2 --timeout 30s 2>/dev/null)"; rc=$?; wait; [ $rc -eq 0 ] && printf "%s" "$out" | grep -q "One" && printf "%s" "$out" | grep -q "Two"'
check "[wait] mail --wait is the same command" \
  '( sleep 2; as lead send qa "Alias" x >/dev/null 2>&1 ) & out="$(as qa mail --wait --timeout 20s 2>/dev/null)"; rc=$?; wait; [ $rc -eq 0 ] && printf "%s" "$out" | grep -q "from lead: Alias"'
check "[wait] a forged BEADS_ACTOR=lead in qa's pane waits for qa, not for the lead" \
  '( sleep 2; as docs send lead "For lead" x >/dev/null 2>&1 ) & out="$(BEADS_ACTOR=lead WOLFMUX_IDENTITY=lead TEAM_ROLE=qa "$REPO/tests/in-pane" wait --timeout 5s 2>/dev/null)"; rc=$?; wait; [ $rc -eq 124 ] && ! printf "%s" "$out" | grep -q "For lead"'
check "[wait] usage: a timeout above 60m, a bad duration, an unknown option: exit 64 with wait's own words (an unknown command is 64 too)" \
  'a="$(as qa wait --timeout 2h 2>&1)"; ra=$?; b="$(as qa wait --timeout soon 2>&1)"; rb=$?; c="$(as qa wait --bogus 2>&1)"; rc=$?; [ $ra -eq 64 ] && [ $rb -eq 64 ] && [ $rc -eq 64 ] && printf "%s" "$a" | grep -q "wait: --timeout must be between" && printf "%s" "$b" | grep -q "wait: --timeout takes" && printf "%s" "$c" | grep -q "usage: teamctl wait .*unknown: --bogus"'
check "[wait] the human (no agent role) is told wait is for an agent's own mail (exit 64)" \
  'out="$(human --team default wait --timeout 2s 2>&1)"; [ $? -eq 64 ] && printf "%s" "$out" | grep -q "teamctl wait waits for an agent"'
check "[wait] --count 2 with one arrival by the timeout: exit 124, after that one header" \
  '( sleep 2; as lead send qa "Only one" x >/dev/null 2>&1 ) & out="$(as qa wait --count 2 --timeout 8s 2>/dev/null)"; rc=$?; wait; echo "rc=$rc out=$out"; [ $rc -eq 124 ] && printf "%s" "$out" | grep -q "Only one"'
check "[wait] killed (TERM): it leaves no stamp file behind" \
  'before="$(ls "${TMPDIR:-/tmp}" | grep -c "^wolfmux-wait-stamp")"; ( as qa wait --timeout 40s >/dev/null 2>&1 & ); n=0; p=""; while [ -z "$p" ] && [ $n -lt 40 ]; do sleep 0.25; n=$((n + 1)); p="$(pgrep -f "teamctl wait --timeout 40s" | head -1)"; done; sleep 1; mid_="$(ls "${TMPDIR:-/tmp}" | grep -c "^wolfmux-wait-stamp")"; kill -TERM $p; sleep 1; after="$(ls "${TMPDIR:-/tmp}" | grep -c "^wolfmux-wait-stamp")"; echo "p=$p before=$before during=$mid_ after=$after"; [ -n "$p" ] && [ "$mid_" -gt "$before" ] && [ "$after" = "$before" ]'
DB="$(find "$WOLFMUX_DATA/state" -name store.db | head -1)"
check "[wait] a store that cannot be read: exit 69, not 124" \
  '[ -n "$DB" ] && /bin/mv "$DB" "$DB.away" && /bin/mkdir "$DB"; as qa wait --timeout 3s >/dev/null 2>&1; rc=$?; /bin/rmdir "$DB"; /bin/mv "$DB.away" "$DB"; echo "rc=$rc"; [ $rc -eq 69 ]'

echo "== the human as a reader: real process trees (no tree copy) =="
# A new window in the team's session runs below the tmux server (launchd's child, never this
# suite's), on a terminal of its own, in a pane no record names: the human's plain shell pane.
TSOCK="$WOLFMUX_TMUX_SOCKET"
SESS="$(tmux -L "$TSOCK" list-sessions -F '#{session_name}' 2>/dev/null | head -1)"
RUNS="$WORK/runs"
/bin/mkdir -p "$RUNS"
# in_window <name> <command string>: run it in a fresh window, no role; out in $RUNS/<name>, rc in .rc
in_window() {
  /bin/rm -f "$RUNS/$1" "$RUNS/$1.rc"
  tmux -L "$TSOCK" new-window -d -t "$SESS:" "env -u TEAM_ROLE -u BEADS_ACTOR -u WOLFMUX_IDENTITY -u TMUX_PANE_ROLE /bin/bash -c '$2' >'$RUNS/$1' 2>&1; echo \$? >'$RUNS/$1.rc'"
  _wait_rc "$1"
}
_wait_rc() { local n=0; while [ ! -s "$RUNS/$1.rc" ] && [ "$n" -lt 120 ]; do sleep 0.25; n=$((n + 1)); done; }
rc_of() { tr -d ' \n' <"$RUNS/$1.rc" 2>/dev/null; }
TC="$REPO/bin/teamctl"
in_window plain "$TC --team default mail lead --peek"
check "[human] a plain shell pane in the Wolfmux session (no role, no record) reads the lead's mail as the human" \
  '[ "$(rc_of plain)" = 0 ] && grep -q "Lead secret" "$RUNS/plain"'
in_window plainshow "$TC --team default show $LQ"
check "[human] ... and shows any message there" '[ "$(rc_of plainshow)" = 0 ] && grep -q "Docs secret" "$RUNS/plainshow"'
in_window app "/usr/bin/script -q /dev/null $TC --team default mail lead --peek"
check "[human] a shell on a terminal of another app (a new pty, no login above it): the human too" \
  '[ "$(rc_of app)" = 0 ] && grep -q "Lead secret" "$RUNS/app"'
/bin/mkdir -p "$WORK/fakecli"
/bin/ln -s /bin/bash "$WORK/fakecli/claude" # a copy of a system binary is killed (137); a link keeps argv[0]
# a script file, not -c: bash -c execs its last command, and claude would leave the tree
printf '%s\n' "\"$REPO/bin/teamctl\" --team default \"\$@\"" 'exit $?' >"$WORK/fakecli/run"
in_window chat "$WORK/fakecli/claude $WORK/fakecli/run inbox lead"
check "[human] a Claude Code chat outside any team is not the human: inbox refused (77), says why and what to run" \
  '[ "$(rc_of chat)" = 77 ] && grep -q "agent CLI" "$RUNS/chat" && grep -q "in a terminal of their own" "$RUNS/chat"'
in_window chatmail "$WORK/fakecli/claude $WORK/fakecli/run mail lead --peek"
check "[human] ... nor mail of a role (77, no body)" '[ "$(rc_of chatmail)" = 77 ] && ! grep -q "Lead secret" "$RUNS/chatmail"'
in_window chathi "$WORK/fakecli/claude $WORK/fakecli/run _human-inbox --print"
check "[human] ... nor the human's own inbox list (_human-inbox, exit 77)" '[ "$(rc_of chathi)" = 77 ]'
check "[human] a detached process (no terminal) may not open the human's inbox list (77)" \
  'teamctl --team default _human-inbox --print >/dev/null 2>&1; [ $? -eq 77 ]'
check "[gate] an agent may not open the human's inbox list (77)" \
  'as qa _human-inbox --print >/dev/null 2>&1; [ $? -eq 77 ]'
# t83 review round 2 #2: _popup is for the human's key bindings. Every call here names a socket
# that does not exist: a refusal is 77 before tmux is asked; past the gate it is tmux's own error
# (1). No popup opens on a client.
NOSOCK="$WORK/no-such-socket"
check "[gate] an agent may not run _popup (77, before tmux), and the human's mail stays unread" \
  'as qa _popup "$NOSOCK" "" "" 70% mail human >"$WORK/pq" 2>&1; [ $? -eq 77 ] && grep -q "key bindings" "$WORK/pq" && unread human | grep -q "Cto to human"'
check "[gate] ... nor with only BEADS_ACTOR set (77)" \
  'BEADS_ACTOR=qa "$REPO/bin/teamctl" --team default _popup "$NOSOCK" "" "" 70% inbox lead >"$WORK/pb" 2>&1; [ $? -eq 77 ] && grep -q "key bindings" "$WORK/pb"'
in_window chatpop "$WORK/fakecli/claude $WORK/fakecli/run _popup $NOSOCK \"\" \"\" 70% mail human"
check "[gate] a Claude Code chat outside any team may not run _popup (77, says agent CLI)" \
  '[ "$(rc_of chatpop)" = 77 ] && grep -q "key bindings" "$RUNS/chatpop" && grep -q "agent CLI" "$RUNS/chatpop"'
in_window plainpop "$TC --team default _popup $NOSOCK \"\" \"\" 70% mail human"
check "[keep] a plain shell (the human's) passes the _popup gate: it gets as far as tmux (not 77)" \
  '[ -s "$RUNS/plainpop.rc" ] && [ "$(rc_of plainpop)" != 77 ] && ! grep -q "key bindings" "$RUNS/plainpop"'
# prefix N: display-popup on a client. The client is a pty python holds open; the popup's command
# runs below the tmux server, on the popup's own terminal.
PYC="$WORK/client.py"
printf '%s\n' 'import os, pty, sys, time' 'pid, fd = pty.fork()' \
  'if pid == 0:' '    os.execvp("tmux", ["tmux", "-L", sys.argv[1], "attach", "-t", sys.argv[2]])' \
  'end = time.time() + 40' 'while time.time() < end:' '    try:' '        os.read(fd, 65536)' '    except OSError:' '        break' >"$PYC"
TERM=xterm-256color python3 "$PYC" "$TSOCK" "$SESS" >/dev/null 2>&1 &
PYPID=$!
n=0
CLIENT=""
while [ -z "$CLIENT" ] && [ "$n" -lt 40 ]; do sleep 0.25; n=$((n + 1)); CLIENT="$(tmux -L "$TSOCK" list-clients -F '#{client_name}' 2>/dev/null | head -1)"; done
/bin/rm -f "$RUNS/popup" "$RUNS/popup.rc"
[ -z "$CLIENT" ] || tmux -L "$TSOCK" display-popup -c "$CLIENT" -E "env -u TEAM_ROLE -u BEADS_ACTOR -u WOLFMUX_IDENTITY $TC --team default mail lead --peek >'$RUNS/popup' 2>&1; echo \$? >'$RUNS/popup.rc'" >/dev/null 2>&1 &
_wait_rc popup
/bin/rm -f "$RUNS/popuphi" "$RUNS/popuphi.rc"
[ -z "$CLIENT" ] || tmux -L "$TSOCK" display-popup -c "$CLIENT" -E "$TC --team default _human-inbox --print >'$RUNS/popuphi' 2>&1; echo \$? >'$RUNS/popuphi.rc'" >/dev/null 2>&1 &
_wait_rc popuphi
kill "$PYPID" >/dev/null 2>&1
check "[human] a popup on the human's client (prefix N's way) reads as the human" \
  '[ -n "$CLIENT" ] && [ "$(rc_of popup)" = 0 ] && grep -q "Lead secret" "$RUNS/popup"'
check "[human] ... and _human-inbox --print, what prefix N opens, runs there (exit 0)" \
  '[ "$(rc_of popuphi)" = 0 ]'

printf '\n%d passed, %d failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]

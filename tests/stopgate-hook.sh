#!/bin/bash
# stopgate-hook.sh: the stop gate (release 4) end to end, through the real `teamctl _hook Stop`
# of a worker's pane (tests/in-pane), with the policy set through bin/teamctl.
#
#   - policy unset: the Stop answer is the old once-only task reminder, byte for byte, and no
#     stopgate folder and no stop_block count appear
#   - stop-gate workers: three gate answers (additionalContext, never a decision key), the old
#     reminder is not added to them, the fourth Stop has no gate text
#   - teamctl policy stop-gate workers, policy preset delivery, then classic
#   - a rotation under way (ROTATE_STARTED): no gate text
#
# Native store only (the gate is native only). Its own tmux socket, state directory, throwaway
# git repository and stub agents, as tests/ledger.sh.
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
TOP="$(mktemp -d "${TMPDIR:-/tmp}/wolfmux-sgh.XXXXXX")"
export WOLFMUX_HOME="$REPO/config/wolfmux"
export WOLFMUX_BIN_DIR="$REPO/bin"
export WOLFMUX_LAUNCHER_FABLE="$REPO/tests/stub-agent"
export WOLFMUX_LAUNCHER_GLM53="$REPO/tests/stub-agent"
unset WOLFMUX_ROOT TEAM_ROLE BEADS_ACTOR WOLFMUX_IDENTITY WOLFMUX_NOTIFY WOLFMUX_SPLASH WOLFMUX_METERED TMUX TMUX_PANE
unset WOLFMUX_TEAM WOLFMUX_TEAM_ARG WOLFMUX_SESSION WOLFMUX_WORKTREE WOLFMUX_BRANCH WOLFMUX_MODEL WOLFMUX_EXTRA_SETTINGS
unset WOLFMUX_RUN_DIR WOLFMUX_MAIL_BODY_MAX WOLFMUX_INBOX_CLIENTS WOLFMUX_STORE BEADS_DIR WOLFMUX_STOP_GATE
unset WOLFMUX_INBOX_WATCHED
JQ="$(command -v jq)"
# teamctl: the human at their own terminal. A COPY of the tree whose operator.sh says yes (the same
# seam as tests/jobs.sh and tests/mailgate.sh): started detached or from a pane, the real one says
# no and 'teamctl task' is refused (t111). The agents below still run the real tree through in-pane.
HTREE="$TOP/tree"
/bin/mkdir -p "$HTREE"
/bin/cp -R "$REPO/bin" "$REPO/config" "$HTREE/"
printf '\noperator_is_human() { return 0; }\noperator_is_human_reader() { return 0; }\noperator_confirm() { return 0; }\n' >>"$HTREE/config/wolfmux/lib/operator.sh"
teamctl() { WOLFMUX_HOME="$HTREE/config/wolfmux" WOLFMUX_BIN_DIR="$HTREE/bin" "$HTREE/bin/teamctl" "$@"; }
# as an agent, from inside its own pane (tests/in-pane): <role> <teamctl args...>
as() {
  local role="$1"
  shift
  BEADS_ACTOR="$role" TEAM_ROLE="$role" "$REPO/tests/in-pane" "$@"
}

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

SOCKET=""
cleanup() {
  [ -z "$SOCKET" ] || {
    tmux -L "$SOCKET" kill-server >/dev/null 2>&1
    /bin/rm -f "${TMUX_TMPDIR:-/tmp}/tmux-$(id -u)/$SOCKET"
  }
  /bin/rm -rf "$TOP"
}
trap cleanup EXIT

last_task_id() { tail -1 | sed -E 's/^task ([^ ]+) ->.*/\1/'; }

# hook <role> <event> <json>: the CLI's call of that agent's hook, from its own pane
hook() {
  printf '%s' "$3" | BEADS_ACTOR="$1" TEAM_ROLE="$1" WOLFMUX_RUN_DIR="$STATE/run/$1" "$REPO/tests/in-pane" _hook "$2"
}
context_of() { "$JQ" -r '.hookSpecificOutput.additionalContext // empty' 2>/dev/null; }
blocks_of() { teamctl show "$1" --json | "$JQ" -r '.stop_blocks // 0'; }
# policy_of <key>: the value `teamctl policy` lists for it
policy_of() { teamctl policy 2>/dev/null | awk -v k="$1" '$1 == k { print $2; exit }'; }
# the Stop input of a turn end: <stop_hook_active>
stop_input() { printf '{"session_id":"s1","hook_event_name":"Stop","stop_hook_active":%s,"background_tasks":[],"session_crons":[]}' "$1"; }

WORK="$TOP/native"
/bin/mkdir -p "$WORK"
export WOLFMUX_DATA="$WORK/data"
export WOLFMUX_TMUX_SOCKET="wolfmux-sgh-$$"
export WOLFMUX_CLAUDE_PROJECTS="$WORK/claude-projects"
export WOLFMUX_CODEX_SESSIONS="$WORK/codex-sessions"
export WOLFMUX_STORE=native
SOCKET="$WOLFMUX_TMUX_SOCKET"
PROJECT="$WORK/project"
/bin/mkdir -p "$PROJECT"
cd "$PROJECT" || exit 1
git init -q -b main
echo hello >README.md
git add -A
git -c user.name=t -c user.email=t@example.invalid commit -qm "initial commit"
teamctl start fable --no-attach --skip-beads >/dev/null 2>&1
teamctl spawn backend glm53 --no-kickoff >/dev/null 2>&1
sleep 1
STATE="$(ls -d "$WOLFMUX_DATA"/state/* | head -1)"
check "the store is native" '[ "$(teamctl store 2>&1 | grep -c native)" -ge 1 ]'
check "the stop-gate policy is off by default" '[ "$(policy_of stop-gate)" = off ]'

echo "== policy unset: the Stop answer is the old reminder, byte for byte"
T1="$(teamctl task backend "Gate one" -d "the body" | last_task_id)"
as backend claim "$T1" >/dev/null 2>&1
# hand over what the backend's inbox holds (the assignment): only the Stop answer counts below
hook backend PostToolUse '{}' >/dev/null
hook backend PostToolUse '{}' >/dev/null
OUT="$(hook backend Stop "$(stop_input false)")"
WANT="$("$JQ" -cn --arg text "[wolfmux] You are stopping while $T1 \"Gate one\" is in progress under your name. Finished: teamctl done \"<summary>\" --tests \"<command: result>\". Waiting or stuck: teamctl blocked \"<why>\". Already reported or deliberately waiting for an answer: ignore this and stop." \
  '{hookSpecificOutput: {hookEventName: "Stop", additionalContext: $text}}')"
check "the answer is the once-only tasks_hook reminder, byte for byte" '[ "$OUT" = "$WANT" ]'
check "no stopgate folder" '[ ! -e "$STATE/run/backend/stopgate" ]'
check "the stop_blocks count stays 0" '[ "$(blocks_of "$T1")" = 0 ]'
OUT="$(hook backend Stop "$(stop_input false)")"
check "the reminder is once only: the second Stop says nothing" '[ -z "$(printf "%s" "$OUT" | context_of)" ]'
check "still no stop_block count" '[ "$(blocks_of "$T1")" = 0 ]'

echo "== teamctl policy stop-gate workers"
teamctl policy stop-gate workers >/dev/null 2>&1
check "policy stop-gate workers is set" '[ "$(policy_of stop-gate)" = workers ]'

echo "== workers: three gate answers, then the turn may end"
T2="$(teamctl task backend "Gate two" -d "the body" | last_task_id)"
as backend done "$T1" "first" --tests "none: n/a" >/dev/null 2>&1
as backend claim "$T2" >/dev/null 2>&1
hook backend PostToolUse '{}' >/dev/null
hook backend PostToolUse '{}' >/dev/null
for i in 1 2 3; do
  if [ "$i" = 1 ]; then a=false; else a=true; fi
  OUT="$(hook backend Stop "$(stop_input "$a")")"
  C="$(printf '%s' "$OUT" | context_of)"
  check "gate answer $i: additionalContext names $T2, done and blocked" \
    'printf "%s" "$C" | grep -qF "Stop gate ($i of 3): $T2 \"Gate two\"" && printf "%s" "$C" | grep -qF "teamctl done" && printf "%s" "$C" | grep -qF "teamctl blocked"'
  check "gate answer $i: no decision key, one JSON line, hookEventName Stop" \
    'printf "%s" "$OUT" | "$JQ" -e "(has(\"decision\") | not) and .hookSpecificOutput.hookEventName == \"Stop\"" && [ "$(printf "%s\n" "$OUT" | grep -c "")" = 1 ]'
  check "gate answer $i: the old reminder is not added" '! printf "%s" "$C" | grep -qF "You are stopping while"'
  check "gate answer $i: stop_blocks is $i" '[ "$(blocks_of "$T2")" = "$i" ]'
done
OUT="$(hook backend Stop "$(stop_input true)")"
check "fourth Stop: no gate text" '! printf "%s" "$OUT" | context_of | grep -qF "Stop gate"'
check "fourth Stop: the count stays at 3" '[ "$(blocks_of "$T2")" = 3 ]'

echo "== a rotation under way: no gate text"
T3="$(teamctl task backend "Gate three" -d "the body" | last_task_id)"
as backend blocked "$T2" "waiting for the schema" >/dev/null 2>&1
as backend claim "$T3" >/dev/null 2>&1
hook backend PostToolUse '{}' >/dev/null
hook backend PostToolUse '{}' >/dev/null
RUN="$STATE/run/backend"
/bin/mkdir -p "$RUN/memory" "$RUN/rotate.lock"
: >"$RUN/memory/rotate-due"
sleep 300 &
HOLDER=$!
echo "$HOLDER" >"$RUN/rotate.lock/pid"
OUT="$(hook backend Stop "$(stop_input false)")"
check "rotation: no gate text" '! printf "%s" "$OUT" | context_of | grep -qF "Stop gate"'
check "rotation: no task reminder either (the module loop stopped)" '[ -z "$(printf "%s" "$OUT" | context_of)" ]'
check "rotation: the count does not move" '[ "$(blocks_of "$T3")" = 0 ]'
kill "$HOLDER" 2>/dev/null
wait "$HOLDER" 2>/dev/null
/bin/rm -rf "$RUN/rotate.lock" "$RUN/memory/rotate-due"
OUT="$(hook backend Stop "$(stop_input false)")"
check "rotation over: the gate speaks for $T3" 'printf "%s" "$OUT" | context_of | grep -qF "Stop gate (1 of 3): $T3"'

echo "== a running background task: waiting, not stopping"
OUT="$(hook backend Stop '{"stop_hook_active":true,"background_tasks":[{"id":"b1","status":"running"}],"session_crons":[]}')"
check "background task running: no gate text, the count stays" '! printf "%s" "$OUT" | context_of | grep -qF "Stop gate" && [ "$(blocks_of "$T3")" = 1 ]'

echo "== a watched pane: silent"
OUT="$(printf '%s' "$(stop_input true)" | WOLFMUX_INBOX_WATCHED=error BEADS_ACTOR=backend TEAM_ROLE=backend WOLFMUX_RUN_DIR="$RUN" "$REPO/tests/in-pane" _hook Stop)"
check "watched: no output and the count stays" '[ -z "$OUT" ] && [ "$(blocks_of "$T3")" = 1 ]'

echo "== WOLFMUX_STOP_GATE=off switches it off"
OUT="$(printf '%s' "$(stop_input true)" | WOLFMUX_STOP_GATE=off BEADS_ACTOR=backend TEAM_ROLE=backend WOLFMUX_RUN_DIR="$RUN" "$REPO/tests/in-pane" _hook Stop)"
check "WOLFMUX_STOP_GATE=off: no gate text, the count stays" '! printf "%s" "$OUT" | context_of | grep -qF "Stop gate" && [ "$(blocks_of "$T3")" = 1 ]'

echo "== teamctl policy preset delivery, then classic"
teamctl policy stop-gate off >/dev/null 2>&1
AUT0="$(policy_of autonomy)"
CB0="$(policy_of context-budget)"
P_OUT="$(teamctl policy preset delivery 2>&1)"
P_RC=$?
check "preset delivery: exit 0" '[ "$P_RC" -eq 0 ]'
check "preset delivery: the six keys" \
  '[ "$(policy_of lead-rotation)" = auto ] && [ "$(policy_of reader-model)" = haiku ] && [ "$(policy_of task-contract)" = require ] && [ "$(policy_of review-gate)" = on ] && [ "$(policy_of clocks)" = on ] && [ "$(policy_of stop-gate)" = workers ]'
check "preset delivery: autonomy and context-budget untouched" \
  '[ "$(policy_of autonomy)" = "$AUT0" ] && [ "$(policy_of context-budget)" = "$CB0" ]'
OUT="$(hook backend Stop "$(stop_input true)")"
check "after delivery the gate speaks again" 'printf "%s" "$OUT" | context_of | grep -qF "Stop gate (2 of 3): $T3"'
P_OUT="$(teamctl policy preset classic 2>&1)"
P_RC=$?
check "preset classic: exit 0" '[ "$P_RC" -eq 0 ]'
check "preset classic: the six keys off" \
  '[ "$(policy_of lead-rotation)" = off ] && [ "$(policy_of reader-model)" = off ] && [ "$(policy_of task-contract)" = off ] && [ "$(policy_of review-gate)" = off ] && [ "$(policy_of clocks)" = off ] && [ "$(policy_of stop-gate)" = off ]'
OUT="$(hook backend Stop "$(stop_input true)")"
check "after classic: no gate text, the count stays" '! printf "%s" "$OUT" | context_of | grep -qF "Stop gate" && [ "$(blocks_of "$T3")" = 2 ]'
check "preset: a worker is refused" '! as backend policy preset delivery >/dev/null 2>&1 && [ "$(policy_of stop-gate)" = off ]'
check "preset: an unknown name is a usage error" '! teamctl policy preset fast >/dev/null 2>&1'

tmux -L "$SOCKET" kill-server >/dev/null 2>&1
cd "$TOP" || true

echo
echo "stopgate-hook: $passed passed, $failed failed"
[ "$failed" -eq 0 ]

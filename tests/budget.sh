#!/bin/bash
# tests/budget.sh — lib/budget.sh: the token budget warning. The store, tokens, contract and mail
# functions are stubs that record their calls.
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/wm-budget.XXXXXX")" || exit 1
trap '/bin/rm -rf "$WORK"' EXIT
JQ_BIN="$(command -v jq)" || { echo "jq is needed" >&2; exit 1; }
export WOLFMUX_HOME="$REPO/config/wolfmux"
unset TEAM_ROLE BEADS_ACTOR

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

# shellcheck source=/dev/null
. "$WOLFMUX_HOME/lib/budget.sh"
# kept for the one test of the real detach; the other tests run in the foreground
eval "$(declare -f _budget_detach | sed '1s/_budget_detach/_budget_detach_real/')"
_budget_detach() { call detach; ("$@"); }

# ---- stubs ----
CALLS="$WORK/calls"
call() { printf '%s\n' "$*" >>"$CALLS"; }
contract_on() { [ "$ON" = 1 ]; }
hook_load_project() { call load; TEAM="$T_TEAM"; }
hook_context() { HOOK_CONTEXT="$HOOK_CONTEXT$1"; }
team_identity() { if [ "$1" = default ]; then echo "$2"; else echo "$1.$2"; fi; }
reg_field() { [ "$2" = family ] && echo "$FAMILY"; }
store_tasks_json() { call "tasks $1 $2"; printf '%s\n' "$TASKS"; }
tokens_task_json() { call "tokens $1"; printf '%s\n' "$TOKENS"; }
store_events_json() {
  [ "$EVENTS_RC" = 0 ] || return "$EVENTS_RC"
  if [ -f "$WORK/event-$2" ]; then echo '[{"rowid":1}]'; else echo '[]'; fi
}
store_event_add() {
  [ "$ADD_RC" = 0 ] || return "$ADD_RC"
  call "event $1 $2 $3 $4"
  : >"$WORK/event-$3"
}
memory_store_lead_message() { call "msg to=$1 from=$2 subject=$3"; printf '%s\n' "$4" >>"$WORK/bodies"; }

RUN="$WORK/state/run/api"
meta() { printf '{\n  "policy_task_contract": "%s"\n}\n' "$1" >"$WORK/state/meta.json" 2>/dev/null || { /bin/mkdir -p "$WORK/state" && meta "$1"; }; }
age() { touch -t 202001010000 "$1"; }
reset() {
  /bin/rm -rf "$RUN" "$WORK/state" "$WORK"/event-* "$CALLS" "$WORK/bodies"
  /bin/mkdir -p "$RUN"
  meta warn
  unset WOLFMUX_TASK_CONTRACT
  : >"$CALLS"
  : >"$WORK/bodies"
  ON=1 FAMILY=claude T_TEAM=default TEAM="" EVENTS_RC=0 ADD_RC=0
  WOLFMUX_LEAD_ROLE=lead WOLFMUX_DEFAULT_TEAM=default
  HOOK_ROLE=api HOOK_RUN="$RUN" HOOK_CONTEXT=""
  TASKS='[{"id":"t5","status":"in_progress","budget_tokens":1000}]'
  TOKENS='{"input":100,"output":200,"cache_read":600,"cache_write":101}'
}
count() { grep -c "^$1" "$CALLS" || true; }

echo "== off"
reset; ON=0; budget_hook Stop >"$WORK/out" 2>&1
check "off: no message, no token read, no event" '[ "$(count msg)" = 0 ] && [ "$(count tokens)" = 0 ] && [ "$(count event)" = 0 ]'
check "off: prints nothing and writes nothing in the run dir" '[ ! -s "$WORK/out" ] && [ -z "$(ls -A "$RUN")" ]'
reset; unset -f contract_on; budget_hook Stop
check "no contract module: nothing" '[ "$(count tokens)" = 0 ] && [ "$(count msg)" = 0 ]'
contract_on() { [ "$ON" = 1 ]; }

reset; meta off; budget_hook Stop
check "policy off: no process started, project not loaded" '[ ! -s "$CALLS" ]'
reset; /bin/rm "$WORK/state/meta.json"; budget_hook Stop
check "policy never set: no process started" '[ ! -s "$CALLS" ]'
reset; meta off; WOLFMUX_TASK_CONTRACT=require; budget_hook Stop
check "stored off beats the environment" '[ ! -s "$CALLS" ]'
reset; /bin/rm "$WORK/state/meta.json"; WOLFMUX_TASK_CONTRACT=warn; budget_hook Stop
check "on by environment: it looks" '[ "$(count detach)" = 1 ]'
reset; printf '{"policy_task_contract":"require","x":"y"}\n' >"$WORK/state/meta.json"; budget_hook Stop
check "on in a one-line meta.json: it looks" '[ "$(count detach)" = 1 ]'

echo "== at most one count per task every 2 minutes"
reset; TOKENS='{"input":1,"output":1,"cache_read":1,"cache_write":1}'; budget_hook Stop; budget_hook Stop
check "a second Stop at once does not read the transcript" '[ "$(count tokens)" = 1 ]'
age "$RUN/budget/counted-t5"; budget_hook Stop
check "after 2 minutes it counts again" '[ "$(count tokens)" = 2 ]'

echo "== under budget"
reset; TOKENS='{"input":100,"output":200,"cache_read":600,"cache_write":100}'; budget_hook Stop
check "at the budget: no message" '[ "$(count tokens)" = 1 ] && [ "$(count msg)" = 0 ] && [ "$(count event)" = 0 ]'

echo "== over budget"
reset; budget_hook Stop >"$WORK/out" 2>&1
check "all four kinds are summed" 'grep -qx "event budget_over api t5 {\"tokens\":1001,\"budget\":1000}" "$CALLS"'
check "one message to the worker" '[ "$(grep -c "^msg to=api from=wolfmux " "$CALLS")" = 1 ]'
check "one message to the lead" '[ "$(grep -c "^msg to=lead from=api " "$CALLS")" = 1 ]'
check "the messages name task and numbers" 'grep -q "t5.*1001.*1000" "$WORK/bodies"'
check "HOOK_CONTEXT stays empty, nothing printed" '[ -z "$HOOK_CONTEXT" ] && [ ! -s "$WORK/out" ]'
check "the worker is asked by its identity" 'grep -qx "tasks api in_progress" "$CALLS"'
budget_hook Stop
check "second Stop: no more messages, no token read" '[ "$(count msg)" = 2 ] && [ "$(count tokens)" = 1 ]'
/bin/rm -rf "$RUN/budget"; budget_hook Stop
check "the store event alone also stops a repeat" '[ "$(count msg)" = 2 ] && [ "$(count event)" = 1 ]'

echo "== team identities"
reset; T_TEAM=blue BEADS_ACTOR=blue.api; budget_hook Stop
check "another team: its own lead is told" 'grep -q "^msg to=blue.lead from=blue.api " "$CALLS" && grep -q "^msg to=blue.api from=wolfmux " "$CALLS"'
unset BEADS_ACTOR

echo "== nothing to say"
reset; TOKENS='{"unmeasured":"overlap"}'; budget_hook Stop
check "unmeasured: no message" '[ "$(count msg)" = 0 ] && [ "$(count event)" = 0 ]'
reset; TOKENS=""; budget_hook Stop
check "no token answer: no message" '[ "$(count msg)" = 0 ] && [ "$(count event)" = 0 ]'
reset; FAMILY=codex; budget_hook Stop
check "Codex: nothing" '[ "$(count tokens)" = 0 ] && [ "$(count msg)" = 0 ]'
reset; HOOK_ROLE=lead; budget_hook Stop
check "the lead: nothing, no project load" '[ ! -s "$CALLS" ]'
reset; budget_hook PostToolUse
check "PostToolUse: nothing" '[ ! -s "$CALLS" ]'
reset; TASKS='[{"id":"t5","status":"in_progress","budget_tokens":null},{"id":"t6","status":"in_progress"}]'; budget_hook Stop
check "no budget on the task: no token read" '[ "$(count tokens)" = 0 ] && [ "$(count msg)" = 0 ]'
reset; EVENTS_RC=78; budget_hook Stop
check "events cannot be read: no message" '[ "$(count msg)" = 0 ]'
reset; ADD_RC=1; budget_hook Stop
check "event cannot be written: no message (it would repeat)" '[ "$(count msg)" = 0 ]'
reset; /bin/mkdir -p "$RUN/budget/lock-t5"; budget_hook Stop
check "another run holds the task: no message" '[ "$(count msg)" = 0 ]'

reset; /bin/mkdir -p "$RUN/budget/lock-t5"; age "$RUN/budget/lock-t5"; budget_hook Stop
check "a lock older than 10 minutes is replaced" '[ "$(count msg)" = 2 ] && [ ! -e "$RUN/budget/lock-t5" ]'
reset; FAMILY=""; budget_hook Stop
check "family unknown: nothing" '[ "$(count tokens)" = 0 ]'
check "the source does not start the detach with ((" '! grep -q "{ ((\"" "$WOLFMUX_HOME/lib/budget.sh"'

echo "== two tasks"
reset; TASKS='[{"id":"t5","budget_tokens":1000},{"id":"t7","budget_tokens":5000}]'; budget_hook Stop
check "only the task over its budget warns" '[ "$(count msg)" = 2 ] && grep -q "^event budget_over api t5 " "$CALLS" && ! grep -q "budget_over api t7" "$CALLS"'

echo "== under set -e, detached"
reset
(set -euo pipefail; EVENTS_RC=1; budget_hook Stop; echo ok) >"$WORK/out" 2>&1
check "a failing store never fails the caller" 'grep -qx ok "$WORK/out"'
reset
tokens_task_json() { sleep 2; call "tokens $1"; printf '%s\n' "$TOKENS"; }
start=$SECONDS
out="$(_budget_detach() { _budget_detach_real "$@"; }; budget_hook Stop)"
check "the hook does not wait for the sum" '[ $((SECONDS - start)) -lt 2 ] && [ -z "$out" ]'
waited=0
while [ "$(count msg)" != 2 ] && [ "$waited" -lt 100 ]; do sleep 0.1; waited=$((waited + 1)); done
check "the detached run still warns" '[ "$(count msg)" = 2 ]'

printf '\n%d passed, %d failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]

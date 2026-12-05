#!/bin/bash
# tests/stopgate.sh — tests for lib/stopgate.sh (release 4: the stop gate). Native store in a
# temp project. Standalone: bash tests/stopgate.sh
#
# The schema 3 store functions (store_task_stop_block, item key stop_blocks, store_events_json,
# store_task_msg_since) are used when the store has them. Before schema 3 is merged they are
# stubbed below with the contract's behaviour: a counter per task that the store resets on every
# status change, and a stop_block event per counted block.
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/wolfmux-stopgate-test.XXXXXX")"
export WOLFMUX_HOME="$REPO/config/wolfmux"
export WOLFMUX_DATA="$WORK/data"
export WOLFMUX_PROVIDERS=""
unset WOLFMUX_ROOT TEAM_ROLE BEADS_ACTOR BEADS_DIR WOLFMUX_TEAM WOLFMUX_TEAM_ARG WOLFMUX_STORE WOLFMUX_SQLITE_BIN \
  WOLFMUX_HUMAN TMUX TMUX_PANE WOLFMUX_NOTIFY WOLFMUX_STOP_GATE WOLFMUX_INBOX_WATCHED

for module in provider-env common registry tmuxctl worktree beads policy approvals agents store inbox hooks stopgate; do
  # shellcheck source=/dev/null
  . "$WOLFMUX_HOME/lib/$module.sh"
done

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
trap '/bin/rm -rf "$WORK"' EXIT

# --- stubs for the schema 3 store, only where the real store lacks them ------------------------
STUB_STORE=""
if ! declare -F store_task_stop_block >/dev/null; then
  STUB_STORE=1
  eval "$(declare -f store_tasks_json | /usr/bin/sed '1s/store_tasks_json/_stub_real_tasks_json/')"
  eval "$(declare -f store_task_status | /usr/bin/sed '1s/store_task_status/_stub_real_task_status/')"
  eval "$(declare -f store_task_claim | /usr/bin/sed '1s/store_task_claim/_stub_real_task_claim/')"
  eval "$(declare -f store_task_close | /usr/bin/sed '1s/store_task_close/_stub_real_task_close/')"
  _stub_sb() { printf '%s/stub-sb/%s\n' "$WORK" "$1"; }
  _stub_reset() { /bin/rm -f "$(_stub_sb "$1")"; }
  store_task_status() { _stub_real_task_status "$@" && _stub_reset "$1"; }
  store_task_claim() { _stub_real_task_claim "$@" && _stub_reset "$1"; }
  store_task_close() { _stub_real_task_close "$@" && _stub_reset "$1"; }
  store_tasks_json() {
    local out id n f
    out="$(_stub_real_tasks_json "$@")" || return 1
    for f in "$WORK"/stub-sb/*; do
      [ -f "$f" ] || continue
      id="${f##*/}"
      n="$(/bin/cat "$f")"
      out="$(printf '%s' "$out" | "$JQ_BIN" -c --arg id "$id" --argjson n "$n" 'map(if .id == $id then .stop_blocks = $n else . end)')"
    done
    printf '%s\n' "$out" | "$JQ_BIN" -c 'map(.stop_blocks //= 0)'
  }
  store_task_stop_block() {
    local item n f
    [ -n "${STUB_STOP_BLOCK_FAIL:-}" ] && return 1
    item="$(store_item_json "$1")" || return 1
    [ "$(printf '%s' "$item" | "$JQ_BIN" -r .assignee)" = "$2" ] || return 4
    [ "$(printf '%s' "$item" | "$JQ_BIN" -r .status)" = "in_progress" ] || return 5
    /bin/mkdir -p "$WORK/stub-sb"
    f="$(_stub_sb "$1")"
    n="$(/bin/cat "$f" 2>/dev/null || printf 0)"
    n=$((n + 1))
    printf '%s\n' "$n" >"$f"
    "$JQ_BIN" -cn --arg at "$(now_iso)" --arg actor "$2" --arg ref "$1" --argjson n "$n" \
      '{at:$at,actor:$actor,ref:$ref,detail:{count:$n}}' >>"$WORK/stub-events"
    printf '%s\n' "$n"
  }
fi
if ! declare -F store_events_json >/dev/null; then
  store_events_json() { # <kind>: only stop_block is stubbed
    [ "$1" = "stop_block" ] || { printf '[]\n'; return 0; }
    if [ -f "$WORK/stub-events" ]; then
      "$JQ_BIN" -sc 'to_entries | map(.value + {rowid: (.key + 1)})' "$WORK/stub-events"
    else
      printf '[]\n'
    fi
  }
fi
STUB_MSG_SINCE=1
if declare -F store_task_msg_since >/dev/null; then STUB_MSG_SINCE=""; fi
if [ -n "$STUB_MSG_SINCE" ]; then
  # answered tasks are listed in $ANSWERED (" t3 t7 ")
  store_task_msg_since() { case " ${ANSWERED:-} " in *" $1 "*) return 0 ;; esac; return 1; }
fi

# policy keys stop-gate (hooks H4 to H7) and clocks (release 3), until they are merged
if ! policy_valid stop-gate workers 2>/dev/null; then
  eval "$(declare -f policy_valid | /usr/bin/sed '1s/policy_valid/_stub_real_policy_valid/')"
  policy_valid() {
    case "$1:$2" in stop-gate:off | stop-gate:workers | stop-gate:all | clocks:on | clocks:off) return 0 ;; esac
    _stub_real_policy_valid "$@"
  }
fi

# --- other seams --------------------------------------------------------------------------------
READY_FAIL=""
_inbox_hook_ready() { [ -z "$READY_FAIL" ] || return 1; INBOX_ROLE="$HOOK_ROLE" INBOX_PANE="%1"; return 0; }
inbox_claude_lead_attached() { return 1; }
_stopgate_detach() { "$@"; } # synchronous here, detached in the hook
memory_store_lead_message() { printf '%s|%s|%s|%s\n' "$1" "$2" "$3" "$4" >>"$WORK/lead-messages"; }

# --- project ------------------------------------------------------------------------------------
new_native_repo() {
  local dir="$WORK/$1"
  /bin/mkdir -p "$dir"
  (cd "$dir" && "$GIT_BIN" init -q -b main && echo hello >README.md && "$GIT_BIN" add -A \
    && "$GIT_BIN" -c user.name=test -c user.email=test@example.invalid commit -qm initial) >/dev/null
  cd "$dir" || exit 1
  PROJECT_STATE="" ROOT=""
  load_project
  store_set_kind native
  store_native_ensure
  /bin/rm -rf "$WORK/stub-sb" "$WORK/stub-events" "$WORK/lead-messages"
}
db() { "$SQLITE_BIN" "$(store_db)" "$@"; }
gate_dir() { printf '%s/run/%s\n' "$1" "$2"; } # <state-dir> <role>
set_policy() { # <value> [state-dir]
  local STATE_DIR="${2:-$TEAM_STATE}"
  /bin/mkdir -p "$STATE_DIR"
  meta_put policy_stop_gate "$1"
}
as_role() { # <role> [identity] [state-dir]
  HOOK_ROLE="$1"
  TEAM_ROLE="$1"
  BEADS_ACTOR="${2:-$1}"
  HOOK_RUN="$(gate_dir "${3:-$TEAM_STATE}" "$1")"
  /bin/mkdir -p "$HOOK_RUN/mail" "$HOOK_RUN/memory"
}
INPUT_DEFAULT='{"hook_event_name":"Stop","stop_hook_active":false}'
stop() { # [json]: one Stop through the gate; sets OUT (the text) and SPOKE
  HOOK_INPUT="${1:-$INPUT_DEFAULT}"
  HOOK_CONTEXT=""
  STOPGATE_SPOKE=""
  stopgate_hook Stop || true
  OUT="$HOOK_CONTEXT"
  SPOKE="${STOPGATE_SPOKE:-}"
}
has() { printf '%s\n' "$OUT" | /usr/bin/grep -qF -- "$1"; }
blocks_of() { store_tasks_json "" "" | "$JQ_BIN" -r --arg id "$1" '.[] | select(.id == $id) | .stop_blocks // 0'; }
events_n() { store_events_json stop_block | "$JQ_BIN" -r 'length'; }
messages_n() { if [ -f "$WORK/lead-messages" ]; then /usr/bin/wc -l <"$WORK/lead-messages" | /usr/bin/tr -d ' '; else printf 0; fi; }
mk_task() { # <assignee> <title> [creator] — prints the id, task left open
  store_task_create "${3:-lead}" "$1" 2 "$2" "body"
}
claim() { store_task_claim "$1" "$2" >/dev/null; }

TEAM_STATE=""
echo "worker gate: off"
new_native_repo w1
TEAM_STATE="$STATE_DIR"
as_role backend
T1="$(mk_task backend "Build the parser")"
claim "$T1" backend
stop
check "policy unset: no text" '[ -z "$OUT" ] && [ -z "$SPOKE" ]'
check "policy unset: stop_blocks stays 0" '[ "$(blocks_of "$T1")" = 0 ]'
check "policy unset: no stopgate folder" '[ ! -e "$HOOK_RUN/stopgate" ]'
check "policy unset: no stop_block event" '[ "$(events_n)" = 0 ]'
set_policy off
stop
check "policy off: no text" '[ -z "$OUT" ]'
check "policy off: stop_blocks stays 0" '[ "$(blocks_of "$T1")" = 0 ]'
check "policy off: no stopgate folder" '[ ! -e "$HOOK_RUN/stopgate" ]'
# off must not even ask the store
sqlite_calls=0
_saved_sq="$(declare -f _sq)"
_sq() { sqlite_calls=$((sqlite_calls + 1)); return 1; }
stop
eval "$_saved_sq"
check "policy off: no sqlite3 call" '[ "$sqlite_calls" = 0 ]'

echo "worker gate: off starts no process"
REAL_JQ="$JQ_BIN"
printf '#!/bin/sh\necho x >>"%s"\nexec "%s" "$@"\n' "$WORK/jq-calls" "$REAL_JQ" >"$WORK/jq-count"
/bin/chmod +x "$WORK/jq-count"
jq_calls_of_a_stop() {
  /bin/rm -f "$WORK/jq-calls"
  JQ_BIN="$WORK/jq-count"
  stop
  JQ_BIN="$REAL_JQ"
  if [ -f "$WORK/jq-calls" ]; then /usr/bin/wc -l <"$WORK/jq-calls" | /usr/bin/tr -d ' '; else printf 0; fi
}
meta_put policy_stop_gate off
check "stored off: no process" '[ "$(jq_calls_of_a_stop)" = 0 ]'
meta_put policy_stop_gate ""
check "stored empty (preset classic): no process" '[ "$(jq_calls_of_a_stop)" = 0 ]'
/bin/rm -f "$STATE_DIR/meta.json"
meta_put policy_other x
check "key not in meta.json: no process" '[ "$(jq_calls_of_a_stop)" = 0 ]'
/bin/rm -f "$STATE_DIR/meta.json"
check "no meta.json: no process" '[ "$(jq_calls_of_a_stop)" = 0 ]'

echo "worker gate: workers"
set_policy workers
stop
check "workers, in_progress: speaks" '[ -n "$SPOKE" ]'
check "text names the task id" 'has "$T1"'
check "text names the title" 'has "Build the parser"'
check "text names teamctl done" 'has "teamctl done"'
check "text names teamctl blocked" 'has "teamctl blocked"'
check "text counts 1 of 3" 'has "(1 of 3)"'
check "counter is 1" '[ "$(blocks_of "$T1")" = 1 ]'
stop '{"hook_event_name":"Stop","stop_hook_active":true}'
check "stop_hook_active true: still speaks (2 of 3)" '[ -n "$SPOKE" ] && has "(2 of 3)"'
check "block 2 is not the last" '! has "This is the last reminder"'
stop '{"stop_hook_active":true}'
check "call 3 speaks, last reminder" '[ -n "$SPOKE" ] && has "(3 of 3)" && has "This is the last reminder"'
stop
check "call 4 is silent" '[ -z "$OUT" ] && [ -z "$SPOKE" ]'
stop
check "call 5 is silent" '[ -z "$OUT" ]'
check "three stop_block events" '[ "$(events_n)" = 3 ]'
check "counter stays 3" '[ "$(blocks_of "$T1")" = 3 ]'

echo "worker gate: cap report"
check "cap: one message to the lead (clocks off)" '[ "$(messages_n)" = 1 ]'
check "cap message goes to lead from backend" '/usr/bin/grep -q "^lead|backend|$T1: stopped without done or blocked|" "$WORK/lead-messages"'
check "cap message body names teamctl show" '/usr/bin/grep -qF "teamctl show $T1" "$WORK/lead-messages"'
check "cap: a stop-cap event log line" '/usr/bin/grep -q "\"type\":\"stop-cap\"" "$STATE_DIR/events.jsonl"'
check "cap: the .capped file holds status_since" '[ -s "$HOOK_RUN/stopgate/$T1.capped" ]'
stop
check "cap: no second message" '[ "$(messages_n)" = 1 ]'
check "cap: one stop-cap line" '[ "$(/usr/bin/grep -c "\"type\":\"stop-cap\"" "$STATE_DIR/events.jsonl")" = 1 ]'

echo "worker gate: statuses"
store_task_status "$T1" blocked >/dev/null
stop
check "blocked: silent" '[ -z "$OUT" ]'
store_task_status "$T1" in_progress >/dev/null
check "blocked then claimed again: store reset the counter" '[ "$(blocks_of "$T1")" = 0 ]'
stop
check "after the reset: counts from 1" '[ -n "$SPOKE" ] && has "(1 of 3)"'
store_task_status "$T1" open >/dev/null
stop
check "open: silent" '[ -z "$OUT" ]'
claim "$T1" backend
db "UPDATE task SET status='review' WHERE id=${T1#t};"
stop
check "review: silent" '[ -z "$OUT" ]'
db "UPDATE task SET status='in_progress' WHERE id=${T1#t};"
store_task_close "$T1" done >/dev/null
stop
check "closed: silent" '[ -z "$OUT" ]'

echo "worker gate: asks"
new_native_repo w2
TEAM_STATE="$STATE_DIR"
set_policy workers
as_role backend
A1="$(mk_task backend "First task")"
claim "$A1" backend
ask_task_pending() { [ "$1" = "$A1" ]; }
stop
check "open ask: silent" '[ -z "$OUT" ]'
check "open ask: counter does not move" '[ "$(blocks_of "$A1")" = 0 ]'
A2="$(mk_task backend "Second task")"
claim "$A2" backend
stop
check "two tasks, first has an ask: the second is named" '[ -n "$SPOKE" ] && has "$A2" && ! has "$A1"'
unset -f ask_task_pending

echo "worker gate: quiet cases"
new_native_repo w3
TEAM_STATE="$STATE_DIR"
set_policy workers
as_role backend
Q1="$(mk_task backend "Quiet task")"
claim "$Q1" backend
WOLFMUX_INBOX_WATCHED="%1"
stop
check "watched pane: silent" '[ -z "$OUT" ]'
check "watched pane: counter does not move" '[ "$(blocks_of "$Q1")" = 0 ]'
WOLFMUX_INBOX_WATCHED=""
READY_FAIL=1
stop
check "hook not ready (not its pane): silent" '[ -z "$OUT" ] && [ "$(blocks_of "$Q1")" = 0 ]'
READY_FAIL=""
stop '{"background_tasks":[{"id":"b1","status":"running"}]}'
check "running background task: silent" '[ -z "$OUT" ]'
stop '{"background_tasks":[{"id":"b1","status":"completed"}]}'
check "finished background task: speaks" '[ -n "$SPOKE" ]'
stop '{"session_crons":[{"id":"c1"}]}'
check "scheduled wake-up: silent" '[ -z "$OUT" ]'
: >"$HOOK_RUN/memory/rotate-due"
stop
check "rotate-due: silent" '[ -z "$OUT" ]'
/bin/rm -f "$HOOK_RUN/memory/rotate-due"
/bin/mkdir -p "$HOOK_RUN/rotate.lock" # the lead's `teamctl rotate`: no rotate-due, it waits for idle
stop
check "rotate.lock held: silent" '[ -z "$OUT" ] && [ -z "$SPOKE" ]'
/bin/rmdir "$HOOK_RUN/rotate.lock"
stop '{"agent_id":"sub1"}'
check "subagent (agent_id): silent" '[ -z "$OUT" ]'
WOLFMUX_STOP_GATE=off
stop
check "WOLFMUX_STOP_GATE=off: silent" '[ -z "$OUT" ]'
unset WOLFMUX_STOP_GATE
STUB_STOP_BLOCK_FAIL=1
_real_sb="$(declare -f store_task_stop_block)"
store_task_stop_block() { return 1; }
stop
check "store_task_stop_block fails: silent" '[ -z "$OUT" ] && [ -z "$SPOKE" ]'
store_task_stop_block() { printf '4\n'; } # two Stops raced
stop
check "count above 3 (a race): silent" '[ -z "$OUT" ]'
eval "$_real_sb"
unset STUB_STOP_BLOCK_FAIL
HOOK_CONTEXT=""
stopgate_hook PostToolUse
check "another event: silent" '[ -z "$HOOK_CONTEXT" ]'
as_role lead
L0="$(mk_task lead "Lead's own work")"
claim "$L0" lead
stop
check "lead role under workers: silent" '[ -z "$OUT" ]'
as_role backend
store_set_kind beads
stop
check "Beads backend: silent" '[ -z "$OUT" ]'
store_set_kind native

echo "worker gate: named team"
new_native_repo w4
NAMED="$PROJECT_STATE/teams/review"
/bin/mkdir -p "$NAMED"
set_policy workers "$NAMED"
as_role backend review.backend "$NAMED"
N1="$(mk_task review.backend "Named team task" review.lead)"
claim "$N1" review.backend
STATE_DIR="$PROJECT_STATE" # some other team's value, as a hook may have it
stop
check "named team: speaks (policy read from teams/review)" '[ -n "$SPOKE" ] && has "$N1"'
check "named team: STATE_DIR is not changed by the gate" '[ "$STATE_DIR" = "$PROJECT_STATE" ]'
stop
stop
WOLFMUX_TEAM=review
stop
check "named team cap: message to review.lead" '/usr/bin/grep -q "^review.lead|review.backend|$N1: " "$WORK/lead-messages"'
check "named team cap: event line in the team's log" '/usr/bin/grep -q "stop-cap" "$NAMED/events.jsonl"'
unset WOLFMUX_TEAM

echo "worker gate: cap with clocks on"
new_native_repo w5
TEAM_STATE="$STATE_DIR"
set_policy workers
(STATE_DIR="$TEAM_STATE"; meta_put policy_clocks on)
as_role backend
C1="$(mk_task backend "Clocked task")"
claim "$C1" backend
stop; stop; stop; stop
check "clocks on: cap sends no message" '[ "$(messages_n)" = 0 ]'
check "clocks on: cap still logs" '/usr/bin/grep -q "stop-cap" "$STATE_DIR/events.jsonl"'

echo "worker gate: contract check lines"
new_native_repo w6
TEAM_STATE="$STATE_DIR"
set_policy workers
as_role backend
K1="$(mk_task backend "Checked task")"
claim "$K1" backend
contract_checks_summary() { printf 'bash tests/x.sh: not run\n'; }
stop
check "check lines added" 'has "Checks not passed yet:" && has "bash tests/x.sh: not run"'
unset -f contract_checks_summary
stop
check "no summary function: no check header" '! has "Checks not passed yet:"'

echo "stopgate_policy_check"
new_native_repo p1
check "native: workers accepted" '(stopgate_policy_check workers)'
check "native: all accepted" '(stopgate_policy_check all)'
store_set_kind beads
check "beads: off accepted" '(stopgate_policy_check off)'
check "beads: workers refused" '! (stopgate_policy_check workers)'
check "beads: refusal names the migration" '(stopgate_policy_check workers) 2>&1 | /usr/bin/grep -q "teamctl store native"'
store_set_kind native

echo "lead gate"
new_native_repo l1
TEAM_STATE="$STATE_DIR"
set_policy all
as_role backend
R1="$(mk_task backend "Review me")"
claim "$R1" backend
db "UPDATE task SET status='review' WHERE id=${R1#t};"
B1="$(mk_task backend "Blocked one")"
claim "$B1" backend
store_task_status "$B1" blocked >/dev/null
B2="$(mk_task backend "Blocked and answered")"
claim "$B2" backend
store_task_status "$B2" blocked >/dev/null
O1="$(mk_task backend "Other lead's review" review.lead)"
claim "$O1" backend
db "UPDATE task SET status='review' WHERE id=${O1#t};"
ANSWERED=" $B2 "
if [ -z "$STUB_MSG_SINCE" ]; then
  store_msg_create lead backend "answer" "go on" >/dev/null
  db "UPDATE msg SET task_id=${B2#t} WHERE id=(SELECT MAX(id) FROM msg);"
fi
as_role lead
stop
check "lead with a review task: speaks" '[ -n "$SPOKE" ] && has "In review: $R1"'
check "lead: unanswered blocked task named" 'has "Blocked and not answered: $B1"'
check "lead: answered blocked task not named" '! has "$B2"'
check "lead: another lead's task not named" '! has "$O1"'
check "lead: names teamctl accept and send" 'has "teamctl accept" && has "teamctl send"'
check "lead: counter file written" '[ -f "$HOOK_RUN/stopgate/$R1" ] && [ "$(/usr/bin/awk "{print \$2}" "$HOOK_RUN/stopgate/$R1")" = 1 ]'
check "lead: no stop_block event" '[ "$(events_n)" = 0 ]'
stop
stop
check "lead: third time still speaks" '[ -n "$SPOKE" ] && has "$R1"'
stop
check "lead: at 3 a task is no longer named" '[ -z "$OUT" ]'
check "lead cap: no message" '[ "$(messages_n)" = 0 ]'
check "lead cap: log line" '/usr/bin/grep -q "stop-cap" "$STATE_DIR/events.jsonl"'
# another status_since means a fresh count
printf '2000-01-01T00:00:00Z 3\n' >"$HOOK_RUN/stopgate/$R1"
stop
check "lead: another status_since counts from 0" '[ -n "$SPOKE" ] && has "$R1"'
set_policy workers
/bin/rm -rf "$HOOK_RUN/stopgate"
stop
check "lead under workers: silent" '[ -z "$OUT" ]'
check "lead under workers: no files" '[ ! -e "$HOOK_RUN/stopgate" ]'
set_policy all
WOLFMUX_INBOX_WATCHED="%1"
stop
check "lead, watched: silent" '[ -z "$OUT" ] && [ ! -e "$HOOK_RUN/stopgate/$R1" ]'
WOLFMUX_INBOX_WATCHED=""
ask_task_pending() { [ "$1" = "$R1" ] && [ "$2" = "lead" ]; }
stop
check "lead: a task with the lead's open ask is skipped" '! has "$R1" && has "$B1"'
unset -f ask_task_pending
if [ -n "$STUB_MSG_SINCE" ]; then
  _saved_ms="$(declare -f store_task_msg_since)"
  unset -f store_task_msg_since
  /bin/rm -rf "$HOOK_RUN/stopgate"
  stop
  check "lead: without store_task_msg_since blocked tasks are not counted" 'has "$R1" && ! has "Blocked and not answered"'
  eval "$_saved_ms"
fi
# a store that cannot be read now: the real store function (sqlite3 failing), or the stub's 75
_saved_ms="$(declare -f store_task_msg_since)"
if [ -n "$STUB_MSG_SINCE" ]; then
  store_task_msg_since() { return 75; }
else
  store_task_msg_since() { SQLITE_BIN=/usr/bin/false _store_v3 task_msg_since "$@"; }
fi
/bin/rm -rf "$HOOK_RUN/stopgate"
stop
check "lead: a store error on the blocked check fails open (the blocked task is not named)" 'has "$R1" && ! has "Blocked and not answered"'
eval "$_saved_ms"

echo "lead gate: at most 5 tasks"
new_native_repo l2
TEAM_STATE="$STATE_DIR"
set_policy all
as_role backend
for i in 1 2 3 4 5 6 7; do
  t="$(mk_task backend "R$i")"
  claim "$t" backend
  db "UPDATE task SET status='review' WHERE id=${t#t};"
done
as_role lead
stop
named="$(printf '%s' "$OUT" | /usr/bin/grep -o 't[0-9][0-9]*' | /usr/bin/sort -u | /usr/bin/wc -l | /usr/bin/tr -d ' ')"
check "lead: names at most 5 tasks" '[ "$named" = 5 ]'
check "lead: only named tasks have counters" '[ "$(/bin/ls "$HOOK_RUN/stopgate" | /usr/bin/wc -l | /usr/bin/tr -d " ")" = 5 ]'

echo "lead gate: empty status_since"
new_native_repo l3
TEAM_STATE="$STATE_DIR"
set_policy all
as_role backend
E1="$(mk_task backend "No since")"
claim "$E1" backend
db "UPDATE task SET status='review' WHERE id=${E1#t};"
db "UPDATE task SET status_since='' WHERE id=${E1#t};"
as_role lead
stop; stop; stop
check "empty since: third reminder still speaks" '[ -n "$SPOKE" ] && has "In review: $E1."'
stop
check "empty since: the cap of 3 applies" '[ -z "$OUT" ]'

echo "metrics lines"
new_native_repo m1
OUT="$(stopgate_metrics_lines 2026-01-01T00:00:00Z)"
check "no stop_block event: prints nothing" '[ -z "$OUT" ]'
if [ -n "$STUB_STORE" ]; then
  {
    printf '{"at":"2026-12-01T00:00:00Z","actor":"a","ref":"t1","detail":{"count":1}}\n'
    printf '{"at":"2026-12-01T00:00:01Z","actor":"a","ref":"t1","detail":{"count":2}}\n'
    printf '{"at":"2026-12-01T00:00:02Z","actor":"a","ref":"t1","detail":{"count":3}}\n'
    printf '{"at":"2026-12-02T00:00:00Z","actor":"b","ref":"t2","detail":{"count":1}}\n'
    printf '{"at":"2025-01-01T00:00:00Z","actor":"b","ref":"t3","detail":{"count":3}}\n'
  } >"$WORK/stub-events"
else
  new_native_repo m2
  TEAM_STATE="$STATE_DIR"
  set_policy workers
  as_role backend
  t="$(mk_task backend "M1")"; claim "$t" backend; stop; stop; stop
  # the gate names the oldest in_progress task: M1 must leave in_progress, or M2 and M3 never count
  store_task_status "$t" blocked >/dev/null
  t="$(mk_task backend "M2")"; claim "$t" backend; stop
  store_task_status "$t" blocked >/dev/null
  t="$(mk_task backend "M3")"; claim "$t" backend; stop; stop; stop
  db "UPDATE event SET at='2025-01-01T00:00:00Z' WHERE kind='stop_block' AND ref='$t';"
fi
OUT="$(stopgate_metrics_lines 2026-01-01T00:00:00Z)"
check "metrics: blocks per task" 'has "stop gate blocks per task: 2.0 (4 blocks, 2 tasks)"'
check "metrics: a third reminder alone is not a reached cap" 'has "stop gate caps reached: 0"'
event_log stop-cap backend "t1: 3 reminders, turn ended (worker)"
printf '{"ts":"2025-01-01T00:00:00Z","type":"stop-cap","role":"backend","by":"backend","detail":"t9"}\n' >>"$STATE_DIR/events.jsonl"
OUT="$(stopgate_metrics_lines 2026-01-01T00:00:00Z)"
check "metrics: caps reached counts the stop-cap events since then" 'has "stop gate caps reached: 1"'
new_native_repo m3
event_log stop-cap lead "t2: 3 reminders, turn ended (lead)"
OUT="$(stopgate_metrics_lines 2026-01-01T00:00:00Z)"
check "metrics: a lead cap with no stop_block event is still reported" 'has "stop gate caps reached: 1" && ! has "blocks per task"'

printf '\nstopgate: %s passed, %s failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]

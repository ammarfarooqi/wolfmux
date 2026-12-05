#!/bin/bash
# tests/clock-task.sh — which task waits become clock candidates, who is reminded, and when the
# quiet reminder is skipped. Standalone: the store, the clock settings and tmux are stubs.
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/wm-ct.XXXXXX")"
trap '/bin/rm -rf "$WORK"' EXIT
export WOLFMUX_HOME="$REPO/config/wolfmux"
export WOLFMUX_DATA="$WORK/data"
export WOLFMUX_PROVIDERS=""
export WOLFMUX_CLAUDE_PROJECTS="$WORK/claude"
export WOLFMUX_CODEX_SESSIONS="$WORK/codex"
export WOLFMUX_MODEL_NOW_QUIET=0
unset WOLFMUX_ROOT TEAM_ROLE BEADS_ACTOR WOLFMUX_TEAM WOLFMUX_TEAM_ARG WOLFMUX_STORE TMUX TMUX_PANE WOLFMUX_NOTIFY WOLFMUX_HUMAN

for module in provider-env common registry tmuxctl worktree beads policy approvals agents models hooks inbox; do
  # shellcheck source=/dev/null
  . "$WOLFMUX_HOME/lib/$module.sh"
done
# shellcheck source=/dev/null
. "$WOLFMUX_HOME/lib/clock-task.sh" 2>/dev/null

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

# --- stubs ------------------------------------------------------------------------------
TASKS='[]'
CLAIMED="" # ids with an earlier in_progress event
HUMAN_PANES=""
STOPPED_ROLES=""
store_tasks_json() { printf '%s\n' "$TASKS"; }
store_events_json() {
  case " $CLAIMED " in
    *" $2 "*) printf '[{"rowid":1,"detail":{"from":"open","to":"in_progress"}},{"rowid":2,"detail":{"from":"in_progress","to":"open"}}]\n' ;;
    *) printf '[{"rowid":1,"detail":{"from":"","to":"open"}}]\n' ;;
  esac
}
clock_minutes() {
  if [ "$1" = review ]; then
    if [ -n "${2:-}" ]; then printf '%s %s\n' $(($2 / 2)) "$2"; else printf '30 60\n'; fi
  else
    printf '20 40\n'
  fi
}
agent_state() { case " $STOPPED_ROLES " in *" $1 "*) printf 'stopped\n' ;; *) printf 'running\n' ;; esac; }
tm_pane_for_role() { printf '%%%s\n' "$2"; }
inbox_human_pane() { case " $HUMAN_PANES " in *" $1 "*) return 0 ;; esac; return 1; }

# --- fixtures ---------------------------------------------------------------------------
PROJECT_STATE="$WORK/state"
SESSION=test
SINCE=2026-01-01T00:00:00Z

use_team() {
  TEAM="$1"
  if [ "$1" = default ]; then STATE_DIR="$PROJECT_STATE"; else STATE_DIR="$PROJECT_STATE/teams/$1"; fi
  /bin/mkdir -p "$STATE_DIR/agents" "$STATE_DIR/run"
}

task() { # <id> <status> <creator> <assignee> [<extra-json>]
  local extra="${5:-}"
  [ -n "$extra" ] || extra="{}"
  "$JQ_BIN" -cn --arg id "$1" --arg s "$2" --arg c "$3" --arg a "$4" --arg since "$SINCE" --argjson x "$extra" \
    '{id:$id,status:$s,created_by:$c,assignee:$a,status_since:$since,review_within:null,blocked_by:[]} + $x'
}
tasks() { TASKS="$(printf '%s\n' "$@" | "$JQ_BIN" -cs .)"; }
cand() { clock_task_candidates_json; }
# field <ref> <jq expression over the one candidate of that ref>
field() { printf '%s' "$OUT" | "$JQ_BIN" -r --arg r "$1" ".[] | select(.ref==\$r) | $2"; }
row() { field "$1" '[.kind,.owner,.up,.started_at,(.remind|tostring),(.escalate|tostring)]|join(",")'; }
count() { printf '%s' "$OUT" | "$JQ_BIN" length; }

worker() { # <role> <family> [<state>]
  local wd="$WORK/wt/$1"
  /bin/mkdir -p "$wd" "$STATE_DIR/run/$1"
  "$JQ_BIN" -n --arg r "$1" --arg f "$2" --arg w "$wd" '{role:$r,kind:"worker",family:$f,workdir:$w,session_id:("s-"+$r)}' \
    >"$STATE_DIR/agents/$1.json"
  if [ -n "${3:-}" ]; then printf '%s\n' "$3" >"$STATE_DIR/run/$1/state"; fi
}
stop_at() { # <role> <touch stamp YYYYMMDDhhmm.ss, UTC>
  TZ=UTC touch -t "$2" "$STATE_DIR/run/$1/state"
}
transcript() { # <role> <stop_reason>
  /bin/mkdir -p "$WORK/claude/p"
  printf '{"type":"user","message":{"content":"go"}}\n{"type":"assistant","message":{"stop_reason":"%s"}}\n' "$2" \
    >"$WORK/claude/p/s-$1.jsonl"
}
rollout() { # <name> <cwd> <line>...
  local f="$WORK/codex/rollout-$1.jsonl" cwd="$2"
  shift 2
  /bin/mkdir -p "$WORK/codex"
  /bin/rm -f "$WORK"/codex/rollout-*.jsonl
  printf '{"type":"session_meta","payload":{"cwd":"%s"}}\n' "$cwd" >"$f"
  printf '%s\n' "$@" >>"$f"
}
ev() { printf '{"timestamp":"%s","type":"event_msg","payload":{"type":"%s"}}' "$1" "$2"; }

use_team default

echo "== review"
tasks "$(task t1 review lead backend)" "$(task t2 review lead backend '{"review_within":12}')" \
  "$(task t3 review human backend)" "$(task t4 review human lead)" "$(task t5 review other.lead lead)" \
  "$(task t6 review frontend backend)" "$(task t7 review lead review.backend)"
OUT="$(cand)"
check "creating lead reviews, anchor status_since, 30/60, human above" '[ "$(row t1)" = "review,lead,human,$SINCE,30,60" ]'
check "review_within 12 gives 6/12" '[ "$(row t2)" = "review,lead,human,$SINCE,6,12" ]'
check "human-created worker task falls back to the worker's lead" '[ "$(field t3 .owner)" = lead ]'
check "lead assigned by the human: human reviews, no stage 2" '[ "$(row t4)" = "review,human,,$SINCE,30,null" ]'
check "another team's lead reviews" '[ "$(field t5 .owner)" = other.lead ]'
check "a worker creator cannot review" '[ "$(field t6 .owner)" = lead ]'
check "another team's task is not a candidate" '[ -z "$(row t7)" ]'
use_team review
OUT="$(cand)"
check "scoped by the assignee's team" '[ "$(count)" = 1 ] && [ "$(field t7 .owner)" = lead ]'
use_team default

echo "== blocked"
tasks "$(task t1 blocked lead backend)" "$(task t2 blocked other.lead lead)" "$(task t3 blocked human lead)"
OUT="$(cand)"
check "blocked worker: own lead, 20/40" '[ "$(row t1)" = "blocked,lead,human,$SINCE,20,40" ]'
check "blocked lead: the assigning lead" '[ "$(field t2 .owner)" = other.lead ]'
check "owner already the human: stage 2 suppressed" '[ "$(row t3)" = "blocked,human,,$SINCE,20,null" ]'
WOLFMUX_HUMAN=boss
tasks "$(task t3 blocked boss lead)"
OUT="$(cand)"
check "the reserved human identity is honoured" '[ "$(row t3)" = "blocked,boss,,$SINCE,20,null" ]'
unset WOLFMUX_HUMAN
use_team review
tasks "$(task t1 blocked lead review.backend)"
OUT="$(cand)"
check "named-team worker: its own team's lead" '[ "$(field t1 .owner)" = review.lead ]'

echo "== handoff"
tasks "$(task t1 open lead review.lead)" "$(task t2 open review.lead review.lead)" \
  "$(task t3 open proj:cto.lead review.lead)" "$(task t4 open lead review.lead '{"blocked_by":["t9"]}')" \
  "$(task t5 open lead review.lead)" "$(task t6 open "" review.lead)" "$(task t7 open lead review.backend)" \
  "$(task t8 open other.worker review.lead)"
CLAIMED=t5
OUT="$(cand)"
check "cross-team handoff: remind recipient, escalate to sender" '[ "$(row t1)" = "handoff,review.lead,lead,$SINCE,20,40" ]'
check "same-team open task: none" '[ -z "$(row t2)" ]'
check "qualified CTO sender" '[ "$(field t3 .up)" = proj:cto.lead ]'
check "unclosed blocker: none" '[ -z "$(row t4)" ]'
check "previously claimed task: none" '[ -z "$(row t5)" ]'
check "human assignment to a named team lead" '[ "$(field t6 .up)" = human ] && [ "$(field t6 .escalate)" = 40 ]'
check "open worker task and worker sender: none" '[ "$(count)" = 3 ]'
CLAIMED=""
use_team default
tasks "$(task t1 open human lead)" "$(task t2 open review.lead lead)"
OUT="$(cand)"
check "default team: human assignment starts none, other lead does" '[ "$(count)" = 1 ] && [ "$(field t2 .up)" = review.lead ]'

echo "== quiet (claude)"
tasks "$(task t1 in_progress lead backend)" "$(task t2 in_progress lead backend)"
worker backend claude
OUT="$(cand)"
check "missing state: none" '[ "$(count)" = 0 ]'
worker backend claude busy
transcript backend end_turn
OUT="$(cand)"
check "busy: none" '[ "$(count)" = 0 ]'
worker backend claude idle
stop_at backend 202512310000.00
OUT="$(cand)"
check "turn end before the task episode: none" '[ "$(count)" = 0 ]'
stop_at backend 202601010100.00
OUT="$(cand)"
check "idle: two tasks, kept distinct" '[ "$(count)" = 2 ]'
check "worker reminded, lead above, anchor is the Stop time" '[ "$(row t1)" = "quiet,backend,lead,2026-01-01T01:00:00Z,20,40" ] && [ "$(field t2 .ref)" = t2 ]'
stop_at backend 202601010200.00
OUT="$(cand)"
check "a new idle episode replaces its predecessor" '[ "$(field t1 .started_at)" = 2026-01-01T02:00:00Z ] && [ "$(count)" = 2 ]'
transcript backend tool_use
OUT="$(cand)"
check "no completed turn: none" '[ "$(count)" = 0 ]'
/bin/rm -f "$WORK/claude/p/s-backend.jsonl"
OUT="$(cand)"
check "no transcript (fresh SessionStart): none" '[ "$(count)" = 0 ]'
transcript backend end_turn
STOPPED_ROLES=backend
OUT="$(cand)"
check "worker not running: none" '[ "$(count)" = 0 ]'
STOPPED_ROLES=""
tasks "$(task t1 in_progress human lead)"
OUT="$(cand)"
check "a lead gets no quiet clock" '[ "$(count)" = 0 ]'
tasks "$(task t1 in_progress lead backend)"

echo "== reminder allowed"
check "idle claude worker, unused pane: allowed" 'clock_task_remind_allowed quiet t1 backend'
HUMAN_PANES=backend
check "pane in use: stage 1 skipped" '! clock_task_remind_allowed quiet t1 backend'
OUT="$(cand)"
check "pane in use: stage 2 still there" '[ "$(field t1 .escalate)" = 40 ]'
check "other kinds are always allowed" 'clock_task_remind_allowed blocked t1 backend'
HUMAN_PANES=""
printf 'busy\n' >"$STATE_DIR/run/backend/state"
check "a new turn since the scan: not allowed" '! clock_task_remind_allowed quiet t1 backend'

echo "== quiet (codex)"
worker cx codex
tasks "$(task t1 in_progress lead cx)"
WD="$WORK/wt/cx"
rollout a "$WD" "$(ev 2026-01-01T01:00:00.100Z task_started)" "$(ev 2026-01-01T01:05:00.200Z task_complete)"
OUT="$(cand)"
check "completion: episode from the event time" '[ "$(row t1)" = "quiet,cx,lead,2026-01-01T01:05:00Z,20,40" ]'
check "codex: stage 1 skipped" '! clock_task_remind_allowed quiet t1 cx'
rollout a "$WD" "$(ev 2026-01-01T01:00:00Z turn_started)" "$(ev 2026-01-01T01:05:00Z turn_complete)"
OUT="$(cand)"
check "turn_complete is recognised too" '[ "$(count)" = 1 ]'
rollout a "$WD" "$(ev 2026-01-01T01:05:00Z task_complete)" "$(ev 2026-01-01T01:06:00Z task_started)"
OUT="$(cand)"
check "completion then a newer start: none" '[ "$(count)" = 0 ]'
rollout a "$WORK" "$(ev 2026-01-01T01:05:00Z task_complete)"
OUT="$(cand)"
check "rollout of another worktree: none" '[ "$(count)" = 0 ]'
rollout a "$WD" "$(ev 2026-01-01T01:05:00Z task_complete)" '{"timestamp":"2026-01-01T01:06:00Z","type":"event_msg","payl'
OUT="$(cand)"
check "truncated JSON after the completion: none" '[ "$(count)" = 0 ]'
rollout a "$WD" "$(ev 2025-12-31T01:00:00Z task_complete)"
OUT="$(cand)"
check "completion before the task episode: none" '[ "$(count)" = 0 ]'

echo "== failures"
store_tasks_json() { return 1; }
OUT="$(cand)"
rc=$?
check "an unreadable store is passed on, nothing printed" '[ "$rc" = 1 ] && [ -z "$OUT" ]'

printf '\n%s passed, %s failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]

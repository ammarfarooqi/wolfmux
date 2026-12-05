#!/bin/bash
# stopgate.sh — release 4, the stop gate. A Claude agent does not end its turn while it owes
# work and is not waiting: at a Stop, the gate continues the turn with a reminder, at most
# STOPGATE_CAP times per task; then the turn ends and somebody is told (the cap report).
#
# Policy stop-gate (team key): off (default) | workers | all. Read at every Stop, so a change
# needs no restart. WOLFMUX_STOP_GATE=off (config file) switches it off whatever the policy.
#
#   workers  a worker with a task in_progress under its name (and no open ask on it)
#   all      also the lead: tasks it created that are in review, or blocked and not answered
#
# The answer is hook_context (hookSpecificOutput.additionalContext), never decision:block, so
# Claude Code does not label it "Stop hook error" (v1.22.1, ADR-0032). The gate says nothing
# in a pane a human is watching (_inbox_stop_watched), and nothing when in doubt: any error,
# an unreadable store, a missing function or the Beads backend means "let the turn end".
#
# The contract for stopgate_hook is the header of lib/hooks.sh. The worker's counter is the
# store's (task.stop_blocks, store_task_stop_block; reset by the store on a status change).
# The lead's counter is a file per task: $HOOK_RUN/stopgate/<t-id>, "<status_since> <n>".
# The cap report writes $HOOK_RUN/stopgate/<t-id>.capped, holding the status_since it was for.
#
# Uses, behind declare -F where another release owns them: ask_task_pending (release 3),
# contract_checks_summary (release 2), store_task_msg_since (schema 3, 7.6a).

STOPGATE_CAP=3
STOPGATE_LEAD_MAX=5 # tasks named in one lead answer

# Detached so a hook never waits on a store write and mail_announce; a test runs it inline.
_stopgate_detach() { (("$@") </dev/null >/dev/null 2>&1 &); }

# stopgate_hook <Event>: module contract of lib/hooks.sh. Stop only.
stopgate_hook() {
  STOPGATE_SPOKE=""
  [ "$1" = "Stop" ] || return 0
  [ "${WOLFMUX_STOP_GATE:-}" != "off" ] || return 0
  [ -n "${HOOK_RUN:-}" ] || return 0
  # The team's state directory is the one its run directory is in (a named team's is
  # .../teams/<name>). Local: no tmux call for a team with the gate off, and the global
  # STATE_DIR of the caller is left as it was.
  local mode meta="" STATE_DIR="${HOOK_RUN%/run/*}"
  # Gate off: return before any process is started. Builtins only down to here. A configured
  # default that turns the gate on (WOLFMUX_STOP_GATE) goes on to policy_get.
  case "${WOLFMUX_STOP_GATE:-}" in
    workers | all) ;;
    *)
      [ -r "$STATE_DIR/meta.json" ] || return 0
      IFS= read -r -d '' meta <"$STATE_DIR/meta.json" || true
      case "$meta" in
        *'"policy_stop_gate": "off"'* | *'"policy_stop_gate": ""'*) return 0 ;;
        *'"policy_stop_gate"'*) ;;
        *) return 0 ;;
      esac
      ;;
  esac
  # a subagent's Stop is not the agent's; jq only when the input names one at all
  case "${HOOK_INPUT:-}" in *'"agent_id"'*) [ -z "$(hook_input .agent_id)" ] || return 0 ;; esac
  mode="$(policy_get stop-gate 2>/dev/null || true)"
  case "$mode" in workers | all) ;; *) return 0 ;; esac
  [ "$(store_kind 2>/dev/null)" = "native" ] || return 0
  [ ! -e "$HOOK_RUN/memory/rotate-due" ] || return 0
  # `teamctl rotate <worker>` by the lead waits for this turn to end; it sets no rotate-due.
  [ ! -d "$HOOK_RUN/rotate.lock" ] || return 0
  ! _stopgate_waiting || return 0
  if [ "${HOOK_ROLE:-}" = "${WOLFMUX_LEAD_ROLE:-lead}" ]; then
    [ "$mode" = "all" ] || return 0
    _stopgate_lead || true
  else
    _stopgate_worker || true
  fi
  return 0
}

# _stopgate_waiting — 0 when something still running will wake the agent: a background task
# or a scheduled wake-up. Then it is waiting, not stopping.
_stopgate_waiting() {
  local n
  n="$(hook_input '[.background_tasks[]? | select(.status == "running")] + [.session_crons[]?] | length')"
  case "$n" in "" | 0) return 1 ;; esac
  return 0
}

# _stopgate_unwatched — 0 when the gate may speak in this pane
_stopgate_unwatched() {
  declare -F _inbox_hook_ready >/dev/null 2>&1 || return 1
  declare -F _inbox_stop_watched >/dev/null 2>&1 || return 1
  _inbox_hook_ready || return 1
  ! _inbox_stop_watched
}

# _stopgate_asked <t-id> <identity> — 0 when that identity has an open ask on the task
_stopgate_asked() {
  declare -F ask_task_pending >/dev/null 2>&1 || return 1
  ask_task_pending "$1" "$2" 2>/dev/null
}

# _stopgate_lead_of <identity> — the identity of that identity's team lead
_stopgate_lead_of() {
  local team="${WOLFMUX_TEAM:-}"
  if [ -z "$team" ]; then
    case "$1" in *.*) team="${1%%.*}" ;; *) team="$WOLFMUX_DEFAULT_TEAM" ;; esac
  fi
  team_identity "$team" "${WOLFMUX_LEAD_ROLE:-lead}"
}

# --- worker -------------------------------------------------------------------------------------

_stopgate_worker() {
  local me="${BEADS_ACTOR:-$HOOK_ROLE}" items rows id n since title text checks
  declare -F store_task_stop_block >/dev/null 2>&1 || return 0
  items="$(store_tasks_json "$me" in_progress 2>/dev/null)" || return 0
  rows="$(printf '%s' "$items" | "$JQ_BIN" -r 'if type == "array" then .[] | select(.status == "in_progress")
    | [.id, (.stop_blocks // 0 | tostring), (.status_since // ""), (.title // "" | gsub("[\t\n\r]"; " "))] | join([31] | implode) else empty end' 2>/dev/null)" || return 0
  id=""
  # \037, not a tab: read merges two tabs, and an empty field would shift the ones after it
  while IFS=$'\037' read -r id n since title; do
    [ -n "$id" ] || continue
    valid_bead_id "$id" || { id=""; continue; }
    _stopgate_asked "$id" "$me" && { id=""; continue; }
    break
  done <<EOF
$rows
EOF
  [ -n "$id" ] || return 0
  case "$n" in '' | *[!0-9]*) return 0 ;; esac
  if [ "$n" -ge "$STOPGATE_CAP" ]; then
    _stopgate_cap worker "$id" "$since" "$me"
    return 0
  fi
  _stopgate_unwatched || return 0
  # counted before the answer: a count that cannot be written means no answer
  n="$(store_task_stop_block "$id" "$me" 2>/dev/null)" || return 0
  case "$n" in '' | *[!0-9]*) return 0 ;; esac
  [ "$n" -ge 1 ] && [ "$n" -le "$STOPGATE_CAP" ] || return 0 # above: two Stops raced
  title="$(_hook_title "$title")"
  text="[wolfmux] Stop gate ($n of $STOPGATE_CAP): $id \"$title\" is still in progress under your name. Keep going until it is finished, then: teamctl done \"<summary>\" --tests \"<command: result>\". If a named thing is missing: teamctl blocked \"<why>\". Doubt alone is not a reason to stop: choose, note the choice (teamctl note $id \"<choice>\"), go on."
  if declare -F contract_checks_summary >/dev/null 2>&1; then
    checks="$(contract_checks_summary "$id" 2>/dev/null | _hook_cap 2000)" || checks=""
    [ -z "$checks" ] || text="$text
Checks not passed yet:
$checks"
  fi
  [ "$n" -lt "$STOPGATE_CAP" ] || text="$text
This is the last reminder. After it your turn ends and the lead is told."
  hook_context "$text"
  STOPGATE_SPOKE=1
}

# --- lead ---------------------------------------------------------------------------------------

_stopgate_lead() {
  local me items rows id status since title n dir="$HOOK_RUN/stopgate" rc
  local named="" review="" blocked="" count=0 text
  me="${BEADS_ACTOR:-$(team_identity "${WOLFMUX_TEAM:-$WOLFMUX_DEFAULT_TEAM}" "${WOLFMUX_LEAD_ROLE:-lead}")}"
  items="$(store_tasks_json "" review,blocked 2>/dev/null)" || return 0
  rows="$(printf '%s' "$items" | "$JQ_BIN" -r --arg me "$me" 'if type == "array" then .[]
    | select((.created_by // "") == $me and (.status == "review" or .status == "blocked"))
    | [.id, .status, (.status_since // "")] | join([31] | implode) else empty end' 2>/dev/null)" || return 0
  [ -n "$rows" ] || return 0
  while IFS=$'\037' read -r id status since; do
    [ -n "$id" ] || continue
    valid_bead_id "$id" || continue
    _stopgate_asked "$id" "$me" && continue
    if [ "$status" = "blocked" ]; then
      declare -F store_task_msg_since >/dev/null 2>&1 || continue
      [ -n "$since" ] || continue
      rc=0
      store_task_msg_since "$id" "$me" "$since" >/dev/null 2>&1 || rc=$?
      # 1 is the only "not answered". 0: answered; 75: the store could not be read now (fail
      # open: never block on a store error); 2 or anything else: in doubt, do not block either.
      case "$rc" in 1) ;; *) continue ;; esac
    fi
    n="$(_stopgate_lead_count "$dir/$id" "$since")"
    if [ "$n" -ge "$STOPGATE_CAP" ]; then
      _stopgate_cap lead "$id" "$since" "$me"
      continue
    fi
    [ "$count" -lt "$STOPGATE_LEAD_MAX" ] || continue
    count=$((count + 1))
    named="$named$id"$'\037'"$status"$'\037'"$since"$'\037'"$n
"
  done <<EOF
$rows
EOF
  [ -n "$named" ] || return 0
  _stopgate_unwatched || return 0
  /bin/mkdir -p "$dir" 2>/dev/null || return 0
  while IFS=$'\037' read -r id status since n; do
    [ -n "$id" ] || continue
    # written before speaking; a task whose count cannot be written is not named
    printf '%s %s\n' "${since:--}" "$((n + 1))" >"$dir/$id.tmp" 2>/dev/null && /bin/mv -f "$dir/$id.tmp" "$dir/$id" 2>/dev/null || continue
    if [ "$status" = "review" ]; then review="${review:+$review, }$id"; else blocked="${blocked:+$blocked, }$id"; fi
  done <<EOF
$named
EOF
  [ -n "$review$blocked" ] || return 0
  text="[wolfmux] Stop gate: work is waiting on you."
  [ -z "$review" ] || text="$text In review: $review."
  [ -z "$blocked" ] || text="$text Blocked and not answered: $blocked."
  [ -z "$review" ] || text="$text For review: teamctl verify <id>, merge, teamctl accept <id> (or teamctl reopen <id> \"<why>\")."
  [ -z "$blocked" ] || text="$text For blocked: teamctl send <role> \"<answer>\" --re <id>."
  hook_context "$text"
  STOPGATE_SPOKE=1
}

# _stopgate_lead_count <file> <status_since> — the lead's count for this status, 0 when the
# file is missing, unreadable, or for another status_since
_stopgate_lead_count() {
  local at="" n=""
  [ -f "$1" ] && read -r at n <"$1" 2>/dev/null
  case "$n" in '' | *[!0-9]*) n=0 ;; esac
  [ "$at" = "${2:--}" ] || n=0 # "-" stands for an empty status_since
  printf '%s\n' "$n"
}

# --- cap report ---------------------------------------------------------------------------------

# _stopgate_cap <worker|lead> <t-id> <status_since> <identity> — once per task and status:
# an event log line; for a worker with clocks off also one message to its lead (with clocks
# on, the quiet clock of release 3 reports). Does not depend on the pane being watched.
_stopgate_cap() {
  local kind="$1" id="$2" since="$3" me="$4" dir="$HOOK_RUN/stopgate" f old="" lead
  valid_bead_id "$id" || return 0
  f="$dir/$id.capped"
  [ ! -f "$f" ] || read -r old <"$f" 2>/dev/null || old=""
  [ "$old" != "$since" ] || [ ! -f "$f" ] || return 0
  /bin/mkdir -p "$dir" 2>/dev/null || return 0
  printf '%s\n' "$since" >"$f" 2>/dev/null || return 0
  event_log stop-cap "$HOOK_ROLE" "$id: $STOPGATE_CAP reminders, turn ended ($kind)" 2>/dev/null || true
  [ "$kind" = "worker" ] || return 0
  [ "$(policy_get clocks 2>/dev/null || true)" != "on" ] || return 0
  declare -F memory_store_lead_message >/dev/null 2>&1 || return 0
  lead="$(_stopgate_lead_of "$me")"
  _stopgate_detach memory_store_lead_message "$lead" "$me" "$id: stopped without done or blocked" \
    "$HOOK_ROLE ended its turn with $id still in_progress after $STOPGATE_CAP reminders from the stop gate. Look: teamctl show $id. Then: teamctl send $HOOK_ROLE \"<what to do>\" --re $id"
  return 0
}

# --- policy -------------------------------------------------------------------------------------

# stopgate_policy_check <value>: for cmd_policy. Dies on a Beads project, naming the migration
# command. off is always accepted.
stopgate_policy_check() {
  [ "${1:-}" != "off" ] || return 0
  [ "$(store_kind)" = "native" ] ||
    die "stop-gate needs the native store; this project uses Beads (teamctl store native --migrate)"
  return 0
}

# --- metrics ------------------------------------------------------------------------------------

# stopgate_metrics_lines <since-iso> — report lines from the stop_block events and the stop-cap
# log lines at or after <since>; nothing at all when there is none, so an existing team's report
# does not change.
stopgate_metrics_lines() {
  local since="${1:-}" page last=0 all="[]" n
  declare -F store_events_json >/dev/null 2>&1 || return 0
  while :; do
    page="$(store_events_json stop_block "" "$last" 2>/dev/null)" || return 0
    n="$(printf '%s' "$page" | "$JQ_BIN" -r 'if type == "array" then length else 0 end' 2>/dev/null)" || return 0
    [ "${n:-0}" -gt 0 ] || break
    all="$(printf '%s\n%s' "$all" "$page" | "$JQ_BIN" -cs 'add')" || return 0
    [ "$n" -ge 5000 ] || break
    last="$(printf '%s' "$page" | "$JQ_BIN" -r '.[-1].rowid // empty')"
    case "$last" in '' | *[!0-9]*) break ;; esac
  done
  # a reached cap is the stop-cap event of _stopgate_cap (event log), not the third reminder
  local caps=0 log="${STATE_DIR:-}/events.jsonl"
  if [ -f "$log" ]; then
    caps="$("$JQ_BIN" -Rn --arg since "$since" \
      '[inputs | fromjson? | select(.type == "stop-cap" and (.ts // "") >= $since)] | length' "$log" 2>/dev/null)" || caps=0
  fi
  printf '%s' "$all" | "$JQ_BIN" -r --arg since "$since" --argjson caps "${caps:-0}" '
    map(select((.at // "") >= $since)) as $e
    | if ($e | length) == 0 and $caps == 0 then empty else
        (if ($e | length) == 0 then empty else
           ($e | map(.ref) | unique | length) as $t
           | ($e | length) as $b
           | (($b * 10 / $t | round) / 10 | tostring | if test("\\.") then . else . + ".0" end) as $x
           | "  stop gate blocks per task: \($x) (\($b) blocks, \($t) tasks)"
         end),
        "  stop gate caps reached: \($caps)"
      end' 2>/dev/null || true
}

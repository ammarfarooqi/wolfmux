#!/bin/bash
# budget.sh — a task may carry a token budget (contract field budget_tokens). When a Claude
# worker's turn ends and its task has used more than that, the worker and its lead are told,
# once per task. A warning only: nothing is stopped.
#
# The contract for budget_hook is the header of lib/hooks.sh. It never calls hook_context.
# Needs contract_on (lib/contract.sh), the store, memory_store_lead_message (lib/recall.sh)
# and tokens_task_json (lib/tokens.sh, loaded here when nothing else did). On Beads
# contract_on is false, so nothing happens there.

# Adding up transcripts takes seconds on a long task, so it never runs inside the hook.
_budget_detach() { ( ( "$@" ) </dev/null >/dev/null 2>&1 & ); }

# _budget_maybe_on — a first look with no fork and no project load: with the feature off the
# hook must cost nothing. The team's meta.json is two levels above the run directory
# ($STATE_DIR/run/<role>); a key stored there beats the environment. contract_on decides later.
_budget_maybe_on() {
  local dir="${HOOK_RUN%/}" line value="${WOLFMUX_TASK_CONTRACT:-}" key='"policy_task_contract":'
  dir="${dir%/*}"
  dir="${dir%/*}"
  if [ -f "$dir/meta.json" ]; then
    while IFS= read -r line || [ -n "$line" ]; do
      case "$line" in
        *"$key"*)
          value="${line#*"$key"}"
          value="${value#*\"}"
          value="${value%%\"*}"
          break
          ;;
      esac
    done <"$dir/meta.json"
  fi
  case "$value" in warn | require) return 0 ;; esac
  return 1
}

# budget_hook <Event>
budget_hook() {
  [ "$1" = "Stop" ] || return 0
  [ "$HOOK_ROLE" != "${WOLFMUX_LEAD_ROLE:-lead}" ] || return 0
  declare -F contract_on >/dev/null 2>&1 || return 0
  _budget_maybe_on || return 0
  _budget_detach _budget_look
  return 0
}

# _budget_look — always in a subshell of its own (_budget_detach)
_budget_look() {
  set +e +u
  set +o pipefail
  local me="${BEADS_ACTOR:-$HOOK_ROLE}" rows id budget
  hook_load_project
  contract_on || return 0
  [ "$(reg_field "$HOOK_ROLE" family)" = "claude" ] || return 0
  rows="$(store_tasks_json "$me" in_progress |
    "$JQ_BIN" -r '.[] | select((.budget_tokens // 0) > 0) | "\(.id) \(.budget_tokens)"')" || return 0
  while read -r id budget; do
    [ -n "$id" ] || continue
    _budget_task "$me" "$id" "$budget"
  done <<EOF
$rows
EOF
  return 0
}

# _budget_task <identity> <t-id> <budget>
_budget_task() {
  local me="$1" id="$2" budget="$3" dir="$HOOK_RUN/budget" lock
  # said already: skip the sum. The store's event is what counts; this only saves the work.
  [ ! -e "$dir/told-$id" ] || return 0
  /bin/mkdir -p "$dir" 2>/dev/null || return 0
  lock="$dir/lock-$id"
  # a slow sum may still be running from the turn before; a killed run leaves its lock behind
  ! _budget_younger "$lock" 600 || return 0
  /bin/rmdir "$lock" 2>/dev/null
  /bin/mkdir "$lock" 2>/dev/null || return 0
  (
    trap '/bin/rmdir "$lock" 2>/dev/null' EXIT
    _budget_warn "$me" "$id" "$budget" "$dir"
  )
  return 0
}

# _budget_younger <path> <seconds> — 0 when <path> exists and was changed less than that ago
_budget_younger() {
  local at
  [ -e "$1" ] || return 1
  at="$(/usr/bin/stat -f %m "$1" 2>/dev/null || /usr/bin/stat -c %Y "$1" 2>/dev/null)"
  case "$at" in '' | *[!0-9]*) return 1 ;; esac
  [ $(($(date +%s) - at)) -lt "$2" ]
}

_budget_warn() {
  local me="$1" id="$2" budget="$3" dir="$4" seen used lead subject
  seen="$(store_events_json budget_over "$id" | "$JQ_BIN" -r length)" || return 0
  if [ "$seen" != 0 ]; then
    [ -z "$seen" ] || : >"$dir/told-$id"
    return 0
  fi
  # the sum reads whole transcripts: at most once per task every 2 minutes
  ! _budget_younger "$dir/counted-$id" 120 || return 0
  : >"$dir/counted-$id"
  [ "$(type -t tokens_task_json)" = function ] || . "$WOLFMUX_HOME/lib/tokens.sh" || return 0
  # {"unmeasured":...} gives nothing: no warning from a number nobody measured
  used="$(tokens_task_json "$id" | "$JQ_BIN" -r \
    'if has("unmeasured") then empty else .input + .output + .cache_read + .cache_write end')" || return 0
  case "$used" in '' | *[!0-9]*) return 0 ;; esac
  [ "$used" -gt "$budget" ] || return 0
  # recorded first: a warning that cannot be recorded would come back at every turn end
  store_event_add budget_over "$me" "$id" \
    "$("$JQ_BIN" -cn --argjson t "$used" --argjson b "$budget" '{tokens:$t,budget:$b}')" >/dev/null || return 0
  : >"$dir/told-$id"
  lead="$(team_identity "${TEAM:-$WOLFMUX_DEFAULT_TEAM}" "${WOLFMUX_LEAD_ROLE:-lead}")"
  subject="$id is over its token budget: $used of $budget"
  memory_store_lead_message "$me" wolfmux "$subject" \
    "$id has used about $used tokens; its budget is $budget (input, output and cache, estimated).
Finish the smallest useful result and report it, or say why it needs more: teamctl blocked \"<why>\".
Nothing is stopped. Said once per task."
  memory_store_lead_message "$lead" "$me" "$subject" \
    "$HOOK_ROLE: $id has used about $used tokens; its budget is $budget (input, output and cache, estimated).
Nothing is stopped. Said once per task: look at teamctl show $id and decide whether to let it go on."
  return 0
}

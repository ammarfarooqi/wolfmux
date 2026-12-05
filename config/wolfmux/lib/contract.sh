#!/bin/bash
# lib/contract.sh — the task contract (release 2, task A): what "done" means for a task.
# Options on `teamctl task`, `teamctl contract <id>`, and the printed form.
# Off unless policy task-contract is warn or require, and only on the native store.
# The store functions are those of docs/superpowers/plans/2026-12-05-schema-3-contract.md.

# contract_reset — clears the CONTRACT_* values collected by contract_parse_opt
contract_reset() {
  CONTRACT_SHIFT=0
  CONTRACT_GIVEN=0
  CONTRACT_DONE=()
  CONTRACT_CHECKS=()
  CONTRACT_EVIDENCE=""
  CONTRACT_AUTHORITY=""
  CONTRACT_REVIEW_WITHIN=""
  CONTRACT_ROUNDS=""
  CONTRACT_BUDGET=""
}
contract_reset

# contract_on — 0 when the store is native and task-contract is warn or require
contract_on() {
  [ "$(store_kind 2>/dev/null)" = native ] || return 1
  case "$(policy_get task-contract 2>/dev/null)" in warn | require) return 0 ;; esac
  return 1
}

# _contract_text <option> <value> <max bytes> — the store's limits, checked before a task
# exists: a value it would refuse must not leave a task behind with no contract.
_contract_text() {
  local LC_ALL=C
  [ -n "$2" ] || die_usage "$1 needs text"
  [ "${#2}" -le "$3" ] || die_usage "$1 is too long (at most $3 bytes)"
}

# _contract_number <option> <value> <min> <max> — prints the number in decimal
_contract_number() {
  local n
  case "$2" in "" | *[!0123456789]*) die_usage "$1 needs a number from $3 to $4" ;; esac
  [ "${#2}" -le 12 ] || die_usage "$1 needs a number from $3 to $4"
  n=$((10#$2))
  { [ "$n" -ge "$3" ] && [ "$n" -le "$4" ]; } || die_usage "$1 needs a number from $3 to $4"
  printf '%s\n' "$n"
}

# contract_parse_opt "$@" — takes one contract option from the front. Sets CONTRACT_SHIFT
# to the number of arguments used. Returns 1 when $1 is not a contract option. It only
# collects: it needs no project, so it can run inside another command's option loop.
contract_parse_opt() {
  CONTRACT_SHIFT=0
  case "${1:-}" in
    --done | --check | --evidence | --authority | --review-within | --rounds | --budget-tokens) ;;
    *) return 1 ;;
  esac
  [ "$#" -ge 2 ] || die_usage "$1 needs a value"
  case "$1" in
    --done)
      _contract_text "$1" "$2" 2000
      [ "${#CONTRACT_DONE[@]}" -lt 50 ] || die_usage "at most 50 --done"
      CONTRACT_DONE[${#CONTRACT_DONE[@]}]="$2"
      ;;
    --check)
      _contract_text "$1" "$2" 4000
      [ "${#CONTRACT_CHECKS[@]}" -lt 50 ] || die_usage "at most 50 --check"
      CONTRACT_CHECKS[${#CONTRACT_CHECKS[@]}]="$2"
      ;;
    --evidence)
      _contract_text "$1" "$2" 4000
      CONTRACT_EVIDENCE="$2"
      ;;
    --authority)
      case "$2" in act | propose | human) ;; *) die_usage "--authority is act, propose or human" ;; esac
      CONTRACT_AUTHORITY="$2"
      ;;
    --review-within) CONTRACT_REVIEW_WITHIN="$(_contract_number "$1" "$2" 1 10080)" || exit $? ;;
    --rounds) CONTRACT_ROUNDS="$(_contract_number "$1" "$2" 1 20)" || exit $? ;;
    --budget-tokens) CONTRACT_BUDGET="$(_contract_number "$1" "$2" 1000 100000000)" || exit $? ;;
  esac
  CONTRACT_GIVEN=1
  CONTRACT_SHIFT=2
  return 0
}

_contract_off_die() {
  die "contract options need a task contract turned on: teamctl policy task-contract warn (or require). It also needs the native store (teamctl store native)."
}

_contract_own_die() {
  die "a task contract cannot be written by its own assignee ($1). Its founder, the CTO or the human writes it, or assign the task to somebody else."
}

# contract_precheck [<assignee> [<writer>]] — before a task is created. Off: dies when an
# option was given, else says nothing. warn: one line for an incomplete contract. require:
# dies. It also refuses a writer who is the assignee. A writer not given is resolved here.
# With no argument at all the assignee is the caller's `me` (cmd_task's local, seen through
# bash's dynamic scope): without it a refused contract would leave a task behind.
contract_precheck() {
  local assignee="${1:-}" writer="${2:-}" missing=""
  [ "$#" -gt 0 ] || assignee="${me:-}"
  if ! contract_on; then
    [ "$CONTRACT_GIVEN" = 1 ] || return 0
    _contract_off_die
  fi
  if [ "$CONTRACT_GIVEN" = 1 ] && [ -n "$assignee" ]; then
    [ -n "$writer" ] || writer="$(_contract_actor)"
    [ "$assignee" != "$writer" ] || _contract_own_die "$assignee"
  fi
  [ "${#CONTRACT_DONE[@]}" -gt 0 ] || missing="--done"
  if [ "${#CONTRACT_CHECKS[@]}" -eq 0 ] && [ -z "$CONTRACT_EVIDENCE" ]; then
    missing="${missing:+$missing, and }--check or --evidence"
  fi
  [ -n "$missing" ] || return 0
  if [ "$(policy_get task-contract)" = require ]; then
    die "this team requires a task contract; missing: $missing"
  fi
  warn "this task has no full contract; missing: $missing"
}

# _contract_list <string>... — a JSON array of the arguments
_contract_list() {
  local json="[]" item
  for item in "$@"; do
    json="$(printf '%s' "$json" | "$JQ_BIN" -c --arg v "$item" '. + [$v]')" || return 1
  done
  printf '%s\n' "$json"
}

# _contract_collected — the JSON object for store_task_contract_set: only the keys given
_contract_collected() {
  local json="{}" list
  if [ "${#CONTRACT_DONE[@]}" -gt 0 ]; then
    list="$(_contract_list "${CONTRACT_DONE[@]}")" || return 1
    json="$(printf '%s' "$json" | "$JQ_BIN" -c --argjson v "$list" '.done_when = $v')" || return 1
  fi
  if [ "${#CONTRACT_CHECKS[@]}" -gt 0 ]; then
    list="$(_contract_list "${CONTRACT_CHECKS[@]}")" || return 1
    json="$(printf '%s' "$json" | "$JQ_BIN" -c --argjson v "$list" '.checks = $v')" || return 1
  fi
  printf '%s' "$json" | "$JQ_BIN" -c \
    --arg evidence "$CONTRACT_EVIDENCE" --arg authority "$CONTRACT_AUTHORITY" \
    --arg within "$CONTRACT_REVIEW_WITHIN" --arg rounds "$CONTRACT_ROUNDS" --arg budget "$CONTRACT_BUDGET" '
    if $evidence != "" then .evidence = $evidence else . end
    | if $authority != "" then .authority = $authority else . end
    | if $within != "" then .review_within = ($within | tonumber) else . end
    | if $rounds != "" then .rounds_max = ($rounds | tonumber) else . end
    | if $budget != "" then .budget_tokens = ($budget | tonumber) else . end'
}

# _contract_actor — who is writing. The pane-verified identity first: BEADS_ACTOR can be
# inherited from another agent. The human has no identity of their own in the environment.
_contract_actor() {
  caller_identity || printf '%s\n' "${BEADS_ACTOR:-${WOLFMUX_HUMAN:-human}}"
}

# contract_save <id> [<writer>] — writes the collected fields. Nothing collected, or the
# feature off, writes nothing. Returns the store's exit code, after one line saying why.
contract_save() {
  local id="$1" actor="${2:-}" json rc=0
  [ "$CONTRACT_GIVEN" = 1 ] || return 0
  contract_on || return 0
  [ -n "$actor" ] || actor="$(_contract_actor)"
  json="$(_contract_collected)" || return 1
  store_task_contract_set "$id" "$actor" "$json" || rc=$?
  case "$rc" in
    0) ;;
    2) info "the store refused the contract of $id: a value is not valid" ;;
    4) info "$actor is the assignee of $id and cannot write its own contract" ;;
    5) info "$id is in review or closed; send it back first: teamctl reopen $id \"<why>\"" ;;
    *) info "the contract of $id could not be written" ;;
  esac
  return "$rc"
}

contract_json() { store_task_contract_json "$1"; }

# contract_print <id> — the contract in plain text; nothing for a task that has none.
# Control characters (all but tab and newline) are removed: the text must not drive the terminal.
contract_print() {
  local json
  contract_on || return 0
  json="$(contract_json "$1" 2>/dev/null)" || return 0
  printf '%s' "$json" | "$JQ_BIN" -r --arg id "$1" '
    def clean: explode | map(select(. == 9 or . == 10 or (. >= 32 and . != 127))) | implode;
    def ind: gsub("\n"; "\n      ");
    walk(if type == "string" then clean else . end) |
    if (.contract_by // "") == "" then empty else
      "contract of \($id):",
      (if (.done_when | length) > 0 then "  done when:", (.done_when[] | "    - " + ind) else empty end),
      (if (.checks | length) > 0 then "  checks (exit 0 = pass):", (.checks[] | "    - " + ind) else empty end),
      (if (.evidence // "") != "" then "  evidence: " + (.evidence | ind) else empty end),
      "  authority: \(.authority)",
      (if .review_within != null then "  review within: \(.review_within) min" else empty end),
      "  rounds: \(.rounds) of \(.rounds_max)",
      (if .budget_tokens != null then "  token budget: \(.budget_tokens)" else empty end)
    end' 2>/dev/null || true
}

# teamctl contract <id> [options] — a manager changes a contract; with no option it prints it.
# A list option (--done, --check) replaces the whole list.
cmd_contract() {
  local usage='usage: teamctl contract <id> [--done <s>]... [--check <cmd>]... [--evidence <s>] [--authority act|propose|human] [--review-within <min>] [--rounds <n>] [--budget-tokens <n>]'
  local id="" item
  contract_reset
  while [ "$#" -gt 0 ]; do
    if contract_parse_opt "$@"; then
      shift "$CONTRACT_SHIFT"
      continue
    fi
    case "$1" in
      -*) die_usage "unknown option for contract: $1" ;;
      *)
        [ -z "$id" ] || die_usage "$usage"
        id="$1"
        ;;
    esac
    shift
  done
  [ -n "$id" ] && valid_bead_id "$id" || die_usage "$usage"
  require_tools
  load_project
  store_backend_ready
  require_manager contract
  contract_on || _contract_off_die
  item="$(store_item_json "$id" 2>/dev/null)" || item=""
  [ "$(printf '%s' "$item" | "$JQ_BIN" -r '.issue_type // empty' 2>/dev/null)" = task ] || die "no such task: $id"
  if [ "$CONTRACT_GIVEN" != 1 ]; then
    item="$(contract_print "$id")"
    say "${item:-$id has no contract}"
    return 0
  fi
  contract_save "$id" || die "the contract of $id was not changed"
  say "contract saved: $id"
}

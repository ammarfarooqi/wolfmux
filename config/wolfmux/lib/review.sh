#!/bin/bash
# lib/review.sh — release 2, task C: the done gate, the review status, verify, accept, reopen
# and the model ladder. Off unless policy review-gate is on, and only on the native store.
# The store functions are those of docs/superpowers/plans/2026-12-05-schema-3-contract.md;
# the check runner is lib/checks.sh (checks_run, checks_run_clean, checks_report).

# review_on — 0 when the store is native and review-gate is on
review_on() {
  [ "$(store_kind 2>/dev/null)" = native ] || return 1
  [ "$(policy_get review-gate 2>/dev/null)" = on ]
}

# _review_actor — the caller's identity; the human when there is no agent role
_review_actor() {
  caller_identity 2>/dev/null || printf '%s\n' "${BEADS_ACTOR:-${WOLFMUX_HUMAN:-human}}"
}

# _review_item <id> — the task's item JSON, or dies
_review_item() {
  local item
  item="$(store_item_json "$1" 2>/dev/null)" || item=""
  [ "$(printf '%s' "$item" | "$JQ_BIN" -r '.issue_type // empty' 2>/dev/null)" = task ] || die "no such task: $1"
  printf '%s\n' "$item"
}

# _review_checks <id> — the task's checks as a JSON array ([] when none or unreadable)
_review_checks() {
  local c
  c="$(store_task_contract_json "$1" 2>/dev/null | "$JQ_BIN" -c '.checks // []' 2>/dev/null)" || c=""
  printf '%s\n' "${c:-[]}"
}

# _review_failures <results-file> — the failing commands and their tails, as text
_review_failures() {
  "$JQ_BIN" -r '.[] | select(.exit != 0) | "check failed (exit \(.exit)): \(.cmd)\n\(.tail)"' "$1" 2>/dev/null || true
}

# review_applies <id> — 0 when the gate is on, or the task waits in review (a task left in
# review after the gate was turned off can still be sent back and accepted)
review_applies() {
  [ "$(store_kind 2>/dev/null)" = native ] || return 1
  review_on && return 0
  [ "$(store_item_json "$1" 2>/dev/null | "$JQ_BIN" -r '.status // empty' 2>/dev/null)" = review ]
}

# review_refuse_if_waiting <id> <verb> — dies when the task waits in review
review_refuse_if_waiting() {
  review_on || return 0
  [ "$(store_item_json "$1" 2>/dev/null | "$JQ_BIN" -r '.status // empty' 2>/dev/null)" = review ] || return 0
  die "$1 is waiting for review; teamctl $2 cannot change it. Send it back first: teamctl reopen $1 \"<why>\""
}

# review_done_gate <id> <actor> <workdir> <results-file> — runs the task's checks in the
# worker's directory and records them as a 'done' run on HEAD. 1 when a check failed: the
# failing command and its tail go to stderr and the task stays in progress. No checks: 0,
# nothing recorded.
review_done_gate() {
  review_on || return 0
  local id="$1" actor="$2" dir="$3" results="$4" checks sha rc=0 passed=1
  checks="$(_review_checks "$id")"
  [ "$(printf '%s' "$checks" | "$JQ_BIN" -r 'length' 2>/dev/null)" != 0 ] || return 0
  sha="$("$GIT_BIN" -C "$dir" rev-parse HEAD 2>/dev/null)" || { warn "cannot read HEAD in $dir"; return 1; }
  say "running the checks of $id ..." >&2
  checks_run "$dir" "$checks" "$results" || rc=$?
  [ "$rc" = 0 ] || passed=0
  if [ -s "$results" ]; then
    store_check_record "$id" "$actor" done "$sha" "$passed" "$(/bin/cat "$results")" >/dev/null ||
      warn "the check run of $id was not recorded"
  fi
  [ "$rc" = 0 ] && return 0
  _review_failures "$results" >&2
  return 1
}

# review_submit <id> <identity> <full-sha> — in_progress to review, by the assignee only
review_submit() {
  local id="$1" me="$2" sha="$3" rc=0
  store_task_review "$id" "$me" "$sha" || rc=$?
  case "$rc" in
    0) ;;
    4) warn "$id is not assigned to $me; a lead closes somebody else's task with teamctl close"; return 1 ;;
    5) warn "$id is not in progress"; return 1 ;;
    *) return 1 ;;
  esac
  mail_announce update "$(store_item_json "$id")" "$me"
}

# review_ladder_next <model> — the next model up for a Claude agent that failed verify twice;
# empty at opus or fable, and for a model that is not Claude's
review_ladder_next() {
  local m
  m="$(printf '%s' "$1" | /usr/bin/tr '[:upper:]' '[:lower:]')"
  case "$m" in
    *fable* | *opus*) ;;
    *sonnet*) printf 'opus\n' ;;
    *haiku*) printf 'sonnet\n' ;;
  esac
}

# _review_ladder <id> <assignee> — exactly when the task has failed verify twice: one message
# to the lead that advises a stronger model. Nothing changes the model by itself.
_review_ladder() {
  local id="$1" assignee="$2" fails role model next body lead mid
  fails="$(store_task_checks_json "$id" 2>/dev/null | "$JQ_BIN" -r '[.[] | select(.kind == "verify" and (.passed | not))] | length' 2>/dev/null)" || return 0
  [ "$fails" = 2 ] || return 0
  role="${assignee##*.}"
  model="$(reg_field "$role" model 2>/dev/null || true)"
  next="$(review_ladder_next "$model $(reg_field "$role" model_id 2>/dev/null || true)")"
  if [ -n "$next" ]; then
    body="$id failed verify twice on ${model:-its model}. Move $role one model up: teamctl model $role $next --now"
  else
    body="$id failed verify twice on ${model:-its model}. No stronger model is on the ladder: take it over or split it."
  fi
  lead="$(team_identity "$TEAM" "$WOLFMUX_LEAD_ROLE")"
  mid="$(store_msg_create wolfmux "$lead" "$id failed verify twice" "$body" "$id" 2>/dev/null)" || return 0
  mail_announce create "$(store_item_json "$mid")" wolfmux
}

# teamctl verify <id> — runs the task's checks on a clean copy of the reported commit and
# records the result. Anybody but the assignee. 0 pass, 1 fail, 2 could not run.
cmd_verify() {
  local usage='usage: teamctl verify <id>'
  local id="${1:-}" me item status assignee sha checks repo results rc=0 passed=1 vid
  [ "$#" -eq 1 ] && valid_bead_id "$id" || die_usage "$usage"
  require_tools
  load_project
  store_backend_ready
  [ "$(store_kind)" = native ] || die "teamctl verify needs the native store (teamctl store native)"
  item="$(_review_item "$id")" || exit $?
  status="$(printf '%s' "$item" | "$JQ_BIN" -r '.status')"
  review_applies "$id" || die "teamctl verify needs the review gate: teamctl policy review-gate on"
  me="$(_review_actor)"
  assignee="$(printf '%s' "$item" | "$JQ_BIN" -r '.assignee // ""')"
  [ "$me" != "$assignee" ] || die "$id is your own task; you cannot verify it. The lead (or the human) runs teamctl verify $id" 77
  [ "$status" = review ] || die "$id is $status, not waiting for review; verify runs on a reported task"
  sha="$(printf '%s' "$item" | "$JQ_BIN" -r '.reported_sha // ""')"
  [ -n "$sha" ] || die "$id has no reported commit" 2
  checks="$(_review_checks "$id")"
  if [ "$(printf '%s' "$checks" | "$JQ_BIN" -r 'length')" = 0 ]; then
    say "$id has no checks; nothing to run. Read the report (teamctl show $id --report), then: teamctl accept $id"
    return 0
  fi
  repo="$(reg_field "${assignee##*.}" repo 2>/dev/null || true)"
  [ -n "$repo" ] || repo="$ROOT"
  results="$(mktemp "${TMPDIR:-/tmp}/wm-verify.XXXXXX")" || die "cannot make a temporary file" 2
  say "verifying $id on ${sha:0:12} (a clean copy) ..."
  checks_run_clean "$repo" "$sha" "$checks" "$results" || rc=$?
  if [ "$rc" != 0 ] && [ "$rc" != 1 ]; then
    /bin/rm -f "$results"
    die "could not run the checks of $id on ${sha:0:12} in $(short_path "$repo"); nothing recorded" 2
  fi
  [ "$rc" = 0 ] || passed=0
  vid="$(store_check_record "$id" "$me" verify "$sha" "$passed" "$(/bin/cat "$results")")" || {
    /bin/rm -f "$results"
    die "the verify run of $id was not recorded" 2
  }
  checks_report "$results" 2>/dev/null || true
  /bin/rm -f "$results"
  if [ "$rc" = 0 ]; then
    say "verify passed: $id ($vid). Merge the work, then: teamctl accept $id"
    return 0
  fi
  say "verify failed: $id ($vid). Send it back: teamctl reopen $id \"<why>\""
  _review_ladder "$id" "$assignee" || true
  return 1
}

# _review_verify_ok <id> <sha> — 0 when the newest verify run on that sha passed (a pass
# followed by a failure on the same commit does not count)
_review_verify_ok() {
  store_task_checks_json "$1" 2>/dev/null |
    "$JQ_BIN" -e --arg s "$2" '[.[] | select(.kind == "verify" and .sha == $s)] | (.[0].passed // false)' >/dev/null 2>&1
}

# teamctl accept <id> [--override "<reason>"] — a manager closes a reviewed task
cmd_accept() {
  local usage='usage: teamctl accept <id> [--override "<reason>"]'
  local id="" override="" has_override=0 me item status assignee sha rc=0
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --override)
        [ "$#" -ge 2 ] || die_usage '--override needs a reason'
        override="$2" has_override=1
        shift
        ;;
      -*) die_usage "unknown option for accept: $1" ;;
      *)
        [ -z "$id" ] || die_usage "$usage"
        id="$1"
        ;;
    esac
    shift
  done
  [ -n "$id" ] && valid_bead_id "$id" || die_usage "$usage"
  [ "$has_override" = 0 ] || [ -n "$override" ] || die_usage '--override needs a reason you would show the human'
  require_tools
  load_project
  store_backend_ready
  require_manager accept
  [ "$(store_kind)" = native ] || die "teamctl accept needs the native store (teamctl store native)"
  item="$(_review_item "$id")" || exit $?
  review_applies "$id" || die "the review gate is off and $id is not in review; close it with: teamctl close $id -r \"<reason>\""
  me="$(_review_actor)"
  assignee="$(printf '%s' "$item" | "$JQ_BIN" -r '.assignee // ""')"
  [ "$me" != "$assignee" ] || die "$id is your own task; nobody accepts their own work. Its founder, the CTO or the human accepts it." 77
  status="$(printf '%s' "$item" | "$JQ_BIN" -r '.status')"
  [ "$status" = review ] || die "$id is $status, not waiting for review; there is nothing to accept"
  sha="$(printf '%s' "$item" | "$JQ_BIN" -r '.reported_sha // ""')"
  if [ "$has_override" = 0 ] && [ "$(_review_checks "$id" | "$JQ_BIN" -r 'length')" != 0 ] && ! _review_verify_ok "$id" "$sha"; then
    die "$id has checks and no passing verify on its reported commit ${sha:0:12}. Run: teamctl verify $id (or accept --override \"<why>\")"
  fi
  if [ "$has_override" = 1 ]; then store_task_accept "$id" "$me" "$override" || rc=$?; else store_task_accept "$id" "$me" || rc=$?; fi
  case "$rc" in
    0) ;;
    4) die "$id is your own task; nobody accepts their own work. Its founder, the CTO or the human accepts it." 77 ;;
    5) die "$id is not waiting for review; there is nothing to accept" ;;
    6) die "$id has checks and no passing verify on its reported commit ${sha:0:12}. Run: teamctl verify $id (or accept --override \"<why>\")" ;;
    *) die "could not accept $id" ;;
  esac
  mail_announce close "$(store_item_json "$id")" "$me"
  say "accepted: $id"
}

# review_reopen <id> <why> <actor> [<rounds>] — back to in_progress, one round counted, the
# reason noted and sent to the assignee as a reply to the task. With <rounds> the cap is set
# first (the reason is the why). It replaces the status change, the note and the announce of
# cmd_reopen: the message is the assignee's notice.
review_reopen() {
  local id="$1" why="$2" me="$3" rounds="${4:-}" rc=0 item assignee title n max
  if [ -n "$rounds" ]; then
    store_task_rounds_max_set "$id" "$me" "$rounds" "$why" || rc=$?
    case "$rc" in
      0) ;;
      2) die_usage "--rounds needs a number from 1 to 20" ;;
      4) die "$id is your own task; you cannot change its round cap" 77 ;;
      5) die "$id is closed; its round cap cannot change" ;;
      *) die "could not set the round cap of $id" ;;
    esac
  fi
  n="$(store_task_reopen "$id" "$me" "$why")" || rc=$?
  case "$rc" in
    0) ;;
    2) die_usage 'usage: teamctl reopen <id> "<why>" [--rounds <n>]' ;;
    5) die "$id is not in review or closed; only a reported or closed task is sent back" ;;
    7)
      max="$(store_task_contract_json "$id" 2>/dev/null | "$JQ_BIN" -r '.rounds_max // empty' 2>/dev/null)"
      die "$id has been sent back ${max:-its maximum number of} times. Escalate, or raise the cap: teamctl reopen $id \"<why>\" --rounds <n>"
      ;;
    *) die "could not reopen $id" ;;
  esac
  store_task_note "$id" "$me" "reopened (round $n): $why" >/dev/null 2>&1 || true
  item="$(store_item_json "$id" 2>/dev/null)" || item=""
  assignee="$(printf '%s' "$item" | "$JQ_BIN" -r '.assignee // ""' 2>/dev/null)"
  title="$(printf '%s' "$item" | "$JQ_BIN" -r '.title // ""' 2>/dev/null)"
  if [ -n "$assignee" ] && [ "$assignee" != "$me" ]; then
    local mid
    if mid="$(store_msg_create "$me" "$assignee" "Reopened: $title" "$id is back in progress (round $n). Why: $why" "$id" 2>/dev/null)"; then
      mail_announce create "$(store_item_json "$mid")" "$me"
    else
      warn "could not send the reason to $assignee"
    fi
  fi
  return 0
}

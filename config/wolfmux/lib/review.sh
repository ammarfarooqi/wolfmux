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

# review_close_refused <id> — dies (77) with the plain answer to a close the store refused with 8
# because <id> is in review (t53 #8): only accept or a reopen take a task out of review.
review_close_refused() {
  die "$1 is in review: a close does not take it out. Accept it (teamctl accept $1, or accept --override \"<why>\" $1), or reopen it (teamctl reopen $1 \"<why>\") and then close it. Nothing was done." 77
}

# _review_actor — the caller's identity; the human when there is no agent role. Never BEADS_ACTOR:
# anybody can set it. Who may act at all is _review_require_reviewer's question.
_review_actor() {
  caller_identity 2>/dev/null || printf '%s\n' "${WOLFMUX_HUMAN:-human}"
}

# _review_refuse_in_check <verb> — dies (77) when this runs inside a check run: the checks of a
# reported commit are the worker's code, and they run with the verifier's rights (lib/checks.sh).
#   WOLFMUX_IN_CHECK is only environment, which a check drops with `env -u`, so the process tree
# decides too (operator_in_check_run, lib/operator.sh: a parent is the check runner). operator.sh
# is loaded here when teamctl has not loaded it: without it this would let a check through.
_review_refuse_in_check() {
  if [ -n "${WOLFMUX_IN_CHECK:-}" ]; then
    die "'teamctl $1' does not run inside a check run (WOLFMUX_IN_CHECK is set): the code under test cannot $1 its own task. Nothing was done." 77
  fi
  _review_load_operator
  if operator_in_check_run; then
    # t58 #7: ps unreadable is said as such (still refused: a review reads the delivery loop)
    [ "${OPERATOR_CHECK_WHY:-runner}" = runner ] || die "$(operator_check_unsure_text "$1")" 77
    die "'teamctl $1' does not run inside a check run (one of its parent processes is the check runner): the code under test cannot $1 its own task. Nothing was done." 77
  fi
  return 0
}

# _review_load_operator — lib/operator.sh, unless its functions are here already (teamctl, or a
# test's stubs); dies when it cannot be loaded: fail closed
_review_load_operator() {
  [ "$(type -t operator_in_check_run)" = function ] && return 0
  # shellcheck source=/dev/null
  [ -r "$WOLFMUX_HOME/lib/operator.sh" ] && . "$WOLFMUX_HOME/lib/operator.sh"
  [ "$(type -t operator_in_check_run)" = function ] ||
    die "cannot load $WOLFMUX_HOME/lib/operator.sh, which tells a check run from its reviewer; nothing was done" 77
}

# _review_agent_pane_pids — the pid of every agent's pane (a pane with @ai_role) on the Wolfmux
# tmux servers, one per line. Asks the default socket directory as well as TMUX_TMPDIR's, so a
# caller cannot hide the panes by changing it.
_review_agent_pane_pids() {
  [ -n "${TMUX_BIN:-}" ] || return 0
  local s seen=" "
  for s in "${WOLFMUX_OWN_SOCKET:-wolfmux}" wolfmux "${WOLFMUX_LEGACY_SOCKET:-ai-team}" ai-team; do
    case "$seen" in *" $s "*) continue ;; esac
    seen="$seen$s "
    /usr/bin/env -u TMUX -u TMUX_TMPDIR "$TMUX_BIN" -L "$s" list-panes -a -F '#{pane_pid}|#{@ai_role}' 2>/dev/null
    if [ -n "${TMUX_TMPDIR:-}" ]; then
      /usr/bin/env -u TMUX "$TMUX_BIN" -L "$s" list-panes -a -F '#{pane_pid}|#{@ai_role}' 2>/dev/null
    fi
  done | /usr/bin/awk -F'|' '$2 != "" { print $1 }'
}

# _review_in_agent_tree — 0 when one of this process's parents is an agent's pane: a caller that
# claims nobody, but runs below an agent (env -u TMUX_PANE -u TEAM_ROLE teamctl accept ...).
# The parents are read with ps, not from the environment.
_review_in_agent_tree() {
  local pids p n=0
  pids=" $(_review_agent_pane_pids | /usr/bin/tr '\n' ' ') "
  case "$pids" in *[0-9]*) ;; *) return 1 ;; esac
  p=$$
  while [ -n "$p" ] && [ "$p" -gt 1 ] 2>/dev/null && [ "$n" -lt 100 ]; do
    case "$pids" in *" $p "*) return 0 ;; esac
    p="$(/bin/ps -o ppid= -p "$p" 2>/dev/null | /usr/bin/tr -d ' ')"
    n=$((n + 1))
  done
  return 1
}

# _review_require_reviewer <verify|accept> — dies unless the caller may run it; sets REVIEW_ME to
# the caller's identity. verify: the checker of the CTO team (proved by its pane), or whoever
# require_manager lets through. accept: whoever require_manager lets through. A caller with no
# claim is the human only when operator_is_human (lib/operator.sh) says so, or, while that does
# not exist, when no agent's pane is among its parent processes.
_review_require_reviewer() {
  local verb="$1"
  REVIEW_ME=""
  if [ "$verb" = verify ] && [ "$(type -t cto_caller_in_cto_team)" = function ] &&
    cto_caller_in_cto_team && [ "${IDENTITY_PANE_ROLE:-}" = checker ]; then
    # only in a project the human granted to the CTO (t53 fix 6); no registry code: not granted
    if [ "$(type -t cto_granted_root)" != function ] || ! cto_granted_root "${ROOT:-}"; then
      die "the checker of the CTO team verifies only in a project the human granted to the CTO, and $(short_path "${ROOT:-?}") is not one (teamctl cto projects). Nothing was run." 77
    fi
    REVIEW_ME="$(team_identity "$IDENTITY_TEAM" checker)"
    return 0
  fi
  caller_require_proven
  require_manager "$verb"
  if caller_is_you; then
    if [ "$(type -t operator_is_human)" = function ]; then
      operator_is_human || die "'teamctl $verb' claims no agent, but this process does not belong to the human. The human runs it from their own terminal; an agent asks its lead." 77
    elif _review_in_agent_tree; then
      die "'teamctl $verb' claims no agent, but it runs inside an agent's pane (one of its parent processes is that pane). The human runs it from their own terminal; an agent asks its lead." 77
    fi
    REVIEW_ME="${WOLFMUX_HUMAN:-human}"
  else
    REVIEW_ME="$(_review_actor)"
  fi
  [ -n "$REVIEW_ME" ] || die "cannot tell who runs 'teamctl $verb'" 77
}

# _review_item <id> — the task's item JSON, or dies
_review_item() {
  local item
  item="$(store_item_json "$1" 2>/dev/null)" || item=""
  [ "$(printf '%s' "$item" | "$JQ_BIN" -r '.issue_type // empty' 2>/dev/null)" = task ] || die "no such task: $1"
  printf '%s\n' "$item"
}

# _review_checks <id> — the task's checks as a JSON array ([] when it has none); 1 when the store
# cannot be read: an unreadable contract is not "no checks"
_review_checks() {
  local c
  c="$(store_task_contract_json "$1" 2>/dev/null)" || return 1
  c="$(printf '%s' "$c" | "$JQ_BIN" -ce '(.checks // []) | if type == "array" then . else error("bad") end' 2>/dev/null)" || return 1
  [ -n "$c" ] || return 1
  printf '%s\n' "$c"
}

# _review_sha256 <sha> — 0 for a 64-character commit name (a SHA-256 repository)
_review_sha256() { [[ "$1" =~ ^[0-9a-f]{64}$ ]]; }
REVIEW_SHA256_TEXT="is a SHA-256 commit name (64 characters); the task store takes 40-character SHA-1 names only, so the review gate cannot work in this repository. The lead closes the task with teamctl close."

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

# review_refuse_if_waiting <id> <verb> — dies when the task waits in review, whether the gate
# is on or not: turning the gate off does not hand a task in review back to its worker
review_refuse_if_waiting() {
  [ "$(store_item_json "$1" 2>/dev/null | "$JQ_BIN" -r '.status // empty' 2>/dev/null)" = review ] || return 0
  die "$1 is waiting for review; teamctl $2 cannot change it. Send it back first: teamctl reopen $1 \"<why>\""
}

# review_done_gate <id> <actor> <workdir> <results-file> — runs the task's checks in the
# worker's directory and records them as a 'done' run on HEAD. 1 when a check failed: the
# failing command and its tail go to stderr and the task stays in progress. Also 1, with
# nothing recorded, when the store cannot be read, when the tree has uncommitted or untracked
# files, and when HEAD or the tree changed while the checks ran. No checks: 0, nothing recorded.
# On 0, REVIEW_GATE_SHA is the commit to report (review_submit) and REVIEW_GATE_TOTAL the number
# of checks (checks_report).
review_done_gate() {
  REVIEW_GATE_SHA="" REVIEW_GATE_TOTAL=""
  review_on || return 0
  local id="$1" actor="$2" dir="$3" results="$4" checks n sha after dirty rc=0 passed=1
  checks="$(_review_checks "$id")" || {
    warn "cannot read the checks of $id from the task store; nothing was run. Try teamctl done again, or: teamctl blocked \"<why>\""
    return 1
  }
  sha="$("$GIT_BIN" -C "$dir" rev-parse HEAD 2>/dev/null)" || { warn "cannot read HEAD in $dir"; return 1; }
  n="$(printf '%s' "$checks" | "$JQ_BIN" -r 'length' 2>/dev/null)"
  if [ "$n" = 0 ]; then
    REVIEW_GATE_SHA="$sha"
    return 0
  fi
  if _review_sha256 "$sha"; then
    warn "${sha:0:12}... $REVIEW_SHA256_TEXT"
    return 1
  fi
  dirty="$("$GIT_BIN" -C "$dir" status --porcelain 2>/dev/null)" || { warn "cannot read the state of $dir"; return 1; }
  if [ -n "$dirty" ]; then
    warn "$dir has uncommitted or untracked files; the checks must pass on the commit you report. Commit them (or remove them), then run teamctl done again."
    return 1
  fi
  say "running the checks of $id ..." >&2
  review_check_path_load >&2
  checks_run "$dir" "$checks" "$results" || rc=$?
  after="$("$GIT_BIN" -C "$dir" rev-parse HEAD 2>/dev/null)" || after=""
  dirty="$("$GIT_BIN" -C "$dir" status --porcelain 2>/dev/null)" || dirty="?"
  if [ "$after" != "$sha" ] || [ -n "$dirty" ]; then
    warn "HEAD or the files of $dir changed while the checks ran (${sha:0:12} -> ${after:0:12}); nothing was recorded. Run teamctl done again on a commit that stays put."
    return 1
  fi
  [ "$rc" = 0 ] || passed=0
  if [ -s "$results" ]; then
    store_check_record "$id" "$actor" done "$sha" "$passed" "$(/bin/cat "$results")" >/dev/null ||
      warn "the check run of $id was not recorded"
  fi
  if [ "$rc" = 0 ]; then
    REVIEW_GATE_SHA="$sha" REVIEW_GATE_TOTAL="$n"
    return 0
  fi
  _review_failures "$results" >&2
  return 1
}

# review_check_path_load — t106: sets CHECKS_PATH_EXTRA (lib/checks.sh) from the project's
# check-path policy and prints one line naming the folders, so a reviewer sees them. A stored value
# that no longer passes check_path_error (a folder gone, or now inside a worktree) is not used, and
# that is said instead. None set: nothing printed, the fixed PATH alone.
review_check_path_load() {
  local v why
  CHECKS_PATH_EXTRA=""
  declare -F policy_get >/dev/null || return 0
  v="$(policy_get check-path 2>/dev/null)" || v=""
  [ -n "$v" ] || return 0
  why="$(check_path_error "$v")"
  if [ -n "$why" ]; then
    say "check-path is NOT used for these checks: $why. Change it: teamctl policy check-path <folder>:...|none"
    return 0
  fi
  # t106 round 3: PATH gets each folder as resolved (links followed), the folder that was checked,
  # not the typed one, whose link could be changed between this check and the run
  local rest part real out=""
  rest="$v:"
  while [ -n "$rest" ]; do
    part="${rest%%:*}"
    rest="${rest#*:}"
    real="$(cd -P -- "$part" 2>/dev/null && pwd -P)" || real=""
    real="$(_check_path_squeeze "$real")"
    case "$real" in
      /*:* | *[[:cntrl:]]*) real="" ;;
      /*) ;;
      *) real="" ;;
    esac
    if [ -z "$real" ] || ! check_path_ascii_ok "$real"; then
      say "check-path is NOT used for these checks: '$part' cannot be resolved to a plain folder. Change it: teamctl policy check-path <folder>:...|none"
      return 0
    fi
    out="${out:+$out:}$real"
  done
  CHECKS_PATH_EXTRA="$out"
  say "check-path: $v is searched after the fixed PATH of these checks (teamctl policy check-path)"
}

# review_submit <id> <identity> <full-sha> — in_progress to review, by the assignee only. The sha
# is the gate's (REVIEW_GATE_SHA), not a second read of HEAD.
review_submit() {
  local id="$1" me="$2" sha="$3" reviewed="${4:-}" model="${5:-}" delegated="${6:-}" rc=0
  [ -n "$sha" ] || { warn "no tested commit to report for $id; run teamctl done again"; return 1; }
  if _review_sha256 "$sha"; then
    warn "${sha:0:12}... $REVIEW_SHA256_TEXT"
    return 1
  fi
  store_task_review "$id" "$me" "$sha" "$reviewed" "$model" "$delegated" || rc=$?
  case "$rc" in
    0) ;;
    2) warn "the task store refused the commit name $sha for $id"; return 1 ;;
    4) warn "$id is not assigned to $me; a lead closes somebody else's task with teamctl close"; return 1 ;;
    5) warn "$id is not in progress"; return 1 ;;
    9) warn "the linked security build no longer awaits review of ${reviewed:0:12}"; return 1 ;;
    10) warn "the delegated security result is no longer accepted; submit again after accepting its current result"; return 1 ;;
    *) return 1 ;;
  esac
  mail_announce update "$(store_item_json "$id")" "$me"
}

review_security_attest() {
  local build="$1" role="$2" path="$3" sha="$4" item attested_at launched_at transcript
  review_on || die "--reviewed needs the native review gate"
  item="$(store_item_json "$build")" || die "cannot read linked security build $build"
  attested_at="$(printf '%s' "$item" | "$JQ_BIN" -er --arg sha "$sha" 'select(.status == "review" and .reported_sha == $sha) | .reported_at')" ||
    die "$build has not submitted that exact commit for review"
  "$GIT_BIN" -C "$path" cat-file -e "$sha^{commit}" 2>/dev/null || die "the reviewed build commit $sha is unavailable in this repository"
  launched_at="$(reg_field "$role" launched_at)"
  transcript="$(session_transcript "$(reg_field "$role" session_id)" "$path")"
  models_transcript_tail "$transcript"
  if ! _models_before "$attested_at" "$MT_MODEL_AT" || ! _models_before "$launched_at" "$MT_MODEL_AT" ||
     ! _agent_security_model_matches security-review "claude:$MT_MODEL"; then
    die "the review needs an Opus response in this worker's transcript from after $build submitted $sha" 77
  fi
  printf '%s\n' "$MT_MODEL"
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
# records the result. The team's lead, the human or the checker of the CTO team, never the
# assignee. 0 pass, 1 fail, 2 could not run.
cmd_verify() {
  local usage='usage: teamctl verify <id>'
  local id="${1:-}" me item status assignee sha checks n repo results rc=0 passed=1 vid vrc=0
  [ "$#" -eq 1 ] && valid_bead_id "$id" || die_usage "$usage"
  _review_refuse_in_check verify
  require_tools
  load_project
  store_backend_ready
  [ "$(store_kind)" = native ] || die "teamctl verify needs the native store (teamctl store native)"
  _review_require_reviewer verify
  me="$REVIEW_ME"
  item="$(_review_item "$id")" || exit $?
  status="$(printf '%s' "$item" | "$JQ_BIN" -r '.status')"
  review_applies "$id" || die "teamctl verify needs the review gate: teamctl policy review-gate on"
  assignee="$(printf '%s' "$item" | "$JQ_BIN" -r '.assignee // ""')"
  [ "$me" != "$assignee" ] || die "$id is your own task; you cannot verify it. The human (or the checker of the CTO team) runs: teamctl verify $id" 77
  [ "$status" = review ] || die "$id is $status, not waiting for review; verify runs on a reported task"
  sha="$(printf '%s' "$item" | "$JQ_BIN" -r '.reported_sha // ""')"
  [ -n "$sha" ] || die "$id has no reported commit" 2
  checks="$(_review_checks "$id")" || die "cannot read the checks of $id from the task store; nothing was run or recorded" 2
  n="$(printf '%s' "$checks" | "$JQ_BIN" -r 'length')"
  if [ "$n" = 0 ]; then
    say "$id has no checks; nothing to run. Read the report (teamctl show $id --report), then: teamctl accept $id"
    return 0
  fi
  repo="$(reg_field "${assignee##*.}" repo 2>/dev/null || true)"
  [ -n "$repo" ] || repo="$ROOT"
  results="$(mktemp "${TMPDIR:-/tmp}/wm-verify.XXXXXX")" || die "cannot make a temporary file" 2
  say "verifying $id on ${sha:0:12} (a clean copy) ..."
  review_check_path_load
  say "checks run with PATH $(_checks_path)"
  checks_run_clean "$repo" "$sha" "$checks" "$results" || rc=$?
  if [ "$rc" != 0 ] && [ "$rc" != 1 ]; then
    /bin/rm -f "$results"
    die "could not run the checks of $id on ${sha:0:12} in $(short_path "$repo"); nothing recorded" 2
  fi
  [ "$rc" = 0 ] || passed=0
  vid="$(store_check_record "$id" "$me" verify "$sha" "$passed" "$(/bin/cat "$results")")" || vrc=$?
  if [ "$vrc" != 0 ]; then
    /bin/rm -f "$results"
    [ "$vrc" != 4 ] || die "the task store refused the verify run of $id: $me is its assignee, and nobody verifies their own work. Nothing recorded." 77
    die "the verify run of $id was not recorded" 2
  fi
  checks_report "$results" "$n" 2>/dev/null || true
  /bin/rm -f "$results"
  if [ "$rc" = 0 ]; then
    say "verify passed: $id ($vid). Merge the work, then: teamctl accept $id"
    return 0
  fi
  say "verify failed: $id ($vid). Send it back: teamctl reopen $id \"<why>\""
  _review_ladder "$id" "$assignee" || true
  return 1
}

# _review_verify_ok <id> <sha> <checks-json> — 0 when the newest verify run on that sha passed
# and ran exactly the task's current checks. A pass followed by a failure on the same commit does
# not count (the store alone would let it through), nor a pass under checks the lead has since
# changed. A passing run holds every check it ran, in order.
_review_verify_ok() {
  store_task_checks_json "$1" 2>/dev/null |
    "$JQ_BIN" -e --arg s "$2" --argjson c "$3" '
      [.[] | select(.kind == "verify" and .sha == $s)] | .[0] // null
      | . != null and .passed == true and ([(.results // [])[] | .cmd] == $c)' >/dev/null 2>&1
}

REVIEW_OWN_ACCEPT="is your own task; nobody accepts their own work. Only the human accepts it, from their own terminal:"

# teamctl accept <id> [--override "<reason>"] — a manager closes a reviewed task
cmd_accept() {
  local usage='usage: teamctl accept <id> [--override "<reason>"]'
  local id="" override="" has_override=0 me item status assignee sha checks rc=0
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
  _review_refuse_in_check accept
  require_tools
  load_project
  store_backend_ready
  _review_require_reviewer accept
  me="$REVIEW_ME"
  [ "$(store_kind)" = native ] || die "teamctl accept needs the native store (teamctl store native)"
  item="$(_review_item "$id")" || exit $?
  review_applies "$id" || die "the review gate is off and $id is not in review; close it with: teamctl close $id -r \"<reason>\""
  assignee="$(printf '%s' "$item" | "$JQ_BIN" -r '.assignee // ""')"
  [ "$me" != "$assignee" ] || die "$id $REVIEW_OWN_ACCEPT teamctl accept $id" 77
  status="$(printf '%s' "$item" | "$JQ_BIN" -r '.status')"
  [ "$status" = review ] || die "$id is $status, not waiting for review; there is nothing to accept"
  sha="$(printf '%s' "$item" | "$JQ_BIN" -r '.reported_sha // ""')"
  checks="$(_review_checks "$id")" || die "cannot read the checks of $id from the task store; nothing was accepted"
  if [ "$has_override" = 0 ] && [ "$(printf '%s' "$checks" | "$JQ_BIN" -r 'length')" != 0 ] && ! _review_verify_ok "$id" "$sha" "$checks"; then
    die "$id has checks, and the newest verify on its reported commit ${sha:0:12} did not pass its current checks (or there is none). Run: teamctl verify $id (or accept --override \"<why>\")"
  fi
  if [ "$has_override" = 1 ]; then store_task_accept "$id" "$me" "$override" || rc=$?; else store_task_accept "$id" "$me" || rc=$?; fi
  case "$rc" in
    0) ;;
    4) die "$id $REVIEW_OWN_ACCEPT teamctl accept $id" 77 ;;
    5) die "$id is not waiting for review; there is nothing to accept" ;;
    6) die "$id has checks and no passing verify on its reported commit ${sha:0:12}. Run: teamctl verify $id (or accept --override \"<why>\")" ;;
    9) die "$id requires an accepted, independent Opus review of its current submission ${sha:0:12}. The reviewer submits it with teamctl done --reviewed $sha." 77 ;;
    10) die "the delegated security result is no longer the accepted submission for $id. Reopen and submit again after accepting the current result." 77 ;;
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
  _review_refuse_in_check reopen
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

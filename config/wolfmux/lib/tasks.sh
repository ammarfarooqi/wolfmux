#!/bin/bash
# tasks.sh — hand out work, report it, never stop with work forgotten.
# The contract is the header of lib/hooks.sh. Every task read and write here goes through
# lib/store.sh's store_* interface, plus the Stop reminder (tasks_hook) that catches work
# left open under an agent's name when its turn ends.
#
# A write that should tell someone calls mail_announce after it (a no-op in Beads mode: its
# own hook already delivers). The functions below name what each one means for a task;
# nothing else in this file knows a bead's JSON shape beyond id, title and status.

# tasks_store_create <creator> <assignee> <priority> <title> [<body> [<contract> [<class> [<review target>]]]]
tasks_store_create() { store_task_create "$1" "$2" "$3" "$4" "${5:-}" "${6:-}" "${7:-}" "${8:-}"; }

# tasks_store_add_dependency <id> <blocker-id> — <id> cannot start before <blocker-id> is closed.
tasks_store_add_dependency() { store_task_dep_add "$1" "$2"; }

# tasks_store_title <id> — empty when there is no such task.
tasks_store_title() { store_item_json "$1" 2>/dev/null | "$JQ_BIN" -r '.title // empty' 2>/dev/null; }

# _tasks_close <id> <reason> <actor-identity> [failed] [force] — closes the task and announces
# it. The actor travels to the store, so Beads' own assignee guard applies to a worker's
# close; "force" is for the lead only, who closes any task of its team.
_tasks_close() {
  local id="$1" reason="$2" actor="$3" failed="${4:-}" force="${5:-}"
  store_task_close "$id" "$reason" "$failed" "$actor" "$force" || return $?
  mail_announce close "$(store_item_json "$id")" "$actor"
}

# _tasks_block <id> <actor-identity> <note> — status blocked, note appended, announced.
_tasks_block() {
  local id="$1" actor="$2" note="$3"
  store_task_status "$id" blocked || return 1
  store_task_note "$id" "$actor" "$note" || true
  mail_announce update "$(store_item_json "$id")" "$actor"
}

# _tasks_reply <sender-identity> <to-identity> <subject> <body> <reply-to-id> — a message
# that replies to a task, announced.
_tasks_reply() {
  local sender="$1" to="$2" subject="$3" body="$4" reply_to="$5" id
  id="$(store_msg_create "$sender" "$to" "$subject" "$body" "$reply_to")" || return 1
  mail_announce create "$(store_item_json "$id")" "$sender"
}

# tasks_store_list <identity> <status-csv> — that identity's tasks in those statuses, as
# JSON, straight (no bound: for an interactive command, not a hook).
tasks_store_list() { store_tasks_json "$1" "$2"; }

# _tasks_hook_list <identity> <status-csv> — the same, but bounded to 5s on the Beads
# backend (tasks_hook runs inside a hook, which may never hang on a slow write queue; the
# native backend is fast enough to call straight). Empty, not an error, past the bound.
_tasks_hook_list() {
  case "$(store_kind)" in
    native) store_tasks_json "$1" "$2" ;;
    beads) _bd_bounded 5 store_tasks_json "$1" "$2" ;;
  esac
}

# _tasks_manager_actor — who a manager command (close, reopen) records as its actor, after
# require_manager passed in this shell. A caller with an agent role was pane-proven there, so it is
# that agent's identity, never BEADS_ACTOR, which anybody can set (t53 #10). With no role (the
# human) BEADS_ACTOR is kept, as on 1.28.0.
_tasks_manager_actor() {
  caller_resolve
  if [ -n "$CALLER_ROLE" ]; then
    caller_identity
  else
    printf '%s\n' "${BEADS_ACTOR:-}"
  fi
}

# _tasks_lead_exempt <role>:0 when the caller is this team's lead and may act on any task.
# A bare TEAM_ROLE=lead is a claim, not the lead: it goes through is_manager (lib/policy.sh), the
# check require_manager makes, which refuses (exit 77) a process that claims the lead and does not
# run in the lead's pane. Call it in the command's own shell, never in a $(...).
_tasks_lead_exempt() {
  [ "$1" = "$WOLFMUX_LEAD_ROLE" ] || return 1
  is_manager
}

# _tasks_own_item <id> <identity> <role> <verb> <lead 0|1>: the task's ITEM JSON, or dies: no
# such task, a message rather than a task, already closed, or (for anyone but the proven lead,
# _tasks_lead_exempt) a task assigned to someone else. done and blocked are the assignee's;
# teamctl close is the lead's.
_tasks_own_item() {
  local id="$1" me="$2" role="$3" verb="$4" lead="$5" item kind status assignee
  item="$(store_item_json "$id" 2>/dev/null)" || item=""
  [ -n "$item" ] || die "no such task: $id"
  kind="$(printf '%s' "$item" | "$JQ_BIN" -r '.issue_type // empty')"
  [ "$kind" = "task" ] || die "$id is a ${kind:-item}, not a task; teamctl $verb takes a task id"
  status="$(printf '%s' "$item" | "$JQ_BIN" -r '.status // empty')"
  [ "$status" != "closed" ] || die "$id is already closed; nothing to report. The lead reopens it if more is needed: teamctl reopen $id \"<why>\""
  assignee="$(printf '%s' "$item" | "$JQ_BIN" -r '.assignee // empty')"
  if [ "$lead" != 1 ] && [ "$assignee" != "$me" ]; then
    die "$id is assigned to ${assignee:-nobody}, not to you ($me); only its assignee runs teamctl $verb on it. Check the id: teamctl tasks $role"
  fi
  printf '%s\n' "$item"
}

# _tasks_default_id <identity> <verb> — the one task of the caller's that `teamctl <verb>` acts on
# when no id was given. Every open and in_progress task counts, not only the claimed ones: a
# standing task in progress next to a new one that is still open is TWO tasks, and guessing
# between them closed the wrong one (#107). With exactly one, it must be claimed (in_progress);
# a lone open task is refused with the claim command. More than one: refused, all listed.
_tasks_default_id() {
  local me="$1" verb="${2:-done}" json count one_status
  json="$(tasks_store_list "$me" open,in_progress)" || die "could not read the store"
  count="$(printf '%s' "$json" | "$JQ_BIN" -r 'length' 2>/dev/null)"
  case "$count" in
    1)
      one_status="$(printf '%s' "$json" | "$JQ_BIN" -r '.[0].status')"
      if [ "$one_status" != in_progress ]; then
        die "no bead id given, and '$me' has no in_progress task; its only task, $(printf '%s' "$json" | "$JQ_BIN" -r '.[0].id'), is not claimed yet. Claim it first: teamctl claim $(printf '%s' "$json" | "$JQ_BIN" -r '.[0].id')" 64
      fi
      printf '%s' "$json" | "$JQ_BIN" -r '.[0].id'
      ;;
    0) die "no bead id given, and '$me' has no open or in_progress task. Name one: teamctl $verb --task <bead-id> ..." 64 ;;
    *) die "no bead id given, and '$me' has more than one open task: $(printf '%s' "$json" | "$JQ_BIN" -r '[.[] | .id + " (" + .status + ")"] | join(", ")'). Name one: teamctl $verb --task <bead-id> ..." 64 ;;
  esac
}

# _tasks_commit_report <worktree> <base-commit> — up to 30 "git log --oneline" lines of
# base..HEAD, and how many commits there are in total (the model is report_commits, lib/agents.sh).
_tasks_commit_report() {
  local path="$1" base="$2" total
  total="$("$GIT_BIN" -C "$path" rev-list --count "$base..HEAD" 2>/dev/null)"
  printf 'commits (%s):\n' "${total:-0}"
  "$GIT_BIN" -C "$path" log --oneline -n 30 "$base..HEAD" 2>/dev/null
}

_tasks_require_class() {
  [ -z "$1" ] || return 0
  case "$(policy_get task-contract)" in
    require) die "this team requires a task class; give --class mechanical|code|review|writing|security|reading|design" ;;
    warn) warn "this task has no class; give --class mechanical|code|review|writing|security|reading|design" ;;
  esac
}

_tasks_validate_reviewer() {
  local target="$1" reviewer="$2" assignee
  assignee="$(printf '%s' "$target" | "$JQ_BIN" -r '.assignee // empty')"
  identity_split "$assignee"
  [ "$ID_TEAM" = "$TEAM" ] && known_role_name "$ID_ROLE" && [ "$ID_ROLE" != "$WOLFMUX_LEAD_ROLE" ] ||
    die_usage "--review-of must name a security task assigned to a worker in this team"
  [ "$ID_ROLE" != "$reviewer" ] || die_usage "the reviewer must be independent of the security build worker"
}

# Check assignment again at claim and done because blockers can clear after staffing,
# and Claude can switch its live model independently of the recorded next model.
_tasks_check_security_worker() {
  local role="$1" item="$2" class target id who model required
  [ "$role" != "$WOLFMUX_LEAD_ROLE" ] || return 0
  class="$(printf '%s' "$item" | "$JQ_BIN" -r '.class // empty')"
  target="$(printf '%s' "$item" | "$JQ_BIN" -r '.review_of // empty')"
  case "$class" in
    security) ;;
    review) [ -n "$target" ] || return 0; class=security-review ;;
    *) return 0 ;;
  esac
  caller_require_proven
  [ "$CALLER_ROLE" = "$role" ] && [ "$CALLER_TEAM" = "$TEAM" ] || die "security work must be taken in the assigned worker's own pane" 77
  who="$(team_identity "$TEAM" "$role")"
  id="$(printf '%s' "$item" | "$JQ_BIN" -er --arg who "$who" 'select(.assignee == $who) | .id')" ||
    die "security work must be taken by its assigned worker" 77
  model="$(_agent_running_model "$role")" || exit $?
  if _agent_security_model_matches "$class" "$model"; then return 0; fi
  _agent_security_model_matches "$class" "$model" security-reviewed ||
    die "$id requires Opus. Restart '$role' on Opus before taking this assignment." 64
  required="$(printf '%s' "$item" | "$JQ_BIN" -r '.opus_review_required // false')"
  if [ "$required" != true ]; then
    _agent_security_review_ready "$id" "$role" || die "$id requires a running linked Opus reviewer for a Sol build" 64
    store_task_require_opus_review "$id" "$who" || die "could not record the required Opus review for $id"
  fi
}

# A lead can claim a security task to coordinate it. Reporting it requires direct
# Opus execution or accepted security work delegated to a worker in the same team.
_tasks_check_security_lead_done() {
  local item="$1" id me model
  if printf '%s' "$item" | "$JQ_BIN" -e '.class == "review" and (.review_of // "") != ""' >/dev/null; then
    die "a linked security review must be submitted by its assigned Opus worker" 77
  fi
  printf '%s' "$item" | "$JQ_BIN" -e '.class == "security"' >/dev/null || return 0
  caller_require_proven
  [ "$CALLER_ROLE" = "$WOLFMUX_LEAD_ROLE" ] && [ "$CALLER_TEAM" = "$TEAM" ] ||
    die "report security work from the assigned agent's own pane" 77
  me="$(team_identity "$TEAM" "$WOLFMUX_LEAD_ROLE")"
  id="$(printf '%s' "$item" | "$JQ_BIN" -er --arg me "$me" 'select(.assignee == $me) | .id')" ||
    die "a security task must be submitted by its assigned agent" 77
  if [ -n "$(reg_field "$WOLFMUX_LEAD_ROLE" launched_at)" ]; then
    model="$(_agent_running_model "$WOLFMUX_LEAD_ROLE")" || exit $?
    if _agent_security_model_matches security "$model"; then return 0; fi
  fi
  if review_on; then
    delegated_accept="$(store_native_security_child_acceptance "$id" "$me" "$(team_identity "$TEAM" "")")" || exit $?
    [ -z "$delegated_accept" ] || return 0
  fi
  die "$id requires direct Opus work or a same-team security task linked with --parent $id and accepted through the native review gate" 77
}

# teamctl task <role> "<title>" [--class <class>] [--review-of <task>] [--spawn [<model>]] [--why <reason>]
cmd_task() {
  local role="" title="" desc="" body_file="" priority="2" spawn=0 spawn_model="" why="" after=() positional=0
  local id me creator blocker parent="" contract="" class="" route_class="" review_of="" target _o
  # Release 2: contract options (lib/contract.sh) are only collected here; contract_precheck refuses them.
  if declare -F contract_reset >/dev/null; then contract_reset; fi
  while [ "$#" -gt 0 ]; do
    if declare -F contract_parse_opt >/dev/null && contract_parse_opt "$@"; then
      shift "$CONTRACT_SHIFT"
      continue
    fi
    case "$1" in
      -d)
        [ "$#" -ge 2 ] || die_usage "-d needs text"
        desc="$2"
        shift
        ;;
      --body-file)
        [ "$#" -ge 2 ] || die_usage "--body-file needs a path"
        body_file="$2"
        shift
        ;;
      -) body_file="-" ;;
      -p)
        [ "$#" -ge 2 ] || die_usage "-p needs 0-4"
        priority="$2"
        shift
        ;;
      --after)
        [ "$#" -ge 2 ] || die_usage "--after needs a bead id"
        valid_bead_id "$2" || die_usage "invalid bead id '$2'"
        after+=("$2")
        shift
        ;;
      --parent) # release 5: link to the CTO's task (t<n> or <project>:t<n>)
        [ "$#" -ge 2 ] || die_usage "--parent needs a task id"
        valid_bead_id "${2#*:}" || die_usage "invalid --parent '$2'"
        parent="$2"
        shift
        ;;
      --class)
        [ "$#" -ge 2 ] || die_usage "--class needs a task class"
        routing_class_valid "$2" || die_usage "unknown task class '$2' (mechanical|code|review|writing|security|reading|design)"
        class="$2"
        shift
        ;;
      --review-of)
        [ "$#" -ge 2 ] && valid_bead_id "$2" || die_usage "--review-of needs a local task id"
        review_of="$2"
        shift
        ;;
      --spawn)
        spawn=1
        if [ "$positional" -eq 2 ] && [ "$#" -ge 2 ]; then
          case "$2" in -*) ;; *) spawn_model="$2"; shift ;; esac
        elif [ "$#" -ge 2 ] && model_info "$2"; then
          spawn_model="$2"
          shift
        fi
        ;;
      --why)
        [ "$#" -ge 2 ] && [[ "$2" = *[![:space:]]* ]] || die_usage "--why needs a nonempty reason"
        why="$2"
        shift
        ;;
      -*) die_usage "unknown option for task: $1" ;;
      *)
        case "$positional" in
          0) role="$1" ;;
          1) title="$1" ;;
          *) die_usage "unexpected argument: $1" ;;
        esac
        positional=$((positional + 1))
        ;;
    esac
    shift
  done
  [ -n "$role" ] && [ -n "$title" ] ||
    die_usage 'usage: teamctl task <role> "<title>" [--class <class>] [--review-of <task>] [--spawn [<model>]] [--why <reason>]'
  [ -z "$review_of" ] || [ "$class" = review ] || die_usage "--review-of needs --class review"
  # release 5 (P9, t28): a task for another project goes through the CTO's routing
  if type cto_route_target >/dev/null 2>&1 && cto_route_target "$role"; then
    [ "$spawn" = 0 ] && [ -z "$why" ] || die_usage "--spawn and --why are for local worker staffing; assign the remote lead directly"
    [ -z "$review_of" ] || die_usage "--review-of is for local workers in the target task's team"
    if [ "$body_file" = "-" ]; then desc="$(/bin/cat)"; elif [ -n "$body_file" ]; then desc="$(/bin/cat "$body_file" 2>/dev/null)" || die "cannot read --body-file: $body_file"; fi
    _o="$(cto_task_remote "$role" "${BEADS_ACTOR:-${TEAM_ROLE:-}}" "$priority" "$title" "$desc" "$parent" "$class")" || exit $?
    say "$_o"
    return 0
  fi
  require_role_arg "$role"
  role="$ROLE_ARG"
  case "$priority" in [0-4]) ;; *) die_usage "-p must be 0-4" ;; esac
  require_tools
  load_project
  store_backend_ready
  require_manager task
  me="$(team_identity "$TEAM" "$role")"
  creator="${BEADS_ACTOR:-${TEAM_ROLE:-}}"
  if [ "$body_file" = "-" ]; then
    desc="$(/bin/cat)"
  elif [ -n "$body_file" ]; then
    desc="$(/bin/cat "$body_file" 2>/dev/null)" || die "cannot read --body-file: $body_file"
  fi
  _tasks_require_class "$class"
  if declare -F contract_precheck >/dev/null; then contract_precheck "$me" "$(_contract_actor)"; fi
  local SESSION="$(session_name_for_project)" running_model="" assign_why=""
  route_class="$class"
  if [ -n "$review_of" ]; then
    [ "$role" != "$WOLFMUX_LEAD_ROLE" ] || die_usage "--review-of needs an independent worker as reviewer"
    target="$(store_item_json "$review_of")" || die "no such task: $review_of"
    printf '%s' "$target" | "$JQ_BIN" -e '.issue_type == "task" and .class == "security"' >/dev/null ||
      die_usage "--review-of must name a security task"
    _tasks_validate_reviewer "$target" "$role"
    for blocker in "${after[@]:-}"; do
      if [ "$blocker" = "$review_of" ]; then
        warn "this review waits on the build it reviews, so it cannot qualify that build for Sol"
      fi
    done
    route_class=security-review
  fi
  if [ "$spawn" = 1 ]; then
    if ! reg_exists "$role"; then
      require_new_role_arg "$role"
      [ "$role" != "$WOLFMUX_LEAD_ROLE" ] || die_usage "--spawn needs a worker role"
      _o="$(agent_route_model "$role" "$spawn_model" "$why" @new "$route_class" "" staffing)" || exit $?
      model_info "$_o" || die_usage "unknown model '$_o'"
      require_metered_ok
    fi
  fi
  if [ -n "$route_class" ] && [ "$role" != "$WOLFMUX_LEAD_ROLE" ] &&
    reg_exists "$role" && { [ "$(agent_state "$role")" = running ] || agent_auth_failed "$role"; }; then
    case "$route_class" in
      security | security-review) agent_require_security_model "$role" "$route_class" ;;
      *)
        running_model="$(_agent_running_model "$role")" || exit $?
        if [ "$(reg_field "$role" route_policy)" = design-astra ] &&
          _routing_astra_model "$running_model" && ! caller_is_you; then
          [ "$route_class" = design ] || die "the owner's Astra design grant only covers design assignments" 64
          routing_design_astra_enabled || die "the owner's Astra design grant is no longer active" 64
          _routing_design_astra_caller || die "the Astra design grant requires a verified manager" 64
        else
          routing_choose "$route_class" "$running_model" "$why" "" running >/dev/null || exit $?
        fi
        assign_why="$why"
        ;;
    esac
  elif [ -n "$why" ] && [ "$spawn" = 0 ]; then
    die_usage "task --why needs a classified task for an active or auth-failed worker, or --spawn"
  fi
  if [ -n "$parent" ]; then
    contract="$("$JQ_BIN" -cn --arg p "$parent" '{parent:$p}')"
  fi
  id="$(tasks_store_create "$creator" "$me" "$priority" "$title" "$desc" "$contract" "$class" "$review_of")" ||
    die "could not create the task${parent:+ (--parent needs the native store and an existing task)}"
  id="$(printf '%s' "$id" | tr -d '[:space:]')"
  [ -n "$id" ] || die "task creation produced no id"
  for blocker in "${after[@]:-}"; do
    [ -n "$blocker" ] || continue
    tasks_store_add_dependency "$id" "$blocker" || die "could not add dependency $id -> $blocker"
  done
  if declare -F contract_save >/dev/null; then contract_save "$id" "$creator" || die "could not save the contract of $id"; fi
  if [ -n "$assign_why" ]; then
    store_task_note "$id" "$creator" "Model routing override for running worker ($running_model): $assign_why" ||
      die "task $id was created but its model override note could not be written"
  fi
  mail_announce create "$(store_item_json "$id")" "$creator"
  if [ "$spawn" = 1 ]; then
    if reg_exists "$role"; then
      say "--spawn ignored: '$role' is already on record. To start it again, use teamctl restart $role$([ "$TEAM" = "$WOLFMUX_DEFAULT_TEAM" ] || printf ' --team %s' "$TEAM")."
    else
      local spawn_args=("$role") retry team_args=()
      [ -z "$spawn_model" ] || spawn_args+=("$spawn_model")
      [ -z "$why" ] || spawn_args+=(--why "$why")
      [ "$TEAM" = "$WOLFMUX_DEFAULT_TEAM" ] || team_args+=(--team "$TEAM")
      printf -v retry ' %q' "${spawn_args[@]}" ${team_args[@]+"${team_args[@]}"}
      info "Task $id is assigned. If launch fails, staff the existing task with teamctl spawn$retry"
      _agent_spawn "$id" "${spawn_args[@]}"
    fi
  elif ! reg_exists "$role"; then
    local model_hint=""
    [ -n "$class" ] || model_hint=" <model>"
    say "no agent named '$role' is on record; the task waits. Staff it: teamctl spawn $role$model_hint$([ "$TEAM" = "$WOLFMUX_DEFAULT_TEAM" ] || printf ' --team %s' "$TEAM")"
  fi
  say "task $id -> $me"
}

# teamctl done [--task <bead-id> | <bead-id>] "<summary>" [--tests "<command: result>"] [--body-file <file>] [--allow-dirty]
cmd_done() {
  local id="" summary="" tests="" body_file="" allow_dirty=0 args=() task_opt=""
  local role me path branch base_commit title tests_line commits_block stat_line short_sha report extra lead_id item blocked_by force="" lead=0
  local report_path notice gate_out="" gated=0 reviewed="" target_work review_model="" delegated_accept=""
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --tests)
        [ "$#" -ge 2 ] || die_usage '--tests needs "<command: result>"'
        tests="$2"
        shift
        ;;
      --body-file)
        [ "$#" -ge 2 ] || die_usage "--body-file needs a path"
        body_file="$2"
        shift
        ;;
      --allow-dirty) allow_dirty=1 ;;
      --task)
        [ "$#" -ge 2 ] || die_usage "--task needs a task id"
        task_opt="$2"
        shift
        ;;
      --reviewed)
        [ "$#" -ge 2 ] && [ "${#2}" -eq 40 ] && [[ "$2" != *[!0-9a-f]* ]] ||
          die_usage "--reviewed needs the full 40-character build commit SHA"
        reviewed="$2"
        shift
        ;;
      -*) die_usage "unknown option for done: $1" ;;
      *) args+=("$1") ;;
    esac
    shift
  done
  case "${#args[@]}" in
    1) summary="${args[0]}" ;;
    2) id="${args[0]}" summary="${args[1]}" ;;
    *) die_usage 'usage: teamctl done [--task <bead-id> | <bead-id>] "<summary>" [--tests "<command: result>"] [--body-file <file>] [--allow-dirty]' ;;
  esac
  [ -n "$summary" ] || die_usage 'usage: teamctl done [--task <bead-id> | <bead-id>] "<summary>" [--tests "<command: result>"] [--body-file <file>] [--allow-dirty]'
  if [ -n "$task_opt" ]; then
    [ -z "$id" ] || [ "$id" = "$task_opt" ] || die_usage "give the task once: --task $task_opt or the id $id, not both"
    id="$task_opt"
  fi
  require_tools
  load_project
  store_backend_ready
  role="$(caller_role)"
  [ -n "$role" ] || die_usage "run 'teamctl done' from inside your own agent pane (TEAM_ROLE is unset)"
  reg_exists "$role" || die "no registry record for role '$role' in $(short_path "$ROOT")"
  me="$(team_identity "$TEAM" "$role")"
  if [ -n "$id" ]; then
    valid_bead_id "$id" || die_usage "invalid bead id '$id'"
  else
    id="$(_tasks_default_id "$me" done)" || exit $?
  fi
  if _tasks_lead_exempt "$role"; then lead=1; fi
  item="$(_tasks_own_item "$id" "$me" "$role" done "$lead")" || exit $?
  blocked_by="$(printf '%s' "$item" | "$JQ_BIN" -r '[.blocked_by[]?] | join(", ")' 2>/dev/null)"
  [ -z "$blocked_by" ] || die "$id is waiting on unclosed blockers: $blocked_by; it cannot be done before they are closed"
  if declare -F review_refuse_if_waiting >/dev/null; then review_refuse_if_waiting "$id" done; fi
  path="$(reg_field "$role" workdir)"
  [ -d "$path" ] || die "working directory is gone: $path"
  _tasks_check_security_worker "$role" "$item"
  if [ "$role" = "$WOLFMUX_LEAD_ROLE" ]; then _tasks_check_security_lead_done "$item"; fi
  target_work="$(printf '%s' "$item" | "$JQ_BIN" -r '.review_of // empty')"
  if [ -n "$reviewed" ]; then
    [ -n "$target_work" ] || die_usage "--reviewed applies to a linked security review task"
    review_model="$(review_security_attest "$target_work" "$role" "$path" "$reviewed")" || exit $?
  elif [ -n "$target_work" ] && [ "$(store_kind)" = native ]; then
    if [ "$(store_item_json "$target_work" | "$JQ_BIN" -r '.opus_review_required // false')" = true ]; then
      die_usage "submit the exact security build commit: teamctl done $id \"<review findings>\" --reviewed <full build SHA>"
    fi
  fi
  if [ "$(store_item_json "$id" | "$JQ_BIN" -r '.opus_review_required // false')" = true ] && ! review_on; then
    die "$id requires Opus review. Enable the native review gate before submitting this Sol build."
  fi
  if [ "$allow_dirty" -eq 0 ] && [ -n "$("$GIT_BIN" -C "$path" status --porcelain 2>/dev/null)" ]; then
    die "uncommitted changes in $(short_path "$path"); commit first, or pass --allow-dirty."
  fi
  # Release 2: with review-gate on, the task's checks run before anything is reported (lib/review.sh).
  if declare -F review_on >/dev/null && review_on; then
    gate_out="$(mktemp "${TMPDIR:-/tmp}/wm-checks.XXXXXX")" || die "could not make a file for the check results"
    review_done_gate "$id" "$me" "$path" "$gate_out" || {
      /bin/rm -f "$gate_out"
      die "checks failed; $id stays in progress. Fix them, or: teamctl blocked \"<why>\""
    }
    gated=1
  fi
  branch="$(reg_field "$role" branch)"
  base_commit="$(reg_field "$role" base_commit)"
  title="$(printf '%s' "$item" | "$JQ_BIN" -r '.title // empty')"

  if [ -n "$tests" ]; then tests_line="tests: $tests"; else tests_line="tests: not stated"; fi
  commits_block="$(_tasks_commit_report "$path" "$base_commit")"
  stat_line="$("$GIT_BIN" -C "$path" diff --stat "$base_commit..HEAD" 2>/dev/null | tail -1)"
  short_sha="$("$GIT_BIN" -C "$path" rev-parse --short HEAD 2>/dev/null)"
  report="# Done: $title ($id)
by $me

$summary
$tests_line
branch: $branch
$commits_block
$stat_line"
  if [ -n "$body_file" ]; then
    extra="$(/bin/cat "$body_file" 2>/dev/null)" || die "cannot read --body-file: $body_file"
    report="$report

$extra"
  fi
  if [ -n "$gate_out" ]; then
    if [ -s "$gate_out" ]; then report="$report

$(checks_report "$gate_out" "${REVIEW_GATE_TOTAL:-}")"; fi
    /bin/rm -f "$gate_out"
  fi

  if [ -n "$delegated_accept" ] && [ "$gated" = 0 ]; then
    die "$id needs the native review gate for delegated security work; enable it before submitting"
  fi
  # Close first, report after: a close that fails must not leave the lead holding a "Done"
  # report for a task that is still open.
  [ "$lead" = 1 ] && force="force"
  # The worker's Done: report below already tells the lead; the close is not announced to it
  # a second time (D7, one notice per event; lib/mail.sh reads WOLFMUX_MAIL_CLOSE_REPORTED).
  if [ "$gated" = 1 ]; then
    if [ -n "$reviewed" ]; then review_model="$(review_security_attest "$target_work" "$role" "$path" "$reviewed")" || exit $?; fi
    review_submit "$id" "$me" "${REVIEW_GATE_SHA:-}" "$reviewed" "$review_model" "$delegated_accept" || die "could not move $id to review"
  else
    WOLFMUX_MAIL_CLOSE_REPORTED="$([ "$lead" != 1 ] && printf 1)" \
      _tasks_close "$id" "commit $short_sha; $(printf '%s' "$summary" | head -1)" "$me" "" "$force" || die "could not close $id"
  fi
  # The whole report is a file (ADR-0040); the lead's mail is the short notice that names it.
  # Where the reports directory cannot be written, the file goes to the temporary directory
  # instead and the notice names that; the whole report never goes into the lead's mail.
  if ! report_path="$(ledger_report_save "$id" "$report")"; then
    report_path="${TMPDIR:-/tmp}/wolfmux-report-$id-$$.md"
    if printf '%s\n' "$report" >"$report_path" 2>/dev/null; then
      say "could not write the report under $(short_path "$(ledger_reports_dir)"); it is in $report_path"
      # recorded on the task, so teamctl show finds it (ledger_report_noted)
      store_task_note "$id" "$me" "report written to $report_path" >/dev/null 2>&1 || true
    else
      report_path=""
      say "could not write the report file anywhere; the lead gets a one-line notice"
    fi
  fi
  notice=""
  [ -z "$report_path" ] ||
    notice="$(ledger_report_notice "$id" "$me" "$title" "$summary" "$tests_line" "$branch" "$short_sha" "$stat_line" "$report_path")" ||
    notice=""
  # The task is closed by now: whatever goes wrong with the notice, the lead still gets one line
  # that names the task and the command to its report, and done says what happened.
  [ -n "$notice" ] || notice="DONE $id by $me: $(_ledger_cut 60 "$title"). Read it: teamctl show $id --report"
  lead_id="$(team_identity "$TEAM" "$WOLFMUX_LEAD_ROLE")"
  if [ "$lead" != 1 ]; then
    _tasks_report_send "$me" "$lead_id" "Done: $title" "$notice" "$id" >/dev/null ||
      _tasks_report_send "$me" "$lead_id" "Done: $title" "DONE $id by $me. Read it: teamctl show $id --report" "$id" >/dev/null ||
      die "closed $id, but could not send the report message to $lead_id; tell the lead: teamctl send $WOLFMUX_LEAD_ROLE \"Done: $title\" --body-file ${report_path:-<file>}"
    say "sent: Done: $title -> $lead_id"
  fi
  [ -z "$report_path" ] || say "report: $report_path"
  if [ "$gated" = 1 ]; then say "review: $id"; else say "closed: $id"; fi
}

# _tasks_report_send <sender> <lead> <subject> <notice> <task-id>: the short Done notice as a
# message that replies to the task, announced, and then marked read for the lead at once: the
# notice says so, on both stores, and a lead that is compacted is not handed it again (its
# ledger names the report). Prints the message id.
_tasks_report_send() {
  local sender="$1" to="$2" id
  # Marked read before it is announced (native): the lead's hook judges the short form from the
  # store, and finds it read (lib/mail.sh _mail_done_notice_genuine). The item announced is the
  # one as written, still open, so mail_announce delivers it. On Beads bd's own hook delivers on
  # the create, and waits for this read (cmd_deliver).
  local item
  id="$(store_msg_create "$sender" "$to" "$3" "$4" "$5")" || return 1
  item="$(store_item_json "$id")"
  store_msg_read "$to" "$id" >/dev/null 2>&1 || true
  mail_announce create "$item" "$sender"
  printf '%s\n' "$id"
}

# teamctl blocked [<bead-id>] "<why>"
cmd_blocked() {
  local id="" why="" args=() role me title lead_id item lead=0 task_opt=""
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --task)
        [ "$#" -ge 2 ] || die_usage "--task needs a task id"
        task_opt="$2"
        shift
        ;;
      -*) die_usage "unknown option for blocked: $1" ;;
      *) args+=("$1") ;;
    esac
    shift
  done
  case "${#args[@]}" in
    1) why="${args[0]}" ;;
    2) id="${args[0]}" why="${args[1]}" ;;
    *) die_usage 'usage: teamctl blocked [--task <bead-id> | <bead-id>] "<why>"' ;;
  esac
  [ -n "$why" ] || die_usage 'usage: teamctl blocked [--task <bead-id> | <bead-id>] "<why>"'
  if [ -n "$task_opt" ]; then
    [ -z "$id" ] || [ "$id" = "$task_opt" ] || die_usage "give the task once: --task $task_opt or the id $id, not both"
    id="$task_opt"
  fi
  require_tools
  load_project
  store_backend_ready
  role="$(caller_role)"
  [ -n "$role" ] || die_usage "run 'teamctl blocked' from inside your own agent pane (TEAM_ROLE is unset)"
  me="$(team_identity "$TEAM" "$role")"
  if [ -n "$id" ]; then
    valid_bead_id "$id" || die_usage "invalid bead id '$id'"
  else
    id="$(_tasks_default_id "$me" blocked)" || exit $?
  fi
  if _tasks_lead_exempt "$role"; then lead=1; fi
  item="$(_tasks_own_item "$id" "$me" "$role" blocked "$lead")" || exit $?
  if declare -F review_refuse_if_waiting >/dev/null; then review_refuse_if_waiting "$id" blocked; fi
  title="$(printf '%s' "$item" | "$JQ_BIN" -r '.title // empty')"
  _tasks_block "$id" "$me" "$why" || die "could not mark $id blocked"
  lead_id="$(team_identity "$TEAM" "$WOLFMUX_LEAD_ROLE")"
  if [ "$lead" != 1 ]; then
    _tasks_reply "$me" "$lead_id" "Blocked: $title" "$why" "$id" || die "could not send the blocked message to $lead_id"
    say "sent: Blocked: $title -> $lead_id"
  fi
  say "blocked: $id"
}

# teamctl unblock [--task <id>|<id>] ["<why>" | --why-file <file>|-] [--if-mark <n>] [--via map] —
# t105: a blocked task goes back to in_progress, its assignee unchanged. Run by the task's assignee or
# by the lead; anyone else is refused (77). A task that is not blocked is refused (64) and left alone.
# The blocked clock stops by itself: the status trigger ends it when the status leaves blocked. The
# other side gets one message.
# t691: also run by the human in their own terminal, for any task of the project. They name the task
# and give a reason. --if-mark refuses (65) a task that was blocked again since that block event.
_tasks_unblock_usage='usage: teamctl unblock [--task <bead-id> | <bead-id>] ["<why>" | --why-file <file>|-] [--if-mark <n>]'

# _tasks_unblock_human_gate — dies (77) unless a person at their own terminal runs this. Always asked,
# unlike caller_no_role_proven, which skips the proof while no CTO and no delivery policy exists.
_tasks_unblock_human_gate() {
  declare -F operator_refuse_in_check >/dev/null && declare -F operator_is_human >/dev/null ||
    die "lib/operator.sh is not loaded, so the human cannot be told apart; nothing was changed" 77
  operator_refuse_in_check unblock
  operator_is_human ||
    die "'teamctl unblock' with no agent role is the human's, from their own terminal window, and this does not look like one: ${OPERATOR_WHY:-unknown}. An agent runs it from its own pane, as itself. Nothing was changed." 77
}

# _tasks_unblock_beads <id> <me> <why> <title> <assignee> <lead 0|1> — the Beads store has no
# transaction for this: status, note and message one after another, agents only
_tasks_unblock_beads() {
  local id="$1" me="$2" why="$3" title="$4" assignee="$5" lead="$6" to
  store_task_status "$id" in_progress || die "could not unblock $id"
  store_task_note "$id" "$me" "unblocked by $me${why:+: $why}" || true
  if [ "$lead" = 1 ]; then to="$assignee"; else to="$(team_identity "$TEAM" "$WOLFMUX_LEAD_ROLE")"; fi
  if [ -n "$to" ] && [ "$to" != "$me" ]; then
    _tasks_reply "$me" "$to" "Unblocked: $title" "${why:-$me unblocked $id}" "$id" || die "could not send the unblocked message to $to"
    say "sent: Unblocked: $title -> $to"
  fi
  say "unblocked: $id"
}

# _tasks_unblock_native <id> <me> <why> <title> <mark> <via> [<touch code>] — the store does all of it in one
# transaction; the notices follow the commit, so a failed one is a warning
_tasks_unblock_native() {
  local id="$1" me="$2" why="$3" title="$4" out rc=0 mid to
  out="$(store_task_unblock "$id" "$me" "$why" "$5" "$6" "${7:-}")" || rc=$?
  case "$rc" in
    0) ;;
    2) die_usage "could not unblock $id: the reason is too long (at most 65536 bytes) or --if-mark is not a block event" ;;
    5) die "$id is no longer blocked: nothing was changed" 64 ;;
    6) die "$id was blocked again since you looked: nothing was changed. Read the new reason first: teamctl show $id" 65 ;;
    *) die "could not unblock $id: the store refused the change, and nothing was changed" 1 ;;
  esac
  mail_announce update "$(store_item_json "$id")" "$me" || true
  [ -z "${MAIL_ANNOUNCE_ERR:-}" ] || warn "$id is unblocked, but its notice was not filed: $MAIL_ANNOUNCE_ERR"
  while read -r mid to; do
    [ -n "$mid" ] || continue
    mail_announce create "$(store_item_json "$mid")" "$me" </dev/null || true
    [ -z "${MAIL_ANNOUNCE_ERR:-}" ] || warn "$mid is stored for $to, but its notice was not filed: $MAIL_ANNOUNCE_ERR"
    say "sent: Unblocked: $title -> $to"
  done <<EOF
$out
EOF
  say "unblocked: $id"
}

cmd_unblock() {
  local id="" why="" args=() role me item lead=0 human=0 task_opt="" why_file="" mark="" via="" status assignee title json
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --task | --why-file | --if-mark | --via)
        [ "$#" -ge 2 ] && [ -n "$2" ] || die_usage "$1 needs a value. $_tasks_unblock_usage"
        case "$1" in
          --task) task_opt="$2" ;;
          --why-file) why_file="$2" ;;
          --if-mark) mark="$2" ;;
          --via) via="$2" ;;
        esac
        shift
        ;;
      -*) die_usage "unknown option for unblock: $1 (a reason that begins with '-' goes through --why-file)" ;;
      *) args+=("$1") ;;
    esac
    shift
  done
  case "$mark" in *[!0-9]*) die_usage "--if-mark takes the number of a block event" ;; esac
  case "$via" in "" | map) ;; *) die_usage "--via takes only: map" ;; esac
  caller_resolve
  role="$(caller_role)"
  if [ -z "$role" ]; then
    _tasks_unblock_human_gate
    human=1
  fi
  require_tools
  # the human may name a task of any team, so several teams are no reason to ask for --team
  if [ "$human" = 1 ]; then load_project any; else load_project; fi
  store_backend_ready
  if [ -n "$why_file" ]; then
    [ "${#args[@]}" -le 1 ] || die_usage "give the reason once: as text or with --why-file"
    [ "${#args[@]}" -eq 0 ] || id="${args[0]}"
  else
    case "${#args[@]}" in
      0) ;;
      1)
        # one word: a task id when it names one and --task was not given, else the note
        if [ -z "$task_opt" ] && valid_bead_id "${args[0]}" && store_item_json "${args[0]}" >/dev/null 2>&1; then
          id="${args[0]}"
        else
          why="${args[0]}"
        fi
        ;;
      2) id="${args[0]}" why="${args[1]}" ;;
      *) die_usage "$_tasks_unblock_usage" ;;
    esac
  fi
  if [ -n "$task_opt" ]; then
    [ -z "$id" ] || [ "$id" = "$task_opt" ] || die_usage "give the task once: --task $task_opt or the id $id, not both"
    id="$task_opt"
  fi
  [ -z "$id" ] || valid_bead_id "$id" || die_usage "invalid bead id '$id'"
  case "$why_file" in
    "") ;;
    -) why="$(/bin/cat)" || die "cannot read the reason from standard input" ;;
    *) why="$(/bin/cat -- "$why_file" 2>/dev/null)" || die_usage "cannot read --why-file: $why_file" ;;
  esac
  if [ "$human" = 1 ]; then
    [ "$(store_kind)" = native ] || die "this project keeps its tasks in Beads, where unblocking as the human is not available yet; ask the team's lead to unblock it. Nothing was changed." 64
    [ -n "$id" ] || die_usage 'name the task: teamctl unblock <id> "<why>"'
    [ -n "$(printf '%s' "$why" | tr -d '[:space:]')" ] || die_usage "give a reason, the agent gets it: teamctl unblock $id \"<why>\""
    me="${WOLFMUX_HUMAN:-human}"
    lead=1
  else
    me="$(team_identity "$TEAM" "$role")"
  fi
  if [ -z "$id" ]; then
    json="$(tasks_store_list "$me" blocked)" || die "could not read the store"
    case "$(printf '%s' "$json" | "$JQ_BIN" -r 'length' 2>/dev/null)" in
      1) id="$(printf '%s' "$json" | "$JQ_BIN" -r '.[0].id')" ;;
      0) die "no bead id given, and '$me' has no blocked task. Name one: teamctl unblock <id>" 64 ;;
      *) die "no bead id given, and '$me' has more than one blocked task: $(printf '%s' "$json" | "$JQ_BIN" -r '[.[].id] | join(" ")'). Name one of them." 64 ;;
    esac
  fi
  if [ "$human" != 1 ] && _tasks_lead_exempt "$role"; then lead=1; fi
  item="$(store_item_json "$id" 2>/dev/null)" || item=""
  [ -n "$item" ] || die "no such task: $id"
  [ "$(printf '%s' "$item" | "$JQ_BIN" -r '.issue_type // empty')" = task ] || die "$id is not a task; teamctl unblock takes a task id"
  assignee="$(printf '%s' "$item" | "$JQ_BIN" -r '.assignee // empty')"
  if [ "$lead" != 1 ] && [ "$assignee" != "$me" ]; then
    die "$id is assigned to ${assignee:-nobody}, not to you ($me); only its assignee or the lead runs teamctl unblock on it" 77
  fi
  status="$(printf '%s' "$item" | "$JQ_BIN" -r '.status // empty')"
  [ "$status" = blocked ] || die "$id is $status, not blocked: nothing to unblock" 64
  title="$(printf '%s' "$item" | "$JQ_BIN" -r '.title // empty')"
  if [ "$(store_kind)" = native ]; then
    _tasks_unblock_native "$id" "$me" "$why" "$title" "$mark" "$via"
  else
    [ -z "$mark" ] || die_usage "--if-mark needs the native store (teamctl store native)"
    _tasks_unblock_beads "$id" "$me" "$why" "$title" "$assignee" "$lead"
  fi
}

# _tasks_default_open_id <identity> — that identity's only open task, when no bead id was
# given on the command line (teamctl claim).
_tasks_default_open_id() {
  local me="$1" json count
  json="$(tasks_store_list "$me" open)" || die "could not read the store"
  count="$(printf '%s' "$json" | "$JQ_BIN" -r 'length' 2>/dev/null)"
  case "$count" in
    1) printf '%s' "$json" | "$JQ_BIN" -r '.[0].id' ;;
    0) die "no bead id given, and '$me' has no open task. Name one: teamctl claim <id>" 64 ;;
    *) die "no bead id given, and '$me' has more than one open task: $(printf '%s' "$json" | "$JQ_BIN" -r '[.[].id] | join(" ")'). Name one of them." 64 ;;
  esac
}

# teamctl claim [<id>] — default: the caller's only open task. Refuses one with unclosed
# blockers, naming them; prints the task's title and body so the agent has it this turn.
cmd_claim() {
  local id="${1:-}" role me item blocked_by title desc
  require_tools
  load_project
  store_backend_ready
  role="$(caller_role)"
  [ -n "$role" ] || die_usage "run 'teamctl claim' from inside your own agent pane (TEAM_ROLE is unset)"
  me="${BEADS_ACTOR:-$(team_identity "$TEAM" "$role")}"
  if [ -n "$id" ]; then
    valid_bead_id "$id" || die_usage "invalid bead id '$id'"
  else
    id="$(_tasks_default_open_id "$me")" || exit $?
  fi
  item="$(store_item_json "$id")" || die "no such task: $id"
  # t83: a message is not a task, and claiming one printed its body (bd accepts --claim on any
  # bead); the native store refused it already (store.sh, task ids only)
  [ "$(printf '%s' "$item" | "$JQ_BIN" -r '.issue_type // "task"')" != message ] ||
    die "$id is a message, not a task: nothing to claim (read your own with teamctl mail)"
  blocked_by="$(printf '%s' "$item" | "$JQ_BIN" -r '[.blocked_by[]?] | join(", ")' 2>/dev/null)"
  [ -z "$blocked_by" ] || die "$id is waiting on unclosed blockers: $blocked_by"
  _tasks_check_security_worker "$role" "$item"
  if ! store_task_claim "$id" "$me"; then
    if [ "$(printf '%s' "$item" | "$JQ_BIN" -r '.status // empty')" = blocked ]; then
      die "$id is blocked, so it cannot be claimed. Clear the flag first: teamctl unblock $id"
    fi
    die "could not claim $id (already claimed by someone else, or not open)"
  fi
  mail_announce update "$(store_item_json "$id")" "$me"
  title="$(printf '%s' "$item" | "$JQ_BIN" -r '.title // empty')"
  desc="$(printf '%s' "$item" | "$JQ_BIN" -r '.description // empty')"
  say "claimed: $id $title"
  [ -z "$desc" ] || say "$desc"
  if declare -F contract_print >/dev/null; then contract_print "$id"; fi
  if declare -F fresh_after_claim >/dev/null; then fresh_after_claim "$role" "$id"; fi
}

# _tasks_table <rows-json> — id, status (a task waiting on unclosed blockers shows as
# "waiting" instead of its own status, so it is never mistaken for ready work),
# priority, assignee, blocked-by, title.
_tasks_table() {
  local rows="${1:-[]}" count
  count="$(printf '%s' "$rows" | "$JQ_BIN" -r 'length' 2>/dev/null)"
  case "$count" in '' | *[!0-9]*) count=0 ;; esac
  if [ "$count" -eq 0 ]; then
    say "no tasks"
    return 0
  fi
  printf '%s' "$rows" | "$JQ_BIN" -r '
    .[] | [.id, (if ((.blocked_by // []) | length) > 0 then "waiting" else .status end),
           ("P" + (.priority | tostring)), .assignee, ((.blocked_by // []) | join(",")), .title] | @tsv' \
    | while IFS=$'\t' read -r tid status prio assignee blockers title; do
      printf '%-10s %-11s %-3s %-18s %-14s %s\n' "$tid" "$status" "$prio" "$assignee" "${blockers:--}" "$title"
    done
}

# teamctl tasks [<role>|--all] [--status <list>] [--json] — default: the caller's own team,
# not closed. <role>: just that role (bare = this team, team.role = another). --all: every
# team this project's store knows about.
cmd_tasks() {
  local target="" all=0 statuses="" asjson=0 identity="" rows
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --all) all=1 ;;
      --status)
        [ "$#" -ge 2 ] || die_usage "--status needs a list"
        statuses="$2"
        shift
        ;;
      --json) asjson=1 ;;
      -*) die_usage "unknown option for tasks: $1" ;;
      *) target="$1" ;;
    esac
    shift
  done
  [ -z "$target" ] || [ "$all" -eq 0 ] || die_usage "usage: teamctl tasks [<role>|--all] [--status <list>] [--json]"
  require_tools
  load_project_for "$target"
  if [ -z "$statuses" ]; then
    # release 2: a task waiting in review is not closed (only the native store has that status)
    statuses="open,in_progress,blocked"
    if [ "$(store_kind)" = native ]; then statuses="$statuses,review"; fi
  fi
  if [ -n "$target" ]; then
    case "$target" in
      *.*)
        identity_split "$target"
        valid_team_name "$ID_TEAM" || die_usage "$(team_name_error "$ID_TEAM")"
        known_role_name "$ID_ROLE" || die_usage "invalid role '$target'"
        identity="$(team_identity "$ID_TEAM" "$ID_ROLE")"
        ;;
      *)
        known_role_name "$target" || die_usage "invalid role '$target'"
        identity="$(team_identity "$TEAM" "$target")"
        ;;
    esac
    rows="$(store_tasks_json "$identity" "$statuses")" || die "could not read the store"
  else
    rows="$(store_tasks_json "" "$statuses")" || die "could not read the store"
    if [ "$all" -eq 0 ]; then
      rows="$(printf '%s' "$rows" | "$JQ_BIN" -c --arg t "$TEAM" --arg d "$WOLFMUX_DEFAULT_TEAM" '
        [.[] | select(
          (($t == $d) and ((.assignee | test("\\.")) | not)) or
          (($t != $d) and (.assignee | startswith($t + ".")))
        )]')"
    fi
  fi
  if [ "$asjson" -eq 1 ]; then
    printf '%s\n' "${rows:-[]}"
    return 0
  fi
  _tasks_table "$rows"
}

# _show_render_task <item-json> — plain-text view: heading, waiting-on, body, notes.
_show_render_task() {
  local item="$1" id title status prio assignee desc notes blocked class review_of
  id="$(printf '%s' "$item" | "$JQ_BIN" -r '.id')"
  title="$(printf '%s' "$item" | "$JQ_BIN" -r '.title')"
  status="$(printf '%s' "$item" | "$JQ_BIN" -r '.status')"
  prio="$(printf '%s' "$item" | "$JQ_BIN" -r '.priority')"
  assignee="$(printf '%s' "$item" | "$JQ_BIN" -r '.assignee')"
  desc="$(printf '%s' "$item" | "$JQ_BIN" -r '.description // ""')"
  notes="$(printf '%s' "$item" | "$JQ_BIN" -r '.notes // ""')"
  blocked="$(printf '%s' "$item" | "$JQ_BIN" -r '[.blocked_by[]?] | join(", ")')"
  class="$(printf '%s' "$item" | "$JQ_BIN" -r '.class // empty')"
  review_of="$(printf '%s' "$item" | "$JQ_BIN" -r '.review_of // empty')"
  say "$id  P$prio  $status  $assignee  $title"
  [ -z "$class" ] || say "class: $class"
  [ -z "$review_of" ] || say "reviews: $review_of"
  [ -z "$blocked" ] || say "waiting on: $blocked"
  [ -z "$desc" ] || {
    say ""
    say "$desc"
  }
  [ -z "$notes" ] || {
    say ""
    say "notes:"
    say "$notes"
  }
}

# teamctl show <id> [--json] — one task (body, notes, blockers), or one message with its thread.
cmd_show() {
  local id="" asjson=0 report=0 item type thread path
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --json) asjson=1 ;;
      --report) report=1 ;;
      -*) die_usage "unknown option for show: $1" ;;
      *) id="$1" ;;
    esac
    shift
  done
  [ -n "$id" ] && valid_bead_id "$id" || die_usage "usage: teamctl show <id> [--json | --report]"
  [ "$asjson" -eq 0 ] || [ "$report" -eq 0 ] || die_usage "usage: teamctl show <id> [--json | --report]"
  require_tools
  load_project
  if [ "$report" -eq 1 ]; then
    # the stored report as it was written, every character (ADR-0040); no store read needed
    path="$(ledger_report_path "$id")"
    if [ ! -r "$path" ]; then
      # written outside the reports directory: the place done noted on the task
      item="$(store_item_json "$id" 2>/dev/null)" || item=""
      path="$(ledger_report_noted "$item")"
      [ -n "$path" ] || die "no report for $id: only a task closed by teamctl done has one (looked in $(short_path "$(ledger_reports_dir)"))"
      [ -r "$path" ] || die "the report for $id was written to $path, which cannot be read now"
    fi
    /bin/cat "$path"
    return 0
  fi
  item="$(store_item_json "$id")" || die "no such id: $id"
  type="$(printf '%s' "$item" | "$JQ_BIN" -r '.issue_type // "task"')"
  if [ "$type" = "message" ]; then
    thread="$(store_thread_json "$id" 2>/dev/null)"
    [ -n "$thread" ] || thread="$(printf '%s' "$item" | "$JQ_BIN" -c '[.]')"
    # t83: a message is private to the parties of its thread (lib/mailwait.sh); tasks stay open
    # to the whole team, as teamctl tasks shows them
    mail_thread_gate show "$(printf '%s' "$item" | "$JQ_BIN" -r '.id // empty')" "$thread"
    thread="$MAIL_THREAD_SHOWN"
    if [ "$asjson" -eq 1 ]; then
      printf '%s\n' "$thread"
      return 0
    fi
    printf '%s' "$thread" | "$JQ_BIN" -c '.[]' | while IFS= read -r m; do
      [ -n "$m" ] || continue
      say "$(_mail_render_bead "$m")"
      say ""
    done
    _show_mark_shown "$item" "$id"
    return 0
  fi
  if [ "$asjson" -eq 1 ]; then
    printf '%s\n' "$item"
    return 0
  fi
  _show_render_task "$item"
  if declare -F contract_print >/dev/null; then contract_print "$id"; fi
  _show_report_lines "$id" "$item"
  _show_mark_shown "$item" "$id"
}

# _show_report_lines <task-id> <item-json>: where its report is, when it has one, and its earlier ones
_show_report_lines() {
  local path older
  path="$(ledger_report_path "$1")"
  [ -e "$path" ] || path="$(ledger_report_noted "$2")"
  [ -n "$path" ] && [ -e "$path" ] || return 0
  say ""
  say "report: $path   (teamctl show $1 --report)"
  older="$(ledger_report_older "$1")"
  [ -z "$older" ] || say "earlier reports: $(printf '%s\n' "$older" | tr '\n' ' ')"
}

# _show_mark_shown <item-json> <id> — D7: whatever shows an item to its addressee marks it
# delivered (lib/mail.sh mail_item_shown; a no-op before that function exists).
_show_mark_shown() {
  local me
  # t83: the proven caller, not BEADS_ACTOR (anybody can set it and mark another agent's item shown)
  caller_resolve
  [ -n "$CALLER_ROLE" ] && [ -z "$CALLER_NOT_HERE" ] || return 0
  me="$(team_identity "${CALLER_TEAM:-$WOLFMUX_DEFAULT_TEAM}" "$CALLER_ROLE")"
  [ "$(printf '%s' "$1" | "$JQ_BIN" -r '.assignee // ""')" = "$me" ] || return 0
  declare -F mail_item_shown >/dev/null 2>&1 || return 0
  mail_item_shown "$(caller_role)" "$me" "$2" || true
}

# teamctl note <id> "<text>" — a durable note on a task. Notifies nobody.
cmd_note() {
  local id="" text="" args=() me title
  for a in "$@"; do args+=("$a"); done
  case "${#args[@]}" in
    2) id="${args[0]}" text="${args[1]}" ;;
    *) die_usage 'usage: teamctl note <id> "<text>"' ;;
  esac
  valid_bead_id "$id" || die_usage "invalid bead id '$id'"
  [ -n "$text" ] || die_usage 'usage: teamctl note <id> "<text>"'
  require_tools
  load_project
  me="${BEADS_ACTOR:-$(caller_role)}"
  title="$(tasks_store_title "$id")"
  [ -n "$title" ] || die "no such task: $id"
  store_task_note "$id" "$me" "$text" || die "could not add the note"
  say "noted: $id"
}

# teamctl reopen <id> "<why>" — the lead sends a closed task back: open, the reason noted,
# the assignee told (mail_announce treats this as an update).
cmd_reopen() {
  local id="" why="" args=() me title rounds=""
  # --rounds <n> (release 2): raise the task's round cap as it is sent back (lib/review.sh)
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --rounds)
        [ "$#" -ge 2 ] || die_usage "--rounds needs a number"
        rounds="$2"
        shift
        ;;
      --rounds=*) rounds="${1#--rounds=}" ;;
      *) args+=("$1") ;;
    esac
    shift
  done
  case "${#args[@]}" in
    2) id="${args[0]}" why="${args[1]}" ;;
    *) die_usage 'usage: teamctl reopen <id> "<why>"' ;;
  esac
  valid_bead_id "$id" || die_usage "invalid bead id '$id'"
  [ -n "$why" ] || die_usage 'usage: teamctl reopen <id> "<why>"'
  require_tools
  load_project
  require_manager reopen
  me="$(_tasks_manager_actor)"
  title="$(tasks_store_title "$id")"
  [ -n "$title" ] || die "no such task: $id"
  if declare -F review_applies >/dev/null && review_applies "$id"; then
    # review_reopen writes the note and tells the assignee itself
    review_reopen "$id" "$why" "$me" "$rounds"
  else
    [ -z "$rounds" ] || die_usage "--rounds needs policy review-gate on (teamctl policy review-gate on)"
    store_task_status "$id" open || die "could not reopen $id"
    store_task_note "$id" "$me" "reopened: $why" || true
    mail_announce update "$(store_item_json "$id")" "$me"
  fi
  say "reopened: $id"
}

# teamctl close <id> -r "<reason>" [--failed] — the lead closes or rejects any task of its team.
cmd_close() {
  local id="" reason="" failed="" positional=() me item
  while [ "$#" -gt 0 ]; do
    case "$1" in
      -r)
        [ "$#" -ge 2 ] || die_usage '-r needs a reason'
        reason="$2"
        shift
        ;;
      --failed) failed="failed" ;;
      -*) die_usage "unknown option for close: $1" ;;
      *) positional+=("$1") ;;
    esac
    shift
  done
  id="${positional[0]:-}"
  valid_bead_id "$id" || die_usage 'usage: teamctl close <id> -r "<reason>" [--failed]'
  [ -n "$reason" ] || die_usage 'usage: teamctl close <id> -r "<reason>" [--failed]'
  require_tools
  load_project
  require_manager close
  me="$(_tasks_manager_actor)"
  item="$(store_item_json "$id")" || die "no such task: $id"
  [ -n "$item" ] || die "no such task: $id"
  if [ -z "$failed" ] && printf '%s' "$item" | "$JQ_BIN" -e '.class == "security"' >/dev/null; then
    if printf '%s' "$item" | "$JQ_BIN" -e '.opus_review_required' >/dev/null; then
      die "$id requires an independent Opus review. Submit it with teamctl done, then use teamctl accept after its linked review is accepted." 77
    fi
    die "$id is security work. Have the authorized assignee submit it with teamctl done, or close it with --failed." 77
  fi
  _tasks_close "$id" "$reason" "$me" "$failed" force || {
    case "$?" in
      8) declare -F review_close_refused >/dev/null && review_close_refused "$id"; die "$id is in review: accept it, accept --override, or reopen it" 77 ;;
      9) die "$id requires an independent Opus review. Submit it with teamctl done, then use teamctl accept after its linked review is accepted. Use --failed to reject unfinished work." 77 ;;
    esac
    die "could not close $id"
  }
  say "closed: $id"
}

# --- the Stop hook: nobody stops with work forgotten ------------------------------------

# _tasks_forget_closed <dir> <json> — a marker whose task is no longer in the open/in_progress
# list (closed, or moved off this agent) is deleted, so the same id reminds again if reopened.
_tasks_forget_closed() {
  local dir="$1" json="$2" f id
  for f in "$dir"/reminded-*; do
    [ -e "$f" ] || continue
    id="${f##*/reminded-}"
    if ! printf '%s' "$json" | "$JQ_BIN" -e --arg id "$id" 'any(.[]; .id == $id)' >/dev/null 2>&1; then
      /bin/rm -f "$f"
    fi
  done
}

# tasks_hook <Event> — Stop only: an in_progress task under this agent's name is reminded
# once (teamctl done / teamctl blocked); failing that, an open, unclaimed one is pointed out
# once. The lead's turn ends all the time, so it is never reminded of anything here.
tasks_hook() {
  [ "$1" = "Stop" ] || return 0
  [ -z "${STOPGATE_SPOKE:-}" ] || return 0 # release 4: the stop gate already answered this Stop
  [ "$HOOK_ROLE" != "$WOLFMUX_LEAD_ROLE" ] || return 0
  [ "$(hook_input .stop_hook_active)" != "true" ] || return 0
  local me="${BEADS_ACTOR:-$HOOK_ROLE}" json dir id title marker
  json="$(_tasks_hook_list "$me" open,in_progress)" || return 0
  printf '%s' "$json" | "$JQ_BIN" -e 'type == "array"' >/dev/null 2>&1 || return 0
  dir="$HOOK_RUN/tasks"
  /bin/mkdir -p "$dir" 2>/dev/null || return 0
  _tasks_forget_closed "$dir" "$json"

  id="$(printf '%s' "$json" | "$JQ_BIN" -r '[.[] | select(.status == "in_progress")][0].id // empty')"
  if [ -n "$id" ] && valid_bead_id "$id"; then
    marker="$dir/reminded-$id"
    if [ ! -e "$marker" ]; then
      title="$(_hook_title "$(printf '%s' "$json" | "$JQ_BIN" -r --arg id "$id" '[.[] | select(.id == $id)][0].title')")"
      : >"$marker" 2>/dev/null || true
      hook_context "[wolfmux] You are stopping while $id \"$title\" is in progress under your name. Finished: teamctl done \"<summary>\" --tests \"<command: result>\". Waiting or stuck: teamctl blocked \"<why>\". Already reported or deliberately waiting for an answer: ignore this and stop."
    fi
    return 0
  fi

  id="$(printf '%s' "$json" | "$JQ_BIN" -r '[.[] | select(.status == "open")][0].id // empty')"
  [ -n "$id" ] && valid_bead_id "$id" || return 0
  marker="$dir/reminded-$id"
  [ -e "$marker" ] && return 0
  title="$(_hook_title "$(printf '%s' "$json" | "$JQ_BIN" -r --arg id "$id" '[.[] | select(.id == $id)][0].title')")"
  : >"$marker" 2>/dev/null || true
  hook_context "[wolfmux] $id \"$title\" is assigned to you and not started. Claim it and start: teamctl claim $id   (the body is in its inbox: teamctl mail)"
}

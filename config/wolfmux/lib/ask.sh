# lib/ask.sh — `teamctl ask`: questions with durable answers (release 3, task C).
# A question is a normal message plus the store's ask row. A reply from the asked recipient to
# the asker answers it (store trigger). Nothing here waits for an answer or for a clock.

_ASK_USAGE='usage: teamctl ask <role>|<team>.<role> "<question>" [--card-file <json-path> | --default "<fallback>" --within <minutes>] [--task <id>]'

# _ask_minutes <value> — 0 for a canonical whole number of minutes, 1 to 10080
_ask_minutes() {
  case "$1" in "" | 0* | *[!0123456789]*) return 1 ;; esac
  [ "${#1}" -le 5 ] && [ "$1" -le 10080 ]
}

# _ask_enabled — questions are on for the loaded team (native store and policy clocks on)
_ask_enabled() {
  if declare -F clock_enabled >/dev/null; then
    clock_enabled
    return
  fi
  [ "$(store_kind)" = native ] && [ "$(policy_get clocks)" = on ]
}

# _ask_self — sets ASK_SELF and ASK_TEAM to the proven caller. Call after load_project, in
# this shell.
_ask_self() {
  caller_require_proven
  if [ -n "$CALLER_ROLE" ]; then
    ASK_TEAM="${CALLER_TEAM:-$TEAM}"
    ASK_SELF="$(team_identity "$ASK_TEAM" "$CALLER_ROLE")"
  else
    ASK_TEAM="$TEAM"
    ASK_SELF="$WOLFMUX_HUMAN"
  fi
}

_ask_withdraw() {
  [ "$#" -eq 2 ] || die_usage 'usage: teamctl ask --withdraw <m-id> "<reason>"'
  local id="$1" reason="$2" rc=0 closed_ids closed_id
  _store_native_num m "$id" >/dev/null || die_usage 'Give the question message ID (m followed by digits).'
  [[ "$reason" = *[![:space:]]* ]] || die_usage 'Give a reason for withdrawing the question.'
  require_tools
  load_project
  _ask_self
  [ "$(store_kind)" = native ] || die "teamctl ask needs the native store: teamctl store native --migrate" 78
  store_backend_ready
  closed_ids="$(store_ask_withdraw "$id" "$ASK_SELF" "$reason")" || rc=$?
  case "$rc" in
    0)
      while IFS= read -r closed_id; do
        mail_announce close "$(store_item_json "$closed_id" 2>/dev/null)" "$ASK_SELF" >/dev/null || true
      done <<< "$closed_ids"
      say "Withdrew question $id."
      ;;
    5) die "No such question: $id." 5 ;;
    3) die "Question $id is already closed." 3 ;;
    4) die "Only the asker can withdraw question $id." 77 ;;
    *) die "Could not withdraw question $id." "$rc" ;;
  esac
}

# teamctl ask <to> "<question>" [--card-file <file> | --default "<fallback>" --within <minutes>] [--task <id>]
# With a default it is a propose-tier question, without one a human-tier question.
cmd_ask() {
  if [ "${1:-}" = --withdraw ]; then
    shift
    _ask_withdraw "$@"
    return
  fi
  local word="" question="" fallback="" within="" task="" has_default=0 has_within=0 has_task=0
  local n=0 target to_team to_role to item tier=human id asked_role card_file="" has_card=0
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --default)
        [ "$#" -ge 2 ] && [ "$has_default" -eq 0 ] || die_usage "$_ASK_USAGE"
        fallback="$2" has_default=1
        shift
        ;;
      --within)
        [ "$#" -ge 2 ] && [ "$has_within" -eq 0 ] || die_usage "$_ASK_USAGE"
        within="$2" has_within=1
        shift
        ;;
      --task)
        [ "$#" -ge 2 ] && [ "$has_task" -eq 0 ] || die_usage "$_ASK_USAGE"
        task="$2" has_task=1
        shift
        ;;
      --card-file)
        [ "$#" -ge 2 ] && [ "$has_card" -eq 0 ] && [ -n "$2" ] || die_usage "$_ASK_USAGE"
        card_file="$2" has_card=1
        shift
        ;;
      -*) die_usage "unknown option for ask: $1" ;;
      *)
        n=$((n + 1))
        case "$n" in
          1) word="$1" ;;
          2) question="$1" ;;
          *) die_usage "$_ASK_USAGE" ;;
        esac
        ;;
    esac
    shift
  done
  [ -n "$word" ] && [ -n "$question" ] || die_usage "$_ASK_USAGE"
  if [ "$has_card" -eq 1 ] && { [ "$has_default" -eq 1 ] || [ "$has_within" -eq 1 ]; }; then
    die_usage "put deadline_at and fallback in the card"
  fi
  [ "$has_default" -eq "$has_within" ] || die_usage "--default and --within go together. $_ASK_USAGE"
  if [ "$has_default" -eq 1 ]; then
    [ -n "$fallback" ] || die_usage "--default needs the fallback text"
    _ask_minutes "$within" || die_usage "--within takes whole minutes from 1 to 10080"
    tier=propose
  fi
  if [ "$has_task" -eq 1 ]; then
    case "$task" in t[0123456789]*) ;; *) die "no such task: $task" 1 ;; esac
    valid_bead_id "$task" || die "no such task: $task" 1
  fi

  require_tools
  load_project_for "$word"
  [ "$(store_kind)" = native ] || die "teamctl ask needs the native store: teamctl store native --migrate" 78
  store_backend_ready
  _ask_self
  # The asker's own team decides, whatever team the question goes to.
  (team_paths "$ASK_TEAM" && _ask_enabled) ||
    die "teamctl ask is off for team $ASK_TEAM: teamctl policy clocks on" 78

  target="$(team_paths "$ASK_TEAM" && _mail_send_target "$word" &&
    printf '%s %s\n' "$MAIL_SEND_TEAM" "$MAIL_SEND_ROLE")" || exit $?
  to_team="${target%% *}" to_role="${target#* }"
  to="$WOLFMUX_HUMAN"
  [ "$to_role" = "$WOLFMUX_HUMAN" ] || to="$(team_identity "$to_team" "$to_role")"
  [ "$to" != "$ASK_SELF" ] || die_usage "you cannot ask yourself"

  if [ -n "$task" ]; then
    item="$(store_item_json "$task")" || die "no such task: $task" 1
    printf '%s' "$item" | "$JQ_BIN" -e '.issue_type != "message"' >/dev/null 2>&1 || die "no such task: $task" 1
    if [ "$tier" = propose ] && [ "$ASK_SELF" != "$WOLFMUX_HUMAN" ] &&
      [ "$(printf '%s' "$item" | "$JQ_BIN" -r '.authority // ""')" = human ]; then
      die "task $task needs a human decision: ask without --default" 77
    fi
  fi

  id="$(store_ask_create "$ASK_SELF" "$to" "$question" "$tier" "$fallback" "$within" "$task" "$card_file")" || exit $?
  # Asked of a lead, held by its front door (ADR-0043 step 4 point 10): that lead may answer too.
  case "$word" in *.*) identity_split "$word" && asked_role="$ID_ROLE" ;; *) asked_role="$word" ;; esac
  if [ "$asked_role" = "$WOLFMUX_LEAD_ROLE" ] && [ "$to_role" != "$WOLFMUX_LEAD_ROLE" ]; then
    store_ask_front_mark "$id" "$(team_identity "$to_team" "$WOLFMUX_LEAD_ROLE")" ||
      printf 'teamctl: %s went to %s, but its lead could not be recorded as one who may answer it\n' "$id" "$to" >&2
  fi
  # The question is stored; a notice that fails must not read as "not filed".
  mail_announce create "$(store_item_json "$id")" "$ASK_SELF" >/dev/null || true
  say "$id"
}

# ask_render_footer <message-json> — what the reader of a question can do, or how it ended.
# Returns 1 and prints nothing for a message that is no question.
ask_render_footer() {
  local fields id state tier task due answer at asker recipient fallback reason
  # one field per line: none of these can hold a newline (the default text is read on its own)
  fields="$(printf '%s' "$1" | "$JQ_BIN" -r 'select(.ask != null) | [.id, .ask.state, .ask.tier,
    .ask.task, .ask.due_at, .ask.answer, (.ask.withdrawal.at // .ask.defaulted_at), .created_by, .assignee]
    | .[] | (. // "") | tostring | gsub("[[:cntrl:]]"; " ")' 2>/dev/null)" || return 1
  [ -n "$fields" ] || return 1
  {
    IFS= read -r id
    IFS= read -r state
    IFS= read -r tier
    IFS= read -r task
    IFS= read -r due
    IFS= read -r answer
    IFS= read -r at
    IFS= read -r asker
    IFS= read -r recipient || true
  } <<ASKFIELDS
$fields
ASKFIELDS
  fallback="$(_mail_sanitize_body "$(printf '%s' "$1" | "$JQ_BIN" -r '.ask.default // ""')" "$id")"
  case "$state" in
    open)
      printf 'Question %s%s: ' "$id" "${task:+ (task $task)}"
      if [ "$tier" = human ]; then
        printf 'needs a human decision, no default.\n'
      else
        printf 'answer by %s, else this default applies:\n%s\n' "$due" "$fallback"
      fi
      # A bare name means the replier's own team: name the first team when the two differ.
      case "$asker" in
        "$WOLFMUX_HUMAN" | *.*) ;;
        *) case "$recipient" in *.*) asker="$WOLFMUX_DEFAULT_TEAM.$asker" ;; esac ;;
      esac
      printf 'Marked read. Answer: teamctl send %s "Answer" "<answer>" --re %s' "$asker" "$id"
      ;;
    answered) printf 'Question %s: answered in %s.' "$id" "$answer" ;;
    defaulted) printf 'Question %s: no answer in time; default applied at %s:\n%s' "$id" "$at" "$fallback" ;;
    withdrawn)
      if [ -n "$at" ]; then
        printf 'Question %s: withdrawn by %s at %s.' "$id" "$asker" "$at"
        reason="$(printf '%s' "$1" | "$JQ_BIN" -r '(.ask.withdrawal.reason // "") | gsub("[\u0080-\u009f]"; "")')"
        reason="$(_mail_sanitize_body "$reason" "$id")"
        if [ -n "$reason" ]; then printf '\n%s' "$reason"; fi
      else
        printf 'Question %s: withdrawn by the asker.' "$id"
      fi
      ;;
    *) return 1 ;;
  esac
}

# ask_reply_guard <reply-to> <sender> <all-flag> — before `send --re` writes: a reply to a
# question counts as an answer, so its sender must be the proven caller. Other mail passes.
ask_reply_guard() {
  local re="$1" sender="$2" all="$3"
  case "$re" in m[0123456789]*) ;; *) return 0 ;; esac
  [ "$(store_kind)" = native ] || return 0
  store_item_json "$re" 2>/dev/null | "$JQ_BIN" -e '.ask != null' >/dev/null 2>&1 || return 0
  [ "$all" != 1 ] || die_usage "$re is a question: answer the asker alone, not --all"
  _ask_self
  [ "$sender" = "$ASK_SELF" ] ||
    die "$re is a question: this reply claims to be from $sender but the caller is $ASK_SELF" 77
}

# ask_lead_answer <re-id> <sender> <reply-id> — after a reply is stored: when <re-id> is a question
# its front door received in <sender>'s place (the lead it was asked of), the reply answers it,
# as the front door's would (the store's trigger takes the recipient's reply only). Anyone else's
# reply stays an ordinary message. Says nothing, always 0.
ask_lead_answer() {
  case "$1" in m[0123456789]*) ;; *) return 0 ;; esac
  [ "$(store_kind)" = native ] || return 0
  store_ask_lead_answer "$1" "$2" "$3" >/dev/null 2>&1 || true
  return 0
}

# ask_clock_candidates_json — the question clocks of the loaded team. A question belongs to its
# asker's team; one the human asked belongs to the recipient's. Non-zero when the store fails.
ask_clock_candidates_json() {
  local asks human_min=""
  asks="$(store_asks_json open 2>/dev/null)" || return 1
  if declare -F clock_minutes >/dev/null; then
    human_min="$(clock_minutes question "")" || human_min=""
    human_min="${human_min%% *}"
  else
    human_min="${WOLFMUX_CLOCK_HUMAN_REMIND:-}"
  fi
  _ask_minutes "$human_min" || human_min=30
  printf '%s' "$asks" | "$JQ_BIN" -c --arg team "$TEAM" --arg first "$WOLFMUX_DEFAULT_TEAM" \
    --arg human "$WOLFMUX_HUMAN" --argjson hm "$human_min" '
    def ours: if contains(":") or . == $human then false
      elif contains(".") then startswith($team + ".")
      else $team == $first end;
    [ .[] | select((if .asker == $human then .recipient else .asker end) | ours)
      | {kind: "question", ref: .id, owner: .recipient, up: "", started_at: .created_at,
         remind: (if .tier == "human" then $hm else .within end), escalate: null} ]'
}

# ask_task_pending <t-id> <asker-identity> — 0 when that asker has an unanswered question linked
# to that task. Says nothing.
ask_task_pending() {
  local asks
  [ "$(store_kind)" = native ] || return 1
  asks="$(store_asks_json open "$2" 2>/dev/null)" || return 1
  printf '%s' "$asks" | "$JQ_BIN" -e --arg t "$1" --arg a "$2" \
    'any(.[]; .asker == $a and .task == $t)' >/dev/null 2>&1
}

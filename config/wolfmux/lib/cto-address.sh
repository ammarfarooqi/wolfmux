#!/bin/bash
# cto-address.sh — release 5, task C: addresses and powers across projects.
#
#   <project>:<team>.<role>   an agent in another project (project = the registry's short name)
#   cto, cto.<role>           the CTO lead / a CTO teammate, from inside a granted project
#
# Only the CTO team writes into another project. Any agent of a granted project may write UP to
# `cto` (that is how a lead reports). A cross-project write switches the loaded project in this
# process (cto_enter / cto_leave), not through a subprocess, so the caller's proven identity
# (CALLER_*, resolved before the switch) is kept (planner's call 5).
#
# Sender names: in a managed store `cto` (the CTO lead) and `cto.<role>` (a teammate); in the
# CTO home store `<project>:<team>.<role>` (planner's call 6).
#
# Off by default: without a CTO (no $WOLFMUX_DATA/cto/team.json, task A's cto_exists) every
# public function returns 1, prints nothing and writes nothing. Native store only: a Beads
# project is refused with one line (exit 78).
#
# Needs: task A (cto_exists cto_home cto_is_home cto_granted_root cto_project_root
# cto_project_name cto_projects_tsv), task B (cto_caller_in_cto_team cto_session), and the
# loaded modules common, registry, policy, store; mail_announce (mail.sh) when present.

# _cto_on — a CTO exists on this machine (and task A's library is loaded)
_cto_on() {
  type cto_exists >/dev/null 2>&1 || return 1
  cto_exists
}

# _cto_valid_project <name> — a registry short name: [A-Za-z0-9._-]{1,64}, no dot first
_cto_valid_project() {
  case "$1" in
    "" | .* | *[!${_WM_LOWER}${_WM_UPPER}${_WM_DIGITS}._-]*) return 1 ;;
    cto) return 1 ;; # reserved: the CTO team's own name (security fix 10)
  esac
  [ "${#1}" -le 64 ]
}

# _cto_parse_addr <word> — "<project>:<team>.<role>" into CTO_A_PROJECT CTO_A_TEAM CTO_A_ROLE
_cto_parse_addr() {
  local w="$1" rest
  CTO_A_PROJECT="" CTO_A_TEAM="" CTO_A_ROLE=""
  case "$w" in *:*) ;; *) return 1 ;; esac
  CTO_A_PROJECT="${w%%:*}"
  rest="${w#*:}"
  _cto_valid_project "$CTO_A_PROJECT" || return 1
  case "$rest" in *.*) ;; *) return 1 ;; esac
  CTO_A_TEAM="${rest%%.*}"
  CTO_A_ROLE="${rest#*.}"
  valid_team_name "$CTO_A_TEAM" || return 1
  known_role_name "$CTO_A_ROLE" || return 1
}

# _cto_up_role <word> — "cto" -> lead, "cto.<role>" -> <role>; 1 for anything else
_cto_up_role() {
  case "$1" in
    cto) printf '%s\n' "$WOLFMUX_LEAD_ROLE" ;;
    cto.*) known_role_name "${1#cto.}" || return 1; printf '%s\n' "${1#cto.}" ;;
    *) return 1 ;;
  esac
}

# _cto_here_root — the loaded project's root, or the one this command runs in (P9 runs before
# load_project)
_cto_here_root() {
  if [ -n "${ROOT:-}" ]; then printf '%s\n' "$ROOT"; else resolve_root; fi
}

# _cto_beads_line <name>
_cto_beads_line() {
  printf "project '%s' uses Beads; the CTO reaches native stores only (teamctl store native moves it)" "$1"
}

# --- the in-process switch ----------------------------------------------------------------
_CTO_IN=""

# _cto_enter_root <root> <team> — save the loaded project's globals and load <root>/<team>.
# 3: already switched (no nesting); 78: the project is on Beads (switched back already).
_cto_enter_root() {
  local root="$1" team="${2:-$WOLFMUX_DEFAULT_TEAM}"
  [ -z "$_CTO_IN" ] || return 3
  _CTO_S_ROOT="${ROOT:-}" _CTO_S_KEY="${PROJECT_KEY:-}" _CTO_S_STATE="${PROJECT_STATE:-}"
  _CTO_S_TREES="${PROJECT_TREES:-}" _CTO_S_TEAM="${TEAM:-}" _CTO_S_STATE_DIR="${STATE_DIR:-}"
  _CTO_S_WT="${WORKTREES_DIR:-}"
  _CTO_IN=1
  ROOT="$root"
  PROJECT_KEY="$(project_key "$root")"
  PROJECT_STATE="$WOLFMUX_DATA/state/$PROJECT_KEY"
  PROJECT_TREES="$WOLFMUX_DATA/worktrees/$PROJECT_KEY"
  team_paths "$team"
  if [ "$(store_kind)" != native ]; then
    cto_leave
    return 78
  fi
  if [ ! -f "$(store_db)" ]; then store_native_ensure; fi
  return 0
}

# cto_enter <name> [<team>] — switch the loaded project to a granted project by short name.
# 1: no CTO, unknown name, or the CTO home; 3: already switched; 78: Beads.
cto_enter() {
  local root
  _cto_on || return 1
  _cto_valid_project "${1:-}" || return 1
  root="$(cto_project_root "$1")" || return 1
  # the real path (security fix 10), so ROOT and PROJECT_KEY are the ones the project's own
  # commands compute
  root="$(cd -P "$root" 2>/dev/null && pwd -P)" || return 1
  ! cto_is_home "$root" || return 1
  _cto_enter_root "$root" "${2:-}"
}

# cto_leave — back to the project that was loaded before cto_enter. 1 when not switched.
cto_leave() {
  _cto_on || return 1
  [ -n "$_CTO_IN" ] || return 1
  ROOT="$_CTO_S_ROOT" PROJECT_KEY="$_CTO_S_KEY" PROJECT_STATE="$_CTO_S_STATE"
  PROJECT_TREES="$_CTO_S_TREES" TEAM="$_CTO_S_TEAM" STATE_DIR="$_CTO_S_STATE_DIR"
  WORKTREES_DIR="$_CTO_S_WT"
  _CTO_IN=""
  return 0
}

# _cto_enter_or_die <root> <team> <name> — cto_enter's refusals as the user reads them
_cto_enter_or_die() {
  local rc=0
  _cto_enter_root "$1" "$2" || rc=$?
  case "$rc" in
    0) return 0 ;;
    78) die "$(_cto_beads_line "$3")" 78 ;;
    *) die "could not switch to project '$3' (exit $rc)" ;;
  esac
}

# _cto_target_root <name> — the root of a granted, non-home project, or exit 77
_cto_target_root() {
  local root
  root="$(cto_project_root "$1" 2>/dev/null)" ||
    die "project '$1' is not granted to the CTO (teamctl cto projects lists the granted ones; the human grants more: teamctl cto grant <path>)" 77
  ! cto_is_home "$root" || die "the CTO home is not a managed project" 77
  [ -d "$root" ] || die "project '$1' is granted but its folder is gone: $root" 77
  printf '%s\n' "$root"
}

# _cto_re <re> <store-label> <other-label> — map a --re word to an id of the store written to.
# Sets CTO_RE (id, or empty) and CTO_RE_NOTE (a "re: <label>:<id>" line for a reply that cannot
# thread because it names the other store). Exit 64 for a project neither side is.
# The other store is the one loaded when this runs (the caller's own): for a reply into it,
# CTO_RE_FROM is who wrote the message replied to, as stored there, so the front door can still
# send a reply to a lead's own message back to that lead (review round 2 point 5).
_cto_re() {
  local re="$1" here="$2" other="$3" p id item
  CTO_RE="" CTO_RE_NOTE="" CTO_RE_FROM=""
  [ -n "$re" ] || return 0
  case "$re" in
    *:*) p="${re%%:*}" id="${re#*:}" ;;
    *) p="$other" id="$re" ;;
  esac
  valid_bead_id "$id" || die_usage "invalid --re '$re'"
  if [ "$p" = "$here" ]; then
    CTO_RE="$id"
  elif [ "$p" = "$other" ]; then
    CTO_RE_NOTE="re: $other:$id"
    item="$(store_item_json "$id" 2>/dev/null || true)"
    CTO_RE_FROM="$(printf '%s' "$item" | "$JQ_BIN" -r '.created_by // ""' 2>/dev/null || true)"
    # Only a message sent to the replier or its team's front door counts (round 3 item 5).
    if [ -z "${CALLER_ROLE:-}" ] || ! type mail_re_for_me >/dev/null 2>&1 ||
      ! mail_re_for_me "$(printf '%s' "$item" | "$JQ_BIN" -r '.assignee // ""' 2>/dev/null || true)" \
        "$(team_identity "${CALLER_TEAM:-$WOLFMUX_DEFAULT_TEAM}" "$CALLER_ROLE")" "${CALLER_TEAM:-$WOLFMUX_DEFAULT_TEAM}"; then
      CTO_RE_FROM=""
    fi
  else
    die_usage "--re '$re' names project '$p'; this message goes to '$here' (use $here:<id>, or an id of your own store)"
  fi
}

# _cto_announce <id> <sender> — mail_announce in the switched project, when mail.sh is loaded.
# The item is already stored, so this never fails its caller (a clock that saw a failure would
# store it again): a notice that could not be filed is kept in CTO_ANNOUNCE_ERR, and
# _cto_announce_report says so once the caller's project is loaded again. A recipient whose team
# is not running is normal and says nothing.
_cto_announce() {
  local item
  CTO_ANNOUNCE_ERR=""
  type mail_announce >/dev/null 2>&1 || return 0
  # A stored message that cannot be read back reached mail_announce as an empty item, which
  # returns 0: stored, no notice, nothing said (review m261 point 3).
  item="$(store_item_json "$1" 2>/dev/null)" || item=""
  if [ -z "$item" ]; then
    CTO_ANNOUNCE_ERR="it could not be read back from the store"
    return 0
  fi
  MAIL_ANNOUNCE_ERR=""
  if ! mail_announce create "$item" "$2" >/dev/null 2>&1; then
    CTO_ANNOUNCE_ERR="the hand-over failed"
  fi
  [ -z "${MAIL_ANNOUNCE_ERR:-}" ] || CTO_ANNOUNCE_ERR="$MAIL_ANNOUNCE_ERR"
  return 0
}

# _cto_announce_report <project>:<id> <recipient> — after cto_leave: tell the sender and log it
# in the sender's team (the caller's project and team are loaded again by then)
_cto_announce_report() {
  [ -n "${CTO_ANNOUNCE_ERR:-}" ] || return 0
  mail_notice_report "$1" "$2" "$CTO_ANNOUNCE_ERR"
}

# --- addresses -----------------------------------------------------------------------------

# cto_route_target <word> — 0 when <word> is "<project>:<team>.<role>", or "cto"/"cto.<role>"
# in a granted project other than the CTO home (there team cto is a local team). Whether the
# caller may write there is cto_send_remote's and cto_task_remote's to say.
cto_route_target() {
  local root
  _cto_on || return 1
  case "${1:-}" in
    *:*) _cto_parse_addr "$1" ;;
    cto | cto.*)
      _cto_up_role "$1" >/dev/null || return 1
      root="$(_cto_here_root 2>/dev/null)" || return 1
      [ -n "$root" ] || return 1
      ! cto_is_home "$root" || return 1
      cto_granted_root "$root"
      ;;
    *) return 1 ;;
  esac
}

# _cto_out_sender — the CTO caller's name in a managed store: cto, or cto.<role>
_cto_out_sender() {
  if [ "$CALLER_ROLE" = "$WOLFMUX_LEAD_ROLE" ]; then printf 'cto\n'; else printf 'cto.%s\n' "$CALLER_ROLE"; fi
}

# _cto_re_party <id> <sender> — 0 when <id> in the store entered now is a task (open to its team
# as at home), or a message <sender> may answer: <sender> is its sender or addressee; a lead's
# <sender> ("cto", or "<project>:<team>.lead") has a party in its own team ("cto.*", or
# "<project>:<team>.*"); no role at all is the human, by its process tree
_cto_re_party() {
  local item prefix=""
  item="$(store_item_json "$1" 2>/dev/null)" || return 0 # no such id: the write fails on its own
  [ "$(printf '%s' "$item" | "$JQ_BIN" -r '.issue_type // "task"')" = message ] || return 0
  if [ -z "${CALLER_ROLE:-}" ]; then
    type operator_is_human_reader >/dev/null 2>&1 && operator_is_human_reader
    return
  fi
  case "$2" in
    cto) prefix="cto." ;;
    *:*."$WOLFMUX_LEAD_ROLE") prefix="${2%."$WOLFMUX_LEAD_ROLE"}." ;;
  esac
  printf '%s' "$item" | "$JQ_BIN" -e --arg s "$2" --arg pre "$prefix" '
    [.created_by // empty, .assignee // empty]
    | any(.[]; . == $s or ($pre != "" and startswith($pre)))' >/dev/null 2>&1
}

# cto_send_remote <word> <sender> <subject> <body> <re> — prints "<project>:m<n>" or "cto:m<n>".
# The sender written is worked out from the proven caller (CALLER_*), not from <sender>: the
# argument is the caller's own word for itself and is only used when no role is claimed (the human).
cto_send_remote() {
  local word="${1:-}" sender_arg="${2:-}" subject="${3:-}" body="${4:-}" re="${5:-}"
  local root name role recipient sender id
  _cto_on || return 1
  case "$word" in *:* | cto | cto.*) ;; *) return 1 ;; esac
  caller_require_proven
  case "$word" in
    *:*)
      _cto_parse_addr "$word" || die_usage "invalid address '$word' (<project>:<team>.<role>)"
      cto_caller_in_cto_team ||
        die "only the CTO team reaches another project; send it to cto: teamctl send cto \"$subject\"" 77
      name="$CTO_A_PROJECT"
      root="$(_cto_target_root "$name")" || exit 77
      _cto_re "$re" "$name" cto
      [ -z "$CTO_RE_NOTE" ] || body="$CTO_RE_NOTE${body:+
$body}"
      sender="$(_cto_out_sender)"
      _cto_enter_or_die "$root" "$CTO_A_TEAM" "$name"
      if ! reg_exists "$CTO_A_ROLE"; then
        role="$(reg_list | tr '\n' ' ')"
        cto_leave
        die_usage "no such agent '$word'; roles of team '$CTO_A_TEAM' in '$name': ${role:-none}"
      fi
      MAIL_ADDR_ROLE="$CTO_A_ROLE" # the front door (#105); the sender is in another project ("-"):
      # A reply to a message from this project's agent: the CTO home stored it as <project>:<id>.
      case "$CTO_RE_FROM" in "$name":*) CTO_RE_FROM="${CTO_RE_FROM#*:}" ;; *) CTO_RE_FROM="" ;; esac
      ! type mail_address >/dev/null 2>&1 || mail_address "$CTO_A_TEAM" "$CTO_A_ROLE" "$sender" "$CTO_RE" - "$CTO_RE_FROM"
      recipient="$(team_identity "$CTO_A_TEAM" "$MAIL_ADDR_ROLE")"
      ;;
    *)
      role="$(_cto_up_role "$word")" || die_usage "invalid address '$word' (cto or cto.<role>)"
      root="$(_cto_here_root)" || die "not inside a git repository" 64
      if cto_is_home "$root" || ! cto_granted_root "$root"; then
        die "this project is not granted to the CTO, so '$word' reaches nobody from here (the human grants it: teamctl cto grant <path>)" 77
      fi
      name="$(cto_project_name "$root")" || die "this project is not granted to the CTO" 77
      if [ -n "$CALLER_ROLE" ]; then
        sender="$name:${CALLER_TEAM:-$WOLFMUX_DEFAULT_TEAM}.$CALLER_ROLE"
      else
        sender="$name:${sender_arg:-$WOLFMUX_HUMAN}"
      fi
      _cto_re "$re" cto "$name"
      [ -z "$CTO_RE_NOTE" ] || body="$CTO_RE_NOTE${body:+
$body}"
      name=cto
      _cto_enter_or_die "$(cto_home)" cto cto
      if ! reg_exists "$role"; then
        recipient="$(reg_list | tr '\n' ' ')"
        cto_leave
        die "no such agent '$word'; roles of the CTO team: ${recipient:-none}" 79 # 79: a clock tells this from a failure that heals (t102)
      fi
      MAIL_ADDR_ROLE="$role" # the front door (#105):
      # A reply to a message the CTO team wrote into this project: its lead signs there as "cto".
      case "$CTO_RE_FROM" in cto) CTO_RE_FROM=cto.lead ;; cto.*) ;; *) CTO_RE_FROM="" ;; esac
      ! type mail_address >/dev/null 2>&1 || mail_address cto "$role" "$sender" "$CTO_RE" - "$CTO_RE_FROM"
      recipient="cto.$MAIL_ADDR_ROLE"
      ;;
  esac
  # t83 review #1: a reply to a message of the other store only by one of its parties, as they are
  # written there (the sender just worked out), or by the lead of a party's team, or the human;
  # checked in that store before anything is written
  if [ -n "$CTO_RE" ] && ! _cto_re_party "$CTO_RE" "$sender"; then
    cto_leave
    die "'teamctl send --re': $sender is neither the sender nor the addressee of $name:$CTO_RE. An agent replies to its own mail only." 77
  fi
  id="$(store_msg_create "$sender" "$recipient" "$subject" "$body" "$CTO_RE")" || {
    cto_leave
    die "could not write the message into '$name'"
  }
  _cto_announce "$id" "$sender"
  cto_leave
  _cto_announce_report "$name:$id" "$recipient"
  printf '%s:%s\n' "$name" "$id"
}

# cto_task_remote <word> <creator> <priority> <title> <desc> [<parent>] — prints "<project>:t<n>".
# The CTO lead only, to a team's lead only (the CTO manages leads, design 5.6). Creator: cto.
# <parent> (t<n> or <project>:t<n>) goes into the schema 3 contract; empty by default.
cto_task_remote() {
  local word="${1:-}" priority="${3:-}" title="${4:-}" desc="${5:-}" parent="${6:-}"
  local root name assignee id contract=""
  _cto_on || return 1
  case "$word" in *:* | cto | cto.*) ;; *) return 1 ;; esac
  caller_require_proven
  case "$word" in
    cto | cto.*) die "a lead reports to the CTO by message, not by task: teamctl send cto \"$title\"" 77 ;;
  esac
  _cto_parse_addr "$word" || die_usage "invalid address '$word' (<project>:<team>.lead)"
  if ! cto_caller_in_cto_team || [ "$CALLER_ROLE" != "$WOLFMUX_LEAD_ROLE" ]; then
    die "only the CTO lead assigns work in another project; send it to cto: teamctl send cto \"$title\"" 77
  fi
  [ "$CTO_A_ROLE" = "$WOLFMUX_LEAD_ROLE" ] ||
    die "the CTO assigns work to leads only: give it to $CTO_A_PROJECT:$CTO_A_TEAM.$WOLFMUX_LEAD_ROLE, who assigns its workers" 77
  case "$priority" in [0-4]) ;; *) die_usage "-p must be 0-4" ;; esac
  [ -n "$title" ] || die_usage "missing title"
  if [ -n "$parent" ]; then
    case "$parent" in
      t[0-9]* | *:t[0-9]*) valid_bead_id "${parent#*:}" || die_usage "invalid --parent '$parent'" ;;
      *) die_usage "invalid --parent '$parent' (t<n> or <project>:t<n>)" ;;
    esac
    contract="$("$JQ_BIN" -cn --arg p "$parent" '{parent:$p}')"
  fi
  name="$CTO_A_PROJECT"
  root="$(_cto_target_root "$name")" || exit 77
  _cto_enter_or_die "$root" "$CTO_A_TEAM" "$name"
  if ! reg_exists "$WOLFMUX_LEAD_ROLE"; then
    cto_leave
    die_usage "team '$CTO_A_TEAM' of '$name' has no lead on record (start it first: teamctl start --project $name --team $CTO_A_TEAM)"
  fi
  assignee="$(team_identity "$CTO_A_TEAM" "$WOLFMUX_LEAD_ROLE")"
  if [ -n "$contract" ]; then
    id="$(store_task_create cto "$assignee" "$priority" "$title" "$desc" "$contract")"
  else
    id="$(store_task_create cto "$assignee" "$priority" "$title" "$desc")"
  fi
  [ -n "$id" ] || {
    cto_leave
    die "could not write the task into '$name'"
  }
  _cto_announce "$id" cto
  cto_leave
  _cto_announce_report "$name:$id" "$assignee"
  printf '%s:%s\n' "$name" "$id"
}

# cto_project_arg <name> — `--project <name>`: sets WOLFMUX_ROOT to that granted project's root.
# The CTO team and the human only (77 otherwise); 64 for a bad or unknown name.
cto_project_arg() {
  local name="${1:-}" root
  _cto_on || return 1
  _cto_valid_project "$name" || die_usage "invalid project name '$name' (teamctl cto projects lists them)"
  caller_require_proven
  # t53 #10: no role is the human only when the process tree agrees (a CTO exists here, so
  # caller_no_role_proven always asks operator_is_human)
  if caller_is_you && ! caller_no_role_proven; then
    die "--project with no agent role is the human's, and this process does not look like the human's: ${OPERATOR_WHY:-unknown}" 77
  fi
  if ! caller_is_you && ! cto_caller_in_cto_team; then
    die "only the CTO team reaches another project with --project; send it to cto: teamctl send cto \"<subject>\"" 77
  fi
  root="$(cto_project_root "$name" 2>/dev/null)" || die_usage "no granted project '$name' (teamctl cto projects lists them)"
  [ -d "$root" ] || die "project '$name' is granted but its folder is gone: $root"
  WOLFMUX_ROOT="$root"
  WOLFMUX_PROJECT_NAME="$name"
  export WOLFMUX_ROOT WOLFMUX_PROJECT_NAME
}

# --- powers in a granted project -----------------------------------------------------------

# _cto_lead_here — the proven caller is the CTO lead, and the loaded project is granted and not
# the home
_cto_lead_here() {
  caller_resolve
  [ -z "$CALLER_NOT_HERE" ] || return 1
  [ "$CALLER_TEAM" = cto ] && [ "$CALLER_ROLE" = "$WOLFMUX_LEAD_ROLE" ] || return 1
  cto_caller_in_cto_team || return 1
  [ -n "${ROOT:-}" ] || return 1
  ! cto_is_home "$ROOT" || return 1
  cto_granted_root "$ROOT"
}

# cto_may_manage <command> [<role-or-id>] — 0 when the CTO lead may run <command> on the loaded
# team (hook P4 in require_manager). Never: spawn, policy, approve, deny, a task to a worker.
cto_may_manage() {
  local cmd="${1:-}" arg="${2:-}" creator founder
  _cto_on || return 1
  _cto_lead_here || return 1
  case "$cmd" in
    task)
      case "$arg" in
        "$WOLFMUX_LEAD_ROLE") return 0 ;;
        *.*) identity_split "$arg"; [ "$ID_TEAM" = "${TEAM:-$WOLFMUX_DEFAULT_TEAM}" ] && [ "$ID_ROLE" = "$WOLFMUX_LEAD_ROLE" ] ;;
        *) return 1 ;;
      esac
      ;;
    verify | accept | reopen)
      valid_bead_id "$arg" || return 1
      creator="$(store_item_json "$arg" 2>/dev/null | "$JQ_BIN" -r '.created_by // ""' 2>/dev/null)"
      [ "$creator" = cto ]
      ;;
    restart | model | stop | remove | destroy | finish | prune | reclaim)
      ! team_lead_running || return 1
      founder="$(team_founder)"
      if [ "$founder" = "cto.lead" ]; then
        FOUNDER_ACTING="cto.lead"
        EVENT_BY="$FOUNDER_ACTING"
        return 0
      fi
      # t80 #11: the CTO's own lists, never steward_command, so a later power of the steward does not
      # reach the CTO by itself. #6: nobody running answers for the team (its founder neither).
      cto_orphan_command "$founder" "$cmd" "$arg" || return 1
      team_unanswered || return 1
      cto_begin "$cmd" "$arg" "$founder"
      return 0
      ;;
    *) return 1 ;;
  esac
}

# cto_orphan_command <founder> <command> [<role>] — t80 (#99, #116, review #11): what the CTO lead may do
# on a team of a granted project that it did not found, once nobody running answers for it. Its own list:
#   founded by the human:     restart and model (of the lead), stop (any role), prune, reclaim, finish
#   founded by another lead:  prune, reclaim, finish
# Never remove, destroy, policy, approve, deny or spawn there.
CTO_HUMAN_FOUNDED_COMMANDS="restart model stop prune reclaim finish"
CTO_LEAD_FOUNDED_COMMANDS="prune reclaim finish"
cto_orphan_command() {
  local list
  if [ "$1" = operator ]; then list="$CTO_HUMAN_FOUNDED_COMMANDS"; else list="$CTO_LEAD_FOUNDED_COMMANDS"; fi
  case " $list " in *" $2 "*) ;; *) return 1 ;; esac
  case "$2" in
    restart | model) [ "${3:-}" = "$WOLFMUX_LEAD_ROLE" ] ;;
    stop) [ -n "${3:-}" ] ;;
    prune | reclaim | finish) [ -z "${3:-}" ] ;;
    *) return 1 ;;
  esac
}

# cto_begin <command> <role> <founder> — t80 #5: the CTO lead is about to act on a team it did not
# found. CTO_ACTING and EVENT_BY say so, and one line goes into the project's steward.jsonl first, with
# its own kind ("cto"), so the record never says the CTO founded the team. Once per command; a line that
# cannot be written stops the act, as steward_begin does.
cto_begin() {
  local file
  CTO_ACTING="cto.lead"
  EVENT_BY="$CTO_ACTING"
  [ -z "${CTO_RECORDED:-}" ] || return 0
  file="$(steward_log_file)"
  /bin/mkdir -p "$PROJECT_STATE" 2>/dev/null || true
  if ! {
    "$JQ_BIN" -cn --arg ts "$(now_iso)" --arg team "${TEAM:-$WOLFMUX_DEFAULT_TEAM}" --arg command "$1" --arg role "${2:-}" \
      --arg founder "${3:-}" '{ts: $ts, kind: "cto", steward: "cto.lead", team: $team, command: $command, role: $role, founder: $founder}' >>"$file"
  } 2>/dev/null; then
    die "'teamctl $1 ${2:-}' was not done: the record of the CTO's act cannot be written ($(short_path "$file")), and an act on another's team that nobody can look up is not made."
  fi
  CTO_RECORDED=1
}

# cto_start_permitted — hook P11 in start_permitted: prints the founder identity "cto.lead" when
# the CTO lead may start the loaded team in a granted project: one that does not exist yet, or
# one it founded whose lead is not running (recovery). 1 when refused (a warning says why).
cto_start_permitted() {
  _cto_on || return 1
  if ! _cto_lead_here; then
    if [ -n "${CALLER_ROLE:-}" ] && [ "${CALLER_TEAM:-}" = cto ]; then
      warn "in a granted project only the CTO lead starts a team, and only in a project the human granted (teamctl cto projects)"
    fi
    return 1
  fi
  if [ -n "$(reg_list 2>/dev/null)" ] || tm_session_exists "$(session_name_for_project)" 2>/dev/null; then
    if [ "$(team_founder)" = "cto.lead" ] && ! team_lead_running; then
      printf 'cto.lead\n'
      return 0
    fi
    warn "team '$TEAM' already exists and has its own lead ($(team_identity "$TEAM" "$WOLFMUX_LEAD_ROLE")). Message it: teamctl send $(cto_project_name "$ROOT" 2>/dev/null || printf '<project>'):$TEAM.$WOLFMUX_LEAD_ROLE \"<subject>\""
    return 1
  fi
  printf 'cto.lead\n'
}

# cto_after_start — after cmd_start founded a team for the CTO (founder cto.lead): the delivery
# preset, when lib/preset.sh's preset_apply is loaded (design 8a.4; the plan called it
# policy_preset_apply). 1 when not such a start. A Beads project: preset_apply refuses (die).
cto_after_start() {
  _cto_on || return 1
  [ "$(team_founder)" = "cto.lead" ] || return 1
  type preset_apply >/dev/null 2>&1 || return 0
  preset_apply delivery
}

# cto_caller_session — hook P3 in caller_resolve: the CTO team's session, when the caller claims
# team cto; empty (1) otherwise. Reads CALLER_TEAM as caller_resolve has set it so far.
# Only where the CTO may be (security fix 8): the loaded ROOT is the CTO home or a granted
# project. In any other repository a claim of team cto proves nothing, and the pane is checked
# against that project's own sessions as for anyone else.
cto_caller_session() {
  local s
  _cto_on || return 1
  [ "${CALLER_TEAM:-}" = cto ] || return 1
  [ -n "${ROOT:-}" ] || return 1
  cto_is_home "$ROOT" || cto_granted_root "$ROOT" || return 1
  type cto_session >/dev/null 2>&1 || return 1
  s="$(cto_session 2>/dev/null)" || return 1
  [ -n "$s" ] || return 1
  printf '%s\n' "$s"
}

# cto_managed_targets — "<name>\t<root>" per granted project (release 3's clock scan)
cto_managed_targets() {
  _cto_on || return 1
  cto_projects_tsv | /usr/bin/awk -F'\t' 'NF >= 2 { print $1 "\t" $2 }'
}

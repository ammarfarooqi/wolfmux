#!/bin/bash
# map-touch.sh — one touch on the sensor in place of the word of `teamctl map confirm`, for one list.
#
#   teamctl map touch list          the list that waits first, for the Mac app to show and to sign
#   teamctl map touch answer <id>   the signature on stdin: checks it, takes the list, sends its answers
#   teamctl map touch item <n>      one answer, run by "answer": the signed list and the signature on stdin
#   teamctl map touch log           every list that was ever confirmed by touch
#
# "item" believes nobody, "answer" included: no flag, variable or file says "already proven". It checks the
# signature itself (map/touch.py), and the project, the task or question, the mark and the text come only from
# the signed list. Anyone may run it again with the same proof: the store then finds the task not blocked, or
# blocked by another event, or the question not open, in the same transaction as the change.
# The refusal of agents here is against mistakes. It is not the proof.

_map_touch_py() { /usr/bin/python3 -I -B "$WOLFMUX_HOME/map/touch_lists.py" "$@"; }

_map_touch_lists() {
  local usage="usage: teamctl map touch list | answer <list> | log"
  _settings_no_trace
  _settings_gate "map touch $1"
  case "$1:$#" in
    list:1) _map_touch_py list "$WOLFMUX_DATA" ;;
    answer:2) _map_touch_py answer "$WOLFMUX_DATA" "$2" "$TEAMCTL_SELF" ;;
    item:2) _map_touch_item "$2" ;;
    log:1) _touch_py answers ;;
    *) die_usage "$usage" ;;
  esac
}

_map_touch_no() { die "$1 Nothing was changed." "${2:-77}"; }

# _map_touch_checked — the signed answer number <place>, only when the signature is good now
_map_touch_checked() { printf '%s' "$proof" | _touch_py item "$place"; }

_map_touch_field() { printf '%s' "$checked" | "$JQ_BIN" -r "$1 // \"\""; }

_map_touch_item() {
  local place="$1" proof checked again root code id
  proof="$(/bin/cat)"
  checked="$(_map_touch_checked)" || _map_touch_no "The touch was not accepted."
  root="$(_map_touch_field .item.root)"
  require_tools
  WOLFMUX_HUMAN="$(_map_touch_field .human)" WOLFMUX_ROOT="$root"
  export WOLFMUX_HUMAN
  if [ "$(_map_touch_field .kind)" = answer ]; then
    # A bare name is an agent of the first team. Without a team, a project with several asks which one.
    case "$(_map_touch_field .item.asker)" in *.*) ;; *) WOLFMUX_TEAM_ARG="$WOLFMUX_DEFAULT_TEAM" ;; esac
    load_project_for "$(_map_touch_field .item.asker)"
  else
    load_project any
  fi
  store_backend_ready
  [ "$(store_kind)" = native ] || _map_touch_no "This project keeps its tasks in Beads." 64
  # Once more, now that the project is loaded: what is written comes from this reading.
  again="$(_map_touch_checked)" || _map_touch_no "The touch was not accepted."
  [ "$again" = "$checked" ] && [ "$ROOT" = "$(printf '%s' "$again" | "$JQ_BIN" -r .item.root)" ] ||
    _map_touch_no "The project is not the one you confirmed."
  checked="$again"
  code="$(_map_touch_field .code)"
  [ -n "$code" ] || _map_touch_no "The touch was not accepted."
  case "$(_map_touch_field .kind)" in
    unblock) _map_touch_unblock ;;
    answer) _map_touch_reply ;;
    *) _map_touch_no "This Wolfmux does not know this kind of list." ;;
  esac
}

_map_touch_unblock() {
  local mark why title
  id="$(_map_touch_field .item.task)" mark="$(_map_touch_field .item.mark)" why="$(_map_touch_field .item.reason)"
  case "$mark" in "" | *[!0-9]*) _map_touch_no "The list does not say which block it is about." ;; esac
  [ -n "$why" ] && _store_native_num t "$id" >/dev/null 2>&1 || _map_touch_no "The list cannot be read."
  title="$(store_item_json "$id" 2>/dev/null | "$JQ_BIN" -r '.title // empty')" || title=""
  _tasks_unblock_native "$id" "$WOLFMUX_HUMAN" "$why" "$title" "$mark" touch "$code"
}

# The question is compared whole in the transaction that stores the reply: never without its bytes.
_map_touch_reply() {
  local asker body shown rc=0 from_state="${STATE_DIR:-}"
  id="$(_map_touch_field .item.id)" asker="$(_map_touch_field .item.asker)" body="$(_map_touch_field .item.answer)"
  [ -n "$body" ] && [ -n "$asker" ] && _store_native_num m "$id" >/dev/null 2>&1 || _map_touch_no "The list cannot be read."
  if type cto_route_target >/dev/null 2>&1 && cto_route_target "$asker"; then
    die "$asker is in another project: answer $id in your terminal. Nothing was sent." 1
  fi
  _mail_send_target "$asker" "$WOLFMUX_HUMAN" "$id"
  shown="$(mktemp "${TMPDIR:-/tmp}/wolfmux-map-question.XXXXXX")" || _map_touch_no "The question could not be read." 1
  printf '%s' "$checked" | _map_touch_py question "$WOLFMUX_DATA" >"$shown" || rc=$?
  if [ "$rc" = 0 ] && [ -s "$shown" ]; then
    printf '%s' "$body" | WOLFMUX_MAP_QUESTION_FILE="$shown" _mail_map_answer "$id" \
      "$(team_identity "$MAIL_SEND_TEAM" "$MAIL_SEND_ROLE")" Answer "$from_state" "$code" || rc=$?
  elif [ "$rc" = 0 ]; then
    rc=65
  fi
  /bin/rm -f "$shown"
  return "$rc"
}

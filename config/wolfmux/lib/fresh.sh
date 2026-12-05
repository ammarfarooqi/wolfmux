#!/bin/bash
# fresh.sh - a fresh conversation per task (policy task-context fresh, release 2 task E).
#
# fresh_after_claim <role> <id> runs at the end of `teamctl claim`. When a Claude worker claims a
# task that is not the one its conversation was working on, the worker rotates itself through the
# existing self-rotation (cmd_rotate, lib/rotate.sh): a detached process waits for the turn end and
# starts a new conversation with a hand-over. The claim stands whatever the rotation does.
#
# File run/<role>/task-conversation: "<session-id> <task-id>".
#   <session-id>  the registry's session_id of the conversation that claimed <task-id>
# A different session is fresh and only writes the file (a restart, a first start), unless a
# rotation started it ("new <session-id>" in run/<role>/memory/rotated): that one was started for
# an earlier task, so a new task rotates it again.
#
# Off (task-context keep, the default, or an unknown value) and on Beads: return at once, print
# nothing, write nothing. The lead, Codex agents and another caller are skipped.

# fresh_on - 0 when task-context is fresh and the store is native
fresh_on() {
  [ "$(policy_get task-context 2>/dev/null)" = "fresh" ] || return 1
  [ "$(store_kind 2>/dev/null)" = "native" ]
}

# _fresh_write <file> <text> - replaced whole; a failed write is not the claim's problem
_fresh_write() {
  /bin/mkdir -p "${1%/*}" 2>/dev/null || return 0
  { printf '%s\n' "$2" >"$1.tmp" && /bin/mv -f "$1.tmp" "$1"; } 2>/dev/null || /bin/rm -f "$1.tmp" 2>/dev/null || true
}

# _fresh_others <role> <id> - the role's other tasks in progress, "t1, t3"; fails when unreadable
_fresh_others() {
  local items
  items="$(store_tasks_json "$(team_identity "${TEAM:-${WOLFMUX_DEFAULT_TEAM:-default}}" "$1")" in_progress 2>/dev/null)" || return 1
  printf '%s' "${items:-[]}" | "$JQ_BIN" -r --arg id "$2" \
    '[.[] | select(.status == "in_progress" and .id != $id) | .id] | join(", ")' 2>/dev/null
}

# fresh_after_claim <role> <id> - always returns 0
fresh_after_claim() {
  local role="${1:-}" id="${2:-}" session file out last old_session="" old_task="" extra="" rotate=0 others=""
  fresh_on || return 0
  [ -n "$role" ] && [ -n "$id" ] || return 0
  [ "$role" != "${WOLFMUX_LEAD_ROLE:-lead}" ] || return 0
  caller_resolve 2>/dev/null || true
  [ "${CALLER_ROLE:-}" = "$role" ] || return 0
  [ "$(reg_field "$role" family 2>/dev/null)" != "codex" ] || return 0
  session="$(reg_field "$role" session_id 2>/dev/null)" || session=""
  [ -n "$session" ] || return 0
  file="$(run_dir "$role")/task-conversation"
  if [ -r "$file" ]; then read -r old_session old_task extra <"$file" 2>/dev/null || true; fi
  if [ -n "$old_task" ] && [ "$old_task" != "$id" ]; then
    # The same conversation, or one a rotation started (lib/rotate.sh writes "new <id>" only when
    # the restart happened, so a failed rotation followed by a restart by hand counts as fresh).
    if [ "$old_session" = "$session" ] || /usr/bin/grep -q "^new $session$" "${file%/*}/memory/rotated" 2>/dev/null; then rotate=1; fi
  fi
  if [ "$rotate" -eq 0 ]; then
    _fresh_write "$file" "$session $id"
    return 0
  fi
  out="${file%/*}/fresh-rotate.out"
  # The hand-over continues the first task in progress, and cmd_rotate takes no task: with an
  # older one still open the new conversation could continue that one instead of $id.
  others="$(_fresh_others "$role" "$id")" || others="?"
  if [ -z "$others" ] && (cmd_rotate "$role" --reason "new task $id") >"$out" 2>&1 </dev/null; then
    _fresh_write "$file" "$session $id"
    printf '%s\n' "End your turn now: a fresh conversation takes $id."
  else
    case "$others" in
      "")
        # no output file (a failed redirect): `teamctl claim` runs under set -e and must go on
        last="$(/usr/bin/awk 'NF { l = $0 } END { print l }' "$out" 2>/dev/null)" || last=""
        last="${last%.}"
        ;;
      "?") last="your tasks could not be read" ;;
      *) last="$others is still in progress under your name" ;;
    esac
    _fresh_write "$file" "$session $id"
    printf '%s\n' "not rotated for $id: ${last:-the rotation gave no reason}. The claim stands."
  fi
  /bin/rm -f "$out" 2>/dev/null || true
  return 0
}

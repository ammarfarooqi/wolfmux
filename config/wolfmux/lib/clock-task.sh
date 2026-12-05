#!/bin/bash
# clock-task.sh — which task waits get a clock (release 3, task B): review, blocked, quiet and
# handoff. It only finds candidates and says whether the quiet reminder may be sent; starting,
# firing and stopping clocks is lib/clock.sh's work. Reads the loaded team and writes nothing.
#
# Needs: store_tasks_json, store_events_json, clock_minutes (lib/clock.sh), and the existing
# agent, hook, transcript and pane helpers.

# _ct_is_lead <identity> — a lead of any team, "<project>:<team>.lead" included
_ct_is_lead() {
  local who="${1##*:}"
  [ "${who##*.}" = "$WOLFMUX_LEAD_ROLE" ]
}

# _ct_iso_ok <time> — exactly YYYY-MM-DDTHH:MM:SSZ, so that two of them compare as strings
_ct_iso_ok() {
  case "$1" in
    [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]Z) return 0 ;;
  esac
  return 1
}

# _ct_claude_idle_at <role> — when the last turn of a Claude agent ended; nothing when it is
# not known to be between turns. The Stop hook's `state` file gives the time. SessionStart
# writes "idle" too, so the transcript must also show a completed turn.
_ct_claude_idle_at() {
  local dir state="" sid workdir transcript epoch
  dir="$(run_dir "$1")"
  [ -r "$dir/state" ] || return 0
  read -r state <"$dir/state" || true
  [ "$state" = idle ] || return 0
  sid="$(reg_field "$1" session_id 2>/dev/null || true)"
  workdir="$(reg_field "$1" workdir 2>/dev/null || true)"
  transcript="$(session_transcript "$sid" "$workdir")"
  [ -n "$transcript" ] || return 0
  models_turn_idle "$transcript" || return 0
  epoch="$(stat -f %m "$dir/state" 2>/dev/null || stat -c %Y "$dir/state" 2>/dev/null || true)"
  case "$epoch" in "" | *[!0123456789]*) return 0 ;; esac
  date -u -r "$epoch" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d "@$epoch" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || true
}

# _ct_codex_idle_at <role> — the time of the turn completion in the rollout of this worktree,
# when nothing started (and nothing unreadable follows) after it. Never the file's own times.
_ct_codex_idle_at() {
  local workdir last at
  workdir="$(reg_field "$1" workdir 2>/dev/null || true)"
  [ -n "$workdir" ] || return 0
  _ctx_of_codex "$workdir"
  [ -n "${CTX_FILE:-}" ] || return 0
  last="$(tail -n 400 "$CTX_FILE" 2>/dev/null | "$JQ_BIN" -Rr '
    select(length > 0) |
    (try fromjson catch "bad") |
    if type != "object" then "bad"
    elif .type != "event_msg" then empty
    else (.payload.type // "") as $t |
      if $t == "task_started" or $t == "turn_started" then "start"
      elif $t == "task_complete" or $t == "turn_complete" then "end \(.timestamp // "")"
      else empty end
    end' 2>/dev/null | tail -n 1)" || return 0
  case "$last" in "end "*) ;; *) return 0 ;; esac
  at="${last#end }"
  case "$at" in *.*Z) at="${at%%.*}Z" ;; esac
  ! _ct_iso_ok "$at" || printf '%s\n' "$at"
}

# _ct_idle_at <role> — turn end of a running worker of the loaded team, or nothing
_ct_idle_at() {
  [ "$(agent_state "$1" 2>/dev/null)" = running ] || return 0
  case "$(reg_field "$1" family 2>/dev/null || true)" in
    codex) _ct_codex_idle_at "$1" ;;
    "") return 0 ;;
    *) _ct_claude_idle_at "$1" ;;
  esac
}

# _ct_never_claimed <t-id> — 0 when the task was never in progress. Unreadable history is 1.
_ct_never_claimed() {
  local events
  events="$(store_events_json status "$1" 2>/dev/null)" || return 1
  printf '%s' "$events" | "$JQ_BIN" -e 'all(.[]; (.detail.to? // "") != "in_progress" and (.detail.from? // "") != "in_progress")' >/dev/null 2>&1
}

# _ct_emit <kind> <ref> <owner> <up> <started-at> <review-within> — one candidate object.
# An owner who is the human has nobody above: no stage 2. Otherwise <up> is the identity told at
# stage 2.
_ct_emit() {
  local kind="$1" ref="$2" owner="$3" up="$4" at="$5" minutes remind="" escalate=""
  minutes="$(clock_minutes "$kind" "$6")" || return 0
  read -r remind escalate <<EOF
$minutes
EOF
  case "$remind" in "" | *[!0123456789]*) return 0 ;; esac
  if [ "$owner" = "${WOLFMUX_HUMAN:-human}" ] && [ "$kind" != handoff ]; then up="" escalate=""; fi
  [ -n "$up" ] || escalate=""
  "$JQ_BIN" -cn --arg kind "$kind" --arg ref "$ref" --arg owner "$owner" --arg up "$up" --arg at "$at" \
    --arg remind "$remind" --arg escalate "$escalate" \
    '{kind:$kind,ref:$ref,owner:$owner,up:$up,started_at:$at,remind:($remind|tonumber),
      escalate:(if $escalate == "" then null else ($escalate|tonumber) end)}'
}

# clock_task_candidates_json — [{kind,ref,owner,up,started_at,remind,escalate}] for the tasks
# assigned inside the loaded team. A store that cannot be read passes its exit code on.
clock_task_candidates_json() {
  local rows tasks rc=0 out=""
  local id status creator assignee since within blocked
  local ID_TEAM ID_ROLE human="${WOLFMUX_HUMAN:-human}" lead reviewer owner idle_role="" idle_at="" sep
  sep="$(printf '\037')"
  tasks="$(store_tasks_json "" "open,in_progress,blocked,review")" || rc=$?
  [ "$rc" -eq 0 ] || return "$rc"
  rows="$(printf '%s' "$tasks" | "$JQ_BIN" -r '.[] |
    [.id, .status, (.created_by // ""), (.assignee // ""), (.status_since // ""),
     (.review_within // "" | tostring), ((.blocked_by // []) | length | tostring)]
    | map(gsub("[\u0000-\u001f]"; " ")) | join("\u001f")')" || return 1
  lead="$(team_identity "$TEAM" "$WOLFMUX_LEAD_ROLE")"

  while IFS="$sep" read -r id status creator assignee since within blocked <&3; do
    case "$assignee" in "" | *:* | "$human") continue ;; esac
    identity_split "$assignee"
    [ "$ID_TEAM" = "$TEAM" ] || continue
    _ct_iso_ok "$since" || continue
    [ -n "$creator" ] || creator="$human"
    case "$status" in
      review)
        if [ "$creator" != "$assignee" ] && _ct_is_lead "$creator"; then
          reviewer="$creator"
        elif [ "$ID_ROLE" = "$WOLFMUX_LEAD_ROLE" ]; then
          reviewer="$human"
        else
          reviewer="$lead"
        fi
        out="$out$(_ct_emit review "$id" "$reviewer" "$human" "$since" "$within")
"
        ;;
      blocked)
        if [ "$ID_ROLE" != "$WOLFMUX_LEAD_ROLE" ]; then
          owner="$lead"
        elif [ "$creator" != "$assignee" ] && _ct_is_lead "$creator"; then
          owner="$creator"
        else
          owner="$human"
        fi
        out="$out$(_ct_emit blocked "$id" "$owner" "$human" "$since" "")
"
        ;;
      in_progress)
        [ "$ID_ROLE" != "$WOLFMUX_LEAD_ROLE" ] || continue
        if [ "$ID_ROLE" != "$idle_role" ]; then
          idle_role="$ID_ROLE"
          idle_at="$(_ct_idle_at "$ID_ROLE" </dev/null)"
        fi
        [ -n "$idle_at" ] || continue
        [[ ! "$idle_at" < "$since" ]] || continue
        out="$out$(_ct_emit quiet "$id" "$assignee" "$lead" "$idle_at" "")
"
        ;;
      open)
        [ "$ID_ROLE" = "$WOLFMUX_LEAD_ROLE" ] && [ "$blocked" = 0 ] || continue
        [ "$creator" != "$assignee" ] || continue
        if [ "$creator" = "$human" ]; then
          # Only `--team <name>`: the human's task for the first team's lead is no handoff.
          [ "$TEAM" != "$WOLFMUX_DEFAULT_TEAM" ] || continue
        else
          _ct_is_lead "$creator" || continue
        fi
        _ct_never_claimed "$id" </dev/null || continue
        out="$out$(_ct_emit handoff "$id" "$assignee" "$creator" "$since" "")
"
        ;;
    esac
  done 3<<EOF
$rows
EOF
  printf '%s' "$out" | "$JQ_BIN" -cs .
}

# clock_task_remind_allowed <kind> <ref> <owner> — 0 when stage 1 may be sent now. Only the
# quiet reminder goes to a worker's own pane, so only it is ever held back (1): for a Codex
# worker, for a pane the human is using, and when the worker is no longer known to be idle.
clock_task_remind_allowed() {
  local ID_TEAM ID_ROLE pane
  [ "$1" = quiet ] || return 0
  identity_split "$3"
  [ "$ID_TEAM" = "$TEAM" ] || return 1
  [ "$(reg_field "$ID_ROLE" family 2>/dev/null || true)" != codex ] || return 1
  [ -n "$(_ct_idle_at "$ID_ROLE")" ] || return 1
  pane="$(tm_pane_for_role "$SESSION" "$ID_ROLE" 2>/dev/null || true)"
  ! inbox_human_pane "$ID_ROLE" "$pane"
}

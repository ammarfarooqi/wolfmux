#!/bin/bash
# lib/stall.sh: a stalled agent is reported to the lead (v1.25.0, ADR-0038, task wolfmux-lpi item 5).
#
# A turn of Claude Code that ends on an API error ("API Error: 529 Overloaded", a usage limit) or
# on the CLI's own "Autocompact is thrashing" stop leaves the agent idle with its task in progress,
# and NO hook fires in it: the error is an assistant row with isApiErrorMessage true (model
# <synthetic>), followed by turn_duration, and nothing else. 2026-11-16: a worker sat like that for
# over three hours and nobody was told. So something OUTSIDE the stalled agent has to look:
#
#   · the lead's wake waiter (cmd_inbox_wake), while the lead is idle: once per WOLFMUX_STALL_LOOK
#     seconds of its loop (a counter in the loop, no fork in between);
#   · the lead's own context watch on its tenth tool call (_memory_context_watch), while the lead
#     works: in the background, at most once per WOLFMUX_STALL_LOOK seconds;
#   · `teamctl status`, whoever runs it.
#
# What a look costs per agent on the books: one jq over its record and one stat of its transcript.
# Only a transcript quiet for WOLFMUX_STALL_AFTER seconds is read (its last 40 lines, one jq), and
# only one that ends on an error row costs a store query (is a task of it in progress?).
#
# What it cannot see: an agent stuck any other way (a hung tool, a dialog, a pane that died), a
# Codex agent (no such rows), the lead itself (nobody outside it to tell), and anything while no
# lead runs and nobody calls status. It never types into a pane and never restarts an agent: the
# lead is told once per error row, with the command that would go on.

WOLFMUX_STALL_AFTER="${WOLFMUX_STALL_AFTER:-300}"
WOLFMUX_STALL_LOOK="${WOLFMUX_STALL_LOOK:-60}"

_stall_number() { case "$1" in "" | *[!0-9]*) printf '%s\n' "$2" ;; *) printf '%s\n' "$1" ;; esac; }

# stall_of <role> - 0 when the agent's conversation ended on an error row and has been quiet for
# WOLFMUX_STALL_AFTER seconds. Sets STALL_TEXT (the error's first line), STALL_AT (its timestamp,
# as the CLI wrote it) and STALL_IDLE (seconds since the transcript was last written).
stall_of() {
  local rec family state sid wd transcript written after row
  STALL_TEXT="" STALL_AT="" STALL_IDLE=0
  rec="$(reg_path "$1" 2>/dev/null)" || return 1
  [ -f "$rec" ] || return 1
  IFS=$'\037' read -r family state sid wd <<EOF
$("$JQ_BIN" -r '[.family // "claude", .state // "", .session_id // "", .workdir // ""] | join("\u001f")' "$rec" 2>/dev/null)
EOF
  [ "$family" = claude ] && [ "$state" = running ] && [ -n "$sid" ] || return 1
  transcript="$(session_transcript "$sid" "$wd" 2>/dev/null)" || return 1
  [ -n "$transcript" ] && [ -r "$transcript" ] || return 1
  written="$(stat -f %m "$transcript" 2>/dev/null || stat -c %Y "$transcript" 2>/dev/null || printf 0)"
  case "$written" in "" | *[!0-9]*) return 1 ;; esac
  after="$(_stall_number "$WOLFMUX_STALL_AFTER" 300)"
  STALL_IDLE=$(($(now_epoch) - written))
  [ "$STALL_IDLE" -ge "$after" ] || return 1
  # The last row that is about the conversation: the main thread's answers and prompts. A prompt
  # after the error (mail typed in, a human) means it went on; system rows (turn_duration) do not.
  row="$(/usr/bin/tail -n 40 "$transcript" 2>/dev/null | "$JQ_BIN" -R -r '
    fromjson? | objects | select(.isSidechain != true) |
    if .type == "assistant" then
      (if .isApiErrorMessage == true then
        "E\u001f" + (.timestamp // "") + "\u001f" + ([.message.content[]? | objects | .text? | strings] | join(" ") | split("\n")[0] | .[0:200])
      else "A" end)
    elif .type == "user" and .isMeta != true then "U"
    else empty end' 2>/dev/null | /usr/bin/tail -n 1)" || row=""
  case "$row" in E*) ;; *) return 1 ;; esac
  IFS=$'\037' read -r _ STALL_AT STALL_TEXT <<EOF
$row
EOF
  [ -n "$STALL_TEXT" ] || STALL_TEXT="(an API error row with no text)"
  return 0
}

# _stall_task <identity> - the id of a task of it in progress, or nothing; exit 2 when the store
# did not answer (Beads only: the read is bounded to 5 s, _bd_bounded, lib/store.sh, because a
# wedged bd (Beads issue #6039) may not hold the lead's wake waiter or `teamctl status`)
_stall_task() {
  local json
  if [ "$(store_kind 2>/dev/null)" = beads ]; then
    json="$(_bd_bounded 5 store_tasks_json "$1" in_progress)" || return 2
  else
    json="$(store_tasks_json "$1" in_progress 2>/dev/null)"
  fi
  printf '%s' "$json" | "$JQ_BIN" -r '[.[] | select(.status == "in_progress")][0].id // empty' 2>/dev/null
}

# stall_tell <role> - after stall_of: ONE message to the lead per error row. The stamp directory
# is made with mkdir, the atomic test-and-set: two lookers at the same moment send one message.
stall_tell() {
  local role="$1" team identity lead task dir key since mins body rc=0 with_task
  team="${TEAM:-${WOLFMUX_TEAM:-$WOLFMUX_DEFAULT_TEAM}}"
  identity="$(team_identity "$team" "$role")"
  task="$(_stall_task "$identity")" || rc=$?
  if [ "$rc" -eq 2 ]; then
    # the store is wedged: whether a task is in progress is not known; the report goes without it
    with_task="a task in progress (the task store did not answer in time, so which one is not known)"
    task="unknown"
  else
    [ -n "$task" ] || return 1
    with_task="task $task in progress"
  fi
  dir="$STATE_DIR/stall"
  /bin/mkdir -p "$dir" 2>/dev/null || return 1
  key="$(printf '%s' "$STALL_AT" | /usr/bin/tr -cd '0-9')"
  [ -n "$key" ] || key="none"
  /bin/mkdir "$dir/$role.$key" 2>/dev/null || return 1
  since="${STALL_AT:-unknown}"
  mins=$((STALL_IDLE / 60))
  lead="$(team_identity "$team" "$WOLFMUX_LEAD_ROLE")"
  body="$role has stopped: its last turn ended on an error and it has been idle for $mins min, with $with_task. No hook fires in an agent after that, so nothing else will tell you.
error: $STALL_TEXT
since: $since
To go on: teamctl restart $role --continue
then:     teamctl send $role \"go on with ${task/#unknown/your task}\""
  memory_store_lead_message "$lead" "$identity" "$role: stalled on an error since $since" "$body" >/dev/null 2>&1 || {
    /bin/rmdir "$dir/$role.$key" 2>/dev/null || true
    return 1
  }
  event_log stall "$role" "reported to the lead: $STALL_TEXT (since $since, task $task)" 2>/dev/null || true
  return 0
}

# stall_scan - one look over the loaded team's agents (not the lead). Prints the roles it told
# the lead about, one per line. Never fails.
stall_scan() {
  local role
  [ -d "$STATE_DIR/agents" ] || return 0
  auth_scan >/dev/null 2>&1 || true # the same three lookers: a Codex agent that cannot sign in (#45)
  for role in $(reg_list 2>/dev/null); do
    [ "$role" = "$WOLFMUX_LEAD_ROLE" ] && continue
    stall_of "$role" || continue
    stall_tell "$role" && printf '%s\n' "$role"
  done
  return 0
}

# stall_scan_due - 0 at most once per WOLFMUX_STALL_LOOK seconds per team (a stamp file's time),
# for the lookers that run often: the lead's tenth tool call.
stall_scan_due() {
  local stamp="$STATE_DIR/stall/.looked" look last
  look="$(_stall_number "$WOLFMUX_STALL_LOOK" 60)"
  /bin/mkdir -p "$STATE_DIR/stall" 2>/dev/null || return 1
  last="$(stat -f %m "$stamp" 2>/dev/null || stat -c %Y "$stamp" 2>/dev/null || printf 0)"
  case "$last" in "" | *[!0-9]*) last=0 ;; esac
  [ $(($(now_epoch) - last)) -ge "$look" ] || return 1
  : >"$stamp" 2>/dev/null || return 1
  return 0
}

# --- a Codex agent that cannot sign in (#45) ------------------------------------------------------
# A Codex pane whose login was revoked stays alive and answers every prompt with an error, so tmux says
# "running" and nothing else fires: Codex's notify program does not run for a failed turn. The one place
# that records it is the agent's own rollout: a line {"type":"event_msg","payload":{"type":"task_complete",
# "error":{"codex_error_info":{"http_connection_failed":{"http_status_code":401}}}}} (captured from codex-cli
# 0.174 with a throwaway CODEX_HOME and a bogus key; no separate error event is written). Only those structured fields are read, never the message text, so a user who quotes the
# error in a prompt does not trip it.
#
# auth_scan is run by the same three lookers as stall_scan (it is called from it): the lead's wake
# waiter, the lead's tenth tool call, `teamctl status`. Never from the dashboard or from any view's
# refresh: a view only reads the file. Per agent a look costs a stat of the rollout, and a jq over its
# last 300 lines only when the rollout or the pane's start changed since the last look. It writes
# $STATE_DIR/auth/<role> (what agent_auth_failed reads) and tells once per failure.
#
# What it cannot see: a failure at startup or at the "open in another app" dialog writes no rollout line
# (and a pane that never finished a turn has no id on record), so those stay "running"; `teamctl doctor
# --probe` (the Codex login) is the backstop for them. The pane's text is never read.

# _auth_error_epoch <rollout> — when the newest error/turn-complete line of the rollout is a refused login
# (the real shape, captured from codex-cli 0.174: a task_complete whose payload.error.codex_error_info is
# {"http_connection_failed":{"http_status_code":401}}; 403 and "unauthorized" count too; the older error event
# with codex_error_info "unauthorized" is kept): the epoch of that line. Nothing otherwise. A task_complete
# WITHOUT an error is the newest line when the login works again, so it clears. Only fields, never message text.
_auth_error_epoch() {
  tail -n 300 "$1" 2>/dev/null | "$JQ_BIN" -Rrn '
    def refused: . as $i | ($i == "unauthorized") or
      (($i | type) == "object" and (($i | has("unauthorized")) or
        ([$i | .. | objects | .http_status_code? | select(. == 401 or . == 403)] | length > 0)));
    [inputs | fromjson? | select(.type == "event_msg" and (.payload.type == "error" or .payload.type == "task_complete"))] | last // empty |
    select((.payload.type == "error" and (.payload.codex_error_info | refused)) or
           (.payload.type == "task_complete" and (.payload.error != null) and (.payload.error.codex_error_info | refused))) |
    (.timestamp // "" | sub("\\.[0-9]+"; "") | fromdateiso8601? // empty)' 2>/dev/null | sed -n 1p
}

# auth_tell <role> <pane-start-epoch> <error-epoch> — ONE message per failure, a failure being one pane start
# that cannot sign in (an agent that fails keeps writing a new error line for every prompt; that is the same
# failure). To the team's lead (the founder when the lead itself is the one that failed), to the human's own
# store inbox ($WOLFMUX_HUMAN, the route lib/ask.sh uses) and as the banner of the attached terminal. mkdir is
# the test-and-set, as in stall_tell; it is given back when nobody could be told, so the next look tries again.
auth_tell() {
  local role="$1" key="$2" at="$3" team identity to body dir since rc=1 human="${WOLFMUX_HUMAN:-human}" subject
  team="${TEAM:-${WOLFMUX_TEAM:-$WOLFMUX_DEFAULT_TEAM}}"
  identity="$(team_identity "$team" "$role")"
  dir="$STATE_DIR/auth"
  /bin/mkdir "$dir/told.$role.$key" 2>/dev/null || return 1
  since="$(date -u -r "$at" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || printf '%s' "$at")"
  if [ "$role" = "$WOLFMUX_LEAD_ROLE" ]; then
    to="$(reg_field "$role" spawned_by 2>/dev/null || true)"
    case "$to" in "" | operator) to="" ;; esac
  else
    to="$(team_identity "$team" "$WOLFMUX_LEAD_ROLE")"
  fi
  subject="$role: Codex login failed since $since"
  body="$role cannot sign in to Codex: its login was refused (revoked or expired) at $since, and every prompt it gets ends in an error. It looks alive to tmux. Mail typed into it is lost until it is started again.
Nothing here can sign in for you. In a terminal: codex login
Then bring it back in its own conversation: teamctl restart $role --continue$([ "$team" = "$WOLFMUX_DEFAULT_TEAM" ] || printf ' --team %s' "$team")
Or every failed agent of the team at once: teamctl restart --auth-failed$([ "$team" = "$WOLFMUX_DEFAULT_TEAM" ] || printf ' --team %s' "$team")
(a pane that is running keeps the old login until it is restarted)"
  if [ -n "$to" ] && memory_store_lead_message "$to" "$identity" "$subject" "$body" >/dev/null 2>&1; then rc=0; fi
  if store_msg_create "$identity" "$human" "$subject" "$body" >/dev/null 2>&1; then rc=0; fi
  if notify_wanted lead; then notify_deliver "$WOLFMUX_LEAD_MARK $team/$role: Codex login failed (codex login, then teamctl restart $role --continue)" >/dev/null 2>&1 || true; rc=0; fi
  if [ "$rc" -ne 0 ]; then /bin/rmdir "$dir/told.$role.$key" 2>/dev/null || true; return 1; fi
  event_log auth "$role" "Codex sign-in refused since $since; told ${to:-the human}" 2>/dev/null || true
  return 0
}

# auth_scan — one look over the loaded team's running Codex agents. Prints the roles it told about. Never fails.
# Who runs it: stall_scan, so the three lookers of this file (teamctl status, the lead's wake waiter, the lead's
# tenth tool call). At most once per WOLFMUX_AUTH_LOOK seconds (default 30) per team: a stamp file's time. It
# reads only the rollout of each Codex agent's own id (its path is remembered in auth/.path.<role>, so the
# sessions folder is searched once per agent, not on every look), and only when that file changed.
auth_scan() {
  local role dir id rollout launched key seen err state_pane SESSION look last stamp
  [ -d "$STATE_DIR/agents" ] && [ -f "$STATE_DIR/meta.json" ] || return 0 # a team being destroyed gets no new folder
  declare -F codex_rollout_of >/dev/null 2>&1 || return 0
  dir="$STATE_DIR/auth"
  /bin/mkdir -p "$dir" 2>/dev/null || return 0
  stamp="$dir/.looked"
  look="$(_stall_number "${WOLFMUX_AUTH_LOOK:-}" 30)"
  last="$(stat -f %m "$stamp" 2>/dev/null || stat -c %Y "$stamp" 2>/dev/null || printf 0)"
  case "$last" in "" | *[!0-9]*) last=0 ;; esac
  [ $(($(now_epoch) - last)) -ge "$look" ] || return 0
  : >"$stamp" 2>/dev/null || return 0
  SESSION="$(session_name_for_project 2>/dev/null)" || return 0
  for role in $(reg_list 2>/dev/null); do
    [ "$(reg_field "$role" family 2>/dev/null || true)" = "codex" ] || continue
    state_pane="$(tm_pane_state "$(tm_pane_for_role "$SESSION" "$role" 2>/dev/null || true)" 2>/dev/null || true)"
    [ "$state_pane" = "running" ] || continue
    id="$(reg_field "$role" session_id 2>/dev/null || true)"
    [ -n "$id" ] || continue
    rollout="$(/bin/cat "$dir/.path.$role" 2>/dev/null || true)"
    case "$rollout" in *"-$id.jsonl") [ -f "$rollout" ] || rollout="" ;; *) rollout="" ;; esac
    if [ -z "$rollout" ]; then
      rollout="$(codex_rollout_of "$id")" || continue
      printf '%s\n' "$rollout" >"$dir/.path.$role"
    fi
    launched="$(stat -f %m "$(run_dir "$role")/launched" 2>/dev/null || printf 0)"
    key="$(stat -f %m "$rollout" 2>/dev/null || printf 0).$launched"
    seen="$(/bin/cat "$dir/.seen.$role" 2>/dev/null || true)"
    [ "$seen" != "$key" ] || continue
    printf '%s\n' "$key" >"$dir/.seen.$role"
    err="$(_auth_error_epoch "$rollout")"
    case "$err" in "" | *[!0-9]*) err="" ;; esac
    # An error from before this pane started is the last pane's: a relaunch on the same rollout is a new try.
    if [ -n "$err" ] && [ "$err" -ge "$launched" ]; then
      printf '%s\n' "$err" >"$dir/$role"
      auth_tell "$role" "$launched" "$err" && printf '%s\n' "$role"
    else
      /bin/rm -f "$dir/$role"
      /bin/rm -rf "$dir/told.$role."* # a later failure of this pane is a new failure
    fi
  done
  return 0
}

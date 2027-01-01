#!/bin/bash
# finish.sh — a finished team takes itself off the books, and a team that is not finished says
# what it holds.
#
# lib/reclaim.sh takes a finished LANE. What it leaves is the team around the lanes: the lead's
# record, the state directory, a session, and the lanes that were kept on purpose. On
# 2026-10-14 eleven of twenty-one teams on this machine were orphaned like that and nothing said
# so. This file does two things about it, and the second is the larger:
#
#   1  `teamctl finish` — the lead's way to say "we are done". It is the ONLY thing that may
#      take a team. It parks every lane, asks every lane the eight gates of lib/reclaim.sh, and
#      when no lane is left and no task of the team is open, the team goes: records, state
#      directory, session. When something still holds it, the session ends all the same and
#      the team stays, with the reason; the next `teamctl reclaim --all-teams` finishes it once
#      what held it is gone.
#
#   2  a team that cannot go says WHY, in `teamctl teams`, in one line of the dashboard and in
#      the status bar. Unreclaimable is acceptable; invisible is not.
#
# The rule that decides it (the lead's decision, 2026-10-14, recorded on the stage-4 bead):
# a lead that is not running is not evidence that its team finished. A crashed lead and a
# finished one look the same from outside, and a crashed lead with a tidy bead list is
# exactly the team that must survive. `teamctl stop` promises in writing to keep the record
# ("bring it back with: teamctl restart"), and a lead that closes every bead and parks for the
# night is the tidiest lead there is. So `stop` and a plain `destroy` leave a record of HOW the
# lead's session ended (lead-end.json) — and that record is evidence for the reason text only.
# It authorises nothing. Only `finish` does, and no record means not finished.
#
# What finish never does: delete a lane any gate keeps, delete a transcript (the lead's
# conversation id goes into the ledger, so `claude --resume <id>` still works), or take a team
# whose Beads cannot be asked.

_FINISH_US="$(printf '\037')"

# team_end_file — where the lead's last end is written down
team_end_file() { printf '%s/lead-end.json\n' "$STATE_DIR"; }

# finish_log_file — what finish said, for when the pane it said it in is gone (machine-wide:
# the team's own state directory may be gone too)
finish_log_file() { printf '%s/state/finish.log\n' "$WOLFMUX_DATA"; }

# finish_by — who is acting, as Beads names them: <team>.lead, a founder's identity, or operator
finish_by() {
  local by
  by="$(caller_identity 2>/dev/null || true)"
  printf '%s\n' "${by:-operator}"
}

# team_end_note <how> — write down how the lead's session is being ended: finish, stop or
# destroy. Called BEFORE the command touches a pane: a lead that ends its own session takes
# the hangup with it, and whatever comes after kill-pane may never run (common.sh: exit 129).
# Never fails the command it is in.
team_end_note() {
  local sid
  [ -d "$STATE_DIR" ] || return 0
  sid="$(reg_field "$WOLFMUX_LEAD_ROLE" session_id 2>/dev/null || true)"
  { "$JQ_BIN" -n --arg ts "$(now_iso)" --arg how "$1" --arg by "$(finish_by)" --arg session "$sid" \
    '{ts: $ts, how: $how, by: $by, session: (if $session == "" then null else $session end)}' |
    _reg_write_atomic "$(team_end_file)"; } 2>/dev/null || true
}

# team_end_clear — a new session of the lead: the last one's end no longer describes the team
team_end_clear() { /bin/rm -f "$(team_end_file)" "$(team_down_file)" 2>/dev/null || true; }

# --- a finish by somebody who is not the team's lead (t80 #2, #3) ---------------------------------
# Its founder, or the granted CTO lead, may finish a team whose lead is not running. Finish closes every
# pane, ends the session and deletes the team's records, the lead's conversation id among them. So for
# them it takes only a team that is truly over: no pane of its session is alive, nothing holds it (the dry
# run would say "would finish"), and its lead has been down for FINISH_QUIET_MIN minutes, so a restart, a
# rotation or a crash window is not mistaken for an end. The lead's conversation id is written to the
# project's steward.jsonl first. Asked again under the team's lock. You (the human) are not held to this.
# A fixed constant (t80 r2 B): it guards against the caller, so the caller's environment never sets it.
FINISH_QUIET_MIN=10

# team_down_file — when a finish by another first found the lead down, for a lead that ended without
# a stop on record (a crash: lead-end.json is written by stop, destroy and finish only)
team_down_file() { printf '%s/lead-down.json\n' "$STATE_DIR"; }

_finish_epoch() { date -j -u -f '%Y-%m-%dT%H:%M:%SZ' "$1" +%s 2>/dev/null; }

# team_lead_down_ts — read only: the time on record since which the lead is down (its stop, else when a
# finish by another first found it down), empty when neither is on record
team_lead_down_ts() {
  local ts=""
  [ ! -f "$(team_end_file)" ] || ts="$("$JQ_BIN" -r '.ts // empty' "$(team_end_file)" 2>/dev/null || true)"
  [ -n "$ts" ] || [ ! -f "$(team_down_file)" ] || ts="$("$JQ_BIN" -r '.ts // empty' "$(team_down_file)" 2>/dev/null || true)"
  printf '%s\n' "$ts"
}

# team_lead_down_since — the epoch since which the loaded team's lead is known to be down: the time of
# its stop on record, else the time a finish by another first found it down (written now when neither)
team_lead_down_since() {
  local ts
  ts="$(team_lead_down_ts)"
  if [ -z "$ts" ]; then
    ts="$(now_iso)"
    { "$JQ_BIN" -n --arg ts "$ts" --arg by "$(finish_by)" '{ts: $ts, seen_by: $by}' | _reg_write_atomic "$(team_down_file)"; } 2>/dev/null || true
  fi
  _finish_epoch "$ts" || now_epoch
}

# finish_live_pane — the first pane of the loaded team's session that is alive, empty when none
finish_live_pane() {
  local p
  for p in $(tm_panes_all "$SESSION"); do
    if [ "$(tm_pane_state "$p")" = "running" ]; then
      printf '%s\n' "$p"
      return 0
    fi
  done
}

# finish_by_other_check — die 77, with nothing touched, unless a finish by another may go ahead
finish_by_other_check() {
  local p since age
  [ -n "${FOUNDER_ACTING:-}${CTO_ACTING:-}" ] || return 0
  p="$(finish_live_pane)"
  [ -z "$p" ] || die "'teamctl finish' was not done: pane $p of team '$TEAM' is alive, and only its own lead or you finish a team with work running. Nothing was touched." 77
  finish_by_other_quiet_and_clear
  finish_record_conversation
}

# finish_by_other_quiet_and_clear [locked] — die 77, nothing touched, unless the lead has been down for
# FINISH_QUIET_MIN minutes and the dry run finds nothing that holds the team. Asked before the lock and
# again under it (t80 r2 D): with "locked" the caller holds the team's lock, which is released before the
# die, and the dry run (which takes the lock to note a lane's hold) runs with the lock already ours.
finish_by_other_quiet_and_clear() {
  local since age locked="${1:-}"
  since="$(team_lead_down_since)"
  age=$(($(now_epoch) - since))
  if [ "$age" -lt $((FINISH_QUIET_MIN * 60)) ]; then
    [ -z "$locked" ] || lock_release
    die "'teamctl finish' was not done: the lead of team '$TEAM' has been down for $((age / 60)) of the $FINISH_QUIET_MIN minutes asked of a finish by anyone but its lead (a restart or a crash window is not an end). Nothing was touched; try again later." 77
  fi
  if ! (if [ -n "$locked" ]; then lock_acquire() { :; }; lock_release() { :; }; fi
    reclaim_team 0 "  " >/dev/null 2>&1 && team_reason "$RECLAIM_HOLD_N" "$RECLAIM_HOLD_LIST" && [ "$TEAM_CLEAR" -eq 1 ]); then
    [ -z "$locked" ] || lock_release
    die "'teamctl finish' was not done: something still holds team '$TEAM' (teamctl finish --dry-run says what), and anyone but its lead finishes only a team nothing holds. Nothing was touched." 77
  fi
}

# finish_record_conversation — one steward.jsonl line with the lead's conversation id, before the
# records that hold it are deleted; a line that cannot be written stops the finish
finish_record_conversation() {
  local file sid
  file="$(steward_log_file)"
  sid="$(reg_field "$WOLFMUX_LEAD_ROLE" session_id 2>/dev/null || true)"
  [ -n "$sid" ] || sid="$(meta_get lead_session 2>/dev/null || true)"
  /bin/mkdir -p "$PROJECT_STATE" 2>/dev/null || true
  if ! {
    "$JQ_BIN" -cn --arg ts "$(now_iso)" --arg by "${CTO_ACTING:-${FOUNDER_ACTING:-}}" --arg team "$TEAM" --arg session "$sid" \
      '{ts: $ts, kind: "finish", steward: $by, team: $team, command: "finish", role: "", lead_session: (if $session == "" then null else $session end)}' >>"$file"
  } 2>/dev/null; then
    die "'teamctl finish' was not done: the record of the lead's conversation cannot be written ($(short_path "$file")). Nothing was touched."
  fi
}

# team_end_how — finish | stop | destroy | nothing: what the record says
team_end_how() {
  [ -f "$(team_end_file)" ] || return 0
  "$JQ_BIN" -r '.how // empty' "$(team_end_file)" 2>/dev/null || true
}

# _finish_when <iso ts> — "11:40Z" today, "2026-10-13 10:34Z" on another day (UTC both)
_finish_when() {
  local ts="$1" day time
  day="${ts%%T*}"
  time="${ts#*T}"
  time="${time%:*}Z"
  case "$time" in [0-9][0-9]:[0-9][0-9]Z) ;; *) printf '%s\n' "$ts"; return 0 ;; esac
  if [ "$day" = "$(date -u +%Y-%m-%d)" ]; then printf '%s\n' "$time"; else printf '%s %s\n' "$day" "$time"; fi
}

# _finish_who <by> <the lead's own identity> — "itself", "you", or the identity
_finish_who() {
  if [ "$1" = "operator" ] || [ -z "$1" ]; then printf 'you\n'
  elif [ "$1" = "$2" ] || [ "$1" = "$WOLFMUX_LEAD_ROLE" ]; then printf 'itself\n'
  else printf '%s\n' "$1"; fi
}

# team_end_words — how the lead's last session ended, in the words a reason line uses.
# Sets TEAM_END_HOW, TEAM_END_BY and TEAM_END_TS (empty when nothing says).
#
# lead-end.json first. A team older than it has its own event log: a `stop` of the lead, or a
# `destroy`, written there by teamctl at the time, is a record too. Nothing else is: when
# neither says anything, the line says that there is no record, and never guesses which of a
# crash, a kill-server or a reboot it was.
team_end_words() {
  local file line type lead who
  TEAM_END_HOW="" TEAM_END_BY="" TEAM_END_TS=""
  lead="$(team_identity "${TEAM:-$WOLFMUX_DEFAULT_TEAM}" "$WOLFMUX_LEAD_ROLE")"
  file="$(team_end_file)"
  if [ -f "$file" ]; then
    # The unit separator, not a tab: an empty field would vanish in `read` (see dash_team_records)
    line="$("$JQ_BIN" -r '[.how // "", .by // "", .ts // ""] | join("\u001f")' "$file" 2>/dev/null || true)"
    TEAM_END_HOW="${line%%"$_FINISH_US"*}"
    line="${line#*"$_FINISH_US"}"
    TEAM_END_BY="${line%%"$_FINISH_US"*}"
    TEAM_END_TS="${line#*"$_FINISH_US"}"
  fi
  if [ -z "$TEAM_END_HOW" ] && [ -f "$STATE_DIR/events.jsonl" ]; then
    # The last thing that happened to the lead. A start or a restart after a stop means the
    # stop no longer describes it.
    line="$(grep -E '"type":"(stop|start|restart)","role":"lead"|"type":"destroy"' "$STATE_DIR/events.jsonl" 2>/dev/null | tail -n 1 || true)"
    if [ -n "$line" ]; then
      type="$(printf '%s' "$line" | "$JQ_BIN" -r '.type // empty' 2>/dev/null || true)"
      case "$type" in
        stop | destroy)
          TEAM_END_HOW="$type"
          TEAM_END_BY="$(printf '%s' "$line" | "$JQ_BIN" -r '.by // empty' 2>/dev/null || true)"
          TEAM_END_TS="$(printf '%s' "$line" | "$JQ_BIN" -r '.ts // empty' 2>/dev/null || true)"
          ;;
      esac
    fi
  fi
  who="$(_finish_who "$TEAM_END_BY" "$lead")"
  case "$TEAM_END_HOW" in
    stop)
      case "$who" in
        itself) printf 'lead stopped itself %s\n' "$(_finish_when "$TEAM_END_TS")" ;;
        *) printf 'lead stopped by %s %s\n' "$who" "$(_finish_when "$TEAM_END_TS")" ;;
      esac
      ;;
    destroy | finish)
      case "$who" in
        itself) printf 'lead ran teamctl %s %s\n' "$TEAM_END_HOW" "$(_finish_when "$TEAM_END_TS")" ;;
        *) printf '%s ran teamctl %s %s\n' "$who" "$TEAM_END_HOW" "$(_finish_when "$TEAM_END_TS")" ;;
      esac
      ;;
    *) printf 'no record of how the lead ended (crash, kill or reboot)\n' ;;
  esac
}

# --- every open task of the project: finish's own question to Beads -------------------
# NOT reclaim_beads_load. That one asks about a team's CURRENT worker lanes and nothing else,
# which is right for a lane and wrong for a team: the lead's own tasks, and the tasks of a
# lane that was removed and given new work, are not in its answer. Read from it, a team whose
# lead still has a task open would say "0 tasks open" and be finished with work left.
#
# So finish asks its own question, once per project per run: every bead that is not closed
# and not a message. It is bounded, as reclaim's is: 241 beads, 0.9 MB and about a second on
# 2026-10-15 for the busiest project here (the whole store was 1,465). An answer that reaches
# the limit is "cannot tell", and the team stays.
TEAM_BEADS_LIMIT=2000
TEAM_BEADS_FILE=""
TEAM_BEADS_AT=""
TEAM_BEADS_DOWN=""
TEAM_BEADS_DOWN_AT=""

# team_beads_forget — drop the answer. Called when a run that asked ends.
team_beads_forget() {
  [ -z "$TEAM_BEADS_FILE" ] || /bin/rm -f "$TEAM_BEADS_FILE"
  TEAM_BEADS_FILE=""
  TEAM_BEADS_AT=""
}

# _team_beads_down <why> — Beads cannot be asked about this project, for the rest of the run.
_team_beads_down() {
  TEAM_BEADS_DOWN="$1"
  TEAM_BEADS_DOWN_AT="$ROOT"
  RECLAIM_WHY="cannot ask $(store_label) ($1)"
  return 1
}

# team_beads_load — every bead of the project that is not closed and not a message, asked
# once per project per run. Sets TEAM_BEADS_FILE (a JSON array), or returns 1 with RECLAIM_WHY
# set: when bd is missing, fails, does not answer in time, says something that cannot be
# read, or stops at the limit. Every one of those keeps the team. A project where reclaim
# already found Beads down is not asked again: the same bd would make it wait the same limit.
team_beads_load() {
  local out rc=0 count
  if [ "$TEAM_BEADS_AT" = "$ROOT" ] && [ -n "$TEAM_BEADS_FILE" ] && [ -f "$TEAM_BEADS_FILE" ]; then return 0; fi
  if [ -n "$TEAM_BEADS_DOWN" ] && [ "$TEAM_BEADS_DOWN_AT" = "$ROOT" ]; then
    RECLAIM_WHY="cannot ask $(store_label) ($TEAM_BEADS_DOWN)"
    return 1
  fi
  if [ -n "${RECLAIM_BEADS_DOWN:-}" ] && [ "${RECLAIM_BEADS_DOWN_AT:-}" = "$ROOT" ]; then
    RECLAIM_WHY="cannot ask $(store_label) ($RECLAIM_BEADS_DOWN)"
    return 1
  fi
  team_beads_forget
  if [ "$(store_kind)" = "native" ]; then
    # v1.24.0: a native store is a local file; reclaim_native_tasks reads it in bd's shape.
    out="$(/usr/bin/mktemp "${TMPDIR:-/tmp}/wolfmux-finish.XXXXXX" 2>/dev/null || true)"
    [ -n "$out" ] || { _team_beads_down "no scratch file could be made in ${TMPDIR:-/tmp}" || return 1; }
    reclaim_scratch_done "$out"
    reclaim_native_tasks "$out.beads" "open,in_progress,blocked,review" || { _team_beads_down "the native store could not be read" || return 1; }
    TEAM_BEADS_FILE="$out.beads"
    TEAM_BEADS_AT="$ROOT"
    return 0
  fi
  [ -n "$BD_BIN" ] || { _team_beads_down "bd is not installed" || return 1; }
  if [ ! -e "$ROOT/.beads" ] && [ -z "${BEADS_DIR:-}" ]; then
    _team_beads_down "no Beads workspace in $(short_path "$ROOT")" || return 1
  fi
  out="$(/usr/bin/mktemp "${TMPDIR:-/tmp}/wolfmux-finish.XXXXXX" 2>/dev/null || true)"
  [ -n "$out" ] || { _team_beads_down "no scratch file could be made in ${TMPDIR:-/tmp}" || return 1; }
  info "finish: asking Beads which tasks of the project are open (it gets $RECLAIM_ASK_SECONDS s to answer)"
  reclaim_ask "$RECLAIM_ASK_SECONDS" "$out" "$ROOT" "$BD_BIN" query "status!=closed AND type!=message" --all --limit "$TEAM_BEADS_LIMIT" --json || rc=$?
  if [ "$rc" -eq 124 ]; then
    reclaim_scratch_done "$out"
    _team_beads_down "bd did not answer in $RECLAIM_ASK_SECONDS s" || return 1
  fi
  if [ "$rc" -ne 0 ]; then
    rc="bd failed, exit $rc$(reclaim_said "$out")"
    reclaim_scratch_done "$out"
    _team_beads_down "$rc" || return 1
  fi
  # Read the way reclaim_beads_load reads its answer: a bare array, or a wrapped one.
  if ! "$JQ_BIN" -c 'if type == "array" then . elif type == "object" and (.issues | type) == "array" then .issues else error("neither a list nor a wrapped list") end
        | if all(.[]; type == "object") then . else error("a list of something else") end' "$out" >"$out.beads" 2>/dev/null; then
    reclaim_scratch_done "$out"
    /bin/rm -f "$out.beads"
    _team_beads_down "its answer could not be read" || return 1
  fi
  reclaim_scratch_done "$out"
  count="$("$JQ_BIN" -r 'length' "$out.beads" 2>/dev/null || true)"
  case "${count:-x}" in "" | *[!0-9]*)
    /bin/rm -f "$out.beads"
    _team_beads_down "its answer could not be read" || return 1
    ;;
  esac
  if [ "$count" -ge "$TEAM_BEADS_LIMIT" ]; then
    /bin/rm -f "$out.beads"
    _team_beads_down "its answer stopped at $TEAM_BEADS_LIMIT open beads, and a task of this team could be past that" || return 1
  fi
  TEAM_BEADS_FILE="$out.beads"
  TEAM_BEADS_AT="$ROOT"
  return 0
}

# team_tasks_open — every task of the LOADED team that is not closed, from finish's own answer
# (team_beads_load). Sets TEAM_TASKS_OPEN (a count) and TEAM_TASKS_IDS (the first three ids),
# or returns 1 with RECLAIM_WHY set.
#
# A task of the team is one assigned to any of its members, as Beads names them: every
# <team>.<role> of a named team, whether that role is still on record or not (a lane that was
# reclaimed can still be given new work), the lead included. The first team's members carry
# bare names, so there it is every role on record, every role its event log has seen, and the
# lead. A message is not a task.
team_tasks_open() {
  local names out
  TEAM_TASKS_OPEN="" TEAM_TASKS_IDS=""
  team_beads_load || return 1
  if [ "${TEAM:-$WOLFMUX_DEFAULT_TEAM}" = "$WOLFMUX_DEFAULT_TEAM" ]; then
    names="$({
      printf '%s\n' "$WOLFMUX_LEAD_ROLE"
      reg_list 2>/dev/null || true
      "$JQ_BIN" -r '.role // empty' "$STATE_DIR/events.jsonl" 2>/dev/null || true
    } | awk 'NF && !seen[$0]++' | "$JQ_BIN" -R . | "$JQ_BIN" -sc . 2>/dev/null || true)"
    [ -n "$names" ] || names='["lead"]'
    out="$("$JQ_BIN" -r --argjson names "$names" '[.[] | select((.assignee // "") as $a | $names | index($a))
      | select((.issue_type // "task") != "message" and (.status // "open") != "closed") | .id]
      | "\(length) \(.[0:3] | join(", "))"' "$TEAM_BEADS_FILE" 2>/dev/null || true)"
  else
    out="$("$JQ_BIN" -r --arg p "$TEAM." '[.[] | select((.assignee // "") | startswith($p))
      | select((.issue_type // "task") != "message" and (.status // "open") != "closed") | .id]
      | "\(length) \(.[0:3] | join(", "))"' "$TEAM_BEADS_FILE" 2>/dev/null || true)"
  fi
  case "${out%% *}" in
    "" | *[!0-9]*)
      RECLAIM_WHY="cannot ask $(store_label) (its answer could not be read)"
      return 1
      ;;
  esac
  TEAM_TASKS_OPEN="${out%% *}"
  TEAM_TASKS_IDS="${out#* }"
  if [ "$TEAM_TASKS_OPEN" -gt 3 ]; then TEAM_TASKS_IDS="$TEAM_TASKS_IDS and $((TEAM_TASKS_OPEN - 3)) more"; fi
  return 0
}

# team_reason <lanes held> <what holds them> — the reason line: how the lead ended, the tasks,
# the lanes. Asks Beads (once per project per run). Sets TEAM_WHY, and TEAM_CLEAR=1 when
# nothing holds the team: no task open, Beads answered, no lane left.
team_reason() {
  local held="$1" list="$2" tasks
  TEAM_CLEAR=0
  if team_tasks_open; then
    tasks="$(reclaim_count "$TEAM_TASKS_OPEN" "task open" "tasks open")"
    if [ "$TEAM_TASKS_OPEN" -gt 0 ]; then tasks="$tasks: $TEAM_TASKS_IDS"; fi
  else
    tasks="tasks unknown ($RECLAIM_WHY)"
  fi
  TEAM_WHY="$(team_end_words), $tasks, $(reclaim_count "$held" "lane held" "lanes held")${list:+: $list}"
  if [ "${TEAM_TASKS_OPEN:-x}" = "0" ] && [ "$held" -eq 0 ]; then TEAM_CLEAR=1; fi
  return 0
}

# team_lanes_on_record — the lanes the LOADED team still has, as `teamctl teams` sees them:
# what the last check of each one wrote into its record, never a new question (no git, no gh).
# Sets TEAM_LANES (a count) and TEAM_LANE_LIST ("role (why); role (why)").
team_lanes_on_record() {
  local role why
  TEAM_LANES=0 TEAM_LANE_LIST=""
  [ -n "${SESSION:-}" ] || SESSION="$(session_name_for_project)"
  for role in $(reg_list); do
    [ "$(reg_field "$role" kind 2>/dev/null || true)" = "worker" ] || continue
    TEAM_LANES=$((TEAM_LANES + 1))
    if disk_lane_running "$role"; then
      why="running"
    else
      why="$(reg_field "$role" hold_why 2>/dev/null || true)"
      [ -n "$why" ] || why="not checked yet: teamctl reclaim --dry-run"
    fi
    TEAM_LANE_LIST="$TEAM_LANE_LIST${TEAM_LANE_LIST:+; }$role ($why)"
  done
}

# finish_log <line> — one line in the finish log, stamped, never failing
finish_log() {
  local file
  file="$(finish_log_file)"
  /bin/mkdir -p "$(dirname "$file")" 2>/dev/null || true
  { printf '%s %s/%s: %s\n' "$(now_iso)" "${PROJECT_KEY:-?}" "${TEAM:-?}" "$1" >>"$file"; } 2>/dev/null || true
}

# finish_say <line> — said, and written to the finish log: the pane it is said in may be the
# one this command is about to close
finish_say() {
  say "$1"
  finish_log "$1"
}

# team_removal_log <trigger> <reason> — the team's line in the machine-wide ledger
# (reclaimed.jsonl, beside the lanes'), written BEFORE anything of it is deleted. A team's own
# event log goes with the team; this line is what is left. Returns 1 when it cannot be written.
team_removal_log() {
  local file
  file="$(disk_reclaim_log_file)"
  /bin/mkdir -p "$(dirname "$file")" 2>/dev/null || true
  [ -n "$JQ_BIN" ] || return 1
  team_end_words >/dev/null
  {
    "$JQ_BIN" -cn --arg ts "$(now_iso)" --arg project "${PROJECT_KEY:-}" --arg team "${TEAM:-}" --arg root "${ROOT:-}" \
      --arg trigger "$1" --arg reason "$2" --arg by "$(finish_by)" --arg session "${SESSION:-}" \
      --arg lead_session "$(reg_field "$WOLFMUX_LEAD_ROLE" session_id 2>/dev/null || true)" \
      --arg end_how "$TEAM_END_HOW" --arg end_by "$TEAM_END_BY" --arg end_ts "$TEAM_END_TS" \
      '{ts: $ts, event: "team-destroyed", project: $project, team: $team, root: $root, trigger: $trigger, by: $by,
        took: "records state-directory session", reason: $reason, session: $session,
        lead_session: (if $lead_session == "" then null else $lead_session end),
        lead_end: (if $end_how == "" then null else {how: $end_how, by: $end_by, ts: $end_ts} end)}' \
      >>"$file"
  } 2>/dev/null
}

# finish_lead_unseen — prints the first process of the lead that still runs outside the lead's pane (it outlived its
# pane, or a restart), as destroy_live_process does; nothing when there is none. What runs in the pane is no
# hindrance: the session ends last, and a lead may finish its own team.
finish_lead_unseen() {
  local pane shown="" pid
  pane="$(tm_pane_for_role "$SESSION" "$WOLFMUX_LEAD_ROLE" 2>/dev/null || true)"
  if [ -n "$pane" ]; then shown="$(tmx display-message -p -t "$pane" '#{pane_pid}' 2>/dev/null || true)"; fi
  pid="$(agent_processes "$WOLFMUX_LEAD_ROLE" | awk -v shown="$shown" '$1 != shown && !seen++ { print $1 }')"
  if [ -n "$pid" ]; then _destroy_process_say "$WOLFMUX_LEAD_ROLE" "$pid"; fi
}

# team_finish_remove <trigger> <indent> — take the LOADED team off the books: its records, its
# state directory, its session. The caller has judged it (team_reason, TEAM_CLEAR=1) and does
# NOT hold the team's lock. Returns 1, with TEAM_WHY set and nothing touched, when a lane came
# back on record meanwhile, the lead runs where tmux does not show it, or the ledger cannot be written. Returns 0 STILL HOLDING the lock (t80 r3
# #4): the caller kills the session, then calls finish_unlock.
#
# The session is NOT ended here; finish_end_session does that, as the caller's very last act.
team_finish_remove() {
  local trigger="$1" indent="$2" role live
  FINISH_LEAD_BACK=""
  lock_acquire
  for role in $(reg_list); do
    if [ "$(reg_field "$role" kind 2>/dev/null || true)" = "worker" ]; then
      lock_release
      TEAM_WHY="lane $role is on record again"
      return 1
    fi
  done
  if ! acting_still_holds; then # t80 #3: its lead (or founder) came back while the lanes went
    lock_release
    TEAM_WHY="its lead (or its founder) is running again"
    FINISH_LEAD_BACK=1
    return 1
  fi
  live="$(finish_lead_unseen)"
  if [ -n "$live" ]; then
    lock_release
    TEAM_WHY="the lead still runs ($live), and tmux does not show it. End that process yourself: $(destroy_way_out "$live")"
    return 1
  fi
  if ! team_removal_log "$trigger" "$TEAM_WHY"; then
    lock_release
    TEAM_WHY="the ledger cannot be written ($(short_path "$(disk_reclaim_log_file)"))"
    return 1
  fi
  for role in $(reg_list); do reg_delete "$role"; done
  # As _purge_team, plus what it leaves: the notices (inbox/) and the lead's end. The first
  # team's directory is also the parent of the named teams: its files go, never teams/.
  # run/ (v1.24.0, lib/hooks.sh): reg_delete empties run/<role>; the empty run/ kept the rmdir below from working.
  # auth/ (v1.29.x, auth_scan in lib/stall.sh) goes too, for the same reason.
  /bin/rm -rf "$STATE_DIR/agents" "$STATE_DIR/approvals" "$STATE_DIR/settings" "$STATE_DIR/nudge" "$STATE_DIR/inbox" "$STATE_DIR/run" "$STATE_DIR/auth"
  /bin/rm -f "$STATE_DIR/events.jsonl" "$STATE_DIR/meta.json" "$STATE_DIR/disk-kb" "$STATE_DIR/disk-parked-kb" "$(team_end_file)"
  # t80 r3 #4: the lock stays held on success: the caller kills the session and then calls
  # finish_unlock, so no lead can start between the last check and the kill. The state
  # directory (which holds the lock) is removed there.
  /bin/rmdir "$WORKTREES_DIR" 2>/dev/null || true
  if [ -n "${FOUNDER_ACTING:-}" ]; then
    (team_paths "$(caller_team | sed "s/^\$/$WOLFMUX_DEFAULT_TEAM/")" && event_log finish "" "finished team $TEAM, which it founded") || true
  fi
  return 0
}

# finish_by_other_lead_back — t80 r2 A: a finish by another (founder, CTO) that did not take the team
# asks once more, under the lock, whether the team's lead (or founder) came back while the lanes went
# (between the first lock and team_finish_remove's). If so the session is NOT ended (the new lead is in
# it), the "finish" end this command wrote is taken back so no later sweep finishes the team, and it
# exits 77. Nothing to do for the team's own lead or the human.
finish_by_other_lead_back() {
  [ -n "${FOUNDER_ACTING:-}${CTO_ACTING:-}" ] || return 0
  lock_acquire
  if [ -z "${FINISH_LEAD_BACK:-}" ] && acting_still_holds; then
    return 0 # t80 r3 #4: the lock stays held through finish_end_session's kill
  fi
  if [ "$(team_end_how)" = "finish" ]; then team_end_clear; fi
  lock_release
  finish_log "finish by $(finish_by) stopped: the team's lead (or founder) is running again; its session was left alone"
  die "'teamctl finish' was not done: the lead (or founder) of team '$TEAM' is running again, and the team is theirs. Its session was not ended and the team stays; lanes already removed are in $(short_path "$(disk_reclaim_log_file)")." 77
}

# finish_end_session — end the LOADED team's session, as the very last act of the command.
# finish may be run by the lead from a pane of that very session; killing it hangs up on the
# lead, its shell and the pipe this command writes to. Everything that matters has happened by
# now, and what is left is made to survive the hangup: HUP and PIPE are ignored, and the
# output goes to the finish log instead of a terminal that is about to close.
#
# t80 r3 #4: the caller may still hold the team's lock (team_finish_remove, finish_by_other_lead_back
# keep it on success); it is released only after the kill, by finish_unlock.
finish_end_session() {
  if ! tm_session_exists "$SESSION"; then
    finish_unlock
    return 0
  fi
  finish_log "ending session $SESSION"
  trap '' HUP PIPE
  exec >>"$(finish_log_file)" 2>&1
  tmx kill-session -t "=$SESSION" 2>/dev/null || true
  finish_unlock
  finish_log "session $SESSION ended"
}

# finish_unlock — release the team's lock if held (a no-op otherwise), then remove a named team's
# state directory if team_finish_remove emptied it (it held the lock until now).
finish_unlock() {
  lock_release
  if [ "$TEAM" != "$WOLFMUX_DEFAULT_TEAM" ]; then /bin/rmdir "$STATE_DIR" 2>/dev/null || true; fi # only when empty
}

# finish_park_all — park every lane of the LOADED team, as `teamctl stop` would one by one:
# its pane closed, its record stopped, its build output swept. Under the team's lock.
finish_park_all() {
  local role pane live
  for role in $(reg_list); do
    [ "$(reg_field "$role" kind 2>/dev/null || true)" = "worker" ] || continue
    pane="$(tm_pane_for_role "$SESSION" "$role" 2>/dev/null || true)"
    [ -n "$pane" ] || continue
    rotate_worker_start_cancel "$role"
    tmx kill-pane -t "$pane" 2>/dev/null || true
    if live="$(agents_outlive "$role")"; then
      # Its record stays as it is, so the check that follows holds the lane, and the lane the team.
      say "  $role: NOT parked, it still runs ($live) without its pane. End that process yourself: $(destroy_way_out "$live")"
      continue
    fi
    reg_set "$role" pane_id "" pane_pid "" pane_started "" pane_started_utc "" state stopped
    if disk_park_sweep "$role" finish; then
      say "  $role: parked, freed $(human_size "$DISK_FREED_KB") of build output ($DISK_CLEANED)"
    else
      say "  $role: parked"
    fi
    event_log stop "$role" "by teamctl finish"
  done
}

# finish_who_line <hint> — the dry run's last word. The dry run is open to anyone, the real command
# is not: it is reserved for the lead of the team (require_manager finish; while that lead is not
# running also its founder and the CTO team, never the orphan steward). The line names who may run
# it (team_may_act_list finish) and gives the "to take it" line only to a caller who may (#118). It
# does NOT ask the gate: the gate has no read-only form (an unproven caller's refusal writes an
# identity-refused stamp and an event), and a dry run changes nothing. finish_caller_may asks the
# same questions without writing anything. Wording only: the real command's gate decides.
finish_who_line() {
  local who
  if team_orphaned; then
    who="Its lead is not running; may run it now: $(team_may_act_list finish)"
  else
    if caller_is_you; then who="you"; else who="the human"; fi
    who="May run it: $who, $(team_identity "${TEAM:-$WOLFMUX_DEFAULT_TEAM}" "$WOLFMUX_LEAD_ROLE") (its lead)"
  fi
  local wait=""
  FINISH_MAY_OTHER=0
  if finish_caller_may; then
    [ "$FINISH_MAY_OTHER" -eq 0 ] || wait="$(finish_other_wait "$1")"
    printf "to take it: teamctl finish%s (you may run it%s). %s. This dry run is open to anyone; the real command is not.\n" "$1" "$wait" "$who"
  else
    printf "you may not run the real command (teamctl finish%s). %s. This dry run is open to anyone; the real command is not.\n" "$1" "$who"
  fi
}

# finish_other_wait <hint> — read only, for the dry run: what finish_by_other_check would still refuse
# a founder or the CTO lead for, as words after "you may run it" (" once <a live pane, the quiet time,
# something that holds the team: TEAM_CLEAR of this dry run>"); empty when nothing. No clock is
# written. With no stop and no first sighting on record the clock starts only at the first REAL finish
# by another (team_lead_down_since writes lead-down.json, and that finish is refused): the line says
# so, since every dry run before it would otherwise read "0 so far" for ever.
finish_other_wait() {
  local p ts since age reasons="" clock=""
  p="$(finish_live_pane)"
  [ -z "$p" ] || reasons="pane $p is no longer alive"
  ts="$(team_lead_down_ts)"
  if [ -z "$ts" ]; then
    clock=" $FINISH_QUIET_MIN minutes after a first real 'teamctl finish$1', which is refused that once and starts the clock: no stop of its lead is on record"
  else
    since="$(_finish_epoch "$ts" || true)"
    [ -n "$since" ] || since="$(now_epoch)"
    age=$(($(now_epoch) - since))
    if [ "$age" -lt $((FINISH_QUIET_MIN * 60)) ]; then
      reasons="${reasons:+$reasons, and }its lead has been down for $FINISH_QUIET_MIN minutes: $((age / 60)) so far"
    fi
  fi
  [ "${TEAM_CLEAR:-0}" -eq 1 ] || reasons="${reasons:+$reasons, and }nothing holds the team"
  if [ -n "$clock" ]; then
    printf '%s%s\n' "$clock" "${reasons:+, and once $reasons}"
  else
    printf '%s\n' "${reasons:+ once $reasons}"
  fi
}

# finish_caller_may — 0 when this caller would pass require_manager finish on the loaded team, asked
# without writing anything: not in a check run (the gate's own two tests: WOLFMUX_IN_CHECK, and
# operator_in_check_run as _policy_refuse_in_check reads it); proven in its pane; you (the human,
# when the human must be proven); the team's own lead; while that lead is not running its founder,
# or the CTO lead on a granted project when nobody running answers for the team. Never the orphan
# steward. FINISH_MAY_OTHER=1 for the founder or the CTO lead: finish_by_other_check still applies.
finish_caller_may() {
  local role team id founder
  [ -z "${WOLFMUX_IN_CHECK:-}" ] || return 1
  if type operator_in_check_run >/dev/null 2>&1 && operator_in_check_run; then
    [ "${OPERATOR_CHECK_WHY:-runner}" != runner ] && ! _policy_human_proof_on || return 1
  fi
  caller_resolve
  [ -z "$CALLER_NOT_HERE" ] || return 1
  role="$CALLER_ROLE"
  [ -n "$role" ] || { caller_no_role_proven; return; }
  [ "$role" = "$WOLFMUX_LEAD_ROLE" ] || return 1
  team="$(caller_team)"
  [ "${team:-$WOLFMUX_DEFAULT_TEAM}" != "${TEAM:-$WOLFMUX_DEFAULT_TEAM}" ] || return 0
  team_lead_running && return 1
  id="$(caller_identity)"
  founder="$(team_founder)"
  if [ "$founder" != "operator" ] && [ "$founder" = "$id" ] && founder_session_is_callers; then
    FINISH_MAY_OTHER=1
    return 0
  fi
  [ "$id" = cto.lead ] && _policy_cto_granted_here || return 1
  if [ "$founder" = cto.lead ] || { type cto_orphan_command >/dev/null 2>&1 && cto_orphan_command "$founder" finish && team_unanswered; }; then
    FINISH_MAY_OTHER=1
    return 0
  fi
  return 1
}

# --- teamctl finish [--dry-run] --------------------------------------------------------
FINISH_TAKES="every lane that passes the eight gates of teamctl reclaim; then the team itself (records, state directory, session) once no lane is left and no task of it is open. Never a transcript"

cmd_finish() {
  local dry=0 apply=1 hint="" doubt=""
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --dry-run) dry=1 ;;
      *) die_usage "usage: teamctl finish [--team <name>] [--dry-run]" ;;
    esac
    shift
  done
  if [ "$dry" -eq 1 ]; then apply=0; fi
  require_tools
  load_project
  [ "$dry" -eq 1 ] || require_manager finish
  SESSION="$(session_name_for_project)"
  if [ -z "$(reg_list)" ] && ! tm_session_exists "$SESSION"; then
    die "there is no team '$TEAM' in $(short_path "$ROOT") (see: teamctl teams)"
  fi
  if [ "$TEAM" != "$WOLFMUX_DEFAULT_TEAM" ]; then hint=" --team $TEAM"; fi
  if [ "$dry" -eq 1 ]; then
    say "finish team '$TEAM' of $(short_path "$ROOT")   ·   DRY RUN: nothing is deleted"
  else
    say "finish team '$TEAM' of $(short_path "$ROOT")"
  fi
  say "  takes: $FINISH_TAKES"
  say ""
  doubt="$(prune_team_doubt)"
  if [ -n "$doubt" ]; then
    die "$doubt. Nothing was touched. Look: teamctl status$hint · teamctl panes. Then run finish again."
  fi
  if [ "$apply" -eq 1 ]; then finish_by_other_check; fi
  if [ "$apply" -eq 1 ]; then
    ensure_state_dirs
    lock_acquire
    # t80 #3: a finish by another is asked again now that nobody else can change the team
    if [ -n "${FOUNDER_ACTING:-}${CTO_ACTING:-}" ]; then
      acting_recheck finish
      if [ -n "$(finish_live_pane)" ]; then
        lock_release
        die "'teamctl finish' was not done: a pane of team '$TEAM' came alive meanwhile. Nothing was touched." 77
      fi
      finish_by_other_quiet_and_clear locked # t80 r2 D
    fi
    # First, before any pane: the record that this team was finished, and by whom. It is
    # what lets the next `teamctl reclaim --all-teams` finish the team if something still
    # holds it now.
    team_end_note finish
    finish_park_all
    event_log finish "" "by $(finish_by)"
    lock_release
    finish_log "finish run by $(finish_by)"
  fi
  # Every lane is asked, and with apply every lane that passes goes, whatever policy
  # auto-reclaim says: this was asked for, as `teamctl reclaim` is. `teamctl keep` still holds.
  reclaim_team "$apply" "  "
  team_reason "$RECLAIM_HOLD_N" "$RECLAIM_HOLD_LIST"
  reclaim_beads_forget || true
  team_beads_forget || true
  say ""
  if [ "$dry" -eq 1 ]; then
    if [ "$TEAM_CLEAR" -eq 1 ]; then
      say "would finish: team '$TEAM' — $TEAM_WHY"
      say "  $(finish_who_line "$hint")"
    else
      say "would keep: team '$TEAM', holding $(human_size "$RECLAIM_HOLD_KB"): $TEAM_WHY"
      say "  teamctl finish$hint would still end its session; the next teamctl reclaim --all-teams would finish it once nothing holds it"
      say "  $(finish_who_line "$hint")"
    fi
    return 0
  fi
  if [ "$TEAM_CLEAR" -eq 1 ] && team_finish_remove finish "  "; then
    finish_say "finished: team '$TEAM' is gone — $TEAM_WHY"
    say "  every lane removal and the team's own line: $(short_path "$(disk_reclaim_log_file)") · what finish said: $(short_path "$(finish_log_file)")"
    founder_announce finished
  else
    finish_by_other_lead_back
    finish_say "kept: team '$TEAM' is holding $(human_size "$RECLAIM_HOLD_KB"): $TEAM_WHY"
    say "  Its session ends now; the team stays, listed in teamctl teams with this reason. Once nothing holds it, the next teamctl reclaim --all-teams finishes it (or run teamctl finish$hint again)."
    founder_announce "finished (kept: something still holds it)"
  fi
  finish_end_session
}

# --- the sweep: teamctl reclaim --all-teams -------------------------------------------
# finish_sweep_team <apply 0|1> <indent> — after reclaim_team has asked the LOADED team's
# lanes: a team whose lead is not running gets one line saying what it is. It is finished and
# taken only when its last end on record is `teamctl finish` and nothing holds it any more.
# Sets FINISH_SWEPT=1 when it took the team.
finish_sweep_team() {
  local apply="$1" indent="$2"
  FINISH_SWEPT=0
  team_orphaned || return 0
  team_reason "$RECLAIM_HOLD_N" "$RECLAIM_HOLD_LIST"
  if [ "$TEAM_CLEAR" -eq 1 ] && [ "$(team_end_how)" = "finish" ]; then
    if [ "$apply" -ne 1 ]; then
      printf '%steam %s: would be finished and gone — %s\n' "$indent" "$TEAM" "$TEAM_WHY"
      return 0
    fi
    if team_finish_remove reclaim "$indent"; then
      FINISH_SWEPT=1
      finish_log "finished and gone (teamctl reclaim --all-teams): $TEAM_WHY"
      printf '%steam %s: finished and gone — %s\n' "$indent" "$TEAM" "$TEAM_WHY"
      if tm_session_exists "$SESSION"; then tmx kill-session -t "=$SESSION" 2>/dev/null || true; fi
      finish_unlock # t80 r3 #4: held by team_finish_remove through the kill
      return 0
    fi
  fi
  printf '%steam %s: orphaned, holding %s: %s\n' "$indent" "$TEAM" "$(human_size "$RECLAIM_HOLD_KB")" "$TEAM_WHY"
  return 0
}

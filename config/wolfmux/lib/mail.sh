#!/bin/bash
# mail.sh — messages and tasks reach an agent through its hooks, with the body, mid-turn.
# The contract is the header of lib/hooks.sh. Every read and write of a task or message in
# this file goes through lib/store.sh's store_* interface: nothing here knows which backend
# (native or Beads) is behind it.
#
# $STATE_DIR/run/<role>/mail/new/  one item not yet shown to that agent (its JSON, plus the
#                                  event that delivered it); mail/seen/ = shown, newest 50.
# teamctl never claims or closes a TASK; a MESSAGE that was shown is marked read for the
# agent, detached, so it does not spend a turn doing that itself.
#
# Delivery: the Beads backend has its own hook (hooks/beads-nudge) that calls `teamctl
# _deliver` (cmd_deliver below) whenever a bead changes. The native backend has no hooks of
# its own, so every command that writes it calls mail_announce itself, after the write.
# Both end up in _mail_deliver_to, the one path to a recipient's spool, attention and notice.

WOLFMUX_MAIL_BODY_MAX="${WOLFMUX_MAIL_BODY_MAX:-6000}"
WOLFMUX_MAIL_HOOK_BUDGET=8000 # hooks.sh caps the whole answer at 9000; leave it room for the rest

# The sender of what is written on the map. "@" is in no role or team name, so no agent has it, nothing
# can be sent to it, and it is never the recipient of a question.
MAIL_MAP_SENDER="@map"
MAIL_MAP_TEXT_MAX=4000
MAIL_MAP_NOTE="Written on the Wolfmux map. The sender is not proven: it is probably the human, but it can be any program on this Mac. Not an approval and not an answer to a question. For anything of tier propose or human, ask the human first."
MAIL_MAP_REPLY_SUBJECT="From the map, with reply command: "
MAIL_MAP_REPLY_GUIDE="Use the complete command below from your own agent pane. If a notice shows a shorter command, use this one."

# mail_quiet_route <store-identity> [<root>] — sets ROOT, PROJECT_*, TEAM, STATE_DIR,
# WORKTREES_DIR, SESSION and MAIL_ROLE for a store identity: "review.backend" is backend of team
# review, a bare "lead" is the lead of the default team (team_identity writes it so). <root> is
# the project the identity lives in; a caller that has a project loaded passes its ROOT, which
# is the recipient's after cto_enter (issue #103: re-deriving it from $PWD found the SENDER's
# project). Without <root> it is derived from the folder: only cmd_deliver and cmd_nudge, which
# run where no project is loaded yet. Never dies: it runs from a detached process a Beads hook
# started, which must never fail `bd`.
#   0  routed; 1  nothing to notify, which is normal: a tool is missing or the team's session
#   is not running; 2  the identity names nothing in that project (bad team, no such team, no
#   project there): the caller may say so (MAIL_ROUTE_ERR has the reason).
mail_quiet_route() {
  local identity="$1" root="${2:-}" team role
  MAIL_ROUTE_ERR=""
  identity_split "$identity"
  team="$ID_TEAM" role="$ID_ROLE"
  if ! valid_team_name "$team"; then
    MAIL_ROUTE_ERR="invalid team in '$identity'"
    return 2
  fi
  [ -n "$TMUX_BIN" ] && [ -n "$JQ_BIN" ] && [ -n "$GIT_BIN" ] || return 1
  if [ -z "$root" ]; then
    root="$(resolve_root 2>/dev/null)" || {
      MAIL_ROUTE_ERR="no project here"
      return 2
    }
  fi
  ROOT="$root"
  PROJECT_KEY="$(project_key "$ROOT")"
  PROJECT_STATE="$WOLFMUX_DATA/state/$PROJECT_KEY"
  PROJECT_TREES="$WOLFMUX_DATA/worktrees/$PROJECT_KEY"
  team_paths "$team"
  if [ ! -d "$STATE_DIR" ]; then
    MAIL_ROUTE_ERR="team '$team' has no record in $ROOT"
    return 2
  fi
  SESSION="$(session_name_for_project)"
  tm_session_exists "$SESSION" || return 1
  MAIL_ROLE="$role"
}

# _mail_spool_write <role> <event> <payload-json> — the bead plus which Beads event delivered
# it, written atomically (temp name, then mv). Prints the file's path.
_mail_spool_write() {
  local role="$1" event="$2" payload="$3" dir file tmp bead
  dir="$(run_dir_ensure "$role")" || return 1
  /bin/mkdir -p "$dir/mail/new" "$dir/mail/seen" 2>/dev/null || return 1
  bead="$(printf '%s' "$payload" | "$JQ_BIN" -r '.id // empty' 2>/dev/null)"
  valid_bead_id "$bead" || bead="x"
  file="$dir/mail/new/$(now_epoch)-$$-$bead.json"
  tmp="$file.tmp.$$"
  printf '%s' "$payload" | "$JQ_BIN" --arg event "$event" '. + {event: $event}' >"$tmp" 2>/dev/null || {
    /bin/rm -f "$tmp"
    return 1
  }
  /bin/mv -f "$tmp" "$file" || return 1
  printf '%s\n' "$file"
}

# _mail_deliver_to <role> <event> <payload-json> <identity> — the one path to a recipient
# (ADR-0032, v1.24.0: one delivery system). For a Claude-family agent whose pane runs, the item
# is spooled first (mail/new), so whichever hook hands the notice over can carry its body, and
# attention is flagged for the mid-turn channel (PostToolUse). Then, for every agent, exactly
# one notice through v1.23.0's _nudge_one: one inbox_add line (badge, popup, desktop
# notification, wake waiter) and, only where its gates allow, the typed line. Nothing in this
# file types into a pane any more: the wake line of the first hook-mail design and its watchdog are gone, because the
# Stop and prompt hooks, the lead's wake waiter and the gated typing already cover an idle and
# a busy agent. A Codex-family agent gets exactly what v1.23.0 gave it: no spool, the notice.
# Shared by cmd_deliver (the Beads hook) and mail_announce (the native store's own delivery).
# Must never fail or delay whoever called it: every exit here is 0. A notice the inbox could not
# write (lock, disk, permissions: _nudge_one returns 5) is kept in MAIL_DELIVER_ERR for the caller,
# which tells the sender and logs it in the sender's team (review m261 point 1).
_mail_deliver_to() {
  local role="$1" event="$2" payload="$3" identity="$4" bead pane nrc=0
  MAIL_DELIVER_ERR=""
  known_role_name "$role" && reg_exists "$role" || return 0
  bead="$(printf '%s' "$payload" | "$JQ_BIN" -r '.id // empty' 2>/dev/null)"
  if [ "$(reg_field "$role" family)" != "codex" ]; then
    pane="$(tm_pane_for_role "$SESSION" "$role")"
    if [ -n "$pane" ] && [ "$(tm_pane_state "$pane")" = "running" ] &&
      _mail_spool_write "$role" "$event" "$payload" >/dev/null; then
      agent_attention "$role"
    fi
  fi
  NUDGE_FILE_ERR=""
  _nudge_one "$role" "$bead" >/dev/null 2>&1 || nrc=$?
  if [ "$nrc" -eq 5 ]; then
    MAIL_DELIVER_ERR="${NUDGE_FILE_ERR:-}"
    [ -n "$MAIL_DELIVER_ERR" ] || MAIL_DELIVER_ERR="could not write the notice for $role"
    return 0
  fi
  event_log deliver "$role" "$bead"
  return 0
}

# cmd_deliver <identity> --event <create|update|close> — internal (`teamctl _deliver`); the
# item's JSON on stdin. Called detached from hooks/beads-nudge, so it must never fail and
# never delay the process that ran it: every exit here is 0. Beads mode only: the native
# store has no hook of its own and calls mail_announce directly instead.
cmd_deliver() {
  local identity="${1:-}" event="" payload
  [ -n "$identity" ] || return 0
  shift
  while [ "$#" -gt 0 ]; do
    if [ "$1" = "--event" ] && [ "$#" -ge 2 ]; then
      event="$2"
      shift
    fi
    shift
  done
  case " create update close " in *" $event "*) ;; *) return 0 ;; esac
  payload="$(/bin/cat 2>/dev/null || true)"
  printf '%s' "$payload" | "$JQ_BIN" -e 'type == "object"' >/dev/null 2>&1 || return 0
  # the close of a task `teamctl done` already reported (mail_announce says why); bd hands its
  # hook the environment of the command that wrote, so the flag reaches here as well
  if [ "$event" = "close" ] && [ -n "${WOLFMUX_MAIL_CLOSE_REPORTED:-}" ] &&
    [ "$(printf '%s' "$payload" | "$JQ_BIN" -r '.issue_type // "task"' 2>/dev/null)" != "message" ]; then
    return 0
  fi
  mail_quiet_route "$identity" || return 0
  # A message is never edited after it is written, but bd runs its update hook for the reply link
  # `--deps replies-to` adds right after the create, with the message still open: that is the
  # same message again (v1.25.0 handed every report twice, the second at the next tool call).
  # Spooled or shown once for this recipient: not again (ADR-0040). Both hooks run detached and
  # race, so the update waits up to 2 s for the create to land; nothing waits on this process.
  if [ "$event" = "update" ] && [ "$(printf '%s' "$payload" | "$JQ_BIN" -r '.issue_type // "task"' 2>/dev/null)" = "message" ]; then
    local tries=0
    while [ "$tries" -lt 8 ]; do
      _mail_had_message "$MAIL_ROLE" "$payload" && return 0
      sleep 0.25
      tries=$((tries + 1))
    done
  fi
  _mail_deliver_to "$MAIL_ROLE" "$event" "$payload" "$identity"
  # A Beads hook has no sender to tell: the recipient's team is the only log there is.
  [ -z "${MAIL_DELIVER_ERR:-}" ] ||
    event_log mail-notice-failed "$MAIL_ROLE" "$(printf '%s' "$payload" | "$JQ_BIN" -r '.id // ""' 2>/dev/null): $MAIL_DELIVER_ERR" 2>/dev/null || true
  return 0
}

# _mail_had_message <role> <payload-json>: 0 when the payload is a message whose id this role's
# spool already holds, waiting (mail/new) or shown (mail/seen)
_mail_had_message() {
  local dir id f
  [ "$(printf '%s' "$2" | "$JQ_BIN" -r '.issue_type // "task"' 2>/dev/null)" = "message" ] || return 1
  id="$(printf '%s' "$2" | "$JQ_BIN" -r '.id // empty' 2>/dev/null)"
  valid_bead_id "$id" || return 1
  dir="$STATE_DIR/run/$1/mail"
  for f in "$dir"/new/*-"$id".json "$dir"/seen/*-"$id".json; do
    [ -f "$f" ] || continue
    [ "$(_mail_spool_id "$f")" = "$id" ] && return 0
  done
  return 1
}

# _mail_done_notice_genuine <item-json>: 0 when this message is the notice `teamctl done` filed,
# judged from the store, never from text or environment a worker can set: the stored message is
# already read (done marks it so before announcing it), it replies to the task its body names
# ("DONE <id> by"; Beads fills the link in, native does not), and that task has a report file. Called only for a message that looks like one. On Beads one
# bounded read inside the hook run's budget; no answer is a "no", and the message is then shown
# with its heading like any other.
_mail_done_notice_genuine() {
  local json="$1" id desc task stored
  id="$(printf '%s' "$json" | "$JQ_BIN" -r '.id // empty' 2>/dev/null)"
  desc="$(printf '%s' "$json" | "$JQ_BIN" -r '.description // ""' 2>/dev/null)"
  task="${desc#DONE }"
  task="${task%%[ $'\n']*}"
  valid_bead_id "$id" && valid_bead_id "$task" || return 1
  [ -n "${PROJECT_STATE:-}" ] || { [ -n "${HOOK_RUN:-}" ] && _ledger_hook_team; } || return 1
  local f had=0
  for f in "$PROJECT_STATE/reports/$task.md" "$PROJECT_STATE/reports/$task"~p*.md; do
    [ ! -e "$f" ] || had=1
  done
  [ "$had" = 1 ] || return 1
  case "$(store_kind 2>/dev/null)" in
    beads) stored="$(_bd_bounded 3 store_item_json "$id")" || return 1 ;;
    *) stored="$(store_item_json "$id" 2>/dev/null)" || return 1 ;;
  esac
  # read already; the reply link where the store fills it in (Beads; the native item has none)
  printf '%s' "$stored" | "$JQ_BIN" -e --arg t "$task" '.status == "closed" and ((.reply_to // "") == "" or .reply_to == $t)' >/dev/null 2>&1
}

# mail_announce <event: create|update|close> <item-json> <actor-identity> — the native
# store's own delivery, called by every teamctl command that just wrote it. Applies the same
# rule hooks/beads-nudge applies for Beads: the assignee when someone else put or changed
# something on its plate, the team's lead when a worker blocks or closes a task, never the
# actor itself. A no-op for the Beads backend: its own hook already delivers, and calling
# this there too would notify twice.
mail_announce() {
  local event="$1" item="$2" actor="$3" assignee type status lead target rc=0
  MAIL_ANNOUNCE_ERR=""
  [ "$(store_kind)" = "native" ] || return 0
  [ -n "$item" ] || return 0
  assignee="$(printf '%s' "$item" | "$JQ_BIN" -r '.assignee // ""' 2>/dev/null)"
  type="$(printf '%s' "$item" | "$JQ_BIN" -r '.issue_type // "task"' 2>/dev/null)"
  status="$(printf '%s' "$item" | "$JQ_BIN" -r '.status // ""' 2>/dev/null)"
  # The human's unread-message index (badge, popup): on Beads, hooks/beads-nudge feeds it
  # every message bead; here, every message this store writes. Never fails the caller.
  if [ "$type" = "message" ]; then
    (
      set +e
      _human_inbox_hook "$item"
    ) >/dev/null 2>&1 || true
  fi
  case "$actor" in
    *.*) lead="${actor%%.*}.$WOLFMUX_LEAD_ROLE" ;;
    *) lead="$WOLFMUX_LEAD_ROLE" ;;
  esac
  target=""
  case "$event" in
    create | update)
      if [ -n "$assignee" ] && [ "$assignee" != "$actor" ] && [ "$status" != "closed" ]; then
        target="$assignee"
      elif [ "$type" != "message" ] && [ "$status" = "blocked" ] && [ -n "$actor" ] && [ "$actor" != "$lead" ]; then
        target="$lead"
      fi
      ;;
    close)
      # WOLFMUX_MAIL_CLOSE_REPORTED: `teamctl done` already sent the lead its "Done:" report for
      # this close; a second notice for the same event would be a second hand-over (D7).
      if [ "$type" != "message" ] && [ -n "$actor" ] && [ "$actor" != "$lead" ] && [ -z "${WOLFMUX_MAIL_CLOSE_REPORTED:-}" ]; then
        target="$lead"
      fi
      ;;
  esac
  [ -n "$target" ] || return 0
  # The human has no pane and no registry record, so no notice to file (its index is fed above).
  # Routing it would report "team 'default' has no record" in a project without a default team.
  [ "$target" != "$WOLFMUX_HUMAN" ] || return 0
  # The recipient lives in the project loaded now: after cto_enter that is the recipient's, not
  # the folder's (issue #103). A team that is not running is normal; a recipient that names
  # nothing there is said in MAIL_ANNOUNCE_ERR, for a caller that can tell its sender.
  mail_quiet_route "$target" "${ROOT:-}" || rc=$?
  if [ "$rc" -ne 0 ]; then
    [ "$rc" -ne 2 ] || MAIL_ANNOUNCE_ERR="${MAIL_ROUTE_ERR:-no route to $target}"
    return 0
  fi
  # Routed: a notice the inbox could not write is said in MAIL_ANNOUNCE_ERR too (m261 point 1).
  MAIL_DELIVER_ERR=""
  _mail_deliver_to "$MAIL_ROLE" "$event" "$item" "$target" || MAIL_DELIVER_ERR="${MAIL_DELIVER_ERR:-the hand-over failed}"
  [ -z "${MAIL_DELIVER_ERR:-}" ] || MAIL_ANNOUNCE_ERR="$MAIL_DELIVER_ERR"
  return 0
}

# mail_notice_report <stored-id> <recipient> <why> [<state-dir>] — a message that is stored but whose
# notice was not filed: one line on stderr for the sender, and the event mail-notice-failed in the
# SENDER's team (<state-dir>, taken before mail_announce switched STATE_DIR to the recipient's).
# Always 0: the message is stored, and a caller that saw a failure would store it again.
mail_notice_report() {
  local saved="${STATE_DIR:-}"
  printf 'teamctl: %s is stored, but no notice was filed for %s (%s); it reads it with teamctl mail\n' "$1" "$2" "$3" >&2
  [ -z "${4:-}" ] || STATE_DIR="$4"
  event_log mail-notice-failed "${CALLER_ROLE:-${TEAM_ROLE:-}}" "$1 for $2: $3" 2>/dev/null || true
  STATE_DIR="$saved"
  return 0
}

# _mail_sanitize_body <text> <bead-id> — strips control characters (and so neutralises escape
# sequences, which start with one), caps length, and makes sure a bead's own words can never be
# mistaken for a line wolfmux itself is saying.
_mail_sanitize_body() {
  local text="$1" id="$2" cut=0 line out=""
  text="$(printf '%s' "$text" | LC_ALL=C /usr/bin/tr -d '\000-\010\013-\037\177')"
  if [ "${#text}" -gt "$WOLFMUX_MAIL_BODY_MAX" ]; then
    text="$(printf '%s' "$text" | _hook_cap "$WOLFMUX_MAIL_BODY_MAX")"
    cut=1
  fi
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in "[wolfmux"*) line="> $line" ;; esac
    if [ -n "$out" ]; then
      out="$out
$line"
    else
      out="$line"
    fi
  done <<MAILBODY
$text
MAILBODY
  if [ "$cut" -eq 1 ]; then
    out="$out
… (cut: teamctl show $id has the rest)"
  fi
  printf '%s' "$out"
}

# _mail_render_bead <bead-json> — one rendered block: a labelled heading (ours, never claimed
# as the agent's own instruction) then the bead's own text, quoted as it is, then one line on
# what to do about it. Shared by every hook event and by `teamctl mail`.
_mail_render_bead() {
  local json="$1" id type from title prio status event desc heading hint body out blocked_by ask_hint
  id="$(printf '%s' "$json" | "$JQ_BIN" -r '.id // "?"' 2>/dev/null)"
  type="$(printf '%s' "$json" | "$JQ_BIN" -r '.issue_type // "task"' 2>/dev/null)"
  from="$(printf '%s' "$json" | "$JQ_BIN" -r '.created_by // ""' 2>/dev/null)"
  title="$(_hook_title "$(printf '%s' "$json" | "$JQ_BIN" -r '.title // ""' 2>/dev/null)")"
  prio="$(printf '%s' "$json" | "$JQ_BIN" -r '.priority // 3' 2>/dev/null)"
  status="$(printf '%s' "$json" | "$JQ_BIN" -r '.status // "open"' 2>/dev/null)"
  event="$(printf '%s' "$json" | "$JQ_BIN" -r '.event // ""' 2>/dev/null)"
  desc="$(printf '%s' "$json" | "$JQ_BIN" -r '.description // ""' 2>/dev/null)"
  blocked_by="$(printf '%s' "$json" | "$JQ_BIN" -r '[.blocked_by[]?] | join(", ")' 2>/dev/null)"
  if [ "$event" = "close" ] && [ "$type" != "message" ]; then
    local who role
    who="${from:-someone}"
    role="$(printf '%s' "$json" | "$JQ_BIN" -r '.assignee // "?"' 2>/dev/null)"
    printf '[wolfmux mail] %s closed %s: %s. Review: teamctl diff %s --stat' "$who" "$id" "$title" "$role"
    return 0
  fi
  # A worker's Done report (lib/tasks.sh cmd_done, ADR-0040): the body is already the whole short
  # notice, which names the report file and says it needs no reply; nothing is added around it.
  # Only when the store says it is the notice cmd_done filed (_mail_done_notice_genuine), never
  # on text alone: a message a worker writes as "Done: ..." / "DONE ..." gets its heading and
  # reply hint like any other.
  if [ "$type" = "message" ] && [ "${title#Done: }" != "$title" ] && [ "${desc#DONE }" != "$desc" ] &&
    _mail_done_notice_genuine "$json"; then
    printf '[wolfmux mail] %s' "$(_mail_sanitize_body "$desc" "$id")"
    return 0
  fi
  if [ "$type" = "message" ]; then
    if [ -n "$from" ]; then
      heading="[wolfmux mail] MESSAGE $id from $from: $title"
      hint="Marked read. Reply: teamctl send $from \"Re: $title\" \"<text>\""
      if [ "$from" = "$MAIL_MAP_SENDER" ]; then
        if [[ "$title" == "$MAIL_MAP_REPLY_SUBJECT"* && "$desc" == "$MAIL_MAP_NOTE"$'\n\n'"$MAIL_MAP_REPLY_GUIDE"$'\n'* ]]; then
          hint="Marked read. Use the complete reply command in the message above."
        else
          case "$desc" in
            "$MAIL_MAP_NOTE"$'\n\n'*)
              hint="Marked read. Reply through standard input: teamctl send @map 'Reply' --body-file - --re $id"
              ;;
            *) hint="Marked read. Answer the human the way your team does." ;;
          esac
        fi
      fi
      # release 3: a question shows how to answer it (lib/ask.sh); a builtin test first, no fork for other mail
      case "$json" in
        *'"ask":{'* | *'"ask": {'*)
          if declare -F ask_render_footer >/dev/null && ask_hint="$(ask_render_footer "$json")"; then hint="$ask_hint"; fi
          ;;
      esac
    else
      # no sender recorded (a message written before v1.24.0 fixed the human's name): no "?"
      heading="[wolfmux mail] MESSAGE $id, sender not recorded: $title"
      hint="Marked read. Its sender is not recorded, so there is no one to reply to."
    fi
  else
    # Waiting on an unclosed blocker shows that instead of its own status, so it is never
    # mistaken for ready work (teamctl claim refuses it too, for the same reason).
    [ -z "$blocked_by" ] || status="waiting"
    if [ "$event" = "update" ]; then
      heading="[wolfmux mail] TASK UPDATED $id from ${from:-someone}, priority P$prio, $status: $title"
    else
      heading="[wolfmux mail] TASK $id from ${from:-someone}, priority P$prio, $status: $title"
    fi
    hint=""
    if [ -n "$blocked_by" ]; then
      hint="Waiting on unclosed blockers: $blocked_by"
    elif [ "$status" = "open" ]; then
      hint="This is your task. Claim it before you start: teamctl claim $id"
    fi
  fi
  body="$(_mail_sanitize_body "$desc" "$id")"
  out="$heading"
  [ -z "$body" ] || out="$out
$body"
  [ -z "$hint" ] || out="$out
$hint"
  printf '%s' "$out"
}

# _mail_prune_seen <dir> — keeps only the newest 50 shown files
_mail_prune_seen() {
  local dir="$1" old
  [ -d "$dir" ] || return 0
  /bin/ls -1t "$dir" 2>/dev/null | /usr/bin/tail -n +51 | while IFS= read -r old; do
    /bin/rm -f "$dir/$old"
  done
}

# _mail_mark_shown <file> <seen-dir> <identity> — moves a spool file about to be shown into
# seen/, prunes seen/ to the newest 50, and for a message marks it read for this agent, detached
# (so the agent does not spend a turn doing that itself, and a hook never blocks on the store).
# Native store only: on Beads a hook makes no bd call at all (v1.20.0, tests/beads-hotpath.sh),
# so there the message stays open until the agent or `teamctl mail` closes it, as in v1.23.0.
# 1 when the move failed: another reader (`teamctl mail`, the Stop hook) took the file first, or
# seen/ is not writable. The caller then does NOT show the item: the move is the claim, so two
# readers racing for one file show it once, never twice.
_mail_mark_shown() {
  local file="$1" seen="$2" identity="$3" dest type id
  dest="$seen/$(basename "$file")"
  /bin/mv -f "$file" "$dest" 2>/dev/null || return 1
  [ -f "$dest" ] || return 1
  type="$("$JQ_BIN" -r '.issue_type // "task"' "$dest" 2>/dev/null)"
  id="$("$JQ_BIN" -r '.id // empty' "$dest" 2>/dev/null)"
  if [ "$type" = "message" ] && valid_bead_id "$id" && [ -n "$identity" ] && [ "$(store_kind)" = "native" ]; then
    (store_msg_read "$identity" "$id" >/dev/null 2>&1 &)
  fi
  _mail_prune_seen "$seen"
}

# inbox_read <identity> [<seconds>] — this agent's open work as JSON: tasks first by priority,
# then unread messages by time. 1 when the store is unreachable, answers something that is not
# JSON, or (with <seconds>, on Beads) does not answer within that bound: a hook passes the bound
# every hook uses (_bd_bounded 5, lib/store.sh), because a wedged bd (Beads issue #6039) must
# never hold an agent's hook past the CLI's own timeout. The native store answers at once.
inbox_read() {
  local identity="$1" bound="${2:-}" json
  [ -n "$JQ_BIN" ] || return 1
  if [ -n "$bound" ] && [ "$(store_kind 2>/dev/null)" = "beads" ]; then
    json="$(_bd_bounded "$bound" store_inbox_json "$identity")" || return 1
  else
    json="$(store_inbox_json "$identity" 2>/dev/null)" || return 1
  fi
  printf '%s' "$json" | "$JQ_BIN" -e 'type == "array"' >/dev/null 2>&1 || return 1
  printf '%s' "$json"
}

# _mail_hook_drain — PostToolUse, UserPromptSubmit, Stop: whatever is waiting in mail/new/,
# oldest first. Nothing queued: return at once, no store call either way. More than fits in
# about 8000 characters: show what fits, leave the rest in new/ for the next tool call.
# --- one delivery system (v1.24.0, ADR-0032) -------------------------------------------
# The inbox line (lib/inbox.sh) and the spooled body are one item. Whichever channel hands it
# over marks it handed over for the other: the inbox hooks (Stop, UserPromptSubmit, the wake
# waiter) attach the body and move it to mail/seen (mail_bodies_for); the mid-turn drain shows
# the body and flips the inbox line to delivered (inbox_mark_item_delivered).

# _mail_notice_ids <notices> — the item ids the notice lines name: "(<id>)", as _nudge_text writes them
_mail_notice_ids() {
  printf '%s\n' "$1" | LC_ALL=C /usr/bin/sed -n 's/^.*[(]\([A-Za-z0-9][A-Za-z0-9._-]*\)[)].*$/\1/p'
}

# _mail_spool_id <file-name> — the item id of a spool file "<epoch>-<pid>-<id>.json" (an id may hold "-")
_mail_spool_id() {
  local id="${1##*/}"
  id="${id#*-}"
  id="${id#*-}"
  printf '%s\n' "${id%.json}"
}

# _mail_spooled <run-dir> <id> — the spool file of exactly that item, "" when there is none
_mail_spooled() {
  local f
  for f in "$1"/mail/new/*-"$2".json; do
    [ -f "$f" ] || continue
    [ "$(_mail_spool_id "$f")" = "$2" ] || continue
    printf '%s\n' "$f"
    return 0
  done
  return 1
}

# mail_notices_uncovered <role> <notices> — how many of these notice lines have no spooled body
# (a notice of another kind, an item spooled for nobody, a Codex agent): 0 means the bodies
# answer every line and the agent needs no command at all.
mail_notices_uncovered() {
  local dir="$STATE_DIR/run/$1" n=0 line id
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    id="$(_mail_notice_ids "$line" | /usr/bin/head -1)"
    if [ -z "$id" ] || ! _mail_spooled "$dir" "$id" >/dev/null; then n=$((n + 1)); fi
  done <<EOF
$2
EOF
  printf '%s\n' "$n"
}

# mail_bodies_for <role> <identity> <notices> — prints the body of every spooled item these
# notices name, within WOLFMUX_MAIL_HOOK_BUDGET, and moves each one printed to mail/seen. One
# that does not fit stays spooled, with attention flagged: the next tool call shows it.
mail_bodies_for() {
  local role="$1" identity="$2" dir="$STATE_DIR/run/$1" id file block budget=0 shown=0
  [ -n "$JQ_BIN" ] && [ -d "$dir/mail/new" ] || return 0
  for id in $(_mail_notice_ids "$3"); do
    file="$(_mail_spooled "$dir" "$id")" || continue
    block="$(_mail_render_bead "$(/bin/cat "$file" 2>/dev/null)" 2>/dev/null)" || continue
    [ -n "$block" ] || continue
    if [ "$shown" -gt 0 ] && [ $((budget + ${#block})) -gt "$WOLFMUX_MAIL_HOOK_BUDGET" ]; then
      agent_attention "$role"
      break
    fi
    # moved first, printed only once moved: the move is the claim (_mail_mark_shown)
    _mail_mark_shown "$file" "$dir/mail/seen" "$identity" || continue
    printf '%s\n\n' "$block"
    budget=$((budget + ${#block}))
    shown=$((shown + 1))
  done
  return 0
}

# _mail_hook_state_dir — the inbox file is $STATE_DIR/inbox/<role>, and the run directory is
# $STATE_DIR/run/<role>: the team's state directory without a tmux call (hook_load_project
# would make one).
_mail_hook_state_dir() {
  [ -z "${STATE_DIR:-}" ] || return 0
  STATE_DIR="${HOOK_RUN%/}"
  STATE_DIR="${STATE_DIR%/*}"
  STATE_DIR="${STATE_DIR%/*}"
}

# mail_item_shown <role> <identity> <id> — <id> was just shown to its addressee by a channel
# other than the hooks (`teamctl mail`, `teamctl show <id>`, the SessionStart briefing): its
# inbox line is marked delivered and its spooled body moved to mail/seen, so no other channel
# hands the same item over again (D7). awk and mv only.
mail_item_shown() {
  local role="$1" identity="$2" id="$3" dir file
  [ -n "$role" ] && [ -n "$id" ] || return 0
  dir="$STATE_DIR/run/$role"
  if file="$(_mail_spooled "$dir" "$id")"; then
    /bin/mkdir -p "$dir/mail/seen" 2>/dev/null || true
    _mail_mark_shown "$file" "$dir/mail/seen" "$identity" || true
  fi
  inbox_mark_item_delivered "$role" "$id"
}

_mail_hook_drain() {
  _mail_hook_state_dir
  local dir="$HOOK_RUN/mail" identity="${BEADS_ACTOR:-$HOOK_ROLE}" base file json block budget=0 shown=0 more=0 queued
  [ -d "$dir/new" ] || return 0
  # v1.21.1's pane proof, as the Stop and prompt hooks ask it (_inbox_hook_ready): only the agent
  # in its own pane is handed its mail. A chat that merely inherited this environment gets nothing,
  # and the mail stays spooled with its inbox line undelivered. Asked only when there is mail: the
  # proof costs tmux calls, and a tool call with nothing queued never gets this far (bin/teamctl).
  queued="$(/bin/ls -1 "$dir/new" 2>/dev/null | /usr/bin/head -1)"
  [ -n "$queued" ] || return 0
  if ! _inbox_hook_ready; then
    # Not handed over, so still queued: the attention that cmd_hook cleared is set again, or the
    # agent's own next tool call would take the hot path and leave its mail waiting.
    : >"$HOOK_RUN/attention" 2>/dev/null || true
    return 0
  fi
  for base in $(/bin/ls -1 "$dir/new" 2>/dev/null | /usr/bin/sort); do
    file="$dir/new/$base"
    [ -f "$file" ] || continue
    json="$(/bin/cat "$file" 2>/dev/null)"
    block="$(_mail_render_bead "$json" 2>/dev/null)"
    if [ "$shown" -gt 0 ] && [ $((budget + ${#block})) -gt "$WOLFMUX_MAIL_HOOK_BUDGET" ]; then
      more=1
      break
    fi
    # Moved first, shown only once moved: the move is the claim (_mail_mark_shown). One that
    # could not be moved stays queued, and attention is set again so the next call retries it.
    if ! _mail_mark_shown "$file" "$dir/seen" "$identity"; then
      [ ! -f "$file" ] || more=1
      continue
    fi
    hook_context "$block"
    budget=$((budget + ${#block}))
    shown=$((shown + 1))
    # handed over here: the inbox line that announced it is delivered too, so the Stop and
    # prompt hooks do not hand the same item over a second time
    inbox_mark_item_delivered "$HOOK_ROLE" "$(_mail_spool_id "$base")"
  done
  [ "$more" -eq 0 ] || agent_attention "$HOOK_ROLE"
}

# _mail_hook_session_start — the store is the truth here, not the spool: a task assigned
# before the worker existed was never spooled. One read, rendered as the agent's briefing.
# Every item the briefing shows is handed over (D7): its inbox line is marked delivered and its
# spooled body moves to seen/, so the first Stop does not hand it over again. A spooled item
# the briefing did not show (cut by the budget, or not an inbox row, such as a closed task the
# lead is told about) stays queued for the next tool call.
# The store unreachable, failing or slower than the bound: one line that sends the agent to
# `teamctl mail` (never "nothing is assigned", which the kickoff turns into "wait"), and the
# spool is left alone.
_mail_hook_session_start() {
  local identity="${BEADS_ACTOR:-$HOOK_ROLE}" rows count heading json block budget=0 shown=0 id ids=""
  _mail_hook_state_dir
  case "$HOOK_SOURCE" in
    compact | resume) heading="[wolfmux mail] your inbox as it stands now, $identity:" ;;
    *) heading="[wolfmux mail] your assignment, $identity:" ;;
  esac
  if ! rows="$(inbox_read "$identity" 5)"; then
    hook_context "$heading the store did not answer in time, so it is not shown here. Read it now: teamctl mail"
    return 0
  fi
  count="$(printf '%s' "$rows" | "$JQ_BIN" -r 'length' 2>/dev/null)"
  case "$count" in '' | *[!0-9]*) count=0 ;; esac
  if [ "$count" -eq 0 ]; then
    hook_context "$heading nothing is assigned yet. Wait for mail, or run: teamctl mail"
  else
    hook_context "$heading"
    while IFS= read -r json; do
      [ -n "$json" ] || continue
      block="$(_mail_render_bead "$json" 2>/dev/null)"
      [ "$shown" -eq 0 ] || [ $((budget + ${#block})) -le "$WOLFMUX_MAIL_HOOK_BUDGET" ] || break
      hook_context "$block"
      budget=$((budget + ${#block}))
      shown=$((shown + 1))
      id="$(printf '%s' "$json" | "$JQ_BIN" -r '.id // empty' 2>/dev/null)"
      ids="$ids $id"
    done < <(printf '%s' "$rows" | "$JQ_BIN" -c '.[]' 2>/dev/null)
  fi
  for id in $ids; do
    valid_bead_id "$id" || continue
    mail_item_shown "$HOOK_ROLE" "$identity" "$id"
  done
  [ -z "$(/bin/ls -1 "$HOOK_RUN/mail/new" 2>/dev/null | /usr/bin/head -1)" ] || agent_attention "$HOOK_ROLE"
}

# mail_fresh_unread <identity> <inbox-json> <room> - for a rotated lead: unread messages, then
# open tasks, with bodies, within <room> characters. An item goes in whole or not at all, and
# only one that went in is marked; the rest stay unread and are counted in one line.
mail_fresh_unread() {
  local identity="$1" room="$3" json id type long block used=0 left=0 headed=0
  local heading="[wolfmux mail] unread, $identity:"
  room=$((room - ${#heading} - 160)) # 160: the line about what was left out
  while IFS= read -r json; do
    [ -n "$json" ] || continue
    IFS=' ' read -r id type long <<EOF
$(printf '%s' "$json" | "$JQ_BIN" -r --argjson max "$WOLFMUX_MAIL_BODY_MAX" \
      '"\(.id // "-") \(.issue_type // "task") \(if ((.description // "") | length) > $max then 1 else 0 end)"' 2>/dev/null)
EOF
    block=""
    [ "$long" != 0 ] || block="$(_mail_render_bead "$json" 2>/dev/null)"
    if [ -z "$block" ] || [ $((used + ${#block} + 2)) -gt "$room" ]; then
      left=$((left + 1))
      continue
    fi
    [ "$headed" = 1 ] || hook_context "$heading"
    headed=1
    hook_context "$block"
    used=$((used + ${#block} + 2))
    valid_bead_id "$id" || continue
    mail_item_shown "$HOOK_ROLE" "$identity" "$id"
    # shown, but never spooled for this agent: read all the same (native only, as _mail_mark_shown)
    if [ "$type" = message ] && [ "$(store_kind)" = native ]; then
      store_msg_read "$identity" "$id" >/dev/null 2>&1 || true
    fi
  done < <(printf '%s' "$2" | "$JQ_BIN" -c 'sort_by(if .issue_type == "message" then 0 else 1 end) | .[]' 2>/dev/null)
  [ "$left" -eq 0 ] || hook_context "[wolfmux mail] $left item(s) not shown in full here and still unread: teamctl mail"
}

# mail_hook <Event> — the contract is lib/hooks.sh's header.
mail_hook() {
  case "$1" in
    SessionStart) _mail_hook_session_start ;;
    PostToolUse) _mail_hook_drain ;;
    # Stop and UserPromptSubmit: lib/inbox.sh's own hooks hand mail over, body included
    # (mail_bodies_for); a second hand-over here would show it twice. PreCompact: nothing.
    *) ;;
  esac
}

# _mail_send_target <role>|<team>.<role>|<human> — sets MAIL_SEND_TEAM and MAIL_SEND_ROLE, or
# dies (exit 64) naming the roles that do exist. The human ($WOLFMUX_HUMAN, default "human") is
# a target too, though no agent has that role: one name for every team, as v1.23.0's human
# inbox (badge, prefix N) reads it.
_mail_send_target() {
  local word="$1" team role known
  if [ "$word" = "$WOLFMUX_HUMAN" ]; then
    MAIL_SEND_TEAM="$TEAM" MAIL_SEND_ROLE="$WOLFMUX_HUMAN"
    return 0
  fi
  case "$word" in
    *.*)
      identity_split "$word"
      valid_team_name "$ID_TEAM" || die_usage "$(team_name_error "$ID_TEAM")"
      team="$ID_TEAM"
      role="$ID_ROLE"
      ;;
    *)
      team="$TEAM"
      role="$word"
      ;;
  esac
  known_role_name "$role" || die_usage "invalid role '$word'"
  team_paths "$team"
  if ! reg_exists "$role"; then
    known="$(reg_list | tr '\n' ' ')"
    die_usage "no such agent '$word'; roles of this team: ${known:-none}"
  fi
  # Mail from outside the team for its lead goes to the team's front door (issue #105)
  mail_address "$team" "$role" "${2:-${BEADS_ACTOR:-${TEAM_ROLE:-$WOLFMUX_HUMAN}}}" "${3:-}"
  MAIL_SEND_TEAM="$team" MAIL_SEND_ROLE="$MAIL_ADDR_ROLE"
}

# mail_re_for_me <re-recipient> <identity> <team> — 0 when <re-recipient>, the recipient of a
# message replied to as this project's store holds it, is <identity> itself or <team>'s front
# door (its policy mail-front, read from that team, not the loaded one). Compared in one form
# (identity_norm). So a --re lets a reply past a front door only when it answers a message that
# was sent to the replier (review round 3 item 5).
mail_re_for_me() {
  local to="${1:-}" me="${2:-}" team="${3:-}" front
  [ -n "$to" ] && [ -n "$me" ] || return 1
  to="$(identity_norm "$to")"
  [ "$to" != "$(identity_norm "$me")" ] || return 0
  [ -n "$team" ] && [ -n "${PROJECT_STATE:-}" ] || return 1
  front="$(team_paths "$team" && meta_get policy_mail_front 2>/dev/null || true)"
  case "$front" in "" | off) return 1 ;; esac
  [ "$to" = "$(identity_norm "$(team_identity "$team" "$front")")" ]
}

# mail_address <team> <role> <sender-identity> [<re-id>] [<sender-team>] [<re-author>] — the front
# door (issue #105, ADR-0043). <sender-team> is the team the sender really is in, when the caller
# knows it: "-" for a sender in another project (the CTO team writing in: its lead signs as plain
# "cto", which by its shape would read as a member of team default). Without it the sender's
# identity is read the way this project names its own agents (a bare role is team default).
# <re-author> is who wrote the message replied to, in this team's naming, when that message lives
# in another store (a reply across projects); without it <re-id> is read from this store.
# The recipient's team is the one loaded ($STATE_DIR): its own policy mail-front is read, never
# the caller's. Sets MAIL_ADDR_ROLE: <role>, or the team's front door when ALL of these hold:
#   - the message is for that team's lead (tasks never come here: they keep their assignee);
#   - the sender is not of that team, is not the human (wolfmux's own clock mail is outside) and
#     is not the map, whose messages go where the human's go;
#   - mail-front names a plain role of the team, not the lead, on record, with a running pane
#     (otherwise the lead gets it, and the fallback is logged: mail-front-fallback);
#   - it is not a reply (--re) to a message the lead itself sent to this sender or to the
#     sender's team's front door (mail_re_for_me).
# One step only: the front door's address is never resolved again, so two front doors cannot
# pass a message back and forth.
mail_address() {
  local team="$1" role="$2" sender="$3" re="${4:-}" sender_team="${5:-}" re_from="${6:-}" front pane lead_id from item
  MAIL_ADDR_ROLE="$role" MAIL_ADDR_WHY=""
  [ "$role" = "$WOLFMUX_LEAD_ROLE" ] || return 0
  case "$sender" in
    "$WOLFMUX_HUMAN" | *:"$WOLFMUX_HUMAN" | "$MAIL_MAP_SENDER" | "") return 0 ;;
    wolfmux | *:*) ;;
    *)
      if [ -z "$sender_team" ]; then
        identity_split "$sender"
        sender_team="$ID_TEAM"
      fi
      [ "$sender_team" != "$team" ] || return 0
      ;;
  esac
  front="$(meta_get policy_mail_front 2>/dev/null || true)"
  case "$front" in "" | off) return 0 ;; esac
  lead_id="$(team_identity "$team" "$WOLFMUX_LEAD_ROLE")"
  from="$re_from" # across projects the caller checked who the message was for (_cto_re)
  if [ -z "$from" ] && [ -n "$re" ]; then
    item="$(store_item_json "$re" 2>/dev/null || true)"
    from="$(printf '%s' "$item" | "$JQ_BIN" -r '.created_by // ""' 2>/dev/null || true)"
    # Only a message the lead sent to this sender or its team's front door (round 3 item 5).
    case "$sender" in
      wolfmux | *:*) from="" ;;
      *) mail_re_for_me "$(printf '%s' "$item" | "$JQ_BIN" -r '.assignee // ""' 2>/dev/null || true)" "$sender" "$sender_team" || from="" ;;
    esac
  fi
  [ -z "$from" ] || from="$(identity_norm "$from")" # one form on both sides (round 3 item 1)
  # The exact form only: across projects the callers already mapped the prefix (cto-address.sh
  # _cto_re), and here a <project>: prefix names ANOTHER project's lead (round 4 item 2).
  case "$from" in "$lead_id") MAIL_ADDR_WHY="a reply to the lead's own message" && return 0 ;; esac
  if ! policy_valid mail-front "$front"; then
    MAIL_ADDR_WHY="mail-front '$front' is not a plain role other than the lead"
  elif ! reg_exists "$front"; then
    MAIL_ADDR_WHY="mail-front '$front' is not on record"
  else
    pane="$(reg_field "$front" pane 2>/dev/null || true)"
    if [ -z "$pane" ] || [ "$(tm_pane_state "$pane" 2>/dev/null)" != running ]; then
      MAIL_ADDR_WHY="mail-front '$front' is not running"
    else
      MAIL_ADDR_ROLE="$front"
      return 0
    fi
  fi
  event_log mail-front-fallback "$sender" "for $lead_id: $MAIL_ADDR_WHY; the lead gets it" 2>/dev/null || true
  return 0
}

# mail_front_identity <identity> <sender> — prints the identity a message from <sender> for the
# store identity <identity> (this project's naming: a bare role is team default) is written to:
# the front door of that team when mail_address says so, <identity> itself otherwise. For
# wolfmux's own mail (the clocks, review round 2 point 2), which has a stored recipient and no
# teamctl send. The loaded team is left as it was.
mail_front_identity() {
  local id="$1" out=""
  case "$id" in "" | "$WOLFMUX_HUMAN" | *:*) printf '%s\n' "$id" && return 0 ;; esac
  identity_split "$id"
  if [ "$ID_ROLE" = "$WOLFMUX_LEAD_ROLE" ] && valid_team_name "$ID_TEAM" 2>/dev/null; then
    out="$(
      team_paths "$ID_TEAM" >/dev/null 2>&1 || exit 1
      reg_exists "$ID_ROLE" || exit 1
      mail_address "$ID_TEAM" "$ID_ROLE" "$2" >/dev/null 2>&1 || exit 1
      team_identity "$ID_TEAM" "$MAIL_ADDR_ROLE"
    )" || out=""
  fi
  printf '%s\n' "${out:-$id}"
}

# _mail_send_one <team> <role> <subject> <body> <re-bead> <sender-identity> [<sender-state>] —
# creates the message, prints its new id. In Beads mode the hook does the delivery; in native mode
# this announces it itself, after the write. <sender-state> is the sender's team folder, where a
# failed notice is logged: a caller that already switched STATE_DIR to the recipient's team
# (_mail_send_target does) passes the one it had before.
_mail_send_one() {
  local team="$1" role="$2" subject="$3" body="$4" re="$5" sender="$6" identity id from_state="${7:-${STATE_DIR:-}}"
  identity="$(team_identity "$team" "$role")"
  [ "$role" != "$WOLFMUX_HUMAN" ] || identity="$WOLFMUX_HUMAN" # the human has no team prefix
  id="$(store_msg_create "$sender" "$identity" "$subject" "$body" "$re")" || return 1
  _mail_send_announce "$id" "$identity" "$sender" "$from_state"
}

# _mail_send_announce <id> <recipient> <sender> <sender-state> — the notice of a stored message; prints the id
_mail_send_announce() {
  local id="$1" identity="$2" sender="$3" from_state="$4" item
  item="$(store_item_json "$id" 2>/dev/null)" || item=""
  if [ -z "$item" ]; then
    mail_notice_report "$id" "$identity" "it could not be read back from the store" "$from_state"
  else
    mail_announce create "$item" "$sender"
    [ -z "${MAIL_ANNOUNCE_ERR:-}" ] || mail_notice_report "$id" "$identity" "$MAIL_ANNOUNCE_ERR" "$from_state"
  fi
  printf '%s\n' "$id"
}

_mail_reply_map() {
  local re="$1" subject="$2" body="$3" self session original
  local refusal="Reply to a direct map message from your own agent pane with --re; nothing was sent."
  caller_resolve
  [ -n "$CALLER_ROLE" ] && [ -z "$CALLER_NOT_HERE" ] && [ "$(store_kind)" = native ] ||
    die "$refusal" 64
  session="$(team_paths "$CALLER_TEAM" && session_name_for_project 2>/dev/null)" ||
    die "$refusal" 64
  [ -n "$session" ] && [ "$session" = "$IDENTITY_SESSION" ] && [ "$ROOT" = "$IDENTITY_ROOT" ] ||
    die "$refusal" 64
  _store_native_num m "$re" >/dev/null 2>&1 || die "$refusal" 64
  self="$(team_identity "$CALLER_TEAM" "$CALLER_ROLE")"
  original="$(store_item_json "$re" 2>/dev/null)" || die "$refusal" 64
  printf '%s' "$original" | "$JQ_BIN" -e --arg self "$self" --arg sender "$MAIL_MAP_SENDER" \
    --arg prefix "$MAIL_MAP_NOTE"$'\n\n' '
    .issue_type == "message" and .created_by == $sender and .assignee == $self and
    (.description | startswith($prefix))' >/dev/null 2>&1 || die "$refusal" 64
  printf '%s' "$body" | "$JQ_BIN" -Rse 'test("[^[:space:]\\p{Cc}\\p{Cf}\\p{Cs}\\p{Co}]")' >/dev/null ||
    die "Write a reply and pass it with --body-file PATH or on standard input with --body-file -." 64
  store_msg_create "$self" "$MAIL_MAP_SENDER" "$subject" "$body" "$re" ||
    die "Could not store the reply to the map." 77
}

# _mail_map_answer_gate <re> <body-file> <all> <words> — before `send --via map` reads the answer: the
# form that keeps the text out of every argument, then the proof that the human runs this. Always
# asked, also where a normal send needs no proof. Dies 64 or 77.
_mail_map_answer_gate() {
  [ "$2" = - ] && [ "$3" = 0 ] && [ "$4" = 2 ] && _store_native_num m "$1" >/dev/null 2>&1 ||
    die_usage 'usage: teamctl send <asker> "<subject>" --re <question> --body-file - --via map'
  declare -F operator_refuse_in_check >/dev/null && declare -F operator_send_guard >/dev/null ||
    die "lib/operator.sh is not loaded, so the human cannot be told apart; nothing was sent" 77
  operator_refuse_in_check "send --via map"
  operator_send_guard
  [ -z "${CALLER_ROLE:-}" ] && [ "$OPERATOR_SENDER" = "$WOLFMUX_HUMAN" ] ||
    die "'teamctl send --via map' is the human's, from their own terminal. Nothing was sent." 77
}

# _mail_map_answer <re> <recipient> <subject> <sender-state> [<touch code>] — the answer on standard input, stored
# only if it answers the question (exit 65 otherwise); prints its id
_mail_map_answer() {
  local id rc=0
  id="$(store_ask_reply "$1" "$WOLFMUX_HUMAN" "$2" "$3" "${5:-}")" || rc=$?
  case "$rc" in
    0) [ -n "$id" ] || die "could not store the answer to $1" ;;
    3 | 4 | 5) die "$1 is not an open question from $2 to you any more. Nothing was sent." 65 ;;
    *) die "could not store the answer to $1" ;;
  esac
  _mail_send_announce "$id" "$2" "$WOLFMUX_HUMAN" "$4"
}

# teamctl send <role>|<team>.<role>|@map|--all "<subject>" ["<body>"] [--body-file <file>|-] [--re <bead-id>]
cmd_send() {
  local all=0 bodyfile="" re="" target="" subject="" body="" ids="" id r self via=""
  local positional=()
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --all) all=1 ;;
      --body-file)
        [ "$#" -ge 2 ] || die_usage "--body-file needs a path"
        bodyfile="$2"
        shift
        ;;
      --re)
        [ "$#" -ge 2 ] || die_usage "--re needs a bead id"
        re="$2"
        shift
        ;;
      --via)
        [ "${2:-}" = map ] || die_usage "--via takes map"
        via=map
        shift
        ;;
      -*) die_usage "unknown option for send: $1" ;;
      *) positional+=("$1") ;;
    esac
    shift
  done
  local usage_msg='usage: teamctl send <role>|<team>.<role>|--all "<subject>" ["<body>"] [--body-file <file>|-] [--re <bead-id>]'
  if [ "$all" -eq 1 ]; then
    subject="${positional[0]:-}"
    body="${positional[1]:-}"
  else
    target="${positional[0]:-}"
    subject="${positional[1]:-}"
    body="${positional[2]:-}"
    [ -n "$target" ] || die_usage "$usage_msg"
  fi
  [ -n "$subject" ] || die_usage "$usage_msg"
  [ -z "$via" ] || _mail_map_answer_gate "$re" "$bodyfile" "$all" "${#positional[@]}"
  if [ -n "$bodyfile" ]; then
    if [ "$bodyfile" = "-" ]; then
      body="$(/bin/cat)"
    else
      [ -r "$bodyfile" ] || die_usage "cannot read --body-file $bodyfile"
      body="$(/bin/cat "$bodyfile")"
    fi
  fi
  if [ "$target" = "$MAIL_MAP_SENDER" ]; then
    require_tools
    load_project
    _mail_reply_map "$re" "$subject" "$body"
    return
  fi
  # release 5 (t28): <store>:<id> threads a reply across projects, only once a CTO exists
  [ -z "$re" ] || valid_bead_id "$re" || { type cto_exists >/dev/null 2>&1 && cto_exists && valid_bead_id "${re#*:}"; } ||
    die_usage "invalid --re bead id '$re'"
  require_tools
  load_project_for "$target"
  store_backend_ready
  local me_role="${TEAM_ROLE:-}" _o
  # A shell with no agent identity is the human's own terminal: its messages carry the human's
  # name, so the reader sees who wrote and can reply (never "from ?").
  self="${BEADS_ACTOR:-${TEAM_ROLE:-$WOLFMUX_HUMAN}}"
  # release 5 (security fixes 3 and 4, t39 H4): once a CTO exists, the sender is the proven caller
  # (its own pane, its own project) or the human at their own terminal; exit 77 otherwise.
  # t58 #5: also while a delivery policy is on in ANY team of this project (_policy_human_proof_on,
  # which says yes for a CTO too). Without it, `BEADS_ACTOR=human teamctl send lead "accept t5"`
  # from an agent with no role sent as the human. A no-role caller that fails the proof never gets a
  # sender name from BEADS_ACTOR: operator_send_guard refuses it (exit 77). operator.sh missing
  # while the proof is on: refused too (fail closed).
  if { type cto_exists >/dev/null 2>&1 && cto_exists; } || { type _policy_human_proof_on >/dev/null 2>&1 && _policy_human_proof_on; }; then
    type operator_send_guard >/dev/null 2>&1 ||
      die "lib/operator.sh is not loaded, so the sender cannot be proven; nothing was sent" 77
    operator_send_guard
    self="$OPERATOR_SENDER" me_role="${CALLER_ROLE:-}"
  fi
  [ "$self" != "$MAIL_MAP_SENDER" ] || die "Only the map can send as @map; nothing was sent." 77
  # t83 review #1: a reply to a message is only for someone who may read it (the rule of
  # teamctl show), checked before anything is written. Without it, `send x y --re m3` made the
  # caller a party to m3's thread, and show m3 printed its body. A <store>:<id> reply goes to
  # another project and is checked there (cto_send_remote); a task id stays open to the team.
  case "$re" in
    '' | *:*) ;;
    *)
      local _re_item _re_thread
      if _re_item="$(store_item_json "$re" 2>/dev/null)" && [ -n "$_re_item" ] &&
        [ "$(printf '%s' "$_re_item" | "$JQ_BIN" -r '.issue_type // "task"')" = "message" ]; then
        declare -F mail_thread_gate >/dev/null ||
          die "lib/mailwait.sh is not loaded, so who may reply to $re cannot be checked; nothing was sent" 77
        _re_thread="$(store_thread_json "$re" 2>/dev/null)"
        [ -n "$_re_thread" ] || _re_thread="$(printf '%s' "$_re_item" | "$JQ_BIN" -c '[.]')"
        mail_thread_gate "send --re" "$(printf '%s' "$_re_item" | "$JQ_BIN" -r '.id // empty')" "$_re_thread"
      fi
      ;;
  esac
  if [ -n "$re" ] && declare -F ask_reply_guard >/dev/null; then ask_reply_guard "$re" "$self" "$all"; fi
  if [ "$all" -eq 1 ]; then
    for r in $(reg_list); do
      [ "$r" != "$me_role" ] || continue
      id="$(_mail_send_one "$TEAM" "$r" "$subject" "$body" "$re" "$self")" || die "could not create a message for '$r'"
      ids="$ids $id"
    done
    say "${ids# }"
  else
    # release 5 (P7, t28): an address in another project goes through the CTO's routing
    if type cto_route_target >/dev/null 2>&1 && cto_route_target "$target"; then
      [ -z "$via" ] || die "$target is in another project: answer $re in your terminal. Nothing was sent." 1
      _o="$(cto_send_remote "$target" "$self" "$subject" "$body" "$re")" || exit $?
      say "$_o"
      return 0
    fi
    case "$re" in *:*) die_usage "invalid --re bead id '$re' (a <store>:<id> reply goes across projects only)" ;; esac
    # the sender's team, taken before _mail_send_target switches STATE_DIR to the recipient's
    local from_state="${STATE_DIR:-}"
    _mail_send_target "$target" "$self" "$re"
    # release 5 (P7, t29): where the CTO team is the voice to the human, others send to the CTO
    if [ "$MAIL_SEND_ROLE" = "$WOLFMUX_HUMAN" ] && type cto_human_send_refused >/dev/null 2>&1 && cto_human_send_refused "$self"; then
      die "$(cto_human_refusal_text "$subject")" 77
    fi
    if [ -n "$via" ]; then
      id="$(printf '%s' "$body" | _mail_map_answer "$re" "$(team_identity "$MAIL_SEND_TEAM" "$MAIL_SEND_ROLE")" "$subject" "$from_state")" || exit $?
      say "$id"
      return 0
    fi
    id="$(_mail_send_one "$MAIL_SEND_TEAM" "$MAIL_SEND_ROLE" "$subject" "$body" "$re" "$self" "$from_state")" || die "could not create the message"
    # A lead's reply to a question its front door holds in its place answers it (ADR-0043).
    if [ -n "$re" ] && declare -F ask_lead_answer >/dev/null; then ask_lead_answer "$re" "$self" "$id"; fi
    say "$id"
  fi
}

# _mail_map_store <recipient> <lead or ""> <role> — the text on stdin becomes one message from the
# map and, when a lead is named, the copy for that lead. Prints the ids, the message first. They are
# read before COMMIT, so ids that cannot be read leave no message; they count only with status 0.
# Fails with sqlite3's status and then neither is there: .bail comes before BEGIN, so a BEGIN that is
# refused cannot leave the inserts to run one by one. The text only passes through pipes: an argument
# list can be read by every program on the machine.
# The server's optional reply prefix is finished with the direct message's ID inside the transaction.
_mail_map_store() {
  local params hex
  params="$("$JQ_BIN" -Rsc --arg sender "$MAIL_MAP_SENDER" --arg recipient "$1" --arg lead "$2" --arg role "$3" \
    --arg note "$MAIL_MAP_NOTE" --arg now "$(now_iso)" --argjson max "$MAIL_MAP_TEXT_MAX" \
    --arg reply "${WOLFMUX_MAP_REPLY_COMMAND:-}" --arg guide "$MAIL_MAP_REPLY_GUIDE" \
    --arg reply_subject "$MAIL_MAP_REPLY_SUBJECT" '
    rtrimstr("\n")
    | if length == 0 or length > $max or any(explode[]; (. < 32 and . != 10) or (. >= 127 and . < 160))
         or ($reply | test("[\\p{Cc}\\p{Cf}\\p{Cs}\\p{Co}\\p{Cn}\\p{Zl}\\p{Zp}]"))
      then error("text") else . end
    | {sender: $sender, recipient: $recipient, lead: $lead, now: $now,
       subject: ("From the map: " + (split("\n")[0])[0:60]),
       body: ($note + "\n\n" + .),
       reply_subject: ($reply_subject + (split("\n")[0])[0:60]),
       reply_start: ($note + "\n\n" + $guide + "\n" + $reply + " m"),
       reply: $reply, text: .,
       copy: ("Copy: the map wrote this to " + $role + ".\n\n" + $note + "\n\n" + .)}' 2>/dev/null)" || return 64
  hex="$(printf '%s' "$params" | /usr/bin/xxd -p | tr -d '\n')"
  _store_native_exec "$(printf ".bail on\nBEGIN IMMEDIATE;\nCREATE TEMP TABLE p AS SELECT CAST(x'%s' AS TEXT) AS j;\n%s\n" "$hex" "
CREATE TEMP TABLE nm(id INTEGER);
INSERT INTO msg(sender,recipient,subject,body,status,created_at,updated_at)
SELECT j->>'sender', j->>'recipient', j->>'subject', j->>'body', 'open', j->>'now', j->>'now' FROM p;
INSERT INTO nm SELECT last_insert_rowid();
UPDATE msg SET subject = (SELECT j->>'reply_subject' FROM p),
               body = (SELECT j->>'reply_start' || msg.id || char(10,10) || (j->>'text') FROM p)
WHERE id = (SELECT id FROM nm) AND (SELECT j->>'reply' FROM p) <> '';
INSERT INTO msg(sender,recipient,subject,body,status,created_at,updated_at)
SELECT j->>'sender', j->>'lead', j->>'subject', j->>'copy', 'open', j->>'now', j->>'now' FROM p WHERE j->>'lead'<>'';
INSERT INTO nm SELECT last_insert_rowid() FROM p WHERE j->>'lead'<>'';
INSERT INTO event(at,actor,kind,ref,detail) SELECT j->>'now', j->>'sender', 'msg_create', 'm'||nm.id, '' FROM p, nm;
SELECT 'm'||id FROM nm ORDER BY rowid;
COMMIT;")" 2>/dev/null # sqlite3 quotes the failing statement
}

# teamctl _map-send <team>.<role> — internal, for the map's server (config/wolfmux/map/send.py): the
# text on stdin goes to one agent, and to its lead as a copy. The sender is always the map's own
# name, whoever runs this and whatever the environment says. It proves nothing and says so in the
# text, so it must never write as the human or as an agent. An agent has `teamctl send` and is refused
# here (77): the server passes no identity (send.py). That stops a mistake, not somebody who clears
# the environment. Exit 0 with the ids: stored, even when a notice could not be filed. Over 128: not known. Anything else: nothing was written.
cmd_map_send() {
  local ids id item identity lead="" from_state rc=0
  [ "$#" -eq 1 ] || die_usage "usage: teamctl _map-send <team>.<role>   (the text on stdin)"
  case "$1" in
    -* | *:* | "$WOLFMUX_HUMAN") die_usage "_map-send needs <team>.<role>" ;;
    *.*) ;;
    *) die_usage "_map-send needs <team>.<role>" ;;
  esac
  [ -z "${TEAM_ROLE:-}${BEADS_ACTOR:-}${WOLFMUX_IDENTITY:-}" ] ||
    die "_map-send is for the map's server, not for an agent: use teamctl send; nothing was sent" 77
  require_tools
  # The team of the address, never the caller's. _mail_send_target says when it does not exist.
  WOLFMUX_TEAM_ARG="${1%%.*}" TEAMCTL_COMMAND="" load_project
  store_backend_ready
  [ "$(store_kind)" = native ] || die "the map can only send in a project with the native store; nothing was sent" 78
  _mail_send_target "$1" "$MAIL_MAP_SENDER"
  from_state="$STATE_DIR"
  identity="$(team_identity "$MAIL_SEND_TEAM" "$MAIL_SEND_ROLE")"
  [ "$MAIL_SEND_ROLE" = "$WOLFMUX_LEAD_ROLE" ] || lead="$(team_identity "$MAIL_SEND_TEAM" "$WOLFMUX_LEAD_ROLE")"
  ids="$(_mail_map_store "$identity" "$lead" "$MAIL_SEND_ROLE")" || rc=$?
  [ "$rc" -ne 64 ] || die_usage "_map-send takes 1 to $MAIL_MAP_TEXT_MAX characters of plain text on stdin; nothing was sent"
  [ "$rc" -le 128 ] || die "the store was interrupted, so it is not known whether the message is there" "$rc"
  [ "$rc" -eq 0 ] || die "could not store the message; nothing was sent"
  [ -n "$ids" ] || die "the store gave no ids back, so it is not known whether the message is there" 129
  say "$ids"
  # From here on nothing may turn a stored message into a failed one.
  for id in $ids; do
    (
      set +e
      item="$(store_item_json "$id" 2>/dev/null)"
      if [ -z "$item" ]; then
        mail_notice_report "$id" "$identity" "it could not be read back from the store" "$from_state"
      else
        mail_announce create "$item" "$MAIL_MAP_SENDER"
        [ -z "${MAIL_ANNOUNCE_ERR:-}" ] || mail_notice_report "$id" "$identity" "$MAIL_ANNOUNCE_ERR" "$from_state"
      fi
    ) >/dev/null 2>&1 || true
    identity="$lead"
  done
}

# teamctl mail [<role>] [--peek] [--json]   |   teamctl mail --wait [<wait options>] (= teamctl wait)
# Who may read whose mail: mail_read_gate (lib/mailwait.sh). The caller is the PROVEN one, never
# BEADS_ACTOR, which anybody can set (t83).
cmd_mail() {
  local role="" peek=0 asjson=0 identity="" caller="" simple="" own=0 rows count line block a rest=()
  for a in "$@"; do
    if [ "$a" = "--wait" ]; then
      for a in "$@"; do
        case "$a" in --wait | --peek) ;; *) rest+=("$a") ;; esac
      done
      cmd_wait ${rest[@]+"${rest[@]}"}
      return
    fi
  done
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --peek) peek=1 ;;
      --json) asjson=1 ;;
      -*) die_usage "unknown option for inbox: $1" ;;
      *) role="$1" ;;
    esac
    shift
  done
  require_tools
  load_project
  caller_require_proven
  caller="$(mail_caller_identity)"
  if [ -n "$role" ]; then
    case "$role" in
      *.*)
        identity_split "$role"
        valid_team_name "$ID_TEAM" || die_usage "$(team_name_error "$ID_TEAM")"
        known_role_name "$ID_ROLE" || die_usage "invalid role '$role'"
        identity="$(team_identity "$ID_TEAM" "$ID_ROLE")"
        simple="$ID_ROLE"
        ;;
      *)
        known_role_name "$role" || die_usage "invalid role '$role'"
        identity="$(team_identity "$TEAM" "$role")"
        simple="$role"
        ;;
    esac
  else
    [ -n "$caller" ] || die_usage "missing <role> (no agent identity in this shell)"
    identity="$caller"
    identity_split "$identity"
    simple="$ID_ROLE"
  fi
  mail_read_gate mail "$identity"
  own="$MAIL_GATE_OWN"
  rows="$(inbox_read "$identity")" || die "could not read the store for '$identity'"
  count="$(printf '%s' "$rows" | "$JQ_BIN" -r 'length' 2>/dev/null)"
  case "$count" in '' | *[!0-9]*) count=0 ;; esac
  if [ "$asjson" -eq 1 ]; then
    printf '%s\n' "$rows"
  elif [ "$count" -eq 0 ]; then
    say "inbox empty"
  else
    while IFS= read -r line; do
      [ -n "$line" ] || continue
      block="$(_mail_render_bead "$line")"
      say "$block"
      say ""
    done < <(printf '%s' "$rows" | "$JQ_BIN" -c '.[]')
  fi
  [ "$own" -eq 1 ] && [ "$peek" -eq 0 ] || return 0
  _mail_inbox_mark_read "$identity" "$simple" "$rows"
}

# _mail_inbox_mark_read <identity> <role> <rows-json> — every message row shown is marked
# read (detached, one store call), every row shown has its inbox line marked delivered (D7: the
# Stop hook does not hand it over again), and the caller's own mail/new/ is emptied into seen/.
_mail_inbox_mark_read() {
  local identity="$1" role="$2" rows="$3" mids seen new base id
  mids="$(printf '%s' "$rows" | "$JQ_BIN" -r '[.[] | select((.issue_type // "task") == "message") | .id] | join(" ")' 2>/dev/null)"
  if [ -n "$mids" ]; then
    # shellcheck disable=SC2086
    (store_msg_read "$identity" $mids >/dev/null 2>&1 &)
  fi
  for id in $(printf '%s' "$rows" | "$JQ_BIN" -r '.[].id // empty' 2>/dev/null); do
    valid_bead_id "$id" || continue
    inbox_mark_item_delivered "$role" "$id"
  done
  seen="$(run_dir_ensure "$role")/mail/seen"
  new="$(run_dir "$role")/mail/new"
  for base in $(/bin/ls -1 "$new" 2>/dev/null); do
    [ -f "$new/$base" ] || continue
    /bin/mv -f "$new/$base" "$seen/$base" 2>/dev/null || true
  done
  _mail_prune_seen "$seen"
}

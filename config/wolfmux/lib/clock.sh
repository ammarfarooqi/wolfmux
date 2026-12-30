#!/bin/bash
# lib/clock.sh: clocks on waits, and their delivery (release 3, task A).
#
# The tool, not an agent, watches how long something has waited. There is no daemon: the lookers that
# already run (the lead's wake waiter, its tenth tool call, `teamctl status`, the dashboard) call
# clock_scan, so an overdue clock is handled by the next look.
#
# The candidates (what is waiting, and for whom) come from lib/clock-task.sh and lib/ask.sh. The
# store holds the clocks and claims each stage once (store_clock_dispatch writes the notice in the
# same transaction), so there are no stamp files per event and two lookers send one notice.
#
# A team that has not set `clocks on` (or is on Beads) costs one policy read: no store call.

# _clock_maybe_on <meta file> - builtins only: 1 when the stored value (or, with none stored, the
# configured default) cannot be `on`, so a team with clocks off costs no fork
_clock_maybe_on() {
  local line value="" key='"policy_clocks":'
  if [ -f "$1" ]; then
    while IFS= read -r line || [ -n "$line" ]; do
      case "$line" in
        *"$key"*)
          value="${line#*"$key"}"
          value="${value#*\"}"
          value="${value%%\"*}"
          break
          ;;
      esac
    done <"$1"
  fi
  [ "${value:-${WOLFMUX_CLOCKS:-}}" = on ]
}

# clock_enabled - 0 only for a loaded native team with `clocks on`
clock_enabled() {
  [ -n "${STATE_DIR:-}" ] || return 1
  _clock_maybe_on "$STATE_DIR/meta.json" || return 1
  [ "$(policy_get clocks 2>/dev/null)" = on ] || return 1
  [ "$(store_kind 2>/dev/null)" = native ]
}

# _clock_int <value> - 0 for whole minutes 1..10080 with no leading zero
_clock_int() {
  case "$1" in "" | 0* | *[!0-9]*) return 1 ;; esac
  [ "${#1}" -le 5 ] && [ "$1" -le 10080 ]
}

# _clock_pair <remind> <escalate> <default-remind> <default-escalate>
_clock_pair() {
  local r="$1" e="$2"
  _clock_int "$r" || r="$3"
  _clock_int "$e" || e="$4"
  if [ "$e" -le "$r" ]; then r="$3" e="$4"; fi
  printf '%s %s\n' "$r" "$e"
}

# clock_minutes <kind> <review-within-or-empty> - "remind escalate", or one field for `question`
# (the human tier's reminder; a propose question's time is its own --within).
clock_minutes() {
  local within="${2:-}" r
  case "$1" in
    review)
      if _clock_int "$within"; then
        r=$((within / 2))
        [ "$r" -ge 1 ] || r=1
        [ "$within" -ge 2 ] || within=2
        printf '%s %s\n' "$r" "$within"
      else
        _clock_pair "${WOLFMUX_CLOCK_REVIEW_REMIND:-}" "${WOLFMUX_CLOCK_REVIEW_ESCALATE:-}" 30 60
      fi
      ;;
    blocked) _clock_pair "${WOLFMUX_CLOCK_BLOCKED_REMIND:-}" "${WOLFMUX_CLOCK_BLOCKED_ESCALATE:-}" 20 40 ;;
    quiet) _clock_pair "${WOLFMUX_CLOCK_QUIET_REMIND:-}" "${WOLFMUX_CLOCK_QUIET_ESCALATE:-}" 20 40 ;;
    handoff) _clock_pair "${WOLFMUX_CLOCK_HANDOFF_REMIND:-}" "${WOLFMUX_CLOCK_HANDOFF_ESCALATE:-}" 20 40 ;;
    question)
      r="${WOLFMUX_CLOCK_HUMAN_REMIND:-}"
      _clock_int "$r" || r=30
      printf '%s\n' "$r"
      ;;
    *) return 1 ;;
  esac
}

# _clock_candidates <function> - its array, one compact line; 1 when it is not there or failed
_clock_candidates() {
  local out
  declare -F "$1" >/dev/null 2>&1 || return 1
  out="$("$1" 2>/dev/null)" || return 1
  printf '%s' "$out" | "$JQ_BIN" -ce 'if type == "array" then . else error("not an array") end' 2>/dev/null
}

# _clock_find <candidates> <kind> <ref> <owner> <started> - 0 when that episode is still wanted
_clock_find() {
  printf '%s' "$1" | "$JQ_BIN" -e --arg k "$2" --arg r "$3" --arg o "$4" --arg s "$5" \
    'any(.[]; .kind == $k and .ref == $r and .owner == $o and .started_at == $s)' >/dev/null 2>&1
}

# _clock_ours <kind> <ref> <owner> - 0 when the running clock is this team's. A quiet or handoff
# clock's owner is the one who holds the task; a review, blocked or question owner may be in another
# team, so the item says whose it is (the task's holder; the question's asker, unless the human).
_clock_ours() {
  local who="$3" item
  case "$1" in
    quiet | handoff) ;;
    *)
      item="$(store_item_json "$2" 2>/dev/null </dev/null)" || return 1
      who="$(printf '%s' "$item" | "$JQ_BIN" -r --arg k "$1" --arg h "${WOLFMUX_HUMAN:-human}" '
        if $k == "question" and (.created_by // "") != $h then .created_by // "" else .assignee // "" end' 2>/dev/null)"
      ;;
  esac
  case "$who" in "" | *:*) return 1 ;; esac
  identity_split "$who"
  [ "$ID_TEAM" = "$TEAM" ]
}

# _clock_start <candidates> <running> <tasks-read> <asks-read> - stop what is over, start what is new
_clock_start() {
  local plan op kind ref owner up started remind escalate id
  plan="$("$JQ_BIN" -rn --argjson c "$1" --argjson run "$2" '
    def row: join("\u001f");
    ($c[] | . as $x
      | ([$run[] | select(.kind == $x.kind and .ref == $x.ref)][0]) as $r
      | if $r == null then ["start", "", $x.kind, $x.ref]
        elif $r.owner != $x.owner or $r.started_at != $x.started_at then ["replace", $r.id, $x.kind, $x.ref]
        else empty end
      | . + [$x.owner, ($x.up // ""), $x.started_at, ($x.remind // "" | tostring), ($x.escalate // "" | tostring)] | row),
    ($run[] | . as $r | select(([$c[] | select(.kind == $r.kind and .ref == $r.ref)] | length) == 0)
      | ["over", .id, .kind, .ref, .owner, "", "", "", ""] | row)' 2>/dev/null)" || return 0
  while IFS=$'\037' read -r op id kind ref owner up started remind escalate; do
    case "$op" in
      over)
        # Only this team's clocks, and only when the producer of that kind really answered.
        if [ "$kind" = question ]; then [ "$4" = 1 ] || continue; else [ "$3" = 1 ] || continue; fi
        _clock_ours "$kind" "$ref" "$owner" || continue
        store_clock_stop "$kind" "$ref" "$kind wait over" "$id" >/dev/null 2>&1 || true
        ;;
      start | replace)
        if [ "$kind" != question ] || [ -n "$remind" ]; then _clock_int "$remind" || continue; fi
        [ -z "$escalate" ] || _clock_int "$escalate" || continue
        if [ "$op" = replace ]; then
          store_clock_stop "$kind" "$ref" "new episode" "$id" >/dev/null 2>&1 || continue
        fi
        store_clock_set "$kind" "$ref" "$owner" "$remind" "$escalate" "$up" "$started" >/dev/null 2>&1 || true
        ;;
    esac
  done <<EOF
$plan
EOF
}

# _clock_qualified <identity> - "<project>:<identity>", an address in another project
_clock_qualified() {
  local project rest
  case "$1" in *:*) ;; *) return 1 ;; esac
  project="${1%%:*}" rest="${1#*:}"
  case "$project" in "" | *[!A-Za-z0-9._-]*) return 1 ;; esac
  case "$rest" in "" | *[!A-Za-z0-9._-]*) return 1 ;; esac
  return 0
}

_clock_announce() { # <message ids, one per line>
  local id item err from_state="${STATE_DIR:-}"
  local s_root="${ROOT:-}" s_key="${PROJECT_KEY:-}" s_pstate="${PROJECT_STATE:-}" s_ptrees="${PROJECT_TREES:-}"
  local s_team="${TEAM:-}" s_trees="${WORKTREES_DIR:-}" s_session="${SESSION:-}"
  for id in $1; do
    # The message is already stored: announce it only (never a second store write). A notice
    # that could not be filed is logged, never returned as a failure: the caller would unmark
    # its key and store the message again (issue #103). A stored message that cannot be read
    # back is such a notice too (review m261 point 3).
    err=""
    item="$(store_item_json "$id" 2>/dev/null)" || item=""
    if [ -z "$item" ]; then
      err="it could not be read back from the store"
    else
      MAIL_ANNOUNCE_ERR=""
      mail_announce create "$item" wolfmux >/dev/null 2>&1 || MAIL_ANNOUNCE_ERR="${MAIL_ANNOUNCE_ERR:-the hand-over failed}"
      err="${MAIL_ANNOUNCE_ERR:-}"
    fi
    # mail_announce switched the loaded team (STATE_DIR and the rest) to the recipient's: the
    # event belongs to the clock's own (sender's) team (m261 point 4), and clock_remote_once
    # keeps its key in that team's folder, so all of it is put back first.
    ROOT="$s_root" PROJECT_KEY="$s_key" PROJECT_STATE="$s_pstate" PROJECT_TREES="$s_ptrees"
    TEAM="$s_team" STATE_DIR="$from_state" WORKTREES_DIR="$s_trees" SESSION="$s_session"
    [ -z "$err" ] ||
      event_log mail-notice-failed wolfmux "$id: $err" 2>/dev/null || true
  done
  return 0
}

# clock_remote_once <key> <command...> - the dedupe of a relayed notice: a key already seen is
# dropped (0, nothing run). The key is marked BEFORE the send and unmarked when the send reports a
# failure, so a crash after the send cannot send it again. The price: a crash between the mark and
# the send loses that one notice (at most once).
clock_remote_once() {
  local dir="$STATE_DIR/clock/sent" key="$1" rc=0
  shift
  /bin/mkdir -p "$dir" 2>/dev/null || return 1
  [ ! -e "$dir/$key" ] || return 0
  (set -o noclobber && : >"$dir/$key") 2>/dev/null || return 1
  "$@" || rc=$?
  [ "$rc" -eq 0 ] || /bin/rm -f "$dir/$key"
  return "$rc"
}

# clock_dispatch <c-id> <stage> <kind> <ref> <owner> <up> <started-at> <due> - one due stage
clock_dispatch() {
  local cid="$1" stage="$2" kind="$3" ref="$4" owner="$5" up="$6" started="$7" due="$8"
  local human="${WOLFMUX_HUMAN:-human}" to="$owner" also="" route="" subject body item title="" what ids rc=0
  if [ "$stage" = 2 ]; then
    to="$up"
    # Above a lead is the human today and the CTO from release 5 on: the relay decides. A handoff
    # goes to whoever sent it, the human included.
    if [ -z "$up" ] || { [ "$up" = "$human" ] && [ "$kind" != handoff ]; }; then
      route=up to="$human"
    fi
  fi

  item="$(store_item_json "$ref" 2>/dev/null)" || item=""
  title="$(printf '%s' "$item" | "$JQ_BIN" -r '.title // ""' 2>/dev/null)"
  if [ "$kind" = question ]; then
    local asker asked tier default
    [ -n "$item" ] || return 0
    IFS=$'\037' read -r asker asked tier <<EOF
$(printf '%s' "$item" | "$JQ_BIN" -r '[.created_by // "", .assignee // "", .ask.tier // ""] | join("\u001f")' 2>/dev/null)
EOF
    [ -n "$asker" ] && [ -n "$asked" ] || return 0
    case "$tier" in
      propose)
        default="$(printf '%s' "$item" | "$JQ_BIN" -r '.ask.default // ""' 2>/dev/null)"
        to="$asked"
        [ "$asker" = "$asked" ] || also="$asker"
        subject="$ref: default applied"
        body="No answer to $ref by $due, so its default now applies.
Question: $title
Default: $default
Asked by $asker of $asked. A later reply is an ordinary message."
        ;;
      human)
        subject="$ref: question waiting"
        body="$ref has had no answer since $started. It has no default and stays open.
Question: $title
Asked by $asker of $asked.
Reply: teamctl send $asker \"Answer\" \"<answer>\" --re $ref"
        ;;
      *) return 0 ;;
    esac
  else
    case "$kind" in
      review) what="waiting for review" ;;
      blocked) what="blocked" ;;
      quiet) what="in progress, but its worker's turn ended and nothing followed" ;;
      handoff) what="handed over and not claimed" ;;
      *) return 0 ;;
    esac
    if [ "$stage" = 1 ]; then subject="$ref: reminder, $kind"; else subject="$ref: escalation, $kind"; fi
    body="$ref has been $what since $started.
Task: $title
Reminded first: $owner
See it: teamctl show $ref"
    # A blocked task says what it is stuck on (t79 step 4): the reason its worker gave
    # (`teamctl blocked` writes it as the task's last note) and the tasks it waits on.
    if [ "$kind" = blocked ] && [ -n "$item" ]; then
      local why blockers bid btitle
      why="$(printf '%s' "$item" | "$JQ_BIN" -r '(.notes // "") | split("\n") | map(select(length > 0)) | last // ""' 2>/dev/null)"
      [ -z "$why" ] || body="$body
Why: $why"
      blockers=""
      for bid in $(printf '%s' "$item" | "$JQ_BIN" -r '.blocked_by[]?' 2>/dev/null); do
        btitle="$(store_item_json "$bid" 2>/dev/null | "$JQ_BIN" -r '.title // ""' 2>/dev/null)"
        blockers="$blockers${blockers:+; }$bid${btitle:+ ($btitle)}"
      done
      [ -z "$blockers" ] || body="$body
Blocked by: $blockers"
    fi
  fi

  # Never a question: a relay only fires the stage, and a propose question's default is applied by
  # store_clock_dispatch below. (A question is asked of a member of this project's own teams: `teamctl
  # ask cto.lead` from a project dies with "no such agent", so its stage 2 never names the CTO.)
  # Stage 2 for the CTO team, as a task the CTO wrote names it ("cto", "cto.<role>"), is relayed too:
  # written here it would sit in this project's store, where the CTO reads nothing (t102). Stage 1 is
  # not: it goes to the owner, and a CTO name there is not an escalation. That one has a local
  # fallback when there is no CTO route (rc 2) or the relay can never work (rc 3: no such agent);
  # a qualified address has none.
  local cto_dest=""
  if [ "$kind" != question ] && [ "$stage" = 2 ] && [ "$route" != up ] && ! _clock_qualified "$to" &&
    declare -F cto_route_target >/dev/null 2>&1 && cto_route_target "$to" >/dev/null 2>&1; then
    cto_dest=1
  fi
  if [ "$kind" != question ] && { [ "$route" = up ] || [ -n "$cto_dest" ] || _clock_qualified "$to"; }; then
    rc=2
    if declare -F clock_remote_notice >/dev/null 2>&1; then
      rc=0
      # `started` is in the key so that a store that numbers its clocks anew cannot hit an old one.
      clock_remote_once "$cid-$stage-${started//[!0-9]/}" clock_remote_notice "$cid" "$stage" "${route:-$to}" \
        "$subject" "$body
Key: clock $cid stage $stage" "$ref" >/dev/null 2>&1 || rc=$?
    fi
    case "$rc" in
      0)
        store_clock_fire "$cid" "$stage" >/dev/null 2>&1 || true
        return 0
        ;;
      2) [ "$route" = up ] || [ -n "$cto_dest" ] || return 0 ;; # no CTO: `up` and a CTO name fall back locally
      3)
        # A failure that cannot heal (no such agent): the old local delivery, once, and it says so.
        if [ -n "$cto_dest" ]; then
          body="$body
Note: this could not be relayed to $to (no such agent or team there), so it is delivered here."
        elif _clock_qualified "$to"; then
          # t103: only the CTO team reaches another project, so this caller never can: this team's
          # lead gets it, once, and the mail says so.
          body="$body
Note: this was meant for $to, but it could not cross projects from here (only the CTO team does), so the lead of this team gets it."
          to="$(team_identity "$TEAM" "${WOLFMUX_LEAD_ROLE:-lead}" 2>/dev/null)" || to=""
          [ -n "$to" ] || to="${WOLFMUX_LEAD_ROLE:-lead}"
        else
          return 0
        fi
        ;;
      *) return 0 ;; # pending (a lock, a team starting): the next look tries again
    esac
  fi

  # The clock's mail is outside mail (ADR-0043): for a team's lead it goes to that team's front
  # door (review round 2 point 2). A question's too (t102): when the asked side was given the front
  # door at ask time the recipient is that role already and nothing changes; a lead asked while the
  # door was off or down gets the door now, as the owner's rule wants.
  if declare -F mail_front_identity >/dev/null 2>&1; then
    to="$(mail_front_identity "$to" wolfmux)"
  fi
  # 3 = stale or already fired; any other failure leaves the stage for the next look.
  ids="$(store_clock_dispatch "$cid" "$stage" "$to" "$subject" "$body" "$also" 2>/dev/null)" || return 0
  _clock_announce "$ids"
}

# clock_scan - one look over the loaded team. Prints nothing, always returns 0.
clock_scan() {
  clock_enabled || return 0
  _clock_look
}

# _clock_look - the look itself, for a caller that has just checked clock_enabled
_clock_look() {
  local tasks asks tasks_read=1 asks_read=1 candidates running due rows
  local cid stage kind ref owner up started when match fresh=""
  local SESSION="${SESSION:-}" # the producers ask tmux about this team's panes
  if declare -F session_name_for_project >/dev/null 2>&1; then SESSION="$(session_name_for_project 2>/dev/null)"; fi
  running="$(store_clocks_json 2>/dev/null)" || return 0
  tasks="$(_clock_candidates clock_task_candidates_json)" || { tasks='[]' tasks_read=0; }
  asks="$(_clock_candidates ask_clock_candidates_json)" || { asks='[]' asks_read=0; }
  candidates="$("$JQ_BIN" -cn --argjson a "$tasks" --argjson b "$asks" '$a + $b' 2>/dev/null)" || return 0
  _clock_start "$candidates" "$running" "$tasks_read" "$asks_read"

  due="$(store_clocks_due_json 2>/dev/null)" || return 0
  # Only this team's: a due row is sent when its episode is one of the candidates.
  rows="$("$JQ_BIN" -rn --argjson d "$due" --argjson c "$candidates" '
    $d[] | . as $r
    | ([$c[] | select(.kind == $r.kind and .ref == $r.ref and .owner == $r.owner and .started_at == $r.started_at)][0]) as $x
    | select($x != null)
    | [.id, (.stage | tostring), .kind, .ref, .owner, ($x.up // ""), .started_at, (.due // "")] | join("\u001f")' 2>/dev/null)" || return 0
  while IFS=$'\037' read -r cid stage kind ref owner up started when <&3; do
    [ -n "$cid" ] || continue
    if [ "$kind" = quiet ]; then
      # A turn may have started since the candidates were read: read once more, for all quiet rows.
      if [ -z "$fresh" ]; then fresh="$(_clock_candidates clock_task_candidates_json)" || fresh=failed; fi
      [ "$fresh" != failed ] || continue
      _clock_find "$fresh" "$kind" "$ref" "$owner" "$started" || continue
      if [ "$stage" = 1 ] && declare -F clock_task_remind_allowed >/dev/null 2>&1 &&
        ! clock_task_remind_allowed "$kind" "$ref" "$owner" >/dev/null 2>&1; then
        store_clock_fire "$cid" 1 >/dev/null 2>&1 || true
        continue
      fi
    fi
    clock_dispatch "$cid" "$stage" "$kind" "$ref" "$owner" "$up" "$started" "$when" 3<&-
  done 3<<EOF
$rows
EOF
  return 0
}

# clock_scan_project - every team of the loaded project that opted in; the caller's team and paths
# stay as they were (each team is looked at in a subshell).
clock_scan_project() {
  local team
  [ -n "${PROJECT_STATE:-}" ] || return 0
  [ "$(store_kind 2>/dev/null)" = native ] || return 0
  for team in $(team_list 2>/dev/null); do
    (team_paths "$team" && clock_scan) || true
  done
  return 0
}

# _clock_mtime <path> - its modification time as an epoch, or nothing. Which stat this is gets
# asked once: only GNU (and busybox) take -c, and there `-f %m` succeeds with junk.
_clock_mtime() {
  if [ -z "${_CLOCK_STAT:-}" ]; then
    if stat -c %Y / >/dev/null 2>&1; then _CLOCK_STAT=gnu; else _CLOCK_STAT=bsd; fi
  fi
  if [ "$_CLOCK_STAT" = gnu ]; then stat -c %Y "$1" 2>/dev/null; else stat -f %m "$1" 2>/dev/null; fi
}

# clock_scan_due [<stamp name>] - 0 at most once per WOLFMUX_STALL_LOOK seconds per team and stamp
clock_scan_due() {
  local stamp="$STATE_DIR/clock/${1:-.looked}" look="${WOLFMUX_STALL_LOOK:-60}" last
  case "$look" in "" | *[!0-9]*) look=60 ;; esac
  /bin/mkdir -p "$STATE_DIR/clock" 2>/dev/null || return 1
  _clock_mtime / >/dev/null # outside the substitution below, so the flavour is kept
  last="$(_clock_mtime "$stamp")" || last=0
  case "$last" in "" | *[!0-9]*) last=0 ;; esac
  [ $(($(now_epoch) - last)) -ge "$look" ] || return 1
  : >"$stamp" 2>/dev/null || return 1
}

# clock_tick <wake|tool|view> - what a looker calls. `tool` (the lead's tool calls) is throttled;
# the wake waiter has its own cadence and a view looks at once. Prints nothing.
clock_tick() {
  if [ "${1:-}" = tool ]; then
    clock_enabled || return 0
    clock_scan_due || return 0
  fi
  clock_scan >/dev/null 2>&1 || true
  # release 5: the CTO team looks at its granted projects (it guards its own re-entry)
  if declare -F cto_clock_peers >/dev/null 2>&1 && clock_enabled; then cto_clock_peers >/dev/null 2>&1 || true; fi
  return 0
}

# _clock_any_on - 0 when some team of the loaded project may have clocks on (builtins only)
_clock_any_on() {
  local meta
  [ "${WOLFMUX_CLOCKS:-}" != on ] || return 0
  for meta in "$PROJECT_STATE/meta.json" "$PROJECT_STATE"/teams/*/meta.json; do
    ! _clock_maybe_on "$meta" || return 0
  done
  return 1
}

# clock_dashboard_tick - the project's teams, for the dashboard. Sets CLOCK_DASHBOARD_ACTIVE=1 when
# at least one native team opted in (the dashboard then does not call itself read-only). The
# dashboard renders often, so a team is scanned once per WOLFMUX_STALL_LOOK (stamp .dashboard).
clock_dashboard_tick() {
  local active
  CLOCK_DASHBOARD_ACTIVE=0
  active="$(
    if [ -z "${PROJECT_STATE:-}" ]; then
      ROOT="$(resolve_root)" || exit 0
      PROJECT_KEY="$(project_key "$ROOT")"
      PROJECT_STATE="$WOLFMUX_DATA/state/$PROJECT_KEY"
      PROJECT_TREES="$WOLFMUX_DATA/worktrees/$PROJECT_KEY"
    fi
    _clock_any_on || exit 0
    [ "$(store_kind)" = native ] || exit 0
    for team in $(team_list); do
      (
        team_paths "$team"
        clock_enabled || exit 0
        printf '1\n'
        clock_scan_due .dashboard || exit 0
        _clock_look >/dev/null 2>&1
      )
    done
  )" 2>/dev/null || true
  case "$active" in *1*) CLOCK_DASHBOARD_ACTIVE=1 ;; esac
  return 0
}

# clock_recall_tick - the lead's own tool calls (main thread; the caller has left subagents out):
# on every tenth one, a detached look. Nothing is forked before the count and the policy say so.
clock_recall_tick() {
  local calls="" every="${WOLFMUX_HOOK_EVERY:-10}"
  [ "${HOOK_ROLE:-}" = "${WOLFMUX_LEAD_ROLE:-lead}" ] || return 0
  [ -r "${HOOK_RUN:-}/calls" ] || return 0
  IFS= read -r calls <"$HOOK_RUN/calls" || true
  case "$calls" in "" | *[!0-9]*) return 0 ;; esac
  calls=$((10#$calls))
  [ "$calls" -gt 0 ] && [ $((calls % every)) -eq 0 ] || return 0
  # A hook loads no project: the team's state directory is the one its run directory is in.
  local STATE_DIR="${STATE_DIR:-${HOOK_RUN%/run/*}}"
  local TEAM="${TEAM:-}" PROJECT_STATE="${PROJECT_STATE:-}"
  if [ -z "$TEAM" ]; then
    case "$STATE_DIR" in */teams/*) TEAM="${STATE_DIR##*/teams/}" ;; *) TEAM="${WOLFMUX_DEFAULT_TEAM:-default}" ;; esac
  fi
  [ -n "$PROJECT_STATE" ] || PROJECT_STATE="${STATE_DIR%/teams/*}"
  clock_enabled || return 0
  (clock_tick tool </dev/null >/dev/null 2>&1 &) >/dev/null 2>&1
  return 0
}

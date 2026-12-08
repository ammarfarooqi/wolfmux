# shellcheck shell=bash
# lib/mailwait.sh — who may read whose mail (t83, issue #106 review), and `teamctl wait`.
#
# The read gate. Mail is private to its addressee:
#   - an agent, proven by the pane proof (caller_resolve), reads its OWN mail and notices;
#   - the lead of a team may LOOK at the mail and notices of the roles of its own team, read-only
#     (nothing is marked read or seen for them): TROUBLESHOOTING.md tells it to, for a worker that
#     never reacts. Never another team's roles, never the human's mail;
#   - the human reads everyone's, proven by the process tree (operator_is_human_reader,
#     lib/operator.sh: a terminal of its own, no agent CLI above it, not an agent's pane; any
#     terminal app, inside tmux too): a caller with no agent role is not taken at its word,
#     because `env -u TEAM_ROLE -u TMUX_PANE teamctl mail lead` would otherwise be the human.
# BEADS_ACTOR is never read to decide who the caller is: anybody can set it.
#
# Honest limit: agents run as the human's macOS user. This stops one plain command or one
# environment variable from reading another agent's mail, not an agent that edits these files.
#
# `teamctl wait [--from <addr>]... [--count <n>] [--timeout <dur>]` (and `teamctl mail --wait`):
# blocks until <n> new items (messages or tasks) arrive in the proven caller's own mail, prints a
# HEADER line for each (id, sender, subject) and exits 0. The body still reaches the agent once,
# through its own hooks (lib/mail.sh), because wait marks nothing read, moves no spool file and
# files no notice. 124: the timeout passed (nothing printed). 64: usage. 69: the store could not
# be read. Default timeout 10m, at most 60m.
#
# How it waits without a fork per poll. Once a second, with builtins only:
#   · the spool: a Claude-family agent's items are spooled by the one delivery path
#     (_mail_deliver_to → _mail_spool_write, lib/mail.sh) as run/<role>/mail/new/<epoch>-<pid>-<id>.json
#     before any hook moves them to mail/seen/; a shell glob lists both folders;
#   · the notice file: every agent, Codex too (which has no spool), gets one inbox_add line per item
#     in $STATE_DIR/inbox/<role>; `[ file -nt stamp ]` (a builtin test) says it changed, and only then
#     is the store read, that second and the two after it (-nt has one-second steps: a line written
#     later in the same second as the stamp is caught by the re-reads);
#   · then it sleeps with `read -t 1` on a pipe of its own (a builtin).
# So an idle wait forks nothing. An id it has not seen before costs a store read, to check the item and
# print its header. As a safety net the store is also read every WOLFMUX_WAIT_RESCAN seconds (300),
# for an item that left neither a spool file nor a notice (a debounced notice line).
# Measured (t83, 20 waiters for 110 s, M-series Mac): the waiting loops used 0.9 % of one core in all;
# one store read costs about 0.3 s CPU, so the 60 s rescan of the first build would have added about
# 10 % of a core for 20 waiters. Now the store is read on activity only, plus every 300 s (2 %).

WOLFMUX_WAIT_DEFAULT="${WOLFMUX_WAIT_DEFAULT:-600}"
WOLFMUX_WAIT_MAX=3600
WOLFMUX_WAIT_RESCAN="${WOLFMUX_WAIT_RESCAN:-300}"

# mail_caller_identity — the proven caller's store identity ("lead", "review.backend"), empty for
# the human. Dies 77 when the process claims a role it cannot prove (caller_require_proven).
mail_caller_identity() {
  caller_require_proven
  [ -n "$CALLER_ROLE" ] || return 0
  team_identity "${CALLER_TEAM:-$WOLFMUX_DEFAULT_TEAM}" "$CALLER_ROLE"
}

# mail_read_gate <what> <identity> — may the caller read <identity>'s mail? Returns 0 and sets
# MAIL_GATE_OWN=1 for the caller's own mail, 0 with MAIL_GATE_OWN=0 for a look that must stay
# read-only (the lead at its team's roles, the human at anyone's). Dies 77 otherwise.
mail_read_gate() {
  local what="$1" identity="$2" me
  MAIL_GATE_OWN=0
  caller_require_proven
  me="$(mail_caller_identity)"
  caller_resolve
  if [ -n "$me" ] && [ "$me" = "$identity" ]; then
    MAIL_GATE_OWN=1
    return 0
  fi
  identity_split "$identity"
  if [ -n "$CALLER_ROLE" ]; then
    # identity_split reads a plain name as a default-team role, but the bare "cto" (the CTO lead
    # in a managed store) and a name with ":" (a party in another project) are in no team of this
    # project, so no lead here may look at their mail (t83 final pass #1; team_of in
    # mail_thread_gate says the same for show).
    if [ "$CALLER_ROLE" = "$WOLFMUX_LEAD_ROLE" ] && [ "$identity" != cto ] &&
      case "$identity" in *:*) false ;; *) true ;; esac &&
      [ "$ID_TEAM" = "${CALLER_TEAM:-$WOLFMUX_DEFAULT_TEAM}" ] &&
      [ "$ID_ROLE" != "${WOLFMUX_HUMAN:-human}" ] && [ "$identity" != "${WOLFMUX_HUMAN:-human}" ]; then
      return 0
    fi
    die "'teamctl $what': $me may read its own mail only, not $identity's$(
      [ "$CALLER_ROLE" = "$WOLFMUX_LEAD_ROLE" ] && printf ' (a lead may look at the roles of its own team, never another team'"'"'s or the human'"'"'s)'
    ). Ask $identity with teamctl send." 77
  fi
  if type operator_is_human_reader >/dev/null 2>&1 && operator_is_human_reader; then return 0; fi
  die "'teamctl $what' for $identity claims no agent role, which means the human, but this process does not look like the human's: ${OPERATOR_WHY:-unknown}. An agent reads its own mail only." 77
}

# mail_inbox_gate <role> — the same rule for the notices of <role> in the loaded team (teamctl
# inbox). MAIL_GATE_OWN as above.
mail_inbox_gate() {
  mail_read_gate inbox "$(team_identity "${TEAM:-$WOLFMUX_DEFAULT_TEAM}" "$1")"
}

# mail_thread_gate <what> <message-id> <thread-json> — teamctl show <message-id>, and
# send --re <message-id> before anything is written. The caller must be the sender or addressee
# of THAT message, the lead of a team its sender or addressee belongs to, or the human. Party
# status never comes from the rest of the thread: a reply someone attached to a message, or sent
# you, makes you no party to the message it answers (t83 review #1). Sets MAIL_THREAD_SHOWN: the
# thread cut down to the messages the caller passes the same rule for (the human: all of it).
# Dies 77 otherwise.
mail_thread_gate() {
  local what="$1" id="$2" thread="$3" me lead=0
  caller_require_proven
  me="$(mail_caller_identity)"
  caller_resolve
  if [ -z "$me" ]; then
    if type operator_is_human_reader >/dev/null 2>&1 && operator_is_human_reader; then
      MAIL_THREAD_SHOWN="$thread"
      return 0
    fi
    die "'teamctl $what' of a message claims no agent role, which means the human, but this process does not look like the human's: ${OPERATOR_WHY:-unknown}." 77
  fi
  [ "$CALLER_ROLE" != "$WOLFMUX_LEAD_ROLE" ] || lead=1
  # seen: the caller is the message's sender or addressee, or (a lead) one of them, not the
  # human, is in its team. A plain name is the default team's (identity_split), except two that
  # belong to no team of this project (t83 review round 2 #1): the bare "cto" the CTO lead writes
  # as in a managed store (_cto_out_sender), and any name with ":" (a party in another project,
  # "<project>:<team>.<role>"). Their team is null, which equals no team.
  MAIL_THREAD_SHOWN="$(printf '%s' "$thread" | "$JQ_BIN" -c --arg me "$me" --argjson lead "$lead" \
    --arg team "${CALLER_TEAM:-$WOLFMUX_DEFAULT_TEAM}" --arg dteam "$WOLFMUX_DEFAULT_TEAM" --arg human "${WOLFMUX_HUMAN:-human}" '
    def team_of: if test(":") or . == "cto" then null elif test("[.]") then sub("[.].*$"; "") else $dteam end;
    def seen: [.created_by // empty, .assignee // empty] as $p
      | ($p | any(.[]; . == $me))
        or ($lead == 1 and ($p | any(.[]; . != $human and team_of == $team)));
    [.[] | select(seen)]' 2>/dev/null)" || MAIL_THREAD_SHOWN=""
  if [ -n "$MAIL_THREAD_SHOWN" ] &&
    printf '%s' "$MAIL_THREAD_SHOWN" | "$JQ_BIN" -e --arg id "$id" 'any(.[]; .id == $id)' >/dev/null 2>&1; then
    return 0
  fi
  MAIL_THREAD_SHOWN=""
  die "'teamctl $what': $me is neither the sender nor the addressee of message $id$(
    [ "$lead" -eq 0 ] || printf ', and neither is in team %s' "${CALLER_TEAM:-$WOLFMUX_DEFAULT_TEAM}"
  ). An agent reads, and replies to, its own mail only." 77
}

# _wait_seconds <text> — 30, 30s, 10m, 1h → seconds on stdout; 1 when it is not a duration
_wait_seconds() {
  local v="$1" n unit
  case "$v" in
    '' | *[!0-9smh]* | [smh]*) return 1 ;;
  esac
  n="${v%[smh]}"
  unit="${v#"$n"}"
  case "$n" in '' | *[!0-9]*) return 1 ;; esac
  case "$unit" in
    '' | s) printf '%s\n' "$((10#$n))" ;;
    m) printf '%s\n' "$((10#$n * 60))" ;;
    h) printf '%s\n' "$((10#$n * 3600))" ;;
  esac
}

# _wait_spool_ids <run-dir> — the ids in mail/new and mail/seen, one per line in WAIT_IDS (globs
# and parameter expansion only: no fork)
_wait_spool_ids() {
  local f base
  WAIT_IDS=""
  for f in "$1"/mail/new/*.json "$1"/mail/seen/*.json; do
    [ -e "$f" ] || continue
    base="${f##*/}"
    base="${base%.json}"
    base="${base##*-}"
    WAIT_IDS="$WAIT_IDS $base"
  done
}

# _wait_store_ids <identity> — the ids of the open items in the store for <identity>
_wait_store_ids() {
  local rows
  rows="$(inbox_read "$1")" || return 1
  printf '%s' "$rows" | "$JQ_BIN" -r '[.[].id // empty] | join(" ")' 2>/dev/null
}

# _wait_header <identity> <id> <from-list> — prints "<id>  from <sender>: <subject>" when the item
# is addressed to <identity> and its sender is in <from-list> (any, when empty). 0 printed, 1 not
# a match, 2 the store could not be read.
_wait_header() {
  local item sender subject kind a ok
  item="$(store_item_json "$2" 2>/dev/null)" || return 2
  [ -n "$item" ] || return 2
  [ "$(printf '%s' "$item" | "$JQ_BIN" -r '.assignee // ""')" = "$1" ] || return 1
  sender="$(printf '%s' "$item" | "$JQ_BIN" -r '.created_by // "?"')"
  subject="$(printf '%s' "$item" | "$JQ_BIN" -r '.title // ""' | LC_ALL=C /usr/bin/tr -d '\000-\037\177' | /usr/bin/cut -c1-160)"
  kind="$(printf '%s' "$item" | "$JQ_BIN" -r '.issue_type // "task"')"
  if [ -n "$3" ]; then
    ok=0
    for a in $3; do [ "$a" != "$sender" ] || ok=1; done
    [ "$ok" -eq 1 ] || return 1
  fi
  if [ "$kind" = message ]; then
    printf '%s  from %s: %s\n' "$2" "$sender" "$subject"
  else
    printf '%s  task from %s: %s\n' "$2" "$sender" "$subject"
  fi
}

# teamctl wait [--from <addr>]... [--count <n>] [--timeout <dur>]
cmd_wait() {
  local from="" count=1 timeout="$WOLFMUX_WAIT_DEFAULT" a me dir known="" got=0 id rc fifo fd=""
  local last_scan ids ifile stamp="" recheck=0 scan
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --from)
        [ "$#" -ge 2 ] && [ -n "$2" ] || die_usage "usage: teamctl wait [--from <addr>]... [--count <n>] [--timeout <dur>]"
        from="$from $2"
        shift
        ;;
      --count)
        case "${2:-}" in '' | *[!0-9]* | 0) die_usage "wait: --count takes a number from 1" ;; esac
        count="$2"
        shift
        ;;
      --timeout)
        timeout="$(_wait_seconds "${2:-}")" || die_usage "wait: --timeout takes 30s, 10m or 1h (at most 60m)"
        shift
        ;;
      *) die_usage "usage: teamctl wait [--from <addr>]... [--count <n>] [--timeout <dur>] (unknown: $1)" ;;
    esac
    shift
  done
  [ "$timeout" -ge 1 ] && [ "$timeout" -le "$WOLFMUX_WAIT_MAX" ] || die_usage "wait: --timeout must be between 1s and 60m"
  require_tools
  load_project
  caller_require_proven
  me="$(mail_caller_identity)"
  [ -n "$me" ] || die_usage "wait: no agent identity in this shell; teamctl wait waits for an agent's own mail"
  # --from names a sender the way send names a recipient: a bare role is of the caller's team
  if [ -n "$from" ]; then
    local list=""
    for a in $from; do
      case "$a" in
        *.*) list="$list $a" ;;
        "${WOLFMUX_HUMAN:-human}") list="$list $a" ;;
        *) list="$list $(team_identity "${CALLER_TEAM:-$WOLFMUX_DEFAULT_TEAM}" "$a")" ;;
      esac
    done
    from="$list"
  fi
  dir="$(run_dir "$CALLER_ROLE")"
  # what is there now is not new: the open items in the store and whatever the spool holds
  known="$(_wait_store_ids "$me")" || die "wait: could not read the store for $me" 69
  _wait_spool_ids "$dir"
  known=" $known $WAIT_IDS "
  # a pipe nobody writes to: `read -t 1` on it is a one-second sleep without a fork
  fifo="$(/usr/bin/mktemp -u "${TMPDIR:-/tmp}/wolfmux-wait.XXXXXX")" && /usr/bin/mkfifo "$fifo" 2>/dev/null && exec 8<>"$fifo" && fd=8; /bin/rm -f "$fifo" 2>/dev/null
  # the notice file and a stamp of when it was last looked at (without a stamp: the rescan only)
  ifile="$(inbox_file "$CALLER_ROLE")"
  stamp="$(/usr/bin/mktemp "${TMPDIR:-/tmp}/wolfmux-wait-stamp.XXXXXX" 2>/dev/null)" && printf x >"$stamp" || stamp=""
  # killed or interrupted: the stamp goes too (t83 review #5); the normal ends remove it below
  _WAIT_STAMP="$stamp"
  trap '[ -z "$_WAIT_STAMP" ] || /bin/rm -f "$_WAIT_STAMP"; exit 130' INT
  trap '[ -z "$_WAIT_STAMP" ] || /bin/rm -f "$_WAIT_STAMP"; exit 143' TERM
  trap '[ -z "$_WAIT_STAMP" ] || /bin/rm -f "$_WAIT_STAMP"; exit 129' HUP
  # a notice written in the same second as the stamp is not newer than it: look at the store on
  # the first two rounds too, as after every later touch (Codex has no spool; t83 review #5)
  recheck=2
  last_scan=0
  SECONDS=0
  while [ "$SECONDS" -lt "$timeout" ]; do
    _wait_spool_ids "$dir"
    ids="$WAIT_IDS"
    scan=0
    if [ -n "$stamp" ] && [ "$ifile" -nt "$stamp" ]; then
      printf x >"$stamp"
      scan=1
      recheck=2
    elif [ "$recheck" -gt 0 ]; then
      recheck=$((recheck - 1))
      scan=1
    fi
    [ $((SECONDS - last_scan)) -lt "$WOLFMUX_WAIT_RESCAN" ] || scan=1
    if [ "$scan" -eq 1 ]; then
      last_scan="$SECONDS"
      ids="$ids $(_wait_store_ids "$me" || true)"
    fi
    for id in $ids; do
      case "$known" in *" $id "*) continue ;; esac
      known="$known$id "
      valid_bead_id "$id" || continue
      rc=0
      _wait_header "$me" "$id" "$from" || rc=$?
      [ "$rc" -ne 2 ] || { [ -z "$stamp" ] || /bin/rm -f "$stamp"; die "wait: could not read $id from the store" 69; }
      [ "$rc" -ne 0 ] || got=$((got + 1))
      if [ "$got" -ge "$count" ]; then
        [ -z "$fd" ] || exec 8<&-
        [ -z "$stamp" ] || /bin/rm -f "$stamp"
        return 0
      fi
    done
    if [ -n "$fd" ]; then
      read -r -t 1 -u "$fd" _ || true
    else
      /bin/sleep 1
    fi
  done
  [ -z "$fd" ] || exec 8<&-
  [ -z "$stamp" ] || /bin/rm -f "$stamp"
  # fewer than --count arrived: a timeout (124), whatever headers were printed (t83 review #5)
  return 124
}

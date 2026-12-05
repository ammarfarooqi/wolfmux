#!/bin/bash
# cto-ledger.sh: what the CTO and the human read about the granted projects (release 5, task E).
#
#   ledger  `teamctl cto ledger`   one line per team of every granted project.
#   digest  `teamctl cto digest`   since the last one: tasks accepted, questions waiting on the
#           [--send]               human, the CTO's decisions, CTO conversation swaps. --send files
#                                  it as one message to the human from cto.comms and writes
#                                  $WOLFMUX_DATA/cto/digest-at.
#
# Other stores are only read, with `sqlite3 -readonly` and the column names of the schema contract.
# A column or table a store does not have yet counts as nothing. With no CTO team every cto_*
# function here returns 1, prints nothing and writes nothing.
#
# The decisions are the ones the CTO lead records with `teamctl decide` (the decisions file of
# team cto in the CTO home).

WOLFMUX_CTO_LEDGER_MAX=4000 # characters of `teamctl cto ledger`
WOLFMUX_CTO_DIGEST_MAX=8000 # characters of one digest

_cto_present() { type cto_exists >/dev/null 2>&1 && cto_exists; }

_cto_human() {
  local human="${WOLFMUX_HUMAN:-human}"
  case "$human" in "" | *[!A-Za-z0-9._-]* | -*) human="human" ;; esac
  printf '%s\n' "$human"
}

# _cto_q <db> <sql>: one read, control characters removed (titles come from other projects)
_cto_q() {
  local out
  out="$("$SQLITE_BIN" -readonly -cmd ".timeout 2000" "$1" "$2" 2>/dev/null)" || return 1
  [ -z "$out" ] || printf '%s\n' "$out" | LC_ALL=C /usr/bin/tr -d '\000-\010\013-\037\177'
}

# _cto_has <db> <table> <column>
_cto_has() { [ "$(_cto_q "$1" "SELECT COUNT(*) FROM pragma_table_info('$2') WHERE name='$3';")" = 1 ]; }

# _cto_kind <state-dir>: native or beads
_cto_kind() { (PROJECT_STATE="$1" && store_kind); }

# _cto_col <column>: SQL for a text on one line
_cto_col() { printf "replace(replace(%s,char(10),' '),char(13),' ')" "$1"; }

# _cto_stamp <column>: SQL for "YYYY-MM-DD HH:MM"
_cto_stamp() { printf "replace(substr(%s,1,16),'T',' ')" "$1"; }

# _cto_closed_events <db>: 0 when the store can tell when a task was closed
_cto_closed_events() { _cto_has "$1" event detail && _cto_has "$1" task failed; }

_CTO_CLOSED_WHERE="e.kind='status' AND json_valid(e.detail) AND json_extract(e.detail,'\$.to')='closed' AND task.status='closed' AND task.failed=0"

# --- the ledger ---------------------------------------------------------------------------

# _cto_teams <state-dir> <db>: the teams with tasks or with agents on record
_cto_teams() {
  local state="$1" db="$2" dir f name
  {
    _cto_q "$db" "SELECT DISTINCT CASE WHEN instr(assignee,'.')>0 THEN substr(assignee,1,instr(assignee,'.')-1) ELSE '$WOLFMUX_DEFAULT_TEAM' END FROM task WHERE assignee NOT IN ('','$(_cto_human)');" || return 1
    for f in "$state"/agents/*.json; do
      [ ! -e "$f" ] || { printf '%s\n' "$WOLFMUX_DEFAULT_TEAM"; break; }
    done
    for dir in "$state"/teams/*/; do
      name="${dir%/}"
      name="${name##*/}"
      for f in "$dir"agents/*.json; do
        [ ! -e "$f" ] || { printf '%s\n' "$name"; break; }
      done
    done
  } | LC_ALL=C /usr/bin/awk '/^[A-Za-z0-9_-]+$/' | LC_ALL=C /usr/bin/sort -u
}

# _cto_team_line <project> <team> <db> <now>
_cto_team_line() {
  local project="$1" team="$2" db="$3" now="$4" mine counts wait="" last=""
  if [ "$team" = "$WOLFMUX_DEFAULT_TEAM" ]; then
    mine="instr(task.assignee,'.')=0 AND task.assignee NOT IN ('','$(_cto_human)')"
  else
    mine="substr(task.assignee,1,$((${#team} + 1)))='$team.'"
  fi
  counts="$(_cto_q "$db" "SELECT 'open '||COALESCE(SUM(status IN ('open','in_progress')),0)||'  review '||COALESCE(SUM(status='review'),0)||'  blocked '||COALESCE(SUM(status='blocked'),0) FROM task WHERE $mine;")" || return 1
  if _cto_has "$db" task status_since; then
    wait="$(_cto_q "$db" "SELECT CASE WHEN s<3600 THEN (s/60)||'m' WHEN s<172800 THEN (s/3600)||'h' ELSE (s/86400)||'d' END||' (t'||id||' '||status||')'
      FROM (SELECT id, status, status_since, max(0, strftime('%s','$now')-strftime('%s',status_since)) AS s FROM task WHERE $mine AND status IN ('review','blocked') AND status_since<>'')
      WHERE s IS NOT NULL ORDER BY status_since, id LIMIT 1;")" || return 1
  fi
  if _cto_has "$db" task accepted_at; then
    last="$(_cto_q "$db" "SELECT $(_cto_stamp accepted_at)||' (t'||id||')' FROM task WHERE $mine AND accepted_at<>'' ORDER BY accepted_at DESC, id DESC LIMIT 1;")" || return 1
  fi
  if [ -z "$last" ] && _cto_closed_events "$db"; then
    last="$(_cto_q "$db" "SELECT $(_cto_stamp e.at)||' (t'||task.id||')' FROM event e JOIN task ON e.ref='t'||task.id WHERE $_CTO_CLOSED_WHERE AND $mine ORDER BY e.rowid DESC LIMIT 1;")" || return 1
  fi
  printf '%s:%s  %s  oldest wait %s  last accepted %s\n' "$project" "$team" "$counts" "${wait:--}" "${last:--}"
}

# _cto_project_lines <project> <key> <now>
_cto_project_lines() {
  local project="$1" state="$WOLFMUX_DATA/state/$2" now="$3" db teams team
  db="$state/store.db"
  if [ "$(_cto_kind "$state")" != native ]; then
    printf '%s  beads store: not read\n' "$project"
    return 0
  fi
  if [ ! -f "$db" ]; then
    printf '%s  no store yet\n' "$project"
    return 0
  fi
  if ! teams="$(_cto_teams "$state" "$db")"; then
    printf '%s  store: not read\n' "$project"
    return 0
  fi
  [ -n "$teams" ] || { printf '%s  no teams yet\n' "$project"; return 0; }
  for team in $teams; do
    _cto_team_line "$project" "$team" "$db" "$now" || printf '%s:%s  store: not read\n' "$project" "$team"
  done
}

# _cto_cap <max> <word>: stdin lines while they fit in <max> characters; the rest become one
# "(N more <word>)" line, which the maximum includes
_cto_cap() {
  LC_ALL=C /usr/bin/awk -v max="$1" -v word="$2" '
    { line[NR] = $0; total += length($0) + 1 }
    END {
      if (total - 1 <= max) { for (i = 1; i <= NR; i++) print line[i]; exit }
      room = max - length(word) - 20
      for (i = 1; i <= NR; i++) {
        used += length(line[i]) + 1
        if (used > room) break
        print line[i]
      }
      printf "(%d more %s)\n", NR - i + 1, word
    }'
}

# cto_ledger_text: one line per team of every granted project
cto_ledger_text() {
  local now name root key granted
  _cto_present || return 1
  now="$(now_iso)"
  cto_projects_tsv | while IFS="$(printf '\t')" read -r name root key granted; do
    [ -n "$key" ] || continue
    _cto_project_lines "$name" "$key" "$now" </dev/null
  done | _cto_cap "$WOLFMUX_CTO_LEDGER_MAX" "teams not shown"
}

# --- the digest ---------------------------------------------------------------------------

_cto_digest_file() { printf '%s/digest-at\n' "$(cto_dir)"; }

_cto_iso_ok() {
  case "$1" in
    [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]Z) return 0 ;;
  esac
  return 1
}

# _cto_since <now> [--since <iso>]: where the digest starts: --since, else the last digest, else
# 24 hours back
_cto_since() {
  local now="$1" since="" file
  shift
  if [ "$#" -gt 0 ]; then
    [ "$#" -eq 2 ] && [ "$1" = --since ] && _cto_iso_ok "$2" ||
      die_usage "usage: teamctl cto digest [--send] [--since <YYYY-MM-DDTHH:MM:SSZ>]"
    printf '%s\n' "$2"
    return 0
  fi
  file="$(_cto_digest_file)"
  if [ -r "$file" ]; then IFS= read -r since <"$file" || true; fi
  _cto_iso_ok "$since" || since="$("$SQLITE_BIN" :memory: "SELECT strftime('%Y-%m-%dT%H:%M:%SZ','$now','-1 day');")"
  printf '%s\n' "$since"
}

# _cto_home_root: the CTO home as load_project would name it
_cto_home_root() { repo_root_of "$(cto_home)"; }

# _cto_scan <project> <state-dir> <since> <cut>: tagged lines for the digest:
# A accepted, W waiting and older than <since>, N waiting and new, X not read
_cto_scan() {
  local project="$1" state="$2" since="$3" cut="$4" db human where asked ask="" new
  db="$state/store.db"
  if [ "$(_cto_kind "$state")" != native ]; then
    printf 'X\t%s (Beads store)\n' "$project"
    return 0
  fi
  [ -f "$db" ] || return 0
  _cto_has "$db" task title || { printf 'X\t%s (store could not be read)\n' "$project"; return 0; }
  where="status='closed'"
  if _cto_has "$db" task accepted_at; then
    _cto_q "$db" "SELECT 'A'||char(9)||'- $project t'||id||' '||$(_cto_col title) FROM task WHERE accepted_at>='$since' AND accepted_at<'$cut' ORDER BY accepted_at, id;" ||
      printf 'X\t%s (accepted tasks)\n' "$project"
    where="task.accepted_at=''"
  else
    where="1"
  fi
  # closed without an accept (no review gate): the close counts
  if _cto_closed_events "$db"; then
    _cto_q "$db" "SELECT 'A'||char(9)||'- $project t'||task.id||' '||$(_cto_col task.title) FROM task WHERE $where AND task.id IN (
        SELECT task.id FROM event e JOIN task ON e.ref='t'||task.id WHERE $_CTO_CLOSED_WHERE AND e.at>='$since' AND e.at<'$cut') ORDER BY task.id;" ||
      printf 'X\t%s (closed tasks)\n' "$project"
  fi
  _cto_has "$db" msg subject || return 0
  human="$(_cto_human)"
  where="(m.recipient='$human' AND m.status='open')"
  if _cto_has "$db" ask tier; then
    ask=" OR EXISTS(SELECT 1 FROM ask a WHERE a.msg_id=m.id AND a.tier='human' AND a.state='open')"
  fi
  new="CASE WHEN m.created_at>='$since' THEN 'N' ELSE 'W' END"
  asked="$(_cto_stamp m.created_at)"
  _cto_q "$db" "SELECT $new||char(9)||'- $project m'||m.id||' (asked '||$asked||') '||$(_cto_col m.subject) FROM msg m
      WHERE ($where$ask) AND NOT (m.sender='cto.comms' AND m.subject LIKE 'CTO digest%') AND m.created_at<'$cut' ORDER BY m.created_at, m.id;" ||
    printf 'X\t%s (waiting questions)\n' "$project"
}

# _cto_swaps <db> <since> <cut>: the CTO lead's conversation swaps (event lead_rotated)
_cto_swaps() {
  [ -f "$1" ] && _cto_has "$1" event detail || return 0
  _cto_q "$1" "SELECT 'CTO conversation swapped at '||at FROM event WHERE kind='lead_rotated' AND at>='$2' AND at<'$3' AND json_valid(detail)
      AND json_extract(detail,'\$.team')='cto' AND COALESCE(json_extract(detail,'\$.result'),'ok')<>'failed' ORDER BY rowid;"
}

# _cto_decisions <home-state-dir> <since> <cut>
_cto_decisions() {
  local file="$1/teams/cto/decisions"
  [ -s "$file" ] || return 0
  LC_ALL=C /usr/bin/awk -F'\t' -v since="$2" -v cut="$3" '
    NF >= 2 && $1 >= since && $1 < cut { t = $2; for (i = 3; i <= NF; i++) t = t " " $i; printf "- %s %s\n", substr($1, 1, 10), t }' "$file" |
    LC_ALL=C /usr/bin/tr -d '\000-\010\013-\037\177'
}

# _cto_tagged <rows> <tags>: the text of the rows with one of those tags
_cto_tagged() {
  printf '%s\n' "$1" | LC_ALL=C /usr/bin/awk -v tags="$2" 'length($0) > 1 && index(tags, substr($0, 1, 1)) && substr($0, 2, 1) == "\t" { print substr($0, 3) }'
}

# _cto_digest_build <since> <cut>: the body; returns 3 and prints nothing when nothing is new.
# Items from <since> up to, not including, <cut> (the next digest starts at <cut>). A question
# still waiting is listed again, but does not alone make a digest unless it is new.
_cto_digest_build() {
  local since="$1" cut="$2" name root key granted home home_state rows accepted waiting fresh decisions swaps unread
  home="$(_cto_home_root)" || return 1
  home_state="$WOLFMUX_DATA/state/$(project_key "$home")"
  rows="$({
    cto_projects_tsv | while IFS="$(printf '\t')" read -r name root key granted; do
      [ -n "$key" ] || continue
      _cto_scan "$name" "$WOLFMUX_DATA/state/$key" "$since" "$cut" </dev/null
    done
    _cto_scan cto "$home_state" "$since" "$cut"
  })"
  accepted="$(_cto_tagged "$rows" A)"
  waiting="$(_cto_tagged "$rows" WN)"
  fresh="$(_cto_tagged "$rows" N)"
  unread="$(_cto_tagged "$rows" X)"
  decisions="$(_cto_decisions "$home_state" "$since" "$cut")"
  swaps="$(_cto_swaps "$home_state/store.db" "$since" "$cut")"
  [ -n "$accepted$fresh$decisions$swaps" ] || return 3
  {
    printf 'Since %s\n' "$since"
    [ -z "$waiting" ] || printf '\nWaiting on you:\n%s\n' "$waiting"
    [ -z "$accepted" ] || printf '\nAccepted:\n%s\n' "$accepted"
    [ -z "$decisions" ] || printf '\nCTO decisions:\n%s\n' "$decisions"
    [ -z "$swaps" ] || printf '\n%s\n' "$swaps"
    [ -z "$unread" ] || printf '\nNot read:\n%s\n' "$unread"
  } | _cto_cap "$WOLFMUX_CTO_DIGEST_MAX" "lines: teamctl cto digest --since $since"
}

# cto_digest_text [--since <iso>]: the digest body, or "nothing new since <time>"
cto_digest_text() {
  local now since rc=0 body
  _cto_present || return 1
  now="$(now_iso)"
  since="$(_cto_since "$now" "$@")" || return $?
  body="$(_cto_digest_build "$since" "$now")" || rc=$?
  case "$rc" in
    0) printf '%s\n' "$body" ;;
    3) printf 'nothing new since %s\n' "$since" ;;
    *) return 1 ;;
  esac
}

# _cto_digest_file_message <subject> <body>: one message to the human in the CTO home store,
# announced like any other (that is what puts it in the human's inbox). Run in a subshell.
_cto_digest_file_message() {
  local id item
  ROOT="$(_cto_home_root)" || return 1
  export WOLFMUX_ROOT="$ROOT"
  PROJECT_KEY="$(project_key "$ROOT")"
  PROJECT_STATE="$WOLFMUX_DATA/state/$PROJECT_KEY"
  PROJECT_TREES="$WOLFMUX_DATA/worktrees/$PROJECT_KEY"
  team_paths cto
  [ "$(store_kind)" = native ] || return 1
  id="$(store_msg_create cto.comms "$(_cto_human)" "$1" "$2")" || return 1
  [ -n "$id" ] || return 1
  item="$(store_item_json "$id" 2>/dev/null)" || item=""
  mail_announce create "$item" cto.comms >/dev/null 2>&1 || true
  printf '%s\n' "$id"
}

# cto_digest_send [--since <iso>]: files the digest and notes the time. Nothing new: sends nothing.
# Who may call it is cto_cmd_digest's check.
cto_digest_send() {
  local now since rc=0 body id file
  _cto_present || return 1
  now="$(now_iso)"
  since="$(_cto_since "$now" "$@")" || return $?
  body="$(_cto_digest_build "$since" "$now")" || rc=$?
  case "$rc" in
    0) ;;
    3) printf 'nothing new since %s\n' "$since"; return 0 ;;
    *) return 1 ;;
  esac
  id="$(_cto_digest_file_message "CTO digest ${now%T*}" "$body")" || return 1
  file="$(_cto_digest_file)"
  /bin/mkdir -p "${file%/*}" && printf '%s\n' "$now" >"$file.tmp.$$" && /bin/mv -f "$file.tmp.$$" "$file" || return 1
  printf 'digest sent: %s\n' "$id"
}

# --- the commands -------------------------------------------------------------------------

# _cto_require_reader <sub>: these show other projects: the human or the CTO team only
_cto_require_reader() {
  caller_require_proven
  [ -n "$CALLER_ROLE" ] || return 0
  [ "$CALLER_TEAM" = cto ] ||
    die "'teamctl cto $1' shows other projects: only the CTO team or the human runs it. Ask the CTO: teamctl send cto \"<subject>\"" 77
}

_cto_require_cto() { _cto_present || die "there is no CTO team yet (the human starts it: teamctl cto start)" 1; }

# teamctl cto ledger
cto_cmd_ledger() {
  [ "$#" -eq 0 ] || die_usage "usage: teamctl cto ledger"
  _cto_require_cto
  _cto_require_reader ledger
  cto_ledger_text
}

# teamctl cto digest [--send] [--since <iso>]
cto_cmd_digest() {
  local send=0 args=()
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --send) send=1 ;;
      --since)
        [ "$#" -ge 2 ] || die_usage "--since needs a time"
        args=(--since "$2")
        shift
        ;;
      *) die_usage "usage: teamctl cto digest [--send] [--since <YYYY-MM-DDTHH:MM:SSZ>]" ;;
    esac
    shift
  done
  _cto_require_cto
  _cto_require_reader digest
  if [ "$send" -eq 0 ]; then
    cto_digest_text ${args[@]+"${args[@]}"}
    return
  fi
  [ -z "$CALLER_ROLE" ] || [ "$CALLER_ROLE" = comms ] ||
    die "only cto.comms or the human sends the digest; without --send you can read it" 77
  cto_digest_send ${args[@]+"${args[@]}"} || die "could not send the digest" 1
}

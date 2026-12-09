#!/bin/bash
# ledger.sh: a lead that stays small (ADR-0040).
#
# Three things, each for the one conversation that cannot be thrown away, the lead's:
#
#   reports   $PROJECT_STATE/reports/<task-id>.md   the whole report `teamctl done` builds, kept as
#             a file beside the store (one place for both stores). The lead's mail names the path
#             and stays under WOLFMUX_REPORT_NOTICE_MAX characters. A task done again after a
#             reopen keeps its earlier reports as <task-id>~1.md, <task-id>~2.md (1 is the oldest).
#   decisions $STATE_DIR/decisions                  one line per decision the lead recorded with
#             `teamctl decide`: "<UTC time><TAB><text>". At most WOLFMUX_DECISIONS_MAX, oldest leave
#             first. A file on both stores, never beads or rows.
#   ledger    `teamctl ledger`                      the team's open work, what was done lately and
#             the decisions, generated from the store, at most WOLFMUX_LEDGER_MAX characters. The
#             lead's SessionStart after a compaction or a resume attaches it (ledger_hook).

WOLFMUX_REPORT_NOTICE_MAX=600  # characters of a Done report that reach the lead through its hooks
WOLFMUX_LEDGER_MAX=4000        # characters of `teamctl ledger`, and of what SessionStart attaches
WOLFMUX_DECISION_MAX=300       # characters of one decision
WOLFMUX_DECISIONS_MAX=30       # decisions kept
WOLFMUX_LEDGER_TITLE=60        # characters of a task title on a ledger line
WOLFMUX_LEDGER_DONE_HOURS=24   # done tasks of at least this many hours back are listed
WOLFMUX_LEAD_STATE_MAX=4500    # characters of the state a rotated lead is given (lead_state_text)

# --- reports ------------------------------------------------------------------------------

# ledger_reports_dir: where the report files live; needs PROJECT_STATE (load_project or
# store_ensure_project)
ledger_reports_dir() { printf '%s/reports\n' "$PROJECT_STATE"; }

# ledger_report_path <task-id>: the newest report of that task: <task-id>.md, or else the newest
# written under its fallback name <task-id>~p<pid>.md (the lock was not had in time). Prints
# <task-id>.md when there is neither (it may not exist).
ledger_report_path() {
  local dir f newest=""
  dir="$(ledger_reports_dir)"
  if [ ! -e "$dir/$1.md" ]; then
    for f in "$dir/$1"~p*.md; do
      [ -e "$f" ] || continue
      [ -n "$newest" ] && [ ! "$f" -nt "$newest" ] || newest="$f"
    done
  fi
  printf '%s\n' "${newest:-$dir/$1.md}"
}

# ledger_report_noted <task-item-json>: the path a report was written to outside the reports
# directory (it could not be written), as `teamctl done` noted it on the task; empty if none
ledger_report_noted() {
  printf '%s' "$1" | "$JQ_BIN" -r '(.notes // "") | [scan("report written to ([^ \n]+\\.md)")] | last // empty | .[0]' 2>/dev/null
}

# ledger_report_save <task-id> <text>: writes the report, atomically. An earlier report of the
# same task moves to the first free <task-id>~<n>.md first, so nothing of it is lost ("~" is not
# in any task id: a Beads child X.1 is not X's first older report). Under a lock (mkdir), so two
# `done` of one task at once do not overwrite one. A lock not had in WOLFMUX_REPORT_LOCK_TRIES
# tenths of a second: the report is written all the same, under a name of its own,
# <task-id>~p<pid>.md, and that path is printed. 1 only when nothing can be written there.
WOLFMUX_REPORT_LOCK_TRIES="${WOLFMUX_REPORT_LOCK_TRIES:-100}"
ledger_report_save() {
  local id="$1" text="$2" dir file n=1 tmp rc=0 locked=0
  valid_bead_id "$id" || return 1
  dir="$(ledger_reports_dir)"
  /bin/mkdir -p "$dir" 2>/dev/null || return 1
  if WOLFMUX_INBOX_LOCK_TRIES="$WOLFMUX_REPORT_LOCK_TRIES" _inbox_lock_dir "$dir/.lock"; then
    locked=1
    file="$dir/$id.md"
  else
    file="$dir/$id~p$$.md"
  fi
  tmp="$file.tmp.$$"
  if [ "$locked" = 1 ] && [ -e "$file" ]; then
    while [ -e "$dir/$id~$n.md" ]; do n=$((n + 1)); done
    /bin/mv -f "$file" "$dir/$id~$n.md" 2>/dev/null || rc=1
  fi
  if [ "$rc" -eq 0 ] && printf '%s\n' "$text" >"$tmp" 2>/dev/null && /bin/mv -f "$tmp" "$file" 2>/dev/null; then
    printf '%s\n' "$file"
  else
    /bin/rm -f "$tmp"
    rc=1
  fi
  [ "$locked" = 0 ] || /bin/rm -rf "$dir/.lock" 2>/dev/null || true
  return "$rc"
}

# ledger_report_older <task-id>: the earlier reports of that task, oldest first, one path a line
ledger_report_older() {
  local dir n=1
  dir="$(ledger_reports_dir)"
  while [ -e "$dir/$1~$n.md" ]; do
    printf '%s\n' "$dir/$1~$n.md"
    n=$((n + 1))
  done
}

# _ledger_cut <max> <text>: the text, or its first <max> characters followed by " [cut]"
# (the marker counts inside <max>). Characters, not bytes: bash substrings under a UTF-8 locale.
_ledger_cut() {
  local max="$1" text="$2"
  if [ "${#text}" -le "$max" ]; then
    printf '%s' "$text"
  elif [ "$max" -le 6 ]; then
    printf '%s' "${text:0:$max}"
  else
    printf '%s [cut]' "${text:0:$((max - 6))}"
  fi
}

# ledger_report_notice <task-id> <identity> <title> <summary> <tests-line> <branch> <sha> <stat-line> <path>
# The text the lead gets for one `teamctl done`, the body of the "Done:" message. Together with
# the "[wolfmux mail] " _mail_render_bead puts before it, at most WOLFMUX_REPORT_NOTICE_MAX
# characters, whatever the fields are. The summary keeps at least WOLFMUX_REPORT_SUMMARY_MIN
# characters: when the fixed lines leave less, the report path goes first (`teamctl show <id>
# --report` reaches it), then the tests line is cut, then the diff stat and the tests line go,
# then the branch is cut. A final cap holds the bound in any case. Characters, not bytes: under a
# locale that is not UTF-8 it switches to one for its own counting, so a cut never splits one.
WOLFMUX_REPORT_SUMMARY_MIN=120
ledger_report_notice() {
  local id="$1" who="$2" title="$3" summary="$4" tests="$5" branch="$6" sha="$7" stat="$8" path="$9"
  local LC_ALL="${LC_ALL:-}" probe loc head read_l note_l tests_l branch_l stat_l path_l step room want out max
  probe="$(printf '\303\251')"
  if [ "${#probe}" -ne 1 ]; then
    for loc in C.UTF-8 en_US.UTF-8 C.utf8; do
      LC_ALL="$loc"
      [ "${#probe}" -ne 1 ] || break
    done
  fi
  max=$((WOLFMUX_REPORT_NOTICE_MAX - 15)) # 15 = "[wolfmux mail] "
  title="$(_hook_title "$title")"
  tests="$(printf '%s' "$tests" | LC_ALL=C tr '\n\r\t' '   ')"
  summary="$(printf '%s' "$summary" | LC_ALL=C /usr/bin/tr -d '\000-\010\013-\037\177')"
  head="DONE $id by $(_ledger_cut 60 "$who"): $(_ledger_cut "$WOLFMUX_LEDGER_TITLE" "$title")"
  read_l="read it: teamctl show $id --report"
  note_l="This item is already marked read and needs no reply."
  # a summary that will be cut needs room for its marker (34) as well
  want="${#summary}"
  [ "$want" -le "$WOLFMUX_REPORT_SUMMARY_MIN" ] || want=$((WOLFMUX_REPORT_SUMMARY_MIN + 34))
  for step in 0 1 2 3 4 5; do
    tests_l="$(_ledger_cut 120 "$tests")"
    branch_l="branch: $(_ledger_cut 80 "$branch") at $(_ledger_cut 12 "${sha:-?}")"
    stat_l="$(_ledger_cut 90 "${stat# }")"
    path_l="full report: $path"
    [ "$step" -lt 1 ] || path_l=""
    [ "$step" -lt 2 ] || tests_l="$(_ledger_cut 50 "$tests")"
    [ "$step" -lt 3 ] || stat_l=""
    [ "$step" -lt 4 ] || tests_l=""
    [ "$step" -lt 5 ] || branch_l="branch: $(_ledger_cut 30 "$branch") at $(_ledger_cut 12 "${sha:-?}")"
    out="$tests_l${branch_l:+
$branch_l}${stat_l:+
$stat_l}${path_l:+
$path_l}
$read_l
$note_l"
    # the lines, plus the newline after the head and after the summary
    room=$((max - ${#head} - ${#out} - 2))
    [ "$room" -lt "$want" ] || break
  done
  [ "$room" -ge 0 ] || room=0
  if [ "${#summary}" -gt "$room" ]; then
    if [ "$room" -ge 54 ]; then
      summary="${summary:0:$((room - 34))} [cut: the rest is in the report]"
    else
      summary="${summary:0:$room}"
    fi
  fi
  out="$head
$summary
$out"
  [ "${#out}" -le "$max" ] || out="${out:0:$max}"
  printf '%s' "$out"
}

# --- decisions ----------------------------------------------------------------------------

ledger_decisions_file() { printf '%s/decisions\n' "$STATE_DIR"; }

# _ledger_decisions_write <content>: the whole file, atomically; "" removes every decision
_ledger_decisions_write() {
  local file tmp
  file="$(ledger_decisions_file)"
  /bin/mkdir -p "${file%/*}" 2>/dev/null || return 1
  tmp="$file.tmp.$$"
  if [ -n "$1" ]; then printf '%s\n' "$1" >"$tmp" 2>/dev/null; else : >"$tmp" 2>/dev/null; fi || {
    /bin/rm -f "$tmp"
    return 1
  }
  /bin/mv -f "$tmp" "$file"
}

# ledger_decisions_text: "1. <date> <text>" per decision, oldest first (newest last)
ledger_decisions_text() {
  local file
  file="$(ledger_decisions_file)"
  [ -s "$file" ] || return 0
  /usr/bin/awk -F'\t' 'NF >= 2 { n++; t = $2; for (i = 3; i <= NF; i++) t = t " " $i; printf "%d. %s %s\n", n, substr($1, 1, 10), t }' "$file"
}

# teamctl decide "<text>" | --list | --drop <n>: the lead's decisions, kept for the ledger
cmd_decide() {
  local mode="add" text="" drop="" file kept count
  case "${1:-}" in
    --list)
      [ "$#" -eq 1 ] || die_usage 'usage: teamctl decide "<text>" | --list | --drop <n>'
      mode="list"
      ;;
    --drop)
      [ "$#" -eq 2 ] || die_usage 'usage: teamctl decide --drop <n>'
      drop="$2"
      case "$drop" in '' | *[!0-9]* | 0*) die_usage "--drop needs the number of a decision, as teamctl decide --list shows it" ;; esac
      mode="drop"
      ;;
    *)
      # a text that starts with "-" is a text: after "--", or as the only argument
      [ "${1:-}" != "--" ] || shift
      [ "$#" -eq 1 ] || die_usage 'usage: teamctl decide "<text>"   (one argument: quote the text)'
      text="$(printf '%s' "$1" | LC_ALL=C tr '\n\r\t' '   ' | LC_ALL=C tr -d '\000-\010\013-\037\177')"
      text="$(printf '%s' "$text" | /usr/bin/sed -e 's/^ *//' -e 's/ *$//')"
      [ -n "$text" ] || die_usage 'a decision cannot be empty: teamctl decide "<text>"'
      [ "${#text}" -le "$WOLFMUX_DECISION_MAX" ] ||
        die_usage "a decision is at most $WOLFMUX_DECISION_MAX characters (this one has ${#text}); say it shorter, and put the detail in a task note"
      ;;
  esac
  require_tools
  load_project
  file="$(ledger_decisions_file)"
  if [ "$mode" = "list" ]; then
    kept="$(ledger_decisions_text)"
    if [ -n "$kept" ]; then say "$kept"; else say "no decisions recorded"; fi
    return 0
  fi
  require_manager decide
  # one writer at a time: two decisions at once both stay (mkdir lock, as the inbox has)
  /bin/mkdir -p "${file%/*}" 2>/dev/null || die "could not write $(short_path "$file")"
  _inbox_lock_dir "$file.lock" || die "the decisions are being written by someone else; try again"
  local msg rc=0
  msg="$(_ledger_decide_locked "$mode" "$file" "$drop" "$text")" || rc=$?
  /bin/rm -rf "$file.lock" 2>/dev/null || true
  [ "$rc" -eq 0 ] || die "$msg"
  say "$msg"
}

# _ledger_decide_locked <add|drop> <file> <n> <text>: the change itself, under the caller's lock;
# prints what to say, or why not (exit 1)
_ledger_decide_locked() {
  local mode="$1" file="$2" drop="$3" text="$4" kept count
  if [ "$mode" = "drop" ]; then
    count="$( (/usr/bin/awk 'NF' "$file" 2>/dev/null || true) | /usr/bin/wc -l | tr -d ' ')"
    if [ "$drop" -gt "${count:-0}" ]; then
      printf 'no decision %s; there are %s: teamctl decide --list' "$drop" "${count:-0}"
      return 1
    fi
    kept="$(/usr/bin/awk -v n="$drop" 'NF { i++; if (i != n) print }' "$file")"
    _ledger_decisions_write "$kept" || { printf 'could not write %s' "$(short_path "$file")"; return 1; }
    printf 'dropped decision %s' "$drop"
    return 0
  fi
  kept="$(/usr/bin/awk 'NF' "$file" 2>/dev/null || true)"
  kept="${kept:+$kept
}$(now_iso)	$text"
  # at most WOLFMUX_DECISIONS_MAX: the oldest leave first
  kept="$(printf '%s\n' "$kept" | /usr/bin/tail -n "$WOLFMUX_DECISIONS_MAX")"
  _ledger_decisions_write "$kept" || { printf 'could not write %s' "$(short_path "$file")"; return 1; }
  count="$(printf '%s\n' "$kept" | /usr/bin/wc -l | tr -d ' ')"
  printf 'decision %s recorded' "$count"
}

# --- the ledger ---------------------------------------------------------------------------

# _ledger_team_rows <rows-json>: only the tasks of the loaded team: the default team's are those
# whose assignee has no team prefix, a named team's those that start with "<team>." (as
# `teamctl tasks` shows them)
_ledger_team_rows() {
  printf '%s' "${1:-[]}" | "$JQ_BIN" -c --arg t "$TEAM" --arg d "$WOLFMUX_DEFAULT_TEAM" '
    [.[] | select(
      (($t == $d) and (((.assignee // "") | test("\\.")) | not)) or
      (($t != $d) and ((.assignee // "") | startswith($t + ".")))
    )]'
}

# _ledger_began_file: where the lead's SessionStart wrote when its conversation began
_ledger_began_file() { printf '%s/run/%s/ledger-began\n' "$STATE_DIR" "$WOLFMUX_LEAD_ROLE"; }

# _ledger_cutoff: the epoch from which done tasks are listed: the start of the lead's
# conversation or 24 hours back, whichever is earlier (so more is listed)
_ledger_cutoff() {
  local now began=""
  now="$(now_epoch)"
  now=$((now - WOLFMUX_LEDGER_DONE_HOURS * 3600))
  if [ -r "$(_ledger_began_file)" ]; then IFS= read -r began <"$(_ledger_began_file)" || true; fi
  case "$began" in '' | *[!0-9]*) began="$now" ;; esac
  [ "$began" -lt "$now" ] || began="$now"
  printf '%s\n' "$began"
}

# _ledger_lines <budget> <more-text>: stdin lines while they fit in <budget> characters; the
# lines that do not fit become one "(N more: <more-text>)" line, which the budget allows for.
# <keep>: "first" keeps the first lines, "last" the last ones (decisions: the newest).
_ledger_lines() {
  local budget="$1" more="$2" keep="${3:-first}" lines=() line out="" used=0 n=0 total i
  while IFS= read -r line; do lines+=("$line"); done
  total="${#lines[@]}"
  [ "$total" -gt 0 ] || return 0
  # all of them when they fit; otherwise room for the "(N more: ...)" line as well
  for line in "${lines[@]}"; do used=$((used + ${#line} + 1)); done
  if [ "$used" -le "$budget" ]; then
    printf '%s\n' "${lines[@]}"
    return 0
  fi
  used=0
  budget=$((budget - ${#more} - 16))
  if [ "$keep" = "last" ]; then
    i=$((total - 1))
    while [ "$i" -ge 0 ]; do
      line="${lines[$i]}"
      [ $((used + ${#line} + 1)) -le "$budget" ] || break
      out="$line${out:+
$out}"
      used=$((used + ${#line} + 1))
      n=$((n + 1))
      i=$((i - 1))
    done
    [ "$n" -eq "$total" ] || out="($((total - n)) older: $more)${out:+
$out}"
  else
    for line in "${lines[@]}"; do
      [ $((used + ${#line} + 1)) -le "$budget" ] || break
      out="${out:+$out
}$line"
      used=$((used + ${#line} + 1))
      n=$((n + 1))
    done
    [ "$n" -eq "$total" ] || out="${out:+$out
}($((total - n)) more: $more)"
  fi
  printf '%s\n' "$out"
}

# _ledger_done_rows <team-rows-json> <cutoff-epoch>: "<id> <who> report: <path>" (or "(no report)")
# for each task closed since then, oldest first
_ledger_done_rows() {
  local rows="$1" cutoff="$2" rows_done
  rows_done="$(printf '%s' "$rows" | "$JQ_BIN" -r --argjson cut "$cutoff" '
    def epoch: (tostring | capture("^(?<d>[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2})(\\.[0-9]+)?(?<z>Z|[+-][0-9]{2}:?[0-9]{2})?$")) as $c
      | (($c.d + "Z") | fromdateiso8601)
        - (if ($c.z // "Z") == "Z" then 0
           else ($c.z | gsub(":"; "")) as $o
             | (if $o[0:1] == "-" then -1 else 1 end) * (($o[1:3] | tonumber) * 3600 + ($o[3:5] | tonumber) * 60) end);
    [.[] | select(.status == "closed") | . + {_at: ((.updated_at // "") | try epoch catch 0)} | select(._at >= $cut)]
    | sort_by(._at) | .[] | "\(.id) \(.assignee // "-")"' 2>/dev/null)"
  [ -n "$rows_done" ] || return 0
  printf '%s\n' "$rows_done" | while IFS=' ' read -r id who; do
    if [ -e "$(ledger_report_path "$id")" ]; then
      printf '%s %s report: %s\n' "$id" "$who" "$(ledger_report_path "$id")"
    else
      printf '%s %s (no report)\n' "$id" "$who"
    fi
  done
}

# ledger_text <all-tasks-json>: the ledger of the loaded team (TEAM, STATE_DIR, PROJECT_STATE),
# at most WOLFMUX_LEDGER_MAX characters. Empty when there is nothing in it at all.
ledger_text() {
  local rows="$1" cutoff open done_rows decisions open_t done_t dec_t head budget open_b done_b dec_b out
  rows="$(_ledger_team_rows "$rows")" || rows="[]"
  cutoff="$(_ledger_cutoff)"
  open="$(printf '%s' "$rows" | "$JQ_BIN" -r --argjson w "$WOLFMUX_LEDGER_TITLE" '
    .[] | select(.status != "closed")
    | "\(.id) \(if ((.blocked_by // []) | length) > 0 then "waiting" else .status end) \(.assignee // "-") \((.title // "") | gsub("[\\n\\r\\t]"; " ") | if length > $w then .[0:$w] + "..." else . end)"' 2>/dev/null)"
  done_rows="$(_ledger_done_rows "$rows" "$cutoff")"
  decisions="$(ledger_decisions_text)"
  [ -n "$open" ] || [ -n "$done_rows" ] || [ -n "$decisions" ] || return 0
  head="[wolfmux ledger] team $TEAM, from the store at $(now_iso). Full detail: teamctl tasks, teamctl show <id> --report, teamctl decide --list."
  open_t="open and in progress:"
  done_t="done since $(/bin/date -u -r "$cutoff" +%Y-%m-%dT%H:%MZ 2>/dev/null):"
  dec_t="decisions (oldest first):"
  # Room: the header and the three section titles first. Decisions take what they need up to a
  # third, done tasks what they need up to half of the rest; open work gets what is left and is
  # the section that says "(N more: teamctl tasks)" (ADR-0040: the done rows and decisions are
  # what a compacted lead cannot get back from one command).
  budget=$((WOLFMUX_LEDGER_MAX - ${#head} - ${#open_t} - ${#done_t} - ${#dec_t} - 12))
  dec_b=$((budget / 3))
  decisions="$(printf '%s\n' "$decisions" | /usr/bin/awk 'NF' | _ledger_lines "$dec_b" "teamctl decide --list" last)"
  done_b=$(((budget - ${#decisions} - 1) / 2))
  done_rows="$(printf '%s\n' "$done_rows" | /usr/bin/awk 'NF' | _ledger_lines "$done_b" "teamctl tasks --status closed")"
  open_b=$((budget - ${#decisions} - ${#done_rows} - 2))
  open="$(printf '%s\n' "$open" | /usr/bin/awk 'NF' | _ledger_lines "$open_b" "teamctl tasks")"
  out="$head
$open_t
${open:-(none)}
$done_t
${done_rows:-(none)}
$dec_t
${decisions:-(none)}"
  # the budget above already keeps it inside; this is the backstop
  printf '%s\n' "$out" | _hook_cap "$WOLFMUX_LEDGER_MAX"
}

# teamctl ledger: the team's ledger, as the lead's SessionStart attaches it after a compaction
cmd_ledger() {
  local rows text
  [ "$#" -eq 0 ] || die_usage "usage: teamctl ledger"
  require_tools
  load_project
  store_backend_ready
  store_ensure >/dev/null 2>&1 || true
  rows="$(store_tasks_json "" "")" || die "could not read the store"
  text="$(ledger_text "$rows")"
  if [ -n "$text" ]; then say "$text"; else say "the ledger is empty: no open task, nothing done in the last ${WOLFMUX_LEDGER_DONE_HOURS}h, no decision"; fi
}

# --- the state of a rotated lead (release 1b) ------------------------------------------------

# The marker lib/rotate.sh writes before it swaps the lead's conversation, and the one this
# writes (the new conversation's session id) once that conversation has started.
WOLFMUX_LEAD_SWAP_PENDING="memory/lead-swap.pending"
WOLFMUX_LEAD_SWAP_STARTED="memory/lead-swap.started"

# _lead_state_approvals: the team's pending approvals as a JSON array. A file that cannot be read
# is listed too: its id must not be lost.
_lead_state_approvals() {
  local file id one out=""
  for file in "$(approvals_dir)"/A*.json; do
    [ -f "$file" ] || continue
    id="${file##*/}"
    id="${id%.json}"
    # slurped: an empty file, or a half-written one, must fail and not just print nothing
    one="$("$JQ_BIN" -cs --arg id "$id" 'if length == 1 and (.[0] | type) == "object" then .[0] else error("unreadable") end
      | select(.status == "pending")
      | {id: $id, h: "\($id) \(.role // "?") \(.tool // "?")", t: "", at: (.created_epoch // 0)}' "$file" 2>/dev/null)" ||
      one="{\"id\":\"$id\",\"h\":\"$id (unreadable)\",\"t\":\"\",\"at\":0}"
    out="$out$one
"
  done
  printf '%s' "$out" | "$JQ_BIN" -cs 'sort_by([.at, (.id[1:] | tonumber? // 0)])'
}

# lead_state_text <team>: what a fresh lead conversation must know, at most
# WOLFMUX_LEAD_STATE_MAX characters: pending approvals, unread messages, tasks in review, open
# tasks, and what was done and decided. When it does not fit, the done part goes first, then the
# titles and subjects, then everything but the ids; ids that still do not fit leave the newest
# tasks listed (review before open) and "N more: teamctl tasks". Approval and message ids are
# never left out, even if they alone are over the limit. Size never fails it. 1 only when the store cannot be read,
# so the ids cannot be known: then there is no rotation.
lead_state_text() {
  local team="$1" identity tasks inbox approvals recent done_rows decisions cutoff
  if [ "$team" != "${TEAM:-}" ] || [ -z "${STATE_DIR:-}" ]; then team_paths "$team"; fi
  identity="$(team_identity "$team" "$WOLFMUX_LEAD_ROLE")"
  case "$(store_kind)" in
    beads) tasks="$(_bd_bounded 5 store_tasks_json "" "")" || return 1 ;;
    *) tasks="$(store_tasks_json "" "")" || return 1 ;;
  esac
  printf '%s' "$tasks" | "$JQ_BIN" -e 'type == "array"' >/dev/null 2>&1 || return 1
  inbox="$(inbox_read "$identity" 5)" || return 1
  tasks="$(_ledger_team_rows "$tasks")" || return 1
  approvals="$(_lead_state_approvals)" || return 1
  cutoff="$(_ledger_cutoff)"
  done_rows="$(_ledger_done_rows "$tasks" "$cutoff" | _ledger_lines 800 "teamctl tasks --status closed" last)"
  decisions="$(ledger_decisions_text | _ledger_lines 600 "teamctl decide --list" last)"
  recent="done recently:
${done_rows:-(none)}
decisions (oldest first):
${decisions:-(none)}"
  # tasks and messages go in on stdin: together they can be larger than one argument may be
  printf '%s\n%s\n' "$tasks" "$inbox" | "$JQ_BIN" -rs \
    --argjson approvals "$approvals" --arg recent "$recent" --arg team "$team" \
    --argjson max "$WOLFMUX_LEAD_STATE_MAX" --argjson w "$WOLFMUX_LEDGER_TITLE" '
    def clean: (. // "") | tostring | gsub("[\u0000-\u001f\u007f]"; " ")
      | if length > $w then .[0:$w] + "..." else . end;
    def row($h): {id: .id, h: $h, t: (.title | clean), at: [(.created_at // "" | tostring), (.id | length), .id]};
    .[0] as $tasks | .[1] as $inbox
    | [ {name: "pending approvals", rows: $approvals},
        {name: "unread messages", rows: [$inbox[] | select(.issue_type == "message")
            | row("\(.id) from \(if (.created_by // "") == "" then "?" else .created_by end)")]},
        {name: "tasks in review", rows: [$tasks[] | select(.status == "review")
            | row("\(.id) \(.status) \(.assignee // "-")")]},
        {name: "open tasks", rows: [$tasks[] | select(.status != "closed" and .status != "review")
            | row("\(.id) \(if ((.blocked_by // []) | length) > 0 then "waiting" else .status end) \(.assignee // "-")")]} ] as $sections
    | "[wolfmux lead state] team \($team): written by wolfmux when it replaced your conversation. Full detail: teamctl mail, teamctl tasks, teamctl approvals, teamctl ledger." as $head
    | def full($titles; $tail):
        [$head] + [$sections[] | "\(.name):", (if (.rows | length) == 0 then "(none)"
          else (.rows[] | if $titles and .t != "" then "\(.h): \(.t)" else .h end) end)] + [$tail]
        | join("\n");
      def listed($keep):
        [$head] + [$sections[] | "\(.name):", ([.rows[] | .id | select($keep[.])] | if length == 0 then "(none listed)" else join(" ") end)]
        | join("\n");
      "recently done and decisions left out: teamctl ledger" as $left
    | full(true; $recent) as $a
    | if ($a | length) <= $max then $a
      else full(true; $left) as $b
      | if ($b | length) <= $max then $b
        else full(false; $left) as $c
        | if ($c | length) <= $max then $c
          else ([$sections[].rows | length] | add) as $total
          # approvals and messages are always listed; only tasks are cut: review first, newest first
          | [$sections[0, 1].rows[].id] as $must
          | [$sections[2, 3].rows | sort_by(.at) | reverse | .[]] as $queue
          | ($max - ($head | length) - ([$sections[] | (.name | length) + 18] | add) - 40
             - ([$must[] | length + 1] | add // 0)) as $room
          | (reduce $queue[] as $q ({used: 0, n: 0, keep: ([$must[] | {key: ., value: true}] | from_entries), full: false};
              if .full or (.used + ($q.id | length) + 1) > $room then .full = true
              else .used += ($q.id | length) + 1 | .n += 1 | .keep[$q.id] = true end)) as $fit
          | ($total - ($must | length) - $fit.n) as $cut
          | listed($fit.keep) + (if $cut > 0 then "\n\($cut) more: teamctl tasks" else "" end)
          end
        end
      end'
}

# ledger_fresh_pending: in a SessionStart hook, 0 when this is the new conversation of a
# rotated lead
ledger_fresh_pending() {
  [ "$HOOK_ROLE" = "$WOLFMUX_LEAD_ROLE" ] && [ "$HOOK_SOURCE" = "startup" ] && [ -e "$HOOK_RUN/$WOLFMUX_LEAD_SWAP_PENDING" ] &&
    { ! type -t rotate_lead_pending_ours >/dev/null || rotate_lead_pending_ours; } # t47 #2: only the rotation's own conversation
}

# ledger_fresh_start: the whole SessionStart answer of a rotated lead, in this order: state,
# checkpoint, unread mail with what is left of the hook's cap. No team notes. The state is built
# before anything marks mail, and only what is shown in full is marked.
ledger_fresh_start() {
  local state identity="${BEADS_ACTOR:-$HOOK_ROLE}" inbox
  local lost="[wolfmux lead state] wolfmux replaced your conversation, but the store did not answer, so the state is not shown. Read it now: teamctl mail, teamctl ledger, teamctl approvals."
  hook_input .session_id >"$HOOK_RUN/$WOLFMUX_LEAD_SWAP_STARTED" 2>/dev/null || true
  # no team, no state: the marker stays, so the next start tries again
  if ! _ledger_hook_team; then
    hook_context "$lost"
    return 0
  fi
  /bin/rm -f "${HOOK_RUN:?}/${WOLFMUX_LEAD_SWAP_PENDING:?}" 2>/dev/null || true
  # t113: the first words of the new conversation say that its session crons are gone
  if declare -F _rotate_crons_line >/dev/null 2>&1; then hook_context "[wolfmux] $(_rotate_crons_line "$HOOK_RUN/memory")"; _rotate_crons_clear "$HOOK_RUN/memory"; fi
  _mail_hook_state_dir
  # the state lists what was done since the OLD conversation began, so the new start is written after
  state="$(lead_state_text "$TEAM")" || state=""
  now_epoch >"$HOOK_RUN/ledger-began" 2>/dev/null || true
  if [ -z "$state" ]; then
    hook_context "$lost"
  else
    hook_context "$state"
  fi
  _memory_fresh_checkpoint
  if [ -n "$state" ] && inbox="$(inbox_read "$identity" 5)"; then
    mail_fresh_unread "$identity" "$inbox" $((WOLFMUX_HOOK_MAX_CHARS - ${#HOOK_CONTEXT} - 2))
  fi
  [ -z "$(/bin/ls -1 "$HOOK_RUN/mail/new" 2>/dev/null | /usr/bin/head -1)" ] || agent_attention "$HOOK_ROLE"
}

# --- the lead's SessionStart ----------------------------------------------------------------

# _ledger_hook_team: TEAM, STATE_DIR and PROJECT_STATE from the run directory, without the tmux
# call load_project would make. STATE_DIR is $PROJECT_STATE or $PROJECT_STATE/teams/<team>.
_ledger_hook_team() {
  STATE_DIR="${HOOK_RUN%/run/*}"
  case "$STATE_DIR" in
    */teams/*)
      TEAM="${STATE_DIR##*/teams/}"
      PROJECT_STATE="${STATE_DIR%/teams/*}"
      ;;
    *)
      TEAM="$WOLFMUX_DEFAULT_TEAM"
      PROJECT_STATE="$STATE_DIR"
      ;;
  esac
  valid_team_name "$TEAM"
}

# ledger_session_start: the lead's part of SessionStart (ADR-0040): a new conversation records
# when it began; one that was compacted or resumed gets the ledger back. Never a worker, never at
# a fresh start, never with nothing in it. One Beads read, inside the hook run's one budget.
ledger_session_start() {
  local rows text
  [ "$HOOK_ROLE" = "$WOLFMUX_LEAD_ROLE" ] || return 0
  _ledger_hook_team || return 0
  case "$HOOK_SOURCE" in
    startup | clear)
      now_epoch >"$HOOK_RUN/ledger-began" 2>/dev/null || true
      return 0
      ;;
    compact | resume) ;;
    *) return 0 ;;
  esac
  case "$(store_kind)" in
    beads) rows="$(_bd_bounded 5 store_tasks_json "" "")" || rows="" ;;
    *) rows="$(store_tasks_json "" "")" || rows="" ;;
  esac
  if ! printf '%s' "$rows" | "$JQ_BIN" -e 'type == "array"' >/dev/null 2>&1; then
    hook_context "[wolfmux ledger] the store did not answer in time, so the ledger is not shown here. Read it now: teamctl ledger"
    return 0
  fi
  text="$(ledger_text "$rows")"
  [ -z "$text" ] || hook_context "$text"
}

# ledger_hook <Event>: the contract is lib/hooks.sh's header
ledger_hook() {
  case "$1" in
    SessionStart) ledger_session_start ;;
  esac
}

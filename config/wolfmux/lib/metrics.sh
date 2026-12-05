#!/bin/bash
# metrics.sh — `teamctl metrics` (release 1, measure): what happened to tasks and messages.
# A report only. It reads the native store; it stops, refuses and reminds nobody.
# Needs common.sh and store.sh. lib/tokens.sh is optional: its two functions
# (tokens_task_json, tokens_usage_lines) are called only when they exist.
#
# Status history is ordered by event.rowid, never by `at`: stamps have one-second resolution.
# A failed query is silent: its line says "not measured yet" and the report goes on.
# The only write the command may cause is lib/tokens.sh caching a task_tokens event.
# The SQL text is built from constants only; every value travels in the _sq params.

# _metrics_team <column> — SQL: is the identity in <column> part of p.j->>'team'? ('' = all)
_metrics_team() {
  printf "((SELECT j->>'team' FROM p)='' OR ((SELECT j->>'team' FROM p)='default' AND instr(%s,'.')=0) OR substr(%s,1,length((SELECT j->>'team' FROM p))+1)=(SELECT j->>'team' FROM p)||'.')" "$1" "$1"
}

# _metrics_closed — CTEs: "k" is every close in the period (team: the assignee as the closing
# event recorded it); "c" is each closed task once, at its last close of those. Weeks are ISO
# weeks, named by their Thursday (SQLite may lack %G). task.failed speaks only for the last
# close a task ever had, so earlier closes do not count as failed.
_metrics_closed() {
  printf ", k0 AS (SELECT e.ref AS ref, e.rowid AS rid, e.at AS at, date(e.at,'-3 days','weekday 4') AS thu, CASE WHEN e.rowid=(SELECT MAX(z.rowid) FROM event z WHERE z.kind='status' AND z.ref=e.ref AND z.detail->>'to'='closed') THEN COALESCE((SELECT t.failed FROM task t WHERE t.id=CAST(substr(e.ref,2) AS INTEGER)),0) ELSE 0 END AS failed FROM event e WHERE e.kind='status' AND e.detail->>'to'='closed' AND e.at>=(SELECT j->>'since' FROM p) AND %s), k AS (SELECT ref, rid, at, failed, printf('%%s-W%%02d', strftime('%%Y',thu), (strftime('%%j',thu)-1)/7+1) AS week FROM k0), c AS (SELECT ref, rid, week FROM k WHERE rid IN (SELECT MAX(rid) FROM k GROUP BY ref)) " "$(_metrics_team "e.detail->>'assignee'")"
}

_metrics_duration() { # <seconds>
  local s="$1"
  if [ "$s" -lt 60 ]; then
    printf '%ss\n' "$s"
  elif [ "$s" -lt 3600 ]; then
    printf '%sm %ss\n' "$((s / 60))" "$((s % 60))"
  elif [ "$s" -lt 86400 ]; then
    printf '%sh %sm\n' "$((s / 3600))" "$((s % 3600 / 60))"
  else
    printf '%sd %sh\n' "$((s / 86400))" "$((s % 86400 / 3600))"
  fi
}

# Each close is judged by the next reopen after it: undone when that came within 7 days, else
# pending while the close is younger than 7 days, else accepted.
_metrics_tasks() { # <params>
  local rows total=0 failed=0 accepted=0 pending=0 undone=0 w n f a q u line table=""
  printf '\nTasks\n'
  if ! rows="$(_sq "$(_metrics_closed), s AS (SELECT k.week, k.failed,
  CASE WHEN unixepoch((SELECT x.at FROM event x WHERE x.kind='status' AND x.ref=k.ref AND x.rowid>k.rid AND x.detail->>'from'='closed' ORDER BY x.rowid LIMIT 1))-unixepoch(k.at)<=604800 THEN 'undone'
       WHEN unixepoch((SELECT j->>'now' FROM p))-unixepoch(k.at)<604800 THEN 'pending'
       ELSE 'accepted' END AS state FROM k)
SELECT week, COUNT(*), SUM(failed<>0), SUM(state='accepted'), SUM(state='pending'), SUM(state='undone') AS undone FROM s GROUP BY week ORDER BY week;" "$1" 2>/dev/null)"; then
    printf '  closed:       not measured yet\n  accepted:     not measured yet\n  reopen rate:  not measured yet\n'
    return 0
  fi
  while IFS='|' read -r w n f a q u; do
    [ -n "$w" ] || continue
    total=$((total + n)) failed=$((failed + f)) accepted=$((accepted + a))
    pending=$((pending + q)) undone=$((undone + u))
    line="$(printf '  %-10s %7s %7s %9s %8s %9s' "$w" "$n" "$f" "$a" "$q" "$u")"
    table="$table$line"$'\n'
  done <<<"$rows"

  printf '  closed:       %s (failed %s)\n' "$total" "$failed"
  printf '  accepted:     %s   pending: %s   reopened within 7 days: %s\n' "$accepted" "$pending" "$undone"
  if [ "$total" -gt 0 ]; then
    printf '  reopen rate:  %s%% (%s of %s)\n' "$(((undone * 100 + total / 2) / total))" "$undone" "$total"
    printf '\n  %-10s %7s %7s %9s %8s %9s\n' week closed failed accepted pending reopened
    printf '%s' "$table"
  else
    printf '  reopen rate:  n/a\n'
  fi
}

# Blocked to answered: from each `blocked` event, the first later event (by rowid) that is the
# task's next status change, or a message to its assignee that names the task.
_metrics_blocked() { # <params>
  local out n median waiting
  if ! out="$(_sq ", b AS (SELECT rowid AS rid, at, ref, detail->>'assignee' AS who FROM event WHERE kind='status' AND detail->>'to'='blocked' AND at>=(SELECT j->>'since' FROM p) AND $(_metrics_team "detail->>'assignee'")),
 a AS (SELECT b.at AS at, (SELECT x.at FROM event x WHERE x.rowid>b.rid AND ((x.kind='status' AND x.ref=b.ref) OR (x.kind='msg_create' AND EXISTS(SELECT 1 FROM msg m WHERE m.id=CAST(substr(x.ref,2) AS INTEGER) AND m.recipient=b.who AND m.task_id=CAST(substr(b.ref,2) AS INTEGER)))) ORDER BY x.rowid LIMIT 1) AS done FROM b),
 v AS (SELECT unixepoch(done)-unixepoch(at) AS secs FROM a WHERE done IS NOT NULL)
SELECT (SELECT COUNT(*) FROM v),
 (SELECT CAST(AVG(secs) AS INTEGER) FROM (SELECT secs FROM v ORDER BY secs LIMIT 2-(SELECT COUNT(*) FROM v)%2 OFFSET (SELECT (COUNT(*)-1)/2 FROM v))),
 (SELECT COUNT(*) FROM a WHERE done IS NULL);" "$1" 2>/dev/null)"; then
    printf '\n  median blocked to answered:  not measured yet\n'
    return 0
  fi
  IFS='|' read -r n median waiting <<<"$out"
  if [ "${n:-0}" -gt 0 ]; then
    median="$(_metrics_duration "$median")"
  else
    median="n/a"
  fi
  printf '\n  median blocked to answered:  %s (%s answered, %s still waiting)\n' "$median" "${n:-0}" "${waiting:-0}"
}

_metrics_human() { # <params>
  local out closed="" msgs="" none="" named="" all=""
  printf '\nMessages to the human\n'
  if out="$(_sq "$(_metrics_closed), h AS (SELECT detail AS ref FROM event WHERE kind='msg_human' AND detail IN (SELECT ref FROM c))
SELECT (SELECT COUNT(*) FROM c), (SELECT COUNT(*) FROM h), (SELECT COUNT(*) FROM c WHERE ref NOT IN (SELECT ref FROM h));" "$1" 2>/dev/null)"; then
    IFS='|' read -r closed msgs none <<<"$out"
    if [ "${closed:-0}" -gt 0 ]; then
      printf '  per closed task:        %s (%s messages, %s closed tasks)\n' \
        "$(/usr/bin/awk -v m="$msgs" -v c="$closed" 'BEGIN { printf "%.2f", m / c }')" "$msgs" "$closed"
      printf '  closed tasks with none: %s%% (%s of %s), of messages that name a task\n' "$(((none * 100 + closed / 2) / closed))" "$none" "$closed"
    else
      printf '  per closed task:        n/a\n  closed tasks with none: n/a\n'
    fi
  else
    printf '  per closed task:        not measured yet\n  closed tasks with none: not measured yet\n'
  fi
  if out="$(_sq "SELECT COUNT(*), COALESCE(SUM(detail<>''),0) FROM event WHERE kind='msg_human' AND at>=(SELECT j->>'since' FROM p) AND $(_metrics_team actor);" "$1" 2>/dev/null)"; then
    IFS='|' read -r all named <<<"$out"
    printf '  %s of %s messages to the human name a task; %s do not\n' "${named:-0}" "${all:-0}" "$((${all:-0} - ${named:-0}))"
  else
    printf '  messages naming a task: not measured yet\n'
  fi
}

# Tokens per closed task. lib/tokens.sh decides what can be measured; a task it cannot
# measure (no answer, or an "unmeasured" one) is left out of N and of every number.
_metrics_tokens() { # <params>
  local params="$1" refs ref week json lines="" total=0
  printf '\nTokens per closed task (estimate: tokens the assignee used while the task was in progress)\n'
  if [ "$(type -t tokens_task_json)" != function ]; then
    printf '  not measured yet\n'
    return 0
  fi
  if ! refs="$(_sq "$(_metrics_closed) SELECT ref, week FROM c ORDER BY week, rid;" "$params" 2>/dev/null)"; then
    printf '  not measured yet\n'
    return 0
  fi
  # optional: lets tokens.sh read every task's periods once; not inside $(), or it is lost
  if [ "$(type -t tokens_prepare)" = function ]; then
    tokens_prepare >/dev/null 2>&1 </dev/null || true
  fi
  while IFS='|' read -r ref week; do
    [ -n "$ref" ] || continue
    total=$((total + 1))
    json="$(tokens_task_json "$ref" 2>/dev/null </dev/null)" || continue
    json="$(printf '%s' "$json" | "$JQ_BIN" -c --arg week "$week" \
      'select(type=="object" and (has("unmeasured")|not) and has("input")) | . + {week:$week}' 2>/dev/null)" || continue
    [ -n "$json" ] || continue
    lines="$lines$json"$'\n'
  done <<<"$refs"
  printf '%s' "$lines" | "$JQ_BIN" -rs --argjson total "$total" '
    def pad(n): tostring | (" " * ([n - length, 0] | max)) + .;
    def num(k): .[k] // 0;
    def med: sort | ((.[((length - 1) / 2 | floor)] + .[(length / 2 | floor)]) / 2 | floor);
    def four: ["input", "output", "cache_read", "cache_write"];
    . as $rows
    | "  counted for \($rows | length) of \($total) closed tasks",
      (if ($rows | length) == 0 then "  not measured yet" else
        "", "               median        total",
        (four[] as $k | [$rows[] | num($k)] as $v
          | "  \($k | sub("_"; " ") | . + " " * (11 - length)) \($v | med | pad(8)) \($v | add | pad(12))"),
        "", "  week of close        input       output   cache read  cache write",
        ($rows | group_by(.week)[] | . as $w
          | "  \($w[0].week)   " + ([four[] as $k | [$w[] | num($k)] | add | pad(12)] | join(" ")))
      end)' 2>/dev/null || printf '  not measured yet\n'
}

_metrics_usage() { # <since-iso> <team>
  local out=""
  printf '\nToken use, all work (Claude only)\n'
  if [ "$(type -t tokens_usage_lines)" = function ]; then
    if [ -n "$2" ]; then
      out="$(tokens_usage_lines "$1" "$2" 2>/dev/null </dev/null)" || out=""
    else
      out="$(tokens_usage_lines "$1" 2>/dev/null </dev/null)" || out=""
    fi
  fi
  printf '%s\n' "${out:-  not measured yet}"
}

# lead_rotated events per ISO week, then the refused ones: those are in each team's
# events.jsonl (lib/rotate.sh _rotate_lead_refused), not in the store.
_metrics_rotations() { # <params> <since-iso> <team>
  local out="" refused="" file t
  printf '\nLead rotations (Claude only)\n'
  out="$(_sq "SELECT strftime('%Y',date(at,'-3 days','weekday 4'))||'-W'||substr('0'||((strftime('%j',date(at,'-3 days','weekday 4'))-1)/7+1),-2) AS week, SUM(detail->>'result'='ok'), SUM(detail->>'result'='failed') FROM event WHERE kind='lead_rotated' AND at>=(SELECT j->>'since' FROM p) AND $(_metrics_team actor) GROUP BY week ORDER BY week;" "$1" 2>/dev/null)" || out=""
  for file in "$PROJECT_STATE"/events.jsonl "$PROJECT_STATE"/teams/*/events.jsonl; do
    [ -f "$file" ] || continue
    case "$file" in
      "$PROJECT_STATE"/teams/*) t="${file#"$PROJECT_STATE"/teams/}" t="${t%%/*}" ;;
      *) t="$WOLFMUX_DEFAULT_TEAM" ;;
    esac
    [ -z "$3" ] || [ "$t" = "$3" ] || continue
    # the part in brackets is a count or a state of that moment: left off, so reasons add up
    refused="$refused$("$JQ_BIN" -Rr --arg since "$2" 'fromjson? | objects
      | select(.type == "lead-rotate-refused" and (.ts // "") >= $since)
      | .detail // "" | sub(" \\(.*\\)$"; "") | gsub("[[:cntrl:]]"; " ")' "$file" 2>/dev/null)"$'\n'
  done
  refused="$(printf '%s' "$refused" | /usr/bin/sed '/^$/d' | LC_ALL=C sort | /usr/bin/uniq -c | LC_ALL=C sort -k1,1nr -k2)"
  if [ -z "$out" ] && [ -z "$refused" ]; then
    printf '  not measured yet\n'
    return 0
  fi
  if [ -n "$out" ]; then
    printf '  week       ok  failed\n'
    printf '%s\n' "$out" | /usr/bin/awk -F '|' '{ printf "  %s %4d %7d\n", $1, $2, $3 }'
  fi
  if [ -n "$refused" ]; then
    printf '  refused, by reason:\n'
    printf '%s\n' "$refused" | /usr/bin/awk '{ n = $1; sub(/^ *[0-9]+ /, ""); printf "  %5d  %s\n", n, $0 }'
  fi
}

# The size of the team memory's card; its text is never read.
_metrics_card() { # <team>
  local team="" card=""
  printf '\nTeam memory card (Claude only)\n'
  if [ "$(type -t memory_dir_for)" = function ]; then
    team="$(policy_get team-memory 2>/dev/null)" || team=""
  fi
  case "$team" in '' | off) team="" ;; esac
  [ -z "$1" ] || [ "$1" = "$team" ] || team=""
  [ -z "$team" ] || card="$(memory_dir_for "$team")/core/card.md"
  if [ -n "$card" ] && [ -f "$card" ]; then
    printf '  team %s: %s bytes\n' "$team" "$(memory_bytes "$card")"
  else
    printf '  not measured yet\n'
  fi
}

# cmd_metrics [--since <YYYY-MM-DD>] [--team <name>] — read-only; anyone may run it.
# teamctl's own parsing hands --team over in WOLFMUX_TEAM_ARG.
cmd_metrics() {
  local usage="usage: teamctl metrics [--since <YYYY-MM-DD>] [--team <name>]"
  local given="" team="${WOLFMUX_TEAM_ARG:-}" measured since params moved=""
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --since) [ "$#" -ge 2 ] || die_usage "$usage"; given="$2"; shift ;;
      --since=*) given="${1#--since=}"; [ -n "$given" ] || die_usage "$usage" ;;
      --team) [ "$#" -ge 2 ] || die_usage "$usage"; team="$2"; shift ;;
      --team=*) team="${1#--team=}" ;;
      *) die_usage "$usage" ;;
    esac
    shift
  done
  if [ -n "$team" ]; then valid_team_name "$team" || die_usage "$(team_name_error "$team")"; fi

  load_project
  [ "$(store_kind)" = native ] \
    || die "teamctl metrics needs the native store; this project uses Beads (teamctl store native --migrate)"
  store_backend_ready
  if [ -n "$given" ]; then
    case "$given" in
      [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]) ;;
      *) die_usage "$usage" ;;
    esac
    # sqlite rolls 02-30 over into March, so a real date is one that comes back unchanged
    [ "$("$SQLITE_BIN" :memory: "SELECT date('$given')='$given';")" = 1 ] || die_usage "$usage"
  fi
  if [ ! -s "$(store_db)" ]; then
    printf 'nothing is measured yet (this project has no tasks or messages)\n'
    return 0
  fi
  measured="$(_sq "SELECT measured_since FROM meta;" '{}' 2>/dev/null)" || measured=""
  if [ -z "$measured" ]; then
    printf 'not measured yet\n'
    return 0
  fi

  since="$measured"
  if [ -n "$given" ]; then
    if [[ "$given" < "${measured%%T*}" ]]; then
      moved="--since $given is before measuring started; showing from ${measured%%T*}"
    elif [[ "$given" > "${measured%%T*}" ]]; then
      since="${given}T00:00:00Z"
    fi
  fi
  params="$("$JQ_BIN" -cn --arg since "$since" --arg team "$team" --arg now "$(now_iso)" '{since:$since,team:$team,now:$now}')"

  if [ -n "$team" ]; then printf 'wolfmux metrics · team %s' "$team"; else printf 'wolfmux metrics · all teams'; fi
  printf ' · measured since %s · from %s (UTC)\n' "${measured%%T*}" "${since%%T*}"
  [ -z "$moved" ] || printf '%s\n' "$moved"

  _metrics_tasks "$params"
  _metrics_blocked "$params"
  _metrics_human "$params"
  _metrics_tokens "$params"
  _metrics_usage "$since" "$team"
  _metrics_rotations "$params" "$since" "$team"
  _metrics_card "$team"

  # Releases 2 and 4 print their own numbers once their policy is on; until then a placeholder.
  local line review=0 gate=0
  if declare -F review_on >/dev/null && review_on; then review=1; fi
  if declare -F stopgate_metrics_lines >/dev/null && [ "$(policy_get stop-gate 2>/dev/null)" != off ]; then gate=1; fi
  if [ "$review" = 1 ]; then review_metrics_lines "$since" "$team" || true; fi
  if [ "$gate" = 1 ]; then stopgate_metrics_lines "$since" || true; fi
  printf '\nLater releases\n'
  for line in "review to accepted" "verify failures" "stop gate blocks" "clock firings" "ask answered"; do
    case "$review:$gate:$line" in
      "1:"*":review to accepted" | "1:"*":verify failures" | *":1:stop gate blocks") continue ;;
    esac
    printf '  %s: not measured yet\n' "$line"
  done

  printf '\nNotes\n'
  printf '  A task closed twice counts as two closes; only its last close can show as failed.\n'
  printf '  Closed counts every close. A cancelled task not marked failed cannot be told apart.\n'
  printf '  Answered means the next status change, or a message to the assignee naming the task;\n'
  printf '  a reply without a task id is missed.\n'
}

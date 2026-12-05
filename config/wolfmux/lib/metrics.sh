#!/bin/bash
# metrics.sh — `teamctl metrics` (release 1, measure): what happened to tasks and messages.
# A report only. It reads the native store; it stops, refuses and reminds nobody.
# Needs common.sh and store.sh. lib/tokens.sh is optional: its two functions
# (tokens_task_json, tokens_usage_lines) are called only when they exist.
#
# Status history is ordered by event.rowid, never by `at`: stamps have one-second resolution.
# The SQL text is built from constants only; every value travels in the _sq params.

# _metrics_team <column> — SQL: is the identity in <column> part of p.j->>'team'? ('' = all)
_metrics_team() {
  printf "((SELECT j->>'team' FROM p)='' OR ((SELECT j->>'team' FROM p)='default' AND instr(%s,'.')=0) OR substr(%s,1,length((SELECT j->>'team' FROM p))+1)=(SELECT j->>'team' FROM p)||'.')" "$1" "$1"
}

# _metrics_closed — a CTE "c": each task closed in the period, once, at its last close
_metrics_closed() {
  printf ", c AS (SELECT e.ref AS ref, e.rowid AS rid, e.at AS at, strftime('%%Y-W%%W',e.at) AS week, t.failed AS failed FROM event e JOIN task t ON t.id=CAST(substr(e.ref,2) AS INTEGER) WHERE e.rowid IN (SELECT MAX(rowid) FROM event WHERE kind='status' AND detail->>'to'='closed' GROUP BY ref) AND e.at>=(SELECT j->>'since' FROM p) AND %s) " "$(_metrics_team t.assignee)"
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

# closed, accepted, reopened. `state` judges the LAST close: undone by a reopen within 7 days,
# else pending while it is younger than 7 days, else accepted.
_metrics_tasks() { # <params>
  local rows total failed accepted pending undone reopened week
  rows="$(_sq "$(_metrics_closed), s AS (SELECT c.week, c.failed,
  EXISTS(SELECT 1 FROM event x WHERE x.kind='status' AND x.ref=c.ref AND x.detail->>'from'='closed') AS reopened,
  CASE WHEN EXISTS(SELECT 1 FROM event x WHERE x.kind='status' AND x.ref=c.ref AND x.rowid>c.rid AND x.detail->>'from'='closed' AND unixepoch(x.at)-unixepoch(c.at)<=604800) THEN 'undone'
       WHEN unixepoch((SELECT j->>'now' FROM p))-unixepoch(c.at)<604800 THEN 'pending'
       ELSE 'accepted' END AS state FROM c)
SELECT week, COUNT(*), SUM(failed<>0), SUM(state='accepted'), SUM(state='pending'), SUM(state='undone'), SUM(reopened) FROM s GROUP BY week ORDER BY week;" "$1")"
  total=0 failed=0 accepted=0 pending=0 undone=0 reopened=0
  local w n f a q u r table=""
  while IFS='|' read -r w n f a q u r; do
    [ -n "$w" ] || continue
    total=$((total + n)) failed=$((failed + f)) accepted=$((accepted + a))
    pending=$((pending + q)) undone=$((undone + u)) reopened=$((reopened + r))
    week="$(printf '  %-10s %7s %7s %9s %8s %9s' "$w" "$n" "$f" "$a" "$q" "$u")"
    table="$table$week"$'\n'
  done <<<"$rows"

  printf '\nTasks\n'
  printf '  closed:       %s (failed %s)\n' "$total" "$failed"
  printf '  accepted:     %s   pending: %s   reopened within 7 days: %s\n' "$accepted" "$pending" "$undone"
  if [ "$total" -gt 0 ]; then
    printf '  reopen rate:  %s%% (%s of %s)\n' "$(((reopened * 100 + total / 2) / total))" "$reopened" "$total"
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
  out="$(_sq ", b AS (SELECT rowid AS rid, at, ref, detail->>'assignee' AS who FROM event WHERE kind='status' AND detail->>'to'='blocked' AND at>=(SELECT j->>'since' FROM p) AND $(_metrics_team "detail->>'assignee'")),
 a AS (SELECT b.at AS at, (SELECT x.at FROM event x WHERE x.rowid>b.rid AND ((x.kind='status' AND x.ref=b.ref) OR (x.kind='msg_create' AND EXISTS(SELECT 1 FROM msg m WHERE m.id=CAST(substr(x.ref,2) AS INTEGER) AND m.recipient=b.who AND m.task_id=CAST(substr(b.ref,2) AS INTEGER)))) ORDER BY x.rowid LIMIT 1) AS done FROM b),
 v AS (SELECT unixepoch(done)-unixepoch(at) AS secs FROM a WHERE done IS NOT NULL)
SELECT (SELECT COUNT(*) FROM v),
 (SELECT CAST(AVG(secs) AS INTEGER) FROM (SELECT secs FROM v ORDER BY secs LIMIT 2-(SELECT COUNT(*) FROM v)%2 OFFSET (SELECT (COUNT(*)-1)/2 FROM v))),
 (SELECT COUNT(*) FROM a WHERE done IS NULL);" "$1")"
  IFS='|' read -r n median waiting <<<"$out"
  if [ "${n:-0}" -gt 0 ]; then
    median="$(_metrics_duration "$median")"
  else
    median="n/a"
  fi
  printf '\n  median blocked to answered:  %s (%s answered, %s still waiting)\n' "$median" "${n:-0}" "${waiting:-0}"
}

_metrics_human() { # <params>
  local out closed msgs none named all
  out="$(_sq "$(_metrics_closed), h AS (SELECT detail AS ref FROM event WHERE kind='msg_human' AND detail IN (SELECT ref FROM c))
SELECT (SELECT COUNT(*) FROM c), (SELECT COUNT(*) FROM h), (SELECT COUNT(*) FROM c WHERE ref NOT IN (SELECT ref FROM h));" "$1")"
  IFS='|' read -r closed msgs none <<<"$out"
  out="$(_sq "SELECT COUNT(*), COALESCE(SUM(detail<>''),0) FROM event WHERE kind='msg_human' AND at>=(SELECT j->>'since' FROM p) AND $(_metrics_team actor);" "$1")"
  IFS='|' read -r all named <<<"$out"

  printf '\nMessages to the human\n'
  if [ "$closed" -gt 0 ]; then
    printf '  per closed task:        %s (%s messages, %s closed tasks)\n' \
      "$(/usr/bin/awk -v m="$msgs" -v c="$closed" 'BEGIN { printf "%.2f", m / c }')" "$msgs" "$closed"
    printf '  closed tasks with none: %s%% (%s of %s), of messages that name a task\n' "$(((none * 100 + closed / 2) / closed))" "$none" "$closed"
  else
    printf '  per closed task:        n/a\n'
    printf '  closed tasks with none: n/a\n'
  fi
  printf '  %s of %s messages to the human name a task; %s do not\n' "$named" "$all" "$((all - named))"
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
  refs="$(_sq "$(_metrics_closed) SELECT ref, week FROM c ORDER BY week, rid;" "$params")"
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
      end)'
}

_metrics_usage() { # <since-iso> <team>
  local out=""
  printf '\nToken use, all work\n'
  if [ "$(type -t tokens_usage_lines)" = function ]; then
    if [ -n "$2" ]; then
      out="$(tokens_usage_lines "$1" "$2" 2>/dev/null </dev/null)" || out=""
    else
      out="$(tokens_usage_lines "$1" 2>/dev/null </dev/null)" || out=""
    fi
  fi
  printf '%s\n' "${out:-  not measured yet}"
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
    printf 'nothing is measured yet\n'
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

  printf '\nLater releases\n'
  local line
  for line in "review to accepted" "verify failures" "stop gate blocks" "clock firings" "ask answered"; do
    printf '  %s: not measured yet\n' "$line"
  done

  printf '\nNotes\n'
  printf '  Closed counts every close. A cancelled task not marked failed cannot be told apart.\n'
  printf '  Answered means the next status change, or a message to the assignee naming the task;\n'
  printf '  a reply without a task id is missed.\n'
}

#!/bin/bash
# review-metrics.sh — the review numbers of `teamctl metrics` (release 2).
# Needs common.sh, store.sh and metrics.sh (_metrics_team, _metrics_duration). review_on comes
# from lib/review.sh: without it, or with review-gate off, nothing is printed and nothing is read.
#
# Reads only, ordered by event.rowid and never by `at` (stamps have one-second resolution).
# A failed query is silent: its line says "not measured yet".
# A "report" is one entry of a task into status review.

# _review_metrics_reports — CTE "s": every report in the period, of the asked team.
_review_metrics_reports() {
  printf ", s AS (SELECT rowid AS rid, ref FROM event WHERE kind='status' AND detail->>'to'='review' AND at>=(SELECT j->>'since' FROM p) AND %s)" \
    "$(_metrics_team "detail->>'assignee'")"
}

# _review_metrics_accepts — CTE "a": every accept in the period. "r" is the report it accepted
# (the last one before it); the team is that report's assignee.
_review_metrics_accepts() {
  printf ", a0 AS (SELECT e.at AS at, e.detail->>'override' AS override, (SELECT x.rowid FROM event x WHERE x.kind='status' AND x.ref=e.ref AND x.detail->>'to'='review' AND x.rowid<e.rowid ORDER BY x.rowid DESC LIMIT 1) AS r FROM event e WHERE e.kind='task_accept' AND e.at>=(SELECT j->>'since' FROM p)),
 a AS (SELECT a0.at AS at, a0.override AS override, v.at AS reported FROM a0 LEFT JOIN event v ON v.rowid=a0.r WHERE %s)" \
    "$(_metrics_team "COALESCE(v.detail->>'assignee','')")"
}

_review_metrics_accepted() { # <params>
  local rows week n total=0 table=""
  # ISO weeks, named by their Thursday (as in lib/metrics.sh).
  if ! rows="$(_sq "$(_review_metrics_accepts), w AS (SELECT date(at,'-3 days','weekday 4') AS thu FROM a)
SELECT strftime('%Y',thu)||'-W'||substr('0'||((strftime('%j',thu)-1)/7+1),-2) AS week, COUNT(*) FROM w GROUP BY week ORDER BY week;" "$1" 2>/dev/null)"; then
    rows=""
  fi
  while IFS='|' read -r week n; do
    [ -n "$week" ] || continue
    total=$((total + n))
    table="$table$(printf '    %-10s %5s' "$week" "$n")"$'\n'
  done <<<"$rows"
  if [ "$total" -eq 0 ]; then
    printf '  accepted:                  not measured yet\n'
    return 0
  fi
  printf '  accepted:                  %s\n%s' "$total" "$table"
}

_review_metrics_median() { # <params>
  local out n="" median=""
  out="$(_sq "$(_review_metrics_accepts), v AS (SELECT unixepoch(at)-unixepoch(reported) AS secs FROM a WHERE reported IS NOT NULL)
SELECT (SELECT COUNT(*) FROM v),
 (SELECT CAST(AVG(secs) AS INTEGER) FROM (SELECT secs FROM v ORDER BY secs LIMIT 2-(SELECT COUNT(*) FROM v)%2 OFFSET (SELECT (COUNT(*)-1)/2 FROM v)));" "$1" 2>/dev/null)" || out=""
  IFS='|' read -r n median <<<"$out"
  if [ "${n:-0}" -eq 0 ]; then
    printf '  median review to accepted: not measured yet\n'
    return 0
  fi
  printf '  median review to accepted: %s (%s accepted)\n' "$(_metrics_duration "$median")" "$n"
}

# _review_metrics_share <label> <part> <whole> <text after the numbers>
_review_metrics_share() {
  if [ "${3:-0}" -eq 0 ]; then
    printf '  %-26s not measured yet\n' "$1:"
    return 0
  fi
  printf '  %-26s %s%% (%s of %s %s)\n' "$1:" "$((($2 * 100 + $3 / 2) / $3))" "$2" "$3" "$4"
}

# Of the tasks reported in the period, those sent back at least once afterwards.
_review_metrics_reopens() { # <params>
  local out n="" back=""
  out="$(_sq "$(_review_metrics_reports), t AS (SELECT ref, MIN(rid) AS rid FROM s GROUP BY ref)
SELECT COUNT(*), COALESCE(SUM(EXISTS(SELECT 1 FROM event x WHERE x.kind='task_reopen' AND x.ref=t.ref AND x.rowid>t.rid)),0) FROM t;" "$1" 2>/dev/null)" || out=""
  IFS='|' read -r n back <<<"$out"
  _review_metrics_share "reopen rate" "${back:-0}" "${n:-0}" "tasks reviewed"
}

# The first verify of a report is the first one after it and before the task's next report.
_review_metrics_verify() { # <params>
  local out all="" verified="" bad=""
  out="$(_sq "$(_review_metrics_reports), f AS (SELECT (SELECT c.detail->>'passed' FROM event c WHERE c.kind='check_run' AND c.ref=s.ref AND c.detail->>'kind'='verify' AND c.rowid>s.rid AND c.rowid<COALESCE((SELECT MIN(x.rowid) FROM event x WHERE x.kind='status' AND x.ref=s.ref AND x.detail->>'to'='review' AND x.rowid>s.rid),9223372036854775807) ORDER BY c.rowid LIMIT 1) AS passed FROM s)
SELECT COUNT(*), COUNT(passed), COALESCE(SUM(passed=0),0) FROM f;" "$1" 2>/dev/null)" || out=""
  IFS='|' read -r all verified bad <<<"$out"
  _review_metrics_share "first verify failed" "${bad:-0}" "${verified:-0}" \
    "verified reports; $((${all:-0} - ${verified:-0})) not verified"
}

_review_metrics_overrides() { # <params>
  local out all="" over=""
  out="$(_sq "$(_review_metrics_accepts)
SELECT COUNT(*), COALESCE(SUM(COALESCE(override,'')<>''),0) FROM a;" "$1" 2>/dev/null)" || out=""
  IFS='|' read -r all over <<<"$out"
  if [ "${all:-0}" -eq 0 ]; then
    printf '  accept overrides:          not measured yet\n'
    return 0
  fi
  printf '  accept overrides:          %s of %s accepts\n' "$over" "$all"
}

# review_metrics_lines <since> [<team>] — the "Review" section. <since> is an ISO UTC stamp.
review_metrics_lines() {
  if ! declare -F review_on >/dev/null || ! review_on; then return 0; fi
  local params
  params="$("$JQ_BIN" -cn --arg since "${1:-}" --arg team "${2:-}" '{since:$since,team:$team}')" || return 0
  printf '\nReview\n'
  _review_metrics_accepted "$params"
  _review_metrics_median "$params"
  _review_metrics_reopens "$params"
  _review_metrics_verify "$params"
  _review_metrics_overrides "$params"
}

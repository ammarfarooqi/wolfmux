#!/bin/bash
# tests/metrics.sh — tests for lib/metrics.sh (teamctl metrics). Native store, fixtures with
# fixed dates written straight through sqlite3. Standalone.
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/wolfmux-metrics-test.XXXXXX")"
export WOLFMUX_HOME="$REPO/config/wolfmux"
export WOLFMUX_DATA="$WORK/data"
export WOLFMUX_PROVIDERS=""
unset WOLFMUX_ROOT TEAM_ROLE BEADS_ACTOR WOLFMUX_TEAM WOLFMUX_TEAM_ARG WOLFMUX_STORE WOLFMUX_SQLITE_BIN WOLFMUX_HUMAN TMUX TMUX_PANE WOLFMUX_NOTIFY

for module in provider-env common registry tmuxctl worktree beads policy approvals agents store metrics; do
  # shellcheck source=/dev/null
  . "$WOLFMUX_HOME/lib/$module.sh"
done

passed=0
failed=0
check() { # <description> <command string>
  if eval "$2" >/dev/null 2>&1; then
    passed=$((passed + 1))
    printf '  pass  %s\n' "$1"
  else
    failed=$((failed + 1))
    printf '  FAIL  %s\n' "$1"
  fi
}
trap '/bin/rm -rf "$WORK"' EXIT

new_repo() { # <name>
  local dir="$WORK/$1"
  /bin/mkdir -p "$dir"
  (cd "$dir" && "$GIT_BIN" init -q -b main && echo hello >README.md && "$GIT_BIN" add -A \
    && "$GIT_BIN" -c user.name=test -c user.email=test@example.invalid commit -qm initial) >/dev/null
  cd "$dir" || exit 1
  PROJECT_STATE="" ROOT=""
  load_project
}
new_native_repo() {
  new_repo "$1"
  store_set_kind native
  store_native_ensure
}
db() { "$SQLITE_BIN" "$(store_db)" "$@"; }
# strict mode inside, as bin/teamctl runs it
dump() { db .dump | /usr/bin/grep -v "'task_tokens'"; }
run() { OUT="$( (set -euo pipefail; cmd_metrics "$@") 2>&1)"; RC=$?; }
has() { printf '%s\n' "$OUT" | /usr/bin/grep -qF -- "$1"; }
row() { printf '%s\n' "$OUT" | /usr/bin/grep -qE -- "$1"; }

task() { # <n> <assignee> [failed]
  db "INSERT INTO task(id,title,status,assignee,created_at,updated_at,failed) VALUES($1,'x','open','$2','2026-03-01T00:00:00Z','2026-03-01T00:00:00Z',${3:-0});"
}
st() { # <task n> <from> <to> <at> <assignee>
  db "INSERT INTO event(at,kind,ref,detail) VALUES('$4','status','t$1',json_object('from','$2','to','$3','assignee','$5'));"
}
msg() { # <id> <recipient> <task n or NULL> <at>
  db "INSERT INTO msg(id,recipient,task_id,created_at,updated_at) VALUES($1,'$2',$3,'$4','$4');
      INSERT INTO event(at,kind,ref,detail) VALUES('$4','msg_create','m$1','');"
}
human() { # <sender> <task id or empty> <at>
  db "INSERT INTO event(at,actor,kind,ref,detail) VALUES('$3','$1','msg_human','m99','$2');"
}

echo "metrics: empty and refused cases"
new_repo nodb
store_set_kind native
run
check "no database: says nothing is measured, exit 0" '[ "$RC" -eq 0 ] && has "nothing is measured yet"'
check "no database: none is created" '[ ! -e "$(store_db)" ]'

new_native_repo empty
run
check "empty store: exit 0" '[ "$RC" -eq 0 ]'
check "empty store: closed 0" 'row "^  closed: +0 "'
check "empty store: reopen rate n/a" 'row "^  reopen rate: +n/a"'
check "empty store: median n/a" 'row "^  median blocked to answered: +n/a"'
check "empty store: messages per closed task n/a" 'row "^  per closed task: +n/a"'
check "empty store: tokens not measured" 'row "^  not measured yet"'

new_repo beads
store_set_kind beads
run
check "beads: one plain line, exit 1" '[ "$RC" -eq 1 ] && has "teamctl metrics needs the native store" && [ "$(printf "%s\n" "$OUT" | /usr/bin/wc -l)" -eq 1 ]'

new_native_repo args
run --nope
check "unknown option: usage error" '[ "$RC" -eq 64 ]'
run --since
check "--since without a date: usage error" '[ "$RC" -eq 64 ]'
run --since yesterday
check "--since not a date: usage error" '[ "$RC" -eq 64 ]'
run --since 2026-02-30
check "--since impossible date: usage error" '[ "$RC" -eq 64 ]'
run --team 'Bad Team'
check "--team bad name: usage error" '[ "$RC" -eq 64 ]'

echo "metrics: numbers"
new_native_repo fix
task 1 backend; task 2 backend; task 3 qa; task 4 qa 1; task 5 review.backend; task 6 backend
db "DELETE FROM event; UPDATE meta SET measured_since='2026-01-01T00:00:00Z';"
# t1: blocked, answered by the next status change after 600 s; closed and left alone
st 1 open blocked 2026-03-02T10:00:00Z backend
st 1 blocked in_progress 2026-03-02T10:10:00Z backend
st 1 in_progress closed 2026-03-02T12:00:00Z backend
# t2: reopened on day 6
st 2 open closed 2026-03-03T10:00:00Z backend
st 2 closed open 2026-03-09T10:00:00Z backend
# t3: reopened on day 8
st 3 open closed 2026-03-03T10:00:00Z qa
st 3 closed open 2026-03-11T10:00:00Z qa
# t4: blocked, answered by a message after 1800 s; closed as failed
st 4 open blocked 2026-03-10T09:00:00Z qa
msg 1 qa NULL 2026-03-10T09:01:00Z
msg 2 lead 4 2026-03-10T09:02:00Z
msg 3 qa 4 2026-03-10T09:30:00Z
st 4 blocked in_progress 2026-03-10T11:00:00Z qa
st 4 in_progress closed 2026-03-10T12:00:00Z qa
# t5 (team review): blocked, answered after 3600 s; closed
st 5 open blocked 2026-03-10T08:00:00Z review.backend
st 5 blocked in_progress 2026-03-10T09:00:00Z review.backend
st 5 in_progress closed 2026-03-10T13:00:00Z review.backend
# t6: still blocked
st 6 open blocked 2026-03-10T08:00:00Z backend
human backend t1 2026-03-02T11:00:00Z
human backend t1 2026-03-02T11:30:00Z
human qa t4 2026-03-10T11:00:00Z
human review.lead "" 2026-03-10T11:00:00Z
human backend t6 2026-03-10T11:00:00Z

before="$(dump)"
run
check "fixture is a version 3 store" '[ "$(db "SELECT schema_version FROM meta;")" = 3 ]'
check "exit 0" '[ "$RC" -eq 0 ]'
check "database unchanged except task_tokens events" '[ "$(dump)" = "$before" ]'
check "header prints measured since" 'has "measured since 2026-01-01"'
check "closed total, failed apart" 'row "^  closed: +5 \(failed 1\)"'
check "first week" 'row "^  2026-W10 +3 +0 +2 +0 +1$"'
check "second week" 'row "^  2026-W11 +2 +1 +2 +0 +0$"'
check "accepted: day 6 reopen is not, day 8 reopen is" 'row "^  accepted: +4 +pending: 0 +reopened within 7 days: 1"'
check "reopen rate" 'row "^  reopen rate: +20% \(1 of 5\)"'
check "median, odd number of values; waiting apart" 'row "^  median blocked to answered: +30m 0s \(3 answered, 1 still waiting\)"'
check "messages per closed task" 'row "^  per closed task: +0\.60 \(3 messages, 5 closed tasks\)"'
check "closed tasks with none" 'row "^  closed tasks with none: +60% \(3 of 5\), of messages that name a task"'
check "messages naming a task" 'has "4 of 5 messages to the human name a task; 1 do not"'
check "later releases" 'row "^  verify failures: +not measured yet" && row "^  stop gate blocks: +not measured yet" && row "^  clock firings: +not measured yet" && row "^  review to accepted: +not measured yet" && row "^  ask answered: +not measured yet"'
check "footnotes" 'has "cancelled" && has "without a task id is missed"'
check "no token functions: not measured yet, and no rotations or card" '[ "$(printf "%s\n" "$OUT" | /usr/bin/grep -c "^  not measured yet")" -eq 4 ]'

run --team default
check "--team default: closed" 'row "^  closed: +4 \(failed 1\)"'
check "--team default: even median" 'row "^  median blocked to answered: +20m 0s \(2 answered, 1 still waiting\)"'
check "--team default: messages" 'row "^  per closed task: +0\.75 " && has "4 of 4 messages to the human name a task; 0 do not"'
WOLFMUX_TEAM_ARG=review run
check "global --team (WOLFMUX_TEAM_ARG): closed" 'row "^  closed: +1 \(failed 0\)"'
check "global --team: messages" 'has "0 of 1 messages to the human name a task; 1 do not"'
check "header names the team" 'has "team review"'

run --since 2026-03-09
check "--since narrows" 'row "^  closed: +2 " && ! has "2026-W10"'
run --since=2025-01-01
check "--since before measuring started is moved up and said" '[ "$RC" -eq 0 ] && has "2025-01-01 is before" && row "^  closed: +5 "'

echo "metrics: tokens"
tokens_task_json() {
  db "INSERT INTO event(at,kind,ref) VALUES('2026-03-20T00:00:00Z','task_tokens','$1');"
  case "$1" in
    t1) echo '{"input":100,"output":10,"cache_read":1000,"cache_write":5,"from":"a","to":"b"}' ;;
    t2) echo '{"unmeasured":"overlap","from":"a","to":"b"}' ;;
    t3) echo '{"input":300,"output":30,"cache_read":3000,"cache_write":15,"from":"a","to":"b"}' ;;
    t5) echo '{"input":500,"output":50,"cache_read":5000,"cache_write":25,"from":"a","to":"b"}' ;;
    *) return 1 ;;
  esac
}
tokens_usage_lines() { printf '  usage since=%s team=%s\n' "$1" "${2:-all}"; }
before="$(dump)"
run
check "tokens counted for N of M" 'has "counted for 3 of 5 closed tasks"'
check "tokens median and total" 'row "^  input +300 +900$" && row "^  output +30 +90$" && row "^  cache read +3000 +9000$" && row "^  cache write +15 +45$"'
check "tokens per week of close" 'row "^  2026-W10 +400 +40 +4000 +20$" && row "^  2026-W11 +500 +50 +5000 +25$"'
check "no write besides the cache" '[ "$(dump)" = "$before" ]'
check "tokens are called an estimate" 'has "estimate"'
check "usage lines, all teams" 'has "usage since=2026-01-01T00:00:00Z team=all"'
run --team default --since 2026-03-02
check "usage lines get since and team" 'has "usage since=2026-03-02T00:00:00Z team=default"'
check "tokens, even median" 'has "counted for 2 of 4 closed tasks" && row "^  input +200 +400$"'
tokens_task_json() { return 1; }
run
check "nothing counted: not measured yet" 'has "counted for 0 of 5 closed tasks" && row "^  not measured yet"'
tokens_prepare() { PREPARED=1; }
tokens_task_json() { [ -n "${PREPARED:-}" ] && echo '{"input":1,"output":1,"cache_read":1,"cache_write":1}'; }
run
check "tokens_prepare is called once, in the shell of the token calls" 'has "counted for 5 of 5 closed tasks"'
unset -f tokens_prepare
tokens_task_json() { :; }
tokens_usage_lines() { :; }
run
check "token functions print nothing: not measured yet, and no rotations or card" '[ "$RC" -eq 0 ] && [ "$(printf "%s\n" "$OUT" | /usr/bin/grep -c "^  not measured yet")" -eq 4 ]'
tokens_task_json() { echo junk; return 1; }
tokens_usage_lines() { echo "half a line"; return 1; }
run
check "token functions fail: not measured yet, and no rotations or card" '[ "$RC" -eq 0 ] && ! has "half a line" && [ "$(printf "%s\n" "$OUT" | /usr/bin/grep -c "^  not measured yet")" -eq 4 ]'
unset -f tokens_task_json tokens_usage_lines

echo "metrics: sqlite fails"
real_sqlite="$SQLITE_BIN"
cat >"$WORK/sqlite-fail" <<SH
#!/bin/bash
sql="\$(/bin/cat)"
case "\$sql" in *"\$(/bin/cat "$WORK/fail-on")"*) echo "Error: boom" >&2; exit 1 ;; esac
printf '%s\n' "\$sql" | "$real_sqlite" "\$@"
SH
/bin/chmod +x "$WORK/sqlite-fail"
broken() { # <text of the query that fails>
  printf '%s' "$1" >"$WORK/fail-on"
  SQLITE_BIN="$WORK/sqlite-fail"
  run </dev/null
  SQLITE_BIN="$real_sqlite"
}
quiet() { [ "$RC" -eq 0 ] && has "Notes" && ! has "Error" && ! has "integer expression" && ! has "unbound"; }
tokens_task_json() { echo '{"input":1,"output":1,"cache_read":1,"cache_write":1}'; }
broken "AS undone"
check "closes query fails: that line only" 'quiet && row "^  closed: +not measured yet" && row "^  per closed task: +0\.60"'
broken "'blocked'"
check "blocked query fails" 'quiet && row "median blocked to answered: +not measured yet" && row "^  closed: +5 "'
broken "msg_human"
check "human queries fail" 'quiet && row "^  per closed task: +not measured yet" && row "messages naming a task: +not measured yet"'
broken "ORDER BY week, rid"
check "token list query fails" 'quiet && row "^  not measured yet" && ! has "counted for"'
broken "FROM event"
check "every event query fails: exit 0, report still printed" 'quiet && row "^  closed: +not measured yet"'
broken "measured_since FROM meta"
check "first query fails: exit 0" '[ "$RC" -eq 0 ] && has "not measured yet" && ! has "Error"'
unset -f tokens_task_json

echo "metrics: pending, and order by rowid"
new_native_repo pend
task 1 a; task 2 a
db "DELETE FROM event; UPDATE meta SET measured_since='2020-01-01T00:00:00Z';"
now="$(now_iso)"
st 1 open closed "$now" a
# t2: close, reopen and close within one second: only rowid tells their order
st 2 open closed "$now" a
st 2 closed open "$now" a
st 2 open closed "$now" a
run
check "young closes are pending" 'row "^  accepted: +0 +pending: 2 +reopened within 7 days: 1"'
check "a reopen before the last close does not undo it" 'row "^  reopen rate: +33% \(1 of 3\)"'

echo "metrics: closed twice, teams, year boundary"
new_native_repo twice
task 1 zzz 1
db "DELETE FROM event; UPDATE meta SET measured_since='2020-01-01T00:00:00Z';"
st 1 open closed 2026-03-02T10:00:00Z qa
st 1 closed open 2026-03-03T10:00:00Z qa
st 1 open closed 2026-03-20T10:00:00Z review.qa
run
check "closed twice: two closes, one undone, last accepted" 'row "^  closed: +2 \(failed 1\)" && row "^  accepted: +1 +pending: 0 +reopened within 7 days: 1" && row "^  reopen rate: +50% \(1 of 2\)"'
check "closed twice: each close keeps its week; failed is the last one" 'row "^  2026-W10 +1 +0 +0 +0 +1$" && row "^  2026-W12 +1 +1 +1 +0 +0$"'
check "closed twice: one closed task" 'row "closed tasks with none: +100% \(1 of 1\)"'
run --team review
check "team of a close is the closing event assignee" 'row "^  closed: +1 " && has "2026-W12"'
run --team default
check "default team: only the close without a dot" 'row "^  closed: +1 " && has "2026-W10"'
run --team rev
check "a team name does not match as a prefix" 'row "^  closed: +0 "'
run --team review.qa
check "team name with a dot: usage error" '[ "$RC" -eq 64 ]'

new_native_repo year
task 1 a; task 2 a; task 3 a
db "DELETE FROM event; UPDATE meta SET measured_since='2020-01-01T00:00:00Z';"
st 1 open closed 2026-12-28T10:00:00Z a
st 2 open closed 2027-01-03T23:00:00Z a
st 3 open closed 2027-01-04T00:00:00Z a
run
check "year boundary: Dec 28 to Jan 3 is one ISO week" 'row "^  2026-W53 +2 " && row "^  2027-W01 +1 "'

echo "metrics: a store the real code wrote"
new_native_repo real
id="$(store_task_create lead backend 2 title body)"
store_task_claim "$id" backend >/dev/null
store_task_status "$id" blocked
store_msg_create lead backend s b "$id" >/dev/null
store_msg_create backend human s b "$id" >/dev/null
store_task_close "$id" done "" lead force
run
check "real events are read" 'row "^  closed: +1 " && row "\(1 answered, 0 still waiting\)" && has "1 of 1 messages to the human name a task"'

# --- release 1b task F -------------------------------------------------------------------------
for module in memory tokens recall; do
  # shellcheck source=/dev/null
  . "$WOLFMUX_HOME/lib/$module.sh"
done
# schema 3 not merged yet: the contract's store_event_add, as a stub
if ! declare -F store_event_add >/dev/null 2>&1; then
  store_event_add() {
    "$SQLITE_BIN" "$(store_db)" "INSERT INTO event(at,actor,kind,ref,detail) VALUES(strftime('%Y-%m-%dT%H:%M:%SZ','now'),'$2','$1','$3','$4');"
  }
fi
rotate_at_stop() { ROTATE_CALLED=1; }

echo "metrics: turn usage rows"
new_native_repo turn
export BEADS_ACTOR=backend
HOOK_ROLE=backend HOOK_RUN="$PROJECT_STATE/run/backend" HOOK_TRANSCRIPT="$WORK/t/one.jsonl"
/bin/mkdir -p "$HOOK_RUN/memory" "$PROJECT_STATE/agents" "$WORK/t/one/subagents"
now="$(/bin/date -u +%Y-%m-%dT%H:%M:%S.000Z)"
row_line() { # <id> <model> <in> <out> <cache read> <cache write> [time]
  printf '{"type":"assistant","timestamp":"%s","message":{"id":"%s","model":"%s","usage":{"input_tokens":%s,"output_tokens":%s,"cache_read_input_tokens":%s,"cache_creation_input_tokens":%s}}}\n' "${7:-$now}" "$@"
}
usage() { db "SELECT group_concat(x, ';') FROM (SELECT json_extract(detail,'\$.role')||' '||json_extract(detail,'\$.model')||' '||json_extract(detail,'\$.calls')||' '||json_extract(detail,'\$.input')||' '||json_extract(detail,'\$.output')||' '||json_extract(detail,'\$.cache_read')||' '||json_extract(detail,'\$.cache_write') AS x FROM event WHERE kind='turn_usage' AND rowid>$1 ORDER BY rowid);"; }
last() { db "SELECT COALESCE(MAX(rowid),0) FROM event;"; }
{ row_line m0 opus 9 9 9 9 2020-01-01T00:00:00.000Z; row_line m1 opus 1 1 1 1; row_line m1 opus 10 20 30 40; row_line m2 opus 1 2 3 4; } >"$HOOK_TRANSCRIPT"
row_line s1 haiku 5 5 0 0 >"$WORK/t/one/subagents/agent-a.jsonl"
r="$(last)"; ROTATE_CALLED=""; OUT="$( (set -euo pipefail; recall_hook Stop) 2>&1)"; RC=$?
check "Stop records, says nothing, exit 0" '[ "$RC" -eq 0 ] && [ -z "$OUT" ]'
check "first turn: each id once, by model, subagent counted, old history left out" '[ "$(usage $r)" = "worker haiku 1 5 5 0 0;worker opus 2 11 22 33 44" ]'
check "actor is the identity" '[ "$(db "SELECT DISTINCT actor FROM event WHERE kind=\"turn_usage\";")" = backend ]'
r="$(last)"; tokens_turn_record
check "nothing new: no row" '[ -z "$(usage $r)" ]'
{ row_line m2 opus 1 2 3 4; row_line m3 opus 2 2 2 2; printf '{"type":"assistant","timest'; } >>"$HOOK_TRANSCRIPT"
r="$(last)"; tokens_turn_record
check "second turn: only new ids, half line left" '[ "$(usage $r)" = "worker opus 1 2 2 2 2" ]'
printf '\n' >>"$HOOK_TRANSCRIPT"; row_line m4 opus 3 3 3 3 >>"$HOOK_TRANSCRIPT"
r="$(last)"; tokens_turn_record
check "after a half line the next rows are read" '[ "$(usage $r)" = "worker opus 1 3 3 3 3" ]'
HOOK_TRANSCRIPT="$WORK/t/two.jsonl"
{ row_line old opus 7 7 7 7 2020-01-01T00:00:00.000Z; row_line n1 sonnet 4 4 4 4; } >"$HOOK_TRANSCRIPT"
r="$(last)"; tokens_turn_record
check "mark past a new conversation: its new rows only" '[ "$(usage $r)" = "worker sonnet 1 4 4 4 4" ]'
printf '{"family":"codex"}\n' >"$PROJECT_STATE/agents/backend.json"
row_line c1 gpt 4 4 4 4 >>"$HOOK_TRANSCRIPT"
r="$(last)"; tokens_turn_record
check "Codex records nothing" '[ -z "$(usage $r)" ]'
/bin/rm -f "$PROJECT_STATE/agents/backend.json"
HOOK_ROLE=lead; tokens_turn_record
check "the lead's rows say lead" '[ "$(db "SELECT json_extract(detail,\"\$.role\") FROM event WHERE kind=\"turn_usage\" ORDER BY rowid DESC LIMIT 1;")" = lead ]'

# a 20 MB transcript: the first look and a later one
HOOK_ROLE=backend HOOK_TRANSCRIPT="$WORK/t/big.jsonl"
pad="$(printf '%02000d' 0)"
for i in 1 2 3 4 5 6 7 8 9 10; do printf '{"type":"user","pad":"%s"}\n' "$pad"; done >"$WORK/t/chunk"
row_line big opus 1 1 1 1 >>"$WORK/t/chunk"
for i in 1 2 3 4 5 6 7 8 9 10; do /bin/cat "$WORK/t/chunk"; done >"$WORK/t/ten"
for i in 1 2 3 4 5 6 7 8 9 10; do /bin/cat "$WORK/t/ten"; done >"$WORK/t/hundred"
for i in 1 2 3 4 5 6 7 8 9 10; do /bin/cat "$WORK/t/hundred"; done >"$HOOK_TRANSCRIPT"
t0=$SECONDS; tokens_turn_record; took=$((SECONDS - t0))
printf '  (20 MB transcript, %s bytes: first look about %ss)\n' "$(/usr/bin/wc -c <"$HOOK_TRANSCRIPT" | /usr/bin/tr -d ' ')" "$took"
check "20 MB transcript: first look stays short" '[ "$took" -le 2 ]'

echo "metrics: rotations and card size"
new_native_repo rot
db "UPDATE meta SET measured_since='2026-01-01T00:00:00Z';"
run
check "no rotations: not measured yet" 'has "Lead rotations (Claude only)" && printf "%s\n" "$OUT" | /usr/bin/grep -A1 "^Lead rotations" | /usr/bin/grep -q "not measured yet"'
check "no team memory: card not measured yet" 'printf "%s\n" "$OUT" | /usr/bin/grep -A1 "^Team memory card (Claude only)" | /usr/bin/grep -q "not measured yet"'
check "token use says Claude only" 'has "Token use, all work (Claude only)"'
rot() { # <at> <actor> <result>
  db "INSERT INTO event(at,actor,kind,ref,detail) VALUES('$1','$2','lead_rotated','lead','{\"result\":\"$3\"}');"
}
rot 2026-03-02T10:00:00Z lead ok; rot 2026-03-03T10:00:00Z lead ok; rot 2026-03-04T10:00:00Z lead failed; rot 2026-03-10T10:00:00Z review.lead ok
rot 2025-03-10T10:00:00Z lead ok
ref() { printf '{"ts":"%s","role":"lead","type":"lead-rotate-refused","detail":"%s"}\n' "$1" "$2"; }
/bin/mkdir -p "$PROJECT_STATE/teams/review"
{ ref 2026-03-02T10:00:00Z "a permission request is pending (2; teamctl approvals)"
  ref 2026-03-02T11:00:00Z "a permission request is pending (1; teamctl approvals)"
  ref 2025-03-02T11:00:00Z "too old"; echo 'garbage'; } >"$PROJECT_STATE/events.jsonl"
ref 2026-03-02T10:00:00Z "a human is at the pane" >"$PROJECT_STATE/teams/review/events.jsonl"
run
check "rotations per week, ok and failed apart" 'row "^  2026-W10 +2 +1$" && row "^  2026-W11 +1 +0$"'
check "refused, by reason, counts joined" 'row "^ +2  a permission request is pending$" && row "^ +1  a human is at the pane$" && ! has "too old"'
run --team review
check "one team: its rotations and refusals only" '! has "2026-W10" && row "^  2026-W11 +1 +0$" && has "a human is at the pane" && ! has "permission request"'
card="$(memory_dir_for default)/core"
/bin/mkdir -p "$card"; printf 'SECRETCARD\n' >"$card/card.md"
project_policy_put policy_team_memory default
run
check "card size in bytes, never the text" 'row "^  team default: 11 bytes$" && ! has SECRETCARD'
run --team review
check "card of another team is not shown" '! row "team default: 11"'

printf '\n%s passed, %s failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]

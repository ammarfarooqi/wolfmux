#!/bin/bash
# tests/cto-ledger.sh — tests for lib/cto-ledger.sh (teamctl cto ledger and digest). Native
# stores with rows written through sqlite3; the registry (lib/cto-registry.sh) is stubbed.
# Standalone.
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/wm-ctol.XXXXXX")"
WORK="$(cd "$WORK" && pwd -P)"
export WOLFMUX_HOME="$REPO/config/wolfmux"
export WOLFMUX_DATA="$WORK/data"
export WOLFMUX_PROVIDERS=""
unset WOLFMUX_ROOT TEAM_ROLE BEADS_ACTOR WOLFMUX_TEAM WOLFMUX_TEAM_ARG WOLFMUX_STORE WOLFMUX_SQLITE_BIN WOLFMUX_HUMAN WOLFMUX_IDENTITY TMUX TMUX_PANE WOLFMUX_NOTIFY BEADS_DIR

modules="$(/usr/bin/sed -n 's/^for module in \(.*\); do$/\1/p' "$REPO/bin/teamctl" | /usr/bin/head -1)"
[ -n "$modules" ] || { echo "no module list in bin/teamctl"; exit 1; }
for module in $modules; do
  case "$module" in cto*) continue ;; esac
  # shellcheck source=/dev/null
  . "$WOLFMUX_HOME/lib/$module.sh"
done
# shellcheck source=/dev/null
. "$WOLFMUX_HOME/lib/cto-ledger.sh"

passed=0
failed=0
check() { # <description> <command string>
  if eval "$2" >/dev/null 2>&1; then
    passed=$((passed + 1))
    printf '  pass  %s\n' "$1"
  else
    failed=$((failed + 1))
    printf '  FAIL  %s\n' "$1"
    printf '%s\n' "${OUT:-}" | /usr/bin/sed 's/^/        | /'
  fi
}
trap '/bin/rm -rf "$WORK"' EXIT

# --- stubs: the registry (task A) and the pane proof ---------------------------------------
HAVE_CTO=0
cto_exists() { [ "$HAVE_CTO" = 1 ]; }
cto_dir() { printf '%s/cto\n' "$WOLFMUX_DATA"; }
cto_home() { printf '%s/cto/home\n' "$WOLFMUX_DATA"; }
cto_projects_tsv() { [ ! -f "$WORK/projects.tsv" ] || /bin/cat "$WORK/projects.tsv"; }
AS_ROLE="" AS_TEAM=""
caller_resolve() { CALLER_RESOLVED=1 CALLER_ROLE="$AS_ROLE" CALLER_TEAM="${AS_TEAM:-default}" CALLER_NOT_HERE=""; }
NOW="2026-12-05T16:00:00Z"
now_iso() { printf '%s\n' "$NOW"; }

run() { OUT="$( (set -euo pipefail; "$@") 2>&1)"; RC=$?; }
has() { printf '%s\n' "$OUT" | /usr/bin/grep -qF -- "$1"; }
line() { printf '%s\n' "$OUT" | /usr/bin/grep -qE -- "$1"; }

echo "cto-ledger: no CTO"
for f in cto_ledger_text cto_digest_text cto_digest_send; do
  run "$f"
  check "$f: returns 1 and prints nothing" '[ "$RC" -eq 1 ] && [ -z "$OUT" ]'
done
check "no CTO: nothing created under WOLFMUX_DATA" '[ ! -e "$WOLFMUX_DATA" ]'

# --- fixtures -----------------------------------------------------------------------------
new_repo() { # <dir>
  /bin/mkdir -p "$1"
  (cd "$1" && "$GIT_BIN" init -q -b main && echo hello >README.md && "$GIT_BIN" add -A \
    && "$GIT_BIN" -c user.name=test -c user.email=test@example.invalid commit -qm initial) >/dev/null
}
# use <dir>: load that repository's store
use() { cd "$1" || exit 1; PROJECT_STATE="" ROOT=""; load_project; }
db() { "$SQLITE_BIN" "$(store_db)" "$@"; }
col() { db "SELECT 1 FROM pragma_table_info('$1') WHERE name='$2';" | /usr/bin/grep -q 1; }
# the schema 3 names this library reads (contract sections 3 and 5.2), when not merged yet
v3() {
  col task accepted_at || db "ALTER TABLE task ADD COLUMN accepted_at TEXT NOT NULL DEFAULT '';"
  db "CREATE TABLE IF NOT EXISTS ask(msg_id INTEGER PRIMARY KEY, asker TEXT NOT NULL, recipient TEXT NOT NULL,
      tier TEXT NOT NULL DEFAULT 'propose', state TEXT NOT NULL DEFAULT 'open');"
}
task() { # <n> <assignee> <status> <status_since> [title]
  db "INSERT INTO task(id,title,status,assignee,created_at,updated_at) VALUES($1,'${5:-task $1}','$3','$2','2026-12-01T00:00:00Z','2026-12-01T00:00:00Z');
      UPDATE task SET status_since='$4' WHERE id=$1;" # after: an insert trigger sets it
}
msg() { # <id> <sender> <recipient> <subject> <created_at> [status]
  db "INSERT INTO msg(id,sender,recipient,subject,status,created_at,updated_at) VALUES($1,'$2','$3','$4','${6:-open}','$5','$5');"
}
closed_event() { # <task n> <at>
  db "INSERT INTO event(at,kind,ref,detail) VALUES('$2','status','t$1',json_object('from','in_progress','to','closed','assignee','x'));"
}

new_repo "$WORK/fe"
new_repo "$WORK/api"
new_repo "$WORK/old"
new_repo "$WORK/bd"
/bin/mkdir -p "$(cto_home)"
new_repo "$(cto_home)"
: >"$WORK/projects.tsv"
for p in fe api old bd; do
  printf '%s\t%s\t%s\t2026-12-01T00:00:00Z\n' "$p" "$WORK/$p" "$(project_key "$WORK/$p")" >>"$WORK/projects.tsv"
done
state_of() { printf '%s/state/%s\n' "$WOLFMUX_DATA" "$(project_key "$1")"; }

use "$WORK/fe"
store_set_kind native
store_native_ensure
v3
task 1 tagging.worker1 open 2026-12-05T10:00:00Z
task 2 tagging.worker2 in_progress 2026-12-05T10:00:00Z
task 3 tagging.lead open 2026-12-05T10:00:00Z
task 4 tagging.lead in_progress 2026-12-05T10:00:00Z
task 12 tagging.worker1 review 2026-12-05T14:00:00Z
task 13 tagging.worker1 blocked 2026-12-05T15:00:00Z
task 9 tagging.worker1 closed 2026-12-05T14:02:00Z "Fix the tags"
db "UPDATE task SET accepted_at='2026-12-05T14:02:00Z' WHERE id=9;"
task 8 tagging.worker1 closed 2026-12-01T09:00:00Z "Long ago"
db "UPDATE task SET accepted_at='2026-12-01T09:00:00Z' WHERE id=8;"
task 20 worker1 open 2026-12-05T10:00:00Z
msg 1 tagging.lead human "Which price?" 2026-12-05T13:00:00Z
msg 2 tagging.lead human "Already read" 2026-12-05T13:00:00Z closed
msg 3 tagging.lead cto.lead "A human tier ask" 2026-12-02T08:00:00Z closed
db "INSERT INTO ask(msg_id,asker,recipient,tier,state) VALUES(3,'tagging.lead','cto.lead','human','open');"
msg 4 tagging.lead cto.lead "A propose ask" 2026-12-05T08:00:00Z
db "INSERT INTO ask(msg_id,asker,recipient,tier,state) VALUES(4,'tagging.lead','cto.lead','propose','open');"
db "DELETE FROM event;"

# api: no accepted_at set, so a closed event counts; a failed close does not
use "$WORK/api"
store_set_kind native
store_native_ensure
task 5 lead closed 2026-12-05T11:30:00Z "Ship the api"
task 6 lead closed 2026-12-05T12:30:00Z "Gave up"
db "UPDATE task SET failed=1 WHERE id=6;"
db "DELETE FROM event;"
closed_event 5 2026-12-05T11:30:00Z
closed_event 6 2026-12-05T12:30:00Z

# old: a store without the later columns
/bin/mkdir -p "$(state_of "$WORK/old")"
printf 'native\n' >"$(state_of "$WORK/old")/store"
"$SQLITE_BIN" "$(state_of "$WORK/old")/store.db" "CREATE TABLE task(id INTEGER PRIMARY KEY, title TEXT, status TEXT, assignee TEXT);
  CREATE TABLE msg(id INTEGER PRIMARY KEY, sender TEXT, recipient TEXT, subject TEXT, status TEXT, created_at TEXT);
  INSERT INTO task VALUES(1,'a','review','lead'); INSERT INTO task VALUES(2,'b','open','lead');"

# bd: a Beads project
/bin/mkdir -p "$(state_of "$WORK/bd")"
printf 'beads\n' >"$(state_of "$WORK/bd")/store"

use "$(cto_home)"
store_set_kind native
store_native_ensure
HOME_DB="$(store_db)"
db "DELETE FROM event;"
db "INSERT INTO event(at,kind,ref,detail) VALUES('2026-12-05T09:00:00Z','lead_rotated','lead','{\"team\":\"cto\",\"result\":\"ok\"}');
    INSERT INTO event(at,kind,ref,detail) VALUES('2026-12-05T09:10:00Z','lead_rotated','lead','{\"team\":\"other\",\"result\":\"ok\"}');
    INSERT INTO event(at,kind,ref,detail) VALUES('2026-12-05T09:20:00Z','lead_rotated','lead','{\"team\":\"cto\",\"result\":\"failed\"}');
    INSERT INTO event(at,kind,ref,detail) VALUES('2026-12-01T09:00:00Z','lead_rotated','lead','{\"team\":\"cto\",\"result\":\"ok\"}');"
/bin/mkdir -p "$PROJECT_STATE/teams/cto"
printf '2026-12-01T10:00:00Z\told decision\n2026-12-05T10:00:00Z\tuse one queue\n' >"$PROJECT_STATE/teams/cto/decisions"
cd "$WORK" || exit 1
HAVE_CTO=1

echo "cto-ledger: ledger"
run cto_ledger_text
check "exit 0" '[ "$RC" -eq 0 ]'
check "fe:tagging line: counts, oldest wait, last accepted" \
  'line "^fe:tagging  open 4  review 1  blocked 1  oldest wait 2h \(t12 review\)  last accepted 2026-12-05 14:02 \(t9\)$"'
check "fe default team has its own line" 'line "^fe:default  open 1  review 0  blocked 0  oldest wait -  last accepted -$"'
check "api: last accepted from closed events, a failed close skipped" \
  'line "^api:default  open 0 .*last accepted 2026-12-05 11:30 \(t5\)$"'
check "missing columns count as nothing, no error" \
  'line "^old:default  open 1  review 1  blocked 0  oldest wait -  last accepted -$"'
check "Beads project line" 'line "^bd  beads store: not read$"'
check "nothing but ledger lines" '[ "$(printf "%s\n" "$OUT" | /usr/bin/wc -l | tr -d " ")" = 5 ]'

/bin/cp "$WORK/projects.tsv" "$WORK/projects.keep"
use "$WORK/api"
for i in $(/usr/bin/seq 1 80); do task $((100 + i)) "teamnumber$i.worker" open 2026-12-05T10:00:00Z; done
db "DELETE FROM event WHERE ref<>'t5';"
cd "$WORK" || exit 1
run cto_ledger_text
check "at most 4000 characters" '[ "${#OUT}" -le 4000 ]'
check "says how many lines are not shown" 'line "^\([0-9]+ more teams not shown\)$"'
use "$WORK/api"
db "DELETE FROM task WHERE id>100;"
cd "$WORK" || exit 1

echo "cto-ledger: digest"
run cto_digest_text
check "exit 0" '[ "$RC" -eq 0 ]'
check "accepted: fe t9 with its title" 'has "fe t9 Fix the tags"'
check "accepted: api t5 (closed event)" 'has "api t5 Ship the api"'
check "accepted: not the failed one, not the old one" '! has "Gave up" && ! has "Long ago"'
check "waiting: open message to the human, with date" 'has "fe m1 (asked 2026-12-05 13:00) Which price?"'
check "waiting: open human-tier ask, however old" 'has "fe m3 (asked 2026-12-02 08:00) A human tier ask"'
check "waiting: not a read message, not a propose ask" '! has "Already read" && ! has "A propose ask"'
check "decisions since then only" 'has "use one queue" && ! has "old decision"'
check "one swap line: team cto, not failed, not old" \
  'has "CTO conversation swapped at 2026-12-05T09:00:00Z" && [ "$(printf "%s\n" "$OUT" | /usr/bin/grep -c "swapped at")" = 1 ]'
check "names the project it could not read" 'has "bd" && has "Beads"'
run cto_digest_text --since 2026-12-01T00:00:00Z
check "--since reaches further back" 'has "Long ago" && has "old decision"'
run cto_digest_text --since yesterday
check "--since that is not a time: exit 64" '[ "$RC" -eq 64 ]'
for f in cto_digest_text cto_digest_send; do
  OUT="$( ($f --since yesterday; printf 'came back %s\n' "$?") 2>&1)"
  check "$f returns, it does not exit the caller's shell" 'has "came back 64"'
done
run cto_cmd_digest
check "without --send: prints, sends nothing, no stamp" \
  '[ "$RC" -eq 0 ] && has "Fix the tags" && [ ! -e "$(cto_dir)/digest-at" ] && [ "$("$SQLITE_BIN" "$HOME_DB" "SELECT COUNT(*) FROM msg;")" = 0 ]'

echo "cto-ledger: who may"
AS_ROLE=lead AS_TEAM=default
run cto_cmd_digest
check "another team's agent may not read the digest" '[ "$RC" -eq 77 ] && ! has "Fix the tags"'
run cto_cmd_ledger
check "nor the ledger" '[ "$RC" -eq 77 ]'
AS_ROLE=lead AS_TEAM=cto
run cto_cmd_ledger
check "the CTO lead reads the ledger" '[ "$RC" -eq 0 ] && has "fe:tagging"'
run cto_cmd_digest --send
check "the CTO lead may not send the digest" '[ "$RC" -eq 77 ] && [ ! -e "$(cto_dir)/digest-at" ]'

echo "cto-ledger: send"
AS_ROLE=comms AS_TEAM=cto
run cto_cmd_digest --send
check "comms sends: exit 0" '[ "$RC" -eq 0 ]'
check "one message to the human from cto.comms in the home store" \
  '[ "$("$SQLITE_BIN" "$HOME_DB" "SELECT COUNT(*) FROM msg WHERE sender='\''cto.comms'\'' AND recipient='\''human'\'' AND body LIKE '\''%Fix the tags%'\'';")" = 1 ]'
check "it reaches the human inbox index" '[ "$(PROJECT_STATE="$(state_of "$(cto_home)")" human_inbox_count)" = 1 ]'
check "digest-at written" '[ "$(/bin/cat "$(cto_dir)/digest-at")" = "$NOW" ]'
NOW="2026-12-05T17:00:00Z"
run cto_cmd_digest --send
check "a second send: nothing new, one message still, stamp kept" \
  '[ "$RC" -eq 0 ] && has "nothing new since 2026-12-05T16:00:00Z" && [ "$("$SQLITE_BIN" "$HOME_DB" "SELECT COUNT(*) FROM msg;")" = 1 ] && [ "$(/bin/cat "$(cto_dir)/digest-at")" = "2026-12-05T16:00:00Z" ]'
use "$WORK/fe"
task 30 tagging.worker1 closed 2026-12-05T16:30:00Z "Newer work"
db "UPDATE task SET accepted_at='2026-12-05T16:30:00Z' WHERE id=30;"
cd "$WORK" || exit 1
AS_ROLE="" AS_TEAM=""
run cto_cmd_digest --send
check "the human sends: only what is new, plus what still waits" \
  '[ "$RC" -eq 0 ] && [ "$("$SQLITE_BIN" "$HOME_DB" "SELECT COUNT(*) FROM msg WHERE body LIKE '\''%Newer work%'\'' AND body NOT LIKE '\''%Fix the tags%'\'' AND body LIKE '\''%Which price?%'\'';")" = 1 ]'
check "an earlier digest is not listed as waiting" \
  '[ "$("$SQLITE_BIN" "$HOME_DB" "SELECT COUNT(*) FROM msg WHERE body LIKE '\''%CTO digest%'\'';")" = 0 ]'

run cto_cmd_digest --bogus
check "unknown option: exit 64" '[ "$RC" -eq 64 ]'
run cto_cmd_ledger extra
check "ledger takes no argument: exit 64" '[ "$RC" -eq 64 ]'

printf '\n%s passed, %s failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]

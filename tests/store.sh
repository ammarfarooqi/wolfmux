#!/bin/bash
# tests/store.sh — contract tests for lib/store.sh: the same checks against both backends
# (native always; the beads half only when `bd` is installed, otherwise reported skipped),
# then native-only hostile-input, concurrency and store_kind checks. Standalone, under 60s.
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/wolfmux-store-test.XXXXXX")"
export WOLFMUX_HOME="$REPO/config/wolfmux"
export WOLFMUX_DATA="$WORK/data"
export WOLFMUX_PROVIDERS=""
unset WOLFMUX_ROOT TEAM_ROLE BEADS_ACTOR WOLFMUX_TEAM WOLFMUX_TEAM_ARG WOLFMUX_STORE WOLFMUX_SQLITE_BIN TMUX TMUX_PANE WOLFMUX_NOTIFY
# WOLFMUX_TEST_SQLITE_BIN=<path> runs the suite against that sqlite3 (default: the one the library picks)
[ -z "${WOLFMUX_TEST_SQLITE_BIN:-}" ] || export WOLFMUX_SQLITE_BIN="$WOLFMUX_TEST_SQLITE_BIN"

for module in provider-env common registry tmuxctl worktree beads policy approvals agents; do
  # shellcheck source=/dev/null
  . "$WOLFMUX_HOME/lib/$module.sh"
done
# shellcheck source=/dev/null
. "$WOLFMUX_HOME/lib/store.sh"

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
skip() { printf '  skip  %s\n' "$1"; }

cleanup() { /bin/rm -rf "$WORK"; }
trap cleanup EXIT

new_repo() { # <name> — a throwaway git repo, cd'd into, with the project loaded
  local dir="$WORK/$1"
  /bin/mkdir -p "$dir"
  (cd "$dir" && "$GIT_BIN" init -q -b main && echo hello >README.md && "$GIT_BIN" add -A \
    && "$GIT_BIN" -c user.name=test -c user.email=test@example.invalid commit -qm initial) >/dev/null
  cd "$dir" || exit 1
  load_project
}
new_native_repo() { # <name> — a fresh repo, switched to and usable on the native store
  new_repo "$1"
  store_set_kind native
  store_native_ensure
}
new_beads_repo() { # <name> — a fresh repo, with a Beads workspace, switched to beads
  new_repo "$1"
  beads_ensure yes >/dev/null 2>&1
  store_set_kind beads
}

HAVE_BD=0
command -v bd >/dev/null 2>&1 && HAVE_BD=1

# ============================================================================
# the ITEM-shape contract, run once per backend
# ============================================================================
run_contract() { # <label>
  local label="$1" tid bid mid rid out blocked
  echo "== $label: tasks"
  tid="$(store_task_create alice bob 2 "Ship it" "the body")"
  check "task_create prints a valid id" 'valid_bead_id "$tid"'
  out="$(store_item_json "$tid")"
  check "item_json: issue_type task" '[ "$(printf %s "$out" | "$JQ_BIN" -r .issue_type)" = task ]'
  check "item_json: title round-trips" '[ "$(printf %s "$out" | "$JQ_BIN" -r .title)" = "Ship it" ]'
  check "item_json: status open" '[ "$(printf %s "$out" | "$JQ_BIN" -r .status)" = open ]'
  check "item_json: assignee bob" '[ "$(printf %s "$out" | "$JQ_BIN" -r .assignee)" = bob ]'
  check "item_json: notes empty" '[ "$(printf %s "$out" | "$JQ_BIN" -r .notes)" = "" ]'

  bid="$(store_task_create alice carol 1 "Blocker" "x")"
  store_task_dep_add "$tid" "$bid"
  check "tasks_json includes blocked_by for an open blocker" \
    '[ "$(store_tasks_json "" "" | "$JQ_BIN" -r --arg id "$tid" ".[] | select(.id==\$id) | .blocked_by | length")" = 1 ]'
  store_task_close "$bid" "done with it" "" carol
  check "tasks_json: blocked_by drops a closed blocker" \
    '[ "$(store_tasks_json "" "" | "$JQ_BIN" -r --arg id "$tid" ".[] | select(.id==\$id) | .blocked_by | length")" = 0 ]'

  check "task_claim: open task, nobody assigned yet -> claimed" 'store_task_claim "$tid" bob'
  check "task_claim: same identity again is idempotent" 'store_task_claim "$tid" bob'
  check "task_claim: a different identity is refused, nothing changes" '! store_task_claim "$tid" erin'
  check "item_json after claim: in_progress, assignee bob" \
    '[ "$(store_item_json "$tid" | "$JQ_BIN" -r "[.status,.assignee] | @csv")" = "\"in_progress\",\"bob\"" ]'

  store_task_status "$tid" blocked
  check "task_status: moved to blocked" '[ "$(store_item_json "$tid" | "$JQ_BIN" -r .status)" = blocked ]'
  store_task_note "$tid" dave "waiting on design"
  check "task_note: appended, carries author and text" \
    'printf %s "$(store_item_json "$tid" | "$JQ_BIN" -r .notes)" | grep -q "dave.*waiting on design"'
  store_task_close "$tid" "shipped" failed bob
  check "task_close failed: status closed" '[ "$(store_item_json "$tid" | "$JQ_BIN" -r .status)" = closed ]'

  echo "== $label: messages"
  mid="$(store_msg_create alice bob "Subject one" "body one")"
  check "msg_create prints a valid id" 'valid_bead_id "$mid"'
  check "inbox_json: bob sees the unread message" \
    '[ "$(store_inbox_json bob | "$JQ_BIN" -r --arg id "$mid" "[.[] | select(.id==\$id)] | length")" = 1 ]'
  rid="$(store_msg_create bob alice "Re: Subject one" "reply body" "$mid")"
  check "msg_create (reply) prints a valid id" 'valid_bead_id "$rid"'
  check "thread_json: both messages present" \
    '[ "$(store_thread_json "$mid" | "$JQ_BIN" "length")" -ge 2 ]'
  check "msg_create: replying to a TASK id (a worker's report about it) still creates the message" \
    'tmid="$(store_msg_create bob alice "Re: a task" "about $tid" "$tid")"; valid_bead_id "$tmid"'
  store_msg_read bob "$mid"
  check "msg_read: no longer in bob's inbox" \
    '[ "$(store_inbox_json bob | "$JQ_BIN" -r --arg id "$mid" "[.[] | select(.id==\$id)] | length")" = 0 ]'
  check "msg_read: a foreign id is skipped, not an error" 'store_msg_read bob "$rid"'
  # #112: a count of unread messages says whose they are, never a bare total
  check "unread_by_recipient: alice holds unread messages, bob (all read) is not listed" \
    'out="$(store_unread_by_recipient)"; printf "%s\n" "$out" | grep -q "^alice	[1-9]" && ! printf "%s\n" "$out" | grep -q "^bob	"'
  check "unread_by_recipient: the counts add up to the store's total" \
    '[ "$(store_unread_by_recipient | awk -F"\t" "{n+=\$2} END {print n+0}")" = "$(store_$(store_kind)_unread_count)" ]'
  check "store status: the unread count names the recipient (not a bare number)" \
    'out="$(_store_cmd_status)"; printf "%s" "$out" | grep -Eq "unread messages: [0-9]+ \(alice [0-9]+\)"'

  echo "== $label: memories"
  store_memory_set release-notes "first draft" alice
  check "memory_list_json finds the key" \
    '[ "$(store_memory_list_json | "$JQ_BIN" -r "[.[] | select(.key==\"release-notes\")] | length")" = 1 ]'
  store_memory_set release-notes "second draft, replaced" bob
  check "memory_set replaces an existing key" \
    '[ "$(store_memory_list_json | "$JQ_BIN" -r ".[] | select(.key==\"release-notes\") | .text")" = "second draft, replaced" ]'
  check "memory_list_json query matches a substring" \
    '[ "$(store_memory_list_json replaced | "$JQ_BIN" length)" -ge 1 ]'
  check "memory_text includes the heading and text" \
    'store_memory_text 10000 | grep -q "### release-notes" && store_memory_text 10000 | grep -q "second draft, replaced"'
  check "memory_text respects a tiny budget (nothing, or well under it)" \
    '[ "$(store_memory_text 1 | wc -c | tr -d " ")" -le 1 ]'
  store_memory_set small-note "tiny" alice
  store_memory_set big-note "$(printf 'z%.0s' $(seq 1 300))" alice
  check "memory_text skips a note that does not fit and still shows the others (Riley 6)" \
    'store_memory_text 100 | grep -q "tiny" && ! store_memory_text 100 | grep -q zzzz'
  store_memory_forget small-note
  store_memory_forget big-note
  store_memory_forget release-notes
  check "memory_forget removes the key" \
    '[ "$(store_memory_list_json | "$JQ_BIN" -r "[.[] | select(.key==\"release-notes\")] | length")" = 0 ]'
  check "memory_forget on a missing key fails" '! store_memory_forget release-notes'
}

new_native_repo native-contract
run_contract "native"

if [ "$HAVE_BD" -eq 1 ]; then
  new_beads_repo beads-contract
  run_contract "beads"
  echo "== beads: a title that starts with a dash (Riley 11)"
  dtid="$(store_task_create lead bob 2 "-p" "x")"
  check "beads task_create: a title \"-p\" is a title, not a flag" \
    'valid_bead_id "$dtid" && [ "$(store_item_json "$dtid" | "$JQ_BIN" -r .title)" = "-p" ]'
  dmid="$(store_msg_create lead bob "--help" "x")"
  check "beads msg_create: a subject \"--help\" is a subject, not a flag" \
    'valid_bead_id "$dmid" && [ "$(store_item_json "$dmid" | "$JQ_BIN" -r .title)" = "--help" ]'
  drid="$(store_msg_create bob lead "-r reply" "x" "$dmid")"
  check "beads msg_create (reply): a subject starting with a dash works" \
    'valid_bead_id "$drid" && [ "$(store_item_json "$drid" | "$JQ_BIN" -r .title)" = "-r reply" ]'
  echo "== beads: close carries the actor, no --force (Riley 1)"
  gid_b="$(store_task_create lead bob 2 "Guarded" "x")"
  check "beads task_close: a non-assignee actor is refused by bd, the task stays open" \
    '! store_task_close "$gid_b" "not mine" "" mallory && [ "$(store_item_json "$gid_b" | "$JQ_BIN" -r .status)" = open ]'
  check "beads task_close: the assignee closes it without force" \
    'store_task_close "$gid_b" "mine" "" bob && [ "$(store_item_json "$gid_b" | "$JQ_BIN" -r .status)" = closed ]'
  gid_c="$(store_task_create lead bob 2 "Lead closes" "x")"
  check "beads task_close: force (the lead) closes another's task" \
    'store_task_close "$gid_c" "lead" "" lead force && [ "$(store_item_json "$gid_c" | "$JQ_BIN" -r .status)" = closed ]'
else
  skip "beads contract: bd is not installed"
fi

# ============================================================================
# native only: hostile input, size, concurrency, store_ensure, missing sqlite3
# ============================================================================
new_native_repo native-hostile

echo "== native: hostile text round-trips byte for byte"
HOSTILE='quotes " and '"'"' ; DROP TABLE task;-- newline
backtick ` and $(touch '"$WORK"'/pwned) emoji 🎉'
hid="$(store_task_create alice bob 2 "$HOSTILE" "$HOSTILE")"
check "hostile title round-trips exactly" \
  '[ "$(store_item_json "$hid" | "$JQ_BIN" -r .title)" = "$HOSTILE" ]'
check "hostile body round-trips exactly" \
  '[ "$(store_item_json "$hid" | "$JQ_BIN" -r .description)" = "$HOSTILE" ]'
check "nothing in the hostile text executed (no pwned file)" '[ ! -e "$WORK/pwned" ]'

echo "== native: a 300 KB body"
BIG="$(/usr/bin/python3 -c "print('x'*300000)" 2>/dev/null || /usr/bin/perl -e 'print "x" x 300000')"
gid="$(store_task_create alice bob 2 "Big" "$BIG")"
big_out="$(store_item_json "$gid" | "$JQ_BIN" -r .description)"
check "300 KB body round-trips at full length" '[ "$big_out" = "$BIG" ]'

echo "== native: concurrency"
claim_race_dir="$WORK/claim-race"
race_tid="$(store_task_create alice "" 2 "Race" "x")"
pids=""
i=1
while [ "$i" -le 10 ]; do
  (store_task_claim "$race_tid" "worker$i" && echo "worker$i" >>"$WORK/winner") &
  pids="$pids $!"
  i=$((i + 1))
done
wait $pids
winners="$(wc -l <"$WORK/winner" 2>/dev/null | tr -d ' ')"
check "ten parallel claims: exactly one winner" '[ "$winners" = 1 ]'

pids=""
i=1
while [ "$i" -le 20 ]; do
  (store_msg_create alice bob "concurrent $i" "x" >>"$WORK/msg-ids") &
  pids="$pids $!"
  i=$((i + 1))
done
wait $pids
msg_rows="$(wc -l <"$WORK/msg-ids" 2>/dev/null | tr -d ' ')"
msg_unique="$(sort -u "$WORK/msg-ids" 2>/dev/null | wc -l | tr -d ' ')"
check "twenty parallel msg_create: twenty rows, no errors" '[ "$msg_rows" = 20 ] && [ "$msg_unique" = 20 ]'

new_repo native-ensure-race
pids=""
i=1
while [ "$i" -le 5 ]; do
  (store_native_ensure 2>>"$WORK/ensure-err") &
  pids="$pids $!"
  i=$((i + 1))
done
wait $pids
check "store_ensure by five processes at once: no error, usable afterward" \
  '[ ! -s "$WORK/ensure-err" ] && tid="$(store_task_create a b 2 t b)" && valid_bead_id "$tid"'

echo "== native: missing sqlite3"
SQLITE_BIN_SAVE="$SQLITE_BIN"
SQLITE_BIN=/nonexistent
err_missing="$(store_native_ensure 2>&1)"
check "missing sqlite3: message names what is missing and the other backend" \
  'printf "%s" "$err_missing" | grep -qi "sqlite3" && printf "%s" "$err_missing" | grep -q "WOLFMUX_STORE=beads"'
SQLITE_BIN="$SQLITE_BIN_SAVE"

# ============================================================================
# store_kind
# ============================================================================
echo "== store_kind"
new_repo kind-fresh
check "store_kind: a fresh project defaults to native" '[ "$(store_kind)" = native ]'
new_repo kind-legacy
/bin/mkdir -p "$PROJECT_STATE/agents"
printf '{}' >"$PROJECT_STATE/agents/lead.json"
check "store_kind: an old agent record on disk means beads" '[ "$(store_kind)" = beads ]'
store_set_kind native
check "store_kind: the file wins over the old-record rule" '[ "$(store_kind)" = native ]'

echo "== teamctl store: switching is the lead's (Riley 7)"
new_repo switch-gate
store_set_kind beads
gate_out="$( (TEAM_ROLE=backend BEADS_ACTOR=backend cmd_store native) 2>&1)"
gate_rc=$?
check "store native from a worker is refused (77), the store stays beads" \
  '[ "$gate_rc" -eq 77 ] && [ "$(store_kind)" = beads ]'
check "store beads from a worker is refused (77) before any workspace check" \
  'out="$( (TEAM_ROLE=backend BEADS_ACTOR=backend cmd_store beads) 2>&1)"; [ $? -eq 77 ] && ! printf "%s" "$out" | grep -q "no Beads workspace"'
store_set_kind native
store_native_ensure
store_task_create lead bob 2 "Left behind" "x" >/dev/null
check "store status from a worker still reads" \
  '(TEAM_ROLE=backend BEADS_ACTOR=backend cmd_store) | grep -q "^store: native"'
if [ "$HAVE_BD" -eq 1 ]; then
  beads_ensure yes >/dev/null 2>&1
  behind_out="$( (cmd_store beads) 2>&1)"
  check "switching away from a store that holds work says how much stays behind" \
    'printf "%s" "$behind_out" | grep -q "1 open task.* stay behind in the native store"'
  store_task_create lead bob 2 "Beads work" "x" >/dev/null
  behind_out2="$( (cmd_store native) 2>&1)"
  check "store native without --migrate names --migrate for the Beads work left behind" \
    'printf "%s" "$behind_out2" | grep -q "stay behind in the beads store" && printf "%s" "$behind_out2" | grep -q -- "--migrate"'
else
  skip "store switch: stay-behind counts (bd is not installed)"
fi

new_repo kind-migrate
if [ "$HAVE_BD" -eq 1 ]; then
  beads_ensure yes >/dev/null 2>&1
  store_set_kind beads
  mtid="$(store_task_create alice bob 1 "Migrate me" "body text")"
  store_memory_set carryover "still here" alice
  cmd_store native --migrate >/dev/null 2>&1
  check "migrate: switched to native" '[ "$(store_kind)" = native ]'
  check "migrate: the task is present under a new id" \
    '[ "$(store_tasks_json "" "" | "$JQ_BIN" -r "[.[] | select(.title==\"Migrate me\")] | length")" = 1 ]'
  check "migrate: the memory carried over" \
    '[ "$(store_memory_list_json | "$JQ_BIN" -r "[.[] | select(.key==\"carryover\")] | length")" = 1 ]'
  cmd_store native --migrate >/dev/null 2>&1
  check "migrate: idempotent, a second run does not duplicate" \
    '[ "$(store_tasks_json "" "" | "$JQ_BIN" -r "[.[] | select(.title==\"Migrate me\")] | length")" = 1 ]'

  echo "== migrate: status, blockers and assignee survive; counts; all or nothing (Riley 5)"
  new_repo migrate-lossless
  beads_ensure yes >/dev/null 2>&1
  store_set_kind beads
  m_blocker="$(store_task_create lead qa 1 "M blocker" "b")"
  store_task_claim "$m_blocker" qa
  m_wait="$(store_task_create lead backend 2 "M waiting" "w")"
  store_task_dep_add "$m_wait" "$m_blocker"
  m_blk="$(store_task_create lead backend 2 "M blocked" "x")"
  store_task_status "$m_blk" blocked
  store_msg_create lead backend "M msg one" "1" >/dev/null
  store_msg_create lead qa "M msg two" "2" >/dev/null
  # a failing bd show for one task: nothing switches, the command fails and names the item
  _store_bd_real="$(declare -f _store_bd)"
  eval "_store_bd() { if [ \"\$1\" = show ] && [ \"\$2\" = \"$m_blk\" ]; then return 1; fi; (cd \"\$ROOT\" && \"\$BD_BIN\" \"\$@\"); }"
  fail_out="$( (cmd_store native --migrate) 2>&1)"
  fail_rc=$?
  eval "$_store_bd_real"
  check "migrate: one unreadable item -> non-zero exit, the store is NOT switched" '[ "$fail_rc" -ne 0 ] && [ "$(store_kind)" = beads ]'
  check "migrate: the failure names the item" 'printf "%s" "$fail_out" | grep -q "$m_blk"'
  eval "_store_bd() { if [ \"\$1\" = list ]; then return 1; fi; (cd \"\$ROOT\" && \"\$BD_BIN\" \"\$@\"); }"
  list_out="$( (cmd_store native --migrate) 2>&1)"
  list_rc=$?
  eval "$_store_bd_real"
  check "migrate: a failed bd list is a failure, not zero rows; not switched" '[ "$list_rc" -ne 0 ] && [ "$(store_kind)" = beads ]'
  ok_out="$( (cmd_store native --migrate) 2>&1)"
  ok_rc=$?
  check "migrate: the clean rerun succeeds and switches" '[ "$ok_rc" -eq 0 ] && [ "$(store_kind)" = native ]'
  check "migrate: prints seen and written counts per kind" \
    'printf "%s" "$ok_out" | grep -q "tasks: 3 seen, 3 written" && printf "%s" "$ok_out" | grep -q "messages: 2 seen, 2 written"'
  mrow() { store_tasks_json "" "" | "$JQ_BIN" -c --arg t "$1" '.[] | select(.title==$t)'; }
  check "migrate: an in_progress task stays in_progress, with its assignee" \
    '[ "$(mrow "M blocker" | "$JQ_BIN" -r "[.status,.assignee]|join(\" \")")" = "in_progress qa" ]'
  check "migrate: a blocked task stays blocked" '[ "$(mrow "M blocked" | "$JQ_BIN" -r .status)" = blocked ]'
  check "migrate: a waiting task still waits on its (new) blocker" \
    '[ "$(mrow "M waiting" | "$JQ_BIN" -r ".blocked_by[0]")" = "$(mrow "M blocker" | "$JQ_BIN" -r .id)" ]'
  check "migrate: both unread messages arrived" \
    '[ "$(store_inbox_json backend | "$JQ_BIN" "[.[]|select(.title==\"M msg one\")]|length")" = 1 ] && [ "$(store_inbox_json qa | "$JQ_BIN" "[.[]|select(.title==\"M msg two\")]|length")" = 1 ]'
  m_blocker_new="$(mrow "M blocker" | "$JQ_BIN" -r .id)"
  mig_last_to() { "$SQLITE_BIN" "$(store_db)" "SELECT detail->>'to' FROM event WHERE kind='status' AND ref='$1' ORDER BY rowid DESC LIMIT 1;"; }
  check "migrate (bd): the in_progress task has a status event to in_progress and a status_since" \
    '[ "$(mig_last_to "$m_blocker_new")" = in_progress ] && [ -n "$(mrow "M blocker" | "$JQ_BIN" -r .status_since)" ]'
else
  skip "migrate: bd is not installed"
fi

# ============================================================================
# schema 2: status events, status_since, task id on messages, the human event
# ============================================================================
# The version 1 schema, copied from commit 2930f20 (lib/store.sh:205-255). It is literal on
# purpose: the library's own schema text will change, this fixture must not.
V1_SQL="
PRAGMA journal_mode=WAL;
BEGIN IMMEDIATE;
CREATE TABLE IF NOT EXISTS meta(schema_version INTEGER NOT NULL);
INSERT INTO meta(schema_version) SELECT 1 WHERE NOT EXISTS(SELECT 1 FROM meta);
CREATE TABLE IF NOT EXISTS task(
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  title TEXT NOT NULL DEFAULT '',
  description TEXT NOT NULL DEFAULT '',
  status TEXT NOT NULL DEFAULT 'open',
  priority INTEGER NOT NULL DEFAULT 2,
  assignee TEXT NOT NULL DEFAULT '',
  created_by TEXT NOT NULL DEFAULT '',
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL,
  notes TEXT NOT NULL DEFAULT '',
  close_reason TEXT NOT NULL DEFAULT '',
  failed INTEGER NOT NULL DEFAULT 0
);
CREATE TABLE IF NOT EXISTS task_dep(
  task_id INTEGER NOT NULL REFERENCES task(id),
  blocker_id INTEGER NOT NULL REFERENCES task(id),
  PRIMARY KEY(task_id, blocker_id)
);
CREATE TABLE IF NOT EXISTS msg(
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  sender TEXT NOT NULL DEFAULT '',
  recipient TEXT NOT NULL DEFAULT '',
  subject TEXT NOT NULL DEFAULT '',
  body TEXT NOT NULL DEFAULT '',
  status TEXT NOT NULL DEFAULT 'open',
  reply_to INTEGER REFERENCES msg(id),
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS memory(
  key TEXT PRIMARY KEY,
  text TEXT NOT NULL,
  author TEXT NOT NULL DEFAULT '',
  updated_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS event(
  at TEXT NOT NULL, actor TEXT NOT NULL DEFAULT '', kind TEXT NOT NULL, ref TEXT NOT NULL DEFAULT '', detail TEXT NOT NULL DEFAULT ''
);
CREATE TABLE IF NOT EXISTS migrated(
  old_id TEXT PRIMARY KEY, new_id TEXT NOT NULL, kind TEXT NOT NULL, migrated_at TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_task_assignee_status ON task(assignee, status);
CREATE INDEX IF NOT EXISTS idx_msg_recipient_status ON msg(recipient, status);
COMMIT;
"
# A filled version 1 store: tasks in all four statuses (one failed, one with notes and
# unicode), two dependencies, read and unread messages with a reply, two memories, version 1
# events, one migrated row. Written with plain sqlite3, never through the library.
V1_FILL_SQL="
INSERT INTO task(id,title,description,status,priority,assignee,created_by,created_at,updated_at,notes,close_reason,failed) VALUES
 (1,'open one','d1','open',2,'','lead','2026-11-01T10:00:00Z','2026-11-01T10:00:00Z','','',0),
 (2,'in progress','d2','in_progress',1,'bob','lead','2026-11-01T10:00:00Z','2026-11-02T09:00:00Z','','',0),
 (3,'blocked ünïcødé 🎉','d3 ✓','blocked',2,'bob','lead','2026-11-01T10:00:00Z','2026-11-03T10:00:00Z','bob 2026-11-03T09:30:00Z: waiting'||char(10)||'bob 2026-11-03T10:00:00Z: still ⏳','',0),
 (4,'closed ok','d4','closed',2,'carol','lead','2026-11-01T10:00:00Z','2026-11-04T09:00:00Z','','done',0),
 (5,'closed failed','d5','closed',3,'carol','lead','2026-11-01T10:00:00Z','2026-11-05T09:00:00Z','','broke',1);
INSERT INTO task_dep(task_id,blocker_id) VALUES (3,2),(1,4);
INSERT INTO msg(id,sender,recipient,subject,body,status,reply_to,created_at,updated_at) VALUES
 (1,'lead','bob','s1','b1','closed',NULL,'2026-11-02T08:00:00Z','2026-11-02T08:05:00Z'),
 (2,'bob','lead','re s1','b2 ✓','open',1,'2026-11-02T08:10:00Z','2026-11-02T08:10:00Z'),
 (3,'lead','human','q','b3','open',NULL,'2026-11-02T08:20:00Z','2026-11-02T08:20:00Z');
INSERT INTO memory(key,text,author,updated_at) VALUES
 ('k1','text one','lead','2026-11-01T10:00:00Z'),('k2','text 🎉','bob','2026-11-01T11:00:00Z');
INSERT INTO event(at,actor,kind,ref,detail) VALUES
 ('2026-11-01T10:00:00Z','lead','task_create','t1',''),
 ('2026-11-01T10:00:00Z','lead','task_create','t2',''),
 ('2026-11-02T09:00:00Z','bob','task_claim','t2',''),
 ('2026-11-02T08:00:00Z','bob','task_claim','t3',''),
 ('2026-11-03T09:00:00Z','','task_status','t3','blocked'),
 ('2026-11-03T10:00:00Z','bob','task_note','t3',''),
 ('2026-11-04T09:00:00Z','carol','task_close','t4','done'),
 ('2026-11-05T09:00:00Z','carol','task_close','t5','broke'),
 ('2026-11-02T08:00:00Z','lead','msg_create','m1',''),
 ('2026-11-02T08:05:00Z','bob','msg_read','m1','');
INSERT INTO migrated(old_id,new_id,kind,migrated_at) VALUES ('fx-abc','t2','task','2026-11-01T10:00:00Z');
"
V1_COLS_task="id,title,description,status,priority,assignee,created_by,created_at,updated_at,notes,close_reason,failed"
V1_COLS_task_dep="task_id,blocker_id"
V1_COLS_msg="id,sender,recipient,subject,body,status,reply_to,created_at,updated_at"
V1_COLS_memory="key,text,author,updated_at"
V1_COLS_event="at,actor,kind,ref,detail"
V1_COLS_migrated="old_id,new_id,kind,migrated_at"

dbq() { "$SQLITE_BIN" -cmd '.timeout 5000' "$(store_db)" "$1"; }
status_trail() { # <tid> — from>to of every status event of the task, in rowid order
  dbq "SELECT (detail->>'from')||'>'||(detail->>'to') FROM event WHERE kind='status' AND ref='$1' ORDER BY rowid;" | tr '\n' ' '
}
n_status() { dbq "SELECT COUNT(*) FROM event WHERE kind='status' AND ref='$1';"; }
n_status_full() { # status events that carry at, from, to and assignee, all as text
  dbq "SELECT COUNT(*) FROM event WHERE kind='status' AND ref='$1' AND at<>'' AND json_type(detail,'\$.from')='text' AND json_type(detail,'\$.to')='text' AND json_type(detail,'\$.assignee')='text';"
}
last_status_at() { dbq "SELECT at FROM event WHERE kind='status' AND ref='$1' ORDER BY rowid DESC LIMIT 1;"; }
last_status_assignee() { dbq "SELECT detail->>'assignee' FROM event WHERE kind='status' AND ref='$1' ORDER BY rowid DESC LIMIT 1;"; }
db_since() { dbq "SELECT status_since FROM task WHERE id=${1#t};"; }
item_field() { store_item_json "$1" | "$JQ_BIN" -r ".$2"; }
n_human() { dbq "SELECT COUNT(*) FROM event WHERE kind='msg_human';"; }
last_human() { dbq "SELECT ref||' '||detail||' '||actor FROM event WHERE kind='msg_human' ORDER BY rowid DESC LIMIT 1;"; }
v1_fixture() { # <path> [fill] — a version 1 file built with V1_SQL only
  /bin/rm -f "$1" "$1-wal" "$1-shm"
  printf '%s\n' "$V1_SQL" | "$SQLITE_BIN" "$1" >/dev/null
  [ "${2:-}" != fill ] || printf '%s\n' "$V1_FILL_SQL" | "$SQLITE_BIN" "$1" >/dev/null
  "$SQLITE_BIN" "$1" 'PRAGMA wal_checkpoint(TRUNCATE);' >/dev/null
}
place_v1() { # <fixture> — put a copy of it in this project as its store.db
  /bin/mkdir -p "$PROJECT_STATE"
  /bin/rm -f "$(store_db)" "$(store_db)-wal" "$(store_db)-shm"
  /bin/cp "$1" "$(store_db)"
  store_set_kind native
}

echo "== native: schema 2, a new store"
new_native_repo schema2
check "a new store is version 3" '[ "$(dbq "SELECT schema_version FROM meta;")" = 3 ]'
check "a new store has a measured_since" '[ -n "$(dbq "SELECT measured_since FROM meta;")" ]'

echo "== native: status events"
s_tid="$(store_task_create lead "" 2 "Trail" "x")"
store_task_claim "$s_tid" bob
store_task_status "$s_tid" blocked
store_task_status "$s_tid" open
store_task_claim "$s_tid" bob
store_task_close "$s_tid" done "" bob
check "create, claim, blocked, open, claim, close: six status events, in rowid order" \
  '[ "$(status_trail "$s_tid")" = ">open open>in_progress in_progress>blocked blocked>open open>in_progress in_progress>closed " ]'
check "each status event has at, from, to and assignee" '[ "$(n_status_full "$s_tid")" = 6 ]'
check "the last status event names the assignee" '[ "$(last_status_assignee "$s_tid")" = bob ]'
check "status_since is the at of the last status event" \
  '[ -n "$(db_since "$s_tid")" ] && [ "$(db_since "$s_tid")" = "$(last_status_at "$s_tid")" ]'
check "the task item carries status_since" '[ "$(item_field "$s_tid" status_since)" = "$(last_status_at "$s_tid")" ]'

echo "== native: no status event without a status change"
q_tid="$(store_task_create lead "" 2 "Quiet" "x")"
store_task_claim "$q_tid" bob
dbq "UPDATE task SET status_since='2000-01-01T00:00:00Z' WHERE id=${q_tid#t};"
store_task_claim "$q_tid" bob
store_task_note "$q_tid" bob "a note"
check "claiming a task you hold and adding a note: no status event, status_since stays" \
  '[ "$(n_status "$q_tid")" = 2 ] && [ "$(db_since "$q_tid")" = 2000-01-01T00:00:00Z ]'
store_task_close "$q_tid" done "" bob
dbq "UPDATE task SET status_since='2000-01-01T00:00:00Z' WHERE id=${q_tid#t};"
store_task_close "$q_tid" again "" bob
check "closing a closed task: no status event, status_since stays" \
  '[ "$(n_status "$q_tid")" = 3 ] && [ "$(db_since "$q_tid")" = 2000-01-01T00:00:00Z ]'

echo "== native: messages carry a task id"
tm1="$(store_msg_create bob lead "report" "about it" "$s_tid")"
check "a message replying to t<n> has task_id t<n>" '[ "$(item_field "$tm1" task_id)" = "$s_tid" ]'
tm2="$(store_msg_create lead bob "re report" "ok" "$tm1")"
check "a reply to that message has the same task_id" '[ "$(item_field "$tm2" task_id)" = "$s_tid" ]'
check "the reply still threads under the message" '[ "$(item_field "$tm2" reply_to)" = "$tm1" ]'
tm3="$(store_msg_create bob lead "about nothing" "x" t99999)"
check "a reply to a task that does not exist: sent, task_id empty" \
  'valid_bead_id "$tm3" && [ "$(item_field "$tm3" task_id)" = "" ]'
tm4="$(store_msg_create bob lead "plain" "x")"
check "a message with no reply_to: task_id empty" '[ "$(item_field "$tm4" task_id)" = "" ]'
check "every native item has the new keys (inbox: tasks status_since, messages task_id)" \
  'store_inbox_json lead | "$JQ_BIN" -e "length > 0 and all(.[]; if .issue_type==\"task\" then has(\"status_since\") else has(\"task_id\") end)"'
check "thread_json items carry task_id" 'store_thread_json "$tm1" | "$JQ_BIN" -e "all(.[]; .task_id==\"$s_tid\")"'

echo "== native: messages to the human"
h0="$(n_human)"
hm1="$(store_msg_create lead human "a question" "x" "$s_tid")"
check "a message to human adds one msg_human event: ref, task id, sender" \
  '[ "$(n_human)" = $((h0 + 1)) ] && [ "$(last_human)" = "$hm1 $s_tid lead" ]'
store_msg_create lead lead "to myself" "x" >/dev/null
check "a message to lead adds none" '[ "$(n_human)" = $((h0 + 1)) ]'
hm2="$(WOLFMUX_HUMAN=boss store_msg_create lead boss "for the boss" "x")"
check "WOLFMUX_HUMAN=boss: a message to boss adds one, with an empty task id" \
  '[ "$(n_human)" = $((h0 + 2)) ] && [ "$(last_human)" = "$hm2  lead" ]'
WOLFMUX_HUMAN=boss store_msg_create lead human "not the human now" "x" >/dev/null
check "WOLFMUX_HUMAN=boss: a message to human adds none" '[ "$(n_human)" = $((h0 + 2)) ]'

fresh_call() { # <shell text> — run in a NEW process (its own $$), libraries and project loaded
  /bin/bash -c 'for m in provider-env common registry tmuxctl worktree beads policy approvals agents store; do . "$WOLFMUX_HOME/lib/$m.sh"; done; load_project; '"$1"
}

echo "== native: upgrade of a half-made file (point 1)"
new_repo half-made
/bin/mkdir -p "$PROJECT_STATE"
store_set_kind native
: >"$(store_db)"
check "an empty store.db: a read comes back at once, nothing hangs, nothing upgraded" \
  'store_tasks_json "" "" >/dev/null 2>&1; [ -z "$(dbq "SELECT name FROM sqlite_master;")" ]'
"$SQLITE_BIN" "$(store_db)" 'CREATE TABLE meta(schema_version INTEGER NOT NULL);'
check "meta without a row (a file still being made): a read comes back, the file is not broken" \
  'store_tasks_json "" "" >/dev/null 2>&1; [ "$(dbq "SELECT COUNT(*) FROM sqlite_master;")" = 1 ]'
store_native_ensure
check "store_native_ensure on that file afterwards: version 2, usable in this same process" \
  '[ "$(dbq "SELECT schema_version FROM meta;")" = 3 ] && tid="$(store_task_create a b 2 t b)" && [ -n "$(item_field "$tid" status_since)" ]'

echo "== native: a version 2 store costs the same sqlite3 runs as before (review 1)"
new_native_repo sqlite-runs-repo
c_tid="$(store_task_create lead "" 2 "Count" "x")"
c_mid="$(store_msg_create lead bob "Count" "x")"
printf '#!/bin/bash\necho run >>"%s"\nexec /usr/bin/sqlite3 "$@"\n' "$WORK/sqlite-runs" >"$WORK/sqlite-count"
/bin/chmod +x "$WORK/sqlite-count"
count_runs() { # in a NEW process (nothing remembered yet): eight store calls through $(...),
  # as callers make them; prints the sqlite3 runs
  : >"$WORK/sqlite-runs"
  fresh_call 'SQLITE_BIN="'"$WORK/sqlite-count"'"; c_tid='"$c_tid"'; c_mid='"$c_mid"'
    x="$(store_item_json "$c_tid")"; x="$(store_item_json "$c_tid")"; x="$(store_item_json "$c_mid")"
    x="$(store_task_create lead "" 2 "Count more" "x")"
    x="$(store_msg_create lead bob "Count more" "x")"
    x="$(store_task_claim "$c_tid" bob)"
    x="$(store_inbox_json bob)"' # two runs: tasks, then messages
  wc -l <"$WORK/sqlite-runs" | tr -d ' '
}
check "eight store calls through \$(...) in a new process on a version 2 store: 8 sqlite3 runs, as on the base commit" \
  '[ "$(count_runs)" = 8 ]'

echo "== native: a version 1 file next to a stale marker (point 2)"
V1_EMPTY="$WORK/v1-empty.db"
v1_fixture "$V1_EMPTY"
"$SQLITE_BIN" "$V1_EMPTY" "INSERT INTO task(title,created_at,updated_at) VALUES('one','2026-11-01T10:00:00Z','2026-11-01T10:00:00Z');"
new_native_repo stale-marker
store_task_create a b 2 t b >/dev/null
place_v1 "$V1_EMPTY"
: >"$(store_db).v2"
check "a stale marker file does not stop the upgrade: reads work, version 2" \
  '[ "$(store_tasks_json "" "" | "$JQ_BIN" -r ".[0].title")" = one ] && [ "$(dbq "SELECT schema_version FROM meta;")" = 3 ]'

echo "== native: a version 2 store is skipped without a write (point 5)"
new_native_repo v2-skip
dbq 'PRAGMA wal_checkpoint(TRUNCATE);' >/dev/null
skip_ms0="$(dbq "SELECT measured_since FROM meta;")"
skip_sum0="$(/sbin/md5 -q "$(store_db)")"
/bin/sleep 1
fresh_call 'store_tasks_json "" "" >/dev/null; store_native_ensure'
check "a version 2 store: a read and an ensure in a new process change no byte and no measured_since" \
  '[ "$(/sbin/md5 -q "$(store_db)")" = "$skip_sum0" ] && [ "$(dbq "SELECT measured_since FROM meta;")" = "$skip_ms0" ]'

echo "== native: several processes upgrade one version 1 file at once (points 5 and 7)"
upgrade_race() { # <n>
  new_repo "upgrade-race-$1"
  place_v1 "$V1_EMPTY"
  local i=1 pids="" err="$WORK/upgrade-race-$1.err"
  : >"$err"
  while [ "$i" -le "$1" ]; do
    ( [ "$(fresh_call 'store_tasks_json "" ""' 2>>"$err" | "$JQ_BIN" length)" = 1 ] || echo "read failed" >>"$err" ) &
    pids="$pids $!"
    i=$((i + 1))
  done
  wait $pids
  check "$1 processes upgrading at once: no error, version 2, one set of triggers" \
    '[ ! -s "$err" ] && [ "$(dbq "SELECT schema_version FROM meta;")" = 3 ] && [ "$(dbq "SELECT COUNT(*) FROM sqlite_master WHERE type='"'"'trigger'"'"';")" = 6 ] && [ "$(dbq "PRAGMA integrity_check;")" = ok ]'
}
upgrade_race 2
upgrade_race 5

echo "== native: an upgrade that cannot run now is silent; the version 1 store still works (review 3)"
new_repo lock-v1
place_v1 "$V1_EMPTY"
# another process holds the write lock for 2.5 s: longer than the upgrade waits, shorter
# than an ordinary write waits (.timeout 5000), so on the base commit these calls work too
( printf "BEGIN IMMEDIATE;\nINSERT INTO memory(key,text,author,updated_at) VALUES('lock','x','x','2026-12-01T00:00:00Z');\n"
  /bin/sleep 2.5
  printf 'COMMIT;\n' ) | "$SQLITE_BIN" -cmd '.timeout 5000' "$(store_db)" >/dev/null 2>&1 &
lock_pid=$!
/bin/sleep 0.5
lk_tid="$(store_task_create lead "" 2 "Under lock" "x" 2>"$WORK/lock.err")"
lk_create_rc=$?
check "under the lock, on version 1: task create works, prints no error" \
  '[ "$lk_create_rc" -eq 0 ] && valid_bead_id "$lk_tid" && [ ! -s "$WORK/lock.err" ]'
check "the upgrade was not done, and this process remembers not to try again" \
  '[ "$(dbq "SELECT schema_version FROM meta;")" = 1 ] && [ -f "$PROJECT_STATE/store.v1.$$" ]'
lk_claim_runs="$(SQLITE_BIN="$WORK/sqlite-count"; : >"$WORK/sqlite-runs"; store_task_claim "$lk_tid" bob 2>>"$WORK/lock.err" && x="$(store_item_json "$lk_tid" 2>>"$WORK/lock.err")" && printf '%s' "$x" >"$WORK/lock-item"; wc -l <"$WORK/sqlite-runs" | tr -d ' ')"
check "claim and item read work, print no error, one sqlite3 run each (no second upgrade try)" \
  '[ "$lk_claim_runs" = 2 ] && [ ! -s "$WORK/lock.err" ] && [ "$("$JQ_BIN" -r "[.status,.assignee]|join(\" \")" "$WORK/lock-item")" = "in_progress bob" ]'
check "the version 1 item has no new keys" '! "$JQ_BIN" -e "has(\"status_since\")" "$WORK/lock-item"'
lk_mid="$(store_msg_create lead human "under lock" "x" "$lk_tid" 2>>"$WORK/lock.err")"
check "a message on version 1 works too, with no error" 'valid_bead_id "$lk_mid" && [ ! -s "$WORK/lock.err" ]'
wait "$lock_pid"
check "after the lock is gone, the next process upgrades and reads the new keys" \
  '[ -n "$(fresh_call "store_item_json $lk_tid" | "$JQ_BIN" -r ".status_since // empty")" ] && [ "$(dbq "SELECT schema_version FROM meta;")" = 3 ]'
check "the stale 'use version 1' flag of this process was removed by the upgrade" '[ ! -e "$PROJECT_STATE/store.v1.$$" ]'
check "nothing written under the lock was lost" \
  '[ "$(dbq "SELECT COUNT(*) FROM task;")" = 2 ] && [ "$(dbq "SELECT COUNT(*) FROM msg;")" = 1 ] && [ "$(dbq "SELECT COUNT(*) FROM memory;")" = 1 ]'

echo "== native: migration of a filled version 1 store loses nothing (point 6)"
V1_OLD="$WORK/old.db"
v1_fixture "$V1_OLD" fill
old_sum="$(/sbin/md5 -q "$V1_OLD")"
new_repo v1-migrate
place_v1 "$V1_OLD"
V1_TABLES="task task_dep msg memory event migrated"
dump_v1() { # <dir> — every table, version 1 columns named one by one, by rowid; and counts
  local t cols
  /bin/mkdir -p "$1"
  for t in $V1_TABLES; do
    eval "cols=\$V1_COLS_$t"
    "$SQLITE_BIN" -cmd '.mode quote' "$(store_db)" "SELECT $cols FROM $t ORDER BY rowid;" >"$1/$t"
  done
  for t in $V1_TABLES meta; do printf '%s %s\n' "$t" "$(dbq "SELECT COUNT(*) FROM $t;")"; done >"$1/counts"
}
dump_v1 "$WORK/dump-before"
unset _STORE_V2_DB
mig_read="$(store_tasks_json "" "")"
dump_v1 "$WORK/dump-after"
check "the lazy path upgraded it: version 2 after one ordinary read" \
  '[ "$(dbq "SELECT schema_version FROM meta;")" = 3 ] && [ "$(printf %s "$mig_read" | "$JQ_BIN" length)" = 5 ]'
for t in $V1_TABLES; do
  check "upgrade: $t identical in its version 1 columns" \
    '[ -s "$WORK/dump-before/$t" ] && cmp -s "$WORK/dump-before/$t" "$WORK/dump-after/$t"'
done
check "upgrade: row counts of every table equal" 'cmp -s "$WORK/dump-before/counts" "$WORK/dump-after/counts"'
check "upgrade: integrity_check ok" '[ "$(dbq "PRAGMA integrity_check;")" = ok ]'
check "upgrade: foreign_key_check prints nothing" '[ -z "$(dbq "PRAGMA foreign_key_check;")" ]'
check "upgrade: status_since is the last version 1 status event, or created_at" \
  '[ "$(dbq "SELECT group_concat(status_since, char(32)) FROM (SELECT status_since FROM task ORDER BY id);")" = "2026-11-01T10:00:00Z 2026-11-02T09:00:00Z 2026-11-03T09:00:00Z 2026-11-04T09:00:00Z 2026-11-05T09:00:00Z" ]'
check "upgrade: no status events were invented for old tasks" '[ "$(dbq "SELECT COUNT(*) FROM event WHERE kind='"'"'status'"'"';")" = 0 ]'
check "upgrade: old messages read with an empty task_id" \
  '[ "$(store_item_json m2 | "$JQ_BIN" -r "[.task_id,.reply_to]|join(\",\")")" = ",m1" ]'
check "upgrade: a new task gets the next id" '[ "$(store_task_create lead "" 2 next x)" = t6 ]'
check "upgrade: the original old.db is byte for byte unchanged" '[ "$(/sbin/md5 -q "$V1_OLD")" = "$old_sum" ]'
# version 1.27.0's own statements, with their column lists, on the upgraded file
dbq "INSERT INTO task(title,description,status,priority,assignee,created_by,created_at,updated_at) VALUES('from 1.27','x','open',2,'','lead','2026-12-01T10:00:00Z','2026-12-01T10:00:00Z');" >/dev/null
old_tid="t$(dbq "SELECT MAX(id) FROM task;")"
dbq "UPDATE task SET status='in_progress', assignee='bob', updated_at='2026-12-01T11:00:00Z' WHERE id=${old_tid#t};" >/dev/null
dbq "INSERT INTO msg(sender,recipient,subject,body,status,reply_to,created_at,updated_at) VALUES('bob','lead','old send','x','open',NULL,'2026-12-01T11:00:00Z','2026-12-01T11:00:00Z');" >/dev/null
check "1.27.0 inserts and updates still work: the triggers record them" \
  '[ "$(status_trail "$old_tid")" = ">open open>in_progress " ] && [ "$(db_since "$old_tid")" = 2026-12-01T11:00:00Z ]'
check "1.27.0 message insert still works: task_id empty" \
  '[ "$(store_inbox_json lead | "$JQ_BIN" -r ".[] | select(.title==\"old send\") | .task_id")" = "" ]'

echo "== native: Beads-to-native migration gets status events (point 4)"
new_repo migrate-triggers
store_set_kind beads
mig_stub() { # stands in for bd: an in_progress task, an open task, a message to the human, one to lead
  case "$1" in
    list) if [ "$3" = task ]; then printf '[{"id":"fx-1","status":"in_progress"},{"id":"fx-2","status":"open"}]'; else printf '[{"id":"fx-3"},{"id":"fx-4"}]'; fi ;;
    show)
      case "$2" in
        fx-1) printf '[{"id":"fx-1","title":"Was in progress","description":"d","assignee":"bob","priority":1,"created_by":"lead","status":"in_progress","notes":"","updated_at":"2026-11-20T08:00:00.123456+02:00"}]' ;;
        fx-2) printf '[{"id":"fx-2","title":"Was open","description":"d","assignee":"","priority":2,"created_by":"lead","status":"open","notes":""}]' ;;
        fx-3) printf '[{"id":"fx-3","title":"Old question","description":"q","assignee":"human","created_by":"lead"}]' ;;
        fx-4) printf '[{"id":"fx-4","title":"Old note","description":"n","assignee":"lead","created_by":"bob"}]' ;;
        *) return 1 ;;
      esac ;;
    dep) printf '[]' ;;
    memories) printf '{}' ;;
    *) return 1 ;;
  esac
}
( _store_bd() { mig_stub "$@"; }; BD_BIN=/usr/bin/true; _store_cmd_migrate ) >/dev/null 2>&1
mig_ip="$(store_tasks_json "" "" | "$JQ_BIN" -r '.[] | select(.title=="Was in progress") | .id')"
mig_op="$(store_tasks_json "" "" | "$JQ_BIN" -r '.[] | select(.title=="Was open") | .id')"
check "migrate: the in_progress task has status events open, then in_progress" \
  '[ -n "$mig_ip" ] && [ "$(status_trail "$mig_ip")" = ">open open>in_progress " ]'
check "migrate: its status_since is Beads' updated_at, in UTC (review 5)" \
  '[ "$(db_since "$mig_ip")" = 2026-11-20T06:00:00Z ]'
check "migrate: the open task has one status event" '[ -n "$mig_op" ] && [ "$(status_trail "$mig_op")" = ">open " ]'
check "migrate: with no updated_at from Beads, status_since is the migration time" \
  '[ -n "$(db_since "$mig_op")" ] && [ "$(db_since "$mig_op")" = "$(last_status_at "$mig_op")" ]'
check "migrate: both messages arrived, and the one to the human wrote no msg_human event (review 2)" \
  '[ "$(dbq "SELECT COUNT(*) FROM msg;")" = 2 ] && [ "$(store_inbox_json human | "$JQ_BIN" "[.[]|select(.title==\"Old question\")]|length")" = 1 ] && [ "$(n_human)" = 0 ]'

echo "== native: the human is recognised as the rest of wolfmux does (review 4)"
new_native_repo human-name
WOLFMUX_HUMAN="not valid!" store_msg_create lead human "to the human" "x" >/dev/null
check "an invalid WOLFMUX_HUMAN falls back to human, as lib/inbox.sh does" '[ "$(n_human)" = 1 ]'
( WOLFMUX_HUMAN="Boss.1"; store_msg_create lead Boss.1 "to Boss.1" "x" >/dev/null )
check "a valid WOLFMUX_HUMAN with capitals and a dot is used as it is" '[ "$(n_human)" = 2 ]'

# ============================================================================
# schema 3 (docs/superpowers/plans/2026-12-05-schema-3-contract.md)
# ============================================================================
rc_of() { "$@" >/dev/null 2>&1; echo $?; }
out_of() { "$@" 2>/dev/null; }
tf() { store_item_json "$1" | "$JQ_BIN" -c ".$2"; } # a task or message field, as JSON
n_kind() { dbq "SELECT COUNT(*) FROM event WHERE kind='$1';"; }
last_detail() { dbq "SELECT detail FROM event WHERE kind='$1' ORDER BY rowid DESC LIMIT 1;"; }
ISO_PAST="2000-01-01T00:00:00Z"
ISO_FUTURE="2999-01-01T00:00:00Z"

echo "== schema 3: a new store"
new_native_repo s3-new
check "version 3, v3_since set, six triggers" \
  '[ "$(dbq "SELECT schema_version FROM meta;")" = 3 ] && [ -n "$(dbq "SELECT v3_since FROM meta;")" ] && [ "$(dbq "SELECT COUNT(*) FROM sqlite_master WHERE type='"'"'trigger'"'"';")" = 6 ]'
s3_tid="$(store_task_create lead bob 2 "Plain" "x")"
check "a plain task item has every new key with its empty default (section 9)" \
  '[ "$(store_item_json "$s3_tid" | "$JQ_BIN" -c "[.done_when,.checks,.evidence,.authority,.review_within,.rounds_max,.rounds,.budget_tokens,.parent,.reported_sha,.reported_at,.accepted_by,.accepted_at,.accept_override,.stop_blocks,.last_verify]")" = "[[],[],\"\",\"act\",null,3,0,null,\"\",\"\",\"\",\"\",\"\",\"\",0,null]" ]'
s3_mid="$(store_msg_create lead bob "Plain" "x")"
check "a plain message item has ask: null" '[ "$(tf "$s3_mid" ask)" = null ]'
check "schema 2 keys stay" '[ -n "$(item_field "$s3_tid" status_since)" ] && [ "$(tf "$s3_mid" task_id)" = "\"\"" ]'

echo "== schema 3: upgrade of a filled version 2 store loses nothing"
V2_SQL="
BEGIN IMMEDIATE;
ALTER TABLE task ADD COLUMN status_since TEXT NOT NULL DEFAULT '';
ALTER TABLE msg ADD COLUMN task_id INTEGER;
ALTER TABLE meta ADD COLUMN measured_since TEXT NOT NULL DEFAULT '';
UPDATE task SET status_since=COALESCE((SELECT MAX(at) FROM event WHERE ref='t'||task.id AND kind IN ('task_claim','task_status','task_close')), created_at);
CREATE TRIGGER trg_task_new AFTER INSERT ON task BEGIN
  UPDATE task SET status_since=NEW.created_at WHERE id=NEW.id;
  INSERT INTO event(at,actor,kind,ref,detail) VALUES(NEW.created_at,'','status','t'||NEW.id,json_object('from','','to',NEW.status,'assignee',NEW.assignee));
END;
CREATE TRIGGER trg_task_status AFTER UPDATE OF status ON task WHEN OLD.status<>NEW.status BEGIN
  UPDATE task SET status_since=NEW.updated_at WHERE id=NEW.id;
  INSERT INTO event(at,actor,kind,ref,detail) VALUES(NEW.updated_at,'','status','t'||NEW.id,json_object('from',OLD.status,'to',NEW.status,'assignee',NEW.assignee));
END;
CREATE INDEX idx_event_kind_ref ON event(kind, ref);
UPDATE meta SET schema_version=2, measured_since=strftime('%Y-%m-%dT%H:%M:%SZ','now');
COMMIT;
"
v2_fixture() { # <path> — the filled version 1 fixture upgraded with the schema 2 SQL of 18872c5
  v1_fixture "$1" fill
  printf '%s\n' "$V2_SQL" | "$SQLITE_BIN" "$1" >/dev/null
  "$SQLITE_BIN" "$1" "INSERT INTO msg(sender,recipient,subject,body,status,reply_to,created_at,updated_at,task_id) VALUES('bob','lead','v2 msg','x','open',NULL,'2026-11-20T10:00:00Z','2026-11-20T10:00:00Z',1); UPDATE task SET status='blocked', updated_at='2026-11-21T10:00:00Z' WHERE id=2;" >/dev/null
  "$SQLITE_BIN" "$1" 'PRAGMA wal_checkpoint(TRUNCATE);' >/dev/null
}
V2_OLD="$WORK/v2-old.db"
v2_fixture "$V2_OLD"
v2_sum="$(/sbin/md5 -q "$V2_OLD")"
V2_COLS_task="$V1_COLS_task,status_since"
V2_COLS_msg="$V1_COLS_msg,task_id"
dump_v2() { # <dir>
  local t cols
  /bin/mkdir -p "$1"
  for t in $V1_TABLES; do
    eval "cols=\${V2_COLS_$t:-\$V1_COLS_$t}"
    "$SQLITE_BIN" -cmd '.mode quote' "$(store_db)" "SELECT $cols FROM $t ORDER BY rowid;" >"$1/$t"
  done
  "$SQLITE_BIN" -cmd '.mode quote' "$(store_db)" "SELECT schema_version<>0, measured_since FROM meta;" >"$1/meta"
  for t in $V1_TABLES meta; do printf '%s %s\n' "$t" "$(dbq "SELECT COUNT(*) FROM $t;")"; done >"$1/counts"
}
new_repo v2-migrate
place_v1 "$V2_OLD"
check "the fixture is version 2" '[ "$(dbq "SELECT schema_version FROM meta;")" = 2 ]'
dump_v2 "$WORK/v2-before"
v2_read="$(store_tasks_json "" "")"
dump_v2 "$WORK/v2-after"
check "one ordinary read upgraded it to version 3, six triggers" \
  '[ "$(dbq "SELECT schema_version FROM meta;")" = 3 ] && [ "$(printf %s "$v2_read" | "$JQ_BIN" length)" = 5 ] && [ "$(dbq "SELECT COUNT(*) FROM sqlite_master WHERE type='"'"'trigger'"'"';")" = 6 ]'
for t in $V1_TABLES meta; do
  check "2 to 3: $t identical in its version 2 columns" 'cmp -s "$WORK/v2-before/$t" "$WORK/v2-after/$t"'
done
check "2 to 3: row counts equal" 'cmp -s "$WORK/v2-before/counts" "$WORK/v2-after/counts"'
check "2 to 3: integrity and foreign keys ok" '[ "$(dbq "PRAGMA integrity_check;")" = ok ] && [ -z "$(dbq "PRAGMA foreign_key_check;")" ]'
check "2 to 3: old tasks read with the defaults of section 9" \
  '[ "$(store_item_json t2 | "$JQ_BIN" -c "[.status,.checks,.authority,.rounds_max,.last_verify]")" = "[\"blocked\",[],\"act\",3,null]" ]'
check "2 to 3: the original file is unchanged" '[ "$(/sbin/md5 -q "$V2_OLD")" = "$v2_sum" ]'

echo "== schema 3: version 1 goes to 3 in one transaction"
new_repo v1-to-3
place_v1 "$V1_OLD"
printf '#!/bin/bash\nprintf "%%s\\n" "$*" >>"%s"\nexec /usr/bin/sqlite3 "$@"\n' "$WORK/s3-upruns" >"$WORK/sqlite-log3"
/bin/chmod +x "$WORK/sqlite-log3"
: >"$WORK/s3-upruns"
SQLITE_BIN="$WORK/sqlite-log3" store_tasks_json "" "" >/dev/null 2>&1
check "1 to 3: version 3 after one read, never seen at version 2 by another reader" \
  '[ "$(dbq "SELECT schema_version FROM meta;")" = 3 ] && [ -n "$(dbq "SELECT measured_since FROM meta;")" ] && [ -n "$(dbq "SELECT v3_since FROM meta;")" ]'

echo "== schema 3: several processes upgrade one version 2 file at once"
v2_race() { # <n>
  new_repo "v2-race-$1"
  place_v1 "$V2_OLD"
  local i=1 pids="" err="$WORK/v2-race-$1.err"
  : >"$err"
  while [ "$i" -le "$1" ]; do
    ( [ "$(fresh_call 'store_tasks_json "" ""' 2>>"$err" | "$JQ_BIN" length)" = 5 ] || echo "read failed" >>"$err" ) &
    pids="$pids $!"
    i=$((i + 1))
  done
  wait $pids
  check "$1 processes upgrading a version 2 file at once: no error, version 3, six triggers, one v3 table set" \
    '[ ! -s "$err" ] && [ "$(dbq "SELECT schema_version FROM meta;")" = 3 ] && [ "$(dbq "SELECT COUNT(*) FROM sqlite_master WHERE type='"'"'trigger'"'"';")" = 6 ] && [ "$(dbq "SELECT COUNT(*) FROM sqlite_master WHERE name IN ('"'"'ask'"'"','"'"'clock'"'"','"'"'check_run'"'"');")" = 3 ] && [ "$(dbq "PRAGMA integrity_check;")" = ok ]'
}
v2_race 2
v2_race 5

echo "== schema 3: a version 2 file under a lock falls back to the version 2 form (and lead m29)"
new_repo lock-v2
place_v1 "$V2_OLD"
( printf "BEGIN IMMEDIATE;\nINSERT INTO memory(key,text,author,updated_at) VALUES('lock','x','x','2026-12-01T00:00:00Z');\n"
  /bin/sleep 2.5
  printf 'COMMIT;\n' ) | "$SQLITE_BIN" -cmd '.timeout 5000' "$(store_db)" >/dev/null 2>&1 &
lock2_pid=$!
/bin/sleep 0.5
lk2_item="$(store_item_json t1 2>"$WORK/lock2.err")"
check "under the lock: a read works with the version 2 keys only, no error" \
  '[ ! -s "$WORK/lock2.err" ] && printf %s "$lk2_item" | "$JQ_BIN" -e "has(\"status_since\") and (has(\"checks\")|not)"'
check "this process remembers the version 2 form (flag store.v2.\$\$)" '[ -f "$PROJECT_STATE/store.v2.$$" ]'
check "a schema 3 function says it needs schema 3 and fails (1), writes nothing" \
  '[ "$(rc_of store_task_review t1 bob abcdef1)" = 1 ] && store_task_review t1 bob abcdef1 2>&1 | grep -q "schema 3"'
wait "$lock2_pid"
check "after the lock, a new process upgrades to 3" \
  '[ "$(fresh_call "store_item_json t1" | "$JQ_BIN" -c .checks)" = "[]" ] && [ "$(dbq "SELECT schema_version FROM meta;")" = 3 ]'

new_repo flag-age
place_v1 "$V2_OLD"
store_tasks_json "" "" >/dev/null
: >"$PROJECT_STATE/store.v1.$$"
/usr/bin/touch -t 202001010000 "$PROJECT_STATE/store.v1.$$"
check "a flag older than a minute is not trusted (PID reuse): the version 3 keys come back" \
  '[ "$(fresh_call "store_item_json t1" | "$JQ_BIN" -c .checks)" = "[]" ] && [ "$(store_item_json t1 | "$JQ_BIN" -c .checks)" = "[]" ]'
: >"$PROJECT_STATE/store.v2.4242424"
/usr/bin/touch -t 202001010000 "$PROJECT_STATE/store.v2.4242424"
: >"$PROJECT_STATE/store.v1.4343434"
store_native_ensure
check "store_native_ensure removes flags older than a day and keeps fresh ones of other processes" \
  '[ ! -e "$PROJECT_STATE/store.v2.4242424" ] && [ -e "$PROJECT_STATE/store.v1.4343434" ]'
/bin/rm -f "$PROJECT_STATE/store.v1.4343434" "$PROJECT_STATE/store.v1.$$"

new_repo ro-state
place_v1 "$V2_OLD"
( printf "BEGIN IMMEDIATE;\nINSERT INTO memory(key,text,author,updated_at) VALUES('lock','x','x','2026-12-01T00:00:00Z');\n"
  /bin/sleep 4
  printf 'COMMIT;\n' ) | "$SQLITE_BIN" -cmd '.timeout 5000' "$(store_db)" >/dev/null 2>&1 &
lock3_pid=$!
/bin/sleep 0.5
/bin/chmod a-w "$PROJECT_STATE"
ro_runs="$(SQLITE_BIN="$WORK/sqlite-count"; : >"$WORK/sqlite-runs"; store_tasks_json "" "" >/dev/null 2>&1; : >"$WORK/sqlite-runs"; store_tasks_json "" "" >/dev/null 2>&1; store_tasks_json "" "" >/dev/null 2>&1; wc -l <"$WORK/sqlite-runs" | tr -d ' ')"
/bin/chmod u+w "$PROJECT_STATE"
check "a state folder where no flag can be written: later calls of the same shell make one sqlite3 run each, no upgrade retry" \
  '[ "$ro_runs" = 2 ]'
wait "$lock3_pid"

echo "== schema 3: contract"
new_native_repo s3-contract
c_t="$(store_task_create lead bob 2 "Contract" "x")"
check "contract_set by the assignee: 4, nothing changes" \
  '[ "$(rc_of store_task_contract_set "$c_t" bob "{\"checks\":[\"true\"]}")" = 4 ] && [ "$(tf "$c_t" checks)" = "[]" ]'
check "contract_set with an empty actor: 2" '[ "$(rc_of store_task_contract_set "$c_t" "" "{\"checks\":[\"true\"]}")" = 2 ]'
for bad in '{"nope":1}' '[]' '{"done_when":"x"}' '{"done_when":[""]}' '{"checks":[1]}' '{"authority":"boss"}' \
  '{"review_within":0}' '{"review_within":1.5}' '{"rounds_max":21}' '{"budget_tokens":999}' '{"parent":"x12"}' \
  '{"parent":"t999"}' "{\"parent\":\"$c_t\"}" '{"evidence":5}' 'not json'; do
  check "contract_set refuses $bad with 2" '[ "$(rc_of store_task_contract_set "$c_t" lead "$bad")" = 2 ]'
done
check "contract_set by the lead sets only the keys given; contract_by and the event are written" \
  'store_task_contract_set "$c_t" lead "{\"done_when\":[\"it works\"],\"checks\":[\"true\",\"test -d .\"],\"review_within\":30,\"budget_tokens\":50000,\"parent\":\"shop:t4\"}" && [ "$(store_item_json "$c_t" | "$JQ_BIN" -c "[.done_when,.checks,.authority,.review_within,.rounds_max,.budget_tokens,.parent]")" = "[[\"it works\"],[\"true\",\"test -d .\"],\"act\",30,3,50000,\"shop:t4\"]" ] && [ "$(store_task_contract_json "$c_t" | "$JQ_BIN" -r .contract_by)" = lead ] && [ "$(last_detail contract_set)" = "{\"keys\":[\"budget_tokens\",\"checks\",\"done_when\",\"parent\",\"review_within\"]}" ]'
check "review_within and budget_tokens can be set back to null" \
  'store_task_contract_set "$c_t" lead "{\"review_within\":null,\"budget_tokens\":null}" && [ "$(tf "$c_t" review_within)" = null ] && [ "$(tf "$c_t" budget_tokens)" = null ] && [ "$(tf "$c_t" checks)" = "[\"true\",\"test -d .\"]" ]'
check "the trigger refuses a contract change written as the assignee, even without the function" \
  '! dbq "UPDATE task SET checks='"'"'[]'"'"', contract_by='"'"'bob'"'"' WHERE id=${c_t#t};" && [ "$(tf "$c_t" checks)" = "[\"true\",\"test -d .\"]" ]'
check "the trigger refuses a contract change with no actor" \
  '! dbq "UPDATE task SET evidence='"'"'x'"'"', contract_by='"'"''"'"' WHERE id=${c_t#t};"'
c_kid="$(store_task_create lead carol 2 "Child" "x" "{\"parent\":\"$c_t\",\"checks\":[\"true\"]}")"
check "task_create with a contract: one transaction, contract written, contract_set event" \
  'valid_bead_id "$c_kid" && [ "$(tf "$c_kid" parent)" = "\"$c_t\"" ] && [ "$(dbq "SELECT COUNT(*) FROM event WHERE kind='"'"'contract_set'"'"' AND ref='"'"'$c_kid'"'"';")" = 1 ]'
check "task_children_json lists it" '[ "$(store_task_children_json "$c_t" | "$JQ_BIN" -r ".[].id")" = "$c_kid" ]'
check "a parent that is a descendant is refused (2)" '[ "$(rc_of store_task_contract_set "$c_t" lead "{\"parent\":\"$c_kid\"}")" = 2 ]'
check "task_create with a contract and creator = assignee: 4, no task" \
  'n0="$(dbq "SELECT COUNT(*) FROM task;")"; [ "$(rc_of store_task_create bob bob 2 "Mine" "x" "{\"checks\":[\"true\"]}")" = 4 ] && [ "$(dbq "SELECT COUNT(*) FROM task;")" = "$n0" ]'
check "task_create with a bad contract: 2, no task" \
  'n0="$(dbq "SELECT COUNT(*) FROM task;")"; [ "$(rc_of store_task_create lead bob 2 "Bad" "x" "{\"rounds_max\":0}")" = 2 ] && [ "$(dbq "SELECT COUNT(*) FROM task;")" = "$n0" ]'
check "rounds cannot be set through the contract" '[ "$(rc_of store_task_contract_set "$c_t" lead "{\"rounds\":2}")" = 2 ]'

echo "== schema 3: review, verify, accept, reopen"
check "review of an open task: 5" '[ "$(rc_of store_task_review "$c_t" bob abcdef1)" = 5 ]'
store_task_claim "$c_t" bob
check "review by someone else: 4" '[ "$(rc_of store_task_review "$c_t" lead abcdef1)" = 4 ]'
check "review with a bad sha: 2" '[ "$(rc_of store_task_review "$c_t" bob xyz)" = 2 ] && [ "$(rc_of store_task_review "$c_t" bob abc)" = 2 ]'
check "review by the assignee: status review, reported_sha, event" \
  'store_task_review "$c_t" bob abcdef1 && [ "$(item_field "$c_t" status)" = review ] && [ "$(item_field "$c_t" reported_sha)" = abcdef1 ] && [ "$(last_detail task_review)" = "{\"sha\":\"abcdef1\"}" ]'
check "the status trail has review" '[ "$(status_trail "$c_t")" = ">open open>in_progress in_progress>review " ]'
check "contract_set in review: 5" '[ "$(rc_of store_task_contract_set "$c_t" lead "{\"evidence\":\"x\"}")" = 5 ]'
check "store_task_status on a task in review: 5, still review" '[ "$(rc_of store_task_status "$c_t" open)" = 5 ] && [ "$(item_field "$c_t" status)" = review ]'
check "store_task_status to review is refused" '[ "$(rc_of store_task_status "$s3_tid" review)" != 0 ]'
check "claim of a task in review claims nothing" '! store_task_claim "$c_t" bob && [ "$(item_field "$c_t" status)" = review ]'
check "inbox lists stay as they were: a review task is not in the worker's inbox" \
  '[ "$(store_inbox_json bob | "$JQ_BIN" "[.[]|select(.id==\"$c_t\")]|length")" = 0 ] && [ "$(store_tasks_json "" review | "$JQ_BIN" -r ".[].id")" = "$c_t" ]'
check "accept by the assignee: 4" '[ "$(rc_of store_task_accept "$c_t" bob)" = 4 ]'
check "accept with checks and no verify: 6" '[ "$(rc_of store_task_accept "$c_t" lead)" = 6 ] && [ "$(item_field "$c_t" status)" = review ]'
ok_res='[{"cmd":"true","exit":0,"secs":1,"tail":""},{"cmd":"test -d .","exit":0,"secs":0,"tail":"ok"}]'
bad_res='[{"cmd":"true","exit":0,"secs":1,"tail":""},{"cmd":"test -d .","exit":1,"secs":0,"tail":"no"}]'
check "a verify by the assignee: 4" '[ "$(rc_of store_check_record "$c_t" bob verify abcdef1 1 "$ok_res")" = 4 ]'
check "a done run by the assignee is fine" '[ "$(out_of store_check_record "$c_t" bob done abcdef1 1 "$ok_res" | cut -c1)" = v ]'
check "check_record: passed that disagrees with results: 2" '[ "$(rc_of store_check_record "$c_t" lead verify abcdef1 1 "$bad_res")" = 2 ]'
check "check_record: empty results, bad kind, bad sha, bad passed: 2" \
  '[ "$(rc_of store_check_record "$c_t" lead verify abcdef1 1 "[]")" = 2 ] && [ "$(rc_of store_check_record "$c_t" lead judge abcdef1 1 "$ok_res")" = 2 ] && [ "$(rc_of store_check_record "$c_t" lead verify zz 1 "$ok_res")" = 2 ] && [ "$(rc_of store_check_record "$c_t" lead verify abcdef1 yes "$ok_res")" = 2 ]'
big_res="$("$JQ_BIN" -cn '[{"cmd":"x","exit":0,"secs":0,"tail":("y"*70000)}]')"
check "check_record: results over 65536 bytes: 2" '[ "$(rc_of store_check_record "$c_t" lead verify abcdef1 1 "$big_res")" = 2 ]'
v_fail="$(store_check_record "$c_t" lead verify abcdef1 0 "$bad_res")"
check "a failed verify: v id, accept still 6, last_verify shows it" \
  '[ "$(rc_of store_task_accept "$c_t" lead)" = 6 ] && [ "$(store_item_json "$c_t" | "$JQ_BIN" -c "[.last_verify.id,.last_verify.passed]")" = "[\"$v_fail\",false]" ]'
store_check_record "$c_t" checker verify 1234567 1 "$ok_res" >/dev/null
check "a passing verify on another commit: still 6" '[ "$(rc_of store_task_accept "$c_t" lead)" = 6 ]'
check "reopen with no reason: 2" '[ "$(rc_of store_task_reopen "$c_t" lead "")" = 2 ]'
check "reopen from review: in_progress, rounds 1, prints 1, event" \
  '[ "$(store_task_reopen "$c_t" lead "tests fail")" = 1 ] && [ "$(item_field "$c_t" status)" = in_progress ] && [ "$(last_detail task_reopen)" = "{\"round\":1,\"why\":\"tests fail\"}" ]'
check "reopen of an in_progress task: 5" '[ "$(rc_of store_task_reopen "$c_t" lead "x")" = 5 ]'

# t691: unblock is one transaction: status, note, event and messages, or nothing
u_t="$(store_task_create lead fe.dev 2 "Unblock me" "")"
u_mark() { dbq "SELECT MAX(rowid) FROM event WHERE kind='status' AND ref='$1' AND json_extract(detail,'\$.to')='blocked';"; }
u_state() { dbq "SELECT status||'|'||notes||'|'||updated_at FROM task WHERE id=${1#t}; SELECT COUNT(*) FROM msg; SELECT COUNT(*) FROM event;"; }
check "unblock: a task that is not blocked: 5, nothing changes" \
  'a="$(u_state "$u_t")"; [ "$(rc_of store_task_unblock "$u_t" human x)" = 5 ] && [ "$(u_state "$u_t")" = "$a" ]'
check "unblock: no such task: 1; no actor, a bad mark, a bad via: 2" \
  '[ "$(rc_of store_task_unblock t99999 human x)" = 1 ] && [ "$(rc_of store_task_unblock "$u_t" "" x)" = 2 ] && [ "$(rc_of store_task_unblock "$u_t" human x "1 OR 1")" = 2 ] && [ "$(rc_of store_task_unblock "$u_t" human x "" web)" = 2 ]'
store_task_status "$u_t" blocked
u_m1="$(u_mark "$u_t")"
store_task_status "$u_t" in_progress
store_task_status "$u_t" blocked
u_m2="$(u_mark "$u_t")"
check "unblock: blocked again since the mark, within the same second: 6, nothing changes" \
  '[ "$u_m1" != "$u_m2" ] && a="$(u_state "$u_t")" && [ "$(rc_of store_task_unblock "$u_t" human x "$u_m1")" = 6 ] && [ "$(u_state "$u_t")" = "$a" ]'
dbq "CREATE TRIGGER u_fail BEFORE INSERT ON msg BEGIN SELECT RAISE(ABORT,'no message today'); END;"
check "unblock: the message cannot be stored: 1, and the task is still blocked, with no note and no event" \
  'a="$(u_state "$u_t")"; [ "$(rc_of store_task_unblock "$u_t" human x "$u_m2")" = 1 ] && [ "$(u_state "$u_t")" = "$a" ] && [ "$(item_field "$u_t" status)" = blocked ]'
dbq "DROP TRIGGER u_fail;"
u_why="$(printf -- '-it'\''s "$(touch x)" `id`\nsecond; DROP TABLE task;')"
u_out="$(store_task_unblock "$u_t" human "$u_why" "$u_m2" map)"
check "unblock as the human: the assignee and the lead of its own team are told, the reason word for word" \
  '[ "$(item_field "$u_t" status)" = in_progress ] && [ "$(printf "%s\n" "$u_out" | cut -d" " -f2 | tr "\n" " ")" = "fe.dev fe.lead " ] && [ "$(dbq "SELECT COUNT(*) FROM msg WHERE sender='"'human'"' AND task_id=${u_t#t} AND subject='"'Unblocked: Unblock me'"';")" = 2 ] && [ "$(dbq "SELECT body FROM msg ORDER BY id DESC LIMIT 1;")" = "$u_why" ]'
check "unblock: the event names actor, reason and via" \
  '[ "$(last_detail task_unblock | "$JQ_BIN" -r .why)" = "$u_why" ] && [ "$(last_detail task_unblock | "$JQ_BIN" -r .via)" = map ] && [ "$(dbq "SELECT actor FROM event WHERE kind='"'task_unblock'"' ORDER BY rowid DESC LIMIT 1;")" = human ]'
check "unblock: a second run: 5" '[ "$(rc_of store_task_unblock "$u_t" human x "$u_m2")" = 5 ]'
u_told() { # <assignee> <actor> — who gets a message
  local t
  t="$(store_task_create lead "$1" 2 "Told" "")"
  store_task_status "$t" blocked
  store_task_unblock "$t" "$2" "" | cut -d" " -f2 | tr "\n" " "
}
check "unblock: who is told: never the actor, the lead once, nobody for a task with no assignee" \
  '[ "$(u_told dev human)" = "dev lead " ] && [ "$(u_told lead human)" = "lead " ] && [ "$(u_told fe.lead human)" = "fe.lead " ] && [ "$(u_told dev dev)" = "lead " ] && [ "$(u_told fe.dev fe.lead)" = "fe.dev " ] && [ "$(u_told lead lead)" = "" ] && [ "$(u_told "" human)" = "" ]'
store_task_review "$c_t" bob abcdef2
v_ok="$(store_check_record "$c_t" checker verify abcdef2 1 "$ok_res")"
check "a passing verify on the reported commit: accept closes it, records who" \
  'store_task_accept "$c_t" lead && [ "$(store_item_json "$c_t" | "$JQ_BIN" -c "[.status,.accepted_by,.accept_override]")" = "[\"closed\",\"lead\",\"\"]" ] && [ "$(last_detail task_accept)" = "{\"sha\":\"abcdef2\",\"verify\":\"$v_ok\",\"override\":\"\"}" ]'
check "task_checks_json: every run, newest first" \
  '[ "$(store_task_checks_json "$c_t" | "$JQ_BIN" -r "[.[].kind]|join(\",\")")" = "verify,verify,verify,done" ] && [ "$(store_task_checks_json "$c_t" | "$JQ_BIN" -r ".[0].id")" = "$v_ok" ]'
check "check_run events carry id, kind, sha, passed, counts" \
  '[ "$(last_detail check_run)" = "{\"id\":\"$v_ok\",\"kind\":\"verify\",\"sha\":\"abcdef2\",\"passed\":true,\"n\":2,\"failed\":0}" ]'
check "reopen of a closed task: in_progress, rounds 2, accepted fields cleared" \
  '[ "$(store_task_reopen "$c_t" lead "again")" = 2 ] && [ "$(store_item_json "$c_t" | "$JQ_BIN" -c "[.status,.accepted_by,.accepted_at]")" = "[\"in_progress\",\"\",\"\"]" ]'
store_task_review "$c_t" bob abcdef3
store_task_reopen "$c_t" lead "third" >/dev/null
store_task_review "$c_t" bob abcdef4
check "reopen at rounds_max: 7, nothing changes" '[ "$(rc_of store_task_reopen "$c_t" lead "fourth")" = 7 ] && [ "$(item_field "$c_t" status)" = review ] && [ "$(item_field "$c_t" rounds)" = 3 ]'
check "rounds_max_set by the assignee: 4; with no reason: 2" \
  '[ "$(rc_of store_task_rounds_max_set "$c_t" bob 5 "x")" = 4 ] && [ "$(rc_of store_task_rounds_max_set "$c_t" lead 5 "")" = 2 ] && [ "$(rc_of store_task_rounds_max_set "$c_t" lead 0 "x")" = 2 ]'
check "rounds_max_set by the lead in review: raised, event, reopen works again" \
  'store_task_rounds_max_set "$c_t" lead 5 "one more try" && [ "$(last_detail rounds_max_set)" = "{\"from\":3,\"to\":5,\"why\":\"one more try\"}" ] && [ "$(store_task_reopen "$c_t" lead "fourth")" = 4 ]'
store_task_review "$c_t" bob abcdef5
check "accept with an override: closed without verify, reason kept" \
  'store_task_accept "$c_t" lead "checked by hand" && [ "$(item_field "$c_t" accept_override)" = "checked by hand" ] && [ "$(item_field "$c_t" status)" = closed ]'
check "rounds_max_set on a closed task: 5" '[ "$(rc_of store_task_rounds_max_set "$c_t" lead 9 "x")" = 5 ]'
e_t="$(store_task_create lead bob 2 "Evidence only" "x" "{\"evidence\":\"a screenshot\"}")"
store_task_claim "$e_t" bob; store_task_review "$e_t" bob 0abcdef
check "a task with evidence and no checks: accept needs no verify" 'store_task_accept "$e_t" lead && [ "$(item_field "$e_t" status)" = closed ]'
check "close (the lead's path) from review: refused with 8 (t53 #8); after a reopen it closes" \
  'x_t="$(store_task_create lead bob 2 "X" "x")" && store_task_claim "$x_t" bob && store_task_review "$x_t" bob abcdef1 &&
   [ "$(rc_of store_task_close "$x_t" "cancelled" "" lead force)" = 8 ] && [ "$(item_field "$x_t" status)" = review ] &&
   store_task_reopen "$x_t" lead "cancel" >/dev/null && store_task_close "$x_t" "cancelled" "" lead force && [ "$(item_field "$x_t" status)" = closed ]'

echo "== schema 3: stop gate"
g_t="$(store_task_create lead bob 2 "Gate" "x")"
check "stop_block on an open task: 5; by another: 4" \
  '[ "$(rc_of store_task_stop_block "$g_t" bob)" = 5 ] && store_task_claim "$g_t" bob && [ "$(rc_of store_task_stop_block "$g_t" carol)" = 4 ]'
check "stop_block counts 1, 2 with events" \
  '[ "$(store_task_stop_block "$g_t" bob)" = 1 ] && [ "$(store_task_stop_block "$g_t" bob)" = 2 ] && [ "$(last_detail stop_block)" = "{\"count\":2}" ] && [ "$(item_field "$g_t" stop_blocks)" = 2 ]'
check "stop_reset sets 0" 'store_task_stop_reset "$g_t" && [ "$(item_field "$g_t" stop_blocks)" = 0 ]'
store_task_stop_block "$g_t" bob >/dev/null
store_task_status "$g_t" blocked
check "a status change resets the count" '[ "$(item_field "$g_t" stop_blocks)" = 0 ]'

echo "== schema 3: questions"
q_t="$(store_task_create lead bob 2 "Ask about" "x")"
check "ask_create refuses: propose without default, human with default, within 0, missing task, empty question" \
  '[ "$(rc_of store_ask_create bob lead "Q?" propose "" 30)" = 2 ] && [ "$(rc_of store_ask_create bob lead "Q?" human "d" "")" = 2 ] && [ "$(rc_of store_ask_create bob lead "Q?" propose d 0)" = 2 ] && [ "$(rc_of store_ask_create bob lead "Q?" propose d 30 t999)" = 2 ] && [ "$(rc_of store_ask_create bob lead "" propose d 30)" = 2 ] && [ "$(rc_of store_ask_create bob lead "Q?" boss d 30)" = 2 ]'
q1="$(store_ask_create bob lead "$(printf 'Merge into dev?\nmore')" propose "I merge at 5" 30 "$q_t")"
check "ask_create: a message to the recipient with ask open, due_at, task link, event" \
  'valid_bead_id "$q1" && [ "$(store_item_json "$q1" | "$JQ_BIN" -c "[.title,.task_id,.ask.tier,.ask.state,.ask.default,.ask.within,.ask.task,(.ask.due_at|length)]")" = "[\"Merge into dev?\",\"$q_t\",\"propose\",\"open\",\"I merge at 5\",30,\"$q_t\",20]" ] && [ "$(store_inbox_json lead | "$JQ_BIN" "[.[]|select(.id==\"$q1\")]|length")" = 1 ] && [ "$(last_detail ask_create | "$JQ_BIN" -r .tier)" = propose ]'
store_msg_create carol bob "not the answer" "x" "$q1" >/dev/null
check "a reply from someone else does not answer it" '[ "$(tf "$q1" ask.state)" = "\"open\"" ]'
store_msg_create lead carol "not to the asker" "x" "$q1" >/dev/null
check "a reply from the recipient to someone else does not answer it" '[ "$(tf "$q1" ask.state)" = "\"open\"" ]'
check "ask_default before due: 3" '[ "$(rc_of store_ask_default "$q1")" = 3 ]'
q1r="$(store_msg_create lead bob "Re: merge" "yes" "$q1")"
check "a reply from the recipient to the asker answers it (trigger), event" \
  '[ "$(store_item_json "$q1" | "$JQ_BIN" -c "[.ask.state,.ask.answer,.ask.answered_by]")" = "[\"answered\",\"$q1r\",\"lead\"]" ] && [ "$(last_detail ask_answer)" = "{\"reply\":\"$q1r\"}" ]'
q2="$(store_ask_create bob lead "Scope?" propose "small scope" 5)"
dbq "UPDATE ask SET due_at='$ISO_PAST' WHERE msg_id=${q2#m};" >/dev/null
check "ask_default after due: prints the default, defaulted, event" \
  '[ "$(store_ask_default "$q2")" = "small scope" ] && [ "$(tf "$q2" ask.state)" = "\"defaulted\"" ] && [ -n "$(item_field "$q2" ask.defaulted_at)" ] && [ "$(n_kind ask_default)" = 1 ]'
check "ask_default again: 3; a late reply leaves it defaulted" \
  '[ "$(rc_of store_ask_default "$q2")" = 3 ] && store_msg_create lead bob "late" "x" "$q2" >/dev/null && [ "$(tf "$q2" ask.state)" = "\"defaulted\"" ]'
card="$WORK/card.json"
cat >"$card" <<'JSON'
{"kind":"question","action":"Answer the request","why":"This needs your decision.","context":["The team is ready.","The wait has no deadline."],"reply_label":"Decision","body":"The team is waiting for a decision."}
JSON
q3="$(store_ask_create bob human "Spend money?" human "" "" "" "$card")"
check "human tier: no due_at, within null, ask_default 3" \
  '[ "$(store_item_json "$q3" | "$JQ_BIN" -c "[.ask.due_at,.ask.within]")" = "[\"\",null]" ] && [ "$(rc_of store_ask_default "$q3")" = 3 ]'
check "ask_answer: recipient only (4), then answered, then 3" \
  'q4="$(store_ask_create bob lead "Q4" propose d 30)" && r4="$(store_msg_create lead bob "x" "x")" && [ "$(rc_of store_ask_answer "$q4" carol "$r4")" = 4 ] && store_ask_answer "$q4" lead "$r4" && [ "$(tf "$q4" ask.state)" = "\"answered\"" ] && [ "$(rc_of store_ask_answer "$q4" lead "$r4")" = 3 ]'
check "ask_withdraw: reason required (2), asker only (4), then withdrawn" \
  'q5="$(store_ask_create bob lead "Q5" propose d 30)" && [ "$(rc_of store_ask_withdraw "$q5" bob)" = 2 ] &&
    [ "$(rc_of store_ask_withdraw "$q5" lead "I decided")" = 4 ] && store_ask_withdraw "m0${q5#m}" bob "Q5 is obsolete" &&
    [ "$(tf "$q5" ask.state)" = "\"withdrawn\"" ] && [ "$(item_field "$q5" ask.withdrawal.reason)" = "Q5 is obsolete" ]'
check "asks_json: by state and identity, with created_at and task" \
  '[ "$(store_asks_json open bob | "$JQ_BIN" -r "[.[].id]|join(\",\")")" = "$q3" ] && [ "$(store_asks_json open carol)" = "[]" ] && [ "$(store_asks_json answered lead | "$JQ_BIN" -c "[.[0].id,.[0].task,.[0].asker,.[0].recipient,(.[0].created_at|length),.[0].question]")" = "[\"$q1\",\"$q_t\",\"bob\",\"lead\",20,\"Merge into dev?\\nmore\"]" ]'
check "a question to the human writes msg_human, as a message does" \
  '[ "$(dbq "SELECT COUNT(*) FROM event WHERE kind='"'"'msg_human'"'"' AND ref='"'"'$q3'"'"';")" = 1 ]'
ask_race_ok=1
for i in 1 2 3 4 5; do
  qr="$(store_ask_create bob lead "race $i" propose "def $i" 5)"
  dbq "UPDATE ask SET due_at='$ISO_PAST' WHERE msg_id=${qr#m};" >/dev/null
  ( fresh_call "store_msg_create lead bob reply x $qr" >/dev/null 2>&1 ) & rp=$!
  ( fresh_call "store_ask_default $qr" >/dev/null 2>&1 ) & dp=$!
  wait "$rp" "$dp"
  st="$(tf "$qr" ask.state)"
  ev="$(dbq "SELECT COUNT(*) FROM event WHERE kind IN ('ask_answer','ask_default') AND ref='$qr';")"
  case "$st" in '"answered"' | '"defaulted"') ;; *) ask_race_ok=0 ;; esac
  [ "$ev" = 1 ] || ask_race_ok=0
done
check "a reply and the default at once, five times: one wins, one event each time" '[ "$ask_race_ok" = 1 ]'

echo "== schema 3: clocks"
k_t="$(store_task_create lead bob 2 "Clocked" "x")"
store_task_claim "$k_t" bob; store_task_review "$k_t" bob abcdef1
check "clock_set refuses: bad kind, question on a task, missing task, stage 2 not after 1, minutes 0, future start" \
  '[ "$(rc_of store_clock_set nap "$k_t" lead 30)" = 2 ] && [ "$(rc_of store_clock_set question "$k_t" lead 30)" = 2 ] && [ "$(rc_of store_clock_set review t999 lead 30)" = 2 ] && [ "$(rc_of store_clock_set review "$k_t" lead 30 30)" = 2 ] && [ "$(rc_of store_clock_set review "$k_t" lead 0)" = 2 ] && [ "$(rc_of store_clock_set review "$k_t" lead 30 60 "" "$ISO_FUTURE")" = 2 ] && [ "$(rc_of store_clock_set review "$k_t" lead 30 60 "" "yesterday")" = 2 ]'
k1="$(store_clock_set review "$k_t" lead 30 60 cto 2026-12-01T10:00:00Z)"
check "clock_set: c id, deadlines from started-at, event" \
  'valid_clock="$(printf %s "$k1" | grep -c "^c[0-9][0-9]*$")" && [ "$valid_clock" = 1 ] && [ "$(store_clocks_json review "$k_t" | "$JQ_BIN" -c ".[0]|[.started_at,.stage1_at,.stage2_at,.level,.up]")" = "[\"2026-12-01T10:00:00Z\",\"2026-12-01T10:30:00Z\",\"2026-12-01T11:00:00Z\",0,\"cto\"]" ] && [ "$(n_kind clock_start)" = 1 ]'
check "a second clock_set of the same kind and ref: prints the same id, 3" \
  '[ "$(store_clock_set review "$k_t" lead 30 2>/dev/null)" = "$k1" ] && [ "$(rc_of store_clock_set review "$k_t" lead 30)" = 3 ]'
check "clocks_due_json: stage 1 first, even when both deadlines passed" \
  '[ "$(store_clocks_due_json | "$JQ_BIN" -c "[.[]|select(.id==\"$k1\")|.stage,.due]")" = "[1,\"2026-12-01T10:30:00Z\"]" ] && [ "$(store_clocks_due_json 2026-12-01T10:10:00Z | "$JQ_BIN" length)" = 0 ]'
check "clock_dispatch stage 2 before stage 1 fired: 3" '[ "$(rc_of store_clock_dispatch "$k1" 2 cto "late" "x")" = 3 ]'
k1_msgs="$(store_clock_dispatch "$k1" 1 lead "Review waiting" "t is in review" bob)"
check "clock_dispatch stage 1: two messages from wolfmux linked to the task, level 1, events" \
  '[ "$(printf "%s\n" "$k1_msgs" | wc -l | tr -d " ")" = 2 ] && m1="$(printf "%s\n" "$k1_msgs" | head -1)" && [ "$(store_item_json "$m1" | "$JQ_BIN" -c "[.created_by,.assignee,.title,.task_id]")" = "[\"wolfmux\",\"lead\",\"Review waiting\",\"$k_t\"]" ] && [ "$(store_clocks_json review "$k_t" | "$JQ_BIN" -r ".[0].level")" = 1 ] && [ "$(n_kind clock_fire_sent)" = 2 ] && [ "$(n_kind clock_fire)" = 1 ]'
check "clock_dispatch stage 1 again: 3, no message" \
  'n0="$(dbq "SELECT COUNT(*) FROM msg;")"; [ "$(rc_of store_clock_dispatch "$k1" 1 lead "again" "x")" = 3 ] && [ "$(dbq "SELECT COUNT(*) FROM msg;")" = "$n0" ]'
check "clocks_due_json now names stage 2" '[ "$(store_clocks_due_json | "$JQ_BIN" -c "[.[]|select(.id==\"$k1\")|.stage]")" = "[2]" ]'
disp_ok=0
: >"$WORK/disp-out"
for i in 1 2 3 4 5; do ( fresh_call "store_clock_dispatch $k1 2 cto escalate x" >>"$WORK/disp-out" 2>/dev/null; echo "rc $?" >>"$WORK/disp-out" ) & done
wait
check "five processes dispatch stage 2 at once: one wins, one message" \
  '[ "$(grep -c "^rc 0$" "$WORK/disp-out")" = 1 ] && [ "$(grep -c "^rc 3$" "$WORK/disp-out")" = 4 ] && [ "$(grep -c "^m" "$WORK/disp-out")" = 1 ] && [ "$(store_clocks_json review "$k_t" | "$JQ_BIN" -r ".[0].level")" = 2 ]'
check "clock_dispatch with bad input: 2" '[ "$(rc_of store_clock_dispatch "$k1" 3 cto "x" "x")" = 2 ] && [ "$(rc_of store_clock_dispatch "$k1" 1 "" "x" "x")" = 2 ]'
check "leaving review stops the review clock (trigger), event clock_stop" \
  'store_task_reopen "$k_t" lead "x" >/dev/null && [ "$(store_clocks_json review "$k_t" | "$JQ_BIN" length)" = 0 ] && [ "$(dbq "SELECT stop_why FROM clock WHERE id=${k1#c};")" = "status review->in_progress" ] && [ "$(last_detail clock_stop | "$JQ_BIN" -r .why)" = "status review->in_progress" ]'
kq="$(store_clock_set quiet "$k_t" bob 20 40)"
check "clock_stop with another clock's id: 3, the running one stays" \
  '[ "$(rc_of store_clock_stop quiet "$k_t" "scan" c99999)" = 3 ] && [ "$(store_clocks_json quiet "$k_t" | "$JQ_BIN" length)" = 1 ]'
check "clock_stop with its id: stopped; again: 3" \
  'store_clock_stop quiet "$k_t" "worker spoke" "$kq" && [ "$(store_clocks_json quiet "$k_t" | "$JQ_BIN" length)" = 0 ] && [ "$(rc_of store_clock_stop quiet "$k_t" "x")" = 3 ]'
kb="$(store_clock_set handoff "$k_t" lead 20 40)"
store_task_close "$k_t" "done" "" lead
check "closing a task stops all of its clocks" '[ "$(store_clocks_json "" "$k_t" | "$JQ_BIN" length)" = 0 ]'
kf="$(store_clock_set blocked "$g_t" lead 20 40)"
check "clock_fire: once per stage, 3 after; stage 2 also sets fired1_at" \
  'store_clock_fire "$kf" 2 && [ "$(rc_of store_clock_fire "$kf" 2)" = 3 ] && [ "$(rc_of store_clock_fire "$kf" 1)" = 3 ] && [ -n "$(dbq "SELECT fired1_at FROM clock WHERE id=${kf#c};")" ]'
check "event stage is a JSON number (sqlite 3.54 turns a nested subquery into a string)" \
  '[ "$(last_detail clock_fire | "$JQ_BIN" -r ".stage|type")" = number ] && [ "$(last_detail clock_fire_sent | "$JQ_BIN" -r ".stage|type")" = number ]'
qa="$(store_ask_create bob lead "Timed?" propose "go small" 5 "$g_t")"
kqa="$(store_clock_set question "$qa" bob 5 "" "" 2026-12-01T10:00:00Z)"
dbq "UPDATE ask SET due_at='$ISO_PAST' WHERE msg_id=${qa#m};" >/dev/null # due: the default applies
qa_msgs="$(store_clock_dispatch "$kqa" 1 bob "No answer: your default applies" "go small" lead)"
check "dispatch of a question clock applies the default in the same transaction" \
  '[ "$(tf "$qa" ask.state)" = "\"defaulted\"" ] && [ "$(printf "%s\n" "$qa_msgs" | wc -l | tr -d " ")" = 2 ] && [ "$(dbq "SELECT COUNT(*) FROM event WHERE kind='"'"'ask_default'"'"' AND ref='"'"'$qa'"'"';")" = 1 ]'
qh="$(store_ask_create bob human "Prod deploy?" human "" "" "" "$card")"
kqh="$(store_clock_set question "$qh" bob 5 "" "" 2026-12-01T10:00:00Z)"
store_clock_dispatch "$kqh" 1 bob "Still waiting" "x" >/dev/null
check "a human-tier question clock only reminds: the ask stays open" '[ "$(tf "$qh" ask.state)" = "\"open\"" ]'
qs="$(store_ask_create bob lead "Stops?" propose d 30)"
kqs="$(store_clock_set question "$qs" bob 30)"
store_msg_create lead bob "answer" "x" "$qs" >/dev/null
check "an answered ask stops its question clock" '[ "$(dbq "SELECT stop_why FROM clock WHERE id=${kqs#c};")" = answered ]'
check "a question clock for an ask that is not open: 2" '[ "$(rc_of store_clock_set question "$qs" bob 30)" = 2 ]'

echo "== schema 3: events and reads"
# JSON with commas goes through variables: bash 3.2 brace-expands "{a,b}" inside "$(...)" in eval
ev_extra='{"tokens":1,"budget":2,"x":1}'
ev_type='{"tokens":"1","budget":2}'
check "event_add refuses an unknown kind, a missing key, an extra key, a wrong type" \
  '[ "$(rc_of store_event_add status lead t1 "{}")" = 2 ] && [ "$(rc_of store_event_add lead_rotated lead lead "{\"team\":\"x\"}")" = 2 ] && [ "$(rc_of store_event_add budget_over bob "$g_t" "$ev_extra")" = 2 ] && [ "$(rc_of store_event_add budget_over bob "$g_t" "$ev_type")" = 2 ]'
check "event_add lead_rotated and turn_usage as the 1b plan names them" \
  'store_event_add lead_rotated lead lead "{\"team\":\"default\",\"tokens\":160000,\"from\":\"a\",\"to\":\"b\",\"result\":\"ok\",\"why\":\"\"}" && store_event_add turn_usage lead "" "{\"role\":\"lead\",\"model\":\"opus\",\"calls\":1,\"input\":2,\"output\":3,\"cache_read\":4,\"cache_write\":5}" && [ "$(n_kind lead_rotated)" = 1 ] && [ "$(n_kind turn_usage)" = 1 ]'
check "events_json: by rowid, detail parsed" \
  '[ "$(store_events_json turn_usage | "$JQ_BIN" -c ".[0]|[.actor,.detail.calls,(.rowid|type)]")" = "[\"lead\",1,\"number\"]" ]'
m_t="$(store_task_create lead bob 2 "Msg since" "x")"
store_msg_create bob lead "report" "x" "$m_t" >/dev/null
check "task_msg_since: 0 for a message from bob on the task since the past, 1 for the future, 1 for carol, 2 for bad input" \
  '[ "$(rc_of store_task_msg_since "$m_t" bob "$ISO_PAST")" = 0 ] && [ "$(rc_of store_task_msg_since "$m_t" bob "$ISO_FUTURE")" = 1 ] && [ "$(rc_of store_task_msg_since "$m_t" carol "$ISO_PAST")" = 1 ] && [ "$(rc_of store_task_msg_since "$m_t" bob "soon")" = 2 ]'

echo "== schema 3: one sqlite3 run per call on a version 3 store"
s3_runs="$(SQLITE_BIN="$WORK/sqlite-count"; : >"$WORK/sqlite-runs"; x="$(store_task_contract_set "$m_t" lead "{\"checks\":[\"true\"]}")"; x="$(store_clock_set blocked "$m_t" lead 20)"; x="$(store_asks_json)"; x="$(store_task_checks_json "$m_t")"; wc -l <"$WORK/sqlite-runs" | tr -d ' ')"
check "four schema 3 calls: four sqlite3 runs" '[ "$s3_runs" = 4 ]'

echo "== schema 3: review fixes (t50)"
# 1: the read-only functions take no write lock. Another process holds BEGIN IMMEDIATE for 4 s;
# each read must come back while that process still holds it.
f_t="$(store_task_create lead bob 2 "Fix reads" "x")"
f_q="$(store_ask_create bob lead "Read under lock?" propose d 30 "$f_t")"
( printf "BEGIN IMMEDIATE;\nINSERT INTO memory(key,text,author,updated_at) VALUES('lock3','x','x','2026-12-01T00:00:00Z');\n"
  /bin/sleep 4
  printf 'ROLLBACK;\n' ) | "$SQLITE_BIN" -cmd '.timeout 5000' "$(store_db)" >/dev/null 2>&1 &
rl_pid=$!
/bin/sleep 0.5
: >"$WORK/read-lock.out"
for rl_call in "store_task_msg_since $f_t bob $ISO_PAST" "store_clocks_due_json" "store_clocks_json" "store_events_json task_create" \
  "store_asks_json" "store_task_checks_json $f_t" "store_task_contract_json $f_t" "store_task_children_json $f_t"; do
  rl_rc=0
  $rl_call >/dev/null 2>&1 || rl_rc=$?
  if kill -0 "$rl_pid" 2>/dev/null; then echo "fast $rl_rc $rl_call" >>"$WORK/read-lock.out"; else echo "slow $rl_rc $rl_call" >>"$WORK/read-lock.out"; fi
done
wait "$rl_pid"
check "1: eight schema 3 reads return at once while another process holds the write lock" \
  '[ "$(grep -c "^fast 0 " "$WORK/read-lock.out")" = 8 ]'
check "1: a read takes one sqlite3 run, as before" \
  '[ "$(SQLITE_BIN="$WORK/sqlite-count"; : >"$WORK/sqlite-runs"; x="$(store_clocks_json)"; wc -l <"$WORK/sqlite-runs" | tr -d " ")" = 1 ]'
# 2: a store error is not "no message"
check "2: task_msg_since on a store that cannot be read: 75, not 1" \
  '[ "$(SQLITE_BIN=/usr/bin/false rc_of store_task_msg_since "$f_t" bob "$ISO_PAST")" = 75 ] && [ "$(rc_of store_task_msg_since "$f_t" carol "$ISO_PAST")" = 1 ]'
# 3: a stale "use the older form" flag does not refuse a v3-only call on a file that is version 3
: >"$PROJECT_STATE/store.v2.$$"
check "3: under a fresh old-form flag on a version 3 file, a v3-only call still works" \
  '[ "$(store_task_contract_json "$f_t" | "$JQ_BIN" -r .authority)" = act ]'
check "3: and the stale flag is gone afterwards" '[ ! -e "$PROJECT_STATE/store.v2.$$" ]'
/bin/rm -f "$PROJECT_STATE/store.v2.$$"
# 4: refs are rebuilt as t<int> / m<int>
f_k="$(store_clock_set quiet "t0${f_t#t}" bob 20)"
check "4: clock_set with t0<n> stores t<n>; a second set with t<n> is the same clock (3)" \
  '[ "$(dbq "SELECT ref FROM clock WHERE id=${f_k#c};")" = "$f_t" ] && [ "$(rc_of store_clock_set quiet "$f_t" bob 20)" = 3 ]'
check "4: clock_stop with t00<n> stops it" 'store_clock_stop quiet "t00${f_t#t}" "x" && [ "$(store_clocks_json quiet "$f_t" | "$JQ_BIN" length)" = 0 ]'
f_kq="$(store_clock_set question "m0${f_q#m}" bob 5 "" "" 2026-12-01T10:00:00Z)"
check "4: a question clock with m0<n> stores m<n>" '[ "$(dbq "SELECT ref FROM clock WHERE id=${f_kq#c};")" = "$f_q" ]'
# 5: a question clock that fires before the ask is due does not apply the default
store_clock_dispatch "$f_kq" 1 bob "reminder" "x" >/dev/null
check "5: dispatch of a question clock before the ask's due_at: ask stays open, no ask_default event" \
  '[ "$(tf "$f_q" ask.state)" = "\"open\"" ] && [ "$(dbq "SELECT COUNT(*) FROM event WHERE kind='"'"'ask_default'"'"' AND ref='"'"'$f_q'"'"';")" = 0 ]'
# 6: impossible times are invalid input
check "6: impossible times are 2: seconds 99, hour 24, month 13, 30 February" \
  '[ "$(rc_of store_clock_set handoff "$f_t" lead 20 "" "" 2026-12-01T10:00:99Z)" = 2 ] && [ "$(rc_of store_clocks_due_json 2026-12-01T24:00:00Z)" = 2 ] && [ "$(rc_of store_task_msg_since "$f_t" bob 2026-13-01T00:00:00Z)" = 2 ] && [ "$(rc_of store_clock_set handoff "$f_t" lead 20 "" "" 2026-02-30T10:00:00Z)" = 2 ]'
check "6: 29 February of a leap year is a time" '[ "$(rc_of store_clocks_due_json 2028-02-29T23:59:59Z)" = 0 ]'
# 7
check "7: store_task_status to review: 2" '[ "$(rc_of store_task_status "$f_t" review)" = 2 ]'
# 8: ask_answer needs a reply from the recipient to the asker
f_q8="$(store_ask_create bob lead "Q8" propose d 30)"
f_r8a="$(store_msg_create lead carol "x" "x")"
f_r8b="$(store_msg_create carol bob "x" "x")"
check "8: ask_answer with a reply to someone else, or from someone else: 2, still open" \
  '[ "$(rc_of store_ask_answer "$f_q8" lead "$f_r8a")" = 2 ] && [ "$(rc_of store_ask_answer "$f_q8" lead "$f_r8b")" = 2 ] && [ "$(tf "$f_q8" ask.state)" = "\"open\"" ]'
# 9: reopen from closed clears close_reason and failed
f_t9="$(store_task_create lead bob 2 "Nine" "x")"
store_task_claim "$f_t9" bob
store_task_close "$f_t9" "gave up" failed lead
check "9: reopen of a failed closed task: close_reason empty, failed 0" \
  'store_task_reopen "$f_t9" lead "try again" >/dev/null && [ "$(dbq "SELECT close_reason||'"'"'|'"'"'||failed FROM task WHERE id=${f_t9#t};")" = "|0" ]'
# 10
check "10: task_contract_set with {}: 2, no event" \
  'n10="$(n_kind contract_set)"; [ "$(rc_of store_task_contract_set "$f_t" lead "{}")" = 2 ] && [ "$(n_kind contract_set)" = "$n10" ]'
# 11
check "11: task_children_json of a missing task: 1" '[ "$(rc_of store_task_children_json t99999)" = 1 ] && [ "$(store_task_children_json "$f_t")" = "[]" ]'
# 12: shas compare by prefix; 64-character shas are accepted
f_t12="$(store_task_create lead bob 2 "Twelve" "x" "{\"checks\":[\"true\"]}")"
store_task_claim "$f_t12" bob
f_sha40="abcdef0123456789abcdef0123456789abcdef01"
store_task_review "$f_t12" bob abcdef0123 >/dev/null
store_check_record "$f_t12" checker verify "$f_sha40" 1 "$ok_res" >/dev/null
check "12: reported abcdef0123, verify on the full sha: accept closes it" \
  'store_task_accept "$f_t12" lead && [ "$(item_field "$f_t12" status)" = closed ]'
f_t12b="$(store_task_create lead bob 2 "Twelve b" "x" "{\"checks\":[\"true\"]}")"
store_task_claim "$f_t12b" bob
f_sha64="$(printf 'ab%.0s' $(seq 1 32))"
check "12: a 64-character sha is accepted by review and check_record" \
  'store_task_review "$f_t12b" bob "$f_sha64" && [ "$(out_of store_check_record "$f_t12b" checker verify "${f_sha64:0:12}" 1 "$ok_res" | cut -c1)" = v ]'
check "12: ... and a verify on its 12-character prefix lets accept close it" 'store_task_accept "$f_t12b" lead'
f_t12c="$(store_task_create lead bob 2 "Twelve c" "x" "{\"checks\":[\"true\"]}")"
store_task_claim "$f_t12c" bob
store_task_review "$f_t12c" bob abcdef0123 >/dev/null
store_check_record "$f_t12c" checker verify abcdef0124 1 "$ok_res" >/dev/null
check "12: a verify on another sha with a shared start: still 6" '[ "$(rc_of store_task_accept "$f_t12c" lead)" = 6 ]'
# 13: leaving review: not by the plain setter, not by the assignee's close
check "13: store_task_status out of review: refused, still review" \
  '[ "$(rc_of store_task_status "$f_t12c" in_progress)" != 0 ] && [ "$(item_field "$f_t12c" status)" = review ]'
check "13: the assignee's close of its own task in review: 8, still review" \
  '[ "$(rc_of store_task_close "$f_t12c" "done" "" bob)" = 8 ] && [ "$(item_field "$f_t12c" status)" = review ]'
check "13 (t53 #8): the lead's close (force) of a task in review: 8 too, still review" \
  '[ "$(rc_of store_task_close "$f_t12c" "cancelled" "" lead force)" = 8 ] && [ "$(item_field "$f_t12c" status)" = review ]'
check "13 (t53 #8): ... and the human's close: 8, still review" \
  '[ "$(rc_of store_task_close "$f_t12c" "cancelled" "" human)" = 8 ] && [ "$(item_field "$f_t12c" status)" = review ]'
check "13 (t53 #8): after a reopen the lead's close works" \
  'store_task_reopen "$f_t12c" lead "cancel it" >/dev/null && store_task_close "$f_t12c" "cancelled" "" lead force && [ "$(item_field "$f_t12c" status)" = closed ]'
check "13: with no review the assignee's close works as before" \
  'f_t13="$(store_task_create lead bob 2 "Thirteen" "x")" && store_task_claim "$f_t13" bob && store_task_close "$f_t13" "done" "" bob && [ "$(item_field "$f_t13" status)" = closed ]'

check "t53 #9: a read error is not an empty list: tasks_json, inbox_json, thread_json fail" \
  'f_m9="$(store_msg_create lead bob "nine" "x")" && store_thread_json "$f_m9" >/dev/null &&
   (SQLITE_BIN=/usr/bin/false; out="$(store_tasks_json "" "")"; rc=$?; [ $rc -ne 0 ] && [ -z "$out" ]) &&
   (SQLITE_BIN=/usr/bin/false; ! store_inbox_json bob >/dev/null 2>&1) &&
   (SQLITE_BIN=/usr/bin/false; ! store_thread_json "$f_m9" >/dev/null 2>&1)'

echo "== schema 3: a Beads project"
new_repo s3-beads
store_set_kind beads
check "a schema 3 function on Beads: 78 and the switch named" \
  '[ "$(rc_of store_task_review t1 bob abcdef1)" = 78 ] && store_clock_set review t1 lead 30 2>&1 | grep -q "teamctl store native"'

# ============================================================================
# timing (information, not a check)
# ============================================================================
echo "== timing (ms, average of 5; informational only)"
time_native() {
  new_native_repo "timing-native-$1"
  local t0 t1 n=5 i=1 total=0
  while [ "$i" -le "$n" ]; do
    t0="$(/bin/date +%s%N)"
    "$2" >/dev/null 2>&1
    t1="$(/bin/date +%s%N)"
    total=$((total + (t1 - t0) / 1000000))
    i=$((i + 1))
  done
  echo "  native $1: $((total / n)) ms avg"
}
time_native create 'store_task_create alice bob 2 timing body'
tid_for_inbox="$(store_task_create alice timeruser 2 t b)"
time_native inbox 'store_inbox_json timeruser'
time_native claim 'store_task_claim "$tid_for_inbox" "$(date +%s%N)"'

if [ "$HAVE_BD" -eq 1 ]; then
  time_beads() {
    new_beads_repo "timing-beads-$1"
    local t0 t1 n=5 i=1 total=0
    while [ "$i" -le "$n" ]; do
      t0="$(/bin/date +%s%N)"
      "$2" >/dev/null 2>&1
      t1="$(/bin/date +%s%N)"
      total=$((total + (t1 - t0) / 1000000))
      i=$((i + 1))
    done
    echo "  beads $1: $((total / n)) ms avg"
  }
  time_beads create 'store_task_create alice bob 2 timing body'
  tid_for_inbox_b="$(store_task_create alice timeruser 2 t b)"
  time_beads inbox 'store_inbox_json timeruser'
  time_beads claim 'store_task_claim "$tid_for_inbox_b" "$(date +%s%N)"'
else
  skip "timing (beads): bd is not installed"
fi

echo
echo "$passed passed, $failed failed"
[ "$failed" -eq 0 ]

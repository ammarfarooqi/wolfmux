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
check "a new store is version 2" '[ "$(dbq "SELECT schema_version FROM meta;")" = 2 ]'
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
  '[ "$(dbq "SELECT schema_version FROM meta;")" = 2 ] && tid="$(store_task_create a b 2 t b)" && [ -n "$(item_field "$tid" status_since)" ]'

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
  '[ "$(store_tasks_json "" "" | "$JQ_BIN" -r ".[0].title")" = one ] && [ "$(dbq "SELECT schema_version FROM meta;")" = 2 ]'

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
    '[ ! -s "$err" ] && [ "$(dbq "SELECT schema_version FROM meta;")" = 2 ] && [ "$(dbq "SELECT COUNT(*) FROM sqlite_master WHERE type='"'"'trigger'"'"';")" = 2 ] && [ "$(dbq "PRAGMA integrity_check;")" = ok ]'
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
  '[ -n "$(fresh_call "store_item_json $lk_tid" | "$JQ_BIN" -r ".status_since // empty")" ] && [ "$(dbq "SELECT schema_version FROM meta;")" = 2 ]'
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
  '[ "$(dbq "SELECT schema_version FROM meta;")" = 2 ] && [ "$(printf %s "$mig_read" | "$JQ_BIN" length)" = 5 ]'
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

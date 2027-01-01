#!/bin/bash
# Unit-test the board callbacks in a temporary native store. The shared act owns proof tests.
set -eu
repo="$(cd "$(dirname "$0")/.." && pwd)"
export WOLFMUX_HOME="$repo/config/wolfmux"
work="$(mktemp -d "$repo/.map-act-boards.XXXXXX")"
trap '/bin/rm -rf "$work"' EXIT
export WOLFMUX_DATA="$work/data"
export WOLFMUX_PROVIDERS=""

. "$WOLFMUX_HOME/lib/common.sh"
. "$WOLFMUX_HOME/lib/store.sh"
. "$WOLFMUX_HOME/lib/approvals.sh"
. "$WOLFMUX_HOME/lib/map-act-boards.sh"
require_tools
PROJECT_STATE="$WOLFMUX_DATA/state/one"
TEAM=dock
STATE_DIR="$PROJECT_STATE/teams/$TEAM"
mkdir -p "$STATE_DIR/agents" "$STATE_DIR/approvals"
store_set_kind native
store_native_ensure || { printf 'Could not create the native store.\n' >&2; exit 1; }
printf '{"role":"writer","created_at":"2027-01-01T00:00:00Z"}\n' >"$STATE_DIR/agents/writer.json"
printf '{"role":"reader","created_at":"2027-01-01T00:00:00Z"}\n' >"$STATE_DIR/agents/reader.json"
mail_announce() { :; }

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
refused() { if "$@" >"$work/out" 2>"$work/error"; then fail "line ${BASH_LINENO[0]}: unexpected success from $1"; fi; }
field() { store_item_json "$1" | "$JQ_BIN" -r "$2"; }
state() { "$@" | "$JQ_BIN" -ce .state; }
new_task() { store_native_task_create lead "${1:-dock.writer}" 2 "${2:-Prepare the report}" "Hidden body"; }
wish() { "$JQ_BIN" -cn --arg task "$1" --arg reason "${2:-Human review complete}" '{task:$task,reason:$reason}'; }
assert_field() { [ "$(field "$1" "$2")" = "$3" ] || fail "$1 $2 should be $3"; }

t="$(new_task)"
store_native_task_status "$t" blocked
blocked_since="$(field "$t" .status_since)"
move="$("$JQ_BIN" -cn --arg task "$t" '{task:$task,role:"reader"}')"
before="$(state map_act_task_reassign_ask "$move")"
map_act_task_reassign_do "$move" "$before" req1
assert_field "$t" .assignee dock.reader
assert_field "$t" .status blocked
assert_field "$t" .status_since "$blocked_since"
[ "$("$SQLITE_BIN" "$(store_db)" "SELECT group_concat(recipient, ',') FROM msg WHERE task_id=${t#t};")" = 'dock.writer,dock.reader' ] || fail 'both agents receive mail'
refused map_act_task_reassign_do "$move" "$before" req1

other="$(new_task other.lead)"
refused map_act_task_close_ask "$(wish "$other")"
refused map_act_task_close_ask "$(wish "$t"$'\nextra')"
refused map_act_task_reassign_ask '{"task":"m1","role":"reader"}'
refused map_act_task_reassign_ask "$("$JQ_BIN" -cn --arg task "$t" '{task:$task,role:"other.reader"}')"
refused map_act_task_reassign_ask "$("$JQ_BIN" -cn --arg task "$t" '{task:$task,role:"writer\n"}')"
refused map_act_task_close_ask "$("$JQ_BIN" -cn --arg task "$t" '{task:$task,reason:"Ok",force:true}')"
refused map_act_task_close_ask "$(wish "$t" "$(printf 'invisible\342\200\256 text')")"
refused map_act_task_close_ask "$(wish "$t" $'a\nb')"

close="$(wish "$t" '- Quotes, $(), and a trailing quote "' )"
seen="$(state map_act_task_close_ask "$close")"
"$SQLITE_BIN" "$(store_db)" "INSERT INTO msg (sender, recipient, subject, status, created_at, updated_at) VALUES ('dock.reader','human','Open question','open','2027-01-01T00:00:00Z','2027-01-01T00:00:00Z'); INSERT INTO ask (msg_id, asker, recipient, task_id) VALUES (last_insert_rowid(),'dock.reader','human',${t#t});"
refused map_act_task_close_ask "$close"
refused map_act_task_close_do "$close" "$seen" req2
assert_field "$t" .status blocked
"$SQLITE_BIN" "$(store_db)" "UPDATE ask SET state='withdrawn' WHERE task_id=${t#t}"
printf '{"id":"A1","role":"reader","status":"pending"}\n' >"$STATE_DIR/approvals/A1.json"
refused map_act_task_close_ask "$close"
printf '{"id":"A1","role":"reader","status":"approved"}\n' >"$STATE_DIR/approvals/A1.json"

seen="$(state map_act_task_close_ask "$close")"
store_native_task_note "$t" dock.reader 'changed after the sheet'
refused map_act_task_close_do "$close" "$seen" req3
assert_field "$t" .status blocked
map_act_task_close_do "$close" "$(state map_act_task_close_ask "$close")" req4
assert_field "$t" .status closed
assert_field "$t" .accepted_by ''
[ "$("$SQLITE_BIN" "$(store_db)" "SELECT instr(close_reason, 'checks not run') FROM task WHERE id=${t#t};")" -gt 0 ] || fail 'close receipt says checks not run'

reopen="$(wish "$t" 'Discuss the result again')"
map_act_task_reopen_do "$reopen" "$(state map_act_task_reopen_ask "$reopen")" req5
assert_field "$t" .status in_progress
assert_field "$t" .rounds 1
assert_field "$t" .rounds_max 3
refused map_act_task_reopen_ask "$reopen"

review="$(new_task)"
store_native_task_claim "$review" dock.writer
store_native_task_review "$review" dock.writer 0123456 >/dev/null
refused map_act_task_close_ask "$(wish "$review")"
refused map_act_task_reopen_ask "$(wish "$review")"
refused map_act_task_reassign_ask "$("$JQ_BIN" -cn --arg task "$review" '{task:$task,role:"reader"}')"
needs_review="$(new_task)"
store_native_task_require_opus_review "$needs_review" dock.writer
refused map_act_task_close_ask "$(wish "$needs_review")"

try_move="$("$JQ_BIN" -cn --arg task "$needs_review" '{task:$task,role:"reader"}')"
before="$(state map_act_task_reassign_ask "$try_move")"
"$SQLITE_BIN" "$(store_db)" "
  CREATE TRIGGER fixture_refuse_mail BEFORE INSERT ON msg WHEN NEW.task_id=${needs_review#t}
  BEGIN SELECT RAISE(ABORT,'fixture: mail could not be stored'); END;
"
refused map_act_task_reassign_do "$try_move" "$before" req6
assert_field "$needs_review" .assignee dock.writer
printf 'Map board act callbacks passed.\n'

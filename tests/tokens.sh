#!/bin/bash
# tests/tokens.sh — lib/tokens.sh: token use read from fake Claude Code transcripts. Native store.
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/wolfmux-tokens-test.XXXXXX")"
WORK="$(cd "$WORK" && pwd -P)"
export WOLFMUX_HOME="$REPO/config/wolfmux"
export WOLFMUX_DATA="$WORK/data"
export WOLFMUX_PROVIDERS=""
export WOLFMUX_CLAUDE_PROJECTS="$WORK/projects"
unset WOLFMUX_ROOT TEAM_ROLE BEADS_ACTOR WOLFMUX_TEAM WOLFMUX_TEAM_ARG WOLFMUX_STORE WOLFMUX_SQLITE_BIN TMUX TMUX_PANE WOLFMUX_NOTIFY

for module in provider-env common registry tmuxctl worktree beads policy approvals agents store tokens; do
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
trap '/bin/chmod -R u+rwx "$WORK" 2>/dev/null; /bin/rm -rf "$WORK"' EXIT

/bin/mkdir -p "$WORK/repo" "$WOLFMUX_CLAUDE_PROJECTS"
(cd "$WORK/repo" && "$GIT_BIN" init -q -b main && echo hi >README.md && "$GIT_BIN" add -A &&
  "$GIT_BIN" -c user.email=t@t -c user.name=t commit -qm init)
cd "$WORK/repo" || exit 1
load_project
team_paths default
ensure_state_dirs
store_set_kind native
store_native_ensure

J="$JQ_BIN"
sql() { "$SQLITE_BIN" "$(store_db)" "$1"; }
slug() { printf '%s' "$1" | LC_ALL=C sed 's|[^A-Za-z0-9]|-|g'; }

# task <assignee> — a new open task, prints t<n>
task() { store_task_create lead "$1" 2 "x" "y"; }
# ev <t-id> <from> <to> <assignee> <at> — a status event with a chosen time
ev() {
  sql "INSERT INTO event(at,actor,kind,ref,detail) VALUES('$5','','status','$1',json_object('from','$2','to','$3','assignee','$4'));"
}
# period <t-id> <assignee> <start> <end> — in progress from start to end, then closed
period() {
  ev "$1" open in_progress "$2" "$3"
  ev "$1" in_progress closed "$2" "$4"
  sql "UPDATE task SET status='closed' WHERE id=${1#t};"
  # drop what the trigger just wrote with the real clock
  sql "DELETE FROM event WHERE kind='status' AND ref='$1' AND at NOT LIKE '2026-01-%';"
}
# row <file> <time> <message-id> <in> <out> <cache-read> <cache-write> [<model>]
row() {
  /bin/mkdir -p "$(dirname "$1")"
  printf '{"type":"assistant","timestamp":"%s.123Z","message":{"id":"%s","model":"%s","usage":{"input_tokens":%s,"output_tokens":%s,"cache_read_input_tokens":%s,"cache_creation_input_tokens":%s}}}\n' \
    "$2" "$3" "${8:-claude-sonnet-5-5}" "$4" "$5" "$6" "$7" >>"$1"
}
agent() { # <role> <kind> <family> <workdir> [<session>]
  "$J" -n --arg r "$1" --arg k "$2" --arg f "$3" --arg w "$4" --arg s "${5:-}" \
    '{role:$r,kind:$k,family:$f,workdir:$w,session_id:$s,created_at:"2026-01-01T00:00:00Z"}' | reg_put "$1"
}
lane() { # <role> — makes the worktree folder, sets LANE and TDIR
  LANE="$PROJECT_TREES/$1-20260101-000000"
  /bin/mkdir -p "$LANE"
  TDIR="$WOLFMUX_CLAUDE_PROJECTS/$(slug "$LANE")"
}
get() { printf '%s' "$OUT" | "$J" -r "$1"; }
sums() { get '"\(.input) \(.output) \(.cache_read) \(.cache_write)"'; }
cached() { sql "SELECT COUNT(*) FROM event WHERE kind='task_tokens' AND ref='$1';"; }

echo "== one task of a worker"
lane alpha
agent alpha worker claude "$LANE" s1
t="$(task alpha)"
period "$t" alpha 2026-01-02T10:00:00Z 2026-01-02T11:00:00Z
row "$TDIR/s1.jsonl" 2026-01-02T09:00:00 m0 1000 1000 1000 1000
row "$TDIR/s1.jsonl" 2026-01-02T10:10:00 m1 1 1 100 10
row "$TDIR/s1.jsonl" 2026-01-02T10:10:01 m1 1 5 100 10
row "$TDIR/s2.jsonl" 2026-01-02T10:20:00 m2 2 6 200 20
row "$TDIR/s2/subagents/agent-a.jsonl" 2026-01-02T10:30:00 m3 3 7 300 30
row "$TDIR/s2.jsonl" 2026-01-02T12:00:00 m4 1000 1000 1000 1000
printf '{"type":"assistant","timestamp":"2026-01-02T10:40' >>"$TDIR/s2.jsonl"
OUT="$(tokens_task_json "$t")"
check "repeated id once (last wins), outside rows ignored, two conversations and a subagent counted, half line ignored" \
  '[ "$(sums)" = "6 18 600 60" ]'
check "from and to are the span" '[ "$(get ".from,.to" | tr "\n" " ")" = "2026-01-02T10:00:00Z 2026-01-02T11:00:00Z " ]'
check "a closed task is cached once" '[ "$(cached "$t")" = 1 ]'
/bin/mv "$TDIR" "$TDIR.gone"
OUT="$(tokens_task_json "$t")"
check "the cache answers after the transcripts are gone" '[ "$(sums)" = "6 18 600 60" ] && [ "$(cached "$t")" = 1 ]'
/bin/mv "$TDIR.gone" "$TDIR"
ev "$t" closed open alpha 2026-01-02T11:30:00Z
ev "$t" open in_progress alpha 2026-01-02T11:50:00Z
ev "$t" in_progress closed alpha 2026-01-02T12:10:00Z
OUT="$(tokens_task_json "$t")"
check "a reopened task is counted again over both periods" '[ "$(sums)" = "1006 1018 1600 1060" ]'

echo "== a worker whose record is gone"
reg_delete alpha
sql "DELETE FROM event WHERE kind='task_tokens';"
OUT="$(tokens_task_json "$t")"
check "its lane folder is found by name" '[ "$(sums)" = "1006 1018 1600 1060" ]'

echo "== unmeasured"
lane beta
agent beta worker claude "$LANE" s1
t="$(task beta)"
period "$t" beta 2026-01-03T10:00:00Z 2026-01-03T11:00:00Z
OUT="$(tokens_task_json "$t")"
check "no transcript" 'get .unmeasured | grep -q "no transcript"'
row "$TDIR/s1.jsonl" 2026-01-03T10:30:00 b1 1 1 1 1
OUT="$(tokens_task_json "$t")"
check "transcripts that begin after the span did" 'get .unmeasured | grep -q "start of the span"'
check "an unmeasured result is not cached" '[ "$(cached "$t")" = 0 ]'
: >"$TDIR/s1.jsonl"
row "$TDIR/s1.jsonl" 2026-01-03T09:00:00 b0 1 1 1 1
row "$TDIR/s1.jsonl" 2026-01-03T10:30:00 b1 0 0 0 0
OUT="$(tokens_task_json "$t")"
check "a conversation that ended inside the span" 'get .unmeasured | grep -q "end of the span"'
row "$TDIR/s1.jsonl" 2026-01-03T12:00:00 b2 0 0 0 0
OUT="$(tokens_task_json "$t")"
check "all zero usage" 'get .unmeasured | grep -q "zero"'
/bin/chmod 000 "$TDIR"
OUT="$(tokens_task_json "$t")"
rc=$?
check "unreadable folder: nothing printed, non-zero" '[ "$rc" != 0 ] && [ -z "$OUT" ]'
OUT="$(tokens_usage_lines 2026-01-01T00:00:00Z)"
rc=$?
check "unreadable folder: usage lines print nothing, non-zero" '[ "$rc" != 0 ] && [ -z "$OUT" ]'
/bin/chmod 700 "$TDIR"

echo "== edges, assignee, symlink, cache timing, shared periods"
lane edge
agent edge worker claude "$LANE"
t="$(task edge)"
period "$t" edge 2026-01-11T10:00:00Z 2026-01-11T11:00:00Z
row "$TDIR/s1.jsonl" 2026-01-11T09:00:00 g0 9 9 9 9
row "$TDIR/s1.jsonl" 2026-01-11T10:00:00 g1 1 1 1 1
row "$TDIR/s1.jsonl" 2026-01-11T11:00:00 g2 9 9 9 9
row "$WORK/elsewhere.jsonl" 2026-01-11T10:30:00 g3 2 2 2 2
/bin/ln -s "$WORK/elsewhere.jsonl" "$TDIR/linked.jsonl"
before="$("$SQLITE_BIN" "$(store_db)" .dump | grep -v -e task_tokens -e sqlite_sequence)"
OUT="$(tokens_task_json "$t")"
tokens_usage_lines 2026-01-01T00:00:00Z >/dev/null
check "from counted, to not; a symlinked transcript counted" '[ "$(sums)" = "3 3 3 3" ]'
check "nothing in the store changes but task_tokens events" \
  '[ "$before" = "$("$SQLITE_BIN" "$(store_db)" .dump | grep -v -e task_tokens -e sqlite_sequence)" ]'
sql "UPDATE task SET assignee='other' WHERE id=${t#t}; DELETE FROM event WHERE kind='task_tokens' AND ref='$t';"
OUT="$(tokens_task_json "$t")"
check "assignee changed since" '[ "$(get .unmeasured)" = "assignee changed" ]'

lane fresh
agent fresh worker claude "$LANE"
t="$(task fresh)"
now="$(date -u +%Y-%m-%dT%H:%M:%S)"
ago="$(date -u -v-5M +%Y-%m-%dT%H:%M:%S)"
ev "$t" open in_progress fresh "${ago}Z"
ev "$t" in_progress closed fresh "$(date -u -v+1M +%Y-%m-%dT%H:%M:%SZ)"
sql "UPDATE task SET status='closed' WHERE id=${t#t}; DELETE FROM event WHERE kind='status' AND ref='$t' AND detail->>'from'='';"
sql "DELETE FROM event WHERE rowid=(SELECT MAX(rowid) FROM event WHERE ref='$t' AND detail->>'from'='open' AND detail->>'to'='closed');"
row "$TDIR/s1.jsonl" 2026-01-01T09:00:00 f0 1 1 1 1
row "$TDIR/s1.jsonl" "$now" f1 1 1 1 1
OUT="$(tokens_task_json "$t")"
check "a row younger than a minute: printed, not cached" '[ "$(get .input)" = 1 ] && [ "$(cached "$t")" = 0 ]'

t="$(task prep)"
period "$t" prep 2026-01-12T10:00:00Z 2026-01-12T11:00:00Z
tokens_prepare
u="$(task prep)"
period "$u" prep 2026-01-12T10:30:00Z 2026-01-12T12:00:00Z
OUT="$(tokens_task_json "$t")"
check "prepared periods are reused" 'get .unmeasured | grep -qv overlap'
_TOKENS_PERIODS=""
OUT="$(tokens_task_json "$t")"
check "without them they are read again" '[ "$(get .unmeasured)" = overlap ]'

lane year
agent year worker claude "$LANE"
row "$TDIR/s1.jsonl" 2027-01-01T10:00:00 y1 1 1 1 1
touch -t 202701011200 "$TDIR/s1.jsonl" # only files changed since <since> are read
check "ISO week at the year boundary" 'tokens_usage_lines 2027-01-01T00:00:00Z | grep -q "2026-W53"'
/bin/rm -rf "$TDIR"

agent gamma worker codex "$LANE"
t="$(task gamma)"
period "$t" gamma 2026-01-04T10:00:00Z 2026-01-04T11:00:00Z
OUT="$(tokens_task_json "$t")"
check "codex" '[ "$(get .unmeasured)" = codex ]'

t="$(task delta)"
u="$(task delta)"
period "$t" delta 2026-01-05T10:00:00Z 2026-01-05T11:00:00Z
period "$u" delta 2026-01-05T10:30:00Z 2026-01-05T12:00:00Z
OUT="$(tokens_task_json "$t")"
check "overlap" '[ "$(get .unmeasured)" = overlap ]'

t="$(task delta)"
OUT="$(tokens_task_json "$t")"
check "never in progress" 'get .unmeasured | grep -q "never in progress"'
check "an unknown task: nothing, non-zero" '! OUT="$(tokens_task_json t999)" && [ -z "$OUT" ]'

t="$(task delta)"
ev "$t" in_progress closed delta 2026-01-06T10:00:00Z
OUT="$(tokens_task_json "$t")"
check "in progress before measuring began" 'get .unmeasured | grep -q "before measuring"'

echo "== open task"
lane eps
agent eps worker claude "$LANE"
t="$(task eps)"
store_task_claim "$t" eps
sql "UPDATE event SET at='2026-01-07T10:00:00Z' WHERE kind='status' AND ref='$t';"
row "$TDIR/s1.jsonl" 2026-01-07T09:00:00 e0 1 1 1 1
row "$TDIR/s1.jsonl" 2026-01-07T10:30:00 e1 4 4 4 4
OUT="$(tokens_task_json "$t")"
check "counted so far" '[ "$(sums)" = "4 4 4 4" ]'
check "and never cached" '[ "$(cached "$t")" = 0 ]'

echo "== the lead: current conversation only"
LEAD_ID=11111111-1111-1111-1111-111111111111
agent lead lead claude "$ROOT" "$LEAD_ID"
RDIR="$WOLFMUX_CLAUDE_PROJECTS/$(slug "$ROOT")"
row "$RDIR/$LEAD_ID.jsonl" 2026-01-08T09:00:00 l0 1 1 1 1
row "$RDIR/$LEAD_ID.jsonl" 2026-01-08T10:30:00 l1 5 5 500 5
row "$RDIR/$LEAD_ID/subagents/agent-b.jsonl" 2026-01-08T10:31:00 l2 1 1 1 1
row "$RDIR/$LEAD_ID.jsonl" 2026-01-08T11:30:00 l3 9 9 9 9
row "$RDIR/someone-else.jsonl" 2026-01-08T10:30:00 h1 70 70 70 70
t="$(task lead)"
period "$t" lead 2026-01-08T10:00:00Z 2026-01-08T11:00:00Z
OUT="$(tokens_task_json "$t")"
check "own conversation and its subagents, not other files of the folder" '[ "$(sums)" = "6 6 501 6" ]'
t="$(task lead)"
period "$t" lead 2026-01-08T08:00:00Z 2026-01-08T08:30:00Z
OUT="$(tokens_task_json "$t")"
check "a span before the conversation began" 'get .unmeasured | grep -q "current conversation"'
t="$(task lead)"
period "$t" lead 2026-01-09T10:00:00Z 2026-01-09T11:00:00Z
OUT="$(tokens_task_json "$t")"
check "a conversation that stopped before the span ended" 'get .unmeasured | grep -q "current conversation"'

echo "== usage lines"
OUT="$(tokens_usage_lines 2026-01-01T00:00:00Z)"
check "labelled estimate" 'printf %s "$OUT" | grep -qi estimate'
check "per week" 'printf %s "$OUT" | grep -q "2026-W02"'
check "by role" 'printf %s "$OUT" | grep -q "lead.*per call" && printf %s "$OUT" | grep -q "worker.*per call"'
check "by model" 'printf %s "$OUT" | grep -q "claude-sonnet-5-5.*%"'
check "unknown conversations of the project folder are shown apart" 'printf %s "$OUT" | grep -q "not tied to a role: 1 call"'
check "codex is named as left out" 'printf %s "$OUT" | grep -qi "codex.*left out"'
check "a since after everything says none" 'tokens_usage_lines 2030-01-01T00:00:00Z | grep -q "no usage"'
check "another team has none" 'tokens_usage_lines 2026-01-01T00:00:00Z other | grep -q "no usage"'
check "the caller keeps its team" 'team_paths default; tokens_usage_lines 2026-01-01T00:00:00Z other >/dev/null; [ "$STATE_DIR" = "$PROJECT_STATE" ]'
check "works under set -euo pipefail" '(set -euo pipefail; tokens_usage_lines 2026-01-01T00:00:00Z; tokens_task_json t1)'

OLD_ID=22222222-2222-2222-2222-222222222222
row "$RDIR/$OLD_ID.jsonl" 2026-01-01T10:00:00 o1 1 1 1 1
printf '{"ts":"2026-01-01T11:00:00Z","type":"restart","role":"lead","detail":"continue %s"}\n' "$OLD_ID" >>"$STATE_DIR/events.jsonl"
OUT="$(tokens_usage_lines 2026-01-01T00:00:00Z)"
check "an earlier lead conversation named in the event log counts as lead" \
  'printf %s "$OUT" | grep -q "^lead: 5 calls" && printf %s "$OUT" | grep -q "not tied to a role: 1 call"'

echo "== schema versions (the real store.sh)"
t="$(task ver)"
sql "UPDATE meta SET schema_version=3;"
check "a later schema works" 'tokens_task_json "$t" | grep -q "never in progress"'
sql "UPDATE meta SET schema_version=1;"
check "schema 1: nothing, non-zero, left as it is" \
  '! OUT="$(tokens_task_json "$t")" && [ -z "$OUT" ] && [ "$(sql "SELECT schema_version FROM meta;")" = 1 ]'
sql "UPDATE meta SET schema_version=2;"
check "schema 2 works" 'tokens_task_json "$t" | grep -q "never in progress"'

echo "== speed: 50 MB of transcript"
lane big
agent big worker claude "$LANE"
t="$(task big)"
period "$t" big 2026-01-10T10:00:00Z 2026-01-10T11:00:00Z
row "$TDIR/s1.jsonl" 2026-01-10T09:00:00 z0 1 1 1 1
row "$TDIR/s1.jsonl" 2026-01-10T12:00:00 z9 1 1 1 1
# the long tail comes before the late row's place in time; the last line must still be late
awk 'BEGIN {
  pad = "x"; for (i = 0; i < 11; i++) pad = pad pad
  for (n = 0; n < 24000; n++) {
    printf "{\"type\":\"user\",\"timestamp\":\"2026-01-10T10:10:00.000Z\",\"text\":\"%s\"}\n", pad
    if (n % 4 == 0) printf "{\"type\":\"assistant\",\"timestamp\":\"2026-01-10T10:10:00.000Z\",\"message\":{\"id\":\"z%d\",\"model\":\"m\",\"content\":\"%s\",\"usage\":{\"input_tokens\":1,\"output_tokens\":1,\"cache_read_input_tokens\":1,\"cache_creation_input_tokens\":1}}}\n", n + 1, pad
  }
}' >>"$TDIR/s1.jsonl"
row "$TDIR/s1.jsonl" 2026-01-10T12:00:01 z10 1 1 1 1
check "the fixture is at least 50 MB" '[ "$(stat -f %z "$TDIR/s1.jsonl")" -ge 50000000 ]'
start=$SECONDS
OUT="$(tokens_task_json "$t")"
took=$((SECONDS - start))
echo "  (read in about ${took}s)"
check "read right" '[ "$(get .input)" = 6000 ]'
check "in under 5 seconds" '[ "$took" -lt 5 ]'

printf '\n%s passed, %s failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]

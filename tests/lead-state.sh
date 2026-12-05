#!/bin/bash
# lead-state.sh: what the tool writes before it swaps a lead's conversation, and what the fresh
# one is given (release 1b, task B). Standalone: own temp directory, own tmux socket, stub
# agents, native store, no bd, no model calls.
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
TOP="$(mktemp -d "${TMPDIR:-/tmp}/wolfmux-ls.XXXXXX")"
export WOLFMUX_HOME="$REPO/config/wolfmux"
export WOLFMUX_BIN_DIR="$REPO/bin"
export WOLFMUX_LAUNCHER_FABLE="$REPO/tests/stub-agent"
export WOLFMUX_LAUNCHER_GLM53="$REPO/tests/stub-agent"
unset WOLFMUX_ROOT TEAM_ROLE BEADS_ACTOR WOLFMUX_IDENTITY WOLFMUX_NOTIFY WOLFMUX_SPLASH WOLFMUX_METERED TMUX TMUX_PANE
unset WOLFMUX_TEAM WOLFMUX_TEAM_ARG WOLFMUX_SESSION WOLFMUX_WORKTREE WOLFMUX_BRANCH WOLFMUX_MODEL WOLFMUX_EXTRA_SETTINGS
unset WOLFMUX_RUN_DIR WOLFMUX_MAIL_BODY_MAX WOLFMUX_INBOX_CLIENTS BEADS_DIR
export WOLFMUX_STORE=native
export WOLFMUX_DATA="$TOP/data"
export WOLFMUX_TMUX_SOCKET="wolfmux-ls-$$"
export WOLFMUX_CLAUDE_PROJECTS="$TOP/claude-projects"
export WOLFMUX_CODEX_SESSIONS="$TOP/codex-sessions"
JQ="$(command -v jq)"
teamctl() { "$REPO/bin/teamctl" "$@"; }
as() {
  local role="$1"
  shift
  BEADS_ACTOR="$role" TEAM_ROLE="$role" "$REPO/tests/in-pane" "$@"
}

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

cleanup() {
  tmux -L "$WOLFMUX_TMUX_SOCKET" kill-server >/dev/null 2>&1
  /bin/rm -f "${TMUX_TMPDIR:-/tmp}/tmux-$(id -u)/$WOLFMUX_TMUX_SOCKET"
  /bin/rm -rf "$TOP"
}
trap cleanup EXIT

hook() { # <role> <event> <json>
  printf '%s' "$3" | BEADS_ACTOR="$1" TEAM_ROLE="$1" WOLFMUX_RUN_DIR="$STATE/run/$1" "$REPO/tests/in-pane" _hook "$2"
}
context_of() { "$JQ" -r '.hookSpecificOutput.additionalContext // empty' 2>/dev/null; }
chars() { python3 -c 'import sys; print(len(sys.argv[1]))' "$1"; }
has_id() { printf '%s\n' "$1" | grep -qE "(^|[^A-Za-z0-9])$2([^A-Za-z0-9]|$)"; }
unread() { /usr/bin/sqlite3 "$DB" "select status from msg where id=${1#m};"; }
approval() { # <id> <role> <tool> <status>
  /bin/mkdir -p "$STATE/approvals"
  "$JQ" -n --arg id "$1" --arg role "$2" --arg tool "$3" --arg s "$4" \
    '{id:$id, role:$role, tool:$tool, status:$s, created_epoch:1}' >"$STATE/approvals/$1.json"
}
swap_pending() { : >"$STATE/run/lead/memory/lead-swap.pending"; }

# unit <command>: the modules sourced, the store replaced by $TASKS and $INBOX (JSON files)
unit() {
  (
    set -euo pipefail
    for module in provider-env common registry tmuxctl worktree beads policy agents inbox hooks store approvals mail ledger; do
      . "$WOLFMUX_HOME/lib/$module.sh"
    done
    JQ_BIN="$JQ"
    store_kind() { echo native; }
    store_tasks_json() { [ -n "${TASKS:-}" ] || return 1; /bin/cat "$TASKS"; }
    store_inbox_json() { /bin/cat "$INBOX"; }
    PROJECT_STATE="$U" STATE_DIR="$U" TEAM=default
    eval "$1"
  )
}
# rows <n> <prefix> <type> <title-chars>
rows() {
  python3 -c '
import json, sys
n, p, t, w = int(sys.argv[1]), sys.argv[2], sys.argv[3], int(sys.argv[4])
print(json.dumps([{"id": "%s%d" % (p, i), "issue_type": t, "status": "open", "assignee": "backend" if t == "task" else "lead",
  "created_by": "backend", "title": "T" * w, "created_at": "2026-01-01T%05d" % i} for i in range(1, n + 1)]))' "$@"
}
all_ids() { # <text> <prefix> <n>
  local i
  for i in $(seq 1 "$3"); do has_id "$1" "$2$i" || return 1; done
}

echo "== lead_state_text, unit"
U="$TOP/unit"
/bin/mkdir -p "$U/run/lead"
rows 200 t task 80 >"$TOP/t200.json"
echo '[]' >"$TOP/none.json"
OUT="$(TASKS="$TOP/t200.json" INBOX="$TOP/none.json" unit 'lead_state_text default')"
rc=$?
check "200 tasks: exit 0, at most 4500 characters" '[ "$rc" = 0 ] && [ "$(chars "$OUT")" -le 4500 ]'
check "200 tasks: every id is there" 'all_ids "$OUT" t 200'
rows 3000 t task 80 >"$TOP/t3000.json"
rows 5 m message 80 >"$TOP/m5.json"
OUT="$(TASKS="$TOP/t3000.json" INBOX="$TOP/m5.json" unit 'lead_state_text default')"
rc=$?
check "3000 tasks: never blocks on size, at most 4500 characters" '[ "$rc" = 0 ] && [ "$(chars "$OUT")" -le 4500 ]'
check "3000 tasks: the newest are listed, then how many more" \
  'has_id "$OUT" t3000 && ! has_id "$OUT" t1 && printf "%s" "$OUT" | grep -qE "^[0-9]+ more: teamctl tasks$"'
check "3000 tasks: the messages still all show" 'all_ids "$OUT" m 5'
check "a store that does not answer: exit 1" '! TASKS= INBOX="$TOP/none.json" unit "lead_state_text default"'
echo 'not json' >"$TOP/bad.json"
check "an inbox that is not JSON: exit 1" '! TASKS="$TOP/t200.json" INBOX="$TOP/bad.json" unit "lead_state_text default"'

rows 600 m message 80 >"$TOP/m600.json"
/bin/mkdir -p "$U/approvals"
for i in 1 2; do
  "$JQ" -n --arg id "A$i" '{id:$id, role:"backend", tool:"Bash", status:"pending", created_epoch:1}' >"$U/approvals/A$i.json"
done
OUT="$(TASKS="$TOP/t3000.json" INBOX="$TOP/m5.json" unit 'lead_state_text default')"
check "3000 tasks, 2 approvals, 5 messages: every approval and message id is there" \
  'has_id "$OUT" A1 && has_id "$OUT" A2 && all_ids "$OUT" m 5 && [ "$(chars "$OUT")" -le 4500 ]'
OUT="$(TASKS="$TOP/t3000.json" INBOX="$TOP/m600.json" unit 'lead_state_text default')"
rc=$?
check "600 messages: only tasks are cut, never an approval or a message id" \
  '[ "$rc" = 0 ] && has_id "$OUT" A1 && has_id "$OUT" A2 && all_ids "$OUT" m 600 && [ "$(chars "$OUT")" -le 4500 ] && printf "%s" "$OUT" | grep -qE "^[0-9]+ more: teamctl tasks$"'
echo 'not json' >"$U/approvals/A3.json"
: >"$U/approvals/A4.json"
OUT="$(TASKS="$TOP/none.json" INBOX="$TOP/none.json" unit 'lead_state_text default')"
check "an approval file that is not JSON, or empty, is listed as unreadable" \
  'printf "%s\n" "$OUT" | grep -qx "A3 (unreadable)" && printf "%s\n" "$OUT" | grep -qx "A4 (unreadable)"'
/bin/rm -rf "${U:?}/approvals"

BADRUN="$U/teams/bad name/run/lead"
/bin/mkdir -p "$BADRUN/memory"
: >"$BADRUN/memory/lead-swap.pending"
OUT="$(HOOK_RUN="$BADRUN" HOOK_ROLE=lead unit 'hook_input() { echo sid; }; hook_context() { printf "%s\n" "$1"; }; ledger_fresh_start' 2>/dev/null)"
check "a team that cannot be resolved: says the store did not answer, and keeps the marker" \
  'printf "%s" "$OUT" | grep -q "the store did not answer" && [ -e "$BADRUN/memory/lead-swap.pending" ]'

echo "== a real team"
PROJECT="$TOP/project"
/bin/mkdir -p "$PROJECT"
cd "$PROJECT" || exit 1
git init -q -b main
echo hello >README.md
git add -A
git -c user.name=t -c user.email=t@example.invalid commit -qm initial
teamctl start fable --no-attach --skip-beads >/dev/null 2>&1
teamctl spawn backend glm53 --no-kickoff >/dev/null 2>&1
sleep 1
STATE="$(ls -d "$WOLFMUX_DATA"/state/* | head -1)"
DB="$(ls "$STATE"/*.db 2>/dev/null | head -1)"
last_id() { tail -1 | sed -E 's/^task ([^ ]+) ->.*/\1/'; }
T1="$(teamctl task backend "Open one" -d b | last_id)"
T2="$(teamctl task backend "Open two" -d b | last_id)"
T3="$(teamctl task backend "Open three" -d b | last_id)"
T4="$(teamctl task backend "Finished" -d b | last_id)"
teamctl close "$T4" -r "done" >/dev/null 2>&1
hook lead SessionStart '{"source":"startup"}' >/dev/null
sleep 1
teamctl remember "a team note that must not come back" --key note1 >/dev/null 2>&1
python3 -c 'print("BIGBODY " * 40000)' >"$TOP/big.txt"
as backend send lead "first" "hello one" >/dev/null 2>&1
as backend send lead "huge" --body-file "$TOP/big.txt" >/dev/null 2>&1
as backend send lead "third" "hello three" >/dev/null 2>&1
sleep 1
M1="m$(/usr/bin/sqlite3 "$DB" "select id from msg where subject='first';")"
M2="m$(/usr/bin/sqlite3 "$DB" "select id from msg where subject='huge';")"
M3="m$(/usr/bin/sqlite3 "$DB" "select id from msg where subject='third';")"
approval A1 backend Bash pending
approval A2 backend Edit pending
approval A3 backend Write approved
printf '# checkpoint x\nrole: lead\n\n' >"$STATE/run/lead/memory/checkpoint.md"
for i in $(seq 1 15); do echo "step $i of the plan" >>"$STATE/run/lead/memory/checkpoint.md"; done
check "setup: three messages are unread" '[ "$(unread "$M1")$(unread "$M2")$(unread "$M3")" = openopenopen ]'

# the other starts, with and without the marker: it is only for startup
norm() { sed -E 's/[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]+Z/TIME/g'; }
/bin/cp -R "$STATE" "$TOP/state.keep"
restore_state() { /bin/rm -rf "${STATE:?}" && /bin/cp -Rp "${TOP:?}/state.keep" "${STATE:?}"; }
for src in resume compact; do
  restore_state
  PLAIN="$(hook lead SessionStart "{\"source\":\"$src\"}" | context_of | norm)"
  restore_state
  swap_pending
  MARKED="$(hook lead SessionStart "{\"source\":\"$src\"}" | context_of | norm)"
  check "$src: the marker changes nothing" '[ -n "$PLAIN" ] && [ "$PLAIN" = "$MARKED" ]'
done
restore_state
swap_pending
W="$(hook backend SessionStart '{"source":"startup"}' | context_of)"
check "a worker is never given the lead state" '! printf "%s" "$W" | grep -q "wolfmux lead state"'
restore_state
PLAIN="$(hook lead SessionStart '{"source":"startup"}' | context_of)"
check "startup without the marker: as before (notes, no state)" \
  'printf "%s" "$PLAIN" | grep -q "a team note" && ! printf "%s" "$PLAIN" | grep -q "wolfmux lead state"'

restore_state
swap_pending
OUT="$(hook lead SessionStart '{"source":"startup","session_id":"new-sid-1"}' | context_of)"
check "rotated start: at most 9000 characters" '[ -n "$OUT" ] && [ "$(chars "$OUT")" -le 9000 ]'
for id in "$T1" "$T2" "$T3" "$M1" "$M2" "$M3" A1 A2; do
  check "rotated start: $id is there" 'has_id "$OUT" "$id"'
done
check "rotated start: the decided approval is not" '! has_id "$OUT" A3'
check "rotated start: the done task is listed as done" 'printf "%s" "$OUT" | grep -q "^$T4 backend"'
pos() { printf '%s\n' "$OUT" | grep -nE "$1" | head -1 | cut -d: -f1; }
check "rotated start: state, then checkpoint, then mail" \
  '[ "$(pos "wolfmux lead state")" -lt "$(pos "step 1 of the plan")" ] && [ "$(pos "step 1 of the plan")" -lt "$(pos "MESSAGE $M1 ")" ]'
check "rotated start: ten lines of the checkpoint, with its age" \
  'printf "%s" "$OUT" | grep -q "step 10 of" && ! printf "%s" "$OUT" | grep -q "step 11 of" && printf "%s" "$OUT" | grep -qE "checkpoint, written [0-9]+"'
check "rotated start: no team notes" '! printf "%s" "$OUT" | grep -qE "a team note|wolfmux memory\] What"'
check "rotated start: the bodies of the small messages" 'printf "%s" "$OUT" | grep -q "hello one" && printf "%s" "$OUT" | grep -q "hello three"'
check "rotated start: the huge body is not shown" '! printf "%s" "$OUT" | grep -q BIGBODY'
sleep 1
check "rotated start: shown messages are read, the huge one stays unread" \
  '[ "$(unread "$M1")" = closed ] && [ "$(unread "$M3")" = closed ] && [ "$(unread "$M2")" = open ]'
check "rotated start: the marker is used up and the new conversation named" \
  '[ ! -e "$STATE/run/lead/memory/lead-swap.pending" ] && [ "$(cat "$STATE/run/lead/memory/lead-swap.started")" = new-sid-1 ]'
check "rotated start: records when the conversation began" '[ -s "$STATE/run/lead/ledger-began" ]'

printf '\n%d passed, %d failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]

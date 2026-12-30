#!/bin/bash
# tasks.sh — standalone test of `teamctl task` / `done` / `blocked`, the Stop reminder
# (tasks_hook), and the new kickoff text. No model is called.
#
# Fully isolated from any team you have running: its own tmux socket (wolfmux-tasks-<pid>),
# its own state directory, a throwaway git repository, and stub agents instead of real
# CLIs. Needs tmux, git, jq, and a real `bd` (these commands shell out to it); without one
# installed this file reports and exits 0 rather than failing a check it cannot run.
#
#   tests/tasks.sh
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/wolfmux-tasks.XXXXXX")"
export WOLFMUX_HOME="$REPO/config/wolfmux"
export WOLFMUX_BIN_DIR="$REPO/bin"
export WOLFMUX_DATA="$WORK/data"
export WOLFMUX_TMUX_SOCKET="wolfmux-tasks-$$"
export WOLFMUX_LAUNCHER_ASTRA="$REPO/tests/stub-agent"
export WOLFMUX_LAUNCHER_GLM53="$REPO/tests/stub-agent"
export WOLFMUX_LAUNCHER_FLASH="$REPO/tests/stub-agent"
export WOLFMUX_CLAUDE_PROJECTS="$WORK/claude-projects"
export WOLFMUX_CODEX_SESSIONS="$WORK/codex-sessions"
unset WOLFMUX_ROOT TEAM_ROLE BEADS_ACTOR WOLFMUX_NOTIFY WOLFMUX_SPLASH WOLFMUX_METERED TMUX TMUX_PANE
unset WOLFMUX_TEAM WOLFMUX_TEAM_ARG WOLFMUX_SESSION WOLFMUX_WORKTREE WOLFMUX_BRANCH WOLFMUX_MODEL WOLFMUX_EXTRA_SETTINGS
teamctl() { "$REPO/bin/teamctl" "$@"; }

# last_task_id — pulls <id> out of cmd_task's required last line: "task <id> -> <identity>"
last_task_id() { tail -1 | sed -E 's/^task ([^ ]+) ->.*/\1/'; }

# kickoff_of <role> <identity> <provider> <family> — kickoff_text's exact output, without
# going through a spawned pane (whose stub only echoes the first 200 characters of it).
kickoff_of() {
  (
    for module in provider-env common registry tmuxctl worktree beads policy approvals agents views doctor brand notify layout guard completion hooks mail memory tasks; do
      . "$WOLFMUX_HOME/lib/$module.sh"
    done
    kickoff_text "$1" "$2" "$3" "$4"
  ) 2>/dev/null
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
  /bin/rm -rf "$WORK"
}
trap cleanup EXIT

if ! command -v bd >/dev/null 2>&1; then
  echo "tests/tasks.sh needs bd (Beads) installed; nothing to test here without it."
  exit 0
fi

PROJECT="$WORK/project"
/bin/mkdir -p "$PROJECT"
cd "$PROJECT" || exit 1
git init -q -b main
echo hello >README.md
git add -A
git -c user.name=t -c user.email=t@example.invalid commit -qm "initial commit"

teamctl start astra --no-attach --init-beads >/dev/null 2>&1
teamctl spawn backend glm53 >/dev/null 2>&1
sleep 1
BACKEND_DIR="$(teamctl status --json | "$(command -v jq)" -r '[.agents[] | select(.role == "backend")][0].workdir')"

echo "== teamctl task"
T1="$(teamctl task backend "First task" -d "body text" -p 1 | last_task_id)"
check "task: creates a bead, assignee is the role's identity, priority stored" \
  'bd show "$T1" --json | jq -e ".[0].assignee == \"backend\" and .[0].priority == 1 and .[0].issue_type == \"task\""'
T2="$(teamctl task backend "Second task" -d "after first" --after "$T1" | last_task_id)"
check "task: --after wires a dependency (T2 depends on T1)" 'bd dep list "$T2" | grep -q "$T1"'
check "task: a worker cannot create one (exit 77)" 'TEAM_ROLE=backend teamctl task backend "nope" -d x; [ $? -eq 77 ]'
check "task: an invalid --after bead id is a usage error (64)" 'teamctl task backend "x" -d x --after "bad!id"; [ $? -eq 64 ]'
check "task: a priority outside 0-4 is a usage error (64)" 'teamctl task backend "x" -d x -p 9; [ $? -eq 64 ]'

echo "== teamctl task --spawn"
SPAWN_OUT="$(teamctl task newrole "Spawn me" -d x --spawn glm53 2>&1)"
check "task --spawn: a new role gets spawned" 'printf "%s" "$SPAWN_OUT" | grep -q "^spawned:   newrole"'
check "task --spawn: the role now exists" 'teamctl status --json | jq -e "[.agents[] | select(.role == \"newrole\")] | length == 1"'
AGAIN_OUT="$(teamctl task backend "Already running" -d x --spawn glm53 2>&1)"
check "task --spawn: a no-op line when the role is already running" 'printf "%s" "$AGAIN_OUT" | grep -q "spawn ignored"'

echo "== teamctl done"
DONE_ID="$(teamctl task backend "Do the thing" -d body | last_task_id)"
BEADS_ACTOR=backend TEAM_ROLE=backend bd update "$DONE_ID" --claim >/dev/null 2>&1
echo wip >"$BACKEND_DIR/wip.txt"
check "done: refuses a dirty worktree" 'TEAM_ROLE=backend teamctl done --task "$DONE_ID" "Summary"; [ $? -ne 0 ] && [ -z "$(bd show "$DONE_ID" --json | jq -r ".[0].status")" -o "$(bd show "$DONE_ID" --json | jq -r ".[0].status")" = "in_progress" ]'
(cd "$BACKEND_DIR" && git add -A && git -c user.name=w -c user.email=w@example.invalid commit -qm "did the thing")
DONE_OUT="$(BEADS_ACTOR=backend TEAM_ROLE=backend teamctl done --task "$DONE_ID" "Summary line" --tests "tests/foo.sh: 3 passed" 2>&1)"
check "done: reports what it sent and closed" 'printf "%s" "$DONE_OUT" | grep -q "^sent: Done: Do the thing -> lead$" && printf "%s" "$DONE_OUT" | grep -q "^closed: $DONE_ID$"'
check "done: the task is closed" 'bd show "$DONE_ID" --json | jq -e ".[0].status == \"closed\""'
MSG_ID="$(bd list --assignee lead --all --include-infra --json | jq -r '[.[] | select(.title == "Done: Do the thing")][0].id')"
MSG_DESC="$(bd show "$MSG_ID" --json | jq -r '.[0].description')"
REPORT_FILE="$(ls -d "$WOLFMUX_DATA"/state/* | head -1)/reports/$DONE_ID.md"
check "done: the report file has the summary, the tests line, the branch, and a commit count (ADR-0040)" \
  'grep -q "^Summary line$" "$REPORT_FILE" && grep -q "tests/foo.sh: 3 passed" "$REPORT_FILE" && grep -q "^branch: " "$REPORT_FILE" && grep -Eq "^commits \([0-9]+\):" "$REPORT_FILE"'
check "done: the lead's message is the short notice: summary, tests line, the report's path, already read" \
  'printf "%s" "$MSG_DESC" | grep -q "^Summary line$" && printf "%s" "$MSG_DESC" | grep -q "tests/foo.sh: 3 passed" && printf "%s" "$MSG_DESC" | grep -qF "full report: $REPORT_FILE" && [ "${#MSG_DESC}" -le 585 ] && bd show "$MSG_ID" --json | jq -e ".[0].status == \"closed\""'
check "done: the report replies to the task" 'bd dep list "$MSG_ID" | grep -q "$DONE_ID"'
check "done: the task is closed with the short commit sha in the reason (bd show, plain text)" \
  'cd "$BACKEND_DIR" && bd show "$DONE_ID" 2>&1 | grep -q "$(git rev-parse --short HEAD)"'

DONE_ID2="$(teamctl task backend "Second open task" -d x | last_task_id)"
BEADS_ACTOR=backend TEAM_ROLE=backend bd update "$DONE_ID2" --claim >/dev/null 2>&1
DONE_ID3="$(teamctl task backend "Third open task" -d x | last_task_id)"
BEADS_ACTOR=backend TEAM_ROLE=backend bd update "$DONE_ID3" --claim >/dev/null 2>&1
check "done: two in_progress tasks and no id given exits 64 and lists both" \
  'out="$(TEAM_ROLE=backend teamctl done "Which one" 2>&1)"; rc=$?; [ $rc -eq 64 ] && printf "%s" "$out" | grep -q "$DONE_ID2" && printf "%s" "$out" | grep -q "$DONE_ID3"'
echo wip2 >"$BACKEND_DIR/wip2.txt"
check "done: --allow-dirty closes despite an uncommitted file" \
  'BEADS_ACTOR=backend TEAM_ROLE=backend teamctl done "$DONE_ID2" "closing with dirt" --allow-dirty && bd show "$DONE_ID2" --json | jq -e ".[0].status == \"closed\""'
(cd "$BACKEND_DIR" && git add -A && git -c user.name=w -c user.email=w@example.invalid commit -qm "the dirt, committed")

echo "== teamctl blocked"
BLOCK_OUT="$(TEAM_ROLE=backend teamctl blocked "$DONE_ID3" "waiting on the lead" 2>&1)"
check "blocked: sets status, appends the reason as a note, and tells the lead" \
  'bd show "$DONE_ID3" --json | jq -e ".[0].status == \"blocked\"" && bd show "$DONE_ID3" --json | jq -r ".[0].notes // empty" | grep -q "waiting on the lead" && printf "%s" "$BLOCK_OUT" | grep -q "^sent: Blocked: Third open task -> lead$" && printf "%s" "$BLOCK_OUT" | grep -q "^blocked: $DONE_ID3$"'
BMSG_ID="$(bd list --assignee lead --status open --include-infra --json | jq -r '[.[] | select(.title == "Blocked: Third open task")][0].id')"
check "blocked: the message replies to the task" 'bd dep list "$BMSG_ID" | grep -q "$DONE_ID3"'

echo "== Stop hook: nobody stops with work forgotten"
teamctl spawn hooker glm53 --no-kickoff >/dev/null 2>&1
sleep 1
HOOK_ID="$(teamctl task hooker "Hook task" -d x | last_task_id)"
BEADS_ACTOR=hooker TEAM_ROLE=hooker bd update "$HOOK_ID" --claim >/dev/null 2>&1
HOOK_DIR="$WORK/run-hooker"
/bin/mkdir -p "$HOOK_DIR/mail" "$HOOK_DIR/memory"
# v1.24.0: run from inside the agent's own pane (tests/in-pane), as the CLI runs it. A Stop hook
# answers only a process that passes v1.23.0's pane proof (lib/inbox.sh _inbox_hook_ready).
OUT1="$(printf '{}' | TEAM_ROLE=hooker WOLFMUX_RUN_DIR="$HOOK_DIR" "$REPO/tests/in-pane" _hook Stop)"
check "stop hook: reminds once about the in_progress task" \
  'printf "%s" "$OUT1" | grep -q "$HOOK_ID" && printf "%s" "$OUT1" | grep -q "teamctl done"'
OUT2="$(printf '{}' | TEAM_ROLE=hooker WOLFMUX_RUN_DIR="$HOOK_DIR" "$REPO/tests/in-pane" _hook Stop)"
check "stop hook: silent the second time (marker already written)" '[ -z "$OUT2" ]'

teamctl spawn hooker2 glm53 --no-kickoff >/dev/null 2>&1
sleep 1
HOOK_ID2="$(teamctl task hooker2 "Unclaimed task" -d x | last_task_id)"
HOOK2_DIR="$WORK/run-hooker2"
/bin/mkdir -p "$HOOK2_DIR/mail" "$HOOK2_DIR/memory"
OUT3="$(printf '{}' | TEAM_ROLE=hooker2 WOLFMUX_RUN_DIR="$HOOK2_DIR" "$REPO/tests/in-pane" _hook Stop)"
check "stop hook: an open, unclaimed task is pointed out once" \
  'printf "%s" "$OUT3" | grep -q "$HOOK_ID2" && printf "%s" "$OUT3" | grep -q "Claim it and start"'
OUT4="$(printf '{}' | TEAM_ROLE=hooker2 WOLFMUX_RUN_DIR="$HOOK2_DIR" "$REPO/tests/in-pane" _hook Stop)"
check "stop hook: silent the second time for the open task too" '[ -z "$OUT4" ]'

HOOK3_DIR="$WORK/run-hooker3"
/bin/mkdir -p "$HOOK3_DIR/mail" "$HOOK3_DIR/memory"
OUT5="$(printf '{"stop_hook_active": true}' | TEAM_ROLE=hooker WOLFMUX_RUN_DIR="$HOOK3_DIR" teamctl _hook Stop)"
check "stop hook: stop_hook_active silences it" '[ -z "$OUT5" ]'

LEAD_DIR="$WORK/run-lead"
/bin/mkdir -p "$LEAD_DIR/mail" "$LEAD_DIR/memory"
OUT6="$(printf '{}' | TEAM_ROLE=lead WOLFMUX_RUN_DIR="$LEAD_DIR" teamctl _hook Stop)"
check "stop hook: the lead is never reminded" '[ -z "$OUT6" ]'

NOBD_HOME="$WORK/no-bd-home"
/bin/mkdir -p "$NOBD_HOME"
NOBD_PATH="$(dirname "$(command -v tmux)"):$(dirname "$(command -v git)"):$(dirname "$(command -v jq)"):/usr/bin:/bin"
NOBD_DIR="$WORK/run-nobd"
/bin/mkdir -p "$NOBD_DIR/mail" "$NOBD_DIR/memory"
check "stop hook: bd unavailable (PATH and HOME without it) is silent and exits 0" \
  'out="$(printf "{}" | HOME="$NOBD_HOME" PATH="$NOBD_PATH" TEAM_ROLE=hooker WOLFMUX_RUN_DIR="$NOBD_DIR" teamctl _hook Stop)"; rc=$?; [ -z "$out" ] && [ "$rc" -eq 0 ]'

echo "== kickoff text"
KICKOFF_CLAUDE="$(kickoff_of backend review.backend "" claude)"
check "kickoff (Claude family): no longer tells the worker to run bd list" '! printf "%s" "$KICKOFF_CLAUDE" | grep -q "bd list --assignee"'
check "kickoff (Claude family): says to claim first, and not to start over if restarted mid-task" \
  'printf "%s" "$KICKOFF_CLAUDE" | grep -q "teamctl claim <id>" && printf "%s" "$KICKOFF_CLAUDE" | grep -q "do not start over" && printf "%s" "$KICKOFF_CLAUDE" | grep -q "teamctl diff backend --commits"'
check "kickoff (Claude family): falls back to teamctl mail when nothing was shown above" 'printf "%s" "$KICKOFF_CLAUDE" | grep -q "teamctl mail"'

KICKOFF_CODEX="$(kickoff_of backend review.backend "" codex)"
check "kickoff (Codex): names teamctl mail instead of bd list + bd show" \
  'printf "%s" "$KICKOFF_CODEX" | grep -q "run \`teamctl mail\`" && ! printf "%s" "$KICKOFF_CODEX" | grep -q "bd list --assignee" && ! printf "%s" "$KICKOFF_CODEX" | grep -q "bd show"'
check "kickoff (Codex): still says not to start over if restarted mid-task" 'printf "%s" "$KICKOFF_CODEX" | grep -q "do not start over"'

echo "== native store: done and blocked"
# A second project, on the native store (a new project with no --init-beads), with its own
# lead and two workers. Every read goes through teamctl show --json or the store file.
NPROJECT="$WORK/nproject"
/bin/mkdir -p "$NPROJECT"
(cd "$NPROJECT" && git init -q -b main && echo hello >README.md && git add -A &&
  git -c user.name=t -c user.email=t@example.invalid commit -qm "initial commit")
cd "$NPROJECT" || exit 1
teamctl start astra --no-attach >/dev/null 2>&1
teamctl spawn nworker glm53 --no-kickoff >/dev/null 2>&1
sleep 1
NDB="$(teamctl store | sed -n 's/^store: native  (\(.*\))$/\1/p')"
nstatus() { teamctl show "$1" --json | jq -r '.status'; }
lead_reports() { sqlite3 "$NDB" "SELECT COUNT(*) FROM msg WHERE recipient='lead' AND subject LIKE '$1%';"; }
check "native: the second project is on the native store" '[ -f "$NDB" ]'

N_MSG="$(teamctl send nworker "a note" "not a task" 2>/dev/null | tail -1)"
N_BEFORE="$(lead_reports "Done:")"
check "native done: a message id is refused, and the lead gets no Done report for it" \
  '! TEAM_ROLE=nworker teamctl done "$N_MSG" "not a task" --allow-dirty && [ "$(lead_reports "Done:")" = "$N_BEFORE" ]'

# Riley 1: done and blocked belong to the task's assignee.
teamctl spawn nqa glm53 --no-kickoff >/dev/null 2>&1
sleep 1
NQA_ID="$(teamctl task nqa "QA task" -d x | last_task_id)"
TEAM_ROLE=nqa BEADS_ACTOR=nqa teamctl claim "$NQA_ID" >/dev/null 2>&1
N_BEFORE="$(lead_reports "Done:")"
STEAL_OUT="$(TEAM_ROLE=nworker teamctl done "$NQA_ID" "stolen" --allow-dirty 2>&1)"
check "native done: another agent's task is refused, stays in_progress, and no report goes out" \
  '! printf "%s" "$STEAL_OUT" | grep -q "^closed:" && [ "$(nstatus "$NQA_ID")" = in_progress ] && [ "$(lead_reports "Done:")" = "$N_BEFORE" ] && printf "%s" "$STEAL_OUT" | grep -q "assigned to nqa"'
check "native blocked: another agent's task is refused and its status stays" \
  '! TEAM_ROLE=nworker teamctl blocked "$NQA_ID" "not mine" && [ "$(nstatus "$NQA_ID")" = in_progress ] && [ "$(lead_reports "Blocked:")" = 0 ]'
NW_WAIT="$(teamctl task nworker "Waiting task" -d x --after "$NQA_ID" | last_task_id)"
WAIT_OUT="$(TEAM_ROLE=nworker teamctl done "$NW_WAIT" "too early" --allow-dirty 2>&1)"
check "native done: a task still waiting on a blocker is refused, naming the blocker" \
  '[ "$(nstatus "$NW_WAIT")" = open ] && printf "%s" "$WAIT_OUT" | grep -q "waiting on unclosed blockers: $NQA_ID"'
NW_ONE="$(teamctl task nworker "Once only" -d x | last_task_id)"
TEAM_ROLE=nworker BEADS_ACTOR=nworker teamctl claim "$NW_ONE" >/dev/null 2>&1
TEAM_ROLE=nworker teamctl done "$NW_ONE" "first" --allow-dirty >/dev/null 2>&1
N_AFTER_ONE="$(lead_reports "Done: Once only")"
AGAIN2_OUT="$(TEAM_ROLE=nworker teamctl done "$NW_ONE" "second" --allow-dirty 2>&1)"
check "native done: a closed task is refused the second time, no second report" \
  '[ "$N_AFTER_ONE" = 1 ] && [ "$(lead_reports "Done: Once only")" = 1 ] && printf "%s" "$AGAIN2_OUT" | grep -q "already closed"'
# Riley N1 (v1.24.0 review): the lead's exemption goes through the pane proof (is_manager). A process
# outside any pane that claims TEAM_ROLE=lead is refused (77) on another agent's task; the lead in its pane is not.
check "native done: TEAM_ROLE=lead outside any pane is refused (77) on a worker's task, which stays in_progress" \
  'TEAM_ROLE=lead teamctl done "$NQA_ID" "not the lead" --allow-dirty; [ $? -eq 77 ] && [ "$(nstatus "$NQA_ID")" = in_progress ]'
check "native blocked: TEAM_ROLE=lead outside any pane is refused (77) on a worker's task, which stays in_progress" \
  'TEAM_ROLE=lead teamctl blocked "$NQA_ID" "not the lead"; [ $? -eq 77 ] && [ "$(nstatus "$NQA_ID")" = in_progress ]'
check "native done: the lead in its own pane may still close a worker's task with done" \
  'TEAM_ROLE=lead "$REPO/tests/in-pane" done "$NQA_ID" "lead closes it" --allow-dirty && [ "$(nstatus "$NQA_ID")" = closed ]'

# #107: with no id, done and blocked pick the caller's ONE open task, and only when it is claimed.
# A standing task in progress next to a new open one is two tasks: nothing is guessed.
NW_A="$(teamctl task nworker "Standing task" -d x | last_task_id)"
TEAM_ROLE=nworker BEADS_ACTOR=nworker teamctl claim "$NW_A" >/dev/null 2>&1
N_BEFORE="$(lead_reports "Done:")"
TWO_OUT="$(TEAM_ROLE=nworker teamctl done "no id given" --allow-dirty 2>&1)"; TWO_RC=$?
check "#107 done: an in_progress task and a new open one, no id: exit 64, lists both, closes nothing" \
  '[ "$TWO_RC" = 64 ] && printf "%s" "$TWO_OUT" | grep -q "$NW_A" && printf "%s" "$TWO_OUT" | grep -q "$NW_WAIT" && printf "%s" "$TWO_OUT" | grep -q "teamctl done --task" && [ "$(nstatus "$NW_A")" = in_progress ] && [ "$(nstatus "$NW_WAIT")" = open ] && [ "$(lead_reports "Done:")" = "$N_BEFORE" ]'
TWOB_OUT="$(TEAM_ROLE=nworker teamctl blocked "no id given" 2>&1)"; TWOB_RC=$?
check "#107 blocked: the same two tasks, no id: exit 64, lists both, marks nothing" \
  '[ "$TWOB_RC" = 64 ] && printf "%s" "$TWOB_OUT" | grep -q "$NW_A" && printf "%s" "$TWOB_OUT" | grep -q "$NW_WAIT" && [ "$(nstatus "$NW_A")" = in_progress ] && [ "$(nstatus "$NW_WAIT")" = open ]'
check "#107 done: --task <id> names the task, and only that one is closed" \
  'TEAM_ROLE=nworker teamctl done --task "$NW_A" "named" --allow-dirty && [ "$(nstatus "$NW_A")" = closed ] && [ "$(nstatus "$NW_WAIT")" = open ]'
check "#107 done: --task takes a valid id only (64)" 'TEAM_ROLE=nworker teamctl done --task "bad!id" "x" --allow-dirty; [ $? -eq 64 ]'
ONLY_OUT="$(TEAM_ROLE=nworker teamctl done "only open, not claimed" --allow-dirty 2>&1)"; ONLY_RC=$?
check "#107 done: one open task that is not claimed is refused (64) and the message says claim it" \
  '[ "$ONLY_RC" = 64 ] && printf "%s" "$ONLY_OUT" | grep -q "teamctl claim $NW_WAIT" && [ "$(nstatus "$NW_WAIT")" = open ]'
TEAM_ROLE=nworker BEADS_ACTOR=nworker teamctl claim "$NW_WAIT" >/dev/null 2>&1
check "#107 done: exactly one task, claimed, no id: it is the one closed" \
  'TEAM_ROLE=nworker teamctl done "the single one" --allow-dirty && [ "$(nstatus "$NW_WAIT")" = closed ]'
NW_B="$(teamctl task nworker "Blocked single" -d x | last_task_id)"
TEAM_ROLE=nworker BEADS_ACTOR=nworker teamctl claim "$NW_B" >/dev/null 2>&1
check "#107 blocked: exactly one task, claimed, no id: it is the one marked blocked" \
  'TEAM_ROLE=nworker teamctl blocked "stuck" && [ "$(nstatus "$NW_B")" = blocked ]'
NW_C="$(teamctl task nworker "Blocked named" -d x | last_task_id)"
check "#107 blocked: --task <id> names the task; the blocked one stays blocked" \
  'TEAM_ROLE=nworker teamctl blocked --task "$NW_C" "stuck too" && [ "$(nstatus "$NW_C")" = blocked ] && [ "$(nstatus "$NW_B")" = blocked ]'

# t105: teamctl unblock. NW_B and NW_C are blocked by nworker; the clock row stands in for the blocked clock.
sqlite3 "$NDB" "INSERT INTO clock(kind,ref,owner,started_at,stage1_at) VALUES('blocked','$NW_B','lead','2026-01-01T00:00:00Z','2026-01-01T00:20:00Z');"
CLAIM_BLK_OUT="$(TEAM_ROLE=nworker BEADS_ACTOR=nworker teamctl claim "$NW_C" 2>&1)"; CLAIM_BLK_RC=$?
check "t105 claim: a blocked task is still refused, and the message says blocked and names teamctl unblock" \
  '[ "$CLAIM_BLK_RC" != 0 ] && printf "%s" "$CLAIM_BLK_OUT" | grep -q "is blocked" && printf "%s" "$CLAIM_BLK_OUT" | grep -qF "teamctl unblock $NW_C" && [ "$(nstatus "$NW_C")" = blocked ]'
TEAM_ROLE=nqa teamctl unblock "$NW_B" "not mine" >/dev/null 2>&1; STRANGER_RC=$?
check "t105 unblock: a stranger is refused (77) and the task stays blocked" \
  '[ "$STRANGER_RC" = 77 ] && [ "$(nstatus "$NW_B")" = blocked ]'
NW_D="$(teamctl task nworker "Not blocked" -d x | last_task_id)"
TEAM_ROLE=nworker BEADS_ACTOR=nworker teamctl claim "$NW_D" >/dev/null 2>&1
NB_OUT="$(TEAM_ROLE=nworker teamctl unblock "$NW_D" "no need" 2>&1)"; NB_RC=$?
check "t105 unblock: a task that is not blocked is refused (64), names its status, and is left alone" \
  '[ "$NB_RC" = 64 ] && printf "%s" "$NB_OUT" | grep -q "in_progress, not blocked" && [ "$(nstatus "$NW_D")" = in_progress ]'
U_BEFORE="$(lead_reports "Unblocked:")"
TEAM_ROLE=nworker teamctl unblock "$NW_B" "answer came" >/dev/null 2>&1; ASG_RC=$?
check "t105 unblock: the assignee unblocks: in_progress, same assignee, a note, one notice to the lead" \
  '[ "$ASG_RC" = 0 ] && [ "$(nstatus "$NW_B")" = in_progress ] && [ "$(teamctl show "$NW_B" --json | jq -r .assignee)" = nworker ] && teamctl show "$NW_B" --json | grep -q "answer came" && [ "$(lead_reports "Unblocked:")" = "$((U_BEFORE + 1))" ]'
check "t105 unblock: the blocked clock is stopped by the status change" \
  '[ "$(sqlite3 "$NDB" "SELECT stop_why FROM clock WHERE ref=\"$NW_B\"")" = "status blocked->in_progress" ]'
check "t105 unblock: it works on a task that is no longer blocked? no: a second run is refused (64)" \
  'TEAM_ROLE=nworker teamctl unblock "$NW_B"; [ $? -eq 64 ]'
NW_MAIL_BEFORE="$(sqlite3 "$NDB" "SELECT COUNT(*) FROM msg WHERE recipient='nworker' AND subject LIKE 'Unblocked:%';")"
TEAM_ROLE=lead "$REPO/tests/in-pane" unblock "$NW_C" "lead clears it" >/dev/null 2>&1; LEAD_RC=$?
check "t105 unblock: the lead unblocks a worker's task, and the assignee gets one notice" \
  '[ "$LEAD_RC" = 0 ] && [ "$(nstatus "$NW_C")" = in_progress ] && [ "$(teamctl show "$NW_C" --json | jq -r .assignee)" = nworker ] && [ "$(sqlite3 "$NDB" "SELECT COUNT(*) FROM msg WHERE recipient=\"nworker\" AND subject LIKE \"Unblocked:%\";")" = "$((NW_MAIL_BEFORE + 1))" ]'
# t105 round 1: one word alone is the task id when it names a task, else the why.
NW_E="$(teamctl task nworker "Blocked E" -d x | last_task_id)"
NW_F="$(teamctl task nworker "Blocked F" -d x | last_task_id)"
TEAM_ROLE=nworker BEADS_ACTOR=nworker teamctl claim "$NW_E" >/dev/null 2>&1
TEAM_ROLE=nworker BEADS_ACTOR=nworker teamctl claim "$NW_F" >/dev/null 2>&1
TEAM_ROLE=nworker teamctl blocked "$NW_E" "e" >/dev/null 2>&1
TEAM_ROLE=nworker teamctl blocked "$NW_F" "f" >/dev/null 2>&1
TEAM_ROLE=nworker teamctl unblock "$NW_E" >/dev/null 2>&1
check "t105 unblock: one word that is a task id is the id (that task is unblocked, the other stays blocked)" \
  '[ "$(nstatus "$NW_E")" = in_progress ] && [ "$(nstatus "$NW_F")" = blocked ]'
TEAM_ROLE=nworker teamctl unblock --task "$NW_F" "$NW_E" >/dev/null 2>&1
check "t105 unblock: with --task a one-word why that equals a task id stays the why (stored as the note)" \
  '[ "$(nstatus "$NW_F")" = in_progress ] && teamctl show "$NW_F" --json | grep -q "unblocked by nworker: $NW_E"'
NW_G="$(teamctl task nworker "Blocked G" -d x | last_task_id)"
TEAM_ROLE=nworker BEADS_ACTOR=nworker teamctl claim "$NW_G" >/dev/null 2>&1
TEAM_ROLE=nworker teamctl blocked "$NW_G" "g" >/dev/null 2>&1
ML_WHY="$(printf 'line one\nline "two" $HOME `x`\nline three')"
TEAM_ROLE=nworker teamctl unblock --task "$NW_G" "$ML_WHY" >/dev/null 2>&1; ML_RC=$?
check "t105 unblock: a one-word why that is not a task id is the why; a multi-line why is kept in the note and the message" \
  '[ "$ML_RC" = 0 ] && [ "$(nstatus "$NW_G")" = in_progress ] && teamctl show "$NW_G" --json | jq -r ".notes|tostring" | grep -q "line three" && sqlite3 "$NDB" "SELECT body FROM msg WHERE recipient=\"lead\" AND subject LIKE \"Unblocked:%\" ORDER BY rowid DESC LIMIT 1;" | grep -q "line three"'
NW_H="$(teamctl task nworker "Blocked H" -d x | last_task_id)"
TEAM_ROLE=nworker BEADS_ACTOR=nworker teamctl claim "$NW_H" >/dev/null 2>&1
TEAM_ROLE=nworker teamctl blocked "$NW_H" "h" >/dev/null 2>&1
TEAM_ROLE=nworker teamctl unblock "answer came" >/dev/null 2>&1
check "t105 unblock: a lone word that is not a task id is the why; the caller's only blocked task is the one cleared" \
  '[ "$(nstatus "$NW_H")" = in_progress ] && teamctl show "$NW_H" --json | grep -q "unblocked by nworker: answer came"'

# t691: teamctl unblock as the human. human: a COPY of the tree whose operator.sh says yes (as in
# tests/mailgate.sh); this suite itself runs detached, so the real proof says no.
UTREE="$WORK/unblock-tree"
/bin/mkdir -p "$UTREE"
/bin/cp -R "$REPO/bin" "$REPO/config" "$UTREE/"
printf '\noperator_is_human() { return 0; }\noperator_refuse_in_check() { return 0; }\n' >>"$UTREE/config/wolfmux/lib/operator.sh"
human() { env -u TEAM_ROLE -u BEADS_ACTOR -u TMUX -u TMUX_PANE WOLFMUX_HOME="$UTREE/config/wolfmux" WOLFMUX_BIN_DIR="$UTREE/bin" "$UTREE/bin/teamctl" "$@"; }
nblocked() { # <title> — a new task of nworker, blocked; prints its id
  local t
  t="$(teamctl task nworker "$1" -d x | last_task_id)"
  TEAM_ROLE=nworker BEADS_ACTOR=nworker teamctl claim "$t" >/dev/null 2>&1
  TEAM_ROLE=nworker teamctl blocked "$t" "which font?" >/dev/null 2>&1
  printf '%s\n' "$t"
}
nmark() { sqlite3 "$NDB" "SELECT MAX(rowid) FROM event WHERE kind='status' AND ref='$1' AND json_extract(detail,'\$.to')='blocked'"; }
NH_A="$(nblocked "Human A")"
nstore() { sqlite3 "$NDB" .dump; }
NH_BEFORE="$(nstore)"
check "t691 unblock: no agent role and no human terminal is refused (77), whatever the environment claims, and the store is unchanged" \
  '(unset TEAM_ROLE BEADS_ACTOR TMUX TMUX_PANE
    "$REPO/bin/teamctl" unblock "$NH_A" x </dev/null; [ $? = 77 ] || exit 1
    printf x | "$REPO/bin/teamctl" unblock --task "$NH_A" --why-file -; [ $? = 77 ] || exit 1
    BEADS_ACTOR=human WOLFMUX_IDENTITY=human "$REPO/bin/teamctl" unblock "$NH_A" x </dev/null; [ $? = 77 ]) && [ "$(nstore)" = "$NH_BEFORE" ]'
check "t691 unblock: inside a check run it is refused (77)" 'WOLFMUX_IN_CHECK=1 "$REPO/bin/teamctl" unblock "$NH_A" x; [ $? = 77 ]'
check "t691 unblock: the human names the task and gives a reason, else 64 and nothing changes" \
  'for a in "" "$NH_A" "just words"; do human unblock ${a:+"$a"}; [ $? = 64 ] || exit 1; done; human unblock "$NH_A" "  "; [ $? = 64 ] && [ "$(nstore)" = "$NH_BEFORE" ]'
check "t691 unblock: a wrong --if-mark is refused (65), nothing changes" 'human unblock "$NH_A" x --if-mark 1; [ $? = 65 ] && [ "$(nstore)" = "$NH_BEFORE" ]'
NH_WHY="$(printf -- '--use Inter, not $(id)\nand "quotes"')"
NH_OUT="$(printf '%s' "$NH_WHY" | human unblock --task "$NH_A" --if-mark "$(nmark "$NH_A")" --why-file - --via map 2>&1)"; NH_RC=$?
check "t691 unblock: the human unblocks a worker's task; a reason that begins with '-' arrives word for word, from human" \
  '[ "$NH_RC" = 0 ] && [ "$(nstatus "$NH_A")" = in_progress ] && [ "$(teamctl show "$NH_A" --json | jq -r .assignee)" = nworker ] && [ "$(sqlite3 "$NDB" "SELECT body FROM msg WHERE recipient=\"nworker\" AND sender=\"human\" AND subject=\"Unblocked: Human A\"")" = "$NH_WHY" ]'
check "t691 unblock: the lead gets a copy" '[ "$(sqlite3 "$NDB" "SELECT COUNT(*) FROM msg WHERE recipient=\"lead\" AND sender=\"human\" AND subject=\"Unblocked: Human A\"")" = 1 ]'
check "t691 unblock: a second run is refused (64)" 'human unblock "$NH_A" again; [ $? = 64 ]'
NH_B="$(nblocked "Human B")"
BEADS_ACTOR=nworker human unblock "$NH_B" "typed" >/dev/null 2>&1
check "t691 unblock: BEADS_ACTOR does not name the actor" \
  '[ "$(sqlite3 "$NDB" "SELECT actor FROM event WHERE kind=\"task_unblock\" AND ref=\"$NH_B\"")" = human ]'
printf 'from a file' >"$WORK/why"
NH_C="$(nblocked "Human C")"
TEAM_ROLE=nworker teamctl unblock "$NH_C" --why-file "$WORK/why" >/dev/null 2>&1
check "t691 unblock: an agent may use --why-file too, and is still the actor" \
  '[ "$(nstatus "$NH_C")" = in_progress ] && teamctl show "$NH_C" --json | grep -q "unblocked by nworker: from a file"'
cd "$PROJECT" || exit 1

echo "== beads store: done and blocked belong to the assignee"
teamctl spawn qa glm53 --no-kickoff >/dev/null 2>&1
sleep 1
QA_ID="$(teamctl task qa "QA task" -d x | last_task_id)"
BEADS_ACTOR=qa TEAM_ROLE=qa bd update "$QA_ID" --claim >/dev/null 2>&1
BSTEAL_OUT="$(BEADS_ACTOR=backend TEAM_ROLE=backend teamctl done "$QA_ID" "stolen" --allow-dirty 2>&1)"
check "beads done: another agent's task is refused and stays in_progress" \
  '! printf "%s" "$BSTEAL_OUT" | grep -q "^closed:" && bd show "$QA_ID" --json | jq -e ".[0].status == \"in_progress\""'
check "beads blocked: another agent's task is refused" \
  '! BEADS_ACTOR=backend TEAM_ROLE=backend teamctl blocked "$QA_ID" "not mine" && bd show "$QA_ID" --json | jq -e ".[0].status == \"in_progress\""'
BW_ID="$(teamctl task backend "Beads waiting" -d x --after "$QA_ID" | last_task_id)"
check "beads done: a task waiting on a blocker is refused and stays open" \
  '! BEADS_ACTOR=backend TEAM_ROLE=backend teamctl done "$BW_ID" "too early" --allow-dirty && bd show "$BW_ID" --json | jq -e ".[0].status != \"closed\""'
check "beads done: TEAM_ROLE=lead outside any pane is refused (77) on a worker's task" \
  'BEADS_ACTOR=lead TEAM_ROLE=lead teamctl done "$QA_ID" "not the lead" --allow-dirty; [ $? -eq 77 ] && bd show "$QA_ID" --json | jq -e ".[0].status == \"in_progress\""'
check "beads blocked: TEAM_ROLE=lead outside any pane is refused (77) on a worker's task" \
  'BEADS_ACTOR=lead TEAM_ROLE=lead teamctl blocked "$QA_ID" "not the lead"; [ $? -eq 77 ] && bd show "$QA_ID" --json | jq -e ".[0].status == \"in_progress\""'
# tests/in-pane takes the first live lead pane on the suite's socket; the native project's lead
# (session team-nproject, same team name) would come first, so its session goes now.
tmux -L "$WOLFMUX_TMUX_SOCKET" kill-session -t team-nproject >/dev/null 2>&1
check "beads blocked: the lead in its own pane may mark a worker's task blocked" \
  'BEADS_ACTOR=lead TEAM_ROLE=lead "$REPO/tests/in-pane" blocked "$QA_ID" "lead parks it" && bd show "$QA_ID" --json | jq -e ".[0].status == \"blocked\""'
check "beads done: the lead in its own pane may close a worker's task with done" \
  'BEADS_ACTOR=lead TEAM_ROLE=lead "$REPO/tests/in-pane" done "$QA_ID" "lead closes it" --allow-dirty && bd show "$QA_ID" --json | jq -e ".[0].status == \"closed\""'

echo "== named team"
# A second team: once it exists, every teamctl call below needs --team (ambiguous
# otherwise), so this stays last.
teamctl start astra --team review --no-attach --skip-beads >/dev/null 2>&1
teamctl spawn backend glm53 --team review >/dev/null 2>&1
sleep 1
T3="$(teamctl task backend "Team task" -d x --team review | last_task_id)"
check "task: in a named team the assignee is <team>.role" 'bd show "$T3" --json | jq -e ".[0].assignee == \"review.backend\""'

# #109: every command that takes a role takes <team>.<role> for the team it works on.
T4_OUT="$(teamctl task review.backend "Qualified role" -d x --team review 2>&1)"; T4_RC=$?
T4="$(printf '%s\n' "$T4_OUT" | last_task_id)"
check "#109 task: <own team>.<role> is accepted and is the same agent as the bare role" \
  '[ "$T4_RC" = 0 ] && bd show "$T4" --json | jq -e ".[0].assignee == \"review.backend\""'
check "#109 diff: <own team>.<role> is accepted" 'teamctl diff review.backend --stat --team review'
check "#109 nudge: <own team>.<role> is accepted" 'teamctl nudge review.backend --team review'
OTHER_OUT="$(teamctl task default.backend "Other team" -d x --team review 2>&1)"; OTHER_RC=$?
check "#109 task: another team's name is refused (64), and the error says which team and how to reach it" \
  '[ "$OTHER_RC" = 64 ] && printf "%s" "$OTHER_OUT" | grep -q "role of team .default." && printf "%s" "$OTHER_OUT" | grep -q "teamctl --team default task backend"'
check "#109 task: a bad role after the dot is still a usage error (64)" 'teamctl task "review.bad role" "x" -d x --team review; [ $? -eq 64 ]'
check "#109 task: a bad team before the dot is still a usage error (64)" 'teamctl task "Bad_Team.backend" "x" -d x --team review; [ $? -eq 64 ]'

echo
echo "$passed passed, $failed failed"
[ "$failed" -eq 0 ]

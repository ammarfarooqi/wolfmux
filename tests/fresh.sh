#!/bin/bash
# tests/fresh.sh - lib/fresh.sh: a fresh conversation per task (policy task-context fresh).
# Standalone: its own temp directory, no tmux, no store. Every outside function is stubbed and
# records what it was asked; one part sources the real lib/rotate.sh to test its loop guard.
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/wm-fresh.XXXXXX")"
export WOLFMUX_HOME="$REPO/config/wolfmux"
export WOLFMUX_DATA="$WORK/data"
unset WOLFMUX_ROOT TEAM_ROLE BEADS_ACTOR BEADS_DIR WOLFMUX_TEAM WOLFMUX_TEAM_ARG WOLFMUX_STORE TMUX TMUX_PANE WOLFMUX_TASK_CONTEXT
trap '/bin/rm -rf "$WORK"' EXIT

passed=0
failed=0
check() { # <description> <command string>, in a subshell; never exit inside it
  if (eval "$2") >"$WORK/check.out" 2>&1; then
    passed=$((passed + 1))
    printf '  pass  %s\n' "$1"
  else
    failed=$((failed + 1))
    printf '  FAIL  %s\n' "$1"
    /usr/bin/sed 's/^/        /' "$WORK/check.out" | /usr/bin/head -n 12
  fi
}

# shellcheck source=/dev/null
. "$WOLFMUX_HOME/lib/fresh.sh"

# --- stubs -------------------------------------------------------------------------------------
# The test's world: POLICY, STORE, CALLER, SID (the registry's session id), FAMILY. Each check
# starts from setup and changes what it needs.
WOLFMUX_LEAD_ROLE=lead
STATE_DIR="$WORK/state"
policy_get() { [ "$1" = "task-context" ] && printf '%s\n' "$POLICY"; }
store_kind() { printf '%s\n' "$STORE"; }
caller_resolve() { CALLER_ROLE="$CALLER"; }
caller_role() { printf '%s\n' "$CALLER"; }
reg_field() {
  case "$2" in
    session_id) printf '%s\n' "$SID" ;;
    family) printf '%s\n' "$FAMILY" ;;
  esac
}
run_dir() { printf '%s/run/%s\n' "$STATE_DIR" "$1"; }
say() { printf '%s\n' "$*"; }
cmd_rotate() { printf '%s\n' "$*" >>"$WORK/rotate.calls"; printf 'rotation started: end your turn\n'; }
die() { printf '%s\n' "$1" >&2; exit "${2:-1}"; }

JQ_BIN="$(command -v jq)"
team_identity() { printf '%s\n' "$2"; }
# INPROG: the worker's tasks in progress, as "t1 t2"
store_tasks_json() {
  [ "$1 $2" = "w1 in_progress" ] || return 1
  printf '%s' "$INPROG" | "$JQ_BIN" -Rc '[splits(" +") | select(. != "") | {id: ., status: "in_progress"}]'
}

setup() {
  /bin/rm -rf "$STATE_DIR" "$WORK/rotate.calls"
  POLICY=fresh STORE=native CALLER=w1 SID=s1 FAMILY=claude INPROG=""
}
calls() { if [ -f "$WORK/rotate.calls" ]; then /usr/bin/wc -l <"$WORK/rotate.calls" | /usr/bin/tr -d ' '; else echo 0; fi; }
file() { /bin/cat "$STATE_DIR/run/w1/task-conversation" 2>/dev/null; }

echo "fresh_after_claim:"

check "keep: nothing written, nothing called, nothing printed" '
  setup; POLICY=keep
  out="$(fresh_after_claim w1 t1; fresh_after_claim w1 t2)"
  [ -z "$out" ] && [ "$(calls)" = 0 ] && [ ! -e "$STATE_DIR/run/w1" ]'

check "an unknown policy value (the key not yet known) is keep" '
  setup; POLICY=ask
  out="$(fresh_after_claim w1 t1; fresh_after_claim w1 t2)"
  [ -z "$out" ] && [ "$(calls)" = 0 ] && [ ! -e "$STATE_DIR/run/w1" ]'

check "beads store: as if off" '
  setup; STORE=beads
  out="$(fresh_after_claim w1 t1; fresh_after_claim w1 t2)"
  [ -z "$out" ] && [ "$(calls)" = 0 ] && [ ! -e "$STATE_DIR/run/w1" ]'

check "first claim: no call, nothing printed, the file names the session and the task" '
  setup
  out="$(fresh_after_claim w1 t1)"
  [ -z "$out" ] && [ "$(calls)" = 0 ] && [ "$(file)" = "s1 t1" ]'

check "second task in the same session: one rotation, told to end the turn" '
  setup
  fresh_after_claim w1 t1 >/dev/null
  out="$(fresh_after_claim w1 t2)"
  [ "$(calls)" = 1 ] &&
  [ "$(/bin/cat "$WORK/rotate.calls")" = "w1 --reason new task t2" ] &&
  [ "$out" = "End your turn now: a fresh conversation takes t2." ] &&
  [ "$(file)" = "s1 t2" ]'

check "the same task again in the same session: no call" '
  setup
  fresh_after_claim w1 t1 >/dev/null
  out="$(fresh_after_claim w1 t1)"
  [ -z "$out" ] && [ "$(calls)" = 0 ] && [ "$(file)" = "s1 t1" ]'

check "a new session (a restart, not a rotation) claiming another task: no call" '
  setup
  fresh_after_claim w1 t1 >/dev/null
  SID=s2
  out="$(fresh_after_claim w1 t2)"
  [ -z "$out" ] && [ "$(calls)" = 0 ] && [ "$(file)" = "s2 t2" ]'

check "after the rotation, the fresh conversation claiming that task again: no call (no loop)" '
  setup
  fresh_after_claim w1 t1 >/dev/null
  fresh_after_claim w1 t2 >/dev/null
  SID=s2
  out="$(fresh_after_claim w1 t2)"
  [ -z "$out" ] && [ "$(calls)" = 1 ] && [ "$(file)" = "s2 t2" ]'

check "the rotation failed later and somebody restarted by hand: no needless rotation" '
  setup
  fresh_after_claim w1 t1 >/dev/null
  fresh_after_claim w1 t2 >/dev/null
  SID=s9
  out="$(fresh_after_claim w1 t3)"
  [ -z "$out" ] && [ "$(calls)" = 1 ] && [ "$(file)" = "s9 t3" ]'

check "after the rotation, the fresh conversation claiming the next task: one more rotation" '
  setup
  fresh_after_claim w1 t1 >/dev/null
  fresh_after_claim w1 t2 >/dev/null
  /bin/mkdir -p "$STATE_DIR/run/w1/memory"; printf "s1\nnew s2\n" >"$STATE_DIR/run/w1/memory/rotated"
  SID=s2
  out="$(fresh_after_claim w1 t3)"
  [ "$(calls)" = 2 ] && [ "$out" = "End your turn now: a fresh conversation takes t3." ] &&
  [ "$(file)" = "s2 t3" ]'

check "a reopened task keeps its id: claiming it again in the same session does not rotate" '
  setup
  fresh_after_claim w1 t1 >/dev/null
  fresh_after_claim w1 t1 >/dev/null
  [ "$(calls)" = 0 ]'

check "another task still in progress: no rotation, one line saying so" '
  setup
  fresh_after_claim w1 t1 >/dev/null
  INPROG="t1 t2"
  out="$(fresh_after_claim w1 t2)"; rc=$?
  [ "$rc" = 0 ] && [ "$(calls)" = 0 ] &&
  [ "$out" = "not rotated for t2: t1 is still in progress under your name. The claim stands." ]'

check "only the claimed task in progress: rotates" '
  setup
  fresh_after_claim w1 t1 >/dev/null
  INPROG="t2"
  fresh_after_claim w1 t2 >/dev/null
  [ "$(calls)" = 1 ]'

check "the tasks cannot be read: no rotation" '
  setup
  fresh_after_claim w1 t1 >/dev/null
  store_tasks_json() { return 1; }
  out="$(fresh_after_claim w1 t2)"; rc=$?
  [ "$rc" = 0 ] && [ "$(calls)" = 0 ] && [ "$out" = "not rotated for t2: your tasks could not be read. The claim stands." ]'

check "the lead: nothing" '
  setup; CALLER=lead
  out="$(fresh_after_claim lead t1; fresh_after_claim lead t2)"
  [ -z "$out" ] && [ "$(calls)" = 0 ] && [ ! -e "$STATE_DIR/run/lead" ]'

check "Codex: nothing" '
  setup; FAMILY=codex
  out="$(fresh_after_claim w1 t1; fresh_after_claim w1 t2)"
  [ -z "$out" ] && [ "$(calls)" = 0 ] && [ ! -e "$STATE_DIR/run/w1" ]'

check "a caller that is not that worker: nothing" '
  setup; CALLER=w2
  out="$(fresh_after_claim w1 t1; fresh_after_claim w1 t2)"
  [ -z "$out" ] && [ "$(calls)" = 0 ] && [ ! -e "$STATE_DIR/run/w1" ]'

check "no session id on record: nothing written, no call" '
  setup; SID=""
  out="$(fresh_after_claim w1 t1; fresh_after_claim w1 t2)"
  [ -z "$out" ] && [ "$(calls)" = 0 ] && [ ! -e "$STATE_DIR/run/w1/task-conversation" ]'

check "a rotation that dies: return 0, one line naming why, the claim stands" '
  setup
  cmd_rotate() { printf "%s\n" "$*" >>"$WORK/rotate.calls"; printf "some noise\n"; die "a rotation of w1 is already under way"; }
  fresh_after_claim w1 t1 >/dev/null
  out="$(fresh_after_claim w1 t2)"; rc=$?
  [ "$rc" = 0 ] && [ "$(calls)" = 1 ] &&
  [ "$(printf "%s\n" "$out" | /usr/bin/wc -l | /usr/bin/tr -d " ")" = 1 ] &&
  [ "$out" = "not rotated for t2: a rotation of w1 is already under way. The claim stands." ] &&
  [ "$(file)" = "s1 t2" ]'

check "a rotation that dies with no output still says one line" '
  setup
  cmd_rotate() { exit 3; }
  fresh_after_claim w1 t1 >/dev/null
  out="$(fresh_after_claim w1 t2)"; rc=$?
  [ "$rc" = 0 ] && [ "$out" = "not rotated for t2: the rotation gave no reason. The claim stands." ]'

check "an unreadable or odd file: treated as no file" '
  setup
  /bin/mkdir -p "$STATE_DIR/run/w1"; printf "\n" >"$STATE_DIR/run/w1/task-conversation"
  out="$(fresh_after_claim w1 t2)"
  [ -z "$out" ] && [ "$(calls)" = 0 ] && [ "$(file)" = "s1 t2" ]'

check "missing arguments: return 0, nothing written" '
  setup
  fresh_after_claim w1 "" && fresh_after_claim "" t1 && [ ! -e "$STATE_DIR/run" ]'

check "fresh_after_claim never makes the caller fail under set -e" '
  setup
  cmd_rotate() { exit 9; }
  (set -e; fresh_after_claim w1 t1 >/dev/null; fresh_after_claim w1 t2 >/dev/null; echo reached) | /usr/bin/grep -qx reached'

# Run outside check: bash ignores set -e inside an if condition, so check could not see it.
setup
fresh_after_claim w1 t1 >/dev/null
/bin/chmod 500 "$STATE_DIR/run/w1" # the rotation's output file cannot be written
(set -e; fresh_after_claim w1 t2; echo reached) >"$WORK/errexit.out" 2>/dev/null
/bin/chmod 700 "$STATE_DIR/run/w1"
check "a failed redirect under set -e does not end the claim" '
  /usr/bin/grep -qx reached "$WORK/errexit.out" &&
  /usr/bin/grep -qx "not rotated for t2: the rotation gave no reason. The claim stands." "$WORK/errexit.out"'

# --- the real cmd_rotate and its loop guard ----------------------------------------------------
# lib/rotate.sh:142 holds back a conversation that a rotation started, unless the context watch saw
# it under its rotate threshold (memory/below-seen). A per-task rotation starts such a conversation;
# the next task must be able to rotate it again once it has been seen under the threshold.
echo "with the real cmd_rotate (lib/rotate.sh):"

real_rotate() { # sources rotate.sh in this subshell and stubs only what cmd_rotate reaches
  unset -f cmd_rotate
  # shellcheck source=/dev/null
  . "$WOLFMUX_HOME/lib/rotate.sh"
  require_role_arg() { ROLE_ARG="${1%%.*}"; case "$1" in *.*) ROLE_ARG_TEAM="${1%%.*}" ROLE_ARG="${1#*.}" ;; *) ROLE_ARG_TEAM="" ROLE_ARG="$1" ;; esac; ROLE_ARG_WORD="$1"; } # as common.sh sets them
  require_tools() { :; }
  load_project() { ROOT="$WORK/project"; }
  reg_exists() { :; }
  caller_require_proven() { :; }
  require_manager() { die "not a manager" 77; }
  team_identity() { printf '%s\n' "$2"; }
  short_path() { printf '%s\n' "$1"; }
  die_usage() { die "$1" 64; }
  run_dir_ensure() { /bin/mkdir -p "$(run_dir "$1")/memory"; run_dir "$1"; }
  _rotate_detach() { shift; printf '%s %s\n' "$WOLFMUX_ROOT" "$*" >>"$WORK/detach.calls"; }
  now_epoch() { /bin/date +%s; }
  TEAMCTL_SELF=teamctl TEAM=default
  /bin/rm -f "$WORK/detach.calls"
}
detached() { if [ -f "$WORK/detach.calls" ]; then /usr/bin/wc -l <"$WORK/detach.calls" | /usr/bin/tr -d ' '; else echo 0; fi; }

check "first rotation for a new task: detached, told to end the turn" '
  setup; real_rotate
  fresh_after_claim w1 t1 >/dev/null
  out="$(fresh_after_claim w1 t2)"
  [ "$(detached)" = 1 ] && /usr/bin/grep -Fq "$WORK/project teamctl --team default _rotate-run w1 new task t2" "$WORK/detach.calls" &&
  [ "$out" = "End your turn now: a fresh conversation takes t2." ]'

check "a conversation a rotation started, seen under its threshold, rotates again for the next task" '
  setup; real_rotate
  fresh_after_claim w1 t1 >/dev/null
  fresh_after_claim w1 t2 >/dev/null
  /bin/rm -rf "$STATE_DIR/run/w1/rotate.lock"
  printf "s1\nnew s2\n" >"$STATE_DIR/run/w1/memory/rotated"
  : >"$STATE_DIR/run/w1/memory/below-seen"
  SID=s2
  out="$(fresh_after_claim w1 t3)"
  [ "$(detached)" = 2 ] && [ "$out" = "End your turn now: a fresh conversation takes t3." ]'

check "the same, never seen under the threshold: the loop guard refuses in one line, the claim stands" '
  setup; real_rotate
  fresh_after_claim w1 t1 >/dev/null
  fresh_after_claim w1 t2 >/dev/null
  /bin/rm -rf "$STATE_DIR/run/w1/rotate.lock"
  printf "s1\nnew s2\n" >"$STATE_DIR/run/w1/memory/rotated"
  SID=s2
  out="$(fresh_after_claim w1 t3)"; rc=$?
  [ "$rc" = 0 ] && [ "$(detached)" = 1 ] &&
  printf "%s\n" "$out" | /usr/bin/grep -q "^not rotated for t3: not rotated: this conversation was started by a rotation" &&
  [ "$(printf "%s\n" "$out" | /usr/bin/wc -l | /usr/bin/tr -d " ")" = 1 ]'

check "a rotation already under way (the lock is held): one line, the claim stands" '
  setup; real_rotate
  fresh_after_claim w1 t1 >/dev/null
  fresh_after_claim w1 t2 >/dev/null
  out="$(fresh_after_claim w1 t3)"; rc=$?
  [ "$rc" = 0 ] && [ "$(detached)" = 1 ] &&
  printf "%s\n" "$out" | /usr/bin/grep -q "^not rotated for t3: a rotation of .w1. is already under way"'

echo
echo "fresh: $passed passed, $failed failed"
[ "$failed" -eq 0 ]

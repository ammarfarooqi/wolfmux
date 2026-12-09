#!/bin/bash
# integration-off.sh — with every policy of releases 1b to 5 at its default, a team behaves as on
# release/v1.28.0. The same scenario runs on a copy of release/v1.28.0 and on this tree, each on a
# throwaway native store with its own tmux server and stub agents; the outputs, with timestamps,
# paths and the socket name masked, must be equal.
#
# Scenario: start, spawn, task, claim, send, blocked, claim again, done, reopen, a worker's Stop
# hook, a worker's SessionStart hook, tasks --all, show, mail.
#
# The old tree: $INTEGRATION_OLD_TREE (a folder with release/v1.28.0's files), else a git archive of
# release/v1.28.0 from this repository. Neither available (a copy without .git): it prints one SKIPPED line and exits 78
# (tests/research/run-suite.sh counts that as SKIPPED, never as a pass).
#
#   tests/integration-off.sh
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/wolfmux-ioff.XXXXXX")"
WORK="$(cd "$WORK" && pwd -P)"
OLD_REF="${INTEGRATION_OLD_REF:-release/v1.28.0}"
cleanup() {
  local s
  for s in old new; do
    tmux -L "wolfmux-ioff-$s-$$" kill-server >/dev/null 2>&1
    /bin/rm -f "${TMUX_TMPDIR:-/tmp}/tmux-$(id -u)/wolfmux-ioff-$s-$$"
  done
  /bin/rm -rf "$WORK"
}
trap cleanup EXIT

if ! command -v tmux >/dev/null 2>&1 || ! command -v jq >/dev/null 2>&1; then
  echo "tests/integration-off.sh needs tmux and jq; nothing to test here without them."
  exit 0
fi

OLD="$WORK/old-tree"
/bin/mkdir -p "$OLD"
if [ -n "${INTEGRATION_OLD_TREE:-}" ] && [ -x "$INTEGRATION_OLD_TREE/bin/teamctl" ]; then
  (cd "$INTEGRATION_OLD_TREE" && tar -cf - .) | tar -xf - -C "$OLD" || exit 1
elif OLD_RESOLVED="$(for r in "$OLD_REF" "origin/$OLD_REF" "${OLD_REF#release/}" "refs/tags/${OLD_REF#release/}"; do
  git -C "$REPO" rev-parse --verify -q "$r^{commit}" 2>/dev/null && break
done)" && [ -n "$OLD_RESOLVED" ]; then
  # a fresh clone has no local release/v1.28.0 branch: origin/<ref> or the tag is the same release (t111)
  git -C "$REPO" archive "$OLD_RESOLVED" | tar -xf - -C "$OLD" || exit 1
else
  echo "tests/integration-off.sh: no $OLD_REF here; nothing compared."
  echo "SKIPPED: set INTEGRATION_OLD_TREE to a checkout of release/v1.28.0"
  printf '\nintegration-off: 0 passed, 0 failed, 1 skipped\n'
  exit 78
fi
# the shims of this tree drive both versions the same way
/bin/cp "$REPO/tests/in-pane" "$REPO/tests/fake-ps" "$REPO/tests/stub-agent" "$REPO/tests/in-pane-server" "$OLD/tests/" 2>/dev/null

# t105 added `teamctl unblock` on purpose: claiming a BLOCKED task now says so and names unblock; v1.28.0 said
# 'could not claim'. The one sed rule below maps that new line onto the old one; every other line must stay equal.
# scenario <tree> <label> — prints the masked transcript of the scenario run with <tree>'s teamctl
scenario() {
  local tree="$1" label="$2" w="$WORK/$2" t id out
  /bin/mkdir -p "$w/project"
  (
    export WOLFMUX_HOME="$tree/config/wolfmux" WOLFMUX_BIN_DIR="$tree/bin" WOLFMUX_DATA="$w/data"
    export WOLFMUX_TMUX_SOCKET="wolfmux-ioff-$label-$$"
    export WOLFMUX_LAUNCHER_ASTRA="$tree/tests/stub-agent" WOLFMUX_LAUNCHER_GLM53="$tree/tests/stub-agent"
    export WOLFMUX_CLAUDE_PROJECTS="$w/claude-projects" WOLFMUX_CODEX_SESSIONS="$w/codex-sessions"
    unset WOLFMUX_ROOT TEAM_ROLE BEADS_ACTOR BEADS_DIR WOLFMUX_NOTIFY WOLFMUX_SPLASH WOLFMUX_METERED TMUX TMUX_PANE
    unset WOLFMUX_TEAM WOLFMUX_TEAM_ARG WOLFMUX_SESSION WOLFMUX_WORKTREE WOLFMUX_BRANCH WOLFMUX_MODEL WOLFMUX_EXTRA_SETTINGS
    # tc: the human at their own terminal. A COPY of the tree whose operator.sh says yes (the seam of
    # tests/jobs.sh and tests/mailgate.sh), for BOTH trees, so the new read gate (v1.29.x: 'mail lead
    # --peek' from a process with no terminal answers 77) does not make a detached run differ from
    # the old release, which has no gate. What is compared is what each tree answers the human (t111).
    htree="$w/htree"
    /bin/mkdir -p "$htree"
    /bin/cp -R "$tree/bin" "$tree/config" "$htree/"
    printf '\noperator_is_human() { return 0; }\noperator_is_human_reader() { return 0; }\noperator_confirm() { return 0; }\n' >>"$htree/config/wolfmux/lib/operator.sh"
    tc() { WOLFMUX_HOME="$htree/config/wolfmux" WOLFMUX_BIN_DIR="$htree/bin" "$htree/bin/teamctl" "$@" 2>&1 </dev/null; echo "[exit $?]"; }
    as() { local r="$1"; shift; TEAM_ROLE="$r" "$tree/tests/in-pane" "$@" 2>&1; echo "[exit $?]"; }
    cd "$w/project" || exit 1
    git init -q -b main && echo hello >README.md && git add -A &&
      git -c user.name=t -c user.email=t@example.invalid commit -qm "initial commit"
    "$tree/bin/teamctl" start astra --no-attach >/dev/null 2>&1
    "$tree/bin/teamctl" spawn backend glm53 >/dev/null 2>&1
    sleep 1
    echo "== task"
    out="$(tc task backend "First task" -d "body text" -p 1)"
    printf '%s\n' "$out"
    id="$(printf '%s\n' "$out" | sed -n -E 's/^task ([^ ]+) ->.*/\1/p' | tail -1)"
    echo "== claim"; as backend claim "$id"
    echo "== send"; as backend send lead "a question" "is the README enough?"
    echo "== blocked"; as backend blocked "$id" "the README is missing a section"
    echo "== claim again"; as backend claim "$id"
    echo "== done"; as backend done "$id" "wrote it" --tests "true: ok"
    echo "== reopen"; tc reopen "$id" "one more line"
    echo "== send from the human"; tc send backend "hello" "from the terminal"
    echo "== Stop hook (worker)"
    /bin/mkdir -p "$w/run-backend"
    printf '{}' | TEAM_ROLE=backend WOLFMUX_RUN_DIR="$w/run-backend" "$tree/tests/in-pane" _hook Stop 2>&1
    echo "[exit $?]"
    echo "== SessionStart hook (worker)"
    printf '{"source":"startup"}' | TEAM_ROLE=backend WOLFMUX_RUN_DIR="$w/run-backend" "$tree/tests/in-pane" _hook SessionStart 2>&1
    echo "[exit $?]"
    echo "== tasks"; tc tasks --all
    echo "== show"; tc show "$id"
    echo "== mail (lead)"; tc mail lead --peek
  ) | sed -E -e 's/^teamctl: (t[0-9]+) is blocked, so it cannot be claimed\. Clear the flag first: teamctl unblock .*/teamctl: could not claim \1 (already claimed by someone else, or not open)/' \
    -e "s|$w|<work>|g" -e "s|$tree|<tree>|g" -e "s|wolfmux-ioff-$label-$$|<socket>|g" \
    -e 's/[0-9]{4}-[0-9]{2}-[0-9]{2}[T ][0-9]{2}:[0-9]{2}(:[0-9]{2})?(\.[0-9]+)?Z?/<ts>/g' \
    -e 's/[0-9]{8}-[0-9]{6}/<ts>/g' -e 's/[0-9]+(s|m|h|d) ago/<ago>/g' \
    -e 's/%[0-9]+/%<pane>/g' -e 's/[0-9a-f]{12}/<hash>/g' -e 's/project-[0-9a-f]{6}/project-<id>/g'
}

passed=0
failed=0
check() {
  if eval "$2" >/dev/null 2>&1; then
    passed=$((passed + 1)); printf '  pass  %s\n' "$1"
  else
    failed=$((failed + 1)); printf '  FAIL  %s\n' "$1"
  fi
}

echo "== the same scenario on $OLD_REF and on this tree, every new policy at its default"
scenario "$OLD" old >"$WORK/old.txt"
scenario "$REPO" new >"$WORK/new.txt"
check "the scenario ran on the old tree (a task was created)" 'grep -q "^task t[0-9]" "$WORK/old.txt"'
check "the scenario ran on this tree (a task was created)" 'grep -q "^task t[0-9]" "$WORK/new.txt"'
check "every output is the same as on $OLD_REF" 'diff "$WORK/old.txt" "$WORK/new.txt"'
if [ "$failed" -gt 0 ]; then
  echo "--- diff (old, new)"
  diff "$WORK/old.txt" "$WORK/new.txt" | head -60
fi
check "no release 2-5 key was stored" '! grep -rqE "\"policy_(task_contract|review_gate|task_context|clocks|autonomy|stop_gate|memory_tidy)\"" "$WORK/new/data/state"'
check "no notify-inproc marker (the notice stays its own Stop hook)" '[ -z "$(find "$WORK/new/data" -name notify-inproc 2>/dev/null)" ]'

printf '\nintegration-off: %s passed, %s failed, 0 skipped\n' "$passed" "$failed"
[ "$failed" -eq 0 ]

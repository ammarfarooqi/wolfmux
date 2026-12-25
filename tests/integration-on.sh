#!/bin/bash
# integration-on.sh — the happy path with `teamctl policy preset delivery`, end to end through
# bin/teamctl on a throwaway native store with its own tmux server and stub agents:
#   a task with a contract; claim; the stop gate turns a Stop back once; done runs the checks and
#   puts the task in review; verify; accept; an ask with a default that applies when its clock
#   fires, once.
#
#   tests/integration-on.sh
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/wolfmux-ion.XXXXXX")"
WORK="$(cd "$WORK" && pwd -P)"
SOCK="wolfmux-ion-$$"
cleanup() {
  tmux -L "$SOCK" kill-server >/dev/null 2>&1
  /bin/rm -f "${TMUX_TMPDIR:-/tmp}/tmux-$(id -u)/$SOCK"
  /bin/rm -rf "$WORK"
}
trap cleanup EXIT

if ! command -v tmux >/dev/null 2>&1 || ! command -v jq >/dev/null 2>&1 || ! command -v git >/dev/null 2>&1; then
  echo "tests/integration-on.sh needs tmux, jq and git; nothing to test here without them."
  exit 0
fi

passed=0
failed=0
check() {
  if eval "$2" >/dev/null 2>&1; then
    passed=$((passed + 1)); printf '  pass  %s\n' "$1"
  else
    failed=$((failed + 1)); printf '  FAIL  %s\n' "$1"
  fi
}

# a date that runs ahead by $DATE_AHEAD seconds (now_epoch, now_iso), the real one otherwise
/bin/mkdir -p "$WORK/shim"
cat >"$WORK/shim/date" <<'EOF'
#!/bin/bash
[ -n "${DATE_AHEAD:-}" ] || exec /bin/date "$@"
for a in "$@"; do case "$a" in -r | -j | -f | -v*) exec /bin/date "$@" ;; esac; done
exec /bin/date -r $(( $(/bin/date +%s) + DATE_AHEAD )) "$@"
EOF
chmod +x "$WORK/shim/date"

export WOLFMUX_HOME="$REPO/config/wolfmux" WOLFMUX_BIN_DIR="$REPO/bin" WOLFMUX_DATA="$WORK/data"
export WOLFMUX_TMUX_SOCKET="$SOCK" PATH="$WORK/shim:$PATH" WOLFMUX_DISK_MIN_GB=0
export WOLFMUX_LAUNCHER_ASTRA="$REPO/tests/stub-agent" WOLFMUX_LAUNCHER_GLM53="$REPO/tests/stub-agent"
export WOLFMUX_CLAUDE_PROJECTS="$WORK/claude-projects" WOLFMUX_CODEX_SESSIONS="$WORK/codex-sessions"
unset WOLFMUX_ROOT TEAM_ROLE BEADS_ACTOR BEADS_DIR WOLFMUX_NOTIFY WOLFMUX_SPLASH WOLFMUX_METERED TMUX TMUX_PANE
unset WOLFMUX_TEAM WOLFMUX_TEAM_ARG WOLFMUX_SESSION WOLFMUX_WORKTREE WOLFMUX_BRANCH WOLFMUX_MODEL WOLFMUX_EXTRA_SETTINGS
tc() { "$REPO/bin/teamctl" "$@" 2>&1; }
as() { local r="$1"; shift; TEAM_ROLE="$r" "$REPO/tests/in-pane" "$@" 2>&1; }

/bin/mkdir -p "$WORK/project"
cd "$WORK/project" || exit 1
git init -q -b main && echo hello >README.md && git add -A &&
  git -c user.name=t -c user.email=t@example.invalid commit -qm "initial commit"
tc start astra --no-attach >"$WORK/start.log" || { cat "$WORK/start.log"; exit 1; }
tc spawn backend glm53 >"$WORK/spawn.log" || { cat "$WORK/spawn.log"; exit 1; }
sleep 1
WT="$(git worktree list --porcelain | sed -n 's/^worktree //p' | grep -v "^$WORK/project\$" | head -1)"

echo "== preset delivery"
out="$(tc policy preset delivery)"; rc=$?
check "policy preset delivery exits 0" '[ $rc -eq 0 ]'
check "review-gate is on" '[ "$(tc policy review-gate | tail -1)" != "" ] && tc policy | grep -E "review-gate +on"'
check "task-contract is require" 'tc policy | grep -E "task-contract +require"'
check "stop-gate is workers" 'tc policy | grep -E "stop-gate +workers"'
check "clocks are on" 'tc policy | grep -E "clocks +on"'

echo "== a task with a contract"
# The lead assigns: with the delivery policies on, "no role" counts as the human only when the
# process tree agrees (t53 #10), and a suite started from an agent's pane is not the human.
out="$(as lead task backend "Write hello.txt" -d "a file named hello.txt" -p 1)"; rc=$?
check "require: a task with no contract is refused" '[ $rc -ne 0 ]'
out="$(as lead task backend "Write hello.txt" --class code --why "Use the existing GLM fixture lane" -d "a file named hello.txt" -p 1 --done "hello.txt is in the repository" --check "test -f hello.txt" --authority act)"; rc=$?
printf '%s\n' "$out" | sed 's/^/    /'
id="$(printf '%s\n' "$out" | sed -n -E 's/^task ([^ ]+) ->.*/\1/p' | tail -1)"
check "the task with a contract is created" '[ $rc -eq 0 ] && [ -n "$id" ]'
check "contract prints its check" 'as lead contract "$id" | grep -q "test -f hello.txt"'

echo "== claim, then the stop gate"
out="$(as backend claim "$id")"; rc=$?
check "the worker claims it" '[ $rc -eq 0 ]'
RUNB="$(ls -d "$WORK"/data/state/*/run/backend 2>/dev/null | head -1)"
check "the worker has a run folder" '[ -d "$RUNB" ]'
stop1="$(printf '{}' | TEAM_ROLE=backend WOLFMUX_RUN_DIR="$RUNB" "$REPO/tests/in-pane" _hook Stop 2>&1)"
printf '%s\n' "$stop1" | sed 's/^/    stop: /'
check "a Stop with the task in progress is turned back (1 of 3)" 'printf %s "$stop1" | grep -q "Stop gate (1 of 3): $id"'
check "the answer is additionalContext, not decision:block" 'printf %s "$stop1" | grep -q additionalContext && ! printf %s "$stop1" | grep -q "\"decision\""'

echo "== done runs the checks"
out="$(cd "$WT" && as backend done "$id" "no file yet" --tests "test -f hello.txt: no")"; rc=$?
check "done with a failing check is refused" '[ $rc -ne 0 ]'
check "the task stays in progress" 'tc show "$id" --json | jq -e ".status == \"in_progress\""'
(cd "$WT" && echo hi >hello.txt && git add hello.txt && git -c user.name=t -c user.email=t@example.invalid commit -qm "hello.txt")
out="$(cd "$WT" && as backend done "$id" "wrote hello.txt" --tests "test -f hello.txt: ok")"; rc=$?
printf '%s\n' "$out" | sed 's/^/    /'
check "done with a passing check exits 0" '[ $rc -eq 0 ]'
check "the task is in review" 'tc show "$id" --json | jq -e ".status == \"review\""'
stop2="$(printf '{}' | TEAM_ROLE=backend WOLFMUX_RUN_DIR="$RUNB" "$REPO/tests/in-pane" _hook Stop 2>&1)"
check "a Stop after done is let go" '! printf %s "$stop2" | grep -q "Stop gate"'

echo "== verify, accept"
out="$(as lead verify "$id")"; rc=$?
printf '%s\n' "$out" | sed 's/^/    /'
check "the lead's verify passes" '[ $rc -eq 0 ]'
out="$(as lead accept "$id")"; rc=$?
printf '%s\n' "$out" | sed 's/^/    /'
check "the lead accepts it" '[ $rc -eq 0 ]'
check "the task is closed" 'tc show "$id" --json | jq -e ".status == \"closed\""'

echo "== an ask with a default"
out="$(as lead ask backend "Which port?" --default "8080" --within 1)"; rc=$?
printf '%s\n' "$out" | sed 's/^/    /'
check "the ask is sent" '[ $rc -eq 0 ]'
before="$(as backend mail --peek | grep -c "from wolfmux: m[0-9]*: default applied")"
tc status >/dev/null # a look at the real time: the question's clock is running, nothing is due
check "no default before its time (backend reads its mail, and the question is in it)" '[ "$before" = 0 ] && as backend mail --peek | grep -q "Which port?" && [ "$(as backend mail --peek | grep -c "from wolfmux: m[0-9]*: default applied")" = 0 ]'
DATE_AHEAD=180 tc status >/dev/null
[ -z "${ION_DEBUG:-}" ] || {
  as backend mail --peek | sed 's/^/    mail: /'
  for db in $(find "$WORK/data" -name '*.db' 2>/dev/null); do sqlite3 "$db" 'SELECT * FROM clock' 2>&1 | sed 's/^/    clock: /'; done
}
check "the clock fires: the default applies" '[ "$(as backend mail --peek | grep -c "from wolfmux: m[0-9]*: default applied")" = 1 ]'
DATE_AHEAD=400 tc status >/dev/null
check "it fires once" '[ "$(as backend mail --peek | grep -c "from wolfmux: m[0-9]*: default applied")" = 1 ]'

printf '\nintegration-on: %s passed, %s failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]

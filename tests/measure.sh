#!/bin/bash
# measure.sh — release 1 (measure) end to end, with the real teamctl and the real libraries:
# tasks and messages on a throwaway native store, a fake Claude transcript for the worker,
# then `teamctl metrics` and `teamctl doctor --prompts`. Own tmux socket, state directory and
# git repository, stub agents. No model is called.
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
TOP="$(mktemp -d "${TMPDIR:-/tmp}/wolfmux-measure.XXXXXX")"
TOP="$(cd "$TOP" && pwd -P)"
export WOLFMUX_HOME="$REPO/config/wolfmux"
export WOLFMUX_BIN_DIR="$REPO/bin"
export WOLFMUX_LAUNCHER_FABLE="$REPO/tests/stub-agent"
export WOLFMUX_LAUNCHER_GLM53="$REPO/tests/stub-agent"
unset WOLFMUX_ROOT TEAM_ROLE BEADS_ACTOR WOLFMUX_IDENTITY WOLFMUX_NOTIFY WOLFMUX_SPLASH WOLFMUX_METERED TMUX TMUX_PANE
unset WOLFMUX_TEAM WOLFMUX_TEAM_ARG WOLFMUX_SESSION WOLFMUX_WORKTREE WOLFMUX_BRANCH WOLFMUX_MODEL WOLFMUX_EXTRA_SETTINGS
unset WOLFMUX_RUN_DIR WOLFMUX_MAIL_BODY_MAX WOLFMUX_INBOX_CLIENTS WOLFMUX_STORE WOLFMUX_HUMAN BEADS_DIR
export WOLFMUX_DATA="$TOP/data"
export WOLFMUX_TMUX_SOCKET="wolfmux-measure-$$"
export WOLFMUX_CLAUDE_PROJECTS="$TOP/claude-projects"
export WOLFMUX_CODEX_SESSIONS="$TOP/codex-sessions"
export WOLFMUX_STORE=native
# nothing teamctl or a lane writes may land in the real home
export HOME="$TOP/home"
/bin/mkdir -p "$HOME"
JQ="$(command -v jq)"
SQLITE=/usr/bin/sqlite3
teamctl() { "$REPO/bin/teamctl" "$@"; }
as() { # <role> <teamctl args...>: from inside that agent's pane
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
has() { printf '%s\n' "$OUT" | LC_ALL=C grep -Fq -- "$1"; }
row() { printf '%s\n' "$OUT" | LC_ALL=C grep -Eq -- "$1"; }

cleanup() {
  tmux -L "$WOLFMUX_TMUX_SOCKET" kill-server >/dev/null 2>&1
  /bin/rm -f "${TMUX_TMPDIR:-/tmp}/tmux-$(id -u)/$WOLFMUX_TMUX_SOCKET"
  /bin/rm -rf "$TOP"
}
trap cleanup EXIT

new_repo() { # <dir>
  /bin/mkdir -p "$1"
  cd "$1" || exit 1
  git init -q -b main
  echo hello >README.md
  git add -A
  git -c user.name=t -c user.email=t@example.invalid commit -qm init
}

new_repo "$TOP/project"
# one rule line the prompt report has to find
printf 'Always ask before you start.\n' >CLAUDE.md
git add -A && git -c user.name=t -c user.email=t@example.invalid commit -qm rules
teamctl start fable --no-attach --skip-beads >/dev/null 2>&1
teamctl spawn backend glm53 --no-kickoff >/dev/null 2>&1
sleep 1
LANE="$(teamctl status --json | "$JQ" -r '[.agents[] | select(.role == "backend")][0].workdir')"
DB="$(/usr/bin/find "$WOLFMUX_DATA" -name 'store.db' | head -1)"
[ -n "$DB" ] || DB="$(/usr/bin/find "$WOLFMUX_DATA" -name '*.db' | head -1)"
check "setup: a worker lane and a native store" '[ -d "$LANE" ] && [ -f "$DB" ]'

echo "== a few tasks and messages"
new_task() { teamctl task backend "$1" -d "body" | tail -1 | sed -E 's/^task ([^ ]+) ->.*/\1/'; }
step() { # a setup command that fails is a failure of the suite
  "$@" >"$TOP/step.out" 2>&1 || {
    failed=$((failed + 1))
    printf '  FAIL  setup step: %s\n' "$*"
    cat "$TOP/step.out"
  }
  sleep 1
}
T1="$(new_task "first")"
step as backend claim "$T1"
step as backend blocked "$T1" "need an answer"
step as backend done "$T1" "done once"
step teamctl reopen "$T1" "not right"
step as backend claim "$T1"
step as backend done "$T1" "done twice"
T2="$(new_task "second")"
step as backend claim "$T2"
step as backend done "$T2" "done"
step as lead send human "a question" "about the first" --re "$T1"
step as lead send human "another question" "no task"
check "setup: two tasks, both closed, two messages to the human" \
  '[ "$("$SQLITE" "$DB" "SELECT COUNT(*) FROM task WHERE status=\"closed\";")" = 2 ] && [ "$("$SQLITE" "$DB" "SELECT COUNT(*) FROM event WHERE kind=\"msg_human\";")" = 2 ]'

# move everything an hour back, so the transcript rows are old enough to be cached
"$SQLITE" "$DB" "UPDATE event SET at=strftime('%Y-%m-%dT%H:%M:%SZ', at, '-1 hour');
UPDATE meta SET measured_since=strftime('%Y-%m-%dT%H:%M:%SZ', measured_since, '-1 hour');"

# the fake transcript: one answer at the start of every in-progress period
TDIR="$WOLFMUX_CLAUDE_PROJECTS/$(printf '%s' "$LANE" | LC_ALL=C sed 's|[^A-Za-z0-9]|-|g')"
/bin/mkdir -p "$TDIR"
n=0
for at in $("$SQLITE" "$DB" "SELECT at FROM event WHERE kind='status' AND detail->>'to'='in_progress' ORDER BY rowid;"); do
  n=$((n + 1))
  printf '{"type":"assistant","timestamp":"%s.000Z","message":{"id":"msg%s","model":"claude-sonnet-5-5","usage":{"input_tokens":10,"output_tokens":20,"cache_read_input_tokens":30,"cache_creation_input_tokens":40}}}\n' \
    "${at%Z}" "$n" >>"$TDIR/session.jsonl"
done
check "setup: three in-progress periods (claim does not take a blocked task)" '[ "$n" = 3 ]'

last_close="$("$SQLITE" "$DB" "SELECT at FROM event WHERE kind='status' AND detail->>'to'='closed' ORDER BY rowid DESC LIMIT 1;")"
WEEK="$(date -j -u -f '%Y-%m-%dT%H:%M:%SZ' "$last_close" +%G-W%V)"

echo "== teamctl metrics"
"$SQLITE" "$DB" .dump >"$TOP/before.sql"
OUT="$(teamctl metrics 2>&1)"
RC=$?
FIRST="$OUT"
printf '%s\n' "$OUT" >"$TOP/metrics.out"
[ -z "${MEASURE_SHOW:-}" ] || printf '%s\n' "$OUT"
check "metrics: exit 0" '[ "$RC" -eq 0 ]'
check "header: all teams" 'has "wolfmux metrics · all teams"'
check "closed: every close counts" 'row "^  closed: +3 \(failed 0\)"'
check "accepted, pending, reopened" 'has "accepted:     0   pending: 2   reopened within 7 days: 1"'
check "reopen rate" 'has "reopen rate:  33% (1 of 3)"'
check "the ISO week label" 'row "^  $WEEK +[0-9]"'
check "blocked to answered: one answered" 'row "median blocked to answered: +.*\(1 answered, 0 still waiting\)"'
check "messages per closed task" 'has "per closed task:        0.50 (1 messages, 2 closed tasks)"'
check "closed tasks with none" 'has "closed tasks with none: 50% (1 of 2)"'
check "messages that name a task" 'has "1 of 2 messages to the human name a task; 1 do not"'
check "tokens: both tasks counted" 'has "counted for 2 of 2 closed tasks"'
check "tokens: input median and total" 'row "^  input +15 +30$"'
check "tokens: output median and total" 'row "^  output +30 +60$"'
check "tokens: cache read median and total" 'row "^  cache read +45 +90$"'
check "tokens: cache write median and total" 'row "^  cache write +60 +120$"'
check "token use, all work: real numbers" 'row "^week [0-9]{4}-W[0-9]{2}: input 30, output 60, cache read 90, cache write 120" && has "worker: 3 calls"'

OUT="$(teamctl metrics 2>&1)"
check "a second run gives the same output" '[ "$OUT" = "$FIRST" ]'
"$SQLITE" "$DB" .dump >"$TOP/after.sql"
diff "$TOP/before.sql" "$TOP/after.sql" | grep '^[<>]' >"$TOP/changes" || true
check "the only new rows are task_tokens events, one per task" \
  '[ "$(grep -c "^> INSERT INTO event .*task_tokens" "$TOP/changes")" = 2 ] && [ "$(grep -c . "$TOP/changes")" = 2 ]'

OUT="$(teamctl metrics --team default 2>&1)"
RC=$?
check "--team default: exit 0 and the same numbers" \
  '[ "$RC" -eq 0 ] && has "wolfmux metrics · team default" && row "^  closed: +3 " && has "counted for 2 of 2 closed tasks"'
SINCE="$("$SQLITE" "$DB" "SELECT substr(measured_since,1,10) FROM meta;")"
OUT="$(teamctl metrics --since "$SINCE" 2>&1)"
check "--since the first measured day: all three closes" 'has "from $SINCE (UTC)" && row "^  closed: +3 "'
OUT="$(teamctl metrics --since 2999-01-01 2>&1)"
check "--since in the future: nothing closed" 'row "^  closed: +0 "'

echo "== teamctl doctor --prompts"
OUT="$(teamctl doctor --prompts 2>&1)"
RC=$?
[ -z "${MEASURE_SHOW:-}" ] || printf '%s\n' "$OUT"
check "prompts: a finding gives exit 2" '[ "$RC" -eq 2 ]'
check "prompts: names the file" 'has "CLAUDE.md:1:" && has "prompt health: findings above"'
OUT="$(teamctl doctor --prompts --probe 2>&1)"
RC=$?
check "prompts with --probe: usage error" '[ "$RC" -eq 64 ]'

echo "== help and completion"
OUT="$(teamctl help 2>&1)"
check "help names metrics and doctor --prompts" 'has "teamctl metrics [--since <YYYY-MM-DD>]" && has "teamctl doctor --prompts"'
OUT="$(teamctl _complete -- "")"
check "completion offers metrics" 'row "^metrics"'
OUT="$(teamctl _complete -- metrics --)"
check "completion offers --since and --team for metrics" 'row "^--since" && row "^--team"'
OUT="$(teamctl _complete -- doctor --)"
check "completion offers --prompts for doctor" 'row "^--prompts" && row "^--probe"'

echo "== a Beads project"
new_repo "$TOP/beads-project"
OUT="$(WOLFMUX_STORE=beads teamctl metrics 2>&1)"
RC=$?
check "beads: the plain line, exit 1" \
  '[ "$RC" -eq 1 ] && has "teamctl metrics needs the native store" && [ "$(printf "%s\n" "$OUT" | wc -l | tr -d " ")" = 1 ]'

printf '\n%s passed, %s failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]

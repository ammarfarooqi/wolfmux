# shellcheck shell=bash
# destroy-team.inc — the made-up project and team of tests/destroy-plan.sh, destroy-lanes.sh, destroy-nested.sh and destroy-records.sh. Sourced, not run.
#
# Everything here is made up: HOME, the project, its remote, the state folder and the tmux socket. The
# race is made with a stub: lib/ is copied, and the copy of lock_acquire runs $RACE first, which is exactly
# the moment between the first look (and its question) and the delete.
# No pipefail: checks end in `grep -q`, which closes the pipe early by design.
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/wolfmux-destroy-plan.XXXXXX")"
WORK="$(cd "$WORK" && pwd -P)"
export HOME="$WORK/home" TMPDIR="$WORK/tmp"
/bin/mkdir -p "$HOME" "$TMPDIR"
/bin/cp -R "$REPO/config/wolfmux" "$WORK/wolfmux"
export WOLFMUX_HOME="$WORK/wolfmux"
export WOLFMUX_BIN_DIR="$REPO/bin"
export WOLFMUX_DATA="$WORK/data"
export WOLFMUX_TMUX_SOCKET="wolfmux-destroy-test-$$"
export WOLFMUX_LAUNCHER_FABLE="$REPO/tests/stub-agent"
export WOLFMUX_LAUNCHER_GLM53="$REPO/tests/stub-agent"
export WOLFMUX_CLAUDE_PROJECTS="$WORK/claude-projects"
export GIT_CONFIG_GLOBAL="$WORK/gitconfig" GIT_CONFIG_NOSYSTEM=1
unset WOLFMUX_ROOT TEAM_ROLE BEADS_ACTOR WOLFMUX_NOTIFY WOLFMUX_SPLASH TMUX TMUX_PANE WOLFMUX_IDENTITY
unset WOLFMUX_TEAM WOLFMUX_TEAM_ARG WOLFMUX_SESSION WOLFMUX_WORKTREE WOLFMUX_BRANCH WOLFMUX_MODEL WOLFMUX_STORE
git config --file "$GIT_CONFIG_GLOBAL" user.name plan
git config --file "$GIT_CONFIG_GLOBAL" user.email plan@example.invalid

# The race, in the copied library only.
cat >>"$WORK/wolfmux/lib/registry.sh" <<'LIB'
eval "real_$(declare -f lock_acquire)"
lock_acquire() {
  if [ -n "${RACE:-}" ]; then bash -c "$RACE" >/dev/null 2>&1 || { echo "RACE FAILED" >&2; exit 99; }; fi
  real_lock_acquire "$@"
}
LIB

teamctl() { "$REPO/tests/in-pane" "$@"; }
passed=0
failed=0
check() { # <description> <command string>, in a subshell, as in tests/reclaim.sh
  if ( eval "$2" ) >/dev/null 2>&1; then
    passed=$((passed + 1)); printf '  pass  %s\n' "$1"
  else
    failed=$((failed + 1)); printf '  FAIL  %s\n' "$1"
    [ -z "${OUT:-}" ] || printf '%s\n' "$OUT" | tail -6 | sed 's/^/          /'
  fi
}
cleanup() {
  tmux -L "$WOLFMUX_TMUX_SOCKET" kill-server >/dev/null 2>&1
  pkill -9 -f "^/bin/bash $WORK/deafbin" 2>/dev/null
  /bin/rm -f "${TMUX_TMPDIR:-/tmp}/tmux-$(id -u)/$WOLFMUX_TMUX_SOCKET"
  /bin/chmod -R u+rwx "$WORK" 2>/dev/null
  /bin/rm -rf "$WORK"
}
trap cleanup EXIT
# a program that ignores the hangup, as an agent can. It ends by itself: no trap runs when a suite is killed with -9.
printf '#!/bin/bash\ntrap "" HUP TERM\necho ready >"%s/deaf-ready"\nwhile [ "$SECONDS" -lt 900 ]; do sleep 1; done\n' "$WORK" >"$WORK/deafbin"; /bin/chmod +x "$WORK/deafbin"
trap 'exit 130' INT
trap 'exit 129' HUP
trap 'exit 143' TERM
exec </dev/null # a program that reads from the caller's terminal would hold the suite, and its clean-up, for ever

PROJECT="$WORK/demo project" # the space is deliberate
/bin/mkdir -p "$PROJECT"
cd "$PROJECT" || exit 1
git init -q -b main
printf 'node_modules/\n.env\ntarget/\n.build/\n.venv/\n' >.gitignore
echo one >file.txt
git add -A
git commit -qm "initial commit"

field() { teamctl status --json --team "$1" | jq -r --arg r "$2" --arg f "$3" '.agents[] | select(.role == $r) | .[$f]'; }
# new_team <team>: two workers, `fe` with work of every kind, `be` with none; then stopped the normal way
new_team() {
  T="$1"
  teamctl start fable --team "$T" --no-attach --skip-beads >/dev/null 2>&1
  teamctl policy auto-reclaim off --team "$T" >/dev/null 2>&1
  teamctl spawn fe glm53 --team "$T" --no-kickoff >/dev/null 2>&1
  teamctl spawn be glm53 --team "$T" --no-kickoff >/dev/null 2>&1
  FE="$(field "$T" fe workdir)"; FE_BR="$(field "$T" fe branch)"
  BE="$(field "$T" be workdir)"; BE_BR="$(field "$T" be branch)"
  echo work >"$FE/work.txt"; git -C "$FE" add work.txt; git -C "$FE" commit -qm "fe: work"
  echo draft >"$FE/draft.txt"; echo changed >>"$FE/file.txt"; echo SECRET=1 >"$FE/.env"
  STATE="$(ls -d "$WOLFMUX_DATA"/state/*/teams/"$T")"
  # fe comes first: two workers made in the same second could stand in either order
  jq '.created_at = "2026-01-01T00:00:01Z"' "$STATE/agents/fe.json" >"$TMPDIR/r" && cat "$TMPDIR/r" >"$STATE/agents/fe.json"
  # a transcript, an approval and an event log, so that a picture can show them missing
  /bin/mkdir -p "$WOLFMUX_CLAUDE_PROJECTS/$(printf '%s' "$FE" | tr -c 'A-Za-z0-9' '-')" "$STATE/approvals"
  echo '{"talk":1}' >"$WOLFMUX_CLAUDE_PROJECTS/$(printf '%s' "$FE" | tr -c 'A-Za-z0-9' '-')/one.jsonl"
  echo '{"asked":1}' >"$STATE/approvals/made-up.json"; echo '{"event":"made-up"}' >>"$STATE/events.jsonl"
  export WORK T FE BE FE_BR BE_BR STATE PROJECT
}
stop_team() { teamctl destroy --team "$T" --yes >/dev/null 2>&1; }

# everything of the project, its team, its worktrees and its transcripts, by name, content and ref. The lock is not
# part of it, nor are the files this test keeps in data/. A script, because the race takes the picture too.
cat >"$WORK/snapshot.sh" <<'SNAP'
cd "$WORK" || exit 1
find data claude-projects "demo project" \( -name .lock -o -path "demo project/.git" -o -name "watch-a*" \) -prune -o -print | LC_ALL=C sort
find data claude-projects "demo project" \( -name .lock -o -path "demo project/.git" -o -name "watch-a*" \) -prune -o -type f -exec shasum {} + | LC_ALL=C sort -k2
git -C "$PROJECT" for-each-ref
git -C "$PROJECT" worktree list
SNAP
snapshot() { bash "$WORK/snapshot.sh" 2>/dev/null; }
lock_free() { [ -z "$(find "$WOLFMUX_DATA" -name '.lock*' 2>/dev/null)" ]; }
# purge [args]: sets OUT, RC; BEFORE and AFTER surround it (a race changes AFTER: see same_but)
purge() {
  BEFORE="$(snapshot)"
  OUT="$(teamctl destroy --team "$T" --purge --force "$@" 2>&1 </dev/null)"; RC=$?
  AFTER="$(snapshot)"
}
# runs_as <role> <process>: the record names that process, as reg_bind_pane writes it
runs_as() {
  jq --arg p "$2" --arg s "$(LC_ALL=C ps -o lstart= -p "$2" | xargs)" --arg u "$(TZ=UTC LC_ALL=C ps -o lstart= -p "$2" | xargs)" \
    '.pane_pid = $p | .pane_started = $s | .pane_started_utc = $u | .state = "running"' "$STATE/agents/$1.json" >"$TMPDIR/r" && cat "$TMPDIR/r" >"$STATE/agents/$1.json"
}
still_runs() { [ "$(jq -r .pane_pid "$STATE/agents/$1.json")" = "$2" ] && [ "$(jq -r .state "$STATE/agents/$1.json")" = running ]; }
pid_of() { jq -r .pane_pid "$STATE/agents/$1.json"; }
pane_pid_of() { tmux -L "$WOLFMUX_TMUX_SOCKET" list-panes -a -F '#{@ai_role} #{session_name} #{pane_pid}' | awk -v r="$1" -v s="-$T\$" '$1 == r && $2 ~ s { print $3 }'; }
# nothing that was there is gone (what the race itself changed is named by the caller)
nothing_gone() {
  [ -d "$FE" ] && [ -d "$BE" ] && [ -f "$FE/draft.txt" ] && [ -f "$FE/.env" ] && [ -f "$STATE/meta.json" ] &&
    [ -f "$STATE/agents/be.json" ] && [ -f "$STATE/agents/fe.json" ] &&
    git -C "$PROJECT" show-ref --verify -q "refs/heads/$FE_BR" && git -C "$PROJECT" show-ref --verify -q "refs/heads/$BE_BR" &&
    [ "$(git -C "$PROJECT" worktree list | wc -l | tr -d ' ')" -ge 3 ]
}
# A case that deleted something must not decide the next one: make the team again. Only a failing run gets here.
REVIVED=0
revive() {
  nothing_gone 2>/dev/null && return 0
  REVIVED=$((REVIVED + 1))
  new_team "again$REVIVED"
  stop_team
  /bin/cp "$STATE/agents/be.json" "$WORK/be.json"
}
# raced <description> <shell code run between the look and the delete> [<undo>]
# Two pictures are taken around the race itself: the command changed nothing before it and nothing after it.
raced() {
  /bin/rm -f "$WORK/pre" "$WORK/post"
  export RACE="bash \"\$WORK/snapshot.sh\" >\"\$WORK/pre\" 2>/dev/null; { $2
}; raced=\$?; bash \"\$WORK/snapshot.sh\" >\"\$WORK/post\" 2>/dev/null; exit \$raced"
  purge
  unset RACE
  check "changed in between: $1: exit 65, and nothing but the race changed anything" \
    '[ "$RC" -eq 65 ] && [ -s "$WORK/pre" ] && [ "$BEFORE" = "$(cat "$WORK/pre")" ] && [ "$AFTER" = "$(cat "$WORK/post")" ] && nothing_gone && printf "%s" "$OUT" | grep -q "Nothing was deleted"'
  check "changed in between: $1: the lock is free" lock_free
  if [ -n "${3:-}" ]; then bash -c "$3" >/dev/null 2>&1; fi
  revive
}
# refused <description> <text>: the first look refuses, and the whole picture is the same, byte for byte
refused() {
  check "$1: refused, and nothing at all changed" \
    '[ "$RC" -ne 0 ] && [ "$RC" -lt 90 ] && [ "$BEFORE" = "$AFTER" ] && nothing_gone && printf "%s" "$OUT" | grep -qi "'"$2"'"'
  check "$1: the lock is free" lock_free
  [ -n "${3:-}" ] || revive
}

all_gone() { [ "$RC" -eq 0 ] && [ ! -e "$FE" ] && [ ! -e "$BE" ] && [ ! -e "$STATE" ] && [ -z "$(git -C "$PROJECT" branch --list "ai/$T/*")" ]; }
ask() { OUT="$(teamctl destroy --team "$T" --purge --yes 2>&1 </dev/null)"; RC=$?; } # no --force: work at risk stops it

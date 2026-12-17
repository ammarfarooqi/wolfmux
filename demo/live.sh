#!/bin/bash
# live.sh: record the launch demo with two live Claude Code agents (a lead and a worker, both
# Sonnet) in a tiny sample project. Start it yourself from a Terminal window:
#
#     bash /tmp/demo/live.sh            (add --dry-run to only check and print every command)
#
# It prints what it will do and waits for Enter. Ctrl-C at that point changes nothing.
# It records text only (a cast file). Nothing is rendered or uploaded here.
set -u

MAX_RUNS=5          # fixed: not an option
RUN_LIMIT=720       # seconds per run
D=/tmp/demo
APP=$D/app
OUT=$D/out
SOCK=demo           # its own tmux server; the real team's server is never touched
SESSION=team-app    # the session teamctl makes for /tmp/demo/app
MARK=$D/.made-by-live-sh
HERE="$(cd "$(dirname "$0")" && pwd -P)"
START_DIR="$PWD"
DRY=0
[ "${1:-}" = "--dry-run" ] && DRY=1
REAL_HOME="$HOME"
LABEL=""; [ "$DRY" = 1 ] && LABEL="(DRY RUN: nothing is started, written or deleted) "

TASK='greet: add a --shout flag. `greet --shout NAME` prints the greeting in capitals. Keep the shouting code in its own helper file, shout.lib, which greet loads. Done when `sh test.sh` passes.'
LEAD_PROMPT="You lead a one-person team on this project. Give the worker this task: ${TASK} with --check 'sh test.sh'. The review gate is on: when the worker reports done, run teamctl verify on the task. If it passes, run teamctl accept. If it fails, send it back with teamctl reopen and say why, then verify again when the worker reports done."

say() { printf '%s\n' "$*"; }
die() { say "STOP: $*"; exit 1; }
# act "what" cmd args...: in a dry run only prints the command
act() {
  local what="$1"; shift
  if [ "$DRY" = 1 ]; then say "  [dry-run] would run ($what): $*"; return 0; fi
  say "  step: $what"
  "$@"
}

STARTED=0; RECPID=""; CLEANED=0; RUNS_DONE=0; RESULT="no run has failed and then passed by itself"

# ---------------------------------------------------------------- checks, snapshots
for t in tmux git jq python3 teamctl shasum; do command -v "$t" >/dev/null 2>&1 || die "$t is not installed"; done
[ "$(printf '%s' "$APP" | cut -c1-10)" = /tmp/demo/ ] || die "internal: sample folder is not under /tmp/demo"
if [ -e "$APP" ] && [ ! -e "$MARK" ]; then die "$APP exists and this script did not make it. Not touching it."; fi
if [ "$DRY" = 0 ] && tmux -L "$SOCK" list-sessions >/dev/null 2>&1; then die "a tmux server named '$SOCK' is already running. Not touching it."; fi
if (cd "$START_DIR" && teamctl teams --json 2>/dev/null | jq -e --arg s "$SESSION" '.[] | select(.session == $s)' >/dev/null 2>&1); then
  die "a team with session $SESSION already exists. Not touching it."
fi

snapshot() { # prints one line per thing that must not change
  echo "claude settings   $(shasum "$REAL_HOME/.claude/settings.json" 2>/dev/null | cut -c1-12)"
  echo "global git config $(git config --global -l 2>/dev/null | shasum | cut -c1-12)"
  echo "wolfmux config    $(find "$REAL_HOME/.config/wolfmux" -maxdepth 1 -type f 2>/dev/null | sort | xargs shasum 2>/dev/null | shasum | cut -c1-12)"
  echo "policy (here)     $(cd "$START_DIR" && teamctl policy 2>&1 | shasum | cut -c1-12)"
  if [ "$DRY" = 1 ]; then echo "tmux options      (not read in a dry run: no tmux call is made)"; else echo "tmux options      $(tmux show-options -g 2>&1 | shasum | cut -c1-12)"; fi
  echo "other teams       $(cd "$START_DIR" && teamctl teams --json 2>/dev/null | jq -cS 'map({team,state,lead,agents,session})' 2>/dev/null | shasum | cut -c1-12)"
}
claude_json_entries() { local c; c="$(grep -c '"/tmp/demo/app"' "$REAL_HOME/.claude.json" 2>/dev/null)"; echo "${c:-0}"; }
BEFORE="$(snapshot)"
CJ_BEFORE="$(claude_json_entries)"

# ---------------------------------------------------------------- the opening text
cat <<EOF

=== Wolfmux live demo recording $LABEL===

What this will do:
  * Make a tiny sample project in $APP (a shell greeter, one test, a .gitignore with *.lib).
  * Start a team there with its own tmux server (socket '$SOCK'): a lead and a worker, both
    Sonnet, live Claude Code. Review gate on for this sample project only (teamctl policy preset delivery).
  * Type ONE prompt into the lead. Nothing else is typed. The lead gives the worker a normal task.
    The sample project is set up so that a file is easy to miss (*.lib is ignored by git).
  * Record a text cast of both panes. Home folder shown as /Users/demo (said in the video).
  * Up to $MAX_RUNS runs (fixed), at most $((RUN_LIMIT / 60)) minutes each, about 10-15 minutes a typical run.
    It stops at the first run where verify truly failed, the worker fixed it and the lead accepted.
    A run whose cast shows a private name is thrown away and counts as a run.
  * After each run it ends the sample team (teamctl destroy --purge --yes, only for $APP, only
    after checking the folder and the session name), stops its tmux server, and resets $APP.
  * It also ends the team on Ctrl-C, on an error and at the time limit. Then it prints proof
    that no pane is left and that your other teams and settings are unchanged.
  * Casts and prompts are saved in $OUT. Nothing is rendered or uploaded here.

What it never touches: ~/.claude/settings.json, global git config, wolfmux policies and defaults,
tmux options, your other teams. Claude Code may add an entry for $APP to ~/.claude.json (the
folder trust). The script does not edit that file and does not restore it; it only says if an entry appeared.
The agents on this Mac load your own Claude rules, so a run can show names. The leak check
throws such a run away.
EOF
if [ "$DRY" = 1 ]; then
  say ""; say "--- state now (it must be the same after a real run) ---"; echo "$BEFORE"
  say "  entries for $APP in ~/.claude.json: $CJ_BEFORE"
else
  printf '\nPress Enter to start, Ctrl-C to stop (nothing has been changed yet): '
  read -r _ || exit 1
fi

# ---------------------------------------------------------------- teardown
sample_ok() { # every stop/remove/destroy passes through here
  [ "$STARTED" = 1 ] || return 1
  [ "$(cd "$APP" 2>/dev/null && pwd -P)" = "$APP" ] || return 1
  [ -e "$MARK" ] || return 1
  [ "$(git -C "$APP" rev-parse --show-toplevel 2>/dev/null)" = "$APP" ] || return 1
  (cd "$APP" && WOLFMUX_TMUX_SOCKET=$SOCK teamctl teams --json 2>/dev/null | jq -e --arg s "$SESSION" 'length == 1 and .[0].session == $s' >/dev/null 2>&1)
}
teardown() {
  [ "$CLEANED" = 1 ] && return 0
  [ -n "$RECPID" ] && kill "$RECPID" >/dev/null 2>&1
  RECPID=""
  if [ "$STARTED" = 1 ]; then
    if sample_ok; then
      say "  ending the sample team (folder and session checked)"
      (cd "$APP" && WOLFMUX_TMUX_SOCKET=$SOCK teamctl destroy --purge --yes) || say "  WARNING: teamctl destroy failed; run it by hand in $APP with WOLFMUX_TMUX_SOCKET=$SOCK"
      tmux -L "$SOCK" kill-server >/dev/null 2>&1
    else
      say "  WARNING: the sample team does not look like the one this script made; I did NOT destroy anything."
      return 1
    fi
  fi
  STARTED=0
  return 0
}
prove() {
  say ""; say "--- proof after the end ---"
  if tmux -L "$SOCK" list-panes -a >/dev/null 2>&1; then say "FAIL: panes still exist on socket $SOCK"; else say "ok: no tmux server or pane left on socket '$SOCK'"; fi
  n="$(ps -axo command | grep -F "tmux -L $SOCK" | grep -vc grep)"; say "ok-check: processes of 'tmux -L $SOCK': $n"
  AFTER="$(snapshot)"
  if [ "$AFTER" = "$BEFORE" ]; then say "ok: settings, policy, tmux options and the list of other teams are the same as before"
  else say "DIFFERENT from before (before | after):"; diff <(echo "$BEFORE") <(echo "$AFTER"); fi
  say "entries for $APP in ~/.claude.json: before $CJ_BEFORE, after $(claude_json_entries)"
  say "not proven: that nothing else on this Mac read or wrote ~/.claude.json meanwhile (other live sessions write it)."
}
finish() { teardown; CLEANED=1; }
trap 'say "interrupted"; finish; prove; exit 130' INT TERM
trap 'finish' EXIT

# ---------------------------------------------------------------- one run
reset_app() {
  [ "$APP" = /tmp/demo/app ] || die "internal: refusing to reset $APP"
  act "reset the sample project" rm -rf "$APP"
  if [ "$DRY" = 1 ]; then say "  [dry-run] would make $APP from $HERE/sample (git init, one commit by 'demo')"; return 0; fi
  mkdir -p "$APP" "$OUT" && touch "$MARK"
  cp "$HERE/sample/greet" "$HERE/sample/test.sh" "$APP/" && cp "$HERE/sample/gitignore" "$APP/.gitignore" && chmod +x "$APP/greet"
  (cd "$APP" && git init -q -b main && git add -A && git -c user.name=demo -c user.email=demo@example.invalid commit -qm "greet: plain greeting")
}
pane_of() { tmux -L "$SOCK" list-panes -a -F '#{pane_id}|#{@ai_role}' 2>/dev/null | awk -F'|' -v r="$1" '$2 == r {print $1; exit}'; }
scroll() { tmux -L "$SOCK" capture-pane -p -S - -t "$1" 2>/dev/null; }
wait_ready() { # pane name
  local i=0 trusted=0 t
  while [ $i -lt 60 ]; do
    t="$(tmux -L "$SOCK" capture-pane -p -t "$1" 2>/dev/null)"
    if printf '%s' "$t" | grep -qiE 'trust this folder|Do you trust'; then
      if [ $trusted = 0 ]; then say "  the $2 asked to trust the sample folder: pressing Enter (this adds an entry for $APP to ~/.claude.json)"; tmux -L "$SOCK" send-keys -t "$1" Enter; trusted=1; fi
    elif printf '%s' "$t" | grep -qE 'for shortcuts|❯|> $'; then return 0; fi
    sleep 3; i=$((i+1))
  done
  return 1
}
one_run() {
  local n="$1" cast="$OUT/run$n.cast" ok=0 waited=0 lead worker L firstfail firstpass acc
  say ""; say "=== run $n of $MAX_RUNS ==="
  reset_app
  STARTED=1
  if [ "$DRY" = 1 ]; then
    say "  [dry-run] would run in $APP with WOLFMUX_TMUX_SOCKET=$SOCK:"
    say "    teamctl start sonnet --no-attach"
    say "    teamctl spawn worker sonnet"
    say "    teamctl policy preset delivery"
    say "  [dry-run] would wait until both panes show the Claude prompt (up to 3 min; Enter on the folder-trust question)"
    say "  [dry-run] would start the recorder: python3 $HERE/record.py $cast 100 30 -- bash $HERE/viewer.sh"
    say "  [dry-run] would type ONE prompt into the lead pane (tmux send-keys), then Enter:"
    say "      $LEAD_PROMPT"
    say "  [dry-run] would poll every 5 s for up to ${RUN_LIMIT}s: the lead's pane history must show 'verify failed', later 'verify passed', then 'accepted:'"
    say "  [dry-run] would stop the recorder, run: python3 -I $HERE/leakcheck.py $cast ; keep the cast only if clean"
    say "  [dry-run] would end the team: teamctl destroy --purge --yes (after the folder + session check), tmux -L $SOCK kill-server"
    STARTED=0
    return 0
  fi
  export WOLFMUX_TMUX_SOCKET=$SOCK
  (cd "$APP" && teamctl start sonnet --no-attach) || { say "  teamctl start failed"; return 2; }
  (cd "$APP" && teamctl spawn worker sonnet) || { say "  teamctl spawn failed"; return 2; }
  (cd "$APP" && teamctl policy preset delivery) >/dev/null || { say "  policy preset failed"; return 2; }
  lead="$(pane_of lead)"; worker="$(pane_of worker)"
  [ -n "$lead" ] && [ -n "$worker" ] || { say "  could not find both panes"; return 2; }
  tmux -L "$SOCK" resize-window -t "$lead" -x 100 -y 40 >/dev/null 2>&1
  tmux -L "$SOCK" resize-window -t "$worker" -x 100 -y 40 >/dev/null 2>&1
  wait_ready "$lead" lead || { say "  lead never showed its prompt"; return 2; }
  wait_ready "$worker" worker || say "  (worker prompt not seen yet; going on)"
  say "  recording to $cast"
  DEMO_SOCK=$SOCK LEAD_PANE=$lead WORKER_PANE=$worker DEMO_HOME_REAL=$REAL_HOME \
    python3 "$HERE/record.py" "$cast" 100 30 -- bash "$HERE/viewer.sh" >/dev/null 2>&1 &
  RECPID=$!
  sleep 4
  tmux -L "$SOCK" send-keys -t "$lead" -l "$LEAD_PROMPT"; sleep 1; tmux -L "$SOCK" send-keys -t "$lead" Enter
  say "  prompt sent; waiting (limit ${RUN_LIMIT}s)"
  while [ $waited -lt $RUN_LIMIT ]; do
    sleep 5; waited=$((waited+5))
    L="$(scroll "$lead")"
    firstfail="$(printf '%s\n' "$L" | grep -n 'verify failed' | head -1 | cut -d: -f1)"
    firstpass="$(printf '%s\n' "$L" | grep -n 'verify passed' | tail -1 | cut -d: -f1)"
    acc="$(printf '%s\n' "$L" | grep -n 'accepted:' | tail -1 | cut -d: -f1)"
    if [ -n "$acc" ] && [ -n "$firstpass" ]; then
      [ -n "$firstfail" ] && [ "$firstfail" -lt "$firstpass" ] && ok=1
      break
    fi
    [ $((waited % 60)) = 0 ] && say "  ... ${waited}s"
  done
  sleep 8
  kill "$RECPID" >/dev/null 2>&1; RECPID=""; sleep 1
  teardown
  say "  checking the cast for private names"
  if ! python3 -I "$HERE/leakcheck.py" "$cast"; then rm -f "$cast"; say "  run $n: thrown away (leak)"; return 3; fi
  printf '%s\n' "$LEAD_PROMPT" >"$OUT/run$n.prompt.txt"
  if [ $ok = 1 ]; then say "  run $n: verify failed, was fixed, passed, accepted. KEEP $cast"; return 0; fi
  if [ $waited -ge $RUN_LIMIT ]; then say "  run $n: time limit, no accept. cast kept as $cast (not the one)"; return 4; fi
  say "  run $n: accepted without a failed verify (nothing to show). cast kept as $cast"; return 5
}

# ---------------------------------------------------------------- the loop
export LEAKWORDS_FILE="${LEAKWORDS_FILE:-$REAL_HOME/.wolfmux/evidence/wolfmux-launch/demo/private-words.txt}"
[ -s "$LEAKWORDS_FILE" ] || die "the private words file is missing or empty ($LEAKWORDS_FILE); the leak check cannot run"
python3 -I "$HERE/leakcheck.py" --self-test >/dev/null 2>&1 || die "the leak check self-test failed; not recording"
say ""; say "leak check self-test: ok (planted account name, home path, host names, email, made-up listed words: all found, also when split by colour codes)"
n=1; found=0
while [ $n -le $MAX_RUNS ]; do
  one_run "$n"; rc=$?
  RUNS_DONE=$n
  if [ $rc = 0 ] && [ "$DRY" = 0 ]; then found=1; break; fi
  [ "$DRY" = 1 ] && break
  say "  runs used so far: $n of $MAX_RUNS"
  n=$((n+1))
done
finish
if [ "$DRY" = 1 ]; then
  say ""; say "dry run done: nothing was started, written or deleted."
  exit 0
fi
prove
say ""
if [ $found = 1 ]; then say "RESULT: run $RUNS_DONE has a true failed verify, a fix and an accept. Runs used: $RUNS_DONE. Cast: $OUT/run$RUNS_DONE.cast"
else say "RESULT: no run failed and then passed by itself in $RUNS_DONE runs. Use the scripted demo. Casts are in $OUT."; fi

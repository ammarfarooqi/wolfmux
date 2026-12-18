#!/bin/bash
# live.sh: record the launch demo with two live Claude Code agents (a lead and a worker, both
# Sonnet) in a tiny sample project. Start it yourself from a Terminal window:
#
#     bash /tmp/demo/live.sh            (add --dry-run to only check and print every command)
#
# It prints what it will do and waits for Enter. Ctrl-C there changes nothing.
# It records text only (a cast file). Nothing is rendered or uploaded here.
#
# DEMO_DIR, DEMO_RUN_LIMIT, DEMO_START_LIMIT, DEMO_END_LIMIT and DEMO_POLL exist for the stub test
# (demo/test-live.py) only. The cap of 5 runs is a constant.
set -u
ORIG_TMUX="${TMUX:-}"   # remembered for the human check: the unset loop below clears it
trap '' PIPE      # a '| tee' that ends must not kill the clean-up

# ---------------------------------------------------------------- environment: nothing inherited
for v in $(env | cut -d= -f1 | grep -E '^(WOLFMUX|TEAM|BEADS|TMUX)[A-Za-z0-9_]*$') TMUX TMUX_PANE; do unset "$v"; done
unset WOLFMUX_ROOT

# The DEMO_* settings exist for the stub test only. Without DEMO_TEST=1 every inherited DEMO_* variable
# is cleared here, before the first use, and the built-in values are used.
for v in $(env | cut -d= -f1 | grep '^GIT_'); do unset "$v"; done   # GIT_DIR and friends would send the sample commit to another repo
if [ "${DEMO_TEST:-}" != 1 ]; then for v in $(env | cut -d= -f1 | grep '^DEMO_'); do unset "$v"; done; fi

MAX_RUNS=3          # fixed: not an option
TOTAL_LIMIT="${DEMO_TOTAL_LIMIT:-3600}"   # seconds from Enter to the end of the clean-up: fixed 60 minutes
MINWORK="${DEMO_MINWORK:-300}"            # a try needs at least this much working time
RUN_LIMIT="${DEMO_RUN_LIMIT:-720}"       # seconds from the prompt to the accept
START_LIMIT="${DEMO_START_LIMIT:-120}"   # seconds for each of start, preset, spawn, and for each of the 2 "ready" waits
END_LIMIT="${DEMO_END_LIMIT:-150}"       # seconds for destroy
POLL="${DEMO_POLL:-5}"
REALTMP="$(cd /tmp && pwd -P)"   # the real path (/tmp is a link to /private/tmp)
D="${DEMO_DIR:-$REALTMP/demo}"
LID="${DEMO_LAUNCH_ID:-$(date +%Y%m%d-%H%M%S)-$$}"   # made by this run (a given id is the stub test only)   # one new folder per launch: a second launch never meets an old store
LD=$D/$LID
OUT=$LD/out
MADE=$D/made.txt    # the folders this script made
SOCK=demo           # its own tmux server; the real team's server is never touched
HERE="$(cd "$(dirname "$0")" && pwd -P)"
START_DIR="$PWD"
DRY=0
[ "${1:-}" = "--dry-run" ] && DRY=1
REAL_HOME="$HOME"
LABEL=""; [ "$DRY" = 1 ] && LABEL="(DRY RUN: nothing is started, written or deleted) "

TASK='greet.py: add a --shout flag. `python3 greet.py --shout NAME` prints the greeting in capitals. Keep the shouting code in its own helper module, lib/shout.py, which greet.py imports. Done when `python3 test_greet.py` passes.'
LEAD_PROMPT="You lead a one-person team on this project. Give the worker this task: ${TASK} with --check 'python3 test_greet.py' and --done 'the --shout flag works and the test passes'. The review gate is on: when the worker reports done, run teamctl verify on the task. If it passes, run teamctl accept. If it fails, send it back with teamctl reopen and say why, then verify again when the worker reports done."

say() { printf '%s\n' "$*"; }
die() { say "STOP: $*"; exit 1; }
tcs() { # dir args...: teamctl in that folder with the demo socket, with a time limit (reads: output is captured by the caller)
  local d="$1"; shift
  tmo "$READ_LIMIT" "$d" "$@"
}
# killgrp PGID: TERM, then KILL, the whole process group; returns 0 only when nothing of it is left
killgrp() {
  local g="$1" i=0
  [ -n "$g" ] || return 0
  kill -TERM -- "-$g" 2>/dev/null
  while [ $i -lt 6 ] && kill -0 -- "-$g" 2>/dev/null; do sleep 0.5; i=$((i + 1)); done
  kill -KILL -- "-$g" 2>/dev/null; sleep 0.5
  if kill -0 -- "-$g" 2>/dev/null; then return 1; fi
  return 0
}
RUNPG=""; GROUP_LEFT=""; READ_LIMIT="${DEMO_READ_LIMIT:-60}"   # seconds for each read-only teamctl call (one real status took 26 s)
# tmo SECONDS DIR teamctl-args...: teamctl in DIR (demo socket, this command only), in its OWN process group,
# killed with all its children after the limit (exit 124). Callers redirect the output of tmo itself.
tmo() { TSOCK=$SOCK _tmo "$@"; }          # the demo socket for this one command
tmo_plain() { TSOCK="" _tmo "$@"; }        # no WOLFMUX_* at all (reads in the start folder)
_tmo() {
  local s="$1" d="$2" p i=0 rc; shift 2
  # set -m: the child is its own process group at once (no gap for a signal) and keeps the terminal,
  # which teamctl's human check needs. stdin is /dev/null; teamctl reads the tty itself.
  set -m
  ( cd "$d" && { [ -z "$TSOCK" ] || export WOLFMUX_TMUX_SOCKET=$TSOCK; } && exec teamctl "$@" ) </dev/null & p=$!
  set +m
  [ "${DEMO_TEST:-}" = 1 ] && [ -n "${DEMO_RACE:-}" ] && sleep "$DEMO_RACE"   # stub test only: widens the gap between & and RUNPG
  RUNPG=$p
  while kill -0 "$p" 2>/dev/null; do
    if [ $i -ge $((s * 2)) ]; then
      killgrp "$p" || GROUP_LEFT="$p"
      wait "$p" 2>/dev/null; [ -z "$GROUP_LEFT" ] && RUNPG=""; return 124
    fi
    sleep 0.5; i=$((i + 1))
  done
  wait "$p"; rc=$?; RUNPG=""; return $rc
}

exec 3>&1   # the screen, kept for the signal handler
T0=$(date +%s); STARTED=0; CUR=""; CURNAME=""; RECPID=""; CLEANED=0; RUNS_DONE=0; HALT=0; FOREIGN=0

# ---------------------------------------------------------------- checks, snapshots
for t in tmux git jq python3 teamctl shasum sqlite3 df; do command -v "$t" >/dev/null 2>&1 || die "$t is not installed"; done
case "$D" in */demo) ;; *) die "internal: the demo folder must end in /demo" ;; esac
[ "${DEMO_TEST:-}" = 1 ] || [ "$D" = "$REALTMP/demo" ] || die "internal: the demo folder must be exactly $REALTMP/demo"
case "$LID" in ""|*[!A-Za-z0-9-]*) die "internal: bad launch id" ;; esac
[ ! -e "$LD" ] || die "the launch folder $LD already exists. Not touching it."
if [ "$DRY" = 0 ] && tmux -L "$SOCK" list-sessions >/dev/null 2>&1; then die "a tmux server named '$SOCK' is already running. Not touching it."; fi
LEFT=0   # folders of earlier launches: all of them must be ones this script made (listed in made.txt)
for f in "$D"/*/app[1-5]; do
  [ -e "$f" ] || continue
  grep -qxF "$f" "$MADE" 2>/dev/null || die "$f exists and this script did not make it. Not touching it."
  LEFT=$((LEFT + 1))
done
# the disk limit: teamctl spawn refuses below 20 GB free (WOLFMUX_DISK_MIN_GB)
FREE_GB="$(df -k "$REAL_HOME" | awk 'NR==2 {print int($4/1048576)}')"
NEED_GB="${DEMO_NEED_GB:-21}"
if [ "${FREE_GB:-0}" -lt "$NEED_GB" ]; then die "not enough free disk: ${FREE_GB} GB free, need about ${NEED_GB} GB (teamctl spawn refuses below 20 GB). Missing about $((NEED_GB - FREE_GB)) GB."; fi

teams_names() { # team and session names only: state and counts change by themselves
  local j; j="$(tmo_plain "$READ_LIMIT" "$START_DIR" teams --json 2>/dev/null)" || j="$(tmo_plain "$READ_LIMIT" "$START_DIR" teams --json 2>/dev/null)" || { echo "UNREADABLE"; return; }
  printf '%s' "$j" | jq -cS '[.. | objects | select(has("team") and has("session")) | {team,session}] | sort' 2>/dev/null || echo "UNREADABLE"
}
hash_of() { shasum | cut -c1-12; }
hline() { # name, then a command: its output hashed, or UNREADABLE when the command fails ("could not check", never "same")
  local n="$1" o; shift
  if o="$("$@" 2>/dev/null)"; then echo "$n $(printf '%s' "$o" | hash_of)"; else echo "$n UNREADABLE"; fi
}
wcfg() { [ -d "$REAL_HOME/.config/wolfmux" ] && find "$REAL_HOME/.config/wolfmux" -maxdepth 1 -type f | sort | xargs shasum; }
spol() { (cd "$START_DIR" && git rev-parse --show-toplevel >/dev/null 2>&1 && tmo_plain "$READ_LIMIT" "$START_DIR" policy); }
sstate() { ls "$REAL_HOME/.wolfmux/state" | grep -vE '^app[1-5]-' || [ $? = 1 ]; }
snapshot() { # one line per thing that must not change; "UNREADABLE" = could not check
  hline claude-settings shasum "$REAL_HOME/.claude/settings.json"
  hline global-git-config git config --global -l
  hline wolfmux-config wcfg
  hline policy-of-start-dir spol
  if [ "$DRY" = 1 ]; then echo "tmux-options UNREADABLE"; else hline tmux-options tmux -L wolfmux show-options -g; fi
  local v u=""; v="$(teams_names)"; case "$v" in *UNREADABLE*) u=UNREADABLE ;; esac
  if [ -n "$u" ]; then echo "teams-names UNREADABLE"; else echo "teams-names $(printf '%s' "$v" | hash_of)"; fi
  hline state-folders sstate
}
claude_json_entries() { local c; c="$(grep -c 'demo/[^/]*/app[1-5]' "$REAL_HOME/.claude.json" 2>/dev/null)"; echo "${c:-0}"; }
BEFORE="$(snapshot)"
CJ_BEFORE="$(claude_json_entries)"

# ---------------------------------------------------------------- the human check (teamctl refuses 'policy preset' and 'destroy' with exit 77 otherwise)
human_ok() { # read-only; the installed teamctl's own test when it can be loaded, else a plain look
  [ -z "$ORIG_TMUX" ] || return 1
  [ -t 0 ] && [ -t 1 ] || return 1
  local lib="${DEMO_OPLIB:-$REAL_HOME/.config/wolfmux/lib/operator.sh}"
  if [ -r "$lib" ]; then ( . "$lib" && operator_is_human ) >/dev/null 2>&1; return $?; fi
  local pid=$$ i=0 c   # no library: a login process must be in the parent chain
  while [ $i -lt 30 ] && [ "${pid:-0}" -gt 1 ]; do
    c="$(ps -o comm= -p "$pid" 2>/dev/null)"; case "$c" in */login|login) return 0 ;; esac
    pid="$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')"; i=$((i + 1))
  done
  return 1
}
if human_ok; then HUMAN_LINE="human check: ok (this terminal is accepted by teamctl for policy preset and destroy)"
else
  HUMAN_LINE="human check: FAILED"
  if [ "$DRY" = 1 ]; then say "$HUMAN_LINE. Open Terminal or iTerm (not tmux, VS Code or an agent) and run this again; a real run stops here."
  else die "teamctl would refuse 'policy preset' and 'destroy' here (human check failed). Open Terminal or iTerm, not inside tmux, VS Code or an agent, and run it again. Nothing was started or changed."; fi
fi

POWER_LINE="Power: $(pmset -g batt 2>/dev/null | head -1 | sed 's/^Now drawing from //')."
case "$POWER_LINE" in *Battery*) POWER_LINE="$POWER_LINE WARNING: on battery. A run needs 8-60 minutes and a lot of power: plug in the charger first." ;; esac
# ---------------------------------------------------------------- the opening text
# Worst case of the clean-up after the work has ended (every step runs into its own limit):
#   recorder stop 5 s + 3 s, killing a stuck command about 5 s       = 15
#   the check before destroy: 3 reads, all twice (one retry)          = 6 * READ_LIMIT + 2
#   destroy                                                           = END_LIMIT
#   the proof: teams read twice + policy read                         = 3 * READ_LIMIT
#   the leak check and file work                                      = 20
CLEAN_MAX=$((15 + 6 * READ_LIMIT + 2 + END_LIMIT + 3 * READ_LIMIT + 20))
TRY_NEED=$((5 * START_LIMIT + MINWORK + CLEAN_MAX + 40))   # least time a new try needs, clean-up included
cat <<EOF

=== Wolfmux live demo recording $LABEL===

What this will do:
  * Make a tiny Python sample project in a new folder $LD/app1 (then app2 ... for later runs),
    with GitHub's standard Python .gitignore, unchanged. That file ignores lib/.
  * Start a team there with its own tmux server (socket '$SOCK'): a lead and a worker, both
    Sonnet, live Claude Code. Review gate on for the sample project only (teamctl policy preset delivery).
  * Type ONE prompt into the lead. Nothing else is typed. The lead gives the worker a normal task
    that asks for a file in lib/, so this mistake is easy to make. Nothing hints at a failure.
  * Record a text cast of both panes. Home folder shown as /Users/demo (said in the video).
  * At most $MAX_RUNS tries and at most $((TOTAL_LIMIT / 60)) minutes in all (both fixed in the code). The clock starts at Enter.
    A new try starts only if $((TRY_NEED / 60 + 1)) min are left (5 start/ready waits of ${START_LIMIT}s, $((MINWORK / 60)) min of work, $((CLEAN_MAX / 60 + 1)) min worst-case clean-up,
    about 40s of pauses). At the limit the running try is ended and cleaned up. Then it prints:
    "no live take, we use the scripted version".
    A typical run is 8-12 min. It stops at the first run where verify truly failed, the worker fixed
    it and the lead accepted (read from the sample project's task store, not from the screen).
    A run whose cast shows a private name is thrown away and counts as a try.
  * kill -9, a power cut or a crash can not be caught. Then end the sample team by hand:
      cd $LD/app1 (the folder of the try that was running) && WOLFMUX_TMUX_SOCKET=$SOCK teamctl destroy --purge --yes --force ; tmux -L $SOCK kill-server
  * After each run it ends the sample team: teamctl destroy --purge --yes --force, only for that
    folder, only after checking the folder, the session name and the project teamctl resolves.
    --force deletes the sample team's unmerged work (the worker's branch). It then stops its tmux
    server. It does the same on Ctrl-C, on an error and at the time limit, and then prints proof that no pane is left and that your other teams and settings are unchanged.
  * STOP IT WITH Ctrl-C. DO NOT CLOSE THE WINDOW. A closed window leaves the clean-up without a terminal:
    teamctl then refuses destroy (exit 77). The agents are stopped, but the worktree, branch and records stay.
    Then remove them by hand from Terminal or iTerm: cd <the folder of the try> && WOLFMUX_TMUX_SOCKET=$SOCK teamctl destroy --purge --yes --force
    (the error is in $OUT/signal.log).
  * The Mac is kept awake during the run (caffeinate). KEEP THE LID OPEN: caffeinate does not stop sleep when the lid is closed. $POWER_LINE
  * Casts and prompts are saved in $OUT. Nothing is rendered or uploaded here.

What stays on disk (this script deletes none of it): the folders $LD/app1.. , the sample teams'
state folders and task stores under ~/.wolfmux/state (names app1-xxxxxx ...), and the lead's Claude
transcript. teamctl destroy removes the teams' worktrees and branches and the worker's transcript, and
it adds one line to ~/.wolfmux/state/reclaimed.jsonl.
Leftovers of earlier launches in $D (made by this script, kept): $LEFT folder(s).

What it never touches: ~/.claude/settings.json, global git config, wolfmux policies and defaults,
tmux options, your other teams. Claude Code may add an entry for the sample folder to
~/.claude.json (the folder trust). The script does not edit that file and does not restore it; it
only says if entries appeared. The agents on this Mac load your own Claude rules, so a run can
show names. The leak check throws such a run away.

Disk free: ${FREE_GB} GB (teamctl spawn refuses below 20).
$HUMAN_LINE
EOF
if [ "$DRY" = 1 ]; then
  say ""; say "--- state now (it must be the same after a real run; UNREADABLE = could not check) ---"; echo "$BEFORE"
  say "  entries for the sample folders in ~/.claude.json: $CJ_BEFORE"
else
  printf '\nAT THE END, AND ON CTRL-C, AN ERROR OR THE TIME LIMIT, THE SAMPLE TEAM AND ITS UNMERGED WORK ARE DELETED. ONLY THE SAMPLE TEAM IS TOUCHED.\n'
  printf 'Press Enter to start, Ctrl-C to stop (nothing has been changed yet): '
  read -r _ || exit 1
  T0=$(date +%s)
  if command -v caffeinate >/dev/null 2>&1; then caffeinate -i -w $$ >/dev/null 2>&1 & disown; fi   # no sleep while this script runs
  mkdir -p "$D" "$LD" "$OUT" && : >>"$MADE"
fi

# ---------------------------------------------------------------- teardown
sample_ok() { # every destroy passes through here: folder, marker, session, project
  [ "$STARTED" = 1 ] && [ -n "$CUR" ] || return 1
  case "$CUR" in "$D/$LID"/app[1-5]) ;; *) return 1 ;; esac   # the only place this script acts: <real /tmp>/demo/<this launch>/appN
  [ "$(cd "$CUR" 2>/dev/null && pwd -P)" = "$CUR" ] || return 1
  grep -qxF "$CUR" "$MADE" 2>/dev/null || return 1
  [ "$(git -C "$CUR" rev-parse --show-toplevel 2>/dev/null)" = "$CUR" ] || return 1
  local j; j="$(tcs "$CUR" teams --json 2>/dev/null)" || return 1
  printf '%s' "$j" | jq -e --arg s "team-$CURNAME" '[.. | objects | select(has("session"))] | length == 1 and .[0].session == $s' >/dev/null 2>&1 || return 1
  local r; r="$(tcs "$CUR" status --json 2>/dev/null | jq -r '[.. | objects | .root? // empty] | first // empty' 2>/dev/null)"
  [ -n "$r" ] && [ "$r" = "$CUR" ] || return 1   # empty or other: not proven
  # no worker may work outside the sample folder (or this team's own worktree folder): purge would delete it
  local st bad; st="$(tcs "$CUR" status --json 2>/dev/null)" || return 1
  [ -n "$st" ] || return 1
  bad="$(printf '%s' "$st" | jq -r --arg c "$CUR" --arg w "$REAL_HOME/.wolfmux/worktrees/${CURNAME}-" \
    '[.. | objects | select(has("workdir") or has("repo")) | (.workdir // empty), (.repo // empty) | select(. != "")
      | select((. == $c or (startswith($c + "/")) or startswith($w)) | not)] | first // empty' 2>/dev/null)" || return 1
  FOREIGN=0
  if [ -n "$bad" ]; then FOREIGN=1; echo "a worker path is outside the sample folder: $bad"; return 1; fi
  return 0
}
stoprec() { # TERM the recorder, give it 5 s, then kill -9 (a viewer that never ends must not hang the clean-up)
  [ -n "$RECPID" ] || return 0
  local i=0; kill "$RECPID" >/dev/null 2>&1
  while kill -0 "$RECPID" 2>/dev/null && [ $i -lt 10 ]; do sleep 0.5; i=$((i + 1)); done
  if kill -0 "$RECPID" 2>/dev/null; then pkill -KILL -P "$RECPID" >/dev/null 2>&1; kill -KILL "$RECPID" >/dev/null 2>&1; fi
  wait "$RECPID" 2>/dev/null; RECPID=""
}
teardown() { # returns 0 only when the sample team is proven gone
  [ "$DRY" = 1 ] && return 0   # a dry run started nothing
  local lg="$OUT/teardown-${CURNAME:-none}.log" rc=0
  mkdir -p "$OUT" 2>/dev/null
  stoprec
  if [ -n "$RUNPG" ]; then   # a guarded command is still running (a signal came): kill its whole group first
    if ! killgrp "$RUNPG"; then GROUP_LEFT="$RUNPG"; fi
    [ -z "$GROUP_LEFT" ] && RUNPG=""
  fi
  if [ -n "$GROUP_LEFT" ]; then
    say "  ERROR: processes of a teamctl command (process group $GROUP_LEFT) could not be stopped. Nothing more is started."
    say "  By hand: kill -9 -- -$GROUP_LEFT ; then cd $CUR && WOLFMUX_TMUX_SOCKET=$SOCK teamctl destroy --purge --yes --force"
    rc=1; HALT=1
  fi
  if [ "$STARTED" = 1 ] && [ "$HALT" = 0 ]; then   # after a failed destroy: no second try
    if sample_ok >>"$lg" 2>&1 || { echo "sample_ok: one retry" >>"$lg"; sleep 2; sample_ok >>"$lg" 2>&1; }; then
      say "  ending the sample team (folder, session and project checked)"
      if ! tmo "$END_LIMIT" "$CUR" destroy --purge --yes --force >>"$lg" 2>&1; then
        say "  ERROR: teamctl destroy failed or hung. NOTHING more is started. Left: $CUR, the team $CURNAME, state folder ~/.wolfmux/state/${CURNAME}-*."
        say "  To remove it by hand: cd $CUR && WOLFMUX_TMUX_SOCKET=$SOCK teamctl destroy --purge --yes --force"
        rc=1; HALT=1
      fi
    else
      say "  WARNING: the sample team does not look like the one this script made, or a worker path is outside the sample folder; I did NOT destroy or purge anything (only the demo tmux server is ended). See $lg"
      if [ "$FOREIGN" = 1 ]; then say "  A worker path is outside the sample folder, so no purge command is given. Look first: cd $CUR && teamctl status"
      else say "  Look first, then by hand if it is right: cd $CUR && teamctl status ; then: cd $CUR && WOLFMUX_TMUX_SOCKET=$SOCK teamctl destroy --purge --yes --force   (from Terminal or iTerm)"; fi
      rc=1; HALT=1
    fi
  fi
  tmux -L "$SOCK" kill-server >>"$lg" 2>&1   # a server this script started is always killed
  [ $rc = 0 ] && STARTED=0
  return $rc
}
prove() {
  say ""; say "--- proof after the end ---"
  if tmux -L "$SOCK" list-panes -a >/dev/null 2>&1; then say "FAIL: panes still exist on socket $SOCK"; else say "ok: no tmux server or pane left on socket '$SOCK'"; fi
  local n; n="$(ps -axo command | grep -F "tmux -L $SOCK" | grep -vc grep)"; say "processes of 'tmux -L $SOCK': $n"
  local AFTER b a name; AFTER="$(snapshot)"
  while IFS= read -r b; do
    name="${b%% *}"; a="$(printf '%s\n' "$AFTER" | grep "^$name " | head -1)"
    case "$b$a" in *UNREADABLE*) say "could not check: $name";; *) if [ "$a" = "$b" ]; then say "same: $name"; else say "DIFFERENT: $name (before [$b] after [$a])"; fi;; esac
  done <<EOF2
$BEFORE
EOF2
  say "entries for the sample folders in ~/.claude.json: before $CJ_BEFORE, after $(claude_json_entries)"
  say "not proven: that nothing else on this Mac read or wrote ~/.claude.json meanwhile (other live sessions write it)."
}
finish() { [ "$CLEANED" = 1 ] && return 0; CLEANED=1; teardown >/dev/null; }
on_signal() { # name code
  trap '' INT TERM HUP   # a second Ctrl-C must not break the clean-up
  exec >&3 2>&3   # the trap runs inside the interrupted command, with its redirects: get the screen back
  ( say ""; say "interrupted ($1)"; say "  cleaning up the sample team: this can take up to $((CLEAN_MAX / 60 + 1)) minutes. Do not close the window." ) 2>/dev/null || true   # a subshell: with the terminal gone bash 3.2 keeps a failed notice in its buffer and the next $(...) would return it
  CLEANED=1; mkdir -p "$OUT" 2>/dev/null
  local jp   # a child started just before RUNPG was set: only all-digit pids whose parent is this script (leftover text must never be a kill target)
  for jp in $(jobs -p 2>/dev/null); do
    case "$jp" in ''|*[!0-9]*) continue ;; esac
    [ "$(ps -o ppid= -p "$jp" 2>/dev/null | tr -d ' ')" = "$$" ] || continue
    [ "$jp" = "$RECPID" ] && continue
    [ "${DEMO_TEST:-}" = 1 ] && echo "$jp" >>"$OUT/kill-targets.log"
    killgrp "$jp"; kill -KILL "$jp" >/dev/null 2>&1
  done
  teardown >>"$OUT/signal.log" 2>&1
  prove >>"$OUT/signal.log" 2>&1
  if [ "$1" = HUP ] && [ "$STARTED" = 1 ] && [ -n "$CUR" ] && [ "$FOREIGN" = 0 ]; then   # only when a team is still there
    say "  The window was closed: the clean-up had no terminal, so teamctl refused destroy or it failed (it refuses with exit 77 without a terminal; a timeout lands here too). The agents are stopped, but the worktree, branch and records of $CURNAME remain. By hand, from Terminal or iTerm: cd $CUR && WOLFMUX_TMUX_SOCKET=$SOCK teamctl destroy --purge --yes --force" >>"$OUT/signal.log"
  fi
  cat "$OUT/signal.log" 2>/dev/null || true
  exit "$2"
}
trap 'on_signal INT 130' INT
trap 'on_signal TERM 143' TERM
trap 'on_signal HUP 129' HUP
trap 'finish' EXIT

# ---------------------------------------------------------------- one run
make_app() { # n
  CURNAME="app$1"; CUR="$LD/$CURNAME"
  [ "$(dirname "$CUR")" = "$LD" ] || die "internal: bad folder"
  [ ! -e "$CUR" ] || die "$CUR exists. Not touching it."
  mkdir -p "$CUR"; echo "$CUR" >>"$MADE"
  cp "$HERE/sample/greet.py" "$HERE/sample/test_greet.py" "$CUR/" && cp "$HERE/sample/gitignore" "$CUR/.gitignore" || return 1
  mkdir -p "$CUR/.claude" && cp "$HERE/sample/claude-settings.json" "$CUR/.claude/settings.json" || return 1   # deny rules: a seatbelt, not a wall (see README)
  (cd "$CUR" && git init -q -b main && git add -A && git -c user.name=demo -c user.email=demo@example.invalid commit -qm "greet: plain greeting")
}
pane_of() { tmux -L "$SOCK" list-panes -a -F '#{pane_id}|#{@ai_role}' 2>/dev/null | awk -F'|' -v r="$1" '$2 == r {print $1; exit}'; }
win_of() { tmux -L "$SOCK" display-message -p -t "$1" '#{window_id}' 2>/dev/null; }
scroll() { tmux -L "$SOCK" capture-pane -p -J -S - -t "$1" 2>/dev/null; }
wait_ready() { # pane name
  local i=0 trusted=0 t
  while [ $i -lt $((START_LIMIT / POLL + 1)) ]; do
    t="$(tmux -L "$SOCK" capture-pane -p -t "$1" 2>/dev/null)"
    if printf '%s' "$t" | grep -qiE 'trust this folder|Do you trust'; then
      if [ $trusted = 0 ]; then say "  the $2 asked to trust the sample folder: pressing Enter (this adds an entry to ~/.claude.json)"; tmux -L "$SOCK" send-keys -t "$1" Enter; trusted=1; fi
    elif printf '%s' "$t" | grep -qE 'for shortcuts|❯|> $'; then return 0; fi
    sleep "$POLL"; i=$((i+1))
  done
  return 1
}
state_list() { ls "$REAL_HOME/.wolfmux/state" 2>/dev/null | grep "^${CURNAME}-" | sort; }
store_db() { # the one state folder that appeared after this run's start (never a wildcard over old ones)
  local f; f="$(state_list | grep -vxFf "$LD/state-before-$CURNAME.txt" 2>/dev/null)"
  [ "$(printf '%s\n' "$f" | grep -c .)" = 1 ] && [ -f "$REAL_HOME/.wolfmux/state/$f/store.db" ] && printf '%s' "$REAL_HOME/.wolfmux/state/$f/store.db"
}
# prints "pass" (a failed verify, then a passed one, then accepted), "nofail" (accepted, no failed verify), or "wait"
store_state() {
  local db tid rows st=wait; db="$(store_db)"; [ -n "$db" ] || { echo wait; return; }
  for tid in $(sqlite3 -readonly "$db" "select id from task where accepted_by is not null and accepted_by<>'' and status='closed'" 2>/dev/null); do
    rows="$(sqlite3 -readonly "$db" "select passed from check_run where kind='verify' and task_id='$tid' order by id" 2>/dev/null | tr '\n' ' ')"
    case "$rows" in *"0 "*"1 "*) echo pass; return ;; *"0 "*) st=wait ;; *) [ "$st" = wait ] && st=nofail ;; esac
  done
  echo "$st"
}
one_run() {
  local n="$1" cast="$OUT/run$n.cast" ok=0 nofail=0 capped=0 waited=0 lead worker base_l base_w
  say ""; say "=== run $n of $MAX_RUNS ==="
  if [ "$DRY" = 1 ]; then
    CURNAME="app$n"; CUR="$LD/$CURNAME"
    say "  [dry-run] would make $CUR from $HERE/sample (git init, one commit by 'demo')"
    say "  [dry-run] would run in $CUR, each with WOLFMUX_TMUX_SOCKET=$SOCK for that command only, each under a ${START_LIMIT}s watchdog:"
    say "    teamctl start sonnet --no-attach"
    say "    teamctl spawn worker sonnet"
    say "    teamctl policy preset delivery"
    say "  [dry-run] would wait until both panes show the Claude prompt (up to ${START_LIMIT}s; Enter on the folder-trust question)"
    say "  [dry-run] would start the recorder after the start banner: python3 $HERE/record.py $cast 100 32 -- bash $HERE/viewer.sh"
    say "  [dry-run] would type ONE prompt into the lead pane (tmux send-keys), then Enter:"
    say "      $LEAD_PROMPT"
    say "  [dry-run] would poll every ${POLL}s for up to ${RUN_LIMIT}s: sqlite3 -readonly on the sample store: verify rows 0 then 1 for a task that is closed and accepted"
    say "  [dry-run] would stop the recorder, run: python3 -I $HERE/leakcheck.py $cast (and each pane's own text); keep the cast only if clean"
    say "  [dry-run] would end the team: teamctl destroy --purge --yes --force (after the folder, session and project check), then tmux -L $SOCK kill-server"
    return 0
  fi
  make_app "$n" || { say "  could not make the sample folder; no start"; HALT=1; return 2; }
  state_list >"$LD/state-before-$CURNAME.txt"
  # before the first start: the project teamctl resolves here must be the sample folder
  local r0; r0="$(tcs "$CUR" status --json 2>/dev/null | jq -r '[.. | objects | .root? // empty] | first // empty' 2>/dev/null)"
  if [ -n "$r0" ] && [ "$r0" != "$CUR" ]; then say "  STOP: teamctl resolves the project $r0 here, not $CUR. Nothing was started."; HALT=1; return 2; fi
  STARTED=1
  tmo "$START_LIMIT" "$CUR" start sonnet --no-attach || { say "  teamctl start failed or hung"; teardown; return 2; }
  tmo "$START_LIMIT" "$CUR" policy preset delivery >/dev/null || { say "  policy preset failed or hung"; teardown; return 2; }   # before spawn: the worker's role prompt carries the rules
  tmo "$START_LIMIT" "$CUR" spawn worker sonnet || { say "  teamctl spawn failed or hung"; teardown; return 2; }
  lead="$(pane_of lead)"; worker="$(pane_of worker)"
  [ -n "$lead" ] && [ -n "$worker" ] || { say "  could not find both panes"; teardown; return 2; }
  if [ "$(win_of "$lead")" = "$(win_of "$worker")" ]; then
    tmux -L "$SOCK" resize-window -t "$lead" -x 201 -y 40 >/dev/null 2>&1
  else
    tmux -L "$SOCK" resize-window -t "$lead" -x 100 -y 40 >/dev/null 2>&1
    tmux -L "$SOCK" resize-window -t "$worker" -x 100 -y 40 >/dev/null 2>&1
  fi
  say "  waiting for the Claude prompt in both panes (up to ${START_LIMIT}s each)"
  wait_ready "$lead" lead || { say "  lead never showed its prompt"; teardown; return 2; }
  wait_ready "$worker" worker || say "  (worker prompt not seen yet; going on)"
  # the start banner (it can show account details) is not recorded: lines already on screen now are hidden
  base_l="$LD/base-lead.txt"; base_w="$LD/base-worker.txt"
  tmux -L "$SOCK" capture-pane -p -J -t "$lead" >"$base_l" 2>/dev/null; tmux -L "$SOCK" capture-pane -p -J -t "$worker" >"$base_w" 2>/dev/null
  say "  recording to $cast"
  DEMO_SOCK=$SOCK LEAD_PANE=$lead WORKER_PANE=$worker DEMO_HOME_REAL=$REAL_HOME DEMO_TMP_REAL="$(cd /tmp && pwd -P)" \
    DEMO_BASE_LEAD="$base_l" DEMO_BASE_WORKER="$base_w" DEMO_RUN="$n" DEMO_RUNS="$MAX_RUNS" \
    python3 "$HERE/record.py" "$cast" 100 32 -- bash "$HERE/viewer.sh" >/dev/null 2>&1 &
  RECPID=$!
  sleep 4
  tmux -L "$SOCK" send-keys -t "$lead" -l "$LEAD_PROMPT"; sleep 1; tmux -L "$SOCK" send-keys -t "$lead" Enter
  say "  prompt sent; waiting (limit ${RUN_LIMIT}s)"
  while [ $waited -lt "$RUN_LIMIT" ]; do
    if [ $(( $(date +%s) - T0 )) -ge $((TOTAL_LIMIT - CLEAN_MAX - 10)) ]; then capped=1; break; fi
    sleep "$POLL"; waited=$((waited + POLL))
    case "$(store_state)" in pass) ok=1; break ;; nofail) nofail=1; break ;; esac
    [ $((waited % 60)) -lt "$POLL" ] && say "  ... ${waited}s"
  done
  sleep 8
  scroll "$lead" | sed "s#$REAL_HOME#/Users/demo#g" >"$LD/pane-lead-$n.txt"; scroll "$worker" | sed "s#$REAL_HOME#/Users/demo#g" >"$LD/pane-worker-$n.txt"
  stoprec
  teardown || return 2
  say "  checking the cast and each pane's own text for private names"
  if ! python3 -I "$HERE/leakcheck.py" "$cast" "$LD/pane-lead-$n.txt" "$LD/pane-worker-$n.txt"; then rm -f "$cast" "$LD/pane-lead-$n.txt" "$LD/pane-worker-$n.txt"; say "  run $n: thrown away (leak or empty cast)"; return 3; fi
  rm -f "$LD/pane-lead-$n.txt" "$LD/pane-worker-$n.txt"
  printf '%s\n' "$LEAD_PROMPT" >"$OUT/run$n.prompt.txt"
  if [ $ok = 1 ]; then say "  run $n: verify failed, was fixed, passed, accepted. KEEP $cast"; return 0; fi
  if [ $capped = 1 ]; then say "  run $n: the 60-minute cap was reached; the try was ended and cleaned up. cast kept as $cast (not the one)"; return 6; fi
  if [ $nofail = 0 ] && [ $waited -ge "$RUN_LIMIT" ]; then say "  run $n: time limit, no accept. cast kept as $cast (not the one)"; return 4; fi
  say "  run $n: no failed verify before the accept (nothing to show). cast kept as $cast"; return 5
}

# ---------------------------------------------------------------- the loop
export LEAKWORDS_FILE="${LEAKWORDS_FILE:-$REAL_HOME/.wolfmux/evidence/wolfmux-launch/demo/private-words.txt}"
[ -s "$LEAKWORDS_FILE" ] || die "the private words file is missing or empty ($LEAKWORDS_FILE); the leak check cannot run"
python3 -I "$HERE/leakcheck.py" --self-test >/dev/null 2>&1 || die "the leak check self-test failed; not recording"
say ""; say "leak check self-test: ok (planted account name, home path, host names, email, made-up listed words: all found, also when split by colour codes or box borders)"
n=1; found=0
while [ $n -le $MAX_RUNS ]; do
  if [ "$DRY" = 0 ] && [ $((TOTAL_LIMIT - ($(date +%s) - T0))) -lt $TRY_NEED ]; then say "  time cap: not enough time is left for another try with its clean-up. No new try."; break; fi
  one_run "$n"; rc=$?
  RUNS_DONE=$n
  [ "$DRY" = 1 ] && break
  if [ $rc = 2 ] || [ "$HALT" = 1 ]; then say "  STOPPED after run $n: a step failed. No new run is started."; break; fi
  if [ $rc = 0 ]; then found=1; break; fi
  if [ $rc = 6 ]; then break; fi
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
if [ $found = 1 ]; then printf '%s of %s\n' "$RUNS_DONE" "$RUNS_DONE" >"$OUT/live.runs"; say "RESULT: run $RUNS_DONE has a true failed verify, a fix and an accept. Runs used: $RUNS_DONE. Cast: $OUT/run$RUNS_DONE.cast"
else say "RESULT: no live take, we use the scripted version. Tries used: $RUNS_DONE. Casts are in $OUT."; fi
[ $found = 1 ]

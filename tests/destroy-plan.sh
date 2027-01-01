#!/bin/bash
# destroy-plan.sh — `teamctl destroy --purge` looks at the team again right before it deletes.
# The made-up team and its helpers are in destroy-team.inc; single lanes are in destroy-lanes.sh, repositories inside them in destroy-nested.sh,
# and what the other commands do with the record of a process that runs in destroy-records.sh.
. "$(dirname "$0")/destroy-team.inc"

echo "== a running team"
new_team shop
check "the made-up team stands: two worktrees, work in one" 'nothing_gone && [ "$FE" != "$BE" ]'
purge
refused "a running team" "running" keep
check "a running team: the refusal prints the exact command that stops it" 'printf "%s" "$OUT" | grep -q "teamctl destroy --team shop$"'
check "a running team: its session is still there" 'tmux -L "$WOLFMUX_TMUX_SOCKET" list-sessions -F "#{session_name}" | grep -q -- "-shop$"'
stop_team
check "destroy without --purge stops it, and keeps both worktrees" '! tmux -L "$WOLFMUX_TMUX_SOCKET" list-sessions -F "#{session_name}" | grep -q -- "-shop$" && nothing_gone'

echo "== a look that cannot be read"
REAL_GIT="$(command -v git)"
REAL_TMUX="$(command -v tmux)"
/bin/mkdir -p "$WORK/shim"
export REAL_GIT REAL_TMUX
for sub in status rev-list for-each-ref; do
  printf '#!/bin/bash\nfor a in "$@"; do [ "$a" != "%s" ] || { echo "fatal: made up" >&2; exit 128; }; done\nexec "$REAL_GIT" "$@"\n' "$sub" >"$WORK/shim/git"
  /bin/chmod +x "$WORK/shim/git"
  OLD="$PATH"; PATH="$WORK/shim:$PATH"; GIT_BIN="$WORK/shim/git"; export GIT_BIN
  OUT="$(teamctl destroy --team "$T" --purge --force 2>&1 </dev/null)"; RC=$?
  PATH="$OLD"; unset GIT_BIN
  check "git $sub fails: refused, and nothing is gone" '[ "$RC" -ne 0 ] && nothing_gone && printf "%s" "$OUT" | grep -qi "cannot"'
  revive
done
/bin/rm -f "$WORK/shim/git"
printf '#!/bin/bash\nfor a in "$@"; do [ "$a" != "has-session" ] || { echo "error connecting to x (Permission denied)" >&2; exit 1; }; done\nexec "$REAL_TMUX" "$@"\n' >"$WORK/shim/tmux"
/bin/chmod +x "$WORK/shim/tmux"
OLD="$PATH"; PATH="$WORK/shim:$PATH"; export TMUX_BIN="$WORK/shim/tmux"
purge
PATH="$OLD"; unset TMUX_BIN; /bin/rm -f "$WORK/shim/tmux"
refused "tmux cannot say whether the team runs" "tmux"
/bin/cp "$STATE/agents/be.json" "$WORK/be.json"
echo '{ not json' >"$STATE/agents/be.json"
purge
refused "a record that is not JSON" "record"
jq '.workdir = ""' "$WORK/be.json" >"$STATE/agents/be.json"
purge
refused "a record without a worktree" "record"
/bin/mkdir -p "$WORK/elsewhere"; echo mine >"$WORK/elsewhere/mine.txt"
jq --arg p "$WORK/elsewhere" '.workdir = $p' "$WORK/be.json" >"$STATE/agents/be.json"
purge
refused "a record that points outside the worktrees folder" "outside"
check "that folder is as it was" '[ "$(cat "$WORK/elsewhere/mine.txt")" = mine ]'
/bin/cp "$WORK/be.json" "$STATE/agents/be.json"
/bin/mv "$BE/.git" "$WORK/be.git"
purge
refused "a working copy git does not know" "cannot"
/bin/mv "$WORK/be.git" "$BE/.git"
git init -q "$BE/inner"
purge
refused "a repository inside a working copy" "repository"
check "the refusal names the lane and what to do by hand" 'printf "%s" "$OUT" | grep -q "be: .*inner" && printf "%s" "$OUT" | grep -qi "move it\|by hand"'
/bin/rm -rf "$BE/inner"
mkdir -p "$BE/logs"; git -C "$BE" config core.excludesFile "$WORK/ignore"; echo logs/ >"$WORK/ignore"
git init -q "$BE/logs/inner"
purge
refused "a repository inside a git-ignored folder of a working copy" "repository"
/bin/rm -rf "$BE/logs"; git -C "$PROJECT" config --unset core.excludesFile
/bin/mkdir "$BE/closed"; echo x >"$BE/closed/x"; /bin/chmod 000 "$BE/closed"
purge
check "a folder that cannot be opened: refused, and nothing is gone" '[ "$RC" -ne 0 ] && nothing_gone'
/bin/chmod 755 "$BE/closed"; /bin/rm -rf "$BE/closed"
revive
TREES="$(dirname "$BE")"
/bin/mv "$BE" "$WORK/be.tree"; /bin/chmod 000 "$TREES"
OUT="$(teamctl destroy --team "$T" --purge --force 2>&1 </dev/null)"; RC=$?
/bin/chmod 755 "$TREES"; /bin/mv "$WORK/be.tree" "$BE"
check "a worktrees folder that cannot be opened is not the same as a lane that is gone: refused" '[ "$RC" -ne 0 ] && nothing_gone'
revive

echo "== the watch of a rotation (the session ended another way)"
WATCH="$STATE/run/be/rotation-start/11111111-2222-3333-4444-555555555555"
/bin/mkdir -p "$WATCH"; echo "9999999999 -" >"$WATCH/watch"; /bin/chmod 555 "$WATCH"
purge
check "a watch that cannot be ended: refused, and nothing is gone" '[ "$RC" -ne 0 ] && nothing_gone && [ -e "$WATCH/watch" ] && printf "%s" "$OUT" | grep -qi "rotation"'
/bin/chmod 755 "$WATCH" 2>/dev/null
revive
WATCH="$STATE/run/be/rotation-start/11111111-2222-3333-4444-555555555555"
/bin/mkdir -p "$WATCH"; echo "9999999999 -" >"$WATCH/watch"
raced "a commit, with a watch still there" 'cd "$BE" && git commit -q --allow-empty -m new' 'git -C "$BE" reset -q --hard HEAD~1'
check "a destroy that stops leaves the watch alone" '[ -e "$WATCH/watch" ]'

echo "== a team that changes between the first look and the delete"
raced "a new commit" 'cd "$BE" && git commit -q --allow-empty -m new' 'git -C "$BE" reset -q --hard HEAD~1'
raced "a new file" 'echo new >"$BE/new.txt"' '/bin/rm -f "$BE/new.txt"'
raced "another new file where there were some" 'echo new >"$FE/new.txt"' '/bin/rm -f "$FE/new.txt"'
raced "the content of a file that was already uncommitted" 'echo more >>"$FE/draft.txt"'
raced "the same size and the same modification time, other content" \
  'touch -r "$FE/draft.txt" "$TMPDIR/t"; tr a-z b-za <"$FE/draft.txt" >"$TMPDIR/d"; cat "$TMPDIR/d" >"$FE/draft.txt"; touch -r "$TMPDIR/t" "$FE/draft.txt"'
raced "a git-ignored file" 'echo SECRET=2 >"$FE/.env"'
raced "a detached HEAD with a commit" 'cd "$BE" && git checkout -q --detach && git commit -q --allow-empty -m loose' 'git -C "$BE" checkout -q "$BE_BR"'
raced "a changed record" 'jq ".branch = \"main\"" "$STATE/agents/be.json" >"$TMPDIR/r" && cat "$TMPDIR/r" >"$STATE/agents/be.json"' 'cat "$WORK/be.json" >"$STATE/agents/be.json"'
raced "one more teammate" 'jq ".role = \"zz\"" "$STATE/agents/be.json" >"$STATE/agents/zz.json"' '/bin/rm -f "$STATE/agents/zz.json"'
raced "a record that cannot be read any more" 'echo "{" >"$STATE/agents/be.json"' 'cat "$WORK/be.json" >"$STATE/agents/be.json"'
SESSION_NAME="$(jq -r '.session // empty' "$STATE/meta.json")"
[ -n "$SESSION_NAME" ] || SESSION_NAME="$(teamctl status --json --team "$T" | jq -r .session)"
export SESSION_NAME
raced "the team runs again" 'tmux -L "$WOLFMUX_TMUX_SOCKET" new-session -d -s "$SESSION_NAME" "sleep 600"'
check "the session that came back is not ended" 'tmux -L "$WOLFMUX_TMUX_SOCKET" has-session -t "=$SESSION_NAME"'
tmux -L "$WOLFMUX_TMUX_SOCKET" kill-session -t "=$SESSION_NAME" 2>/dev/null

echo "== the good case, unchanged"
OUT="$(teamctl destroy --team "$T" --purge 2>&1 </dev/null)"; RC=$?
check "work at risk still needs an answer or --force, and is listed" \
  '[ "$RC" -eq 1 ] && nothing_gone && printf "%s" "$OUT" | grep -q "draft.txt" && printf "%s" "$OUT" | grep -q "fe: work"'
git -C "$BE" checkout -q --detach; git -C "$BE" commit -q --allow-empty -m "be: loose"
OUT="$(teamctl destroy --team "$T" --purge --yes 2>&1 </dev/null)"; RC=$?
check "a commit on a detached HEAD counts as work at risk" \
  '[ "$RC" -eq 1 ] && nothing_gone && printf "%s" "$OUT" | grep "INCLUDING\|no branch" | grep -q . && printf "%s" "$OUT" | grep -A2 " be " | grep -q "HOLDS WORK"'
git -C "$BE" checkout -q "$BE_BR"
check "git-ignored files are counted in one line before the question, without names" \
  'printf "%s" "$OUT" | grep -q "1 git-ignored file" && ! printf "%s" "$OUT" | grep -q "[.]env"'
# A watcher as rotate.sh runs it: it lives as long as its watch file does.
WATCH="$STATE/run/be/rotation-start/11111111-2222-3333-4444-555555555555"
/bin/mkdir -p "$WATCH"; echo "9999999999 -" >"$WATCH/watch"
# what is there at the first deletion: the ledger line of a lane is written just before it goes
cat >>"$WORK/wolfmux/lib/reclaim.sh" <<'LIB'
eval "real_$(declare -f lane_removal_log)"
lane_removal_log() {
  ls "$STATE_DIR"/run/*/rotation-start/*/watch >>"$WOLFMUX_DATA/watch-at-delete" 2>/dev/null
  echo asked >>"$WOLFMUX_DATA/watch-asked"
  real_lane_removal_log "$@"
}
LIB
purge
check "a watch still alive is ended before the first deletion" '[ -s "$WOLFMUX_DATA/watch-asked" ] && [ ! -s "$WOLFMUX_DATA/watch-at-delete" ]'
check "a stopped team that did not change is destroyed: worktrees, branches, records" \
  '[ "$RC" -eq 0 ] && [ ! -e "$FE" ] && [ ! -e "$BE" ] && [ -z "$(git -C "$PROJECT" branch --list "ai/$T/*")" ] && [ ! -e "$STATE" ] && printf "%s" "$OUT" | grep -q "is gone"'
check "your checkout is as it was" '[ -z "$(git -C "$PROJECT" status --porcelain)" ] && [ "$(git -C "$PROJECT" worktree list | wc -l | tr -d " ")" = 1 ]'
new_team gone
stop_team
/bin/rm -rf "$BE"
purge
check "a working copy that was already deleted by hand does not block it" '[ "$RC" -eq 0 ] && [ ! -e "$FE" ] && [ ! -e "$STATE" ] && ! git -C "$PROJECT" show-ref --verify -q "refs/heads/$BE_BR"'

echo "== normal cases that are not refused"
new_team plain
stop_team
jq --arg p "$PROJECT" '.workdir = $p | .branch = "main" | .branch_created = "0"' "$STATE/agents/be.json" >"$TMPDIR/r" && cat "$TMPDIR/r" >"$STATE/agents/be.json"
purge
check "a worker in the project folder itself: the team goes, the project stays" \
  '[ "$RC" -eq 0 ] && [ ! -e "$STATE" ] && [ ! -e "$FE" ] && [ -f "$PROJECT/file.txt" ] && [ -d "$PROJECT/.git" ] && git -C "$PROJECT" show-ref --verify -q refs/heads/main'
git -C "$PROJECT" worktree remove --force "$BE"; git -C "$PROJECT" branch -qD "$BE_BR"
OTHER="$WORK/other repo"
git init -q -b main "$OTHER"; git -C "$OTHER" commit -q --allow-empty -m first
new_team cross
teamctl spawn srv glm53 --team cross --repo "$OTHER" --no-kickoff >/dev/null 2>&1
SRV="$(field cross srv workdir)"; SRV_BR="$(field cross srv branch)"
stop_team
purge
check "a lane in another repository goes too, and that repository stays" \
  '[ "$RC" -eq 0 ] && [ -n "$SRV" ] && [ ! -e "$SRV" ] && [ ! -e "$STATE" ] && ! git -C "$OTHER" show-ref --verify -q "refs/heads/$SRV_BR" && git -C "$OTHER" show-ref --verify -q refs/heads/main'
new_team gone2
stop_team
git -C "$BE" commit -q --allow-empty -m "be: only here"
/bin/rm -rf "$BE"
OUT="$(teamctl destroy --team "$T" --purge --yes 2>&1 </dev/null)"; RC=$?
check "a lane whose folder is gone: the commits of its branch still count as work" \
  '[ "$RC" -eq 1 ] && printf "%s" "$OUT" | grep -q "be: only here" && git -C "$PROJECT" show-ref --verify -q "refs/heads/$BE_BR" && [ -d "$FE" ]'

echo "== a lane that changes while the others are being deleted"
cat >>"$WORK/wolfmux/lib/reclaim.sh" <<'LIB'
eval "first_$(declare -f lane_removal_log)"
lane_removal_log() { [ "$1" != fe ] || [ -z "${LATE:-}" ] || bash -c "$LATE"; first_lane_removal_log "$@"; }
LIB
new_team late
stop_team
export LATE='echo late >"$BE/late.txt"'
OUT="$(teamctl destroy --team "$T" --purge --force 2>&1 </dev/null)"; RC=$?
unset LATE
check "it is kept, with its branch and record, the text says what is gone, and no branch went yet" \
  '[ "$RC" -eq 65 ] && [ -f "$BE/late.txt" ] && [ -f "$STATE/agents/be.json" ] && git -C "$PROJECT" show-ref --verify -q "refs/heads/$BE_BR" && [ ! -e "$FE" ] && printf "%s" "$OUT" | grep -q "Already deleted: fe" && lock_free &&
    [ -f "$STATE/agents/fe.json" ] && git -C "$PROJECT" show-ref --verify -q "refs/heads/$FE_BR"'
purge
check "and a second run takes the rest" '[ "$RC" -eq 0 ] && [ ! -e "$BE" ] && [ ! -e "$STATE" ] && [ -z "$(git -C "$PROJECT" branch --list "ai/$T/*")" ]'

echo "== a team that runs, though tmux does not show it"
# only a failing run needs it: the next case starts from the same picture
revive_hidden() { nothing_gone 2>/dev/null || { new_team "hidden$RANDOM"; }; runs_as be "$DEAF"; }
new_team hidden
SOCK="$(tmux -L "$WOLFMUX_TMUX_SOCKET" display-message -p '#{socket_path}')"
/bin/mv "$SOCK" "$SOCK.away"
purge
refused "the socket file of a running tmux is gone" "process [0-9]" keep
for zone in UTC Asia/Tokyo America/New_York; do
  export TZ="$zone"; purge; unset TZ
  refused "the same, asked in the time zone $zone" "process [0-9]" keep
done
for role in lead fe be; do
  /bin/cp "$STATE/agents/$role.json" "$WORK/$role.keep"
  jq 'del(.pane_started_utc)' "$WORK/$role.keep" >"$STATE/agents/$role.json"
done
for zone in UTC Asia/Kolkata America/New_York; do
  export TZ="$zone"; purge; unset TZ
  refused "records from before the UTC start time, asked in $zone" "process [0-9]" keep
done
for role in lead fe be; do cat "$WORK/$role.keep" >"$STATE/agents/$role.json"; done
LEAD_PID="$(jq -r .pane_pid "$STATE/agents/lead.json")"; BE_PID="$(jq -r .pane_pid "$STATE/agents/be.json")"
OUT="$(teamctl stop be --team "$T" 2>&1 </dev/null)"; RC=$?
check "stop, where tmux does not show the pane: it fails, names the process and keeps the record" \
  '[ "$RC" -ne 0 ] && printf "%s" "$OUT" | grep -q "process $BE_PID" && still_runs be "$BE_PID" && lock_free'
OUT="$(teamctl start fable --team "$T" --no-attach --skip-beads 2>&1 </dev/null)"; RC=$?
check "start: no second lead beside one that runs" \
  '[ "$RC" -ne 0 ] && printf "%s" "$OUT" | grep -q "process $LEAD_PID" && still_runs lead "$LEAD_PID" && lock_free'
tmux -L "$WOLFMUX_TMUX_SOCKET" kill-server 2>/dev/null; /bin/rm -f "$SOCK" # only a failing run started one
OUT="$(teamctl destroy --team "$T" --yes 2>&1 </dev/null)"; RC=$?
check "and destroy without --purge does not call it stopped: it fails and keeps the records of the processes" \
  '[ "$RC" -ne 0 ] && printf "%s" "$OUT" | grep -q "process [0-9]" && [ -n "$(jq -r .pane_pid "$STATE/agents/lead.json")" ] && [ "$(jq -r .state "$STATE/agents/be.json")" = running ] && lock_free'
/bin/mv "$SOCK.away" "$SOCK"
(trap "" HUP; exec sleep 300) &
DEAF=$!
sleep 0.3
runs_as be "$DEAF"
OUT="$(teamctl stop be --team "$T" 2>&1 </dev/null)"; RC=$?
check "stop: the same, and the record stays as it was" \
  '[ "$RC" -ne 0 ] && printf "%s" "$OUT" | grep -q "be (sleep), process $DEAF" && still_runs be "$DEAF" && lock_free'
check "the refusal says how to end it, and what to do when that is not enough" 'printf "%s" "$OUT" | grep -q "kill $DEAF, and if it stays: kill -9 $DEAF"'
OUT="$(teamctl restart be --team "$T" 2>&1 </dev/null)"; RC=$?
check "restart: no second process beside one that tmux does not show" \
  '[ "$RC" -ne 0 ] && printf "%s" "$OUT" | grep -q "process $DEAF" && still_runs be "$DEAF" && lock_free'
OUT="$(teamctl remove be --team "$T" --force --yes 2>&1 </dev/null)"; RC=$?
check "remove: refused, the lane and the record are there" \
  '[ "$RC" -ne 0 ] && printf "%s" "$OUT" | grep -q "process $DEAF" && still_runs be "$DEAF" && nothing_gone && lock_free'
revive_hidden
OUT="$(teamctl destroy --team "$T" --yes 2>&1 </dev/null)"; RC=$?
check "a process that outlives its session: destroy fails, names it and keeps its record" \
  '[ "$RC" -ne 0 ] && printf "%s" "$OUT" | grep -q "process $DEAF" && [ "$(jq -r .pane_pid "$STATE/agents/be.json")" = "$DEAF" ] && lock_free'
kill "$DEAF"; wait "$DEAF" 2>/dev/null
stop_team
jq --arg p "$$" '.pane_pid = $p | .pane_started_utc = "Mon Jan 1 00:00:00 2001"' "$STATE/agents/be.json" >"$TMPDIR/r" && cat "$TMPDIR/r" >"$STATE/agents/be.json"
purge
check "a process number that another process has now does not count" all_gone
new_team older
stop_team
OTHER_SECOND="$(LC_ALL=C ps -o lstart= -p "$$" | awk '{ split($4, t, ":"); printf "%s %s %s %s:%s:%02d %s", $1, $2, $3, t[1], t[2], (t[3] + 7) % 60, $5 }')"
jq --arg p "$$" --arg s "$OTHER_SECOND" 'del(.pane_started_utc) | .pane_pid = $p | .pane_started = $s' "$STATE/agents/be.json" >"$TMPDIR/r" && cat "$TMPDIR/r" >"$STATE/agents/be.json"
purge
check "nor does it in a record from before the UTC start time: no time zone moves the seconds" all_gone

echo "== the caller's own git variables"
new_team env
stop_team
git init -q "$WORK/empty"
OUT="$(GIT_DIR="$BE/.git" GIT_WORK_TREE="$BE" teamctl destroy --team "$T" --purge --yes 2>&1 </dev/null)"; RC=$?
check "GIT_DIR of the caller does not hide work" '[ "$RC" -eq 1 ] && nothing_gone && printf "%s" "$OUT" | grep -q "fe: work"'
OUT="$(GIT_DIR="$FE/.git" teamctl destroy --team "$T" --purge --yes 2>&1 </dev/null)"; RC=$?
check "nor does the one of the lane itself" '[ "$RC" -eq 1 ] && nothing_gone && printf "%s" "$OUT" | grep -q "fe: work"'
export WOLFMUX_HEAVY_LOCK="$WORK/heavy.lock"
for how in "run --" "heavy --quiet" "heavy --quiet --timeout 9"; do
  OUT="$(GIT_DIR="/a b" GIT_INDEX_FILE=i WM_CALLER_GIT=GIT_NAMESPACE=planted teamctl $how /bin/sh -c 'echo "<$GIT_DIR|$GIT_INDEX_FILE|${GIT_WORK_TREE-none}|${GIT_NAMESPACE-none}|$1>"' sh "x y" 2>&1 </dev/null)"; RC=$?
  check "teamctl $how: the caller's command gets the caller's git variables, and no others" '[ "$RC" -eq 0 ] && printf "%s" "$OUT" | grep -qF "</a b|i|none|none|x y>"'
done
git -C "$FE" commit -q --allow-empty -m "$(printf 'fe: \033]0;title\007 \302\233 red')"
ask
check "control characters of a commit subject do not reach the screen" \
  'printf "%s" "$OUT" | grep -q "fe: " && ! printf "%s" "$OUT" | LC_ALL=C grep -q "$(printf "[\001-\010\013-\037\177]")" && ! printf "%s" "$OUT" | LC_ALL=C grep -q "$(printf "\302\233")"'
jq '.repo = "/made\u001b[31mup"' "$STATE/agents/be.json" >"$TMPDIR/r" && /bin/cp "$STATE/agents/be.json" "$WORK/be.json" && cat "$TMPDIR/r" >"$STATE/agents/be.json"
purge
refused "a record field with control characters" "record" keep
check "and they do not reach the screen either" '! printf "%s" "$OUT" | LC_ALL=C grep -q "$(printf "\033")"'

echo "== a process that ignores the hangup of a restart"
new_team deaf
/bin/rm -f "$WORK/deaf-ready"
# the launcher is on the record; a restart takes it from there
launcher() { jq --arg l "$1" '.launcher = $l' "$STATE/agents/be.json" >"$TMPDIR/r" && cat "$TMPDIR/r" >"$STATE/agents/be.json"; }
launcher "$WORK/deafbin"
teamctl restart be --team "$T" >/dev/null 2>&1
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do [ ! -e "$WORK/deaf-ready" ] || break; sleep 0.5; done
launcher "$WOLFMUX_LAUNCHER_GLM53"
LEFT="$(pid_of be)"
OUT="$(teamctl restart be --team "$T" 2>&1 </dev/null)"; RC=$?
NEW="$(pid_of be)"
check "setup: the old process is still there after a restart of its pane" '[ -e "$WORK/deaf-ready" ] && [ "$LEFT" != "$NEW" ] && kill -0 "$LEFT"'
check "the new agent is on record as the process of its pane" '[ "$RC" -eq 0 ] && [ -n "$NEW" ] && [ "$NEW" = "$(pane_pid_of be)" ] && still_runs be "$NEW" && lock_free'
check "the restart names the old process and how to end it" 'printf "%s" "$OUT" | grep -q "process $LEFT" && printf "%s" "$OUT" | grep -q "kill -9 $LEFT"'
teamctl restart be --team "$T" >/dev/null 2>&1
/bin/mkdir -p "$BE/node_modules/x"; echo x >"$BE/node_modules/x/y"
tmux -L "$WOLFMUX_TMUX_SOCKET" set-option -g remain-on-exit on
kill -9 "$(pid_of be)"; sleep 1
OUT="$(teamctl prune --team "$T" 2>&1 </dev/null)"; RC=$?
check "prune leaves its lane alone, though the pane shows an agent that has exited" '[ -f "$BE/node_modules/x/y" ]'
/bin/rm -rf "$BE/node_modules"
OUT="$(teamctl stop be --team "$T" 2>&1 </dev/null)"; RC=$?
check "after one more restart stop still names it, and the record stays" '[ "$RC" -ne 0 ] && printf "%s" "$OUT" | grep -q "process $LEFT" && [ "$(jq -r .state "$STATE/agents/be.json")" = running ] && lock_free'
OUT="$(teamctl remove be --team "$T" --force --yes 2>&1 </dev/null)"; RC=$?
check "remove refuses" '[ "$RC" -ne 0 ] && printf "%s" "$OUT" | grep -q "process $LEFT" && nothing_gone && lock_free'
OUT="$(teamctl destroy --team "$T" --yes 2>&1 </dev/null)"; RC=$?
check "destroy does not call the team stopped" '[ "$RC" -ne 0 ] && printf "%s" "$OUT" | grep -q "process $LEFT" && lock_free'
purge
refused "destroy --purge while it lives" "process $LEFT" keep
kill -9 "$LEFT"; sleep 0.5
stop_team
purge
check "and once it has ended, the team goes" all_gone

echo "== a record that runs and names no process"
new_team nopid
tmux -L "$WOLFMUX_TMUX_SOCKET" kill-session -t "=$(jq -r .session "$STATE/meta.json")" 2>/dev/null; sleep 1
jq '.pane_pid = "" | .pane_started = "" | .pane_started_utc = ""' "$STATE/agents/be.json" >"$TMPDIR/r" && cat "$TMPDIR/r" >"$STATE/agents/be.json"
purge
refused "state running without a process number" "be: .*teamctl destroy --team $T --yes" keep
jq '.pane_pid = "0"' "$STATE/agents/be.json" >"$TMPDIR/r" && cat "$TMPDIR/r" >"$STATE/agents/be.json"
purge
refused "process number 0 is none" "be: .*names no process" keep
check "and nobody is told to end process 0, which is the caller's own group" '! printf "%s" "$OUT" | grep -q "kill 0\|process 0"'
stop_team
purge
check "the way out it names works" all_gone

echo "== a process that has ended, and that its parent has not collected"
new_team zombie
/usr/bin/perl -e '$| = 1; my $p = fork; exit 0 if !$p; print "$p\n"; sleep 60' >"$WORK/zombie" &
PARENT=$!
sleep 1
ZOMBIE="$(cat "$WORK/zombie")"
runs_as be "$ZOMBIE"
tmux -L "$WOLFMUX_TMUX_SOCKET" kill-session -t "=$(jq -r .session "$STATE/meta.json")" 2>/dev/null; sleep 1
check "setup: ps calls it a zombie" 'ps -o stat= -p "$ZOMBIE" | grep -q "^Z"'
purge
check "it does not hold the team" all_gone
kill "$PARENT"; wait "$PARENT" 2>/dev/null

echo
echo "$passed passed, $failed failed"
[ "$failed" -eq 0 ]

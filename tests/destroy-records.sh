#!/bin/bash
# destroy-records.sh — no command drops the record of a process that still runs: a handover (spawn --from-worktree),
# a start of the lead with another model, finish, and a pane that tmux made but would not set up.
# The made-up team and its helpers are in destroy-team.inc.
. "$(dirname "$0")/destroy-team.inc"

DEAF=""
deaf() { "$WORK/deafbin" & DEAF=$!; sleep 0.3; }
undeaf() { kill -9 "$DEAF" 2>/dev/null; wait "$DEAF" 2>/dev/null; }
# a tmux in front of the real one. FAULT=respawn: it starts the process and then says no. FAULT=tag: it does not label a pane,
# and says so once the agent in it has started.
/bin/mkdir -p "$WORK/bad"
cat >"$WORK/bad/tmux" <<TMUX
#!/bin/bash
case "\${FAULT:-} \$* " in
  "respawn "*" respawn-pane "*) "$(command -v tmux)" "\$@"; exit 1 ;;
  "tag "*" set-option "*" @ai_label "*) sleep 4; exit 1 ;;
esac
exec "$(command -v tmux)" "\$@"
TMUX
/bin/chmod +x "$WORK/bad/tmux"
record() { shasum <"$STATE/agents/$1.json"; }
kill_pane() { tmux -L "$WOLFMUX_TMUX_SOCKET" kill-pane -t "$(jq -r .pane_id "$STATE/agents/$1.json")"; sleep 0.5; }
deaf_pids() { pgrep -f "^/bin/bash $WORK/deafbin" | sort; }

echo "== a handover of a worktree whose agent still runs"
new_team hand
kill_pane be
deaf
runs_as be "$DEAF"
WAS="$(record be)"
OUT="$(teamctl spawn next glm53 --from-worktree be --team "$T" --no-kickoff 2>&1 </dev/null)"; RC=$?
check "it is refused, and names the process and how to end it" '[ "$RC" -ne 0 ] && printf "%s" "$OUT" | grep -q "be (.*), process $DEAF" && printf "%s" "$OUT" | grep -q "kill -9 $DEAF"'
check "nothing was changed: the record, the branch and the team are as they were" \
  '[ "$(record be)" = "$WAS" ] && [ "$(git -C "$BE" symbolic-ref --short HEAD)" = "$BE_BR" ] && [ ! -e "$STATE/agents/next.json" ] && nothing_gone && lock_free'
# the same process, left behind by a restart of an agent that was stopped since
if [ ! -f "$STATE/agents/be.json" ]; then new_team hand2; kill_pane be; fi
jq --arg l "$DEAF $(TZ=UTC LC_ALL=C ps -o lstart= -p "$DEAF" | xargs)" '.pane_pid = "" | .pane_started = "" | .pane_started_utc = "" | .state = "stopped" | .left_behind = $l' \
  "$STATE/agents/be.json" >"$TMPDIR/r" && cat "$TMPDIR/r" >"$STATE/agents/be.json"
WAS="$(record be)"
OUT="$(teamctl spawn next2 glm53 --from-worktree be --team "$T" --no-kickoff 2>&1 </dev/null)"; RC=$?
check "the same for a process that a restart left behind" \
  '[ "$RC" -ne 0 ] && printf "%s" "$OUT" | grep -q "process $DEAF" && [ "$(record be)" = "$WAS" ] && [ "$(git -C "$BE" symbolic-ref --short HEAD)" = "$BE_BR" ] && lock_free'
undeaf
if [ ! -f "$STATE/agents/be.json" ]; then new_team hand3; teamctl stop be --team "$T" >/dev/null 2>&1; fi
OUT="$(teamctl spawn next3 glm53 --from-worktree be --team "$T" --no-kickoff 2>&1 </dev/null)"; RC=$?
check "once it has ended, the worktree is handed over as before" \
  '[ "$RC" -eq 0 ] && [ ! -e "$STATE/agents/be.json" ] && [ "$(jq -r .workdir "$STATE/agents/next3.json")" = "$BE" ] && lock_free'
stop_team

echo "== a start of the lead with another model"
new_team other
kill_pane lead
deaf
runs_as lead "$DEAF"
WAS="$(record lead)"; META="$(shasum <"$STATE/meta.json")"
OUT="$(teamctl start glm53 --team "$T" --no-attach --skip-beads 2>&1 </dev/null)"; RC=$?
check "it is refused beside a lead that still runs, and names the process" '[ "$RC" -ne 0 ] && printf "%s" "$OUT" | grep -q "lead (.*), process $DEAF"'
check "the lead's record and the team's are as they were, and there is no second lead" \
  '[ "$(record lead)" = "$WAS" ] && [ "$(shasum <"$STATE/meta.json")" = "$META" ] && [ -z "$(pane_pid_of lead)" ] && lock_free'
undeaf
OUT="$(teamctl start glm53 --team "$T" --no-attach --skip-beads 2>&1 </dev/null)"; RC=$?
check "once it has ended, the lead comes back on the other model" \
  '[ "$RC" -eq 0 ] && [ "$(jq -r .model "$STATE/agents/lead.json")" = glm53 ] && [ "$(pid_of lead)" = "$(pane_pid_of lead)" ] && lock_free'
# a restart that fails, though its tmux did start a process in the pane: the record that is put back names that one
tmux -L "$WOLFMUX_TMUX_SOCKET" set-option -g remain-on-exit on
kill -9 "$(pid_of lead)"; sleep 1
OUT="$(FAULT=respawn PATH="$WORK/bad:$PATH" teamctl start fable --team "$T" --no-attach --skip-beads 2>&1 </dev/null)"; RC=$?
check "a failed restart: the old record is back, with the process that its pane has now" \
  '[ "$RC" -ne 0 ] && [ "$(jq -r .model "$STATE/agents/lead.json")" = glm53 ] && kill -0 "$(pane_pid_of lead)" && still_runs lead "$(pane_pid_of lead)" && lock_free'
tmux -L "$WOLFMUX_TMUX_SOCKET" set-option -g remain-on-exit off
stop_team

echo "== a finish while a process of the lead runs that tmux does not show"
lone_team() {
  T="$1"
  teamctl start fable --team "$T" --no-attach --skip-beads >/dev/null 2>&1
  STATE="$(ls -d "$WOLFMUX_DATA"/state/*/teams/"$T")"
}
lone_team fin
kill_pane lead
deaf
runs_as lead "$DEAF"
OUT="$(teamctl finish --team "$T" 2>&1 </dev/null)"; RC=$?
check "the team is kept, with its record, and the process is named" \
  'printf "%s" "$OUT" | grep -q "kept: .*process $DEAF" && ! printf "%s" "$OUT" | grep -q "is gone" && still_runs lead "$DEAF" && lock_free'
if [ ! -f "$STATE/agents/lead.json" ]; then lone_team fin2; kill_pane lead; runs_as lead "$DEAF"; fi
undeaf
OUT="$(teamctl finish --team "$T" 2>&1 </dev/null)"; RC=$?
check "once it has ended, the team goes" '[ "$RC" -eq 0 ] && [ ! -e "$STATE/agents/lead.json" ]'
lone_team fin3
OUT="$(teamctl finish --team "$T" 2>&1 </dev/null)"; RC=$?
check "a lead in its own pane holds nothing: the team goes, and its session" '[ "$RC" -eq 0 ] && [ ! -e "$STATE/agents/lead.json" ] && [ -z "$(pane_pid_of lead)" ]'
lone_team fin4
check "setup: the lead runs in its pane" '[ -n "$(pane_pid_of lead)" ] && [ -f "$STATE/agents/lead.json" ]'
TEAM_ROLE=lead WOLFMUX_TEAM="$T" teamctl finish >/dev/null 2>&1 </dev/null
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -e "$STATE/agents/lead.json" ] || [ -n "$(pane_pid_of lead)" ] || break; sleep 0.5; done
check "and the lead may finish its own team" '[ ! -e "$STATE/agents/lead.json" ] && [ -z "$(pane_pid_of lead)" ]'

echo "== a pane that tmux made and would not set up"
T=half
OUT="$(FAULT=tag PATH="$WORK/bad:$PATH" WOLFMUX_LAUNCHER_FABLE="$WORK/deafbin" teamctl start fable --team "$T" --no-attach --skip-beads 2>&1 </dev/null)"; RC=$?
STATE="$(ls -d "$WOLFMUX_DATA"/state/*/teams/"$T" 2>/dev/null)"
LEFT="$(deaf_pids | head -1)"
check "start: the process it started and could not end stays on record" '[ "$RC" -ne 0 ] && [ -n "$LEFT" ] && still_runs lead "$LEFT" && printf "%s" "$OUT" | grep -q "process $LEFT" && lock_free'
pkill -9 -f "$WORK/deafbin"; sleep 0.5
new_team half2
OUT="$(FAULT=tag PATH="$WORK/bad:$PATH" WOLFMUX_LAUNCHER_GLM53="$WORK/deafbin" teamctl spawn third glm53 --team "$T" --no-kickoff 2>&1 </dev/null)"; RC=$?
LEFT="$(deaf_pids | head -1)"
check "spawn: the record names the process" '[ -n "$LEFT" ] && still_runs third "$LEFT"'
jq --arg l "$WORK/deafbin" '.launcher = $l' "$STATE/agents/be.json" >"$TMPDIR/r" && cat "$TMPDIR/r" >"$STATE/agents/be.json"
OUT="$(FAULT=tag PATH="$WORK/bad:$PATH" teamctl restart be --team "$T" 2>&1 </dev/null)"; RC=$?
LEFT="$(deaf_pids | grep -vx "$LEFT" | head -1)"
check "restart: the record names the process" '[ -n "$LEFT" ] && still_runs be "$LEFT"'

echo
echo "$passed passed, $failed failed"
[ "$failed" -eq 0 ]

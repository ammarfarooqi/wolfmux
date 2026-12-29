#!/bin/bash
# codexfix.sh: Codex conversations (#95) and Codex login state (#96), stage 1 of t74.
# These checks FAIL on v1.29.2 on purpose: they describe what the build must do.
# Standalone: own temp dir, own tmux socket, tests/stub-agent as the "Codex" launcher (it
# prints its argv as STUB lines), a fake `codex` binary on PATH for the login probe. No model
# call, nothing of the real ~/.codex, ~/.wolfmux or the running teams is read.
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
TOP="$(mktemp -d "/tmp/wolfmux-cx.XXXXXX")"
export WOLFMUX_HOME="$REPO/config/wolfmux"
export WOLFMUX_BIN_DIR="$REPO/bin"
export WOLFMUX_LAUNCHER_ASTRA="$REPO/tests/stub-agent"
export WOLFMUX_LAUNCHER_FABLE="$REPO/tests/stub-agent"
unset WOLFMUX_ROOT TEAM_ROLE BEADS_ACTOR WOLFMUX_IDENTITY WOLFMUX_NOTIFY WOLFMUX_SPLASH WOLFMUX_METERED TMUX TMUX_PANE
unset WOLFMUX_TEAM WOLFMUX_TEAM_ARG WOLFMUX_SESSION WOLFMUX_WORKTREE WOLFMUX_BRANCH WOLFMUX_MODEL WOLFMUX_EXTRA_SETTINGS
unset WOLFMUX_RUN_DIR BEADS_DIR CODEX_HOME
export WOLFMUX_STORE=native
export WOLFMUX_DATA="$TOP/data"
export WOLFMUX_TMUX_SOCKET="wolfmux-cx-$$"
export WOLFMUX_AUTH_LOOK=0 # the sweep looks at every status here; its rate limit has its own check
export WOLFMUX_CODEX_SESSIONS="$TOP/codex-sessions"
export HOME="$TOP/home"
JQ="$(command -v jq)"
teamctl() { "$REPO/bin/teamctl" "$@"; }
as() { # <role> <team> <args...>: run teamctl inside that agent's pane
  local role="$1" team="$2"
  shift 2
  WOLFMUX_TEAM="$team" BEADS_ACTOR="$role" TEAM_ROLE="$role" "$REPO/tests/in-pane" "$@"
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
  /bin/rm -rf "$TOP"
}
trap cleanup EXIT

# A project with two teams, each with a Codex (astra) lead, in ONE directory: the shared root.
/bin/mkdir -p "$TOP/home" "$TOP/proj" "$TOP/bin" "$WOLFMUX_CODEX_SESSIONS"
git -C "$TOP/proj" init -q -b main && git -C "$TOP/proj" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
cd "$TOP/proj" || exit 1
ID_DEFAULT=11111111-1111-4111-8111-111111111111
ID_NIGHT=22222222-2222-4222-8222-222222222222
ID_OLD=33333333-3333-4333-8333-333333333333
# The newest rollout of the directory belongs to ANOTHER conversation: what `resume --last` would pick.
/bin/mkdir -p "$WOLFMUX_CODEX_SESSIONS/2026/12/06"
printf '{"type":"session_meta","payload":{"id":"%s","cwd":"%s"}}\n' "$ID_OLD" "$TOP/proj" \
  >"$WOLFMUX_CODEX_SESSIONS/2026/12/06/rollout-2026-12-06T00-00-00-$ID_OLD.jsonl"
WOLFMUX_NOTIFY=off teamctl start astra --no-attach --skip-beads >/dev/null 2>&1
teamctl start astra --team night --no-attach --skip-beads >/dev/null 2>&1
sleep 1

# rollout <id> [subagent]: the file Codex writes for a thread; the first line is its session_meta.
rollout() {
  local meta
  if [ "${2:-}" = subagent ]; then
    meta='{"type":"session_meta","payload":{"id":"'"$1"'","cwd":"'"$TOP/proj"'","thread_source":"subagent","parent_thread_id":"'"$ID_DEFAULT"'","source":{"subagent":{"thread_spawn":{"parent_thread_id":"'"$ID_DEFAULT"'","depth":1}}}}}'
  else
    meta='{"type":"session_meta","payload":{"id":"'"$1"'","cwd":"'"$TOP/proj"'","thread_source":"user","parent_thread_id":null,"source":"cli"}}'
  fi
  printf '%s\n' "$meta" >"$WOLFMUX_CODEX_SESSIONS/2026/12/06/rollout-2026-12-06T00-00-01-$1.jsonl"
}
# What Codex's `notify` program is given after each finished turn: the thread id is in it
# (measured with codex-cli 0.174.0; docs: codex-rs/hooks/src/legacy_notify.rs).
turn_done() { # <role> <team> <thread-id>
  as "$1" "$2" _notify --codex "{\"type\":\"agent-turn-complete\",\"thread-id\":\"$3\",\"turn-id\":\"t1\",\"cwd\":\"$TOP/proj\",\"input-messages\":[],\"last-assistant-message\":\"ok\"}"
}
# Turning team memory on, and the screen of the lead that has it, need the proof of the human (lib/operator.sh), which
# a suite is not: `human` runs the same binary with a copy of the libraries whose proof says yes.
/bin/cp -R "$REPO/config/wolfmux" "$TOP/hconf"
printf '\noperator_is_human() { return 0; }\n' >>"$TOP/hconf/lib/operator.sh"
human() { /usr/bin/env WOLFMUX_HOME="$TOP/hconf" "$REPO/bin/teamctl" "$@"; }
argv_of() { human capture "${2:-lead}" --team "$1" --all 2>/dev/null; }
sid_of() { teamctl status --json --team "$1" | "$JQ" -r --arg r "${2:-lead}" '[.agents[] | select(.role == $r)][0].session_id // ""'; }
rollout_ok() { [ -n "$(find "$WOLFMUX_CODEX_SESSIONS" -name "rollout-*-$1.jsonl" | head -1)" ]; }

echo "== #95 step 2: the id hook is always on, root threads only, pane-proven, locked"
rollout "$ID_DEFAULT"
rollout "$ID_NIGHT"
check "hook: a Codex agent starts with the id hook even with WOLFMUX_NOTIFY=off" 'argv_of default | grep -q "STUB codexnotify=true"'
turn_done lead default "$ID_DEFAULT"
turn_done lead night "$ID_NIGHT"
check "record: a finished turn puts its thread id on the role's record, and its rollout exists" 'rollout_ok "$(sid_of default)" && [ "$(sid_of default)" = "$ID_DEFAULT" ] && [ "$(sid_of night)" = "$ID_NIGHT" ]'
ID_SUB=44444444-4444-4444-8444-444444444444
rollout "$ID_SUB" subagent
turn_done lead default "$ID_SUB"
check "root only: a subagent's turn never overwrites the role's id" '[ "$(sid_of default)" = "$ID_DEFAULT" ]'
ID_NOFILE=55555555-5555-4555-8555-555555555555
turn_done lead default "$ID_NOFILE"
check "no rollout, no id: a thread id without a rollout is not recorded" '[ "$(sid_of default)" = "$ID_DEFAULT" ]'
turn_done lead night "$ID_DEFAULT"
check "one conversation, one role: an id another role holds is not taken" '[ "$(sid_of night)" = "$ID_NIGHT" ]'
ID_OUT=66666666-6666-4666-8666-666666666666
rollout "$ID_OUT"
"$REPO/bin/teamctl" _notify --codex "{\"type\":\"agent-turn-complete\",\"thread-id\":\"$ID_OUT\"}" >/dev/null 2>&1
TEAM_ROLE=lead WOLFMUX_TEAM=default "$REPO/bin/teamctl" _notify --codex "{\"type\":\"agent-turn-complete\",\"thread-id\":\"$ID_OUT\"}" >/dev/null 2>&1
check "pane proof: a process that only claims TEAM_ROLE (not in the pane) records nothing" '[ "$(sid_of default)" = "$ID_DEFAULT" ]'
turn_done lead default 'x;touch '"$TOP"'/pwned'
turn_done lead default '../../x'
check "input: a thread id that is not a uuid is ignored, nothing is run or created" '[ ! -e "$TOP/pwned" ] && [ "$(sid_of default)" = "$ID_DEFAULT" ]'
# Two Codex agents of one directory finish turns at the same moment, many times: every record keeps its own id.
ID_A=77777777-7777-4777-8777-777777777777
ID_B=88888888-8888-4888-8888-888888888888
rollout "$ID_A"
rollout "$ID_B"
for i in 1 2 3 4 5 6; do
  turn_done lead default "$ID_A" &
  turn_done lead night "$ID_B" &
  wait
  turn_done lead default "$ID_DEFAULT" &
  turn_done lead night "$ID_NIGHT" &
  wait
done
check "concurrent: two Codex leads of one directory finishing turns together each keep their own id" '[ "$(sid_of default)" = "$ID_DEFAULT" ] && [ "$(sid_of night)" = "$ID_NIGHT" ]'
# A hook writing the id while another command rewrites the SAME record (teamctl model): neither change is lost.
for i in 1 2 3 4 5 6; do
  turn_done lead default "$ID_A" &
  teamctl model lead astra --team default </dev/null >/dev/null 2>&1 &
  wait
  [ "$(sid_of default)" = "$ID_A" ] || break
  turn_done lead default "$ID_DEFAULT"
  [ "$(sid_of default)" = "$ID_DEFAULT" ] || break
done
check "a hook write racing teamctl model on one record: the id change is never lost (reg_set takes the record lock)" '[ "$i" = 6 ] && [ "$(sid_of default)" = "$ID_DEFAULT" ]'
teamctl spawn qa astra --team default --no-kickoff >/dev/null 2>&1
sleep 1
rollout "$ID_A"
turn_done qa default "$ID_A"
check "a worker of the same project records its own id too" '[ "$(sid_of default qa)" = "$ID_A" ]'

echo "== #95 step 3: resume <id>, --resume, --adopt, the refusals"
rollout_in() { # <id> <cwd>: a root thread started in that directory
  printf '{"type":"session_meta","payload":{"id":"%s","cwd":"%s","thread_source":"user","parent_thread_id":null,"source":"cli"}}\n' "$1" "$2" \
    >"$WOLFMUX_CODEX_SESSIONS/2026/12/06/rollout-2026-12-06T00-00-02-$1.jsonl"
}
wd_of() { teamctl status --json --team "$1" | "$JQ" -r --arg r "${2:-lead}" '[.agents[] | select(.role == $r)][0].workdir'; }
resumed() { argv_of "$1" "${2:-lead}" | grep -q "STUB resumecodex=$3"; }
check "restart --continue: the lead comes back on codex resume <its own id>" 'teamctl restart lead --continue --team default </dev/null && sleep 1 && resumed default lead "$ID_DEFAULT"'
check "restart --continue: never resume --last" '! argv_of default | tail -30 | grep -q "STUB lastarg=--last"'
check "two Codex leads of ONE directory started at the same moment: each comes back on its own id" '(teamctl restart lead --continue --team default </dev/null >/dev/null 2>&1 & teamctl restart lead --continue --team night </dev/null >/dev/null 2>&1 & wait); sleep 2; resumed default lead "$ID_DEFAULT" && resumed night lead "$ID_NIGHT" && [ "$(sid_of default)" = "$ID_DEFAULT" ] && [ "$(sid_of night)" = "$ID_NIGHT" ]'
check "restart --continue: the other team's lead is on ITS id, not the first team's" 'teamctl restart lead --continue --team night </dev/null && sleep 1 && resumed night lead "$ID_NIGHT"'
ID_C=99999999-9999-4999-8999-999999999999
rollout "$ID_C"
check "--resume <id>: accepted for a Codex agent, recorded, and launched as resume <id>" 'teamctl restart lead --resume "$ID_C" --team default </dev/null && sleep 1 && resumed default lead "$ID_C" && [ "$(sid_of default)" = "$ID_C" ]'
check "--resume of an id another role holds is refused, naming the holder" 'out="$(teamctl restart lead --resume "$ID_NIGHT" --team default </dev/null 2>&1)"; [ $? -ne 0 ] && printf "%s" "$out" | grep -q "on record"'
check "--resume 'x;touch f' is refused and runs nothing" 'teamctl restart lead --resume "x;touch $TOP/pwned2" --team default </dev/null; [ $? -ne 0 ] && [ ! -e "$TOP/pwned2" ]'
check "--resume ../x is refused" 'teamctl restart lead --resume ../x --team default </dev/null; [ $? -ne 0 ]'
check "--resume of a uuid with no rollout is refused" 'out="$(teamctl restart lead --resume "$ID_NOFILE" --team default </dev/null 2>&1)"; [ $? -ne 0 ] && printf "%s" "$out" | grep -q "no Codex conversation"'
check "--resume of a subagent's thread is refused" 'teamctl restart lead --resume "$ID_SUB" --team default </dev/null; [ $? -ne 0 ]'
check "a refused --resume leaves the record and the pane as they were" '[ "$(sid_of default)" = "$ID_C" ]'
teamctl restart lead --team night </dev/null >/dev/null 2>&1
sleep 1
check "fresh restart: the old id is dropped (a new conversation); it is learned at the next finished turn" '[ -z "$(sid_of night)" ]'
check "--continue with no id on record, lead in a shared directory: refused, with the reason and the way out" 'out="$(teamctl restart lead --continue --team night </dev/null 2>&1)"; [ $? -ne 0 ] && printf "%s" "$out" | grep -q "is shared" && printf "%s" "$out" | grep -q -- "--resume <id>"'
check "... and no pane was started on --last by it" '! argv_of night | tail -30 | grep -q "STUB lastarg=--last"'
rollout_in "$ID_NIGHT" "$(wd_of night lead)"
check "--adopt <id>: records the id and restarts nothing" 'before="$(teamctl status --json --team night | "$JQ" -r "[.agents[]|select(.role==\"lead\")][0].pane")"; teamctl restart lead --adopt "$ID_NIGHT" --team night </dev/null && [ "$(sid_of night)" = "$ID_NIGHT" ] && [ "$before" = "$(teamctl status --json --team night | "$JQ" -r "[.agents[]|select(.role==\"lead\")][0].pane")" ]'
check "--adopt of an id started in another directory is refused" 'rollout_in "$ID_OUT" /somewhere/else; teamctl restart lead --adopt "$ID_OUT" --team night </dev/null; [ $? -ne 0 ] && [ "$(sid_of night)" = "$ID_NIGHT" ]'
check "--adopt 'x;touch f' is refused" 'teamctl restart lead --adopt "x;touch $TOP/pwned3" --team night </dev/null; [ $? -ne 0 ] && [ ! -e "$TOP/pwned3" ]'
check "--adopt together with --continue is refused" 'teamctl restart lead --adopt "$ID_NIGHT" --continue --team night </dev/null; [ $? -ne 0 ]'
# A worker has a worktree of its own: with exactly one root thread started in it nothing else can be meant.
teamctl restart qa --team default </dev/null >/dev/null 2>&1
sleep 1
ID_Q=aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa
rollout_in "$ID_Q" "$(wd_of default qa)"
check "worker, no id, its own worktree holds exactly one thread: --continue reopens that one" 'teamctl restart qa --continue --team default </dev/null && sleep 1 && resumed default qa "$ID_Q" && [ "$(sid_of default qa)" = "$ID_Q" ]'
teamctl restart qa --team default </dev/null >/dev/null 2>&1
sleep 1
ID_Q2=bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb
rollout_in "$ID_Q2" "$(wd_of default qa)"
check "worker, no id, two threads in its worktree: refused, not guessed" 'teamctl restart qa --continue --team default </dev/null; [ $? -ne 0 ] && [ -z "$(sid_of default qa)" ]'
# D: a worker with no id whose worktree holds exactly one thread that ANOTHER role already has on record is not guessed into it.
teamctl spawn qc astra --team default --no-kickoff >/dev/null 2>&1
sleep 1
ID_H=dddddddd-dddd-4ddd-8ddd-dddddddddddd
rollout_in "$ID_H" "$(wd_of default qc)"
turn_done lead night "$ID_H"
check "worker, no id, one thread in its worktree that another role holds: --continue is refused (holder check)" 'teamctl restart qc --continue --team default </dev/null 2>&1 | grep -q "has on record"; [ "${PIPESTATUS[0]}" -ne 0 ] && [ -z "$(sid_of default qc)" ]'
# C: a Codex lead with no id of its own: start --continue is refused up front, nothing is started
out="$(teamctl start astra --team fresh1 --continue --no-attach --skip-beads </dev/null 2>&1)"; rc=$?
check "start --continue of a Codex lead with no id on record is refused with the reason and the way out, before a pane exists" '[ "$rc" -ne 0 ] && printf "%s" "$out" | grep -q "no conversation of its own" && printf "%s" "$out" | grep -q -- "--resume <id>" && ! teamctl status --team fresh1 2>&1 | grep -q "TEAM fresh1 · .* · running"'
human memory enable night >/dev/null 2>&1
check "a resumed Codex lead of a memory team is given its first prompt (the real launch: id first, the boot text last, no --last)" 'teamctl restart lead --resume "$ID_NIGHT" --team night </dev/null && sleep 1 && resumed night lead "$ID_NIGHT" && argv_of night lead | grep "STUB lastarg=" | tail -1 | grep -qi "memory\|boot" && ! argv_of night lead | tail -30 | grep -q "STUB lastarg=--last"'

echo "== #96 step 4: auth-failed state, one sweep, one message"
# A rollout line as Codex writes it: {"timestamp","type":"event_msg","payload":{...}}. The error is told by its
# structured field codex_error_info, never by its text.
stamp_in() { date -u -r "$(( $(date +%s) + $1 ))" +%Y-%m-%dT%H:%M:%S.000Z; }
add_event() { # <id> <seconds-from-now> <payload json>
  local f
  f="$(find "$WOLFMUX_CODEX_SESSIONS" -name "rollout-*-$1.jsonl" | head -1)"
  printf '{"timestamp":"%s","type":"event_msg","payload":%s}\n' "$(stamp_in "$2")" "$3" >>"$f"
}
# the real shape (captured): a task_complete that carries the error; and the older error event, kept
ERR='{"type":"task_complete","turn_id":"t1","last_agent_message":null,"error":{"message":"unexpected status 401 Unauthorized","codex_error_info":{"http_connection_failed":{"http_status_code":401}}}}'
OLDERR='{"type":"error","message":"Your access token could not be refreshed because your refresh token was revoked.","codex_error_info":"unauthorized"}'
state_of() { teamctl status --json --team "$1" | "$JQ" -r --arg r "${2:-lead}" '[.agents[] | select(.role == $r)][0].state'; }
# qa (a worker of team default) is on ID_Q (own worktree) from step 3; give it a rollout of its own and an id
teamctl restart qa --team default --resume "$ID_Q" </dev/null >/dev/null 2>&1
sleep 1
check "before any error: the agents are running" '[ "$(state_of default qa)" = running ] && [ "$(state_of default)" = running ]'
add_event "$ID_Q" 0 "$ERR"
check "an unauthorized error after the pane started: status --json says auth-failed" '[ "$(state_of default qa)" = auth-failed ]'
check "the plain status table says auth-failed, not running" 'teamctl status --team default | grep -E " qa  " | grep -q "auth-failed"'
check "other agents (no error in their rollout) are still running" '[ "$(state_of default)" = running ] && [ "$(state_of night)" != auth-failed ]'
check "the dashboard says auth-failed too (it reads the same file, runs no look)" 'teamctl dashboard --once --json 2>/dev/null | "$JQ" -e "[.. | objects | select(.role? == \"qa\") | .state] | any(. == \"auth-failed\")"'
teamctl status --team default >/dev/null 2>&1
teamctl status --team default >/dev/null 2>&1

told() { local who="${1:-lead}" i n=0; for i in 1 2 3 4 5 6; do as lead default show "m$i" --json 2>/dev/null | "$JQ" -e --arg w "$who" '(if type == "array" then .[0] else . end) | select(.assignee == $w and (.title | contains("qa: Codex login failed")))' >/dev/null 2>&1 && n=$((n + 1)); done; echo "$n"; }
check "two sweeps, ONE message, and it went to the team's lead" '[ "$(told)" = 1 ]'
add_event "$ID_Q" 0 "$ERR"
teamctl status --team default >/dev/null 2>&1
add_event "$ID_Q" 0 "$ERR"
teamctl status --team default >/dev/null 2>&1
check "a failed agent writes a new error for every prompt: still ONE message (one per failure, not per error line)" '[ "$(told)" = 1 ]'
check "the human's own inbox got it too (the store route lib/ask.sh uses), once" '[ "$(told human)" = 1 ]'
check "the message names the way out (codex login, teamctl restart qa --continue)" 'as lead default show m1 2>/dev/null | grep -q "teamctl restart qa --continue"'
sleep 2 # the relaunch below is later than the error's second
teamctl restart qa --continue --team default </dev/null >/dev/null 2>&1
sleep 1
teamctl status --team default >/dev/null 2>&1
check "relaunch on the same rollout: the old error at its tail is the last pane's, state is not auth-failed" '[ "$(state_of default qa)" = running ]'
# a user message that quotes the error text and the word is not an error
ID_D=cccccccc-cccc-4ccc-8ccc-cccccccccccc
teamctl spawn dev astra --team default --no-kickoff >/dev/null 2>&1
sleep 1
rollout_in "$ID_D" "$(wd_of default dev)"
turn_done dev default "$ID_D"
add_event "$ID_D" 0 '{"type":"user_message","message":"the log says: Your access token could not be refreshed because your refresh token was revoked; codex_error_info unauthorized"}'
teamctl status --team default >/dev/null 2>&1
check "a user message that quotes the error text leaves the state running" '[ "$(state_of default dev)" = running ]'
add_event "$ID_D" 0 "$ERR"
teamctl status --team default >/dev/null 2>&1
check "the same agent, a real error line: auth-failed" '[ "$(state_of default dev)" = auth-failed ]'
add_event "$ID_D" 0 '{"type":"task_complete","turn_id":"t3"}'
add_event "$ID_D" 0 "$OLDERR"
teamctl status --team default >/dev/null 2>&1
check "the older error-event shape is still read" '[ "$(state_of default dev)" = auth-failed ]'
add_event "$ID_D" 0 '{"type":"task_complete","turn_id":"t2"}'
teamctl status --team default >/dev/null 2>&1
check "a later finished turn clears it (the login works again)" '[ "$(state_of default dev)" = running ]'
add_event "$ID_D" 0 "$ERR"
sleep 2
teamctl status --team default >/dev/null 2>&1
check "dev failed again: auth-failed" '[ "$(state_of default dev)" = auth-failed ]'
check "restart --auth-failed alone only: with a role it is refused" 'teamctl restart dev --auth-failed --team default </dev/null; [ $? -ne 0 ]'
check "restart --auth-failed brings the failed agent back in its own conversation, others untouched" 'before="$(teamctl status --json --team default | "$JQ" -r "[.agents[]|select(.role==\"qa\")][0].pane")"; teamctl restart --auth-failed --team default </dev/null && sleep 1 && resumed default dev "$ID_D" && [ "$(state_of default dev)" = running ] && [ "$before" = "$(teamctl status --json --team default | "$JQ" -r "[.agents[]|select(.role==\"qa\")][0].pane")" ]'
check "restart --auth-failed with nothing failed says so and exits 0" 'teamctl restart --auth-failed --team default </dev/null 2>&1 | grep -q "is auth-failed"'
add_event "$ID_D" 0 "$ERR"
WOLFMUX_AUTH_LOOK=1000 teamctl status --team default >/dev/null 2>&1
check "the sweep is rate limited (WOLFMUX_AUTH_LOOK): a look inside the interval reads no rollout" '[ "$(WOLFMUX_AUTH_LOOK=1000 state_of default dev)" = running ]'
teamctl status --team default >/dev/null 2>&1
check "... and the next look after the interval sees the error" '[ "$(state_of default dev)" = auth-failed ]'
check "agent_auth_failed <role> reads the state file: 0 for a failed agent, 1 otherwise, no rollout read" '(
  set -u; export JQ_BIN="$JQ"; STATE_DIR="$TOP/unitstate"; mkdir -p "$STATE_DIR/auth"
  for m in provider-env common registry tmuxctl worktree beads policy agents; do . "$WOLFMUX_HOME/lib/$m.sh"; done
  : >"$STATE_DIR/auth/x"; agent_auth_failed x && ! agent_auth_failed y )'

echo
printf '%s passed, %s failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]

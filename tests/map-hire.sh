#!/usr/bin/env bash
# The signed act agent-hire (lib/map-act-hire.sh): what is signed, what is refused, and what
# runs. teamctl's inner functions are stand-ins; no agent is started and no store is touched.
set -u
here="$(cd "$(dirname "$0")/.." && pwd)"
JQ_BIN="${JQ_BIN:-$(command -v jq)}"
export PYTHONPATH="$here/config/wolfmux/map"
fails=0
check() { # check <name> <command...>
  local name="$1"
  shift
  if "$@" >/dev/null 2>&1; then printf 'ok   %s\n' "$name"; else
    printf 'FAIL %s\n' "$name"
    fails=$((fails + 1))
  fi
}

for test in test_hire.py test_hire_templates.py; do
  check "$test" python3 -B "$here/tests/map/$test"
done
# One signed hire with the real teamctl, a stand-in agent and a software key.
check test_hire_e2e.py env PYTHONPATH="$here/config/wolfmux/map:$here/tests/map" python3 -B "$here/tests/map/test_hire_e2e.py"

tmp="$(mktemp -d "${TMPDIR:-/tmp}/map-hire.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
calls="$tmp/calls"

# --- stand-ins -------------------------------------------------------------
TEAM=garden WOLFMUX_LEAD_ROLE=lead LEAD_UP=1 SPAWN=ok TASK=ok SEND=ok STATE=running
valid_role() { [[ "$1" =~ ^[a-z0-9]([a-z0-9-]{0,30}[a-z0-9])?$ ]]; }
require_new_role_arg() { [ "$1" != human ] || exit 64; }
reg_exists() { [ "$1" = kit ]; }
team_lead_running() { [ "$LEAD_UP" = 1 ]; }
effective_permissions() { echo skip; }
policy_get() { echo off; }
model_info() { MODEL_ID="id-$1" MODEL_LABEL="Label $1" MODEL_FAMILY=claude; }
_map_hire_models() { printf '{"key":"sol"}\n{"key":"opus"}\n'; }
_map_hire_route() { printf '{"class":"%s","model":"sol"}\n' "$1"; }
MAP_HIRE_CLASSES="code review"
WOLFMUX_HOME="$here/config/wolfmux"
lock_release() { :; }
agent_state() { echo "$STATE"; }
record() { printf '%s\n' "$*" >>"$calls"; }
cmd_spawn() {
  record "spawn $* check=${MAP_HIRE_CHECK:-}"
  [ "$SPAWN" != ok ] || return 0
  if [ "$SPAWN" = fail ]; then
    printf '%s\n' 'teamctl: the previous step failed' 'teamctl: disk is full' >&2
  fi
  printf '%s\n' 'launcher diagnostic: teamctl: unrelated output' >&2
  exit 1
}
cmd_task() { record "task $1 $2 $3 $4"; cat >"$tmp/body"; [ "$TASK" = ok ] || exit 1; }
cmd_send() {
  record "send $1 $2"
  [ "${3:-}" != --body-file ] || cat >"$tmp/body"
  [ "$SEND" = ok ] || exit 1
}
. "$here/config/wolfmux/lib/map-act-hire.sh"
# A project with a folder and a branch of its own, as load_project would leave it.
GIT_BIN="$(command -v git)" ROOT="$tmp/orchard" STATE_DIR="$tmp/state"
"$GIT_BIN" init -q -b trunk "$ROOT"
"$GIT_BIN" -C "$ROOT" -c user.name=t -c user.email=t@t commit -q --allow-empty -m one

wish() { # wish [jq filter that changes the good wish]
  "$JQ_BIN" -nc '{role:"mason", model:"sol", about:"Lays stones", briefing:"Build it.\nWell."}'" | ${1:-.}"
}
ask() { map_act_agent_hire_ask "$1" 2>"$tmp/why"; }
field() { printf '%s' "$1" | "$JQ_BIN" -r "$2"; }

good="$(ask "$(wish)")"
check "ask: signs every value that is used" test "$(field "$good" '.state | [.team,.role,.model,.model_id,.permission,.about,.briefing,(.task|tostring)] | join("|")')" = "garden|mason|sol|id-sol|skip|Lays stones|Build it.
Well.|null"
check "ask: says it works without asking" grep -q 'WITHOUT ASKING' <<<"$(field "$good" .text)"
check "ask: shows the whole briefing" grep -q '^Well\.$' <<<"$(field "$good" .text)"
check "ask: gives the word rule all typed text" test "$(field "$good" '.typed | length')" = 3
check "ask: same team, same state" test "$(field "$good" .state)" = "$(field "$(ask "$(wish)")" .state)"

for bad in '.role="kit"' '.role="lead"' '.role="human"' '.role="Bad Name"' '.role="--force"' \
  '.model="astra"' '.about=""' '.about="-x"' '.about="a\nb"' '.about=("a"+([8238]|implode))' \
  '.briefing=""' '.briefing=("x"*4001)' '.briefing=("a"+([8232]|implode))' \
  '.briefing=("a"+([8233]|implode))' '.task={title:"t",text:("a"+([8232]|implode))}' '.extra=1' 'del(.model)' '.task={title:"-p",text:""}' \
  '.task={title:"",text:"x"}' '.task={title:"t",text:"x",check:"rm"}'; do
  ask "$(wish "$bad")" >/dev/null
  check "ask: refuses $bad" test "$?" = 64
done
LEAD_UP=0
ask "$(wish)" >/dev/null
check "ask: refuses with no running lead" test "$?" = 64
LEAD_UP=1

run() { # run <state> — leaves the output in $out, the exit code in $code
  : >"$calls"
  : >"$tmp/body"
  out="$(map_act_agent_hire_do '{}' "$1" req-1)"
  code=$?
}
state="$(field "$good" .state)"
tasked="$(field "$(ask "$(wish '.task={title:"Wall $(touch '"$tmp"'/pwned)",text:"Go."}')")" .state)"

# cmd_spawn relies on set -e: a step that fails inside it must end it, as it does on the command line.
(
  cmd_spawn() {
    record "spawn"
    false
    record "went on after a failure"
  }
  : >"$calls"
  set +e
  (
    set -e
    map_act_agent_hire_do '{}' "$state" req-2
  ) >/dev/null
  echo "$?" >"$tmp/code"
)
check "do: a failure inside spawn ends it" test "$(cat "$tmp/code")/$(cat "$calls")" = 1/spawn

run "$state"
check "do: done" test "$code" = 0
check "do: spawn with the signed check on" grep -qx 'spawn mason sol --about Lays stones check=1' "$calls"
check "do: briefing sent as mail" grep -qx 'send mason Your briefing' "$calls"
check "do: lead told" grep -q '^send lead Agent added' "$calls"

run "$tasked"
check "do: first task carries the briefing" grep -q '^Well\.$' "$tmp/body"
check "do: first task text follows it" grep -q '^Go\.$' "$tmp/body"
check "do: a title is never run" test ! -e "$tmp/pwned"

SPAWN=fail
run "$tasked"
check "do: spawn refused = failed, nothing after it" test "$code/$(wc -l <"$calls" | tr -d ' ')" = 1/1
check "do: the last teamctl refusal is shown in its words" grep -q 'teamctl: disk is full' <<<"$out"
check "do: other lines are omitted from the refusal" test "$(grep -Ec 'previous step|launcher diagnostic' <<<"$out")" = 0
SPAWN=raw
run "$tasked"
check "do: a silent refusal gives the generic reason only" test "$out" = 'No agent was started.'
SPAWN=fail
reg_exists() { true; }
run "$tasked"
check "do: a spawn that fails but leaves a record is partly" test "$code/$(wc -l <"$calls" | tr -d ' ')" = 3/1
check "do: and does not claim nothing started" test "$(grep -c 'No agent was started' <<<"$out")" = 0
reg_exists() { [ "$1" = kit ]; }
effective_permissions() { return 1; }
check "ask: refuses when the permission mode is not known" test "$(ask '{"role":"mason","model":"sol","about":"a","briefing":"b"}' >/dev/null; echo $?)" = 64
effective_permissions() { echo skip; }
_map_hire_route() { printf '{"class":"%s","model":""}\n' "$1"; }
unrouted="$(ask '{"role":"mason","model":"sol","about":"a","briefing":"b"}')"
check "ask: no route known is not called a choice against the default" test "$(field "$unrouted" .state.reason)" = "The routing default is not known."
_map_hire_route() { printf '{"class":"%s","model":"sol"}\n' "$1"; }
SPAWN=ok STATE=stopped
run "$state"
check "do: not running is not done" test "$code" = 3
STATE=running TASK=fail
run "$tasked"
check "do: task failed = partly, says no task" test "$code" = 3
check "do: says no task" grep -q 'No task' <<<"$out"
TASK=ok SEND=fail
run "$state"
check "do: briefing failed = partly" test "$code" = 3

# The sheet names the project, the branch it starts from and whether the agent may spawn.
reg_exists() { [ "$1" = kit ]; }
TASK=ok SEND=ok
text="$(field "$(ask "$(wish)")" .text)"
check "ask: names the project and its folder" grep -qF "Project orchard, in $ROOT" <<<"$text"
check "ask: names the base branch and worker spawning" grep -qF 'from the branch trunk. Worker spawning is off' <<<"$text"
check "ask: signs the folder and the base" test "$(field "$(ask "$(wish)")" '.state.project + " " + .state.base')" = "$ROOT trunk"

# Permission mode "lead", with the real rule of lib/policy.sh and set -u as teamctl has it.
eval "$(sed -n '/^effective_permissions()/,/^}/p' "$here/config/wolfmux/lib/policy.sh")"
policy_get() { if [ "$1" = worker-permissions ]; then echo lead; else echo off; fi; }
mode_of() { (set -u; MODEL_FAMILY=; model_info() { MODEL_ID=i MODEL_LABEL=l MODEL_FAMILY="$family"; }; ask "$(wish)") | "$JQ_BIN" -r .state.permission; }
family=claude
check "ask: worker-permissions=lead works for a Claude model" test "$(mode_of)" = lead
family=codex
check "ask: and is ask for a Codex model" test "$(mode_of)" = ask
effective_permissions() { echo skip; }
policy_get() { echo off; }

# What came of it. The stand-in spawn marks what it is about to make, as lib/agents.sh does,
# then ends with a real exit at the point SPAWN names.
rec="$tmp/record"
reg_exists() { [ "$1" = kit ] || { [ "$1" = mason ] && [ -e "$rec" ]; }; }
reg_field() { cat "$rec"; }
cmd_spawn() {
  [ "$SPAWN" != refused ] || { echo "teamctl: worker limit reached" >&2; exit 1; }
  printf '%s\n' "$tmp/lane" lane-branch >"$MAP_HIRE_MARK/making"
  mkdir "$tmp/lane" && "$GIT_BIN" -C "$ROOT" branch lane-branch
  [ "$SPAWN" != made ] || exit 9
  printf '%s' "$tmp/lane" >"$rec"
  [ "$SPAWN" != recorded ] || exit 9
}
hire() { # hire <spawn point> <request id> — then $out and $came
  SPAWN="$1"
  rm -rf "$tmp/lane" "$rec"
  "$GIT_BIN" -C "$ROOT" branch -q -D lane-branch >/dev/null 2>&1
  : >"$calls"
  out="$(map_act_agent_hire_do '{}' "$state" "$2")"
  came="$(map_act_agent_hire_came '{}' "$state" "$2")"
}
hire refused r1
check "came: a refusal in spawn is nothing" test "$came" = nothing
hire made r2
check "came: exit before the record, worktree left = partly" test "$came" = partly
check "do: names the worktree and branch left behind" grep -qF "$tmp/lane" <<<"$out"
check "do: and does not claim nothing started" test "$(grep -c 'No agent was started' <<<"$out")" = 0
hire recorded r3
check "came: exit after the record = partly" test "$came" = partly
hire ok r4
check "came: all made, briefed and told = done" test "$came" = done
TASK=fail SEND=fail
hire ok r5
check "came: running with no briefing = partly" test "$came" = partly
TASK=ok SEND=ok STATE=stopped
hire ok r6
check "came: not running = partly" test "$came" = partly
STATE=running
check "came: a request that never began is nothing" test "$(map_act_agent_hire_came '{}' "$state" r-none)" = nothing
map_act_agent_hire_came '{}' "$state" '../x' >/dev/null 2>&1
check "came: an odd request id cannot be told" test "$?" = 1
check "spawn marks what it is about to make" grep -q 'MAP_HIRE_MARK/making' "$here/config/wolfmux/lib/agents.sh"

[ "$fails" -eq 0 ] && echo "map-hire: all passed" || {
  echo "map-hire: $fails failed"
  exit 1
}

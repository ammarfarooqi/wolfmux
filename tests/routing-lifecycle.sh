#!/bin/bash
# Exercise the task and lifecycle commands with real tmux panes and local auth stubs.
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/wolfmux-routing-lifecycle.XXXXXX")"
WORK="$(cd "$WORK" && pwd -P)"
SOCK="wolfmux-routing-lifecycle-$$"
cleanup() {
  tmux -L "$SOCK" kill-server >/dev/null 2>&1 || true
  /bin/rm -rf "$WORK"
}
trap cleanup EXIT

for required in tmux jq git sqlite3; do
  command -v "$required" >/dev/null || { printf 'routing-lifecycle: %s missing, skipped\n' "$required"; exit 0; }
done

unset WOLFMUX_ROOT TEAM_ROLE BEADS_ACTOR BEADS_DIR WOLFMUX_NOTIFY TMUX TMUX_PANE
unset WOLFMUX_TEAM WOLFMUX_TEAM_ARG WOLFMUX_SESSION WOLFMUX_WORKTREE WOLFMUX_BRANCH WOLFMUX_MODEL WOLFMUX_EXTRA_SETTINGS
export WOLFMUX_HOME="$WORK/config" WOLFMUX_BIN_DIR="$REPO/bin" WOLFMUX_DATA="$WORK/data"
export WOLFMUX_TMUX_SOCKET="$SOCK" WOLFMUX_STORE=native WOLFMUX_MODEL_POLICY=pinned WOLFMUX_READER_MODEL=off
export WOLFMUX_DISK_GUARD=off ROUTING_TEST_DIR="$WORK"
export WOLFMUX_CLAUDE_PROJECTS="$WORK/claude-projects" WOLFMUX_CODEX_SESSIONS="$WORK/codex-sessions"
export CODEX_HOME="$WORK/codex-home" ROUTING_TEST_STUB="$REPO/tests/stub-agent"
unset WOLFMUX_OPUS_MODEL WOLFMUX_HAIKU_MODEL WOLFMUX_SONNET_MODEL WOLFMUX_FABLE_MODEL

mkdir -p "$WORK/project" "$CODEX_HOME"
cp -R "$REPO/config/wolfmux" "$WOLFMUX_HOME" || exit 1
cat >>"$WOLFMUX_HOME/lib/operator.sh" <<'SCRIPT'

# Test-only owner proof. The lead and workers still use the real pane proof.
operator_is_human() { [ "${ROUTING_FIXTURE_OWNER:-}" = yes ]; }
operator_confirm() { [ "${ROUTING_FIXTURE_OWNER:-}" = yes ]; }
SCRIPT
cat >"$WORK/launcher" <<'SCRIPT'
#!/bin/bash
case "$*" in
  'auth status --json')
    if [ -e "$ROUTING_TEST_DIR/claude-unavailable" ]; then
      printf '%s\n' '{"loggedIn":false,"authMethod":"none"}'; exit 1
    fi
    printf '%s\n' '{"loggedIn":true,"authMethod":"claude.ai"}'; exit ;;
  *'login status')
    if [ -e "$ROUTING_TEST_DIR/codex-unavailable" ]; then
      printf '%s\n' 'Not logged in'; exit 1
    fi
    printf '%s\n' 'Logged in using ChatGPT'; exit ;;
esac
for arg in "$@"; do
  case "$arg" in model=*) printf '%s\n' "$arg" >>"$ROUTING_TEST_DIR/launch-${TEAM_ROLE:-}" ;; esac
done
exec "$ROUTING_TEST_STUB" "$@"
SCRIPT
chmod +x "$WORK/launcher"
export WOLFMUX_CODEX_BIN="$WORK/launcher" WOLFMUX_LAUNCHER_CODEX="$WORK/launcher"
export WOLFMUX_LAUNCHER_OPUS="$WORK/launcher" WOLFMUX_LAUNCHER_HAIKU="$WORK/launcher"
export WOLFMUX_CLAUDE_BIN="$WORK/launcher" WOLFMUX_LAUNCHER_CLAUDE="$WORK/launcher"
# Stub worktrees need no build space. Leave the production disk guard to tests/disk.sh.
export WOLFMUX_DISK_MIN_GB=0
export WOLFMUX_LAUNCHER_SONNET="$WORK/launcher" WOLFMUX_LAUNCHER_SOL="$WORK/launcher"
export WOLFMUX_LAUNCHER_FABLE="$WORK/launcher"

cd "$WORK/project" || exit 1
git init -q -b main && printf 'test\n' >README.md && git add README.md &&
  git -c user.name=test -c user.email=test@example.invalid commit -qm initial || exit 1
tc() { "$REPO/bin/teamctl" "$@" 2>&1; }
as() { local role="$1"; shift; TEAM_ROLE="$role" "$REPO/tests/in-pane" "$@" 2>&1; }
owner() { ROUTING_FIXTURE_OWNER=yes tc "$@"; }
accept_as_distinct_reviewer() (
  # Use the real accept command and native store from the test process. The fresh
  # human identity is a fixture, so this never needs to impersonate a local operator.
  for module in provider-env common registry tmuxctl worktree beads policy approvals agents store mail review; do
    . "$WOLFMUX_HOME/lib/$module.sh"
  done
  _review_require_reviewer() { REVIEW_ME=fixture-reviewer; }
  cmd_accept "$@" 2>&1
)
task_id() { sed -n -E 's/^task ([^ ]+) ->.*/\1/p'; }
item() { tc show "$1" --json; }
spawn_task_id() { printf '%s\n' "$1" | task_id; }
agent() { jq -er "$2" "$agents/$1.json"; }
failed=0
passed=0
check() {
  if eval "$2" >/dev/null 2>&1; then
    passed=$((passed + 1)); printf '  pass  %s\n' "$1"
  else
    failed=$((failed + 1)); printf '  FAIL  %s\n' "$1"
    printf '    %s\n' "${out:-}"
  fi
}

wait_for_lead_request_server() {
  local attempt result
  # A successful read proves that the private FIFO is serving requests from the lead pane.
  for attempt in {1..4}; do
    if result="$(IN_PANE_LIMIT=3 as lead mail --peek)"; then return 0; fi
    case "$result" in *'no TMUX_PANE'* | *'no answer from pane'*) ;; *) break ;; esac
    sleep 0.25
  done
  printf 'routing-lifecycle: lead request server did not become ready\n%s\n' "$result" >&2
  return 1
}

wait_for_rotation_lock_release() {
  local lock="$1/rotate.lock" deadline=$((SECONDS + 20)) kind='' started='' pid=''
  while [ -d "$lock" ] && [ "$SECONDS" -lt "$deadline" ]; do sleep 0.1; done
  [ -d "$lock" ] || return 0
  if [ -r "$lock/by" ]; then read -r kind started _ <"$lock/by" || true; fi
  if [ -r "$lock/pid" ]; then read -r pid <"$lock/pid" || true; fi
  printf 'routing-lifecycle: %s still held after 20s (kind: %s, PID: %s, acquired: %s)\n' \
    "$lock" "${kind:-unknown}" "${pid:-unknown}" "${started:-unknown}" >&2
  return 1
}

tc start opus --no-attach --skip-beads || exit 1
agents="$(find "$WOLFMUX_DATA/state" -name agents -type d | head -1)"
wait_for_lead_request_server || exit 1
out="$(as lead policy model-guard refuse)" || { printf '%s\n' "$out"; exit 1; }

out="$(as lead task legacy 'Old-style task')"
legacy="$(spawn_task_id "$out")"
check 'unclassified tasks are still readable' 'item "$legacy" | jq -e ".class == \"\""'
out="$(as lead spawn legacy)"; rc=$?
check 'an unclassified worker needs an explicit model' '[ "$rc" -eq 64 ] && [ ! -e "$agents/legacy.json" ]'
out="$(as lead spawn legacy unsupported-model)"; rc=$?
check 'legacy unknown-model errors keep the supported model list' '[ "$rc" -eq 64 ] && [[ "$out" = *"qwen:<model-id>"* ]]'
out="$(as lead spawn legacy haiku)"; rc=$?
check 'legacy explicit spawning still works' '[ "$rc" -eq 0 ] && [ "$(agent legacy .model)" = haiku ]'

before_design="$(tc models --json | jq -cS '.routing')"
out="$(as lead task default-design 'No owner grant' --class design --spawn)"; rc=$?
check 'design has no default model and names the owner opt-in command' '[ "$rc" -eq 64 ] && [[ "$out" = *"teamctl policy model-routing design=astra"* ]] && [ ! -e "$agents/default-design.json" ]'
out="$(as lead policy model-routing design=astra)"; rc=$?
check 'a verified lead cannot edit the project model routing policy' '[ "$rc" -eq 77 ] && [[ "$out" = *"owner"* ]]'
out="$(owner policy model-routing design=astra)"; rc=$?
with_design="$(tc models --json | jq -cS '.routing')"
check 'one owner command sets the Astra design ladder and preserves the eight baseline ladders' '
  [ "$rc" -eq 0 ] && [[ "$out" = *"policy: model-routing = design=astra"* ]] &&
  jq -en --argjson before "$before_design" --argjson after "$with_design" "\$before.design == [] and (\$before | length) == 9 and \$after == (\$before + {design:[\"astra\"]})"'
printf '    baseline ladders  %s\n    opted-in ladders  %s\n' "$before_design" "$with_design"
: >"$WORK/codex-unavailable"
out="$(as lead task signed-out-design 'Codex is signed out' --class design --spawn)"; rc=$?
check 'an active grant with signed-out Codex points to local sign-in' '[ "$rc" -eq 64 ] && [[ "$out" = *"Codex sign-in"* ]] && [[ "$out" != *"teamctl policy model-routing"* ]] && [ ! -e "$agents/signed-out-design.json" ]'
/bin/rm "$WORK/codex-unavailable"

for ladder in astra,sonnet sonnet,astra; do
  role="ladder-${ladder%%,*}"
  owner policy model-routing "design=$ladder" >/dev/null || exit 1
  # Exercise Astra in either position with the other candidate signed out.
  : >"$WORK/claude-unavailable"
  as lead task "$role" 'Design with a two-model ladder' --class design >/dev/null || exit 1
  out="$(as lead spawn "$role")"; rc=$?
  check "spawn launches Astra with design=$ladder" '
    [ "$rc" -eq 0 ] && as "$role" tasks &&
    agent "$role" '\''.launched_model_id == "gpt-6.3-astra" and .route_policy == "design-astra"'\'' &&
    [ "$(wc -l <"$WORK/launch-$role")" -eq 1 ]'
  out="$(as lead restart "$role")"; rc=$?
  check "restart launches Astra with design=$ladder" '
    [ "$rc" -eq 0 ] && as "$role" tasks &&
    agent "$role" '\''.launched_model_id == "gpt-6.3-astra" and .route_policy == "design-astra"'\'' &&
    [ "$(wc -l <"$WORK/launch-$role")" -eq 2 ]'
  /bin/rm "$WORK/claude-unavailable"
  as lead stop "$role" >/dev/null || exit 1
done
owner policy model-routing design=astra >/dev/null || exit 1
out="$(owner policy model-routing code=astra)"; rc=$?
check 'the owner cannot add Astra to a non-design ladder' '[ "$rc" -eq 64 ]'
out="$(owner policy model-routing design=fable)"; rc=$?
check 'the owner cannot add another premium model to the design ladder' '[ "$rc" -eq 64 ]'
out="$(as lead task explicit-design 'Explicit Astra request' --class design --spawn astra --why fixture)"; rc=$?
check 'the design grant does not approve an explicit lead override' '[ "$rc" -eq 64 ] && [[ "$out" = *"owner"* ]] && [ ! -e "$agents/explicit-design.json" ]'
out="$(as lead task explicit-code 'Explicit Astra on code' --class code --spawn astra --why fixture)"; rc=$?
check 'the design grant does not approve a lead Astra override on code' '[ "$rc" -eq 64 ] && [[ "$out" = *"owner"* ]] && [ ! -e "$agents/explicit-code.json" ]'
out="$(as lead task worker-design 'A ready design task' --class design)" || exit 1
as lead policy worker-spawn on >/dev/null || exit 1
out="$(as legacy spawn worker-design)"; rc=$?
check 'a worker with spawn permission cannot use the Astra design route' '[ "$rc" -eq 64 ] && [ ! -e "$agents/worker-design.json" ]'
as lead policy worker-spawn off >/dev/null || exit 1
out="$(as lead task lead 'Design fixture dependency')" || exit 1
design_blocker="$(spawn_task_id "$out")"
out="$(as lead task designlane 'Route an actual design task' --class design --spawn --after "$design_blocker")"; rc=$?
design_task="$(spawn_task_id "$out")"
check 'a verified lead staffs its design worker on Astra without a model argument or a premium receipt' '
  [ "$rc" -eq 0 ] && item "$design_task" | jq -e ".class == \"design\" and (.blocked_by | length) == 1" &&
  agent designlane '\''.model == "astra" and .model_id == "gpt-6.3-astra" and .route_policy == "design-astra" and .route_tasks == ""'\'''
as designlane tasks >/dev/null || exit 1
out="$(cat "$WORK/launch-designlane")"
check 'the actual Codex launcher passes gpt-6.3-astra to the stub executable' '[ "$out" = '\''model="gpt-6.3-astra"'\'' ]'
# Reproduce a reassignment between the parent preflight and the child launch.
design_state="$(dirname "$agents")"
design_launch_stamp="$design_state/run/designlane/launched"
design_auth_marker="$design_state/auth/designlane"
design_launch_fields='{launched_model,launched_model_id,launched_at}'
jq '.launched_at = "2000-01-01T00:00:00Z"' "$agents/designlane.json" >"$WORK/prior-design.json" &&
  mv "$WORK/prior-design.json" "$agents/designlane.json" || exit 1
design_previous_launch="$(agent designlane "$design_launch_fields")"
mkdir -p "$design_state/auth"
: >"$design_auth_marker"
printf '%s\n' 'previous launch' >"$design_launch_stamp"
sqlite3 "$design_state/store.db" "UPDATE task SET assignee='legacy' WHERE id=${design_task#t};" || exit 1
out="$(tc _run-agent "$PWD" designlane </dev/null)"; rc=$?
check 'child startup refuses the reassigned design focus before invoking the launcher' '[ "$rc" -eq 64 ] && [[ "$out" = *"no longer an active design assignment"* ]] && [ "$(wc -l <"$WORK/launch-designlane" | tr -d '\'' '\'')" -eq 1 ]'
check 'the refused child preserves the previous launch record, launch stamp and auth failure' '
  [ "$(agent designlane "$design_launch_fields")" = "$design_previous_launch" ] &&
  [ "$(cat "$design_launch_stamp")" = "previous launch" ] && [ -f "$design_auth_marker" ]'
/bin/rm "$design_auth_marker"
sqlite3 "$design_state/store.db" "UPDATE task SET assignee='designlane' WHERE id=${design_task#t};" || exit 1
as lead close "$design_blocker" -r 'fixture dependency cleared' >/dev/null || exit 1
out="$(as lead restart designlane)"; rc=$?
check 'an unchanged restart uses ready design work and retains policy provenance' '
  [ "$rc" -eq 0 ] && as designlane tasks && agent designlane '\''.route_policy == "design-astra" and .route_task == "" and .route_tasks == ""'\'''
out="$(as lead task designlane 'A second design assignment' --class design)"; rc=$?
second_design="$(spawn_task_id "$out")"
check 'a running design-granted Astra worker can take another design task' '
  [ "$rc" -eq 0 ] && item "$second_design" | jq -e ".class == \"design\""'
[ -z "$second_design" ] || as lead close "$second_design" -r 'fixture complete' >/dev/null || exit 1
out="$(as lead task designlane 'Code on a design-granted worker' --class code --why fixture)"; rc=$?
check 'the design grant never authorizes another class' '[ "$rc" -eq 64 ] && [ -z "$(spawn_task_id "$out")" ]'
out="$(tc task designlane 'Unproven code assignment' --class code --why fixture)"; rc=$?
check 'a role-less non-owner cannot assign code to design-granted Astra' '[ "$rc" -eq 64 ] && [ -z "$(spawn_task_id "$out")" ]'
out="$(owner task designlane 'Owner-approved code assignment' --class code --why fixture)"; rc=$?
owner_assignment="$(spawn_task_id "$out")"
check 'the owner can explicitly assign code to design-granted Astra' '
  [ "$rc" -eq 0 ] && item "$owner_assignment" | jq -e ".class == \"code\""'
[ -z "$owner_assignment" ] || as lead close "$owner_assignment" -r 'fixture complete' >/dev/null || exit 1
out="$(owner policy model-routing default)"; rc=$?
check 'owner undo restores the complete baseline ladder table' '[ "$rc" -eq 0 ] && [[ "$out" = *"policy: model-routing = default"* ]] && [ "$(tc models --json | jq -cS '\''.routing'\'')" = "$before_design" ]'
out="$(as lead task undone-design 'A design task after undo' --class design --spawn)"; rc=$?
check 'a new automatic design launch is refused after undo' '[ "$rc" -eq 64 ] && [ ! -e "$agents/undone-design.json" ]'
out="$(as lead task designlane 'A design assignment after undo' --class design)"; rc=$?
check 'assigning design work to a running Astra lane after undo names the revoked grant' '
  [ "$rc" -eq 64 ] && [[ "$out" = *"Astra design grant is no longer active"* ]] && [ -z "$(spawn_task_id "$out")" ]'
out="$(tc task designlane 'Unproven design assignment after undo' --class design --why fixture)"; rc=$?
check 'a role-less non-owner cannot assign design to Astra after undo' '[ "$rc" -eq 64 ] && [ -z "$(spawn_task_id "$out")" ]'
out="$(owner task designlane 'Owner-approved design assignment after undo' --class design --why fixture)"; rc=$?
owner_assignment="$(spawn_task_id "$out")"
check 'the owner can explicitly assign design to a running Astra worker after undo' '
  [ "$rc" -eq 0 ] && item "$owner_assignment" | jq -e ".class == \"design\""'
[ -z "$owner_assignment" ] || as lead close "$owner_assignment" -r 'fixture complete' >/dev/null || exit 1
mkdir -p "$(dirname "$agents")/auth"
: >"$(dirname "$agents")/auth/designlane"
out="$(as lead restart --auth-failed)"; rc=$?
check 'auth recovery refuses to relaunch the policy-derived model after undo' '[ "$rc" -ne 0 ] && [[ "$out" = *"grant is no longer active"* ]] && as designlane tasks'
/bin/rm "$(dirname "$agents")/auth/designlane"
as lead policy model-guard off >/dev/null || exit 1
out="$(owner restart designlane)"; rc=$?
check 'an unchanged owner restart after undo cannot create an explicit approval receipt' '
  [ "$rc" -eq 64 ] && [[ "$out" = *"grant is no longer active"* ]] &&
  agent designlane '\''.route_policy == "design-astra" and .route_tasks == ""'\'''
as lead policy model-guard refuse >/dev/null || exit 1
as lead close "$design_task" -r 'fixture complete' >/dev/null || exit 1
out="$(as lead model designlane astra)"; rc=$?
check 'closing the design task does not convert the former grant into an unclassified approval' '[ "$rc" -eq 64 ] && [[ "$out" = *"owner"* ]]'

owner policy model-routing design=astra >/dev/null || exit 1
as lead task designlane 'Ready unclassified work' >/dev/null || exit 1
out="$(as lead model designlane sol)"; rc=$?
check 'a design-granted worker can move to Sol' '[ "$rc" -eq 0 ] && agent designlane '\''.model == "sol"'\'''
out="$(as lead model designlane astra)"; rc=$?
check 'recording Sol does not let a lead record Astra for unclassified work' '
  [ "$rc" -eq 64 ] && [[ "$out" = *"owner"* ]] && agent designlane '\''.model == "sol"'\'''
out="$(as lead model designlane codex:gpt-6.3-astra-high)"; rc=$?
check 'an active design grant does not authorize recording an Astra variant' '
  [ "$rc" -eq 64 ] && [[ "$out" = *"owner"* ]] && agent designlane '\''.model == "sol" and .route_policy == "design-astra"'\'''
owner policy model-routing default >/dev/null || exit 1
out="$(as lead restart designlane)"; rc=$?
check 'an unchanged restart after revoke launches the selected Sol' '
  [ "$rc" -eq 0 ] && as designlane tasks && agent designlane '\''.launched_model == "sol"'\'''
out="$(as lead model designlane codex:gpt-6.3-astra-high)"; rc=$?
check 'a revoked design grant does not authorize recording an Astra variant' '
  [ "$rc" -eq 64 ] && [[ "$out" = *"owner"* ]]'
out="$(as lead restart designlane --model codex:gpt-6.3-astra-high --why fixture)"; rc=$?
check 'a revoked design grant does not authorize restarting on an Astra variant' '
  [ "$rc" -eq 64 ] && [[ "$out" = *"owner"* ]]'
out="$(as lead restart designlane --model codex:gpt-6.3-astra --why fixture)"; rc=$?
check 'an explicit restart cannot select Astra after revoke on a former design worker' '
  [ "$rc" -eq 64 ] && [[ "$out" = *"owner"* ]] && agent designlane '\''.launched_model == "sol"'\'''
out="$(owner restart designlane --model astra --why 'Explicit owner approval')"; rc=$?
check 'the owner can explicitly authorize Astra after revoking the design grant' '
  [ "$rc" -eq 0 ] && as designlane tasks && agent designlane '\''.launched_model == "astra" and .route_policy == ""'\'''
out="$(owner task designlane 'Design with explicit owner approval' --class design --why fixture)"; rc=$?
owner_design="$(spawn_task_id "$out")"
check 'the owner can assign classified work to explicitly approved Astra' '
  [ "$rc" -eq 0 ] && item "$owner_design" | jq -e ".class == \"design\""'
out="$(owner restart designlane --model astra --why fixture)"; rc=$?
check 'the owner can record a classified Astra receipt after revoke' '
  [ "$rc" -eq 0 ] && as designlane tasks && [ "$(agent designlane .route_tasks)" = "$owner_design" ]'

out="$(as lead task invalid 'bad class' --class unknown)"; rc=$?
check 'unknown classes are refused' '[ "$rc" -eq 64 ] && [[ "$out" = *"unknown task class"* ]]'
out="$(as lead task wrong 'forbidden spawn' --class security --spawn haiku --why urgent)"; rc=$?
check 'a refused security launch leaves neither task nor worker' '[ "$rc" -eq 64 ] && [ ! -e "$agents/wrong.json" ] && ! tc tasks wrong --json | jq -e "length > 0"'
out="$(as lead task legacy 'forbidden running lane' --class security)"; rc=$?
check 'a running Haiku lane cannot be assigned security work' '[ "$rc" -eq 64 ] && [[ "$out" = *"incompatible model"* ]]'

out="$(as lead task auto 'Route this exact task' --class code --spawn)"; rc=$?
auto="$(spawn_task_id "$out")"
check 'task --spawn routes using the stored class' '[ "$rc" -eq 0 ] && [ "$(agent auto .model)" = sol ] && item "$auto" | jq -e ".class == \"code\""'
out="$(as lead task choices 'mechanical work' --class mechanical)"; choices="$(spawn_task_id "$out")"
out="$(as lead task choices 'code work' --class code)"; choice2="$(spawn_task_id "$out")"
out="$(as lead spawn choices)"; rc=$?
check 'standalone spawn refuses automatic routing across mixed ready classes' '[ "$rc" -eq 64 ] && [[ "$out" = *"multiple ready task classes"* ]]'
out="$(as lead task choices 'specific mechanical task' --class mechanical --spawn haiku --why 'Fixture reason')"; rc=$?
check 'a specific task can staff a lane with mixed ordinary classes' '[ "$rc" -eq 0 ] && [ "$(agent choices .route_why)" = "Fixture reason" ]'
out="$(as lead restart choices)"; rc=$?
check 'restart refuses ambiguous active classes' '[ "$rc" -eq 64 ] && [[ "$out" = *"multiple ready task classes"* ]]'
# The rotate command returns when the replacement launches. Its watcher keeps
# the lock until the stub acknowledges the first prompt.
choices_run="$(dirname "$agents")/run/choices"
touch "$choices_run/test-accept-rotation" || exit 1
out="$(as lead rotate choices --now)"; rc=$?
check 'rotation can relaunch a recorded model for compatible mixed work' '[ "$rc" -eq 0 ] && [ "$(agent choices .model)" = haiku ]'
wait_for_rotation_lock_release "$choices_run" || exit 1
out="$(as lead restart choices --model haiku --why 'This model serves both assignments')"; rc=$?
check 'restart can recover mixed work with a compatible explicit choice and reason' '[ "$rc" -eq 0 ] && [ "$(agent choices .model)" = haiku ]'
as lead close "$choice2" -r 'fixture complete' >/dev/null || exit 1
out="$(as lead restart choices)"; rc=$?
check 'restart does not reuse a reason from the registry' '[ "$rc" -eq 64 ] && [[ "$out" = *"--why"* ]]'
out="$(as lead restart choices --why 'Fresh decision')"; rc=$?
check 'a fresh restart reason is recorded' '[ "$rc" -eq 0 ] && [ "$(agent choices .route_why)" = "Fresh decision" ]'
out="$(as lead rotate choices --now)"; rc=$?
check 'rotation preserves an earlier exception without reusing its reason as authorization' '[ "$rc" -eq 0 ] && [ "$(agent choices .model)" = haiku ]'
wait_for_rotation_lock_release "$choices_run" || exit 1

as choices tasks >/dev/null || exit 1
choices_sid="$(agent choices .session_id)"
as lead model choices sonnet --why 'Apply at next rotation' >/dev/null || exit 1
mkdir -p "$WOLFMUX_CLAUDE_PROJECTS/fixture"
jq -cn --argjson at "$(( $(date +%s) + 1 ))" \
  '{type:"assistant",timestamp:($at|todateiso8601),message:{model:"claude-haiku-4-4"}}' >"$WOLFMUX_CLAUDE_PROJECTS/fixture/$choices_sid.jsonl"
out="$(as lead status --json)"; rc=$?
check 'status preserves the pending model when the launch family serves a different version' '[ "$rc" -eq 0 ] && [ "$(agent choices .model)" = sonnet ] && [ "$(agent choices .launched_model)" = haiku ]'
out="$(as lead rotate choices --now)"; rc=$?
as choices tasks >/dev/null
check 'rotation applies an approved pending model after an answer from the old model' '[ "$rc" -eq 0 ] && [ "$(agent choices .launched_model)" = sonnet ] && [ "$(agent choices .session_id)" != "$choices_sid" ]'
wait_for_rotation_lock_release "$choices_run" || exit 1

choices_sid="$(agent choices .session_id)"
mkdir -p "$(dirname "$agents")/auth" "$WOLFMUX_CLAUDE_PROJECTS/fixture"
printf '{}\n' >"$WOLFMUX_CLAUDE_PROJECTS/fixture/$choices_sid.jsonl"
as lead model choices haiku --why 'Apply at next auth recovery' >/dev/null || exit 1
: >"$(dirname "$agents")/auth/choices"
out="$(as lead restart --auth-failed)"; rc=$?
as choices tasks >/dev/null
check 'auth recovery applies an approved pending model and resumes the same conversation' '[ "$rc" -eq 0 ] && [[ "$out" = *"restarted 1 auth-failed"* ]] && [ "$(agent choices .launched_model)" = haiku ] && [ "$(agent choices .session_id)" = "$choices_sid" ]'

out="$(as lead task blocker 'Gate for a separate assignment')"; pending_blocker="$(spawn_task_id "$out")"
as lead task choices 'Later mechanical work' --class mechanical --after "$pending_blocker" --why 'Keep the current worker' >/dev/null || exit 1
as lead model choices sonnet --why 'Approve only the ready work' >/dev/null || exit 1
as lead close "$pending_blocker" -r 'fixture complete' >/dev/null || exit 1
out="$(as lead rotate choices --now)"; rc=$?
check 'an assignment outside the pending receipt prevents automatic model switching' '[ "$rc" -ne 0 ] && [[ "$out" = *"--why"* ]] && [ "$(agent choices .launched_model)" = haiku ] && [ "$(agent choices .session_id)" = "$choices_sid" ]'

as lead model choices sol --why 'Switch CLIs when restarted fresh' >/dev/null || exit 1
: >"$(dirname "$agents")/auth/choices"
out="$(as lead restart --auth-failed)"; rc=$?
check 'auth recovery refuses a pending model in a different CLI family' '[ "$rc" -ne 0 ] && [[ "$out" = *"conversation belongs to claude"*"without --continue or --resume"* ]] && [ "$(agent choices .launched_model)" = haiku ] && [ "$(agent choices .session_id)" = "$choices_sid" ]'
/bin/rm "$(dirname "$agents")/auth/choices"

: >"$WORK/codex-unavailable"
out="$(as lead task fallback 'Use the available provider' --class code --spawn)"; rc=$?
check 'an unavailable first provider selects a fallback' '[ "$rc" -eq 0 ] && [ "$(agent fallback .model)" = sonnet ]'
mv "$WORK/codex-unavailable" "$WORK/codex-previously-unavailable"
out="$(as lead restart fallback)"; rc=$?
check 'a manual fallback restart needs a new reason after the preferred model recovers' '[ "$rc" -eq 64 ] && [[ "$out" = *"--why"* ]]'
mkdir -p "$(dirname "$agents")/auth" "$WOLFMUX_CLAUDE_PROJECTS/fixture"
fallback_sid="$(agent fallback .session_id)"
fallback_log="$WOLFMUX_CLAUDE_PROJECTS/fixture/$fallback_sid.jsonl"
printf '{}\n' >"$fallback_log"
: >"$(dirname "$agents")/auth/fallback"
out="$(as lead restart --auth-failed)"; rc=$?
check 'auth recovery continues the recorded fallback after preferred provider recovery' '[ "$rc" -eq 0 ] && [[ "$out" = *"restarted 1 auth-failed"* ]] && [ "$(agent fallback .model)" = sonnet ]'
sleep 1
jq -cn --arg at "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" --argjson reset "$(( $(date +%s) + 3600 ))" \
  '{type:"assistant",timestamp:$at,isApiErrorMessage:true,error:"rate_limit",quotaLimits:{status:"rejected",rateLimitType:"seven_day_sonnet",resetsAt:$reset}}' >>"$fallback_log"
out="$(as lead restart fallback --why 'manual quota check')"; rc=$?
check 'manual restart honors current provider exhaustion' '[ "$rc" -eq 64 ] && [[ "$out" = *"not locally available"* ]]'
out="$(as lead rotate fallback --now)"; rc=$?
check 'rotation does not treat exhaustion as a change to the staffing decision' '[ "$rc" -eq 0 ] && [ "$(agent fallback .model)" = sonnet ]'

out="$(as lead task premium 'Legacy premium worker')"
premium_task="$(spawn_task_id "$out")"
as lead spawn premium fable >/dev/null || exit 1
as premium tasks >/dev/null || exit 1
# Simulate the two registry states while the real operator proof stays in force.
# This test runs under a Wolfmux pane and cannot create a human-authorized premium decision.
sqlite3 "$(dirname "$agents")/store.db" "UPDATE event SET detail=json_object('class','code') WHERE kind='task_create' AND ref='$premium_task';" || exit 1
premium_session="$(agent premium .session_id)"
out="$(as lead rotate premium --now)"; rc=$?
check 'maintenance cannot treat a legacy premium route as classified authorization' '[ "$rc" -ne 0 ] && [[ "$out" = *"requires prior human authorization"* ]] && [ "$(agent premium .session_id)" = "$premium_session" ]'
out="$(as lead restart premium --why fixture)"; rc=$?
check 'a manual premium restart still requires the operator' '[ "$rc" -eq 64 ] && [[ "$out" = *"owner"* ]]'
jq --arg task "$premium_task" '.route_tasks = $task' "$agents/premium.json" >"$WORK/approved-premium.json" &&
  mv "$WORK/approved-premium.json" "$agents/premium.json" || exit 1
out="$(as lead rotate premium --now)"; rc=$?
check 'maintenance keeps the same previously authorized premium model and tasks' '[ "$rc" -eq 0 ] && [ "$(agent premium .model)" = fable ]'

out="$(as lead task locked 'security first' --class security)"; locked="$(spawn_task_id "$out")"
out="$(as lead task locked 'unrelated edit' --class mechanical --spawn haiku --why fixture)"; rc=$?
check 'task-specific spawn cannot evade unrelated ready security work' '[ "$rc" -eq 64 ] && [ ! -e "$agents/locked.json" ]'
out="$(as lead spawn locked)"; rc=$?
check 'a standalone security role routes to Opus' '[ "$rc" -eq 0 ] && [ "$(agent locked .model)" = opus ]'
raw_opus="$(agent locked .model_id)"
out="$(as lead restart locked --model "$raw_opus")"; rc=$?
check 'classified restart canonicalizes the raw Opus ID' '[ "$rc" -eq 0 ] && [ "$(agent locked .model)" = "claude:$raw_opus" ]'
out="$(as lead model locked "$raw_opus")"; rc=$?
check 'classified model command accepts the same raw Opus ID' '[ "$rc" -eq 0 ] && [ "$(agent locked .model)" = "claude:$raw_opus" ]'
record_route='{model,model_id,session_id,route_why}'
before="$(agent locked "$record_route")"
out="$(as lead restart locked --model haiku --why fixture)"; rc=$?
check 'security restart refusal leaves the model and conversation intact' '[ "$rc" -eq 64 ] && [ "$(agent locked "$record_route")" = "$before" ]'
out="$(as lead model locked haiku --now --why fixture)"; rc=$?
check 'model --now refusal leaves the model and conversation intact' '[ "$rc" -eq 64 ] && [ "$(agent locked "$record_route")" = "$before" ]'
out="$(as lead task auto 'assignment to an existing lane' --class code --spawn unsupported-model)"; rc=$?
check 'task --spawn ignores an unsupported requested model on a compatible running lane' '[ "$rc" -eq 0 ] && [[ "$out" = *"--spawn ignored"* ]] && [ "$(agent auto .model)" = sol ]'
out="$(as lead task legacy 'writing on Haiku' --class writing)"; rc=$?
check 'assignment checks a running model against the writing route' '[ "$rc" -eq 64 ] && [[ "$out" = *"--why"* ]]'
mkdir -p "$(dirname "$agents")/auth"
touch "$(dirname "$agents")/auth/legacy"
out="$(as lead task legacy 'writing while signed out' --class writing)"; rc=$?
check 'auth recovery cannot bring back a worker with an incompatible assignment' '[ "$rc" -eq 64 ] && [[ "$out" = *"--why"* ]] && ! tc tasks legacy --json | jq -e ".[] | select(.title == \"writing while signed out\")"'
out="$(as lead task legacy 'writing on Haiku with approval' --class writing --why 'Fixture exception')"; rc=$?
check 'a reason allows the ordinary running-model assignment exception' '[ "$rc" -eq 0 ] && [ -n "$(spawn_task_id "$out")" ]'

out="$(as lead task blocker 'first')"; blocker="$(spawn_task_id "$out")"
out="$(as lead task queued 'waiting security' --class security --after "$blocker")"; queued="$(spawn_task_id "$out")"
out="$(as lead task queued 'ready mechanical work' --class mechanical --spawn haiku --why fixture)"; rc=$?
check 'a waiting security task does not displace ready work' '[ "$rc" -eq 0 ] && [ "$(agent queued .model)" = haiku ]'
as lead close "$blocker" -r 'fixture complete' >/dev/null || exit 1
out="$(as queued claim "$queued")"; rc=$?
check 'a security task is rechecked after its blocker closes' '[ "$rc" -eq 64 ] && [[ "$out" = *"requires Opus"* ]]'
out="$(as lead restart queued --model haiku --why 'mixed work')"; rc=$?
check 'mixed recovery still enforces the ready security route' '[ "$rc" -eq 64 ] && [[ "$out" = *"cannot be used for"* ]]'

as lead policy review-gate on >/dev/null || exit 1
out="$(as lead task builder 'security build' --class security)"; build="$(spawn_task_id "$out")"
out="$(as lead spawn builder sol)"; rc=$?
check 'Sol cannot start a security build without linked review' '[ "$rc" -eq 64 ] && [ ! -e "$agents/builder.json" ]'
out="$(as lead task builder 'self review' --class review --review-of "$build")"; rc=$?
check 'the security reviewer must be independent' '[ "$rc" -eq 64 ] && [[ "$out" = *independent* ]]'
out="$(as lead task reviewer 'linked review' --class review --review-of "$build" --spawn haiku --why fixture)"; rc=$?
check 'linked review cannot launch on Haiku' '[ "$rc" -eq 64 ] && [ ! -e "$agents/reviewer.json" ]'
out="$(as lead task reviewer 'linked review' --class review --review-of "$build" --spawn)"; rc=$?
review="$(spawn_task_id "$out")"
check 'a linked review routes to Opus and exposes the target' '[ "$rc" -eq 0 ] && [ "$(agent reviewer .model)" = opus ] && item "$review" | jq -e --arg build "$build" ".review_of == \$build"'

out="$(as lead spawn builder sol)"; rc=$?
check 'Sol can start with its linked, running Opus reviewer' '[ "$rc" -eq 0 ] && [ "$(agent builder .model)" = sol ]'
out="$(as builder claim "$build")"; rc=$?
check 'the reviewed Sol requirement is durable on the task' '[ "$rc" -eq 0 ] && item "$build" | jq -e .opus_review_required'
out="$(as lead close "$build" -r bypass)"; rc=$?
check 'a successful direct close cannot bypass Opus review' '[ "$rc" -eq 77 ] && item "$build" | jq -e ".status == \"in_progress\""'
as lead policy review-gate off >/dev/null || exit 1
out="$(as builder done "$build" 'attempt without review gate')"; rc=$?
check 'turning off the review policy does not remove the Sol obligation' '[ "$rc" -ne 0 ] && [[ "$out" = *"requires Opus review"* ]]'
as lead policy review-gate on >/dev/null || exit 1
out="$(as builder done "$build" 'implemented change')"; rc=$?
check 'the security build can report its exact commit' '[ "$rc" -eq 0 ] && item "$build" | jq -e ".status == \"review\""'
sha="$(item "$build" | jq -er .reported_sha)"
out="$(as lead accept "$build" --override bypass)"; rc=$?
check 'even accept --override waits for independent Opus review' '[ "$rc" -eq 77 ] && [[ "$out" = *"independent Opus review"* ]]'
out="$(as reviewer claim "$review")"; rc=$?
check 'linked reviewer can claim on Opus' '[ "$rc" -eq 0 ]'
out="$(as reviewer done "$review" 'reviewed change' --reviewed "$sha")"; rc=$?
check 'a registry model alone does not attest to the review' '[ "$rc" -eq 77 ] && [[ "$out" = *"Opus response"* ]]'

sid="$(agent reviewer .session_id)"
mkdir -p "$WOLFMUX_CLAUDE_PROJECTS/fixture"
transcript="$WOLFMUX_CLAUDE_PROJECTS/fixture/$sid.jsonl"
sleep 1
record_model() {
  jq -cn --arg model "$1" --arg at "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" \
    '{type:"assistant",timestamp:$at,message:{model:$model}}' >>"$transcript"
}
record_model claude-haiku-4-5-20251001
out="$(as reviewer done "$review" 'reviewed change' --reviewed "$sha")"; rc=$?
check 'a more recent non-Opus model cannot submit the review' '[ "$rc" -eq 64 ] && [[ "$out" = *"requires Opus"* ]]'
record_model "$(agent reviewer .model_id)"
out="$(as reviewer done "$review" 'wrong commit' --reviewed 9999999999999999999999999999999999999999)"; rc=$?
check 'the review must identify the exact reported commit' '[ "$rc" -ne 0 ] && [[ "$out" = *"exact commit"* ]]'
out="$(as reviewer done "$review" 'reviewed exact change' --reviewed "$sha")"; rc=$?
check 'an Opus reviewer can submit exact SHA evidence' '[ "$rc" -eq 0 ] && item "$review" | jq -e ".status == \"review\""'
out="$(as lead accept "$build")"; rc=$?
check 'submitted review evidence needs acceptance before the build' '[ "$rc" -eq 77 ]'
out="$(as lead accept "$review")"; rc=$?
check 'the lead can accept the independent reviewer report' '[ "$rc" -eq 0 ]'
out="$(as lead accept "$build")"; rc=$?
check 'accepted exact Opus proof permits build acceptance' '[ "$rc" -eq 0 ] && item "$build" | jq -e ".status == \"closed\""'
as lead reopen "$build" 'new submission' >/dev/null || exit 1
out="$(as lead restart builder --model sol)"; rc=$?
check 'a recorded Opus review requirement allows Sol relaunch after its reviewer closes' '[ "$rc" -eq 0 ] && [ "$(agent builder .model)" = sol ]'
out="$(as builder done "$build" 'repeat same commit')"; rc=$?
check 'the same build can submit another review round' '[ "$rc" -eq 0 ]'
out="$(as lead accept "$build")"; rc=$?
check 'resubmitting the same SHA requires fresh review evidence' '[ "$rc" -eq 77 ]'

out="$(as lead restart lead --model sol)"; rc=$?
check 'lead selection can still launch Sol and record its actual launch' '[ "$rc" -eq 0 ] && [ "$(agent lead .model)" = sol ]'
out="$(as lead task lead 'Delegate a security task' --class security)"
parent="$(spawn_task_id "$out")"
out="$(as lead claim "$parent")"; rc=$?
check 'a Sol lead can claim a security task for delegation' '[ "$rc" -eq 0 ]'
out="$(as lead close "$parent" -r 'try closing without delegation')"; rc=$?
check 'ordinary lead close cannot accept a security task' '[ "$rc" -eq 77 ] && item "$parent" | jq -e ".status == \"in_progress\""'
out="$(as lead done "$parent" 'try finishing without delegation')"; rc=$?
check 'a Sol lead cannot finish security work without an accepted child' '[ "$rc" -eq 77 ] && [[ "$out" = *"same-team security task"* ]]'
out="$(as lead task reviewer 'Opus child implementation' --class security --parent "$parent")"
child="$(spawn_task_id "$out")"
as reviewer claim "$child" >/dev/null || exit 1
out="$(as reviewer done "$child" 'implemented on Opus')"; rc=$?
check 'the independent Opus worker can submit its child task' '[ "$rc" -eq 0 ] && item "$child" | jq -e ".status == \"review\""'
out="$(as lead done "$parent" 'try finishing while child awaits acceptance')"; rc=$?
check 'a submitted but unaccepted child cannot complete the parent' '[ "$rc" -eq 77 ]'
as lead accept "$child" >/dev/null || exit 1
as lead policy review-gate off >/dev/null || exit 1
out="$(as lead done "$parent" 'try completing delegated work with the gate off')"; rc=$?
check 'delegation requires the native review gate even after child acceptance' '[ "$rc" -eq 77 ] && item "$parent" | jq -e ".status == \"in_progress\""'
as lead policy review-gate on >/dev/null || exit 1
out="$(as lead done "$parent" 'Opus child was accepted')"; rc=$?
check 'an accepted same-team Opus child lets the lead submit the parent' '[ "$rc" -eq 0 ] && item "$parent" | jq -e ".status == \"review\""'
as lead reopen "$child" 'invalidate its acceptance' >/dev/null || exit 1
out="$(accept_as_distinct_reviewer "$parent" --override 'try bypassing child acceptance')"; rc=$?
check 'reopening the accepted child invalidates the submitted parent proof even with an override' '[ "$rc" -eq 77 ] && [[ "$out" = *"delegated security result"* ]] && item "$parent" | jq -e ".status == \"review\""'
as lead close "$child" -r 'reject after re-opening' --failed >/dev/null || exit 1
out="$(accept_as_distinct_reviewer "$parent" --override 'try bypassing child rejection')"; rc=$?
check 'a rejected child cannot support parent acceptance' '[ "$rc" -eq 77 ] && [[ "$out" = *"delegated security result"* ]] && item "$parent" | jq -e ".status == \"review\""'

as lead model lead opus >/dev/null || exit 1
out="$(as lead task lead 'Next model has not launched' --class security)"
pending_lead="$(spawn_task_id "$out")"
as lead claim "$pending_lead" >/dev/null || exit 1
out="$(as lead done "$pending_lead" 'the current launch is still Sol')"; rc=$?
check 'a next-start Opus record does not prove the lead ran on Opus' '[ "$rc" -eq 77 ] && [[ "$out" = *"same-team security task"* ]]'
out="$(as lead close "$pending_lead" -r 'reject unfinished work' --failed)"; rc=$?
check 'a lead can still explicitly fail a security task' '[ "$rc" -eq 0 ] && item "$pending_lead" | jq -e ".status == \"closed\""'

as lead policy task-contract warn >/dev/null || exit 1
out="$(as lead task warned 'missing class')"; rc=$?
check 'warn policy reports the missing class' '[ "$rc" -eq 0 ] && [[ "$out" = *"has no class"* ]]'
as lead policy task-contract require >/dev/null || exit 1
out="$(as lead task required 'missing class' --done test --evidence test)"; rc=$?
check 'require policy refuses an otherwise complete task without a class' '[ "$rc" -ne 0 ] && [[ "$out" = *"requires a task class"* ]]'
out="$(as lead task required 'complete classified task' --class code --done test --evidence test)"; rc=$?
classified="$(spawn_task_id "$out")"
check 'native contract and class coexist on a task' '[ "$rc" -eq 0 ] && item "$classified" | jq -e ".class == \"code\" and .evidence == \"test\""'

mkdir -p "$WORK/no-session"
cd "$WORK/no-session" || exit 1
git init -q -b main || exit 1
tc store native >/dev/null || exit 1
out="$(tc task orphan 'launch failure after task creation' --class code --spawn)"; rc=$?
check 'failed automatic launch prints existing task ID and keeps recovery automatic' '[ "$rc" -ne 0 ] && [[ "$out" = *"Task t1 is assigned"* ]] && printf "%s\n" "$out" | grep -q "teamctl spawn orphan$" && tc tasks orphan --json | jq -e "length == 1"'
out="$(tc task explicit 'explicit launch failure' --class mechanical --spawn haiku --why 'retain this reason')"; rc=$?
check 'failed explicit launch keeps the model and quoted reason in recovery' '[ "$rc" -ne 0 ] && [[ "$out" = *"teamctl spawn explicit haiku --why retain\\ this\\ reason"* ]]'

if command -v bd >/dev/null; then
  mkdir -p "$WORK/beads"
  cd "$WORK/beads" || exit 1
  git init -q -b main && bd init --stealth --skip-hooks --skip-agents --non-interactive >/dev/null || exit 1
  export WOLFMUX_STORE=beads
  out="$(tc task bead-builder 'Beads security task' --class security)"; rc=$?
  bead="$(spawn_task_id "$out")"
  check 'Beads task show preserves routing class' '[ "$rc" -eq 0 ] && item "$bead" | jq -e ".class == \"security\""'
  out="$(tc task bead-reviewer 'Beads review task' --class review --review-of "$bead")"; rc=$?
  check 'Beads assigned task lists preserve review linkage' '[ "$rc" -eq 0 ] && tc tasks bead-reviewer --json | jq -e --arg build "$bead" ".[0].class == \"review\" and .[0].review_of == \$build"'
  tc close "$bead" -r 'temporarily closed for migration fixture' --failed >/dev/null || exit 1
  out="$(tc store native --migrate)"; rc=$?
  check 'migration refuses to lose a live review link to an unmapped target' '[ "$rc" -ne 0 ] && [[ "$out" = *"no migrated security task"* ]] && [[ $(tc store) = *"beads"* ]]'
  bd update "$bead" --status open --json >/dev/null || exit 1
  out="$(tc store native --migrate)"; rc=$?
  migrated="$(tc tasks bead-builder --json | jq -er '.[0].id')"
  check 'migration retry remaps the review link to the native task' '[ "$rc" -eq 0 ] && tc tasks bead-reviewer --json | jq -e --arg build "$migrated" "length == 1 and .[0].review_of == \$build"'
fi

printf '\nrouting-lifecycle: %s passed, %s failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]

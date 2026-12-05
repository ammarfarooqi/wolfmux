#!/bin/bash
# tests/preset.sh — lib/preset.sh (release 4, task 3). Standalone.
# The policy keys of releases 2 to 4 are stubbed only while lib/policy.sh does not have them.
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/wm-ps.XXXXXX")"
export WOLFMUX_HOME="$REPO/config/wolfmux"
export WOLFMUX_DATA="$WORK/data"
export WOLFMUX_PROVIDERS=""
unset WOLFMUX_ROOT TEAM_ROLE BEADS_ACTOR BEADS_DIR WOLFMUX_IDENTITY WOLFMUX_TEAM WOLFMUX_TEAM_ARG WOLFMUX_STORE WOLFMUX_SQLITE_BIN TMUX TMUX_PANE WOLFMUX_NOTIFY
unset WOLFMUX_LEAD_ROTATION WOLFMUX_READER_MODEL WOLFMUX_TASK_CONTRACT WOLFMUX_REVIEW_GATE WOLFMUX_TASK_CONTEXT WOLFMUX_CLOCKS WOLFMUX_STOP_GATE WOLFMUX_CONTEXT_BUDGET WOLFMUX_WORKER_ROTATION

for module in provider-env common registry tmuxctl worktree beads policy approvals agents store preset; do
  # shellcheck source=/dev/null
  . "$WOLFMUX_HOME/lib/$module.sh"
done
# With no TEAM_ROLE this suite plays the human. Once a loop policy is on, "no role" must prove it
# is the human (t53 #10, operator_is_human of lib/operator.sh, not loaded here); held at "human".
operator_is_human() { return 0; }

passed=0
failed=0
check() { # <description> <command string>
  if eval "$2" >"$WORK/check.out" 2>&1; then
    passed=$((passed + 1))
    printf '  pass  %s\n' "$1"
  else
    failed=$((failed + 1))
    printf '  FAIL  %s\n' "$1"
    /usr/bin/sed 's/^/        /' "$WORK/check.out" | /usr/bin/head -10
  fi
}
trap '/bin/rm -rf "$WORK"' EXIT

# --- stubs --------------------------------------------------------------------
# <key> <delivery value> <classic value>
TABLE='lead-rotation auto off
reader-model haiku off
task-contract require off
review-gate on off
task-context fresh keep
clocks on off
stop-gate workers off'

eval "real_$(declare -f policy_valid)"
eval "real_$(declare -f policy_default)"
policy_valid() {
  [ "$1" != "${REJECT:-}" ] || return 1
  real_policy_valid "$1" "$2" && return 0
  case "$1:$2" in
    task-contract:off | task-contract:warn | task-contract:require) return 0 ;;
    review-gate:off | review-gate:on | clocks:off | clocks:on) return 0 ;;
    task-context:keep | task-context:fresh) return 0 ;;
    stop-gate:off | stop-gate:workers | stop-gate:all) return 0 ;;
  esac
  return 1
}
policy_default() {
  real_policy_default "$1" && return 0
  case "$1" in
    task-contract | review-gate | clocks | stop-gate) printf 'off\n' ;;
    task-context) printf 'keep\n' ;;
    *) return 1 ;;
  esac
}

# No tmux here: the caller is whoever TEAM_ROLE says, with no pane to prove it.
caller_resolve() { CALLER_RESOLVED=1 CALLER_ROLE="${TEAM_ROLE:-}" CALLER_TEAM="$WOLFMUX_DEFAULT_TEAM" CALLER_NOT_HERE=""; }
SESSION_UP=1
tm_session_exists() { [ "$SESSION_UP" = 1 ]; }
notify_lead() { printf '%s\n' "$*" >>"$WORK/notices"; }

dir="$WORK/repo"
/bin/mkdir -p "$dir"
(cd "$dir" && "$GIT_BIN" init -q -b main && echo hi >README.md && "$GIT_BIN" add -A \
  && "$GIT_BIN" -c user.name=t -c user.email=t@example.invalid commit -qm i) >/dev/null
cd "$dir" || exit 1
require_tools
load_project
ensure_state_dirs
store_set_kind native

stored() { meta_get "policy_${1//-/_}" 2>/dev/null || true; }
reset() {
  /bin/rm -f "$STATE_DIR/meta.json" "$STATE_DIR/events.jsonl" "$WORK/notices"
  CALLER_RESOLVED="" REJECT="" SESSION_UP=1
  unset TEAM_ROLE
  store_set_kind native
}
all_unset() {
  local key rest
  while read -r key rest; do
    [ -z "$(stored "$key")" ] || { echo "$key is stored"; return 1; }
  done <<<"$TABLE"
}
holds() { # <column: 2 = delivery, 3 = classic>
  local key delivery classic want
  while read -r key delivery classic; do
    want="$delivery"
    [ "$1" = 2 ] || want="$classic"
    [ "$(stored "$key")" = "$want" ] || { echo "$key is '$(stored "$key")', not $want"; return 1; }
  done <<<"$TABLE"
}
events() { grep -c '"type":"policy"' "$STATE_DIR/events.jsonl" 2>/dev/null; }
dies() { # <exit code> <command...>, in a subshell
  local want="$1" rc
  shift
  ("$@") >"$WORK/die.out" 2>&1
  rc=$?
  cat "$WORK/die.out"
  [ "$rc" -eq "$want" ]
}

echo "== delivery"
reset
out="$( (cmd_policy_preset delivery) 2>&1)"
rc=$?
check "returns 0" '[ $rc -eq 0 ]'
check "sets every key of the table" 'holds 2'
check "one line per key" '(while read -r k v _; do printf %s "$out" | grep -qx "policy: $k = $v" || exit 1; done <<<"$TABLE")'
check "one event per key" '[ "$(events)" = 7 ] && grep -q "stop-gate=workers" "$STATE_DIR/events.jsonl"'
check "autonomy, context-budget and worker-rotation are untouched" \
  '[ -z "$(stored autonomy)$(stored context-budget)$(stored worker-rotation)" ]'
check "one notice to the lead" '[ "$(cat "$WORK/notices")" = "policy preset delivery" ]'

echo "== classic"
out="$( (cmd_policy_preset classic) 2>&1)"
rc=$?
check "returns 0" '[ $rc -eq 0 ]'
check "stores no value for any key" 'all_unset'
reads() { local k rest; while read -r k rest; do printf '%s=%s\n' "$k" "$(policy_get "$k")"; done <<<"$TABLE"; }
reset
never="$(reads)"
(preset_apply delivery) >/dev/null 2>&1
(preset_apply classic) >/dev/null 2>&1
check "every key reads as on a team that never set it" '[ "$(reads)" = "$never" ]'
export WOLFMUX_LEAD_ROTATION=auto
check "a later config change reaches the team" '[ "$(policy_get lead-rotation)" = auto ]'
export WOLFMUX_LEAD_ROTATION=nonsense
check "a broken configured default does not turn the key on" '[ "$(policy_get lead-rotation)" != auto ]'
unset WOLFMUX_LEAD_ROTATION

echo "== notices"
reset
SESSION_UP=0
(preset_apply delivery) >/dev/null 2>&1
check "no session: no notice" '[ ! -f "$WORK/notices" ] && holds 2'
reset
export TEAM_ROLE=lead
(cmd_policy_preset delivery) >/dev/null 2>&1
check "the lead is not told about its own change" '[ ! -f "$WORK/notices" ] && holds 2'

echo "== who may"
reset
export TEAM_ROLE=api
check "a worker is refused (77)" 'dies 77 cmd_policy_preset delivery && grep -q "reserved for the lead" "$WORK/die.out"'
check "and nothing is written" 'all_unset'
reset
check "preset_apply asks no identity" '(TEAM_ROLE=api; preset_apply delivery) && holds 2'

echo "== all or nothing"
for k in lead-rotation clocks stop-gate; do
  reset
  REJECT="$k"
  check "an invalid $k: delivery dies and names it" 'dies 1 preset_apply delivery && grep -q "$k" "$WORK/die.out"'
  check "an invalid $k: nothing written" 'all_unset && [ ! -f "$STATE_DIR/events.jsonl" ] && [ ! -f "$WORK/notices" ]'
done

echo "== a refusal by the authority check"
authority_policy_check() { [ "$1" != "${REFUSE:-}" ] || die "refused for the test" 78; }
reset
REFUSE=clocks
check "delivery dies (78) and names the key" 'dies 78 preset_apply delivery && grep -q "clocks" "$WORK/die.out"'
check "nothing written, no event, no notice" 'all_unset && [ ! -f "$STATE_DIR/events.jsonl" ] && [ ! -f "$WORK/notices" ]'
REFUSE=""
reset
eval "real_$(declare -f meta_put)"
meta_put() { printf '%s\n' "$#" >>"$WORK/puts"; real_meta_put "$@"; }
(preset_apply delivery) >/dev/null 2>&1
check "every key is written by one meta_put call" '[ "$(cat "$WORK/puts")" = 14 ] && holds 2'
eval "$(declare -f real_meta_put | /usr/bin/sed '1s/real_meta_put/meta_put/')"
unset -f authority_policy_check

echo "== beads"
reset
store_set_kind beads
check "delivery is refused and names the migration command" \
  'dies 1 preset_apply delivery && grep -q "teamctl store native" "$WORK/die.out"'
check "nothing written" 'all_unset'
(preset_apply classic) >/dev/null 2>&1
check "classic works on beads" 'all_unset && [ "$(events)" = 7 ]'

echo "== usage"
reset
check "an unknown name" 'dies 64 cmd_policy_preset turbo && grep -q "delivery|classic" "$WORK/die.out"'
check "no name" 'dies 64 cmd_policy_preset ""'
check "preset_apply with an unknown name" 'dies 64 preset_apply turbo'
check "nothing written" 'all_unset'

printf '\n%s passed, %s failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]

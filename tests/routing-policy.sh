#!/bin/bash
# Exercise classified routing with fake launchers, auth and local rollout data.
set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/wolfmux-routing.XXXXXX")"
trap '/bin/rm -rf "$WORK"' EXIT

export WOLFMUX_HOME="$REPO/config/wolfmux"
export WOLFMUX_BIN_DIR="$WORK/bin"
export WOLFMUX_DATA="$WORK/data"
export WOLFMUX_MODEL_POLICY=pinned
export CODEX_HOME="$WORK/codex"
unset WOLFMUX_FABLE_MODEL WOLFMUX_OPUS_MODEL WOLFMUX_SONNET_MODEL WOLFMUX_HAIKU_MODEL
export WOLFMUX_READER_MODEL=off
unset TEAM_ROLE WOLFMUX_IN_CHECK
PROJECT_STATE="$WORK/project"
mkdir -p "$WOLFMUX_BIN_DIR" "$CODEX_HOME" "$PROJECT_STATE"

. "$WOLFMUX_HOME/lib/provider-env.sh"
. "$WOLFMUX_HOME/lib/common.sh"
. "$WOLFMUX_HOME/lib/registry.sh"
. "$WOLFMUX_HOME/lib/policy.sh"
. "$WOLFMUX_HOME/lib/checks.sh"
. "$WOLFMUX_HOME/lib/routing.sh"

# Keep auth classification independent of machine load. The hung command
# tests below use the unchanged production budget and assert elapsed time.
production_auth_seconds="$ROUTING_AUTH_PROBE_SECONDS"
ROUTING_AUTH_PROBE_SECONDS=10

# Use genuine policy resolution and storage under synthetic caller identities.
actor=lead
human=no
caller_resolve() { CALLER_ROLE="$actor" CALLER_TEAM=main CALLER_NOT_HERE=""; }
caller_team() { printf '%s\n' main; }
operator_is_human() { OPERATOR_WHY='mock caller is an agent'; [ "$human" = yes ]; }
operator_confirm() { [ "$human" = yes ]; }
operator_in_check_run() { return 1; }
meta_get() {
  [ -f "$WORK/team.json" ] || return 1
  "$JQ_BIN" -r --arg key "$1" '.[$key] // empty' "$WORK/team.json"
}
meta_put() { "$JQ_BIN" -n --arg key "$1" --arg value "$2" '{($key): $value}' >"$WORK/team.json"; }
wolfmux_metered_on() { [ "${metered:-no}" = yes ]; }
wolfmux_resolve_claude() { printf '%s\n' "$WOLFMUX_BIN_DIR/claude-haiku"; }
wolfmux_resolve_codex() {
  [ -x "$WOLFMUX_BIN_DIR/codex" ] && printf '%s\n' "$WOLFMUX_BIN_DIR/codex"
}

keychain_home="$WORK/mock-keychain"
mkdir -p "$keychain_home/lib"
cat > "$keychain_home/lib/providers.sh" <<'SCRIPT'
wolfmux_provider_key_exists() {
  [ "$1" = deepseek ] || return 1
  if [ "${MOCK_PROVIDER_HANG:-0}" = 1 ]; then
    /bin/sleep 15 &
    wait
  fi
  case "${MOCK_PROVIDER_KEY:-yes}" in
    yes) return 0 ;;
    no) return 44 ;;
    *) return 1 ;;
  esac
}
SCRIPT
cat > "$WOLFMUX_BIN_DIR/codex" <<'SCRIPT'
#!/bin/bash
[ "$#" -eq 6 ] && [ "$5 $6" = "login status" ] || exit 2
[ -z "${OPENAI_API_KEY:-}${CODEX_API_KEY:-}${CODEX_ACCESS_TOKEN:-}" ] || exit 3
printf '%s\n' "${MOCK_CODEX_STATUS:-Logged in using ChatGPT}" >&2
if [ "${MOCK_CODEX_HANG:-0}" = 1 ]; then
  trap '' TERM
  /bin/sleep 15 &
  wait
fi
exit "${MOCK_CODEX_RC:-0}"
SCRIPT
cat > "$WOLFMUX_BIN_DIR/claude-haiku" <<'SCRIPT'
#!/bin/bash
[ "$*" = "auth status --json" ] || exit 2
printf '%s\n' "${MOCK_CLAUDE_STATUS:-}"
if [ "${MOCK_CLAUDE_HANG:-0}" = 1 ]; then
  /bin/sleep 15 &
  wait
fi
exit "${MOCK_CLAUDE_RC:-0}"
SCRIPT
chmod +x "$WOLFMUX_BIN_DIR/codex" "$WOLFMUX_BIN_DIR/claude-haiku"
for launcher in claude-fable claude-sonnet claude-opus claude-deepseek codex-astra; do
  ln -s claude-haiku "$WOLFMUX_BIN_DIR/$launcher"
done
export MOCK_CLAUDE_STATUS='{"loggedIn":true,"authMethod":"claude.ai"}'

expect_choice() {
  local expected="$1" actual
  shift
  actual="$(routing_choose "$@")"
  if [ "$actual" != "$expected" ]; then
    printf 'Expected %s, got %s for %s\n' "$expected" "$actual" "$*" >&2
    return 1
  fi
}
expect_status() {
  local expected="$1" status=0
  shift
  ("$@") >"$WORK/stdout" 2>"$WORK/stderr" || status=$?
  if [ "$status" != "$expected" ]; then
    printf 'Expected status %s, got %s for %s\n' "$expected" "$status" "$*" >&2
    cat "$WORK/stderr" >&2
    return 1
  fi
  if [ "$status" -ne 0 ]; then [ ! -s "$WORK/stdout" ]; fi
}

[ "$(routing_classes | paste -sd ' ' -)" = 'mechanical code review writing security reading design' ]
expect_status 1 routing_class_valid security-review
[ "$(policy_get model-routing)" = default ]
[ "$(policy_get model-guard)" = refuse ]
routing_table --json | "$JQ_BIN" -e '
  . == {
    mechanical: ["codex:gpt-6-luna", "haiku"],
    code: ["sol", "sonnet"], review: ["sol"], writing: ["codex:gpt-6.1-terra"],
    security: ["opus"], reading: ["codex:gpt-6-luna"], "security-review": ["opus"],
    "security-reviewed": ["sol", "opus"], design: []
  }' >/dev/null
routing_table | grep '^security-review .*opus' >/dev/null
expect_choice codex:gpt-6-luna mechanical
expect_choice sol code
expect_choice codex:gpt-6.1-terra writing
expect_status 64 routing_choose design
expect_choice codex:gpt-6.2-sol code gpt-6.2-sol
expect_status 64 routing_choose code sonnet
grep -q "'code' routes to 'sol'" "$WORK/stderr"
MOCK_CODEX_STATUS='Not logged in' expect_choice sonnet code sonnet
MOCK_CODEX_STATUS='unknown' MOCK_CLAUDE_STATUS='unknown' expect_status 64 routing_choose code
grep -q "could not verify local availability for 'code'; retry with explicit model 'sol'" "$WORK/stderr"
expect_status 64 routing_choose code haiku
expect_status 64 routing_choose code haiku $' \t\n'
expect_choice haiku code haiku 'bulk fixture conversion'
expect_status 64 routing_choose unavailable sol
expect_status 64 routing_choose ''
expect_choice astra '' astra

policy_set model-guard warn
expect_status 0 routing_choose code haiku
[ "$(cat "$WORK/stdout")" = haiku ]
grep -q 'warning:' "$WORK/stderr"
policy_set model-guard off
expect_choice haiku code haiku
expect_choice sol code
expect_status 64 routing_choose code deepseek 'cheaper'
expect_status 64 routing_choose mechanical deepseek 'requested with no owner opt-in'
WOLFMUX_HOME="$keychain_home" metered=yes expect_choice deepseek mechanical deepseek 'owner opted in'
WOLFMUX_HOME="$keychain_home" MOCK_PROVIDER_KEY=no metered=yes \
  expect_status 64 routing_choose mechanical deepseek 'missing local key'
WOLFMUX_HOME="$keychain_home" MOCK_PROVIDER_KEY=unknown metered=yes \
  expect_status 0 routing_choose mechanical deepseek 'owner opted in'
grep -q 'could not verify local sign-in' "$WORK/stderr"

expect_choice opus security
expect_choice opus security-review
expect_choice claude:claude-opus-5-5 security-review claude-opus-5-5 'local pin'
expect_status 64 routing_choose review astra 'detailed review'
expect_status 64 routing_choose code codex:gpt-6.2-astra 'agent wants Astra'
expect_status 64 routing_choose code gpt-6.2-astra 'unprefixed raw ID'
expect_status 64 routing_choose code codex:gpt-6.1-sol 'old Sol'
expect_status 64 routing_choose review 'claude:claude-fable-5-2[1m]' 'agent wants Fable'
expect_status 64 routing_choose review 'claude:fable[1m]' 'alias pin'
expect_status 64 routing_choose security sol 'unreviewed'
expect_status 64 routing_choose security-review sol 'review path' security-reviewed
expect_status 64 routing_choose security-review sonnet 'ordinary reviewer'
expect_choice sol security sol '' security-reviewed
expect_choice sol security '' '' security-reviewed
MOCK_CODEX_STATUS='Not logged in' expect_choice opus security '' '' security-reviewed
WOLFMUX_OPUS_MODEL=claude-fable-5-2 expect_status 64 routing_choose security opus
WOLFMUX_HAIKU_MODEL=claude-fable-5-2 expect_status 64 routing_choose mechanical haiku

override='mechanical=haiku,luna;code=sonnet,sol;security=sol,opus'
expect_status 77 policy_set model-routing "$override"
[ ! -e "$PROJECT_STATE/policy.json" ]
actor=''
expect_status 77 policy_set model-routing "$override"
human=yes
policy_set model-routing "$override"
[ "$(project_policy_get policy_model_routing)" = "$override" ]
expect_choice haiku mechanical
expect_choice sonnet code
expect_choice opus security
expect_choice sol security '' '' security-reviewed
expect_choice astra code astra 'human requested Astra'
expect_choice claude:claude-fable-5-2 writing claude-fable-5-2 'human requested Fable'
expect_status 64 routing_choose security-review astra 'human requested Astra'
saved_routing="$(policy_get model-routing)"
policy_set model-routing "$saved_routing;design=astra"
routing_design_astra_enabled
(TEAM=main actor=lead human=no; expect_choice astra design '' '' '' '' staffing)
(TEAM=main actor=lead human=no; expect_status 64 routing_choose design astra 'explicit')
(TEAM=main actor=lead human=no; expect_status 64 routing_choose design)
(TEAM=other actor=lead human=no; expect_status 64 routing_choose design '' '' '' '' staffing)
expect_choice astra design astra 'human requested Astra explicitly'
policy_set model-routing "$saved_routing;design=astra,sonnet"
(TEAM=main actor=lead human=no; MOCK_CODEX_STATUS='Not logged in' expect_choice sonnet design '' '' '' '' staffing)
policy_set model-routing "$saved_routing;design=sonnet,astra"
(TEAM=main actor=lead human=no; expect_choice sonnet design '' '' '' '' staffing)
expect_choice sonnet code
policy_set model-routing "$saved_routing"
[ "$(policy_get model-routing)" = "$override" ]
expect_status 1 routing_design_astra_enabled
expect_status 1 routing_policy_valid 'design=codex:gpt-6.2-astra'
expect_status 1 routing_policy_valid 'design=codex:gpt-6.3-astra'
expect_status 1 routing_policy_valid 'design=astra;design=sonnet'
(WOLFMUX_IN_CHECK=1 expect_status 77 policy_set model-routing default)
(unset -f operator_is_human; expect_status 77 policy_set model-routing default)
for invalid in 'review=' 'review=sol,' 'review=,sol' 'review=sol,,sonnet'   'review=sol;' ';review=sol' 'review=sol;;writing=terra' 'review=sol;review=sonnet'   'review=sol,codex:gpt-6.2-sol' 'review' 'other=sol' 'security-review=opus' 'security=luna'   'review=astra' 'review=claude:fable' 'review=deepseek' 'review=nonexistent'; do
  expect_status 1 routing_policy_valid "$invalid"
done
policy_set model-routing default
[ "$(policy_get model-routing)" = default ]
project_policy_put policy_model_routing 'code=unknown'
[ "$(policy_get model-routing)" = default ]
meta_put policy_model_guard 'invalid'
[ "$(policy_get model-guard)" = refuse ]
WOLFMUX_READER_MODEL=haiku expect_choice haiku reading
WOLFMUX_READER_MODEL=fable expect_choice codex:gpt-6-luna reading

# An automatic unchanged relaunch validates only the hard restrictions.
(
  actor=lead
  human=no
  policy_get() { exit 99; }
  _routing_model_available() { exit 99; }
  expect_status 0 routing_relaunch_check code sonnet
  [ "$(cat "$WORK/stdout")" = sonnet ]
  expect_status 0 routing_relaunch_check security opus
  expect_status 64 routing_relaunch_check security sol
  expect_status 0 routing_relaunch_check security sol security-reviewed
  expect_status 64 routing_relaunch_check security-review sol security-reviewed
  expect_status 64 routing_relaunch_check code codex:gpt-6.2-astra
  expect_status 0 routing_relaunch_check code gpt-6.2-astra '' premium-authorized
  [ "$(cat "$WORK/stdout")" = codex:gpt-6.2-astra ]
  expect_status 64 routing_relaunch_check security astra '' premium-authorized
  expect_status 64 routing_relaunch_check code deepseek
  metered=yes expect_status 0 routing_relaunch_check mechanical deepseek
  expect_status 64 routing_relaunch_check mechanical deepseek
  expect_status 64 routing_relaunch_check '' deepseek
  metered=yes expect_status 0 routing_relaunch_check '' deepseek
  expect_status 0 routing_relaunch_check '' astra
  expect_status 64 routing_relaunch_check '' unavailable
)

# Assignment does not run a second auth probe for the proven running model.
(
  _routing_model_available() {
    case "$1" in
      sonnet) : >"$WORK/running-model-probed"; return 2 ;;
      sol) return "${sol_status:-0}" ;;
      *) return 1 ;;
    esac
  }
  expect_status 64 routing_choose code sonnet '' '' running
  expect_choice sonnet code sonnet 'existing lane' '' running
  sol_status=2 expect_choice sonnet code sonnet '' '' running
  sol_status=0 expect_choice codex:gpt-6.2-sol code gpt-6.2-sol '' '' running
  expect_status 64 routing_choose code haiku '' '' running
  expect_choice haiku code haiku 'existing lane' '' running
  [ ! -e "$WORK/running-model-probed" ]
)

# When GPT is missing or its local sign-in fails, look at the next ladder entry.
mv "$WOLFMUX_BIN_DIR/codex" "$WOLFMUX_BIN_DIR/codex.off"
expect_status 1 routing_gpt_available
expect_choice sonnet code
expect_status 64 routing_choose code sol 'missing executable'
mv "$WOLFMUX_BIN_DIR/codex.off" "$WOLFMUX_BIN_DIR/codex"
(
  # Even a signed-in CLI cannot route GPT when none of its launchers exist.
  export WOLFMUX_LAUNCHER_SOL="$WORK/missing" WOLFMUX_LAUNCHER_ASTRA="$WORK/missing"
  export WOLFMUX_LAUNCHER_CODEX="$WORK/missing"
  wolfmux_resolve_codex() { printf 'sign-in probe should have been skipped\n' >&2; return 1; }
  expect_status 1 routing_gpt_available
  [ ! -s "$WORK/stderr" ]
)
OPENAI_API_KEY=fake CODEX_API_KEY=fake CODEX_ACCESS_TOKEN=fake expect_status 0 routing_gpt_available
[ ! -s "$WORK/stdout" ] && [ ! -s "$WORK/stderr" ]
MOCK_CODEX_STATUS='Logged in using an API key (fake-secret)' expect_status 1 routing_gpt_available
[ ! -s "$WORK/stderr" ]
MOCK_CODEX_RC=1 expect_status 2 routing_gpt_available
MOCK_CODEX_STATUS='configuration could not be read' MOCK_CODEX_RC=1 expect_status 2 routing_gpt_available
MOCK_CODEX_STATUS='Not logged in' MOCK_CODEX_RC=1 expect_status 1 routing_gpt_available
MOCK_CODEX_STATUS='API key configured - fake-secret' MOCK_CODEX_RC=1 \
  expect_status 64 routing_choose code sol 'explicit'
[[ "$(cat "$WORK/stdout" "$WORK/stderr")" != *fake-secret* ]]
MOCK_CODEX_STATUS='Not logged in' expect_choice haiku mechanical
MOCK_CODEX_STATUS='Not logged in' expect_status 64 routing_choose writing
MOCK_CLAUDE_STATUS='{"loggedIn":true,"authMethod":"apiKey"}' expect_status 64 routing_choose security
MOCK_CLAUDE_STATUS='{"loggedIn":false,"authMethod":"none"}' MOCK_CLAUDE_RC=1 \
  expect_status 64 routing_choose security opus 'explicit'
MOCK_CLAUDE_STATUS='{"loggedIn":true,"authMethod":"api_key"}' MOCK_CLAUDE_RC=1 \
  expect_status 64 routing_choose security opus 'explicit'
MOCK_CLAUDE_STATUS='{unreadable auth from fake-secret' MOCK_CLAUDE_RC=1 \
  expect_status 0 routing_choose security opus 'explicit'
[ "$(cat "$WORK/stdout")" = opus ]
grep -q 'could not verify local sign-in' "$WORK/stderr"
[[ "$(cat "$WORK/stdout" "$WORK/stderr")" != *fake-secret* ]]
MOCK_CLAUDE_STATUS='{"loggedIn":true}' expect_status 0 routing_choose security opus
grep -q 'could not verify local sign-in' "$WORK/stderr"
MOCK_CLAUDE_STATUS='{"loggedIn":true}' expect_status 64 routing_choose security
MOCK_CODEX_RC=1 expect_status 64 routing_choose code sol
MOCK_CODEX_RC=1 expect_status 0 routing_choose code sol 'explicit'
grep -q 'could not verify local sign-in' "$WORK/stderr"
probe_start=$SECONDS
ROUTING_AUTH_PROBE_SECONDS="$production_auth_seconds" MOCK_CODEX_HANG=1 expect_status 0 routing_choose code
[ "$((SECONDS - probe_start))" -lt 10 ]
[ "$(cat "$WORK/stdout")" = sonnet ]
[ ! -s "$WORK/stderr" ]
probe_start=$SECONDS
ROUTING_AUTH_PROBE_SECONDS="$production_auth_seconds" MOCK_CLAUDE_HANG=1 expect_status 64 routing_choose security
[ "$((SECONDS - probe_start))" -lt 10 ]
probe_start=$SECONDS
ROUTING_AUTH_PROBE_SECONDS="$production_auth_seconds" MOCK_CLAUDE_HANG=1 \
  expect_status 0 routing_choose security opus 'explicit'
[ "$((SECONDS - probe_start))" -lt 10 ]
[ "$(cat "$WORK/stdout")" = opus ]
grep -q 'could not verify local sign-in' "$WORK/stderr"

probe_start=$SECONDS
ROUTING_AUTH_PROBE_SECONDS="$production_auth_seconds" WOLFMUX_HOME="$keychain_home" MOCK_PROVIDER_HANG=1 \
  expect_status 124 _routing_provider_key_available deepseek
[ "$((SECONDS - probe_start))" -lt 10 ]
[ ! -s "$WORK/stderr" ]

# Only the latest attributable, structured Codex usage window with a future
# reset counts. No real account, credentials or model request is used.
now="$(date +%s)"
day="$(date +%Y/%m/%d)"
session_dir="$CODEX_HOME/sessions/$day"
mkdir -p "$session_dir"
session="$session_dir/rollout-test.jsonl"
auth_fixture="$CODEX_HOME/auth.json"
touch -t 200001010000 "$auth_fixture"
session_meta() { printf '{"type":"session_meta","payload":{"model_provider":"%s"}}\n' "$1" >"$session"; }
rate_event() {
  local used="$1" reset="$2" at="$3" bucket="${4:-codex}" window="${5:-primary}"
  "$JQ_BIN" -cn --arg bucket "$bucket" --arg window "$window" --argjson used "$used" \
    --argjson reset "$reset" --argjson at "$at" '
    {timestamp: (($at | todateiso8601) | sub("Z$"; ".123Z")), type: "event_msg",
      payload: {type: "token_count", rate_limits: {
        limit_id: $bucket, ($window): {used_percent: $used, resets_at: $reset}
      }}}' >>"$session"
}
session_meta openai
rate_event 100 "$((now + 3600))" "$((now - 60))"
expect_status 1 routing_gpt_available
expect_choice sonnet code
expect_status 64 routing_choose code sol 'currently exhausted'
rate_event 80 "$((now + 3600))" "$((now - 30))"
expect_status 0 routing_gpt_available
rate_event 100 "$((now + 3600))" "$((now - 20))" unrelated-model
expect_status 0 routing_gpt_available
rate_event 100 "$((now + 3600))" "$((now - 10))" codex secondary
expect_status 1 routing_gpt_available

session_meta openai
rate_event 100 "$((now - 1))" "$((now - 60))"
expect_status 0 routing_gpt_available
rate_event 100 null "$((now - 50))"
expect_status 0 routing_gpt_available
rate_event 100 "$((now + 3600))" "$((now + 3600))"
expect_status 0 routing_gpt_available
printf '%s\n' '{"type":"message","text":"rate limit reached"}' 'bad json' >>"$session"
expect_status 0 routing_gpt_available

session_meta api_proxy
rate_event 100 "$((now + 3600))" "$((now - 60))"
expect_status 0 routing_gpt_available
session_meta openai
rate_event 100 "$((now + 3600))" "$((now - 60))"
touch "$auth_fixture"
expect_status 0 routing_gpt_available
rm "$auth_fixture"
expect_status 0 routing_gpt_available

# Claude only treats structured, current usage-limit errors in this team's
# subscription transcripts as quota evidence. Global and per-model windows
# are intentionally tested with different target models.
STATE_DIR="$WORK/team"
mkdir -p "$STATE_DIR/agents"
sid=00000000-1111-2222-3333-444444444444
sid2=00000000-1111-2222-3333-555555555555
claude_transcript="$WORK/$sid.jsonl"
valid_session_id() { [ "$1" = "$sid" ] || [ "$1" = "$sid2" ]; }
session_transcript() { valid_session_id "$1" && printf '%s/%s.jsonl\n' "$WORK" "$1"; }
agent_record() {
  "$JQ_BIN" -cn --arg sid "${3:-$sid}" --arg wd "$WORK" --arg billing "$1" --argjson at "$2" '
    {family: "claude", billing: $billing, session_id: $sid, workdir: $wd, model_at: ($at | todateiso8601)}
  ' >"$STATE_DIR/agents/${4:-w1}.json"
}
quota_event() {
  "$JQ_BIN" -cn --arg rate "$1" --argjson reset "$2" --argjson at "$3" '
    {type: "assistant", timestamp: ($at | todateiso8601), isApiErrorMessage: true, error: "rate_limit",
      quotaLimits: {status: "rejected", rateLimitType: $rate, resetsAt: $reset}}
  ' >"$claude_transcript"
}
response_event() {
  "$JQ_BIN" -cn --arg model "$1" --argjson at "$2" '
    {type: "assistant", timestamp: ($at | todateiso8601),
      message: {model: $model, usage: {output_tokens: 10}}}
  ' >>"${3:-$claude_transcript}"
}
agent_record subscription "$((now - 90))"
quota_event five_hour "$((now + 3600))" "$((now - 60))"
MOCK_CODEX_STATUS='Not logged in' expect_status 64 routing_choose mechanical
expect_status 64 routing_choose security opus 'currently exhausted'
response_event claude-opus-5-5 "$((now - 30))"
expect_choice opus security
quota_event seven_day_sonnet "$((now + 3600))" "$((now - 60))"
MOCK_CODEX_STATUS='Not logged in' expect_status 64 routing_choose code
MOCK_CODEX_STATUS='Not logged in' expect_choice haiku mechanical
expect_choice opus security
quota_event seven_day_opus "$((now + 3600))" "$((now - 60))"
expect_status 64 routing_choose security-review
response_event claude-sonnet-5-5 "$((now - 30))"
expect_status 64 routing_choose security-review
MOCK_CODEX_STATUS='Not logged in' expect_choice sonnet code
quota_event five_hour "$((now - 1))" "$((now - 60))"
MOCK_CODEX_STATUS='Not logged in' expect_choice haiku mechanical
quota_event overage "$((now + 3600))" "$((now - 60))"
expect_choice opus security
quota_event seven_day "$((now + 3600))" "$((now - 120))"
expect_choice opus security
quota_event five_hour "$((now + 3600))" "$((now - 60))"
agent_record plan "$((now - 90))"
expect_choice opus security
agent_record subscription "$((now - 90))"
printf '%s\n' '{"type":"assistant","isApiErrorMessage":true,"error":"rate_limit","message":{"content":[{"text":"limit resets tomorrow"}]}}' >"$claude_transcript"
expect_choice opus security

agent_record subscription "$((now - 90))" "$sid2" w2
quota_event five_hour "$((now + 3600))" "$((now - 60))"
response_event claude-opus-5-5 "$((now - 80))" "$WORK/$sid2.jsonl"
expect_status 64 routing_choose security
response_event claude-opus-5-5 "$((now - 30))" "$WORK/$sid2.jsonl"
expect_choice opus security
quota_event seven_day_opus "$((now + 3600))" "$((now - 60))"
expect_choice opus security
quota_event seven_day_sonnet "$((now + 3600))" "$((now - 60))"
MOCK_CODEX_STATUS='Not logged in' expect_status 64 routing_choose code

printf '%s\n' 'routing policy, security and local availability checks passed'

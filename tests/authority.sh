#!/bin/bash
# tests/authority.sh — lib/authority.sh (release 3, task D). Standalone.
# Until the integrator applies the policy.sh and agents.sh hook points, this test applies them
# to its own copies of the functions (only when they are missing), so it runs unchanged after.
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/wm-au.XXXXXX")"
export WOLFMUX_HOME="$REPO/config/wolfmux"
export WOLFMUX_DATA="$WORK/data"
export WOLFMUX_PROVIDERS=""
unset WOLFMUX_ROOT TEAM_ROLE BEADS_ACTOR BEADS_DIR WOLFMUX_IDENTITY WOLFMUX_TEAM WOLFMUX_TEAM_ARG WOLFMUX_STORE WOLFMUX_SQLITE_BIN TMUX TMUX_PANE WOLFMUX_NOTIFY WOLFMUX_AUTONOMY WOLFMUX_CLOCKS

for module in provider-env common registry tmuxctl worktree beads policy approvals agents store memory ledger authority; do
  # shellcheck source=/dev/null
  . "$WOLFMUX_HOME/lib/$module.sh"
done
# the real clock library when it is there (task A); otherwise the stub below
# shellcheck source=/dev/null
[ ! -r "$WOLFMUX_HOME/lib/clock.sh" ] || . "$WOLFMUX_HOME/lib/clock.sh"
# With no TEAM_ROLE this suite plays the human. Once a loop policy is on, "no role" must prove it
# is the human (t53 #10, operator_is_human of lib/operator.sh, not loaded here); held at "human".
operator_is_human() { return 0; }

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
trap '/bin/rm -rf "$WORK"' EXIT

# --- stubs and hook points ------------------------------------------------------
# No tmux here: the caller is whoever TEAM_ROLE says, with no pane to prove it. INHERITED=1 makes
# the claim fail the pane proof, as a background chat that inherited an agent's environment does.
INHERITED=0
caller_resolve() {
  CALLER_RESOLVED=1 CALLER_ROLE="${TEAM_ROLE:-}" CALLER_TEAM="${CALLER_TEAM_CLAIM:-$WOLFMUX_DEFAULT_TEAM}" CALLER_NOT_HERE=""
  if [ "$INHERITED" = 1 ] && [ -n "$CALLER_ROLE" ]; then CALLER_NOT_HERE="not its pane"; fi
}
identity_refused_log() { :; }
notify_lead() { :; }

if ! declare -F clock_enabled >/dev/null; then
  clock_enabled() { [ "$(meta_get policy_clocks 2>/dev/null)" = on ] && [ "$(store_kind)" = native ]; }
fi

# lib/policy.sh hook points (plan, "Hook points"), applied here only while they are missing
if ! policy_valid clocks on 2>/dev/null; then
  POLICY_KEYS="$POLICY_KEYS clocks autonomy"
  eval "$(declare -f policy_valid | sed '1s/^policy_valid/_au_orig_policy_valid/')"
  policy_valid() {
    case "$1:$2" in clocks:off | clocks:on | autonomy:ask | autonomy:proceed) return 0 ;; esac
    _au_orig_policy_valid "$@"
  }
  eval "$(declare -f policy_choices | sed '1s/^policy_choices/_au_orig_policy_choices/')"
  policy_choices() {
    case "$1" in clocks) printf 'off|on\n' ;; autonomy) printf 'ask|proceed\n' ;; *) _au_orig_policy_choices "$@" ;; esac
  }
fi
if ! declare -f policy_set | grep -q authority_policy_check; then
  eval "$(declare -f policy_set | sed '1s/^policy_set/_au_orig_policy_set/')"
  policy_set() {
    policy_valid "$1" "$2" || die_usage "$1 must be one of: $(policy_choices "$1")"
    if declare -F authority_policy_check >/dev/null; then authority_policy_check "$1" "$2"; elif [ "$1" = autonomy ] || [ "$1" = clocks ]; then die "teamctl policy $1 is unavailable" 78; fi
    _au_orig_policy_set "$@"
  }
fi
# lib/agents.sh hook point: before the lead's memory block, after the protocol file
HOOKED_PROMPT=0
if ! declare -f build_role_prompt | grep -q authority_protocol; then
  HOOKED_PROMPT=1
  eval "$(declare -f build_role_prompt | sed '1s/^build_role_prompt/_au_hooked_prompt/' \
    | awk '/memdir="\$\(memory_lead_dir/ && !d { print "    if declare -F authority_protocol >/dev/null; then authority_protocol \"$kind\"; fi;"; d=1 } { print }')"
fi
prompt_with_hook() { if [ "$HOOKED_PROMPT" = 1 ]; then _au_hooked_prompt "$@"; else build_role_prompt "$@"; fi; }
# the prompt as release 3 found it: the same function with the authority library absent
prompt_before() { (unset -f authority_protocol && build_role_prompt "$@"); }

dir="$WORK/repo"
/bin/mkdir -p "$dir"
(cd "$dir" && "$GIT_BIN" init -q -b main && echo hi >README.md && "$GIT_BIN" add -A \
  && "$GIT_BIN" -c user.name=t -c user.email=t@example.invalid commit -qm i) >/dev/null
cd "$dir" || exit 1
require_tools
load_project
store_set_kind native
ensure_state_dirs
"$JQ_BIN" -nc --arg w "$dir" '{role:"lead",kind:"lead",label:"Opus",workdir:$w,permissions:"skip"}' | reg_put lead
"$JQ_BIN" -nc --arg w "$dir" '{role:"api",kind:"worker",label:"Sonnet",workdir:$w,branch:"ai/api",base_ref:"main",base_commit:"0123456789abcdef",permissions:"skip"}' | reg_put api

as() { # <role or empty> <command...> — in a subshell, as that caller; prints the exit status last
  local who="$1"
  shift
  (
    CALLER_RESOLVED=""
    if [ -n "$who" ]; then export TEAM_ROLE="$who"; else unset TEAM_ROLE; fi
    "$@"
  ) >"$WORK/out" 2>&1
  printf '%s\n' "$?"
}
meta() { meta_get "policy_$1" 2>/dev/null || true; }
proto() { authority_protocol "$1" 2>&1; }
count() { printf '%s\n' "$1" | grep -cF -- "$2"; }

ASK_RE='Answer an ask by replying to its message id with `teamctl send <asker> "Answer" "<answer>" --re <message-id>`.'
PROCEED='For reversible choices inside the task'"'"'s authority, proceed under the act tier.'
FOLLOW="Follow the project's existing instructions about when to ask."

echo "== an old team: no new keys"
check "worker: nothing printed" '[ -z "$(proto worker)" ]'
check "lead: nothing printed" '[ -z "$(proto lead)" ]'
check "lead prompt: same bytes as before" '[ "$(prompt_with_hook lead | cksum)" = "$(prompt_before lead | cksum)" ]'
check "worker prompt: same bytes as before" '[ "$(prompt_with_hook api | cksum)" = "$(prompt_before api | cksum)" ]'
check "listing: clocks off, autonomy ask" 'authority_policy_text | grep -q "clocks *off" && authority_policy_text | grep -q "autonomy *ask"'
check "other keys pass the check silently" '[ -z "$(authority_policy_check worker-spawn on 2>&1)" ]'
perm_lead="$(effective_permissions lead claude)"
perm_worker="$(effective_permissions worker claude)"

echo "== autonomy is the human's"
meta_put policy_autonomy bogus
check "invalid stored autonomy reads ask" '[ "$(authority_autonomy)" = ask ] && [ -z "$(proto worker)" ]'
meta_put policy_autonomy ""
check "environment cannot turn it on" '[ "$(WOLFMUX_AUTONOMY=proceed authority_autonomy)" = ask ]'
for who in lead api; do
  for v in ask proceed; do
    check "policy_set autonomy $v as $who: 77" '[ "$(as $who policy_set autonomy $v)" = 77 ]'
    check "teamctl policy autonomy $v as $who: 77" '[ "$(as $who cmd_policy autonomy $v)" = 77 ]'
  done
done
check "the refusal names the human" 'as lead cmd_policy autonomy proceed >/dev/null; grep -q "machine owner" "$WORK/out"'
check "lead naming its own team with --team: 77" '[ "$(WOLFMUX_TEAM_ARG=$WOLFMUX_DEFAULT_TEAM as lead cmd_policy autonomy proceed)" = 77 ]'
check "a lead claiming another team: 77" '[ "$(CALLER_TEAM_CLAIM=other as lead policy_set autonomy proceed)" = 77 ]'
INHERITED=1
check "inherited agent identity: 77" '[ "$(as lead policy_set autonomy ask)" = 77 ]'
INHERITED=0
check "no refusal wrote anything" '[ -z "$(meta autonomy)" ]'
check "the human sets proceed" '[ "$(as "" cmd_policy autonomy proceed)" = 0 ] && [ "$(meta autonomy)" = proceed ]'
check "the human sets ask" '[ "$(as "" cmd_policy autonomy ask)" = 0 ] && [ "$(meta autonomy)" = ask ]'
check "an unknown value: 64, nothing written" '[ "$(as "" cmd_policy autonomy maybe)" = 64 ] && [ "$(meta autonomy)" = ask ]'

echo "== clocks"
check "a worker may not: 77" '[ "$(as api cmd_policy clocks on)" = 77 ] && [ -z "$(meta clocks)" ]'
check "own-team lead on native: on" '[ "$(as lead cmd_policy clocks on)" = 0 ] && [ "$(meta clocks)" = on ]'
check "the human on native: off" '[ "$(as "" cmd_policy clocks off)" = 0 ] && [ "$(meta clocks)" = off ]'
store_set_kind beads
check "beads, clocks on: 78" '[ "$(as "" cmd_policy clocks on)" = 78 ] && [ "$(meta clocks)" = off ]'
check "beads refusal names the migration" 'grep -qF "teamctl store native --migrate" "$WORK/out"'
check "beads, clocks off is allowed" '[ "$(as "" policy_set clocks off)" = 0 ]'
check "beads, autonomy proceed is allowed" '[ "$(as "" policy_set autonomy proceed)" = 0 ]'
meta_put policy_autonomy ask
store_set_kind native

echo "== only autonomy on"
meta_put policy_clocks off policy_autonomy proceed
for k in worker lead; do
  t="$(proto $k)"
  check "$k: the act exception" '[ "$(count "$t" "$PROCEED")" = 1 ] && printf "%s" "$t" | grep -q "A project rule naming a specific action, permission checks and the human tier still apply."'
  check "$k: what each tier covers" 'printf "%s" "$t" | grep -q "^| \`act\` | Read the project" && printf "%s" "$t" | grep -q "^| \`propose\` | Changes outside" && printf "%s" "$t" | grep -q "^| \`human\` | Production"'
  check "$k: no ask instructions" '! printf "%s" "$t" | grep -q "teamctl ask" && ! printf "%s" "$t" | grep -q -- "--re" && ! printf "%s" "$t" | grep -qF "$FOLLOW" && ! printf "%s" "$t" | grep -q "What to do"'
done

echo "== only clocks on"
meta_put policy_clocks on policy_autonomy ask
w="$(proto worker)"
l="$(proto lead)"
for k in w l; do
  eval "t=\$$k"
  check "$k: all three tier rows" '[ "$(printf "%s\n" "$t" | grep -c "^| \`\(act\|propose\|human\)\` |")" = 3 ]'
  check "$k: exact --re reply guidance" '[ "$(count "$t" "$ASK_RE")" = 1 ]'
  check "$k: propose asks with a default and a time" 'printf "%s" "$t" | grep -q "Ask one level up with \`teamctl ask\`, a default and a time limit. Link the task with \`--task\`."'
  check "$k: follow the project on when to ask" '[ "$(count "$t" "$FOLLOW")" = 1 ] && ! printf "%s" "$t" | grep -qF "$PROCEED"'
done
check "worker records with note, not decide" 'printf "%s" "$w" | grep -q "teamctl note" && ! printf "%s" "$w" | grep -q "teamctl decide"'
check "lead records with decide, not note" 'printf "%s" "$l" | grep -q "teamctl decide" && ! printf "%s" "$l" | grep -q "teamctl note"'
check "worker sends human questions to its lead" 'printf "%s" "$w" | grep -q "your own lead" && ! printf "%s" "$l" | grep -q "your own lead"'
check "lead relays in the no-default form" 'printf "%s" "$l" | grep -q "relay" && printf "%s" "$l" | grep -q "without a default"'
check "worker and lead texts differ" '[ "$w" != "$l" ]'

echo "== both on"
meta_put policy_clocks on policy_autonomy proceed
for k in worker lead; do
  t="$(proto $k)"
  check "$k: one copy of each paragraph" '[ "$(count "$t" "$ASK_RE")" = 1 ] && [ "$(count "$t" "$PROCEED")" = 1 ] && [ "$(count "$t" "| Tier |")" = 1 ] && [ "$(count "$t" "## Authority")" = 1 ]'
  check "$k: no follow-the-project sentence" '! printf "%s" "$t" | grep -qF "$FOLLOW"'
done
check "lead prompt carries it once, before memory" '[ "$(prompt_with_hook lead | grep -cF "$PROCEED")" = 1 ]'
check "worker prompt carries it once" '[ "$(prompt_with_hook api | grep -cF "$ASK_RE")" = 1 ]'
check "the prompt keeps the protocol file before it" 'prompt_with_hook api | awk "/^## Authority/{a=NR} /^# Wolfmux protocol/{p=NR} END{exit !(p && a > p)}"'
check "no permission flag changed" '[ "$(effective_permissions lead claude)" = "$perm_lead" ] && [ "$(effective_permissions worker claude)" = "$perm_worker" ]'
check "listing: clocks on, autonomy proceed" 'authority_policy_text | grep -q "clocks *on" && authority_policy_text | grep -q "autonomy *proceed"'

echo "== clocks on, but the store is beads"
store_set_kind beads
check "no clock text on beads" '[ "$(count "$(proto worker)" "$ASK_RE")" = 0 ] && [ "$(count "$(proto worker)" "$PROCEED")" = 1 ]'
store_set_kind native

printf '\n%d passed, %d failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]

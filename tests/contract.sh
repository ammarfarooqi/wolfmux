#!/bin/bash
# tests/contract.sh — lib/contract.sh (release 2, task A). Standalone.
# The schema 3 store functions are stubbed only while lib/store.sh does not have them.
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/wm-ct.XXXXXX")"
export WOLFMUX_HOME="$REPO/config/wolfmux"
export WOLFMUX_DATA="$WORK/data"
export WOLFMUX_PROVIDERS=""
unset WOLFMUX_ROOT TEAM_ROLE BEADS_ACTOR BEADS_DIR WOLFMUX_IDENTITY WOLFMUX_TEAM WOLFMUX_TEAM_ARG WOLFMUX_STORE WOLFMUX_SQLITE_BIN TMUX TMUX_PANE WOLFMUX_NOTIFY

for module in provider-env common registry tmuxctl worktree beads policy approvals agents store contract; do
  # shellcheck source=/dev/null
  . "$WOLFMUX_HOME/lib/$module.sh"
done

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

# --- stubs --------------------------------------------------------------------
TC=off
policy_get() {
  case "$1" in
    task-contract) printf '%s\n' "$TC" ;;
    *) printf 'off\n' ;;
  esac
}

# No tmux here: the caller is whoever TEAM_ROLE says, with no pane to prove it.
caller_resolve() { CALLER_RESOLVED=1 CALLER_ROLE="${TEAM_ROLE:-}" CALLER_TEAM="$WOLFMUX_DEFAULT_TEAM" CALLER_NOT_HERE=""; }

STUB=0
if ! declare -F store_task_contract_set >/dev/null; then
  STUB=1
  _stub_file() { printf '%s/stub-%s.json\n' "$WORK" "$1"; }
  _stub_default='{"done_when":[],"checks":[],"evidence":"","authority":"act","review_within":null,"rounds_max":3,"rounds":0,"budget_tokens":null,"parent":"","contract_by":"","contract_at":""}'
  store_task_contract_json() {
    store_item_json "$1" >/dev/null 2>&1 || return 1
    if [ -f "$(_stub_file "$1")" ]; then /bin/cat "$(_stub_file "$1")"; else printf '%s\n' "$_stub_default"; fi
  }
  store_task_contract_set() { # <id> <actor> <json>
    local item cur
    item="$(store_item_json "$1" 2>/dev/null)" || return 1
    [ "$(printf '%s' "$item" | "$JQ_BIN" -r .assignee)" != "$2" ] || return 4
    case "$(printf '%s' "$item" | "$JQ_BIN" -r .status)" in review | closed) return 5 ;; esac
    cur="$(store_task_contract_json "$1")" || return 1
    printf '%s' "$cur" | "$JQ_BIN" -c --argjson n "$3" --arg by "$2" '. + $n + {contract_by:$by,contract_at:"2026-12-05T00:00:00Z"}' >"$(_stub_file "$1").tmp" || return 2
    /bin/mv "$(_stub_file "$1").tmp" "$(_stub_file "$1")"
  }
fi

dir="$WORK/repo"
/bin/mkdir -p "$dir"
(cd "$dir" && "$GIT_BIN" init -q -b main && echo hi >README.md && "$GIT_BIN" add -A \
  && "$GIT_BIN" -c user.name=t -c user.email=t@example.invalid commit -qm i) >/dev/null
cd "$dir" || exit 1
require_tools
load_project
store_set_kind native
store_native_ensure

new_task() { store_task_create lead api 2 "t" "b"; }
parse_all() { # <contract options...>
  contract_reset
  while [ "$#" -gt 0 ]; do
    contract_parse_opt "$@" || return 1
    shift "$CONTRACT_SHIFT"
  done
}
field() { contract_json "$1" | "$JQ_BIN" -r "$2"; }
lines() { printf '%s' "$1" | grep -c .; }

echo "== off"
TC=off
check "contract_on is false when off" '! contract_on'
contract_reset
out="$(contract_precheck api lead 2>&1)"
rc=$?
check "off, nothing collected: precheck silent, 0" '[ $rc -eq 0 ] && [ -z "$out" ]'
tid="$(new_task)"
before="$(contract_json "$tid")"
out="$(contract_save "$tid" lead 2>&1)"
rc=$?
check "nothing collected: save silent and writes nothing" '[ $rc -eq 0 ] && [ -z "$out" ] && [ "$(contract_json "$tid")" = "$before" ]'
parse_all --done x
out="$( (contract_precheck api lead) 2>&1)"
rc=$?
check "off with --done: precheck dies and names the policy" '[ $rc -ne 0 ] && printf %s "$out" | grep -q "task-contract"'
check "contract_parse_opt returns 1 for another word" '! contract_parse_opt -d x && ! contract_parse_opt api'
contract_reset

echo "== beads"
TC=require
check "contract_on is false on beads" '(store_kind() { echo beads; }; ! contract_on)'

echo "== warn and require"
TC=warn
check "contract_on when warn" 'contract_on'
parse_all
out="$(contract_precheck api lead 2>&1)"
rc=$?
check "warn, no --done: one line, 0" '[ $rc -eq 0 ] && [ "$(lines "$out")" = 1 ]'
parse_all --done x
out="$(contract_precheck api lead 2>&1)"
rc=$?
check "warn, no check and no evidence: one line, 0" '[ $rc -eq 0 ] && [ "$(lines "$out")" = 1 ]'
parse_all --done x --evidence "a screenshot"
out="$(contract_precheck api lead 2>&1)"
rc=$?
check "done plus evidence is complete" '[ $rc -eq 0 ] && [ -z "$out" ]'
parse_all --done x --check true
out="$(contract_precheck api lead 2>&1)"
rc=$?
check "done plus check is complete" '[ $rc -eq 0 ] && [ -z "$out" ]'

TC=require
check "contract_on when require" 'contract_on'
parse_all
check "require, nothing: dies" '! (contract_precheck api lead)'
parse_all --check true
check "require, no --done: dies" '! (contract_precheck api lead)'
parse_all --done x
check "require, no check and no evidence: dies" '! (contract_precheck api lead)'
parse_all --done x --check true
check "require, complete: passes" '(contract_precheck api lead)'
out="$( (contract_precheck lead lead) 2>&1)"
rc=$?
check "writer is the assignee: precheck dies before create" '[ $rc -ne 0 ] && printf %s "$out" | grep -qi "own"'

echo "== precheck resolves what it is not given"
parse_all --done x --check true
out="$( (TEAM_ROLE=lead; me=lead; contract_precheck) 2>&1)"
rc=$?
check "no arguments, lead is the assignee: dies before create" '[ $rc -ne 0 ] && printf %s "$out" | grep -qi "own"'
check "no arguments, another assignee: passes" '(TEAM_ROLE=lead; me=api; contract_precheck)'
check "no writer given: it is resolved" '! (TEAM_ROLE=lead; contract_precheck lead)'

echo "== who is writing"
check "the pane identity wins over BEADS_ACTOR" '[ "$(TEAM_ROLE=lead BEADS_ACTOR=api _contract_actor)" = lead ]'
check "no pane identity: BEADS_ACTOR" '[ "$(TEAM_ROLE= BEADS_ACTOR=api _contract_actor)" = api ]'
check "neither: the human" '[ "$(TEAM_ROLE= WOLFMUX_HUMAN=boss _contract_actor)" = boss ]'

echo "== round trip"
d1='say "hi" $HOME `id`'
d2="two
lines"
c1="echo '; DROP TABLE task;--"
c2='test "$x" = "$(y)"
echo z'
parse_all --done "$d1" --done "$d2" --check "$c1" --check "$c2" --evidence "e's" \
  --authority propose --review-within 45 --rounds 5 --budget-tokens 50000
tid="$(new_task)"
contract_save "$tid" lead
rc=$?
check "save returns 0" '[ $rc -eq 0 ]'
check "done_when round-trips" '[ "$(field "$tid" ".done_when|length")" = 2 ] && [ "$(field "$tid" ".done_when[0]")" = "$d1" ] && [ "$(field "$tid" ".done_when[1]")" = "$d2" ]'
check "checks round-trip" '[ "$(field "$tid" ".checks|length")" = 2 ] && [ "$(field "$tid" ".checks[0]")" = "$c1" ] && [ "$(field "$tid" ".checks[1]")" = "$c2" ]'
check "other fields" '[ "$(field "$tid" "[.evidence,.authority,.review_within,.rounds_max,.budget_tokens]|join(\"/\")")" = "e'\''s/propose/45/5/50000" ]'
check "the task table is still there" 'store_item_json "$tid"'

parse_all --check "make test"
contract_save "$tid" lead
check "only given keys are sent" '[ "$(field "$tid" ".checks|join(\",\")")" = "make test" ] && [ "$(field "$tid" ".done_when|length")" = 2 ] && [ "$(field "$tid" ".rounds_max")" = 5 ]'

parse_all --done x
out="$(contract_save "$tid" api 2>&1)"
rc=$?
check "the assignee cannot save: says so" '[ $rc -eq 4 ] && printf %s "$out" | grep -qi "own"'

echo "== usage errors"
usage() { (
  contract_reset
  contract_parse_opt "$@"
) >/dev/null 2>&1; [ $? -eq 64 ]; }
check "bad --authority" 'usage --authority boss'
check "--rounds 0" 'usage --rounds 0'
check "--rounds 21" 'usage --rounds 21'
check "non-number --review-within" 'usage --review-within soon'
check "--review-within too big" 'usage --review-within 10081'
check "--budget-tokens too small" 'usage --budget-tokens 999'
check "--budget-tokens too big" 'usage --budget-tokens 100000001'
check "missing value" 'usage --done'
check "empty --done" 'usage --done ""'
check "too long --done" 'usage --done "$(printf "z%.0s" $(seq 1 2001))"'
check "number with a leading zero is read as decimal" '(parse_all --review-within 09; [ "$CONTRACT_REVIEW_WITHIN" = 9 ])'

echo "== print"
tid2="$(new_task)"
TC=warn
out="$(contract_print "$tid2")"
check "no contract: prints nothing" '[ -z "$out" ]'
out="$(contract_print "$tid")"
check "contract printed" 'printf %s "$out" | grep -q "make test" && printf %s "$out" | grep -q "propose" && printf %s "$out" | grep -q "lines"'

tid5="$(new_task)"
cr=$'\r' esc=$'\033' del=$'\177' bel=$'\007'
parse_all --done "ab${cr}cd" --check -x --check "e${esc}[2Jf${del}g${bel}" --evidence "h${esc}i${cr}"
contract_save "$tid5" lead
check "--check -x is stored as a check" '[ "$(field "$tid5" ".checks[0]")" = -x ]'
out="$(contract_print "$tid5")"
check "--check -x is printed" 'printf "%s\n" "$out" | grep -qx -- "    - -x"'
check "a CR is not printed" '[[ $out == *abcd* && $out != *"$cr"* ]]'
check "an ESC byte is not printed" '[[ $out == *"e[2Jfg"* && $out != *"$esc"* && $out == *"evidence: hi"* ]]'
check "DEL and BEL are not printed" '[[ $out != *"$del"* && $out != *"$bel"* ]]'

TC=off
out="$(contract_print "$tid")"
check "off: prints nothing" '[ -z "$out" ]'

echo "== cmd_contract"
TC=warn
run_cmd() { # <role> <args...>
  local role="$1"
  shift
  (
    export TEAM_ROLE="$role" BEADS_ACTOR="$role" WOLFMUX_IDENTITY="$role"
    cmd_contract "$@"
  )
}
tid3="$(new_task)"
run_cmd api "$tid3" --done x >"$WORK/o" 2>&1
rc=$?
check "a worker exits 77" '[ $rc -eq 77 ] && [ -z "$(field "$tid3" .contract_by)" ]'
run_cmd lead "$tid3" --done x --check true >"$WORK/o" 2>&1
rc=$?
check "the lead sets a contract" '[ $rc -eq 0 ] && [ "$(field "$tid3" .contract_by)" = lead ]'
out="$(run_cmd lead "$tid3" 2>&1)"
check "no options: prints the contract" 'printf %s "$out" | grep -q "true"'
run_cmd lead t999 --done x >"$WORK/o" 2>&1
rc=$?
check "unknown task: error" '[ $rc -ne 0 ]'
own="$(store_task_create human lead 2 "mine" "b")"
out="$(run_cmd lead "$own" --done x 2>&1)"
rc=$?
check "a lead cannot write its own contract" '[ $rc -ne 0 ] && printf %s "$out" | grep -qi "own"'
TC=off
out="$(run_cmd lead "$tid3" --done y 2>&1)"
rc=$?
check "off: cmd_contract refuses and names the policy" '[ $rc -ne 0 ] && printf %s "$out" | grep -q task-contract'

echo "== under set -e, as bin/teamctl runs"
TC=warn
tid4="$(new_task)"
(
  set -euo pipefail
  contract_reset
  set -- --done x --check true other
  while [ "$#" -gt 0 ]; do
    if declare -F contract_parse_opt >/dev/null && contract_parse_opt "$@"; then
      shift "$CONTRACT_SHIFT"
      continue
    fi
    shift
  done
  contract_precheck api lead
  contract_save "$tid4" lead
  contract_print "$tid4" >/dev/null
  echo reached >"$WORK/reached"
)
check "parse, precheck, save and print run through" '[ -f "$WORK/reached" ] && [ "$(field "$tid4" ".checks[0]")" = true ]'

printf '\n%s passed, %s failed (store stubbed: %s)\n' "$passed" "$failed" "$STUB"
[ "$failed" -eq 0 ]

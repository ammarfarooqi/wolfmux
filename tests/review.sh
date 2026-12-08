#!/bin/bash
# tests/review.sh — lib/review.sh (release 2, task C): the done gate, verify, accept, reopen and
# the model ladder. Standalone. The schema 3 store functions are stubbed only while lib/store.sh
# does not have them; the check runner (lib/checks.sh, task B) only while it is missing.
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/wm-rv.XXXXXX")"
export WOLFMUX_HOME="$REPO/config/wolfmux"
export WOLFMUX_DATA="$WORK/data"
export WOLFMUX_PROVIDERS=""
unset WOLFMUX_ROOT TEAM_ROLE BEADS_ACTOR BEADS_DIR WOLFMUX_IDENTITY WOLFMUX_TEAM WOLFMUX_TEAM_ARG WOLFMUX_STORE WOLFMUX_SQLITE_BIN TMUX TMUX_PANE WOLFMUX_NOTIFY WOLFMUX_HUMAN

for module in provider-env common registry tmuxctl worktree beads policy approvals agents store mail tasks contract; do
  # shellcheck source=/dev/null
  . "$WOLFMUX_HOME/lib/$module.sh"
done
[ ! -f "$WOLFMUX_HOME/lib/checks.sh" ] || . "$WOLFMUX_HOME/lib/checks.sh"
# shellcheck source=/dev/null
. "$WOLFMUX_HOME/lib/review.sh"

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

# --- stubs: policy, caller, announce -------------------------------------------
RG=off
TC=off
eval "_real_policy_get() $(declare -f policy_get | /usr/bin/tail -n +2)" # t106: check-path is read for real
policy_get() {
  case "$1" in
    check-path) _real_policy_get check-path ;;
    review-gate) printf '%s\n' "$RG" ;;
    task-contract) printf '%s\n' "$TC" ;;
    *) printf 'off\n' ;;
  esac
}
# No tmux here: the caller is whoever TEAM_ROLE says, with no pane to prove it.
caller_resolve() { CALLER_RESOLVED=1 CALLER_ROLE="${TEAM_ROLE:-}" CALLER_TEAM="$WOLFMUX_DEFAULT_TEAM" CALLER_NOT_HERE=""; }
# lib/review.sh loads lib/operator.sh itself (t53 fix 1). This suite runs under an agent, so the
# real operator_is_human would say "not human" everywhere: it stands for the process-tree test
# review.sh falls back to (no agent pane among the parents, PANES= below).
# shellcheck source=/dev/null
. "$WOLFMUX_HOME/lib/operator.sh"
operator_is_human() { ! _review_in_agent_tree; }
ANNOUNCED="$WORK/announced"
: >"$ANNOUNCED"
mail_announce() { printf '%s %s %s\n' "$1" "$3" "$(printf '%s' "$2" | "$JQ_BIN" -c '{id,title,status,assignee,description}' 2>/dev/null)" >>"$ANNOUNCED"; }

# --- stubs: the check runner (task B), only while lib/checks.sh is missing ------
CSTUB=0
if ! declare -F checks_run >/dev/null; then
  CSTUB=1
  checks_run() { # <dir> <checks-json> <results-file>
    local n i cmd out ex rc=0
    n="$(printf '%s' "$2" | "$JQ_BIN" 'length')"
    printf '[]' >"$3"
    i=0
    while [ "$i" -lt "$n" ]; do
      cmd="$(printf '%s' "$2" | "$JQ_BIN" -r ".[$i]")"
      out="$(cd "$1" && /bin/bash -c "$cmd" </dev/null 2>&1)" && ex=0 || ex=$?
      "$JQ_BIN" -c --arg c "$cmd" --argjson e "$ex" --arg t "$out" '. + [{cmd:$c,exit:$e,secs:0,tail:$t}]' "$3" >"$3.n" && /bin/mv "$3.n" "$3"
      [ "$ex" -eq 0 ] || { rc=1; break; }
      i=$((i + 1))
    done
    return "$rc"
  }
  checks_run_clean() { # <repo> <sha> <checks-json> <results-file>
    local d rc=0
    "$GIT_BIN" -C "$1" rev-parse -q --verify "$2^{commit}" >/dev/null 2>&1 || return 2
    d="$(mktemp -d "${TMPDIR:-/tmp}/wm-vf.XXXXXX")"
    "$GIT_BIN" -C "$1" worktree add -q --detach "$d/tree" "$2" >/dev/null 2>&1 || return 2
    checks_run "$d/tree" "$3" "$4" || rc=$?
    "$GIT_BIN" -C "$1" worktree remove --force "$d/tree" >/dev/null 2>&1
    /bin/rm -rf "$d"
    return "$rc"
  }
  checks_report() { "$JQ_BIN" -r '.[] | "check: \(.cmd) -> exit \(.exit)"' "$1"; }
fi

# --- stubs: schema 3, only while lib/store.sh does not have it -------------------
STUB=0
if ! declare -F store_task_review >/dev/null; then
  STUB=1
  _sx() { printf '%s/s3-%s-%s.json\n' "$WORK" "$1" "$2"; } # <id> <contract|extra|checks>
  _s_contract_default='{"done_when":[],"checks":[],"evidence":"","authority":"act","review_within":null,"rounds_max":3,"rounds":0,"budget_tokens":null,"parent":"","contract_by":"","contract_at":""}'
  _s_extra_default='{"reported_sha":"","reported_at":"","accepted_by":"","accepted_at":"","accept_override":""}'
  _s_get() { if [ -f "$(_sx "$1" "$2")" ]; then /bin/cat "$(_sx "$1" "$2")"; else printf '%s\n' "$3"; fi; }
  _s_put() { /bin/cat >"$(_sx "$1" "$2").n" && /bin/mv "$(_sx "$1" "$2").n" "$(_sx "$1" "$2")"; }
  eval "$(declare -f store_item_json | sed '1s/store_item_json/_s_orig_item_json/')"
  store_item_json() {
    local item
    item="$(_s_orig_item_json "$@")" || return 1
    case "$(printf '%s' "$item" | "$JQ_BIN" -r '.issue_type')" in
      task)
        printf '%s' "$item" | "$JQ_BIN" -c --argjson c "$(_s_get "$1" contract "$_s_contract_default")" \
          --argjson x "$(_s_get "$1" extra "$_s_extra_default")" '. + ($c | del(.contract_by, .contract_at)) + $x'
        ;;
      *) printf '%s\n' "$item" ;;
    esac
  }
  _s_field() { store_item_json "$1" | "$JQ_BIN" -r "$2"; }
  store_task_contract_json() {
    store_item_json "$1" >/dev/null 2>&1 || return 1
    _s_get "$1" contract "$_s_contract_default"
  }
  store_task_contract_set() { # <id> <actor> <json>
    store_item_json "$1" >/dev/null 2>&1 || return 1
    [ "$(_s_field "$1" .assignee)" != "$2" ] || return 4
    case "$(_s_field "$1" .status)" in review | closed) return 5 ;; esac
    store_task_contract_json "$1" | "$JQ_BIN" -c --argjson n "$3" --arg by "$2" '. + $n + {contract_by:$by}' | _s_put "$1" contract
  }
  store_task_rounds_max_set() { # <id> <actor> <n> <reason>
    store_item_json "$1" >/dev/null 2>&1 || return 1
    [ -n "$4" ] || return 2
    case "$3" in "" | *[!0-9]*) return 2 ;; esac
    [ "$(_s_field "$1" .assignee)" != "$2" ] || return 4
    [ "$(_s_field "$1" .status)" != closed ] || return 5
    store_task_contract_json "$1" | "$JQ_BIN" -c --argjson n "$3" '.rounds_max = $n' | _s_put "$1" contract
  }
  store_task_review() { # <id> <identity> <sha>
    store_item_json "$1" >/dev/null 2>&1 || return 1
    printf '%s' "$3" | grep -Eq '^[0-9a-f]{7,40}$' || return 2
    [ "$(_s_field "$1" .assignee)" = "$2" ] || return 4
    [ "$(_s_field "$1" .status)" = in_progress ] || return 5
    store_native_task_status "$1" review || return 1
    _s_get "$1" extra "$_s_extra_default" | "$JQ_BIN" -c --arg s "$3" '.reported_sha = $s | .reported_at = "2026-12-05T00:00:00Z"' | _s_put "$1" extra
  }
  store_check_record() { # <id> <actor> <kind> <sha> <passed> <results-json>
    local n want
    store_item_json "$1" >/dev/null 2>&1 || return 1
    case "$3" in done | verify) ;; *) return 2 ;; esac
    case "$5" in 0 | 1) ;; *) return 2 ;; esac
    want="$(printf '%s' "$6" | "$JQ_BIN" -r 'if (length >= 1 and length <= 50) then (if all(.[]; .exit == 0) then 1 else 0 end) else "bad" end')" || return 2
    [ "$want" = "$5" ] || return 2
    if [ "$3" = verify ] && [ "$(_s_field "$1" .assignee)" = "$2" ]; then return 4; fi
    n=$(($(/bin/cat "$WORK/s3-runs" 2>/dev/null || echo 0) + 1))
    printf '%s' "$n" >"$WORK/s3-runs"
    _s_get "$1" checks '[]' | "$JQ_BIN" -c --arg id "v$n" --arg k "$3" --arg s "$4" --arg a "$2" --argjson p "$5" --argjson r "$6" \
      '[{id:$id,kind:$k,sha:$s,actor:$a,at:"2026-12-05T00:00:00Z",passed:($p == 1),results:$r}] + .' | _s_put "$1" checks
    printf 'v%s\n' "$n"
  }
  store_task_checks_json() { store_item_json "$1" >/dev/null 2>&1 || return 1; _s_get "$1" checks '[]'; }
  store_task_accept() { # <id> <actor> [<override>]  (S3 7.2: any passing verify on reported_sha)
    local sha
    store_item_json "$1" >/dev/null 2>&1 || return 1
    [ "$(_s_field "$1" .assignee)" != "$2" ] || return 4
    [ "$(_s_field "$1" .status)" = review ] || return 5
    sha="$(_s_field "$1" .reported_sha)"
    if [ -z "${3:-}" ] && [ "$(_s_field "$1" '.checks | length')" -gt 0 ]; then
      store_task_checks_json "$1" | "$JQ_BIN" -e --arg s "$sha" 'any(.[]; .kind == "verify" and .sha == $s and .passed)' >/dev/null || return 6
    fi
    # The real accept closes in its own statement; the store's close refuses a task in review (t53 #8).
    _sqx "UPDATE task SET status='closed', close_reason='accepted' WHERE id=(SELECT CAST(j->>'num' AS INTEGER) FROM p);" \
      "$("$JQ_BIN" -cn --arg num "$(_store_native_num t "$1")" '{num:$num}')" >/dev/null || return 1
    _s_get "$1" extra "$_s_extra_default" | "$JQ_BIN" -c --arg a "$2" --arg o "${3:-}" '.accepted_by = $a | .accepted_at = "2026-12-05T00:00:00Z" | .accept_override = $o' | _s_put "$1" extra
  }
  store_task_reopen() { # <id> <actor> <why>
    local c r
    store_item_json "$1" >/dev/null 2>&1 || return 1
    [ -n "$3" ] || return 2
    case "$(_s_field "$1" .status)" in review | closed) ;; *) return 5 ;; esac
    c="$(store_task_contract_json "$1")"
    r="$(printf '%s' "$c" | "$JQ_BIN" -r .rounds)"
    [ "$r" -lt "$(printf '%s' "$c" | "$JQ_BIN" -r .rounds_max)" ] || return 7
    store_native_task_status "$1" in_progress || return 1
    printf '%s' "$c" | "$JQ_BIN" -c '.rounds += 1' | _s_put "$1" contract
    printf '%s\n' "$((r + 1))"
  }
fi

# --- a project, a worker 'api' with its own worktree ----------------------------
dir="$WORK/repo"
/bin/mkdir -p "$dir"
(cd "$dir" && "$GIT_BIN" init -q -b main && echo hi >README.md && printf 'ok\n' >state && "$GIT_BIN" add -A \
  && "$GIT_BIN" -c user.name=t -c user.email=t@example.invalid commit -qm i) >/dev/null
cd "$dir" || exit 1
require_tools
load_project
store_set_kind native
store_native_ensure
wt="$WORK/wt-api"
"$GIT_BIN" -C "$dir" worktree add -q -b ai/api "$wt" >/dev/null 2>&1
/bin/mkdir -p "$STATE_DIR/agents"
agent() { # <role> <model> [<model_id>]
  "$JQ_BIN" -cn --arg r "$1" --arg m "$2" --arg i "${3:-}" --arg w "$wt" '{role:$r,model:$m,model_id:$i,workdir:$w,branch:"ai/api"}' >"$(reg_path "$1")"
}
agent api sonnet
agent lead opus

commit_in_wt() { # <file content of 'state'>
  printf '%s\n' "$1" >"$wt/state"
  "$GIT_BIN" -C "$wt" -c user.name=t -c user.email=t@example.invalid commit -qam "s $1" >/dev/null
}
CHECK_OK='["grep -q ok state"]'
new_task() { # [<checks-json>] — a task for api, claimed, with those checks
  local id
  id="$(store_task_create lead api 2 "t" "b")" || return 1
  if [ -n "${1:-}" ]; then store_task_contract_set "$id" lead "{\"checks\":$1}" || return 1; fi
  store_task_claim "$id" api >/dev/null || return 1
  printf '%s\n' "$id"
}
st() { store_item_json "$1" | "$JQ_BIN" -r .status; }
fld() { store_item_json "$1" | "$JQ_BIN" -r "$2"; }
head_sha() { "$GIT_BIN" -C "$wt" rev-parse HEAD; }
runs() { store_task_checks_json "$1" | "$JQ_BIN" -r "$2"; }
as() { # <TEAM_ROLE or ""> <command...> — in a subshell, as that caller
  local r="$1"
  shift
  (
    if [ -n "$r" ]; then export TEAM_ROLE="$r"; else unset TEAM_ROLE; fi
    "$@"
  )
}
submit() { # <id> — the worker's done: gate, then review (what cmd_done does with the gate on)
  local f="$WORK/gate.$$"
  review_done_gate "$1" api "$wt" "$f" && review_submit "$1" api "${REVIEW_GATE_SHA:-$(head_sha)}"
}
# The agent panes of the tmux servers, for the no-claim check of accept and verify: none here
# unless a test names pids.
PANES=""
_review_agent_pane_pids() { if [ -n "$PANES" ]; then printf '%s\n' $PANES; fi; }

echo "== off (review-gate off)"
RG=off
check "review_on is false when off" '! review_on'
tid="$(new_task "$CHECK_OK")"
out="$(review_done_gate "$tid" api "$wt" "$WORK/r0" 2>&1)"
rc=$?
check "off: the gate prints nothing, writes nothing, returns 0" '[ $rc -eq 0 ] && [ -z "$out" ] && [ ! -s "$WORK/r0" ] && [ "$(runs "$tid" length)" = 0 ]'
check "off: review_applies is false for an open task" '! review_applies "$tid"'
out="$(as lead cmd_verify "$tid" 2>&1)"
rc=$?
check "off: verify refuses and names the policy" '[ $rc -ne 0 ] && printf %s "$out" | grep -q review-gate'
out="$(as lead cmd_accept "$tid" 2>&1)"
rc=$?
check "off: accept refuses and names teamctl close" '[ $rc -ne 0 ] && printf %s "$out" | grep -q "teamctl close" && [ "$(st "$tid")" = in_progress ]'
check "off: nothing announced, no check run" '[ ! -s "$ANNOUNCED" ] && [ "$(runs "$tid" length)" = 0 ]'
check "on beads: review_on is false" '(RG=on; store_kind() { echo beads; }; ! review_on)'

RG=on
echo "== done gate"
check "review_on when on" 'review_on'
commit_in_wt bad
tid="$(new_task "$CHECK_OK")"
out="$(review_done_gate "$tid" api "$wt" "$WORK/r1" 2>&1 >/dev/null)"
rc=$?
check "1. a failing check: the gate returns 1" '[ $rc -eq 1 ]'
check "1. the status stays in_progress" '[ "$(st "$tid")" = in_progress ]'
check "1. the failing command and its tail are on stderr" 'printf %s "$out" | grep -q "grep -q ok state"'
check "1. the done run is recorded, failed, on HEAD" '[ "$(runs "$tid" ".[0].kind + \" \" + (.[0].passed|tostring) + \" \" + .[0].sha")" = "done false $(head_sha)" ]'
commit_in_wt ok
submit "$tid" >/dev/null 2>&1
check "2. submit: status review" '[ "$(st "$tid")" = review ]'
check "2. the full sha is the reported_sha" '[ "$(fld "$tid" .reported_sha)" = "$(head_sha)" ] && [ "${#tid}" -gt 0 ] && [ "$(fld "$tid" ".reported_sha|length")" = 40 ]'
check "2. a passing done run is recorded" '[ "$(runs "$tid" "[.[]|select(.kind==\"done\" and .passed)]|length")" = 1 ]'
check "2. done and blocked refuse a task in review" '! (review_refuse_if_waiting "$tid" done) 2>/dev/null && (review_refuse_if_waiting "$tid" blocked) 2>&1 | grep -q "teamctl reopen $tid"'
nt="$(new_task)"
out="$(review_done_gate "$nt" api "$wt" "$WORK/r2" 2>&1)"
rc=$?
check "no checks: the gate returns 0 and records nothing" '[ $rc -eq 0 ] && [ -z "$out" ] && [ "$(runs "$nt" length)" = 0 ]'
check "submit by someone else than the assignee fails" '! review_submit "$nt" lead "$(head_sha)" 2>/dev/null && [ "$(st "$nt")" = in_progress ]'

echo "== verify"
out="$(as api cmd_verify "$tid" 2>&1)"
rc=$?
check "3. verify by the assignee exits 77" '[ $rc -eq 77 ] && [ "$(runs "$tid" "[.[]|select(.kind==\"verify\")]|length")" = 0 ]'
out="$(as lead cmd_verify "$tid" 2>&1)"
rc=$?
check "3. verify by the lead passes (0) and records the reported sha" '[ $rc -eq 0 ] && [ "$(runs "$tid" ".[0].kind + \" \" + (.[0].passed|tostring) + \" \" + .[0].sha + \" \" + .[0].actor")" = "verify true $(head_sha) lead" ]'
check "3. verify runs on a clean copy: worktree list unchanged" '[ "$("$GIT_BIN" -C "$dir" worktree list | wc -l | tr -d " ")" = 2 ]'
ot="$(new_task "$CHECK_OK")"
out="$(as lead cmd_verify "$ot" 2>&1)"
rc=$?
check "verify needs status review" '[ $rc -ne 0 ] && printf %s "$out" | grep -q review && [ "$(runs "$ot" length)" = 0 ]'

echo "== accept"
at="$(new_task "$CHECK_OK")"
submit "$at" >/dev/null 2>&1
out="$(as lead cmd_accept "$at" 2>&1)"
rc=$?
check "4. accept without a verify refuses and names teamctl verify" '[ $rc -ne 0 ] && printf %s "$out" | grep -q "teamctl verify $at" && [ "$(st "$at")" = review ]'
out="$(as lead cmd_close "$at" -r "skip the review" 2>&1)"
rc=$?
check "t53 #8: the lead's close of a task in review: 77, says accept, accept --override or reopen, still review" \
  '[ $rc -eq 77 ] && printf %s "$out" | grep -q "accept --override" && printf %s "$out" | grep -q "reopen it" && [ "$(st "$at")" = review ]'
out="$(as lead cmd_accept "$tid" 2>&1)"
rc=$?
check "4. after a passing verify accept closes" '[ $rc -eq 0 ] && [ "$(st "$tid")" = closed ] && [ "$(fld "$tid" .accepted_by)" = lead ]'
check "4. accept announced a close" 'grep -q "^close lead .*\"$tid\"" "$ANNOUNCED"'
# a pass for an older sha does not count
as lead cmd_verify "$at" >/dev/null 2>&1
review_reopen "$at" "again" lead >/dev/null 2>&1
commit_in_wt "ok again"
submit "$at" >/dev/null 2>&1
out="$(as lead cmd_accept "$at" 2>&1)"
rc=$?
check "4. a pass for an older sha does not count" '[ $rc -ne 0 ] && [ "$(st "$at")" = review ]'
# a pass followed by a failure on the same sha does not count
bt="$(new_task "$CHECK_OK")"
commit_in_wt ok
submit "$bt" >/dev/null 2>&1
as lead cmd_verify "$bt" >/dev/null 2>&1
store_check_record "$bt" lead verify "$(head_sha)" 0 '[{"cmd":"x","exit":1,"secs":0,"tail":"flaky"}]' >/dev/null
out="$(as lead cmd_accept "$bt" 2>&1)"
rc=$?
check "4. a pass followed by a failure does not count" '[ $rc -ne 0 ] && [ "$(st "$bt")" = review ]'

echo "== override, no checks"
out="$(as lead cmd_accept "$bt" --override "x" 2>&1)"
rc=$?
check "5. accept --override closes and stores the reason" '[ $rc -eq 0 ] && [ "$(st "$bt")" = closed ] && [ "$(fld "$bt" .accept_override)" = x ]'
check "5. --override needs a reason" '! (as lead cmd_accept "$at" --override "") 2>/dev/null && [ "$(st "$at")" = review ]'
nt2="$(new_task)"
submit "$nt2" >/dev/null 2>&1
out="$(as lead cmd_accept "$nt2" 2>&1)"
rc=$?
check "5. no checks: accept needs no verify" '[ $rc -eq 0 ] && [ "$(st "$nt2")" = closed ]'

echo "== who may accept"
out="$(as api cmd_accept "$at" 2>&1)"
rc=$?
check "6. accept by a worker exits 77" '[ $rc -eq 77 ] && [ "$(st "$at")" = review ]'
lt="$(store_task_create human lead 2 "own" "b")"
store_task_claim "$lt" lead >/dev/null
review_submit "$lt" lead "$(head_sha)" >/dev/null 2>&1
out="$(as lead cmd_accept "$lt" --override "mine" 2>&1)"
rc=$?
check "6. a lead cannot accept its own task (77)" '[ $rc -eq 77 ] && [ "$(st "$lt")" = review ] && printf %s "$out" | grep -qi "own"'
out="$(as "" cmd_accept "$lt" --override "the human looked" 2>&1)"
rc=$?
check "6. the human accepts the lead's task" '[ $rc -eq 0 ] && [ "$(st "$lt")" = closed ]'

echo "== reopen and rounds"
rt="$(new_task)"
: >"$ANNOUNCED"
ok=1
for i in 1 2 3; do
  submit "$rt" >/dev/null 2>&1
  review_reopen "$rt" "round $i" lead >/dev/null 2>&1 || ok=0
done
check "7. three reopens work, status in_progress" '[ $ok = 1 ] && [ "$(st "$rt")" = in_progress ] && [ "$(fld "$rt" .rounds)" = 3 ]'
check "7. the assignee is told the reason, as a reply to the task" '[ "$(grep -c "^create lead " "$ANNOUNCED")" = 3 ]'
submit "$rt" >/dev/null 2>&1
out="$( (review_reopen "$rt" "round 4" lead) 2>&1)"
rc=$?
check "7. the fourth refuses and names --rounds" '[ $rc -ne 0 ] && printf %s "$out" | grep -q -- "--rounds" && [ "$(st "$rt")" = review ]'
out="$( (review_reopen "$rt" "round 4" lead 5) 2>&1)"
rc=$?
check "7. --rounds 5 allows it" '[ $rc -eq 0 ] && [ "$(st "$rt")" = in_progress ] && [ "$(fld "$rt" .rounds_max)" = 5 ]'
check "reopen of an in_progress task refuses" '! (review_reopen "$rt" "x" lead) 2>/dev/null'
check "review_applies: on, or a task in review" 'review_applies "$rt" && (RG=off; submit "$rt" >/dev/null 2>&1; RG=off review_applies "$rt")'

echo "== model ladder"
RG=on
agent api haiku
lt2="$(new_task "$CHECK_OK")"
commit_in_wt bad
"$GIT_BIN" -C "$wt" commit -q --allow-empty -m e >/dev/null 2>&1
store_task_review "$lt2" api "$(head_sha)"
: >"$ANNOUNCED"
ladder() { grep -c "failed verify twice" "$ANNOUNCED"; }
as lead cmd_verify "$lt2" >/dev/null 2>&1
rc=$?
check "a failing verify exits 1" '[ $rc -eq 1 ] && [ "$(runs "$lt2" ".[0].passed")" = false ]'
check "one failed verify: no ladder message" '[ "$(ladder)" = 0 ]'
as lead cmd_verify "$lt2" >/dev/null 2>&1
check "8. two failed verifies: one ladder message" '[ "$(ladder)" = 1 ]'
msg="$(grep "failed verify twice" "$ANNOUNCED")"
check "8. it names the next model and the command, to the lead" 'printf %s "$msg" | grep -q "teamctl model api sonnet --now" && printf %s "$msg" | grep -q "\"assignee\":\"lead\""'
as lead cmd_verify "$lt2" >/dev/null 2>&1
check "8. a third gives none" '[ "$(ladder)" = 1 ]'
check "ladder text: sonnet -> opus" '[ "$(review_ladder_next sonnet)" = opus ]'
check "ladder text: opus, fable and non-Claude -> take it over" '[ -z "$(review_ladder_next opus)" ] && [ -z "$(review_ladder_next fable)" ] && [ -z "$(review_ladder_next gpt-5-codex)" ]'
check "ladder text: a claude model id counts by family" '[ "$(review_ladder_next claude-haiku-5-5)" = sonnet ]'
agent api opus
lt3="$(new_task "$CHECK_OK")"
store_task_review "$lt3" api "$(head_sha)"
: >"$ANNOUNCED"
as lead cmd_verify "$lt3" >/dev/null 2>&1
as lead cmd_verify "$lt3" >/dev/null 2>&1
check "on opus the message says: take it over or split it" 'grep "failed verify twice" "$ANNOUNCED" | grep -q "take it over or split it"'
check "nothing changed the model" '[ "$(reg_field api model)" = opus ]'
agent api sonnet

echo "== dependencies"
blk="$(new_task)"
dep="$(store_task_create lead api 2 "after" "b")"
store_task_dep_add "$dep" "$blk" >/dev/null 2>&1
submit "$blk" >/dev/null 2>&1
check "9. a task blocked by a task in review is still waiting" '[ "$(st "$blk")" = review ] && [ "$(fld "$dep" ".blocked_by|join(\",\")")" = "$blk" ]'

echo "== verify could not run"
ut="$(new_task "$CHECK_OK")"
store_task_review "$ut" api "0123456789abcdef0123456789abcdef01234567" 2>/dev/null
out="$(as lead cmd_verify "$ut" 2>&1)"
rc=$?
check "an unknown sha: exit 2, nothing recorded" '[ $rc -eq 2 ] && [ "$(runs "$ut" "[.[]|select(.kind==\"verify\")]|length")" = 0 ]'

echo "== t48: who may verify (1, 13)"
RG=on
verifies() { runs "$1" '[.[]|select(.kind=="verify")]|length'; }
vt="$(new_task "$CHECK_OK")"
commit_in_wt ok
submit "$vt" >/dev/null 2>&1
agent other sonnet
out="$(as other cmd_verify "$vt" 2>&1)"
rc=$?
check "1. verify by another worker exits 77 and records nothing" '[ $rc -eq 77 ] && [ "$(verifies "$vt")" = 0 ]'
out="$( (caller_resolve() { CALLER_RESOLVED=1 CALLER_ROLE=lead CALLER_TEAM="$WOLFMUX_DEFAULT_TEAM" CALLER_NOT_HERE="no pane"; }; cmd_verify "$vt") 2>&1)"
rc=$?
check "13. verify refuses a caller that fails the pane proof (77)" '[ $rc -eq 77 ] && [ "$(verifies "$vt")" = 0 ]'
out="$( (store_check_record() { return 4; }; as lead cmd_verify "$vt") 2>&1)"
rc=$?
check "13. the store refusing the assignee's verify (4) has its own message" '[ $rc -eq 77 ] && printf %s "$out" | grep -q assignee'
out="$( (cto_caller_in_cto_team() { IDENTITY_PANE_ROLE=checker IDENTITY_TEAM=cto; }; cto_granted_root() { return 1; }; as checker cmd_verify "$vt") 2>&1)"
rc=$?
check "t53 6. the CTO checker in a project not granted to the CTO: 77, nothing recorded" '[ $rc -eq 77 ] && [ "$(verifies "$vt")" = 0 ] && printf %s "$out" | grep -q "granted"'
out="$( (cto_caller_in_cto_team() { IDENTITY_PANE_ROLE=checker IDENTITY_TEAM=cto; }; as checker cmd_verify "$vt") 2>&1)"
rc=$?
check "t53 6. ...and with no registry code loaded at all: 77" '[ $rc -eq 77 ] && [ "$(verifies "$vt")" = 0 ]'
out="$( (cto_caller_in_cto_team() { IDENTITY_PANE_ROLE=checker IDENTITY_TEAM=cto; }; cto_granted_root() { [ "$1" = "$ROOT" ]; }; as checker cmd_verify "$vt") 2>&1)"
rc=$?
check "1. the checker of the CTO team may verify" '[ $rc -eq 0 ] && [ "$(verifies "$vt")" = 1 ]'

echo "== t48: inside a check run (2)"
out="$(WOLFMUX_IN_CHECK=1 as lead cmd_accept "$vt" 2>&1)"
rc=$?
check "2. accept refuses inside a check run (77)" '[ $rc -eq 77 ] && [ "$(st "$vt")" = review ]'
out="$(WOLFMUX_IN_CHECK=1 as lead cmd_verify "$vt" 2>&1)"
rc=$?
check "2. verify refuses inside a check run (77)" '[ $rc -eq 77 ] && [ "$(verifies "$vt")" = 1 ]'

echo "== t53: a check that drops WOLFMUX_IN_CHECK (fix 1)"
if declare -F checks_run >/dev/null && [ "$CSTUB" = 0 ]; then
  IC="$WORK/incheck.sh"
  # what a check would run: forget the variable, then act as the reviewer
  printf '%s\n' '#!/bin/bash' "export WOLFMUX_HOME='$WOLFMUX_HOME' WOLFMUX_DATA='$WORK/icdata'" \
    'for m in provider-env common review; do . "$WOLFMUX_HOME/lib/$m.sh"; done' \
    'for v in accept verify reopen; do (_review_refuse_in_check "$v") >/dev/null 2>&1; [ $? = 77 ] || exit 1; done; exit 0' >"$IC"
  ICR="$WORK/incheck.json"
  checks_run "$WORK" "$(printf '%s' "env -u WOLFMUX_IN_CHECK /bin/bash $IC" | "$JQ_BIN" -Rc '[.]')" "$ICR"
  check "1. env -u WOLFMUX_IN_CHECK inside a check: accept, verify and reopen still refuse (77)" '[ $? = 0 ]'
  check "1. outside a check run nothing is refused" '(unset WOLFMUX_IN_CHECK; _review_refuse_in_check accept)'
  out="$( (review_on() { return 0; }; WOLFMUX_IN_CHECK=1 review_reopen "$vt" "x" lead) 2>&1)"
  rc=$?
  check "1. review_reopen refuses inside a check run (77)" '[ $rc -eq 77 ] && [ "$(st "$vt")" = review ]'
fi

echo "== t48: a caller with no claim (3)"
PANES="$PPID"
out="$(BEADS_ACTOR=human as "" cmd_accept "$vt" --override "x" 2>&1)"
rc=$?
check "3. no claim, inside an agent pane's process tree: refused (77)" '[ $rc -eq 77 ] && [ "$(st "$vt")" = review ]'
out="$(as "" cmd_verify "$vt" 2>&1)"
rc=$?
check "3. the same for verify" '[ $rc -eq 77 ] && [ "$(verifies "$vt")" = 1 ]'
PANES="999999"
out="$( (operator_is_human() { return 1; }; as "" cmd_accept "$vt" --override "x") 2>&1)"
rc=$?
check "3. operator_is_human decides when it exists" '[ $rc -eq 77 ] && [ "$(st "$vt")" = review ]'
out="$(BEADS_ACTOR=someone as "" cmd_accept "$vt" 2>&1)"
rc=$?
check "3. the human accepts, and BEADS_ACTOR is not the actor" '[ $rc -eq 0 ] && [ "$(fld "$vt" .accepted_by)" = human ]'
PANES=""

echo "== t48: a store read error is not 'no checks' (5)"
et="$(new_task "$CHECK_OK")"
out="$( (store_task_contract_json() { return 1; }; review_done_gate "$et" api "$wt" "$WORK/r5") 2>&1)"
rc=$?
check "5. the gate fails and records nothing" '[ $rc -ne 0 ] && [ "$(runs "$et" length)" = 0 ]'
submit "$et" >/dev/null 2>&1
out="$( (store_task_contract_json() { return 1; }; as lead cmd_verify "$et") 2>&1)"
rc=$?
check "5. verify stops with exit 2 and does not say 'no checks'" '[ $rc -eq 2 ] && ! printf %s "$out" | grep -q "no checks" && [ "$(verifies "$et")" = 0 ]'

echo "== t48: review-gate turned off while a task waits (6)"
check "6. done is still refused for a task in review" '[ "$(st "$et")" = review ] && ! (RG=off; review_refuse_if_waiting "$et" done) 2>/dev/null'

echo "== t48: stricter checks after a pass (7)"
st7="$(new_task "$CHECK_OK")"
submit "$st7" >/dev/null 2>&1
as lead cmd_verify "$st7" >/dev/null 2>&1
review_reopen "$st7" "stricter" lead >/dev/null 2>&1
store_task_contract_set "$st7" lead '{"checks":["grep -q ok state","grep -q never state"]}' >/dev/null
store_task_review "$st7" api "$(head_sha)" >/dev/null
out="$(as lead cmd_accept "$st7" 2>&1)"
rc=$?
check "7. a pass under the old checks does not count" '[ $rc -ne 0 ] && [ "$(st "$st7")" = review ] && printf %s "$out" | grep -q "teamctl verify"'

echo "== t48: the gate's commit is the tested one (8)"
d8="$(new_task "$CHECK_OK")"
echo x >"$wt/untracked.txt"
out="$(review_done_gate "$d8" api "$wt" "$WORK/r8" 2>&1)"
rc=$?
/bin/rm -f "$wt/untracked.txt"
check "8. a dirty tree: the gate refuses and records nothing" '[ $rc -ne 0 ] && [ "$(runs "$d8" length)" = 0 ] && printf %s "$out" | grep -qi "commit"'
d8b="$(new_task '["grep -q ok state","git -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m moved"]')"
before="$(head_sha)"
out="$(review_done_gate "$d8b" api "$wt" "$WORK/r8b" 2>&1)"
rc=$?
check "8. a commit made during the checks fails the gate" '[ $rc -ne 0 ] && [ "$(head_sha)" != "$before" ] && [ "$(runs "$d8b" "[.[]|select(.passed)]|length")" = 0 ]'
d8c="$(new_task "$CHECK_OK")"
REVIEW_GATE_SHA=""
review_done_gate "$d8c" api "$wt" "$WORK/r8c" >/dev/null 2>&1
check "8. the gate names the commit it tested" '[ "${REVIEW_GATE_SHA:-}" = "$(head_sha)" ] && [ "$(runs "$d8c" ".[0].sha")" = "$(head_sha)" ]'

echo "== t48: messages (11, 12, 13)"
mt="$(new_task '["false","true","true"]')"
submit "$mt" >/dev/null 2>&1
store_task_review "$mt" api "$(head_sha)" >/dev/null 2>&1
out="$(as lead cmd_verify "$mt" 2>&1)"
check "11. verify says how many checks did not run" 'printf %s "$out" | grep -q "0 of 3 passed, 2 not run"'
lt4="$(store_task_create human lead 2 "own2" "b")"
store_task_claim "$lt4" lead >/dev/null
review_submit "$lt4" lead "$(head_sha)" >/dev/null 2>&1
out="$(as lead cmd_accept "$lt4" --override "mine" 2>&1)"
check "12. the lead's own task: the message names the human, not a founder or the CTO" 'printf %s "$out" | grep -q human && ! printf %s "$out" | grep -qi "founder\|CTO"'
out="$(as lead cmd_verify "$lt4" 2>&1)"
check "12. verify of the lead's own task names the human" 'printf %s "$out" | grep -q human && ! printf %s "$out" | grep -q "The lead"'
s64="$(new_task)"
out="$(review_submit "$s64" api "$(printf 'ab%.0s' $(seq 32))" 2>&1)"
rc=$?
check "13. a 64-character sha is refused with a plain message" '[ $rc -ne 0 ] && printf %s "$out" | grep -q "SHA-256" && [ "$(st "$s64")" = in_progress ]'

echo "== t106: check-path, the project's folders after the fixed check PATH"
# the test seam (lib/policy.sh _check_path_seam): WORK is under TMPDIR, which check-path refuses;
# WORK holds WOLFMUX_DATA, so below WORK the temporary-folder refusal alone is lifted
export WOLFMUX_CHECK_PATH_TEST_ROOT="$WORK"
TOOLS="$WORK/tools106"
/bin/mkdir -p "$TOOLS"
TOOLS_REAL="$(cd -P "$TOOLS" && pwd -P)" # what PATH gets (round 3: links followed)
printf '#!/bin/sh\necho wm-tool-106-ran\n' >"$TOOLS/wm_tool_106"
/bin/chmod +x "$TOOLS/wm_tool_106"
CHECK_106='["wm_tool_106"]'
pt="$(new_task "$CHECK_106")"
commit_in_wt "ok 106"
out="$(submit "$pt" 2>&1)"
rc=$?
check "t106. no check-path: the tool is not found and done prints no check-path line" '[ $rc -ne 0 ] && ! printf %s "$out" | grep -q "check-path:" && [ "$(st "$pt")" = in_progress ]'
check "t106. no check-path: the 127 note names the policy" 'printf %s "$out" | grep -qF "teamctl policy check-path <folder>"'
project_policy_put policy_check_path "$TOOLS"
out="$(submit "$pt" 2>&1)"
rc=$?
check "t106. with check-path: done finds the tool and goes to review" '[ $rc -eq 0 ] && [ "$(st "$pt")" = review ]'
check "t106. done prints one line naming the folders" '[ "$(printf %s "$out" | grep -c "check-path: $TOOLS is searched after the fixed PATH")" = 1 ]'
out="$(as lead cmd_verify "$pt" 2>&1)"
rc=$?
check "t106. verify finds the tool on the clean copy and passes" '[ $rc -eq 0 ]'
check "t106. verify prints one line naming the folders" '[ "$(printf %s "$out" | grep -c "check-path: $TOOLS is searched after the fixed PATH")" = 1 ]'
check "t106. verify prints the effective PATH once, in one line" '[ "$(printf %s "$out" | grep -cx "checks run with PATH /usr/bin:/bin:/usr/sbin:/sbin:$TOOLS_REAL")" = 1 ]'
project_policy_put policy_check_path "$wt"
out="$( (review_check_path_load; printf 'extra=%s\n' "$CHECKS_PATH_EXTRA") 2>&1)"
check "t106. a stored folder inside a worktree is not used, and that is said" 'printf %s "$out" | grep -q "check-path is NOT used" && printf %s "$out" | grep -qx "extra="'
project_policy_put policy_check_path "$(printf '%s' "$wt" | tr '[:lower:]' '[:upper:]')"
out="$( (review_check_path_load; printf 'extra=%s\n' "$CHECKS_PATH_EXTRA") 2>&1)"
check "t106. run time: a stored worktree folder in upper case is not used" 'printf %s "$out" | grep -q "check-path is NOT used" && printf %s "$out" | grep -qx "extra="'
project_policy_put policy_check_path "/private/tmp"
out="$( (review_check_path_load; printf 'extra=%s\n' "$CHECKS_PATH_EXTRA") 2>&1)"
check "t106. run time: a stored temporary folder is not used" 'printf %s "$out" | grep -q "temporary folder" && printf %s "$out" | grep -qx "extra="'
project_policy_put policy_check_path "$HOME"
out="$( (review_check_path_load; printf 'extra=%s\n' "$CHECKS_PATH_EXTRA") 2>&1)"
check "t106. run time: the stored home folder is not used" 'printf %s "$out" | grep -q "home folder" && printf %s "$out" | grep -qx "extra="'
project_policy_put policy_check_path "/$wt"
out="$( (review_check_path_load; printf 'extra=%s\n' "$CHECKS_PATH_EXTRA") 2>&1)"
check "t106. run time: a stored //<worktree> is not used" 'printf %s "$out" | grep -q "where a worker can write" && printf %s "$out" | grep -qx "extra="'
for t106v in //tmp ///tmp; do
  project_policy_put policy_check_path "$t106v"
  out="$( (review_check_path_load; printf 'extra=%s\n' "$CHECKS_PATH_EXTRA") 2>&1)"
  check "t106. run time: a stored $t106v is not used" 'printf %s "$out" | grep -q "temporary folder" && printf %s "$out" | grep -qx "extra="'
done
project_policy_put policy_check_path "/var/tmp"
out="$( (review_check_path_load; printf 'extra=%s\n' "$CHECKS_PATH_EXTRA") 2>&1)"
check "t106. run time: a stored folder others can write is not used" 'printf %s "$out" | grep -q "writable by others" && printf %s "$out" | grep -qx "extra="'
project_policy_put policy_check_path "/$TOOLS"
out="$( (review_check_path_load; printf 'extra=%s\n' "$CHECKS_PATH_EXTRA") 2>&1)"
check "t106. run time: a stored //<good folder> is used, squeezed" 'printf %s "$out" | grep -qx "extra=$TOOLS_REAL"'
/bin/ln -s "$TOOLS" "$WORK/toolslink106"
project_policy_put policy_check_path "$WORK/toolslink106"
out="$( (review_check_path_load; printf 'extra=%s\n' "$CHECKS_PATH_EXTRA") 2>&1)"
check "t106. run time: PATH gets the resolved folder, not the link that was typed" 'printf %s "$out" | grep -qx "extra=$TOOLS_REAL"'
project_policy_put policy_check_path "relative/bin"
out="$( (review_check_path_load; printf 'extra=%s\n' "$CHECKS_PATH_EXTRA") 2>&1)"
check "t106. a broken stored value is the fixed PATH alone" '[ "$out" = "extra=" ]'
project_policy_put policy_check_path ""

echo
[ "$STUB" = 0 ] || echo "  (schema 3 store functions stubbed: rerun after the schema 3 merge)"
[ "$CSTUB" = 0 ] || echo "  (lib/checks.sh stubbed: rerun after task B merges)"
echo "review: $passed passed, $failed failed"
[ "$failed" -eq 0 ]

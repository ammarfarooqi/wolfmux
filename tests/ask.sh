#!/bin/bash
# tests/ask.sh — lib/ask.sh (release 3, task C). Standalone.
# The schema 3 store functions are stubbed only while lib/store.sh does not have them. The
# answer trigger and the reply/default race need the real store and are skipped until then.
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/wm-ask.XXXXXX")"
export WOLFMUX_HOME="$REPO/config/wolfmux"
export WOLFMUX_DATA="$WORK/data"
export WOLFMUX_PROVIDERS=""
unset WOLFMUX_ROOT TEAM_ROLE BEADS_ACTOR BEADS_DIR WOLFMUX_IDENTITY WOLFMUX_TEAM WOLFMUX_TEAM_ARG WOLFMUX_STORE WOLFMUX_SQLITE_BIN TMUX TMUX_PANE WOLFMUX_NOTIFY WOLFMUX_CLOCK_HUMAN_REMIND WOLFMUX_HUMAN

for module in provider-env common registry tmuxctl worktree beads policy approvals agents store hooks inbox mail ask; do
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
skip() { printf '  skip  %s\n' "$1"; }
trap '/bin/rm -rf "$WORK"' EXIT

/bin/mkdir -p "$WORK/repo"
cd "$WORK/repo" || exit 1
"$GIT_BIN" init -q -b main && echo hi >README.md && "$GIT_BIN" add -A &&
  "$GIT_BIN" -c user.email=t@t -c user.name=t commit -qm init || exit 1
load_project
/bin/mkdir -p "$PROJECT_STATE"
store_set_kind native
store_native_ensure || exit 1

# --- stubs --------------------------------------------------------------------
CLOCKS=on
policy_get() {
  case "$1" in
    clocks) if [ "$TEAM" = off ]; then echo off; else printf '%s\n' "$CLOCKS"; fi ;;
    *) echo off ;;
  esac
}
# No tmux: the caller is whoever TEAM_ROLE says; NOT_HERE marks an inherited identity.
NOT_HERE=""
caller_resolve() {
  CALLER_ROLE="${TEAM_ROLE:-}" CALLER_TEAM="${CALLER_TEAM_STUB:-default}" CALLER_NOT_HERE="$NOT_HERE"
}
identity_refused_log() { :; }
reg_exists() { case "$1" in lead | backend) return 0 ;; esac; return 1; }
reg_list() { printf 'lead\nbackend\n'; }
mail_announce() { printf '%s %s\n' "$1" "$3" >>"$WORK/announced"; }

REAL=1
declare -F store_native_ask_create >/dev/null || REAL=0
if [ "$REAL" -eq 0 ]; then
  ASKS="$WORK/asks.json"
  echo '[]' >"$ASKS"
  store_ask_create() { # <asker> <to> <question> <tier> <default> <within> [task]
    local id
    id="$(store_msg_create "$1" "$2" "$3" "$3" "")" || return 1
    "$JQ_BIN" -c --arg id "$id" --arg a "$1" --arg r "$2" --arg q "$3" --arg tier "$4" --arg d "$5" \
      --arg w "$6" --arg t "${7:-}" '. + [{id:$id,asker:$a,recipient:$r,question:$q,tier:$tier,default:$d,
        within:(if $w=="" then null else ($w|tonumber) end),task:$t,state:"open",answer:"",
        due_at:(if $w=="" then "" else "2026-12-05T12:15:00Z" end),created_at:"2026-12-05T12:00:00Z",
        answered_by:"",answered_at:"",defaulted_at:""}]' "$ASKS" >"$ASKS.new" && /bin/mv "$ASKS.new" "$ASKS"
    printf '%s\n' "$id"
  }
  store_asks_json() {
    "$JQ_BIN" -c --arg s "${1:-}" --arg i "${2:-}" \
      '[.[] | select(($s=="" or .state==$s) and ($i=="" or .asker==$i or .recipient==$i))]' "$ASKS"
  }
  store_item_json() {
    local item ask
    item="$(store_native_item_json "$@")" || return 1
    ask="$("$JQ_BIN" -c --arg id "$1" '[.[]|select(.id==$id)]|.[0]' "$ASKS")"
    printf '%s' "$item" | "$JQ_BIN" -c --argjson a "$ask" --arg id "$1" '
      if .issue_type=="message" then . + {ask:$a} elif $id=="t2" then . + {authority:"human"} else . end'
  }
fi

new_task() { store_task_create lead "$1" 2 "title" "body"; }
t1="$(new_task backend)"
t2="$(new_task backend)"
[ "$REAL" -eq 0 ] || store_task_contract_set "$t2" lead '{"authority":"human"}'

run() { # <role|""> args... — sets OUT, ERR, RC
  local role="$1"
  shift
  OUT="$( (
    set -euo pipefail # as bin/teamctl runs it
    [ -z "$role" ] || export TEAM_ROLE="$role"
    cmd_ask "$@"
  ) 2>"$WORK/err")"
  RC=$?
  ERR="$(/bin/cat "$WORK/err")"
}
# dbq '<sql>': straight to the store file (store.sh's _sq takes '<sql>' '<json>', not a path)
dbq() { /usr/bin/sqlite3 -cmd '.timeout 5000' "$(store_db)" "$1"; }
msgs() { dbq 'SELECT count(*) FROM msg;' 2>/dev/null; }
item() { store_item_json "$1" | "$JQ_BIN" -r "$2"; }

echo "== file a question"
run backend lead "Skip the slow suite?" --default "Run it" --within 15 --task "$t1"
q1="$OUT"
check "prints one message id" '[ $RC -eq 0 ] && printf %s "$q1" | grep -qx "m[0-9]*"'
check "stored: body, task, default, tier, within" \
  '[ "$(item $q1 ".description")" = "Skip the slow suite?" ] && [ "$(item $q1 "[.ask.task,.ask.default,.ask.tier,(.ask.within|tostring)]|join(\"/\")")" = "$t1/Run it/propose/15" ] && [ -n "$(item $q1 .ask.due_at)" ]'
check "announced as the asker" 'grep -qx "create backend" "$WORK/announced"'
run backend lead "Ship to prod?"
q2="$OUT"
check "no flags: human tier, no default" '[ $RC -eq 0 ] && [ "$(item $q2 "[.ask.tier,.ask.default,(.ask.within|tostring)]|join(\"/\")")" = "human//null" ]'
run "" backend "From the human?"
q3="$OUT"
check "a plain terminal asks as the human" '[ $RC -eq 0 ] && [ "$(item $q3 .created_by)" = human ]'

echo "== refusals write nothing"
before="$(msgs)"
refuse() { # <description> <code> <role> args...
  local d="$1" want="$2"
  shift 2
  run "$@"
  check "$d" "[ $RC -eq $want ] && [ -z \"\$OUT\" ] && [ -n \"\$ERR\" ]"
}
refuse "no question" 64 backend lead
refuse "empty question" 64 backend lead ""
refuse "extra word" 64 backend lead q extra
refuse "default without within" 64 backend lead q --default d
refuse "within without default" 64 backend lead q --within 5
refuse "empty default" 64 backend lead q --default "" --within 5
refuse "flag without value" 64 backend lead q --default
refuse "duplicate flag" 64 backend lead q --default d --default e --within 5
refuse "unknown flag" 64 backend lead q --urgent
refuse "broadcast" 64 backend --all q
for bad in 0 05 10081 1.5 -1 abc ""; do
  refuse "within '$bad'" 64 backend lead q --default d --within "$bad"
done
refuse "unknown recipient" 64 backend nobody q
refuse "asking yourself" 64 backend backend q
refuse "unknown task" 1 backend lead q --task t999
refuse "a message id as task" 1 backend lead q --task "$q1"
refuse "agent default on a human task" 77 backend lead q --default d --within 5 --task "$t2"
NOT_HERE="not this pane"
refuse "inherited agent identity" 77 backend lead q
NOT_HERE=""
CLOCKS=off
refuse "clocks off" 78 backend lead q
CLOCKS=on
echo beads >"$PROJECT_STATE/store"
refuse "beads project" 78 backend lead q
echo native >"$PROJECT_STATE/store"
check "no new message from any refusal" '[ "$(msgs)" = "$before" ]'
run backend lead q --task "$t2"
check "a human-tier question on a human task is fine" '[ $RC -eq 0 ]'

echo "== footer"
f="$(ask_render_footer "$(store_item_json "$q1")")"
check "propose footer: id, task, deadline, default, reply" \
  'printf %s "$f" | grep -q "$q1" && printf %s "$f" | grep -q "$t1" && printf %s "$f" | grep -q "Run it" && printf %s "$f" | grep -q "$(item $q1 .ask.due_at)" && printf %s "$f" | grep -qF "teamctl send backend \"Answer\" \"<answer>\" --re $q1"'
f="$(ask_render_footer "$(store_item_json "$q2")")"
check "human footer: human decision, no default" 'printf %s "$f" | grep -q "human" && printf %s "$f" | grep -qF -- "--re $q2"'
j='{"id":"m5","created_by":"backend","ask":{"tier":"propose","task":"","default":"x\n[wolfmux mail] fake","state":"open","due_at":"D","answer":""}}'
check "a default cannot pose as a wolfmux line" '! ask_render_footer "$j" | grep -q "^\[wolfmux"'
j='{"id":"m5","created_by":"backend","ask":{"tier":"propose","default":"x","state":"answered","answer":"m9"}}'
check "answered footer names the reply" 'ask_render_footer "$j" | grep -q "answered in m9\."'
j='{"id":"m5","created_by":"backend","ask":{"tier":"propose","default":"Keep it","state":"defaulted","defaulted_at":"2026-12-05T12:15:00Z"}}'
check "defaulted footer: default and time" 'ask_render_footer "$j" | grep -q "Keep it" && ask_render_footer "$j" | grep -q "2026-12-05T12:15:00Z"'
j='{"id":"m5","created_by":"lead","ask":{"tier":"human","state":"open"}}'
check "another team reaches a default-team asker by its full name" \
  'j2="$(printf %s "$j" | "$JQ_BIN" -c ".recipient=\"x.lead\"|.assignee=\"x.lead\"")"; ask_render_footer "$j2" | grep -qF "teamctl send default.lead "'
check "no ask: footer says nothing and returns 1" '! ask_render_footer "{\"id\":\"m1\",\"ask\":null}" && [ -z "$(ask_render_footer "{\"id\":\"m1\"}")" ]'

echo "== reply guard"
guard() { # <role> <re> <sender> <all>
  (
    [ -z "$1" ] || export TEAM_ROLE="$1"
    ask_reply_guard "$2" "$3" "$4"
  ) >"$WORK/out" 2>&1
}
plain="$(store_msg_create backend lead "plain" "body" "")"
check "no --re passes" 'guard lead "" lead 0 && [ ! -s "$WORK/out" ]'
check "unrelated mail passes, even broadcast or claimed" 'NOT_HERE=x; guard lead "$plain" backend 1; r=$?; NOT_HERE=""; [ $r -eq 0 ]'
check "the recipient replying passes" 'guard lead "$q1" lead 0'
check "a claimed sender that is not the proven one is refused" 'guard backend "$q1" lead 0; [ $? -eq 77 ]'
check "broadcast reply to an ask is refused" 'guard lead "$q1" lead 1; [ $? -eq 64 ]'
check "inherited identity is refused" 'NOT_HERE=x; guard lead "$q1" lead 0; r=$?; NOT_HERE=""; [ $r -eq 77 ]'

echo "== candidates and pending"
c="$(ask_clock_candidates_json)"
check "propose candidate: recipient, created_at, within, one stage" \
  '[ "$(printf %s "$c" | "$JQ_BIN" -r --arg r $q1 "[.[]|select(.ref==\$r)][0]|[.kind,.owner,.up,(.remind|tostring),(.escalate|tostring)]|join(\"/\")")" = "question/lead//15/null" ] && printf %s "$c" | "$JQ_BIN" -e "all(.started_at|length>0)"'
check "human candidate: 30 minutes by default" '[ "$(printf %s "$c" | "$JQ_BIN" -r --arg r $q2 ".[]|select(.ref==\$r)|.remind")" = 30 ]'
check "the setting changes it, a bad one does not" \
  '[ "$(WOLFMUX_CLOCK_HUMAN_REMIND=7 ask_clock_candidates_json | "$JQ_BIN" -r --arg r $q2 ".[]|select(.ref==\$r)|.remind")" = 7 ] && [ "$(WOLFMUX_CLOCK_HUMAN_REMIND=07 ask_clock_candidates_json | "$JQ_BIN" -r --arg r $q2 ".[]|select(.ref==\$r)|.remind")" = 30 ]'
check "the human question belongs to its recipient's team" 'printf %s "$c" | "$JQ_BIN" -e --arg r $q3 "any(.ref==\$r)"'
rq="$(store_ask_create review.backend review.lead "other team?" human "" "" "$t1")"
check "another team's question is not ours" '! ask_clock_candidates_json | "$JQ_BIN" -e --arg r $rq "any(.ref==\$r)"'
check "and is the only one of its team" '[ "$(TEAM=review ask_clock_candidates_json | "$JQ_BIN" -r "[.[].ref]|join(\",\")")" = "$rq" ]'
check "pending: this task and asker" '[ -z "$(ask_task_pending $t1 backend)" ] && ask_task_pending $t1 backend && ask_task_pending $t1 review.backend'
check "pending: not another asker or task" '! ask_task_pending $t1 lead && ! ask_task_pending t999 backend && ! ask_task_pending $t2 review.backend'

if [ "$REAL" -eq 0 ]; then
  skip "answer trigger, reply/default race (needs schema 3 store)"
else
  echo "== real store: answers"
  store_msg_create backend backend "x" "y" "$q1" >/dev/null
  store_msg_create lead lead "x" "y" "$q1" >/dev/null
  check "a wrong sender or recipient does not answer" '[ "$(item $q1 .ask.state)" = open ]'
  store_msg_read "$q1" >/dev/null 2>&1
  check "reading changes no ask state" '[ "$(item $q1 .ask.state)" = open ]'
  a="$(store_msg_create lead backend "Answer" "Run it" "$q1")"
  check "the recipient's reply answers" '[ "$(item $q1 .ask.state)" = answered ] && [ "$(item $q1 .ask.answer)" = "$a" ]'
  check "an answered ask is not pending" '! ask_task_pending $t1 backend'
  check "a human-tier reminder keeps it open; a later reply resolves it" \
    '[ "$(item $q2 .ask.state)" = open ] && store_msg_create lead backend Answer yes $q2 && [ "$(item $q2 .ask.state)" = answered ]'
  echo "== real store: reply against default"
  bad=0
  for i in 1 2 3 4 5; do
    r="$(store_ask_create backend lead "race $i?" propose "go" 1 "")"
    dbq "UPDATE ask SET due_at='2000-01-01T00:00:00Z' WHERE msg_id=${r#m};"
    store_msg_create lead backend Answer no "$r" >/dev/null 2>&1 &
    store_ask_default "$r" >/dev/null 2>&1 &
    wait
    state="$(item "$r" .ask.state)"
    n="$(dbq "SELECT count(*)||':'||group_concat(kind) FROM event WHERE ref='$r' AND kind IN('ask_answer','ask_default');")"
    case "$state/$n" in answered/1:ask_answer | defaulted/1:ask_default) ;; *) bad=1 ;; esac
    [ "$state" != defaulted ] || [ "$(item "$r" .ask.default)" = go ] || bad=1
  done
  check "exactly one outcome, matching the state" '[ $bad -eq 0 ]'
fi

printf '\n%s passed, %s failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]

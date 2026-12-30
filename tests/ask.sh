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
mail_announce() {
  printf '%s %s\n' "$1" "$3" >>"$WORK/announced"
  (_human_inbox_hook "$2")
}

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
cli() { WOLFMUX_TMUX_SOCKET="ask-test-$$" WOLFMUX_LEGACY_SOCKET="ask-old-$$" "$REPO/bin/teamctl" "$@"; }
human_index_has() { grep -q "^$1$_HI_US" "$(human_inbox_file)"; }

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

echo "== human request cards"
card="$WORK/card.json"
cat >"$card" <<'JSON'
{"kind":"question","action":"Name the project","why":"Only you can name it.","context":["The name is available.","It will appear on the dashboard."],"reply_label":"Project name","body":"Original note.\nSecond line.\n"}
JSON
before="$(msgs)"
refuse "human question needs a card" 64 backend human "Project name"
check "missing card explains the action line" 'printf %s "$ERR" | grep -qF "Start action with a verb"'
for action in null '""' '"    "' '"Name\nthe project"' '"Project name"'; do
  "$JQ_BIN" --argjson action "$action" '.action = $action' "$card" >"$WORK/invalid.json"
  refuse "invalid action $action" 64 backend human "Project name" --card-file "$WORK/invalid.json"
  check "invalid action explains the correction" 'printf %s "$ERR" | grep -qF "Start action with a verb"'
done
"$JQ_BIN" '.context[1] += "\u202e"' "$card" >"$WORK/invalid.json"
refuse "bidi in an unrelated field is refused" 64 backend human "Project name" --card-file "$WORK/invalid.json"
check "text error names the context field and limit" 'printf %s "$ERR" | grep -q "context\[1\].*110"'
refuse "lead ask has no card" 64 backend lead "Project name" --card-file "$card"
refuse "human ask cannot have two clock inputs" 64 backend human "Project name" --card-file "$card" --default "Keep it" --within 5
check "clock error says where to put the timing" 'printf %s "$ERR" | grep -qF "put deadline_at and fallback in the card"'
check "raw writer prevents filing without a card" '! store_ask_create backend human "Project name" human "" ""'
check "all card refusals wrote nothing" '[ "$(msgs)" = "$before" ]'
run backend human "Project name" --card-file "$card"
qh="$OUT"
check "valid card preserves the subject, original note and no default" \
  '[ $RC -eq 0 ] && store_item_json "$qh" | "$JQ_BIN" -e '\''.title == "Project name" and .description == "Original note.\nSecond line.\n" and .ask.tier == "human" and .ask.due_at == ""'\'''

deadline="2099-01-02T03:04:05+05:30"
"$JQ_BIN" --arg deadline "$deadline" '. + {deadline_at:$deadline,fallback:"Keep the current name"}' "$card" >"$WORK/timed.json"
refuse "human-authority task cannot have a timed card" 77 backend human "Project name" --card-file "$WORK/timed.json" --task "$t2"
run backend human "Project name" --card-file "$WORK/timed.json"
qt="$OUT"
check "timed card supplies the existing default and exact deadline" \
  '[ $RC -eq 0 ] && [ "$(item "$qt" .ask.due_at)" = "$deadline" ] && [ "$(item "$qt" .ask.default)" = "Keep the current name" ]'
clock="$(
  . "$WOLFMUX_HOME/lib/clock.sh"
  candidates="$(ask_clock_candidates_json | "$JQ_BIN" -c --arg ask "$qt" '[.[] | select(.ref == $ask)]')"
  _clock_start "$candidates" '[]' 1 1
  store_clocks_json | "$JQ_BIN" -r --arg ask "$qt" '.[] | select(.ref == $ask) | .id'
)"
check "clock starts at the card deadline with its original offset" \
  '[ "$(store_clocks_json | "$JQ_BIN" -r --arg clock "$clock" '\''.[] | select(.id == $clock) | .stage1_at'\'')" = "$deadline" ]'
check "offset deadline is due at the matching UTC instant" \
  '[ "$(store_clocks_due_json 2099-01-01T21:34:04Z | "$JQ_BIN" --arg clock "$clock" '\''any(.id == $clock)'\'')" = false ] &&
   [ "$(store_clocks_due_json 2099-01-01T21:34:05Z | "$JQ_BIN" --arg clock "$clock" '\''any(.id == $clock)'\'')" = true ]'
check "clock dispatch applies the card fallback exactly once at the deadline" \
  '(now_iso() { printf "%s\n" 2099-01-01T21:34:05Z; }; store_clock_dispatch "$clock" 1 human "Default applied" "Keep the current name" backend) &&
   [ "$(item "$qt" .ask.state)" = defaulted ] && [ "$(item "$qt" .ask.defaulted_at)" = 2099-01-01T21:34:05Z ] &&
   ! store_clock_dispatch "$clock" 1 human "Default applied" "Keep the current name" backend'

"$JQ_BIN" '.deadline_at = "2099-02-01T02:00:00.000100+02:00"' "$WORK/timed.json" >"$WORK/precise.json"
run backend human "Project name" --card-file "$WORK/precise.json"
precise="$OUT"
precise_clock="$(store_clock_set question "$precise" human "")"
check "a fractional deadline is still in the future at the preceding whole second" \
  '[ -n "$precise_clock" ] &&
   [ "$(store_clocks_due_json 2099-02-01T00:00:00Z | "$JQ_BIN" --arg clock "$precise_clock" '\''any(.id == $clock)'\'')" = false ] &&
   [ "$(store_clocks_due_json 2099-02-01T00:00:01Z | "$JQ_BIN" --arg clock "$precise_clock" '\''any(.id == $clock)'\'')" = true ]'
check "dispatch and direct default also wait past the preceding whole second" \
  '(now_iso() { printf "%s\n" 2099-02-01T00:00:00Z; }; ! store_clock_dispatch "$precise_clock" 1 human q a && ! store_ask_default "$precise") &&
   [ "$(item "$precise" .ask.state)" = open ]'

before="$(msgs)"
"$JQ_BIN" '.why = ("é" * 111)' "$card" >"$WORK/invalid.json"
refuse "a 111-code-point reason is refused without truncation" 64 backend human "Project name" --card-file "$WORK/invalid.json"
check "overlong field error identifies the reason limit" 'printf %s "$ERR" | grep -q "why.*110"'
"$JQ_BIN" '.body += "\u0000"' "$card" >"$WORK/invalid.json"
refuse "an embedded NUL in the note is refused" 64 backend human "Project name" --card-file "$WORK/invalid.json"
"$JQ_BIN" '.deadline_at = "2000-01-01T00:00:00Z"' "$WORK/timed.json" >"$WORK/invalid.json"
refuse "a past deadline is refused at the write boundary" 64 backend human "Project name" --card-file "$WORK/invalid.json"
"$JQ_BIN" 'del(.fallback)' "$WORK/timed.json" >"$WORK/invalid.json"
refuse "a deadline needs a fallback" 64 backend human "Project name" --card-file "$WORK/invalid.json"
"$JQ_BIN" '.kind="decision" | del(.reply_label) | .options=[{label:"Name it",effect:"Give it a new name"},{label:"Wait",effect:"Keep the current name"}] | .default_option_index=0' "$WORK/timed.json" >"$WORK/decision.json"
refuse "the default option must agree with the fallback" 64 backend human "Project name" --card-file "$WORK/decision.json"
check "clock and text validation refuse before writing" '[ "$(msgs)" = "$before" ]'
"$JQ_BIN" '.default_option_index=1' "$WORK/decision.json" >"$WORK/default-option.json"
run backend human "Project name" --card-file "$WORK/default-option.json"
check "the explicitly selected non-recommended option can be the default" \
  '[ $RC -eq 0 ] && [ "$(dbq "SELECT json_extract(detail, '\''$.card.default_option_index'\'') FROM event WHERE kind='\''ask_create'\'' AND ref='\''$OUT'\''")" = 1 ]'
for fraction in 1 12 123 1234 12345 123456 1234567 123456789; do
  fractional="2099-01-02T03:04:05.${fraction}+05:30"
  "$JQ_BIN" --arg date "$fractional" '.deadline_at = $date' "$WORK/timed.json" >"$WORK/fraction.json"
  PATH="/usr/bin:/bin:$PATH" run backend human "Project name" --card-file "$WORK/fraction.json"
  check "system Python accepts RFC 3339 fraction .$fraction and preserves its spelling" \
    '[ $RC -eq 0 ] && [ "$(item "$OUT" .ask.due_at)" = "$fractional" ]'
done
fractional="2099-01-02T03:04:05.12345678901234Z"
"$JQ_BIN" --arg date "$fractional" '.deadline_at = $date' "$WORK/timed.json" >"$WORK/fraction.json"
PATH="/usr/bin:/bin:$PATH" run backend human "Project name" --card-file "$WORK/fraction.json"
check "system Python preserves all fourteen fractional digits within the 35-character limit" \
  '[ $RC -eq 0 ] && [ "$(item "$OUT" .ask.due_at)" = "$fractional" ]'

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
  echo "== real store: withdraw a question"
  closed_task="$(new_task backend)"
  withdrawal="$(store_ask_create backend lead 'Should we keep going?' propose 'Continue' 5 "$closed_task")"
  clock="$(store_clock_set question "$withdrawal" lead 5 10 backend 2000-01-01T00:00:00Z)"
  store_task_close "$closed_task" 'Task finished' '' lead force
  check 'a question and its clock remain open when its task closes' \
    'ask_task_pending "$closed_task" backend && [ "$(store_clocks_json question "$withdrawal" | "$JQ_BIN" length)" = 1 ]'
  run lead --withdraw "$withdrawal" 'Decided for the worker'
  check 'the team lead who received a worker question cannot withdraw it' \
    '[ "$RC" = 77 ] && [[ "$ERR" = *"Only the asker"* ]] && [ "$(item "$withdrawal" .ask.state)" = open ]'
  CALLER_TEAM_STUB=review run backend --withdraw "$withdrawal" 'Same role, wrong team'
  check 'a matching role name in a different team cannot withdraw it' '[ "$RC" = 77 ]'
  NOT_HERE=detached run backend --withdraw "$withdrawal" 'Unproven caller'
  check 'inherited identity cannot withdraw a question' '[ "$RC" = 77 ]'
  run backend --withdraw "$withdrawal" $' \t\n'
  check 'withdrawal requires a nonblank reason' \
    '[ "$RC" = 64 ] && [ "$(item "$withdrawal" .ask.state)" = open ]'
  run backend --withdraw "$a" 'Ordinary reply'
  check 'an ordinary message is a missing question, distinct from a failed write' \
    '[ "$RC" = 5 ] && [[ "$ERR" = *"No such question"* ]]'
  run backend --withdraw "$q1" 'Already answered'
  check 'an answered question stays answered' \
    '[ "$RC" = 3 ] && [[ "$ERR" = *"already closed"* ]] && [ "$(item "$q1" .ask.answer)" = "$a" ]'
  reason=$'We finished the task.\nKeep the "original" question in the record.'
  dbq "CREATE TRIGGER refuse_withdrawal BEFORE UPDATE OF state ON ask WHEN NEW.msg_id=${withdrawal#m}
    BEGIN SELECT RAISE(ABORT,'fixture write failure'); END;"
  run backend --withdraw "$withdrawal" "$reason"
  check 'a failed store write leaves the question open and reports a store failure' \
    '[ "$RC" = 1 ] && [[ "$ERR" = *"Could not withdraw question $withdrawal"* ]] &&
      [[ "$ERR" != *"No such question"* ]] && [ "$(item "$withdrawal" .ask.state)" = open ]'
  dbq 'DROP TRIGGER refuse_withdrawal;'
  CLOCKS=off run backend --withdraw "$withdrawal" "$reason"
  check 'the asker can withdraw with clocks off, and the reason, actor and time survive' \
    '[ "$RC" = 0 ] && [[ "$OUT" = *"Withdrew question $withdrawal"* ]] &&
      store_item_json "$withdrawal" | "$JQ_BIN" -e --arg reason "$reason" '\''
        .ask.state == "withdrawn" and .ask.withdrawal.by == "backend" and
        (.ask.withdrawal.at | endswith("Z")) and .ask.withdrawal.reason == $reason and
        .ask.answer == "" and .ask.answered_at == "" and .ask.defaulted_at == ""'\'''
  check 'the question record shows the withdrawal and its reason' \
    'rendered="$(ask_render_footer "$(store_item_json "$withdrawal")")" &&
      [[ "$rendered" = *"withdrawn by backend at "*"$reason" ]]'
  check 'the original question disappears from unread mail, open asks and clock candidates' \
    '[ "$(item "$withdrawal" .status)" = closed ] &&
      store_native_inbox_json lead | "$JQ_BIN" -e --arg id "$withdrawal" "all(.id != \$id)" &&
      ! ask_task_pending "$closed_task" backend &&
      ask_clock_candidates_json | "$JQ_BIN" -e --arg id "$withdrawal" "all(.ref != \$id)"'
  check 'withdrawal stops both due clock stages without reminders or escalation' \
    '[ "$(store_clocks_json question "$withdrawal" | "$JQ_BIN" length)" = 0 ] &&
      [ "$(dbq "SELECT stop_why FROM clock WHERE id=${clock#c};")" = withdrawn ] &&
      before="$(msgs)" && ! store_clock_dispatch "$clock" 1 lead reminder body &&
      ! store_clock_dispatch "$clock" 2 backend escalation body && [ "$(msgs)" = "$before" ]'
  run backend --withdraw "$withdrawal" 'Duplicate withdrawal'
  check 'a second withdrawal is refused, and a later reply remains ordinary mail' \
    '[ "$RC" = 3 ] && [[ "$ERR" = *"already closed"* ]] &&
      store_msg_create lead backend Answer late "$withdrawal" >/dev/null &&
      [ "$(item "$withdrawal" .ask.state)" = withdrawn ] &&
      [ "$(dbq "SELECT group_concat(kind) FROM event WHERE ref='\''$withdrawal'\'' AND kind IN('\''ask_withdraw'\'','\''ask_answer'\'','\''ask_default'\'');")" = ask_withdraw ]'
  human_question="$(store_ask_create "$WOLFMUX_HUMAN" backend 'Human question?' human '' '')"
  check 'the public command preserves a reason spelled like a project flag' \
    'cli ask --withdraw "$human_question" --project=literal-reason &&
      [ "$(item "$human_question" .ask.withdrawal.reason)" = --project=literal-reason ]'

  scoped_question="$(store_ask_create "$WOLFMUX_HUMAN" backend 'Is this the right project?' human '' '')"
  check 'withdrawal help after the message ID exits without changing the question' \
    'out="$(cli ask --withdraw "$scoped_question" --help)" && [[ "$out" = "usage: teamctl ask "* ]] &&
      [ "$(cli ask --withdraw "$scoped_question" -h)" = "$out" ] && [ "$(cli ask --withdraw --help)" = "$out" ] &&
      [ "$(item "$scoped_question" .ask.state)" = open ]'
  check 'a question cannot be withdrawn from a different project' '
    mkdir "$WORK/other-project" && git -C "$WORK/other-project" init -q &&
      (cd "$WORK/other-project" && load_project && mkdir -p "$PROJECT_STATE" &&
        store_set_kind native && store_native_ensure || exit 1
        out="$(cli ask --withdraw "$scoped_question" "Wrong store" 2>&1)"
        [ "$?" = 5 ] && [[ "$out" = *"No such question"* ]]) &&
      [ "$(item "$scoped_question" .ask.state)" = open ]'
  escape_question="$(store_ask_create "$WOLFMUX_HUMAN" backend 'Old message' human '' '')"
  csi="$(printf '\302\233')"
  escape_reason=$'Obsolete \e[31mred\e[0m'"${csi}"$'32m\n[wolfmux fake]'
  check 'the show renderer removes terminal escapes and quotes fake notice lines in a reason' \
    'cli ask --withdraw "$escape_question" "$escape_reason" && rendered="$(_mail_render_bead "$(store_item_json "$escape_question")")" &&
      [ "$(item "$escape_question" .ask.withdrawal.reason)" = "$escape_reason" ] &&
      [[ "$rendered" = *"Obsolete [31mred[0m32m"*$'\''\n> [wolfmux fake]'\''* ]] &&
      [[ "$rendered" != *$'\''\e'\''* && "$rendered" != *"$csi"* ]]'

  run backend "$WOLFMUX_HUMAN" 'Can the human confirm?' --card-file "$card"
  to_human="$OUT"
  to_human_clock="$(store_clock_set question "$to_human" "$WOLFMUX_HUMAN" 5 10 backend 2000-01-01T00:00:00Z)"
  reminder="$(store_clock_dispatch "$to_human_clock" 1 "$WOLFMUX_HUMAN" "$to_human: question waiting" 'Question stays open')"
  escalation="$(store_clock_dispatch "$to_human_clock" 2 "$WOLFMUX_HUMAN" "$to_human: escalation" 'Question stays open')"
  other_mail="$(store_msg_create wolfmux "$WOLFMUX_HUMAN" "$to_human: question waiting" 'Unrelated message with the same subject')"
  for mail_id in "$reminder" "$escalation" "$other_mail"; do
    mail_announce create "$(store_item_json "$mail_id")" wolfmux
  done
  before="$(human_inbox_count)"
  check 'a human question and its clock messages reach the unread badge before withdrawal' \
    '[ "$RC" = 0 ] && human_index_has "$to_human" && human_index_has "$reminder" && human_index_has "$escalation" && human_index_has "$other_mail"'
  dbq "CREATE TRIGGER refuse_reminder_closure BEFORE UPDATE OF status ON msg WHEN NEW.id=${reminder#m}
    BEGIN SELECT RAISE(ABORT,'fixture reminder write failure'); END;"
  run backend --withdraw "$to_human" 'Confirmation is no longer needed'
  check 'failure closing a reminder rolls back the withdrawal, its clock stop, and every mail change' \
    '[ "$RC" = 1 ] && [ "$(item "$to_human" .ask.state)" = open ] &&
      [ "$(store_clocks_json question "$to_human" | "$JQ_BIN" length)" = 1 ] &&
      [ "$(item "$to_human" .status)" = open ] && [ "$(item "$reminder" .status)" = open ] &&
      [ "$(item "$escalation" .status)" = open ] && [ "$(human_inbox_count)" = "$before" ]'
  dbq 'DROP TRIGGER refuse_reminder_closure;'
  run backend --withdraw "$to_human" 'Confirmation is no longer needed'
  check 'withdrawal closes the recorded reminder and escalation, while same-subject mail stays open' \
    '[ "$RC" = 0 ] && [ "$(item "$reminder" .status)" = closed ] && [ "$(item "$escalation" .status)" = closed ] &&
      [ "$(item "$other_mail" .status)" = open ]'
  check 'withdrawal removes the question and its clock messages from the human inbox index' \
    '[ "$(human_inbox_count)" = "$((before - 3))" ] &&
      ! human_index_has "$to_human" && ! human_index_has "$reminder" && ! human_index_has "$escalation" && human_index_has "$other_mail"'

  run backend "$WOLFMUX_HUMAN" 'Question answered before withdrawal' --card-file "$card"
  answered_first="$OUT"
  answered_clock="$(store_clock_set question "$answered_first" "$WOLFMUX_HUMAN" 5 '' '' 2000-01-01T00:00:00Z)"
  answered_reminder="$(store_clock_dispatch "$answered_clock" 1 "$WOLFMUX_HUMAN" "$answered_first: question waiting" 'Question stays open')"
  reply="$(store_msg_create "$WOLFMUX_HUMAN" backend Answer yes "$answered_first")"
  run backend --withdraw "$answered_first" 'Too late'
  check 'an answer filed first prevents withdrawal and leaves its reminder alone' \
    '[ "$RC" = 3 ] && [ "$(item "$answered_first" .ask.answer)" = "$reply" ] && [ "$(item "$answered_reminder" .status)" = open ]'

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

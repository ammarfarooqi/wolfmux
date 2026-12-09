#!/bin/bash
# jobs.sh: work that belongs to a ROLE, not to one conversation (t82, ADR-0047; issues #110 #106 #108).
#   #110 role-owned recurring jobs: teamctl job add/list/remove, kept across restart and rotation,
#       shown in status, and a restart that names what the old conversation had running.
#   #106 teamctl wait: a read-only blocking wait for mail, with a timeout; mail --peek never marks read.
#   #108 worker-context per role: spawn --context, policy worker-context --role, full only from the
#       human's terminal, and a warning when a task names a connector its worker does not have.
#
# Checks marked [keep] pass on v1.29.3 and must keep passing. Checks marked [#nn] fail on v1.29.3
# until the build of that issue lands.
#
# Fully isolated: its own tmux server (tmux -L), its own state directory, a throwaway git
# repository, a throwaway ~/.claude, the stub agent instead of a real CLI, the native store.
# Run it with a short TMPDIR, e.g. TMPDIR=/tmp/jobs-t tests/jobs.sh
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/wolfmux-jobs-test.XXXXXX")"
export WOLFMUX_HOME="$REPO/config/wolfmux"
export WOLFMUX_BIN_DIR="$REPO/bin"
export WOLFMUX_DATA="$WORK/data"
export WOLFMUX_TMUX_SOCKET="wolfmux-jobstest-$$"
export WOLFMUX_LAUNCHER_FABLE="$REPO/tests/stub-agent"
export WOLFMUX_CLAUDE_PROJECTS="$WORK/claude-projects"
export WOLFMUX_CODEX_SESSIONS="$WORK/codex-sessions"
export WOLFMUX_NOTIFY=off WOLFMUX_SPLASH=off WOLFMUX_HUMAN=human
unset WOLFMUX_ROOT TEAM_ROLE BEADS_ACTOR WOLFMUX_IDENTITY WOLFMUX_METERED TMUX TMUX_PANE WOLFMUX_STORE BEADS_DIR
unset WOLFMUX_TEAM WOLFMUX_TEAM_ARG WOLFMUX_SESSION WOLFMUX_WORKTREE WOLFMUX_BRANCH WOLFMUX_MODEL WOLFMUX_EXTRA_SETTINGS WOLFMUX_RUN_DIR
unset WOLFMUX_WORKER_CONTEXT WOLFMUX_LEAD_CONTEXT WOLFMUX_CONTEXT_EXCLUDE
# teamctl: you, at your own terminal (no TEAM_ROLE). as <role>: that agent, from inside its own
# pane (tests/in-pane: the pane proof is the real one, a bare TEAM_ROLE would only be a claim).
# Run the suite from a plain terminal, or detached from any agent pane: started from an agent's
# pane, bare teamctl is that agent (caller_resolve walks the process tree).
teamctl() { "$REPO/tests/in-pane" "$@"; }
# human <args>: teamctl as if typed in the human's own terminal: a COPY of the tree whose operator.sh
# says yes (tests/anywhere.sh does the same). The plain teamctl above runs as an agent would.
HTREE="$WORK/tree"
/bin/mkdir -p "$HTREE"
/bin/cp -R "$REPO/bin" "$REPO/config" "$HTREE/"
printf '\noperator_is_human() { return 0; }\noperator_confirm() { return 0; }\n' >>"$HTREE/config/wolfmux/lib/operator.sh"
human() { WOLFMUX_HOME="$HTREE/config/wolfmux" WOLFMUX_BIN_DIR="$HTREE/bin" "$HTREE/bin/teamctl" "$@" </dev/null; }
as() { local who="$1"; shift; BEADS_ACTOR="$who" WOLFMUX_IDENTITY="$who" TEAM_ROLE="$who" "$REPO/tests/in-pane" "$@"; }

passed=0
failed=0
expected=0
unexpected=0
# A check tagged [#110] or [#108] tests a feature that is not built yet (t82). It is EXPECTED to fail:
# it prints XFAIL and does not count as a failure. If one starts to PASS the feature has landed:
# it prints UNEXPECTED PASS (loudly) so the tag is removed and the check becomes a [keep].
check() { # <description> <command string>
  local xf=0
  case "$1" in "[#110]"* | "[#108]"*) xf=1 ;; esac
  if eval "$2" >/dev/null 2>&1; then
    if [ "$xf" -eq 1 ]; then
      unexpected=$((unexpected + 1))
      printf '  UNEXPECTED PASS  %s   <-- the feature landed: remove the [#nn] tag\n' "$1"
    else
      passed=$((passed + 1))
      printf '  pass  %s\n' "$1"
    fi
  elif [ "$xf" -eq 1 ]; then
    expected=$((expected + 1))
    printf '  XFAIL (expected, not built)  %s\n' "$1"
  else
    failed=$((failed + 1))
    printf '  FAIL  %s\n' "$1"
  fi
}

cleanup() {
  tmux -L "$WOLFMUX_TMUX_SOCKET" kill-server >/dev/null 2>&1
  /bin/rm -f "${TMUX_TMPDIR:-/tmp}/tmux-$(id -u)/$WOLFMUX_TMUX_SOCKET"
  /bin/rm -rf "$WORK"
}
trap cleanup EXIT

FAKE_CLAUDE="$WORK/claude-home"
/bin/mkdir -p "$FAKE_CLAUDE/plugins" "$WOLFMUX_CLAUDE_PROJECTS/fake"
printf '%s\n' '{"enabledPlugins":{"alpha@market":true}}' >"$FAKE_CLAUDE/settings.json"
export CLAUDE_CONFIG_DIR="$FAKE_CLAUDE"

PROJECT="$WORK/project"
/bin/mkdir -p "$PROJECT"
cd "$PROJECT" || exit 1
git init -q -b main
echo "hello" >README.md
git add -A
git -c user.name=test -c user.email=test@example.invalid commit -qm "initial commit"

settings_of() { find "$WOLFMUX_DATA/state" -path "*settings/$1.json" -not -path "*/teams/*" | head -1; }
session_of() { teamctl status --json 2>/dev/null | jq -r --arg r "$1" '[.. | objects | select(.role? == $r) | .session_id // empty][0] // empty'; }
OUT="$WORK/out"

echo "== setup: a lead and two workers (stub agents), native store =="
teamctl start fable --no-attach >/dev/null 2>&1
sleep 1
teamctl spawn qa fable --no-kickoff >/dev/null 2>&1
teamctl spawn docs fable --no-kickoff >/dev/null 2>&1
sleep 2
check "[keep] setup: both workers have a settings file" '[ -r "$(settings_of qa)" ] && [ -r "$(settings_of docs)" ]'

echo "== #110 role-owned recurring jobs =="
check "[#110] job add: the lead adds a recurring job for qa (every 10m, a prompt)" \
  'teamctl job add qa --every 10m --name sweep --prompt "Run the sweep and report." >"$OUT" 2>&1'
check "[#110] job list: names the job, its role, its interval and its next run" \
  'teamctl job list >"$OUT" 2>&1 && grep -q "qa" "$OUT" && grep -q "sweep" "$OUT" && grep -q "10m" "$OUT" && grep -Eiq "next" "$OUT"'
check "[#110] job list --json: one job, owned by the role (not by a conversation id)" \
  'teamctl job list --json | jq -e "length == 1 and .[0].role == \"qa\" and .[0].name == \"sweep\" and (has(\"session_id\") | not)"'
check "[#110] status: the role row carries its jobs" \
  'teamctl status --json | jq -e "[.. | objects | select(.role? == \"qa\") | .jobs // empty | .[]? | select(.name == \"sweep\")] | length >= 1"'
check "[#110] job add: a worker may not add a job for another role (exit 77)" \
  'as docs job add qa --every 5m --name bad --prompt x >/dev/null 2>&1; [ $? -eq 77 ]'
check "[#110] job add: nonsense intervals are refused (exit 64), and under 1m too" \
  'teamctl job add qa --every soon --name x --prompt x >/dev/null 2>&1; a=$?; teamctl job add qa --every 10s --name y --prompt x >/dev/null 2>&1; [ $a -eq 64 ] && [ $? -eq 64 ]'
teamctl restart qa >/dev/null 2>&1
sleep 2
check "[#110] restart: the job is still there, owned by the role" \
  'teamctl job list --json | jq -e "[.[] | select(.role == \"qa\" and .name == \"sweep\")] | length == 1"'
check "[#110] a due job files one notice for its role, with the prompt as the body (no typing, no new message per tick)" \
  'teamctl _job-tick --now-plus 11m >/dev/null 2>&1; as qa mail --peek >"$OUT" 2>&1; [ "$(grep -c "Run the sweep and report." "$OUT")" = 1 ]'
check "[#110] job remove: gone from list and status" \
  'teamctl job remove qa sweep >/dev/null 2>&1 && [ "$(teamctl job list --json | jq length)" = 0 ]'

echo "== #110 what the old conversation had running, reported on restart =="
# A transcript for qa's current conversation: one session cron and one background shell were started
# (CronCreate, Bash run_in_background) and one Monitor; nothing deleted them.
SID="$(session_of qa)"
if [ -n "$SID" ]; then
  {
    printf '%s\n' '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t1","name":"CronCreate","input":{"cron":"*/5 * * * *","prompt":"check the deploy","recurring":true}}]}}'
    printf '%s\n' '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t2","name":"Bash","input":{"command":"while sleep 15; do teamctl inbox qa; done","run_in_background":true}}]}}'
    printf '%s\n' '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t3","name":"Monitor","input":{"command":"tail -f build.log"}}]}}'
  } >"$WOLFMUX_CLAUDE_PROJECTS/fake/$SID.jsonl"
fi
teamctl restart qa >"$OUT" 2>&1
sleep 2
check "[#110] restart (fresh): says what was dropped: 1 cron, 1 background shell, 1 monitor" \
  '[ -n "$SID" ] && grep -Eq "dropped.*1 cron" "$OUT" && grep -Eq "1 background" "$OUT" && grep -Eq "1 monitor" "$OUT"'
check "[#110] restart (fresh): the restarted role is told too, by a notice that names the cron prompt" \
  'as qa mail --peek 2>/dev/null | grep -q "check the deploy"'

echo "== #106 mail --peek and teamctl wait =="
check "[keep] mail --peek shows a message twice and never marks it read" \
  'as lead send qa "Peek me" "peekbody" >/dev/null 2>&1; sleep 1; o1="$(as qa mail --peek)"; o2="$(as qa mail --peek)"; printf "%s" "$o1" | grep -q "Peek me" && printf "%s" "$o2" | grep -q "Peek me"'
as qa mail >/dev/null 2>&1 # read what is there, so wait starts from an empty inbox
check "[#106] wait: nothing arrives, it ends at its timeout with exit 124 and prints nothing" \
  's=$(date +%s); out="$(as qa wait --timeout 3s 2>/dev/null)"; rc=$?; e=$(( $(date +%s) - s )); [ $rc -eq 124 ] && [ -z "$out" ] && [ $e -ge 2 ] && [ $e -le 10 ]'
check "[#106] wait: a message that arrives while waiting is printed once, exit 0, well before the timeout" \
  '( sleep 2; as lead send qa "Wake up" "wakebody" >/dev/null 2>&1 ) & s=$(date +%s); out="$(as qa wait --timeout 60s 2>/dev/null)"; rc=$?; e=$(( $(date +%s) - s )); [ $rc -eq 0 ] && [ "$(printf "%s" "$out" | grep -c "Wake up")" = 1 ] && [ $e -le 20 ]'
check "[#106] wait never marks read: the message is still unread mail afterwards" \
  'as qa mail --peek | grep -q "Wake up"'
check "[#106] wait --from: a message from someone else does not end it" \
  'as qa mail >/dev/null 2>&1; ( sleep 1; as docs send qa "Noise" "x" >/dev/null 2>&1 ) & out="$(as qa wait --from lead --timeout 4s 2>/dev/null)"; [ $? -eq 124 ] && ! printf "%s" "$out" | grep -q Noise'
# ADR-0047 as built (t83): the <message-id> argument of the first draft is dropped, not built.
# So wait given a message id is a usage error (exit 64), and waits for nothing.
MID="$(as qa send lead "Question" "need an answer" 2>/dev/null | grep -Eo "m[0-9]+" | head -1)"
check "[#106] wait <message-id>: not built (ADR-0047, t83): refused as a usage error, exit 64" \
  '[ -n "$MID" ]; out="$(as qa wait "$MID" --timeout 3s 2>&1)"; [ $? -eq 64 ]'
check "[#106] wait: a timeout above the cap (60m) is refused (exit 64)" \
  'out="$(as qa wait --timeout 2h 2>&1)"; [ $? -eq 64 ] && printf "%s" "$out" | grep -q "60m"'

echo "== #108 worker-context per role =="
check "[keep] trim (the default): the worker's claude.ai connectors are off" \
  'jq -e ".env.ENABLE_CLAUDEAI_MCP_SERVERS == \"false\"" "$(settings_of qa)"'
check "[#108] spawn --context full: only that role gets the connectors, the others stay trimmed" \
  'human spawn comms fable --no-kickoff --context full >/dev/null 2>&1; sleep 2; jq -e "(.env | has(\"ENABLE_CLAUDEAI_MCP_SERVERS\") | not)" "$(settings_of comms)" && jq -e ".env.ENABLE_CLAUDEAI_MCP_SERVERS == \"false\"" "$(settings_of qa)"'
check "[#108] policy worker-context <v> --role <r>: stored per role and shown in status" \
  'teamctl policy worker-context lean --role docs >/dev/null 2>&1 && teamctl status --json | jq -e "[.. | objects | select(.role? == \"docs\") | .context // empty][0] == \"lean\""'
check "[keep] a worker may not change its own context (exit 77)" \
  'as docs policy worker-context full --role docs >/dev/null 2>&1; [ $? -eq 77 ]'
check "[#108] full (the human's connectors) is not set from an agent's pane: it needs the human's terminal" \
  'out="$(as lead policy worker-context full 2>&1)"; [ $? -ne 0 ] && printf "%s" "$out" | grep -Eiq "human|terminal|operator"'
check "[#108] spawn --context full from an agent's pane is refused the same way, and no comms2 is started" \
  'out="$(as lead spawn comms2 fable --no-kickoff --context full 2>&1)"; [ $? -ne 0 ] && printf "%s" "$out" | grep -Eiq "human|terminal|operator" && ! teamctl status --json | jq -e "[.. | objects | select(.role? == \"comms2\")] | length > 0"'
check "[#108] a task that names a connector, for a trimmed worker, warns the sender at once and notes it on the task" \
  'out="$(teamctl task qa "Slack sweep" -d "Read the #eng channel with the Slack connector and summarise." 2>&1)"; printf "%s" "$out" | grep -Eiq "warn.*connector|connector.*(not|lacks|no )" && id="$(printf "%s" "$out" | grep -Eo "t[0-9]+" | head -1)" && teamctl show "$id" | grep -Eiq "connector"'
check "[keep] the same task for a full-context role gives no warning" \
  'out="$(teamctl task comms "Slack sweep 2" -d "Read the #eng channel with the Slack connector." 2>&1)"; ! printf "%s" "$out" | grep -Eiq "warn.*connector"'

# The number of expected-fail checks is written down (t111 round 2): a new real check that is given the
# tag by mistake, or a tag that is dropped, changes the count and fails here. When a feature lands and
# its tag comes off, lower this number in the same commit.
EXPECTED_XFAIL=16
if [ "$((expected + unexpected))" -ne "$EXPECTED_XFAIL" ]; then
  failed=$((failed + 1))
  printf '  FAIL  the suite holds %d tagged checks (%d expected-fail + %d unexpected pass); it says %d. Check the [#nn] tags.\n' "$((expected + unexpected))" "$expected" "$unexpected" "$EXPECTED_XFAIL"
fi
if [ "$unexpected" -ne 0 ]; then
  # a stale tag must not survive a green gate: the suite itself ends non-zero
  printf '  FAIL  UNEXPECTED PASS: %d check(s) tagged [#nn] now pass. Remove their tag.\n' "$unexpected"
  failed=$((failed + 1))
fi
printf '\n%d passed, %d failed, %d expected-fail (not built: #110 #108), %d unexpected-pass\n' "$passed" "$failed" "$expected" "$unexpected"
[ "$failed" -eq 0 ]

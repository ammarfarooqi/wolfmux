#!/bin/bash
# lead-rotate.sh - tests for the lead rotation of release 1b (lib/rotate.sh, lib/inbox.sh): a Claude
# lead over policy context-budget gets a fresh conversation at its turn end, under policy
# lead-rotation auto; what refuses it; what a half-way failure leaves behind.
#
# Isolated: its own tmux server (socket wolfmux-leadrot-<pid>), state directory, throwaway git
# repository, native store, no bd, no model call. The lead runs a stub written below: it starts a
# conversation (a transcript and the SessionStart hook, as Claude Code does), then echoes its pane.
#
#   tests/lead-rotate.sh
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/wolfmux-leadrot.XXXXXX")"
WORK="$(cd "$WORK" && pwd -P)"
export WOLFMUX_HOME="$REPO/config/wolfmux"
export WOLFMUX_BIN_DIR="$REPO/bin"
export WOLFMUX_DATA="$WORK/data"
export WOLFMUX_TMUX_SOCKET="wolfmux-leadrot-$$"
export WOLFMUX_LAUNCHER_GLM53="$WORK/lead-stub" # the workers get tests/stub-agent from it
export WOLFMUX_CLAUDE_PROJECTS="$WORK/claude-projects"
export WOLFMUX_CODEX_SESSIONS="$WORK/codex-sessions"
unset WOLFMUX_ROOT TEAM_ROLE BEADS_ACTOR WOLFMUX_NOTIFY WOLFMUX_SPLASH WOLFMUX_METERED TMUX TMUX_PANE BEADS_DIR
unset WOLFMUX_TEAM WOLFMUX_TEAM_ARG WOLFMUX_SESSION WOLFMUX_WORKTREE WOLFMUX_BRANCH WOLFMUX_MODEL WOLFMUX_EXTRA_SETTINGS WOLFMUX_RUN_DIR
unset WOLFMUX_WORKER_ROTATION WOLFMUX_CONTEXT_ROTATE WOLFMUX_CONTEXT_WARN WOLFMUX_ROTATE_WAIT WOLFMUX_LEAD_ROTATION WOLFMUX_CONTEXT_BUDGET
unset WOLFMUX_INBOX_CLIENT_LIST
export WOLFMUX_NOTIFY=off WOLFMUX_SPLASH=off WOLFMUX_NUDGE_TYPE=off
export WOLFMUX_LEAD_ROTATE_SETTLE=1 WOLFMUX_LEAD_SWAP_WAIT=8 WOLFMUX_ROTATE_WAIT=6
export WOLFMUX_LEAD_ROTATE_BACKOFF=0 # no wait after refusals in a row, but where a check sets one
teamctl() { "$REPO/bin/teamctl" "$@"; }
JQ="$(command -v jq)"
REALTMUX="$(command -v tmux)"

passed=0
failed=0
check() { # <description> <command string>, in a subshell
  if (eval "$2") >"$WORK/check.out" 2>&1; then
    passed=$((passed + 1))
    printf '  pass  %s\n' "$1"
  else
    failed=$((failed + 1))
    printf '  FAIL  %s\n' "$1"
    /usr/bin/sed 's/^/        /' "$WORK/check.out" | /usr/bin/head -n 12
  fi
}
cleanup() {
  if [ -n "${KEEP:-}" ]; then echo "kept $WORK"; return 0; fi
  "$REALTMUX" -L "$WOLFMUX_TMUX_SOCKET" kill-server >/dev/null 2>&1
  /bin/rm -f "${TMUX_TMPDIR:-/tmp}/tmux-$(id -u)/$WOLFMUX_TMUX_SOCKET"
  /bin/rm -rf "$WORK"
}
trap cleanup EXIT
poll() { local i; for i in $(seq 1 60); do eval "$1" >/dev/null 2>&1 && return 0; sleep 0.25; done; return 1; }

lead_mail_has() { poll "TEAM_ROLE=lead BEADS_ACTOR=lead \"\$REPO/tests/in-pane\" mail --peek 2>/dev/null | grep -q \"$1\""; } # the lead reads its own unread mail, from its pane, until the line shows

# The lead's stand-in. Mode file: ok (a start that reports itself), delay (the same, 3 s later),
# exit (dies at start), silent (runs, never reports a start).
/bin/mkdir -p "$WORK/claude-projects/stub" "$WORK/fault"
/bin/cat >"$WORK/lead-stub" <<EOF
#!/bin/bash
[ "\${TEAM_ROLE:-}" = lead ] || exec "$REPO/tests/stub-agent" "\$@"
sid="" resumed="" prev=""
for a in "\$@"; do
  [ "\$prev" != "--session-id" ] || sid="\$a"
  [ "\$prev" != "--resume" ] || resumed="\$a"
  prev="\$a"
done
mode="\$(/bin/cat "$WORK/stub-mode" 2>/dev/null || echo ok)"
[ -z "\$resumed" ] || mode=resumed
echo "LEADSTUB pid=\$\$ sid=\${sid:-none} resumed=\${resumed:-none} mode=\$mode" >>"$WORK/stub.log"
echo "LEADSCREEN chat of \${sid:-\$resumed}"
case "\$mode" in
  exit) exit 3 ;;
  silent | resumed) . "$REPO/tests/in-pane-server"; exec /bin/cat ;;
  delay) sleep 3 ;;
  slow) sleep 12 ;;
esac
if [ -n "\$sid" ]; then
  t="$WORK/claude-projects/stub/\$sid.jsonl"
  [ -e "\$t" ] || printf '{"type":"assistant","message":{"usage":{"input_tokens":1000,"cache_read_input_tokens":0,"cache_creation_input_tokens":0}}}\n' >"\$t"
  printf '{"source":"startup","session_id":"%s","transcript_path":"%s"}' "\$sid" "\$t" |
    "$REPO/bin/teamctl" _hook SessionStart >"$WORK/start-\$sid.json" 2>&1
fi
# the request server of tests/in-pane, so a check's TEAM_ROLE=lead teamctl runs in this pane
. "$REPO/tests/in-pane-server"
exec /bin/cat
EOF
/bin/chmod 755 "$WORK/lead-stub"
# A tmux in front of the real one: with fault/respawn it fails respawn-pane; with fault/noop it says
# yes to respawn-pane and does nothing (the pane keeps the old process: a step after it finds that).
/bin/mkdir -p "$WORK/bin"
/bin/cat >"$WORK/bin/tmux" <<EOF
#!/bin/bash
case " \$* " in
  *" respawn-pane "*)
    [ ! -e "$WORK/fault/respawn" ] || exit 1
    [ ! -e "$WORK/fault/noop" ] || exit 0
    if [ -e "$WORK/fault/respawn2" ]; then # the first respawn goes through, every later one fails
      [ ! -e "$WORK/fault/respawn2.used" ] || exit 1
      : >"$WORK/fault/respawn2.used"
    fi
    ;;
  *" #{pane_pid} "*) [ ! -e "$WORK/fault/nopid" ] || exit 1 ;;
esac
exec "$REALTMUX" "\$@"
EOF
/bin/chmod 755 "$WORK/bin/tmux"

PROJ="$WORK/proj"
/bin/mkdir -p "$PROJ"
cd "$PROJ" || exit 1
git init -q -b main
echo hello >README.md
git add -A
git -c user.name=t -c user.email=t@example.invalid commit -qm "initial commit"
WOLFMUX_STORE=native teamctl start glm53 --no-attach --skip-beads >/dev/null 2>&1 || WOLFMUX_STORE=native teamctl start glm53 --no-attach >/dev/null 2>&1
teamctl spawn w1 glm53 >/dev/null 2>&1
sleep 1

record() { "$JQ" -r --arg f "$2" '.[$f] // empty' "$(find "$WOLFMUX_DATA" -path "*/agents/$1.json" | head -1)"; }
RL="$(find "$WOLFMUX_DATA" -type d -path "*/run/lead" | head -1)"
STATE="${RL%/run/lead}"
DB="$(find "$WOLFMUX_DATA" -name '*.db' -path "*store*" | head -1)"
[ -n "$DB" ] || DB="$(find "$WOLFMUX_DATA" -name '*.db' | head -1)"
meta() { "$JQ" -r --arg f "$1" '.[$f] // empty' "$STATE/meta.json"; }
sid() { record lead session_id; }
tr_of() { printf '%s/claude-projects/stub/%s.jsonl' "$WORK" "$1"; }
tokens() { # <session> <n>: the conversation's last answer saw <n> tokens
  printf '{"type":"assistant","message":{"usage":{"input_tokens":%s,"cache_read_input_tokens":0,"cache_creation_input_tokens":0}}}\n' "$2" >>"$(tr_of "$1")"
}
stop_json() { # <hook-json>: the lead's Stop hook from its pane, with this input
  printf '%s' "$1" |
    PATH="$WORK/bin:$PATH" TEAM_ROLE=lead BEADS_ACTOR=lead WOLFMUX_TEAM=default WOLFMUX_INBOX_CLIENTS=0 WOLFMUX_ROOT="$PROJ" \
      WOLFMUX_RUN_DIR="$RL" WOLFMUX_MODEL=glm53 "$REPO/tests/in-pane" _hook Stop
}
stop() { # [session]: the lead's turn ends (the Stop hook from its pane)
  local s="${1:-$(sid)}"
  stop_json "$(printf '{"session_id":"%s","transcript_path":"%s"}' "$s" "$(tr_of "$s")")"
}
settled() { poll "[ ! -e \"$RL/rotate.lock\" ]"; }
started() { grep -c "mode=ok\|mode=delay" "$WORK/stub.log" 2>/dev/null || echo 0; }
approval() { # <id> <status>
  /bin/mkdir -p "$STATE/approvals"
  "$JQ" -n --arg id "$1" --arg s "$2" '{id:$id, role:"w1", tool:"Bash", status:$s, created_epoch:1}' >"$STATE/approvals/$1.json"
}
unread() { /usr/bin/sqlite3 "$DB" "select status from msg where id=${1#m};" 2>/dev/null; }
ctx_of() { "$JQ" -r '.hookSpecificOutput.additionalContext // empty' "$1" 2>/dev/null; }
send_lead() { teamctl send lead "$1" "$2" 2>/dev/null | grep -oE 'm[0-9]+' | head -1; }
new_task() { teamctl task w1 "$1" -d "body of $1" 2>/dev/null | tail -1 | sed -E 's/^task ([^ ]+) ->.*/\1/'; }
sum() { /sbin/md5 -q "$1" 2>/dev/null || md5 -q "$1"; }
refusals() { grep -c . "$RL/memory/lead-rotate-refused" 2>/dev/null || echo 0; }
mark() { R0="$(refusals)"; B0="$(started)"; C0="$(sid)"; } # before a step: what a refusal leaves alone
rotated_events() { grep -c "\"type\":\"lead-rotated\".*\"detail\":\"ok" "$STATE/events.jsonl" 2>/dev/null || echo 0; }

echo "== setup =="
S0="$(sid)"
check "the lead runs the stub, with a conversation on record and its transcript" '[ -n "$S0" ] && poll "[ -e \"$(tr_of "$S0")\" ]"'
printf 'idle\n' >"$RL/state"

echo "== off by default =="
tokens "$S0" 400000
stop >/dev/null
check "policy lead-rotation off (the default): a turn end far over budget changes nothing" \
  'sleep 2; [ "$(sid)" = "$S0" ] && [ ! -e "$RL/rotate.lock" ] && [ ! -e "$RL/memory/lead-swap.pending" ] && [ "$(started)" = 1 ]'
# A jq in front of the real one that counts its starts (review t47 #9).
/bin/mkdir -p "$WORK/jqbin"
/bin/cat >"$WORK/jqbin/jq" <<EOF
#!/bin/bash
echo x >>"$WORK/jq.calls"
exec "$JQ" "\$@"
EOF
/bin/chmod 755 "$WORK/jqbin/jq"
lead_stop_check() { # <policy>: _rotate_lead_at_stop alone on a scratch state dir, the counting jq first on PATH
  /bin/rm -rf "$WORK/jq.calls" "$WORK/fake"
  /bin/mkdir -p "$WORK/fake/run/lead/memory"
  printf '{\n  "team": "default",\n  "policy_lead_rotation": "%s"\n}\n' "$1" >"$WORK/fake/meta.json"
  (export PATH="$WORK/jqbin:$PATH" WOLFMUX_CONTEXT_BUDGET=999999999
    for m in provider-env common registry; do . "$WOLFMUX_HOME/lib/$m.sh"; done
    . "$WOLFMUX_HOME/lib/rotate.sh"
    WOLFMUX_LEAD_ROLE=lead HOOK_RUN="$WORK/fake/run/lead" HOOK_ROLE=lead HOOK_TRANSCRIPT="$(tr_of "$S0")"
    _rotate_lead_at_stop) >/dev/null 2>&1
  grep -c . "$WORK/jq.calls" 2>/dev/null || echo 0
}
check "policy off: the lead's Stop check starts no jq (meta.json read with the read builtin)" '[ "$(lead_stop_check off)" = 0 ]'
check "... the counting jq is the one used: with auto it is started" '[ "$(lead_stop_check auto)" -gt 0 ]'

echo "== under budget, a worker, a Codex lead =="
teamctl policy lead-rotation auto >/dev/null 2>&1
teamctl policy context-budget 100000 >/dev/null 2>&1
check "the policies are set" '[ "$(meta policy_lead_rotation)" = auto ] && [ "$(meta policy_context_budget)" = 100000 ]'
BEFORE="$(started)"
stop_json "{\"session_id\":\"\",\"transcript_path\":\"$(tr_of "$S0")\"}" >/dev/null
stop_json "{\"transcript_path\":\"$(tr_of "$S0")\"}" >/dev/null
stop_json "{\"session_id\":\"0f0f0f0f-0000-4000-8000-000000000000\",\"transcript_path\":\"$(tr_of "$S0")\"}" >/dev/null
check "over budget, but the hook input names no conversation or another one: nothing starts (t47 #4)" \
  'sleep 2; [ "$(sid)" = "$S0" ] && [ ! -e "$RL/rotate.lock" ] && [ "$(started)" = "$BEFORE" ] && [ "$(refusals)" = 0 ]'
tokens "$S0" 50000
stop >/dev/null
check "auto, under budget: no rotation, and the conversation is marked as seen under it" \
  'sleep 2; [ "$(sid)" = "$S0" ] && [ -e "$RL/memory/below-seen" ] && [ ! -e "$RL/rotate.lock" ]'
R1="$(find "$WOLFMUX_DATA" -type d -path "*/run/w1" | head -1)"
W1S="$(record w1 session_id)"
teamctl policy worker-rotation off >/dev/null 2>&1
"$JQ" -n '{used: 200000, limit: 240000, percent: 83}' >"$R1/memory/ctx"
printf '{"session_id":"%s"}' "$W1S" | TEAM_ROLE=w1 BEADS_ACTOR=w1 WOLFMUX_ROOT="$PROJ" WOLFMUX_RUN_DIR="$R1" WOLFMUX_MODEL=glm53 teamctl _hook Stop >/dev/null
check "a worker over the lead's budget: no lead rotation (the worker rules apply)" \
  'sleep 2; [ "$(record w1 session_id)" = "$W1S" ] && [ ! -e "$R1/rotate.lock" ] && [ "$(sid)" = "$S0" ]'
LREC="$(find "$WOLFMUX_DATA" -path "*/agents/lead.json" | head -1)"
/bin/cp "$LREC" "$WORK/lead.json.saved"
"$JQ" '.family = "codex"' "$WORK/lead.json.saved" >"$LREC"
tokens "$S0" 300000
stop >/dev/null
check "a Codex lead over budget: no rotation" 'sleep 2; [ "$(sid)" = "$S0" ] && [ ! -e "$RL/rotate.lock" ]'
/bin/cp "$WORK/lead.json.saved" "$LREC"

echo "== refused: a pending approval, a pane in use, a half-typed line =="
approval A1 pending
printf 'idle\n' >"$RL/state"
stop >/dev/null
check "a pending approval: refused, the reason is counted, the conversation stays" \
  'settled && [ "$(sid)" = "$S0" ] && grep -q "approval" "$RL/memory/lead-rotate-refused" && [ ! -e "$RL/memory/lead-swap.pending" ] && [ ! -e "$RL/memory/rotate-fired" ]'
check "the refusal is an event with its reason" 'grep -q "lead-rotate-refused" "$STATE/events.jsonl"'
approval A1 approved
LPANE="$(record lead pane_id)"
printf 'idle\n' >"$RL/state"
mark
WOLFMUX_INBOX_CLIENT_LIST="$LPANE|focused|$(date +%s)" stop >/dev/null
AT_STOP="lock=$([ -e "$RL/rotate.lock" ] && echo yes || echo no) refusals=$(refusals)"
settled
check "the lead's pane in use (a focused client, a key just now): refused by the Stop itself, no lock, no detached run (t47 #5)" \
  '[ "$AT_STOP" = "lock=no refusals=$((R0 + 1))" ] && tail -1 "$RL/memory/lead-rotate-refused" | grep -q "in use" && [ "$(sid)" = "$C0" ]'
"$REALTMUX" -L "$WOLFMUX_TMUX_SOCKET" send-keys -t "$LPANE" -l "a half typed draft"
sleep 0.5
printf 'idle\n' >"$RL/state"
mark
stop >/dev/null
check "a half-typed line in the lead's pane: refused (tm_pane_human_busy, the nudge test)" \
  'settled && [ "$(sid)" = "$C0" ] && [ "$(refusals)" = $((R0 + 1)) ] && tail -1 "$RL/memory/lead-rotate-refused" | grep -q "input line"'
"$REALTMUX" -L "$WOLFMUX_TMUX_SOCKET" send-keys -t "$LPANE" C-u
sleep 0.5
printf 'busy\n' >"$RL/state"
mark
WOLFMUX_ROTATE_WAIT=2 stop >/dev/null
printf 'busy\n' >"$RL/state"
check "the turn did not stay ended (busy again): refused" \
  'settled && [ "$(sid)" = "$C0" ] && [ "$(refusals)" = $((R0 + 1)) ]'
: >"$WORK/fault/nopid"
printf 'idle\n' >"$RL/state"
mark
stop >/dev/null
check "tmux does not tell the pane's process: refused before the restart (t47 #10)" \
  'settled && /bin/rm -f "$WORK/fault/nopid" && [ "$(sid)" = "$C0" ] && [ "$(started)" = "$B0" ] && [ "$(refusals)" = $((R0 + 1)) ] && tail -1 "$RL/memory/lead-rotate-refused" | grep -q "which process"'
/bin/rm -f "$WORK/fault/nopid"
approval A0 pending
/bin/chmod 000 "$STATE/approvals/A0.json"
printf 'idle\n' >"$RL/state"
mark
stop >/dev/null
check "an approval request that cannot be read: refused (t47 #6)" \
  'settled && [ "$(sid)" = "$C0" ] && [ "$(started)" = "$B0" ] && [ "$(refusals)" = $((R0 + 1)) ] && tail -1 "$RL/memory/lead-rotate-refused" | grep -q "could not be read"'
/bin/rm -f "$STATE/approvals/A0.json"
printf 'idle\n' >"$RL/state"
mark
stop >/dev/null
tokens "$(sid)" 400000 # the turn went on: an inbox Stop beside this one handed notices over, no stamp seen
check "the transcript grew after the turn end (no state change, no inbox stamp): refused (t47 #1)" \
  'settled && [ "$(sid)" = "$C0" ] && [ "$(started)" = "$B0" ] && [ "$(refusals)" = $((R0 + 1)) ] && tail -1 "$RL/memory/lead-rotate-refused" | grep -q "transcript grew"'
printf '3 0\n' >"$RL/memory/lead-rotate-backoff" # three in a row, their wait over
approval A0 pending
printf 'idle\n' >"$RL/state"
mark
WOLFMUX_LEAD_ROTATE_BACKOFF=60 stop >/dev/null
check "a fourth refusal in a row: the next try waits 120 s (60, doubled once) (t47 #5)" \
  'settled && [ "$(refusals)" = $((R0 + 1)) ] && read -r n u <"$RL/memory/lead-rotate-backoff" && [ "$n" = 4 ] && w=$((u - $(date +%s))) && [ "$w" -gt 110 ] && [ "$w" -le 120 ]'
printf 'idle\n' >"$RL/state"
mark
stop >/dev/null
check "... a turn end inside that wait starts nothing, not even a refusal" \
  'AT="$([ -e "$RL/rotate.lock" ] && echo held)"; settled; [ -z "$AT" ] && sleep 2 && [ ! -e "$RL/rotate.lock" ] && [ "$(refusals)" = "$R0" ] && [ "$(sid)" = "$C0" ]'
check "... and the wait is capped at 30 minutes" \
  '(for m in provider-env common registry; do . "$WOLFMUX_HOME/lib/$m.sh"; done; . "$WOLFMUX_HOME/lib/rotate.sh"
    /bin/mkdir -p "$WORK/fake2/memory"; printf "20 0\n" >"$WORK/fake2/memory/lead-rotate-backoff"
    WOLFMUX_LEAD_ROTATE_BACKOFF=60 _rotate_lead_backoff_bump "$WORK/fake2"
    read -r n u <"$WORK/fake2/memory/lead-rotate-backoff"; w=$((u - $(date +%s))); [ "$n" = 21 ] && [ "$w" -gt 1790 ] && [ "$w" -le 1800 ])'
/bin/rm -f "$STATE/approvals/A0.json"
printf '4 0\n' >"$RL/memory/lead-rotate-backoff" # the wait is over

echo "== a real swap: everything comes back =="
TA="$(new_task "alpha thing")"
TB="$(new_task "beta thing")"
TC="$(new_task "gamma thing")"
TD="$(new_task "done thing")"
teamctl close "$TD" -r "finished" >/dev/null 2>&1
M1="$(send_lead "first note" "body one")"
M2="$(send_lead "second note" "body two")"
M3="$(send_lead "third note" "body three")"
approval A2 pending
approval A3 pending
approval A2 approved
approval A3 approved
printf 'delay\n' >"$WORK/stub-mode"
printf '%s\n' '{"type":"user","message":{"role":"user","content":"please plan the release"}}' \
  '{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"the plan is three steps"},{"type":"tool_use","name":"Bash","input":{"command":"ls"}}]}}' \
  '{"type":"user","message":{"role":"user","content":[{"type":"tool_result","content":"SECRETTOOLOUTPUT"}]}}' >>"$(tr_of "$S0")"
OLDSUM="$(sum "$(tr_of "$S0")")"
BEFORE="$(started)"
printf 'idle\n' >"$RL/state"
stop_json "$(printf '{"session_id":"%s","transcript_path":"%s","session_crons":[{"id":"c1","schedule":"0 9 * * 1-5","recurring":true,"prompt":"check the build"}]}' "$S0" "$(tr_of "$S0")")" >/dev/null
sleep 3 # past the checks, while the new conversation is starting
LOCKPID="$(cat "$RL/rotate.lock/pid" 2>/dev/null)"
LOCKPID_ALIVE=no; kill -0 "${LOCKPID:-0}" 2>/dev/null && LOCKPID_ALIVE=yes
approval A4 pending
M4="$(send_lead "late note" "created during the swap")"
check "over budget with auto: a new conversation id in the same pane, lead_session updated" \
  'poll "[ \"\$(sid)\" != \"$S0\" ]" && settled && [ "$(record lead pane_id)" = "$LPANE" ] && [ "$(meta lead_session)" = "$(sid)" ] && [ "$(started)" = $((BEFORE + 1)) ]'
S1="$(sid)"
START="$WORK/start-$S1.json"
# The hook writes lead-swap.started before it prints its answer: wait for the answer itself.
poll 'ctx_of "$START" | grep -q "lead state"'
check "the new conversation reported its start (lead-swap.started holds its id), the markers are gone" \
  '[ "$(cat "$RL/memory/lead-swap.started")" = "$S1" ] && [ ! -e "$RL/memory/lead-swap.pending" ]'
check "every open task, every unread message, the pending approval come back in its first answer" \
  'C="$(ctx_of "$START")"; for i in $TA $TB $TC $M1 $M2 $M3 A4 $M4; do printf "%s" "$C" | grep -q "$i" || { echo "missing $i"; exit 1; }; done'
check "t113: the new lead's first words say that session crons do not survive the swap" \
  'ctx_of "$START" | head -1 | grep -q "Session crons (CronCreate jobs) do not survive a rotation"'
check "t114: the new lead is told the cron it had (schedule and prompt) and the stale note is gone after the start" \
  'ctx_of "$START" | grep -q "1 session cron(s) were running at the last turn end" && ctx_of "$START" | grep -q -- "- \"0 9 \* \* 1-5\" | \"check the build\"" && [ ! -e "$RL/memory/session-crons" ]'
check "an approval and a message created between the checks and the start are in the new state" \
  'ctx_of "$START" | grep -q "A4" && ctx_of "$START" | grep -q "$M4"'
check "the rotation wrote its own live pid into the lock (t47 #8)" '_rotate_num() { case "$1" in "" | *[!0-9]*) return 1 ;; esac; }; _rotate_num "$LOCKPID" && [ "$LOCKPID_ALIVE" = yes ]'
check "a rotation that went through ends the run of refusals (no backoff file)" '[ ! -e "$RL/memory/lead-rotate-backoff" ]'
check "the old transcript is kept, unchanged" '[ "$(sum "$(tr_of "$S0")")" = "$OLDSUM" ]'
check "one lead_rotated event, ok, from the old id to the new one" \
  '[ "$(rotated_events)" = 1 ] && grep "lead-rotated" "$STATE/events.jsonl" | tail -1 | grep -q "$S0" && [ "$(record lead rotated_from)" = "$S0" ]'
check "the status line says when the conversation was swapped" \
  '(for m in provider-env common registry; do . "$WOLFMUX_HOME/lib/$m.sh"; done; . "$WOLFMUX_HOME/lib/rotate.sh"; STATE_DIR="$STATE"; rotate_lead_status_line) | grep -q "conversation swapped at"'
approval A4 approved

echo "== t100: the earlier conversation stays readable =="
# human: a COPY of the tree whose operator.sh says "this is the human" (this suite runs detached, with no
# terminal anchor; tests/mailgate.sh does the same). teamctl itself stays the detached, unproven caller.
HTREE="$WORK/tree"; /bin/mkdir -p "$HTREE"; /bin/cp -R "$REPO/bin" "$REPO/config" "$HTREE/"
printf '\noperator_is_human() { return 0; }\noperator_is_human_reader() { return 0; }\noperator_confirm() { return 0; }\n' >>"$HTREE/config/wolfmux/lib/operator.sh"
human() { WOLFMUX_HOME="$HTREE/config/wolfmux" WOLFMUX_BIN_DIR="$HTREE/bin" "$HTREE/bin/teamctl" "$@" </dev/null; }
snap() { { find "$STATE" -type f -not -path '*/rotate.log' -exec cksum {} + 2>/dev/null; } | sort | cksum; }
M5="$(send_lead "unread for the history check" "still unread after history")"
SNAP0="$(snap)"
check "a saved copy of the old conversation: its pane and its transcript path, by the old id" \
  '[ -s "$RL/history/$S0.pane" ] && [ -s "$RL/history/$S0.meta" ] && grep -q "$(tr_of "$S0")" "$RL/history/$S0.meta"'
check "teamctl history lead prints what was typed and answered, and one line per tool call, no tool output" \
  'O="$(human history lead)"; printf "%s" "$O" | grep -q "please plan the release" && printf "%s" "$O" | grep -q "the plan is three steps" && printf "%s" "$O" | grep -q "\[tool: Bash\]" && ! printf "%s" "$O" | grep -q SECRETTOOLOUTPUT'
check "... the human's question comes before the answer" \
  'O="$(human history lead)"; a="$(printf "%s\n" "$O" | grep -n "please plan" | cut -d: -f1)"; b="$(printf "%s\n" "$O" | grep -n "the plan is three" | cut -d: -f1)"; [ "$a" -lt "$b" ]'
check "teamctl history lead --list names the conversation, its time and its size" \
  'O="$(human history lead --list)"; printf "%s" "$O" | grep -q "$S0" && printf "%s" "$O" | grep -q "transcript"'
check "teamctl history lead <session-id> and <n> pick that swap" \
  'human history lead "$S0" | grep -q "the plan is three steps" && human history lead 1 | grep -q "the plan is three steps"'
check "history changes nothing: no file under the state changed, the unread message is still unread" \
  '[ "$(snap)" = "$SNAP0" ] && TEAM_ROLE=lead BEADS_ACTOR=lead "$REPO/tests/in-pane" mail --peek 2>/dev/null | grep -q "$M5"'
check "an unknown conversation or number is refused" '! human history lead 99 >/dev/null 2>&1 && ! human history lead 00000000-0000-4000-8000-000000000000 >/dev/null 2>&1'
check "--pager at a script (no terminal) prints the same text" \
  'human history lead --pager | grep -q "the plan is three steps"'
mv "$(tr_of "$S0")" "$WORK/tr-S0.moved"
check "the transcript gone: the saved screen is printed instead, and says so" \
  'O="$(human history lead)"; printf "%s" "$O" | grep -q "saved screen" && printf "%s" "$O" | grep -q "LEADSCREEN chat of $S0"'
mv "$WORK/tr-S0.moved" "$(tr_of "$S0")"
# t100 review: control characters, modes, a failed save, who reads, ids, empty fields
FAKE="deadbeef-1111-2222-3333-444444444444"
ESC="$(printf '\033')"; BEL="$(printf '\007')"
printf 'before %s]0;OWNED%s after %s[2J visible\n' "$ESC" "$BEL" "$ESC" >"$RL/history/$FAKE.pane"
printf '%s||\n' "$(date +%s)" >"$RL/history/$FAKE.meta"
check "a saved screen with ESC ] and ESC [ bytes is shown without any control character" \
  'O="$(human history lead "$FAKE")"; printf "%s" "$O" | grep -q visible && [ -z "$(printf "%s" "$O" | LC_ALL=C tr -d "\n\t" | LC_ALL=C tr -d "[:print:]")" ]'
check "an empty tokens field shows as ? and the (empty) transcript does not shift: the saved screen is used" \
  'O="$(human history lead "$FAKE")"; printf "%s" "$O" | grep -q "(? tokens)" && printf "%s" "$O" | grep -q "saved screen"'
printf '%s||%s\n' "$(date +%s)" "$(tr_of "$S0")" >"$RL/history/$FAKE.meta"
check "an empty tokens field with a transcript path still finds the transcript" \
  'human history lead "$FAKE" | grep -q "the plan is three steps"'
/bin/rm -f "$RL/history/$FAKE.pane" "$RL/history/$FAKE.meta"
mkdir -p "$RL/history/deadbeef-1"; printf '%s||\n' "$(date +%s)" >"$RL/history/OUTSIDE-a-b-c.meta"; printf 'SLASHSECRET\n' >"$RL/history/OUTSIDE-a-b-c.pane"
check "an id with a slash or .. that points at a saved file by path is refused (its content is not shown)" \
  'O="$(human history lead "deadbeef-1/../OUTSIDE-a-b-c" 2>&1)"; rc=$?; [ $rc -ne 0 ] && ! printf "%s" "$O" | grep -q SLASHSECRET && printf "%s" "$O" | grep -q "no earlier conversation"'
/bin/rm -rf "$RL/history/deadbeef-1" "$RL/history/OUTSIDE-a-b-c.meta" "$RL/history/OUTSIDE-a-b-c.pane"
check "an unknown id with ESC and BEL in it reaches the refusal and is printed without them" \
  'O="$(human history lead "deadbeef-a-b-c-$(printf "\033]0;x\007")" 2>&1)"; printf "%s" "$O" | grep -q "no earlier conversation" && ! printf "%s" "$O" | LC_ALL=C grep -q "$(printf "[\033\007]")"'
modeof() { /usr/bin/stat -f %Lp "$1"; }
check "history/ is 700 and the saved files are 600" \
  '[ "$(modeof "$RL/history")" = 700 ] && [ "$(modeof "$RL/history/$S0.pane")" = 600 ] && [ "$(modeof "$RL/history/$S0.meta")" = 600 ]'
chmod 755 "$RL/history"; chmod 644 "$RL/history/$S0.pane" "$RL/history/$S0.meta"
save_case() { # <history path state: file|ro>: rotate_history_save with a history/ that cannot be written; prints rc and stderr
  /bin/rm -rf "$WORK/sv" && /bin/mkdir -p "$WORK/sv"
  case "$1" in file) : >"$WORK/sv/history" ;; ro) chmod 500 "$WORK/sv" ;; fix) /bin/mkdir -m 755 "$WORK/sv/history"; : >"$WORK/sv/history/old.pane"; chmod 644 "$WORK/sv/history/old.pane" ;;
    sympane | symmeta) /bin/mkdir -m 755 "$WORK/sv/history"; printf KEEP >"$WORK/sv/victim"; chmod 644 "$WORK/sv/victim"; ln -s "$WORK/sv/victim" "$WORK/sv/history/newid.${1#sym}" ;;
    symdir) /bin/mkdir -m 755 "$WORK/sv/other"; ln -s "$WORK/sv/other" "$WORK/sv/history" ;;
    racedir) /bin/mkdir -m 755 "$WORK/sv/history" "$WORK/sv/other" ;;
    hardlink) /bin/mkdir -m 755 "$WORK/sv/history"; printf KEEP >"$WORK/sv/victim"; chmod 644 "$WORK/sv/victim"; ln "$WORK/sv/victim" "$WORK/sv/history/x.pane" ;;
    racefifo) /bin/mkdir -m 755 "$WORK/sv/history"; mkfifo "$WORK/sv/fifo" ;;
    isdir) /bin/mkdir -m 755 "$WORK/sv/history" "$WORK/sv/history/newid.pane" ;;
    swapdir) /bin/mkdir -m 755 "$WORK/sv/history" "$WORK/sv/swap-screen" ;;
    metafail) /bin/mkdir -m 755 "$WORK/sv/history" "$WORK/sv/history/newid.meta" ;;
    tmxfail) ;; esac
  (set -euo pipefail; TMXFAIL=""; [ "$1" = tmxfail ] && TMXFAIL=capture-pane; RACE="$1"; for m in provider-env common registry; do . "$WOLFMUX_HOME/lib/$m.sh"; done; . "$WOLFMUX_HOME/lib/rotate.sh"
    tmx() { [ "$1" = "$TMXFAIL" ] && return 1
      if [ "$1" = capture-pane ]; then # a link planted while the capture runs
        [ "$RACE" = racedir ] && ln -s "$WORK/sv/other" "$WORK/sv/history/newid.pane" && ln -s "$WORK/sv/other" "$WORK/sv/history/newid.meta"
        [ "$RACE" = racefifo ] && ln -s "$WORK/sv/fifo" "$WORK/sv/swap-screen"
      fi
      echo "a saved screen"; }; session_transcript() { :; }; reg_field() { :; }; policy_get() { :; }
    rotate_history_save "$WORK/sv" "newid" "%0" "1000"; echo "rc=$?") 2>&1
}
check "history/ is a file: the save is skipped, one line says so, the rotation goes on (rc 0)" \
  'O="$(save_case file)"; printf "%s" "$O" | grep -q "rc=0" && [ "$(printf "%s\n" "$O" | grep -c "could not be saved")" = 1 ]'
check "its folder is read-only (no history/ can be made): the same" \
  'O="$(save_case ro)"; chmod 700 "$WORK/sv"; printf "%s" "$O" | grep -q "rc=0" && printf "%s" "$O" | grep -q "could not be saved"'
check "a save fixes the modes of folders and files saved before" \
  'save_case fix >/dev/null; [ "$(modeof "$WORK/sv/history")" = 700 ] && [ "$(modeof "$WORK/sv/history/old.pane")" = 600 ] && [ "$(modeof "$WORK/sv/history/newid.meta")" = 600 ]'
check "a link planted at <id>.pane is not followed: the victim keeps its content and mode, one line says so" \
  'O="$(save_case sympane)"; [ "$(cat "$WORK/sv/victim")" = KEEP ] && [ "$(modeof "$WORK/sv/victim")" = 644 ] && printf "%s" "$O" | grep -q "rc=0" && [ "$(printf "%s\n" "$O" | grep -c "could not be saved")" = 1 ]'
check "a link planted at <id>.meta is not followed either" \
  'O="$(save_case symmeta)"; [ "$(cat "$WORK/sv/victim")" = KEEP ] && [ "$(modeof "$WORK/sv/victim")" = 644 ] && printf "%s" "$O" | grep -q "could not be saved"'
check "history/ itself a link: no mkdir/chmod through it, nothing lands in the folder it points at" \
  'O="$(save_case symdir)"; [ "$(modeof "$WORK/sv/other")" = 755 ] && [ -z "$(ls -A "$WORK/sv/other")" ] && printf "%s" "$O" | grep -q "could not be saved"'
check "a failing tmux capture leaves no files and says so once" \
  'O="$(save_case tmxfail)"; [ -z "$(ls -A "$WORK/sv/history" 2>/dev/null)" ] && [ "$(printf "%s\n" "$O" | grep -c "could not be saved")" = 1 ]'
C1="$(printf '\302\233')"; C1B="$(printf '\302\235')"
printf 'start %s2J mid %s]0;T end \233raw caf\303\251 ok\n' "$C1" "$C1B" >"$RL/history/$FAKE.pane"
printf '%s|1\0332|\n' "$(date +%s)" >"$RL/history/$FAKE.meta"
check "C1 controls (U+009B, U+009D) are stripped, a raw 0x9B is escaped as text; other UTF-8 text stays; id and tokens are cleaned" \
  'O="$(human history lead "$FAKE")"; H="$(printf "%s" "$O" | od -An -tx1 | tr -s " \n" "  ")"; printf "%s" "$O" | grep -q "caf$(printf "\303\251") ok" && ! printf "%s" "$H" | grep -qE " (1b|9b|9d) "'
/bin/rm -f "$RL/history/$FAKE.pane" "$RL/history/$FAKE.meta"
check "a link to a folder planted while the capture runs is replaced, not followed: nothing goes into the folder" \
  'save_case racedir >/dev/null 2>&1; [ -z "$(ls -A "$WORK/sv/other")" ] && [ -f "$WORK/sv/history/newid.pane" ] && [ ! -L "$WORK/sv/history/newid.pane" ] && [ -f "$WORK/sv/history/newid.meta" ] && [ ! -L "$WORK/sv/history/newid.meta" ]'
check "a hard link in history/ keeps its content and mode (the re-chmod skips it)" \
  'save_case hardlink >/dev/null 2>&1; [ "$(cat "$WORK/sv/victim")" = KEEP ] && [ "$(modeof "$WORK/sv/victim")" = 644 ]'
# The FIFO case must end by itself on old and new code: a reader is started first, the save runs in the
# background for at most 10 s and is killed after that; "blocked" or "the chat reached the reader" is the
# failure expected on the old lib.
killtree() { local c; for c in $(pgrep -P "$1" 2>/dev/null); do killtree "$c"; done; kill "$1" 2>/dev/null; }
fifo_case() {
  /bin/rm -f "$WORK/leak"; : >"$WORK/leak"
  ( i=0; while [ ! -p "$WORK/sv/fifo" ] && [ $i -lt 100 ]; do sleep 0.1; i=$((i + 1)); done; [ -p "$WORK/sv/fifo" ] && exec /bin/cat "$WORK/sv/fifo" >"$WORK/leak" ) >/dev/null 2>&1 &
  FRD=$!
  save_case racefifo >/dev/null 2>&1 &
  FSV=$!
  i=0; while kill -0 "$FSV" 2>/dev/null && [ $i -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
  FIFO_BLOCKED=0; kill -0 "$FSV" 2>/dev/null && FIFO_BLOCKED=1
  killtree "$FSV"; killtree "$FRD" # the whole tree: one level left three blocked bash behind once
  wait "$FSV" "$FRD" 2>/dev/null
  return 0
}
check "a link to a FIFO planted at swap-screen while the capture runs is replaced by a regular file; nothing reaches a reader, nothing blocks" \
  'fifo_case; [ "$FIFO_BLOCKED" = 0 ] && [ ! -s "$WORK/leak" ] && [ -f "$WORK/sv/swap-screen" ] && [ ! -L "$WORK/sv/swap-screen" ] && grep -q "Earlier chat: scroll up" "$WORK/sv/swap-screen"'
check "a .pane that is a folder: the save is refused and says so" \
  'O="$(save_case isdir)"; printf "%s" "$O" | grep -q "could not be saved"'
check "a real folder at swap-screen is refused: nothing lands in it, no temp file is left" \
  'save_case swapdir >/dev/null 2>&1; [ -z "$(ls -A "$WORK/sv/swap-screen")" ] && [ -z "$(ls -A "$WORK/sv" | grep "^.swap")" ]'
check "a .meta that cannot be written (a folder there): the saved .pane is removed again, no orphan" \
  'O="$(save_case metafail)"; [ ! -e "$WORK/sv/history/newid.pane" ] && printf "%s" "$O" | grep -q "could not be saved"'
# the older undo path: a FIFO planted at swap-screen must not block it (run bounded, whole tree killed)
undo_fifo() {
  /bin/rm -rf "$WORK/uf" && /bin/mkdir -p "$WORK/uf/memory" && mkfifo "$WORK/uf/swap-screen"
  ( for m in provider-env common registry; do . "$WOLFMUX_HOME/lib/$m.sh"; done; . "$WOLFMUX_HOME/lib/rotate.sh"
    TEAM=default; STATE_DIR="$WORK/uf"; WOLFMUX_LEAD_SWAP_STARTED=lead-swap.started; WOLFMUX_LEAD_SWAP_PENDING=lead-swap.pending; reg_field() { echo oldid; }; _rotate_lead_pending_drop() { :; }; _rotate_unrotated() { :; }; reg_set() { :; }; meta_put() { :; }
    rotate_history_undo() { :; }; tm_pane_state() { echo dead; }; _rotate_pane_pid() { echo 1; }; _rotate_lead_event() { :; }
    memory_store_lead_message() { :; }; say() { :; }; event_log() { :; }; team_identity() { :; }
    cmd_restart() { [ -f "$ROTATE_LEAD_SCREEN" ] && [ ! -L "$ROTATE_LEAD_SCREEN" ] && echo regular >"$WORK/uf/seen"; }
    _rotate_lead_undo "$WORK/uf" oldid kept %0 1 1000 newid "the restart failed" tok ) >"$WORK/uf.out" 2>&1 &
  UFP=$!
  i=0; while kill -0 "$UFP" 2>/dev/null && [ $i -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
  UF_BLOCKED=0; kill -0 "$UFP" 2>/dev/null && UF_BLOCKED=1
  killtree "$UFP"; wait "$UFP" 2>/dev/null
  return 0
}
check "the undo path with a FIFO planted at swap-screen: it does not block, the pane gets a regular file" \
  'undo_fifo; [ "$UF_BLOCKED" = 0 ] && [ "$(cat "$WORK/uf/seen" 2>/dev/null)" = regular ]'
check "a memory-lead pane's history is refused with exit 77 (cmd_history run with a lead memory)" \
  '(for m in provider-env common registry; do . "$WOLFMUX_HOME/lib/$m.sh"; done; . "$WOLFMUX_HOME/lib/rotate.sh"
    die() { echo "$1" >/dev/null; exit "${2:-1}"; }; require_role_arg() { ROLE_ARG="$1"; }; load_project() { :; }; mail_read_gate() { MAIL_GATE_OWN=1; }
    team_identity() { echo "$2"; }; memory_lead_dir() { return 0; }; is_operator() { return 1; }
    cmd_history lead) >/dev/null 2>&1; [ $? -eq 77 ]'
check "a worker (w1) may not read the lead's earlier chat: refused with 77" \
  'TEAM_ROLE=w1 BEADS_ACTOR=w1 "$REPO/tests/in-pane" history lead >/dev/null 2>&1; [ $? -eq 77 ]'
check "a process with no role and no human terminal (detached) may not read it: 77" \
  'teamctl history lead >/dev/null 2>&1; [ $? -eq 77 ]'
check "a caller that claims a role of another team is refused with 77" \
  'WOLFMUX_TEAM=other TEAM_ROLE=lead BEADS_ACTOR=lead "$REPO/tests/in-pane" history lead >/dev/null 2>&1; [ $? -eq 77 ]'
check "the lead reads its own earlier chat; the human (no role) reads it too" \
  'TEAM_ROLE=lead BEADS_ACTOR=lead "$REPO/tests/in-pane" history lead | grep -q "the plan is three steps" && human history lead | grep -q "the plan is three steps"'
pane_all() { "$REALTMUX" -L "$WOLFMUX_TMUX_SOCKET" capture-pane -p -J -t "$LPANE" -S - -E -; }
check "the pane keeps the old chat above the new one: old screen line, divider, then the new start, in that order" \
  'A="$(pane_all | grep -n "LEADSCREEN chat of $S0" | head -1 | cut -d: -f1)"; D="$(pane_all | grep -n "Earlier chat: scroll up, or press prefix H" | head -1 | cut -d: -f1)"; N="$(pane_all | grep -n "LEADSCREEN chat of $S1" | head -1 | cut -d: -f1)"; [ -n "$A" ] && [ -n "$D" ] && [ -n "$N" ] && [ "$A" -lt "$D" ] && [ "$D" -lt "$N" ]'
check "the divider says it was a swap and over which budget; the screen file is used up" \
  'pane_all | grep "scroll up" | head -1 | grep -q "swapped" && [ ! -e "$RL/swap-screen" ]'
check "prefix H is bound in tmux.conf, to history of the pane's role, through the human-only popup, and is no tmux default" \
  'grep -q "^bind H run-shell.*_popup.*history.*@ai_role.*--pager" "$WOLFMUX_HOME/tmux.conf" && [ "$(grep -c "^bind H\b" "$WOLFMUX_HOME/tmux.conf")" = 1 ]'
retention_case() { # <keep> <days>: six saved swaps, ages 1..6 days; the ids that remain, newest first
  /bin/rm -rf "$WORK/ret" && /bin/mkdir -p "$WORK/ret/run/lead/history" "$WORK/ret"
  local i now; now="$(date +%s)"
  for i in 1 2 3 4 5 6; do
    printf '%s|1|\n' "$((now - i * 86400))" >"$WORK/ret/run/lead/history/id$i.meta"; : >"$WORK/ret/run/lead/history/id$i.pane"
  done
  (for m in provider-env common registry; do . "$WOLFMUX_HOME/lib/$m.sh"; done; . "$WOLFMUX_HOME/lib/rotate.sh"
    WOLFMUX_HISTORY_KEEP="$1" WOLFMUX_HISTORY_DAYS="$2" _history_prune "$WORK/ret/run/lead/history"; _history_ids "$WORK/ret/run/lead/history" | tr '\n' ' ')
}
check "retention: the newest 30 swaps and 30 days; nothing is dropped from six recent ones" '[ "$(retention_case 30 30)" = "id1 id2 id3 id4 id5 id6 " ]'
check "retention: over the count, the oldest go but the newest three stay" '[ "$(retention_case 1 30)" = "id1 id2 id3 " ]'
check "retention: older than the age limit goes, the newest three never do" '[ "$(retention_case 30 0)" = "id1 id2 id3 " ] && [ "$(retention_case 30 3)" = "id1 id2 id3 " ]'

echo "== the loop guard =="
tokens "$S1" 300000
printf 'idle\n' >"$RL/state"
stop >/dev/null
check "a new conversation that starts over budget does not rotate again" 'sleep 3; [ "$(sid)" = "$S1" ] && [ ! -e "$RL/rotate.lock" ]'

echo "== two turn ends at once: one rotation =="
printf 'ok\n' >"$WORK/stub-mode"
tokens "$S1" 50000
stop >/dev/null # seen under the budget
tokens "$S1" 300000
BEFORE="$(started)"
EV="$(rotated_events)"
printf 'idle\n' >"$RL/state"
stop >/dev/null &
stop >/dev/null &
wait
check "two Stops at the same time start one rotation" \
  'poll "[ \"\$(sid)\" != \"$S1\" ]" && settled && sleep 2 && [ "$(started)" = $((BEFORE + 1)) ] && [ "$(rotated_events)" = $((EV + 1)) ]'

echo "== half-way failures: the old conversation stays recorded and running =="
failure_case() { # <description> <setup>
  local cur sum0 m pid0 pend
  cur="$(sid)"
  tokens "$cur" 50000
  stop >/dev/null
  tokens "$cur" 300000
  sum0="$(sum "$(tr_of "$cur")")"
  m="$(send_lead "unread before $1" "must stay unread")"
  eval "$2"
  printf 'idle\n' >"$RL/state"
  stop >/dev/null
  check "$1: the old id is on record again (session_id, lead_session), the pane runs" \
    "settled && sleep 1 && [ \"\$(sid)\" = \"$cur\" ] && [ \"\$(meta lead_session)\" = \"$cur\" ] && [ \"\$(\"$REALTMUX\" -L \"$WOLFMUX_TMUX_SOCKET\" display -p -t \"$LPANE\" '#{pane_dead}')\" = 0 ]"
  check "$1: no mail marked read, the old transcript unchanged, no marker left" \
    "[ \"\$(unread $m)\" != read ] && [ \"\$(sum \"$(tr_of "$cur")\")\" = \"$sum0\" ] && [ ! -e \"$RL/memory/lead-swap.pending\" ] && ! grep -qx \"$cur\" \"$RL/memory/rotated\""
  check "$1: a lead_rotated failed event, and the lead is told" \
    "grep 'lead-rotated' \"$STATE/events.jsonl\" | tail -1 | grep -q failed && TEAM_ROLE=lead BEADS_ACTOR=lead \"$REPO/tests/in-pane\" mail --peek 2>/dev/null | grep -q 'rotation failed'"
  check "$1: no saved earlier chat for a swap that did not happen, and no screen file left (t100)" \
    "[ ! -e \"$RL/history/$cur.meta\" ] && [ ! -e \"$RL/history/$cur.pane\" ] && [ ! -e \"$RL/swap-screen\" ] && ! human history lead --list | grep -q \"$cur\""
  /bin/rm -f "$WORK"/fault/*
  printf 'ok\n' >"$WORK/stub-mode"
}
failure_case "respawn fails" ': >"$WORK/fault/respawn"'
check "respawn fails: the old process was never replaced" '! grep -q "resumed=" "$WORK/stub.log" || [ "$(grep -c "mode=resumed" "$WORK/stub.log")" = 0 ]'
failure_case "a step after the respawn fails (the pane still runs the old process)" ': >"$WORK/fault/noop"'
failure_case "the new conversation exits at start" 'printf "exit\n" >"$WORK/stub-mode"'
check "... and the lead is started again on its old conversation (--resume)" 'grep -q "mode=resumed" "$WORK/stub.log"'
check "... and the pane says the swap did not go through, so the divider above it does not lie (t100)" \
  'poll "pane_all | grep -q \"did not go through\""'

long_settled() { local i; for i in $(seq 1 120); do [ ! -e "$RL/rotate.lock" ] && return 0; sleep 0.25; done; return 1; }
resumed_count() { grep -c "mode=resumed" "$WORK/stub.log" 2>/dev/null || echo 0; }
prepare() { # the current conversation, seen under the budget, then over it
  CUR="$(sid)"
  tokens "$CUR" 50000
  stop >/dev/null
  tokens "$CUR" 300000
  RES0="$(resumed_count)"
}

echo "== a slow new conversation is kept, not killed (t47 #3) =="
prepare
printf 'slow\n' >"$WORK/stub-mode"
printf 'idle\n' >"$RL/state"
stop >/dev/null
check "no start reported within SWAP_WAIT, but it runs: the record stays on it, the old one is not resumed" \
  'long_settled && [ "$(sid)" != "$CUR" ] && [ "$(resumed_count)" = "$RES0" ] && [ "$("$REALTMUX" -L "$WOLFMUX_TMUX_SOCKET" display -p -t "$LPANE" "#{pane_dead}")" = 0 ]'
check "... the event says slow, the pending marker is gone, and the lead is told how to go back" \
  'grep "lead-rotated" "$STATE/events.jsonl" | tail -1 | grep -q "slow from $CUR" && [ ! -e "$RL/memory/lead-swap.pending" ] && lead_mail_has "rotation slow"'
poll '[ -e "$WORK/start-$(sid).json" ]' # its late start
printf 'ok\n' >"$WORK/stub-mode"

echo "== a human restarts the lead during the rotation (t47 #2) =="
prepare
printf 'silent\n' >"$WORK/stub-mode"
printf 'idle\n' >"$RL/state"
stop >/dev/null
poll '[ "$(sid)" != "$CUR" ] && grep -q "sid=$(sid) .*mode=silent" "$WORK/stub.log"'
ROT="$(sid)"
printf 'ok\n' >"$WORK/stub-mode"
teamctl restart lead >/dev/null 2>&1
HUMAN="$(sid)"
check "the human's restart stands: the rotation gives up, puts nothing back and resumes nothing" \
  'long_settled && sleep 1 && [ "$HUMAN" != "$ROT" ] && [ "$(sid)" = "$HUMAN" ] && [ "$(resumed_count)" = "$RES0" ] && [ "$("$REALTMUX" -L "$WOLFMUX_TMUX_SOCKET" display -p -t "$LPANE" "#{pane_dead}")" = 0 ]'
check "... a failed event that names the other restart, the lead told, no marker left" \
  'grep "lead-rotated" "$STATE/events.jsonl" | tail -1 | grep -q "somebody else" && [ ! -e "$RL/memory/lead-swap.pending" ] && TEAM_ROLE=lead BEADS_ACTOR=lead "$REPO/tests/in-pane" mail --peek 2>/dev/null | grep -q "rotation given up"'
lib_run() { # <commands>: in a shell with the libraries a hook has
  (for m in provider-env common registry ledger; do . "$WOLFMUX_HOME/lib/$m.sh"; done; . "$WOLFMUX_HOME/lib/rotate.sh"
    STATE_DIR="$STATE" WOLFMUX_LEAD_ROLE=lead HOOK_RUN="$RL"
    run_dir() { printf '%s/run/%s\n' "$STATE" "$1"; }
    eval "$1")
}
/bin/mkdir -p "$RL/rotate.lock"
printf 'stop %s tok.9\n' "$(date +%s)" >"$RL/rotate.lock/by"
printf '%s 1 tok.9\n' "$HUMAN" >"$RL/memory/lead-swap.pending"
check "hook rotate_lead_restart_guard: passes while the record and the lock are the rotation's" \
  'lib_run "ROTATE_LEAD_EXPECT=$HUMAN ROTATE_LEAD_TOKEN=tok.9 rotate_lead_restart_guard"'
check "... refuses when the record changed, or the lock is no longer the rotation's" \
  '! lib_run "ROTATE_LEAD_EXPECT=$ROT ROTATE_LEAD_TOKEN=tok.9 rotate_lead_restart_guard" && ! lib_run "ROTATE_LEAD_EXPECT=$HUMAN ROTATE_LEAD_TOKEN=tok.8 rotate_lead_restart_guard"'
check "... and a restart that is no rotation's is never refused" 'lib_run "rotate_lead_restart_guard"'
check "hook rotate_lead_pending_bind: the new id becomes the marker's fourth field, for its token only" \
  'lib_run "ROTATE_LEAD_TOKEN=tok.8 rotate_lead_pending_bind newid-x" && ! grep -q newid "$RL/memory/lead-swap.pending" &&
   lib_run "ROTATE_LEAD_TOKEN=tok.9 rotate_lead_pending_bind newid-1" && [ "$(cat "$RL/memory/lead-swap.pending")" = "$HUMAN 1 tok.9 newid-1" ]'
check "hook rotate_lead_pending_ours: a bound marker is taken by that conversation only" \
  'lib_run "hook_input() { printf newid-1; }; rotate_lead_pending_ours" && ! lib_run "hook_input() { printf other-id; }; rotate_lead_pending_ours"'
check "_rotate_lead_pending_drop: a bound marker (four fields) is dropped for its token, kept for another" \
  'lib_run "_rotate_lead_pending_drop \"\$HOOK_RUN\" tok.8" && [ -e "$RL/memory/lead-swap.pending" ] &&
   lib_run "_rotate_lead_pending_drop \"\$HOOK_RUN\" tok.9" && [ ! -e "$RL/memory/lead-swap.pending" ]'
printf '%s 1 tok.9\n' "$HUMAN" >"$RL/memory/lead-swap.pending"
check "... an unbound one only while the rotation that wrote it holds the lock" \
  'lib_run "hook_input() { printf any; }; rotate_lead_pending_ours" && printf "stop 1 tok.7\n" >"$RL/rotate.lock/by" && ! lib_run "hook_input() { printf any; }; rotate_lead_pending_ours"'
/bin/rm -rf "$RL/rotate.lock" "$RL/memory/lead-swap.pending"

echo "== the resume after a failure fails too: no lead (t47 #7) =="
prepare
: >"$WORK/fault/respawn2"
printf 'exit\n' >"$WORK/stub-mode"
printf 'idle\n' >"$RL/state"
WOLFMUX_NOTIFY_TTY="$WORK/notify.tty" stop >/dev/null
check "the new conversation died and its resume failed: lead-down is written, the human is notified" \
  'long_settled && [ -e "$RL/memory/lead-down" ] && grep -q "NO LEAD RUNNING" "$WORK/notify.tty" && grep -q "lead-down" "$STATE/events.jsonl"'
check "... and the status line says so" \
  'lib_run "rotate_lead_status_line" | grep -q "NO LEAD RUNNING.*--resume $CUR"'
/bin/rm -f "$WORK"/fault/*
printf 'ok\n' >"$WORK/stub-mode"
teamctl restart lead --resume "$CUR" >/dev/null 2>&1
check "... until the lead runs again" \
  'sleep 1; ! (for m in provider-env common registry tmuxctl; do . "$WOLFMUX_HOME/lib/$m.sh"; done; . "$WOLFMUX_HOME/lib/rotate.sh"; STATE_DIR="$STATE"; rotate_lead_status_line) | grep -q "NO LEAD"'

echo "== the inbox hooks stay out of a rotation =="
inbox_stop() { printf '{}' | env TEAM_ROLE=lead BEADS_ACTOR=lead WOLFMUX_RUN_DIR="$RL" WOLFMUX_TEAM=default WOLFMUX_INBOX_CLIENTS=0 WOLFMUX_INBOX_STOP_COOLDOWN=0 "$REPO/tests/in-pane" _inbox-stop; }
send_lead "a notice during a rotation" "x" >/dev/null
sleep 1
/bin/mkdir -p "$RL/rotate.lock"
printf 'stop %s live.1\n' "$(date +%s)" >"$RL/rotate.lock/by"
check "_inbox-stop gives the lead nothing while its rotate.lock is live" '[ -z "$(inbox_stop)" ]'
printf '%s\n' "$$" >"$RL/rotate.lock/pid"
check "... nor while the pid that holds it is alive" '[ -z "$(inbox_stop)" ]'
/bin/sh -c 'exit 0' &
DEADPID=$!
wait "$DEADPID"
printf '%s\n' "$DEADPID" >"$RL/rotate.lock/pid"
check "a lock whose holder died (kill -0 fails) is no rotation: the notice is handed over at once (t47 #8)" \
  'inbox_stop | grep -q "a notice during a rotation"'
send_lead "a second notice during a rotation" "x" >/dev/null
sleep 1
/bin/rm -f "$RL/rotate.lock/pid"
printf 'stop %s old.1\n' "$(($(date +%s) - 200))" >"$RL/rotate.lock/by"
check "a lead's lock older than ROTATE_WAIT + SETTLE + SWAP_WAIT + 60 s (75 here, not 600) is stale (t47 #8)" \
  'inbox_stop | grep -q "a second notice during a rotation"'
send_lead "a third notice during a rotation" "x" >/dev/null
sleep 1
printf 'stop %s live.1\n' "$(date +%s)" >"$RL/rotate.lock/by"
/bin/rm -rf "$RL/rotate.lock"
check "... and hands the notice over once it is gone" 'inbox_stop | grep -q "a third notice during a rotation"'

echo
echo "lead-rotate.sh: $passed passed, $failed failed"
[ "$failed" -eq 0 ]

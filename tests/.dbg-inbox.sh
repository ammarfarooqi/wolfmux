#!/bin/bash
# inbox.sh — nothing is ever typed into the human's conversation, and the agent still
# learns about the bead.
#
# The bug this guards (issue #11): every `[wolfmux] Beads update for <role> …` line was
# typed into the LEAD's pane, which is the pane the human talks to the lead in, so a
# notice landed in the middle of whatever he was saying. v1.14.0 stopped notices landing
# in a half-typed LINE; this is the complaint underneath that one — a notice typed in
# perfectly is still an interruption.
#
# What has to hold, and each of these is a check below:
#   · v1.20.0, the default (policy human-pane-typing off): a client is attached -> the
#     lead pane is NEVER typed into, quiet or not; it is filed for the agent's own hooks.
#     A worker pane the human is looking at is not typed into either; other workers are.
#     A notice parked for a pane waits while the human watches it. tmux errors -> not typed
#   · under human-pane-typing idle, the v1.16.1 rule, asserted as it always was:
#   · a client is attached and a human is WORKING in the lead pane -> nothing is typed
#     into it; the notice waits in the marker and arrives once that pane is quiet
#   · a client is attached and the lead pane is QUIET -> it IS typed (issue #12: a
#     filed notice reaches an agent through its Stop hook, and an agent that is already
#     idle has no turn boundary left, so filing alone never reached it)
#   · no client attached -> it IS typed, exactly as v1.14.0 did it, under either policy
#   · the Stop hook blocks once and only once, and cannot loop
#   · the badge is empty at zero, and never fails however broken its input is
#   · `teamctl inbox` clears new-ness but not delivered-ness; the agent's hook clears
#     delivered-ness but not new-ness. The two are independent, in both directions
#   · a notice survives a waiter that died: the typed path lost it, the file did not
#   · the stall notification is raised once per burst and carries the count
#
# Fully isolated from any team you have running: its own tmux server (socket
# wolfmux-test-inbox-<pid>), its own state directory, a throwaway git repository and stub
# agents. It never touches the live "wolfmux" socket or a real role. The attached client
# is a pty of its own (script(1)), and the window size is pinned so that client cannot
# reflow the panes. The desktop notification is caught in a file through the
# WOLFMUX_NOTIFY_TTY seam, so nothing reaches your screen.
#
#   tests/inbox.sh
# No pipefail: checks end in `grep -q`, which closes the pipe early by design.
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/wolfmux-inbox.XXXXXX")"
export WOLFMUX_HOME="$REPO/config/wolfmux"
# v1.24.0: a new project gets the native store (lib/store.sh). This suite models a Beads project
# (bd is a fake on PATH), which is what it was written for, so it says so.
export WOLFMUX_STORE=beads
export WOLFMUX_BIN_DIR="$REPO/bin"
export WOLFMUX_DATA="$WORK/data"
export WOLFMUX_TMUX_SOCKET="wolfmux-test-inbox-$$"
export WOLFMUX_LAUNCHER_FABLE="$REPO/tests/stub-agent"
export WOLFMUX_LAUNCHER_FLASH="$REPO/tests/stub-agent"
export WOLFMUX_LAUNCHER_GLM53="$REPO/tests/stub-agent"
export WOLFMUX_NUDGE_RETRY=1
export WOLFMUX_NUDGE_HUMAN_IDLE=3
export WOLFMUX_NUDGE_LEAD_IDLE=3 # 300 in real use; the lead's pane asks for more quiet
export WOLFMUX_NUDGE_DEFER_MAX=60
export WOLFMUX_NUDGE_DEBOUNCE=0
# The desktop notification goes into a file instead of onto a screen, and the two
# fallbacks behind it are pointed at nothing so they cannot fire either.
export WOLFMUX_NOTIFY_TTY="$WORK/notifications"
export WOLFMUX_NOTIFIER_APP="$WORK/no-such.app"
export WOLFMUX_OSASCRIPT="$WORK/no-such-osascript"
: >"$WOLFMUX_NOTIFY_TTY"
unset WOLFMUX_ROOT TEAM_ROLE BEADS_ACTOR WOLFMUX_NOTIFY WOLFMUX_SPLASH TMUX TMUX_PANE
unset WOLFMUX_TEAM WOLFMUX_TEAM_ARG WOLFMUX_SESSION WOLFMUX_WORKTREE WOLFMUX_BRANCH WOLFMUX_MODEL
unset WOLFMUX_NUDGE_TYPE WOLFMUX_INBOX_CLIENTS WOLFMUX_INBOX_STALL_NOTIFY WOLFMUX_HUMAN_PANE_TYPING WOLFMUX_INBOX_WATCHED
unset WOLFMUX_INBOX_APPROVAL_TYPE WOLFMUX_INBOX_STOP_COOLDOWN WOLFMUX_INBOX_MARK
teamctl() { "$REPO/bin/teamctl" "$@"; }
tmx() { tmux -L "$WOLFMUX_TMUX_SOCKET" "$@"; }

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

ATTACH_PID=""
RENDER_PID=""
cleanup() {
  [ -z "$ATTACH_PID" ] || kill "$ATTACH_PID" 2>/dev/null
  [ -z "$RENDER_PID" ] || kill "$RENDER_PID" 2>/dev/null
  tmx kill-server >/dev/null 2>&1
  /bin/rm -f "${TMUX_TMPDIR:-/tmp}/tmux-$(id -u)/$WOLFMUX_TMUX_SOCKET"
  /bin/rm -rf "$WORK"
}
trap cleanup EXIT

PROJECT="$WORK/demo project" # the space is deliberate
/bin/mkdir -p "$PROJECT"
cd "$PROJECT" || exit 1
git init -q -b main
echo hello >README.md
git add -A
git -c user.name=inbox -c user.email=inbox@example.invalid commit -qm "initial commit"

teamctl start fable --no-attach --skip-beads >/dev/null 2>&1
teamctl spawn qa flash --no-kickoff >/dev/null 2>&1
sleep 2
SESSION="$(teamctl status --json | jq -r .session)"
LEAD_PANE="$(teamctl status --json | jq -r '.agents[] | select(.role == "lead") | .pane')"
PANE="$(teamctl status --json | jq -r '.agents[] | select(.role == "qa") | .pane')"
[ -n "$LEAD_PANE" ] && [ "$LEAD_PANE" != "null" ] && [ -n "$PANE" ] || {
  echo "setup failed: no panes"
  exit 1
}
WINDOW="$(tmx display-message -p -t "$LEAD_PANE" '#{window_id}')"
tmx set-option -t "$SESSION" window-size manual >/dev/null 2>&1
tmx resize-window -t "$WINDOW" -x 200 -y 50 >/dev/null 2>&1
STATE_DIR="$(ls -d "$WOLFMUX_DATA"/state/*/ 2>/dev/null | head -1)"
STATE_DIR="${STATE_DIR%/}"
INBOX="$STATE_DIR/inbox"

inbox_file() { printf '%s\n' "$INBOX/$1"; }
pending_dir() { printf '%s\n' "$STATE_DIR/nudge/$1.pending"; }
notices() { teamctl capture "$1" --all 2>/dev/null | grep -c "$2"; }
clients() { tmx list-clients -t "$SESSION" -F x 2>/dev/null | wc -l | tr -d ' '; }
badge() { teamctl _inbox-badge "$SESSION" 2>&1; }
# Since v1.20.0 the badge counts the HUMAN's unread Beads messages, not these notices
# (the human-messages section below). The checks about a notice's new-ness count it the
# way the badge used to: every role's new notices, through teamctl inbox's own reader.
notices_new() { teamctl inbox --all --json --keep 2>/dev/null | jq '[.[] | select(.new)] | length'; }
# notify_deliver writes OSC 9 with no newline, so several banners land on one line:
# count the OCCURRENCES, not the lines. "1 notice waiting" is singular on purpose.
banners() { grep -o 'notices\{0,1\} waiting' "$WOLFMUX_NOTIFY_TTY" 2>/dev/null | wc -l | tr -d ' '; }
# state_of <role> <line-number> — the two-letter state column of one line
state_of() { awk -F'\t' -v n="$2" 'NR == n { print $3 }' "$(inbox_file "$1")" 2>/dev/null; }
# inbox_count_new_of <role> — notices this ONE role has that the human has not expanded
# (the badge itself counts the whole team, which is what the human wants to see)
inbox_count_new_of() { awk -F'\t' 'NF >= 4 && substr($3, 1, 1) == "n" { n++ } END { print n + 0 }' "$(inbox_file "$1")" 2>/dev/null; }
# A hook runs with the agent's own environment, in the agent's own directory, IN the agent's
# own pane: tmux put TMUX and TMUX_PANE into the pane's processes, Claude Code hands its
# environment to hooks, and the pane's process is one of the hook's ancestors. That last part
# is the pane proof (lib/common.sh identity_in_own_pane). Here the stub agent is not the hook's
# parent, so tests/fake-ps grafts this test shell under the pane's process.
pane_of_role() { tmx list-panes -s -t "$SESSION" -F '#{@ai_role} #{pane_id}' 2>/dev/null | awk -v r="$1" '$1 == r { print $2; exit }'; }
hook() { # <role> <_inbox-stop|_inbox-prompt>
  hook_in "$(pane_of_role "$1")" "$1" "$2"
}
# hook_in <pane> <role> <hook> — the hook as the agent IN that pane runs it. The fixture itself
# asks the real tmux, so a check that breaks tmux on PATH breaks only the hook's own reads.
REAL_TMUX="$(command -v tmux)"
hook_in() {
  # t58 #3: run inside that pane for real (tests/in-pane hands it to the pane's request server)
  (cd "$PROJECT" && unset TMUX TMUX_PANE && IN_PANE_TARGET="$1" \
    TEAM_ROLE="$2" WOLFMUX_TEAM=default "$REPO/tests/in-pane" "$3" </dev/null 2>/dev/null)
}
# hook_bare <role> <hook> — the same hook with the agent's environment and no pane at all: a
# background chat of Claude's daemon that inherited it (2026-10-19). It must be given nothing.
hook_bare() {
  (cd "$PROJECT" && TEAM_ROLE="$1" WOLFMUX_TEAM=default BEADS_ACTOR="$1" teamctl "$2" </dev/null 2>/dev/null)
}
# delivered_of <role> <text> <true|false> — has the agent been given the notice naming text?
delivered_of() {
  teamctl inbox "$1" --keep --json | jq -e --arg t "$2" --argjson want "$3" '[.[] | select(.text | contains($t)) | .delivered] == [$want]' >/dev/null
}
# stop_continues <answer> — the Stop hook's answer that keeps the turn going (v1.22.1): the
# notices in hookSpecificOutput.additionalContext, which Claude Code shows as "Stop hook
# feedback", and no decision or reason key, which it would show as "Stop hook error"
stop_continues() {
  printf '%s' "$1" | jq -e '.hookSpecificOutput.hookEventName == "Stop" and (.hookSpecificOutput.additionalContext | type) == "string" and (has("decision") | not) and (has("reason") | not)' >/dev/null
}
# stop_body — what the agent is given, read from that answer on stdin
stop_body() { jq -r '.hookSpecificOutput.additionalContext'; }
attach_client() {
  script -q /dev/null tmux -L "$WOLFMUX_TMUX_SOCKET" attach -t "$SESSION" >/dev/null 2>&1 &
  ATTACH_PID=$!
  disown "$ATTACH_PID" 2>/dev/null || true
  sleep 1
}
detach_client() {
  [ -z "$ATTACH_PID" ] || kill "$ATTACH_PID" 2>/dev/null
  ATTACH_PID=""
  sleep 1
}

echo "== the agent's settings file carries both hooks, and keeps the notification one"
SETTINGS="$STATE_DIR/settings/lead.json"
check "settings: the lead's Stop array has FOUR entries, the notification hook, the inbox hook, the turn hook (v1.24.0) and the wake waiter" '[ "$(jq ".hooks.Stop | length" "$SETTINGS")" = "4" ] && jq -e ".hooks.Stop[].hooks[].command | select(test(\"_notify$\"))" "$SETTINGS" && jq -e ".hooks.Stop[].hooks[].command | select(test(\"_inbox-stop\"))" "$SETTINGS"'
# v1.23.0: the wake waiter, the lead's only, on Stop and SessionStart: asyncRewake, the 7-day
# timeout, its own summary line, and the command EXECs teamctl so no shell sits in between
WAKE_HOOK_JQ='[.hooks.Stop[].hooks[], .hooks.SessionStart[].hooks[]] | map(select(.command | test("_inbox-wake$"))) | length == 2 and all(.asyncRewake == true and .timeout == 604800 and .rewakeSummary == "wolfmux: team notice" and (.command | startswith("exec \"")))'
check "settings: the lead's wake waiter is on Stop and SessionStart, asyncRewake, timeout 604800, its summary, exec'd" 'jq -e "$WAKE_HOOK_JQ" "$SETTINGS"'
check "settings: a worker's file has no wake waiter, and its Stop array keeps three entries (v1.24.0: the turn hook)" '! grep -q "_inbox-wake" "$STATE_DIR/settings/qa.json" && [ "$(jq ".hooks.Stop | length" "$STATE_DIR/settings/qa.json")" = "3" ] && [ "$(jq ".hooks.SessionStart // [] | length" "$STATE_DIR/settings/qa.json")" = "1" ]'
check "settings: UserPromptSubmit runs the inbox hook" 'jq -e ".hooks.UserPromptSubmit[0].hooks[0].command | test(\"_inbox-prompt\")" "$SETTINGS"'
check "settings: nothing of this went into your own ~/.claude/settings.json" '[ ! -e "$WORK/.claude" ]'

echo "== the badge is empty at zero, and never fails whatever it is handed"
check "badge: no notices at all -> prints nothing, exits 0" '[ -z "$(badge)" ] && teamctl _inbox-badge "$SESSION" >/dev/null 2>&1'
check "badge: no session name -> prints nothing, exits 0" '[ -z "$(teamctl _inbox-badge 2>&1)" ] && teamctl _inbox-badge >/dev/null 2>&1'
check "badge: a session that does not exist -> prints nothing, exits 0" '[ -z "$(teamctl _inbox-badge "no-such-session-$$" 2>&1)" ] && teamctl _inbox-badge "no-such-session-$$" >/dev/null 2>&1'
check "badge: a root that is not a directory -> prints nothing, exits 0" '[ -z "$(teamctl _inbox-badge "$SESSION" /no/such/root default 2>&1)" ]'
check "badge: an invalid team name -> prints nothing, exits 0" '[ -z "$(teamctl _inbox-badge "$SESSION" "$PROJECT" "../escape" 2>&1)" ]'
/bin/mkdir -p "$INBOX"
printf 'junk with no tabs at all\n\n\t\t\n' >"$(inbox_file lead)"
check "badge: a damaged inbox file -> prints nothing, exits 0" '[ -z "$(badge)" ] && teamctl _inbox-badge "$SESSION" >/dev/null 2>&1'
/bin/rm -f "$(inbox_file lead)"

echo "== v1.20.0: the number is the human's unread Beads messages, and it opens them"
# Never the live Beads store. The hook is run the way bd runs it (the bead id and the event
# as arguments, the bead's JSON on stdin, in the caller's directory), with JSON shaped as bd
# 1.3.0 sends it (measured on a scratch store, 2026-10-15), and bd itself is a fake on PATH
# that records every call: "<BEADS_ACTOR>|<arguments>".
US="$(printf '\037')"
HUMAN_INDEX="$STATE_DIR/human-inbox" # the default team: its state IS the project's
FAKE_BIN="$WORK/fake-bin"
BD_LOG="$WORK/bd-calls"
BD_LIST="$WORK/bd-list.json"
/bin/mkdir -p "$FAKE_BIN"
printf '%s\n' '#!/bin/bash' 'printf "%s|%s\n" "${BEADS_ACTOR:-}" "$*" >>"$FAKE_BD_LOG"' \
  'case "$1" in list) /bin/cat "$FAKE_BD_LIST" ;; show) echo "SHOW $2" ;; esac' >"$FAKE_BIN/bd"
chmod +x "$FAKE_BIN/bd"
fake_bd() { (cd "$PROJECT" && PATH="$FAKE_BIN:$PATH" FAKE_BD_LOG="$BD_LOG" FAKE_BD_LIST="$BD_LIST" "$@"); }
bd_calls() { awk 'END { print NR + 0 }' "$BD_LOG" 2>/dev/null; }
# bead_json <id> <assignee> <status> <title> [<created_at>]
bead_json() {
  jq -cn --arg id "$1" --arg a "$2" --arg s "$3" --arg t "$4" --arg c "${5:-2026-10-14T04:22:25.93691Z}" \
    '{id: $id, title: $t, description: "body", status: $s, priority: 2, issue_type: "message",
      assignee: $a, owner: "x@example.invalid", created_at: $c,
      created_by: "communication-management.lead", updated_at: $c, ephemeral: true}'
}
# bd_hook <event> <json> [<actor>]. The actor is picked so that the hook's OTHER job, the
# nudge, has nobody to tell (the assignee itself, or `human`, who has no pane): a pane
# notice filed here would be counted by the notice checks further down.
bd_hook() {
  (cd "$PROJECT" && printf '%s' "$2" | WOLFMUX_BIN_DIR="$REPO/bin" BEADS_ACTOR="${3:-communication-management.lead}" \
    "$WOLFMUX_HOME/hooks/beads-nudge" "$(printf '%s' "$2" | jq -r .id)" "$1" >/dev/null 2>&1)
}
index_rows() { awk -F"$US" 'NF >= 4' "$HUMAN_INDEX" 2>/dev/null | awk 'END { print NR + 0 }'; }
index_ids() { awk -F"$US" 'NF >= 4 { printf "%s ", $1 }' "$HUMAN_INDEX" 2>/dev/null; }
# The hook writes in the background, so a check waits (5 s at most) for the FILE — never bd.
wait_rows() {
  local n=0
  while [ "$(index_rows)" != "$1" ] && [ "$n" -lt 50 ]; do
    sleep 0.1
    n=$((n + 1))
  done
}

bd_hook create "$(bead_json m-1 human open 'First, with a	tab' 2026-10-14T01:00:00Z)"
wait_rows 1
check "hook: an open message for the human adds a row on create" '[ "$(index_ids)" = "m-1 " ]'
check "hook: the row is id, sender, subject, created (epoch), and a tab in the subject is a space" 'grep -q "^m-1${US}communication-management.lead${US}First, with a tab${US}[0-9][0-9]*\$" "$HUMAN_INDEX"'
bd_hook create "$(bead_json m-x lead open 'For the lead')" lead
bd_hook create "$(bead_json m-2 human open 'Second' 2026-10-14T02:00:00Z)"
bd_hook create "$(bead_json m-3 human open 'Third' 2026-10-14T03:00:00Z)"
wait_rows 3
sleep 1
check "hook: a message for somebody else is not the human's" '[ "$(index_ids)" = "m-3 m-2 m-1 " ]'
check "hook: newest first" '[ "$(head -1 "$HUMAN_INDEX" | cut -d "$US" -f1)" = "m-3" ]'
check "hook: no temp file or lock left behind" '[ -z "$(ls -A "$STATE_DIR" | grep "human-inbox\.")" ]'
: >"$BD_LOG"
check "badge: three unread messages read 📨 3" '[ "$(fake_bd teamctl _inbox-badge "$SESSION")" = "📨 3" ]'
check "badge: and it ran bd zero times to say so" '[ "$(bd_calls)" = "0" ]'
bd_hook close "$(bead_json m-1 human closed 'First')"
wait_rows 2
check "hook: a message marked read is dropped on close" '[ "$(index_ids)" = "m-3 m-2 " ]'
bd_hook update "$(bead_json m-2 qa open 'Second')" qa
wait_rows 1
check "hook: a message handed to somebody else is dropped on reassign" '[ "$(index_ids)" = "m-3 " ]'
check "badge: one left reads 📨 1" '[ "$(badge)" = "📨 1" ]'

# The popup: the index is drawn at once, then ONE targeted bd call puts it right. Beads
# says m-3 and m-7 are open (m-7 arrived while no hook ran, m-3 is still there).
jq -n "[$(bead_json m-7 human open 'Arrived unseen' 2026-10-14T05:00:00Z), $(bead_json m-3 human open 'Third' 2026-10-14T03:00:00Z)]" >"$BD_LIST"
: >"$BD_LOG"
fake_bd teamctl _human-inbox --print >"$WORK/popup-print" 2>&1
check "popup: opening it makes exactly ONE bd call" '[ "$(bd_calls)" = "1" ]'
check "popup: and it is the targeted one, never the whole store" 'grep -q "|list --assignee human --type message --status open --limit 0 --json$" "$BD_LOG"'
check "popup: the index now says what Beads says, newest first" '[ "$(index_ids)" = "m-7 m-3 " ]'
check "popup: rows carry the number, the sender, the subject and the age" 'grep -qE "^ +1  m-7  communication-management.lead  Arrived unseen  [0-9]+[mhd]$" "$WORK/popup-print"'
: >"$BD_LOG"
printf 'q' | fake_bd teamctl _human-inbox >/dev/null 2>&1
check "popup, interactive: opened and closed with q, still exactly one bd call" '[ "$(bd_calls)" = "1" ] && grep -q "|list --assignee human " "$BD_LOG"'
: >"$BD_LOG"
printf 'jrq' | fake_bd teamctl _human-inbox >/dev/null 2>&1
check "popup: r marks the selected message read, AS the human" 'grep -qx "human|close m-3 -r read" "$BD_LOG"'
check "popup: and drops it from the index at once" '[ "$(index_ids)" = "m-7 " ]'
: >"$BD_LOG"
printf 'anq' | fake_bd teamctl _human-inbox >/dev/null 2>&1
check "popup: a then n marks nothing" '! grep -q "|close" "$BD_LOG"'
jq -n "[$(bead_json m-7 human open 'Arrived unseen' 2026-10-14T05:00:00Z), $(bead_json m-8 human open 'Eighth' 2026-10-14T06:00:00Z)]" >"$BD_LIST"
: >"$BD_LOG"
printf 'ayq' | fake_bd teamctl _human-inbox >/dev/null 2>&1
check "popup: a then y marks them all read in ONE bd call, as the human" '[ "$(grep -c "|close" "$BD_LOG")" = "1" ] && grep -qx "human|close m-8 m-7 -r read" "$BD_LOG"'
check "badge: hidden at 0" '[ -z "$(badge)" ] && [ "$(index_rows)" = "0" ]'
printf 'keep-1%scomms%sKept%s1760000000\n' "$US" "$US" "$US" >"$HUMAN_INDEX"
printf 'bd: database is locked\n' >"$BD_LIST"
fake_bd teamctl _human-inbox --print >"$WORK/popup-print" 2>&1
check "popup: a bd answer that is not a list leaves the index as it was, and says so" '[ "$(index_ids)" = "keep-1 " ] && grep -q "could not refresh" "$WORK/popup-print"'
printf '[]\n' >"$BD_LIST"
: >"$BD_LOG"
WOLFMUX_HUMAN=ammar fake_bd teamctl _human-inbox --print >/dev/null 2>&1
check "WOLFMUX_HUMAN: the popup asks Beads for that name" 'grep -q "|list --assignee ammar " "$BD_LOG" && [ "$(index_rows)" = "0" ]'
(cd "$PROJECT" && bead_json m-9 ammar open 'For ammar' | WOLFMUX_HUMAN=ammar WOLFMUX_BIN_DIR="$REPO/bin" "$WOLFMUX_HOME/hooks/beads-nudge" m-9 create >/dev/null 2>&1)
wait_rows 1
check "WOLFMUX_HUMAN: and the hook keeps that name's messages" '[ "$(index_ids)" = "m-9 " ]'
/bin/rm -f "$HUMAN_INDEX"

echo "== v1.20.0: a pane a human is watching is never typed into (policy human-pane-typing off)"
# Ammar, 2026-10-15: "i still see beads messages in my terminal". v1.16.1 typed into an
# attached lead's pane once it had been quiet for WOLFMUX_NUDGE_LEAD_IDLE, and at once
# while he was looking at another pane. The default now is never, for the lead's pane of
# an attached team and for whatever pane an attached client is showing; such a notice is
# filed and the agent's own hooks hand it over. A second worker, aux, is the "other
# workers still are" half: the human looks at qa, and aux must still be typed into.
teamctl spawn aux flash --no-kickoff >/dev/null 2>&1
sleep 2
AUX_PANE="$(teamctl status --json | jq -r '.agents[] | select(.role == "aux") | .pane')"
attach_client
tmx select-window -t "$WINDOW" >/dev/null 2>&1
tmx select-pane -t "$PANE" >/dev/null 2>&1 # the human is looking at the qa pane
sleep 4                                    # longer than any idle window this suite uses
check "setup: one client attached, showing qa, a second worker aux, and the policy at its default off" '[ "$(clients)" = "1" ] && [ "$(tmx list-clients -F "#{pane_id}")" = "$PANE" ] && [ -n "$AUX_PANE" ] && [ "$AUX_PANE" != "null" ] && teamctl policy | grep -qE "^  human-pane-typing +off "'
HBEFORE="$(notices lead "Beads update for lead")"
teamctl nudge lead --id human-lead-1 >"$WORK/human-lead-1.log" 2>&1
HUMAN_LEAD_STATUS=$?
sleep 2
# v1.23.0 (issue #34): the client shows qa, so nobody is USING the lead's pane. A Claude-family
# lead is still never typed into while a client is attached; the sender is told it is held.
check "attached + the lead pane: filed, not typed (exit 4), and the sender is told it is held" '[ "$HUMAN_LEAD_STATUS" -eq 4 ] && grep -q "^filed: held for lead" "$WORK/human-lead-1.log" && grep -q "no wake waiter runs for it" "$WORK/human-lead-1.log"'
check "attached + the lead pane: nothing reached it, though it is quiet and not on screen" '[ "$(notices lead "Beads update for lead")" = "$HBEFORE" ] && ! teamctl capture lead --all | grep -q "human-lead-1"'
check "attached + the lead pane: no waiter was parked either, so nothing types it in later" '[ ! -d "$(pending_dir lead)" ]'
check "attached + the lead pane: the event log names the rule and what the sender was told" 'grep -q "human-pane-typing=off: a client is attached.*held for lead" "$STATE_DIR/events.jsonl"'
# v1.23.0: nobody is using the lead's pane (the client shows qa), but a client IS attached:
# its Stop hook stays silent, because Claude Code would print the notice in full in the pane
# ("Stop hook feedback"). The wake waiter hands it over instead, and a wake prints one line.
# The waiter's exit status is that of the bin/teamctl process itself: Claude Code wakes the
# agent on the PROCESS exit code 2, so set +e and main's own error handling must keep it.
check "attached + the lead pane not in use: its Stop hook still prints nothing, the notice waits" '[ -z "$(hook lead _inbox-stop)" ] && delivered_of lead human-lead-1 false'
WOLFMUX_WAKE_POLL=1 hook_in "$LEAD_PANE" lead _inbox-wake >"$WORK/human-lead-wake.out"
HUMAN_LEAD_WAKE_RC=$?
check "attached + the lead pane not in use: the wake waiter PROCESS exits 2 with the notice, and it is delivered" '[ "$HUMAN_LEAD_WAKE_RC" -eq 2 ] && grep -q "human-lead-1" "$WORK/human-lead-wake.out" && delivered_of lead human-lead-1 true'
check "attached + the lead pane not in use: the next prompt then has nothing left to hand over" '[ -z "$(hook lead _inbox-prompt)" ]'
/bin/rm -f "$INBOX/.stop.lead" "$INBOX/.wake.lead"
QBEFORE="$(notices qa "Beads update for qa")"
teamctl nudge qa --id human-qa-1 >"$WORK/human-qa-1.log" 2>&1
HUMAN_QA_STATUS=$?
sleep 2
check "attached + the human viewing the qa pane: qa is not typed into (exit 4)" '[ "$HUMAN_QA_STATUS" -eq 4 ] && grep -q "an attached client shows this pane" "$WORK/human-qa-1.log" && [ "$(notices qa "Beads update for qa")" = "$QBEFORE" ]'
check "attached + the human viewing qa: it is filed, qa's Stop hook keeps quiet, its next prompt hands it over" 'grep -q "human-qa-1" "$(inbox_file qa)" && [ -z "$(hook qa _inbox-stop)" ] && delivered_of qa human-qa-1 false && hook qa _inbox-prompt | grep -q "human-qa-1" && delivered_of qa human-qa-1 true'
teamctl nudge aux --id human-aux-1 >"$WORK/human-aux-1.log" 2>&1
HUMAN_AUX_STATUS=$?
sleep 2
check "attached + the human viewing qa: ANOTHER worker, aux, is typed into exactly as before" '[ "$HUMAN_AUX_STATUS" -eq 0 ] && teamctl capture aux --all | grep -q "Beads update for aux (human-aux-1)"'
LPBEFORE="$(notices lead "Policy changed")"
teamctl policy lead-teams on >/dev/null 2>&1
sleep 2
check "attached + a policy notice for the lead (notify_lead): filed, never typed" '[ "$(notices lead "Policy changed")" = "$LPBEFORE" ] && grep -q "Policy changed: lead-teams = on" "$(inbox_file lead)"'
# A notice already PARKED for a pane must not be typed once the human starts watching it:
# the waiter asks the same question before every line. aux gets a half-typed line, so the
# notice parks; then the human looks at aux and the line goes. It waits while he watches,
# and arrives by itself once he looks away.
tmx send-keys -t "$AUX_PANE" -l "aux has a half typed line" >/dev/null 2>&1
sleep 0.5
teamctl nudge aux --id parked-aux-1 >"$WORK/parked-aux-1.log" 2>&1
PARKED_AUX_STATUS=$?
check "parked then watched: the notice parks behind aux's half-typed line (exit 3)" '[ "$PARKED_AUX_STATUS" -eq 3 ] && [ -d "$(pending_dir aux)" ]'
tmx select-pane -t "$AUX_PANE" >/dev/null 2>&1
tmx send-keys -t "$AUX_PANE" Enter >/dev/null 2>&1
sleep 5
check "parked then watched: while the human watches aux, the waiter types nothing" '! teamctl capture aux --all | grep -q "(parked-aux-1)" && [ -d "$(pending_dir aux)" ]'
tmx select-pane -t "$PANE" >/dev/null 2>&1
sleep 5
check "parked then watched: once the human looks away, it arrives by itself" 'teamctl capture aux --all | grep -q "Beads update for aux (parked-aux-1)" && [ ! -d "$(pending_dir aux)" ]'

echo "== v1.20.0: the Stop hook says nothing in a pane a human is watching; the next prompt carries it"
# Ammar, 2026-10-15, a screenshot of the pane he watches: "Stop hook error: [wolfmux] You
# have team notices: …" — "i am still seeing such messages". Claude Code prints a Stop
# hook's reason in the pane; a UserPromptSubmit hook's output reaches the model alone.
# Still attached here, showing qa. WOLFMUX_NUDGE_TYPE=off files each notice without
# typing it, so the Stop hook is the only thing that could hand it over.
FAKE_TMUX_DIR="$WORK/fake-tmux"
/bin/mkdir -p "$FAKE_TMUX_DIR"
# a tmux that fails ONE subcommand, FAKE_TMUX_FAIL, and hands every other to the real one
printf '#!/bin/sh\nfor a in "$@"; do [ "$a" = "$FAKE_TMUX_FAIL" ] && exit 1; done\nexec "%s" "$@"\n' "$(command -v tmux)" >"$FAKE_TMUX_DIR/tmux"
chmod +x "$FAKE_TMUX_DIR/tmux"
/bin/rm -f "$INBOX/.stop.lead" "$INBOX/.stop.qa" "$INBOX/.stop.aux"
stop_silent_events() { grep -c '"type":"inbox-stop-silent"' "$STATE_DIR/events.jsonl" 2>/dev/null || true; }
SILENT_BEFORE="$(stop_silent_events)"
# v1.23.0: "watched" is a pane a client SHOWS and a human uses (its terminal has focus: a pty
# client that sends no focus reports reads focused from the start). So the client shows the
# lead's pane for these checks, and goes back to qa after them.
tmx select-pane -t "$LEAD_PANE" >/dev/null 2>&1
WOLFMUX_NUDGE_TYPE=off teamctl nudge lead --id silent-lead-1 >/dev/null 2>&1
hook lead _inbox-stop >"$WORK/silent-lead.out"
SILENT_LEAD_STATUS=$?
check "watched lead pane: the Stop hook exits 0 and prints NOTHING" '[ "$SILENT_LEAD_STATUS" -eq 0 ] && [ ! -s "$WORK/silent-lead.out" ]'
check "watched lead pane: the notice is still undelivered, waiting for the next prompt" 'delivered_of lead silent-lead-1 false'
check "watched lead pane: one event line says why, and the cooldown stamp is left alone" '[ "$(stop_silent_events)" -gt "$SILENT_BEFORE" ] && grep "\"type\":\"inbox-stop-silent\"" "$STATE_DIR/events.jsonl" | tail -1 | grep -q "next prompt (human-pane-typing=off: an attached client shows this pane and its terminal has focus" && [ ! -e "$INBOX/.stop.lead" ]'
check "watched lead pane (TMUX_PANE named directly): silent as well" '[ -z "$(hook_in "$LEAD_PANE" lead _inbox-stop)" ] && delivered_of lead silent-lead-1 false'
PROMPT_SILENT="$(hook lead _inbox-prompt)"
check "watched lead pane: the next prompt hands it over and marks it delivered" 'printf "%s" "$PROMPT_SILENT" | grep -q "silent-lead-1" && printf "%s" "$PROMPT_SILENT" | grep -q "bd list --assignee lead" && delivered_of lead silent-lead-1 true'
check "watched lead pane: after that the Stop hook has nothing left to say" '[ -z "$(hook lead _inbox-stop)" ]'
tmx select-pane -t "$PANE" >/dev/null 2>&1 # the client shows qa again
WOLFMUX_NUDGE_TYPE=off teamctl nudge lead --id bg-lead-1 >/dev/null 2>&1
check "the same lead pane once the client shows qa (a background pane): the Stop hook stays silent (the waiter's job)" '[ -z "$(hook lead _inbox-stop)" ] && delivered_of lead bg-lead-1 false'
check "a background lead pane: the wake waiter process exits 2 and hands bg-lead-1 over" 'WOLFMUX_WAKE_POLL=1 hook_in "$LEAD_PANE" lead _inbox-wake | grep -q "bg-lead-1"; [ "${PIPESTATUS[0]}" -eq 2 ] && delivered_of lead bg-lead-1 true'
/bin/rm -f "$INBOX/.stop.lead" "$INBOX/.wake.lead"
WOLFMUX_NUDGE_TYPE=off teamctl nudge qa --id silent-qa-1 >/dev/null 2>&1
check "watched worker pane (the client shows qa): silent, both ways the fixture runs it" '[ -z "$(hook_in "$PANE" qa _inbox-stop)" ] && [ -z "$(hook qa _inbox-stop)" ] && delivered_of qa silent-qa-1 false && grep "\"type\":\"inbox-stop-silent\"" "$STATE_DIR/events.jsonl" | tail -1 | grep -q "an attached client shows this pane"'
check "watched worker pane: qa's next prompt hands it over" 'hook_in "$PANE" qa _inbox-prompt | grep -q "silent-qa-1" && delivered_of qa silent-qa-1 true'
echo "DEBUG aux $AUX_PANE"
WOLFMUX_NUDGE_TYPE=off teamctl nudge aux --id silent-aux-1; echo rc=$?
cat "$(inbox_file aux)"
teamctl inbox aux --keep --json
exit 0

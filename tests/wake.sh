#!/bin/bash
# tests/wake.sh — t72: mail that never reaches a lead (issues #103, #104, #105, #94, mail half of #97).
#
# Stage 1 of 2 (research and design): every check below names the issue it reproduces. The
# checks marked FAILS-TODAY fail on v1.29.2 for the reason given next to them; the others are
# guards that pass today and must keep passing after the build.
#
#   #103  a message across projects files its notice in the RECIPIENT's project
#        (today mail_quiet_route, lib/mail.sh, re-resolves the project from the caller's folder)
#   #105  a team's front door (policy mail-front <role>) receives mail from outside the team
#   #104  lead-wake on: an idle lead wakes while its pane is shown and focused, but not while
#        the human is typing (today a focused pane holds every notice until the next prompt)
#   #94  the wake waiter is armed at UserPromptSubmit too, and a waiter armed there hands over
#        only after an Esc marker in the transcript and the key-quiet time (an Esc ends a turn
#        without Stop; measured); a normal end (turn_duration) leaves it to the Stop waiter
#
# Standalone: its own WOLFMUX_DATA in a temp dir, no tmux server, no agents, no Claude. The tmux
# boundary (tm_session_exists) and the per-agent hand-over (_mail_deliver_to) are stubbed and
# record where a notice was filed. Run with BEADS_DIR unset and a short TMPDIR.
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/wm-wake.XXXXXX")"
WORK="$(cd "$WORK" && pwd -P)"
export WOLFMUX_HOME="$REPO/config/wolfmux"
export WOLFMUX_DATA="$WORK/data"
export WOLFMUX_PROVIDERS=""
export WOLFMUX_TMUX_SOCKET="wolfmux-test-wake-$$" # never the live server; nothing here starts one
unset WOLFMUX_ROOT TEAM_ROLE BEADS_ACTOR WOLFMUX_TEAM WOLFMUX_TEAM_ARG WOLFMUX_STORE WOLFMUX_SQLITE_BIN TMUX TMUX_PANE WOLFMUX_NOTIFY BEADS_DIR
unset WOLFMUX_LEAD_WAKE WOLFMUX_INBOX_WATCHED WOLFMUX_INBOX_CLIENTS WOLFMUX_HUMAN_PANE_TYPING

# Every module bin/teamctl loads, in its order (bin/teamctl:147).
for module in provider-env common registry tmuxctl worktree disk reclaim finish beads policy approvals agents views dashboard restore doctor brand notify inbox layout guard memory completion hooks store mail mailwait recall rotate stall tasks ledger offload metrics tokens prompts contract checks review budget fresh review-metrics clock clock-task ask authority stopgate preset operator cto-registry cto cto-address cto-human cto-ledger cto-memory anywhere; do
  # shellcheck source=/dev/null
  . "$WOLFMUX_HOME/lib/$module.sh"
done
TEAMCTL_SELF="$REPO/bin/teamctl"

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
cleanup() { /bin/rm -rf "$WORK"; }
trap cleanup EXIT

# --- stubs: the tmux boundary and the pane proof ------------------------------------------------
NOT_RUNNING="" # a session name that reads as not running
tm_session_exists() { [ "$1" != "$NOT_RUNNING" ]; } # which session is asked is recorded below
PANES_DOWN="" # panes that are not running (a stopped front door)
tm_pane_state() { case " $PANES_DOWN " in *" $1 "*) printf 'gone\n' ;; *) printf 'running\n' ;; esac; }
cto_session() { printf 'wolfmux-cto\n'; }
cto_lead_running() { return 1; }
cto_caller_in_cto_team() {
  caller_resolve
  [ "$CALLER_TEAM" = cto ] && [ -n "$CALLER_ROLE" ] && [ -z "$CALLER_NOT_HERE" ]
}
as_agent() { # <team> <role> — a proven agent
  CALLER_RESOLVED=1 CALLER_TEAM="$1" CALLER_ROLE="$2" CALLER_NOT_HERE=""
  export WOLFMUX_TEAM="$1" TEAM_ROLE="$2" BEADS_ACTOR
  BEADS_ACTOR="$(team_identity "$1" "$2")"
}
# The one hand-over (lib/mail.sh): record which state folder and role the notice was filed for.
DELIVERED="$WORK/delivered"
FAIL_DELIVER=0
eval "_real_mail_deliver_to() $(declare -f _mail_deliver_to | tail -n +2)"
_mail_deliver_to() { [ "$FAIL_DELIVER" -eq 0 ] || return 1; printf '%s|%s|%s\n' "$STATE_DIR" "$1" "$SESSION" >>"$DELIVERED"; }

# --- the world: a CTO home and two native projects (as tests/cto-address.sh builds it) ---------
new_repo() { # <dir>
  /bin/mkdir -p "$1"
  (cd "$1" && "$GIT_BIN" init -q -b main && echo hello >README.md && "$GIT_BIN" add -A \
    && "$GIT_BIN" -c user.name=test -c user.email=test@example.invalid commit -qm initial) >/dev/null
}
load_at() { # <dir> [<team>]
  cd "$1" || return 1
  WOLFMUX_TEAM_ARG="${2:-}" load_project
}
add_agent() { # <team> <role> <kind> [<spawned_by>] — and the team's session is s-<project>-<team>
  team_paths "$1"
  /bin/mkdir -p "$STATE_DIR/agents"
  [ -n "$(meta_get session 2>/dev/null)" ] || meta_put session "s-$(basename "$ROOT")-$1"
  "$JQ_BIN" -cn --arg r "$2" --arg k "$3" --arg s "${4:-}" \
    '{role:$r, kind:$k, created_at:"2026-12-05T10:00:00Z", spawned_by:$s, pane:("%"+$r)}' >"$STATE_DIR/agents/$2.json"
}
state_of() { # <dir> <team>
  printf '%s/state/%s/teams/%s\n' "$WOLFMUX_DATA" "$(project_key "$1")" "$2"
}
recipients_of() { # <dir> — every message's recipient in that project's store
  "$SQLITE_BIN" "$WOLFMUX_DATA/state/$(project_key "$1")/store.db" "SELECT recipient FROM msg ORDER BY id;" 2>/dev/null
}

HOME_DIR="$WOLFMUX_DATA/cto/home"
P1="$WORK/p1"
P2="$WORK/p2"
new_repo "$HOME_DIR"
new_repo "$P1"
new_repo "$P2"
for d in "$HOME_DIR" "$P1" "$P2"; do
  load_at "$d"
  store_set_kind native
  store_native_ensure
done
load_at "$HOME_DIR"
add_agent cto lead lead
add_agent cto comms worker
add_agent cto checker worker
load_at "$P1"
add_agent fe lead lead operator
add_agent fe w1 worker
add_agent default lead lead operator
add_agent default frontdesk worker
add_agent ops lead lead operator
add_agent ops desk worker
load_at "$P2"
add_agent x lead lead operator

write_registry() { # <name>=<root> ...
  local pair json='{"version":1,"projects":[],"requests":[]}' keys=""
  for pair in "$@"; do
    json="$(printf '%s' "$json" | "$JQ_BIN" -c --arg n "${pair%%=*}" --arg r "${pair#*=}" --arg k "$(project_key "${pair#*=}")" \
      '.projects += [{name:$n, root:$r, key:$k, granted_by:"human", granted_at:"2026-12-05T17:00:00Z", parent:""}]')"
    keys="$keys$(project_key "${pair#*=}")
"
  done
  printf '%s\n' "$json" >"$WOLFMUX_DATA/cto/projects.json"
  printf '%s' "$keys" >"$WOLFMUX_DATA/cto/granted-keys"
  if type _cto_sum_text >/dev/null 2>&1; then
    _cto_sum_text "$WOLFMUX_DATA/cto/projects.json" "$WOLFMUX_DATA/cto/granted-keys" >"$WOLFMUX_DATA/cto/registry.sum"
  fi
  printf '2026-12-05T17:00:00Z\treseal\t%s\thuman\t\n' "$(printf '%s' "$keys" | /usr/bin/tr '\n' ',')" >"$WOLFMUX_DATA/cto/changes.log"
}
: >"$WOLFMUX_DATA/cto/team.json"
write_registry "p1=$P1" "p2=$P2"

echo "== #103: a message across projects files its notice in the recipient's project"
# at <dir> <team> <role> — what the hand-over stub records for a notice filed right:
# that project's team state folder, the role, and that team's own tmux session.
at() {
  local st
  if [ "$2" = "$WOLFMUX_DEFAULT_TEAM" ]; then st="$WOLFMUX_DATA/state/$(project_key "$1")"; else st="$(state_of "$1" "$2")"; fi
  printf '%s|%s|s-%s-%s\n' "$st" "$3" "$(basename "$1")" "$2"
}
# From p1's folder, as p1's team fe lead: teamctl send cto.lead (the reported case).
load_at "$P1" fe
as_agent fe lead
: >"$DELIVERED"
out="$(cto_send_remote cto.lead "" "hi" "a question for the CTO" "" 2>&1)"
rc=$?
check "#103 guard: the message is written into the CTO home's store, for cto.lead" '[ "$rc" -eq 0 ] && [ "$(recipients_of "$HOME_DIR" | tail -1)" = "cto.lead" ]'
# v1.29.2: mail_quiet_route (lib/mail.sh:38) resolved the root from $PWD (p1), found no
# teams/cto there and returned 1, so mail_announce filed nothing (issue #103).
check "#103 a notice is filed for lead in the CTO home's team cto, in the CTO's session" '[ "$(cat "$DELIVERED")" = "$(at "$HOME_DIR" cto lead)" ]'
check "#103 the caller's project is loaded again afterwards" '[ "$ROOT" = "$P1" ] && [ "$TEAM" = fe ]'
# The --project case: WOLFMUX_ROOT names a third project (p2) while the folder is p1. The notice
# still lands in the CTO home, and nothing of the switch is left in the environment: a hack that
# exported WOLFMUX_ROOT inside _cto_enter_root would leave it pointing at the home.
load_at "$P1" fe
as_agent fe lead
export WOLFMUX_ROOT="$P2"
: >"$DELIVERED"
out="$(cto_send_remote cto.lead "" "hi again" "" "" 2>&1)"
check "#103 WOLFMUX_ROOT on a third project: the notice still lands in the CTO home" '[ "$(cat "$DELIVERED")" = "$(at "$HOME_DIR" cto lead)" ]'
cto_send_remote cto.lead "" "in this shell" "" "" >/dev/null 2>&1
check "#103 WOLFMUX_ROOT is the caller's own value after a send across projects" '[ "${WOLFMUX_ROOT:-}" = "$P2" ]'
unset WOLFMUX_ROOT
load_at "$P1" fe
: >"$DELIVERED"
cto_send_remote cto.lead "" "then local" "" "" >/dev/null 2>&1
_mail_send_one fe lead "local after remote" "" "" fe.w1 >/dev/null
check "#103 same-project mail right after a send across projects still lands in p1" '[ "$(tail -1 "$DELIVERED")" = "$(at "$P1" fe lead)" ]'
# The other direction: the CTO lead, in its home, writes to p1:fe.lead.
load_at "$HOME_DIR" cto
as_agent cto lead
: >"$DELIVERED"
out="$(cto_send_remote p1:fe.lead "" "Fix tags" "the body" "" 2>&1)"
rc=$?
check "#103 guard: CTO to p1:fe.lead is written into p1's store" '[ "$rc" -eq 0 ] && [ "$(recipients_of "$P1" | tail -1)" = "fe.lead" ]'
check "#103 CTO to p1:fe.lead: the notice is filed in p1's team fe" '[ "$(cat "$DELIVERED")" = "$(at "$P1" fe lead)" ]'
# A recipient in p1's default team: its identity is the bare role "lead".
: >"$DELIVERED"
out="$(cto_send_remote p1:default.lead "" "to the default team" "" "" 2>&1)"
check "#103 CTO to p1:default.lead: filed in p1's default team, not the CTO's own" '[ "$(cat "$DELIVERED")" = "$(at "$P1" default lead)" ]'
# A bare store identity is the default team, whatever team the sender named (mail.sh:27).
load_at "$P1" fe
: >"$DELIVERED"
( WOLFMUX_TEAM_ARG=fe; _mail_send_one default lead "from fe to default" "" "" fe.w1 >/dev/null )
check "#103 a bare identity is the default team even with --team fe" '[ "$(cat "$DELIVERED")" = "$(at "$P1" default lead)" ]'
# A task across projects takes the same path (cto_task_remote, lib/cto-address.sh).
load_at "$HOME_DIR" cto
as_agent cto lead
: >"$DELIVERED"
task_out="$(cto_task_remote p1:fe.lead "" 2 "Tag the release" "do it" "" 2>&1)"
task_rc=$?
check "#103 guard: the CTO task is written into p1's store, for fe.lead" '[ "$task_rc" -eq 0 ] && [ "$("$SQLITE_BIN" "$WOLFMUX_DATA/state/$(project_key "$P1")/store.db" "SELECT assignee FROM task ORDER BY id DESC LIMIT 1;")" = "fe.lead" ]'
check "#103 a CTO task for p1:fe.lead files its notice in p1's team fe" '[ "$(cat "$DELIVERED" 2>/dev/null)" = "$(at "$P1" fe lead)" ]'
# A team that is not running is normal: nothing filed, nothing said. A notice that could not be
# filed (here: the hand-over fails) is told to the sender, with exit 0: the message is stored,
# and a clock that saw a failure would un-mark its key and store it again (clock.sh).
: >"$DELIVERED"
NOT_RUNNING="s-p1-fe"
out="$(cto_send_remote p1:fe.lead "" "nobody runs" "" "" 2>&1)"
rc=$?
check "#103 a team that is not running: exit 0, nothing filed, no warning" '[ "$rc" -eq 0 ] && [ ! -s "$DELIVERED" ] && case "$out" in *"no notice"*) false ;; *) true ;; esac'
NOT_RUNNING=""
FAIL_DELIVER=1
out="$(cto_send_remote p1:fe.lead "" "hand-over fails" "" "" 2>&1)"
rc=$?
FAIL_DELIVER=0
check "#103 notice not filed: exit 0, the sender is told, an event is logged" '[ "$rc" -eq 0 ] && case "$out" in *"no notice"*) true ;; *) false ;; esac && grep -q "mail-notice-failed" "$WOLFMUX_DATA/state/$(project_key "$HOME_DIR")/teams/cto/events.jsonl"'
# The clock's own hand-over (clock.sh _clock_announce): a notice it cannot file is logged, and
# the send is still a success, so clock_remote_once keeps its key (no second escalation).
load_at "$P1" fe
clock_id="$(store_msg_create wolfmux fe.lead "Clock: overdue" "body" 2>/dev/null)"
/bin/mkdir -p "$STATE_DIR/clock/sent"
/bin/rm -f "$STATE_DIR/clock/sent/k59"
FAIL_DELIVER=1
clock_remote_once k59 _clock_announce "$clock_id"
rc=$?
FAIL_DELIVER=0
check "#103 clock: a notice it could not file keeps the key, exit 0, event logged" '[ -n "$clock_id" ] && [ "$rc" -eq 0 ] && [ -e "$STATE_DIR/clock/sent/k59" ] && grep -q "mail-notice-failed.*$clock_id" "$STATE_DIR/events.jsonl"'
# Review m261 point 4: the clock's event belongs to the SENDER's team. A clock mail for another
# team (here p1's default lead) switched STATE_DIR to that team before event_log ran.
load_at "$P1" fe
FE_EVENTS="$(state_of "$P1" fe)/events.jsonl"
clock_id2="$(store_msg_create wolfmux lead "Clock: overdue elsewhere" "body" 2>/dev/null)"
/bin/rm -f "$STATE_DIR/clock/sent/k59b"
FAIL_DELIVER=1
clock_remote_once k59b _clock_announce "$clock_id2"
FAIL_DELIVER=0
check "m261.4 clock: mail-notice-failed for another team's lead is logged in the sender's team" '[ -n "$clock_id2" ] && grep -q "mail-notice-failed.*$clock_id2" "$FE_EVENTS"'
# Review m261 point 3: a message that is stored but cannot be read back (store_item_json fails)
# reached mail_announce as an empty item, which returned 0: stored, no notice, nothing said.
load_at "$P1" fe
clock_id3="$(store_msg_create wolfmux fe.lead "Clock: unreadable" "body" 2>/dev/null)"
( store_item_json() { return 1; }; _clock_announce "$clock_id3" ) >/dev/null 2>&1
check "m261.3 clock: a stored message it cannot read back is logged, not skipped" '[ -n "$clock_id3" ] && grep -q "mail-notice-failed.*$clock_id3" "$FE_EVENTS"'
load_at "$P1" fe
as_agent fe lead
out="$( store_item_json() { return 1; }; cto_send_remote cto.lead "" "unreadable" "" "" 2>&1 )"
rc=$?
check "m261.3 send across projects: a stored message it cannot read back is told, exit 0" '[ "$rc" -eq 0 ] && case "$out" in *"no notice"*) true ;; *) false ;; esac'
# Review m261 point 2: cto_escalate (cto-human.sh) announced in a subshell with || true.
load_at "$P1" fe
as_agent fe lead
# the home store is found through team.json's key (cto-human.sh _cto_h_home_key)
printf '{"key":"%s"}\n' "$(project_key "$(cd -P "$HOME_DIR" && pwd -P)")" >"$WOLFMUX_DATA/cto/team.json"
out="$( cto_lead_running() { return 0; }; FAIL_DELIVER=1; cto_escalate wolfmux "Escalation: stuck" "body" 2>&1 )"
rc=$?
: >"$WOLFMUX_DATA/cto/team.json"
esc_id="$(printf '%s\n' "$out" | grep '^cto:m' | tail -1)"
check "m261.2 cto_escalate: a notice it could not file is told, exit 0, the id still printed" '[ "$rc" -eq 0 ] && [ -n "$esc_id" ] && case "$out" in *"no notice"*) true ;; *) false ;; esac'
check "m261.2 cto_escalate: ... and logged in the sender's team" '[ -n "$esc_id" ] && grep -q "mail-notice-failed.*$esc_id for cto.lead" "$FE_EVENTS"'
# Review m261 point 1: a notice the inbox cannot WRITE (lock, disk, permissions). inbox_add returned
# 0 and _mail_deliver_to ran _nudge_one with || true: stored, no notice, nothing said.
load_at "$P1" fe
FE_INBOX="$(state_of "$P1" fe)/inbox"
/bin/rm -rf "$FE_INBOX"
: >"$FE_INBOX" # a file where the folder should be: mkdir fails
( inbox_add lead beads "a notice" ) >/dev/null 2>&1
rc=$?
check "m261.1 inbox_add: a notice it cannot write returns 1" '[ "$rc" -eq 1 ]'
as_agent fe w1
out="$(
  _mail_deliver_to() { _real_mail_deliver_to "$@"; }
  tm_pane_for_role() { printf '%%lead\n'; }
  agent_attention() { :; }
  _mail_send_one fe lead "cannot be filed" "" "" fe.w1 2>&1 >/dev/null
)"
check "m261.1 send: a notice the inbox cannot write is told to the sender" 'case "$out" in *"no notice"*) true ;; *) false ;; esac'
check "m261.1 send: ... and logged in the sender's team" 'grep -q "mail-notice-failed.*fe.lead" "$FE_EVENTS"'
/bin/rm -f "$FE_INBOX"
# Review round 2 point 4: across teams, through teamctl send itself. _mail_send_target switches
# STATE_DIR to the recipient's team before the message is saved, so the failure was logged in ops.
load_at "$P1" fe
as_agent fe w1
OPS_STATE="$(state_of "$P1" ops)"
/bin/rm -rf "$OPS_STATE/inbox"
: >"$OPS_STATE/inbox"
: >"$OPS_STATE/events.jsonl"
out="$(
  _mail_deliver_to() { _real_mail_deliver_to "$@"; }
  tm_pane_for_role() { printf '%%lead\n'; }
  agent_attention() { :; }
  operator_send_guard() { OPERATOR_SENDER=fe.w1; }
  WOLFMUX_TEAM_ARG=fe cmd_send ops.lead "cannot be filed across teams" 2>&1 >/dev/null
)"
check "round 2.4 send fe -> ops.lead: a notice the inbox cannot write is told to the sender" 'case "$out" in *"no notice"*) true ;; *) false ;; esac'
check "round 2.4 send fe -> ops.lead: ... and logged in the sender's team fe, not in ops" 'grep -q "mail-notice-failed.*ops.lead" "$FE_EVENTS" && ! grep -q "mail-notice-failed" "$OPS_STATE/events.jsonl"'
/bin/rm -f "$OPS_STATE/inbox"
load_at "$P1" fe
as_agent fe lead
# The clock's mail about a blocked task names what it is stuck on: the reason and the blockers.
blocker_id="$(store_task_create fe.lead fe.w1 2 "Schema migration lands" "" 2>/dev/null)"
stuck_id="$(store_task_create fe.lead fe.w1 2 "Wire the new table" "" 2>/dev/null)"
store_task_dep_add "$stuck_id" "$blocker_id" >/dev/null 2>&1
store_task_note "$stuck_id" fe.w1 "the migration is not merged yet" >/dev/null 2>&1
CLOCK_BODY="$WORK/clock-body"
(
  _clock_qualified() { return 1; }
  store_clock_dispatch() { printf '%s\n' "$5" >"$CLOCK_BODY"; return 3; }
  clock_dispatch c1 1 blocked "$stuck_id" fe.w1 fe.lead 2026-12-06T10:00:00Z 2026-12-06T10:20:00Z
)
check "#105 clock: mail about a blocked task names its blocker by id and title" '[ -n "$blocker_id" ] && grep -q "^Blocked by: $blocker_id (Schema migration lands)" "$CLOCK_BODY"'
check "#105 clock: ... and the reason its worker gave" 'grep -q "^Why: .*the migration is not merged yet" "$CLOCK_BODY"'
# Same-project mail is not changed by the fix (the path that works today).
load_at "$P1" fe
as_agent fe w1
: >"$DELIVERED"
_mail_send_one fe lead "Done: x" "" "" fe.w1 >/dev/null
check "#103 guard: same-project mail still files its notice in that team" '[ "$(cat "$DELIVERED")" = "$(at "$P1" fe lead)" ]'

echo "== #105: a team's front door receives mail from outside the team"
check "#105 policy mail-front takes a role name (FAILS-TODAY: no such key)" 'policy_valid mail-front comms'
check "#105 policy mail-front off is the default (FAILS-TODAY)" '[ "$(policy_default mail-front)" = "off" ]'
load_at "$HOME_DIR" cto
meta_put policy_mail_front comms
load_at "$P1" fe
as_agent fe lead
: >"$DELIVERED"
out="$(cto_send_remote cto "" "need a decision" "body" "" 2>&1)"
check "#105 another project's mail to 'cto' goes to the front door cto.comms (FAILS-TODAY: cto.lead)" '[ "$(recipients_of "$HOME_DIR" | tail -1)" = "cto.comms" ]'
out="$(cto_send_remote cto.lead "" "for the lead" "body" "" 2>&1)"
check "#105 ... and so does mail addressed to cto.lead from outside (FAILS-TODAY: cto.lead)" '[ "$(recipients_of "$HOME_DIR" | tail -1)" = "cto.comms" ]'
# Inside one project: team ops names desk its front door; team fe writes to ops.lead.
load_at "$P1" ops
meta_put policy_mail_front desk
load_at "$P1" fe
as_agent fe lead
check "#105 another team's mail to ops.lead resolves to ops.desk (FAILS-TODAY: ops.lead)" '( _mail_send_target ops.lead && [ "$MAIL_SEND_TEAM.$MAIL_SEND_ROLE" = "ops.desk" ] )'
load_at "$P1" ops
as_agent ops desk
check "#105 guard: the front door's own mail to its lead is not redirected" '( _mail_send_target lead && [ "$MAIL_SEND_ROLE" = "lead" ] )'
as_agent ops lead
check "#105 guard: the lead still writes to its own front door" '( _mail_send_target desk && [ "$MAIL_SEND_ROLE" = "desk" ] )'
# A stopped front door (its pane is not running) or one not on record: the lead gets it, logged.
load_at "$P1" fe
as_agent fe lead
PANES_DOWN="%desk"
check "#105 a stopped front door: the lead gets the mail" '( _mail_send_target ops.lead && [ "$MAIL_SEND_TEAM.$MAIL_SEND_ROLE" = "ops.lead" ] )'
check "#105 ... and the fallback is logged in the recipient team" '/usr/bin/grep -q "\"type\":\"mail-front-fallback\".*not running" "$(state_of "$P1" ops)/events.jsonl"'
PANES_DOWN=""
# t102: a clock's stage 2 to the CTO team, from a project granted to it, reaches the CTO team's
# front door (cto.comms), whichever way the task names the CTO: "cto", "cto.lead", or the up route.
# Stage 2 of a handoff goes to the task's creator, which is "cto" for a task the CTO wrote.
# T102_RUN=1 (default) says the CTO lead runs, as the suite's other relay checks do; T102_RUN=0 leaves
# the suite's own cto_lead_running (not running), which decides the answer itself.
T102_RUN=1
t102_home_n() { recipients_of "$HOME_DIR" | /usr/bin/wc -l | /usr/bin/tr -d ' '; }
t102_stage2() { # <up> — fire stage 2 of a handoff clock whose up is <up> (tid and cid stay set)
  local tid cid
  T102_N="$(t102_home_n)"
  load_at "$P1" fe
  as_agent fe lead
  printf '{"key":"%s"}\n' "$(project_key "$(cd -P "$HOME_DIR" && pwd -P)")" >"$WOLFMUX_DATA/cto/team.json"
  tid="$(store_task_create cto fe.w1 2 "t102 $1" "x")"; T102_TID="$tid"
  cid="$(store_clock_set handoff "$tid" fe.w1 1 2 "$1" 2026-12-01T10:00:00Z)"
  store_clock_fire "$cid" 1 >/dev/null 2>&1
  ( [ "$T102_RUN" != 1 ] || cto_lead_running() { return 0; }
    clock_dispatch "$cid" 2 handoff "$tid" fe.w1 "$1" 2026-12-01T10:00:00Z 2026-12-01T10:02:00Z ) >/dev/null 2>&1
  : >"$WOLFMUX_DATA/cto/team.json"
}
t102_new() { echo "$(( $(t102_home_n) - T102_N )) $(recipients_of "$HOME_DIR" | tail -1)"; } # new home mails, last recipient
load_at "$HOME_DIR" cto
t102_front="$(meta_get policy_mail_front)" # the policy is on disk: restored after the cases that change it
t102_comms_pane="$(reg_field comms pane)"
check "t102 setup: the front door is comms, with a pane on record" '[ "$t102_front" = comms ] && [ -n "$t102_comms_pane" ]'
for t102_up in cto cto.lead; do
  t102_stage2 "$t102_up"
  check "t102 stage 2 up '$t102_up': one new mail in the CTO home, to the front door cto.comms (FAILS-TODAY: none)" '[ "$(t102_new)" = "1 cto.comms" ]'
  check "t102 stage 2 up '$t102_up': nothing is left in the project's own store addressed to the CTO (FAILS-TODAY)" '! recipients_of "$P1" | /usr/bin/grep -q "^cto"'
done
# the CTO role that is not the lead is written to as it is
t102_stage2 cto.checker
check "t102 stage 2 up cto.checker: goes to cto.checker, not the front door" '[ "$(t102_new)" = "1 cto.checker" ]'
# mail-front off in the CTO team: the lead gets it. Front door not running: the lead gets it.
t102_off="$( load_at "$HOME_DIR" cto; meta_put policy_mail_front off; t102_stage2 cto.lead; t102_new )"
load_at "$HOME_DIR" cto
meta_put policy_mail_front "$t102_front"
check "t102 stage 2 with mail-front off: cto.lead" '[ "$t102_off" = "1 cto.lead" ]'
t102_down="$( PANES_DOWN="$t102_comms_pane"; t102_stage2 cto; t102_new )"
check "t102 stage 2 with the front door not running: cto.lead" '[ "$t102_down" = "1 cto.lead" ]'
# the CTO lead is not running (the suite's own answer, not stubbed): the human gets it, as cto_escalate does
T102_RUN=0
t102_stage2 cto.lead
check "t102 stage 2, the CTO lead not running: to the human, as cto_escalate does (FAILS-TODAY: cto.lead)" '[ "$(t102_new)" = "1 human" ]'
T102_RUN=1
# a CTO name that does not exist cannot be relayed ever: the old local mail, once, and it says so
T102_N="$(t102_home_n)"
t102_stage2 cto.nobody
check "t102 stage 2 up cto.nobody: nothing in the CTO home" '[ "$(t102_new)" = "0 $(recipients_of "$HOME_DIR" | tail -1)" ]'
check "t102 ... the project's own store holds it for cto.nobody and says why (FAILS-TODAY: stage stranded)" '[ "$(recipients_of "$P1" | tail -1)" = "cto.nobody" ] && "$SQLITE_BIN" "$WOLFMUX_DATA/state/$(project_key "$P1")/store.db" "SELECT body FROM msg ORDER BY id DESC LIMIT 1;" | /usr/bin/grep -q "could not be relayed to cto.nobody"'
# once: the fallback fired the stage with its mail in one step. cto.nobody appears; a later look
# finds nothing due for that clock and the project's store holds exactly one mail for the task.
t102_task="$T102_TID"
check "t102 after the fallback the clock has no stage due (the fire and the mail were one write)" '! store_clocks_due_json | "$JQ_BIN" -e --arg r "$t102_task" "any(.[]; .ref == \$r)" >/dev/null'
load_at "$HOME_DIR" cto
add_agent cto nobody worker
t102_n1="$(recipients_of "$P1" | /usr/bin/grep -c "^cto.nobody$")"
load_at "$P1" fe
as_agent fe lead
check "t102 ... exactly one mail for it in the project's store, none in the CTO home, though cto.nobody now exists" '[ "$t102_n1" = 1 ] && [ "$(recipients_of "$HOME_DIR" | /usr/bin/grep -c "^cto.nobody$")" = 0 ]'
# an unproven caller (77) can heal: nothing local, the stage stays due; a proven caller relays it, once
T102_N="$(t102_home_n)"
load_at "$P1" fe
as_agent fe lead
t102_n2="$(recipients_of "$P1" | /usr/bin/wc -l | /usr/bin/tr -d ' ')"
printf '{"key":"%s"}\n' "$(project_key "$(cd -P "$HOME_DIR" && pwd -P)")" >"$WOLFMUX_DATA/cto/team.json"
t102_tid="$(store_task_create cto fe.w1 2 "t102 unproven" "x")"
t102_cid="$(store_clock_set handoff "$t102_tid" fe.w1 1 2 cto.checker 2026-12-01T10:00:00Z)"
store_clock_fire "$t102_cid" 1 >/dev/null 2>&1
( CALLER_NOT_HERE="not its pane"; clock_dispatch "$t102_cid" 2 handoff "$t102_tid" fe.w1 cto.checker 2026-12-01T10:00:00Z 2026-12-01T10:02:00Z ) >/dev/null 2>&1
check "t102 an unproven caller (77): nothing in the CTO home, nothing local, the stage still due (FAILS-TODAY: delivered locally)" '[ "$(t102_home_n)" = "$T102_N" ] && [ "$(recipients_of "$P1" | /usr/bin/wc -l | /usr/bin/tr -d " ")" = "$t102_n2" ] && store_clocks_due_json | "$JQ_BIN" -e --arg r "$t102_tid" "any(.[]; .ref == \$r)" >/dev/null'
( clock_dispatch "$t102_cid" 2 handoff "$t102_tid" fe.w1 cto.checker 2026-12-01T10:00:00Z 2026-12-01T10:02:00Z ) >/dev/null 2>&1
( clock_dispatch "$t102_cid" 2 handoff "$t102_tid" fe.w1 cto.checker 2026-12-01T10:00:00Z 2026-12-01T10:02:00Z ) >/dev/null 2>&1
check "t102 a later look by a proven caller relays it to cto.checker, and once" '[ "$(t102_home_n)" = "$((T102_N + 1))" ] && [ "$(recipients_of "$HOME_DIR" | tail -1)" = "cto.checker" ]'
: >"$WOLFMUX_DATA/cto/team.json"
# t103: a qualified up from a caller outside the CTO team (here the fe lead) cannot cross projects:
# it is not pending for ever; the loaded team's lead gets it once, and the mail says so.
printf '{"key":"%s"}\n' "$(project_key "$(cd -P "$HOME_DIR" && pwd -P)")" >"$WOLFMUX_DATA/cto/team.json"
load_at "$P1" fe
as_agent fe lead
p1_db="$WOLFMUX_DATA/state/$(project_key "$P1")/store.db"
t103_tid="$(store_task_create cto fe.w1 2 "t103 qualified" "x")"
t103_cid="$(store_clock_set handoff "$t103_tid" fe.w1 1 2 p2:x.lead 2026-12-01T10:00:00Z)"
store_clock_fire "$t103_cid" 1 >/dev/null 2>&1
t103_h="$(t102_home_n)"
t103_p2="$(recipients_of "$P2" | /usr/bin/wc -l | /usr/bin/tr -d ' ')"
( clock_dispatch "$t103_cid" 2 handoff "$t103_tid" fe.w1 p2:x.lead 2026-12-01T10:00:00Z 2026-12-01T10:02:00Z ) >/dev/null 2>&1
( clock_dispatch "$t103_cid" 2 handoff "$t103_tid" fe.w1 p2:x.lead 2026-12-01T10:00:00Z 2026-12-01T10:02:00Z ) >/dev/null 2>&1
check "t103 a qualified up from a non-CTO caller: fe.lead gets one mail that says why (FAILS-TODAY: nothing, pending)" '[ "$(recipients_of "$P1" | tail -1)" = "fe.lead" ] && [ "$(recipients_of "$P1" | /usr/bin/grep -c "^fe.lead$")" -ge 1 ] && "$SQLITE_BIN" "$p1_db" "SELECT body FROM msg ORDER BY id DESC LIMIT 1;" | /usr/bin/grep -q "could not cross projects"'
check "t103 ... the stage is fired once, and nothing reached the CTO home or project p2" '! store_clocks_due_json | "$JQ_BIN" -e --arg r "$t103_tid" "any(.[]; .ref == \$r)" >/dev/null && [ "$(t102_home_n)" = "$t103_h" ] && [ "$(recipients_of "$P2" | /usr/bin/wc -l | /usr/bin/tr -d " ")" = "$t103_p2" ] && [ "$("$SQLITE_BIN" "$p1_db" "SELECT count(*) FROM msg WHERE body LIKE \"%could not cross projects%\";")" = 1 ]'
# the owner IS the fallback lead (fe.lead): stage 2 is still delivered once, with the note
t103b_tid="$(store_task_create cto fe.lead 2 "t103 owner is lead" "x")"
t103b_cid="$(store_clock_set handoff "$t103b_tid" fe.lead 1 2 p2:x.lead 2026-12-01T10:00:00Z)"
store_clock_fire "$t103b_cid" 1 >/dev/null 2>&1
t103b_n="$("$SQLITE_BIN" "$p1_db" "SELECT count(*) FROM msg WHERE body LIKE '%could not cross projects%';")"
( clock_dispatch "$t103b_cid" 2 handoff "$t103b_tid" fe.lead p2:x.lead 2026-12-01T10:00:00Z 2026-12-01T10:02:00Z ) >/dev/null 2>&1
( clock_dispatch "$t103b_cid" 2 handoff "$t103b_tid" fe.lead p2:x.lead 2026-12-01T10:00:00Z 2026-12-01T10:02:00Z ) >/dev/null 2>&1
check "t103 ... owner is the fallback lead itself: delivered to fe.lead once, with the note" '[ "$(recipients_of "$P1" | tail -1)" = "fe.lead" ] && [ "$("$SQLITE_BIN" "$p1_db" "SELECT count(*) FROM msg WHERE body LIKE \"%could not cross projects%\";")" = "$((t103b_n + 1))" ] && ! store_clocks_due_json | "$JQ_BIN" -e --arg r "$t103b_tid" "any(.[]; .ref == \$r)" >/dev/null'
: >"$WOLFMUX_DATA/cto/team.json"
# a question's stage 2 for a lead whose front door was down when it was asked goes to the front door
# now (a real ask and its real clock). A cross-project ask to cto cannot be made: teamctl ask dies
# with "no such agent" for a team the project does not have, so no question names the CTO.
load_at "$P1" fe
as_agent fe lead
p1_db="$WOLFMUX_DATA/state/$(project_key "$P1")/store.db"
t102_q="$( PANES_DOWN="%desk"; _ask_enabled() { return 0; }; WOLFMUX_TEAM_ARG=fe cmd_ask ops.lead "t102 which branch?" --default main --within 5 2>/dev/null | tail -1 )"
check "t102 setup: a question asked of ops.lead while its door was down is held by the lead" '[ -n "$t102_q" ] && [ "$("$SQLITE_BIN" "$p1_db" "SELECT recipient FROM msg WHERE id=${t102_q#m};")" = "ops.lead" ]'
t102_qc="$(store_clock_set question "$t102_q" ops.lead 5 "" "" 2026-12-06T10:00:00Z 2>/dev/null)"
( clock_dispatch "$t102_qc" 1 question "$t102_q" ops.lead "" 2026-12-06T10:00:00Z 2026-12-06T10:05:00Z ) >/dev/null 2>&1
check "t102 question's default-applied mail goes to the front door ops.desk now it is up, a copy to the asker (FAILS-TODAY: ops.lead)" '[ -n "$t102_qc" ] && [ "$("$SQLITE_BIN" "$p1_db" "SELECT group_concat(recipient, \",\") FROM (SELECT recipient FROM msg ORDER BY id DESC LIMIT 2);")" = "fe.lead,ops.desk" -o "$("$SQLITE_BIN" "$p1_db" "SELECT group_concat(recipient, \",\") FROM (SELECT recipient FROM msg ORDER BY id DESC LIMIT 2);")" = "ops.desk,fe.lead" ]'
load_at "$P1" fe
as_agent fe lead
load_at "$P1" ops
meta_put policy_mail_front ghost
load_at "$P1" fe
as_agent fe lead
check "#105 a front door not on record: the lead gets the mail" '( _mail_send_target ops.lead && [ "$MAIL_SEND_ROLE" = "lead" ] )'
load_at "$P1" ops
meta_put policy_mail_front desk
load_at "$P1" fe
as_agent fe lead
check "#105 guard: the human's mail to ops.lead is not redirected" '( _mail_send_target ops.lead "$WOLFMUX_HUMAN" && [ "$MAIL_SEND_ROLE" = "lead" ] )'
check "#105 wolfmux's own clock mail for ops.lead goes to the front door" '( _mail_send_target ops.lead wolfmux && [ "$MAIL_SEND_ROLE" = "desk" ] )'
# A reply (--re) to a message the lead itself sent goes back to that lead.
load_at "$P1" ops
as_agent ops lead
lead_msg="$(_mail_send_one fe lead "question from ops" "" "" "$(team_identity ops lead)" 2>/dev/null | tail -1)"
load_at "$P1" fe
as_agent fe lead
check "#105 a reply to the lead's own message goes to that lead, not the front door" '[ -n "$lead_msg" ] && ( _mail_send_target ops.lead "$(team_identity fe lead)" "$lead_msg" && [ "$MAIL_SEND_ROLE" = "lead" ] )'
check "#105 guard: without --re the same sender reaches the front door" '( _mail_send_target ops.lead "$(team_identity fe lead)" && [ "$MAIL_SEND_ROLE" = "desk" ] )'
# Two front doors: fe names w1, ops names desk. Each hop is one step; a front door is never
# resolved again, so nothing bounces between them.
load_at "$P1" fe
meta_put policy_mail_front w1
load_at "$P1" ops
as_agent ops desk
check "#105 two front doors: ops.desk to fe.lead lands at fe.w1" '( _mail_send_target fe.lead && [ "$MAIL_SEND_TEAM.$MAIL_SEND_ROLE" = "fe.w1" ] )'
load_at "$P1" fe
as_agent fe w1
check "#105 two front doors: fe.w1 to ops.lead lands at ops.desk" '( _mail_send_target ops.lead && [ "$MAIL_SEND_TEAM.$MAIL_SEND_ROLE" = "ops.desk" ] )'
check "#105 two front doors: fe.w1 to ops.desk stays at ops.desk (a front door is never re-routed)" '( _mail_send_target ops.desk && [ "$MAIL_SEND_TEAM.$MAIL_SEND_ROLE" = "ops.desk" ] )'
load_at "$P1" fe
meta_put policy_mail_front off
# Review round 2 point 1: the default team's front door, and the CTO lead as the sender. The CTO
# lead signs its mail into another project as plain "cto"; read by the shape of the name that is a
# member of team default, so its mail to p1:default.lead counted as inside mail and went to the lead.
load_at "$P1" default
meta_put policy_mail_front frontdesk
load_at "$HOME_DIR" cto
as_agent cto lead
out="$(cto_send_remote p1:default.lead "" "from the CTO lead" "body" "" 2>&1)"
check "round 2.1 the CTO lead's mail to p1:default.lead lands at the default team's front door" '[ "$(recipients_of "$P1" | tail -1)" = "frontdesk" ]'
as_agent cto comms
out="$(cto_send_remote p1:default.lead "" "from cto.comms" "body" "" 2>&1)"
check "round 2.1 guard: cto.comms' mail to p1:default.lead lands there too" '[ "$(recipients_of "$P1" | tail -1)" = "frontdesk" ]'
load_at "$P1" default
as_agent default frontdesk
check "round 2.1 guard: the default team's own front door still writes to its lead" '( _mail_send_target lead && [ "$MAIL_SEND_ROLE" = "lead" ] )'
load_at "$P1" fe
as_agent fe lead
check "round 2.1 guard: fe's lead writing to default.lead reaches the front door" '( _mail_send_target default.lead && [ "$MAIL_SEND_TEAM.$MAIL_SEND_ROLE" = "default.frontdesk" ] )'
load_at "$P1" default
meta_put policy_mail_front off
# Review round 2 point 5: a reply to a lead's own message across projects reaches that lead. The
# message replied to lives in the replier's store, so CTO_RE stayed empty and the rule never ran;
# and the CTO lead is stored there as plain "cto", which never equalled cto.lead.
# (The CTO home's front door is still comms, from above.) The CTO lead writes to p1:fe.lead:
load_at "$HOME_DIR" cto
as_agent cto lead
cto_msg="$(cto_send_remote p1:fe.lead "" "a question from the CTO lead" "" "" 2>/dev/null | tail -1)"
load_at "$P1" fe
as_agent fe lead
out="$(cto_send_remote cto "" "Re: the question" "" "${cto_msg#p1:}" 2>&1)"
check "round 2.5 fe.lead's reply to the CTO lead's own message reaches cto.lead, not cto.comms" '[ -n "$cto_msg" ] && [ "$(recipients_of "$HOME_DIR" | tail -1)" = "cto.lead" ]'
out="$(cto_send_remote cto "" "Re: the question" "" "$cto_msg" 2>&1)"
check "round 2.5 ... and so does the reply that names the id as p1:<id>" '[ "$(recipients_of "$HOME_DIR" | tail -1)" = "cto.lead" ]'
load_at "$HOME_DIR" cto
as_agent cto comms
comms_msg="$(cto_send_remote p1:fe.lead "" "a note from cto.comms" "" "" 2>/dev/null | tail -1)"
load_at "$P1" fe
as_agent fe lead
out="$(cto_send_remote cto "" "Re: the note" "" "${comms_msg#p1:}" 2>&1)"
check "round 2.5 guard: a reply to cto.comms' message still reaches the front door" '[ -n "$comms_msg" ] && [ "$(recipients_of "$HOME_DIR" | tail -1)" = "cto.comms" ]'
# The other way: fe's front door is w1; fe.lead writes to the CTO, the CTO lead replies.
meta_put policy_mail_front w1
home_msg="$(cto_send_remote cto.lead "" "a question from fe.lead" "" "" 2>/dev/null | tail -1)"
load_at "$HOME_DIR" cto
as_agent cto lead
out="$(cto_send_remote p1:fe.lead "" "Re: your question" "" "$home_msg" 2>&1)"
check "round 2.5 the CTO's reply to fe.lead's own message reaches fe.lead, not fe.w1" '[ -n "$home_msg" ] && [ "$(recipients_of "$P1" | tail -1)" = "fe.lead" ]'
load_at "$P1" fe
as_agent fe w1
w1_msg="$(cto_send_remote cto "" "a note from fe.w1" "" "" 2>/dev/null | tail -1)"
load_at "$HOME_DIR" cto
as_agent cto lead
out="$(cto_send_remote p1:fe.lead "" "Re: your note" "" "$w1_msg" 2>&1)"
check "round 2.5 guard: a reply to fe.w1's message for fe.lead still reaches the front door" '[ -n "$w1_msg" ] && [ "$(recipients_of "$P1" | tail -1)" = "fe.w1" ]'
load_at "$P1" fe
meta_put policy_mail_front off
# Review round 3 item 1: the same for the DEFAULT team, whose lead is the bare "lead" here and is
# stored in the CTO home as p1:default.lead. Its front door is frontdesk.
load_at "$P1" default
meta_put policy_mail_front frontdesk
as_agent default lead
dhome_msg="$(cto_send_remote cto.lead "" "a question from the default lead" "" "" 2>/dev/null | tail -1)"
load_at "$HOME_DIR" cto
as_agent cto lead
out="$(cto_send_remote p1:default.lead "" "Re: your question" "" "$dhome_msg" 2>&1)"
check "round 3.1 the CTO's reply to the default team lead's own message reaches lead, not frontdesk" '[ -n "$dhome_msg" ] && [ "$(recipients_of "$P1" | tail -1)" = "lead" ]'
out="$(cto_send_remote p1:lead "" "Re: your question" "" "$dhome_msg" 2>&1)"
check "round 3.1 ... and so does the reply addressed p1:lead" '[ "$(recipients_of "$P1" | tail -1)" = "lead" ]'
load_at "$P1" default
as_agent default frontdesk
dfd_msg="$(cto_send_remote cto "" "a note from frontdesk" "" "" 2>/dev/null | tail -1)"
load_at "$HOME_DIR" cto
as_agent cto lead
out="$(cto_send_remote p1:default.lead "" "Re: your note" "" "$dfd_msg" 2>&1)"
check "round 3.1 guard: a reply to frontdesk's message for the default lead still reaches frontdesk" '[ -n "$dfd_msg" ] && [ "$(recipients_of "$P1" | tail -1)" = "frontdesk" ]'
dcto_msg="$(cto_send_remote p1:default.lead "" "a question from the CTO lead" "" "" 2>/dev/null | tail -1)"
load_at "$P1" default
as_agent default lead
out="$(cto_send_remote cto "" "Re: the question" "" "$dcto_msg" 2>&1)"
check "round 3.1 the default lead's reply to the CTO lead's own message reaches cto.lead" '[ -n "$dcto_msg" ] && [ "$(recipients_of "$HOME_DIR" | tail -1)" = "cto.lead" ]'
# Inside the project: fe.lead's reply to the default lead's own message, and the default lead's
# local clock mail, and an ask its front door holds, answered by that lead.
load_at "$P1" default
as_agent default lead
dlocal_msg="$(_mail_send_one fe lead "question from the default lead" "" "" "$(team_identity default lead)" 2>/dev/null | tail -1)"
load_at "$P1" fe
as_agent fe lead
check "round 3.1 fe.lead's reply to the default lead's own message goes to lead" '[ -n "$dlocal_msg" ] && ( _mail_send_target default.lead "$(team_identity fe lead)" "$dlocal_msg" && [ "$MAIL_SEND_ROLE" = "lead" ] )'
check "round 3.1 identity_norm: default.lead, lead, p1:default.lead, fe.lead" '[ "$(identity_norm default.lead) $(identity_norm lead) $(identity_norm p1:default.lead) $(identity_norm fe.lead)" = "lead lead p1:lead fe.lead" ]'
dask="$( _ask_enabled() { return 0; }; WOLFMUX_TEAM_ARG=fe cmd_ask default.lead "Which branch?" --default main --within 30 2>/dev/null | tail -1 )"
load_at "$P1" default
as_agent default lead
( operator_send_guard() { OPERATOR_SENDER=lead; }; cmd_send fe.lead "Answer" "dev" --re "$dask" ) >/dev/null 2>&1
check "round 3.1 the default lead's own reply answers an ask its front door frontdesk received in its place" '[ -n "$dask" ] && [ "$(store_item_json "$dask" | "$JQ_BIN" -r ".ask.state")" = answered ]'
check "round 3.1 the default lead's clock mail goes to frontdesk" '[ "$(mail_front_identity lead wolfmux)" = frontdesk ]'
# Round 4 item 2: on the local path a message written by ANOTHER project's default lead
# (p9:default.lead, which normalizes to p9:lead) is not this project's lead's own message: a reply
# to it with --re still reaches this project's front door.
load_at "$P1" default
p9_msg="$(_mail_send_one fe lead "from another project's default lead" "" "" "p9:default.lead" 2>/dev/null | tail -1)"
load_at "$P1" fe
as_agent fe lead
check "round 4.2 a reply to p9:default.lead's message for fe.lead, addressed to this project's default.lead, reaches frontdesk" '[ -n "$p9_msg" ] && ( _mail_send_target default.lead "$(team_identity fe lead)" "$p9_msg" && [ "$MAIL_SEND_TEAM.$MAIL_SEND_ROLE" = "default.frontdesk" ] )'
meta_put policy_mail_front off
# Review round 3 item 5: --re skips the front door only for a message the lead sent to that sender
# or to the sender's team's front door, not for any message the lead wrote. ops' front door is desk.
load_at "$P1" ops
as_agent ops lead
o_w9_msg="$(_mail_send_one default lead "for the default lead" "" "" "$(team_identity ops lead)" 2>/dev/null | tail -1)"
load_at "$P1" fe
as_agent fe lead
check "round 3.5 fe.lead's reply to ops.lead's message for someone else reaches ops' front door" '[ -n "$o_w9_msg" ] && ( _mail_send_target ops.lead "$(team_identity fe lead)" "$o_w9_msg" && [ "$MAIL_SEND_ROLE" = "desk" ] )'
meta_put policy_mail_front w1
load_at "$P1" ops
as_agent ops lead
o_w1_msg="$(_mail_send_one fe w1 "for fe's front door" "" "" "$(team_identity ops lead)" 2>/dev/null | tail -1)"
load_at "$P1" fe
as_agent fe lead
check "round 3.5 guard: fe.lead's reply to ops.lead's message for fe's front door w1 reaches ops.lead" '[ -n "$o_w1_msg" ] && ( _mail_send_target ops.lead "$(team_identity fe lead)" "$o_w1_msg" && [ "$MAIL_SEND_ROLE" = "lead" ] )'
# Across projects: the CTO lead writes to p1:ops.desk; fe.lead replies to it. The CTO's front door is comms.
load_at "$HOME_DIR" cto
as_agent cto lead
c_od_msg="$(cto_send_remote p1:ops.desk "" "for ops.desk" "" "" 2>/dev/null | tail -1)"
c_w1_msg="$(cto_send_remote p1:fe.w1 "" "for fe's front door" "" "" 2>/dev/null | tail -1)"
load_at "$P1" fe
as_agent fe lead
out="$(cto_send_remote cto "" "Re: for ops.desk" "" "$c_od_msg" 2>&1)"
check "round 3.5 fe.lead's reply to the CTO lead's message for p1:ops.desk reaches cto.comms" '[ -n "$c_od_msg" ] && [ "$(recipients_of "$HOME_DIR" | tail -1)" = "cto.comms" ]'
out="$(cto_send_remote cto "" "Re: for fe's front door" "" "$c_w1_msg" 2>&1)"
check "round 3.5 guard: fe.lead's reply to the CTO lead's message for fe's front door reaches cto.lead" '[ -n "$c_w1_msg" ] && [ "$(recipients_of "$HOME_DIR" | tail -1)" = "cto.lead" ]'
# And back: ops.desk writes to cto.lead; the CTO lead replies to p1:fe.lead with --re to it.
load_at "$P1" ops
as_agent ops desk
h_od_msg="$(cto_send_remote cto.lead "" "from ops.desk" "" "" 2>/dev/null | tail -1)"
load_at "$HOME_DIR" cto
as_agent cto lead
out="$(cto_send_remote p1:fe.lead "" "Re: from ops.desk" "" "$h_od_msg" 2>&1)"
check "round 3.5 guard: the CTO lead's reply to p1:fe.lead with --re to ops.desk's message reaches fe's front door" '[ -n "$h_od_msg" ] && [ "$(recipients_of "$P1" | tail -1)" = "fe.w1" ]'
load_at "$P1" fe
meta_put policy_mail_front off
# Review round 2 point 2: the clocks' own mail follows the front door, through the real paths.
# A local escalation (clock_dispatch -> store_clock_dispatch): ops' front door is desk, from above.
load_at "$P1" ops
as_agent ops lead
r2_task="$(store_task_create ops.lead ops.w9 2 "Wire the queue" "" 2>/dev/null)"
r2_cid="$(store_clock_set blocked "$r2_task" ops.w9 20 40 ops.lead 2026-12-06T10:00:00Z 2>/dev/null)"
( clock_dispatch "$r2_cid" 1 blocked "$r2_task" ops.w9 ops.lead 2026-12-06T10:00:00Z 2026-12-06T10:20:00Z ) >/dev/null 2>&1
( clock_dispatch "$r2_cid" 2 blocked "$r2_task" ops.w9 ops.lead 2026-12-06T10:00:00Z 2026-12-06T10:40:00Z ) >/dev/null 2>&1
check "round 2.2 a local clock escalation for ops.lead lands at ops' front door ops.desk" '[ -n "$r2_cid" ] && [ "$(recipients_of "$P1" | tail -1)" = "ops.desk" ]'
r2_task2="$(store_task_create ops.lead ops.w9 2 "Wire the cache" "" 2>/dev/null)"
r2_cid2="$(store_clock_set blocked "$r2_task2" ops.lead 20 40 human 2026-12-06T10:00:00Z 2>/dev/null)"
( clock_dispatch "$r2_cid2" 1 blocked "$r2_task2" ops.lead human 2026-12-06T10:00:00Z 2026-12-06T10:20:00Z ) >/dev/null 2>&1
check "round 2.2 ... and so does a reminder whose owner is ops.lead" '[ -n "$r2_cid2" ] && [ "$(recipients_of "$P1" | tail -1)" = "ops.desk" ]'
# The escalation up to the CTO (clock_dispatch -> clock_remote_notice -> cto_escalate): it named
# cto.lead outright. The CTO home's front door is comms, from above.
load_at "$P1" fe
as_agent fe lead
printf '{"key":"%s"}\n' "$(project_key "$(cd -P "$HOME_DIR" && pwd -P)")" >"$WOLFMUX_DATA/cto/team.json"
r2_task3="$(store_task_create fe.lead fe.w1 2 "Ship the tags" "" 2>/dev/null)"
r2_cid3="$(store_clock_set blocked "$r2_task3" fe.lead 20 40 human 2026-12-06T10:00:00Z 2>/dev/null)"
(
  cto_lead_running() { return 0; }
  cto_caller_in_cto_team() { return 1; }
  clock_dispatch "$r2_cid3" 2 blocked "$r2_task3" fe.lead human 2026-12-06T10:00:00Z 2026-12-06T10:40:00Z
) >/dev/null 2>&1
: >"$WOLFMUX_DATA/cto/team.json"
check "round 2.2 a clock escalation up to the CTO lands at the CTO's front door cto.comms" '[ -n "$r2_cid3" ] && [ "$(recipients_of "$HOME_DIR" | tail -1)" = "cto.comms" ] && "$SQLITE_BIN" "$WOLFMUX_DATA/state/$(project_key "$HOME_DIR")/store.db" "SELECT subject FROM msg ORDER BY id DESC LIMIT 1;" | /usr/bin/grep -q "$r2_task3: escalation"'
# Review round 2 point 3 (the lead's decision): teamctl ask from another team reaches the front
# door; its clock follows it there; the front door's answer closes the ask. ops' front door is desk.
load_at "$P1" fe
as_agent fe lead
p1_db="$WOLFMUX_DATA/state/$(project_key "$P1")/store.db"
ask1="$( _ask_enabled() { return 0; }; WOLFMUX_TEAM_ARG=fe cmd_ask ops.lead "Which port?" --default 8080 --within 30 2>/dev/null | tail -1 )"
check "round 2.3 fe.lead's ask to ops.lead lands at ops' front door ops.desk" '[ -n "$ask1" ] && [ "$("$SQLITE_BIN" "$p1_db" "SELECT recipient FROM msg WHERE id=${ask1#m};")" = "ops.desk" ]'
check "round 2.3 ... and its clock is owned by ops.desk" '[ -n "$ask1" ] && ask_clock_candidates_json | "$JQ_BIN" -e --arg r "$ask1" "any(.[]; .ref == \$r and .owner == \"ops.desk\")" >/dev/null'
ask1_cid="$(store_clock_set question "$ask1" ops.desk 30 "" "" 2026-12-06T10:00:00Z 2>/dev/null)"
( clock_dispatch "$ask1_cid" 1 question "$ask1" ops.desk "" 2026-12-06T10:00:00Z 2026-12-06T10:30:00Z ) >/dev/null 2>&1
check "round 2.3 ... and the clock's default-applied mail goes to ops.desk (and back to the asker)" '[ -n "$ask1_cid" ] && [ "$("$SQLITE_BIN" "$p1_db" "SELECT group_concat(recipient, \",\") FROM (SELECT recipient FROM msg WHERE subject=\"$ask1: default applied\" ORDER BY recipient);")" = "fe.lead,ops.desk" ]'
ask2="$( _ask_enabled() { return 0; }; WOLFMUX_TEAM_ARG=fe cmd_ask ops.lead "Which host?" --default db1 --within 30 2>/dev/null | tail -1 )"
load_at "$P1" ops
as_agent ops desk
( operator_send_guard() { OPERATOR_SENDER=ops.desk; }; WOLFMUX_TEAM_ARG=ops cmd_send fe.lead "Answer" "db2" --re "$ask2" ) >/dev/null 2>&1
check "round 2.3 ops.desk's answer closes the ask" '[ -n "$ask2" ] && [ "$(store_item_json "$ask2" | "$JQ_BIN" -r ".ask.state")" = answered ]'
# Who answers (the lead, m315): an ask the front door received in the lead's place is answered by
# the front door OR by that lead; nobody else of the team. Only such asks.
load_at "$P1" fe
as_agent fe lead
ask3="$( _ask_enabled() { return 0; }; WOLFMUX_TEAM_ARG=fe cmd_ask ops.lead "Which zone?" --default eu --within 30 2>/dev/null | tail -1 )"
ask4="$( _ask_enabled() { return 0; }; WOLFMUX_TEAM_ARG=fe cmd_ask ops.lead "Which disk?" --default ssd --within 30 2>/dev/null | tail -1 )"
ask5="$( _ask_enabled() { return 0; }; WOLFMUX_TEAM_ARG=fe cmd_ask ops.desk "Which rack?" --default r1 --within 30 2>/dev/null | tail -1 )"
load_at "$P1" ops
as_agent ops w9
( operator_send_guard() { OPERATOR_SENDER=ops.w9; }; WOLFMUX_TEAM_ARG=ops cmd_send fe.lead "Answer" "hdd" --re "$ask4" ) >/dev/null 2>&1
check "round 2.3 guard: another worker of ops does not answer an ask its front door holds" '[ -n "$ask4" ] && [ "$(store_item_json "$ask4" | "$JQ_BIN" -r ".ask.state")" = open ]'
as_agent ops lead
( operator_send_guard() { OPERATOR_SENDER=ops.lead; }; WOLFMUX_TEAM_ARG=ops cmd_send fe.lead "Answer" "us" --re "$ask3" ) >/dev/null 2>&1
check "round 2.3 ops.lead's own reply answers an ask its front door received in its place" '[ -n "$ask3" ] && [ "$(store_item_json "$ask3" | "$JQ_BIN" -r ".ask.state")" = answered ] && [ "$(store_item_json "$ask3" | "$JQ_BIN" -r ".ask.answered_by // empty")" != ops.desk ]'
( operator_send_guard() { OPERATOR_SENDER=ops.lead; }; WOLFMUX_TEAM_ARG=ops cmd_send fe.lead "Answer" "r2" --re "$ask5" ) >/dev/null 2>&1
check "round 2.3 guard: ops.lead does not answer an ask put to ops.desk itself" '[ -n "$ask5" ] && [ "$(store_item_json "$ask5" | "$JQ_BIN" -r ".ask.state")" = open ]'

echo "== #94: the wake waiter is armed at every turn boundary Claude Code reports"
load_at "$HOME_DIR" cto
write_agent_settings lead >/dev/null 2>&1
SETTINGS="$STATE_DIR/settings/lead.json"
check "#94 guard: the lead's waiter is on Stop and SessionStart (asyncRewake)" '"$JQ_BIN" -e "[.hooks.Stop[].hooks[], .hooks.SessionStart[].hooks[]] | map(select(.command | test(\"_inbox-wake\$\"))) | length == 2 and all(.asyncRewake == true)" "$SETTINGS"'
# Measured on Claude Code 2.1.337: Stop does not run after Esc, a UserPromptSubmit asyncRewake
# hook outlives the Esc and its exit 2 wakes the idle session. So the prompt arms one too.
check "#94 the lead's waiter is also on UserPromptSubmit, asyncRewake (FAILS-TODAY: Stop and SessionStart only)" '"$JQ_BIN" -e "[.hooks.UserPromptSubmit[].hooks[] | select(.command | test(\"_inbox-wake prompt\$\"))] | length == 1 and all(.asyncRewake == true)" "$SETTINGS"'
write_agent_settings checker >/dev/null 2>&1
check "#94 guard: a worker gets no waiter" '! "$JQ_BIN" -e "[.. | objects | select(has(\"command\")) | .command | select(test(\"_inbox-wake\$\"))] | length > 0" "$STATE_DIR/settings/checker.json"'
check "#105 guard: a worker that is not the front door is no wake role" '! inbox_wake_role checker'
check "#105 a front door whose settings have no waiter yet keeps the worker path" '/bin/rm -f "$STATE_DIR/settings/comms.json"; ! inbox_wake_role comms'
write_agent_settings comms >/dev/null 2>&1
check "#105 the front door (cto.comms) gets the lead's waiter on Stop and SessionStart" '"$JQ_BIN" -e "[.hooks.Stop[].hooks[], .hooks.SessionStart[].hooks[]] | map(select(.command | test(\"_inbox-wake\$\"))) | length == 2 and all(.asyncRewake == true)" "$STATE_DIR/settings/comms.json"'
check "#105 ... and is then a wake role (quiet Stop hook while attached, its own waiter)" 'inbox_wake_role comms'
check "#105 ... and a client attached to the team keeps typed lines out of its pane" '( inbox_clients_attached() { return 0; }; inbox_claude_lead_attached comms )'

# The waiter itself, in a subshell, as tests/inbox.sh runs it: the pane proof, tmux, time and
# the agent's process stubbed; sleep moves a fake clock, on_tick runs after every sleep.
WAKE_RESULTS="$WORK/wake-results"
: >"$WAKE_RESULTS"
(
  cd "$P1" || exit 1
  STATE_DIR="$WORK/wake-unit"
  /bin/mkdir -p "$STATE_DIR/inbox"
  TEAM=default SESSION=irrelevant WOLFMUX_WAKE_POLL=15 WOLFMUX_WAKE_TIMEOUT=600
  export WOLFMUX_WAKE_KEY_QUIET=30 WOLFMUX_WAKE_TURN_QUIET=60
  event_log() { :; }
  stall_scan() { :; }
  clock_tick() { :; }
  _inbox_lead_rotating() { return 1; }
  FAKE_NOW=1000000000
  now_epoch() { printf '%s\n' "$FAKE_NOW"; }
  on_tick() { :; }
  sleep() { FAKE_NOW=$((FAKE_NOW + ${1%.*})); TICKS=$((TICKS + 1)); on_tick; [ "$TICKS" -lt 1000 ] || exit 9; }
  _inbox_hook_ready() { INBOX_ROLE=lead INBOX_IDENTITY=lead INBOX_PANE=%5; return 0; }
  tm_pane_state() { printf 'running\n'; }
  POLICY=unwatched
  policy_get() { case "$1" in lead-wake) printf '%s\n' "$POLICY" ;; human-pane-typing) printf 'off\n' ;; *) printf '\n' ;; esac; }
  export WOLFMUX_WAKE_ALIVE="$PPID" WOLFMUX_WAKE_PPID=4242
  FOCUSED="%5|attached,focused|0" # shown and focused, no key since 1970
  add() { inbox_add lead beads "[wolfmux] Beads update for lead ($1). Run: bd show $1"; }
  OUT="$WORK/wake-unit.out"
  HOOK_IN=""
  run() { TICKS=0 RC=0; printf '%s' "$HOOK_IN" >"$WORK/hook-in"; cmd_inbox_wake "$@" <"$WORK/hook-in" >"$OUT" 2>/dev/null || RC=$?; }
  result() { printf '%s %s\n' "$1" "$2" >>"$WAKE_RESULTS"; }
  clear_inbox() { : >"$STATE_DIR/inbox/lead"; /bin/rm -f "$STATE_DIR/inbox/.wake.lead" "$STATE_DIR/inbox/.wake-sent.lead" "$STATE_DIR/inbox/.wake-fail.lead"; }

  # #104 guard: under lead-wake unwatched (today's default), a focused pane holds the notice.
  clear_inbox
  add u-1
  export WOLFMUX_INBOX_CLIENT_LIST="$FOCUSED"
  run
  if [ "$RC" -eq 2 ] && ! grep -q "(u-1)" "$OUT"; then result guard-unwatched ok; else result guard-unwatched "rc=$RC ticks=$TICKS"; fi

  # #104: lead-wake on, the pane shown and focused, no key pressed: wake at the first look.
  clear_inbox
  add o-1
  POLICY=on
  run
  if [ "$RC" -eq 2 ] && [ "$TICKS" -eq 1 ] && grep -q "(o-1)" "$OUT"; then result on-focused ok; else result on-focused "rc=$RC ticks=$TICKS"; fi

  # #104: lead-wake on, a key 5 s before the waiter started: no wake while keys are recent
  # (first look at +15 s: 20 s since the key), wake once the keyboard has been quiet 30 s (+30 s).
  clear_inbox
  add o-2
  export WOLFMUX_INBOX_CLIENT_LIST="%5|attached,focused|$((FAKE_NOW - 5))"
  run
  if [ "$RC" -eq 2 ] && [ "$TICKS" -eq 2 ] && grep -q "(o-2)" "$OUT"; then result on-typing ok; else result on-typing "rc=$RC ticks=$TICKS"; fi

  # #104 guards under lead-wake on: a client list that cannot be read counts as a key (held to
  # the end of the waiter's life), and so does a key at every look (an Esc is a key to tmux).
  clear_inbox
  add o-3
  export WOLFMUX_INBOX_CLIENT_LIST=error
  run
  if [ "$RC" -eq 2 ] && ! grep -q "(o-3)" "$OUT"; then result on-error ok; else result on-error "rc=$RC ticks=$TICKS"; fi
  clear_inbox
  add o-4
  on_tick() { export WOLFMUX_INBOX_CLIENT_LIST="%5|attached,focused|$FAKE_NOW"; }
  run
  on_tick() { :; }
  if [ "$RC" -eq 2 ] && ! grep -q "(o-4)" "$OUT"; then result on-keys ok; else result on-keys "rc=$RC ticks=$TICKS"; fi

  # #94 (go: markers, m256): a waiter armed by UserPromptSubmit (`_inbox-wake prompt`) reads
  # only the two turn-end markers written after it armed (cc_row, lib/common.sh). Nobody is at
  # the pane in these runs, so only the turn decides. The settings carry the prompt waiter, so
  # the prompt hook writes no `busy` (review change 1).
  POLICY=unwatched
  export WOLFMUX_INBOX_CLIENT_LIST="%5|attached,UTF-8|0" # shown nowhere: nobody at the pane
  /bin/mkdir -p "$STATE_DIR/settings"
  printf '%s\n' '{"hooks":{"UserPromptSubmit":[{"hooks":[{"command":"exec teamctl _inbox-wake prompt","asyncRewake":true}]}]}}' >"$STATE_DIR/settings/lead.json"
  TRANSCRIPT="$WORK/transcript.jsonl"
  row() { printf '%s\n' "$1" >>"$TRANSCRIPT"; }
  END_ROW='{"type":"system","subtype":"turn_duration","durationMs":1200}'
  PROMPT_ROW='{"type":"user","message":{"role":"user","content":"run the long job"}}'
  ESC_ROW='{"type":"user","message":{"role":"user","content":[{"type":"text","text":"[Request interrupted by user for tool use]"}]}}'
  HOOK_IN="{\"hook_event_name\":\"UserPromptSubmit\",\"transcript_path\":\"$TRANSCRIPT\"}"
  new_turn() { clear_inbox; : >"$TRANSCRIPT"; row "$END_ROW"; row "$PROMPT_ROW"; printf 'w1.%s %s -\n' "$FAKE_NOW" "$FAKE_NOW" >"$STATE_DIR/inbox/.wake.lead"; }
  left() { inbox_count_undelivered lead; }

  # A long tool call: nothing is written for 20 looks (the earlier turn's turn_duration is before
  # the offset and does not count). Prompt hook BEFORE the waiter arms (order 1). At look 21 the
  # turn ends normally: the prompt waiter quits with nothing taken; the Stop waiter hands over once.
  export WOLFMUX_WAKE_TIMEOUT=1200
  new_turn
  cmd_inbox_prompt </dev/null >/dev/null 2>&1
  add l-1
  on_tick() { [ "$TICKS" -ne 21 ] || row "$END_ROW"; }
  run prompt
  if [ "$RC" -eq 0 ] && [ "$TICKS" -eq 21 ] && [ ! -s "$OUT" ] && [ "$(left)" = 1 ]; then result long-hold ok; else result long-hold "rc=$RC ticks=$TICKS left=$(left)"; fi
  on_tick() { :; }
  HOOK_IN_PROMPT="$HOOK_IN" HOOK_IN='{"hook_event_name":"Stop"}'
  run
  HOOK_IN="$HOOK_IN_PROMPT"
  if [ "$RC" -eq 2 ] && [ "$(grep -c '(l-1)' "$OUT")" = 1 ] && [ "$(left)" = 0 ]; then result end-stop ok; else result end-stop "rc=$RC left=$(left)"; fi

  # Esc: the prompt hook runs AFTER the waiter armed (order 2, the race of change 1), a notice
  # comes, and the Esc row is written at look 3 (+45 s). The Esc counts as a fresh key: no wake
  # at look 4 (+60 s, 15 s after), a wake at look 5 (+75 s, 30 s after = WOLFMUX_WAKE_KEY_QUIET).
  new_turn
  on_tick() {
    case "$TICKS" in
      1) cmd_inbox_prompt </dev/null >/dev/null 2>&1; add e-1 ;;
      3) row "$ESC_ROW" ;;
    esac
  }
  run prompt
  on_tick() { :; }
  if [ "$RC" -eq 2 ] && [ "$TICKS" -eq 5 ] && grep -q "(e-1)" "$OUT" && [ "$(left)" = 0 ]; then result esc ok; else result esc "rc=$RC ticks=$TICKS"; fi

  # Change 9: the lead is killed mid-turn (look 3). Nothing was taken: the notice is still there
  # for the next conversation.
  new_turn
  add k-1
  (
    on_tick() { [ "$TICKS" -lt 3 ] || _inbox_wake_owner_gone() { return 0; }; }
    run prompt
    if [ "$RC" -eq 0 ] && [ "$TICKS" -eq 3 ] && [ ! -s "$OUT" ] && [ "$(left)" = 1 ]; then result killed ok; else result killed "rc=$RC ticks=$TICKS left=$(left)"; fi
  )

  # Round 2 point 7: the turn ends on an API error (look 3). Claude Code 2.1.337 then writes an
  # assistant row with isApiErrorMessage and no turn_duration, and runs StopFailure, not Stop:
  # no Stop waiter comes. The prompt waiter becomes the idle waiter. Round 3 item 2: it does not
  # hand over at the look that saw the error but waits a back-off first, 60 s after a first failed
  # turn (4 looks of 15 s): a wake right after an error would likely fail again. It wakes at look 7.
  API_ERR='{"type":"assistant","isApiErrorMessage":true,"error":"unknown","message":{"role":"assistant","content":[{"type":"text","text":"API Error: 400"}]}}'
  WSENT="$STATE_DIR/inbox/.wake-sent.lead" WFAIL="$STATE_DIR/inbox/.wake-fail.lead"
  new_turn
  add a-1
  on_tick() { [ "$TICKS" -ne 3 ] || row "$API_ERR"; }
  run prompt
  on_tick() { :; }
  if [ "$RC" -eq 2 ] && [ "$TICKS" -eq 7 ] && grep -q "(a-1)" "$OUT" && [ "$(left)" = 0 ] && [ "$(cat "$WFAIL" 2>/dev/null)" = 1 ] && grep -q "(a-1)" "$WSENT" 2>/dev/null; then result api-error ok; else result api-error "rc=$RC ticks=$TICKS left=$(left) fail=$(cat "$WFAIL" 2>/dev/null)"; fi

  # Round 3 item 2: the wake turn itself fails. A Stop waiter wakes the lead with w-1 and records
  # it as sent; the wake turn (its prompt waiter armed by UserPromptSubmit, measured on 2.1.337)
  # ends on an API error at look 2. w-1 counts as undelivered again, and the waiter hands it over
  # once more after the 60 s back-off (look 6), not at once and not never.
  clear_inbox
  add w-1
  HOOK_IN='{"hook_event_name":"Stop"}'
  run
  WAKE1="rc=$RC sent=$(grep -c "(w-1)" "$WSENT" 2>/dev/null) left=$(left)"
  : >"$TRANSCRIPT"; row "$END_ROW"; row '{"type":"user","message":{"role":"user","content":"<task-notification>wolfmux: team notice</task-notification>"}}'
  HOOK_IN="{\"hook_event_name\":\"UserPromptSubmit\",\"transcript_path\":\"$TRANSCRIPT\"}"
  on_tick() { [ "$TICKS" -ne 2 ] || row "$API_ERR"; }
  run prompt
  on_tick() { :; }
  if [ "$WAKE1" = "rc=2 sent=1 left=0" ] && [ "$RC" -eq 2 ] && [ "$TICKS" -eq 6 ] && grep -q "(w-1)" "$OUT" && [ "$(left)" = 0 ] && [ "$(cat "$WFAIL" 2>/dev/null)" = 1 ]; then result wake-failed ok; else result wake-failed "$WAKE1 / rc=$RC ticks=$TICKS left=$(left) fail=$(cat "$WFAIL" 2>/dev/null)"; fi

  # ... and that second wake turn fails too: the back-off doubles to 120 s (look 2 + 8 = 10).
  : >"$TRANSCRIPT"; row "$END_ROW"; row '{"type":"user","message":{"role":"user","content":"<task-notification>wolfmux: team notice</task-notification>"}}'
  on_tick() { [ "$TICKS" -ne 2 ] || row "$API_ERR"; }
  run prompt
  on_tick() { :; }
  if [ "$RC" -eq 2 ] && [ "$TICKS" -eq 10 ] && grep -q "(w-1)" "$OUT" && [ "$(cat "$WFAIL" 2>/dev/null)" = 2 ]; then result wake-failed-twice ok; else result wake-failed-twice "rc=$RC ticks=$TICKS fail=$(cat "$WFAIL" 2>/dev/null)"; fi

  # ... the back-off stops growing at 1800 s: after 9 failed turns the 10th waits 1800 s (120 looks).
  printf '9\n' >"$WFAIL"
  : >"$TRANSCRIPT"; row "$END_ROW"; row "$PROMPT_ROW"
  export WOLFMUX_WAKE_TIMEOUT=7200
  on_tick() { [ "$TICKS" -ne 1 ] || row "$API_ERR"; }
  # Round 4 item 1: the back-off holds only the hand-over. The stall and clock looks go on
  # (every WOLFMUX_STALL_LOOK, 60 s): about 30 of each in 1800 s, not none.
  STALLS=0 TICKS_CLOCK=0
  stall_scan() { STALLS=$((STALLS + 1)); }
  clock_tick() { TICKS_CLOCK=$((TICKS_CLOCK + 1)); }
  run prompt
  stall_scan() { :; }
  clock_tick() { :; }
  on_tick() { :; }
  export WOLFMUX_WAKE_TIMEOUT=1200
  if [ "$RC" -eq 2 ] && [ "$TICKS" -eq 121 ] && [ "$(cat "$WFAIL" 2>/dev/null)" = 10 ]; then result backoff-cap ok; else result backoff-cap "rc=$RC ticks=$TICKS fail=$(cat "$WFAIL" 2>/dev/null)"; fi
  if [ "$STALLS" -ge 29 ] && [ "$TICKS_CLOCK" -ge 29 ]; then result backoff-looks ok; else result backoff-looks "stalls=$STALLS clock=$TICKS_CLOCK"; fi

  # A turn after it that ends well (turn_duration) clears the count and the sent record: what was
  # handed over is now delivered, and the next failure starts again at 60 s.
  : >"$TRANSCRIPT"; row "$END_ROW"; row "$PROMPT_ROW"
  on_tick() { [ "$TICKS" -ne 2 ] || row "$END_ROW"; }
  run prompt
  on_tick() { :; }
  if [ "$RC" -eq 0 ] && [ ! -e "$WFAIL" ] && [ ! -e "$WSENT" ] && [ "$(left)" = 0 ]; then result good-end ok; else result good-end "rc=$RC fail=$(cat "$WFAIL" 2>/dev/null) sent=$(wc -l <"$WSENT" 2>/dev/null)"; fi

  # A Stop (only a turn that ended well runs it) clears them too, at the waiter's start.
  printf '3\n' >"$WFAIL"; printf 'x-1 notice\n' >"$WSENT"
  HOOK_IN='{"hook_event_name":"Stop"}'
  run
  if [ ! -e "$WFAIL" ] && [ ! -e "$WSENT" ]; then result stop-clears ok; else result stop-clears "fail=$(cat "$WFAIL" 2>/dev/null)"; fi

  # A fresh conversation (SessionStart) after a wake whose turn never ended well, e.g. the lead
  # was killed or rotated during it: the notices of that wake are handed over again.
  clear_inbox
  add r-1
  HOOK_IN='{"hook_event_name":"Stop"}'
  run
  R1="rc=$RC left=$(left)"
  HOOK_IN='{"hook_event_name":"SessionStart"}'
  run
  if [ "$R1" = "rc=2 left=0" ] && [ "$RC" -eq 2 ] && grep -q "(r-1)" "$OUT"; then result session-requeue ok; else result session-requeue "$R1 / rc=$RC left=$(left)"; fi

  # A human's prompt hands p-1 over (the prompt hook) and that turn fails: p-1 waits again and
  # the prompt waiter hands it over after the back-off (look 1 + 4 = 5).
  clear_inbox
  : >"$TRANSCRIPT"; row "$END_ROW"; row "$PROMPT_ROW"
  mkdir -p "$STATE_DIR/settings"
  /usr/bin/grep -q '_inbox-wake prompt' "$STATE_DIR/settings/lead.json" 2>/dev/null || printf '{"x":"_inbox-wake prompt"}\n' >"$STATE_DIR/settings/lead.json"
  add p-1
  cmd_inbox_prompt </dev/null >/dev/null 2>&1
  P1L="left=$(left)"
  HOOK_IN="{\"hook_event_name\":\"UserPromptSubmit\",\"transcript_path\":\"$TRANSCRIPT\"}"
  on_tick() { [ "$TICKS" -ne 1 ] || row "$API_ERR"; }
  run prompt
  on_tick() { :; }
  if [ "$P1L" = "left=0" ] && [ "$RC" -eq 2 ] && [ "$TICKS" -eq 5 ] && grep -q "(p-1)" "$OUT"; then result prompt-failed ok; else result prompt-failed "$P1L / rc=$RC ticks=$TICKS left=$(left)"; fi
  HOOK_IN="{\"hook_event_name\":\"UserPromptSubmit\",\"transcript_path\":\"$TRANSCRIPT\"}"

  # Round 3 item 3: a subagent's rows (isSidechain) never end the main turn. On 2.1.337 a
  # subagent's API error goes to its own file under subagents/, but rows marked isSidechain are
  # dropped here as stall_of drops them, whatever file they land in. A sidechain API error (look
  # 2) and a sidechain Esc (look 3) leave the hold; the main turn's turn_duration (look 6) ends it.
  new_turn
  add s-1
  on_tick() {
    case "$TICKS" in
      2) row '{"type":"assistant","isSidechain":true,"isApiErrorMessage":true,"error":"unknown","message":{"role":"assistant","content":[{"type":"text","text":"API Error: 400"}]}}' ;;
      3) row '{"type":"user","isSidechain":true,"message":{"role":"user","content":[{"type":"text","text":"[Request interrupted by user for tool use]"}]}}' ;;
      6) row "$END_ROW" ;;
    esac
  }
  run prompt
  on_tick() { :; }
  if [ "$RC" -eq 0 ] && [ "$TICKS" -eq 6 ] && [ ! -s "$OUT" ] && [ "$(left)" = 1 ]; then result sidechain ok; else result sidechain "rc=$RC ticks=$TICKS left=$(left)"; fi

  # A transcript that cannot be read (here: none at that path) holds, logs ONE event, never wakes;
  # the waiter's life ends with the usual "nothing to do" re-arm (600 s: life 300 s, 20 looks).
  export WOLFMUX_WAKE_TIMEOUT=600
  new_turn
  add f-1
  (
    : >"$WORK/events"
    event_log() { printf '%s\n' "$1" >>"$WORK/events"; }
    HOOK_IN="{\"hook_event_name\":\"UserPromptSubmit\",\"transcript_path\":\"$WORK/no-such.jsonl\"}"
    run prompt
    if [ "$RC" -eq 2 ] && ! grep -q "(f-1)" "$OUT" && [ "$(grep -c '^inbox-wake-format$' "$WORK/events")" = 1 ] && [ "$(left)" = 1 ]; then result format ok; else result format "rc=$RC ticks=$TICKS"; fi
  )
)
wake_result() { awk -v k="$1" '$1 == k { print $2 }' "$WAKE_RESULTS"; }
END_ROW='{"type":"system","subtype":"turn_duration","durationMs":1200}'
ESC_ROW='{"type":"user","message":{"role":"user","content":[{"type":"text","text":"[Request interrupted by user for tool use]"}]}}'
check "#94 a prompt-armed waiter holds through a 20-look tool call that writes nothing, and quits with nothing taken at turn_duration (FAILS-TODAY: hands over mid-turn)" '[ "$(wake_result long-hold)" = ok ]'
check "#94 ... then the Stop waiter hands the notice over once: nothing delivered twice" '[ "$(wake_result end-stop)" = ok ]'
check "#94 after Esc the prompt-armed waiter wakes only once the key-quiet time has passed (the Esc is a key), and a prompt hook that ran after it armed did not end it (change 1)" '[ "$(wake_result esc)" = ok ]'
check "#94 a lead killed mid-turn: the prompt-armed waiter took nothing, the notice is still waiting (change 9)" '[ "$(wake_result killed)" = ok ]'
check "round 3.2 a turn that ends on an API error: the waiter waits a 60 s back-off before it hands over, and records the failure and what it handed over" '[ "$(wake_result api-error)" = ok ]'
check "round 3.2 a wake turn that itself fails: its notices count as undelivered again and are handed over after the back-off" '[ "$(wake_result wake-failed)" = ok ]'
check "round 3.2 ... a second failed turn in a row doubles the back-off to 120 s" '[ "$(wake_result wake-failed-twice)" = ok ]'
check "round 3.2 ... the back-off stops at 1800 s" '[ "$(wake_result backoff-cap)" = ok ]'
check "round 4.1 during the back-off the stall and clock looks go on: it holds only the hand-over" '[ "$(wake_result backoff-looks)" = ok ]'
check "round 3.2 a turn that ends well clears the failure count and the sent record" '[ "$(wake_result good-end)" = ok ]'
check "round 3.2 a Stop waiter's start clears them too" '[ "$(wake_result stop-clears)" = ok ]'
check "round 3.2 a fresh conversation (SessionStart) gets the notices of a wake whose turn never ended well" '[ "$(wake_result session-requeue)" = ok ]'
check "round 3.2 notices the prompt hook handed into a turn that then fails are handed over again after the back-off" '[ "$(wake_result prompt-failed)" = ok ]'
check "#94 a subagent's API error or Esc row (isSidechain) does not end the main turn: the prompt-armed waiter holds until the main turn_duration (round 3 item 3)" '[ "$(wake_result sidechain)" = ok ]'
check "#94 a transcript it cannot read: holds, logs one event, never wakes for a notice" '[ "$(wake_result format)" = ok ]'
cc_kinds() {
  printf '%s\n' "$END_ROW" "$ESC_ROW" '{"type":"user","message":{"content":"[Request interrupted by user]"}}' \
    '{"type":"user","message":{"content":"<command-name>/model</command-name>"}}' |
    "$JQ_BIN" -R -r "$CC_ROW_JQ"' fromjson? | objects | cc_row.k' | tr '\n' ' '
}
CC_KINDS="$(cc_kinds 2>&1)"
check "#94 cc_row: turn_duration ended, both interrupt rows interrupt, a /model row command" '[ "$CC_KINDS" = "ended interrupt interrupt command " ]'

echo "== #104 / #97: an idle lead wakes while a human only watches its pane"
check "#104 policy lead-wake takes 'on' (FAILS-TODAY: unwatched|off only)" 'policy_valid lead-wake on'
# Review round 2 point 6: lead-wake's two lines stay together, mail-front follows them.
POLICY_TEXT="$(cd "$P1" && WOLFMUX_TEAM_ARG=fe cmd_policy 2>/dev/null)"
check "round 2.6 policy: lead-wake's second line follows it, then mail-front" 'printf "%s\n" "$POLICY_TEXT" | /usr/bin/grep -A2 "^  lead-wake " | /usr/bin/sed -n "2p;3p" | /usr/bin/awk "NR==1 && /no focus, no key/ {a=1} NR==2 && /^  mail-front / {b=1} END {exit !(a && b)}"'
check "#104 guard: lead-wake unwatched still holds a notice while the pane is focused" '[ "$(wake_result guard-unwatched)" = ok ]'
check "#104 lead-wake on: the waiter wakes an idle lead whose pane is focused but untouched (FAILS-TODAY: held until the next prompt)" '[ "$(wake_result on-focused)" = ok ]'
check "#104 lead-wake on: no wake while the human typed in the last 30 s, a wake once the keyboard is quiet (FAILS-TODAY)" '[ "$(wake_result on-typing)" = ok ]'
check "#104 guard: lead-wake on, an unreadable client list holds the notice" '[ "$(wake_result on-error)" = ok ]'
check "#104 guard: lead-wake on, a key at every look holds the notice" '[ "$(wake_result on-keys)" = ok ]'
check "#104 status: a held notice under lead-wake on says the key gate" '( policy_get() { printf "on\n"; }; inbox_held_line lead 1 "" waiting 0 ) | grep -q "no key was pressed for 30s"'
check "#104 status: a Codex lead says nothing wakes it" 'inbox_held_line lead 1 "" codex "" | grep -q "no Codex hook can start a turn while the lead is idle .*nothing wakes it"'
check "#105 status: mail a stopped front door holds is shown, nobody has taken it" 'inbox_held_line desk 2 "" front-down "" | grep -q "^held: 2 notices.*front door is not running"'

printf '\nwake: %d passed, %d failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]

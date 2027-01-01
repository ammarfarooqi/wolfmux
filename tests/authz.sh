#!/bin/bash
# tests/authz.sh — t73 (design stage): who may act on an orphaned team, and founding a team in
# another project. GitHub issues #98, #99, #100 and #116.
#
# Written BEFORE the fix: the checks marked [#nn] fail on v1.29.2 for the reason the issue gives;
# the checks marked [keep] pass today and must keep passing after the build (they are the fences
# the fix must not open: remove/destroy stay out of reach, a running lead stays in charge, a
# worker stays refused, the human-only sweep keeps its proof).
#
# Standalone, in-process, like tests/cto-address.sh: its own WOLFMUX_DATA and HOME in a temp dir,
# no tmux, no agents. The pane proof is stubbed through caller_resolve (as_agent / as_human), the
# human proof through operator_is_human, and the confirm word through operator_confirm (which
# records that it was asked). Nothing here reads ~/.wolfmux or a running team.
#
#   TMPDIR=/tmp/az tests/authz.sh
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/wm-authz.XXXXXX")"
WORK="$(cd -P "$WORK" && pwd -P)"
export WOLFMUX_HOME="$REPO/config/wolfmux"
export WOLFMUX_DATA="$WORK/data"
export WOLFMUX_PROVIDERS=""
export WOLFMUX_HUMAN=human # lib/inbox.sh's default; inbox.sh is not loaded here
export HOME="$WORK/home"
/bin/mkdir -p "$HOME"
unset WOLFMUX_IN_CHECK WOLFMUX_ROOT TEAM_ROLE BEADS_ACTOR WOLFMUX_TEAM WOLFMUX_TEAM_ARG WOLFMUX_STORE WOLFMUX_SQLITE_BIN TMUX TMUX_PANE WOLFMUX_NOTIFY BEADS_DIR WOLFMUX_ORPHAN_STEWARD

for module in provider-env common registry tmuxctl worktree beads policy routing approvals agents store preset; do
  # shellcheck source=/dev/null
  . "$WOLFMUX_HOME/lib/$module.sh"
done
for module in brand cto-registry disk reclaim finish destroy-plan mail ask tasks; do
  # shellcheck source=/dev/null
  . "$WOLFMUX_HOME/lib/$module.sh"
done
. "$WOLFMUX_HOME/lib/operator.sh"

passed=0
failed=0
check() { # <description> <command string>; the body runs in a subshell (a die must not end the suite)
  if (eval "$2") >/dev/null 2>&1; then
    passed=$((passed + 1))
    printf '  pass  %s\n' "$1"
  else
    failed=$((failed + 1))
    printf '  FAIL  %s\n' "$1"
  fi
}
cleanup() { /bin/rm -rf "$WORK"; }
trap cleanup EXIT

# --- stubs: no tmux, no notices, the proofs -------------------------------------------------
# t80 #1: no stub of team_lead_running by name. A fake tmux reads a pane table ($PANES: one line
# "<session> <pane> <role> <dead>" per pane) and answers the three questions the lead-running check
# asks: has-session, list-panes -F '#{pane_id} #{@ai_role}', display-message '#{pane_dead} ...'.
# Each team's session is "s-<team>" (add_agent writes it to meta.json); its lead's record names pane
# "%<team>". `running <team>...` writes the table so those teams' lead panes are alive.
PANES="$WORK/panes"
: >"$PANES"
tmx() {
  local t="" f="" a
  case "${1:-}" in
    has-session)
      shift
      while [ $# -gt 0 ]; do case "$1" in -t) t="${2#=}"; shift 2 ;; *) shift ;; esac; done
      # tmux names the session it cannot find; destroy --purge takes a silent "no" for a tmux that cannot answer
      awk -v s="$t" '$1 == s { f = 1 } END { exit !f }' "$PANES" || { echo "can't find session: $t" >&2; return 1; }
      ;;
    list-panes)
      shift
      while [ $# -gt 0 ]; do case "$1" in -t) t="${2#=}"; shift 2 ;; -F) f="$2"; shift 2 ;; *) shift ;; esac; done
      case "$f" in
        *pane_pid*) awk -v s="$t" '$1 == s && $5 != "" { print $5 " " $4 }' "$PANES" ;; # optional 5th column: the pane's pid
        *) awk -v s="$t" '$1 == s { print $2 " " $3 }' "$PANES" ;;
      esac
      ;;
    display-message)
      shift
      while [ $# -gt 0 ]; do case "$1" in -t) t="$2"; shift 2 ;; -p) shift ;; *) f="$1"; shift ;; esac; done
      a="$(awk -v p="$t" '$2 == p { print $4; exit }' "$PANES")"
      [ -n "$a" ] || return 1
      case "$f" in *pane_dead*) printf '%s 0\n' "$a" ;; *) printf '\n' ;; esac
      ;;
    *) return 1 ;;
  esac
}
running() { # <team>... — exactly these teams have a live lead pane; RUNNING_TEAM keeps the list
  local t
  RUNNING_TEAM="$*"
  : >"$PANES"
  for t in "$@"; do printf 's-%s %%%s lead 0\n' "$t" "$t" >>"$PANES"; done
}
notify_deliver() { return 0; }
founder_announce() { return 0; }
mail_announce() { return 0; }
event_log() { return 0; }
cto_session() { printf 'wolfmux-cto\n'; }
cto_lead_running() { return 0; }
cto_caller_in_cto_team() {
  caller_resolve
  [ "$CALLER_TEAM" = cto ] && [ -n "$CALLER_ROLE" ] && [ -z "$CALLER_NOT_HERE" ]
}
cto_caller_session() { session_name_for_project; }
operator_is_human() { OPERATOR_WHY="stubbed: an agent's tree"; [ "${STUB_TREE:-human}" = human ]; }
CONFIRM_LOG="$WORK/confirm.log"
operator_confirm() { printf '%s\n' "$1" >>"$CONFIRM_LOG"; return 0; }
operator_in_check_run() { return 1; }
operator_refuse_in_check() { return 0; }

as_agent() { # <team> <role> — a proven agent
  CALLER_RESOLVED=1 CALLER_TEAM="$1" CALLER_ROLE="$2" CALLER_NOT_HERE=""
  export WOLFMUX_TEAM="$1" TEAM_ROLE="$2" BEADS_ACTOR
  BEADS_ACTOR="$(team_identity "$1" "$2")"
}
as_human() {
  CALLER_RESOLVED=1 CALLER_TEAM="$WOLFMUX_DEFAULT_TEAM" CALLER_ROLE="" CALLER_NOT_HERE=""
  STUB_TREE=human
  unset WOLFMUX_TEAM TEAM_ROLE BEADS_ACTOR
}

new_repo() { # <dir>
  /bin/mkdir -p "$1"
  (cd "$1" && "$GIT_BIN" init -q -b main && echo hello >README.md && "$GIT_BIN" add -A \
    && "$GIT_BIN" -c user.name=test -c user.email=test@example.invalid commit -qm initial) >/dev/null
}
load_at() { # <dir> [<team>] — load that project as a command run there would
  cd "$1" || return 1
  WOLFMUX_TEAM_ARG="${2:-}" load_project
}
add_agent() { # <team> <role> <kind> [<spawned_by>] — in the loaded project
  team_paths "$1"
  /bin/mkdir -p "$STATE_DIR/agents"
  "$JQ_BIN" -cn --arg r "$2" --arg k "$3" --arg s "${4:-}" \
    '{role:$r, kind:$k, created_at:"2026-12-05T10:00:00Z", spawned_by:$s}' >"$STATE_DIR/agents/$2.json"
  [ "$3" = lead ] || return 0
  meta_put session "s-$1"
  reg_set "$2" pane_id "%$1"
}
write_registry() { # <name>=<root> ... — the CTO registry, granted (as tests/cto-address.sh writes it)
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
# gate <command> [<role>] — require_manager in a subshell; sets RC and OUT
gate() {
  OUT="$( (require_manager "$@") 2>&1)"
  RC=$?
}

# --- the world --------------------------------------------------------------------------------
# P1 (granted to the CTO) has these teams, every lead stopped:
#   release   founded by the human            (its lead, release.lead, founded the two below)
#   pr        founded by release.lead         (the founder is a lead that is not running: #98, #99, #116)
#   ui        founded by release.lead
#   fe        founded by the human            (an orphan the steward may look after)
#   steward   founded by the human            (the steward team; its lead runs in some checks)
#   ops       founded by cto.lead
# P2 is not granted.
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
load_at "$P1"
add_agent release lead lead operator
add_agent pr lead lead release.lead
add_agent pr worker1 worker
add_agent ui lead lead release.lead
add_agent fe lead lead operator
add_agent fe worker1 worker
add_agent steward lead lead operator
add_agent ops lead lead cto.lead
load_at "$P2"
add_agent x lead lead release.lead
/bin/mkdir -p "$WOLFMUX_DATA/cto"
: >"$WOLFMUX_DATA/cto/team.json"
write_registry "p1=$P1"
. "$WOLFMUX_HOME/lib/cto-address.sh"
. "$WOLFMUX_HOME/lib/cto-human.sh" 2>/dev/null || true
running

echo "== 0. the setup holds"
as_human
load_at "$P1" pr
check "setup: pr's founder is release.lead" '[ "$(team_founder)" = release.lead ]'
check "setup: pr is orphaned (no lead running)" '! team_lead_running'
check "setup: p1 is granted to the CTO, p2 is not" 'cto_granted_root "$P1" && ! cto_granted_root "$P2"'

echo "== 0b. t80 #1 and #6: orphaned is read from the lead's record, and fails closed"
load_at "$P1" pr
printf 's-pr %%pr worker1 0\ns-pr %%fake lead 1\n' >"$PANES"
check "[t80#1] a dead pane tagged lead does not hide the live pane the lead's record names: running" 'team_lead_running'
check "[t80#1] ...so pr is not unanswered" '! team_unanswered'
printf 's-pr %%pr lead 1\ns-pr %%w worker1 0\n' >"$PANES"
check "[t80#1] the record's pane dead and no live lead pane: not running" '! team_lead_running'
printf 's-pr %%pr lead 1\ns-pr %%x lead 0\n' >"$PANES"
check "[t80#1] any other live pane tagged lead counts as running (doubt reads as running)" 'team_lead_running'
: >"$PANES"
reg_set lead pane_pid "$$" pane_started "$(_identity_started "$$")"
# Under teamctl done's sandboxed check run ps reads no other process at all: the checks that need it say skip.
if [ -n "$(_identity_started "$$")" ]; then
  check "[t80#1] no session, but the process the record names runs with its start time: running" 'team_lead_running'
  reg_set lead pane_started_utc "$(export TZ=UTC; _identity_started "$$")"
  for zone in UTC Asia/Tokyo America/New_York; do
    check "the same, asked in the time zone $zone" '(export TZ='"$zone"'; team_lead_running)'
    check "a record from before the UTC start time, asked in $zone" '(export TZ='"$zone"'; reg_set lead pane_started_utc ""; team_lead_running)'
  done
  reg_set lead pane_started_utc "$(export TZ=UTC; _identity_started "$$")"
  reg_set lead left_behind "$$ $(export TZ=UTC; _identity_started "$$")" pane_pid "" pane_started "" pane_started_utc ""
  check "a process that outlived a restart of the lead counts as the lead" 'team_lead_running'
  reg_set lead left_behind "" pane_pid "$$" pane_started "Thu Jan 1 00:00:00 1970" pane_started_utc "Thu Jan 1 00:00:00 1970"
  check "[t80#1] the record's pid with another start time (a reused pid): not running" '! team_lead_running'
else
  printf '  skip  [t80#1] the record'\''s process runs: ps cannot read processes here (a sandboxed check run)\n'
fi
reg_set lead pane_pid "" pane_started "" pane_started_utc ""
running
check "[t80#6] pr's founder release.lead (a team of this project, not running) does not answer" '! team_founder_answers'
check "[t80#6] ...TEAM is put back after asking" '[ "$TEAM" = pr ]'
reg_set lead spawned_by elsewhere.lead
check "[t80#6] a founder <team>.lead with no such team in this project answers (fails closed)" 'team_founder_answers'
reg_set lead spawned_by "someone"
check "[t80#6] a founder that is no lead name answers (fails closed)" 'team_founder_answers'
reg_set lead spawned_by "Bad..lead"
check "[t80#6] a founder with an invalid team name answers (fails closed)" 'team_founder_answers'
reg_set lead spawned_by release.lead
cto_lead_running() { return 1; }
load_at "$P1" ops
check "[t80#6] cto.lead founder, CTO lead not running: does not answer" '! team_founder_answers'
cto_lead_running() { return 0; }
check "[t80#6] cto.lead founder, CTO lead running: answers" 'team_founder_answers'

echo "== 1. #99: prune and reclaim on an orphaned team"
# the founder, while it runs (release.lead acting on pr)
as_agent release lead
load_at "$P1" pr
gate prune
check "[#99] the founder may prune its orphaned team" '[ "$RC" = 0 ]'
gate reclaim
check "[#99] the founder may reclaim its orphaned team" '[ "$RC" = 0 ]'
running pr
gate prune
check "[keep] the founder may not prune while the team's own lead runs" '[ "$RC" = 77 ]'
running
# the granted CTO lead, on a team whose founder (release.lead) is not running
as_agent cto lead
load_at "$P1" pr
gate prune
check "[#99] the CTO lead may prune an orphaned team of a granted project" '[ "$RC" = 0 ]'
gate reclaim
check "[#99] the CTO lead may reclaim an orphaned team of a granted project" '[ "$RC" = 0 ]'
for c in remove destroy policy approve deny spawn; do
  gate "$c" worker1
  check "[keep] the CTO lead may not $c on a team release.lead founded" '[ "$RC" = 77 ]'
done
running pr
gate prune
check "[keep] the CTO lead may not prune while the team's own lead runs" '[ "$RC" = 77 ]'
running
gate stop worker1
check "[t80] the CTO lead may not stop a worker of a team release.lead founded" '[ "$RC" = 77 ]'
for c in restart model; do
  gate "$c" lead
  check "[t80] the CTO lead may not $c the lead of a team release.lead founded" '[ "$RC" = 77 ]'
done
gate keep
check "[t80] the CTO lead may not keep a lane of a team release.lead founded" '[ "$RC" = 77 ]'
running release
gate prune
check "[t80#6] while pr's founder (release.lead) runs, the CTO lead may not prune pr" '[ "$RC" = 77 ]'
running
# t80 #5: the CTO's act has its own record, never "which it founded"
: >"$PROJECT_STATE/steward.jsonl"
gate prune
check "[t80#5] the CTO's prune writes one steward.jsonl line of kind cto, naming the founder" '[ "$("$JQ_BIN" -r "[.kind, .steward, .team, .command, .founder] | join(\" \")" "$PROJECT_STATE/steward.jsonl")" = "cto cto.lead pr prune release.lead" ]'
check "[t80#5] ...and acts as CTO_ACTING, not as a founder" '(require_manager prune >/dev/null 2>&1; [ "${CTO_ACTING:-}" = cto.lead ] && [ -z "${FOUNDER_ACTING:-}" ])'
REAL_FOUNDER_ANNOUNCE="$(sed -n '/^founder_announce() {/,/^}/p' "$WOLFMUX_HOME/lib/policy.sh")"
check "[t80#5] the announcement does not say the CTO founded it" '(eval "$REAL_FOUNDER_ANNOUNCE"; notify_deliver() { printf "%s\n" "$*" >"$WORK/announce"; }; WOLFMUX_LEAD_MARK=W; CTO_ACTING=cto.lead; TEAM=pr; founder_announce pruned); grep -q "cto.lead pruned team" "$WORK/announce" && ! grep -q "which it founded" "$WORK/announce"'
# human-founded fe: the CTO keeps restart/stop of the lead, logged as the CTO
load_at "$P1" fe
gate stop worker1
check "[t80] the CTO lead may stop a worker of a human-founded orphaned team" '[ "$RC" = 0 ]'
check "[t80#11] ...without the steward policy (orphan-steward is off here at this point)" '[ "$(orphan_steward)" = "" ]'
gate remove worker1
check "[keep] ...but not remove it" '[ "$RC" = 77 ]'
# a CTO lead failing the pane proof, and a CTO worker
CTO_PROOF_FAIL=1
cto_caller_in_cto_team() { [ -z "${CTO_PROOF_FAIL:-}" ] && caller_resolve && [ "$CALLER_TEAM" = cto ] && [ -n "$CALLER_ROLE" ] && [ -z "$CALLER_NOT_HERE" ]; }
load_at "$P1" pr
for c in prune reclaim finish; do
  gate "$c"
  check "[t80] the CTO lead failing the pane proof may not $c pr" '[ "$RC" = 77 ]'
done
CTO_PROOF_FAIL=""
as_agent cto comms
for c in prune reclaim finish; do
  gate "$c"
  check "[t80] a worker of the CTO team (cto.comms) may not $c pr" '[ "$RC" = 77 ]'
done
# not granted: the CTO has no standing in p2
as_agent cto lead
load_at "$P2" x
gate prune
check "[keep] the CTO lead may not prune in a project that is not granted" '[ "$RC" = 77 ]'
for c in reclaim finish; do
  gate "$c"
  check "[t80] the CTO lead may not $c in a project that is not granted" '[ "$RC" = 77 ]'
done
# the orphan steward, on a team the human founded
as_human
load_at "$P1" fe
policy_set orphan-steward steward
as_agent steward lead
load_at "$P1" fe
gate prune
check "[#99] the orphan steward may prune a human-founded orphaned team" '[ "$RC" = 0 ]'
gate reclaim
check "[#99] the orphan steward may reclaim a human-founded orphaned team" '[ "$RC" = 0 ]'
check "[t80] the steward's prune and reclaim are each written to steward.jsonl first" '[ "$("$JQ_BIN" -r "select(.team == \"fe\" and (.command == \"prune\" or .command == \"reclaim\")) | .steward" "$PROJECT_STATE/steward.jsonl" | sort -u)" = steward.lead ] && [ "$(grep -c "\"command\":\"prune\"" "$PROJECT_STATE/steward.jsonl")" -ge 1 ]'
for c in remove destroy finish; do
  gate "$c" worker1
  check "[keep] the orphan steward may not $c" '[ "$RC" = 77 ]'
done
# a worker, another lead: refused as today
as_agent fe worker1
load_at "$P1" pr
gate prune
check "[keep] a worker of another team may not prune pr" '[ "$RC" = 77 ]'
as_agent ui lead
load_at "$P1" pr
gate prune
check "[keep] another team's lead (not the founder, not the steward) may not prune pr" '[ "$RC" = 77 ]'
# t80 fences: the steward only on a team the human founded, only its lead, only while nobody runs it
as_agent steward lead
load_at "$P1" pr
gate prune
check "[t80] the orphan steward may not prune pr (founded by release.lead: its founder's)" '[ "$RC" = 77 ]'
load_at "$P1" fe
running fe
gate prune
check "[t80] the orphan steward may not prune fe while fe's lead runs" '[ "$RC" = 77 ]'
running
as_agent steward worker1
load_at "$P1" fe
for c in prune reclaim finish; do
  gate "$c"
  check "[t80] a worker of the steward team may not $c fe" '[ "$RC" = 77 ]'
done
# t80 #3: asked again under the team's lock (the lead came back in the window)
check "[t80#3] the founder's right, asked again: holds while pr's lead is not running" '(load_at "$P1" pr; FOUNDER_ACTING=release.lead; acting_still_holds)'
check "[t80#3] ...and not once pr's lead runs" '(load_at "$P1" pr; FOUNDER_ACTING=release.lead; running pr; acting_still_holds); r=$?; running; [ "$r" = 1 ]'
check "[t80#3] the steward's right, asked again: not once fe's lead runs" '(load_at "$P1" fe; STEWARD_ACTING=steward.lead; running fe; acting_still_holds); r=$?; running; [ "$r" = 1 ]'
check "[t80#3] the CTO's right, asked again: not once pr's founder runs" '(load_at "$P1" pr; CTO_ACTING=cto.lead; running release; acting_still_holds); r=$?; running; [ "$r" = 1 ]'
check "[t80#3] the team's own lead: nothing to ask again" '(load_at "$P1" pr; running pr; acting_still_holds); r=$?; running; [ "$r" = 0 ]'
as_agent release lead
OUT="$( (load_at "$P1" pr; export WOLFMUX_TEAM_ARG=pr; lock_acquire() { running pr; }; lock_release() { :; }; cmd_prune) 2>&1)"
RC=$?
running
check "[t80#3] the founder's prune, pr's lead starting while the lock is taken: 77" '[ "$RC" = 77 ]'
check "[t80#3] ...refused by the check under the lock, and nothing was touched" 'printf "%s" "$OUT" | grep -q "has a running lead (or founder) again" && printf "%s" "$OUT" | grep -q "Nothing was touched"'

echo "== 2. #99/#116: the refusal never sends you to a lead that is not running"
as_agent fe worker1
load_at "$P1" pr
gate finish
check "[keep] the refusal is exit 77" '[ "$RC" = 77 ]'
check "[#99] it says the lead of pr is not running" 'printf "%s" "$OUT" | grep -q "not running"'
check "[#99] it does not tell you to ask that lead" '! printf "%s" "$OUT" | grep -q "Ask that lead"'
check "[#99] it names who may act (the human)" 'printf "%s" "$OUT" | grep -q "the human"'
check "[#99] it names the founder and the CTO lead" 'printf "%s" "$OUT" | grep -q "release.lead (its founder)" && printf "%s" "$OUT" | grep -q "cto.lead"'
check "[#99] a worker is sent to its own lead" 'printf "%s" "$OUT" | grep -qF "teamctl send fe.lead"'
running pr
gate finish
check "[keep] while pr's lead runs, the refusal still says: ask that lead" 'printf "%s" "$OUT" | grep -q "Ask that lead"'
running

echo "== 3. #99: --all-teams --dry-run is read-only, so a lead may run it"
. "$WOLFMUX_HOME/lib/dashboard.sh" # dash_projects / dash_project_load, as bin/teamctl loads them
as_agent fe lead
load_at "$P1" fe
IDENTITY_ROOT="$P1" # the project of fe.lead's pane (identity_in_own_pane sets it)
for c in prune reclaim; do
  OUT="$( (cd "$P2" && "cmd_$c" --all-teams --dry-run) 2>&1)"
  RC=$?
  check "[#99] $c --all-teams --dry-run for a lead: exit 0 and DRY RUN" '[ "$RC" = 0 ] && printf "%s" "$OUT" | grep -q "DRY RUN"'
  check "[t80#7] ...it shows the lead's own project (p1), from its pane, though it runs in p2" 'printf "%s" "$OUT" | grep -q "PROJECT p1-"'
  check "[t80#7] ...and no other project (not p2, not the CTO home)" '! printf "%s" "$OUT" | grep -q "PROJECT p2-" && ! printf "%s" "$OUT" | grep -q "PROJECT home-"'
done
IDENTITY_ROOT=""
OUT="$( (cmd_prune --all-teams --dry-run) 2>&1)"
RC=$?
check "[t80#7] a lead whose pane names no project: 77" '[ "$RC" = 77 ]'
as_agent fe worker1
IDENTITY_ROOT="$P1"
for c in prune reclaim; do
  OUT="$( ("cmd_$c" --all-teams --dry-run) 2>&1)"
  RC=$?
  check "[t80#7] a worker may not $c --all-teams --dry-run: 77" '[ "$RC" = 77 ]'
done
as_agent fe lead
OUT="$( (export WOLFMUX_IN_CHECK=1; cmd_reclaim --all-teams --dry-run) 2>&1)"
RC=$?
check "[t80#7] a check run may not reclaim --all-teams --dry-run: 77" '[ "$RC" = 77 ]'
as_agent cto lead
OUT="$( (cmd_reclaim --all-teams --dry-run) 2>&1)"
RC=$?
check "[t80#7] the CTO lead: exit 0, its granted project p1 only" '[ "$RC" = 0 ] && printf "%s" "$OUT" | grep -q "PROJECT p1-" && ! printf "%s" "$OUT" | grep -q "PROJECT p2-" && ! printf "%s" "$OUT" | grep -q "PROJECT home-"'
as_human
OUT="$( (cmd_prune --all-teams --dry-run) 2>&1)"
RC=$?
check "[keep] the human: exit 0 and every project (p1, p2 and the home)" '[ "$RC" = 0 ] && printf "%s" "$OUT" | grep -q "PROJECT p1-" && printf "%s" "$OUT" | grep -q "PROJECT p2-" && printf "%s" "$OUT" | grep -q "PROJECT home-"'
as_agent fe lead
IDENTITY_ROOT="$P1"
OUT="$( (cmd_prune --all-teams) 2>&1)"
RC=$?
check "[keep] prune --all-teams (deleting) stays the human's: 77 for a lead" '[ "$RC" = 77 ]'
OUT="$( (cmd_reclaim --all-teams) 2>&1)"
RC=$?
check "[keep] reclaim --all-teams (deleting) stays the human's: 77 for a lead" '[ "$RC" = 77 ]'
as_human
STUB_TREE=agent
OUT="$( (cmd_prune --all-teams) 2>&1)"
RC=$?
check "[keep] a no-role caller that fails the human proof: 77 (sec3)" '[ "$RC" = 77 ]'
STUB_TREE=human

echo "== 4. #116: a granted CTO finishes an orphaned team nobody running founded"
as_agent cto lead
load_at "$P1" pr
gate finish
check "[#116] the CTO lead may finish pr (founder release.lead is not running)" '[ "$RC" = 0 ]'
load_at "$P1" fe
gate finish
check "[#116] the CTO lead may finish fe (founded by the human, lead not running)" '[ "$RC" = 0 ]'
running fe
gate finish
check "[keep] not while fe's lead runs" '[ "$RC" = 77 ]'
running
load_at "$P1" pr
running release
gate finish
check "[keep] while pr's founder (release.lead) runs, pr is its founder's: the CTO lead may not finish it" '[ "$RC" = 77 ]'
gate prune
check "[keep] ...nor prune it" '[ "$RC" = 77 ]'
running
for c in destroy remove; do
  gate "$c"
  check "[keep] finish is not $c: the CTO lead may not $c pr" '[ "$RC" = 77 ]'
done
load_at "$P1" ops
gate destroy
check "[keep] the CTO lead keeps its founder rights on ops (destroy)" '[ "$RC" = 0 ]'

echo "== 4b. t80 #2 #3: a finish by anyone but the team's lead takes only a team that is over"
# old: founded by release.lead, a lane on record; done1: founded by release.lead, lead only
load_at "$P1" pr
add_agent old lead lead release.lead
add_agent old w1 worker
add_agent done1 lead lead release.lead
reg_set lead session_id conv-123
fin() { # <team> — cmd_finish as the current caller, in a subshell
  OUT="$( (load_at "$P1" "$1"; export WOLFMUX_TEAM_ARG="$1"; cmd_finish) 2>&1)"
  RC=$?
}
long_down() { # <team> — its lead has been down long enough
  (load_at "$P1" "$1"; printf '{"ts":"2026-01-01T00:00:00Z","seen_by":"test"}\n' >"$STATE_DIR/lead-down.json")
}
as_agent cto lead
running
fin old
check "[t80#3] the CTO's finish of a team whose lead crashed just now: 77" '[ "$RC" = 77 ] && printf "%s" "$OUT" | grep -q "has been down for 0 of the 10 minutes"'
check "[t80#3] ...and the time it was first found down is written (lead-down.json)" '(load_at "$P1" old; [ "$("$JQ_BIN" -r .seen_by "$STATE_DIR/lead-down.json")" = cto.lead ])'
check "[t80#3] ...and nothing was touched (the lane is still on record)" '(load_at "$P1" old; reg_exists w1)'
# r2 B: the quiet time is not the caller's to lower: neither WOLFMUX_FINISH_QUIET_MIN nor FINISH_QUIET_MIN
# in the environment of teamctl changes it (finish.sh is loaded again here, as teamctl would load it)
(load_at "$P1" old; /bin/rm -f "$STATE_DIR/lead-down.json")
OUT="$( (export WOLFMUX_FINISH_QUIET_MIN=0 FINISH_QUIET_MIN=0; . "$WOLFMUX_HOME/lib/finish.sh"
  load_at "$P1" old; export WOLFMUX_TEAM_ARG=old; cmd_finish) 2>&1)"
RC=$?
check "[r2 B] WOLFMUX_FINISH_QUIET_MIN=0 FINISH_QUIET_MIN=0 from the caller: still 77, down 0 of the 10 minutes" '[ "$RC" = 77 ] && printf "%s" "$OUT" | grep -q "has been down for 0 of the 10 minutes"'
check "[r2 B] ...and nothing was touched" '(load_at "$P1" old; reg_exists w1)'
(load_at "$P1" old; printf '{"ts":"%s","how":"stop","by":"old.lead"}\n' "$(now_iso)" >"$STATE_DIR/lead-end.json")
fin old
check "[t80#3] a lead stopped just now (lead-end.json): 77 too" '[ "$RC" = 77 ] && printf "%s" "$OUT" | grep -q "minutes"'
(load_at "$P1" old; /bin/rm -f "$STATE_DIR/lead-end.json")
long_down old
printf 's-old %%w1 w1 0\n' >"$PANES"
fin old
check "[t80#2] finish while a worker pane runs: 77, naming the pane" '[ "$RC" = 77 ] && printf "%s" "$OUT" | grep -q "pane %w1 of team .old. is alive"'
printf 's-old %%w1 w1 1\n' >"$PANES"
fin old
check "[t80#2] no live pane, but a lane holds it (the dry run would keep it): 77" '[ "$RC" = 77 ] && printf "%s" "$OUT" | grep -q "something still holds team"'
check "[t80#2] ...and nothing was touched" '(load_at "$P1" old; reg_exists w1 && reg_exists lead)'
running
long_down done1
# the lead comes back while the lock is taken
OUT="$( (load_at "$P1" done1; export WOLFMUX_TEAM_ARG=done1; lock_acquire() { running done1; }; lock_release() { :; }; cmd_finish) 2>&1)"
RC=$?
running
check "[t80#3] the CTO's finish, the lead starting while the lock is taken: 77, nothing touched" '[ "$RC" = 77 ] && (load_at "$P1" done1; reg_exists lead)'
: >"$PROJECT_STATE/steward.jsonl"
fin done1
check "[t80#2] the CTO lead finishes done1 (no live pane, nothing holds it, down long enough): 0" '[ "$RC" = 0 ]'
check "[t80#2] ...the lead's conversation id was written to steward.jsonl" '"$JQ_BIN" -e "select(.kind == \"finish\" and .team == \"done1\" and .lead_session == \"conv-123\" and .steward == \"cto.lead\")" "$PROJECT_STATE/steward.jsonl" >/dev/null'
check "[t80#5] ...after a line of kind cto (the act), and before the records went" '[ "$("$JQ_BIN" -r .kind "$PROJECT_STATE/steward.jsonl" | tr "\n" " ")" = "cto finish " ] && (load_at "$P1" done1; ! reg_exists lead)'
# the founder is held to the same (it is not the team's lead either)
as_agent release lead
fin old
check "[t80#2] the founder's finish of a team a lane holds: 77 as well" '[ "$RC" = 77 ] && printf "%s" "$OUT" | grep -q "something still holds team"'
(load_at "$P1" && add_agent done2 lead lead release.lead)
long_down done2
running release
OUT="$( (load_at "$P1" done2; export WOLFMUX_TEAM_ARG=done2; lock_acquire() { running release done2; }; lock_release() { :; }; cmd_finish) 2>&1)"
RC=$?
running
check "[t80 r1#1] the founder's finish, the lead starting while the lock is taken: 77, nothing touched" '[ "$RC" = 77 ] && (load_at "$P1" done2; reg_exists lead)'
# r2 A: the lead comes back between the first lock and the second (team_finish_remove's): the first
# lock_acquire sees it down, the second sees it running. The session must not be ended, exit 77, and
# no lead-end.json saying "finish" is left behind for a later sweep.
LOCKS="$WORK/locks"
KILLED="$WORK/killed"
second_lock_race() { # <team> <caller team or ""> — cmd_finish as the current caller; the lead starts at the 2nd lock
  RACE_TEAM="$1" RACE_CALLER="$2"
  : >"$LOCKS"
  : >"$KILLED"
  running $RACE_CALLER
  OUT="$( (load_at "$P1" "$RACE_TEAM"; export WOLFMUX_TEAM_ARG="$RACE_TEAM"
    lock_acquire() { echo x >>"$LOCKS"; [ "$(wc -l <"$LOCKS")" -lt 2 ] || running $RACE_CALLER "$RACE_TEAM"; }
    lock_release() { :; }
    finish_end_session() { echo "$SESSION" >>"$KILLED"; }
    cmd_finish) 2>&1)"
  RC=$?
  running
}
for who in cto release; do
  t="race$who"
  as_human
  (load_at "$P1" release && add_agent "$t" lead lead release.lead)
  long_down "$t"
  as_agent "$who" lead
  caller=""; [ "$who" = cto ] || caller="$who"
  second_lock_race "$t" "$caller"
  check "[r2 A] the $who lead's finish, $t's lead starting at the second lock: 77" '[ "$RC" = 77 ]'
  check "[r2 A] ...the lock was taken twice (the race reached team_finish_remove)" '[ "$(wc -l <"$LOCKS" | tr -d " ")" -ge 2 ]'
  check "[r2 A] ...its session was not ended" '[ ! -s "$KILLED" ]'
  check "[r2 A] ...the lead's record is still there" '(load_at "$P1" "$t"; reg_exists lead)'
  check "[r2 A] ...and no lead-end.json says finish" '[ "$(load_at "$P1" "$t"; team_end_how)" != finish ]'
done
# r2 D: the quiet time and the "nothing holds it" dry run are asked again under the (first) lock: what
# changes between the first check and the lock stops the finish there, with nothing touched.
under_lock_finish() { # <team> <what happens when the lock is taken> — the CTO lead's cmd_finish
  : >"$LOCKS"
  OUT="$( (load_at "$P1" "$1"; export WOLFMUX_TEAM_ARG="$1"; UNDER_LOCK="$2"
    lock_acquire() { echo x >>"$LOCKS"; [ "$(wc -l <"$LOCKS")" -ne 1 ] || eval "$UNDER_LOCK"; }
    lock_release() { :; }
    cmd_finish) 2>&1)"
  RC=$?
}
as_human
(load_at "$P1" release && add_agent raceq lead lead release.lead && add_agent raceh lead lead release.lead)
long_down raceq
long_down raceh
as_agent cto lead
running
under_lock_finish raceq 'printf "{\"ts\":\"%s\",\"how\":\"stop\",\"by\":\"raceq.lead\"}\n" "$(now_iso)" >"$STATE_DIR/lead-end.json"'
check "[r2 D] the CTO's finish, raceq's lead stopped again just before the lock: 77 on the quiet time" '[ "$RC" = 77 ] && printf "%s" "$OUT" | grep -q "has been down for 0 of the 10 minutes"'
check "[r2 D] ...and nothing was touched (the record is there, the end is still that stop)" '(load_at "$P1" raceq; reg_exists lead && [ "$(team_end_how)" = stop ])'
under_lock_finish raceh 'reclaim_team() { RECLAIM_HOLD_N=1 RECLAIM_HOLD_LIST="w5"; RECLAIM_HOLD_KB=1; return 0; }'
check "[r2 D] the CTO's finish, something holds raceh by the time of the lock: 77 on the dry run" '[ "$RC" = 77 ] && printf "%s" "$OUT" | grep -q "something still holds team"'
check "[r2 D] ...and nothing was touched (no end written)" '(load_at "$P1" raceh; reg_exists lead && [ "$(team_end_how)" != finish ])'
under_lock_finish raceh ':'
check "[r2 D] control: nothing changes at the lock: raceh is finished (0)" '[ "$RC" = 0 ] && ! (load_at "$P1" raceh; reg_exists lead)'
# r3 #4: the team's lock is held through the kill of its session, so a lead started after the last
# check is not killed: no lock_release between the last lock_acquire and the kill-session. The
# session "exists" from the second lock on (a fake: the lead panes table stays empty).
ORDER="$WORK/order"
SESS_ON="$WORK/sess.on"
kill_order_ok() { # the line before the (first) kill is an acquire, and a release follows the kill
  awk '$0 == "kill" { k = NR; exit } { last = $0 } END { exit !(k && last == "acquire") }' "$ORDER" &&
    awk 'f && $0 == "release" { r = 1 } $0 == "kill" { f = 1 } END { exit !r }' "$ORDER"
}
order_finish() { # <team> [<eval at the 2nd lock>] — the current caller's cmd_finish, the order logged
  : >"$ORDER"
  /bin/rm -f "$SESS_ON"
  OUT="$( (load_at "$P1" "$1"; export WOLFMUX_TEAM_ARG="$1"; AT2="${2:-}"
    lock_acquire() { echo acquire >>"$ORDER"; [ "$(grep -c acquire "$ORDER")" -lt 2 ] || { : >"$SESS_ON"; eval "$AT2"; }; }
    lock_release() { echo release >>"$ORDER"; }
    tm_session_exists() { [ -e "$SESS_ON" ] || tmx has-session -t "=$1"; }
    eval "orig_$(declare -f tmx)"
    tmx() { if [ "$1" = kill-session ]; then echo kill >>"$ORDER"; else orig_tmx "$@"; fi; }
    cmd_finish) 2>&1)"
  RC=$?
}
as_human
(load_at "$P1" release && add_agent killg lead lead release.lead && add_agent killk lead lead release.lead)
long_down killg
long_down killk
as_agent cto lead
running
order_finish killg
check "[r3 #4] the CTO's finish of killg (gone): 0, its session was killed" '[ "$RC" = 0 ] && grep -qx kill "$ORDER"'
check "[r3 #4] ...under the lock: no release between the last acquire and the kill, a release after it" 'kill_order_ok'
order_finish killk 'team_reason() { TEAM_CLEAR=0; TEAM_WHY="held for the test"; }'
check "[r3 #4] the CTO's finish of killk (kept): 0, its session was killed" '[ "$RC" = 0 ] && grep -qx kill "$ORDER"'
check "[r3 #4] ...under the lock, as for a team that goes" 'kill_order_ok'
as_human
(load_at "$P1" release && add_agent kills lead lead release.lead)
: >"$ORDER"
OUT="$( (load_at "$P1" kills; export WOLFMUX_TEAM_ARG=kills; SESSION=s-kills
  lock_acquire() { echo acquire >>"$ORDER"; }
  lock_release() { echo release >>"$ORDER"; }
  tm_session_exists() { return 0; }
  team_orphaned() { return 0; }
  team_reason() { TEAM_CLEAR=1; TEAM_WHY="nothing holds it"; }
  team_end_how() { echo finish; }
  acting_still_holds() { return 0; }
  tmx() { if [ "$1" = kill-session ]; then echo kill >>"$ORDER"; fi; }
  RECLAIM_HOLD_N=0 RECLAIM_HOLD_LIST="" RECLAIM_HOLD_KB=0
  finish_sweep_team 1 "  "; echo "swept=$FINISH_SWEPT") 2>&1)"
check "[r3 #4] the sweep takes kills and kills its session" 'printf "%s" "$OUT" | grep -q "swept=1" && grep -qx kill "$ORDER"'
check "[r3 #4] ...under the lock, as finish does" 'kill_order_ok'

echo "== 5. #98: policy orphan-steward validates before it asks for the word"
as_human
cd "$P1"
: >"$CONFIRM_LOG"
OUT="$( (cmd_policy orphan-steward nosuch) 2>&1)"
RC=$?
check "[keep] a team that is not in the project is refused (64)" '[ "$RC" = 64 ]'
check "[#98] ...and the confirm word was never asked" '[ ! -s "$CONFIRM_LOG" ]'
: >"$CONFIRM_LOG"
OUT="$( (cmd_policy lead-model nosuch-model) 2>&1)"
RC=$?
check "[keep] lead-model with an unknown model is refused (64)" '[ "$RC" = 64 ]'
check "[#98] ...and the confirm word was never asked (same cause)" '[ ! -s "$CONFIRM_LOG" ]'
for k in lead-wake human-pane-typing; do
  : >"$CONFIRM_LOG"
  OUT="$( (WOLFMUX_TEAM_ARG=fe cmd_policy "$k" not-a-value) 2>&1)"
  RC=$?
  check "[keep] $k not-a-value is refused (64)" '[ "$RC" = 64 ]'
  check "[#98] ...and the confirm word was never asked for $k (same cause)" '[ ! -s "$CONFIRM_LOG" ]'
done
: >"$CONFIRM_LOG"
OUT="$( (cmd_policy orphan-steward cto) 2>&1)"
RC=$?
check "[#98] orphan-steward cto in a granted project: not 'not a team of this project'" '! printf "%s" "$OUT" | grep -q "is not a team of this project"'
check "[#98] ...it says the CTO already looks after this project's orphans" 'printf "%s" "$OUT" | grep -q "CTO"'
check "[#98] ...and no word was asked for a setting that changes nothing" '[ ! -s "$CONFIRM_LOG" ]'
check "[#98] ...exit 64: nothing was set (0 would read as set)" '[ "$RC" = 64 ]'
check "[#98] ...and nothing was written" '[ "$(cd "$P1" && WOLFMUX_TEAM_ARG=fe load_project && policy_get orphan-steward)" != cto ]'
cd "$P2"
: >"$CONFIRM_LOG"
OUT="$( (cmd_policy orphan-steward cto) 2>&1)"
RC=$?
check "[keep] orphan-steward cto in a project that is not granted: refused (64)" '[ "$RC" = 64 ]'
check "[#98] ...it says the project is not granted (teamctl cto grant)" 'printf "%s" "$OUT" | grep -q "grant"'
cd "$HOME_DIR"
: >"$CONFIRM_LOG"
OUT="$( (cmd_policy orphan-steward cto) 2>&1)"
RC=$?
check "[r1#5] orphan-steward cto in the CTO's own home: 64, no word asked" '[ "$RC" = 64 ] && [ ! -s "$CONFIRM_LOG" ]'
check "[r1#5] ...it names the home project, and does not say 'not granted' or 'cto grant'" 'printf "%s" "$OUT" | grep -q "home project" && ! printf "%s" "$OUT" | grep -q "not granted" && ! printf "%s" "$OUT" | grep -q "cto grant"'
as_agent steward lead
cd "$P1"
OUT="$( (cmd_policy orphan-steward steward) 2>&1)"
RC=$?
check "[keep] an agent may not set orphan-steward (77, sec3)" '[ "$RC" = 77 ]'

echo "== 6. #100: send <team>.<role> names the team"
as_human
OUT="$(cd "$P1" && unset WOLFMUX_TEAM_ARG && (cmd_send fe.lead "subject" "body") 2>&1)"
RC=$?
check "[#100] send fe.lead in a project of several teams, no --team: sent (0)" '[ "$RC" = 0 ]'
check "[#100] ...not 'say which one'" '! printf "%s" "$OUT" | grep -q "say which one"'
OUT="$(cd "$P1" && unset WOLFMUX_TEAM_ARG && (cmd_send lead "subject" "body") 2>&1)"
RC=$?
check "[keep] a bare role in a project of several teams still asks which team (64)" '[ "$RC" = 64 ]'
OUT="$(cd "$P1" && (WOLFMUX_TEAM_ARG=fe cmd_send ui.lead "subject" "body") 2>&1)"
RC=$?
check "[keep] --team fe with a ui.lead address still reaches ui (0)" '[ "$RC" = 0 ]'
OUT="$(cd "$P1" && unset WOLFMUX_TEAM_ARG && (cmd_send nosuch.lead "subject" "body") 2>&1)"
RC=$?
check "[keep] send to a team that does not exist: refused, nothing queued (64)" '[ "$RC" = 64 ]'
inbox_has() { # <identity> <text> — the P1 store holds an open message for <identity> with <text>
  (load_at "$P1" fe && store_inbox_json "$1" | grep -q -- "$2")
}
(cd "$P1" && unset WOLFMUX_TEAM_ARG && cmd_send fe.lead "s57-to-fe" "body") >/dev/null 2>&1
check "[#100] the store holds the message for fe.lead" 'inbox_has fe.lead s57-to-fe'
check "[#100] ...and not for the default team's lead or ui.lead" '! inbox_has lead s57-to-fe && ! inbox_has ui.lead s57-to-fe'
(cd "$P1" && unset WOLFMUX_TEAM_ARG && cmd_send nosuch.lead "s57-nosuch" "body") >/dev/null 2>&1
check "[#100] ...a team that does not exist: nothing in the store for anyone" '[ "$(load_at "$P1" fe && _sqr "SELECT count(*) FROM msg WHERE subject=(SELECT j->>'"'"'s'"'"' FROM p);" "{\"s\":\"s57-nosuch\"}")" = 0 ]'
(load_at "$P1" fe && authority_policy_check() { :; } && policy_set clocks on) >/dev/null 2>&1 # store native: what the real check asks
OUT="$(cd "$P1" && unset WOLFMUX_TEAM_ARG && (cmd_ask fe.lead "q57-fe") 2>&1)"
RC=$?
check "[#100] ask fe.lead from the human, no --team: asked (0), fe's clocks policy read" '[ "$RC" = 0 ]'
check "[#100] ...the question is in the store for fe.lead" 'inbox_has fe.lead q57-fe'
OUT="$(cd "$P1" && unset WOLFMUX_TEAM_ARG && (cmd_ask ui.lead "q57-ui") 2>&1)"
RC=$?
check "[#100] ask ui.lead: ui's own clocks policy (off) decides, not another team's (78)" '[ "$RC" = 78 ] && printf "%s" "$OUT" | grep -q "team ui"'
OUT="$(cd "$P1" && unset WOLFMUX_TEAM_ARG && (cmd_ask nosuch.lead "q57-x") 2>&1)"
RC=$?
check "[#100] ask a team that does not exist: refused (64)" '[ "$RC" = 64 ]'
OUT="$(cd "$P1" && unset WOLFMUX_TEAM_ARG && (cmd_tasks fe.lead) 2>&1)"
RC=$?
check "[#100] tasks fe.lead from the human, no --team: listed (0), not 'say which one'" '[ "$RC" = 0 ] && ! printf "%s" "$OUT" | grep -q "say which one"'
OUT="$(cd "$P1" && unset WOLFMUX_TEAM_ARG && (cmd_tasks nosuch.lead) 2>&1)"
RC=$?
check "[#100] tasks nosuch.lead: refused (64)" '[ "$RC" = 64 ]'
OUT="$(cd "$P1" && unset WOLFMUX_TEAM_ARG && (cmd_tasks) 2>&1)"
RC=$?
check "[keep] tasks with no address in a project of several teams still asks which team (64)" '[ "$RC" = 64 ]'

echo "== 7. #100: start --handover-file writes the handover into the new team's store"
as_human
OUT="$(cd "$P1" && (WOLFMUX_TEAM_ARG=newt cmd_start fable --no-attach --handover-file "$WORK/no-such-file") 2>&1)"
RC=$?
check "[#100] --handover-file is a known option of start (not 'unknown option')" '! printf "%s" "$OUT" | grep -qi "unknown option\|usage: teamctl start"'
check "[#100] ...a file that is not there is refused before anything is made (64)" '[ "$RC" = 64 ] && printf "%s" "$OUT" | grep -q "no-such-file"'
check "[#100] ...and no team 'newt' was made" '[ ! -d "$WOLFMUX_DATA/state/$(project_key "$P1")/teams/newt" ]'
HF="$WORK/handover.txt"
msg_rows() { # <marker> — "sender recipient" of every message in P1's store whose body holds <marker>
  (load_at "$P1" fe && _sqr "SELECT sender||' '||recipient FROM msg WHERE instr(body,(SELECT j->>'s' FROM p))>0;" "$("$JQ_BIN" -cn --arg s "$1" '{s:$s}')")
}
lead_field() { # <team> <field> — the lead record of a team of P1
  (load_at "$P1" "$1" && reg_field "$WOLFMUX_LEAD_ROLE" "$2")
}
start_stubs() { # a start that gets as far as a tmux session, without tmux or an agent CLI
  models_refresh() { :; }
  memory_require_pinned() { :; }
  agent_command() { AGENT_CMD=(true); }
  tm_new_session() { printf '%%new\n'; }
  tm_set_session_root() { :; }
  tm_set_session_team() { :; }
  tm_tag() { :; }
  reg_bind_pane() { :; }
  inbox_tag_session() { :; }
  lead_session_remember() { :; }
  tm_set_splash() { :; }
  layout_apply() { :; }
  brand_banner() { :; }
}
/bin/mkdir -p "$HOME/bin" && printf '#!/bin/sh\nexit 0\n' >"$HOME/bin/claude-fable" && /bin/chmod +x "$HOME/bin/claude-fable"
printf 'H57-opts carry on with t9\n' >"$HF"
for extra in "--continue" "--resume 11111111-2222-3333-4444-555555555555" "--handover m1"; do
  OUT="$(cd "$P1" && (start_stubs && WOLFMUX_TEAM_ARG=newo cmd_start fable --no-attach --handover-file "$HF" $extra) 2>&1)"
  RC=$?
  check "[t80#9] --handover-file with $extra: refused (64)" '[ "$RC" = 64 ]'
done
check "[t80#9] ...and nothing was written for those" '[ -z "$(msg_rows H57-opts)" ] && [ -z "$(lead_field newo role)" ]'
printf 'H57-existing\n' >"$HF"
as_human
OUT="$(cd "$P1" && (start_stubs && WOLFMUX_TEAM_ARG=fe cmd_start fable --no-attach --handover-file "$HF") 2>&1)"
RC=$?
check "[t80#9] --handover-file on an existing team (fe): refused (64), 'only for a new team'" '[ "$RC" = 64 ] && printf "%s" "$OUT" | grep -q "only for a new team"'
as_agent steward lead
OUT="$(cd "$P1" && (start_stubs && LEAD_RESTART=1 WOLFMUX_TEAM_ARG=fe cmd_start fable --no-attach --handover-file "$HF") 2>&1)"
RC=$?
check "[t80#9] --handover-file in a steward recovery of fe: refused, not started" '[ "$RC" = 64 ] || [ "$RC" = 77 ]'
check "[t80#9] ...nothing was written, as the human or anyone" '[ -z "$(msg_rows H57-existing)" ]'
printf 'H57-new carry on with t9\n' >"$HF"
as_agent release lead
OUT="$(cd "$P1" && (start_stubs && WOLFMUX_TEAM_ARG=newt cmd_start fable --no-attach --handover-file "$HF") 2>&1)"
RC=$?
check "[t80#9] release.lead starts the new team newt with --handover-file: 0" '[ "$RC" = 0 ]'
check "[t80#9] ...the store holds the handover from release.lead (the proven caller) to newt.lead" '[ "$(msg_rows H57-new)" = "release.lead newt.lead" ]'
check "[t80#9] ...and the lead record names that message as its handover" '[ -n "$(lead_field newt handover)" ] && (load_at "$P1" fe && store_item_json "$(lead_field newt handover)") | grep -q H57-new'
printf 'H57-rb1\n' >"$HF"
OUT="$(cd "$P1" && (start_stubs && tm_new_session() { return 1; } && WOLFMUX_TEAM_ARG=newr cmd_start fable --no-attach --handover-file "$HF") 2>&1)"
RC=$?
check "[t80#9] no tmux session could be made: failed, the handover message deleted, no lead record" '[ "$RC" != 0 ] && [ -z "$(msg_rows H57-rb1)" ] && [ -z "$(lead_field newr role)" ]'
printf 'H57-rb2\n' >"$HF"
OUT="$(cd "$P1" && (start_stubs && tm_tag() { return 1; } && WOLFMUX_TEAM_ARG=news cmd_start fable --no-attach --handover-file "$HF") 2>&1)"
RC=$?
check "[t80#9] the session could not be set up: rolled back, the handover message deleted" '[ "$RC" != 0 ] && [ -z "$(msg_rows H57-rb2)" ] && [ -z "$(lead_field news role)" ]'
as_human

echo "== r1#3: stop, model and restart by the founder are asked again under the lock"
(load_at "$P1" release && add_agent r3 lead lead release.lead && add_agent r3 w3 worker release.lead && team_paths r3 && reg_set lead workdir "$P1" && reg_set w3 model opus)
as_agent release lead
running
# under the lock r3's lead is alive again: the founder's right is gone
OUT="$( (load_at "$P1" r3; export WOLFMUX_TEAM_ARG=r3; lock_acquire() { running r3; }; lock_release() { :; }; cmd_stop w3) 2>&1)"
RC=$?
running
check "[r1#3] the founder's stop of r3's worker, r3's lead starting while the lock is taken: 77" '[ "$RC" = 77 ] && printf "%s" "$OUT" | grep -q "has a running lead (or founder) again"'
OUT="$( (load_at "$P1" r3; export WOLFMUX_TEAM_ARG=r3; lock_acquire() { running r3; }; lock_release() { :; }; cmd_model w3 sonnet) 2>&1)"
RC=$?
running
check "[r1#3] the founder's model change of r3's worker, the same race: 77, the record unchanged" '[ "$RC" = 77 ] && printf "%s" "$OUT" | grep -q "has a running lead (or founder) again" && [ "$(load_at "$P1" r3; reg_field w3 model)" != sonnet ]'
OUT="$(cd "$P1" && (start_stubs && lock_acquire() { running r3; } && lock_release() { :; } && WOLFMUX_TEAM_ARG=r3 cmd_restart lead --continue) 2>&1)"
RC=$?
running
check "[r1#3] the founder's restart of r3's lead, another start of it while the lock is taken: 77" '[ "$RC" = 77 ] && printf "%s" "$OUT" | grep -q "has a running lead (or founder) again"'
# the control: with the lead still down under the lock, the founder's model change goes through
/bin/mkdir -p "$HOME/bin" && printf '#!/bin/sh\nexit 0\n' >"$HOME/bin/claude-sonnet" && /bin/chmod +x "$HOME/bin/claude-sonnet"
OUT="$( (load_at "$P1" r3; export WOLFMUX_TEAM_ARG=r3; cmd_model w3 sonnet) 2>&1)"
RC=$?
check "[r1#3] control: the founder's model change of r3's worker, nobody back: 0, recorded" '[ "$RC" = 0 ] && [ "$(load_at "$P1" r3; reg_field w3 model)" = sonnet ]'
# Choosing the current model still writes a receipt, so it has the same fence.
running
OUT="$( (load_at "$P1" r3; export WOLFMUX_TEAM_ARG=r3; lock_acquire() { running r3; }; lock_release() { :; }; cmd_model w3 sonnet --why 'test receipt') 2>&1)"
RC=$?
running
check "[r1#3] a founder cannot renew a worker model receipt after its lead returns" '[ "$RC" = 77 ] && printf "%s" "$OUT" | grep -q "has a running lead (or founder) again" && [ -z "$(load_at "$P1" r3; reg_field w3 route_why)" ]'
# r3 #3: remove, destroy and destroy --purge by the founder are asked again under the lock too
as_human
(load_at "$P1" release && add_agent r6 lead lead release.lead && add_agent r6 w6 worker release.lead && team_paths r6 && reg_set lead workdir "$P1" && reg_set w6 workdir "$WORK/r6-w6-gone")
# w6's folder was deleted by hand, and git still has it on its list: a purge refuses a folder git never knew
git -C "$P1" worktree add -q --detach "$WORK/r6-w6-gone" && /bin/rm -rf "$WORK/r6-w6-gone" || echo "r6 setup failed"
as_agent release lead
running
OUT="$( (load_at "$P1" r6; export WOLFMUX_TEAM_ARG=r6; lock_acquire() { running r6; }; lock_release() { :; }; cmd_remove w6 --yes --force) 2>&1)"
RC=$?
running
check "[r3 #3] the founder's remove of r6's worker, r6's lead starting while the lock is taken: 77, still on record" '[ "$RC" = 77 ] && printf "%s" "$OUT" | grep -q "has a running lead (or founder) again" && (load_at "$P1" r6; reg_exists w6)'
OUT="$( (load_at "$P1" r6; export WOLFMUX_TEAM_ARG=r6; lock_acquire() { running r6; }; lock_release() { :; }; cmd_destroy --yes) 2>&1)"
RC=$?
running
check "[r3 #3] the founder's destroy of r6, the same race: 77, no end written, records kept" '[ "$RC" = 77 ] && printf "%s" "$OUT" | grep -q "has a running lead (or founder) again" && (load_at "$P1" r6; reg_exists lead && [ -z "$(team_end_how)" ])'
OUT="$( (load_at "$P1" r6; export WOLFMUX_TEAM_ARG=r6; lock_acquire() { running r6; }; lock_release() { :; }; cmd_destroy --purge --yes) 2>&1)"
RC=$?
running
check "[r3 #3] the founder's destroy --purge of r6, the same race: 77, records kept" '[ "$RC" = 77 ] && printf "%s" "$OUT" | grep -q "has a running lead (or founder) again" && (load_at "$P1" r6; reg_exists lead && reg_exists w6)'
as_human

echo "== r1#6: a founder name carries no project: the founder's session is kept and compared"
check "[r1#6] release.lead founding newt kept the session it ran in (s-release)" '[ "$(load_at "$P1" newt; meta_get founder_session)" = s-release ]'
(load_at "$P1" release && add_agent xo lead lead && add_agent yf lead lead xo.lead && team_paths yf && meta_put founder_session s-elsewhere \
  && add_agent zf lead lead xo.lead && team_paths zf && meta_put founder_session s-xo) || echo "r1#6 setup failed"
running
check "[r1#6] yf (founded by an xo.lead that ran in s-elsewhere), that session gone: nobody answers" '(load_at "$P1" yf; team_unanswered)'
printf 's-elsewhere %%else lead 0\n' >"$PANES"
check "[r1#6] ...s-elsewhere alive, this project's own team xo stopped: the founder answers (fails closed)" '(load_at "$P1" yf; ! team_unanswered)'
running
as_agent xo lead
check "[r1#6] this project's xo.lead only shares the name: not yf's founder" '(load_at "$P1" yf; ! is_founder)'
check "[r1#6] control: zf, founded from s-xo: this project's xo.lead is its founder" '(load_at "$P1" zf; is_founder)'
check "[r1#6] control: a team with no founder session on record keeps the old rule (pr, founded by release.lead)" '(as_agent release lead; load_at "$P1" pr; is_founder)'
as_human

echo "== r1 fence: reclaim asks again per lane under the lock"
REMOVED="$WORK/reclaim-removed"
rc_lane() { # <race: 1 = r3's lead starts while the lock is taken> — reclaim_one w3 as r3's founder
  : >"$REMOVED"
  (
    load_at "$P1" r3
    as_agent release lead
    FOUNDER_ACTING=release.lead RECLAIM_RUNNING="" # set by cmd_reclaim around its lanes
    reclaim_check() { RECLAIM_WHY="" RECLAIM_RUNNING="" RECLAIM_BRANCH=b RECLAIM_TIP=t; return 0; }
    reclaim_local() { RECLAIM_BRANCH=b RECLAIM_TIP=t; return 0; }
    reclaim_remove() { printf '%s\n' "$1" >>"$REMOVED"; RECLAIM_FREED_KB=1; return 0; }
    if [ "$1" = 1 ]; then lock_acquire() { running r3; }; else lock_acquire() { :; }; fi
    lock_release() { :; }
    reclaim_one w3 reclaim 1 "" "" known
    printf '%s|%s\n' "$RECLAIM_RESULT" "$RECLAIM_WHY"
  ) 2>&1
}
running
OUT="$(rc_lane 1)"
running
check "[r1 fence] the founder's reclaim of a lane, r3's lead starting under the lock: not removed" '! grep -q w3 "$REMOVED" && printf "%s" "$OUT" | grep -q "is running again" && ! printf "%s" "$OUT" | grep -q "^gone|"'
OUT="$(rc_lane 0)"
check "[r1 fence] control: nobody back under the lock: the lane is removed" 'grep -q w3 "$REMOVED" && printf "%s" "$OUT" | grep -q "^gone|"'

echo "== r1#4: the lead's record edited AND its pane retagged: a live lead process still counts"
(load_at "$P1" release && add_agent r4 lead lead && team_paths r4 && reg_set lead pane_id "" pane_pid "" pane_started "") || echo "r1#4 setup failed"
# a real process started as r4's lead (its environment as agent_launch sets it), in a pane now tagged w9
/usr/bin/env TEAM_ROLE=lead BEADS_ACTOR=r4.lead python3 -c 'import time; time.sleep(60)' &
LEADPID=$!; /bin/sleep 1 # (python3, not /bin/sleep: macOS hides the environment of its own system binaries; node and codex are not those)
/usr/bin/env TEAM_ROLE=w9 BEADS_ACTOR=r4.w9 python3 -c 'import time; time.sleep(60)' &
W9PID=$!
printf 's-r4 %%r4x w9 0 %s\n' "$LEADPID" >"$PANES"
# Under teamctl done's check run (sandbox-exec) ps cannot read other processes' environments at all: the
# two checks that need it are skipped there, said out loud. Outside it (and in production) they run.
if /bin/ps -wwE -o command= -p "$LEADPID" 2>/dev/null | /usr/bin/grep -q 'BEADS_ACTOR=r4.lead'; then
  check "[r1#4] r4: no pane in the record, its live pane tagged w9, but it runs r4.lead: running" '(load_at "$P1" r4; team_lead_running)'
  check "[r1#4] ...so nobody may act on it as an orphan (team_unanswered says no)" '(load_at "$P1" r4; ! team_unanswered)'
  printf 's-r4 %%r4x w9 0 %s\n' "$W9PID" >"$PANES"
  check "[r1#4] control: the live pane runs only a worker (r4.w9): not running" '(load_at "$P1" r4; ! team_lead_running)'
else
  # (and a ps that shows no environment of any process outside this shell's own tree counts as running,
  # r2 C / r3 #1, so the worker-only control cannot hold here either)
  printf '  skip  [r1#4] r4 runs r4.lead (x2) and the worker-only control: ps cannot read process environments here (a sandboxed check run); run tests/authz.sh outside it\n'
fi
# r2 C / r3 #1 #2: a ps that gives a table but hides the environments (as a sandbox does) hides the lead's
# too, so it counts as running. Whether ps shows environments here is asked once, of the machine: some
# process outside the caller's own tree must show one, its ps -E line being its plain command line plus
# more. A pane that runs only a system binary (zsh, sleep: macOS never shows those) is then read normally.
# Stubbed tables, so these run everywhere. ps_tables <outside env> <pane command> <pane env> [own env]
ps_tables() {
  printf '%s 1 bash tests/authz.sh\n4001 %s python3 own\n4002 1 node claude%s\n%s 1 %s\n' "$$" "$$" "${5:-}" "$LEADPID" "$2" >"$WORK/ps-p"
  printf '%s 1 bash tests/authz.sh%s\n4001 %s python3 own%s\n4002 1 node claude%s%s\n%s 1 %s%s\n' "$$" "${4:-}" "$$" "${4:-}" "${5:-}" "$1" "$LEADPID" "$2" "$3" >"$WORK/ps-e"
}
PS_STUB='lead_ps_table() { /bin/cat "$WORK/ps-e"; }; lead_ps_plain() { /bin/cat "$WORK/ps-p"; }'
printf 's-r4 %%r4x w9 0 %s\n' "$LEADPID" >"$PANES"
ps_tables "" "python3 -c sleep" ""
check "[r2 C] ps shows a table but no environment at all (sandbox): the retagged r4 lead counts as running" \
  '(load_at "$P1" r4; eval "$PS_STUB"; team_lead_running)'
ps_tables "" "python3 -c sleep" "" " PATH=/bin HOME=/x"
check "[r2 C] ps shows environments only in the caller's own tree (a sandbox that shows its own): running" \
  '(load_at "$P1" r4; eval "$PS_STUB"; team_lead_running)'
ps_tables "" "python3 -c sleep" "" "" " PATH=x"
check "[r3 #2] a command line that holds ' PATH=x' is no visible environment: running" \
  '(load_at "$P1" r4; eval "$PS_STUB"; team_lead_running)'
ps_tables " PATH=/bin HOME=/x" "/bin/zsh" ""
check "[r3 #1] ps shows environments here, the live pane runs a system binary only (zsh): not running" \
  '(load_at "$P1" r4; eval "$PS_STUB"; ! team_lead_running)'
ps_tables " PATH=/bin HOME=/x" "python3 -c sleep" " PATH=/bin TEAM_ROLE=w9 BEADS_ACTOR=r4.w9"
check "[r2 C] control: the pane's process shows a worker's environment: not running" \
  '(load_at "$P1" r4; eval "$PS_STUB"; ! team_lead_running)'
ps_tables " PATH=/bin HOME=/x" "python3 -c sleep" " PATH=/bin TEAM_ROLE=lead BEADS_ACTOR=r4.lead"
check "[r2 C] control: ... and the lead's: running" \
  '(load_at "$P1" r4; eval "$PS_STUB"; team_lead_running)'
# r4 #1: a detached process whose command line changes between ps reads (it execs itself with one
# argument fewer, or one more) must not pass for "ps shows environments" on a ps that hides them all.
# Each ps call moves a clock; process 4003's command line is "sh shrink.sh" and one " x" per tick left
# (shrinking) or per tick gone by (growing). Nothing else shows an environment.
PS_CLOCK="$WORK/ps-clock"
PS_MOVING_STUB='ps_moving() { local n t i a=""; n="$(/bin/cat "$PS_CLOCK")"; echo $((n + 1)) >"$PS_CLOCK"
    if [ "$PS_MOVE" = shrink ]; then t=$((10 - n)); else t=$((n + 1)); fi
    for i in $(seq 1 "$t"); do a="$a x"; done
    printf "%s 1 bash tests/authz.sh\n4003 1 sh shrink.sh%s\n%s 1 python3 -c sleep\n" "$$" "$a" "$LEADPID"; }
  lead_ps_table() { ps_moving; }; lead_ps_plain() { ps_moving; }'
printf 's-r4 %%r4x w9 0 %s\n' "$LEADPID" >"$PANES"
for move in shrink grow; do
  echo 0 >"$PS_CLOCK"
  check "[r4 #1] ps hides every environment, a detached command line that ${move}s between the reads: the retagged r4 lead still counts as running" \
    '(load_at "$P1" r4; PS_MOVE='"$move"'; eval "$PS_MOVING_STUB"; team_lead_running)'
done
# ...and a real environment is still seen (control): " PATH=/bin HOME=/x" after a steady command line
ps_tables " PATH=/bin HOME=/x" "/bin/zsh" ""
check "[r4 #1] control: a steady command line plus an environment: ps shows environments" \
  '(load_at "$P1" r4; eval "$PS_STUB"; ps_shows_environments)'
printf 's-r4 %%r4x w9 1 %s\n' "$LEADPID" >"$PANES"
check "[r1#4] control: the lead process is there but its pane is dead: not running" '(load_at "$P1" r4; ! team_lead_running)'
kill "$LEADPID" "$W9PID" 2>/dev/null; wait "$LEADPID" "$W9PID" 2>/dev/null
running

# --- review round 1 #2: permission flags never come in from the environment ---
FLAGS_LINE="$(grep -E '^WOLFMUX_INTERNAL_FLAGS=' "$REPO/bin/teamctl" | head -1)"
check "[r1#2] CTO_ACTING and CTO_RECORDED are in bin/teamctl's drop list" \
  'printf "%s" "$FLAGS_LINE" | grep -qw CTO_ACTING && printf "%s" "$FLAGS_LINE" | grep -qw CTO_RECORDED'
check "[r1#2] main() drops the list before it reads anything" \
  'grep -A3 "^main() {" "$REPO/bin/teamctl" | grep -v "^[[:space:]]*#" | sed -n 2p | grep -q "unset \$WOLFMUX_INTERNAL_FLAGS"'
MISSING=""
for v in $(grep -rhoE "\\b[A-Z][A-Z0-9_]*_(ACTING|RECORDED)\\b" "$REPO/config/wolfmux/lib" "$REPO/bin" | sort -u); do
  printf "%s" "$FLAGS_LINE" | grep -qw "$v" || MISSING="$MISSING $v"
done
check "[r1#2] every *_ACTING / *_RECORDED name the code reads is in the drop list (missing:${MISSING:- none})" '[ -z "$MISSING" ]'
ENVOUT="$(env CTO_ACTING=1 CTO_RECORDED=1 FOUNDER_ACTING=1 STEWARD_RECORDED=1 /bin/bash -c '
  eval "$(grep -E "^WOLFMUX_INTERNAL_FLAGS=" "$1")"; unset $WOLFMUX_INTERNAL_FLAGS
  printf "[%s%s%s%s]" "${CTO_ACTING:-}" "${CTO_RECORDED:-}" "${FOUNDER_ACTING:-}" "${STEWARD_RECORDED:-}"' _ "$REPO/bin/teamctl")"
check "[r1#2] CTO_ACTING=1 CTO_RECORDED=1 from the environment are gone after the drop" '[ "$ENVOUT" = "[]" ]'
# r3 #5: FINISH_LEAD_BACK (set by team_finish_remove, read by finish_by_other_lead_back) is internal too
check "[r3 #5] FINISH_LEAD_BACK is in bin/teamctl's drop list" 'printf "%s" "$FLAGS_LINE" | grep -qw FINISH_LEAD_BACK'
ENVOUT="$(env FINISH_LEAD_BACK=1 /bin/bash -c '
  eval "$(grep -E "^WOLFMUX_INTERNAL_FLAGS=" "$1")"; unset $WOLFMUX_INTERNAL_FLAGS
  printf "[%s]" "${FINISH_LEAD_BACK:-}"' _ "$REPO/bin/teamctl")"
check "[r3 #5] ...FINISH_LEAD_BACK=1 from the environment is gone after the drop" '[ "$ENVOUT" = "[]" ]'

echo
printf '%s passed, %s failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]

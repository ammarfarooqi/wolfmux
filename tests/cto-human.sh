#!/usr/bin/env bash
# tests/cto-human.sh — release 5 task D: one voice to the human (lib/cto-human.sh).
#
# Standalone: its own temp dir and WOLFMUX_DATA, no tmux, no agents. The functions of the other
# release 5 libraries (cto-registry.sh: A, cto.sh: B, cto-address.sh: C) and release 3's
# clock_scan_project are stubbed below, after the contract names of the plan
# (docs/superpowers/plans/2026-12-05-release-5-cto-team.md, "Shared contract").
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/wm-ctoh.XXXXXX")"
WORK="$(cd "$WORK" && pwd -P)"
export WOLFMUX_HOME="$REPO/config/wolfmux"
export WOLFMUX_DATA="$WORK/data"
export WOLFMUX_PROVIDERS=""
unset WOLFMUX_ROOT TEAM_ROLE BEADS_ACTOR WOLFMUX_TEAM WOLFMUX_TEAM_ARG WOLFMUX_STORE WOLFMUX_SQLITE_BIN TMUX TMUX_PANE WOLFMUX_NOTIFY CTO_CLOCK_PEERS_RUNNING

for module in provider-env common registry tmuxctl worktree beads policy approvals agents inbox store mail; do
  # shellcheck source=/dev/null
  . "$WOLFMUX_HOME/lib/$module.sh"
done
# shellcheck source=/dev/null
. "$WOLFMUX_HOME/lib/cto-human.sh"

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

# --- the caller: TEAM_ROLE is the claim, and the pane proof passes unless STUB_NOT_HERE says why not
caller_resolve() {
  CALLER_RESOLVED=1 CALLER_ROLE="${TEAM_ROLE:-}" CALLER_TEAM="${WOLFMUX_TEAM:-$WOLFMUX_DEFAULT_TEAM}" CALLER_NOT_HERE="${STUB_NOT_HERE:-}"
}

# --- stubs of A (lib/cto-registry.sh) -----------------------------------------------------------
stub_registry() {
  cto_dir() { printf '%s\n' "$WOLFMUX_DATA/cto"; }
  cto_home() { printf '%s\n' "$WOLFMUX_DATA/cto/home"; }
  cto_granted_keys_file() { printf '%s\n' "$WOLFMUX_DATA/cto/granted-keys"; }
  cto_exists() { [ -f "$WOLFMUX_DATA/cto/team.json" ]; }
  cto_is_home() { [ -d "$1" ] && [ "$(cd -P "$1" && pwd)" = "$(cd -P "$WOLFMUX_DATA/cto/home" 2>/dev/null && pwd)" ]; }
  cto_granted_root() { [ -f "$WOLFMUX_DATA/cto/granted-keys" ] && /usr/bin/grep -qxF "$(project_key "$1")" "$WOLFMUX_DATA/cto/granted-keys"; }
  cto_projects_tsv() { [ -f "$WORK/projects.tsv" ] && /bin/cat "$WORK/projects.tsv"; }
  cto_project_name() {
    local n r k a
    [ -f "$WORK/projects.tsv" ] || return 1
    while IFS="$(printf '\t')" read -r n r k a; do
      [ "$r" = "$1" ] && { printf '%s\n' "$n"; return 0; }
    done <"$WORK/projects.tsv"
    return 1
  }
  cto_project_root() {
    local n r k a
    while IFS="$(printf '\t')" read -r n r k a; do
      [ "$n" = "$1" ] && { printf '%s\n' "$r"; return 0; }
    done <"$WORK/projects.tsv"
    return 1
  }
}
# --- stubs of B (lib/cto.sh) --------------------------------------------------------------------
stub_cto() {
  cto_lead_running() { [ "${STUB_LEAD_RUNNING:-0}" = 1 ]; }
  cto_caller_in_cto_team() { [ "${STUB_IN_CTO:-0}" = 1 ]; }
}
# --- stubs of C (lib/cto-address.sh) ------------------------------------------------------------
stub_address() {
  cto_route_target() { case "$1" in *:*.*) return 0 ;; esac; return 1; }
  cto_send_remote() {
    printf 'send %s|%s|%s\n' "$1" "$2" "$3" >>"$WORK/remote.log"
    [ "${STUB_SEND_FAIL:-0}" = 1 ] && return 1
    printf '%s:m1\n' "${1%%:*}"
  }
  cto_enter() {
    local r
    r="$(cto_project_root "$1")" || return 1
    CTO_SAVED_STATE="$PROJECT_STATE" CTO_SAVED_ROOT="$ROOT"
    ROOT="$r" PROJECT_KEY="$(project_key "$r")"
    PROJECT_STATE="$WOLFMUX_DATA/state/$PROJECT_KEY"
  }
  cto_leave() { PROJECT_STATE="$CTO_SAVED_STATE" ROOT="$CTO_SAVED_ROOT" PROJECT_KEY="${CTO_SAVED_STATE##*/}"; }
}
# --- release 3's clock scan ---------------------------------------------------------------------
clock_scan_project() {
  printf '%s\n' "$PROJECT_STATE" >>"$WORK/scan.log"
  # a nested call must not scan again; the depth cap only keeps a broken guard from looping forever
  SCAN_DEPTH=$((${SCAN_DEPTH:-0} + 1))
  [ "$SCAN_DEPTH" -gt 2 ] || cto_clock_peers
  SCAN_DEPTH=$((SCAN_DEPTH - 1))
}
unstub_all() {
  unset -f cto_dir cto_home cto_granted_keys_file cto_exists cto_is_home cto_granted_root cto_projects_tsv \
    cto_project_name cto_project_root cto_lead_running cto_caller_in_cto_team cto_route_target \
    cto_send_remote cto_enter cto_leave
}

new_repo() { # <dir> — a throwaway git repo with a native store, project loaded
  /bin/mkdir -p "$1"
  (cd "$1" && "$GIT_BIN" init -q -b main && echo hi >README.md && "$GIT_BIN" add -A &&
    "$GIT_BIN" -c user.name=t -c user.email=t@example.invalid commit -qm init) >/dev/null
  cd "$1" || exit 1
  WOLFMUX_TEAM_ARG="" load_project any
  store_set_kind native
  store_native_ensure
}
in_project() { # <dir> — load that project (as the caller's environment would)
  cd "$1" || return 1
  ROOT="$1" PROJECT_KEY="$(project_key "$1")"
  PROJECT_STATE="$WOLFMUX_DATA/state/$PROJECT_KEY" PROJECT_TREES="$WOLFMUX_DATA/worktrees/$PROJECT_KEY"
}
home_db() { printf '%s/state/%s/store.db' "$WOLFMUX_DATA" "$(project_key "$HOME_DIR")"; }
home_msgs() { "$SQLITE_BIN" -separator '|' "$(home_db)" "SELECT sender,recipient,subject FROM msg ORDER BY id;"; }
home_count() { "$SQLITE_BIN" "$(home_db)" "SELECT count(*) FROM msg;"; }
as() { # <team> <role>|"" — the caller
  if [ -z "$2" ]; then unset TEAM_ROLE WOLFMUX_TEAM BEADS_ACTOR; else
    export TEAM_ROLE="$2" WOLFMUX_TEAM="$1" BEADS_ACTOR="$(team_identity "$1" "$2")"
  fi
  CALLER_RESOLVED=""
}

P1="$WORK/p1"
P2="$WORK/p2"
HOME_DIR="$WOLFMUX_DATA/cto/home"
new_repo "$P1"
new_repo "$P2"

echo "D1. no CTO: every function says no and writes nothing"
in_project "$P1"
as fe lead
check "send_refused is 1 with none of A-C loaded" 'cto_human_send_refused fe.lead; [ $? -eq 1 ]'
check "inbox_state is 1 with none of A-C loaded" 'cto_inbox_state "$P1"; [ $? -eq 1 ]'
check "escalate is 2 with none of A-C loaded" 'cto_escalate fe.lead "s" "b"; [ $? -eq 2 ]'
check "clock_remote_notice is 2 with none of A-C loaded" 'clock_remote_notice c1 due up s b t1; [ $? -eq 2 ]'
check "clock_peers is 2 with none of A-C loaded" 'cto_clock_peers; [ $? -eq 2 ]'
stub_registry
stub_cto
stub_address
STUB_LEAD_RUNNING=1 STUB_IN_CTO=0
# lib/operator.sh (security fixes 2 and 3): the process tree, and the caller's own project from its
# pane's session. Stubbed: STUB_HUMAN=0 is an agent that unset its identity; STUB_OWN_ROOT is the
# root its pane proves (empty: no proven pane, the loaded ROOT counts).
STUB_HUMAN=1 STUB_OWN_ROOT=""
operator_is_human() { OPERATOR_WHY="stubbed tree"; [ "$STUB_HUMAN" = 1 ]; }
operator_caller_root() { [ -n "$STUB_OWN_ROOT" ] && printf '%s\n' "$STUB_OWN_ROOT"; }
check "send_refused is 1 (no team.json)" 'cto_human_send_refused fe.lead; [ $? -eq 1 ]'
check "inbox_state is 1 and prints nothing" '[ -z "$(cto_inbox_state "$P1")" ] && ! cto_inbox_state "$P1"'
check "escalate is 2" 'cto_escalate fe.lead "s" "b"; [ $? -eq 2 ]'
check "clock_remote_notice is 2" 'clock_remote_notice c1 due up s b t1; [ $? -eq 2 ]'
check "clock_peers is 2" 'STUB_IN_CTO=1 cto_clock_peers; [ $? -eq 2 ]'
check "nothing was created under \$WOLFMUX_DATA/cto" '[ ! -e "$WOLFMUX_DATA/cto" ]'
check "the functions printed nothing" '[ -z "$(cto_human_send_refused x 2>&1; cto_escalate a b c 2>&1; clock_remote_notice c1 due up s b t1 2>&1; cto_clock_peers 2>&1)" ]'

# --- a CTO: home repo, team.json, p1 granted, p2 not --------------------------------------------
new_repo "$HOME_DIR"
printf '{"created_at":"2026-12-05T17:00:00Z","root":"%s","key":"%s","model":"opus"}\n' "$HOME_DIR" "$(project_key "$HOME_DIR")" >"$WOLFMUX_DATA/cto/team.json"
i=0
: >"$WOLFMUX_DATA/cto/granted-keys"
while [ "$i" -lt 49 ]; do printf 'filler%02d-abcdef\n' "$i" >>"$WOLFMUX_DATA/cto/granted-keys"; i=$((i + 1)); done
project_key "$P1" >>"$WOLFMUX_DATA/cto/granted-keys"
# registry.sum lists the keys, as _cto_registry_write writes it (the badge compares contents)
sumkeys() { /usr/bin/sed 's/^/key /' "$WOLFMUX_DATA/cto/granted-keys" >"$WOLFMUX_DATA/cto/registry.sum"; }
sumkeys
printf 'p1\t%s\t%s\t2026-12-05T17:00:00Z\n' "$P1" "$(project_key "$P1")" >"$WORK/projects.tsv"
HOME_STATE="$WOLFMUX_DATA/state/$(project_key "$HOME_DIR")"

echo "D2-D4. send to the human from a granted project"
in_project "$P1"
as fe lead
STUB_LEAD_RUNNING=1
check "fe.lead in granted p1, CTO lead running: refused (0)" 'cto_human_send_refused fe.lead'
check "a claim that fails the pane proof is not the human: refused (0)" 'STUB_NOT_HERE="not its pane" cto_human_send_refused fe.lead'
check "refusal text names teamctl send cto and the subject" 'cto_human_refusal_text "deploy?" | /usr/bin/grep -q "only voice to the human in this project. Send it to the CTO instead: teamctl send cto \"deploy?\""'
STUB_LEAD_RUNNING=0
check "CTO lead not running: allowed (1)" 'cto_human_send_refused fe.lead; [ $? -eq 1 ]'
STUB_LEAD_RUNNING=1
as "" ""
check "the human at a plain terminal: allowed (1)" 'cto_human_send_refused human; [ $? -eq 1 ]'
as cto comms
check "cto.comms (in the CTO team): allowed (1)" 'STUB_IN_CTO=1 cto_human_send_refused cto.comms; [ $? -eq 1 ]'
as fe lead
in_project "$P2"
check "project not granted: allowed (1)" 'cto_human_send_refused fe.lead; [ $? -eq 1 ]'
in_project "$HOME_DIR"
check "in the CTO home: allowed (1)" 'cto_human_send_refused cto.lead; [ $? -eq 1 ]'
echo "D4a. the caller's own project and the human's own terminal (security fixes 2, 3)"
in_project "$P2"
as fe lead
STUB_OWN_ROOT="$P1"
check "WOLFMUX_ROOT=<ungranted p2> from a pane of granted p1: refused (0)" 'cto_human_send_refused fe.lead'
STUB_OWN_ROOT="$P2"
in_project "$P1"
check "a pane of ungranted p2 with ROOT=p1: allowed, its own project counts (1)" 'cto_human_send_refused fe.lead; [ $? -eq 1 ]'
STUB_OWN_ROOT=""
as "" ""
STUB_HUMAN=0
check "env -u TEAM_ROLE -u TMUX_PANE in granted p1 (not the human's tree): refused (0)" 'cto_human_send_refused human'
in_project "$P2"
check "...and with WOLFMUX_ROOT=<ungranted p2>: refused too (0)" 'cto_human_send_refused human'
check "the refusal text says it is not the human's terminal" 'cto_human_send_refused human; cto_human_refusal_text x | /usr/bin/grep -q "human.s own terminal window"'
STUB_HUMAN=1
check "the human's own terminal in p2: allowed (1)" 'cto_human_send_refused human; [ $? -eq 1 ]'
as fe lead

echo "D4b. a registry changed by hand fails closed (security fix 1)"
cto_registry_intact() { return 1; }
in_project "$P2"
as fe lead
check "registry broken: an ungranted project's agent is refused too (0)" 'cto_human_send_refused fe.lead'
check "registry broken: the refusal says why and names the reseal" 'cto_human_send_refused fe.lead; cto_human_refusal_text x | /usr/bin/grep -q "changed outside teamctl.*teamctl cto grant --reseal"'
as "" ""
check "registry broken: the human is still allowed (1)" 'cto_human_send_refused human; [ $? -eq 1 ]'
as cto comms
check "registry broken: the CTO team is still allowed (1)" 'STUB_IN_CTO=1 cto_human_send_refused cto.comms; [ $? -eq 1 ]'
unset -f cto_registry_intact
as fe lead
check "registry intact again: the ungranted project is allowed (1)" 'cto_human_send_refused fe.lead; [ $? -eq 1 ]'
check "the badge: a key added to granted-keys by hand reads as not granted (t53 fix 4)" 'cp "$WOLFMUX_DATA/cto/granted-keys" "$WORK/gk.bak"; echo evil-123 >>"$WOLFMUX_DATA/cto/granted-keys"; ! cto_inbox_state "$P1"; rc=$?; cp "$WORK/gk.bak" "$WOLFMUX_DATA/cto/granted-keys"; [ $rc = 0 ]'
check "the badge: a touch -r that makes the times look right does not help (contents, not times)" 'cp "$WOLFMUX_DATA/cto/granted-keys" "$WORK/gk.bak"; echo evil-123 >>"$WOLFMUX_DATA/cto/granted-keys"; touch -r "$WOLFMUX_DATA/cto/registry.sum" "$WOLFMUX_DATA/cto/granted-keys"; touch "$WOLFMUX_DATA/cto/registry.sum"; ! cto_inbox_state "$P1"; rc=$?; cp "$WORK/gk.bak" "$WOLFMUX_DATA/cto/granted-keys"; [ $rc = 0 ]'
check "the badge: granted-keys newer than registry.sum, same contents: still granted" 'sleep 1; touch "$WOLFMUX_DATA/cto/granted-keys"; cto_inbox_state "$P1" | /usr/bin/grep -qx "$HOME_STATE"'
check "the badge: registry.sum missing reads as not granted" '/bin/mv "$WOLFMUX_DATA/cto/registry.sum" "$WORK/sum.bak"; ! cto_inbox_state "$P1"; rc=$?; /bin/mv "$WORK/sum.bak" "$WOLFMUX_DATA/cto/registry.sum"; [ $rc = 0 ]'
sumkeys
check "the badge: a fresh registry.sum reads as granted again" 'cto_inbox_state "$P1" | /usr/bin/grep -qx "$HOME_STATE"'
in_project "$HOME_DIR"
check "the checks wrote nothing into the home store" '[ "$(home_count)" = 0 ]'

echo "D5. escalation route"
in_project "$P1"
as fe lead
STUB_LEAD_RUNNING=1
out="$(cto_escalate fe.lead "clock: t3 waits" "t3 has waited 2h")"
rc=$?
check "lead running: exit 0, prints cto:m<n>" '[ "$rc" -eq 0 ] && case "$out" in cto:m[0-9]*) true ;; *) false ;; esac'
check "lead running: one msg in the home store to cto.lead, sender p1:fe.lead" '[ "$(home_msgs)" = "p1:fe.lead|cto.lead|clock: t3 waits" ]'
check "the caller's project is still loaded" '[ "$PROJECT_STATE" = "$WOLFMUX_DATA/state/$(project_key "$P1")" ] && [ "$ROOT" = "$P1" ]'
check "p1's own store got nothing" '[ "$("$SQLITE_BIN" "$PROJECT_STATE/store.db" "SELECT count(*) FROM msg;")" = 0 ]'
STUB_LEAD_RUNNING=0
check "lead not running: to human" 'cto_escalate fe.lead "nobody at the CTO" "b" >/dev/null && home_msgs | tail -1 | /usr/bin/grep -qx "p1:fe.lead|human|nobody at the CTO"'
check "the human-inbox index of the home has that message" '[ "$(PROJECT_STATE="$HOME_STATE" human_inbox_count)" = 1 ]'
STUB_LEAD_RUNNING=1
as cto lead
check "from the CTO team: to human" 'STUB_IN_CTO=1 cto_escalate cto.lead "from the cto" "b" >/dev/null && home_msgs | tail -1 | /usr/bin/grep -q "|human|from the cto$"'
as fe lead
check "a task id is named in the body as p1:t3" 'cto_escalate fe.lead "with task" "b" t3 >/dev/null && "$SQLITE_BIN" "$(home_db)" "SELECT body FROM msg ORDER BY id DESC LIMIT 1;" | /usr/bin/grep -q "p1:t3"'
n="$(home_count)"
check "a bad task id: exit 1, nothing written" 'cto_escalate fe.lead "s" "b" "x;y"; [ $? -eq 1 ] && [ "$(home_count)" = "$n" ]'
in_project "$P2"
check "not granted (p2): 2, nothing written" 'cto_escalate fe.lead "s" "b"; [ $? -eq 2 ] && [ "$(home_count)" = "$n" ]'
echo beads >"$HOME_STATE/store"
in_project "$P1"
check "a Beads home store: exit 1, nothing written" 'cto_escalate fe.lead "s" "b"; [ $? -eq 1 ] && [ "$(home_count)" = "$n" ]'
echo native >"$HOME_STATE/store"

echo "D6. one human inbox"
in_project "$P1"
check "granted p1: prints the home's PROJECT_STATE" '[ "$(cto_inbox_state "$P1")" = "$HOME_STATE" ]'
check "with the key given: the same" '[ "$(cto_inbox_state "$P1" "$(project_key "$P1")")" = "$HOME_STATE" ]'
check "from another directory (badge): the same" '[ "$(cd / && unset ROOT PROJECT_KEY; cto_inbox_state "$P1")" = "$HOME_STATE" ]'
/bin/ln -s "$P1" "$WORK/p1-link"
check "a symlinked spelling of p1: the same (fix 10)" '[ "$(cd / && unset ROOT PROJECT_KEY; cto_inbox_state "$WORK/p1-link")" = "$HOME_STATE" ]'
check "p2 (not granted): 1" '! cto_inbox_state "$P2" && [ -z "$(cto_inbox_state "$P2")" ]'
check "the home itself: 1" '! cto_inbox_state "$HOME_DIR"'
check "a team.json with spaces and another key order still reads" 'cp "$WOLFMUX_DATA/cto/team.json" "$WORK/tj"; printf "{ \"key\" : \"%s\" ,\n \"root\": \"x\" }\n" "$(project_key "$HOME_DIR")" >"$WOLFMUX_DATA/cto/team.json"; r="$(cto_inbox_state "$P1")"; cp "$WORK/tj" "$WOLFMUX_DATA/cto/team.json"; [ "$r" = "$HOME_STATE" ]'
check "a team.json whose key names another project (p2) is refused (fix 10)" 'cp "$WOLFMUX_DATA/cto/team.json" "$WORK/tj"; printf "{\"key\":\"%s\"}\n" "$(project_key "$P2")" >"$WOLFMUX_DATA/cto/team.json"; r="$(cto_inbox_state "$P1")"; rc=$?; cp "$WORK/tj" "$WOLFMUX_DATA/cto/team.json"; [ "$rc" -eq 1 ] && [ -z "$r" ]'
check "a team.json without a usable key: 1" 'cp "$WOLFMUX_DATA/cto/team.json" "$WORK/tj"; echo "{\"key\":\"../x\"}" >"$WOLFMUX_DATA/cto/team.json"; cto_inbox_state "$P1"; r=$?; cp "$WORK/tj" "$WOLFMUX_DATA/cto/team.json"; [ "$r" -eq 1 ]'
check "cto_inbox_enter switches ROOT, PROJECT_STATE and WOLFMUX_ROOT to the home" '( cto_inbox_enter "$P1" && [ "$PROJECT_STATE" = "$HOME_STATE" ] && [ "$ROOT" = "$HOME_DIR" ] && [ "$WOLFMUX_ROOT" = "$HOME_DIR" ] )'
check "cto_inbox_enter for p2 changes nothing" '( cto_inbox_enter "$P2"; [ $? -eq 1 ] && [ "$ROOT" = "$P1" ] && [ -z "${WOLFMUX_ROOT:-}" ] )'
key1="$(project_key "$P1")"
t0="$SECONDS"
i=0
while [ "$i" -lt 100 ]; do cto_inbox_state "$P1" "$key1" >/dev/null; i=$((i + 1)); done
t1="$SECONDS"
check "100 calls with 50 granted keys take under 2 s" '[ $((t1 - t0)) -lt 2 ]'

echo "D7. clock_remote_notice"
in_project "$P1"
as fe lead
STUB_LEAD_RUNNING=1
n="$(home_count)"
clock_remote_notice c7 due up "t3 is due" "body" t3 >/dev/null
rc1=$?
clock_remote_notice c7 due up "t3 is due" "body" t3 >/dev/null
rc2=$?
check "two calls, same clock and stage: both 0, one message" '[ "$rc1" -eq 0 ] && [ "$rc2" -eq 0 ] && [ "$(home_count)" = $((n + 1)) ]'
check "the stamp is named <project-key>-<clock>-<stage>" '[ -f "$WOLFMUX_DATA/cto/relay/$(project_key "$P1")-c7-due" ]'
check "the relayed notice names the proven caller (fix 10)" 'home_msgs | tail -1 | /usr/bin/grep -q "^p1:fe.lead|"'
check "BEADS_ACTOR does not sign it, an unproven claim signs as wolfmux (fix 10)" 'BEADS_ACTOR=cto.lead STUB_NOT_HERE="not its pane" CALLER_RESOLVED="" clock_remote_notice c11 due up "spoof" "b" t3 >/dev/null && home_msgs | tail -1 | /usr/bin/grep -q "^p1:wolfmux|.*|spoof$"'
CALLER_RESOLVED=""
check "another stage sends again" 'clock_remote_notice c7 overdue up "late" "b" t3 >/dev/null && [ "$(home_count)" = $((n + 3)) ]'
# t103: a caller outside the CTO team cannot reach another project: 3 (the clock falls back), no
# stamp, nothing sent. The checks below it are the CTO team's tick, which can (STUB_IN_CTO=1).
: >"$WORK/remote.log"
check "a qualified destination from a caller outside the CTO team: 3, no stamp, nothing sent (t103)" 'clock_remote_notice c8x due p9:fe.lead "s" "b" t4; [ $? -eq 3 ] && [ ! -e "$WOLFMUX_DATA/cto/relay/$(project_key "$P1")-c8x-due" ] && [ ! -s "$WORK/remote.log" ]'
# an unproven caller (a claimed role whose pane is not proven, or no claim at all) is not "proven
# outside the CTO team": it stays pending (not 3), whatever the pane read says
check "t103 a claimed role whose pane is unproven: not 3" 'STUB_NOT_HERE="no pane" CALLER_RESOLVED="" clock_remote_notice c8u due p9:fe.lead "s" "b" t4 >/dev/null 2>&1; [ $? -ne 3 ]'
check "t103 no role claimed at all (TEAM_ROLE unset): not 3" '( unset TEAM_ROLE; CALLER_RESOLVED=""; clock_remote_notice c8n due p9:fe.lead "s" "b" t4 >/dev/null 2>&1; [ $? -ne 3 ] )'
CALLER_RESOLVED=""
: >"$WORK/remote.log"
STUB_IN_CTO=1
STUB_SEND_FAIL=1
check "a failed remote send: non-zero, no stamp" '! clock_remote_notice c8 due p9:fe.lead "s" "b" t4 && [ ! -e "$WOLFMUX_DATA/cto/relay/$(project_key "$P1")-c8-due" ]'
STUB_SEND_FAIL=0
check "the next tick sends it" 'clock_remote_notice c8 due p9:fe.lead "s" "b" t4 >/dev/null && [ -f "$WOLFMUX_DATA/cto/relay/$(project_key "$P1")-c8-due" ]'
check "and once only" 'clock_remote_notice c8 due p9:fe.lead "s" "b" t4 >/dev/null; [ "$(/usr/bin/grep -c "^send p9:fe.lead" "$WORK/remote.log")" = 2 ]'
STUB_IN_CTO=0
check "a destination that is no CTO route: 2, no stamp" 'clock_remote_notice c9 due fe.lead "s" "b" t4; [ $? -eq 2 ] && [ ! -e "$WOLFMUX_DATA/cto/relay/$(project_key "$P1")-c9-due" ]'
in_project "$P2"
check "up from a project not granted: 2, no stamp" 'clock_remote_notice c10 due up "s" "b" t4; [ $? -eq 2 ] && [ ! -e "$WOLFMUX_DATA/cto/relay/$(project_key "$P2")-c10-due" ]'
in_project "$P1"
check "a clock id with a slash: refused, no stamp" '! clock_remote_notice "a/b" due up "s" "b" t1 && [ ! -e "$WOLFMUX_DATA/cto/relay/$(project_key "$P1")-a" ] && [ ! -e "$WOLFMUX_DATA/cto/relay/$(project_key "$P1")-a/b-due" ]'

echo "D8. cto_clock_peers"
printf 'p2\t%s\t%s\t2026-12-05T17:00:00Z\n' "$P2" "$(project_key "$P2")" >>"$WORK/projects.tsv"
in_project "$HOME_DIR"
as cto lead
: >"$WORK/scan.log"
before="$PROJECT_STATE"
STUB_IN_CTO=1
cto_clock_peers
rc=$?
check "in the CTO team: exit 0" '[ "$rc" -eq 0 ]'
check "each granted project scanned once, nested calls did not scan" '[ "$(/usr/bin/sort "$WORK/scan.log" | tr "\n" " ")" = "$(printf "%s\n%s\n" "$WOLFMUX_DATA/state/$(project_key "$P1")" "$WOLFMUX_DATA/state/$(project_key "$P2")" | /usr/bin/sort | tr "\n" " ")" ]'
check "PROJECT_STATE and ROOT restored" '[ "$PROJECT_STATE" = "$before" ] && [ "$ROOT" = "$HOME_DIR" ]'
check "the guard variable is cleared" '[ -z "${CTO_CLOCK_PEERS_RUNNING:-}" ]'
eval "saved_leave() $(type cto_leave | sed 1,2d)"
cto_leave() { :; }
cto_clock_peers
check "restored even when cto_leave leaves the globals switched" '[ "$PROJECT_STATE" = "$before" ] && [ "$ROOT" = "$HOME_DIR" ] && [ "$PROJECT_KEY" = "$(project_key "$HOME_DIR")" ]'
eval "cto_leave() $(type saved_leave | sed 1,2d)"
: >"$WORK/scan.log"
check "already running: 0 at once, no scan" 'CTO_CLOCK_PEERS_RUNNING=1 cto_clock_peers && [ ! -s "$WORK/scan.log" ]'
STUB_IN_CTO=0
as fe lead
in_project "$P1"
check "in a granted project (not the CTO team): 0, no scan" 'cto_clock_peers && [ ! -s "$WORK/scan.log" ]'

echo "D9. the library loads alone and defines what the contract names"
check "loads in a bare bash with set -u" '/bin/bash -c "set -u; . \"$WOLFMUX_HOME/lib/cto-human.sh\" && type cto_human_send_refused cto_escalate cto_clock_peers clock_remote_notice cto_inbox_state" '

printf '\n%d passed, %d failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]

#!/bin/bash
# tests/cto-address.sh — release 5 task C: addresses across projects (lib/cto-address.sh).
# Standalone: its own WOLFMUX_DATA in a temp dir, never the real one, no tmux, no agents.
# The registry (task A) and the CTO team checks (task B) are stubbed here by their contract
# names when their libraries are not in the tree; the pane proof is stubbed through
# caller_resolve (team memory: test-caller-identity-stub).
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/wm-ctoa.XXXXXX")"
WORK="$(cd "$WORK" && pwd -P)"
export WOLFMUX_HOME="$REPO/config/wolfmux"
export WOLFMUX_DATA="$WORK/data"
export WOLFMUX_PROVIDERS=""
unset WOLFMUX_ROOT TEAM_ROLE BEADS_ACTOR WOLFMUX_TEAM WOLFMUX_TEAM_ARG WOLFMUX_STORE WOLFMUX_SQLITE_BIN TMUX TMUX_PANE WOLFMUX_NOTIFY BEADS_DIR

for module in provider-env common registry tmuxctl worktree beads policy approvals agents; do
  # shellcheck source=/dev/null
  . "$WOLFMUX_HOME/lib/$module.sh"
done
. "$WOLFMUX_HOME/lib/store.sh"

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

# --- task A's contract (stubbed unless lib/cto-registry.sh exists) -------------------------
if [ -f "$WOLFMUX_HOME/lib/cto-registry.sh" ]; then
  . "$WOLFMUX_HOME/lib/cto-registry.sh"
else
  cto_dir() { printf '%s/cto\n' "$WOLFMUX_DATA"; }
  cto_home() { printf '%s/cto/home\n' "$WOLFMUX_DATA"; }
  cto_registry_file() { printf '%s/cto/projects.json\n' "$WOLFMUX_DATA"; }
  cto_granted_keys_file() { printf '%s/cto/granted-keys\n' "$WOLFMUX_DATA"; }
  cto_exists() { [ -f "$WOLFMUX_DATA/cto/team.json" ]; }
  cto_is_home() {
    local a b
    a="$(cd -P "$1" 2>/dev/null && pwd)" || return 1
    b="$(cd -P "$(cto_home)" 2>/dev/null && pwd)" || return 1
    [ "$a" = "$b" ]
  }
  cto_granted_root() { [ -f "$(cto_granted_keys_file)" ] && grep -qx "$(project_key "$1")" "$(cto_granted_keys_file)"; }
  cto_project_root() {
    local r
    [ -f "$(cto_registry_file)" ] || return 1
    r="$("$JQ_BIN" -r --arg n "$1" '.projects[] | select(.name == $n) | .root' "$(cto_registry_file)")"
    [ -n "$r" ] || return 1
    printf '%s\n' "$r"
  }
  cto_project_name() {
    local n
    [ -f "$(cto_registry_file)" ] || return 1
    n="$("$JQ_BIN" -r --arg r "$1" '.projects[] | select(.root == $r) | .name' "$(cto_registry_file)")"
    [ -n "$n" ] || return 1
    printf '%s\n' "$n"
  }
  cto_projects_tsv() {
    [ -f "$(cto_registry_file)" ] || return 0
    "$JQ_BIN" -r '.projects[] | [.name, .root, .key, .granted_at] | @tsv' "$(cto_registry_file)"
  }
fi

# --- task B's contract (always stubbed: the real ones ask tmux) ----------------------------
cto_session() { printf 'wolfmux-cto\n'; }
cto_lead_running() { return 1; }
cto_caller_in_cto_team() {
  caller_resolve
  [ "$CALLER_TEAM" = cto ] && [ -n "$CALLER_ROLE" ] && [ -z "$CALLER_NOT_HERE" ]
}

# --- the pane proof, stubbed ---------------------------------------------------------------
as_agent() { # <team> <role> — a proven agent
  CALLER_RESOLVED=1 CALLER_TEAM="$1" CALLER_ROLE="$2" CALLER_NOT_HERE=""
  export WOLFMUX_TEAM="$1" TEAM_ROLE="$2" BEADS_ACTOR
  BEADS_ACTOR="$(team_identity "$1" "$2")"
}
as_human() {
  CALLER_RESOLVED=1 CALLER_TEAM="$WOLFMUX_DEFAULT_TEAM" CALLER_ROLE="" CALLER_NOT_HERE=""
  unset WOLFMUX_TEAM TEAM_ROLE BEADS_ACTOR
}

# mail_announce (lib/mail.sh) is not loaded: record which project and recipient it was called for
ANNOUNCED="$WORK/announced"
mail_announce() {
  printf '%s\t%s\t%s\n' "$PROJECT_STATE" "$(printf '%s' "$2" | "$JQ_BIN" -r '.assignee // ""')" "$3" >>"$ANNOUNCED"
}

# --- the world: a CTO home, two native projects, one Beads project -------------------------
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
}
msgs_of() { # <dir> — every message row of that project's store, as "sender|recipient|subject"
  "$SQLITE_BIN" "$WOLFMUX_DATA/state/$(project_key "$1")/store.db" "SELECT sender||'|'||recipient||'|'||subject FROM msg ORDER BY id;" 2>/dev/null
}
tasks_of() { # <dir>
  "$SQLITE_BIN" "$WOLFMUX_DATA/state/$(project_key "$1")/store.db" "SELECT created_by||'|'||assignee||'|'||title FROM task ORDER BY id;" 2>/dev/null
}
tree_sum() { (cd "$WOLFMUX_DATA" && find . -type f | sort | xargs /bin/ls -l 2>/dev/null | /usr/bin/awk '{print $5, $NF}'); }

HOME_DIR="$WOLFMUX_DATA/cto/home"
P1="$WORK/p1"
P2="$WORK/p2"
PB="$WORK/pb"
new_repo "$HOME_DIR"
new_repo "$P1"
new_repo "$P2"
new_repo "$PB"

for d in "$HOME_DIR" "$P1" "$P2"; do
  load_at "$d"
  store_set_kind native
  store_native_ensure
done
load_at "$PB"
store_set_kind beads

load_at "$HOME_DIR"
add_agent cto lead lead
add_agent cto comms worker
load_at "$P1"
add_agent fe lead lead operator
add_agent fe worker1 worker
add_agent ops lead lead cto.lead
add_agent default lead lead operator
load_at "$P2"
add_agent x lead lead operator
load_at "$PB"
add_agent fe lead lead operator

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
  # the checksum only _cto_registry_write keeps (lib/cto-registry.sh); a stubbed A has none
  if type _cto_sum_text >/dev/null 2>&1; then
    _cto_sum_text "$WOLFMUX_DATA/cto/projects.json" "$WOLFMUX_DATA/cto/granted-keys" >"$WOLFMUX_DATA/cto/registry.sum"
  fi
  # and the change log that explains the keys (t53 fix 4): one reseal line naming them
  printf '2026-12-05T17:00:00Z\treseal\t%s\thuman\t\n' "$(printf '%s' "$keys" | /usr/bin/tr '\n' ',')" >"$WOLFMUX_DATA/cto/changes.log"
}
: >"$WOLFMUX_DATA/cto/team.json"
write_registry "p1=$P1" "pb=$PB"

. "$WOLFMUX_HOME/lib/cto-address.sh"

echo "== 1. cto_route_target"
load_at "$P1" fe
check "p1:fe.lead is an address" 'cto_route_target p1:fe.lead'
check "fe.lead is not" '! cto_route_target fe.lead'
check "a plain role is not" '! cto_route_target lead'
check "the human is not" '! cto_route_target human'
check "p1:lead (no team) is not" '! cto_route_target p1:lead'
check "p1:fe.Bad role is not" '! cto_route_target "p1:fe.bad role"'
check "cto inside granted p1" 'cto_route_target cto'
check "cto.comms inside granted p1" 'cto_route_target cto.comms'
load_at "$P2" x
check "cto inside p2 (not granted) is not" '! cto_route_target cto'
check "cto.comms inside p2 is not" '! cto_route_target cto.comms'
load_at "$HOME_DIR" cto
check "cto inside the CTO home is not (a local team there)" '! cto_route_target cto.lead'
check "but an address is, from the home" 'cto_route_target p1:fe.lead'

echo "== 2. remote send as cto.lead"
load_at "$HOME_DIR" cto
as_agent cto lead
home_state="$PROJECT_STATE"
: >"$ANNOUNCED"
out="$(cto_send_remote p1:fe.lead cto.lead "Fix tags" "the body" "")"
rc=$?
check "exit 0" '[ "$rc" -eq 0 ]'
check "prints p1:m<n>" 'case "$out" in p1:m[0-9]*) true ;; *) false ;; esac'
check "one message in p1 with sender cto and recipient fe.lead" '[ "$(msgs_of "$P1")" = "cto|fe.lead|Fix tags" ]'
check "nothing written in the home store" '[ -z "$(msgs_of "$HOME_DIR")" ]'
check "announced in p1, for fe.lead, by cto" '[ "$(cat "$ANNOUNCED")" = "$WOLFMUX_DATA/state/$(project_key "$P1")/teams/fe	fe.lead	cto" ] || [ "$(cut -f2,3 "$ANNOUNCED")" = "fe.lead	cto" ]'
cto_send_remote p1:fe.lead cto.lead "Again" "" "" >/dev/null
check "in this shell PROJECT_STATE is the home's after the call" '[ "$PROJECT_STATE" = "$home_state" ] && [ "$ROOT" = "$HOME_DIR" ] && [ "$TEAM" = cto ]'
out="$(cto_send_remote p2:x.lead cto.lead "No" "" "" 2>&1)"
rc=$?
check "p2 (not granted): exit 77" '[ "$rc" -eq 77 ]'
check "p2: says it is not granted" 'case "$out" in *"not granted"*) true ;; *) false ;; esac'
check "p2: nothing written" '[ -z "$(msgs_of "$P2")" ]'
out="$(cto_send_remote p1:nope.lead cto.lead "No" "" "" 2>&1)"
rc=$?
check "an agent that does not exist: exit 64" '[ "$rc" -eq 64 ]'
out="$(cto_send_remote p9:fe.lead cto.lead "No" "" "" 2>&1)"
rc=$?
check "an unknown project: exit 77" '[ "$rc" -eq 77 ]'
as_agent cto comms
out="$(cto_send_remote p1:fe.lead cto.comms "From comms" "" "")"
check "a CTO teammate: sender cto.comms" '[ "$(msgs_of "$P1" | tail -1)" = "cto.comms|fe.lead|From comms" ]'
as_agent cto lead
out="$(cto_send_remote p1:default.lead cto.lead "Default team" "" "")"
check "the default team: recipient is plain lead" '[ "$(msgs_of "$P1" | tail -1)" = "cto|lead|Default team" ]'
first="$(msgs_of "$P1" | head -1)"
out="$(cto_send_remote p1:fe.lead cto.lead "Threaded" "" "p1:m1")"
check "--re p1:m1 threads under m1 in p1" '[ "$("$SQLITE_BIN" "$WOLFMUX_DATA/state/$(project_key "$P1")/store.db" "SELECT reply_to FROM msg ORDER BY id DESC LIMIT 1;")" = 1 ]'
m1_parties="$("$SQLITE_BIN" "$WOLFMUX_DATA/state/$(project_key "$P1")/store.db" "SELECT sender||'|'||recipient FROM msg WHERE id=1;")"
before="$(msgs_of "$P1" | wc -l | tr -d ' ')"
as_agent cto comms
out="$(cto_send_remote p1:fe.lead cto.comms "Not mine" "" "p1:m1" 2>&1)"
rc=$?
check "t83: a CTO teammate that is no party to p1:m1 ($m1_parties) may not reply to it: exit 77, nothing written" \
  '[ "$rc" -eq 77 ] && [ "$(msgs_of "$P1" | wc -l | tr -d " ")" = "$before" ]'
as_agent cto lead
out="$(cto_send_remote p1:fe.lead cto.lead "Wrong re" "" "p2:m1" 2>&1)"
rc=$?
check "--re naming another project: exit 64" '[ "$rc" -eq 64 ]'

echo "== 3. as fe.lead of p1"
load_at "$P1" fe
as_agent fe lead
n_before="$(msgs_of "$P2" | wc -l | tr -d ' ')"
out="$(cto_send_remote p2:x.lead fe.lead "Sneak" "" "" 2>&1)"
rc=$?
check "p2:x.lead: exit 77" '[ "$rc" -eq 77 ]'
check "the refusal points at cto" 'case "$out" in *"teamctl send cto"*) true ;; *) false ;; esac'
out="$(cto_send_remote p1:ops.lead fe.lead "Own project by address" "" "" 2>&1)"
rc=$?
check "even its own project by address: exit 77" '[ "$rc" -eq 77 ]'
out="$(cto_send_remote cto fe.lead "t12 done" "merged" "")"
rc=$?
check "cto: exit 0" '[ "$rc" -eq 0 ]'
check "cto: prints cto:m<n>" 'case "$out" in cto:m[0-9]*) true ;; *) false ;; esac'
check "cto: written into the home store, sender p1:fe.lead, recipient cto.lead" '[ "$(msgs_of "$HOME_DIR" | tail -1)" = "p1:fe.lead|cto.lead|t12 done" ]'
check "after it, p1 is loaded again" '[ "$ROOT" = "$P1" ] && [ "$TEAM" = fe ]'
out="$(cto_send_remote cto.comms fe.lead "to comms" "" "")"
check "cto.comms: recipient cto.comms" '[ "$(msgs_of "$HOME_DIR" | tail -1)" = "p1:fe.lead|cto.comms|to comms" ]'
out="$(cto_send_remote cto.nobody fe.lead "to nobody" "" "" 2>&1)"
rc=$?
check "cto.nobody: exit 79 (t102: a clock tells a missing agent, which never heals, from 64 and 77, which can)" '[ "$rc" -eq 79 ]'
load_at "$P1" default
as_agent default lead
out="$(cto_send_remote cto lead "from default" "" "")"
check "the default team's lead: sender p1:default.lead" '[ "$(msgs_of "$HOME_DIR" | tail -1)" = "p1:default.lead|cto.lead|from default" ]'
load_at "$P1" fe
CALLER_RESOLVED=1 CALLER_TEAM=fe CALLER_ROLE=lead CALLER_NOT_HERE="not in its pane"
out="$(cto_send_remote cto fe.lead "unproven" "" "" 2>&1)"
rc=$?
check "an unproven caller: exit 77" '[ "$rc" -eq 77 ]'
load_at "$P2" x
as_agent x lead
out="$(cto_send_remote cto x.lead "from p2" "" "" 2>&1)"
rc=$?
check "cto from p2 (not granted): refused" '[ "$rc" -ne 0 ]'
check "nothing from p2 in the home store" '! msgs_of "$HOME_DIR" | grep -q "^p2:"'

echo "== 4. remote task"
load_at "$HOME_DIR" cto
as_agent cto lead
out="$(cto_task_remote p1:fe.worker1 cto.lead 2 "Do it" "body" 2>&1)"
rc=$?
check "to a worker: exit 77" '[ "$rc" -eq 77 ]'
check "the refusal names the lead" 'case "$out" in *"p1:fe.lead"*) true ;; *) false ;; esac'
check "nothing written" '[ -z "$(tasks_of "$P1")" ]'
out="$(cto_task_remote p1:fe.lead cto.lead 2 "Fix tags" "the desc")"
rc=$?
check "to the lead: exit 0" '[ "$rc" -eq 0 ]'
check "prints p1:t<n>" 'case "$out" in p1:t[0-9]*) true ;; *) false ;; esac'
check "a task in p1, creator cto, assigned fe.lead" '[ "$(tasks_of "$P1")" = "cto|fe.lead|Fix tags" ]'
check "home is loaded again" '[ "$ROOT" = "$HOME_DIR" ]'
out="$(cto_task_remote p1:fe.lead cto.lead 9 "Bad prio" "" 2>&1)"
rc=$?
check "a bad priority: exit 64" '[ "$rc" -eq 64 ]'
out="$(cto_task_remote p2:x.lead cto.lead 2 "No" "" 2>&1)"
rc=$?
check "to p2 (not granted): exit 77" '[ "$rc" -eq 77 ]'
as_agent cto comms
out="$(cto_task_remote p1:fe.lead cto.comms 2 "From comms" "" 2>&1)"
rc=$?
check "a CTO teammate may not assign: exit 77" '[ "$rc" -eq 77 ]'
load_at "$P1" fe
as_agent fe lead
out="$(cto_task_remote cto fe.lead 2 "Up" "" 2>&1)"
rc=$?
check "a task to cto from a project: exit 77, by message instead" '[ "$rc" -eq 77 ] && case "$out" in *"teamctl send cto"*) true ;; *) false ;; esac'

echo "== 5. a Beads project"
load_at "$HOME_DIR" cto
as_agent cto lead
before="$(tree_sum)"
out="$(cto_send_remote pb:fe.lead cto.lead "Hi" "" "" 2>&1)"
rc=$?
check "send: refused" '[ "$rc" -ne 0 ]'
check "send: the refusal line" '[ "$out" = "error: project '"'"'pb'"'"' uses Beads; the CTO reaches native stores only (teamctl store native moves it)" ] || case "$out" in *"project '"'"'pb'"'"' uses Beads; the CTO reaches native stores only (teamctl store native moves it)"*) true ;; *) false ;; esac'
out="$(cto_task_remote pb:fe.lead cto.lead 2 "Hi" "" 2>&1)"
rc=$?
check "task: refused with the same line" '[ "$rc" -ne 0 ] && case "$out" in *"uses Beads"*) true ;; *) false ;; esac'
check "nothing written anywhere" '[ "$(tree_sum)" = "$before" ]'
check "home is loaded again" '[ "$ROOT" = "$HOME_DIR" ]'

echo "== 6. cto_may_manage"
load_at "$P1" fe
as_agent cto lead
check "task lead" 'cto_may_manage task lead'
check "task to a worker: no" '! cto_may_manage task worker1'
for c in spawn policy approve deny; do
  check "$c: never" '! cto_may_manage '"$c"' lead'
done
check "cto grant: never" '! cto_may_manage "cto grant"'
# verify accept reopen: only on a task the CTO created
load_at "$P1" fe
cto_tid="$(store_task_create cto fe.lead 2 "CTO's" "")"
own_tid="$(store_task_create fe.lead fe.worker1 2 "lead's" "")"
for c in verify accept reopen; do
  check "$c on a task by cto" 'cto_may_manage '"$c"' "$cto_tid"'
  check "$c on a task by fe.lead: no" '! cto_may_manage '"$c"' "$own_tid"'
done
# fe: founded by the human, lead not running: the steward's three powers
rm -f "$PROJECT_STATE/steward.jsonl"
check "restart lead (human-founded, lead stopped)" 'cto_may_manage restart lead'
check "the act is written to steward.jsonl by cto.lead" 'grep -q "\"steward\":\"cto.lead\"" "$PROJECT_STATE/steward.jsonl"'
STEWARD_RECORDED="" STEWARD_ACTING=""
check "model lead" 'cto_may_manage model lead'
check "stop worker1" 'cto_may_manage stop worker1'
check "restart worker1: no" '! cto_may_manage restart worker1'
check "remove (founder command, human founder): no" '! cto_may_manage remove worker1'
check "destroy: no" '! cto_may_manage destroy'
team_lead_running() { return 0; }
check "restart lead while the lead runs: no" '! cto_may_manage restart lead'
check "stop while the lead runs: no" '! cto_may_manage stop worker1'
check "task lead while the lead runs: still yes" 'cto_may_manage task lead'
# ops: founded by cto.lead
load_at "$P1" ops
check "destroy of a team cto.lead founded, lead running: no" '! cto_may_manage destroy'
team_lead_running() { return 1; }
for c in restart stop remove destroy finish model; do
  check "$c of a team cto.lead founded, lead stopped" 'cto_may_manage '"$c"' lead'
done
check "spawn there: still never" '! cto_may_manage spawn worker'
check "policy there: still never" '! cto_may_manage policy'
# who
load_at "$P1" fe
as_agent cto comms
check "a CTO teammate: no" '! cto_may_manage task lead'
as_agent fe lead
check "fe.lead itself: no (require_manager decides as today)" '! cto_may_manage task lead'
as_human
check "the human: no (require_manager decides as today)" '! cto_may_manage task lead'
as_agent cto lead
CALLER_NOT_HERE="not in its pane"
check "an unproven cto.lead: no" '! (cto_may_manage task lead)'
as_agent cto lead
load_at "$P2" x
check "in p2 (not granted): no" '! cto_may_manage task lead'
load_at "$HOME_DIR" cto
check "in the home: no (it is its own team there)" '! cto_may_manage restart lead'

echo "== 6b. cto_start_permitted"
load_at "$P1" newteam
as_agent cto lead
check "a team that does not exist yet: cto.lead" '[ "$(cto_start_permitted)" = cto.lead ]'
load_at "$P1" fe
check "an existing team: refused" '! cto_start_permitted 2>/dev/null'
load_at "$P2" newteam
check "in p2 (not granted): refused" '! cto_start_permitted 2>/dev/null'
load_at "$P1" newteam
as_agent cto comms
check "a CTO teammate: refused" '! cto_start_permitted 2>/dev/null'

echo "== 6c. cto_caller_session and cto_managed_targets"
load_at "$P1" fe
CALLER_TEAM=cto
check "the CTO team: the CTO session" '[ "$(cto_caller_session)" = wolfmux-cto ]'
load_at "$P2" fe
CALLER_TEAM=cto
check "the CTO team in p2 (not granted): empty (fix 8)" '[ -z "$(cto_caller_session)" ] && ! cto_caller_session'
load_at "$HOME_DIR" cto
CALLER_TEAM=cto
check "the CTO team in its home: the CTO session" '[ "$(cto_caller_session)" = wolfmux-cto ]'
load_at "$P1" fe
CALLER_TEAM=fe
check "another team: empty" '[ -z "$(cto_caller_session)" ]'
check "managed targets: one line per granted project" '[ "$(cto_managed_targets)" = "p1	$P1
pb	$PB" ]'

echo "== 7. cto_project_arg"
cd "$WORK" || exit 1
unset WOLFMUX_ROOT
as_agent cto lead
check "as cto.lead: p1 sets WOLFMUX_ROOT" 'cto_project_arg p1 && [ "$WOLFMUX_ROOT" = "$P1" ]'
unset WOLFMUX_ROOT
as_human
# t53 #10: with a CTO, no role is the human only when operator_is_human agrees (stubbed here)
operator_is_human() { return 0; }
check "as the human: p1 sets WOLFMUX_ROOT" 'cto_project_arg p1 && [ "$WOLFMUX_ROOT" = "$P1" ]'
unset WOLFMUX_ROOT
operator_is_human() { OPERATOR_WHY="it runs inside a Wolfmux pane (stub)"; return 1; }
out="$( (cto_project_arg p1) 2>&1)"
rc=$?
check "t53 #10: no role, but not the human's process: exit 77, WOLFMUX_ROOT not set" '[ "$rc" -eq 77 ] && printf %s "$out" | grep -q "does not look like the human" && [ -z "${WOLFMUX_ROOT:-}" ]'
unset -f operator_is_human
check "t53 #10: ... and without lib/operator.sh: 77 (fail closed)" '(cto_project_arg p1) >/dev/null 2>&1; [ $? -eq 77 ]'
unset WOLFMUX_ROOT
as_agent fe lead
out="$( (cto_project_arg p1) 2>&1)"
rc=$?
check "as fe.lead: exit 77" '[ "$rc" -eq 77 ]'
check "as fe.lead: WOLFMUX_ROOT not set" '[ -z "${WOLFMUX_ROOT:-}" ]'
as_agent cto lead
out="$( (cto_project_arg p2) 2>&1)"
rc=$?
check "p2 (not granted): exit 64" '[ "$rc" -eq 64 ]'
out="$( (cto_project_arg "../x") 2>&1)"
rc=$?
check "a bad name: exit 64" '[ "$rc" -eq 64 ]'

echo "== 7b. cto_enter / cto_leave, --parent, cto_after_start"
load_at "$HOME_DIR" cto
as_agent cto lead
home_state="$PROJECT_STATE"
check "cto_enter p1 fe" 'cto_enter p1 fe && [ "$ROOT" = "$P1" ] && [ "$TEAM" = fe ] && [ "$STATE_DIR" = "$WOLFMUX_DATA/state/$(project_key "$P1")/teams/fe" ]'
cto_enter p1 fe >/dev/null 2>&1
rc=$?
check "a second cto_enter while switched: exit 3" '[ "$rc" -eq 3 ]'
check "cto_leave: back to the home" 'cto_leave && [ "$PROJECT_STATE" = "$home_state" ] && [ "$TEAM" = cto ]'
check "cto_leave again: 1" '! cto_leave'
check "cto_enter of an unknown name: 1" '! cto_enter nope'
check "cto_enter of a bad name: 1" '! cto_enter "../x"'
check "the project name cto is reserved (fix 10)" '! _cto_valid_project cto && ! cto_enter cto'
/bin/ln -s "$P1" "$WORK/p1-link"
check "cto_enter loads the real path of a symlinked root (fix 10)" '( cto_project_root() { printf "%s\n" "$WORK/p1-link"; }; cto_enter p1 fe && [ "$ROOT" = "$P1" ] && [ "$PROJECT_KEY" = "$(project_key "$P1")" ] )'
cto_enter pb fe >/dev/null 2>&1
rc=$?
check "cto_enter of a Beads project: 78, and switched back" '[ "$rc" -eq 78 ] && [ "$PROJECT_STATE" = "$home_state" ]'
out="$(cto_task_remote p1:fe.lead cto.lead 2 "Bad parent" "" "x9" 2>&1)"
rc=$?
check "--parent x9: exit 64" '[ "$rc" -eq 64 ]'
out="$(cto_task_remote p1:fe.lead cto.lead 2 "With parent" "" "cto:t1")"
rc=$?
check "--parent cto:t1: written" '[ "$rc" -eq 0 ] && tasks_of "$P1" | grep -q "^cto|fe.lead|With parent$"'
load_at "$P1" ops
PRESET=""
preset_apply() { PRESET="$1"; }
check "after a start of a team cto.lead founded: the delivery preset" 'cto_after_start && [ "$PRESET" = delivery ]'
PRESET=""
load_at "$P1" fe
check "after a start of a team the human founded: nothing" '! cto_after_start && [ -z "$PRESET" ]'
unset -f preset_apply

echo "== 8. no CTO"
/bin/rm -f "$WOLFMUX_DATA/cto/team.json"
load_at "$HOME_DIR" cto
as_agent cto lead
before="$(tree_sum)"
check "route_target p1:fe.lead: 1" '! cto_route_target p1:fe.lead'
load_at "$P1" fe
check "route_target cto: 1" '! cto_route_target cto'
check "send_remote: 1, prints nothing" '[ -z "$(cto_send_remote p1:fe.lead cto.lead s b "" 2>&1)" ] && ! cto_send_remote p1:fe.lead cto.lead s b ""'
check "task_remote: 1, prints nothing" '[ -z "$(cto_task_remote p1:fe.lead cto.lead 2 t d 2>&1)" ] && ! cto_task_remote p1:fe.lead cto.lead 2 t d'
check "cto_enter: 1" '! cto_enter p1 fe'
check "cto_leave: 1" '! cto_leave'
check "project_arg: 1, prints nothing" '[ -z "$( (cto_project_arg p1) 2>&1)" ] && ! (cto_project_arg p1)'
check "may_manage: 1" '! cto_may_manage task lead'
check "start_permitted: 1, prints nothing" '[ -z "$(cto_start_permitted 2>&1)" ] && ! cto_start_permitted'
CALLER_TEAM=cto
check "caller_session: 1, prints nothing" '[ -z "$(cto_caller_session 2>&1)" ] && ! cto_caller_session'
check "managed_targets: 1, prints nothing" '[ -z "$(cto_managed_targets 2>&1)" ] && ! cto_managed_targets'
load_at "$P1" ops
check "after_start: 1" '! cto_after_start'
check "nothing was written" '[ "$(tree_sum)" = "$before" ]'

echo
printf '%d passed, %d failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]

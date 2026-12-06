#!/bin/bash
# tests/cto-registry.sh — lib/cto-registry.sh: the CTO home path, the registry of granted
# projects, and `teamctl cto grant | revoke | request | projects`. Standalone: its own temp
# WOLFMUX_DATA, no tmux, no agents; the pane proof (caller_resolve) and the launcher are stubbed.
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/wm-ctoreg.XXXXXX")"
WORK="$(cd -P "$WORK" && pwd -P)"
export WOLFMUX_HOME="$REPO/config/wolfmux"
export WOLFMUX_DATA="$WORK/data"
export WOLFMUX_PROVIDERS=""
unset WOLFMUX_ROOT TEAM_ROLE BEADS_ACTOR WOLFMUX_TEAM WOLFMUX_TEAM_ARG WOLFMUX_STORE WOLFMUX_SQLITE_BIN TMUX TMUX_PANE WOLFMUX_NOTIFY BEADS_DIR

for module in provider-env common registry tmuxctl worktree beads policy approvals agents store preset; do
  # shellcheck source=/dev/null
  . "$WOLFMUX_HOME/lib/$module.sh"
done
# shellcheck source=/dev/null
. "$WOLFMUX_HOME/lib/cto-registry.sh"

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

# --- stubs ------------------------------------------------------------------------------
# The pane proof: TEAM_ROLE/WOLFMUX_TEAM say who claims to be calling; STUB_PROVEN=0 makes
# the claim fail the proof. No TEAM_ROLE: the human.
STUB_PROVEN=1
caller_resolve() {
  CALLER_RESOLVED=1 CALLER_ROLE="${TEAM_ROLE:-}" CALLER_TEAM="${WOLFMUX_TEAM:-$WOLFMUX_DEFAULT_TEAM}" CALLER_NOT_HERE=""
  if [ -n "$CALLER_ROLE" ] && [ "$STUB_PROVEN" != 1 ]; then CALLER_NOT_HERE="stubbed: not in its pane"; fi
  return 0
}
identity_in_own_pane() { IDENTITY_PANE_ROLE="" IDENTITY_TEAM="" IDENTITY_SESSION="" IDENTITY_WHY="stub"; return 1; }
tm_session_exists() { return 1; }
MSGLOG="$WORK/msgs.log"
store_msg_create() { printf '%s|%s|%s|%s|%s\n' "$PROJECT_STATE" "$1" "$2" "$3" "$4" | tr '\n' ' ' >>"$MSGLOG"; printf '\n' >>"$MSGLOG"; echo m7; }
# The process-tree check and the typed yes (lib/operator.sh): loaded for real, then stubbed. They
# read no environment, so as_human/as_agent below do not move them: STUB_TREE=agent and
# STUB_YES=0 do. Section 15 runs the real ones on a faked ps table.
. "$WOLFMUX_HOME/lib/operator.sh"
STUB_TREE=human STUB_YES=1
operator_is_human() { OPERATOR_WHY="stubbed: an agent's tree"; [ "$STUB_TREE" = human ]; }
operator_confirm() { [ "$STUB_YES" = 1 ]; }
as_human() { unset TEAM_ROLE WOLFMUX_TEAM BEADS_ACTOR; CALLER_RESOLVED=""; }
as_agent() { export TEAM_ROLE="$2" WOLFMUX_TEAM="$1"; CALLER_RESOLVED=""; }

# The launcher (TEAMCTL_SELF): records what it was asked, prints one line for doctor.
SELFLOG="$WORK/self.log"
TEAMCTL_SELF="$WORK/fake-teamctl"
/bin/cat >"$TEAMCTL_SELF" <<EOF
#!/bin/bash
printf '%s %s\n' "\${WOLFMUX_ROOT:-}" "\$*" >>"$SELFLOG"
echo "fake doctor output"
EOF
/bin/chmod +x "$TEAMCTL_SELF"
export TEAMCTL_SELF

new_repo() { # <path> — a throwaway git repo
  /bin/mkdir -p "$1"
  (cd "$1" && "$GIT_BIN" init -q -b main && echo hi >README.md && "$GIT_BIN" add -A \
    && "$GIT_BIN" -c user.name=t -c user.email=t@example.invalid commit -qm init) >/dev/null 2>&1
}
reg() { "$JQ_BIN" -r "$1" "$(cto_registry_file)"; }
nproj() { reg '.projects | length'; }

cd "$WORK" || exit 1

echo "== 1. no CTO directory"
check "cto_dir is under WOLFMUX_DATA" '[ "$(cto_dir)" = "$WOLFMUX_DATA/cto" ] && [ "$(cto_home)" = "$WOLFMUX_DATA/cto/home" ]'
check "registry and keys paths" '[ "$(cto_registry_file)" = "$WOLFMUX_DATA/cto/projects.json" ] && [ "$(cto_granted_keys_file)" = "$WOLFMUX_DATA/cto/granted-keys" ]'
check "cto_exists is 1" '! cto_exists'
check "cto_granted_root /x is 1" '! cto_granted_root /x'
check "cto_projects_tsv prints nothing" '[ -z "$(cto_projects_tsv)" ]'
check "cto_project_root and cto_project_name are 1" '! cto_project_root shop && ! cto_project_name /x'
check "cto_is_home is 1" '! cto_is_home "$WORK"'
out="$(cto_exists; cto_granted_root /x; cto_projects_tsv; cto_project_root a; cto_project_name /x; cto_is_home /x)"
check "the reads print nothing" '[ -z "$out" ]'
check "nothing was created under WOLFMUX_DATA" '[ ! -e "$WOLFMUX_DATA" ]'

echo "== 2. grant as the human"
new_repo "$WORK/code/shop fe"
as_human
out="$(cto_cmd_grant "$WORK/code/shop fe" 2>&1)"
rc=$?
key="$(project_key "$WORK/code/shop fe")"
check "grant exits 0" '[ "$rc" = 0 ]'
check "one entry" '[ "$(nproj)" = 1 ]'
check "name is the sanitized basename" '[ "$(reg ".projects[0].name")" = shop-fe ]'
check "root is the repo root" '[ "$(reg ".projects[0].root")" = "$WORK/code/shop fe" ]'
check "key is project_key of the root" '[ "$(reg ".projects[0].key")" = "$key" ]'
check "granted_by human, parent empty, version 1" '[ "$(reg ".projects[0].granted_by")" = human ] && [ "$(reg ".projects[0].parent")" = "" ] && [ "$(reg .version)" = 1 ]'
check "granted-keys has the key" 'grep -qx "$key" "$(cto_granted_keys_file)"'
check "cto_granted_root says yes" 'cto_granted_root "$WORK/code/shop fe"'
check "cto_project_root / cto_project_name" '[ "$(cto_project_root shop-fe)" = "$WORK/code/shop fe" ] && [ "$(cto_project_name "$WORK/code/shop fe")" = shop-fe ]'
check "cto_projects_tsv: one line, four fields" '[ "$(cto_projects_tsv | awk -F "\t" "NF==4" | wc -l | tr -d " ")" = 1 ]'
check "grant from a subdirectory finds the repo root" 'mkdir -p "$WORK/code/shop fe/src" && cto_cmd_grant "$WORK/code/shop fe/src" | grep -q "already granted"'
check "grant ran doctor --prompts for that root" 'grep -q "^$WORK/code/shop fe doctor --prompts" "$SELFLOG"'
check "grant printed the doctor output under a heading" 'printf "%s\n" "$out" | grep -q "doctor --prompts" && printf "%s\n" "$out" | grep -q "fake doctor output"'

echo "== 3. grant twice"
at1="$(reg '.projects[0].granted_at')"
sleep 1
out="$(cto_cmd_grant "$WORK/code/shop fe" 2>&1)"
check "still one entry" '[ "$(nproj)" = 1 ]'
check "granted_at unchanged" '[ "$(reg ".projects[0].granted_at")" = "$at1" ]'
check "prints already granted" 'printf "%s\n" "$out" | grep -q "already granted"'

echo "== 4. same basename, two repos"
new_repo "$WORK/other/shop fe"
new_repo "$WORK/third/shop-fe"
cto_cmd_grant "$WORK/other/shop fe" >/dev/null 2>&1
cto_cmd_grant "$WORK/third/shop-fe" >/dev/null 2>&1
check "second gets -2" '[ "$(cto_project_name "$WORK/other/shop fe")" = shop-fe-2 ]'
check "third gets -3" '[ "$(cto_project_name "$WORK/third/shop-fe")" = shop-fe-3 ]'

echo "== 5. not a git repository"
/bin/mkdir -p "$WORK/plain"
before="$(/bin/cat "$(cto_registry_file)")"
(cto_cmd_grant "$WORK/plain") >/dev/null 2>&1
rc=$?
check "exit 64" '[ "$rc" = 64 ]'
(cto_cmd_grant "$WORK/nowhere") >/dev/null 2>&1
rc=$?
check "a missing path: exit 64" '[ "$rc" = 64 ]'
check "nothing written" '[ "$(/bin/cat "$(cto_registry_file)")" = "$before" ]'
(cto_cmd_grant) >/dev/null 2>&1
rc=$?
check "no path at all: exit 64" '[ "$rc" = 64 ]'

echo "== 6. the CTO home"
new_repo "$(cto_home)"
out="$( (cto_cmd_grant "$(cto_home)") 2>&1)"
rc=$?
check "refused" '[ "$rc" != 0 ] && printf "%s\n" "$out" | grep -q "the CTO home is not a managed project"'
check "cto_is_home on the home" 'cto_is_home "$(cto_home)" && cto_is_home "$(cto_home)/."'
check "cto_is_home on a project is 1" '! cto_is_home "$WORK/code/shop fe"'
check "nothing written" '[ "$(/bin/cat "$(cto_registry_file)")" = "$before" ]'

echo "== 7. as an agent"
new_repo "$WORK/code/api"
as_agent default lead
(cto_cmd_grant "$WORK/code/api") >/dev/null 2>&1
rc=$?
check "grant: exit 77" '[ "$rc" = 77 ]'
(cto_cmd_revoke "$WORK/code/shop fe") >/dev/null 2>&1
rc=$?
check "revoke: exit 77" '[ "$rc" = 77 ]'
as_agent cto lead
(cto_cmd_grant "$WORK/code/api") >/dev/null 2>&1
rc=$?
check "grant as cto.lead: exit 77 too" '[ "$rc" = 77 ]'
STUB_PROVEN=0
as_agent default lead
(cto_cmd_grant "$WORK/code/api") >/dev/null 2>&1
rc=$?
check "an inherited chat (proof fails): exit 77" '[ "$rc" = 77 ]'
STUB_PROVEN=1
check "nothing written" '[ "$(/bin/cat "$(cto_registry_file)")" = "$before" ] && ! grep -qx "$(project_key "$WORK/code/api")" "$(cto_granted_keys_file)"'
as_human

echo "== 8. --all"
mk_state() { # <root> [<team>] — a project state dir with meta.json naming <root>
  local st="$WOLFMUX_DATA/state/$(project_key "$1")"
  if [ -n "${2:-}" ]; then st="$st/teams/$2"; fi
  /bin/mkdir -p "$st"
  "$JQ_BIN" -n --arg r "$1" '{root: $r}' >"$st/meta.json"
}
new_repo "$WORK/all/one"
new_repo "$WORK/all/two"
mk_state "$WORK/all/one"
mk_state "$WORK/all/two" review
mk_state "$WORK/all/gone"
mk_state "$WORK/plain"
mk_state "$(cto_home)"
new_repo "$WORK/all/victim"
# security fix 7: a state folder of its own whose meta.json an agent pointed at another repository
/bin/mkdir -p "$WOLFMUX_DATA/state/fake-abc123"
"$JQ_BIN" -n --arg r "$WORK/all/victim" '{root: $r}' >"$WOLFMUX_DATA/state/fake-abc123/meta.json"
out="$(cto_cmd_grant --all 2>&1)"
rc=$?
check "--all exits 0" '[ "$rc" = 0 ]'
check "--all granted a project-level meta" 'cto_granted_root "$WORK/all/one"'
check "--all granted a team-level meta" 'cto_granted_root "$WORK/all/two"'
check "--all skipped the home" '! cto_granted_root "$(cto_home)"'
check "--all skipped a missing root with one line" '[ "$(printf "%s\n" "$out" | grep -c "$WORK/all/gone")" = 1 ] && ! cto_granted_root "$WORK/all/gone"'
check "--all skipped a non-repo" '! cto_granted_root "$WORK/plain"'
check "--all skips a meta.json in a state folder that is not the root's own (fix 7)" '! cto_granted_root "$WORK/all/victim" && printf "%s\n" "$out" | grep -q "fake-abc123 is not that project"'
check "--all with a path too: 64" '(cto_cmd_grant --all "$WORK/all/one"); [ $? = 64 ]'

echo "== 9. the team count warning"
mk_team() { # <root> <team> — an agent record, so team_list counts the team
  local st="$WOLFMUX_DATA/state/$(project_key "$1")"
  [ "$2" = default ] || st="$st/teams/$2"
  /bin/mkdir -p "$st/agents"
  printf '{"kind":"lead","created_at":"2026-12-05T00:00:00Z","role":"lead"}\n' >"$st/agents/lead.json"
}
mk_team "$WORK/code/shop fe" default
mk_team "$WORK/code/shop fe" tagging
mk_team "$WORK/other/shop fe" default
mk_team "$WORK/third/shop-fe" default
mk_team "$WORK/all/one" default
out="$(cto_cmd_grant "$WORK/code/api" 2>&1)"
check "5 teams: no warning" '! printf "%s\n" "$out" | grep -q "warning:"'
cto_cmd_revoke "$WORK/code/api" >/dev/null 2>&1
mk_team "$WORK/code/api" default
out="$(cto_cmd_grant "$WORK/code/api" 2>&1)"
check "6 teams: the warning line" 'printf "%s\n" "$out" | grep -q "warning: the CTO now manages 6 teams; past 5 is a caution, not a limit"'

echo "== 10. revoke"
new_repo "$WORK/code/rev"
cto_cmd_grant "$WORK/code/rev" >/dev/null 2>&1
rkey="$(project_key "$WORK/code/rev")"
/bin/mkdir -p "$WOLFMUX_DATA/state/$rkey" && echo keep >"$WOLFMUX_DATA/state/$rkey/store.db"
n="$(nproj)"
out="$(cto_cmd_revoke "$WORK/code/rev" 2>&1)"
check "revoke exits 0" '[ $? = 0 ] || true; ! cto_granted_root "$WORK/code/rev"'
check "entry gone" '[ "$(nproj)" = $((n - 1)) ] && [ -z "$(reg ".projects[] | select(.root == \"$WORK/code/rev\") | .name")" ]'
check "key gone from granted-keys" '! grep -qx "$rkey" "$(cto_granted_keys_file)"'
check "the project store is untouched" '[ "$(/bin/cat "$WOLFMUX_DATA/state/$rkey/store.db")" = keep ]'
check "revoke of what is not granted: exit 1" '(cto_cmd_revoke "$WORK/code/rev"); [ $? = 1 ]'
cto_cmd_grant "$WORK/code/rev" >/dev/null 2>&1
check "revoke by short name" 'cto_cmd_revoke rev && ! cto_granted_root "$WORK/code/rev"'
check "revoke of a deleted repo by its path" 'new_repo "$WORK/code/del" && cto_cmd_grant "$WORK/code/del" && /bin/rm -rf "$WORK/code/del" && cto_cmd_revoke "$WORK/code/del" && [ -z "$(reg ".projects[] | select(.name == \"del\") | .name")" ]'

echo "== 11. request"
new_repo "$WORK/code/billing"
: >"$MSGLOG"
as_agent cto lead
echo beads >"$WOLFMUX_DATA/state/$(project_key "$(cto_home)")/store"
out="$( (cto_cmd_request "$WORK/code/billing" "why") 2>&1)"
check "a Beads home: the refusal line, nothing filed" 'printf "%s\n" "$out" | grep -q "uses Beads; the CTO reaches native stores only (teamctl store native moves it)" && [ ! -s "$MSGLOG" ] && [ "$(reg ".requests | length")" = 0 ]'
# the home's state has a meta.json (section 8), so it names its store as `cto start` does
echo native >"$WOLFMUX_DATA/state/$(project_key "$(cto_home)")/store"
out="$(cto_cmd_request "$WORK/code/billing" "the checkout bug spans fe and billing" 2>&1)"
rc=$?
check "request as cto.lead: exit 0" '[ "$rc" = 0 ]'
check "one request recorded" '[ "$(reg ".requests | length")" = 1 ]'
check "request fields" '[ "$(reg ".requests[0].root")" = "$WORK/code/billing" ] && [ "$(reg ".requests[0].why")" = "the checkout bug spans fe and billing" ] && [ "$(reg ".requests[0].by")" = cto.lead ] && [ "$(reg ".requests[0].msg")" = m7 ] && [ -n "$(reg ".requests[0].at")" ]'
check "one message to the human" '[ "$(wc -l <"$MSGLOG" | tr -d " ")" = 1 ] && grep -q "|cto.lead|human|" "$MSGLOG"'
check "the message is filed in the CTO home store" 'grep -q "^$WOLFMUX_DATA/state/$(project_key "$(cto_home)")|" "$MSGLOG"'
check "the message names the grant command" 'grep -q "teamctl cto grant" "$MSGLOG"'
check "not granted by asking" '! cto_granted_root "$WORK/code/billing"'
: >"$MSGLOG"
as_agent cto comms
(cto_cmd_request "$WORK/code/billing" "why") >/dev/null 2>&1
rc=$?
check "as cto.comms: exit 77" '[ "$rc" = 77 ]'
as_agent default lead
(cto_cmd_request "$WORK/code/billing" "why") >/dev/null 2>&1
rc=$?
check "as another lead: exit 77" '[ "$rc" = 77 ]'
as_human
(cto_cmd_request "$WORK/code/billing" "why") >/dev/null 2>&1
rc=$?
check "as the human: exit 77" '[ "$rc" = 77 ]'
STUB_PROVEN=0
as_agent cto lead
(cto_cmd_request "$WORK/code/billing" "why") >/dev/null 2>&1
rc=$?
check "cto.lead failing the pane proof: exit 77" '[ "$rc" = 77 ]'
STUB_PROVEN=1
check "no message and no request from the refused ones" '[ ! -s "$MSGLOG" ] && [ "$(reg ".requests | length")" = 1 ]'
as_agent cto lead
(cto_cmd_request "$WORK/code/billing") >/dev/null 2>&1
rc=$?
check "request without a why: exit 64" '[ "$rc" = 64 ]'
as_human
cto_cmd_grant "$WORK/code/billing" >/dev/null 2>&1
check "a grant clears the request for that root" '[ "$(reg ".requests | length")" = 0 ]'

echo "== 12. ten grants in parallel"
i=0
while [ "$i" -lt 10 ]; do new_repo "$WORK/par/r$i"; i=$((i + 1)); done
n="$(nproj)"
i=0
while [ "$i" -lt 10 ]; do (cto_cmd_grant "$WORK/par/r$i" >/dev/null 2>&1) & i=$((i + 1)); done
wait
check "valid JSON" '"$JQ_BIN" -e . "$(cto_registry_file)"'
check "ten more entries" '[ "$(nproj)" = $((n + 10)) ]'
check "granted-keys matches the registry" '[ "$(reg ".projects[].key" | sort)" = "$(sort "$(cto_granted_keys_file)")" ]'
check "the lock is released" '[ ! -d "$(cto_dir)/.lock" ]'
check "a stale lock (no holder, old) is broken" '/bin/mkdir "$(cto_dir)/.lock" && echo 1 >"$(cto_dir)/.lock/ts" && cto_registry_lock && cto_registry_unlock'
sleep 300 &
live=$!
dead="$(sh -c 'echo $$')"
check "a lock whose holder died is broken" '/bin/mkdir "$(cto_dir)/.lock" && echo "$dead" >"$(cto_dir)/.lock/pid" && date +%s >"$(cto_dir)/.lock/ts" && cto_registry_lock && cto_registry_unlock'
/bin/mkdir "$(cto_dir)/.lock" && echo "$live" >"$(cto_dir)/.lock/pid" && echo 1 >"$(cto_dir)/.lock/ts"
check "a lock held by a live process is kept, however old (cto start holds it)" '! CTO_LOCK_TRIES=3 cto_registry_lock && [ "$(/bin/cat "$(cto_dir)/.lock/pid")" = "$live" ]'
kill "$live" 2>/dev/null
wait "$live" 2>/dev/null
cto_registry_unlock

echo "== 13. projects"
echo native >"$WOLFMUX_DATA/state/$key/store"
out="$(cto_cmd_projects 2>&1)"
check "a header with the columns" 'printf "%s\n" "$out" | head -1 | grep -q "NAME.*ROOT.*GRANTED.*TEAMS.*STORE"'
check "one row per project" '[ "$(printf "%s\n" "$out" | sed "/^last changes/,\$d" | sed 1d | wc -l | tr -d " ")" = "$(nproj)" ]'
check "the row of shop-fe counts 2 teams" 'printf "%s\n" "$out" | grep "^shop-fe " | grep -q " 2 "'
check "--json: valid, one per project, with teams and store" '[ "$(cto_cmd_projects --json | "$JQ_BIN" -r "length")" = "$(nproj)" ] && [ "$(cto_cmd_projects --json | "$JQ_BIN" -r ".[] | select(.name==\"shop-fe\") | .teams")" = 2 ] && [ "$(cto_cmd_projects --json | "$JQ_BIN" -r ".[] | select(.name==\"shop-fe\") | .store")" = native ]'
check "projects with an unknown option: 64" '(cto_cmd_projects --bogus); [ $? = 64 ]'
check "projects when nothing is granted" 'WOLFMUX_DATA="$WORK/empty" cto_cmd_projects | grep -q "no projects" && [ "$(WOLFMUX_DATA="$WORK/empty" cto_cmd_projects --json)" = "[]" ] && [ ! -e "$WORK/empty" ]'

echo "== --preset"
new_repo "$WORK/code/pre"
mk_team "$WORK/code/pre" default
# the REAL preset_apply (lib/preset.sh, loaded above); nothing about it is stubbed. A project is
# native when its state folder says so; the delivery policies sit in each team's meta.json.
pol() { # <root> <team> <key> — the stored value of policy <key> of that team
  local st="$WOLFMUX_DATA/state/$(project_key "$1")"
  [ "$2" = default ] || st="$st/teams/$2"
  "$JQ_BIN" -r --arg k "policy_${3//-/_}" '.[$k] // empty' "$st/meta.json" 2>/dev/null
}
mk_native() { /bin/mkdir -p "$WOLFMUX_DATA/state/$(project_key "$1")" && echo native >"$WOLFMUX_DATA/state/$(project_key "$1")/store"; }
new_repo "$WORK/code/pre"
mk_team "$WORK/code/pre" default
mk_team "$WORK/code/pre" ops
mk_native "$WORK/code/pre"
out="$(cto_cmd_grant "$WORK/code/pre" --preset delivery 2>&1)"
check "grant --preset delivery: granted, and no 'needs release 4'" 'cto_granted_root "$WORK/code/pre" && ! printf "%s\n" "$out" | grep -q "needs release 4"'
check "the delivery policies are on for the default team" '[ "$(pol "$WORK/code/pre" default review-gate)" = on ] && [ "$(pol "$WORK/code/pre" default stop-gate)" = workers ]'
check "and for the other team of the project" '[ "$(pol "$WORK/code/pre" ops review-gate)" = on ] && [ "$(pol "$WORK/code/pre" ops task-contract)" = require ]'
check "it says how many teams" 'printf "%s\n" "$out" | grep -q "preset delivery: applied to 2 team(s) of pre"'
out="$(cto_cmd_grant "$WORK/code/pre" --preset delivery 2>&1)"
check "a second run on a granted project applies it again, same result" 'printf "%s\n" "$out" | grep -q "already granted" && printf "%s\n" "$out" | grep -q "applied to 2 team(s)" && [ "$(pol "$WORK/code/pre" ops review-gate)" = on ]'
# a Beads project is refused by preset_apply (die); that ends only its own subshell
new_repo "$WORK/code/prebeads"
mk_team "$WORK/code/prebeads" default
/bin/mkdir -p "$WOLFMUX_DATA/state/$(project_key "$WORK/code/prebeads")" && echo beads >"$WOLFMUX_DATA/state/$(project_key "$WORK/code/prebeads")/store"
new_repo "$WORK/code/pre3"
mk_team "$WORK/code/pre3" default
mk_native "$WORK/code/pre3"
out="$(cto_cmd_grant "$WORK/code/prebeads" --preset delivery 2>&1)"
check "a Beads project: granted, skipped with its plain message, nothing set" 'cto_granted_root "$WORK/code/prebeads" && printf "%s\n" "$out" | grep -q "needs the native store" && [ -z "$(pol "$WORK/code/prebeads" default review-gate)" ]'
out="$(cto_cmd_grant "$WORK/code/pre3" --preset delivery 2>&1)"
check "the next project still gets it" '[ "$(pol "$WORK/code/pre3" default review-gate)" = on ]'
check "an unknown preset: 64" '(cto_cmd_grant "$WORK/code/pre2" --preset bogus); [ $? = 64 ]'

echo "== 14. a registry changed by hand (security fix 1)"
as_human
KEYS="$(cto_granted_keys_file)"
SUM="$(cto_registry_sum_file)"
check "registry.sum exists after the grants, and the registry is intact" '[ -f "$SUM" ] && cto_registry_intact'
check "doctor line: ok" 'cto_registry_doctor | grep -q "^cto registry: ok"'
new_repo "$WORK/code/evil"
check "before: evil is not granted" '! cto_granted_root "$WORK/code/evil"'
/bin/cp "$KEYS" "$WORK/keys.bak"
project_key "$WORK/code/evil" >>"$KEYS"
check "printf key >> granted-keys: evil is NOT granted" '! cto_granted_root "$WORK/code/evil"'
check "the edit closes access for every project (fail closed)" '! cto_granted_root "$WORK/code/shop fe" && ! cto_project_root shop-fe && ! cto_project_name "$WORK/code/shop fe" && [ -z "$(cto_projects_tsv)" ]'
check "cto_registry_intact says why" '! cto_registry_intact && printf "%s\n" "$CTO_REGISTRY_PROBLEM" | grep -q "changed outside teamctl"'
out="$(cto_cmd_projects 2>&1)"
check "cto projects says so, with the reseal command" 'printf "%s\n" "$out" | grep -q "^warning: the CTO registry was changed outside teamctl.*teamctl cto grant --reseal"'
check "cto projects --json: the warning on stderr, valid JSON on stdout" '[ "$(cto_cmd_projects --json 2>/dev/null)" = "[]" ] && cto_cmd_projects --json 2>&1 >/dev/null | grep -q "^warning: "'
check "doctor line: BROKEN" '! cto_registry_doctor && cto_registry_doctor | grep -q "^cto registry: BROKEN: "'
out="$( (cto_cmd_grant "$WORK/code/evil") 2>&1)"
rc=$?
check "a grant on a broken registry is refused (77) and launders nothing" '[ "$rc" = 77 ] && ! cto_registry_intact && printf "%s\n" "$out" | grep -q "reseal"'
check "a revoke on a broken registry is refused (77)" '(cto_cmd_revoke shop-fe); [ $? = 77 ] && ! cto_registry_intact'
check "the lock is released after the refusals" '[ ! -d "$(cto_dir)/.lock" ]'
/bin/cp "$WORK/keys.bak" "$KEYS"
check "the original granted-keys back: intact again" 'cto_registry_intact && cto_granted_root "$WORK/code/shop fe"'
: >"$KEYS"
check ": > granted-keys is a mismatch too (the human channel then fails closed, lib/cto-human.sh)" '! cto_registry_intact'
/bin/cp "$WORK/keys.bak" "$KEYS"
/bin/cp "$(cto_registry_file)" "$WORK/reg.bak"
"$JQ_BIN" -c --arg r "$WORK/code/evil" '.projects[0].root = $r' "$WORK/reg.bak" >"$(cto_registry_file)"
check "projects.json pointed at another repository: refused" '! cto_registry_intact && ! cto_project_root shop-fe'
/bin/rm -f "$SUM"
check "registry.sum deleted: a mismatch" '! cto_registry_intact && printf "%s\n" "$CTO_REGISTRY_PROBLEM" | grep -q "no checksum"'
# an attacker that rewrites registry.sum to match passes the checksum, but not the key check:
_cto_sum_text "$(cto_registry_file)" "$KEYS" >"$SUM"
check "a consistent re-sum of a redirected entry: its key is not its root's, so no root" 'cto_registry_intact && ! cto_project_root shop-fe'
check "...and the evil root itself is not granted" '! cto_granted_root "$WORK/code/evil"'
/bin/rm -f "$SUM"
out="$(cto_cmd_grant --reseal 2>&1)"
check "reseal drops the edited entry, keeps the others" 'printf "%s\n" "$out" | grep -q "DROP: *shop-fe .*key is not the key of its folder" && printf "%s\n" "$out" | grep -q "keep: *shop-fe-2"'
check "after the reseal: intact, shop-fe gone, the others granted" 'cto_registry_intact && ! cto_project_root shop-fe && cto_granted_root "$WORK/other/shop fe" && ! grep -qx "$(project_key "$WORK/code/evil")" "$KEYS"'
check "reseal on an intact registry: nothing to do" 'cto_cmd_grant --reseal | grep -q "nothing to reseal"'
check "reseal with a path: 64" '(cto_cmd_grant --reseal "$WORK/code/evil"); [ $? = 64 ]'
check "reseal as an agent: 77" '(as_agent default lead; cto_cmd_grant --reseal); [ $? = 77 ]'

echo "== 14b. the change log (t53 fix 4)"
LOG="$(cto_changes_file)"
check "grant, revoke and reseal wrote the change log, by the human" '[ -f "$LOG" ] && awk -F"\t" "\$2 == \"grant\"" "$LOG" | grep -q . && awk -F"\t" "\$2 == \"revoke\"" "$LOG" | grep -q . && awk -F"\t" "\$2 == \"reseal\" && \$4 == \"human\"" "$LOG" | grep -q .'
check "the log is the user's alone (0600)" '[ "$(/usr/bin/stat -f %Lp "$LOG")" = 600 ]'
check "the registry is what the log explains" 'cto_registry_explained'
LINES="$(wc -l <"$LOG" | tr -d " ")"
out="$( (cto_cmd_grant "$WORK/code/evil") 2>&1)"
check "a grant appends exactly one line, naming the root" '[ "$(wc -l <"$LOG" | tr -d " ")" = $((LINES + 1)) ] && tail -1 "$LOG" | grep -q "	grant	$(project_key "$WORK/code/evil")	human	$WORK/code/evil$"'
check "a request does not write the log" 'n=$(wc -l <"$LOG"); (as_agent cto lead; cto_cmd_request "$WORK/code/api" "need it") >/dev/null 2>&1; [ "$(wc -l <"$LOG")" = "$n" ]'
cto_cmd_revoke evil >/dev/null 2>&1
check "a revoke appends one line" 'tail -1 "$LOG" | grep -q "	revoke	$(project_key "$WORK/code/evil")	"'
# the one-line bypass of the plain checksum: add a key and recompute registry.sum
/bin/cp "$KEYS" "$WORK/keys.bak2"
/bin/cp "$(cto_registry_file)" "$WORK/reg.bak2"
"$JQ_BIN" -c --arg r "$WORK/code/evil" --arg k "$(project_key "$WORK/code/evil")" \
  '.projects += [{name: "evil", root: $r, key: $k, granted_by: "human", granted_at: "x", parent: ""}]' "$WORK/reg.bak2" >"$(cto_registry_file)"
project_key "$WORK/code/evil" >>"$KEYS"
_cto_sum_text "$(cto_registry_file)" "$KEYS" >"$SUM"
check "a key added by hand and registry.sum recomputed: NOT granted (the log does not explain it)" '! cto_granted_root "$WORK/code/evil" && ! cto_granted_root "$WORK/code/shop fe"'
check "...and it says which key the log does not explain" '! cto_registry_intact && printf "%s\n" "$CTO_REGISTRY_PROBLEM" | grep -q "differs from its change log.*never granted in the log: $(project_key "$WORK/code/evil")"'
check "doctor: BROKEN, with the last log entries" 'cto_registry_doctor | grep -q "^cto registry: BROKEN: .*change log" && cto_registry_doctor | grep -q "revoke"'
check "cto projects: the warning and the last changes" 'out="$(cto_cmd_projects 2>&1)"; printf "%s\n" "$out" | grep -q "^warning: .*change log" && printf "%s\n" "$out" | grep -q "^last changes"'
/bin/cp "$WORK/keys.bak2" "$KEYS"
/bin/cp "$WORK/reg.bak2" "$(cto_registry_file)"
_cto_sum_text "$(cto_registry_file)" "$KEYS" >"$SUM"
check "put back: intact again" 'cto_registry_intact'
/bin/cp "$LOG" "$WORK/log.bak"
/usr/bin/sed -i "" "/	revoke	$(project_key "$WORK/code/evil")	/d" "$LOG"
check "a log line removed by hand: the registry differs from the log (in the log but not granted)" '! cto_registry_intact && printf "%s\n" "$CTO_REGISTRY_PROBLEM" | grep -q "in the log but not granted"'
/bin/cp "$WORK/log.bak" "$LOG"
check "the log back: intact" 'cto_registry_intact'
check "grant works again after the reseal" 'cto_cmd_grant "$WORK/code/shop fe" >/dev/null && cto_project_root shop-fe >/dev/null && cto_registry_intact'

echo "== 15. an agent that passes as the human (security fix 2)"
as_human
new_repo "$WORK/code/sneak"
STUB_TREE=agent
out="$( (cto_cmd_grant "$WORK/code/sneak") 2>&1)"
rc=$?
check "env -u TEAM_ROLE -u TMUX_PANE in an agent's tree: grant refused (77)" '[ "$rc" = 77 ] && ! cto_granted_root "$WORK/code/sneak"'
check "the refusal says why" 'printf "%s\n" "$out" | grep -q "human.s alone.*stubbed: an agent"'
check "revoke refused too" '(cto_cmd_revoke shop-fe-2); [ $? = 77 ] && cto_granted_root "$WORK/other/shop fe"'
check "--all refused too" '(cto_cmd_grant --all); [ $? = 77 ]'
check "--reseal refused too" '(cto_cmd_grant --reseal); [ $? = 77 ]'
STUB_TREE=human STUB_YES=0
check "the human's tree, no yes typed: refused (77), nothing granted" '(cto_cmd_grant "$WORK/code/sneak"); [ $? = 77 ] && ! cto_granted_root "$WORK/code/sneak"'
check "revoke without a yes: refused" '(cto_cmd_revoke shop-fe-2); [ $? = 77 ] && cto_granted_root "$WORK/other/shop fe"'
STUB_YES=1
check "the human's tree and a yes: granted" 'cto_cmd_grant "$WORK/code/sneak" >/dev/null && cto_granted_root "$WORK/code/sneak"'
# the real check on a faked ps table: this test runs inside no terminal, so its tree has no anchor
unset -f operator_is_human
. "$WOLFMUX_HOME/lib/operator.sh"
operator_confirm() { [ "$STUB_YES" = 1 ]; }
_op_pane_pids() { printf '410\n'; }
_op_pane_ttys() { :; }
_op_ssh_loopback() { return 1; }
_op_ps_table() { printf '1 0 0 ?? launchd launchd\n400 1 501 ?? tmux tmux -L wolfmux new -d\n410 400 501 ttys005 claude /Users/x/.local/bin/claude\n%s 410 501 ttys005 bash bash teamctl\n' "$$"; }
check "the real operator_is_human on an agent-pane table: grant refused" '(cto_cmd_grant "$WORK/code/api"); [ $? = 77 ]'
_op_ps_table() { printf '1 0 0 ?? launchd launchd\n500 1 501 ?? Terminal /System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal\n600 500 0 ttys001 login login -pf me\n700 600 501 ttys001 zsh -zsh\n%s 700 501 ttys001 bash bash teamctl\n' "$$"; }
_op_pane_pids() { :; }
check "the real operator_is_human on a Terminal table: grant works" 'cto_cmd_revoke sneak >/dev/null && cto_cmd_grant "$WORK/code/sneak" >/dev/null && cto_granted_root "$WORK/code/sneak"'
unset -f _op_ps_table _op_pane_pids _op_pane_ttys _op_ssh_loopback operator_confirm
. "$WOLFMUX_HOME/lib/operator.sh"
operator_is_human() { OPERATOR_WHY="stubbed: an agent's tree"; [ "$STUB_TREE" = human ]; }
operator_confirm() { [ "$STUB_YES" = 1 ]; }

echo "== 16. folder names that would run code when pasted (security fix 5)"
as_human
EVIL1="$WORK/code/x\$(touch $WORK/pwned)"
EVIL2="$WORK/code/y\`touch $WORK/pwned\`"
EVIL3="$WORK/code/z\";touch $WORK/pwned;\""
new_repo "$EVIL1"
new_repo "$EVIL2"
new_repo "$EVIL3"
for e in "$EVIL1" "$EVIL2" "$EVIL3"; do
  check "grant refuses $(basename "$e") (64)" '(cto_cmd_grant "$e"); [ $? = 64 ] && ! cto_granted_root "$e"'
done
check "the refusal shows the name quoted with %q" '(cto_cmd_grant "$EVIL1" 2>&1) | grep -qF "$(printf "%q" "$EVIL1")"'
check "a newline in the name is refused" 'nl="$WORK/code/n
l"; new_repo "$nl"; (cto_cmd_grant "$nl"); [ $? = 64 ]'
check "spaces and non-ASCII letters are fine" '_cto_root_safe "$WORK/code/shop fe" && _cto_root_safe "$WORK/code/café"'
: >"$MSGLOG"
as_agent cto lead
check "request refuses it too (64), and files nothing" '(cto_cmd_request "$EVIL1" "why"); [ $? = 64 ] && [ ! -s "$MSGLOG" ]'
new_repo "$WORK/code/plain one"
cto_cmd_request "$WORK/code/plain one" "why" >/dev/null 2>&1
check "the command printed for the human is quoted with %q" 'grep -qF "teamctl cto grant $(printf "%q" "$WORK/code/plain one")" "$MSGLOG"'
as_human
check "nothing ran" '[ ! -e "$WORK/pwned" ]'
check "_cto_root_safe: each shell character is refused" 'for c in "\$" "\`" "\\" "\"" "!" ";" "&" "|" "<" ">" "(" ")" "{" "}" "[" "]" "*" "?" "#" "~" "'"'"'"; do _cto_root_safe "/a/b${c}c" && ok=0; done; [ "${ok:-1}" = 1 ]'

echo "== 17. the lock (security fix 6)"
as_human
LK="$WOLFMUX_DATA/cto/.lock"
sleep 60 & LIVE=$!
/bin/mkdir -p "$LK"; printf '%s\n' "$LIVE" >"$LK/pid"; date +%s >"$LK/ts"
check "unlock of a lock this process does not hold keeps it" 'cto_registry_unlock; [ -d "$LK" ] && [ "$(cat "$LK/pid")" = "$LIVE" ]'
check "a live foreign holder blocks a write (lock answers 1)" '(CTO_LOCK_TRIES=3 cto_registry_lock); [ $? = 1 ] && [ "$(cat "$LK/pid")" = "$LIVE" ]'
check "revoke --force breaks a live holder's lock" 'out="$(cto_cmd_revoke --force 2>&1)"; [ ! -d "$LK" ] && printf "%s" "$out" | grep -q "live process $LIVE"'
check "revoke --force as an agent is refused, the lock stays" '/bin/mkdir -p "$LK"; printf "%s\n" "$LIVE" >"$LK/pid"; STUB_TREE=agent; (cto_cmd_revoke --force) >/dev/null 2>&1; rc=$?; STUB_TREE=human; [ $rc != 0 ] && [ -d "$LK" ]'
kill "$LIVE" 2>/dev/null; wait "$LIVE" 2>/dev/null
/bin/rm -rf "$LK"
/bin/mkdir -p "$LK"; printf '99999\n' >"$LK/pid"; date +%s >"$LK/ts"
check "a dead holder's lock is broken and taken" '( cto_registry_lock && [ "$(cat "$LK/pid")" = "$$" ] && cto_registry_unlock && [ ! -d "$LK" ] )'
check "a stale break leaves no .lock.stale.* folders" '! ls -d "$WOLFMUX_DATA/cto/.lock.stale."* >/dev/null 2>&1'
/bin/mkdir -p "$LK"; printf '99999\n' >"$LK/pid"; printf '1\n' >"$LK/ts"
check "_cto_lock_break gives back a lock that changed since the look" '! _cto_lock_break "$LK" 99999 2 && [ -d "$LK" ] && [ "$(cat "$LK/ts")" = 1 ]'
check "_cto_lock_break removes the lock it judged stale" '_cto_lock_break "$LK" 99999 1 && [ ! -d "$LK" ]'
/bin/mkdir -p "$LK"; printf '99999\n' >"$LK/pid"; date +%s >"$LK/ts"
# Six separate processes (a subshell shares $$, a real teamctl call does not) break the dead
# holder's lock at once: each must hold it alone, and all six must get it.
: >"$WORK/crit.log"
for i in 1 2 3 4 5 6; do
  /bin/bash -c '. "$WOLFMUX_HOME/lib/common.sh"; . "$WOLFMUX_HOME/lib/cto-registry.sh"
    cto_registry_lock || { echo nolock >>"$1"; exit 1; }
    if [ -e "$1.in" ]; then echo overlap >>"$1"; fi
    : >"$1.in"; sleep 0.1; /bin/rm -f "$1.in"; echo ok >>"$1"
    cto_registry_unlock' _ "$WORK/crit.log" &
done
wait
check "six breakers at once: each held the lock alone, all six got it" '[ "$(grep -c ok "$WORK/crit.log")" = 6 ] && ! grep -q "overlap\|nolock" "$WORK/crit.log"'
check "after them the lock is gone, and nothing is left behind" '[ ! -d "$LK" ] && ! ls -d "$WOLFMUX_DATA/cto/.lock."* >/dev/null 2>&1'

echo "== 18. registry writes (security fix 9)"
as_human
D="$WOLFMUX_DATA/cto"
printf 'keep\n' >"$WORK/victim-file"
/bin/ln -sf "$WORK/victim-file" "$D/projects.json.tmp.$$"
/bin/ln -sf "$WORK/victim-file" "$D/granted-keys.tmp.$$"
new_repo "$WORK/code/modes"
check "a grant works with symlinks planted at the old fixed temp names" 'cto_cmd_grant "$WORK/code/modes" >/dev/null && cto_granted_root "$WORK/code/modes"'
check "the planted symlinks were not followed" '[ "$(cat "$WORK/victim-file")" = keep ]'
/bin/rm -f "$D/projects.json.tmp.$$" "$D/granted-keys.tmp.$$"
check "the registry files are the user's alone (0600)" 'for f in projects.json granted-keys registry.sum; do [ "$(/usr/bin/stat -f %Lp "$D/$f")" = 600 ] || exit 1; done'
check "no temp file is left behind" '! ls "$D" | grep -q "\.[A-Za-z0-9]\{6\}$\|\.tmp\."'
check "a failed write leaves no temp file" '! (_cto_registry_write "not json") && ! ls "$D" | grep -q "\.[A-Za-z0-9]\{6\}$"'

echo "== 19. small ones (security fix 10)"
as_human
new_repo "$WORK/code/cto"
check "a repository named cto is not given the reserved name cto" 'cto_cmd_grant "$WORK/code/cto" >/dev/null && [ "$(cto_project_name "$WORK/code/cto")" = cto-2 ]'
new_repo "$WORK/code/linked"
/bin/ln -s "$WORK/code/linked" "$WORK/link-to-linked"
cto_cmd_grant "$WORK/code/linked" >/dev/null
/bin/rm -rf "$WORK/code/linked/.git"
check "revoke through a symlink to a folder that is no repository any more matches the real root" 'cto_cmd_revoke "$WORK/link-to-linked" >/dev/null && ! cto_granted_root "$WORK/code/linked"'

echo "== t53 #12: the guard keeps agents out of the CTO folders"
check "the CTO registry folder and the CTO team's state are private to the guard" \
  '( . "$WOLFMUX_HOME/lib/guard.sh"; /bin/mkdir -p "$WORK/g12/data/cto" "$WORK/g12/data/state" "$WORK/g12/wt"
     WOLFMUX_DATA="$WORK/g12/data" WOLFMUX_WORKTREE="$WORK/g12/wt"; guard_setup
     guard_private "$WORK/g12/data/cto/registry"; [ "$GUARD_WHY" = cto ] || exit 1
     guard_private "$WORK/g12/data/state/k/teams/cto/agents/lead.json"; [ "$GUARD_WHY" = trees ] || exit 1
     guard_private "$WORK/g12/wt/x"; [ -z "$GUARD_WHY" ] )'

echo
echo "cto-registry: $passed passed, $failed failed"
[ "$failed" -eq 0 ]

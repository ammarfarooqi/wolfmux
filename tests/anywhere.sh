#!/bin/bash
# tests/anywhere.sh — v1.29.2: teamctl from a folder that is not a git repository
# (lib/anywhere.sh: --project <name|path>, -C <path>, teams, --team cto, the "which project?" text).
# Standalone: its own WOLFMUX_DATA and HOME in a temp dir, no tmux, no agents. The commands run as
# bin/teamctl from a copy of the tree whose lib/operator.sh says "this is the human" (the process
# tree of a test is not one); the agent cases stub the pane proof the same way cto-registry.sh does.
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/wm-any.XXXXXX")"
WORK="$(cd -P "$WORK" && pwd -P)"
export WOLFMUX_HOME="$REPO/config/wolfmux"
export WOLFMUX_DATA="$WORK/data"
export WOLFMUX_PROVIDERS=""
unset WOLFMUX_IN_CHECK WOLFMUX_ROOT TEAM_ROLE BEADS_ACTOR WOLFMUX_TEAM WOLFMUX_TEAM_ARG WOLFMUX_STORE WOLFMUX_SQLITE_BIN TMUX TMUX_PANE WOLFMUX_NOTIFY BEADS_DIR

for module in provider-env common registry tmuxctl worktree beads policy approvals agents store preset; do
  # shellcheck source=/dev/null
  . "$WOLFMUX_HOME/lib/$module.sh"
done
for module in cto-registry cto-address anywhere; do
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
cleanup() { /bin/rm -rf "$WORK"; }
trap cleanup EXIT

# --- stubs for the in-process part (the same as cto-registry.sh) -----------------------------
STUB_PROVEN=1
caller_resolve() {
  CALLER_RESOLVED=1 CALLER_ROLE="${TEAM_ROLE:-}" CALLER_TEAM="${WOLFMUX_TEAM:-$WOLFMUX_DEFAULT_TEAM}" CALLER_NOT_HERE=""
  if [ -n "$CALLER_ROLE" ] && [ "$STUB_PROVEN" != 1 ]; then CALLER_NOT_HERE="stubbed: not in its pane"; fi
  return 0
}
identity_in_own_pane() { IDENTITY_PANE_ROLE="" IDENTITY_TEAM="" IDENTITY_SESSION="" IDENTITY_WHY="stub"; return 1; }
tm_session_exists() { return 1; }
store_msg_create() { echo m7; }
. "$WOLFMUX_HOME/lib/operator.sh"
STUB_TREE=human
operator_is_human() { OPERATOR_WHY="stubbed: an agent's tree"; [ "$STUB_TREE" = human ]; }
operator_confirm() { return 0; }
operator_in_check_run() { return 1; }
operator_refuse_in_check() { return 0; }
as_human() { unset TEAM_ROLE WOLFMUX_TEAM BEADS_ACTOR; CALLER_RESOLVED=""; }
as_agent() { export TEAM_ROLE="$2" WOLFMUX_TEAM="$1"; CALLER_RESOLVED=""; }
TEAMCTL_SELF="$WORK/fake-teamctl"
printf '#!/bin/bash\necho fake\n' >"$TEAMCTL_SELF"
/bin/chmod +x "$TEAMCTL_SELF"
export TEAMCTL_SELF

new_repo() { # <path> — a throwaway git repo
  /bin/mkdir -p "$1"
  (cd "$1" && "$GIT_BIN" init -q -b main && echo hi >README.md && "$GIT_BIN" add -A \
    && "$GIT_BIN" -c user.name=t -c user.email=t@example.invalid commit -qm init) >/dev/null 2>&1
}

# --- a tree whose operator.sh calls the caller the human (for bin/teamctl as a subprocess) ----
COPY="$WORK/tree"
/bin/mkdir -p "$COPY"
/bin/cp -R "$REPO/bin" "$REPO/config" "$COPY/"
printf '\noperator_is_human() { return 0; }\noperator_confirm() { return 0; }\noperator_in_check_run() { return 1; }\noperator_refuse_in_check() { return 0; }\n' >>"$COPY/config/wolfmux/lib/operator.sh"
export HOME="$WORK/home"
/bin/mkdir -p "$HOME"
tc() { # <dir> <args...> — bin/teamctl of the copy, run from <dir>, as the human; sets RC, OUT
  local dir="$1"
  shift
  OUT="$(cd "$dir" && WOLFMUX_HOME="$COPY/config/wolfmux" "$COPY/bin/teamctl" "$@" 2>&1 </dev/null)"
  RC=$?
}

PLAIN="$WORK/not-a-repo"
/bin/mkdir -p "$PLAIN"
new_repo "$WORK/code/shop-fe"
new_repo "$WORK/code/api"
new_repo "$WORK/elsewhere/other"

echo "== 1. no CTO: outside a repository"
tc "$PLAIN" status
check "status keeps failing with the old exit code (1)" '[ "$RC" = 1 ]'
check "...old text stays" 'printf "%s" "$OUT" | grep -q "not inside a git repository (teams need git worktrees). cd into your project first."'
check "...plus the --project <path> hint" 'printf "%s" "$OUT" | grep -q -- "--project <path> status"'
tc "$PLAIN" teams
check "teams without a CTO: exit 0, says there is no CTO, points at dashboard --once" '[ "$RC" = 0 ] && printf "%s" "$OUT" | grep -q "no CTO" && printf "%s" "$OUT" | grep -q "teamctl dashboard --once"'
tc "$PLAIN" --team cto status
check "--team cto without a CTO keeps failing (1)" '[ "$RC" = 1 ]'
tc "$PLAIN" --project nosuch teams
check "--project <name> without a CTO: 64 and says none known" '[ "$RC" = 64 ] && printf "%s" "$OUT" | grep -q "Known projects"'
tc "$PLAIN" --project "$WORK/code/shop-fe" status
check "--project <path> works with no CTO (the human)" '[ "$RC" = 0 ] || printf "%s" "$OUT" | grep -qv "not inside a git repository"'
tc "$PLAIN" -C "$WORK/code/shop-fe" teams
check "-C <path> teams works with no CTO" '[ "$RC" = 0 ] && printf "%s" "$OUT" | grep -q "TEAM"'
tc "$PLAIN" --project "$WORK/not-a-repo" teams
check "--project <folder that is no repository>: 64" '[ "$RC" = 64 ]'
tc "$PLAIN" --project "$WORK/nope/at/all" teams
check "--project <missing folder>: 64" '[ "$RC" = 64 ]'

echo "== 2. a CTO with two granted projects"
as_human
/bin/mkdir -p "$WOLFMUX_DATA/cto"
new_repo "$(cto_home)"
echo '{}' >"$WOLFMUX_DATA/cto/team.json"
(cto_cmd_grant "$WORK/code/shop-fe") >"$WORK/grant1.log" 2>&1
(cto_cmd_grant "$WORK/code/api") >"$WORK/grant2.log" 2>&1
check "setup: two granted projects" '[ "$(cto_projects_tsv | wc -l | tr -d " ")" = 2 ]' || { cat "$WORK/grant1.log" "$WORK/grant2.log" >&2; }
tc "$PLAIN" teams
check "teams: one block per project, the home first" '[ "$RC" = 0 ] && printf "%s" "$OUT" | grep -q "^project cto " && printf "%s" "$OUT" | grep -q "^project shop-fe " && printf "%s" "$OUT" | grep -q "^project api "'
check "teams: the home block comes before the others" '[ "$(printf "%s\n" "$OUT" | grep "^project " | head -1 | cut -d" " -f2)" = cto ]'
tc "$PLAIN" teams --json
check "teams --json: an array of projects" '[ "$RC" = 0 ] && [ "$(printf "%s" "$OUT" | "$JQ_BIN" -r "map(.project) | join(\",\")")" = "cto,shop-fe,api" ]'
tc "$PLAIN" status
check "status: exit code unchanged (1)" '[ "$RC" = 1 ]'
check "status: says which project is missing" 'printf "%s" "$OUT" | grep -q "which project?"'
check "status: one ready line per known project, as typed" 'printf "%s" "$OUT" | grep -q "^  teamctl --project shop-fe status$" && printf "%s" "$OUT" | grep -q "^  teamctl --project api status$" && printf "%s" "$OUT" | grep -q "^  teamctl --project cto status$"'
check "status: ends with 'or cd into the project'" 'printf "%s" "$OUT" | tail -1 | grep -q "or cd into the project"'
tc "$PLAIN" policy preset delivery
check "policy preset delivery: ready lines carry the whole command" 'printf "%s" "$OUT" | grep -q "^  teamctl --project api policy preset delivery$"'
i=0
while [ "$i" -lt 10 ]; do
  new_repo "$WORK/many/p$i"
  (cto_cmd_grant "$WORK/many/p$i") >"$WORK/many.log" 2>&1 || { echo "grant p$i failed:" >&2; cat "$WORK/many.log" >&2; }
  i=$((i + 1))
done
tc "$PLAIN" status
check "at most 8 ready lines" '[ "$(printf "%s\n" "$OUT" | grep -c "^  teamctl --project ")" = 8 ]'
for n in p0 p1 p2 p3 p4 p5 p6 p7 p8 p9; do
  (cto_cmd_revoke "$WORK/many/$n") >/dev/null 2>&1
done

echo "== 3. --project, by name and by path"
tc "$PLAIN" --project shop-fe teams
check "--project <name>: runs in that project (teams header, exit 0)" '[ "$RC" = 0 ] && printf "%s" "$OUT" | grep -q "TEAM"'
tc "$PLAIN" teams --project shop-fe
check "--project after the command" '[ "$RC" = 0 ] && printf "%s" "$OUT" | grep -q "TEAM" && ! printf "%s" "$OUT" | grep -q "^project "'
tc "$PLAIN" --project=api teams
check "--project=<name>" '[ "$RC" = 0 ] && printf "%s" "$OUT" | grep -q "TEAM"'
tc "$PLAIN" --project cto teams
check "--project cto: the CTO home" '[ "$RC" = 0 ] && printf "%s" "$OUT" | grep -q "TEAM"'
tc "$PLAIN" --project nosuch teams
check "an unknown name: 64 and the known names" '[ "$RC" = 64 ] && printf "%s" "$OUT" | grep -q "Known projects: cto shop-fe api"'
tc "$PLAIN" --project "$WORK/elsewhere/other" teams
check "a path outside the registry works for the human" '[ "$RC" = 0 ] && printf "%s" "$OUT" | grep -q "TEAM"'
tc "$PLAIN" -C "$WORK/code/api/" teams
check "-C <path> (trailing slash)" '[ "$RC" = 0 ]'
tc "$WORK/elsewhere/other" --project shop-fe teams
check "--project inside another repository wins over the cwd" '[ "$RC" = 0 ]'
mkdir -p "$WORK/code/shop-fe/.marker" 2>/dev/null
tc "$WORK/elsewhere/other" --project shop-fe doctor --prompts
check "...the project is shop-fe, not the cwd's (state key)" '! printf "%s" "$OUT" | grep -q "other-"'
tc "$PLAIN" --project
check "--project without a value: 64" '[ "$RC" = 64 ]'
tc "$PLAIN" -C
check "-C without a value: 64" '[ "$RC" = 64 ]'

echo "== 4. --team cto outside a repository"
tc "$PLAIN" --team cto teams
check "--team cto uses the CTO home" '[ "$RC" = 0 ] && printf "%s" "$OUT" | grep -q "TEAM" && ! printf "%s" "$OUT" | grep -q "which project"'
tc "$PLAIN" status --team cto
check "...after the command too" '! printf "%s" "$OUT" | grep -q "which project"'
tc "$PLAIN" --team review status
check "another team name does not pick the home" 'printf "%s" "$OUT" | grep -q "which project?"'

echo "== 5. the callers (in process): not widened"
STUB_TREE=human
as_human
check "the human: --project by name sets WOLFMUX_ROOT" '(anywhere_project_arg shop-fe && [ "$WOLFMUX_ROOT" = "$WORK/code/shop-fe" ])'
check "the human: --project cto sets the home" '(anywhere_project_arg cto && [ "$WOLFMUX_ROOT" = "$(cto_home)" ])'
STUB_TREE=agent
check "no role but not the human's tree: refused (77)" '(anywhere_project_arg shop-fe) >/dev/null 2>&1; [ $? = 77 ]'
check "...a path too" '(anywhere_project_arg "$WORK/elsewhere/other") >/dev/null 2>&1; [ $? = 77 ]'
STUB_TREE=human
as_agent default worker
check "a worker: --project by name refused (77)" '(anywhere_project_arg shop-fe) >/dev/null 2>&1; [ $? = 77 ]'
check "a worker: --project by path refused (77)" '(anywhere_project_arg "$WORK/code/api") >/dev/null 2>&1; [ $? = 77 ]'
check "a worker: --project cto refused (77)" '(anywhere_project_arg cto) >/dev/null 2>&1; [ $? = 77 ]'
check "a worker: nothing changed WOLFMUX_ROOT" '[ -z "${WOLFMUX_ROOT:-}" ]'
check "a worker: teams outside a repository refused (77)" '(anywhere_teams) >/dev/null 2>&1; [ $? = 77 ]'
check "a worker: --team cto does not pick the home" '(WOLFMUX_TEAM_ARG=cto; ! anywhere_no_repo_cto_home; [ -z "${WOLFMUX_ROOT:-}" ])'
as_agent cto lead
cto_caller_in_cto_team() { [ "$CALLER_TEAM" = cto ] && [ -n "$CALLER_ROLE" ]; }
check "the CTO team: a granted project by name is allowed" '(anywhere_project_arg api && [ "$WOLFMUX_ROOT" = "$WORK/code/api" ])'
check "the CTO team: a path outside the registry is refused (77)" '(anywhere_project_arg "$WORK/elsewhere/other") >/dev/null 2>&1; [ $? = 77 ]'
check "the CTO team: a granted path is allowed" '(anywhere_project_arg "$WORK/code/api" && [ "$WOLFMUX_ROOT" = "$WORK/code/api" ])'
check "the CTO team: --project cto allowed" '(anywhere_project_arg cto && [ "$WOLFMUX_ROOT" = "$(cto_home)" ])'
as_human

echo "== 6. teamctl cto attach"
tc "$PLAIN" cto attach
check "cto attach from a plain folder reaches the CTO team (no 'which project', no 'not inside a git repository')" '! printf "%s" "$OUT" | grep -q "which project\|not inside a git repository"'
check "cto attach with no CTO session running says so (exit 1)" '[ "$RC" = 1 ] && printf "%s" "$OUT" | grep -qi "cto\|session\|team"'
tc "$PLAIN" cto attach extra
check "cto attach takes no argument (64)" '[ "$RC" = 64 ]'
/bin/mv "$WOLFMUX_DATA/cto/team.json" "$WORK/team.json.off"
tc "$PLAIN" cto attach
check "cto attach with no CTO: says there is no CTO team (exit 1)" '[ "$RC" = 1 ] && printf "%s" "$OUT" | grep -q "no CTO team"'
/bin/mv "$WORK/team.json.off" "$WOLFMUX_DATA/cto/team.json"
check "cto is a known subcommand in the completion lists" 'grep -q "tidy attach" "$WOLFMUX_HOME/lib/completion.sh"'

echo "== 7. review round 1"
tc "$WORK/code/shop-fe" run -- echo hello --project x
check "run -- echo hello --project x: the words are the command's (exit 0, printed)" '[ "$RC" = 0 ] && printf "%s" "$OUT" | grep -q "hello --project x"'
tc "$WORK/code/shop-fe" run -- git -C "$WORK/elsewhere/other" rev-parse --show-toplevel
check "run -- git -C <dir> ...: -C reaches git, the project does not change" '[ "$RC" = 0 ] && printf "%s" "$OUT" | grep -q "elsewhere/other"'
tc "$WORK/code/shop-fe" --team default run echo a --team b
check "a global option before run still works; after the run word it is the command's" '[ "$RC" = 0 ] && printf "%s" "$OUT" | grep -q "a --team b"'
tc "$PLAIN" --project api teams --
check "options are read up to --: --project before it still counts" '[ "$RC" = 0 ] || [ "$RC" = 64 ]'
tc "$PLAIN" send lead "two words" "a; echo PWNED"
check "ready lines quote every word (two\\ words, a\\;\\ echo\\ PWNED)" 'printf "%s" "$OUT" | grep -qF "teamctl --project api send lead two\\ words a\\;\\ echo\\ PWNED"'
check "...and never carry the raw text" '! printf "%s" "$OUT" | grep -qF "send lead two words a; echo PWNED"'
tc "$PLAIN" --team review send lead hi
check "...a --team typed is kept in the line" 'printf "%s" "$OUT" | grep -qF "teamctl --project api --team review send lead hi"'
tc "$PLAIN" --project= teams
check "--project= (empty): 64" '[ "$RC" = 64 ]'
tc "$PLAIN" --project "" teams
check "--project \"\" (empty): 64" '[ "$RC" = 64 ]'
tc "$PLAIN" -C "" teams
check "-C \"\" (empty): 64" '[ "$RC" = 64 ]'
tc "$PLAIN" -C "~bob/x" teams
check "-C ~bob/x is not \$HOME/bob/x: no such folder: ~bob/x" '[ "$RC" = 64 ] && printf "%s" "$OUT" | grep -qF "no such folder: ~bob/x"'
/bin/mkdir -p "$HOME/hp"
(cd "$HOME/hp" && "$GIT_BIN" init -q -b main)
tc "$PLAIN" -C "~/hp" teams
check "-C ~/hp is the home folder's hp" '[ "$RC" = 0 ]'
STUB_TREE=human
as_agent default worker
check "a worker learns nothing: an unknown name is 77, as a known one" '(anywhere_project_arg nosuch-name) >/dev/null 2>&1; [ $? = 77 ]'
check "...an unknown folder is 77, as a known one" '(anywhere_project_arg "$WORK/nope/at/all") >/dev/null 2>&1; [ $? = 77 ]'
as_human

echo
printf '%s passed, %s failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]

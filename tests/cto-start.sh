#!/bin/bash
# cto-start.sh — lib/cto.sh: the `teamctl cto` dispatcher, `cto start` (create once, resume ever
# after), the reserved team name and who counts as the CTO team. No tmux and no agents: the
# launcher is a stub that records what it was asked, the registry (lib/cto-registry.sh) is stubbed
# here, and the tmux reads are stub functions.
#
#   tests/cto-start.sh
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/wm-cto.XXXXXX")"
WORK="$(cd "$WORK" && pwd -P)"
trap '/bin/rm -rf "$WORK"' EXIT

export HOME="$WORK/home"
export WOLFMUX_HOME="$REPO/config/wolfmux"
export WOLFMUX_TMUX_SOCKET="wolfmux-test-cto-$$"
unset TEAM_ROLE WOLFMUX_TEAM WOLFMUX_TEAM_ARG TMUX TMUX_PANE BEADS_ACTOR WOLFMUX_IDENTITY BEADS_DIR WOLFMUX_ROOT
/bin/mkdir -p "$HOME"

for module in provider-env common registry tmuxctl worktree disk reclaim finish beads policy approvals agents views dashboard restore doctor brand notify inbox layout guard memory completion hooks store mail recall rotate stall tasks ledger offload; do
  # shellcheck source=/dev/null
  . "$WOLFMUX_HOME/lib/$module.sh"
done
# shellcheck source=/dev/null
. "$WOLFMUX_HOME/lib/cto.sh"
# This suite plays the human. Once a CTO exists, a caller with no role must prove it is the human
# (t53 #10, operator_is_human from lib/operator.sh, which is not loaded here); the suite may run
# inside an agent's pane, so that proof is held at "human". Its refusals have their own checks.
operator_is_human() { return 0; }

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

# --- stubs: the registry (task A) ------------------------------------------------
cto_dir() { printf '%s/cto\n' "$WOLFMUX_DATA"; }
cto_home() { printf '%s/cto/home\n' "$WOLFMUX_DATA"; }
cto_exists() { [ -f "$WOLFMUX_DATA/cto/team.json" ]; }
cto_is_home() { [ "$(cd -P "$1" 2>/dev/null && pwd -P)" = "$(cd -P "$(cto_home)" 2>/dev/null && pwd -P)" ]; }
cto_registry_lock() {
  /bin/mkdir -p "$WOLFMUX_DATA/cto"
  local n=0
  until /bin/mkdir "$WOLFMUX_DATA/cto/.lock" 2>/dev/null; do
    n=$((n + 1))
    [ "$n" -lt 100 ] || return 1
    sleep 0.1
  done
}
cto_registry_unlock() { /bin/rmdir "$WOLFMUX_DATA/cto/.lock" 2>/dev/null || true; }

# --- stubs: tmux -----------------------------------------------------------------
# RUNNING holds the roles whose pane runs.
tm_pane_for_role() { case " ${RUNNING:-} " in *" $2 "*) printf '%%%s\n' "$2" ;; esac; }
tm_pane_state() { if [ -n "${1:-}" ]; then echo running; else echo gone; fi; }
tm_session_exists() { return 1; }

# --- stub: the launcher ------------------------------------------------------------
STUB="$WORK/teamctl-stub"
/bin/cat >"$STUB" <<'EOF'
#!/bin/bash
printf '%s|root=%s|teamarg=%s|pwd=%s\n' "$*" "${WOLFMUX_ROOT:-}" "${WOLFMUX_TEAM_ARG:-}" "$(pwd -P)" >>"$STUB_LOG"
[ "$1" = "--team" ] && shift 2
key="$(basename "$WOLFMUX_ROOT")-$(printf '%s' "$WOLFMUX_ROOT" | shasum -a 256 | cut -c1-6)"
state="$WOLFMUX_DATA/state/$key/teams/cto"
case "$1" in
  start)
    [ -z "${STUB_SLOW:-}" ] || sleep "$STUB_SLOW"
    [ -z "${STUB_FAIL_START:-}" ] || exit 1
    mkdir -p "$state/agents"
    echo '{"model":"opus"}' >"$state/agents/lead.json"
    echo '{"session":"team-home-cto"}' >"$state/meta.json"
    ;;
  spawn)
    [ "${STUB_FAIL_SPAWN:-}" != "$2" ] || exit 1
    mkdir -p "$state/agents"
    echo '{}' >"$state/agents/$2.json"
    # recorded, then the start is cut off
    [ "${STUB_CUT_SPAWN:-}" != "$2" ] || exit 1
    ;;
esac
exit 0
EOF
/bin/chmod +x "$STUB"
TEAMCTL_SELF="$STUB"

fresh() { # a new data dir and an empty call record
  N=$((${N:-0} + 1))
  WOLFMUX_DATA="$WORK/d$N"
  STUB_LOG="$WORK/log$N"
  RUNNING=""
  export WOLFMUX_DATA STUB_LOG
  /bin/mkdir -p "$WOLFMUX_DATA"
  : >"$STUB_LOG"
}
run() { (cmd_cto "$@") >"$WORK/out" 2>&1; } # sets nothing; the exit status is the command's
calls() { grep -c -- "$1" "$STUB_LOG"; }

echo "== first start"
fresh
check "first start as the human succeeds" 'run start'
HOMEDIR="$WOLFMUX_DATA/cto/home"
check "home is a git repo with one commit" '[ "$(git -C "$HOMEDIR" rev-list --count HEAD)" = 1 ]'
check "the commit's author is wolfmux" '[ "$(git -C "$HOMEDIR" log -1 --format="%an <%ae>")" = "wolfmux <wolfmux@localhost>" ]'
check "README says what the home is" 'grep -q "Do not put code here" "$HOMEDIR/README.md"'
check "team.json records root, key and model" '[ "$(jq -r .root "$WOLFMUX_DATA/cto/team.json")" = "$HOMEDIR" ] && [ "$(jq -r .model "$WOLFMUX_DATA/cto/team.json")" = opus ] && jq -e ".key and .created_at" "$WOLFMUX_DATA/cto/team.json"'
check "start opus --no-attach, in the home, as team cto" 'grep -q "^--team cto start opus --no-attach|root=$HOMEDIR|teamarg=cto|pwd=$HOMEDIR$" "$STUB_LOG"'
check "four policies of release 1b and the tidy one" '[ "$(calls "^--team cto policy ")" = 4 ]'
check "lead-rotation auto" '[ "$(calls "^--team cto policy lead-rotation auto|")" = 1 ]'
check "reader-model haiku" '[ "$(calls "^--team cto policy reader-model haiku|")" = 1 ]'
check "context-budget 150000" '[ "$(calls "^--team cto policy context-budget 150000|")" = 1 ]'
check "memory-tidy daily" '[ "$(calls "^--team cto policy memory-tidy daily|")" = 1 ]'
check "team memory on, then a fresh lead restart so it gets it" '[ "$(calls "^--team cto memory enable cto|")" = 1 ] && [ "$(calls "^--team cto restart lead|")" = 1 ]'
check "spawn comms sonnet" '[ "$(calls "^--team cto spawn comms sonnet|")" = 1 ]'
check "spawn checker sonnet" '[ "$(calls "^--team cto spawn checker sonnet|")" = 1 ]'
check "two standing tasks" '[ "$(calls "^--team cto task ")" = 2 ] && grep -q "teamctl cto digest --send" "$STUB_LOG" && grep -q "teamctl verify <id>" "$STUB_LOG"'
check "the registry lock is released" '[ ! -d "$WOLFMUX_DATA/cto/.lock" ]'

echo "== second start"
created="$(jq -r .created_at "$WOLFMUX_DATA/cto/team.json")"
: >"$STUB_LOG"
check "second start succeeds" 'run start'
check "no second start" '[ "$(calls "^--team cto start")" = 0 ]'
check "one restart lead --continue" '[ "$(calls "^--team cto restart lead --continue|")" = 1 ]'
check "recorded teammates are continued, not spawned" '[ "$(calls "^--team cto restart comms --continue|")" = 1 ] && [ "$(calls "^--team cto restart checker --continue|")" = 1 ] && [ "$(calls " spawn ")" = 0 ]'
check "no task and no policy again" '[ "$(calls " task ")" = 0 ] && [ "$(calls " policy ")" = 0 ]'
check "created_at unchanged" '[ "$(jq -r .created_at "$WOLFMUX_DATA/cto/team.json")" = "$created" ]'

: >"$STUB_LOG"
check "a named model goes to the lead's restart" 'run start sonnet && [ "$(calls "^--team cto restart lead --continue --model sonnet|")" = 1 ]'

: >"$STUB_LOG"
RUNNING="lead comms checker"
check "lead running: says so and exits 0" 'run start && grep -q "the CTO team is running (session team-home-cto); attach: teamctl --team cto attach" "$WORK/out"'
check "lead running: nothing is started" '[ ! -s "$STUB_LOG" ]'

: >"$STUB_LOG"
RUNNING="comms"
/bin/rm "$(echo "$WOLFMUX_DATA"/state/*/teams/cto/agents/checker.json)"
check "a running teammate is left alone, a missing one spawned" 'run start && [ "$(calls "restart comms")" = 0 ] && [ "$(calls "^--team cto spawn checker sonnet|")" = 1 ]'

echo "== a moved data dir"
fresh
run start
jq '.root = "/somewhere/else/cto/home"' "$WOLFMUX_DATA/cto/team.json" >"$WORK/t" && /bin/mv "$WORK/t" "$WOLFMUX_DATA/cto/team.json"
: >"$STUB_LOG"
run start
rc=$?
check "refused with exit 1, one line" '[ "$rc" = 1 ] && [ "$(wc -l <"$WORK/out" | tr -d " ")" = 1 ]'
check "no second team" '[ ! -s "$STUB_LOG" ]'

echo "== a start that fails"
fresh
STUB_FAIL_START=1
export STUB_FAIL_START
run start
rc=$?
unset STUB_FAIL_START
check "fails, and leaves no marker for a team that was never made" '[ "$rc" != 0 ] && [ ! -e "$WOLFMUX_DATA/cto/team.json" ] && [ ! -d "$WOLFMUX_DATA/cto/.lock" ]'
check "nothing after the failed start" '[ "$(wc -l <"$STUB_LOG" | tr -d " ")" = 1 ]'
: >"$STUB_LOG"
check "the next start creates it" 'run start && [ "$(calls "^--team cto start")" = 1 ]'

fresh
STUB_FAIL_SPAWN=checker
export STUB_FAIL_SPAWN
run start
unset STUB_FAIL_SPAWN
: >"$STUB_LOG"
RUNNING="lead comms"
check "an unfinished setup is finished even with the lead running" 'run start && [ "$(calls "^--team cto spawn checker sonnet|")" = 1 ] && [ "$(calls "^--team cto task checker ")" = 1 ] && [ "$(calls "task comms")" = 0 ] && [ "$(calls " start ")" = 0 ] && [ "$(calls "restart lead")" = 0 ]'

fresh
STUB_CUT_SPAWN=checker
export STUB_CUT_SPAWN
run start
unset STUB_CUT_SPAWN
: >"$STUB_LOG"
RUNNING="lead comms checker"
check "cut off after the agent was recorded: the next start still gives the task" 'run start && [ "$(calls " spawn ")" = 0 ] && [ "$(calls "^--team cto task checker ")" = 1 ]'

echo "== the home repository"
fresh
printf '[commit]\n\tgpgsign = true\n[gpg]\n\tprogram = /usr/bin/false\n[core]\n\thooksPath = %s/hooks\n' "$WORK" >"$HOME/.gitconfig"
/bin/mkdir -p "$WORK/hooks"
printf '#!/bin/sh\nexit 1\n' >"$WORK/hooks/pre-commit"
/bin/cp "$WORK/hooks/pre-commit" "$WORK/hooks/prepare-commit-msg"
/bin/chmod +x "$WORK/hooks"/*
check "global gpgsign and hooks do not stop the first commit" 'run start && [ "$(git -C "$WOLFMUX_DATA/cto/home" rev-list --count HEAD)" = 1 ]'
/bin/rm -f "$HOME/.gitconfig"

fresh
/bin/mkdir -p "$WOLFMUX_DATA/cto/home/.git/objects"
check "a broken .git with no commits is initialised again" 'run start && [ "$(git -C "$WOLFMUX_DATA/cto/home" rev-list --count HEAD)" = 1 ]'

/bin/rm -f "$WOLFMUX_DATA/cto/home/.git/HEAD"
check "a broken .git that holds commits is left alone" '! run start && [ ! -e "$WOLFMUX_DATA/cto/home/.git/HEAD" ] && [ -n "$(find "$WOLFMUX_DATA/cto/home/.git/refs" -type f)" ]'

fresh
git init -q "$WOLFMUX_DATA"
/bin/mkdir -p "$WOLFMUX_DATA/cto/home"
check "a repository above the home is not taken for the home" 'run start && [ -d "$WOLFMUX_DATA/cto/home/.git" ]'

echo "== two starts at once"
fresh
STUB_SLOW=1
export STUB_SLOW
(run start) &
(run start) &
wait
unset STUB_SLOW
check "exactly one start" '[ "$(calls "^--team cto start")" = 1 ]'
check "exactly one spawn of each teammate" '[ "$(calls " spawn comms ")" = 1 ] && [ "$(calls " spawn checker ")" = 1 ]'

fresh
/bin/mkdir -p "$WOLFMUX_DATA/cto/.start-lock"
echo 999999 >"$WOLFMUX_DATA/cto/.start-lock/pid"
check "a dead holder's lock is taken over, nothing left beside it" '(_cto_start_lock; [ "$(cat "$WOLFMUX_DATA/cto/.start-lock/pid")" = "$$" ]) && [ "$(ls -A "$WOLFMUX_DATA/cto")" = .start-lock ]'
# another waiter takes the dead lock over between our look at it and our takeover
echo 999999 >"$WOLFMUX_DATA/cto/.start-lock/pid"
(
  WOLFMUX_CTO_START_WAIT=1
  kill() {
    if [ "$2" = 999999 ]; then
      echo 424242 >"$WOLFMUX_DATA/cto/.start-lock/pid"
      return 1
    fi
    return 0 # the new holder is alive
  }
  _cto_start_lock
) >"$WORK/out" 2>&1
rc=$?
check "a lock another waiter just took is not removed" '[ "$rc" != 0 ] && [ "$(cat "$WOLFMUX_DATA/cto/.start-lock/pid")" = 424242 ] && [ "$(ls -A "$WOLFMUX_DATA/cto")" = .start-lock ]'

echo "== bad words"
fresh
run start no-such-model
rc=$?
check "an unknown model is exit 64, nothing created" '[ "$rc" = 64 ] && [ ! -e "$WOLFMUX_DATA/cto/team.json" ] && [ ! -d "$WOLFMUX_DATA/cto/home" ]'
run bogus
rc=$?
check "cto bogus: exit 64 with the subcommands" '[ "$rc" = 64 ] && grep -q "start grant revoke request projects ledger digest page tidy" "$WORK/out"'
run
rc=$?
check "cto alone: exit 64" '[ "$rc" = 64 ]'
run grant /x
rc=$?
check "a subcommand not built yet: exit 69" '[ "$rc" = 69 ] && grep -q "teamctl cto grant is not built yet" "$WORK/out"'
check "ledger not built yet: exit 69" 'run ledger; [ $? = 69 ]'
for s in grant revoke request projects ledger digest page tidy; do
  eval "cto_cmd_$s() { echo \"$s \$*\"; }"
done
reached=0
for s in grant revoke request projects ledger digest page tidy; do
  run "$s" a b && grep -qx "$s a b" "$WORK/out" && reached=$((reached + 1))
done
check "every subcommand reaches its cto_cmd_<name>" '[ "$reached" = 8 ]'
for s in grant revoke request projects ledger digest page tidy; do unset -f "cto_cmd_$s"; done

echo "== the typed word (first start only)"
fresh
(
  # shellcheck source=/dev/null
  . "$WOLFMUX_HOME/lib/operator.sh"
  _op_tty() { printf '%s\n' "$WORK/no/such/tty"; }
  # The process-tree test is held at "human" here, so that this check reaches the typed word also
  # when the suite itself runs inside an agent's pane. Its refusal has its own check below.
  operator_is_human() { return 0; }
  cmd_cto start
) >"$WORK/out" 2>&1
rc=$?
check "first start without a tty: exit 77" '[ "$rc" = 77 ] && grep -q "not confirmed" "$WORK/out"'
check "and creates nothing" '[ ! -e "$WOLFMUX_DATA/cto" ] && [ ! -s "$STUB_LOG" ]'
(
  # shellcheck source=/dev/null
  . "$WOLFMUX_HOME/lib/operator.sh"
  operator_is_human() {
    OPERATOR_WHY="stubbed: an agent's process tree"
    return 1
  }
  operator_confirm() { return 0; }
  cmd_cto start
) >"$WORK/out" 2>&1
rc=$?
check "not the human's process tree: exit 77 even with the word typed, nothing created" '[ "$rc" = 77 ] && grep -q "stubbed: an agent" "$WORK/out" && [ ! -e "$WOLFMUX_DATA/cto" ] && [ ! -s "$STUB_LOG" ]'
operator_confirm() {
  echo "$1" >>"$WORK/asked$N"
  return "${CONFIRM_RC:-0}"
}
check "confirmed: the first start goes on, asked once" 'run start && [ "$(cat "$WORK/asked$N")" = "teamctl cto start" ]'
: >"$STUB_LOG"
CONFIRM_RC=1
check "a resume needs no word" 'run start && [ "$(wc -l <"$WORK/asked$N" | tr -d " ")" = 1 ] && [ "$(calls "^--team cto restart lead --continue|")" = 1 ]'
unset CONFIRM_RC
unset -f operator_confirm

echo "== an agent may not start it"
fresh
(
  export TEAM_ROLE=lead
  identity_in_own_pane() {
    IDENTITY_PANE_ROLE=lead IDENTITY_TEAM=default IDENTITY_SESSION=team-x IDENTITY_WHY=""
    return 0
  }
  cmd_cto start
) >"$WORK/out" 2>&1
rc=$?
check "exit 77" '[ "$rc" = 77 ]'
check "nothing created" '[ ! -e "$WOLFMUX_DATA/cto" ] && [ ! -s "$STUB_LOG" ]'

echo "== the reserved name"
fresh
check "no CTO: nothing is reserved, nothing written" '! cto_team_reserved /some/repo cto && [ ! -e "$WOLFMUX_DATA/cto" ]'
run start
check "cto elsewhere is reserved" 'cto_team_reserved /some/repo cto'
check "cto in the home is not" '! cto_team_reserved "$WOLFMUX_DATA/cto/home" cto'
check "another name is not" '! cto_team_reserved /some/repo review'

echo "== the session, the lead, the caller"
fresh
check "no CTO: no session, no lead, no caller" '! cto_session && ! cto_lead_running && ! cto_caller_in_cto_team'
check "no CTO: and they print nothing, write nothing" '[ -z "$(cto_session; cto_lead_running; cto_caller_in_cto_team)" ] && [ ! -e "$WOLFMUX_DATA/cto" ]'
run start
check "cto_session prints the session" '[ "$(cto_session)" = team-home-cto ]'
check "lead not running" '! cto_lead_running'
check "lead running" 'RUNNING=lead; cto_lead_running'
RUNNING=""
caller() { # <pane role> <pane team> <pane session> <proof status>
  (
    CALLER_RESOLVED=""
    identity_in_own_pane() {
      IDENTITY_PANE_ROLE="$P_ROLE" IDENTITY_TEAM="$P_TEAM" IDENTITY_SESSION="$P_SESSION" IDENTITY_WHY=x
      return "$P_RC"
    }
    P_ROLE="$1" P_TEAM="$2" P_SESSION="$3" P_RC="$4"
    cto_caller_in_cto_team
  )
}
check "the CTO lead is in the CTO team" 'caller lead cto team-home-cto 0'
check "a CTO teammate is too" 'caller comms cto team-home-cto 0'
check "another team is not" '! caller lead default team-home-cto 0'
check "a team named cto in another session is not" '! caller lead cto team-shop-cto 0'
check "a failed pane proof is not" '! caller lead cto team-home-cto 1'
check "no role is not" '! caller "" cto team-home-cto 0'
check "TEAM_ROLE and WOLFMUX_TEAM alone are not" '! (export TEAM_ROLE=lead WOLFMUX_TEAM=cto; cto_caller_in_cto_team)'

printf '\n%d passed, %d failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]

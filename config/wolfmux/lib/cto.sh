# shellcheck shell=bash
# cto.sh — `teamctl cto`: the dispatcher, `cto start`, the reserved team name, and who counts as
# the CTO team (release 5, task B).
#
# The CTO team is one team per machine, named "cto", in a small repository of its own
# ($WOLFMUX_DATA/cto/home). `cto start` creates it once and only ever resumes it after that.
# Home path, registry and its lock are lib/cto-registry.sh. Nothing here writes a file or prints
# anything while no CTO exists, except `cto start` itself.

CTO_TEAM="cto"
CTO_SUBCOMMANDS="start grant revoke request projects ledger digest page tidy attach"
CTO_TEAMMATES="comms checker"
# The model of the standing teammates.
CTO_TEAMMATE_MODEL="sonnet"
# The policies of the CTO team, set by its first start only.
CTO_POLICIES="lead-rotation:auto reader-model:haiku context-budget:150000 memory-tidy:daily"
# How long a second `cto start` waits for the first one (it starts three agents).
WOLFMUX_CTO_START_WAIT="${WOLFMUX_CTO_START_WAIT:-600}"

# --- reads -------------------------------------------------------------------------

_cto_known() { type cto_exists >/dev/null 2>&1 && cto_exists; }

# _cto_home_path — the home as git and project_key see it (symlinks resolved)
_cto_home_path() { (cd -P "$(cto_home)" 2>/dev/null && pwd -P); }

_cto_state_dir() { # the state directory of team cto in the home
  local home
  home="$(_cto_home_path)" || return 1
  printf '%s/state/%s/teams/%s\n' "$WOLFMUX_DATA" "$(project_key "$home")" "$CTO_TEAM"
}

# cto_session — the tmux session of the CTO team, from that team's meta; 1 when there is none.
# It must not call caller_resolve: the caller proof itself asks for this name.
cto_session() {
  local state session
  _cto_known || return 1
  state="$(_cto_state_dir)" || return 1
  [ -f "$state/meta.json" ] || return 1
  session="$("$JQ_BIN" -r '.session // empty' "$state/meta.json" 2>/dev/null)" || return 1
  [ -n "$session" ] || return 1
  printf '%s\n' "$session"
}

_cto_agent_running() { # <role>
  local session
  session="$(cto_session)" || return 1
  [ "$(tm_pane_state "$(tm_pane_for_role "$session" "$1")")" = "running" ]
}

cto_lead_running() { _cto_agent_running "$WOLFMUX_LEAD_ROLE"; }

# cto_caller_in_cto_team — 0 when this process runs in the pane of an agent of team cto, in the CTO
# session. Read from the pane itself, never from TEAM_ROLE/WOLFMUX_TEAM, and independent of the
# loaded project, so it holds while the caller works on another project.
cto_caller_in_cto_team() {
  local session
  session="$(cto_session)" || return 1
  identity_in_own_pane "" || return 1
  [ -n "$IDENTITY_PANE_ROLE" ] && [ "$IDENTITY_TEAM" = "$CTO_TEAM" ] && [ "$IDENTITY_SESSION" = "$session" ]
}

# cto_team_reserved <root> <team> — 0 (refuse) for founding a team "cto" anywhere but the CTO home
cto_team_reserved() {
  [ "$2" = "$CTO_TEAM" ] || return 1
  _cto_known || return 1
  ! cto_is_home "$1"
}

# --- cto start ---------------------------------------------------------------------

# _cto_tc <args...> — teamctl on the CTO team, from the home, as whoever ran `cto start` (you)
_cto_tc() {
  (cd "$CTO_START_HOME" && WOLFMUX_ROOT="$CTO_START_HOME" WOLFMUX_TEAM_ARG="$CTO_TEAM" \
    "$TEAMCTL_SELF" --team "$CTO_TEAM" "$@")
}

_cto_recorded() { [ -f "$(_cto_state_dir)/agents/$1.json" ]; } # <role>

# _cto_git_holds_commits <.git> — a ref or a pack, read as plain files: the repository may be broken
_cto_git_holds_commits() {
  [ -f "$1/packed-refs" ] ||
    [ -n "$(/usr/bin/find "$1/refs" "$1/objects/pack" -type f 2>/dev/null)" ]
}

_cto_home_ensure() {
  local home dotgit
  home="$(cto_home)"
  dotgit="$home/.git"
  /bin/mkdir -p "$home" || die "cannot create $home"
  # --git-dir names this .git only, so a repository above the home is never taken for it.
  if ! "$GIT_BIN" --git-dir="$dotgit" rev-parse --git-dir >/dev/null 2>&1; then
    # an interrupted `git init` leaves a .git that git refuses
    if [ -e "$dotgit" ]; then
      ! _cto_git_holds_commits "$dotgit" || die "$dotgit is broken but holds commits; repair it by hand"
      /bin/rm -rf "$dotgit" || die "cannot remove the broken $dotgit"
    fi
    "$GIT_BIN" -C "$home" init -q || die "git init failed in $home"
  fi
  "$GIT_BIN" -C "$home" rev-parse -q --verify HEAD >/dev/null 2>&1 && return 0
  printf 'Home of the Wolfmux CTO team. Do not put code here.\n' >"$home/README.md"
  # This is the tool's own private repository: your signing and hooks do not apply to it. The
  # author is given on the command, so your git config is not touched.
  "$GIT_BIN" -C "$home" add README.md &&
    "$GIT_BIN" -C "$home" -c user.name=wolfmux -c user.email=wolfmux@localhost \
      -c commit.gpgsign=false -c core.hooksPath=/dev/null \
      commit -q --no-verify -m "Home of the Wolfmux CTO team" || die "could not make the first commit in $home"
}

_cto_model_default() { # what `teamctl start` with no model would start the home's lead on
  (WOLFMUX_ROOT="$CTO_START_HOME" WOLFMUX_TEAM_ARG="$CTO_TEAM" && load_project && lead_default_model)
}

_cto_task_text() { # <role> — the standing task: title on the first line, text after it
  case "$1" in
    comms)
      printf '%s\n' "Standing task: the one voice to the human" \
        "You write every message to the human and every draft for a person outside. Send one digest a day with \`teamctl cto digest --send\`, and a human-tier question at once, never held for the digest. Keep the record of planned and finished actions on shared environments (PLAN/DONE lines in your task notes). Nothing to a person outside the teams without the human's OK."
      ;;
    checker)
      printf '%s\n' "Standing task: verify what the CTO sends you" \
        "When the CTO sends you a task id, run \`teamctl verify <id>\` and report pass or fail with the output. Judge against the contract, not style. Never edit files in another project."
      ;;
  esac
}

_cto_teammate() { # <role> — recorded: continue it when not running. Not recorded: spawn. Then its task, once.
  local role="$1" mark text
  mark="$(cto_dir)/tasked-$role"
  if _cto_recorded "$role"; then
    _cto_agent_running "$role" || _cto_tc restart "$role" --continue || return 1
  else
    /bin/rm -f "$mark" # a new agent has not been given it
    # Before the spawn: a start cut off after the agent is recorded must still owe it the task.
    : >"$mark.due"
    _cto_tc spawn "$role" "$CTO_TEAMMATE_MODEL" || return 1
  fi
  # Due is written before the spawn and removed by the task, so a task that failed is given at the
  # next start, and a teammate that has had it is never given it twice.
  [ -e "$mark.due" ] || return 0
  text="$(_cto_task_text "$role")"
  _cto_tc task "$role" "${text%%$'\n'*}" -d "${text#*$'\n'}" || return 1
  /bin/mv -f "$mark.due" "$mark"
}

# _cto_setup — the policies, the lead's memory and the teammates. Safe to run again: it is what an
# unfinished first start is finished with. 0 only when everything worked.
_cto_setup() {
  local pair role failed=0 policies_ok=1 dir
  dir="$(cto_dir)"
  # Each part leaves a mark when it has worked, so a retry neither overwrites a policy you
  # changed since nor restarts a lead that already has its memory.
  if [ ! -e "$dir/done-policies" ]; then
    for pair in $CTO_POLICIES; do
      _cto_tc policy "${pair%%:*}" "${pair#*:}" || {
        warn "could not set policy ${pair%%:*} = ${pair#*:} for the CTO team"
        policies_ok=0
      }
    done
    if [ "$policies_ok" -eq 1 ]; then : >"$dir/done-policies"; else failed=1; fi
  fi
  # A lead gets team memory only at a start after it was turned on. Its conversation has just
  # begun, so a fresh restart loses nothing.
  if [ ! -e "$dir/done-memory" ]; then
    if _cto_tc memory enable "$CTO_TEAM" && _cto_tc restart "$WOLFMUX_LEAD_ROLE"; then
      : >"$dir/done-memory"
    else
      warn "could not turn on team memory for the CTO lead"
      failed=1
    fi
  fi
  for role in $CTO_TEAMMATES; do
    _cto_teammate "$role" || {
      warn "could not set up the CTO teammate '$role'"
      failed=1
    }
  done
  return "$failed"
}

_cto_finish_setup() {
  if _cto_setup; then
    : >"$(cto_dir)/setup-done"
  else
    die "the CTO team is up but its setup is not complete (see above). Run teamctl cto start again."
  fi
}

_cto_start_first() { # <model>
  local model="$1" record
  record="$(cto_dir)/team.json"
  /bin/rm -f "$(cto_dir)/setup-done" "$(cto_dir)"/done-* "$(cto_dir)"/tasked-*
  "$JQ_BIN" -n --arg at "$(now_iso)" --arg root "$CTO_START_HOME" --arg key "$(project_key "$CTO_START_HOME")" \
    --arg model "$model" '{created_at: $at, root: $root, key: $key, model: $model}' >"$record.tmp" &&
    /bin/mv -f "$record.tmp" "$record" || die "could not write $record"
  if ! _cto_tc start "$model" --no-attach; then
    # With no lead on record no team was made, so the marker goes and the next start creates it.
    _cto_recorded "$WOLFMUX_LEAD_ROLE" || /bin/rm -f "$record"
    die "the CTO team did not start (see above)"
  fi
  _cto_finish_setup
  say "the CTO team is up. Attach: teamctl --team cto attach (from $CTO_START_HOME)"
}

_cto_start_again() { # <model or empty>
  local model="$1" role done_before=0 failed=0
  [ ! -e "$(cto_dir)/setup-done" ] || done_before=1
  if cto_lead_running; then
    if [ "$done_before" -eq 1 ]; then
      say "the CTO team is running (session $(cto_session)); attach: teamctl --team cto attach"
      return 0
    fi
  else
    if [ -n "$model" ]; then
      _cto_tc restart "$WOLFMUX_LEAD_ROLE" --continue --model "$model" || die "could not restart the CTO lead (see above)"
    else
      _cto_tc restart "$WOLFMUX_LEAD_ROLE" --continue || die "could not restart the CTO lead (see above)"
    fi
  fi
  if [ "$done_before" -eq 0 ]; then
    _cto_finish_setup
    return 0
  fi
  for role in $CTO_TEAMMATES; do
    _cto_teammate "$role" || {
      warn "could not bring back the CTO teammate '$role'"
      failed=1
    }
  done
  return "$failed"
}

_cto_start_locked() { # <model or empty> — under both locks
  local model="$1" record recorded_root home
  record="$(cto_dir)/team.json"
  if cto_exists; then
    recorded_root="$("$JQ_BIN" -r '.root // empty' "$record" 2>/dev/null || true)"
    home="$(_cto_home_path || cto_home)"
    [ "$recorded_root" = "$home" ] ||
      die "the CTO team was created with home '$recorded_root', not '$home' (moved data dir?). No second team is made; fix or move back $record." 1
  fi
  _cto_home_ensure
  CTO_START_HOME="$(_cto_home_path)" || die "cannot enter $(cto_home)"
  # team.json with no lead on record is a first start that was cut off: there is no team yet.
  if cto_exists && _cto_recorded "$WOLFMUX_LEAD_ROLE"; then
    _cto_start_again "$model"
  else
    [ -n "$model" ] || model="$(_cto_model_default)" || die "no model for the CTO lead; name one: teamctl cto start <model>"
    _cto_start_first "$model"
  fi
}

# _cto_start_lock_take <lock> <dead holder> — remove a stale lock. The rename is atomic, so of two
# waiters one gets it. If what was renamed is no longer the holder we judged (another waiter took
# the stale one over first), it is given back. 0: the stale lock is gone.
_cto_start_lock_take() {
  local lock="$1" holder="$2" moved
  moved="$lock.stale.$$.$RANDOM"
  /bin/mv "$lock" "$moved" 2>/dev/null || return 1
  if [ "$(/bin/cat "$moved/pid" 2>/dev/null || true)" != "$holder" ]; then
    [ -e "$lock" ] || /bin/mv "$moved" "$lock" 2>/dev/null || true
    /bin/rm -rf "$moved"
    return 1
  fi
  /bin/rm -rf "$moved"
}

# _cto_start_lock — one `cto start` at a time, for as long as it takes. The registry lock is meant
# for short writes, so the wait is done on this one. A holder that died is taken over.
_cto_start_lock() {
  local lock holder waited=0
  lock="$(cto_dir)/.start-lock"
  /bin/mkdir -p "$(cto_dir)" || die "cannot create $(cto_dir)"
  while ! /bin/mkdir "$lock" 2>/dev/null; do
    holder="$(/bin/cat "$lock/pid" 2>/dev/null || true)"
    if { [ -n "$holder" ] && ! kill -0 "$holder" 2>/dev/null; } || { [ -z "$holder" ] && [ "$waited" -ge 10 ]; }; then
      ! _cto_start_lock_take "$lock" "$holder" || continue
    fi
    waited=$((waited + 1))
    [ "$waited" -le $((WOLFMUX_CTO_START_WAIT * 5)) ] || die "another teamctl cto start is still running (pid ${holder:-unknown})"
    sleep 0.2
  done
  printf '%s\n' "$$" >"$lock/pid"
}

_cto_cmd_start() { # [<model>]
  local model="" rc
  while [ "$#" -gt 0 ]; do
    case "$1" in
      -*) die_usage "unknown option for cto start: $1" ;;
      *)
        [ -z "$model" ] || die_usage "usage: teamctl cto start [<model>]"
        model="$1"
        ;;
    esac
    shift
  done
  require_operator "cto start" "every project on this machine (it creates the CTO team)" "ask your lead"
  require_tools
  if [ -n "$model" ]; then
    model_info "$model" || die_usage "unknown model '$model' (known: $WOLFMUX_MODEL_KEYS)"
  fi
  # The first start only: a typed word from the human (lib/operator.sh), before anything is made.
  if ! cto_exists && [ "$(type -t operator_confirm)" = function ]; then
    operator_confirm "teamctl cto start" || die "'teamctl cto start' was not confirmed; nothing was changed" 77
  fi
  _cto_start_lock
  # In a subshell, so that a die inside still leaves the locks released.
  local had_e=0
  case "$-" in *e*) had_e=1 ;; esac
  set +e
  (
    set -e
    cto_registry_lock || die "the CTO registry is locked by another command; try again"
    trap 'cto_registry_unlock' EXIT
    _cto_start_locked "$model"
  )
  rc=$?
  [ "$had_e" -eq 0 ] || set -e
  /bin/rm -rf "$(cto_dir)/.start-lock"
  return "$rc"
}

# --- the dispatcher ----------------------------------------------------------------

# cmd_cto <sub> ... — start is here; every other subcommand is cto_cmd_<sub> in its own library
cmd_cto() {
  local sub="${1:-}"
  [ "$#" -eq 0 ] || shift
  case " $CTO_SUBCOMMANDS " in
    *" ${sub:-none} "*) ;;
    *) die_usage "usage: teamctl cto <$CTO_SUBCOMMANDS>" ;;
  esac
  if [ "$sub" = start ]; then
    type cto_registry_lock >/dev/null 2>&1 || die "teamctl cto start is not built yet" 69
    _cto_cmd_start "$@"
    return
  fi
  type "cto_cmd_$sub" >/dev/null 2>&1 || die "teamctl cto $sub is not built yet" 69
  "cto_cmd_$sub" "$@"
}

#!/bin/bash
# codexfix.sh: Codex conversations (#44) and Codex login state (#45), stage 1 of t74.
# These checks FAIL on v1.29.2 on purpose: they describe what the build must do.
# Standalone: own temp dir, own tmux socket, tests/stub-agent as the "Codex" launcher (it
# prints its argv as STUB lines), a fake `codex` binary on PATH for the login probe. No model
# call, nothing of the real ~/.codex, ~/.wolfmux or the running teams is read.
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
TOP="$(mktemp -d "${TMPDIR:-/tmp}/wolfmux-cx.XXXXXX")"
export WOLFMUX_HOME="$REPO/config/wolfmux"
export WOLFMUX_BIN_DIR="$REPO/bin"
export WOLFMUX_LAUNCHER_ASTRA="$REPO/tests/stub-agent"
export WOLFMUX_LAUNCHER_FABLE="$REPO/tests/stub-agent"
unset WOLFMUX_ROOT TEAM_ROLE BEADS_ACTOR WOLFMUX_IDENTITY WOLFMUX_NOTIFY WOLFMUX_SPLASH WOLFMUX_METERED TMUX TMUX_PANE
unset WOLFMUX_TEAM WOLFMUX_TEAM_ARG WOLFMUX_SESSION WOLFMUX_WORKTREE WOLFMUX_BRANCH WOLFMUX_MODEL WOLFMUX_EXTRA_SETTINGS
unset WOLFMUX_RUN_DIR BEADS_DIR CODEX_HOME
export WOLFMUX_STORE=native
export WOLFMUX_DATA="$TOP/data"
export WOLFMUX_TMUX_SOCKET="wolfmux-cx-$$"
export WOLFMUX_CODEX_SESSIONS="$TOP/codex-sessions"
export HOME="$TOP/home"
JQ="$(command -v jq)"
teamctl() { "$REPO/bin/teamctl" "$@"; }
as() { # <role> <team> <args...>: run teamctl inside that agent's pane
  local role="$1" team="$2"
  shift 2
  WOLFMUX_TEAM="$team" BEADS_ACTOR="$role" TEAM_ROLE="$role" "$REPO/tests/in-pane" "$@"
}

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
cleanup() {
  tmux -L "$WOLFMUX_TMUX_SOCKET" kill-server >/dev/null 2>&1
  /bin/rm -f "${TMUX_TMPDIR:-/tmp}/tmux-$(id -u)/$WOLFMUX_TMUX_SOCKET"
  /bin/rm -rf "$TOP"
}
trap cleanup EXIT

# A project with two teams, each with a Codex (astra) lead, in ONE directory: the shared root.
/bin/mkdir -p "$TOP/home" "$TOP/proj" "$TOP/bin" "$WOLFMUX_CODEX_SESSIONS"
git -C "$TOP/proj" init -q -b main && git -C "$TOP/proj" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
cd "$TOP/proj" || exit 1
ID_DEFAULT=11111111-1111-4111-8111-111111111111
ID_NIGHT=22222222-2222-4222-8222-222222222222
ID_OLD=33333333-3333-4333-8333-333333333333
# The newest rollout of the directory belongs to ANOTHER conversation: what `resume --last` would pick.
/bin/mkdir -p "$WOLFMUX_CODEX_SESSIONS/2026/12/06"
printf '{"type":"session_meta","payload":{"id":"%s","cwd":"%s"}}\n' "$ID_OLD" "$TOP/proj" \
  >"$WOLFMUX_CODEX_SESSIONS/2026/12/06/rollout-2026-12-06T00-00-00-$ID_OLD.jsonl"
teamctl start astra --no-attach --skip-beads >/dev/null 2>&1
teamctl start astra --team night --no-attach --skip-beads >/dev/null 2>&1
sleep 1

# What Codex's `notify` program is given after each finished turn: the thread id is in it.
# (docs: github.com/openai/codex codex-rs/hooks/src/legacy_notify.rs: agent-turn-complete has `thread-id`)
turn_done() { # <role> <team> <thread-id>
  as "$1" "$2" _notify --codex "{\"type\":\"agent-turn-complete\",\"thread-id\":\"$3\",\"turn-id\":\"t1\",\"cwd\":\"$TOP/proj\",\"input-messages\":[],\"last-assistant-message\":\"ok\"}"
}
argv_of() { teamctl capture lead --team "$1" --all 2>/dev/null; }
sid_of() { teamctl status --json --team "$1" | "$JQ" -r '[.agents[] | select(.role == "lead")][0].session_id // ""'; }

echo "== #44 one conversation per Codex role"
turn_done lead default "$ID_DEFAULT"
turn_done lead night "$ID_NIGHT"
check "#44: a finished Codex turn puts its thread id on the role's record (status --json session_id)" '[ "$(sid_of default)" = "$ID_DEFAULT" ] && [ "$(sid_of night)" = "$ID_NIGHT" ]'
check "#44: restart --continue launches codex resume <its own id>" 'teamctl restart lead --continue --team default </dev/null && sleep 1 && argv_of default | grep -q "STUB resumecodex=$ID_DEFAULT"'
check "#44: ... and never resume --last (the stand-in prints lastarg=--last for it)" 'argv_of default | grep -q "STUB resumecodex=$ID_DEFAULT" && ! argv_of default | tail -20 | grep -q "STUB lastarg=--last"'
check "#44: the second team's lead comes back on ITS id, not the first team's" 'teamctl restart lead --continue --team night </dev/null && sleep 1 && argv_of night | grep -q "STUB resumecodex=$ID_NIGHT"'
check "#44: restart --resume <id> is accepted for a Codex agent" 'teamctl restart lead --resume "$ID_NIGHT" --team default </dev/null; sleep 1; argv_of default | grep -q "STUB resumecodex=$ID_NIGHT" || false'
check "#44: --resume of an id another Codex role holds is refused (two agents, one conversation)" 'teamctl restart lead --resume "$ID_DEFAULT" --team night </dev/null 2>&1 | grep -qi "on record"'
# A Codex role with no id on record, in a directory another Codex agent also uses: no guess.
teamctl stop lead --team night >/dev/null 2>&1
for rec in "$WOLFMUX_DATA"/state/*/agents/lead.json "$WOLFMUX_DATA"/state/*/teams/night/agents/lead.json; do
  [ -f "$rec" ] && grep -q "$ID_NIGHT" "$rec" && "$JQ" '.session_id = ""' "$rec" >"$rec.new" && /bin/mv "$rec.new" "$rec"
done
check "#44: no id on record and a shared directory: --continue is refused, with the reason" 'out="$(teamctl restart lead --continue --team night </dev/null 2>&1)"; [ $? -ne 0 ] && printf "%s" "$out" | grep -qi "shares its directory"'

echo "== #45 a Codex agent that cannot sign in is not 'running'"
# Fake codex: `codex login status` exits 1; the rollout of the agent's own thread ends in the error.
cat >"$TOP/bin/codex" <<'EOF'
#!/bin/bash
case "$1 ${2:-}" in
  "login status") echo "Not logged in" >&2; exit 1 ;;
  "--version "*) echo "codex-cli 0.0.0-fake" ;;
esac
EOF
chmod +x "$TOP/bin/codex"
printf '%s\n' '{"type":"session_meta","payload":{"id":"'"$ID_DEFAULT"'","cwd":"'"$TOP/proj"'"}}' \
  '{"type":"event_msg","payload":{"type":"error","message":"Your access token could not be refreshed because your refresh token was revoked. Please log out and sign in again.","codex_error_info":"unauthorized"}}' \
  >"$WOLFMUX_CODEX_SESSIONS/2026/12/06/rollout-2026-12-06T01-00-00-$ID_DEFAULT.jsonl"
teamctl restart lead --continue --team default </dev/null >/dev/null 2>&1
sleep 1
check "#45: status --json shows state auth-failed for the agent whose rollout ends in the sign-in error" 'teamctl status --json --team default | "$JQ" -e "[.agents[] | select(.role == \"lead\")][0].state == \"auth-failed\""'
check "#45: the plain status table says auth-failed, not running" 'teamctl status --team default | grep -E "^ *lead" | grep -q "auth-failed"'
check "#45 (guard, passes now): the other team (its own thread has no error) stays running" 'teamctl status --json --team night | "$JQ" -e "[.agents[] | select(.role == \"lead\")][0].state != \"auth-failed\""'
check "#45: the founder/lead is told once: a message that names the agent and says: codex login" 'teamctl send --help >/dev/null 2>&1; /usr/bin/sqlite3 "$(find "$WOLFMUX_DATA" -name "*.db" | head -1)" "select count(*) from msg where body like \"%codex login%\"" | grep -q "^1$"'
check "#45: mail typed into an auth-failed pane is not marked delivered (shared point with wake)" 'false # needs the delivery code owned by wake: written when that is agreed; see the report'
check "#45 (guard, passes now): doctor already reports codex login status from the Codex on PATH" 'PATH="$TOP/bin:$PATH" teamctl doctor --probe 2>&1 | grep -qi "codex login status: Not logged in"'
check "#45: doctor --probe names the agents still running on the old login and the relaunch command" 'PATH="$TOP/bin:$PATH" teamctl doctor --probe 2>&1 | grep -q "teamctl restart --continue --auth-failed"'
check "#45: one command relaunches every auth-failed agent on its own conversation" 'teamctl restart --auth-failed </dev/null && sleep 1 && argv_of default | grep -q "STUB resumecodex=$ID_DEFAULT"'

echo
printf '%s passed, %s failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]

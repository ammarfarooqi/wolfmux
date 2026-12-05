#!/bin/bash
# reader.sh - the reader-model policy of release 1b: what the launcher passes so that an agent's
# in-process helpers run on a cheaper model. Claude Code: CLAUDE_CODE_SUBAGENT_MODEL in the settings
# plus an `Explore` definition (--agents). Codex: -c agents.default_subagent_model. Third-party
# providers: nothing. Off: nothing.
#
# Isolated: its own tmux server (socket wolfmux-rdr-<pid>), state directory, throwaway git
# repository, stub launcher that only records what it was given, native store. No model calls.
#
#   tests/reader.sh
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/wolfmux-rdr.XXXXXX")"
WORK="$(cd "$WORK" && pwd -P)"
SEEN="$WORK/seen"
/bin/mkdir -p "$SEEN"
export WOLFMUX_HOME="$REPO/config/wolfmux"
export WOLFMUX_BIN_DIR="$REPO/bin"
export WOLFMUX_DATA="$WORK/data"
export WOLFMUX_TMUX_SOCKET="wolfmux-rdr-$$"
export WOLFMUX_CLAUDE_PROJECTS="$WORK/claude-projects"
export WOLFMUX_CODEX_SESSIONS="$WORK/codex-sessions"
unset WOLFMUX_ROOT TEAM_ROLE BEADS_ACTOR WOLFMUX_NOTIFY WOLFMUX_SPLASH WOLFMUX_METERED TMUX TMUX_PANE BEADS_DIR
unset WOLFMUX_TEAM WOLFMUX_TEAM_ARG WOLFMUX_SESSION WOLFMUX_WORKTREE WOLFMUX_BRANCH WOLFMUX_MODEL WOLFMUX_EXTRA_SETTINGS WOLFMUX_RUN_DIR
unset WOLFMUX_READER_MODEL CLAUDE_CODE_SUBAGENT_MODEL
export WOLFMUX_NOTIFY=off WOLFMUX_SPLASH=off

# The launcher of every model used here: one file per argument, and a copy of the settings.
STUB="$WORK/launcher"
cat >"$STUB" <<EOF
#!/bin/bash
d="$SEEN/\$TEAM_ROLE"
/bin/rm -rf "\$d"; /bin/mkdir -p "\$d"
n=0
for a in "\$@"; do n=\$((n + 1)); printf '%s' "\$a" >"\$d/arg.\$n"; printf '%s\n' "\$a" >>"\$d/args"; done
[ -z "\${WOLFMUX_EXTRA_SETTINGS:-}" ] || /bin/cp "\$WOLFMUX_EXTRA_SETTINGS" "\$d/settings"
: >"\$d/done"
exec /bin/cat
EOF
chmod +x "$STUB"
export WOLFMUX_LAUNCHER_SONNET="$STUB" WOLFMUX_LAUNCHER_ASTRA="$STUB" WOLFMUX_LAUNCHER_GLM53="$STUB"
teamctl() { "$REPO/bin/teamctl" "$@"; }
JQ="$(command -v jq)"
SENTENCE="Reading to find (search, files, logs, diffs): use a helper and ask for file and line numbers"

passed=0
failed=0
check() { # <description> <command string>, in a subshell
  if (eval "$2") >"$WORK/check.out" 2>&1; then
    passed=$((passed + 1))
    printf '  ok    %s\n' "$1"
  else
    failed=$((failed + 1))
    printf '  FAIL  %s\n' "$1"
    /usr/bin/sed 's/^/        /' "$WORK/check.out" | /usr/bin/head -10
  fi
}
cleanup() {
  if [ -n "${KEEP:-}" ]; then echo "kept $WORK"; return 0; fi
  tmux -L "$WOLFMUX_TMUX_SOCKET" kill-server >/dev/null 2>&1
  /bin/rm -f "${TMUX_TMPDIR:-/tmp}/tmux-$(id -u)/$WOLFMUX_TMUX_SOCKET"
  /bin/rm -rf "$WORK"
}
trap cleanup EXIT

await() { # <role>
  local i=0
  while [ ! -f "$SEEN/$1/done" ]; do
    i=$((i + 1))
    [ "$i" -lt 100 ] || { echo "the launcher of $1 never ran" >&2; exit 1; }
    sleep 0.1
  done
}
relaunch() { # restart every agent, so each is launched under the policy as it is now
  local r
  for r in lead cw gw xw; do
    /bin/rm -f "$SEEN/$r/done"
    teamctl restart "$r" >"$WORK/restart.out" 2>&1 || { cat "$WORK/restart.out" >&2; exit 1; }
    await "$r"
  done
}

/bin/mkdir -p "$WORK/project"
cd "$WORK/project" || exit 1
git init -q -b main
echo hello >README.md
git add -A
git -c user.name=t -c user.email=t@example.invalid commit -qm "initial commit"
WOLFMUX_STORE=native teamctl start sonnet --no-attach --skip-beads >/dev/null 2>&1 || exit 1
await lead
teamctl spawn cw sonnet >/dev/null 2>&1 || exit 1
teamctl spawn gw glm53 >/dev/null 2>&1 || exit 1
teamctl spawn xw astra >/dev/null 2>&1 || exit 1
for r in cw gw xw; do await "$r"; done

has() { grep -qF -- "$2" "$SEEN/$1/args"; }                   # <role> <text>
setting() { "$JQ" -r "$2" "$SEEN/$1/settings"; }              # <role> <jq>
subagent_env() { setting "$1" '.env.CLAUDE_CODE_SUBAGENT_MODEL // "none"'; }
agents_json() { # <role>: the value after --agents
  local n
  n="$(grep -lx -- '--agents' "$SEEN/$1"/arg.* | head -1)"
  [ -n "$n" ] || return 1
  n="${n##*.}"
  cat "$SEEN/$1/arg.$((n + 1))"
}
# nothing <role>: not one trace of the policy in what the launcher got
nothing() {
  ! has "$1" "--agents" && ! has "$1" "default_subagent_model" && ! has "$1" "$SENTENCE" &&
    { [ ! -f "$SEEN/$1/settings" ] || ! grep -q SUBAGENT "$SEEN/$1/settings"; }
}

echo "== off (the default): nothing changes"
for r in lead cw gw xw; do check "$r gets nothing" "nothing $r"; done
/bin/cp "$SEEN/lead/settings" "$WORK/lead.off"
/bin/cp "$SEEN/cw/settings" "$WORK/cw.off"
argc() { /bin/ls "$SEEN/$1"/arg.* | wc -l | tr -d ' '; }
cw_argc="$(argc cw)" gw_argc="$(argc gw)" xw_argc="$(argc xw)"

echo "== haiku: Claude lead and worker"
teamctl policy reader-model haiku >/dev/null 2>&1 || exit 1
relaunch
for r in lead cw; do
  check "$r: the settings name the subagent model" "[ \"\$(subagent_env $r)\" = haiku ]"
  check "$r: --agents defines Explore on that model" "[ \"\$(agents_json $r | \"\$JQ\" -r '.Explore.model')\" = haiku ]"
  check "$r: Explore has read tools only" \
    "[ \"\$(agents_json $r | \"\$JQ\" -r '.Explore.tools | join(\",\")')\" = Read,Grep,Glob,Bash ]"
  check "$r: Explore has a description and a prompt" \
    "agents_json $r | \"\$JQ\" -e '.Explore | (.description | length > 0) and (.prompt | length > 0)'"
  check "$r: the sentence is in the prompt" "has $r \"\$SENTENCE\""
  check "$r: no Codex override" "! has $r default_subagent_model"
done
check "the settings differ from off by that one entry" \
  "[ \"\$(\"\$JQ\" -S 'del(.env.CLAUDE_CODE_SUBAGENT_MODEL)' \"\$SEEN/cw/settings\")\" = \"\$(\"\$JQ\" -S . \"\$WORK/cw.off\")\" ]"

echo "== Codex"
check "a Codex worker gets its own reader model by -c" "has xw 'agents.default_subagent_model=\"gpt-6-luna\"'"
check "-c comes right before it" "grep -B1 -F 'agents.default_subagent_model' \"\$SEEN/xw/args\" | head -1 | grep -qx -- -c"
check "the sentence is in the Codex prompt" "has xw \"\$SENTENCE\""
check "no --agents for Codex" "! has xw --agents"

echo "== third-party providers: not applied"
check "the GLM worker gets nothing" "nothing gw"
check "the GLM worker has as many arguments as with the policy off" "[ \"\$(argc gw)\" = \"$gw_argc\" ]"

echo "== a claude:<id> value is passed as the id"
teamctl policy reader-model claude:claude-haiku-5-5 >/dev/null 2>&1 || exit 1
relaunch
check "env" '[ "$(subagent_env cw)" = claude-haiku-5-5 ]'
check "Explore" '[ "$(agents_json cw | "$JQ" -r .Explore.model)" = claude-haiku-5-5 ]'

echo "== off again: as before"
teamctl policy reader-model off >/dev/null 2>&1 || exit 1
relaunch
for r in lead cw gw xw; do check "$r gets nothing" "nothing $r"; done
check "the lead's settings are byte for byte the first ones" 'cmp "$SEEN/lead/settings" "$WORK/lead.off"'
check "the worker's settings are byte for byte the first ones" 'cmp "$SEEN/cw/settings" "$WORK/cw.off"'
check "argument counts as at the start" \
  "[ \"\$(argc cw) \$(argc gw) \$(argc xw)\" = \"$cw_argc $gw_argc $xw_argc\" ]"

echo
echo "reader.sh: $passed passed, $failed failed"
[ "$failed" -eq 0 ]

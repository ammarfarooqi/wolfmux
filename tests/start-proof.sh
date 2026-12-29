#!/bin/bash
# start-proof.sh — `teamctl start` from a caller with no agent role asks for the
# same proof of the human as the other commands (lib/policy.sh caller_no_role_proven).
#
# The real bin/teamctl and every library, a throwaway HOME, WOLFMUX_DATA and tmux socket, stub
# agents, no model calls. A suite has no login terminal, and an agent running it must not pass as
# the human, so the run uses a COPY of the tree whose process table is read from a file: the walk
# over that table (_op_walk) is the real one. tests/operator.sh proves the real readers.
#
#   tests/start-proof.sh
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/wm-sp.XXXXXX")"
WORK="$(cd "$WORK" && pwd -P)"
SOCK="wm-sp-$$"
cleanup() {
  tmux -L "$SOCK" kill-server >/dev/null 2>&1
  /bin/rm -f "${TMUX_TMPDIR:-/tmp}/tmux-$(id -u)/$SOCK"
  /bin/rm -rf "$WORK"
}
trap cleanup EXIT

if ! command -v tmux >/dev/null 2>&1 || ! command -v jq >/dev/null 2>&1 || ! command -v git >/dev/null 2>&1; then
  echo "tests/start-proof.sh needs tmux, jq and git; nothing to test here without them."
  exit 0
fi

TREE="$WORK/tree"
/bin/mkdir -p "$TREE" "$WORK/home" "$WORK/p1" "$WORK/p2" "$WORK/data" "$WORK/claude-projects"
(cd "$REPO" && tar -cf - bin config tests) | tar -xf - -C "$TREE" || exit 1
cat >>"$TREE/config/wolfmux/lib/operator.sh" <<EOF

# --- appended by tests/start-proof.sh to this COPY only: the table is $WORK/ps, ME is the caller ---
_op_ps_table() { /usr/bin/sed "s/ME/\$\$/" "$WORK/ps"; }
_op_pane_pids() { :; }
_op_pane_ttys() { :; }
_op_agent_panes() { :; }
_op_ssh_loopback() { return 1; }
EOF

ME_UID="$(id -u)"
from() { # <terminal> — where the next command is typed
  case "$1" in
    iterm2) printf 'ME 52 %s ttys009 bash bash teamctl\n52 51 %s ttys009 zsh -zsh\n51 50 0 ttys009 login /usr/bin/login -fpl me\n50 1 %s ?? iTerm2 /Applications/iTerm.app/Contents/MacOS/iTerm2\n' "$ME_UID" "$ME_UID" "$ME_UID" ;;
    vscode) printf 'ME 52 %s ttys009 bash bash teamctl\n52 50 %s ttys009 zsh -zsh\n50 1 %s ?? Electron /Applications/Visual_Studio_Code.app/Contents/MacOS/Electron\n' "$ME_UID" "$ME_UID" "$ME_UID" ;;
    agent) printf 'ME 52 %s ttys009 bash bash teamctl\n52 51 %s ttys009 claude claude\n51 50 0 ttys009 login /usr/bin/login -fpl me\n50 1 %s ?? iTerm2 iTerm2\n' "$ME_UID" "$ME_UID" "$ME_UID" ;;
  esac >"$WORK/ps"
  printf '1 0 0 ?? launchd launchd\n' >>"$WORK/ps"
}

# the suite is "you": none of the identity of whoever runs it
for v in $(compgen -v WOLFMUX_); do unset "$v"; done
unset TEAM_ROLE BEADS_ACTOR BEADS_DIR TMUX TMUX_PANE STY BASH_ENV ENV
export HOME="$WORK/home" WOLFMUX_DATA="$WORK/data"
export WOLFMUX_HOME="$TREE/config/wolfmux" WOLFMUX_BIN_DIR="$TREE/bin" WOLFMUX_TMUX_SOCKET="$SOCK"
export WOLFMUX_LAUNCHER_ASTRA="$TREE/tests/stub-agent" WOLFMUX_LAUNCHER_OPUS="$TREE/tests/stub-agent"
export WOLFMUX_LAUNCHER_SONNET="$TREE/tests/stub-agent" WOLFMUX_LAUNCHER_HAIKU="$TREE/tests/stub-agent"
export WOLFMUX_CLAUDE_PROJECTS="$WORK/claude-projects" WOLFMUX_CODEX_SESSIONS="$WORK/codex-sessions"
export WOLFMUX_RESTORE_LOAD=1 WOLFMUX_RESTORE_LIMIT_WAIT=0 WOLFMUX_RESTORE_UP_MAX=5 WOLFMUX_RESTORE_WAIT_MAX=0
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid

for p in p1 p2; do
  (cd "$WORK/$p" && git init -q -b main && echo "$p" >README.md && git add -A && git commit -qm first) || exit 1
done
P1="$WORK/p1" P2="$WORK/p2" OUT="$WORK/out"
printf 'the first task\n' >"$WORK/handover.md"

# you <dir> <args...> — teamctl with no role and stdin closed, output in $OUT
you() { local d="$1"; shift; (cd "$d" && "$TREE/bin/teamctl" "$@") >"$OUT" 2>&1 </dev/null; }
ag() { # <dir> <team> <role> <args...> — teamctl as that agent, from inside its own pane
  local d="$1" team="$2" role="$3"
  shift 3
  (cd "$d" && env TEAM_ROLE="$role" WOLFMUX_TEAM="$team" BEADS_ACTOR="$team.$role" WOLFMUX_IDENTITY="$team.$role" \
    "$TREE/tests/in-pane" "$@") >"$OUT" 2>&1 </dev/null
}
state_of() { # <dir> — every file of that project's state with its checksum
  find "$WOLFMUX_DATA"/state/"$(basename "$1")"-?????? -type f -exec /usr/bin/cksum {} + 2>/dev/null | sort
}
team_dir() { /bin/ls -d "$WOLFMUX_DATA"/state/"$(basename "$1")"-??????/teams/"$2" 2>/dev/null; }

passed=0
failed=0
check() { # <description> <command string>
  if eval "$2" >/dev/null 2>&1; then
    passed=$((passed + 1)); printf '  pass  %s\n' "$1"
  else
    failed=$((failed + 1)); printf '  FAIL  %s\n' "$1"
    sed -n '1,12s/^/        | /p' "$OUT"
  fi
}
has() { grep -q -- "$1" "$OUT"; }
# refused — 77, and one line that names the terminals that work
refused() { [ "$1" = 77 ] && [ "$(grep -c 'plain iTerm2' "$OUT")" = 1 ] && has 'Terminal, iTerm2, Ghostty, Alacritty'; }

echo "== the proof is off: no role is the human, as before"
from vscode
check "a team starts from any terminal" 'you "$P1" --team fe start opus --no-attach'

echo "== the proof is on (a delivery policy of one team in the project)"
from iterm2
check "the human turns review-gate on" 'you "$P1" --team fe policy review-gate on'
state_of "$P1" >"$WORK/before"
for where in agent vscode; do
  from "$where"
  check "start with no role is refused ($where)" 'you "$P1" --team new start opus --no-attach; refused $?'
  check "with --handover-file too ($where)" 'you "$P1" --team new start opus --no-attach --handover-file "$WORK/handover.md"; refused $?'
  check "and with a policy option ($where)" 'you "$P1" --team new start opus --no-attach --worker-spawn on; refused $?'
done
check "nothing was written: no team, no message, no policy" 'state_of "$P1" | cmp - "$WORK/before" && [ -z "$(team_dir "$P1" new)" ]'
check "inside tmux it says so" '(export TMUX=/x/other,1,0 TMUX_PANE=%99; you "$P1" --team new start opus --no-attach; refused $?) && has "inside tmux.*open a plain iTerm2 window"'
from iterm2
check "the proven human starts it, with a handover" 'you "$P1" --team new start opus --no-attach --handover-file "$WORK/handover.md"'
check "the team is there" '[ -f "$(team_dir "$P1" new)/meta.json" ]'
from agent
check "a founding lead starts a team" 'ag "$P1" fe lead --team sub start opus --no-attach && [ -f "$(team_dir "$P1" sub)/meta.json" ]'

echo "== the proof is on because a CTO exists"
tmux -L "$SOCK" kill-server >/dev/null 2>&1
/bin/mkdir -p "$WOLFMUX_DATA/cto"
printf '{}\n' >"$WOLFMUX_DATA/cto/team.json"
from vscode
check "start in a project with no policy is refused" 'you "$P2" --team x start opus --no-attach; refused $?'
check "and nothing of that team exists" '[ -z "$(team_dir "$P2" x)" ]'

printf '\nstart-proof: %s passed, %s failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]

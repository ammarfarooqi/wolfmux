#!/bin/bash
# cto-e2e.sh — release 5 end to end, after integration: the human starts the CTO and grants a
# project; the CTO reaches that project's lead; the lead reports up; the human channel goes
# through the CTO only while its lead runs. The real bin/teamctl with every library, native
# stores, a throwaway HOME, WOLFMUX_DATA and tmux socket, stub agents, no model calls.
#
# The human's checks (lib/operator.sh) look at the process tree and /dev/tty, which a suite does
# not have (and an agent running it must not pass). The run therefore uses a COPY of the tree in
# the temp dir, whose seam functions say "a login terminal, no panes, the word is typed back".
# The repository's own operator.sh is never touched; tests/operator.sh proves the real checks.
#
#   tests/cto-e2e.sh
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/wm-ce.XXXXXX")"
WORK="$(cd "$WORK" && pwd -P)"
SOCK="wm-ce-$$"
cleanup() {
  tmux -L "$SOCK" kill-server >/dev/null 2>&1
  /bin/rm -f "${TMUX_TMPDIR:-/tmp}/tmux-$(id -u)/$SOCK"
  if [ -n "${CTO_E2E_KEEP:-}" ]; then echo "kept: $WORK"; else /bin/rm -rf "$WORK"; fi
}
trap cleanup EXIT

if ! command -v tmux >/dev/null 2>&1 || ! command -v jq >/dev/null 2>&1 || ! command -v git >/dev/null 2>&1; then
  echo "tests/cto-e2e.sh needs tmux, jq and git; nothing to test here without them."
  exit 0
fi

TREE="$WORK/tree"
/bin/mkdir -p "$TREE" "$WORK/home" "$WORK/p1" "$WORK/p2"
(cd "$REPO" && tar -cf - bin config tests) | tar -xf - -C "$TREE" || exit 1
printf 'kqzvmx\n' >"$WORK/tty"
cat >>"$TREE/config/wolfmux/lib/operator.sh" <<EOF

# --- appended by tests/cto-e2e.sh to this COPY only ---
# a root-owned /usr/bin/login on the caller's own terminal (t53 #2), no Wolfmux pane on it, no
# loopback ssh; the one-time word is fixed and the "terminal" is a file that holds it (t53 #3)
_op_ps_table() { printf '%s 51 %s ttys009 bash bash teamctl\n51 1 0 ttys009 login /usr/bin/login -fpl me\n1 0 0 ?? launchd launchd\n' "\$\$" "\$(id -u)"; }
_op_pane_pids() { :; }
_op_pane_ttys() { :; }
_op_agent_panes() { :; }
_op_ssh_loopback() { return 1; }
_op_tty() { printf '%s\n' "$WORK/tty"; }
_op_stdin_is() { :; }
_op_word() { printf 'kqzvmx'; }
EOF

export HOME="$WORK/home" WOLFMUX_DATA="$WORK/data"
export WOLFMUX_HOME="$TREE/config/wolfmux" WOLFMUX_BIN_DIR="$TREE/bin" WOLFMUX_TMUX_SOCKET="$SOCK"
export WOLFMUX_LAUNCHER_ASTRA="$TREE/tests/stub-agent" WOLFMUX_LAUNCHER_OPUS="$TREE/tests/stub-agent"
export WOLFMUX_LAUNCHER_SONNET="$TREE/tests/stub-agent" WOLFMUX_LAUNCHER_HAIKU="$TREE/tests/stub-agent"
export WOLFMUX_CLAUDE_PROJECTS="$WORK/claude-projects" WOLFMUX_CODEX_SESSIONS="$WORK/codex-sessions"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
# the suite is "you": none of the identity of whoever runs it
unset WOLFMUX_ROOT TEAM_ROLE BEADS_ACTOR BEADS_DIR WOLFMUX_IDENTITY WOLFMUX_NOTIFY WOLFMUX_SPLASH WOLFMUX_METERED TMUX TMUX_PANE
unset WOLFMUX_TEAM WOLFMUX_TEAM_ARG WOLFMUX_SESSION WOLFMUX_WORKTREE WOLFMUX_BRANCH WOLFMUX_MODEL WOLFMUX_EXTRA_SETTINGS WOLFMUX_IN_CHECK

for p in p1 p2; do
  (cd "$WORK/$p" && git init -q -b main && echo "$p" >README.md && git add -A && git commit -qm first) || exit 1
done
P1="$WORK/p1" CTOHOME="$WORK/data/cto/home"

OUT="$WORK/out"
# run <dir> <command...> — the command's output in $OUT, its status returned
run() { local d="$1"; shift; (cd "$d" && "$@") >"$OUT" 2>&1; }
you() { local d="$1"; shift; run "$d" "$TREE/bin/teamctl" "$@"; }
# ag <dir> <team> <role> <args...> — teamctl as that agent, from inside its own pane
ag() {
  local d="$1" team="$2" role="$3" actor="$3"
  shift 3
  [ "$team" = default ] || actor="$team.$role"
  run "$d" env TEAM_ROLE="$role" WOLFMUX_TEAM="$team" BEADS_ACTOR="$actor" WOLFMUX_IDENTITY="$actor" "$TREE/tests/in-pane" "$@"
}
fe() { ag "$P1" fe lead "$@"; }
cto() { ag "$CTOHOME" cto lead "$@"; }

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
db() { # <root> <sql> — a read of that project's native store
  local f
  f="$(/bin/ls -d "$WOLFMUX_DATA"/state/"$(basename "$1")"-??????/store.db 2>/dev/null | head -1)"
  [ -n "$f" ] && /usr/bin/sqlite3 -readonly "$f" "$2"
}

echo "== a project with a team, before any CTO"
check "p1 starts team fe, with a worker" 'you "$P1" --team fe start astra --no-attach && you "$P1" --team fe spawn backend astra'
check "its lead may write to the human, as always" 'fe send human "before the cto" "body"'
check "nothing of a CTO exists yet" '[ ! -e "$WOLFMUX_DATA/cto" ]'

echo "== cto start, grant"
check "the human starts the CTO" 'you "$WORK" cto start opus'
check "team.json, in this run's own data dir" '[ -f "$WOLFMUX_DATA/cto/team.json" ]'
check "lead, comms and checker run" 'you "$CTOHOME" --team cto status && has "lead .*running" && has "comms .*running" && has "checker .*running"'
check "the two standing tasks are filed" 'you "$CTOHOME" --team cto tasks --all && has "comms" && has "checker"'
check "a second start changes nothing" 'you "$WORK" cto start && has "is running"'
check "an agent may not grant (77)" 'fe cto grant "$WORK/p2"; [ $? = 77 ]'
check "nor may the CTO lead (77)" 'cto cto grant "$P1"; [ $? = 77 ]'
check "the human grants p1" 'you "$WORK" cto grant "$P1"'
check "cto projects lists p1, not p2" 'you "$WORK" cto projects && has "^p1 " && ! has "^p2 "'

echo "== the CTO reaches the lead"
check "cto.lead sends p1:fe.lead" 'cto send p1:fe.lead "Fix tags" "the body" && has "^p1:m[0-9]"'
check "fe.lead reads it, from cto" 'fe mail --peek && has "from cto: Fix tags"'
check "cto.lead tasks p1:fe.lead" 'cto task p1:fe.lead "Checkout bug" -d "fix it" && has "p1:t[0-9]"'
TASK="$(sed -n 's/.*p1:\(t[0-9][0-9]*\).*/\1/p' "$OUT" | head -1)"
check "the task is in p1, assigned fe.lead, created by cto" '[ "$(db "$P1" "select assignee || \" \" || created_by from task where title = \"Checkout bug\"")" = "fe.lead cto" ]'
check "a task to a worker across projects is refused (77)" 'cto task p1:fe.backend "no" -d x; [ $? = 77 ]'
check "an ungranted project is refused (77)" 'cto send p2:fe.lead "x" "y"; [ $? = 77 ]'
check "fe.lead may not address another project (77)" 'fe send p2:x.lead "x" "y"; [ $? = 77 ]'
check "cto.lead lists it with --project" 'cto --team fe tasks --project p1 && has "Checkout bug"'
check "fe.lead may not use --project (77)" 'fe tasks --project p1; [ $? = 77 ]'
check "a worker task carries the CTO task as its parent" '[ -n "$TASK" ] && fe task backend "Part 1" -d x --parent "$TASK" && [ "$(db "$P1" "select parent from task where title = \"Part 1\"")" = "$TASK" ]'

echo "== the lead reports up; one voice to the human"
check "fe.lead replies to cto" 'fe send cto "done soon" "status"'
check "the CTO lead has it, from p1:fe.lead" 'cto mail --peek && has "from p1:fe.lead: done soon"'
check "send human is refused while the CTO lead runs (77)" 'fe send human "may I" "x"; [ $? = 77 ] && has "only voice to the human"'
check "and nothing was filed" '[ "$(db "$P1" "select count(*) from msg where subject = \"may I\"")" = 0 ]'
check "the CTO may write to the human" 'ag "$CTOHOME" cto comms send human "digest" "one line"'
# p1's own store holds one message to the human, the home gets two: the counts cannot coincide
check "a second one" 'ag "$CTOHOME" cto comms send human "question" "another line"'
check "p1 session badge counts the CTO home inbox" 'you "$CTOHOME" _inbox-badge home-badge "$CTOHOME" cto && cp "$OUT" "$WORK/home.badge" && has "[1-9]" && you "$P1" _inbox-badge p1-badge "$P1" fe && cmp "$OUT" "$WORK/home.badge"'
check "the human inbox of p1 shows the CTO home message" 'you "$P1" --team fe _human-inbox --print && has "digest"'
check "cto ledger has the p1 line" 'you "$WORK" cto ledger && has "^p1:fe "'
check "the digest reads" 'you "$WORK" cto digest'

echo "== the reserved name"
check "founding a team cto in p1 is refused (64)" 'you "$P1" --team cto start astra --no-attach; [ $? = 64 ] && has "reserved"'

echo "== the CTO lead stops"
check "the human stops the CTO lead" 'you "$CTOHOME" --team cto stop lead'
check "send human is allowed again" 'fe send human "now direct" "x"'

echo "== revoke"
check "the human revokes p1" 'you "$WORK" cto revoke "$P1"'
check "projects is empty of p1" 'you "$WORK" cto projects && ! has "^p1 "'
check "cto inside p1 is no longer an address" '! fe send cto "after revoke" "x"'

printf '\ncto-e2e: %s passed, %s failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]

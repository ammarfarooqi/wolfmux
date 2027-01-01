#!/bin/bash
# cto-off.sh — release 5, the "feature off" proof. With no $WOLFMUX_DATA/cto, an ordinary team
# behaves as on release/v1.28.0: the same scenario runs on a copy of that release and on this tree,
# each on a throwaway native store with its own tmux server, HOME and stub agents, and the outputs
# (exit codes included) must be equal, and so must how every agent's prompt is ASSEMBLED. The protocol
# FILE is not compared with v1.28.0 (it changed on purpose): this tree's file is given to both trees,
# and the file itself is pinned by its sha256 (see PROTOCOL_SHA256 below).
#
# Scenario: start a team, spawn, task, tasks, send to the human from the lead, a worker and your
# own terminal, status, the inbox badge, start of a second team named "review", --team review.
#
# The old tree: $CTO_OFF_OLD_TREE (a folder with that release's files), else a git archive of
# $CTO_OFF_OLD_REF (default release/v1.28.0; release/v1.29.0 already holds release 5, so comparing
# with it would prove nothing). Neither available: it prints one SKIPPED line and exits 78, which
# tests/research/run-suite.sh counts as SKIPPED (never as a pass).
#
#   tests/cto-off.sh
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/wm-coff.XXXXXX")"
WORK="$(cd "$WORK" && pwd -P)"
OLD_REF="${CTO_OFF_OLD_REF:-release/v1.28.0}"
cleanup() {
  local s
  for s in old new; do
    tmux -L "wm-coff-$s-$$" kill-server >/dev/null 2>&1
    /bin/rm -f "${TMUX_TMPDIR:-/tmp}/tmux-$(id -u)/wm-coff-$s-$$"
  done
  if [ "${1:-}" = keep ]; then echo "kept: $WORK"; else /bin/rm -rf "$WORK"; fi
}
trap cleanup EXIT
[ -z "${CTO_OFF_KEEP:-}" ] || trap "cleanup keep" EXIT

if ! command -v tmux >/dev/null 2>&1 || ! command -v jq >/dev/null 2>&1; then
  echo "tests/cto-off.sh needs tmux and jq; nothing to test here without them."
  exit 0
fi

OLD="$WORK/old-tree"
/bin/mkdir -p "$OLD"
if [ -n "${CTO_OFF_OLD_TREE:-}" ] && [ -x "$CTO_OFF_OLD_TREE/bin/teamctl" ]; then
  (cd "$CTO_OFF_OLD_TREE" && tar -cf - .) | tar -xf - -C "$OLD" || exit 1
elif OLD_RESOLVED="$(for r in "$OLD_REF" "origin/$OLD_REF" "${OLD_REF#release/}" "refs/tags/${OLD_REF#release/}"; do
  git -C "$REPO" rev-parse --verify -q "$r^{commit}" 2>/dev/null && break
done)" && [ -n "$OLD_RESOLVED" ]; then
  # a fresh clone has no local release/v1.28.0 branch: origin/<ref> or the tag v1.28.0 is the same release (t111)
  git -C "$REPO" archive "$OLD_RESOLVED" | tar -xf - -C "$OLD" || exit 1
else
  echo "tests/cto-off.sh: no $OLD_REF here; nothing compared."
  echo "SKIPPED: set CTO_OFF_OLD_TREE to a checkout of release/v1.28.0"
  printf '\ncto-off: 0 passed, 0 failed, 1 skipped\n'
  exit 78
fi
# The protocol FILE has changed on purpose since v1.28.0 (t83 4d2d138, t96, t105, v1.29.2 9d03bbf), and
# will again, so the byte comparison below must not compare the file itself. It compares what must stay
# equal with no CTO on the machine: how each agent's prompt is ASSEMBLED (which parts, in which order,
# with which substitutions). So the old tree gets this tree's protocol file; an assembly change shows.
/bin/cp "$REPO/config/wolfmux/TEAM_PROTOCOL.md" "$OLD/config/wolfmux/TEAM_PROTOCOL.md" || exit 1
# the shims of this tree drive both versions the same way
/bin/cp "$REPO/tests/in-pane" "$REPO/tests/fake-ps" "$REPO/tests/stub-agent" "$REPO/tests/in-pane-server" "$OLD/tests/" || exit 1

# scenario <tree> <label> — prints the masked transcript of the scenario run with <tree>'s teamctl
scenario() {
  local tree="$1" label="$2" w="$WORK/$2"
  /bin/mkdir -p "$w/project" "$w/home"
  (
    export HOME="$w/home"
    export WOLFMUX_HOME="$tree/config/wolfmux" WOLFMUX_BIN_DIR="$tree/bin" WOLFMUX_DATA="$w/data"
    export WOLFMUX_TMUX_SOCKET="wm-coff-$label-$$"
    export WOLFMUX_LAUNCHER_ASTRA="$tree/tests/stub-agent" WOLFMUX_LAUNCHER_GLM53="$tree/tests/stub-agent"
    export WOLFMUX_CLAUDE_PROJECTS="$w/claude-projects" WOLFMUX_CODEX_SESSIONS="$w/codex-sessions"
    unset WOLFMUX_ROOT TEAM_ROLE BEADS_ACTOR BEADS_DIR WOLFMUX_IDENTITY WOLFMUX_NOTIFY WOLFMUX_SPLASH WOLFMUX_METERED TMUX TMUX_PANE
    unset WOLFMUX_TEAM WOLFMUX_TEAM_ARG WOLFMUX_SESSION WOLFMUX_WORKTREE WOLFMUX_BRANCH WOLFMUX_MODEL WOLFMUX_EXTRA_SETTINGS
    tc() { "$tree/bin/teamctl" "$@" 2>&1; echo "[exit $?]"; }
    as() { local r="$1"; shift; BEADS_ACTOR="$r" TEAM_ROLE="$r" "$tree/tests/in-pane" "$@" 2>&1; echo "[exit $?]"; }
    cd "$w/project" || exit 1
    git init -q -b main && echo hello >README.md && git add -A &&
      git -c user.name=t -c user.email=t@example.invalid commit -qm "initial commit"
    "$tree/bin/teamctl" start astra --no-attach >/dev/null 2>&1
    "$tree/bin/teamctl" spawn backend glm53 >/dev/null 2>&1
    sleep 1
    echo "== task (lead)"; as lead task backend "First task" -d "body text" -p 1
    echo "== tasks"; tc tasks --all
    echo "== send human from the lead"; as lead send human "a question" "which one?"
    echo "== send human from a worker"; as backend send human "worker asks" "body"
    echo "== send lead from the terminal"; tc send lead "hello" "from the terminal"
    echo "== send to cto (no CTO: an unknown role, as before)"; as lead send cto "to the cto" "x"
    echo "== status"; tc status
    echo "== badge"; tc _inbox-badge badge-session "$w/project" default
    echo "== start of a team named review"; tc --team review start astra --no-attach
    sleep 1
    echo "== status of review"; tc --team review status
    echo "== tasks of review"; tc --team review tasks --all
    echo "== mail (lead)"; as lead mail --peek
    # the session context each agent is started with (kept out of this transcript)
    "$tree/bin/teamctl" _prompt lead >"$w/lead.proto" 2>&1
    "$tree/bin/teamctl" _prompt backend >"$w/backend.proto" 2>&1
    "$tree/bin/teamctl" --team review _prompt lead >"$w/review-lead.proto" 2>&1
    # once a second team exists the first one has to be named
    "$tree/bin/teamctl" --team default _prompt lead >"$w/lead.proto" 2>&1
    "$tree/bin/teamctl" --team default _prompt backend >"$w/backend.proto" 2>&1
    echo "== no CTO files"; if [ -e "$WOLFMUX_DATA/cto" ]; then echo "cto directory exists"; else echo none; fi
  ) | sed -E -e "s|$w|<work>|g" -e "s|$tree|<tree>|g" -e "s|wm-coff-$label-$$|<socket>|g" \
    -e 's/[0-9]{4}-[0-9]{2}-[0-9]{2}[T ][0-9]{2}:[0-9]{2}(:[0-9]{2})?(\.[0-9]+)?Z?/<ts>/g' \
    -e 's/[0-9]{8}-[0-9]{6}/<ts>/g' -e 's/[0-9]+(s|m|h|d) ago/<ago>/g' \
    -e 's/^(  disk    )[0-9.]+ GB free /\1<n> GB free /' \
    -e 's/%[0-9]+/%<pane>/g' -e 's/[0-9a-f]{12}/<hash>/g' -e 's/project-[0-9a-f]{6}/project-<id>/g'
  local f
  for f in lead backend review-lead; do
    printf '######## %s\n' "$f"
    sed -E -e "s|$w|<work>|g" -e "s|$tree|<tree>|g" -e "s|wm-coff-$label-$$|<socket>|g" \
      -e 's/[0-9]{8}-[0-9]{6}/<ts>/g' -e 's/[0-9a-f]{12}/<hash>/g' -e 's/project-[0-9a-f]{6}/project-<id>/g' \
      -e 's/[0-9]{4}-[0-9]{2}-[0-9]{2}[T ][0-9]{2}:[0-9]{2}(:[0-9]{2})?(\.[0-9]+)?Z?/<ts>/g' "$w/$f.proto"
  done >"$w.proto"
}

# Four planned changes since v1.28.0 are taken out of this tree's text, and nothing else: whole lines
# with their exact wording, so any other line, also one right behind the routing table, still differs.
#   a5130392  the Astra model is GPT-6.3, it was GPT-6.2
#   8d8c2b5b  status counts live workers by model; "next:" names the task command and a "code route:" line follows
#   8d8c2b5b  a lead's prompt ends with the section "Task model routing": a blank line, the heading, a
#             blank line, one sentence, a blank line and one indented "class  models" row per task class
#   t1047     the lead's line on founding a team names two steps: destroy stops it, then --purge deletes it
planned_out() {
  sed -E -e 's/GPT-6\.3 Astra/GPT-6.2 Astra/g' \
    -e '/^  models  live workers · Claude [0-9]+ · GPT [0-9]+ · other [0-9]+$/d' \
    -e "s/^next:          teamctl task backend '<title>' --class code --spawn\$/next:          teamctl spawn backend glm53 · teamctl status · teamctl attach/" \
    -e '/^- You may found a further team and hand work over to it: /s/ \(teamctl destroy --team <new-name> --yes stops it, then teamctl destroy --team <new-name> --purge\); the human is told each time\.$/ (teamctl destroy --team <new-name> --purge); the human is told each time./' \
    -e '/^code route:    [a-z0-9:. →-]+ · teamctl models · teamctl status · teamctl attach$/d' "$1" |
    awk '
      function flush() { if (held) print ""; held = 0 }
      part == 1 && $0 == "" { part = 2; next }
      part == 2 && $0 == sentence { part = 3; next }
      part == 3 && $0 == "" { part = 4; next }
      part == 4 && /^    (mechanical|code|review|writing|security|reading|design|security-review|security-reviewed) +[a-z0-9:. →-]+$/ { next }
      { part = 0 }
      $0 == "## Task model routing" { held = 0; part = 1; next }
      $0 == "" { flush(); held = 1; next }
      { flush(); print }
      END { flush() }
    ' sentence='For each task class, teamctl starts the first available model in this ladder. See `teamctl models` for the current policy.'
}

passed=0
failed=0
check() {
  if eval "$2" >/dev/null 2>&1; then
    passed=$((passed + 1)); printf '  pass  %s\n' "$1"
  else
    failed=$((failed + 1)); printf '  FAIL  %s\n' "$1"
  fi
}

echo "== the same scenario on $OLD_REF and on this tree, no CTO on the machine"
scenario "$OLD" old >"$WORK/old.txt"
scenario "$REPO" new >"$WORK/new.txt"
check "the old tree ran (task, review team)" 'grep -q "^task t[0-9]" "$WORK/old.txt" && grep -A3 "== status of review" "$WORK/old.txt" | grep -q .'
check "this tree ran (task, review team)" 'grep -q "^task t[0-9]" "$WORK/new.txt"'
check "the human got a message in the scenario (badge shows a number)" 'sed -n "/^== badge/,/^\[exit/p" "$WORK/new.txt" | grep -q "[1-9]"'
planned_out "$WORK/new.txt" >"$WORK/new.cmp.txt"
planned_out "$WORK/new.proto" >"$WORK/new.cmp.proto"
check "every output and exit code is the same, but for the planned changes" 'diff "$WORK/old.txt" "$WORK/new.cmp.txt"'
check "lead and worker protocol text was found" '[ "$(grep -c "Wolfmux protocol" "$WORK/new.proto")" -ge 3 ]'
check "prompt assembly is byte-identical but for the planned changes (the old tree was given this tree's protocol file, so this compares how the prompt is put together, not the file)" 'cmp "$WORK/old.proto" "$WORK/new.cmp.proto"'
# The file itself is pinned (t111 round 2): the line above cannot see a change of TEAM_PROTOCOL.md. A
# CTO-only sentence added to it without a condition would reach every agent of a team that has no CTO,
# and the comparison above would still pass. So the file's sha256 is held here.
# It differs from v1.28.0 on purpose, by these changes (named by subject, shas moved on 2026-12-08):
# the mail read gate and `teamctl wait` text (t83), "team message" for "Beads message" (t96),
# `teamctl unblock` (t105), and "the CTO team is the one voice to the human" with `teamctl cto attach`
# (v1.29.2), and the text about question cards and "teamctl ask --withdraw" (v1.30.1, no word about the CTO team),
# and the two steps of deleting a team (t1047: destroy, then --purge).
PROTOCOL_SHA256="670661c78f539b002701749ed575ef7a67b13c30e01fa8d5984392329fe7a92e"
check "TEAM_PROTOCOL.md is the pinned one (changed? check that it holds no CTO-only wording outside a condition, then update PROTOCOL_SHA256 in tests/cto-off.sh)" '[ "$(/usr/bin/shasum -a 256 "$REPO/config/wolfmux/TEAM_PROTOCOL.md" | cut -d" " -f1)" = "$PROTOCOL_SHA256" ]'
check "no CTO directory was created" '[ ! -e "$WORK/new/data/cto" ]'
check "no CTO policy or state was stored" '! grep -rqE "policy_memory_tidy|policy_autonomy" "$WORK/new/data/state"'
if [ "$failed" -gt 0 ]; then
  echo "--- diff (old, new)"
  diff "$WORK/old.txt" "$WORK/new.cmp.txt" | head -60
  echo "--- protocol diff"
  diff "$WORK/old.proto" "$WORK/new.cmp.proto" | head -40
fi

printf '\ncto-off: %s passed, %s failed, 0 skipped\n' "$passed" "$failed"
[ "$failed" -eq 0 ]

#!/bin/bash
# setup.sh: the hidden part of the demo. It builds a throwaway sandbox under /tmp/demo, starts a
# tmux server on its own socket, a lead pane and a worker pane, and makes the sample project.
# Nothing here is recorded. The recorded part is run-demo.sh.
#
# The panes run tests/stub-agent, a stand-in for the agent program (no Claude, no login, no
# network). It only exists so that each role has a real tmux pane, which teamctl needs to
# know who is calling. Every teamctl command in the recording is the real one.
#
#   demo/setup.sh        (run from a checkout of this repo; needs tmux, jq, git)
set -eu

SRC="$(cd "$(dirname "$0")/.." && pwd -P)"
D=/tmp/demo
rm -rf "$D"
mkdir -p "$D"
# a copy of the repo under a short neutral path, so no checkout path shows on screen
git -C "$SRC" archive --format=tar --prefix=wolfmux/ HEAD | tar -x -C "$D"
REPO="$D/wolfmux"
cp -R "$SRC/demo/sample" "$D/sample-files"

cat >"$D/env.sh" <<EOF
export REPO=$REPO D=$D
export WOLFMUX_HOME=$REPO/config/wolfmux WOLFMUX_BIN_DIR=$REPO/bin WOLFMUX_DATA=$D/data
export WOLFMUX_TMUX_SOCKET=demo-$$
export WOLFMUX_LAUNCHER_ASTRA=$REPO/tests/stub-agent WOLFMUX_LAUNCHER_GLM53=$REPO/tests/stub-agent
export WOLFMUX_CLAUDE_PROJECTS=$D/claude-projects WOLFMUX_CODEX_SESSIONS=$D/codex-sessions
unset WOLFMUX_ROOT TEAM_ROLE BEADS_ACTOR BEADS_DIR WOLFMUX_NOTIFY WOLFMUX_SPLASH WOLFMUX_METERED TMUX TMUX_PANE
unset WOLFMUX_TEAM WOLFMUX_TEAM_ARG WOLFMUX_SESSION WOLFMUX_WORKTREE WOLFMUX_BRANCH WOLFMUX_MODEL WOLFMUX_EXTRA_SETTINGS
EOF
# shellcheck disable=SC1091
. "$D/env.sh"

# the sample project: a tiny CLI and one test file
P="$D/project"
mkdir -p "$P"
cp "$D/sample-files/greet" "$D/sample-files/test.sh" "$D/sample-files/gitignore" "$P/"
mv "$P/gitignore" "$P/.gitignore"
chmod +x "$P/greet"
cd "$P"
git init -q -b main
git add -A
git -c user.name=demo -c user.email=demo@example.invalid commit -qm "greet: plain greeting"

"$REPO/bin/teamctl" start astra --no-attach >"$D/start.log" 2>&1 || { cat "$D/start.log"; exit 1; }
"$REPO/bin/teamctl" spawn worker glm53 >"$D/spawn.log" 2>&1 || { cat "$D/spawn.log"; exit 1; }
sleep 1
WT="$(git worktree list --porcelain | sed -n 's/^worktree //p' | grep -v "^$P\$" | head -1)"
echo "export P=$P WT=$WT" >>"$D/env.sh"
# the review gate on, in this sample project only
"$REPO/bin/teamctl" policy preset delivery >"$D/preset.log" 2>&1 || { cat "$D/preset.log"; exit 1; }
# the patch the worker applies in round 1 (made here, applied on screen)
cp "$D/sample-files/shout.patch" "$D/shout.patch"
echo "setup done: worktree $WT"

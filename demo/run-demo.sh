#!/bin/bash
# run-demo.sh: the recorded part. Every teamctl command below is run for real, through
# tests/in-pane, so it runs inside the pane of the role that "types" it (lead or worker).
# The script prints each command with a short typing delay, then runs it and shows its real output.
# No live agent is involved: the script is the only thing typing. Run after demo/setup.sh.
set -u
# shellcheck disable=SC1091
. /tmp/demo/env.sh
export PATH="$REPO/bin:$PATH"
cd "$P" || exit 1

R=$'\033[0m'; B=$'\033[1m'; DIM=$'\033[2m'; GRN=$'\033[32m'; CYN=$'\033[36m'; YEL=$'\033[33m'

pause() { sleep "$1"; }
typeit() {
  local s="$1" i
  for ((i = 0; i < ${#s}; i++)); do printf '%s' "${s:i:1}"; sleep 0.022; done
  printf '\n'
}
prompt() { # role
  case "$1" in
    lead) printf '%s%slead%s $ ' "$B" "$CYN" "$R" ;;
    worker) printf '%s%sworker%s $ ' "$B" "$YEL" "$R" ;;
  esac
}
say() { printf '%s# %s%s\n' "$DIM" "$1" "$R"; }

# tc ROLE 'args'      shows `teamctl args`, runs it for real as that role, in that role's folder
tc() {
  local role="$1" args="$2" dir="$P"
  [ "$role" = worker ] && dir="$WT"
  prompt "$role"; typeit "teamctl $args"
  (cd "$dir" && eval "TEAM_ROLE=$role $REPO/tests/in-pane $args" 2>&1)
  RC=$?
  pause "${3:-1.6}"
}
# sh_ ROLE 'command'  shows the command and runs it in that role's folder
sh_() {
  local role="$1" dir="$P"
  [ "$role" = worker ] && dir="$WT"
  prompt "$role"; typeit "$2"
  (cd "$dir" && eval "$2" 2>&1)
  RC=$?
  pause "${3:-1.2}"
}

clear
printf '\n\n\n    %sWolfmux%s  %sreview gate%s\n\n' "$B" "$R" "$CYN" "$R"
printf '    A worker says "done". The lead re-runs the check on a clean copy. It fails.\n'
printf '    %sReal teamctl commands, driven by a script. No live agents.%s\n' "$DIM" "$R"
pause 4
clear

# scene 1: the project
say "a tiny CLI and its test"
sh_ lead 'cat greet test.sh' 3

# scene 2: the lead assigns
say "the lead assigns work, with a check that must pass"
tc lead 'task worker "greet: add a --shout flag" --check "sh test.sh" --done "sh test.sh passes"' 2
ID="$(cd "$P" && TEAM_ROLE=lead "$REPO/tests/in-pane" tasks --all 2>&1 | awk '/greet: add/ {print $1; exit}')"
[ -n "$ID" ] || ID=t1

# scene 3: the worker works, and says done
say "the worker claims it, adds the flag, says done"
tc worker "claim $ID" 1
sh_ worker 'git apply /tmp/demo/shout.patch && git add -A && git commit -qm "add --shout"' 1
sh_ worker 'sh test.sh' 1
tc worker "done $ID \"added --shout\" --tests \"sh test.sh: ok\"" 3

# scene 4: the lead verifies on a clean copy
say "the lead does not take its word for it: verify re-runs the check on a clean copy"
tc lead "verify $ID" 4

# scene 5: sent back
say "it fails, so the lead sends it back"
tc lead "reopen $ID \"verify failed: shout.lib is not in the commit\"" 3

# scene 6: the fix
say "the worker finds the file git ignored, and fixes it"
sh_ worker 'git status --short --ignored' 2
sh_ worker 'git add -f shout.lib && git commit -qm "track shout.lib"' 1
tc worker "claim $ID" 1
tc worker "done $ID \"track shout.lib\" --tests \"sh test.sh: ok\"" 3

# scene 7: verify passes, accept
say "verify again, on a clean copy of the new commit"
tc lead "verify $ID" 4
tc lead "accept $ID" 3

# end card
pause 1
clear
printf '\n\n\n    %sA lead agent that won'"'"'t let your Claude Code workers%s\n' "$B" "$R"
printf '    %sship unverified code.%s\n\n' "$B" "$R"
printf '    %sWolfmux%s\n' "$GRN" "$R"
pause 5

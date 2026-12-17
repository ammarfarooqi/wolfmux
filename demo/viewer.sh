#!/bin/bash
# viewer.sh: what the recording shows. It redraws two live tmux panes, one above the other:
# the last lines of the lead's pane and of the worker's pane, as plain text, taken with
# `tmux capture-pane`. The panes are real Claude Code sessions. This script types nothing.
# The one change it makes to the text: the real home folder is shown as /Users/demo (said in the header).
#
# env: DEMO_SOCK (tmux socket), LEAD_PANE, WORKER_PANE, DEMO_HOME_REAL, DEMO_COLS, DEMO_ROWS_EACH
set -u
COLS="${DEMO_COLS:-100}"; EACH="${DEMO_ROWS_EACH:-13}"
esc=$'\033'
last=""
printf '%s[2J%s[?25l' "$esc" "$esc"
grab() { # pane
  tmux -L "$DEMO_SOCK" capture-pane -p -t "$1" 2>/dev/null |
    sed -e 's/[[:space:]]*$//' |
    awk 'NF' | tail -n "$EACH" |
    DEMO_HOME_REAL="$DEMO_HOME_REAL" awk -v c="$COLS" '{ h=ENVIRON["DEMO_HOME_REAL"]; if (h != "") while ((i = index($0, h)) > 0) $0 = substr($0, 1, i-1) "/Users/demo" substr($0, i+length(h)); print substr($0, 1, c) }'
}
while :; do
  L="$(grab "$LEAD_PANE")"; W="$(grab "$WORKER_PANE")"
  cur="$L|$W"
  if [ "$cur" != "$last" ]; then
    last="$cur"
    out="$esc[H"
    out="$out$esc[1mWolfmux, live: two Claude Code agents (Sonnet), no script. Home folder shown as /Users/demo.$esc[0m$esc[K"$'\n'
    out="$out$esc[36m== lead ==$esc[0m$esc[K"$'\n'
    n=0
    while IFS= read -r line; do out="$out$line$esc[K"$'\n'; n=$((n+1)); done <<EOF
$L
EOF
    while [ $n -lt "$EACH" ]; do out="$out$esc[K"$'\n'; n=$((n+1)); done
    out="$out$esc[33m== worker ==$esc[0m$esc[K"$'\n'
    n=0
    while IFS= read -r line; do out="$out$line$esc[K"$'\n'; n=$((n+1)); done <<EOF
$W
EOF
    while [ $n -lt "$EACH" ]; do out="$out$esc[K"$'\n'; n=$((n+1)); done
    printf '%s' "$out"
  fi
  sleep 0.5
done

#!/bin/bash
# viewer.sh: what the recording shows. It redraws two live tmux panes, one above the other:
# the last lines of the lead's pane and of the worker's pane, as plain text, taken with
# `tmux capture-pane`. The panes are real Claude Code sessions. This script types nothing.
# Changes it makes to the text, all said on screen (3rd header line) and in the README: the real home folder is shown as /Users/demo,
# /private/tmp as /tmp, and lines that were already on the screen before the recording began
# (the start banner) are not shown.
#
# env: DEMO_SOCK, LEAD_PANE, WORKER_PANE, DEMO_HOME_REAL, DEMO_TMP_REAL, DEMO_BASE_LEAD,
#      DEMO_BASE_WORKER, DEMO_RUN, DEMO_RUNS, DEMO_COLS, DEMO_ROWS_EACH
set -u
COLS="${DEMO_COLS:-100}"; EACH="${DEMO_ROWS_EACH:-12}"
esc=$'\033'
last=""
printf '%s[2J%s[?25l' "$esc" "$esc"
grab() { # pane baseline-file
  tmux -L "$DEMO_SOCK" capture-pane -p -J -t "$1" 2>/dev/null |
    sed -e 's/[[:space:]]*$//' |
    awk -v base="$2" '
      BEGIN { while ((getline l < base) > 0) { gsub(/[[:space:]]+$/, "", l); if (l ~ /[A-Za-z0-9]/ && l !~ /shortcuts|permissions|esc to|❯|^[[:space:]]*>/) b[l] = 1 } }
      NF && !($0 in b)' | tail -n "$EACH" |
    HOMEREAL="$DEMO_HOME_REAL" TMPREAL="${DEMO_TMP_REAL:-}" awk -v c="$COLS" '{
      h = ENVIRON["HOMEREAL"]; t = ENVIRON["TMPREAL"]
      if (h != "") while ((i = index($0, h)) > 0) $0 = substr($0, 1, i-1) "/Users/demo" substr($0, i+length(h))
      if (t != "") while ((i = index($0, t)) > 0) $0 = substr($0, 1, i-1) "/tmp" substr($0, i+length(t))
      print substr($0, 1, c) }'
}
body() { # text rows
  local n=0 line out=""
  while IFS= read -r line; do [ -n "$line" ] || continue; out="$out$line$esc[K"$'\n'; n=$((n+1)); done <<EOF2
$1
EOF2
  while [ $n -lt "$EACH" ]; do out="$out$esc[K"$'\n'; n=$((n+1)); done
  printf '%s' "$out"
}
while :; do
  L="$(grab "$LEAD_PANE" "${DEMO_BASE_LEAD:-/dev/null}")"; W="$(grab "$WORKER_PANE" "${DEMO_BASE_WORKER:-/dev/null}")"
  cur="$L|$W"
  if [ "$cur" != "$last" ]; then
    last="$cur"
    printf '%s[H' "$esc"
    printf '%s[1mLive agents.%s[0m The sample project uses GitHub'"'"'s standard Python .gitignore, unchanged.%s[K\n' "$esc" "$esc" "$esc"
    printf 'It ignores lib/, and our task asks for a file there, so this mistake is easy to make.%s[K\n' "$esc"
    printf 'Edits: home as /Users/demo, /private/tmp as /tmp, start lines hidden, cut to 100x12.%s[K\n' "$esc"
    printf '%s[36m== lead ==%s[0m%s[K\n' "$esc" "$esc" "$esc"
    body "$L"
    printf '%s[33m== worker ==%s[0m%s[K\n' "$esc" "$esc" "$esc"
    body "$W"
  fi
  sleep 0.5
done

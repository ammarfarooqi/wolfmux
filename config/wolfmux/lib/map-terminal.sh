#!/bin/bash
# map-terminal.sh — teamctl map terminal: the human lets one browser tab of the map open live terminals
# on agents' panes. The tab shows a code and the human types it here; this command never prints it.
# The map server then makes the terminal check for this process again by itself (map/term_grant.py), so a copy of this
# file without its checks gives nothing.

MAP_TERMINAL_TRIES=3

# cmd_map_terminal [--trial]     --trial: for the Mac trial app, whose server has a folder of its own
cmd_map_terminal() {
  local tty code="" rc tries=0 folder=map
  if [ "$#" -eq 1 ] && [ "$1" = --trial ]; then
    folder=map-trial
    shift
  fi
  [ "$#" -eq 0 ] || die_usage "usage: teamctl map terminal"
  _map_confirm_gate "map terminal"
  command -v python3 >/dev/null 2>&1 || die "teamctl map terminal needs Python 3" 69
  tty="$(_op_tty)"
  printf 'This lets one browser tab of the map type into the panes of your agents.\n' >>"$tty"
  while [ "$tries" -lt "$MAP_TERMINAL_TRIES" ]; do
    tries=$((tries + 1))
    printf 'Type the code that the map shows: ' >>"$tty"
    IFS= read -r code <"$tty" || code=""
    [ -n "$code" ] || die "No code was typed. No terminal was opened." 1
    code="$(printf '%s' "$code" | /usr/bin/tr '[:lower:]' '[:upper:]' | /usr/bin/tr -cd 'A-Z0-9')"
    rc=0
    printf '%s-%s\n' "${code:0:4}" "${code:4}" | python3 -B "$WOLFMUX_HOME/map/term_grant.py" "$WOLFMUX_DATA" "$folder" || rc=$?
    case "$rc" in
      0)
        say "Done. Go back to the map. Lock on the map ends this."
        return 0
        ;;
      4) say "The map does not wait for this code. A code is good for 10 minutes, and once." ;;
      5) die "no map waits for a code at $WOLFMUX_DATA. Ask for a terminal on the map first." 1 ;;
      77) die "the map could not check this terminal. No terminal was opened." 77 ;;
      *) die "the map could not be asked. No terminal was opened." 1 ;;
    esac
  done
  die "No terminal was opened. Ask again on the map." 1
}

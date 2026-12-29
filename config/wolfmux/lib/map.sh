#!/bin/bash
# map.sh — serve the machine's read-only map in the browser.

cmd_map() {
  local port=0 browser=() server="$WOLFMUX_HOME/map/server.py"
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --port)
        [ "$#" -ge 2 ] || die_usage "--port needs a port number"
        port="$2"
        shift
        ;;
      --port=*) port="${1#--port=}" ;;
      --no-open) browser=(--no-open) ;;
      --) break ;;
      *) die_usage "usage: teamctl map [--port <number>] [--no-open]" ;;
    esac
    shift
  done
  case "$port" in
    "" | *[!0-9]*) die_usage "--port expects a number from 0 to 65535" ;;
  esac
  [ "$port" -le 65535 ] 2>/dev/null || die_usage "--port expects a number from 0 to 65535"

  command -v python3 >/dev/null 2>&1 || die "teamctl map needs Python 3" 69
  [ -r "$server" ] || die "teamctl map is missing $server" 78
  # Replace the shell so the foreground Python process receives Ctrl-C directly.
  exec python3 -B "$server" --port="$port" ${browser[@]+"${browser[@]}"} -- "$WOLFMUX_DATA" "$TEAMCTL_SELF"
}

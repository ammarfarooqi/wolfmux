#!/bin/bash
# map.sh — serve the machine's read-only map in the browser.

cmd_map() {
  local port=0 port_given=0 no_open=0 options=() stop=0
  if [ "${1:-}" = confirm ]; then
    shift
    cmd_map_confirm "$@"
    return $?
  fi
  if [ "${1:-}" = touch ]; then
    shift
    cmd_map_touch "$@"
    return $?
  fi
  if [ "${1:-}" = team ]; then
    shift
    cmd_map_team "$@"
    return $?
  fi
  if [ "${1:-}" = act ]; then
    shift
    cmd_map_act "$@"
    return $?
  fi
  if [ "${1:-}" = terminal ]; then
    shift
    cmd_map_terminal "$@"
    return $?
  fi
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --port)
        [ "$#" -ge 2 ] || die_usage "--port needs a port number"
        port="$2"
        port_given=1
        shift
        ;;
      --port=*) port="${1#--port=}"; port_given=1 ;;
      --no-open) no_open=1 ;;
      --stop) stop=1 ;;
      --) break ;;
      *) die_usage "usage: teamctl map [--port <number>] [--no-open] | teamctl map --stop | teamctl map confirm [--once] | teamctl map terminal | teamctl map touch log|key" ;;
    esac
    shift
  done
  case "$port" in
    "" | *[!0-9]*) die_usage "--port expects a number from 0 to 65535" ;;
  esac
  [ "$port" -le 65535 ] 2>/dev/null || die_usage "--port expects a number from 0 to 65535"
  if [ "$stop" -eq 1 ]; then
    [ "$port_given" -eq 0 ] && [ "$no_open" -eq 0 ] || die_usage "--stop takes no other map options"
    options+=(--stop)
  fi
  if [ "$no_open" -eq 1 ]; then options+=(--no-open); fi
  _map_python --port="$port" ${options[@]+"${options[@]}"}
}

cmd_map_open() {
  [ "$#" -eq 1 ] || die_usage "_map-open needs a tmux socket"
  _map_python --background --socket "$1" </dev/null
}

# The rules API batches already-selected public policy values on stdin. The
# start-text formatters receive values, never state-directory paths.
cmd_map_rules_read() {
  local operation key project_value team_value scope value backend contract review gate clocks auto kind TEAM
  [ "$#" -eq 0 ] || return 64
  while IFS= read -r -d '' operation; do
    case "$operation" in
      policy)
        IFS= read -r -d '' key && IFS= read -r -d '' project_value &&
          IFS= read -r -d '' team_value && IFS= read -r -d '' TEAM || return 64
        case " $POLICY_KEYS " in *" $key "*) ;; *) return 64 ;; esac
        scope=team value="$team_value"
        if policy_is_project_key "$key"; then scope=project value="$project_value"; fi
        value="$(policy_effective "$key" "$value")"
        if [ -z "$value" ]; then
          case "$key" in
            branch-template) value="$(wt_default_template)" ;;
            check-path | context-exclude) value=none ;;
          esac
        fi
        printf '%s\0%s\0' "$scope" "$value"
        ;;
      start)
        IFS= read -r -d '' backend && IFS= read -r -d '' contract && IFS= read -r -d '' review &&
          IFS= read -r -d '' gate && IFS= read -r -d '' clocks && IFS= read -r -d '' auto || return 64
        case "$backend" in
          auto-*)
            backend="${backend#auto-}"
            case "${WOLFMUX_STORE:-}" in native | beads) backend="$WOLFMUX_STORE" ;; esac
            ;;
        esac
        value="$(policy_effective task-contract "$contract")"; contract=0
        case "$backend:$value" in native:warn | native:require) contract=1 ;; esac
        value="$(policy_effective review-gate "$review")"; review=0
        [ "$backend:$value" != native:on ] || review=1
        value="$(policy_effective clocks "$clocks")"; clocks=0
        [ "$backend:$value" != native:on ] || clocks=1
        gate="$(policy_effective stop-gate "$gate")"
        auto="$(policy_effective autonomy "$auto")"
        for kind in lead worker; do
          printf '%s\0' "$(_role_policy_protocol_text "$kind" "$contract" "$review" "$gate";
                          _authority_protocol_text "$kind" "$clocks" "$auto")"
        done
        ;;
      *) return 64 ;;
    esac
  done
}

_map_python() {
  local server="$WOLFMUX_HOME/map/server.py"
  command -v python3 >/dev/null 2>&1 || die "teamctl map needs Python 3" 69
  [ -r "$server" ] || die "teamctl map is missing $server" 78
  # Replace the shell so the foreground Python process receives Ctrl-C directly.
  exec python3 -B "$server" "$@" -- "$WOLFMUX_DATA" "$TEAMCTL_SELF"
}

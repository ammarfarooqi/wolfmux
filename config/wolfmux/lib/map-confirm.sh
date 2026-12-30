#!/bin/bash
# map-confirm.sh — teamctl map confirm: the human confirms, in their own terminal, a list of commands
# prepared on the map. The page and the map server can only write a list; it has no power until this
# command has shown it and a person has typed the word (t691). One list, one word: the open window
# holds no right by itself. map/confirm.py does the files, the store and the commands.

MAP_CONFIRM_WAIT=1800
_map_confirm_usage="usage: teamctl map confirm [--once]"

# _map_confirm_gate [<command>] — dies (77) unless a person at their own terminal runs this. Asked again for
# every list, and before a list is read.
_map_confirm_gate() {
  local what="${1:-map confirm}"
  declare -F operator_refuse_in_check >/dev/null && declare -F operator_is_human >/dev/null &&
    declare -F operator_confirm >/dev/null ||
    die "lib/operator.sh is not loaded, so the human cannot be told apart; nothing was run" 77
  operator_refuse_in_check "$what"
  operator_is_human ||
    die "'teamctl $what' is the human's, from their own terminal window, and this does not look like one: ${OPERATOR_WHY:-unknown}. Nothing was run." 77
  _op_stdin_is "$(_op_tty)" ||
    die "'teamctl $what' reads a word from your own terminal, and its standard input is not that terminal. Nothing was run." 77
}

_map_confirm_py() { python3 -B "$WOLFMUX_HOME/map/confirm.py" "$@"; }

# _map_confirm_next — the id of a list that waits; 1 when there is none
_map_confirm_next() {
  local dir="$WOLFMUX_DATA/map/commands" f id
  for f in "$dir"/*.json; do
    id="${f##*/}"
    id="${id%.json}"
    case "$id" in "" | *[!${_WM_LOWER}${_WM_UPPER}${_WM_DIGITS}_-]*) continue ;; esac
    [ "${#id}" -ge 22 ] && [ "${#id}" -le 64 ] || continue
    [ -e "$f" ] || [ -L "$f" ] || continue
    [ ! -e "$dir/$id.taken" ] && [ ! -e "$dir/$id.result.json" ] && [ ! -e "$dir/$id.dropped" ] || continue
    printf '%s\n' "$id"
    return 0
  done
  return 1
}

# _map_confirm_end <plan> <state> — close a list that does not run
_map_confirm_end() { printf '%s' "$1" | _map_confirm_py end "$WOLFMUX_DATA" "$2"; }

# _map_confirm_one <id> — one list from taking it to its last result. 0 all done or skipped; 1 not all;
# 3 another terminal has it; 4 not usable; 130 stopped by the human. Anything else: this step broke,
# and the caller ends, so that the map sees this process is gone.
_map_confirm_one() {
  local id="$1" out rc=0 count plan tty size rows columns stopped=0 verb=unblock noun=task
  out="$(_map_confirm_py take "$WOLFMUX_DATA" "$id" "$$")" || return $?
  count="${out%%$'\n'*}" plan="${out#*$'\n'}"
  tty="$(_op_tty)"
  size="$(/bin/stty size <"$tty" 2>/dev/null)" || size=""
  rows="${size%% *}" columns="${size##* }"
  case "$rows" in "" | 0 | *[!0-9]*) rows=24 ;; esac
  case "$columns" in "" | 0 | *[!0-9]*) columns=80 ;; esac
  # on the terminal itself, where the word is asked: a list must not be hidden by a redirection
  if ! printf '%s' "$plan" | _map_confirm_py show "$columns" "$rows" >>"$tty"; then
    _map_confirm_end "$plan" refused || true
    return 70
  fi
  if [ "$count" = 0 ]; then
    say "Nothing is left to run."
    _map_confirm_end "$plan" finished || return 70
    return 0
  fi
  if [ "$(printf '%s' "$plan" | "$JQ_BIN" -r .kind)" = answer ]; then verb=answer noun=question; fi
  [ "$count" = 1 ] || noun="${noun}s"
  # Ctrl-C ends the question (its own subshell), and this shell still closes the list
  trap 'stopped=1' INT
  (trap - INT; operator_confirm "$verb $count $noun as you") || rc=$?
  if [ "$stopped" = 1 ] || [ "$rc" != 0 ]; then
    _map_confirm_end "$plan" refused || rc=70
    trap - INT
    printf '\n' >>"$tty"
    say "Not confirmed. Nothing was run."
    [ "$rc" != 70 ] || return 70
    [ "$stopped" = 0 ] || return 130
    return 1
  fi
  printf '%s' "$plan" | _map_confirm_py run "$WOLFMUX_DATA" "$TEAMCTL_SELF" || rc=$?
  trap - INT
  return "$rc"
}

# cmd_map_confirm [--once]
cmd_map_confirm() {
  local once=0 id rc deadline
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --once) once=1 ;;
      *) die_usage "$_map_confirm_usage" ;;
    esac
    shift
  done
  _map_confirm_gate
  command -v python3 >/dev/null 2>&1 || die "teamctl map confirm needs Python 3" 69
  [ -r "$WOLFMUX_HOME/map/confirm.py" ] || die "teamctl map confirm is missing $WOLFMUX_HOME/map/confirm.py" 78
  while :; do
    say "Waiting for a list from the map. Ctrl-C ends this."
    deadline=$((SECONDS + MAP_CONFIRM_WAIT))
    until id="$(_map_confirm_next)"; do
      if [ "$SECONDS" -ge "$deadline" ]; then
        say "No list came for $((MAP_CONFIRM_WAIT / 60)) minutes. Nothing was run."
        return 0
      fi
      sleep 1
    done
    _map_confirm_gate
    rc=0
    _map_confirm_one "$id" || rc=$?
    case "$rc" in
      3) continue ;;
      0 | 1 | 4) ;;
      130) return 130 ;;
      *) die "the list could not be finished; the map shows what is known. Nothing is run again by itself." 1 ;;
    esac
    [ "$once" = 0 ] || return "$([ "$rc" = 0 ] && printf 0 || printf 1)"
  done
}

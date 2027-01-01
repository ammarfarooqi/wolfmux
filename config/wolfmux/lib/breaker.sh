# The hook gate is written by the signed setting. An off team forks nothing.
_breaker_enabled() {
  local run="${WOLFMUX_RUN_DIR:-}"
  case "$run" in */run/*) [ -f "${run%/run/*}/breaker-enabled" ] ;; *) return 1 ;; esac
}

_breaker_can_queue() {
  _breaker_enabled || return 1
  local lock="${WOLFMUX_RUN_DIR%/run/*}/.lock"
  [ ! -d "$lock" ] || _lock_recoverable "$lock"
}

_breaker_python() {
  command -v python3 >/dev/null 2>&1 || return 1
  python3 -B "$WOLFMUX_HOME/map/breaker_runtime.py" "$PROJECT_STATE" "$@"
}

_breaker_detach() {
  # A fresh invocation owns its own PID for the team lock. The hook must not wait.
  ( /usr/bin/nohup "$TEAMCTL_SELF" _breaker-turn "$@" </dev/null >/dev/null 2>&1 & )
}

_breaker_due() {
  local now="$1" marker="$2" then=0
  if [ -f "$marker" ] && IFS= read -r then <"$marker"; then
    case "$then" in '' | *[!0-9]*) return 0 ;; esac
    [ "$then" -gt "$now" ] || [ "$((now - then))" -ge 30 ]
  fi
}

breaker_hook() {
  local session
  case "$1" in PostToolUse | Stop) ;; *) return 0 ;; esac
  _breaker_can_queue || return 0
  [ -z "${ROTATE_STARTED:-}" ] || return 0
  if [ "$1" = PostToolUse ]; then
    _breaker_due "$(now_epoch)" "$WOLFMUX_RUN_DIR/breaker-scan-time" || return 0
  fi
  session="$(hook_input .session_id)"
  [ -n "$session" ] || return 0
  _breaker_detach claude "$session" "$1"
}

_breaker_lane() {
  local pane="$1" role="$2" live started
  live="$(tmx display-message -p -t "$pane" '#{pane_id}|#{pane_pid}|#{pane_dead}' 2>/dev/null)" || return 1
  case "$live" in "$pane"\|[0-9]*\|0) ;; *) return 1 ;; esac
  started="$(reg_field "$role" pane_started)" || return 1
  [ -n "$started" ] || return 1
  printf '%s|%s\n' "$live" "$started"
}

_breaker_reason() {
  case "$1" in
    repeat_command) printf 'Same command and result: %s completions in 3 minutes (threshold %s).' "$2" "$3" ;;
    repeat_error) printf 'Same tool error: %s results in 10 minutes (threshold %s).' "$2" "$3" ;;
    tokens) printf 'New session tokens: %s (limit %s).' "$2" "$3" ;;
    *) return 1 ;;
  esac
}

_breaker_warn() {
  local role="$1" item="$2" id signal amount threshold reason target detail message
  IFS='|' read -r id signal amount threshold <<<"$item"
  reason="$(_breaker_reason "$signal" "$amount" "$threshold")" || return 0
  [ -f "$STATE_DIR/breaker-enabled" ] || return 0
  detail="incident=$id action=warn signal=$signal count=$amount limit=$threshold"
  EVENT_BY=wolfmux event_log breaker_attempt "$role" "$detail" || return 0
  target="$(team_identity "$TEAM" "$WOLFMUX_LEAD_ROLE")"
  [ -n "$target" ] || return 0
  _breaker_python claim "$id" || return 0
  if ! message="$(store_msg_create wolfmux "$target" "Runaway check: $role" "$reason" "")" || [ -z "$message" ]; then
    EVENT_BY=wolfmux event_log breaker_unconfirmed "$role" "$detail" || true
    return 0
  fi
  # The message exists even if announcing it fails. Don't retry its delivery.
  _breaker_python finish "$id" || return 0
  EVENT_BY=wolfmux event_log breaker_done "$role" "$detail" || true
  (mail_announce create "$(store_item_json "$message")" wolfmux) || true
}

cmd_breaker_turn() {
  local family="${1:-}" session="${2:-}" event="${3:-}" role pane lane actions item marker now
  [ "$#" -eq 3 ] || return 0
  _breaker_enabled || return 0
  case "$family:$event" in claude:PostToolUse | claude:Stop | codex:Stop) ;; *) return 0 ;; esac
  [[ "$session" =~ ^[a-fA-F0-9]{8}-[a-fA-F0-9]{4}-[a-fA-F0-9]{4}-[a-fA-F0-9]{4}-[a-fA-F0-9]{12}$ ]] || return 0
  _inbox_hook_ready || return 0
  role="$INBOX_ROLE" pane="$INBOX_PANE"
  [ "$(reg_field "$role" family)" = "$family" ] && [ "$(reg_field "$role" session_id)" = "$session" ] || return 0
  lane="$(_breaker_lane "$pane" "$role")" || return 0
  marker="$STATE_DIR/run/$role/breaker-scan-time"
  now="$(now_epoch)"
  if [ "$event" = PostToolUse ]; then _breaker_due "$now" "$marker" || return 0; fi
  lock_try_acquire || return 0
  if [ ! -f "$STATE_DIR/breaker-enabled" ] || [ "$(_breaker_lane "$pane" "$role")" != "$lane" ]; then
    lock_release
    return 0
  fi
  now="$(now_epoch)"
  if [ "$event" = PostToolUse ] && ! _breaker_due "$now" "$marker"; then lock_release; return 0; fi
  if [ ! -L "$marker" ]; then printf '%s\n' "$now" >"$marker" || true; fi
  actions="$(_breaker_python scan "$STATE_DIR" "$TEAM" "$role" "$session" "$lane")" || actions='[]'
  while IFS= read -r item; do
    [ -n "$item" ] || continue
    _breaker_warn "$role" "$item" || true
  done < <(printf '%s\n' "$actions" | "$JQ_BIN" -r '.[] | [.id,.signal,.count,.limit] | join("|")')
  lock_release
  return 0
}

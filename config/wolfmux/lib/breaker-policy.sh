# Only setting touch may write these team policies.
breaker_policy_keys="breaker-check breaker-token-limit breaker-agent-limits"

breaker_policy_default() {
  case "$1" in
    breaker-check) printf 'off\n' ;;
    breaker-token-limit) printf '0\n' ;;
    breaker-agent-limits) printf 'off\n' ;;
  esac
}

_breaker_token_limit_valid() {
  case "$1" in '' | 0?* | *[!0-9]*) return 1 ;; esac
  [ "${#1}" -le 13 ] && [ "$1" -le 1000000000000 ]
}

_breaker_agent_limits_valid() {
  [ "$1" != off ] || return 0
  [ "${#1}" -le 1000 ] || return 1
  local rest="$1" part role seen=" "
  while :; do
    part="${rest%%,*}"
    role="${part%%=*}"
    [ "$role" != "$part" ] && known_role_name "$role" && _breaker_token_limit_valid "${part#*=}" || return 1
    case "$seen" in *" $role "*) return 1 ;; esac
    seen="$seen$role "
    [ "$rest" != "$part" ] || break
    rest="${rest#*,}"
  done
}

breaker_policy_valid() {
  case "$1" in
    breaker-check) case "$2" in on | off) return 0 ;; esac; return 1 ;;
    breaker-token-limit) _breaker_token_limit_valid "$2" ;;
    breaker-agent-limits) _breaker_agent_limits_valid "$2" ;;
  esac
}

breaker_policy_choices() {
  case "$1" in
    breaker-check) printf 'off|on\n' ;;
    breaker-token-limit) printf '0 through 1000000000000 (0 turns the limit off)\n' ;;
    breaker-agent-limits) printf 'off or comma-separated role=limit pairs\n' ;;
  esac
}

# Called only by the signed settings write, under its lock. Disable the cheap
# hook gate before writing off, and open it only after a successful on write.
breaker_setting_write() {
  local gate="$STATE_DIR/breaker-enabled"
  case "$1" in
    off)
      if [ -e "$gate" ] || [ -L "$gate" ]; then /bin/rm -f "$gate" || return 1; fi
      policy_put breaker-check off
      ;;
    on)
      policy_put breaker-check on || return 1
      if [ -f "$gate" ] && [ ! -L "$gate" ]; then return 0; fi
      (umask 077; set -o noclobber; : >"$gate") || return 1
      ;;
    *) return 1 ;;
  esac
}

breaker_policy_roles_exist() {
  [ "$1" != off ] || return 0
  local rest="$1" part role
  while :; do
    part="${rest%%,*}"
    role="${part%%=*}"
    reg_exists "$role" || die_usage "there is no role '$role' in this team"
    [ "$rest" != "$part" ] || break
    rest="${rest#*,}"
  done
}

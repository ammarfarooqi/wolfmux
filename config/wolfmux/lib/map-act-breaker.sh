# The shared signed Map act loads this file. Nothing here opens its own route.

map_act_breaker_reset_ask() {
  local wish="$1" role incident state signal amount threshold reason text
  if ! printf '%s' "$wish" | "$JQ_BIN" -e '
    type == "object" and (keys == ["incident", "role"]) and
    (.role | type == "string" and (test("[^A-Za-z0-9-]") | not)) and
    (.incident | type == "string" and length == 32 and (test("[^0-9a-f]") | not))' >/dev/null 2>&1; then
    printf 'Choose one runaway warning to reset.\n' >&2
    return 64
  fi
  role="$(printf '%s' "$wish" | "$JQ_BIN" -r .role)"
  incident="$(printf '%s' "$wish" | "$JQ_BIN" -r .incident)"
  if ! known_role_name "$role" || ! reg_exists "$role"; then
    printf 'That agent is no longer on this team.\n' >&2
    return 64
  fi
  if ! state="$(_breaker_python read "$TEAM" "$role" "$incident")"; then
    printf 'That warning could not be found.\n' >&2
    return 64
  fi
  IFS='|' read -r signal amount threshold < <(printf '%s' "$state" | "$JQ_BIN" -r '[.signal,.count,.threshold] | join("|")')
  reason="$(_breaker_reason "$signal" "$amount" "$threshold")" || return 64
  printf -v text 'Reset one runaway warning for %s in team %s.\n%s\nThe warning can recur when the signal drops below its limit and then trips again, or when the agent starts a new conversation.' "$role" "$TEAM" "$reason"
  "$JQ_BIN" -cn --argjson state "$state" --arg text "$text" '{state:$state,text:$text,typed:[],alone:false}'
}

map_act_breaker_reset_do() {
  local state="$2" request="$3" role incident
  role="$(printf '%s' "$state" | "$JQ_BIN" -r .role)"
  incident="$(printf '%s' "$state" | "$JQ_BIN" -r .id)"
  printf '%s' "$state" | _breaker_python reset "$TEAM" "$role" "$incident" "$request"
}

map_act_breaker_reset_came() {
  local state="$2" request="$3" role incident
  role="$(printf '%s' "$state" | "$JQ_BIN" -r .role)"
  incident="$(printf '%s' "$state" | "$JQ_BIN" -r .id)"
  _breaker_python reset-came "$TEAM" "$role" "$incident" "$request"
}

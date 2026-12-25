#!/usr/bin/env bash
# Classified task routing. Unclassified callers retain the launcher's legacy checks.

routing_classes() {
  printf '%s\n' mechanical code review writing security reading
}

routing_class_valid() {
  case "${1:-}" in
    mechanical | code | review | writing | security | reading) return 0 ;;
  esac
  return 1
}

# Convert user-facing names to existing launcher keys. Keep explicit pins intact.
_routing_model_key() {
  case "$1" in
    luna) printf '%s\n' codex:gpt-6-luna ;;
    terra) printf '%s\n' codex:gpt-6.1-terra ;;
    claude-*) printf 'claude:%s\n' "$1" ;;
    gpt-*) printf 'codex:%s\n' "$1" ;;
    *) printf '%s\n' "$1" ;;
  esac
}

# Run after model_info. Separate the subscription family from third-party IDs,
# and compare aliases to the actual ID that would be launched.
_routing_model_identity() {
  local id="${MODEL_ID%\[1m\]}"
  id="$(printf '%s' "$id" | LC_ALL=C tr '[:upper:]' '[:lower:]')"
  case "$MODEL_KEY" in
    claude:* | fable | opus | sonnet | haiku)
      case "$id" in
        fable | opus | sonnet | haiku) models_alias_id "$id" || return 1; id="$MA_ID" ;;
      esac
      printf 'claude:%s\n' "$id"
      ;;
    codex:* | astra | sol) printf 'codex:%s\n' "$id" ;;
    *) printf '%s\n' "$MODEL_KEY" ;;
  esac
}

_routing_premium() {
  case "${2:-}" in fable | astra) return 0 ;; esac
  case "$1" in
    claude:fable | claude:claude-fable* | codex:*astra* | codex:gpt-6.1-sol | codex:gpt-6.1-sol-*)
      return 0 ;;
  esac
  return 1
}

_routing_class_permits() {
  local class="$1" identity="$2" billing="$3" review="${4:-}"
  if [ "$billing" = metered ] && [ "$class" != mechanical ]; then
    return 1
  fi
  case "$class" in
    security | security-review)
      case "$identity" in
        claude:claude-opus-*)
          models_parse "${identity#claude:}" && [ "$MP_FAMILY" = opus ] ;;
        codex:gpt-6.2-sol)
          [ "$class" = security ] && [ "$review" = security-reviewed ] ;;
        *) return 1 ;;
      esac
      ;;
  esac
}

# A policy value is default or a semicolon-separated set of distinct classes
# with comma-separated ordered model keys. Validate the entire replacement.
routing_policy_valid() (
  local value="${1:-}" entry class model ladder identity classes=";" seen
  [ "$value" = default ] && return 0
  case "$value" in "" | *';') return 1 ;; esac
  while [ -n "$value" ]; do
    entry="${value%%;*}"
    class="${entry%%=*}"
    routing_class_valid "$class" || return 1
    case "$classes" in *";$class;"*) return 1 ;; esac
    classes="$classes$class;"
    case "$entry" in *=*) ladder="${entry#*=}" ;; *) return 1 ;; esac
    case "$ladder" in "" | *,) return 1 ;; esac
    seen=";"
    while [ -n "$ladder" ]; do
      model="$(_routing_model_key "${ladder%%,*}")"
      model_info "$model" || return 1
      identity="$(_routing_model_identity)" || return 1
      _routing_premium "$identity" "$model" && return 1
      _routing_class_permits "$class" "$identity" "$MODEL_BILLING" security-reviewed || return 1
      case "$seen" in *";$identity;"*) return 1 ;; esac
      seen="$seen$identity;"
      case "$ladder" in *,*) ladder="${ladder#*,}" ;; *) break ;; esac
    done
    case "$value" in *';'*) value="${value#*;}" ;; *) break ;; esac
  done
)

_routing_default_ladder() {
  local reader
  case "$1" in
    mechanical) printf '%s\n' luna,haiku ;;
    code) printf '%s\n' sol,sonnet ;;
    review) printf '%s\n' sol ;;
    writing) printf '%s\n' terra ;;
    security)
      if [ "${2:-}" = security-reviewed ]; then printf '%s\n' sol,opus
      else printf '%s\n' opus
      fi
      ;;
    security-review) printf '%s\n' opus ;;
    reading)
      reader="$(policy_get reader-model)"
      case "$reader" in
        "" | off | default) printf '%s\n' luna ;;
        *) printf '%s\n' "$reader,luna" ;;
      esac
      ;;
  esac
}

# Effective ladder for this use. A configured ladder can only narrow the
# security choices the calling workflow is allowed to make.
_routing_ladder() (
  local class="$1" policy="$2" review="${3:-}" entries entry ladder="" model identity previous=""
  if [ "$class" = security-reviewed ]; then class=security; review=security-reviewed; fi
  entries="$policy"
  while [ -n "$entries" ]; do
    entry="${entries%%;*}"
    if [ "${entry%%=*}" = "$class" ]; then
      ladder="${entry#*=}"
      break
    fi
    case "$entries" in *';'*) entries="${entries#*;}" ;; *) break ;; esac
  done
  [ -n "$ladder" ] || ladder="$(_routing_default_ladder "$class" "$review")"
  while [ -n "$ladder" ]; do
    model="$(_routing_model_key "${ladder%%,*}")"
    if model_info "$model" && identity="$(_routing_model_identity)" &&
      ! _routing_premium "$identity" "$model" &&
      _routing_class_permits "$class" "$identity" "$MODEL_BILLING" "$review" &&
      [ "$identity" != "$previous" ]; then
      printf '%s\n' "$model"
      previous="$identity"
    fi
    case "$ladder" in *,*) ladder="${ladder#*,}" ;; *) break ;; esac
  done
)

routing_table() {
  local policy class model ladder display
  policy="$(policy_get model-routing)"
  if [ "${1:-}" = --json ]; then
    for class in $(routing_classes) security-review security-reviewed; do
      printf '%s\n' "$class"
      _routing_ladder "$class" "$policy"
      printf '\n'
    done | "$JQ_BIN" -Rn 'reduce inputs as $line ({}; if $line == "" then del(._class)
      elif ._class then .[._class] += [$line]
      else .[$line] = [] | ._class = $line end)'
    return
  fi
  for class in $(routing_classes) security-review security-reviewed; do
    ladder="$(_routing_ladder "$class" "$policy")"
    display=""
    while IFS= read -r model; do
      [ -n "$model" ] || continue
      display="${display:+$display → }$model"
    done <<< "$ladder"
    printf '%-16s %s\n' "$class" "${display:-unroutable}"
  done
}

_routing_refuse() {
  printf 'model routing: %s\n' "$1" >&2
  return 64
}

_routing_first_available() {
  local candidate
  while IFS= read -r candidate; do
    [ -n "$candidate" ] || continue
    if _routing_model_available "$candidate"; then
      printf '%s\n' "$candidate"
      return
    fi
  done <<< "$1"
  return 1
}

# The fourth argument must come from a caller that enforces an independent
# Opus review. It is never a justification or an option a user can pass.
routing_choose() (
  local class="${1:-}" requested="${2:-}" why="${3:-}" review="${4:-}"
  local key identity first="" expected ladder guard mismatch
  if [ -z "$class" ]; then
    if [ -z "$requested" ]; then
      _routing_refuse 'an unclassified role needs an explicit model'
    elif model_info "$requested"; then
      printf '%s\n' "$requested"
    else
      _routing_refuse "unknown model '$requested' (known: $WOLFMUX_MODEL_KEYS)"
    fi
    return
  fi
  if ! routing_class_valid "$class" && [ "$class" != security-review ]; then
    _routing_refuse "unknown class '$class'"
    return
  fi

  if [ -z "$requested" ]; then
    ladder="$(_routing_ladder "$class" "$(policy_get model-routing)" "$review")"
    _routing_first_available "$ladder" || _routing_refuse "no available model for '$class'"
    return
  fi

  key="$(_routing_model_key "$requested")"
  if ! model_info "$key" || ! identity="$(_routing_model_identity)"; then
    _routing_refuse "unknown model '$requested' (known: $WOLFMUX_MODEL_KEYS)"
    return
  fi
  if ! _routing_class_permits "$class" "$identity" "$MODEL_BILLING" "$review"; then
    _routing_refuse "'$requested' cannot be used for '$class'"
    return
  fi
  if [ "$MODEL_BILLING" = metered ] && ! wolfmux_metered_on; then
    _routing_refuse "'$requested' is metered and the owner has not enabled metered models"
    return
  fi
  if _routing_premium "$identity" "$key" &&
    ! (require_operator "classified model $key" "a human-only model" "pick a model in the class ladder"); then
    return 64
  fi
  guard="$(policy_get model-guard)"
  if [ "$guard" != off ] && [[ "$why" != *[![:space:]]* ]]; then
    ladder="$(_routing_ladder "$class" "$(policy_get model-routing)" "$review")"
    if first="$(_routing_first_available "$ladder")" &&
      model_info "$first" && expected="$(_routing_model_identity)"; then
      mismatch="'$class' routes to '$first' now; '$requested' needs --why with a reason"
    else
      mismatch="no available model in the '$class' ladder; '$requested' needs --why with a reason"
      expected=""
    fi
    if [ "$identity" != "$expected" ]; then
      if [ "$guard" = warn ]; then
        printf 'model routing: warning: %s\n' "$mismatch" >&2
      else
        _routing_refuse "$mismatch"
        return
      fi
    fi
  fi
  if [ "$first" != "$key" ] && ! _routing_model_available "$key"; then
    _routing_refuse "'$requested' is not locally available for '$class'"
    return
  fi
  printf '%s\n' "$key"
)

# Reuse the process-group deadline from checks.sh. Capture status privately
# in a file so an inherited pipe cannot keep the caller waiting on a child.
_routing_auth_probe() (
  local output
  [ -n "${CHECKS_PERL:-}" ] || return 1
  output="$(umask 077; mktemp "${TMPDIR:-/tmp}/wm-routing.XXXXXX" 2>/dev/null)" || return 1
  trap '/bin/rm -f "$output"' EXIT
  trap 'exit 129' HUP
  trap 'exit 130' INT
  trap 'exit 143' TERM
  /usr/bin/perl -e "$CHECKS_PERL" routing-auth 3 "$output" "$@" >/dev/null 2>&1 || return
  head -c 32768 "$output" 2>/dev/null
)

_routing_provider_key_available() {
  _routing_auth_probe /bin/bash -c '
    . "$1/lib/providers.sh"
    wolfmux_provider_key_exists "$2"
  ' routing-auth "$WOLFMUX_HOME" "$1" >/dev/null
}

_routing_model_available() (
  local key="$1" launcher provider auth identity
  launcher="$(launcher_path "$key")" && [ -x "$launcher" ] || return 1
  model_info "$key" || return 1
  if [ "$MODEL_FAMILY" = codex ]; then
    _routing_codex_available
  elif provider="$(wolfmux_provider_of_model "$key")"; then
    [ "$MODEL_BILLING" != metered ] || wolfmux_metered_on || return 1
    wolfmux_resolve_claude >/dev/null && _routing_provider_key_available "$provider"
  else
    auth="$(WOLFMUX_DRY_RUN=0 _routing_auth_probe /bin/bash -c 'exec "$@" 2>/dev/null' \
      routing-auth "$launcher" auth status --json)" || return 1
    "$JQ_BIN" -e '.loggedIn == true and .authMethod == "claude.ai"' >/dev/null 2>&1 <<< "$auth" ||
      return 1
    identity="$(_routing_model_identity)" || return 1
    ! _routing_claude_exhausted "$identity"
  fi
)

# Claude's synthetic usage-limit error can carry a quotaLimits object.
# Scope evidence to tracked subscription conversations of the loaded team.
# Ignore older text-only records, unrecognized windows, and paid overage.
_routing_claude_exhausted() (
  local identity="$1" family="" now record info sid wd since transcript
  [ -n "${STATE_DIR:-}" ] && [ -d "$STATE_DIR/agents" ] || return 1
  declare -F session_transcript >/dev/null || return 1
  if models_parse "${identity#claude:}"; then family="$MP_FAMILY"; fi
  now="$(date +%s)" || return 1
  while IFS= read -r record; do
    [ -f "$record" ] && [ ! -L "$record" ] || continue
    info="$("$JQ_BIN" -er '
      select(.family == "claude" and .billing == "subscription") |
      select((.session_id // "") != "" and (.workdir // "") != "" and (.model_at // "") != "") |
      [.session_id, .workdir, .model_at] | @tsv' "$record" 2>/dev/null)" || continue
    IFS=$'\t' read -r sid wd since <<< "$info"
    valid_session_id "$sid" || continue
    transcript="$(session_transcript "$sid" "$wd" 2>/dev/null)" || continue
    [ -f "$transcript" ] && [ ! -L "$transcript" ] || continue
    tail -c 65536 "$transcript" 2>/dev/null |
      "$JQ_BIN" -Rnc --argjson now "$now" --arg since "$since" --arg family "$family" '
        def epoch:
          capture("^(?<whole>[^.]+)(?<fraction>\\.[0-9]+)?Z$") |
          ((.whole + "Z") | fromdateiso8601) + (("0" + (.fraction // "")) | tonumber);
        ($since | epoch?) as $start |
        inputs | fromjson? | objects | select(.type == "assistant") |
        (.timestamp | epoch?) as $at | select($at >= $start and ($at | floor) <= $now) |
        if .isApiErrorMessage == true and .error == "rate_limit" then
          .quotaLimits | select(type == "object") |
          select(.status == "rejected" and (.resetsAt | type) == "number" and .resetsAt > $now) |
          if .rateLimitType == "five_hour" or .rateLimitType == "seven_day" then {blocked: "shared"}
          elif ($family == "opus" and .rateLimitType == "seven_day_opus")
            or ($family == "sonnet" and .rateLimitType == "seven_day_sonnet") then {blocked: "model"}
          else empty end
        elif .isApiErrorMessage != true and .error == null
          and ((.message.usage.output_tokens // 0) | numbers) > 0 then
          .message.model | strings | capture("^claude-(?<served>[a-z]+)-[0-9]")
        else empty end | .at = $at
      ' 2>/dev/null || true
  done < <(ls -1t "$STATE_DIR"/agents/*.json 2>/dev/null | head -n 8) |
    "$JQ_BIN" -se --arg family "$family" '
      # A same-time success leaves the rejection ambiguous.
      sort_by(.at, has("served")) |
      reduce .[] as $event ({};
        if $event.blocked then .[$event.blocked] = true
        elif $event.served == $family then {}
        else del(.shared) end)
      | length > 0
    ' >/dev/null 2>&1
)

# The views have no selected model. Check the available launcher keys before
# looking up CLI sign-in, including the shared launcher for pinned Codex IDs.
routing_gpt_available() {
  local key launcher
  for key in sol astra codex:gpt-6-luna; do
    launcher="$(launcher_path "$key")" && [ -x "$launcher" ] || continue
    _routing_codex_available
    return
  done
  return 1
}

# Local status only. Do not print login status or run a model request.
_routing_codex_available() (
  local bin status
  bin="$(wolfmux_resolve_codex)" || return 1
  wolfmux_scrub_codex_env
  status="$(_routing_auth_probe "$bin" -c 'forced_login_method="chatgpt"' \
    -c 'model_provider="openai"' login status)" ||
    return 1
  case "$status" in "Logged in using ChatGPT" | "Logged in using ChatGPT"$'\n'*) ;; *) return 1 ;; esac
  ! _routing_gpt_exhausted
)

# Codex persists rate-limit snapshots in token_count events. Only infer
# exhaustion from the newest standard Codex bucket with a future reset.
# The login mtime is a lower bound for file-backed sessions, not an account ID.
# Keychain-only logins and missing or unreadable telemetry leave quota unknown.
_routing_gpt_exhausted() (
  local base="${CODEX_HOME:-$HOME/.codex}" auth_at now today yesterday file
  [ -f "$base/auth.json" ] || return 1
  auth_at="$(stat -f %m "$base/auth.json" 2>/dev/null)" ||
    auth_at="$(stat -c %Y "$base/auth.json" 2>/dev/null)" || return 1
  case "$auth_at" in "" | *[!0123456789]*) return 1 ;; esac
  now="$(date +%s)" || return 1
  today="$(date +%Y/%m/%d)" || return 1
  yesterday="$(date -v-1d +%Y/%m/%d 2>/dev/null || date -d yesterday +%Y/%m/%d 2>/dev/null)" ||
    yesterday="$today"
  set -- "$base/sessions/$today"/rollout-*.jsonl
  if [ "$yesterday" != "$today" ]; then
    set -- "$@" "$base/sessions/$yesterday"/rollout-*.jsonl
  fi
  # The normal rollout filenames have no newlines. Filter shell glob misses
  # and refuse symlinks before reading. Only bounded tail data reaches jq.
  while IFS= read -r file; do
    [ -f "$file" ] && [ ! -L "$file" ] || continue
    if head -c 8192 "$file" 2>/dev/null | head -n 1 |
      "$JQ_BIN" -Re 'fromjson? | .type == "session_meta" and .payload.model_provider == "openai"' >/dev/null 2>&1; then
      tail -c 65536 "$file" 2>/dev/null
      printf '\n'
    fi
  done < <(ls -1t "$@" 2>/dev/null | head -n 8) |
    "$JQ_BIN" -Rne --argjson auth_at "$auth_at" --argjson now "$now" '
      def epoch: sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601;
      def exhausted:
        type == "object" and (.used_percent | type) == "number" and .used_percent >= 100
        and (.resets_at | type) == "number" and .resets_at > $now;
      [inputs | fromjson? | objects |
        select(.type == "event_msg" and .payload.type == "token_count") |
        . as $row | .payload.rate_limits |
        select(type == "object" and (.limit_id // "codex") == "codex") |
        ($row.timestamp | epoch?) as $at |
        select($at >= $auth_at and $at <= $now) |
        {at: $at, timestamp: $row.timestamp, limit: .}]
      | sort_by(.at, .timestamp) | last | .limit
      | (.primary | exhausted) or (.secondary | exhausted)
    ' >/dev/null 2>&1
)

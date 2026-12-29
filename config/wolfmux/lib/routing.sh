#!/usr/bin/env bash
# Classified task routing. Unclassified callers retain the launcher's legacy checks.

routing_classes() {
  printf '%s\n' mechanical code review writing security reading design
}

routing_class_valid() {
  case "${1:-}" in
    mechanical | code | review | writing | security | reading | design) return 0 ;;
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

_routing_astra_identity() {
  [[ "$1" = codex:*astra* ]]
}

_routing_astra_model() (
  model_info "$(_routing_model_key "$1")" &&
    _routing_astra_identity "$(_routing_model_identity)"
)

_routing_premium() {
  case "${2:-}" in fable | astra) return 0 ;; esac
  if _routing_astra_identity "$1"; then return 0; fi
  case "$1" in
    claude:fable | claude:claude-fable* | codex:gpt-6.1-sol | codex:gpt-6.1-sol-*)
      return 0 ;;
  esac
  return 1
}

# Only the canonical launcher key and model ID can be granted through this slot.
_routing_ladder_model_permits() {
  ! _routing_premium "$2" "$3" ||
    { [ "$1" = design ] && [ "$2" = codex:gpt-6.3-astra ] && [ "$3" = astra ]; }
}

routing_design_astra_enabled() {
  _routing_ladder design "$(policy_get model-routing)" | grep -xF astra >/dev/null
}

_routing_design_astra_caller() (
  _policy_refuse_in_check 'design staffing'
  is_manager || return 1
  if caller_is_you; then
    require_operator 'classified model astra' 'a human-only model' 'use a verified lead pane'
  fi
)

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
      _routing_ladder_model_permits "$class" "$identity" "$model" || return 1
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
      _routing_ladder_model_permits "$class" "$identity" "$model" &&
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

_routing_scan_ladder() {
  local candidate status
  ROUTING_FIRST_AVAILABLE=""
  ROUTING_FIRST_UNKNOWN=""
  ROUTING_REQUEST_STATUS=""
  while IFS= read -r candidate; do
    [ -n "$candidate" ] || continue
    status=0
    if [ "${2:-}" = running ] && (model_info "$candidate" &&
      [ "$(_routing_model_identity)" = "$ROUTING_IDENTITY" ]); then
      : # The lifecycle caller has already verified this model is running.
    else
      _routing_model_available "$candidate" || status=$?
    fi
    if [ "$candidate" = "$ROUTING_KEY" ]; then ROUTING_REQUEST_STATUS="$status"; fi
    case "$status" in
      0) ROUTING_FIRST_AVAILABLE="$candidate"; return 0 ;;
      2) [ -n "$ROUTING_FIRST_UNKNOWN" ] || ROUTING_FIRST_UNKNOWN="$candidate" ;;
    esac
  done <<< "$1"
}

# Shared hard checks for fresh choices and unchanged relaunches. Sets the
# model key and identity in the resolver's subshell.
_routing_check_explicit() {
  local class="$1" requested="$2" review="$3" mode="$4" premium="${5:-}"
  ROUTING_KEY="$requested"
  if [ -n "$class" ]; then ROUTING_KEY="$(_routing_model_key "$requested")"; fi
  if ! model_info "$ROUTING_KEY" || ! ROUTING_IDENTITY="$(_routing_model_identity)"; then
    _routing_refuse "unknown model '$requested' (known: $WOLFMUX_MODEL_KEYS)"
    return
  fi
  if [ -n "$class" ] && ! _routing_class_permits "$class" "$ROUTING_IDENTITY" "$MODEL_BILLING" "$review"; then
    _routing_refuse "'$requested' cannot be used for '$class'"
    return
  fi
  if [ "$MODEL_BILLING" = metered ] && ! wolfmux_metered_on; then
    _routing_refuse "'$requested' is metered and the owner has not enabled metered models"
    return
  fi
  if [ -n "$class" ] && _routing_premium "$ROUTING_IDENTITY" "$ROUTING_KEY"; then
    if [ "$mode" = relaunch ]; then
      if [ "$premium" != premium-authorized ]; then
        _routing_refuse "'$requested' requires prior human authorization for this relaunch"
        return
      fi
    elif ! (require_operator "classified model $ROUTING_KEY" "a human-only model" "pick a model in the class ladder"); then
      return 64
    fi
  fi
}

_routing_class_known() {
  routing_class_valid "$1" || [ "$1" = security-review ]
}

# For an unchanged automatic relaunch. The caller must verify the saved
# model and the review or premium authorization records before passing proof.
routing_relaunch_check() (
  local class="${1:-}" ROUTING_KEY ROUTING_IDENTITY
  if [ -n "$class" ] && ! _routing_class_known "$class"; then
    _routing_refuse "unknown class '$class'"
    return
  fi
  _routing_check_explicit "$class" "${2:-}" "${3:-}" relaunch "${4:-}" || return
  printf '%s\n' "$ROUTING_KEY"
)

_routing_warn() {
  printf 'model routing: warning: %s\n' "$1" >&2
}

# The fourth argument must come from a caller that enforces an independent
# Opus review. The fifth is for assignment to an already-proven running model.
# The sixth is set by worker staffing paths after resolving the task class.
routing_choose() (
  local class="${1:-}" requested="${2:-}" why="${3:-}" review="${4:-}"
  local viability="${5:-}" reference expected ladder guard mismatch status design_astra=0
  local ROUTING_KEY="" ROUTING_IDENTITY="" ROUTING_FIRST_AVAILABLE ROUTING_FIRST_UNKNOWN ROUTING_REQUEST_STATUS=""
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
  if ! _routing_class_known "$class"; then
    _routing_refuse "unknown class '$class'"
    return
  fi

  if [ -z "$requested" ]; then
    ladder="$(_routing_ladder "$class" "$(policy_get model-routing)" "$review")"
    if [ "$class" = design ]; then
      if [ -z "$ladder" ]; then
        _routing_refuse "design has no model configured. The owner can enable Astra with 'teamctl policy model-routing design=astra'"
        return
      fi
      if grep -qxF astra <<< "$ladder"; then
        if [ "${6:-}" = staffing ] && _routing_design_astra_caller; then
          design_astra=1
        else
          ladder="$(sed '/^astra$/d' <<< "$ladder")"
        fi
      fi
    fi
    _routing_scan_ladder "$ladder"
    if [ -n "$ROUTING_FIRST_AVAILABLE" ]; then
      printf '%s\n' "$ROUTING_FIRST_AVAILABLE"
    elif [ "$ROUTING_FIRST_UNKNOWN" = astra ]; then
      _routing_refuse "could not verify local availability for Astra; check local Codex sign-in and retry design staffing"
    elif [ -n "$ROUTING_FIRST_UNKNOWN" ]; then
      _routing_refuse "could not verify local availability for '$class'; retry with explicit model '$ROUTING_FIRST_UNKNOWN' to attempt its launch"
    elif [ "$design_astra" = 1 ]; then
      _routing_refuse "Astra is unavailable for design staffing. Check local Codex sign-in and try again."
    else
      _routing_refuse "no available model for '$class'"
    fi
    return
  fi

  _routing_check_explicit "$class" "$requested" "$review" fresh || return
  guard="$(policy_get model-guard)"
  if [ "$guard" != off ] && [[ "$why" != *[![:space:]]* ]]; then
    ladder="$(_routing_ladder "$class" "$(policy_get model-routing)" "$review")"
    _routing_scan_ladder "$ladder" "$viability"
    reference="${ROUTING_FIRST_AVAILABLE:-$ROUTING_FIRST_UNKNOWN}"
    expected=""
    if [ -n "$reference" ] && model_info "$reference"; then expected="$(_routing_model_identity)"; fi
    if [ "$ROUTING_IDENTITY" != "$expected" ]; then
      if [ -n "$ROUTING_FIRST_AVAILABLE" ]; then
        mismatch="'$class' routes to '$ROUTING_FIRST_AVAILABLE' now; '$requested' needs --why with a reason"
      elif [ -n "$reference" ]; then
        mismatch="'$class' could not verify '$reference'; '$requested' needs --why with a reason"
      else
        mismatch="no available model in the '$class' ladder; '$requested' needs --why with a reason"
      fi
      if [ "$guard" = warn ]; then
        _routing_warn "$mismatch"
      else
        _routing_refuse "$mismatch"
        return
      fi
    fi
  fi
  if [ "$viability" != running ]; then
    status="${ROUTING_REQUEST_STATUS:-0}"
    if [ -z "$ROUTING_REQUEST_STATUS" ]; then _routing_model_available "$ROUTING_KEY" || status=$?; fi
    case "$status" in
      0) ;;
      2) _routing_warn "could not verify local sign-in for '$requested'; continuing with the explicit model" ;;
      *) _routing_refuse "'$requested' is not locally available for '$class'"; return ;;
    esac
  fi
  printf '%s\n' "$ROUTING_KEY"
)

# Reuse the process-group deadline from checks.sh. Capture status privately
# in a file so an inherited pipe cannot keep the caller waiting on a child.
ROUTING_AUTH_PROBE_SECONDS=3
_routing_auth_probe() (
  local output status=0
  [ -n "${CHECKS_PERL:-}" ] || return 1
  output="$(umask 077; mktemp "${TMPDIR:-/tmp}/wm-routing.XXXXXX" 2>/dev/null)" || return 1
  trap '/bin/rm -f "$output"' EXIT
  trap 'exit 129' HUP
  trap 'exit 130' INT
  trap 'exit 143' TERM
  /usr/bin/perl -e "$CHECKS_PERL" routing-auth "$ROUTING_AUTH_PROBE_SECONDS" \
    "$output" "$@" >/dev/null 2>&1 || status=$?
  # A command that finished may emit a definite sign-out even on failure.
  # A timeout or runner failure leaves its partial output uninterpreted.
  [ "$status" -lt 124 ] || return "$status"
  head -c 32768 "$output" 2>/dev/null || return 125
  return "$status"
)

_routing_provider_key_available() {
  _routing_auth_probe /bin/bash -c '
    . "$1/lib/providers.sh"
    wolfmux_provider_key_exists "$2"
  ' routing-auth "$WOLFMUX_HOME" "$1" >/dev/null
}

# Return 0 if available, 1 on definitive local unavailability, 2 when a
# sign-in probe cannot establish either result.
_routing_model_available() (
  local key="$1" launcher provider status=0 identity
  launcher="$(launcher_path "$key")" && [ -x "$launcher" ] || return 1
  model_info "$key" || return 1
  if [ "$MODEL_FAMILY" = codex ]; then
    _routing_codex_available
  elif provider="$(wolfmux_provider_of_model "$key")"; then
    [ "$MODEL_BILLING" != metered ] || wolfmux_metered_on || return 1
    wolfmux_resolve_claude >/dev/null || return 1
    _routing_provider_key_available "$provider" || status=$?
    case "$status" in
      0) return 0 ;;
      44) return 1 ;; # macOS security reports errSecItemNotFound.
      *) return 2 ;;
    esac
  else
    if [ "$launcher" = "$WOLFMUX_BIN_DIR/$MODEL_LAUNCHER" ]; then
      wolfmux_resolve_claude >/dev/null || return 1
    fi
    identity="$(_routing_model_identity)" || return 1
    _routing_claude_available "$launcher" "$identity"
  fi
)

_routing_claude_available() {
  local auth verdict status=0
  auth="$(WOLFMUX_DRY_RUN=0 _routing_auth_probe /bin/bash -c 'exec "$@" 2>/dev/null' \
    routing-auth "$1" auth status --json)" || status=$?
  verdict="$("$JQ_BIN" -rs '
    if length != 1 or (.[0] | type) != "object" then "unknown"
    else .[0] |
      if .loggedIn == false or
        (.authMethod | IN("none", "api_key", "apiKey", "api_key_helper", "oauth_token", "third_party", "console"))
      then "unavailable"
      elif .loggedIn == true and .authMethod == "claude.ai" then "available"
      else "unknown"
      end
    end' 2>/dev/null <<< "$auth")" || verdict=unknown
  if [ "$verdict" = unavailable ] || _routing_claude_exhausted "$2"; then return 1; fi
  if [ "$verdict" = available ] && [ "$status" -eq 0 ]; then return 0; fi
  return 2
}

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
  local bin login status=0
  bin="$(wolfmux_resolve_codex)" || return 1
  wolfmux_scrub_codex_env
  login="$(_routing_auth_probe "$bin" -c 'forced_login_method="chatgpt"' \
    -c 'model_provider="openai"' login status)" || status=$?
  login="${login%%$'\n'*}"
  case "$login" in
    "Not logged in" | "API key configured - "* | "Logged in using an API key"* | \
    "Logged in using Amazon Bedrock "* | "Logged in using access token" | \
    "Logged in using personal access token" | "Logged in using workload identity") return 1 ;;
  esac
  if _routing_gpt_exhausted; then return 1; fi
  if [ "$login" = "Logged in using ChatGPT" ] && [ "$status" -eq 0 ]; then return 0; fi
  return 2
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

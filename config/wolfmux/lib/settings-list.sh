#!/bin/bash
# The Settings window's read-only interface.
. "$WOLFMUX_HOME/lib/settings-rows.sh"

# Read one snapshot of the team's or project's settings, with the same field names
# used by meta_get and project_policy_get. Keep malformed fields separate from absent
# ones before policy_effective applies its normal defaults and validation.
_settings_snapshot() {
  local file="$1" prefix="$2" field state value key fields=layout
  [ -e "$file" ] || return 0
  for key in $POLICY_KEYS; do fields="$fields policy_${key//-/_}"; done
  while IFS= read -r -d '' field && IFS= read -r -d '' state && IFS= read -r -d '' value; do
    if [ "$field" = complete ]; then return 0; fi
    printf -v "${prefix}_${field}" '%s' "$value"
    printf -v "${prefix}_${field}_state" '%s' "$state"
  done < <("$JQ_BIN" -sj --arg fields "$fields" '
    ($fields | split(" ")) as $allowed |
    if length != 1 or (.[0] | type != "object") then error("invalid settings record")
    else .[0] | to_entries[] |
      select(.key as $field | ($allowed | index($field)) != null) |
      .key, "\u0000",
      (if (.value | type) == "string" and (.value | contains("\u0000") | not) then "ok" else "bad" end), "\u0000",
      (if (.value | type) == "string" and (.value | contains("\u0000") | not) then .value else "" end), "\u0000"
    end' "$file" 2>/dev/null && printf 'complete\0ok\0\0')
  printf -v "${prefix}_failed" '%s' yes
}

_settings_saved() {
  local field="${1}_${2}" state="${1}_${2}_state" failed="${1}_failed"
  saved="${!field:-}"
  if [ "${!failed:-}" = yes ] || [ "${!state:-}" = bad ]; then
    error="This setting could not be read."
  fi
}

# The integer policy types have validators but do not expose their bounds.
# Find the accepted interval using the same validator as teamctl policy.
_settings_policy_bounds() {
  local key="$1" valid="$2" low high mid
  min="" max=""
  policy_valid "$key" "$valid" || return 0
  low=0 high="$valid"
  while [ "$low" -lt "$high" ]; do
    mid=$(((low + high) / 2))
    if policy_valid "$key" "$mid"; then high="$mid"; else low=$((mid + 1)); fi
  done
  min="$low"
  low="$valid" high=999999999
  while [ "$low" -lt "$high" ]; do
    mid=$(((low + high + 1) / 2))
    if policy_valid "$key" "$mid"; then low="$mid"; else high=$((mid - 1)); fi
  done
  max="$low"
}

_settings_choice_kind() {
  case "$choices" in
    'on|off' | 'off|on') kind=bool choices='on|off' ;;
    '1|0' | '0|1') kind=bool choices='1|0' ;;
    'idle|off' | 'off|idle') kind=bool choices='idle|off' ;;
    # policy_choices also describes free-form syntax in prose.
    '' | *[!a-z0-9_\|-]*) kind=text choices="" ;;
    *'|'*) kind=choice ;;
    *) kind=text choices="" ;;
  esac
}

_settings_policy_kind() {
  local fallback="policy_default_${1//-/_}" words="policy_choices_${1//-/_}"
  case "$1" in
    breaker-token-limit) kind=int min=0 max=1000000000000 ;;
    context-budget | disk-min-gb)
      kind=int
      _settings_policy_bounds "$1" "${!fallback}"
      ;;
    *)
      choices="${!words}"
      _settings_choice_kind
      ;;
  esac
}

_settings_policy() {
  local field="policy_${id//-/_}" fallback="policy_default_${id//-/_}"
  default="${!fallback}"
  if policy_is_project_key "$id"; then
    _settings_saved project "$field"
    [ -z "$saved" ] || source=project
  else
    _settings_saved team "$field"
    [ -z "$saved" ] || source=own
  fi
  value="$default"
  if [ -n "$saved" ]; then value="$(policy_effective "$id" "$saved")"; fi
  if [ "$id" = branch-template ]; then
    if [ -z "$default" ]; then default="$(wt_default_template)"; fi
    if [ -z "$value" ]; then value="$default"; fi
  fi
  _settings_policy_kind "$id"
  command="teamctl policy $id <value>"
  case "$id" in breaker-*) command="teamctl setting touch ask team $id <value>" ;; esac
}

_settings_metered() {
  local file ancestor
  if ! file="$(wolfmux_owner_config)" || [ -z "$file" ]; then
    error="The owner configuration could not be read."
    return
  fi
  # A missing config uses the default. A path Wolfmux cannot inspect leaves
  # the billing setting unknown.
  ancestor="${file%/*}"
  while [ -n "$ancestor" ] && [ ! -e "$ancestor" ]; do ancestor="${ancestor%/*}"; done
  if [ ! -d "${ancestor:-/}" ] || [ ! -x "${ancestor:-/}" ] ||
    { { [ -e "$file" ] || [ -L "$file" ]; } && { [ ! -f "$file" ] || [ ! -r "$file" ]; }; }; then
    error="The owner configuration could not be read."
    return
  fi
  if _wolfmux_metered_in_file "$file"; then
    value=on source=own
  else
    value=off
    if config_stored WOLFMUX_METERED >/dev/null; then source=own; fi
  fi
}

_settings_config() {
  local configured="configured_$id" inherited="CONFIG_ENV_$id" spec="provider_spec_$id"
  if [ -n "${!spec:-}" ]; then
    # The provider table supplies one default per provider. The shape of each
    # provider option is shared, so get it once from config_spec, not per row.
    read -r CFG_KIND CFG_RULE <<<"${!spec}"
    local fallback="provider_default_$id"
    CFG_DEFAULT="${!fallback}"
  else
    config_spec "$id" || { error="This setting has no configuration rule."; return; }
  fi
  default="$CFG_DEFAULT"
  case "$CFG_KIND" in
    words) choices="$CFG_RULE"; _settings_choice_kind ;;
    int) kind=int min="${CFG_RULE% *}" max="${CFG_RULE#* }" ;;
    policy) _settings_policy_kind "$CFG_RULE" ;;
    context)
      if [ "$CFG_RULE" = glm ]; then
        kind=text
      else
        kind=int min="$context_min" max="$context_max"
      fi
      ;;
    # Some of these accept words as well as numbers (for example off or 1m).
    # Keep those as text so their non-numeric values remain usable.
    *) kind=text ;;
  esac
  if [ "$id" = WOLFMUX_METERED ]; then
    _settings_metered
  else
    value="$default"
    if [ -n "${!configured:-}" ]; then value="${!configured}" source=own; fi
    if [ "$id" != WOLFMUX_ORPHAN_STEWARD ]; then
      case "$CONFIG_ENV_NAMES" in
        *" $id "*) if [ -n "${!inherited:-}" ]; then value="${!inherited}" source=own; fi ;;
      esac
    fi
    if [ "$config_unreadable" = yes ] && [ "$source" = default ]; then error="The owner configuration could not be read."; fi
  fi
}

_settings_preset() {
  local key expected matches=0 changed=0
  kind=choice choices='delivery|classic' default=classic value=classic
  if [ -z "$team_name" ]; then source=unset; return; fi
  while read -r key expected; do
    _settings_saved team "policy_${key//-/_}"
    if [ -n "$saved" ]; then
      changed=1
      [ "$expected" = "$saved" ] && matches=$((matches + 1))
    fi
  done <<<"$PRESET_TABLE"
  if [ "$changed" = 1 ]; then
    source=own
    if [ "$matches" -eq "$(printf '%s\n' "$PRESET_TABLE" | /usr/bin/wc -l)" ]; then
      value=delivery
    else
      value=custom
    fi
  fi
}

_settings_agent_models() {
  local file role model
  kind=text source=unset
  [ -n "$team_name" ] || return 0
  for file in "$STATE_DIR"/agents/*.json; do
    [ -f "$file" ] || continue
    role="${file##*/}"
    role="${role%.json}"
    model="$(reg_field "$role" model 2>/dev/null | LC_ALL=C /usr/bin/tr '[:cntrl:]' '?')" ||
      { error="An agent model could not be read."; return; }
    # reg_field ends a value with a newline. Strip its replacement while
    # preserving the replacements for controls inside the saved model.
    model="${model%\?}"
    if [ -n "$model" ]; then
      value="${value:+$value$'\n'}${role//[[:cntrl:]]/?}: $model"
      source=own
    fi
  done
}

_settings_list_rows() {
  local provider up cached key line auth_kind auth_rule auth_default config_unreadable=no
  local fallback words
  while IFS= read -r -d '' key && IFS= read -r -d '' fallback && IFS= read -r -d '' words; do
    local "policy_default_${key//-/_}=${fallback%$'\n'}" "policy_choices_${key//-/_}=${words%$'\n'}"
  done < <(
    for key in $POLICY_KEYS; do
      printf '%s\0' "$key"
      policy_effective "$key" ""
      printf '\0'
      policy_choices "$key"
      printf '\0'
    done
  )
  for key in $WOLFMUX_CONFIG_KEYS; do
    local "configured_$key=" "provider_spec_$key=" "provider_default_$key="
  done
  # Reuse the startup loader's snapshot and config_env_note's original environment.
  # Reading the file again per row both costs time and can mix two versions of it.
  while IFS= read -r line; do
    key="${line%%=*}"
    if [ -n "$key" ] && config_known "$key"; then printf -v "configured_$key" '%s' "${line#*=}"; fi
  done <<<"$WOLFMUX_CONFIG_LOADED"
  if [ -e "$WOLFMUX_HOME/config" ] && [ ! -r "$WOLFMUX_HOME/config" ]; then config_unreadable=yes; fi

  config_spec WOLFMUX_GLM_AUTH_MODE
  auth_kind="$CFG_KIND" auth_rule="$CFG_RULE" auth_default="$CFG_DEFAULT"
  config_spec WOLFMUX_GLM_CONTEXT
  local context_kind="$CFG_KIND"
  local context_min="" context_max=""
  CFG_RULE=kimi
  if [[ $(config_accepts) =~ from\ ([0-9]+)\ to\ ([0-9]+) ]]; then
    context_min="${BASH_REMATCH[1]}" context_max="${BASH_REMATCH[2]}"
  fi
  # Take the model kind from a pinnable provider. Its default is per provider.
  config_spec WOLFMUX_KIMI_MODEL
  local model_kind="$CFG_KIND"
  while read -r provider cached; do
    local "present_$provider=$cached"
  done < <(
    for provider in $WOLFMUX_PROVIDERS; do
      (
        if wolfmux_provider_key_exists "$provider"; then cached=stored; else cached=none; fi
        printf '%s %s\n' "$provider" "$cached"
      ) &
    done
    wait
  )
  for provider in $WOLFMUX_PROVIDERS; do
    wolfmux_provider_info "$provider"
    up="$(printf '%s' "$provider" | /usr/bin/tr a-z A-Z)"
    local "provider_spec_WOLFMUX_${up}_AUTH_MODE=$auth_kind $auth_rule" "provider_default_WOLFMUX_${up}_AUTH_MODE=$auth_default"
    local "provider_spec_WOLFMUX_${up}_CONTEXT=$context_kind $provider" "provider_default_WOLFMUX_${up}_CONTEXT=$PROVIDER_CONTEXT"
    if [ "$PROVIDER_PINNABLE" = 1 ]; then
      local "provider_spec_WOLFMUX_${up}_MODEL=$model_kind $provider" "provider_default_WOLFMUX_${up}_MODEL=$PROVIDER_MAIN_MODEL"
      local "provider_spec_WOLFMUX_${up}_FAST_MODEL=$model_kind $provider" "provider_default_WOLFMUX_${up}_FAST_MODEL=$PROVIDER_FAST_MODEL"
    fi
  done
  # Collect the two groups in parallel, preserving catalog order in the output.
  /bin/cat <(_settings_sections 1 4) <(_settings_sections 5 10)
}

# The desktop apps bring a Codex of their own, which wolfmux_resolve_codex starts too.
_settings_tool() {
  case "$1" in
    codex) tool_path codex /Applications/ChatGPT.app/Contents/Resources/codex /Applications/Codex.app/Contents/Resources/codex ;;
    *) tool_path "$1" ;;
  esac >/dev/null
}

_settings_sections() {
  local section id where reader slice flags title help takes_effect arg provider
  local kind choices min max value source default command error saved
  while IFS='|' read -r section id where reader slice flags title help takes_effect arg; do
    [ "$section" -ge "$1" ] && [ "$section" -le "$2" ] || continue
    case "$where" in
      team) [ -n "$team_name" ] || [ "$id" = model ] || continue ;;
      project) [ -n "$project_root" ] || continue ;;
    esac
    kind=info choices="" min="" max="" value="" source=default default="" command="" error="" saved=""
    case "$reader" in
      policy) _settings_policy ;;
      config) _settings_config ;;
      installed)
        default='not found' value='not found'
        if _settings_tool "$id"; then value=installed source=own; fi
        ;;
      key)
        kind=key default=none
        provider="present_$arg"
        value="${!provider}"
        if [ "$value" = stored ]; then source=own; else source=unset; fi
        ;;
      agent-model) _settings_agent_models ;;
      preset) _settings_preset ;;
      layout)
        config_spec WOLFMUX_LAYOUT
        default="$CFG_DEFAULT"
        if layout_valid "${WOLFMUX_LAYOUT:-}"; then default="$WOLFMUX_LAYOUT"; fi
        value="$default"
        if [ -n "$team_name" ]; then value="$(layout_current)"; fi
        _settings_saved team layout
        [ -z "$saved" ] || source=own
        choices="${WOLFMUX_LAYOUTS// /|}" kind=choice command="teamctl layout <value>"
        ;;
      store)
        default=native value=native
        if [ -n "$project_root" ]; then value="$(store_kind)"; fi
        if [ -n "$project_root" ] && [ -f "$PROJECT_STATE/store" ]; then source=project; fi
        ;;
      app-bool) kind=bool choices='on|off' source=unset ;;
      app-scene) kind=choice choices='archipelago|islands' default=archipelago source=unset ;;
      app-detail) kind=choice choices='auto|light|full' default=auto source=unset ;;
      app-info) source=unset ;;
      note) source=unset ;;
    esac
    printf '%s\0' "$section" "$id" "$where" "$reader" "$slice" "$flags" "$title" "$help" "$takes_effect" \
      "$kind" "$choices" "$min" "$max" "$value" "$source" "$default" "$command" "$error"
  done < <(settings_catalog)
}

settings_list_command() {
  if [ "$#" -eq 3 ] && [ "$1" = --json ] && [ "$2" = --models-for ]; then
    _settings_model_choices "$3"
    return
  fi
  [ "$#" -eq 1 ] && [ "$1" = --json ] || die_usage "usage: teamctl setting list --json [--team <name>]"
  local project_root="" project_name="" team_name="${WOLFMUX_TEAM_ARG:-}"
  local PROJECT_STATE="" PROJECT_TREES="" STATE_DIR="" project_failed="" team_failed=""
  local key field project_key_name
  local team_layout="" team_layout_state=""
  for key in $POLICY_KEYS; do
    field="policy_${key//-/_}"
    local "project_$field=" "project_${field}_state=" "team_$field=" "team_${field}_state="
  done
  if project_root="$(repo_root_of "$PWD" 2>/dev/null)"; then
    project_name="${project_root##*/}"
    project_key_name="$(project_key "$project_root")"
    PROJECT_STATE="$WOLFMUX_DATA/state/$project_key_name"
    PROJECT_TREES="$WOLFMUX_DATA/worktrees/$project_key_name"
    _settings_snapshot "$(project_policy_file)" project
    if [ -n "$team_name" ]; then
      local TEAM SESSION
      team_paths "$team_name"
      [ -d "$STATE_DIR" ] || die_usage "No team named '$team_name' exists in this project."
      _settings_snapshot "$STATE_DIR/meta.json" team
    fi
  elif [ -n "$team_name" ]; then
    die_usage "Run this command in the team's project folder."
  fi

  _settings_list_rows | "$JQ_BIN" -Rs --arg team "$team_name" --arg root "$project_root" --arg name "$project_name" '
    def row:
      {section: (.[0] | tonumber), id: .[1], where: .[2], slice: (.[4] | tonumber),
       advanced: (.[5] == "advanced"), shown_only: (.[5] == "shown"), name: .[6], help: .[7],
       takes_effect: .[8], kind: .[9], value: (if .[17] != "" or .[2] == "app" then null else .[13] end),
       source: (if .[17] != "" then "unset" else .[14] end), default: .[15],
       proof: (.[4] == "2" and .[1] != "map-scene" and .[1] != "map-detail"),
       command: (if .[16] == "" or .[4] == "2" then null else .[16] end)}
      + (if .[10] != "" then {choices: (.[10] | split("|"))} else {} end)
      + (if .[11] != "" then {min: (.[11] | tonumber), max: (.[12] | tonumber)} else {} end)
      + (if .[17] != "" then {error: .[17]} else {} end);
    split("\u0000") as $fields |
    {version: 1, team: ($team | select(length > 0) // null),
     project: (if $root == "" then null else {root: $root, name: $name} end),
     rows: [range(0; ($fields | length) - 1; 18) as $i | $fields[$i:$i+18] | row]}
  '
}

settings_teams_command() {
  [ "$#" -eq 1 ] && [ "$1" = --json ] && [ -z "${WOLFMUX_TEAM_ARG:-}" ] ||
    die_usage "usage: teamctl setting teams --json"
  local key team
  {
    while IFS= read -r key; do
      dash_project_load "$key" || continue
      while IFS= read -r team; do
        printf '%s\0' "$ROOT" "${ROOT##*/}" "$team" "$key"
      done < <(team_list)
    done < <(dash_projects)
  } | "$JQ_BIN" -Rs '
    split("\u0000") as $fields |
    [range(0; ($fields | length) - 1; 4) as $i |
      {root: $fields[$i], project: $fields[$i+1], team: $fields[$i+2], projectID: $fields[$i+3]}]
  '
}

settings_read_command() {
  [ -z "${WOLFMUX_PROJECT_ARG:-}" ] || die_usage "Run teamctl setting from the project folder."
  case "${1:-}" in
    list) shift; settings_list_command "$@" ;;
    teams) shift; settings_teams_command "$@" ;;
    *) die_usage "usage: teamctl setting <list|teams> --json" ;;
  esac
}

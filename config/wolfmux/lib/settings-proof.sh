#!/bin/bash
# settings-proof.sh — one touch on the sensor in place of the human's terminal, for one settings change.
# The Mac app changes every setting this way, also the few that a lead may change without the human.
#
#   teamctl setting touch ask <team|project|owner> <name> <new value>    what the app shows and signs
#   teamctl setting touch ask owner <name> --unset                       the same for a value taken away
#   teamctl setting touch ask preset <delivery|classic>                  all settings of a preset at once
#   teamctl setting touch ask agent <role> <model> <next|now>            the model of one agent
#   teamctl setting touch ask key <add|replace|remove> <provider> [<sum>]   a provider's key (lib/settings-key.sh)
#   teamctl setting touch answer <id>      the signature on stdin: checks it and makes the change
#   teamctl setting touch log              every change made this way
#   teamctl map touch list|answer|log      the same for an answer list of the map (lib/map-touch.sh)
#   teamctl map touch key                  the key that the Mac app set up, read back from its one place
#   teamctl map touch test|tested          one test touch after the key was set up: it changes nothing
#
# "ask" changes nothing. Before a key is set up it still prints the change, with "key": "" and no question:
# the window then shows the command for the terminal. "answer" takes the setting, its values and its place from the signed text, never
# from its arguments. The check and the change happen in this one process: no file, flag or variable says
# "already proven". The signature is checked by map/touch.py under the system's own python3 with an empty
# environment. Order of locks: the lock of the file that changes, then the list of used numbers.

SETTINGS_USAGE="usage: teamctl setting touch ask <team|project|owner> <name> <value>|--unset | teamctl setting touch ask preset <delivery|classic> | teamctl setting touch ask agent <role> <model> <next|now> | teamctl setting touch ask key <add|replace> <provider> <sum> | teamctl setting touch ask key remove <provider> | teamctl setting touch answer <id> | teamctl setting touch log"

MAP_TOUCH_USAGE="usage: teamctl map touch list | answer <list> | log | key | test | tested"

_touch_py() { # <verb> [<argument>...]
  local verb="$1"
  shift
  /usr/bin/env -i /usr/bin/python3 -I -B "$WOLFMUX_HOME/map/touch.py" "$verb" "$WOLFMUX_DATA" "$@"
}

# settings_touch_enrolled — 0 when a key was set up. A file test: it runs before every human-only change.
# A link that leads nowhere counts too: it must not bring back the time before the key.
# The same location as map/touch.py, spelled out here so no variable can move it.
# The legacy key file still requires proof so an update cannot silently disable that requirement.
settings_touch_enrolled() {
  local file="/Library/Application Support/Wolfmux/touch-$UID.json"
  [ -e "$file" ] || [ -L "$file" ] || [ -e "$WOLFMUX_DATA/map/touch/key.json" ] || [ -L "$WOLFMUX_DATA/map/touch/key.json" ]
}

# _settings_no_plants — perl loads modules that these name; shasum and others are perl too, not only our own calls
_settings_no_plants() { unset PERL5OPT PERL5LIB PERLLIB PERL5DB PERLIO PERL_UNICODE; }

# _settings_gate <what was typed> — dies for an agent, a check run and a process below either. It does not
# prove the person: only the signature does.
_settings_gate() {
  operator_refuse_in_check "$1"
  caller_resolve
  [ -z "$CALLER_ROLE" ] || die "'teamctl $1' is the human's, in the Mac app. You are '$(team_identity "${CALLER_TEAM:-$WOLFMUX_DEFAULT_TEAM}" "$CALLER_ROLE")'. Nothing was changed." 77
  ! operator_under_agent || die "'teamctl $1' is the human's, in the Mac app: $OPERATOR_WHY. Nothing was changed." 77
}

_settings_refuse() { die "$1 Nothing was changed." "${2:-77}"; }

# --- the text of the sheet ----------------------------------------------------------------------

# _settings_body — prints the change that is shown and signed, all of it. It reads the caller's op, scope,
# root, team, name, old, old_set, new, new_set, now and source; "answer" calls it again and compares.
_settings_body() {
  local for_whom value is_looser=0 before after loosens command text
  settings_row "$name" || return 1
  case "$scope" in
    team) for_whom="team $team of $root" ;;
    project) for_whom="every team of $root" ;;
    owner) for_whom="every team of every project on this Mac" ;;
    *) return 1 ;;
  esac
  before="not set (what counts now: $now, $(_settings_source "$source"))"
  [ "$old_set" = 0 ] || before="${old:-set to nothing}"
  after="not set (Wolfmux uses its own value)"
  [ "$new_set" = 0 ] || after="${new:-set to nothing}"
  case " $SETTINGS_LOOSENING " in *" * "*) is_looser=1 ;; esac
  [ "$new_set" = 1 ] || is_looser=1 # Wolfmux's own value may be the looser one
  for value in $SETTINGS_LOOSENING; do [ "$value" != "$new" ] || is_looser=1; done
  loosens="Nothing: this is the stricter side of the setting."
  [ "$is_looser" = 0 ] || loosens="$SETTINGS_EFFECT"
  command="$(_settings_command)"
  text="$(
    printf '%s\n%s\n\nFor: %s\nBefore: %s\nAfter: %s\n\n' "$SETTINGS_WHAT" "$name" "$for_whom" "$before" "$after"
    [ "$source" != env ] || printf 'The environment of the app sets it to %s, and that wins there.\n\n' "${now:-nothing}"
    printf 'What this allows or changes: %s\n' "$loosens"
  )"
  "$JQ_BIN" -cnS --arg op "$op" --arg scope "$scope" --arg root "$root" --arg team "$team" --arg name "$name" \
    --arg old "$old" --arg oset "$old_set" --arg new "$new" --arg nset "$new_set" --arg now "$now" --arg source "$source" \
    --arg from "$before" --arg to "$after" --arg whom "$for_whom" --arg loosens "$loosens" --arg command "$command" --arg text "$text" \
    '{op: $op, scope: $scope, root: $root, team: $team, name: $name, now: $now, source: $source,
      old: (if $oset == "1" then $old else null end), new: (if $nset == "1" then $new else null end),
      from: $from, to: $to, for: $whom, loosens: $loosens, command: $command, text: $text}'
}

# _settings_command — the same change in your own terminal, for a Mac without a sensor
_settings_command() {
  case "$scope:$new_set" in
    owner:1) printf 'teamctl config set %s %s\n' "$name" "$(_settings_word "$new")" ;;
    owner:0) printf 'teamctl config unset %s\n' "$name" ;;
    team:*) printf 'cd %s && teamctl %s %s --team %s\n' "$(_settings_word "$root")" \
      "$([ "$name" = layout ] || printf 'policy ')$name" "$(_settings_word "$new")" "$team" ;;
    *) printf 'cd %s && teamctl policy %s %s\n' "$(_settings_word "$root")" "$name" "$(_settings_word "$new")" ;;
  esac
}

# _settings_word <text> — one word for a shell, in quotes when it needs them
_settings_word() {
  case "$1" in
    "" | *[!A-Za-z0-9_./:=,@%+-]*) printf "'%s'\n" "$(printf '%s' "$1" | /usr/bin/sed "s/'/'\\\\''/g")" ;;
    *) printf '%s\n' "$1" ;;
  esac
}

# _settings_is_signed <body> — 0 when this body is the signed one, field by field
_settings_is_signed() { [ -n "$1" ] && [ "$1" = "$(printf '%s' "$SETTINGS_TAKEN" | "$JQ_BIN" -cS .change)" ]; }

_settings_source() { # where the value that counts now comes from
  case "$1" in
    env) printf 'from the environment\n' ;;
    all) printf "from the setting for all teams or Wolfmux's own value\n" ;;
    *) printf "Wolfmux's own value\n" ;;
  esac
}

# --- the place of a setting ---------------------------------------------------------------------

# _settings_open <scope> <name> — dies unless this name belongs there and may be changed by touch
_settings_open() {
  settings_row "$2" || _settings_refuse "'$2' cannot be changed by touch."
  case "$1" in
    owner)
      declare -F config_write_locked >/dev/null || _settings_refuse "This Wolfmux cannot change the settings of all teams yet." 78
      config_is_protected "$2" || _settings_refuse "'$2' is not a setting of all teams."
      ;;
    team | project)
      case " $POLICY_KEYS layout " in *" $2 "*) ;; *) _settings_refuse "'$2' is not a setting of a $1." ;; esac
      if policy_is_project_key "$2"; then
        [ "$1" = project ] || _settings_refuse "'$2' belongs to the whole project, not to one team."
      else
        [ "$1" = team ] || _settings_refuse "'$2' belongs to one team, not to the project."
        [ -d "$STATE_DIR" ] || _settings_refuse "There is no team '$TEAM' in this project."
      fi
      ;;
    *) die_usage "$SETTINGS_USAGE" ;;
  esac
}

# _settings_stored <scope> <name> — SETTINGS_STORED = the stored value, to its last byte ($(...) alone
# would drop a line break at its end, and another value would pass for the signed one); 1 when none is set
_settings_stored() {
  local rc=0
  if [ "$1" = owner ]; then
    SETTINGS_STORED="$(config_stored "$2" && printf x)" || rc=1
  elif [ "$2" = layout ]; then
    SETTINGS_STORED="$(meta_get layout 2>/dev/null; printf x)"
  else
    SETTINGS_STORED="$(policy_stored "$2" && printf x)" || rc=1
  fi
  SETTINGS_STORED="${SETTINGS_STORED%x}"
  SETTINGS_STORED="${SETTINGS_STORED%$'\n'}"
  [ "$1" = owner ] || [ -n "$SETTINGS_STORED" ] || rc=1
  return "$rc"
}

# _settings_rules <scope> <set|unset> <name> <value> — dies as the terminal's way does
_settings_rules() {
  if [ "$3" = layout ]; then layout_check "$4"; return; fi
  if [ "$1" != owner ]; then policy_rules "$3" "$4"; return; fi
  config_value_ok "$2" "$3" "$4" || _settings_refuse "${CONFIG_WHY:-This value is not possible}." 64
}

_settings_lock() { if [ "$1" = owner ]; then config_lock; else settings_lock; fi; }
_settings_unlock() { if [ "$1" = owner ]; then config_unlock; else settings_unlock; fi; }

# _settings_write <scope> <set|unset> <name> <value> <old> <old is set> — the caller holds the lock
_settings_write() {
  if [ "$1" = owner ]; then
    if [ "$6" = 1 ]; then config_write_locked "$2" "$3" "$4" was "$5"; else config_write_locked "$2" "$3" "$4" was-unset; fi
    return
  fi
  if [ "$3" = layout ]; then meta_put layout "$4"; return; fi
  if [ "$3" = breaker-check ]; then breaker_setting_write "$4"; return; fi
  if [ "$3" != team-memory ]; then policy_put "$3" "$4"; return; fi
  # The folder and the record belong to this change. In its own process: what fails there must not end this one
  # before the record of the touch says so, and nothing it starts may keep the lock (descriptor 9).
  if [ "$4" = off ]; then (memory_disable_apply) 9>&-; else (memory_enable_apply "$4") 9>&-; fi
}

# --- ask ----------------------------------------------------------------------------------------

_settings_ask() {
  local scope="${1:-}" name="${2:-}" op=set new="${3:-}" new_set=1 old="" old_set=1 now="" source="" body root="" team=""
  [ "$#" -eq 3 ] && [ -n "$name" ] || die_usage "$SETTINGS_USAGE"
  if [ "$new" = --unset ]; then
    [ "$scope" = owner ] || _settings_refuse "Only a setting of all teams can be taken away." 64
    op=unset new="" new_set=0
  fi
  case "$scope" in
    team) load_project; root="$ROOT" team="$TEAM" ;;
    project) load_project any; root="$ROOT" ;;
  esac
  _settings_open "$scope" "$name"
  _settings_rules "$scope" "$op" "$name" "$new"
  _settings_stored "$scope" "$name" || old_set=0
  old="$SETTINGS_STORED"
  if [ "$old_set" = "$new_set" ] && [ "$old" = "$(_settings_form "$scope" "$name" "$new")" ]; then
    _settings_refuse "'$name' has this value already." 64
  fi
  if [ "$name" = team-memory ] && [ "$new" = off ] && [ "$(policy_get "$name")" = off ]; then
    _settings_refuse "'$name' is off already." 64 # never set counts as off, and the terminal says so too
  fi
  if [ "$scope" = owner ]; then
    config_spec "$name" && config_state "$name"
    source="$CFG_SOURCE" now="${CFG_VALUE:-nothing}"
  elif [ "$old_set" = 0 ]; then
    if [ "$name" = layout ]; then now="$(layout_current)"; else now="$(policy_get "$name")"; fi
    source=all
    now="${now:-nothing}"
  fi
  body="$(_settings_body)" || _settings_refuse "'$name' cannot be shown."
  printf '%s\n' "$body" | _touch_py ask || die "Nothing was asked."
}

# _settings_form <scope> <name> <value> — the value as its file holds it
_settings_form() { if [ "$1" = owner ] || [ "$2" = layout ]; then printf '%s\n' "$3"; else policy_stored_form "$2" "$3"; fi; }

# --- answer -------------------------------------------------------------------------------------

# _settings_field <field> — a field of the signed change; "null" fields print nothing
_settings_field() { printf '%s' "$SETTINGS_TAKEN" | "$JQ_BIN" -r --arg f "$1" '.change[$f] // ""'; }
_settings_is_set() { printf '%s' "$SETTINGS_TAKEN" | "$JQ_BIN" -r --arg f "$1" 'if .change[$f] == null then 0 else 1 end'; }

_settings_load_signed() { # loads the project and the team that the signed text names, and no other
  local root team
  root="$(_settings_field root)" team="$(_settings_field team)"
  WOLFMUX_ROOT="$root"
  WOLFMUX_TEAM_ARG="$team"
  if [ -n "$team" ]; then load_project; else load_project any; fi
  [ "$ROOT" = "$root" ] && { [ -z "$team" ] || [ "$TEAM" = "$team" ]; } || _settings_refuse "The project or team is not the one you confirmed."
}

# settings_touch_accept <id> — the signature on stdin. The only way from a touch to a change.
settings_touch_accept() {
  local signature=""
  _settings_no_trace
  _settings_gate "setting touch answer"
  IFS= read -r signature || [ -n "$signature" ] || _settings_refuse "There is no signature."
  SETTINGS_TAKEN="$(printf '%s\n' "$signature" | _touch_py take "$1")" || _settings_refuse "The touch was not accepted."
  SETTINGS_CODE="$(printf '%s' "$SETTINGS_TAKEN" | "$JQ_BIN" -r .code)"
  SETTINGS_NUMBER="$(printf '%s' "$SETTINGS_TAKEN" | "$JQ_BIN" -r .number)"
  case "$(_settings_field op)" in
    set | unset) _settings_accept_one ;;
    preset) _settings_accept_preset ;;
    agent-model) _settings_accept_model ;;
    key-add | key-replace | key-remove) _settings_accept_key ;;
    *) _settings_refuse "This Wolfmux does not know this kind of change." ;;
  esac
}

# _settings_spend — uses the number up and writes the record, just before the change
_settings_spend() { printf '%s\n' "$SETTINGS_TAKEN" | _touch_py spend || _settings_refuse "The touch was not accepted."; }

_settings_accept_one() {
  local op scope root team name old old_set new new_set now source stored_set=1
  op="$(_settings_field op)" scope="$(_settings_field scope)" root="$(_settings_field root)" team="$(_settings_field team)"
  name="$(_settings_field name)" old="$(_settings_field old)" new="$(_settings_field new)"
  old_set="$(_settings_is_set old)" new_set="$(_settings_is_set new)"
  now="$(_settings_field now)" source="$(_settings_field source)"
  case "$scope" in team | project) _settings_load_signed ;; esac
  _settings_open "$scope" "$name"
  _settings_is_signed "$(_settings_body)" || _settings_refuse "The text you saw does not fit the change."
  _settings_lock "$scope" || _settings_refuse "Another change is being written." 75
  _settings_rules "$scope" "$op" "$name" "$new"
  _settings_stored "$scope" "$name" || stored_set=0
  [ "$stored_set" = "$old_set" ] && [ "$SETTINGS_STORED" = "$old" ] ||
    _settings_refuse "'$name' has changed since it was shown. Choose the change again."
  _settings_spend
  if ! _settings_write "$scope" "$op" "$name" "$new" "$old" "$old_set" || ! _settings_holds "$scope" "$name" "$new" "$new_set"; then
    _touch_py note "$SETTINGS_NUMBER" "not made" || true
    _settings_unlock "$scope"
    die "'$name' could not be changed. The touch is used up: choose the change again." 1
  fi
  _settings_unlock "$scope"
  _settings_say_changed "$scope" "$name" "$new" "$new_set"
}

# _settings_holds <scope> <name> <new> <new is set> — read back: does the file hold the signed value?
_settings_holds() {
  local is_set=1 wanted
  wanted="$(_settings_form "$1" "$2" "$3")"
  if [ "$2" = breaker-check ]; then
    if [ "$3" = on ]; then [ -f "$STATE_DIR/breaker-enabled" ] || return 1
    else [ ! -e "$STATE_DIR/breaker-enabled" ] || return 1; fi
  fi
  _settings_stored "$1" "$2" || is_set=0
  if [ "$1" != owner ] && [ -z "$wanted" ]; then [ "$is_set" = 0 ]; return; fi
  [ "$is_set" = "$4" ] && [ "$SETTINGS_STORED" = "$wanted" ]
}

_settings_say_changed() {
  if [ "$1" = owner ]; then
    say "changed: $2 (touch $SETTINGS_CODE)"
    config_spec "$2" && config_state "$2"
    if [ "$CFG_SOURCE" = env ]; then
      say "But the environment sets $2 to '$CFG_VALUE', and that wins over the file wherever it is set."
    else
      say "$(_config_when)"
    fi
    return 0
  fi
  event_log policy "" "$2=$3 via touch $SETTINGS_CODE"
  say "changed: $2 = $3 (touch $SETTINGS_CODE)"
  if [ "$2" = layout ]; then
    SESSION="$(session_name_for_project)"
    layout_apply
  elif ! policy_is_project_key "$2"; then
    policy_when "$2"
    policy_tell_lead "$2" "$3"
  fi
}

# --- the commands -------------------------------------------------------------------------------

cmd_setting() {
  _settings_no_plants
  case "${1:-}" in
    list | teams) # read only, for the Settings window (lib/settings-list.sh)
      declare -F settings_read_command >/dev/null || die_usage "$SETTINGS_USAGE"
      settings_read_command "$@"
      return
      ;;
  esac
  [ "${1:-}" = touch ] || die_usage "$SETTINGS_USAGE"
  shift
  require_tools
  case "${1:-}" in
    ask)
      shift
      _settings_gate "setting touch ask"
      case "${1:-}" in
        preset) shift; _settings_ask_preset "$@" ;;
        agent) shift; _settings_ask_model "$@" ;;
        key) shift; _settings_ask_key "$@" ;;
        *) _settings_ask "$@" ;;
      esac
      ;;
    answer)
      [ "$#" -eq 2 ] || die_usage "$SETTINGS_USAGE"
      settings_touch_accept "$2"
      ;;
    log)
      [ "$#" -eq 1 ] || die_usage "$SETTINGS_USAGE"
      _touch_py log
      ;;
    *) die_usage "$SETTINGS_USAGE" ;;
  esac
}

# cmd_map_touch — the lists of the map, and the key of the Mac app. The app stores the key itself, behind the
# administrator window of macOS: teamctl only reads it (map/touch.py), and one test touch proves that it works.
cmd_map_touch() {
  _settings_no_plants
  case "${1:-}" in list | answer | item | log) _map_touch_lists "$@"; return ;; esac
  [ "$#" -eq 1 ] || die_usage "$MAP_TOUCH_USAGE"
  case "$1" in
    key) _touch_py key || die "The Touch ID key could not be read. The word in your terminal still answers." ;;
    test)
      _settings_gate "map touch test"
      _touch_py test || die "Nothing was asked."
      ;;
    tested)
      _settings_gate "map touch tested"
      _touch_py tested || _settings_refuse "The touch was not accepted."
      ;;
    enroll) die "The key is set up in the Mac app now: Wolfmux Map, Settings, Safety, Touch ID. Nothing was changed." 77 ;;
    *) die_usage "$MAP_TOUCH_USAGE" ;;
  esac
}

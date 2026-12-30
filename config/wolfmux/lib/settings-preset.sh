#!/bin/bash
# settings-preset.sh — one touch for one preset of a team: teamctl setting touch ask preset <delivery|classic>.
# The signed text holds every key with its old and new value. "answer" works the whole text out again
# under the lock: one value that differs, and nothing is written. Used by lib/settings-proof.sh.

# _settings_preset_body <delivery|classic> — prints what is shown and signed. Needs PRESET_PLAN and a loaded team.
_settings_preset_body() {
  local name="$1" key value old before after effect text list="[]" what from="" to="" loosens="" for_whom="team $TEAM of $ROOT"
  if [ "$name" = delivery ]; then what="Turn the delivery loop on"; else what="Turn the delivery loop off"; fi
  text="$what
preset $name

For: $for_whom
"
  while read -r key value <&3; do
    [ -n "$key" ] || continue
    before="not set (what counts now: $(policy_get "$key"))" after="not set (then $(policy_default "$key") counts)"
    if _settings_stored team "$key"; then old=1 before="$SETTINGS_STORED"; else old=0; fi
    [ -z "$value" ] || after="$value"
    settings_row "$key" || return 1
    effect="$SETTINGS_EFFECT"
    text="$text
$key
Before: $before
After: $after
What this allows or changes: $effect
"
    from="$from${from:+; }$key: $before" to="$to${to:+; }$key: $after" loosens="$loosens${loosens:+ }$effect"
    list="$("$JQ_BIN" -cn --argjson list "$list" --arg name "$key" --arg oset "$old" --arg old "$SETTINGS_STORED" --arg new "$value" \
      '$list + [{name: $name, old: (if $oset == "1" then $old else null end), new: (if $new == "" then null else $new end)}]')" || return 1
  done 3<<EOF
$PRESET_PLAN
EOF
  "$JQ_BIN" -cnS --arg root "$ROOT" --arg team "$TEAM" --arg name "$name" --argjson changes "$list" \
    --arg from "$from" --arg to "$to" --arg whom "$for_whom" --arg loosens "$loosens" --arg text "$text" \
    --arg command "cd $(_settings_word "$ROOT") && teamctl policy preset $name --team $TEAM" \
    '{op: "preset", root: $root, team: $team, name: $name, changes: $changes, from: $from, to: $to, for: $whom,
      loosens: $loosens, command: $command, text: $text}'
}

# _settings_preset_same <body> — 0 when every key has its new value already
_settings_preset_same() { printf '%s' "$1" | "$JQ_BIN" -e 'all(.changes[]; .old == .new)' >/dev/null; }

_settings_ask_preset() {
  local body
  [ "$#" -eq 1 ] || die_usage "$SETTINGS_USAGE"
  load_project
  [ -d "$STATE_DIR" ] || _settings_refuse "There is no team '$TEAM' in this project."
  preset_check "$1"
  body="$(_settings_preset_body "$1")" || _settings_refuse "This preset cannot be shown."
  ! _settings_preset_same "$body" || _settings_refuse "The team has the values of this preset already." 64
  printf '%s\n' "$body" | _touch_py ask || die "Nothing was asked."
}

_settings_accept_preset() {
  local name body
  name="$(_settings_field name)"
  _settings_load_signed
  settings_lock || _settings_refuse "Another change is being written." 75
  preset_check "$name"
  body="$(_settings_preset_body "$name")" || _settings_refuse "This preset cannot be shown."
  _settings_is_signed "$body" ||
    _settings_refuse "A value of this preset has changed since it was shown. Choose the change again."
  _settings_spend
  # without the lock's descriptor: a notice to the lead may start something that lives longer
  if ! (preset_write "$name" " via touch $SETTINGS_CODE") 9>&- ||
    ! body="$(_settings_preset_body "$name")" || ! _settings_preset_same "$body"; then
    _touch_py note "$SETTINGS_NUMBER" "not made" || true
    die "The preset could not be set. The touch is used up: choose the change again." 1
  fi
  settings_unlock
  say "changed: preset $name (touch $SETTINGS_CODE)"
}

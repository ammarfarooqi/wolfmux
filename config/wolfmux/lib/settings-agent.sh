#!/bin/bash
# settings-agent.sh — one touch for the model of one agent: teamctl setting touch ask agent <role> <model>
# <next|now>. The signed text holds the agent's own marks (when it was made, its folder), so a touch for one
# agent never reaches another that got its name later. Used by lib/settings-proof.sh.

# _settings_model_body <role> <model> <next|now> — prints what is shown and signed. Needs a loaded team.
_settings_model_body() {
  local role="$1" new="$2" when="$3" old for_whom to loosens command text
  old="$(reg_field "$role" model)"
  for_whom="$role in team $TEAM of $ROOT"
  model_info "$new" || return 1
  command="cd $(_settings_word "$ROOT") && teamctl model $role $(_settings_word "$new") --team $TEAM"
  if [ "$when" = now ]; then
    to="$new, at once if $role is between turns, else from its next start"
    command="$command --now"
  else
    to="$new, from its next start"
  fi
  loosens="$role works on this model. It can use more of your plan."
  [ "$MODEL_BILLING" != metered ] || loosens="$role works on this model. It costs money for each use."
  text="The model of one agent
$role

For: $for_whom
Before: $old
After: $to

What this allows or changes: $loosens"
  "$JQ_BIN" -cnS --arg root "$ROOT" --arg team "$TEAM" --arg role "$role" --arg created "$(reg_field "$role" created_at)" \
    --arg workdir "$(reg_field "$role" workdir)" --arg old "$old" --arg new "$new" --arg when "$when" --arg to "$to" \
    --arg whom "$for_whom" --arg loosens "$loosens" --arg command "$command" --arg text "$text" \
    '{op: "agent-model", root: $root, team: $team, role: $role, created_at: $created, workdir: $workdir, old: $old, new: $new,
      when: $when, from: $old, to: $to, for: $whom, loosens: $loosens, command: $command, text: $text}'
}

# _settings_model_starts <model> — dies when nothing on this Mac starts it: found out before the touch is used
_settings_model_starts() {
  [ -x "$(launcher_path "$1")" ] || _settings_refuse "The program that starts '$1' is missing on this Mac (teamctl doctor says more)."
}

_settings_ask_model() {
  local role model when="${3:-}" routed body
  [ "$#" -eq 3 ] || die_usage "$SETTINGS_USAGE"
  case "$when" in next | now) ;; *) die_usage "$SETTINGS_USAGE" ;; esac
  require_role_arg "$1"
  role="$ROLE_ARG" model="$2"
  load_project
  reg_exists "$role" || _settings_refuse "There is no agent '$role' in team '$TEAM'."
  model_info "$model" || _settings_refuse "'$model' is no model that Wolfmux knows." 64
  require_metered_ok
  _settings_model_starts "$model"
  # A model that the rules allow only with a reason, or not at all: no reason is ever made up here.
  routed="$(agent_route_model "$role" "$model" "")" && [ "$routed" = "$model" ] ||
    _settings_refuse "The rules for the tasks of '$role' ask for a reason for this model. In your own terminal: cd $(_settings_word "$ROOT") && teamctl model $role $(_settings_word "$model") --team $TEAM --why '<your reason>'"
  agent_model "$role"
  agent_adopt_live "$role" "${MT_MODEL_AT:-}" # as every read does: a /model typed into its pane counts
  [ "$(reg_field "$role" model)" != "$model" ] || _settings_refuse "'$role' has this model already." 64
  body="$(_settings_model_body "$role" "$model" "$when")" || _settings_refuse "This change cannot be shown."
  printf '%s\n' "$body" | _touch_py ask || die "Nothing was asked."
}

# _settings_model_proof <record <model>|waits> — called by model_apply. "record" is under the team's lock.
_settings_model_proof() {
  if [ "$1" = waits ]; then
    _touch_py note "$SETTINGS_NUMBER" "recorded, not switched" || true
    return 0
  fi
  _settings_is_signed "$(_settings_model_body "$SETTINGS_ROLE" "$2" "$SETTINGS_WHEN")" ||
    _settings_refuse "'$SETTINGS_ROLE' or its model has changed since it was shown. Choose the change again."
  _settings_model_starts "$2"
  _settings_spend
}

_settings_number_used() { _touch_py log | grep -F "\"number\":\"$SETTINGS_NUMBER\"" >/dev/null; }

_settings_accept_model() {
  local new now=0 rc=0
  SETTINGS_ROLE="$(_settings_field role)" SETTINGS_WHEN="$(_settings_field when)" new="$(_settings_field new)"
  _settings_load_signed
  require_role_arg "$SETTINGS_ROLE"
  reg_exists "$SETTINGS_ROLE" || _settings_refuse "There is no agent '$SETTINGS_ROLE' any more."
  [ "$SETTINGS_WHEN" != now ] || now=1
  # used before: refused here, or the lines below would write "not made" about a change that was made
  ! _settings_number_used || _settings_refuse "The touch was not accepted: it was used before."
  (model_apply "$SETTINGS_ROLE" "$new" "$now" "" _settings_model_proof) || rc=$?
  if [ "$rc" -ne 0 ]; then
    _settings_number_used || exit "$rc" # refused before the change
    if [ "$(reg_field "$SETTINGS_ROLE" model 2>/dev/null)" = "$new" ]; then
      _touch_py note "$SETTINGS_NUMBER" "recorded, not switched" || true
      die "The model is recorded, but '$SETTINGS_ROLE' was not switched. It counts from its next start." 1
    fi
    _touch_py note "$SETTINGS_NUMBER" "not made" || true
    die "The model could not be changed. The touch is used up: choose the change again." 1
  fi
  event_log model "$SETTINGS_ROLE" "$new via touch $SETTINGS_CODE"
  say "changed: the model of $SETTINGS_ROLE = $new (touch $SETTINGS_CODE)"
}

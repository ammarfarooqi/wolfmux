#!/bin/bash
# preset.sh — `teamctl policy preset delivery|classic`: one command that turns the delivery loop of
# releases 1b to 4 on for a team, or off again. Not a policy key: it sets other keys.
#
# Never set here: autonomy (the human's alone), context-budget and worker-rotation (their defaults apply).

# <key> <delivery value> <classic value when the configured default is unusable>
PRESET_TABLE='lead-rotation auto off
reader-model haiku off
task-contract require off
review-gate on off
task-context fresh keep
clocks on off
stop-gate workers off'

# cmd_policy_preset <delivery|classic> — the command: the lead of the team, or you
cmd_policy_preset() {
  case "${1:-}" in
    delivery | classic) ;;
    *) die_usage "usage: teamctl policy preset <delivery|classic>" ;;
  esac
  require_manager policy
  ensure_state_dirs
  preset_apply "$1"
}

# preset_apply <delivery|classic> — no identity check: the caller has made its own. Needs a loaded
# team. All or nothing: every value is checked before the first one is written.
preset_apply() {
  local name="${1:-}" key delivery classic value plan="" skipped="" why rc
  local -a puts=()
  case "$name" in
    delivery | classic) ;;
    *) die_usage "usage: teamctl policy preset <delivery|classic>" ;;
  esac
  if [ "$name" = "delivery" ] && [ "$(store_kind)" != "native" ]; then
    die "policy preset delivery needs the native store, and this project is on Beads. Move it first: teamctl store native. Nothing was changed."
  fi
  while read -r key delivery classic; do
    if [ "$name" = "delivery" ]; then
      value="$delivery"
      policy_valid "$key" "$value" || die "policy preset delivery: '$key $value' is not accepted here. Nothing was changed."
    else
      value="$(policy_default "$key" 2>/dev/null || true)"
      # a typo in the config file must not leave the key on
      policy_valid "$key" "$value" || value="$classic"
      if ! policy_valid "$key" "$value"; then
        skipped="$skipped $key"
        continue
      fi
    fi
    # what `teamctl policy <key> <value>` would refuse is refused here, before anything is written
    if declare -F authority_policy_check >/dev/null 2>&1; then
      rc=0
      why="$( (authority_policy_check "$key" "$value") 2>&1)" || rc=$?
      [ "$rc" -eq 0 ] || die "policy preset $name: '$key $value' is refused: ${why:-no reason given} Nothing was changed." "$rc"
    fi
    plan="$plan$key $value
"
    puts[${#puts[@]}]="policy_${key//-/_}"
    puts[${#puts[@]}]="$value"
  done <<EOF
$PRESET_TABLE
EOF
  # one write: all keys or none
  meta_put "${puts[@]}" || die "policy preset $name: meta.json could not be written (first key: ${puts[0]}). Nothing was changed."
  # fd 3: nothing called in the loop may eat the list from stdin
  while read -r key value <&3; do
    [ -n "$key" ] || continue
    event_log policy "" "$key=$value"
    say "policy: $key = $value"
  done 3<<EOF
$plan
EOF
  for key in $skipped; do
    say "policy: $key skipped (this wolfmux has no such policy)"
  done
  say "reader-model applies to agents started or restarted from now on (teamctl restart <role>)"
  SESSION="$(session_name_for_project)"
  if tm_session_exists "$SESSION" && [ "$(caller_role)" != "$WOLFMUX_LEAD_ROLE" ]; then
    notify_lead policy preset "$name" || true
  fi
}

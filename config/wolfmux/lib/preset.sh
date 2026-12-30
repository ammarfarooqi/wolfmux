#!/bin/bash
# preset.sh — `teamctl policy preset delivery|classic`: one command that turns the delivery loop of
# releases 1b to 4 on for a team, or off again. Not a policy key: it sets other keys.
#
# classic stores "" for every key: policy_get reads that as "use the default", so a later change of
# the configured default reaches the team, as on a team that never set the key.
#
# Never set here: autonomy (the human's alone), context-budget and worker-rotation (their defaults apply).

# <key> <delivery value>
PRESET_TABLE='lead-rotation auto
reader-model haiku
task-contract require
review-gate on
task-context fresh
clocks on
stop-gate workers'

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
# team. All or nothing: every value is checked first, then all are written at once.
preset_apply() {
  preset_check "${1:-}"
  preset_write "$1"
}

# preset_check <delivery|classic> — dies unless every rule of teamctl policy allows every value here.
# Writes nothing. PRESET_PLAN is then one line "<key> <value>" for each key, the value "" for the default.
preset_check() {
  local name="${1:-}" key delivery value why rc
  PRESET_PLAN=""
  case "$name" in
    delivery | classic) ;;
    *) die_usage "usage: teamctl policy preset <delivery|classic>" ;;
  esac
  if [ "$name" = "delivery" ] && [ "$(store_kind)" != "native" ]; then
    die "policy preset delivery needs the native store, and this project is on Beads. Move it first: teamctl store native. Nothing was changed."
  fi
  while read -r key delivery; do
    value=""
    if [ "$name" = "delivery" ]; then
      value="$delivery"
      # what `teamctl policy <key> <value>` would refuse is refused here, before anything is written
      rc=0
      why="$( (policy_rules "$key" "$value") 2>&1 </dev/null)" || rc=$?
      [ "$rc" -ne 64 ] || rc=1 # the value is wrong, not the caller's command line
      [ "$rc" -eq 0 ] || die "policy preset $name: '$key $value' is refused: ${why:-no reason given} Nothing was changed." "$rc"
    fi
    PRESET_PLAN="$PRESET_PLAN$key $value
"
  done <<EOF
$PRESET_TABLE
EOF
}

# preset_write <delivery|classic> [<how>] — writes what preset_check worked out; <how> goes into the event
preset_write() {
  local name="$1" how="${2:-}" key value
  local -a puts=()
  while read -r key value; do
    [ -n "$key" ] || continue
    puts[${#puts[@]}]="policy_${key//-/_}"
    puts[${#puts[@]}]="$value"
  done <<EOF
$PRESET_PLAN
EOF
  # one write: all keys or none
  meta_put "${puts[@]}" || die "policy preset $name: meta.json could not be written (first key: ${puts[0]}). Nothing was changed."
  # fd 3: nothing called in the loop may eat the list from stdin
  while read -r key value <&3; do
    [ -n "$key" ] || continue
    event_log policy "" "$key=$value$how"
    if [ -n "$value" ]; then
      say "policy: $key = $value"
    else
      say "policy: $key = $(policy_get "$key" 2>/dev/null || true) (the default)"
    fi
  done 3<<EOF
$PRESET_PLAN
EOF
  say "reader-model applies to agents started or restarted from now on (teamctl restart <role>)"
  SESSION="$(session_name_for_project)"
  if tm_session_exists "$SESSION" && [ "$(caller_role)" != "$WOLFMUX_LEAD_ROLE" ]; then
    notify_lead policy preset "$name" || true
  fi
}

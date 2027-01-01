# shellcheck shell=bash
# lib/map-hire.sh — what "Add agent" in the Map needs to know about a team. Reads only.
#
#   teamctl --team <team> _map-hire-read     one JSON object; used by the Map server
#
# The act itself is lib/map-act-hire.sh, behind the shared signed act (docs/design/map-act.md).

# The task classes the six briefing templates route by (map/hire_templates.py).
MAP_HIRE_CLASSES="code review mechanical design reading writing"

# Models a person may pick in the Map: teamctl's own list without metered ones, without
# "astra" (only the owner's own routing policy offers it) and without the <model-id> patterns.
_map_hire_models() {
  local key
  # "$@": pinned models a routing list names, such as codex:<id>.
  for key in $WOLFMUX_MODEL_KEYS "$@"; do
    case "$key" in astra | *"<"*) continue ;; esac
    (
      model_info "$key" && [ "$MODEL_BILLING" != metered ] &&
        "$JQ_BIN" -nc --arg key "$key" --arg id "$MODEL_ID" --arg label "$MODEL_LABEL" \
          '{key:$key, id:$id, label:$label}'
    ) 2>/dev/null || true
  done
}

# _map_hire_route <class> — {class, model, reason}; an empty model carries the refusal as reason.
_map_hire_route() {
  local class="$1" out ladder source='the built-in routing list'
  [ "$(policy_get model-routing)" = default ] || source="this project's model-routing list"
  if out="$(routing_choose "$class" "" "" 2>&1)"; then
    ladder="$(_routing_ladder "$class" "$(policy_get model-routing)" | tr '\n' ' ')"
    ladder="${ladder% }"
    "$JQ_BIN" -nc --arg class "$class" --arg model "$(printf '%s\n' "$out" | tail -n 1)" \
      --arg reason "First model on $source for $class work that this Mac can run (${ladder// /, then })." \
      '{class:$class, model:$model, reason:$reason}'
  else
    "$JQ_BIN" -nc --arg class "$class" --arg reason "$(printf '%s' "$out" | tail -n 1 | tr -d '\033')" \
      '{class:$class, model:"", reason:$reason}'
  fi
}

cmd_map_hire_read() {
  [ "$#" -eq 0 ] || return 64
  require_tools
  load_project
  local class route routes="" lead=false pins=""
  if team_lead_running; then lead=true; fi
  for class in $MAP_HIRE_CLASSES; do
    route="$(_map_hire_route "$class")"
    routes="$routes$route"$'\n'
    pins="$pins $(printf '%s' "$route" | "$JQ_BIN" -r 'select(.model | contains(":")) | .model')"
  done
  "$JQ_BIN" -nc \
    --argjson models "$(_map_hire_models $pins | "$JQ_BIN" -sc 'unique_by(.key)')" \
    --argjson routes "$(printf '%s' "$routes" | "$JQ_BIN" -sc .)" \
    --argjson roles "$(reg_list | "$JQ_BIN" -Rsc 'split("\n") | map(select(length > 0))')" \
    --arg permission "$(effective_permissions worker "")" \
    --argjson lead "$lead" \
    '{models:$models, routes:$routes, roles:$roles, permission:$permission, lead_running:$lead}'
}

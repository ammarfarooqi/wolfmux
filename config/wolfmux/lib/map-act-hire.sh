# shellcheck shell=bash
# lib/map-act-hire.sh — the signed act "agent-hire" (docs/design/map-act.md, t1134 H1 to H8).
# map-act.sh loads this file, runs _ask to build what is signed, and _do after the signature.
# _ask reads and changes nothing. _do takes every value from the signed state, never the page.

_map_hire_refuse() {
  printf '%s\n' "$1" >&2
  return 64
}

# The wish: only the known fields, each a short plain text.
_MAP_HIRE_WISH='
  def plain(max): type == "string" and length <= max;
  def line(max): plain(max) and (contains("\n") | not) and (startswith("-") | not);
  type == "object"
  and ((keys - ["role", "model", "about", "briefing", "task"]) == [])
  and (.role | line(32)) and (.model | line(100))
  and (.about | line(120) and test("[^[:space:]]"))
  and (.briefing | plain(4000) and test("[^[:space:]]"))
  and (.task == null or (.task | type == "object" and ((keys - ["title", "text"]) == [])
        and (.title | line(200) and test("[^[:space:]]"))
        and (.text | plain(4000))))'

map_act_agent_hire_ask() {
  local wish="$1" role model base permission route_reason="" routes note
  # Hidden characters: one rule, in map/hire_templates.py, as the briefing editor has it.
  printf '%s' "$wish" | "$JQ_BIN" -e "$_MAP_HIRE_WISH" >/dev/null 2>&1 &&
    printf '%s' "$wish" | /usr/bin/python3 -I -B "$WOLFMUX_HOME/map/hire_templates.py" check >/dev/null 2>&1 ||
    { _map_hire_refuse "Check the form: a role, a model, one line about the job and a briefing of at most 4000 plain characters are needed."; return; }
  role="$(printf '%s' "$wish" | "$JQ_BIN" -r .role)"
  model="$(printf '%s' "$wish" | "$JQ_BIN" -r .model)"
  valid_role "$role" ||
    { _map_hire_refuse "A role uses small letters, digits and hyphens, at most 32."; return; }
  [ "$role" != "$WOLFMUX_LEAD_ROLE" ] && (require_new_role_arg "$role") >/dev/null 2>&1 ||
    { _map_hire_refuse "That role name is reserved."; return; }
  ! reg_exists "$role" ||
    { _map_hire_refuse "An agent called $role is already on record in this team, running or stopped. Choose another name."; return; }
  team_lead_running ||
    { _map_hire_refuse "The team's lead is not running, so no agent can be added."; return; }
  routes="$(for note in $MAP_HIRE_CLASSES; do _map_hire_route "$note"; done)"
  # Word splitting on purpose: model keys hold no blanks.
  _map_hire_models $(printf '%s' "$routes" | "$JQ_BIN" -r 'select(.model | contains(":")) | .model') |
    "$JQ_BIN" -se --arg key "$model" 'any(.[]; .key == $key)' >/dev/null ||
    { _map_hire_refuse "The Map cannot start that model."; return; }
  route_reason="$(printf '%s' "$routes" | "$JQ_BIN" -sr --arg model "$model" '
    [.[] | select(.model == $model) | .class] as $classes
    | if ($classes | length) > 0
      then "It is the routing default for " + ($classes | join(", ")) + " work."
      elif any(.[]; .model != "") then "You chose it; it is not a routing default."
      else "The routing default is not known." end')"
  base="$("$GIT_BIN" -C "$ROOT" symbolic-ref --short -q HEAD || "$GIT_BIN" -C "$ROOT" rev-parse --short=12 --verify -q HEAD)" &&
    [ -n "$base" ] ||
    { _map_hire_refuse "The project's branch is not known, so no agent can be added."; return; }
  (
    model_info "$model" || exit 1
    # The mode depends on the family (a Codex agent cannot relay to the lead). _ask runs with
    # set -e off: a lookup that fails must not sign an empty mode.
    permission="$(effective_permissions worker "$MODEL_FAMILY")" && [ -n "$permission" ] ||
      { _map_hire_refuse "The team's permission mode is not known, so no agent can be added."; exit 64; }
    "$JQ_BIN" -nc --argjson wish "$wish" --arg team "$TEAM" --arg id "$MODEL_ID" \
      --arg label "$MODEL_LABEL" --arg reason "$route_reason" --arg permission "$permission" \
      --arg spawning "$(policy_get worker-spawn)" \
      --arg project "$ROOT" --arg name "${ROOT##*/}" --arg base "$base" '
      $wish as $w
      | (if $permission == "skip" then "It works WITHOUT ASKING for permission (mode skip)."
         else "Permission mode: " + $permission + "." end) as $mode
      | {state: {project: $project, base: $base, team: $team, role: $w.role, model: $w.model, model_id: $id, reason: $reason,
                 permission: $permission, worker_spawn: $spawning, about: $w.about,
                 briefing: $w.briefing, task: ($w.task // null)},
         text: ([
           "Add the agent " + $w.role + " to team " + $team + ".",
           "Project " + $name + ", in " + $project + ".",
           "Model: " + $label + " (" + $id + "). " + $reason,
           $mode,
           "It gets its own worktree and branch. The team lead is told.",
           "Its branch starts from the branch " + $base + ". Worker spawning is " + $spawning + " for this team.",
           "",
           "What it is for (typed by you):", $w.about,
           "",
           "Briefing (from you or your template):", $w.briefing,
           "",
           (if $w.task then "First task (typed by you):\n" + $w.task.title + "\n" + $w.task.text
            else "No first task." end)
         ] | join("\n")),
         typed: ([$w.role, $w.about, $w.briefing] + (if $w.task then [$w.task.title, $w.task.text] else [] end)),
         alone: false}'
  )
}

# Runs one teamctl function as the command line would: with set -e, in a subshell, so its die()
# ends it alone and its lock is freed. The result is in MAP_HIRE_RC; never call it in a
# condition, where bash ignores set -e for everything underneath.
_map_hire_step() {
  set +e
  (
    set -e
    trap 'lock_release' EXIT
    "$@"
  )
  MAP_HIRE_RC=$?
  set -e
}

# Where a request notes what it did: making (folder and branch, written by cmd_spawn before it
# makes them), briefed, told.
_map_hire_mark() {
  [[ "$1" =~ ^[A-Za-z0-9_-]+$ ]] || return 1
  printf '%s\n' "$STATE_DIR/run/map-hire/$1"
}

# _map_hire_left <mark> — what spawn began to make and is still there, in plain words.
_map_hire_left() {
  local folder="" branch=""
  [ -r "$1/making" ] || return 0
  { read -r folder; read -r branch; } <"$1/making"
  [ ! -e "$folder" ] || printf 'the folder %s ' "$folder"
  ! "$GIT_BIN" -C "$ROOT" show-ref --verify -q "refs/heads/$branch" || printf 'the branch %s ' "$branch"
}

# What came of it: done, partly or nothing. Reads only.
map_act_agent_hire_came() {
  local role mark folder=""
  role="$(printf '%s' "$2" | "$JQ_BIN" -r .role)" && mark="$(_map_hire_mark "$3")" || return 1
  # Without the mark spawn never came to making anything for this request.
  [ -r "$mark/making" ] || { echo nothing; return 0; }
  read -r folder <"$mark/making"
  if reg_exists "$role" && [ "$(reg_field "$role" workdir)" = "$folder" ]; then
    if [ "$(agent_state "$role")" = running ] && [ -e "$mark/briefed" ] && [ -e "$mark/told" ]; then
      echo done
    else
      echo partly
    fi
  elif [ -n "$(_map_hire_left "$mark")" ]; then
    echo partly
  else
    echo nothing
  fi
}

map_act_agent_hire_do() {
  local state="$2" role model about briefing title text log mark left
  role="$(printf '%s' "$state" | "$JQ_BIN" -r .role)"
  model="$(printf '%s' "$state" | "$JQ_BIN" -r .model)"
  about="$(printf '%s' "$state" | "$JQ_BIN" -r .about)"
  briefing="$(printf '%s' "$state" | "$JQ_BIN" -r .briefing)"
  title="$(printf '%s' "$state" | "$JQ_BIN" -r '.task.title // ""')"
  text="$(printf '%s' "$state" | "$JQ_BIN" -r '.task.text // ""')"

  log="$(mktemp "${TMPDIR:-/tmp}/wolfmux-map-hire.XXXXXX")" || return 1

  mark="$(_map_hire_mark "$3")" || return 1
  find "$STATE_DIR/run/map-hire" -mindepth 1 -maxdepth 1 -mtime +1 -exec rm -rf {} + 2>/dev/null || true
  mkdir -p "$mark" || return 1

  # cmd_spawn takes the project lock itself; inside it, MAP_HIRE_CHECK makes it compare
  # the team with the signed state once more before the first change (lib/agents.sh).
  lock_release
  MAP_HIRE_CHECK=1 MAP_HIRE_MARK="$mark" _map_hire_step cmd_spawn "$role" "$model" --about "$about" >"$log" 2>&1
  if [ "$MAP_HIRE_RC" != 0 ]; then
    local why
    why="$(awk '/^teamctl:/ { reason = $0 } END { if (reason != "") print reason }' "$log" | tr -d '\033')"
    why="${why:+ $why}"
    rm -f "$log"
    # Something that stays is "partly", not "failed".
    if reg_exists "$role"; then
      printf '%s\n' "$role is on record but was not started properly. Nothing else was sent.$why"
      return 3
    fi
    left="$(_map_hire_left "$mark")"
    if [ -n "$left" ]; then
      printf '%s\n' "No agent runs. Left behind: ${left% }.$why"
      return 3
    fi
    printf 'No agent was started.%s\n' "$why"
    return 1
  fi
  rm -f "$log"
  if [ "$(agent_state "$role")" != running ]; then
    printf '%s\n' "$role was created but does not run. Nothing else was sent."
    return 3
  fi

  if [ -n "$title" ]; then
    _map_hire_step cmd_task "$role" "$title" --body-file - >/dev/null 2>&1 \
      <<<"$briefing"$'\n\n## First task\n'"$text"
    [ "$MAP_HIRE_RC" != 0 ] || : >"$mark/briefed"
    [ "$MAP_HIRE_RC" = 0 ] ||
      { printf '%s\n' "$role is running. No task: it could not be created, and the briefing was not sent."; return 3; }
  else
    _map_hire_step cmd_send "$role" "Your briefing" --body-file - >/dev/null 2>&1 <<<"$briefing"
    [ "$MAP_HIRE_RC" != 0 ] || : >"$mark/briefed"
    [ "$MAP_HIRE_RC" = 0 ] ||
      { printf '%s\n' "$role is running. The briefing could not be sent."; return 3; }
  fi
  _map_hire_step cmd_send "$WOLFMUX_LEAD_ROLE" "Agent added from the Map" \
    "$role ($model) was added to this team by the person, from the Map." >/dev/null 2>&1
  [ "$MAP_HIRE_RC" != 0 ] || : >"$mark/told"
  [ "$MAP_HIRE_RC" = 0 ] ||
    { printf '%s\n' "$role is running. The lead could not be told."; return 3; }
  printf '%s\n' "$role is running."
}

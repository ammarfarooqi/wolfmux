#!/bin/bash
# map-team.sh — found or end one team with one touch in the Mac app.
#
#   teamctl map team options       projects and models that a new team can have, for the form
#   teamctl map team ask found     the wish on stdin: {"project","team","purpose","model"}; prints what the app shows and signs
#   teamctl map team ask end       the wish on stdin: {"project","team","people"}
#   teamctl map team answer <id>   the signature on stdin: checks it and does the act
#   teamctl map team state <id>    what came of a request: done, partly, failed, running, unknown, open, none
#
# The right comes from the signature alone (map/teamact.py). "answer" takes the act, the project, the team and
# every value from the signed body, and checks the signature on entry and again under the team's lock, just
# before the act. No way here passes for "a caller without a role", and `start` and `destroy` are not used: they
# ask for the human's terminal, which an app is not. The refusal of agents is against mistakes, it is no proof.
# A project is named by its folder's name under state/, never by a path.

MAP_TEAM_USAGE="usage: teamctl map team options | ask <found|end> | answer <id> | state <id>"
MAP_TEAM_SETTLE=3 # seconds that a new lead must go on running before the team counts as started
MAP_TEAM_MOST=24

_team_py() { # <verb> [<argument>...]
  local verb="$1"
  shift
  /usr/bin/env -i /usr/bin/python3 -I -B "$WOLFMUX_HOME/map/teamact.py" "$verb" "$WOLFMUX_DATA" "$@"
}

_folder_py() { # <verb> [<argument>...]
  local verb="$1"
  shift
  /usr/bin/env -i /usr/bin/python3 -I -B "$WOLFMUX_HOME/map/teamfolder.py" "$verb" "$WOLFMUX_DATA" "$@"
}

_map_team_no() { die "$1 Nothing was changed." "${2:-77}"; }

cmd_map_team() {
  local verb="${1:-}"
  _settings_no_plants
  _settings_no_trace
  case "$verb:$#" in
    options:1 | ask:2 | answer:2 | state:2) ;;
    *) die_usage "$MAP_TEAM_USAGE" ;;
  esac
  require_tools
  _settings_gate "map team $verb"
  map_git_on
  case "$verb" in
    options) _map_team_options ;;
    ask) _map_team_ask "$2" ;;
    answer) _map_team_answer "$2" ;;
    state) _team_py state "$2" || die "The state of this request could not be read." ;;
  esac
}

# --- what can be chosen ---------------------------------------------------------------------------

# _map_team_models — one key per line: no free ids, and nothing that is billed by use, also when that is switched on
_map_team_models() {
  local key
  for key in $WOLFMUX_MODEL_KEYS; do
    case "$key" in *[!a-z0-9]*) continue ;; esac
    model_info "$key" || continue
    [ "$MODEL_BILLING" = subscription ] && [ -x "$(launcher_path "$key")" ] || continue
    printf '%s\n' "$key"
  done
}

_map_team_options() {
  local projects key rows=""
  projects="$(_team_py projects)" || die "The list of projects could not be read."
  while IFS= read -r key; do
    [ -n "$key" ] || continue
    model_info "$key" || continue
    rows="$rows$("$JQ_BIN" -cn --arg key "$key" --arg name "$MODEL_LABEL" '{key: $key, name: $name}')"
  done <<<"$(_map_team_models)"
  # Only names leave here: the page gets no path.
  printf '%s' "$rows" | "$JQ_BIN" -cs --argjson projects "$projects" --arg default "$(policy_get lead-model)" \
    '{projects: [$projects[] | {id, name: (.root | split("/") | last)}], models: ., default: $default}'
}

# --- the wish and the signed body -----------------------------------------------------------------

_map_team_wish() { printf '%s' "$wish" | "$JQ_BIN" -er --arg f "$1" '.[$f] | strings'; }
_map_team_signed() { printf '%s' "$good" | "$JQ_BIN" -r ".body$1 // \"\""; }

# _map_team_root <project id> — the proven root of a known project
_map_team_root() { _team_py projects | "$JQ_BIN" -er --arg id "$1" '.[] | select(.id == $id) | .root'; }

# _map_team_load <root> <team> — loads exactly this team
_map_team_load() {
  valid_team_name "$2" || _map_team_no "$(team_name_error "$2")" 64
  WOLFMUX_ROOT="$1" WOLFMUX_TEAM_ARG="$2"
  load_project
  [ "$ROOT" = "$1" ] && [ "$TEAM" = "$2" ] || _map_team_no "The project or team is not the one you chose."
  SESSION="$(session_name_for_project)"
}

# _map_team_folder <path> — the repository that a folder from the app's own window belongs to, as JSON; only while
# no project is known. On failure it says why on stderr.
_map_team_folder() {
  local chosen path
  chosen="$(_folder_py picked "$1")" || return 1
  path="$(repo_root_of "$chosen")" || {
    printf 'This folder is in no git repository.\n' >&2
    return 1
  }
  git_in "$path" rev-parse --verify -q 'HEAD^{commit}' >/dev/null || {
    printf 'This project has no commit yet. Make the first one, then try again.\n' >&2
    return 1
  }
  _folder_py top "${HOME:-}" "$chosen" "$path"
}

# _map_team_folder_same — true unless a folder was signed and is not that same one any more
_map_team_folder_same() {
  local signed now
  signed="$(printf '%s' "$good" | "$JQ_BIN" -cS '.body | select(.values.folder) | .values.folder + {root: .root}')" || return 1
  [ -n "$signed" ] || return 0
  now="$(_map_team_folder "$(_map_team_signed .root)" | "$JQ_BIN" -cS .)" && [ "$now" = "$signed" ]
}

_map_team_ask() {
  local wish project root team values folder=null
  case "$1" in found | end) ;; *) die_usage "$MAP_TEAM_USAGE" ;; esac
  wish="$(/usr/bin/head -c 65536)"
  team="$(_map_team_wish team)" || _map_team_no "The request cannot be read." 64
  if [ "$1" = found ] && printf '%s' "$wish" | "$JQ_BIN" -e 'has("folder") and (has("project") | not)' >/dev/null; then
    folder="$(_map_team_wish folder)" || _map_team_no "The request cannot be read." 64
    folder="$(_map_team_folder "$folder" 2>&1)" || _map_team_no "$folder" 64
    root="$(printf '%s' "$folder" | "$JQ_BIN" -er .root)" || _map_team_no "The folder could not be checked." 64
    folder="$(printf '%s' "$folder" | "$JQ_BIN" -c '{device, inode}')"
  else
    project="$(_map_team_wish project)" && printf '%s' "$wish" | "$JQ_BIN" -e 'has("folder") | not' >/dev/null ||
      _map_team_no "The request cannot be read." 64
    root="$(_map_team_root "$project")" || _map_team_no "The Map does not know this project." 64
  fi
  _map_team_load "$root" "$team"
  if [ "$1" = found ]; then
    map_act_server 2>/dev/null || _map_team_no "$MAP_TEAM_NO_SERVER"
    [ ! -e "$STATE_DIR" ] && [ ! -L "$STATE_DIR" ] || _map_team_no "This project already has a team '$TEAM', running or stopped." 64
    _map_team_name_ok
    values="$(_map_team_found_values "$(_map_team_wish model || true)")" || exit 77
    values="$(printf '%s' "$values" | "$JQ_BIN" -c --argjson wish "$wish" --argjson folder "$folder" \
      '. + {purpose: ($wish.purpose | strings)} + (if $folder then {folder: $folder} else {} end)')" && [ -n "$values" ] ||
      _map_team_no "Write one sentence about the team's job." 64
  else
    _map_team_end_ok
    values="$(_map_team_end_values "$(printf '%s' "$wish" | "$JQ_BIN" -c '[(.people // [])[] | strings]')")" ||
      _map_team_no "The team could not be read."
  fi
  printf '%s' "$values" | _team_py "ask-$1" "$ROOT" "$TEAM" || die "Nothing was asked." 77
}

_map_team_answer() {
  local proof good again act out screen rc=0 request="$1" signature=""
  IFS= read -r signature || [ -n "$signature" ] || _map_team_no "There is no signature."
  proof="$(printf '%s\n' "$signature" | _team_py take "$request")" || _map_team_no "The touch was not accepted."
  good="$(printf '%s' "$proof" | _team_py checked)" || _map_team_no "The touch was not accepted."
  act="$(_map_team_signed .act)"
  case "$act" in found | end) ;; *) _map_team_no "This Wolfmux does not know this act." ;; esac
  # The app may quit in the middle. An empty handler, not an ignored signal: agents would inherit that one.
  trap ':' PIPE HUP
  _map_team_load "$(_map_team_signed .root)" "$(_map_team_signed .team)"
  "_map_team_${act}_ready"
  again="$(printf '%s' "$proof" | _team_py begin "$$")" && [ "$again" = "$good" ] || {
    [ "$act" != found ] || _map_team_unclaim || true
    _map_team_no "The touch was not accepted."
  }
  out="$(mktemp "${TMPDIR:-/tmp}/wolfmux-map-team.XXXXXX")" || out=/dev/null
  # What stood on an agent's screen is for the person only, not for the record: it goes to 3.
  screen="$(mktemp "${TMPDIR:-/tmp}/wolfmux-map-team.XXXXXX")" || screen=/dev/null
  # In a subshell: a die in there ends the attempt, and what came of it is still written down.
  # Not with "||": bash would then go on after a step that failed.
  set +e
  (set -e; "_map_team_${act}_do") >"$out" 2>&1 3>"$screen"
  rc=$?
  set -e
  # An undo has given the lock back already, and another teamctl may hold it by now.
  [ "$(/bin/cat "$LOCK_HELD/pid" 2>/dev/null || true)" = "$$" ] || LOCK_HELD=""
  case "$rc" in
    0) /bin/cat "$out" | _team_py finish "$request" "done" ;;
    3) /bin/cat "$out" | _team_py finish "$request" partly ;;
    *) /bin/cat "$out" | _team_py finish "$request" failed ;;
  esac || warn "what came of it could not be written down"
  lock_release
  /bin/cat "$out" "$screen" || true
  [ "$out" = /dev/null ] || /bin/rm -f "$out"
  [ "$screen" = /dev/null ] || /bin/rm -f "$screen"
  [ "$rc" = 0 ] || exit 1
  if [ "$act" = found ]; then
    (tm_set_splash "$SESSION" && layout_apply) >/dev/null 2>&1 || true
  fi
}

# --- founding -------------------------------------------------------------------------------------

# The first tmux server is never started from the app (map_act_server, lib/map-act.sh, says why).
MAP_TEAM_NO_SERVER="Start Wolfmux in a terminal once, then try again."

_map_team_name_ok() {
  [ "$TEAM" != cto ] || _map_team_no "The name 'cto' belongs to the CTO team." 64
  ! human_name_is "$TEAM" || _map_team_no "'$TEAM' is the name of the human, so no team may have it." 64
  _destroy_session_look || _map_team_no "The name cannot be used: $DESTROY_WHY" 64
  [ "$(team_list | wc -l | tr -d ' ')" -lt "$MAP_TEAM_MOST" ] ||
    _map_team_no "This project has $MAP_TEAM_MOST teams already. Delete one first." 64
}

# _map_team_found_values <model key or nothing> — everything of the signed body except the purpose
_map_team_found_values() {
  local key="$1" from="your choice"
  if [ -z "$key" ]; then key="$(policy_get lead-model)" from="the default for new teams"; fi
  _map_team_models | /usr/bin/grep -xF -- "$key" >/dev/null || {
    warn "'$key' is not a model that a team can be started with here. Nothing was changed."
    return 1
  }
  model_info "$key"
  "$JQ_BIN" -cn --arg model "$key" --arg name "$MODEL_LABEL" --arg from "$from" \
    --arg permissions "$(effective_permissions lead "$MODEL_FAMILY")" --arg workers "$(policy_get worker-permissions)" \
    '{model: $model, model_name: $name, model_from: $from, permissions: $permissions, worker_permissions: $workers, spawn: "off"}'
}

# _map_team_found_ready — takes the name for this request: mkdir lets one caller through, whoever it is
_map_team_found_ready() {
  local key now
  map_act_server 2>/dev/null || _map_team_no "$MAP_TEAM_NO_SERVER"
  _map_team_name_ok
  key="$(_map_team_signed .values.model)"
  now="$(_map_team_found_values "$key")" || _map_team_no "The model cannot be used any more."
  # Who chose the model is part of the text, not of what runs.
  [ "$(printf '%s' "$now" | "$JQ_BIN" -cS 'del(.model_from)')" = \
    "$(printf '%s' "$good" | "$JQ_BIN" -cS '.body.values | del(.model_from, .purpose, .folder)')" ] ||
    _map_team_no "The model or the permissions have changed since they were shown. Open it again."
  wt_require_commit "$ROOT"
  _map_team_folder_same 2>/dev/null || _map_team_no "The folder is not the one that was shown, or Wolfmux knows a project by now."
  [ "$(store_kind)" = native ] || _map_team_no "This project keeps its tasks in Beads: start the team in your terminal." 64
  store_native_ensure || _map_team_no "The task store of this project cannot be used."
  /bin/mkdir -p "${STATE_DIR%/*}" && /bin/mkdir "$STATE_DIR" 2>/dev/null ||
    _map_team_no "This project has a team '$TEAM' by now."
  lock_acquire
  # A `teamctl start` of the same name may have come between the folder and the lock.
  [ -z "$(reg_list)" ] || {
    lock_release
    _map_team_no "This project has a team '$TEAM' by now."
  }
  _destroy_session_look || {
    _map_team_unclaim || true
    _map_team_no "The name cannot be used: $DESTROY_WHY"
  }
  _map_team_folder_same 2>/dev/null || {
    _map_team_unclaim || true
    _map_team_no "The folder is not the one that was shown, or Wolfmux knows a project by now."
  }
  (ensure_state_dirs) || {
    _map_team_unclaim || true
    _map_team_no "The team's folder cannot be made."
  }
}

# _map_team_unclaim — gives the name back: only what a founding made, and the folder only when it is empty then.
# The caller holds the lock of the folder that _map_team_found_ready made for this request.
_map_team_unclaim() {
  local part
  [ -n "${STATE_DIR:-}" ] && [ "$STATE_DIR" = "$PROJECT_STATE/teams/$TEAM" ] && [ "$LOCK_HELD" = "$STATE_DIR/.lock" ] || return 1
  for part in agents nudge settings inbox run approvals; do /bin/rm -rf "${STATE_DIR:?}/$part"; done
  for part in meta.json events.jsonl lead-end.json; do /bin/rm -f "${STATE_DIR:?}/$part"; done
  lock_release
  /bin/rmdir "$WORKTREES_DIR" 2>/dev/null || true
  /bin/rmdir "$STATE_DIR" 2>/dev/null
}

# _map_team_undo <why> — a founding that failed halfway: says the reason, and what is left when something is.
# 1: nothing is left. 3: something is, or that is not known. In a subshell, because a step in here may exit too.
_map_team_undo() {
  local rc
  MAP_TEAM_SETTLED=1
  set +e
  (set -e; _map_team_undo_steps "$1")
  rc=$?
  set -e
  case "$rc" in
    0) return 1 ;;
    3) ;;
    *) say "Taking it back stopped halfway. Look for the team '$TEAM' before you try again." ;;
  esac
  return 3
}

_map_team_undo_steps() {
  local live="" left=25
  [ -z "$1" ] || say "$1"
  tmx kill-session -t "=$SESSION" 2>/dev/null || true
  # The record may not know the process yet: the pane that was opened here does.
  while [ -n "$MAP_TEAM_PID" ] && kill -0 "$MAP_TEAM_PID" 2>/dev/null; do
    left=$((left - 1))
    [ "$left" -gt 0 ] || { live="$WOLFMUX_LEAD_ROLE (process $MAP_TEAM_PID)"; break; }
    sleep 0.2
  done
  [ -n "$live" ] || live="$(agents_outlive "$WOLFMUX_LEAD_ROLE")" || live=""
  if [ -n "$live" ] || ! _destroy_session_look; then
    say "The team '$TEAM' is half made: ${live:-$DESTROY_WHY}${live:+ still runs.} Its record is kept."
    return 3
  fi
  [ -z "$MAP_TEAM_MESSAGE" ] || (store_msg_delete "$MAP_TEAM_MESSAGE") || say "The message $MAP_TEAM_MESSAGE to its lead is left."
  _map_team_unclaim || {
    say "Its folder $(short_path "$STATE_DIR") is left."
    return 3
  }
  say "No team was started."
}

# _map_team_found_left <exit code> — the act ended by itself: what ended it has said why, now it is taken back
_map_team_found_left() {
  local rc="$1"
  trap - EXIT
  [ -z "$MAP_TEAM_SETTLED" ] || exit "$rc"
  rc=0
  _map_team_undo "" || rc=$?
  exit "$rc"
}

# Runs in a subshell of its own with errexit on. A step may fail, or exit as reg_set does when a record stays
# locked: whatever ends this before MAP_TEAM_SETTLED is set takes the founding back.
_map_team_found_do() {
  local key branch pane said lead="$WOLFMUX_LEAD_ROLE" left=$((MAP_TEAM_SETTLE * 5))
  MAP_TEAM_SETTLED="" MAP_TEAM_MESSAGE="" MAP_TEAM_PID=""
  trap '_map_team_found_left "$?"' EXIT
  key="$(_map_team_signed .values.model)"
  branch="$(gitr symbolic-ref --short -q HEAD || printf 'detached')"
  new_record "$lead" lead "$key" "$ROOT" "$branch" "$branch" "$(gitr rev-parse HEAD)" 0 operator
  MAP_TEAM_MESSAGE="$(store_msg_create "$WOLFMUX_HUMAN" "$(team_identity "$TEAM" "$lead")" "What team $TEAM is for" "$(_map_team_signed .values.purpose)" "")"
  [ -n "$MAP_TEAM_MESSAGE" ] || {
    _map_team_undo "Your words could not be given to the lead."
    return
  }
  reg_set "$lead" handover "$MAP_TEAM_MESSAGE"
  # team_id is written once and stays until the team is deleted: it tells two teams of one name apart.
  meta_put root "$ROOT" session "$SESSION" lead_model "$key" team "$TEAM" founder operator \
    team_id "$(/usr/bin/uuidgen)" founded_by "$request"
  [ "$(policy_get worker-spawn)" = off ] || policy_set worker-spawn off
  model_info "$key"
  agent_command "$lead"
  # Once more, as near as it can be: the server may have ended since.
  map_act_server 2>/dev/null || {
    _map_team_undo "$MAP_TEAM_NO_SERVER"
    return
  }
  pane="$(tm_new_session "$SESSION" "$ROOT" "${AGENT_CMD[@]}")" && [ -n "$pane" ] || {
    _map_team_undo "tmux could not open a session for the team."
    return
  }
  MAP_TEAM_PID="$(tmx display-message -p -t "$pane" '#{pane_pid}' 2>/dev/null || true)"
  case "$MAP_TEAM_PID" in *[!0-9]*) MAP_TEAM_PID="" ;; esac
  reg_bind_pane "$lead" "$pane"
  (inbox_tag_session "$SESSION") || true
  tm_set_session_root "$SESSION" "$ROOT" && tm_set_session_team "$SESSION" "$TEAM" && tm_tag "$pane" "$lead" "$MODEL_LABEL" || {
    _map_team_undo "The tmux session could not be set up."
    return
  }
  while [ "$left" -gt 0 ]; do
    if ! agent_process_alive "$lead" || [ "$(tm_pane_state "$pane")" != running ]; then
      said="$(tm_capture "$pane" 20 2>/dev/null | tr -d '\000-\010\013-\037\177' | /usr/bin/grep -v '^[[:space:]]*$' | tail -6 || true)"
      [ -z "$said" ] || printf 'The last lines on its screen:\n%s\n' "$said" >&3
      _map_team_undo "The lead stopped right after its start."
      return
    fi
    left=$((left - 1))
    sleep 0.2
  done
  # The team runs from here on: nothing below may take that back, or say that it failed.
  MAP_TEAM_SETTLED=1
  (lead_session_remember "$lead") || true
  (event_log start "$lead" "$key via the Map, touch $(printf '%s' "$good" | "$JQ_BIN" -r .code)") || true
  say "The team '$TEAM' is running."
}

# --- ending ---------------------------------------------------------------------------------------

_map_team_end_ok() {
  [ "$TEAM" != cto ] || _map_team_no "The CTO team is ended in your terminal only." 64
  [ -n "$(reg_list)" ] || _map_team_no "There is no team '$TEAM' in this project." 64
  [ -n "$(_map_team_running)" ] || _map_team_no "No agent of team '$TEAM' runs." 64
}

# _map_team_running — "<role> <pid> <start>" for every role with a live process
_map_team_running() {
  local role one
  for role in $(reg_list); do
    one="$(agent_processes "$role" | head -1)"
    [ -z "$one" ] || printf '%s %s\n' "$role" "$one"
  done
}

# _map_team_end_values <people, a JSON list> — the team as it is now
_map_team_end_values() {
  local role pid started person rows="" busy steward=false
  while read -r role pid started; do
    [ -n "$role" ] || continue
    person=false
    # "tmux cannot be asked" counts as a person.
    ! inbox_human_pane "$role" "$(reg_field "$role" pane_id)" || person=true
    rows="$rows$("$JQ_BIN" -cn --arg role "$role" --arg pid "$pid" --arg started "$started" --argjson person "$person" \
      '{role: $role, pid: $pid, started: $started, person: $person}')"
  done <<<"$(_map_team_running)"
  busy="$(_map_team_busy "$rows")" || busy=null
  [ "$(orphan_steward)" != "$TEAM" ] || steward=true
  printf '%s' "$rows" | "$JQ_BIN" -cs --argjson people "$1" --argjson busy "${busy:-null}" --argjson steward "$steward" \
    --arg id "$(meta_get team_id 2>/dev/null || true)" --arg made "$(reg_field "$WOLFMUX_LEAD_ROLE" created_at 2>/dev/null || true)" \
    '{team_id: $id, created_at: $made, steward: $steward, busy: $busy, people: $people, roles: .}'
}

# _map_team_busy <rows> — how many running workers have a task in progress; 1 when the store cannot say
_map_team_busy() {
  local tasks
  tasks="$(store_tasks_json "" in_progress 2>/dev/null)" && [ -n "$tasks" ] || return 1
  printf '%s' "$1" | "$JQ_BIN" -s --argjson tasks "$tasks" --arg prefix "$(team_identity "$TEAM" "")" --arg lead "$WOLFMUX_LEAD_ROLE" \
    '[$tasks[].assignee] as $with | [.[] | select(.role != $lead) | select(($prefix + .role) as $who | $with | index($who))] | length'
}

# _map_team_end_ready — under the lock: the same team, the same processes, and no person who was not there before
_map_team_end_ready() {
  local now
  ensure_state_dirs
  lock_acquire
  _map_team_end_ok
  now="$(_map_team_end_values '[]')" || _map_team_no "The team could not be read."
  "$JQ_BIN" -en --argjson now "$now" --argjson shown "$(printf '%s' "$good" | "$JQ_BIN" -c .body.values)" '
    def same: {team_id, created_at, roles: [.roles[] | del(.person)] | sort_by(.role)};
    ($now | same) == ($shown | same)
      and ([$now.roles[] | select(.person) | .role] - [$shown.roles[] | select(.person) | .role]) == []' >/dev/null ||
    _map_team_no "The team has changed since it was shown: an agent or a person came or went. Open it again."
}

# _map_team_end_left <exit code> — the act ended by itself: after kill-session that is never "nothing happened"
_map_team_end_left() {
  trap - EXIT
  [ "$MAP_TEAM_SETTLED" = no ] || exit "$1"
  say "The agents were told to stop, but the ending was not finished. Look at the team '$TEAM' before you go on."
  exit 3
}

# Runs in a subshell of its own with errexit on: up to kill-session a step that ends it means that nothing was ended.
_map_team_end_do() {
  local role live count unwritten=""
  MAP_TEAM_SETTLED=""
  trap '_map_team_end_left "$?"' EXIT
  count="$(_map_team_signed '.values.roles | length')"
  [ -n "$(meta_get team_id 2>/dev/null || true)" ] || meta_put team_id "$(/usr/bin/uuidgen)"
  (lead_session_remember "$WOLFMUX_LEAD_ROLE") || true
  (team_end_note destroy) || true
  for role in $(reg_list); do (rotate_worker_start_cancel "$role") || true; done
  MAP_TEAM_SETTLED=no
  tmx kill-session -t "=$SESSION" 2>/dev/null || true
  # Only the processes prove it: tmux may have lost sight of one. Every record stays until all are gone.
  if live="$(agents_outlive)"; then
    say "Still running: $live. Its record is kept. End that process ($(destroy_way_out "$live")), then end the team again."
    MAP_TEAM_SETTLED=1
    return 3
  fi
  if ! _destroy_session_look; then
    say "Not ended for sure: $DESTROY_WHY"
    MAP_TEAM_SETTLED=1
    return 3
  fi
  # The lead's record stays too, unlike after `teamctl destroy`: an ended team is listed as stopped.
  for role in $(reg_list); do
    (set -e; reg_set "$role" pane_id "" pane_pid "" pane_started "" pane_started_utc "" state stopped) || unwritten="$unwritten $role"
  done
  for role in $(reg_list); do
    [ "$(reg_field "$role" kind)" != worker ] || (disk_park_sweep "$role" destroy) >/dev/null 2>&1 || true
  done
  (event_log destroy "" "ended via the Map, touch $(printf '%s' "$good" | "$JQ_BIN" -r .code)") || true
  MAP_TEAM_SETTLED=1
  if [ -n "$unwritten" ]; then
    say "All agents are stopped, but that could not be written down for:$unwritten. All work is still on disk."
    return 3
  fi
  say "The team '$TEAM' is ended. $count agent$([ "$count" = 1 ] || printf s) stopped. All work is still on disk."
}

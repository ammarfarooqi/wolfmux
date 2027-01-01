#!/bin/bash
# policy.sh — one manager, and what everybody else may do.
#
# The lead is the only manager of a team. Workers implement; they never manage,
# approve, stop or (unless you switch it on) spawn other agents.
#
# Team policy, per project:
#   lead-permissions    skip | ask          how the lead's CLI treats permission prompts
#   worker-permissions  skip | lead | ask   skip = none asked · lead = the lead decides
#                                           them (teamctl approvals) · ask = in the pane
#   browser-writes      ask | allow         DEFAULT ask. allow writes an explicit
#                                           permissions.allow rule for mcp__claude-in-chrome__*
#                                           into every agent's settings (lead and workers), so
#                                           a Chrome write resolves before Claude Code's
#                                           auto-mode classifier ever sees it (lib/agents.sh)
#   worker-spawn        off | on            may a worker run `teamctl spawn`?
#   lead-teams          on | off            may this team's lead found further teams (teamctl start
#                                           <model> --team <new>) and hand work over to them?
#   worker-isolation    on | off            refuse a worker's tool calls that reach outside its
#                                           own worktree and branch (lib/guard.sh)
#   disk-guard          refuse | warn | off what `teamctl spawn` does when free disk is under
#                                           disk-min-gb (lib/disk.sh)
#   disk-min-gb         <whole number>      the free space a spawn asks for, in GB (0 = no limit)
#   link-node-modules   off | on            link a new lane's node_modules to the project root's
#                                           copy instead of letting it install its own
#   auto-prune          on | off            DEFAULT on. Sweep a lane's build output the moment the
#                                           lane is parked, instead of waiting for someone to
#                                           remember `teamctl prune` (lib/disk.sh). A single lane is
#                                           protected with `teamctl keep <role>`
#   auto-reclaim        on | off            DEFAULT on. Take a parked lane off the books by itself
#                                           (worktree, branch, record) once its task is closed, its
#                                           content is in main, nothing is uncommitted and no PR is
#                                           open (lib/reclaim.sh). Off: nothing is removed unless
#                                           somebody runs `teamctl reclaim`. `teamctl keep <role>`
#                                           protects a single lane from this too
#   worker-context      full | trim | lean  what of YOUR Claude Code setup a worker's conversation starts
#                                           with. full = all of it (plugins, their skills, agents and
#                                           hooks, your rules). trim = your rules and settings, no
#                                           plugins. lean = the project's own instructions and
#                                           wolfmux's, nothing from ~/.claude. See worker_context_*
#                                           below for what that costs and saves.
#   lead-context        full | trim         DEFAULT full: the lead starts with everything of yours, as before
#                                           v1.25.0. trim = the reductions a trimmed worker gets (the tools a
#                                           pane agent cannot use, the claude.ai connectors, context-exclude),
#                                           except that it keeps AskUserQuestion and your plugins.
#   context-exclude     <glob>...           instruction files (CLAUDE.md, rules) that a trimmed agent does
#                                           not load: workers under trim and lean, the lead under
#                                           lead-context trim. Empty by default: nothing of yours is left
#                                           out unless you name it. Free text, handled apart below.
#   output-offload      on | off            DEFAULT on. A Bash call's long output goes to a log and
#                                           the agent sees a shortened form with the path
#                                           (lib/offload.sh, ADR-0036), lead and workers alike. Off:
#                                           not one hook entry of it is registered.
#   worker-rotation     off | ask | auto    DEFAULT auto. A worker with a task in_progress that ends a
#                                           turn at or past its rotate threshold, or thrashes, gets a
#                                           fresh conversation with a hand-over (lib/rotate.sh,
#                                           ADR-0039). ask: the lead is sent the command. off: told only.
#   lead-rotation       off | auto          DEFAULT off. auto: a Claude lead whose context is over
#                                           context-budget at a turn end gets a fresh conversation
#                                           (lib/rotate.sh). Claude only.
#   context-budget      <whole number>      DEFAULT 150000, at least 60000. The context size, in tokens,
#                                           past which lead-rotation auto swaps the lead's
#                                           conversation. Claude only.
#   reader-model        off | <model>       DEFAULT off. The cheaper Claude model (haiku, sonnet, opus,
#                                           fable, claude:<id>) an agent's reading helpers run on.
#                                           Codex agents get gpt-6-luna when it is set to any model;
#                                           not applied to third-party providers.
#   branch-template     <template>          how this team names its workers' branches, with the
#                                           placeholders {team} {role} {ts} {ticket}. Empty = the
#                                           built-in shape (lib/worktree.sh). The only key whose
#                                           value is free text, so it is handled apart below.
#   human-pane-typing   off | idle          DEFAULT off. May a notice be TYPED into a pane a human
#                                           is watching: the lead's pane while a client is attached
#                                           to the team, and whatever pane an attached client is
#                                           showing? off = never; the notice is filed and the agent
#                                           gets it from its own hooks (lib/inbox.sh). idle = the
#                                           v1.16.1 rule: typed once that pane has been quiet.
#                                           Typing only: under both values the Stop hook says
#                                           nothing in a watched pane (v1.22.1).
#                                           Only you may change it, never an agent: it is about
#                                           your own screen (require_operator).
#   lead-wake           unwatched|off|on    DEFAULT unwatched (v1.23.0, issue #93). May an IDLE
#                                           Claude-family lead wake ITSELF when a notice arrives
#                                           and nobody is using its pane (not focused, no key for
#                                           WOLFMUX_WATCH_QUIET seconds)? unwatched = yes: a waiter
#                                           hook (teamctl _inbox-wake, lib/inbox.sh) hands the
#                                           notices over and the lead takes a turn; nothing is
#                                           typed. off = the v1.22.1 answer: it gets them at its
#                                           next turn end or prompt. on = (t79, issue #104) also
#                                           while you are attached, focused or not: held only while
#                                           a key was pressed in the last WOLFMUX_WAKE_KEY_QUIET
#                                           seconds (30); nothing is ever typed (ADR-0043). A Codex
#                                           lead gets no Wolfmux hooks, and no Codex hook can start
#                                           a turn while it is idle: `on` changes nothing for it. Only you
#                                           may change it, never an agent (require_operator).
#   orphan-steward      <team> | off        DEFAULT off. The one team of this project whose LEAD may
#                                           bring back a team YOU founded while that team's lead is
#                                           not running: restart its lead, stop its agents, nothing
#                                           else (the orphan steward, below). One value for the whole
#                                           project, so it is kept in a file of the project's own
#                                           (project_policy_file), not in one team's meta.json. Only
#                                           you may set it, never an agent (require_operator).
#   lead-model          <model> | default   DEFAULT opus (WOLFMUX_LEAD_MODEL). The model a NEW lead gets from
#                                           `teamctl start` when no model is named. Fable only when asked for:
#                                           `teamctl start fable`, or `teamctl model lead fable` for a running
#                                           team. A team that has a lead keeps that lead's own recorded model.
#                                           For the whole project, kept beside orphan-steward; yours alone.
#   team-memory         <team> | off        DEFAULT off. The one team of this project whose LEAD keeps a
#                                           private memory folder, ~/.wolfmux/memory/<project>/<team>/
#                                           (lib/memory.sh). For the whole project, kept beside
#                                           orphan-steward. Only you may turn it on (require_operator);
#                                           off may also come from that team's own lead. Never read from
#                                           the environment or the config file: no default but off.
#   restore-on-limit    report | <model>    DEFAULT report. What `teamctl restore` does with a lead
#                                           that comes back to a used-up model limit ("You've
#                                           reached your Fable limit"): report = name it at the end
#                                           and change nothing; a model (opus, sonnet, claude:<id>…) =
#                                           restart that lead on it, through `teamctl restart --model`
#                                           (lib/restore.sh)
# Precedence: `teamctl start` flags / `teamctl policy` (stored in this project's
# meta.json) > environment > ~/.config/wolfmux/config > the defaults below.

POLICY_KEYS="mail-front lead-permissions worker-permissions browser-writes worker-spawn worker-isolation worker-context lead-context context-exclude lead-teams disk-guard disk-min-gb link-node-modules auto-prune auto-reclaim branch-template human-pane-typing lead-wake orphan-steward lead-model team-memory restore-on-limit output-offload worker-rotation lead-rotation context-budget reader-model model-routing model-guard task-contract review-gate task-context clocks autonomy stop-gate memory-tidy check-path"
POLICY_KEYS="$POLICY_KEYS ${breaker_policy_keys:-}"

policy_default() {
  case "$1" in
    breaker-*) breaker_policy_default "$1" ;;
    lead-permissions) printf '%s\n' "${WOLFMUX_LEAD_PERMISSIONS:-skip}" ;;
    worker-permissions) printf '%s\n' "${WOLFMUX_WORKER_PERMISSIONS:-skip}" ;;
    browser-writes) printf '%s\n' "${WOLFMUX_BROWSER_WRITES:-ask}" ;;
    worker-spawn) printf '%s\n' "${WOLFMUX_WORKER_SPAWN:-off}" ;;
    worker-isolation) printf '%s\n' "${WOLFMUX_WORKER_ISOLATION:-on}" ;;
    lead-teams) printf '%s\n' "${WOLFMUX_LEAD_TEAMS:-on}" ;;
    disk-guard) printf '%s\n' "${WOLFMUX_DISK_GUARD:-refuse}" ;;
    disk-min-gb) printf '%s\n' "${WOLFMUX_DISK_MIN_GB:-$WOLFMUX_DISK_MIN_GB_DEFAULT}" ;;
    link-node-modules) printf '%s\n' "${WOLFMUX_LINK_NODE_MODULES:-off}" ;;
    auto-prune) printf '%s\n' "${WOLFMUX_AUTO_PRUNE:-on}" ;;
    auto-reclaim) printf '%s\n' "${WOLFMUX_AUTO_RECLAIM:-on}" ;;
    worker-context) printf '%s\n' "${WOLFMUX_WORKER_CONTEXT:-trim}" ;;
    worker-rotation) printf '%s\n' "${WOLFMUX_WORKER_ROTATION:-auto}" ;;
    lead-context) printf '%s\n' "${WOLFMUX_LEAD_CONTEXT:-full}" ;;
    lead-rotation) printf '%s\n' "${WOLFMUX_LEAD_ROTATION:-off}" ;;
    context-budget) printf '%s\n' "${WOLFMUX_CONTEXT_BUDGET:-150000}" ;;
    reader-model) printf '%s\n' "${WOLFMUX_READER_MODEL:-off}" ;;
    model-routing) printf 'default\n' ;;
    model-guard) printf 'refuse\n' ;;
    task-contract) printf '%s\n' "${WOLFMUX_TASK_CONTRACT:-off}" ;;
    review-gate) printf '%s\n' "${WOLFMUX_REVIEW_GATE:-off}" ;;
    task-context) printf '%s\n' "${WOLFMUX_TASK_CONTEXT:-keep}" ;;
    clocks) printf 'off\n' ;;   # no setting: only teamctl policy (lib/authority.sh)
    autonomy) printf 'ask\n' ;; # no setting, and only the human sets it
    stop-gate) printf '%s\n' "${WOLFMUX_STOP_GATE:-off}" ;;
    memory-tidy) printf '%s\n' "${WOLFMUX_MEMORY_TIDY:-off}" ;;
    context-exclude) printf '%s\n' "${WOLFMUX_CONTEXT_EXCLUDE:-}" ;;
    check-path) printf '\n' ;; # t106: no setting, only teamctl policy (never the environment)
    branch-template) printf '%s\n' "${WOLFMUX_BRANCH_TEMPLATE:-}" ;;
    human-pane-typing) printf '%s\n' "${WOLFMUX_HUMAN_PANE_TYPING:-off}" ;;
    lead-wake) printf '%s\n' "${WOLFMUX_LEAD_WAKE:-unwatched}" ;;
    orphan-steward) printf '%s\n' "${WOLFMUX_ORPHAN_STEWARD:-off}" ;;
    mail-front) printf 'off\n' ;;
    lead-model) printf '%s\n' "${WOLFMUX_LEAD_MODEL:-opus}" ;;
    team-memory) printf 'off\n' ;; # no setting: only `teamctl memory enable` turns it on
    restore-on-limit) printf '%s\n' "${WOLFMUX_RESTORE_ON_LIMIT:-report}" ;;
    output-offload) printf '%s\n' "${WOLFMUX_OUTPUT_OFFLOAD:-on}" ;;
    *) return 1 ;;
  esac
}

# restore_on_limit_valid <value> — report, or a model `teamctl start` would take: a fixed key
# (opus, sonnet…) or <prefix>:<model-id> where the key list allows one (claude:<model-id>…)
restore_on_limit_valid() {
  local key
  [ "$1" = "report" ] && return 0
  for key in $WOLFMUX_MODEL_KEYS; do
    case "$key" in
      *":<model-id>")
        case "$1" in "${key%%:*}":?*) valid_provider_model_id "${key%%:*}" "${1#*:}" && return 0 ;; esac
        ;;
      *) [ "$1" = "$key" ] && return 0 ;;
    esac
  done
  return 1
}

policy_valid() { # <key> <value>
  case "$1" in breaker-*) breaker_policy_valid "$@"; return ;; esac
  # The keys that are not a choice out of a fixed set.
  if [ "$1" = "branch-template" ]; then
    branch_template_valid "$2"
    return
  fi
  # A team's name, or off. Whether that team exists is asked where it is set (cmd_policy).
  if [ "$1" = "orphan-steward" ] || [ "$1" = "team-memory" ]; then
    [ "$2" = "off" ] || valid_team_name "$2"
    return
  fi
  # A plain role of this team (not the lead), or off. Whether it is on record is asked where it
  # is set (cmd_policy) and again at every send (mail_address, issue #105).
  if [ "$1" = "mail-front" ]; then
    [ "$2" = "off" ] && return 0
    [ "$2" != "${WOLFMUX_LEAD_ROLE:-lead}" ] && known_role_name "$2"
    return
  fi
  # Any model a lead can be started on (teamctl start <model>), as the resolver reads it. In a subshell: model_info
  # sets the MODEL_* of whoever calls it, and asking whether a value is valid must change nothing.
  if [ "$1" = "lead-model" ]; then
    [ -n "$2" ] && (model_info "$2") >/dev/null 2>&1
    return
  fi
  if [ "$1" = "restore-on-limit" ]; then
    restore_on_limit_valid "$2"
    return
  fi
  if [ "$1" = "context-exclude" ]; then
    context_exclude_valid "$2"
    return
  fi
  if [ "$1" = "check-path" ]; then
    check_path_syntax_ok "$2"
    return
  fi
  # off, or a Claude model of your own plan: the third-party keys and Codex are not offered.
  if [ "$1" = "reader-model" ]; then
    case "$2" in
      off | haiku | sonnet | opus | fable) return 0 ;;
      claude:*) valid_model_id "${2#claude:}" ;;
      *) return 1 ;;
    esac
    return
  fi
  if [ "$1" = "model-routing" ]; then
    [ "$2" = default ] || { declare -F routing_policy_valid >/dev/null && routing_policy_valid "$2"; }
    return
  fi
  case "$1:$2" in
    model-guard:refuse | model-guard:warn | model-guard:off) return 0 ;;
    lead-permissions:skip | lead-permissions:ask) return 0 ;;
    worker-permissions:skip | worker-permissions:lead | worker-permissions:ask) return 0 ;;
    browser-writes:ask | browser-writes:allow) return 0 ;;
    worker-spawn:on | worker-spawn:off) return 0 ;;
    worker-isolation:on | worker-isolation:off) return 0 ;;
    lead-teams:on | lead-teams:off) return 0 ;;
    disk-guard:refuse | disk-guard:warn | disk-guard:off) return 0 ;;
    link-node-modules:on | link-node-modules:off) return 0 ;;
    auto-prune:on | auto-prune:off) return 0 ;;
    auto-reclaim:on | auto-reclaim:off) return 0 ;;
    output-offload:on | output-offload:off) return 0 ;;
    human-pane-typing:off | human-pane-typing:idle) return 0 ;;
    lead-wake:unwatched | lead-wake:off | lead-wake:on) return 0 ;;
    # A number, not a word: whole gigabytes, 0 switches the limit off, and the ceiling is
    # only there so that a slip of the hand cannot refuse every spawn for ever.
    # A leading zero is refused on purpose. `test -le` reads base ten but shell arithmetic
    # reads 08 as octal and aborts, so "disk-min-gb 08" used to break every spawn in the
    # team with a raw bash error, and "010" quietly enforced 8 GB while printing 010.
    disk-min-gb:*)
      case "$2" in "" | *[!${_WM_DIGITS}]* | 0?*) return 1 ;; esac
      [ "$2" -le 10000 ]
      ;;
    worker-context:full | worker-context:trim | worker-context:lean) return 0 ;;
    worker-rotation:off | worker-rotation:ask | worker-rotation:auto) return 0 ;;
    lead-context:full | lead-context:trim) return 0 ;;
    lead-rotation:off | lead-rotation:auto) return 0 ;;
    task-contract:off | task-contract:warn | task-contract:require) return 0 ;;
    review-gate:off | review-gate:on | task-context:keep | task-context:fresh) return 0 ;;
    clocks:off | clocks:on | autonomy:ask | autonomy:proceed) return 0 ;;
    stop-gate:off | stop-gate:workers | stop-gate:all | memory-tidy:off | memory-tidy:daily) return 0 ;;
    # At least 60000, so that a fresh conversation fits. No leading zero, as disk-min-gb; at most
    # 8 digits, so that shell arithmetic can always compare it.
    context-budget:*)
      case "$2" in "" | *[!${_WM_DIGITS}]* | 0*) return 1 ;; esac
      [ "${#2}" -le 8 ] && [ "$2" -ge 60000 ]
      ;;
    *) return 1 ;;
  esac
}

policy_choices() {
  case "$1" in
    breaker-*) breaker_policy_choices "$1" ;;
    lead-permissions) printf 'skip|ask\n' ;;
    worker-permissions) printf 'skip|lead|ask\n' ;;
    browser-writes) printf 'ask|allow\n' ;;
    worker-spawn | worker-isolation | lead-teams | link-node-modules | auto-prune | auto-reclaim | output-offload) printf 'on|off\n' ;;
    worker-context) printf 'full|trim|lean\n' ;;
    worker-rotation) printf 'off|ask|auto\n' ;;
    lead-context) printf 'full|trim\n' ;;
    lead-rotation) printf 'off|auto\n' ;;
    task-contract) printf 'off|warn|require\n' ;;
    review-gate | clocks) printf 'off|on\n' ;;
    task-context) printf 'keep|fresh\n' ;;
    autonomy) printf 'ask|proceed\n' ;;
    stop-gate) printf 'off|workers|all\n' ;;
    memory-tidy) printf 'off|daily\n' ;;
    context-budget) printf 'a whole number of tokens, at least 60000, no leading zero\n' ;;
    reader-model) printf 'off, or a Claude model (haiku, sonnet, opus, fable, claude:<model-id>)\n' ;;
    check-path) printf "absolute folders separated by ':' ('/opt/homebrew/bin'), or the word none\n" ;;
    model-routing) printf '%s\n' "default or 'mechanical=luna,haiku;code=sol,sonnet' (ordered class ladders)" ;;
    model-guard) printf 'refuse|warn|off\n' ;;
    context-exclude) printf "one or more globs of instruction files ('**/rules/pack/zh/**'), or the word none\n" ;;
    disk-guard) printf 'refuse|warn|off\n' ;;
    human-pane-typing) printf 'off|idle\n' ;;
    lead-wake) printf 'unwatched|on|off\n' ;;
    disk-min-gb) printf 'a whole number of GB, no leading zero (0 = no limit)\n' ;;
    branch-template) printf "'<template>' with {team} {role} {ts} {ticket}, or the word default\n" ;;
    orphan-steward | team-memory) printf 'a team of this project, or off\n' ;;
    mail-front) printf 'a role of this team other than the lead, or off\n' ;;
    lead-model) printf 'a model (opus, fable, sonnet, haiku, astra, …), or default\n' ;;
    restore-on-limit) printf 'report, or a model (opus, sonnet, claude:<model-id>, ...)\n' ;;
  esac
}

# The keys that belong to the project, not to a team: orphan-steward and team-memory name a team of the project, and
# lead-model is what a team that does not exist yet starts on, so no team's meta.json can hold it. In a team's
# meta.json it would be read by that team only, and the default team's goes with `teamctl destroy --purge`.
project_policy_file() { printf '%s/policy.json\n' "$PROJECT_STATE"; }

policy_is_project_key() {
  case "$1" in orphan-steward | lead-model | team-memory | model-routing | check-path) return 0 ;; esac
  return 1
}

project_policy_get() { # <field>
  [ -n "${PROJECT_STATE:-}" ] && [ -f "$(project_policy_file)" ] || return 1
  "$JQ_BIN" -r --arg f "$1" '.[$f] // empty' "$(project_policy_file)"
}

project_policy_put() { # <field> <value>
  /bin/mkdir -p "$PROJECT_STATE"
  settings_json_put "$(project_policy_file)" "$1" "$2"
}

# policy_get <key> — never fails; an invalid stored or configured value falls back
# to the safe side (ask / off) instead of silently widening what agents may do.
policy_get() {
  local key="$1" value
  if policy_is_project_key "$key"; then
    value="$(project_policy_get "policy_${key//-/_}" 2>/dev/null || true)"
  else
    value="$(meta_get "policy_${key//-/_}" 2>/dev/null || true)"
  fi
  policy_effective "$key" "$value"
}

# Normalize a known policy from its stored value, with the command's defaults.
policy_effective() {
  local key="$1" value="$2"
  [ -n "$value" ] || value="$(policy_default "$key")"
  case "$key" in
    breaker-*) if breaker_policy_valid "$key" "$value"; then printf '%s\n' "$value"; else breaker_policy_default "$key"; fi; return ;;
  esac
  if [ "$key" = "branch-template" ]; then
    # Empty, or anything unusable, means the built-in shape: a stored template that can no
    # longer be expanded must never stop a spawn.
    if [ -n "$value" ] && branch_template_valid "$value"; then printf '%s\n' "$value"; fi
    return 0
  fi
  if [ "$key" = "check-path" ]; then
    # Empty, or anything that is not a list of absolute folders, means the fixed PATH alone: an
    # unreadable value must never add a folder to what every check runs with.
    if [ -n "$value" ] && check_path_syntax_ok "$value"; then printf '%s\n' "$value"; fi
    return 0
  fi
  if [ "$key" = "context-exclude" ]; then
    # Empty, or anything that is not a list of globs, means nothing is left out: an unreadable
    # value must never take an instruction file of yours away from an agent.
    if [ -n "$value" ] && context_exclude_valid "$value"; then printf '%s\n' "$value"; fi
    return 0
  fi
  if policy_valid "$key" "$value"; then
    printf '%s\n' "$value"
  elif [ "$key" = "worker-spawn" ]; then
    printf 'off\n'
  elif [ "$key" = "worker-isolation" ]; then
    printf 'on\n'
  elif [ "$key" = "lead-teams" ]; then
    printf 'off\n'
  elif [ "$key" = "disk-guard" ]; then
    printf 'refuse\n'
  elif [ "$key" = "disk-min-gb" ]; then
    printf '%s\n' "$WOLFMUX_DISK_MIN_GB_DEFAULT"
  elif [ "$key" = "link-node-modules" ]; then
    printf 'off\n'
  elif [ "$key" = "auto-prune" ]; then
    # The default is on, but a value nobody can read is not permission to delete: the
    # cautious answer for a cleanup is "do not", exactly as it is "ask" for a permission.
    printf 'off\n'
  elif [ "$key" = "auto-reclaim" ]; then
    # The same direction as auto-prune above, and here it is not a matter of taste. The
    # default is on because a finished lane that nobody takes away is the hoarding this knob
    # exists to end. But what it switches on deletes a worktree and a branch — source, not
    # something a build makes again — so a value nobody can read (a typo in the config file,
    # a hand-edited meta.json) must never be read as "yes". Unreadable means off: nothing is
    # removed, every lane says what it is holding, and `teamctl reclaim` still works by hand.
    printf 'off\n'
  elif [ "$key" = "human-pane-typing" ]; then
    # Unreadable means the human's screen stays quiet: a typo must not bring the lines back.
    printf 'off\n'
  elif [ "$key" = "lead-wake" ]; then
    # Unreadable means the default. The wake types nothing into any pane, and off would leave
    # an idle lead deaf to its team again (issue #93): a typo must not bring that back.
    printf 'unwatched\n'
  elif [ "$key" = "orphan-steward" ] || [ "$key" = "team-memory" ]; then
    # Unreadable means nobody but you and a team's founder may act on a team: no steward.
    # And no lead gets a private memory that nobody can say was turned on.
    printf 'off\n'
  elif [ "$key" = "lead-model" ]; then
    # A model nobody can start a lead on (a typo in the config file) is the built-in default, not a refused start.
    printf 'opus\n'
  elif [ "$key" = "model-routing" ] || [ "$key" = "model-guard" ]; then
    policy_default "$key"
  elif [ "$key" = "lead-rotation" ] || [ "$key" = "reader-model" ]; then
    printf 'off\n' # unreadable never swaps a conversation or changes a model
  elif [ "$key" = "task-contract" ] || [ "$key" = "review-gate" ] || [ "$key" = "clocks" ] || [ "$key" = "stop-gate" ] || [ "$key" = "memory-tidy" ]; then
    printf 'off\n' # releases 2 to 5: unreadable is the classic behaviour
  elif [ "$key" = "task-context" ]; then
    printf 'keep\n'
  elif [ "$key" = "context-budget" ]; then
    printf '150000\n'
  elif [ "$key" = "restore-on-limit" ]; then
    # Unreadable means restore changes no lead's model: it reports, as by default.
    printf 'report\n'
  elif [ "$key" = "worker-context" ] || [ "$key" = "lead-context" ]; then
    printf 'full\n' # an unreadable value never takes something of yours away from an agent
  else
    printf 'ask\n'
  fi
}

# policy_value_check <key> <value> — dies unless the value has the form its key takes
policy_value_check() {
  local why
  case "$1:$2" in branch-template:default | context-exclude:none | check-path:none | lead-model:default) return 0 ;; esac
  case "$1" in
    branch-template)
      why="$(branch_template_error "$2")"
      [ -z "$why" ] || die_usage "branch-template '$2': $why"
      ;;
    context-exclude)
      context_exclude_valid "$2" || die_usage "context-exclude must be $(policy_choices context-exclude)"
      ;;
    check-path)
      why="$(check_path_error "$2")"
      [ -z "$why" ] || die_usage "check-path '$2': $why"
      ;;
    *) policy_valid "$1" "$2" || die_usage "$1 must be one of: $(policy_choices "$1")" ;;
  esac
}

# policy_rules <key> <value> — dies unless every rule of teamctl policy allows this value here and now.
# It asks nobody who they are and writes nothing: the terminal and the touch (lib/settings-proof.sh)
# both go through it. Needs a loaded project, and for a team's key a loaded team.
policy_rules() {
  case "$1" in
    breaker-agent-limits)
      policy_value_check "$1" "$2"
      breaker_policy_roles_exist "$2"
      ;;
    orphan-steward) _policy_steward_value_check "$2" ;;
    mail-front)
      policy_valid "$1" "$2" || die_usage "mail-front must be $(policy_choices "$1")"
      [ "$2" = "off" ] || reg_exists "$2" || die_usage "mail-front: '$2' is not a role of team '$TEAM' (roles: $(reg_list | tr '\n' ' '))"
      ;;
    team-memory)
      policy_valid "$1" "$2" || die_usage "team-memory must be $(policy_choices "$1")"
      [ "$2" = "off" ] || memory_enable_check "$2"
      ;;
    lead-model)
      [ "$2" = "default" ] || policy_valid "$1" "$2" || die_usage "lead-model must be $(policy_choices "$1") (known: $WOLFMUX_MODEL_KEYS)"
      ;;
  esac
  # releases 2 and 4: these need the native store
  case "$1:$2" in
    task-contract:warn | task-contract:require | review-gate:on | stop-gate:workers | stop-gate:all)
      [ "$(store_kind)" = native ] ||
        die "teamctl policy $1 $2 needs the native store, and this project is on Beads. Move it first: teamctl store native" 78 ;;
  esac
  if [ "$1" = "stop-gate" ] && declare -F stopgate_policy_check >/dev/null; then stopgate_policy_check "$2"; fi
  policy_value_check "$1" "$2"
  if declare -F authority_policy_rule >/dev/null; then authority_policy_rule "$1" "$2"; fi
}

# policy_stored_form <key> <value> — what the file holds for it. The words that lead back to the built-in
# value are stored as nothing at all; a check-path with every run of / squeezed to one (t106 round 2).
policy_stored_form() {
  case "$1:$2" in
    branch-template:default | context-exclude:none | check-path:none | lead-model:default) ;;
    check-path:*) _check_path_squeeze "$2" ;;
    *) printf '%s\n' "$2" ;;
  esac
}

# policy_stored <key> — the value in the file, not the one in effect; empty when none is set
policy_stored() {
  if policy_is_project_key "$1"; then
    project_policy_get "policy_${1//-/_}" 2>/dev/null || true
  else
    meta_get "policy_${1//-/_}" 2>/dev/null || true
  fi
}

# policy_put <key> <value> — the write alone. The caller has proven the person or the lead, and the rules.
policy_put() {
  local value
  value="$(policy_stored_form "$1" "$2")"
  if policy_is_project_key "$1"; then
    project_policy_put "policy_${1//-/_}" "$value"
  else
    meta_put "policy_${1//-/_}" "$value"
  fi
}

policy_set() { # <key> <value>
  policy_value_check "$1" "$2"
  if [ "$1" = "model-routing" ]; then
    require_operator "policy model-routing" "the model ladders of every team in this project" \
      "teamctl policy model-guard tunes mismatch handling for your own team"
    _policy_operator_confirm "policy model-routing"
  fi
  # release 3: autonomy is the human's alone, and clocks on needs the native store
  if declare -F authority_policy_check >/dev/null; then
    authority_policy_check "$1" "$2"
  elif [ "$1" = autonomy ] || [ "$1" = clocks ]; then
    die "teamctl policy $1 is unavailable" 78
  fi
  policy_put "$1" "$2"
}

# effective_permissions <kind> <family> — the mode an agent is launched with.
# Codex has no permission-request hook, so "lead" degrades to its own prompts.
effective_permissions() {
  local mode
  if [ "$1" = "lead" ]; then
    policy_get lead-permissions
    return 0
  fi
  mode="$(policy_get worker-permissions)"
  if [ "$mode" = "lead" ] && [ "$2" = "codex" ]; then mode="ask"; fi
  printf '%s\n' "$mode"
}

# caller_role — which agent is running this command. The pane it runs in decides;
# TEAM_ROLE is the fallback outside tmux. Empty = you, at your own terminal.
# A cooperative check, not a security boundary: every agent is your macOS user.
#
# The role is what the environment CLAIMS, and caller_resolve checks the claim with the pane
# proof (identity_in_own_pane, lib/common.sh). A claim that fails it is still the role printed
# here, never empty: empty is you, who may do everything, and a background chat that inherited
# the comms lead's environment (2026-10-19) must not become you by failing the proof. Every
# check of who may act (is_operator, is_manager, is_founder, is_steward, and through them
# require_manager and require_operator) refuses such a caller with exit 77 instead
# (caller_require_proven). What only reads state (status, teams, dashboard, diff, capture,
# doctor) asks none of them and keeps working for it. What reads someone's mail or notices
# (mail, show <message>, inbox, wait, _human-inbox) is private since t83: it takes the read gate
# (lib/mailwait.sh), which refuses an unproven claim (77), lets an agent read its own, and lets
# a caller with no role read as the human only when operator_is_human_reader agrees.
caller_role() {
  caller_resolve
  printf '%s\n' "$CALLER_ROLE"
}

# caller_resolve — works out, once per process, who the caller claims to be and whether the claim
# holds. CALLER_ROLE: the claimed role, empty for you. CALLER_TEAM: the claimed team.
# CALLER_NOT_HERE: why the claim does not hold, empty when it does (or when there is no claim).
# Call it in THIS shell before a $(caller_role): a substitution's subshell cannot keep the answer.
caller_resolve() {
  local proven=0 session=""
  [ -z "${CALLER_RESOLVED:-}" ] || return 0
  CALLER_RESOLVED=1 CALLER_ROLE="" CALLER_TEAM="" CALLER_NOT_HERE=""
  # One tmux read and one ps for the pane this process says it runs in, whatever role that is.
  if identity_in_own_pane ""; then proven=1; fi
  CALLER_ROLE="$IDENTITY_PANE_ROLE"
  [ -n "$CALLER_ROLE" ] || CALLER_ROLE="${TEAM_ROLE:-}"
  CALLER_TEAM="$IDENTITY_TEAM"
  [ -n "$CALLER_TEAM" ] || CALLER_TEAM="${WOLFMUX_TEAM:-$WOLFMUX_DEFAULT_TEAM}"
  [ -n "$CALLER_ROLE" ] || return 0 # nobody claims anything: you
  if [ "$proven" -eq 0 ]; then
    CALLER_NOT_HERE="$IDENTITY_WHY"
    return 0
  fi
  # The pane is that agent's, and this process runs in it. It must also be its team's session in
  # this project, as the records name it (not checked before a project is loaded: restore_who).
  if [ -n "${PROJECT_STATE:-}" ]; then
    # release 5 (P3, t39 H7): the CTO team's session counts only in its home or a granted project
    # (a CTO caller outside them is not here; no CTO on the machine: the classic check)
    if [ "$CALLER_TEAM" = cto ] && type cto_caller_session cto_exists >/dev/null 2>&1 && cto_exists; then
      session="$(cto_caller_session)" || session=""
      [ -n "$session" ] || CALLER_NOT_HERE="the CTO team acts only in its home or a granted project"
    else
      session="$(team_paths "$CALLER_TEAM" && session_name_for_project 2>/dev/null)" || session=""
    fi
    if [ -n "$session" ] && [ "$session" != "$IDENTITY_SESSION" ]; then
      CALLER_NOT_HERE="pane $TMUX_PANE is in session $IDENTITY_SESSION, not the team's session $session"
    fi
  fi
  return 0
}

# caller_require_proven — the refusal: exit 77 when this process claims an agent's identity and
# does not run in that agent's pane (a background or inherited chat). Says nothing otherwise.
# One identity-refused line goes to the event log, at most once a minute per role.
caller_require_proven() {
  caller_resolve
  [ -n "$CALLER_NOT_HERE" ] || return 0
  identity_refused_log "$CALLER_ROLE" "teamctl ${TEAMCTL_ARGS:-}: $CALLER_NOT_HERE"
  die "this process claims $(team_identity "$CALLER_TEAM" "$CALLER_ROLE") but does not run in its pane (a background or inherited chat). Run teamctl from the agent's own pane, or from a plain Terminal as yourself. ('teamctl ${TEAMCTL_ARGS:-}' was not run: $CALLER_NOT_HERE)" 77
}

# is_operator — you, at your own terminal, and nobody else: caller_role is empty.
#
# is_manager below says 0 for an empty caller role AND for the lead of the loaded team, which
# is what "may manage this team" means and is right for every command that has one. It cannot
# express "every team on this machine at once", because a lead has no standing outside its own
# team: `teamctl prune --all-teams` would sweep lanes of teams that lead does not manage, and
# is_manager says 0 to it for the team it happens to be standing in. So the operator-only
# commands ask this instead. Same cooperative check as caller_role, not a security boundary.
#
# Like every check of who may act, it refuses a caller that fails the pane proof (exit 77). A
# view that only wants to word a line for you or for an agent asks caller_is_you instead.
is_operator() {
  caller_require_proven
  [ -z "$CALLER_ROLE" ] || return 1
  caller_no_role_proven
}

# is_proven_operator — is_operator, with a checked terminal always asked for, whatever the policies are and
# with or without a CTO: for what one lead keeps private (team memory, its lead's screen).
is_proven_operator() {
  caller_require_proven
  [ -z "$CALLER_ROLE" ] || return 1
  caller_no_role_is_human
}

# _policy_human_proof_on — 0 when a caller with no agent role must also be in a checked terminal
# (t53 #10): the loaded team has turned on a delivery-loop policy (task-contract, review-gate,
# stop-gate, clocks, autonomy proceed), or a CTO exists on this machine. Otherwise "no role is the
# human", as on 1.28.0: existing scripts and tests send as the human with no role.
#
# t58 #4: ANY team of the loaded project counts, not only the loaded one. `--team` takes any name,
# so reading the loaded team alone let `teamctl close t5 -r x --team zz` (a team with nothing on)
# skip the proof that team default asks for. The other teams' stored values are read in one jq
# call over every meta.json; a stored value that is not plainly off counts as on (fail closed).
_policy_human_proof_on() {
  case "$(policy_get task-contract 2>/dev/null)" in "" | off) ;; *) return 0 ;; esac
  [ "$(policy_get review-gate 2>/dev/null)" != on ] || return 0
  case "$(policy_get stop-gate 2>/dev/null)" in "" | off) ;; *) return 0 ;; esac
  [ "$(policy_get clocks 2>/dev/null)" != on ] || return 0
  [ "$(policy_get autonomy 2>/dev/null)" != proceed ] || return 0
  _policy_any_team_loop_on && return 0
  type cto_exists >/dev/null 2>&1 && cto_exists
}

# _policy_any_team_loop_on — 0 when a meta.json of any team of the loaded project stores a delivery
# policy that is on. No project loaded, or no meta.json: 1 (the loaded team's answer stands). A
# meta.json jq cannot read counts as on: it may be a team's policy someone broke on purpose.
_policy_any_team_loop_on() {
  local metas=() f jq="${WM_JQ:-}"
  [ -n "${PROJECT_STATE:-}" ] || return 1
  for f in "$PROJECT_STATE/meta.json" "$PROJECT_STATE"/teams/*/meta.json; do
    [ -f "$f" ] && metas+=("$f")
  done
  [ "${#metas[@]}" -gt 0 ] || return 1
  [ -n "$jq" ] || return 0
  "$jq" -n -e '[inputs] | any(.[];
      ((.policy_task_contract // "off") | tostring | . != "" and . != "off")
      or ((.policy_review_gate // "off") | tostring | . == "on")
      or ((.policy_stop_gate // "off") | tostring | . != "" and . != "off")
      or ((.policy_clocks // "off") | tostring | . == "on")
      or ((.policy_autonomy // "ask") | tostring | . == "proceed"))' "${metas[@]}" >/dev/null 2>&1 && return 0
  # exit 1: every team is off. Anything else (a file jq cannot parse): on
  "$jq" -n '[inputs] | length' "${metas[@]}" >/dev/null 2>&1 && return 1
  return 0
}

# caller_no_role_proven — for a caller with no agent role: 0 when it may act as the human. With
# _policy_human_proof_on, only when caller_no_role_is_human agrees.
caller_no_role_proven() {
  _policy_human_proof_on || return 0
  caller_no_role_is_human
}

# caller_no_role_is_human — for a caller with no agent role: 0 only when operator_is_human agrees (the
# process tree: a worker that deletes TEAM_ROLE and TMUX_PANE still runs under its pane and its agent
# CLI); OPERATOR_WHY says why not. Without lib/operator.sh loaded it fails closed, and only a function
# counts: `type` alone would take a program of that name on PATH. Same user, not a sandbox: this stops
# one command or one variable, not a process that rewrites wolfmux's own files.
caller_no_role_is_human() {
  if [ "$(type -t operator_is_human)" != function ]; then
    OPERATOR_WHY="lib/operator.sh is not loaded, so the human cannot be told apart"
    return 1
  fi
  operator_is_human >/dev/null 2>&1
}

# _policy_touch_guards <command> — 0 when a key for one touch is set up and the app changes this by touch:
# then "no role" alone is not the human for it, whatever the policies say (t900)
_policy_touch_guards() {
  case "$1" in policy | model) ;; *) return 1 ;; esac
  type settings_touch_enrolled >/dev/null 2>&1 && settings_touch_enrolled
}

# _policy_no_role_refuse <command> — dies (77) when the caller has no agent role and fails
# caller_no_role_proven; says nothing otherwise
_policy_no_role_refuse() {
  caller_resolve
  [ -z "$CALLER_ROLE" ] || return 0
  if _policy_touch_guards "$1"; then
    operator_is_human >/dev/null 2>&1 && return 0
  else
    caller_no_role_proven && return 0
  fi
  _policy_no_role_die "$1"
}

# _policy_no_role_die <command> — the refusal (77) of a caller without a role that is not in a checked terminal
_policy_no_role_die() {
  die "'teamctl $1' claims no agent role, so it needs a checked terminal (your own window, outside tmux), and this is not one: ${OPERATOR_WHY:-unknown}. The human runs it from their own terminal window; an agent asks its lead." 77
}

# human_terminal_refusal — the one line start and restore refuse with when caller_no_role_proven said
# no: it needs a checked terminal, why this is not one, what to do now, and which terminals work. TMUX and STY choose the words only,
# never the answer.
human_terminal_refusal() {
  # the reason alone: operator_is_human ends OPERATOR_WHY with operator_terminal_hint, said here in todo
  local why="${OPERATOR_WHY%%; run \'teamctl *}"
  local todo="Open a plain iTerm2 window and run it there"
  if [ -n "${TMUX:-}${STY:-}" ]; then todo="You are inside tmux or screen: open a plain iTerm2 window and run it there"; fi
  printf "'teamctl %s' was not run: without an agent role it needs a checked terminal, and this is not one: %s. %s (works in: %s). An agent asks its lead.\n" \
    "${TEAMCTL_ARGS:-<command>}" "${why:-unknown}" "$todo" "${OPERATOR_TERMINALS_OK:-a login terminal}"
}

# _policy_refuse_in_check <command> — dies (77) inside a check run (t53 #1, #13): WOLFMUX_IN_CHECK,
# or a parent process that carries the check runner's marker (operator_in_check_run), which a
# check cannot drop with env -u
_policy_refuse_in_check() {
  [ -z "${WOLFMUX_IN_CHECK:-}" ] || die "'teamctl $1' does not run inside a check run (WOLFMUX_IN_CHECK is set)" 77
  if type operator_in_check_run >/dev/null 2>&1 && operator_in_check_run; then
    # t58 #7: ps could not be read, or this process not followed up its parents. That is not "a
    # check run", so it gets its own message; and with no delivery policy on in the project and no
    # CTO (checks are part of the delivery loop) it is no reason to refuse at all, as on 1.28.0.
    if [ "${OPERATOR_CHECK_WHY:-runner}" != runner ]; then
      _policy_human_proof_on || return 0
      die "$(operator_check_unsure_text "$1")" 77
    fi
    die "'teamctl $1' does not run inside a check run (one of its parent processes is the check runner)" 77
  fi
  return 0
}

# caller_is_you — 0 when nobody claims an agent's identity: for wording, never for permission
caller_is_you() {
  caller_resolve
  [ -z "$CALLER_ROLE" ]
}

# _policy_operator_checks <what was typed> — 0 when the release 5 operator checks apply: to the cto
# commands and the new human-only key autonomy always (no v1.28 team sets it), to what decides over a
# lead's private memory always, to everything else only while a CTO exists on this machine (a file test).
_policy_operator_checks() {
  case "$1" in "cto "* | "policy autonomy" | "policy model-routing" | "classified model "*) return 0 ;;
    "memory "* | "destroy --purge --memory") return 0 ;; esac
  # Touch enrollment requires terminal proof for policy writes. Memory already requires it above.
  case "$1" in "policy "*)
    if type settings_touch_enrolled >/dev/null 2>&1 && settings_touch_enrolled; then return 0; fi ;;
  esac
  type cto_exists >/dev/null 2>&1 && cto_exists
}

# _policy_operator_confirm <what was typed> — t39 H3: with the checks on, a yes typed on the terminal.
_policy_operator_confirm() {
  _policy_operator_checks "$1" || return 0
  type operator_confirm >/dev/null 2>&1 || return 0
  operator_confirm "teamctl $1" || die "'teamctl $1' was not confirmed; nothing was changed" 77
}

# require_operator <what was typed> <what it would reach> <what to run instead> — the same
# shape of refusal as require_manager, exit 77, naming the command that IS the caller's.
#
# No Beads suggestion here, unlike require_manager: a command that reaches every team is not
# something any lead can grant, so pointing a refused agent at its lead would send it to ask
# the one person who cannot say yes. The owner runs it, from a terminal of their own.
require_operator() {
  # t48, t53 #13: a check run never acts as the owner (its environment, or its parent processes)
  _policy_refuse_in_check "$1"
  _policy_no_role_refuse "$1"
  case "$1" in
    "policy model-routing" | "classified model "*)
      declare -F operator_is_human >/dev/null ||
        die "'teamctl $1' needs a checked terminal, and the check is missing (lib/operator.sh)" 77 ;;
  esac
  # release 5 (security fix 2, t39 H2): decided from the process tree, not TEAM_ROLE. Only once a
  # CTO exists on this machine (and always for what _policy_operator_checks names): without one, as in v1.28.
  if _policy_operator_checks "$1" && [ -z "$(caller_role)" ] && ! caller_no_role_is_human; then
    die "'teamctl $1' is the human's alone, from their own terminal window, and this does not look like one: ${OPERATOR_WHY:-unknown}" 77
  fi
  is_operator && return 0
  die "'teamctl $1' reaches $2, so it is the machine owner's alone to run, from their own terminal. You are '$(team_identity "$(caller_team | sed "s/^\$/$WOLFMUX_DEFAULT_TEAM/")" "$(caller_role)")', and a lead has no standing outside its own team — no lead can grant this one, so there is nobody to ask for it. What is yours: $3" 77
}

# all_teams_dry_scope <command> — t80 #7: who may run `teamctl <command> --all-teams --dry-run`, and
# which projects it shows them. It is not read-only (it queries every project's store, runs git status
# per lane, which rewrites the index, and names other projects' paths and branches), so: never a check
# run, never a worker or an unproven process. You see every project (require_operator, as the deleting
# form asks); a proven lead its own project only (the one its pane belongs to, not its working
# directory); the proven CTO lead the projects granted to it. Sets ALL_TEAMS_KEYS: "*" for every
# project, else the allowed project keys, one per line (empty: none).
all_teams_dry_scope() {
  local what="$1 --all-teams --dry-run" role own
  _policy_refuse_in_check "$what"
  _policy_no_role_refuse "$what"
  role="$(caller_role)"
  if [ -z "$role" ]; then
    require_operator "$what" "every team of every project on this machine" "teamctl $1 --dry-run for your own team"
    ALL_TEAMS_KEYS="*"
    return 0
  fi
  caller_require_proven
  own="$(caller_team)"
  own="${own:-$WOLFMUX_DEFAULT_TEAM}"
  if [ "$role" != "$WOLFMUX_LEAD_ROLE" ]; then
    die "'teamctl $what' is for leads and the human. You are '$(team_identity "$own" "$role")': ask your lead." 77
  fi
  ALL_TEAMS_KEYS=""
  if [ "$own" = cto ] && type cto_caller_in_cto_team cto_registry_intact >/dev/null 2>&1 && cto_caller_in_cto_team; then
    if cto_registry_intact && [ -f "$WOLFMUX_DATA/cto/granted-keys" ]; then
      ALL_TEAMS_KEYS="$(grep -v '^$' "$WOLFMUX_DATA/cto/granted-keys" 2>/dev/null || true)"
    fi
    return 0
  fi
  if [ -z "${IDENTITY_ROOT:-}" ]; then
    die "'teamctl $what': the project of your pane is not known, so there is nothing it may show you. Use teamctl $1 --dry-run for your own team." 77
  fi
  ALL_TEAMS_KEYS="$(project_key "$IDENTITY_ROOT")"
}

# all_teams_in_scope <project key> — 0 when ALL_TEAMS_KEYS (all_teams_dry_scope) lets the sweep show it
all_teams_in_scope() {
  [ "${ALL_TEAMS_KEYS-*}" = "*" ] && return 0 # unset (the deleting form, the human's) or "*": every project; empty: none
  [ -n "${1:-}" ] && printf '%s\n' "$ALL_TEAMS_KEYS" | grep -qxF "$1"
}

# You manage every team. A lead manages its own team and no other.
is_manager() {
  local role team
  caller_require_proven
  role="$(caller_role)"
  [ -n "$role" ] || { caller_no_role_proven; return; }
  [ "$role" = "$WOLFMUX_LEAD_ROLE" ] || return 1
  team="$(caller_team)"
  [ "${team:-$WOLFMUX_DEFAULT_TEAM}" = "${TEAM:-$WOLFMUX_DEFAULT_TEAM}" ]
}

# --- the founder of a team ---------------------------------------------------------------
# A lead that founds a team (teamctl start <model> --team <new>) does not manage it while its own
# lead runs. When that lead is not running (its pane exited or is gone, or there is no session at
# all) nobody would be left to restart, stop or delete the team, so its founder may: restart, stop,
# remove and destroy, and start --continue. Never policy, approve or deny. The founder is the Beads
# identity in the lead's spawned_by ("lead", "review.lead"), written when the team was started.
FOUNDER_COMMANDS="restart stop remove destroy finish model prune reclaim"

# caller_identity: what the calling agent is called in Beads ("lead", "review.backend"); empty for you
caller_identity() {
  local role team
  role="$(caller_role)"
  [ -n "$role" ] || return 1
  team="$(caller_team)"
  team_identity "${team:-$WOLFMUX_DEFAULT_TEAM}" "$role"
}

# team_founder: who started the loaded team: the Beads identity of the lead that founded it, else
# "operator" (you). The lead's record says; meta.json keeps it for when that record is gone
# (a plain `teamctl destroy` deletes the lead's record and keeps the workers').
team_founder() {
  local founder
  founder="$(reg_field "$WOLFMUX_LEAD_ROLE" spawned_by 2>/dev/null || true)"
  [ -n "$founder" ] || founder="$(meta_get founder 2>/dev/null || true)"
  printf '%s\n' "${founder:-operator}"
}

# team_lead_running: is the lead of the loaded team running right now? Asks tmux.
#
# t80 #1: decided from the lead's RECORD, not from the first pane tagged @ai_role lead, which any tmux
# client of the same user can set (security round 3, t58 #1): an agent that tags a dead pane "lead" in
# another team's session must not make that team look orphaned. The lead counts as running when ANY of
# these holds: the process the record names still runs and started when the record says; the pane the
# record names is alive; any pane tagged lead in the team's session is alive. Every doubt reads as
# running, the side on which nobody but the team's own lead may act.
team_lead_running() {
  local session pane p
  pane="$(reg_field "$WOLFMUX_LEAD_ROLE" pane_id 2>/dev/null || true)"
  if agent_process_alive "$WOLFMUX_LEAD_ROLE"; then return 0; fi
  session="$(session_name_for_project)"
  tm_session_exists "$session" || return 1
  if [ -n "$pane" ] && [ "$(tm_pane_state "$pane")" = "running" ]; then return 0; fi
  for p in $(tm_panes_for_role "$session" "$WOLFMUX_LEAD_ROLE"); do
    [ "$(tm_pane_state "$p")" = "running" ] && return 0
  done
  team_lead_process_in_session "$session"
}

# team_lead_process_in_session <session> — t80 review r1 #4: 0 when a live pane of the session runs, as
# itself or below it, a process started as the loaded team's lead: TEAM_ROLE=lead and BEADS_ACTOR=<the
# lead's identity> in its environment (set by agent_launch, and not changeable from outside once it runs).
# Clearing the record's pane fields and retagging the pane hides nothing from this. One ps for the machine;
# reached only when every other sign said "not running". A ps that cannot be read, or that shows no
# environment of any process in the session's live panes (r2 C, below), counts as running.
lead_ps_table() { /bin/ps -axwwE -o pid=,ppid=,command= 2>/dev/null; } # pid ppid command+environment, every process
lead_ps_plain() { /bin/ps -axww -o pid=,ppid=,command= 2>/dev/null; }  # the same without the environments
team_lead_process_in_session() {
  local me pids table
  me="$(team_identity "${TEAM:-$WOLFMUX_DEFAULT_TEAM}" "$WOLFMUX_LEAD_ROLE")"
  pids="$({ tmx list-panes -s -t "=$1" -F '#{pane_pid} #{pane_dead}' 2>/dev/null || true; } | awk '$2 == "0" && $1 ~ /^[0-9]+$/ { print $1 }')"
  [ -n "$pids" ] || return 1
  table="$(lead_ps_table)" && [ -n "$table" ] || return 0
  # t80 r2 C, r3 #1: a ps that gives a table but hides environments (a sandbox) would hide the lead's as
  # well, and "no lead seen" would read as "not running". So it is asked first, of the machine, whether
  # ps shows environments here at all (ps_shows_environments); if not: running.
  ps_shows_environments || return 0
  printf '%s\n' "$table" | awk -v roots="$pids" -v me="$me" -v role="$WOLFMUX_LEAD_ROLE" '
    BEGIN { n = split(roots, r, /[ \n]+/); for (i = 1; i <= n; i++) if (r[i] != "") live[r[i]] = 1 }
    { par[$1] = $2; line = $0 " "
      if (index(line, " TEAM_ROLE=" role " ") && index(line, " BEADS_ACTOR=" me " ")) hit[$1] = 1 }
    function in_pane(p,   q, d) { q = p; for (d = 0; d < 64 && q != "" && q != "0" && q != "1"; d++) { if (q in live) return 1; q = par[q] }; return 0 }
    END {
      for (p in hit) if (in_pane(p)) exit 0
      exit 1
    }'
}

# ps_shows_environments <ps -E table> — t80 r3 #1 #2: 0 when ps shows here the environment of at least one
# process OUTSIDE the caller's own tree (not this shell, its ancestors or its children): a sandbox that
# shows only its own processes, or none, does not count. A process shows its environment when its ps -E
# line is its plain command line (lead_ps_plain) plus more, so a command line that holds " PATH=x" is not
# taken for one. Asked of the machine, not of the team's panes: macOS never shows the environment of a
# system binary (a plain zsh, sleep), and a team whose panes run only those is still read normally.
#
# t80 r4 #1: it takes its own tables, in this order: plain, -E, plain again. A process counts only when
# both plain reads give the same command line (one that changes between the reads, as a script that
# execs itself with an argument fewer or more, is skipped), and what the -E line adds begins with an
# environment entry (" NAME=").
ps_shows_environments() {
  local plain table plain2
  plain="$(lead_ps_plain)" && [ -n "$plain" ] || return 1
  table="$(lead_ps_table)" && [ -n "$table" ] || return 1
  plain2="$(lead_ps_plain)" && [ -n "$plain2" ] || return 1
  { printf '%s\n' "$plain"; printf -- '--wolfmux-ps-2--\n'; printf '%s\n' "$plain2"; printf -- '--wolfmux-ps-E--\n'; printf '%s\n' "$table"; } | awk -v self="$$" '
    $0 == "--wolfmux-ps-2--" { stage = 1; next }
    $0 == "--wolfmux-ps-E--" { stage = 2; next }
    stage == 0 { line = $0; sub(/^[ \t]*[0-9]+[ \t]+[0-9]+[ \t]+/, "", line); plain[$1] = line; par[$1] = $2; next }
    stage == 1 { line = $0; sub(/^[ \t]*[0-9]+[ \t]+[0-9]+[ \t]+/, "", line); if (($1 in plain) && plain[$1] == line) steady[$1] = 1; next }
    { line = $0; sub(/^[ \t]*[0-9]+[ \t]+[0-9]+[ \t]+/, "", line)
      if (!($1 in steady)) next
      n = length(plain[$1])
      if (length(line) > n && substr(line, 1, n) == plain[$1] && substr(line, n + 1) ~ /^ [A-Za-z_][A-Za-z0-9_]*=/) env[$1] = 1 }
    END {
      q = self; for (d = 0; d < 64 && q != "" && q != "0"; d++) { mine[q] = 1; q = par[q] }
      for (x in env) {
        if (x in mine) continue
        own = 0; q = par[x]; for (d = 0; d < 64 && q != "" && q != "0" && q != "1"; d++) { if (q == self) { own = 1; break }; q = par[q] }
        if (!own) exit 0
      }
      exit 1
    }'
}

# team_founder_answers — t80 #6: 0 when the loaded team's founder is running and so answers for the team.
# Fails CLOSED: only these founders can be found not running, and anything else answers (refused):
# operator (you: never "running" here), bare "lead" (the default team's), "<team>.lead" of this
# project, and cto.lead (cto_lead_running). TEAM, STATE_DIR and WORKTREES_DIR are put back, as
# team_list does.
team_founder_answers() {
  local founder ft rc fsess keep_team="${TEAM:-}" keep_state="${STATE_DIR:-}" keep_trees="${WORKTREES_DIR:-}"
  founder="$(team_founder)"
  case "$founder" in
    operator) return 1 ;;
    cto.lead)
      type cto_lead_running >/dev/null 2>&1 || return 0
      cto_lead_running && return 0
      return 1
      ;;
    "$WOLFMUX_LEAD_ROLE") ft="$WOLFMUX_DEFAULT_TEAM" ;;
    *."$WOLFMUX_LEAD_ROLE")
      ft="${founder%."$WOLFMUX_LEAD_ROLE"}"
      valid_team_name "$ft" || return 0
      ;;
    *) return 0 ;;
  esac
  [ -n "${PROJECT_STATE:-}" ] || return 0
  fsess="$(meta_get founder_session 2>/dev/null || true)"
  team_paths "$ft"
  # A founder name carries no project: "<team>.lead" with no such team here may be a lead of another
  # project, running there. No record of that team in this project: it answers (fails closed).
  if [ ! -f "$STATE_DIR/agents/$WOLFMUX_LEAD_ROLE.json" ] && [ ! -f "$STATE_DIR/meta.json" ]; then
    rc=0
  elif [ -n "$fsess" ] && [ "$(session_name_for_project 2>/dev/null)" != "$fsess" ]; then
    # t80 review r1 #6: this project's team of that name is not the one that founded the team (its session
    # differs from the founder's): the founder answers while the session it ran in is alive (fails closed).
    if tm_session_exists "$fsess"; then rc=0; else rc=1; fi
  elif team_lead_running; then rc=0; else rc=1; fi
  TEAM="$keep_team" STATE_DIR="$keep_state" WORKTREES_DIR="$keep_trees"
  return "$rc"
}

# team_unanswered — t80: nobody running answers for the loaded team: its lead is not running, and its
# founder is you or a lead that is not running either. The narrow cleanup powers (prune, reclaim, and the
# CTO's finish) are given on such a team only.
team_unanswered() {
  ! team_lead_running && ! team_founder_answers
}

# team_orphaned: the loaded team exists (records or a session) and has no running lead
team_orphaned() {
  [ -n "$(reg_list 2>/dev/null)" ] || tm_session_exists "$(session_name_for_project)" || return 1
  ! team_lead_running
}

# is_founder: the caller is a lead, and the lead that founded the loaded team
is_founder() {
  local founder
  caller_require_proven
  [ "$(caller_role)" = "$WOLFMUX_LEAD_ROLE" ] || return 1
  founder="$(team_founder)"
  [ "$founder" != "operator" ] && [ "$founder" = "$(caller_identity)" ] || return 1
  founder_session_is_callers
}

# founder_session_is_callers — t80 review r1 #6: no founder session on record (a team founded before it was
# kept, or by the CTO lead): 0. Else 0 only when the caller's team's session here is the one the founder
# ran in: a lead of this project that only shares the founder's team name is not the founder.
founder_session_is_callers() {
  local fsess own
  fsess="$(meta_get founder_session 2>/dev/null || true)"
  [ -n "$fsess" ] || return 0
  own="$(caller_team)"
  [ "$(team_paths "${own:-$WOLFMUX_DEFAULT_TEAM}" && session_name_for_project 2>/dev/null)" = "$fsess" ]
}

# founder_may_act: is_founder, and the loaded team has no running lead to conflict with
founder_may_act() {
  is_founder && ! team_lead_running
}

FOUNDER_HINT="you founded it: once its lead has stopped you may restart, prune, reclaim or destroy it"

# --- the orphan steward ------------------------------------------------------------------
# A team YOU start has no founding lead (team_founder says "operator"), so once its lead is gone no agent may
# bring it back. Policy orphan-steward names one team of the project whose LEAD may do that much for you, on a
# team you founded whose lead is not running: `teamctl restart lead` (also --continue and --resume <id>) and
# `teamctl stop <role>`. Nothing else: not remove, destroy, start, policy, approve, deny or spawn, and nothing
# on a team another lead founded (that is its founder's) or on one whose lead runs (that is its lead's).
# Each act is written to the project's steward.jsonl BEFORE it happens, and not done when that line cannot be
# written; you are told, and the event log names the steward.
STEWARD_HINT="you are the orphan steward: once its lead has stopped you may restart its lead, stop its agents, prune it or reclaim it"

# orphan_steward: the team policy orphan-steward names, empty when it is off
orphan_steward() {
  local team
  team="$(policy_get orphan-steward)"
  [ "$team" = "off" ] || printf '%s\n' "$team"
}

# is_steward: the caller is the lead of the steward team, and the loaded team is another one, founded by you
is_steward() {
  local steward own
  caller_require_proven
  [ "$(caller_role)" = "$WOLFMUX_LEAD_ROLE" ] || return 1
  steward="$(orphan_steward)"
  [ -n "$steward" ] || return 1
  own="$(caller_team)"
  [ "${own:-$WOLFMUX_DEFAULT_TEAM}" = "$steward" ] && [ "${TEAM:-$WOLFMUX_DEFAULT_TEAM}" != "$steward" ] || return 1
  [ "$(team_founder)" = "operator" ]
}

# steward_command <command> <role>: one of the steward's two: restart of the lead, stop of any agent. `teamctl model`
# goes with restart: it chooses what that restart starts the lead on, and its --now IS a restart.
steward_command() {
  case "$1" in
    restart | model) [ "${2:-}" = "$WOLFMUX_LEAD_ROLE" ] ;;
    stop) [ -n "${2:-}" ] ;;
    prune | reclaim) [ -z "${2:-}" ] ;; # t80 #99: the team's lanes, never a lane of a running lead
    *) return 1 ;;
  esac
}

# steward_may_act <command> <role>: is_steward, the command is the steward's, and the loaded team's lead is not running
steward_may_act() {
  steward_command "$1" "${2:-}" && is_steward && ! team_lead_running
}

# acting_still_holds — t80 #3: asked again once the team's lock is held, because the first answer came
# before it (a restart, a rotation or a crash window reads as "not running" for a moment). 0 when the
# caller acts as the team's own manager (nothing to ask again), or when the right it was given still
# holds: for its founder, the team's lead is not running; for the orphan steward and the CTO lead, nobody
# running answers for the team (team_unanswered: neither its lead nor its founder).
acting_still_holds() {
  if [ -n "${FOUNDER_ACTING:-}" ] && [ -z "${CTO_ACTING:-}" ]; then
    ! team_lead_running
    return
  fi
  if [ -n "${STEWARD_ACTING:-}${CTO_ACTING:-}" ]; then
    team_unanswered
    return
  fi
  return 0
}

# acting_recheck <command> — die 77, after releasing the lock, when acting_still_holds says no
acting_recheck() {
  acting_still_holds && return 0
  lock_release 2>/dev/null || true
  die "'teamctl $1' was not done: team '${TEAM:-$WOLFMUX_DEFAULT_TEAM}' has a running lead (or founder) again, and it is theirs. Nothing was touched." 77
}

steward_log_file() { printf '%s/steward.jsonl\n' "$PROJECT_STATE"; }

# steward_begin <command> <role>: the steward is about to act. Who it is goes into STEWARD_ACTING and EVENT_BY,
# and one line into steward.jsonl, once per command (a restart that runs start, or start that runs restart, is
# one act). A line that cannot be written stops the act, as the removal ledger does (lib/reclaim.sh).
steward_begin() {
  local file
  STEWARD_ACTING="$(caller_identity)"
  EVENT_BY="$STEWARD_ACTING"
  [ -z "${STEWARD_RECORDED:-}" ] || return 0
  file="$(steward_log_file)"
  /bin/mkdir -p "$PROJECT_STATE" 2>/dev/null || true
  # The braces are for the redirection: a file that cannot be opened is reported here, in the die below.
  if ! {
    "$JQ_BIN" -cn --arg ts "$(now_iso)" --arg steward "$STEWARD_ACTING" --arg team "${TEAM:-$WOLFMUX_DEFAULT_TEAM}" \
      --arg command "$1" --arg role "${2:-}" '{ts: $ts, steward: $steward, team: $team, command: $command, role: $role}' >>"$file"
  } 2>/dev/null; then
    die "'teamctl $1 ${2:-}' was not done: the steward's record cannot be written ($(short_path "$file")), and an act of the orphan steward that nobody can look up is not made."
  fi
  STEWARD_RECORDED=1
}

# founder_announce <what it did>: set by require_manager / cmd_start when a founder or the orphan steward acts: you
# are told, the way founding a team is told, and the event log says who acted (event_log: by is its identity)
founder_announce() {
  if [ -n "${STEWARD_ACTING:-}" ]; then
    (WOLFMUX_TEAM="$TEAM" notify_deliver "$WOLFMUX_LEAD_MARK $STEWARD_ACTING $1 team '$TEAM', which you founded; its lead was not running." >/dev/null 2>&1) || true
    return 0
  fi
  if [ -n "${CTO_ACTING:-}" ]; then
    (WOLFMUX_TEAM="$TEAM" notify_deliver "$WOLFMUX_LEAD_MARK $CTO_ACTING $1 team '$TEAM' of a granted project; nobody running answered for it (its lead and its founder were not running)." >/dev/null 2>&1) || true
    return 0
  fi
  [ -n "${FOUNDER_ACTING:-}" ] || return 0
  (WOLFMUX_TEAM="$TEAM" notify_deliver "$WOLFMUX_LEAD_MARK $FOUNDER_ACTING $1 team '$TEAM', which it founded (its lead was not running)." >/dev/null 2>&1) || true
}

require_manager() { # <command name> [<role>]
  local hint=""
  # t48, t53 #13: a check run never manages (its environment, or its parent processes)
  _policy_refuse_in_check "$1"
  _policy_no_role_refuse "$1"
  is_manager && return 0
  case " $FOUNDER_COMMANDS " in
    *" $1 "*)
      if is_founder; then
        if ! team_lead_running; then
          FOUNDER_ACTING="$(caller_identity)"
          EVENT_BY="$FOUNDER_ACTING"
          return 0
        fi
        hint="; $FOUNDER_HINT"
      fi
      ;;
  esac
  # release 5 (P4): the CTO team manages the teams of a granted project
  if type cto_may_manage >/dev/null 2>&1 && cto_may_manage "$1" "${2:-}"; then return 0; fi
  if steward_command "$1" "${2:-}" && is_steward; then
    if ! team_lead_running; then
      steward_begin "$1" "${2:-}"
      return 0
    fi
    hint="; $STEWARD_HINT"
  fi
  local lead ask
  lead="$(team_identity "${TEAM:-$WOLFMUX_DEFAULT_TEAM}" "$WOLFMUX_LEAD_ROLE")"
  # t80 (#99, #116): a lead that is not running reads no message, so the refusal never sends anyone to it
  if team_orphaned; then
    die "'teamctl $1' is reserved for the lead of team '${TEAM:-$WOLFMUX_DEFAULT_TEAM}', and that lead is not running, so a message to it would wait unread. You are '$(team_identity "$(caller_team | sed "s/^\$/$WOLFMUX_DEFAULT_TEAM/")" "$(caller_role)")'$hint. May act on it: $(team_may_act_list "$1" "${2:-}"). $(_policy_orphan_ask)" 77
  fi
  if [ "$(store_kind 2>/dev/null || printf native)" = "native" ]; then
    ask="teamctl send $lead \"<what you need>\" \"<why>\""
  else
    ask="bd create \"<what you need>\" -t message -a $lead -d \"<why>\""
  fi
  die "'teamctl $1' is reserved for the lead of team '${TEAM:-$WOLFMUX_DEFAULT_TEAM}'. You are '$(team_identity "$(caller_team | sed "s/^\$/$WOLFMUX_DEFAULT_TEAM/")" "$(caller_role)")'$hint. Ask that lead: $ask" 77
}

# team_orphaned_note: who may act on the loaded team while its lead is not running. "you" is said to you only:
# in an agent's pane it reads as that agent, so an agent is told "the human".
team_orphaned_note() {
  printf 'orphaned: its lead is not running. May act on it: %s.' "$(team_may_act_list)"
}

# team_may_act_list — who may act on the loaded team while its lead is not running, as words for a person
# ("you, release.lead (its founder)"). PURE (t80 #4): it asks no proof, writes nothing and sets nothing,
# so the refusal, teamctl status and teamctl teams may all call it. Wording only: the gates decide.
# With <command> [<arg>] (#118) it names only who may run THAT command: the steward for its own
# commands (steward_command), the founder for FOUNDER_COMMANDS (t96), the CTO team for its own (cto_orphan_command). Without, everyone.
team_may_act_list() {
  local cmd="${1:-}" arg="${2:-}" founder steward note="you"
  caller_is_you || note="the human" # in an agent's pane "you" reads as that agent
  founder="$(team_founder)"
  if [ "$founder" != "operator" ]; then
    # t96: the founder is named only for the commands that are its own (FOUNDER_COMMANDS)
    if [ -z "$cmd" ]; then
      note="$note, $founder (its founder)"
    else
      case " $FOUNDER_COMMANDS " in *" $cmd "*) note="$note, $founder (its founder)" ;; esac
    fi
  else
    steward="$(orphan_steward)"
    if [ -n "$steward" ] && [ "$steward" != "${TEAM:-$WOLFMUX_DEFAULT_TEAM}" ]; then
      if [ -z "$cmd" ] || steward_command "$cmd" "$arg"; then note="$note, $(team_identity "$steward" "$WOLFMUX_LEAD_ROLE") (steward)"; fi
    fi
  fi
  if _policy_cto_granted_here; then
    case "$founder" in
      cto.lead) ;; # named above, as its founder
      *)
        if [ -z "$cmd" ] || { type cto_orphan_command >/dev/null 2>&1 && cto_orphan_command "$founder" "$cmd" "$arg"; }; then
          note="$note, cto.lead (the CTO team)"
        fi
        ;;
    esac
  fi
  printf '%s\n' "$note"
}

# _policy_cto_granted_here — a CTO exists and the loaded project is granted to it (not its home).
# Asks the grant registry only: no pane, no proof.
_policy_cto_granted_here() {
  type cto_exists cto_granted_root cto_is_home >/dev/null 2>&1 || return 1
  cto_exists || return 1
  [ -n "${ROOT:-}" ] || return 1
  ! cto_is_home "$ROOT" && cto_granted_root "$ROOT"
}

# _policy_orphan_ask — what a refused agent does instead of messaging a lead that is not running:
# a worker asks its own lead, a lead tells the CTO team (cto.comms) or, without one, the human.
_policy_orphan_ask() {
  local role team
  role="$(caller_role)"
  team="$(caller_team)"
  team="${team:-$WOLFMUX_DEFAULT_TEAM}"
  if [ "$role" != "$WOLFMUX_LEAD_ROLE" ]; then
    printf 'Ask your own lead: teamctl send %s "<what you need>" "<why>"\n' "$(team_identity "$team" "$WOLFMUX_LEAD_ROLE")"
  elif type cto_exists >/dev/null 2>&1 && cto_exists && [ "$team" != cto ]; then
    printf 'Tell the CTO team: teamctl send cto.comms "<what you need>" "<why>"\n'
  else
    printf 'Tell the human: teamctl send human "<what you need>" "<why>"\n'
  fi
}

policy_summary() {
  printf 'lead: %s · workers: %s · worker spawning: %s · worker isolation: %s · worker context: %s\n' \
    "$(policy_get lead-permissions)" "$(policy_get worker-permissions)" "$(policy_get worker-spawn)" "$(policy_get worker-isolation)" "$(policy_get worker-context)"
}

# --- worker-context: what a worker's conversation starts with ----------------------------
# Measured on the owner's machine (Claude Code 2.1.323, 2026-11-13): a worker's FIRST request was
# 111,000 tokens before it had read its task, more than half of a 200k window, and every later
# request carries it. About 60,000 of that were the listings and session hooks of nine plugins,
# about 30,000 the rules in ~/.claude; the worker used almost none of it. A `claude -p` probe:
# full 85,700 tokens, plugins off 56,500, nothing from ~/.claude 19,000.
#   full  everything, as before v1.24.0
#   trim  (default) your rules and settings stay; every plugin is off for the worker
#   lean  only the project's own instructions (its CLAUDE.md, .claude/) and wolfmux's
# The lead is not trimmed unless you say so (lead-context trim): it is the conversation you talk to.
#
# v1.25.0, measured on Claude Code 2.1.325 (2026-11-16, docs/adr/0037): a trimmed worker still began
# at 81,024 tokens. Three more things it never uses went with every request:
#   - the schemas of tools a pane agent cannot use (WOLFMUX_PANE_UNUSED_TOOLS; Artifact alone is
#     37,000 characters). A bare tool name in permissions.deny takes the tool out of the request.
#   - the claude.ai connectors of your account: they connect after the first request and then add
#     their tool names and instructions (36,879 characters in a two-line task).
#   - instruction files you name with context-exclude (a second-language copy of your rules).
# With all three: 54,289. full keeps every one of them.

# The tools of Claude Code that an agent in a pane has no use for: they publish a page, ask a
# dialog nobody is watching, send feedback, schedule a wake-up or start a second agent system.
# AskUserQuestion is the lead's way to ask you, so a trimmed lead keeps it.
WOLFMUX_PANE_UNUSED_TOOLS="Artifact AskUserQuestion SendFeedback ScheduleWakeup Workflow ReportFindings ListAgents"
CONTEXT_EXCLUDE_MAX=16 # globs in one context-exclude list

# context_exclude_valid <list>: one to CONTEXT_EXCLUDE_MAX globs, separated by spaces, each made
# of the characters a path and a glob need and nothing a shell or JSON would read otherwise.
context_exclude_valid() {
  local glob count=0
  [ -n "$1" ] || return 1
  set -f # the globs are words here, never patterns to expand against this directory
  for glob in $1; do
    count=$((count + 1))
    case "$glob" in
      *[!A-Za-z0-9._/*?~@+-]*) set +f; return 1 ;;
    esac
    if [ "${#glob}" -gt 200 ]; then set +f; return 1; fi
  done
  set +f
  [ "$count" -ge 1 ] && [ "$count" -le "$CONTEXT_EXCLUDE_MAX" ]
}

# t106: check-path — folders searched AFTER the fixed PATH of every contract check of the project
# (lib/checks.sh, CHECKS_PATH). After, not in front: a tool a worker installs there (npm i -g, brew
# install) can never shadow git, grep, sh or make, only add names the system does not have (node,
# npm, pnpm). Stored in the project's policy.json; a lead sets it, the human is told, the default is
# none (the fixed PATH alone). Never read from the environment or a config file: a variable an
# agent can set must not decide what runs in a verify.
CHECK_PATH_MAX=16 # folders in one check-path list

# check_path_syntax_ok <list>: 1 to CHECK_PATH_MAX absolute folders separated by ':', none empty,
# none '.' or '..' (as a whole or as a part), no control byte (newline, tab...), no '~' at the
# start of a part. Whether the folders exist and who may write to them: check_path_error.
check_path_syntax_ok() {
  local v="$1" part count=0 rest
  [ -n "$v" ] && [ "${#v}" -le 4096 ] || return 1
  case "$v" in *[[:cntrl:]]*) return 1 ;; :* | *: | *::*) return 1 ;; esac
  check_path_ascii_ok "$v" || return 1
  rest="$v:"
  while [ -n "$rest" ]; do
    part="${rest%%:*}"
    rest="${rest#*:}"
    count=$((count + 1))
    case "$part" in
      /*) ;;
      *) return 1 ;;
    esac
    case "/$part/" in */./* | */../*) return 1 ;; esac
  done
  [ "$count" -ge 1 ] && [ "$count" -le "$CHECK_PATH_MAX" ]
}

# check_path_ascii_ok <text>: 0 when every byte is printable ASCII (space to ~). t106 round 2: macOS
# treats two spellings of an accented letter as one folder and pwd -P does not, so a compare could
# miss; such a path is refused instead.
check_path_ascii_ok() {
  local LC_ALL=C bad='*[! -~]*'
  # shellcheck disable=SC2254
  case "$1" in $bad) return 1 ;; esac
  return 0
}

# _check_path_sq <path>: sets _CP_SQ to <path> with every run of / squeezed to one (bash keeps a
# leading // in pwd -P: cd -P //tmp; pwd -P prints //private/tmp). No subshell: called per compare.
_check_path_sq() {
  local d='//' s='/'
  _CP_SQ="$1"
  while :; do
    case "$_CP_SQ" in *//*) _CP_SQ="${_CP_SQ//$d/$s}" ;; *) break ;; esac
  done
}

# _check_path_squeeze <path-or-list>: prints it with every run of / squeezed to one
_check_path_squeeze() {
  _check_path_sq "$1"
  printf '%s\n' "$_CP_SQ"
}

# _check_path_inside <path> <root>: 0 when <path> is <root> or below it, without regard to letter
# case, as the disk is (macOS folder names ignore case; lib/guard.sh compares the same way)
_check_path_inside() {
  local p r rc=1 had=0
  _check_path_sq "$1"
  p="${_CP_SQ%/}"
  _check_path_sq "$2"
  r="${_CP_SQ%/}"
  [ -n "$r" ] || return 1
  shopt -q nocasematch && had=1
  shopt -s nocasematch
  case "$p" in "$r" | "$r"/*) rc=0 ;; esac
  [ "$had" = 1 ] || shopt -u nocasematch
  return "$rc"
}

# _check_path_same <a> <b>: the same path, without regard to letter case
_check_path_same() {
  local rc=1 had=0 a b
  [ -n "$2" ] || return 1
  _check_path_sq "$1"
  a="${_CP_SQ%/}"
  _check_path_sq "$2"
  b="${_CP_SQ%/}"
  shopt -q nocasematch && had=1
  shopt -s nocasematch
  case "$a" in "$b") rc=0 ;; esac
  [ "$had" = 1 ] || shopt -u nocasematch
  return "$rc"
}

# _check_path_both <path>...: each absolute path as given, and with its symlinks resolved
_check_path_both() {
  local r
  for r in "$@"; do
    case "$r" in /?*) ;; *) continue ;; esac
    printf '%s\n' "$r"
    [ -d "$r" ] && (cd -P -- "$r" 2>/dev/null && pwd -P)
  done
  return 0
}

# _check_path_writable_roots: one folder per line that a worker could write to (so a planted tool
# there would run in every check): the project's tree, every git worktree of it, Wolfmux's data
# folder (all worktrees of all projects live there), ~/.wolfmux, the repository and worktree of
# every agent on record in this project, and the folders the worktree guard lets a worker write
# that are not temporary (WORKER_WRITE_ROOTS in lib/common.sh: ~/.claude).
_check_path_writable_roots() {
  local r f repos
  repos="${ROOT:-}"
  for f in "${PROJECT_STATE:-/nonexistent}"/agents/*.json "${PROJECT_STATE:-/nonexistent}"/teams/*/agents/*.json; do
    [ -f "$f" ] || continue
    repos="$repos
$("$JQ_BIN" -r '(.repo // empty), (.workdir // empty), (.worktree // empty)' "$f" 2>/dev/null)"
  done
  {
    printf '%s\n' "$repos" "${WOLFMUX_DATA:-}" "${HOME:+$HOME/.wolfmux}"
    for r in "${WORKER_WRITE_ROOTS[@]}"; do _check_path_temp_word "$r" || printf '%s\n' "$r"; done
    while IFS= read -r r; do
      [ -n "$r" ] && [ -d "$r" ] || continue
      "$GIT_BIN" -C "$r" worktree list --porcelain 2>/dev/null | /usr/bin/sed -n 's/^worktree //p'
    done <<<"$repos"
  } | while IFS= read -r r; do _check_path_both "$r"; done
}

# _check_path_temp_word <path>: 0 for a temporary folder of the system (/tmp, /var/folders)
_check_path_temp_word() {
  case "$1" in /tmp | /tmp/* | /private/tmp | /private/tmp/* | /var/folders | /var/folders/* | /private/var/folders | /private/var/folders/*) return 0 ;; esac
  return 1
}

# _check_path_temp_roots: the temporary folders any agent may write: those of WORKER_WRITE_ROOTS
# (lib/common.sh, what the guard lets a worker write) and TMPDIR, as given and resolved
_check_path_temp_roots() {
  local r
  for r in "${WORKER_WRITE_ROOTS[@]}"; do _check_path_temp_word "$r" && _check_path_both "$r"; done
  _check_path_both "${TMPDIR:-}"
}

# _check_path_seam — the test seam: prints WOLFMUX_CHECK_PATH_TEST_ROOT (resolved) when it may lift
# the temporary-folder refusal, for folders below it only. That is when the root is itself inside a
# temporary folder AND the Wolfmux data folder in use (WOLFMUX_DATA) is inside it: a suite's own
# throwaway store. Production's store is ~/.wolfmux, never below /tmp, so it never applies there;
# a worker that sets both variables reaches only a store of its own that no task of yours is in,
# and a check gets neither (its environment is built from nothing). Nothing else is lifted.
_check_path_seam() {
  local s="${WOLFMUX_CHECK_PATH_TEST_ROOT:-}" sr d r
  case "$s" in /?*) ;; *) return 1 ;; esac
  [ -d "$s" ] && [ -d "${WOLFMUX_DATA:-}" ] || return 1
  sr="$(cd -P -- "$s" 2>/dev/null && pwd -P)" || return 1
  d="$(cd -P -- "$WOLFMUX_DATA" 2>/dev/null && pwd -P)" || return 1
  _check_path_inside "$d" "$sr" || return 1
  while IFS= read -r r; do
    if _check_path_inside "$sr" "$r"; then
      printf '%s\n' "$sr"
      return 0
    fi
  done <<<"$(_check_path_temp_roots)"
  return 1
}

# check_path_tell_human <old> <new>: a lead set or cleared check-path, so the human gets one message
# (old value, new value, who, which team), by the normal route: through the CTO when this project
# is granted to it (cto_escalate), else into this project's store, addressed to the human. Nothing
# when the value did not change, or when the human set it from their own terminal.
check_path_tell_human() {
  local old="${1:-none}" new="${2:-none}" who subject body rc=2
  [ "$old" != "$new" ] || return 0
  who="$(caller_identity 2>/dev/null)" || return 0
  [ -n "$who" ] || return 0
  subject="check-path changed by $who (team ${TEAM:-$WOLFMUX_DEFAULT_TEAM})"
  body="$who of team ${TEAM:-$WOLFMUX_DEFAULT_TEAM} changed the project policy check-path.
old: $old
new: $new
These folders are searched after the fixed PATH of every contract check of the project.
Undo: teamctl policy check-path $([ "$old" = none ] && echo none || printf '%s' "$old")"
  if declare -F cto_escalate >/dev/null 2>&1; then
    cto_escalate "$who" "$subject" "$body" >/dev/null 2>&1 && rc=0 || rc=$?
  fi
  [ "$rc" = 0 ] && return 0
  if store_msg_create "$who" "${WOLFMUX_HUMAN:-human}" "$subject" "$body" >/dev/null 2>&1; then
    return 0
  fi
  warn "check-path was changed, but the message to the human could not be written: tell them (old: $old, new: $new)"
}

# check_path_error <list>: empty when <list> may be set as check-path; otherwise why not, in one line.
# Every comparison ignores letter case, and is made with the folder as given and resolved.
check_path_error() {
  local v="$1" rest part real root roots temps seam h why
  # a control byte (newline, tab) gets the syntax message below; other non-ASCII bytes this one
  if ! check_path_ascii_ok "${v//[[:cntrl:]]/}"; then
    printf "may hold plain ASCII characters only (letters a-z and A-Z, digits, punctuation): an accented or other non-ASCII letter can name one folder in two spellings\n"
    return 0
  fi
  if ! check_path_syntax_ok "$v"; then
    printf "must be absolute folders separated by ':' (at most %s), with no empty part, no '.' or '..', no newline; ~ and \$HOME are not expanded\n" "$CHECK_PATH_MAX"
    return 0
  fi
  roots="$(_check_path_writable_roots)"
  temps="$(_check_path_temp_roots)"
  seam="$(_check_path_seam)" || seam=""
  rest="$v:"
  while [ -n "$rest" ]; do
    part="${rest%%:*}"
    rest="${rest#*:}"
    if [ ! -d "$part" ]; then
      printf "'%s' is not a folder that exists\n" "$part"
      return 0
    fi
    real="$(cd -P -- "$part" 2>/dev/null && pwd -P)" || real="$part"
    _check_path_sq "$part"
    part="$_CP_SQ"
    _check_path_sq "$real"
    real="$_CP_SQ"
    while IFS= read -r h; do
      if _check_path_same "$part" "$h" || _check_path_same "$real" "$h"; then
        printf "'%s' is your home folder, where every agent can write: name the folder the tool is in\n" "$part"
        return 0
      fi
    done <<<"$(_check_path_both "${HOME:-}")"
    while IFS= read -r root; do
      [ -n "$root" ] || continue
      if _check_path_inside "$part" "$root" || _check_path_inside "$real" "$root"; then
        printf "'%s' is inside %s, where a worker can write: a tool planted there would run in every check\n" "$part" "$root"
        return 0
      fi
    done <<<"$roots"
    if [ -z "$seam" ] || ! _check_path_inside "$real" "$seam"; then
      while IFS= read -r root; do
        [ -n "$root" ] || continue
        if _check_path_inside "$part" "$root" || _check_path_inside "$real" "$root"; then
          printf "'%s' is inside the temporary folder %s, where any agent can write\n" "$part" "$root"
          return 0
        fi
      done <<<"$temps"
    fi
    # t106 rounds 2-3: what the folder IS, not a list of names: the resolved folder and every folder
    # above it (_check_path_owner_error). /var/tmp, /Users/Shared: root, 777. Homebrew's bin: you,
    # group admin, 775, which passes.
    why="$(_check_path_owner_error "$real")" || why="could not be checked for who may write to it (the check itself failed)"
    if [ -n "$why" ]; then
      printf "'%s' %s\n" "$part" "$why"
      return 0
    fi
  done
  return 0
}

# _check_path_mode_error <folder> <parent?>: empty when its owner, group and mode may be trusted (BSD
# stat); otherwise which rule refused it. Owned by you or root. Not writable by others (a folder
# above may be, with the sticky bit, as /private/tmp is: nobody can then rename what is yours).
# Writable by its group only when that group is wheel (0) or admin (80): every normal user of a
# Mac is in staff (20), so a group-writable staff folder lets another local user plant a tool.
_check_path_mode_error() {
  local st own grp mode me
  me="$(/usr/bin/id -u)"
  st="$(/usr/bin/stat -f '%u %g %p' -- "$1" 2>/dev/null)" || { printf 'cannot be read (stat failed), so who may write to it is unknown\n'; return 0; }
  read -r own grp mode <<<"$st"
  case "$own:$grp:$mode" in *[!0-9:]* | :* | *: | *::*) printf 'cannot be read (stat gave %s)\n' "$st"; return 0 ;; esac
  mode=$((8#$mode & 8#7777))
  if [ "$own" != "$me" ] && [ "$own" != 0 ]; then
    printf 'is owned by user id %s, not by you or root: that user could plant a tool there\n' "$own"
  elif [ $((mode & 8#002)) -ne 0 ] && { [ "${2:-}" != parent ] || [ $((mode & 8#1000)) -eq 0 ]; }; then
    printf 'is writable by others (mode %o): anybody on this Mac could plant a tool there\n' "$mode"
  elif [ $((mode & 8#020)) -ne 0 ] && [ "$grp" != 0 ] && [ "$grp" != 80 ]; then
    printf 'is writable by its group (group id %s, mode %o), and only wheel or admin may be: a member of that group could plant a tool there\n' "$grp" "$mode"
  fi
  return 0
}

# _check_path_owner_error <resolved folder>: empty when the folder and every folder above it pass
# _check_path_mode_error; otherwise which rule refused which folder, in words that follow its name
_check_path_owner_error() {
  local d="$1" why
  why="$(_check_path_mode_error "$d")" || why="could not be checked (the check itself failed)"
  if [ -n "$why" ]; then
    printf '%s\n' "$why"
    return 0
  fi
  while [ "$d" != / ] && [ -n "$d" ]; do
    d="${d%/*}"
    [ -n "$d" ] || d=/
    why="$(_check_path_mode_error "$d" parent)" || why="could not be checked (the check itself failed)"
    if [ -n "$why" ]; then
      printf 'is below %s, which %s\n' "$d" "$why"
      return 0
    fi
  done
  return 0
}

# context_reductions <kind>: the settings fragment of the three reductions above, for a trimmed
# worker or a trimmed lead ({} when jq fails: a reduction that cannot be written is not made)
context_reductions() {
  local tools="$WOLFMUX_PANE_UNUSED_TOOLS" exclude
  if [ "$1" = "lead" ]; then tools="${tools/AskUserQuestion /}"; fi
  exclude="$(policy_get context-exclude)"
  "$JQ_BIN" -cn --arg tools "$tools" --arg exclude "$exclude" '
    {permissions: {deny: ($tools | split(" ") | map(select(length > 0)))},
     env: {ENABLE_CLAUDEAI_MCP_SERVERS: "false"}}
    + (($exclude | split(" ") | map(select(length > 0))) as $globs
       | if ($globs | length) > 0 then {claudeMdExcludes: $globs} else {} end)' 2>/dev/null || printf '{}\n'
}

# worker_context_plugins_off — a settings fragment that turns off every plugin you have enabled or
# installed, for one agent ({} when there is none or the files cannot be read)
worker_context_plugins_off() {
  local base="${CLAUDE_CONFIG_DIR:-$HOME/.claude}" files=() f
  for f in "$base/settings.json" "$base/plugins/installed_plugins.json"; do
    if [ -r "$f" ]; then files+=("$f"); fi
  done
  if [ "${#files[@]}" -eq 0 ]; then
    printf '{}\n'
    return 0
  fi
  "$JQ_BIN" -cs '[.[] | objects | ((.enabledPlugins // {}), (.plugins // {})) | objects | keys[]]
    | unique | map(select(type == "string" and test("^[A-Za-z0-9._@-]+$"))) | map({key: ., value: false})
    | if length == 0 then {} else {enabledPlugins: from_entries} end' "${files[@]}" 2>/dev/null || printf '{}\n'
}

# --- one context number, and a window that cannot thrash (ADR-0038) ---------------------------
# The reserve: Claude Code compacts a conversation at about its window MINUS this many tokens.
# Observed on two windows of Claude Code 2.1.325 (165-171k of 200k, 66-89k of 100k), in line with
# the vendor's "about 967k of 1M", and stated by the vendor nowhere. Environment only, for a test.
WOLFMUX_COMPACT_RESERVE="${WOLFMUX_COMPACT_RESERVE:-33000}"
# What a worker's window is made of: its first request F (the part re-sent with every request),
# what a compaction keeps K, the reserve, and room to work in. F and K are measured by the watch
# (lib/recall.sh) and kept per team in $STATE_DIR/context/worker; until then these stand in. Both
# err high: a window too large costs one later compaction, a window too small thrashes.
WOLFMUX_CONTEXT_FIRST="${WOLFMUX_CONTEXT_FIRST:-90000}" # F with nothing measured (measured: 54k trimmed, 81k full)
WOLFMUX_CONTEXT_KEPT="${WOLFMUX_CONTEXT_KEPT:-45000}"   # K, and its floor: one agent's compactions kept 19k to 47k
WOLFMUX_CONTEXT_ROOM="${WOLFMUX_CONTEXT_ROOM:-150000}"  # room to work in between two compactions (config file)
# Under this much room after a compaction the CLI compacts again within a few requests (measured:
# 4-5k of room, 10 compactions in 5 minutes, then the CLI stops). One file read is up to 25k.
WOLFMUX_CONTEXT_MIN_ROOM="${WOLFMUX_CONTEXT_MIN_ROOM:-30000}"

# _ctx_number <value> <default> - <value> when it is a plain number of at most 9 digits, else <default>
_ctx_number() {
  case "$1" in "" | *[!0-9]*) printf '%s\n' "$2"; return 0 ;; esac
  if [ "${#1}" -le 9 ]; then printf '%s\n' "$((10#$1))"; else printf '%s\n' "$2"; fi
}

# context_limit <window> - where a CLI with that window compacts: the window minus the reserve.
# Nothing for a window that is not a number above the reserve.
context_limit() {
  case "${1:-}" in "" | *[!0-9]*) return 0 ;; esac
  [ "${#1}" -le 9 ] && [ "$1" -gt "$WOLFMUX_COMPACT_RESERVE" ] || return 0
  printf '%s\n' "$(($1 - WOLFMUX_COMPACT_RESERVE))"
}

# context_limit_for <family> <model-window> <compact-window> - sets CTX_LIMIT, the ONE number every
# view and the watch divide by ("" = unknown, and then nothing is divided). Claude Code: the
# smaller of the window its CLI was told to compact at and its model's window, minus the reserve.
# Codex states its own window in its rollout and nothing here measured where it compacts: its
# limit is that window, unreduced. No fork: status calls this once per agent.
context_limit_for() {
  local window="${2:-}" compact="${3:-}"
  CTX_LIMIT=""
  case "$window" in "" | 0 | *[!0-9]*) window="" ;; esac
  case "$compact" in "" | 0 | *[!0-9]*) compact="" ;; esac
  [ "${#window}" -le 9 ] || window=""
  [ "${#compact}" -le 9 ] || compact=""
  if [ "$1" = "codex" ]; then
    CTX_LIMIT="$window"
    return 0
  fi
  # A model whose window nobody declared has no limit, whatever its CLI was told: the CLI caps the
  # compact window at the model's own, so the number on record is only an upper bound.
  [ -n "$window" ] || return 0
  if [ -n "$compact" ] && [ "$compact" -lt "$window" ]; then window="$compact"; fi
  [ "$window" -gt "$WOLFMUX_COMPACT_RESERVE" ] || return 0
  CTX_LIMIT="$((window - WOLFMUX_COMPACT_RESERVE))"
}

# context_measured <state-dir> <kind> - sets CM_FIRST and CM_KEPT ("" = never measured) from what
# the watch last recorded for an agent of that kind in this team: one line "first kept epoch role".
# It outlives the agent that measured it, so a NEW worker starts from a measured F.
context_measured() {
  local first="" kept="" rest=""
  CM_FIRST="" CM_KEPT=""
  [ -r "$1/context/$2" ] || return 0
  IFS=' ' read -r first kept rest <"$1/context/$2" || true
  case "$first" in "" | 0 | *[!0-9]*) ;; *) [ "${#first}" -gt 9 ] || CM_FIRST="$first" ;; esac
  case "$kept" in "" | 0 | *[!0-9]*) ;; *) [ "${#kept}" -gt 9 ] || CM_KEPT="$kept" ;; esac
  return 0
}

# worker_compact_plan <model-key> <override> - sets WCP_WINDOW: the token count a worker's CLI is
# told to compact its conversation at (CLAUDE_CODE_AUTO_COMPACT_WINDOW; "" = left to the CLI), and
# WCP_NOTE: one sentence when the window is not the one asked for ("" otherwise).
#   <override>  off: left to the CLI. A number from 100000 to 1000000 (what the CLI accepts): that
#               window. Anything else: none.
#   no override F + K + reserve + WOLFMUX_CONTEXT_ROOM, from what was measured (context_measured).
# Either way the window is at least F + K + reserve + WOLFMUX_CONTEXT_MIN_ROOM, so that a
# compaction leaves room to work in, and at most the model's own window (the CLI caps it there
# anyway). A model whose window nobody declared gets a window only when one was asked for.
# Needs STATE_DIR. The CLI reads the window when it starts: it is computed at spawn and restart.
worker_compact_plan() {
  local model="$1" want="${2:-}" cap first kept floor window="" asked=""
  WCP_WINDOW="" WCP_NOTE="" WCP_FIRST="" WCP_KEPT=""
  [ "$want" != "off" ] || return 0
  cap="$(model_context_window "$model" 2>/dev/null || true)"
  cap="$(_ctx_number "$cap" "")"
  if [ -n "$cap" ] && [ "$cap" -gt 1000000 ]; then cap=1000000; fi
  if [ -n "$cap" ] && [ "$cap" -lt 100000 ]; then return 0; fi
  case "$want" in
    "") ;;
    *[!0-9]*) WCP_NOTE="WOLFMUX_WORKER_COMPACT_WINDOW=$want is neither off nor a number: ignored." ;;
    *)
      if [ "${#want}" -le 7 ] && [ "$want" -ge 100000 ] && [ "$want" -le 1000000 ]; then
        asked="$want"
      else
        WCP_NOTE="WOLFMUX_WORKER_COMPACT_WINDOW=$want is outside 100000 to 1000000, what the CLI accepts: ignored."
      fi
      ;;
  esac
  [ -n "$cap" ] || [ -n "$asked" ] || return 0
  context_measured "${STATE_DIR:-}" worker
  first="$(_ctx_number "${CM_FIRST:-}" "$(_ctx_number "$WOLFMUX_CONTEXT_FIRST" 90000)")"
  kept="$(_ctx_number "$WOLFMUX_CONTEXT_KEPT" 45000)"
  if [ -n "$CM_KEPT" ] && [ "$CM_KEPT" -gt "$kept" ]; then kept="$CM_KEPT"; fi
  WCP_FIRST="$first" WCP_KEPT="$kept"
  floor=$((first + kept + WOLFMUX_COMPACT_RESERVE + $(_ctx_number "$WOLFMUX_CONTEXT_MIN_ROOM" 30000)))
  window="${asked:-$((first + kept + WOLFMUX_COMPACT_RESERVE + $(_ctx_number "$WOLFMUX_CONTEXT_ROOM" 150000)))}"
  if [ "$window" -lt "$floor" ]; then
    WCP_NOTE="compact window $floor, not ${asked:-$window}: a limit of $((${asked:-$window} - WOLFMUX_COMPACT_RESERVE)) tokens leaves under $(_ctx_number "$WOLFMUX_CONTEXT_MIN_ROOM" 30000) after a compaction (first request $first + kept $kept), and the CLI would compact over and over."
    window="$floor"
  fi
  window=$((((window + 999) / 1000) * 1000))
  [ "$window" -ge 100000 ] || window=100000
  [ "$window" -le 1000000 ] || window=1000000
  if [ -n "$cap" ] && [ "$window" -gt "$cap" ]; then
    window="$cap"
    if [ "$cap" -lt "$floor" ]; then
      WCP_NOTE="compact window $cap, the model's own: after a compaction only about $((cap - WOLFMUX_COMPACT_RESERVE - first - kept)) tokens are left to work in (first request $first + kept $kept). Expect compactions close together; a smaller start helps (teamctl policy worker-context, context-exclude)."
    fi
  fi
  WCP_WINDOW="$window"
}

# worker_compact_window <model-key> [<override>] - prints worker_compact_plan's window, or nothing.
# The override defaults to WOLFMUX_WORKER_COMPACT_WINDOW of this process.
worker_compact_window() {
  worker_compact_plan "$1" "${2-${WOLFMUX_WORKER_COMPACT_WINDOW:-}}"
  [ -z "$WCP_WINDOW" ] || printf '%s\n' "$WCP_WINDOW"
}

# worker_context_carried — what a lean worker loses together with your user settings and then
# stops on: your own, already recorded, acceptance of bypass-permissions mode. Without it a
# lean worker in skip mode sits at the CLI's "Yes, I accept" dialog and never reads its task
# (seen against Claude Code 2.1.325). Carried only when your settings say so, never invented:
# someone who has not accepted that mode is still asked.
worker_context_carried() {
  local f="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json"
  if [ -r "$f" ] && "$JQ_BIN" -e '.skipDangerousModePermissionPrompt == true' "$f" >/dev/null 2>&1; then
    printf '{"skipDangerousModePermissionPrompt":true}\n'
  else
    printf '{}\n'
  fi
}

# worker_context_settings <kind> <mode>: the fragment write_agent_settings merges in for a
# worker. full: nothing. trim: your plugins off and the reductions. lean: that, and what a
# worker without your user settings needs carried over.
worker_context_settings() {
  if [ "$1" != "worker" ] || [ "$2" = "full" ]; then
    printf '{}\n'
    return 0
  fi
  {
    worker_context_plugins_off
    context_reductions worker
    if [ "$2" = "lean" ]; then worker_context_carried; fi
  } | "$JQ_BIN" -cs 'reduce .[] as $part ({}; . * $part)' 2>/dev/null || printf '{}\n'
}

# agent_context_settings <kind>: what write_agent_settings merges in for any agent: a worker by
# worker-context, the lead by lead-context (full: nothing; trim: the reductions, plugins untouched).
agent_context_settings() {
  if [ "$1" = "worker" ]; then
    worker_context_settings worker "$(policy_get worker-context)"
  elif [ "$1" = "lead" ] && [ "$(policy_get lead-context)" = "trim" ]; then
    context_reductions lead
  else
    printf '{}\n'
  fi
}

# teamctl policy [<key> <value>]
# _policy_steward_value_check <value> — dies 64 unless <value> may be stored as orphan-steward: off, or a
# team of this project. 'cto' is never stored (t80 #10): in a project granted to the CTO its lead already
# looks after the teams nobody running answers for (lib/cto-address.sh), so nothing is set; elsewhere the
# project is not granted. Only the grant registry is asked (cto_granted_root), never a pane or a record.
_policy_steward_value_check() {
  local value="$1" teams
  policy_valid orphan-steward "$value" || die_usage "orphan-steward must be $(policy_choices orphan-steward)"
  [ "$value" != "off" ] || return 0
  if [ "$value" = cto ] && type cto_exists >/dev/null 2>&1 && cto_exists; then
    # t80 review r1 #5: the CTO team's own home is neither granted nor a project to grant
    if type cto_is_home >/dev/null 2>&1 && cto_is_home "$ROOT"; then
      die_usage "orphan-steward: nothing set. This is the CTO team's own home project: 'cto' is never named here, and the CTO lead does not look after its home's teams through this policy. Name another team of this project, or off"
    fi
    if type cto_granted_root >/dev/null 2>&1 && cto_granted_root "$ROOT" && ! cto_is_home "$ROOT"; then
      die_usage "orphan-steward: nothing set. This project is granted to the CTO team, and its lead already looks after the teams here whose lead is not running and that nobody running founded (restart and stop of teams the human founded; prune, reclaim and finish). The policy names a team of this project only"
    fi
    die_usage "orphan-steward: 'cto' is not a team of this project, and this project is not granted to the CTO team. To let the CTO look after it: teamctl cto grant $(short_path "$ROOT")"
  fi
  teams="$(team_list | tr '\n' ' ')" # in a variable: no pipe for a grep -q to close under pipefail
  case " $teams " in
    *" $value "*) ;;
    *) die_usage "orphan-steward: '$value' is not a team of this project (teams: ${teams% })" ;;
  esac
}

cmd_policy() {
  local key="${1:-}" value="${2:-}" template teams exclude
  # context-exclude takes a list: every further word is one more glob
  if [ "$key" = "context-exclude" ] && [ "$#" -gt 2 ]; then
    shift
    value="$*"
  fi
  require_tools
  # release 4: preset is an action, not a key (lib/preset.sh)
  if [ "$key" = "preset" ] && declare -F cmd_policy_preset >/dev/null; then
    load_project
    cmd_policy_preset "$value"
    return
  fi
  if policy_is_project_key "$key"; then load_project any; else load_project; fi
  if [ -z "$key" ]; then
    say "policy for $(short_path "$ROOT")"
    if declare -F authority_policy_text >/dev/null; then authority_policy_text; fi
    say "  lead-permissions    $(policy_get lead-permissions)    (skip|ask)"
    say "  worker-permissions  $(policy_get worker-permissions)    (skip|lead|ask)   lead = you decide them: teamctl approvals"
    say "  browser-writes      $(policy_get browser-writes)      (ask|allow)       allow writes a Chrome-write ALLOW rule into every agent's settings"
    say "  worker-spawn        $(policy_get worker-spawn)     (on|off)          may workers run 'teamctl spawn'?"
    say "  worker-isolation    $(policy_get worker-isolation)      (on|off)          refuse a worker's tool calls outside its own worktree and branch"
    say "  worker-context      $(policy_get worker-context)    (full|trim|lean)  what of your ~/.claude a worker starts with: full = all,"
    say "                      trim = your rules, no plugins, no tools a pane cannot use, no claude.ai connectors ·"
    say "                      lean = only the project's own instructions and wolfmux's"
    say "  lead-context        $(policy_get lead-context)    (full|trim)       what the lead starts with: full = everything of yours ·"
    say "                      trim = without the tools a pane cannot use (it keeps AskUserQuestion), the claude.ai"
    say "                      connectors and the files of context-exclude. Your plugins stay."
    exclude="$(policy_get context-exclude)"
    say "  context-exclude     ${exclude:-none}    (<glob>...|none)  instruction files (CLAUDE.md, rules) a trimmed agent does not load:"
    say "                      workers under trim and lean, the lead under lead-context trim. teamctl doctor names a"
    say "                      rules folder that repeats another one in a second language, with the line to use."
    say "  lead-teams          $(policy_get lead-teams)      (on|off)          may the lead found further teams and hand work over?"
    say "  disk-guard          $(policy_get disk-guard)  (refuse|warn|off) what 'teamctl spawn' does under disk-min-gb free disk"
    say "  disk-min-gb         $(policy_get disk-min-gb)       (number, GB)      free space a spawn asks for; 0 = no limit"
    say "  link-node-modules   $(policy_get link-node-modules)     (on|off)          link a new lane's node_modules to its repository's copy"
    say "  auto-prune          $(policy_get auto-prune)      (on|off)          sweep a lane's build output as soon as it is parked (protect one: teamctl keep <role>)"
    say "  auto-reclaim        $(policy_get auto-reclaim)      (on|off)          take a parked lane off the books once its task is closed and its work is all in main (protect one: teamctl keep <role>)"
    say "  output-offload      $(policy_get output-offload)      (on|off)          a long Bash output goes to a log; the agent sees head, tail, failure lines and the path"
    say "  worker-rotation     $(policy_get worker-rotation)    (off|ask|auto)    a worker near its limit gets a fresh conversation with a hand-over at its turn end (ask: you get the command)"
    say "  lead-rotation       $(policy_get lead-rotation)       (off|auto)        Claude only: a lead over context-budget gets a fresh conversation at its turn end"
    say "  context-budget      $(policy_get context-budget)    (number, tokens)  Claude only: the context size lead-rotation auto swaps at (at least 60000)"
    say "  reader-model        $(policy_get reader-model)       (off|<model>)     Claude only: the cheaper model reading helpers run on. Codex agents get"
    say "                      gpt-6-luna when it is set to any model; not applied to third-party providers."
    say "  model-routing       $(policy_get model-routing)   $(policy_choices model-routing) (project-wide, human only)"
    say "  model-guard         $(policy_get model-guard)   (refuse|warn|off) handles requests that differ from the first available model"
    say "  task-contract       $(policy_get task-contract)       (off|warn|require) a task needs a contract (--done, --check or --evidence). Native store only"
    say "  review-gate         $(policy_get review-gate)       (off|on)          done runs the task's checks and moves it to review: teamctl verify, accept, reopen"
    say "  task-context        $(policy_get task-context)      (keep|fresh)      Claude workers: a new conversation for each new task they claim"
    say "  stop-gate           $(policy_get stop-gate)       (off|workers|all) Claude only: a turn does not end while its task has no done, blocked or ask (3 times per task)"
    say "  memory-tidy         $(policy_get memory-tidy)       (off|daily)       the CTO team's daily tidy pass of its memory (teamctl cto tidy)"
    template="$(policy_get check-path)"
    say "  check-path          ${template:-none}    (<folder>:...|none) for the whole project: folders searched after the fixed PATH"
    say "                      (${CHECKS_PATH:-/usr/bin:/bin:/usr/sbin:/sbin}) of every contract check, e.g. nvm's node: teamctl policy check-path"
    say "                      /Users/you/.nvm/versions/node/v22.11.0/bin. Absolute, existing, outside every worktree. The lead sets it."
    say "  preset              teamctl policy preset delivery|classic   set the delivery keys at once, or back to classic"
    template="$(policy_get branch-template)"
    if [ -n "$template" ]; then
      say "  branch-template     $template     how this team names its workers' branches"
    else
      say "  branch-template     $(wt_default_template)   (the built-in shape)   how this team names its workers' branches"
    fi
    say "                      placeholders {team} {role} {ts} {ticket}; {ts} is required. A template with {ticket}"
    say "                      needs teamctl spawn --ticket <KEY>, or a team default: teamctl start <model> --ticket <KEY>"
    say "                      back to the built-in shape: teamctl policy branch-template default"
    say "  human-pane-typing   $(policy_get human-pane-typing)       (off|idle)        type a notice into a pane you are watching (the lead's while you are attached,"
    say "                      and any pane on your screen)? off = never, it is filed for the agent's own hooks · idle = once that pane is quiet."
    say "                      Yours alone to change, from your own terminal. Who is typed into at all: WOLFMUX_NUDGE_TYPE=$WOLFMUX_NUDGE_TYPE"
    say "  lead-wake           $(policy_get lead-wake) (unwatched|on|off)  may an idle lead wake itself for a notice while nobody is using its pane (on: also while you watch it)"
    say "                      (no focus, no key for ${WOLFMUX_WATCH_QUIET:-120}s)? Nothing is typed. off = it waits for its next turn end or prompt. Yours alone."
    say "  mail-front          $(policy_get mail-front)       (<role>|off)      which teammate receives the mail other teams send this team's lead (yours alone)"
    say "  orphan-steward      $(policy_get orphan-steward)       (<team>|off)      for the whole project: the team whose lead may restart the lead of a team"
    say "                      you founded, or stop its agents, while that lead is not running. Nothing else. Yours alone to change."
    say "  lead-model          $(policy_get lead-model)      (<model>|default) for the whole project: what a NEW lead starts on when"
    say "                      teamctl start names no model. Fable only when asked: teamctl start fable · teamctl model lead fable."
    say "                      A running team's lead keeps its own recorded model (teamctl model). Yours alone to change."
    say "  team-memory         $(policy_get team-memory)       (<team>|off)      for the whole project: the one team whose lead keeps a private memory"
    say "                      folder (teamctl memory status). Yours alone to turn on; that lead may turn it off. Nothing is ever deleted by it."
    say "  restore-on-limit    $(policy_get restore-on-limit)    (report|<model>)  teamctl restore and a lead that comes back to a used-up model limit:"
    say "                      report = name it at the end, change nothing · a model (opus…) = restart that lead on it"
    say ""
    say "change:  teamctl policy <key> <value>     permission changes apply at the next start/restart of an agent"
    return 0
  fi
  case " $POLICY_KEYS " in *" $key "*) ;; *) die_usage "unknown policy '$key' (known: $POLICY_KEYS)" ;; esac
  case "$key" in breaker-*) die "'$key' requires the signed team setting in Wolfmux Settings." 77 ;; esac
  [ -n "$value" ] || die_usage "usage: teamctl policy $key <$(policy_choices "$key")>"
  # Whether notices may be typed in front of the human is the human's call. A lead that is
  # not being woken has every reason to want it back on, and its pane IS the human's.
  if [ "$key" = "human-pane-typing" ]; then
    require_operator "policy human-pane-typing" "the human's own screen (may a notice be typed into a pane they are watching)" \
      "nothing to change: your notices reach you through your own Stop and UserPromptSubmit hooks. If that is not enough, tell the human"
    policy_valid "$key" "$value" || die_usage "$key must be one of: $(policy_choices "$key")" # t80 #10: before the word
    _policy_operator_confirm "policy human-pane-typing"
  fi
  # Whether an idle lead takes a turn by itself is the human's call too: each wake is a model
  # request, and the lead it wakes may be the one asking.
  if [ "$key" = "lead-wake" ]; then
    require_operator "policy lead-wake" "this team's lead (may it take a turn by itself for a notice while it is idle)" \
      "nothing to change: your notices reach you through your own hooks. If that is not enough, tell the human"
    policy_valid "$key" "$value" || die_usage "$key must be one of: $(policy_choices "$key")" # t80 #10: before the word
    _policy_operator_confirm "policy lead-wake"
  fi
  # Which teammate receives the mail other teams send to the lead is the human's call (issue #105).
  if [ "$key" = "mail-front" ]; then
    require_operator "policy mail-front" "this team's lead (which teammate receives the mail other teams send it)" \
      "nothing to set: if another teammate should receive the mail other teams send, tell the human"
    _policy_operator_confirm "policy mail-front"
    policy_rules "$key" "$value"
    policy_set "$key" "$value"
    event_log policy "" "$key=$value"
    if [ "$value" = "off" ]; then
      say "policy: $key = off   (team $TEAM: mail from other teams goes to its lead)"
      return 0
    fi
    say "policy: $key = $value   (team $TEAM: mail from other teams for its lead goes to $value)"
    # Its wake waiter is in its settings from its next start (write_agent_settings); until then
    # it gets its mail the way any worker does (inbox_wake_role).
    /usr/bin/grep -q '_inbox-wake' "$STATE_DIR/settings/$value.json" 2>/dev/null ||
      say "  $value gets the lead's wake waiter at its next restart: teamctl restart $value --continue"
    return 0
  fi
  # Who may bring back the teams the human founded is the human's call, and the steward's own lead is the
  # last one who should decide that it is the steward.
  if [ "$key" = "orphan-steward" ]; then
    require_operator "policy orphan-steward" "every team the human founded in this project (which team's lead may restart or stop them)" \
      "nothing to set: if a team the human founded needs bringing back, tell the human"
    # t80 #10: the value is checked before the confirm word, and again after it, before it is written
    _policy_steward_value_check "$value"
    _policy_operator_confirm "policy orphan-steward"
    _policy_steward_value_check "$value"
    policy_set "$key" "$value"
    event_log policy "" "$key=$value"
    say "policy: $key = $value   (for the whole project)"
    return 0
  fi
  # Which lead keeps notes no team can see is the human's call; turning it off only narrows, so the memory team's own
  # lead may do that too. The same path as teamctl memory enable / disable (lib/memory.sh), folder and log included.
  if [ "$key" = "team-memory" ]; then
    policy_valid "$key" "$value" || die_usage "team-memory must be $(policy_choices "$key")"
    memory_policy_set "$value"
    return 0
  fi
  # What every new lead of the project runs on is the human's call, as orphan-steward is: one team's lead would be
  # choosing the model of leads that are not its own.
  if [ "$key" = "lead-model" ]; then
    require_operator "policy lead-model" "every team of this project (the model each new lead starts on)" \
      "teamctl model lead <model> changes your own team's lead, at its next restart (or --now)"
    # t80 #10: checked before the confirm word, and again after it
    policy_rules "$key" "$value"
    _policy_operator_confirm "policy lead-model"
    policy_rules "$key" "$value"
    policy_set "$key" "$value"
    event_log policy "" "$key=$value"
    say "policy: lead-model = $(policy_get lead-model)   (for the whole project: what a new lead starts on; a running lead keeps its own: teamctl model lead <model>)"
    return 0
  fi
  if [ "$key" = "model-routing" ]; then
    policy_set "$key" "$value"
    event_log policy "" "$key=$value"
    say "policy: model-routing = $(policy_get model-routing)"
    return 0
  fi
  require_manager policy
  [ "$key" = autonomy ] || policy_rules "$key" "$value" # autonomy: who asks comes first (policy_set)
  ensure_state_dirs
  local cp_old=""
  [ "$key" != "check-path" ] || cp_old="$(policy_get check-path)"
  policy_set "$key" "$value"
  event_log policy "" "$key=$value"
  [ "$key" != "check-path" ] || check_path_tell_human "$cp_old" "$(policy_get check-path)"
  if [ "$key" = "branch-template" ] && [ "$value" = "default" ]; then
    say "policy: branch-template = $(wt_default_template)   (the built-in shape)"
  elif [ "$key" = "context-exclude" ]; then
    exclude="$(policy_get context-exclude)"
    say "policy: context-exclude = ${exclude:-none}   (workers under trim and lean; the lead under lead-context trim)"
  elif [ "$key" = "check-path" ]; then
    exclude="$(policy_get check-path)"
    say "policy: check-path = ${exclude:-none}   (for the whole project: after ${CHECKS_PATH:-/usr/bin:/bin:/usr/sbin:/sbin} in every contract check)"
  else
    say "policy: $key = $value"
  fi
  policy_when "$key"
  policy_tell_lead "$key" "$value"
}

# policy_when <key> — says from when a changed value counts
policy_when() {
  case "$1" in
    worker-spawn) ;;
    lead-rotation | context-budget) say "read at the lead's next turn end" ;;
    task-contract | review-gate) say "read at the next command" ;;
    task-context) say "read at a worker's next claim" ;;
    clocks) say "read at the next clock check" ;;
    stop-gate) say "read at every turn end" ;;
    memory-tidy) say "read at the next tidy check" ;;
    check-path) say "read at the next teamctl done or verify" ;;
    *) say "applies to agents started or restarted from now on (teamctl restart <role>)" ;;
  esac
}

# policy_tell_lead <key> <value> — a running lead hears of a change it did not make itself
policy_tell_lead() {
  SESSION="$(session_name_for_project)"
  if tm_session_exists "$SESSION" && [ "$(caller_role)" != "$WOLFMUX_LEAD_ROLE" ]; then
    notify_lead policy "$1" "$2" || true
  fi
}

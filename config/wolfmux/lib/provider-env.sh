#!/bin/bash
# provider-env.sh — single source of truth for the environment variables that can
# redirect, re-authenticate or re-bill an agent CLI.
#
# Sourced by the launchers in ~/bin (to scrub their own process environment) and
# by `teamctl doctor` (to report what a launcher would have to scrub).
# Contains no credentials. Compatible with macOS /bin/bash 3.2.

# The glm row's endpoint and Keychain service under the names the GLM-only code used
# before the provider table existed (doctor.sh and tests/credential-routing.sh read
# them). tests/providers.sh fails if they ever drift from the row in lib/providers.sh.
WOLFMUX_ZAI_BASE_URL="https://api.z.ai/api/anthropic"
WOLFMUX_ZAI_KEYCHAIN_SERVICE="zai-coding-plan"

# Exported as CLAUDE_CODE_OAUTH_TOKEN inside every third-party worker (the name is
# GLM's because GLM came first; it is the same value for every provider in the table
# and for the launcher's own refusal to start without it). It is not a secret
# and authenticates nowhere. Measured against a localhost mock endpoint: a Claude
# Code process that inherits ANTHROPIC_BASE_URL but no token presents the real
# claude.ai login to that URL. This inert value ranks above the stored login
# (and below ANTHROPIC_AUTH_TOKEN and apiKeyHelper), so anything such a worker
# spawns fails closed at the provider instead of handing it the Claude subscription token.
WOLFMUX_GLM_GUARD_TOKEN="wolfmux-glm-worker-no-anthropic-credential"

# Settings a launcher may take from ~/.config/wolfmux/config (KEY=value lines).
#
# A key that is NOT on this list is read out of that file and dropped, with no error and
# no effect, so a knob this list does not know cannot be set persistently at all. That is
# what happened to the notice knobs: they arrived in v1.14.0 and v1.15.0 and nobody added
# them here, so `WOLFMUX_NUDGE_TYPE=all` in the config file did nothing and said nothing
# (measured 2026-10-12). v1.16.1 adds the six that the user documents present as knobs
# somebody may set: the notice rule and its quiet window, the collision-check escape
# hatch, and the three approval/stall knobs. The timing knobs beside them
# (WOLFMUX_NUDGE_DEBOUNCE, _RETRY, _HUMAN_IDLE, _DEFER_MAX, _APPROVAL_DEFER_MAX,
# WOLFMUX_INBOX_STOP_COOLDOWN, _HANDOVER_MAX, _MAX, _TEXT_MAX, _LOCK_*,
# and the like) stay OFF the list on purpose: they are documented as mechanism,
# not preference, each one is already settable per invocation for a measurement, and a
# wrong persistent value would weaken a guard for every team on the machine at once.
# v1.17.0 adds WOLFMUX_AUTO_PRUNE, the default of the auto-prune policy: a preference about
# this machine's disk, which is exactly what this file is for. It was put here in the same
# commit as the knob, because the v1.16.0 lesson is that a knob and its allowlist entry have
# to arrive together or the knob silently does nothing (tests/disk.sh round-trips it).
# WOLFMUX_AUTO_RECLAIM, the default of the auto-reclaim policy, arrived the same way and for
# the same reason (tests/reclaim.sh round-trips it). v1.20.0: WOLFMUX_HUMAN_PANE_TYPING, the
# default of the human-pane-typing policy, likewise. That release also found the notice keys
# above had been on the list and STILL did nothing: bin/teamctl read this file after the
# modules that set their defaults when sourced. It reads it first now (tests/providers.sh).
# Also v1.20.0: WOLFMUX_HUMAN, the human's own Beads name, which the status-bar number and
# the messages popup read (lib/inbox.sh), in the same commit as the knob. And
# WOLFMUX_ORPHAN_STEWARD, the default of the orphan-steward policy (lib/policy.sh).
# v1.21.0: WOLFMUX_LEAD_MODEL, the default of the lead-model policy (what a new lead starts on; opus), with the knob.
# v1.23.0: WOLFMUX_LEAD_WAKE, the default of the lead-wake policy (may an idle lead wake itself; unwatched), with the knob.
# Also v1.23.0: WOLFMUX_WATCH_FOCUS_MAX, how long a focused terminal counts as "a human is using this pane" without a key (0 = no limit).
# t79 (ADR-0043): WOLFMUX_WAKE_KEY_QUIET, under lead-wake on how long no key may be pressed before the lead's waiter wakes it (30).
# t79 round 3: WOLFMUX_WAKE_FAIL_BACKOFF, the waiter's back-off after a failed turn (60, doubled per failure, cap 1800).
# v1.24.0: the context watch of the shared team notes (WOLFMUX_CONTEXT_WARN, _ROTATE), the default of
# the worker-context policy and the compact window it sets (lib/policy.sh), each with its knob.
# v1.25.0: the defaults of the lead-context and context-exclude policies (lib/policy.sh), each with its knob.
# Also v1.25.0: WOLFMUX_CONTEXT_ROOM, the room to work in that a worker's compact window is made with, and
# WOLFMUX_STALL_AFTER, how long an agent idle after an API error waits before its lead is told (ADR-0038).
# t901: eleven names that only the environment could set until now, for `teamctl config`
# (lib/config-cmd.sh, which must know every name here: tests/config-set.sh).
# v1.32.0: WOLFMUX_MAP_GITHUB and WOLFMUX_MAP_GITHUB_LOGINS, which map/github.py reads out of the file itself: a
# running Map must see a change, and an agent's environment must not turn it on.
WOLFMUX_CONFIG_KEYS="WOLFMUX_MAP_GITHUB WOLFMUX_MAP_GITHUB_LOGINS WOLFMUX_GLM_AUTH_MODE WOLFMUX_GLM_CONTEXT WOLFMUX_FABLE_MODEL WOLFMUX_ASTRA_MODEL
WOLFMUX_OPUS_MODEL WOLFMUX_SONNET_MODEL WOLFMUX_HAIKU_MODEL WOLFMUX_MODEL_POLICY WOLFMUX_LEAD_MODEL
WOLFMUX_LEAD_PERMISSIONS WOLFMUX_WORKER_PERMISSIONS WOLFMUX_WORKER_SPAWN WOLFMUX_WORKER_ISOLATION WOLFMUX_LEAD_TEAMS WOLFMUX_ORPHAN_STEWARD WOLFMUX_APPROVAL_TIMEOUT WOLFMUX_BRANCH_TEMPLATE
WOLFMUX_DISK_GUARD WOLFMUX_DISK_MIN_GB WOLFMUX_LINK_NODE_MODULES WOLFMUX_AUTO_PRUNE WOLFMUX_AUTO_RECLAIM WOLFMUX_RESTORE_ON_LIMIT
WOLFMUX_SPLASH WOLFMUX_NOTIFY WOLFMUX_LAYOUT WOLFMUX_TERMINAL
WOLFMUX_NUDGE_TYPE WOLFMUX_NUDGE_LEAD_IDLE WOLFMUX_NUDGE_COLLISION_CHECK WOLFMUX_HUMAN_PANE_TYPING WOLFMUX_LEAD_WAKE WOLFMUX_WATCH_FOCUS_MAX WOLFMUX_WAKE_KEY_QUIET WOLFMUX_WAKE_FAIL_BACKOFF
WOLFMUX_INBOX_APPROVAL_TYPE WOLFMUX_INBOX_APPROVAL_GRACE WOLFMUX_INBOX_STALL_NOTIFY WOLFMUX_HUMAN
WOLFMUX_CONTEXT_WARN WOLFMUX_CONTEXT_ROTATE WOLFMUX_WORKER_CONTEXT WOLFMUX_WORKER_COMPACT_WINDOW
WOLFMUX_LEAD_CONTEXT WOLFMUX_CONTEXT_EXCLUDE WOLFMUX_CONTEXT_ROOM WOLFMUX_STALL_AFTER
WOLFMUX_CLOCK_REVIEW_REMIND WOLFMUX_CLOCK_REVIEW_ESCALATE WOLFMUX_CLOCK_BLOCKED_REMIND WOLFMUX_CLOCK_BLOCKED_ESCALATE WOLFMUX_CLOCK_QUIET_REMIND WOLFMUX_CLOCK_QUIET_ESCALATE WOLFMUX_CLOCK_HANDOFF_REMIND WOLFMUX_CLOCK_HANDOFF_ESCALATE WOLFMUX_CLOCK_HUMAN_REMIND
WOLFMUX_OFFLOAD WOLFMUX_OFFLOAD_MIN WOLFMUX_OFFLOAD_LOG_MAX WOLFMUX_HISTORY_KEEP WOLFMUX_HISTORY_DAYS
WOLFMUX_RESTORE_MAX_LOAD WOLFMUX_RESTORE_MIN_FREE WOLFMUX_SPLASH_SECONDS WOLFMUX_WATCH_QUIET WOLFMUX_INBOX_STALL_NOTIFY_DEBOUNCE"

# Credential, endpoint, provider and model overrides understood by Claude Code.
# Any of these, inherited by accident, can move traffic off the Claude subscription.
WOLFMUX_CLAUDE_PROVIDER_VARS="
ANTHROPIC_API_KEY
ANTHROPIC_AUTH_TOKEN
ANTHROPIC_BASE_URL
ANTHROPIC_DEFAULT_OPUS_MODEL
ANTHROPIC_DEFAULT_SONNET_MODEL
ANTHROPIC_DEFAULT_HAIKU_MODEL
ANTHROPIC_DEFAULT_FABLE_MODEL
ANTHROPIC_DEFAULT_MODEL
ANTHROPIC_MODEL
ANTHROPIC_SMALL_FAST_MODEL
ANTHROPIC_CUSTOM_HEADERS
ANTHROPIC_PROFILE
ANTHROPIC_BEDROCK_BASE_URL
ANTHROPIC_VERTEX_BASE_URL
ANTHROPIC_VERTEX_PROJECT_ID
ANTHROPIC_FOUNDRY_BASE_URL
ANTHROPIC_FOUNDRY_RESOURCE
ANTHROPIC_FOUNDRY_API_KEY
AWS_BEARER_TOKEN_BEDROCK
CLAUDE_CODE_USE_BEDROCK
CLAUDE_CODE_USE_VERTEX
CLAUDE_CODE_USE_FOUNDRY
CLAUDE_CODE_SKIP_BEDROCK_AUTH
CLAUDE_CODE_SKIP_VERTEX_AUTH
CLAUDE_CODE_SKIP_FOUNDRY_AUTH
CLAUDE_CODE_SUBAGENT_MODEL
CLAUDE_CODE_EXTRA_BODY
CLAUDE_CODE_MAX_CONTEXT_TOKENS
CLAUDE_CODE_AUTO_COMPACT_WINDOW
CLAUDE_CODE_API_KEY_HELPER_TTL_MS
"

# Prefixes swept after the explicit list, so a variable added by a future CLI
# release is still removed.
WOLFMUX_CLAUDE_PROVIDER_PREFIXES="ANTHROPIC_ CLAUDE_CODE_USE_"

# Settings of the Claude subscription that mean nothing at a third-party endpoint and
# would be sent to it as if they did. Only the third-party launcher scrubs them:
# claude-fable runs the owner's own subscription, where the owner's effort level is
# the owner's to set, so it is not on the list above.
WOLFMUX_CLAUDE_THIRD_PARTY_VARS="
CLAUDE_CODE_EFFORT_LEVEL
"

# Set by Claude Code inside the subprocesses it spawns. A launcher started from an
# agent's shell (or from a tmux server that an agent started) must not inherit
# them, or the new CLI believes it is a child session and skips transcript
# persistence and prompt history.
WOLFMUX_CLAUDE_SESSION_VARS="
CLAUDECODE
CLAUDE_CODE_CHILD_SESSION
CLAUDE_CODE_SESSION_ID
CLAUDE_CODE_BRIDGE_SESSION_ID
CLAUDE_CODE_MESSAGING_SOCKET
CLAUDE_CODE_MESSAGING_TOKEN
CLAUDE_CODE_ENTRYPOINT
CLAUDE_CODE_EXECPATH
CLAUDE_CODE_SESSION_ATTENDED
CLAUDE_JOB_DIR
CLAUDE_PID
CLAUDE_EFFORT
"

# Variables that can move Codex off the ChatGPT login and onto metered API billing.
WOLFMUX_CODEX_PROVIDER_VARS="
OPENAI_API_KEY
OPENAI_BASE_URL
OPENAI_API_BASE
OPENAI_ORG_ID
OPENAI_ORGANIZATION
OPENAI_PROJECT
CODEX_API_KEY
CODEX_ACCESS_TOKEN
AZURE_OPENAI_API_KEY
"
WOLFMUX_CODEX_PROVIDER_PREFIXES="OPENAI_"

# Subcommands of `claude` that do not start a model session; --model and
# --append-system-prompt are not injected in front of them.
WOLFMUX_CLAUDE_SUBCOMMANDS="agents attach auth auto-mode doctor gateway import install logs mcp plugin plugins project respawn rm setup-token stop kill ultrareview update upgrade"

# The provider table. Last of the variable section on purpose: the loop below reads it.
# shellcheck source=providers.sh
. "$(dirname "${BASH_SOURCE[0]}")/providers.sh"
# shellcheck source=/dev/null
. "$(dirname "${BASH_SOURCE[0]}")/config-read.sh"

# One setting per provider, added to the allow list above rather than written out, so a
# new row in lib/providers.sh cannot be forgotten here. WOLFMUX_METERED is global: it is
# how the owner, and only the owner, opens the gate in front of a metered provider.
_wolfmux_allow() { # append one key, unless the literal list above already names it
  case " $WOLFMUX_CONFIG_KEYS " in
    *" $1 "*) ;;
    *) WOLFMUX_CONFIG_KEYS="$WOLFMUX_CONFIG_KEYS $1" ;;
  esac
}
_wolfmux_allow WOLFMUX_METERED
for _wolfmux_provider in $WOLFMUX_PROVIDERS; do
  _wolfmux_up="$(printf '%s' "$_wolfmux_provider" | tr '[:lower:]' '[:upper:]')"
  _wolfmux_allow "WOLFMUX_${_wolfmux_up}_AUTH_MODE"
  _wolfmux_allow "WOLFMUX_${_wolfmux_up}_CONTEXT"
  if wolfmux_provider_info "$_wolfmux_provider" && [ "$PROVIDER_PINNABLE" = 1 ]; then
    _wolfmux_allow "WOLFMUX_${_wolfmux_up}_MODEL"
    _wolfmux_allow "WOLFMUX_${_wolfmux_up}_FAST_MODEL"
  fi
done
unset _wolfmux_provider _wolfmux_up
unset -f _wolfmux_allow

# Names of exported variables starting with any of the given prefixes.
_wolfmux_vars_with_prefixes() {
  local prefix name
  for prefix in "$@"; do
    # compgen -e prints exported names only; never values.
    for name in $(compgen -e | grep -E "^${prefix}" || true); do
      printf '%s\n' "$name"
    done
  done
}

# Print the names (never the values) of set variables from a list plus prefixes.
# usage: wolfmux_list_set_vars "<newline list>" "<space separated prefixes>"
wolfmux_list_set_vars() {
  local list="$1" prefixes="$2" name
  {
    for name in $list; do
      if [ -n "${!name+x}" ]; then printf '%s\n' "$name"; fi
    done
    # shellcheck disable=SC2086
    _wolfmux_vars_with_prefixes $prefixes
  } | sort -u
}

# wolfmux_scrub_claude_env [<extra newline list>] — the extra list is scrubbed on top of
# the shared one (the third-party launcher passes WOLFMUX_CLAUDE_THIRD_PARTY_VARS).
wolfmux_scrub_claude_env() {
  local name extra="${1:-}"
  for name in $(wolfmux_list_set_vars "$WOLFMUX_CLAUDE_PROVIDER_VARS $extra" "$WOLFMUX_CLAUDE_PROVIDER_PREFIXES"); do
    unset "$name"
  done
  for name in $WOLFMUX_CLAUDE_SESSION_VARS; do
    unset "$name"
  done
  # A real CLAUDE_CODE_OAUTH_TOKEN is subscription auth and stays. The GLM guard
  # value, inherited from a worker's shell, would only break this launcher.
  if [ "${CLAUDE_CODE_OAUTH_TOKEN:-}" = "$WOLFMUX_GLM_GUARD_TOKEN" ]; then
    unset CLAUDE_CODE_OAUTH_TOKEN
  fi
}

# wolfmux_load_config — take allow-listed KEY=value settings from the config file and export them.
# The file is parsed, never sourced, and an already-set environment variable wins (lib/config-read.sh
# says what does not count as one).
wolfmux_load_config() {
  local key
  wolfmux_config_read "${WOLFMUX_HOME:-$HOME/.config/wolfmux}/config" "$WOLFMUX_CONFIG_KEYS"
  while IFS='=' read -r key _; do
    if [ -n "$key" ]; then export "${key?}"; fi
  done <<<"$WOLFMUX_CONFIG_READ"
  export WOLFMUX_CONFIG_LOADED="$WOLFMUX_CONFIG_READ"
}

wolfmux_scrub_codex_env() {
  local name
  for name in $(wolfmux_list_set_vars "$WOLFMUX_CODEX_PROVIDER_VARS" "$WOLFMUX_CODEX_PROVIDER_PREFIXES"); do
    unset "$name"
  done
}

# wolfmux_merge_settings <helper-command-or-empty> <json-file>... — one JSON value
# for Claude Code's --settings flag. Later files win; missing files are skipped.
# Used for: the GLM worker overlay, the per-agent settings teamctl generates
# ($WOLFMUX_EXTRA_SETTINGS), and the Keychain key helper.
wolfmux_merge_settings() {
  local helper="$1" jq_bin merged="{}" file
  shift
  jq_bin="$(command -v jq 2>/dev/null || true)"
  [ -n "$jq_bin" ] || jq_bin="/usr/bin/jq"
  for file in "$@"; do
    [ -n "$file" ] && [ -r "$file" ] || continue
    merged="$("$jq_bin" -c -n --argjson a "$merged" --slurpfile b "$file" '$a * $b[0]')" || {
      echo "wolfmux: $file is not valid JSON — fix or delete it" >&2
      return 1
    }
  done
  if [ -n "$helper" ]; then
    merged="$(printf '%s' "$merged" | "$jq_bin" -c --arg helper "$helper" '. + {apiKeyHelper: $helper}')" || return 1
  fi
  printf '%s\n' "$merged"
}

# wolfmux_pin_settings_env <settings-json> <NAME>... — the settings with env.<NAME> set
# to this process's value of each NAME (names that are unset are skipped).
# Why: Claude Code applies the env block of its settings over the environment it was
# started with, and --settings is the highest layer below managed settings
# (code.claude.com/docs/en/settings#settings-precedence: managed, command line,
# local, project, user). A launcher's export alone can be replaced by any user,
# project or local settings file; the same value in the --settings env block cannot.
# Only routing names go here: never a credential (argv is readable by other processes).
wolfmux_pin_settings_env() {
  local json="$1" jq_bin pins="{}" name
  shift
  jq_bin="$(command -v jq 2>/dev/null || true)"
  [ -n "$jq_bin" ] || jq_bin="/usr/bin/jq"
  for name in "$@"; do
    [ -n "${!name+x}" ] || continue
    pins="$("$jq_bin" -c -n --argjson p "$pins" --arg k "$name" --arg v "${!name}" '$p + {($k): $v}')" || return 1
  done
  printf '%s' "$json" | "$jq_bin" -c --argjson p "$pins" '.env = ((.env // {}) + $p)'
}

# Where Claude Code reads managed settings on macOS. Set here, unconditionally, so the
# environment cannot point the check somewhere else; tests/providers.sh re-assigns it
# after sourcing this file to model a managed layer.
WOLFMUX_CLAUDE_MANAGED_DIR="/Library/Application Support/ClaudeCode"

# Variables that move where the request really goes, or who can read it on the way,
# without naming an endpoint: a proxy, TLS checks off, an extra trusted CA, Node
# options that can load code or another CA store. Matched without regard to case.
# A company proxy is legitimate in managed or user settings; in a repository's or
# an agent's settings it can read the Authorization header (PR #136 review, round 2).
# Context limits: not an endpoint, not a credential. teamctl writes
# CLAUDE_CODE_AUTO_COMPACT_WINDOW into every agent's own settings (its compaction
# window), so in the --settings layer these are taken, not refused; in user, project
# and local settings an unpinned one is still refused (t190).
WOLFMUX_CLAUDE_LIMIT_VARS="CLAUDE_CODE_AUTO_COMPACT_WINDOW CLAUDE_CODE_MAX_CONTEXT_TOKENS"

WOLFMUX_CLAUDE_TRANSPORT_VARS="HTTP_PROXY HTTPS_PROXY ALL_PROXY NODE_TLS_REJECT_UNAUTHORIZED NODE_EXTRA_CA_CERTS NODE_OPTIONS SSL_CERT_FILE SSL_CERT_DIR"

# wolfmux_claude_settings_files — "<layer><TAB><file>" for each settings file Claude
# Code reads for a session started here, managed first. <layer> is managed (the
# managed-settings.json file and the managed-settings.d drop-ins beside it), user, or
# project (project and local settings of the working directory and of its git top
# level). Missing files are listed too; the caller skips them. Not covered: the
# com.anthropic.claudecode managed preferences (MDM plist) and server-managed settings.
wolfmux_claude_settings_files() {
  local top drop
  printf 'managed\t%s\n' "$WOLFMUX_CLAUDE_MANAGED_DIR/managed-settings.json"
  for drop in "$WOLFMUX_CLAUDE_MANAGED_DIR"/managed-settings.d/*.json; do
    [ -e "$drop" ] && printf 'managed\t%s\n' "$drop"
  done
  printf 'user\t%s\n' "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json"
  printf 'project\t%s\n' "$PWD/.claude/settings.json" "$PWD/.claude/settings.local.json"
  top="$(git rev-parse --show-toplevel 2>/dev/null || true)"
  if [ -n "$top" ] && [ "$top" != "$PWD" ]; then
    printf 'project\t%s\n' "$top/.claude/settings.json" "$top/.claude/settings.local.json"
  fi
}

# _wolfmux_is_routing_name <NAME> — on WOLFMUX_CLAUDE_PROVIDER_VARS, or with one of
# WOLFMUX_CLAUDE_PROVIDER_PREFIXES.
_wolfmux_is_routing_name() {
  local n="$1" p
  case " $(printf '%s' "$WOLFMUX_CLAUDE_PROVIDER_VARS" | tr '\n' ' ') " in *" $n "*) return 0 ;; esac
  for p in $WOLFMUX_CLAUDE_PROVIDER_PREFIXES; do
    case "$n" in "$p"*) return 0 ;; esac
  done
  return 1
}

# _wolfmux_is_transport_name <NAME> — on WOLFMUX_CLAUDE_TRANSPORT_VARS, any case.
_wolfmux_is_transport_name() {
  local up
  up="$(printf '%s' "$1" | tr '[:lower:]' '[:upper:]')"
  case " $WOLFMUX_CLAUDE_TRANSPORT_VARS " in *" $up "*) return 0 ;; esac
  return 1
}

# wolfmux_settings_route_conflicts <settings-json> <pinned names> [<helper pinned>] — one line
# "<where>: <NAME>" for every variable a settings layer sets in its env block that the
# pin cannot overrule:
#   managed    any routing name (nothing outranks managed settings);
#   user       a routing name that is not pinned;
#   project    a routing name that is not pinned, or a transport name (proxy, TLS);
#   --settings the same as project: it carries the overlay, the per-agent settings and
#              any --settings the caller passed, checked as "--settings".
# <pinned names> must be the names really written into the --settings env block.
# The top-level apiKeyHelper (a command whose output becomes the key) is checked as
# "<where>: apiKeyHelper": with <helper pinned> 1 (helper mode: the launcher writes its
# own into --settings, which outranks user, project and local) only managed settings
# conflict; with 0 (env mode) every layer does, the --settings layer included.
# Prints nothing when clean. A layer that cannot be read as JSON is listed as
# "<where>: not valid JSON" (fail closed). Names only: a value is never printed.
wolfmux_settings_route_conflicts() {
  local json="$1" pinned=" $2 " helper_pinned="${3:-0}" jq_bin names name where layer line
  jq_bin="$(command -v jq 2>/dev/null || true)"
  [ -n "$jq_bin" ] || jq_bin="/usr/bin/jq"
  {
    printf 'cli\t--settings\n'
    wolfmux_claude_settings_files
  } | while IFS= read -r line; do
    layer="${line%%	*}"
    where="${line#*	}"
    if [ "$layer" = cli ]; then
      names="$(printf '%s' "$json" | "$jq_bin" -r '((.env // {}) | if type == "object" then keys[] else error("env") end), (if has("apiKeyHelper") then "@apiKeyHelper" else empty end)' 2>/dev/null)" || {
        printf '%s: not valid JSON\n' "$where"
        continue
      }
    else
      [ -r "$where" ] || continue
      names="$("$jq_bin" -r '((.env // {}) | if type == "object" then keys[] else error("env") end), (if has("apiKeyHelper") then "@apiKeyHelper" else empty end)' "$where" 2>/dev/null)" || {
        printf '%s: not valid JSON\n' "$where"
        continue
      }
    fi
    while IFS= read -r name; do
      [ -n "$name" ] || continue
      if [ "$name" = "@apiKeyHelper" ]; then
        case "$layer" in
          managed) printf '%s: apiKeyHelper\n' "$where" ;;
          *) [ "$helper_pinned" = 1 ] || printf '%s: apiKeyHelper\n' "$where" ;;
        esac
      elif _wolfmux_is_routing_name "$name"; then
        case "$layer" in
          managed) printf '%s: %s\n' "$where" "$name" ;;
          cli)
            case "$pinned" in *" $name "*) ;; *)
              case " $WOLFMUX_CLAUDE_LIMIT_VARS " in *" $name "*) ;; *) printf '%s: %s\n' "$where" "$name" ;; esac ;;
            esac ;;
          *) case "$pinned" in *" $name "*) ;; *) printf '%s: %s\n' "$where" "$name" ;; esac ;;
        esac
      elif _wolfmux_is_transport_name "$name"; then
        case "$layer" in
          project | cli) printf '%s: %s\n' "$where" "$name" ;;
        esac
      fi
    done <<<"$names"
  done
}

# Resolve the real Claude Code binary. Never resolves to one of our launchers,
# because none of them is named `claude`.
wolfmux_resolve_claude() {
  local candidate
  for candidate in "${WOLFMUX_CLAUDE_BIN:-}" "$(command -v claude 2>/dev/null || true)" "$HOME/.local/bin/claude"; do
    if [ -n "$candidate" ] && [ -x "$candidate" ]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  return 1
}

# Resolve the Codex CLI: explicit override, PATH, then the copy bundled with the
# ChatGPT / Codex desktop app.
# wolfmux_real_file <path> — the file a chain of symlinks ends at, as a physical path
wolfmux_real_file() {
  local path="$1" target hops=0
  while [ -L "$path" ] && [ "$hops" -lt 16 ]; do
    target="$(readlink "$path")"
    case "$target" in
      /*) path="$target" ;;
      *) path="$(dirname "$path")/$target" ;;
    esac
    hops=$((hops + 1))
  done
  printf '%s/%s\n' "$(cd "$(dirname "$path")" && pwd -P)" "$(basename "$path")"
}

# Codex finds its helper programs (codex-code-mode-host, its command runner) next to the
# path it was STARTED AS. Through a symlink in ~/bin that is ~/bin, where they are not, and
# an agent that cannot run a command is no agent. So the real file is what gets executed.
wolfmux_resolve_codex() {
  local candidate
  for candidate in "${WOLFMUX_CODEX_BIN:-}" "$(command -v codex 2>/dev/null || true)" \
    "/Applications/ChatGPT.app/Contents/Resources/codex" \
    "/Applications/Codex.app/Contents/Resources/codex"; do
    if [ -n "$candidate" ] && [ -x "$candidate" ]; then
      wolfmux_real_file "$candidate"
      return 0
    fi
  done
  return 1
}

# True when the first argument names a `claude` subcommand.
wolfmux_is_claude_subcommand() {
  local first="${1:-}" sub
  for sub in $WOLFMUX_CLAUDE_SUBCOMMANDS; do
    [ "$first" = "$sub" ] && return 0
  done
  return 1
}

# True when the caller already chose a model.
wolfmux_args_have_model() {
  local arg
  for arg in "$@"; do
    case "$arg" in --model | --model=*) return 0 ;; esac
  done
  return 1
}

# The model id the caller chose, from `--model <id>` or `--model=<id>`; returns 1 when
# there is none. This is what teamctl passes for `<provider>:<id>`, so a launcher has
# to derive its model mapping and its context window from it, not only forward it.
wolfmux_args_model_value() {
  local arg next=0
  for arg in "$@"; do
    if [ "$next" = 1 ]; then
      printf '%s\n' "$arg"
      return 0
    fi
    case "$arg" in
      --model=*)
        printf '%s\n' "${arg#--model=}"
        return 0
        ;;
      --model) next=1 ;;
    esac
  done
  return 1
}

# The GLM key helpers, kept under their old names for doctor.sh and for anything of
# yours that calls them. The table's own functions (lib/providers.sh) do the work.
wolfmux_zai_key_exists() {
  wolfmux_provider_key_exists glm
}

wolfmux_zai_key_help() {
  wolfmux_provider_key_help glm
}

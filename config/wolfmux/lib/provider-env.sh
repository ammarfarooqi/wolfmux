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
# _STALL_NOTIFY_DEBOUNCE) stay OFF the list on purpose: they are documented as mechanism,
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
# v1.24.0: the context watch of the shared team notes (WOLFMUX_CONTEXT_WARN, _ROTATE), the default of
# the worker-context policy and the compact window it sets (lib/policy.sh), each with its knob.
# v1.25.0: the defaults of the lead-context and context-exclude policies (lib/policy.sh), each with its knob.
# Also v1.25.0: WOLFMUX_CONTEXT_ROOM, the room to work in that a worker's compact window is made with, and
# WOLFMUX_STALL_AFTER, how long an agent idle after an API error waits before its lead is told (ADR-0038).
# WOLFMUX_KIMICODE_MODEL arrived with the kimicode key: the alias it starts the Kimi Code CLI on (ADR-0041).
WOLFMUX_CONFIG_KEYS="WOLFMUX_GLM_AUTH_MODE WOLFMUX_GLM_CONTEXT WOLFMUX_FABLE_MODEL WOLFMUX_ASTRA_MODEL WOLFMUX_KIMICODE_MODEL
WOLFMUX_OPUS_MODEL WOLFMUX_SONNET_MODEL WOLFMUX_HAIKU_MODEL WOLFMUX_MODEL_POLICY WOLFMUX_LEAD_MODEL
WOLFMUX_LEAD_PERMISSIONS WOLFMUX_WORKER_PERMISSIONS WOLFMUX_WORKER_SPAWN WOLFMUX_WORKER_ISOLATION WOLFMUX_LEAD_TEAMS WOLFMUX_ORPHAN_STEWARD WOLFMUX_APPROVAL_TIMEOUT WOLFMUX_BRANCH_TEMPLATE
WOLFMUX_DISK_GUARD WOLFMUX_DISK_MIN_GB WOLFMUX_LINK_NODE_MODULES WOLFMUX_AUTO_PRUNE WOLFMUX_AUTO_RECLAIM WOLFMUX_RESTORE_ON_LIMIT
WOLFMUX_SPLASH WOLFMUX_NOTIFY WOLFMUX_LAYOUT WOLFMUX_TERMINAL
WOLFMUX_NUDGE_TYPE WOLFMUX_NUDGE_LEAD_IDLE WOLFMUX_NUDGE_COLLISION_CHECK WOLFMUX_HUMAN_PANE_TYPING WOLFMUX_LEAD_WAKE WOLFMUX_WATCH_FOCUS_MAX
WOLFMUX_INBOX_APPROVAL_TYPE WOLFMUX_INBOX_APPROVAL_GRACE WOLFMUX_INBOX_STALL_NOTIFY WOLFMUX_HUMAN
WOLFMUX_CONTEXT_WARN WOLFMUX_CONTEXT_ROTATE WOLFMUX_WORKER_CONTEXT WOLFMUX_WORKER_COMPACT_WINDOW
WOLFMUX_LEAD_CONTEXT WOLFMUX_CONTEXT_EXCLUDE WOLFMUX_CONTEXT_ROOM WOLFMUX_STALL_AFTER"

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

# Variables that can move the Kimi Code CLI off the membership's OAuth login: another endpoint or
# OAuth host, extra headers, and KIMI_MODEL_* (with KIMI_MODEL_NAME set the CLI builds a provider of
# its own from them, with an API key). The CLI does not read KIMI_API_KEY or KIMI_BASE_URL from the
# shell (it takes them from config.toml); they are on the list so no tool it starts inherits them.
# The Anthropic and OpenAI lists ride along: nothing a Kimi agent starts may bill those either.
# KIMI_CODE_HOME is not on it: like CODEX_HOME it only moves the data root, and doctor follows it.
WOLFMUX_KIMI_CODE_PROVIDER_VARS="
KIMI_API_KEY
KIMI_BASE_URL
KIMI_CODE_BASE_URL
KIMI_CODE_OAUTH_HOST
KIMI_CODE_CUSTOM_HEADERS
$WOLFMUX_CLAUDE_PROVIDER_VARS
$WOLFMUX_CODEX_PROVIDER_VARS
"
WOLFMUX_KIMI_CODE_PROVIDER_PREFIXES="KIMI_MODEL_ $WOLFMUX_CLAUDE_PROVIDER_PREFIXES $WOLFMUX_CODEX_PROVIDER_PREFIXES"

# Subcommands of `claude` that do not start a model session; --model and
# --append-system-prompt are not injected in front of them.
WOLFMUX_CLAUDE_SUBCOMMANDS="agents attach auth auto-mode doctor gateway import install logs mcp plugin plugins project respawn rm setup-token stop kill ultrareview update upgrade"

# The provider table. Last of the variable section on purpose: the loop below reads it.
# shellcheck source=providers.sh
. "$(dirname "${BASH_SOURCE[0]}")/providers.sh"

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

# wolfmux_load_config — take allow-listed KEY=value settings from the config file.
# The file is parsed, never sourced, and an already-set environment variable wins.
wolfmux_load_config() {
  local file="${WOLFMUX_HOME:-$HOME/.config/wolfmux}/config" line key value allowed
  [ -r "$file" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in "" | \#*) continue ;; esac
    case "$line" in *=*) ;; *) continue ;; esac
    key="${line%%=*}"
    value="${line#*=}"
    key="${key//[[:space:]]/}"
    value="${value#"${value%%[![:space:]]*}"}"
    value="${value%"${value##*[![:space:]]}"}"
    for allowed in $WOLFMUX_CONFIG_KEYS; do
      if [ "$key" = "$allowed" ] && [ -z "${!key+x}" ]; then
        export "$key=$value"
      fi
    done
  done <"$file"
}

wolfmux_scrub_codex_env() {
  local name
  for name in $(wolfmux_list_set_vars "$WOLFMUX_CODEX_PROVIDER_VARS" "$WOLFMUX_CODEX_PROVIDER_PREFIXES"); do
    unset "$name"
  done
}

wolfmux_scrub_kimi_code_env() {
  local name
  for name in $(wolfmux_list_set_vars "$WOLFMUX_KIMI_CODE_PROVIDER_VARS" "$WOLFMUX_KIMI_CODE_PROVIDER_PREFIXES"); do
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

# Resolve the Kimi Code CLI: explicit override, PATH, then where its installer puts it.
wolfmux_resolve_kimi_code() {
  local candidate
  for candidate in "${WOLFMUX_KIMI_CODE_BIN:-}" "$(command -v kimi 2>/dev/null || true)" "$HOME/.kimi-code/bin/kimi"; do
    if [ -n "$candidate" ] && [ -x "$candidate" ]; then
      printf '%s\n' "$candidate"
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

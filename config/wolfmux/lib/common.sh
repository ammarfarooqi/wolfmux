#!/bin/bash
# common.sh — output helpers, validation, tool lookup, model table, project resolution.
# Compatible with macOS /bin/bash 3.2 (no associative arrays, no mapfile, no ${var,,}).

WOLFMUX_VERSION="1.34.0"
WOLFMUX_HOME="${WOLFMUX_HOME:-$HOME/.config/wolfmux}"
WOLFMUX_DATA="${WOLFMUX_DATA:-$HOME/.wolfmux}"
# The folders a worker may write outside its own worktree: lib/guard.sh lets an Edit or Write land
# there, and lib/policy.sh (t106, check-path) refuses any of them as a folder for contract checks.
# One list, so the two cannot drift. An array set here: nothing in the environment can set it.
WORKER_WRITE_ROOTS=(/private/tmp /tmp /private/var/folders /var/folders "$HOME/.claude")
# This project was first called "ai-team". A team started under that name keeps
# running on a tmux server with the old socket name until its last session ends;
# teamctl follows it there (tm_adopt_legacy_server) unless a socket was chosen explicitly.
if [ -z "${WOLFMUX_TMUX_SOCKET:-}" ]; then
  WOLFMUX_TMUX_SOCKET="wolfmux"
  WOLFMUX_ADOPT_LEGACY="${WOLFMUX_ADOPT_LEGACY:-1}"
fi
WOLFMUX_LEGACY_SOCKET="${WOLFMUX_LEGACY_SOCKET:-ai-team}"
WOLFMUX_OWN_SOCKET="$WOLFMUX_TMUX_SOCKET" # what we go back to once the old-name server has ended
WOLFMUX_BIN_DIR="${WOLFMUX_BIN_DIR:-$HOME/bin}"
WOLFMUX_WINDOW="team"
WOLFMUX_LEAD_ROLE="lead"

# --- output ------------------------------------------------------------------
if [ -t 2 ]; then
  _C_RED=$'\033[31m' _C_YEL=$'\033[33m' _C_GRN=$'\033[32m' _C_DIM=$'\033[2m' _C_BLD=$'\033[1m' _C_OFF=$'\033[0m'
else
  _C_RED="" _C_YEL="" _C_GRN="" _C_DIM="" _C_BLD="" _C_OFF=""
fi

# A closed pipe (`teamctl spawn ... | head -1`) must not turn finished work into
# an error exit under `set -e`.
say() { printf '%s\n' "$*" 2>/dev/null || true; }
info() { printf '%s\n' "$*" >&2; }
warn() { printf '%swarning:%s %s\n' "$_C_YEL" "$_C_OFF" "$*" >&2; }
die() {
  printf '%steamctl:%s %s\n' "$_C_RED" "$_C_OFF" "$1" >&2
  exit "${2:-1}"
}
# teamctl_on_exit — the EXIT trap. Releases the project lock, and never lets a crash pass in
# silence: set -e ends teamctl on the first failing command, and when that command was killed
# by a signal (SIGPIPE: exit 141) nothing had printed a word (issue #86). Ctrl-C (130) is you,
# a hangup (129) is a closed terminal: `destroy` run inside the team it ends closes its own pane.
teamctl_on_exit() {
  local rc=$?
  lock_release 2>/dev/null || true
  if [ "$rc" -gt 128 ] && [ "$rc" -ne 130 ] && [ "$rc" -ne 129 ]; then
    printf '%steamctl:%s stopped unexpectedly (exit %s: signal %s) in: teamctl %s\nIt ended before it finished: check what it had done (teamctl status), then report this line.\n' \
      "$_C_RED" "$_C_OFF" "$rc" "$((rc - 128))" "${TEAMCTL_ARGS:-}" >&2 2>/dev/null || true
  fi
}
# die_usage "<message>" — wrong invocation (exit 64, EX_USAGE)
die_usage() {
  printf '%steamctl:%s %s\n' "$_C_RED" "$_C_OFF" "$1" >&2
  exit 64
}

# t93: a command that takes no positional word refuses a stray one, exit 64, before it does anything.
#   no_stray_word <command> [<value-option>...] -- <the command's arguments>
# Words that start with - are options; a value-option eats the word after it.
no_stray_word() {
  local cmd="$1" vopts=" " v
  shift
  while [ "$#" -gt 0 ] && [ "$1" != "--" ]; do vopts="$vopts$1 "; shift; done
  [ "$#" -gt 0 ] && shift
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --)
        [ "$#" -gt 1 ] && die_usage "too many words: $cmd has no sub-commands (teamctl help $cmd)"
        break
        ;;
      -*)
        v="${1%%=*}"
        case "$vopts" in *" $v "*) [ "$v" = "$1" ] && [ "$#" -gt 1 ] && shift ;; esac
        ;;
      *) die_usage "too many words: $cmd has no sub-commands (teamctl help $cmd)" ;;
    esac
    shift
  done
}

now_iso() { date -u +%Y-%m-%dT%H:%M:%SZ; }
now_stamp() { date +%Y%m%d-%H%M%S; }
now_epoch() { date +%s; }

# --- tools -------------------------------------------------------------------
# find_tool <name> [fallback path...] — PATH first, then known install locations,
# because a pane or an agent's shell may carry a shorter PATH than your terminal.
find_tool() {
  local name="$1" found candidate
  shift
  found="$(command -v "$name" 2>/dev/null || true)"
  if [ -n "$found" ]; then
    printf '%s\n' "$found"
    return 0
  fi
  for candidate in "$@"; do
    if [ -x "$candidate" ]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  return 1
}

# tool_path <name> [more files...] — where a command line tool of the user's is, for a TEXT about it
# ("installed", "not found"): an executable file in PATH, then in the folders its installers use,
# then one of the given files. The server that the Mac app starts has a fixed PATH without the
# folders of the user (on purpose: lib/checks.sh, CHECKS_PATH), so PATH alone would call a tool in
# ~/.local/bin missing. It only looks: nothing is run, and PATH stays as it is. Do not use it to
# choose what a proof runs (_wm_fixed below). Returns 1 when the tool is in none of these places,
# which does not prove that it is nowhere.
tool_path() {
  local name="$1" rest="${PATH:-}:" folder file
  shift
  while [ -n "$rest" ]; do
    folder="${rest%%:*}"
    rest="${rest#*:}"
    case "$folder" in /*) ;; *) continue ;; esac
    if [ -f "$folder/$name" ] && [ -x "$folder/$name" ]; then
      printf '%s\n' "$folder/$name"
      return 0
    fi
  done
  # A pattern that matches no file stays as it is, and is then no file.
  for file in "$HOME/.local/bin/$name" "$HOME/bin/$name" "$HOME/.claude/local/$name" \
    "$HOME/.npm-global/bin/$name" "$HOME/.npm-packages/bin/$name" "$HOME/.npm/bin/$name" \
    "${NVM_DIR:-$HOME/.nvm}/versions/node"/*/bin/"$name" \
    "$HOME/.volta/bin/$name" "$HOME/.bun/bin/$name" \
    "/opt/homebrew/bin/$name" "/usr/local/bin/$name" "$@"; do
    if [ -f "$file" ] && [ -x "$file" ]; then
      printf '%s\n' "$file"
      return 0
    fi
  done
  return 1
}

# --- the tools the proofs depend on (t58 #2) ------------------------------------------------
# find_tool above follows the caller's PATH: right for running git or a fake tmux in a suite, wrong
# for a proof, where `PATH=<dir with a fake tmux or awk>:$PATH teamctl accept ...` would answer the
# proof's questions. Every tool a proof calls (the pane proof here, lib/operator.sh, lib/policy.sh)
# is the absolute path found ONCE in this fixed list of directories, never the caller's PATH. The
# list is assigned here, not taken from the environment. Same user, not a sandbox: what this stops
# is one environment variable, not a program that rewrites these files.
WOLFMUX_FIXED_PATH="/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"
# _wm_fixed <var> <tool> — sets <var> to the first <dir>/<tool> of WOLFMUX_FIXED_PATH that is an
# executable file, empty when none is. No fork (printf -v).
_wm_fixed() {
  local d IFS=:
  printf -v "$1" '%s' ""
  for d in $WOLFMUX_FIXED_PATH; do
    if [ -f "$d/$2" ] && [ -x "$d/$2" ]; then
      printf -v "$1" '%s' "$d/$2"
      return 0
    fi
  done
  return 1
}
_wm_fixed WM_AWK awk || true
_wm_fixed WM_PS ps || true
_wm_fixed WM_JQ jq || true
_wm_fixed WM_TMUX tmux || true
_wm_fixed WM_SQLITE3 sqlite3 || true
_wm_fixed WM_PERL perl || true
_wm_fixed WM_STAT stat || true
_wm_fixed WM_SHASUM shasum || true

TMUX_BIN="$(find_tool tmux /opt/homebrew/bin/tmux /usr/local/bin/tmux || true)"
GIT_BIN="$(find_tool git /usr/bin/git /opt/homebrew/bin/git || true)"
JQ_BIN="$(find_tool jq /usr/bin/jq /opt/homebrew/bin/jq || true)"
BD_BIN="$(find_tool bd "$HOME/.local/bin/bd" /opt/homebrew/bin/bd /usr/local/bin/bd || true)"

# CC_ROW_JQ — the ONE place that knows Claude Code's transcript rows (ADR-0043 step 2). A jq
# definition: `cc_row` turns one parsed .jsonl row into {k, end, ts, side, text}. Every reader
# (models_turn_idle, stall_of, the prompt-armed wake waiter) maps k to what it needs; none
# reads the format itself. k is one of:
#   ended      {"type":"system","subtype":"turn_duration"}: a turn ended normally
#   interrupt  a user row "[Request interrupted by user]" or "... for tool use]": an Esc
#   answer     an assistant row (end: its stop_reason ends the turn; text: an API error's line)
#   error      an assistant row marked isApiErrorMessage
#   user       a prompt or a tool result
#   command    a user row a typed slash command writes (<command-name> and its kin)
#   meta       a user row marked isMeta
#   other      anything else (a row of a kind this does not know)
# Measured on Claude Code 2.1.337 (2026-12-06): a normal turn ends with turn_duration, an Esc
# writes the interrupt row at once and no turn_duration (ADR-0043, Measurements).
# shellcheck disable=SC2016 # jq source, not shell
CC_ROW_JQ='def cc_row: . as $r |
  (if .type == "system" and .subtype == "turn_duration" then {k: "ended"}
   elif .type == "assistant" then
     {k: (if .isApiErrorMessage == true then "error" else "answer" end),
      end: ((.message.stop_reason // "") as $s | $s == "end_turn" or $s == "stop_sequence"),
      text: ([.message.content[]? | objects | .text? | strings] | join(" ") | split("\n")[0] | .[0:200])}
   elif .type == "user" then
     (if (.message.content | type) == "string" then [.message.content] else [.message.content[]? | objects | .text? | strings] end) as $t |
     (if .isMeta == true then {k: "meta"}
      elif ($t | any(test("^\\[Request interrupted by user( for tool use)?\\]$"))) then {k: "interrupt"}
      elif ((.message.content | type) == "string" and
            (.message.content | test("^\\s*<(command-name|command-message|command-args|local-command-stdout|local-command-stderr)>"))) then {k: "command"}
      else {k: "user"} end)
   else {k: "other"} end)
  | {end: false, text: ""} + . + {ts: ($r.timestamp // ""), side: ($r.isSidechain == true)};'

require_tools() {
  local missing=""
  [ -n "$TMUX_BIN" ] || missing="$missing tmux"
  [ -n "$GIT_BIN" ] || missing="$missing git"
  [ -n "$JQ_BIN" ] || missing="$missing jq"
  [ -z "$missing" ] || die "required tool(s) not found:$missing  (run: teamctl doctor)"
}

# --- validation --------------------------------------------------------------
# Role names end up in branch names, file names and tmux targets.
# Alphabets are spelled out: a range such as [a-z] follows the locale's collation, and
# under en_AU.UTF-8 it matches capitals (a lead once spawned "Riley-pr-reviewer").
_WM_LOWER="abcdefghijklmnopqrstuvwxyz"
_WM_UPPER="ABCDEFGHIJKLMNOPQRSTUVWXYZ"
_WM_DIGITS="0123456789"

# valid_role — a NEW role: lowercase letters, digits, hyphens, at most 32
valid_role() {
  case "$1" in
    "" | *[!${_WM_LOWER}${_WM_DIGITS}-]* | -* | *-) return 1 ;;
  esac
  [ "${#1}" -le 32 ]
}

# known_role_name — may name an agent that already exists. Capitals are tolerated here
# (older versions let them through); anything that could leave the registry directory
# or disturb a line typed into a pane is not.
known_role_name() {
  case "$1" in
    "" | *[!${_WM_LOWER}${_WM_UPPER}${_WM_DIGITS}-]* | -* | *-) return 1 ;;
  esac
  [ "${#1}" -le 64 ]
}

# require_role_arg <word> — a role named on the command line: "role", or "<team>.<role>" as the
# protocol writes every agent. Sets ROLE_ARG to the bare role (callers: role="$ROLE_ARG" after it)
# and ROLE_ARG_TEAM to the team part, empty for a bare word. load_project then checks that team
# against the one the command works on (_role_arg_team_check): the caller's own team is the same
# thing as the bare role, another team is an error that says how to reach it (#109).
ROLE_ARG="" ROLE_ARG_TEAM="" ROLE_ARG_WORD=""
require_role_arg() {
  ROLE_ARG="" ROLE_ARG_TEAM="" ROLE_ARG_WORD=""
  [ -n "${1:-}" ] || die_usage "missing <role>"
  case "$1" in
    *.*)
      valid_team_name "${1%%.*}" || die_usage "invalid role '$1': $(team_name_error "${1%%.*}")"
      known_role_name "${1#*.}" || die_usage "invalid role '$1' (<role> or <team>.<role>; the role is letters, digits and '-')"
      ROLE_ARG_TEAM="${1%%.*}" ROLE_ARG="${1#*.}"
      ;;
    *)
      known_role_name "$1" || die_usage "invalid role '$1' (letters, digits and '-')"
      ROLE_ARG="$1"
      ;;
  esac
  ROLE_ARG_WORD="$1"
}

# _role_arg_team_check — after load_project: a "<team>.<role>" word must name the team the command
# works on (the default one is called "default" here, as in identity_split).
_role_arg_team_check() {
  [ -n "${ROLE_ARG_TEAM:-}" ] && [ -n "${TEAM:-}" ] || return 0
  [ "$ROLE_ARG_TEAM" != "$TEAM" ] || return 0
  die_usage "'$ROLE_ARG_WORD' is a role of team '$ROLE_ARG_TEAM', but this command works on team '$TEAM'. To act on that team: teamctl --team $ROLE_ARG_TEAM ${TEAMCTL_COMMAND:-<command>} $ROLE_ARG ...  (the bare role '$ROLE_ARG' means the role of the team you are in)"
}

# human_name_is <name> — 0 when this is the name of the human: "human", WOLFMUX_HUMAN as it counts now, or
# the one saved in the config file, whatever the case. The store takes mail from that name for the human's.
human_name_is() {
  local saved=""
  if declare -F config_stored >/dev/null; then saved="$(config_stored WOLFMUX_HUMAN)" || saved=""; fi
  printf '%s\n' human "${WOLFMUX_HUMAN:-human}" "$saved" | /usr/bin/grep -qixF -e "$1"
}

require_new_role_arg() {
  [ -n "${1:-}" ] || die_usage "missing <role>"
  valid_role "$1" || die_usage "invalid role '$1' (use lowercase letters, digits and '-', max 32 chars)"
  ! human_name_is "$1" || die_usage "'$1' is the name of the human (WOLFMUX_HUMAN), so no agent may have it; choose another role name"
}

# A ticket key ends up in a branch name (teamctl spawn --ticket AFD-1844), so it is kept
# to an alphabet git and every hook we know of accept. Capitals are the norm for Jira keys.
valid_ticket() {
  case "$1" in
    "" | *[!${_WM_LOWER}${_WM_UPPER}${_WM_DIGITS}_-]* | -* | *-) return 1 ;;
  esac
  [ "${#1}" -le 64 ]
}

# Bead ids are echoed into a pane, so keep them to a harmless alphabet.
valid_bead_id() {
  case "$1" in
    "" | *[!${_WM_LOWER}${_WM_UPPER}${_WM_DIGITS}._-]*) return 1 ;;
  esac
  [ "${#1}" -le 64 ]
}

# --- model table (the only place that knows which CLI serves which model) -----
# model_info <key> — sets MODEL_KEY MODEL_ID MODEL_LAUNCHER MODEL_LABEL MODEL_FAMILY MODEL_BILLING
# MODEL_CONTEXT MODEL_SOURCE
# A model is a key from this table, or "claude:<model id>" / "codex:<model id>" for any
# other model of those two subscriptions. (GLM: the Coding Plan covers only the two ids
# behind glm53 and flash, so there is no "glm:<id>".) Every other provider of the provider
# table (lib/providers.sh) is a key of its own, and "<key>:<model id>" where the provider
# lets you name the model. MODEL_BILLING: subscription (Claude, ChatGPT), plan (a coding plan
# with a quota) or metered (every token is billed: off unless WOLFMUX_METERED=on).
valid_model_id() {
  case "$1" in
    "" | *[!${_WM_LOWER}${_WM_UPPER}${_WM_DIGITS}._\[\]-]*) return 1 ;;
  esac
  [ "${#1}" -le 64 ]
}

# valid_provider_model_id <provider> <id>: valid_model_id, except that OpenRouter's ids are
# vendor/model (deepseek/deepseek-v4-pro) and a saved preset is @preset/<slug>. Exactly one
# slash, a non-empty name on each side, an @ only as the first character, nothing that could
# climb a path. Still only these characters, so it is safe in a file name only after the slash is
# replaced: the places that build file names from a model id keep using valid_model_id.
valid_provider_model_id() {
  case "$1" in
    openrouter)
      case "$2" in
        "" | */ | /* | *//* | *..* | *[!${_WM_LOWER}${_WM_UPPER}${_WM_DIGITS}._\[\]/@-]*) return 1 ;;
        *@*) case "$2" in @*) ;; *) return 1 ;; esac ;;
      esac
      case "$2" in */*/*) return 1 ;; esac
      [ "${#2}" -le 64 ]
      ;;
    *) valid_model_id "$2" ;;
  esac
}

# _model_info_provider <key>: "<provider>" or "<provider>:<model id>" for a provider of the
# table other than glm. Returns 1 for anything else, so a typo is refused before anything is created.
_model_info_provider() {
  local provider="${1%%:*}" model_id=""
  [ -n "$provider" ] && [ "$provider" != "glm" ] || return 1
  case " $WOLFMUX_PROVIDERS " in *" $provider "*) ;; *) return 1 ;; esac
  wolfmux_provider_info "$provider" || return 1
  if [ "$1" != "$provider" ]; then
    [ "$PROVIDER_PINNABLE" = "1" ] || return 1
    model_id="${1#*:}"
    valid_provider_model_id "$provider" "$model_id" || return 1
  fi
  MODEL_ID="$model_id" MODEL_LAUNCHER="claude-$provider" MODEL_FAMILY="claude" MODEL_BILLING="$PROVIDER_BILLING"
  MODEL_LABEL="${model_id:-$PROVIDER_LABEL}"
}

# The four keys whose meaning moves with Claude Code's releases (fable, opus, sonnet, haiku)
# are resolved by lib/models.sh: MODEL_ID is the id an agent started on them gets, and the
# label is derived from that id ("Opus 5.5"), never kept in a table here. MODEL_SOURCE says
# where the id came from (a config pin, today's probe, the built-in id). No network call:
# the probe runs only where an agent starts (models_refresh, before its record is written).
case "${BASH_SOURCE[0]}" in */*) _wm_lib_dir="${BASH_SOURCE[0]%/*}" ;; *) _wm_lib_dir="." ;; esac
# shellcheck source=models.sh
. "$_wm_lib_dir/models.sh"
unset _wm_lib_dir

model_info() {
  MODEL_KEY="$1" MODEL_ID="" MODEL_BILLING="subscription" MODEL_CONTEXT="" MODEL_SOURCE=""
  case "$1" in
    fable | opus | sonnet | haiku)
      MODEL_LAUNCHER="claude-$1" MODEL_FAMILY="claude"
      models_alias_info "$1" || return 1
      ;;
    claude:*)
      valid_model_id "${1#claude:}" || return 1
      models_label_of "${1#claude:}"
      MODEL_ID="${1#claude:}" MODEL_LAUNCHER="claude-fable" MODEL_LABEL="$MODELS_LABEL" MODEL_FAMILY="claude" MODEL_SOURCE="pinned at spawn"
      ;;
    codex:*)
      valid_model_id "${1#codex:}" || return 1
      MODEL_ID="${1#codex:}" MODEL_LAUNCHER="codex-astra" MODEL_LABEL="${1#codex:}" MODEL_FAMILY="codex"
      ;;
    astra)
      MODEL_ID="gpt-6.3-astra" MODEL_LAUNCHER="codex-astra" MODEL_LABEL="GPT-6.3 Astra" MODEL_FAMILY="codex"
      ;;
    sol)
      MODEL_ID="gpt-6.2-sol" MODEL_LAUNCHER="codex-astra" MODEL_LABEL="GPT-6.2 Sol" MODEL_FAMILY="codex"
      ;;
    glm53)
      # The window is the glm provider row's, not a second number kept in step by hand:
      # whoever updates PROVIDER_CONTEXT when Z.ai changes it does not also have to know
      # this line exists.
      wolfmux_provider_info glm || return 1
      MODEL_LAUNCHER="claude-glm" MODEL_LABEL="GLM-5.3" MODEL_FAMILY="claude" MODEL_BILLING="plan" MODEL_CONTEXT="$PROVIDER_CONTEXT"
      ;;
    flash)
      wolfmux_provider_info glm || return 1
      MODEL_LAUNCHER="claude-glm-flash" MODEL_LABEL="GLM-5.3 Flash" MODEL_FAMILY="claude" MODEL_BILLING="plan" MODEL_CONTEXT="$PROVIDER_CONTEXT"
      ;;
    *) _model_info_provider "$1" ;;
  esac
}

# model_context_window <model-key> — the context window, in tokens, that status shows a share of.
# A provider of the table declares its own (PROVIDER_CONTEXT); a key of the model table above
# declares its own (MODEL_CONTEXT): for fable, opus, sonnet and haiku that is the window the
# probe's answer declared (lib/models.sh; 1M for all four on 2026-10-13, haiku included);
# a model id that ends in [1m] means 1M. Anything else — a
# pinned claude:<id>/codex:<id> without the [1m] marker, astra, an unrecognised key — has no
# known window: this prints nothing and returns 1, so the caller shows tokens with no share
# rather than a percentage of a number nobody declared.
model_context_window() {
  local key="$1" provider="${1%%:*}"
  case " $WOLFMUX_PROVIDERS " in
    *" $provider "*)
      # The row's declared window holds for every id of that provider, pinned or not
      # (glm has no pinned ids; its keys are glm53 and flash, handled below).
      if [ "$key" = "$provider" ] || _model_info_provider "$key" 2>/dev/null; then
        if wolfmux_provider_info "$provider" 2>/dev/null; then
          printf '%s\n' "$PROVIDER_CONTEXT"
          return 0
        fi
      fi
      ;;
  esac
  model_info "$key" 2>/dev/null || return 1
  if [ -n "$MODEL_CONTEXT" ]; then
    printf '%s\n' "$MODEL_CONTEXT"
    return 0
  fi
  case "${MODEL_ID:-}" in
    *\[1m\]) printf '1048576\n'; return 0 ;;
  esac
  return 1
}

# What usage lines and "unknown model" errors list: the fixed keys, then whatever the provider
# table holds (so a new provider is named everywhere without editing a string).
WOLFMUX_MODEL_KEYS="glm53 flash fable opus sonnet haiku astra sol"
for _wm_provider in $WOLFMUX_PROVIDERS; do
  [ "$_wm_provider" = "glm" ] || WOLFMUX_MODEL_KEYS="$WOLFMUX_MODEL_KEYS $_wm_provider"
done
WOLFMUX_MODEL_KEYS="$WOLFMUX_MODEL_KEYS claude:<model-id> codex:<model-id>"
for _wm_provider in $WOLFMUX_PROVIDERS; do
  [ "$_wm_provider" = "glm" ] && continue
  if wolfmux_provider_info "$_wm_provider" && [ "$PROVIDER_PINNABLE" = "1" ]; then
    WOLFMUX_MODEL_KEYS="$WOLFMUX_MODEL_KEYS $_wm_provider:<model-id>"
  fi
done
unset _wm_provider

# require_metered_ok, after model_info: a metered model (every token is billed to a prepaid
# balance) is refused unless the owner's config file says WOLFMUX_METERED=on (wolfmux_metered_on).
# The environment never counts: an agent could put a variable in front of one command, and the
# pane a spawned agent runs in gets its environment from the tmux server, not from that command.
require_metered_ok() {
  [ "$MODEL_BILLING" = "metered" ] || return 0
  wolfmux_metered_on && return 0
  # An agent gets no recipe. The worktree guard refuses a worker's Edit and Write on the
  # owner's config, but not a shell command it runs, and printing the exact line to put
  # there is the nudge that turns a guard into a suggestion.
  [ -z "${TEAM_ROLE:-}" ] || die "'$MODEL_KEY' is metered: every token is billed to a prepaid balance, not to a plan or a subscription, so it is off. Only the machine's owner switches it on, in the owner's own config file; an agent does not decide that. Ask the owner." 77
  die "'$MODEL_KEY' is metered: every token is billed to a prepaid balance, not to a plan or a subscription, so it is off. Only the owner switches it on (an agent does not decide that): put WOLFMUX_METERED=on in $(wolfmux_owner_config_label). An environment variable does not count." 77
}

# launcher_path <key> — WOLFMUX_LAUNCHER_<KEY> overrides the default (used by tests).
launcher_path() {
  local key="$1" upper override
  model_info "$key" || return 1
  case "$key" in
    claude:* | codex:*) upper="$(printf '%s' "$MODEL_FAMILY" | tr '[:lower:]' '[:upper:]')" ;; # claude:<id> / codex:<id>
    *:*) upper="$(printf '%s' "${key%%:*}" | tr '[:lower:]' '[:upper:]')" ;;                    # <provider>:<id>
    *) upper="$(printf '%s' "$key" | tr '[:lower:]' '[:upper:]')" ;;
  esac
  eval "override=\"\${WOLFMUX_LAUNCHER_${upper}:-}\""
  if [ -n "$override" ]; then
    printf '%s\n' "$override"
  else
    printf '%s\n' "$WOLFMUX_BIN_DIR/$MODEL_LAUNCHER"
  fi
}

# --- project + state resolution -------------------------------------------------
# repo_root_of <directory> — main checkout of the repository that holds it, also when
# the directory is a linked worktree that lives outside that checkout (every worker's is).
repo_root_of() {
  local dir="$1" common top
  [ -n "$GIT_BIN" ] && [ -d "$dir" ] || return 1
  common="$("$GIT_BIN" -C "$dir" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || return 1
  case "$common" in
    */.git)
      printf '%s\n' "${common%/.git}"
      ;;
    *)
      top="$("$GIT_BIN" -C "$dir" rev-parse --show-toplevel 2>/dev/null)" || return 1
      printf '%s\n' "$top"
      ;;
  esac
}

# resolve_root — main checkout of the current repository.
resolve_root() {
  if [ -n "${WOLFMUX_ROOT:-}" ] && [ -d "$WOLFMUX_ROOT" ]; then
    printf '%s\n' "$WOLFMUX_ROOT"
    return 0
  fi
  repo_root_of "$PWD"
}

sanitize_name() {
  printf '%s' "$1" | LC_ALL=C tr -c 'A-Za-z0-9_-' '-' | sed -e 's/--*/-/g' -e 's/^-//' -e 's/-$//'
}

project_key() {
  local root="$1" base hash
  base="$(sanitize_name "$(basename "$root")")"
  hash="$(printf '%s' "$root" | shasum -a 256 | cut -c1-6)"
  printf '%s-%s\n' "${base:-project}" "$hash"
}

# load_project — sets ROOT PROJECT_KEY STATE_DIR WORKTREES_DIR, or dies.
# --- teams ---------------------------------------------------------------------
# A project can have several teams, each with its own tmux session, lead, workers, policy
# and arrangement. The first one is called "default" and lives where the only team used to
# live, so nothing moves for a project that has one team. A named team lives under teams/.
#
#   state       ~/.wolfmux/state/<project>/                     default
#               ~/.wolfmux/state/<project>/teams/<team>/        named
#   worktrees   ~/.wolfmux/worktrees/<project>/<role>-<stamp>   default
#               ~/.wolfmux/worktrees/<project>/teams/<team>/<role>-<stamp>
#   branches    ai/<role>-<stamp>  ·  ai/<team>/<role>-<stamp>   (the default branch template;
#               a team can name its workers' branches differently: teamctl policy branch-template)
#   Beads name  <role>             ·  <team>.<role>       (all teams share the project's Beads)
#
# A worker can also be given a worktree in ANOTHER repository (teamctl spawn --repo <path>):
# its worktree, branch and base live there, under ~/.wolfmux/worktrees/<that repo>/teams/<team>/,
# and its record says which repository that is. Everything else about the team is unchanged.
WOLFMUX_DEFAULT_TEAM="default"

# A team's name is part of its tmux session, its branches and its Beads names, so it is kept
# to a harmless alphabet; the length is only there so that a slip of the hand is not a name.
WOLFMUX_TEAM_NAME_MAX=50

valid_team_name() {
  case "$1" in
    "" | *[!${_WM_LOWER}${_WM_DIGITS}-]* | -* | *-) return 1 ;;
  esac
  [ "${#1}" -le "$WOLFMUX_TEAM_NAME_MAX" ]
}

# team_name_error <name>: why valid_team_name refused it, for every command alike
team_name_error() {
  if [ "${#1}" -gt "$WOLFMUX_TEAM_NAME_MAX" ]; then
    printf "invalid team name '%s': it is %s characters, max %s\n" "$1" "${#1}" "$WOLFMUX_TEAM_NAME_MAX"
  else
    printf "invalid team name '%s' (lowercase letters, digits and '-', not at either end, max %s)\n" "$1" "$WOLFMUX_TEAM_NAME_MAX"
  fi
}

# team_identity <team> <role> — what an agent is called in Beads
team_identity() {
  if [ "$1" = "$WOLFMUX_DEFAULT_TEAM" ]; then printf '%s\n' "$2"; else printf '%s.%s\n' "$1" "$2"; fi
}

# identity_norm [<project>:]<identity> — the one normal form two identities are compared in: the
# form team_identity writes ("default.lead" -> "lead", "fe.lead" stays), a "<project>:" prefix
# kept as it is. The CTO home stores another project's default-team agent as p1:default.lead,
# which never equalled team_identity's bare "lead" (review round 3 item 1). Prints it.
identity_norm() {
  local p="" id="${1:-}"
  case "$id" in *:*) p="${id%%:*}:" id="${id#*:}" ;; esac
  [ -n "$id" ] || { printf '%s\n' "$p"; return 0; }
  case "$id" in
    *.*) [ "${id%%.*}" != "$WOLFMUX_DEFAULT_TEAM" ] || id="${id#*.}" ;;
  esac
  printf '%s%s\n' "$p" "$id"
}

# identity_split <identity> — sets ID_TEAM and ID_ROLE ("review.backend" -> review, backend)
identity_split() {
  case "$1" in
    *.*) ID_TEAM="${1%%.*}" ID_ROLE="${1#*.}" ;;
    *) ID_TEAM="$WOLFMUX_DEFAULT_TEAM" ID_ROLE="$1" ;;
  esac
}

# team_paths <team> — point STATE_DIR and WORKTREES_DIR at one team of the loaded project
team_paths() {
  TEAM="$1"
  if [ "$TEAM" = "$WOLFMUX_DEFAULT_TEAM" ]; then
    STATE_DIR="$PROJECT_STATE"
    WORKTREES_DIR="$PROJECT_TREES"
  else
    STATE_DIR="$PROJECT_STATE/teams/$TEAM"
    WORKTREES_DIR="$PROJECT_TREES/teams/$TEAM"
  fi
}

# team_list — teams of the loaded project that have agents on record or a session running
team_list() {
  local dir name keep_team="${TEAM:-}" keep_state="${STATE_DIR:-}" keep_trees="${WORKTREES_DIR:-}"
  for name in "$WOLFMUX_DEFAULT_TEAM" $(for dir in "$PROJECT_STATE"/teams/*/; do [ -d "$dir" ] && basename "$dir"; done 2>/dev/null); do
    valid_team_name "$name" || continue
    team_paths "$name"
    if [ -n "$(reg_list 2>/dev/null)" ] || tm_session_exists "$(session_name_for_project)" 2>/dev/null; then printf '%s\n' "$name"; fi
  done
  TEAM="$keep_team" STATE_DIR="$keep_state" WORKTREES_DIR="$keep_trees"
}

# caller_team — the team of the agent running this command: the pane it runs in decides,
# WOLFMUX_TEAM (exported into every agent) otherwise. Empty = you, at your own terminal.
caller_team() {
  local team=""
  if [ -n "${TMUX_PANE:-}" ] && [ -n "$TMUX_BIN" ] && tm_inside_team_server; then
    team="$(tmx display-message -p -t "$TMUX_PANE" '#{@wolfmux_team}' 2>/dev/null || true)"
  fi
  [ -n "$team" ] || team="${WOLFMUX_TEAM:-}"
  printf '%s\n' "$team"
}

# --- the pane proof: is this process really the agent it says it is? ----------------------
# An agent's identity is its environment (TEAM_ROLE, WOLFMUX_TEAM, BEADS_ACTOR, TMUX_PANE), and
# everything an agent starts inherits that environment. On 2026-10-19 the comms lead was sent to
# the background (/bg): Claude Code turned its pane into the agent view, the agent view started
# Claude's daemon from inside the pane, and every background chat the daemon started carried the
# lead's whole environment. Three chats acted as the comms lead for two days. Their process tree
# was chat -> `claude bg-pty-host` -> `claude daemon run` -> pid 1: the pane's own process was not
# among their parents. That is the proof: a process is an agent only while it runs inside that
# agent's pane, so the pane's process is the process itself or one of its ancestors.
#
# Like caller_role, this is a cooperative check and not a security boundary (every agent is your
# macOS user). It stops a chat that inherited an identity by accident from acting on it.
#
# t58 #3: no proof reads WOLFMUX_PS_BIN any more. That variable, with tests/fake-ps on disk, let one
# environment variable graft a process tree. It is kept for the views only (teamctl status, doctor,
# memory status), which decide nothing. The proof's process table comes from _identity_ps_table, a
# function: a suite that loads the libraries overrides it, as lib/operator.sh's seams are; a
# separate teamctl process cannot be given one (bin/teamctl runs under bash -p, which does not
# import exported functions).
WOLFMUX_PS_BIN="${WOLFMUX_PS_BIN:-/bin/ps}" # views only (see above): never a proof

# _identity_ps_table — "<pid> <ppid>" for every process, from the fixed ps
_identity_ps_table() { "${WM_PS:-/bin/ps}" -axo pid=,ppid= 2>/dev/null; }

# identity_pid_in_tree <pid> — 0 when <pid> is this process or one of its ancestors. ONE ps call
# for the whole table, walked in awk, at most 64 hops, stopping at pid 1.
identity_pid_in_tree() {
  local table
  case "${1:-}" in "" | *[!0-9]*) return 1 ;; esac
  [ -n "${WM_AWK:-}" ] || return 1
  table="$(_identity_ps_table)" || true
  [ -n "$table" ] || return 1
  printf '%s\n' "$table" | "$WM_AWK" -v cur="$$" -v want="$1" '
    NF >= 2 { parent[$1] = $2 }
    END {
      for (hop = 0; hop <= 64; hop++) {
        if (cur + 0 == want + 0) exit 0
        if (cur + 0 <= 1 || !(cur in parent)) exit 1
        cur = parent[cur]
      }
      exit 1
    }'
}

# --- the record the tool wrote (t58 #1) ---------------------------------------------------------
# The role used to be the pane option @ai_role, which any tmux client of the same user can set
# (`tmux set -p @ai_role lead` from a worker's pane, or from a check through the Wolfmux socket).
# Now the role is what the registry says: the record that spawn, start or restart wrote for that
# pane (lib/agents.sh reg_bind_pane: pane_id, pane_pid, and pane_started, the start time of the
# pane's process as ps prints it). A pane no record names has no role. Two records naming one
# pane, a record whose pid is not the pane's process now, or whose start time is not that
# process's, are refused. restart (and so rotation, which restarts through cmd_restart) writes the
# new pid and start time, because respawn-pane starts a new process in the same pane; stop clears
# them (an empty pane_pid then fails closed until a restart). Same user, not
# a sandbox: a process that writes ~/.wolfmux can still forge the registry (a documented limit);
# what is gone is the one tmux command. A record from before this release (no pane_pid and no
# pane_started key) is bound once at the first proven call from its pane (_identity_upgrade_bind).

# _identity_pane_read <pane> — "<pane pid>|<@wolfmux_team>|<@wolfmux_root>|<session>": ONE read,
# from the fixed tmux (WM_TMUX) on the team's socket. A function: the suites override it.
_identity_pane_read() {
  [ -n "${WM_TMUX:-}" ] || return 1
  "$WM_TMUX" -L "$WOLFMUX_TMUX_SOCKET" display-message -p -t "$1" '#{pane_pid}|#{@wolfmux_team}|#{@wolfmux_root}|#{session_name}' 2>/dev/null </dev/null
}

# _identity_started <pid> — that process's start time as `ps -o lstart=` prints it, spaces
# squeezed; empty when there is no such process. reg_bind_pane writes the same form.
_identity_started() {
  local s
  case "${1:-}" in "" | *[!0-9]*) return 0 ;; esac
  s="$(LC_ALL=C "${WM_PS:-/bin/ps}" -o lstart= -p "$1" 2>/dev/null)" || s=""
  set -f
  # shellcheck disable=SC2086
  set -- $s
  set +f
  printf '%s\n' "$*"
}

# _process_runs <pid> [<start time in UTC> [<start time, local form>]] — 0 while that process still runs, or when that cannot
# be told. Its start time tells it from a later process with the same number. In UTC: the local form changes with the
# caller's time zone. A record from before pane_started_utc has the local form only. Every time zone is a multiple of 15
# minutes away from UTC, so other seconds or other minutes within the quarter of an hour are another process; the same
# ones may be this one. A process that has ended and that its parent has not collected (a zombie) does not run.
_process_runs() {
  local now was="${3:-}"
  case "$1" in "" | 0* | *[!0-9]*) return 1 ;; esac # no process is 0, and `kill 0` ends the caller's own group
  now="$(export TZ=UTC; _identity_started "$1")"
  [ -n "$now" ] || { kill -0 "$1" 2>/dev/null; return; }
  case "$("${WM_PS:-/bin/ps}" -o stat= -p "$1" 2>/dev/null)" in Z*) return 1 ;; esac
  if [ -n "${2:-}" ]; then [ "$now" = "$2" ]; return; fi
  [[ "$was" =~ :([0-9][0-9]):([0-9][0-9])\  ]] || return 0
  was="$((10#${BASH_REMATCH[1]} % 15)):${BASH_REMATCH[2]}"
  [[ "$now" =~ :([0-9][0-9]):([0-9][0-9])\  ]] || return 0
  [ "$was" = "$((10#${BASH_REMATCH[1]} % 15)):${BASH_REMATCH[2]}" ]
}

# agent_processes <role> — every process of the role that still runs, one "<pid> <start time in UTC>" per line: the one on
# its record, and those a restart left behind (field left_behind, "<pid> <start>;<pid> <start>", see reg_bind_pane)
agent_processes() {
  local pid utc one left
  pid="$(reg_field "$1" pane_pid 2>/dev/null || true)"
  if _process_runs "$pid" "$(reg_field "$1" pane_started_utc 2>/dev/null || true)" "$(reg_field "$1" pane_started 2>/dev/null || true)"; then
    utc="$(export TZ=UTC; _identity_started "$pid")"
    if [ -n "$utc" ] || kill -0 "$pid" 2>/dev/null; then printf '%s %s\n' "$pid" "$utc"; fi # it may have just ended
  fi
  left="$(reg_field "$1" left_behind 2>/dev/null || true)"
  while [ -n "$left" ]; do
    one="${left%%;*}"
    case "$left" in *";"*) left="${left#*;}" ;; *) left="" ;; esac
    if _process_runs "${one%% *}" "${one#* }"; then printf '%s\n' "$one"; fi
  done
}

# agent_process_alive <role> — 0 while a process of the role still runs, or when that cannot be told; AGENT_LIVE_PID names it
agent_process_alive() {
  AGENT_LIVE_PID="$(agent_processes "$1")"
  AGENT_LIVE_PID="${AGENT_LIVE_PID%% *}"
  [ -n "$AGENT_LIVE_PID" ]
}

# _identity_state_dir <root> <team> — the team's state directory under WOLFMUX_DATA, named the way
# load_project and team_paths name it, with the fixed tools only
_identity_state_dir() {
  local base hash team="${2:-$WOLFMUX_DEFAULT_TEAM}"
  [ -n "$1" ] && [ -n "${WM_SHASUM:-}" ] || return 1
  valid_team_name "$team" || return 1
  base="$(printf '%s' "${1##*/}" | LC_ALL=C /usr/bin/tr -c 'A-Za-z0-9_-' '-' | /usr/bin/sed -e 's/--*/-/g' -e 's/^-//' -e 's/-$//')"
  hash="$(printf '%s' "$1" | "$WM_SHASUM" -a 256)"
  hash="${hash:0:6}"
  if [ "$team" = "$WOLFMUX_DEFAULT_TEAM" ]; then
    printf '%s/state/%s-%s\n' "$WOLFMUX_DATA" "${base:-project}" "$hash"
  else
    printf '%s/state/%s-%s/teams/%s\n' "$WOLFMUX_DATA" "${base:-project}" "$hash" "$team"
  fi
}

# _identity_records <state dir> <pane> — "<role>|<pane_pid>|<pane_started>" per record of that
# team whose pane_id is <pane>; nothing when none is (or there are no records)
_identity_records() {
  local f any=0
  [ -n "${WM_JQ:-}" ] || return 1
  for f in "$1"/agents/*.json; do
    if [ -f "$f" ]; then any=1 && break; fi
  done
  [ "$any" = 1 ] || return 0
  "$WM_JQ" -r --arg p "$2" 'select(type == "object" and .pane_id == $p and $p != "")
    | "\(input_filename | split("/") | last | rtrimstr(".json"))|\(if has("pane_pid") or has("pane_started") then (.pane_pid // "") else "@old" end)|\(.pane_started // "")"' "$1"/agents/*.json 2>/dev/null
}

# _identity_upgrade_bind <state dir> <role> <pid> <started> — an upgrade from a release before pane
# records (t58 #1): the record of <role> names its pane but has NO pane_pid and NO pane_started key
# at all, so it was written before this release (reg_bind_pane always writes both keys, empty or
# not). identity_in_own_pane calls this once the rest of the proof held (the pane's process is this
# process or one of its ancestors, the session matches): it writes the pane's pid and start time
# into the record, once, with one event pane_bound_on_upgrade. A record that has either key is
# never touched here, so a record of this release is never rebound this way. The fixed jq only;
# the write is a temp file and a rename. Never fails the caller.
_identity_upgrade_bind() {
  local f="$1/agents/$2.json" tmp
  [ -n "${WM_JQ:-}" ] && [ -f "$f" ] || return 0
  tmp="$f.bind.$$"
  "$WM_JQ" -e --arg p "$3" --arg s "$4" --arg t "$(/bin/date -u +%Y-%m-%dT%H:%M:%SZ)" '
    if type == "object" and (has("pane_pid") or has("pane_started") | not)
    then .pane_pid = $p | .pane_started = $s | .updated_at = $t else error("bound") end' "$f" >"$tmp" 2>/dev/null &&
    /bin/mv -f "$tmp" "$f" || { /bin/rm -f "$tmp"; return 0; }
  "$WM_JQ" -cn --arg ts "$(/bin/date -u +%Y-%m-%dT%H:%M:%SZ)" --arg role "$2" --arg d "pane ${TMUX_PANE:-?} pid $3 started $4 (a record written before pane records)" \
    '{ts: $ts, type: "pane_bound_on_upgrade", role: $role, by: $role, detail: $d}' >>"$1/events.jsonl" 2>/dev/null || true
}

# identity_in_own_pane <role> [<session>] — 0 when this process runs inside <role>'s own pane:
#   · $TMUX_PANE is set and is a pane of the team's tmux server (tm_inside_team_server),
#   · ONE read of that pane gives its pid, its team, its project root and its session; exactly
#     one record of that team names this pane and gives the role (an empty <role>: whichever
#     agent's it is), and the session matches when one is given (the team's session),
#   · the pane's process is the one the record names: same pid, same start time (t58 #1),
#   · and that process is this process or one of its ancestors (identity_pid_in_tree).
# @ai_role is not read: it is a label for the views, anybody's to set. Says why in IDENTITY_WHY
# when it answers 1. What the read found stays in IDENTITY_PANE_ROLE (the record's role; empty
# when no record names the pane), IDENTITY_SESSION and IDENTITY_TEAM (the session's @wolfmux_team).
identity_in_own_pane() {
  local role="${1:-}" want_session="${2:-}" got pid root dir recs n rec_pid rec_started upgrade
  IDENTITY_WHY="" IDENTITY_PANE_ROLE="" IDENTITY_SESSION="" IDENTITY_TEAM="" IDENTITY_ROOT=""
  if [ -z "${TMUX_PANE:-}" ]; then
    IDENTITY_WHY="no TMUX_PANE"
    return 1
  fi
  if [ -z "${WM_TMUX:-}" ] || ! tm_inside_team_server; then
    IDENTITY_WHY="TMUX_PANE $TMUX_PANE is not a pane of the team's tmux server"
    return 1
  fi
  # "|" and not a tab: a tab is IFS white space, so an empty field would vanish and shift the
  # rest. Team names cannot hold "|"; the session name, which can, comes last.
  got="$(_identity_pane_read "$TMUX_PANE" || true)"
  if [ -z "$got" ]; then
    IDENTITY_WHY="pane $TMUX_PANE is gone"
    return 1
  fi
  IFS='|' read -r pid IDENTITY_TEAM root IDENTITY_SESSION <<EOF
$got
EOF
  IDENTITY_ROOT="$root" # t80 #7: the project this pane belongs to (its records are checked below)
  dir="$(_identity_state_dir "$root" "${IDENTITY_TEAM:-$WOLFMUX_DEFAULT_TEAM}")" || dir=""
  recs=""
  [ -z "$dir" ] || recs="$(_identity_records "$dir" "$TMUX_PANE")" || recs=""
  n=0
  [ -z "$recs" ] || n="$(printf '%s\n' "$recs" | /usr/bin/wc -l | /usr/bin/tr -d ' ')"
  if [ "$n" = 0 ]; then
    IDENTITY_WHY="pane $TMUX_PANE is no agent's pane (no record of team ${IDENTITY_TEAM:-$WOLFMUX_DEFAULT_TEAM} names it)"
    return 1
  fi
  if [ "$n" != 1 ]; then
    IDENTITY_WHY="pane $TMUX_PANE is named by $n records of team ${IDENTITY_TEAM:-$WOLFMUX_DEFAULT_TEAM}; refused until one of them is restarted"
    return 1
  fi
  IFS='|' read -r IDENTITY_PANE_ROLE rec_pid rec_started <<EOF
$recs
EOF
  # A record from before pane records (no pane_pid / pane_started key): bound once below, after
  # the rest of the proof held (_identity_upgrade_bind), so running agents keep their role across
  # the upgrade without a restart.
  upgrade=""
  if [ "$rec_pid" = "@old" ]; then
    rec_pid="$pid" rec_started="$(_identity_started "$pid")"
    upgrade=1
  fi
  if [ -z "$rec_pid" ] || [ -z "$rec_started" ]; then
    IDENTITY_WHY="the record of $IDENTITY_PANE_ROLE names pane $TMUX_PANE but not its process: restart it once (teamctl restart $IDENTITY_PANE_ROLE --continue)"
    return 1
  fi
  if [ "$rec_pid" != "$pid" ]; then
    IDENTITY_WHY="pane $TMUX_PANE runs pid ${pid:-?}, and the record of $IDENTITY_PANE_ROLE says pid $rec_pid"
    return 1
  fi
  if [ "$(_identity_started "$pid")" != "$rec_started" ]; then
    IDENTITY_WHY="pane $TMUX_PANE's process $pid did not start when the record of $IDENTITY_PANE_ROLE says ($rec_started)"
    return 1
  fi
  if [ -n "$role" ] && [ "$IDENTITY_PANE_ROLE" != "$role" ]; then
    IDENTITY_WHY="pane $TMUX_PANE is $IDENTITY_PANE_ROLE's, not $role's"
    return 1
  fi
  if [ -n "$want_session" ] && [ "$IDENTITY_SESSION" != "$want_session" ]; then
    IDENTITY_WHY="pane $TMUX_PANE is in session $IDENTITY_SESSION, not the team's session $want_session"
    return 1
  fi
  if ! identity_pid_in_tree "$pid"; then
    IDENTITY_WHY="this process does not run in pane $TMUX_PANE (pid ${pid:-?} is not among its parents)"
    return 1
  fi
  [ -z "$upgrade" ] || _identity_upgrade_bind "$dir" "$IDENTITY_PANE_ROLE" "$pid" "$rec_started"
  return 0
}

# identity_refused_log <role> <reason> — one event_log line `identity-refused`, at most once a
# minute per role (a stamp file in the team's state directory). Never fails. Needs STATE_DIR.
identity_refused_log() {
  local stamp last now
  [ -n "${STATE_DIR:-}" ] && [ -d "$STATE_DIR" ] || return 0
  stamp="$STATE_DIR/.identity-refused.$1"
  now="$(now_epoch)"
  last="$(/bin/cat "$stamp" 2>/dev/null || printf '0')"
  case "$last" in "" | *[!0-9]*) last=0 ;; esac
  [ $((now - last)) -ge 60 ] || return 0
  printf '%s\n' "$now" >"$stamp" 2>/dev/null || true
  EVENT_BY="not-in-its-pane" event_log identity-refused "$1" "$2" 2>/dev/null || true
  return 0
}

# load_project [any] — the repository, then the team. Which team: --team, else the caller's
# own, else the only one there is. With several and none named, a command has to be told;
# "any" is for the commands that can show all of them (TEAM stays empty).
load_project() {
  _load_project_team "$@" || return $?
  _role_arg_team_check
}

_load_project_team() {
  local wanted teams count
  ROOT="$(resolve_root)" || {
    if type anywhere_no_repo_die >/dev/null 2>&1; then anywhere_no_repo_die; fi
    die "not inside a git repository (teams need git worktrees). cd into your project first."
  }
  PROJECT_KEY="$(project_key "$ROOT")"
  PROJECT_STATE="$WOLFMUX_DATA/state/$PROJECT_KEY"
  PROJECT_TREES="$WOLFMUX_DATA/worktrees/$PROJECT_KEY"
  wanted="${WOLFMUX_TEAM_ARG:-}"
  [ -n "$wanted" ] || wanted="$(caller_team)"
  # release 5 (P13): a CTO agent in a granted project acts on that project's default team
  if [ "$wanted" = cto ] && [ -z "${WOLFMUX_TEAM_ARG:-}" ] && type cto_is_home >/dev/null 2>&1 && ! cto_is_home "$ROOT"; then wanted=""; fi
  if [ -n "$wanted" ]; then
    valid_team_name "$wanted" || die_usage "$(team_name_error "$wanted")"
    team_paths "$wanted"
    # t58 #4: a command that changes something does not run against a team that does not exist
    # (no state folder). `teamctl close t5 -r x --team zz` used to load an empty team zz with
    # nothing on and skip the proof the real team asks for. start creates a team: not listed.
    if [ -n "${WOLFMUX_TEAM_ARG:-}" ] && [ "$wanted" != "$WOLFMUX_DEFAULT_TEAM" ] && [ ! -d "$STATE_DIR" ] &&
      [ -n "${TEAMCTL_COMMAND:-}" ] && case " $TEAMCTL_TEAM_MUST_EXIST " in *" $TEAMCTL_COMMAND "*) true ;; *) false ;; esac; then
      die "there is no team '$wanted' in this project, so 'teamctl $TEAMCTL_COMMAND' was not run. Teams: $(team_list | tr '\n' ' ')" 1
    fi
    return 0
  fi
  teams="$(team_list | tr '\n' ' ')"
  count="$(printf '%s' "$teams" | wc -w | tr -d ' ')"
  case "$count" in
    0) team_paths "$WOLFMUX_DEFAULT_TEAM" ;;
    1) team_paths "${teams% }" ;;
    *)
      if [ "${1:-}" = "any" ]; then
        team_paths "$WOLFMUX_DEFAULT_TEAM"
        TEAM=""
      else
        die_usage "this project has several teams (${teams% }); say which one: teamctl --team <name> …"
      fi
      ;;
  esac
}

# load_project_for <address> — t80 step 7 (#100): send, ask and tasks. With no --team and no team
# of the caller's own (the human at a terminal), an address <team>.<role> loads <team>, which must
# be a team of this project (64 otherwise, nothing done). A bare role, an address with ':' and a
# cto.* address the CTO routes keep load_project's own rule. TEAM is never left empty.
load_project_for() {
  local addr="${1:-}" t
  if [ -z "${WOLFMUX_TEAM_ARG:-}" ] && [ -z "$(caller_team)" ]; then
    case "$addr" in
      *:*) ;;
      *.*)
        t="${addr%%.*}"
        valid_team_name "$t" || die_usage "$(team_name_error "$t")"
        if ! { [ "$t" = cto ] && type cto_route_target >/dev/null 2>&1 && cto_route_target "$addr"; }; then
          # TEAMCTL_COMMAND empty: the existence check is the one below (64, an address), not
          # load_project's for a --team the caller typed (exit 1).
          WOLFMUX_TEAM_ARG="$t" TEAMCTL_COMMAND="" load_project
          team_list | grep -qx -- "$t" ||
            die_usage "there is no team '$t' in this project, so nothing was done. Teams: $(team_list | tr '\n' ' ')"
          return 0
        fi
        ;;
    esac
  fi
  load_project
}

ensure_state_dirs() {
  /bin/mkdir -p "$STATE_DIR/agents" "$STATE_DIR/nudge" "$WORKTREES_DIR"
  /bin/chmod 700 "$WOLFMUX_DATA" 2>/dev/null || true
}

# short_path <abs> — $HOME-relative for display
short_path() {
  case "$1" in
    "$HOME"/*) printf '~/%s\n' "${1#"$HOME"/}" ;;
    *) printf '%s\n' "$1" ;;
  esac
}

confirm() {
  local prompt="$1" answer
  [ -t 0 ] || return 1
  printf '%s [y/N] ' "$prompt" >&2
  read -r answer || return 1
  case "$answer" in y | Y | yes | YES) return 0 ;; *) return 1 ;; esac
}

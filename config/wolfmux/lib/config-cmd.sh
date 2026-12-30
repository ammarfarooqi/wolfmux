#!/bin/bash
# config-cmd.sh — teamctl config: read and change the owner config file, ~/.config/wolfmux/config.
# The Mac app's Settings window writes through this command and never touches the file itself.
#
#   list, get    anyone; they change nothing
#   set, unset   the human only (lib/owner-proof.sh), for every option
#
# The names are WOLFMUX_CONFIG_KEYS (lib/provider-env.sh) and nothing else. A value is data: it is
# checked against the option's own rule, written as one line, and never run or sourced. Provider keys
# are no options: they stay in the macOS Keychain, and nothing here reads or prints them.

_config_usage="usage: teamctl config list [--json] | get <name> [--json] | set <name> <value> | unset <name>"

config_file() { printf '%s\n' "$WOLFMUX_HOME/config"; }

config_known() {
  local key
  for key in $WOLFMUX_CONFIG_KEYS; do [ "$1" != "$key" ] || return 0; done
  return 1
}

# config_is_protected <name> — 0 when changing it needs the owner's proof and a reviewed path. Every
# option of this file is: each one reaches every team on the machine.
config_is_protected() { config_known "$1"; }

# config_policy_of <name> — the policy this option is the machine-wide default of, or nothing
config_policy_of() {
  case "$1" in
    WOLFMUX_LEAD_MODEL | WOLFMUX_LEAD_PERMISSIONS | WOLFMUX_WORKER_PERMISSIONS | WOLFMUX_WORKER_SPAWN | \
      WOLFMUX_WORKER_ISOLATION | WOLFMUX_LEAD_TEAMS | WOLFMUX_ORPHAN_STEWARD | WOLFMUX_DISK_GUARD | \
      WOLFMUX_DISK_MIN_GB | WOLFMUX_LINK_NODE_MODULES | WOLFMUX_AUTO_PRUNE | WOLFMUX_AUTO_RECLAIM | \
      WOLFMUX_RESTORE_ON_LIMIT | WOLFMUX_WORKER_CONTEXT | WOLFMUX_LEAD_CONTEXT | WOLFMUX_CONTEXT_EXCLUDE | \
      WOLFMUX_BRANCH_TEMPLATE | WOLFMUX_HUMAN_PANE_TYPING | WOLFMUX_LEAD_WAKE)
      printf '%s\n' "${1#WOLFMUX_}" | /usr/bin/tr 'A-Z_' 'a-z-'
      ;;
  esac
}

# config_spec <name> — sets CFG_KIND, CFG_RULE, CFG_DEFAULT, CFG_WHEN. Kinds:
#   words <a|b|c>        one of these words
#   int <min> <max>      a whole number, no leading zero (the readers fall back on one)
#   policy <key>         what `teamctl policy <key>` accepts (policy_valid)
#   model <provider>     a model id
#   percent, window, context, name, app, logins: see _config_fits
# CFG_WHEN is an extra sentence about when a change counts, only where the code was read for it.
config_spec() {
  local policy provider up
  CFG_KIND="" CFG_RULE="" CFG_DEFAULT="" CFG_WHEN=""
  policy="$(config_policy_of "$1")"
  if [ -n "$policy" ]; then
    CFG_KIND=policy CFG_RULE="$policy"
    CFG_DEFAULT="$(unset "$1"; policy_default "$policy")"
    [ "$policy" = orphan-steward ] || [ "$policy" = lead-model ] || CFG_WHEN="A team with its own value (teamctl policy) keeps that value."
    [ "$policy" != lead-wake ] || CFG_WHEN="$CFG_WHEN A lead that is waiting for a notice uses it from its next wait."
    return 0
  fi
  case "$1" in
    WOLFMUX_METERED) _config_spec_is words "on|off" off ;;
    WOLFMUX_MAP_GITHUB) _config_spec_is words "on|off" off "$CONFIG_MAP_NOW" ;;
    WOLFMUX_MAP_GITHUB_LOGINS) _config_spec_is logins "" "" "$CONFIG_MAP_NOW" ;;
    WOLFMUX_MODEL_POLICY) _config_spec_is words "latest|pinned" latest ;;
    WOLFMUX_FABLE_MODEL | WOLFMUX_OPUS_MODEL | WOLFMUX_SONNET_MODEL | WOLFMUX_HAIKU_MODEL | WOLFMUX_ASTRA_MODEL)
      _config_spec_is model claude "" "$CONFIG_AT_START" ;;
    WOLFMUX_APPROVAL_TIMEOUT) _config_spec_is int "1 86400" 600 ;;
    WOLFMUX_SPLASH) _config_spec_is words "on|off" on "A team's session takes it at its next start or attach." ;;
    WOLFMUX_SPLASH_SECONDS) _config_spec_is int "1 60" 3 ;;
    WOLFMUX_NOTIFY) _config_spec_is words "all|lead|off" all ;;
    WOLFMUX_LAYOUT) _config_spec_is words "lead-left|lead-top|tiled" lead-left "A team with its own layout (teamctl layout) keeps it." ;;
    WOLFMUX_TERMINAL) _config_spec_is app "" "" ;;
    WOLFMUX_NUDGE_TYPE) _config_spec_is words "off|workers|detached-lead|all" detached-lead ;;
    WOLFMUX_NUDGE_LEAD_IDLE) _config_spec_is int "0 86400" 300 ;;
    WOLFMUX_NUDGE_COLLISION_CHECK) _config_spec_is words "1|0" 1 ;;
    WOLFMUX_WATCH_FOCUS_MAX) _config_spec_is int "0 86400" 0 "$CONFIG_AT_WAIT" ;;
    WOLFMUX_WATCH_QUIET) _config_spec_is int "0 86400" 120 "$CONFIG_AT_WAIT" ;;
    WOLFMUX_WAKE_KEY_QUIET) _config_spec_is int "1 86400" 30 "$CONFIG_AT_WAIT" ;;
    WOLFMUX_WAKE_FAIL_BACKOFF) _config_spec_is int "1 1800" 60 "$CONFIG_AT_WAIT" ;;
    WOLFMUX_INBOX_APPROVAL_TYPE) _config_spec_is words "grace|never|always" grace ;;
    WOLFMUX_INBOX_APPROVAL_GRACE) _config_spec_is int "0 3600" 20 ;;
    WOLFMUX_INBOX_STALL_NOTIFY) _config_spec_is words "on|off" on ;;
    WOLFMUX_INBOX_STALL_NOTIFY_DEBOUNCE) _config_spec_is int "0 86400" 120 ;;
    WOLFMUX_HUMAN) _config_spec_is name "" human ;;
    WOLFMUX_CONTEXT_WARN) _config_spec_is percent "" 60 ;;
    WOLFMUX_CONTEXT_ROTATE) _config_spec_is percent "" 80 ;;
    WOLFMUX_WORKER_COMPACT_WINDOW) _config_spec_is window "" "" "$CONFIG_AT_START" ;;
    WOLFMUX_CONTEXT_ROOM) _config_spec_is int "1 999999999" 150000 "$CONFIG_AT_START" ;;
    WOLFMUX_STALL_AFTER) _config_spec_is int "1 86400" 300 ;;
    WOLFMUX_CLOCK_REVIEW_REMIND | WOLFMUX_CLOCK_HUMAN_REMIND) _config_spec_is int "1 10080" 30 ;;
    WOLFMUX_CLOCK_REVIEW_ESCALATE) _config_spec_is int "1 10080" 60 ;;
    WOLFMUX_CLOCK_*_REMIND) _config_spec_is int "1 10080" 20 ;;
    WOLFMUX_CLOCK_*_ESCALATE) _config_spec_is int "1 10080" 40 ;;
    WOLFMUX_OFFLOAD) _config_spec_is words "on|off" on ;;
    WOLFMUX_OFFLOAD_MIN) _config_spec_is int "500 1000000" 4000 ;;
    WOLFMUX_OFFLOAD_LOG_MAX) _config_spec_is int "100000 1000000000" 52428800 ;;
    WOLFMUX_HISTORY_KEEP) _config_spec_is int "1 1000" 30 ;;
    WOLFMUX_HISTORY_DAYS) _config_spec_is int "1 3650" 30 ;;
    WOLFMUX_RESTORE_MAX_LOAD) _config_spec_is int "1 1000" 20 ;;
    WOLFMUX_RESTORE_MIN_FREE) _config_spec_is int "0 95" 25 ;;
    *)
      for provider in $WOLFMUX_PROVIDERS; do
        up="$(printf '%s' "$provider" | /usr/bin/tr 'a-z' 'A-Z')"
        case "$1" in "WOLFMUX_${up}_"*) wolfmux_provider_info "$provider" || return 1 ;; *) continue ;; esac
        case "$1" in
          *_AUTH_MODE) _config_spec_is words "helper|env" helper "$CONFIG_AT_START" ;;
          *_CONTEXT) _config_spec_is context "$provider" "$PROVIDER_CONTEXT" "$CONFIG_AT_START" ;;
          *_FAST_MODEL) _config_spec_is model "$provider" "$PROVIDER_FAST_MODEL" "$CONFIG_AT_START" ;;
          *_MODEL) _config_spec_is model "$provider" "$PROVIDER_MAIN_MODEL" "$CONFIG_AT_START" ;;
          *) return 1 ;;
        esac
        return 0
      done
      return 1
      ;;
  esac
}
CONFIG_AT_START="An agent takes it when it starts; one that runs now keeps what it has."
CONFIG_AT_WAIT="A lead that is waiting for a notice uses it from its next wait."
CONFIG_MAP_NOW="A running Map takes it at once."
_config_spec_is() { CFG_KIND="$1" CFG_RULE="$2" CFG_DEFAULT="$3" CFG_WHEN="${4:-}"; }

# config_accepts — what the option of the last config_spec takes, for a sentence
config_accepts() {
  case "$CFG_KIND" in
    words) printf 'one of: %s\n' "${CFG_RULE//|/, }" ;;
    int) printf 'a whole number from %s to %s, with no leading zero\n' "${CFG_RULE% *}" "${CFG_RULE#* }" ;;
    policy) policy_choices "$CFG_RULE" ;;
    model) printf 'a model id: letters, digits and . _ - [ ], at most 64 characters%s\n' \
      "$([ "$CFG_RULE" != openrouter ] || printf ' (vendor/model or @preset/name)')" ;;
    percent) printf 'a whole number from 1 to 99, or off\n' ;;
    window) printf 'a whole number from 100000 to 1000000, or off\n' ;;
    context) printf 'a whole number of tokens from 1000 to 10000000%s\n' "$([ "$CFG_RULE" != glm ] || printf ', or 1m')" ;;
    name) printf 'a name of letters, digits and _ -, not starting with -, at most 64 characters, that no team or agent has\n' ;;
    app) printf 'iterm, terminal, or the name of an application (letters, digits, spaces and . _ -)\n' ;;
    logins) printf 'owner/name=login, more of them separated by a comma without a space, each repository once, at most 1000 characters\n' ;;
  esac
}

_config_int() { # <value> <min> <max>
  case "$1" in "" | *[!0-9]* | 0?*) return 1 ;; esac
  [ "${#1}" -le 10 ] && [ "$1" -ge "$2" ] && [ "$1" -le "$3" ]
}

# _config_fits <value> — by the rule of the last config_spec. No line break or other control
# character, and no blank at either end, in any kind: the reader takes one line and trims it.
_config_fits() {
  case "$1" in "" | *[[:cntrl:]]* | [[:space:]]* | *[[:space:]]) return 1 ;; esac
  [ "${#1}" -le 1000 ] || return 1
  case "$CFG_KIND" in
    words) case "$1" in *"|"*) return 1 ;; esac; case "|$CFG_RULE|" in *"|$1|"*) return 0 ;; esac; return 1 ;;
    int) _config_int "$1" "${CFG_RULE% *}" "${CFG_RULE#* }" ;;
    policy) policy_valid "$CFG_RULE" "$1" >/dev/null 2>&1 ;;
    model) valid_provider_model_id "$CFG_RULE" "$1" ;;
    percent) [ "$1" = off ] || _config_int "$1" 1 99 ;;
    window) [ "$1" = off ] || _config_int "$1" 100000 1000000 ;;
    context) { [ "$CFG_RULE" = glm ] && [ "$1" = 1m ]; } || _config_int "$1" 1000 10000000 ;;
    name) case "$1" in -* | *[!${_WM_LOWER}${_WM_UPPER}${_WM_DIGITS}_-]*) return 1 ;; esac; [ "${#1}" -le 64 ] && _config_human_free "$1" ;;
    app) case "$1" in -* | .* | *[!${_WM_LOWER}${_WM_UPPER}${_WM_DIGITS}._\ -]*) return 1 ;; esac; [ "${#1}" -le 64 ] ;;
    logins) _config_logins "$1" ;;
    *) return 1 ;;
  esac
}

_config_github_name() { # <owner or login>
  case "$1" in "" | [-_]* | *[!${_WM_LOWER}${_WM_UPPER}${_WM_DIGITS}_-]*) return 1 ;; esac
  [ "${#1}" -le 39 ]
}

# _config_logins <value> — owner/name=login, separated by commas; GitHub ignores the case of a repository.
# map/github.py reads the value with the same rules.
_config_logins() {
  local rest="$1," pair repo name seen=","
  while [ -n "$rest" ]; do
    pair="${rest%%,*}" rest="${rest#*,}"
    case "$pair" in */*=*) ;; *) return 1 ;; esac
    repo="${pair%%=*}" name="${pair%%=*}" name="${name#*/}"
    _config_github_name "${repo%%/*}" && _config_github_name "${pair#*=}" || return 1
    case "$name" in "" | . | .. | *[!${_WM_LOWER}${_WM_UPPER}${_WM_DIGITS}._-]*) return 1 ;; esac
    [ "${#name}" -le 100 ] || return 1
    repo="$(printf '%s' "$repo" | /usr/bin/tr 'A-Z' 'a-z')"
    case "$seen" in *",$repo,"*) return 1 ;; esac
    seen="$seen$repo,"
  done
}

# _config_human_free <name> — 0 when no agent goes by this name. The store, ask and the mail take whoever
# is called WOLFMUX_HUMAN for the human, so a role, a team or a "<team>.<role>" would speak as you. The
# agents and teams of every project on this machine count, whatever the case of the letters.
_config_human_free() {
  local low record state="$WOLFMUX_DATA/state"
  low="$(printf '%s' "$1" | /usr/bin/tr 'A-Z' 'a-z')"
  case "$low" in *.* | lead | cto | team | "$WOLFMUX_DEFAULT_TEAM") return 1 ;; esac
  # records that cannot be read are no proof that the name is free
  [ ! -e "$state" ] || { [ -r "$state" ] && [ -x "$state" ]; } || return 1
  ! for record in "$state"/*/agents/*.json "$state"/*/teams/*/agents/*.json "$state"/*/teams/*/; do
    [ -e "$record" ] || continue
    record="${record%/}"
    record="${record##*/}"
    printf '%s\n' "${record%.json}"
  done | /usr/bin/tr 'A-Z' 'a-z' | /usr/bin/grep -xF -e "$low" >/dev/null
}

# config_stored <name> — the value the file gives, never the environment's; 1 when the file has none
config_stored() {
  local file read
  file="$(config_file)"
  # the metered gate reads the owner's own file and no other (lib/providers.sh wolfmux_metered_on)
  [ "$1" != WOLFMUX_METERED ] || file="$(wolfmux_owner_config)" || return 1
  read="$(unset "$1" WOLFMUX_CONFIG_LOADED; wolfmux_config_read "$file" "$1"; printf '%s' "$WOLFMUX_CONFIG_READ")"
  [ -n "$read" ] || return 1
  printf '%s\n' "${read#*=}"
}

# config_state <name> — sets CFG_SAVED (the file's value, or empty), CFG_SET (true|false), CFG_SOURCE
# (default|file|env) and CFG_VALUE (what teamctl uses now). Needs config_spec of the same name.
config_state() {
  local copy
  CFG_SAVED="" CFG_SET=false CFG_SOURCE=default CFG_VALUE="$CFG_DEFAULT"
  CFG_SAVED="$(config_stored "$1")" || CFG_SAVED=""
  if [ -n "$CFG_SAVED" ]; then CFG_SET=true CFG_SOURCE=file CFG_VALUE="$CFG_SAVED"; fi
  case "$1" in WOLFMUX_METERED | WOLFMUX_ORPHAN_STEWARD) return 0 ;; esac # never from the environment
  case "$CONFIG_ENV_NAMES" in
    *" $1 "*) copy="CONFIG_ENV_$1"; if [ -n "${!copy}" ]; then CFG_SOURCE=env CFG_VALUE="${!copy}"; fi ;;
  esac
}

# config_env_note — right after wolfmux_load_config, before a module replaces a value with its own
# default: keep what the environment itself gave
config_env_note() {
  local key
  CONFIG_ENV_NAMES="$WOLFMUX_CONFIG_FROM_ENV"
  for key in $CONFIG_ENV_NAMES; do printf -v "CONFIG_ENV_$key" '%s' "${!key}"; done
}

_config_when() { printf 'The next teamctl command and every agent started from now on read the new value.%s\n' "${CFG_WHEN:+ $CFG_WHEN}"; }

# _config_row <name> — one option as fields, each ended by the unit separator. A value may come from a
# hand-written line or the environment: a control character in it is shown as "?", so that it ends no
# field and no row, and such a value is not usable (_config_fits).
_config_row() {
  local usable=true
  config_spec "$1" || die "no rule is known for $1 (lib/config-cmd.sh)" 70
  config_state "$1"
  [ "$CFG_SOURCE" = default ] || _config_fits "$CFG_VALUE" || usable=false
  CFG_VALUE="${CFG_VALUE//[[:cntrl:]]/?}" CFG_SAVED="${CFG_SAVED//[[:cntrl:]]/?}" CFG_DEFAULT="${CFG_DEFAULT//[[:cntrl:]]/?}"
  printf '%s\037' "$1" "$CFG_VALUE" "$CFG_SET" "$CFG_SOURCE" "$CFG_SAVED" "$CFG_DEFAULT" \
    "$(if config_is_protected "$1"; then echo true; else echo false; fi)" "$usable" "$CFG_KIND" "$CFG_RULE" "$(config_accepts)" "$(_config_when)"
  printf '\n'
}

CONFIG_ROW_JQ='split("\u001f") | {name: .[0], value: .[1], set: (.[2] == "true"), source: .[3], saved: (if .[2] == "true" then .[4] else null end),
  default: .[5], protected: (.[6] == "true"), usable: (.[7] == "true"), type: .[8],
  choices: (if .[8] == "words" then (.[9] | split("|")) else null end),
  min: (if .[8] == "int" then (.[9] | split(" ")[0] | tonumber) else null end),
  max: (if .[8] == "int" then (.[9] | split(" ")[1] | tonumber) else null end),
  policy: (if .[8] == "policy" then .[9] else null end), accepts: .[10], takes_effect: .[11]}'

_config_list() {
  local key
  case "${1:-}" in
    --json)
      for key in $WOLFMUX_CONFIG_KEYS; do _config_row "$key"; done |
        "$JQ_BIN" -R "$CONFIG_ROW_JQ" | "$JQ_BIN" -s --arg file "$(config_file)" '{file: $file, options: .}'
      ;;
    "")
      say "Settings in $(config_file). An environment variable of the same name wins over the file."
      for key in $WOLFMUX_CONFIG_KEYS; do _config_row "$key"; done | "$JQ_BIN" -R -r "$CONFIG_ROW_JQ"' |
        "\(.name)  \(if .value == "" then "(none)" else .value end)  [\(
          if .source == "env" then "set in the environment, which wins over the file" + (if .set then " (file: \(.saved))" else "" end)
          elif .set then "set" else "default" end)\(if .protected then ", protected" else "" end)\(if .usable then "" else ", not a value Wolfmux accepts" end)]"'
      ;;
    *) die "$_config_usage" 64 ;;
  esac
}

# _config_pair_ok <name> <value> — two settings only count as a pair: the later time must be above the
# earlier one, or the readers drop both (lib/clock.sh _clock_pair, lib/recall.sh). <value> is what
# <name> would have. Sets CFG_PAIR_WHY.
_config_pair_ok() {
  local low high other a b
  case "$1" in
    WOLFMUX_CONTEXT_WARN | WOLFMUX_CONTEXT_ROTATE) low=WOLFMUX_CONTEXT_WARN high=WOLFMUX_CONTEXT_ROTATE ;;
    WOLFMUX_CLOCK_HUMAN_REMIND) return 0 ;;
    WOLFMUX_CLOCK_*) low="${1%_*}_REMIND" high="${1%_*}_ESCALATE" ;;
    *) return 0 ;;
  esac
  if [ "$1" = "$low" ]; then other="$high"; else other="$low"; fi
  config_spec "$other" && config_state "$other"
  b="${CFG_SAVED:-$CFG_DEFAULT}"
  _config_fits "$b" || b="$CFG_DEFAULT"
  if [ "$1" = "$low" ]; then a="$2"; else a="$b" b="$2"; fi
  config_spec "$1"
  if [ "$a" = off ] || [ "$b" = off ] || [ "$b" -gt "$a" ]; then return 0; fi
  CFG_PAIR_WHY="$high ($b) must be above $low ($a), or Wolfmux ignores both; change $other first"
  return 1
}

# config_name_ok <name> — 0 when a command may change this name at all: only what the list knows. Never a
# folder, a socket or a program path; those are not on it.
config_name_ok() { config_known "$1" && config_spec "$1"; }

# config_value_ok <set|unset> <name> <value> — 0 when this change may be written. No question, no write.
# Sets CONFIG_WHY, one sentence, when not.
config_value_ok() {
  CONFIG_WHY=""
  config_name_ok "$2" || { CONFIG_WHY="that is not the name of a setting"; return 1; }
  case "$1" in
    set) _config_fits "$3" || { CONFIG_WHY="$2 takes $(config_accepts)"; return 1; } ;;
    unset) [ -z "${3:-}" ] || { CONFIG_WHY="unset takes no value"; return 1; } ;;
    *) CONFIG_WHY="a setting can be set or unset, nothing else"; return 1 ;;
  esac
  if [ "$1" = set ]; then _config_pair_ok "$2" "$3"; else _config_pair_ok "$2" "$CFG_DEFAULT"; fi ||
    { CONFIG_WHY="$CFG_PAIR_WHY"; return 1; }
  if [ "$2" = WOLFMUX_METERED ] && [ "$(config_file)" != "$(wolfmux_owner_config)" ]; then
    CONFIG_WHY="WOLFMUX_METERED counts only in $(wolfmux_owner_config_label), and this teamctl uses $(config_file)"
    return 1
  fi
}

# config_lock / config_unlock — one writer of the owner config at a time. The lock is the kernel's, on
# an open file (fd 19): it ends with this process, so there is no stale lock to clear.
CONFIG_LOCKED=""
# _config_perl <arguments...> — perl without what the environment may load into it: this process writes
_config_perl() {
  /usr/bin/env -u PERL5OPT -u PERL5LIB -u PERLLIB -u PERL5DB -u PERLIO -u PERL_UNICODE /usr/bin/perl "$@"
}
config_lock() {
  local lock
  lock="$(config_file).lock"
  [ ! -L "$lock" ] && { exec 19<>"$lock"; } 2>/dev/null || { echo "teamctl: cannot open the lock $lock. Nothing was changed." >&2; return 1; }
  _config_perl -e "$CONFIG_LOCK_PERL" -- "$lock" || { exec 19>&-; return 1; }
  CONFIG_LOCKED="$lock"
}
config_unlock() { CONFIG_LOCKED=""; exec 19>&-; }

CONFIG_LOCK_PERL='
use strict; use warnings; use Fcntl qw(:flock :mode);
my ($path) = @ARGV;
sub refuse { print STDERR "teamctl: $_[0]. Nothing was changed.\n"; exit 3 }
open(my $lock, "+<&=", 19) or refuse("cannot use the lock $path ($!)");
my @f = stat($lock); my @p = lstat($path);
refuse("$path is not a plain file of yours") unless @p && S_ISREG($p[2]) && $p[4] == $> && $f[0] == $p[0] && $f[1] == $p[1];
my $tries = 0;
until (flock($lock, LOCK_EX | LOCK_NB)) { refuse("another change of the settings is still running") if ++$tries > 100; select(undef, undef, undef, 0.1); }
'

# config_write_locked <set|unset> <name> <value> [was-unset | was <old value>] — the write. The caller holds the lock and has the
# owner's proof: this asks for NONE, so nothing calls it but _config_change below and
# lib/settings-proof.sh. The value is checked once more here, now that no other writer can change its pair.
# With the last words, the file must still give that value (what config_stored prints), or no value at
# all; an empty value is not "no value". 0 written; 1 not locked, or not a change that may be made;
# 3 the file cannot be changed safely; 4 the file no longer gives the expected value. Not 0: nothing was
# written, and one sentence says why.
config_write_locked() {
  [ "$CONFIG_LOCKED" = "$(config_file).lock" ] || { echo "teamctl: the settings are not locked. Nothing was changed." >&2; return 1; }
  config_value_ok "$1" "$2" "${3:-}" || { echo "teamctl: $CONFIG_WHY. Nothing was changed." >&2; return 1; }
  case "$#:${4:-}" in
    [23]: | 4:was-unset | 5:was) ;;
    *) echo "teamctl: the expected value was not understood. Nothing was changed." >&2; return 1 ;;
  esac
  _config_perl -MIO::Handle -e "$CONFIG_WRITE_PERL" -- "$(config_file)" "$1" "$2" "${3:-}" "${@:4}"
}

# The write itself, under the lock: read, change the one line, write a new file beside the old one with its mode, and rename. Arguments: file, set|unset,
# name, value, and what config_write_locked was told to expect. It reads a line as lib/config-read.sh does.
CONFIG_WRITE_PERL='
use strict; use warnings; use Fcntl qw(:DEFAULT :mode);
my ($file, $verb, $name, $value, $expect, $old) = @ARGV;
sub refuse { print STDERR "teamctl: $_[0]. Nothing was changed.\n"; exit($_[1] || 3) }
my ($mode, @lines, @before) = (0644);
if (my @s = lstat($file)) {
  refuse("$file is a symbolic link; Wolfmux changes only a real file") if S_ISLNK($s[2]);
  refuse("$file is not a plain file") unless S_ISREG($s[2]);
  refuse("$file belongs to another user") unless $s[4] == $>;
  sysopen(my $in, $file, O_RDONLY | O_NOFOLLOW) or refuse("cannot read $file ($!)");
  @before = stat($in);
  refuse("$file changed while it was opened") unless $before[0] == $s[0] && $before[1] == $s[1];
  $mode = S_IMODE($before[2]);
  binmode $in; @lines = <$in>;
  close($in) or refuse("cannot read $file ($!)");
}
my ($done, $note, $stored, @out) = (0, -1);
for my $old_line (@lines) {
  my $line = $old_line; # a copy: @lines is compared with @out below
  my $key = "";
  if ($line !~ /^#/ && $line =~ /^([^=]*)=/) { ($key = $1) =~ s/\s+//g; }
  if ($key eq $name) {
    unless (defined $stored) { ($stored = $line) =~ s/^[^=]*=\s*//; $stored =~ s/\s+\z//; }
    next if $verb eq "unset" || $done++;
    $line = "$name=$value\n";
  }
  push @out, $line;
  $note = $#out if $line =~ /^#\s*\Q$name\E=/;
}
if (defined $expect) {
  my $same = $expect eq "was" ? defined $stored && $stored eq $old : !defined $stored;
  refuse("$name was changed by someone else in the meantime", 4) unless $same;
}
if ($verb eq "set" && !$done) {
  if ($note >= 0) {
    $out[$note] .= "\n" unless $out[$note] =~ /\n\z/;
    splice(@out, $note + 1, 0, "$name=$value\n");
  } else {
    $out[-1] .= "\n" if @out && $out[-1] !~ /\n\z/;
    push @out, "$name=$value\n";
  }
}
exit 0 if join("", @lines) eq join("", @out);
my $new = "$file.new"; # one name: what a killed writer left is cleared by the next one, under the lock
unlink $new;
sysopen(my $o, $new, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0600) or refuse("cannot write beside $file ($!)");
binmode $o;
my $ok = print {$o} @out;
$ok &&= chmod($mode, $o);
$ok &&= $o->flush && $o->sync;
$ok = 0 unless close($o);
if ($ok) {
  # an editor may have saved meanwhile: it does not take the lock
  my @now = lstat($file);
  my $same = @before ? (@now && $now[1] == $before[1] && $now[7] == $before[7] && $now[9] == $before[9]) : !@now;
  unless ($same) { unlink $new; refuse("$file was changed by another program at the same moment; try again"); }
  $ok = rename($new, $file);
}
unless ($ok) { my $why = $!; unlink $new; refuse("cannot write $file ($why)"); }
'

# _config_log <verb> <name> <value> — one line per change in $WOLFMUX_DATA/config-changes.log
_config_log() {
  /bin/mkdir -p "$WOLFMUX_DATA" 2>/dev/null &&
    (umask 077 && printf '%s\t%s\t%s\t%s\n' "$(/bin/date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" "$2" "$3" >>"$WOLFMUX_DATA/config-changes.log") 2>/dev/null ||
    echo "teamctl: the change was made, but it could not be written to $WOLFMUX_DATA/config-changes.log" >&2
}

_config_change() { # <set|unset> <name> [<value>]
  local verb="$1" name="$2" value="${3:-}" file
  file="$(config_file)"
  config_value_ok "$verb" "$name" "$value" || die "$CONFIG_WHY. Nothing was changed." 64
  owner_setting_proof "$verb" "$name" "$value"
  config_lock || die "the settings were not changed" 73
  config_write_locked "$verb" "$name" "$value" || die "the settings were not changed" 73
  config_unlock
  config_state "$name"
  if [ "$verb" = set ]; then
    [ "$CFG_SAVED" = "$value" ] || die "$file was written, but it now gives $name as '$CFG_SAVED', not '$value'" 74
    say "$name is now $CFG_SAVED (read back from $file)."
  else
    [ "$CFG_SET" = false ] || die "$file was written, but it still gives $name as '$CFG_SAVED'" 74
    say "$name is back to its default: ${CFG_DEFAULT:-(none)} (read back from $file)."
  fi
  _config_log "$verb" "$name" "$value"
  if [ "$CFG_SOURCE" = env ]; then
    say "But your environment sets $name to '$CFG_VALUE', and that wins over the file wherever it is set."
  else
    say "$(_config_when)"
  fi
}

cmd_config() {
  local verb="${1:-}" name="${2:-}"
  [ "$#" -eq 0 ] || shift
  case "$verb" in
    list) [ "$#" -le 1 ] || die "$_config_usage" 64; _config_list "$@"; return ;;
    get) { [ "$#" -eq 1 ] || { [ "$#" -eq 2 ] && [ "$2" = --json ]; }; } || die "$_config_usage" 64 ;;
    set) [ "$#" -eq 2 ] || die "$_config_usage" 64 ;;
    unset) [ "$#" -eq 1 ] || die "$_config_usage" 64 ;;
    *) die "$_config_usage" 64 ;;
  esac
  config_name_ok "$name" || die "that is not the name of a setting; teamctl config list shows them all. Nothing was changed." 64
  case "$verb" in
    get)
      if [ "${2:-}" = --json ]; then _config_row "$name" | "$JQ_BIN" -R "$CONFIG_ROW_JQ"; return; fi
      config_state "$name"
      printf '%s\n' "$CFG_VALUE"
      ;;
    *) _config_change "$verb" "$@" ;;
  esac
}

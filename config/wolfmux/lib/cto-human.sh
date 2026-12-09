# lib/cto-human.sh — release 5 task D: one voice to the human.
#
# When the CTO team exists (lib/cto-registry.sh: cto_exists) and a project is granted to it, the
# CTO team speaks for that project to the human:
#
#   cto_human_send_refused   `teamctl send human` from an agent of a granted project is refused
#                            (exit 77 in cmd_send, hook P7) while the CTO lead runs
#   cto_escalate             the tool's own escalations (release 3 clocks) go to the CTO lead, or to
#                            the human when it does not run, always in the CTO home store
#   cto_inbox_state          the badge and prefix N of a granted project read the home's inbox
#   cto_clock_peers          the CTO team's clock tick scans every granted project (release 3)
#   clock_remote_notice      an idempotent relay of a clock notice along a CTO route (release 3)
#
# Every public function is safe with no CTO, and with none of the other release 5 libraries
# loaded: it returns 1 (or 2 where the plan says the caller then does today's thing), prints
# nothing and writes nothing. Functions of other libraries are called only after `type` finds
# them. The checks of who may act are the same cooperative checks as everywhere else in wolfmux
# (lib/policy.sh): every agent is the same macOS user, so this is not a security boundary.

# _cto_h_have <function>... — 0 when every named function is defined
_cto_h_have() {
  while [ "$#" -gt 0 ]; do
    type "$1" >/dev/null 2>&1 || return 1
    shift
  done
}

# _cto_h_exists — 0 when the CTO team was created once (A's cto_exists), quietly
_cto_h_exists() {
  _cto_h_have cto_exists || return 1
  cto_exists >/dev/null 2>&1
}

# _cto_h_team_json_field <name> — sets CTO_H_VAL to the string value of "<name>" in
# $WOLFMUX_DATA/cto/team.json. No jq and no process: the badge reads this every 5 seconds.
# Accepts any spacing and key order of the one-object file lib/cto.sh writes.
_cto_h_team_json_field() {
  local f="$WOLFMUX_DATA/cto/team.json" c="" k
  CTO_H_VAL=""
  [ -f "$f" ] || return 1
  IFS= read -r -d '' c <"$f" || true
  case "$c" in *"\"$1\""*) ;; *) return 1 ;; esac
  k="${c#*\"$1\"}"
  while :; do
    case "$k" in [[:space:]:]*) k="${k#?}" ;; *) break ;; esac
  done
  case "$k" in \"*) k="${k#\"}" ;; *) return 1 ;; esac
  CTO_H_VAL="${k%%\"*}"
  [ -n "$CTO_H_VAL" ]
}

# _cto_h_home_key — sets CTO_H_KEY to the CTO home's project key: project_key of the home's real
# path (security fix 10), never team.json's "key" alone. team.json is a plain file an agent can
# edit, and its key would point the human inbox (badge, prefix N, escalations) at another
# project's store. team.json's key must agree; 1 when it does not, or when there is no home.
# project_key costs a shasum, so the answer is kept for this process (_CTO_H_KEY_CACHE, by path).
_cto_h_home_key() {
  local home="$WOLFMUX_DATA/cto/home" real key
  CTO_H_KEY=""
  _cto_h_team_json_field key || return 1
  case "$CTO_H_VAL" in "" | -* | *[!A-Za-z0-9_-]*) return 1 ;; esac
  [ -d "$home" ] || return 1
  real="$(cd -P "$home" 2>/dev/null && pwd -P)" || return 1
  if [ -n "${_CTO_H_KEY_CACHE:-}" ] && [ "${_CTO_H_KEY_CACHE%%	*}" = "$real" ]; then
    key="${_CTO_H_KEY_CACHE#*	}"
  else
    key="$(project_key "$real" 2>/dev/null)" || return 1
    _CTO_H_KEY_CACHE="${real}	${key}"
  fi
  [ -n "$key" ] && [ "$key" = "$CTO_H_VAL" ] || return 1
  CTO_H_KEY="$key"
}

# _cto_h_granted_key <key> — 0 when <key> is a line of granted-keys (read in the shell, no grep)
_cto_h_granted_key() {
  local f="$WOLFMUX_DATA/cto/granted-keys" line
  [ -n "$1" ] && [ -f "$f" ] || return 1
  while IFS= read -r line || [ -n "$line" ]; do
    [ "$line" != "$1" ] || return 0
  done <"$f"
  return 1
}

# _cto_h_registry_fresh — the badge's cheap form of cto_registry_intact (lib/cto-registry.sh): no
# process, only the shell's own reads. registry.sum lists the granted keys ("key <k>" lines,
# written by _cto_registry_write); 1 when it is missing or when granted-keys does not hold exactly
# those keys, in that order. Contents, not file times: a `touch -r` no longer passes it. Weaker
# than the checksum and the change log (registry.sum is itself a plain file); every grant decision
# outside the badge uses cto_registry_intact.
_cto_h_registry_fresh() {
  local d="$WOLFMUX_DATA/cto" line want="" have=""
  [ -f "$d/registry.sum" ] && [ -f "$d/granted-keys" ] || return 1
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in "key "*) want="$want${line#key }
" ;; esac
  done <"$d/registry.sum" || return 1
  while IFS= read -r line || [ -n "$line" ]; do
    have="$have$line
"
  done <"$d/granted-keys" || return 1
  [ "$have" = "$want" ]
}

# _cto_h_human — the human's name, normalised the way lib/inbox.sh and lib/store.sh do
_cto_h_human() {
  local h="${WOLFMUX_HUMAN:-human}"
  case "$h" in "" | -* | *[!A-Za-z0-9._-]*) h="human" ;; esac
  printf '%s\n' "$h"
}

# --- 1. the refusal --------------------------------------------------------------------------

# cto_human_send_refused <sender> — 0 (refuse) when a send to the human must be refused here:
# a CTO exists, the loaded project (ROOT) is granted and is not the CTO home, the CTO lead runs,
# and the caller is neither the human nor a member of the CTO team. 1 (allow, as today) otherwise.
# <sender> is the identity cmd_send writes; it is not trusted (any shell can set BEADS_ACTOR), the
# proven caller decides. A caller that claims a role and fails the pane proof is not the human, so
# it is refused too. Prints nothing.
#
# A registry that no longer matches its checksum (cto_registry_intact, lib/cto-registry.sh) fails
# closed here too: emptying granted-keys by hand must not reopen the channel, so while it is broken
# every agent outside the CTO team is refused (CTO_H_REFUSE_WHY=registry), whatever its project.
#
# Which project counts is the caller's OWN, the one its pane proves (operator_caller_root, from
# lib/operator.sh: the @wolfmux_root of its pane's session), not the loaded ROOT: with
# `WOLFMUX_ROOT=<ungranted repo> teamctl send human` the loaded project is the caller's choice.
# The loaded ROOT is used only when the caller has no proven pane. And a caller that claims no
# role is the human only when operator_is_human agrees (the process tree, not the environment):
# `env -u TEAM_ROLE -u TMUX_PANE` from an agent's pane is refused like the agent it is.
cto_human_send_refused() {
  local root="${ROOT:-}" own
  CTO_H_REFUSE_WHY=""
  _cto_h_have cto_is_home cto_granted_root cto_lead_running cto_caller_in_cto_team caller_is_you || return 1
  _cto_h_exists || return 1
  if _cto_h_have operator_caller_root && own="$(operator_caller_root 2>/dev/null)" && [ -n "$own" ]; then
    root="$own"
  fi
  [ -n "$root" ] || return 1
  if caller_is_you >/dev/null 2>&1; then
    if ! _cto_h_have operator_is_human; then
      # shellcheck source=/dev/null
      . "$WOLFMUX_HOME/lib/operator.sh" 2>/dev/null || true
    fi
    _cto_h_have operator_is_human || return 1 # no operator.sh at all: today's behaviour
    operator_is_human >/dev/null 2>&1 && return 1
    # no role claimed and not the human's terminal: no project of its own can be proven, so
    # refuse whatever ROOT says
    CTO_H_REFUSE_WHY=nothuman
    return 0
  fi
  ! cto_caller_in_cto_team >/dev/null 2>&1 || return 1
  if _cto_h_have cto_registry_intact && ! cto_registry_intact >/dev/null 2>&1; then
    CTO_H_REFUSE_WHY=registry
    return 0
  fi
  ! cto_is_home "$root" >/dev/null 2>&1 || return 1
  cto_granted_root "$root" >/dev/null 2>&1 || return 1
  cto_lead_running >/dev/null 2>&1 || return 1
  return 0
}

# cto_human_refusal_text [<subject>] — the one line cmd_send dies with (exit 77) when refused
cto_human_refusal_text() {
  if [ "${CTO_H_REFUSE_WHY:-}" = registry ]; then
    printf 'the CTO registry was changed outside teamctl, so no agent may message the human until the human checks it (teamctl cto grant --reseal). Send it to your lead instead.\n'
    return 0
  fi
  if [ "${CTO_H_REFUSE_WHY:-}" = nothuman ]; then
    printf 'a message to the human with no agent identity must come from the human'"'"'s own terminal window, and this does not look like one (%s). An agent sends from its own pane, as itself.\n' "${OPERATOR_WHY:-not a terminal}"
    return 0
  fi
  printf 'the CTO team is the only voice to the human in this project. Send it to the CTO instead: teamctl send cto "%s" "<body>"\n' "${1:-<subject>}"
}

# --- 2. writing into the CTO home store --------------------------------------------------------

# _cto_h_home_write <sender> <recipient> <subject> <body> — one message in the CTO home store,
# announced as cmd_send would (the home's human inbox index, the recipient's notice). Runs in a
# subshell, so the caller's loaded project is untouched. Prints "cto:m<n>". The home store must
# be native: a Beads home is refused with one line on stderr, exit 1.
_cto_h_home_write_in() {
  (
    local home id item to
    _cto_h_have cto_home || exit 1
    home="$(cto_home 2>/dev/null)" || exit 1
    [ -n "$home" ] && [ -d "$home" ] || exit 1
    _cto_h_home_key || exit 1
    WOLFMUX_ROOT="$home" ROOT="$home" PROJECT_KEY="$CTO_H_KEY"
    PROJECT_STATE="$WOLFMUX_DATA/state/$CTO_H_KEY" PROJECT_TREES="$WOLFMUX_DATA/worktrees/$CTO_H_KEY"
    if [ "$(store_kind 2>/dev/null)" != native ]; then
      printf "project '%s' uses Beads; the CTO reaches native stores only (teamctl store native moves it)\n" "cto" >&2
      exit 1
    fi
    if [ ! -f "$PROJECT_STATE/store.db" ]; then
      (store_native_ensure) >/dev/null 2>&1 || exit 1
    fi
    ! _cto_h_have team_paths || team_paths cto >/dev/null 2>&1 || true
    TEAM="cto"
    # Mail for the CTO lead goes to the CTO team's front door, as all outside mail does (review
    # round 2 point 2: the escalation clocks named cto.lead outright).
    to="$2"
    if [ "$to" = "cto.${WOLFMUX_LEAD_ROLE:-lead}" ] && _cto_h_have mail_address; then
      mail_address cto "${WOLFMUX_LEAD_ROLE:-lead}" "$1" "" - >/dev/null 2>&1 || true
      to="cto.${MAIL_ADDR_ROLE:-${WOLFMUX_LEAD_ROLE:-lead}}"
    fi
    id="$(store_msg_create "$1" "$to" "$3" "$4" "" 2>/dev/null)" || exit 1
    [ -n "$id" ] || exit 1
    printf 'cto:%s\n' "$id"
    printf 'to\t%s\n' "$to"
    # A notice that could not be filed goes out as a second line, for the wrapper below to tell
    # the sender and log in the SENDER's team: this subshell has the CTO home loaded (m261 point 2).
    if _cto_h_have mail_announce store_item_json; then
      item="$(store_item_json "$id" 2>/dev/null)" || item=""
      if [ -z "$item" ]; then
        printf 'notice-failed\t%s\n' "it could not be read back from the store"
      else
        MAIL_ANNOUNCE_ERR=""
        mail_announce create "$item" "$1" >/dev/null 2>&1 || MAIL_ANNOUNCE_ERR="${MAIL_ANNOUNCE_ERR:-the hand-over failed}"
        [ -z "${MAIL_ANNOUNCE_ERR:-}" ] || printf 'notice-failed\t%s\n' "$MAIL_ANNOUNCE_ERR"
      fi
    fi
    exit 0
  )
}

# _cto_h_home_write <sender> <recipient> <subject> <body> — see _cto_h_home_write_in. Prints
# "cto:m<n>"; a notice that was not filed is said on stderr and logged in the caller's team.
_cto_h_home_write() {
  local out id err to
  out="$(_cto_h_home_write_in "$@")" || return 1
  id="$(printf '%s\n' "$out" | /usr/bin/sed -n 1p)"
  [ -n "$id" ] || return 1
  to="$(printf '%s\n' "$out" | /usr/bin/sed -n 's/^to	//p' | /usr/bin/head -n 1)"
  to="${to:-$2}"
  err="$(printf '%s\n' "$out" | /usr/bin/sed -n 's/^notice-failed	//p' | /usr/bin/head -n 1)"
  if [ -n "$err" ]; then
    if _cto_h_have mail_notice_report; then
      mail_notice_report "$id" "$to" "$err"
    else
      printf 'teamctl: %s is stored, but no notice was filed for %s (%s)\n' "$id" "$to" "$err" >&2
    fi
  fi
  printf '%s\n' "$id"
}

# --- 3. the escalation route -----------------------------------------------------------------

# cto_escalate <from> <subject> <body> [<task-id>] — for the tool's own escalations (release 3's
# clocks). 2 when there is no CTO or the loaded project is not granted: the caller then does what
# it does today. Otherwise one message in the CTO home store, and its id printed ("cto:m<n>"):
#   - in a granted project, CTO lead running: to the CTO lead (cto.lead), or the CTO team's front
#     door when its policy mail-front names one (ADR-0043), sender <project>:<from>;
#   - CTO lead not running: to the human, same sender;
#   - called from the CTO team itself, or in the CTO home: to the human.
# A <task-id> is a task of the loaded project; it is named in the body as <project>:<task-id>
# (the home store has no such task to link to). 1: bad input or the write failed.
cto_escalate() {
  local from="${1:-}" subject="${2:-}" body="${3:-}" task="${4:-}" root="${ROOT:-}" name="" sender recipient
  _cto_h_have cto_home cto_is_home cto_granted_root cto_project_name cto_lead_running cto_caller_in_cto_team || return 2
  _cto_h_exists || return 2
  [ -n "$root" ] || return 2
  if cto_is_home "$root" >/dev/null 2>&1; then
    sender="$from"
    recipient="$(_cto_h_human)"
  else
    cto_granted_root "$root" >/dev/null 2>&1 || return 2
    name="$(cto_project_name "$root" 2>/dev/null)" || return 2
    [ -n "$name" ] || return 2
    sender="$name:$from"
    if cto_caller_in_cto_team >/dev/null 2>&1; then
      recipient="$(_cto_h_human)"
    elif cto_lead_running >/dev/null 2>&1; then
      recipient="cto.${WOLFMUX_LEAD_ROLE:-lead}"
    else
      recipient="$(_cto_h_human)"
    fi
  fi
  if [ -z "$from" ] || [ -z "$subject" ]; then
    printf 'cto_escalate: needs a sender and a subject\n' >&2
    return 1
  fi
  if [ -n "$task" ]; then
    case "$task" in
      *[!A-Za-z0-9_.-]* | .*)
        printf "cto_escalate: invalid task id '%s'\n" "$task" >&2
        return 1
        ;;
    esac
    body="${body:+$body

}task: ${name:+$name:}$task"
  fi
  _cto_h_home_write "$sender" "$recipient" "$subject" "$body"
}

# --- 4. one human inbox ----------------------------------------------------------------------

# cto_inbox_state <root> [<project-key>] — prints the PROJECT_STATE whose human inbox counts for
# <root>: the CTO home's, when <root> is granted and the CTO exists. 1 otherwise, printing
# nothing. The badge redraws every 5 seconds, so this reads only team.json and granted-keys, in
# the shell: no jq, no sqlite, no grep. The project key costs a shasum unless it is given, or
# <root> is the loaded ROOT (then PROJECT_KEY is used): hooks P5 and P6 pass it.
cto_inbox_state() {
  local root="${1:-}" key="${2:-}"
  [ -n "$root" ] || return 1
  [ -f "$WOLFMUX_DATA/cto/team.json" ] && [ -f "$WOLFMUX_DATA/cto/granted-keys" ] || return 1
  _cto_h_registry_fresh || return 1
  if [ -z "$key" ]; then
    if [ -n "${PROJECT_KEY:-}" ] && [ "${ROOT:-}" = "$root" ]; then
      key="$PROJECT_KEY"
    else
      # the real path (security fix 10): the badge may pass a symlinked spelling of the root
      if [ -d "$root" ]; then root="$(cd -P "$root" 2>/dev/null && pwd -P)" || return 1; fi
      key="$(project_key "$root" 2>/dev/null)" || return 1
    fi
  fi
  _cto_h_granted_key "$key" || return 1
  _cto_h_home_key || return 1
  [ "$CTO_H_KEY" != "$key" ] || return 1
  printf '%s\n' "$WOLFMUX_DATA/state/$CTO_H_KEY"
}

# cto_inbox_enter <root> [<project-key>] — for prefix N (hook P6): when <root>'s human inbox is
# the CTO home's, switch the loaded project to the home (ROOT, PROJECT_KEY, PROJECT_STATE,
# PROJECT_TREES, and WOLFMUX_ROOT exported, so the popup's own teamctl calls and the inbox hooks,
# which work out the project from WOLFMUX_ROOT, read the same store). 1 and nothing changed
# otherwise.
cto_inbox_enter() {
  local state home
  state="$(cto_inbox_state "$@")" || return 1
  _cto_h_have cto_home || return 1
  home="$(cto_home 2>/dev/null)" || return 1
  [ -n "$home" ] && [ -d "$home" ] || return 1
  _cto_h_home_key || return 1
  ROOT="$home" PROJECT_KEY="$CTO_H_KEY" PROJECT_STATE="$state"
  PROJECT_TREES="$WOLFMUX_DATA/worktrees/$CTO_H_KEY"
  WOLFMUX_ROOT="$home"
  export WOLFMUX_ROOT
  return 0
}

# --- 5. release 3's clocks -------------------------------------------------------------------

# cto_clock_peers — called from release 3's clock_tick only. In the CTO team: for each granted
# project, cto_enter it, run clock_scan_project there, cto_leave. Anywhere else: nothing (a managed
# project times what waits on the CTO with its own local scan), 0. A nested call (from inside a
# scan) returns 0 at once (CTO_CLOCK_PEERS_RUNNING). 2 with no CTO, or no clock_scan_project.
# The loaded project's globals are restored after each project, whatever cto_leave did.
cto_clock_peers() {
  local tsv name rest tab s_root s_key s_state s_trees s_dir s_team
  [ -z "${CTO_CLOCK_PEERS_RUNNING:-}" ] || return 0
  _cto_h_have cto_projects_tsv cto_enter cto_leave cto_caller_in_cto_team || return 2
  _cto_h_exists || return 2
  cto_caller_in_cto_team >/dev/null 2>&1 || return 0
  _cto_h_have clock_scan_project || return 2
  tsv="$(cto_projects_tsv 2>/dev/null)" || tsv=""
  [ -n "$tsv" ] || return 0
  tab="$(printf '\t')"
  s_root="${ROOT-}" s_key="${PROJECT_KEY-}" s_state="${PROJECT_STATE-}" s_trees="${PROJECT_TREES-}"
  s_dir="${STATE_DIR-}" s_team="${TEAM-}"
  CTO_CLOCK_PEERS_RUNNING=1
  while IFS="$tab" read -r name rest; do
    [ -n "$name" ] || continue
    if cto_enter "$name" >/dev/null 2>&1; then
      clock_scan_project </dev/null || true
      cto_leave >/dev/null 2>&1 || true
    fi
    ROOT="$s_root" PROJECT_KEY="$s_key" PROJECT_STATE="$s_state" PROJECT_TREES="$s_trees"
    [ -z "$s_dir" ] || STATE_DIR="$s_dir"
    [ -z "$s_team" ] || TEAM="$s_team"
  done <<EOF
$tsv
EOF
  unset CTO_CLOCK_PEERS_RUNNING
  return 0
}

# clock_remote_notice <clock-id> <stage> <destination> <subject> <body> <ref> — called by release
# 3 for a CTO route only. <destination> is "up" (cto_escalate) or an address cto_route_target
# accepts (cto_send_remote). Idempotent: the stamp file
# $WOLFMUX_DATA/cto/relay/<source-project-key>-<clock-id>-<stage> is made with noclobber before the
# send; a stamp that is there already means sent (0, nothing sent again). A failed send removes
# the stamp, so the next tick tries again, and returns the send's code. 2: no CTO, or this is no
# CTO route (no stamp left behind): release 3 uses its same-project fallback. 1: bad input.
clock_remote_notice() {
  local clock="${1:-}" stage="${2:-}" dest="${3:-}" subject="${4:-}" body="${5:-}" ref="${6:-}"
  local dir stamp out rc from task=""
  _cto_h_have cto_dir || return 2
  _cto_h_exists || return 2
  [ -n "${ROOT:-}" ] && [ -n "${PROJECT_KEY:-}" ] || return 2
  case "$clock" in "" | -* | *[!A-Za-z0-9_-]*) printf "clock_remote_notice: invalid clock id '%s'\n" "$clock" >&2; return 1 ;; esac
  case "$stage" in "" | -* | *[!A-Za-z0-9_-]*) printf "clock_remote_notice: invalid stage '%s'\n" "$stage" >&2; return 1 ;; esac
  case "$PROJECT_KEY" in -* | *[!A-Za-z0-9_-]*) return 1 ;; esac
  if [ -z "$dest" ] || [ -z "$subject" ]; then
    printf 'clock_remote_notice: needs a destination and a subject\n' >&2
    return 1
  fi
  if [ "$dest" != up ]; then
    _cto_h_have cto_route_target cto_send_remote || return 2
    cto_route_target "$dest" >/dev/null 2>&1 || return 2
  fi
  dir="$(cto_dir 2>/dev/null)/relay"
  [ "$dir" != /relay ] || return 1
  /bin/mkdir -p "$dir" 2>/dev/null || return 1
  stamp="$dir/$PROJECT_KEY-$clock-$stage"
  if ! (set -o noclobber && : >"$stamp") 2>/dev/null; then
    return 0
  fi
  # The sender is the proven caller (security fix 10), not BEADS_ACTOR: an environment variable
  # would let any process sign a relayed notice as another team's lead. A caller whose pane
  # proves no role (the clock daemon, a plain terminal, an unproven claim) signs as wolfmux.
  from=wolfmux
  if _cto_h_have caller_resolve; then
    caller_resolve >/dev/null 2>&1 || true
    if [ -n "${CALLER_ROLE:-}" ] && [ -z "${CALLER_NOT_HERE:-}" ]; then
      case "${CALLER_TEAM:-}" in
        "" | "${WOLFMUX_DEFAULT_TEAM:-default}") from="$CALLER_ROLE" ;;
        *) from="$CALLER_TEAM.$CALLER_ROLE" ;;
      esac
    fi
  fi
  # A caller outside the CTO team never reaches another project (cto_send_remote refuses it with 77,
  # as it does an unproven pane, which can heal): 3, so the clock falls back (t103). An unproven
  # or role-less caller is left to the send.
  case "$dest" in
    *:*)
      # Only a PROVEN non-CTO caller: a resolved role, no "not here" reason, a team that is not
      # the CTO's. A caller that claims nothing, or whose pane cannot be read for a moment, stays
      # pending (a CTO process with TEAM_ROLE unset must not be sent to a local lead).
      if _cto_h_have caller_resolve cto_caller_in_cto_team && { caller_resolve >/dev/null 2>&1 || true; } \
        && [ -n "${CALLER_ROLE:-}" ] && [ -z "${CALLER_NOT_HERE:-}" ] && [ "${CALLER_TEAM:-}" != cto ] \
        && ! cto_caller_in_cto_team >/dev/null 2>&1; then
        /bin/rm -f "$stamp" 2>/dev/null || true
        return 3
      fi
      ;;
  esac
  case "$ref" in t[0-9]*) case "${ref#t}" in *[!0-9]*) ;; *) task="$ref" ;; esac ;; esac
  if [ -n "$ref" ] && [ -z "$task" ]; then
    body="${body:+$body

}about: $ref"
  fi
  # The CTO lead by name ("cto", "cto.<lead>") is the same escalation as `up`: it asks whether the CTO
  # lead runs, and tells the human when not (t102 round 1). Another CTO role is written to directly.
  case "$dest" in cto | "cto.${WOLFMUX_LEAD_ROLE:-lead}") dest=up ;; esac
  if [ "$dest" = up ]; then
    out="$(cto_escalate "$from" "$subject" "$body" "$task")"
    rc=$?
  else
    [ -z "$task" ] || body="${body:+$body

}about: $task"
    out="$(cto_send_remote "$dest" "$from" "$subject" "$body" "" 2>/dev/null)"
    rc=$?
    # A name without a project ("cto.checker") with no such agent in the CTO team (79, from cto_send_remote) is 3:
    # a retry would never work, the caller falls back. 64 and 77 can heal (an odd context, an unproven pane).
    case "$dest" in
      *:*) ;;
      *) [ "$rc" -ne 79 ] || rc=3 ;;
    esac
  fi
  if [ "$rc" -ne 0 ]; then
    /bin/rm -f "$stamp" 2>/dev/null || true
    return "$rc"
  fi
  [ -z "$out" ] || printf '%s\n' "$out"
  return 0
}

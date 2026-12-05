# shellcheck shell=bash
# lib/operator.sh — is the caller the human at their own terminal? (security fix 2, release 5)
#
#   operator_is_human        0 only when the process tree of this command shows a human terminal
#   operator_confirm <what>  0 only when one word "yes" is typed on /dev/tty
#
# Why it exists. caller_resolve (lib/policy.sh) reads TEAM_ROLE and TMUX_PANE, so
# `env -u TEAM_ROLE -u TMUX_PANE teamctl cto grant <repo>` made an agent pass as the human: the
# environment is the agent's to set. Here the environment is not read at all. What decides is the
# chain of parent processes, read with one ps:
#
#   - any ancestor that is a pane process of the Wolfmux tmux server (the pane pids tmux reports
#     on the Wolfmux sockets) means "an agent's pane": not human;
#   - any ancestor that is an agent CLI (claude, codex) means "an agent": not human;
#   - and the chain must pass a terminal anchor before it ends (login, sshd, or a terminal
#     application such as Terminal or iTerm2). A process an agent detaches with `(cmd &)` or
#     nohup is re-parented to launchd and has no anchor: not human.
#   - Any error (ps fails, the caller is not in the table, a loop) answers 1: not human.
#
# Honest limits. The agents run as the same macOS user as the human, so this is not a hard fence.
# An agent that sets out to pass can: open a Terminal window with a script (`open -a Terminal
# x.command` gives it a real anchor; the window shows on the human's screen), run its own copy of
# teamctl with these checks removed, or plant functions through BASH_ENV before this file loads.
# What it can no longer do is pass with one plain command or one environment variable, and
# operator_confirm adds a word that must be typed on the terminal itself.
#
# Test seams are functions (_op_ps_table, _op_pane_pids, _op_tty), never environment variables:
# an environment seam would be the bypass this file exists to close.

# _op_ps_table — "<pid> <ppid> <args...>" per process, the whole table in one call
_op_ps_table() { /bin/ps -axo pid=,ppid=,args= 2>/dev/null; }

# _op_tmux_bins — the tmux binaries to ask: fixed install places, and TMUX_BIN only as an extra
# (a fake TMUX_BIN can add pane pids, never hide the real server's)
_op_tmux_bins() {
  local b
  for b in /opt/homebrew/bin/tmux /usr/local/bin/tmux /opt/local/bin/tmux /usr/bin/tmux "${TMUX_BIN:-}"; do
    case "$b" in /*) [ -x "$b" ] && printf '%s\n' "$b" ;; esac
  done
}

# _op_pane_pids — the pane pids of every Wolfmux tmux server, one per line. The sockets are asked
# by fixed path (/private/tmp/tmux-<uid>/<name>, where tmux puts them unless TMUX_TMPDIR says
# otherwise) AND by name (-L, which follows TMUX_TMPDIR): a changed TMUX_TMPDIR cannot hide them.
# UID is the shell's own, read-only variable. A socket that does not answer adds nothing.
_op_pane_pids() {
  local bin name
  while IFS= read -r bin; do
    [ -n "$bin" ] || continue
    for name in wolfmux ai-team "${WOLFMUX_TMUX_SOCKET:-}" "${WOLFMUX_LEGACY_SOCKET:-}"; do
      case "$name" in "" | *[!A-Za-z0-9._-]*) continue ;; esac
      /usr/bin/env -u TMUX "$bin" -S "/private/tmp/tmux-$UID/$name" list-panes -a -F '#{pane_pid}' 2>/dev/null </dev/null
      /usr/bin/env -u TMUX "$bin" -L "$name" list-panes -a -F '#{pane_pid}' 2>/dev/null </dev/null
    done
  done <<EOF
$(_op_tmux_bins)
EOF
  return 0
}

# _op_walk <pid> — reads the ps table on stdin, OP_PANES holds the pane pids. Exit 0: a human
# terminal; 1: a pane; 2: an agent CLI; 3: the chain is broken; 4: no terminal anchor. Sets
# nothing; the caller reads the exit code.
_op_walk() {
  /usr/bin/awk -v self="$1" -v panes=" $(printf '%s' "${OP_PANES:-}" | /usr/bin/tr '\n' ' ') " '
    function base(p) { sub(/^-/, "", p); n = split(p, parts, "/"); return parts[n] }
    {
      pid = $1; ppid = $2
      if (pid !~ /^[0-9]+$/ || ppid !~ /^[0-9]+$/) next
      parent[pid] = ppid
      a0 = base($3); a1 = (NF >= 4) ? base($4) : ""
      line = $0
      agent[pid] = 0; anchor[pid] = 0
      if (a0 == "claude" || a0 == "codex" || a0 == "claude-code") agent[pid] = 1
      if ((a0 == "node" || a0 == "bun" || a0 == "deno") && (a1 == "claude" || a1 == "codex")) agent[pid] = 1
      if (line ~ /@anthropic-ai\/claude-code|@openai\/codex|\/\.local\/share\/claude\/versions\//) agent[pid] = 1
      if (a0 == "login" || a0 == "sshd" || a0 == "sshd-session" || a0 == "Terminal" || a0 == "iTerm2" ||
          a0 == "ghostty" || a0 == "alacritty" || a0 == "kitty" || a0 == "wezterm-gui" || a0 == "WezTerm" ||
          a0 == "Hyper" || a0 == "Tabby") anchor[pid] = 1
    }
    END {
      cur = self; anchored = 0
      for (hop = 0; hop <= 64; hop++) {
        if (!(cur in parent)) exit 3
        if (index(panes, " " cur " ")) exit 1
        if (agent[cur]) exit 2
        if (anchor[cur]) anchored = 1
        if (cur + 0 <= 1) exit (anchored ? 0 : 4)
        cur = parent[cur]
      }
      exit 3
    }'
}

# operator_is_human — 0 when this command runs in a human terminal (see the top of this file).
# OPERATOR_WHY says why not. Never reads TEAM_ROLE, TMUX_PANE, BEADS_ACTOR or the like.
operator_is_human() {
  local table rc
  OPERATOR_WHY=""
  if [ -n "${BASH_ENV:-}" ] || [ -n "${ENV:-}" ]; then
    OPERATOR_WHY="BASH_ENV or ENV is set (a script that runs before teamctl's own code)"
    return 1
  fi
  table="$(_op_ps_table)" || table=""
  if [ -z "$table" ]; then
    OPERATOR_WHY="the process table could not be read"
    return 1
  fi
  OP_PANES="$(_op_pane_pids)"
  rc=0
  printf '%s\n' "$table" | _op_walk "$$" || rc=$?
  case "$rc" in
    0) return 0 ;;
    1) OPERATOR_WHY="it runs inside a Wolfmux pane (an agent's pane)" ;;
    2) OPERATOR_WHY="it runs under an agent CLI (claude or codex)" ;;
    4) OPERATOR_WHY="no terminal window or ssh login is among its parents (a detached or background process)" ;;
    *) OPERATOR_WHY="its parent processes could not be followed" ;;
  esac
  return 1
}

# --- inside a check run? (second security round, fix 1) -----------------------------------------
#
# The check runner (lib/checks.sh) starts each check under `/usr/bin/perl -e <code> <MARK> ...`;
# that perl process is the check's parent for as long as the check runs, and a check cannot change
# its parent's argv. WOLFMUX_IN_CHECK is only environment: a check drops it with `env -u`. So the
# answer comes from the process table: any ancestor that is perl with the marker as one of its
# arguments means "this is check code". A check that kills its perl parent or detaches is
# re-parented to launchd and then fails the pane proof instead (it is no longer below the pane).
OPERATOR_CHECK_MARK=WOLFMUX_CHECK_RUNNER

# _op_check_walk <pid> — the ps table on stdin. Exit 0: an ancestor (or <pid> itself) is the
# check runner; 1: none; 3: <pid> is not in the table.
_op_check_walk() {
  /usr/bin/awk -v self="$1" -v mark="$OPERATOR_CHECK_MARK" '
    function base(p) { sub(/^-/, "", p); n = split(p, parts, "/"); return parts[n] }
    {
      pid = $1; ppid = $2
      if (pid !~ /^[0-9]+$/ || ppid !~ /^[0-9]+$/) next
      parent[pid] = ppid
      runner[pid] = (base($3) ~ /^perl[0-9.]*$/ && index(" " $0 " ", " " mark " ") > 0)
    }
    END {
      if (!(self in parent)) exit 3
      cur = self
      for (hop = 0; hop <= 64; hop++) {
        if (!(cur in parent)) exit 1
        if (runner[cur]) exit 0
        if (cur + 0 <= 1) exit 1
        cur = parent[cur]
      }
      exit 0
    }'
}

# operator_in_check_run — 0 when this command runs below a check runner (or when that cannot be
# told: the table cannot be read, or this process is not in it, or the chain loops: fail closed).
# 1 only when the parent chain was followed to launchd without meeting the runner. The
# environment is not read.
operator_in_check_run() {
  local table rc=0
  table="$(_op_ps_table)" || table=""
  [ -n "$table" ] || return 0
  printf '%s\n' "$table" | _op_check_walk "$$" || rc=$?
  [ "$rc" = 1 ] && return 1
  return 0
}

# operator_refuse_in_check "<what>" — die 77 when operator_in_check_run says so (or WOLFMUX_IN_CHECK
# is set). For every manager or operator command: the checks of a task are its worker's code, run
# with the verifier's rights, and from the lead's own pane.
operator_refuse_in_check() {
  if [ -n "${WOLFMUX_IN_CHECK:-}" ] || operator_in_check_run; then
    die "'teamctl ${1:-this}' does not run inside a check run (a parent process is the check runner): the code under test cannot act as its reviewer. Nothing was done." 77
  fi
  return 0
}

# _op_tty — the terminal operator_confirm talks to
_op_tty() { printf '/dev/tty\n'; }

# operator_confirm "<what>" — print "<what>" on the terminal and read one word from it. 0 only
# for "yes". With no terminal (an agent's command, a pipe, a cron job) it fails: stdin is never
# read, so `yes | teamctl ...` answers nothing.
operator_confirm() {
  local what="${1:-go ahead}" tty word=""
  tty="$(_op_tty)"
  # the redirection fails when there is no controlling terminal; the subshell keeps the error quiet
  # (>> never truncates: the test seam may be a plain file)
  if ! (: <"$tty") 2>/dev/null || ! (: >>"$tty") 2>/dev/null; then
    printf 'teamctl: this needs a yes typed on your own terminal, and there is none here (%s)\n' "$what" >&2
    return 1
  fi
  printf 'teamctl: %s\nType yes to go ahead: ' "$what" >>"$tty" 2>/dev/null || return 1
  IFS=' ' read -r word _ <"$tty" 2>/dev/null || return 1
  [ "$word" = yes ]
}

# --- who sends (security fixes 3 and 4) ----------------------------------------------------------

# operator_caller_root — the root of the proven caller's OWN project: the @wolfmux_root of the tmux
# session its pane is in (set when the team was started). 1, printing nothing, when the caller
# claims no role, fails the pane proof, or the session names no root. WOLFMUX_ROOT never counts.
operator_caller_root() {
  local r
  type caller_resolve tm_session_root >/dev/null 2>&1 || return 1
  caller_resolve
  [ -n "${CALLER_ROLE:-}" ] && [ -z "${CALLER_NOT_HERE:-}" ] && [ -n "${IDENTITY_SESSION:-}" ] || return 1
  r="$(tm_session_root "$IDENTITY_SESSION" 2>/dev/null)" || return 1
  [ -n "$r" ] || return 1
  printf '%s\n' "$r"
}

# operator_send_guard — for cmd_send, right after load_project. Sets OPERATOR_SENDER, the only
# name the message may carry (BEADS_ACTOR is the caller's own free text and is not used):
#   - a caller that claims an agent must run in that agent's pane, and that pane's session must be
#     its team's session in the LOADED project (caller_require_proven, exit 77). So
#     `WOLFMUX_ROOT=<other project> teamctl send fe.lead` from an agent pane is refused: the
#     loaded project is not the caller's own. The CTO team passes for granted projects only
#     (caller_resolve's hook P3, cto_caller_session). Sender: its team identity.
#   - a caller that claims nothing must be the human at their own terminal (operator_is_human,
#     exit 77 otherwise). Sender: the human's name.
operator_send_guard() {
  OPERATOR_SENDER=""
  caller_require_proven
  if [ -n "${CALLER_ROLE:-}" ]; then
    OPERATOR_SENDER="$(team_identity "${CALLER_TEAM:-$WOLFMUX_DEFAULT_TEAM}" "$CALLER_ROLE")"
    return 0
  fi
  if ! operator_is_human; then
    die "a message with no agent identity is the human's, sent from their own terminal window, and this does not look like one: $OPERATOR_WHY. An agent sends from its own pane, as itself. Nothing was sent." 77
  fi
  OPERATOR_SENDER="${WOLFMUX_HUMAN:-human}"
}

# operator_require "<what was typed>" — die 77 unless operator_is_human, then unless confirmed.
# For the commands only the human may run (cto start the first time, cto grant, cto revoke,
# the human-only policies).
operator_require() {
  local what="${1:-this}"
  if ! operator_is_human; then
    die "'teamctl $what' is the human's alone, from their own terminal window, and this does not look like one: $OPERATOR_WHY. Nothing was changed." 77
  fi
  operator_confirm "teamctl $what" || die "'teamctl $what' was not confirmed; nothing was changed" 77
}

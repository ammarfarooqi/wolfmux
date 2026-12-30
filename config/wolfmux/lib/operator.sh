# shellcheck shell=bash
# lib/operator.sh — is the caller the human at their own terminal? (security fix 2, release 5)
#
#   operator_is_human        0 only when the process tree of this command shows a human terminal
#   operator_confirm <what>  0 only when a one-time random word is typed back on the terminal
#
# Why it exists. caller_resolve (lib/policy.sh) reads TEAM_ROLE and TMUX_PANE, so
# `env -u TEAM_ROLE -u TMUX_PANE teamctl cto grant <repo>` made an agent pass as the human: the
# environment is the agent's to set. Here the environment is not read at all. What decides is the
# chain of parent processes, read with one ps:
#
#   - any ancestor that is a pane process of the Wolfmux tmux server (the pane pids tmux reports
#     on the Wolfmux sockets) means "an agent's pane": not human;
#   - any ancestor that is an agent CLI (claude, codex) means "an agent": not human;
#   - and the chain must pass a terminal anchor before it ends. An anchor is a process owned by
#     root (uid 0) whose real executable is login or sshd (sshd-session): ps's ucomm, the name the
#     kernel keeps for the executable file, not argv[0], which `exec -a login` sets to anything.
#     A user cannot start a root-owned process except through a setuid program, and login, su and
#     sudo ask for a password. Terminal.app, iTerm2 and Ghostty all start the shell through
#     /usr/bin/login; a terminal that does not (VS Code's) is not an anchor.
#   - the caller's controlling terminal must be the anchor's (for sshd, whose processes have none,
#     the terminal of the shell it started) and must not be a Wolfmux pane's. So `script` (or any
#     program that makes a new pseudo-terminal and types into it) under a real Terminal window
#     does not pass: its terminal is not the login's.
#   - an sshd anchor does not count while an ssh connection from this machine to itself exists
#     (`ssh localhost` from an agent would give it a real sshd anchor).
#   - A process an agent detaches with `(cmd &)` or nohup is re-parented to launchd and has no
#     anchor: not human.
#   - Any error (ps fails, the caller is not in the table, a loop) answers 1: not human.
#
# Honest limits. The agents run as the same macOS user as the human, so this is not a sandbox and
# not a hard fence. An agent that sets out to pass can: drive the human's Terminal with osascript
# or `open -a Terminal x.command` (a real login anchor; the window shows on the human's screen),
# run its own copy of teamctl with these checks removed, edit these library files, or plant
# functions through BASH_ENV or exported BASH_FUNC_* before this file loads (bin/teamctl, Part 2).
# What it can no longer do is pass with one plain command or one environment variable, and
# operator_confirm adds a random word that must be typed on the terminal itself.
#
# Test seams are functions (_op_ps_table, _op_pane_pids, _op_pane_ttys, _op_ssh_loopback,
# _op_tty), never environment variables: an environment seam would be the bypass this file exists
# to close.

# _op_ps_table — "<pid> <ppid> <uid> <tty> <ucomm> <args...>" per process. ucomm is the kernel's
# name of the executable (spaces in it become _); "?" when the second ps call did not see the pid.
# Two ps calls (ucomm can hold spaces, so it cannot share a line with args), joined in one awk.
_op_ps_table() {
  {
    /bin/ps -axo pid=,ucomm= 2>/dev/null || return 1
    printf -- '--wolfmux-ps-split--\n'
    /bin/ps -axo pid=,ppid=,uid=,tty=,args= 2>/dev/null || return 1
  } | /usr/bin/awk '
    !split_seen && $0 == "--wolfmux-ps-split--" { split_seen = 1; next }
    !split_seen {
      l = $0; sub(/^ +/, "", l); p = l; sub(/ .*/, "", p); c = l
      sub(/^[0-9]+ */, "", c); sub(/ +$/, "", c); gsub(/[ \t]/, "_", c)
      if (p ~ /^[0-9]+$/ && c != "") uc[p] = c
      next
    }
    match($0, /^ *[0-9]+ +[0-9]+ +-?[0-9]+ +[^ ]+ */) {
      rest = substr($0, RSTART + RLENGTH)
      u = ($1 in uc) ? uc[$1] : "?"
      print $1, $2, $3, $4, u, rest
      rows++
    }
    END { exit (rows > 0 ? 0 : 1) }'
}

# _op_pane_ttys — the terminals of every Wolfmux pane (ttysNNN, no /dev/), one per line
_op_pane_ttys() {
  local bin name
  while IFS= read -r bin; do
    [ -n "$bin" ] || continue
    for name in wolfmux ai-team "${WOLFMUX_TMUX_SOCKET:-}" "${WOLFMUX_LEGACY_SOCKET:-}"; do
      case "$name" in "" | *[!A-Za-z0-9._-]*) continue ;; esac
      /usr/bin/env -u TMUX "$bin" -S "/private/tmp/tmux-$UID/$name" list-panes -a -F '#{pane_tty}' 2>/dev/null </dev/null
      /usr/bin/env -u TMUX "$bin" -L "$name" list-panes -a -F '#{pane_tty}' 2>/dev/null </dev/null
    done
  done <<EOF | /usr/bin/sed 's#^/dev/##'
$(_op_tmux_bins)
EOF
  return 0
}

# _op_ssh_loopback — 0 when an ssh connection from this machine to itself is open: a connection
# to local port 22 whose other end is an address of this machine (127.x, ::1, or the LAN address
# of any local socket). Also 0 when that cannot be told: fail closed, for the sshd anchor only.
# netstat shows every user's sockets.
_op_ssh_loopback() {
  local out
  out="$(/usr/sbin/netstat -an -p tcp 2>/dev/null)" || return 0
  [ -n "$out" ] || return 0
  printf '%s\n' "$out" | _op_ssh_loopback_in
}

# _op_ssh_loopback_in — netstat -an text on stdin; 0 when it shows an ssh connection to itself
_op_ssh_loopback_in() {
  /usr/bin/awk '
    function host(a) { sub(/\.[0-9*]+$/, "", a); sub(/^::ffff:/, "", a); return a }
    function port(a) { sub(/^.*\./, "", a); return a }
    $1 ~ /^tcp/ && $NF == "ESTABLISHED" {
      mine[host($4)] = 1
      if (port($4) == "22") { n++; peer[n] = host($5) }
    }
    END {
      for (i = 1; i <= n; i++)
        if (peer[i] ~ /^127\./ || peer[i] == "::1" || (peer[i] in mine)) exit 0
      exit 1
    }'
}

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

# _op_walk <pid> — reads the ps table (_op_ps_table's form) on stdin; OP_PANES holds the pane
# pids, OP_PANE_TTYS the pane terminals, OP_SSH_LOOP is 1 when an ssh connection to this machine
# itself is open. Exit 0: a human terminal; 1: a pane; 2: an agent CLI; 3: the chain is broken;
# 4: no terminal anchor; 5: the only anchor is sshd and ssh to this machine itself is open;
# 6: the caller's terminal is not the anchor's (script(1), a pane's terminal, or none). Sets
# nothing; the caller reads the exit code.
_op_walk() {
  /usr/bin/awk -v self="$1" -v panes=" $(printf '%s' "${OP_PANES:-}" | /usr/bin/tr '\n' ' ') " \
    -v panettys=" $(printf '%s' "${OP_PANE_TTYS:-}" | /usr/bin/tr '\n' ' ') " -v sshloop="${OP_SSH_LOOP:-1}" '
    function base(p) { sub(/^-/, "", p); n = split(p, parts, "/"); return parts[n] }
    {
      pid = $1; ppid = $2
      if (pid !~ /^[0-9]+$/ || ppid !~ /^[0-9]+$/) next
      parent[pid] = ppid
      tty[pid] = $4
      a0 = (NF >= 6) ? base($6) : ""; a1 = (NF >= 7) ? base($7) : ""
      line = $0
      agent[pid] = 0; anchor[pid] = 0
      if (a0 == "claude" || a0 == "codex" || a0 == "claude-code") agent[pid] = 1
      if ((a0 == "node" || a0 == "bun" || a0 == "deno") && (a1 == "claude" || a1 == "codex")) agent[pid] = 1
      if (line ~ /@anthropic-ai\/claude-code|@openai\/codex|\/\.local\/share\/claude\/versions\//) agent[pid] = 1
      # an anchor: root-owned, and the kernel name of its executable (never argv)
      if ($3 == "0" && $5 == "login") anchor[pid] = 1
      if ($3 == "0" && ($5 == "sshd" || $5 == "sshd-session")) anchor[pid] = 2
    }
    function notty(t) { return (t == "" || t == "??" || t == "?" || t ~ /^-/) }
    END {
      if (!(self in parent)) exit 3
      me = tty[self]
      cur = self; hit = 0
      for (hop = 0; hop <= 64; hop++) {
        if (!(cur in parent)) exit 3
        if (index(panes, " " cur " ")) exit 1
        if (agent[cur]) exit 2
        chain[hop] = cur
        if (anchor[cur] && !hit) { hit = cur; hithop = hop }
        if (cur + 0 <= 1) break
        cur = parent[cur]
      }
      if (hop > 64) exit 3
      if (!hit) exit 4
      # the anchor terminal: the login'"'"'s own; sshd'"'"'s processes have none, so the first
      # process below it on the chain that has one (the shell it started)
      at = tty[hit]
      for (i = hithop - 1; notty(at) && i >= 0; i--) at = tty[chain[i]]
      if (notty(me) || notty(at) || me != at || index(panettys, " " me " ")) exit 6
      if (anchor[hit] == 2 && sshloop + 0 != 0) exit 5
      exit 0
    }'
}

# t58 #9: the terminals that pass the test above (they start the shell through /usr/bin/login) and
# those that do not. The test is not weakened for the second list: a terminal that does not go
# through login cannot be told apart from an agent's own process. The docs quote these constants.
OPERATOR_TERMINALS_OK="Terminal, iTerm2, Ghostty, Alacritty"
OPERATOR_TERMINALS_NOT="VS Code, Warp, WezTerm, kitty, and any shell inside tmux or screen (your own too)"

# operator_terminal_hint — the line every refusal of the human proof ends with: what to do, and the
# command to run again (TEAMCTL_ARGS, set by bin/teamctl)
operator_terminal_hint() {
  printf "run 'teamctl %s' from Terminal or iTerm, outside tmux (works: %s; refused: %s)" \
    "${TEAMCTL_ARGS:-<command>}" "$OPERATOR_TERMINALS_OK" "$OPERATOR_TERMINALS_NOT"
}

# operator_is_human [<pid>] — 0 when this command, or the process <pid> that the map server asks
# about, runs in a human terminal (see the top of this file).
# OPERATOR_WHY says why not, and ends with operator_terminal_hint. Never reads TEAM_ROLE,
# TMUX_PANE, BEADS_ACTOR or the like.
operator_is_human() {
  local rc=0
  _operator_is_human_walk "${1:-$$}" || rc=$?
  [ "$rc" = 0 ] || OPERATOR_WHY="${OPERATOR_WHY}; $(operator_terminal_hint)"
  return "$rc"
}

_operator_is_human_walk() {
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
  OP_PANE_TTYS="$(_op_pane_ttys)"
  OP_SSH_LOOP=0
  _op_ssh_loopback && OP_SSH_LOOP=1
  rc=0
  printf '%s\n' "$table" | _op_walk "$1" || rc=$?
  case "$rc" in
    0) return 0 ;;
    1) OPERATOR_WHY="it runs inside a Wolfmux pane (an agent's pane)" ;;
    2) OPERATOR_WHY="it runs under an agent CLI (claude or codex)" ;;
    4) OPERATOR_WHY="no terminal window or ssh login is among its parents (a detached or background process)" ;;
    5) OPERATOR_WHY="its only login is an ssh session while an ssh connection from this machine to itself is open" ;;
    6) OPERATOR_WHY="its terminal is not the one its login owns (a program such as script made a new one, or it is a Wolfmux pane's)" ;;
    *) OPERATOR_WHY="its parent processes could not be followed" ;;
  esac
  return 1
}

# operator_under_agent — 0 when this command runs in an agent's pane or below an agent CLI, or when that
# cannot be told. OPERATOR_WHY says which. For a caller that proves the person in another way (a touch):
# the Mac app has no terminal among its parents, and that alone is no reason here.
operator_under_agent() {
  local table rc=0
  table="$(_op_ps_table)" || table=""
  if [ -z "$table" ]; then
    OPERATOR_WHY="the process table could not be read"
    return 0
  fi
  OP_PANES="$(_op_pane_pids)"
  OP_PANE_TTYS="$(_op_pane_ttys)"
  OP_SSH_LOOP=0
  printf '%s\n' "$table" | _op_walk "$$" || rc=$?
  case "$rc" in
    0 | 4) return 1 ;;
    1) OPERATOR_WHY="it runs inside a Wolfmux pane (an agent's pane)" ;;
    2) OPERATOR_WHY="it runs under an agent CLI (claude or codex)" ;;
    *) OPERATOR_WHY="its parent processes do not look like those of the Mac app" ;;
  esac
  return 0
}

# --- the human as a READER (t83 review #2) -------------------------------------------------------
#
# operator_is_human asks for a login anchor (a Terminal window, an ssh login), because what it
# guards acts AS the human: send, grant, approve. Reading the human's own view (teamctl mail
# <role>, inbox, show, the `prefix N` popup) asks less, so the human is not locked out of VS Code,
# Warp, kitty or a shell inside tmux, where they work all day:
#   - the process has a terminal of its own,
#   - no agent CLI (claude, codex) is among its parents,
#   - it does not run in, or on the terminal of, a pane a Wolfmux record names as an agent's,
#   - and not BASH_ENV/ENV, nor an ssh login while an ssh connection to this machine is open.
# A plain shell pane in the Wolfmux session that no record names is the human's. A plain Claude
# Code chat outside any team is not (an agent CLI above it). Like the rest of this file it stops
# accidents and mistaken identities, not an agent set on passing (a double fork that reparents to
# launchd, then `script` for a terminal, passes; see ADR-0047 section 2).

# _op_agent_panes <pid|tty> — the pane pids (or terminals, no /dev/) of the Wolfmux panes that an
# agent record of any project on this machine names (pane_id in state/*/agents/*.json and
# state/*/teams/*/agents/*.json), one per line
_op_agent_panes() {
  local what="$1" ids bin name col
  ids=" $(/usr/bin/grep -h -o -E '"pane_id": *"%[0-9]+"' "${WOLFMUX_DATA:-$HOME/.wolfmux}"/state/*/agents/*.json \
    "${WOLFMUX_DATA:-$HOME/.wolfmux}"/state/*/teams/*/agents/*.json 2>/dev/null |
    /usr/bin/sed -E 's/.*"(%[0-9]+)"$/\1/' | /usr/bin/tr '\n' ' ')"
  [ "$ids" != " " ] || return 0
  col='#{pane_pid}'
  [ "$what" != tty ] || col='#{pane_tty}'
  while IFS= read -r bin; do
    [ -n "$bin" ] || continue
    for name in wolfmux ai-team "${WOLFMUX_TMUX_SOCKET:-}" "${WOLFMUX_LEGACY_SOCKET:-}"; do
      case "$name" in "" | *[!A-Za-z0-9._-]*) continue ;; esac
      {
        /usr/bin/env -u TMUX "$bin" -S "/private/tmp/tmux-$UID/$name" list-panes -a -F "#{pane_id} $col" 2>/dev/null </dev/null
        /usr/bin/env -u TMUX "$bin" -L "$name" list-panes -a -F "#{pane_id} $col" 2>/dev/null </dev/null
      } | /usr/bin/awk -v ids="$ids" 'index(ids, " " $1 " ") { sub(/^\/dev\//, "", $2); print $2 }'
    done
  done <<EOF
$(_op_tmux_bins)
EOF
  return 0
}

# operator_is_human_reader — 0 when this process may read as the human (the rule above).
# OPERATOR_WHY says why not, and what to run instead.
operator_is_human_reader() {
  local table rc me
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
  OP_PANES="$(_op_agent_panes pid)"
  OP_PANE_TTYS="$(_op_agent_panes tty)"
  OP_SSH_LOOP=0
  _op_ssh_loopback && OP_SSH_LOOP=1
  rc=0
  printf '%s\n' "$table" | _op_walk "$$" || rc=$?
  case "$rc" in
    4 | 6)
      # a here-string, not a pipe: awk exits at the first match and a pipe would make printf say
      # 'write error: Broken pipe' on stderr (t111). A here-string needs a writable TMPDIR: an unwritable
      # one makes this read as "no terminal" below, which refuses, so it is safe.
      me="$(/usr/bin/awk -v self="$$" '$1 == self { print $4; exit }' <<<"$table")"
      case "$me" in
        '' | '??' | '?' | -*) OPERATOR_WHY="it has no terminal of its own (a detached or background process)" ;;
        *)
          case " $(printf '%s' "$OP_PANE_TTYS" | /usr/bin/tr '\n' ' ') " in
            *" $me "*) OPERATOR_WHY="its terminal is an agent's pane" ;;
            *) return 0 ;;
          esac
          ;;
      esac
      ;;
    0) return 0 ;;
    1) OPERATOR_WHY="it runs inside an agent's pane" ;;
    2) OPERATOR_WHY="it runs under an agent CLI (Claude Code or Codex): a chat outside any team is not the human" ;;
    5) OPERATOR_WHY="its only login is an ssh session while an ssh connection from this machine to itself is open" ;;
    *) OPERATOR_WHY="its parent processes could not be followed" ;;
  esac
  OPERATOR_WHY="$OPERATOR_WHY; the human runs 'teamctl ${TEAMCTL_ARGS:-<command>}' in a terminal of their own (any app, inside tmux too), and an agent in a team runs 'teamctl mail' or 'teamctl inbox' in its own pane for its own"
  return 1
}

# operator_is_agent_caller — 0 when this process is an agent's (t83 review round 2 #2): an agent
# role in its environment (TEAM_ROLE or BEADS_ACTOR; tmx_boot keeps both out of the tmux server,
# so a key binding's run-shell has neither), or, by the process table, an agent's pane or an agent
# CLI (Claude Code, Codex) above it. A chain that cannot be followed counts as an agent's too.
# OPERATOR_WHY says which. For commands only a key binding of the human's runs (teamctl _popup):
# a popup's command runs below the tmux server on a terminal of its own, so it would pass
# operator_is_human_reader whoever asked tmux for it.
operator_is_agent_caller() {
  local table rc
  OPERATOR_WHY=""
  if [ -n "${TEAM_ROLE:-}" ] || [ -n "${BEADS_ACTOR:-}" ]; then
    OPERATOR_WHY="it has an agent role (${TEAM_ROLE:-$BEADS_ACTOR})"
    return 0
  fi
  table="$(_op_ps_table)" || table=""
  if [ -z "$table" ]; then
    OPERATOR_WHY="the process table could not be read"
    return 0
  fi
  OP_PANES="$(_op_agent_panes pid)"
  OP_PANE_TTYS=""
  OP_SSH_LOOP=0
  rc=0
  printf '%s\n' "$table" | _op_walk "$$" || rc=$?
  case "$rc" in
    1) OPERATOR_WHY="it runs inside an agent's pane" ;;
    2) OPERATOR_WHY="it runs under an agent CLI (Claude Code or Codex)" ;;
    3) OPERATOR_WHY="its parent processes could not be followed" ;;
    *) return 1 ;;
  esac
  return 0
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
      runner[pid] = ((base($6) ~ /^perl[0-9.]*$/ || $5 ~ /^perl[0-9.]*$/) && index(" " $0 " ", " " mark " ") > 0)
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
#   t58 #7: OPERATOR_CHECK_WHY says which 0 it is: "runner" (a parent IS the check runner), "noread"
# (ps gave no table) or "unclear" (this process is not in it, or the chain loops). A caller that
# words a refusal tells the last two apart from a check run, and may let them through when no
# proof is needed at all (lib/policy.sh: _policy_refuse_in_check).
operator_in_check_run() {
  local table rc=0
  OPERATOR_CHECK_WHY=""
  table="$(_op_ps_table)" || table=""
  if [ -z "$table" ]; then
    OPERATOR_CHECK_WHY=noread
    return 0
  fi
  printf '%s\n' "$table" | _op_check_walk "$$" || rc=$?
  [ "$rc" = 1 ] && return 1
  if [ "$rc" = 0 ]; then OPERATOR_CHECK_WHY=runner; else OPERATOR_CHECK_WHY=unclear; fi
  return 0
}

# operator_check_unsure_text "<what>" — the refusal for OPERATOR_CHECK_WHY noread / unclear
operator_check_unsure_text() {
  case "${OPERATOR_CHECK_WHY:-}" in
    noread) printf "'teamctl %s' was not run: the process table cannot be read (/bin/ps gave nothing), so this cannot be told apart from a check run. Try again; if it keeps failing, check that /bin/ps works here.\n" "${1:-this}" ;;
    *) printf "'teamctl %s' was not run: this process could not be followed up its parents in the process table, so this cannot be told apart from a check run. Try again.\n" "${1:-this}" ;;
  esac
}

# operator_refuse_in_check "<what>" — die 77 when operator_in_check_run says so (or WOLFMUX_IN_CHECK
# is set). For every manager or operator command: the checks of a task are its worker's code, run
# with the verifier's rights, and from the lead's own pane.
operator_refuse_in_check() {
  [ -z "${WOLFMUX_IN_CHECK:-}" ] || die "'teamctl ${1:-this}' does not run inside a check run (WOLFMUX_IN_CHECK is set): the code under test cannot act as its reviewer. Nothing was done." 77
  if operator_in_check_run; then
    [ "${OPERATOR_CHECK_WHY:-runner}" = runner ] || die "$(operator_check_unsure_text "${1:-this}")" 77
    die "'teamctl ${1:-this}' does not run inside a check run (a parent process is the check runner): the code under test cannot act as its reviewer. Nothing was done." 77
  fi
  return 0
}

# _op_tty — the terminal operator_confirm talks to
_op_tty() { printf '/dev/tty\n'; }

# _op_word — a one-time word: 6 lowercase letters from /dev/urandom (nothing when it cannot be read)
_op_word() {
  LC_ALL=C /usr/bin/tr -dc 'a-z' </dev/urandom 2>/dev/null | /usr/bin/head -c 6
}

# _op_stdin_is <tty> — 0 when this command's stdin is that terminal. For /dev/tty: the terminal
# stdin is (tty(1)) must be the controlling terminal of this process (ps). So
# `printf word | teamctl ...` and a program that feeds stdin while a terminal exists both fail.
_op_stdin_is() {
  local want="$1" have ctl
  [ -t 0 ] || return 1
  have="$(/usr/bin/tty 2>/dev/null)" || return 1
  if [ "$want" = /dev/tty ]; then
    ctl="$(/bin/ps -o tty= -p "$$" 2>/dev/null | /usr/bin/tr -d ' ')"
    case "$ctl" in "" | "??" | "?") return 1 ;; esac
    want="/dev/$ctl"
  fi
  [ "$have" = "$want" ]
}

# operator_confirm "<what>" — print "<what>" and a one-time random word on the terminal, and read
# a line back from it. 0 only when that line is the word. Refused (1) with no terminal (an agent's
# command, a cron job) and when stdin is not that terminal (a pipe: `yes | teamctl ...`). A fixed
# answer cannot be typed by automation that does not read the terminal first; a program that does
# read it (an agent driving Terminal with osascript, or one that owns the pseudo-terminal) still
# can: that is why operator_is_human comes first.
operator_confirm() {
  local what="${1:-go ahead}" tty word="" typed=""
  tty="$(_op_tty)"
  # the redirection fails when there is no controlling terminal; the subshell keeps the error quiet
  # (>> never truncates: the test seam may be a plain file)
  if ! (: <"$tty") 2>/dev/null || ! (: >>"$tty") 2>/dev/null; then
    printf 'teamctl: this needs a word typed on your own terminal, and there is none here (%s)\n' "$what" >&2
    return 1
  fi
  if ! _op_stdin_is "$tty"; then
    printf 'teamctl: this needs a word typed on your own terminal, and stdin is not that terminal (a pipe or a script feeds it); nothing was read (%s)\n' "$what" >&2
    return 1
  fi
  word="$(_op_word)"
  case "$word" in
    [a-z][a-z][a-z][a-z][a-z][a-z]) ;;
    *)
      printf 'teamctl: cannot make a one-time word (/dev/urandom); nothing was changed (%s)\n' "$what" >&2
      return 1
      ;;
  esac
  printf 'teamctl: %s\nTo go ahead, type this word: %s\n> ' "$what" "$word" >>"$tty" 2>/dev/null || return 1
  IFS= read -r typed <"$tty" 2>/dev/null || return 1
  [ "$typed" = "$word" ]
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

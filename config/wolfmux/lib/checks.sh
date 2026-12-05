#!/bin/bash
# checks.sh — run a task's checks: shell commands, one after the other, each with a timeout,
# either in a directory as it is or in a clean copy of one commit (release 2, task B).
#
#   checks_run <dir> <checks-json> <results-file>
#       Runs each command of the JSON array as `/bin/bash -c -- "<cmd>"` from <dir>, stdin at end
#       of file, in a process group of its own, with a fixed environment (below). Stops at the
#       first failure. Writes the results array of the schema 3 contract (5.1):
#       [{"cmd":"..","exit":0,"secs":3,"tail":"<last 40 lines>"}], under 65536 bytes.
#       Returns 0 when every check passed, 1 when one failed, 2 when it could not run them.
#   checks_run_clean <repo> <sha> <checks-json> <results-file>
#       The same, in a throwaway clone of <sha> (40 or 64 hex characters, or any name git
#       resolves to a commit); the clone is removed afterwards, also after a failure, a timeout or
#       a signal it can catch. A copy left by a runner that was killed with SIGKILL is removed by
#       the next checks_run_clean. 2 when the copy cannot be made.
#   checks_report <results-file> [<number of checks>]
#       The results as report text; nothing for an empty array. With the number of checks the
#       first line also says how many did not run ("1 of 5 passed, 3 not run").
#
# The environment of a check is not the caller's: it is built from nothing, with PATH set to
# CHECKS_PATH (/usr/bin:/bin:/usr/sbin:/sbin only), SHELL=/bin/bash, WOLFMUX_IN_CHECK=1, and only
# HOME, USER, LOGNAME, LANG, LC_ALL, LC_CTYPE and TMPDIR taken over. So BASH_ENV, ENV, SHELLOPTS,
# BASHOPTS, CDPATH, every GIT_*, TMUX* and WOLFMUX_* variable, the agent identity variables and
# interpreter hooks (PERL5OPT, NODE_OPTIONS, ...) never reach a check. CHECKS_PATH is set here
# and not read from the environment. The task contract has no PATH field: a project that needs
# more on PATH (Homebrew, node_modules/.bin) names the folders in the check itself, which the lead
# writes in the contract: "PATH=/opt/homebrew/bin:$PATH npm test". Only the folders a check names
# are searched, and only for that check.
# teamctl verify and accept refuse to run when WOLFMUX_IN_CHECK is set (lib/review.sh), and, since
# a check can drop that variable, also when one of their parent processes is this runner's perl
# helper, which carries CHECKS_MARK in its argv (operator_in_check_run, lib/operator.sh).
#
# The clean copy is `git clone --shared --no-checkout --template=` of the repository's common
# directory, then a detached checkout with core.hooksPath=/dev/null, both with
# GIT_CONFIG_GLOBAL=/dev/null and GIT_CONFIG_NOSYSTEM=1: none of the worker's hooks, filters
# (smudge, LFS) or ~/.gitconfig run, and the worker's repository gets no worktree entry.
#
# A timeout (WOLFMUX_CHECK_TIMEOUT seconds, default 600) sends TERM to the check's whole process
# group, then KILL two seconds later, and records exit 124. When a check ends, whatever it left
# running in its group is ended the same way. macOS has no timeout(1): /usr/bin/perl does it. The
# perl helper runs in the background and the runner waits for it, so INT, TERM or HUP to the
# runner end the check at once.
#
# These are the lead's commands run with the caller's rights: not a sandbox. A check still runs
# as the same macOS user and can read and write whatever that user can.
#
# Both runners are subshell functions: their traps, `unset`s and `cd`s never reach the caller.

CHECKS_TAIL_LINES=40
CHECKS_MAX_BYTES=64000 # the store refuses a results text over 65536 bytes
CHECKS_MAX=50          # the store takes 1 to 50 results
# The system folders only (root-owned, not writable by the user): /opt/homebrew/bin and
# /usr/local/bin are the user's, so a planted `npm` shim there would run in every verify (t53 fix 5).
CHECKS_PATH="/usr/bin:/bin:/usr/sbin:/sbin"
CHECKS_ENV_KEEP="HOME USER LOGNAME LANG LC_ALL LC_CTYPE TMPDIR"

# The marker the perl helper carries in its argv, for as long as the check runs: teamctl's manager
# commands walk their parent processes with ps and refuse below it (operator_in_check_run in
# lib/operator.sh). Fixed here, not taken from the environment; it must equal OPERATOR_CHECK_MARK.
CHECKS_MARK=WOLFMUX_CHECK_RUNNER

# The process-group runner. Arguments: <marker> <timeout> <output file> <command...>
# Exit: the command's exit, 128+n for a signal, 124 for a timeout. When the runner itself gets
# INT, TERM or HUP, it ends the group and dies of that signal, so the shell above sees it.
CHECKS_PERL='
use strict; use POSIX ();
my ($mark, $t, $out, @cmd) = @ARGV; # $mark: OPERATOR_CHECK_MARK, read from ps (lib/operator.sh)
my $pid = fork;
defined $pid or exit 2;
if ($pid == 0) {
  setpgrp(0, 0);
  open(STDIN, "<", "/dev/null") or POSIX::_exit(126);
  open(STDOUT, ">", $out) or POSIX::_exit(126);
  open(STDERR, ">&", \*STDOUT) or POSIX::_exit(126);
  exec { $cmd[0] } @cmd;
  POSIX::_exit(127);
}
setpgrp($pid, $pid);
my ($timed, $sig, $st) = (0, "");
my @sigs = grep { !(defined $SIG{$_} && $SIG{$_} eq "IGNORE") } qw(INT TERM HUP);
eval {
  local $SIG{ALRM} = sub { $timed = 1; die "alarm\n" };
  local @SIG{@sigs} = map { my $s = $_; sub { $sig = $s; die "sig\n" } } @sigs;
  alarm $t;
  waitpid($pid, 0) == $pid and $st = $?;
  alarm 0;
};
alarm 0;
$SIG{$_} = sub { $sig ||= $_[0] } for @sigs;
sub gone { waitpid($pid, POSIX::WNOHANG()) == $pid and !defined $st and $st = $?; return !kill(0, -$pid) }
kill "TERM", -$pid;
for (1 .. 20) { last if gone(); select(undef, undef, undef, 0.1) }
kill "KILL", -$pid unless gone();
if (!defined $st) { waitpid($pid, 0) == $pid and $st = $? }
if ($sig) { $SIG{$sig} = "DEFAULT"; kill $sig, $$; sleep 1; exit 128 }
exit 124 if $timed;
defined $st or exit 125;
exit(($st & 127) ? 128 + ($st & 127) : $st >> 8);
'

_checks_timeout() {
  local t="${WOLFMUX_CHECK_TIMEOUT:-}"
  case "$t" in
    "" | *[!0-9]* | 0*) printf '600\n' ;;
    *) printf '%s\n' "$t" ;;
  esac
}

# _checks_sweep — removes the clean copies of runners that no longer exist (a SIGKILL leaves one)
_checks_sweep() {
  local d p
  for d in "${TMPDIR:-/tmp}"/wm-verify.*; do
    [ -d "$d" ] && [ -f "$d/pid" ] || continue
    p="$(/bin/cat "$d/pid" 2>/dev/null)" || continue
    case "$p" in "" | *[!0-9]*) continue ;; esac
    /bin/ps -p "$p" >/dev/null 2>&1 && continue
    /bin/rm -rf "$d"
  done
}

checks_run() ( _checks_run_body "$@" ) # <dir> <checks-json> <results-file>

# _checks_run_body — checks_run without the subshell of its own: run it only in a subshell (as
# checks_run does, or behind & as checks_run_clean does, so that the pid of the job is the pid of
# the runner and its traps; a "( )" function behind & would fork twice).
_checks_run_body() {
  local dir="$1" checks="$2" results="$3"
  [ -n "${JQ_BIN:-}" ] && [ -x /usr/bin/perl ] && [ -x /usr/bin/env ] || exit 2
  [ -n "$dir" ] && [ -d "$dir" ] && [ -n "$results" ] || exit 2
  scratch="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/wm-checks.XXXXXX")" || exit 2
  hp=""
  trap '/bin/rm -rf "$scratch"' EXIT
  # A signal to this runner ends the helper (which ends the check's group) before it exits.
  _checks_stop() {
    trap '' INT TERM HUP
    if [ -n "$hp" ]; then
      /bin/kill -TERM "$hp" 2>/dev/null
      wait "$hp" 2>/dev/null
    fi
    exit "$1"
  }
  trap '_checks_stop 130' INT
  trap '_checks_stop 143' TERM
  trap '_checks_stop 129' HUP
  printf '%s' "$checks" >"$scratch/checks.json" || exit 2
  n="$("$JQ_BIN" -r --argjson max "$CHECKS_MAX" \
    'if type == "array" and length <= $max and all(.[]; type == "string") then length else error("bad") end' \
    "$scratch/checks.json" 2>/dev/null)" || exit 2
  cd "$dir" || exit 2
  envs=(PATH="$CHECKS_PATH" SHELL=/bin/bash WOLFMUX_IN_CHECK=1)
  for v in $CHECKS_ENV_KEEP; do
    if [ -n "${!v+x}" ]; then envs+=("$v=${!v}"); fi
  done
  timeout="$(_checks_timeout)"
  : >"$scratch/elements" || exit 2
  rc=0 i=0
  while [ "$i" -lt "$n" ]; do
    cmd="$("$JQ_BIN" -j --argjson i "$i" '.[$i]' "$scratch/checks.json")" || exit 2
    start=$SECONDS
    /usr/bin/env -i "${envs[@]}" /usr/bin/perl -e "$CHECKS_PERL" "$CHECKS_MARK" "$timeout" "$scratch/out" /bin/bash -c -- "$cmd" </dev/null &
    hp=$!
    wait "$hp"
    code=$?
    hp=""
    secs=$((SECONDS - start))
    /usr/bin/tail -n "$CHECKS_TAIL_LINES" "$scratch/out" 2>/dev/null | /usr/bin/tail -c 16384 >"$scratch/tail"
    "$JQ_BIN" -c --argjson i "$i" --argjson exit "$code" --argjson secs "$secs" \
      --rawfile tail "$scratch/tail" \
      '{cmd: .[$i], exit: $exit, secs: $secs, tail: ($tail | rtrimstr("\n"))}' \
      "$scratch/checks.json" >>"$scratch/elements" || exit 2
    i=$((i + 1))
    if [ "$code" != 0 ]; then rc=1; break; fi
  done
  # Fit the store's limit: cut the tails (keeping their ends) and, only when that is not enough,
  # the commands, halving until the text fits.
  "$JQ_BIN" -cs --argjson max "$CHECKS_MAX_BYTES" '
    def cut(t; c): map(.tail |= (if length > t then .[length - t:] else . end)
                     | .cmd |= (if length > c then .[:c] + " ..." else . end));
    def fit(t; c): cut(t; c) as $r
      | if ($r | tojson | utf8bytelength) < $max or (t == 0 and c == 0) then $r
        elif t > 0 then fit((t / 2) | floor; c)
        else fit(0; (c / 2) | floor) end;
    fit(20000; 70000)' "$scratch/elements" >"$scratch/results" || exit 2
  /bin/mv -f "$scratch/results" "$results" || exit 2
  exit "$rc"
}

checks_run_clean() ( # <repo> <sha> <checks-json> <results-file>
  repo="$1" sha="$2" checks="$3" results="$4"
  [ -n "${GIT_BIN:-}" ] && [ -n "$repo" ] && [ -d "$repo" ] || exit 2
  case "$sha" in "" | -*) exit 2 ;; esac
  # No GIT_* of the caller (GIT_DIR, GIT_CONFIG_*, GIT_EXEC_PATH ...), no global or system config.
  for v in $(compgen -e); do
    case "$v" in GIT_*) unset "$v" ;; esac
  done
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_TERMINAL_PROMPT=0
  "$GIT_BIN" -C "$repo" rev-parse --git-dir >/dev/null 2>&1 || exit 2
  full="$("$GIT_BIN" -C "$repo" rev-parse --verify --quiet "$sha^{commit}" 2>/dev/null)" || exit 2
  [ -n "$full" ] || exit 2
  common="$("$GIT_BIN" -C "$repo" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || exit 2
  [ -n "$common" ] && [ -d "$common" ] || exit 2
  _checks_sweep
  base="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/wm-verify.XXXXXX")" || exit 2
  tree="$base/tree"
  cp=""
  cleanup() {
    trap '' INT TERM HUP
    if [ -n "$cp" ]; then
      /bin/kill -TERM "$cp" 2>/dev/null
      wait "$cp" 2>/dev/null
    fi
    /bin/rm -rf "$base"
  }
  trap cleanup EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  trap 'exit 129' HUP
  # The pid of this runner, for _checks_sweep: sh's parent is this subshell (bash 3.2 has no BASHPID).
  /bin/sh -c 'echo "$PPID"' >"$base/pid" || exit 2
  "$GIT_BIN" clone -q --shared --no-checkout --template= "$common" "$tree" >/dev/null 2>&1 || exit 2
  "$GIT_BIN" -c core.hooksPath=/dev/null -C "$tree" checkout -q --detach "$full" >/dev/null 2>&1 || exit 2
  # In the background, so that a signal to this runner is handled at once, not after the check.
  _checks_run_body "$tree" "$checks" "$results" &
  cp=$!
  wait "$cp"
  rc=$?
  cp=""
  exit "$rc"
)

checks_report() { # <results-file> [<number of checks>]
  local total="${2:-}"
  case "$total" in *[!0-9]*) total="" ;; esac
  [ -n "${JQ_BIN:-}" ] && [ -r "${1:-}" ] || return 1
  "$JQ_BIN" -r --arg total "$total" '
    def one: split("\n") | .[0] + (if length > 1 then " ..." else "" end);
    if type != "array" or length == 0 then empty else
      (if $total == "" then length else ([($total | tonumber), length] | max) end) as $n
      | "Checks: \(map(select(.exit == 0)) | length) of \($n) passed"
        + (if $n > length then ", \($n - length) not run" else "" end),
      (.[] | if .exit == 0 then "  pass  \(.cmd | one)  (\(.secs)s)"
             else "  FAIL  \(.cmd | one)  ("
                  + (if .exit == 124 then "timed out" else "exit \(.exit)" end)
                  + ", \(.secs)s)",
                  (.tail | select(length > 0) | split("\n")[] | "        | " + .)
             end)
    end' "$1"
}

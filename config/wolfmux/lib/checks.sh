#!/bin/bash
# checks.sh — run a task's checks: shell commands, one after the other, each with a timeout,
# either in a directory as it is or in a clean copy of one commit (release 2, task B).
#
#   checks_run <dir> <checks-json> <results-file>
#       Runs each command of the JSON array as `/bin/bash -c "<cmd>"` from <dir>, stdin at end of
#       file, without the agent identity variables, in a process group of its own. Stops at the
#       first failure. Writes the results array of the schema 3 contract (5.1):
#       [{"cmd":"..","exit":0,"secs":3,"tail":"<last 40 lines>"}], under 65536 bytes.
#       Returns 0 when every check passed, 1 when one failed, 2 when it could not run them.
#   checks_run_clean <repo> <sha> <checks-json> <results-file>
#       The same, in a throwaway detached worktree of <sha>; the worktree is removed afterwards,
#       also after a failure, a timeout or a signal. 2 when the copy cannot be made.
#   checks_report <results-file>
#       The results as report text; nothing for an empty array.
#
# A timeout (WOLFMUX_CHECK_TIMEOUT seconds, default 600) sends TERM to the check's whole process
# group, then KILL two seconds later, and records exit 124. When a check ends, whatever it left
# running in its group is ended the same way. macOS has no timeout(1): /usr/bin/perl does it.
#
# These are the lead's commands run with the caller's rights. That is not a security boundary.
#
# Both runners are subshell functions: their traps, `unset`s and `cd`s never reach the caller.

CHECKS_TAIL_LINES=40
CHECKS_MAX_BYTES=64000 # the store refuses a results text over 65536 bytes
CHECKS_MAX=50          # the store takes 1 to 50 results

# The process-group runner. Arguments: <timeout> <output file> <command...>
# Exit: the command's exit, 128+n for a signal, 124 for a timeout. When the runner itself gets
# INT, TERM or HUP, it ends the group and dies of that signal, so the shell above sees it.
CHECKS_PERL='
use strict; use POSIX ();
my ($t, $out, @cmd) = @ARGV;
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

checks_run() ( # <dir> <checks-json> <results-file>
  dir="$1" checks="$2" results="$3"
  [ -n "${JQ_BIN:-}" ] && [ -x /usr/bin/perl ] || exit 2
  [ -n "$dir" ] && [ -d "$dir" ] && [ -n "$results" ] || exit 2
  scratch="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/wm-checks.XXXXXX")" || exit 2
  trap '/bin/rm -rf "$scratch"' EXIT
  printf '%s' "$checks" >"$scratch/checks.json" || exit 2
  n="$("$JQ_BIN" -r --argjson max "$CHECKS_MAX" \
    'if type == "array" and length <= $max and all(.[]; type == "string") then length else error("bad") end' \
    "$scratch/checks.json" 2>/dev/null)" || exit 2
  cd "$dir" || exit 2
  unset TEAM_ROLE BEADS_ACTOR BEADS_DIR WOLFMUX_IDENTITY
  timeout="$(_checks_timeout)"
  : >"$scratch/elements" || exit 2
  rc=0 i=0
  while [ "$i" -lt "$n" ]; do
    cmd="$("$JQ_BIN" -j --argjson i "$i" '.[$i]' "$scratch/checks.json")" || exit 2
    start=$SECONDS
    /usr/bin/perl -e "$CHECKS_PERL" "$timeout" "$scratch/out" /bin/bash -c "$cmd"
    code=$?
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
)

checks_run_clean() ( # <repo> <sha> <checks-json> <results-file>
  repo="$1" sha="$2" checks="$3" results="$4"
  [ -n "${GIT_BIN:-}" ] && [ -n "$repo" ] && [ -d "$repo" ] || exit 2
  case "$sha" in "" | -*) exit 2 ;; esac
  "$GIT_BIN" -C "$repo" rev-parse --git-dir >/dev/null 2>&1 || exit 2
  full="$("$GIT_BIN" -C "$repo" rev-parse --verify --quiet "$sha^{commit}" 2>/dev/null)" || exit 2
  [ -n "$full" ] || exit 2
  base="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/wm-verify.XXXXXX")" || exit 2
  tree="$base/tree"
  cleanup() {
    trap '' INT TERM HUP
    if [ -e "$tree" ] || [ -e "$base" ]; then
      "$GIT_BIN" -C "$repo" worktree remove --force "$tree" >/dev/null 2>&1 ||
        { /bin/rm -rf "$base"; "$GIT_BIN" -C "$repo" worktree prune >/dev/null 2>&1; }
      /bin/rm -rf "$base"
    fi
  }
  trap cleanup EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  trap 'exit 129' HUP
  "$GIT_BIN" -C "$repo" worktree add --detach "$tree" "$full" >/dev/null 2>&1 || exit 2
  checks_run "$tree" "$checks" "$results"
)

checks_report() { # <results-file>
  [ -n "${JQ_BIN:-}" ] && [ -r "${1:-}" ] || return 1
  "$JQ_BIN" -r '
    def one: split("\n") | .[0] + (if length > 1 then " ..." else "" end);
    if type != "array" or length == 0 then empty else
      "Checks: \(map(select(.exit == 0)) | length) of \(length) passed",
      (.[] | if .exit == 0 then "  pass  \(.cmd | one)  (\(.secs)s)"
             else "  FAIL  \(.cmd | one)  ("
                  + (if .exit == 124 then "timed out" else "exit \(.exit)" end)
                  + ", \(.secs)s)",
                  (.tail | select(length > 0) | split("\n")[] | "        | " + .)
             end)
    end' "$1"
}

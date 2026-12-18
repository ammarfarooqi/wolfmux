#!/bin/bash
# run-suite.sh <log-dir> <suite>...: the clean-clone gate. Runs suites one after the other, each
# with a clean environment (env -i: HOME, PATH, TERM, USER, LANG=en_US.UTF-8 (tests/inbox.sh
# compares badge glyphs) and WOLFMUX_HOME of this checkout, nothing else), and DETACHED (t111):
# each suite is started with a double fork and setsid, so no agent CLI and no agent pane is above
# it. From an agent's pane the process tree says "agent" and a suite that plays the human fails
# 19 to 34 checks for that reason alone; detached it does not. (WOLFMUX_SUITE_ATTACHED=1 runs them
# in this shell instead: a suite that needs a terminal of its own then SKIPs, exit 78.)
#
# Each suite's full output goes to <log-dir>/<suite>.log. Stdout gets one line per suite and a table:
#   suite  result  exit  seconds  pass  FAIL  XFAIL  UNEXPECTED  SKIP
# result is pass | partial | FAIL | TIMEOUT | SKIPPED.
#   partial  it ran and passed, but printed "  SKIP  <name>" for some single checks (SKIP column).
#            Not a pass: the last line names the suite and the number.
#   FAIL     its exit is neither 0 nor 78, or its log holds a '  FAIL' line.
#   TIMEOUT  it ran longer than WOLFMUX_SUITE_TIMEOUT seconds (default 1800; the slowest suite takes
#            about 10 minutes). Its process group is killed. A timeout is a real failure.
#   SKIPPED  it exited 78 (needs a terminal of its own), or its log holds a 'SKIPPED' line, or it ran
#            no check at all (no '  pass' and no '  FAIL' line): a suite that compared nothing is
#            never a pass.
# XFAIL = a check marked expected-fail (not built yet); UNEXPECTED = a marked check that now passes
# (remove its mark).
#
# Exit: 0 every suite ran and passed (expected-fail checks allowed);
#       1 a real failure or a timeout;
#       2 no real failure, but a suite was skipped or an expected-fail check passed unexpectedly,
#       or a suite passed with single checks skipped (result partial).
# The LAST line says which.
#
# Killed (INT, TERM, HUP, ALRM): the suite that is running is killed with its whole process group.
#
# CTO_OFF_OLD_TREE, CTO_OFF_OLD_REF and INTEGRATION_OLD_TREE, when set, are passed through to the suites (env -i drops all else).
#
#   tests/research/run-suite.sh /tmp/gate jobs human-inbox-keys inbox nudge-typing dashboard
set -u
here="$(cd "$(dirname "$0")/../.." && pwd -P)"
logs="$1"
shift
/bin/mkdir -p "$logs"
logs="$(cd "$logs" && pwd -P)"
cd "$here" || exit 1

# TERM=dumb (an agent's shell) kills a fake tmux client: "terminal does not support clear" (t111)
term="${TERM:-xterm-256color}"
case "$term" in dumb | unknown | "") term=xterm-256color ;; esac
export term
limit="${WOLFMUX_SUITE_TIMEOUT:-1800}"
case "$limit" in '' | *[!0-9]*) limit=1800 ;; esac

cur_suite=""
# kill_suite <suite>: the process group of the suite, TERM first, KILL when it is still there. The
# group id is written by the suite's own shell (the pid file); a pid that is not a group leader has
# no group of that number, so the group id, not the pid, is what is saved.
kill_suite() {
  local g
  g="$(cat "$logs/$1.pid" 2>/dev/null)"
  case "$g" in '' | *[!0-9]*) return 0 ;; esac
  kill -TERM -- "-$g" 2>/dev/null
  local i=0
  while [ "$i" -lt 6 ] && kill -0 -- "-$g" 2>/dev/null; do
    /bin/sleep 1
    i=$((i + 1))
  done
  kill -KILL -- "-$g" 2>/dev/null
  return 0
}
on_signal() {
  trap '' INT TERM HUP ALRM
  [ -z "$cur_suite" ] || kill_suite "$cur_suite"
  exit 130
}
trap on_signal INT TERM HUP ALRM

total=0
real=0
real_list=""
skipped=0
skipped_list=""
partial=0
partial_list=""
unexp=0
rows=""
for suite in "$@"; do
  total=$((total + 1))
  start="$(/bin/date +%s)"
  log="$logs/$suite.log"
  /bin/rm -f "$log" "$logs/$suite.rc" "$logs/$suite.pid"
  timed_out=""
  if [ -n "${WOLFMUX_SUITE_ATTACHED:-}" ]; then
    # no timeout(1) on this Mac: perl's alarm ends the suite (SIGALRM), exit 142
    /usr/bin/env -i HOME="$HOME" PATH="$PATH" TERM="$term" USER="${USER:-$(/usr/bin/id -un)}" LANG=en_US.UTF-8 \
      ${CTO_OFF_OLD_TREE:+"CTO_OFF_OLD_TREE=$CTO_OFF_OLD_TREE"} ${CTO_OFF_OLD_REF:+"CTO_OFF_OLD_REF=$CTO_OFF_OLD_REF"} ${INTEGRATION_OLD_TREE:+"INTEGRATION_OLD_TREE=$INTEGRATION_OLD_TREE"} \
      WOLFMUX_HOME="$here/config/wolfmux" /usr/bin/perl -e 'alarm shift; exec @ARGV' "$limit" bash "tests/$suite.sh" >"$log" 2>&1
    code=$?
    [ "$code" -ne 142 ] || timed_out=1
  else
    cur_suite="$suite"
    # perl: fork, setsid, fork, exec. The grandchild has no parent that is an agent and no terminal.
    # It writes its process GROUP id (the first child, which called setsid, leads the group) and, when
    # the suite ends, its exit code.
    /usr/bin/perl -e 'use POSIX; fork and exit; POSIX::setsid(); fork and exit; exec @ARGV' \
      /bin/bash -c '
        /bin/ps -o pgid= -p $$ | /usr/bin/tr -d " " >"$1/$2.pid"
        /usr/bin/env -i HOME="$HOME" PATH="$PATH" TERM="$term" USER="${USER:-$(/usr/bin/id -un)}" LANG=en_US.UTF-8 \
      ${CTO_OFF_OLD_TREE:+"CTO_OFF_OLD_TREE=$CTO_OFF_OLD_TREE"} ${CTO_OFF_OLD_REF:+"CTO_OFF_OLD_REF=$CTO_OFF_OLD_REF"} ${INTEGRATION_OLD_TREE:+"INTEGRATION_OLD_TREE=$INTEGRATION_OLD_TREE"} \
          WOLFMUX_HOME="$3/config/wolfmux" bash "tests/$2.sh" >"$1/$2.log" 2>&1 </dev/null
        echo $? >"$1/$2.rc.tmp"
        /bin/mv "$1/$2.rc.tmp" "$1/$2.rc"
      ' _ "$logs" "$suite" "$here"
    n=0
    while [ ! -s "$logs/$suite.rc" ]; do
      /bin/sleep 2
      n=$((n + 1))
      # a suite that has not started in 60 s, or whose process is gone without a code: say so
      if [ "$n" -gt 30 ] && [ ! -s "$logs/$suite.pid" ]; then
        # it never started: that is a FAILURE (code 99), and whatever did start is killed, best effort
        p="$(/usr/bin/pgrep -f "_ $logs $suite $here" | /usr/bin/head -1)"
        if [ -n "$p" ]; then
          g="$(/bin/ps -o pgid= -p "$p" | /usr/bin/tr -d " ")"
          case "$g" in '' | *[!0-9]*) ;; *) kill -KILL -- "-$g" 2>/dev/null ;; esac
        fi
        echo 99 >"$logs/$suite.rc"
        break
      fi
      if [ "$(($(/bin/date +%s) - start))" -gt "$limit" ]; then
        kill_suite "$suite"
        timed_out=1
        echo 124 >"$logs/$suite.rc"
        break
      fi
      if [ -s "$logs/$suite.pid" ] && ! kill -0 -- "-$(cat "$logs/$suite.pid")" 2>/dev/null && [ ! -s "$logs/$suite.rc" ]; then
        /bin/sleep 1
        [ -s "$logs/$suite.rc" ] || echo 98 >"$logs/$suite.rc"
      fi
    done
    cur_suite=""
    code="$(cat "$logs/$suite.rc")"
  fi
  [ -r "$log" ] || : >"$log"
  secs=$(($(/bin/date +%s) - start))
  # a failing check prints '  FAIL  x' (most suites) or 'FAIL: x' (clock); a passing one '  pass  x', '  ok    x'
  # (policy-1b, reader) or nothing (clock). Then the SUMMARY lines are read: a line that does NOT start with
  # two spaces (those are checks) and holds both numbers, in either word order: 'N passed, M failed' or
  # 'passed N, failed M' (any fixed prefix; 'passed: N  failed: M' too), with an optional skipped count.
  # Every summary counts: failed is the SUM of all, skipped the LARGEST, passed the LAST summary's.
  nfail="$(/usr/bin/grep -cE '^  FAIL|^FAIL:' "$log")"
  npass="$(/usr/bin/grep -ciE '^  (pass|ok)' "$log")"
  sums="$(/usr/bin/perl -ne '
    next if /^  /;
    my ($p, $f);
    if (/(\d+) passed\W+(\d+) failed/i) { ($p, $f) = ($1, $2) }
    elsif (/passed[: ]+(\d+)\W+failed[: ]+(\d+)/i) { ($p, $f) = ($1, $2) }
    else { next }
    my $s = /(\d+) skipped/i ? $1 : /skipped[: ]+(\d+)/i ? $1 : 0;
    $pass = $p; $fail += $f; $skip = $s if $s > $skip;
    END { print(($pass + 0) . " " . ($fail + 0) . " " . ($skip + 0)) }
  ' "$log")"
  spass=0; sfail=0; sskip=0
  [ -z "$sums" ] || read -r spass sfail sskip <<<"$sums"
  # no per-check pass line: take the pass count from the summary; a stated failure is a failure whatever
  # the exit code
  [ "$npass" -ne 0 ] || npass="$spass"
  [ "$sfail" -le "$nfail" ] || nfail="$sfail"
  nx="$(/usr/bin/grep -c '^  XFAIL' "$log")"
  nu="$(/usr/bin/grep -c '^  UNEXPECTED PASS' "$log")"
  nskip="$(/usr/bin/grep -c '^SKIPPED' "$log")"
  # a suite that skips single checks prints '  SKIP  <name>' for each (dashboard, smoke, disk, providers,
  # beads-hotpath) and still exits 0: those are counted, named in the last line, and end the run with 2
  ncheckskip="$(/usr/bin/grep -ci '^  skip  ' "$log")"
  # a skip count stated in a summary counts too; where both forms are there, the larger (never twice)
  [ "$sskip" -le "$ncheckskip" ] || ncheckskip="$sskip"
  unexp=$((unexp + nu))
  if [ -n "$timed_out" ]; then
    res="TIMEOUT"
    real=$((real + 1))
    real_list="$real_list $suite(TIMEOUT)"
  elif [ "$code" -eq 78 ]; then
    res="SKIPPED"
    skipped=$((skipped + 1))
    skipped_list="$skipped_list $suite"
  elif [ "$code" -ne 0 ] || [ "$nfail" -ne 0 ]; then
    res="FAIL"
    real=$((real + 1))
    real_list="$real_list $suite"
  elif [ "$nskip" -ne 0 ] || [ "$npass" -eq 0 ]; then
    # exit 0 with a SKIPPED line, or with no check run at all: nothing was proved
    res="SKIPPED"
    skipped=$((skipped + 1))
    skipped_list="$skipped_list $suite"
  elif [ "$ncheckskip" -ne 0 ]; then
    # ran and passed, but some checks were skipped: not "everything proved"
    res="partial"
    partial=$((partial + 1))
    partial_list="$partial_list $suite($ncheckskip)"
  else
    res="pass"
  fi
  printf '%s: %s, exit %s, %ss, last: %s\n' "$suite" "$res" "$code" "$secs" "$(/usr/bin/tail -n 1 "$log")"
  rows="$rows$(printf '%-24s %-8s %5s %6s %6s %5s %6s %10s %5s' "$suite" "$res" "$code" "$secs" "$npass" "$nfail" "$nx" "$nu" "$ncheckskip")
"
done

printf '\n%-24s %-8s %5s %6s %6s %5s %6s %10s %5s\n' suite result exit secs pass FAIL XFAIL UNEXPECTED SKIP
printf '%s' "$rows"
echo
note=""
[ "$skipped" -eq 0 ] || note="$note; $skipped skipped (not run, or nothing compared:$skipped_list)"
[ "$partial" -eq 0 ] || note="$note; $partial suite(s) passed with checks skipped (suite(number of checks):$partial_list)"
[ "$unexp" -eq 0 ] || note="$note; $unexp expected-fail check(s) now PASS: remove their mark"
if [ "$real" -ne 0 ]; then
  printf 'RESULT: REAL FAILURE in %d of %d suite(s):%s%s (exit 1)\n' "$real" "$total" "$real_list" "$note"
  exit 1
fi
if [ -n "$note" ]; then
  printf 'RESULT: no real failure in %d suite(s), but NOT all ran and passed%s (exit 2)\n' "$total" "$note"
  exit 2
fi
printf 'RESULT: every suite ran and passed: %d suite(s), no failure, nothing skipped (exit 0)\n' "$total"
exit 0

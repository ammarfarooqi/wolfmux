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
#   suite  result  exit  seconds  pass  FAIL  XFAIL  UNEXPECTED  skipped
# result is pass | FAIL | SKIPPED. A suite is a REAL FAILURE when its exit is neither 0 nor 78, or
# when its log holds a '  FAIL' line. XFAIL = a check marked expected-fail (not built yet);
# UNEXPECTED = a marked check that now passes (remove its mark). The LAST line says plainly whether
# anything is a real failure. Exit: 0 no real failure, 1 a real failure.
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
cur_pid=""
trap '[ -z "$cur_pid" ] || kill -TERM -- "-$cur_pid" 2>/dev/null; exit 130' INT TERM

total=0
real=0
real_list=""
skipped=0
skipped_list=""
unexp=0
rows=""
for suite in "$@"; do
  total=$((total + 1))
  start="$(/bin/date +%s)"
  log="$logs/$suite.log"
  /bin/rm -f "$log" "$logs/$suite.rc" "$logs/$suite.pid"
  if [ -n "${WOLFMUX_SUITE_ATTACHED:-}" ]; then
    /usr/bin/env -i HOME="$HOME" PATH="$PATH" TERM="$term" USER="${USER:-$(/usr/bin/id -un)}" LANG=en_US.UTF-8 \
      WOLFMUX_HOME="$here/config/wolfmux" bash "tests/$suite.sh" >"$log" 2>&1
    code=$?
  else
    # perl: fork, setsid, fork, exec. The grandchild has no parent that is an agent and no terminal.
    # It writes its own pid (its process group) and, when the suite ends, its exit code.
    /usr/bin/perl -e 'use POSIX; fork and exit; POSIX::setsid(); fork and exit; exec @ARGV' \
      /bin/bash -c '
        echo $$ >"$1/$2.pid"
        /usr/bin/env -i HOME="$HOME" PATH="$PATH" TERM="$term" USER="${USER:-$(/usr/bin/id -un)}" LANG=en_US.UTF-8 \
          WOLFMUX_HOME="$3/config/wolfmux" bash "tests/$2.sh" >"$1/$2.log" 2>&1 </dev/null
        echo $? >"$1/$2.rc.tmp"
        /bin/mv "$1/$2.rc.tmp" "$1/$2.rc"
      ' _ "$logs" "$suite" "$here"
    n=0
    while [ ! -s "$logs/$suite.rc" ]; do
      [ -n "$cur_pid" ] || cur_pid="$(cat "$logs/$suite.pid" 2>/dev/null)"
      /bin/sleep 2
      n=$((n + 1))
      # a suite that has not started in 60 s, or whose process is gone without a code: say so
      if [ "$n" -gt 30 ] && [ ! -s "$logs/$suite.pid" ]; then
        echo 99 >"$logs/$suite.rc"
        break
      fi
      if [ -s "$logs/$suite.pid" ] && ! kill -0 "$(cat "$logs/$suite.pid")" 2>/dev/null && [ ! -s "$logs/$suite.rc" ]; then
        /bin/sleep 1
        [ -s "$logs/$suite.rc" ] || echo 98 >"$logs/$suite.rc"
      fi
    done
    cur_pid=""
    code="$(cat "$logs/$suite.rc")"
  fi
  [ -r "$log" ] || : >"$log"
  secs=$(($(/bin/date +%s) - start))
  nfail="$(/usr/bin/grep -c '^  FAIL' "$log")"
  npass="$(/usr/bin/grep -c '^  pass' "$log")"
  nx="$(/usr/bin/grep -c '^  XFAIL' "$log")"
  nu="$(/usr/bin/grep -c '^  UNEXPECTED PASS' "$log")"
  unexp=$((unexp + nu))
  if [ "$code" -eq 78 ]; then
    res="SKIPPED"
    skipped=$((skipped + 1))
    skipped_list="$skipped_list $suite"
  elif [ "$code" -ne 0 ] || [ "$nfail" -ne 0 ]; then
    res="FAIL"
    real=$((real + 1))
    real_list="$real_list $suite"
  else
    res="pass"
  fi
  printf '%s: %s, exit %s, %ss, last: %s\n' "$suite" "$res" "$code" "$secs" "$(/usr/bin/tail -n 1 "$log")"
  rows="$rows$(printf '%-24s %-8s %5s %6s %6s %5s %6s %10s' "$suite" "$res" "$code" "$secs" "$npass" "$nfail" "$nx" "$nu")
"
done

printf '\n%-24s %-8s %5s %6s %6s %5s %6s %10s\n' suite result exit secs pass FAIL XFAIL UNEXPECTED
printf '%s' "$rows"
echo
note=""
[ "$skipped" -eq 0 ] || note="$note; $skipped skipped (not run, need a terminal of their own:$skipped_list)"
[ "$unexp" -eq 0 ] || note="$note; $unexp expected-fail check(s) now PASS: remove their mark"
if [ "$real" -eq 0 ]; then
  printf 'RESULT: no real failure in %d suite(s)%s\n' "$total" "$note"
  exit 0
fi
printf 'RESULT: REAL FAILURE in %d of %d suite(s):%s%s\n' "$real" "$total" "$real_list" "$note"
exit 1

#!/bin/bash
# runner.sh — tests/research/run-suite.sh itself (t111 round 2). It runs a COPY of the runner over
# fake suites in a throwaway folder, so it needs no tmux and no store:
#   1. the runner killed (TERM) leaves nothing of its suite running 5 s later (the saved id is the
#      process GROUP, so the group kill finds it);
#   2. a suite that runs past WOLFMUX_SUITE_TIMEOUT is killed and shows TIMEOUT, exit 1;
#   3. a suite that exits 0 with a SKIPPED line, or ran no check, is SKIPPED, never a pass;
#   4. the exit code: 0 all passed, 1 a real failure, 2 a skip or an unexpected pass.
#
#   tests/runner.sh
set -u
REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/wm-runner.XXXXXX")"
WORK="$(cd "$WORK" && pwd -P)"
passed=0
failed=0
check() {
  if eval "$2" >/dev/null 2>&1; then
    passed=$((passed + 1))
    printf '  pass  %s\n' "$1"
  else
    failed=$((failed + 1))
    printf '  FAIL  %s\n' "$1"
  fi
}
cleanup() {
  pkill -f "sleep 31337" 2>/dev/null
  /bin/rm -rf "$WORK"
}
trap cleanup EXIT

T="$WORK/tree"
/bin/mkdir -p "$T/tests/research" "$T/config/wolfmux"
/bin/cp "$REPO/tests/research/run-suite.sh" "$T/tests/research/run-suite.sh"
# fake suites
printf '#!/bin/bash\necho "  pass  one"\necho "ok: 1 passed"\n' >"$T/tests/ok.sh"
printf '#!/bin/bash\necho "  pass  one"\necho "  FAIL  two"\nexit 1\n' >"$T/tests/bad.sh"
printf '#!/bin/bash\necho "SKIPPED: nothing to compare with"\nexit 0\n' >"$T/tests/silentskip.sh"
printf '#!/bin/bash\necho "ran nothing"\nexit 0\n' >"$T/tests/empty.sh"
printf '#!/bin/bash\necho "needs a terminal"\nexit 78\n' >"$T/tests/needsterm.sh"
printf '#!/bin/bash\necho "  pass  one"\necho "  UNEXPECTED PASS  tagged"\nexit 0\n' >"$T/tests/unexp.sh"
printf '#!/bin/bash\necho "  pass  one"\n/bin/sleep 31337 &\n/bin/sleep 31337\n' >"$T/tests/sleeper.sh"
run() { # <log-dir> <suite>... ; sets RUN_OUT and RUN_RC
  local d="$1"
  shift
  RUN_OUT="$(bash "$T/tests/research/run-suite.sh" "$WORK/$d" "$@" 2>&1)"
  RUN_RC=$?
}

echo "== exit codes and results"
run a ok
check "all passed: exit 0 and the last line says so" '[ "$RUN_RC" -eq 0 ] && printf "%s" "$RUN_OUT" | tail -1 | grep -q "every suite ran and passed"'
run b ok bad
check "a real failure: exit 1, REAL FAILURE on the last line" '[ "$RUN_RC" -eq 1 ] && printf "%s" "$RUN_OUT" | tail -1 | grep -q "REAL FAILURE"'
run c ok needsterm
check "a suite that exits 78: SKIPPED, exit 2" '[ "$RUN_RC" -eq 2 ] && printf "%s" "$RUN_OUT" | grep -q "^needsterm: SKIPPED" && printf "%s" "$RUN_OUT" | tail -1 | grep -q "NOT all ran"'
run d silentskip
check "exit 0 with a SKIPPED line is SKIPPED, never pass (exit 2)" '[ "$RUN_RC" -eq 2 ] && printf "%s" "$RUN_OUT" | grep -q "^silentskip: SKIPPED"'
run e empty
check "exit 0 and no check run at all is SKIPPED, never pass (exit 2)" '[ "$RUN_RC" -eq 2 ] && printf "%s" "$RUN_OUT" | grep -q "^empty: SKIPPED"'
run f unexp
check "an expected-fail check that passes: exit 2, the last line says to remove the mark" '[ "$RUN_RC" -eq 2 ] && printf "%s" "$RUN_OUT" | tail -1 | grep -q "now PASS"'
run g needsterm bad
check "a real failure outranks a skip: exit 1" '[ "$RUN_RC" -eq 1 ]'

echo "== a time limit"
start=$(date +%s)
WOLFMUX_SUITE_TIMEOUT=6 run h sleeper ok
secs=$(($(date +%s) - start))
check "a suite past its limit shows TIMEOUT, exit 1, and the next suite still runs" '[ "$RUN_RC" -eq 1 ] && printf "%s" "$RUN_OUT" | grep -q "^sleeper: TIMEOUT" && printf "%s" "$RUN_OUT" | grep -q "^ok: pass"'
check "...and it ended soon after the limit, not at the sleep's end" '[ "$secs" -lt 40 ]'
sleep 2
check "...and nothing of the suite is left running (the sleeps are gone)" '! pgrep -f "sleep 31337" >/dev/null'

echo "== the runner killed"
pkill -f "sleep 31337" 2>/dev/null
WOLFMUX_SUITE_TIMEOUT=300 bash "$T/tests/research/run-suite.sh" "$WORK/i" sleeper >"$WORK/i.out" 2>&1 &
RPID=$!
for _w in $(seq 1 30); do
  pgrep -f "sleep 31337" >/dev/null && break
  sleep 0.5
done
check "setup: the suite is running" 'pgrep -f "sleep 31337" >/dev/null'
kill -TERM "$RPID" 2>/dev/null
wait "$RPID" 2>/dev/null
sleep 5
check "killed runner: nothing of its suite is running 5 s later" '! pgrep -f "sleep 31337" >/dev/null'

printf '\nrunner: %d passed, %d failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]

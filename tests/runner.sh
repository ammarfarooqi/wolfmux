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
# never go on with an empty or missing folder: cleanup removes $WORK
[ -n "$WORK" ] && [ -d "$WORK" ] || { echo "runner.sh: cannot make a temp folder under ${TMPDIR:-/tmp}" >&2; exit 1; }
WORK="$(cd "$WORK" && pwd -P)"
case "$WORK" in "$REPO"|"$REPO"/*|/) echo "runner.sh: temp folder is inside the repo" >&2; exit 1 ;; esac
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
  # by process GROUP only (the saved ids), never by name
  for f in "$WORK"/*/sleeper.pid; do
    [ -s "$f" ] && kill -KILL -- "-$(cat "$f")" 2>/dev/null
  done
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
TOKEN=$((100000 + $$))
printf '#!/bin/bash\necho "  pass  one"\n/bin/sleep %s &\n/bin/sleep %s\n' "$TOKEN" "$TOKEN" >"$T/tests/sleeper.sh"
printf '#!/bin/bash\necho "  pass  one"\necho "  SKIP  some check"\n' >"$T/tests/partial.sh"
printf '#!/bin/bash\necho "  pass  a"\necho "  skip  b"\n' >"$T/tests/lower.sh"
printf '#!/bin/bash\necho "  PASS  a"\n' >"$T/tests/upperpass.sh"
printf '#!/bin/bash\necho "passed 5, failed 0"\n' >"$T/tests/sumonly.sh"
printf '#!/bin/bash\necho "  ok    a"\necho "x.sh: 1 passed, 0 failed"\n' >"$T/tests/okform.sh"
printf '#!/bin/bash\necho "  ok    a"\necho "x.sh: 3 passed, 2 failed"\n' >"$T/tests/hidden.sh"
printf '#!/bin/bash\necho "FAIL: one (got 1, want 2)"\necho "passed 4, failed 1"\n' >"$T/tests/failcolon.sh"
printf '#!/bin/bash\necho "3 passed, 1 failed"\necho "10 passed, 0 failed"\n' >"$T/tests/twosums.sh"
printf '#!/bin/bash\necho "5 passed, 1 failed"\necho "  pass  note: all passed 9"\n' >"$T/tests/latepass.sh"
printf '#!/bin/bash\necho "passed 5, failed 0, skipped 2"\n' >"$T/tests/skipsumA.sh"
printf '#!/bin/bash\necho "result: 5 passed, 0 failed, 2 skipped"\n' >"$T/tests/skipsumB.sh"
printf '#!/bin/bash\necho "7 passed, 0 failed"\n' >"$T/tests/sumcount.sh"
printf '#!/bin/bash\necho "passed 0, failed 0"\n' >"$T/tests/zero.sh"
printf '#!/bin/bash\necho "  skip  a"\necho "  skip  b"\necho "  pass  c"\necho "result: 1 passed, 0 failed, 2 skipped"\n' >"$T/tests/bothskip.sh"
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
run p ok partial
check "a suite that passes but prints SKIP lines is partial, exit 2, the last line names suite(number)" '[ "$RUN_RC" -eq 2 ] && printf "%s" "$RUN_OUT" | grep -q "^partial: partial" && printf "%s" "$RUN_OUT" | tail -1 | grep -q "partial(1)"'
run q lower
check "a lowercase '  skip  ' line counts too: partial, exit 2, last line names lower(1)" '[ "$RUN_RC" -eq 2 ] && printf "%s" "$RUN_OUT" | tail -1 | grep -q "lower(1)"'
run r upperpass
check "an upper-case '  PASS  ' line counts as a pass (not SKIPPED)" 'printf "%s" "$RUN_OUT" | grep -q "^upperpass: pass"'
run s sumonly
check "no per-check lines, summary 'passed 5, failed 0', exit 0: pass, pass count 5 (clock form)" 'printf "%s" "$RUN_OUT" | grep -q "^sumonly: pass" && [ "$RUN_RC" -eq 0 ] && printf "%s" "$RUN_OUT" | grep -E "^sumonly +pass" | grep -q " 5 "'
run t okform
check "'  ok  ' lines and an 'N passed, M failed' summary: pass" 'printf "%s" "$RUN_OUT" | grep -q "^okform: pass" && [ "$RUN_RC" -eq 0 ]'
run u hidden
check "a summary with failed > 0 and exit 0 is FAIL, exit 1" '[ "$RUN_RC" -eq 1 ] && printf "%s" "$RUN_OUT" | grep -q "^hidden: FAIL"'
run v failcolon
check "a 'FAIL: x' line with exit 0 is FAIL, exit 1" '[ "$RUN_RC" -eq 1 ] && printf "%s" "$RUN_OUT" | grep -q "^failcolon: FAIL"'
run w twosums
check "two summaries, the first with failed > 0: FAIL, exit 1" '[ "$RUN_RC" -eq 1 ] && printf "%s" "$RUN_OUT" | grep -q "^twosums: FAIL"'
run x latepass
check "a later per-check line that holds 'passed 9' does not replace the summary: FAIL" '[ "$RUN_RC" -eq 1 ] && printf "%s" "$RUN_OUT" | grep -q "^latepass: FAIL"'
run y skipsumA
check "'passed 5, failed 0, skipped 2' is partial, exit 2, last line names skipsumA(2)" '[ "$RUN_RC" -eq 2 ] && printf "%s" "$RUN_OUT" | tail -1 | grep -q "skipsumA(2)"'
run z skipsumB
check "'5 passed, 0 failed, 2 skipped' is partial, exit 2, last line names skipsumB(2)" '[ "$RUN_RC" -eq 2 ] && printf "%s" "$RUN_OUT" | tail -1 | grep -q "skipsumB(2)"'
run aa sumcount
check "'N passed, M failed' with no per-check lines: pass, exit 0" '[ "$RUN_RC" -eq 0 ] && printf "%s" "$RUN_OUT" | grep -q "^sumcount: pass"'
run bb zero
check "'passed 0, failed 0' is SKIPPED, exit 2" '[ "$RUN_RC" -eq 2 ] && printf "%s" "$RUN_OUT" | grep -q "^zero: SKIPPED"'
run cc bothskip
check "skip lines and a summary that states the same skips are not counted twice: bothskip(2)" '[ "$RUN_RC" -eq 2 ] && printf "%s" "$RUN_OUT" | tail -1 | grep -q "bothskip(2)"'

echo "== a time limit"
start=$(date +%s)
WOLFMUX_SUITE_TIMEOUT=6 run h sleeper ok
secs=$(($(date +%s) - start))
check "a suite past its limit shows TIMEOUT, exit 1, and the next suite still runs" '[ "$RUN_RC" -eq 1 ] && printf "%s" "$RUN_OUT" | grep -q "^sleeper: TIMEOUT" && printf "%s" "$RUN_OUT" | grep -q "^ok: pass"'
check "...and it ended soon after the limit, not at the sleep's end" '[ "$secs" -lt 40 ]'
sleep 2
check "...and nothing of the suite is left running (the sleeps are gone)" '! pgrep -f "[s]leep $TOKEN" >/dev/null'

echo "== the runner killed"
WOLFMUX_SUITE_TIMEOUT=300 bash "$T/tests/research/run-suite.sh" "$WORK/i" sleeper >"$WORK/i.out" 2>&1 &
RPID=$!
for _w in $(seq 1 30); do
  pgrep -f "[s]leep $TOKEN" >/dev/null && break
  sleep 0.5
done
check "setup: the suite is running" 'pgrep -f "[s]leep $TOKEN" >/dev/null'
kill -TERM "$RPID" 2>/dev/null
wait "$RPID" 2>/dev/null
sleep 5
check "killed runner: nothing of its suite is running 5 s later" '! pgrep -f "[s]leep $TOKEN" >/dev/null'

printf '\nrunner: %d passed, %d failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]

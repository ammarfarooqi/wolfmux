#!/bin/bash
# tests/sec3.sh — the third security round (t58): each check reproduces one bypass the review found
# and fails on the code before the fix. Honest standard: agents run as the same macOS user as the
# human, so this is not a sandbox; the bar is "no bypass with one plain command or one environment
# variable, fail closed, tampering visible".
set -u
REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/wm-sec3.XXXXXX")"
WORK="$(cd -P "$WORK" && pwd -P)"
export WOLFMUX_HOME="$REPO/config/wolfmux" WOLFMUX_DATA="$WORK/data"
unset BASH_ENV ENV WOLFMUX_PEXEC
passed=0
failed=0
check() { # <description> <command string>
  if eval "$2" >/dev/null 2>&1; then
    passed=$((passed + 1))
    printf '  pass  %s\n' "$1"
  else
    failed=$((failed + 1))
    printf '  FAIL  %s\n' "$1"
  fi
}
trap '/bin/rm -rf "$WORK"' EXIT

echo "== #2 bash teamctl skips -p; the proofs' tools come from a fixed PATH"
check "bash bin/teamctl: an exported function does not reach it (started again under -p)" \
  '! ( printf() { builtin printf HIJACKED; }; export -f printf; /bin/bash "$REPO/bin/teamctl" version 2>&1 ) | grep -q HIJACKED'
check "the mark set by hand without -p is refused, not looped" \
  'out="$(WOLFMUX_PEXEC=1 /bin/bash "$REPO/bin/teamctl" version 2>&1)"; [ $? -ne 0 ] && printf %s "$out" | grep -q "still without -p"'
/bin/mkdir -p "$WORK/fakebin"
for t in awk ps jq tmux sqlite3 perl stat shasum; do printf '#!/bin/sh\necho FAKE\n' >"$WORK/fakebin/$t"; /bin/chmod +x "$WORK/fakebin/$t"; done
check "a fake tool first on PATH is not the proofs' tool" \
  '( PATH="$WORK/fakebin:$PATH"; . "$WOLFMUX_HOME/lib/provider-env.sh"; . "$WOLFMUX_HOME/lib/common.sh"
     for v in WM_AWK WM_PS WM_JQ WM_TMUX WM_SHASUM WM_PERL WM_STAT; do eval "p=\$$v"; case "$p" in /*) ;; *) exit 1 ;; esac; case "$p" in "$WORK"/*) exit 1 ;; esac; done )'
check "WOLFMUX_FIXED_PATH from the environment is not used" \
  '( WOLFMUX_FIXED_PATH="$WORK/fakebin"; . "$WOLFMUX_HOME/lib/provider-env.sh"; . "$WOLFMUX_HOME/lib/common.sh"; [ "$WM_AWK" != "$WORK/fakebin/awk" ] )'
check "the pane proof's awk is the fixed one (PATH holds a fake awk)" \
  '( . "$WOLFMUX_HOME/lib/provider-env.sh"; . "$WOLFMUX_HOME/lib/common.sh"; PATH="$WORK/fakebin:$PATH"; _identity_ps_table() { printf "%s 1\n" $$; }; ! identity_pid_in_tree 4242 )'

echo "== #3 no environment seam grafts a process tree"
check "WOLFMUX_PS_BIN=tests/fake-ps with a graft does not put this shell under pid 4242" \
  '( . "$WOLFMUX_HOME/lib/provider-env.sh"; . "$WOLFMUX_HOME/lib/common.sh"; export WOLFMUX_PS_BIN="$REPO/tests/fake-ps" WOLFMUX_FAKE_PS_GRAFT="$$:4242"; ! identity_pid_in_tree 4242 )'
check "no proof code reads WOLFMUX_PS_BIN (common.sh, operator.sh, policy.sh)" \
  '! /usr/bin/grep -n "\"\$WOLFMUX_PS_BIN\"" "$WOLFMUX_HOME/lib/common.sh" "$WOLFMUX_HOME/lib/operator.sh" "$WOLFMUX_HOME/lib/policy.sh"'
check "tests/fake-ps is gone" '[ ! -e "$REPO/tests/fake-ps" ]'

echo
echo "sec3: $passed passed, $failed failed"
[ "$failed" -eq 0 ]

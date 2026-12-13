#!/bin/bash
# beads-optional.sh — t148: Beads is an option, not a default.
#   · teamctl doctor prints nothing about bd on a native project (or outside any project)
#   · every "store unknown" fallback and the guard's no-store default pick native
# The install side (no bd line, no hook, no bd rule on a default install) is in tests/permissions.sh.
#
#   tests/beads-optional.sh
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
LIB="$REPO/config/wolfmux/lib"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/wolfmux-beads-optional.XXXXXX")"
trap '/bin/rm -rf "$WORK"' EXIT
export HOME="$WORK/home"
/bin/mkdir -p "$HOME" "$WORK/proj" "$WORK/data"
git -C "$WORK/proj" init -q 2>/dev/null
unset BEADS_DIR WOLFMUX_STORE PROJECT_STATE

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

# _doc_beads under a given store, bd installed or not: what doctor prints for it
doc_beads() { # <native|beads|none> <bd path or empty>
  WOLFMUX_DATA="$WORK/data" KIND="$1" BDP="$2" PROJ="$WORK/proj" LIB="$LIB" bash -c '
    . "$LIB/common.sh"
    for m in provider-env registry tmuxctl worktree disk reclaim beads policy approvals agents views dashboard doctor brand notify layout guard store; do . "$LIB/$m.sh"; done
    BD_BIN="$BDP"
    case "$KIND" in
      none) ROOT="" ;;
      *) ROOT="$PROJ"; export WOLFMUX_STORE="$KIND" ;;
    esac
    _doc_beads' 2>&1
}

echo "== doctor says nothing about bd unless the project is on Beads"
check "native project, bd not installed: no output at all" '[ -z "$(doc_beads native "")" ]'
check "native project, bd installed: no output at all (no 'unused here' note, no metrics line)" '[ -z "$(doc_beads native /usr/bin/true)" ]'
check "no project loaded: no output at all" '[ -z "$(doc_beads none "")" ] && [ -z "$(doc_beads none /usr/bin/true)" ]'
check "a Beads project without bd still fails, naming the way out" 'doc_beads beads "" | grep -q "bd not found, but this project.s store is beads.*teamctl store native"'
check "a Beads project with bd prints its section" 'doc_beads beads /usr/bin/true | grep -q "bd  */usr/bin/true"'

echo "== the fallbacks and the guard's default are native"
check "no fallback in lib/ falls back to beads" '! grep -n "store_kind 2>/dev/null || printf beads" "$LIB"/*.sh'
check "the guard default is native: no WOLFMUX_STORE and no PROJECT_STATE tells the lead by teamctl send, not bd create" '
  out="$(env -u WOLFMUX_STORE -u PROJECT_STATE LIB="$LIB" bash -c ". \"\$LIB/common.sh\"; . \"\$LIB/guard.sh\"; JQ_BIN=\"$(command -v jq)\"; GUARD_OWN=/x; guard_deny no." 2>&1)";
  printf "%s" "$out" | grep -q "teamctl send" && ! printf "%s" "$out" | grep -q "bd create"'
check "the guard still follows WOLFMUX_STORE=beads: bd create" '
  out="$(env -u PROJECT_STATE WOLFMUX_STORE=beads LIB="$LIB" bash -c ". \"\$LIB/common.sh\"; . \"\$LIB/guard.sh\"; JQ_BIN=\"$(command -v jq)\"; GUARD_OWN=/x; guard_deny no." 2>&1)";
  printf "%s" "$out" | grep -q "bd create"'
check "store_label with store_kind unavailable says the native store" '[ "$(env -u WOLFMUX_STORE LIB="$LIB" bash -c ". \"\$LIB/common.sh\"; . \"\$LIB/store.sh\"; store_kind() { return 1; }; store_label")" = "the native store" ]'
check "the nudge text with store_kind unavailable names teamctl mail, not bd" '[ "$(env LIB="$LIB" bash -c ". \"\$LIB/common.sh\"; for m in provider-env registry tmuxctl worktree disk reclaim beads policy approvals agents; do . \"\$LIB/\$m.sh\"; done; store_kind() { return 1; }; _nudge_text lead m-1" 2>&1)" = "[wolfmux] New mail for lead (m-1). Its body comes with this notice; if not, run: teamctl show m-1" ]'

echo
echo "result: $passed passed, $failed failed"
[ "$failed" -eq 0 ]

# shellcheck shell=bash
# tests/needs-detached.sh <suite> — sourced at the top of a suite that cannot run from an agent's
# pane (t111). Such a suite plays the human or attaches a client of its own; from an agent's pane
# or under an agent CLI the process tree says "agent" and 19 to 34 checks fail for that reason
# alone. Here the suite asks the SAME question the read gate asks (lib/operator.sh,
# operator_is_human_reader) and acts on the two answers that name an agent:
#   "runs inside an agent's pane" / "its terminal is an agent's pane"
#   "runs under an agent CLI (Claude Code or Codex)"
# A process with no terminal at all (a detached one: tests/research/run-suite.sh starts suites like
# that) is fine: those suites are green detached.
#
# Then it prints ONE line and exits 78 (EX_CONFIG), which run-suite.sh counts as SKIPPED, a result
# apart from pass (0) and failure (anything else). WOLFMUX_SUITE_FORCE=1 runs the suite anyway.
_nd_suite="${1:-this suite}"
_nd_repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
if [ -z "${WOLFMUX_SUITE_FORCE:-}" ] && [ -r "$_nd_repo/config/wolfmux/lib/operator.sh" ]; then
  (
    export WOLFMUX_HOME="$_nd_repo/config/wolfmux"
    unset BASH_ENV ENV
    for _nd_m in provider-env common; do
      # shellcheck source=/dev/null
      [ ! -r "$WOLFMUX_HOME/lib/$_nd_m.sh" ] || . "$WOLFMUX_HOME/lib/$_nd_m.sh"
    done
    # shellcheck source=/dev/null
    . "$WOLFMUX_HOME/lib/operator.sh"
    operator_is_human_reader >/dev/null 2>&1 && exit 0
    case "$OPERATOR_WHY" in
      *"an agent's pane"* | *"an agent CLI"*) exit 1 ;;
    esac
    exit 0
  )
  if [ $? -eq 1 ]; then
    printf 'SKIPPED %s: it needs a terminal of its own and this shell is under an agent (its pane or its CLI), where the checks fail for that reason alone. Run it detached: tests/research/run-suite.sh <log-dir> %s\n' \
      "$_nd_suite" "$_nd_suite"
    exit 78
  fi
fi
unset _nd_suite _nd_repo _nd_m

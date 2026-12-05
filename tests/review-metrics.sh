#!/bin/bash
# tests/review-metrics.sh — tests for lib/review-metrics.sh (review numbers for `teamctl metrics`).
# Native store, literal event rows with fixed dates written through sqlite3. Standalone.
# review_on (lib/review.sh) is stubbed.
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/wm-rm.XXXXXX")"
export WOLFMUX_HOME="$REPO/config/wolfmux"
export WOLFMUX_DATA="$WORK/data"
export WOLFMUX_PROVIDERS=""
unset WOLFMUX_ROOT TEAM_ROLE BEADS_ACTOR WOLFMUX_TEAM WOLFMUX_TEAM_ARG WOLFMUX_STORE WOLFMUX_SQLITE_BIN WOLFMUX_HUMAN TMUX TMUX_PANE WOLFMUX_NOTIFY

for module in provider-env common registry tmuxctl worktree beads policy approvals agents store metrics review-metrics; do
  # shellcheck source=/dev/null
  . "$WOLFMUX_HOME/lib/$module.sh"
done

REVIEW=on
review_on() { [ "$REVIEW" = on ]; }

passed=0
failed=0
check() { # <description> <command string>
  if eval "$2" >/dev/null 2>&1; then
    passed=$((passed + 1))
    printf '  pass  %s\n' "$1"
  else
    failed=$((failed + 1))
    printf '  FAIL  %s\n' "$1"
    printf '%s\n' "$OUT" | /usr/bin/sed 's/^/        | /'
  fi
}
trap '/bin/rm -rf "$WORK"' EXIT

new_native_repo() { # <name>
  local dir="$WORK/$1"
  /bin/mkdir -p "$dir"
  (cd "$dir" && "$GIT_BIN" init -q -b main && echo hello >README.md && "$GIT_BIN" add -A \
    && "$GIT_BIN" -c user.name=test -c user.email=test@example.invalid commit -qm initial) >/dev/null
  cd "$dir" || exit 1
  PROJECT_STATE="" ROOT=""
  load_project
  store_set_kind native
  store_native_ensure
  db "DELETE FROM event; UPDATE meta SET measured_since='2026-01-01T00:00:00Z';"
}
db() { "$SQLITE_BIN" "$(store_db)" "$@"; }
# strict mode inside, as bin/teamctl runs it
run() { OUT="$( (set -euo pipefail; review_metrics_lines "$@") 2>&1)"; RC=$?; }
has() { printf '%s\n' "$OUT" | /usr/bin/grep -qF -- "$1"; }
row() { printf '%s\n' "$OUT" | /usr/bin/grep -qE -- "$1"; }

ev() { # <at> <kind> <task n> <detail json>
  db "INSERT INTO event(at,actor,kind,ref,detail) VALUES('$1','x','$2','t$3','$4');"
}
sub() { ev "$1" status "$2" "{\"from\":\"in_progress\",\"to\":\"review\",\"assignee\":\"$3\"}"; } # <at> <n> <assignee>
ver() { ev "$1" check_run "$2" "{\"id\":\"v1\",\"kind\":\"${4:-verify}\",\"sha\":\"abc1234\",\"passed\":$3,\"n\":1,\"failed\":0}"; } # <at> <n> <true|false> [kind]
acc() { ev "$1" task_accept "$2" "{\"sha\":\"abc1234\",\"verify\":\"\",\"override\":\"${3:-}\"}"; } # <at> <n> [override]
reo() { ev "$1" task_reopen "$2" '{"round":1,"why":"w"}'; } # <at> <n>

SINCE=2026-01-01T00:00:00Z
OUT=""

echo "review-metrics: off"
new_native_repo off
sub 2026-03-02T10:00:00Z 1 backend
acc 2026-03-02T11:00:00Z 1
REVIEW=off
run "$SINCE"
check "gate off: returns 0 and prints nothing" '[ "$RC" -eq 0 ] && [ -z "$OUT" ]'
REVIEW=on
saved="$(declare -f review_on)"
unset -f review_on
run "$SINCE"
check "no review library: returns 0 and prints nothing" '[ "$RC" -eq 0 ] && [ -z "$OUT" ]'
eval "$saved"

echo "review-metrics: no data"
new_native_repo empty
run "$SINCE"
check "empty: exit 0 with a Review heading" '[ "$RC" -eq 0 ] && row "^Review$"'
check "empty: accepted" 'row "^  accepted: +not measured yet$"'
check "empty: median" 'row "^  median review to accepted: +not measured yet$"'
check "empty: reopen rate" 'row "^  reopen rate: +not measured yet$"'
check "empty: first verify" 'row "^  first verify failed: +not measured yet$"'
check "empty: overrides" 'row "^  accept overrides: +not measured yet$"'

echo "review-metrics: numbers"
new_native_repo fix
# t1: first verify passes, accepted after 600 s
sub 2026-03-02T10:00:00Z 1 backend
ver 2026-03-02T10:00:01Z 1 false "done"
ver 2026-03-02T10:05:00Z 1 true
acc 2026-03-02T10:10:00Z 1
# t2: first verify fails, then passes (not counted); sent back; second report passes; accepted
sub 2026-03-03T10:00:00Z 2 backend
ver 2026-03-03T10:01:00Z 2 false
ver 2026-03-03T10:02:00Z 2 true
reo 2026-03-03T10:03:00Z 2
sub 2026-03-03T11:00:00Z 2 backend
ver 2026-03-03T11:01:00Z 2 true
acc 2026-03-03T11:30:00Z 2
# t3 (team review): never verified, accepted with an override after 3600 s, next week
sub 2026-03-10T09:00:00Z 3 review.qa
acc 2026-03-10T10:00:00Z 3 "no way to run it"
# t4: still waiting
sub 2026-03-11T09:00:00Z 4 backend
run "$SINCE"
check "accepted total" 'row "^  accepted: +3$"'
check "accepted per week" 'row "^    2026-W10 +2$" && row "^    2026-W11 +1$"'
# waits: 600, 1800 (from the second report), 3600
check "median from the last report before the accept" 'row "^  median review to accepted: +30m 0s \(3 accepted\)$"'
check "reopen rate is per task that reached review" 'row "^  reopen rate: +25% \(1 of 4 tasks reviewed\)$"'
# reports with a verify: t1, t2 first, t2 second; the done check run does not count
check "first verify failed, per report" 'row "^  first verify failed: +33% \(1 of 3 verified reports; 2 not verified\)$"'
check "overrides" 'row "^  accept overrides: +1 of 3 accepts$"'

run 2026-03-09T00:00:00Z
check "since: only later accepts" 'row "^  accepted: +1$" && ! has 2026-W10'
check "since: reopen rate from later reports" 'row "^  reopen rate: +0% \(0 of 2 tasks reviewed\)$"'
check "since: no verified report" 'row "^  first verify failed: +not measured yet$"'

run "$SINCE" review
check "team: only that team" 'row "^  accepted: +1$" && row "^  accept overrides: +1 of 1 accepts$" && row "\(0 of 1 tasks reviewed\)"'
run "$SINCE" default
check "default team: names without a dot" 'row "^  accepted: +2$" && row "^  accept overrides: +0 of 2 accepts$" && row "\(1 of 3 tasks reviewed\)"'

echo "review-metrics: order is by rowid"
new_native_repo order
# every stamp the same second: the verify of the first report must not leak to the second
sub 2026-03-02T10:00:00Z 1 a
reo 2026-03-02T10:00:00Z 1
sub 2026-03-02T10:00:00Z 1 a
ver 2026-03-02T10:00:00Z 1 false
acc 2026-03-02T10:00:00Z 1
run "$SINCE"
check "same second: one verified report, failed" 'row "\(1 of 1 verified reports; 1 not verified\)"'
check "same second: median 0s" 'row "^  median review to accepted: +0s \(1 accepted\)$"'

echo "review-metrics: failed query"
new_native_repo broken
db "DROP TABLE event;"
run "$SINCE"
check "failed query: silent, exit 0, not measured yet" '[ "$RC" -eq 0 ] && [ "$(printf "%s\n" "$OUT" | /usr/bin/grep -c "not measured yet")" -eq 5 ] && ! has "Error"'

printf '\n%s passed, %s failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]

#!/bin/bash
# Agent descriptions through the real commands, on a private tmux server with stub agents.
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/wolfmux-agent-about.XXXXXX")"
WORK="$(cd "$WORK" && pwd -P)"
SOCKET="wolfmux-agent-about-$$"
trap 'tmux -L "$SOCKET" kill-server >/dev/null 2>&1 || true; /bin/rm -rf "$WORK"' EXIT

unset WOLFMUX_ROOT WOLFMUX_TEAM WOLFMUX_TEAM_ARG WOLFMUX_NOTIFY TEAM_ROLE BEADS_ACTOR BEADS_DIR TMUX TMUX_PANE
export HOME="$WORK/home"
mkdir -p "$HOME"
export WOLFMUX_HOME="$WORK/config" WOLFMUX_DATA="$WORK/data" WOLFMUX_BIN_DIR="$REPO/bin"
export WOLFMUX_TMUX_SOCKET="$SOCKET" WOLFMUX_STORE=native WOLFMUX_DISK_GUARD=off
export WOLFMUX_MODEL_POLICY=pinned WOLFMUX_READER_MODEL=off WOLFMUX_NOTIFY=off
export WOLFMUX_CLAUDE_PROJECTS="$WORK/transcripts" WOLFMUX_CLAUDE_SESSIONS="$WORK/sessions"
export WOLFMUX_CLAUDE_BIN="$REPO/tests/stub-agent"
export WOLFMUX_LAUNCHER_CLAUDE="$REPO/tests/stub-agent"
export WOLFMUX_LAUNCHER_OPUS="$REPO/tests/stub-agent" WOLFMUX_LAUNCHER_HAIKU="$REPO/tests/stub-agent"
export WOLFMUX_RESTORE_LOAD=1 WOLFMUX_RESTORE_MIN_FREE=0 WOLFMUX_RESTORE_UP_MAX=0
export WOLFMUX_RESTORE_WAIT_MAX=0 WOLFMUX_RESTORE_LIMIT_WAIT=0

cp -R "$REPO/config/wolfmux" "$WOLFMUX_HOME" || exit 1
cat >>"$WOLFMUX_HOME/lib/operator.sh" <<'SH'

operator_is_human() { [ "${ABOUT_FIXTURE_OWNER:-}" = yes ]; }
operator_confirm() { [ "${ABOUT_FIXTURE_OWNER:-}" = yes ]; }
SH
mkdir "$WORK/project"
cd "$WORK/project" || exit 1
git init -q -b main && printf 'test\n' >README.md && git add README.md &&
  git -c user.name=test -c user.email=test@example.invalid commit -qm initial || exit 1

tc() { ABOUT_FIXTURE_OWNER=yes "$REPO/bin/teamctl" "$@"; }
as() { local role="$1"; shift; TEAM_ROLE="$role" "$REPO/tests/in-pane" "$@"; }
passed=0 failed=0
check() {
  if (eval "$2") >"$WORK/check.log" 2>&1; then
    passed=$((passed + 1))
    printf '  pass  %s\n' "$1"
  else
    failed=$((failed + 1))
    printf '  FAIL  %s\n' "$1"
    head -12 "$WORK/check.log"
  fi
}

tc start opus --no-attach --skip-beads || exit 1
agents="$(find "$WOLFMUX_DATA/state" -type d -name agents | head -1)"
state="${agents%/agents}"
about() { jq -er '.about' "$agents/$1.json"; }
spoke() {
  local sid directory
  sid="$(jq -er '.session_id' "$agents/$1.json")" || return 1
  directory="$WOLFMUX_CLAUDE_PROJECTS/$(cd "$(jq -er '.workdir' "$agents/$1.json")" && pwd -P | sed 's|[^A-Za-z0-9]|-|g')"
  mkdir -p "$directory"
  printf '{"type":"user","message":{"content":"fixture"}}\n' >"$directory/$sid.jsonl"
}

note='Reviews café tests | checks backslashes \ and "quotes".'
check 'spawn --about stores the exact line' \
  'tc spawn reviewer haiku --no-kickoff --about "$note" && [ "$(about reviewer)" = "$note" ]'
check 'spawn without a description succeeds, gives the command and leaves about absent' \
  'out="$(tc spawn plain haiku --no-kickoff)" && [[ "$out" = *"teamctl about plain"* ]] && jq -e "has(\"about\") | not" "$agents/plain.json"'
check 'invalid spawn descriptions fail before creating a record or branch' '
  long="$(printf "é%.0s" {1..121})"
  for value in "" "   " $'"'"'first\nsecond'"'"' $'"'"'tab\ttext'"'"' $'"'"'esc\e'"'"' "$(printf "first\342\200\250second")" "$long"; do
    out="$(tc spawn rejected haiku --about "$value" 2>&1)"
    [ "$?" -eq 64 ] && [[ "$out" = *"--about"*"120"* ]] &&
      [ ! -e "$agents/rejected.json" ] && [ -z "$(git branch --list "ai/rejected-*")" ] || exit 1
  done'

check 'a worker cannot change a description, while its team lead can' '
  out="$(as plain about plain "Worker edit")"
  [ "$?" -eq 77 ] && jq -e "has(\"about\") | not" "$agents/plain.json" &&
    as lead about plain "$note" && [ "$(about plain)" = "$note" ]'

check 'the human can update a parked worker and 120 Unicode code points are allowed' '
  tc stop plain &&
    tc about plain "$(printf "é%.0s" {1..120})" && [ "$(about plain)" = "$(printf "é%.0s" {1..120})" ] &&
    tc about plain "$note" && [ "$(about plain)" = "$note" ]'
check 'an invalid update leaves the parked worker’s description intact' '
  out="$(tc about plain "$(printf "é%.0s" {1..121})" 2>&1)"
  [ "$?" -eq 64 ] && [[ "$out" = *"120"* ]] && [ "$(about plain)" = "$note" ]'
check 'the description survives a restart and a rotation' '
  tc restart plain && [ "$(about plain)" = "$note" ] && spoke plain &&
    tc rotate plain --now && [ "$(about plain)" = "$note" ]'

check 'a real restore rebuilds the lead record and preserves both descriptions' '
  tc about lead "$note" && spoke lead &&
    jq -cn --arg key "${state##*/}" --arg root "$PWD" --arg time "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
      --argjson lead "$(cat "$agents/lead.json")" \
      "{epoch:1,ts:\$time,server:\"gone server\",teams:[{key:\$key,team:\"default\",root:\$root,session:\"gone\",
        model:\$lead.model,family:\$lead.family,label:\$lead.label,session_id:\$lead.session_id,founder:\"operator\"}],tabs:[]}" \
      >"$WOLFMUX_DATA/state/running.json" &&
    tmux -L "$SOCKET" kill-server &&
    tc restore --yes --no-tabs &&
    tc status --json | jq -e ".session_running" &&
    [ "$(about lead)" = "$note" ] && [ "$(about plain)" = "$note" ]'

tc start haiku --team other --no-attach --skip-beads || exit 1
other_agents="$state/teams/other/agents"
tc spawn reviewer haiku --team other --about "Review for the other team" --no-kickoff || exit 1

check 'the lead of another team cannot change the description' '
  out="$(WOLFMUX_TEAM=other as lead about plain "Wrong team" --team default 2>&1)"
  [ "$?" -eq 77 ] && [[ "$out" = *"reserved for the lead"* ]] && [ "$(about plain)" = "$note" ]'

routing_inputs() {
  "$@" --team=other && "$@" --team other && "$@" -T other &&
    "$@" "--project=$WORK/project" && "$@" --no-kickoff && "$@" --help
}

reject_routed_spawn() {
  local out rc
  out="$(tc --team default spawn dashroute haiku --about "$@" --no-kickoff 2>&1)"
  rc=$?
  if [ "$rc" -ne 64 ] || [[ "$out" != *"--about"*"cannot start with -- or be -T"* ]]; then
    printf 'spawn %s returned %s: %s\n' "$*" "$rc" "$out"
    return 1
  fi
  [ ! -e "$agents/dashroute.json" ] && [ ! -e "$other_agents/dashroute.json" ] &&
    [ "$(git for-each-ref --format="%(refname)" refs/heads)" = "$branches" ] &&
    [ "$(tmux -L "$SOCKET" list-panes -a -F "#{pane_id}")" = "$panes" ]
}

reject_routed_update() {
  local out rc
  out="$(tc --team default about reviewer "$@" 2>&1)"
  rc=$?
  if [ "$rc" -ne 64 ] || [[ "$out" != *"about"*"cannot start with -- or be -T"* ]]; then
    printf 'about %s returned %s: %s\n' "$*" "$rc" "$out"
    return 1
  fi
  cmp -s "$WORK/default-reviewer.json" "$agents/reviewer.json" &&
    cmp -s "$WORK/other-reviewer.json" "$other_agents/reviewer.json"
}

check 'option-shaped spawn descriptions exit 64 before creating a record, branch or pane in either team' '
  branches="$(git for-each-ref --format="%(refname)" refs/heads)" &&
    panes="$(tmux -L "$SOCKET" list-panes -a -F "#{pane_id}")" &&
    routing_inputs reject_routed_spawn'

check 'option-shaped updates exit 64 without changing either existing record' '
  cp "$agents/reviewer.json" "$WORK/default-reviewer.json" &&
    cp "$other_agents/reviewer.json" "$WORK/other-reviewer.json" &&
    routing_inputs reject_routed_update'

check 'single-dash text round-trips and real team flags work before and after a description' '
  tc --team default spawn dashbefore haiku --about "-x fixes tests" --no-kickoff &&
    [ "$(about dashbefore)" = "-x fixes tests" ] &&
    tc spawn dashafter haiku --about "-x fixes tests" --team other --no-kickoff &&
    [ "$(jq -er .about "$other_agents/dashafter.json")" = "-x fixes tests" ] &&
    tc --team default about dashbefore "-C" && [ "$(about dashbefore)" = "-C" ] &&
    tc about dashafter "-x reviews tests" --team other &&
    [ "$(jq -er .about "$other_agents/dashafter.json")" = "-x reviews tests" ]'

printf '\n%s passed, %s failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]

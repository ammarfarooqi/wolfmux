#!/bin/bash
# policy-1b.sh - the three policy keys of release 1b: lead-rotation, context-budget, reader-model.
# Defaults, set and read back, refused values, a broken stored value, who may change them.
#
# Isolated: its own tmux server (socket wolfmux-p1b-<pid>), state directory, throwaway git
# repository, stub agents, native store. No model calls.
#
#   tests/policy-1b.sh
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/wolfmux-p1b.XXXXXX")"
WORK="$(cd "$WORK" && pwd -P)"
export WOLFMUX_HOME="$REPO/config/wolfmux"
export WOLFMUX_BIN_DIR="$REPO/bin"
export WOLFMUX_DATA="$WORK/data"
export WOLFMUX_TMUX_SOCKET="wolfmux-p1b-$$"
export WOLFMUX_LAUNCHER_ASTRA="$REPO/tests/stub-agent"
export WOLFMUX_LAUNCHER_GLM53="$REPO/tests/stub-agent"
export WOLFMUX_CLAUDE_PROJECTS="$WORK/claude-projects"
export WOLFMUX_CODEX_SESSIONS="$WORK/codex-sessions"
unset WOLFMUX_ROOT TEAM_ROLE BEADS_ACTOR WOLFMUX_NOTIFY WOLFMUX_SPLASH WOLFMUX_METERED TMUX TMUX_PANE BEADS_DIR
unset WOLFMUX_TEAM WOLFMUX_TEAM_ARG WOLFMUX_SESSION WOLFMUX_WORKTREE WOLFMUX_BRANCH WOLFMUX_MODEL WOLFMUX_EXTRA_SETTINGS WOLFMUX_RUN_DIR
unset WOLFMUX_WORKER_ROTATION WOLFMUX_LEAD_ROTATION WOLFMUX_CONTEXT_BUDGET WOLFMUX_READER_MODEL
export WOLFMUX_NOTIFY=off WOLFMUX_SPLASH=off
teamctl() { "$REPO/bin/teamctl" "$@"; }
as_agent() { local role="$1"; shift; TEAM_ROLE="$role" "$REPO/tests/in-pane" "$@"; }
JQ="$(command -v jq)"

passed=0
failed=0
check() { # <description> <command string>, in a subshell
  if (eval "$2") >"$WORK/check.out" 2>&1; then
    passed=$((passed + 1))
    printf '  ok    %s\n' "$1"
  else
    failed=$((failed + 1))
    printf '  FAIL  %s\n' "$1"
    /usr/bin/sed 's/^/        /' "$WORK/check.out" | /usr/bin/head -10
  fi
}
cleanup() {
  if [ -n "${KEEP:-}" ]; then echo "kept $WORK"; return 0; fi
  tmux -L "$WOLFMUX_TMUX_SOCKET" kill-server >/dev/null 2>&1
  /bin/rm -f "${TMUX_TMPDIR:-/tmp}/tmux-$(id -u)/$WOLFMUX_TMUX_SOCKET"
  /bin/rm -rf "$WORK"
}
trap cleanup EXIT

/bin/mkdir -p "$WORK/project"
cd "$WORK/project" || exit 1
git init -q -b main
echo hello >README.md
git add -A
git -c user.name=t -c user.email=t@example.invalid commit -qm "initial commit"
WOLFMUX_STORE=native teamctl start astra --no-attach --skip-beads >/dev/null 2>&1 || exit 1
teamctl spawn w1 glm53 >/dev/null 2>&1 || exit 1
sleep 1
META="$(find "$WOLFMUX_DATA" -name meta.json | head -1)"
[ -f "$META" ] || exit 1

# value <key>: what `teamctl policy` lists for the key
value() { teamctl policy 2>/dev/null | /usr/bin/awk -v k="$1" '$1 == k { print $2; exit }'; }
stored() { "$JQ" -r --arg k "policy_$1" '.[$k] // "unset"' "$META"; }
# store <field> <value>: write a value into meta.json behind teamctl's back
store() { "$JQ" --arg k "policy_$1" --arg v "$2" '.[$k] = $v' "$META" >"$WORK/meta.new" && /bin/cp "$WORK/meta.new" "$META"; }
# refused <key> <value>: exit status is a refusal and nothing is stored
refused() {
  local field="${1//-/_}" before rc=0
  before="$(stored "$field")"
  teamctl policy "$1" "$2" >"$WORK/refused.out" 2>&1 || rc=$?
  [ "$rc" -ne 0 ] || { echo "accepted: $1 $2"; return 1; }
  grep -q "$1 must be one of" "$WORK/refused.out" || { cat "$WORK/refused.out"; return 1; }
  [ "$(stored "$field")" = "$before" ]
}
sets() { teamctl policy "$1" "$2" >/dev/null && [ "$(value "$1")" = "$2" ]; }

echo "== defaults: an existing team sees no change"
check "lead-rotation is off" '[ "$(value lead-rotation)" = off ]'
check "context-budget is 150000" '[ "$(value context-budget)" = 150000 ]'
check "reader-model is off" '[ "$(value reader-model)" = off ]'
check "nothing is stored until somebody sets it" \
  '[ "$(stored lead_rotation)$(stored context_budget)$(stored reader_model)" = unsetunsetunset ]'
check "the listing says all three are Claude only" \
  'bad=0; for k in lead-rotation context-budget reader-model; do teamctl policy | grep -E "^  $k " | grep -q "Claude only" || bad=1; done; [ "$bad" = 0 ]'
check "the listing says reader-model does nothing for Codex or third-party providers" \
  'teamctl policy | grep -A2 -E "^  reader-model " | tr "\n" " " | grep -q "Codex.*third-party"'

echo "== set and read back"
check "lead-rotation auto, then off" 'sets lead-rotation auto && sets lead-rotation off'
check "context-budget 60000, the smallest" 'sets context-budget 60000'
check "context-budget 200000" 'sets context-budget 200000'
for m in haiku sonnet opus fable claude:claude-haiku-5-5 off; do
  check "reader-model $m" "sets reader-model $m"
done

echo "== bad values are refused"
for v in 0 text 59999 -60000 060000 60000.5 "60000 1" 99999999999999999999; do
  check "context-budget '$v'" "refused context-budget '$v'"
done
for v in ask on AUTO; do
  check "lead-rotation $v" "refused lead-rotation $v"
done
for v in gpt-5 astra codex:gpt-6-luna glm53 flash claude: "claude:a b" on default; do
  check "reader-model '$v'" "refused reader-model '$v'"
done
check "no value: usage names the choices" \
  '! teamctl policy lead-rotation >"$WORK/u" 2>&1 && grep -q "off|auto" "$WORK/u"'

echo "== a broken stored value falls back to the default"
store lead_rotation always
store context_budget 10
store reader_model nonsense
check "lead-rotation reads off" '[ "$(value lead-rotation)" = off ]'
check "context-budget reads 150000" '[ "$(value context-budget)" = 150000 ]'
check "reader-model reads off" '[ "$(value reader-model)" = off ]'
store context_budget 08
check "context-budget 08 reads 150000" '[ "$(value context-budget)" = 150000 ]'

echo "== environment defaults, and a broken one"
store lead_rotation ""
store context_budget ""
store reader_model ""
check "the environment gives the default" \
  '[ "$(WOLFMUX_LEAD_ROTATION=auto value lead-rotation) $(WOLFMUX_CONTEXT_BUDGET=90000 value context-budget) $(WOLFMUX_READER_MODEL=haiku value reader-model)" = "auto 90000 haiku" ]'
check "a broken environment value is not obeyed" \
  '[ "$(WOLFMUX_LEAD_ROTATION=yes value lead-rotation) $(WOLFMUX_CONTEXT_BUDGET=5 value context-budget) $(WOLFMUX_READER_MODEL=zzz value reader-model)" = "off 150000 off" ]'

echo "== who may change them: as worker-rotation (the lead of the team, and you)"
for pair in "worker-rotation ask" "lead-rotation auto" "context-budget 90000" "reader-model haiku"; do
  check "a worker is refused: $pair" "as_agent w1 policy $pair; [ \$? -eq 77 ]"
done
check "nothing was stored by the refused calls" \
  '[ "$(value lead-rotation) $(value context-budget) $(value reader-model)" = "off 150000 off" ]'
for pair in "worker-rotation ask" "lead-rotation auto" "context-budget 90000" "reader-model haiku"; do
  check "the lead may: $pair" "as_agent lead policy $pair"
done
check "the lead's values are the team's" \
  '[ "$(value lead-rotation) $(value context-budget) $(value reader-model)" = "auto 90000 haiku" ]'

echo "== t106: check-path (for the whole project; the lead or you)"
PPOL="$(dirname "$META")/policy.json"
cp_stored() { [ -f "$PPOL" ] && "$JQ" -r '.policy_check_path // "unset"' "$PPOL" || echo unset; }
TOOLS="$WORK/tools106"
/bin/mkdir -p "$TOOLS" "$WORK/project/bin106" "$WOLFMUX_DATA/bin106"
W1DIR="$(find "$WOLFMUX_DATA/worktrees" -maxdepth 3 -type d -name 'w1-*' | head -1)"
/bin/mkdir -p "$W1DIR/bin106"
/bin/ln -s "$W1DIR/bin106" "$WORK/link106"
check "check-path reads none by default" '[ "$(value check-path)" = none ]'
check "nothing is stored until somebody sets it" '[ "$(cp_stored)" = unset ]'
check "the listing names the fixed PATH and the lead" 'teamctl policy | grep -A2 -E "^  check-path " | tr "\n" " " | grep -q "/usr/bin:/bin:/usr/sbin:/sbin.*The lead sets it"'
check "teamctl help policy names check-path" 'teamctl help policy | grep -q "check-path <folder>"'
check "a worker is refused (77), nothing stored" 'as_agent w1 policy check-path "$TOOLS"; [ $? -eq 77 ] && [ "$(cp_stored)" = unset ]'
check "the lead may set it" 'as_agent lead policy check-path "$TOOLS" && [ "$(value check-path)" = "$TOOLS" ]'
check "it is stored in the project's policy.json, not the team's meta.json" '[ "$(cp_stored)" = "$TOOLS" ] && [ "$(stored check_path)" = unset ]'
check "two folders, joined by :" 'teamctl policy check-path "$TOOLS:/usr/local" >/dev/null && [ "$(value check-path)" = "$TOOLS:/usr/local" ]'
# cp_refused <value> <word in the message>: refused (64), the message says why, nothing changes
cp_refused() {
  local before rc=0
  before="$(cp_stored)"
  teamctl policy check-path "$1" >"$WORK/refused.out" 2>&1 || rc=$?
  [ "$rc" -eq 64 ] || { echo "rc=$rc: $1"; cat "$WORK/refused.out"; return 1; }
  grep -q "$2" "$WORK/refused.out" || { cat "$WORK/refused.out"; return 1; }
  [ "$(cp_stored)" = "$before" ]
}
for v in "relative/bin" "~/bin" "\$HOME/bin" "." ".." "$TOOLS::/usr/bin" ":$TOOLS" "$TOOLS:" "$TOOLS/." "$TOOLS/../tools106" "/usr/bin/./x"; do
  check "refused: '$v'" "cp_refused '$v' 'must be absolute folders'"
done
check "refused: a newline in the value" "cp_refused '$TOOLS
/usr/bin' 'must be absolute folders'"
check "refused: a folder that does not exist" "cp_refused '$WORK/no-such-106' 'is not a folder that exists'"
check "refused: a folder inside a worker's worktree" "cp_refused '$W1DIR/bin106' 'where a worker can write'"
check "refused: a link that leads into a worktree" "cp_refused '$WORK/link106' 'where a worker can write'"
check "refused: a folder inside the project's tree" "cp_refused '$WORK/project/bin106' 'where a worker can write'"
check "refused: a folder inside Wolfmux's data folder" "cp_refused '$WOLFMUX_DATA/bin106' 'where a worker can write'"
check "refused: a good folder after a bad one" "cp_refused '$TOOLS:$W1DIR/bin106' 'where a worker can write'"
check "none goes back to the fixed PATH alone" 'teamctl policy check-path none >/dev/null && [ "$(value check-path)" = none ] && [ "$(cp_stored)" = "" ]'
check "a broken stored value reads none" '"$JQ" ".policy_check_path = \"rel/bin\"" "$PPOL" >"$WORK/p.new" && /bin/cp "$WORK/p.new" "$PPOL" && [ "$(value check-path)" = none ]'
check "the environment does not set it" '"$JQ" ".policy_check_path = \"\"" "$PPOL" >"$WORK/p.new" && /bin/cp "$WORK/p.new" "$PPOL" && [ "$(WOLFMUX_CHECK_PATH="$TOOLS" value check-path)" = none ]'

echo
echo "policy-1b.sh: $passed passed, $failed failed"
[ "$failed" -eq 0 ]

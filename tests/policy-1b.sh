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
# The test seam (lib/policy.sh _check_path_seam): this suite's folders are under TMPDIR, which
# check-path refuses. WORK is a temporary folder and holds WOLFMUX_DATA, so below it the
# temporary-folder refusal (and only that one) is lifted. Checks below show it is the seam that does.
export WOLFMUX_CHECK_PATH_TEST_ROOT="$WORK"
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
# round 1, point 1: letter case does not get past a refusal (macOS folder names ignore it)
UPW1="$(printf '%s' "$W1DIR/bin106" | tr '[:lower:]' '[:upper:]')"
MIXPROJ="$(printf '%s' "$WORK" | tr '[:lower:]' '[:upper:]')/project/BIN106"
MIXDATA="$(printf '%s' "$WOLFMUX_DATA" | sed 's/data$/DaTa/')/bin106"
check "the upper-case worktree folder exists (the disk ignores case)" '[ -d "$UPW1" ]'
check "refused: a worktree folder in upper case" "cp_refused '$UPW1' 'where a worker can write'"
check "refused: the project's folder in mixed case" "cp_refused '$MIXPROJ' 'where a worker can write'"
check "refused: Wolfmux's data folder in mixed case" "cp_refused '$MIXDATA' 'where a worker can write'"
# round 1, point 2: every folder a worker may write, from the guard's own list (WORKER_WRITE_ROOTS)
OUT106="$(mktemp -d "${TMPDIR:-/tmp}/wolfmux-p1b-out.XXXXXX")"
OUT106="$(cd "$OUT106" && pwd -P)"
check "refused: /tmp" "cp_refused /tmp 'temporary folder'"
check "refused: /private/tmp" "cp_refused /private/tmp 'temporary folder'"
check "refused: /var/folders" "cp_refused /var/folders 'temporary folder'"
check "refused: a folder in TMPDIR outside the seam" "cp_refused '$OUT106' 'temporary folder'"
check "refused: TMPDIR itself" "cp_refused '${TMPDIR:-/tmp}' 'temporary folder'"
check "refused: the home folder itself" "cp_refused '$HOME' 'your home folder'"
check "refused: the home folder in upper case" "cp_refused '$(printf '%s' "$HOME" | tr '[:lower:]' '[:upper:]')' 'your home folder'"
[ ! -d "$HOME/.claude" ] || check "refused: ~/.claude" "cp_refused '$HOME/.claude' 'where a worker can write'"
[ ! -d "$HOME/.wolfmux" ] || check "refused: ~/.wolfmux (all of it)" "cp_refused '$HOME/.wolfmux' 'where a worker can write'"
# round 2, point 1: a repeated / (bash keeps a leading // in pwd -P) gets past nothing
check "refused: //<worktree folder>" "cp_refused '/$W1DIR/bin106' 'where a worker can write'"
check "refused: a worktree folder with // inside" "cp_refused '$(dirname "$W1DIR")//$(basename "$W1DIR")/bin106' 'where a worker can write'"
check "refused: //tmp" "cp_refused //tmp 'temporary folder'"
check "refused: ///tmp" "cp_refused ///tmp 'temporary folder'"
check "refused: //<home>" "cp_refused '/$HOME' 'your home folder'"
check "a // folder that passes is stored squeezed" \
  'teamctl policy check-path "/$TOOLS" >/dev/null && [ "$(cp_stored)" = "$TOOLS" ] && teamctl policy check-path none >/dev/null'
# round 2, point 2: refused by what the folder is (owner and mode), not by name
/bin/mkdir -p "$WORK/open106" "$WORK/grp106"
/bin/chmod 777 "$WORK/open106"
/bin/chmod 775 "$WORK/grp106"
check "refused: /var/tmp (root, writable by others)" "cp_refused /var/tmp 'writable by others'"
check "refused: /Users/Shared (writable by others)" "cp_refused /Users/Shared 'writable by others'"
check "refused: a folder of yours that others can write" "cp_refused '$WORK/open106' 'writable by others'"
check "accepted: a folder of yours its group can write, group wheel (as Homebrew's bin, group admin, 775)" \
  '[ "$(/usr/bin/stat -f %g "$WORK/grp106")" = 0 ] && teamctl policy check-path "$WORK/grp106" >/dev/null && [ "$(cp_stored)" = "$WORK/grp106" ] && teamctl policy check-path none >/dev/null'
# round 3: group write only for wheel or admin; staff (every user of the Mac) is refused
/bin/mkdir -p "$WORK/staff106"
/usr/bin/chgrp staff "$WORK/staff106"
/bin/chmod 775 "$WORK/staff106"
check "refused: a folder of yours, group staff, mode 775" \
  '[ "$(/usr/bin/stat -f %g "$WORK/staff106")" = 20 ] && cp_refused "$WORK/staff106" "writable by its group"'
# round 3: every folder above is held to the same rules (a 777 one only with the sticky bit)
/bin/mkdir -p "$WORK/openp106/bin"
/bin/chmod 777 "$WORK/openp106"
/bin/mkdir -p "$WORK/stickyp106/bin"
/bin/chmod 1777 "$WORK/stickyp106"
check "refused: a folder below one others can write" "cp_refused '$WORK/openp106/bin' 'is below $WORK/openp106'"
check "refused: a folder below a group-staff 775 folder" \
  '/bin/mkdir -p "$WORK/staff106/bin" && cp_refused "$WORK/staff106/bin" "is below $WORK/staff106"'
check "accepted: a folder below a sticky folder others can write (as /private/tmp)" \
  'teamctl policy check-path "$WORK/stickyp106/bin" >/dev/null && [ "$(cp_stored)" = "$WORK/stickyp106/bin" ] && teamctl policy check-path none >/dev/null'
check "accepted: a root folder nobody else can write (/usr/bin)" \
  'teamctl policy check-path /usr/bin >/dev/null && [ "$(cp_stored)" = /usr/bin ] && teamctl policy check-path none >/dev/null'
# round 2, point 3: non-ASCII bytes are refused with a plain error
NA106="$WORK/t$(printf '\303\266')ols106"
/bin/mkdir -p "$NA106"
check "refused: a folder name with a non-ASCII letter" "cp_refused '$NA106' 'plain ASCII'"
check "without the seam, this suite's own folder is refused as temporary" \
  "WOLFMUX_CHECK_PATH_TEST_ROOT= cp_refused '$TOOLS' 'temporary folder'"
check "the seam does not lift it when WOLFMUX_DATA is not below it" \
  "WOLFMUX_CHECK_PATH_TEST_ROOT='$WORK/tools106' cp_refused '$TOOLS' 'temporary folder'"
check "guard and check-path read one list (WORKER_WRITE_ROOTS)" \
  'grep -q "WORKER_WRITE_ROOTS\[@\]" "$REPO/config/wolfmux/lib/guard.sh" && grep -q "WORKER_WRITE_ROOTS\[@\]" "$REPO/config/wolfmux/lib/policy.sh"'
/bin/rm -rf "$OUT106"
# round 1, point 4: setting or clearing it tells the human; a lead of another team may set it
DB106="$(find "$WOLFMUX_DATA" -name store.db | head -1)"
told() { "$SQLITE" -cmd '.timeout 5000' "$DB106" "SELECT COUNT(*) FROM msg WHERE recipient='human' AND subject LIKE 'check-path changed by $1%' AND body LIKE '%$2%';"; }
SQLITE="$(command -v sqlite3)"
teamctl policy check-path none >/dev/null 2>&1; "$SQLITE" "$DB106" "DELETE FROM msg WHERE recipient='human';"
check "the human setting it from a terminal writes no message to the human" \
  'teamctl policy check-path "$TOOLS" >/dev/null && [ "$(told "" "")" = 0 ] && teamctl policy check-path none >/dev/null'
check "the lead setting it tells the human (old none, new, who, team)" \
  'as_agent lead policy check-path "$TOOLS" >/dev/null && [ "$(told "lead (team default)" "new: $TOOLS")" = 1 ] && [ "$(told "lead (team default)" "old: none")" = 1 ]'
check "the same value again tells nobody" \
  'as_agent lead policy check-path "$TOOLS" >/dev/null && [ "$(told "lead (team default)" "")" = 1 ]'
check "the lead clearing it tells the human" \
  'as_agent lead policy check-path none >/dev/null && [ "$(told "lead (team default)" "new: none")" = 1 ]'
check "none goes back to the fixed PATH alone" 'teamctl policy check-path none >/dev/null && [ "$(value check-path)" = none ] && [ "$(cp_stored)" = "" ]'
check "a broken stored value reads none" '"$JQ" ".policy_check_path = \"rel/bin\"" "$PPOL" >"$WORK/p.new" && /bin/cp "$WORK/p.new" "$PPOL" && [ "$(value check-path)" = none ]'
check "the environment does not set it" '"$JQ" ".policy_check_path = \"\"" "$PPOL" >"$WORK/p.new" && /bin/cp "$WORK/p.new" "$PPOL" && [ "$(WOLFMUX_CHECK_PATH="$TOOLS" value check-path)" = none ]'

# a second team makes a plain `teamctl policy` from the terminal ask which team: last, and named
dvalue() { teamctl --team default policy 2>/dev/null | /usr/bin/awk -v k="$1" '$1 == k { print $2; exit }'; }
teamctl start astra --team cp106 --no-attach --skip-beads >/dev/null 2>&1
check "a lead of another team of the project may set it, and the human is told which team" \
  'WOLFMUX_TEAM=cp106 as_agent lead policy check-path "$TOOLS" >/dev/null && [ "$(dvalue check-path)" = "$TOOLS" ] && [ "$(told cp106.lead "of team cp106")" = 1 ]'
check "a worker is still refused (77), nothing changes, nobody is told" \
  'as_agent w1 policy check-path none; [ $? -eq 77 ] && [ "$(dvalue check-path)" = "$TOOLS" ] && [ "$(told w1 "")" = 0 ]'
teamctl --team default policy check-path none >/dev/null 2>&1
echo
echo "policy-1b.sh: $passed passed, $failed failed"
[ "$failed" -eq 0 ]

#!/bin/bash
# tests/cto-memory.sh — the CTO's memory layers (lib/cto-memory.sh): project pages, archive, search
# and the daily tidy pass. Standalone: own data dir, stubs for task A's registry and for the pane
# proof, a stub model command. No tmux, no agent, no model call.
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/wmx-ctomem.XXXXXX")"
WORK="$(cd "$WORK" && pwd -P)"
export WOLFMUX_HOME="$REPO/config/wolfmux"
export WOLFMUX_DATA="$WORK/data"
export WOLFMUX_PROVIDERS=""
unset WOLFMUX_ROOT TEAM_ROLE BEADS_ACTOR WOLFMUX_TEAM WOLFMUX_TEAM_ARG WOLFMUX_STORE WOLFMUX_SQLITE_BIN TMUX TMUX_PANE WOLFMUX_NOTIFY WOLFMUX_TIDY_CMD

for module in provider-env common registry tmuxctl worktree beads policy approvals agents store memory; do
  # shellcheck source=/dev/null
  . "$WOLFMUX_HOME/lib/$module.sh"
done
# shellcheck source=/dev/null
. "$WOLFMUX_HOME/lib/cto-memory.sh"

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
cleanup() { /bin/rm -rf "$WORK"; }
trap cleanup EXIT

# --- before any CTO exists, and with none of the stubs of task A -------------
check "no registry library: due is false" '! cto_tidy_due'
check "no registry library: path prints nothing" '[ -z "$(cto_page_path shop-fe)" ]'

cto_home() { printf '%s/cto/home\n' "$WOLFMUX_DATA"; }
cto_exists() { [ -f "$WOLFMUX_DATA/cto/team.json" ]; }
OUT="$( (cto_page_show shop-fe; cto_page_write shop-fe /dev/null; cto_tidy_due; cto_tidy_run; cto_cmd_page shop-fe; cto_cmd_tidy) 2>/dev/null)"
check "no CTO: every function is quiet" '[ -z "$OUT" ]'
check "no CTO: tidy_run is not 0" '! cto_tidy_run'
check "no CTO: nothing was created" '[ ! -e "$WOLFMUX_DATA" ]'

# --- a CTO home with a team memory -------------------------------------------
HOME_REPO="$WOLFMUX_DATA/cto/home"
/bin/mkdir -p "$HOME_REPO"
"$GIT_BIN" -C "$HOME_REPO" init -q
printf '{}\n' >"$WOLFMUX_DATA/cto/team.json"
KEY="$(project_key "$HOME_REPO")"
MEM="$WOLFMUX_DATA/memory/$KEY/cto"
STATE="$WOLFMUX_DATA/state/$KEY"
check "no memory folder: path is still named, run does nothing" '[ "$(cto_page_path a)" = "$MEM/projects/a.md" ] && ! cto_tidy_run && [ ! -e "$MEM" ]'

/bin/mkdir -p "$(dirname "$MEM")" "$STATE"
/bin/cp -R "$WOLFMUX_HOME/memory-skeleton" "$MEM"
MEM_ROOT="$MEM" "$MEM/bin/mem" init >/dev/null || { echo "mem init failed"; exit 1; }
printf 'native\n' >"$STATE/store"
(PROJECT_STATE="$STATE"; store_native_ensure) >/dev/null || { echo "no store"; exit 1; }
DB="$STATE/store.db"

# the real memory_caller_is_owner, with the pane proof and the team memory lookup stubbed
caller_resolve() { CALLER_RESOLVED=1 CALLER_ROLE="${TEAM_ROLE:-}" CALLER_TEAM="${STUB_TEAM:-cto}" CALLER_NOT_HERE=""; }
memory_team() { printf 'cto\n'; }
memory_lead_dir() { [ "$1" = lead ] && printf '%s\n' "$MEM"; }
policy_get() { if [ "$1" = memory-tidy ] && [ "${TEAM:-}" = cto ]; then printf '%s\n' "${STUB_TIDY:-daily}"; fi; }
as() { local who="$1"; shift; (TEAM_ROLE="$who"; "$@"); }
count_lines() { /bin/cat "$@" 2>/dev/null | /usr/bin/grep -c '^- '; }
archive_files() { /usr/bin/find "$MEM/archive/projects/$1" -type f 2>/dev/null; }
archive_text() { archive_files "$1" | while IFS= read -r f; do /bin/cat "$f"; done; }

# --- pages ---------------------------------------------------------------------
check "path is in the cto team memory" '[ "$(cto_page_path shop-fe)" = "$MEM/projects/shop-fe.md" ]'
check "a bad name is refused" '! cto_page_path ../x && ! cto_page_path "a b" && ! cto_page_path ""'

printf -- '- 2026-12-01 uses pnpm (t1)\n- 2026-12-02 zebra deploys on friday (t2)\n' >"$WORK/p1.md"
check "the CTO lead sets a page" 'as lead cto_cmd_page shop-fe --set "$WORK/p1.md"'
check "show prints it" '[ "$(as lead cto_cmd_page shop-fe)" = "$(/bin/cat "$WORK/p1.md")" ]'
check "the first set archives nothing" '[ -z "$(archive_files shop-fe)" ]'
check "page and folder are private" '[ "$(/usr/bin/stat -f %Lp "$MEM/projects/shop-fe.md")" = 600 ] && [ "$(/usr/bin/stat -f %Lp "$MEM/projects")" = 700 ]'
check "show of a missing page fails" '! as lead cto_cmd_page nothing-here'

printf -- '- 2026-12-03 new page (t3)\n' >"$WORK/p2.md"
check "a second set works" 'as lead cto_cmd_page shop-fe --set "$WORK/p2.md"'
check "the old page is in the archive" 'archive_text shop-fe | /usr/bin/grep -q "zebra deploys"'
check "archived files are private" '[ "$(/usr/bin/stat -f %Lp "$(archive_files shop-fe | head -1)")" = 600 ]'
check "two sets in one second keep both" 'as lead cto_page_write shop-fe "$WORK/p1.md" && as lead cto_page_write shop-fe "$WORK/p2.md" && [ "$(archive_files shop-fe | wc -l)" -eq 3 ]'

awk 'BEGIN { s = "- "; while (length(s) < 6000) s = s "x"; print s }' >"$WORK/big.md"
BEFORE="$(/bin/cat "$MEM/projects/shop-fe.md")"
OUT="$(as lead cto_page_write shop-fe "$WORK/big.md" 2>&1)"
RC=$?
check "over 6000 bytes is refused with the size" '[ "$RC" -ne 0 ] && printf "%s" "$OUT" | /usr/bin/grep -q 6001'
check "the old page is untouched" '[ "$(/bin/cat "$MEM/projects/shop-fe.md")" = "$BEFORE" ] && [ "$(archive_files shop-fe | wc -l)" -eq 3 ]'
awk 'BEGIN { s = "- "; while (length(s) < 5999) s = s "x"; print s }' >"$WORK/max.md"
check "exactly 6000 bytes is taken" 'as lead cto_page_write full "$WORK/max.md"'
/bin/rm -f "$MEM/projects/full.md"

for who in worker1 comms; do
  as "$who" cto_page_write shop-fe "$WORK/p1.md" >/dev/null 2>&1
  RC=$?
  check "$who cannot write: 77" '[ "$RC" -eq 77 ] && [ "$(/bin/cat "$MEM/projects/shop-fe.md")" = "$BEFORE" ]'
done
OUT="$(as worker1 cto_cmd_page shop-fe 2>/dev/null)"
RC=$?
check "a non-owner cannot read: 77, nothing printed" '[ "$RC" -eq 77 ] && [ -z "$OUT" ]'
OUT="$(as worker1 cto_cmd_page --find zebra 2>/dev/null)"
RC=$?
check "a non-owner cannot search: 77" '[ "$RC" -eq 77 ] && [ -z "$OUT" ]'
(TEAM_ROLE=lead STUB_TEAM=default; cto_page_write shop-fe "$WORK/p1.md") >/dev/null 2>&1
RC=$?
check "another team's lead cannot write: 77" '[ "$RC" -eq 77 ]'

# --- a caller without a role: the human only with the proof of lib/operator.sh ---
no_role_refused() { # read, search and write each end 77, print nothing on stdout and change nothing
  local out rc args
  for args in "shop-fe" "--find zebra" "shop-fe --find zebra" "shop-fe --set $WORK/p1.md"; do
    # shellcheck disable=SC2086
    out="$(unset TEAM_ROLE; cto_cmd_page $args 2>"$WORK/err")"
    rc=$?
    [ "$rc" -eq 77 ] && [ -z "$out" ] || return 1
    /usr/bin/grep -q "only the CTO lead or the human" "$WORK/err" || return 1
  done
  (unset TEAM_ROLE; cto_cmd_tidy --dry-run) >/dev/null 2>&1
  [ $? -eq 77 ] || return 1
  [ "$(/bin/cat "$MEM/projects/shop-fe.md")" = "$BEFORE" ] && [ "$(archive_files shop-fe | wc -l)" -eq 3 ]
}
check "no role, lib/operator.sh not loaded: read, search, write and tidy refused" '! type operator_is_human && no_role_refused'
check "  ... and the refusal says why" '/usr/bin/grep -q "operator.sh is not loaded" "$WORK/err"'
/bin/mkdir -p "$WORK/path"
printf '#!/bin/bash\nexit 0\n' >"$WORK/path/operator_is_human"
/bin/chmod 755 "$WORK/path/operator_is_human"
check "  ... a program of the proof's name on PATH is not the proof" '(PATH="$WORK/path:$PATH"; no_role_refused)'
# the real proof from here on, on made-up process tables
# shellcheck source=/dev/null
. "$WOLFMUX_HOME/lib/operator.sh"
_op_pane_ttys() { :; }
_op_ssh_loopback() { return 1; }
_op_pane_pids() { :; }
_op_ps_table() { return 1; }
check "no role, the process table cannot be read: refused" 'no_role_refused'
check "  ... the CTO lead does not need it" '[ "$(as lead cto_cmd_page shop-fe)" = "$BEFORE" ]'
_op_pane_pids() { printf '410\n'; }
_op_ps_table() { printf '1 0 0 ?? launchd launchd\n400 1 501 ?? tmux tmux -L wolfmux new -d\n410 400 501 ttys005 claude /Users/x/.local/bin/claude\n%s 410 501 ttys005 bash bash teamctl\n' "$$"; }
check "no role, below an agent's pane: refused" 'no_role_refused'
check "  ... and the refusal says why" '/usr/bin/grep -q "an agent.s pane" "$WORK/err"'
_op_pane_pids() { :; }
_op_ps_table() { printf '1 0 0 ?? launchd launchd\n500 1 501 ?? Terminal /System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal\n600 500 0 ttys001 login login -pf me\n700 600 501 ttys001 zsh -zsh\n%s 700 501 ttys001 bash bash teamctl\n' "$$"; }
check "the proven human reads and searches" '[ "$(cto_cmd_page shop-fe)" = "$BEFORE" ] && cto_cmd_page --find zebra | /usr/bin/grep -q "zebra deploys"'
check "the proven human writes" 'cto_cmd_page by-human --set "$WORK/p2.md" && [ "$(/bin/cat "$MEM/projects/by-human.md")" = "$(/bin/cat "$WORK/p2.md")" ]'
/bin/rm -f "$MEM/projects/by-human.md"
check "a worker's role is refused on the human's own terminal too" '(as worker1 cto_cmd_page shop-fe); [ $? -eq 77 ]'

check "find a word in the archive" 'as lead cto_cmd_page --find ZEBRA | /usr/bin/grep -q "^projects/shop-fe/.*zebra deploys"'
check "find by name and several words" 'as lead cto_cmd_page shop-fe --find friday zebra | /usr/bin/grep -q zebra'
check "all words must be on one line" '! as lead cto_cmd_page --find zebra pnpm'
check "find in another project finds nothing" '! as lead cto_cmd_page other --find zebra'
check "bad usage is 64" '(as lead cto_cmd_page shop-fe --bogus) >/dev/null 2>&1; [ $? -eq 64 ]'
check "the usage line says who may --set" '(as lead cto_cmd_page shop-fe --bogus) 2>&1 | /usr/bin/grep -q -- "--set: the CTO lead or the human"'
check "mem check does not flag the pages or the archive" 'MEM_ROOT="$MEM" "$MEM/bin/mem" check'

# --- tidy due ------------------------------------------------------------------
TODAY="$(date -u +%Y-%m-%d)"
event_today() { /usr/bin/sqlite3 "$DB" "INSERT INTO event(at,actor,kind,ref,detail) VALUES(strftime('%Y-%m-%dT%H:%M:%SZ','now'),'','task_note','t1','')"; }
/usr/bin/sqlite3 "$DB" "DELETE FROM event; INSERT INTO event(at,kind) VALUES('2020-01-01T00:00:00Z','task_note')"
check "no event today: not due" '! cto_tidy_due'
event_today
check "policy on, event today, no stamp: due" 'cto_tidy_due'
check "policy off: not due" '! (STUB_TIDY=off; cto_tidy_due)'

# --- tidy run ------------------------------------------------------------------
/bin/rm -rf "$MEM/archive/projects" "$MEM/projects"
printf '# shop\n- 2026-12-01 uses pnpm (t1)\n- 2026-12-02 package manager is pnpm (t2)\n- 2026-12-02 staging is down (t3)\n- 2026-12-03 keep me (t4)\n' >"$WORK/t.md"
as lead cto_page_write shop-fe "$WORK/t.md"
CARD_BEFORE="$(shasum "$MEM/core/card.md")"

stub() { # <reply file> — a model command that records its input and how often it ran
  printf '#!/bin/bash\ncat >"%s/stdin"\necho run >>"%s/calls"\nprintf "%%s|" "${TEAM_ROLE:-none}" >"%s/env"\ncat "%s"\n' "$WORK" "$WORK" "$WORK" "$1" >"$WORK/model"
  /bin/chmod +x "$WORK/model"
  export WOLFMUX_TIDY_CMD="$WORK/model"
}
calls() { if [ -f "$WORK/calls" ]; then wc -l <"$WORK/calls" | tr -d ' '; else echo 0; fi; }
reset_day() { /bin/rm -f "$MEM/.meta/tidy-$TODAY" "$MEM/.meta/tidy.log" "$WORK/calls"; }

printf '{"merge":[{"page":"shop-fe","keep":2,"drop":[3]}],"stale":[{"page":"shop-fe","line":4}]}\n' >"$WORK/good.json"
stub "$WORK/good.json"

reset_day
OUT="$(cto_tidy_run --dry-run)"
check "dry run names both moves" 'printf "%s" "$OUT" | /usr/bin/grep -q "package manager" && printf "%s" "$OUT" | /usr/bin/grep -q "staging is down"'
check "dry run changes nothing and writes no stamp" '/usr/bin/cmp -s "$WORK/t.md" "$MEM/projects/shop-fe.md" && [ -z "$(archive_files shop-fe)" ] && [ ! -e "$MEM/.meta/tidy-$TODAY" ]'

reset_day
check "tidy runs" 'as lead cto_tidy_run'
check "one model call" '[ "$(calls)" = 1 ]'
check "the model got numbered page lines, not the card" '/usr/bin/grep -q "^2: - 2026-12-01 uses pnpm" "$WORK/stdin" && /usr/bin/grep -q "shop-fe" "$WORK/stdin" && ! /usr/bin/grep -qF "$(head -1 "$MEM/core/card.md")" "$WORK/stdin"'
check "the model runs without the agent identity" '[ "$(/bin/cat "$WORK/env")" = "none|" ]'
check "merged and stale lines left the page" '[ "$(/bin/cat "$MEM/projects/shop-fe.md")" = "$(sed -e 3d -e 4d "$WORK/t.md")" ]'
check "the merged line is in the archive with the note" 'archive_text shop-fe | /usr/bin/grep -q "package manager is pnpm.*merged into line 2"'
check "the stale line is in the archive" 'archive_text shop-fe | /usr/bin/grep -q "staging is down.*stale"'
check "no line was lost" '[ "$(( $(count_lines "$MEM/projects/shop-fe.md") + $(archive_text shop-fe | /usr/bin/grep -c "^- ") ))" -eq 4 ]'
check "the card is byte-identical" '[ "$(shasum "$MEM/core/card.md")" = "$CARD_BEFORE" ]'
check "stamp written, not due again today" '[ -f "$MEM/.meta/tidy-$TODAY" ] && ! cto_tidy_due && ! cto_tidy_due'
check "mem check still passes" 'MEM_ROOT="$MEM" "$MEM/bin/mem" check'

unchanged() { /usr/bin/cmp -s "$WORK/t.md" "$MEM/projects/shop-fe.md" && [ -z "$(archive_files shop-fe)" ]; }
fresh_page() { /bin/rm -rf "$MEM/archive/projects" "$MEM/projects"; as lead cto_page_write shop-fe "$WORK/t.md"; reset_day; }

for bad in 'not json' '[]' '{"merge":[]}' '{"merge":[{"page":"shop-fe","keep":"2","drop":[3]}],"stale":[]}' \
  '{"merge":[],"stale":[{"page":"shop-fe","line":4},{"page":"shop-fe","line":1.5}]}' ''; do
  fresh_page
  printf '%s\n' "$bad" >"$WORK/bad.json"
  stub "$WORK/bad.json"
  cto_tidy_run >/dev/null 2>&1
  check "bad answer applies nothing, logs, stamps: $bad" 'unchanged && [ "$(wc -l <"$MEM/.meta/tidy.log")" -eq 1 ] && [ -f "$MEM/.meta/tidy-$TODAY" ]'
done

fresh_page
printf '```json\n{"merge":[],"stale":[{"page":"shop-fe","line":4}]}\n```\n' >"$WORK/fenced.json"
stub "$WORK/fenced.json"
cto_tidy_run >/dev/null 2>&1
check "a fenced answer is read" 'archive_text shop-fe | /usr/bin/grep -q "staging is down"'

fresh_page
printf '%s\n' '{"merge":[{"page":"shop-fe","keep":2,"drop":[3,2,99,1]},{"page":"shop-fe","keep":3,"drop":[2]},{"page":"shop-fe","keep":5,"drop":[2]},{"page":"../x","keep":1,"drop":[2]}],"stale":[{"page":"shop-fe","line":1},{"page":"shop-fe","line":2},{"page":"nope","line":1}]}' >"$WORK/odd.json"
stub "$WORK/odd.json"
cto_tidy_run >/dev/null 2>&1
check "headings, kept lines and unknown references are left alone" '[ "$(/bin/cat "$MEM/projects/shop-fe.md")" = "$(sed 3d "$WORK/t.md")" ]'

fresh_page
printf '#!/bin/bash\nexit 1\n' >"$WORK/model"
cto_tidy_run >/dev/null 2>&1
check "a failing model command applies nothing and logs" 'unchanged && [ -s "$MEM/.meta/tidy.log" ]'

fresh_page
printf '#!/bin/bash\ncat >/dev/null\necho "- 2026-12-05 added meanwhile (t9)" >>"%s"\ncat "%s"\n' "$MEM/projects/shop-fe.md" "$WORK/good.json" >"$WORK/model"
cto_tidy_run >/dev/null 2>&1
check "a page changed during the model call is skipped" '[ "$(count_lines "$MEM/projects/shop-fe.md")" -eq 5 ] && [ -z "$(archive_files shop-fe)" ]'

fresh_page
stub "$WORK/good.json"
/bin/mkdir "$MEM/.meta/tidy.lock"
cto_tidy_run >/dev/null 2>&1
check "a second run while one is going does nothing" '[ "$(calls)" = 0 ] && unchanged'
/usr/bin/touch -t 202001010000 "$MEM/.meta/tidy.lock"
cto_tidy_run >/dev/null 2>&1
check "an old lock is cleared" '[ "$(calls)" = 1 ] && [ ! -e "$MEM/.meta/tidy.lock" ]'

/bin/rm -rf "$MEM/projects"
reset_day
cto_tidy_run >/dev/null 2>&1
check "no pages: no model call, stamp written" '[ "$(calls)" = 0 ] && [ -f "$MEM/.meta/tidy-$TODAY" ]'

# pages edited by hand can be any size: the cap of --set does not bound them
fresh_page
stub "$WORK/good.json"
awk 'BEGIN { s = "- "; while (length(s) < 12000) s = s "x"; print s }' >"$MEM/projects/huge.md"
cto_tidy_run >/dev/null 2>&1
check "a page over twice the cap is not sent, and the log says so" '! /usr/bin/grep -q "page huge" "$WORK/stdin" && /usr/bin/grep -q "page shop-fe" "$WORK/stdin" && /usr/bin/grep -q "huge: .*skipped" "$MEM/.meta/tidy.log"'
reset_day
check "a dry run says so too" 'cto_tidy_run --dry-run | /usr/bin/grep -q "huge: .*skipped"'

fresh_page
stub "$WORK/good.json"
for n in 01 02 03 04 05 06 07 08 09 10 11 12; do /bin/cp "$WORK/max.md" "$MEM/projects/p$n.md"; done
cto_tidy_run >/dev/null 2>&1
check "the whole prompt is capped" '[ "$(wc -c <"$WORK/stdin")" -le 60000 ] && /usr/bin/grep -q "page p01" "$WORK/stdin" && /usr/bin/grep -q "p12: .*skipped" "$MEM/.meta/tidy.log"'
check "a page that still fits is taken after one that did not" '/usr/bin/grep -q "page shop-fe" "$WORK/stdin"'

fresh_page
as worker1 cto_cmd_tidy >/dev/null 2>&1
RC=$?
check "cto tidy is for the CTO lead or the human" '[ "$RC" -eq 77 ] && [ "$(calls)" = 0 ]'
check "cto tidy --dry-run as the lead" 'as lead cto_cmd_tidy --dry-run | /usr/bin/grep -q "staging is down"'

# bin/teamctl runs with set -euo pipefail: a script of its own, so errexit is really on
fresh_page
stub "$WORK/good.json"
cat >"$WORK/strict.sh" <<EOF
set -euo pipefail
for module in provider-env common registry tmuxctl worktree beads policy approvals agents store memory cto-memory; do . "$WOLFMUX_HOME/lib/\$module.sh"; done
$(declare -f cto_home cto_exists caller_resolve memory_team memory_lead_dir policy_get)
MEM="$MEM"
TEAM_ROLE=lead
cto_cmd_page shop-fe --set "$WORK/t.md"
cto_cmd_page shop-fe >/dev/null
cto_cmd_page --find pnpm >/dev/null
cto_cmd_tidy --dry-run >/dev/null
cto_tidy_due
cto_cmd_tidy
echo done
EOF
check "the whole flow works under set -euo pipefail" '[ "$(/bin/bash "$WORK/strict.sh")" = done ] && ! /usr/bin/grep -q "staging is down" "$MEM/projects/shop-fe.md"'

printf '\n%d passed, %d failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]

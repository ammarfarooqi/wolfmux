#!/bin/bash
# tests/checks.sh — lib/checks.sh: run a task's checks with a timeout, in place or in a clean copy.
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/wm-checks-t.XXXXXX")"
WORK="$(cd "$WORK" && pwd -P)"
export WOLFMUX_HOME="$REPO/config/wolfmux"
export WOLFMUX_DATA="$WORK/data"
export WOLFMUX_PROVIDERS=""
unset WOLFMUX_ROOT WOLFMUX_TEAM WOLFMUX_TEAM_ARG WOLFMUX_STORE WOLFMUX_SQLITE_BIN TMUX TMUX_PANE WOLFMUX_NOTIFY
unset WOLFMUX_CHECK_TIMEOUT

for module in provider-env common checks; do
  # shellcheck source=/dev/null
  . "$WOLFMUX_HOME/lib/$module.sh"
done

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
trap '/bin/chmod -R u+rwx "$WORK" 2>/dev/null; /bin/rm -rf "$WORK"' EXIT

G="$WORK/repo"
/bin/mkdir -p "$G"
(cd "$G" && "$GIT_BIN" init -q -b main && echo hi >README.md && "$GIT_BIN" add -A &&
  "$GIT_BIN" -c user.email=t@t -c user.name=t commit -qm init) || exit 1
SHA="$("$GIT_BIN" -C "$G" rev-parse HEAD)"
R="$WORK/results.json"
js() { "$JQ_BIN" -cn '$ARGS.positional' --args "$@"; } # a JSON array of the arguments
get() { "$JQ_BIN" -r "$1" "$R"; }
# a pid group that is still alive? (pgrep of a unique command line)
alive() { /usr/bin/pgrep -f "$1" >/dev/null 2>&1; }

echo "== checks_run: pass and fail"
checks_run "$G" "$(js 'echo one' 'echo two; echo "it'"'"'s \$HOME"')" "$R"
rc=$?
check "two passing checks return 0" '[ "$rc" = 0 ]'
check "both are in the results" '[ "$(get length)" = 2 ]'
check "cmd kept as given" '[ "$(get ".[1].cmd")" = "echo two; echo \"it'"'"'s \\\$HOME\"" ]'
check "exit 0 for both" '[ "$(get "[.[].exit] | join(\",\")")" = "0,0" ]'
check "secs is a number" '[ "$(get "[.[].secs | type] | join(\",\")")" = "number,number" ]'
check "tail holds the output" '[ "$(get ".[0].tail")" = one ]'
check "a check runs from the directory root" 'checks_run "$G" "$(js "test -f README.md && pwd -P")" "$R" && [ "$(get ".[0].tail")" = "$G" ]'

checks_run "$G" "$(js 'true' 'echo bad >&2; exit 3' "touch $WORK/third-ran")" "$R"
rc=$?
check "a failing second check returns 1" '[ "$rc" = 1 ]'
check "the third does not run" '[ ! -e "$WORK/third-ran" ] && [ "$(get length)" = 2 ]'
check "its exit and stderr are kept" '[ "$(get ".[1].exit")" = 3 ] && [ "$(get ".[1].tail")" = bad ]'
check "no checks: return 0 and an empty array" 'checks_run "$G" "[]" "$R" && [ "$(get length)" = 0 ]'
check "bad checks JSON: return 2" 'checks_run "$G" "not json" "$R"; [ $? = 2 ]'
check "a missing directory: return 2" 'checks_run "$WORK/nope" "$(js true)" "$R"; [ $? = 2 ]'

echo "== tails"
checks_run "$G" "$(js 'i=1; while [ $i -le 100 ]; do echo line$i; i=$((i+1)); done')" "$R"
check "100 lines keep the last 40" '[ "$(get ".[0].tail" | wc -l | tr -d " ")" = 40 ]'
check "they are the last ones" '[ "$(get ".[0].tail" | head -1)" = line61 ] && [ "$(get ".[0].tail" | tail -1)" = line100 ]'
checks_run "$G" "$(js 'i=0; while [ $i -lt 40 ]; do head -c 3000 /dev/zero | tr "\0" x; echo; i=$((i+1)); done' \
  'printf "\001\002\033[31m\n"' 'head -c 3000 /dev/urandom')" "$R"
check "the results stay under 65536 bytes" '[ "$(wc -c <"$R" | tr -d " ")" -lt 65536 ]'
check "the results are valid JSON with every check" '[ "$(get length)" = 3 ]'
many="$("$JQ_BIN" -cn '[range(50) | "head -c 5000 /dev/zero | tr \"\\0\" y; echo"]')"
checks_run "$G" "$many" "$R"
check "50 noisy checks stay under 65536 bytes" '[ "$(wc -c <"$R" | tr -d " ")" -lt 65536 ] && [ "$(get length)" = 50 ]'
long="$("$JQ_BIN" -cn '[range(20) | ": " + ("z" * 3990)]')"
checks_run "$G" "$long" "$R"
check "20 long commands too" '[ "$(wc -c <"$R" | tr -d " ")" -lt 65536 ] && [ "$(get length)" = 20 ]'

echo "== timeout"
export WOLFMUX_CHECK_TIMEOUT=1
start=$SECONDS
checks_run "$G" "$(js 'sleep 37.4711 & sleep 37.4712')" "$R"
rc=$?
took=$((SECONDS - start))
check "a timeout fails the run" '[ "$rc" = 1 ]'
check "it ends within 5 s" '[ "$took" -lt 5 ]'
check "exit is 124" '[ "$(get ".[0].exit")" = 124 ]'
check "no child is left" '! alive "sleep 37.471"'
checks_run "$G" "$(js 'trap "" TERM; sleep 37.4721 & sleep 37.4722; true')" "$R"
check "a check that ignores TERM is killed too" '! alive "sleep 37.472" && [ "$(get ".[0].exit")" = 124 ]'
checks_run "$G" "$(js '(sleep 37.4731 &) ; echo left')" "$R"
check "a background child of a passing check is not left behind" '! alive "sleep 37.473" && [ "$(get ".[0].exit")" = 0 ]'
unset WOLFMUX_CHECK_TIMEOUT

echo "== environment and stdin"
export TEAM_ROLE=checks BEADS_ACTOR=checks BEADS_DIR="$WORK/beads" WOLFMUX_IDENTITY=checks
checks_run "$G" "$(js '[ -z "${TEAM_ROLE+x}${BEADS_ACTOR+x}${BEADS_DIR+x}${WOLFMUX_IDENTITY+x}" ]')" "$R"
check "a check sees no agent identity variables" '[ $? = 0 ]'
check "the caller keeps them" '[ "$TEAM_ROLE" = checks ] && [ "$WOLFMUX_IDENTITY" = checks ]'
unset TEAM_ROLE BEADS_ACTOR BEADS_DIR WOLFMUX_IDENTITY
export WOLFMUX_CHECK_TIMEOUT=5
checks_run "$G" "$(js '[ -z "$(cat)" ]')" "$R" <<<"data on the caller's stdin"
check "a check reading stdin gets end of file" '[ $? = 0 ]'
unset WOLFMUX_CHECK_TIMEOUT

echo "== checks_run_clean"
before="$("$GIT_BIN" -C "$G" worktree list --porcelain)"
echo dirty >"$G/dirty.txt"
echo changed >"$G/README.md"
checks_run_clean "$G" "$SHA" "$(js 'test ! -e dirty.txt' 'grep -qx hi README.md' 'pwd -P')" "$R"
rc=$?
check "uncommitted work is not seen, committed is" '[ "$rc" = 0 ]'
wt="$(get ".[2].tail")"
check "the checks ran in another directory" '[ -n "$wt" ] && [ "$wt" != "$G" ]'
check "that worktree is gone afterwards" '[ ! -e "$wt" ] && [ ! -e "$(dirname "$wt")" ]'
check "git worktree list is as before" '[ "$("$GIT_BIN" -C "$G" worktree list --porcelain)" = "$before" ]'
check "the caller's files are untouched" '[ "$(cat "$G/dirty.txt")" = dirty ] && [ "$(cat "$G/README.md")" = changed ]'

checks_run_clean "$G" "$SHA" "$(js 'pwd -P; exit 1')" "$R"
rc=$?
wt="$(get ".[0].tail")"
check "a failing check returns 1" '[ "$rc" = 1 ]'
check "and the worktree is gone" '[ -n "$wt" ] && [ ! -e "$wt" ] && [ "$("$GIT_BIN" -C "$G" worktree list --porcelain)" = "$before" ]'

export WOLFMUX_CHECK_TIMEOUT=1
checks_run_clean "$G" "$SHA" "$(js 'pwd -P; sleep 37.4741')" "$R"
rc=$?
wt="$(get ".[0].tail")"
check "a timeout returns 1 with exit 124" '[ "$rc" = 1 ] && [ "$(get ".[0].exit")" = 124 ]'
check "and the worktree is gone" '[ -n "$wt" ] && [ ! -e "$wt" ] && [ "$("$GIT_BIN" -C "$G" worktree list --porcelain)" = "$before" ]'
unset WOLFMUX_CHECK_TIMEOUT

# INT as from a terminal: the runner is in its own process group with INT not ignored, and the
# whole group gets the signal, like Ctrl-C at a prompt.
/usr/bin/perl -e 'setpgrp(0, 0); $SIG{INT} = "DEFAULT"; exec @ARGV' /bin/bash -c '
  for m in provider-env common checks; do . "$WOLFMUX_HOME/lib/$m.sh"; done
  checks_run_clean "$1" "$2" "$3" "$4"' x "$G" "$SHA" "$(js "pwd -P >$WORK/int-wt; sleep 37.4751")" "$WORK/int.json" &
runner=$!
i=0
while [ ! -s "$WORK/int-wt" ] && [ $i -lt 100 ]; do /bin/sleep 0.1; i=$((i + 1)); done
wt="$(cat "$WORK/int-wt" 2>/dev/null)"
check "the INT test started its worktree" '[ -n "$wt" ] && [ -d "$wt" ]'
/bin/kill -INT -- "-$runner" 2>/dev/null
start=$SECONDS
wait "$runner" 2>/dev/null
took=$((SECONDS - start))
check "INT ends the run at once" '[ "$took" -lt 5 ]'
check "INT leaves no worktree" '[ -n "$wt" ] && [ ! -e "$wt" ] && [ ! -e "$(dirname "$wt")" ]'
check "INT leaves git worktree list as before" '[ "$("$GIT_BIN" -C "$G" worktree list --porcelain)" = "$before" ]'
check "INT leaves no child" '! alive "sleep 37.475"'

check "an unknown sha returns 2" 'checks_run_clean "$G" 0123456789abcdef0123456789abcdef01234567 "$(js true)" "$R"; [ $? = 2 ]'
check "a non-commit returns 2" 'checks_run_clean "$G" "HEAD^{tree}" "$(js true)" "$R"; [ $? = 2 ]'
check "an option-like sha returns 2" 'checks_run_clean "$G" "--orphan" "$(js true)" "$R"; [ $? = 2 ]'
check "not a repository returns 2" 'checks_run_clean "$WORK" "$SHA" "$(js true)" "$R"; [ $? = 2 ]'
check "after all that git worktree list is as before" '[ "$("$GIT_BIN" -C "$G" worktree list --porcelain)" = "$before" ]'

echo "== the caller's environment does not decide (fix 1, 2)"
printf 'exit 0\n' >"$WORK/benv"
/bin/mkdir -p "$WORK/fakebin"
printf '#!/bin/sh\nexit 0\n' >"$WORK/fakebin/grep"
/bin/chmod +x "$WORK/fakebin/grep"
(export BASH_ENV="$WORK/benv" ENV="$WORK/benv"; checks_run "$G" "$(js 'exit 1')" "$R")
check "1. BASH_ENV with exit 0 does not pass a failing check" '[ $? = 1 ] && [ "$(get ".[0].exit")" = 1 ]'
(PATH="$WORK/fakebin:$PATH"; checks_run "$G" "$(js 'grep -q nothing-here README.md')" "$R")
check "1. a fake grep early on PATH is not used" '[ $? = 1 ]'
(PATH="$WORK/fakebin:$PATH"; checks_run "$G" "$(js 'printf "%s" "$PATH"')" "$R")
check "1. the check PATH is the fixed one" '[ "$(get ".[0].tail")" = "${CHECKS_PATH:-unset}" ]'
check "t53 5. the check PATH is the system folders only (no Homebrew, no /usr/local)" '[ "$(get ".[0].tail")" = /usr/bin:/bin:/usr/sbin:/sbin ]'
check "t53 5. every folder of the check PATH is root-owned and not writable by this user" 'IFS=: read -ra ds <<<"$CHECKS_PATH"; for d in "${ds[@]}"; do [ "$(/usr/bin/stat -f %u "$d")" = 0 ] && [ ! -w "$d" ] || exit 1; done'
(checks_run "$G" "$(js 'PATH=/opt/homebrew/bin:$PATH; printf "%s" "$PATH"')" "$R")
check "t53 5. a PATH= prefix in the check itself adds a folder, for that check" '[ "$(get ".[0].tail")" = "/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin" ]'
(export GIT_DIR="$WORK/nope" GIT_WORK_TREE="$WORK" CDPATH="$WORK" SHELLOPTS BASHOPTS
  checks_run "$G" "$(js '[ -z "${GIT_DIR+x}${GIT_WORK_TREE+x}${CDPATH+x}" ] && ! /usr/bin/env | /usr/bin/grep -q "^SHELLOPTS=\|^BASHOPTS="')" "$R")
check "1. GIT_*, CDPATH, SHELLOPTS and BASHOPTS are not passed on" '[ $? = 0 ]'
(export TMUX=/tmp/x,1,0 TMUX_PANE=%9 TMUX_TMPDIR=/tmp WOLFMUX_TEAM=t WOLFMUX_TEAM_ARG=t WOLFMUX_HUMAN=lead PERL5OPT=-Mstrict
  checks_run "$G" "$(js '[ -z "${TMUX+x}${TMUX_PANE+x}${TMUX_TMPDIR+x}${WOLFMUX_TEAM+x}${WOLFMUX_TEAM_ARG+x}${WOLFMUX_HUMAN+x}${PERL5OPT+x}" ] && [ "$WOLFMUX_IN_CHECK" = 1 ]')" "$R")
check "2. no TMUX*, no WOLFMUX_* identity, WOLFMUX_IN_CHECK=1" '[ $? = 0 ]'
check "2. the caller does not get WOLFMUX_IN_CHECK" '[ -z "${WOLFMUX_IN_CHECK+x}" ]'

echo "== a check that starts with - (fix 10)"
checks_run "$G" '["--version"]' "$R"
check "10. '--version' is a command, not a bash option" '[ $? = 1 ] && [ "$(get ".[0].exit")" = 127 ]'

echo "== the clean copy runs nothing of the worker's git (fix 4)"
H="$WORK/hooked"
/bin/mkdir -p "$H"
(cd "$H" && "$GIT_BIN" init -q -b main && printf '* filter=evil\n' >.gitattributes && echo data >f && "$GIT_BIN" add -A &&
  "$GIT_BIN" -c user.email=t@t -c user.name=t commit -qm init) || exit 1
HSHA="$("$GIT_BIN" -C "$H" rev-parse HEAD)"
printf '#!/bin/sh\ntouch %s/hook-ran\n' "$WORK" >"$H/.git/hooks/post-checkout"
/bin/chmod +x "$H/.git/hooks/post-checkout"
"$GIT_BIN" -C "$H" config filter.evil.smudge "touch $WORK/smudge-ran; cat"
"$GIT_BIN" -C "$H" config filter.evil.required true
printf '[filter "evil2"]\n\tsmudge = touch %s/global-ran; cat\n[core]\n\thooksPath = %s/.git/hooks\n' "$WORK" "$H" >"$WORK/gitconfig"
/bin/rm -f "$WORK/hook-ran" "$WORK/smudge-ran" "$WORK/global-ran"
(export GIT_CONFIG_GLOBAL="$WORK/gitconfig"; checks_run_clean "$H" "$HSHA" "$(js 'grep -qx data f')" "$R")
rc=$?
check "4. the clean copy is made and the check passes" '[ "$rc" = 0 ]'
check "4. a planted post-checkout hook does not run" '[ ! -e "$WORK/hook-ran" ]'
check "4. a smudge filter does not run" '[ ! -e "$WORK/smudge-ran" ] && [ ! -e "$WORK/global-ran" ]'
check "4. the worker's repository gets no worktree" '[ "$("$GIT_BIN" -C "$H" worktree list | wc -l | tr -d " ")" = 1 ]'

echo "== a SHA-256 repository (fix 13)"
S="$WORK/s256"
/bin/mkdir -p "$S"
if (cd "$S" && "$GIT_BIN" init -q -b main --object-format=sha256 && echo x >x && "$GIT_BIN" add -A &&
  "$GIT_BIN" -c user.email=t@t -c user.name=t commit -qm i) >/dev/null 2>&1; then
  SSHA="$("$GIT_BIN" -C "$S" rev-parse HEAD)"
  check "13. a 64-character sha runs in a clean copy" '[ "${#SSHA}" = 64 ] && checks_run_clean "$S" "$SSHA" "$(js "test -f x")" "$R"'
fi

echo "== signals: TERM at once, KILL leaves nothing for long (fix 9)"
T="$WORK/tmp"
/bin/mkdir -p "$T"
vpid() { for f in "$T"/wm-verify.*/pid; do [ -f "$f" ] && /bin/cat "$f" && return 0; done; return 1; }
(export TMPDIR="$T" WOLFMUX_CHECK_TIMEOUT=20; checks_run_clean "$G" "$SHA" "$(js 'sleep 37.4781')" "$WORK/term.json") &
bg=$!
i=0
while ! alive "sleep 37.478" && [ $i -lt 100 ]; do /bin/sleep 0.1; i=$((i + 1)); done
p="$(vpid)"
check "9. the copy holds the runner's pid" '[ -n "$p" ] && /bin/kill -0 "$p"'
start=$SECONDS
[ -z "$p" ] || /bin/kill -TERM "$p" 2>/dev/null
wait "$bg" 2>/dev/null
took=$((SECONDS - start))
check "9. TERM to the runner alone ends it at once" '[ "$took" -lt 5 ]'
check "9. and leaves no child and no copy" '! alive "sleep 37.478" && ! ls -d "$T"/wm-verify.* >/dev/null 2>&1'
(export TMPDIR="$T" WOLFMUX_CHECK_TIMEOUT=20; checks_run_clean "$G" "$SHA" "$(js 'sleep 37.4791')" "$WORK/kill.json") &
bg=$!
i=0
while ! alive "sleep 37.479" && [ $i -lt 100 ]; do /bin/sleep 0.1; i=$((i + 1)); done
p="$(vpid)"
[ -z "$p" ] || /bin/kill -KILL "$p" 2>/dev/null
wait "$bg" 2>/dev/null
/usr/bin/pkill -f "sleep 37.479" 2>/dev/null
i=0
while alive "sleep 37.479" && [ $i -lt 50 ]; do /bin/sleep 0.1; i=$((i + 1)); done
check "9. SIGKILL leaves the copy behind" 'ls -d "$T"/wm-verify.* >/dev/null 2>&1'
(export TMPDIR="$T"; checks_run_clean "$G" "$SHA" "$(js true)" "$R")
check "9. the next verify removes it" '! ls -d "$T"/wm-verify.* >/dev/null 2>&1'

echo "== checks_report"
checks_run "$G" "$(js 'echo fine' 'echo broken; exit 2')" "$R"
OUT="$(checks_report "$R")"
check "the report names each command" 'printf "%s\n" "$OUT" | grep -q "echo fine" && printf "%s\n" "$OUT" | grep -q "exit 2"'
check "the report says which failed" 'printf "%s\n" "$OUT" | grep -q "FAIL" && printf "%s\n" "$OUT" | grep -q "pass"'
check "the report shows the failing tail" 'printf "%s\n" "$OUT" | grep -q "broken"'
check "the report hides a passing tail" '! printf "%s\n" "$OUT" | grep -qx " *fine"'
export WOLFMUX_CHECK_TIMEOUT=1
checks_run "$G" "$(js 'sleep 37.4761')" "$R"
unset WOLFMUX_CHECK_TIMEOUT
check "a timeout is named in the report" 'checks_report "$R" | grep -q "timed out"'
checks_run "$G" "$(js true 'exit 1' true true true)" "$R"
check "11. the report counts the checks that did not run" 'checks_report "$R" 5 | grep -q "1 of 5 passed, 3 not run"'
check "11. without a total it counts what ran" 'checks_report "$R" | grep -q "1 of 2 passed"'
checks_run "$G" "$(js 'wm_no_such_tool_104 --x')" "$R"
OUT="$(checks_report "$R")"
check "t104. exit 127 names the tool that was not found" 'printf "%s\n" "$OUT" | grep -q "note: wm_no_such_tool_104 was not found"'
check "t104. exit 127 says the PATH is fixed by design" 'printf "%s\n" "$OUT" | grep -q "PATH /usr/bin:/bin:/usr/sbin:/sbin by design"'
check "t104. exit 127 gives the fix" 'printf "%s\n" "$OUT" | grep -qF "PATH=/opt/homebrew/bin:\$PATH wm_no_such_tool_104"'
checks_run "$G" "$(js 'VAR=x wm_no_such_tool_104b')" "$R"
check "t104. a VAR=x prefix still names the tool" 'checks_report "$R" | grep -q "note: wm_no_such_tool_104b was not found"'
checks_run "$G" "$(js 'printf "x: \033[31mevil: command not found\n"; exit 127')" "$R"
OUT="$(checks_report "$R")"
check "t104. an odd name in the output prints the fallback" 'printf "%s\n" "$OUT" | grep -q "note: a command was not found"'
check "t104. no ESC byte in the note" '! printf "%s\n" "$OUT" | grep "note:" | LC_ALL=C grep -q "$(printf "\033")"'
checks_run "$G" "$(js 'exit 2')" "$R"
check "t104. other failures get no such line" '! checks_report "$R" | grep -q "was not found"'
check "t106. the 127 note names the check-path policy, searched after the fixed PATH" 'checks_run "$G" "$(js wm_no_such_tool_106)" "$R"; checks_report "$R" | grep -qF "or set it once for the project (searched after the fixed PATH): teamctl policy check-path <folder>"'

echo "== t106: CHECKS_PATH_EXTRA (the check-path policy) after the fixed PATH"
TOOLS="$WORK/tools106"
/bin/mkdir -p "$TOOLS"
printf '#!/bin/sh\necho wm-tool-106-ran\n' >"$TOOLS/wm_tool_106"
/bin/chmod +x "$TOOLS/wm_tool_106"
# round 1 point 3: a fake git in a check-path folder must never be the git a check runs
printf '#!/bin/sh\necho wm-fake-git-106\n' >"$TOOLS/git"
/bin/chmod +x "$TOOLS/git"
checks_run "$G" "$(js 'echo "$PATH"')" "$R"
check "t106. default: the PATH is the fixed one, byte for byte" '[ "$(get ".[0].tail")" = "/usr/bin:/bin:/usr/sbin:/sbin" ]'
check "t106. default: CHECKS_PATH_EXTRA is empty after loading" '[ "${CHECKS_PATH_EXTRA-unset}" = "" ]'
check "t106. an exported CHECKS_PATH_EXTRA does not survive loading checks.sh" '[ -z "$(CHECKS_PATH_EXTRA="$TOOLS" /bin/bash -c ". \"$WOLFMUX_HOME/lib/checks.sh\"; printf %s \"\$CHECKS_PATH_EXTRA\"")" ]'
CHECKS_PATH_EXTRA="$TOOLS:/opt/wm-none-106"
checks_run "$G" "$(js 'echo "$PATH"' 'wm_tool_106' 'git --version; command -v git')" "$R"
check "t106. set: the fixed PATH comes first, then the folders" '[ "$(get ".[0].tail")" = "/usr/bin:/bin:/usr/sbin:/sbin:$TOOLS:/opt/wm-none-106" ]'
check "t106. set: a fake git in a check-path folder is NOT the git a check runs" '[ "$(get ".[2].exit")" = 0 ] && ! printf %s "$(get ".[2].tail")" | grep -q wm-fake-git-106 && printf %s "$(get ".[2].tail")" | grep -qx /usr/bin/git'
check "t106. set: a tool in such a folder is found and runs (under the sandbox)" '[ "$(get ".[1].exit")" = 0 ] && [ "$(get ".[1].tail")" = wm-tool-106-ran ]'
for bad in "relative/bin" "$TOOLS::/bin" "$TOOLS:" ":$TOOLS" "$TOOLS
/bin"; do
  CHECKS_PATH_EXTRA="$bad"
  checks_run "$G" "$(js 'echo "$PATH"')" "$R"
  check "t106. a broken extra ($(printf %s "$bad" | tr '\n' N)) gives the fixed PATH alone" '[ "$(get ".[0].tail")" = "/usr/bin:/bin:/usr/sbin:/sbin" ]'
done
CHECKS_PATH_EXTRA=""
checks_run "$G" "$(js 'wm_tool_106')" "$R"
check "t106. unset again: the tool is not found" '[ "$(get ".[0].exit")" = 127 ]'
check "an empty results file reports nothing" 'echo "[]" >"$R" && [ -z "$(checks_report "$R")" ]'

printf '\n%s passed, %s failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]

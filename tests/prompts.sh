#!/bin/bash
# tests/prompts.sh — lib/prompts.sh and `doctor --prompts` (report only). Standalone.
# shellcheck disable=SC2016  # fixtures and check strings hold backticks on purpose
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/wolfmux-prompts-test.XXXXXX")"
WORK="$(cd "$WORK" && pwd -P)"
export WOLFMUX_HOME="$REPO/config/wolfmux"
export WOLFMUX_DATA="$WORK/data"
export WOLFMUX_PROVIDERS=""
export HOME="$WORK/home"
/bin/mkdir -p "$HOME"
unset WOLFMUX_ROOT TEAM_ROLE BEADS_ACTOR WOLFMUX_TEAM WOLFMUX_TEAM_ARG TMUX TMUX_PANE WOLFMUX_NOTIFY

for module in provider-env common registry tmuxctl worktree doctor prompts; do
  # shellcheck source=/dev/null
  [ ! -r "$WOLFMUX_HOME/lib/$module.sh" ] || . "$WOLFMUX_HOME/lib/$module.sh"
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
cleanup() { /bin/rm -rf "$WORK"; }
trap cleanup EXIT

put() { # <file> <line...>
  local file="$1"
  shift
  /bin/mkdir -p "$(dirname "$file")"
  printf '%s\n' "$@" >"$file"
}
new_repo() { # <dir>
  /bin/mkdir -p "$1"
  "$GIT_BIN" -C "$1" init -q -b main
}
sums() { # <dir> — every file and link, with its content
  (cd "$1" && /usr/bin/find . -path ./.git -prune -o \( -type f -o -type l \) -print | LC_ALL=C sort |
    while IFS= read -r f; do
      if [ -L "$f" ]; then printf '%s -> %s\n' "$f" "$(readlink "$f")"; else shasum "$f"; fi
    done)
}
# run <dir> <args...> — cmd_doctor as teamctl runs it (set -euo pipefail); sets OUT and RC
run() {
  local dir="$1"
  shift
  OUT="$(cd "$dir" && set -euo pipefail && cmd_doctor "$@" 2>&1)"
  RC=$?
}
has() { printf '%s\n' "$OUT" | grep -qF -- "$1"; }

# --- a project with hits and near misses --------------------------------------------------
P="$WORK/a project"
new_repo "$P"
put "$P/CLAUDE.md" \
  'Always ask the lead before a deploy.' \
  'We always ship on Friday and ask nobody.' \
  'See `docs/real file.md` and `src/gone.sh` here.' \
  'Real: `src/real.sh` and `src/real.sh:12` and `src/real.sh:3-9`.' \
  'Not paths: `https://x.test/a` `/ship` `a/*.md` `a/<id>` `$HOME/x` `a|b/c` `{a}/b` `a?/b` `plain`.' \
  'Home: `~/there.txt`, not there: `~/nowhere.txt`.' \
  'Double ``fenced/inline.md`` is left alone.' \
  '```bash' \
  'cat `fenced/gone.sh`' \
  '```' \
  '````' \
  '```' \
  '`nested/gone.sh`' \
  '````' \
  'After the fences: `after/gone.sh:7`'
put "$P/src/real.sh" 'echo hi'
put "$P/docs/real file.md" 'x'
put "$HOME/there.txt" 'x'
put "$P/AGENTS.md" "NEVER MAKE ANY ASSUMPTIONS." "Don't proceed without approval." 'When in doubt, ask.' \
  'Ask before every commit.' 'Do not assume the schema.' 'I assume you never ask.'
put "$P/.claude/rules/near by.md" 'Relative: `beside.md` `sub/beside.md`.'
put "$P/.claude/rules/sub/beside.md" 'x'
put "$P/.claude/commands/ship it.md" 'ship v1'
put "$P/.cursor/commands/ship it.md" 'ship v2'
put "$P/.claude/commands/same.md" 'same'
put "$P/.cursor/commands/same.md" 'same'
printf 'always ask\0\1\2\n' >"$P/.cursor/blob.bin"
{
  echo 'always ask'
  /usr/bin/head -c 1100000 /dev/zero | tr '\0' 'x'
} >"$P/.cursor/big.md"
put "$WORK/outside/secret.md" 'always ask outside'
/bin/ln -s "$WORK/outside/secret.md" "$P/.claude/rules/link.md"
/bin/ln -s "$WORK/outside" "$P/.claude/commands/linkdir"
printf 'always ask \033[31mred\r\n' >"$P/.claude/rules/esc.md"

before="$(sums "$P")"
run "$P" --prompts
printf '%s\n' "$OUT" >"$WORK/report"

check "findings exit 2" '[ "$RC" -eq 2 ]'
check "always-ask hit with file and line" 'has "CLAUDE.md:1: Always ask the lead before a deploy."'
check "always-ask near miss is quiet" '! has "CLAUDE.md:2:"'
check "upper case, never make any assumptions" 'has "AGENTS.md:1: NEVER MAKE ANY ASSUMPTIONS."'
check "do not proceed without approval" 'has "AGENTS.md:2:"'
check "when in doubt, ask" 'has "AGENTS.md:3:"'
check "ask before every" 'has "AGENTS.md:4:"'
check "do not assume" 'has "AGENTS.md:5:"'
check "assume near miss is quiet" '! has "AGENTS.md:6:"'
check "missing path reported" 'has "CLAUDE.md:3: src/gone.sh"'
check "existing path with a space in the root is quiet" '! has "real file"'
check "existing paths and line suffixes are quiet" '! has "CLAUDE.md:4:"'
check "urls, commands and patterns are not paths" '! has "CLAUDE.md:5:"'
check "home paths are looked up in HOME" 'has "CLAUDE.md:6: ~/nowhere.txt" && ! has "there.txt, " && ! has ": ~/there.txt"'
check "double backticks are left alone" '! has "fenced/inline.md"'
check "fenced lines are skipped" '! has "fenced/gone.sh" && ! has "nested/gone.sh"'
check "paths after a fence are read, line suffix cut" 'has "CLAUDE.md:15: after/gone.sh"'
check "path found from the files own folder" '! has "sub/beside.md"'
check "differing copies reported" 'has ".cursor/commands/ship it.md:1: differs from .claude/commands/ship it.md"'
check "equal copies are quiet" '! has "same.md"'
check "binary file skipped" '! has "blob.bin"'
check "file over 1 MB skipped" '! has "big.md"'
check "links out of the project are not followed" '! has "outside" && ! has "link.md" && ! has "linkdir"'
check "control characters are not printed" 'has ".claude/rules/esc.md:1: always ask [31mred" && ! grep -q "$(printf "\033")" "$WORK/report"'
check "none of the other doctor sections runs" '! has "teamctl doctor  (" && ! has "Tools" && ! has "result:"'
check "nothing edited" '[ "$before" = "$(sums "$P")" ]'

# --- a link inside the project is followed once ------------------------------------------
L="$WORK/linked"
new_repo "$L"
put "$L/docs/agents.md" 'Always ask first.'
/bin/ln -s docs/agents.md "$L/CLAUDE.md"
/bin/ln -s CLAUDE.md "$L/AGENTS.md"
run "$L" --prompts
check "link inside the project is read" 'has "CLAUDE.md:1: Always ask first."'
check "the same file is read once" '! has "AGENTS.md:1:"'

# --- clean, empty, wrong use -------------------------------------------------------------
C="$WORK/clean project"
new_repo "$C"
put "$C/CLAUDE.md" 'Use `src/x.sh`.'
put "$C/src/x.sh" 'x'
before="$(sums "$C")"
run "$C" --prompts
check "clean project exits 0" '[ "$RC" -eq 0 ] && has "nothing found"'
check "clean project not edited" '[ "$before" = "$(sums "$C")" ]'

E="$WORK/empty"
new_repo "$E"
run "$E" --prompts
check "no instruction files: exit 0 and says so" '[ "$RC" -eq 0 ] && has "no instruction files"'

run "$P" --prompts --probe
check "--prompts --probe is a usage error" '[ "$RC" -eq 64 ]'
run "$P" --probe --prompts
check "--probe --prompts is a usage error" '[ "$RC" -eq 64 ]'
run "$P" --bogus
check "usage text names --prompts" '[ "$RC" -eq 64 ] && has "--prompts"'

/bin/mkdir -p "$WORK/nogit"
export GIT_CEILING_DIRECTORIES="$WORK"
run "$WORK/nogit" --prompts
check "outside a project: a clear message" '[ "$RC" -eq 1 ] && has "inside a project"'

printf '\n%s passed, %s failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]

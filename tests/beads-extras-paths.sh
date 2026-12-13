#!/bin/bash
# beads-extras-paths.sh — t148 round 1: the Beads extras (pane hook, bd permission rules) through
# the REAL paths, not by calling the helper directly:
#   · `teamctl store beads` (real teamctl, fake bd): extras + workspace event hooks, settings mode kept
#   · beads_ensure skip on an existing workspace still adds extras; add-only (never overwrite)
#   · doctor says nothing about bd on native / no-project runs, also in the Codex rule-file note
#
#   tests/beads-extras-paths.sh
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/wolfmux-bxp.XXXXXX")"
trap '/bin/rm -rf "$WORK"' EXIT
export HOME="$WORK/home"
umask 022
unset BEADS_DIR WOLFMUX_STORE PROJECT_STATE TEAM_ROLE BEADS_ACTOR WOLFMUX_IDENTITY WOLFMUX_TEAM TMUX_PANE
for _v in $(env | sed -n 's/^\(WOLFMUX_[A-Za-z_0-9]*\)=.*/\1/p') CODEX_HOME CLAUDE_CONFIG_DIR; do unset "$_v"; done
export WOLFMUX_DISK_MIN_GB=1
/bin/mkdir -p "$HOME/.claude" "$HOME/.codex" "$WORK/proj/.beads" "$WORK/fb"
git -C "$WORK/proj" init -q 2>/dev/null
git -C "$WORK/proj" -c user.name=t -c user.email=t@t commit -q --allow-empty -m i 2>/dev/null
printf '#!/bin/bash\n[ "$1" = where ] && echo "%s/proj/.beads"\nexit 0\n' "$WORK" >"$WORK/fb/bd"
/bin/chmod +x "$WORK/fb/bd"
SETTINGS="$HOME/.claude/settings.json"
echo '{}' >"$SETTINGS"
/bin/chmod 600 "$SETTINGS"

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
mode_of() { /usr/bin/stat -f %Lp "$1" 2>/dev/null || stat -c %a "$1"; }
allowed() { jq -e --arg r "$1" '.permissions.allow | index($r)' "$SETTINGS"; }

"$REPO/install.sh" --no-path --no-notifier-app >"$WORK/install.log" 2>&1
check "setup: default install adds no bd rule and no hook" '! allowed "Bash(bd *)" && [ ! -e "$HOME/.config/wolfmux/hooks/beads-nudge" ]'
/bin/chmod 600 "$SETTINGS"
HOOKS="$WORK/proj/.beads/hooks"

echo "== teamctl store beads (real command)"
(cd "$WORK/proj" && PATH="$WORK/fb:$HOME/bin:$PATH" "$HOME/bin/teamctl" store beads >"$WORK/store.log" 2>&1)
check "store beads ran" 'grep -q "switched to beads" "$WORK/store.log"'
check "store beads: the bd rule and the hook are added" 'allowed "Bash(bd *)" && [ -x "$HOME/.config/wolfmux/hooks/beads-nudge" ]'
check "store beads: a mode-600 settings file stays 600" '[ "$(mode_of "$SETTINGS")" = 600 ]'
check "store beads: the workspace event hooks are installed in a hand-made workspace" '[ -x "$HOOKS/on_create" ] && [ -x "$HOOKS/on_update" ] && [ -x "$HOOKS/on_close" ] && grep -q "wolfmux-hook v1" "$HOOKS/on_create"'

echo "== --skip-beads on an existing workspace"
/bin/rm -rf "$HOOKS" "$HOME/.config/wolfmux/hooks/beads-nudge"
jq 'del(.permissions.allow[] | select(. == "Bash(bd *)"))' "$SETTINGS" >"$SETTINGS.t" && /bin/mv -f "$SETTINGS.t" "$SETTINGS"; /bin/chmod 600 "$SETTINGS"
SK="$(env REPO="$REPO" W="$WORK" PATH="$WORK/fb:$PATH" bash -c '
  . "$REPO/config/wolfmux/lib/common.sh"; . "$REPO/config/wolfmux/lib/beads.sh"
  WOLFMUX_HOME="$HOME/.config/wolfmux"; JQ_BIN="$(command -v jq)"; BD_BIN="$W/fb/bd"; ROOT="$W/proj"
  beads_ensure skip; echo "rc=$?"' 2>&1)"
check "skip: returns 0, and still adds extras and hooks when the workspace exists" 'printf "%s" "$SK" | grep -q "rc=0" && allowed "Bash(bd *)" && [ -x "$HOME/.config/wolfmux/hooks/beads-nudge" ] && [ -x "$HOOKS/on_create" ] && [ "$(mode_of "$SETTINGS")" = 600 ]'
SK2="$(env REPO="$REPO" W="$WORK" bash -c '
  . "$REPO/config/wolfmux/lib/common.sh"; . "$REPO/config/wolfmux/lib/beads.sh"
  WOLFMUX_HOME="$HOME/.config/wolfmux"; BD_BIN=""; ROOT="$W/proj"; beads_ensure skip; echo "rc=$?"' 2>&1)"
check "skip without bd: still just returns 0" 'printf "%s" "$SK2" | grep -q "rc=0"'

echo "== add-only: a file that differs is never overwritten"
HK="$HOME/.config/wolfmux/hooks/beads-nudge"
echo "# my own hook" >"$HK"
/bin/rm -f "$HOME/.codex/rules/wolfmux-beads.rules"
echo "# my own rules" >"$HOME/.codex/rules/wolfmux-beads.rules"
EX="$(env REPO="$REPO" bash -c '
  . "$REPO/config/wolfmux/lib/common.sh"; . "$REPO/config/wolfmux/lib/beads.sh"
  WOLFMUX_HOME="$HOME/.config/wolfmux"; JQ_BIN="$(command -v jq)"; beads_enable_extras' 2>&1)"
check "a differing hook file is left alone, and it says so" '[ "$(cat "$HK")" = "# my own hook" ] && printf "%s" "$EX" | grep -q "differs.*left untouched"'
check "a differing Codex rule file is left alone, and it says so" '[ "$(cat "$HOME/.codex/rules/wolfmux-beads.rules")" = "# my own rules" ] && printf "%s" "$EX" | grep -q "left untouched"'

echo "== doctor and bd (real doctor run)"
doc() { (cd "$1" && PATH="$HOME/bin:$PATH" "$HOME/bin/teamctl" doctor 2>&1); }
/bin/rm -f "$HOME/.codex/rules/wolfmux.rules"
NP="$(cd "$WORK" && PATH="$HOME/bin:$PATH" "$HOME/bin/teamctl" doctor 2>&1)"
check "doctor outside a project: no bd word in the Codex rule-file note" 'printf "%s" "$NP" | grep -q "no ~/.codex/rules/wolfmux.rules" && ! printf "%s" "$NP" | grep "wolfmux.rules" | grep -qw bd'
/bin/mkdir -p "$WORK/nat" && git -C "$WORK/nat" init -q 2>/dev/null
NAT="$(WOLFMUX_STORE=native doc "$WORK/nat")"
check "doctor on a native project: no bd word in the Codex rule-file note" 'printf "%s" "$NAT" | grep -q "no ~/.codex/rules/wolfmux.rules" && ! printf "%s" "$NAT" | grep "wolfmux.rules" | grep -qw bd'
BDS="$(WOLFMUX_STORE=beads doc "$WORK/proj")"
check "doctor on a Beads project: the note still names bd" 'printf "%s" "$BDS" | grep "wolfmux.rules" | grep -qw bd'

echo "== round 2: private temp file, symlinked settings, empty workspace lookup, start path"
ens() { env REPO="$REPO" W="$WORK" PATH="$WORK/fb:$PATH" bash -c '
  . "$REPO/config/wolfmux/lib/common.sh"; . "$REPO/config/wolfmux/lib/beads.sh"
  WOLFMUX_HOME="$HOME/.config/wolfmux"; JQ_BIN="$(command -v jq)"; BD_BIN="$W/fb/bd"; ROOT="$W/proj"
  beads_ensure "$1"; echo "rc=$?"' _ "$1" 2>&1; }
reset_extras() {
  /bin/rm -rf "$HOOKS" "$HOME/.config/wolfmux/hooks/beads-nudge" "$HOME/.codex/rules/wolfmux-beads.rules"
  echo '{}' >"$SETTINGS"
}
reset_extras; /bin/chmod 644 "$SETTINGS"
out="$(ens yes)"
check "start path (beads_ensure yes, workspace exists): extras + hooks added, a 644 settings file ends 600" 'printf "%s" "$out" | grep -q "rc=0" && allowed "Bash(bd *)" && [ -x "$HOOKS/on_close" ] && [ "$(mode_of "$SETTINGS")" = 600 ]'
check "no temp or stray file is left next to settings.json" '! /bin/ls "$HOME/.claude" | grep -q "tmp\."'
reset_extras; /bin/mv "$SETTINGS" "$WORK/real-settings.json"; /bin/chmod 755 "$WORK/real-settings.json"; ln -s "$WORK/real-settings.json" "$SETTINGS"
out="$(ens ask)"
check "symlinked settings.json: still a symlink, the target got the rule and is 600" '[ -L "$SETTINGS" ] && jq -e ".permissions.allow | index(\"Bash(bd *)\")" "$WORK/real-settings.json" && [ "$(mode_of "$WORK/real-settings.json")" = 600 ]'
/bin/rm -f "$SETTINGS"; /bin/mv "$WORK/real-settings.json" "$SETTINGS"
reset_extras; /bin/chmod 400 "$SETTINGS"
out="$(ens yes)"
check "a stricter settings file (400) keeps its own mode" '[ "$(mode_of "$SETTINGS")" = 400 ]'
/bin/chmod 600 "$SETTINGS"
# ---- the negative tests below can not write outside this temp folder, whatever the code does ----
# guard_copy <in> <out>: copy beads.sh with its hook-folder writers (mkdir, the hook write, chmod)
# routed through stubs that refuse any path outside $WORK and log the attempt in $WORK/attempts.
guard_copy() {
  sed -e 's|/bin/mkdir -p "\$dir"|_t_mkdir "$dir"|' \
    -e 's|_beads_hook_body >"\$path"|_beads_hook_body \| _t_write "$path"|' \
    -e 's|/bin/chmod 755 "\$path"|_t_chmod 755 "$path"|' "$1" >"$2" || return 1
  cat >>"$2" <<'GUARD'
_t_in() { case "$1" in "$T_ALLOW"/*) return 0 ;; esac; echo "$*" >>"$T_ATTEMPTS"; return 1; }
_t_mkdir() { _t_in "$1" && /bin/mkdir -p "$1"; }
_t_chmod() { _t_in "$2" && /bin/chmod "$1" "$2"; }
_t_write() { if _t_in "$1"; then /bin/cat >"$1"; else /bin/cat >/dev/null; return 1; fi; }
GUARD
  # structural check: every writer is routed through a stub
  grep -q '_t_mkdir "\$dir"' "$2" && grep -q '| _t_write "\$path"' "$2" && grep -q '_t_chmod 755 "\$path"' "$2"
}
export T_ALLOW="$WORK" T_ATTEMPTS="$WORK/attempts"
GC="$WORK/beads-guarded.sh"
if ! guard_copy "$REPO/config/wolfmux/lib/beads.sh" "$GC"; then
  echo "  FAIL  test guard: the writers in beads.sh are not routed through the stubs; stopping before any call"
  echo; echo "result: $passed passed, $((failed + 1)) failed"; exit 1
fi
passed=$((passed + 1)); echo "  pass  test guard is in place (mkdir, hook write, chmod all stubbed)"
# probe <beads.sh copy>: beads_install_hooks "" under set -e in a subshell; prints rc and the stub log
probe() {
  /bin/rm -f "$T_ATTEMPTS"
  ( set +u; . "$REPO/config/wolfmux/lib/common.sh"; . "$1"; set -e; rc=0; beads_install_hooks "" || rc=$?; echo "rc=$rc" ) 2>&1
  [ ! -e "$T_ATTEMPTS" ] || echo "ATTEMPTS: $(cat "$T_ATTEMPTS")"
}
HK2="$(probe "$GC")"
check "beads_install_hooks refuses an empty workspace dir: says so, returns 1, attempts no write" 'printf "%s" "$HK2" | grep -q "rc=1" && printf "%s" "$HK2" | grep -q "no workspace directory" && ! printf "%s" "$HK2" | grep -q ATTEMPTS'
# the same probe on a copy WITHOUT the empty-dir guard must be caught: a write attempt is recorded and refused
MUT="$WORK/beads-mutant.sh"
grep -v 'no workspace directory' "$GC" >"$MUT"
HKM="$(probe "$MUT")"
check "mutation: without the empty-dir guard the probe records write attempts on /hooks (and nothing is written)" 'printf "%s" "$HKM" | grep -q "ATTEMPTS: /hooks" && [ ! -e /hooks/on_create ]'
# a bd that answers `where` once, then nothing: a second lookup would be empty and aim at /hooks.
# The installed beads.sh in the test HOME gets the same guarded writers.
IB="$HOME/.config/wolfmux/lib/beads.sh"
guard_copy "$IB" "$IB.t" && /bin/mv "$IB.t" "$IB" || { echo "  FAIL  test guard: installed beads.sh cannot be guarded; stopping"; echo; echo "result: $passed passed, $((failed + 1)) failed"; exit 1; }
printf '#!/bin/bash\nif [ "$1" = where ]; then [ -e "%s/seen" ] && exit 0; : >"%s/seen"; echo "%s/proj/.beads"; fi\nexit 0\n' "$WORK" "$WORK" "$WORK" >"$WORK/fb/bd"
/bin/rm -f "$WORK/seen" "$T_ATTEMPTS"; reset_extras
(cd "$WORK/proj" && PATH="$WORK/fb:$HOME/bin:$PATH" "$HOME/bin/teamctl" store beads >"$WORK/store2.log" 2>&1); rc=$?
check "store beads looks the workspace up once: it succeeds and the hooks go into the workspace" '[ "$rc" -eq 0 ] && [ -x "$HOOKS/on_create" ] && [ ! -e "$T_ATTEMPTS" ]'

echo "== round 3: a failed hook write fails the switch; the settings temp file is unique"
printf '#!/bin/bash\n[ "$1" = where ] && echo "%s/proj/.beads"\nexit 0\n' "$WORK" >"$WORK/fb/bd"
reset_extras; echo native >"$(ls -d "$HOME"/.wolfmux/state/*/ | head -1)store" 2>/dev/null
/bin/mkdir -p "$HOOKS"; ln -s "$WORK/no-such-dir/on_create" "$HOOKS/on_create" # the first hook cannot be written, the others can
(cd "$WORK/proj" && PATH="$WORK/fb:$HOME/bin:$PATH" "$HOME/bin/teamctl" store beads >"$WORK/store3.log" 2>&1); rc=$?
check "one hook that cannot be written makes 'store beads' fail with a message (a later success must not hide it), and the store is not switched" '[ "$rc" -ne 0 ] && grep -q "cannot write\|could not be installed" "$WORK/store3.log" && ! grep -q "switched to beads" "$WORK/store3.log"'
/bin/rm -rf "$HOOKS"
reset_extras
LEFT="$(env REPO="$REPO" bash -c '
  . "$REPO/config/wolfmux/lib/common.sh"; . "$REPO/config/wolfmux/lib/beads.sh"
  WOLFMUX_HOME="$HOME/.config/wolfmux"; JQ_BIN="$(command -v jq)"
  : >"$HOME/.claude/settings.json.tmp.$$"; echo "$HOME/.claude/settings.json.tmp.$$"; beads_enable_extras >/dev/null 2>&1')"
check "the settings temp is not named after the PID: a file with that name is neither reused nor removed, and the rule is added" '[ -e "$LEFT" ] && allowed "Bash(bd *)"'
/bin/rm -f "$LEFT"

echo
echo "result: $passed passed, $failed failed"
[ "$failed" -eq 0 ]

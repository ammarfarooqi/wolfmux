#!/bin/bash
# permissions.sh — what install.sh and uninstall.sh do to ~/.claude/settings.json,
# rehearsed in a throwaway HOME. Nothing of yours is read or written; no team is started.
#
# The rules go into the GLOBAL settings file, so they apply to every Claude Code session on
# the machine. A rule is a prefix match: `Bash(git log *)` also allows
# `git log --output=<any file>` (writes it), and `Bash(tmux -L wolfmux list-panes *)` also
# allows `... list-panes ';' run-shell <anything>`. Such rules are retired: never added
# again, and taken out of a settings file that an earlier version put them into.
#
#   tests/permissions.sh
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/wolfmux-permissions.XXXXXX")"
trap '/bin/rm -rf "$WORK"' EXIT
export HOME="$WORK/home"
export WOLFMUX_TMUX_SOCKET="wolfmux-test-permissions-$$" WOLFMUX_LEGACY_SOCKET="wolfmux-test-permissions-old-$$" # uninstall refuses while a team runs on the real sockets
unset WOLFMUX_MIGRATING CLAUDE_CONFIG_DIR
/bin/mkdir -p "$HOME/.claude"
SETTINGS="$HOME/.claude/settings.json"
FLAGS="--no-path --no-codex-rules --no-notifier-app"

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
allowed() { jq -e --arg rule "$1" '(.permissions.allow // []) | index($rule) != null' "$SETTINGS"; }
UNSAFE='Bash(git diff *)|Bash(git log *)|Bash(git show *)|Bash(tmux -L wolfmux list-panes *)|Bash(tmux -L wolfmux capture-pane *)'
none_unsafe() { jq -e --arg unsafe "$UNSAFE" '($unsafe | split("|")) as $u | [(.permissions.allow // [])[] | select(. as $r | $u | index($r))] | length == 0' "$SETTINGS"; }

echo "== a fresh install"
# shellcheck disable=SC2086
"$REPO/install.sh" $FLAGS >"$WORK/install-1.log" 2>&1
check "install: teamctl is allowed, destroy always asks" 'allowed "Bash(teamctl *)" && jq -e ".permissions.ask | index(\"Bash(teamctl destroy *)\") != null" "$SETTINGS"'
# t148: Beads is an option. A default install adds no bd rule and no hook, and says nothing about bd.
check "t148 install: no bd rule, no beads hook in hooks/, no word about bd in the output" '! allowed "Bash(bd *)" && [ ! -e "$HOME/.config/wolfmux/hooks/beads-nudge" ] && ! grep -qiw "bd" "$WORK/install-1.log"'
check "t148 install: the Beads extras are kept inert in beads-optional/" '[ -x "$HOME/.config/wolfmux/beads-optional/beads-nudge" ] && [ -f "$HOME/.config/wolfmux/beads-optional/permissions-beads.json" ] && [ -f "$HOME/.config/wolfmux/beads-optional/wolfmux-beads.rules.template" ]'
beads_extras() { bash -c '. "$REPO/config/wolfmux/lib/common.sh"; . "$REPO/config/wolfmux/lib/beads.sh"; WOLFMUX_HOME="$HOME/.config/wolfmux"; JQ_BIN="$(command -v jq)"; beads_enable_extras; beads_enable_extras' 2>&1; }
check "t148 a project set to Beads adds the hook and the bd rule, once" 'out="$(REPO="$REPO" beads_extras)"; [ -x "$HOME/.config/wolfmux/hooks/beads-nudge" ] && allowed "Bash(bd *)" && [ "$(jq -r ".permissions.allow | map(select(. == \"Bash(bd *)\")) | length" "$SETTINGS")" = 1 ] && printf "%s" "$out" | grep -q "Beads: Claude Code rule"'
check "install: no rule that can write a file or run a command through its arguments" 'none_unsafe'
check "install: the rules file names what it retired, and adds none of it" 'jq -e "(.retired | length) >= 5 and ((.allow - .retired) == .allow)" "$REPO/claude/permissions.json"'

echo "== over a settings file that an earlier version wrote"
jq -n --arg unsafe "$UNSAFE" '{model: "keep-me", permissions: {allow: (["Bash(npm test *)", "Bash(teamctl *)"] + ($unsafe | split("|"))), deny: ["Bash(rm -rf *)"]}}' >"$SETTINGS"
# shellcheck disable=SC2086
"$REPO/install.sh" $FLAGS >"$WORK/install-2.log" 2>&1
check "upgrade: the retired rules are taken out" 'none_unsafe'
check "upgrade: it says which rules it took out, and keeps a backup holding them" 'grep -q "retired.*git log" "$WORK/install-2.log" && /bin/ls "$SETTINGS".backup-* && grep -q "git log" "$SETTINGS".backup-*'
check "upgrade: your own rules and every other setting are untouched" 'allowed "Bash(npm test *)" && jq -e ".model == \"keep-me\" and .permissions.deny == [\"Bash(rm -rf *)\"]" "$SETTINGS"'
# shellcheck disable=SC2086
"$REPO/install.sh" $FLAGS >"$WORK/install-3.log" 2>&1
check "upgrade: a second run changes nothing" 'grep -q "rules already present" "$WORK/install-3.log"'
# t148: nothing already on the machine is taken away on upgrade
jq '.permissions.allow += ["Bash(bd *)"]' "$SETTINGS" >"$SETTINGS.tmp" && /bin/mv -f "$SETTINGS.tmp" "$SETTINGS"
# shellcheck disable=SC2086
"$REPO/install.sh" $FLAGS >"$WORK/install-4.log" 2>&1
check "t148 upgrade: a bd rule and the hook an earlier install put there are still there, and the hook is refreshed" 'allowed "Bash(bd *)" && [ -x "$HOME/.config/wolfmux/hooks/beads-nudge" ] && cmp -s "$HOME/.config/wolfmux/hooks/beads-nudge" "$REPO/config/wolfmux/hooks/beads-nudge"'

echo "== uninstall"
check "uninstall: an option it does not know is refused (exit 64) before anything is touched" '"$REPO/uninstall.sh" --purg; [ $? -eq 64 ] && [ -x "$HOME/bin/teamctl" ] && allowed "Bash(teamctl *)"'
jq --arg unsafe "$UNSAFE" '.permissions.allow += ($unsafe | split("|"))' "$SETTINGS" >"$SETTINGS.tmp" && /bin/mv -f "$SETTINGS.tmp" "$SETTINGS"
"$REPO/uninstall.sh" >"$WORK/uninstall.log" 2>&1
check "uninstall: current and retired rules are both removed" 'none_unsafe && ! allowed "Bash(teamctl *)" && ! allowed "Bash(bd *)"'
check "uninstall: your own rules stay" 'allowed "Bash(npm test *)" && jq -e ".permissions.deny == [\"Bash(rm -rf *)\"]" "$SETTINGS"'

echo "== uninstall --purge"
/bin/mkdir -p "$HOME/.wolfmux/worktrees/shop-abc123/teams/review/backend-20260920-101010" "$HOME/.wolfmux/state/shop-abc123"
"$REPO/uninstall.sh" --purge >"$WORK/uninstall-purge-1.log" 2>&1
check "uninstall --purge: a worktree of a named team keeps ~/.wolfmux, and says so" '[ -d "$HOME/.wolfmux/worktrees/shop-abc123/teams/review/backend-20260920-101010" ] && grep -q "KEPT" "$WORK/uninstall-purge-1.log"'
/bin/rmdir "$HOME/.wolfmux/worktrees/shop-abc123/teams/review/backend-20260920-101010" "$HOME/.wolfmux/worktrees/shop-abc123/teams/review"
"$REPO/uninstall.sh" --purge >"$WORK/uninstall-purge-2.log" 2>&1
check "uninstall --purge: the empty teams/ folder a named team leaves behind is not a worktree" '[ ! -e "$HOME/.wolfmux" ]'
/bin/mkdir -p "$HOME/.wolfmux/state/shop-abc123" # state, but no worktrees/ folder at all
"$REPO/uninstall.sh" --purge >"$WORK/uninstall-purge-3.log" 2>&1
PURGE_STATUS=$?
check "uninstall --purge: without a worktrees/ folder it still finishes, and removes ~/.wolfmux" '[ "$PURGE_STATUS" -eq 0 ] && [ ! -e "$HOME/.wolfmux" ] && grep -q "removed: ~/.wolfmux" "$WORK/uninstall-purge-3.log"'

echo "== t148: Codex rules"
/bin/mkdir -p "$HOME/.codex"
"$REPO/install.sh" --no-path --no-notifier-app --no-claude-permissions --no-claude-commands >"$WORK/install-codex-1.log" 2>&1
check "t148 codex: a default install writes the teamctl rules and no bd rule" '[ -f "$HOME/.codex/rules/wolfmux.rules" ] && grep -q teamctl "$HOME/.codex/rules/wolfmux.rules" && ! grep -q "\"bd\"" "$HOME/.codex/rules/wolfmux.rules"'
out="$(REPO="$REPO" beads_extras)"
check "t148 codex: a project set to Beads adds the bd rule in its own file" 'grep -q "\"bd\"" "$HOME/.codex/rules/wolfmux-beads.rules" && ! grep -q "\"bd\"" "$HOME/.codex/rules/wolfmux.rules"'
/bin/rm -f "$HOME/.codex/rules/wolfmux-beads.rules"
sed "s|__HOME__|$HOME|g" "$REPO/codex/wolfmux.rules.template" >"$HOME/.codex/rules/wolfmux.rules"; sed "s|__HOME__|$HOME|g" "$REPO/codex/wolfmux-beads.rules.template" >>"$HOME/.codex/rules/wolfmux.rules"
"$REPO/install.sh" --no-path --no-notifier-app --no-claude-permissions --no-claude-commands >"$WORK/install-codex-2.log" 2>&1
check "t148 codex upgrade: a rule file that already holds the bd rule keeps it" 'grep -q "\"bd\"" "$HOME/.codex/rules/wolfmux.rules"'

echo
echo "result: $passed passed, $failed failed"
[ "$failed" -eq 0 ]

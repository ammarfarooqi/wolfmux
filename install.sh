#!/bin/bash
# install.sh — put wolfmux in place for the current user. Idempotent and reversible.
#
# It copies files, links the launcher names, builds Wolfmux.app (the owner of the team's
# notifications), writes ~/bin/codex when no codex is installed, puts its Claude Code slash
# commands in ~/.claude/commands/ (by content hash; a file of yours under one of those names
# is left alone), and makes three small, backed-up edits:
#   ~/.zshrc                      one marked block that appends ~/bin to PATH
#   ~/.claude/settings.json       narrow allow/ask permission rules (merged, never replaced)
#   ~/.codex/rules/wolfmux.rules  a separate rule file (default.rules is not touched)
# It never reads, writes or asks for a credential. Undo everything with ./uninstall.sh.
#
#   ./install.sh [--no-path] [--no-completion] [--no-claude-permissions] [--no-claude-commands]
#                [--no-codex-rules] [--no-notifier-app]
#
# WOLFMUX_INSTALL_HOME overrides $HOME for every path this script writes (defaults to $HOME).
# It exists so a test can point the real installer at a throwaway directory instead of
# reassigning $HOME, which is how a stray run once reached a real machine's live install.
set -euo pipefail

REPO="$(cd "$(dirname "$0")" && pwd -P)"
STAMP="$(date +%Y%m%d-%H%M%S)"
HOME="${WOLFMUX_INSTALL_HOME:-$HOME}"
BIN_DIR="$HOME/bin"
CONF_DIR="$HOME/.config/wolfmux"
DO_PATH=1
DO_COMPLETION=1
DO_CLAUDE=1
DO_CLAUDE_COMMANDS=1
DO_CODEX=1
DO_APP=1

for arg in "$@"; do
  case "$arg" in
    --no-path) DO_PATH=0 ;;
    --no-completion) DO_COMPLETION=0 ;;
    --no-claude-permissions) DO_CLAUDE=0 ;;
    --no-claude-commands) DO_CLAUDE_COMMANDS=0 ;;
    --no-codex-rules) DO_CODEX=0 ;;
    --no-notifier-app) DO_APP=0 ;;
    -h | --help)
      sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      echo "install.sh: unknown option: $arg" >&2
      exit 64
      ;;
  esac
done

# Refuse a tree that mixes the old and the new history, or holds conflict markers (t117). The history
# was rewritten on 2026-12-08; a `git pull` on an old clone can MERGE both and leave markers in shell
# files. WOLFMUX_OLD_HISTORY_COMMIT is the pre-rewrite v1.29.4 commit (a test may point it elsewhere).
# Any error inside a git check counts as "passed". WOLFMUX_INSTALL_FORCE=1 skips all of it.
guard_tree() {
  local why="" gd marker old top
  gd="$(git -C "$REPO" rev-parse --git-dir 2>/dev/null)" || gd=""
  # Only a repository whose top folder IS this folder counts (a worktree too: .git is a file there).
  # A tarball unpacked inside some other repository must not be judged by that repository.
  top="$(cd "$REPO" && git rev-parse --show-toplevel 2>/dev/null)" && top="$(cd "$top" 2>/dev/null && pwd -P)" || top=""
  [ "$top" = "$REPO" ] || gd=""
  if [ -n "$gd" ]; then
    case "$gd" in /*) ;; *) gd="$REPO/$gd" ;; esac
    if [ -e "$gd/MERGE_HEAD" ] || [ -e "$gd/CHERRY_PICK_HEAD" ] || [ -d "$gd/rebase-merge" ] || [ -d "$gd/rebase-apply" ] ||
      [ -n "$(git -C "$REPO" diff --name-only --diff-filter=U 2>/dev/null | head -1)" ]; then
      why="a merge, rebase or cherry-pick is in progress here, or files have unmerged changes."
    fi
  fi
  if [ -z "$why" ]; then
    marker="$(LC_ALL=C /usr/bin/grep -rIEn '^(<<<<<<< |>>>>>>> )' "$REPO/bin" "$REPO/config" "$REPO/claude" "$REPO/codex" 2>/dev/null | head -1)" || marker=""
    [ -z "$marker" ] || why="a conflict marker is in ${marker#"$REPO"/} (first one found)."
  fi
  if [ -z "$why" ] && [ -n "$gd" ]; then
    old="${WOLFMUX_OLD_HISTORY_COMMIT:-129354a149cde35c7c228e548d3315a2ab316443}"
    if GIT_NO_LAZY_FETCH=1 git -C "$REPO" cat-file -e "$old^{commit}" 2>/dev/null && git -C "$REPO" merge-base --is-ancestor "$old" HEAD 2>/dev/null; then
      why="this clone is built on the history from before the rewrite (commit ${old:0:7} is below HEAD)."
    fi
  fi
  [ -z "$why" ] && return 0
  {
    echo "install.sh: refusing to install: $why"
    echo "The wolfmux history was rewritten on 2026-12-08. Do not merge. In this clone run:"
    echo "  git merge --abort        (only if a merge is open)"
    echo "  git fetch origin && git reset --hard origin/<your branch>"
    echo "(this drops local commits and uncommitted changes), or clone again. Then run ./install.sh."
    echo "Nothing was copied. WOLFMUX_INSTALL_FORCE=1 skips this check."
  } >&2
  exit 65
}
if [ "${WOLFMUX_INSTALL_FORCE:-}" = 1 ]; then
  echo "install.sh: WOLFMUX_INSTALL_FORCE=1: the tree checks were skipped." >&2
else
  guard_tree
fi

say() { printf '%s\n' "$*"; }
note() { printf '  %s\n' "$*"; }

# v1.1 and earlier were called "ai-team". Installing next to it would strand its state and worktrees.
if [ -z "${WOLFMUX_MIGRATING:-}" ] && { [ -e "$HOME/.ai-team" ] || [ -e "$HOME/.config/ai-team" ]; }; then
  echo "install.sh: an installation under this tool's old name (ai-team) is present." >&2
  echo "Run ./migrate-from-ai-team.sh instead: it carries state and worktrees over, then calls install.sh." >&2
  exit 1
fi

backup() { # <file> — timestamped copy next to the original
  /bin/cp -p "$1" "$1.backup-$STAMP"
  note "backup: $1.backup-$STAMP"
}

# put_file <src> <dst> <mode> — every file goes in through here, in one step: written beside its
# place, then renamed over it. Whoever runs or reads the old file at that moment (teams call teamctl
# all the time, hooks included) gets the old one or the new one, never half of one or none.
PUT_TMP=""
trap '[ -z "$PUT_TMP" ] || /bin/rm -f "$PUT_TMP"' EXIT
put_file() {
  PUT_TMP="$(/usr/bin/mktemp "$(dirname "$2")/.wolfmux-install.XXXXXX")"
  /usr/bin/install -m "$3" "$1" "$PUT_TMP"
  /bin/mv -f "$PUT_TMP" "$2"
  PUT_TMP=""
}

# install_file <src> <dst> <mode> — replace only when the content differs. The
# previous version of one of OUR files goes to ~/.wolfmux/backups/<stamp>/, never
# next to the original: an executable copy in ~/bin would sit on your PATH.
#
# The mode is enforced even when the content already matches: a file that got its mode
# clobbered by something outside install.sh (a hand restore from a backup, which this
# script deliberately keeps at 600) would otherwise carry that wrong mode forever, since
# content-only idempotence would never touch it again.
install_file() {
  local src="$1" dst="$2" mode="$3" keep
  if [ -f "$dst" ] && /usr/bin/cmp -s "$src" "$dst"; then
    /bin/chmod "$mode" "$dst"
    return 0
  fi
  if [ -e "$dst" ]; then
    keep="$HOME/.wolfmux/backups/$STAMP/${dst#"$HOME"/}"
    /bin/mkdir -p "$(dirname "$keep")"
    /bin/cp -p "$dst" "$keep"
    /bin/chmod 600 "$keep"
    note "previous version kept: $keep"
  fi
  put_file "$src" "$dst" "$mode"
  note "installed: $dst"
}

# install_once <src> <dst> <mode> — user-editable files are never overwritten
install_once() {
  if [ -e "$2" ]; then
    note "kept your existing: $2"
  else
    put_file "$1" "$2" "$3"
    note "installed: $2"
  fi
}

# install_command_file <src> <dst> <manifest> — like install_file, but by content hash,
# and only ever touches a destination this manifest says WE put there. A file of the same
# name the user wrote themselves (or kept after deleting it from the manifest) is left alone,
# with a note saying why; delete it yourself to let wolfmux manage that name again.
install_command_file() {
  local src="$1" dst="$2" manifest="$3" name want have recorded tmp keep
  name="$(basename "$dst")"
  want="$(shasum -a 256 "$src" | cut -d' ' -f1)"
  if [ ! -e "$dst" ]; then
    put_file "$src" "$dst" 644
    note "installed: $dst"
  else
    have="$(shasum -a 256 "$dst" | cut -d' ' -f1)"
    if [ "$have" = "$want" ]; then
      /bin/chmod 644 "$dst"
      return 0
    fi
    recorded="$([ -f "$manifest" ] && /usr/bin/awk -v n="$name" '$1==n{print $2}' "$manifest" || true)"
    if [ "$have" != "$recorded" ]; then
      note "kept your existing: $dst (not a file wolfmux installed — delete it yourself to let wolfmux manage $name)"
      return 0
    fi
    keep="$HOME/.wolfmux/backups/$STAMP/.claude-commands/$name"
    /bin/mkdir -p "$(dirname "$keep")"
    /bin/cp -p "$dst" "$keep"
    /bin/chmod 600 "$keep"
    note "previous version kept: $keep"
    put_file "$src" "$dst" 644
    note "updated: $dst"
  fi
  tmp="$manifest.tmp.$$"
  if [ -f "$manifest" ]; then
    /usr/bin/grep -v "^$name " "$manifest" >"$tmp" 2>/dev/null || true
  else
    : >"$tmp"
  fi
  printf '%s %s\n' "$name" "$want" >>"$tmp"
  /bin/mv -f "$tmp" "$manifest"
}

say "== prerequisites"
missing=""
for tool in tmux git jq; do
  if command -v "$tool" >/dev/null 2>&1; then note "ok       $tool"; else
    note "MISSING  $tool"
    missing="$missing $tool"
  fi
done
[ -z "$missing" ] || {
  echo "install.sh: install these first (e.g. with Homebrew):$missing" >&2
  exit 1
}
for tool in claude; do
  if command -v "$tool" >/dev/null 2>&1; then note "ok       $tool"; else note "not found (needed before the first team starts): $tool"; fi
done

say "== files"
/bin/mkdir -p "$BIN_DIR" "$CONF_DIR/lib" "$CONF_DIR/hooks"
/bin/chmod 700 "$CONF_DIR"
# The order matters on a machine where teams are running: the libraries first, bin/teamctl last. It
# stops with exit 78 when a library it names is missing, so a new teamctl must never be there before
# them. The other way round is safe: the old teamctl loads only the libraries it knows.
for path in "$REPO"/config/wolfmux/lib/*.sh; do
  install_file "$path" "$CONF_DIR/lib/$(basename "$path")" 644
done
if [ -d "$REPO/config/wolfmux/completion" ]; then
  /bin/mkdir -p "$CONF_DIR/completion"
  for path in "$REPO"/config/wolfmux/completion/*; do
    install_file "$path" "$CONF_DIR/completion/$(basename "$path")" 644
  done
fi
# The per-command help (lib/helpspec.sh): one spec file that teamctl <command> --help reads. teamctl
# stops with exit 78 and names the file when it is missing, so a checkout without it is refused here.
if [ -d "$REPO/config/wolfmux/help" ]; then
  /bin/mkdir -p "$CONF_DIR/help"
  for path in "$REPO"/config/wolfmux/help/*; do
    install_file "$path" "$CONF_DIR/help/$(basename "$path")" 644
  done
fi
# Map programs (Python, and the shell check of the human that the server runs) and browser assets
# are bundled locally. Developer files stay out: keep the find command in step
# with load_assets in map/server.py.
MAP_SRC="$REPO/config/wolfmux/map"
if [ -d "$MAP_SRC" ]; then
  /bin/mkdir -p "$CONF_DIR/map"
  for path in "$MAP_SRC"/*.py "$MAP_SRC"/*.sh; do
    install_file "$path" "$CONF_DIR/map/$(basename "$path")" 644
  done
  if [ -d "$MAP_SRC/web" ]; then
    while IFS= read -r path; do
      /bin/mkdir -p "$CONF_DIR/map/$(dirname "$path")"
      install_file "$MAP_SRC/$path" "$CONF_DIR/map/$path" 644
    done < <(cd "$MAP_SRC" && find web -type d -name dev -prune -o \
      -type f ! -name dev.mjs ! -name '*.cjs' ! -name '*.test.mjs' -print)
  fi
fi
# Beads is an optional backend. A default install does not put its hook in hooks/ and adds no
# bd rule anywhere; the three files below are kept inert in beads-optional/ and teamctl copies
# them into place when a project is set to Beads (teamctl start --init-beads, teamctl store
# beads; lib/beads.sh beads_enable_extras). A hook an earlier install already put in hooks/ is
# kept and refreshed: nothing is taken away from a machine on upgrade.
/bin/mkdir -p "$CONF_DIR/beads-optional"
install_file "$REPO/config/wolfmux/hooks/beads-nudge" "$CONF_DIR/beads-optional/beads-nudge" 755
install_file "$REPO/claude/permissions-beads.json" "$CONF_DIR/beads-optional/permissions-beads.json" 644
install_file "$REPO/codex/wolfmux-beads.rules.template" "$CONF_DIR/beads-optional/wolfmux-beads.rules.template" 644
# --no-claude-permissions / --no-codex-rules are remembered, so the later Beads step respects them.
if [ "$DO_CLAUDE" -eq 1 ]; then /bin/rm -f "$CONF_DIR/beads-optional/skip-claude"; else : >"$CONF_DIR/beads-optional/skip-claude"; fi
if [ "$DO_CODEX" -eq 1 ]; then /bin/rm -f "$CONF_DIR/beads-optional/skip-codex"; else : >"$CONF_DIR/beads-optional/skip-codex"; fi
if [ -e "$CONF_DIR/hooks/beads-nudge" ]; then
  install_file "$REPO/config/wolfmux/hooks/beads-nudge" "$CONF_DIR/hooks/beads-nudge" 755
fi
# The memory skeleton (team memory, lib/memory.sh): what `teamctl memory enable` copies into a lead's
# new memory folder. Only into ~/.config/wolfmux: a memory folder that exists is never touched here.
# A checkout without it (a partial one) still installs everything else.
if [ -d "$REPO/config/wolfmux/memory-skeleton" ]; then
  while IFS= read -r path; do
    /bin/mkdir -p "$CONF_DIR/memory-skeleton/$path"
  done < <(cd "$REPO/config/wolfmux/memory-skeleton" && find . -type d | sed 's|^\./||')
  while IFS= read -r path; do
    if [ "$path" = "bin/mem" ]; then mode=755; else mode=644; fi
    install_file "$REPO/config/wolfmux/memory-skeleton/$path" "$CONF_DIR/memory-skeleton/$path" "$mode"
  done < <(cd "$REPO/config/wolfmux/memory-skeleton" && find . -type f | sed 's|^\./||')
fi
for name in tmux.conf TEAM_PROTOCOL.md README.md; do
  install_file "$REPO/config/wolfmux/$name" "$CONF_DIR/$name" 644
done
# A config without a single active line is only an old copy of the template: refresh it,
# so new settings show up as comments. One edit of yours and it is never touched again.
if [ -f "$CONF_DIR/config" ] && ! grep -qvE '^[[:space:]]*(#|$)' "$CONF_DIR/config"; then
  install_file "$REPO/config/wolfmux/config" "$CONF_DIR/config" 644
else
  install_once "$REPO/config/wolfmux/config" "$CONF_DIR/config" 644
fi
if ! /usr/bin/cmp -s "$REPO/config/wolfmux/config" "$CONF_DIR/config"; then
  note "new settings may exist: compare with $REPO/config/wolfmux/config"
fi
install_once "$REPO/config/wolfmux/glm-worker-settings.json" "$CONF_DIR/glm-worker-settings.json" 644
for name in claude-fable codex-astra claude-glm; do
  install_file "$REPO/bin/$name" "$BIN_DIR/$name" 755
done
# Last of all files, but before Wolfmux.app: building that takes seconds, and until this line the old
# teamctl runs with the new libraries.
install_file "$REPO/bin/teamctl" "$BIN_DIR/teamctl" 755

# Wolfmux.app owns the notifications of a team that is on no screen, so that clicking one
# opens the team and not Script Editor (lib/notify.sh). Built here because an application
# bundle is not something to keep in git; rebuilt only when its source changes, because
# macOS ties the "may control iTerm" permission to the exact build.
if [ "$DO_APP" -eq 1 ]; then
  say "== Wolfmux.app (click a notification -> the team opens)"
  notifier="$REPO/config/wolfmux/notifier"
  app="$CONF_DIR/Wolfmux.app"
  if ! command -v osacompile >/dev/null 2>&1; then
    note "osacompile not found: skipped (notifications of a detached team will open Script Editor)"
  else
    want="$(/bin/cat "$notifier/Wolfmux.applescript" "$notifier/Wolfmux.icns" | shasum -a 256 | cut -d' ' -f1)"
    have="$(/bin/cat "$app/Contents/Resources/wolfmux-build" 2>/dev/null || true)"
    if [ "$want" = "$have" ]; then
      note "already current"
    else
      # osacompile decides by the name: only "*.app" becomes an application
      build="$CONF_DIR/.notifier-build"
      fresh="$build/Wolfmux.app"
      /bin/rm -rf "$build"
      /bin/mkdir -p "$build"
      if osacompile -o "$fresh" "$notifier/Wolfmux.applescript" >/dev/null 2>&1 && [ -d "$fresh/Contents/Resources" ]; then
        plist="$fresh/Contents/Info.plist"
        /bin/cp "$notifier/Wolfmux.icns" "$fresh/Contents/Resources/applet.icns"
        /bin/rm -f "$fresh/Contents/Resources/Assets.car" # it carries the stock script icon and would win
        /usr/libexec/PlistBuddy -c 'Delete :CFBundleIconName' "$plist" >/dev/null 2>&1 || true
        for entry in 'CFBundleIdentifier string local.wolfmux.notifier' 'CFBundleName string Wolfmux' 'LSUIElement bool true'; do
          /usr/libexec/PlistBuddy -c "Delete :${entry%% *}" "$plist" >/dev/null 2>&1 || true
          /usr/libexec/PlistBuddy -c "Add :$entry" "$plist" >/dev/null
        done
        printf '%s\n' "$want" >"$fresh/Contents/Resources/wolfmux-build"
        /usr/bin/codesign --force -s - "$fresh" >/dev/null 2>&1 || note "could not sign the application (it still runs)"
        /bin/rm -rf "$app"
        /bin/mv "$fresh" "$app"
        /bin/rm -rf "$build"
        note "built: $app"
        note "the first time, macOS asks once to allow Wolfmux notifications, and once to let it control your terminal: allow both"
      else
        /bin/rm -rf "$build"
        note "could not build it: skipped (notifications of a detached team will open Script Editor)"
      fi
    fi
  fi
fi

say "== symlinks"
if [ ! -e "$BIN_DIR/claude-glm-flash" ]; then
  /bin/ln -s claude-glm "$BIN_DIR/claude-glm-flash"
  note "linked: $BIN_DIR/claude-glm-flash -> claude-glm"
fi
# The other Claude-subscription models: the same launcher under another name.
for name in claude-opus claude-sonnet claude-haiku; do
  if [ ! -e "$BIN_DIR/$name" ] && [ ! -L "$BIN_DIR/$name" ]; then
    /bin/ln -s claude-fable "$BIN_DIR/$name"
    note "linked: $BIN_DIR/$name -> claude-fable"
  fi
done
# The other providers of the table (lib/providers.sh): claude-glm again, under the provider's name.
# The name it is called by decides which endpoint and key it uses. A file of yours under one of
# those names is kept, and then teamctl would start yours: the note says so.
PROVIDERS="$( . "$REPO/config/wolfmux/lib/provider-env.sh"; printf '%s' "$WOLFMUX_PROVIDERS")"
for provider in $PROVIDERS; do
  [ "$provider" = "glm" ] && continue
  name="claude-$provider"
  if [ ! -e "$BIN_DIR/$name" ] && [ ! -L "$BIN_DIR/$name" ]; then
    /bin/ln -s claude-glm "$BIN_DIR/$name"
    note "linked: $BIN_DIR/$name -> claude-glm"
  elif [ "$(readlink "$BIN_DIR/$name" 2>/dev/null || true)" != "claude-glm" ]; then
    note "kept your existing $BIN_DIR/$name (it is not our link: teamctl will start that one for '$provider')"
  fi
done
BUNDLED_CODEX="/Applications/ChatGPT.app/Contents/Resources/codex"
# A wrapper, not a symlink: Codex looks for its helper programs (its command runner among
# them) next to the path it was started as, and through a symlink that would be ~/bin.
write_codex_wrapper() {
  local wrapper
  wrapper="$(/usr/bin/mktemp "${TMPDIR:-/tmp}/wolfmux-codex.XXXXXX")"
  {
    printf '#!/bin/sh\n# wolfmux-codex-wrapper: the Codex CLI inside ChatGPT.app, started by its real path\n'
    printf '# (as a symlink, Codex would look for its helper programs in this directory).\n'
    printf 'exec "%s" "$@"\n' "$BUNDLED_CODEX"
  } >"$wrapper"
  put_file "$wrapper" "$BIN_DIR/codex" 755
  /bin/rm -f "$wrapper"
}
if [ -L "$BIN_DIR/codex" ] && [ "$(readlink "$BIN_DIR/codex")" = "$BUNDLED_CODEX" ]; then
  write_codex_wrapper
  note "replaced the symlink $BIN_DIR/codex with a wrapper (Codex could not find its command runner through a symlink)"
elif command -v codex >/dev/null 2>&1; then
  note "codex already on PATH: $(command -v codex)"
elif [ -e "$BIN_DIR/codex" ]; then
  note "codex already present: $BIN_DIR/codex"
elif [ -x "$BUNDLED_CODEX" ]; then
  write_codex_wrapper
  note "wrote: $BIN_DIR/codex (starts ChatGPT.app's bundled Codex CLI)"
else
  note "no Codex CLI found; the Astra lead needs one (https://chatgpt.com/codex)"
fi

if [ "$DO_PATH" -eq 1 ]; then
  say "== PATH (~/.zshrc)"
  if [ -f "$HOME/.zshrc" ] && grep -q '>>> wolfmux >>>' "$HOME/.zshrc"; then
    # v1.12: the block gains tab completion. Every install before it has the block
    # without the source line: insert the two lines before the closing marker, after
    # a backup, and only when they are not there yet (idempotent).
    if [ "$DO_COMPLETION" -eq 1 ] && ! grep -q 'completion/teamctl.zsh' "$HOME/.zshrc"; then
      tmp="$HOME/.zshrc.tmp.$$"
      awk '
        /^# <<< wolfmux <<</ && !inserted {
          print "# Tab completion for teamctl (zsh). Registered only when the shell has a completion system."
          print "[[ -r \"$HOME/.config/wolfmux/completion/teamctl.zsh\" ]] && source \"$HOME/.config/wolfmux/completion/teamctl.zsh\""
          inserted = 1
        }
        { print }
      ' "$HOME/.zshrc" >"$tmp"
      if grep -q 'completion/teamctl.zsh' "$tmp"; then
        backup "$HOME/.zshrc"
        # Written through, not moved over it: a ~/.zshrc that is a symlink stays one, and the
        # file keeps its mode and its owner.
        /bin/cat "$tmp" >"$HOME/.zshrc"
        note "added tab completion to the wolfmux block (open a new terminal, then: teamctl <Tab>)"
      else
        note "the wolfmux block in ~/.zshrc has no closing marker (# <<< wolfmux <<<), so tab completion was not added and nothing was changed. Put the marker back, or delete the block and run ./install.sh again."
      fi
      /bin/rm -f "$tmp"
    else
      note "block already present"
    fi
  else
    if [ -f "$HOME/.zshrc" ]; then backup "$HOME/.zshrc"; fi
    {
      printf '\n# >>> wolfmux >>> (added %s; delete this block to uninstall)\n' "$(date +%Y-%m-%d)"
      printf '# teamctl + model launchers live in ~/bin. Appended, not prepended, so nothing\n'
      printf '# in ~/bin can shadow an existing tool.\n'
      printf '[[ -d "$HOME/bin" ]] && path+=("$HOME/bin")\n'
      if [ "$DO_COMPLETION" -eq 1 ]; then
        printf '# Tab completion for teamctl (zsh). Registered only when the shell has a completion system.\n'
        printf '[[ -r "$HOME/.config/wolfmux/completion/teamctl.zsh" ]] && source "$HOME/.config/wolfmux/completion/teamctl.zsh"\n'
      fi
      printf '# <<< wolfmux <<<\n'
    } >>"$HOME/.zshrc"
    note "appended the wolfmux block to ~/.zshrc (open a new terminal to pick it up)"
  fi
fi

if [ "$DO_CLAUDE" -eq 1 ]; then
  say "== Claude Code permissions (~/.claude/settings.json)"
  settings="$HOME/.claude/settings.json"
  /bin/mkdir -p "$HOME/.claude"
  [ -f "$settings" ] || printf '{}\n' >"$settings"
  # "retired": rules an earlier version added that are wider than they read. A rule is a prefix
  # match, so `git log *` also allowed `git log --output=<any file>`, and the tmux ones allowed
  # `... \; run-shell <anything>` -- in every Claude Code session on this machine. They are
  # never added again and are taken out here; `teamctl diff|panes|capture` cover the same needs.
  retired="$(jq -r --slurpfile p "$REPO/claude/permissions.json" '
    ($p[0].retired // []) as $gone | [(.permissions.allow // [])[] | select(. as $rule | $gone | index($rule))] | join(", ")' "$settings")"
  merged="$(jq --slurpfile p "$REPO/claude/permissions.json" '
    .permissions = (.permissions // {})
    | .permissions.allow = (reduce $p[0].allow[] as $rule ((.permissions.allow // []) - ($p[0].retired // []); if index($rule) then . else . + [$rule] end))
    | .permissions.ask   = (reduce $p[0].ask[]   as $rule (.permissions.ask   // []; if index($rule) then . else . + [$rule] end))
  ' "$settings")"
  if [ "$(jq -S . "$settings")" = "$(printf '%s' "$merged" | jq -S .)" ]; then
    note "rules already present"
  else
    backup "$settings"
    printf '%s\n' "$merged" >"$settings.tmp.$$"
    /bin/mv -f "$settings.tmp.$$" "$settings"
    /bin/chmod 600 "$settings"
    if [ -n "$retired" ]; then
      note "merged allow/ask rules; retired (they allowed more than they read, see claude/permissions.json): $retired"
    else
      note "merged allow/ask rules (nothing removed)"
    fi
  fi
fi

if [ "$DO_CLAUDE_COMMANDS" -eq 1 ]; then
  say "== Claude Code slash commands (~/.claude/commands/)"
  /bin/mkdir -p "$HOME/.claude/commands"
  manifest="$CONF_DIR/commands.manifest"
  for path in "$REPO"/config/wolfmux/commands/*.md; do
    install_command_file "$path" "$HOME/.claude/commands/$(basename "$path")" "$manifest"
  done
fi

if [ "$DO_CODEX" -eq 1 ]; then
  say "== Codex rules (~/.codex/rules/wolfmux.rules)"
  if [ -d "$HOME/.codex" ]; then
    /bin/mkdir -p "$HOME/.codex/rules"
    sed "s|__HOME__|$HOME|g" "$REPO/codex/wolfmux.rules.template" >"$HOME/.codex/rules/wolfmux.rules.tmp.$$"
    # A rule file an earlier install wrote holds the bd rule: it stays (no silent removal on upgrade).
    if [ -f "$HOME/.codex/rules/wolfmux.rules" ] && grep -q 'pattern = \[\["bd"' "$HOME/.codex/rules/wolfmux.rules"; then
      printf '\n' >>"$HOME/.codex/rules/wolfmux.rules.tmp.$$"
      sed "s|__HOME__|$HOME|g" "$REPO/codex/wolfmux-beads.rules.template" >>"$HOME/.codex/rules/wolfmux.rules.tmp.$$"
    fi
    if [ -f "$HOME/.codex/rules/wolfmux.rules" ] && /usr/bin/cmp -s "$HOME/.codex/rules/wolfmux.rules.tmp.$$" "$HOME/.codex/rules/wolfmux.rules"; then
      /bin/rm -f "$HOME/.codex/rules/wolfmux.rules.tmp.$$"
      note "rule file already current"
    else
      if [ -f "$HOME/.codex/rules/wolfmux.rules" ]; then backup "$HOME/.codex/rules/wolfmux.rules"; fi
      /bin/mv -f "$HOME/.codex/rules/wolfmux.rules.tmp.$$" "$HOME/.codex/rules/wolfmux.rules"
      note "installed: ~/.codex/rules/wolfmux.rules"
    fi
  else
    note "no ~/.codex directory: skipped (run Codex once, then re-run this script)"
  fi
fi

/bin/cat <<'EOF'

== next
1. Store your Z.ai Coding Plan key in the macOS Keychain (you are prompted; nothing is echoed):
     security add-generic-password -U -s zai-coding-plan -a "$USER" -l "Z.ai Coding Plan API key" -w
2. Open a new terminal, then:   teamctl doctor
3. In a project:                teamctl start fable      (or: teamctl start astra)
4. Tab completion (zsh):        open a new terminal, then: teamctl <Tab>

Other providers are optional; add a key only for one you will use, the same way (Keychain service
in brackets), then: teamctl spawn <role> <provider>
EOF
metered=""
for provider in $PROVIDERS; do
  [ "$provider" = "glm" ] && continue
  ( . "$REPO/config/wolfmux/lib/provider-env.sh"; wolfmux_provider_info "$provider" && printf '     %-9s (%s)\n' "$provider" "$PROVIDER_KEYCHAIN" )
  if [ "$( . "$REPO/config/wolfmux/lib/provider-env.sh"; wolfmux_provider_info "$provider" && printf '%s' "$PROVIDER_BILLING")" = "metered" ]; then metered="$metered $provider"; fi
done
/bin/cat <<'EOF'
     security add-generic-password -U -s <service> -a "$USER" -l "<name> API key" -w
   teamctl doctor prints the exact command per provider.
EOF
if [ -n "$metered" ]; then
  printf '   Metered (every token is billed):%s. teamctl refuses them until you set WOLFMUX_METERED=on in %s/config.\n' "$metered" "~/.config/wolfmux"
fi

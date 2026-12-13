#!/bin/bash
# beads.sh — the thin seam between teamctl and Beads (bd).
#
# Beads owns tasks and messages. Restore writes a message to each restored lead; other
# lifecycle commands leave messages to the caller. The glue here is (1) making
# sure a Beads workspace exists before a team starts and (2) two tiny event hooks that turn
# "a bead needs <role>" into a tmux pane notification through `teamctl nudge`.
#
# Two places READ Beads, and neither is this file: lib/reclaim.sh asks which tasks are closed
# (`bd query`, once per team per run) before it takes a finished lane off the books, and
# `teamctl doctor` times one `bd --readonly count` (lib/doctor.sh). Before v1.17.0 nothing in
# teamctl read a bead at all. Nothing that runs per notice or per status-bar redraw calls bd:
# tests/beads-hotpath.sh holds that.

WOLFMUX_HOOK_MARKER="wolfmux-hook v1"
WOLFMUX_LEGACY_HOOK_MARKER="ai-team-hook" # written before the rename; safe to replace
WOLFMUX_BEADS_HOOKS="on_create on_update on_close"

# The least intrusive documented init: no git commit, no tracked files (uses
# .git/info/exclude), no git hooks, no AGENTS.md / Claude / Codex file changes.
WOLFMUX_BD_INIT_ARGS="init --stealth --skip-hooks --skip-agents --non-interactive"

# beads_prefix — an issue prefix Beads accepts (letters, digits, hyphens, starting
# with a letter), derived from the directory name. bd's own default is the raw
# directory name, which it rejects for names such as "My Project" or "2024-app".
beads_prefix() {
  local name
  name="$(sanitize_name "$(basename "$ROOT")" | tr '[:upper:]' '[:lower:]' | tr '_' '-' | cut -c1-24)"
  name="${name%-}"
  case "$name" in
    [${_WM_LOWER}]*) ;;
    *) name="p-$name" ;;
  esac
  printf '%s\n' "${name%-}"
}

# beads_dir — path of the workspace that bd resolves from $ROOT, or empty
beads_dir() {
  [ -n "$BD_BIN" ] || return 1
  (cd "$ROOT" && "$BD_BIN" where 2>/dev/null | head -1) | grep -E '^/' || return 1
}

# beads_enable_extras — what a default install leaves out, put in place for a project that uses
# Beads (t148): the pane-notification hook, and the bd permission rule for Claude Code and Codex.
# The sources are the inert files install.sh keeps in ~/.config/wolfmux/beads-optional/. Only adds,
# never removes; each step is skipped when it is already done, when its source is missing, or when
# install was told not to touch that tool's rules (--no-claude-permissions, --no-codex-rules).
# A failure here never stops a start. Called by teamctl start (Beads) and teamctl store beads.
beads_enable_extras() {
  local opt="$WOLFMUX_HOME/beads-optional" hook="$WOLFMUX_HOME/hooks/beads-nudge" settings="$HOME/.claude/settings.json" merged rules mode target link tmp
  if [ -r "$opt/beads-nudge" ]; then
    if [ ! -e "$hook" ]; then
      /bin/mkdir -p "$WOLFMUX_HOME/hooks" && /bin/cp "$opt/beads-nudge" "$hook" && /bin/chmod 755 "$hook" \
        && info "Beads: pane-notification hook installed ($(short_path "$hook"))" || true
    elif ! /usr/bin/cmp -s "$opt/beads-nudge" "$hook" 2>/dev/null; then
      info "Beads: $(short_path "$hook") exists and differs from the one wolfmux ships; left untouched (add-only)"
    fi
  fi
  if [ -r "$opt/permissions-beads.json" ] && [ ! -e "$opt/skip-claude" ] && [ -f "$settings" ] && [ -n "${JQ_BIN:-}" ]; then
    merged="$("$JQ_BIN" --slurpfile p "$opt/permissions-beads.json" '
      .permissions = (.permissions // {})
      | .permissions.allow = (reduce $p[0].allow[] as $rule ((.permissions.allow // []); if index($rule) then . else . + [$rule] end))' "$settings" 2>/dev/null || true)"
    if [ -n "$merged" ] && [ "$("$JQ_BIN" -S . "$settings" 2>/dev/null)" != "$(printf '%s' "$merged" | "$JQ_BIN" -S . 2>/dev/null)" ]; then
      /bin/cp "$settings" "$settings.backup-$(date +%Y%m%d-%H%M%S)" 2>/dev/null || true
      # write to the real file (a symlinked settings.json stays a symlink); the temp file is private
      # from the first byte (umask 077), and the result is 600 unless the target is already stricter
      target="$settings"
      while [ -L "$target" ]; do
        link="$(/usr/bin/readlink "$target")"
        case "$link" in /*) target="$link" ;; *) target="$(dirname "$target")/$link" ;; esac
      done
      mode="$(/usr/bin/stat -f %Lp "$target" 2>/dev/null || stat -c %a "$target" 2>/dev/null || true)"
      case "$mode" in *[!0-7]* | "") mode=600 ;; esac
      [ $((8#$mode & 8#077)) -eq 0 ] || mode=600
      tmp="$(/usr/bin/mktemp "$target.tmp.XXXXXX" 2>/dev/null || true)" # unique, created 600
      if [ -n "$tmp" ] && printf '%s\n' "$merged" >"$tmp" && /bin/chmod "$mode" "$tmp" && /bin/mv -f "$tmp" "$target"; then
        info "Beads: Claude Code rule Bash(bd *) added to ~/.claude/settings.json"
      else
        [ -z "$tmp" ] || /bin/rm -f "$tmp"
      fi
    fi
  fi
  rules="$HOME/.codex/rules"
  if [ -r "$opt/wolfmux-beads.rules.template" ] && [ ! -e "$opt/skip-codex" ] && [ -d "$rules" ] \
    && ! grep -qs 'pattern = \[\["bd"' "$rules"/wolfmux.rules "$rules"/wolfmux-beads.rules; then
    if [ -e "$rules/wolfmux-beads.rules" ]; then
      info "Beads: $(short_path "$rules/wolfmux-beads.rules") exists and has no bd rule; left untouched (add-only)"
    else
      sed "s|__HOME__|$HOME|g" "$opt/wolfmux-beads.rules.template" >"$rules/wolfmux-beads.rules" \
        && info "Beads: Codex rule for bd written to ~/.codex/rules/wolfmux-beads.rules" || true
    fi
  fi
  return 0
}

# beads_ensure <ask|yes|skip>
# skip means: do not set Beads itself up (no bd init, no bd required). A workspace that already
# exists still gets the extras and the hooks, as a project on Beads needs them.
beads_ensure() {
  local mode="$1" dir prefix
  if [ "$mode" = "skip" ]; then
    if [ -n "$BD_BIN" ] && dir="$(beads_dir)"; then
      beads_enable_extras
      beads_install_hooks "$dir"
    fi
    return 0
  fi
  [ -n "$BD_BIN" ] || die "Beads (bd) is not installed; the team uses it for tasks and messages. See: teamctl doctor"
  beads_enable_extras
  if dir="$(beads_dir)"; then
    beads_install_hooks "$dir"
    return 0
  fi
  info "Beads is not initialized in $(short_path "$ROOT")."
  info "Least intrusive setup (no commit, no tracked files, no git hooks, no AGENTS.md changes):"
  prefix="$(beads_prefix)"
  info "    cd \"$(short_path "$ROOT")\" && bd $WOLFMUX_BD_INIT_ARGS --prefix $prefix"
  if [ "$mode" = "yes" ] || confirm "Run that now?"; then
    # shellcheck disable=SC2086
    (cd "$ROOT" && "$BD_BIN" $WOLFMUX_BD_INIT_ARGS --prefix "$prefix" >&2) || die "bd init failed"
    dir="$(beads_dir)" || die "bd init finished but no workspace was found"
    beads_install_hooks "$dir"
    return 0
  fi
  die "initialize Beads first (command above, or your own 'bd init' flavour), or pass --init-beads / --skip-beads."
}

_beads_hook_body() {
  /bin/cat <<EOF
#!/bin/bash
# $WOLFMUX_HOOK_MARKER — tmux pane notifications for wolfmux (installed by teamctl; safe to delete)
hook="\${WOLFMUX_HOME:-\$HOME/.config/wolfmux}/hooks/beads-nudge"
[ -x "\$hook" ] || exit 0
exec "\$hook" "\$@"
EOF
}

# cmd_refresh_hooks — internal (`teamctl _refresh-hooks`): rewrite this project's hooks,
# e.g. after the rename, when the old ones point at a directory that no longer exists
cmd_refresh_hooks() {
  local dir
  require_tools
  load_project
  if ! dir="$(beads_dir)"; then
    # bd missing or unwilling: the default location is still ours to fix
    if [ -d "$ROOT/.beads/hooks" ]; then
      dir="$ROOT/.beads"
    else
      info "no Beads workspace in $(short_path "$ROOT"); nothing to refresh"
      return 0
    fi
  fi
  beads_install_hooks "$dir"
  say "Beads hooks: $(beads_hooks_status "$dir")  ($(short_path "$dir")/hooks)"
}

# beads_install_hooks <beads-dir> — never overwrites a hook it did not write
beads_install_hooks() {
  local dir="$1/hooks" name path
  [ -n "$1" ] || { warn "Beads hooks: no workspace directory; nothing installed"; return 1; }
  /bin/mkdir -p "$dir" || { warn "Beads hooks: cannot create $(short_path "$dir")"; return 1; }
  for name in $WOLFMUX_BEADS_HOOKS; do
    path="$dir/$name"
    if [ -e "$path" ] && ! grep -qE "$WOLFMUX_HOOK_MARKER|$WOLFMUX_LEGACY_HOOK_MARKER" "$path" 2>/dev/null; then
      warn "$(short_path "$path") exists and is not ours; left untouched. Pane notifications for '$name' are off until it calls: ~/.config/wolfmux/hooks/beads-nudge \"\$@\""
      continue
    fi
    if ! { _beads_hook_body >"$path" && /bin/chmod 755 "$path"; }; then
      warn "Beads hooks: cannot write $(short_path "$path")"
      return 1
    fi
  done
}

# beads_hooks_status <beads-dir> — installed | partial | missing
beads_hooks_status() {
  local dir="$1/hooks" name ours=0 total=0
  for name in $WOLFMUX_BEADS_HOOKS; do
    total=$((total + 1))
    grep -q "$WOLFMUX_HOOK_MARKER" "$dir/$name" 2>/dev/null && ours=$((ours + 1))
  done
  if [ "$ours" -eq "$total" ]; then
    printf 'installed\n'
  elif [ "$ours" -eq 0 ]; then
    printf 'missing\n'
  else
    printf 'partial\n'
  fi
}

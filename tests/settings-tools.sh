#!/bin/bash
# The Mac app starts the map server with a fixed PATH that has none of the user's own folders.
# Settings must still find Claude Code and Codex there, and must not run them to do so.
# A made-up home only. The PATH is read from the app's source, so the test follows the app.
set -euo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/settings-tools.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
fails=0
check() {
  if [ "$2" = "$3" ]; then printf '  pass  %s\n' "$1"; else
    printf '  FAIL  %s: got "%s", wanted "%s"\n' "$1" "$2" "$3"
    fails=$((fails + 1))
  fi
}

APP_PATH="$(sed -n 's/.*\["HOME": home, "PATH": "\([^"]*\)".*/\1/p' "$REPO/config/wolfmux/map/app/Sources/MapServerProcess.swift")"
[ -n "$APP_PATH" ] || { printf 'the PATH of the app was not found in MapServerProcess.swift\n' >&2; exit 1; }
LIB_PATH="$(sed -n 's/^WOLFMUX_FIXED_PATH="\(.*\)"$/\1/p' "$REPO/config/wolfmux/lib/common.sh")"
check "the app's PATH is the fixed one of lib/common.sh" "$APP_PATH" "$LIB_PATH"
case ":$APP_PATH:" in *"$HOME"* | *:/Users/*) user_folder=yes ;; *) user_folder=no ;; esac
check "no folder of a user is in it" "$user_folder" no

# tool <home> <folder> <name> [mode]: a made-up tool that leaves a mark when it is run
tool() {
  mkdir -p "$1/$2"
  printf '#!/bin/bash\ntouch "%s/ran"\n' "$WORK" >"$1/$2/$3"
  chmod "${4:-755}" "$1/$2/$3"
}
new_home() {
  mkdir -p "$WORK/$1/.config/wolfmux" "$WORK/$1/.wolfmux"
  cp -R "$REPO/config/wolfmux/lib" "$WORK/$1/.config/wolfmux/"
}
# row <home> <id>: value and source of one row, asked for as the app's server does
row() {
  (cd "$WORK/$1" && env -i HOME="$WORK/$1" PATH="$APP_PATH" LANG=en_US.UTF-8 WOLFMUX_DATA="$WORK/$1/.wolfmux" \
    WOLFMUX_TMUX_SOCKET="settings-tools-$$" "$REPO/bin/teamctl" setting list --json </dev/null) |
    /usr/bin/python3 -c 'import json, sys
row = next(r for r in json.load(sys.stdin)["rows"] if r["id"] == sys.argv[1])
print(row["value"], row["source"], row["default"], sep="/")' "$2"
}
found="installed/own/not found"

new_home local
tool "$WORK/local" .local/bin claude
tool "$WORK/local" .local/bin codex
check "Claude Code in ~/.local/bin" "$(row local claude)" "$found"
check "Codex in ~/.local/bin" "$(row local codex)" "$found"

new_home npm
tool "$WORK/npm" .npm-global/bin claude
tool "$WORK/npm" .nvm/versions/node/v24.1.0/bin codex
check "Claude Code in an npm folder" "$(row npm claude)" "$found"
check "Codex in an nvm folder" "$(row npm codex)" "$found"

# On a Mac that has the real tool in a system folder these rows rightly say installed.
new_home none
new_home plain
tool "$WORK/plain" .local/bin claude 644
mkdir -p "$WORK/plain/.local/bin/codex"
for id in claude codex; do
  system=no
  IFS=: read -r -a folders <<<"$APP_PATH"
  for folder in "${folders[@]}" /Applications/ChatGPT.app/Contents/Resources /Applications/Codex.app/Contents/Resources; do
    [ ! -x "$folder/$id" ] || system=yes
  done
  if [ "$system" = yes ]; then
    printf '  skip  %s is in a system folder of this Mac\n' "$id"
    continue
  fi
  check "$id nowhere" "$(row none "$id")" "not found/default/not found"
  check "$id as a file that cannot be run, or a folder" "$(row plain "$id")" "not found/default/not found"
done

# The lookup itself, with a name that no Mac has.
where() {
  env -i HOME="$WORK/where" PATH="$APP_PATH" /bin/bash -c '
    . "$1/config/wolfmux/lib/common.sh" >/dev/null 2>&1
    shift; tool_path "$@" || printf "none\n"' _ "$REPO" "$@"
}
mkdir -p "$WORK/where"
check "a made-up tool is nowhere" "$(where wm-tool)" none
for folder in .bun/bin .volta/bin .nvm/versions/node/v20.1.0/bin .npm-global/bin .claude/local bin .local/bin; do
  tool "$WORK/where" "$folder" wm-tool 644
  check "a file in ~/$folder that cannot be run" "$(where wm-tool)" none
  chmod 755 "$WORK/where/$folder/wm-tool"
  check "a tool in ~/$folder" "$(where wm-tool)" "$WORK/where/$folder/wm-tool"
  rm "$WORK/where/$folder/wm-tool"
done
tool "$WORK/where" given wm-tool
check "a tool in a file that the caller names" "$(where wm-tool "$WORK/where/given/wm-tool")" "$WORK/where/given/wm-tool"

ran=no; [ ! -e "$WORK/ran" ] || ran=yes
check "no tool was run" "$ran" no
[ "$fails" -eq 0 ] || { printf '%s failed\n' "$fails"; exit 1; }
printf 'Settings finds the tools of the user.\n'

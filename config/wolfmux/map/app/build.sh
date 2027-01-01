#!/bin/bash
# Build "Wolfmux Map.app" with the Command Line Tools and sign it ad hoc.
# It lands in build/ next to this file; nothing is installed and nothing is opened.
#   ./build.sh           the app
#   ./build.sh --check   also build/map-check, the off-screen test program
#   ./build.sh --release <folder>
#                        the app for others, in an existing folder: it starts only the installed
#                        Wolfmux and holds no server. Writes nothing into the checkout.
set -eu

here="$(cd "$(dirname "$0")" && pwd -P)"
out="$here/build"
app="$out/Wolfmux Map.app"
swift=(swiftc -swift-version 5 -O -target "$(uname -m)-apple-macos14.0")
root="$(cd "$here/../../../.." && pwd -P)"

# The app from this commit, for Macs of both kinds, signed ad hoc: <folder>/Wolfmux Map.app.
build_release() {
  local folder app version commit changes stage contents arm intel
  folder="$(cd "$1" 2>/dev/null && pwd -P)" || refuse "there is no folder $1"
  app="$folder/Wolfmux Map.app"
  if [ -e "$app" ] || [ -L "$app" ]; then refuse "$app is there already"; fi
  version="$(sed -n 's/^WOLFMUX_VERSION="\([0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\)"$/\1/p' "$root/config/wolfmux/lib/common.sh")"
  [ -n "$version" ] || refuse "config/wolfmux/lib/common.sh names no version"
  if ! commit="$(git -C "$root" rev-parse --short=12 HEAD)" || ! changes="$(git -C "$root" status --porcelain -- bin config)"; then
    refuse "git cannot say which commit this is"
  fi
  [ -z "$changes" ] || refuse "bin or config has changes that are not committed"

  # Outside the folder, so that a failure leaves nothing in it.
  scratch="$(mktemp -d "${TMPDIR:-/tmp}/wolfmux-map-release.XXXXXX")"
  arriving="$folder/.wolfmux-map-arriving.$$"
  trap 'rm -rf "$scratch" "$arriving"' EXIT
  stage="$scratch/Wolfmux Map.app"
  contents="$stage/Contents"
  mkdir -p "$contents/MacOS" "$contents/Resources"
  cp "$here/Resources/Info.plist" "$contents/"
  cp "$here/../../notifier/Wolfmux.icns" "$contents/Resources/"
  plutil -replace WolfmuxCommit -string "$commit" "$contents/Info.plist"
  plutil -replace CFBundleShortVersionString -string "$version" "$contents/Info.plist"
  plutil -replace CFBundleVersion -string "$version" "$contents/Info.plist"

  compile_release arm64 & arm=$!
  compile_release x86_64 & intel=$!
  wait "$arm" || { wait "$intel" || true; refuse "the arm64 program does not compile"; }
  wait "$intel" || refuse "the x86_64 program does not compile"
  lipo -create -output "$contents/MacOS/Wolfmux Map" "$scratch/arm64" "$scratch/x86_64"
  codesign --force --sign - --options runtime "$stage" 2>/dev/null || refuse "codesign failed"
  codesign --verify --strict --all-architectures "$stage" || refuse "the signature is not whole"
  # The folder can be on another disk, where moving is copying: only a whole app gets the name.
  mv "$stage" "$arriving"
  mv "$arriving" "$app"
  echo "$app"
}

compile_release() { # <architecture>
  swiftc -swift-version 5 -O -D WOLFMUX_RELEASE -target "$1-apple-macos14.0" -o "$scratch/$1" "$here/Sources/"*.swift >&2
}

refuse() {
  echo "build.sh: $*. No release app." >&2
  exit 1
}

# Anything else is refused: a mistyped --release must not end as a trial build that says all is well.
case "$#:${1:-}" in
  0: | 1:--check) ;;
  2:--release)
    build_release "$2"
    exit 0
    ;;
  *)
    echo "build.sh: nothing built. usage: build.sh [--check | --release <existing folder>]" >&2
    exit 64
    ;;
esac

# Real data only with the store format of the installed Wolfmux.
installed="$HOME/.config/wolfmux/lib/store.sh"
if [ ! -f "$installed" ] || [ ! -r "$installed" ]; then
  echo "build.sh: cannot read $installed, so the store format of the installed Wolfmux is unknown. No trial app." >&2
  exit 1
fi
if ! "$here/same-store-format.sh" "$root/config/wolfmux/lib/store.sh" "$installed"; then
  echo "build.sh: the store format here is not the one of the installed Wolfmux. No trial app: it would change the real store." >&2
  exit 1
fi

mkdir -p "$out"
stage="$(mktemp -d "$out/stage.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
contents="$stage/Contents"
library="$contents/Resources/wolfmux/config/wolfmux"
mkdir -p "$contents/MacOS" "$contents/Resources/wolfmux/bin" "$library/map"
cp "$here/Resources/Info.plist" "$contents/"
cp "$here/Resources/made_up_server.py" "$contents/Resources/"
cp "$here/../../notifier/Wolfmux.icns" "$contents/Resources/"

# The commit goes into the About window. "+ changes" when what is built is not what it holds.
if ! commit="$(git -C "$root" rev-parse --short=12 HEAD)" || ! changes="$(git -C "$root" status --porcelain -- bin config)"; then
  echo "build.sh: git cannot say which commit this is. No trial app." >&2
  exit 1
fi
if [ -n "$changes" ]; then commit="$commit + changes"; fi
plutil -replace WolfmuxCommit -string "$commit" "$contents/Info.plist"

# The trial build runs only what is in here: the server and page, and the teamctl and library
# they call, laid out as in the repository.
cp "$root/bin/teamctl" "$contents/Resources/wolfmux/bin/"
cp -R "$root/config/wolfmux/lib" "$library/"
cp "$root/config/wolfmux/"{config,tmux.conf,TEAM_PROTOCOL.md} "$library/"
cp "$here/../"*.py "$here/../"*.sh "$here/../"*.pl "$library/map/"
# The page, without developer files. Keep in step with is_developer_file in server.py.
rsync -a --exclude 'dev/' --exclude 'dev.mjs' --exclude '*.test.mjs' --exclude '*.cjs' --exclude '.*' \
  "$here/../web" "$library/map/"

"${swift[@]}" -o "$contents/MacOS/Wolfmux Map" "$here/Sources/"*.swift
codesign --force --sign - --options runtime "$stage" 2>/dev/null
chmod 755 "$stage"
rm -rf "$app"
mv "$stage" "$app"
codesign --verify --strict "$app"
echo "$app"

if [ "${1:-}" = "--check" ]; then
  shared=()
  for file in "$here/Sources/"*.swift; do
    [ "$(basename "$file")" = main.swift ] || shared+=("$file")
  done
  "${swift[@]}" -o "$out/map-check" "${shared[@]}" "$here/Checks/"*.swift
  codesign --force --sign - --options runtime "$out/map-check" 2>/dev/null
  echo "$out/map-check"
fi

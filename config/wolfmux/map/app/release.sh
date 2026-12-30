#!/usr/bin/env bash
# Build the release app and stage its DMG, cask and update manifest together.
set -euo pipefail

fail() { printf 'release.sh: %s\n' "$*" >&2; exit 1; }

[ "$#" -eq 1 ] || fail "usage: bash release.sh <new output directory>"
here="$(cd "$(dirname "$0")" && pwd)"
root="$(git -C "$here" rev-parse --show-toplevel)"
version="$(sed -n 's/^WOLFMUX_VERSION="\([0-9.]*\)"$/\1/p' "$root/config/wolfmux/lib/common.sh")"
[[ "$version" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] || fail "invalid Wolfmux release version"
status="$(git -C "$root" status --porcelain --untracked-files=all --ignored=matching)"
[ -z "$status" ] || fail "the release checkout has changes or ignored files"
head="$(git -C "$root" rev-parse HEAD)"
tag="$(git -C "$root" rev-parse -q --verify "refs/tags/v$version^{commit}")" || fail "missing release tag v$version"
[ "$head" = "$tag" ] || fail "HEAD must be tagged v$version"

page="$(sed -n 's/^[[:space:]]*static let downloadPageAddress = "\([^"]*\)"$/\1/p' "$here/Sources/ReleaseUpdate.swift")"
[[ "$page" =~ ^https://[a-zA-Z0-9.-]+/[^?#[:space:]]*/$ ]] || fail "the release download page is unset or invalid"
# The original trial builder would otherwise ignore --release and consult the live installation.
grep -Fq -- '--release' "$here/build.sh" || fail "the installed-backend release builder is unavailable"

mkdir -- "$1" || fail "provide a new output directory inside the worktree or a temporary directory"
out="$(cd "$1" && pwd -P)"
scratch="$(mktemp -d "$out/.staging.XXXXXX")"
mounted=false
cleanup() {
  if "$mounted" && ! hdiutil detach "$scratch/mounted" -quiet; then
    printf 'release.sh: could not detach %s\n' "$scratch/mounted" >&2
    return 1
  fi
  rm -rf -- "$scratch"
}
trap cleanup EXIT

mkdir "$scratch/image" "$scratch/mounted" "$scratch/output"
bash "$here/build.sh" --release "$scratch/image"
name='Wolfmux Map.app'
app="$scratch/image/$name"
plist="$app/Contents/Info.plist"
for key in CFBundleShortVersionString CFBundleVersion; do
  [ "$(plutil -extract "$key" raw -o - "$plist")" = "$version" ] || fail "the app's $key must match v$version"
done
executable="$(plutil -extract CFBundleExecutable raw -o - "$plist")"
case "$executable" in ''|*/*) fail "invalid app executable name" ;; esac
case "$(xcrun lipo -archs "$app/Contents/MacOS/$executable")" in
  'arm64 x86_64'|'x86_64 arm64') architectures=(arm64 x86_64); requirement='' ;;
  'arm64') architectures=(arm64); requirement='  depends_on arch: :arm64' ;;
  *) fail "expected a universal or arm64 app" ;;
esac
# Links and hidden files count too, so no server can ride along in any folder.
expected="$(printf '%s\n' ./Contents/Info.plist "./Contents/MacOS/$executable" ./Contents/Resources/Wolfmux.icns \
  ./Contents/_CodeSignature/CodeResources)"
found="$(cd "$app" && find . ! -type d | LC_ALL=C sort)"
[ "$found" = "$expected" ] || fail "the release app must hold exactly its program, icon, Info.plist and signature, and holds:
$found"

ln -s /Applications "$scratch/image/Applications"
dmg="$scratch/output/Wolfmux-Map-$version.dmg"
hdiutil create -quiet -volname 'Wolfmux Map' -srcfolder "$scratch/image" -format UDZO -fs HFS+ "$dmg"
hdiutil verify -quiet "$dmg"
hdiutil attach -quiet -readonly -nobrowse -noautoopen -mountpoint "$scratch/mounted" "$dmg"
mounted=true

packaged="$scratch/mounted/$name"
packaged_executable="$packaged/Contents/MacOS/$executable"
codesign --verify --strict --all-architectures "$packaged"
for arch in "${architectures[@]}"; do
  signature="$(codesign -d --arch "$arch" --verbose=4 "$packaged" 2>&1)"
  grep -qx 'Signature=adhoc' <<< "$signature" || fail "the $arch app is not ad-hoc signed"
  grep -qx 'Identifier=dev.wolfmux.map' <<< "$signature" || fail "the $arch signature must use identifier dev.wolfmux.map"
  grep -Eq '^CodeDirectory .*flags=0x[0-9a-f]+\([^)]*runtime' <<< "$signature" || fail "the $arch app lacks hardened runtime"
  entitlements="$(codesign -d --arch "$arch" --entitlements - "$packaged" 2>/dev/null)" || fail "cannot read the $arch entitlements"
  [ -z "$entitlements" ] || fail "the $arch app has entitlements"

  slice="$packaged_executable"
  if [ "${#architectures[@]}" -gt 1 ]; then
    slice="$scratch/executable-$arch"
    xcrun lipo "$packaged_executable" -thin "$arch" -output "$slice"
  fi
  # The compiler flag that enables the update menu also selects the build marker.
  LC_ALL=C grep -aqF 'wolfmux-map-build=release' "$slice" || fail "the $arch app was not built with WOLFMUX_RELEASE"
  if LC_ALL=C grep -aqF -e 'wolfmux-map-build=trial' -e '/.wolfmux/map-trial' "$slice"; then
    fail "the $arch app contains trial code"
  fi
done
hdiutil detach "$scratch/mounted" -quiet
mounted=false

checksum="$(shasum -a 256 "$dmg" | awk '{print $1}')"
[[ "$checksum" =~ ^[a-f0-9]{64}$ ]] || fail "invalid DMG checksum"
cask="$scratch/output/wolfmux-map.rb"
sed -e "s/@VERSION@/$version/" -e "s/@SHA256@/$checksum/" -e "s/@ARCH_REQUIREMENT@/$requirement/" \
  "$here/packaging/wolfmux-map.rb.in" > "$cask"
ruby -c "$cask"
printf '%s  %s\n' "$checksum" "$(basename "$dmg")" > "$dmg.sha256"
printf '%s\n' "$version" > "$scratch/output/version.txt"
mv -- "$scratch/output/"* "$out/"
printf 'Staged Wolfmux Map %s (%s) from commit %s in %s\n' "$version" "${architectures[*]}" "$head" "$out"

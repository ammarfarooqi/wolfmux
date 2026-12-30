#!/usr/bin/env bash
# Exercise the release staging with a signed fixture and a temporary local Git tag.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/wolfmux-map-packaging.XXXXXX")"
trap 'rm -rf -- "$scratch"' EXIT

repo="$scratch/repo"
source_app="$root/config/wolfmux/map/app"
fixture_app="$repo/config/wolfmux/map/app"
mkdir -p "$fixture_app/packaging" "$fixture_app/Sources" "$repo/config/wolfmux/lib"
cp "$root/.gitignore" "$repo/"
cp "$source_app/release.sh" "$fixture_app/"
cp "$source_app/packaging/wolfmux-map.rb.in" "$fixture_app/packaging/"
cp "$source_app/Sources/ReleaseUpdate.swift" "$fixture_app/Sources/"
version='9.42.7'
printf 'WOLFMUX_VERSION="%s"\n' "$version" > "$repo/config/wolfmux/lib/common.sh"
cat > "$fixture_app/fixture.c" <<'EOF'
#include <stdio.h>

int main(void) {
#ifdef WOLFMUX_RELEASE
    puts("wolfmux-map-build=release");
#else
    puts("wolfmux-map-build=trial");
#endif
#ifdef WOLFMUX_FIXTURE_TRIAL_PATH
    puts("/.wolfmux/map-trial");
#endif
    return 0;
}
EOF

cat > "$fixture_app/build.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
[ "$1" = '--release' ]
root="$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"
version="$(sed -n 's/^WOLFMUX_VERSION="\([0-9.]*\)"$/\1/p' "$root/config/wolfmux/lib/common.sh")"
app="$2/Wolfmux Map.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
printf icon > "$app/Contents/Resources/Wolfmux.icns"
if [ -n "${TEST_MAP_EXTRA:-}" ]; then
  mkdir -p "$(dirname "$app/$TEST_MAP_EXTRA")"
  if [ "${TEST_MAP_EXTRA_LINK:-0}" = 1 ]; then ln -s Wolfmux.icns "$app/$TEST_MAP_EXTRA"; else printf 'pass\n' > "$app/$TEST_MAP_EXTRA"; fi
fi
if [ "${TEST_MAP_NO_ICON:-0}" = 1 ]; then rm "$app/Contents/Resources/Wolfmux.icns"; fi
plist="$app/Contents/Info.plist"
plutil -create xml1 "$plist"
plutil -insert CFBundleIdentifier -string 'dev.wolfmux.map' "$plist"
plutil -insert CFBundleExecutable -string 'fixture' "$plist"
plutil -insert CFBundlePackageType -string 'APPL' "$plist"
plutil -insert CFBundleShortVersionString -string "$version" "$plist"
plutil -insert CFBundleVersion -string "$version" "$plist"

options=(-arch arm64)
if [ "${TEST_MAP_UNIVERSAL:-0}" = 1 ]; then
  options+=(-arch x86_64)
fi
if [ "${TEST_MAP_TRIAL:-0}" != 1 ]; then
  options+=(-DWOLFMUX_RELEASE)
fi
if [ "${TEST_MAP_TRIAL_PATH:-0}" = 1 ]; then
  options+=(-DWOLFMUX_FIXTURE_TRIAL_PATH)
fi
xcrun clang "${options[@]}" -mmacosx-version-min=14.0 "$(dirname "$0")/fixture.c" -o "$app/Contents/MacOS/fixture"
codesign --force --sign - --options runtime --identifier "${TEST_MAP_SIGNING_IDENTIFIER:-dev.wolfmux.map}" "$app"
EOF

git -C "$repo" init -q
git -C "$repo" add .
git -C "$repo" -c user.name='Release test' -c user.email='release@example.invalid' \
  -c core.hooksPath=/dev/null commit -q --no-gpg-sign -m 'Fixture release'

run_release() { bash "$fixture_app/release.sh" "$@"; }
expect_refusal() {
  local error="$1" out="$2"
  if run_release "$out" > "$scratch/rejected.log" 2>&1; then
    printf 'Expected release refusal for %s\n' "$error" >&2
    exit 1
  fi
  grep -F -- "$error" "$scratch/rejected.log"
}

expect_refusal "missing release tag v$version" "$scratch/untagged"
git -C "$repo" -c tag.gpgSign=false tag "v$version"
touch "$repo/dirty"
expect_refusal 'release checkout has changes' "$scratch/dirty"
rm "$repo/dirty"
printf 'not part of the tagged sources\n' > "$fixture_app/Sources/extra.tmp.swift"
git -C "$repo" check-ignore -q 'config/wolfmux/map/app/Sources/extra.tmp.swift'
expect_refusal 'release checkout has changes or ignored files' "$scratch/ignored-source"
rm "$fixture_app/Sources/extra.tmp.swift"
TEST_MAP_SIGNING_IDENTIFIER=org.wolfmux.release.fixture \
  expect_refusal 'the arm64 signature must use identifier dev.wolfmux.map' "$scratch/wrong-signing-id"
TEST_MAP_TRIAL=1 expect_refusal 'the arm64 app was not built with WOLFMUX_RELEASE' "$scratch/trial-build"
TEST_MAP_TRIAL_PATH=1 expect_refusal 'the arm64 app contains trial code' "$scratch/release-with-trial-path"
for extra in Contents/Resources/wolfmux/config/wolfmux/map/server.py Contents/Resources/made_up_server.py \
  Contents/Resources/other/server.py Contents/Resources/.hidden; do
  TEST_MAP_EXTRA="$extra" expect_refusal 'the release app must hold exactly' "$scratch/extra-$(basename "$extra")-${#extra}"
done
TEST_MAP_EXTRA=Contents/Resources/link.py TEST_MAP_EXTRA_LINK=1 \
  expect_refusal 'the release app must hold exactly' "$scratch/extra-link"
TEST_MAP_NO_ICON=1 expect_refusal 'the release app must hold exactly' "$scratch/no-icon"

check_stage() {
  local out="$1" expected_arch="$2" cask checksum
  cask="$out/wolfmux-map.rb"
  ruby -c "$cask"
  (cd "$out" && shasum -a 256 -c "Wolfmux-Map-$version.dmg.sha256")
  checksum="$(sed -n 's/^  sha256 "\([a-f0-9]*\)"$/\1/p' "$cask")"
  [ "$checksum" = "$(awk '{print $1}' "$out/Wolfmux-Map-$version.dmg.sha256")" ]
  [ "$(cat "$out/version.txt")" = "$version" ]
  grep -Fqx "  version \"$version\"" "$cask"
  grep -Fqx '  depends_on macos: :sonoma' "$cask"
  if [ "$expected_arch" = arm64 ]; then
    grep -Fqx '  depends_on arch: :arm64' "$cask"
  elif grep -Fq 'depends_on arch:' "$cask"; then
    printf 'Universal cask should allow both architectures\n' >&2
    exit 1
  fi
}

run_release "$scratch/arm64"
check_stage "$scratch/arm64" arm64
if xcrun clang -arch x86_64 "$fixture_app/fixture.c" -o "$scratch/intel-probe"; then
  TEST_MAP_UNIVERSAL=1 run_release "$scratch/universal"
  check_stage "$scratch/universal" universal
else
  printf 'Intel build unavailable; tested arm64 staging\n'
fi

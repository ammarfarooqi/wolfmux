#!/bin/bash
# The Mac app's settings window, off screen: its rows, controls, sheet and labels against made-up settings,
# the page that must stay out, and the real `teamctl setting touch` of a throwaway home with a software key.
# No prompt, no window. Needs macOS and swiftc. Uses the map-check that tests/map-app.sh builds, or builds it.
# The parts need nothing from each other and run at the same time. Pictures stay in the folder given
# with SETTINGS_PICTURES.
set -eu
REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
if [ "$(uname -s)" != Darwin ] || ! command -v swiftc >/dev/null 2>&1; then
  echo "  skip  the Mac app needs macOS and swiftc"
  exit 0
fi
app="$REPO/config/wolfmux/map/app"
[ "${1:-}" = --built ] || bash "$app/build.sh" --check >/dev/null
work="$(mktemp -d "${TMPDIR:-/tmp}/map-app-settings.XXXXXX")"
trap 'rm -rf "$work"' EXIT
pictures="${SETTINGS_PICTURES:-$work/pictures}"
mkdir -p "$pictures"

names=() pids=()
part() { # <name> <command>...
  local name="$1"
  shift
  "$@" >"$work/$name.log" 2>&1 &
  names+=("$name") pids+=("$!")
}
for one in logic pictures page; do
  part "$one" "$app/build/map-check" --settings "$app/Checks/settings.json" "$pictures" \
    "$app/build/Wolfmux Map.app/Contents/Resources" "$one"
done
for one in RealTouch BadTeamctl; do
  part "$one" env PYTHONPATH="$REPO/config/wolfmux/map:$REPO/tests/map" python3 -B -m unittest "test_app_settings.$one"
done
part "provider keys" env PYTHONPATH="$REPO/config/wolfmux/map:$REPO/tests/map" python3 -B -m unittest test_settings_key.AppProviderKey

failed=0
for number in "${!names[@]}"; do
  if wait "${pids[$number]}"; then
    echo "  pass  settings window: ${names[$number]}"
  else
    failed=1
    echo "  FAIL  settings window: ${names[$number]}"
    tail -n 40 "$work/${names[$number]}.log"
  fi
done
exit "$failed"

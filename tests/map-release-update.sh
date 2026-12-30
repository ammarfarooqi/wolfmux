#!/usr/bin/env bash
# Test the Map update check without opening the app or making a network request.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
app="$root/config/wolfmux/map/app"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/wolfmux-map-update-check.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT

xcrun swiftc -swift-version 5 -module-cache-path "$scratch/modules" \
  "$app/Sources/ReleaseUpdate.swift" "$root/tests/fixtures/map-release-update.swift" -o "$scratch/check"
"$scratch/check"

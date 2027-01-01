#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="$(mktemp -d "$PWD/.capture-test.XXXXXXXX")"
trap 'rm -rf "$scratch"' EXIT
swiftc Sources/CaptureLibrary.swift Tests/CaptureLibraryTests.swift -o "$scratch/test"
"$scratch/test" "$scratch"
swiftc Sources/CaptureDraft.swift Tests/CaptureDraftTests.swift -o "$scratch/draft-test"
"$scratch/draft-test"
swiftc Sources/Capture*.swift Tests/CaptureLifecycleTests.swift -o "$scratch/lifecycle-test"
"$scratch/lifecycle-test" "$scratch"
if [[ ${CAPTURE_LIVE_ROSTER:-0} == 1 ]]; then
    teamctl setting teams --json | "$scratch/draft-test" --live
fi

if [[ ${1:-} == --preview ]]; then
    swiftc Sources/Capture*.swift Tests/CapturePreview.swift -o "$scratch/preview"
    "$scratch/preview" "$2"
fi

#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
result='NOT OK'
probe_dir=''
bundle_id='dev.wolfmux.capture-permission-probe'
reset_needed=no
cleanup() {
    if [[ -n $probe_dir ]]; then
        "$tmux_path" -S "$probe_dir/sock" kill-server >/dev/null 2>&1 || true
        if [[ $reset_needed == yes ]]; then
            tccutil reset Microphone "$bundle_id" >/dev/null || result='NOT OK'
        fi
        rm -rf "$probe_dir"
    fi
    printf '%s\n' "$result"
}
trap cleanup EXIT
tmux_path="$(command -v tmux)"
probe_dir="$(mktemp -d /tmp/wm-capture-p8.XXXXXX)"
bundle_id="$bundle_id.${probe_dir##*.}"
app="$probe_dir/Capture Probe.app"
contents="$app/Contents"
mkdir -p "$contents/MacOS"
cat > "$contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>dev.wolfmux.capture-permission-probe</string>
  <key>CFBundleExecutable</key><string>CaptureProbe</string>
  <key>CFBundleName</key><string>Wolfmux Capture Permission Probe</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>NSMicrophoneUsageDescription</key><string>Check whether a disposable tmux server inherits microphone permission. This probe does not record audio.</string>
</dict>
</plist>
PLIST
plutil -replace CFBundleIdentifier -string "$bundle_id" "$contents/Info.plist"
cat > "$probe_dir/audio.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict><key>com.apple.security.device.audio-input</key><true/></dict>
</plist>
PLIST
target="$(uname -m)-apple-macos14.0"
swiftc -target "$target" Sources/CapturePicture.swift Tests/CapturePermissionProbe.swift -o "$contents/MacOS/CaptureProbe"
swiftc -target "$target" Tests/CapturePermissionSample.swift -o "$probe_dir/sample"
codesign --force --sign - --options runtime --entitlements "$probe_dir/audio.plist" "$app" 2>/dev/null
codesign --verify --strict "$app"
printf 'Checking capture permissions on macOS %s.\n' "$(sw_vers -productVersion)"

probe() {
    local phase="$1"
    open -W -n "$app" --args "$tmux_path" "$probe_dir" "$phase"
    [[ -f $probe_dir/$phase && $(<"$probe_dir/$phase") == OK ]]
}

pane_from_terminal() {
    local phase="$1"
    local sample="$probe_dir/$phase.txt"
    "$tmux_path" -S "$probe_dir/sock" new-window -d -t p8 "$probe_dir/sample" "$sample"
    for ((try=0; try<50; try++)); do
        if [[ -f $sample ]]; then
            [[ $(<"$sample") == $'screen=false\nmicrophone=false' ]]
            return
        fi
        sleep 0.1
    done
    return 1
}

printf 'Follow the two prompts in the Wolfmux Capture Check window.\n'
reset_needed=yes
probe picker
"$tmux_path" -S "$probe_dir/sock" kill-server
probe freshServer
pane_from_terminal afterQuit
"$tmux_path" -S "$probe_dir/sock" kill-server
"$tmux_path" -S "$probe_dir/sock" -f /dev/null new-session -d -s p8 /bin/sleep 3600
pane_from_terminal terminalBaseline
probe terminalServer
result='OK'

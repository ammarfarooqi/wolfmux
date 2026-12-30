#!/bin/bash
set -euo pipefail

test "${RUNNER_ENVIRONMENT:-}" = github-hosted
test "${GITHUB_REPOSITORY:-}" = ammarfarooqi/wolfmux
test "${GITHUB_REF_NAME:-}" = install-check
version="${1:-}"
case "$version" in 1.31.0|1.30.1) ;; *) exit 2 ;; esac
kind="${2:-all}"
area="$RUNNER_TEMP/clean-map"
assets="$area/private-inputs"
evidence="$area/evidence"
app='/Applications/Wolfmux Map.app'
dmg="Wolfmux-Map-$version.dmg"
mkdir -p "$assets" "$evidence"

exec 3>&1
deadline() {
    local seconds="$1" code=0
    shift
    printf 'T948_COMMAND %s %s %s max=%ss\n' "$version" "$kind" "$1" "$seconds" >&3
    /usr/bin/python3 -c 'import os
import signal
import subprocess
import sys
import time

secs = int(sys.argv[1])
end = int(os.environ.get("T948_EXPIRES", "0"))
if end:
    secs = max(0, min(secs, end - int(time.time())))
if secs <= 0:
    print("Global probe deadline reached.", file=sys.stderr)
    sys.exit(124)

child = subprocess.Popen(sys.argv[2:], start_new_session=True)
try:
    status = child.wait(timeout=secs)
except subprocess.TimeoutExpired:
    print(f"Timed out after {secs}s: {sys.argv[2]}", file=sys.stderr, flush=True)
    try:
        os.killpg(child.pid, signal.SIGTERM)
    except ProcessLookupError:
        pass
    try:
        child.wait(timeout=2)
    except subprocess.TimeoutExpired:
        try:
            os.killpg(child.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        child.wait()
    sys.exit(124)
except KeyboardInterrupt:
    try:
        os.killpg(child.pid, signal.SIGTERM)
    except ProcessLookupError:
        pass
    raise
sys.exit(status if status >= 0 else 128 - status)' "$seconds" "$@" || code=$?
    if [ "$code" -eq 124 ]; then
        printf 'T948_NOT_TESTED %s %s deadline: %s\n' "$version" "$kind" "$1" >&3
    fi
    return "$code"
}


emit_evidence() {
    local prefix="$1" source name size
    for source in "$evidence/$prefix"-*; do
        [ -s "$source" ] || continue
        name="$(basename "$source")"
        case "$name" in
            *.png)
                name="${name%.png}.jpg"
                /usr/bin/sips -Z 1200 -s format jpeg -s formatOptions 45 "$source" --out "$area/$name" >/dev/null || continue
                size="$(/usr/bin/stat -f '%z' "$area/$name")"
                if [ "$size" -gt 100000 ]; then
                    /usr/bin/sips -Z 950 -s format jpeg -s formatOptions 30 "$source" --out "$area/$name" >/dev/null || continue
                fi
                size="$(/usr/bin/stat -f '%z' "$area/$name")"
                if [ "$size" -le 100000 ]; then
                    printf '\nT948_IMAGE_BEGIN %s\n' "$name"
                    /usr/bin/base64 -b 76 -i "$area/$name"
                    printf '\nT948_IMAGE_END %s\n' "$name"
                else
                    printf 'Screenshot too large after scaling: %s (%s bytes)\n' "$name" "$size"
                fi
                ;;
            *)
                printf '\nT948_TEXT_BEGIN %s\n' "$name"
                cat "$source"
                printf '\nT948_TEXT_END %s\n' "$name"
                ;;
        esac
    done
}

if [ "$kind" = all ]; then
    export T948_EXPIRES="$(( $(date +%s) + 755 ))"
    for stage in 0:clean 1:download 2:gatekeeper 3:missing 4:install; do
        number="${stage%%:*}"
        phase="${stage#*:}"
        printf '::group::t948 %s step %s %s\n' "$version" "$number" "$phase"
        code=0
        /bin/bash "$0" "$version" "$phase" || code=$?
        emit_evidence "$number"
        printf 'T948_PHASE %s %s exit=%s\n' "$version" "$number" "$code"
        printf '::endgroup::\n'
        if [ "$code" -ne 0 ] && [ "$number" -le 1 ]; then exit "$code"; fi
        if [ "$code" -ne 0 ] && [ "$number" -eq 4 ]; then exit "$code"; fi
    done
    exit 0
fi

status() {
    local output="$1" code=0
    shift
    local seconds=60
    case "$1" in
        */screencapture) seconds=20 ;;
        */open) seconds=35 ;;
        */screen) seconds=35 ;;
    esac
    deadline "$seconds" "$@" >"$output" 2>&1 || code=$?
    printf '\nexit %s\n' "$code" >>"$output"
    return "$code"
}

screen() {
    local label="$1"
    status "$evidence/$label-screencapture.log" /usr/sbin/screencapture -x "$evidence/$label.png" || true
    if [ -x "$area/screen" ]; then
        status "$evidence/$label-accessibility.txt" "$area/screen" || true
        if [ -s "$evidence/$label.png" ]; then
            status "$evidence/$label-ocr.txt" "$area/screen" "$evidence/$label.png" || true
        fi
    fi
    status "$evidence/$label-processes.txt" /usr/bin/pgrep -x 'Wolfmux Map' || true
    deadline 18 /usr/bin/log show --last 30s --style compact \
        --predicate 'process == "Wolfmux Map" OR ((process == "syspolicyd" OR process == "CoreServicesUIAgent") AND eventMessage CONTAINS[c] "Wolfmux")' \
        2>&1 | tail -n 150 >"$evidence/$label-unified.log" || true
}

stop_app() {
    local pid
    while IFS= read -r pid; do
        [ -n "$pid" ] || continue
        kill -TERM "$pid" 2>/dev/null || true
    done < <(/usr/bin/pgrep -x 'Wolfmux Map' || true)
}

open_app() {
    local label="$1"
    status "$evidence/$label-open.log" /usr/bin/open -n \
        --stdout "$evidence/$label-app-stdout.log" --stderr "$evidence/$label-app-stderr.log" "$app" || true
}

case "$kind" in
    clean)
        {
            for dependency in tmux jq; do
                if deadline 45 brew list --versions "$dependency" >/dev/null 2>&1; then
                    printf 'Removing runner-preinstalled Homebrew %s before first launch
' "$dependency"
                    deadline 60 brew uninstall --ignore-dependencies "$dependency"
                fi
            done
        } >"$evidence/0-prepare.txt" 2>&1
        {
            sw_vers
            uname -m
            sysctl -n machdep.cpu.brand_string || true
            xcode-select -p || true
            pkgutil --pkg-info com.apple.pkg.CLTools_Executables || true
            for tool in brew git tmux jq python3; do command -v "$tool" || true; done
            brew --version || true
            tmux -V || true
            jq --version || true
            /usr/bin/python3 --version || true
            test ! -e "$HOME/.config/wolfmux" && printf 'No ~/.config/wolfmux\n'
            test ! -e "$HOME/.wolfmux" && printf 'No ~/.wolfmux\n'
            if command -v teamctl || [ -e "$HOME/bin/teamctl" ]; then
                printf 'Already installed: teamctl\n'
                exit 1
            fi
            printf 'No teamctl in PATH or ~/bin\n'
            test ! -e "$HOME/.config/wolfmux"
            test ! -e "$HOME/.wolfmux"
            test ! -e "$app"
        } 2>&1 | tee "$evidence/0-clean.txt"
        cat > "$area/screen.swift" <<'SWIFT'
import AppKit
import ApplicationServices
import Vision

func attribute(_ node: AXUIElement, _ name: String) -> AnyObject? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(node, name as CFString, &value) == .success else {
        return nil
    }
    return value
}

func visit(_ node: AXUIElement, depth: Int, remaining: inout Int) {
    guard remaining > 0, depth <= 13 else { return }
    remaining -= 1
    let fields = [kAXRoleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute]
    let values = fields.compactMap { attribute(node, $0) as? String }.filter { !$0.isEmpty }
    if !values.isEmpty { print(String(repeating: " ", count: depth) + values.joined(separator: " | ")) }
    for child in attribute(node, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
        visit(child, depth: depth + 1, remaining: &remaining)
    }
}

if CommandLine.arguments.count == 2 {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesCPUOnly = true
    let url = URL(fileURLWithPath: CommandLine.arguments[1])
    do {
        try VNImageRequestHandler(url: url, options: [:]).perform([request])
        for line in request.results ?? [] {
            if let text = line.topCandidates(1).first?.string { print(text) }
        }
    } catch {
        print("OCR unavailable: \(error)")
    }
} else {
    print("AX trusted: \(AXIsProcessTrusted())")
    let apps = NSWorkspace.shared.runningApplications.filter {
        ["Wolfmux Map", "CoreServicesUIAgent", "SecurityAgent", "Finder"].contains($0.localizedName ?? "")
    }
    for app in apps {
        print("Application: \(app.localizedName ?? "?") PID \(app.processIdentifier)")
        guard AXIsProcessTrusted() else { continue }
        let node = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(node, 0.5)
        for window in attribute(node, kAXWindowsAttribute) as? [AXUIElement] ?? [] {
            var remaining = 250
            visit(window, depth: 0, remaining: &remaining)
        }
    }
}
SWIFT
        status "$evidence/0-screen-build.log" /usr/bin/swiftc "$area/screen.swift" -o "$area/screen" || true
        ;;
    download)
        cd "$assets"
        url="https://github.com/ammarfarooqi/wolfmux/releases/download/v$version"
        for name in "$dmg" "$dmg.sha256"; do
            deadline 95 curl --fail --silent --show-error --location --retry 3 --max-time 120 \
                --output "$name" "$url/$name"
        done
        printf 'Public unauthenticated download from %s\n' "$url" >"$evidence/1-download.log"
        deadline 45 shasum -a 256 -c "$dmg.sha256" | tee -a "$evidence/1-download.log"
        deadline 60 hdiutil verify -quiet "$dmg" >>"$evidence/1-download.log" 2>&1
        mark="$(printf '0081;%x;Safari;' "$(date +%s)")"
        deadline 30 xattr -w com.apple.quarantine "$mark" "$dmg"
        mkdir -p "$area/mount"
        deadline 60 hdiutil attach -quiet -readonly -nobrowse -noautoopen -mountpoint "$area/mount" "$dmg"
        trap 'deadline 45 hdiutil detach -quiet "$area/mount" || true' EXIT
        test ! -e "$app"
        deadline 55 sudo ditto "$area/mount/Wolfmux Map.app" "$app"
        printf 'Copied mounted app into /Applications\n' >>"$evidence/1-download.log"
        if deadline 30 sudo xattr -p com.apple.quarantine "$app" >>"$evidence/1-download.log" 2>&1; then
            printf 'Copied app inherited quarantine from the marked DMG\n' >>"$evidence/1-download.log"
        else
            deadline 30 sudo xattr -w com.apple.quarantine "$mark" "$app"
            printf 'Copy lacked inherited quarantine; applied the synthetic Safari attribute to the app\n' >>"$evidence/1-download.log"
        fi
        ;;
    gatekeeper)
        deadline 30 sudo xattr -p com.apple.quarantine "$app" >"$evidence/2-quarantine.txt"
        status "$evidence/2-spctl.txt" /usr/sbin/spctl --assess -vv --type execute "$app" || true
        status "$evidence/2-codesign.txt" /usr/bin/codesign -dv --verbose=4 "$app" || true
        status "$evidence/2-signature-verify.txt" /usr/bin/codesign --verify --deep --strict "$app" || true
        open_app 2-gatekeeper &
        launcher=$!
        sleep 5
        screen 2-gatekeeper
        wait "$launcher" || true
        ;;
    missing)
        test ! -e "$HOME/bin/teamctl"
        test ! -e "$HOME/.config/wolfmux"
        test ! -e "$HOME/.wolfmux"
        stop_app
        deadline 30 sudo xattr -dr com.apple.quarantine "$app"
        if deadline 30 sudo xattr -p com.apple.quarantine "$app" >/dev/null 2>&1; then exit 1; fi
        printf 'Removed only the tested app quarantine to simulate approval. No Open Anyway click.\n' >"$evidence/3-approval.txt"
        open_app 3-before-wolfmux &
        launcher=$!
        sleep 6
        screen 3-before-wolfmux
        wait "$launcher" || true
        stop_app
        ;;
    install)
        stop_app
        formula=ammarfarooqi/wolfmux/wolfmux
        printf 'Public Homebrew formula %s\n' "$formula" >"$evidence/4-method.txt"
        deadline 200 brew install "$formula" 2>&1 | tee "$evidence/4-brew-install.txt"
        setup="$(deadline 40 brew --prefix "$formula")/libexec/install.sh"
        grep -F "bash $setup" "$evidence/4-brew-install.txt"
        test -f "$setup"
        deadline 110 bash "$setup" </dev/null 2>&1 | tee "$evidence/4-home-setup.txt"
        deadline 45 "$HOME/bin/teamctl" --version 2>&1 | tee "$evidence/4-teamctl-version.txt"
        if ! grep -Fx "teamctl $version" "$evidence/4-teamctl-version.txt"; then
            printf 'NOT TESTED: the public tap installed a different backend version from the DMG.\n' | tee "$evidence/4-matching-backend.txt"
            if [ "$version" = 1.30.1 ]; then exit 0; fi
            exit 1
        fi
        open_app 4-after-wolfmux &
        launcher=$!
        sleep 8
        screen 4-after-wolfmux
        wait "$launcher" || true
        {
            /usr/bin/pgrep -lf "$HOME/.config/wolfmux/map/server.py" || true
            ls -l "$HOME/.wolfmux/map/app.serving" "$HOME/.wolfmux/map/server.lock" 2>&1 || true
        } >"$evidence/4-app-server.txt"
        stop_app
        sleep 2
        # The app uses an inherited Unix socket. Verify the same installed backend's
        # loopback mode separately, after closing the app, without putting its key in logs.
        cat > "$area/loopback.py" <<'PYLOOP'
import http.client
import json
import os
from pathlib import Path
import select
import subprocess
from urllib.parse import urlsplit

teamctl = Path.home() / "bin/teamctl"
with open(os.environ["MAP_TEST_LOG"], "w") as errors:
    proc = subprocess.Popen([teamctl, "map", "--port", "0", "--no-open"], stdout=subprocess.PIPE,
                            stderr=errors, stdin=subprocess.DEVNULL, text=True)
    try:
        assert select.select([proc.stdout], [], [], 18)[0], "Map startup timed out"
        address = urlsplit(proc.stdout.readline().strip())
        assert address.hostname == "127.0.0.1" and address.port, "Missing loopback address"
        assert address.fragment.startswith("key="), "Missing snapshot authentication key"
        conn = http.client.HTTPConnection("127.0.0.1", address.port, timeout=6)
        try:
            conn.request("GET", "/")
            page = conn.getresponse()
            assert page.status == 200 and page.read(), page.status
            print(f"GET http://127.0.0.1:{address.port}/: HTTP 200", flush=True)
            conn.request("GET", "/api/snapshot",
                         headers={"X-Wolfmux-Map-Key": address.fragment.removeprefix("key=")})
            snapshot = conn.getresponse()
            assert snapshot.status == 200 and isinstance(json.loads(snapshot.read()), dict)
            print("Authenticated GET /api/snapshot: HTTP 200 JSON", flush=True)
        finally:
            conn.close()
    finally:
        subprocess.run([teamctl, "map", "--stop"], stdout=errors, stderr=errors, timeout=15, check=False)
        if proc.poll() is None:
            try:
                proc.wait(timeout=6)
            except subprocess.TimeoutExpired:
                proc.terminate()
                proc.wait(timeout=6)
PYLOOP
        MAP_TEST_LOG="$evidence/4-map-cli-stderr.txt" deadline 60 /usr/bin/python3 "$area/loopback.py" \
            2>&1 | tee "$evidence/4-map-loopback.txt"
        ;;
    *) exit 2 ;;
esac

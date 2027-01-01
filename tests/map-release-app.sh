#!/bin/bash
# The Mac app for others, as config/wolfmux/map/app/build.sh --release and release.sh make it: what
# is in it, that it starts only an installed Wolfmux, what it says to an older, a newer and a missing
# one, and its two update items. Throwaway homes only; no window, no network, nothing installed.
# Needs macOS and swiftc; elsewhere it says so and passes.
set -eu

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
if [ "$(uname -s)" != Darwin ] || ! command -v swiftc >/dev/null 2>&1; then
  echo "  skip  the Mac app needs macOS and swiftc"
  exit 0
fi
# A short path: the name of a socket has at most 103 characters.
WORK="$(mktemp -d /private/tmp/map-rel.XXXXXX)"
trap '/bin/rm -rf "$WORK"' EXIT

# A repository of its own, so that a build of changes that are not committed can be tried too.
tree="$WORK/tree"
mkdir "$tree" "$WORK/out" "$WORK/taken" "$WORK/dirty"
# Without what .gitignore leaves out: release.sh refuses a tree with ignored files.
/usr/bin/rsync -a --exclude 'map/app/build/' --exclude '__pycache__/' --exclude '*.pyc' --exclude node_modules \
  --exclude .DS_Store --exclude '*.backup-*' --exclude '*.tmp.*' \
  "$REPO/bin" "$REPO/config" "$REPO/claude" "$REPO/codex" "$REPO/install.sh" "$REPO/.gitignore" "$tree/"
git -C "$tree" init -q
git -C "$tree" add -A
git -C "$tree" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false commit -qm tree
version="$(sed -n 's/^WOLFMUX_VERSION="\(.*\)"$/\1/p' "$tree/config/wolfmux/lib/common.sh")"
git -C "$tree" -c tag.gpgsign=false tag "v$version"
app="$tree/config/wolfmux/map/app"

# Side by side: the app, the real release script around it, and the check program.
bash "$app/build.sh" --release "$WORK/out" >"$WORK/build.log" 2>&1 & build=$!
bash "$app/release.sh" "$WORK/staged" >"$WORK/release.log" 2>&1 & release=$!
sources=()
for file in "$app/Sources/"*.swift; do [ "${file##*/}" = main.swift ] || sources+=("$file"); done
swiftc -swift-version 5 -O -D WOLFMUX_RELEASE -target "$(uname -m)-apple-macos14.0" -o "$WORK/release-check" \
  "${sources[@]}" "$app/ReleaseChecks/main.swift" & check=$!
swiftc -swift-version 5 -O -target "$(uname -m)-apple-macos14.0" -o "$WORK/trial" "$app/Sources/"*.swift & trial=$!
# All four end before anything is judged, so none works on in a folder that is gone.
failed=0
wait "$build" || { cat "$WORK/build.log" >&2; failed=1; }
wait "$release" || { cat "$WORK/release.log" >&2; failed=1; }
wait "$check" || failed=1
wait "$trial" || failed=1
[ "$failed" = 0 ] || exit 1

python3 -B - "$WORK" "$version" <<'PY'
import fcntl
import os
from pathlib import Path
import plistlib
import pwd
import re
import shutil
import signal
import subprocess
import sys
import threading
import time

work, version = Path(sys.argv[1]), sys.argv[2]
tree, out = work / "tree", work / "out"
app = out / "Wolfmux Map.app"
build = tree / "config/wolfmux/map/app/build.sh"


def run(*command, **more):
    return subprocess.run([str(c) for c in command], capture_output=True, text=True, timeout=120, **more)


def passed(what):
    print(f"  pass  {what}")


assert [p.name for p in out.iterdir()] == ["Wolfmux Map.app"]
assert (work / "build.log").read_text().splitlines()[-1] == str(app)
files = sorted(str(p.relative_to(app)) for p in app.rglob("*") if p.is_file())
assert files == ["Contents/Info.plist", "Contents/MacOS/Wolfmux Map", "Contents/Resources/Wolfmux.icns",
                 "Contents/_CodeSignature/CodeResources"], files
info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
head = run("git", "-C", tree, "rev-parse", "--short=12", "HEAD").stdout.strip()
assert (info["CFBundleShortVersionString"], info["CFBundleVersion"], info["WolfmuxCommit"]) == (version, version, head), info
assert run("git", "-C", tree, "status", "--porcelain", "--ignored").stdout == ""
passed("the release app holds its program, its picture and nothing else; the checkout stays clean")

program = app / "Contents/MacOS/Wolfmux Map"
only_trial = (b"wolfmux-map-build=trial", b"map-trial", b"Contents/Resources/wolfmux", b"the copies inside this app")
code = (work / "trial").read_bytes()
assert b"wolfmux-map-build=release" not in code
for text in only_trial:
    assert text in code, text  # Else the search below would find nothing in any program.
for arch in ("arm64", "x86_64"):
    assert run("lipo", program, "-thin", arch, "-output", work / arch).returncode == 0
    code = (work / arch).read_bytes()
    assert b"wolfmux-map-build=release" in code, arch
    for text in only_trial:
        assert text not in code, (arch, text)
passed("for both kinds of Mac the program carries the release mark and no text of the trial, which a trial program has")

staged = sorted(p.name for p in (work / "staged").iterdir())
assert staged == [f"Wolfmux-Map-{version}.dmg", f"Wolfmux-Map-{version}.dmg.sha256", "version.txt", "wolfmux-map.rb"], staged
passed("release.sh accepts the real app and makes its DMG")

(work / "taken/Wolfmux Map.app").mkdir()
said = run("bash", build, "--release", work / "taken")
assert said.returncode == 1 and "is there already" in said.stderr, said
said = run("bash", build, "--release", work / "nowhere")
assert said.returncode == 1 and "there is no folder" in said.stderr, said
assert run("bash", build, "--release").returncode == 64
server_py = tree / "config/wolfmux/map/server.py"
kept = server_py.read_text()
server_py.write_text(kept + "\n")
said = run("bash", build, "--release", work / "dirty")
assert said.returncode == 1 and "not committed" in said.stderr and not list((work / "dirty").iterdir()), said
server_py.write_text(kept)
passed("it refuses a folder that is missing or taken, and changes that are not committed")

# The check program in place of the app's own. Another name, so that no setting of a real app is read or written.
copy = work / "Check.app"
shutil.copytree(app, copy)
shutil.copy(work / "release-check", copy / "Contents/MacOS/Wolfmux Map")
info["CFBundleIdentifier"] = "dev.wolfmux.map.release-check"
(copy / "Contents/Info.plist").write_bytes(plistlib.dumps(info))
assert run("codesign", "--force", "--sign", "-", "--options", "runtime", copy).returncode == 0
check = copy / "Contents/MacOS/Wolfmux Map"

account = pwd.getpwuid(os.getuid()).pw_dir
assert run(check, "--command").stdout.splitlines() == [
    "/usr/bin/python3", "-E", "-s", "-B", f"{account}/.config/wolfmux/map/server.py", "--inherited-socket",
    "--app-interface", "1", "--", f"{account}/.wolfmux", f"{account}/bin/teamctl",
    f"Release build {head}", "It shows your real agents, through the Wolfmux that is installed for this account."]
passed("its command for real data names the installed server and teamctl of the account")

home = work / "home"
home.mkdir()
# What AppKit and WebKit keep for a program goes here, and not into the account's Library.
library = work / "library-home"
library.mkdir()
quiet = {**os.environ, "CFFIXED_USER_HOME": str(library)}
kept_places = [Path(account, "Library", place, "dev.wolfmux.map.release-check" + end) for place, end in (
    ("Preferences", ".plist"), ("WebKit", ""), ("Caches", ""), ("HTTPStorages", ""), ("Saved Application State", ".savedState"))]


def asks_for_wolfmux(said, button=""):
    """The version and one command, whose choice tests/map-app.sh checks: it depends on the Homebrew of this Mac."""
    return re.fullmatch(
        rf"says Wolfmux Map needs Wolfmux {re.escape(version)} or later\. To (install|update) Wolfmux, run this command in Terminal\. "
        rf"Then open Wolfmux Map again\.\n\n(brew (install|update && brew upgrade) ammarfarooqi/wolfmux/wolfmux && .+|curl .+/get\.sh \| bash){re.escape(button)}\n", said)


def start():
    done = run(check, "--start", home, input="", env=quiet)
    assert done.returncode == 0, done
    said = done.stdout
    # Quitting waits for the server, so its lock is free by now.
    lock = home / ".wolfmux/map/server.lock"
    if lock.exists():
        with lock.open() as held:
            fcntl.flock(held, fcntl.LOCK_EX | fcntl.LOCK_NB)
    return said


said = start()
assert asks_for_wolfmux(said), said
passed("without a Wolfmux it says which one it needs and names the command")

clean = {key: value for key, value in os.environ.items() if not key.startswith(("WOLFMUX_", "TMUX"))}
# The installer checks for tmux. The throwaway install has no tmux server.
install_tools = work / "install-tools"
install_tools.mkdir()
(install_tools / "tmux").write_text("#!/bin/sh\nexit 1\n")
(install_tools / "tmux").chmod(0o700)
done = run("bash", tree / "install.sh", "--no-path", "--no-completion", "--no-claude-permissions", "--no-codex-rules",
           "--no-notifier-app", env={**clean, "PATH": f"{install_tools}:{clean['PATH']}",
                                     "HOME": str(home), "WOLFMUX_INSTALL_HOME": str(home),
                                     "WOLFMUX_TMUX_SOCKET": f"wolfmux-map-release-{os.getpid()}",
                                     "WOLFMUX_LEGACY_SOCKET": f"wolfmux-map-release-old-{os.getpid()}"})
assert done.returncode == 0, done
installed = home / ".config/wolfmux/map/server.py"
real_server = installed.read_text()
# The app gives the server a fixed environment, and a home folder does not move tmux: without this,
# the server and its teamctl would ask the tmux server of whoever runs this test.
assert real_server.count("\nimport os\n") == 1
real_server = real_server.replace("\nimport os\n", f"""
import os
os.environ.update(WOLFMUX_TMUX_SOCKET="wolfmux-map-release-{os.getpid()}", WOLFMUX_LEGACY_SOCKET="wolfmux-map-release-old-{os.getpid()}")
""")
installed.write_text(real_server)


def opens():
    said = start()
    return "reply / 200 <!doctype html>" in said.replace("DOCTYPE", "doctype") and "reply /api/snapshot 200" in said, said


assert opens()[0], opens()
passed(f"with Wolfmux {version} from install.sh the map opens")


def change(path, text, old, new):
    assert text.count(old) == 1, (path, old)
    path.write_text(text.replace(old, new))


def running(*how):
    child = subprocess.Popen([check, *how], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, env=quiet)
    limit = threading.Timer(40, child.kill)  # So that an app that says nothing fails the test and does not hold it.
    limit.daemon = True
    limit.start()
    return child


# A server that ran and ended, for whatever reason, is not a damaged Wolfmux.
stopped = "says The map has stopped. Quit Wolfmux Map and open it again.\n"
teamctl = home / "bin/teamctl"
own = {**clean, "HOME": str(home), "WOLFMUX_TMUX_SOCKET": f"wolfmux-map-release-{os.getpid()}"}
begun = time.monotonic()
child = running("--start", home, "5")
try:
    while (line := child.stdout.readline()) != "ready\n":
        assert line and not line.startswith("says"), line
    time.sleep(max(0, begun + 6 - time.monotonic()))  # Past the time to answer: a server that did is left alone.
    ended = run(teamctl, "map", "--stop", env=own)
    assert ended.returncode == 0, ended
    assert child.stdout.readline() == stopped
finally:
    child.communicate(timeout=30)
(home / ".wolfmux/map").rename(home / ".wolfmux/map-away")
(home / ".wolfmux/map").symlink_to(home / ".wolfmux/map-away")
assert run(check, "--start", home, input="", env=quiet).stdout == stopped
(home / ".wolfmux/map").unlink()
(home / ".wolfmux/map-away").rename(home / ".wolfmux/map")
passed("when the server is stopped or refuses the data folder, the app's own window says that the map has stopped")

# A map is running already. An older one gives its place up unasked; for another open app there is a button.
runs = ("says Another Wolfmux map is still open on this Mac. You can stop it and open the map here. "
        "Your agents keep running. | Stop the old map and open\n")
stays = ("says The old map did not stop. Your agents keep running. Wait a moment and try again. "
         "If that does not help, restart your Mac. | Try again\n")
picture = Path(os.environ.get("MAP_PICTURE") or work / "button.png")


def browser_map():
    child = subprocess.Popen(["/usr/bin/python3", "-B", installed, "--no-open", "--", home / ".wolfmux", teamctl],
                             stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, env=own)
    assert child.stdout.readline().startswith("http://127.0.0.1:")
    return child


def until_ready(child):
    lines = []
    while (line := child.stdout.readline()) != "ready\n":
        assert line, lines
        lines.append(line)
    said = "".join(lines)
    assert said.startswith("reply / 200") and "reply /api/snapshot 200" in said and "says" not in said, said


def press(child):
    child.stdin.write("\n")
    child.stdin.flush()


old = browser_map()
try:
    assert opens()[0], "an older map stopped the app"
    assert old.wait(5) == 0
finally:
    old.kill()
passed("over a running browser map the app opens as always, with no word about it")

first = running("--start", home)
second = None
try:
    until_ready(first)
    second = running("--press", home, picture)
    assert second.stdout.readline() == runs
    assert picture.stat().st_size > 5000
    press(second)
    until_ready(second)
    assert first.stdout.readline() == stopped
finally:
    first.communicate(timeout=30)
    if second is not None:
        assert second.communicate(timeout=30)[0] == ""
passed("over another open app the window has a button, and one press opens the map there")

old = browser_map()
child = None
try:
    old.send_signal(signal.SIGSTOP)
    child = running("--press", home, work / "again.png")
    assert child.stdout.readline() == runs
    press(child)
    assert child.stdout.readline() == stays and old.poll() is None
    old.send_signal(signal.SIGCONT)
    assert old.wait(10) == 0
    press(child)
    until_ready(child)
finally:
    old.kill()
    if child is not None:
        assert child.communicate(timeout=30)[0] == ""
assert not [name for name in ("stop", "app.serving") if (home / ".wolfmux/map" / name).exists()]
passed("an old map that does not stop: the button, then Try again, which opens the map once it can")

damaged = "says The installed Wolfmux is damaged. Install Wolfmux again, then open Wolfmux Map again.\n"
half = real_server[:len(real_server) // 2]
for text in ("", half, real_server.replace("def main():", "def main(:")):
    installed.write_text(text)
    assert start() == damaged, (len(text), start())
installed.write_text(real_server)
for name in ("term.py", "steps.py"):  # One is read at once, the other when the server prepares itself.
    module = installed.with_name(name)
    whole = module.read_text()
    module.write_text("def cut_off(\n")
    assert start() == damaged, (name, start())
    module.write_text(whole)
missing = installed.with_name("term.py")
missing.rename(work / "term.py")
assert start() == damaged, start()
(work / "term.py").rename(missing)
assert opens()[0], opens()
passed("an empty, cut off or missing file of the installed server: one line, Wolfmux is damaged, install it again")

texts = run(check, "--texts").stdout.splitlines()
tools = "Wolfmux Map needs Apple's Command Line Tools. When macOS offers to install them, choose Install. Then open Wolfmux Map again."
for status in "01":
    assert f"{status} true {damaged[5:-1]}" in texts and f"{status} false {tools}" in texts, texts
assert f"5 true {stopped[5:-1]}" in texts and f"5 false {stopped[5:-1]}" in texts and f"signal {stopped[5:-1]}" in texts, texts
passed("without Apple's tools the same exit codes ask for the tools, not for another Wolfmux")

# A server that never answers and ignores the polite signal.
pids = work / "pids"
installed.write_text(f"""import os, signal, time
signal.signal(signal.SIGTERM, signal.SIG_IGN)
with open({str(pids)!r}, "a") as file:
    file.write(str(os.getpid()) + "\\n")
time.sleep(300)
""")


def pid_number(number):
    deadline = time.monotonic() + 30
    while not pids.exists() or pids.read_text().count("\n") < number:
        assert time.monotonic() < deadline, "the server did not start"
        time.sleep(0.02)
    return int(pids.read_text().splitlines()[number - 1])


def is_gone(pid, within):
    deadline = time.monotonic() + within
    while time.monotonic() < deadline:
        try:
            os.kill(pid, 0)
        except ProcessLookupError:
            return True
        time.sleep(0.05)
    return False


other = subprocess.Popen(["/usr/bin/python3", "-B", installed])
try:
    assert pid_number(1) == other.pid
    child = running("--start", home, "2")
    hanging = pid_number(2)
    said = child.stdout.readline()
    assert said == ("says The map did not start in time. Quit Wolfmux Map and open it again. "
                    "If that does not help, install Wolfmux again.\n"), said
    assert is_gone(hanging, 10) and child.poll() is None, "the hanging server was not ended while the app stays open"
    assert child.communicate(timeout=30)[0] == "" and child.returncode == 0
    passed("a server that never answers: one line after the wait, and its process is ended")

    child = running("--quit", home)
    hanging = pid_number(3)
    assert child.communicate(timeout=30)[0] == "" and child.returncode == 0
    assert is_gone(hanging, 0.2), "a hanging server outlived the app"
    assert other.poll() is None, "another server was ended"
    passed("quitting ends a hanging server too, and no other one")
finally:
    other.kill()
    other.wait()
    for pid in (int(line) for line in pids.read_text().split()[1:]):
        if not is_gone(pid, 0.1):
            os.kill(pid, 9)
installed.write_text(real_server)

before = {str(p) for p in (home / ".wolfmux").rglob("*")}
change(installed, real_server, "\nAPP_INTERFACE = 1\n", "\nAPP_INTERFACE = 2\n")
assert start() == "says The installed Wolfmux is too new for this app. Update Wolfmux Map, then open it again.\n", start()
passed("a later version that no longer speaks it: one line, update the app")

change(installed, real_server, "\nAPP_INTERFACE = 1\n", "\nAPP_INTERFACE = 0\n")
said = start()
assert asks_for_wolfmux(said, " | Copy Command"), said
change(installed, real_server, '"--app-interface"', '"--not-yet-known"')
said = start()
assert asks_for_wolfmux(said, " | Copy Command"), said
change(installed, real_server, '"--inherited-socket"', '"--not-yet-known"')
said = start()
assert asks_for_wolfmux(said, " | Copy Command"), said
installed.unlink()
said = start()
assert asks_for_wolfmux(said), said
installed.write_text(real_server)
teamctl.unlink()
said = start()
assert asks_for_wolfmux(said), said
passed("an older one without the number, the app's channel, the map or teamctl: the command to update Wolfmux")
added = {str(p) for p in (home / ".wolfmux").rglob("*")} - before
assert not added, added
assert not (home / ".wolfmux/map-trial").exists()
passed("a refusal writes nothing, and no folder of the trial is ever made")


def menu(answer):
    done = run(check, "--menu", answer)
    assert done.returncode == 0, done
    return done.stdout.splitlines()


shown = ["first: check true, allowed true", "after a press: check false, allowed false",
         "after another: check true, allowed true", "while asking: check false, allowed true"]
page = "https://ammarfarooqi.github.io/wolfmux/download/"
assert menu("99.0.0") == [*shown, f"asked {page}version.txt",
                          "says Wolfmux Map 99.0.0 is available. | Open Download Page, Cancel", f"opens {page}"], menu("99.0.0")
assert menu(version) == [*shown, f"asked {page}version.txt", "says Wolfmux Map is up to date. | OK"], menu(version)
assert menu("offline") == [*shown, "says Could not check for updates. | OK"], menu("offline")
assert not [str(place) for place in kept_places if place.exists()]
passed("both update items work from the app's own menu: off, on, newer, same and offline")
PY

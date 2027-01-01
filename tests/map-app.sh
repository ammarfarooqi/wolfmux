#!/bin/bash
# The Mac app's two commands for real data, against a throwaway home, with fixed paths and a short
# environment: the trial build's own signed copy, and later the server that Wolfmux installed.
# It opens no window and reads no real data. Needs macOS and swiftc; elsewhere it says so and passes.
set -eu

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
if [ "$(uname -s)" != Darwin ] || ! command -v swiftc >/dev/null 2>&1; then
  echo "  skip  the Mac app needs macOS and swiftc"
  exit 0
fi
bash "$REPO/config/wolfmux/map/app/build.sh" --check >/dev/null
python3 -B - "$REPO" <<'PY'
import atexit
import json
import os
from pathlib import Path
import pwd
import shlex
import shutil
import subprocess
import sys
import tempfile
import time

repo = Path(sys.argv[1])
source = repo / "config/wolfmux/map"
check = source / "app/build/map-check"


def write(path, text):
    path.write_text(text)
    path.chmod(0o755)


def app(home, until=None, trial=None, **extra):
    """What the app gets or says. It keeps serving until the file `until` is there."""
    how = ["--trial", trial, home] if trial else ["--installed", home]
    child = subprocess.Popen([check, *how], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                             text=True, env={**os.environ, **extra})
    try:
        deadline = time.monotonic() + 30
        while until is not None and not until.exists() and time.monotonic() < deadline:
            time.sleep(0.05)
        out, _ = child.communicate(timeout=60)
    finally:
        child.kill()
    assert child.returncode == 0, (child.returncode, out)
    return out


def names_a_command(said):
    """The sentence and one command under it. Which one depends on the Homebrew of this Mac."""
    lines = said.splitlines()
    return ("needs a newer Wolfmux. To " in lines[0] and "run this command in Terminal" in lines[0]
            and any(line in (install, upgrade, script) for line in lines))


formula = "ammarfarooqi/wolfmux/wolfmux"
into_home = 'bash "$(brew --prefix wolfmux)/libexec/install.sh"'
install, upgrade = f"brew install {formula} && {into_home}", f"brew update && brew upgrade {formula} && {into_home}"
script = "curl -fsSL https://raw.githubusercontent.com/ammarfarooqi/wolfmux/main/get.sh | bash"
readme = (repo / "README.md").read_text().splitlines()
assert f"brew install {formula}" in readme and script in readme, "the README names other commands"
assert into_home in (repo / "packaging/homebrew/tap/README.md").read_text(), "the formula has another setup command"
with tempfile.TemporaryDirectory() as root:
    # What is there: a Wolfmux in the home folder, Homebrew, and Wolfmux from Homebrew.
    for number, (there, brew, keg, verb, command) in enumerate((
            (False, True, False, "install", install), (False, False, False, "install", script),
            (True, True, True, "update", upgrade), (True, True, False, "update", script),
            (False, True, True, "update", upgrade))):
        place = Path(root) / str(number)
        place.mkdir()
        for made, path in ((there, "home/.config/wolfmux/lib/common.sh"), (brew, "brew/bin/brew"), (keg, "brew/opt/wolfmux/x")):
            if made:
                (place / path).parent.mkdir(parents=True)
                (place / path).touch()
        said = subprocess.run([check, "--needs", place / "home", place / "brew", place], capture_output=True, text=True, timeout=60)
        assert said.stdout.splitlines() == [
            "Wolfmux Map could not start",
            f"Wolfmux Map needs a newer Wolfmux. To {verb} Wolfmux, run this command in Terminal. Then open Wolfmux Map again.",
            command, "Copy Command | Quit", "copied"], (number, said)
        assert (place / "alert.png").stat().st_size and (place / "window.png").stat().st_size
print("  pass  the alert names the command that fits, to install or to update, and Copy Command copies it in the alert, which stays open, and in the window")

given_up = subprocess.run([check, "--given-up"], capture_output=True, text=True, timeout=30)
assert given_up.stdout == "left open 0\n", given_up
print("  pass  requests the page gives up before they start leave no descriptor open")

# Its own window and server; it runs beside the rest and is asked at the end.
links = subprocess.Popen([check, "--links", source / "app/build/Wolfmux Map.app/Contents/Resources"],
                         stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
atexit.register(links.kill)

# A short path: the name of a socket has at most 103 characters.
with tempfile.TemporaryDirectory(dir="/private/tmp", prefix="map-") as root:
    home = Path(root).resolve() / "home"
    installed = home / ".config/wolfmux/map"
    teamctl, seen, planted = home / "bin/teamctl", home / "teamctl-seen", home / "planted-ran"
    home.mkdir()

    assert names_a_command(app(home))
    print("  pass  without an installed map the app says so")

    installed.mkdir(parents=True)
    for path in source.glob("*.py"):
        shutil.copy(path, installed)
    shutil.copytree(source / "web", installed / "web")
    page = installed / "web/index.html"
    page.write_text("<!-- the installed copy -->" + page.read_text())
    teamctl.parent.mkdir()
    write(teamctl, f"#!/bin/bash\n{{ echo \"$0 $*\"; /usr/bin/env; }} > '{seen}.new' && /bin/mv '{seen}.new' '{seen}'\necho '{{}}'\n")

    # Names that a PATH search, a PYTHON variable or an agent's identity would let in.
    plant = home / "plant"
    plant.mkdir()
    for name in ("python3", "teamctl", "env"):
        write(plant / name, f"#!/bin/bash\ntouch '{planted}'\nexit 1\n")
    (plant / "json.py").write_text(f"open({str(planted)!r}, 'w').close()\n")
    noise = {
        "PATH": f"{plant}:{os.environ['PATH']}", "PYTHONPATH": str(plant), "HOME": str(plant),
        "TEAM_ROLE": "noise-role", "BEADS_ACTOR": "noise.actor", "WOLFMUX_IDENTITY": "noise.actor",
        "WOLFMUX_DATA": str(plant), "WOLFMUX_HOME": str(plant), "NOISE": "noise",
    }
    said = app(home, until=seen, **noise)
    assert "reply / 200 <!-- the installed copy -->" in said, said
    assert "reply /api/snapshot 200" in said, said
    print("  pass  the app runs the installed server and page, not its own copy")

    assert not planted.exists(), "a planted program ran"
    lines = seen.read_text().splitlines()
    assert lines[0].startswith(f"{teamctl} dashboard"), lines[0]
    environment = dict(line.split("=", 1) for line in lines[1:] if "=" in line)
    # Added on the way by bash, the feed, macOS, and Apple's python3, which is a launcher.
    added = {"PWD", "SHLVL", "_", "WOLFMUX_DATA", "WOLFMUX_DASHBOARD_MAP", "__CF_USER_TEXT_ENCODING",
             "SDKROOT", "CPATH", "LIBRARY_PATH", "MANPATH"}
    assert set(environment) - added == {"HOME", "PATH", "LANG"}, environment
    assert not any(str(plant) in value or "noise" in value for value in environment.values()), environment
    assert environment["HOME"] == str(home) and environment["WOLFMUX_DATA"] == str(home / ".wolfmux")
    assert environment["PATH"] == "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"
    print("  pass  python and teamctl come from fixed paths, with a short environment and no identity")

    # Printed only, never started: this one names the real home.
    account = pwd.getpwuid(os.getuid()).pw_dir
    printed = subprocess.run([check, "--command"], capture_output=True, text=True, timeout=20, check=True,
                             env={**os.environ, **noise, "CFFIXED_USER_HOME": str(plant)}).stdout.splitlines()
    assert printed == [
        "/usr/bin/python3", "-E", "-s", "-B", f"{account}/.config/wolfmux/map/server.py", "--inherited-socket",
        "--app-interface", "1", "--", f"{account}/.wolfmux", f"{account}/bin/teamctl", f"HOME={account}",
    ], printed
    print("  pass  the home folder comes from the account, not from the environment")

    browser = subprocess.Popen(
        ["/usr/bin/python3", "-B", installed / "server.py", "--no-open", "--", home / ".wolfmux", teamctl],
        stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, env={"HOME": str(home), "PATH": "/usr/bin:/bin"},
    )
    try:
        assert browser.stdout.readline().startswith("http://127.0.0.1:")
        said = app(home)
        assert "reply / 200" in said and "says" not in said, said
        assert browser.wait(10) == 0
    finally:
        browser.terminate()
        browser.communicate(timeout=20)
    print("  pass  the app takes the place of a map that is already running")

    # Everything else is whole here, so only the missing teamctl can stop the start.
    teamctl.rename(home / "teamctl-away")
    said = app(home)
    assert names_a_command(said) and "reply" not in said, said
    (home / "teamctl-away").rename(teamctl)
    assert "reply / 200" in app(home)
    print("  pass  a missing teamctl alone is refused, and with it back the map opens")

    server = installed / "server.py"
    whole = server.read_text()
    server.write_text(whole.replace('"--inherited-socket"', '"--not-yet-known"'))
    assert names_a_command(app(home))
    server.write_text(whole)
    print("  pass  an installed Wolfmux without the app's channel is refused with a clear text")

    # The trial build: everything from inside the signed app, next to a map in the browser.
    built = source / "app/build/Wolfmux Map.app"
    sealed = "Contents/Resources/wolfmux"
    head = subprocess.run(["git", "-C", repo, "rev-parse", "--short=12", "HEAD"], capture_output=True, text=True).stdout.strip()
    about = subprocess.run([check, "--about", built], capture_output=True, text=True, check=True).stdout
    assert about.startswith(f"Trial build {head or 'unknown'}"), about
    print("  pass  the About window names the commit of the trial build")

    printed = subprocess.run([check, "--command", built], capture_output=True, text=True, timeout=20, check=True,
                             env={**os.environ, **noise}).stdout.splitlines()
    assert printed == [
        "/usr/bin/python3", "-E", "-s", "-B", f"{built}/{sealed}/config/wolfmux/map/server.py", "--inherited-socket",
        "--trial", "--", f"{account}/.wolfmux", f"{built}/{sealed}/bin/teamctl", f"HOME={account}",
    ], printed
    for path in ("bin/teamctl", "config/wolfmux/lib/dashboard.sh", "config/wolfmux/map/server.py",
                 "config/wolfmux/map/proof.sh", "config/wolfmux/map/map-git.pl"):
        assert (built / sealed / path).read_bytes() == (repo / path).read_bytes(), path
    print("  pass  the trial build runs its own server and teamctl, from the fixed python")

    # A home of its own, with an installed Wolfmux that must not run.
    home = Path(root).resolve() / "trial-home"
    data = home / ".wolfmux"
    (home / "bin").mkdir(parents=True)
    write(home / "bin/teamctl", f"#!/bin/bash\ntouch '{planted}'\n")
    planted_library = home / ".config/wolfmux/lib"
    planted_library.mkdir(parents=True)
    for path in (repo / "config/wolfmux/lib").glob("*.sh"):
        (planted_library / path.name).write_text(f"touch '{planted}'\n")
    noise["WOLFMUX_HOME"] = str(home / ".config/wolfmux")
    browser = subprocess.Popen(
        ["/usr/bin/python3", "-B", source / "server.py", "--no-open", "--", data, repo / "bin/teamctl"],
        stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True,
        env={"HOME": str(home), "PATH": "/usr/bin:/bin", "WOLFMUX_HOME": str(repo / "config/wolfmux")},
    )
    try:
        address = browser.stdout.readline()
        assert address.startswith("http://127.0.0.1:")
        (data / "map/git-live").mkdir()
        before = {path.name: path.stat().st_ino for path in (data / "map").iterdir()}
        said = app(home, trial=built, **noise)
        assert "reply / 200" in said and "reply /api/snapshot 200" in said, said
        # A terminal: the window's own command, for the socket of the app's server only.
        assert "reply ask 200 " in said, said
        ask = json.loads(said.partition("reply ask 200 ")[2].splitlines()[0])
        assert shlex.split(ask["command"]) == [
            "env", f"WOLFMUX_HOME={built}/{sealed}/config/wolfmux", f"WOLFMUX_DATA={data}", f"{built}/{sealed}/bin/teamctl",
            "map", "terminal", "--trial"], ask["command"]
        assert browser.poll() is None
        assert {path.name: path.stat().st_ino for path in (data / "map").iterdir()} == before
        deadline = time.monotonic() + 15  # The server notices the closed channel and cleans up.
        while (data / "map-trial/app.serving").exists() and time.monotonic() < deadline:
            time.sleep(0.05)
        assert not (data / "map-trial/app.serving").exists() and not (data / "map-trial/endpoint.json").exists()
    finally:
        browser.terminate()
        browser.communicate(timeout=20)
    assert not planted.exists(), "the installed teamctl or library ran"
    print("  pass  the trial build and a map in the browser run side by side, and quitting leaves the browser's")

    # A full read through the bundled teamctl, as the feed asks for it.
    dashboard = subprocess.run(
        [built / sealed / "bin/teamctl", "dashboard", "--once", "--json", "--no-tick"], capture_output=True, text=True,
        timeout=60, env={"HOME": str(home), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin",
                         "WOLFMUX_HOME": str(built / sealed / "config/wolfmux"), "WOLFMUX_DATA": str(data),
                         "WOLFMUX_DASHBOARD_MAP": "1", "LANG": "en_US.UTF-8"})
    assert dashboard.returncode == 0 and isinstance(json.loads(dashboard.stdout), dict), dashboard
    assert not planted.exists(), "the installed library ran"
    subprocess.run(["codesign", "--verify", "--strict", built], check=True)
    print("  pass  the bundled teamctl answers the feed, and running it leaves the signature whole")

    for number, change in enumerate((
        lambda copy: (copy / sealed / "config/wolfmux/map/server.py").open("a").write("\n"),
        lambda copy: (copy / sealed / "config/wolfmux/lib/common.sh").open("a").write("\n"),
        lambda copy: (copy / sealed / "config/wolfmux/map/json.py").write_text("raise SystemExit(9)\n"),
        lambda copy: (copy / sealed / "bin/teamctl").unlink(),
    )):
        copy = Path(root).resolve() / f"changed-{number}.app"
        shutil.copytree(built, copy, symlinks=True)
        change(copy)
        said = app(home, trial=copy)
        assert "says The files of this app are not the ones it was built with" in said and "reply" not in said, said
    print("  pass  a changed, added or missing file inside the app stops the start")

    # The server fails or is killed: the app keeps why, in one small private file.
    log = data / "map-trial/server-errors.log"
    assert not log.exists(), "a normal end wrote an error file"
    secret = "words of a message"
    failing = Path(root).resolve() / "failing.app"
    shutil.copytree(built, failing, symlinks=True)
    bundled = failing / sealed / "config/wolfmux/map/server.py"
    marker = "def prepare_server("
    text = bundled.read_text()
    assert text.count(marker) == 1
    bundled.write_text(text.replace(marker, f"""def prepare_server(*_all, **_named):
    for number in range(3000):
        print("noise", number, file=sys.stderr)
    worker = Thread(target=lambda: [][{secret!r}])
    worker.start()
    worker.join()
    raise ValueError({secret!r})


def _unused("""))
    subprocess.run(["codesign", "--force", "--sign", "-", failing], check=True, capture_output=True)
    log.symlink_to(planted)
    said = app(home, trial=failing)
    assert f"The map has stopped. Quit Wolfmux Map and open it again. What the server said last is in {log}." in said, said
    kept = log.read_text()
    assert not planted.exists() and not log.is_symlink() and log.stat().st_mode & 0o777 == 0o600
    assert log.stat().st_size < 9000 and "exit code 1" in kept.splitlines()[0], kept[:200]
    assert "ValueError at server.py:" in kept and "TypeError at threading.py:" in kept, kept[-600:]
    assert secret not in kept and "Traceback" not in kept, kept[-600:]
    print("  pass  when the server fails, the app names a small private file with the cause and no message text")

    # build.sh compares with the installed store format, and does not go on without it.
    def build(home, **extra):
        done = subprocess.run(["bash", source / "app/build.sh"], capture_output=True, text=True, timeout=120,
                              env={**os.environ, "HOME": str(home), **extra})
        return done.returncode, done.stdout, done.stderr
    before = (built / "Contents/Info.plist").stat().st_ino
    # A mistyped --release must not end as a trial build that says all is well.
    asked = Path(root).resolve() / "asked"
    asked.mkdir()
    for wrong in (["--relase", asked], ["--check", "--release", asked], ["--release", asked, "more"],
                  ["--release"], ["--check", "more"], [""], [asked]):
        done = subprocess.run(["bash", source / "app/build.sh", *wrong], capture_output=True, text=True, timeout=120)
        assert done.returncode == 64 and "usage:" in done.stderr and not done.stdout, (wrong, done)
        assert not list(asked.iterdir()) and (built / "Contents/Info.plist").stat().st_ino == before, wrong
    print("  pass  the build refuses arguments it does not know, and builds nothing")
    other_home = Path(root).resolve() / "build-home"
    other_home.mkdir()
    assert build(other_home)[0] == 1 and "is unknown. No trial app." in build(other_home)[2]
    (other_home / ".config").mkdir()
    (other_home / ".config/wolfmux").symlink_to(other_home / "gone")
    assert build(other_home)[0] == 1 and "is unknown. No trial app." in build(other_home)[2]
    installed_store = other_home / "gone/lib/store.sh"
    installed_store.parent.mkdir(parents=True)
    shutil.copy(repo / "config/wolfmux/lib/store.sh", installed_store)
    installed_store.chmod(0)
    assert build(other_home)[0] == 1 and "is unknown. No trial app." in build(other_home)[2]
    installed_store.chmod(0o600)
    installed_store.write_text(installed_store.read_text() + '\n_STORE_V4_STEPS="\nUPDATE meta SET schema_version=4;\n"\n')
    code, _, why = build(other_home)
    assert code == 1 and "is not the one of the installed Wolfmux" in why, why
    shutil.copy(repo / "config/wolfmux/lib/store.sh", installed_store)
    tools = Path(root).resolve() / "tools"
    tools.mkdir()
    git = shutil.which("git")
    write(tools / "git", f"#!/bin/bash\ncase \"$*\" in *' status '*) exit 1 ;; esac\nexec '{git}' \"$@\"\n")
    code, _, why = build(other_home, PATH=f"{tools}:{os.environ['PATH']}")
    assert code == 1 and "git cannot say which commit" in why, why
    assert (built / "Contents/Info.plist").stat().st_ino == before, "a refused build changed the app"
    print("  pass  the build stops without a readable installed store format, and when git fails")

    same = source / "app/same-store-format.sh"
    store = repo / "config/wolfmux/lib/store.sh"
    other = Path(root) / "store.sh"
    text = store.read_text()
    for change, expected in (
        (text + "\n# another comment\n", 0),
        (text.replace("ALTER TABLE msg ADD COLUMN task_id INTEGER;", "ALTER TABLE msg ADD COLUMN task_id TEXT;"), 1),
        (text.replace("CREATE TABLE IF NOT EXISTS msg(\n", "CREATE TABLE IF NOT EXISTS msg(\n  extra TEXT,\n"), 1),
        (text + '\n_STORE_V4_STEPS="\nUPDATE meta SET schema_version=4;\n"\n', 1),
    ):
        other.write_text(change)
        assert subprocess.run([same, store, other]).returncode == expected, expected
        assert subprocess.run([same, other, store]).returncode == expected, expected
    print("  pass  the build stops when its store format is not the installed one")

said, problem = links.communicate(timeout=240)
assert links.returncode == 0, (said, problem)
assert said.splitlines() == ["opened 3", "refused 49", "scripts 37"], said
print("  pass  a click opens a pull request in the browser; 49 other addresses and 36 ways without a matching press do not")
PY
bash "$REPO/tests/map-app-touch.sh" --built
bash "$REPO/tests/map-app-settings.sh" --built

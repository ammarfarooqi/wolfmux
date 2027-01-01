#!/bin/bash
# The Mac app's switch "Let me type into agents": who can turn it on, and which saved choice counts.
# Throwaway homes only. No proof is asked for: the one of the person is made up.
#   map-standing.sh             everything; the part with the app needs macOS and swiftc
#   map-standing.sh --built     the same with the app and map-check that are already built
set -eu

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
app=1
if [ "$(uname -s)" != Darwin ] || ! command -v swiftc >/dev/null 2>&1; then
  app=0
elif [ "${1:-}" != --built ]; then
  bash "$REPO/config/wolfmux/map/app/build.sh" --check >/dev/null
fi
# On a Mac always with Apple's python3. It runs as a signed Python.app, so this test itself is the signed foreign app
# that must not pass as ours. The bundle of another python3 may be broken, and then it is refused for that alone.
python=python3
[ "$(uname -s)" != Darwin ] || python="${MAP_STANDING_PYTHON:-/usr/bin/python3}"  # Another one only by hand.
"$python" -B - "$REPO" "$app" <<'PY'
import json
import os
from pathlib import Path
import shutil
import socket
import stat
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor

repo = Path(sys.argv[1])
source = repo / "config/wolfmux/map"
sys.path.insert(0, str(source))
from term_grant import Grant  # noqa: E402
import term_standing  # noqa: E402
from term_standing import BAD_RECORD, NOT_REMOVED, NOT_SAVED, NOT_THE_APP, Standing, StandingProblem, app_behind  # noqa: E402

HOST = "wolfmux-map.app"
APP = "/Made up.app"


def passed(text):
    print(f"  pass  {text}")


class Server:
    """The real server.py on a channel. Its parent is this test, which is no app."""

    def __init__(self, home):
        self.data = home / ".wolfmux"
        self.data.mkdir(parents=True, exist_ok=True)
        self.channel, theirs = socket.socketpair(socket.AF_UNIX, socket.SOCK_STREAM)
        self.child = subprocess.Popen(
            [sys.executable, "-B", source / "server.py", "--inherited-socket", "--socket", home / "no-tmux", "--",
             self.data, repo / "bin/teamctl"],
            stdin=theirs, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            env={"HOME": str(home), "PATH": os.environ["PATH"]})
        theirs.close()

    def __enter__(self):
        return self

    def __exit__(self, *_):
        self.channel.close()
        try:
            self.child.wait(15)
        finally:
            self.child.kill()
            self.child.wait()

    def ask(self, mark, method, target, headers=(), body=b""):
        """The status and the body, or None when the server hangs up without a word."""
        ours, theirs = socket.socketpair(socket.AF_UNIX, socket.SOCK_STREAM)
        with ours:
            ours.settimeout(15)
            with theirs:
                socket.send_fds(self.channel, [mark], [theirs.fileno()])
                lines = [f"{method} {target} HTTP/1.0", f"Host: {HOST}", *headers, f"Content-Length: {len(body)}", "", ""]
                try:
                    ours.sendall("\r\n".join(lines).encode() + body)
                    if mark not in (b"r", b"n"):
                        self.switch()  # Its answer comes after the server has dealt with this one.
                        theirs.close()
                    raw = ours.recv(65536)
                except (BrokenPipeError, ConnectionResetError):
                    return None
            while chunk := ours.recv(65536):
                raw += chunk
        if not raw:
            return None
        head, _, content = raw.partition(b"\r\n\r\n")
        return int(head.split()[1]), content

    def switch(self):
        status, body = self.ask(b"n", "GET", "/typing")
        assert status == 200, body
        return json.loads(body)


def check_the_page_cannot_turn_it_on(root):
    off = {"on": False, "since": None, "problem": None}
    own = ("Sec-Fetch-Site: same-origin", f"Origin: http://{HOST}", "Content-Type: application/json", "X-Map-Person: 1")
    with Server(root / "page") as server:
        assert server.switch() == off
        paths = ("/typing", "/typing?x=1", "//typing", "/%74yping", "/api/typing", "/api/term/typing", "/api/term/on",
                 "/api/term/standing", f"http://{HOST}/typing", "/api/term/../../typing")
        for path in paths:
            for method in ("GET", "POST", "PUT", "n"):
                answer = server.ask(b"r", method, path, own, b'{"on": true}')
                assert answer is None or answer[0] >= 400, (method, path, answer)
        status, body = server.ask(b"r", "POST", "/api/term/session", own, b"{}")
        assert status == 403 and json.loads(body)["error"] == "grant", body
        assert server.ask(b"r", "POST", "/api/term/off", own, b"{}")[0] == 200  # The page may turn it off.
        assert server.switch() == off
        passed("no path, method or header of the page reaches the switch, and no session comes while it is off")

        for mark in (b"x", b"N", b"R", b"\0", b"\xff"):
            assert server.ask(mark, "POST", "/typing", own, b'{"on": true}') is None, mark
        assert server.switch() == off and server.child.poll() is None
        passed("a request with an unknown mark gets no answer, and the server goes on")

        for body in (b"", b"{}", b"[]", b"no", b'{"on": "yes"}', b'{"on": true, "more": 1}', b" " * 100, b"[" * 60):
            assert server.ask(b"n", "POST", "/typing", (), body)[0] == 400, body
        assert server.ask(b"n", "POST", "/", (), b'{"on": true}')[0] == 400
        assert server.ask(b"n", "GET", "/api/snapshot")[0] == 404
        passed("the app's own way takes the switch and nothing else")

        status, body = server.ask(b"n", "POST", "/typing", (), b'{"on": true}')
        assert (status, json.loads(body)["text"]) == (409, NOT_THE_APP), body
        assert server.switch()["on"] is False and not list(server.data.rglob("typing-right*"))
        passed("a server that no app started refuses to turn it on, and saves nothing")


class Folder:
    """A switch over a folder of its own, with a made-up answer about the app."""

    def __init__(self, root, name, app=APP):
        self.root, self.app = root / name, app
        self.folder, self.data = self.root / "map", self.root / "data"
        self.folder.mkdir(parents=True)
        self.data.mkdir()
        self.path = self.folder / term_standing.RECORD_NAME

    def start(self):
        self.ends = []
        self.grant = Grant(self.ends.append)
        standing = Standing(self.folder, self.data, None, self.grant, app=lambda _: self.app)
        standing.restore()
        return standing

    def assert_off(self, problem, why):
        standing = self.start()
        assert standing.state() == {"on": False, "since": None, "problem": problem}, (why, standing.state())
        assert self.grant.session() is None, why


def check_only_a_whole_record_counts(root):
    good = Folder(root, "good")
    good.assert_off(None, "no record")
    good.start().turn_on()
    record, info = json.loads(good.path.read_text()), good.path.lstat()
    assert record == {"version": 1, "purpose": "type-into-agents", "data": os.path.realpath(good.data), "uid": os.getuid(),
                      "app": APP, "since": record["since"]}, record
    assert stat.S_IMODE(info.st_mode) == 0o600 and os.listdir(good.folder) == [good.path.name]
    assert good.start().state() == {"on": True, "since": record["since"], "problem": None}
    assert good.grant.session()["standing"] is True
    passed("a record as the server wrote it turns the switch on at the next start")

    texts = [json.dumps({**record, name: value}) for name, value in (
        ("version", 2), ("version", "1"), ("purpose", "other"), ("data", str(root)), ("uid", os.getuid() + 1),
        ("app", "/Other.app"), ("since", None), ("since", "1"), ("since", True), ("since", 1.5), ("more", 1))]
    texts += [json.dumps({key: value for key, value in record.items() if key != name}) for name in record]
    texts += ["", "no", "[]", "null", "1", "[" * 5000, '"' + "x" * 9000 + '"', json.dumps(record) + " x"]
    for text in texts:
        good.path.write_text(text)
        good.assert_off(BAD_RECORD, text[:200])
    good.path.write_bytes(b"\xff\xfe{}")
    good.assert_off(BAD_RECORD, "not text")
    passed("a record that is wrong in any one field, not whole or not JSON is off, and says so")

    good.path.write_text(json.dumps(record))
    for mode in (0o644, 0o660, 0o400, 0o700):
        good.path.chmod(mode)
        good.assert_off(BAD_RECORD, oct(mode))
    good.path.chmod(0o600)
    assert good.start().state()["on"], "the good record no longer counts"
    second = good.folder / "second"
    os.link(good.path, second)
    good.assert_off(BAD_RECORD, "hard link")
    good.path.unlink()
    good.path.symlink_to(second)
    good.assert_off(BAD_RECORD, "link")
    good.path.unlink()
    os.mkfifo(good.path, 0o600)
    good.assert_off(BAD_RECORD, "pipe")
    good.path.unlink()
    good.path.mkdir(0o600)
    good.assert_off(BAD_RECORD, "folder")
    good.path.rmdir()
    second.rename(good.path)
    assert good.start().state()["on"]
    good.app = None
    good.assert_off(NOT_THE_APP, "no app")
    good.app = "/Other.app"
    good.assert_off(BAD_RECORD, "another app")
    passed("a link, a second name, another mode, a pipe, a folder or another app is off, and says so")


def check_what_cannot_be_saved_or_removed(root):
    kept = Folder(root, "kept")
    standing = kept.start()
    kept.folder.chmod(0o500)
    try:
        try:
            standing.turn_on()
            raise SystemExit("a choice that was not saved is on")
        except StandingProblem as problem:
            assert str(problem) == NOT_SAVED
        assert not standing.state()["on"] and kept.grant.session() is None
        kept.folder.chmod(0o700)
        standing.turn_on()
        assert kept.grant.session()["standing"] is True
        kept.ends.clear()
        kept.folder.chmod(0o500)
        try:
            standing.turn_off()
            raise SystemExit("a record that is still there was not named")
        except StandingProblem as problem:
            assert str(problem) == NOT_REMOVED
        assert standing.state() == {"on": False, "since": None, "problem": NOT_REMOVED}
        assert kept.grant.session() is None and set(kept.ends) == {"locked"}
    finally:
        kept.folder.chmod(0o700)
    standing.turn_off()
    assert not kept.path.exists() and standing.state()["problem"] is None
    passed("what cannot be saved stays off; what cannot be removed is off at once, with a word about the next start")


def check_who_is_no_app(root):
    ours, theirs = socket.socketpair(socket.AF_UNIX, socket.SOCK_STREAM)
    with ours, theirs:
        assert app_behind(theirs) is None
    home = root / "no-app"
    with Server(home) as server:
        assert server.switch()["problem"] is None
        folder = next(path.parent for path in server.data.rglob("app.serving"))
        name = str(server.data.resolve())
    record = {"version": 1, "purpose": "type-into-agents", "data": name, "uid": os.getuid(), "app": APP, "since": 1}
    path = folder / term_standing.RECORD_NAME
    path.write_text(json.dumps(record))
    path.chmod(0o600)
    with Server(home) as server:
        assert server.switch() == {"on": False, "since": None, "problem": NOT_THE_APP}
        assert server.ask(b"n", "POST", "/typing", (), b'{"on": false}')[0] == 200 and not path.exists()
    passed("a good record does nothing for a server whose parent is no app, and off removes it")


def check_a_choice_made_through_another_app(root):
    """A record that names the app of this very parent, as the server once wrote it for Apple's Python.app."""
    app = Path(term_standing._program_of(os.getpid())).parents[2]
    if subprocess.run(["/usr/bin/codesign", "--verify", "--strict", app], capture_output=True).returncode != 0:
        assert "MAP_STANDING_PYTHON" in os.environ, app
        return print("  skip  the choice of another signed app: this python3 is no signed app")
    home = root / "other-app"
    with Server(home) as server:
        server.switch()  # It has started.
        folder = next(path.parent for path in server.data.rglob("app.serving"))
        name = str(server.data.resolve())
    record = {"version": 1, "purpose": "type-into-agents", "data": name, "uid": os.getuid(), "app": str(app), "since": 1}
    path = folder / term_standing.RECORD_NAME
    path.write_text(json.dumps(record))
    path.chmod(0o600)
    with Server(home) as server:
        assert server.switch() == {"on": False, "since": None, "problem": NOT_THE_APP}
    passed("a choice that another signed app saved does not turn it on at the next start of that app")


build = source / "app/build"


def check_the_rules_and_the_page(root):
    check = build / "map-check"
    done = subprocess.run([check, "--rules"], capture_output=True, text=True, timeout=30)
    assert done.stdout == "rules hold\n", done
    passed("only a fresh act in the front window of an open screen counts as the person; the page's own word is dropped")

    done = subprocess.run([check, build / "Wolfmux Map.app/Contents/Resources", source / "app/Checks/frames.js", "0",
                           root / "map.png"], capture_output=True, text=True, timeout=90)
    assert done.returncode == 0 and "person decides about keys\n" in done.stdout, done
    assert "the page can only ask\n" in done.stdout and "the page can only ask for the list\n" in done.stdout, done
    assert "the page can only ask for a terminal\n" in done.stdout, done
    assert "the page can only name an act\n" in done.stdout, done
    passed("the page can only ask: one press is one prompt, never two at once, and one screen opens after a slow yes")
    passed("in the app's page: no way to the switch, no key without the person, and no output behind a locked screen")


def check_the_app(root):
    """The app itself, with the check program as its main program."""
    app = root / "Wolfmux Map.app"
    shutil.copytree(build / "Wolfmux Map.app", app, symlinks=True)
    # As it was built: this copy gets another main program, and a signature of its own.
    subprocess.run([term_standing.CODESIGN, "--verify", "--strict", "-R", term_standing.OUR_APP, app], check=True, capture_output=True)
    program = app / "Contents/MacOS/Wolfmux Map"
    shutil.copy(build / "map-check", program)

    def sign(which, *more):
        subprocess.run(["codesign", "--force", "--sign", "-", "--options", "runtime", *more, which], check=True, capture_output=True)

    sign(app)
    home = root / "home"
    (home / ".wolfmux").mkdir(parents=True)

    def steps(*names, which=program):
        done = subprocess.run([which, "--switch", home, *names], capture_output=True, text=True, timeout=60)
        assert done.returncode == 0, done
        return done.stdout.splitlines()

    said = steps("locked", "state", "press", "state", "off")
    assert said == ["locked off It stays off: the Mac was locked meanwhile.", "state off -", "press on on", "state on -",
                    "off off -"], said
    passed("a lock during the prompt leaves it off; a press in the map turns it on at the real server")

    said = steps("state", "cancel", "wrong", "/api/term/session", "on", "state", "/api/term/session")
    assert said[:3] == ["state off -", "cancel off It stays off: you cancelled.",
                        "wrong off It stays off: Touch ID or the password was not accepted."], said
    assert said[3].startswith("/api/term/session 403 ") and said[4:6] == ["on on -", "state on -"], said
    assert said[6].startswith("/api/term/session 200 ") and '"standing": true' in said[6], said
    passed("a cancelled or refused proof leaves it off with one line; a proof turns it on in the real app")

    records = list(home.rglob(term_standing.RECORD_NAME))
    assert len(records) == 1 and json.loads(records[0].read_text())["app"] == str(app.resolve()), records
    said = steps("state", "/api/term/session")
    assert said[0] == "state on -" and '"standing": true' in said[1], said
    # A new build at the same place: another code hash, no new question.
    (app / "Contents/Resources/new-build").write_text("x")
    sign(app)
    assert steps("state") == ["state on -"]
    passed("it is still on after the app starts again, and after a new build in the same place")

    moved = root / "Moved.app"
    shutil.copytree(app, moved, symlinks=True)
    assert steps("state", which=moved / "Contents/MacOS/Wolfmux Map") == [f"state off {BAD_RECORD}"]
    assert steps("state") == ["state on -"]
    assert steps("off", "state") == ["off off -", "state off -"] and not records[0].exists()
    assert steps("state") == ["state off -"]
    passed("a copy of the app elsewhere starts with it off, and off stays off at the next start")

    # The same program in a whole, signed bundle that says it is another app.
    sign(moved, "--identifier", "dev.example.other")
    said = steps("on", "state", which=moved / "Contents/MacOS/Wolfmux Map")
    assert said == [f"on off {NOT_THE_APP}", "state off -"], said
    assert not list(home.rglob(term_standing.RECORD_NAME))
    passed("another signed app cannot turn it on, and saves nothing")


with tempfile.TemporaryDirectory(dir="/private/tmp" if sys.platform == "darwin" else None, prefix="map-") as made:
    root = Path(made).resolve()
    checks = [check_the_page_cannot_turn_it_on, check_only_a_whole_record_counts,
              check_what_cannot_be_saved_or_removed, check_who_is_no_app]
    if sys.platform == "darwin":
        checks += [check_a_choice_made_through_another_app]
    if sys.argv[2] == "1":
        checks += [check_the_rules_and_the_page, check_the_app]
    with ThreadPoolExecutor() as side_by_side:
        for done in [side_by_side.submit(check, root) for check in checks]:
            done.result()
    if sys.argv[2] != "1":
        print("  skip  the part with the app needs macOS and swiftc")
PY

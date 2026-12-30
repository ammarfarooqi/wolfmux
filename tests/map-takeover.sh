#!/bin/bash
# The Mac app opens while an older map still runs: its server asks that one to stop, waits for the
# lock and serves. Throwaway data folders only. The previous release comes from its tag in git.
set -eu

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/map-takeover.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
PREVIOUS=v1.30.1
if git -C "$REPO" rev-parse -q --verify "$PREVIOUS^{commit}" >/dev/null; then
  mkdir "$WORK/previous"
  git -C "$REPO" archive "$PREVIOUS" config/wolfmux bin | tar -x -C "$WORK/previous"
else
  echo "  skip  the tag $PREVIOUS is not in this clone: its server is not tried"
fi
python3 -B - "$REPO" "$WORK" <<'PY'
from concurrent.futures import ThreadPoolExecutor
import fcntl
import os
from pathlib import Path
import signal
import socket
import subprocess
import sys
import time

repo, work = Path(sys.argv[1]), Path(sys.argv[2]).resolve()
HOST = "wolfmux-map.app"
ANSWER_WITHIN = 20  # ServerCommand.answerWithin in the app.
children = []


def passed(what):
    print(f"  pass  {what}", flush=True)


def launch(tree, data, *options, **pipes):
    child = subprocess.Popen(
        [sys.executable, "-B", tree / "config/wolfmux/map/server.py", *options,
         "--socket", work / "no-tmux", "--", data, tree / "bin/teamctl"],
        stderr=subprocess.PIPE, env={"HOME": str(work), "PATH": os.environ["PATH"], "WOLFMUX_DATA": str(data)}, **pipes)
    children.append(child)
    return child


def app(data, *more, tree=repo):
    ours, theirs = socket.socketpair(socket.AF_UNIX, socket.SOCK_STREAM)
    with theirs:
        return launch(tree, data, "--inherited-socket", "--app-interface", "1", *more, stdin=theirs), ours


def browser(tree, data):
    child = launch(tree, data, "--port=0", "--no-open", stdin=subprocess.DEVNULL, stdout=subprocess.PIPE)
    assert child.stdout.readline().startswith(b"http://127.0.0.1:")
    return child


def background(tree, data):
    done = launch(tree, data, "--port=0", "--no-open", "--background", stdin=subprocess.DEVNULL, stdout=subprocess.PIPE)
    done.communicate(timeout=30)
    assert done.returncode == 0 and is_held(data)


def serves(channel):
    ours, theirs = socket.socketpair(socket.AF_UNIX, socket.SOCK_STREAM)
    with ours:
        ours.settimeout(ANSWER_WITHIN)
        try:
            with theirs:
                socket.send_fds(channel, [b"r"], [theirs.fileno()])
                ours.sendall(f"GET / HTTP/1.0\r\nHost: {HOST}\r\n\r\n".encode())
                return ours.recv(100).startswith(b"HTTP/1.0 200")
        except OSError:
            return False


def is_held(data):
    with (data / "map/server.lock").open() as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return True
    return False


def quits_clean(child, channel, data):
    channel.close()
    assert child.wait(15) == 5, child.returncode  # What a server that ran ends with, see APP_SERVER_ENDED.
    assert not is_held(data)
    assert not [name for name in ("stop", "app.serving", "endpoint.json") if (data / "map" / name).exists()]


def replaces(tree, kind, data):
    old = kind(tree, data)
    begun = time.monotonic()
    child, channel = app(data)
    assert serves(channel), child.communicate(timeout=20)
    assert time.monotonic() - begun < ANSWER_WITHIN
    assert (data / "map/app.serving").exists() and not (data / "map/stop").exists()
    assert not (data / "map/endpoint.json").exists()
    if old is not None:
        assert old.wait(5) == 0, old.returncode
    quits_clean(child, channel, data)


def maps_of_this_release():
    replaces(repo, browser, work / "browser")
    replaces(repo, background, work / "background")
    passed("the app's server replaces a map in the browser and one in the background, and leaves nothing behind")


def the_previous_release():
    previous = work / "previous"
    if previous.exists():
        replaces(previous, browser, work / "old-browser")
        replaces(previous, background, work / "old-background")
        data = work / "old-app"
        old, line = app(data, tree=previous)
        assert serves(line)
        child, channel = app(data)
        assert child.wait(ANSWER_WITHIN) == 3 and serves(line)
        child, channel = app(data, "--take-over")
        assert serves(channel) and old.wait(5) == 5
        quits_clean(child, channel, data)
        passed("it replaces the server of the previous release, and that release's app only when it is told to")


def another_app():
    data = work / "two-apps"
    first, line = app(data)
    assert serves(line)
    second, other = app(data)
    assert second.wait(ANSWER_WITHIN) == 3 and serves(line) and not (data / "map/stop").exists()
    assert (data / "map/app.serving").exists(), "the loser took the mark of the winner"
    second, other = app(data, "--take-over")
    assert serves(other) and first.wait(5) == 5
    quits_clean(second, other, data)
    passed("another open app is left alone, until the person asks for its place")


def deaf_server():
    # A stopped process holds the lock and hears nothing.
    data = work / "deaf"
    old = browser(repo, data)
    old.send_signal(signal.SIGSTOP)
    for more in ((), ("--take-over",)):
        begun = time.monotonic()
        child, channel = app(data, *more)
        out, err = child.communicate(timeout=ANSWER_WITHIN)
        assert child.returncode == 3 and b"Traceback" not in err, (child.returncode, err)
        assert time.monotonic() - begun < ANSWER_WITHIN - 5, "no time left for the app to say it"
        assert old.poll() is None, "the old server was signalled"
    old.send_signal(signal.SIGCONT)
    assert old.wait(10) == 0
    child, channel = app(data, "--take-over")
    assert serves(channel)
    quits_clean(child, channel, data)
    passed("a server that does not hear the request: a clear exit in time, no signal, and the next try works")


def hanging_start():
    # Somebody else is starting a map and does not get done.
    data = work / "launching"
    (data / "map").mkdir(parents=True, mode=0o700)
    data.chmod(0o700)
    held = os.open(data / "map/launch.lock", os.O_RDWR | os.O_CREAT, 0o600)
    fcntl.flock(held, fcntl.LOCK_EX)
    begun = time.monotonic()
    child, channel = app(data)
    assert child.wait(ANSWER_WITHIN) == 3 and time.monotonic() - begun < ANSWER_WITHIN - 5, child.returncode
    os.close(held)
    passed("a start of another map that hangs ends the wait in time too")


def race(number):
    data = work / f"race-{number}"
    old = browser(repo, data)
    apps = [app(data) for _ in range(2)]
    up = [serves(channel) for _, channel in apps]
    assert sorted(up) == [False, True], up
    loser, winner = apps[up.index(False)], apps[up.index(True)]
    assert loser[0].wait(5) == 3 and winner[0].poll() is None and old.wait(5) == 0
    assert (data / "map/app.serving").exists(), "the loser took the mark of the winner"
    quits_clean(*winner, data)


def other_commands():
    refused = subprocess.run([sys.executable, "-B", repo / "config/wolfmux/map/server.py", "--take-over", "--", work / "none", "t"],
                             capture_output=True, stdin=subprocess.DEVNULL)
    assert refused.returncode == 2 and not (work / "none").exists()
    passed("no other command can ask for it")


try:
    # Every one has its own data folder.
    with ThreadPoolExecutor() as pool:
        works = [pool.submit(work_of) for work_of in (
            maps_of_this_release, the_previous_release, another_app, deaf_server, hanging_start, other_commands)]
        races = [pool.submit(race, number) for number in range(4)]
        for done in races:
            done.result()
        passed("two apps that open at once over an old map leave exactly one server")
        for done in works:
            done.result()
finally:
    for child in children:
        if child.poll() is None:
            child.kill()
    for name in work.iterdir():  # A background map is no child of this test.
        if (name / "map").is_dir() and is_held(name):
            subprocess.run([sys.executable, "-B", repo / "config/wolfmux/map/server.py", "--stop", "--", name, "t"],
                           capture_output=True, stdin=subprocess.DEVNULL)
PY

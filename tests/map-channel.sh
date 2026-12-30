#!/bin/bash
# Drive the Map server over an inherited socket pair, as the Mac app does: every
# request brings its own socket, and there is no port, no key and no address file.
set -eu

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
python3 -B - "$REPO" <<'PY'
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
from threading import Thread
import time

repo = Path(sys.argv[1])
server_py = repo / "config/wolfmux/map/server.py"
HOST = "wolfmux-map.app"


def start(data, home):
    ours, theirs = socket.socketpair(socket.AF_UNIX, socket.SOCK_STREAM)
    environment = {"HOME": str(home), "PATH": os.environ["PATH"], "WOLFMUX_DATA": str(data)}
    child = subprocess.Popen(
        [sys.executable, "-B", str(server_py), "--inherited-socket", "--socket", str(home / "no-tmux"),
         str(data), str(repo / "bin/teamctl")],
        stdin=theirs, stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=environment,
    )
    theirs.close()
    return child, ours


def teamctl_map(data, home, *options):
    # What `teamctl map` runs (lib/map.sh). No tmux and no browser.
    return subprocess.run(
        [sys.executable, "-B", str(server_py), "--port=0", *options, "--", str(data), str(repo / "bin/teamctl")],
        stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=40,
        env={"HOME": str(home), "PATH": os.environ["PATH"], "WOLFMUX_DATA": str(data)},
    )


def browser_map(data, home):
    child = subprocess.Popen(
        [sys.executable, "-B", str(server_py), "--port=0", "--no-open", "--socket", str(home / "no-tmux"),
         "--", str(data), str(repo / "bin/teamctl")],
        stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
        env={"HOME": str(home), "PATH": os.environ["PATH"], "WOLFMUX_DATA": str(data)},
    )
    return child, child.stdout.readline()


def end(child, channel=None):
    if channel is not None:
        channel.close()
    if child.poll() is None:
        child.kill()
    child.communicate()


def ask(channel, target, method="GET", headers=(), body=b"", host=HOST):
    ours, theirs = socket.socketpair(socket.AF_UNIX, socket.SOCK_STREAM)
    with ours:
        ours.settimeout(15)
        # The server's end stays open here until the reply starts: a socket that is
        # only in flight can be collected by the system.
        with theirs:
            socket.send_fds(channel, [b"r"], [theirs.fileno()])
            lines = [f"{method} {target} HTTP/1.0", f"Host: {host}", *headers, "", ""]
            ours.sendall("\r\n".join(lines).encode() + body)
            raw = ours.recv(65536)
        while chunk := ours.recv(65536):
            raw += chunk
    head, _, content = raw.partition(b"\r\n\r\n")
    return int(head.split()[1]), head.decode("latin-1"), content


def children_ports(pid):
    # First the proof that lsof can see this process at all: an empty answer must mean "no port".
    everything = subprocess.run(["lsof", "-nP", "-a", "-p", str(pid)], capture_output=True, text=True)
    assert "server.lock" in everything.stdout, everything
    found = subprocess.run(["lsof", "-nP", "-a", "-p", str(pid), "-i"], capture_output=True, text=True)
    return found.stdout.strip()


with tempfile.TemporaryDirectory() as root:
    home = Path(root).resolve()
    data = home / "data"
    child, channel = start(data, home)
    try:
        status, head, body = ask(channel, "/")
        assert status == 200 and b"/assets/main.js" in body, status
        assert "Content-Security-Policy: default-src 'none'" in head
        assert ask(channel, "/assets/main.js")[0] == 200
        status, _, body = ask(channel, "/api/snapshot")
        assert status == 200 and "projects" in json.loads(body), (status, body)
        print("  pass  the page and the snapshot arrive over the inherited socket, without a key")

        assert ask(channel, "/api/snapshot", host="127.0.0.1")[0] == 403
        assert ask(channel, "/api/snapshot", headers=["Sec-Fetch-Site: cross-site"])[0] == 403
        assert ask(channel, "/api/session")[0] == 403
        assert ask(channel, "/api/send", "POST", ["Content-Length: 2"], b"{}")[0] == 403
        assert ask(channel, "/../server.py")[0] == 400
        assert ask(channel, "/api/snapshot", "PUT")[0] == 405
        own = ["Sec-Fetch-Site: same-origin"]
        assert "token" in json.loads(ask(channel, "/api/session", headers=own)[2])
        print("  pass  the host, site, path, method and page-token checks still hold")

        assert children_ports(child.pid) == "", children_ports(child.pid)
        assert not (data / "map/endpoint.json").exists()
        assert "key" not in " ".join(child.args).lower()  # What ps would show to every account.
        print("  pass  no port, no address file and no key in the process arguments")

        second, other = start(data, home)
        out, err = second.communicate(timeout=20)
        other.close()
        assert second.returncode == 3 and out == b"" and b"already running" in err, (second.returncode, err)
        assert ask(channel, "/")[0] == 200
        print("  pass  a second server for the same data folder steps back")

        mark = data / "map/app.serving"
        assert mark.stat().st_size == 0 and mark.stat().st_mode & 0o777 == 0o600
        for options in (["--no-open"], ["--no-open", "--port=47999"], ["--background", "--no-open"]):
            began = time.monotonic()
            said = teamctl_map(data, home, *options)
            assert said.returncode == 3 and said.stdout == "", (options, said)
            assert "the Mac app is serving the map" in said.stderr, said
            assert time.monotonic() - began < 4, "it waited for an address that never comes"
        assert child.poll() is None and not (data / "map/stop").exists()
        assert ask(channel, "/")[0] == 200
        print("  pass  teamctl map says that the Mac app is serving the map, and leaves it running")

        assert "waiting" in json.loads(ask(channel, "/api/commands", headers=own)[2])
        sent = [*own, "Content-Type: application/json", "Content-Length: 2"]
        assert ask(channel, "/api/commands", "POST", sent, b"{}")[0] == 403
        status, _, body = ask(channel, "/api/commands", "POST", [*sent, f"Origin: http://{HOST}"], b"{}")
        assert status == 400, (status, body)
        print("  pass  the commands endpoint answers the app, and only from its own page")

        channel.close()
        out, err = child.communicate(timeout=10)
        assert child.returncode == 0 and out == b"" and b"Traceback" not in err, (child.returncode, out, err)
        assert not mark.exists()
        print("  pass  the server ends when the app does, and takes its mark with it")
    finally:
        channel.close()
        if child.poll() is None:
            child.kill()
            child.wait()

    child, channel = start(data, home)
    try:
        assert ask(channel, "/")[0] == 200
        channel.sendall(b"r")  # a byte that brings no socket
        child.communicate(timeout=10)
        assert child.returncode == 0
        print("  pass  a message without a socket ends the server")
    finally:
        channel.close()
        if child.poll() is None:
            child.kill()
            child.wait()

    child, channel = start(data, home)
    try:
        assert ask(channel, "/")[0] == 200
        stopped = teamctl_map(data, home, "--stop")
        assert stopped.returncode == 0 and "stopped" in stopped.stdout, stopped
        assert child.wait(10) == 0 and not mark.exists()
        print("  pass  teamctl map --stop ends the app's server")
    finally:
        end(child, channel)

    child, channel = start(data, home)
    try:
        assert ask(channel, "/")[0] == 200
        child.kill()
        child.wait()
        assert mark.exists(), "the crash must leave a mark for this test"
    finally:
        end(child, channel)
    browser, url = browser_map(data, home)
    try:
        assert url.startswith("http://127.0.0.1:"), url
        assert not mark.exists()
        again = teamctl_map(data, home, "--no-open")
        assert again.returncode == 0 and again.stdout == url, again
        print("  pass  a mark left by a crash does not hold up the browser map")

        child, channel = start(data, home)
        out, err = child.communicate(timeout=20)
        channel.close()
        assert child.returncode == 3 and b"already running" in err, (child.returncode, err)
        assert browser.poll() is None and not mark.exists()
        again = teamctl_map(data, home, "--no-open")
        assert again.returncode == 0 and again.stdout == url, again
        print("  pass  the app's server steps back for a running browser map, and leaves no mark")
    finally:
        browser.terminate()
        end(browser)

    mark.touch(mode=0o600)
    child, channel = start(data, home)
    try:
        assert ask(channel, "/")[0] == 200 and mark.exists()
        print("  pass  the app starts over the mark of its own crash")
    finally:
        end(child, channel)

    # prefix W runs this line through sh. Stand-ins for teamctl and tmux show what the person reads.
    line = next(text for text in (repo / "config/wolfmux/tmux.conf").read_text().splitlines()
                if text.startswith("bind W run-shell -b '"))
    line = line.split("'", 1)[1].rsplit("'", 1)[0]
    line = line.replace("#{?@wolfmux_teamctl,#{q:@wolfmux_teamctl},teamctl}", "teamctl")
    line = line.replace("#{q:socket_path}", "socket").replace("#{q:client_name}", "client")
    assert "#{" not in line, line
    tools = home / "tools"
    tools.mkdir()
    for name, text in (("teamctl", "exit $MAP_EXIT"), ("tmux", 'for last; do :; done; echo "$last"')):
        (tools / name).write_text(f"#!/bin/sh\n{text}\n")
        (tools / name).chmod(0o755)
    for code, words in (("0", ""), ("3", "The Mac app is serving the map.\n"), ("1", "Wolfmux Map could not open.\n")):
        shown = subprocess.run(["/bin/sh", "-c", line], capture_output=True, text=True, timeout=10,
                               env={"PATH": f"{tools}:/usr/bin:/bin", "MAP_EXIT": code})
        assert shown.stdout == words and shown.stderr == "", (code, shown)
    print("  pass  prefix W says that the Mac app is serving the map")

    plain = subprocess.run(
        [sys.executable, "-B", str(server_py), "--inherited-socket", str(data), "teamctl"],
        stdin=subprocess.DEVNULL, capture_output=True, timeout=20,
    )
    assert plain.returncode == 1 and b"Traceback" not in plain.stderr
    print("  pass  without an inherited socket it refuses to start")

# The app's own check (app/Checks) runs on a made-up server. Its stand-in for the terminals has to
# fit the calls of the real server, or the check says that a page which left is still there.
sys.path[:0] = [str(repo / "config/wolfmux/map"), str(repo / "config/wolfmux/map/app/Resources")]
from made_up_server import MadeUpFeed, MadeUpTerminals, NoFolder  # noqa: E402
from server import ChannelServer  # noqa: E402

app, inherited = socket.socketpair(socket.AF_UNIX, socket.SOCK_STREAM)
with app, ChannelServer(inherited, MadeUpFeed(), {}) as made_up:
    made_up.terminals = MadeUpTerminals()
    made_up.register(NoFolder())
    Thread(target=made_up.serve_forever, daemon=True).start()
    ours, theirs = socket.socketpair(socket.AF_UNIX, socket.SOCK_STREAM)
    with ours, theirs:
        ours.settimeout(15)
        socket.send_fds(app, [b"r"], [theirs.fileno()])
        ours.sendall(f"GET /api/term/made-up/out HTTP/1.0\r\nHost: {HOST}\r\n"
                     "Sec-Fetch-Site: same-origin\r\nX-Map-Term: made-up-right\r\n\r\n".encode())
        raw = b""
        while not raw.endswith(b"first"):
            chunk = ours.recv(65536)
            assert chunk, raw
            raw += chunk
        assert not made_up.terminals.left
    deadline = time.monotonic() + 15
    while not made_up.terminals.left and time.monotonic() < deadline:
        time.sleep(0.05)
    made_up.shutdown()
    assert made_up.terminals.left, "the made-up server did not see that the page left its terminal"
print("  pass  the made-up server of the app's check sees that the page left a terminal")
PY

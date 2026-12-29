#!/bin/bash
# map.sh — exercise teamctl map through a loopback socket with a temporary
# configuration, web directory, and feed. No Wolfmux store or tmux server is used.
set -eu

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
python3 -B - "$REPO" <<'PY'
from contextlib import contextmanager, redirect_stderr
import http.client
import importlib.util
import io
import json
import os
from pathlib import Path
import select
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
from threading import Thread
import time
from unittest.mock import patch
from urllib.parse import urlencode, urlsplit


# A script's background job inherits an ignored SIGINT and would pass that on to
# the servers under test. With a handler here, they start with the default.
signal.signal(signal.SIGINT, signal.default_int_handler)

repo = Path(sys.argv[1])
source = repo / "config/wolfmux"
teamctl = repo / "bin/teamctl"
KEY_HEADER = "X-Wolfmux-Map-Key"


def request(port, target, method="GET", headers=None, key=None):
    connection = http.client.HTTPConnection("127.0.0.1", port, timeout=5)
    try:
        if headers is None:
            connection.request(method, target, headers={KEY_HEADER: key} if key else {})
        else:
            connection.putrequest(method, target, skip_host=True)
            for name, value in headers:
                connection.putheader(name, value)
            connection.endheaders()
        response = connection.getresponse()
        assert response.getheader("X-Content-Type-Options") == "nosniff"
        assert response.getheader("Referrer-Policy") == "no-referrer"
        assert response.getheader("Cache-Control") == "no-store"
        assert response.getheader("Access-Control-Allow-Origin") is None
        csp = response.getheader("Content-Security-Policy")
        assert csp is not None
        assert set(csp.split("; ")) == {
            "default-src 'none'", "script-src 'self'", "style-src 'self'",
            "img-src 'self'", "font-src 'self'", "connect-src 'self'",
            "frame-ancestors 'none'",
        }
        return response.status, response.headers, response.read()
    finally:
        connection.close()


def load_server(path):
    spec = importlib.util.spec_from_file_location("map_server", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


@contextmanager
def listen(module):
    with module.MapServer(0, None, {"index.html": ("text/html", b"ok")}) as listener:
        thread = Thread(target=listener.serve_forever)
        thread.start()
        try:
            yield listener
        finally:
            listener.shutdown()
            thread.join()


def was_closed(connection, seconds):
    connection.settimeout(seconds)
    try:
        return connection.recv(1) == b""
    except ConnectionError:
        return True
    except socket.timeout:  # TimeoutError only since Python 3.10
        return False


def is_alive(pid):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    return True


@contextmanager
def serve(directory, env, *args):
    with subprocess.Popen(
        [teamctl, "map", *args], cwd=directory, env=env,
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
    ) as process:
        try:
            assert select.select([process.stdout], [], [], 10)[0], "server address timed out"
            url = process.stdout.readline().strip()
            address = urlsplit(url)
            assert address.scheme == "http" and address.hostname == "127.0.0.1"
            assert address.port and address.path == "/" and not address.query
            assert address.fragment.startswith("key=")
            key = address.fragment[len("key="):]
            assert len(key) >= 43, "the access key holds 32 random bytes"
            yield address.port, key
        finally:
            if process.poll() is None:
                process.send_signal(signal.SIGINT)
            try:
                stdout, stderr = process.communicate(timeout=5)
            except subprocess.TimeoutExpired:
                process.kill()
                process.communicate()
                raise
            assert process.returncode == 0, (process.returncode, stdout, stderr)
            hint = "" if "--no-open" in args else f"teamctl map: open this address in your browser: {url}\n"
            assert stderr == hint, stderr


with tempfile.TemporaryDirectory(prefix="wolfmux-map-test-") as temporary:
    root = Path(temporary)
    conf = root / "config"
    home = root / "home"
    home.mkdir()
    map_dir = conf / "map"
    web = map_dir / "web"
    web.mkdir(parents=True)
    shutil.copytree(source / "lib", conf / "lib")
    shutil.copytree(source / "help", conf / "help")
    shutil.copy(source / "map/server.py", map_dir)
    (web / "index.html").write_text("<!doctype html><title>Map test</title>")
    (web / "module.mjs").write_text("export const pilot = true;")
    developer_files = (
        "ui/dev/index.html", "ui/dev/check.cjs", "scene/dev.mjs", "ui/tool.cjs", "ui/model.test.mjs",
    )
    public_files = ("ui/model.mjs", "ui/device.mjs")
    for name in developer_files + public_files:
        (web / name).parent.mkdir(parents=True, exist_ok=True)
        (web / name).write_text("fixture")
    (map_dir / "private.txt").write_text("Private fixture")
    (web / "symlink.txt").symlink_to(map_dir / "private.txt")
    (web / "linked").symlink_to(map_dir, target_is_directory=True)
    (map_dir / "feed.py").write_text("""
class Feed:
    def __init__(self, data_dir, teamctl):
        self.data_dir = data_dir

    def snapshot(self):
        return {
            "at": "2026-12-29T00:00:00Z", "stale_seconds": 0,
            "problems": [], "projects": [], "trouble": [],
        }

    def events(self, after):
        if after == "broken":
            raise RuntimeError(self.data_dir + "/sensitive-path")
        if after == "invalid":
            raise ValueError("sensitive cursor details")
        return {"cursor": after if after is not None else "initial", "events": []}

    def close(self):
        pass
""")
    browser = root / "browser"
    browser.write_text('#!/bin/sh\nprintf "%s\\n" "$1" >"$MAP_BROWSER_LOG"\n')
    browser.chmod(0o700)
    browser_log = root / "browser.log"
    env = {
        "HOME": str(home),
        "PATH": os.environ["PATH"],
        "WOLFMUX_HOME": str(conf),
        "WOLFMUX_DATA": str(root / "data"),
        "WOLFMUX_TMUX_SOCKET": f"wolfmux-map-test-{os.getpid()}",
        "NO_COLOR": "1",
        "BROWSER": str(browser),
        "MAP_BROWSER_LOG": str(browser_log),
    }

    server_module = load_server(map_dir / "server.py")
    with server_module.MapServer(0, None, {}) as listener:
        assert listener.socket.family == socket.AF_INET
        assert listener.socket.getsockname()[0] == "127.0.0.1"
    print("  pass  the server binds IPv4 loopback only")

    server_module.REQUEST_DEADLINE = 1
    with listen(server_module) as listener:
        with socket.create_connection(("127.0.0.1", listener.server_port)) as drip:
            started = time.monotonic()
            closed = False
            while not closed and time.monotonic() - started < 4:
                try:
                    drip.sendall(b"G")
                except OSError:
                    closed = True
                else:
                    closed = was_closed(drip, 0.2)
            assert closed, "a client that sends a byte now and then holds its thread"
        assert request(listener.server_port, "/")[0] == 200
    print("  pass  one deadline covers a whole request")

    server_module.REQUEST_DEADLINE = 30
    with listen(server_module) as listener:
        held = [socket.create_connection(("127.0.0.1", listener.server_port)) for _ in range(64)]
        try:
            with socket.create_connection(("127.0.0.1", listener.server_port)) as extra:
                assert was_closed(extra, 2), "connection 65 was accepted"
            assert not was_closed(held[0], 0.1)
        finally:
            for connection in held:
                connection.close()
        deadline = time.monotonic() + 5
        while True:
            try:
                assert request(listener.server_port, "/")[0] == 200
                break
            except (OSError, http.client.HTTPException):
                assert time.monotonic() < deadline, "slots were not released"
                time.sleep(0.05)
    print("  pass  at most 64 connections are open, and closed ones free their slot")

    with serve(root, env, "--no-open") as (port, key):
        host = [("Host", f"localhost:{port}")]
        status, headers, page = request(port, "/", headers=host)
        assert status == 200 and page == (web / "index.html").read_bytes()
        status, headers, body = request(port, "/", method="HEAD")
        assert status == 200 and int(headers["Content-Length"]) == len(page) and not body
        status, headers, body = request(port, "/assets/module.mjs")
        assert status == 200 and headers["Content-Type"].startswith("text/javascript")
        assert body == b"export const pilot = true;"
        (web / "late.css").touch()
        for path in ("/assets/late.css", "/assets/symlink.txt", "/assets/linked/private.txt"):
            assert request(port, path)[0] == 404, path
        print("  pass  GET and HEAD serve only files on the startup allow-list")
        for name in public_files:
            assert request(port, f"/assets/{name}")[0] == 200, name
        for name in developer_files:
            assert request(port, f"/assets/{name}")[0] == 404, name
        print("  pass  developer files are not served")

        for method in ("POST", "PUT", "PATCH", "DELETE", "CONNECT", "OPTIONS", "TRACE", "CUSTOM"):
            status, headers, _ = request(port, "/", method=method)
            assert status == 405 and headers["Allow"] == "GET, HEAD", method
        for target in (
            "/assets/../private.txt", "/assets/./index.html", "/assets/%2e%2E/private.txt",
            "/assets/..%2fprivate.txt", "/assets/%2E%2E%5cprivate.txt",
            "/assets/%252e%252e%252fprivate.txt", "/assets/..\\private.txt",
            "//assets/index.html", "/%2fassets/index.html", "/assets/%00index.html",
            "/assets/%FF", f"http://localhost:{port}/assets/index.html",
        ):
            assert request(port, target)[0] == 400, target
        print("  pass  other methods and unsafe path encodings are refused")

        for hosts in ([], [("Host", f"foreign.example:{port}")], [("Host", "localhost")], host * 2):
            assert request(port, "/", headers=hosts)[0] == 403, hosts
        keyed = host + [(KEY_HEADER, key)]
        for path in ("/api/snapshot", "/api/events", "/api/%73napshot"):
            for site in ("cross-site", "same-site", "", "unknown", "same-origin, same-site"):
                assert request(port, path, headers=keyed + [("Sec-Fetch-Site", site)])[0] == 403, site
        print("  pass  foreign, missing and duplicate hosts and API requests of other sites are refused")

        for path in ("/api/snapshot", "/api/events", "/api/%73napshot", "/api/absent"):
            for headers in (
                [], [(KEY_HEADER, "")], [(KEY_HEADER, "wrong")], [(KEY_HEADER, key[:-1])],
                [(KEY_HEADER, key + "x")], [(KEY_HEADER, "\xe9" * len(key))],
                [(KEY_HEADER, key), (KEY_HEADER, key)],
            ):
                status, _, body = request(port, path, headers=host + headers)
                assert status == 403 and json.loads(body) == {"error": "Forbidden"}, (path, headers)
            assert request(port, f"{path}?key={key}", headers=host)[0] == 403
        assert request(port, "/api/absent", key=key)[0] == 404
        print("  pass  the API needs exactly one correct key header; a key in the query does not count")

        for site in ("same-origin", "none"):
            status, _, body = request(port, "/api/snapshot", headers=keyed + [("Sec-Fetch-Site", site)])
            assert status == 200 and json.loads(body)["projects"] == [], site
        status, _, body = request(port, "/api/events", key=key)
        assert status == 200 and json.loads(body) == {"cursor": "initial", "events": []}
        cursor = "opaque=/+"
        status, _, body = request(port, "/api/events?" + urlencode({"after": cursor}), key=key)
        assert status == 200 and json.loads(body) == {"cursor": cursor, "events": []}
        status, _, body = request(port, "/api/events?after=broken", key=key)
        assert status == 500 and json.loads(body) == {"error": "Internal Server Error"}
        status, _, body = request(port, "/api/events?after=invalid", key=key)
        assert status == 400 and json.loads(body) == {"error": "Bad Request"}
        status, _, body = request(port, "/api/events?after=one&after=two", method="HEAD", key=key)
        assert status == 400 and not body
        print("  pass  API JSON, cursor forwarding, safe errors and response headers")

        occupied = subprocess.run(
            [teamctl, "map", "--no-open", "--port", str(port)],
            env=env, cwd=root, capture_output=True, text=True, timeout=10,
        )
        assert occupied.returncode == 1 and f"port {port} is already in use" in occupied.stderr
        assert not occupied.stdout and not browser_log.exists()
        print("  pass  occupied port message and --no-open")

    with serve(root, env, f"--port={port}") as (reopened_port, new_key):
        assert reopened_port == port and new_key != key
        assert request(port, "/api/snapshot", key=key)[0] == 403, "a restart voids the old key"
        time.sleep(0.5)
        assert not browser_log.exists(), "a BROWSER command got the key as an argument"
    print("  pass  Ctrl-C exits cleanly and a BROWSER command never gets the key")

    # Only this fake osascript runs here, never the real one or a browser.
    osascript = root / "osascript"
    osascript.write_text("""#!/bin/sh
{ printf '%s\\n' "$@"; env; } >"$0.public"
cat >"$0.stdin"
if [ -e "$0.hang" ]; then exec sleep 30; fi
if [ -e "$0.fail" ]; then echo "private detail" >&2; exit 1; fi
""")
    osascript.chmod(0o700)
    url = "http://127.0.0.1:1/#key=KEY-marker_7"

    # Only the hanging opener may reach its limit: a busy Mac can need seconds to start one.
    def open_with(platform="darwin", program=osascript, timeout=60, **extra):
        output = io.StringIO()
        for suffix in ("public", "stdin"):
            Path(f"{osascript}.{suffix}").unlink(missing_ok=True)
        with patch.dict(os.environ, extra), patch.object(server_module, "OSASCRIPT", str(program)), \
                patch.object(server_module, "OPEN_TIMEOUT", timeout), \
                patch.object(server_module.sys, "platform", platform), redirect_stderr(output):
            if not extra:
                os.environ.pop("BROWSER", None)
            server_module.BrowserOpener().open(url)
        return output.getvalue()

    assert open_with() == ""
    assert Path(f"{osascript}.stdin").read_text() == f'open location "{url}"\n'
    assert "KEY-marker" not in Path(f"{osascript}.public").read_text()
    print("  pass  macOS opens the URL without the key in an argument or the environment")

    fallback = f"teamctl map: open this address in your browser: {url}\n"
    for name, timeout in (("fail", 60), ("hang", 1)):
        flag = Path(f"{osascript}.{name}")
        flag.touch()
        assert open_with(timeout=timeout) == fallback, name
        flag.unlink()
    assert open_with(program=root / "absent") == fallback
    for options in ({"platform": "linux"}, {"BROWSER": str(browser)}):
        assert open_with(**options) == fallback, options
        assert not Path(f"{osascript}.stdin").exists() and not browser_log.exists(), options
    print("  pass  a failure, a timeout, BROWSER and other systems print the URL instead")

    # The opener hangs, ignores signals and has a child. sleeping-opener stands in for osascript.
    opener = root / "sleeping-opener"
    opener.write_text("""#!/bin/sh
trap '' TERM HUP INT
{ printf '%s\\n' "$@"; env; } >"$0.public"
cat >"$0.stdin"
sleep 30 &
echo "$! $$" >"$0.started"
mv "$0.started" "$0.pids"
wait
""")
    opener.chmod(0o700)
    launcher = """
import sys
sys.path.insert(0, sys.argv[1])
import server
server.OSASCRIPT = sys.argv[2]
sys.platform = "darwin"
sys.argv = ["map", "--", sys.argv[3], "unused"]
sys.exit(server.main())
"""
    opener_env = {name: value for name, value in env.items() if name != "BROWSER"}
    for signum in (signal.SIGTERM, signal.SIGHUP, signal.SIGINT):
        Path(f"{opener}.pids").unlink(missing_ok=True)
        with subprocess.Popen(
            [sys.executable, "-B", "-c", launcher, map_dir, opener, root], env=opener_env,
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
        ) as process:
            pids = []
            try:
                url = process.stdout.readline().strip()
                deadline = time.monotonic() + 5
                while not Path(f"{opener}.pids").exists():
                    assert time.monotonic() < deadline, "the opener fixture did not start"
                    time.sleep(0.02)
                pids = [int(pid) for pid in Path(f"{opener}.pids").read_text().split()]
                process.send_signal(signum)
                stdout, stderr = process.communicate(timeout=5)
                assert process.returncode == 0 and not stdout and not stderr, (signum.name, stderr)
                deadline = time.monotonic() + 2
                while any(map(is_alive, pids)) and time.monotonic() < deadline:
                    time.sleep(0.02)
                assert not any(map(is_alive, pids)), f"{signum.name} left the opener running"
                assert Path(f"{opener}.stdin").read_text() == f'open location "{url}"\n'
                assert url.partition("#key=")[2] not in Path(f"{opener}.public").read_text()
            finally:
                process.kill()
                for pid in filter(is_alive, pids):
                    os.kill(pid, signal.SIGKILL)
    print("  pass  TERM, HUP and INT leave no opener process, and it gets the key on stdin only")

    # The real feed with a dashboard that hangs: its whole process group must end.
    real = root / "real"
    real.mkdir()
    for name in ("server.py", "feed.py"):
        shutil.copy(source / "map" / name, real)
    hanging = root / "hanging-teamctl"
    hanging.write_text("""#!/bin/sh
trap '' TERM HUP INT
sleep 30 &
echo "$!" >> "$WOLFMUX_DATA/pids"
echo "$$" >> "$WOLFMUX_DATA/pids"
wait
""")
    hanging.chmod(0o700)
    for signum in (signal.SIGTERM, signal.SIGHUP, signal.SIGINT):
        data = root / f"data-{signum.name}"
        data.mkdir()
        with subprocess.Popen(
            [sys.executable, "-B", real / "server.py", "--no-open", "--", data, hanging],
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
        ) as process:
            pids = []
            try:
                address = urlsplit(process.stdout.readline().strip())
                key = address.fragment[len("key="):]
                assert request(address.port, "/api/snapshot", key=key)[0] == 200
                deadline = time.monotonic() + 5
                while len(pids) < 2:
                    assert time.monotonic() < deadline, "the dashboard fixture did not start"
                    time.sleep(0.02)
                    if (data / "pids").exists():
                        pids = [int(line) for line in (data / "pids").read_text().split()]
                process.send_signal(signum)
                stdout, stderr = process.communicate(timeout=5)
                assert process.returncode == 0 and not stderr, (signum.name, process.returncode, stderr)
                deadline = time.monotonic() + 2
                while any(map(is_alive, pids)) and time.monotonic() < deadline:
                    time.sleep(0.02)
                assert not any(map(is_alive, pids)), f"{signum.name} left the dashboard running"
            finally:
                process.kill()
                for pid in filter(is_alive, pids):
                    os.kill(pid, signal.SIGKILL)
    print("  pass  TERM, HUP and INT exit cleanly and leave no dashboard process")

    copy = root / "copy"
    copy.mkdir()
    for name in ("bin", "config", "claude", "codex"):
        shutil.copytree(repo / name, copy / name, symlinks=True)
    shutil.copy(repo / "install.sh", copy)
    shutil.copytree(web, copy / "config/wolfmux/map/web", dirs_exist_ok=True,
                    ignore=shutil.ignore_patterns("symlink.txt", "linked"))
    git = ["git", "-c", "user.name=t", "-c", "user.email=t@t"]
    for command in (["init", "-q"], ["add", "-A"], ["commit", "-qm", "base"]):
        subprocess.run(git + command, cwd=copy, env=env, check=True, capture_output=True)
    install_home = root / "install-home"
    # The installer only checks that tmux exists. This one reports no server.
    tools = root / "tools"
    tools.mkdir()
    (tools / "tmux").write_text("#!/bin/sh\nexit 1\n")
    (tools / "tmux").chmod(0o700)
    installed = subprocess.run(
        [copy / "install.sh", "--no-path", "--no-completion", "--no-claude-permissions",
         "--no-claude-commands", "--no-codex-rules", "--no-notifier-app"],
        env={**env, "PATH": f"{tools}:{env['PATH']}", "WOLFMUX_INSTALL_HOME": str(install_home),
             "WOLFMUX_LEGACY_SOCKET": f"wolfmux-map-test-old-{os.getpid()}"},
        capture_output=True, text=True, timeout=120,
    )
    assert installed.returncode == 0, installed.stderr
    installed_web = install_home / ".config/wolfmux/map/web"
    for name in public_files + ("index.html",):
        assert (installed_web / name).is_file(), name
    for name in developer_files:
        assert not (installed_web / name).exists(), name
    print("  pass  the install step leaves developer files out")

    usage = subprocess.run([teamctl, "map", "--help"], env=env, capture_output=True, text=True, timeout=10)
    assert "no change to store content" in usage.stdout and "time stamp" in usage.stdout, usage.stdout
    print("  pass  the help states the store limit")
PY

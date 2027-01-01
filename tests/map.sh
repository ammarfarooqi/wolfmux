#!/bin/bash
# map.sh — exercise teamctl map through a loopback socket with a temporary
# configuration, web directory, feed, and a private tmux server.
set -eu

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
map_python=python3
if [ "$(uname -s)" = Darwin ]; then
  map_python=/usr/bin/python3  # Use the Mac app's interpreter, even if PATH has a newer one.
fi
"$map_python" -I -B - "$REPO/config/wolfmux/map" <<'PY_IMPORTS'
from importlib import import_module
from pathlib import Path
import sys

folder = Path(sys.argv[1])
sys.path.insert(0, str(folder))
modules = sorted(folder.glob("*.py"))
for path in modules:
    import_module(path.stem)
print(f"  pass  Python {sys.version.split()[0]} imports all {len(modules)} Map modules")
PY_IMPORTS

web_tests=()
while IFS= read -r -d '' path; do
  web_tests+=("$path")
done < <(find "$REPO/config/wolfmux/map/web" -type f -name '*.test.mjs' -print0)
if command -v node >/dev/null 2>&1; then
  node --experimental-vm-modules --test "${web_tests[@]}"
else
  for path in "${web_tests[@]}"; do
    printf '  skip  %s needs Node.js\n' "${path#"$REPO/"}"
  done
fi
if [ -n "${WOLFMUX_PREVIEW_CHROMIUM:-}" ] && command -v node >/dev/null 2>&1; then
  node --experimental-websocket "$REPO/config/wolfmux/map/web/ui/dev/scene-lost-check.mjs"
else
  echo "  skip  the lost WebGL picture: needs Node.js and WOLFMUX_PREVIEW_CHROMIUM"
fi

python3 -B - "$REPO" <<'PY'
from contextlib import contextmanager, redirect_stderr
import hashlib
import http.client
from http.server import BaseHTTPRequestHandler, HTTPServer
import importlib.util
import io
import json
import os
from pathlib import Path
import pty
import select
import shutil
import signal
import socket
import stat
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
server_modules = (
    "server.py", "runtime.py", "touch.py", "live.py", "send.py", "rules.py", "asks.py",
    "commands.py", "chat.py", "threads.py", "request_card.py", "search.py", "schedules_read.py",
    "board.py", "hire.py", "hire_templates.py", "team_options.py",
    *(path.name for path in (source / "map").glob("term*.py")),
)
KEY_HEADER = "X-Wolfmux-Map-Key"
# Contract checks start with a fixed PATH. On Apple Silicon tmux is usually
# installed under Homebrew's prefix, which may be absent from that PATH.
tool_path = os.pathsep.join((os.environ["PATH"], "/opt/homebrew/bin", "/usr/local/bin"))
tmux_bin = shutil.which("tmux", path=tool_path)
assert tmux_bin, "tests/map.sh needs tmux for its private key-binding test"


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
            "frame-ancestors 'none'", "base-uri 'none'", "form-action 'none'",
        }
        return response.status, response.headers, response.read()
    finally:
        connection.close()


def load_server(path):
    spec = importlib.util.spec_from_file_location("map_server", path)
    module = importlib.util.module_from_spec(spec)
    with patch.object(sys, "path", [str(path.parent), *sys.path]):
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


def wait_until(predicate, reason, timeout=8):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if result := predicate():
            return result
        time.sleep(0.05)
    raise AssertionError(reason)


def observe_workers(source):
    return source.replace("    args = parser.parse_args()\n", """    args = parser.parse_args()
    for role, fd in (("supervisor", args.supervisor_fd), ("daemon", args.daemon_fd)):
        if fd is not None:
            (Path(args.data_dir) / f"test-{role}.pid").write_text(str(os.getpid()))
""")


def fixture_workers(data):
    return [int((data / f"test-{role}.pid").read_text()) for role in ("supervisor", "daemon")]


def verify_process_arguments(pids, key):
    try:
        arguments = subprocess.check_output(["ps", "-p", ",".join(map(str, pids)), "-o", "command="], text=True)
    except PermissionError:
        # The contract sandbox can deny execution of macOS ps. The standalone
        # suite still inspects the two actual processes, without listing others.
        print("        ps is unavailable in the contract sandbox")
        return
    assert "--supervisor-fd" in arguments and "--daemon-fd" in arguments
    assert key not in arguments


class ReflectProof(BaseHTTPRequestHandler):
    def do_HEAD(self):
        self.server.received = self.requestline + "\n" + str(self.headers)
        proof = self.headers["X-Wolfmux-Map-Proof"]
        self.send_response(200)
        self.send_header("X-Wolfmux-Map-Proof", proof.split(".")[1])
        self.end_headers()

    def log_message(self, *args):
        pass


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
    for name in server_modules:
        shutil.copy(source / "map" / name, map_dir)
    (map_dir / "steps.py").write_text("PRIVATE = None\n")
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
import fcntl
import os
from pathlib import Path
import stat

class StoreProblem(Exception):
    pass

def _store(path):
    raise StoreProblem("The fixture has no store")

def _team_dirs(path):
    return ()

class Feed:
    def __init__(self, data_dir, teamctl, socket_path=None):
        self.data_dir = data_dir
        self.socket_path = socket_path
        if os.environ.get("MAP_TEST_SCRATCH") == "1":
            import steps

            runtime = Path(data_dir) / "map"
            assert steps.PRIVATE == runtime
            assert stat.S_IMODE(runtime.stat().st_mode) == 0o700
            assert not (runtime / "git-abandoned").exists()
            with (runtime / "server.lock").open("r+") as lock:
                try:
                    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                except BlockingIOError:
                    pass
                else:
                    raise AssertionError("map startup did not hold its server lease")

    def snapshot(self):
        return {
            "at": "2026-12-29T00:00:00Z", "stale_seconds": 0,
            "problems": [], "projects": [], "trouble": [], "socket": self.socket_path,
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
        "PATH": tool_path,
        "WOLFMUX_HOME": str(conf),
        "WOLFMUX_DATA": str(root / "data"),
        "WOLFMUX_TMUX_SOCKET": f"wolfmux-map-test-{os.getpid()}",
        "NO_COLOR": "1",
        "BROWSER": str(browser),
        "MAP_BROWSER_LOG": str(browser_log),
    }

    server_module = load_server(map_dir / "server.py")
    scratch_data = root / "scratch-data"
    scratch = server_module.MapRuntime(scratch_data).directory
    abandoned = scratch / "git-abandoned"
    (abandoned / "objects").mkdir(parents=True)
    (abandoned / "HEAD").write_text("fixture")
    untouched = root / "untouched"
    untouched.mkdir()
    (untouched / "sentinel").write_text("preserve")
    (abandoned / "nested-link").symlink_to(untouched, target_is_directory=True)
    link = scratch / "git-linked"
    link.symlink_to(untouched, target_is_directory=True)
    (scratch / "git-file").write_text("keep file")
    (scratch / "unrelated").mkdir()
    scratch_env = {**env, "WOLFMUX_DATA": str(scratch_data), "MAP_TEST_SCRATCH": "1"}
    with serve(root, scratch_env, "--no-open"):
        assert not abandoned.exists()
        assert link.is_symlink() and link.resolve() == untouched.resolve()
        assert (untouched / "sentinel").read_text() == "preserve"
        assert (scratch / "git-file").read_text() == "keep file"
        assert (scratch / "unrelated").is_dir()
        active = scratch / "git-active"
        active.mkdir()
        reopened = subprocess.run([teamctl, "map", "--no-open"], env=scratch_env, cwd=root,
                                  capture_output=True, timeout=5)
        assert reopened.returncode == 0 and active.is_dir()
    print("  pass  locked startup configures private Steps scratch and skips links and other entries")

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
        reused = subprocess.run(
            [teamctl, "map", "--no-open"], env=env, cwd=root,
            capture_output=True, text=True, timeout=10,
        )
        assert reused.returncode == 0 and not reused.stderr
        assert urlsplit(reused.stdout.strip()).fragment == f"key={key}"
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
    for name in (*server_modules, "feed.py", "github.py", "github_answer.py", "steps.py",
                 "git_activity.py", "breaker.py", "breaker_settings.py", "breaker_state.py",
                 "breaker_transcript.py"):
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

    # Run the real binding with its own client and socket. The private copy of
    # osascript accepts stdin like the system tool and records only a digest.
    key_data = root / "key-data"
    key_runtime = server_module.MapRuntime(key_data)
    fake_key = "a" * 43
    with HTTPServer(("127.0.0.1", 0), ReflectProof) as foreign:
        foreign.timeout = 1
        thread = Thread(target=foreign.handle_request)
        thread.start()
        stale = {"port": foreign.server_port, "key": fake_key}
        assert not server_module.answering(stale), "a reflected proof authenticated the listener"
        thread.join(2)
        assert foreign.received.startswith("HEAD /api/ready ")
        assert fake_key not in foreign.received and KEY_HEADER not in foreign.received
        key_runtime.publish(stale)

        opener_digest = root / "key-opened"
        fail_opener = root / "fail-opener"
        opener_failed = root / "browser-refused"
        fake_opener = root / "mock-osascript"
        fake_opener.write_text(f"""#!{sys.executable}
import hashlib
from pathlib import Path
import sys
if Path({str(fail_opener)!r}).exists():
    Path({str(opener_failed)!r}).touch()
    sys.exit(1)
with open({str(opener_digest)!r}, "ab") as out:
    out.write(hashlib.sha256(sys.stdin.buffer.read()).hexdigest().encode() + b"\\n")
""")
        fake_opener.chmod(0o700)
        fixture_server = map_dir / "server.py"
        production_source = fixture_server.read_text()
        fixture_server.write_text(
            observe_workers(production_source)
            .replace('OSASCRIPT = "/usr/bin/osascript"', f'OSASCRIPT = {str(fake_opener)!r}')
            .replace('if sys.platform == "darwin" and not os.environ.get("BROWSER"):',
                     'if os.environ.get("BROWSER") == "fixture-osascript":')
        )
        tmux_socket = root / "private socket"
        tmux = [tmux_bin, "-S", tmux_socket]
        key_env = {**env, "WOLFMUX_DATA": str(key_data), "BROWSER": "fixture-osascript",
                   "MAP_TEST_SCRATCH": "1",
                   "TERM": "xterm-256color"}

        def tmux_call(*args, check=True):
            return subprocess.run(tmux + list(args), check=check, cwd=root, env=key_env,
                                  capture_output=True, text=True, timeout=5).stdout

        def digest_lines():
            return opener_digest.read_text().splitlines() if opener_digest.exists() else []

        def failure_message():
            log = tmux_call("show-messages", "-t", client_name)
            if any(line.endswith("Wolfmux Map could not open.") for line in log.splitlines()):
                return log
            return None

        def stop_map():
            return subprocess.run([teamctl, "map", "--stop"], cwd=root, env=key_env,
                                  capture_output=True, text=True, timeout=8)

        tmux_call("-f", str(source / "tmux.conf"), "new-session", "-d", "-s", "map-test",
                  "exec sleep 60")
        client_pid = None
        try:
            tmux_call("set-option", "-t", "map-test", "@wolfmux_teamctl", str(teamctl))
            client_pid, terminal = pty.fork()
            if client_pid == 0:
                os.execve(tmux[0], tmux + ["attach-session", "-t", "map-test"], key_env)
            client_name = wait_until(lambda: tmux_call("list-clients", "-F", "#{client_name}").strip(),
                                     "the private tmux client did not attach")
            assert "display-popup" not in tmux_call("list-keys", "-T", "prefix", "W")
            os.write(terminal, b"\x02W\x02W")
            wait_until(lambda: len(digest_lines()) == 2, "both key presses must reach the browser opener")
            endpoint = key_runtime.read()
            assert endpoint is not None
            assert endpoint["key"] != fake_key and endpoint["port"] != foreign.server_port
            assert stat.S_IMODE(key_runtime.directory.stat().st_mode) == 0o700
            assert stat.S_IMODE(key_runtime.endpoint.stat().st_mode) == 0o600
            url = f"http://127.0.0.1:{endpoint['port']}/#key={endpoint['key']}"
            expected = hashlib.sha256(f'open location "{url}"\n'.encode()).hexdigest()
            assert digest_lines() == [expected, expected], "the two presses must reuse one endpoint"
            port, key = endpoint["port"], endpoint["key"]
            status, _, body = request(port, "/api/snapshot", key=key)
            assert status == 200 and json.loads(body)["socket"] == str(tmux_socket)
            workers = fixture_workers(key_data)
            assert len(set(workers)) == 2 and all(map(is_alive, workers))
            verify_process_arguments(workers, key)
            assert not (key_data / "state").exists(), "the map wrote store state"

            # A temporarily busy listener can miss one probe and then recover.
            os.kill(workers[1], signal.SIGSTOP)
            with subprocess.Popen([teamctl, "map", "--no-open"], cwd=root, env=key_env,
                                  stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True) as retry:
                try:
                    time.sleep(1)
                finally:
                    os.kill(workers[1], signal.SIGCONT)
                stdout, stderr = retry.communicate(timeout=8)
            assert retry.returncode == 0 and not stderr
            assert stdout.strip() == url and endpoint == key_runtime.read()

            fail_opener.touch()
            os.write(terminal, b"\x02W")
            wait_until(opener_failed.exists, "the private browser opener did not fail")
            messages = wait_until(failure_message, "the private client did not see a browser failure")
            assert key not in messages and endpoint == key_runtime.read()
            tmux_call("detach-client", "-t", client_name)
            assert request(port, "/api/snapshot", key=key)[0] == 200

            os.kill(workers[1], signal.SIGSTOP)
            stopped = stop_map()
            assert key not in stopped.stdout + stopped.stderr
            assert stopped.returncode == 0, (stopped.returncode, stopped.stderr)
            assert not key_runtime.endpoint.exists() and not key_runtime.stop_requested()
            wait_until(lambda: not any(map(is_alive, workers)), "a stopped map process survived")
        finally:
            stop_map()
            tmux_call("kill-server", check=False)
            if client_pid:
                os.close(terminal)
                os.waitpid(client_pid, 0)
            fixture_server.write_text(production_source)
    print("  pass  private tmux W reuses one map, reports failures, and leaves no key in ps or messages")
    print("  pass  a reused port cannot reflect a valid proof and --stop ends even a hung map")

    assert server_module.IDLE_TIMEOUT == 12 * 60 * 60
    idle_data = root / "idle-data"
    idle_runtime = server_module.MapRuntime(idle_data)
    fixture_server.write_text(
        observe_workers(production_source).replace("IDLE_TIMEOUT = 12 * 60 * 60", "IDLE_TIMEOUT = 1.5")
    )
    try:
        result = subprocess.run(
            [sys.executable, "-B", fixture_server, "--background", "--no-open", "--", idle_data, teamctl],
            cwd=root, env=env, capture_output=True, text=True, timeout=10,
        )
        assert result.returncode == 0 and not result.stdout and not result.stderr
        endpoint = idle_runtime.read()
        port, key = endpoint["port"], endpoint["key"]
        workers = fixture_workers(idle_data)
        for _ in range(9):
            assert request(port, "/api/snapshot", key=key)[0] == 200
            time.sleep(0.25)
        # Unauthenticated API traffic, like an open tab that lost its key,
        # cannot keep the map up after the last successful request.
        timeout = time.monotonic() + 4
        while idle_runtime.endpoint.exists():
            assert time.monotonic() < timeout, "the idle map kept running"
            try:
                assert request(port, "/api/snapshot")[0] == 403
            except (OSError, http.client.HTTPException):
                break
            time.sleep(0.15)
        wait_until(lambda: not idle_runtime.endpoint.exists() and not any(map(is_alive, workers)),
                   "idle shutdown left state or a process")
    finally:
        subprocess.run([teamctl, "map", "--stop"], cwd=root, env={**env, "WOLFMUX_DATA": str(idle_data)},
                       capture_output=True, timeout=8)
        fixture_server.write_text(production_source)
    print("  pass  the background map cleans up on idle and authorized API traffic extends its life")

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
    # Every program file of the map, whatever its kind: one that is missing breaks only installed copies.
    programs = {path.name for path in (repo / "config/wolfmux/map").iterdir() if path.is_file()}
    arrived = {path.name for path in installed_web.parent.iterdir() if path.is_file()}
    assert {"server.py", "term.py", "proof.sh"} <= programs and programs == arrived, programs ^ arrived
    for name in public_files + ("index.html",):
        assert (installed_web / name).is_file(), name
    for name in developer_files:
        assert not (installed_web / name).exists(), name
    print("  pass  the install step leaves developer files out")

    usage = subprocess.run([teamctl, "map", "--help"], env=env, capture_output=True, text=True, timeout=10)
    assert "no change to store content" in usage.stdout and "time stamp" in usage.stdout, usage.stdout
    assert "prefix W" in usage.stdout and "--stop" in usage.stdout
    completion = subprocess.run([teamctl, "_complete", "--", "map", "--st"], env=env,
                                capture_output=True, text=True, timeout=10)
    assert completion.returncode == 0 and completion.stdout.startswith("--stop"), completion.stdout
    print("  pass  the help states the store limit")
PY

bash "$REPO/tests/map-agent.sh"
bash "$REPO/tests/map-rules.sh"
bash "$REPO/tests/map-coming.sh"
bash "$REPO/tests/map-channel.sh"
bash "$REPO/tests/map-takeover.sh"
bash "$REPO/tests/settings-tools.sh"
bash "$REPO/tests/map-two-servers.sh"
bash "$REPO/tests/map-app.sh"
bash "$REPO/tests/map-standing.sh" --built
bash "$REPO/tests/map-release-app.sh"

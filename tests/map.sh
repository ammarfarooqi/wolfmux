#!/bin/bash
# map.sh — exercise teamctl map through a loopback socket with a temporary
# configuration, web directory, and feed. No Wolfmux store or tmux server is used.
set -eu

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
python3 -B - "$REPO" <<'PY'
from contextlib import contextmanager
import http.client
import json
import os
from pathlib import Path
import runpy
import select
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time
from urllib.parse import urlencode, urlsplit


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


@contextmanager
def serve(directory, env, *args):
    with subprocess.Popen(
        [teamctl, "map", *args], cwd=directory, env=env,
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
    ) as process:
        try:
            assert select.select([process.stdout], [], [], 10)[0], "server address timed out"
            address = urlsplit(process.stdout.readline().strip())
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
            assert not stderr, stderr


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

    server_type = runpy.run_path(str(map_dir / "server.py"))["MapServer"]
    with server_type(0, None, {}) as listener:
        assert listener.socket.family == socket.AF_INET
        assert listener.socket.getsockname()[0] == "127.0.0.1"
    print("  pass  the server binds IPv4 loopback only")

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
        deadline = time.monotonic() + 5
        while not browser_log.exists() and time.monotonic() < deadline:
            time.sleep(0.05)
        assert browser_log.read_text().strip() == f"http://127.0.0.1:{port}/#key={new_key}"
    print("  pass  Ctrl-C exits cleanly and the default browser opens the chosen URL")
PY

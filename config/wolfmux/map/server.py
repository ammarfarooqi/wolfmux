"""Serve the Wolfmux Map and its read-only feed on IPv4 loopback."""

import argparse
import errno
import hmac
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import secrets
import signal
import socket
import subprocess
import sys
from threading import BoundedSemaphore, Lock, Thread
from time import monotonic
from urllib.parse import parse_qs, unquote


LOOPBACK = "127.0.0.1"
KEY_HEADER = "X-Wolfmux-Map-Key"
READ_TIMEOUT = 5
# Seconds from accepting a connection to the last byte of its reply.
REQUEST_DEADLINE = 15
MAX_CONNECTIONS = 64
OSASCRIPT = "/usr/bin/osascript"
OPEN_TIMEOUT = 15
TRUSTED_SITES = ("same-origin", "none")
CSP = (
    "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self'; "
    "font-src 'self'; connect-src 'self'; frame-ancestors 'none'"
)
JSON = "application/json; charset=utf-8"
CONTENT_TYPES = {
    ".css": "text/css; charset=utf-8",
    ".html": "text/html; charset=utf-8",
    ".js": "text/javascript; charset=utf-8",
    ".mjs": "text/javascript; charset=utf-8",
    ".json": JSON,
    ".svg": "image/svg+xml",
    ".png": "image/png",
    ".jpg": "image/jpeg",
    ".jpeg": "image/jpeg",
    ".webp": "image/webp",
    ".ico": "image/x-icon",
    ".woff": "font/woff",
    ".woff2": "font/woff2",
}


def is_developer_file(name):
    # Keep in step with the find command for the map in install.sh.
    return name == "dev.mjs" or name.endswith((".cjs", ".test.mjs"))


def load_assets(web_root):
    # Keep only regular public files. Store their bytes so request handling
    # never opens a file, even if the web directory changes after startup.
    if web_root.is_symlink():
        return {}
    assets = {}
    for folder, directories, filenames in os.walk(web_root):
        folder = Path(folder)
        directories[:] = [
            name for name in directories
            if name != "dev" and not name.startswith(".") and not (folder / name).is_symlink()
        ]
        for name in filenames:
            path = folder / name
            if name.startswith(".") or is_developer_file(name) or path.is_symlink() or not path.is_file():
                continue
            assets[path.relative_to(web_root).as_posix()] = (
                CONTENT_TYPES.get(path.suffix.lower(), "application/octet-stream"),
                path.read_bytes(),
            )
    return assets


class MapServer(ThreadingHTTPServer):
    def __init__(self, port, feed, assets):
        self.feed = feed
        self.assets = assets
        # Other local accounts and pages can reach the port. The key lives only
        # in this process and in the URL given to the person who started it.
        self.key = secrets.token_urlsafe(32)
        self._slots = BoundedSemaphore(MAX_CONNECTIONS)
        self._deadlines = {}
        self._deadlines_lock = Lock()
        super().__init__((LOOPBACK, port), MapHandler)
        actual_port = self.server_port
        self.allowed_hosts = {f"{LOOPBACK}:{actual_port}", f"localhost:{actual_port}"}

    @property
    def url(self):
        # Browsers never send the fragment, so the key stays out of requests.
        return f"http://{LOOPBACK}:{self.server_port}/#key={self.key}"

    def get_request(self):
        connection, address = super().get_request()
        connection.settimeout(READ_TIMEOUT)
        return connection, address

    def process_request(self, request, client_address):
        if not self._slots.acquire(blocking=False):
            self.shutdown_request(request)
            return
        with self._deadlines_lock:
            self._deadlines[request] = monotonic() + REQUEST_DEADLINE
        try:
            super().process_request(request, client_address)
        except Exception:
            self._release(request)
            raise

    def process_request_thread(self, request, client_address):
        try:
            super().process_request_thread(request, client_address)
        finally:
            self._release(request)

    def _release(self, request):
        with self._deadlines_lock:
            del self._deadlines[request]
        self._slots.release()

    def service_actions(self):
        # The read timeout restarts with every byte. serve_forever calls this at
        # least twice a second, and the shutdown wakes the thread that waits.
        now = monotonic()
        with self._deadlines_lock:
            expired = [request for request, deadline in self._deadlines.items() if deadline <= now]
        for request in expired:
            try:
                request.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass  # The client or the handler closed it first.

    def handle_error(self, request, client_address):
        # Clients can disconnect mid-response. The server does not log request
        # data or emit tracebacks for failed connections.
        pass


class MapHandler(BaseHTTPRequestHandler):
    server_version = "Wolfmux Map"
    sys_version = ""

    def parse_request(self):
        if not super().parse_request():
            return False
        if self.request_version == "HTTP/0.9":
            self.send_error(400)
            return False

        hosts = self.headers.get_all("Host", [])
        if len(hosts) != 1 or hosts[0].lower() not in self.server.allowed_hosts:
            self.send_error(403)
            return False
        if self.command not in ("GET", "HEAD"):
            self.send_error(405)
            return False
        return True

    def log_message(self, format, *args):
        pass

    def respond(self, status, content_type, body):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Security-Policy", CSP)
        if status == 405:
            self.send_header("Allow", "GET, HEAD")
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def send_error(self, code, message=None, explain=None):
        # The base class uses HTTP/0.9 while parsing. Use HTTP/1.0 even for
        # malformed requests so the security headers are always sent.
        if self.request_version == "HTTP/0.9":
            self.request_version = "HTTP/1.0"
        phrase = self.responses.get(code, ("Request failed", ""))[0]
        self.respond(code, JSON, json.dumps({"error": phrase}).encode("utf-8"))

    def do_GET(self):
        # BaseHTTPRequestHandler rewrites a leading //; validate the original
        # origin-form target before routing and accept only one decoding.
        target = self.requestline.split()[1]
        raw_path, _, query = target.partition("?")
        try:
            path = unquote(raw_path, errors="strict")
        except UnicodeError:
            self.send_error(400)
            return
        if (
            not raw_path.startswith("/")
            or path.startswith("//")
            or any(character in path for character in "%\\#?")
            or any(ord(character) <= 32 or ord(character) == 127 for character in path)
            or any(segment in (".", "..") for segment in path.split("/"))
        ):
            self.send_error(400)
            return

        if path.startswith("/api/"):
            self.serve_api(path, query)
        elif path == "/":
            self.serve_asset("index.html", missing=503)
        elif path.startswith("/assets/"):
            self.serve_asset(path[len("/assets/"):])
        else:
            self.send_error(404)

    do_HEAD = do_GET

    def serve_asset(self, name, missing=404):
        asset = self.server.assets.get(name)
        if asset is None:
            self.send_error(missing)
        else:
            self.respond(200, *asset)

    def may_use_api(self):
        # Another localhost port counts as "same-site", so only the page itself
        # and direct requests pass.
        sites = self.headers.get_all("Sec-Fetch-Site", [])
        if any(site.strip().lower() not in TRUSTED_SITES for site in sites):
            return False
        keys = self.headers.get_all(KEY_HEADER, [])
        return len(keys) == 1 and hmac.compare_digest(
            keys[0].encode("utf-8", "replace"), self.server.key.encode("ascii"),
        )

    def serve_api(self, path, query):
        if not self.may_use_api():
            self.send_error(403)
            return
        if path not in ("/api/snapshot", "/api/events"):
            self.send_error(404)
            return
        cursors = parse_qs(query, keep_blank_values=True).get("after", [])
        if path == "/api/events" and len(cursors) > 1:
            self.send_error(400)
            return
        try:
            if path == "/api/events":
                try:
                    result = self.server.feed.events(cursors[0] if cursors else None)
                except ValueError:
                    self.send_error(400)
                    return
            else:
                result = self.server.feed.snapshot()
            body = json.dumps(result, allow_nan=False).encode("utf-8")
        except Exception:
            self.send_error(500)
            return
        self.respond(200, JSON, body)


class BrowserOpener:
    """Open the map's URL once, and end an opener that still runs when the server exits."""

    def __init__(self):
        self._lock = Lock()
        self._closed = False
        self._process = None

    def open(self, url):
        # Every account can read process arguments with ps, so the URL and its key
        # go only to the standard input of osascript. Openers on other systems, and a
        # BROWSER command, take the URL as an argument: there the person opens it.
        if sys.platform == "darwin" and not os.environ.get("BROWSER"):
            try:
                if self._run(f'open location "{url}"\n'):
                    return
            except (OSError, subprocess.SubprocessError):
                pass
        with self._lock:
            if self._closed:
                return
        print(f"teamctl map: open this address in your browser: {url}", file=sys.stderr)

    def close(self):
        with self._lock:
            self._closed = True
            process = self._process
            if process is not None:
                self._kill_group(process)
        if process is not None:
            try:
                process.wait(1)
            except subprocess.TimeoutExpired:
                pass  # KILL is sent; a process stuck in the kernel must not hold the exit.

    def _run(self, script):
        with self._lock:
            if self._closed:
                return False
            process = subprocess.Popen(
                [OSASCRIPT], stdin=subprocess.PIPE, stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL, text=True, start_new_session=True,
            )
            self._process = process
        with process:
            try:
                process.communicate(script, timeout=OPEN_TIMEOUT)
            finally:
                with self._lock:
                    self._kill_group(process)
                    self._process = None
        return process.returncode == 0

    @staticmethod
    def _kill_group(process):
        if process.returncode is None:
            try:
                os.killpg(process.pid, signal.SIGKILL)
            except (ProcessLookupError, PermissionError):
                pass  # The group is gone, or macOS found only exited processes.


def exit_on_signals():
    # TERM and HUP end the server like Ctrl-C does. Later signals are ignored so
    # they cannot interrupt the cleanup. A signal that the parent process set to
    # be ignored, as nohup does, stays ignored.
    signals = [number for number in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP)
               if signal.getsignal(number) is not signal.SIG_IGN]

    def stop(_number, _frame):
        for number in signals:
            signal.signal(number, signal.SIG_IGN)
        raise KeyboardInterrupt

    for number in signals:
        signal.signal(number, stop)


def serve(args, feed, assets):
    opener = BrowserOpener()
    try:
        with MapServer(args.port, feed, assets) as server:
            print(server.url, flush=True)
            if not args.no_open:
                Thread(target=opener.open, args=(server.url,), daemon=True).start()
            server.serve_forever()
    except OSError as error:
        if error.errno == errno.EADDRINUSE:
            print(f"teamctl map: port {args.port} is already in use", file=sys.stderr)
        else:
            print("teamctl map: could not start the loopback server", file=sys.stderr)
        return 1
    finally:
        opener.close()
    return 0


def main():
    parser = argparse.ArgumentParser(prog="teamctl map")
    parser.add_argument("--port", type=int, default=0)
    parser.add_argument("--no-open", action="store_true")
    parser.add_argument("data_dir")
    parser.add_argument("teamctl")
    args = parser.parse_args()
    if not 0 <= args.port <= 65535:
        parser.error("--port must be between 0 and 65535")

    feed = None
    try:
        exit_on_signals()
        try:
            from feed import Feed

            feed = Feed(str(Path(args.data_dir).absolute()), args.teamctl)
            assets = load_assets(Path(__file__).resolve().parent / "web")
        except Exception:
            print("teamctl map: could not load the map feed or assets", file=sys.stderr)
            return 1
        return serve(args, feed, assets)
    except KeyboardInterrupt:
        return 0
    finally:
        if feed is not None:
            feed.close()


if __name__ == "__main__":
    sys.exit(main())

"""Serve the Wolfmux Map and its read-only feed on IPv4 loopback."""

import argparse
import errno
import hmac
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import secrets
import sys
from threading import Thread
from urllib.parse import parse_qs, unquote
import webbrowser


LOOPBACK = "127.0.0.1"
KEY_HEADER = "X-Wolfmux-Map-Key"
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
            if not name.startswith(".") and not (folder / name).is_symlink()
        ]
        for name in filenames:
            path = folder / name
            if name.startswith(".") or path.is_symlink() or not path.is_file():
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
        super().__init__((LOOPBACK, port), MapHandler)
        actual_port = self.server_port
        self.allowed_hosts = {f"{LOOPBACK}:{actual_port}", f"localhost:{actual_port}"}

    @property
    def url(self):
        # Browsers never send the fragment, so the key stays out of requests.
        return f"http://{LOOPBACK}:{self.server_port}/#key={self.key}"

    def get_request(self):
        connection, address = super().get_request()
        connection.settimeout(5)
        return connection, address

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


def open_browser(url):
    try:
        if webbrowser.open(url):
            return
    except (OSError, webbrowser.Error):
        pass
    print("teamctl map: could not open the default browser", file=sys.stderr)


def main():
    parser = argparse.ArgumentParser(prog="teamctl map")
    parser.add_argument("--port", type=int, default=0)
    parser.add_argument("--no-open", action="store_true")
    parser.add_argument("data_dir")
    parser.add_argument("teamctl")
    args = parser.parse_args()
    if not 0 <= args.port <= 65535:
        parser.error("--port must be between 0 and 65535")

    directory = Path(__file__).resolve().parent
    try:
        from feed import Feed

        feed = Feed(str(Path(args.data_dir).absolute()), args.teamctl)
        assets = load_assets(directory / "web")
    except Exception:
        print("teamctl map: could not load the map feed or assets", file=sys.stderr)
        return 1
    try:
        with MapServer(args.port, feed, assets) as server:
            print(server.url, flush=True)
            if not args.no_open:
                Thread(target=open_browser, args=(server.url,), daemon=True).start()
            server.serve_forever()
    except KeyboardInterrupt:
        return 0
    except OSError as error:
        if error.errno == errno.EADDRINUSE:
            print(f"teamctl map: port {args.port} is already in use", file=sys.stderr)
        else:
            print("teamctl map: could not start the loopback server", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())

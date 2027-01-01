"""Serve the Wolfmux Map, its read-only feed and its message box on IPv4 loopback."""

import argparse
from collections.abc import Mapping
from contextlib import ExitStack
from datetime import datetime, timezone
import errno
import hmac
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import re
import secrets
import signal
import socket
import sqlite3
import subprocess
import sys
import threading
from threading import BoundedSemaphore, Lock, Thread
from time import monotonic, sleep, time
from urllib.parse import parse_qs, unquote

from chat import MapChat
from threads import MapThreads
from asks import MapAsks
from board import PATH as BOARD_PATH, BoardReads
from commands import MAX_BODY_BYTES as MAX_COMMANDS_BYTES, CommandRefused, MapCommands, parse_body
from hire import MapHire
from live import LiveScreens
from rules import Rules
from team_options import TeamOptions
from runtime import (
    LOOPBACK, PROBE_PATH, PROOF_HEADER, WAIT_SECONDS, MapRuntime, accept_probe,
    answering, endpoint_url, try_lock, wait_for_lock,
)
from schedules_read import PATH as SCHEDULES_PATH, read_schedules
from term import MAX_TERM_BODY, PERSON_HEADER, TERM_PATH, TERM_PREFIX, TICKET_HEADER, RIGHT_HEADER, TermRefused, Terminals
from term_standing import Standing, StandingProblem
from term_touch import TouchRefused
from search import MapSearch
from send import MAX_BODY_BYTES, MapSender, Refused, parse_request

KEY_HEADER = "X-Wolfmux-Map-Key"
TOKEN_HEADER = "X-Wolfmux-Map-Token"
SEND_PATH = "/api/send"
COMMANDS_PATH = "/api/commands"
POST_PATHS = (SEND_PATH, COMMANDS_PATH)
READ_TIMEOUT = 5
# Seconds from accepting a connection to the last byte of its reply.
REQUEST_DEADLINE = 15
# A terminal: how often a silent reader is looked at, and how long one may take no bytes.
READER_CHECK_SECONDS = 5
SLOW_READER_SECONDS = 20
# For a client that is still writing when it is refused.
DRAIN_SECONDS = 1
DRAIN_BYTES = 64 * 1024
MAX_CONNECTIONS = 64
# The Host the Mac app sends over its inherited socket. It is a label, not an address.
CHANNEL_HOST = "wolfmux-map.app"
# The one byte with each request on the channel: from the page, or from the app itself.
NATIVE_ADDRESS = (CHANNEL_HOST, 1)
CHANNEL_ADDRESSES = {b"r": (CHANNEL_HOST, 0), b"n": NATIVE_ADDRESS}
NATIVE_SWITCH_PATH = "/typing"
MAX_NATIVE_BODY = 64
# One touch for one agent's terminal (term_touch.py): the names of each request's fields.
NATIVE_TOUCH_PATHS = {
    "/terminal/ask": ("project", "team", "role", "access", "ticket"),
    "/terminal/answer": ("id", "signature"),
    "/terminal/end": (),
}
MAX_NATIVE_TOUCH_BODY = 4096
ALREADY_RUNNING = 3
# The number of what the Mac app and this server say to each other. Raise it, here and
# ServerCommand.interface in the app, when one can no longer work with the other's older side.
APP_INTERFACE = 1
APP_TOO_OLD = 4
# For an app that sends its number, a server that ran never ends with 0 or 1. So with those the app
# knows that Python did not get through the files of this Wolfmux, as after half an installation.
APP_SERVER_ENDED = 5
OSASCRIPT = "/usr/bin/osascript"
OPEN_TIMEOUT = 15
IDLE_TIMEOUT = 12 * 60 * 60
DETAIL_TTL = 2
DETAIL_MAX_AGE = 30
MAX_DETAILS = 2
TRUSTED_SITES = ("same-origin", "none")
CSP = (
    "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self'; "
    "font-src 'self'; connect-src 'self'; frame-ancestors 'none'; "
    "base-uri 'none'; form-action 'none'"
)
JSON = "application/json; charset=utf-8"
SEND_TYPES = ("application/json", "application/json;charset=utf-8")
CONTENT_TYPES = {
    ".css": "text/css; charset=utf-8",
    ".html": "text/html; charset=utf-8",
    ".js": "text/javascript; charset=utf-8",
    ".mjs": "text/javascript; charset=utf-8",
    ".json": JSON,
    ".mp3": "audio/mpeg",
    ".svg": "image/svg+xml",
    ".png": "image/png",
    ".jpg": "image/jpeg",
    ".jpeg": "image/jpeg",
    ".webp": "image/webp",
    ".ico": "image/x-icon",
    ".woff": "font/woff",
    ".woff2": "font/woff2",
}


class AgentDetails:
    """Keep short-lived detail answers without making HTTP handlers wait for work."""

    def __init__(self, feed):
        self.feed = feed
        self.read_index = getattr(feed, "agent_records", None)
        self.lock = Lock()
        self.index = {}
        self.answers = {}
        self.working = set()

    def _index(self):
        if self.read_index is None:
            return self.index
        try:
            records = self.read_index()
        except Exception:
            records = {}
        if not isinstance(records, Mapping):
            records = {}
        if records is not self.index:
            for agent_id in tuple(self.answers):
                if agent_id not in records or records[agent_id] != self.index.get(agent_id):
                    del self.answers[agent_id]
            self.index = records
        return records

    def prune(self):
        with self.lock:
            self._index()

    def request(self, agent_id):
        with self.lock:
            record = self._index().get(agent_id)
            if record is None:
                return 404, None
            now = monotonic()
            retry_at, expires_at, body = self.answers.get(agent_id, (0, 0, None))
            if now >= retry_at and agent_id not in self.working and len(self.working) < MAX_DETAILS:
                self.working.add(agent_id)
                worker = Thread(target=self._compute, args=(agent_id, record), daemon=True)
                try:
                    worker.start()
                except RuntimeError:
                    self.working.remove(agent_id)
            if body is not None and now < expires_at:
                return 200, body
            return 503, None

    def _compute(self, agent_id, record):
        body = None
        try:
            import steps

            history = steps.history(record)[:6]
            waiting = record.get("waiting")
            messages = self.feed.agent_messages(record)
            body = json.dumps({
                "agent": agent_id,
                "at": datetime.now(timezone.utc).isoformat(),
                "doing": waiting if waiting is not None else (history[0] if history else None),
                "steps": history[:5] if waiting is not None else history[1:],
                "produced": steps.produced(record),
                "sent": messages["sent"],
                "received": messages["received"],
                "open": messages.get("open"),
            }, allow_nan=False).encode("utf-8")
        except Exception:
            pass  # An unsuccessful calculation has no data to disclose.
        finally:
            with self.lock:
                self.working.remove(agent_id)
                if self._index().get(agent_id) == record:
                    now = monotonic()
                    if body is None:
                        _, expires_at, cached = self.answers.get(agent_id, (0, 0, None))
                        if now < expires_at:
                            body = cached
                    else:
                        expires_at = now + DETAIL_MAX_AGE
                    self.answers[agent_id] = (now + DETAIL_TTL, expires_at, body)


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


class MapStopped(Exception):
    pass


class MapServer(ThreadingHTTPServer):
    names_errors = False  # Only the Mac app keeps them (name_errors).

    def __init__(self, port, feed, assets, rules=None):
        self.feed = feed
        self.assets = assets
        self.rules = rules
        self.team_options = None  # start() sets it; without it the page says that the list cannot be read
        # Other local accounts and pages can reach the port. Only holders of
        # this server's key can read the feed.
        self.key = secrets.token_urlsafe(32)
        self.runtime = None
        self.endpoint_identity = None
        self._idle_timeout = None
        self._last_api = monotonic()
        self._ending = False
        self._slots = BoundedSemaphore(MAX_CONNECTIONS)
        self._deadlines = {}
        self._deadlines_lock = Lock()
        super().__init__((LOOPBACK, port), MapHandler)
        actual_port = self.server_port
        self.allowed_hosts = {f"{LOOPBACK}:{actual_port}", f"localhost:{actual_port}"}
        self.agent_details = AgentDetails(feed)
        self.live = LiveScreens(feed)
        self.sender = MapSender(feed)
        self.commands = MapCommands(feed)
        self.asks = MapAsks(feed)
        self.search = MapSearch(feed)
        self.board = BoardReads()
        self.terminals = Terminals(feed, self.live)
        self.chat = MapChat(feed)
        self.threads = MapThreads(feed)
        self.hire = MapHire(feed)

    @property
    def endpoint(self):
        return {"port": self.server_port, "key": self.key}

    @property
    def url(self):
        return endpoint_url(self.endpoint)

    def register(self, runtime, idle_timeout=None):
        self.runtime = runtime
        self.endpoint_identity = runtime.publish(self.endpoint)
        self._idle_timeout = idle_timeout

    def owns_endpoint(self):
        return self.runtime.owns(self.endpoint_identity)

    def note_api_request(self):
        with self._deadlines_lock:
            if self._ending:
                return False
            self._last_api = monotonic()
            return True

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

    def no_deadline(self, request):
        """For a reply that lasts as long as its reader wants it."""
        with self._deadlines_lock:
            self._deadlines[request] = float("inf")

    def server_close(self):
        self.terminals.close()
        self.board.close()
        super().server_close()

    def service_actions(self):
        # The read timeout restarts with every byte. serve_forever calls this at
        # least twice a second, and the shutdown wakes the thread that waits.
        now = monotonic()
        with self._deadlines_lock:
            gone = self.runtime is not None and (
                self.runtime.stop_requested() or not self.owns_endpoint()
            )
            idle = self._idle_timeout is not None and now - self._last_api >= self._idle_timeout
            if gone or idle:
                self._ending = True
                raise MapStopped
            expired = [request for request, deadline in self._deadlines.items() if deadline <= now]
        for request in expired:
            try:
                request.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass  # The client or the handler closed it first.
        self.agent_details.prune()

    def handle_error(self, request, client_address):
        # Clients can disconnect mid-response. The server does not log request
        # data or emit tracebacks for failed connections.
        if self.names_errors and not isinstance(sys.exc_info()[1], ConnectionError):
            print_cause(sys.exc_info()[1])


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
        # The base class rewrites a leading //, so take the target as it was sent.
        target = self.requestline.split()[1]
        sending = self.command == "POST" and (target in POST_PATHS or TERM_PATH.fullmatch(target) is not None)
        if len(hosts) != 1 or hosts[0].lower() not in self.server.allowed_hosts:
            if sending:
                self.refuse(self.no_right() if target not in POST_PATHS or target == COMMANDS_PATH else Refused(403, "refused"))
            else:
                self.send_error(403)
            return False
        if self.command not in ("GET", "HEAD") and not sending:
            self.send_error(405)
            return False
        return True

    def log_message(self, format, *args):
        pass

    def respond(self, status, content_type, body, proof=None):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Security-Policy", CSP)
        if status == 405:
            self.send_header("Allow", "GET, HEAD")
        if proof is not None:
            self.send_header(PROOF_HEADER, proof)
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

    def do_POST(self):
        # parse_request lets only POST_PATHS and the terminal paths through.
        target = self.requestline.split()[1]
        if target.startswith(TERM_PREFIX):
            self.serve_term(target, self.read_term_body)
            return
        if target == COMMANDS_PATH:
            self.serve_command()
            return
        try:
            token = self.check_send_headers()
            length = self.check_body(MAX_BODY_BYTES)
            if not self.server.note_api_request():
                raise Refused(503, "busy")
            raw = self.read_body(length)
            status, body = self.server.sender.send(token, *parse_request(raw))
        except Refused as refusal:
            self.refuse(refusal)
            return
        if status == 200:
            self.respond(200, JSON, json.dumps(body).encode("utf-8"))
        else:
            self.refuse(Refused(status, body["why"]))

    def serve_command(self):
        # No page token: a list has no power until the human confirms it in a terminal.
        try:
            if not self.is_from_this_page():
                raise self.no_right()
            try:
                length = self.check_body(MAX_COMMANDS_BYTES)
                if not self.server.note_api_request():
                    raise CommandRefused(503, "store", "The map is ending. Open it again.")
                raw = self.read_body(length)
            except Refused as refusal:
                text = "This list is too large." if refusal.status == 413 else "This list is not valid."
                raise CommandRefused(400, "bad_request", text) from None
            answer = self.server.commands.request(parse_body(raw))
        except CommandRefused as refusal:
            self.refuse(refusal)
            return
        self.respond(200, JSON, json.dumps(answer).encode("utf-8"))

    def serve_term(self, path, read_body):
        """Every terminal request: this page, its key, and the secret of the right in a header."""
        try:
            origins = self.headers.get_all("Origin", [])
            if (not self.is_same_origin() or not self.may_use_api()
                    or origins != [f"http://{self.headers['Host']}"] and (origins or self.command != "GET")):
                raise TermRefused(403, "forbidden", "The map key is no longer valid. Open the map again.")
            ticket, secret = (self.one_header(name) for name in (TICKET_HEADER, RIGHT_HEADER))
            body = read_body()
            if self.command == "GET" and path.endswith("/out"):
                self.stream_term(path, secret)
                return
            answer = self.server.terminals.request(self.command, path, body, ticket, secret, self.server.runtime,
                                                   person=self.says_person())
        except TermRefused as refusal:
            self.refuse(refusal)
            return
        self.respond(200, JSON, json.dumps(answer).encode("ascii"))

    def says_person(self):
        return False  # Only the app can know it.

    def one_header(self, name):
        values = self.headers.get_all(name, [])
        return values[0] if len(values) == 1 else ""

    def read_term_body(self):
        try:
            length = self.check_body(MAX_TERM_BODY)
            if not self.server.note_api_request():
                raise TermRefused(503, "map_ended", "The map is ending. Open it again.")
            return json.loads(self.read_body(length))
        except (Refused, ValueError, RecursionError):
            raise TermRefused(400, "bad_request", "The map sent a request that is not valid.") from None

    def stream_term(self, path, secret):
        session, reader = self.server.terminals.read(path, secret)
        try:
            self.server.no_deadline(self.request)
            self.connection.settimeout(SLOW_READER_SECONDS)
            self.send_response(200)
            for name, value in (("Content-Type", "application/octet-stream"), ("X-Content-Type-Options", "nosniff"),
                                ("Referrer-Policy", "no-referrer"), ("Cache-Control", "no-store"),
                                ("Content-Security-Policy", CSP)):
                self.send_header(name, value)
            self.end_headers()
            while (data := session.next(reader, READER_CHECK_SECONDS)) is not None:
                if data:
                    self.wfile.write(data)
                elif self.client_left():
                    break
        except OSError:
            pass  # The page went away, or it did not read for too long.
        finally:
            self.server.terminals.leave(session, reader)

    def client_left(self):
        """Whether the other end closed. It sends nothing after its request."""
        self.connection.setblocking(False)
        try:
            return not self.connection.recv(1, socket.MSG_PEEK)
        except BlockingIOError:
            return False
        finally:
            self.connection.settimeout(SLOW_READER_SECONDS)

    @staticmethod
    def no_right():
        return CommandRefused(403, "forbidden", "The map key is no longer valid. Open the map again.")

    def is_from_this_page(self):
        origins = self.headers.get_all("Origin", [])
        return origins == [f"http://{self.headers['Host']}"] and self.is_same_origin() and self.may_use_api()

    def check_send_headers(self):
        """The page token of a request that this page itself made, or Refused."""
        if not self.is_from_this_page():
            raise Refused(403, "refused")
        tokens = self.headers.get_all(TOKEN_HEADER, [])
        if len(tokens) != 1 or not self.server.sender.tokens.accepts(tokens[0]):
            raise Refused(403, "token")
        return tokens[0]

    def check_body(self, limit):
        """The announced length of the body, or Refused."""
        types = self.headers.get_all("Content-Type", [])
        if len(types) != 1 or types[0].lower().replace(" ", "") not in SEND_TYPES:
            raise Refused(415, "request")
        lengths = self.headers.get_all("Content-Length", [])
        if len(lengths) != 1 or not re.fullmatch(r"[0-9]{1,18}", lengths[0]) or "Transfer-Encoding" in self.headers:
            raise Refused(400, "request")
        length = int(lengths[0])
        if length > limit:
            raise Refused(413, "size")
        if length == 0:
            raise Refused(400, "request")
        return length

    def read_body(self, length):
        raw = self.rfile.read(length)
        if len(raw) != length:
            raise Refused(400, "request")
        return raw

    def refuse(self, refusal):
        phrase = self.responses.get(refusal.status, ("Request failed", ""))[0]
        self.respond(refusal.status, JSON, json.dumps({"error": phrase, **refusal.body}).encode("utf-8"))
        self.drain()

    def drain(self):
        # Closing on unread bytes resets the connection, and the client could lose the answer.
        deadline = monotonic() + DRAIN_SECONDS
        left = DRAIN_BYTES
        try:
            self.connection.shutdown(socket.SHUT_WR)
            while left > 0 and (wait := deadline - monotonic()) > 0:
                self.connection.settimeout(wait)
                chunk = self.connection.recv(min(left, 8192))
                if not chunk:
                    return
                left -= len(chunk)
        except OSError:
            pass  # The client went away or keeps the line open; the answer is sent.

    def serve_asset(self, name, missing=404):
        asset = self.server.assets.get(name)
        if asset is None:
            self.send_error(missing)
        else:
            self.respond(200, *asset)

    def api_site_allowed(self):
        # Another localhost port counts as "same-site", so only the page itself
        # and direct requests pass.
        sites = self.headers.get_all("Sec-Fetch-Site", [])
        return all(site.strip().lower() in TRUSTED_SITES for site in sites)

    def is_same_origin(self):
        # Stricter than for reading: every browser that can show the map sends this header.
        return self.headers.get_all("Sec-Fetch-Site", []) == ["same-origin"]

    def serve_commands(self):
        try:
            body = json.dumps(self.server.commands.lists()).encode("utf-8")
        except CommandRefused as refusal:
            self.refuse(refusal)
            return
        except OSError:
            self.refuse(CommandRefused(503, "store", "The lists could not be read."))
            return
        self.respond(200, JSON, body)

    def may_use_api(self):
        keys = self.headers.get_all(KEY_HEADER, [])
        return len(keys) == 1 and hmac.compare_digest(
            keys[0].encode("utf-8", "replace"), self.server.key.encode("ascii"),
        )

    def serve_api(self, path, query):
        if not self.api_site_allowed():
            self.send_error(403)
            return
        if path == PROBE_PATH:
            proofs = self.headers.get_all(PROOF_HEADER, [])
            proof = accept_probe(self.server.endpoint, proofs[0]) if len(proofs) == 1 else None
            if self.command != "HEAD" or proof is None or not self.server.note_api_request():
                self.send_error(403)
            else:
                self.respond(200, JSON, b"", proof=proof)
            return
        if not self.may_use_api():
            self.send_error(403)
            return
        if path.startswith(TERM_PREFIX) and self.command == "GET":
            self.serve_term(path, dict)
            return
        if path == "/api/live":
            # Before note_api_request: a forgotten live view must not keep the server alive.
            self.serve_agent(query, self.server.live.request)
            return
        if path in ("/api/chat", "/api/threads"):  # Both may carry words: same rules.
            origins = self.headers.get_all("Origin", [])
            if not self.is_same_origin() or (origins and origins != [f"http://{self.headers['Host']}"]):
                self.send_error(403)
                return
            reader = self.server.chat if path == "/api/chat" else self.server.threads
            status, body = reader.request(query)
            self.respond(status, JSON, body)
            return
        if path == COMMANDS_PATH:
            # Also before it: the page asks again and again while a list waits.
            self.serve_commands()
            return
        if path == "/api/asks":
            # And this one as long as the page is open.
            status, data = self.server.asks.query_response(query) if query else (200, self.server.asks.response())
            self.respond(status, JSON, json.dumps(data).encode("utf-8"))
            return
        if path == BOARD_PATH:
            status, body = self.server.board.request(self.server.feed, query)
            self.respond(status, JSON, json.dumps(body).encode("utf-8"))
            return
        if path == "/api/session":
            self.serve_session()
            return
        if path == SCHEDULES_PATH:
            self.serve_schedules()
            return
        if path in ("/api/coming", "/api/search"):
            origins = self.headers.get_all("Origin", [])
            if origins and origins != [f"http://{self.headers['Host']}"]:
                self.send_error(403)
                return
        if path not in ("/api/snapshot", "/api/events", "/api/agent", "/api/rules",
                        "/api/coming", "/api/search", "/api/breaker", "/api/hire", "/api/team-options"):
            self.send_error(404)
            return
        if not self.server.note_api_request():
            self.send_error(503)
            return
        if path == "/api/agent":
            self.serve_agent(query, self.server.agent_details.request)
            return
        if path == "/api/rules":
            self.serve_rules()
            return
        if path == "/api/team-options":
            self.serve_team_options()
            return
        if path == "/api/coming":
            self.serve_coming()
            return
        if path == "/api/search":
            self.serve_search(query)
            return
        if path == "/api/hire":
            status, body = self.server.hire.response(query)
            self.respond(status, JSON, body)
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
            elif path == "/api/breaker":
                if self.command != "GET" or query:
                    self.send_error(400)
                    return
                result = self.server.feed.breaker()
            else:
                result = self.server.feed.snapshot()
            body = json.dumps(result, allow_nan=False).encode("utf-8")
        except Exception:
            self.send_error(500)
            return
        self.respond(200, JSON, body)

    def serve_schedules(self):
        origins = self.headers.get_all("Origin", [])
        if origins and origins != [f"http://{self.headers['Host']}"]:
            self.send_error(403)
            return
        if self.server.runtime is None or not self.server.note_api_request():
            self.send_error(503)
            return
        try:
            schedules = read_schedules(self.server.runtime.shared, int(time()))
            body = json.dumps(schedules, allow_nan=False).encode("utf-8")
        except (OSError, sqlite3.Error, ValueError):
            self.send_error(503)
            return
        self.respond(200, JSON, body)

    def serve_coming(self):
        try:
            if self.server.runtime is None:
                raise OSError("map runtime unavailable")
            body = json.dumps(self.server.runtime.read_coming()).encode("utf-8")
        except (OSError, ValueError, RecursionError):
            self.send_error(503)
            return
        self.respond(200, JSON, body)

    def serve_session(self):
        if not self.is_same_origin():
            self.send_error(403)
        elif self.command != "GET":
            self.send_error(405)  # A HEAD would make a token that nobody receives.
        elif not self.server.note_api_request():
            self.send_error(503)
        else:
            self.respond(200, JSON, json.dumps({"token": self.server.sender.tokens.new()}).encode("ascii"))

    def serve_search(self, query):
        try:
            status, body = self.server.search.request(query)
            body = json.dumps(body, allow_nan=False).encode("utf-8") if status == 200 else None
        except Exception:
            status, body = 500, None
        if body is None:
            self.send_error(status)
        else:
            self.respond(200, JSON, body)

    def serve_team_options(self):
        try:
            if self.server.team_options is None:
                raise ValueError("no options")
            body = self.server.team_options.response()
        except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError):
            self.send_error(503)
            return
        self.respond(200, JSON, body)

    def serve_rules(self):
        try:
            body = self.server.rules.response() if self.server.rules is not None else None
        except Exception:
            body = None
        if body is None:
            self.send_error(503)
        else:
            self.respond(200, JSON, body)

    def serve_agent(self, query, request):
        agents = parse_qs(query, keep_blank_values=True).get("agent", [])
        if len(agents) != 1 or not agents[0]:
            self.send_error(400)
            return
        status, body = request(agents[0])
        if body is None:
            self.send_error(status)
        else:
            self.respond(status, JSON, body)


class ChannelServer(MapServer):
    """The map for the one process that holds the other end of `channel`, the Mac app.

    Each message on the channel is one byte that brings one connected socket, which
    carries one request. There is no port, no key to hand over and no address file:
    holding the channel is the permission.
    """

    def __init__(self, channel, feed, assets, rules=None):
        self._channel = channel
        super().__init__(0, feed, assets, rules)
        self.RequestHandlerClass = ChannelHandler
        self.allowed_hosts = {CHANNEL_HOST}

    def server_bind(self):
        # Listen on the channel in place of the unbound socket the base class made.
        self.socket.close()
        self.socket = self._channel
        self.server_name, self.server_port = CHANNEL_HOST, 0

    def server_activate(self):
        pass

    def register(self, runtime, idle_timeout=None):
        self.runtime = runtime

    def restore_standing(self):
        """The app's switch, as the person left it. Only this kind of server has one."""
        standing = Standing(self.runtime.directory, self.feed.data_dir, self._channel, self.terminals.grant)
        standing.restore()
        self.terminals.standing = standing

    def finish_request(self, request, client_address):
        if client_address == NATIVE_ADDRESS:
            NativeHandler(request, client_address, self)
        else:
            super().finish_request(request, client_address)

    def owns_endpoint(self):
        return True  # It publishes none, so none can be replaced.

    def get_request(self):
        try:
            message, descriptors, _flags, _address = socket.recv_fds(self.socket, 1, 1)
        except OSError as error:
            raise MapStopped from error
        if not message or len(descriptors) != 1:
            raise MapStopped  # The app has gone, or this is not the app's protocol.
        os.set_inheritable(descriptors[0], False)
        connection = socket.socket(fileno=descriptors[0])
        if message not in CHANNEL_ADDRESSES:
            connection.close()
            raise OSError("unknown kind of request")
        connection.settimeout(READ_TIMEOUT)
        return connection, CHANNEL_ADDRESSES[message]


class ChannelHandler(MapHandler):
    def may_use_api(self):
        return True  # Only the holder of the channel can reach this handler.

    def says_person(self):
        # PageLoader.swift adds it and drops one that the page set.
        return self.one_header(PERSON_HEADER) == "1"


class NativeHandler(BaseHTTPRequestHandler):
    """What the app itself asks, never its page: the app marks each request on the channel as the one or the
    other, and nothing of a page's request can change that mark."""

    def do_GET(self):
        if self.path != NATIVE_SWITCH_PATH:
            self.answer(404, {"text": "The map does not know this request."})
            return
        self.answer(200, self.server.terminals.standing.state())

    def do_POST(self):
        if self.path in NATIVE_TOUCH_PATHS:
            self.serve_touch(NATIVE_TOUCH_PATHS[self.path])
            return
        standing = self.server.terminals.standing
        try:
            length = int(self.headers.get("Content-Length", ""))
            wanted = json.loads(self.rfile.read(length)) if 0 < length <= MAX_NATIVE_BODY else None
        except (OSError, ValueError, RecursionError):
            wanted = None
        if self.path != NATIVE_SWITCH_PATH or wanted not in ({"on": True}, {"on": False}):
            self.answer(400, {"text": "The map does not know this request."})
            return
        try:
            standing.turn_on() if wanted["on"] is True else standing.turn_off()
        except StandingProblem as problem:
            self.answer(409, {"text": str(problem)})
            return
        self.answer(200, standing.state())

    def serve_touch(self, names):
        try:
            length = int(self.headers.get("Content-Length", ""))
            wanted = json.loads(self.rfile.read(length)) if 0 < length <= MAX_NATIVE_TOUCH_BODY else None
        except (OSError, ValueError, RecursionError):
            wanted = None
        if (not isinstance(wanted, dict) or wanted.keys() != set(names)
                or any(not isinstance(value, str) for value in wanted.values())):
            self.answer(400, {"error": "bad_request", "text": "The map does not know this request."})
            return
        terminals = self.server.terminals
        try:
            if self.path == "/terminal/ask":
                body = terminals.ask_touch(**wanted)
            elif self.path == "/terminal/answer":
                body = terminals.answer_touch(wanted["id"], wanted["signature"])
            else:
                terminals.end_touch()
                body = {"ok": True}
        except TermRefused as refusal:
            self.answer(refusal.status, refusal.body)
        except TouchRefused as refusal:
            self.answer(409, {"error": refusal.code, "text": str(refusal)})
        else:
            self.answer(200, body)

    def answer(self, status, body):
        raw = json.dumps(body).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", JSON)
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)

    def log_message(self, format, *args):
        pass


class BrowserOpener:
    """Open the map's URL once, and end an opener that still runs when the server exits."""

    def __init__(self):
        self._lock = Lock()
        self._closed = False
        self._process = None

    def open(self, url, show_url=True):
        # Every account can read process arguments with ps, so the URL and its key
        # go only to the standard input of osascript. Openers on other systems, and a
        # BROWSER command, take the URL as an argument: there the person opens it.
        if sys.platform == "darwin" and not os.environ.get("BROWSER"):
            try:
                if self._run(f'open location "{url}"\n'):
                    return True
            except (OSError, subprocess.SubprocessError):
                pass
        with self._lock:
            if show_url and not self._closed:
                print(f"teamctl map: open this address in your browser: {url}", file=sys.stderr)
        return False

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


def print_cause(error):
    """The kind of an error and the lines of code it came through. Never its text: that can hold a message."""
    places, trace = [], error.__traceback__
    while trace is not None:
        places.append(f"{Path(trace.tb_frame.f_code.co_filename).name}:{trace.tb_lineno}")
        trace = trace.tb_next
    number = f" {errno.errorcode.get(error.errno, error.errno)}" if isinstance(error, OSError) and error.errno else ""
    try:
        print(f"teamctl map: {type(error).__name__}{number} at {' > '.join(places[-6:])}", file=sys.stderr, flush=True)
    except OSError:
        pass  # The app that reads this has gone.


def name_errors():
    # For the Mac app, which keeps the last lines. Python's own report would include the error's text.
    MapServer.names_errors = True
    sys.excepthook = lambda _kind, error, _trace: print_cause(error)
    threading.excepthook = lambda failed: failed.exc_value and print_cause(failed.exc_value)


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


def prepare_server(args, runtime, stack, idle_timeout=None, channel=None):
    # Both callers hold the server lifetime lock. Only a new server cleans
    # abandoned scratch, before any Steps work or HTTP requests can start.
    runtime.clean_git_scratch()
    try:
        import steps
    except ModuleNotFoundError as error:
        if error.name != "steps":
            raise
    else:
        steps.PRIVATE = runtime.directory

    from feed import Feed

    args.data_dir = str(Path(args.data_dir).resolve())
    feed = Feed(args.data_dir, args.teamctl, socket_path=args.socket) if args.socket else Feed(
        args.data_dir, args.teamctl,
    )
    stack.callback(feed.close)
    directory = Path(__file__).resolve().parent
    assets = load_assets(directory / "web")
    rules = Rules(args.data_dir, args.teamctl, directory.parent / "TEAM_PROTOCOL.md")
    # All exits clean up the record while the process still holds its lease.
    stack.callback(runtime.revoke)
    server = stack.enter_context(
        MapServer(args.port, feed, assets, rules) if channel is None
        else ChannelServer(channel, feed, assets, rules)
    )
    server.team_options = TeamOptions(args.data_dir, args.teamctl)
    server.register(runtime, idle_timeout)
    return server


def serve_foreground(args, server):
    opener = BrowserOpener()
    try:
        print(server.url, flush=True)
        if not args.no_open:
            Thread(target=opener.open, args=(server.url,), daemon=True).start()
        server.serve_forever()
    finally:
        opener.close()


def take_inherited_socket():
    # The app passes the channel as standard input. Move it away, so that no
    # command this server runs can inherit it.
    channel = socket.socket(fileno=os.dup(0))
    if channel.family != socket.AF_UNIX or channel.type != socket.SOCK_STREAM:
        raise OSError("not an inherited socket")
    null = os.open(os.devnull, os.O_RDONLY)
    os.dup2(null, 0)
    os.close(null)
    return channel


def take_place(args, runtime, lease):
    """Whether this app's server may serve now. A map without the app's mark is asked to stop and
    another app's only when the person wants that. Nothing is ever signalled."""
    with runtime.open_private("launch.lock") as launch:
        try:
            wait_for_lock(launch, timeout=2 * WAIT_SECONDS)
            if not try_lock(lease):
                if runtime.app_marked() and not args.take_over:
                    return False
                runtime.request_stop()
                wait_for_lock(lease)
        except TimeoutError:
            return False
        runtime.revoke()
        runtime.clear_stop()
        runtime.mark_app()
    return True


def serve_channel(args, runtime):
    # The stack unwinds before the lease goes, so the mark never outlives a clean exit.
    with take_inherited_socket() as channel, runtime.open_private("server.lock") as lease, ExitStack() as stack:
        # Both waits together leave the app's server time to answer: ServerCommand.answerWithin.
        if not take_place(args, runtime, lease):
            print("teamctl map: a map is already running for this data folder", file=sys.stderr)
            return ALREADY_RUNNING
        stack.callback(runtime.clear_app)
        server = prepare_server(args, runtime, stack, channel=channel)
        server.restore_standing()
        server.serve_forever()
    return 0


def running_endpoint(runtime, lease):
    # A launcher that exited after handing its lease to the child may have
    # left the daemon starting. Give that daemon time to publish its address.
    deadline = monotonic() + WAIT_SECONDS
    while not try_lock(lease):
        endpoint = runtime.read()
        if endpoint is not None and answering(endpoint):
            return endpoint
        if monotonic() >= deadline:
            runtime.request_stop()
            wait_for_lock(lease)
            break
        sleep(0.05)
    return None


def background_process(args, mode, lease, detached):
    command = [sys.executable, "-B", str(Path(__file__).resolve()), mode, str(lease)]
    if args.socket:
        command.extend(("--socket", args.socket))
    command.extend(("--", args.data_dir, args.teamctl))
    return subprocess.Popen(
        command, start_new_session=detached, pass_fds=(lease,),
        stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
    )


def start_daemon(args, runtime, lease):
    process = background_process(args, "--supervisor-fd", lease, detached=True)
    deadline = monotonic() + WAIT_SECONDS
    ready = False
    try:
        while monotonic() < deadline and process.poll() is None:
            endpoint = runtime.read()
            if endpoint is not None and answering(endpoint):
                ready = True
                return endpoint
            sleep(0.05)
        raise RuntimeError("map daemon failed to start")
    finally:
        if not ready:
            try:
                runtime.request_stop()
            finally:
                stop_child(process, grace=3)


def stop_child(process, grace=2):
    if process.poll() is None:
        process.terminate()
    try:
        process.wait(grace)
    except subprocess.TimeoutExpired:
        process.kill()
        process.wait(1)


def supervise(args, runtime):
    # A separate owner of the HTTP child can stop it even when the child
    # cannot run its own cleanup. We never signal a PID read from disk.
    process = background_process(args, "--daemon-fd", args.supervisor_fd, detached=False)
    try:
        while process.poll() is None and not runtime.stop_requested():
            sleep(0.1)
        return process.returncode or 0
    finally:
        stop_child(process)
        runtime.revoke()


def manage(args, runtime):
    server = None
    with runtime.open_private("server.lock") as lease, ExitStack() as stack:
        with runtime.open_private("launch.lock") as launch:
            # The current launcher can spend a full window each probing,
            # stopping a stale daemon, and waiting for its replacement.
            wait_for_lock(launch, timeout=3 * WAIT_SECONDS)
            if args.stop:
                runtime.request_stop()
                wait_for_lock(lease)
                runtime.clear_stop()
                runtime.clear_app()
                print("teamctl map: stopped")
                return 0

            # The app sets its mark under the launch lock, which we hold. A mark
            # without a held lease is what a crash left behind.
            if runtime.app_marked() and not try_lock(lease):
                print("teamctl map: the Mac app is serving the map. Look at Wolfmux Map, or run "
                      "teamctl map --stop first to use the browser.", file=sys.stderr)
                return ALREADY_RUNNING
            runtime.clear_app()
            endpoint = running_endpoint(runtime, lease)
            if endpoint is None:
                runtime.revoke()
                runtime.clear_stop()
                if args.background:
                    endpoint = start_daemon(args, runtime, lease)
                else:
                    server = prepare_server(args, runtime, stack)
            elif args.port != 0:
                if args.port == endpoint["port"]:
                    raise OSError(errno.EADDRINUSE, "map port already in use")
                print("teamctl map: a map is already running for this data folder", file=sys.stderr)
                return 1

        if server is not None:
            serve_foreground(args, server)
            return 0
    url = endpoint_url(endpoint)
    if not args.background:
        print(url, flush=True)
    if not args.no_open:
        with ExitStack() as stack:
            opener = BrowserOpener()
            stack.callback(opener.close)
            if not opener.open(url, show_url=not args.background) and args.background:
                return 1
    return 0


def main():
    args = parse_arguments()
    if args.app_interface is not None and args.app_interface < APP_INTERFACE:
        print("teamctl map: this Wolfmux needs a newer Mac app", file=sys.stderr)
        return APP_TOO_OLD
    code = run(args)
    return APP_SERVER_ENDED if args.app_interface is not None and code in (0, 1) else code


def parse_arguments():
    parser = argparse.ArgumentParser(prog="teamctl map")
    parser.add_argument("--port", type=int, default=0)
    parser.add_argument("--no-open", action="store_true")
    parser.add_argument("--stop", action="store_true")
    parser.add_argument("--background", action="store_true", help=argparse.SUPPRESS)
    parser.add_argument("--socket", help=argparse.SUPPRESS)
    parser.add_argument("--supervisor-fd", type=int, help=argparse.SUPPRESS)
    parser.add_argument("--daemon-fd", type=int, help=argparse.SUPPRESS)
    parser.add_argument("--inherited-socket", action="store_true", help=argparse.SUPPRESS)
    parser.add_argument("--app-interface", type=int, help=argparse.SUPPRESS)
    parser.add_argument("--trial", action="store_true", help=argparse.SUPPRESS)
    parser.add_argument("--take-over", action="store_true", help=argparse.SUPPRESS)
    parser.add_argument("data_dir")
    parser.add_argument("teamctl")
    args = parser.parse_args()
    if not 0 <= args.port <= 65535:
        parser.error("--port must be between 0 and 65535")
    if args.trial and not args.inherited_socket:
        parser.error("--trial is for the Mac app only")
    if args.take_over and not args.inherited_socket:
        parser.error("--take-over is for the Mac app only")
    if args.app_interface is not None:
        if not args.inherited_socket:
            parser.error("--app-interface is for the Mac app only")
        # Before anything is opened. A server that does not know the option ends with 2 as well.
        if args.app_interface > APP_INTERFACE:
            parser.error("this Wolfmux is older than the Mac app needs")
    return args


def run(args):
    if args.trial:
        name_errors()

    try:
        exit_on_signals()
        runtime = MapRuntime(args.data_dir, trial=args.trial)
        if args.supervisor_fd is not None:
            with os.fdopen(args.supervisor_fd, "rb"):
                runtime.require_lease(args.supervisor_fd)
                return supervise(args, runtime)
        if args.daemon_fd is not None:
            # The short-lived launcher hands over the already-held lease.
            # Keep it for the server's lifetime, including all cleanup.
            runtime.require_lease(args.daemon_fd)
            try:
                with ExitStack() as stack:
                    prepare_server(args, runtime, stack, idle_timeout=IDLE_TIMEOUT).serve_forever()
            finally:
                os.close(args.daemon_fd)
            return 0
        if args.inherited_socket:
            return serve_channel(args, runtime)
        return manage(args, runtime)
    except (KeyboardInterrupt, MapStopped):
        return 0
    except OSError as error:
        if error.errno == errno.EADDRINUSE:
            print(f"teamctl map: port {args.port} is already in use", file=sys.stderr)
            return 1
        if args.trial:
            print_cause(error)
    except Exception as error:  # Do not expose the endpoint, paths, or stack traces.
        if args.trial:
            print_cause(error)
        if args.app_interface is not None and isinstance(error, (ImportError, SyntaxError)):
            sys.exit(1)  # A module that is read late is missing or cut off.
    print("teamctl map: could not start or stop the local map", file=sys.stderr)
    return 1


if __name__ == "__main__":
    sys.exit(main())

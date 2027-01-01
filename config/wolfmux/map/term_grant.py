"""The right to open terminals on the map: asked by one browser tab, given by the human, kept in memory.

The page asks and shows a code. The human runs `teamctl map terminal` in their own terminal
(lib/map-terminal.sh), which checks that terminal and asks for that code. The command hands the code over
here, on a private socket. The server does not take its word: it asks the system which process is on the
other end, and makes the terminal check of lib/operator.sh for it (through proof.sh).
A file could be written by any program of the same account, so no file ever holds the right.

In the Mac app a switch can stand in for the code (term_standing.py). While it is on, the app's page gets a
right that does not end by itself, and none of the limits below count for it.
The app can also open the terminal of one agent with one touch (term_touch.py). That right is kept there.
"""

from __future__ import annotations

import hashlib
import hmac
import json
import os
from pathlib import Path
import re
import secrets
import socket
import struct
import subprocess
import sys
from threading import Lock, Thread
from time import localtime, monotonic, strftime, time

GRANT_SECONDS = 8 * 60 * 60
# Without a key typed.
QUIET_SECONDS = 30 * 60
# monotonic() stands still while the Mac sleeps and time() does not: a larger step between them is a sleep.
SLEEP_SECONDS = 30
ASK_SECONDS = 10 * 60
MAX_ASKS = 8
MAX_WRONG_CODES = 5
SOCKET_NAME = "term.sock"
SOCKET_SECONDS = 5
PROOF_SECONDS = 20
LINE_BYTES = 256
# No letter or digit that looks like another one.
CODE_ALPHABET = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"
CODE = re.compile(r"[A-HJ-NP-Z2-9]{4}-[A-HJ-NP-Z2-9]{4}")
PROOF = Path(__file__).resolve().parent / "proof.sh"
PROOF_ENV = ("HOME", "TMUX_TMPDIR", "WOLFMUX_TMUX_SOCKET", "WOLFMUX_LEGACY_SOCKET")
OSASCRIPT = "/usr/bin/osascript"
NOTICE_SECONDS = 5
# Whether the app's switch is enough for the cto lead's own screen. The cto agreed on 29 Dec 2026 (m10063).
# False: that screen needs the unlock with a code. No other private lead opens either way.
CTO_LEAD_WITH_STANDING = True
EXIT_UNKNOWN = 4
EXIT_NO_MAP = 5
EXIT_NOT_HUMAN = 77


def _digest(text):
    return hashlib.sha256(text.encode("utf-8", "replace")).digest()


def _new_code():
    letters = "".join(secrets.choice(CODE_ALPHABET) for _ in range(8))
    return f"{letters[:4]}-{letters[4:]}"


def peer_pid(connection):
    """The process on the other end of a local socket, as the system knows it."""
    if sys.platform == "darwin":
        return struct.unpack("i", connection.getsockopt(0, 2, 4))[0]  # SOL_LOCAL, LOCAL_PEERPID
    return struct.unpack("3i", connection.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, 12))[0]


def is_human(pid):
    """The terminal check of lib/operator.sh for this process. Anything unclear is no."""
    environment = {name: os.environ[name] for name in PROOF_ENV if name in os.environ}
    try:
        done = subprocess.run(
            ["/bin/bash", "--noprofile", "--norc", str(PROOF), str(pid)], stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=PROOF_SECONDS,
            env={**environment, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"},
        )
    except (OSError, subprocess.SubprocessError):
        return False
    return done.returncode == 0


class NoticeFailed(Exception):
    """The human could not be told, so nothing was opened."""


def raise_notice(latest):
    """Tell the human, outside the browser, that terminals open now. NoticeFailed when the system refuses."""
    text = f"Map terminals are open until {strftime('%H:%M', localtime(latest))} at the latest. Not you? Press Lock."
    try:
        subprocess.run(
            [OSASCRIPT, "-e", "on run argv", "-e", 'display notification (item 1 of argv) with title "Wolfmux"',
             "-e", "end run", text],
            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            timeout=NOTICE_SECONDS, check=True,
        )
    except (OSError, subprocess.SubprocessError):
        raise NoticeFailed from None


class Grant:
    """One right at a time, for one tab. `on_end(reason)` is called when it ends or another replaces it, and
    `on_new()` when one begins or the switch goes on: a right by touch ends then."""

    def __init__(self, on_end, prove=is_human, notify=raise_notice, on_new=lambda: None):
        self._on_end = on_end
        self._on_new = on_new
        self._prove = prove
        self._notify = notify
        self._lock = Lock()
        self._asks = {}
        self._wrong = 0
        self._secret = None  # Its digest. The secret itself is only in the tab.
        self._switch = False  # The app's switch is on.
        self._by_switch = False  # The secret came from the switch, not from a code.
        self._began = self._last_key = self._clock_step = 0
        self._ends = 0
        self._listener = None
        self._path = None
        self._closed = False

    def ask(self, directory):
        """A code for the human and a ticket for the tab that asks."""
        self._listen(directory)
        code, ticket = _new_code(), secrets.token_urlsafe(32)
        with self._lock:
            self._drop_old_asks()
            while len(self._asks) >= MAX_ASKS:
                del self._asks[next(iter(self._asks))]
            self._asks[code] = {"ticket": _digest(ticket), "end": monotonic() + ASK_SECONDS, "confirmed": False}
            self._wrong = 0
        return {"state": "asked", "code": code, "ticket": ticket, "expires": int(time()) + ASK_SECONDS}

    def state(self, ticket, secret):
        """What this tab has, and for every tab until when terminals are open in any of them."""
        self.check()
        answer = self._state(ticket, secret)
        with self._lock:
            until = self._until() if self._secret is not None else None
            return {**answer, "open_until": until, **({"standing": True} if self._switch else {})}

    def _state(self, ticket, secret):
        with self._lock:
            self._drop_old_asks()
            if self._accepts(secret):
                return {"state": "open", "until": self._until()}
            digest = _digest(ticket or "")
            code = next((code for code, ask in self._asks.items() if hmac.compare_digest(digest, ask["ticket"])), None)
            if code is None:
                return {"state": "none"}
            if not self._asks[code]["confirmed"]:
                return {"state": "asked"}
            del self._asks[code]  # Whatever comes now, this ticket is used up.
            ends = self._ends
        self._notify(time() + GRANT_SECONDS)
        return self._open(ends)

    def _open(self, ends):
        """The secret is made here and goes out once, to the tab with the ticket."""
        with self._lock:
            if self._closed or self._ends != ends:
                return {"state": "none"}  # Locked while the notice was raised.
            had_one, answer = self._new_secret(by_switch=False)
        if had_one:
            self._on_end("locked")
        self._on_new()
        return answer

    def _new_secret(self, by_switch):
        secret = secrets.token_urlsafe(32)
        had_one = self._secret is not None
        self._secret, self._by_switch = _digest(secret), by_switch
        self._began = self._last_key = monotonic()
        self._clock_step = time() - monotonic()
        return had_one, {"state": "open", "until": self._until(), "secret": secret}

    # --- the app's switch ----------------------------------------------------------------------------

    def stand(self, on):
        """The switch is on, or it is off: then every terminal ends at once."""
        with self._lock:
            self._switch = on and not self._closed
        if not on:
            self.end()
        else:
            self._on_new()

    def is_switch_on(self):
        with self._lock:
            return self._switch

    def session(self):
        """A right for the page the app has just loaded. The one before it ends. None if the switch is off."""
        with self._lock:
            if self._closed or not self._switch:
                return None
            had_one, answer = self._new_secret(by_switch=True)
        if had_one:
            self._on_end("locked")
        self._on_new()
        return {**answer, "standing": True}

    def is_standing(self, secret):
        """Whether this right came from the switch: then keys need the person at the window."""
        with self._lock:
            return self._by_switch and self._accepts(secret)

    def may_open_cto_lead(self, secret):
        return CTO_LEAD_WITH_STANDING or not self.is_standing(secret)

    def accepts(self, secret):
        self.check()
        with self._lock:
            return self._accepts(secret)

    def key_typed(self):
        with self._lock:
            self._last_key = monotonic()

    def check(self):
        """End the right when its time is over."""
        with self._lock:
            if self._secret is None or self._by_switch:
                return
            now = monotonic()
            if now - self._began >= GRANT_SECONDS or abs(time() - now - self._clock_step) > SLEEP_SECONDS:
                reason = "expired"
            elif now - self._last_key >= QUIET_SECONDS:
                reason = "idle"
            else:
                return
            self._secret = None
        self._on_end(reason)

    def end(self):
        """Lock: the right, and every question that could still become one."""
        with self._lock:
            self._ends += 1
            self._secret = None
            self._asks = {}
        self._on_end("locked")

    def drop(self):
        """Another kind of right takes the place of this one. Its owner ends the terminals."""
        with self._lock:
            self._secret = None

    def close(self):
        with self._lock:
            self._closed = True
            self._secret = None
            self._asks = {}
            listener, self._listener = self._listener, None
        if listener is not None:
            try:
                listener.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass  # A listening socket may refuse this; closing it is what counts.
            listener.close()
            try:
                os.unlink(self._path)
            except OSError:
                pass

    def _accepts(self, secret):
        return self._secret is not None and bool(secret) and hmac.compare_digest(_digest(secret), self._secret)

    def _until(self):
        if self._by_switch:
            return None
        left = min(self._began + GRANT_SECONDS, self._last_key + QUIET_SECONDS) - monotonic()
        return int(time() + left)

    def _drop_old_asks(self):
        now = monotonic()
        self._asks = {code: ask for code, ask in self._asks.items() if ask["end"] > now}

    def _confirm(self, code):
        with self._lock:
            self._drop_old_asks()
            ask = self._asks.get(code)
            if self._closed or ask is None or ask["confirmed"]:
                self._wrong += 1
                if self._wrong >= MAX_WRONG_CODES:
                    self._asks = {}
                return False
            self._asks[code] = {**ask, "confirmed": True}
        return True

    # --- the private socket ------------------------------------------------------------------------

    def _listen(self, directory):
        with self._lock:
            if self._closed:
                raise OSError("the map is ending")
            if self._listener is not None:
                return
            path = os.path.join(str(directory), SOCKET_NAME)
            try:
                os.unlink(path)  # Of a server that was killed. This one holds the lease of the folder.
            except FileNotFoundError:
                pass
            listener = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            try:
                listener.bind(path)
                os.chmod(path, 0o600)
                listener.listen(4)
            except OSError:
                listener.close()
                raise
            self._listener, self._path = listener, path
        Thread(target=self._serve, args=(listener,), daemon=True).start()

    def _serve(self, listener):
        while True:
            try:
                connection, _ = listener.accept()
            except OSError:
                return  # Closed.
            with connection:
                try:
                    connection.settimeout(SOCKET_SECONDS)
                    answer = self._answer(connection)
                    connection.sendall(json.dumps({"answer": answer}).encode("ascii") + b"\n")
                except (OSError, ValueError, struct.error):
                    pass  # No answer means no.

    def _answer(self, connection):
        code = _read_line(connection)
        pid = peer_pid(connection)
        if pid <= 1 or not self._prove(pid) or peer_pid(connection) != pid:
            return "not-human"
        return "open" if CODE.fullmatch(code) and self._confirm(code) else "unknown"


def _read_line(connection):
    raw = b""
    while not raw.endswith(b"\n"):
        chunk = connection.recv(LINE_BYTES - len(raw)) if len(raw) < LINE_BYTES else b""
        if not chunk:
            raise ValueError("no line")
        raw += chunk
    return raw[:-1].decode("ascii")


def main(arguments):
    """term_grant.py <data folder> <map or map-trial>, with the code on standard input: the side of the
    human's terminal."""
    if len(arguments) != 2 or arguments[1] not in ("map", "map-trial"):
        return EXIT_NO_MAP
    code = sys.stdin.readline(LINE_BYTES).strip()
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as connection:
        connection.settimeout(PROOF_SECONDS + SOCKET_SECONDS)
        try:
            connection.connect(os.path.join(*arguments, SOCKET_NAME))
            connection.sendall(code.encode("ascii") + b"\n")
            answer = json.loads(_read_line(connection))["answer"]
        except (OSError, ValueError, KeyError):
            return EXIT_NO_MAP
    return {"open": 0, "unknown": EXIT_UNKNOWN}.get(answer, EXIT_NOT_HUMAN)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

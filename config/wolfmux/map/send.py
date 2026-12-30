"""Send one message from the map, as the map: never as the human, never as an agent.

The text is private. It goes to one command on its standard input and is in no log, error or argument
list. What is kept of it is a digest, so that the same request twice stays one message.
"""

from __future__ import annotations

import atexit
from collections import deque
import hashlib
import hmac
import json
import os
from pathlib import Path
import pwd
import re
import secrets
import shlex
import shutil
import signal
import stat
import subprocess
from threading import Event, Lock
from time import monotonic
from unicodedata import category

MAX_BODY_BYTES = 8192
MAX_TEXT_CHARS = 4000
MAX_TOKENS = 8
TOKEN_SECONDS = 30 * 60
SEND_SECONDS = 10
REAP_SECONDS = 1
# (sends, seconds): for the whole server, not for each page.
RATES = ((1, 3), (20, 10 * 60))
FIELDS = {"agent", "text", "id"}
# Control, format (text direction too), surrogate and private-use characters.
REFUSED = frozenset(("Cc", "Cf", "Cs", "Co"))
FIXED_PATH = "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"
_ID = re.compile(r"[A-Za-z0-9_-]{22,64}")
_STORED = re.compile(r"m[0-9]{1,18}")
# What teamctl needs to run and to find the running teams. Nothing that names a sender.
_KEPT_ENVIRONMENT = ("HOME", "LANG", "TMPDIR", "USER", "TMUX_TMPDIR", "WOLFMUX_TMUX_SOCKET")
_UNSEEN = frozenset(("Cc", "Cf", "Cs", "Co", "Cn", "Zl", "Zp"))


def _same(path, other):
    try:
        return os.path.samefile(path, other)
    except OSError:
        return False


def map_cli_command(teamctl, data_dir, library, words):
    """Quote a command for this Map copy, or refuse paths that cannot be shown."""
    home = Path(pwd.getpwuid(os.getuid()).pw_dir)
    found = shutil.which("teamctl")
    if (found and _same(found, teamctl) and _same(teamctl, home / "bin/teamctl")
            and _same(library, home / ".config/wolfmux") and _same(data_dir, home / ".wolfmux")):
        return shlex.join(["teamctl", *words])
    line = shlex.join(["env", f"WOLFMUX_HOME={library}", f"WOLFMUX_DATA={data_dir}",
                       os.path.abspath(teamctl), *words])
    return None if any(category(char) in _UNSEEN for char in line) else line


def map_reply_command(teamctl, data_dir):
    """The reply command of this Map copy, up to the "m" and number of the message it answers."""
    library = Path(__file__).resolve().parents[1]
    return map_cli_command(os.path.abspath(teamctl), data_dir, library,
                           ("send", "@map", "Reply", "--body-file", "-", "--re"))


class Refused(Exception):
    """An answer without a message: a status, and one word that says why."""

    def __init__(self, status, why, retry=None):
        super().__init__(why)
        self.status = status
        self.body = {"why": why} if retry is None else {"why": why, "retry": retry}


def _single(pairs):
    fields = dict(pairs)
    if len(fields) != len(pairs):
        raise ValueError
    return fields


def parse_request(raw: bytes) -> tuple[str, str, str]:
    """The agent, the text and the ID of a request body, or Refused."""
    try:
        data = json.loads(raw.decode("utf-8"), object_pairs_hook=_single)
    except (ValueError, RecursionError):
        raise Refused(400, "request") from None
    if not isinstance(data, dict) or set(data) != FIELDS or not all(isinstance(v, str) for v in data.values()):
        raise Refused(400, "request")
    if not data["agent"] or not _ID.fullmatch(data["id"]):
        raise Refused(400, "request")
    # Before the trimming, which would drop some of these characters without a word.
    if any(character != "\n" and category(character) in REFUSED for character in data["text"]):
        raise Refused(400, "text")
    text = data["text"].strip()
    if not 1 <= len(text) <= MAX_TEXT_CHARS:
        raise Refused(400, "text")
    return data["agent"], text, data["id"]


class PageTokens:
    """The second secret of a page that may send. It stops forged browser requests, not local programs."""

    def __init__(self):
        self._lock = Lock()
        self._ends = {}  # Oldest first.

    def new(self) -> str:
        token = secrets.token_urlsafe(32)
        with self._lock:
            live = self._live()
            self._ends = dict([*live.items(), (token, monotonic() + TOKEN_SECONDS)][-MAX_TOKENS:])
        return token

    def accepts(self, given: str) -> bool:
        given = given.encode("utf-8", "replace")
        with self._lock:
            self._ends = self._live()
            return any([hmac.compare_digest(given, token.encode("ascii")) for token in self._ends])

    def used(self, token: str) -> None:
        with self._lock:
            if token in self._ends:
                self._ends = {**self._ends, token: monotonic() + TOKEN_SECONDS}

    def _live(self):
        now = monotonic()
        return {token: end for token, end in self._ends.items() if end > now}


class _Attempt:
    """One ID: what it was used for, and its answer once there is one."""

    def __init__(self, digest):
        self.digest = digest
        self.done = Event()
        self.status, self.body = 504, {"why": "unknown"}


def project_root(project: Path, team: str) -> Path | None:
    """The folder of a recorded project. Its hash must be the one in the project's name (project_key)."""
    folders = [project / "teams" / team, project] if team != "default" else [project]
    for folder in folders:
        try:
            root = json.loads((folder / "meta.json").read_text(encoding="utf-8")).get("root")
        except (OSError, ValueError, AttributeError, RecursionError):
            continue
        if not isinstance(root, str) or not os.path.isabs(root):
            continue
        digest = hashlib.sha256(root.encode("utf-8", "surrogatepass")).hexdigest()[:6]
        # Without the folder teamctl would look for a project where it stands.
        if project.name.endswith(f"-{digest}") and os.path.isdir(root):
            return Path(root)
    return None


def native_store_allowed(state):
    """Absent markers are supported for older stores. A present marker must be safely readable."""
    limit = 128
    try:
        fd = os.open(state / "store", os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW)
    except FileNotFoundError:
        return True
    except OSError:
        return False
    try:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or info.st_size > limit:
            return False
        with os.fdopen(fd, "rb", closefd=False) as marker:
            value = marker.read(limit + 1)
        return len(value) <= limit and value.strip() == b"native"
    except OSError:
        return False
    finally:
        os.close(fd)


class MapSender:
    def __init__(self, feed):
        self.tokens = PageTokens()
        self._feed = feed
        self._lock = Lock()
        self._attempts = {}
        self._started = deque(maxlen=max(count for count, _ in RATES))
        self._processes = set()
        self._closed = False
        atexit.register(self.close)

    def send(self, token: str, agent: str, text: str, attempt_id: str) -> tuple[int, dict]:
        """The status and body of the answer, or Refused when this request started nothing."""
        digest = hashlib.sha256(json.dumps([agent, text]).encode("ascii")).digest()
        attempt = self._known(attempt_id, digest)
        if attempt is None:
            target = self._target(agent)
            attempt, is_new = self._reserve(attempt_id, digest)
            if is_new:
                self.tokens.used(token)
                try:
                    attempt.status, attempt.body = self._run(*target, text)
                finally:
                    attempt.done.set()
        # The first request with this ID may still be running.
        attempt.done.wait(SEND_SECONDS + REAP_SECONDS)
        return attempt.status, attempt.body

    def close(self):
        with self._lock:
            self._closed = True
            for process in self._processes:
                self._kill_group(process)

    def _target(self, agent):
        record = self._feed.agent_records().get(agent)
        if record is None:
            raise Refused(404, "agent")
        root = project_root(record["_store"].parent, record["_team"])
        if root is None:
            raise Refused(404, "agent")
        return root, f'{record["_team"]}.{record["role"]}'

    def _known(self, attempt_id, digest):
        with self._lock:
            return self._match(attempt_id, digest)

    def _match(self, attempt_id, digest):
        attempt = self._attempts.get(attempt_id)
        if attempt is not None and attempt.digest != digest:
            raise Refused(409, "id")
        return attempt

    def _reserve(self, attempt_id, digest):
        """The attempt with this ID, kept before the send starts, so that a repeat finds it."""
        with self._lock:
            attempt = self._match(attempt_id, digest)
            if attempt is not None:
                return attempt, False
            if self._closed:
                raise Refused(503, "busy")
            now = monotonic()
            waits = [self._started[-count] + seconds - now for count, seconds in RATES if len(self._started) >= count]
            if waits and max(waits) > 0:
                raise Refused(429, "rate", int(max(waits)) + 1)
            self._started.append(now)
            self._attempts[attempt_id] = attempt = _Attempt(digest)
            return attempt, True

    def _run(self, root, receiver, text):
        library = Path(__file__).resolve().parents[1]
        teamctl = os.path.abspath(self._feed.teamctl)
        reply = map_reply_command(teamctl, self._feed.data_dir)
        if reply is None:
            return 502, {"why": "failed"}
        environment = {
            **{name: os.environ[name] for name in _KEPT_ENVIRONMENT if name in os.environ},
            "PATH": os.environ.get("PATH") or FIXED_PATH,
            "WOLFMUX_HOME": str(library),
            "WOLFMUX_DATA": str(self._feed.data_dir),
            "WOLFMUX_ROOT": str(root),
        }
        if reply.startswith("env "):
            # _map-send adds the numeric message ID in the same transaction as the insert.
            environment["WOLFMUX_MAP_REPLY_COMMAND"] = reply
        try:
            with self._lock:
                if self._closed:
                    return 502, {"why": "failed"}
                process = subprocess.Popen(
                    [teamctl, "_map-send", receiver], cwd=root, env=environment,
                    stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                    start_new_session=True,
                )
                self._processes.add(process)
        except OSError:
            return 502, {"why": "failed"}
        try:
            output, code = self._finish(process, text.encode("utf-8"))
        finally:
            with self._lock:
                self._kill_group(process)
                self._processes.discard(process)
        # The IDs are printed after the store has both messages, so they count whatever came later.
        lines = output.decode("ascii", "replace").split("\n")[:-1]
        if 1 <= len(lines) <= 2 and all(_STORED.fullmatch(line) for line in lines):
            return 200, {"status": "stored", "id": lines[0], "copy": lines[1] if len(lines) == 2 else None}
        if code is None or not 0 < code <= 128:
            return 504, {"why": "unknown"}
        return 502, {"why": "failed"}

    def _finish(self, process, text):
        """The output of the command and its exit code, or None when it had to be ended."""
        try:
            return process.communicate(text, timeout=SEND_SECONDS)[0], process.returncode
        except subprocess.TimeoutExpired:
            with self._lock:
                self._kill_group(process)
        try:
            return process.communicate(timeout=REAP_SECONDS)[0], None
        except subprocess.TimeoutExpired as error:
            return error.output or b"", None  # Something outside the group still holds the pipe.

    @staticmethod
    def _kill_group(process):
        # An unreaped leader keeps its process ID from being used by another group.
        if process.returncode is None:
            try:
                os.killpg(process.pid, signal.SIGKILL)
            except (ProcessLookupError, PermissionError):
                pass  # The group is gone, or macOS found only exited processes.

"""Private endpoint and process coordination for one Wolfmux data directory."""

from contextlib import contextmanager
from datetime import datetime
import errno
import fcntl
import hmac
import http.client
import io
import json
import os
from pathlib import Path
import re
import secrets
import socket
import stat
from time import monotonic, sleep


LOOPBACK = "127.0.0.1"
PROBE_PATH = "/api/ready"
PROOF_HEADER = "X-Wolfmux-Map-Proof"
_KEY = re.compile(r"[A-Za-z0-9_-]{43}")
_NONCE = re.compile(r"[0-9a-f]{32}")
_LIMIT = 512
WAIT_SECONDS = 5
COMING_MAX_BYTES = 16 * 1024
COMING_STATES = ("ready", "building", "review", "planned")


def _coming_payload(raw):
    data = json.loads(raw.decode("utf-8"))
    if not isinstance(data, dict) or data.keys() != {"updated", "items"}:
        raise ValueError("invalid coming list")
    updated = data["updated"]
    if not isinstance(updated, str) or len(updated) > 40:
        raise ValueError("invalid coming timestamp")
    stamp = datetime.fromisoformat(updated[:-1] + "+00:00" if updated.endswith("Z") else updated)
    if stamp.tzinfo is None:
        raise ValueError("coming timestamp needs a time zone")
    items = data["items"]
    if not isinstance(items, list) or len(items) > 20:
        raise ValueError("invalid coming items")
    for item in items:
        if not isinstance(item, dict) or item.keys() not in (
            {"title", "state", "target"}, {"title", "state", "target", "note"},
        ):
            raise ValueError("invalid coming item")
        if item["state"] not in COMING_STATES:
            raise ValueError("invalid coming state")
        for key, limit in (("title", 120), ("target", 40), ("note", 120)):
            value = item.get(key, "")
            if not isinstance(value, str) or len(value) > limit:
                raise ValueError("invalid coming text")
    return data


def endpoint_url(endpoint):
    return f"http://{LOOPBACK}:{endpoint['port']}/#key={endpoint['key']}"


def _proof(endpoint, direction, nonce):
    # Bind the proof to this port and direction. A listener on a recycled
    # port cannot reflect the request MAC or forward it to a different port.
    message = f"wolfmux-map-v1:{direction}:{endpoint['port']}:{nonce}".encode("ascii")
    return hmac.new(endpoint["key"].encode("ascii"), message, "sha256").hexdigest()


def accept_probe(endpoint, token):
    nonce, _, signature = token.partition(".")
    if not _NONCE.fullmatch(nonce):
        return None
    expected = _proof(endpoint, "request", nonce).encode("ascii")
    if hmac.compare_digest(signature.encode("utf-8", "replace"), expected):
        return _proof(endpoint, "response", nonce)
    return None


def answering(endpoint):
    nonce = secrets.token_hex(16)
    token = f"{nonce}.{_proof(endpoint, 'request', nonce)}"
    try:
        with socket.create_connection((LOOPBACK, endpoint["port"]), timeout=0.5) as connection:
            request = (
                f"HEAD {PROBE_PATH} HTTP/1.0\r\nHost: {LOOPBACK}:{endpoint['port']}\r\n"
                f"{PROOF_HEADER}: {token}\r\n\r\n"
            )
            connection.sendall(request.encode("ascii"))
            deadline = monotonic() + 0.5
            data = bytearray()
            while b"\r\n\r\n" not in data and len(data) < 8192:
                remaining = deadline - monotonic()
                if remaining <= 0:
                    return False
                connection.settimeout(remaining)
                chunk = connection.recv(1024)
                if not chunk:
                    return False
                data.extend(chunk)
        head, separator, _ = bytes(data).partition(b"\r\n\r\n")
        status, _, headers = head.partition(b"\r\n")
        if not separator or status.split()[:2] != [b"HTTP/1.0", b"200"]:
            return False
        proof = http.client.parse_headers(io.BytesIO(headers)).get_all(PROOF_HEADER, [])
        return len(proof) == 1 and hmac.compare_digest(
            proof[0].encode("utf-8", "replace"),
            _proof(endpoint, "response", nonce).encode("ascii"),
        )
    except (OSError, http.client.HTTPException):
        return False


def try_lock(fd):
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        return False
    return True


def wait_for_lock(fd, timeout=WAIT_SECONDS):
    deadline = monotonic() + timeout
    while not try_lock(fd):
        if monotonic() >= deadline:
            raise TimeoutError("map lock did not clear")
        sleep(0.05)


def _remove_owned_tree(parent, name, uid, device):
    # Work relative to open directory descriptors. Opening or removing a
    # directory never follows a link, even if an entry changes during cleanup.
    try:
        fd = os.open(name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=parent)
    except OSError as error:
        if error.errno in (errno.ENOENT, errno.ENOTDIR, errno.ELOOP):
            return
        raise
    try:
        opened = os.fstat(fd)
        if opened.st_uid != uid or opened.st_dev != device:
            return
        for entry in os.listdir(fd):
            try:
                info = os.stat(entry, dir_fd=fd, follow_symlinks=False)
                if info.st_uid != uid or info.st_dev != device:
                    continue
                if stat.S_ISDIR(info.st_mode):
                    _remove_owned_tree(fd, entry, uid, device)
                else:
                    os.unlink(entry, dir_fd=fd)
            except FileNotFoundError:
                continue
        current = os.stat(name, dir_fd=parent, follow_symlinks=False)
        if (current.st_dev, current.st_ino) == (opened.st_dev, opened.st_ino):
            os.rmdir(name, dir_fd=parent)
    except OSError as error:
        if error.errno not in (errno.ENOENT, errno.ENOTDIR, errno.ENOTEMPTY):
            raise
    finally:
        os.close(fd)


class MapRuntime:
    def __init__(self, data_dir, trial=False):
        data = Path(data_dir).resolve()
        data.mkdir(mode=0o700, parents=True, exist_ok=True)
        info = data.stat()
        if info.st_uid != os.getuid() or info.st_mode & 0o022:
            raise PermissionError("unsafe map data directory")
        # What every map reads: the coming list, and the prepared lists of commands.py.
        self.shared = data / "map"
        # Lock, stop file and scratch. The Mac trial app has its own, so that it and a map in
        # the browser can run side by side and neither stops or cleans up after the other.
        self.trial = trial
        self.directory = data / "map-trial" if trial else self.shared
        for directory in (self.shared, self.directory):
            directory.mkdir(mode=0o700, exist_ok=True)
            info = directory.lstat()
            if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid() or stat.S_IMODE(info.st_mode) != 0o700:
                raise PermissionError("unsafe map runtime directory")
        self.endpoint = self.directory / "endpoint.json"
        self.pending = self.directory / ".endpoint.tmp"
        self.stop = self.directory / "stop"
        self.app = self.directory / "app.serving"

    def read_coming(self):
        directory = os.open(self.shared, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        try:
            info = os.fstat(directory)
            if info.st_uid != os.getuid() or stat.S_IMODE(info.st_mode) != 0o700:
                raise PermissionError("unsafe map runtime directory")
            try:
                fd = os.open("coming.json", os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK,
                             dir_fd=directory)
            except FileNotFoundError:
                return {"updated": None, "items": []}
            try:  # os.fdopen refuses a directory and leaves it open, so the check comes first.
                info = os.fstat(fd)
                if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid():
                    raise PermissionError("unsafe coming file")
                if info.st_size > COMING_MAX_BYTES:
                    raise ValueError("coming file too large")
                with os.fdopen(fd, "rb", closefd=False) as handle:
                    raw = handle.read(COMING_MAX_BYTES + 1)
                if len(raw) > COMING_MAX_BYTES:
                    raise ValueError("coming file too large")
                return _coming_payload(raw)
            finally:
                os.close(fd)
        finally:
            os.close(directory)

    def clean_git_scratch(self):
        """Drop abandoned Steps folders before the new server starts reading."""
        fd = os.open(self.directory, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        try:
            info = os.fstat(fd)
            uid = os.getuid()
            if info.st_uid != uid or stat.S_IMODE(info.st_mode) != 0o700:
                raise PermissionError("unsafe map runtime directory")
            for name in os.listdir(fd):
                if name.startswith("git-"):
                    _remove_owned_tree(fd, name, uid, info.st_dev)
        finally:
            os.close(fd)

    @contextmanager
    def open_private(self, name):
        fd = os.open(self.directory / name, os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600)
        try:
            self._check_file(fd)
            yield fd
        finally:
            os.close(fd)

    @staticmethod
    def _check_file(fd):
        info = os.fstat(fd)
        if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid()
                or stat.S_IMODE(info.st_mode) != 0o600 or info.st_nlink != 1):
            raise PermissionError("unsafe map runtime file")
        return info

    def require_lease(self, fd):
        inherited = self._check_file(fd)
        lease = (self.directory / "server.lock").lstat()
        if (inherited.st_dev, inherited.st_ino) != (lease.st_dev, lease.st_ino) or not try_lock(fd):
            raise PermissionError("map worker did not inherit its lease")
        os.set_inheritable(fd, False)

    def read(self):
        try:
            fd = os.open(self.endpoint, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        except OSError as error:
            if error.errno in (errno.ENOENT, errno.ELOOP):
                return None
            raise
        try:  # os.fdopen refuses a directory and leaves it open, so the check comes first.
            self._check_file(fd)
            with os.fdopen(fd, "rb", closefd=False) as handle:
                record = json.loads(handle.read(_LIMIT))
        except (PermissionError, ValueError, RecursionError):
            return None
        finally:
            os.close(fd)
        if (isinstance(record, dict) and type(record.get("port")) is int
                and 0 < record["port"] <= 65535 and isinstance(record.get("key"), str)
                and _KEY.fullmatch(record["key"])):
            return record
        return None

    def publish(self, endpoint):
        fd = os.open(self.pending, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
        try:
            with os.fdopen(fd, "w", encoding="utf-8") as handle:
                json.dump(endpoint, handle)
                info = os.fstat(handle.fileno())
            os.replace(self.pending, self.endpoint)
            return info.st_dev, info.st_ino
        finally:
            self.pending.unlink(missing_ok=True)

    def owns(self, identity):
        try:
            info = self.endpoint.lstat()
        except FileNotFoundError:
            return False
        return (info.st_dev, info.st_ino) == identity

    def revoke(self):
        self.endpoint.unlink(missing_ok=True)
        self.pending.unlink(missing_ok=True)

    def request_stop(self):
        with self.open_private("stop"):
            pass
        self.revoke()

    def stop_requested(self):
        return self.stop.exists()

    def clear_stop(self):
        self.stop.unlink(missing_ok=True)

    # The Mac app publishes no address. This empty file tells `teamctl map` who holds
    # server.lock; without the held lock it means nothing.
    def mark_app(self):
        self.clear_app()
        with self.open_private(self.app.name):
            pass

    def app_marked(self):
        return self.app.exists()

    def clear_app(self):
        self.app.unlink(missing_ok=True)

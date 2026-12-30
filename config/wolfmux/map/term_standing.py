"""The switch "Let me type into agents" of the Mac app: who may set it, and how it is remembered.

The record only remembers the person's choice. It is NOT the lock, and it does not protect against other
programs of the same account. The lock is the way the right travels: only over the socket that the app made for the
server it started, only to the page in the app's own window, and keys only while the person acts there.
Nothing of this may stand in for an answer in the person's name (`teamctl map confirm`).
"""

from __future__ import annotations

import ctypes
import json
import os
from pathlib import Path
import plistlib
import secrets
import stat
import subprocess
import sys
from threading import Lock
from time import time

from term_grant import peer_pid

RECORD_NAME = "typing-right.json"
VERSION = 1
PURPOSE = "type-into-agents"
RECORD_LIMIT = 8192
CODESIGN = "/usr/bin/codesign"
CODESIGN_SECONDS = 15
OUR_APP = '=identifier "dev.wolfmux.map"'  # As app/build.sh signs it.
PATH_LIMIT = 4096

BAD_RECORD = "The saved choice could not be read safely, so typing is off. Turn it on again."
NOT_THE_APP = "Wolfmux Map could not check itself, so typing is off. Quit it and open it again."
NOT_SAVED = "The choice could not be saved, so typing stays off."
NOT_REMOVED = "Typing is off now, but the saved choice could not be removed. It may be on again at the next start."


class StandingProblem(Exception):
    """With a text for the person, in one line."""


def _program_of(pid):
    """The program file of a process, as the system knows it."""
    buffer = ctypes.create_string_buffer(PATH_LIMIT)
    length = ctypes.CDLL("/usr/lib/libproc.dylib").proc_pidpath(pid, buffer, PATH_LIMIT)
    return os.fsdecode(buffer.value) if length > 0 else None


def app_behind(channel):
    """The Mac app that started this server and holds the other end of `channel`, or None.

    The signature has to be whole and carry our identifier. It shows that the bundle is intact, not who made it.
    It stops mistakes, not another program of the same account. One such mistake is a script run by Apple's
    python3, which is a signed app too. The hash of the code is not pinned: every new build would ask again."""
    if sys.platform != "darwin":
        return None
    try:
        parent = os.getppid()
        if parent <= 1 or peer_pid(channel) != parent:
            return None
        program = _program_of(parent)
        if program is None:
            return None
        app = Path(program).parents[2]
        with open(app / "Contents/Info.plist", "rb") as handle:
            name = plistlib.load(handle)["CFBundleExecutable"]
        if app.suffix != ".app" or Path(program) != app / "Contents/MacOS" / name:
            return None
        done = subprocess.run(
            [CODESIGN, "--verify", "--strict", "-R", OUR_APP, str(app)], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL, timeout=CODESIGN_SECONDS, env={"PATH": "/usr/bin:/bin"},
        )
        # The parent can end meanwhile, and its number can go to another process.
        if done.returncode != 0 or os.getppid() != parent or peer_pid(channel) != parent:
            return None
    except (OSError, ValueError, LookupError, TypeError, plistlib.InvalidFileException, subprocess.SubprocessError):
        return None
    return str(app)


class Standing:
    """The switch of one server that the app started. A server with a port never makes one."""

    def __init__(self, directory, data_dir, channel, grant, app=app_behind):
        self._path = Path(directory) / RECORD_NAME
        self._data = os.path.realpath(data_dir)
        self._channel = channel
        self._grant = grant
        self._app = app
        self._changing = Lock()
        self._since = None
        self._problem = None

    def state(self):
        since = self._since
        return {"on": since is not None, "since": since, "problem": self._problem}

    def restore(self):
        """At the start: on only if everything holds. Anything unclear is off, and says so."""
        with self._changing:
            try:
                record = self._read()
                if record is None:
                    return
                app = self._app(self._channel)
                if app is None:
                    raise StandingProblem(NOT_THE_APP)
                if record != self._record(app, record.get("since")) or type(record["since"]) is not int:
                    raise StandingProblem(BAD_RECORD)
            except StandingProblem as problem:
                self._problem = str(problem)
                return
            self._since = record["since"]
            self._grant.stand(True)

    def turn_on(self):
        """The app says that the person has just proven who they are."""
        with self._changing:
            if self._since is not None:
                return
            app = self._app(self._channel)
            if app is None:
                raise StandingProblem(NOT_THE_APP)
            since = int(time())
            try:
                self._write(self._record(app, since))
            except OSError:
                raise StandingProblem(NOT_SAVED) from None
            self._since, self._problem = since, None
            self._grant.stand(True)

    def turn_off(self):
        # The right and the terminals first: they do not wait for a check or for the disk.
        self._grant.stand(False)
        with self._changing:
            self._since = self._problem = None
            self._grant.stand(False)  # Once more: a switch-on may have come in between.
            try:
                self._path.unlink(missing_ok=True)
            except OSError:
                self._problem = NOT_REMOVED
                raise StandingProblem(NOT_REMOVED) from None

    def _record(self, app, since):
        return {"version": VERSION, "purpose": PURPOSE, "data": self._data, "uid": os.getuid(), "app": app,
                "since": since}

    def _read(self):
        try:
            fd = os.open(self._path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        except FileNotFoundError:
            return None
        except OSError:
            raise StandingProblem(BAD_RECORD) from None
        try:
            info = os.fstat(fd)
            if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid()
                    or stat.S_IMODE(info.st_mode) != 0o600 or info.st_nlink != 1):
                raise StandingProblem(BAD_RECORD)
            record = json.loads(os.read(fd, RECORD_LIMIT))
        except (OSError, ValueError, RecursionError):
            raise StandingProblem(BAD_RECORD) from None
        finally:
            os.close(fd)
        if not isinstance(record, dict):
            raise StandingProblem(BAD_RECORD)
        return record

    def _write(self, record):
        part = self._path.with_name(f".{RECORD_NAME}.{secrets.token_hex(8)}")
        fd = os.open(part, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
        try:
            with os.fdopen(fd, "w", encoding="utf-8") as handle:
                json.dump(record, handle)
                handle.flush()
                os.fsync(handle.fileno())
            os.replace(part, self._path)
        except OSError:
            part.unlink(missing_ok=True)
            raise

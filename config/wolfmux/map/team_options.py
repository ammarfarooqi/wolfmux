"""What the form "New team" can offer: the known projects and the models, as `teamctl map team options` says.

Read only. Founding itself goes from the Mac app to teamctl and never through this server."""

import json
import subprocess
import threading
import time

FRESH = 30  # seconds
WAIT = 20
TEXT_LIMIT = 200


def _text(value):
    return isinstance(value, str) and 0 < len(value) <= TEXT_LIMIT


def _rows(value, names):
    if not isinstance(value, list):
        raise ValueError("not a list")
    rows = [{name: row[name] for name in names} for row in value]
    if not all(_text(text) for row in rows for text in row.values()):
        raise ValueError("not a text")
    return rows


def checked(output):
    """Only the names the page needs, or an error: a part that cannot be read is not "none"."""
    said = json.loads(output)
    models = _rows(said["models"], ("key", "name"))
    default = said["default"] if said["default"] in [one["key"] for one in models] else None
    return {"projects": _rows(said["projects"], ("id", "name")), "models": models, "default": default}


class TeamOptions:
    def __init__(self, data_dir, teamctl):
        self._command = ["env", f"WOLFMUX_DATA={data_dir}", teamctl, "map", "team", "options"]
        self._lock = threading.Lock()
        self._body = None
        self._until = 0.0

    def response(self):
        """The JSON as bytes. Raises when teamctl does not answer; nothing old is shown then."""
        with self._lock:
            if self._body is None or time.monotonic() >= self._until:
                self._body = None
                done = subprocess.run(self._command, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                      stderr=subprocess.DEVNULL, timeout=WAIT, check=True)
                self._body = json.dumps(checked(done.stdout)).encode("utf-8")
                self._until = time.monotonic() + FRESH
            return self._body

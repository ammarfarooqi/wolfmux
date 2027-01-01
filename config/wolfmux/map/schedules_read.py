"""The Map's read-only projection of the local schedule store."""

from contextlib import closing, contextmanager
import os
from pathlib import Path
import sqlite3
import stat


PATH = "/api/schedules"
_SUMMARY = """
    id, project, team, role, action, title, time, zone, days, catch_up,
    expires_at, paused, next_at, last_at, last_result, last_reason
"""


@contextmanager
def _private_file(path, flags):
    parent = path.parent.lstat()
    if (not stat.S_ISDIR(parent.st_mode) or parent.st_uid != os.getuid()
            or stat.S_IMODE(parent.st_mode) != 0o700):
        raise PermissionError("unsafe schedule folder")
    fd = os.open(path, flags | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600)
    try:
        info = os.fstat(fd)
        if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid()
                or stat.S_IMODE(info.st_mode) != 0o600 or info.st_nlink != 1):
            raise PermissionError("unsafe schedule store")
        yield
    finally:
        os.close(fd)


def read_schedules(directory, now):
    path = Path(directory).absolute() / "schedules.db"
    schedules = []
    try:
        with _private_file(path, os.O_RDONLY), closing(
            sqlite3.connect(f"{path.as_uri()}?mode=ro", uri=True, timeout=2)
        ) as db:
            db.row_factory = sqlite3.Row
            db.execute("PRAGMA trusted_schema = OFF")
            for row in db.execute(f"SELECT {_SUMMARY} FROM schedule ORDER BY next_at IS NULL, next_at, rowid"):
                item = dict(row)
                item["days"] = [int(day) for day in item["days"]]
                item["paused"] = bool(item["paused"])
                item["catch_up"] = bool(item["catch_up"])
                item["expired"] = item["expires_at"] <= now
                if item["expired"]:
                    item["next_at"] = None
                schedules.append(item)
    except FileNotFoundError:
        pass
    return {"at": now, "schedules": schedules}

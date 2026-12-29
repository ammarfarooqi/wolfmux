"""Read-only dashboard and native-store data for Wolfmux Map."""

import base64
from contextlib import contextmanager
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import re
import sqlite3
import subprocess
from threading import Lock, Thread
from time import monotonic, time


def _iso(epoch):
    return datetime.fromtimestamp(epoch, timezone.utc).isoformat().replace("+00:00", "Z")


def _timestamp(value):
    return datetime.fromisoformat(value.replace("Z", "+00:00")).timestamp()


@contextmanager
def _store(path):
    with_path = sqlite3.connect(path.as_uri() + "?mode=ro", uri=True, timeout=0.05)
    with_path.row_factory = sqlite3.Row
    try:
        with_path.execute("BEGIN")
        version = with_path.execute("SELECT schema_version FROM meta").fetchone()
        if version is None or version[0] < 3:
            raise sqlite3.OperationalError("older schema")
        yield with_path
    finally:
        with_path.close()


def _project(spec):
    project_id = spec["project"]
    project = {"id": project_id, "root": spec["root"], "teams": []}
    for row in spec["teams"]:
        name = row["team"]
        team_id = f"{project_id}/{name}"
        team = {
            "id": team_id, "name": name,
            "state": row["state"] if row["state"] in ("running", "orphaned") else "stopped",
            "founder": row.get("founder"), "is_hub": name == "cto", "agents": [],
        }
        project["teams"].append(team)
        for agent in row["agents"]:
            role = agent["role"]
            context = re.search(r"(\d+)%$", agent.get("context") or "")
            wrote_at = agent.get("transcript_written_at")
            team["agents"].append({
                "id": f"{team_id}/{role}", "role": role, "kind": agent["kind"],
                "state": "running" if agent["state"] == "running" else "stopped",
                "model": agent.get("model"), "branch": agent.get("branch"),
                "context_percent": int(context[1]) if context else None,
                "cpu_percent": agent.get("cpu_percent"), "rss_kb": agent.get("rss_kb"),
                "wrote_at": _iso(wrote_at) if wrote_at is not None else None,
                "tasks": [],
            })
    return project


def _encode(positions):
    return base64.urlsafe_b64encode(json.dumps(positions, separators=(",", ":")).encode()).decode().rstrip("=")


def _decode(cursor):
    try:
        positions = json.loads(base64.urlsafe_b64decode(cursor + "=" * (-len(cursor) % 4)))
        if not isinstance(positions, dict) or any(
            not isinstance(pair, list) or len(pair) != 2
            or any(type(index) is not int or not 0 <= index < 2**63 for index in pair)
            for pair in positions.values()
        ):
            raise ValueError
    except (ValueError, TypeError) as error:
        raise ValueError("invalid cursor") from error
    return positions


_EVENT_SQL = """
    SELECT e.rowid AS id, e.at, e.actor, e.kind, e.ref, t.title,
           CASE WHEN e.kind = 'status' THEN json_extract(e.detail, '$.to') END AS status,
           CASE e.kind
               WHEN 'status' THEN json_extract(e.detail, '$.assignee')
               WHEN 'task_claim' THEN e.actor
               ELSE (SELECT json_extract(s.detail, '$.assignee')
                     FROM event s WHERE s.kind = 'status' AND s.ref = e.ref
                       AND s.rowid < e.rowid ORDER BY s.rowid LIMIT 1)
           END AS assignee
    FROM event e LEFT JOIN task t ON e.ref = 't' || t.id
    WHERE e.rowid > ? AND e.kind IN ('status', 'task_create', 'task_claim')
    ORDER BY e.rowid LIMIT ?
"""


class Feed:
    """Collect snapshots on demand in the background, with independent event cursors."""

    def __init__(self, data_dir: str, teamctl: str):
        self.data_dir = Path(data_dir).absolute()
        self.teamctl = teamctl
        self._lock = Lock()
        self._last_request = self._last_refresh = float("-inf")
        self._refreshing = False
        self._cache = {
            "at": _iso(time()), "stale_seconds": 0, "projects": [], "trouble": [],
            "problems": [{"project": None, "what": "Dashboard sampling in progress"}],
        }

    def _dirs(self):
        state = self.data_dir / "state"
        return sorted(path for path in state.glob("*") if path.is_dir())

    def snapshot(self) -> dict:
        with self._lock:
            now = monotonic()
            self._last_request = now
            if not self._refreshing and now - self._last_refresh >= 30:
                self._refreshing = True
                self._last_refresh = now
                Thread(target=self._refresh, daemon=True).start()
            cache = self._cache
        return {**cache, "stale_seconds": max(0, int(time() - _timestamp(cache["at"])))}

    def _refresh(self):
        try:
            output = subprocess.run(
                [self.teamctl, "dashboard", "--once", "--json", "--no-tick"],
                check=True, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=25,
                env={**os.environ, "WOLFMUX_DATA": str(self.data_dir)},
            )
            dashboard = json.loads(output.stdout)
            _timestamp(dashboard["at"])
            snapshot = {
                "at": dashboard["at"],
                "problems": [{"project": key, "what": "Dashboard project unreadable"}
                             for key in dashboard.get("unreadable_projects", [])],
                "projects": [_project(spec) for spec in dashboard["projects"]],
                "trouble": [],
            }
        except (OSError, subprocess.SubprocessError, ValueError, TypeError, KeyError, OverflowError):
            with self._lock:
                old = self._cache
                self._cache = {**old, "problems": [
                    problem for problem in old["problems"] if problem["project"] is not None
                ] + [{"project": None, "what": "Dashboard command failed"}]}
                self._refreshing = False
            return
        with self._lock:
            self._cache = snapshot
            self._refreshing = False

    def _addresses(self, dirs):
        identities = {}
        for path in dirs:
            teams = [("default", path)]
            teams.extend((team.name, team) for team in (path / "teams").glob("*") if team.is_dir())
            for name, state in teams:
                for agent in (state / "agents").glob("*.json"):
                    role = agent.stem
                    identities[path.name, f"{name}.{role}"] = f"{path.name}/{name}/{role}"
        with self._lock:
            for project in self._cache["projects"]:
                for team in project["teams"]:
                    for agent in team["agents"]:
                        identities[project["id"], f'{team["name"]}.{agent["role"]}'] = agent["id"]
        return identities

    @staticmethod
    def _resolve(project, address, identities):
        if not address:
            return None
        if ":" in address:
            project, address = address.split(":", 1)
        if address == "human":
            return "human"
        if "." not in address:
            address = "default." + address
        return identities.get((project, address))

    def events(self, after: str | None, limit: int = 200) -> dict:
        limit = max(1, min(limit, 200))
        positions = _decode(after) if after is not None else {}
        dirs = self._dirs()
        identities = self._addresses(dirs) if after is not None else {}
        streams = []
        for path in dirs:
            project = path.name
            try:
                with _store(path / "store.db") as db:
                    if after is None:
                        positions[project] = [
                            db.execute(f"SELECT COALESCE(MAX({column}), 0) FROM {table}").fetchone()[0]
                            for table, column in (("msg", "id"), ("event", "rowid"))
                        ]
                        continue
                    current = positions.setdefault(project, [0, 0])
                    messages = db.execute(
                        "SELECT id, created_at, sender, recipient, subject FROM msg "
                        "WHERE id > ? ORDER BY id LIMIT ?", (current[0], limit),
                    ).fetchall()
                    tasks = db.execute(_EVENT_SQL, (current[1], limit)).fetchall()
                    streams.extend(((project, 0, iter(messages)), (project, 1, iter(tasks))))
            except sqlite3.Error:
                continue

        # Advance each stream only through rows we have actually consumed. The oldest
        # head wins, while a timestamp sampled before BEGIN IMMEDIATE may be out of order.
        pending = [(project, source, rows, next(rows, None)) for project, source, rows in streams]
        events = []
        while pending and len(events) < limit:
            pending = [entry for entry in pending if entry[3] is not None]
            if not pending:
                break
            index = min(range(len(pending)), key=lambda i: (pending[i][3][1], pending[i][:2]))
            project, source, rows, row = pending[index]
            pending[index] = (project, source, rows, next(rows, None))
            positions[project][source] = row["id"]
            if source == 0:
                event = {
                    "key": f'{project}/msg/{row["id"]}', "at": row["created_at"],
                    "kind": "message", "ref": f'm{row["id"]}', "subject": row["subject"],
                    "from": self._resolve(project, row["sender"], identities),
                    "to": self._resolve(project, row["recipient"], identities), "status": None,
                }
            else:
                status = row["kind"] == "status"
                if not status and not row["assignee"]:
                    continue
                event = {
                    "key": f'{project}/event/{row["id"]}', "at": row["at"],
                    "kind": "task_status" if status else "task_assigned",
                    "ref": row["ref"], "subject": row["title"] or "",
                    "from": self._resolve(project, row["actor"], identities),
                    "to": self._resolve(project, row["assignee"], identities),
                    "status": row["status"],
                }
            events.append(event)
        events.sort(key=lambda event: event["at"])
        return {"cursor": _encode(positions), "events": events}

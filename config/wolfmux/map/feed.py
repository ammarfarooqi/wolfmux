"""Read-only dashboard and native-store data for Wolfmux Map."""

from __future__ import annotations

import base64
from contextlib import contextmanager
from datetime import date, datetime, time as wall_time, timezone
from heapq import merge
import json
import os
from pathlib import Path
import re
import signal
import sqlite3
import subprocess
import sys
from threading import Lock, Thread
from time import monotonic, time


# The map already shows the registry while the live reading finishes. Give the
# dashboard room to finish when process scheduling is slow on a loaded machine.
DASHBOARD_TIMEOUT = 120
CLOSE_TIMEOUT = 1.5
# Senders set no limit on subjects and titles, and the map shows only a line.
TEXT_LIMIT = 200
OPEN_STATUSES = ("open", "in_progress", "blocked", "review")


def _iso(epoch):
    return datetime.fromtimestamp(epoch, timezone.utc).isoformat().replace("+00:00", "Z")


def _timestamp(value):
    return datetime.fromisoformat(value.replace("Z", "+00:00")).timestamp()


class StoreProblem(Exception):
    pass


class FeedClosed(Exception):
    pass


@contextmanager
def _store(path):
    if path.is_symlink():
        raise StoreProblem("Store unreadable")
    if not path.is_file():
        raise StoreProblem("Store missing")
    db = sqlite3.connect(path.as_uri() + "?mode=ro", uri=True, timeout=0.05)
    db.row_factory = sqlite3.Row
    try:
        db.execute("BEGIN")
        version = db.execute("SELECT schema_version FROM meta").fetchone()
        if not version or not isinstance(version[0], int) or version[0] < 1:
            raise StoreProblem("Older store schema")
        yield db, version[0]
    finally:
        db.close()


def _problem(error):
    if isinstance(error, StoreProblem):
        return str(error)
    if isinstance(error, sqlite3.Error):
        # SQLite errors are used only to classify the condition. Keep raw input out
        # of problems, including SQL values and OS paths printed by subprocesses.
        message = str(error).lower()
        if "locked" in message or "busy" in message:
            return "Store busy"
        if "no such table" in message or "no such column" in message:
            return "Older store schema"
    return "Store unreadable"


def _team_dirs(path):
    yield "default", path
    teams = path / "teams"
    if teams.is_symlink():
        return
    for team in sorted(teams.glob("*")):
        if not team.is_symlink() and team.is_dir():
            yield team.name, team


def _read_object(path):
    if path.is_symlink() or not path.is_file():
        return {}
    try:
        data = json.loads(path.read_text())
    except (OSError, ValueError, RecursionError):
        return {}
    return data if isinstance(data, dict) else {}


def _trouble(kind, text, agent=None, team=None, since=None, count=None):
    return {"kind": kind, "text": text, "agent": agent, "team": team,
            "since": since, "count": count}


def _task_team(assignee):
    return assignee.partition(".")[0] if "." in assignee else "default"


def _local_midnight():
    return _iso(datetime.combine(date.today(), wall_time.min).timestamp())


def _human_inbox(path):
    # This is the same physical, atomically replaced index used by the badge and
    # mail popup. A grant can route many project badges to the CTO's index.
    # Traversing each actual project index once avoids counting those aliases.
    if path.is_symlink() or not path.is_file():
        return 0, None
    count = 0
    oldest = None
    try:
        with path.open("rb") as inbox:
            for line in inbox:
                fields = line.split(b"\x1f", 4)
                if len(fields) < 4 or not fields[0]:
                    continue
                count += 1
                try:
                    epoch = int(fields[3])
                    if epoch > 0 and (oldest is None or epoch < oldest):
                        oldest = epoch
                except ValueError:
                    pass
    except OSError:
        return 0, None
    try:
        return count, _iso(oldest) if oldest is not None else None
    except (OverflowError, ValueError, OSError):
        return count, None


def _project(spec, *, recorded=False):
    project_id = spec["project"]
    project = {"id": project_id, "teams": []}
    for row in spec["teams"]:
        name = row["team"]
        team_id = f"{project_id}/{name}"
        team = {
            "id": team_id, "name": name,
            "founder": row.get("founder"), "is_hub": name == "cto", "agents": [],
            "counts": dict.fromkeys((*OPEN_STATUSES, "done_today")), "focus": None,
        }
        project["teams"].append(team)
        for agent in row["agents"]:
            role = agent["role"]
            context = re.search(r"(\d+)%$", agent.get("context") or "")
            wrote_at = agent.get("transcript_written_at")
            state = None
            if not recorded:
                state = "running" if agent["state"] == "running" else "stopped"
            team["agents"].append({
                "id": f"{team_id}/{role}", "role": role, "kind": agent["kind"],
                "state": state,
                "model": agent.get("model"), "branch": agent.get("branch"),
                "context_percent": int(context[1]) if context else None,
                "cpu_percent": agent.get("cpu_percent"), "rss_kb": agent.get("rss_kb"),
                "wrote_at": _iso(wrote_at) if wrote_at is not None else None,
                "tasks": [], "approval": None,
            })
        running = [agent for agent in team["agents"] if agent["state"] == "running"]
        if recorded:
            team["state"] = None
        elif not running:
            team["state"] = "stopped"
        elif any(agent["kind"] == "lead" for agent in running):
            team["state"] = "running"
        else:
            team["state"] = "orphaned"
    return project


def _encode(positions):
    return base64.urlsafe_b64encode(json.dumps(positions, separators=(",", ":")).encode()).decode().rstrip("=")


def _decode(cursor):
    def valid_id(index):
        return type(index) is int and 0 <= index < 2**63

    def valid_stream(stream):
        if not isinstance(stream, list) or len(stream) != 4:
            return False
        base, upper, at, index = stream
        return (all(valid_id(value) for value in (base, upper, index)) and base <= upper
                and isinstance(at, str) and len(at) <= 40 and (not index or base < index <= upper))

    try:
        positions = json.loads(base64.b64decode(cursor + "=" * (-len(cursor) % 4),
                                               altchars=b"-_", validate=True))
        if not isinstance(positions, dict) or any(
            not isinstance(pair, list) or len(pair) != 2
            or not all(valid_stream(stream) for stream in pair)
            for pair in positions.values()
        ):
            raise ValueError
    except (ValueError, TypeError, RecursionError) as error:
        raise ValueError("invalid cursor") from error
    return positions


_MSG_SQL = f"""
    SELECT id, created_at AS at, sender, recipient,
           substr(subject, 1, {TEXT_LIMIT}) AS subject FROM msg
    WHERE id > ? AND id <= ? AND (created_at, id) > (?, ?)
    ORDER BY created_at, id LIMIT ?
"""

_EVENT_KINDS = "kind IN ('status', 'task_create', 'task_claim')"
_EVENT_SQL = f"""
    WITH entries AS (
        SELECT e.rowid AS id, e.at, e.actor, e.kind, e.ref,
               substr(t.title, 1, {TEXT_LIMIT}) AS title,
               CASE WHEN e.kind = 'status' AND json_valid(e.detail)
                    THEN json_extract(e.detail, '$.to') END AS status,
               CASE WHEN e.kind = 'status' AND json_valid(e.detail)
                    THEN json_extract(e.detail, '$.from') END AS previous_status,
               operation.kind AS operation_kind, operation.actor AS operation_actor,
               CASE
                   WHEN e.kind = 'status' AND json_valid(e.detail)
                       THEN json_extract(e.detail, '$.assignee')
                   WHEN e.kind = 'task_claim' AND NOT EXISTS (
                       SELECT 1 FROM event c WHERE c.kind = 'task_claim' AND c.ref = e.ref
                           AND c.rowid < e.rowid
                   ) AND initial.assignee = ''
                       THEN e.actor
                   WHEN e.kind = 'task_create' THEN initial.assignee
               END AS assignee
        FROM event e LEFT JOIN task t ON t.id = CAST(substr(e.ref, 2) AS INTEGER)
        LEFT JOIN (
            SELECT rowid AS id, CASE WHEN json_valid(detail)
                THEN json_extract(detail, '$.assignee') END AS assignee FROM event
        ) initial ON e.kind <> 'status' AND initial.id = (
            SELECT s.rowid FROM event s WHERE s.kind = 'status' AND s.ref = e.ref
                AND s.rowid < e.rowid AND (CASE WHEN json_valid(s.detail)
                    THEN json_extract(s.detail, '$.from') END) = ''
            ORDER BY s.rowid LIMIT 1
        )
        -- The trigger writes first and the command's audit row follows in the
        -- same transaction. The next status row prevents crossing transitions
        -- that share a second. Clock audit rows do not identify the command.
        LEFT JOIN event operation ON e.kind = 'status' AND operation.at = e.at
            AND operation.rowid = (
                SELECT next.rowid FROM event next
                WHERE next.ref = e.ref AND next.rowid > e.rowid
                    AND next.kind IN ('status', 'task_create', 'task_claim', 'task_status',
                        'task_close', 'task_accept', 'task_review', 'task_reopen')
                ORDER BY next.rowid LIMIT 1
            )
        WHERE e.rowid > ? AND e.rowid <= ? AND (e.at, e.rowid) > (?, ?)
            AND e.kind IN ('status', 'task_create', 'task_claim')
    )
    SELECT id, at, actor, kind, ref, title, status, assignee,
           COALESCE(NULLIF(actor, ''), CASE
               WHEN operation_kind = 'task_create' AND previous_status = '' THEN operation_actor
               WHEN operation_kind IN ('task_claim', 'task_reopen')
                   AND status = 'in_progress' THEN operation_actor
               WHEN operation_kind IN ('task_close', 'task_accept')
                   AND status = 'closed' THEN operation_actor
               WHEN operation_kind = 'task_review' AND status = 'review' THEN operation_actor
               WHEN operation_kind = 'task_status' THEN operation_actor
           END) AS changed_by
    FROM entries
    WHERE (kind = 'status' AND status IS NOT NULL) OR COALESCE(assignee, '') <> ''
    ORDER BY at, id LIMIT ?
"""

# Message IDs are AUTOINCREMENT. Task audit rowids stay allocated because the
# native store only deletes message audit rows. Basing the tip on task rows also
# lets us see inserts that reuse the rowid of a deleted message audit tail.
_STREAMS = (
    ("SELECT COALESCE(MAX(id), 0) FROM msg", _MSG_SQL),
    (f"SELECT COALESCE(MAX(rowid), 0) FROM event NOT INDEXED WHERE {_EVENT_KINDS}", _EVENT_SQL),
)


def _position(index=0):
    return [index, index, "", 0]


class Feed:
    """Collect snapshots on demand in the background, with independent event cursors."""

    def __init__(self, data_dir: str, teamctl: str):
        self.data_dir = Path(data_dir).absolute()
        self.teamctl = teamctl
        self._lock = Lock()
        self._last_refresh = float("-inf")
        self._refreshing = False
        self._last_good_snapshot = None
        self._closed = False
        self._process = None
        self._thread = None
        self._cache = {
            "at": _iso(time()), "projects": self._recorded_projects(), "trouble": [],
            "problems": [{"project": None, "what": "Live state is still being read."}],
        }

    def _dirs(self):
        state = self.data_dir / "state"
        return sorted(path for path in state.iterdir()
                      if not path.name.startswith(".") and not path.is_symlink() and path.is_dir())

    def _recorded_projects(self):
        # The registry is independent of tmux and transcripts. Its identity and
        # model fields are records, so none of its process state is projected.
        projects = []
        try:
            dirs = self._dirs()
        except OSError:
            return projects
        for path in dirs:
            teams = []
            for name, team_path in _team_dirs(path):
                if not re.fullmatch(r"[a-z0-9](?:[a-z0-9-]{0,48}[a-z0-9])?", name):
                    continue
                if name == "default" and team_path != path:
                    continue
                agents_path = team_path / "agents"
                if agents_path.is_symlink():
                    continue
                agents = []
                founder = None
                for file in sorted(agents_path.glob("*.json")):
                    role = file.stem
                    if not re.fullmatch(r"[A-Za-z0-9](?:[A-Za-z0-9-]{0,30}[A-Za-z0-9])?", role):
                        continue
                    record = _read_object(file)
                    if record.get("role") != role:
                        continue
                    kind, model, branch = record.get("kind"), record.get("model"), record.get("branch")
                    if kind == "lead" and isinstance(record.get("spawned_by"), str):
                        founder = record["spawned_by"][:TEXT_LIMIT] or None
                    agents.append({
                        "role": role, "kind": kind if kind in ("lead", "worker") else None,
                        "model": (model[:TEXT_LIMIT] or None) if isinstance(model, str) else None,
                        "branch": (branch[:TEXT_LIMIT] or None) if isinstance(branch, str) else None,
                    })
                if not agents and not _read_object(team_path / "meta.json").get("session"):
                    continue
                agents.sort(key=lambda agent: (agent["kind"] != "lead", agent["role"]))
                teams.append({"team": name, "founder": founder, "agents": agents})
            if teams:
                projects.append(_project({"project": path.name, "teams": teams}, recorded=True))
        return projects

    def snapshot(self) -> dict:
        with self._lock:
            now = monotonic()
            if not self._closed and not self._refreshing and now - self._last_refresh >= 30:
                self._refreshing = True
                self._last_refresh = now
                self._thread = Thread(target=self._refresh, daemon=True)
                self._thread.start()
            cache = self._cache
        return {**cache, "stale_seconds": max(0, int(time() - _timestamp(cache["at"])))}

    def close(self) -> None:
        """Stop a running dashboard and refuse new ones. Safe to call more than once."""
        with self._lock:
            self._closed = True
            if self._process is not None:
                self._kill_group(self._process)
            thread = self._thread
        if thread is not None:
            thread.join(CLOSE_TIMEOUT)

    @staticmethod
    def _kill_group(process):
        # The dashboard only reads, so there is nothing for it to tidy up. An
        # unreaped leader keeps its process ID from being used by another group.
        if process.returncode is None:
            try:
                os.killpg(process.pid, signal.SIGKILL)
            except (ProcessLookupError, PermissionError):
                pass  # The group is gone, or macOS found only exited processes.

    def _run_dashboard(self):
        command = ["env", f"WOLFMUX_DATA={self.data_dir}", "WOLFMUX_DASHBOARD_MAP=1", self.teamctl,
                   "dashboard", "--once", "--json", "--no-tick"]
        with self._lock:
            if self._closed:
                raise FeedClosed
            # Its own process group lets one signal also reach its children.
            process = subprocess.Popen(
                command, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                stderr=subprocess.DEVNULL, start_new_session=True,
            )
            self._process = process
        with process:
            try:
                output, _ = process.communicate(timeout=DASHBOARD_TIMEOUT)
            finally:
                with self._lock:
                    self._kill_group(process)
                    self._process = None
                    closed = self._closed
        if closed:
            raise FeedClosed
        if process.returncode:
            # Its stderr can hold paths, so the terminal gets only the exit code.
            print(f"wolfmux map dashboard: exit code {process.returncode}", file=sys.stderr)
            raise subprocess.CalledProcessError(process.returncode, "dashboard")
        return json.loads(output)

    def _refresh(self):
        snapshot = None
        try:
            snapshot = self._collect()
        except FeedClosed:
            pass
        except (OSError, ValueError, TypeError, KeyError, OverflowError):
            with self._lock:
                snapshot = {**self._cache, "problems": [
                    {"project": None, "what": "Snapshot sampling failed"},
                ]}
        finally:
            with self._lock:
                if snapshot is not None:
                    self._cache = snapshot
                self._refreshing = False

    def _collect(self):
        problems = []
        dashboard_error = None
        try:
            dashboard = self._run_dashboard()
            _timestamp(dashboard["at"])
            projects = [_project(spec) for spec in dashboard["projects"]]
        except subprocess.TimeoutExpired:
            dashboard_error = f"Dashboard command timed out after {DASHBOARD_TIMEOUT} s"
        except subprocess.CalledProcessError as error:
            dashboard_error = f"Dashboard command failed (exit code {error.returncode})"
        except OSError:
            dashboard_error = "Dashboard command could not start"
        except (ValueError, TypeError, KeyError, AttributeError, OverflowError, RecursionError):
            dashboard_error = "Dashboard command returned unreadable data"
        if dashboard_error:
            if self._last_good_snapshot is not None:
                good = self._last_good_snapshot
                return {**good, "problems": [
                    *good["problems"], {"project": None, "what": dashboard_error},
                ]}
            problems.append({"project": None, "what": "Live state could not be read. " + dashboard_error})
            projects = self._recorded_projects()
            dashboard = {"at": self._cache["at"]}
        problems.extend({"project": key, "what": "Dashboard project unreadable"}
                        for key in dashboard.get("unreadable_projects", []))
        trouble = []
        by_project = {project["id"]: project for project in projects}
        try:
            dirs = self._dirs()
        except FileNotFoundError:
            dirs = []
        except OSError:
            dirs = []
            problems.append({"project": None, "what": "Project state unreadable"})
        paths = {path.name: path for path in dirs}
        for key in sorted(by_project.keys() | paths.keys()):
            path = paths.get(key)
            if path is None:
                problems.append({"project": key, "what": "Store missing"})
                continue
            if key not in by_project:
                project = {"id": key, "teams": []}
                projects.append(project)
            else:
                project = by_project[key]
            try:
                task_trouble, older_schema = self._join_store(project, path)
                trouble.extend(task_trouble)
                if older_schema:
                    problems.append({"project": key, "what": "Older store schema"})
            except (OSError, sqlite3.Error, StoreProblem) as error:
                problems.append({"project": key, "what": _problem(error)})
            trouble.extend(self._join_trouble(project, path))
        snapshot = {"at": dashboard["at"], "projects": projects, "problems": problems, "trouble": trouble}
        if dashboard_error is None:
            self._last_good_snapshot = snapshot
        return snapshot

    def _join_store(self, project, path):
        teams = {team["name"]: team for team in project["teams"]}
        agents = {f'{team["name"]}.{agent["role"]}': agent for team in project["teams"]
                  for agent in team["agents"]}
        trouble = []
        with _store(path / "store.db") as (db, version):
            fields = {row[0] for row in db.execute("SELECT name FROM pragma_table_info('task')")}
            event_fields = {row[0] for row in db.execute("SELECT name FROM pragma_table_info('event')")}
            can_count_done = {"failed", "status_since"} <= fields
            can_read_class = {"kind", "ref", "detail"} <= event_fields
            since = "COALESCE(NULLIF(status_since, ''), updated_at)" if "status_since" in fields else "NULL"
            task_class = """
                (SELECT CASE WHEN json_valid(e.detail)
                  THEN json_extract(e.detail, '$.class') END
                 FROM event e WHERE e.kind = 'task_create' AND e.ref = 't' || task.id LIMIT 1)
            """ if can_read_class else "NULL"
            rows = db.execute(f"""
                SELECT id, substr(title, 1, {TEXT_LIMIT}) AS title, status, priority, assignee,
                       {since} AS since, {task_class} AS class
                FROM task WHERE status IN (?, ?, ?, ?)
                ORDER BY priority, id
            """, OPEN_STATUSES).fetchall()
            closed = db.execute("""
                SELECT assignee, COUNT(*) AS n FROM task
                WHERE status = 'closed' AND failed = 0 AND julianday(status_since) >= julianday(?)
                GROUP BY assignee
            """, (_local_midnight(),)).fetchall() if can_count_done else []
        for team in teams.values():
            team["counts"] = dict.fromkeys(OPEN_STATUSES, 0)
            team["counts"]["done_today"] = 0 if can_count_done else None
        for row in closed:
            team = teams.get(_task_team(row["assignee"])) if row["assignee"] else None
            if team is not None:
                team["counts"]["done_today"] += row["n"]
        for row in rows:
            address = row["assignee"] or ""
            name = _task_team(address)
            team = teams.get(name) if address else None
            assignee = agents.get(address if "." in address else f"default.{address}")
            task = {"id": f't{row["id"]}', "title": row["title"], "status": row["status"],
                    "priority": row["priority"], "since": row["since"],
                    "class": row["class"] if isinstance(row["class"], str) and row["class"] else None}
            agent_id = assignee["id"] if assignee else None
            if assignee is not None:
                assignee["tasks"].append(task)
            if team is not None:
                team["counts"][task["status"]] += 1
                if task["status"] == "in_progress" and team["focus"] is None:
                    team["focus"] = {"id": task["id"], "title": task["title"], "agent": agent_id}
            if task["status"] == "blocked":
                trouble.append(_trouble(
                    "blocked", task["title"], agent_id, team["id"] if team else None, task["since"],
                ))
        return trouble, version < 3 or not can_count_done or not can_read_class

    def _join_trouble(self, project, path):
        teams = {}
        trouble = []
        for team in project["teams"]:
            teams[team["name"]] = team
            if team["state"] == "orphaned":
                lead = next((agent for agent in team["agents"] if agent["kind"] == "lead"), None)
                trouble.append(_trouble("lead_down", "Lead is down", lead["id"] if lead else None,
                                        team["id"]))
        for name, team_path in _team_dirs(path):
            directory = team_path / "approvals"
            if directory.is_symlink():
                continue
            team = teams.get(name)
            agents = {agent["role"]: agent for agent in team["agents"]} if team else {}
            for file in sorted(directory.glob("A*.json")):
                if not re.fullmatch(r"A[0-9]+", file.stem):
                    continue
                request = _read_object(file)
                if request.get("status") == "pending":
                    role, since = request.get("role"), request.get("created_at")
                    agent = agents.get(role) if isinstance(role, str) else None
                    if not isinstance(since, str) or not since:
                        since = None
                    if agent is not None and since is not None:
                        approval = agent["approval"]
                        if approval is None or since < approval["since"]:
                            agent["approval"] = {"since": since}
                    trouble.append(_trouble(
                        "approval", f"Approval {file.stem} pending",
                        agent["id"] if agent else None, team["id"] if team else None, since,
                    ))
        count, since = _human_inbox(path / "human-inbox")
        if count:
            team = teams.get("cto") or teams.get("default") or next(iter(teams.values()), None)
            trouble.append(_trouble("human_mail", "Unread human mail", team=team["id"] if team else None,
                                    since=since, count=count))
        return trouble

    def _addresses(self, dirs):
        identities = {}
        for path in dirs:
            for name, state in _team_dirs(path):
                for agent in (state / "agents").glob("*.json"):
                    if agent.is_file():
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
        if not isinstance(address, str) or not address:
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
        try:
            dirs = self._dirs()
        except OSError:
            dirs = []
        if after is None:
            for path in dirs:
                try:
                    with _store(path / "store.db") as (db, _):
                        positions[path.name] = [_position(db.execute(tip).fetchone()[0])
                                                for tip, _ in _STREAMS]
                except (OSError, sqlite3.Error, StoreProblem):
                    continue
            return {"cursor": _encode(positions), "events": []}

        identities = self._addresses(dirs)
        streams = {}
        for path in dirs:
            project = path.name
            try:
                with _store(path / "store.db") as (db, _):
                    current = positions.get(project, [_position(), _position()])
                    cursors = []
                    chunks = []
                    for index, (tip, query) in enumerate(_STREAMS):
                        base, upper, at, rowid = current[index]
                        if base == upper:
                            upper = max(base, db.execute(tip).fetchone()[0])
                        rows = db.execute(
                            query, (base, upper, at, rowid, limit + 1),
                        ).fetchall() if upper > base else []
                        cursors.append([base, upper, at, rowid])
                        chunks.append(rows)
                    positions[project] = cursors
                    streams.update({(project, index): rows for index, rows in enumerate(chunks)})
            except (OSError, sqlite3.Error, StoreProblem):
                continue

        # SQLite permits one writer per file, so committed native inserts cannot
        # arrive under the read transaction's high ID. Each stream freezes that
        # bound until its page series is consumed. Inside the frozen window sort
        # by time, since writers can sample their timestamps before taking the
        # write lock. Preserve positions for a temporarily unavailable project.
        def ordered_rows(stream, rows):
            return (((row["at"], stream, row["id"]), row) for row in rows)

        events = []
        consumed = {}
        ordered = merge(*(ordered_rows(stream, rows) for stream, rows in streams.items()),
                        key=lambda entry: entry[0])
        for (at, stream, rowid), row in ordered:
            project, source = stream
            events.append(self._event(project, source, row, identities))
            positions[project][source][2:] = [at, rowid]
            consumed[stream] = consumed.get(stream, 0) + 1
            if len(events) == limit:
                break
        for (project, source), rows in streams.items():
            if consumed.get((project, source), 0) == len(rows):
                positions[project][source] = _position(positions[project][source][1])
        return {"cursor": _encode(positions), "events": events}

    def _event(self, project, source, row, identities):
        rowid = row["id"]
        if source == 0:
            key, kind, ref, subject = f"{project}/msg/{rowid}", "message", f"m{rowid}", row["subject"]
            sender, recipient, status = row["sender"], row["recipient"], None
        else:
            kind = "task_status" if row["kind"] == "status" else "task_assigned"
            key, ref, subject = f"{project}/event/{rowid}", row["ref"], row["title"] or ""
            sender, recipient, status = row["actor"], row["assignee"], row["status"]
        event = {"key": key, "at": row["at"], "kind": kind, "ref": ref, "subject": subject,
                 "from": self._resolve(project, sender, identities),
                 "to": self._resolve(project, recipient, identities), "status": status}
        if kind == "task_status":
            event["by"] = self._resolve(project, row["changed_by"], identities)
        return event

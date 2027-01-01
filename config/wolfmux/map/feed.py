"""Read-only dashboard and native-store data for Wolfmux Map."""

from __future__ import annotations

import base64
from collections.abc import Mapping
from contextlib import contextmanager
from datetime import date, datetime, time as wall_time, timezone
from heapq import merge, nlargest
import json
import os
from pathlib import Path
import re
import signal
import sqlite3
import stat
import subprocess
import sys
from threading import Lock, Thread
from time import monotonic, time
from types import MappingProxyType

from asks import (FIRST_VERSION, MAX_SHOWN, MAX_SHOWN_CHARS, asker_problem, digest, human_name, locked_out,
                  request_rows, stores)
from breaker import BreakerRead, agent_states
from git_activity import GitActivity
from github import GitHub
from live import pane_record
from request_card import FIELDS as CARD_FIELDS
from request_card import utc_timestamp


# The map already shows the registry while the live reading finishes. Give the
# dashboard room to finish when process scheduling is slow on a loaded machine.
DASHBOARD_TIMEOUT = 120
DASHBOARD_REFRESH_SECONDS = 8
DASHBOARD_MIN_PAUSE_SECONDS = 2
DASHBOARD_FAILURE_PAUSE_SECONDS = 12
CLOSE_TIMEOUT = 1.5
# Senders set no limit on subjects and titles, and the map shows only a line.
TEXT_LIMIT = 200
BLOCK_REASON_LIMIT = 600
_NOTE_HEADER = re.compile(r"^\S+ [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z: ", re.M)
OPEN_STATUSES = ("open", "in_progress", "blocked", "review")
OPEN_ITEM_LIMIT = 3
_OPEN_FIELDS = ("mail", "mail_items", "asks", "ask_items")
DOING_BUDGET = 2
_STEP_RECORD_FIELDS = ("family", "session_id", "kind", "workdir", "base_commit")
_MACHINE_UNKNOWN = {
    "busy": None, "busy_reason": "No load reading yet.",
    "on_battery": None, "battery_reason": "No power reading yet.",
}


def _machine_status():
    status = dict(_MACHINE_UNKNOWN)
    load = None
    try:
        load = os.getloadavg()[0]
    except (AttributeError, OSError):
        pass
    cpus = os.cpu_count()
    if load is None or not cpus:
        status["busy_reason"] = "System load or CPU count is unavailable."
    else:
        # Load measures runnable work, not CPU percent. Compare the one-minute
        # average with the number of logical CPUs for a stable default.
        status["busy"] = load >= cpus
        status["busy_reason"] = f"One-minute load {load:.1f} across {cpus} logical CPUs."

    status["battery_reason"] = "The power source is unavailable."
    if sys.platform == "darwin":
        try:
            output = subprocess.run(
                ["/usr/bin/pmset", "-g", "batt"], stdin=subprocess.DEVNULL,
                stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=0.5,
                check=True, text=True, errors="replace",
            ).stdout
        except (OSError, subprocess.SubprocessError):
            return status
        source = output.partition("\n")[0].strip()
        if source == "Now drawing from 'Battery Power'":
            status.update(on_battery=True, battery_reason="The Mac is running on battery.")
        elif source == "Now drawing from 'AC Power'":
            status.update(on_battery=False, battery_reason="The Mac is plugged in.")
    return status


def _iso(epoch, *, timespec="auto"):
    return datetime.fromtimestamp(epoch, timezone.utc).isoformat(timespec=timespec).replace("+00:00", "Z")


def _timestamp(value):
    return datetime.fromisoformat(value.replace("Z", "+00:00")).timestamp()


def _latest_step(record, deadline):
    try:
        from steps import latest
        if monotonic() >= deadline:
            return None
        return latest(record, deadline=deadline)
    except Exception:
        # An individual reader may be unavailable or malformed. Nothing from
        # that failure, including its exception text, enters a log or response.
        return None


def _waiting_step(text, value):
    if not isinstance(value, str):
        return None
    try:
        stamp = datetime.fromisoformat(value.replace("Z", "+00:00"))
        if stamp.tzinfo is None:
            return None
        epoch = stamp.timestamp()
        if epoch > time() + 60:
            return None
        return {"kind": "waiting", "text": text, "at": _iso(epoch), "result": None}
    except (ValueError, OSError, OverflowError):
        return None


class StoreProblem(Exception):
    pass


FOLDER_UNREADABLE = "Team folder unreadable"


class FeedClosed(Exception):
    pass


def _require_store(path):
    try:
        info = os.lstat(path)
    except (FileNotFoundError, NotADirectoryError):
        raise StoreProblem("Store missing") from None
    except OSError:
        raise StoreProblem("Store unreadable") from None
    if stat.S_ISLNK(info.st_mode):
        raise StoreProblem("Store unreadable")
    if not stat.S_ISREG(info.st_mode):
        raise StoreProblem("Store missing")
    return info


def _open_store(path, mode, *, check_same_thread=True):
    db = sqlite3.connect(f"{path.as_uri()}?mode={mode}", uri=True, timeout=0.05,
                         check_same_thread=check_same_thread)
    try:
        db.execute("PRAGMA query_only=ON")
        db.execute("PRAGMA schema_version").fetchone()  # The first read is what opens the file.
    except BaseException:
        db.close()
        raise
    return db


def _store_connection(path, *, check_same_thread=True):
    options = {} if check_same_thread else {"check_same_thread": False}
    _require_store(path)
    try:
        db = _open_store(path, "ro", **options)
    except sqlite3.OperationalError as error:
        if "unable to open database file" not in str(error):
            raise
        # Apple's SQLite cannot open a WAL store with mode=ro while its -wal and -shm files are missing:
        # another SQLite closed it last, or it is a copy. With mode=rw and query_only no row can change and
        # no store is made. SQLite may make -wal and -shm, and may move pending content into the store on closing.
        _require_store(path)
        db = _open_store(path, "rw", **options)
    db.row_factory = sqlite3.Row
    return db


@contextmanager
def _store(path):
    db = _store_connection(path)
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


# One folder that cannot be read must not stop the other projects. Before Python 3.14 the pathlib checks and
# glob raise PermissionError below such a folder. The os.path checks answer False.
def _listed(folder, pattern):
    try:
        return sorted(folder.glob(pattern))
    except OSError:
        return []


def _team_dirs(path):
    yield "default", path
    teams = path / "teams"
    if os.path.islink(teams):
        return
    for team in _listed(teams, "*"):
        if not os.path.islink(team) and os.path.isdir(team):
            yield team.name, team


def _is_unreadable(folder):
    """Whether a folder is there, or may be there, and cannot be listed or searched. A missing one is normal."""
    try:
        if not stat.S_ISDIR(os.lstat(folder).st_mode):
            return False
        with os.scandir(folder):
            return not os.access(folder, os.X_OK)
    except (FileNotFoundError, NotADirectoryError):
        return False
    except OSError:
        return True


def has_unreadable_team(path):
    """Whether the meta.json of a team may be hidden. The project's own folder does not count."""
    return _is_unreadable(path / "teams") or any(
        _is_unreadable(team_path) for _, team_path in _team_dirs(path) if team_path != path)


def _has_unreadable_folder(path):
    return _is_unreadable(path / "teams") or any(
        _is_unreadable(team_path / name) for _, team_path in _team_dirs(path) for name in ("agents", "approvals"))


def _read_object(path):
    if os.path.islink(path) or not os.path.isfile(path):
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


def _request_item(project, state, ask):
    card = ask["card"]
    item = ({key: value for key, value in card.items() if key in CARD_FIELDS and key != "body"}
            if card is not None else {"kind": "legacy", "title": ask["subject"]})
    status = "expired" if ask["state"] == "defaulted" else ask["state"]
    team = _task_team(ask["asker"].rsplit(":", 1)[-1])
    item.update(project=project, id=ask["id"], digest=digest(project, ask),
                waiting_on="human", status=status, team_label=team[:24],
                at=ask["at"], asker=ask["asker"], subject=ask["subject"],
                task=ask["task"], task_state=ask["task_state"], tier=ask["tier"])
    if status == "open":
        item["body"] = ask["body"]
        if problem := asker_problem(state, ask["asker"]):
            item["answer_unavailable_reason"] = problem[1]
    if card and card["kind"] != "question":
        item["reply_label"] = "Your reply"
    if ask["finished_at"]:
        item["answered_at"] = ask["finished_at"]
    answer = ask["answer"]
    if answer is not None:
        item["answer"] = answer
    if card is not None:
        if status == "answered" and answer is not None:
            for option in card.get("options", []):
                if answer.strip() == option["label"]:
                    item["next_step"] = option["effect"]
                    break
        elif status == "expired" and 0 < len(ask["default_text"]) <= 60:
            item["next_step"] = ask["default_text"]
    return item


def _request_page(batches, unread, request_stores):
    requests, receipts = [], []
    count = 0
    for project, (pending, recent, total) in batches.items():
        state = request_stores[project][0].parent
        requests.extend(_request_item(project, state, ask) for ask in pending)
        receipts.extend(_request_item(project, state, ask) for ask in recent)
        count += total

    def before(ask):
        deadline = utc_timestamp(ask.get("deadline_at"))
        return (deadline is None, deadline, ask["at"], ask["project"], int(ask["id"][1:]))

    def fit(rows):
        shown, size = [], 0
        for row in rows[:MAX_SHOWN]:
            size += len(row["body"]) + len(row.get("answer", ""))
            if shown and size > MAX_SHOWN_CHARS:
                break
            shown.append(row)
        return shown

    shown = fit(sorted(requests, key=before))
    recent = sorted(receipts, key=lambda row: (row["answered_at"], row["project"], int(row["id"][1:])),
                    reverse=True)[:MAX_SHOWN]
    return {"asks": shown, "receipts": recent, "count": count, "more": len(shown) < count, "unread": unread}


def _blocked_reason(raw_notes):
    if raw_notes is None:
        return ""
    notes = raw_notes.decode("utf-8", errors="replace")
    # Native task notes start with an author and UTC time. Continuation lines
    # belong to that entry, so keep them when displaying the latest note.
    start = None
    for header in _NOTE_HEADER.finditer(notes):
        start = header.end()
    if start is None:
        return ""
    if len(notes) - start <= BLOCK_REASON_LIMIT:
        return notes[start:]
    return notes[start:start + BLOCK_REASON_LIMIT - 3] + "..."


def _local_midnight():
    return _iso(datetime.combine(date.today(), wall_time.min).timestamp())


def _human_inbox(path):
    # This is the same physical, atomically replaced index used by the badge and
    # mail popup. A grant can route many project badges to the CTO's index.
    # Traversing each actual project index once avoids counting those aliases.
    if os.path.islink(path) or not os.path.isfile(path):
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
    project = {"id": project_id, "teams": [], "human_ask_count": None}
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
            projected = {
                "id": f"{team_id}/{role}", "role": role, "kind": agent["kind"],
                "state": state,
                "model": agent.get("model"), "branch": agent.get("branch"),
                "context_percent": int(context[1]) if context else None,
                "context_text": agent.get("context"), "model_label": agent.get("label"), "engine": agent.get("family"),
                # "exited" and "auth-failed" are both "stopped" above; the Monitor says which.
                "stopped_as": agent["state"] if state == "stopped" and agent["state"] != "stopped" else None,
                "cpu_percent": agent.get("cpu_percent"), "rss_kb": agent.get("rss_kb"),
                "wrote_at": _iso(wrote_at) if wrote_at is not None else None,
                "tasks": [], "approval": None, "doing": None,
            }
            about = agent.get("about")
            if isinstance(about, str) and about:
                projected["about"] = about
            if "created_at" in agent:
                projected["created_at"] = agent["created_at"]
            team["agents"].append(projected)
        running = [agent for agent in team["agents"] if agent["state"] == "running"]
        if recorded:
            team["state"] = None
            leads = [agent["role"] for agent in team["agents"] if agent["kind"] == "lead"]
            if len(leads) == 1:
                team["lead_role"] = leads[0]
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


_EVENT_KINDS = (
    "kind IN ('status', 'task_create', 'task_claim', 'task_review', "
    "'task_accept', 'task_reopen', 'lead_rotated')"
)
_EVENT_SQL = """
    WITH entries AS (
        SELECT e.rowid AS id, e.at, e.actor, e.kind AS audit_kind, e.ref,
               substr(t.title, 1, {text_limit}) AS subject,
               CASE WHEN json_valid(CASE WHEN e.kind = 'status' THEN e.detail ELSE prior.detail END)
                    THEN json_extract(CASE WHEN e.kind = 'status' THEN e.detail ELSE prior.detail END,
                                      '$.from') END AS previous_status,
               CASE WHEN json_valid(CASE WHEN e.kind = 'status' THEN e.detail ELSE prior.detail END)
                    THEN json_extract(CASE WHEN e.kind = 'status' THEN e.detail ELSE prior.detail END,
                                      '$.to') END AS next_status,
               CASE WHEN json_valid(CASE WHEN e.kind = 'status' THEN e.detail ELSE prior.detail END)
                    THEN json_extract(CASE WHEN e.kind = 'status' THEN e.detail ELSE prior.detail END,
                                      '$.assignee') END AS assignee,
               CASE WHEN e.kind = 'lead_rotated' AND json_valid(e.detail)
                    THEN json_extract(e.detail, '$.result') END AS rotation_result
        FROM event e
        LEFT JOIN task t ON e.kind <> 'lead_rotated' AND e.ref = 't' || t.id
            AND t.id = CAST(substr(e.ref, 2) AS INTEGER)
        -- The native status trigger writes immediately before the command audit
        -- in the same transaction. A preceding command or another transition
        -- stops a no-op claim from borrowing an older transition in this second.
        LEFT JOIN event prior ON e.kind IN ('task_create', 'task_claim', 'task_review',
            'task_accept', 'task_reopen') AND prior.at = e.at AND prior.kind = 'status'
            AND prior.rowid = (
                SELECT MAX(p.rowid) FROM event p WHERE p.ref = e.ref AND p.rowid < e.rowid
                    AND p.kind IN ('status', 'task_create', 'task_claim', 'task_review',
                        'task_accept', 'task_reopen', 'task_status', 'task_close')
            )
        WHERE {event_kinds} AND ({predicate})
    ), typed AS (
        SELECT id, at, actor, ref, subject, assignee,
               CASE
                   WHEN audit_kind = 'task_create' AND previous_status = '' AND assignee <> ''
                       THEN 'task_assigned'
                   WHEN audit_kind = 'task_claim' AND previous_status = 'open'
                       AND next_status = 'in_progress' THEN 'task_claimed'
                   WHEN audit_kind = 'task_review' THEN 'task_delivered'
                   WHEN audit_kind = 'task_accept' THEN 'task_accepted'
                   WHEN audit_kind = 'task_reopen' THEN 'task_reopened'
                   WHEN audit_kind = 'status' AND next_status = 'blocked' THEN 'task_blocked'
                   WHEN audit_kind = 'status' AND previous_status = 'blocked'
                       AND next_status = 'in_progress' THEN 'task_unblocked'
                   WHEN audit_kind = 'lead_rotated' AND rotation_result = 'ok' THEN 'agent_rotated'
               END AS kind
        FROM entries
    )
    SELECT id, at, actor, ref, subject, assignee, kind
    FROM typed WHERE kind IS NOT NULL
    ORDER BY at {direction}, id {direction} LIMIT ?
"""

_TASK_WHAT = {
    "task_assigned": "task", "task_claimed": "task", "task_delivered": "report",
    "task_accepted": "done", "task_reopened": "task", "task_blocked": "blocked",
    "task_unblocked": "task", "agent_rotated": "report",
}
_TITLE_PREFIX = re.compile(r"^(?:(?:re|fwd|answer)\s*:\s*|[mt][0-9]+\b[ :–—-]*)", re.IGNORECASE)
_MERGE_ASK = re.compile(r"^(?:merge ask\b|(?:may|can|should) (?:i|we) merge\b)", re.IGNORECASE)
_REPORT = re.compile(r"^(?:done\s*:|done\s+t[0-9]+\s+by\s+)", re.IGNORECASE)
_RECENT_SECONDS = 15 * 60
_RECENT_LIMIT = 80
_RECENT_REFRESH = 5

# Message IDs are AUTOINCREMENT. Native task and rotation audit rows are
# retained; a deleted message-audit tail may reuse IDs above the tracked tip.
_STREAM_TIPS = (
    "SELECT COALESCE(MAX(id), 0) FROM msg",
    f"SELECT COALESCE(MAX(rowid), 0) FROM event NOT INDEXED WHERE {_EVENT_KINDS}",
)
_STREAM_COLUMNS = (("m.id", "m.created_at"), ("e.rowid", "e.at"))


def _event_title(subject):
    # Preserve the raw subject separately. The display is one line and strips
    # repeated mail prefixes and leading local message/task references.
    title = " ".join(subject.split()).lstrip("\u200b\ufeff")
    while match := _TITLE_PREFIX.match(title):
        title = title[match.end():].lstrip("\u200b\ufeff ")
    return title


def _message_what(row, title):
    # Only a native ask row proves a question, and its linked answer proves an
    # answer. Subject markers alone (even "Re: Answer:") are ordinary mail.
    # A formal question with explicit merge wording is a merge ask. A linked,
    # standalone Done notice is a report; task acceptance is its own event.
    if row["answers_question"]:
        return "answer"
    if row["is_question"]:
        return "merge ask" if _MERGE_ASK.match(title) else "question"
    if row["task_id"] and row["reply_to"] is None and _REPORT.match(title):
        return "report"
    return "message"


def _notice_filter(ask_fields):
    # Native commands file Done, Reopened, Blocked, and Unblocked notices after
    # their audit write. Match the task reference, audit and participants; the
    # heading selects the notice type, and the title/body are never compared.
    # Two minutes allows the command to save its report before filing the notice.
    # Assignment and acceptance announce the task itself and need no mail filter.
    formal_ask = ("AND NOT EXISTS(SELECT 1 FROM ask q WHERE q.msg_id = m.id)"
                  if "msg_id" in ask_fields else "")
    return f"""
        AND NOT (
            m.task_id IS NOT NULL AND m.reply_to IS NULL {formal_ask}
            AND (m.subject GLOB 'Done: *' OR m.subject GLOB 'Reopened: *'
                OR m.subject GLOB 'Blocked: *' OR m.subject GLOB 'Unblocked: *')
            AND EXISTS (
                SELECT 1 FROM event notice
                JOIN event transition ON transition.ref = 't' || m.task_id
                    AND transition.rowid < notice.rowid
                    AND transition.at >= strftime('%Y-%m-%dT%H:%M:%SZ', m.created_at, '-2 minutes')
                JOIN task t ON t.id = m.task_id
                WHERE notice.kind = 'msg_create' AND notice.ref = 'm' || m.id
                    AND notice.actor = m.sender AND notice.at = m.created_at
                    AND (
                        (m.subject GLOB 'Done: *' AND transition.kind = 'task_review'
                            AND transition.actor = m.sender AND m.sender = t.assignee
                            AND m.recipient = CASE WHEN instr(m.sender, '.') > 0
                                THEN substr(m.sender, 1, instr(m.sender, '.')) || 'lead' ELSE 'lead' END)
                        OR (m.subject GLOB 'Reopened: *' AND transition.kind = 'task_reopen'
                            AND transition.actor = m.sender AND m.recipient = t.assignee)
                        OR CASE WHEN transition.kind = 'status' AND json_valid(transition.detail) THEN
                            (m.subject GLOB 'Blocked: *' AND json_extract(transition.detail, '$.to') = 'blocked'
                                AND m.sender = json_extract(transition.detail, '$.assignee')
                                AND m.recipient = CASE WHEN instr(m.sender, '.') > 0
                                    THEN substr(m.sender, 1, instr(m.sender, '.')) || 'lead' ELSE 'lead' END)
                            OR (m.subject GLOB 'Unblocked: *'
                                AND json_extract(transition.detail, '$.from') = 'blocked'
                                AND json_extract(transition.detail, '$.to') = 'in_progress'
                                AND json_extract(transition.detail, '$.assignee') = t.assignee
                                AND CASE WHEN instr(t.assignee, '.') > 0
                                    THEN substr(t.assignee, 1, instr(t.assignee, '.')) || 'lead'
                                    ELSE 'lead' END IN (m.sender, m.recipient)
                                AND t.assignee IN (m.sender, m.recipient) AND m.sender <> m.recipient)
                        ELSE 0 END
                    )
            )
        )
    """


def _table_fields(db, name):
    return {row[0] for row in db.execute("SELECT name FROM pragma_table_info(?)", (name,))}


def _message_projection(msg_fields, ask_fields):
    task_id = "m.task_id" if "task_id" in msg_fields else "NULL"
    reply_to = "m.reply_to" if "reply_to" in msg_fields else "NULL"
    question = ("EXISTS(SELECT 1 FROM ask q WHERE q.msg_id = selected.id)"
                if "msg_id" in ask_fields else "0")
    answer = ("EXISTS(SELECT 1 FROM ask q WHERE q.answer_msg_id = selected.id)"
              if "answer_msg_id" in ask_fields else "0")
    fields = f"""m.id, m.created_at AS at, m.sender, m.recipient,
                 substr(m.subject, 1, {TEXT_LIMIT}) AS subject,
                 {task_id} AS task_id, {reply_to} AS reply_to"""
    classification = f"{question} AS is_question, {answer} AS answers_question"
    return fields, classification


def _message_rows(db, predicate, direction, args, *, newest_id=False, fold_notices=False):
    msg_fields, ask_fields = _table_fields(db, "msg"), _table_fields(db, "ask")
    fields, classification = _message_projection(msg_fields, ask_fields)
    ordering = "m.id DESC" if newest_id else f"m.created_at {direction}, m.id {direction}"
    notices = _notice_filter(ask_fields) if fold_notices and {"task_id", "reply_to"} <= msg_fields else ""
    return db.execute(f"""
        WITH selected AS (
            SELECT {fields}
            FROM msg m WHERE ({predicate}) {notices}
            ORDER BY {ordering} LIMIT ?
        )
        SELECT id, at, sender, recipient, subject, task_id, reply_to,
               {classification}
        FROM selected ORDER BY at {direction}, id {direction}
    """, args).fetchall()


def _open_mail_rows(db):
    try:
        msg_fields, ask_fields = _table_fields(db, "msg"), _table_fields(db, "ask")
        if "status" not in msg_fields:
            return None
        fields, classification = _message_projection(msg_fields, ask_fields)
        rows = db.execute(f"""
            WITH ranked AS (
                SELECT id, COUNT(*) OVER (PARTITION BY recipient) AS total,
                       ROW_NUMBER() OVER (PARTITION BY recipient ORDER BY id DESC) AS position
                FROM msg WHERE status = 'open'
            ), selected AS (
                SELECT {fields}, ranked.total
                FROM ranked JOIN msg m ON m.id = ranked.id
                WHERE ranked.position <= ?
            )
            SELECT id, at, sender, recipient, subject, task_id, reply_to, total,
                   {classification}
            FROM selected ORDER BY recipient, id DESC
        """, (OPEN_ITEM_LIMIT,))
        mail = {}
        for row in rows:
            mail.setdefault(row["recipient"], []).append(row)
        return mail
    except sqlite3.Error:
        return None


def _open_ask_rows(db):
    try:
        rows = db.execute(f"""
            WITH pending AS (
                SELECT msg_id, asker, recipient, a.recipient = ? AS human_recipient
                FROM ask a
                WHERE state = 'open' AND answer_msg_id IS NULL
            ), directions AS (
                SELECT msg_id, asker AS address, recipient AS who, 'waits_for' AS direction,
                       human_recipient FROM pending
                UNION ALL
                SELECT msg_id, recipient, asker, 'asked', 0 FROM pending WHERE recipient IS NOT asker
            ), ranked AS (
                SELECT msg_id, address, who, direction, human_recipient,
                       COUNT(*) OVER (PARTITION BY address) AS total,
                       ROW_NUMBER() OVER (PARTITION BY address ORDER BY msg_id DESC) AS position,
                       MAX(CASE WHEN direction = 'waits_for' THEN msg_id END)
                           OVER (PARTITION BY address) AS waiting_id
                FROM directions
            )
            SELECT r.address, r.who, r.direction, r.total, r.position, r.waiting_id, r.msg_id,
                   r.human_recipient,
                   substr(m.subject, 1, {TEXT_LIMIT}) AS subject, m.created_at AS at
            FROM ranked r LEFT JOIN msg m ON m.id = r.msg_id
            WHERE r.position <= ? OR (r.direction = 'waits_for' AND r.msg_id = r.waiting_id)
                OR r.human_recipient
            ORDER BY r.address, r.msg_id DESC
        """, (human_name(), OPEN_ITEM_LIMIT))
        asks, questions, human_asks = {}, {}, []
        for row in rows:
            if row["position"] <= OPEN_ITEM_LIMIT:
                asks.setdefault(row["address"], []).append(row)
            if row["direction"] == "waits_for" and row["msg_id"] == row["waiting_id"]:
                questions[row["address"]] = (row["who"], row["at"])
            if row["human_recipient"]:
                human_asks.append(row)
        return asks, questions, human_asks
    except sqlite3.Error:
        return None, {}, None


def _read_events(db, source, arguments, limit, *, recent=False):
    index, at = _STREAM_COLUMNS[source]
    if recent:
        predicate, direction = f"{at} >= ? AND {at} <= ?", "DESC"
    else:
        predicate, direction = f"{index} > ? AND {index} <= ? AND ({at}, {index}) > (?, ?)", "ASC"
    args = (*arguments, limit)
    if source == 0:
        return _message_rows(db, predicate, direction, args, fold_notices=True)
    return db.execute(_EVENT_SQL.format(
        event_kinds=_EVENT_KINDS.replace("kind IN", "e.kind IN"),
        text_limit=TEXT_LIMIT, predicate=predicate, direction=direction,
    ), args).fetchall()


# In a cursor: the server's start and the last line given. No project folder has this name.
_GITHUB_STREAM = "@github"


def _position(index=0):
    return [index, index, "", 0]


class Feed:
    """Collect snapshots on demand in the background, with independent event cursors."""

    def __init__(self, data_dir: str, teamctl: str, socket_path: str | None = None):
        self.data_dir = Path(data_dir).absolute()
        self.teamctl = teamctl
        self.socket_path = socket_path
        self._lock = Lock()
        self._next_dashboard_refresh = float("-inf")
        self._refreshing = False
        self._last_good_snapshot = None
        self._closed = False
        self._process = None
        self._thread = None
        projects, records = self._recorded_state()
        self._agent_index = MappingProxyType(records)
        self._breaker = BreakerRead()
        self._github = GitHub(self._github_places)
        self._git_activity = GitActivity()
        self._cache = {
            "at": _iso(time()), "projects": projects, "trouble": [], "blocked": [],
            "problems": [{"project": None, "what": "Live state is still being read."}, *self._folder_problems()],
            "machine_status": dict(_MACHINE_UNKNOWN), "human_requests": _request_page({}, [], {}),
        }
        self._recent_lock = Lock()
        self._recent_events = self._read_recent_events()
        self._recent_refreshed = monotonic()

    def _dirs(self):
        state = self.data_dir / "state"
        return sorted(path for path in state.iterdir()
                      if not path.name.startswith(".") and not path.is_symlink() and path.is_dir())

    def _folder_problems(self):
        """One problem for each project with a team folder that had to be left out."""
        try:
            dirs = self._dirs()
        except OSError:
            return []
        return [{"project": path.name, "what": FOLDER_UNREADABLE} for path in dirs if _has_unreadable_folder(path)]

    def _recorded_state(self):
        # The registry is independent of tmux and transcripts. Its identity and
        # model fields are records, so none of its process state is projected.
        projects = []
        records = {}
        panes = {}  # For /api/live only: never in a snapshot, a detail answer or a log.
        seen_ids = set()
        duplicates = set()
        try:
            dirs = self._dirs()
        except OSError:
            self._pane_index = MappingProxyType(panes)
            self._store_index = MappingProxyType({})
            return projects, records
        for path in dirs:
            teams = []
            for name, team_path in _team_dirs(path):
                if not re.fullmatch(r"[a-z0-9](?:[a-z0-9-]{0,48}[a-z0-9])?", name):
                    continue
                if name == "default" and team_path != path:
                    continue
                agents_path = team_path / "agents"
                if os.path.islink(agents_path):
                    continue
                agents = []
                founder = None
                for file in _listed(agents_path, "*.json"):
                    record = _read_object(file)
                    role = record.get("role")
                    if not isinstance(role, str) or not re.fullmatch(
                        r"[A-Za-z0-9](?:[A-Za-z0-9-]{0,30}[A-Za-z0-9])?", role,
                    ):
                        continue
                    key = f"{path.name}/{name}/{role}"
                    if key in seen_ids:
                        duplicates.add(key)
                    seen_ids.add(key)
                    if role != file.stem:
                        continue
                    # These records are for the server's exact lookup only.
                    # Paths and transcript identifiers are never in a snapshot.
                    records[key] = {
                        field: record[field] if isinstance(record.get(field), str) else None
                        for field in _STEP_RECORD_FIELDS
                    }
                    records[key].update({
                        "role": role, "waiting": None,
                        "_activity_branch": record.get("branch"),
                        "_project": path.name, "_team": name, "_store": path / "store.db", "_state_dir": team_path,
                        "_address": role if name == "default" else f"{name}.{role}",
                        "open": dict.fromkeys(_OPEN_FIELDS),
                    })
                    created_at = record.get("created_at")
                    facts = {}
                    if isinstance(created_at, str) and re.fullmatch(
                        r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z", created_at,
                    ):
                        try:
                            _timestamp(created_at)
                        except (ValueError, OverflowError, OSError):
                            pass
                        else:
                            facts["created_at"] = created_at
                    records[key].update(facts)
                    panes[key] = pane_record(record, path, team_path, name)
                    kind, model, branch = record.get("kind"), record.get("model"), record.get("branch")
                    if kind == "lead" and isinstance(record.get("spawned_by"), str):
                        founder = record["spawned_by"][:TEXT_LIMIT] or None
                    agents.append({
                        "role": role, "kind": kind if kind in ("lead", "worker") else None,
                        "model": (model[:TEXT_LIMIT] or None) if isinstance(model, str) else None,
                        "branch": (branch[:TEXT_LIMIT] or None) if isinstance(branch, str) else None,
                        "about": record.get("about"),
                        **facts,
                    })
                if not agents and not _read_object(team_path / "meta.json").get("session"):
                    continue
                agents.sort(key=lambda agent: (agent["kind"] != "lead", agent["role"]))
                teams.append({"team": name, "founder": founder, "agents": agents})
            if teams:
                projects.append(_project({"project": path.name, "teams": teams}, recorded=True))
        for key in duplicates:
            records.pop(key, None)
            panes.pop(key, None)
        self._pane_index = MappingProxyType(panes)
        self._store_index = MappingProxyType({path.name: path / "store.db" for path in dirs})
        return projects, records

    def agent_records(self) -> Mapping[str, dict]:
        """The private agent lookup from the same registry walk as this snapshot."""
        with self._lock:
            return self._agent_index

    def breaker(self):
        with self._lock:
            records, projects = self._agent_index, self._cache['projects']
        return self._breaker.collect(records, agent_states(projects))

    def pane_records(self) -> Mapping[str, dict]:
        """The separate lookup of /api/live, from the same registry walk."""
        return self._pane_index

    def project_stores(self) -> Mapping[str, Path]:
        """The store of every known project, with agents or without: those a snapshot counts questions of."""
        return self._store_index

    def agent_messages(self, record: dict) -> dict:
        """Latest messages and the open items captured during refresh."""
        result = {"sent": None, "received": None, "open": dict(record["open"])}
        identities = self._snapshot_addresses()
        address = record["_address"]
        try:
            with _store(record["_store"]) as (db, _):
                task_id = record.get("_current_task_title")
                if task_id is not None:
                    qualified = f"default.{address}" if record["_team"] == "default" else address
                    task = db.execute("""
                        SELECT title FROM task WHERE id = ? AND assignee IN (?, ?)
                        AND status IN (?, ?, ?, ?)
                    """, (task_id, address, qualified, *OPEN_STATUSES)).fetchone()
                    if task is not None:
                        result["open"]["current_task_title"] = {"id": f"t{task_id}", "title": task["title"]}
                for direction, column, endpoint in (
                    ("sent", "sender", "to"), ("received", "recipient", "from"),
                ):
                    rows = _message_rows(db, f"m.{column} = ?", "DESC", (address, 1), newest_id=True)
                    if rows:
                        result[direction] = self._mail_preview(record["_project"], rows[0], endpoint, identities)
        except (OSError, sqlite3.Error, StoreProblem):
            pass
        return result

    def human_requests(self, *, summary=False, focus=None) -> dict:
        """Read fresh request states even when the dashboard refresh is still running."""
        from asks import focused_request, request_summaries

        batches, unread = {}, []
        summaries = []
        selected = None
        cutoff = _iso(time() - 86400)
        request_stores = stores(self)
        locked = locked_out(self, request_stores)
        for key, path in sorted({**locked, **{key: path for key, (path, _) in request_stores.items()}}.items()):
            if not os.path.lexists(path):
                continue
            try:
                with _store(path) as (db, version):
                    if version < FIRST_VERSION:
                        continue
                    if key in locked:
                        unread.append(key)
                    else:
                        project_summary = request_summaries(db, key) if summary else []
                        project_focus = focused_request(db, focus[1]) if focus and focus[0] == key else None
                        batches[key] = request_rows(db, cutoff)
                        summaries.extend(project_summary)
                        if project_focus is not None:
                            selected = _request_item(key, path.parent, project_focus)
            except (OSError, sqlite3.Error, StoreProblem, ValueError):
                unread.append(key)
        page = _request_page(batches, unread, request_stores)
        if summary:
            page["summary"] = summaries
        if focus:
            page["focus"] = selected
        return page

    def snapshot(self) -> dict:
        with self._lock:
            now = monotonic()
            if (not self._closed and not self._refreshing
                    and now >= self._next_dashboard_refresh):
                self._refreshing = True
                self._next_dashboard_refresh = now + DASHBOARD_REFRESH_SECONDS
                self._thread = Thread(target=self._refresh, daemon=True)
                self._thread.start()
            cache = self._cache
        with self._recent_lock:
            if not self._closed and monotonic() - self._recent_refreshed >= _RECENT_REFRESH:
                self._recent_events = self._read_recent_events()
                self._recent_refreshed = monotonic()
            recent = self._recent_events
        # Joined here and not in _collect: a slow or failed dashboard must not keep old GitHub facts,
        # and turning it off must take them away at once.
        github = self._github.view()
        recent = self._with_github_lines(recent, github["events"])
        served_at = _iso(time(), timespec="milliseconds")
        stale_seconds = max(0, int(_timestamp(served_at) - _timestamp(cache["at"])))
        activity = self._git_activity.view(self._agent_index, self._pane_index)
        return {**cache, "activity_events": activity, "github": github["github"], "prs": github["prs"],
                "trouble": [*cache["trouble"], *github["trouble"]],
                "served_at": served_at, "stale_seconds": stale_seconds, "recent_events": recent}

    def _github_places(self):
        """Who worked where, for github.py. The paths stay in the server."""
        return [(key, f'{record["_project"]}/{record["_team"]}', record["_project"], record["workdir"])
                for key, record in self._agent_index.items()]

    def _with_github_lines(self, recent, lines):
        since = _iso(int(time()) - _RECENT_SECONDS)
        lines = [event for event in lines if event["at"] >= since]
        return sorted([*recent, *lines], key=lambda event: event["at"])[-_RECENT_LIMIT:] if lines else recent

    def close(self) -> None:
        """Stop a running dashboard and refuse new ones. Safe to call more than once."""
        with self._lock:
            self._closed = True
            if self._process is not None:
                self._kill_group(self._process)
            thread = self._thread
        self._git_activity.close()
        self._github.close(CLOSE_TIMEOUT)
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
        if self.socket_path:
            command.extend(("--socket", self.socket_path))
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
        records = None
        try:
            snapshot, records = self._collect()
        except FeedClosed:
            pass
        except (OSError, ValueError, TypeError, KeyError, OverflowError):
            with self._lock:
                snapshot = {**self._cache, "problems": [
                    {"project": None, "what": "Snapshot sampling failed"},
                ]}
        finally:
            # A successful collect records its snapshot as the last good sample.
            dashboard_ok = snapshot is not None and snapshot is self._last_good_snapshot
            if snapshot is not None:
                snapshot = {**snapshot, "machine_status": _machine_status()}
            with self._lock:
                if snapshot is not None:
                    self._cache = snapshot
                if records is not None and records is not self._agent_index:
                    self._agent_index = MappingProxyType(records)
                pause = DASHBOARD_MIN_PAUSE_SECONDS if dashboard_ok else DASHBOARD_FAILURE_PAUSE_SECONDS
                self._next_dashboard_refresh = max(self._next_dashboard_refresh, monotonic() + pause)
                self._refreshing = False

    def _collect(self):
        dashboard_error = None
        started_at = time()
        try:
            dashboard = self._run_dashboard()
            # The first reads happen at the start. The shell reports whole
            # seconds, so only an earlier second signals a clock rollback.
            finished_at = _timestamp(dashboard["at"])
            sampled_at = dashboard["at"] if finished_at < int(started_at) else _iso(started_at)
            projects = [_project(spec) for spec in dashboard["projects"]]
        except subprocess.TimeoutExpired:
            dashboard_error = f"Dashboard command timed out after {DASHBOARD_TIMEOUT} s"
        except subprocess.CalledProcessError as error:
            dashboard_error = f"Dashboard command failed (exit code {error.returncode})"
        except OSError:
            dashboard_error = "Dashboard command could not start"
        except (ValueError, TypeError, KeyError, AttributeError, OverflowError, RecursionError):
            dashboard_error = "Dashboard command returned unreadable data"
        problems = self._folder_problems()  # After the dashboard, which can take long: as close to the reads as it gets.
        if dashboard_error:
            if self._last_good_snapshot is not None:
                self._recorded_state()  # Only /api/live needs the panes of now; the snapshot stays the last good one.
                good = self._last_good_snapshot
                kept = [problem for problem in good["problems"] if problem["what"] != FOLDER_UNREADABLE]
                return {**good, "problems": [
                    *problems, *kept, {"project": None, "what": dashboard_error},
                ]}, self._agent_index
            problems.append({"project": None, "what": "Live state could not be read. " + dashboard_error})
            dashboard = {}
            sampled_at = self._cache["at"]
        recorded_projects, records = self._recorded_state()
        if dashboard_error:
            projects = recorded_projects
        else:
            leads = {team["id"]: team["lead_role"] for project in recorded_projects
                     for team in project["teams"] if "lead_role" in team}
            for project in projects:
                for team in project["teams"]:
                    if team["id"] in leads:
                        team["lead_role"] = leads[team["id"]]
        problems.extend({"project": key, "what": "Dashboard project unreadable"}
                        for key in dashboard.get("unreadable_projects", []))
        trouble = []
        blocked = []
        questions = {}
        inboxes = {}
        human_asks = {}
        request_batches, request_unread = {}, []
        request_cutoff = _iso(time() - 86400)
        request_stores = stores(self, refresh=False)
        locked = locked_out(self, request_stores)
        record_projects = {record["_project"] for record in records.values()}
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
                project = {"id": key, "teams": [], "human_ask_count": None}
                projects.append(project)
            else:
                project = by_project[key]
            try:
                with _store(path / "store.db") as (db, version):
                    asks, questions[key], human_asks[key] = _open_ask_rows(db)
                    if version >= FIRST_VERSION and key in request_stores:
                        try:
                            request_batches[key] = request_rows(db, request_cutoff)
                        except (sqlite3.Error, ValueError):
                            request_unread.append(key)
                    elif version >= FIRST_VERSION and key in locked:
                        request_unread.append(key)
                    if key in record_projects:
                        inboxes[key] = (_open_mail_rows(db), asks)
                    task_trouble, blocked_tasks, older_schema = self._join_store(project, db, version)
                trouble.extend(task_trouble)
                blocked.extend(blocked_tasks)
                if older_schema:
                    problems.append({"project": key, "what": "Older store schema"})
            except (OSError, sqlite3.Error, StoreProblem) as error:
                problems.append({"project": key, "what": _problem(error)})
                if (key in request_stores or key in locked) and key not in request_batches \
                        and key not in request_unread and os.path.lexists(path / "store.db"):
                    request_unread.append(key)
            trouble.extend(self._join_trouble(project, path))
        identities = self._project_addresses(projects)
        self._join_open_items(records, inboxes, identities)
        for project in projects:
            key = project["id"]
            if key in request_batches:
                project["human_ask_count"] = request_batches[key][2]
                trouble.extend(self._human_ask(key, row, identities) for row in human_asks.get(key) or [])
        records = self._join_doing(projects, records, questions)
        snapshot = {"at": sampled_at, "projects": projects, "problems": problems,
                    "trouble": trouble, "blocked": blocked,
                    "human_requests": _request_page(request_batches, request_unread, request_stores)}
        if dashboard_error is None:
            self._last_good_snapshot = snapshot
        return snapshot, records

    def _join_store(self, project, db, version):
        teams = {team["name"]: team for team in project["teams"]}
        agents = {f'{team["name"]}.{agent["role"]}': agent for team in project["teams"]
                  for agent in team["agents"]}
        trouble = []
        blocked = []
        fields = {row[0] for row in db.execute("SELECT name FROM pragma_table_info('task')")}
        event_fields = {row[0] for row in db.execute("SELECT name FROM pragma_table_info('event')")}
        can_count_done = {"failed", "status_since"} <= fields
        can_read_class = {"kind", "ref", "detail"} <= event_fields
        since = "COALESCE(NULLIF(status_since, ''), updated_at)" if "status_since" in fields else "NULL"
        reason = "''"
        if "notes" in fields:
            db.create_function("map_blocked_reason", 1, _blocked_reason)
            # Passing bytes lets the note reader replace malformed UTF-8 without losing the store.
            reason = "CASE WHEN status = 'blocked' THEN map_blocked_reason(CAST(notes AS BLOB)) ELSE '' END"
        task_class = """
            (SELECT CASE WHEN json_valid(e.detail)
              THEN json_extract(e.detail, '$.class') END
             FROM event e WHERE e.kind = 'task_create' AND e.ref = 't' || task.id LIMIT 1)
        """ if can_read_class else "NULL"
        rows = db.execute(f"""
            SELECT id, substr(title, 1, {TEXT_LIMIT}) AS title, length(title) > {TEXT_LIMIT} AS title_truncated,
                   status, priority, assignee,
                   {since} AS since, {task_class} AS class, {reason} AS why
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
            if row["title_truncated"]:
                task["title_truncated"] = True
            agent_id = assignee["id"] if assignee else None
            if assignee is not None:
                assignee["tasks"].append(task)
            if team is not None:
                team["counts"][task["status"]] += 1
                if task["status"] == "in_progress" and team["focus"] is None:
                    team["focus"] = {"id": task["id"], "title": task["title"], "agent": agent_id}
            if task["status"] == "blocked":
                team_id = team["id"] if team else None
                state = assignee["state"] if assignee else None
                trouble.append(_trouble(
                    "blocked", task["title"], agent_id, team_id, task["since"],
                ))
                blocked.append({
                    "project": project["id"], "team": team_id, "agent": agent_id,
                    "task": task["id"], "title": task["title"], "since": task["since"],
                    "why": row["why"], "agent_running": state == "running" if state is not None else None,
                })
        for agent in agents.values():
            agent["tasks_known"] = True
        return trouble, blocked, version < 3 or not can_count_done or not can_read_class

    def _mail_preview(self, project, row, endpoint, identities):
        message = self._event(project, 0, row, identities)
        return {"what": message["what"], "title": message["title"],
                "who": message[endpoint], "at": message["at"]}

    def _human_ask(self, project, row, identities):
        actor = self._resolve(project, row["address"], identities)
        asker = actor if actor != "human" else None
        team = asker.rsplit("/", 1)[0] if asker else None
        subject = row["subject"]
        item = _trouble("human_ask", _event_title(subject or "") or "Open ask to the human",
                        asker, team, row["at"])
        msg_id = row["msg_id"]
        return {**item, "id": f"m{msg_id}", "key": f"{project}/msg/{msg_id}",
                "asker": asker, "subject": subject}

    def _join_open_items(self, records, inboxes, identities):
        for record in records.values():
            project, address = record["_project"], record["_address"]
            mail, asks = inboxes.get(project, (None, None))
            summary = record["open"]
            if mail is not None:
                rows = mail.get(address, [])
                summary["mail"] = rows[0]["total"] if rows else 0
                summary["mail_items"] = [self._mail_preview(project, row, "from", identities) for row in rows]
            if asks is not None:
                rows = asks.get(address, [])
                summary["asks"] = rows[0]["total"] if rows else 0
                summary["ask_items"] = [{
                    "title": _event_title(row["subject"]) if row["subject"] is not None else None,
                    "who": self._resolve(project, row["who"], identities),
                    "at": row["at"], "direction": row["direction"],
                } for row in rows]

    def _join_doing(self, projects, records, questions):
        visible = {}
        duplicates = set()
        for project in projects:
            for team in project["teams"]:
                for agent in team["agents"]:
                    key = agent["id"]
                    if key in visible:
                        duplicates.add(key)
                    visible[key] = agent
        present = {key: records[key] for key in visible if key in records and key not in duplicates}
        for key, record in present.items():
            agent = visible[key]
            if "created_at" in record:
                agent["created_at"] = record["created_at"]
            tasks = agent["tasks"]
            current = next((task for task in tasks if task["status"] == "in_progress"), tasks[0] if tasks else None)
            if current and current.get("title_truncated"):
                record["_current_task_title"] = int(current["id"][1:])
        deadline = monotonic() + DOING_BUDGET
        for key, record in present.items():
            if monotonic() >= deadline:
                break
            agent = visible[key]
            if agent["state"] != "running":
                continue
            waiting = None
            approval = agent["approval"]
            if approval is not None:
                waiting = _waiting_step("Waiting for a permission", approval["since"])
            ask = questions.get(record["_project"], {}).get(record["_address"])
            if waiting is None and ask is not None and isinstance(ask[0], str):
                recipient, since = ask
                project, separator, address = recipient.partition(":")
                if not separator:
                    project, address = record["_project"], project
                team = record["_team"]
                own_lead = address == f"{team}.lead" or (team == "default" and address == "lead")
                text = "Waiting for an answer"
                if project == record["_project"] and own_lead:
                    text += " from its lead"
                waiting = _waiting_step(text, since)
            record["waiting"] = waiting
            step = waiting if waiting is not None else _latest_step(record, deadline)
            if monotonic() < deadline:
                agent["doing"] = step
        return present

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
            if os.path.islink(directory):
                continue
            team = teams.get(name)
            agents = {agent["role"]: agent for agent in team["agents"]} if team else {}
            for file in _listed(directory, "A*.json"):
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
                for agent in _listed(state / "agents", "*.json"):
                    if os.path.isfile(agent):
                        role = agent.stem
                        identities[path.name, f"{name}.{role}"] = f"{path.name}/{name}/{role}"
        identities.update(self._snapshot_addresses())
        return identities

    def _snapshot_addresses(self):
        with self._lock:
            projects = self._cache["projects"]
        return self._project_addresses(projects)

    @staticmethod
    def _project_addresses(projects):
        return {(project["id"], f'{team["name"]}.{agent["role"]}'): agent["id"]
                for project in projects for team in project["teams"] for agent in team["agents"]}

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

    def _read_recent_events(self):
        try:
            dirs = self._dirs()
        except OSError:
            return []
        identities = self._addresses(dirs)
        now = int(time())
        arguments = (_iso(now - _RECENT_SECONDS), _iso(now))

        def candidates():
            for path in dirs:
                try:
                    with _store(path / "store.db") as (db, _):
                        for source in range(len(_STREAM_TIPS)):
                            try:
                                rows = _read_events(db, source, arguments, _RECENT_LIMIT, recent=True)
                            except sqlite3.Error:
                                continue
                            yield from (((row["at"], (path.name, source), row["id"]), row)
                                        for row in rows)
                except (OSError, sqlite3.Error, StoreProblem):
                    continue

        newest = nlargest(_RECENT_LIMIT, candidates(), key=lambda entry: entry[0])
        return [self._event(project, source, row, identities)
                for (_, (project, source), _), row in reversed(newest)]

    def events(self, after: str | None, limit: int = 200) -> dict:
        received_at = _iso(time(), timespec="milliseconds")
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
                                                for tip in _STREAM_TIPS]
                except (OSError, sqlite3.Error, StoreProblem):
                    continue
            github = self._github.events()
            if github.on:
                positions[_GITHUB_STREAM] = [_position(self._github.boot), _position(github.tip)]
            return {"cursor": _encode(positions), "events": [], "received_at": received_at,
                    "github": {"events_id": github.events_id}}

        identities = self._addresses(dirs)
        streams = {}
        for path in dirs:
            project = path.name
            try:
                with _store(path / "store.db") as (db, _):
                    current = positions.get(project, [_position(), _position()])
                    cursors = []
                    chunks = []
                    for index, tip in enumerate(_STREAM_TIPS):
                        base, upper, at, rowid = current[index]
                        if base == upper:
                            upper = max(base, db.execute(tip).fetchone()[0])
                        rows = _read_events(db, index, (base, upper, at, rowid), limit + 1) \
                            if upper > base else []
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
        # A cursor of an earlier server, or from before it was on, has seen none of these lines.
        boot, last = (stream[1] for stream in positions.get(_GITHUB_STREAM, [_position(), _position()]))
        last = last if boot == self._github.boot else 0
        github = self._github.events(last)
        if github.on:
            for last, event in github.entries[:limit - len(events)]:
                events.append(event)
            positions[_GITHUB_STREAM] = [_position(self._github.boot), _position(last)]
        return {"cursor": _encode(positions), "events": events, "received_at": received_at,
                "github": {"events_id": github.events_id}}

    def _event(self, project, source, row, identities):
        rowid = row["id"]
        subject = row["subject"] or ""
        if source == 0:
            key, kind, ref = f"{project}/msg/{rowid}", "message", f"m{rowid}"
            sender, recipient = row["sender"], row["recipient"]
            task = f't{row["task_id"]}' if type(row["task_id"]) is int and row["task_id"] > 0 else None
            if "@map" in (sender, recipient):
                # A Map send derives its stored subject from the message text.
                subject = "Map message" if sender == "@map" else "Reply to Map"
                title, what = subject, "message"
            else:
                title = _event_title(subject)
                what = _message_what(row, title)
        else:
            key, kind, ref = f"{project}/event/{rowid}", row["kind"], row["ref"]
            task = ref if kind != "agent_rotated" else None
            sender, recipient = row["actor"], row["assignee"]
            if kind == "task_delivered" and isinstance(sender, str) and sender:
                actor_project, _, actor = sender.rpartition(":")
                name = _task_team(actor)
                recipient = f"{actor_project or project}:{name}.lead"
            elif kind == "agent_rotated":
                subject = "Began a fresh conversation"
                recipient = sender
            title = _event_title(subject)
            what = _TASK_WHAT[kind]
        actor = self._resolve(project, sender, identities)
        if kind == "message" and actor is None and sender == "wolfmux":
            actor = "wolfmux"
        return {
            "key": key, "at": row["at"], "kind": kind, "from": actor,
            "to": self._resolve(project, recipient, identities), "ref": ref, "task": task,
            "subject": subject, "title": title, "what": what,
        }

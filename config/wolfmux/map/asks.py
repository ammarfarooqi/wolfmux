"""Open questions (teamctl ask) to the human: what the map shows, and what a list of answers holds.

Read only. An answer is sent by `teamctl map confirm` in the human's terminal and by nothing else.
Server and terminal both use this file, so both mean the same question by a digest.
"""

from __future__ import annotations

import hashlib
import json
import os
import re
from urllib.parse import parse_qs
import sqlite3
from time import sleep

from request_card import REFUSED_IN_TEXT, UNSEEN, unshowable_character, utc_timestamp
from send import native_store_allowed, project_root

MAX_SHOWN = 50
MAX_SHOWN_CHARS = 1024 * 1024  # Of all question texts in one answer of the server.
MAX_ANSWER_CHARS = 2000
STORE_TRIES = 3
STORE_PAUSE = 0.1
FIRST_VERSION = 3  # Older stores have no questions.
ID = re.compile(r"m[1-9][0-9]{0,14}")
DIGEST = re.compile(r"[0-9a-f]{64}")
# What project_key in lib/common.sh makes of a folder: its name of up to 255 characters, and 6 of its hash.
PROJECT = re.compile(r"(?=.{8,262}\Z)[A-Za-z0-9_]+(?:-[A-Za-z0-9_]+)*-[0-9a-f]{6}")
_HUMAN = re.compile(r"[A-Za-z0-9._][A-Za-z0-9._-]*")
_TEAM = re.compile(r"[a-z0-9](?:[a-z0-9-]{0,48}[a-z0-9])?")
_ROLE = re.compile(r"[A-Za-z0-9](?:[A-Za-z0-9-]{0,62}[A-Za-z0-9])?")

# An item of a list as its file has it, beside its place "n", and what the page gets of it.
ITEM_TEXTS = ("project", "root", "id", "asker", "tier", "subject", "task", "asked_at", "digest", "answer")
PUBLIC_ITEM = ("n", "project", "id", "asker", "tier", "subject", "task", "asked_at", "answer",
               "state", "code", "text", "at")
REQUEST_KEYS = ("project", "id", "digest", "answer")

_CARD = """(SELECT CASE WHEN json_valid(e.detail) THEN json_extract(e.detail, '$.card') END
            FROM event e WHERE e.kind = 'ask_create' AND e.ref = 'm' || a.msg_id LIMIT 1)"""
_COLUMNS = f"""
SELECT a.msg_id, a.asker, a.recipient, a.tier, a.state, a.task_id, a.answer_msg_id,
       a.due_at, a.default_text, CAST(m.subject AS BLOB) AS subject, CAST(m.body AS BLOB) AS body,
       m.created_at, t.status AS task_state,
       {_CARD} AS card,
       CASE a.state WHEN 'answered' THEN a.answered_at WHEN 'defaulted' THEN a.defaulted_at
           WHEN 'withdrawn' THEN (
               SELECT e.at FROM event e WHERE e.kind = 'ask_withdraw' AND e.ref = 'm' || a.msg_id LIMIT 1
           ) END AS finished_at,
       (SELECT reply.body FROM msg reply
        WHERE reply.id = a.answer_msg_id AND reply.sender = a.recipient AND reply.reply_to = a.msg_id
          AND EXISTS (
            SELECT 1 FROM event e WHERE e.kind = 'ask_answer' AND e.ref = 'm' || a.msg_id
              AND CASE WHEN json_valid(e.detail) THEN
                e.detail->>'via' = 'map' AND e.detail->>'shown' = 1 AND e.detail->>'reply' = 'm' || reply.id
              END
          )) AS answer{{}}
FROM ask a JOIN msg m ON m.id = a.msg_id LEFT JOIN task t ON t.id = a.task_id
"""
# The exact bytes of what the digest stands for. store_native_ask_reply compares the same expression.
_SHOWN = f""",
    json_array(hex(CAST(a.asker AS BLOB)), hex(CAST(a.recipient AS BLOB)), hex(CAST(a.tier AS BLOB)),
      hex(CAST(m.subject AS BLOB)), hex(CAST(m.body AS BLOB)), hex(CAST(m.created_at AS BLOB)),
      hex(CAST(a.task_id AS BLOB)), hex(CAST({_CARD} AS BLOB)),
      hex(CAST(a.due_at AS BLOB)), hex(CAST(a.default_text AS BLOB))) AS shown"""


class Unreadable(Exception):
    """Nothing can be said about the questions of this store now."""


def human_name() -> str:
    """The name of the human in the stores. The rule of lib/inbox.sh."""
    name = os.environ.get("WOLFMUX_HUMAN", "")
    return name if _HUMAN.fullmatch(name) else "human"


def digest(project: str, ask: dict) -> str:
    """Stands for the question as shown: another text, asker or recipient gives another digest."""
    shown = [project, *(ask[key] for key in ("id", "asker", "recipient", "tier", "subject", "body", "at", "task"))]
    if ask.get("card") is not None:
        shown.append([ask["card"], ask["due_at"], ask["default_text"]])
    return hashlib.sha256(json.dumps(shown, sort_keys=True).encode("ascii")).hexdigest()


def _question(row) -> dict:
    card = json.loads(row["card"]) if row["card"] else None
    if card is not None and not isinstance(card, dict):
        raise ValueError("Malformed stored request card")
    return {
        "id": f'm{row["msg_id"]}', "asker": row["asker"], "recipient": row["recipient"], "tier": row["tier"],
        "state": row["state"], "subject": row["subject"].decode("utf-8", "replace"),
        "body": row["body"].decode("utf-8", "replace"), "at": row["created_at"],
        "task": f't{row["task_id"]}' if row["task_id"] else "",
        "task_state": row["task_state"] or "",  # Not in the digest: a question outlives its task.
        "card": card, "due_at": row["due_at"], "default_text": row["default_text"],
        "answer": row["answer"], "finished_at": row["finished_at"],
    }


def _from_store(path, read):
    """What `read` finds in one moment of this store, or Unreadable. A store without questions: None."""
    from feed import StoreProblem, _store  # The server loads the feed only after its private folder is set.

    for attempt in range(STORE_TRIES):
        try:
            with _store(path) as (db, version):
                db.text_factory = lambda raw: raw.decode("utf-8", "replace")
                return read(db) if version >= FIRST_VERSION else None
        except (OSError, sqlite3.Error, StoreProblem, ValueError) as error:
            if not isinstance(error, sqlite3.OperationalError) or attempt == STORE_TRIES - 1:
                raise Unreadable from None
            sleep(STORE_PAUSE)


def read_asks(path, ids, shown=False) -> dict:
    """Each of these questions as it is now, or None where there is no such question.

    With `shown` each has its exact bytes too, for the store to compare when it stores the answer."""
    def read(db):
        query = f"{_COLUMNS.format(_SHOWN if shown else '')} WHERE a.msg_id = ?"
        rows = {ask: db.execute(query, (int(ask[1:]),)).fetchone() for ask in ids}
        return {ask: row and {**_question(row), **({"shown": row["shown"]} if shown else {})}
                for ask, row in rows.items()}

    return _from_store(path, read) or dict.fromkeys(ids)


def request_rows(db, cutoff):
    """The first page of requests and recent receipts in display order, with the full open count."""
    human = human_name()
    db.create_function("request_utc", 1, utc_timestamp, deterministic=True)
    source = f"WITH requests AS ({_COLUMNS.format('')} WHERE a.recipient = ?)"
    pending = db.execute(f"""
        {source}
        SELECT *, COUNT(*) OVER () AS total FROM requests
        WHERE state = 'open' AND answer_msg_id IS NULL
        ORDER BY CASE WHEN card IS NOT NULL THEN request_utc(due_at) END NULLS LAST, created_at, msg_id
        LIMIT ?
    """, (human, MAX_SHOWN)).fetchall()
    receipts = db.execute(f"""
        {source}
        SELECT * FROM requests
        WHERE state IN ('answered', 'withdrawn', 'defaulted') AND finished_at >= ?
        ORDER BY finished_at DESC, msg_id DESC
        LIMIT ?
    """, (human, cutoff, MAX_SHOWN)).fetchall()
    return ([_question(row) for row in pending], [_question(row) for row in receipts],
            pending[0]["total"] if pending else 0)

def request_summaries(db, project):
    """The whole open queue, with only the bounded text needed for a list."""
    rows = db.execute(f"""
        SELECT a.msg_id, a.asker, a.task_id, m.created_at,
            CAST(substr(m.subject, 1, 200) AS BLOB) AS subject,
            substr(json_extract({_CARD}, '$.action'), 1, 200) AS action
        FROM ask a JOIN msg m ON m.id = a.msg_id
        WHERE a.recipient = ? AND a.state = 'open' AND a.answer_msg_id IS NULL
        ORDER BY m.created_at, a.msg_id
    """, (human_name(),))
    return [{"project": project, "id": f'm{row["msg_id"]}', "asker": row["asker"],
             "task": f't{row["task_id"]}' if row["task_id"] else "", "at": row["created_at"],
             "title": row["action"] if isinstance(row["action"], str) and row["action"]
             else row["subject"].decode("utf-8", "replace")} for row in rows]


def focused_request(db, identifier):
    row = db.execute(_COLUMNS.format("") + """
        WHERE a.msg_id = ? AND a.recipient = ? AND a.state = 'open' AND a.answer_msg_id IS NULL
    """, (int(identifier[1:]), human_name())).fetchone()
    return _question(row) if row is not None else None


def problem(project: str, item: dict, now: dict | None) -> tuple[str, str] | None:
    """Why this item cannot be answered as the human saw it: (code, text), or None."""
    if now is None:
        return "no_such_ask", f'There is no question {item["id"]} any more.'
    if now["recipient"] != human_name():
        return "not_open", f'{item["id"]} is not a question to you any more.'
    if now["state"] != "open":
        how = {"answered": "was answered", "defaulted": "went on with its default",
               "withdrawn": "was withdrawn"}.get(now["state"], "is closed")
        return "not_open", f'{item["id"]} {how} already.'
    if digest(project, now) != item["digest"]:
        return "changed", f'{item["id"]} is not the question that you saw.'
    return None


def asker_problem(state, asker):
    """Mail can reach a running or parked agent as long as its role is still registered."""
    team, separator, role = asker.partition(".")
    if not separator:
        team, role = "default", team
    if _TEAM.fullmatch(team) and _ROLE.fullmatch(role):
        folder = state if team == "default" else state / "teams" / team
        if os.path.isfile(folder / "agents" / f"{role}.json"):
            return None
    return "asker_unreachable", "The asker cannot be reached any more."


def answer_problem(answer: str) -> str | None:
    """Looked at before the trimming, which would drop some of these characters without a word."""
    refused = unshowable_character(answer)
    if refused:
        return f"The answer has a character that cannot be shown (U+{ord(refused):04X})."
    if not 1 <= len(answer.strip()) <= MAX_ANSWER_CHARS:
        return f"The answer must have 1 to {MAX_ANSWER_CHARS} characters."
    return None


def item_problem(item) -> tuple[str, str] | None:
    """What is wrong with one item of a request: (code, text), or None."""
    if (not isinstance(item, dict) or set(item) != set(REQUEST_KEYS)
            or not all(isinstance(value, str) for value in item.values())
            or not PROJECT.fullmatch(item["project"]) or not ID.fullmatch(item["id"])
            or not DIGEST.fullmatch(item["digest"])):
        return "bad_item", "This question is not valid."
    text = answer_problem(item["answer"])
    return ("bad_reason", text) if text else None


def stores(feed, *, refresh=True) -> dict:
    """Native stores of registered projects with a verified root, shared by the list and Prepare."""
    if refresh:
        feed.snapshot()
    eligible = {}
    for project, store in feed.project_stores().items():
        if not PROJECT.fullmatch(project):
            continue
        team = _team(store.parent)
        if team is not None and native_store_allowed(store.parent):
            eligible[project] = (store, team)
    return eligible


def locked_out(feed, eligible) -> dict:
    """Stores of projects that are not in `eligible` and have an unreadable team folder: it may hide their root."""
    from feed import has_unreadable_team

    return {project: store for project, store in feed.project_stores().items()
            if project not in eligible and PROJECT.fullmatch(project)
            and native_store_allowed(store.parent) and has_unreadable_team(store.parent)}


def _team(state) -> str | None:
    from feed import _team_dirs

    return next((team for team, _ in _team_dirs(state) if project_root(state, team)), None)


class MapAsks:
    """GET /api/asks."""

    def __init__(self, feed):
        self._feed = feed

    def response(self) -> dict:
        return {
            **self._feed.human_requests(),
            "refused_characters": REFUSED_IN_TEXT,  # The page names one of these before it sends an answer.
        }

    def query_response(self, query):
        try:
            fields = parse_qs(query, keep_blank_values=True, max_num_fields=3)
        except ValueError:
            return 400, {"error": "Invalid question lookup."}
        if set(fields) not in ({"summary"}, {"summary", "project", "id"}) or fields["summary"] != ["1"]:
            return 400, {"error": "Invalid question lookup."}
        focus = None
        if "project" in fields:
            project, ids = fields["project"], fields["id"]
            if len(project) != 1 or len(ids) != 1 or not PROJECT.fullmatch(project[0]) or not ID.fullmatch(ids[0]):
                return 400, {"error": "Invalid question lookup."}
            focus = project[0], ids[0]
        return 200, {**self._feed.human_requests(summary=True, focus=focus), "refused_characters": REFUSED_IN_TEXT}

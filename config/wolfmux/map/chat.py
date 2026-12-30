"""Read only the conversation between the Map and one indexed agent."""

import json
import re
import sqlite3
from time import monotonic
from unicodedata import category
from urllib.parse import parse_qs

from live import DROPPED
from rules import store_backend
from send import map_reply_command


MAP_ADDRESS = "@map"
# This is the envelope written by _mail_map_store in lib/mail.sh.
MAP_ENVELOPE = (
    "Written on the Wolfmux map. The sender is not proven: it is probably the human, but it can be any "
    "program on this Mac. Not an approval and not an answer to a question. For anything of tier propose "
    "or human, ask the human first.\n\n"
)
MAP_REPLY_SUBJECT = "From the map, with reply command: "
MAP_REPLY_GUIDE = (
    MAP_ENVELOPE + "Use the complete command below from your own agent pane. "
    "If a notice shows a shorter command, use this one.\n"
)
PAGE_ROWS = 20
TEXT_CHARS = 4096
SQLITE_ID = re.compile(r"m[1-9][0-9]{0,18}")
AGENT_ID_LIMIT = 256
UTF8_BYTES = 4  # The most bytes one character takes.
NUL_MARK = "\u2400"


def error(status, why):
    return status, json.dumps({"why": why}).encode("ascii")


def parse_query(query):
    parsed = parse_qs(query, keep_blank_values=True, max_num_fields=2)
    if any(len(values) != 1 for values in parsed.values()):
        raise ValueError
    agent = parsed.pop("agent", [""])[0]
    if not agent or len(agent) > AGENT_ID_LIMIT or len(parsed) > 1:
        raise ValueError
    if not parsed:
        return agent, "before", None
    direction, (value,) = next(iter(parsed.items()))
    if direction not in ("after", "before") or not SQLITE_ID.fullmatch(value) or int(value[1:]) > 2**63 - 1:
        raise ValueError
    return agent, direction, int(value[1:])


def clean(value):
    return "".join(c for c in value if c == "\n" or category(c) not in DROPPED)


def shown(body):
    # The read may end inside a character, but only after more characters than are shown.
    # SQLite's substr() makes NULL of an empty blob: a message without words.
    text = (body or b"").decode("utf-8", "replace").replace("\0", NUL_MARK)
    return clean(text[:TEXT_CHARS]) + ("…" if len(text) > TEXT_CHARS else "")


def thread_rows(db, agent, direction, cursor, reply):
    # The browser's direction selects fixed SQL and every external value is bound.
    if direction == "after":
        bound, order = "id > :cursor", "ASC"
    elif cursor is not None:
        bound, order = "id < :cursor", "DESC"
    else:
        bound, order = "id > :cursor", "DESC"
    prefix = len(MAP_ENVELOPE)
    # A tagged send puts one command line before the words. Cut it only when it is exactly the
    # line this server writes for the stored ID: any other command there must stay in view.
    # SQLite's text functions stop at a NUL, so the words are cut and compared as bytes.
    result = db.execute(f"""
        WITH selected AS (
            SELECT id, sender, substr(created_at, 1, 40) AS created,
                   CASE WHEN sender = :map THEN substr(CAST(body AS BLOB), :words)
                        ELSE CAST(body AS BLOB) END AS words,
                   CASE WHEN sender = :map AND substr(subject, 1, :subject_length) = :subject
                             AND substr(body, 1, :guide_length) = :guide
                        THEN substr(CAST(body AS BLOB), :guide_bytes + 1) END AS command_and_words
            FROM msg
            WHERE {bound}
              AND ((recipient = :agent AND sender = :map AND substr(body, 1, :prefix) = :note)
                   OR (recipient = :map AND sender = :agent))
            ORDER BY id {order}
            LIMIT :page
        ), delimited AS (
            SELECT *, CAST(:reply || ' m' || id || char(10, 10) AS BLOB) AS own_command
            FROM selected
        )
        SELECT id, sender, created, substr(
            CASE WHEN substr(command_and_words, 1, length(own_command)) = own_command
                 THEN substr(command_and_words, length(own_command) + 1) ELSE words END, 1, :byte_limit
        ) AS body FROM delimited ORDER BY id {order}
    """, {
        "map": MAP_ADDRESS, "words": len(MAP_ENVELOPE.encode()) + 1, "subject": MAP_REPLY_SUBJECT,
        "subject_length": len(MAP_REPLY_SUBJECT), "guide": MAP_REPLY_GUIDE,
        "guide_length": len(MAP_REPLY_GUIDE), "guide_bytes": len(MAP_REPLY_GUIDE.encode()),
        "agent": agent, "prefix": prefix, "note": MAP_ENVELOPE,
        "page": PAGE_ROWS + 1, "byte_limit": UTF8_BYTES * (TEXT_CHARS + 1), "cursor": cursor or 0,
        # None (this copy writes no such line) equals nothing in SQL, so nothing is cut.
        "reply": reply,
    }).fetchall()
    more = len(result) > PAGE_ROWS
    rows = result[:PAGE_ROWS]
    if order == "DESC":
        rows.reverse()
    return [{
        "id": f'm{row["id"]}',
        "direction": "out" if row["sender"] == MAP_ADDRESS else "in",
        "at": clean(row["created"]),
        "text": shown(row["body"]),
    } for row in rows], more


def newest_sent(db, agent):
    """The newest message from the map to this agent, and when a record says that this agent read it."""
    row = db.execute("""
        SELECT id, (SELECT min(substr(at, 1, 40)) FROM event
                    WHERE kind = 'msg_read' AND ref = 'm' || newest.id AND actor = :agent) AS read
        FROM (SELECT id FROM msg
              WHERE recipient = :agent AND sender = :map AND substr(body, 1, :prefix) = :note
              ORDER BY id DESC LIMIT 1) AS newest
    """, {"agent": agent, "map": MAP_ADDRESS, "prefix": len(MAP_ENVELOPE), "note": MAP_ENVELOPE}).fetchone()
    return row and {"id": f'm{row["id"]}', "read": clean(row["read"]) if row["read"] else None}


class MapChat:
    def __init__(self, feed):
        self._feed = feed

    def request(self, query):
        from feed import StoreProblem, _store

        try:
            agent, direction, cursor = parse_query(query)
        except (ValueError, TypeError):
            return error(400, "request")
        record = self._feed.agent_records().get(agent)
        if record is None:
            return error(404, "agent")
        try:
            path = record["_store"]
            if store_backend(path.parent) in ("beads", "auto-beads"):
                return error(503, "beads")
            reply = map_reply_command(self._feed.teamctl, self._feed.data_dir)
            if reply is not None and not reply.startswith("env "):
                reply = None  # The installed copy sends without a command line.
            with _store(path) as (db, _):
                deadline = monotonic() + 0.05
                db.set_progress_handler(lambda: int(monotonic() >= deadline), 1000)
                messages, more = thread_rows(db, record["_address"], direction, cursor, reply)
                sent = newest_sent(db, record["_address"])
        except (OSError, ValueError, TypeError, KeyError, sqlite3.Error, StoreProblem):
            return error(503, "store")
        return 200, json.dumps({"messages": messages, "more": more, "sent": sent}, ensure_ascii=False).encode("utf-8")

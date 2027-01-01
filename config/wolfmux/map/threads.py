"""Read the messages of all projects as threads, for the Messages view. Nothing is ever marked.

A thread is a message and everything that replies to it (msg.reply_to). A body leaves the store only
where the Map shows it already: a conversation with the Map (chat.py), and a question to the human that
is still open (feed.py). Everywhere else: subject, sender, recipient and time. The search sees no more.
"""

import json
import re
import sqlite3
from time import monotonic
from urllib.parse import parse_qs

from asks import human_name
from chat import MAP_ADDRESS, clean, error, shown, thread_rows
from rules import store_backend
from send import map_reply_command

PAGE = 50
MAX_LIMIT = 500
SCAN_ROWS = 4000  # The newest messages of one project; older ones are named, not read.
THREAD_ROWS = 100  # The newest messages of one thread.
CHAT_PAGES = 10  # How far back the words of one Map conversation are looked for.
SUBJECT_CHARS = 200
SECONDS = 0.5  # For one store.
QUERY_CHARS = 512  # A project folder name can be 262 characters.
THREAD_KEY = re.compile(r"([A-Za-z0-9._-]{1,262})/m([1-9][0-9]{0,17})")
FIELDS = {"q", "team", "agent", "unread", "limit", "thread"}


def parse_query(query):
    parsed = parse_qs(query, keep_blank_values=True, max_num_fields=len(FIELDS))
    if set(parsed) - FIELDS or any(len(values) != 1 or len(values[0]) > QUERY_CHARS for values in parsed.values()):
        raise ValueError
    asked = {key: values[0] for key, values in parsed.items()}
    limit = int(asked.get("limit") or PAGE)
    if not 0 < limit <= MAX_LIMIT:
        raise ValueError
    thread = None
    if "thread" in asked:
        match = THREAD_KEY.fullmatch(asked["thread"])
        if not match:
            raise ValueError
        thread = match[1], int(match[2])
    return asked, limit, thread


def team_of(address):
    """The team of an address; the Map and the human belong to none."""
    if address in (MAP_ADDRESS, human_name()) or not address:
        return None
    return address.split(".", 1)[0] if "." in address else "default"


def subject_of(row):
    # A Map send derives its stored subject from the words, so it is not shown (feed.py does the same).
    if row["sender"] == MAP_ADDRESS:
        return "Map message"
    if row["recipient"] == MAP_ADDRESS:
        return "Reply to Map"
    return clean(row["subject"] or "").replace("\n", " ")


def rooted(rows):
    """The first visible ancestor of every message."""
    parents = {row["id"]: row["reply_to"] for row in rows}
    roots = {}
    for start in parents:
        path, seen, node = [], set(), start
        while node not in roots and node not in seen and parents.get(node) in parents:
            path.append(node)
            seen.add(node)
            node = parents[node]
        root = roots.get(node, node)
        roots.update(dict.fromkeys([*path, node], root))
    return roots


def read_rows(db):
    rows = db.execute("""
        SELECT id, sender, recipient, substr(subject, 1, ?) AS subject, status, reply_to,
               substr(created_at, 1, 40) AS created
        FROM msg ORDER BY id DESC LIMIT ?
    """, (SUBJECT_CHARS, SCAN_ROWS + 1)).fetchall()
    return rows[:SCAN_ROWS][::-1], len(rows) > SCAN_ROWS


def open_questions(db, version):
    """The questions to the human that nobody answered yet."""
    if version < 3:
        return set()
    return {row[0] for row in db.execute(
        "SELECT msg_id FROM ask WHERE recipient = ? AND state = 'open' AND answer_msg_id IS NULL",
        (human_name(),))}


def words_of(db, rows, asked, agents, reply, short=None):
    """The bodies that may be shown, of these rows, by message number. `short` gets the conversations
    that go back further than was looked."""
    words = {}
    for row in rows:
        if row["id"] in asked:
            body = db.execute("SELECT substr(CAST(body AS BLOB), 1, 16388) FROM msg WHERE id = ?",
                              (row["id"],)).fetchone()
            words[row["id"]] = shown(body[0])
    # The conversation with the Map is read by chat.py's own query, so both show the same words.
    wanted = {}
    for row in rows:
        pair = (row["sender"], row["recipient"])
        if MAP_ADDRESS in pair:
            other = pair[0] if pair[1] == MAP_ADDRESS else pair[1]
            if other in agents:
                wanted.setdefault(other, set()).add(row["id"])
    for address, numbers in wanted.items():
        cursor = max(numbers) + 1
        for _ in range(CHAT_PAGES):
            page, more = thread_rows(db, address, "before", cursor, reply)
            for message in page:
                if int(message["id"][1:]) in numbers:
                    words[int(message["id"][1:])] = message["text"]
            if not page or not more or int(page[0]["id"][1:]) <= min(numbers):
                break
            cursor = int(page[0]["id"][1:])
        else:
            if short is not None:
                short.add(address)
    return words


class MapThreads:
    def __init__(self, feed):
        self._feed = feed

    def request(self, query):
        try:
            asked, limit, thread = parse_query(query)
        except (ValueError, TypeError):
            return error(400, "request")
        answer = self._thread(*thread) if thread else self._list(asked, limit)
        if answer is None:
            return error(404, "thread")
        return 200, json.dumps(answer, ensure_ascii=False).encode("utf-8", "replace")

    def _agents(self):
        """The registered agents by project and address: the only ones the Map can write to."""
        agents = {}
        for key, record in self._feed.agent_records().items():
            agents.setdefault(record["_project"], {})[record["_address"]] = {
                "id": key, "role": record["_address"], "isLead": record["_address"].rsplit(".", 1)[-1] == "lead",
            }
        return agents

    def _reply_command(self):
        reply = map_reply_command(self._feed.teamctl, self._feed.data_dir)
        return reply if reply is None or reply.startswith("env ") else None

    def _read(self, project, path, work, problems):
        from feed import StoreProblem, _store

        if not path.exists():
            return None
        try:
            if store_backend(path.parent) in ("beads", "auto-beads"):
                problems.append({"project": project, "what": "beads"})
                return None
            with _store(path) as (db, version):
                deadline = monotonic() + SECONDS
                db.set_progress_handler(lambda: int(monotonic() >= deadline), 1000)
                return work(db, version)
        except (OSError, ValueError, TypeError, KeyError, sqlite3.Error, StoreProblem):
            problems.append({"project": project, "what": "store"})
            return None

    def _list(self, asked, limit):
        human, agents, reply = human_name(), self._agents(), self._reply_command()
        needle = asked.get("q", "").strip().casefold()
        threads, problems, teams, people = [], [], set(), set()
        older, short = [], set()

        def work(project):
            def read(db, version):
                rows, cut = read_rows(db)
                if cut:
                    older.append(project)
                questions, roots = open_questions(db, version), rooted(rows)
                far = set()
                words = words_of(db, rows, questions, agents.get(project, {}), reply, far) if needle else {}
                short.update([project] if far else [])
                grouped = {}
                for row in rows:
                    grouped.setdefault(roots[row["id"]], []).append(row)
                    for address in (row["sender"], row["recipient"]):
                        if team := team_of(address):
                            teams.add((project, team))
                            people.add((project, address))
                for root, messages in grouped.items():
                    addresses = {a for m in messages for a in (m["sender"], m["recipient"])}
                    if asked.get("team") and asked["team"] not in {f"{project}/{team_of(a)}" for a in addresses}:
                        continue
                    if asked.get("agent") and asked["agent"] not in {f"{project}/{a}" for a in addresses}:
                        continue
                    unread = sum(m["recipient"] == human and m["status"] != "closed" for m in messages)
                    waiting = any(m["id"] in questions for m in messages)
                    if asked.get("unread") == "1" and not (unread or waiting):
                        continue
                    if needle and not any(
                            needle in "\n".join((subject_of(m), m["sender"], m["recipient"],
                                                 words.get(m["id"], ""))).casefold() for m in messages):
                        continue
                    first, last = messages[0], messages[-1]
                    threads.append({
                        "key": f"{project}/m{root}", "project": project, "subject": subject_of(first),
                        "from": clean(last["sender"]), "to": clean(last["recipient"]), "at": clean(last["created"]),
                        "count": len(messages), "unread": unread, "waiting": waiting,
                    })
            return read

        for project, path in sorted(self._feed.project_stores().items()):
            self._read(project, path, work(project), problems)
        threads.sort(key=lambda row: (row["at"], row["key"]), reverse=True)
        return {
            "you": human, "threads": threads[:limit], "more": len(threads) > limit, "older": sorted(older), "short": sorted(short),
            "teams": [{"id": f"{p}/{t}", "project": p, "team": t} for p, t in sorted(teams)],
            "agents": [{"id": f"{p}/{a}", "project": p, "agent": a} for p, a in sorted(people)],
            "problems": problems,
        }

    def _thread(self, project, number):
        path = self._feed.project_stores().get(project)
        if path is None:
            return None
        human, agents = human_name(), self._agents().get(project, {})
        reply, problems = self._reply_command(), []

        def read(db, version):
            rows, cut = read_rows(db)
            roots = rooted(rows)
            if number not in roots:
                return None
            messages = [row for row in rows if roots[row["id"]] == roots[number]]
            shown_rows = messages[-THREAD_ROWS:]
            questions = open_questions(db, version)
            words = words_of(db, shown_rows, questions, agents, reply)
            answer = []
            for row in shown_rows:
                message = {
                    "id": f'm{row["id"]}', "from": clean(row["sender"]), "to": clean(row["recipient"]),
                    "at": clean(row["created"]), "subject": subject_of(row),
                    "unread": row["recipient"] == human and row["status"] != "closed",
                    "waiting": row["id"] in questions,
                }
                if row["id"] in words:
                    message["body"] = words[row["id"]]
                answer.append(message)
            addresses = [a for m in reversed(messages) for a in (m["sender"], m["recipient"])]
            return {
                "key": f'{project}/m{roots[number]}', "project": project, "messages": answer,
                # The thread's own subject, also when its first message is not among those shown.
                "subject": subject_of(messages[0]),
                "earlier": len(messages) - len(shown_rows), "cut": cut,
                "reply": [agents[a] for a in dict.fromkeys(addresses) if a in agents],
            }

        found = self._read(project, path, read, problems)
        if problems:
            return {"key": f"{project}/m{number}", "project": project, "messages": [], "earlier": 0,
                    "cut": False, "reply": [], "problem": problems[0]["what"]}
        return found

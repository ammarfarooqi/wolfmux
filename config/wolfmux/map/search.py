"""Search over what the teams wrote down: shared memories, tasks, task reports and decisions.

The index lives in memory only; every store is read and never written. Only these are read: the
memory, task and ask tables (with the subject of the asked message) and the reports folder beside
a store. No message body is read here. The text of a question to the human and its answer come
from what the Map already shows (Feed.human_requests). Team memory folders are never opened.
"""

from __future__ import annotations

import os
import re
import sqlite3
import stat
from threading import Lock
from time import monotonic, time
from urllib.parse import parse_qs

from feed import StoreProblem, _store, _team_dirs
from send import native_store_allowed

KINDS = ("memory", "decision", "task", "report")
MAX_QUERY_CHARS = 200
MAX_WORDS = 12
MAX_RESULTS = 50
MAX_TEXT = 2_000_000  # Of one file or item. A longer one keeps its newest part and says so.
RETRY_SECONDS = 15  # A store that could not be read is left alone for this long.
SNIPPET_WORDS = 24
START, END = "\x02", "\x03"
_REPORT = re.compile(r"(t[0-9]+)(~p?[0-9]+)?\.md")
_WORDS = re.compile(r'"([^"]*)"?|([^\s"]+)')
_CONTROLS = re.compile("[\x00-\x08\x0b-\x1f\x7f]")


def _clean(value) -> str:
    text = value.decode("utf-8", "replace") if isinstance(value, bytes) else str(value or "")
    return _CONTROLS.sub(" ", text[-MAX_TEXT:])


def _team(address) -> str:
    name = str(address or "").rsplit(":", 1)[-1]
    team, separator, _ = name.partition(".")
    return team if separator else ""


def _item(kind, project, ref, title, text, *, at="", who="", team="", status="", cut=False) -> dict:
    return {"id": f"{kind}:{project}:{ref}", "kind": kind, "project": project, "ref": ref,
            "title": _clean(title), "text": _clean(text), "at": at or "", "who": who or "",
            "team": team, "status": status or "", "cut": cut or len(str(text or "")) > MAX_TEXT}


def _sections(*pairs) -> str:
    return "\n\n".join(f"{label}\n{value}" if label else str(value) for label, value in pairs if value)


def _read_text(path) -> tuple[str, float, bool] | None:
    """(text, time, cut) of a regular file that is no link, or None.

    A file over MAX_TEXT bytes gives its newest part, from the first whole line."""
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW)
    except OSError:
        return None
    try:
        with os.fdopen(fd, "rb") as file:
            info = os.fstat(file.fileno())
            if not stat.S_ISREG(info.st_mode):
                return None
            cut = info.st_size > MAX_TEXT
            if cut:
                file.seek(info.st_size - MAX_TEXT - 1)
                file.readline()
            return file.read(MAX_TEXT).decode("utf-8", "replace"), info.st_mtime, cut
    except OSError:
        return None


def _iso(seconds) -> str:
    from datetime import datetime, timezone

    return datetime.fromtimestamp(seconds, timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def _reports(project, state, titles) -> list:
    folder = state / "reports"
    if os.path.islink(folder):
        return []
    try:
        names = sorted(os.listdir(folder))
    except OSError:
        return []
    items = []
    for name in names:
        match = _REPORT.fullmatch(name)
        read = match and _read_text(folder / name)
        if not read:
            continue
        task, extra = match[1], match[2]
        title, team, who = titles.get(task, ("", "", ""))
        items.append(_item("report", project, name[:-3], title or f"Report of {task}", read[0],
                           at=_iso(read[1]), who=who, team=team, status="earlier" if extra else "",
                           cut=read[2]))
        items[-1]["ref"] = task
    return items


def _decisions(project, state) -> list:
    """What a lead recorded with `teamctl decide`: one "<time>\\t<text>" line per decision."""
    items = []
    for team, folder in _team_dirs(state):
        read = _read_text(folder / "decisions")
        if not read:
            continue
        number = 0
        for line in read[0].split("\n"):
            at, tab, text = line.partition("\t")
            if not tab:
                continue
            number += 1
            words = _clean(text)
            title = words if len(words) <= 80 else words[:79] + "…"
            name = "" if team == "default" else team
            items.append(_item("decision", project, f"d.{team}.{number}", title, words, at=at,
                               team=name, status="recorded", cut=read[2]))
    return items


def _rows(project, db, version) -> tuple[list, dict]:
    items, titles = [], {}
    for row in db.execute("SELECT key, text, author, updated_at FROM memory"):
        items.append(_item("memory", project, row["key"], row["key"], row["text"],
                           at=row["updated_at"], who=row["author"], team=_team(row["author"])))
    for row in db.execute("SELECT id, title, description, notes, close_reason, status, assignee,"
                          " updated_at FROM task"):
        ref, team = f't{row["id"]}', _team(row["assignee"])
        titles[ref] = (row["title"], team, row["assignee"])
        text = _sections(("", row["description"]), ("Notes", row["notes"]), ("Closed", row["close_reason"]))
        items.append(_item("task", project, ref, row["title"], text, at=row["updated_at"],
                           who=row["assignee"], team=team, status=row["status"]))
    if version >= 3:  # Older stores have no questions.
        for row in db.execute("SELECT a.msg_id, a.asker, a.recipient, a.state, a.task_id, m.subject,"
                              " m.created_at FROM ask a JOIN msg m ON m.id = a.msg_id"):
            asked = f'Asked by {row["asker"]} to {row["recipient"]}'
            if row["task_id"] is not None:
                asked += f' about t{row["task_id"]}'
            items.append(_item("decision", project, f'm{row["msg_id"]}', row["subject"], asked,
                               at=row["created_at"], who=row["asker"], team=_team(row["asker"]),
                               status=row["state"]))
    return items, titles


def _mark(path) -> tuple | None:
    try:
        info = os.stat(path)
    except OSError:
        return None
    return info.st_mtime_ns, info.st_size


def _stamp(store) -> tuple:
    """Changes when anything that is read changes. Each report counts by itself: one that is
    written in place leaves its folder as it was."""
    ledgers = (folder / "decisions" for _, folder in _team_dirs(store.parent))
    reports = store.parent / "reports"
    try:
        names = sorted(name for name in os.listdir(reports) if _REPORT.fullmatch(name))
    except OSError:
        names = []
    files = (store, store.with_name("store.db-wal"), *ledgers)
    return tuple(map(_mark, files)) + tuple((name, _mark(reports / name)) for name in names)


def _terms(query) -> list[str]:
    found = (quoted or word for quoted, word in _WORDS.findall(query[:MAX_QUERY_CHARS]))
    return [term for term in found if any(character.isalnum() for character in term)][:MAX_WORDS]


def _parts(marked) -> list:
    parts = []
    for index, piece in enumerate(re.split(f"[{START}{END}]", marked)):
        if piece:
            parts.append([piece, index % 2 == 1])
    return parts


class _Index:
    """One read of all stores, searched with SQLite's full text search or, without it, word by word."""

    def __init__(self, items, fts):
        self.items = items
        self.db = None
        if not fts:
            return
        db = sqlite3.connect(":memory:", check_same_thread=False)
        try:
            db.execute("CREATE VIRTUAL TABLE doc USING fts5(title, text, tokenize='unicode61 remove_diacritics 2')")
        except sqlite3.OperationalError:
            db.close()
            return
        db.executemany("INSERT INTO doc(rowid, title, text) VALUES (?,?,?)",
                       ((number, item["title"], item["text"]) for number, item in enumerate(items)))
        self.db = db

    def match(self, terms) -> list:
        """(item number, snippet parts), best first."""
        if self.db is None:
            return self._scan(terms)
        query = " ".join('"' + term.replace('"', '""') + '"' for term in terms)
        rows = self.db.execute(
            "SELECT rowid, snippet(doc, 1, ?, ?, '…', ?) FROM doc WHERE doc MATCH ?"
            " ORDER BY bm25(doc, 5.0, 1.0), rowid", (START, END, SNIPPET_WORDS, query))
        return [(number, _parts(marked)) for number, marked in rows]

    def _scan(self, terms) -> list:
        patterns = [re.compile(rf"(?<!\w){re.escape(term)}(?!\w)", re.IGNORECASE) for term in terms]
        any_term = re.compile("|".join(pattern.pattern for pattern in patterns), re.IGNORECASE)
        found = []
        for number, item in enumerate(self.items):
            whole = f'{item["title"]}\n{item["text"]}'
            if not all(pattern.search(whole) for pattern in patterns):
                continue
            hit = any_term.search(item["text"])
            start = max(hit.start() - 60, 0) if hit else 0
            cut = item["text"][start:start + 180]
            marked = any_term.sub(lambda match: f"{START}{match[0]}{END}", cut)
            score = 5 * len(any_term.findall(item["title"])) + len(any_term.findall(item["text"]))
            found.append((-score, number, _parts(marked)))
        return [(number, parts) for _, number, parts in sorted(found)]


class MapSearch:
    """GET /api/search."""

    def __init__(self, feed, fts=True, clock=monotonic):
        self._feed = feed
        self._clock = clock
        self._fts = fts
        self._lock = Lock()
        # project -> (stamp, items of the last good read, when a read failed or None)
        self._read = {}
        self._index = None
        self._shown = None
        self._built = 0.0

    def _project(self, project, store):
        if not native_store_allowed(store.parent):
            return []
        try:
            with _store(store) as (db, version):
                items, titles = _rows(project, db, version)
        except (OSError, sqlite3.Error, StoreProblem, ValueError):
            return None
        return items + _reports(project, store.parent, titles) + _decisions(project, store.parent)

    def _shown_texts(self) -> dict:
        """The question and answer texts that the Map shows now."""
        try:
            page = self._feed.human_requests()
        except Exception:
            return {}
        texts = {}
        for item in [*page.get("requests", []), *page.get("receipts", [])]:
            text = _sections(("", item.get("body")), ("Answer", item.get("answer")))
            if text:
                texts[f'decision:{item.get("project")}:{item.get("id")}'] = _clean(text)
        return texts

    def _current(self):
        stores = self._feed.project_stores()
        changed = self._index is None or set(self._read) - set(stores)
        read = {}
        for project, store in stores.items():
            stamp = _stamp(store)
            held = self._read.get(project)
            failed = held[2] if held else None
            due = (held is None or held[0] != stamp if failed is None
                   else self._clock() - failed >= RETRY_SECONDS)
            if due:
                items = self._project(project, store)
                if items is None:
                    held = (stamp, held[1] if held else [], self._clock())
                else:
                    changed = changed or held is None or items != held[1]
                    held = (stamp, items, None)
            read[project] = held
        self._read = read
        shown = self._shown_texts()
        if changed or shown != self._shown:
            items = []
            for _, project_items, _ in read.values():
                for item in project_items:
                    extra = shown.get(item["id"])
                    items.append({**item, "text": f'{item["text"]}\n\n{extra}'} if extra else item)
            self._index = _Index(items, self._fts)
            self._shown = shown
            self._built = time()
        return self._index

    def find(self, query, kind="", project="") -> dict:
        terms = _terms(query)
        with self._lock:
            index = self._current()
            unread = sorted(name for name, (_, _, failed) in self._read.items() if failed is not None)
            matches = index.match(terms) if terms else []
        counts, results, total = {}, [], 0
        for number, parts in matches:
            item = index.items[number]
            if project and item["project"] != project:
                continue
            counts[item["kind"]] = counts.get(item["kind"], 0) + 1
            if kind and item["kind"] != kind:
                continue
            total += 1
            if len(results) < MAX_RESULTS:
                results.append({**{key: value for key, value in item.items() if key != "text"},
                                "snippet": parts})
        return {"results": results, "total": total, "counts": counts, "unread": unread,
                "projects": sorted(self._read), "read_at": _iso(self._built)}

    def request(self, query) -> tuple[int, dict | None]:
        """The query string of GET /api/search: q with kind and project, or open=<id>."""
        given = parse_qs(query, keep_blank_values=True)
        if not given or set(given) - {"q", "kind", "project", "open"} or any(len(v) != 1 for v in given.values()):
            return 400, None
        one = {name: values[0] for name, values in given.items()}
        if "open" in one:
            item = self.open(one["open"])
            return (200, item) if item else (404, None)
        if one.get("kind", "") not in ("", *KINDS):
            return 400, None
        return 200, self.find(one.get("q", ""), one.get("kind", ""), one.get("project", ""))

    def open(self, ident) -> dict | None:
        with self._lock:
            index = self._current()
        return next((dict(item) for item in index.items if item["id"] == ident), None)

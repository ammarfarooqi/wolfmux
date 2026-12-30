"""Lists of commands prepared on the map. A list is a request and nothing more.

The server checks a list against the store, which it only reads, and leaves it as a file.
`teamctl map confirm` (lib/map-confirm.sh, confirm.py) shows it to the human in a terminal and runs it.
Nothing here runs a command of a list, changes a task or answers a question. A reason or an answer is in
no log and no error text. A list has one kind: "unblock" (tasks) or "answer" (questions, asks.py).

The files of a list in <data>/map/commands, in the order in which they appear:
    <id>.json         waiting; the terminal takes it by renaming it, the server ends it the same way
    <id>.taken        a terminal has it
    <id>.dropped      the server has ended it and still has to write its result
    <id>.result.json  what became of it; a list that a terminal runs has one from the start
"""

from __future__ import annotations

from collections import deque
from contextlib import contextmanager
from datetime import datetime, timedelta, timezone
import fcntl
import json
import os
from pathlib import Path
import re
import secrets
import sqlite3
import stat
import subprocess
from threading import Lock
from time import monotonic, sleep, time
from unicodedata import category

import asks
from send import REFUSED, map_cli_command, native_store_allowed, project_root

PS = "/bin/ps"
MAX_BODY_BYTES = 512 * 1024  # 20 answers of 2000 characters, each character escaped as two \uXXXX.
MAX_ITEMS = 20
MAX_REASON_CHARS = 1000
# As feed.py cuts them for the snapshot.
TITLE_LIMIT = 200
WHY_LIMIT = 600
LIFE = timedelta(minutes=10)
# (lists, seconds): for the whole server.
RATES = ((1, 2), (30, 10 * 60))
KEEP_RESULTS = 20
KEEP_SECONDS = 24 * 3600
MAX_FILE_BYTES = 1024 * 1024
STORE_TRIES = 3
STORE_PAUSE = 0.1
LOCK_SECONDS = 3  # For this server's lock and the other server's together.
LOCK_PAUSE = 0.05
PS_SECONDS = 2
ENDINGS = ("json", "taken", "dropped", "result.json")
LIST_STATES = frozenset(("taken", "finished", "refused", "discarded", "expired", "unknown"))
ITEM_STATES = frozenset(("waiting", "done", "skipped", "failed", "not_run", "unknown"))
_ID = re.compile(r"[A-Za-z0-9_-]{22,64}")
_NAME = re.compile(r"[A-Za-z0-9._-]{1,64}")
_TASK = re.compile(r"t[1-9][0-9]{0,14}")
_TIME = re.compile(r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z")
_NOTE_HEAD = re.compile(r"^\S+ ([0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z): ", re.MULTILINE)

_ITEM_TEXTS = ("agent", "root", "project", "team", "role", "task", "reason", "title", "why", "since")
_LIST_KEYS = {"v", "id", "kind", "check", "created", "expires", "items"}
_ITEM_KEYS = {"n", "mark", "agent_running", *_ITEM_TEXTS}
_RESULT_KEYS = {"state", "pid", "pid_start"}
_OUTCOME_KEYS = {"state", "code", "text", "at"}
_WAITING = {"state": "waiting", "code": None, "text": "", "at": None}
_PUBLIC_ITEM = ("n", "agent", "project", "team", "role", "task", "title", "why", "since", "reason",
                "agent_running", "state", "code", "text", "at")
_PUBLIC_ITEMS = {"unblock": _PUBLIC_ITEM, "answer": asks.PUBLIC_ITEM}
_REQUEST_KEYS = {"unblock": ("agent", "task", "since", "reason"), "answer": asks.REQUEST_KEYS}
_NOUNS = {"unblock": "task", "answer": "question"}


class CommandRefused(Exception):
    """An answer that is not 200: its status, a code for the page and a finished sentence."""

    def __init__(self, status, code, text, **more):
        super().__init__(code)
        self.status = status
        # "list" stands beside "error", "items" inside it (S1.8).
        shown = {"list": more.pop("list")} if "list" in more else {}
        self.body = {"error": {"code": code, "text": text, **more}, **shown}


def _bad(text="This list is not valid.", items=None):
    return CommandRefused(400, "bad_request", text, **({"items": items} if items else {}))


def _fault(place, code, text):
    return {"n": place, "code": code, "text": text}


def _unique(pairs):
    fields = dict(pairs)
    if len(fields) != len(pairs):
        raise ValueError
    return fields


def _now():
    return datetime.now(timezone.utc)


def _stamp(moment):
    return moment.strftime("%Y-%m-%dT%H:%M:%SZ")


def _moment(text):
    return datetime.strptime(text, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc)


# --- the request -----------------------------------------------------------------------------------

def parse_body(raw: bytes) -> dict:
    """The checked fields of a request body, or CommandRefused. Nothing is corrected but outer space."""
    try:
        data = json.loads(raw.decode("utf-8"), object_pairs_hook=_unique)
    except (ValueError, RecursionError):
        raise _bad() from None
    if not isinstance(data, dict) or not isinstance(data.get("id"), str) or not _ID.fullmatch(data["id"]):
        raise _bad()
    if data.get("kind") == "discard" and set(data) == {"id", "kind"}:
        return data
    kind = data.get("kind")
    if not isinstance(kind, str) or kind not in _NOUNS or set(data) != {"id", "kind", "items"}:
        raise _bad()
    items = data["items"]
    is_answer = kind == "answer"
    if not isinstance(items, list) or not 1 <= len(items) <= MAX_ITEMS:
        raise _bad(f"A list has 1 to {MAX_ITEMS} {_NOUNS[kind]}s.")
    faults = [fault for place, item in enumerate(items) if (fault := (_answer_fault if is_answer else _item_fault)(place, item))]
    if not faults:
        seen = set()
        for place, item in enumerate(items):
            key = (item["project"], item["id"]) if is_answer else (item["agent"].partition("/")[0], item["task"])
            if key in seen:
                faults.append(_fault(place, "duplicate", f"{key[1]} is in the list twice."))
            seen.add(key)
    if faults:
        raise _bad(items=faults)
    text = "answer" if is_answer else "reason"
    return {**data, "items": [{**item, text: item[text].strip()} for item in items]}


def _answer_fault(place, item):
    problem = asks.item_problem(item)
    return problem and _fault(place, *problem)


def _item_fault(place, item):
    if (
        not isinstance(item, dict) or set(item) != {"agent", "task", "since", "reason"}
        or not all(isinstance(value, str) for value in item.values())
        or not item["agent"] or not _TASK.fullmatch(item["task"]) or not _TIME.fullmatch(item["since"])
    ):
        return _fault(place, "bad_item", "This task is not valid.")
    reason = item["reason"]
    # Before the trimming, which would drop some of these characters without a word.
    if any(character != "\n" and category(character) in REFUSED for character in reason):
        return _fault(place, "bad_reason", "The reason has a character that cannot be shown.")
    if not 1 <= len(reason.strip()) <= MAX_REASON_CHARS:
        return _fault(place, "bad_reason", f"The reason must have 1 to {MAX_REASON_CHARS} characters.")
    return None


# --- the store, read only --------------------------------------------------------------------------

def blocked_reason(notes, since):
    """The notes from the block on, without the first head. The rule of confirm.py: page and terminal agree."""
    for head in _NOTE_HEAD.finditer(notes or ""):
        if head[1] >= since:
            return _short(notes[head.end():], WHY_LIMIT)
    return ""


def _short(text, limit):
    return text if len(text) <= limit else text[:limit - 3] + "..."


class StoreUnreadable(Exception):
    """Nothing can be said about the tasks of this store now."""


def _read_tasks(path, tasks):
    """What the store says now about these tasks, all from one moment."""
    from feed import StoreProblem, _store  # The server loads the feed only after its private folder is set.

    for attempt in range(STORE_TRIES):
        try:
            with _store(path) as (db, _version):
                db.text_factory = lambda raw: raw.decode("utf-8", "replace")
                return {task: _read_task(db, task) for task in tasks}
        except (OSError, sqlite3.Error, StoreProblem) as error:
            if not isinstance(error, sqlite3.OperationalError) or attempt == STORE_TRIES - 1:
                raise StoreUnreadable from None
            sleep(STORE_PAUSE)


def _read_task(db, task):
    row = db.execute(
        "SELECT title, status, assignee, notes, COALESCE(NULLIF(status_since, ''), updated_at) AS since"
        " FROM task WHERE id = ?", (int(task[1:]),),
    ).fetchone()
    if row is None:
        return None
    block = db.execute(
        "SELECT rowid AS mark, at FROM event WHERE kind = 'status' AND ref = ? AND json_valid(detail)"
        " AND json_extract(detail, '$.to') = 'blocked' ORDER BY rowid DESC LIMIT 1", (task,),
    ).fetchone()
    return {**dict(row), "mark": block["mark"] if block else None, "blocked_at": block["at"] if block else ""}


def _state_fault(place, item, record, now):
    task = item["task"]
    if now is None:
        return _fault(place, "no_such_task", f"There is no task {task} any more.")
    if (now["assignee"] or "").removeprefix("default.") != record["_address"]:
        return _fault(place, "other_assignee", f"{task} is not assigned to this agent.")
    if now["status"] != "blocked":
        return _fault(place, "not_blocked", f"{task} is no longer blocked.")
    if now["since"] != item["since"]:
        return _fault(place, "blocked_again", f"{task} was blocked again since you looked.")
    if now["mark"] is None:
        return _fault(place, "store_not_supported", f"The store has no record of when {task} was blocked.")
    return None


# --- the files -------------------------------------------------------------------------------------

def _read_plan(folder, list_id, ending):
    """A list as its file has it, or None. Only a file of the agreed form counts, whoever wrote it."""
    try:
        fd = os.open(f"{list_id}.{ending}", os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=folder)
    except OSError:
        return None
    try:  # os.fdopen refuses a directory and leaves it open, so the check comes first.
        info = os.fstat(fd)
        if (not stat.S_ISREG(info.st_mode) or info.st_nlink != 1 or info.st_uid != os.getuid()
                or stat.S_IMODE(info.st_mode) != 0o600):
            return None
        with os.fdopen(fd, "rb", closefd=False) as source:
            content = source.read(MAX_FILE_BYTES + 1)
    finally:
        os.close(fd)
    if len(content) > MAX_FILE_BYTES:
        return None
    try:
        plan = json.loads(content.decode("utf-8"), object_pairs_hook=_unique)
        json.dumps(plan, ensure_ascii=False).encode("utf-8")  # What cannot be written back is of no use.
        return _checked_plan(plan, list_id, is_result=ending == "result.json")
    except (ValueError, TypeError, KeyError, RecursionError):
        return None


def _checked_plan(plan, list_id, is_result):
    keys = _LIST_KEYS | _RESULT_KEYS if is_result else _LIST_KEYS
    if not isinstance(plan, dict) or not _LIST_KEYS <= set(plan) <= keys:
        raise ValueError
    created, expires = _moment(plan["created"]), _moment(plan["expires"])
    if (plan["v"] != 1 or plan["id"] != list_id or plan["kind"] not in _NOUNS
            or not re.fullmatch(r"[0-9]{4}", plan["check"])
            or not timedelta(0) <= expires - created <= LIFE
            or (is_result and plan.get("state") not in LIST_STATES)):
        raise ValueError
    items = plan["items"]
    if not isinstance(items, list) or not 1 <= len(items) <= MAX_ITEMS:
        raise ValueError
    for place, item in enumerate(items):
        is_answer = plan["kind"] == "answer"
        texts, keys = (asks.ITEM_TEXTS, {"n", *asks.ITEM_TEXTS}) if is_answer else (_ITEM_TEXTS, _ITEM_KEYS)
        if (set(item) != (keys | _OUTCOME_KEYS if is_result else keys) or item["n"] != place
                or not all(isinstance(item[key], str) for key in texts)):
            raise ValueError
        if not is_answer and (type(item["mark"]) is not int or type(item["agent_running"]) is not bool):
            raise ValueError
        if is_result and (item["state"] not in ITEM_STATES or not isinstance(item["text"], str)
                          or not isinstance(item["at"], (str, type(None)))
                          or type(item["code"]) not in (int, type(None))):
            raise ValueError
    return plan if is_result else {**plan, "items": [{**item, **_WAITING} for item in items]}


def _write(folder, name, content):
    """The file appears whole or not at all."""
    pending = f".{name}.tmp"
    _remove(folder, pending)  # Of a server that died here: names are used once.
    fd = os.open(pending, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600, dir_fd=folder)
    try:
        with os.fdopen(fd, "wb") as target:
            os.fchmod(target.fileno(), 0o600)
            target.write(json.dumps(content, ensure_ascii=False).encode("utf-8"))
            target.flush()
            os.fsync(target.fileno())
        os.rename(pending, name, src_dir_fd=folder, dst_dir_fd=folder)
    except BaseException:
        _remove(folder, pending)
        raise


def _remove(folder, name):
    try:
        os.unlink(name, dir_fd=folder)
    except FileNotFoundError:
        pass


def _move(folder, list_id, before, after):
    try:
        os.rename(f"{list_id}.{before}", f"{list_id}.{after}", src_dir_fd=folder, dst_dir_fd=folder)
    except FileNotFoundError:
        return False
    return True


def _list_ids(folder):
    ids = set()
    for name in os.listdir(folder):
        list_id, _, ending = name.partition(".")
        if ending in ENDINGS and _ID.fullmatch(list_id):
            ids.add(list_id)
    return ids


def _end(folder, plan, state, text, item_state="not_run"):
    """The last word on a list that no terminal can run any more."""
    at = _stamp(_now())
    items = [{**item, "state": item_state, "code": None, "text": text, "at": at}
             if item["state"] == "waiting" else item for item in plan["items"]]
    ended = {**plan, "state": state, "items": items}
    _write(folder, f'{plan["id"]}.result.json', ended)
    _prune(folder)
    return ended


def _prune(folder):
    results = []
    for list_id in _list_ids(folder):
        name = f"{list_id}.result.json"
        try:
            results.append((os.stat(name, dir_fd=folder, follow_symlinks=False).st_mtime, name))
        except FileNotFoundError:
            continue
    oldest = time() - KEEP_SECONDS
    for place, (written, name) in enumerate(sorted(results, reverse=True)):
        if place >= KEEP_RESULTS or written < oldest:
            _remove(folder, name)


def _is_gone(plan):
    """Whether the terminal that took this list has ended. What cannot be seen counts as still there."""
    pid, started = plan.get("pid"), plan.get("pid_start")
    if type(pid) is not int or pid <= 0 or not isinstance(started, str) or not started:
        return True  # Nothing names a terminal, so nothing can ever end this list but this.
    try:
        answer = subprocess.run(
            [PS, "-o", "lstart=", "-p", str(pid)], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL, timeout=PS_SECONDS, env={"LC_ALL": "C", "TZ": "UTC"},
        )
    except (OSError, subprocess.SubprocessError):
        return False
    return answer.stdout.decode("utf-8", "replace").split() != started.split()


def _public(plan):
    return {
        **{key: plan[key] for key in ("id", "kind", "check", "state", "created", "expires")},
        "items": [{key: item[key] for key in _PUBLIC_ITEMS[plan["kind"]]} for item in plan["items"]],
    }


def _request_of(plan):
    """What the page asked for, to tell the same request from another one with its id."""
    return [plan["kind"], *([item[key] for key in _REQUEST_KEYS[plan["kind"]]] for item in plan["items"])]


# --- the lists -------------------------------------------------------------------------------------

def confirm_command(teamctl, data_dir, library, words=("confirm",)):
    """What to type in a new terminal window to confirm a list of this server. Only from how the
    server was started. bin/teamctl loads the installed library unless WOLFMUX_HOME names another.
    None when a path has characters that cannot be shown: nobody should paste what they cannot see."""
    return map_cli_command(teamctl, data_dir, library, ("map", *words))


def _locked():
    return CommandRefused(503, "locked", "Another map is using the lists. Try again.")


class MapCommands:
    """Prepare, discard and show lists. One lock for all: nothing here is frequent."""

    def __init__(self, feed):
        self._feed = feed
        self._lock = Lock()
        self._started = deque(maxlen=max(count for count, _ in RATES))
        self._used = {}  # Every id of this server and its request: a file does not stay for ever.
        self._open = None  # The list that was waiting or taken when last seen.

    def request(self, body: dict) -> dict:
        """The answer to a checked request, or CommandRefused."""
        with self._turn() as deadline:
            try:
                folder = self._folder(body["kind"] != "discard", deadline)
                try:
                    if body["kind"] == "discard":
                        return {**self._confirm(), "list": _public(self._discard(folder, body["id"]))}
                    return {**self._confirm(), "list": _public(self._prepare(folder, body))}
                finally:
                    if folder is not None:
                        os.close(folder)
            except OSError:
                raise CommandRefused(503, "store", "The list could not be saved.") from None

    def lists(self) -> dict:
        """The list that waits or runs, and the newest results, or CommandRefused."""
        with self._turn() as deadline:
            folder = self._folder(False, deadline)
            if folder is None:
                return {**self._confirm(), "waiting": None, "recent": []}
            try:
                waiting, ended = self._look(folder)
            finally:
                os.close(folder)
        return {**self._confirm(), "waiting": waiting and _public(waiting), "recent": [_public(plan) for plan in ended]}

    def _confirm(self):
        library = Path(__file__).resolve().parent.parent
        return {"confirm_command": confirm_command(self._feed.teamctl, self._feed.data_dir, library)}

    @contextmanager
    def _turn(self):
        """This server's lock, for a limited time. Gives the moment when waiting for the other's ends."""
        deadline = monotonic() + LOCK_SECONDS
        if not self._lock.acquire(timeout=LOCK_SECONDS):
            raise _locked()
        try:
            yield deadline
        finally:
            self._lock.release()

    def _folder(self, create, deadline):
        path = Path(self._feed.data_dir) / "map" / "commands"
        if create:
            path.parent.mkdir(mode=0o700, exist_ok=True)
            path.mkdir(mode=0o700, exist_ok=True)
        try:
            folder = os.open(path, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        except FileNotFoundError:
            return None
        try:
            info = os.fstat(folder)
            if info.st_uid != os.getuid() or stat.S_IMODE(info.st_mode) != 0o700:
                raise PermissionError("unsafe folder of lists")
            # The Mac trial app and a map in the browser share these files. One at a time looks and
            # writes, or both could find no waiting list and each save one. Closing the folder ends it.
            # The other server can be suspended while it holds the lock, so the wait has an end.
            while True:
                try:
                    fcntl.flock(folder, fcntl.LOCK_EX | fcntl.LOCK_NB)
                    break
                except BlockingIOError:
                    if monotonic() >= deadline:
                        raise _locked() from None
                    sleep(LOCK_PAUSE)
        except BaseException:
            os.close(folder)
            raise
        return folder

    def _prepare(self, folder, body):
        asked = _request_of(body)
        known = self._known(folder, body["id"], asked)
        if known is not None:
            return known
        waiting, _ended = self._look(folder)
        if waiting is not None:
            count = len(waiting["items"])
            raise CommandRefused(
                409, "busy", f'Another list is waiting: {waiting["check"]}, '
                f'{count} {_NOUNS[waiting["kind"]]}{"s" * (count != 1)}.',
                list=_public(waiting))
        self._count_start()
        items = (self._resolve_answers if body["kind"] == "answer" else self._resolve)(body["items"])
        created = _now()
        plan = {"v": 1, "id": body["id"], "kind": body["kind"], "check": f"{secrets.randbelow(10000):04d}",
                "created": _stamp(created), "expires": _stamp(created + LIFE), "items": items}
        _write(folder, f'{plan["id"]}.json', plan)
        shown = {**plan, "state": "waiting", "items": [{**item, **_WAITING} for item in items]}
        self._used[plan["id"]] = asked
        self._open = shown
        return shown

    def _known(self, folder, list_id, asked):
        """The list that this id already has, or None. After a restart only its file can tell."""
        found = self._current(folder, list_id)
        used = self._used.get(list_id) or (_request_of(found) if found else None)
        if used is None:
            if list_id in _list_ids(folder):  # Its file has not the agreed form, and a name is used once.
                raise CommandRefused(409, "id_reused", "This id was used for another list.")
            return None
        if used != asked:
            raise CommandRefused(409, "id_reused", "This id was used for another list.")
        if found is None:
            raise CommandRefused(409, "id_reused", "This list was prepared before and is gone.")
        return found

    def _discard(self, folder, list_id):
        found = self._current(folder, list_id) if folder is not None else None
        if found is None:
            raise CommandRefused(404, "not_found", "There is no such list.")
        if found["state"] == "waiting":
            if _move(folder, list_id, "json", "dropped"):
                found = self._drop(folder, found, "discarded")
            else:
                found = self._current(folder, list_id) or found
        if found["state"] != "discarded":
            raise CommandRefused(409, "taken", "A terminal has already taken this list, or it has ended.")
        return found

    def _look(self, folder):
        """(the list that waits or runs, the ended ones, newest first). Ends what can only end here."""
        plans = [plan for list_id in _list_ids(folder) if (plan := self._current(folder, list_id))]
        before = self._open
        if before is not None and all(plan["id"] != before["id"] for plan in plans):
            # The files move only forward and are read in that order, so this one is really gone.
            found = self._current(folder, before["id"]) or _end(
                folder, before, "unknown", "Not known what became of this list.", "unknown")
            plans.append(found)
        plans.sort(key=lambda plan: (plan["created"], plan["id"]), reverse=True)
        active = [plan for plan in plans if plan["state"] in ("waiting", "taken")]
        self._open = active[-1] if active else None
        return self._open, [plan for plan in plans if plan not in active][:KEEP_RESULTS]

    def _current(self, folder, list_id):
        """One list as it stands now, or None. The order of reading is the order in which files appear."""
        plan = _read_plan(folder, list_id, "json")
        if plan is not None:
            if _now() < _moment(plan["expires"]):
                return {**plan, "state": "waiting"}
            if _move(folder, list_id, "json", "dropped"):
                return self._drop(folder, plan, "expired")
        taken, dropped = _read_plan(folder, list_id, "taken"), _read_plan(folder, list_id, "dropped")
        result = _read_plan(folder, list_id, "result.json")
        if result is not None:
            if result["state"] != "taken" or not _is_gone(result):
                return result
            # Its last result may have come between the reading and the end of the process.
            result = _read_plan(folder, list_id, "result.json") or result
            if result["state"] != "taken":
                return result
            ended = _end(folder, result, "unknown", "Not run. The terminal ended before it.")
            _remove(folder, f"{list_id}.taken")
            return ended
        if taken is not None:
            if _now() < _moment(taken["expires"]):
                return {**taken, "state": "taken"}
            # The word is asked only after the first result is written, so nothing of it ran.
            ended = _end(folder, taken, "unknown", "Not run. The terminal ended before it.")
            _remove(folder, f"{list_id}.taken")
            return ended
        if dropped is not None:  # A server ended between the two steps of _drop.
            is_over = _now() >= _moment(dropped["expires"])
            return self._drop(folder, dropped, "expired" if is_over else "discarded")
        return None

    @staticmethod
    def _drop(folder, plan, state):
        text = "Not run. The list was discarded." if state == "discarded" else (
            "Not run. The list was not confirmed within 10 minutes.")
        ended = _end(folder, plan, state, text)
        _remove(folder, f'{plan["id"]}.dropped')
        return ended

    def _count_start(self):
        now = monotonic()
        for count, seconds in RATES:
            if len(self._started) >= count and now - self._started[-count] < seconds:
                raise CommandRefused(429, "rate", "Too many lists. Wait a moment.")
        self._started.append(now)

    def _resolve(self, asked):
        """The items of the file, every one checked against its store. One at fault refuses them all."""
        records = self._feed.agent_records()
        running = {(entry["agent"], entry["task"]): entry["agent_running"]
                   for entry in self._feed.snapshot().get("blocked", ())}
        faults, wanted, roots = [], {}, {}
        for place, item in enumerate(asked):
            record = records.get(item["agent"])
            if record is None:
                faults.append(_fault(place, "other_assignee", "This agent is not on the map any more."))
                continue
            store = record["_store"]
            root = project_root(store.parent, record["_team"])
            named = (asks.PROJECT.fullmatch(record["_project"])
                     and all(_NAME.fullmatch(name) for name in (record["_team"], record["role"])))
            if root is None or not named or not native_store_allowed(store.parent):
                faults.append(_fault(place, "store_not_supported", "Tasks of this project cannot be unblocked here."))
                continue
            roots[place] = str(root)
            wanted.setdefault(store, set()).add(item["task"])
        try:
            found = {store: _read_tasks(store, sorted(tasks)) for store, tasks in wanted.items()}
        except StoreUnreadable:
            raise CommandRefused(503, "store", "The store could not be read. Nothing was saved.") from None
        items = []
        for place, root in roots.items():
            item = asked[place]
            record = records[item["agent"]]
            now = found[record["_store"]][item["task"]]
            fault = _state_fault(place, item, record, now)
            if fault:
                faults.append(fault)
                continue
            items.append({
                "n": place, "agent": item["agent"], "root": root, "project": record["_project"],
                "team": record["_team"], "role": record["role"], "task": item["task"], "mark": now["mark"],
                "reason": item["reason"], "title": _short(now["title"] or "", TITLE_LIMIT),
                "why": blocked_reason(now["notes"], now["blocked_at"]), "since": now["since"],
                "agent_running": running.get((item["agent"], item["task"])) is True,
            })
        if faults:
            raise CommandRefused(409, "state", "The list does not fit the tasks any more.",
                                 items=sorted(faults, key=lambda fault: fault["n"]))
        return items

    def _resolve_answers(self, asked):
        """The same for answers: every question must still be open and be the one that was shown."""
        stores = asks.stores(self._feed)
        wanted = {}
        for item in asked:
            if item["project"] in stores:
                wanted.setdefault(item["project"], []).append(item["id"])
        try:
            found = {project: asks.read_asks(stores[project][0], ids) for project, ids in wanted.items()}
        except asks.Unreadable:
            raise CommandRefused(503, "store", "The store could not be read. Nothing was saved.") from None
        faults, items = [], []
        for place, item in enumerate(asked):
            project = item["project"]
            now = found.get(project, {}).get(item["id"])
            problem = asks.problem(project, item, now)
            root = None if problem else project_root(stores[project][0].parent, stores[project][1])
            if not problem and (root is None or not native_store_allowed(stores[project][0].parent)):
                problem = "store_not_supported", "Questions of this project cannot be answered here."
            if not problem:
                problem = asks.asker_problem(stores[project][0].parent, now["asker"])
            if problem:
                faults.append(_fault(place, *problem))
                continue
            items.append({
                "n": place, "project": project, "root": str(root), "id": item["id"], "asker": now["asker"],
                "tier": now["tier"], "subject": now["subject"], "task": now["task"], "asked_at": now["at"],
                "digest": item["digest"], "answer": item["answer"],
            })
        if faults:
            raise CommandRefused(409, "state", "The list does not fit the questions any more.", items=faults)
        return items

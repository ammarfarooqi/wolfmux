"""The terminal side of a list prepared on the map: `teamctl map confirm` (lib/map-confirm.sh).

The shell proves that a person is there and asks for the word. This helper takes the list file,
reads the store again, shows what will run, runs it, and writes the result file. The list is only a
request from the page: nothing in it is trusted, and nothing in it is a proof.

    confirm.py take <data> <id> <pid>        take the list; prints the number to run, then the plan
    confirm.py show <columns> <rows>         plan on stdin; prints the text to confirm
    confirm.py run <data> <teamctl>          plan on stdin; runs it, one command after another
    confirm.py end <data> <state>            plan on stdin; closes it, nothing runs
"""

from datetime import datetime, timedelta, timezone
import hashlib
import json
import os
from pathlib import Path
import re
import signal
import sqlite3
import stat
import subprocess
import sys
import tempfile
import time
import unicodedata

import asks
from feed import StoreProblem, _store
from send import native_store_allowed

PS = "/bin/ps"
LIST_LIMIT = 256 * 1024
MAX_ITEMS = 20
REASON_LIMIT = 1000
LIFE = timedelta(minutes=10)
CLOCK_SLACK = timedelta(seconds=5)
ITEM_SECONDS = 20
KEEP_RESULTS = 20
KEEP_SECONDS = 24 * 3600
STORE_TRIES = 5

EXIT_LOST = 3
EXIT_REFUSED = 4
EXIT_BROKEN = 70
EXIT_STOPPED = 130

LIST_KEYS = {"v", "id", "kind", "check", "created", "expires", "items"}
ITEM_KEYS = {
    "n", "agent", "root", "project", "team", "role", "task", "mark", "reason",
    "title", "why", "since", "agent_running",
}
ANSWER_KEYS = {"n", *asks.ITEM_TEXTS}
# The name goes to teamctl as an argument: never one that reads as an option.
ASKER = re.compile(r"[A-Za-z0-9_][A-Za-z0-9._-]{0,128}")
NOUNS = {"unblock": "task", "answer": "question"}
PROMPT_ROWS = 5  # What the question for the word needs below the list.
LIST_ID = re.compile(r"[A-Za-z0-9_-]{22,64}")
NAME = re.compile(r"[A-Za-z0-9._-]{1,64}")
TASK = re.compile(r"t[1-9][0-9]{0,14}")
NOTE_HEAD = re.compile(r"^\S+ (\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ): ", re.MULTILINE)

# What an agent's session or an outer teamctl call left in the environment must not reach the command.
DROPPED_ENV = (
    "TEAM_ROLE", "BEADS_ACTOR", "WOLFMUX_IDENTITY", "WOLFMUX_TEAM", "WOLFMUX_TEAM_ARG",
    "WOLFMUX_PROJECT_ARG", "WOLFMUX_PROJECT_NAME", "TMUX", "TMUX_PANE",
)


class Refused(Exception):
    """The list cannot be used. The text is shown to the person."""


# --- text ---------------------------------------------------------------------------------------

def clean(text, *, newlines=False):
    """Make every character that could move, hide or reorder text visible."""
    out = []
    for char in text:
        hidden = unicodedata.category(char) in ("Cc", "Cf", "Cs", "Co", "Cn", "Zl", "Zp") or asks.UNSEEN.match(char)
        if hidden and not (newlines and char == "\n"):
            out.append(f"\\u{{{ord(char):x}}}")
        else:
            out.append(char)
    return "".join(out)


def _cells(char):
    """Never less than a terminal may draw: counting too much only starts a new line earlier."""
    return 2 if unicodedata.east_asian_width(char) in "WFA" else 1


def wrapped(first, text, columns):
    """`first` and then `text`, every further line behind a bar. The terminal never wraps by itself,
    so text from an agent cannot start a line that looks like one of ours."""
    gutter = "      | "
    lines, line, width = [], first, sum(map(_cells, first))
    for char in text:
        if char == "\n":
            lines.append(line)
            line, width = gutter, len(gutter)
            continue
        if width + _cells(char) > columns:
            lines.append(line)
            line, width = gutter, len(gutter)
        line += char
        width += _cells(char)
    return "\n".join([*lines, line])


def blocked_reason(notes, since):
    """The notes from the block on, without the first "<actor> <time>: " head. Later notes stay in
    view: a line that only looks like a head must not hide the text before it."""
    for head in NOTE_HEAD.finditer(notes):
        if head[1] >= since:
            return notes[head.end():]
    return ""


def clock_text(stamp):
    try:
        moment = parse_time(stamp).astimezone()
    except ValueError:
        return clean(stamp)
    today = datetime.now().astimezone().date()
    return moment.strftime("%H:%M" if moment.date() == today else "%Y-%m-%d %H:%M")


def parse_time(text):
    return datetime.strptime(text, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc)


def now_iso():
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


# --- the list file ------------------------------------------------------------------------------

def open_folder(data):
    fd = os.open(Path(data) / "map" / "commands", os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        info = os.fstat(fd)
        if info.st_uid != os.getuid() or stat.S_IMODE(info.st_mode) & 0o077:
            raise Refused("the folder of the lists is not private to you")
    except BaseException:
        os.close(fd)
        raise
    return fd


def exists(folder, name):
    try:
        os.stat(name, dir_fd=folder, follow_symlinks=False)
    except FileNotFoundError:
        return False
    return True


def is_directory(folder, name):
    try:
        return stat.S_ISDIR(os.stat(name, dir_fd=folder, follow_symlinks=False).st_mode)
    except FileNotFoundError:
        return False


def take_file(folder, list_id):
    """Rename the list to <id>.taken and return its bytes; None when another terminal was first."""
    if any(exists(folder, f"{list_id}.{end}") for end in ("taken", "result.json", "dropped")):
        return None
    taken = f"{list_id}.taken"
    try:
        os.rename(f"{list_id}.json", taken, src_dir_fd=folder, dst_dir_fd=folder)
    except FileNotFoundError:
        return None
    return read_file(folder, taken)


def read_file(folder, name):
    try:
        fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=folder)
    except OSError as error:
        raise Refused("it is not a plain file") from error
    try:  # os.fdopen refuses a directory and leaves it open, so the check comes first.
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1:
            raise Refused("it is not a plain file")
        if info.st_uid != os.getuid() or stat.S_IMODE(info.st_mode) != 0o600:
            raise Refused("it is not private to you")
        with os.fdopen(fd, "rb", closefd=False) as source:
            content = source.read(LIST_LIMIT + 1)
    finally:
        os.close(fd)
    if len(content) > LIST_LIMIT:
        raise Refused("it is too large")
    return content


def _unique(pairs):
    result = dict(pairs)
    if len(result) != len(pairs):
        raise ValueError("a key twice")
    return result


def _need(condition, what):
    if not condition:
        raise Refused(what)


def _whole(value):
    return isinstance(value, int) and not isinstance(value, bool)


def parse_list(content, list_id):
    try:
        plan = json.loads(content.decode("utf-8"), object_pairs_hook=_unique)
    except (ValueError, RecursionError) as error:
        raise Refused("it is not valid") from error
    _need(isinstance(plan, dict) and set(plan) == LIST_KEYS, "it has other fields than a list has")
    _need(_whole(plan["v"]) and plan["v"] == 1 and plan["kind"] in ("unblock", "answer"), "it is of an unknown kind")
    _need(plan["id"] == list_id, "its id is not the name of its file")
    _need(isinstance(plan["check"], str) and re.fullmatch(r"[0-9]{4}", plan["check"]), "its check number is not valid")
    try:
        created, expires = parse_time(plan["created"]), parse_time(plan["expires"])
    except (TypeError, ValueError) as error:
        raise Refused("its times are not valid") from error
    _need(timedelta(0) <= expires - created <= LIFE and created <= datetime.now(timezone.utc) + CLOCK_SLACK,
          "its times are not valid")
    items = plan["items"]
    _need(isinstance(items, list) and 1 <= len(items) <= MAX_ITEMS, f"it must have 1 to {MAX_ITEMS} {NOUNS[plan['kind']]}s")
    parse, name = (_parse_answer, "id") if plan["kind"] == "answer" else (_parse_item, "task")
    checked = [parse(item, place) for place, item in enumerate(items)]
    _need(len({(item["root"], item[name]) for item in checked}) == len(checked),
          f"it names a {NOUNS[plan['kind']]} twice")
    return {**plan, "items": checked}


def _parse_item(item, place):
    where = f"task {place + 1} of the list is not valid"
    _need(isinstance(item, dict) and set(item) == ITEM_KEYS, where)
    _need(_whole(item["n"]) and item["n"] == place, where)
    _need(_whole(item["mark"]) and 1 <= item["mark"] < 10 ** 18, where)
    _need(isinstance(item["agent_running"], bool), where)
    _need(all(isinstance(item[key], str) for key in ITEM_KEYS - {"n", "mark", "agent_running"}), where)
    _need(asks.PROJECT.fullmatch(item["project"]) and all(NAME.fullmatch(item[key]) for key in ("team", "role")), where)
    _need(TASK.fullmatch(item["task"]), where)
    _need(not any(unicodedata.category(char) in ("Cc", "Cs") for char in item["root"]), where)
    _need(item["agent"] == f'{item["project"]}/{item["team"]}/{item["role"]}', where)
    reason = item["reason"].strip()
    _need(1 <= len(reason) <= REASON_LIMIT, f"the reason of task {place + 1} is empty or too long")
    _need(all(char == "\n" or unicodedata.category(char) not in ("Cc", "Cf", "Cs", "Co") for char in reason),
          f"the reason of task {place + 1} has characters that cannot be shown")
    return {**item, "reason": reason, "state": "waiting", "code": None, "text": "", "at": None}


def _parse_answer(item, place):
    where = f"question {place + 1} of the list is not valid"
    _need(isinstance(item, dict) and set(item) == ANSWER_KEYS, where)
    _need(_whole(item["n"]) and item["n"] == place, where)
    _need(all(isinstance(item[key], str) for key in asks.ITEM_TEXTS), where)
    _need(asks.PROJECT.fullmatch(item["project"]) and asks.ID.fullmatch(item["id"]) and ASKER.fullmatch(item["asker"])
          and asks.DIGEST.fullmatch(item["digest"]), where)
    _need(not any(unicodedata.category(char) in ("Cc", "Cs") for char in item["root"]), where)
    _need(asks.answer_problem(item["answer"]) is None, f"the answer to question {place + 1} is not valid")
    return {**item, "answer": item["answer"].strip(), "state": "waiting", "code": None, "text": "", "at": None}


def expired(plan):
    return datetime.now(timezone.utc) >= parse_time(plan["expires"])


# --- the project and its store ------------------------------------------------------------------

def project_key(root):
    """The same rule as project_key in lib/common.sh."""
    base = re.sub(rb"[^A-Za-z0-9_-]", b"-", os.path.basename(root).encode())
    base = re.sub(rb"-$", b"", re.sub(rb"^-", b"", re.sub(rb"--*", b"-", base))).decode()
    return f'{base or "project"}-{hashlib.sha256(root.encode()).hexdigest()[:6]}'


def known_project(data, item):
    """The state folder of the item's project, when this data folder knows that project."""
    root = item["root"]
    if not os.path.isabs(root) or "\0" in root or item["project"] != project_key(root) or not os.path.isdir(root):
        return None
    state = Path(data).absolute() / "state" / item["project"]
    for meta in (state / "meta.json", *sorted(state.glob("teams/*/meta.json"))):
        try:
            record = json.loads(meta.read_text("utf-8"))
        except (OSError, ValueError):
            continue
        if isinstance(record, dict) and record.get("root") == root:
            return state
    return None


def read_task(data, item):
    """What the store says now: title, status, assignee, notes, mark and since. None: no such task."""
    state = known_project(data, item)
    if state is None:
        raise StoreProblem("Project unknown")
    try:
        kind = (state / "store").read_text("utf-8").strip()
    except OSError:
        kind = ""
    if kind == "beads":
        raise StoreProblem("Beads")
    number = int(item["task"][1:])
    for attempt in range(STORE_TRIES):
        try:
            with _store(state / "store.db") as (db, _):
                db.text_factory = lambda raw: raw.decode("utf-8", "replace")
                task = db.execute("SELECT title, status, assignee, notes FROM task WHERE id = ?", (number,)).fetchone()
                block = db.execute(
                    "SELECT rowid AS mark, at FROM event WHERE kind = 'status' AND ref = ? AND json_valid(detail)"
                    " AND json_extract(detail, '$.to') = 'blocked' ORDER BY rowid DESC LIMIT 1", (item["task"],),
                ).fetchone()
            break
        except sqlite3.OperationalError:
            if attempt == STORE_TRIES - 1:
                raise
            time.sleep(0.2)
    if task is None:
        return None
    return {**dict(task), "mark": block["mark"] if block else None, "since": block["at"] if block else ""}


def item_problem(data, item):
    """(the task as stored or None, the outcome that stops this item or None)."""
    try:
        task = read_task(data, item)
    except (OSError, sqlite3.Error, StoreProblem) as error:
        if str(error) == "Beads":
            return None, ("failed", 1, "This project keeps its tasks in Beads. Ask the lead to unblock it.")
        return None, ("failed", 1, "The store of this project could not be read. Nothing was changed.")
    if task is None:
        return None, ("failed", 1, "There is no such task. Nothing was changed.")
    address = item["role"] if item["team"] == "default" else f'{item["team"]}.{item["role"]}'
    if task["status"] != "blocked":
        return task, ("skipped", 64, "No longer blocked. Nothing was changed.")
    if task["assignee"].removeprefix("default.") != address:
        return task, ("skipped", 64, "Assigned to somebody else now. Nothing was changed.")
    if task["mark"] != item["mark"]:
        return task, ("skipped", 65, "Blocked again since you looked. Nothing was changed.")
    return task, None


def answer_problem(data, item, shown=False):
    """The same for a question: (as stored now or None, the outcome that stops this item or None)."""
    state = known_project(data, item)
    if state is not None and not native_store_allowed(state):
        return None, ("skipped", 64, "Questions of this project cannot be answered here. Nothing was sent.")
    try:
        now = asks.read_asks(state / "store.db", [item["id"]], shown)[item["id"]] if state else None
    except asks.Unreadable:
        return None, ("failed", 1, "The store of this project could not be read. Nothing was sent.")
    problem = asks.problem(item["project"], item, now)
    if problem is None and now["asker"] != item["asker"]:
        problem = "changed", f'{item["id"]} is not the question that you saw.'
    if problem is None:
        problem = asks.asker_problem(state, now["asker"])
    if problem is None:
        return now, None
    return now, ("skipped", 65 if problem[0] == "changed" else 64, f"{problem[1]} Nothing was sent.")


def problem_of(kind, data, item):
    return (answer_problem if kind == "answer" else item_problem)(data, item)


def label(item):
    """How the terminal names an item. Every part has been checked to be a plain name."""
    if "id" in item:
        return f'{item["n"] + 1:2}. {item["project"]}    {item["id"]}  from {item["asker"]}'
    return f'{item["n"] + 1:2}. {item["project"]} / {item["team"]} / {item["role"]}    {item["task"]}'


def with_outcome(item, state, code, text):
    return {**item, "state": state, "code": code, "text": text, "at": now_iso()}


# --- the result file ----------------------------------------------------------------------------

def write_result(folder, plan):
    """<id>.result.json, whole or not at all. "_" keys are for the terminal only."""
    public = {key: value for key, value in plan.items() if not key.startswith("_")}
    public["items"] = [
        {key: value for key, value in item.items() if not key.startswith("_")} for item in plan["items"]
    ]
    pending = f'.{plan["id"]}.{os.getpid()}.tmp'
    fd = os.open(pending, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600, dir_fd=folder)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as target:
            json.dump(public, target)
            target.flush()
            os.fsync(target.fileno())
        os.rename(pending, f'{plan["id"]}.result.json', src_dir_fd=folder, dst_dir_fd=folder)
    except BaseException:
        remove(folder, pending)
        raise


def remove(folder, name):
    try:
        os.unlink(name, dir_fd=folder)
    except FileNotFoundError:
        pass


def finish(folder, plan, state):
    """The last result, then the taken file goes. Commands that did not start are not_run."""
    items = [with_outcome(item, "not_run", None, "Not run.") if item["state"] == "waiting" else item
             for item in plan["items"]]
    done = {**plan, "state": state, "items": items}
    write_result(folder, done)
    remove(folder, f'{plan["id"]}.taken')
    prune(folder)
    return done


def prune(folder):
    """Keep the newest 20 results, at most 24 hours."""
    results = []
    for name in os.listdir(folder):
        if name.endswith(".result.json") and LIST_ID.fullmatch(name[:-len(".result.json")]):
            results.append((os.stat(name, dir_fd=folder, follow_symlinks=False).st_mtime, name))
    results.sort(reverse=True)
    oldest = time.time() - KEEP_SECONDS
    for place, (written, name) in enumerate(results):
        if place >= KEEP_RESULTS or written < oldest:
            remove(folder, name)


# --- the four steps -----------------------------------------------------------------------------

def process_start(pid):
    answer = subprocess.run([PS, "-o", "lstart=", "-p", str(pid)], capture_output=True, text=True,
                            env={**os.environ, "LC_ALL": "C", "TZ": "UTC"}, check=True)
    return answer.stdout.strip()


def take(data, list_id, pid):
    folder = open_folder(data)
    try:
        content = take_file(folder, list_id)
        if content is None:
            return EXIT_LOST
        plan = parse_list(content, list_id)
    except Refused as refusal:
        # Nothing of such a file can be repeated in a result, so it only goes away.
        name = f"{list_id}.taken"
        try:
            if not is_directory(folder, name):  # A directory stays, and the refusal says enough.
                remove(folder, name)
        except OSError as error:
            raise Refused(f"{refusal}. Its file {name} could not be removed: {error.strerror}") from error
        raise
    plan = checked_now(folder, data, plan, pid)
    print(sum(item["state"] == "waiting" for item in plan["items"]))
    print(json.dumps(plan))
    return 0


def checked_now(folder, data, plan, pid):
    """The taken list with what the store says now, and its first result file."""
    plan = {**plan, "state": "taken", "pid": pid, "pid_start": process_start(pid)}
    if expired(plan):
        finish(folder, plan, "expired")
        raise Refused("it is older than 10 minutes. Prepare it again on the map")
    if not all(known_project(data, item) for item in plan["items"]):
        finish(folder, plan, "refused")
        raise Refused("it names a project that this Mac's Wolfmux does not know")
    plan = with_store(data, plan)
    write_result(folder, plan)
    return plan


def with_store(data, plan):
    """Every item with its task or question as stored now, and with the outcome that stops it, if any."""
    items = []
    for item in plan["items"]:
        task, problem = problem_of(plan["kind"], data, item)
        fresh = with_outcome(item, *problem) if problem else item
        items.append({**fresh, "_task": task})
    return {**plan, "items": items}


def _about(ask):
    """What the question is about, as (name, text): the card says it, or the subject when there is no card."""
    card = ask.get("card") or {}
    parts = [("to decide", card.get("action")), ("why", card.get("why"))] if card else [("subject", ask.get("subject"))]
    return [(name, clean(text)) for name, text in parts if isinstance(text, str) and text.strip()]


def _effect(ask, answer):
    """What the chosen option of the card does, or "" for an answer in own words."""
    options = (ask.get("card") or {}).get("options") or []
    return next((clean(option["effect"]) for option in options if option["label"] == answer), "")


def show_answers(plan, columns, rows):
    def put(first, text):
        lines.extend(wrapped(first, text, columns).split("\n"))

    lines, foot = [], []
    put("", f'From the map, check number {plan["check"]}. This will be sent as you:')
    head = len(lines)
    for item in plan["items"]:
        ask = item["_task"]
        put("", label(item) + (f"    tier: {clean(ask['tier'])}" if ask else ""))
        first = len(lines)
        if ask:
            about = f', about {clean(ask["task"])}' if ask["task"] else ""
            for name, text in _about(ask):
                put("    ", f'{name}: "{text}"')
            put("    ", f'asked {clock_text(ask["at"])}{about}: "{clean(ask["body"], newlines=True)}"')
        length = len(lines) - first
        if item["state"] == "waiting":
            put("    ", f'answer with: "{clean(item["answer"], newlines=True)}"')
            effect = _effect(ask, item["answer"]) if ask else ""
            if effect:
                put("    ", f'this means: "{effect}"')
            what = f'answer with: "{clean(item["answer"])}"'
        else:
            put("    ", f'will be skipped: {item["text"]}')
            what = "will be skipped"
        foot.append(cut(f"{label(item)}  ({length} lines)  {what}", columns))
    if len(lines) + PROMPT_ROWS + 1 > rows:
        # What scrolled away must not go unnoticed: every item once more, next to the word.
        sign = f"This list has {len(lines)} lines, more than this window shows."
        lines = [*lines[:head], *wrapped("", f"{sign} Read all of it.", columns).split("\n"), *lines[head:], "",
                 *wrapped("", f"{sign} Scroll up to read all of it. In short:", columns).split("\n"), *foot]
    put("", "Confirm only if you wrote these answers.")
    print("\n".join(lines))
    return 0


def cut(line, columns):
    """One line of the terminal, with a sign where it was cut."""
    return line if sum(map(_cells, line)) < columns else wrapped("", line, columns - 4).split("\n")[0] + "..."


def show(plan, columns, rows):
    if plan["kind"] == "answer":
        return show_answers(plan, columns, rows)
    lines = [f'From the map, check number {plan["check"]}. This will run as you:']
    for item in plan["items"]:
        task = item["_task"]
        head = f'{item["n"] + 1:2}. {item["project"]} / {item["team"]} / {item["role"]}    {item["task"]}  '
        lines.append(wrapped(head, f'"{clean(task["title"])}"' if task else "", columns))
        if item["state"] != "waiting":
            lines.append(wrapped("    ", f'will be skipped: {item["text"]}', columns))
            continue
        why = clean(blocked_reason(task["notes"], task["since"]), newlines=True)
        lines.append(wrapped("    ", f'blocked since {clock_text(task["since"])}: ' +
                             (f'"{why}"' if why.strip() else "no reason recorded"), columns))
        lines.append(wrapped("    ", f'unblock with: "{clean(item["reason"], newlines=True)}"', columns))
    lines.append("Confirm only if you ticked this list.")
    print("\n".join(lines))
    return 0


def run_unblock(teamctl, data, item):
    """Returns (state, code, text)."""
    code, problem = run_command(item, item["reason"], "task", [
        teamctl, "unblock", "--task", item["task"], "--if-mark", str(item["mark"]), "--why-file", "-", "--via", "map"])
    return problem or unblock_outcome(code)


def unblock_outcome(code):
    return {
        0: ("done", 0, f"Unblocked. {datetime.now().strftime('%H:%M')}, by you."),
        64: ("skipped", 64, "No longer blocked. Nothing was changed."),
        65: ("skipped", 65, "Blocked again since you looked. Nothing was changed."),
        77: ("failed", 77, "Refused: the command could not see that it was you. Nothing was changed."),
    }.get(code, ("failed", 1, "The store refused the change."))


def run_answer(teamctl, data, item):
    """The normal reply to a question. With --via map it is stored only if it answers it, and only while
    the question is, byte for byte, the one of the digest: the store compares when it writes."""
    now, problem = answer_problem(data, item, shown=True)
    if problem:
        return problem
    with tempfile.NamedTemporaryFile("w", encoding="ascii", prefix="wolfmux-map-question.") as shown:
        shown.write(now["shown"])
        shown.flush()
        outcome = send_answer(teamctl, item, {"WOLFMUX_MAP_QUESTION_FILE": shown.name})
    if outcome[1] == 65:
        _, problem = answer_problem(data, item)
        return problem if problem and problem[1] == 65 else outcome
    return outcome


def send_answer(teamctl, item, env):
    # A bare name is an agent of the first team. Without --team, a project with several teams asks which one.
    team = [] if "." in item["asker"] else ["--team", "default"]
    code, problem = run_command(item, item["answer"], "question", [
        teamctl, *team, "send", item["asker"], "Answer", "--re", item["id"], "--body-file", "-", "--via", "map"], env)
    return problem or answer_outcome(code)


def answer_outcome(code):
    return {
        0: ("done", 0, f"Answered. {datetime.now().strftime('%H:%M')}, by you."),
        64: ("failed", 64, "The asker cannot be reached any more. Nothing was sent."),
        65: ("skipped", 65, "Not open any more. Nothing was sent."),
        77: ("failed", 77, "Refused: the command could not see that it was you. Nothing was sent."),
    }.get(code, ("failed", 1, "The answer could not be sent."))


def run_command(item, text, noun, command, more_env=None):
    """One command in its own process, the text on its standard input. (exit code, what went wrong or None)."""
    env = {key: value for key, value in os.environ.items() if key not in DROPPED_ENV}
    # A file, not a pipe: a pipe would stay open while a process the command left behind holds it.
    with tempfile.TemporaryFile() as output:
        # Ctrl-C must not cut a command in the middle: it stops the list after this one.
        previous = signal.signal(signal.SIGINT, signal.SIG_IGN)
        try:
            process = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=output, stderr=output,
                                       env={**env, **(more_env or {}), "WOLFMUX_ROOT": item["root"]}, cwd=item["root"])
        finally:
            signal.signal(signal.SIGINT, previous)
        try:
            process.communicate(text.encode(), timeout=ITEM_SECONDS)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()
            return 124, ("unknown", 124, f"No answer after {ITEM_SECONDS} seconds. Look at the {noun}.")
        code = process.returncode
        if code not in (0, 64, 65) or (code == 64 and noun == "question"):
            output.seek(0)
            print("    " + clean(output.read(2000).decode("utf-8", "replace").strip()), file=sys.stderr)
    if code < 0:
        return code, ("unknown", None, f"The command was stopped. Look at the {noun}.")
    return code, None


def run(data, teamctl, plan, run_item=None):
    """`run_item`: another way to run one item than the commands of the terminal (touch_lists.py)."""
    kind = plan["kind"]
    run_item = run_item or (run_answer if kind == "answer" else run_unblock)
    stopped = []
    signal.signal(signal.SIGINT, lambda *_: stopped.append(True))
    folder = open_folder(data)
    if expired(plan):
        finish(folder, plan, "expired")
        raise Refused("it became older than 10 minutes. Nothing was run. Prepare it again on the map")
    for place, item in enumerate(plan["items"]):
        if stopped:
            break
        if item["state"] == "waiting":
            _, problem = problem_of(kind, data, item)
            if problem is None:
                plan = replaced(plan, place, with_outcome(item, "unknown", None, "Started, no result yet."))
                write_result(folder, plan)
                problem = run_item(teamctl, data, item)
                if problem[0] == "failed" and problem[1] == 1 and problem_of(kind, data, item)[1] is not None:
                    problem = ("unknown", None, f"The command ended with an error. Look at the {NOUNS[kind]}.")
            item = with_outcome(item, *problem)
            plan = replaced(plan, place, item)
            write_result(folder, plan)
        print(f'{label(item)}  {item["text"]}', flush=True)
    cut_short = any(item["state"] == "waiting" for item in plan["items"])
    plan = finish(folder, plan, "finished")
    if cut_short:
        print("Stopped. The rest of the list was not run.")
        return EXIT_STOPPED
    return 0 if all(item["state"] in ("done", "skipped") for item in plan["items"]) else 1


def replaced(plan, place, item):
    return {**plan, "items": [*plan["items"][:place], item, *plan["items"][place + 1:]]}


def main(arguments):
    step, *rest = arguments
    try:
        if step == "take":
            return take(rest[0], rest[1], int(rest[2]))
        plan = json.loads(sys.stdin.buffer.read())
        if step == "show":
            return show(plan, max(40, int(rest[0])), int(rest[1]) if len(rest) > 1 else 24)
        if step == "run":
            return run(rest[0], rest[1], plan)
        if step == "end":
            finish(open_folder(rest[0]), plan, rest[1])
            return 0
    except Refused as error:
        print(f"teamctl: this list cannot be used: {error}.", file=sys.stderr)
        return EXIT_REFUSED
    except Exception as error:  # the shell must end on this, so that the map sees the process is gone
        print(f"teamctl: map confirm broke at '{step}': {clean(f'{type(error).__name__}: {error}')}", file=sys.stderr)
        return EXIT_BROKEN
    raise SystemExit(f"confirm.py: unknown step {step}")


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

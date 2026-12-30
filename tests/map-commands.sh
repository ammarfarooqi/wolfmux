#!/bin/bash
# Lists of commands prepared on the map: who may prepare one, what is checked, what is left in the
# folder, and that the server itself never changes a task. Everything runs on throwaway projects.
set -eu

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
exec python3 -B - "$REPO" "$@" <<'PY'
from concurrent.futures import ThreadPoolExecutor
import contextlib
from datetime import datetime, timedelta, timezone
import errno
import hashlib
import http.client
import json
import os
from pathlib import Path
import shutil
import sqlite3
import stat
import subprocess
import sys
import tempfile
from threading import Thread
import time
import unittest
from unittest.mock import patch
from unicodedata import category

REPO = Path(sys.argv.pop(1))
MAP = REPO / "config/wolfmux/map"
sys.path.insert(0, str(MAP))
import asks
import commands
import confirm
from feed import Feed
import rules
from runtime import MapRuntime
sys.path.insert(1, str(REPO / "tests/map"))
import process_table
from send import native_store_allowed
from server import KEY_HEADER, MapServer

BLOCKED_AT = "2026-12-29T11:02:03Z"
NOTE = f"dock.qa {BLOCKED_AT}: which font?"
MARKER = "REASON-MARKER-8841"
LIST_KEYS = {"id", "kind", "check", "state", "created", "expires", "items"}
ITEM_KEYS = {"n", "agent", "project", "team", "role", "task", "title", "why", "since", "reason",
             "agent_running", "state", "code", "text", "at"}

# One empty store, made by the real code and copied into each test's projects.
TOOLS = tempfile.TemporaryDirectory(prefix="map-commands-tools.")
STORE = Path(TOOLS.name) / "store.db"
commands.PS = process_table.program(TOOLS.name)  # The real ps, but for a sandbox where it cannot start.
subprocess.run(
    ["/bin/bash", "-c", '. "$WOLFMUX_HOME/lib/common.sh"; . "$WOLFMUX_HOME/lib/store.sh"; store_native_ensure'],
    check=True, stdout=subprocess.DEVNULL, env={
        **os.environ, "WOLFMUX_HOME": str(REPO / "config/wolfmux"), "WOLFMUX_DATA": TOOLS.name,
        "PROJECT_STATE": TOOLS.name, "ROOT": TOOLS.name,
    })
with contextlib.closing(sqlite3.connect(STORE)) as made:
    made.execute("PRAGMA wal_checkpoint(TRUNCATE)")


def stamp(moment):
    return moment.strftime("%Y-%m-%dT%H:%M:%SZ")


class Project:
    """A made-up project with a lead and a worker in team dock."""

    def __init__(self, root, data, name):
        self.folder = root / name
        self.folder.mkdir()
        self.key = f"{name}-" + hashlib.sha256(str(self.folder).encode()).hexdigest()[:6]
        self.state = data / "state" / self.key
        for role in ("lead", "qa"):
            self.record(role, "dock")
        self.record("lead", "default")
        (self.state / "store").write_text("native\n")
        shutil.copy(STORE, self.state / "store.db")

    def record(self, role, team):
        folder = self.state if team == "default" else self.state / "teams" / team
        (folder / "agents").mkdir(parents=True, exist_ok=True)
        (folder / "meta.json").write_text(json.dumps({"root": str(self.folder), "team": team}))
        (folder / "agents" / f"{role}.json").write_text(json.dumps({
            "role": role, "kind": "lead" if role == "lead" else "worker", "family": "opus", "state": "running"}))

    def sql(self, query, *values):
        with contextlib.closing(sqlite3.connect(self.state / "store.db")) as db:
            rows = db.execute(query, values).fetchall()
            db.commit()
            return rows

    def block(self, title="Fix the login form", assignee="dock.qa", notes=NOTE, status="blocked", at=BLOCKED_AT):
        """A new task in this state; its number."""
        self.sql("INSERT INTO task(title,status,assignee,notes,created_at,updated_at) VALUES(?,?,?,?,?,?)",
                 title, status, assignee, notes, at, at)
        return f't{self.sql("SELECT MAX(id) FROM task")[0][0]}'

    def question(self, body="Ship it?\nThe tests pass.", asker="dock.qa", recipient="human", tier="human", state="open",
                 at=BLOCKED_AT, task=None, deadline=""):
        """A stored question, with a timed card when a deadline is supplied."""
        number = int(task[1:]) if task else None
        self.sql("INSERT INTO msg(sender,recipient,subject,body,status,created_at,updated_at,task_id)"
                 " VALUES(?,?,?,?,'open',?,?,?)", asker, recipient, body.partition("\n")[0][:120], body, at, at, number)
        made = self.sql("SELECT MAX(id) FROM msg")[0][0]
        ref = f"m{made}"
        fallback = "Keep the draft." if deadline else ""
        self.sql("INSERT INTO ask(msg_id,asker,recipient,task_id,tier,state,due_at,default_text) VALUES(?,?,?,?,?,?,?,?)",
                 made, asker, recipient, number, "propose" if deadline else tier, state, deadline, fallback)
        if deadline:
            card = {
                "kind": "question", "action": "Review the draft", "why": "You own the draft.",
                "context": ["The draft is ready.", "It has one reviewer."], "reply_label": "Your reply",
                "body": body, "deadline_at": deadline, "fallback": fallback,
            }
            self.sql("INSERT INTO event(at,actor,kind,ref,detail) VALUES(?,?,'ask_create',?,?)",
                     at, asker, ref, json.dumps({"card": card}))
        return ref

    def set(self, task, status, at):
        self.sql("UPDATE task SET status=?, updated_at=? WHERE id=?", status, at, int(task[1:]))

    def mark(self, task):
        return self.sql("SELECT MAX(rowid) FROM event WHERE ref=? AND kind='status'"
                        " AND json_extract(detail,'$.to')='blocked'", task)[0][0]

    def dump(self):
        with contextlib.closing(sqlite3.connect(self.state / "store.db")) as db:
            return list(db.iterdump())


class Case(unittest.TestCase):
    rates = ()

    def setUp(self):
        self.root = Path(tempfile.mkdtemp(prefix="map-commands.")).resolve()
        self.addCleanup(shutil.rmtree, self.root, ignore_errors=True)
        self.data = self.root / "data"
        self.data.mkdir()
        self.patch(patch.dict(os.environ, {"TMUX_TMPDIR": str(self.root), "WOLFMUX_TMUX_SOCKET": "map-commands-test"}))
        self.patch(patch.object(commands, "RATES", self.rates or ((1, 0),)))
        self.harbor = Project(self.root, self.data, "harbor")
        self.task = self.harbor.block()
        self.folder = self.data / "map/commands"
        self.serve()

    def patch(self, patcher):
        patcher.start()
        self.addCleanup(patcher.stop)

    def serve(self):
        self.feed = Feed(str(self.data), "/usr/bin/false")
        self.addCleanup(self.feed.close)
        self.httpd = MapServer(0, self.feed, {})
        self.addCleanup(self.httpd.server_close)
        Thread(target=self.httpd.serve_forever, kwargs={"poll_interval": 0.05}, daemon=True).start()
        self.addCleanup(self.httpd.shutdown)
        self.host = f"127.0.0.1:{self.httpd.server_port}"

    def ask(self, method, path, headers, body=None):
        connection = http.client.HTTPConnection("127.0.0.1", self.httpd.server_port, timeout=15)
        with contextlib.closing(connection):
            connection.putrequest(method, path, skip_host=True, skip_accept_encoding=True)
            for name, value in headers:
                connection.putheader(name, value)
            connection.endheaders()
            if body:
                with contextlib.suppress(OSError):
                    connection.send(body)
            response = connection.getresponse()
            self.headers = response.headers
            return response.status, json.loads(response.read() or b"null")

    def post(self, data=None, changes=(), twice=(), path="/api/commands"):
        body = data if isinstance(data, bytes) else json.dumps(data).encode("utf-8")
        headers = {
            "Host": self.host, "Origin": f"http://{self.host}", "Sec-Fetch-Site": "same-origin",
            KEY_HEADER: self.httpd.key, "Content-Type": "application/json", "Content-Length": str(len(body)),
            **dict(changes)}
        pairs = [item for item in headers.items() if item[1] is not None]
        return self.ask("POST", path, pairs + [(name, headers[name]) for name in twice], body)

    def lists(self):
        status, body = self.ask("GET", "/api/commands", [("Host", self.host), (KEY_HEADER, self.httpd.key)])
        self.assertEqual((status, set(body)), (200, {"confirm_command", "waiting", "recent"}))
        self.assertEqual(body.pop("confirm_command"), self.command())
        return body

    def command(self):
        return f"env WOLFMUX_HOME={MAP.parent} WOLFMUX_DATA={self.data} /usr/bin/false map confirm"

    def item(self, task=None, project=None, **fields):
        project = project or self.harbor
        return {"agent": f"{project.key}/dock/qa", "task": task or self.task, "since": BLOCKED_AT,
                "reason": "Use Inter.", **fields}

    def body(self, *items, number=0, **fields):
        return {"id": f"{number:022d}", "kind": "unblock", "items": list(items) or [self.item()], **fields}

    def prepared(self, *items, number=0):
        status, answer = self.post(self.body(*items, number=number))
        self.assertEqual((status, set(answer)), (200, {"confirm_command", "list"}), answer)
        self.assertEqual(answer.pop("confirm_command"), self.command())
        return answer["list"]

    def discard(self, number=0):
        return self.post({"id": f"{number:022d}", "kind": "discard"})

    def names(self):
        return sorted(path.name for path in self.folder.iterdir()) if self.folder.exists() else []

    def assertRefused(self, answer, status, code, items=None):
        self.assertEqual((answer[0], answer[1].get("error", {}).get("code")), (status, code), answer)
        self.assertTrue(answer[1]["error"]["text"].endswith("."))
        found = [(item["n"], item["code"]) for item in answer[1]["error"].get("items", [])]
        self.assertEqual(found, items or [])


class Requests(Case):
    def test_a_list_is_one_private_file_and_no_task_changes(self):
        before = self.harbor.dump()
        shown = self.prepared()
        self.assertEqual(self.headers["Cache-Control"], "no-store")
        self.assertEqual(set(shown), LIST_KEYS)
        self.assertRegex(shown["check"], r"\A[0-9]{4}\Z")
        self.assertEqual(shown["state"], "waiting")
        self.assertEqual(shown["items"], [{
            "n": 0, "agent": f"{self.harbor.key}/dock/qa", "project": self.harbor.key, "team": "dock", "role": "qa",
            "task": self.task, "title": "Fix the login form", "why": "which font?", "since": BLOCKED_AT,
            "reason": "Use Inter.", "agent_running": False, "state": "waiting", "code": None, "text": "", "at": None}])
        self.assertEqual(self.names(), [f"{0:022d}.json"])
        file = self.folder / self.names()[0]
        self.assertEqual(stat.S_IMODE(file.stat().st_mode), 0o600)
        self.assertEqual(stat.S_IMODE(self.folder.stat().st_mode), 0o700)
        plan = json.loads(file.read_text())
        self.assertEqual(set(plan), {"v", "id", "kind", "check", "created", "expires", "items"})
        self.assertEqual(set(plan["items"][0]), ITEM_KEYS - {"state", "code", "text", "at"} | {"root", "mark"})
        self.assertEqual((plan["items"][0]["root"], plan["items"][0]["mark"]),
                         (str(self.harbor.folder), self.harbor.mark(self.task)))
        self.assertEqual(self.lists(), {"waiting": shown, "recent": []})
        self.assertEqual(self.harbor.dump(), before)

    def test_a_task_of_a_project_with_a_long_name_can_be_prepared(self):
        for name in ("w" * 58, "w" * 248):  # Keys of 65 characters, and of 255: a folder name has no more.
            with self.subTest(length=len(name)):
                wide = Project(self.root, self.data, name)
                task = wide.block()
                self.serve()
                [shown] = self.prepared(self.item(task, wide), number=len(name))["items"]
                self.assertEqual((shown["project"], shown["agent"]), (wide.key, f"{wide.key}/dock/qa"))
                self.assertEqual(self.discard(len(name))[0], 200)

    def test_each_check_refuses_alone_and_writes_nothing(self):
        body = json.dumps(self.body()).encode()
        port = self.httpd.server_port
        forbidden = [
            {"Host": "evil.test"}, {"Host": None}, {"Origin": None}, {"Origin": "null"},
            {"Origin": f"https://{self.host}"}, {"Origin": f"http://localhost:{port}"},
            {"Origin": f"http://127.0.0.1:{port + 1}"}, {"Sec-Fetch-Site": None}, {"Sec-Fetch-Site": "none"},
            {"Sec-Fetch-Site": "same-site"}, {"Sec-Fetch-Site": "cross-site"}, {KEY_HEADER: None}, {KEY_HEADER: "wrong"}]
        invalid = [
            {"Content-Type": None}, {"Content-Type": "text/plain"}, {"Content-Length": None}, {"Content-Length": "0"},
            {"Content-Length": "-1"}, {"Content-Length": "+5"}, {"Content-Length": str(commands.MAX_BODY_BYTES + 1)},
            {"Transfer-Encoding": "chunked"}]
        for cases, status, code in ((forbidden, 403, "forbidden"), (invalid, 400, "bad_request")):
            for changes in cases:
                with self.subTest(changes=changes):
                    self.assertRefused(self.post(body, changes), status, code)
                    self.assertIsNone(self.headers["Access-Control-Allow-Origin"])
        for name in ("Host", "Origin", "Sec-Fetch-Site", KEY_HEADER, "Content-Type", "Content-Length"):
            with self.subTest(twice=name):
                self.assertIn(self.post(body, twice=[name])[0], (400, 403))
        self.assertEqual(self.names(), [])
        self.assertEqual(self.post(body)[0], 200)

    def test_other_methods_and_paths_stay_closed(self):
        for path in ("/api/commands/", "/api/commands?x=1", "//api/commands", "/api/%63ommands", "/api/snapshot"):
            with self.subTest(path=path):
                self.assertEqual(self.post(self.body(), path=path)[0], 405)
        for method in ("PUT", "PATCH", "DELETE", "OPTIONS"):
            self.assertEqual(self.ask(method, "/api/commands", [("Host", self.host)])[0], 405)
        key = (KEY_HEADER, self.httpd.key)
        for headers in ([], [(KEY_HEADER, "wrong")], [key, ("Sec-Fetch-Site", "cross-site")]):
            self.assertEqual(self.ask("GET", "/api/commands", [("Host", self.host), *headers])[0], 403)
        self.assertEqual(self.names(), [])

    def test_the_body_has_exactly_the_agreed_fields(self):
        good, item = self.body(), self.item()
        bodies = [
            {**good, "command": "x"}, {**good, "sender": "human"}, {**good, "kind": "close"}, {**good, "kind": None},
            {**good, "id": "a" * 21}, {**good, "id": "a" * 65}, {**good, "id": "a" * 22 + "\n"}, {**good, "id": 5},
            {**good, "id": "../" + "a" * 22}, {**good, "items": []}, {**good, "items": {}},
            {**good, "items": [item] * 21}, {"id": good["id"], "kind": "unblock"}, {**good, "kind": "discard"},
            [good], "x", None, b"{", b"\xff", b"[" * 9000, json.dumps(good).encode()[:-1] + b',"kind":"unblock"}']
        for body in bodies:
            with self.subTest(body=str(body)[:80]):
                self.assertRefused(self.post(body), 400, "bad_request")
        items = [
            {**item, "root": "/x"}, {**item, "title": "x"}, {**item, "command": "x"}, {**item, "task": "12"},
            {**item, "task": "t0"}, {**item, "task": "t1 "}, {**item, "task": 1}, {**item, "agent": None},
            {**item, "agent": ""}, {**item, "since": "now"}, {**item, "since": None}, {"task": "t1"}, "t1", None]
        for bad in items:
            with self.subTest(item=bad):
                self.assertRefused(self.post(self.body(item, bad)), 400, "bad_request", [(1, "bad_item")])
        self.assertEqual(self.names(), [])

    def test_a_reason_is_refused_not_changed(self):
        for reason in ("", " \n ", "x" * 1001, "a\tb", "a\rb", "a\x1b[2Jb", "\x85", "a\u202eb", "a\u200bb", "\ud800",
                       "\ue000", "\x1fa"):
            with self.subTest(reason=reason[:20]):
                answer = self.post(self.body(self.item(reason=reason)))
                self.assertRefused(answer, 400, "bad_request", [(0, "bad_reason")])
        self.assertEqual(self.names(), [])
        reason = "-n $(touch x) `x` 'q' \"d\"\nsecond é 日本 😀" + "y" * 900
        self.assertEqual(self.prepared(self.item(reason=f"  {reason}\n"))["items"][0]["reason"], reason)

    def test_no_task_twice_even_under_two_agents(self):
        other = self.item(agent=f"{self.harbor.key}/dock/lead")
        self.assertRefused(self.post(self.body(self.item(), other, self.item())), 400, "bad_request",
                           [(1, "duplicate"), (2, "duplicate")])
        self.assertEqual(self.names(), [])


class State(Case):
    def test_each_state_that_does_not_fit_is_named_by_its_place(self):
        harbor = self.harbor
        open_task, other = harbor.block(status="in_progress"), harbor.block(assignee="dock.lead")
        nobody, again = harbor.block(assignee=""), harbor.block()
        harbor.set(again, "in_progress", "2026-12-29T12:00:00Z")
        harbor.set(again, "blocked", "2026-12-29T12:00:01Z")
        before = harbor.dump()
        answer = self.post(self.body(
            self.item(open_task), self.item(), self.item(other), self.item(nobody), self.item(again), self.item("t999"),
            self.item("t998", agent="nowhere-000000/dock/qa")))
        self.assertRefused(answer, 409, "state", [
            (0, "not_blocked"), (2, "other_assignee"), (3, "other_assignee"), (4, "blocked_again"),
            (5, "no_such_task"), (6, "other_assignee")])
        self.assertEqual(self.names(), [])
        self.assertEqual(harbor.dump(), before)

    def test_blocked_again_within_one_second_gets_the_new_mark(self):
        first = self.harbor.mark(self.task)
        self.harbor.set(self.task, "in_progress", BLOCKED_AT)
        self.harbor.set(self.task, "blocked", BLOCKED_AT)
        self.prepared()
        plan = json.loads((self.folder / self.names()[0]).read_text())
        self.assertGreater(plan["items"][0]["mark"], first)

    def test_the_same_number_in_two_projects_and_a_lead_of_the_first_team(self):
        quay = Project(self.root, self.data, "quay")
        same = quay.block("Paint the door", assignee="lead")
        self.assertEqual(same, self.task)
        self.serve()
        shown = self.prepared(self.item(project=quay, agent=f"{quay.key}/default/lead"), self.item())
        self.assertEqual([(item["n"], item["project"], item["title"]) for item in shown["items"]],
                         [(0, quay.key, "Paint the door"), (1, self.harbor.key, "Fix the login form")])

    def test_a_project_on_beads_or_without_its_folder_is_not_supported(self):
        (self.harbor.state / "store").write_text("beads\n")
        self.assertRefused(self.post(self.body()), 409, "state", [(0, "store_not_supported")])
        (self.harbor.state / "store").write_text("native\n")
        self.harbor.folder.rename(self.root / "moved")
        self.assertRefused(self.post(self.body()), 409, "state", [(0, "store_not_supported")])

    def test_a_store_that_cannot_be_read(self):
        store = self.harbor.state / "store.db"
        content = store.read_bytes()
        for broken in (b"not a store" * 200, None):
            with self.subTest(broken=broken is not None):
                store.unlink()
                if broken:
                    store.write_bytes(broken)
                self.assertRefused(self.post(self.body()), 503, "store")
                self.assertEqual(self.names(), [])
                store.write_bytes(content)

    def test_why_is_everything_since_the_block(self):
        later = "2026-12-29T11:05:00Z"
        notes = f"dock.qa 2026-12-29T09:00:00Z: old\n{NOTE}\nInter or Arial?\ndock.lead {later}: ask the human"
        task = self.harbor.block(notes=notes)
        long = self.harbor.block(notes=NOTE + "x" * 5000)
        shown = self.prepared(self.item(task), self.item(long))["items"]
        self.assertEqual(shown[0]["why"], f"which font?\nInter or Arial?\ndock.lead {later}: ask the human")
        self.assertEqual((len(shown[1]["why"]), shown[1]["why"][-3:]), (600, "..."))

    def test_the_largest_list_stays_below_the_limit_of_the_terminal(self):
        tasks = [self.harbor.block(title="😀" * 400, notes=NOTE + "😀" * 5000) for _ in range(20)]
        body = self.body(*(self.item(task, reason="é" * 1000) for task in tasks))
        self.assertEqual(self.post(json.dumps(body, ensure_ascii=False).encode())[0], 200)
        self.assertLess((self.folder / self.names()[0]).stat().st_size, 256 * 1024)


class Lists(Case):
    def test_the_same_id_twenty_times_at_once_is_one_list(self):
        body = self.body()
        with ThreadPoolExecutor(20) as pool:
            answers = list(pool.map(self.post, [body] * 20))
        self.assertEqual({status for status, _ in answers}, {200})
        self.assertEqual(len({json.dumps(answer) for _, answer in answers}), 1)
        self.assertEqual(self.names(), [f"{0:022d}.json"])

    def test_an_id_is_for_one_list_also_after_a_restart(self):
        first = self.prepared()
        for _ in range(2):
            self.assertRefused(self.post(self.body(self.item(reason="Other"))), 409, "id_reused")
            self.assertEqual(self.prepared(), first)
            self.serve()
        self.assertEqual(self.discard()[0], 200)
        self.assertEqual(self.prepared()["state"], "discarded")

    def test_one_list_waits_at_a_time(self):
        first = self.prepared()
        answer = self.post(self.body(number=1))
        self.assertRefused(answer, 409, "busy")
        self.assertEqual(answer[1]["list"], first)
        self.assertIn(f'{first["check"]}, 1 task.', answer[1]["error"]["text"])
        status, answer = self.discard()
        self.assertEqual((status, answer["list"]["state"]), (200, "discarded"))
        self.assertEqual([item["state"] for item in answer["list"]["items"]], ["not_run"])
        self.assertEqual(self.discard(), (200, answer))
        self.assertEqual(self.names(), [f"{0:022d}.result.json"])
        second = self.prepared(number=1)
        self.assertEqual(self.lists(), {"waiting": second, "recent": [answer["list"]]})

    def test_discard_of_an_unknown_or_taken_list(self):
        self.assertRefused(self.discard(), 404, "not_found")
        self.assertFalse(self.folder.exists())
        self.prepared()
        self.assertRefused(self.discard(5), 404, "not_found")
        (self.folder / f"{0:022d}.json").rename(self.folder / f"{0:022d}.taken")
        self.assertRefused(self.discard(), 409, "taken")
        self.assertEqual(self.lists()["waiting"]["state"], "taken")
        self.assertRefused(self.post(self.body(number=1)), 409, "busy")

    def later(self, minutes):
        now = datetime.now(timezone.utc) + timedelta(minutes=minutes)
        self.patch(patch.object(commands, "_now", lambda: now))

    def test_a_list_expires(self):
        self.prepared()
        self.later(9)
        self.assertEqual(self.lists()["waiting"]["state"], "waiting")
        self.later(11)
        found = self.lists()
        self.assertEqual((found["waiting"], found["recent"][0]["state"]), (None, "expired"))
        self.assertEqual(found["recent"][0]["items"][0]["state"], "not_run")
        self.assertEqual(self.names(), [f"{0:022d}.result.json"])
        self.prepared(number=1)

    def test_a_taken_list_without_a_result_is_unknown_when_it_expires(self):
        self.prepared()
        (self.folder / f"{0:022d}.json").rename(self.folder / f"{0:022d}.taken")
        self.later(11)
        found = self.lists()["recent"][0]
        self.assertEqual((found["state"], found["items"][0]["state"]), ("unknown", "not_run"))

    def test_a_list_that_disappears_is_unknown(self):
        self.prepared()
        (self.folder / f"{0:022d}.json").unlink()
        found = self.lists()
        self.assertEqual((found["waiting"], found["recent"][0]["state"]), (None, "unknown"))
        self.assertEqual(found["recent"][0]["items"][0]["state"], "unknown")
        self.assertEqual(self.lists(), found)

    def test_a_server_that_died_while_it_ended_a_list(self):
        self.prepared()
        (self.folder / f"{0:022d}.json").rename(self.folder / f"{0:022d}.dropped")
        self.serve()
        self.assertEqual(self.lists()["recent"][0]["state"], "discarded")
        self.assertEqual(self.names(), [f"{0:022d}.result.json"])

    def result(self, number=0, state="finished", item=(), **fields):
        """The result file as the terminal writes it."""
        path = self.folder / f"{number:022d}.taken"
        plan = json.loads(path.read_text())
        items = [{**entry, "state": "waiting", "code": None, "text": "", "at": None} for entry in plan["items"]]
        for place, changes in enumerate(item):
            items[place] = {**items[place], **changes}
        target = self.folder / f"{number:022d}.result.json"
        target.write_text(json.dumps({**plan, "state": state, "items": items, **fields}))
        target.chmod(0o600)

    def test_a_terminal_that_lives_and_one_that_died(self):
        self.prepared(self.item(), self.item(self.harbor.block()), self.item(self.harbor.block()))
        (self.folder / f"{0:022d}.json").rename(self.folder / f"{0:022d}.taken")
        terminal = subprocess.Popen(["/bin/sleep", "60"])
        self.addCleanup(terminal.wait)
        self.addCleanup(terminal.kill)
        started = subprocess.run([commands.PS, "-o", "lstart=", "-p", str(terminal.pid)], stdout=subprocess.PIPE,
                                 env={"LC_ALL": "C", "TZ": "UTC"}).stdout.decode().strip()
        done = {"state": "done", "code": 0, "text": "Unblocked.", "at": BLOCKED_AT}
        half = {"state": "unknown", "code": None, "text": "Started, no result yet.", "at": BLOCKED_AT}
        self.result(state="taken", item=(done, half), pid=terminal.pid, pid_start=started)
        found = self.lists()["waiting"]
        self.assertEqual((found["state"], [item["state"] for item in found["items"]]),
                         ("taken", ["done", "unknown", "waiting"]))
        self.assertEqual((set(found), set(found["items"][0])), (LIST_KEYS, ITEM_KEYS))
        self.result(state="taken", item=(done, half), pid=terminal.pid, pid_start="Mon Jan  1 00:00:00 2024")
        found = self.lists()
        self.assertIsNone(found["waiting"])
        self.assertEqual((found["recent"][0]["state"], [item["state"] for item in found["recent"][0]["items"]]),
                         ("unknown", ["done", "unknown", "not_run"]))
        self.assertEqual(self.names(), [f"{0:022d}.result.json"])

    def test_the_newest_twenty_results_stay(self):
        for number in range(22):
            self.prepared(number=number)
            self.assertEqual(self.discard(number)[0], 200)
        self.assertEqual(len(self.names()), 20)
        self.assertEqual(len(self.lists()["recent"]), 20)

    def test_files_of_another_form_are_not_shown_and_do_not_break_the_answer(self):
        self.prepared()
        good = (self.folder / f"{0:022d}.json").read_text()
        self.discard()
        before = self.lists()

        def name(number):
            return self.folder / f"{number:022d}.json"

        plan = json.loads(good)
        texts = ["", "{", "[]", good[:-1] + ',"v":1}', good + " " * (1 << 20)]
        texts += [json.dumps({**plan, "id": f"{number:022d}", **changes}) for number, changes in enumerate((
            {"items": []}, {"items": [5]}, {"items": 5}, {"check": 5}, {"check": "12345"}, {"extra": 1}, {"created": None},
            {"expires": "2099-01-01T00:00:00Z"}, {"items": [{**plan["items"][0], "title": "\ud800"}]},
            {"items": [{**plan["items"][0], "n": 1}]}), 6)]
        for number, text in enumerate(texts, 1):
            name(number).write_text(text)
            name(number).chmod(0o600)
        for number in (40, 41, 42):
            (self.root / f"{number}").write_text(json.dumps({**plan, "id": f"{number:022d}"}))
            (self.root / f"{number}").chmod(0o600)
        name(40).symlink_to(self.root / "40")
        os.link(self.root / "41", name(41))
        shutil.copy(self.root / "42", name(42))
        name(42).chmod(0o644)
        os.mkfifo(name(43), 0o600)
        (self.folder / ".pending.tmp").write_text("x")
        self.assertEqual(self.lists(), before)
        self.assertRefused(self.post(self.body(number=40)), 409, "id_reused")

    def test_an_open_or_linked_folder_is_refused(self):
        self.prepared()
        self.folder.chmod(0o755)
        self.assertRefused(self.post(self.body(number=1)), 503, "store")
        self.assertEqual(self.ask("GET", "/api/commands", [("Host", self.host), (KEY_HEADER, self.httpd.key)])[0], 503)
        self.folder.chmod(0o700)
        self.folder.rename(self.root / "elsewhere")
        self.folder.symlink_to(self.root / "elsewhere")
        self.assertRefused(self.post(self.body(number=1)), 503, "store")

    def test_looking_does_not_extend_the_life_of_the_server(self):
        self.httpd._last_api = 1.0
        self.lists()
        self.assertEqual(self.httpd._last_api, 1.0)
        self.prepared()
        self.assertGreater(self.httpd._last_api, 1.0)

    def test_the_reason_is_only_in_the_list_and_its_answers(self):
        self.prepared(self.item(reason=MARKER))
        self.discard()
        self.lists()
        found = [path.name for path in self.root.rglob("*") if path.is_file() and MARKER.encode() in path.read_bytes()]
        self.assertEqual(found, [f"{0:022d}.result.json"])
        self.assertNotIn(MARKER, json.dumps(self.feed.snapshot()))


class Questions(Case):
    """GET /api/asks and lists of kind answer."""

    def asks(self, **changes):
        headers = {"Host": self.host, KEY_HEADER: self.httpd.key, **changes}
        return self.ask("GET", "/api/asks", [pair for pair in headers.items() if pair[1] is not None])

    def answer(self, ask, text="Yes", **fields):
        shown = next(found for found in self.asks()[1]["asks"] if found["id"] == ask)
        return {"project": shown["project"], "id": ask, "digest": shown["digest"], "answer": text, **fields}

    def answers(self, *items, number=0, **fields):
        return self.post({"id": f"{number:022d}", "kind": "answer", "items": list(items), **fields})

    def fresh_requests(self):
        # A child has a new registry index and can be killed if a marker blocks it.
        code = """import json, sys
sys.path.insert(0, sys.argv[1])
from feed import Feed
feed = Feed(sys.argv[2], '/usr/bin/false')
try:
    print(json.dumps(feed.human_requests()))
finally:
    feed.close()
"""
        run = subprocess.run([sys.executable, "-B", "-c", code, str(MAP), str(self.data)],
                             capture_output=True, text=True, timeout=5)
        self.assertEqual(run.returncode, 0, run.stderr)
        return json.loads(run.stdout)

    def test_only_open_questions_to_the_human_are_shown(self):
        ask = self.harbor.question(task=self.task)
        self.harbor.question(state="answered")
        self.harbor.question(state="defaulted")
        self.harbor.question(recipient="dock.lead")
        status, body = self.asks()
        self.assertEqual(status, 200)
        self.assertEqual(set(body), {"asks", "receipts", "count", "more", "unread", "refused_characters"})
        self.assertEqual((body["receipts"], body["count"], body["more"], body["unread"]), ([], 1, False, []))
        [shown] = body["asks"]
        self.assertRegex(shown.pop("digest"), r"\A[0-9a-f]{64}\Z")
        self.assertEqual(shown, {
            "project": self.harbor.key, "id": ask, "asker": "dock.qa", "tier": "human", "subject": "Ship it?",
            "body": "Ship it?\nThe tests pass.", "at": BLOCKED_AT, "task": self.task,
            "task_state": "blocked", "kind": "legacy", "title": "Ship it?", "waiting_on": "human",
            "status": "open", "team_label": "dock"})

    def test_a_legacy_question_with_non_utf8_bytes_is_still_preparable(self):
        ask = self.harbor.question("Old question?")
        self.harbor.sql("UPDATE msg SET body=CAST(x'4f6b00ff3f' AS TEXT) WHERE id=?", int(ask[1:]))
        status, payload = self.asks()
        self.assertEqual(status, 200)
        [card] = payload["asks"]
        self.assertEqual(card["body"], "Ok\x00\ufffd?")
        self.assertEqual(self.answers(self.answer(ask))[0], 200)

    def test_a_question_says_when_its_task_is_closed_and_can_still_be_answered(self):
        ask, other = self.harbor.question(task=self.task), self.harbor.question("No task?")
        item = self.answer(ask)
        self.harbor.set(self.task, "closed", BLOCKED_AT)
        self.assertEqual({row["id"]: row["task_state"] for row in self.asks()[1]["asks"]}, {ask: "closed", other: ""})
        self.assertEqual(self.answers(item)[0], 200)

    def test_an_answer_hides_nothing(self):
        ask = self.harbor.question()
        for hidden in ("\u034f", "\u115f", "\u3164", "\uffa0", "\ufe00", "\U000e0100", "\U000e01ef"):
            with self.subTest(hidden=hidden):
                self.assertRefused(self.answers(self.answer(ask, f"Yes{hidden}")), 400, "bad_request", [(0, "bad_reason")])
        self.assertEqual(self.answers(self.answer(ask, "Yes \u2764\ufe0f"))[0], 200)

    def test_a_refused_answer_names_its_character(self):
        ask = self.harbor.question()
        # U+1343F is not known to the older Unicode tables of Apple's Python.
        for hidden, name in (("\t", "U+0009"), ("\u034f", "U+034F"), ("\U0001343f", "U+1343F"), ("\ud800", "U+D800")):
            for answer in (f"{hidden}Yes", f"Yes\n{hidden}"):
                with self.subTest(name=name, answer=ascii(answer)):
                    refused = self.answers(self.answer(ask, answer))
                    self.assertRefused(refused, 400, "bad_request", [(0, "bad_reason")])
                    self.assertEqual(refused[1]["error"]["items"][0]["text"],
                                     f"The answer has a character that cannot be shown ({name}).")

    def test_the_page_gets_the_characters_that_the_server_refuses(self):
        ranges = self.asks()[1]["refused_characters"]
        listed = {code for first, last in ranges for code in range(first, last + 1)}
        # An answer may have more than one line; other text for the human may not.
        self.assertEqual(listed - {0x0a}, {code for code in range(0x110000) if asks.answer_problem(f"Yes{chr(code)}Yes")})
        # The table is fixed: a Python with newer Unicode tables must not know a hidden character that it lacks.
        hidden = {code for code in range(0x110000) if category(chr(code)) in ("Cc", "Cf", "Cs", "Co")
                  or (asks.UNSEEN.match(chr(code)) and code != 0xfe0f)}
        self.assertEqual(hidden - listed, set())
        self.assertTrue({0x0890, 0x1343f} <= listed)
        self.assertNotIn(0xfe0f, listed)

    def test_the_questions_need_the_key_of_the_page(self):
        self.assertEqual(self.asks(**{KEY_HEADER: None})[0], 403)

    def test_questions_sort_by_deadline_then_age_with_undated_last(self):
        soon_new = self.harbor.question(at="2026-12-29T09:00:01Z", deadline="2099-12-30T16:00:00+05:00")
        undated_new = self.harbor.question(at="2026-12-29T09:00:01Z")
        later_old = self.harbor.question(at="2026-12-29T09:00:00Z", deadline="2099-12-30T11:00:01Z")
        soon_old = self.harbor.question(at="2026-12-29T09:00:00Z", deadline="2099-12-30T11:00:00Z")
        undated_old = self.harbor.question(at="2026-12-29T09:00:00Z")
        self.assertEqual([row["id"] for row in self.asks()[1]["asks"]],
                         [soon_old, soon_new, later_old, undated_old, undated_new])

    def test_many_questions_are_cut_after_sorting_by_deadline_then_age(self):
        for place in range(51):
            self.harbor.question(f"Number {place}?", at=f"2026-12-29T11:00:{place:02d}Z")
        near = self.harbor.question("Due first?", at="2026-12-29T11:01:00Z", deadline="2099-12-30T11:00:00Z")
        body = self.asks()[1]
        self.assertEqual((len(body["asks"]), body["count"], body["more"]), (50, 52, True))
        self.assertEqual(body["asks"][0]["id"], near)
        self.assertEqual([item["subject"] for item in body["asks"][1:]], [f"Number {place}?" for place in range(49)])

    def test_fractional_deadlines_sort_before_the_page_limit(self):
        for place in range(50):
            self.harbor.question(f"Number {place}?", deadline="2099-01-01T21:00:00.000400Z")
        first = self.harbor.question("Smallest fraction?", deadline="2099-01-01T21:00:00.000100Z")
        body = self.asks()[1]
        self.assertEqual((body["asks"][0]["id"], body["count"], body["more"]), (first, 51, True))

    def test_fractional_deadlines_beyond_microseconds_sort_before_the_page_limit(self):
        for place in range(50):
            self.harbor.question(f"Number {place}?", deadline="2099-01-01T21:00:00.0000004Z")
        first = self.harbor.question("Smallest fraction?", deadline="2099-01-01T23:00:00.0000001+02:00")
        body = self.asks()[1]
        self.assertEqual((body["asks"][0]["id"], body["count"], body["more"]), (first, 51, True))

    def test_an_invalid_store_marker_does_not_block_or_hide_another_store(self):
        visible = self.harbor.question()
        for kind in ("fifo", "directory", "oversized", "invalid"):
            project = Project(self.root, self.data, kind)
            project.question()
            marker = project.state / "store"
            marker.unlink()
            if kind == "fifo":
                os.mkfifo(marker)
            elif kind == "directory":
                marker.mkdir()
            elif kind == "oversized":
                marker.write_bytes(b"native" + b" " * 4096)
            else:
                marker.write_bytes(b"\xff")
        body = self.fresh_requests()
        self.assertEqual([(item["project"], item["id"]) for item in body["asks"]], [(self.harbor.key, visible)])
        self.assertEqual(body["count"], 1)

    @unittest.skipIf(os.geteuid() == 0, "root can traverse mode-000 directories")
    def test_an_unreadable_agent_directory_only_makes_its_ask_unanswerable(self):
        self.harbor.question()
        private = Project(self.root, self.data, "private")
        private.question()
        agents = private.state / "teams/dock/agents"
        mode = stat.S_IMODE(agents.stat().st_mode)
        try:
            agents.chmod(0)
            requests = self.fresh_requests()
        finally:
            agents.chmod(mode)
        self.assertEqual(requests["count"], 2)
        shown = {item["project"]: item for item in requests["asks"]}
        self.assertEqual(set(shown), {self.harbor.key, private.key})
        self.assertNotIn("answer_unavailable_reason", shown[self.harbor.key])
        self.assertEqual(shown[private.key]["answer_unavailable_reason"], "The asker cannot be reached any more.")

    def test_project_metadata_must_match_the_registered_key(self):
        self.harbor.question()
        for path in (self.harbor.state, self.harbor.state / "teams/dock"):
            (path / "meta.json").write_text(json.dumps({"root": str(self.root)}))
        body = self.asks()[1]
        self.assertEqual((body["asks"], body["count"]), ([], 0))

    def test_receipts_hide_private_replies_and_original_question_bodies(self):
        now = stamp(datetime.now(timezone.utc))
        questions = (
            self.harbor.question("Legacy question?\nPrivate legacy note."),
            self.harbor.question("Card question?\nPrivate card note.", deadline="2099-01-01T21:00:00Z"),
        )
        for ask in questions:
            self.harbor.sql("INSERT INTO msg(sender,recipient,subject,body,status,reply_to,created_at,updated_at)"
                            " VALUES('human','dock.qa','Reply','Private terminal reply','open',?,?,?)",
                            int(ask[1:]), now, now)
            # Even another Map reply advertised for this same question is no proof for this reply.
            self.harbor.sql("INSERT INTO event(at,actor,kind,ref,detail) VALUES(?,'human','ask_answer',?,?)",
                            now, ask, json.dumps({"via": "map", "shown": 1, "reply": "m99999"}))
        receipts = self.asks()[1]["receipts"]
        self.assertEqual({row["id"] for row in receipts}, set(questions))
        for row in receipts:
            self.assertEqual((row["status"], row["answered_at"]), ("answered", now))
            self.assertTrue({"answer", "next_step", "body"}.isdisjoint(row), row)

    def test_receipts_return_at_most_the_fifty_most_recent(self):
        ago = datetime.now(timezone.utc) - timedelta(hours=2)
        questions = []
        for place in range(51):
            ask = self.harbor.question(f"Resolved {place}?")
            questions.append(ask)
            self.harbor.sql("UPDATE ask SET state='answered', answered_at=? WHERE msg_id=?",
                            stamp(ago + timedelta(seconds=place)), int(ask[1:]))
        body = self.asks()[1]
        self.assertEqual(body["count"], 0)
        self.assertEqual([row["id"] for row in body["receipts"]], list(reversed(questions[1:])))

    def test_a_store_that_cannot_be_read_is_named(self):
        self.harbor.question()
        (self.harbor.state / "store.db").write_bytes(b"no store at all" * 100)
        body = self.asks()[1]
        self.assertEqual((body["asks"], body["unread"]), ([], [self.harbor.key]))

    def test_a_list_of_answers_waits_and_changes_nothing(self):
        ask = self.harbor.question()
        before = self.harbor.dump()
        item = self.answer(ask, f"  {MARKER}\nsecond line ")
        status, body = self.answers(item)
        self.assertEqual(status, 200, body)
        self.assertEqual(body["confirm_command"], self.command())
        self.assertEqual((body["list"]["kind"], body["list"]["state"]), ("answer", "waiting"))
        self.assertEqual(body["list"]["items"], [{
            "n": 0, "project": self.harbor.key, "id": ask, "asker": "dock.qa", "tier": "human", "subject": "Ship it?",
            "task": "", "asked_at": BLOCKED_AT, "answer": f"{MARKER}\nsecond line", "state": "waiting", "code": None,
            "text": "", "at": None}])
        self.assertEqual(self.lists()["waiting"], body["list"])
        self.assertEqual(self.harbor.dump(), before)
        self.assertEqual(self.answers(item)[1], body)  # The same request again.
        self.assertRefused(self.answers({**item, "answer": "No"}), 409, "id_reused")
        self.assertRefused(self.post(self.body(number=1)), 409, "busy")
        discarded = self.discard()[1]["list"]
        self.assertEqual((discarded["state"], discarded["items"][0]["state"]), ("discarded", "not_run"))

    def test_outer_space_is_dropped_before_the_list_and_the_terminal_agrees(self):
        ask = self.harbor.question()
        sent = self.answer(ask, "  Yes\nplease \n")
        status, body = self.answers(sent)
        self.assertEqual(status, 200, body)
        self.assertEqual(body["list"]["items"][0]["answer"], "Yes\nplease")
        folder = confirm.open_folder(self.data)
        self.addCleanup(os.close, folder)
        item = confirm.parse_list(confirm.take_file(folder, body["list"]["id"]), body["list"]["id"])["items"][0]
        self.assertEqual((item["answer"], item["digest"]), ("Yes\nplease", sent["digest"]))
        self.assertIsNone(confirm.answer_problem(self.data, item)[1])

    def test_an_answer_that_does_not_fit_is_refused(self):
        good = self.answer(self.harbor.question())
        for wrong, code in (
            ({**good, "answer": " \n "}, "bad_reason"), ({**good, "answer": "x" * 2001}, "bad_reason"),
            ({**good, "answer": "a\u202eb"}, "bad_reason"), ({**good, "answer": "a\x1b[2J"}, "bad_reason"),
            ({**good, "answer": True}, "bad_item"), ({**good, "id": "7"}, "bad_item"),
            ({**good, "digest": "0"}, "bad_item"), ({**good, "root": "/"}, "bad_item"),
            ({**good, "project": "../x"}, "bad_item"),
        ):
            with self.subTest(wrong=wrong):
                self.assertRefused(self.answers(wrong), 400, "bad_request", [(0, code)])
        self.assertRefused(self.answers(good, good), 400, "bad_request", [(1, "duplicate")])
        self.assertRefused(self.answers(good, self.item()), 400, "bad_request", [(1, "bad_item")])
        self.assertRefused(self.post(self.body(good)), 400, "bad_request", [(0, "bad_item")])
        self.assertEqual(self.names(), [])

    def test_a_question_that_is_not_as_shown_refuses_the_list(self):
        closed, changed, moved, good = [self.answer(self.harbor.question(f"{word}?")) for word in "abcd"]
        self.harbor.sql("UPDATE ask SET state='answered' WHERE msg_id=?", int(closed["id"][1:]))
        self.harbor.sql("UPDATE msg SET body='Delete it all?' WHERE id=?", int(changed["id"][1:]))
        self.harbor.sql("UPDATE ask SET recipient='dock.lead' WHERE msg_id=?", int(moved["id"][1:]))
        self.assertRefused(self.answers(closed, changed, moved, good, {**good, "id": "m999"},
                                        {**good, "project": "nowhere-000000"}), 409, "state",
                           [(0, "not_open"), (1, "changed"), (2, "not_open"), (4, "no_such_ask"), (5, "no_such_ask")])
        self.assertEqual(self.names(), [])

    def test_every_key_that_teamctl_gives_a_project_is_accepted_and_nothing_looser(self):
        def problem(project):
            return asks.item_problem({"project": project, "id": "m1", "digest": "0" * 64, "answer": "Yes"})

        roots = [f"/tmp/{name}" for name in ("x", "a" * 57, "a" * 58, "b" * 255, "-a--b c.d-", "_", "\u00e9\u00e9", "a\nb")]
        done = subprocess.run(
            ["/bin/bash", "-c", '. "$0"; for root in "$@"; do project_key "$root"; done',
             str(MAP.parent / "lib/common.sh"), *roots], capture_output=True, text=True, timeout=60)
        keys = done.stdout.splitlines()
        self.assertEqual((len(keys), len(keys[2]), len(keys[3])), (len(roots), 65, 262), done.stderr)
        self.assertEqual({key: problem(key) for key in keys}, dict.fromkeys(keys))
        for wrong in ("", "abcdef", "-abcdef", "a-abcde", "a-ABCDEF", "a-abcdeg", "a--abcdef", "-a-abcdef", "a.b-abcdef",
                      "../a-abcdef", "a/b-abcdef", "a-abcdef\n", "\u00e9-abcdef", "b" * 256 + "-abcdef"):
            self.assertEqual((problem(wrong) or ("",))[0], "bad_item", repr(wrong))

    def test_a_question_of_a_project_with_a_long_name_can_be_answered(self):
        wide = Project(self.root, self.data, "w" * 58)
        ask = wide.question("Long name?")
        self.serve()
        self.assertEqual(self.answers(self.answer(ask))[0], 200)

    def test_after_the_human_is_renamed_the_count_and_the_list_have_the_same_questions(self):
        self.harbor.question("To the old name?")
        new = self.harbor.question("To the new name?", recipient="owner")
        for ask in ("m1", new):  # The store writes one for each question to the human of that moment.
            self.harbor.sql("INSERT INTO event(at,actor,kind,ref,detail) VALUES(?,'dock.qa','msg_human',?,'')",
                            BLOCKED_AT, ask)
        self.serve()
        for name, wanted in (("owner", [new]), ("-not a name", ["m1"])):
            with self.subTest(name=name), patch.dict(os.environ, {"WOLFMUX_HUMAN": name}):
                self.feed._next_dashboard_refresh = float("-inf")
                self.feed.snapshot()
                self.feed._thread.join(30)
                snapshot = self.feed.snapshot()
                [project] = snapshot["projects"]
                body = self.asks()[1]
                self.assertEqual([row["id"] for row in body["asks"]], wanted)
                self.assertEqual([row["id"] for row in snapshot["trouble"] if row["kind"] == "human_ask"], wanted)
                self.assertEqual((project["human_ask_count"], snapshot["human_requests"]["count"], body["count"]),
                                 (1, 1, 1))

    def test_the_questions_listed_are_the_questions_counted(self):
        quiet = Project(self.root, self.data, "quiet")
        ask = quiet.question("Anybody?")
        shutil.rmtree(quiet.state / "teams")
        shutil.rmtree(quiet.state / "agents")
        elsewhere = Project(self.root, self.root / "other", "elsewhere")
        elsewhere.question("Not on this map?")
        (self.data / "state" / elsewhere.key).symlink_to(elsewhere.state)
        self.harbor.question("Ship it?")
        self.serve()
        self.feed.snapshot()
        self.feed._thread.join(30)
        counted = {project["id"]: project["human_ask_count"] for project in self.feed.snapshot()["projects"]}
        listed = [row["project"] for row in self.asks()[1]["asks"]]
        self.assertEqual(counted, {self.harbor.key: 1, quiet.key: 1})
        self.assertEqual(sorted(listed), sorted(counted))
        shown = next(row for row in self.asks()[1]["asks"] if row["project"] == quiet.key)
        item = {"project": quiet.key, "id": ask, "digest": shown["digest"], "answer": "Yes"}
        self.assertRefused(self.answers(item), 409, "state", [(0, "asker_unreachable")])

    def test_a_question_of_a_team_without_agents_stays_listed_but_cannot_be_prepared(self):
        quiet = Project(self.root, self.data, "quiet")
        ask = quiet.question("Anybody?")
        for folder in (quiet.state / "agents", quiet.state / "teams/dock/agents"):
            shutil.rmtree(folder)
        (quiet.state / "meta.json").unlink()
        self.serve()
        status, body = self.asks()
        self.assertEqual((status, body["count"]), (200, 1))
        [card] = body["asks"]
        self.assertEqual(card["id"], ask)
        reason = "The asker cannot be reached any more."
        self.assertEqual(card["answer_unavailable_reason"], reason)
        response = self.answers(self.answer(ask))
        self.assertRefused(response, 409, "state", [(0, "asker_unreachable")])
        self.assertEqual(response[1]["error"]["items"][0]["text"], reason)

    def test_twenty_long_answers_fit(self):
        items = [self.answer(self.harbor.question(f"{place}?"), "\U0001f43a" * 2000) for place in range(20)]
        status, body = self.answers(*items)
        self.assertEqual(status, 200, body)
        self.assertEqual(len(self.lists()["waiting"]["items"]), 20)
        self.assertRefused(self.answers(*items, items[0], number=1), 400, "bad_request")


class StoreMarker(unittest.TestCase):
    def test_a_directory_marker_does_not_leak_descriptors(self):
        with tempfile.TemporaryDirectory(prefix="map-store-marker.") as root:
            folder = Path(root)
            (folder / "store").mkdir()
            before = len(os.listdir("/dev/fd"))
            for _ in range(100):
                self.assertFalse(native_store_allowed(folder))
            self.assertEqual(len(os.listdir("/dev/fd")), before)


class DirectoryInPlaceOfAFile(unittest.TestCase):
    """Every reader of the map refuses a directory like any other unsafe file and closes its descriptor."""

    def setUp(self):
        self.root = Path(tempfile.mkdtemp(prefix="map-directory.")).resolve()
        self.addCleanup(shutil.rmtree, self.root, ignore_errors=True)

    def assertNoLeak(self, read):
        before = len(os.listdir("/dev/fd"))
        for _ in range(20):
            read()
        self.assertEqual(len(os.listdir("/dev/fd")), before)

    def open_root(self):
        folder = os.open(self.root, os.O_RDONLY | os.O_DIRECTORY)
        self.addCleanup(os.close, folder)
        return folder

    def test_a_list_on_the_server(self):
        folder = self.open_root()
        for ending in ("json", "taken", "dropped", "result.json"):
            with self.subTest(ending=ending):
                (self.root / f"list.{ending}").mkdir(mode=0o600)
                self.assertNoLeak(lambda: self.assertIsNone(commands._read_plan(folder, "list", ending)))

    def test_a_list_in_the_terminal(self):
        folder = self.open_root()
        (self.root / "list.json").mkdir(mode=0o600)

        def take():
            with self.assertRaisesRegex(confirm.Refused, "not a plain file"):
                confirm.take_file(folder, "list")
            (self.root / "list.taken").rename(self.root / "list.json")

        self.assertNoLeak(take)

    def refusal_of_take(self, make):
        folder = self.root / "map/commands"
        folder.mkdir(mode=0o700, parents=True, exist_ok=True)
        make(folder / "list.json")
        with self.assertRaises(confirm.Refused) as refused:
            confirm.take(self.root, "list", os.getpid())
        return str(refused.exception), folder / "list.taken"

    def test_a_refused_list_that_cannot_be_removed_says_so(self):
        def bad_file(path):
            path.touch(mode=0o600)
            path.write_text("{}")

        plain, taken = self.refusal_of_take(bad_file)
        self.assertFalse(taken.exists())
        denied = PermissionError(errno.EACCES, os.strerror(errno.EACCES))
        with patch.object(confirm.os, "unlink", side_effect=denied):
            text, taken = self.refusal_of_take(bad_file)
        self.assertTrue(taken.exists())
        self.assertEqual(text, f"{plain}. Its file list.taken could not be removed: Permission denied")

    def test_a_refused_directory_stays_without_another_word(self):
        text, taken = self.refusal_of_take(lambda path: path.mkdir(mode=0o600))
        self.assertEqual(text, "it is not a plain file")
        self.assertTrue(taken.is_dir())

    def test_the_folder_of_the_lists_is_closed_when_it_cannot_be_checked(self):
        (self.root / "map/commands").mkdir(mode=0o700, parents=True)

        def fail():
            with patch.object(confirm.os, "fstat", side_effect=OSError(errno.EIO, "broken")):
                with self.assertRaises(OSError):
                    confirm.open_folder(self.root)

        def refuse():
            (self.root / "map/commands").chmod(0o755)
            with self.assertRaises(confirm.Refused):
                confirm.open_folder(self.root)

        self.assertNoLeak(fail)
        self.assertNoLeak(refuse)

    def test_a_source_of_the_rules(self):
        def read():
            with self.assertRaises(OSError):
                rules.read_file(self.root, 16)
            self.assertEqual(rules.read_record(self.root), (None, False, True))

        self.assertNoLeak(read)

    def test_the_coming_list(self):
        runtime = MapRuntime(self.root / "data")
        (runtime.shared / "coming.json").mkdir(mode=0o600)

        def read():
            with self.assertRaises(PermissionError):
                runtime.read_coming()

        self.assertNoLeak(read)

    def test_the_address_of_the_server(self):
        runtime = MapRuntime(self.root / "data")
        runtime.endpoint.mkdir(mode=0o600)
        self.assertNoLeak(lambda: self.assertIsNone(runtime.read()))


class ConfirmCommand(unittest.TestCase):
    """The line a person copies into a new terminal window."""

    def setUp(self):
        self.root = Path(tempfile.mkdtemp(prefix="map-confirm-command.")).resolve()
        self.addCleanup(shutil.rmtree, self.root, ignore_errors=True)

    def test_a_copy_runs_with_its_own_library_and_data(self):
        copy = self.root / "it's a $(copy)"
        for name in ("bin", "config"):
            shutil.copytree(REPO / name, copy / name, symlinks=True)
        with open(copy / "config/wolfmux/lib/map-confirm.sh", "a") as library:
            library.write('\ncmd_map_confirm() { printf "%s\\n" "$WOLFMUX_HOME" "$WOLFMUX_DATA" "$TEAMCTL_SELF"; }\n')
        teamctl, data, library = copy / "bin/teamctl", self.root / "my data", copy / "config/wolfmux"
        data.mkdir()
        line = commands.confirm_command(str(teamctl), str(data), library)
        self.assertNotIn("\n", line)
        # As in a new window: another folder, none of the server's settings.
        bare = {key: value for key, value in os.environ.items() if not key.startswith(("WOLFMUX_", "BASH_"))}
        done = subprocess.run(["/bin/sh", "-c", line], cwd="/", env=bare, capture_output=True, text=True, timeout=60)
        self.assertEqual(done.stdout.splitlines(), [str(library), str(data), str(teamctl)], done.stderr)

    def test_a_path_that_cannot_be_shown_gives_no_command(self):
        for hidden in ("a\nb", "a\x1bb", "a\u202eb", "a\udcffb"):
            self.assertIsNone(commands.confirm_command("/usr/bin/false", f"/tmp/{hidden}", MAP.parent), repr(hidden))

    def test_the_installed_copy_needs_only_its_name(self):
        home = self.root
        for name in ("bin", ".config/wolfmux", ".wolfmux", "other"):
            (home / name).mkdir(parents=True)
        teamctl = home / "bin/teamctl"
        teamctl.write_text("#!/bin/sh\n")
        teamctl.chmod(0o755)
        account = type("Account", (), {"pw_dir": str(home)})
        good = (str(teamctl), str(home / ".wolfmux"), home / ".config/wolfmux")
        with patch("pwd.getpwuid", return_value=account):
            with patch.dict(os.environ, {"PATH": f"{home}/bin"}):
                self.assertEqual(commands.confirm_command(*good), "teamctl map confirm")
                for changed in ((good[0], str(home / "other"), good[2]), (good[0], good[1], home / "other"),
                                ("/usr/bin/false", *good[1:])):
                    self.assertTrue(commands.confirm_command(*changed).startswith("env WOLFMUX_HOME="), changed)
            with patch.dict(os.environ, {"PATH": "/usr/bin"}):
                self.assertIn(f"{teamctl} map confirm", commands.confirm_command(*good))


class Rate(Case):
    rates = ((1, 2), (3, 600))

    def test_the_rate_counts_lists_of_the_whole_server(self):
        clock = [1000.0]
        self.patch(patch.object(commands, "monotonic", lambda: clock[0]))
        self.httpd.commands._started = commands.deque(maxlen=3)
        first = self.prepared()
        self.assertEqual(self.prepared(), first)  # Asking again starts nothing.
        self.discard()
        self.assertRefused(self.post(self.body(number=1)), 429, "rate")
        for number in (1, 2):
            clock[0] += 2
            self.prepared(number=number)
            self.discard(number)
        clock[0] += 2
        self.assertRefused(self.post(self.body(number=3)), 429, "rate")
        clock[0] += 600
        self.prepared(number=3)


@unittest.skipUnless((MAP / "confirm.py").is_file(), "the terminal side is not in this checkout")
class WithTheTerminal(Case):
    """The files as both sides really write them. confirm.py runs without its proof and its word: the
    commands go to a stand-in for teamctl."""

    def confirm(self, *arguments, plan=""):
        start = ("import sys; sys.path.insert(0, sys.argv.pop(1)); import confirm;"
                 " confirm.PS = sys.argv.pop(1); sys.exit(confirm.main(sys.argv[1:]))")
        return subprocess.run([sys.executable, "-B", "-c", start, str(MAP), commands.PS, *arguments], input=plan.encode(),
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE)

    def test_a_list_is_taken_run_and_shown(self):
        teamctl = self.root / "teamctl"
        teamctl.write_text(f'#!/bin/sh\necho "$*" >> "{self.root}/ran"\ncat >> "{self.root}/ran"\n')
        teamctl.chmod(0o755)
        gone = self.harbor.block()
        self.prepared(self.item(), self.item(gone))
        self.harbor.set(gone, "closed", "2026-12-29T12:00:00Z")
        taken = self.confirm("take", str(self.data), f"{0:022d}", str(os.getpid()))
        self.assertEqual(taken.returncode, 0, taken.stderr)
        count, _, plan = taken.stdout.decode().partition("\n")
        self.assertEqual(count, "1")
        found = self.lists()["waiting"]
        self.assertEqual((found["state"], [item["state"] for item in found["items"]]), ("taken", ["waiting", "skipped"]))
        self.assertRefused(self.discard(), 409, "taken")
        ran = self.confirm("run", str(self.data), str(teamctl), plan=plan)
        self.assertEqual(ran.returncode, 0, ran.stderr)
        self.assertIn(f"--task {self.task} --if-mark {self.harbor.mark(self.task)}", (self.root / "ran").read_text())
        found = self.lists()
        self.assertIsNone(found["waiting"])
        self.assertEqual((found["recent"][0]["state"], [item["state"] for item in found["recent"][0]["items"]]),
                         ("finished", ["done", "skipped"]))

    def test_a_refused_word(self):
        self.prepared()
        plan = self.confirm("take", str(self.data), f"{0:022d}", str(os.getpid())).stdout.decode().partition("\n")[2]
        self.assertEqual(self.confirm("end", str(self.data), "refused", plan=plan).returncode, 0)
        found = self.lists()["recent"][0]
        self.assertEqual((found["state"], found["items"][0]["state"]), ("refused", "not_run"))


if __name__ == "__main__":
    unittest.main(verbosity=1)
PY

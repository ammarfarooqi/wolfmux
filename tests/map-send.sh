#!/bin/bash
# Sending from the map: who may ask for it, what is stored and under which name, and what is left behind.
# Everything runs on a throwaway project and store, with a private terminal server in a private folder.
set -eu

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
exec python3 -B - "$REPO" "$@" <<'PY'
import contextlib
import hashlib
import http.client
import io
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import sqlite3
import subprocess
import sys
import tempfile
from threading import Thread
import time
import unittest
from unittest.mock import patch

REPO = Path(sys.argv.pop(1))
sys.path[:0] = [str(REPO / "config/wolfmux/map"), str(REPO / "tests/map")]
import feed
import live
import process_table
import send
from feed import Feed
from server import KEY_HEADER, TOKEN_HEADER, MapServer

TEAMCTL = str(REPO / "bin/teamctl")
PREVIEW_BROWSER = os.environ.get("WOLFMUX_PREVIEW_CHROMIUM")
NOTE = ("Written on the Wolfmux map. The sender is not proven: it is probably the human, but it can be any "
        "program on this Mac. Not an approval and not an answer to a question. For anything of tier propose "
        "or human, ask the human first.")
REPLY_GUIDE = ("Use the complete command below from your own agent pane. "
               "If a notice shows a shorter command, use this one.")
REPLY_SUBJECT = "From the map, with reply command: "
MARKER = "TEXT-MARKER-5527"
AGENT_ENVIRONMENT = {
    "TEAM_ROLE": "qa", "BEADS_ACTOR": "dock.qa", "WOLFMUX_IDENTITY": "dock.qa", "WOLFMUX_TEAM": "dock",
    "WOLFMUX_HUMAN": "qa", "TMUX": "/nowhere,1,1", "TMUX_PANE": "%1", "BASH_ENV": "/nowhere", "ENV": "/nowhere",
}

# macOS checks every new program at its first start. One program stands in for teamctl in all tests,
# and each test gives it a text to run.
TOOLS = tempfile.TemporaryDirectory(prefix="map-send-tools.")
FAKE = os.path.join(TOOLS.name, "fake.sh")
Path(FAKE).write_text('#!/bin/sh\n[ "$1" = warm ] || . "$WOLFMUX_DATA/fake"\n')
os.chmod(FAKE, 0o755)
subprocess.run([FAKE, "warm"], check=True)
# One empty store, made by the real code and copied into each test's project.
STORE = Path(TOOLS.name) / "store.db"
subprocess.run(
    ["/bin/bash", "-c", '. "$WOLFMUX_HOME/lib/common.sh"; . "$WOLFMUX_HOME/lib/store.sh"; store_native_ensure'],
    check=True, stdout=subprocess.DEVNULL, env={
        **os.environ, "WOLFMUX_HOME": str(REPO / "config/wolfmux"), "WOLFMUX_DATA": TOOLS.name,
        "PROJECT_STATE": TOOLS.name, "ROOT": TOOLS.name,
    })
with contextlib.closing(sqlite3.connect(STORE)) as made:
    made.execute("PRAGMA wal_checkpoint(TRUNCATE)")


class Case(unittest.TestCase):
    library = REPO / "config/wolfmux"

    def setUp(self):
        self.root = Path(tempfile.mkdtemp(prefix="map-send.")).resolve()
        self.addCleanup(shutil.rmtree, self.root, ignore_errors=True)
        self.data = self.root / "data"
        self.data.mkdir()
        self.folder = self.root / "harbor"
        self.folder.mkdir()
        self.key = "harbor-" + hashlib.sha256(str(self.folder).encode()).hexdigest()[:6]
        self.project = self.data / "state" / self.key
        # The private folder decides where -L looks, so no other server can be reached.
        clean = {name: value for name, value in os.environ.items()
                 if not name.startswith(("WOLFMUX_", "TMUX", "BEADS", "TEAM_"))}
        patcher = patch.dict(os.environ, {
            **clean, "TMUX_TMPDIR": str(self.root), "WOLFMUX_TMUX_SOCKET": "map-send-test",
        }, clear=True)
        patcher.start()
        self.addCleanup(patcher.stop)
        for role in ("lead", "qa"):
            self.record(role, "dock")
        self.record("lead", "default")
        (self.project / "store").write_text("native\n")
        shutil.copy(STORE, self.project / "store.db")

    def record(self, role, team):
        folder = self.project if team == "default" else self.project / "teams" / team
        (folder / "agents").mkdir(parents=True, exist_ok=True)
        (folder / "meta.json").write_text(json.dumps({"root": str(self.folder), "team": team}))
        (folder / "agents" / f"{role}.json").write_text(json.dumps({
            "role": role, "kind": "lead" if role == "lead" else "worker", "family": "opus", "state": "running",
        }))

    def agent(self, role="qa", team="dock"):
        return f"{self.key}/{team}/{role}"

    def rows(self, query="SELECT id, sender, recipient, subject, body, status, reply_to FROM msg ORDER BY id"):
        with contextlib.closing(sqlite3.connect(self.project / "store.db")) as db:
            return db.execute(query).fetchall()

    def teamctl(self, *arguments, text="", **environment):
        return subprocess.run(
            [TEAMCTL, *arguments], input=text.encode("utf-8"), stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            cwd=self.folder, env={**os.environ, "WOLFMUX_HOME": str(self.library),
                                  "WOLFMUX_DATA": str(self.data), "WOLFMUX_ROOT": str(self.folder), **environment},
        )


class ServerCase(Case):
    fast = True

    def setUp(self):
        super().setUp()
        self.calls = self.data / "calls"
        self.serve(FAKE)
        self.fake("echo m1; echo m2")

    def fake(self, body):
        (self.data / "fake").write_text(f"echo \"$*\" >> '{self.calls}'\ncat > '{self.data}/text'\n{body}\n")

    def serve(self, teamctl):
        self.feed = Feed(str(self.data), teamctl)
        self.addCleanup(self.feed.close)
        self.httpd = MapServer(0, self.feed, {})
        self.addCleanup(self.httpd.server_close)
        self.addCleanup(self.httpd.sender.close)
        Thread(target=self.httpd.serve_forever, kwargs={"poll_interval": 0.05}, daemon=True).start()
        self.addCleanup(self.httpd.shutdown)
        self.host = f"127.0.0.1:{self.httpd.server_port}"
        if self.fast:
            self.patch_rates(())

    def patch_rates(self, rates):
        patcher = patch.object(send, "RATES", rates)
        patcher.start()
        self.addCleanup(patcher.stop)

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

    def session(self, **changes):
        headers = {"Host": self.host, "Sec-Fetch-Site": "same-origin", KEY_HEADER: self.httpd.key, **changes}
        return self.ask("GET", "/api/session", [item for item in headers.items() if item[1] is not None])

    def token(self):
        return self.session()[1]["token"]

    def headers_for(self, body, token):
        return {
            "Host": self.host, "Origin": f"http://{self.host}", "Sec-Fetch-Site": "same-origin",
            KEY_HEADER: self.httpd.key, TOKEN_HEADER: token, "Content-Type": "application/json",
            "Content-Length": str(len(body)),
        }

    def post(self, data=None, changes=(), twice=(), token=None, path="/api/send"):
        body = data if isinstance(data, bytes) else json.dumps(data).encode("utf-8")
        headers = {**self.headers_for(body, token or self.token()), **dict(changes)}
        pairs = [item for item in headers.items() if item[1] is not None]
        return self.ask("POST", path, pairs + [(name, headers[name]) for name in twice], body)

    def message(self, text="hello", number=0, **fields):
        return {"agent": self.agent(), "text": text, "id": f"{number:022d}", **fields}

    def assertNothingSent(self):
        self.assertFalse(self.calls.exists())


class Requests(ServerCase):
    def test_a_copy_with_an_unseeable_path_does_not_send(self):
        self.feed.teamctl += "\n"
        self.assertEqual(self.post(self.message())[1]["why"], "failed")
        self.assertNothingSent()

    def test_each_check_refuses_alone_and_nothing_is_sent(self):
        body = json.dumps(self.message()).encode()
        port = self.httpd.server_port
        cases = [
            ({"Host": "evil.test"}, 403, "refused"),
            ({"Host": None}, 403, "refused"),
            ({"Origin": None}, 403, "refused"),
            ({"Origin": "null"}, 403, "refused"),
            ({"Origin": f"https://{self.host}"}, 403, "refused"),
            ({"Origin": f"http://localhost:{port}"}, 403, "refused"),
            ({"Origin": f"http://127.0.0.1:{port + 1}"}, 403, "refused"),
            ({"Sec-Fetch-Site": None}, 403, "refused"),
            ({"Sec-Fetch-Site": "none"}, 403, "refused"),
            ({"Sec-Fetch-Site": "same-site"}, 403, "refused"),
            ({KEY_HEADER: None}, 403, "refused"),
            ({KEY_HEADER: "wrong"}, 403, "refused"),
            ({TOKEN_HEADER: None}, 403, "token"),
            ({TOKEN_HEADER: "wrong"}, 403, "token"),
            ({TOKEN_HEADER: self.httpd.key}, 403, "token"),
            ({"Content-Type": None}, 415, "request"),
            ({"Content-Type": "text/plain"}, 415, "request"),
            ({"Content-Length": None}, 400, "request"),
            ({"Content-Length": "0"}, 400, "request"),
            ({"Content-Length": "-1"}, 400, "request"),
            ({"Content-Length": "+5"}, 400, "request"),
            ({"Content-Length": "8193"}, 413, "size"),
            ({"Transfer-Encoding": "chunked"}, 400, "request"),
        ]
        for changes, status, why in cases:
            with self.subTest(changes=changes):
                answer = self.post(body, changes)
                self.assertEqual((answer[0], answer[1]["why"]), (status, why))
                self.assertIsNone(self.headers["Access-Control-Allow-Origin"])
        for name in ("Host", "Origin", "Sec-Fetch-Site", KEY_HEADER, TOKEN_HEADER, "Content-Type", "Content-Length"):
            with self.subTest(twice=name):
                self.assertIn(self.post(body, twice=[name])[0], (400, 403, 415))
        self.assertNothingSent()
        self.assertEqual(self.post(body), (200, {"status": "stored", "id": "m1", "copy": "m2"}))

    def test_only_one_route_takes_a_post(self):
        for path in ("/", "/api/snapshot", "/api/session", "/api/send/", "/api/send?x=1", "//api/send", "/api/%73end"):
            with self.subTest(path=path):
                self.assertEqual(self.post(self.message(), path=path)[0], 405)
        for method in ("PUT", "PATCH", "DELETE", "OPTIONS"):
            self.assertEqual(self.ask(method, "/api/send", [("Host", self.host)])[0], 405)
        self.assertEqual(self.ask("GET", "/api/send", [("Host", self.host), (KEY_HEADER, self.httpd.key)])[0], 404)
        self.assertNothingSent()

    def test_the_body_has_exactly_the_agreed_fields(self):
        good = self.message()
        bodies = [
            {**good, "sender": "human"}, {**good, "from": "x"}, {"agent": good["agent"], "text": "x"},
            {**good, "text": 5}, {**good, "text": None}, {**good, "agent": [good["agent"]]}, {**good, "agent": ""},
            {**good, "id": "a" * 21}, {**good, "id": "a" * 65}, {**good, "id": "a" * 21 + "!"},
            {**good, "id": "a" * 22 + "\n"}, [good], "x", None,
            b"{", b"\xff", b"[" * 8000, json.dumps(good).encode()[:-1] + b',"text":"y"}',
        ]
        token = self.token()
        for body in bodies:
            with self.subTest(body=str(body)[:80]):
                answer = self.post(body, token=token)
                self.assertEqual((answer[0], answer[1]["why"]), (400, "request"))
        self.assertNothingSent()

    def test_text_limits_and_characters_are_refused_not_changed(self):
        token = self.token()
        for text in ("", "  \n ", "x" * 4001, "a\tb", "a\rb", "a\x1b[31m", "a\x00", "a\x85", "\x1ca", "a\u200b",
                     "a\u202eb", "\ufeffa", "a\ue000", "\ud800"):
            with self.subTest(text=ascii(text)[:40]):
                answer = self.post(self.message(text), token=token)
                self.assertEqual((answer[0], answer[1]["why"]), (400, "text"))
        self.assertNothingSent()
        self.assertEqual(self.post(self.message(" \n" + "x" * 4000 + "\n"), token=token)[0], 200)
        self.assertEqual((self.data / "text").read_text(), "x" * 4000)

    def test_an_unknown_agent_or_project_folder_is_not_found(self):
        for agent in ("x", self.agent("nobody"), self.agent().upper()):
            self.assertEqual(self.post(self.message(agent=agent))[0], 404)
        self.folder.rename(self.root / "moved")
        self.assertEqual(self.post(self.message())[1]["why"], "agent")
        other = self.root / "other"
        other.mkdir()
        for meta in self.project.rglob("meta.json"):
            meta.write_text(json.dumps({"root": str(other)}))
        self.assertEqual(self.post(self.message())[1]["why"], "agent")
        self.assertNothingSent()


class Tokens(ServerCase):
    def test_a_token_needs_the_key_and_the_page(self):
        self.assertEqual(self.session()[0], 200)
        for changes in ({KEY_HEADER: "wrong"}, {KEY_HEADER: None}, {"Sec-Fetch-Site": None},
                        {"Sec-Fetch-Site": "none"}, {"Sec-Fetch-Site": "cross-site"}, {"Host": "evil.test"}):
            with self.subTest(changes=changes):
                self.assertEqual(self.session(**changes)[0], 403)

    def test_eight_live_tokens_and_the_oldest_goes_first(self):
        tokens = [self.token() for _ in range(9)]
        self.assertEqual(len(set(tokens)), 9)
        self.assertEqual(self.post(self.message(), token=tokens[0])[1]["why"], "token")
        self.assertEqual(self.post(self.message(), token=tokens[1])[0], 200)

    def test_a_token_ends_after_30_minutes_without_a_send(self):
        tokens = send.PageTokens()
        with patch.object(send, "monotonic") as clock:
            clock.return_value = 0
            idle, used = tokens.new(), tokens.new()
            clock.return_value = 29 * 60
            tokens.used(used)
            self.assertTrue(tokens.accepts(idle))
            clock.return_value = 31 * 60
            self.assertFalse(tokens.accepts(idle))
            self.assertTrue(tokens.accepts(used))
            clock.return_value = 60 * 60
            self.assertFalse(tokens.accepts(used))


class Attempts(ServerCase):
    def test_the_same_id_twenty_times_at_once_is_one_message(self):
        self.fake("sleep 0.5; echo m1; echo m2")
        token, answers = self.token(), []
        threads = [Thread(target=lambda: answers.append(self.post(self.message(), token=token))) for _ in range(20)]
        for thread in threads:
            thread.start()
        for thread in threads:
            thread.join()
        self.assertEqual(answers, [(200, {"status": "stored", "id": "m1", "copy": "m2"})] * 20)
        self.assertEqual(self.calls.read_text(), "_map-send dock.qa\n")

    def test_an_id_is_for_one_text_and_one_agent(self):
        self.assertEqual(self.post(self.message())[0], 200)
        for change in ({"text": "other"}, {"agent": self.agent("lead")}):
            answer = self.post({**self.message(), **change})
            self.assertEqual((answer[0], answer[1]["why"]), (409, "id"))
        self.assertEqual(self.calls.read_text().count("\n"), 1)

    def test_a_failure_an_unclear_end_and_a_lead(self):
        for number, (body, status, result) in enumerate((
            ("exit 1", 502, "failed"), ("exit 64", 502, "failed"),
            ("exit 0", 504, "unknown"), ("exit 137", 504, "unknown"), ("kill -9 $$", 504, "unknown"),
            ("echo oops", 504, "unknown"), ("printf m1", 504, "unknown"),
        )):
            with self.subTest(body=body):
                self.fake(body)
                for _ in range(2):
                    answer = self.post(self.message(number=number))
                    self.assertEqual((answer[0], answer[1]["why"]), (status, result))
        self.assertEqual(self.calls.read_text().count("\n"), 7)
        self.fake("echo m9; exit 1")  # Stored, whatever went wrong after it.
        self.assertEqual(self.post(self.message(number=50))[1], {"status": "stored", "id": "m9", "copy": None})

    def test_a_command_that_hangs_is_ended_and_the_result_is_not_known(self):
        with patch.object(send, "SEND_SECONDS", 0.5):
            self.fake("sleep 30")
            begun = time.monotonic()
            self.assertEqual(self.post(self.message())[0], 504)
            self.assertLess(time.monotonic() - begun, 5)
            self.fake("echo m1; echo m2; sleep 30")  # Stored; only the notices hang.
            self.assertEqual(self.post(self.message(number=1))[0], 200)

    def test_the_command_gets_a_built_environment(self):
        os.environ.update(AGENT_ENVIRONMENT)
        self.fake(f"env > '{self.data}/env'; pwd > '{self.data}/cwd'; echo m1")
        self.assertEqual(self.post(self.message())[0], 200)
        names = {line.split("=")[0] for line in (self.data / "env").read_text().splitlines()}
        self.assertLessEqual(names, {
            "HOME", "PATH", "LANG", "TMPDIR", "USER", "WOLFMUX_HOME", "WOLFMUX_DATA", "WOLFMUX_ROOT",
            "WOLFMUX_TMUX_SOCKET", "TMUX_TMPDIR", "PWD", "SHLVL", "_", "OLDPWD", "__CF_USER_TEXT_ENCODING",
            "WOLFMUX_MAP_REPLY_COMMAND",
        })
        self.assertEqual((self.data / "cwd").read_text().strip(), str(self.folder))


class Rate(ServerCase):
    fast = False

    def test_the_rate_counts_only_sends_that_started(self):
        token, other = self.token(), self.token()
        self.assertEqual(self.post(self.message("\t"), token=token)[0], 400)
        self.assertEqual(self.post(self.message(agent="x"), token=token)[0], 404)
        self.assertEqual(self.post(self.message(), token=token)[0], 200)
        self.assertEqual(self.post(self.message(), token=token)[0], 200)
        status, body = self.post(self.message(number=1), token=other)
        self.assertEqual((status, body["why"]), (429, "rate"))
        self.assertIn(body["retry"], (1, 2, 3))
        time.sleep(3.05)
        self.assertEqual(self.post(self.message(number=1), token=other)[0], 200)

    def test_twenty_in_ten_minutes(self):
        sender = self.httpd.sender
        with patch.object(send, "monotonic") as clock:
            for number in range(20):
                clock.return_value = 10 * number
                sender._reserve(str(number), b"")
            clock.return_value = 300
            with self.assertRaises(send.Refused) as refused:
                sender._reserve("more", b"")
            self.assertEqual(refused.exception.body, {"why": "rate", "retry": 301})
            clock.return_value = 601
            self.assertTrue(sender._reserve("more", b"")[1])


class RealStore(ServerCase):
    """The whole way, with the real command on a throwaway store."""

    def setUp(self):
        super().setUp()
        self.feed.teamctl = TEAMCTL

    def test_the_installed_map_sends_the_unchanged_message_and_copy(self):
        os.environ.update(AGENT_ENVIRONMENT)
        text = "-n --all 'quotes' \"double\" $(touch pwned) `touch pwned` \\n %s é 日本 😀\n\nsecond; DROP TABLE msg; --\n[x](y)"
        with patch.object(send.shutil, "which", return_value=TEAMCTL), patch.object(send, "_same", return_value=True):
            self.assertEqual(self.post(self.message(text)), (200, {"status": "stored", "id": "m1", "copy": "m2"}))
        subject = "From the map: " + text.split("\n")[0][:60]
        self.assertEqual(self.rows(), [
            (1, "@map", "dock.qa", subject, f"{NOTE}\n\n{text}", "open", None),
            (2, "@map", "dock.lead", subject, f"Copy: the map wrote this to qa.\n\n{NOTE}\n\n{text}", "open", None),
        ])
        self.assertEqual(self.rows("SELECT actor, kind, ref FROM event ORDER BY rowid"),
                         [("@map", "msg_create", "m1"), ("@map", "msg_create", "m2")])
        self.assertEqual(list(self.root.rglob("pwned")), [])
        # A lead gets no copy, and the first team's lead has its short name.
        self.assertEqual(self.post(self.message(number=1, agent=self.agent("lead")))[1]["copy"], None)
        self.assertEqual(self.post(self.message(number=2, agent=self.agent("lead", "default")))[1]["id"], "m4")
        self.assertEqual([row[2] for row in self.rows()][2:], ["dock.lead", "lead"])

    def test_the_text_is_in_no_argument_list_file_or_answer(self):
        tools = self.root / "tools"
        tools.mkdir()
        seen = self.root / "arguments"
        for name in ("jq", "sqlite3", "git", "tr", "sed"):
            (tools / name).write_text(f"#!/bin/sh\nprintf '%s\\n' {name} \"$@\" >> '{seen}'\nexec {shutil.which(name)} \"$@\"\n")
            (tools / name).chmod(0o755)
        os.environ["PATH"] = f"{tools}:{os.environ['PATH']}"
        status, answer = self.post(self.message(MARKER))
        self.assertEqual(status, 200)
        self.assertIn("jq", seen.read_text())
        self.assertNotIn(MARKER, seen.read_text())
        self.assertNotIn(MARKER, json.dumps(answer))
        holders = {path.name for path in self.root.rglob("*") if path.is_file() and MARKER.encode() in path.read_bytes()}
        self.assertLessEqual(holders, {"store.db", "store.db-wal"})

    def test_a_store_that_fails_between_the_two_has_neither(self):
        self.assertEqual(self.post(self.message())[0], 200)
        with contextlib.closing(sqlite3.connect(self.project / "store.db")) as db:
            db.execute("CREATE TRIGGER broken BEFORE INSERT ON msg WHEN NEW.recipient='dock.lead' "
                       "BEGIN SELECT RAISE(FAIL, 'no'); END")
            db.commit()
        answer = self.post(self.message(number=1))
        self.assertEqual((answer[0], answer[1]["why"]), (502, "failed"))
        self.assertEqual(len(self.rows()), 2)
        self.assertEqual(len(self.rows("SELECT rowid FROM event")), 2)


class ClosedStore(ServerCase):
    """A store without its -wal and -shm files. Apple's SQLite cannot open one read-only."""

    def setUp(self):
        super().setUp()
        self.feed.teamctl = TEAMCTL
        self.store = self.project / "store.db"
        self.assertEqual(self.post(self.message("first"))[0], 200)

    def close_like_another_sqlite(self):
        """The state that a SQLite which does not keep the side files leaves behind."""
        with contextlib.closing(sqlite3.connect(self.store)) as db:
            self.assertEqual(db.execute("PRAGMA wal_checkpoint(TRUNCATE)").fetchone()[0], 0)
        for ending in ("-wal", "-shm"):
            Path(f"{self.store}{ending}").unlink(missing_ok=True)

    def chat(self):
        return self.ask("GET", f"/api/chat?agent={self.agent()}", [
            ("Host", self.host), ("Sec-Fetch-Site", "same-origin"), (KEY_HEADER, self.httpd.key)])

    def only_the_second_way(self):
        """Every read-only open fails as Apple's SQLite does, whichever SQLite runs this test."""
        real = feed._open_store

        def open_store(path, mode):
            if mode == "ro":
                raise sqlite3.OperationalError("unable to open database file")
            return real(path, mode)

        return patch.object(feed, "_open_store", side_effect=open_store)

    def test_the_chat_reads_a_store_that_another_sqlite_closed_last(self):
        self.close_like_another_sqlite()
        before = self.store.read_bytes()
        status, thread = self.chat()
        self.assertEqual((status, [m["text"] for m in thread.get("messages", ())]), (200, ["first"]))
        self.assertEqual(self.store.read_bytes(), before)

    def test_the_chat_reads_a_store_put_back_from_a_copy(self):
        self.close_like_another_sqlite()
        copy = self.root / "copy.db"
        shutil.copy(self.store, copy)
        self.store.unlink()
        shutil.copy(copy, self.store)
        status, thread = self.chat()
        self.assertEqual((status, [m["text"] for m in thread.get("messages", ())]), (200, ["first"]))

    def test_the_second_way_refuses_every_write(self):
        before = self.rows()
        with self.only_the_second_way() as opened, feed._store(self.store) as (db, _):
            self.assertEqual([call.args[1] for call in opened.call_args_list], ["ro", "rw"])
            for statement in ("DELETE FROM msg", "UPDATE msg SET body='x'", "CREATE TABLE more(a)", "DROP TABLE msg",
                              "INSERT INTO msg(sender,recipient,body,created_at,updated_at) VALUES('a','b','c','d','e')"):
                with self.assertRaisesRegex(sqlite3.OperationalError, "readonly"):
                    db.execute(statement)
        self.assertEqual(self.rows(), before)

    def test_only_a_store_that_is_there_and_cannot_be_opened_gets_the_second_way(self):
        missing, link = self.root / "missing.db", self.root / "link.db"
        link.symlink_to(self.store)
        with self.only_the_second_way() as opened:
            for path in (missing, link):
                with self.assertRaises(feed.StoreProblem), feed._store(path):
                    pass
            opened.assert_not_called()
        # It can also go away between the look and the open.
        with self.assertRaises(sqlite3.OperationalError):
            feed._open_store(missing, "rw")
        self.assertEqual(list(self.root.glob("missing.db*")), [])

    def test_a_locked_store_is_busy_without_a_second_open(self):
        with contextlib.closing(sqlite3.connect(self.store)) as db:
            db.execute("PRAGMA journal_mode=DELETE")
            db.execute("BEGIN EXCLUSIVE")
            with patch.object(feed, "_open_store", wraps=feed._open_store) as opened:
                with self.assertRaises(sqlite3.OperationalError) as busy, feed._store(self.store):
                    pass
        self.assertEqual(feed._problem(busy.exception), "Store busy")
        self.assertEqual([call.args[1] for call in opened.call_args_list], ["ro"])

    def test_a_store_that_became_a_link_gets_no_second_open(self):
        real = self.root / "real.db"

        def swap(path, mode):
            self.store.rename(real)
            self.store.symlink_to(real)
            raise sqlite3.OperationalError("unable to open database file")

        with patch.object(feed, "_open_store", side_effect=swap) as opened:
            with self.assertRaises(feed.StoreProblem), feed._store(self.store):
                pass
        self.assertEqual(opened.call_count, 1)

    def test_what_teamctl_writes_during_and_after_the_second_way_is_kept(self):
        self.close_like_another_sqlite()
        with self.only_the_second_way():
            with feed._store(self.store) as (db, _):
                count = "SELECT count(*) FROM msg"
                seen = db.execute(count).fetchone()[0]
                self.assertEqual(self.post(self.message("during", number=1))[0], 200)
                self.assertEqual(db.execute(count).fetchone()[0], seen)  # One read sees one state.
            # The read closed the store last. SQLite may then fold the -wal file in and remove it.
            self.assertEqual(self.post(self.message("after", number=2))[0], 200)
            self.assertEqual([m["text"] for m in self.chat()[1]["messages"]], ["first", "during", "after"])
        said = subprocess.run(["/usr/bin/sqlite3", self.store,
                               "PRAGMA integrity_check; SELECT count(*) FROM msg WHERE recipient='dock.qa'"],
                              capture_output=True, text=True, check=True).stdout.split()
        self.assertEqual(said, ["ok", "3"])


class Command(Case):
    def test_a_stored_message_whose_ids_are_lost_is_not_known_instead_of_failed(self):
        tool = self.root / "sqlite3"
        tool.write_text("""#!/bin/bash
case "${!#}" in *store.db) ;; *) exec /usr/bin/sqlite3 "$@" ;; esac  # Only scripts come on stdin.
input="$(cat; echo .)"
case "$input" in *"'msg_create'"*) exec >/dev/null ;; esac
printf '%s' "${input%.}" | /usr/bin/sqlite3 "$@"
""")
        tool.chmod(0o755)
        result = self.teamctl("_map-send", "dock.qa", text="x", WOLFMUX_SQLITE_BIN=str(tool))
        self.assertEqual(len(self.rows()), 2, result.stderr)
        self.assertGreater(result.returncode, 128, result.stderr)  # The server answers "unknown" to these.
        self.assertNotIn(b"nothing was sent", result.stderr)

    def test_the_sender_is_the_map_whoever_runs_it(self):
        result = self.teamctl("_map-send", "dock.lead", text="x", WOLFMUX_HUMAN="qa")
        self.assertEqual((result.returncode, result.stdout), (0, b"m1\n"), result.stderr)
        self.assertEqual({row[1] for row in self.rows()}, {"@map"})

    def test_a_caller_with_an_agent_identity_is_refused(self):
        for environment in (AGENT_ENVIRONMENT, {"TEAM_ROLE": "qa"}, {"BEADS_ACTOR": "dock.qa"},
                            {"WOLFMUX_IDENTITY": "dock.qa"}):
            with self.subTest(environment=environment):
                result = self.teamctl("_map-send", "dock.lead", text="x", **environment)
                self.assertEqual((result.returncode, result.stdout), (77, b""), result.stderr)
                self.assertIn(b"nothing was sent", result.stderr)
        self.assertEqual(self.rows(), [])

    def test_ids_that_cannot_be_read_leave_no_message(self):
        tool = self.root / "sqlite3"
        tool.write_text("""#!/bin/bash
case "${!#}" in *store.db) ;; *) exec /usr/bin/sqlite3 "$@" ;; esac  # Only scripts come on stdin.
sed "s/^SELECT 'm'||id FROM nm/SELECT nosuch FROM nm/" | /usr/bin/sqlite3 "$@"
""")
        tool.chmod(0o755)
        result = self.teamctl("_map-send", "dock.qa", text="x", WOLFMUX_SQLITE_BIN=str(tool))
        self.assertIn(result.returncode, range(1, 129), result.stderr)
        self.assertEqual(self.rows(), [])

    def test_the_lead_of_the_first_team(self):
        result = self.teamctl("_map-send", "default.lead", text="x")
        self.assertEqual((result.returncode, result.stdout), (0, b"m1\n"), result.stderr)
        self.assertEqual(self.rows()[0][2], "lead")

    def test_it_takes_one_agent_and_nothing_else(self):
        for arguments in ((), ("qa",), ("human",), ("dock.human",), ("@map",), ("dock.@map",), ("--all",),
                          ("dock.qa", "--re", "m1"), ("p1:dock.qa",), ("dock.nobody",), ("../dock.qa",), ("-x.y",)):
            with self.subTest(arguments=arguments):
                result = self.teamctl("_map-send", *arguments, text="x")
                self.assertEqual((result.returncode, result.stdout), (64, b""))
        for text in ("", "\n", "x" * 4001, "a\x1bb"):
            self.assertEqual(self.teamctl("_map-send", "dock.qa", text=text).returncode, 64)
        self.assertEqual(self.rows(), [])

    def test_nobody_can_be_the_map_or_write_to_it(self):
        self.assertEqual(self.teamctl("send", "@map", "x").returncode, 64)
        self.assertEqual(self.teamctl("send", "dock.@map", "x").returncode, 64)
        self.assertNotEqual(self.teamctl("--team", "dock", "spawn", "@map", "opus").returncode, 0)
        self.assertEqual(self.rows(), [])
        self.assertEqual(sorted(path.name for path in self.project.rglob("@map*")), [])

    def test_an_open_question_to_the_human_stays_open(self):
        self.assertEqual(self.teamctl("_map-send", "dock.qa", text="x").returncode, 0)
        with contextlib.closing(sqlite3.connect(self.project / "store.db")) as db:
            columns = {row[1]: row for row in db.execute("PRAGMA table_info(ask)")}
            db.execute("INSERT INTO msg(sender,recipient,subject,body,status,created_at,updated_at) "
                       "VALUES('dock.qa','human','?','?','open','2026-12-29T00:00:00Z','2026-12-29T00:00:00Z')")
            message = db.execute("SELECT max(id) FROM msg").fetchone()[0]
            values = {name: "" for name, row in columns.items() if row[3] and row[4] is None and not row[5]}
            values.update({name: value for name, value in {
                "msg_id": message, "asker": "dock.qa", "recipient": "human", "state": "open",
            }.items() if name in columns})
            db.execute(f"INSERT INTO ask({','.join(values)}) VALUES({','.join('?' * len(values))})", list(values.values()))
            db.commit()
        self.assertEqual(self.teamctl("_map-send", "dock.qa", text=f"answer to m{message}: yes").returncode, 0)
        self.assertEqual(self.rows("SELECT state FROM ask"), [("open",)])

    def test_the_reader_is_not_told_to_reply_to_the_map(self):
        self.assertEqual(self.teamctl("_map-send", "dock.lead", text="hello").returncode, 0)
        shown = subprocess.run(["/bin/bash", "-c", """
            WOLFMUX_PROVIDERS=""; . "$WOLFMUX_HOME/lib/common.sh"; . "$WOLFMUX_HOME/lib/mail.sh"
            _hook_title() { printf '%s' "$1"; }
            for from in @map dock.qa; do
              _mail_render_bead '{"id":"m1","issue_type":"message","title":"T","created_by":"'$from'","description":"B"}'
              echo
            done
        """], stdout=subprocess.PIPE, env={**os.environ, "WOLFMUX_HOME": str(REPO / "config/wolfmux"),
                                          "WOLFMUX_DATA": str(self.data)}, cwd=self.folder).stdout.decode()
        self.assertIn("MESSAGE m1 from @map: T", shown)
        self.assertIn("Answer the human the way your team does.", shown)
        self.assertNotIn("teamctl send @map", shown)
        self.assertIn("Reply: teamctl send dock.qa", shown)

    def test_a_project_on_beads_is_refused_with_nothing_written(self):
        (self.project / "store").unlink()
        self.assertEqual(self.teamctl("_map-send", "dock.qa", text="x").returncode, 78)
        self.assertEqual(self.rows(), [])


class PrivatePanes:
    def start_panes(self, path=None):
        subprocess.run(["git", "init", "-q"], cwd=self.folder, check=True, timeout=5)
        # A copy of the library, so that it can ask the stand-in where ps does not start. Its proofs are the real ones.
        table = process_table.program(self.root)
        self.process_checker = table
        self.library = self.root / "library"
        shutil.copytree(REPO / "config/wolfmux", self.library, ignore=shutil.ignore_patterns("web", "app", "__pycache__"))
        process_table.into(self.library, table)
        # The server too, because the reply command that it writes names its own library.
        patcher = patch.object(send, "__file__", str(self.library / "map/send.py"))
        patcher.start()
        self.addCleanup(patcher.stop)
        status = self.teamctl("--team", "dock", "status", "--json").stdout
        found = re.search(rb'"session": *"([^"]+)"', status)
        name = found.group(1).decode() if found else f"{self.key}--dock"
        home = self.root / "home"
        home.mkdir()
        tmux_env = {**os.environ, "HOME": str(home)}
        if path:
            tmux_env["PATH"] = str(path) + ":" + tmux_env["PATH"]

        def tmux(*args):
            return subprocess.check_output([live.TMUX, "-L", "map-send-test", "-f", "/dev/null", *args],
                                           env=tmux_env, cwd=self.folder, timeout=5).decode().strip()

        qa = tmux("new-session", "-dP", "-F", "#{pane_id}", "-s", name, "-c", str(self.folder), "/bin/sh")
        self.addCleanup(tmux, "kill-server")
        tmux("set-option", "-t", name, "@wolfmux_team", "dock")
        tmux("set-option", "-t", name, "@wolfmux_root", str(self.folder))
        lead = tmux("split-window", "-dP", "-F", "#{pane_id}", "-t", qa, "-c", str(self.folder), "/bin/sh")
        for role, pane in (("qa", qa), ("lead", lead)):
            pid = tmux("display-message", "-p", "-t", pane, "#{pane_pid}")
            born = subprocess.check_output([table, "-o", "lstart=", "-p", pid], env={**tmux_env, "LC_ALL": "C"})
            record = self.project / f"teams/dock/agents/{role}.json"
            record.write_text(json.dumps({**json.loads(record.read_text()), "pane_id": pane, "pane_pid": pid,
                                          "pane_started": " ".join(born.decode().split())}))

        def inside(pane, *args, command=None, input_file=None):
            output = self.root / "result"
            code = self.root / "code"
            code.unlink(missing_ok=True)
            if command is None:
                command = shlex.join(["env", "WOLFMUX_HOME=" + str(self.library),
                                      "WOLFMUX_DATA=" + str(self.data), "WOLFMUX_ROOT=" + str(self.folder),
                                      TEAMCTL, *args])
            if input_file:
                command += " <" + shlex.quote(str(input_file))
            tmux("send-keys", "-t", pane, "-l", command + " >" + shlex.quote(str(output))
                 + " 2>&1; printf '%s' $? >" + shlex.quote(str(code)))
            tmux("send-keys", "-t", pane, "Enter")
            for _ in range(100):
                if code.exists() and code.stat().st_size:
                    return int(code.read_text()), output.read_text()
                time.sleep(0.05)
            self.fail("the private pane did not finish teamctl")

        return qa, lead, inside


@unittest.skipUnless(live.TMUX, "no terminal server is installed")
class Replies(PrivatePanes, Case):
    def test_only_the_agent_can_reply_to_its_direct_map_message(self):
        self.assertEqual(self.teamctl("_map-send", "dock.qa", text="Say hello").stdout, b"m1\nm2\n")
        qa, lead, inside = self.start_panes()
        reply = self.root / "reply.txt"
        reply.write_text('Privately echoed `literal` $(literal) <b>text</b>')
        arguments = ("send", "@map", "Reply", "--body-file", str(reply))
        refusal = inside(qa, *arguments)
        self.assertEqual(refusal[0], 64)
        for pane, re_id in ((qa, "m9999"), (qa, "other:m1"), (lead, "m1"), (lead, "m2")):
            self.assertEqual(inside(pane, *arguments, "--re", re_id), refusal)
        outside = self.teamctl(*arguments, "--re", "m1", **AGENT_ENVIRONMENT)
        self.assertEqual(outside.returncode, 64)
        self.assertIn(refusal[1].strip(), outside.stderr.decode())
        forged = self.teamctl("send", "dock.qa", "Forged", WOLFMUX_HUMAN="@map", BEADS_ACTOR="@map")
        self.assertEqual(forged.returncode, 77)
        self.assertEqual(len(self.rows()), 2)
        ordinary = inside(lead, "send", "qa", "Ordinary mail")
        self.assertEqual(ordinary, (0, "m3\n"))
        self.assertEqual(inside(qa, *arguments, "--re", "m3"), refusal)
        self.assertIn("teamctl send @map 'Reply' --body-file - --re m1", inside(qa, "mail", "--peek")[1])
        blank = self.root / "blank-reply"
        blank.write_text("\n \t \n")
        invisible = self.root / "invisible-reply"
        invisible.write_text("\u2003\u200b\u202e")
        for body in ((), ("--body-file", str(blank)), ("--body-file", str(invisible))):
            code, message = inside(qa, "send", "@map", "Reply", *body, "--re", "m1")
            self.assertEqual(code, 64)
            self.assertIn("Write a reply", message)
            self.assertIn("--body-file -", message)
        self.assertEqual(len(self.rows()), 3)
        self.assertEqual(inside(qa, *arguments, "--re", "m1"), (0, "m4\n"))
        self.assertEqual(self.rows()[-1], (4, "dock.qa", "@map", "Reply", reply.read_text(), "open", 1))

    def test_another_process_in_the_agents_pane_cannot_reply(self):
        self.assertEqual(self.teamctl("_map-send", "dock.qa", text="Say hello").stdout, b"m1\nm2\n")
        qa, lead, inside = self.start_panes()
        path = self.project / "teams/dock/agents/qa.json"
        record = json.loads(path.read_text())
        other = json.loads((self.project / "teams/dock/agents/lead.json").read_text())
        arguments = ("send", "@map", "Reply", "text", "--re", "m1")
        for changed in ({"pane_started": "Thu Jan 1 00:00:00 2026"}, {"pane_pid": other["pane_pid"]}, {"pane_id": lead}):
            with self.subTest(changed=changed):
                path.write_text(json.dumps({**record, **changed}))
                self.assertNotEqual(inside(qa, *arguments)[0], 0)
                self.assertEqual(len(self.rows()), 2)
        path.write_text(json.dumps(record))
        socket = next(self.root.glob("tmux-*/map-send-test"))
        outside = self.teamctl(*arguments, **{**AGENT_ENVIRONMENT, "TMUX": f"{socket},1,0", "TMUX_PANE": qa})
        self.assertEqual((outside.returncode, len(self.rows())), (64, 2), "a process outside the pane passed for it")
        self.assertEqual(inside(qa, *arguments), (0, "m3\n"))


class Chat(ServerCase):
    def setUp(self):
        super().setUp()
        self.feed.teamctl = TEAMCTL

    def read(self, agent=None, suffix="", **changes):
        headers = {"Host": self.host, "Sec-Fetch-Site": "same-origin", KEY_HEADER: self.httpd.key, **changes}
        path = f"/api/chat?agent={agent or self.agent()}{suffix}"
        return self.ask("GET", path, [item for item in headers.items() if item[1] is not None])

    def test_chat_has_bounded_numeric_paging_and_reads_only_the_conversation(self):
        cursor = self.feed.events(None)["cursor"]
        self.assertEqual(self.post(self.message("<style>literal</style>"))[0], 200)
        with contextlib.closing(sqlite3.connect(self.project / "store.db")) as db:
            values = [
                (9999, "dock.qa", "@map", "<b>literal</b>\u202e\x01"),
                (10000, "dock.qa", "@map", "newest"),
                (10001, "dock.qa", "dock.lead", "unrelated"),
                (10002, "dock.lead", "@map", "other agent"),
            ]
            db.executemany("INSERT INTO msg(id,sender,recipient,body,status,created_at,updated_at) "
                           "VALUES(?,?,?,?, 'open', '2026-12-29T15:00:00Z', '2026-12-29T15:00:00Z')", values)
            db.commit()
        before = self.rows()
        status, thread = self.read()
        self.assertEqual(status, 200)
        self.assertEqual(self.headers["Cache-Control"], "no-store")
        self.assertEqual([m["id"] for m in thread["messages"]], ["m1", "m9999", "m10000"])
        self.assertEqual([m["direction"] for m in thread["messages"]], ["out", "in", "in"])
        self.assertEqual([m["text"] for m in thread["messages"]], [
            "<style>literal</style>", "<b>literal</b>", "newest",
        ])
        self.assertEqual([m["id"] for m in self.read(suffix="&after=m9999")[1]["messages"]], ["m10000"])
        self.assertEqual([m["id"] for m in self.read(suffix="&before=m9999")[1]["messages"]], ["m1"])
        self.assertEqual(self.rows(), before)
        self.assertFalse(self.calls.exists())
        events = [item for item in self.feed.events(cursor)["events"] if item.get("ref") in ("m1", "m9999")]
        self.assertEqual({item["subject"] for item in events}, {"Map message", "Reply to Map"})
        record = self.feed.agent_records()[self.agent()]
        self.assertEqual(self.feed.agent_messages(record)["received"]["title"], "Map message")
        with contextlib.closing(sqlite3.connect(self.project / "store.db")) as db:
            db.executemany("INSERT INTO msg(sender,recipient,body,created_at,updated_at) "
                           "VALUES('dock.qa','@map',?,'2026-12-29T15:00:00Z','2026-12-29T15:00:00Z')",
                           [("z" * 5000,)] * 24)
            db.commit()
        status, thread = self.read()
        self.assertEqual((status, len(thread["messages"]), thread["more"]), (200, 20, True))
        self.assertTrue(all(len(m["text"]) == 4097 for m in thread["messages"]))

    def test_chat_shows_all_words_around_a_nul(self):
        long = "\U0001f43a" * 5000
        with contextlib.closing(sqlite3.connect(self.project / "store.db")) as db:
            db.executemany("INSERT INTO msg(sender,recipient,body,created_at,updated_at) "
                           "VALUES(?,?,?,'2026-12-29T15:00:00Z','2026-12-29T15:00:00Z')", [
                               ("dock.qa", "@map", "before\0after\0"),
                               ("@map", "dock.qa", NOTE + "\n\n\0caf\u00e9\0\0end"),
                               ("dock.qa", "@map", long),
                               ("dock.qa", "@map", "\0" * 5000),
                           ])
            db.commit()
        status, thread = self.read()
        self.assertEqual(status, 200)
        self.assertEqual([m["text"] for m in thread["messages"]], [
            "before\u2400after\u2400", "\u2400caf\u00e9\u2400\u2400end",
            long[:4096] + "\u2026", "\u2400" * 4096 + "\u2026",
        ])

    def test_the_newest_sent_message_is_read_only_by_a_record_of_its_own_agent(self):
        self.assertIsNone(self.read()[1]["sent"])

        def add(statement, *values):
            with contextlib.closing(sqlite3.connect(self.project / "store.db")) as db:
                db.execute(statement, values)
                db.commit()

        def send(number):
            add("INSERT INTO msg(id,sender,recipient,body,created_at,updated_at) VALUES(?,'@map','dock.qa',?,?,?)",
                number, NOTE + "\n\nHello", "2026-12-29T17:17:59Z", "2026-12-29T17:17:59Z")

        event = "INSERT INTO event(at,actor,kind,ref) VALUES(?,?,?,?)"
        send(1)
        self.assertEqual(self.read()[1]["sent"], {"id": "m1", "read": None})
        add("UPDATE msg SET status='closed', updated_at='2026-12-29T17:18:30Z' WHERE id=1")
        add(event, "2026-12-29T17:18:40Z", "dock.lead", "msg_read", "m1")
        add(event, "2026-12-29T17:18:50Z", "dock.qa", "msg_new", "m1")
        self.assertEqual(self.read()[1]["sent"], {"id": "m1", "read": None})
        add(event, "2026-12-29T17:19:02Z", "dock.qa", "msg_read", "m1")
        self.assertEqual(self.read()[1]["sent"], {"id": "m1", "read": "2026-12-29T17:19:02Z"})
        # A page that already has the message still learns that it was read.
        thread = self.read(suffix="&after=m1")[1]
        self.assertEqual((thread["messages"], thread["sent"]["read"]), ([], "2026-12-29T17:19:02Z"))
        send(2)
        self.assertEqual(self.read()[1]["sent"], {"id": "m2", "read": None})

    def test_a_message_without_words_does_not_break_the_thread(self):
        with contextlib.closing(sqlite3.connect(self.project / "store.db")) as db:
            db.execute("DELETE FROM msg")
            db.executemany("INSERT INTO msg(sender,recipient,subject,body,created_at,updated_at) "
                           "VALUES(?,?,'s',?,'2026-12-29T15:00:00Z','2026-12-29T15:00:00Z')", [
                               ("dock.qa", "@map", ""),
                               ("@map", "dock.qa", NOTE + "\n\n"),
                               ("dock.qa", "@map", "words"),
                           ])
            db.commit()
        status, thread = self.read()
        self.assertEqual(status, 200)
        self.assertEqual([m["text"] for m in thread["messages"]], ["", "", "words"])

    def test_chat_requires_key_origin_and_one_valid_cursor(self):
        for headers in ({KEY_HEADER: "wrong"}, {KEY_HEADER: None}, {"Sec-Fetch-Site": "cross-site"},
                        {"Origin": "https://foreign.test"}, {"Sec-Fetch-Site": None}):
            self.assertEqual(self.read(**headers)[0], 403)
        for suffix in ("&after=m1&before=m4", "&after=1", "&after=m9999999999999999999", "&store=%2Ftmp"):
            self.assertEqual(self.read(suffix=suffix)[0], 400)
        self.assertEqual(self.read(agent="foreign/dock/qa")[0], 404)

    def test_memory_lead_gets_only_its_explicit_map_thread_and_screen_stays_private(self):
        (self.project / "policy.json").write_text(json.dumps({"policy_team_memory": "dock"}))
        self.assertEqual(self.post(self.message("Worker note copied to lead"))[0], 200)
        lead_id = self.agent("lead")
        with contextlib.closing(sqlite3.connect(self.project / "store.db")) as db:
            db.executemany("INSERT INTO msg(sender, recipient, body, created_at, updated_at) "
                           "VALUES(?,?,?,'2026-12-29T15:00:00Z','2026-12-29T15:00:00Z')", [
                ("@map", "dock.lead", NOTE + "\n\nNote explicitly addressed to lead"),
                ("dock.lead", "@map", "Reply explicitly addressed to the map <b>literal</b>"),
                ("dock.lead", "human", "Lead-to-human marker"),
                ("dock.lead", "dock.qa", "Lead-to-worker marker"),
                ("dock.qa", "dock.lead", "Worker-to-lead marker"),
                ("@map", "dock.lead", "Missing-envelope marker"),
                ("dock.qa", "@map", "Worker reply marker"),
            ])
            db.commit()
        status, result = self.read(lead_id)
        self.assertEqual(status, 200)
        self.assertEqual([(m["direction"], m["text"]) for m in result["messages"]], [
            ("out", "Note explicitly addressed to lead"),
            ("in", "Reply explicitly addressed to the map <b>literal</b>"),
        ])
        headers = [("Host", self.host), ("Sec-Fetch-Site", "same-origin"), (KEY_HEADER, self.httpd.key)]
        self.assertEqual(self.ask("GET", "/api/live?agent=" + lead_id, headers), (403, {"why": "private"}))

    def test_chat_reports_store_failures(self):
        (self.project / "store").write_text("beads\n")
        self.assertEqual(self.read(), (503, {"why": "beads"}))
        (self.project / "store").write_text("native\n")
        (self.project / "store.db").rename(self.root / "unavailable.db")
        self.assertEqual(self.read(), (503, {"why": "store"}))


@unittest.skipUnless(live.TMUX, "no terminal server is installed")
class CopiedReply(PrivatePanes, ServerCase):
    def test_the_stored_copy_command_works_when_path_has_old_teamctl(self):
        stale = self.root / "old-bin"
        stale.mkdir()
        old_cli = stale / "teamctl"
        old_cli.write_text("#!/bin/sh\nprintf '%s\\n' \"invalid role '@map'\" >&2\nexit 64\n")
        old_cli.chmod(0o755)
        copy = self.root / "Wolfmux Map's $(literal).app" / "bin"
        copy.mkdir(parents=True)
        (copy.parent / "config").symlink_to(REPO / "config", target_is_directory=True)
        self.feed.teamctl = str(copy / "teamctl")
        Path(self.feed.teamctl).symlink_to(TEAMCTL)
        qa, lead, inside = self.start_panes(path=stale)
        self.assertEqual(self.teamctl("_map-send", "dock.lead", text="An unrelated earlier message").stdout, b"m1\n")

        # Even identical-looking guidance in the human's text is only text.
        human = REPLY_GUIDE + "\nenv literal --re m2\n\n" + NOTE + "\n\nThe question"
        self.assertEqual(self.post(self.message(human)), (200, {"status": "stored", "id": "m2", "copy": "m3"}))
        first, copy_row = self.rows()[1:]
        self.assertTrue(first[3].startswith(REPLY_SUBJECT))
        self.assertEqual(copy_row[4], f"Copy: the map wrote this to qa.\n\n{NOTE}\n\n{human}")
        prefix = NOTE + "\n\n" + REPLY_GUIDE + "\n"
        self.assertTrue(first[4].startswith(prefix))
        command, separator, words = first[4][len(prefix):].partition("\n\n")
        self.assertEqual((separator, words), ("\n\n", human))
        self.assertEqual(shlex.split(command), [
            "env", f"WOLFMUX_HOME={self.library}", f"WOLFMUX_DATA={self.data}",
            self.feed.teamctl, "send", "@map", "Reply", "--body-file", "-", "--re", "m2",
        ])
        self.assertEqual(Chat.read(self)[1]["messages"][0]["text"], human)
        before = inside(qa, command="teamctl send @map Reply --body-file - --re m2")
        self.assertEqual(before, (64, "invalid role '@map'\n"))
        shown = inside(qa, "mail", "--peek")[1]
        self.assertIn(command, shown)
        self.assertIn("Use the complete reply command in the message above.", shown)
        self.assertNotIn("Reply through standard input: teamctl send @map", shown)

        body = self.root / "answer"
        body.write_text("Reply through the command in the note")
        refusal = inside(lead, command="env BEADS_ACTOR=dock.qa " + command, input_file=body)
        self.assertEqual(refusal[0], 64, refusal[1])
        self.assertEqual(inside(qa, command=command, input_file=body), (0, "m4\n"))
        self.assertEqual(self.rows()[-1][1:], ("dock.qa", "@map", "Reply", body.read_text(), "open", 2))
        self.assertEqual([message["text"] for message in Chat.read(self)[1]["messages"]], [human, body.read_text()])

    def test_an_installed_line_that_looks_like_a_copy_guide_is_not_cut(self):
        self.feed.teamctl = TEAMCTL
        text = REPLY_GUIDE + "\nenv words --re m1\n\nkeep it all"
        with patch.object(send.shutil, "which", return_value=TEAMCTL), patch.object(send, "_same", return_value=True):
            self.assertEqual(self.post(self.message(text))[0], 200)
        self.assertEqual(self.rows()[0][4], NOTE + "\n\n" + text)
        self.assertEqual(Chat.read(self)[1]["messages"][0]["text"], text)

    def test_a_malformed_guide_is_kept_as_text(self):
        malformed = REPLY_GUIDE + "\nenv different --re m99\n\nKeep all this text"
        with contextlib.closing(sqlite3.connect(self.project / "store.db")) as db:
            db.execute("INSERT INTO msg(sender,recipient,subject,body,created_at,updated_at) "
                       "VALUES('@map','dock.qa',?,?,'2026-12-29T15:00:00Z','2026-12-29T15:00:00Z')",
                       (REPLY_SUBJECT + "question", NOTE + "\n\n" + malformed))
            db.commit()
        self.assertEqual(Chat.read(self)[1]["messages"][0]["text"], malformed)

    def test_only_the_command_of_this_copy_is_cut(self):
        self.feed.teamctl = TEAMCTL
        own = send.map_cli_command(TEAMCTL, self.feed.data_dir, REPO / "config/wolfmux",
                                   ("send", "@map", "Reply", "--body-file", "-", "--re"))
        self.assertTrue(own.startswith("env "))
        commands = [
            "env sh -c 'any other command' --re m1",
            own.replace("env ", "env OTHER=1 ", 1) + " m2",
            own.replace("WOLFMUX_DATA=", "WOLFMUX_DATA=/another", 1) + " m3",
            own + " m40",
            own + " m5 --re m5",
            own + " m6",
        ]
        texts = [f"{REPLY_GUIDE}\n{command}\n\nThe question" for command in commands]
        with contextlib.closing(sqlite3.connect(self.project / "store.db")) as db:
            db.executemany("INSERT INTO msg(id,sender,recipient,subject,body,created_at,updated_at) "
                           "VALUES(?,'@map','dock.qa',?,?,'2026-12-29T15:00:00Z','2026-12-29T15:00:00Z')",
                           [(number, REPLY_SUBJECT + "question", NOTE + "\n\n" + text)
                            for number, text in enumerate(texts, 1)])
            db.commit()
        self.assertEqual([message["text"] for message in Chat.read(self)[1]["messages"]],
                         [*texts[:-1], "The question"])

    def test_a_command_with_no_words_after_it_leaves_an_empty_message(self):
        self.feed.teamctl = TEAMCTL
        own = send.map_cli_command(TEAMCTL, self.feed.data_dir, REPO / "config/wolfmux",
                                   ("send", "@map", "Reply", "--body-file", "-", "--re"))
        with contextlib.closing(sqlite3.connect(self.project / "store.db")) as db:
            db.execute("INSERT INTO msg(id,sender,recipient,subject,body,created_at,updated_at) "
                       "VALUES(1,'@map','dock.qa',?,?,'2026-12-29T15:00:00Z','2026-12-29T15:00:00Z')",
                       (REPLY_SUBJECT + "question", f"{NOTE}\n\n{REPLY_GUIDE}\n{own} m1\n\n"))
            db.commit()
        status, thread = Chat.read(self)
        self.assertEqual((status, [message["text"] for message in thread["messages"]]), (200, [""]))

    def test_a_nul_neither_hides_words_nor_loosens_the_command_match(self):
        self.feed.teamctl = TEAMCTL
        own = send.map_cli_command(TEAMCTL, self.feed.data_dir, REPO / "config/wolfmux",
                                   ("send", "@map", "Reply", "--body-file", "-", "--re"))
        texts = [f"{REPLY_GUIDE}\n{place}" for place in (
            f"{own} m1\n\nThe\0question",
            f"{own}\0 m2\n\nThe question",
            f"{own} m3\0\n\nThe question",
            f"{own} m4\n\0\nThe question",
            f"\0{own} m5\n\nThe question",
        )]
        with contextlib.closing(sqlite3.connect(self.project / "store.db")) as db:
            db.executemany("INSERT INTO msg(id,sender,recipient,subject,body,created_at,updated_at) "
                           "VALUES(?,'@map','dock.qa',?,?,'2026-12-29T15:00:00Z','2026-12-29T15:00:00Z')",
                           [(number, REPLY_SUBJECT + "question", NOTE + "\n\n" + text)
                            for number, text in enumerate(texts, 1)])
            db.commit()
        self.assertEqual([message["text"] for message in Chat.read(self)[1]["messages"]],
                         ["The\u2400question", *(text.replace("\0", "\u2400") for text in texts[1:])])


@unittest.skipUnless(live.TMUX and PREVIEW_BROWSER,
                     "set WOLFMUX_PREVIEW_CHROMIUM for the private browser check")
class ChatBrowser(PrivatePanes, ServerCase):
    def test_private_cto_lead_shows_only_its_notes_and_never_retries_the_screen(self):
        from server import load_assets

        self.record("lead", "cto")
        (self.project / "policy.json").write_text(json.dumps({"policy_team_memory": "cto"}))
        self.feed.teamctl = TEAMCTL
        self.httpd.assets = load_assets(REPO / "config/wolfmux/map/web")

        def add_notes(notes, recent=False):
            at = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()) if recent else "2026-12-29T15:00:00Z"
            with contextlib.closing(sqlite3.connect(self.project / "store.db")) as db:
                db.executemany("INSERT INTO msg(sender, recipient, body, created_at, updated_at) "
                               "VALUES(?,?,?,?,?)", [(*note, at, at) for note in notes])
                db.commit()

        add_notes([
            ("@map", "cto.lead", NOTE + "\n\nCan you send the handoff summary?"),
            ("cto.lead", "@map", "I’ll send it after the review. <b>literal</b>"),
            ("@map", "cto.lead", NOTE + "\n\nPlease include the decisions from today."),
        ])
        photo_dir = os.environ.get("MAP_CHAT_SHOTS")
        screenshot = str(Path(photo_dir) / "cto-lead-notes.png") if photo_dir else ""
        page = subprocess.Popen(["node", str(REPO / "tests/map/private-note-page.cjs"), "http://" + self.host,
                                 self.httpd.key, screenshot],
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
                                env={**os.environ, "WOLFMUX_PREVIEW_CHROMIUM": PREVIEW_BROWSER})
        try:
            self.assertEqual(page.stdout.readline().strip(), "sent", page.stderr.read() if page.poll() else "")
            self.assertTrue(any(recipient == "cto.lead" and body.endswith("Please put the open question first.")
                                for _, _, recipient, _, body, _, _ in self.rows()))
            add_notes([("cto.lead", "@map", "The open question is first. <img src=x>")], recent=True)
            out, error = page.communicate(timeout=20)
            self.assertEqual((page.returncode, out.strip()), (0, "done"), error)
        finally:
            if page.poll() is None:
                page.kill()
            page.communicate()

    def private_view_trial(self, size):
        from server import load_assets

        self.record("lead", "cto")
        (self.project / "policy.json").write_text(json.dumps({"policy_team_memory": "cto"}))
        self.feed.teamctl = TEAMCTL
        self.httpd.assets = load_assets(REPO / "config/wolfmux/map/web")

        def add(sender, recipient, body):
            at = "2026-12-29T17:17:59Z"
            with contextlib.closing(sqlite3.connect(self.project / "store.db")) as db:
                number = db.execute("INSERT INTO msg(sender,recipient,body,created_at,updated_at) VALUES(?,?,?,?,?)",
                                    (sender, recipient, body, at, at)).lastrowid
                if sender == "@map":
                    db.execute("INSERT INTO event(at,actor,kind,ref) VALUES('2026-12-29T17:19:02Z',?,'msg_read',?)",
                               (recipient, f"m{number}"))
                db.commit()

        for number in range(4):
            add("@map", "cto.lead", f"{NOTE}\n\nEarlier question {number}")
            add("cto.lead", "@map", f"Earlier answer {number}")
        add("@map", "cto.lead", NOTE + "\n\nwhats going on")
        add("cto.lead", "@map", "The first answer.")
        photo_dir = os.environ.get("MAP_CHAT_SHOTS")
        screenshot = str(Path(photo_dir) / f"private-view-{size}.png") if photo_dir else ""
        page = subprocess.Popen(["node", str(REPO / "tests/map/chat-view-page.cjs"), "http://" + self.host,
                                 self.httpd.key, size, screenshot],
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
                                env={**os.environ, "WOLFMUX_PREVIEW_CHROMIUM": PREVIEW_BROWSER})
        try:
            self.assertEqual(page.stdout.readline().strip(), "open", page.stderr.read() if page.poll() is not None else "")
            add("cto.lead", "@map", "The second answer.")
            self.assertEqual(page.stdout.readline().strip(), "away", page.stderr.read() if page.poll() is not None else "")
            add("cto.lead", "@map", "The third answer.")
            out, error = page.communicate(timeout=40)
            self.assertEqual((page.returncode, out.strip()), (0, "done"), error)
        finally:
            if page.poll() is None:
                page.kill()
            page.communicate()

    def test_a_late_private_screen_leaves_the_newest_answer_in_view(self):
        self.private_view_trial("1440x900")

    def test_a_late_private_screen_leaves_the_newest_answer_in_view_in_a_low_window(self):
        self.private_view_trial("1180x620")

    def browser_trial(self, width):
        from server import load_assets

        self.assertNotIn(self.httpd.server_port, (47820, 47824))
        self.feed.teamctl = TEAMCTL
        self.httpd.assets = load_assets(REPO / "config/wolfmux/map/web")
        qa, _, inside = self.start_panes()
        patcher = patch.object(live, "PS", self.process_checker)
        patcher.start()
        self.addCleanup(patcher.stop)
        photo_dir = os.environ.get("MAP_CHAT_SHOTS")
        screenshot = str(Path(photo_dir) / f"chat-{width}.png") if photo_dir else ""
        page = subprocess.Popen(["node", str(REPO / "tests/map/chat-page.cjs"), "http://" + self.host,
                                 self.httpd.key, str(width), screenshot],
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
                                env={**os.environ, "WOLFMUX_PREVIEW_CHROMIUM": PREVIEW_BROWSER})
        try:
            self.assertEqual(page.stdout.readline().strip(), "sent", page.stderr.read() if page.poll() else "")
            messages = self.rows()
            self.assertEqual(len(messages), 2)  # The agent's message and the lead's copy.
            number, sender, recipient, _, text, _, _ = messages[0]
            prefix = NOTE + "\n\n" + REPLY_GUIDE + "\n"
            self.assertTrue(text.startswith(prefix))
            command, separator, words = text[len(prefix):].partition("\n\n")
            self.assertEqual((sender, recipient, separator, words),
                             ("@map", "dock.qa", "\n\n", "Hello <b>Map</b>\nsecond line"))
            self.assertTrue(command.endswith(f" --re m{number}"))
            body = self.root / "answer"
            body.write_text("Reply from the private pane <img src=x>")
            self.assertEqual(inside(qa, command=command, input_file=body), (0, "m3\n"))
            out, error = page.communicate(timeout=30)
            self.assertEqual((page.returncode, out.strip()), (0, "done"), error)
        finally:
            if page.poll() is None:
                page.kill()
            page.communicate()

    def test_browser_chat_in_wide_drawer(self):
        self.browser_trial(1440)

    def test_browser_chat_in_narrow_drawer(self):
        self.browser_trial(390)

    def test_chat_keeps_scroll_focus_and_drafts_through_refreshes(self):
        from server import load_assets

        self.assertNotIn(self.httpd.server_port, (47820, 47824))
        self.httpd.assets = load_assets(REPO / "config/wolfmux/map/web")
        result = subprocess.run(
            ["node", str(REPO / "tests/map/chat-review.cjs"), "http://" + self.host],
            capture_output=True, text=True, timeout=50,
            env={**os.environ, "WOLFMUX_PREVIEW_CHROMIUM": PREVIEW_BROWSER},
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)


class Notices(Case):
    def test_both_get_a_notice_past_a_front_door_and_a_failed_notice_is_no_failed_send(self):
        terminal = live.TMUX or shutil.which("tmux")
        meta = self.project / "teams/dock/meta.json"
        meta.write_text(json.dumps({**json.loads(meta.read_text()), "policy_mail_front": "qa"}))
        session = self.teamctl("--team", "dock", "status", "--json").stdout
        name = re.search(rb'"session": *"([^"]+)"', session)
        name = name.group(1).decode() if name else f"{self.key}--dock"
        base = [terminal, "-L", "map-send-test", "-f", "/dev/null"]
        subprocess.run([*base, "new-session", "-d", "-s", name, "sleep 60"], check=True)
        self.addCleanup(subprocess.run, [*base, "kill-server"], stderr=subprocess.DEVNULL)
        result = self.teamctl("_map-send", "dock.qa", text="hello")
        self.assertEqual(result.stdout, b"m1\nm2\n", result.stderr)
        self.assertEqual([row[2] for row in self.rows()], ["dock.qa", "dock.lead"])
        events = [json.loads(line) for line in (self.project / "teams/dock/events.jsonl").read_text().splitlines()]
        self.assertEqual([(event["role"], event["detail"]) for event in events if event["type"] == "deliver"],
                         [("qa", "m1"), ("lead", "m2")])
        for role in ("lead", "qa"):
            for folder in (self.project / "teams/dock").rglob("inbox*"):
                if folder.is_dir():
                    shutil.rmtree(folder)
                    folder.write_text("not a folder")
        self.assertEqual(self.teamctl("_map-send", "dock.qa", text="again").stdout, b"m3\nm4\n")


if __name__ == "__main__":
    unittest.main(verbosity=1)
PY

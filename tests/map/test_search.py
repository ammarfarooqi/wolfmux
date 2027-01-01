"""The Map's search over memories, tasks, reports and decisions (config/wolfmux/map/search.py)."""

from http.client import HTTPConnection
import json
import os
from pathlib import Path
import sqlite3
import sys
import tempfile
from threading import Thread
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "config/wolfmux/map"))

from search import RETRY_SECONDS, MapSearch  # noqa: E402
from server import MapServer  # noqa: E402

SCHEMA = """
CREATE TABLE meta(schema_version INTEGER NOT NULL);
INSERT INTO meta VALUES (3);
CREATE TABLE task(id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT NOT NULL DEFAULT '',
  description TEXT NOT NULL DEFAULT '', status TEXT NOT NULL DEFAULT 'open', assignee TEXT NOT NULL DEFAULT '',
  created_at TEXT NOT NULL, updated_at TEXT NOT NULL, notes TEXT NOT NULL DEFAULT '',
  close_reason TEXT NOT NULL DEFAULT '');
CREATE TABLE msg(id INTEGER PRIMARY KEY AUTOINCREMENT, sender TEXT NOT NULL DEFAULT '',
  recipient TEXT NOT NULL DEFAULT '', subject TEXT NOT NULL DEFAULT '', body TEXT NOT NULL DEFAULT '',
  created_at TEXT NOT NULL, updated_at TEXT NOT NULL);
CREATE TABLE memory(key TEXT PRIMARY KEY, text TEXT NOT NULL, author TEXT NOT NULL DEFAULT '',
  updated_at TEXT NOT NULL);
CREATE TABLE ask(msg_id INTEGER PRIMARY KEY, asker TEXT NOT NULL, recipient TEXT NOT NULL, task_id INTEGER,
  tier TEXT NOT NULL DEFAULT 'propose', state TEXT NOT NULL DEFAULT 'open');
"""
NOW = "2027-01-01T10:00:00Z"


class Feed:
    def __init__(self, stores, requests=()):
        self.stores = stores
        self.requests = list(requests)

    def project_stores(self):
        return self.stores

    def human_requests(self):
        return {"requests": self.requests, "receipts": []}


class SearchTest(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.state = self.root / "shop-abc123"
        self.state.mkdir()
        self.db = sqlite3.connect(self.state / "store.db")
        self.addCleanup(self.db.close)
        self.db.executescript(SCHEMA)
        self.feed = Feed({"shop-abc123": self.state / "store.db"})
        self.search = MapSearch(self.feed)

    def run_sql(self, sql, *values):
        with self.db:
            self.db.execute(sql, values)

    def memory(self, key, text):
        self.run_sql("INSERT INTO memory VALUES (?,?,?,?)", key, text, "web.coder", NOW)

    def task(self, title, description="", notes="", reason="", assignee="web.coder"):
        self.run_sql("INSERT INTO task(title,description,notes,close_reason,assignee,created_at,updated_at)"
                     " VALUES (?,?,?,?,?,?,?)", title, description, notes, reason, assignee, NOW, NOW)

    def find(self, query, **options):
        return self.search.find(query, **options)

    def kinds(self, query):
        return sorted(item["kind"] for item in self.find(query)["results"])

    def test_finds_memories_tasks_and_reports_and_says_where_from(self):
        self.memory("disk-rule", "Below twenty gigabytes no lane is made")
        self.task("Free the lane", notes="no lane after the prune")
        (self.state / "reports").mkdir()
        (self.state / "reports" / "t1.md").write_text("# Done: Free the lane (t1)\n\nThe lane is gone.\n")

        self.assertEqual(self.kinds("lane"), ["memory", "report", "task"])
        memory = self.find("gigabytes")["results"][0]
        self.assertEqual((memory["project"], memory["kind"], memory["title"], memory["who"], memory["at"]),
                         ("shop-abc123", "memory", "disk-rule", "web.coder", NOW))
        task = self.find("prune")["results"][0]
        self.assertEqual((task["ref"], task["team"], task["status"]), ("t1", "web", "open"))
        self.assertEqual(self.find("gone")["results"][0]["ref"], "t1")

    def test_all_words_must_match_exactly_and_phrases_stay_together(self):
        self.memory("a", "the gate refuses a red check")
        self.memory("b", "check the gate")

        self.assertEqual([r["title"] for r in self.find("gate red")["results"]], ["a"])
        self.assertEqual([r["title"] for r in self.find('"check the gate"')["results"]], ["b"])
        self.assertEqual(self.find("gat")["results"], [])

    def test_a_title_hit_ranks_above_a_text_hit(self):
        self.task("Other work", "a word about deploy among many other words here")
        self.task("Deploy", "steps")

        self.assertEqual([r["title"] for r in self.find("deploy")["results"]], ["Deploy", "Other work"])

    def test_snippet_marks_the_hit_as_data_not_markup(self):
        self.memory("x", "<img src=x> \x02 and the needle \x03 here")

        parts = self.find("needle")["results"][0]["snippet"]

        self.assertEqual([text for text, hit in parts if hit], ["needle"])
        joined = "".join(text for text, _ in parts)
        self.assertIn("<img src=x>", joined)
        self.assertNotIn("\x02", joined)

    def test_query_syntax_is_never_an_error(self):
        self.memory("x", "near and or not")
        for query in ['"', "(", "a*", "NEAR(", "title:x", "-", "  ", "'; DROP TABLE memory;--"]:
            self.assertIsInstance(self.find(query)["results"], list, query)
        self.assertEqual(self.find("")["total"], 0)

    def test_message_bodies_are_never_indexed(self):
        self.run_sql("INSERT INTO msg(sender,recipient,subject,body,created_at,updated_at) VALUES (?,?,?,?,?,?)",
                     "web.coder", "web.lead", "Which port", "the secretbody text", NOW, NOW)
        self.run_sql("INSERT INTO ask(msg_id,asker,recipient) VALUES (1,'web.coder','web.lead')")

        self.assertEqual(self.find("secretbody")["results"], [])
        decision = self.find("port")["results"][0]
        self.assertEqual((decision["kind"], decision["ref"], decision["status"], decision["team"]),
                         ("decision", "m1", "open", "web"))
        self.assertNotIn("secretbody", self.search.open(decision["id"])["text"])

    def test_the_text_of_a_question_the_map_shows_to_the_human_is_found(self):
        self.run_sql("INSERT INTO msg(sender,recipient,subject,body,created_at,updated_at) VALUES (?,?,?,?,?,?)",
                     "web.lead", "human", "Name it", "unused in this store", NOW, NOW)
        self.run_sql("INSERT INTO ask(msg_id,asker,recipient) VALUES (1,'web.lead','human')")
        self.feed.requests = [{"project": "shop-abc123", "id": "m1", "body": "Pick a lighthouse name",
                               "answer": "Beacon"}]

        self.assertEqual(self.kinds("lighthouse"), ["decision"])
        self.assertEqual(self.kinds("beacon"), ["decision"])

    def test_a_leads_recorded_decisions_are_found(self):
        team = self.state / "teams" / "web"
        team.mkdir(parents=True)
        (team / "decisions").write_text("2027-01-01T09:00:00Z\tWe keep the walrus\nnot a decision line\n")

        found = self.find("walrus")["results"][0]

        self.assertEqual((found["kind"], found["team"], found["status"], found["at"]),
                         ("decision", "web", "recorded", "2027-01-01T09:00:00Z"))
        (team / "decisions").write_text("2027-01-01T09:00:00Z\tWe keep the walrus\n"
                                        "2027-01-02T09:00:00Z\tAnd the otter\n")
        self.assertEqual(self.find("otter")["total"], 1)

    def test_private_folders_and_links_are_not_read(self):
        (self.root / "outside.md").write_text("privatecanary")
        reports = self.state / "reports"
        reports.mkdir()
        os.symlink(self.root / "outside.md", reports / "t9.md")
        for folder in (self.state / "memory", self.state / "bin"):
            folder.mkdir()
            (folder / "card.md").write_text("privatecanary")

        self.assertEqual(self.find("privatecanary")["results"], [])

    def test_open_gives_the_whole_item(self):
        self.task("Long", "first line\nsecond line", notes="a note", reason="shipped")

        item = self.search.open(self.find("shipped")["results"][0]["id"])

        self.assertEqual(item["title"], "Long")
        for part in ("first line\nsecond line", "a note", "shipped"):
            self.assertIn(part, item["text"])
        self.assertIsNone(self.search.open("task:shop-abc123:t77"))
        self.assertIsNone(self.search.open("nonsense"))

    def test_changes_show_and_the_store_is_left_as_it_was(self):
        self.memory("a", "alpha")
        self.assertEqual(self.find("beta")["total"], 0)
        self.memory("b", "beta")
        before = self.db.execute("SELECT count(*), total_changes() FROM memory").fetchone()

        self.assertEqual(self.find("beta")["total"], 1)
        self.assertEqual(self.db.execute("SELECT count(*), total_changes() FROM memory").fetchone(), before)
        self.assertEqual(self.db.execute("SELECT name FROM sqlite_master WHERE name LIKE '%fts%'").fetchall(), [])

    def test_kind_and_project_filters_and_counts(self):
        self.memory("a", "alpha")
        self.task("alpha")

        found = self.find("alpha", kind="task")

        self.assertEqual([r["kind"] for r in found["results"]], ["task"])
        self.assertEqual(found["counts"], {"memory": 1, "task": 1})
        self.assertEqual(self.find("alpha", project="other-000000")["total"], 0)

    def test_an_unreadable_store_is_named(self):
        self.feed.stores = {"bad-abc123": self.root / "gone" / "store.db"}
        (self.root / "gone").mkdir()
        (self.root / "gone" / "store.db").write_bytes(b"not a database" * 100)

        found = self.find("x")

        self.assertEqual(found["unread"], ["bad-abc123"])

    def test_a_locked_store_keeps_its_last_rows_and_is_not_rebuilt_on_every_query(self):
        clock = [100.0]
        self.search = MapSearch(self.feed, clock=lambda: clock[0])
        self.memory("a", "alpha")
        self.assertEqual(self.find("alpha")["total"], 1)
        self.memory("b", "alpha again")

        with mock.patch("search._store", side_effect=sqlite3.OperationalError("database is locked")) as reads:
            first = self.find("alpha")
            index = self.search._index
            second = self.find("alpha")
            self.assertEqual(reads.call_count, 1)
            self.assertIs(self.search._index, index)
            clock[0] += RETRY_SECONDS
            self.find("alpha")
            self.assertEqual(reads.call_count, 2)
            self.assertIs(self.search._index, index)
        for found in (first, second):
            self.assertEqual((found["total"], found["unread"]), (1, ["shop-abc123"]))

        clock[0] += RETRY_SECONDS
        found = self.find("alpha")
        self.assertEqual((found["total"], found["unread"]), (2, []))

    def test_a_big_decisions_file_is_searched_to_its_newest_line(self):
        old = "".join(f"2027-01-01T09:00:00Z\tfiller {n} {'x' * 200}\n" for n in range(400))
        (self.state / "decisions").write_text(old + "2027-01-02T09:00:00Z\tthe newest narwhal\n")

        found = self.find("narwhal")["results"]

        self.assertEqual([(r["title"], r["cut"]) for r in found], [("the newest narwhal", False)])

    def test_a_file_over_the_limit_keeps_its_newest_part_and_says_so(self):
        (self.state / "reports").mkdir()
        (self.state / "reports" / "t1.md").write_text("oldest ibex\n" + "filler line\n" * 100 + "newest yak\n")
        (self.state / "decisions").write_text("2027-01-01T09:00:00Z\told tapir\n"
                                              + "2027-01-01T09:00:00Z\tfiller\n" * 20
                                              + "2027-01-02T09:00:00Z\tnew okapi\n")
        self.task("Noted", notes="oldest ibex\n" + "filler line\n" * 100 + "latest gnu")

        with mock.patch("search.MAX_TEXT", 200):
            for word in ("yak", "okapi", "gnu"):
                self.assertEqual([r["cut"] for r in self.find(word)["results"]], [True], word)
            self.assertEqual(self.find("tapir")["total"] + self.find("ibex")["total"], 0)

    def test_a_report_written_again_shows_its_new_text(self):
        reports = self.state / "reports"
        reports.mkdir()
        report = reports / "t1.md"
        report.write_text("first heron")
        self.assertEqual(self.find("heron")["total"], 1)
        folder = os.stat(reports)

        with open(report, "r+") as file:  # In place: the folder does not change.
            file.write("other stork")
        os.utime(report, ns=(folder.st_atime_ns, os.stat(report).st_mtime_ns + 1_000_000))

        self.assertEqual(self.find("stork")["total"], 1)
        self.assertEqual(self.find("heron")["total"], 0)
        # As `teamctl done` does it a second time: the old one moves aside, the new one takes its name.
        report.rename(reports / "t1~1.md")
        report.write_text("third egret")
        self.assertEqual(self.find("egret")["total"], 1)
        self.assertEqual(self.find("stork")["results"][0]["status"], "earlier")

    def test_the_query_string_of_the_route(self):
        self.memory("a", "alpha beta")

        status, found = self.search.request("q=alpha+beta&kind=memory")
        self.assertEqual((status, found["total"]), (200, 1))
        self.assertEqual(self.search.request(f'open={found["results"][0]["id"]}')[0], 200)
        self.assertEqual(self.search.request("open=task:shop-abc123:t9"), (404, None))
        for bad in ("", "path=/etc", "q=a&q=b", "q=a&kind=mail"):
            self.assertEqual(self.search.request(bad), (400, None), bad)

    def test_the_route_needs_the_key_and_answers(self):
        self.memory("a", "alpha")
        server = MapServer(0, self.feed, {})
        self.addCleanup(server.server_close)
        thread = Thread(target=server.serve_forever, daemon=True)
        thread.start()
        self.addCleanup(server.shutdown)

        def get(key):
            connection = HTTPConnection("127.0.0.1", server.server_address[1], timeout=5)
            self.addCleanup(connection.close)
            headers = {"Sec-Fetch-Site": "same-origin", **({"X-Wolfmux-Map-Key": key} if key else {})}
            connection.request("GET", "/api/search?q=alpha", headers=headers)
            response = connection.getresponse()
            return response.status, response.read()

        self.assertEqual(get("")[0], 403)
        status, body = get(server.key)
        self.assertEqual((status, json.loads(body)["total"]), (200, 1))

    def test_works_without_full_text_search(self):
        self.memory("a", "the needle is here")
        self.memory("b", "needles are not it")
        self.search = MapSearch(self.feed, fts=False)

        self.assertEqual([r["title"] for r in self.find("needle")["results"]], ["a"])


if __name__ == "__main__":
    unittest.main()

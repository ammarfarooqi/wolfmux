"""Focused board tests. Run with python3 tests/map-board.py."""
import sqlite3
import sys
import tempfile
import unittest
from datetime import datetime
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "config/wolfmux/map"))
from board import BoardReads, ProjectBoard
from asks import focused_request, request_rows, request_summaries


class Feed:
    def __init__(self, directory):
        self.directory = directory
        self.projects = []

    def project_stores(self):
        return {path.stem: path for path in self.directory.glob("*.db")}

    def snapshot(self):
        return {"at": "2027-01-01T09:00:00Z", "projects": self.projects, "blocked": [
            {"project": "alpha", "task": "t3", "since": "2027-01-01T06:00:00Z", "why": "Waiting for the decision."},
            {"project": "alpha", "task": "t2", "since": "2026-12-31T06:00:00Z", "why": "An earlier block."},
        ]}

    def add(self, key):
        team = f"{key}/dock"
        self.projects.append({"id": key, "teams": [{
            "id": team, "name": "dock", "agents": [
                {"id": f"{team}/builder", "role": "builder", "state": "running",
                 "approval": {"since": "2027-01-01T08:00:00Z"}},
                {"id": f"{team}/reviewer", "role": "reviewer", "approval": None},
            ],
        }]})
        db = sqlite3.connect(self.directory / f"{key}.db")
        db.executescript("""
            CREATE TABLE meta(schema_version INTEGER);
            INSERT INTO meta VALUES (3);
            CREATE TABLE task(id INTEGER PRIMARY KEY, title TEXT, description TEXT,
                status TEXT, priority INTEGER, assignee TEXT, status_since TEXT, failed INTEGER);
            CREATE TABLE task_dep(task_id INTEGER, blocker_id INTEGER);
            CREATE TABLE ask(msg_id INTEGER PRIMARY KEY, task_id INTEGER, recipient TEXT,
                state TEXT, answer_msg_id INTEGER);
            CREATE TABLE msg(id INTEGER PRIMARY KEY, created_at TEXT, task_id INTEGER, recipient TEXT);
            CREATE TABLE event(kind TEXT, ref TEXT, detail TEXT);
        """)
        self.add_tasks(db, (
            (1, "<b>Open</b>", "secret task body", "open", 2, "dock.reviewer", "", 0),
            (2, "Build it", "", "in_progress", 1, "dock.builder", "2027-01-01T07:00:00Z", 0),
            (3, "Needs a decision", "", "blocked", 0, "dock.builder", "2027-01-01T06:00:00Z", 0),
            (4, "Review it", "", "review", 3, "dock.reviewer", "", 0),
            (5, "Finished", "", "closed", 2, "dock.builder", "2027-01-01T05:00:00Z", 1),
            (6, "Needs assignment", "", "open", 2, "", "", 0),
        ))
        db.executescript("""
            INSERT INTO task_dep VALUES (3, 1), (3, 5);
            INSERT INTO msg VALUES (9, '2027-01-01T06:30:00Z', 3, 'human');
            INSERT INTO ask VALUES (9, 3, 'human', 'open', NULL);
            INSERT INTO event VALUES ('task_create', 't2', '{"class":"code"}');
        """)
        db.commit()
        return db

    @staticmethod
    def add_tasks(db, rows):
        db.executemany("INSERT INTO task VALUES (?, ?, ?, ?, ?, ?, ?, ?)", rows)


class BoardTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.feed = Feed(Path(temp.name))
        self.reader = BoardReads()
        self.addCleanup(self.reader.close)
        self.db = self.feed.add("alpha")
        self.addCleanup(self.db.close)

    def request(self, query="", expected=200):
        status, data = self.reader.request(self.feed, query)
        self.assertEqual(status, expected)
        return data

    def test_scopes_counts_questions_dependencies_and_approved_fields(self):
        all_tasks = self.request()
        self.assertEqual(all_tasks["counts"], {"open": 2, "in_progress": 1, "blocked": 1,
                                              "review": 1, "closed": 1})
        self.assertEqual(all_tasks["needs_me"], 2)
        self.assertEqual(self.request("team=alpha%2Fdock")["counts"]["open"], 1)
        agent = self.request("team=alpha%2Fdock&agent=alpha%2Fdock%2Fbuilder")
        self.assertEqual(set(card["id"] for card in agent["tasks"]), {"t2", "t3", "t5"})
        found = {card["id"]: card for card in all_tasks["tasks"]}
        self.assertEqual(found["t1"]["title"], "<b>Open</b>")
        self.assertIsNone(found["t1"]["since"])
        self.assertIsNone(found["t1"]["age_seconds"])
        elapsed = (datetime.fromisoformat(all_tasks["at"]) -
                   datetime.fromisoformat(found["t2"]["since"].replace("Z", "+00:00"))).total_seconds()
        self.assertEqual(found["t2"]["age_seconds"], int(elapsed) if elapsed >= 0 else None)
        self.assertEqual(found["t2"]["class"], "code")
        self.assertEqual(found["t3"]["blockers"], ["t1"])
        self.assertEqual(found["t3"]["block_reason"], "Waiting for the decision.")
        self.assertIsNone(found["t2"]["block_reason"])
        self.assertEqual(found["t3"]["questions"], [{"id": "m9", "since": "2027-01-01T06:30:00Z"}])
        self.assertTrue(found["t5"]["failed"])
        self.assertNotIn("secret task body", repr(all_tasks))
        self.assertEqual({card["id"] for card in self.request("needs=1")["tasks"]}, {"t2", "t3"})
        self.assertEqual(self.request("search=Decision+P0")["counts"]["blocked"], 1)
        detail = self.request("task=alpha%2Ft3")["task"]
        self.assertEqual(detail, {**found["t3"], "age_seconds": detail["age_seconds"]})

    def test_done_pages_across_projects_and_live_changes(self):
        with self.feed.add("beta") as beta:
            self.feed.add_tasks(beta, ((i, f"Earlier task {i}", "", "closed", 2, "dock.builder",
                                        "2027-01-01T05:00:00Z", 0) for i in range(7, 1027)))
        beta.close()
        before = self.request()
        first = [card["key"] for card in before["tasks"] if card["status"] == "closed"]
        self.assertEqual(before["counts"]["closed"], 1022)
        self.assertEqual(len(first), before["done"]["size"])
        self.assertEqual(first[0], "beta/t1026")
        self.assertIn("alpha/t5", [card["key"] for card in self.request(
            f'page={before["done"]["pages"]}')["tasks"]])
        second = self.request("page=2")
        self.assertTrue(set(first).isdisjoint(card["key"] for card in second["tasks"]))
        last = self.request(f'page={before["done"]["pages"]}')
        self.assertEqual(len([card for card in last["tasks"] if card["status"] == "closed"]),
                         1022 % before["done"]["size"])
        self.db.execute("UPDATE task SET status = 'review' WHERE id = 2")
        self.db.commit()
        after = self.request()
        self.assertEqual(after["counts"]["review"], before["counts"]["review"] + 1)
        self.assertEqual(next(card["status"] for card in after["tasks"] if card["key"] == "alpha/t2"), "review")

    def test_validation_and_missing_sources(self):
        self.request("team=other/dock", 404)
        self.request("team=alpha/dock&agent=beta/dock/builder", 404)
        self.request("team=alpha/dock&team=alpha/dock", 400)
        self.request("page=-1", 400)
        self.request("task=alpha/t999", 404)
        self.feed.projects.append({"id": "missing", "teams": []})
        self.assertEqual(self.request()["unavailable"], ["missing"])
        (self.feed.directory / "store").write_text("beads")
        self.assertEqual(self.request()["unavailable"], ["alpha", "missing"])

    def test_approval_without_an_unambiguous_card_remains_agent_level(self):
        self.db.execute("UPDATE task SET status = 'in_progress' WHERE id = 3")
        self.db.commit()
        data = self.request()
        self.assertEqual(data["needs_me"], 1)
        self.assertEqual(data["agent_approvals"], [{
            "agent": "alpha/dock/builder", "since": "2027-01-01T08:00:00Z", "task": None,
        }])
        self.assertIsNone(next(card["approval_since"] for card in data["tasks"] if card["id"] == "t2"))

    def test_counts_are_reused_for_a_hidden_page_until_native_data_changes(self):
        calls = []
        original = ProjectBoard._count_rows

        def count(board):
            calls.append(board.project)
            return original(board)

        with patch.object(ProjectBoard, "_count_rows", count):
            self.assertEqual(self.request()["counts"]["open"], 2)
            statements = []
            slot = self.reader.stores[self.feed.project_stores()["alpha"]]
            slot.db.set_trace_callback(statements.append)
            self.assertEqual(self.request("page=99")["done"]["page"], 1)
            self.assertEqual(calls, ["alpha"])
            self.assertFalse(any("status = 'closed'" in sql for sql in statements))
            self.assertEqual(sum("WITH selected(task_id)" in sql for sql in statements), 1)
            statements.clear()
            self.db.execute("UPDATE task SET status = 'closed' WHERE id = 1")
            self.db.commit()
            self.assertEqual(self.request()["counts"]["open"], 1)
            self.assertEqual(calls, ["alpha", "alpha"])
            self.assertTrue(any("status = 'closed'" in sql and "LIMIT 20" in sql for sql in statements))

    def test_history_limit_and_batched_relations_keep_other_projects_on_failure(self):
        with self.feed.add("beta") as beta:
            self.feed.add_tasks(beta, ((i, "Earlier", "", "closed", 2, "dock.builder",
                                        "2027-01-01T05:00:00Z", 0) for i in range(7, 107)))
        beta.close()
        calls = []
        original = ProjectBoard.relations

        def relations(board, rows):
            calls.append((board.project, sum(row["status"] == "closed" for row in rows)))
            if board.project == "beta":
                raise sqlite3.OperationalError("test store cannot read its visible cards")
            return original(board, rows)

        with patch.object(ProjectBoard, "relations", relations):
            result = self.request()
        self.assertEqual(result["unavailable"], ["beta"])
        self.assertEqual(result["counts"]["closed"], 1)
        self.assertTrue(all(task["project"] == "alpha" for task in result["tasks"]))
        self.assertIn(("beta", 20), calls)


class WaitingQueueTest(unittest.TestCase):
    def test_summaries_match_full_count_and_can_open_a_question_beyond_the_card_page(self):
        db = sqlite3.connect(":memory:")
        self.addCleanup(db.close)
        db.row_factory = sqlite3.Row
        db.executescript("""
            CREATE TABLE ask(msg_id INTEGER PRIMARY KEY, asker TEXT, recipient TEXT, tier TEXT,
                state TEXT, task_id INTEGER, answer_msg_id INTEGER, due_at TEXT, default_text TEXT,
                answered_at TEXT, defaulted_at TEXT);
            CREATE TABLE msg(id INTEGER PRIMARY KEY, sender TEXT, subject TEXT, body TEXT,
                created_at TEXT, reply_to INTEGER);
            CREATE TABLE task(id INTEGER PRIMARY KEY, status TEXT);
            CREATE TABLE event(at TEXT, kind TEXT, ref TEXT, detail TEXT);
        """)
        db.executemany("INSERT INTO msg VALUES (?, 'dock.writer', 'Title', 'Question body', '2027-01-01T08:00:00Z', NULL)",
                       [(i,) for i in range(1, 55)])
        from asks import human_name
        db.executemany("""
            INSERT INTO ask VALUES (?, 'dock.writer', ?, 'human', ?, NULL, NULL, '', '', '', '')
        """, [(i, human_name() if i < 54 else 'dock.lead', 'open' if i < 53 or i == 54 else 'answered')
              for i in range(1, 55)])
        cards, _, count = request_rows(db, "2027-01-01T00:00:00Z")
        summaries = request_summaries(db, "alpha")
        self.assertEqual(len(cards), 50)
        self.assertEqual(len(summaries), count)
        self.assertEqual(summaries[-1]["id"], "m52")
        self.assertNotIn("body", summaries[-1])
        self.assertEqual(focused_request(db, "m52")["body"], "Question body")
        self.assertIsNone(focused_request(db, "m53"))
        self.assertIsNone(focused_request(db, "m54"))


if __name__ == "__main__":
    unittest.main()

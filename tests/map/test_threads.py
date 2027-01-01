#!/usr/bin/env python3
"""The Messages view's read: threads across projects, and which bodies it may show."""

import json
import sqlite3
import tempfile
import unittest
from pathlib import Path

from chat import MAP_ENVELOPE
from threads import MapThreads

SCHEMA = """
CREATE TABLE meta(schema_version INTEGER NOT NULL);
INSERT INTO meta VALUES(3);
CREATE TABLE msg(
    id INTEGER PRIMARY KEY AUTOINCREMENT, sender TEXT, recipient TEXT, subject TEXT,
    body TEXT, status TEXT DEFAULT 'open', reply_to INTEGER, created_at TEXT, updated_at TEXT
);
CREATE TABLE ask(msg_id INTEGER PRIMARY KEY, recipient TEXT, state TEXT, answer_msg_id INTEGER);
CREATE TABLE event(at TEXT, actor TEXT, kind TEXT, ref TEXT, detail TEXT);
"""

SECRET = "SECRET_BODY_marker_91ce"


def at(second):
    return f"2027-01-01T10:00:{second:02d}Z"


class Feed:
    teamctl = "teamctl"

    def __init__(self, data_dir, stores, records):
        self.data_dir, self.stores, self.records = Path(data_dir), stores, records

    def project_stores(self):
        return self.stores

    def agent_records(self):
        return self.records


class ThreadsTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.stores, self.records = {}, {}
        self.db = self.project("alpha-1")
        for role, address, kind in (("lead", "lead", "lead"), ("ui", "red.ui", "worker")):
            self.records[f"id-{role}"] = {
                "_project": "alpha-1", "_address": address, "_store": self.stores["alpha-1"],
                "role": role, "kind": kind,
            }
        self.threads = MapThreads(Feed(self.temp.name, self.stores, self.records))

    def project(self, key, backend="native"):
        folder = Path(self.temp.name) / "state" / key
        folder.mkdir(parents=True)
        (folder / "store").write_text(backend + "\n")
        self.stores[key] = folder / "store.db"
        db = sqlite3.connect(self.stores[key])
        db.executescript(SCHEMA)
        self.addCleanup(db.close)
        return db

    def add(self, sender, recipient, subject="hello", body=SECRET, second=0, reply_to=None,
            status="open", db=None):
        db = db or self.db
        row = db.execute(
            "INSERT INTO msg(sender,recipient,subject,body,status,reply_to,created_at) VALUES(?,?,?,?,?,?,?)",
            (sender, recipient, subject, body, status, reply_to, at(second)))
        db.commit()
        return row.lastrowid

    def ask(self, msg, state="open", answer=None):
        self.db.execute("INSERT INTO ask VALUES(?,?,?,?)", (msg, "human", state, answer))
        self.db.commit()

    def get(self, query=""):
        status, body = self.threads.request(query)
        self.assertEqual(status, 200, body)
        return json.loads(body)

    def test_replies_make_one_thread_and_the_newest_thread_comes_first(self):
        root = self.add("red.ui", "lead", "Question about colours", second=1)
        self.add("lead", "red.ui", "Re: colours", second=2, reply_to=root)
        self.add("red.ui", "lead", "Other matter", second=3)
        self.add("lead", "red.ui", "Re: again", second=9, reply_to=root)

        rows = self.get()["threads"]

        self.assertEqual([row["subject"] for row in rows], ["Question about colours", "Other matter"])
        self.assertEqual(rows[0]["count"], 3)
        self.assertEqual(rows[0]["key"], f"alpha-1/m{root}")
        self.assertEqual(rows[0]["at"], at(9))

    def test_unread_and_waiting_are_only_for_the_human(self):
        self.add("lead", "human", "Read me", second=1)
        asked = self.add("lead", "human", "Decide", second=2)
        self.ask(asked)
        self.add("lead", "human", "Done", second=3, status="closed")
        self.add("lead", "red.ui", "Not for him", second=4)

        rows = {row["subject"]: row for row in self.get()["threads"]}

        self.assertEqual((rows["Read me"]["unread"], rows["Read me"]["waiting"]), (1, False))
        self.assertEqual((rows["Decide"]["unread"], rows["Decide"]["waiting"]), (1, True))
        self.assertEqual(rows["Done"]["unread"], 0)
        self.assertEqual(rows["Not for him"]["unread"], 0)
        self.assertEqual([row["subject"] for row in self.get("unread=1")["threads"]], ["Decide", "Read me"])

    def test_reading_changes_nothing(self):
        root = self.add("lead", "human", "Read me")
        self.get()
        self.get(f"thread=alpha-1/m{root}")

        self.assertEqual(self.db.execute("SELECT status FROM msg").fetchone()[0], "open")
        self.assertEqual(self.db.execute("SELECT count(*) FROM event").fetchone()[0], 0)

    def test_no_body_between_agents_leaves_the_store(self):
        root = self.add("red.ui", "lead", "Plain subject")
        self.add("lead", "human", "A report", reply_to=root)
        closed = self.add("lead", "human", "Answered question", reply_to=root)
        self.ask(closed, "answered", 99)

        status, listed = self.threads.request("")
        detail = self.get(f"thread=alpha-1/m{root}")

        self.assertNotIn(SECRET.encode(), listed)
        self.assertNotIn(SECRET, json.dumps(detail))
        self.assertTrue(all("body" not in message for message in detail["messages"]))

    def test_search_cannot_probe_a_hidden_body(self):
        self.add("red.ui", "lead", "Plain subject")

        self.assertEqual(self.get(f"q={SECRET}")["threads"], [])
        self.assertEqual(len(self.get("q=plain")["threads"]), 1)

    def test_an_open_question_and_the_map_conversation_show_their_words(self):
        asked = self.add("lead", "human", "Decide", "Blue or green?", second=1)
        self.ask(asked)
        sent = self.add("@map", "red.ui", "derived from the words", MAP_ENVELOPE + "Please hurry", second=2)
        self.add("red.ui", "@map", "also derived", "On my way", second=3, reply_to=sent)

        question = self.get(f"thread=alpha-1/m{asked}")["messages"]
        chat = self.get(f"thread=alpha-1/m{sent}")["messages"]

        self.assertEqual(question[0]["body"], "Blue or green?")
        self.assertEqual([message["body"] for message in chat], ["Please hurry", "On my way"])
        self.assertEqual([message["subject"] for message in chat], ["Map message", "Reply to Map"])
        self.assertEqual(len(self.get("q=hurry")["threads"]), 1)

    def test_a_map_body_of_an_unregistered_agent_stays_hidden(self):
        root = self.add("red.gone", "@map", "x", SECRET)

        self.assertNotIn(SECRET, json.dumps(self.get(f"thread=alpha-1/m{root}")))

    def test_filters_by_team_and_agent_over_all_projects(self):
        other = self.project("beta-2")
        self.add("red.ui", "lead", "Alpha red")
        self.add("blue.db", "lead", "Alpha blue")
        self.add("lead", "human", "Beta", db=other)

        everything = self.get()

        self.assertEqual({team["id"] for team in everything["teams"]},
                         {"alpha-1/red", "alpha-1/blue", "alpha-1/default", "beta-2/default"})
        self.assertEqual([row["subject"] for row in self.get("team=alpha-1/red")["threads"]], ["Alpha red"])
        self.assertEqual([row["subject"] for row in self.get("agent=beta-2/lead")["threads"]], ["Beta"])
        self.assertEqual(len(everything["threads"]), 3)

    def test_a_reply_target_is_only_a_registered_agent(self):
        root = self.add("red.ui", "lead", "Talk")

        targets = self.get(f"thread=alpha-1/m{root}")["reply"]

        self.assertEqual({(target["id"], target["isLead"]) for target in targets},
                         {("id-ui", False), ("id-lead", True)})

    def test_a_project_that_cannot_be_read_is_named(self):
        self.project("gamma-3", backend="beads")
        self.stores["delta-4"] = Path(self.temp.name) / "state" / "delta-4" / "store.db"
        broken = Path(self.temp.name) / "state" / "eps-5"
        broken.mkdir()
        (broken / "store.db").write_text("not a database" * 100)
        self.stores["eps-5"] = broken / "store.db"

        problems = {row["project"]: row["what"] for row in self.get()["problems"]}

        self.assertEqual(problems, {"gamma-3": "beads", "eps-5": "store"})

    def test_a_long_list_says_that_there_is_more(self):
        for number in range(60):
            self.add("red.ui", "lead", f"Subject {number}", second=number)

        page = self.get()

        self.assertEqual((len(page["threads"]), page["more"]), (50, True))
        self.assertEqual(len(self.get("limit=100")["threads"]), 60)

    def test_a_long_project_name_can_be_opened(self):
        key = "p" * 250 + "-0a1b2c"[:7]
        db = self.project(key[:200])
        number = self.add("lead", "human", "Far", db=db)

        self.assertEqual(self.get(f"thread={key[:200]}/m{number}")["project"], key[:200])

    def test_a_conversation_searched_only_in_part_is_named(self):
        for number in range(230):
            self.add("@map", "red.ui", "x", MAP_ENVELOPE + ("needle" if number == 0 else "hay"))

        self.assertEqual(self.get("q=needle")["short"], ["alpha-1"])

    def test_a_thread_keeps_its_own_subject_when_earlier_messages_are_left_out(self):
        root = self.add("red.ui", "lead", "The first words")
        for number in range(110):
            self.add("lead", "red.ui", f"Re {number}", reply_to=root)

        detail = self.get(f"thread=alpha-1/m{root}")

        self.assertEqual((detail["subject"], detail["earlier"]), ("The first words", 11))

    def test_a_bad_request_is_refused(self):
        for query in ("limit=0", "limit=x", "thread=alpha-1", "thread=alpha-1/m0", "q=a&q=b", "what=1"):
            with self.subTest(query=query):
                self.assertEqual(self.threads.request(query)[0], 400)
        self.assertEqual(self.threads.request("thread=alpha-1/m999")[0], 404)
        self.assertEqual(self.threads.request("thread=nowhere/m1")[0], 404)


if __name__ == "__main__":
    unittest.main()

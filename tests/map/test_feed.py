"""Isolated map feed, teamctl, and dashboard fixtures."""

from contextlib import closing, redirect_stderr
from datetime import date, datetime, time as wall_time, timedelta, timezone
import hashlib
import io
import json
import os
from pathlib import Path
import re
import sqlite3
import subprocess
from tempfile import TemporaryDirectory
from threading import current_thread, main_thread
import time
from types import SimpleNamespace
import unittest
from unittest.mock import patch

import feed as feed_module
import asks
import dashboard_tails
from feed import Feed


SCHEMA = """
CREATE TABLE meta(schema_version INTEGER NOT NULL);
INSERT INTO meta VALUES(3);
CREATE TABLE msg(
    id INTEGER PRIMARY KEY AUTOINCREMENT, sender TEXT, recipient TEXT, subject TEXT,
    body TEXT, created_at TEXT, reply_to INTEGER, task_id INTEGER, status TEXT DEFAULT 'open'
);
CREATE TABLE ask(msg_id INTEGER PRIMARY KEY, answer_msg_id INTEGER, state TEXT DEFAULT 'open',
                 asker TEXT, recipient TEXT, tier TEXT DEFAULT 'human', task_id INTEGER,
                 due_at TEXT DEFAULT '', default_text TEXT DEFAULT '', answered_at TEXT DEFAULT '',
                 defaulted_at TEXT DEFAULT '');
CREATE TABLE task(
    id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT, description TEXT, status TEXT,
    priority INTEGER, assignee TEXT, created_at TEXT, updated_at TEXT, status_since TEXT,
    failed INTEGER DEFAULT 0, notes TEXT DEFAULT ''
);
CREATE TABLE event(at TEXT, actor TEXT, kind TEXT, ref TEXT, detail TEXT);
CREATE INDEX idx_event_kind_ref ON event(kind, ref);
CREATE TRIGGER trg_task_new AFTER INSERT ON task BEGIN
    UPDATE task SET status_since=NEW.created_at WHERE id=NEW.id;
    INSERT INTO event(at,actor,kind,ref,detail)
        VALUES(NEW.created_at,'','status','t'||NEW.id,
               json_object('from','','to',NEW.status,'assignee',NEW.assignee));
END;
CREATE TRIGGER trg_task_status AFTER UPDATE OF status ON task WHEN OLD.status<>NEW.status BEGIN
    UPDATE task SET status_since=NEW.updated_at WHERE id=NEW.id;
    INSERT INTO event(at,actor,kind,ref,detail)
        VALUES(NEW.updated_at,'','status','t'||NEW.id,
               json_object('from',OLD.status,'to',NEW.status,'assignee',NEW.assignee));
END;
"""

AT = "2026-12-29T08:00:00Z"
EPOCH = int(datetime.fromisoformat(AT.replace("Z", "+00:00")).timestamp())
BODY = "PRIVATE_MESSAGE_BODY_marker_7db0"
DESCRIPTION = "PRIVATE_TASK_DESCRIPTION_marker_ab31"
OTHER_PRIVATE = "PRIVATE_AUDIT_OR_APPROVAL_marker_8d4f"
SCRIPT_SUBJECT = '<script>console.log("test")</script>'
HIDDEN_SUBJECT = "\u200b<!-- hidden -->\n-text"


def at(second):
    return f"2026-12-29T08:00:{second:02d}Z"


def agent(role, kind="worker", state="running"):
    return {"role": role, "kind": kind, "state": state, "model": "sol", "branch": "ai/fixture",
            "context": "142k 71%", "cpu_percent": 1.2, "rss_kb": 65,
            "transcript_written_at": EPOCH, "unknown_field": OTHER_PRIVATE}


def team(name, *agents):
    return {"team": name, "state": "orphaned", "founder": "operator", "agents": agents}


def project(key, *teams):
    return {"project": key, "root": f"/fixture/{key}", "teams": teams}


def is_alive(pid):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    return True


def add_message(db, sender, recipient, subject, created):
    return db.execute(
        "INSERT INTO msg(sender, recipient, subject, body, created_at) VALUES(?,?,?,?,?)",
        (sender, recipient, subject, BODY, created),
    ).lastrowid


def add_task(db, title, assignee, created, status="open", priority=2, task_class=None):
    key = db.execute(
        "INSERT INTO task(title, description, status, priority, assignee, created_at, updated_at)"
        " VALUES(?,?,?,?,?,?,?)",
        (title, DESCRIPTION, status, priority, assignee, created, created),
    ).lastrowid
    route = {"class": task_class, "unknown": OTHER_PRIVATE}
    db.execute("INSERT INTO event VALUES(?, 'lead', 'task_create', ?, ?)",
               (created, f"t{key}", json.dumps(route)))
    return key


class DashboardTailTests(unittest.TestCase):
    def test_a_transcript_removed_before_or_during_read_has_no_timestamp(self):
        with TemporaryDirectory() as folder:
            transcript = Path(folder) / "session.jsonl"
            original_open = os.open

            def open_after_unlink(path, flags):
                transcript.unlink()
                return original_open(path, flags)

            def unlink_after_open(path, flags):
                handle = original_open(path, flags)
                transcript.unlink()
                return handle

            for open_transcript in (open_after_unlink, unlink_after_open):
                with self.subTest(open_transcript=open_transcript.__name__):
                    transcript.write_text("{}\n")
                    with patch.object(dashboard_tails.os, "open", side_effect=open_transcript):
                        self.assertEqual((None, False), dashboard_tails.stream_tail(transcript, io.BytesIO()))

    def test_tail_writes_bounded_blocks_and_keeps_the_last_400_lines(self):
        class BlockOutput(io.BytesIO):
            def write(self, data):
                if len(data) > 2 * dashboard_tails.BLOCK_SIZE:
                    raise AssertionError("The transcript tail was buffered instead of streamed")
                return super().write(data)

        rows = [f'{{"line":{i}}}'.encode() for i in range(502)]
        rows[250] = b'{"text":"' + b'x' * 512 + b'"}'
        with TemporaryDirectory() as folder, patch.object(dashboard_tails, "BLOCK_SIZE", 128):
            transcript = Path(folder) / "session.jsonl"
            for ending in (b"", b"\n"):
                with self.subTest(ending=ending):
                    transcript.write_bytes(b"\n".join(rows) + ending)
                    output = BlockOutput()
                    stamp, complete = dashboard_tails.stream_tail(transcript, output)
                    self.assertTrue(complete)
                    self.assertEqual(transcript.stat().st_mtime_ns // 1_000_000_000, stamp)
                    framed = [line for line in output.getvalue().splitlines() if line != b"L"]
                    self.assertEqual([b"L" + row for row in rows[-400:]], framed)


class FeedTests(unittest.TestCase):
    def setUp(self):
        temp = TemporaryDirectory(prefix="wolfmux-map-test-")
        self.addCleanup(temp.cleanup)
        self.data = Path(temp.name) / "data ?#"
        self.state = self.data / "state"
        self.state.mkdir(parents=True)
        self.teamctl = self.data / "teamctl-fixture"
        self.teamctl.write_text("""#!/bin/sh
set -eu
[ "$#" = 4 ] && [ "$1 $2 $3 $4" = 'dashboard --once --json --no-tick' ]
[ "${WOLFMUX_DASHBOARD_MAP:-}" = 1 ]
printf '%s\\n' call >> "$WOLFMUX_DATA/calls"
cat "$WOLFMUX_DATA/dashboard.json"
""")
        self.teamctl.chmod(0o755)
        self.alpha = self.store("alpha")
        self.beta = self.store("beta")
        self.dashboard(
            project("alpha", team("default", agent("lead", "lead", "exited")),
                    team("west", agent("lead", "lead", "exited"), agent("runner"))),
            project("beta", team("cto", agent("lead", "lead"))),
        )
        self.registry("alpha", "default", "lead")
        self.registry("alpha", "west", "runner")
        self.registry("beta", "cto", "lead")
        self.feed = Feed(str(self.data), str(self.teamctl))
        self.addCleanup(lambda: self.feed.close())

    def store(self, key, script=SCHEMA):
        path = self.state / key
        path.mkdir(exist_ok=True)
        with closing(sqlite3.connect(path / "store.db")) as db:
            db.executescript(script)
        return path / "store.db"

    def dashboard(self, *projects):
        (self.data / "dashboard.json").write_text(json.dumps({"at": AT, "projects": projects}))

    def registry(self, project_key, team_name, role, **fields):
        path = self.state / project_key
        if team_name != "default":
            path = path / "teams" / team_name
        agents = path / "agents"
        agents.mkdir(parents=True, exist_ok=True)
        (agents / f"{role}.json").write_text(json.dumps({
            "role": role, "kind": "lead" if role == "lead" else "worker", "model": "sol",
            "branch": f"ai/{role}", "state": "running", "pane": "%99", "private": OTHER_PRIVATE,
            **fields,
        }))

    def snapshot(self, when=lambda snapshot: snapshot["at"] == AT):
        deadline = time.monotonic() + 12
        while time.monotonic() <= deadline:
            value = self.feed.snapshot()
            if when(value):
                return value
            time.sleep(0.015)
        self.fail(f"Snapshot never became ready: {value['problems']}")

    def hanging_dashboard(self):
        # The command and its children all ignore TERM, like a stuck pipeline.
        self.teamctl.write_text("""#!/bin/sh
trap '' TERM HUP INT
sleep 30 &
echo "$!" >> "$WOLFMUX_DATA/pids"
sh -c 'echo "$$" >> "$WOLFMUX_DATA/pids"; sleep 30; :' | cat &
echo "$$" >> "$WOLFMUX_DATA/pids"
wait
""")

    def dashboard_pids(self):
        path = self.data / "pids"
        deadline = time.monotonic() + 5
        while time.monotonic() < deadline:
            pids = [int(line) for line in path.read_text().split()] if path.exists() else []
            if len(pids) == 3:
                return pids
            time.sleep(0.02)
        self.fail("the dashboard fixture did not start")

    def assert_gone(self, pids):
        deadline = time.monotonic() + 2
        while any(map(is_alive, pids)) and time.monotonic() < deadline:
            time.sleep(0.02)
        left = [pid for pid in pids if is_alive(pid)]
        for pid in left:
            os.kill(pid, 9)
        self.assertEqual([], left, "dashboard processes outlived the feed")

    def assert_private(self, *values):
        output = json.dumps(values)
        for marker in (BODY, DESCRIPTION, OTHER_PRIVATE):
            self.assertNotIn(marker, output)

    def test_snapshot_refresh_is_gated_and_never_overlaps(self):
        self.feed._next_dashboard_refresh = 108.0
        with patch("feed.monotonic") as clock, patch("feed.Thread") as worker:
            clock.return_value = 107.9
            self.feed.snapshot()
            worker.assert_not_called()

            clock.return_value = 108.0
            self.feed.snapshot()
            worker.return_value.start.assert_called_once()

            clock.return_value = 120.0
            self.feed.snapshot()
            worker.return_value.start.assert_called_once()

    def test_slow_dashboard_pauses_before_starting_another(self):
        with patch("feed.monotonic") as clock, patch("feed.Thread") as worker:
            clock.return_value = 100.0
            self.feed.snapshot()
            clock.return_value = 110.0
            worker.call_args.kwargs["target"]()

            clock.return_value = 111.9
            self.assertEqual(AT, self.feed.snapshot()["at"])
            self.assertEqual(1, worker.return_value.start.call_count)

            clock.return_value = 112.0
            self.feed.snapshot()
            self.assertEqual(2, worker.return_value.start.call_count)

    def test_failed_dashboard_pauses_longer_after_the_timeout(self):
        with patch("feed.monotonic") as clock, patch("feed.Thread") as worker, \
             patch.object(self.feed, "_run_dashboard", side_effect=subprocess.TimeoutExpired("dashboard", 120)):
            clock.return_value = 100.0
            self.feed.snapshot()
            clock.return_value = 220.0
            worker.call_args.kwargs["target"]()

            clock.return_value = 231.9
            self.assertTrue(any("timed out" in problem["what"] for problem in self.feed.snapshot()["problems"]))
            self.assertEqual(1, worker.return_value.start.call_count)

            clock.return_value = 232.0
            self.feed.snapshot()
            self.assertEqual(2, worker.return_value.start.call_count)

    def test_snapshot_joins_tasks_and_four_trouble_kinds(self):
        with closing(sqlite3.connect(self.alpha)) as db, db:
            task_id = add_task(db, SCRIPT_SUBJECT, "west.runner", at(1), priority=0, task_class="code")
            db.execute("UPDATE task SET status='blocked', updated_at=? WHERE id=?", (at(2), task_id))
            add_task(db, HIDDEN_SUBJECT, "default.lead", at(3), "review")
            add_task(db, "closed task", "lead", at(4), "closed")
        with closing(sqlite3.connect(self.beta)) as db, db:
            add_task(db, "Second project's work", "cto.lead", at(5), "in_progress")
        approvals = self.state / "alpha/teams/west/approvals"
        approvals.mkdir(parents=True)
        for index, status in enumerate(("pending", "approved", "denied"), start=1):
            (approvals / f"A{index}.json").write_text(json.dumps({
                "role": "runner", "status": status, "created_at": at(4),
                "summary": OTHER_PRIVATE, "reason": OTHER_PRIVATE,
            }))
        inbox = self.state / "beta/human-inbox"
        inbox.write_text(f"m2\x1fcto.lead\x1f{OTHER_PRIVATE}\x1f{EPOCH + 1}\n"
                         f"invalid\nm1\x1fcto.lead\x1fhello\x1f{EPOCH}\n")
        before = {path: path.read_bytes() for path in (self.alpha, self.beta, inbox)}
        self.assertFalse((self.data / "calls").exists())
        snapshot = self.snapshot()
        self.assertEqual(AT, snapshot["at"])
        self.assertGreaterEqual(snapshot["stale_seconds"], 0)
        self.assertEqual([], snapshot["problems"])
        alpha, beta = snapshot["projects"]
        default, west = alpha["teams"]
        self.assertEqual("stopped", default["state"])
        self.assertEqual("orphaned", west["state"])
        self.assertEqual("running", beta["teams"][0]["state"])
        self.assertTrue(beta["teams"][0]["is_hub"])
        self.assertEqual([HIDDEN_SUBJECT], [task["title"] for task in default["agents"][0]["tasks"]])
        self.assertIsNone(default["agents"][0]["tasks"][0]["class"])
        self.assertIsNone(default["agents"][0]["approval"])
        self.assertTrue(default["agents"][0]["tasks_known"])
        self.assertTrue(west["agents"][0]["tasks_known"])
        self.assertEqual([], west["agents"][0]["tasks"])
        runner = west["agents"][1]
        self.assertEqual(71, runner["context_percent"])
        self.assertEqual([{"id": "t1", "title": SCRIPT_SUBJECT,
                           "status": "blocked", "priority": 0, "since": at(2),
                           "class": "code"}], runner["tasks"])
        self.assertEqual({"since": at(4)}, runner["approval"])
        self.assertEqual("Second project's work", beta["teams"][0]["agents"][0]["tasks"][0]["title"])

        trouble = {row["kind"]: row for row in snapshot["trouble"]}
        self.assertEqual(4, len(snapshot["trouble"]))
        self.assertEqual("alpha/west/runner", trouble["blocked"]["agent"])
        self.assertEqual("alpha/west/lead", trouble["lead_down"]["agent"])
        self.assertEqual("alpha/west/runner", trouble["approval"]["agent"])
        self.assertEqual("beta/cto", trouble["human_mail"]["team"])
        self.assertEqual(2, trouble["human_mail"]["count"])
        self.assertEqual("2026-12-29T08:00:00Z", trouble["human_mail"]["since"])
        for _ in range(5):
            self.feed.snapshot()
        self.assertEqual("call\n", (self.data / "calls").read_text())
        for path, contents in before.items():
            self.assertEqual(contents, path.read_bytes())
        self.assert_private(snapshot)

    def test_event_cursor_tracks_independent_commits_and_orders_pages(self):
        with closing(sqlite3.connect(self.alpha)) as writer:
            writer.execute("PRAGMA journal_mode=WAL")
            with writer:
                add_message(writer, "lead", "west.runner", "historical", at(1))
            initial = self.feed.events(None)
            self.assertEqual([], initial["events"])

            writer.execute("BEGIN IMMEDIATE")
            add_message(writer, "lead", "west.runner", SCRIPT_SUBJECT, at(9))
            with closing(sqlite3.connect(self.beta)) as other, other:
                add_message(other, "alpha:default.lead", "human", HIDDEN_SUBJECT, at(7))
            first = self.feed.events(initial["cursor"], limit=1)
            self.assertEqual([HIDDEN_SUBJECT], [event["subject"] for event in first["events"]])
            self.assertEqual("alpha/default/lead", first["events"][0]["from"])
            self.assertEqual("human", first["events"][0]["to"])
            writer.commit()

            # A later SQLite commit can carry an earlier timestamp, even in the same file.
            with closing(sqlite3.connect(self.alpha)) as other, other:
                add_message(other, "absent", "default.lead", "older stamp", at(3))
            second = self.feed.events(first["cursor"], limit=1)
            self.assertEqual(["older stamp"], [event["subject"] for event in second["events"]])
            self.assertIsNone(second["events"][0]["from"])
            self.assertEqual("alpha/default/lead", second["events"][0]["to"])

            final = self.feed.events(second["cursor"], limit=1)
            self.assertEqual([SCRIPT_SUBJECT], [event["subject"] for event in final["events"]])
            self.assertEqual("alpha/west/runner", final["events"][0]["to"])
            self.assertEqual([], self.feed.events(final["cursor"])["events"])
            self.assertEqual(3, len({item["events"][0]["key"] for item in (first, second, final)}))
            self.assert_private(initial, first, second, final)

    def test_assignments_claims_and_removed_message_audit_tail(self):
        with closing(sqlite3.connect(self.alpha)) as db, db:
            db.execute("INSERT INTO event VALUES(?, 'lead', 'msg_create', 'm99', ?)",
                       (at(1), OTHER_PRIVATE))
        initial = self.feed.events(None)
        with closing(sqlite3.connect(self.alpha)) as db, db:
            db.execute("DELETE FROM event WHERE ref='m99'")
            assigned = add_task(db, SCRIPT_SUBJECT, "west.runner", at(2))
            unassigned = add_task(db, "claimed work", "", at(5))
            for key in (assigned, unassigned, unassigned):
                db.execute("UPDATE task SET status='in_progress', assignee='west.runner', updated_at=?"
                           " WHERE id=?", (at(6), key))
                db.execute("INSERT INTO event VALUES(?, 'west.runner', 'task_claim', ?, '')",
                           (at(6), f"t{key}"))
            db.execute("UPDATE task SET status='closed', updated_at=? WHERE id=?", (at(7), assigned))
            db.execute("INSERT INTO event VALUES(?, 'human', 'task_close', ?, ?)",
                       (at(7), f"t{assigned}", OTHER_PRIVATE))
        response = self.feed.events(initial["cursor"])
        assignments = [event for event in response["events"] if event["kind"] == "task_assigned"]
        self.assertEqual([(f"t{assigned}", "alpha/default/lead", "alpha/west/runner")],
                         [(event["task"], event["from"], event["to"]) for event in assignments])
        claims = [event for event in response["events"] if event["kind"] == "task_claimed"]
        self.assertEqual([f"t{assigned}", f"t{unassigned}"], [event["task"] for event in claims])
        self.assertTrue(all(event["from"] == "alpha/west/runner" for event in claims))
        self.assertEqual(3, len(response["events"]))
        self.assertEqual([], self.feed.events(response["cursor"])["events"])
        self.assert_private(response)

    def test_motion_kinds_and_actors_follow_the_native_audits(self):
        self.registry("alpha", "west", "lead")
        initial = self.feed.events(None)
        with closing(sqlite3.connect(self.alpha)) as db, db:
            key = add_task(db, "review cycle", "west.runner", at(1), status="in_progress")
            for status, actor, kind in (
                ("blocked", "", "task_status"),
                ("in_progress", "", "task_status"),
                ("review", "west.runner", "task_review"),
                ("in_progress", "lead", "task_reopen"),
                ("review", "unregistered", "task_review"),
                ("closed", "human", "task_accept"),
            ):
                db.execute("UPDATE task SET status=?, updated_at=? WHERE id=?", (status, at(2), key))
                db.execute("INSERT INTO event VALUES(?,?,?,?,?)",
                           (at(2), actor, kind, f"t{key}", OTHER_PRIVATE))
            for result in ("ok", "failed"):
                db.execute("INSERT INTO event VALUES(?, 'west.lead', 'lead_rotated', 'lead', ?)",
                           (at(3), json.dumps({"result": result, "why": OTHER_PRIVATE})))
        result = self.feed.events(initial["cursor"])
        self.assertEqual([
            ("task_assigned", "alpha/default/lead", "alpha/west/runner", "task"),
            ("task_blocked", None, "alpha/west/runner", "blocked"),
            ("task_unblocked", None, "alpha/west/runner", "task"),
            ("task_delivered", "alpha/west/runner", "alpha/west/lead", "report"),
            ("task_reopened", "alpha/default/lead", "alpha/west/runner", "task"),
            ("task_delivered", None, "alpha/default/lead", "report"),
            ("task_accepted", "human", "alpha/west/runner", "done"),
            ("agent_rotated", "alpha/west/lead", "alpha/west/lead", "report"),
        ], [(event["kind"], event["from"], event["to"], event["what"])
            for event in result["events"]])
        self.assertTrue(all(event["task"] == f"t{key}" for event in result["events"][:-1]))
        self.assertIsNone(result["events"][-1]["task"])
        self.assert_private(result)

    def test_task_notices_fold_by_reference_in_both_motion_views(self):
        self.registry("alpha", "west", "lead")
        baseline = self.feed.events(None)["cursor"]
        with closing(sqlite3.connect(self.alpha)) as db, db:
            def notice(key, sender, recipient, subject, created):
                msg = add_message(db, sender, recipient, subject, created)
                db.execute("UPDATE msg SET task_id=? WHERE id=?", (key, msg))
                db.execute("INSERT INTO event VALUES(?,?,?,?,?)",
                           (created, sender, "msg_create", f"m{msg}", ""))
                return msg

            def status(key, state, created, audit=None, actor=""):
                db.execute("UPDATE task SET status=?, updated_at=? WHERE id=?", (state, created, key))
                if audit:
                    db.execute("INSERT INTO event VALUES(?,?,?,?,?)",
                               (created, actor, audit, f"t{key}", OTHER_PRIVATE))

            first = add_task(db, "Shared title", "west.runner", at(1))
            second = add_task(db, "Shared title", "west.runner", at(1))
            status(first, "review", at(2), "task_review", "west.runner")
            folded_report = notice(first, "west.runner", "west.lead", "Done: New wording", at(3))
            different_task = notice(second, "west.runner", "west.lead", "Done: New wording", at(3))
            plain_mail = notice(first, "west.runner", "west.lead", "One extra detail", at(4))
            formal_ask = notice(first, "west.runner", "west.lead", "Done: May I move on?", at(4))
            db.execute("INSERT INTO ask(msg_id) VALUES(?)", (formal_ask,))
            status(first, "in_progress", at(5), "task_reopen", "west.lead")
            notice(first, "west.lead", "west.runner", "Reopened: Shared title", at(6))
            status(first, "blocked", at(7), "task_status")
            notice(first, "west.runner", "west.lead", "Blocked: Shared title", at(8))
            status(first, "in_progress", at(9), "task_status")
            unblocked = notice(first, "west.lead", "west.runner", "Unblocked: Shared title", at(10))
            status(first, "review", at(11), "task_review", "west.runner")
            status(first, "closed", at(12), "task_accept", "west.lead")

        events = self.feed.events(baseline)["events"]
        self.assertEqual([f"m{different_task}", f"m{plain_mail}", f"m{formal_ask}"],
                         [event["ref"] for event in events if event["kind"] == "message"])
        self.assertNotIn(f"m{folded_report}", [event["ref"] for event in events])
        self.assertNotIn(f"m{unblocked}", [event["ref"] for event in events])
        self.assertEqual([
            "task_assigned", "task_delivered", "task_reopened", "task_blocked",
            "task_unblocked", "task_delivered", "task_accepted",
        ], [event["kind"] for event in events if event["ref"] == f"t{first}"])

        with patch("feed.time", return_value=EPOCH + 15):
            feed = Feed(str(self.data), str(self.teamctl))
            self.addCleanup(feed.close)
            snapshot = feed.snapshot()
            self.assertEqual(events, snapshot["recent_events"])
            detail = feed.agent_messages(feed.agent_records()["alpha/west/runner"])
            self.assertEqual("Unblocked: Shared title", detail["received"]["title"])
        self.assert_private(events, snapshot, detail)

    def test_plain_titles_and_native_mail_classification(self):
        initial = self.feed.events(None)
        subject = "Re: Re: Answer: 0179 is a separate step"
        hostile = f"Fwd: t640 — {SCRIPT_SUBJECT}\nNew line"
        with closing(sqlite3.connect(self.alpha)) as db, db:
            question = add_message(db, "lead", "west.runner", "Can we merge this branch?", at(1))
            answer = add_message(db, "west.runner", "lead", subject, at(2))
            db.execute("UPDATE msg SET reply_to=? WHERE id=?", (question, answer))
            db.execute("INSERT INTO ask(msg_id,answer_msg_id) VALUES(?, ?)", (question, answer))
            add_message(db, "west.runner", "lead", subject, at(3))
            question = add_message(db, "lead", "west.runner", "When will it ship?", at(4))
            db.execute("INSERT INTO ask(msg_id) VALUES(?)", (question,))
            add_message(db, "lead", "west.runner", "Re: m7168 handover", at(5))
            add_message(db, "absent", "west.runner", "DONE t640 by x", at(6))
            report = add_message(db, "west.runner", "lead", "Done: Scope", at(7))
            db.execute("UPDATE msg SET task_id=640 WHERE id=?", (report,))
            add_message(db, "wolfmux", "human", hostile, at(8))
        result = self.feed.events(initial["cursor"])["events"]
        self.assertEqual([
            ("Can we merge this branch?", "merge ask"),
            ("0179 is a separate step", "answer"),
            ("0179 is a separate step", "message"),
            ("When will it ship?", "question"),
            ("handover", "message"),
            ("DONE t640 by x", "message"),
            ("Done: Scope", "report"),
            (SCRIPT_SUBJECT + " New line", "message"),
        ], [(event["title"], event["what"]) for event in result])
        self.assertIsNone(result[5]["from"])
        self.assertIsNone(result[5]["task"])
        self.assertEqual("t640", result[6]["task"])
        self.assertEqual(("wolfmux", "human", hostile),
                         (result[7]["from"], result[7]["to"], result[7]["subject"]))
        self.assertEqual({"key", "at", "kind", "from", "to", "ref", "task", "subject", "title", "what"},
                         result[7].keys())
        self.assert_private(result)

    def test_recent_events_are_bounded_and_present_at_startup(self):
        base = self.feed.events(None)["cursor"]
        with closing(sqlite3.connect(self.alpha)) as db, db:
            add_message(db, "lead", "west.runner", "too old", "2026-12-29T07:44:59Z")
            add_message(db, "lead", "west.runner", "in the future", at(1))
            for index in range(43):
                add_message(db, "lead", "west.runner", f"team alpha {index}", "2026-12-29T07:55:00Z")
        with closing(sqlite3.connect(self.beta)) as db, db:
            for index in range(41):
                add_message(db, "cto.lead", "human", f"team beta {index}", "2026-12-29T07:58:00Z")
            add_task(db, "recent task", "cto.lead", AT)
        with patch("feed.time", return_value=EPOCH):
            feed = Feed(str(self.data), str(self.teamctl))
            self.addCleanup(feed.close)
            first = feed.snapshot()
            self.assertIn("Live state is still being read", first["problems"][0]["what"])
            streamed = feed.events(base)["events"]
            expected = [event for event in streamed if "2026-12-29T07:45:00Z" <= event["at"] <= AT][-80:]
            self.assertEqual(80, len(first["recent_events"]))
            self.assertEqual(expected, first["recent_events"])
            self.assertEqual("task_assigned", first["recent_events"][-1]["kind"])
            with closing(sqlite3.connect(self.beta)) as db, db:
                add_message(db, "cto.lead", "human", "new within the window", AT)
            feed._recent_refreshed -= 6
            self.assertIn("new within the window",
                          [event["title"] for event in feed.snapshot()["recent_events"]])
            self.assert_private(first)

    def test_agent_mail_uses_exact_identity_and_newest_id_without_reading_body(self):
        self.registry("alpha", "west", "runner-extra")
        self.dashboard(project("alpha", team("west", agent("runner"), agent("runner-extra")),
                               team("default", agent("lead", "lead"))),
                       project("beta", team("cto", agent("lead", "lead"))))
        with closing(sqlite3.connect(self.alpha)) as db, db:
            add_message(db, "west.runner", "lead", "Earlier send with newer timestamp", at(9))
            add_message(db, "west.runner", "human", "Re: m7168 handover", at(1))
            add_message(db, "lead", "west.runner", "Earlier receipt with newer timestamp", at(9))
            add_message(db, "wolfmux", "west.runner", "Answer: Delivery reminder", at(2))
            add_message(db, "west.runner-extra", "lead", "Prefix sender", at(3))
            add_message(db, "lead", "west.runner-extra", "Prefix receiver", at(3))
        snapshot = self.snapshot()
        records = self.feed.agent_records()
        connect = sqlite3.connect
        forbidden = []

        def open_without_bodies(*args, **kwargs):
            db = connect(*args, **kwargs)

            def authorize(action, table, column, *_):
                if action == sqlite3.SQLITE_READ and (table, column) == ("msg", "body"):
                    forbidden.append(column)
                    return sqlite3.SQLITE_DENY
                return sqlite3.SQLITE_OK

            db.set_authorizer(authorize)
            return db

        with patch("feed.sqlite3.connect", side_effect=open_without_bodies):
            detail = self.feed.agent_messages(records["alpha/west/runner"])
            empty = self.feed.agent_messages(records["beta/cto/lead"])
        self.assertEqual({
            "sent": {"title": "handover", "who": "human", "what": "message", "at": at(1)},
            "received": {"title": "Delivery reminder", "who": "wolfmux", "what": "message", "at": at(2)},
        }, {key: detail[key] for key in ("sent", "received")})
        self.assertEqual({"sent": None, "received": None},
                         {key: empty[key] for key in ("sent", "received")})
        self.assertEqual([], forbidden)
        self.assert_private(snapshot, detail, empty)

    def test_agent_open_counts_and_previews_follow_exact_native_rows(self):
        self.registry("alpha", "west", "runner-extra")
        self.dashboard(project("alpha", team("west", agent("runner"), agent("runner-extra")),
                               team("default", agent("lead", "lead"))),
                       project("beta", team("cto", agent("lead", "lead"))))
        with closing(sqlite3.connect(self.alpha)) as db, db:
            def ask(sender, recipient, subject, second, state="open", answered=None):
                message = add_message(db, sender, recipient, subject, at(second))
                db.execute("INSERT INTO ask(msg_id,answer_msg_id,state,asker,recipient)"
                           " VALUES(?,?,?,?,?)", (message, answered, state, sender, recipient))
                return message

            add_message(db, "lead", "west.runner", "Earlier unread", at(1))
            ask("lead", "west.runner", "Can we merge the fixture?", 2)
            outgoing = ask("west.runner", "lead", "Re: m77 May I proceed?", 3)
            ask("human", "west.runner", "Human request", 4)
            ask("lead", "west.runner", "Already answered", 5, state="answered", answered=outgoing)
            ask("lead", "west.runner", "Inconsistent answered row", 6, answered=outgoing)
            ask("lead", "west.runner", "Newest pending question", 7)
            add_message(db, "wolfmux", "west.runner", "Re: Answer: Schedule updated", at(8))
            seen = add_message(db, "lead", "west.runner", "Read before refresh", at(9))
            db.execute("UPDATE msg SET status='closed' WHERE id=?", (seen,))
            ask("lead", "west.runner-extra", "Only the longer identity", 10)

        before = self.alpha.read_bytes()
        snapshot = self.snapshot()
        records = self.feed.agent_records()
        with patch("feed._store", side_effect=OSError):
            detail = self.feed.agent_messages(records["alpha/west/runner"])
        self.assertEqual({
            "mail": 7,
            "mail_items": [
                {"what": "message", "title": "Schedule updated", "who": "wolfmux", "at": at(8)},
                {"what": "question", "title": "Newest pending question", "who": "alpha/default/lead", "at": at(7)},
                {"what": "question", "title": "Inconsistent answered row", "who": "alpha/default/lead", "at": at(6)},
            ],
            "asks": 4,
            "ask_items": [
                {"title": "Newest pending question", "who": "alpha/default/lead", "at": at(7), "direction": "asked"},
                {"title": "Human request", "who": "human", "at": at(4), "direction": "asked"},
                {"title": "May I proceed?", "who": "alpha/default/lead", "at": at(3), "direction": "waits_for"},
            ],
        }, detail["open"])
        with feed_module._store(self.alpha) as (db, _):
            self.assertEqual("open", db.execute("SELECT status FROM msg WHERE id=1").fetchone()[0])
        empty = self.feed.agent_messages(records["beta/cto/lead"])["open"]
        self.assertEqual({"mail": 0, "mail_items": [], "asks": 0, "ask_items": []}, empty)
        self.assertEqual(1, self.feed.agent_messages(records["alpha/west/runner-extra"])["open"]["mail"])
        self.assertEqual(before, self.alpha.read_bytes())
        self.assert_private(snapshot, detail, empty)
        self.assertNotIn("mail_items", json.dumps(snapshot))
        with closing(sqlite3.connect(self.alpha)) as db, db:
            db.execute("UPDATE msg SET status='closed' WHERE id=1")
            db.execute("UPDATE ask SET state='answered' WHERE msg_id=?", (outgoing,))
        self.assertEqual(7, self.feed.agent_messages(records["alpha/west/runner"])["open"]["mail"])
        self.feed._next_dashboard_refresh = float("-inf")
        self.snapshot(lambda _: self.feed.agent_records() is not records)
        refreshed = self.feed.agent_messages(self.feed.agent_records()["alpha/west/runner"])["open"]
        self.assertEqual((6, 3), (refreshed["mail"], refreshed["asks"]))

    def test_open_unknown_and_empty_sources_are_independent(self):
        with closing(sqlite3.connect(self.alpha)) as db, db:
            db.execute("DROP TABLE ask")
            add_message(db, "lead", "west.runner", "Pending mail", at(1))
        with closing(sqlite3.connect(self.beta)) as db, db:
            db.executescript("""
                DROP TABLE msg;
                CREATE TABLE msg(id INTEGER PRIMARY KEY, sender TEXT, recipient TEXT,
                                 subject TEXT, body TEXT, created_at TEXT, reply_to INTEGER, task_id INTEGER);
            """)
            message = add_message(db, "cto.lead", "human", "Clearance?", at(2))
            db.execute("INSERT INTO ask(msg_id,asker,recipient) VALUES(?,?,?)",
                       (message, "cto.lead", "human"))
        self.dashboard(project("alpha", team("west", agent("runner"))),
                       project("beta", team("cto", agent("lead", "lead"))),
                       project("lost", team("default", agent("lead", "lead"))))
        self.registry("lost", "default", "lead")
        self.snapshot()
        records = self.feed.agent_records()
        by_agent = {key: self.feed.agent_messages(record)["open"] for key, record in records.items()}
        alpha = by_agent["alpha/west/runner"]
        self.assertEqual((1, None, None), (alpha["mail"], alpha["asks"], alpha["ask_items"]))
        beta = by_agent["beta/cto/lead"]
        self.assertEqual((None, None, 1), (beta["mail"], beta["mail_items"], beta["asks"]))
        self.assertEqual("waits_for", beta["ask_items"][0]["direction"])
        self.assertEqual({"mail": None, "mail_items": None, "asks": None, "ask_items": None},
                         by_agent["lost/default/lead"])

    def test_agent_index_omits_ambiguous_ids_and_does_not_expose_private_records(self):
        duplicate = self.state / "alpha/teams/west/agents/other.json"
        duplicate.write_text(json.dumps({"role": "runner", "workdir": OTHER_PRIVATE}))
        hub_lead = self.state / "beta/teams/cto/agents/lead.json"
        hub_lead.write_text(json.dumps({"role": "lead", "kind": "lead", "workdir": OTHER_PRIVATE}))
        first = self.snapshot()
        records = self.feed.agent_records()
        self.assertNotIn("alpha/west/runner", records)
        self.assertEqual(OTHER_PRIVATE, records["beta/cto/lead"]["workdir"])
        self.assert_private(first)

    def test_agent_creation_time_is_the_registry_fact_in_provisional_and_live_snapshots(self):
        self.feed.close()
        created = "2025-04-18T12:35:20Z"
        self.registry("alpha", "west", "runner", created_at=created)
        self.registry("alpha", "default", "lead", created_at=created)
        self.registry("beta", "cto", "lead", created_at=f"<bad>{OTHER_PRIVATE}")
        self.feed = Feed(str(self.data), str(self.teamctl))
        for value in (self.feed.snapshot(), self.snapshot()):
            agents = {agent["id"]: agent for project in value["projects"]
                      for team in project["teams"] for agent in team["agents"]}
            self.assertEqual(created, agents["alpha/west/runner"].get("created_at"))
            self.assertEqual(created, agents["alpha/default/lead"].get("created_at"))
            self.assertNotIn("created_at", agents["beta/cto/lead"])
            self.assert_private(value)

    def test_team_lead_role_comes_from_the_registry_not_a_dashboard_entry(self):
        snapshot = self.snapshot()
        alpha = next(project for project in snapshot["projects"] if project["id"] == "alpha")
        west = next(team for team in alpha["teams"] if team["name"] == "west")
        self.assertTrue(any(agent["kind"] == "lead" for agent in west["agents"]))
        self.assertNotIn("lead_role", west)
        self.feed.close()
        self.registry("alpha", "west", "lead")
        self.feed = Feed(str(self.data), str(self.teamctl))
        for value in (self.feed.snapshot(), self.snapshot()):
            teams = {team["id"]: team for project in value["projects"] for team in project["teams"]}
            self.assertEqual("lead", teams["alpha/west"]["lead_role"])

    def test_agent_index_view_is_read_only_and_stable_until_refresh(self):
        first = self.feed.agent_records()
        self.assertIs(first, self.feed.agent_records())
        with self.assertRaises(TypeError):
            first["new"] = {}
        self.snapshot()
        refreshed = self.feed.agent_records()
        self.assertIsNot(first, refreshed)
        self.assertIs(refreshed, self.feed.agent_records())
        self.assertEqual(first.keys(), refreshed.keys())

    def test_doing_is_background_only_and_missing_steps_are_silent(self):
        with patch.dict("sys.modules", {"steps": None}):
            first = self.snapshot()
        self.assertTrue(all(agent["doing"] is None for project in first["projects"]
                            for team in project["teams"] for agent in team["agents"]))
        calls = []
        known = {"kind": "testing", "text": "Running tests", "at": AT, "result": None}

        def latest(record, *, deadline):
            calls.append((record["role"], deadline, current_thread()))
            if record["role"] == "runner":
                raise RecursionError(OTHER_PRIVATE)
            return known

        self.feed._next_dashboard_refresh = float("-inf")
        stderr = io.StringIO()
        with patch.dict("sys.modules", {"steps": SimpleNamespace(latest=latest)}), redirect_stderr(stderr):
            updated = self.snapshot(lambda value: any(
                agent["doing"] for project in value["projects"] for team in project["teams"]
                for agent in team["agents"]
            ))
        self.assertEqual(["runner", "lead"], [call[0] for call in calls])
        self.assertEqual(1, len({call[1] for call in calls}))
        self.assertTrue(all(thread is not main_thread() for _, _, thread in calls))
        self.assertIsNone(updated["projects"][0]["teams"][1]["agents"][1]["doing"])
        self.assertEqual(known, updated["projects"][1]["teams"][0]["agents"][0]["doing"])
        self.assertEqual("", stderr.getvalue())
        self.assert_private(updated)

    def test_snapshot_lists_blocked_tasks_with_bounded_latest_note(self):
        note = "<img src=x onerror=alert(1)>\nwaiting for a <review>\n" + "😀" * 600
        with closing(sqlite3.connect(self.alpha)) as db, db:
            unassigned = add_task(db, "Needs assignment", "", at(3), status="blocked")
            running = add_task(db, "Needs input", "west.runner", at(4), status="blocked")
            stopped = add_task(db, "Waiting offline", "west.lead", at(5), status="blocked")
            open_task = add_task(db, "Other work", "west.runner", at(6))
            db.execute("UPDATE task SET notes = ? WHERE id = ?",
                       (f"west.runner {at(1)}: {OTHER_PRIVATE}\nwest.runner {at(4)}: {note}", running))
            db.execute("UPDATE task SET notes = ? WHERE id = ?",
                       (f"west.runner {at(6)}: {OTHER_PRIVATE}", open_task))
        with closing(sqlite3.connect(self.beta)) as db, db:
            same_id = add_task(db, "Separate project", "cto.lead", at(2), status="blocked")
            db.execute("UPDATE task SET notes = ? WHERE id = ?",
                       (f"cto.lead {at(2)}: Needs a decision\nsecond line", same_id))
        older = self.store("older", SCHEMA.replace(", notes TEXT DEFAULT ''", ""))
        with closing(sqlite3.connect(older)) as db, db:
            add_task(db, "Historical task", "", at(1), status="blocked")

        snapshot = self.snapshot()
        rows = {(row["project"], row["task"]): row for row in snapshot["blocked"]}
        self.assertEqual(unassigned, same_id)
        self.assertEqual(5, len(rows))
        self.assertEqual({
            "project": "alpha", "team": None, "agent": None, "task": f"t{unassigned}",
            "title": "Needs assignment", "since": at(3), "why": "", "agent_running": None,
        }, rows["alpha", f"t{unassigned}"])
        self.assertEqual({
            "project": "alpha", "team": "alpha/west", "agent": "alpha/west/runner", "task": f"t{running}",
            "title": "Needs input", "since": at(4), "why": note[:597] + "...", "agent_running": True,
        }, rows["alpha", f"t{running}"])
        self.assertFalse(rows["alpha", f"t{stopped}"]["agent_running"])
        self.assertEqual("Needs a decision\nsecond line", rows["beta", f"t{same_id}"]["why"])
        self.assertEqual("", rows["older", "t1"]["why"])
        self.assert_private(snapshot)

        with closing(sqlite3.connect(self.alpha)) as db, db:
            db.execute("UPDATE task SET status = 'in_progress', updated_at = ? WHERE id = ?", (at(7), running))
        self.feed._next_dashboard_refresh = float("-inf")
        updated = self.snapshot(lambda value: len(value["blocked"]) == 4)
        self.assertNotIn(("alpha", f"t{running}"), {(row["project"], row["task"]) for row in updated["blocked"]})

    def test_blocked_reason_replaces_invalid_utf8_and_clips_after_600_characters(self):
        cases = {
            "Invalid UTF-8": (b"Needs reviewer \xff\xe2\x82\xac", "Needs reviewer \ufffd€"),
            "600 characters": (("😀" * 600).encode(), "😀" * 600),
            "601 characters": (("😀" * 601).encode(), "😀" * 597 + "..."),
        }
        with closing(sqlite3.connect(self.alpha)) as db, db:
            header = f"west.runner {at(2)}: ".encode()
            for title, (raw_note, _) in cases.items():
                task = add_task(db, title, "west.runner", at(2), status="blocked")
                db.execute("UPDATE task SET notes = CAST(? AS TEXT) WHERE id = ?", (header + raw_note, task))

        snapshot = self.snapshot()
        self.assertEqual([], snapshot["problems"])
        self.assertEqual({title: why for title, (_, why) in cases.items()},
                         {row["title"]: row["why"] for row in snapshot["blocked"]})

    @patch.object(asks, "PROJECT", re.compile(r"[a-z]+"))
    @patch.object(asks, "project_root", return_value=Path("/fixture"))
    def test_snapshot_lists_all_open_human_asks_across_projects(self, _root):
        empty_store = self.store("empty")
        with closing(sqlite3.connect(empty_store)) as db, db:
            db.execute("DROP TABLE ask")
        self.store("clear")
        self.dashboard(project("alpha", team("west", agent("runner"))), project("missing"))
        with closing(sqlite3.connect(self.alpha)) as db, db:
            for index in range(5):
                msg = add_message(db, "west.runner", "human", f"Open {index}", at(index))
                db.execute("INSERT INTO ask(msg_id, asker, recipient) VALUES(?, 'west.runner', 'human')",
                           (msg,))
            other = add_message(db, "west.runner", "west.lead", "Internal question", at(6))
            db.execute("INSERT INTO ask(msg_id, asker, recipient) VALUES(?, 'west.runner', 'west.lead')",
                       (other,))
            answered = add_message(db, "west.runner", "human", "Already answered", at(7))
            db.execute("INSERT INTO ask(msg_id, asker, recipient, answer_msg_id)"
                       " VALUES(?, 'west.runner', 'human', ?)", (answered, other))
            add_message(db, "west.runner", "human", "Ordinary mail", at(8))
        with closing(sqlite3.connect(self.beta)) as db, db:
            custom = add_message(db, "retired.worker", "operator", "Question for the operator", at(2))
            db.execute("INSERT INTO ask(msg_id, asker, recipient) VALUES(?, 'retired.worker', 'operator')",
                       (custom,))
            db.execute("INSERT INTO event VALUES(?, 'retired.worker', 'msg_human', ?, '')",
                       (at(2), f"m{custom}"))
            current = add_message(db, "retired.worker", "human", "Question for the current human", at(3))
            db.execute("INSERT INTO ask(msg_id, asker, recipient) VALUES(?, 'retired.worker', 'human')", (current,))

        snapshot = self.snapshot()
        rows = {item["key"]: item for item in snapshot["trouble"] if item["kind"] == "human_ask"}
        self.assertEqual({"alpha": 5, "beta": 1, "clear": 0, "empty": None, "missing": None},
                         {item["id"]: item["human_ask_count"] for item in snapshot["projects"]})
        self.assertEqual({"beta/msg/2", *(f"alpha/msg/{index}" for index in range(1, 6))}, rows.keys())
        self.assertEqual({
            "kind": "human_ask", "id": "m1", "key": "alpha/msg/1", "subject": "Open 0",
            "text": "Open 0", "since": at(0), "asker": "alpha/west/runner",
            "agent": "alpha/west/runner", "team": "alpha/west", "count": None,
        }, rows["alpha/msg/1"])
        self.assertIsNone(rows["beta/msg/2"]["asker"])
        self.assert_private({key: value for key, value in snapshot.items() if key != "human_requests"})
        requests = snapshot["human_requests"]
        self.assertEqual(6, requests["count"])
        legacy = next(card for card in requests["asks"] if card["project"] == "alpha" and card["id"] == "m1")
        self.assertEqual(("legacy", "Open 0", BODY, "open"),
                         (legacy["kind"], legacy["title"], legacy["body"], legacy["status"]))
        self.assertTrue({"action", "options", "deadline_at", "fallback"}.isdisjoint(legacy))
        detail = self.feed.agent_records()["alpha/west/runner"]["open"]
        self.assertEqual(6, detail["asks"])
        self.assertEqual(3, len(detail["ask_items"]))

        with closing(sqlite3.connect(self.alpha)) as db, db:
            db.execute("UPDATE ask SET state = 'withdrawn' WHERE msg_id = 1")
            db.execute("UPDATE ask SET state = 'answered' WHERE msg_id = 2")
        self.feed._next_dashboard_refresh = float("-inf")
        updated = self.snapshot(lambda value: value["projects"][0].get("human_ask_count") == 3)
        self.assertEqual({"alpha/msg/3", "alpha/msg/4", "alpha/msg/5", "beta/msg/2"},
                         {item["key"] for item in updated["trouble"] if item["kind"] == "human_ask"})

    @patch.object(asks, "PROJECT", re.compile(r"[a-z]+"))
    @patch.object(asks, "project_root", return_value=Path("/fixture"))
    def test_human_request_cards_order_digest_and_recent_receipts(self, _root):
        moment = feed_module._iso(time.time())
        yesterday = feed_module._iso(time.time() - 90000)
        card = {
            "kind": "approval", "action": "Approve a test email",
            "why": "Only you can approve external email.", "context": ["The draft is ready.", "One recipient."],
            "options": [{"label": "Approve", "effect": "Send the test email."},
                        {"label": "Wait", "effect": "Keep the draft."}], "body": BODY,
        }
        deadline = "2099-12-30T09:00:00+05:00"
        remote_deadline = "2099-12-30T03:59:59Z"
        with closing(sqlite3.connect(self.alpha)) as db, db:
            def file_request(text, at, *, state="open", card=card, terminal_at="", deadline="", shown=False):
                msg = add_message(db, "west.runner", "human", text, at)
                reply = add_message(db, "human", "west.runner", "Re: " + text, terminal_at) if state == "answered" else None
                if reply:
                    db.execute("UPDATE msg SET body='Wait', reply_to=? WHERE id=?", (msg, reply))
                    info = {"via": "map", "reply": f"m{reply}"}
                    if shown:
                        info["shown"] = 1
                    db.execute("INSERT INTO event VALUES(?, 'human', 'ask_answer', ?, ?)",
                               (terminal_at, f"m{msg}", json.dumps(info)))
                db.execute("INSERT INTO ask(msg_id,asker,recipient,state,answer_msg_id,answered_at,"
                           " defaulted_at,due_at,default_text) VALUES(?, 'west.runner', 'human', ?, ?, ?, ?, ?, ?)",
                           (msg, state, reply, terminal_at if reply else "",
                            terminal_at if state == "defaulted" else "", deadline, card.get("fallback", "")))
                db.execute("INSERT INTO event VALUES(?, 'west.runner', 'ask_create', ?, ?)",
                           (at, f"m{msg}", json.dumps({"card": card})))
                if state == "withdrawn":
                    db.execute("INSERT INTO event VALUES(?, 'west.runner', 'ask_withdraw', ?, '{}')",
                               (terminal_at, f"m{msg}"))
                return f"m{msg}"

            first = file_request("A", at(1))
            timed = {**card, "deadline_at": deadline, "fallback": "Keep the draft.", "default_option_index": 1}
            second = file_request("B", at(2), card=timed, deadline=deadline)
            earlier = file_request("C", at(3), card={**timed, "deadline_at": remote_deadline}, deadline=remote_deadline)
            answered = file_request("D", at(4), state="answered", terminal_at=moment, shown=True)
            expired = file_request("E", at(5), card=timed, state="defaulted", terminal_at=moment, deadline=deadline)
            withdrawn = file_request("F", at(6), state="withdrawn", terminal_at=moment)
            old = file_request("G", at(7), state="answered", terminal_at=yesterday)
            manual = file_request("H", at(8), state="answered", terminal_at=moment)

        requests = self.snapshot()["human_requests"]
        self.assertEqual({**requests, "refused_characters": asks.REFUSED_IN_TEXT},
                         asks.MapAsks(self.feed).response())
        self.assertEqual([earlier, second, first], [item["id"] for item in requests["asks"]])
        self.assertEqual(3, requests["count"])
        timed_result, still_waiting = requests["asks"][1:]
        self.assertEqual((deadline, "Keep the draft.", 1),
                         (timed_result["deadline_at"], timed_result["fallback"], timed_result["default_option_index"]))
        self.assertNotIn("default_option_index", still_waiting)
        self.assertEqual(("human", "west", "open"), tuple(still_waiting[k] for k in ("waiting_on", "team_label", "status")))
        receipts = {row["id"]: row for row in requests["receipts"]}
        self.assertEqual({answered, expired, withdrawn, manual}, receipts.keys())
        self.assertEqual(("answered", "Wait", "Keep the draft.", moment),
                         tuple(receipts[answered][k] for k in ("status", "answer", "next_step", "answered_at")))
        self.assertEqual(("expired", "Keep the draft."), tuple(receipts[expired][k] for k in ("status", "next_step")))
        self.assertEqual("withdrawn", receipts[withdrawn]["status"])
        self.assertNotIn(old, receipts)
        self.assertNotIn("answer", receipts[withdrawn])
        self.assertTrue({"answer", "next_step", "body"}.isdisjoint(receipts[manual]))
        self.assertTrue(all("body" not in row for row in receipts.values()))
        with closing(sqlite3.connect(self.alpha)) as db, db:
            db.execute("UPDATE event SET detail=json_set(detail, '$.card.why', 'New explanation.') "
                       "WHERE kind='ask_create' AND ref=?", (first,))
        now = asks.read_asks(self.alpha, [first])[first]
        self.assertEqual("changed", asks.problem("alpha", still_waiting, now)[0])

    def test_waiting_requires_an_open_unanswered_native_ask_or_pending_approval(self):
        with closing(sqlite3.connect(self.alpha)) as db, db:
            genuine = add_message(db, "west.runner", "west.lead", "May I proceed?", at(3))
            db.execute("INSERT INTO ask(msg_id, asker, recipient) VALUES(?,?,?)",
                       (genuine, "west.runner", "west.lead"))
            closed = add_message(db, "west.runner", "human", "Old request", at(5))
            db.execute("INSERT INTO ask(msg_id, state, asker, recipient) VALUES(?, 'answered', ?, ?)",
                       (closed, "west.runner", "human"))
        with closing(sqlite3.connect(self.beta)) as db, db:
            add_message(db, "cto.lead", "human", "Can you reply?", at(4))
        with patch.dict("sys.modules", {"steps": None}):
            first = self.snapshot()
        runner = first["projects"][0]["teams"][1]["agents"][1]
        expected = {"kind": "waiting", "text": "Waiting for an answer from its lead",
                    "at": at(3), "result": None}
        self.assertEqual(expected, runner["doing"])
        self.assertEqual(expected, self.feed.agent_records()["alpha/west/runner"]["waiting"])
        self.assertIsNone(first["projects"][1]["teams"][0]["agents"][0]["doing"])

        approvals = self.state / "alpha/teams/west/approvals"
        approvals.mkdir(parents=True)
        (approvals / "A1.json").write_text(json.dumps({
            "role": "runner", "status": "pending", "created_at": at(6),
        }))
        with closing(sqlite3.connect(self.beta)) as db, db:
            human_ask = add_message(db, "cto.lead", "human", "May I continue?", at(7))
            db.execute("INSERT INTO ask(msg_id, asker, recipient) VALUES(?,?,?)",
                       (human_ask, "cto.lead", "human"))
        waiting = {"kind": "waiting", "text": "Waiting for a permission", "at": at(6), "result": None}
        self.feed._next_dashboard_refresh = float("-inf")
        with patch.dict("sys.modules", {"steps": None}):
            updated = self.snapshot(lambda value: any(item["kind"] == "approval" for item in value["trouble"]))
        self.assertEqual(waiting, updated["projects"][0]["teams"][1]["agents"][1]["doing"])
        self.assertEqual({"kind": "waiting", "text": "Waiting for an answer",
                          "at": at(7), "result": None}, updated["projects"][1]["teams"][0]["agents"][0]["doing"])

    def test_doing_stops_after_one_shared_deadline(self):
        tick = [100.0]
        calls = []

        def latest(record, *, deadline):
            calls.append((record["role"], deadline))
            tick[0] += 2.5
            return {"kind": "reading", "text": "Reading a file", "at": AT, "result": None}

        with patch("feed.monotonic", side_effect=lambda: tick[0]), \
             patch.dict("sys.modules", {"steps": SimpleNamespace(latest=latest)}):
            snapshot, _ = self.feed._collect()
        self.assertEqual([("runner", 102.0)], calls)
        self.assertTrue(all(agent["doing"] is None for project in snapshot["projects"]
                            for team in project["teams"] for agent in team["agents"]))

    def test_team_counts_focus_and_oldest_approval(self):
        midnight = datetime.combine(date.today(), wall_time.min).astimezone(timezone.utc)
        before_midnight = (midnight - timedelta(seconds=1)).strftime("%Y-%m-%dT%H:%M:%SZ")
        after_midnight = midnight.strftime("%Y-%m-%dT%H:%M:%SZ")
        with closing(sqlite3.connect(self.alpha)) as db, db:
            add_task(db, "waiting", "west.runner", at(1), priority=0)
            add_task(db, "routine", "west.runner", at(2), "in_progress", priority=3)
            urgent = add_task(db, "urgent", "west.runner", at(3), "in_progress", priority=1)
            add_task(db, "tie", "west.runner", at(4), "in_progress", priority=1)
            add_task(db, "stuck", "west.runner", at(5), "blocked")
            add_task(db, "waiting for review", "west.runner", at(6), "review")
            add_task(db, "still counted after worker removed", "west.retired", at(7))
            failed = add_task(db, "failed", "west.runner", after_midnight, "closed")
            db.execute("UPDATE task SET failed=1 WHERE id=?", (failed,))
            add_task(db, "yesterday", "west.runner", before_midnight, "closed")
            add_task(db, "new day", "west.runner", after_midnight, "closed")
            add_task(db, "different team", "lead", after_midnight, "closed")
        approvals = self.state / "alpha/teams/west/approvals"
        approvals.mkdir(parents=True)
        for key, second in (("A1", 9), ("A2", 8)):
            (approvals / f"{key}.json").write_text(json.dumps({
                "role": "runner", "status": "pending", "created_at": at(second),
            }))
        snapshot = self.snapshot()
        default, west = snapshot["projects"][0]["teams"]
        self.assertEqual({"open": 2, "in_progress": 3, "blocked": 1, "review": 1,
                          "done_today": 1}, west["counts"])
        self.assertEqual({"id": f"t{urgent}", "title": "urgent", "agent": "alpha/west/runner"},
                         west["focus"])
        self.assertEqual({"since": at(8)}, west["agents"][1]["approval"])
        self.assertEqual({"open": 0, "in_progress": 0, "blocked": 0, "review": 0,
                          "done_today": 1}, default["counts"])
        self.assertIsNone(default["focus"])
        self.assert_private(snapshot)

    def test_optional_information_is_null_on_older_schema(self):
        self.store("old", """
            CREATE TABLE meta(schema_version INTEGER);
            INSERT INTO meta VALUES(1);
            CREATE TABLE task(id INTEGER PRIMARY KEY, title TEXT, status TEXT, priority INTEGER,
                              assignee TEXT);
            INSERT INTO task VALUES(1, 'Old work', 'in_progress', 2, 'lead');
        """)
        self.dashboard(project("old", team("default", agent("lead", "lead"))))
        snapshot = self.snapshot(lambda value: any(p["id"] == "old" for p in value["projects"]))
        team_view = next(project["teams"][0] for project in snapshot["projects"] if project["id"] == "old")
        self.assertEqual({"open": 0, "in_progress": 1, "blocked": 0, "review": 0,
                          "done_today": None}, team_view["counts"])
        self.assertEqual({"id": "t1", "title": "Old work", "agent": "old/default/lead"}, team_view["focus"])
        lead = team_view["agents"][0]
        self.assertIsNone(lead["approval"])
        self.assertIsNone(lead["tasks"][0]["class"])
        self.assertIsNone(lead["tasks"][0]["since"])
        self.assertIn({"project": "old", "what": "Older store schema"}, snapshot["problems"])

    def test_missing_locked_and_old_stores_leave_dashboard_and_cursor_usable(self):
        self.dashboard(project("alpha", team("default", agent("lead", "lead"))),
                       project("beta"), project("missing"), project("old"))
        (self.state / "missing").mkdir()
        self.store("old", "CREATE TABLE meta(schema_version INTEGER); INSERT INTO meta VALUES(1);")
        baseline = self.feed.events(None)
        with closing(sqlite3.connect(self.alpha)) as db:
            db.execute("BEGIN EXCLUSIVE")
            add_message(db, "lead", "human", "locked project recovers", at(4))
            with closing(sqlite3.connect(self.beta)) as other, other:
                add_message(other, "cto.lead", "human", "another store stays readable", at(5))
            value = self.snapshot()
            self.assertEqual({"alpha": "Store busy", "missing": "Store missing", "old": "Older store schema"},
                             {problem["project"]: problem["what"] for problem in value["problems"]})
            self.assertEqual({"alpha", "beta", "missing", "old"},
                             {project["id"] for project in value["projects"]})
            self.assertEqual({"open": None, "in_progress": None, "blocked": None, "review": None,
                              "done_today": None}, value["projects"][0]["teams"][0]["counts"])
            first = self.feed.events(baseline["cursor"])
            self.assertEqual(["another store stays readable"], [event["subject"] for event in first["events"]])
            db.commit()

        recovered = self.feed.events(first["cursor"])
        self.assertEqual(["locked project recovers"], [event["subject"] for event in recovered["events"]])
        self.assertEqual([], self.feed.events(recovered["cursor"])["events"])
        self.assert_private(value, first, recovered)

    def lock(self, folder, mode):
        self.addCleanup(folder.chmod, 0o700)
        folder.chmod(mode)
        if os.access(folder, os.R_OK | os.X_OK):
            folder.chmod(0o700)
            self.skipTest("this user can read a folder without permission, as root can")

    def sampled(self):
        return self.snapshot(lambda value: not any(
            problem["what"] == "Live state is still being read." for problem in value["problems"]))

    def restart(self):
        self.feed.close()
        self.feed = Feed(str(self.data), str(self.teamctl))
        return self.feed._cache

    def test_an_unreadable_folder_in_one_project_is_reported_and_leaves_the_others(self):
        # Before Python 3.14 pathlib raises PermissionError where a parent folder cannot be searched.
        reading = {"project": None, "what": "Live state is still being read."}
        folder_problem = {"project": "alpha", "what": "Team folder unreadable"}
        store_problem = {"project": "alpha", "what": "Store unreadable"}
        alpha = self.state / "alpha"
        west = alpha / "teams/west"
        for folder in (alpha, west):
            (folder / "approvals").mkdir()
            (folder / "approvals/A1.json").write_text("{}")
        folders = (alpha, alpha / "agents", alpha / "approvals", alpha / "teams",
                   west, west / "agents", west / "approvals")
        for folder in folders:
            for mode in (0, 0o400):
                with self.subTest(folder=str(folder.relative_to(self.state)), mode=oct(mode)):
                    self.lock(folder, mode)
                    try:
                        started = self.restart()
                        self.assertEqual([reading, folder_problem], started["problems"])
                        self.assertIn("beta", [project["id"] for project in started["projects"]])
                        self.assertIn("beta/cto/lead", self.feed.agent_records())
                        if folder not in (alpha, alpha / "agents"):
                            self.assertIn("alpha/default/lead", self.feed.agent_records())
                        value = self.sampled()
                        self.assertEqual(["alpha", "beta"], [project["id"] for project in value["projects"]])
                        self.assertEqual([folder_problem, *([store_problem] if folder == alpha else [])],
                                         value["problems"])
                        cursor = self.feed.events(None)["cursor"]
                        with closing(sqlite3.connect(self.beta)) as db, db:
                            add_message(db, "cto.lead", "human", "beta goes on", at(1))
                        self.assertEqual(["beta goes on"],
                                         [event["subject"] for event in self.feed.events(cursor)["events"]])
                    finally:
                        folder.chmod(0o700)
                    self.assertEqual([], self.feed._collect()[0]["problems"])
                    self.assertEqual([reading], self.restart()["problems"])

    def test_an_unreadable_folder_is_seen_when_it_was_locked_while_the_dashboard_ran(self):
        west = self.state / "alpha/teams/west"
        run = self.feed._run_dashboard

        def locked_meanwhile():
            self.lock(west, 0)
            return run()

        with patch.object(self.feed, "_run_dashboard", side_effect=locked_meanwhile):
            self.assertEqual([{"project": "alpha", "what": "Team folder unreadable"}],
                             self.feed._collect()[0]["problems"])

    def test_a_missing_folder_is_no_problem(self):
        self.assertEqual([], self.sampled()["problems"])  # No approvals folder, and beta has no agents of its own.
        self.store("fresh")
        self.assertEqual([], self.feed._collect()[0]["problems"])

    def test_an_unreadable_folder_is_reported_while_the_dashboard_fails(self):
        folder_problem = {"project": "alpha", "what": "Team folder unreadable"}
        failed = {"project": None, "what": "Dashboard command failed (exit code 78)"}
        west = self.state / "alpha/teams/west"
        self.assertEqual([], self.sampled()["problems"])
        self.lock(west, 0)
        with patch.object(self.feed, "_run_dashboard", side_effect=subprocess.CalledProcessError(78, "dashboard")):
            self.assertEqual([folder_problem, failed], self.feed._collect()[0]["problems"])
        self.assertEqual([folder_problem], self.feed._collect()[0]["problems"])
        west.chmod(0o700)
        with patch.object(self.feed, "_run_dashboard", side_effect=subprocess.CalledProcessError(78, "dashboard")):
            self.assertEqual([failed], self.feed._collect()[0]["problems"])

    @patch.object(asks, "PROJECT", re.compile(r"[a-z]+"))
    @patch.object(asks, "project_root", return_value=Path("/fixture"))
    def test_a_store_link_into_an_unreadable_folder_leaves_the_other_projects(self, _root):
        locked = self.data / "locked"
        locked.mkdir()
        self.alpha.rename(locked / "store.db")
        self.alpha.symlink_to(locked / "store.db")
        self.lock(locked, 0)
        value = self.sampled()
        self.assertEqual(["alpha", "beta"], [project["id"] for project in value["projects"]])
        self.assertEqual([{"project": "alpha", "what": "Store unreadable"}], value["problems"])
        self.assertEqual(["alpha"], value["human_requests"]["unread"])
        self.assertEqual(["alpha"], self.feed.human_requests()["unread"])

    def rooted(self, name, team_name=None):
        """A project with one open question. Only the meta.json of the named team, if any, records its root."""
        root = self.data / "roots" / name
        root.mkdir(parents=True)
        key = f"{name}-{hashlib.sha256(str(root).encode()).hexdigest()[:6]}"
        with closing(sqlite3.connect(self.store(key))) as db, db:
            question = add_message(db, "west.runner", "human", f"Question of {name}", at(1))
            db.execute("INSERT INTO ask(msg_id, asker, recipient) VALUES(?, 'west.runner', 'human')", (question,))
        west = self.state / key / "teams/west"
        west.mkdir(parents=True)
        if team_name:
            (self.state / key / "teams" / team_name / "meta.json").write_text(json.dumps({"root": str(root)}))
        return key, west

    def assert_requests(self, page, subjects, unread):
        self.assertEqual((subjects, unread, len(subjects)),
                         ([ask["subject"] for ask in page["asks"]], page["unread"], page["count"]))

    def test_an_unreadable_folder_that_hides_the_root_leaves_its_questions_unread(self):
        hidden, west = self.rooted("hidden", "west")
        self.rooted("open", "west")
        both = ["Question of hidden", "Question of open"]
        self.assert_requests(self.sampled()["human_requests"], both, [])
        for folder in (west, west.parent):
            for mode in (0, 0o400):
                with self.subTest(folder=folder.name, mode=oct(mode)):
                    self.lock(folder, mode)
                    try:
                        value = self.feed._collect()[0]
                        self.assertEqual([{"project": hidden, "what": "Team folder unreadable"}], value["problems"])
                        self.assert_requests(value["human_requests"], ["Question of open"], [hidden])
                        self.assert_requests(self.feed.human_requests(), ["Question of open"], [hidden])
                        self.assertNotIn(hidden, asks.stores(self.feed))
                    finally:
                        folder.chmod(0o700)
                    value = self.feed._collect()[0]
                    self.assertEqual([], value["problems"])
                    self.assert_requests(value["human_requests"], both, [])
                    self.assert_requests(self.feed.human_requests(), both, [])

    def test_an_unreadable_folder_that_hides_no_question_leaves_nothing_unread(self):
        self.rooted("rootless")
        agents, agents_west = self.rooted("agents")
        (agents_west / "agents").mkdir()
        beads, beads_west = self.rooted("beads", "west")
        (self.state / beads / "store").write_text("beads\n")
        old, old_west = self.rooted("old", "west")
        with closing(sqlite3.connect(self.state / old / "store.db")) as db, db:
            db.execute("UPDATE meta SET schema_version = 2")
        empty, empty_west = self.rooted("empty", "west")
        (self.state / empty / "store.db").unlink()
        self.sampled()
        for folder in (agents_west / "agents", beads_west, old_west, empty_west):
            self.lock(folder, 0)
        value = self.feed._collect()[0]
        self.assertEqual({agents, beads, old, empty}, {problem["project"] for problem in value["problems"]
                                                       if problem["what"] == "Team folder unreadable"})
        self.assert_requests(value["human_requests"], [], [])
        self.assert_requests(self.feed.human_requests(), [], [])

    def test_an_unreadable_folder_beside_a_known_root_hides_no_question(self):
        key, west = self.rooted("known", "west")
        east = self.state / key / "teams/east"
        east.mkdir()
        self.sampled()
        self.lock(east, 0)
        self.assert_requests(self.feed._collect()[0]["human_requests"], ["Question of known"], [])
        self.assert_requests(self.feed.human_requests(), ["Question of known"], [])

    def test_failed_dashboard_reports_exit_code_and_keeps_last_sample(self):
        observed = datetime.fromisoformat(AT.removesuffix("Z") + "+00:00")
        with patch("feed.time", return_value=observed.timestamp() + 0.125):
            first = self.snapshot(lambda value: value["at"] == "2026-12-29T08:00:00.125000Z")
        self.assertEqual("2026-12-29T08:00:00.125Z", first["served_at"])
        self.assertEqual(0, first["stale_seconds"])
        records = self.feed.agent_records()
        self.teamctl.write_text(f"#!/bin/sh\nprintf '%s\\n' '{self.data}/lib/map.sh {OTHER_PRIVATE}' >&2\nexit 78\n")
        self.feed._next_dashboard_refresh = float("-inf")
        stderr = io.StringIO()
        with redirect_stderr(stderr), patch("feed.time", return_value=observed.timestamp() + 183.4567):
            failed = self.snapshot(lambda value: bool(value["problems"]))
        self.assertEqual(first["projects"], failed["projects"])
        self.assertEqual(first["at"], failed["at"])
        self.assertIs(records, self.feed.agent_records())
        self.assertEqual("2026-12-29T08:03:03.456Z", failed["served_at"])
        self.assertEqual(183, failed["stale_seconds"])
        self.assertIn({"project": None, "what": "Dashboard command failed (exit code 78)"},
                      failed["problems"])
        self.assertNotIn("lib/map.sh", json.dumps(failed))
        self.assertEqual("wolfmux map dashboard: exit code 78\n", stderr.getvalue())
        self.assert_private(failed)

    def test_snapshot_age_includes_the_duration_of_the_dashboard_read(self):
        finished_at = "2026-12-29T08:01:00Z"
        dashboard = json.loads((self.data / "dashboard.json").read_text())

        def slow_dashboard():
            clock.return_value = EPOCH + 60
            return {**dashboard, "at": finished_at}

        with patch("feed.time", return_value=EPOCH) as clock, patch("feed.monotonic", return_value=100), \
             patch.object(self.feed, "_run_dashboard", side_effect=slow_dashboard):
            self.feed._refresh()
            snapshot = self.feed.snapshot()
        self.assertEqual(AT, snapshot["at"])
        self.assertEqual("2026-12-29T08:01:00.000Z", snapshot["served_at"])
        self.assertEqual(60, snapshot["stale_seconds"])

    def test_event_clock_is_captured_before_reading_the_store(self):
        dirs = self.feed._dirs()

        def slow_discovery():
            clock.return_value = EPOCH + 9
            return dirs

        with patch("feed.time", return_value=EPOCH + 0.125) as clock, \
             patch.object(self.feed, "_dirs", side_effect=slow_discovery):
            first = self.feed.events(None)
        self.assertEqual("2026-12-29T08:00:00.125Z", first["received_at"])
        with patch("feed.time", return_value=EPOCH + 10):
            self.assertEqual("2026-12-29T08:00:10.000Z", self.feed.events(first["cursor"])["received_at"])

    def test_dashboard_decoder_recursion_keeps_last_good_sample(self):
        first = self.snapshot()
        with patch.object(self.feed, "_run_dashboard", side_effect=RecursionError):
            failed, _ = self.feed._collect()
        self.assertEqual(first["at"], failed["at"])
        self.assertEqual(first["projects"], failed["projects"])
        self.assertIn({"project": None, "what": "Dashboard command returned unreadable data"},
                      failed["problems"])

    def test_registered_teams_remain_visible_when_first_dashboard_fails(self):
        self.teamctl.write_text("#!/bin/sh\nexit 78\n")
        initial = self.feed.snapshot()
        failed = self.snapshot(lambda value: "exit code 78" in value["problems"][0]["what"])
        self.assertEqual(
            ["alpha/default", "alpha/west", "beta/cto"],
            [team["id"] for project in failed["projects"] for team in project["teams"]],
        )
        self.assertTrue(all(team["state"] is None for project in failed["projects"]
                            for team in project["teams"]))
        self.assertEqual(initial["at"], failed["at"])
        self.assert_private(failed)

    def test_agent_about_appears_only_when_recorded_in_live_and_initial_snapshots(self):
        note = 'Reviews café tests | checks backslashes \\ and "quotes".'
        created = at(4)
        record_path = self.state / "alpha/teams/west/agents/runner.json"
        record = json.loads(record_path.read_text())
        record_path.write_text(json.dumps({**record, "about": note, "created_at": created}))
        self.dashboard(project("alpha", team("default", agent("lead", "lead")),
                               team("west", {**agent("runner"), "about": note})))
        self.feed.close()
        self.feed = Feed(str(self.data), str(self.teamctl))
        provisional = self.feed.snapshot()
        refreshed = self.snapshot()
        for value in (provisional, refreshed):
            alpha = next(project for project in value["projects"] if project["id"] == "alpha")
            by_role = {agent["role"]: agent for team in alpha["teams"] for agent in team["agents"]}
            self.assertEqual(by_role["runner"]["about"], note)
            self.assertEqual(by_role["runner"]["created_at"], created)
            self.assertNotIn("about", by_role["lead"])

    def test_first_snapshot_lists_recorded_agents_while_dashboard_is_hanging(self):
        self.hanging_dashboard()
        started = time.monotonic()
        provisional = self.feed.snapshot()
        self.assertLess(time.monotonic() - started, 5)
        self.dashboard_pids()
        self.assertIn("Live state is still being read", provisional["problems"][0]["what"])
        alpha, beta = provisional["projects"]
        default, west = alpha["teams"]
        self.assertEqual(["alpha/default", "alpha/west", "beta/cto"],
                         [default["id"], west["id"], beta["teams"][0]["id"]])
        runner = west["agents"][0]
        self.assertEqual(("alpha/west/runner", "worker", "sol", "ai/runner"),
                         (runner["id"], runner["kind"], runner["model"], runner["branch"]))
        for field in ("state", "context_percent", "cpu_percent", "rss_kb", "wrote_at"):
            self.assertIsNone(runner[field])
        self.assertIsNone(west["state"])
        self.assertIsNone(west["focus"])
        self.assertTrue(all(count is None for count in west["counts"].values()))
        self.assertEqual([], provisional["trouble"])
        self.assert_private(provisional)

    def test_registry_decoder_recursion_keeps_other_agents_visible_at_startup(self):
        rejected_input = '{"role":"unreadable"}'
        broken_record = self.state / "alpha/teams/west/agents/unreadable.json"
        broken_record.write_text(rejected_input)
        load_json = json.loads

        def load_with_depth_limit(data):
            if data == rejected_input:
                raise RecursionError
            return load_json(data)

        with patch("feed.json.loads", side_effect=load_with_depth_limit):
            feed = Feed(str(self.data), str(self.teamctl))
        self.addCleanup(feed.close)
        first = feed.snapshot()
        self.assertEqual(
            ["alpha/default/lead", "alpha/west/runner", "beta/cto/lead"],
            [agent["id"] for project in first["projects"] for team in project["teams"]
             for agent in team["agents"]],
        )

    def test_dashboard_timeout_leaves_no_process(self):
        self.assertGreater(feed_module.DASHBOARD_TIMEOUT, 60)
        first = self.snapshot()
        with closing(sqlite3.connect(self.alpha)) as db, db:
            add_task(db, "changed during live timeout", "west.runner", at(4), "blocked")
        self.hanging_dashboard()
        self.feed._next_dashboard_refresh = float("-inf")
        with patch("feed.DASHBOARD_TIMEOUT", 1):
            self.feed.snapshot()
            pids = self.dashboard_pids()
            snapshot = self.snapshot(lambda value: any("timed out" in problem["what"]
                                                       for problem in value["problems"]))
        self.assertIn("Dashboard command timed out after 1 s", snapshot["problems"][0]["what"])
        self.assertEqual(first["projects"], snapshot["projects"])
        self.assertEqual(first["at"], snapshot["at"])
        self.assertEqual(first["trouble"], snapshot["trouble"])
        self.assert_gone(pids)

    def test_machine_status_handles_busy_idle_and_unavailable_samples(self):
        with patch.object(feed_module.os, "cpu_count", return_value=8), \
                patch.object(feed_module.os, "getloadavg", return_value=(9, 8, 7)) as load, \
                patch.object(feed_module.sys, "platform", "darwin"), \
                patch.object(feed_module.subprocess, "run", return_value=SimpleNamespace(
                    stdout="Now drawing from 'Battery Power'\n")) as power:
            sample = feed_module._machine_status()
            self.assertIs(sample["busy"], True)
            self.assertIs(sample["on_battery"], True)
            self.assertIn("9.0", sample["busy_reason"])
            self.assertIn("battery", sample["battery_reason"].lower())
            load.return_value = (7, 8, 9)
            power.return_value.stdout = "Now drawing from 'AC Power'\n"
            sample = feed_module._machine_status()
            self.assertIs(sample["busy"], False)
            self.assertIs(sample["on_battery"], False)
            load.side_effect = OSError
            power.side_effect = subprocess.TimeoutExpired("pmset", 0.5)
            sample = feed_module._machine_status()
            self.assertIsNone(sample["busy"])
            self.assertIsNone(sample["on_battery"])
            self.assertIn("unavailable", sample["busy_reason"])
            self.assertIn("unavailable", sample["battery_reason"])

    def test_map_dashboard_shares_codex_search_and_preserves_agent_readings(self):
        repo = Path(__file__).resolve().parents[2]
        executable_dir = self.data / "bin"
        executable_dir.mkdir()
        sessions = self.data / "rollouts"
        sessions.mkdir()
        for name, script in {
            "tmux": r"""#!/bin/sh
                case "$3" in
                    list-panes) printf '%s\n' 'west|runner|%1|0|123' 'hub|lead|%2|0|456' 'hub|scribe|%3|0|789';;
                    *) exit 1;;
                esac
            """,
            "ps": "#!/bin/sh\nprintf '%s\\n' '123 1 3.1 22' '456 1 9.9 55' '789 1 1.0 50'\n",
            "find": r"""#!/bin/sh
                case "$1" in
                    "$WOLFMUX_CODEX_SESSIONS")
                        printf '%s\n' scan >> "$1/scans"
                        /bin/cat "$1/stat-fixture"
                        ;;
                    *) exec /usr/bin/find "$@";;
                esac
            """,
        }.items():
            executable = executable_dir / name
            executable.write_text(script)
            executable.chmod(0o755)
        west = self.state / "alpha/teams/west"
        hub = self.state / "beta/teams/cto"
        note = 'Reviews café tests | checks backslashes \\ and "quotes".'
        fixtures = []
        for team_path, session, role, tokens, order in (
            (west, "west", "runner", 12000, 3), (hub, "hub", "lead", 35000, 2),
            (west, "west", "runner", 4000, 1),
        ):
            workdir = self.data / session
            workdir.mkdir(exist_ok=True)
            (team_path / "meta.json").write_text(json.dumps(
                {"root": str(workdir), "session": session}, indent=2,
            ))
            (team_path / "agents" / f"{role}.json").write_text(json.dumps({
                "role": role, "kind": "lead" if role == "lead" else "worker", "model": "sol",
                "family": "codex", "workdir": str(workdir), "billing": "subscription",
                **({"about": note} if role == "runner" else {}),
            }))
            rollout = sessions / f"rollout-{order}.jsonl"
            rollout.write_text("\n".join(map(json.dumps, [
                {"type": "session_meta", "payload": {"cwd": str(workdir)}},
                {"type": "event_msg", "payload": {"type": "token_count", "info": {
                    "model_context_window": 100000,
                    "last_token_usage": {"total_tokens": tokens},
                }}},
            ])) + "\n")
            fixtures.append(f"{order}\t{rollout}")
        malformed = sessions / "rollout-4.jsonl"
        malformed.write_text('{"type":"session_meta","payload":42}\n')
        (sessions / "stat-fixture").write_text("\n".join([*fixtures, f"4\t{malformed}"]) + "\n")
        claude = self.data / "claude"
        claude.mkdir()
        scribe = self.data / "scribe étendue"
        scribe.mkdir()
        scribe_record = hub / "agents/scribe.json"
        scribe_record.write_text(json.dumps({
            "role": "scribe", "kind": "worker", "model": "opus", "family": "claude",
            "workdir": str(scribe), "session_id": "claude-fixture", "model_id": "claude-opus-4-8",
            "model_context": 100000, "billing": "subscription",
        }))
        transcript_home = claude / re.sub(rb"[^A-Za-z0-9]", b"-", os.fsencode(scribe.resolve())).decode("ascii")
        transcript_home.mkdir()
        transcript = transcript_home / "claude-fixture.jsonl"
        moved = claude / "moved-conversation" / transcript.name
        moved.parent.mkdir()
        moved.write_text("{}\n")
        os.utime(moved, (1, 1))
        answer = {"type": "assistant", "message": {"usage": {
            "input_tokens": 30000, "cache_read_input_tokens": 1000,
        }}}
        transcript.write_text("{}\n" * 401 + json.dumps(answer) + "\n{\"type\":")
        env = {
            "HOME": os.environ["HOME"],
            "PATH": os.pathsep.join((str(executable_dir), os.environ["PATH"])),
            "WOLFMUX_HOME": str(repo / "config/wolfmux"),
            "WOLFMUX_DATA": str(self.data),
            "WOLFMUX_TMUX_SOCKET": "map-fast-dashboard-fixture",
            "WOLFMUX_CODEX_SESSIONS": str(sessions),
            "WOLFMUX_CLAUDE_PROJECTS": str(claude),
        }

        def run_dashboard(fast):
            (sessions / "scans").write_text("")
            result = subprocess.run(
                [str(repo / "bin/teamctl"), "dashboard", "--once", "--json", "--no-tick"],
                env={**env, "WOLFMUX_DASHBOARD_MAP": str(int(fast))},
                stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=15,
            )
            self.assertEqual(0, result.returncode, result.stderr.decode(errors="replace"))
            return json.loads(result.stdout), (sessions / "scans").read_text().splitlines()

        standard, standard_scans = run_dashboard(False)
        fast, fast_scans = run_dashboard(True)
        self.assertEqual(["scan", "scan"], standard_scans)
        self.assertEqual(["scan"], fast_scans)
        self.assertIn("machine", standard)
        self.assertNotIn("machine", fast)
        for payload in (standard, fast):
            by_role = {agent["role"]: agent for project in payload["projects"]
                       for team in project["teams"] for agent in team["agents"]}
            self.assertEqual(by_role["runner"]["about"], note)
            self.assertNotIn("about", by_role["scribe"])

        def readings(dashboard):
            return {f'{team["team"]}.{agent["role"]}':
                    (agent["state"], agent["context"].split()[-1], agent["transcript_written_at"],
                     agent["cpu_percent"], agent["rss_kb"])
                    for project in dashboard["projects"] for team in project["teams"]
                    for agent in team["agents"] if agent["state"] == "running"}

        ordinary = readings(standard)
        self.assertEqual(ordinary, readings(fast))
        self.assertEqual(("running", "12%", 3.1, 22),
                         (*ordinary["west.runner"][:2], *ordinary["west.runner"][3:]))
        self.assertIsNotNone(ordinary["cto.lead"][2])
        self.assertRegex(ordinary["cto.scribe"][1], r"^\d+%$")
        self.assertIsNotNone(ordinary["cto.scribe"][2])
        answer["message"]["usage"]["input_tokens"] = 40000
        transcript.write_text(json.dumps(answer) + "\n")
        os.utime(transcript, (ordinary["cto.scribe"][2] + 2,) * 2)
        updated = readings(run_dashboard(True)[0])["cto.scribe"]
        self.assertNotEqual(ordinary["cto.scribe"][1], updated[1])
        self.assertEqual(ordinary["cto.scribe"][2] + 2, updated[2])
        transcript.unlink()
        self.assertEqual(("-", 1), readings(run_dashboard(True)[0])["cto.scribe"][1:3])
        moved.unlink()
        missing = readings(run_dashboard(True)[0])["cto.scribe"]
        self.assertEqual(("-", None), missing[1:3])

        # Legacy records can read usage from the newest transcript in the
        # workdir, but only a matching session ID can identify their model.
        legacy = json.loads(scribe_record.read_text())
        del legacy["session_id"]
        scribe_record.write_text(json.dumps(legacy))
        unrelated = transcript_home / "another-session.jsonl"
        unrelated.write_text(json.dumps({"type": "assistant", "message": {
            "model": "claude-haiku-4-5-20251001", "usage": {"input_tokens": 30000},
        }}) + "\n")
        os.utime(unrelated, (3, 3))
        legacy_ordinary = readings(run_dashboard(False)[0])["cto.scribe"]
        self.assertEqual(("44%", 3), legacy_ordinary[1:3])
        self.assertEqual(legacy_ordinary, readings(run_dashboard(True)[0])["cto.scribe"])

    def test_close_stops_the_dashboard_and_later_refreshes(self):
        self.hanging_dashboard()
        self.feed.snapshot()
        pids = self.dashboard_pids()
        stderr = io.StringIO()
        started = time.monotonic()
        with redirect_stderr(stderr):
            self.feed.close()
            self.feed.close()
        self.assertLess(time.monotonic() - started, 2)
        self.assert_gone(pids)
        self.assertEqual("", stderr.getvalue())
        self.feed._next_dashboard_refresh = float("-inf")
        self.feed.snapshot()
        time.sleep(0.2)
        self.assertEqual(3, len((self.data / "pids").read_text().split()))

    def test_close_before_the_first_sample_starts_nothing(self):
        self.feed.close()
        self.feed.snapshot()
        time.sleep(0.2)
        self.assertFalse((self.data / "calls").exists())

    def test_project_paths_are_not_sent(self):
        self.store("unlisted")
        (self.state / "unlisted/meta.json").write_text(json.dumps({"root": "/fixture/unlisted"}))
        snapshot = self.snapshot()
        self.assertEqual({"alpha", "beta", "unlisted"}, {project["id"] for project in snapshot["projects"]})
        self.assertTrue(all("root" not in project for project in snapshot["projects"]))
        self.assertNotIn("/fixture/", json.dumps(snapshot))

    def test_subjects_and_titles_are_cut_to_200_characters(self):
        text = "\U0001f43a" * 199 + "ab" + "x" * 100_000
        initial = self.feed.events(None)
        with closing(sqlite3.connect(self.alpha)) as db, db:
            add_message(db, "lead", "west.runner", text, at(1))
            add_task(db, text, "west.runner", at(2), "in_progress")
            add_task(db, text, "west.runner", at(3), "blocked")
        events = self.feed.events(initial["cursor"])["events"]
        self.assertEqual({"message", "task_blocked", "task_assigned"}, {event["kind"] for event in events})
        self.assertEqual({text[:200]}, {event["subject"] for event in events})
        snapshot = self.snapshot()
        west = snapshot["projects"][0]["teams"][1]
        tasks = west["agents"][1]["tasks"]
        self.assertEqual([text[:200]] * 2, [task["title"] for task in tasks])
        self.assertEqual(text[:200], west["focus"]["title"])
        self.assertIn(text[:200], [row["text"] for row in snapshot["trouble"]])
        current = next(task for task in tasks if task["status"] == "in_progress")
        self.assertTrue(current["title_truncated"])
        record = self.feed.agent_records()["alpha/west/runner"]
        self.assertEqual({"id": current["id"], "title": text},
                         self.feed.agent_messages(record)["open"]["current_task_title"])

    def test_corrupt_stores_are_reported_and_leave_the_others_usable(self):
        baseline = self.feed.events(None)
        garbage = self.state / "garbage/store.db"
        garbage.parent.mkdir()
        garbage.write_bytes(b"not a database " * 1000)
        # A sound header over damaged pages fails later, in the queries.
        damaged = self.store("damaged")
        contents = damaged.read_bytes()
        damaged.write_bytes(contents[:4096] + b"\xff" * (len(contents) - 4096))
        empty = self.state / "empty/store.db"
        empty.parent.mkdir()
        empty.touch()
        before = {path: path.read_bytes() for path in (garbage, damaged)}
        self.dashboard(*(project(key, team("default", agent("lead", "lead")))
                         for key in ("alpha", "beta", "garbage", "damaged", "empty")))
        with closing(sqlite3.connect(self.alpha)) as db, db:
            add_task(db, "still readable", "lead", at(1))
        snapshot = self.snapshot()
        self.assertEqual({"garbage": "Store unreadable", "damaged": "Store unreadable",
                          "empty": "Older store schema"},
                         {problem["project"]: problem["what"] for problem in snapshot["problems"]})
        teams = {item["id"]: item["teams"][0] for item in snapshot["projects"]}
        self.assertEqual("still readable", teams["alpha"]["agents"][0]["tasks"][0]["title"])
        self.assertIsNone(teams["garbage"]["counts"]["open"])
        self.assertEqual("running", teams["garbage"]["state"])
        events = self.feed.events(baseline["cursor"])["events"]
        self.assertEqual({"still readable"}, {event["subject"] for event in events})
        self.assertEqual([], self.feed.events(None)["events"])
        for path, contents in before.items():
            self.assertEqual(contents, path.read_bytes())

    def test_invalid_event_cursors_report_a_generic_error(self):
        for cursor in ("totally invalid", "W10", "e30%"):
            with self.subTest(cursor=cursor), self.assertRaisesRegex(ValueError, "^invalid cursor$"):
                self.feed.events(cursor)


if __name__ == "__main__":
    unittest.main()

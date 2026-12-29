"""Isolated map feed, teamctl, and dashboard fixtures."""

from contextlib import closing, redirect_stderr
from datetime import date, datetime, time as wall_time, timedelta, timezone
import io
import json
import os
from pathlib import Path
import sqlite3
import subprocess
from tempfile import TemporaryDirectory
import time
import unittest
from unittest.mock import patch

import feed as feed_module
from feed import Feed


SCHEMA = """
CREATE TABLE meta(schema_version INTEGER NOT NULL);
INSERT INTO meta VALUES(3);
CREATE TABLE msg(
    id INTEGER PRIMARY KEY AUTOINCREMENT, sender TEXT, recipient TEXT, subject TEXT,
    body TEXT, created_at TEXT
);
CREATE TABLE task(
    id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT, description TEXT, status TEXT,
    priority INTEGER, assignee TEXT, created_at TEXT, updated_at TEXT, status_since TEXT,
    failed INTEGER DEFAULT 0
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

    def registry(self, project_key, team_name, role):
        path = self.state / project_key
        if team_name != "default":
            path = path / "teams" / team_name
        agents = path / "agents"
        agents.mkdir(parents=True, exist_ok=True)
        (agents / f"{role}.json").write_text(json.dumps({
            "role": role, "kind": "lead" if role == "lead" else "worker", "model": "sol",
            "branch": f"ai/{role}", "state": "running", "pane": "%99", "private": OTHER_PRIVATE,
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

    def test_task_assignments_status_and_removed_message_audit_tail(self):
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
        self.assertEqual([(f"t{assigned}", "alpha/default/lead"), (f"t{unassigned}", "alpha/west/runner")],
                         [(event["ref"], event["from"]) for event in assignments])
        self.assertTrue(all(event["to"] == "alpha/west/runner" for event in assignments))
        self.assertTrue(all("by" not in event for event in assignments))
        statuses = [(row["status"], row["by"]) for row in response["events"] if row["ref"] == f"t{assigned}"
                    and row["kind"] == "task_status"]
        self.assertEqual([("open", "alpha/default/lead"), ("in_progress", "alpha/west/runner"),
                          ("closed", "human")], statuses)
        self.assertEqual([], self.feed.events(response["cursor"])["events"])
        self.assert_private(response)

    def test_status_actor_tracks_each_operation_with_the_same_timestamp(self):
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
        result = self.feed.events(initial["cursor"])
        self.assertEqual([
            ("in_progress", "alpha/default/lead"), ("blocked", None), ("in_progress", None),
            ("review", "alpha/west/runner"), ("in_progress", "alpha/default/lead"),
            ("review", None), ("closed", "human"),
        ], [(event["status"], event["by"]) for event in result["events"]
            if event["kind"] == "task_status"])
        self.assert_private(result)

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

    def test_failed_dashboard_reports_exit_code_and_keeps_last_sample(self):
        first = self.snapshot()
        self.teamctl.write_text(f"#!/bin/sh\nprintf '%s\\n' '{self.data}/lib/map.sh {OTHER_PRIVATE}' >&2\nexit 78\n")
        self.feed._last_refresh = float("-inf")
        stderr = io.StringIO()
        with redirect_stderr(stderr):
            failed = self.snapshot(lambda value: bool(value["problems"]))
        self.assertEqual(first["projects"], failed["projects"])
        self.assertEqual(first["at"], failed["at"])
        self.assertGreaterEqual(failed["stale_seconds"], first["stale_seconds"])
        self.assertIn({"project": None, "what": "Dashboard command failed (exit code 78)"},
                      failed["problems"])
        self.assertNotIn("lib/map.sh", json.dumps(failed))
        self.assertEqual("wolfmux map dashboard: exit code 78\n", stderr.getvalue())
        self.assert_private(failed)

    def test_dashboard_decoder_recursion_keeps_last_good_sample(self):
        first = self.snapshot()
        with patch.object(self.feed, "_run_dashboard", side_effect=RecursionError):
            failed = self.feed._collect()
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
        self.feed._last_refresh = float("-inf")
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

    def test_map_dashboard_shares_codex_search_and_preserves_agent_readings(self):
        repo = Path(__file__).resolve().parents[2]
        executable_dir = self.data / "bin"
        executable_dir.mkdir()
        sessions = self.data / "rollouts"
        sessions.mkdir()
        for name, script in {
            "tmux": r"""#!/bin/sh
                case "$3" in
                    list-panes) printf '%s\n' 'west|runner|%1|0|123' 'hub|lead|%2|0|456';;
                    *) exit 1;;
                esac
            """,
            "ps": "#!/bin/sh\nprintf '%s\\n' '123 1 3.1 22' '456 1 9.9 55'\n",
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
        (sessions / "stat-fixture").write_text("\n".join(fixtures) + "\n")
        env = {
            "HOME": os.environ["HOME"],
            "PATH": os.pathsep.join((str(executable_dir), os.environ["PATH"])),
            "WOLFMUX_HOME": str(repo / "config/wolfmux"),
            "WOLFMUX_DATA": str(self.data),
            "WOLFMUX_TMUX_SOCKET": "map-fast-dashboard-fixture",
            "WOLFMUX_CODEX_SESSIONS": str(sessions),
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

        def readings(dashboard):
            return {f'{team["team"]}.{agent["role"]}':
                    (agent["state"], agent["context"], agent["transcript_written_at"],
                     agent["cpu_percent"], agent["rss_kb"])
                    for project in dashboard["projects"] for team in project["teams"]
                    for agent in team["agents"] if agent["state"] == "running"}

        ordinary = readings(standard)
        self.assertEqual(ordinary, readings(fast))
        self.assertEqual(("running", "12k/100k 12%", 3.1, 22),
                         (*ordinary["west.runner"][:2], *ordinary["west.runner"][3:]))
        self.assertIsNotNone(ordinary["cto.lead"][2])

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
        self.feed._last_refresh = float("-inf")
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
        self.assertEqual({"message", "task_status", "task_assigned"}, {event["kind"] for event in events})
        self.assertEqual({text[:200]}, {event["subject"] for event in events})
        snapshot = self.snapshot()
        west = snapshot["projects"][0]["teams"][1]
        self.assertEqual([text[:200]] * 2, [task["title"] for task in west["agents"][1]["tasks"]])
        self.assertEqual(text[:200], west["focus"]["title"])
        self.assertIn(text[:200], [row["text"] for row in snapshot["trouble"]])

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

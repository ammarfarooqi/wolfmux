#!/usr/bin/env python3
"""GitHub facts and alerts in the Map: real small git repositories, and a gh that only pretends."""

from contextlib import redirect_stderr, redirect_stdout
import io
import json
import os
from pathlib import Path
import re
import subprocess
import sys
from tempfile import TemporaryDirectory
from threading import Event, Thread
from time import monotonic, sleep
import unittest
from unittest.mock import patch

import feed as feed_module
import github
import github_answer
from github import GitHub

HERE = Path(__file__).resolve().parent
SOURCE = Path(github.__file__)
SHOP = "example-org/shop"
NOW = 1_770_000_000
DAY = 86400
TOKEN = "gho_MARKEDTOKEN0123456789"
OTHER_TOKEN = "gho_OTHERTOKEN9876543210"
# Python itself adds these to its environment on a Mac.
PYTHON_OWN = {"__CF_USER_TEXT_ENCODING", "LC_CTYPE"}

FAKE_GH = """#!{python} -I
import json, os, sys, time
from pathlib import Path
root = Path({root!r})
args = sys.argv[1:]
with open(root / "calls", "a") as log:
    log.write(json.dumps({{"args": args, "env": dict(os.environ)}}) + "\\n")
logins = json.loads((root / "logins").read_text())
if args[:2] == ["auth", "token"]:
    name = args[args.index("--user") + 1] if "--user" in args else logins["active"]
    token = logins["tokens"].get(name, "")
    time.sleep(logins.get("sleep", 0))
    print("debug", token, file=sys.stderr)
    print(token)
    sys.exit(0 if token else 1)
print("sent", os.environ.get("GH_TOKEN"), file=sys.stderr)
fields = dict(value.split("=", 1) for value in args if "=" in value)
answer = json.loads((root / "answers" / (fields["owner"] + "+" + fields["name"])).read_text())
time.sleep(answer.get("sleep", 0))
sys.stdout.write(answer["out"] * answer.get("times", 1))
sys.exit(answer["code"])
"""


def git(folder, *words, at=NOW, **env):
    ident = {f"GIT_{who}_{what}": value for who in ("AUTHOR", "COMMITTER")
             for what, value in (("NAME", "Test"), ("EMAIL", "test@example.invalid"), ("DATE", f"{at} +0000"))}
    return subprocess.run(
        ["git", "-c", "init.defaultBranch=main", "-c", "protocol.file.allow=always", *words], cwd=folder,
        env={"PATH": os.environ["PATH"], "HOME": str(folder), "GIT_CONFIG_GLOBAL": "/dev/null",
             "GIT_CONFIG_NOSYSTEM": "1", **ident, **env},
        check=True, capture_output=True, text=True).stdout.strip()


def rollup(runs=(), statuses=(), total=None):
    rows = [[{"state": state, "count": count} for state, count in dict(part).items()] for part in (runs, statuses)]
    return {"contexts": {"totalCount": sum(row["count"] for part in rows for row in part) if total is None else total,
                         "checkRunCountsByState": rows[0] or None, "statusContextCountsByState": rows[1] or None}}


def pull(number, oid, checks=None, reviews=(), requests=0, **more):
    return {"number": number, "title": f"Change {number}", "isDraft": False, "headRefName": f"team/{number}",
            "headRefOid": oid, "isCrossRepository": False, "reviewDecision": None, "mergeable": "MERGEABLE",
            "createdAt": github._iso(NOW - DAY), "reviewRequests": {"totalCount": requests},
            "latestOpinionatedReviews": {"nodes": [{"state": state} for state in reviews]},
            "commits": {"nodes": [{"commit": {"statusCheckRollup": checks}}]}, **more}


def merged(number, oid, at, **more):
    return {**{key: value for key, value in pull(number, oid).items() if key in (
        "number", "title", "isDraft", "headRefName", "headRefOid", "isCrossRepository", "createdAt")},
        "mergedAt": github._iso(at), **more}


def answer(nodes=(), done=(), total=None, remaining=4000, reset=NOW + 1800):
    return json.dumps({"data": {
        "rateLimit": {"remaining": remaining, "resetAt": github._iso(reset)},
        "repository": {"open": {"totalCount": len(nodes) if total is None else total, "nodes": list(nodes)},
                       "merged": {"nodes": list(done)}}}})


class Clock:
    def __init__(self):
        self.passed = 0.0

    def now(self):
        return 1000.0 + self.passed

    def wall(self):
        return NOW + self.passed


class Case(unittest.TestCase):
    def setUp(self):
        folder = TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name).resolve()
        home = patch.dict(os.environ, {"HOME": str(self.root)})  # Never the real accounts of this Mac.
        home.start()
        self.addCleanup(home.stop)
        (self.root / "answers").mkdir()
        self.gh = self.root / "gh"
        self.gh.write_text(FAKE_GH.format(python=sys.executable, root=str(self.root)))
        self.gh.chmod(0o755)
        self.logins({"one": TOKEN})
        self.config = self.root / "config"
        self.clock = Clock()
        self.places = []
        self.hub = self.reader()

    def reader(self, **more):
        hub = GitHub(lambda: self.places, config=self.config, gh=str(self.gh), now=self.clock.now,
                     wall=self.clock.wall, **{"threaded": False, **more})
        self.addCleanup(hub.close)
        return hub

    def logins(self, tokens, active="one", **more):
        (self.root / "logins").write_text(json.dumps({"active": active, "tokens": tokens, **more}))
        self.hosts(sorted(tokens), active)

    def hosts(self, names, active="one"):
        """gh's own list of accounts, as gh 2.76 writes it when it has no Keychain."""
        path = self.root / ".config/gh/hosts.yml"
        path.parent.mkdir(parents=True, exist_ok=True)
        rows = "".join(f"        {name}:\n            oauth_token: {TOKEN}\n" for name in names)
        path.write_text(f"github.com:\n    git_protocol: https\n    users:\n{rows}    user: {active}\n"
                        f"    oauth_token: {TOKEN}\n" if names else "{}\n")

    def on(self, logins=None):
        self.config.write_text("WOLFMUX_MAP_GITHUB=on\n" + (f"WOLFMUX_MAP_GITHUB_LOGINS={logins}\n" if logins else ""))

    def says(self, out, repo=SHOP, code=0, **more):
        (self.root / "answers" / repo.replace("/", "+")).write_text(json.dumps({"out": out, "code": code, **more}))

    def calls(self, what=None):
        path = self.root / "calls"
        calls = [json.loads(line) for line in path.read_text().splitlines()] if path.exists() else []
        return [call for call in calls if what is None or call["args"][0] == what]

    def clone(self, name="shop", url=f"https://github.com/{SHOP}.git", commit=True):
        folder = self.root / name
        folder.mkdir()
        git(folder, "init", "-q")
        if url:
            git(folder, "remote", "add", "origin", url)
        if commit:
            git(folder, "commit", "-q", "--allow-empty", "-m", "first", at=NOW - 30 * DAY)
        return folder

    def worktree(self, clone, name):
        folder = self.root / f"tree-{name}"
        git(clone, "worktree", "add", "-q", "-b", f"ai/{name}", str(folder), at=NOW - 20 * DAY)
        return folder

    def commit(self, folder, at=NOW - DAY, message="work"):
        git(folder, "commit", "-q", "--allow-empty", "-m", f"{message} {folder.name} {at}", at=at)
        return git(folder, "rev-parse", "HEAD")

    def pushed(self, clone, branch, at):
        """What `git push` leaves behind, through git itself."""
        bare = self.root / "bare.git"
        if not bare.exists():
            git(self.root, "init", "-q", "--bare", str(bare))
        address = git(clone, "config", "remote.origin.url")
        git(clone, "config", "remote.origin.url", str(bare))
        git(clone, "push", "-q", "origin", f"HEAD:refs/heads/{branch}", at=at)
        git(clone, "config", "remote.origin.url", address)

    def agent(self, role, folder, project="demo-1", team="web"):
        self.places.append((f"{project}/{team}/{role}", f"{project}/{team}", project, str(folder)))
        return self.places[-1][0]

    def one_agent(self):
        folder = self.clone()
        self.agent("alpha", folder)
        self.on()
        return self.commit(folder)

    def round(self, seconds=60, hub=None):
        self.clock.passed += seconds
        hub = hub or self.hub
        hub.view()
        hub.step()
        return hub.view()

    def lines(self, hub=None):
        return [(event["number"], event["what"]) for _, event in (hub or self.hub).events().entries]


class OffTests(Case):
    def test_off_never_starts_gh_and_shows_nothing(self):
        self.agent("alpha", self.clone())
        for text, state in (
            ("WOLFMUX_MAP_GITHUB=off\n", "off"), ("WOLFMUX_MAP_GITHUB=off\nWOLFMUX_MAP_GITHUB=on\n", "off"),
            ("WOLFMUX_MAP_GITHUB=off\nWOLFMUX_MAP_GITHUB_LOGINS=broken\n", "off"),
            ("WOLFMUX_MAP_GITHUB=yes\n", "bad_settings"), ("WOLFMUX_MAP_GITHUB_LOGINS=broken\n", "bad_settings"),
            ("WOLFMUX_MAP_GITHUB=on\nWOLFMUX_MAP_GITHUB_LOGINS=broken\n", "bad_settings"),
        ):
            self.config.write_text(text)
            with self.subTest(text), patch.dict(os.environ, {"WOLFMUX_MAP_GITHUB": "on"}):
                self.assertEqual(self.round(), {
                    "github": {"on": False, "state": state, "checked_at": None, "repos": [],
                               "events_id": self.hub.events().events_id},
                    "prs": [], "trouble": [], "events": []})
        self.assertEqual(self.calls(), [])

    def test_a_settings_file_that_cannot_be_read_is_not_the_default(self):
        self.agent("alpha", self.clone())
        self.config.mkdir()
        self.assertEqual(self.round()["github"]["state"], "bad_settings")
        self.assertEqual(self.calls(), [])

    def test_an_off_that_cannot_be_reached_is_not_the_default(self):
        folder = self.root / "closed"
        folder.mkdir()
        file, link, long = folder / "config", self.root / "link", self.root / "long"
        file.write_text("WOLFMUX_MAP_GITHUB=off\n")
        link.symlink_to(self.root / "nowhere")
        long.write_text("WOLFMUX_MAP_GITHUB=off\n" + "#\n" * 1024 * 1024)
        folder.chmod(0)
        self.addCleanup(folder.chmod, 0o700)
        for path in (file, link, long, long / "config"):
            with self.subTest(path.name):
                self.assertEqual(github.read_settings(path), (False, {}, True))
        for path in (self.root / "none", self.root / "no-folder/config"):
            with self.subTest(path.name):
                self.assertEqual(github.read_settings(path), (True, {}, False))

    def test_without_the_setting_it_is_on(self):
        self.agent("alpha", self.clone())
        self.says(answer())
        for text in (None, "", "#WOLFMUX_MAP_GITHUB=off\n", "WOLFMUX_MAP_GITHUB=\n"):
            if text is not None:
                self.config.write_text(text)
            # The environment is a copy that an agent can set: it turns nothing off.
            with self.subTest(text), patch.dict(os.environ, {"WOLFMUX_MAP_GITHUB": "off"}):
                shown = self.round()["github"]
                self.assertEqual((shown["on"], shown["state"], shown["repos"][0]["state"]), (True, "ok", "ok"))

    def test_off_starts_no_thread(self):
        self.config.write_text("WOLFMUX_MAP_GITHUB=off\n")
        hub = self.reader(threaded=True)
        hub.view()
        self.assertIsNone(hub._thread)

    def test_turning_it_off_clears_everything_at_once(self):
        oid = self.one_agent()
        self.says(answer([pull(1, oid)]))
        self.round()
        self.says(answer([pull(1, oid, rollup({"FAILURE": 1}))]))
        self.assertEqual(len(self.round()["trouble"]), 1)
        self.assertEqual(self.lines(), [(1, "checks_failed")])
        self.config.write_text("WOLFMUX_MAP_GITHUB=off\n")
        shown = self.hub.view()
        self.assertEqual((shown["github"]["state"], shown["prs"], shown["trouble"], self.lines()), ("off", [], [], []))

    def test_turning_it_off_stops_a_running_call(self):
        oid = self.one_agent()
        self.says(answer([pull(1, oid)]), sleep=30)
        self.hub.view()
        thread = Thread(target=self.hub.step)
        thread.start()
        while not self.calls("api"):
            sleep(0.01)
        self.config.write_text("WOLFMUX_MAP_GITHUB=off\n")
        self.hub.view()
        thread.join(5)
        self.assertFalse(thread.is_alive())
        self.assertEqual(self.hub.view()["prs"], [])


class SettingsWithoutASnapshotTests(Case):
    """The switch and the logins count at once, not only when a page asks for the next snapshot."""

    def setUp(self):
        super().setUp()
        self.logins({"one": TOKEN, "two": OTHER_TOKEN})
        self.oid = self.one_agent()
        self.says(answer([pull(1, self.oid)]))

    def later(self):
        self.clock.passed += 61
        self.hub._wanted_at = self.clock.now()
        self.hub.step()

    def test_off_asks_nothing_more(self):
        self.round()
        before = len(self.calls())
        self.config.write_text("WOLFMUX_MAP_GITHUB=off\n")
        self.later()
        self.assertEqual(len(self.calls()), before)

    def test_off_gives_no_events(self):
        self.round()
        self.says(answer([pull(1, self.oid, rollup({"FAILURE": 1}))]))
        self.round()
        self.assertEqual(self.lines(), [(1, "checks_failed")])
        self.config.write_text("WOLFMUX_MAP_GITHUB=off\n")
        self.assertEqual(self.hub.events().entries, [])

    def test_off_is_off_for_the_event_cursor(self):
        self.round()
        self.config.write_text("WOLFMUX_MAP_GITHUB=off\n")
        self.assertFalse(self.hub.events().on)

    def test_off_between_the_two_calls_of_a_round(self):
        def token(*_):
            self.config.write_text("WOLFMUX_MAP_GITHUB=off\n")
            return TOKEN
        with patch.object(self.hub, "_token", side_effect=token):
            self.hub.view()
            self.hub.step()
        self.assertEqual(self.calls(), [])

    def test_a_replaced_login_is_not_used_again(self):
        self.on(f"{SHOP}=one")
        self.round()
        before = len(self.calls("api"))
        self.on(f"{SHOP}=two")
        self.later()
        self.assertEqual([call["env"]["GH_TOKEN"] for call in self.calls("api")[before:]], [OTHER_TOKEN])

    def during_the_call(self, setting):
        """The settings change while gh reads a good new answer, and nobody else looks at them."""
        real = self.hub._call

        def call(generation, command, more):
            result = real(generation, command, more)
            if command[1] == "api":
                self.on(setting)
            return result

        self.clock.passed += 61
        self.hub.view()
        with patch.object(self.hub, "_call", side_effect=call):
            self.hub.step()

    def test_an_answer_for_a_replaced_login_is_not_stored(self):
        self.on(f"{SHOP}=one")
        self.round()
        repo = self.hub._repos[SHOP]
        self.says(answer([pull(1, self.oid, rollup({"FAILURE": 1})), pull(2, self.oid)]))
        self.during_the_call(f"{SHOP}=two")
        self.assertEqual([fact["checks"]["state"] for fact in repo.facts.values()], ["none"])
        self.assertEqual((self.hub._prs, self.hub._trouble, list(self.hub._events)), ([], [], []))

    def test_a_first_answer_for_a_replaced_login_is_not_stored(self):
        self.on(f"{SHOP}=one")
        self.says(answer([pull(1, self.oid, rollup({"FAILURE": 1}))]))
        self.during_the_call(f"{SHOP}=two")
        self.assertEqual((self.hub._repos, self.hub._prs, self.hub._trouble), ({}, [], []))

    def test_a_login_replaced_while_the_answer_is_linked_publishes_nothing(self):
        self.on(f"{SHOP}=one")
        self.round()
        self.says(answer([pull(1, self.oid, rollup({"FAILURE": 1}))]))
        real = github._Repo.link

        def link(repo, now):
            real(repo, now)
            if len(self.calls("api")) == 2:
                self.on(f"{SHOP}=two")

        self.clock.passed += 61
        self.hub.view()
        with patch.object(github._Repo, "link", link):
            self.hub.step()
        self.assertEqual((self.hub._prs, self.hub._trouble, list(self.hub._events)), ([], [], []))

    def test_a_replaced_login_takes_what_it_read_with_it_and_nothing_else(self):
        self.on(f"{SHOP}=one")
        other = self.clone("other", url="https://github.com/example-org/Other.git")
        self.agent("bravo", other)
        commits = {SHOP: self.oid, "example-org/Other": git(other, "rev-parse", "HEAD")}
        for checks in (None, rollup({"FAILURE": 1})):
            for name, oid in commits.items():
                self.says(answer([pull(1, oid, checks)]), repo=name)
            before = self.round()
        self.assertEqual((len(before["prs"]), len(before["trouble"]), len(self.hub.events().entries)), (2, 2, 2))
        kept = lambda rows: [row for row in rows if row["repo"] == "example-org/Other"]
        tip = self.hub.events().tip

        self.on(f"{SHOP}=two")
        shown = self.hub.view()
        self.assertEqual([(repo["repo"], repo["state"], repo["checked_at"] is None) for repo in sorted(
            shown["github"]["repos"], key=lambda repo: repo["repo"])],
            [("example-org/Other", "ok", False), (SHOP, "not_known_yet", True)])
        for part in ("prs", "trouble"):
            self.assertEqual(shown[part], kept(before[part]))
        self.assertEqual([event["repo"] for _, event in self.hub.events().entries], ["example-org/Other"])

        self.says('{"errors":[{"type":"NOT_FOUND"}]}', code=1)
        shown = self.round()
        states = {repo["repo"]: (repo["state"], repo["checked_at"] is None) for repo in shown["github"]["repos"]}
        self.assertEqual(states, {SHOP: ("no_access", True), "example-org/Other": ("ok", False)})
        self.assertEqual(([row["repo"] for row in shown["prs"]], [row["repo"] for row in shown["trouble"]]),
                         (["example-org/Other"], ["example-org/Other"]))
        self.assertEqual((len(self.hub.events().entries), self.hub.events().tip), (1, tip))

    def test_a_change_for_one_repository_loses_no_line_of_another(self):
        self.round()
        self.says(answer([pull(1, self.oid, rollup({"FAILURE": 1}))]))
        real = github._Repo.link

        def link(repo, now):
            real(repo, now)
            if len(self.calls("api")) == 2:
                self.on("example-org/other=two")

        self.clock.passed += 61
        self.hub.view()
        with patch.object(github._Repo, "link", link):
            self.hub.step()
        self.assertEqual(self.lines(), [])
        self.round()
        self.round()
        self.assertEqual(self.lines(), [(1, "checks_failed")])

    def test_the_first_read_with_a_new_login_makes_no_lines(self):
        self.on(f"{SHOP}=one")
        self.round()
        self.on(f"{SHOP}=two")
        self.says(answer([pull(1, self.oid, rollup({"FAILURE": 1})), pull(2, self.oid)],
                         [merged(3, self.oid, self.clock.wall() - 30)]))
        shown = self.round()
        self.assertEqual((len(shown["prs"]), len(shown["trouble"]), self.lines()), (3, 1, []))

    def test_a_change_during_the_start_of_gh_stops_it_without_another_reader(self):
        self.says(answer([pull(1, self.oid)]), sleep=30)
        start = subprocess.Popen
        for setting in ("off", f"on\nWOLFMUX_MAP_GITHUB_LOGINS={SHOP}=two"):
            with self.subTest(setting):
                self.on()
                self.clock.passed += 61
                self.hub.view()

                def slow(command, **more):
                    if command[1] == "api":
                        self.config.write_text(f"WOLFMUX_MAP_GITHUB={setting}\n")
                    return start(command, **more)

                began = monotonic()
                with patch("github.subprocess.Popen", side_effect=slow), patch("github.CALL_SECONDS", 5):
                    self.hub.step()
                self.assertLess(monotonic() - began, 4)

    def test_a_slow_start_of_gh_holds_up_no_snapshot_and_is_stopped_by_off(self):
        self.says(answer([pull(1, self.oid)]), sleep=30)
        started, go, start = Event(), Event(), subprocess.Popen

        def slow(command, **more):
            if command[1] == "api":
                started.set()
                go.wait(5)
            return start(command, **more)

        self.hub.view()
        with patch("github.subprocess.Popen", side_effect=slow):
            thread = Thread(target=self.hub.step)
            thread.start()
            self.assertTrue(started.wait(5))
            began = monotonic()
            self.hub.view()
            self.config.write_text("WOLFMUX_MAP_GITHUB=off\n")
            self.assertFalse(self.hub.view()["github"]["on"])
            took = monotonic() - began
            go.set()
            thread.join(5)
        self.assertLess(took, 1)
        self.assertFalse(thread.is_alive())


class ReadOnlyTests(Case):
    def test_the_source_can_only_read(self):
        text = SOURCE.read_text()
        self.assertNotIn("mutation", text.lower())
        self.assertEqual(len(re.findall(r"^QUERY = \"\"\"\nquery\(", text, re.M)), 1)
        self.assertEqual(text.count('"query=" + QUERY'), 1)
        self.assertEqual(len(re.findall(r"\bQUERY\b", text)), 2)
        self.assertEqual(re.findall(r"\[gh, [^\]]*?\"(\w+)\", \"(\w+)\"", text), [("api", "graphql"), ("auth", "token")])
        self.assertEqual(len(re.findall(r"\[gh\b", text)), 2)
        self.assertEqual(len(re.findall(r"subprocess\.(?:Popen|run|call|check)", text)), 1)
        self.assertNotIn("shell=True", text)
        # The file that checks the answers starts nothing and opens nothing.
        reading = Path(github_answer.__file__).read_text()
        self.assertEqual(re.findall(r"^(?:from|import) (\w+)", reading, re.M),
                         ["__future__", "datetime", "json", "re", "unicodedata"])
        self.assertNotIn("mutation", reading.lower())
        self.assertNotIn("open(", reading)

    def test_arguments_and_environment_are_only_the_listed_ones(self):
        self.says(answer([pull(1, self.one_agent())]))
        noise = {"GH_DEBUG": "api", "DEBUG": "1", "GH_HOST": "other.invalid", "GH_CONFIG_DIR": "/nowhere",
                 "HTTPS_PROXY": "http://proxy.invalid", "GITHUB_TOKEN": "x", "GH_TOKEN": "y", "HOME": str(self.root)}
        with patch.dict(os.environ, noise):
            self.round()
        token, api = self.calls()
        self.assertEqual(token["args"], ["auth", "token", "--hostname", "github.com", "--user", "one"])
        self.assertEqual(api["args"], ["api", "graphql", "--hostname", "github.com", "-f", "query=" + github.QUERY,
                                       "-f", "owner=example-org", "-f", "name=shop"])
        names = {"HOME", "PATH", "GH_PROMPT_DISABLED", "NO_COLOR", "GH_NO_UPDATE_NOTIFIER",
                 "GH_NO_EXTENSION_UPDATE_NOTIFIER"}
        self.assertEqual(set(token["env"]) - PYTHON_OWN, names)
        self.assertEqual(set(api["env"]) - PYTHON_OWN, names | {"GH_TOKEN"})
        self.assertEqual((api["env"]["GH_TOKEN"], api["env"]["HOME"], api["env"]["PATH"]),
                         (TOKEN, str(self.root), github.TOOL_PATH))


class FactTests(Case):
    def shown(self, **more):
        oid = getattr(self, "oid", None) or self.one_agent()
        self.oid = oid
        self.says(answer([pull(1, oid, **more)]))
        view = self.round()
        return view["prs"][0], view["trouble"]

    def test_every_state_of_the_checks(self):
        for runs, statuses, total, state in (
            ({"FAILURE": 1, "IN_PROGRESS": 1, "SUCCESS": 1}, {}, None, "failed"),
            ({"TIMED_OUT": 1}, {}, None, "failed"), ({"STARTUP_FAILURE": 1}, {}, None, "failed"),
            ({}, {"ERROR": 1}, None, "failed"), ({}, {"FAILURE": 1}, None, "failed"),
            ({"QUEUED": 1, "ACTION_REQUIRED": 1, "SUCCESS": 1}, {}, None, "running"),
            ({"SUCCESS": 2}, {"PENDING": 1}, None, "running"), ({"SUCCESS": 1}, {"EXPECTED": 1}, None, "running"),
            ({"SUCCESS": 1, "A_NEW_WORD": 1}, {}, None, "running"), ({"SUCCESS": 1}, {}, 2, "running"),
            ({"ACTION_REQUIRED": 1, "CANCELLED": 1, "SUCCESS": 1}, {}, None, "waiting"),
            ({"CANCELLED": 1, "SUCCESS": 9}, {}, None, "cancelled"),
            ({"SUCCESS": 1, "NEUTRAL": 1, "SKIPPED": 1, "STALE": 1}, {}, None, "passed"),
            ({}, {"SUCCESS": 1}, None, "passed"),
            ({"NEUTRAL": 1, "SKIPPED": 1, "STALE": 1}, {}, None, "none"), ({}, {}, None, "none"),
        ):
            with self.subTest(runs=runs, statuses=statuses):
                self.assertEqual(github_answer.checks_of(rollup(runs, statuses, total))["state"], state)
        self.assertEqual(github_answer.checks_of(None), {"state": "none", "failed": 0, "running": 0, "passed": 0})
        self.assertEqual(github_answer.checks_of(rollup({"FAILURE": 2, "QUEUED": 1, "SUCCESS": 3}, {"ERROR": 1})),
                         {"state": "failed", "failed": 3, "running": 1, "passed": 3})

    def test_only_failed_checks_changes_and_conflict_alert(self):
        for more, field, value, reasons in (
            ({"checks": rollup({"FAILURE": 1})}, None, None, ["checks"]),
            ({"checks": rollup({"CANCELLED": 1})}, None, None, None),
            ({"checks": rollup({"SUCCESS": 1})}, None, None, None),
            ({"reviewDecision": "CHANGES_REQUESTED"}, "review", "changes", ["changes"]),
            ({"reviewDecision": "APPROVED", "reviews": ["CHANGES_REQUESTED"]}, "review", "approved", None),
            ({"reviews": ["APPROVED", "CHANGES_REQUESTED"]}, "review", "changes", ["changes"]),
            ({"reviews": ["DISMISSED"]}, "review", "none", None),
            ({"reviews": ["APPROVED"]}, "review", "approved", None),
            ({"requests": 2}, "review", "requested", None),
            ({"reviewDecision": "REVIEW_REQUIRED"}, "review", "none", None),
            ({"mergeable": "CONFLICTING"}, "conflict", "yes", ["conflict"]),
            ({"mergeable": "MERGEABLE"}, "conflict", "no", None),
        ):
            with self.subTest(more):
                shown, trouble = self.shown(**more)
                if field:
                    self.assertEqual(shown[field], value)
                self.assertEqual([item["reasons"] for item in trouble], [reasons] if reasons else [])

    def test_two_reasons_are_one_alert_and_a_draft_counts(self):
        shown, trouble = self.shown(checks=rollup({"FAILURE": 1}), mergeable="CONFLICTING", isDraft=True,
                                    reviewDecision="CHANGES_REQUESTED")
        self.assertEqual(len(trouble), 1)
        self.assertEqual(trouble[0]["reasons"], ["checks", "changes", "conflict"])
        self.assertTrue(trouble[0]["draft"] and shown["draft"])
        self.assertEqual(self.shown()[1], [])  # Gone when GitHub no longer reports a reason.

    def test_unknown_conflict_keeps_the_value_of_the_same_commit_only(self):
        self.assertEqual(self.shown(mergeable="UNKNOWN")[0]["conflict"], "unknown")
        self.assertEqual(self.shown(mergeable="CONFLICTING")[0]["conflict"], "yes")
        self.assertEqual(self.lines(), [])  # It was so at the start as far as the Map can tell.
        shown, trouble = self.shown(mergeable="UNKNOWN")
        self.assertEqual((shown["conflict"], len(trouble)), ("yes", 1))
        self.oid = self.commit(self.root / "shop", NOW)
        shown, trouble = self.shown(mergeable="UNKNOWN")
        self.assertEqual((shown["conflict"], trouble, self.lines()), ("unknown", [], []))
        shown, trouble = self.shown(mergeable="CONFLICTING")
        self.assertEqual((shown["conflict"], len(trouble), self.lines()), ("yes", 1, []))  # It never went away.

    def test_a_conflict_that_begins_with_a_push_is_told_when_github_knows_it(self):
        self.shown(mergeable="MERGEABLE")
        self.oid = self.commit(self.root / "shop", NOW)
        for mergeable in ("UNKNOWN", "UNKNOWN"):
            self.shown(mergeable=mergeable)
        self.assertEqual(self.lines(), [])
        self.shown(mergeable="CONFLICTING")
        self.assertEqual(self.lines(), [(1, "conflict")])

    def test_a_conflict_that_stays_over_a_push_is_told_once(self):
        shop = self.clone()
        self.agent("alpha", shop)
        self.on()
        first = git(shop, "rev-parse", "HEAD")
        self.says(answer([pull(1, first)]))
        self.round()
        self.says(answer([pull(1, first, mergeable="CONFLICTING")]))
        self.round()
        self.commit(shop)
        second = git(shop, "rev-parse", "HEAD")
        for mergeable in ("UNKNOWN", "UNKNOWN", "CONFLICTING"):
            self.says(answer([pull(1, second, mergeable=mergeable)]))
            self.round()
        self.assertEqual(self.lines(), [(1, "conflict")])

    def test_a_fork_is_not_shown(self):
        self.says(answer([pull(1, self.one_agent(), isCrossRepository=True)]))
        self.assertEqual(self.round()["prs"], [])

    def test_more_than_fifty_open_is_said(self):
        oid = self.one_agent()
        self.says(answer([pull(number, oid) for number in range(1, 51)], total=51))
        self.assertTrue(self.round()["github"]["repos"][0]["capped"])
        self.says(answer([pull(number, oid) for number in range(1, 51)], total=50))
        self.assertFalse(self.round()["github"]["repos"][0]["capped"])

    def test_merged_is_a_fact_without_checks(self):
        self.says(answer(done=[merged(7, self.one_agent(), NOW - 5)]))
        view = self.round()
        self.assertEqual({key: view["prs"][0][key] for key in ("state", "checks", "review", "conflict")},
                         {"state": "merged", "checks": None, "review": None, "conflict": None})
        self.assertEqual(view["trouble"], [])

    def test_the_twenty_first_repository_is_listed_and_not_asked(self):
        self.on()
        for number in range(21):
            folder = self.clone(f"r{number}", f"https://github.com/example-org/r{number}", commit=False)
            log = folder / ".git" / "logs" / "HEAD"
            log.parent.mkdir(exist_ok=True)
            log.write_text("")
            os.utime(log, (NOW - number, NOW - number))
            self.agent(f"a{number}", folder)
            self.says(answer(), f"example-org/r{number}")
        rows = {row["repo"]: row["state"] for row in self.round()["github"]["repos"]}
        self.assertEqual(rows.pop("example-org/r20"), "not_checked")
        self.assertEqual(set(rows.values()), {"ok"})
        self.assertEqual(len(rows), 20)
        self.assertEqual(len(self.calls("api")), 20)
        self.assertEqual(len(self.calls("auth")), 1)

    def test_projects_without_github(self):
        self.on()
        self.agent("a", self.clone("plain", None), "none-1")
        self.agent("b", self.clone("other", "https://gitlab.example/example-org/shop"), "other-1")
        self.agent("c", self.root / "gone", "gone-1")
        rows = self.round()["github"]["repos"]
        self.assertEqual([(row["repo"], row["project"], row["state"]) for row in rows],
                         [(None, "gone-1", "no_github"), (None, "none-1", "no_github"), (None, "other-1", "no_github")])
        self.assertEqual(self.calls("api"), [])


class ActivityTests(Case):
    def test_each_change_makes_one_line_and_the_first_read_makes_none(self):
        oid = self.one_agent()
        bad = {"mergeable": "CONFLICTING", "reviewDecision": "CHANGES_REQUESTED"}
        self.says(answer([pull(1, oid, rollup({"SUCCESS": 1})), pull(2, oid, rollup({"FAILURE": 1}), **bad)],
                         [merged(3, oid, NOW - 60)]))
        self.round()
        self.assertEqual(self.lines(), [])
        created = github._iso(NOW + 70)
        self.says(answer([pull(1, oid, rollup({"FAILURE": 1}), requests=1, **bad),
                          pull(4, oid, rollup({"QUEUED": 1}), createdAt=created)], [merged(2, oid, NOW + 80)]))
        self.round()
        expected = [(4, "opened"), (2, "merged"), (1, "checks_failed"), (1, "review_asked"),
                    (1, "changes_requested"), (1, "conflict")]
        self.assertCountEqual(self.lines(), expected)
        self.round()
        self.assertCountEqual(self.lines(), expected)
        events = {(event["number"], event["what"]): event for _, event in self.hub.events().entries}
        self.assertEqual((events[4, "opened"]["at"], events[4, "opened"]["seen"]), (created, False))
        self.assertEqual((events[2, "merged"]["at"], events[2, "merged"]["seen"]), (github._iso(NOW + 80), False))
        self.assertEqual((events[1, "conflict"]["at"], events[1, "conflict"]["seen"]), (github._iso(NOW + 120), True))
        self.assertEqual(len({event["key"] for event in events.values()}), len(expected))
        self.says(answer([pull(1, oid, rollup({"SUCCESS": 1}), requests=1)]))
        self.round()
        self.assertEqual(self.lines()[len(expected):], [(1, "checks_passed")])

    def test_a_restart_replays_nothing(self):
        oid = self.one_agent()
        self.says(answer([pull(1, oid, rollup({"FAILURE": 1}))], [merged(2, oid, NOW + 10)]))
        self.round()
        again = self.reader()
        self.assertEqual(len(self.round(hub=again)["trouble"]), 1)
        self.round(hub=again)
        self.assertEqual(self.lines(again), [])

    def test_a_pull_request_that_comes_back_into_the_answer_is_not_new(self):
        oid = self.one_agent()
        self.says(answer())
        self.round()
        node = pull(5, oid, rollup({"FAILURE": 1}), createdAt=github._iso(NOW + 100))
        for nodes in ([node], [], [node]):
            self.says(answer(nodes))
            self.round()
        self.assertEqual(self.lines(), [(5, "opened"), (5, "checks_failed")])


class WaitTests(Case):
    def test_failures_wait_longer_and_one_success_resets(self):
        oid = self.one_agent()
        self.says("", code=1)
        self.assertEqual(self.round()["github"]["repos"][0]["state"], "unreachable")
        for wait in (60, 120, 240, 480, 900, 900):
            before = len(self.calls("api"))
            self.round(wait - 1)
            self.assertEqual(len(self.calls("api")), before, wait)
            for _ in range(61):  # The rounds are a minute apart: the next one after the wait asks.
                self.round(1)
                if len(self.calls("api")) > before:
                    break
            self.assertEqual(len(self.calls("api")), before + 1, wait)
        self.says(answer([pull(1, oid)]))
        self.round(961)
        self.assertEqual(self.hub.view()["github"]["repos"][0]["state"], "ok")
        self.says("", code=1)
        self.round()
        before = len(self.calls("api"))
        self.round(61)
        self.assertEqual(len(self.calls("api")), before + 1)

    def test_a_failure_keeps_the_last_facts_with_their_age(self):
        oid = self.one_agent()
        self.says(answer([pull(1, oid, rollup({"FAILURE": 1}))]))
        good = self.round()
        self.says("", code=1)
        bad = self.round()
        self.assertEqual((bad["prs"], bad["trouble"]), (good["prs"], good["trouble"]))
        self.assertEqual(bad["github"]["checked_at"], good["github"]["checked_at"])
        self.assertEqual(bad["github"]["repos"][0]["checked_at"], github._iso(NOW + 60))

    def test_few_points_left_pause_until_the_reset(self):
        oid = self.one_agent()
        self.says(answer([pull(1, oid)], remaining=499, reset=NOW + 60 + 600))
        self.assertEqual(self.round()["github"]["repos"][0]["state"], "ok")
        self.assertEqual(self.round()["github"]["repos"][0]["state"], "limited")
        self.round(480)
        self.assertEqual(len(self.calls("api")), 1)
        self.assertEqual(self.round(120)["github"]["repos"][0]["state"], "ok")  # Asked again after the reset.
        self.assertEqual(len(self.calls("api")), 2)

    def test_a_limited_login_is_not_asked_for_its_other_repositories(self):
        for name in ("one", "two"):
            self.agent(name, self.clone(name, url=f"https://github.com/example-org/{name}.git"))
            self.says('{"errors":[{"type":"RATE_LIMITED"}]}', repo=f"example-org/{name}", code=1)
        self.on()
        states = [repo["state"] for repo in self.round()["github"]["repos"]]
        self.assertEqual((states, len(self.calls("api"))), (["limited", "limited"], 1))

    def test_old_facts_never_look_current_after_a_logout_or_without_gh(self):
        oid = self.one_agent()
        self.says(answer([pull(1, oid)]))
        self.assertEqual(self.round()["github"]["repos"][0]["state"], "ok")
        with patch.object(self.hub, "_gh", None), patch("github._fixed_tool", return_value=None):
            shown = self.round()["github"]
            self.assertEqual((shown["state"], shown["repos"][0]["state"]), ("no_gh", "unreachable"))
        self.assertEqual(self.round()["github"]["repos"][0]["state"], "ok")
        self.logins({})
        shown = self.round()["github"]
        self.assertEqual((shown["state"], shown["repos"][0]["state"]), ("no_login", "no_account"))
        with patch.object(self.hub, "_token", side_effect=lambda *_: self.assertEqual(self.hub._state, "no_login")):
            self.round()

    def test_a_round_that_breaks_does_not_leave_old_facts_as_current(self):
        oid = self.one_agent()
        self.says(answer([pull(1, oid)]))
        self.round()
        with patch.object(self.hub, "_found", side_effect=RuntimeError), self.assertRaises(RuntimeError):
            self.round()
        self.assertEqual(self.hub.view()["github"]["repos"][0]["state"], "unreachable")
        self.assertEqual(self.round()["github"]["repos"][0]["state"], "ok")

    def test_a_number_that_is_none_is_a_broken_answer(self):
        oid = self.one_agent()
        self.says(answer([pull(1, oid, rollup({"SUCCESS": 2}))]))
        good = self.round()["prs"]
        for bad in (float("nan"), float("inf"), 1.5, True, -1, "1", None):
            for where, node, more in (
                ("one count", pull(1, oid, rollup({"SUCCESS": bad}, total=1)), {}),
                ("all checks", {**pull(1, oid), "commits": {"nodes": [{"commit": {"statusCheckRollup": {"contexts": {
                    "totalCount": bad, "checkRunCountsByState": None, "statusContextCountsByState": None}}}}]}}, {}),
                ("requests", pull(1, oid, requests=bad), {}),
                ("points left", pull(1, oid), {"remaining": bad}),
                ("open", pull(1, oid), {"total": bad} if bad is not None else {"total": "1"}),
            ):
                with self.subTest(where, bad=bad):
                    self.says(answer([node], **more))
                    shown = self.round(1000)
                    json.dumps(shown, allow_nan=False)
                    self.assertEqual((shown["github"]["repos"][0]["state"], shown["prs"]), ("unreachable", good))
        self.says(answer([pull(1, oid)]).replace('"data"', '"extra": NaN, "data"', 1))
        self.assertEqual(self.round(1000)["github"]["repos"][0]["state"], "unreachable")

    def test_what_a_failed_answer_means(self):
        self.one_agent()
        error = lambda kind, data=None: json.dumps({"data": data, "errors": [{"type": kind, "message": "No"}]})
        for out, code, state in (
            (error("NOT_FOUND", {"repository": None}), 1, "no_account"), (error("FORBIDDEN"), 1, "no_account"),
            (error("RATE_LIMITED"), 1, "limited"), (error("SOMETHING"), 1, "unreachable"),
            ('{"message":"You have exceeded a secondary rate limit","status":"403"}', 1, "limited"),
            ('{"message":"Bad credentials","status":"401"}', 1, "expired"),
            ('{"data":{"repository":null,"rateLimit":{}}}', 0, "no_account"),
            ("{broken", 0, "unreachable"), ("[]", 0, "unreachable"), ("null", 0, "unreachable"),
            ('{"data":{}}', 0, "unreachable"), ("[" * 100000, 0, "unreachable"), ("<html>", 1, "unreachable"),
            (json.dumps({**json.loads(answer()), "errors": [{"type": "FORBIDDEN"}]}), 1, "no_account"),
        ):
            with self.subTest(out[:60]):
                self.says(out, code=code)
                self.assertEqual(self.round(1000)["github"]["repos"][0]["state"], state)

    def test_no_gh_and_no_login(self):
        self.one_agent()
        self.logins({})
        shown = self.round()
        self.assertEqual((shown["github"]["state"], shown["github"]["repos"][0]["state"]), ("no_login", "not_known_yet"))
        self.assertEqual(self.calls("api"), [])
        hub = GitHub(lambda: self.places, config=self.config, now=self.clock.now, wall=self.clock.wall, threaded=False)
        with patch("github._fixed_tool", return_value=None):
            self.assertEqual(self.round(hub=hub)["github"], {
                "on": True, "state": "no_gh", "checked_at": None, "repos": [], "events_id": hub.events().events_id})


class LinkTests(Case):
    def test_the_commit_links_and_the_branch_name_does_not(self):
        shop = self.clone()
        alpha, bravo = self.worktree(shop, "alpha"), self.worktree(shop, "bravo")
        one, _ = self.agent("alpha", alpha), self.agent("bravo", bravo)
        self.on()
        oid = self.commit(alpha)
        self.says(answer([pull(1, oid, headRefName="team/other-name"), pull(2, "b" * 40, headRefName="ai/bravo")]))
        self.assertEqual([(pr["number"], pr["agent"]) for pr in self.round()["prs"]], [(1, one)])

    def test_the_agent_that_made_the_commit_wins_over_one_that_took_it_later(self):
        shop = self.clone()
        alpha, bravo, charlie = (self.worktree(shop, name) for name in ("alpha", "bravo", "charlie"))
        agents = [self.agent(name, tree) for name, tree in (("zulu", alpha), ("bravo", bravo), ("charlie", charlie))]
        self.on()
        oid = self.commit(alpha, NOW - 5 * DAY)
        git(bravo, "merge", "-q", "--ff-only", oid, at=NOW - 2 * DAY)
        git(charlie, "reset", "-q", "--hard", oid, at=NOW - DAY)
        self.says(answer([pull(1, oid)]))
        self.assertEqual([pr["agent"] for pr in self.round()["prs"]], [agents[0]])
        self.places = self.places[1:]  # Nobody left who made it: the most recent entry.
        self.assertEqual([pr["agent"] for pr in self.round()["prs"]], [agents[2]])

    def test_a_removed_worktree_is_not_the_repository_around_it(self):
        shop = self.clone()
        oid = git(shop, "rev-parse", "HEAD")
        self.agent("alpha", shop / "worktrees" / "gone")
        self.agent("bravo", shop)
        self.on()
        self.says(answer([pull(1, oid)]))
        self.assertTrue(self.round()["prs"][0]["agent"].endswith("/bravo"))
        self.places = self.places[:1]
        self.assertEqual(self.round()["prs"], [])

    def test_a_time_that_is_no_time_spoils_nothing(self):
        shop = self.clone()
        self.agent("alpha", shop)
        self.on()
        log = shop / ".git/logs/refs/remotes/origin/topic"
        log.parent.mkdir(parents=True)
        log.write_text(f"{'0' * 40} {'a' * 40} A <a@example.org> {'9' * 400} +0000\tupdate by push\n")
        self.says(answer([pull(1, "a" * 40, headRefName="topic")]))
        shown = self.round()
        self.assertEqual((shown["github"]["repos"][0]["state"], shown["prs"]), ("ok", []))

    def test_which_history_lines_make_a_commit(self):
        for message, made in (
            ("commit: x", True), ("commit (amend): x", True), ("commit (merge): x", True), ("cherry-pick: x", True),
            ("merge topic: Merge made by the 'ort' strategy.", True), ("merge topic: Fast-forward", False),
            ("pull: Fast-forward", False), ("rebase (pick): x", True), ("rebase -i (squash): x", True),
            ("rebase (start): checkout main", False), ("rebase (finish): returning to refs/heads/x", False),
            ("rebase finished: refs/heads/x onto y", False), ("cherry-pick: fast-forward", False),
            ("cherry-pick: fix the fast-forward check", True), ("rebase (pick): allow Fast-forward merges", True),
            ("checkout: moving from a to b", False), ("reset: moving to x", False), ("clone: from x", False),
        ):
            with self.subTest(message):
                self.assertEqual(github._CREATED.match(message.encode()) is not None, made)

    def test_a_push_from_this_clone_links_to_the_project_for_seven_days(self):
        shop = self.clone()
        self.agent("alpha", shop)
        self.on()
        self.pushed(shop, "team/recent", NOW - 6 * DAY)
        self.pushed(shop, "team/old", NOW - 8 * DAY)
        self.says(answer([pull(1, "a" * 40, rollup({"FAILURE": 1}), headRefName="team/recent"),
                          pull(2, "b" * 40, headRefName="team/old"), pull(3, "c" * 40, headRefName="somebody/else")]))
        view = self.round()
        self.assertEqual([(pr["number"], pr["agent"], pr["team"], pr["project"]) for pr in view["prs"]],
                         [(1, None, None, "demo-1")])
        self.assertEqual((view["trouble"][0]["agent"], view["trouble"][0]["project"]), (None, "demo-1"))
        self.assertEqual(self.round(DAY + 60)["prs"], [])

    def test_a_fetch_is_not_a_push(self):
        shop = self.clone()
        self.agent("alpha", shop)
        self.on()
        self.pushed(shop, "team/x", NOW - DAY)
        log = shop / ".git/logs/refs/remotes/origin/team/x"
        log.write_text(log.read_text().replace("update by push", "fetch origin: fast-forward"))
        self.says(answer([pull(1, "a" * 40, headRefName="team/x")]))
        self.assertEqual(self.round()["prs"], [])

    def test_two_projects_on_one_repository_ask_once(self):
        shop = self.clone()
        self.agent("alpha", shop, "one-1")
        self.agent("bravo", self.worktree(shop, "bravo"), "two-2")
        self.on()
        self.says(answer([pull(1, self.commit(shop))]))
        view = self.round()
        self.assertCountEqual([row["project"] for row in view["github"]["repos"]], ["one-1", "two-2"])
        self.assertEqual([pr["project"] for pr in view["prs"]], ["one-1"])
        self.assertEqual(len(self.calls("api")), 1)


class LoginTests(Case):
    def test_the_token_is_found_nowhere(self):
        self.says(answer([pull(1, self.one_agent(), rollup({"FAILURE": 1}))]))
        before = (self.root / "logins").read_bytes()
        output = io.StringIO()
        with redirect_stdout(output), redirect_stderr(output):
            view = self.round()
            self.says("{broken", code=1)
            failed = self.round()
        texts = [json.dumps([view, failed, self.hub.events().entries]), output.getvalue(), repr(vars(self.hub)),
                 *(json.dumps(call["args"]) for call in self.calls())]
        for path in self.root.rglob("*"):
            if path.is_file() and path.name not in ("logins", "calls", "hosts.yml"):
                texts.append(path.read_bytes().decode("utf-8", "replace"))
        self.assertFalse([text[:80] for text in texts if "MARKEDTOKEN" in text])
        self.assertEqual((self.root / "logins").read_bytes(), before)

    def test_a_picked_login_reads_only_its_repository_and_does_not_fall_back(self):
        self.logins({"one": TOKEN, "two": OTHER_TOKEN})
        self.one_agent()
        self.agent("bravo", self.clone("site", "git@github.com:example-org/site.git"))
        self.on("Example-Org/Site=two")
        self.says(answer())
        self.says(answer(), "example-org/site")
        self.round()
        used = {call["args"][-1]: call["env"]["GH_TOKEN"] for call in self.calls("api")}
        self.assertEqual(used, {"name=shop": TOKEN, "name=site": OTHER_TOKEN})
        self.logins({"one": TOKEN})
        states = {row["repo"]: row["state"] for row in self.round()["github"]["repos"]}
        self.assertEqual(states, {SHOP: "ok", "example-org/site": "no_access"})

    def test_a_new_login_during_the_question_for_the_old_one_is_used_at_once(self):
        self.logins({"one": TOKEN, "two": OTHER_TOKEN}, sleep=30)
        oid = self.one_agent()
        self.on(f"{SHOP}=one")
        self.says(answer([pull(1, oid)]))
        self.hub.view()
        thread = Thread(target=self.hub.step)
        thread.start()
        while not self.calls("auth"):
            sleep(0.01)
        self.logins({"one": TOKEN, "two": OTHER_TOKEN})
        self.on(f"{SHOP}=two")
        self.hub.view()
        thread.join(5)
        self.assertFalse(thread.is_alive())
        self.assertEqual(self.round(0)["github"]["repos"][0]["state"], "ok")

    def test_a_new_login_is_used_at_once(self):
        self.logins({"one": TOKEN, "two": OTHER_TOKEN})
        self.one_agent()
        self.says("", code=1)
        self.round()
        self.on(f"{SHOP}=two")
        self.round(1)
        self.assertEqual([call["env"]["GH_TOKEN"] for call in self.calls("api")], [TOKEN, OTHER_TOKEN])


NO = json.dumps({"data": {"repository": None}, "errors": [{"type": "NOT_FOUND"}]})
EXPIRED = '{"message":"Bad credentials","status":"401"}'
THIRD_TOKEN = "gho_THIRDTOKEN5555555555"


class DetectedLoginTests(Case):
    """Nobody names a login: the first signed-in account that can read the repository is used."""

    def setUp(self):
        super().setUp()
        # Each login gets its own answer, as GitHub would give it.
        self.gh.write_text(FAKE_GH.replace('"answers" /', '"answers" / os.environ["GH_TOKEN"] /').format(
            python=sys.executable, root=str(self.root)))
        self.tokens = {"one": TOKEN, "two": OTHER_TOKEN, "example-org": THIRD_TOKEN}
        self.logins({"one": TOKEN, "two": OTHER_TOKEN})
        self.oid = self.one_agent()
        self.config.unlink()

    def gives(self, login, out, repo=SHOP, code=None, **more):
        path = self.root / "answers" / self.tokens[login] / repo.replace("/", "+")
        path.parent.mkdir(exist_ok=True)
        path.write_text(json.dumps({"out": out, "code": int(out == NO) if code is None else code, **more}))

    def row(self, seconds=60):
        row = self.round(seconds)["github"]["repos"][0]
        return row["state"], row["login"], row["login_source"]

    def asked(self):
        """The logins asked since the last look."""
        names = {token: name for name, token in self.tokens.items()}
        used = [names[call["env"]["GH_TOKEN"]] for call in self.calls("api")]
        (self.root / "calls").unlink(missing_ok=True)
        return used

    def test_the_second_account_is_found_and_kept(self):
        self.gives("one", NO)
        self.gives("two", answer([pull(1, self.oid)]))
        self.assertEqual(self.row(), ("ok", "two", "detected"))
        self.assertEqual(self.asked(), ["one", "two"])
        self.assertEqual(self.row(), ("ok", "two", "detected"))
        self.assertEqual(self.asked(), ["two"])

    def test_the_owner_goes_first_then_the_active_one_then_the_rest(self):
        self.logins(self.tokens, active="two")
        for login in self.tokens:
            self.gives(login, NO)
        self.assertEqual(self.row(), ("no_account", None, None))
        self.assertEqual(self.asked(), ["example-org", "two", "one"])

    def test_none_can_read_it_and_the_next_try_waits_longer(self):
        self.gives("one", NO)
        self.gives("two", NO)
        for _ in range(8):
            self.assertEqual(self.row(), ("no_account", None, None))
        self.assertEqual(self.asked(), ["one", "two"] * 4)  # After 0, 60, 180 and 420 seconds.

    def test_a_new_account_is_tried_at_once(self):
        self.gives("one", NO)
        self.gives("two", NO)
        for _ in range(5):
            self.row()
        self.asked()
        self.gives("example-org", answer())
        self.logins(self.tokens)
        self.assertEqual(self.row(60), ("ok", "example-org", "detected"))
        self.assertEqual(self.asked(), ["example-org"])

    def test_the_chosen_one_loses_access(self):
        self.gives("one", answer([pull(1, self.oid)]))
        self.gives("two", NO)
        self.row()
        self.gives("one", answer([pull(1, self.oid, rollup({"FAILURE": 1}))]))
        self.assertEqual(len(self.round()["events"]), 1)
        before = self.hub.events().events_id
        self.gives("one", NO)
        shown = self.round()
        self.assertEqual((shown["github"]["repos"][0]["state"], len(shown["prs"])), ("no_account", 1))
        self.gives("two", answer([pull(2, self.oid)]))
        shown = self.round()
        self.assertEqual((shown["github"]["repos"][0]["login"], [row["number"] for row in shown["prs"]],
                          shown["trouble"], shown["events"]), ("two", [2], [], []))
        self.assertNotEqual(shown["github"]["events_id"], before)
        self.gives("two", answer([pull(2, self.oid, rollup({"FAILURE": 1}))]))
        self.assertEqual([event["number"] for event in self.round()["events"]], [2])

    def test_the_chosen_one_is_signed_out(self):
        self.gives("one", answer([pull(1, self.oid)]))
        self.gives("two", answer([pull(2, self.oid)]))
        self.assertEqual(self.row(), ("ok", "one", "detected"))
        self.logins({"two": OTHER_TOKEN}, active="two")
        self.assertEqual(self.row(), ("ok", "two", "detected"))

    def test_rate_limit_and_unreachable_stop_the_search(self):
        self.gives("two", answer())
        for out, state in (('{"errors":[{"type":"RATE_LIMITED"}]}', "limited"), ("", "unreachable"),
                           ('{"message":"Internal Server Error","status":"500"}', "unreachable")):
            with self.subTest(out):
                self.gives("one", out, code=1)
                self.assertEqual(self.row(1000), (state, None, None))
                self.assertEqual(self.asked(), ["one"])

    def test_an_expired_login_is_named_when_the_next_account_can_read(self):
        self.gives("one", answer([pull(1, self.oid)]))
        self.assertEqual(self.row(), ("ok", "one", "detected"))
        self.assertEqual(self.asked(), ["one"])
        self.gives("one", json.dumps({"message": f"Bad credentials: {TOKEN}", "status": "401"}), code=1)
        self.gives("two", answer([pull(2, self.oid)]))
        shown = self.round()
        row = shown["github"]["repos"][0]
        self.assertEqual((row["state"], row["login"], row["login_source"], row["refused_login"]),
                         ("ok", "two", "detected", "one"))
        self.assertEqual([pr["number"] for pr in shown["prs"]], [2])
        self.assertNotIn(TOKEN, json.dumps(shown))
        self.assertEqual(self.asked(), ["one", "two"])

        row = self.round()["github"]["repos"][0]
        self.assertEqual((row["state"], row["login"], row["refused_login"]), ("ok", "two", "one"))
        self.assertEqual(self.asked(), ["two"])
        self.logins({"two": OTHER_TOKEN}, active="two")
        row = self.round()["github"]["repos"][0]
        self.assertEqual((row["state"], row["login"], row["refused_login"]), ("ok", "two", None))

    def test_an_expired_login_is_named_when_no_account_can_read(self):
        for order in (("one", "two"), ("two", "one")):
            with self.subTest(order):
                expired, other = order
                self.gives(expired, EXPIRED, code=1)
                self.gives(other, NO)
                row = self.round(1000)["github"]["repos"][0]
                self.assertEqual((row["state"], row["refused_login"]), ("expired", expired))
                self.assertEqual(self.asked(), ["one", "two"])

    def test_a_new_sign_in_is_checked_after_fifteen_minutes_without_switching_readers(self):
        self.gives("one", EXPIRED, code=1)
        self.gives("two", answer([pull(2, self.oid)]))
        self.assertEqual(self.round()["github"]["repos"][0]["refused_login"], "one")
        self.assertEqual(self.asked(), ["one", "two"])

        self.tokens["one"] = "gho_RENEWEDTOKEN6666666666"
        self.logins({login: self.tokens[login] for login in ("one", "two")})
        self.gives("one", answer([pull(1, self.oid)]))
        self.assertEqual(self.round(840)["github"]["repos"][0]["refused_login"], "one")
        self.assertFalse(any("one" in call["args"] for call in self.calls("auth")))
        self.assertEqual(self.asked(), ["two"])

        shown = self.round(60)
        row = shown["github"]["repos"][0]
        self.assertEqual((row["state"], row["login"], row["refused_login"]), ("ok", "two", None))
        self.assertEqual([pr["number"] for pr in shown["prs"]], [2])
        self.assertEqual(self.asked(), ["two", "one"])
        self.assertEqual(self.row(), ("ok", "two", "detected"))
        self.assertEqual(self.asked(), ["two"])

    def test_a_still_expired_sign_in_keeps_the_same_warning(self):
        self.gives("one", EXPIRED, code=1)
        self.gives("two", answer([pull(2, self.oid)]))
        self.round()
        events_id = self.hub.events().events_id
        self.asked()

        shown = self.round(900)
        row = shown["github"]["repos"][0]
        self.assertEqual((row["state"], row["login"], row["refused_login"]), ("ok", "two", "one"))
        self.assertEqual(self.asked(), ["two", "one"])
        self.assertEqual((shown["events"], self.hub.events().events_id), ([], events_id))
        self.assertEqual(self.round()["github"]["repos"][0]["refused_login"], "one")
        self.assertEqual(self.asked(), ["two"])

    def test_a_failed_sign_in_recheck_leaves_the_working_answer(self):
        self.gives("one", EXPIRED, code=1)
        self.gives("two", answer([pull(2, self.oid)]))
        self.round()
        self.asked()
        for out in ('{"errors":[{"type":"RATE_LIMITED"}]}', "",
                    '{"message":"Internal Server Error","status":"500"}'):
            with self.subTest(out):
                self.gives("one", out, code=1)
                shown = self.round(900)
                row = shown["github"]["repos"][0]
                self.assertEqual((row["state"], row["login"], row["refused_login"]), ("ok", "two", "one"))
                self.assertEqual([pr["number"] for pr in shown["prs"]], [2])
                self.assertEqual(self.asked(), ["two", "one"])

    def test_the_next_expired_sign_in_is_named_when_the_first_is_fixed(self):
        self.logins(self.tokens)
        for login in ("example-org", "one"):
            self.gives(login, EXPIRED, code=1)
        self.gives("two", answer())
        self.assertEqual(self.round()["github"]["repos"][0]["refused_login"], "example-org")
        self.asked()

        self.gives("example-org", NO)
        row = self.round(900)["github"]["repos"][0]
        self.assertEqual((row["state"], row["login"], row["refused_login"]), ("ok", "two", "one"))
        self.assertEqual(self.asked(), ["two", "example-org", "one"])

    def test_a_rate_limit_still_stops_the_search_after_an_expired_login(self):
        self.logins(self.tokens)
        self.gives("example-org", EXPIRED, code=1)
        self.gives("one", '{"errors":[{"type":"RATE_LIMITED"}]}', code=1)
        self.gives("two", answer())
        self.assertEqual(self.row(), ("limited", None, None))
        self.assertEqual(self.asked(), ["example-org", "one"])

    def test_a_timeout_switches_nothing(self):
        real = self.hub._call

        def late(generation, command, more):
            result = real(generation, command, more)
            return None if command[1] == "api" else result  # What _call gives for a call that took too long.

        for login in ("one", "two"):
            self.gives(login, answer())
        with patch.object(self.hub, "_call", side_effect=late):
            self.assertEqual(self.row(), ("unreachable", None, None))
        self.assertEqual(self.asked(), ["one"])
        self.assertEqual(self.row(1000), ("ok", "one", "detected"))
        with patch.object(self.hub, "_call", side_effect=late):
            self.assertEqual(self.row(), ("unreachable", "one", "detected"))
        self.assertEqual(self.asked(), ["one", "one"])

    def test_a_no_and_then_no_answer_is_not_no_account(self):
        self.gives("one", NO)
        self.gives("two", "", code=1)
        self.assertEqual(self.row(), ("unreachable", None, None))
        self.assertEqual(self.asked(), ["one", "two"])

    def test_a_limited_account_after_a_no_is_not_asked_and_the_first_one_not_every_round(self):
        self.agent("bravo", self.clone("site", "https://github.com/two/site.git"))
        self.gives("two", '{"errors":[{"type":"RATE_LIMITED"}]}', repo="two/site", code=1)
        self.gives("one", NO)
        os.utime(self.root / "site/.git/logs/HEAD", (NOW * 2, NOW * 2))  # Asked first.
        rows = {row["repo"]: row["state"] for row in self.round()["github"]["repos"]}
        self.assertEqual(rows, {SHOP: "limited", "two/site": "limited"})
        self.assertEqual(self.asked(), ["two", "one"])
        self.round(30)
        self.assertEqual(self.asked(), [])

    def test_an_account_without_a_token_is_passed_over_until_it_has_one(self):
        self.logins({"two": OTHER_TOKEN})
        self.hosts(["one", "two"])
        self.gives("two", NO)
        self.assertEqual(self.row(), ("unreachable", None, None))
        self.gives("two", answer())
        self.assertEqual(self.row(), ("ok", "two", "detected"))
        self.assertEqual(self.row(), ("ok", "two", "detected"))
        self.asked()
        self.gives("one", answer())
        self.logins({"one": TOKEN, "two": OTHER_TOKEN})
        self.assertEqual(self.row(), ("ok", "one", "detected"))
        self.assertEqual(self.row(), ("ok", "one", "detected"))
        self.assertEqual(self.asked(), ["one", "one"])

    def test_a_token_that_is_back_starts_one_search_and_no_more(self):
        self.logins({"two": OTHER_TOKEN})
        self.hosts(["one", "two"])
        self.gives("two", answer())
        self.row()
        for out, state in ((NO, "ok"), ("", "unreachable")):
            with self.subTest(state):
                self.logins({"two": OTHER_TOKEN})
                self.hosts(["one", "two"])
                self.hub._repos[SHOP].passed = frozenset({"one"})
                self.asked()
                self.gives("one", out, code=1)
                self.logins({"one": TOKEN, "two": OTHER_TOKEN})
                self.assertEqual(self.row(), (state, "two", "detected"))
                self.assertEqual(self.row(1000), ("ok", "two", "detected"))
                self.assertEqual(self.asked(), ["one", "two", "two"] if state == "ok" else ["one", "two"])

    def test_looks_for_a_missing_token_get_rarer(self):
        self.logins({"two": OTHER_TOKEN})
        self.hosts(["one", "two"])
        self.gives("two", answer())
        looks = lambda: sum("one" in call["args"] for call in self.calls("auth"))
        for _ in range(16):
            self.assertEqual(self.row(), ("ok", "two", "detected"))
        self.assertEqual(looks(), 5)  # After 0, 60, 180, 420 and 900 seconds.
        self.gives("one", answer())
        self.logins({"one": TOKEN, "two": OTHER_TOKEN})
        self.assertEqual(self.row(900), ("ok", "one", "detected"))
        self.assertEqual(looks(), 6)

    def test_an_expired_sign_in_is_named_until_there_is_a_new_one(self):
        def shown():
            row = self.round(1000)["github"]["repos"][0]
            return row["state"], row["login"], row["refused_login"]

        self.gives("two", NO)
        self.gives("one", EXPIRED, code=1)
        self.assertEqual(shown(), ("expired", None, "one"))  # No earlier facts.
        self.gives("one", answer([pull(1, self.oid)]))
        self.assertEqual(shown(), ("ok", "one", None))
        before = self.hub.view()
        self.gives("one", EXPIRED, code=1)
        self.assertEqual(shown(), ("expired", "one", "one"))
        after = self.hub.view()
        self.assertEqual((after["prs"], after["github"]["checked_at"], after["github"]["events_id"]),
                         (before["prs"], before["github"]["checked_at"], before["github"]["events_id"]))
        self.gives("one", answer([pull(1, self.oid)]))
        self.assertEqual(shown(), ("ok", "one", None))
        self.on(f"{SHOP}=two")
        self.gives("two", EXPIRED, code=1)
        self.assertEqual(shown(), ("expired", None, "two"))
        self.assertNotIn("one", self.asked()[-1:])

    def test_the_chosen_one_without_a_token_is_kept(self):
        self.gives("one", NO)
        self.gives("two", answer())
        self.assertEqual(self.row(), ("ok", "two", "detected"))
        self.asked()
        self.gives("one", answer())
        self.logins({"one": TOKEN})
        self.hosts(["one", "two"])
        self.assertEqual(self.row(), ("unreachable", "two", "detected"))
        self.assertEqual(self.asked(), [])

    def test_a_named_login_is_used_alone(self):
        self.on(f"{SHOP}=two")
        self.gives("one", answer())
        self.gives("two", NO)
        self.assertEqual(self.row(), ("no_access", None, None))
        self.gives("two", answer())
        self.assertEqual(self.row(), ("ok", "two", "set"))
        self.assertEqual(self.asked(), ["two", "two"])
        self.config.unlink()
        self.assertEqual(self.row(), ("ok", "one", "detected"))

    def test_off_during_the_search_ends_it(self):
        self.gives("one", NO)
        self.gives("two", answer())
        real = self.hub._call

        def call(generation, command, more):
            result = real(generation, command, more)
            if command[1] == "api":
                self.config.write_text("WOLFMUX_MAP_GITHUB=off\n")
            return result

        with patch.object(self.hub, "_call", side_effect=call):
            self.assertEqual(self.round()["github"]["state"], "off")
        self.assertEqual(self.asked(), ["one"])

    def test_no_token_shows_up_anywhere(self):
        self.gives("one", NO)
        self.gives("two", answer([pull(1, self.oid)]))
        output = io.StringIO()
        with redirect_stdout(output), redirect_stderr(output):
            shown = self.round()
        texts = [json.dumps(shown), output.getvalue(), repr(vars(self.hub)), repr(github.signed_in()),
                 *(json.dumps(call["args"]) for call in self.calls())]
        self.assertFalse([number for number, text in enumerate(texts) if "TOKEN" in text])


class AccountListTests(Case):
    def read(self, text):
        (self.root / ".config/gh/hosts.yml").write_text(text)
        return github.signed_in()

    def test_the_shapes_gh_writes(self):
        for text, names in (
            ("github.com:\n    users:\n        b:\n        a:\n    user: a\n    git_protocol: ssh\n", ("a", "b")),
            ("github.com:\n    user: a\n    oauth_token: gho_x\n", ("a",)),
            ('github.com:\n  users:\n    "123":\n      oauth_token: gho_x\n  user: "123"\n', ("123",)),
            ("other.invalid:\n    users:\n        x:\n    user: x\ngithub.com:\n    user: a\n", ("a",)),
            ("github.com:\n    user: a\nother.invalid:\n    users:\n        x:\n    user: x\n", ("a",)),
            ("github.com:\n    users:\n        -bad:\n        _bad:\n        a.b:\n        good:\n", ("good",)),
            ('github.com:\n    users:\n        a: ""\n        b: {}\n        c: null\n', ("a", "b", "c")),
            ("", ()), ("{}\n", ()), ("\0\xff[[[", ()), ("users:\n    a:\n", ()),
        ):
            with self.subTest(text):
                self.assertEqual(self.read(text), names)

    def test_a_missing_file_is_no_account_and_the_number_has_an_end(self):
        rows = "".join(f"        n{number}:\n" for number in range(50))
        names = self.read(f"github.com:\n    users:\n{rows}    user: n49\n")
        self.assertEqual((names[0], len(names)), ("n49", github.MAX_LOGINS))
        (self.root / ".config/gh/hosts.yml").unlink()
        self.assertEqual(github.signed_in(), ())


class EventsIdTests(Case):
    """The page throws its GitHub lines away when this value changes."""

    def setUp(self):
        super().setUp()
        self.logins({"one": TOKEN, "two": OTHER_TOKEN})
        self.oid = self.one_agent()
        self.says(answer([pull(1, self.oid)]))
        self.round()
        self.says(answer([pull(1, self.oid, rollup({"FAILURE": 1}))]))
        self.assertEqual(len(self.round()["events"]), 1)
        self.id = self.hub.events().events_id

    def test_it_stays_while_the_events_stay(self):
        self.assertIsInstance(self.id, str)
        self.assertTrue(self.id)
        shown = self.round()
        self.assertEqual((shown["github"]["events_id"], self.hub.events().events_id), (self.id, self.id))

    def test_off_and_on_again_are_new(self):
        self.config.write_text("WOLFMUX_MAP_GITHUB=off\n")
        off = self.hub.view()
        self.assertEqual((off["github"]["on"], off["events"]), (False, []))
        self.on()
        on = self.hub.view()
        self.assertEqual(len({self.id, off["github"]["events_id"], on["github"]["events_id"]}), 3)

    def test_another_login_is_new_for_the_first_reader(self):
        self.on(f"{SHOP}=two")
        read = self.hub.events()
        self.assertEqual(read.entries, [])
        self.assertNotEqual(read.events_id, self.id)
        self.assertEqual(self.hub.view()["github"]["events_id"], read.events_id)

    def test_going_back_to_the_first_login_is_new_too(self):
        self.on(f"{SHOP}=two")
        second = self.hub.events().events_id
        self.on()
        self.assertEqual(len({self.id, second, self.hub.events().events_id}), 3)

    def test_a_new_server_start_is_new(self):
        self.assertNotEqual(self.round(hub=self.reader())["github"]["events_id"], self.id)

    def test_another_origin_keeps_the_events_and_the_id(self):
        git(self.root / "shop", "remote", "set-url", "origin", "https://github.com/example-org/site.git")
        self.says(answer(), "example-org/site")
        shown = self.round()
        self.assertEqual([row["repo"] for row in shown["github"]["repos"]], ["example-org/site"])
        self.assertEqual(([event["repo"] for event in shown["events"]], shown["github"]["events_id"]), ([SHOP], self.id))


class HostileTests(Case):
    def test_only_exact_github_addresses_count(self):
        for url in (f"https://github.com/{SHOP}", f"https://github.com/{SHOP}.git", f"https://github.com/{SHOP}/",
                    f"https://user:secret@github.com/{SHOP}.git", f"git@github.com:{SHOP}.git",
                    f"ssh://git@github.com/{SHOP}.git", f"https://GitHub.com/{SHOP}"):
            self.assertEqual(github.repo_of(url), SHOP, url)
        for url in (None, "", f"https://github.com.evil.example/{SHOP}", f"https://evil.example/github.com/{SHOP}",
                    f"https://github.com@evil.example/{SHOP}", f"https://github.com:8443/{SHOP}",
                    f"git@github.com-work:{SHOP}", "https://github.com/a/..", "https://github.com/a/.",
                    "https://github.com/-a/b", "https://github.com/a/b/c", "https://github.com/a",
                    "https://github.com/a/b?x=1", "https://github.com/a/b#x", "https://github.com/a/b%2f..",
                    "https://github.com/a b/c", "https://github.com/a/b\nc", "file:///github.com/a/b", "/github.com/a/b",
                    "ext::sh -c id", f"https://www.github.com/{SHOP}", "https://github.com/ä/b",
                    f"https://github.com/{'a' * 40}/b", "https://[bad/a/b"):
            self.assertIsNone(github.repo_of(url), url)

    def test_the_password_in_an_address_is_shown_nowhere(self):
        self.agent("alpha", self.clone(url=f"https://user:SECRETWORD@github.com/{SHOP}.git"))
        self.on()
        self.says(answer())
        self.assertNotIn("SECRETWORD", json.dumps([self.round(), self.calls()]) + repr(vars(self.hub)))

    def test_a_branch_name_never_becomes_a_path(self):
        shop = self.clone()
        self.agent("alpha", shop)
        self.on()
        self.pushed(shop, "team/x", NOW - DAY)
        outside = shop / ".git/logs/refs/remotes/evil"
        outside.write_bytes((shop / ".git/logs/refs/remotes/origin/team/x").read_bytes())
        names = ("../evil", "--upload-pack=x", "-x", "/etc/passwd", "team/../team/x", "", "\0", "team/x\n")
        self.says(answer([pull(number, "a" * 40, headRefName=name) for number, name in enumerate(names, 1)]))
        view = self.round()
        self.assertEqual((view["github"]["repos"][0]["state"], view["prs"]), ("ok", []))

    def test_a_title_is_one_plain_line(self):
        self.assertEqual(github_answer.clean_title("<b>a</b>\n\r b\u202e\u2066c\u200b\x1b[1m\u2028d", 1), "<b>a</b> bc [1m d")
        self.assertEqual(len(github_answer.clean_title("x" * 5000, 1)), 200)
        self.assertEqual(github_answer.clean_title("\u202e\n", 12), "Pull request #12")

    def test_an_answer_that_is_too_long_or_late(self):
        self.one_agent()
        self.says("x" * 1024 * 1024, times=6)
        self.assertEqual(self.round()["github"]["repos"][0]["state"], "unreachable")
        self.says(answer(), sleep=30)
        started = monotonic()
        with patch("github.CALL_SECONDS", 0.6):
            self.assertEqual(self.round(1000)["github"]["repos"][0]["state"], "unreachable")
        self.assertLess(monotonic() - started, 5)

    def test_bad_facts_are_no_facts(self):
        oid = self.one_agent()
        for change in ({"number": True}, {"number": "1/../../x"}, {"number": -1}, {"title": None}, {"headRefOid": "x"},
                       {"headRefName": 3}, {"createdAt": "yesterday"}, {"commits": None}, {"reviewRequests": None}):
            with self.subTest(change):
                self.says(answer([{**pull(1, oid), **change}]))
                self.assertEqual(self.round(1000)["github"]["repos"][0]["state"], "unreachable")

    def test_a_folder_in_place_of_a_file_leaves_no_open_handle(self):
        before = len(os.listdir("/dev/fd"))
        for _ in range(20):
            self.assertIsNone(github._read_file(self.root, 100))
        self.assertEqual(len(os.listdir("/dev/fd")), before)

    def test_the_settings_file_may_be_a_link(self):
        self.on()
        link = self.root / "link"
        link.symlink_to(self.config)
        self.assertEqual(github.read_settings(link), (True, {}, False))

    def test_links_and_pipes_are_not_read(self):
        os.mkfifo(self.root / "pipe")
        (self.root / "link").symlink_to(self.gh)
        for name in ("pipe", "link", "answers", "missing"):
            self.assertIsNone(github._read_file(self.root / name, 100))


class HiddenTests(Case):
    def test_a_hidden_page_asks_nothing(self):
        self.says(answer([pull(1, self.one_agent())]))
        self.round()
        before = len(self.calls())
        self.clock.passed += 31
        for _ in range(180):
            self.clock.passed += 1
            self.hub.step()
        self.assertEqual(len(self.calls()), before)
        self.round(0)
        self.assertGreater(len(self.calls()), before)

    def test_a_hidden_page_ends_the_thread(self):
        self.says(answer([pull(1, self.one_agent())]))
        hub = self.reader(threaded=True)
        hub.view()
        thread = hub._thread
        self.clock.passed += 31
        hub._wake.set()
        thread.join(5)
        self.assertFalse(thread.is_alive())

    def test_a_hanging_gh_does_not_slow_the_snapshot(self):
        self.says(answer([pull(1, self.one_agent())]), sleep=30)
        hub = self.reader(threaded=True)
        hub.view()
        while not self.calls("api"):
            sleep(0.01)
        started = monotonic()
        for _ in range(50):
            hub.view()
        self.assertLess(monotonic() - started, 0.5)
        started = monotonic()
        hub.close()
        self.assertLess(monotonic() - started, 1.5)


class FeedTests(Case):
    """The join: /api/snapshot and /api/events carry the facts, and nothing private."""

    def setUp(self):
        super().setUp()
        oid = self.one_agent()
        self.oid = oid
        agents = self.root / "data/state/demo-1/teams/web/agents"
        agents.mkdir(parents=True)
        (agents / "alpha.json").write_text(json.dumps({"role": "alpha", "kind": "worker", "workdir": str(self.root / "shop")}))
        teamctl = self.root / "teamctl"
        teamctl.write_text("#!/bin/sh\nexit 1\n")
        teamctl.chmod(0o755)
        self.enter(patch.dict(os.environ, {"WOLFMUX_HOME": str(self.root)}))
        self.enter(patch("github._fixed_tool", return_value=str(self.gh)))
        self.feed = feed_module.Feed(str(self.root / "data"), str(teamctl))
        self.addCleanup(self.feed.close)
        self.feed._github._threaded = False
        self.feed._github._now, self.feed._github._wall = self.clock.now, self.clock.wall

    def enter(self, manager):
        manager.__enter__()
        self.addCleanup(manager.__exit__, None, None, None)

    def feed_round(self, seconds=60):
        self.clock.passed += seconds
        self.feed.snapshot()
        self.feed._github.step()
        return self.feed.snapshot()

    def test_snapshot_and_events(self):
        self.says(answer([pull(1, self.oid)]))
        shown = self.feed_round()
        self.assertEqual((shown["prs"][0]["agent"], shown["trouble"]), ("demo-1/web/alpha", []))
        cursor = self.feed.events(None)["cursor"]
        self.says(answer([pull(1, self.oid, rollup({"FAILURE": 1}), mergeable="CONFLICTING")]))
        with patch("feed.time", return_value=NOW + 180):
            shown = self.feed_round()
        self.assertEqual([item["reasons"] for item in shown["trouble"]], [["checks", "conflict"]])
        self.assertEqual([event["what"] for event in shown["recent_events"]], ["checks_failed", "conflict"])
        first = self.feed.events(cursor, limit=1)
        second = self.feed.events(first["cursor"])
        self.assertEqual([event["what"] for event in first["events"] + second["events"]], ["checks_failed", "conflict"])
        self.assertEqual(self.feed.events(second["cursor"])["events"], [])
        text = json.dumps([shown, first, second])
        for private in (str(self.root), self.oid, TOKEN, "example.invalid", "team/1"):
            self.assertNotIn(private, text)

    def test_off_leaves_the_snapshot_without_github(self):
        self.config.write_text("WOLFMUX_MAP_GITHUB=off\n")
        shown = self.feed_round()
        self.assertEqual((shown["github"]["on"], shown["prs"]), (False, []))
        self.assertEqual(self.feed.events(self.feed.events(None)["cursor"])["events"], [])
        self.assertEqual(self.calls(), [])

    def test_both_answers_carry_the_id_of_their_events(self):
        self.says(answer([pull(1, self.oid)]))
        self.feed_round()
        start = self.feed.events(None)
        self.says(answer([pull(1, self.oid, rollup({"FAILURE": 1}))]))
        with patch("feed.time", return_value=NOW + 180):
            shown = self.feed_round()
            after = self.feed.events(start["cursor"])
            self.assertEqual((len(shown["recent_events"]), len(after["events"])), (1, 1))
            first = shown["github"]["events_id"]
            self.assertEqual((start["github"], after["github"]), ({"events_id": first}, {"events_id": first}))
            self.config.write_text("WOLFMUX_MAP_GITHUB=off\n")
            for cursor in (None, start["cursor"]):
                with self.subTest(cursor=cursor):
                    off = self.feed.events(cursor)
                    self.assertEqual(off["events"], [])
                    self.assertNotEqual(off["github"]["events_id"], first)
                    self.assertEqual(off["github"], {"events_id": self.feed.snapshot()["github"]["events_id"]})

    def test_a_login_changed_during_an_answer_never_mixes_old_lines_with_the_new_id(self):
        self.says(answer([pull(1, self.oid)]))
        self.feed_round()
        cursor = self.feed.events(None)["cursor"]
        self.says(answer([pull(1, self.oid, rollup({"FAILURE": 1}))]))
        hub = self.feed._github
        for name, ask in (("view", self.feed.snapshot), ("events", lambda: self.feed.events(cursor))):
            with self.subTest(name), patch("feed.time", return_value=NOW + 180):
                self.on()
                self.says(answer([pull(1, self.oid)]))
                self.feed_round()
                self.says(answer([pull(1, self.oid, rollup({"FAILURE": 1}))]))
                before = self.feed_round()["github"]["events_id"]
                real = getattr(hub, name)

                def read(*words):
                    result = real(*words)
                    self.on(f"{SHOP}=two")  # Right after the one look at the lines.
                    return result

                with patch.object(hub, name, side_effect=read):
                    result = ask()
                lines = result["recent_events"] if name == "view" else result["events"]
                self.assertEqual((result["github"]["events_id"], bool(lines)), (before, True))

    def test_the_shared_example_has_the_real_shapes(self):
        example = json.loads((HERE / "github-snapshot.json").read_text())
        self.says(answer([pull(1, self.oid)], [merged(2, self.oid, NOW)]))
        self.feed_round()
        self.says(answer([pull(1, self.oid, rollup({"FAILURE": 1}))], [merged(2, self.oid, NOW)]))
        with patch("feed.time", return_value=NOW + 180):
            real = self.feed_round()
        keys = lambda rows: {tuple(sorted(row)) for row in rows}
        on = example["on"]
        for name in ("prs", "trouble", "recent_events"):
            self.assertEqual(keys(on[name]), keys(real[name]), name)
        self.assertEqual(keys(on["github"]["repos"]), keys(real["github"]["repos"]))
        self.assertEqual(keys([on["github"]]), keys([real["github"]]))
        self.assertEqual(keys([on["prs"][0]["checks"]]), keys([real["trouble"] and real["prs"][-1]["checks"]]))
        self.config.write_text("WOLFMUX_MAP_GITHUB=off\n")
        off = self.feed.snapshot()
        self.assertEqual({**example["off"]["github"], "events_id": off["github"]["events_id"]}, off["github"])
        self.assertEqual(example["off"]["prs"], off["prs"])
        for name in ("on", "off", "no_gh", "no_login", "bad_settings"):
            self.assertIsInstance(example[name]["github"]["events_id"], str, name)


if __name__ == "__main__":
    unittest.main()

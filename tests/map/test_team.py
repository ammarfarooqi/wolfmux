"""Founding and ending a team from the Map: the real teamctl from a copied tree, a stand-in agent, a software key."""

import contextlib
import json
import os
from pathlib import Path
import signal
import sqlite3
import subprocess
import sys
import time
import unittest

import settings_case
from settings_case import SettingsCase
from test_touch import Key
import teamact
import touch

STUB = settings_case.REPO / "tests/stub-agent"
KEEP = "already-there"
PURPOSE = "Look after the shop's \"checkout\" page"


class TeamCase(SettingsCase):
    @classmethod
    def setUpClass(cls):
        super().setUpClass()
        # In the copy only: a stand-in that stops does so at once, so the lead needs no three seconds to prove itself.
        cls.settle(3, 1)

    @classmethod
    def settle(cls, old, new):
        library = cls.tree / "config/wolfmux/lib/map-team.sh"
        text = library.read_text()
        assert text.count(f"MAP_TEAM_SETTLE={old} ") == 1
        library.write_text(text.replace(f"MAP_TEAM_SETTLE={old} ", f"MAP_TEAM_SETTLE={new} "))

    def setUp(self):
        self.socket, self.agent = f"wm-team-{os.getpid()}", STUB
        super().setUp()
        self.addCleanup(self.tmux, "kill-server")
        # Founding never starts the first server. This one has read the settings of Wolfmux, as `teamctl start` does it.
        self.tmux("-f", str(self.tree / "config/wolfmux/tmux.conf"), "new-session", "-d", "-s", KEEP, "sleep 3600")
        self.shop = self.committed(self.root)
        self.id = self.state(self.shop).name

    @staticmethod
    def committed(root):
        (root / "file.txt").write_text("one\n")
        for words in (["add", "-A"], ["-c", "user.name=t", "-c", "user.email=t@example.invalid", "commit", "-qm", "one"]):
            subprocess.run(["git", "-C", root, *words], check=True)
        return root

    def environment(self, **extra):
        return super().environment(**{"WOLFMUX_TMUX_SOCKET": self.socket, "WOLFMUX_LAUNCHER_FABLE": str(self.agent),
                                      "WOLFMUX_LAUNCHER_OPUS": str(self.agent), "WOLFMUX_LAUNCHER_GLM53": str(self.agent),
                                      "WOLFMUX_CLAUDE_PROJECTS": str(self.work / "talks"), **extra})

    def tmux(self, *words):
        # With the test's environment: a server hands the one it was started with to every pane.
        return subprocess.run(["tmux", "-L", self.socket, *words], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                              env=self.environment(), text=True, check=False).stdout

    # --- what the app does ---
    def wish(self, act, team="web", **more):
        given = {"project": self.id, "team": team, **more}
        if act == "found":
            given = {"purpose": PURPOSE, "model": "fable", **given}
        return self.teamctl("map", "team", "ask", act, given=json.dumps(given))

    def asked(self, act, team="web", **more):
        done = self.wish(act, team, **more)
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
        return json.loads(done.stdout)

    def signed(self, asked, key=None, act=None):
        return (key or self.key).sign(teamact.message(act or asked["act"], asked["data"], asked["id"],
                                                      touch.digest(asked["body"]), asked["number"], asked["ends"]))

    def answer(self, asked, signature=None, **extra):
        return self.teamctl("map", "team", "answer", asked["id"], given=(signature or self.signed(asked)) + "\n", **extra)

    def act(self, act, team="web", **more):
        asked = self.asked(act, team, **more)
        done = self.answer(asked)
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
        return asked, done

    def told(self, asked):
        return json.loads(self.teamctl("map", "team", "state", asked["id"]).stdout)

    # --- what is there ---
    def folder(self, team="web"):
        return self.state(self.shop) / "teams" / team

    def meta(self, team="web"):
        return json.loads((self.folder(team) / "meta.json").read_text())

    def agent_record(self, role="lead", team="web"):
        return json.loads((self.folder(team) / "agents" / f"{role}.json").read_text())

    def stored_texts(self):
        """Every text in the project's store, whatever its tables are called."""
        found = set()
        for file in self.state(self.shop).rglob("*.db"):
            with contextlib.closing(sqlite3.connect(f"file:{file}?mode=ro", uri=True)) as store:
                for (table,) in store.execute("SELECT name FROM sqlite_master WHERE type = 'table'").fetchall():
                    for row in store.execute(f'SELECT * FROM "{table}"'):
                        found.update(value for value in row if isinstance(value, str))
        return found

    def sessions(self):
        return [name for name in self.tmux("list-sessions", "-F", "#{session_name}").split() if name != KEEP]

    def log(self):
        return [json.loads(line) for line in (self.data / "map/touch" / teamact.LOG_FILE).read_text().splitlines() if line]

    def quiet(self):
        """The limits count what lies in the log: move it an hour and more into the past."""
        file = self.data / "map/touch" / teamact.LOG_FILE
        file.write_text("".join(json.dumps({**line, "at": line["at"] - 4000}) + "\n" for line in self.log()))

    def nothing(self, team="web"):
        self.assertFalse(self.folder(team).exists())
        self.assertEqual(self.sessions(), [])


class Steps(TeamCase):
    """A step of the act that fails, in the copy only."""

    @contextlib.contextmanager
    def changed(self, old, new):
        library = self.tree / "config/wolfmux/lib/map-team.sh"
        text = library.read_text()
        assert text.count(old) == 1, old
        library.write_text(text.replace(old, new))
        try:
            yield
        finally:
            library.write_text(text)

    def broken(self, act, *steps, by="false"):
        start = f"_map_team_{act}_do() {{\n"
        return self.changed(start, start + "".join(f"  {step}() {{ {by}; }}\n" for step in steps))

    def locked_before(self, line):
        """From this line on another living process, this one, holds the lead's record: reg_set waits and exits."""
        folder = '"$STATE_DIR/agents/.lead.lock"'
        return self.changed(line, f"  /bin/mkdir {folder} && printf '%s\\n' {os.getpid()} >{folder}/pid\n{line}")

    def assertTakenBack(self, asked, done):
        self.assertEqual(done.returncode, 1, done.stdout + done.stderr)
        self.assertIn("No team was started", done.stdout)
        self.nothing()
        self.assertEqual(self.told(asked)["state"], "failed")

    def test_a_founding_whose_step_fails_is_taken_back(self):
        for step in ("new_record", "store_msg_create", "meta_put", "agent_command", "tm_new_session", "reg_bind_pane",
                     "tm_set_session_team"):
            with self.subTest(step=step), self.broken("found", step):
                asked = self.asked("found")
                self.assertTakenBack(asked, self.answer(asked))
                self.quiet()

    def test_a_founding_whose_step_exits_is_taken_back(self):
        for step in ("new_record", "meta_put", "agent_command", "reg_bind_pane", "tm_set_session_team", "agent_process_alive"):
            with self.subTest(step=step), self.broken("found", step, by="exit 9"):
                asked = self.asked("found")
                self.assertTakenBack(asked, self.answer(asked))
                self.quiet()

    def test_a_record_that_stays_locked_takes_the_founding_back(self):
        for name, line in (("before the session", '  reg_set "$lead" handover "$MAP_TEAM_MESSAGE"\n'),
                           ("after the session", '  reg_bind_pane "$lead" "$pane"\n')):
            with self.subTest(name), self.locked_before(line):
                asked = self.asked("found")
                done = self.answer(asked)
                self.assertIn("another teamctl is writing lead's record", done.stdout)
                self.assertTakenBack(asked, done)
                self.assertNotIn(PURPOSE, self.stored_texts())
                self.quiet()

    def test_a_founding_that_cannot_be_taken_back_is_partly(self):
        with self.broken("found", "meta_put", "_map_team_unclaim", by="exit 9"):
            asked = self.asked("found")
            done = self.answer(asked)
        self.assertEqual(done.returncode, 1)
        self.assertIn("stopped halfway", done.stdout)
        self.assertEqual(self.told(asked)["state"], "partly")

    def test_a_record_that_stays_locked_after_the_stop_is_partly_and_named(self):
        self.act("found")
        self.quiet()
        asked = self.asked("end")
        with self.locked_before("  # Only the processes prove it: tmux may have lost sight of one. Every record stays until all are gone.\n"):
            done = self.answer(asked)
        self.assertEqual(done.returncode, 1, done.stdout + done.stderr)
        self.assertIn("could not be written down for: lead.", done.stdout)
        self.assertEqual(self.sessions(), [])
        self.assertEqual(self.told(asked)["state"], "partly")

    def test_an_exit_after_the_stop_is_partly(self):
        self.act("found")
        self.quiet()
        asked = self.asked("end")
        with self.broken("end", "_destroy_session_look", by="exit 9"):
            done = self.answer(asked)
        self.assertEqual(done.returncode, 1, done.stdout + done.stderr)
        self.assertIn("was not finished", done.stdout)
        self.assertEqual(self.sessions(), [])
        self.assertEqual(self.told(asked)["state"], "partly")

    def test_the_sheet_says_how_the_lead_and_the_workers_ask(self):
        for lead, workers, said in (
                ("ask", "skip", ["Its lead asks you before it runs commands.", "Its workers work without asking you first."]),
                ("skip", "ask", ["Its lead works without asking you first.", "Its workers ask you before they run commands."]),
                ("skip", "lead", ["Its lead works without asking you first.", "Its workers ask its lead, not you. Codex workers ask you."])):
            with self.subTest(lead=lead, workers=workers):
                modes = {"WOLFMUX_LEAD_PERMISSIONS": lead, "WOLFMUX_WORKER_PERMISSIONS": workers}
                done = self.teamctl("map", "team", "ask", "found", given=json.dumps(
                    {"project": self.id, "team": "web", "purpose": PURPOSE, "model": "fable"}), **modes)
                self.assertEqual(done.returncode, 0, done.stderr)
                lines = json.loads(json.loads(done.stdout)["body"])["text"].splitlines()
                self.assertEqual([line for line in lines if line.startswith(("Its lead ", "Its workers "))], said)

    def test_a_mode_changed_after_the_sheet_starts_nothing(self):
        for name in ("WOLFMUX_WORKER_PERMISSIONS", "WOLFMUX_LEAD_PERMISSIONS"):
            with self.subTest(name):
                asked = self.asked("found")
                self.assertRefused(self.answer(asked, **{name: "ask"}), "permissions have changed")
                self.nothing()

    def test_a_step_inside_the_record_that_fails_is_not_passed_over(self):
        with self.broken("found", "reg_set"):
            done = self.answer(self.asked("found"))
        self.assertEqual(done.returncode, 1, done.stdout + done.stderr)
        self.nothing()

    def test_what_may_fail_takes_nothing_back(self):
        with self.broken("found", "event_log", "lead_session_remember"):
            self.act("found")
        self.assertEqual(len(self.sessions()), 1)
        self.quiet()
        with self.broken("end", "event_log", "lead_session_remember"):
            self.act("end")
        self.assertEqual(self.sessions(), [])

    def test_a_person_at_a_pane_is_named_and_needs_a_tick(self):
        self.act("found")
        self.quiet()
        before = self.asked("end")
        library = self.tree / "config/wolfmux/lib/map-team.sh"
        text = library.read_text()
        start = "_map_team_end_values() {\n"
        self.assertEqual(text.count(start), 1)
        self.addCleanup(library.write_text, text)
        library.write_text(text.replace(start, start + "  inbox_human_pane() { true; }\n"))
        self.assertRefused(self.answer(before))
        self.assertEqual(len(self.sessions()), 1)
        without = self.asked("end")
        self.assertIn("lead", json.loads(without["body"])["text"])
        self.assertRefused(self.answer(without))
        self.assertEqual(len(self.sessions()), 1)
        self.act("end", people=["lead"])
        self.assertEqual(self.sessions(), [])

    def test_the_cto_team_is_not_ended_here(self):
        self.project("office", teams=("cto",))
        office = self.state(self.work / "office").name
        self.assertRefused(self.wish("end", team="cto", project=office), "in your terminal only", code=64)

    def test_a_name_that_cannot_be_used_after_the_folder_was_made_is_free_again(self):
        line = '  [ -z "$(reg_list)" ] || {\n    lock_release\n'
        asked = self.asked("found")
        with self.changed(line, f"  _destroy_session_look() {{ DESTROY_WHY='tmux does not answer.'; return 1; }}\n{line}"):
            self.assertRefused(self.answer(asked), "tmux does not answer.")
        self.nothing()
        self.act("found")

    def test_the_lock_of_another_teamctl_after_the_undo_stays(self):
        line = '  /bin/rmdir "$STATE_DIR" 2>/dev/null\n'
        lock = '"$STATE_DIR/.lock"'
        asked = self.asked("found")
        with self.broken("found", "meta_put"), \
                self.changed(line, f"{line}  /bin/mkdir -p {lock} && printf '%s\\n' {os.getpid()} >{lock}/pid\n"):
            self.assertEqual(self.answer(asked).returncode, 1)
        self.assertEqual((self.folder() / ".lock/pid").read_text().strip(), str(os.getpid()))

    def server_runs(self):
        return subprocess.run(["tmux", "-L", self.socket, "has-session"], stderr=subprocess.DEVNULL, check=False).returncode == 0

    def test_founding_never_starts_the_first_tmux_server(self):
        said = "Start Wolfmux in a terminal once, then try again."
        asked = self.asked("found")
        self.tmux("kill-server")
        self.assertRefused(self.wish("found"), said)
        self.assertRefused(self.answer(asked), said)
        self.assertFalse(self.server_runs())
        self.nothing()

    def test_a_tmux_server_that_ends_during_the_founding_is_not_started_again(self):
        line = '  agent_command "$lead"\n'
        asked = self.asked("found")
        with self.changed(line, f"{line}  tmx kill-server\n"):
            done = self.answer(asked)
        self.assertIn("Start Wolfmux in a terminal once", done.stdout)
        self.assertFalse(self.server_runs())
        self.assertTakenBack(asked, done)

    def test_a_process_that_outlives_the_undo_is_named_once(self):
        with self.broken("found", "meta_put"), \
                self.changed('  [ -n "$live" ] || live="$(agents_outlive', '  live="lead (process 7)"\n  [ -n "$live" ] || live="$(agents_outlive'):
            done = self.answer(self.asked("found"))
        self.assertIn("is half made: lead (process 7) still runs. Its record is kept.", done.stdout)

    def test_an_ending_that_fails_before_the_stop_stops_nothing(self):
        self.act("found")
        self.quiet()
        asked = self.asked("end")
        with self.broken("end", "meta_get", "meta_put"):
            self.assertEqual(self.answer(asked).returncode, 1)
        self.assertEqual(self.told(asked)["state"], "failed")
        self.assertEqual(len(self.sessions()), 1)


class Founding(TeamCase):
    def test_options_offer_only_what_can_be_had_and_no_path(self):
        done = self.teamctl("map", "team", "options", WOLFMUX_METERED="on")
        self.assertEqual(done.returncode, 0, done.stderr)
        said = json.loads(done.stdout)
        self.assertIn({"id": self.id, "name": "shop"}, said["projects"])
        self.assertIn("fable", [one["key"] for one in said["models"]])
        self.assertNotIn(str(self.work), done.stdout)

    def test_a_signed_founding_runs_a_lead_with_the_words_unchanged(self):
        words = "-n $(touch pwned) `id` \"two\" 'one'; rm -rf x\nsecond line \\n é"
        asked, done = self.act("found", purpose=words)
        meta, lead = self.meta(), self.agent_record()
        self.assertEqual(meta["founder"], "operator")
        self.assertEqual(meta["founded_by"], asked["id"])
        self.assertRegex(meta["team_id"], r"^[0-9A-Fa-f-]{36}$")
        self.assertEqual(lead["state"], "running")
        self.assertEqual(lead["permissions"], json.loads(asked["body"])["values"]["permissions"])
        os.kill(int(lead["pane_pid"]), 0)
        self.assertIn(words, self.stored_texts())
        self.assertEqual(list(self.work.rglob("pwned")), [])
        self.assertEqual(self.told(asked)["state"], "done")
        self.assertIn("is running", done.stdout)

    def test_no_signature_a_wrong_key_another_purpose_and_a_changed_body_do_nothing(self):
        for name, sign in (("none", lambda asked: " "), ("junk", lambda asked: "AAAA"),
                           ("key", lambda asked: self.signed(asked, Key(self.work, "other"))),
                           ("end", lambda asked: self.signed(asked, act="end")),
                           ("body", lambda asked: self.signed({**asked, "body": asked["body"].replace("web", "wob")}))):
            with self.subTest(name):
                asked = self.asked("found")
                self.assertRefused(self.answer(asked, sign(asked)))
                self.nothing()
                self.assertRefused(self.answer(asked))  # the question is gone
                self.nothing()

    def test_a_signature_works_once(self):
        asked, _ = self.act("found")
        before = self.agent_record()
        self.assertRefused(self.answer(asked))
        self.assertEqual(self.agent_record(), before)
        self.assertEqual(self.told(asked)["state"], "done")

    def test_two_presses_at_once_found_one_team(self):
        asked = self.asked("found")
        runs = [subprocess.Popen([self.tree / "bin/teamctl", "map", "team", "answer", asked["id"]], cwd=self.root, text=True,
                                 env=self.environment(), stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
                for _ in range(2)]
        for run in runs:
            run.stdin.write(self.signed(asked) + "\n")
            run.stdin.flush()
        for run in runs:
            run.communicate(timeout=120)
        self.assertEqual(sorted(run.returncode for run in runs), [0, 77])
        self.assertEqual(len(self.sessions()), 1)
        self.assertEqual(self.told(asked)["state"], "done")

    def test_names_that_are_no_names(self):
        for team in ("cto", "human", "Web", "../x", "a" * 51, "", "a b", "-x"):
            with self.subTest(team):
                self.assertNotEqual(self.wish("found", team).returncode, 0)
        self.assertEqual(self.sessions(), [])

    def test_a_taken_name_running_stopped_or_half_made(self):
        self.act("found")
        self.assertRefused(self.wish("found"), "already has a team", code=64)
        self.quiet()
        self.act("end")
        self.assertRefused(self.wish("found"), "already has a team", code=64)
        self.folder("half").mkdir(parents=True)
        self.assertRefused(self.wish("found", "half"), "already has a team", code=64)

    def test_a_name_taken_between_the_sheet_and_the_finger(self):
        asked = self.asked("found")
        self.folder().mkdir(parents=True)
        (self.folder() / "mine").write_text("keep\n")
        self.assertRefused(self.answer(asked), "by now")
        self.assertEqual([one.name for one in self.folder().iterdir()], ["mine"])
        self.assertEqual(self.sessions(), [])

    def test_models_that_cost_by_use_or_do_not_exist(self):
        for model in ("nope", "claude:some-id", "fable;id", "fable\nopus"):
            with self.subTest(model):
                self.assertNotEqual(self.wish("found", model=model, ).returncode, 0)
        offered = {one["key"] for one in json.loads(self.teamctl("map", "team", "options").stdout)["models"]}
        listed = json.loads(self.teamctl("map", "team", "options", WOLFMUX_METERED="on").stdout)["models"]
        self.assertEqual({one["key"] for one in listed}, offered)
        self.nothing()

    def test_a_purpose_is_needed_and_can_be_shown(self):
        for words in ("", "  \n ", "turn \u202e round", "bell \a", "x" * 4001):
            with self.subTest(words[:10]):
                self.assertNotEqual(self.wish("found", purpose=words).returncode, 0)

    def test_a_lead_that_stops_at_once_says_why_and_leaves_nothing(self):
        # The real wait: on a busy Mac the stand-in may need more than a second to stop.
        self.settle(1, 3)
        self.addCleanup(self.settle, 3, 1)
        self.agent = self.work / "dies"
        self.agent.write_text("#!/bin/bash\necho 'You are not logged in.'\nexit 1\n")
        self.agent.chmod(0o755)
        asked = self.asked("found")
        done = self.answer(asked)
        self.assertEqual(done.returncode, 1, done.stdout + done.stderr)
        self.assertIn("No team was started", done.stdout)
        self.nothing()
        said = self.told(asked)
        self.assertEqual(said["state"], "failed")
        self.assertIn("stopped right after its start", said["why"])
        self.assertIn("You are not logged in.", done.stdout)
        self.assertNotIn("not logged in", json.dumps(self.log()))

    def test_no_record_no_team(self):
        asked = self.asked("found")
        log = self.data / "map/touch" / teamact.LOG_FILE
        log.unlink(missing_ok=True)
        log.mkdir()
        self.assertRefused(self.answer(asked))
        self.nothing()

    def test_an_agent_is_refused(self):
        self.stand("agent")
        self.assertRefused(self.wish("found"))
        self.nothing()


class Folder(TeamCase):
    """A folder from the app's own window, only while no project is known."""

    def setUp(self):
        super().setUp()
        self.known = self.folder("x").parent.parent / "meta.json"
        self.record = self.known.read_text()
        self.known.unlink()

    def wish(self, act, team="web", folder=None, **more):
        given = {"purpose": PURPOSE, "model": "fable", "team": team, "folder": str(folder or self.shop), **more}
        return self.teamctl("map", "team", "ask", act, given=json.dumps(given))

    def refused(self, *said, **more):
        self.assertRefused(self.wish("found", **more), *said, code=64)
        self.nothing()

    def test_a_chosen_folder_is_shown_signed_and_founded(self):
        asked = self.asked("found")
        body = json.loads(asked["body"])
        place = os.stat(self.shop)
        self.assertEqual(body["root"], os.path.realpath(self.shop))
        self.assertEqual(body["values"]["folder"], {"device": place.st_dev, "inode": place.st_ino})
        self.assertIn(f"Project folder: {os.path.realpath(self.shop)}\n", body["text"])
        self.assertIn("follow the instruction files in it", body["text"])
        done = self.answer(asked)
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
        self.assertEqual(self.meta()["root"], os.path.realpath(self.shop))

    def test_a_folder_inside_a_repository_and_a_link_give_its_top_folder(self):
        (self.shop / "deep/er").mkdir(parents=True)
        link = self.work / "link"
        link.symlink_to(self.shop / "deep/er")
        for folder in (self.shop / "deep/er", link):
            self.assertEqual(json.loads(self.asked("found", folder=folder)["body"])["root"], os.path.realpath(self.shop))

    def test_folders_that_cannot_be_a_project(self):
        home = self.work / "home"
        inside = self.data / "worktrees/mine"
        empty, plain = self.work / "empty", self.work / "plain"
        hidden = self.work / "a\u202eb"
        for folder in (home, inside, empty, hidden):
            folder.mkdir(parents=True, exist_ok=True)
            subprocess.run(["git", "init", "-q", folder], check=True)
        for folder in (home, inside, hidden):
            self.committed(folder)
        plain.mkdir()
        for folder, why in ((home, "home folder"), (inside, "belongs to Wolfmux"), (empty, "no commit"), (hidden, "cannot be shown"),
                            (plain, "no git repository"), ("/", "no git repository"), ("shop", "not complete"),
                            (self.work / "gone", "cannot be read"), (self.shop / "file.txt", "not a folder")):
            with self.subTest(folder=folder):
                self.refused(why, folder=folder)

    def test_a_folder_that_others_can_change(self):
        for mode in (0o775, 0o757):
            self.shop.chmod(mode)
            self.refused("Other users")

    def test_a_git_folder_that_others_can_change(self):
        for part in (".git", ".git/hooks", ".git/config"):
            place = self.shop / part
            mode = place.stat().st_mode & 0o777
            place.chmod(mode | 0o020)
            self.refused("Other users")
            place.chmod(mode)

    @unittest.skipUnless(sys.platform == "darwin", "access lists of macOS")
    def test_an_access_list_that_lets_others_write(self):
        subprocess.run(["chmod", "+a", "everyone allow read", self.shop], check=True)
        self.asked("found")
        subprocess.run(["chmod", "+a", "everyone allow add_file,write", self.shop], check=True)
        self.refused("Other users")

    def test_a_folder_that_only_points_to_another_repository(self):
        fake = self.work / "download"
        fake.mkdir()
        (fake / ".git").write_text(f"gitdir: {self.shop}/.git\n")
        copy, own = self.work / "copy", self.data / "worktrees/shop/lead"
        for place in (copy, own):
            subprocess.run(["git", "-C", self.shop, "worktree", "add", "-q", "--detach", place], check=True)
        for folder, why in ((fake, "another project"), (copy, "another project"), (own, "belongs to Wolfmux")):
            with self.subTest(folder=folder):
                self.refused(why, folder=folder)

    def test_a_known_project_that_may_not_be_read_is_still_known(self):
        closed = self.work / "closed"
        root = closed / "in"
        root.mkdir(parents=True)
        state = self.state(root)
        state.mkdir(parents=True)
        (state / "meta.json").write_text(json.dumps({"root": str(root)}))
        closed.chmod(0)
        self.addCleanup(closed.chmod, 0o700)
        self.refused("knows a project")

    def test_not_while_a_project_is_known_or_the_list_cannot_be_read(self):
        self.known.write_text(self.record)
        self.refused("knows a project")
        self.known.write_text("{")
        self.refused("cannot be read")

    def test_a_project_and_a_folder_together_are_refused(self):
        self.refused("cannot be read", project=self.id)

    def test_ending_takes_no_folder(self):
        self.assertRefused(self.wish("end"), code=64)

    def test_a_folder_replaced_between_the_sheet_and_the_finger(self):
        asked = self.asked("found")
        self.shop.rename(self.work / "old")
        subprocess.run(["cp", "-R", self.work / "old", self.shop], check=True)
        self.assertRefused(self.answer(asked), "not the one that was shown")
        self.nothing()

    def test_a_link_in_its_place(self):
        asked = self.asked("found")
        self.shop.rename(self.work / "old")
        self.shop.symlink_to(self.work / "old")
        self.assertRefused(self.answer(asked))
        self.nothing()

    def test_a_project_that_appears_in_between(self):
        asked = self.asked("found")
        self.project("other")
        self.assertRefused(self.answer(asked), "knows a project by now")
        self.nothing()


class Ending(TeamCase):
    def setUp(self):
        super().setUp()
        self.act("found")
        self.quiet()

    def test_ending_stops_the_agents_and_keeps_the_team_and_its_id(self):
        before, meta = self.agent_record(), self.meta()
        asked, done = self.act("end")
        self.assertIn("This stops 1 agent", json.loads(asked["body"])["text"])
        self.assertIn("1 agent stopped", done.stdout)
        with self.assertRaises(ProcessLookupError):
            os.kill(int(before["pane_pid"]), 0)
        after = self.agent_record()
        self.assertEqual((after["state"], after["pane_id"], after["pane_pid"]), ("stopped", "", ""))
        for name in ("created_at", "session_id", "model", "spawned_by"):
            self.assertEqual(after[name], before[name])
        self.assertEqual(self.meta()["team_id"], meta["team_id"])
        self.assertEqual(self.sessions(), [])
        self.assertEqual(self.told(asked)["state"], "done")
        self.assertRefused(self.wish("end"), "No agent", code=64)

    def worker(self, role="fe"):
        done = self.teamctl("spawn", role, "glm53", "--team", "web", "--no-kickoff", root=self.shop)
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
        return Path(self.agent_record(role)["workdir"])

    def test_every_file_and_branch_of_a_worker_stays(self):
        tree = self.worker()
        (tree / "draft.txt").write_text("draft\n")
        (tree / "file.txt").write_text("changed\n")
        refs = subprocess.run(["git", "-C", self.shop, "for-each-ref"], stdout=subprocess.PIPE, check=True).stdout
        asked, done = self.act("end")
        self.assertIn("2 agents stopped", done.stdout)
        self.assertEqual((tree / "draft.txt").read_text() + (tree / "file.txt").read_text(), "draft\nchanged\n")
        self.assertEqual(subprocess.run(["git", "-C", self.shop, "for-each-ref"], stdout=subprocess.PIPE, check=True).stdout, refs)
        self.assertEqual(self.agent_record("fe")["state"], "stopped")

    def test_an_agent_that_came_after_the_sheet(self):
        asked = self.asked("end")
        self.worker()
        self.assertRefused(self.answer(asked), "has changed")
        self.assertEqual(len(self.sessions()), 1)
        os.kill(int(self.agent_record()["pane_pid"]), 0)

    def test_a_process_that_outlives_its_pane_is_named_and_keeps_its_record(self):
        deaf = subprocess.Popen(["/bin/bash", "-c", "trap '' HUP TERM; while :; do sleep 1; done"], start_new_session=True)
        self.addCleanup(deaf.wait)
        self.addCleanup(deaf.send_signal, signal.SIGKILL)
        time.sleep(0.3)
        started = subprocess.run(["ps", "-o", "lstart=", "-p", str(deaf.pid)], env={"LC_ALL": "C", "TZ": "UTC", "PATH": os.environ["PATH"]},
                                 stdout=subprocess.PIPE, text=True, check=True).stdout.split()
        file = self.folder() / "agents/lead.json"
        file.write_text(json.dumps({**self.agent_record(), "left_behind": f"{deaf.pid} {' '.join(started)}"}))
        asked = self.asked("end")
        done = self.answer(asked)
        self.assertEqual(done.returncode, 1, done.stdout + done.stderr)
        self.assertIn("Still running: ", done.stdout)
        self.assertIn(str(deaf.pid), done.stdout)
        self.assertEqual(self.told(asked)["state"], "partly")
        self.assertNotEqual(self.agent_record()["state"], "stopped")

    def test_the_cto_team_and_a_team_that_is_not_there(self):
        self.assertRefused(self.wish("end", "cto"), code=64)
        self.assertRefused(self.wish("end", "nobody"), code=64)

    def test_a_used_signature_ends_nothing_twice(self):
        asked, _ = self.act("end")
        self.assertRefused(self.answer(asked))


class Limits(TeamCase):
    def test_a_second_founding_waits_and_the_name_stays_free(self):
        self.act("found")
        asked = self.asked("found", "api")
        self.assertRefused(self.answer(asked), "was not accepted")
        self.assertFalse(self.folder("api").exists())

    def test_a_teamctl_that_was_killed_is_not_known_and_the_next_sheet_says_so(self):
        asked, _ = self.act("found")
        lines = self.log()
        file = self.data / "map/touch" / teamact.LOG_FILE
        file.write_text("".join(json.dumps({**line, "at": line["at"] - 4000}) + "\n" for line in lines if line["state"] == "begun"))
        self.assertEqual(self.told(asked)["state"], "unknown")
        self.assertIn("is not known", json.loads(self.asked("end")["body"])["text"])


if __name__ == "__main__":
    unittest.main(verbosity=2)

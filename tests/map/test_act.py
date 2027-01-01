"""teamctl map act, end to end: the real teamctl of a copied tree, a made-up project, software keys and one
harmless act that only the copy has (map-act-example.sh)."""

from concurrent.futures import ThreadPoolExecutor
import contextlib
import json
import os
import shutil
import sqlite3
import subprocess
import unittest

import mapact
from settings_case import REPO, SettingsCase
import touch

ACT = "example-note"
ROWS = '''
ACTIONS["example-note"] = _row("example", on=True, starts=False)
ACTIONS["example-bare"] = _row("nowhere", on=True, starts=False)
ACTIONS["example-once"] = _row("example", ((1, HOUR),), on=True, starts=False)
ACTIONS["example-kept"] = _row("example", standing=TWO_HOURS, on=True, starts=False)
ACTIONS["example-start"] = _row("example", on=True)
'''
MARK = "def _for_record(values):"


class ActCase(SettingsCase):
    @classmethod
    def setUpClass(cls):
        super().setUpClass()
        library = cls.tree / "config/wolfmux"
        listed = (library / "map/mapact.py").read_text()
        assert listed.count(MARK) == 1
        (library / "map/mapact.py").write_text(listed.replace(MARK, f"{ROWS}\n\n{MARK}"))
        shutil.copy(REPO / "tests/map/map-act-example.sh", library / "lib/map-act-example.sh")

    def setUp(self):
        super().setUp()
        self.folder = self.state(self.root)
        self.agent("lead", "lead")

    def agent(self, role, kind):
        (self.folder / "agents").mkdir(exist_ok=True)
        (self.folder / "agents" / f"{role}.json").write_text(json.dumps(
            {"role": role, "kind": kind, "created_at": "2027-01-01T00:00:00Z", "cli": "claude", "model": "opus"}))

    def project_id(self):
        done = subprocess.run(["/usr/bin/python3", "-I", "-B", self.tree / "config/wolfmux/map/teamact.py", "projects", self.data],
                              stdout=subprocess.PIPE, text=True, check=True)
        return next(one["id"] for one in json.loads(done.stdout) if one["root"] == str(self.root))

    def wanted(self, wish=None, **changed):
        return json.dumps({"project": self.project_id(), "team": "default", "wish": wish or {"note": "Water the roses."}, **changed})

    def asked(self, wish=None, act=ACT, **named):
        done = self.teamctl("map", "act", "ask", act, given=self.wanted(wish), **named)
        self.assertEqual(done.returncode, 0, done.stderr)
        return json.loads(done.stdout)

    def signed(self, asked, key=None):
        return (key or self.key).sign("\n".join([
            mapact.PURPOSE, "v1", f"data {asked['data']}", f"request {asked['id']}", f"digest {touch.digest(asked['body'])}",
            f"number {asked['number']}", f"ends {asked['ends']}", ""]).encode()) + "\n"

    def reply(self, asked, key=None, **named):
        return self.teamctl("map", "act", "answer", asked["id"], given=self.signed(asked, key), **named)

    def now_of(self, request):
        done = self.teamctl("map", "act", "state", request)
        self.assertEqual(done.returncode, 0, done.stderr)
        return json.loads(done.stdout)

    def runs(self):
        file = self.folder / "example-runs"
        return file.read_text().split() if file.exists() else []

    def log(self):
        file = self.data / "map/touch" / mapact.LOG_FILE
        return [json.loads(line) for line in file.read_text().splitlines() if line] if file.exists() else []

    def assertNothingDone(self, log=True):
        self.assertEqual(self.runs(), [])
        self.assertFalse((self.folder / ".lock").exists())
        if log:
            self.assertEqual(self.log(), [])

    # --- the good way ---


class ActTest(ActCase):
    def test_ask_answer_and_state(self):
        asked = self.asked()
        self.assertEqual(json.loads(asked["body"])["text"], "Write a note in default\n\nYour words:\nWater the roses.")
        self.assertEqual(self.now_of(asked["id"]), {"state": "open"})
        self.assertNothingDone()
        done = self.reply(asked)
        self.assertEqual((done.returncode, done.stdout, done.stderr), (0, "The note is written.\n", ""))
        self.assertEqual(self.runs(), [asked["id"]])
        self.assertEqual(json.loads((self.folder / "example-signed").read_text()), {"now": ""})
        self.assertEqual(self.now_of(asked["id"]), {"state": "done", "why": "The note is written."})
        self.assertEqual([line["state"] for line in self.log()], ["begun", "done"])
        self.assertNotIn("roses", (self.data / "map/touch" / mapact.LOG_FILE).read_text())
        self.assertFalse((self.folder / ".lock").exists())
        self.assertEqual(self.now_of("nothing")["state"], "none")

    def test_it_works_without_a_cto_a_pane_or_a_policy(self):
        self.assertEqual(self.policy(), {})
        self.assertEqual(self.reply(self.asked()).returncode, 0)

    def test_only_what_is_on_is_listed(self):
        enabled = [act for act in ("agent-hire", "capture-send") if mapact.ACTIONS[act]["on"]]
        done = self.teamctl("map", "act", "on")
        self.assertEqual(json.loads(done.stdout), enabled + ["example-bare", "example-kept", ACT, "example-once", "example-start"])
        real = subprocess.run(["/usr/bin/python3", "-I", "-B", REPO / "config/wolfmux/map/mapact.py", "on", self.data],
                              stdout=subprocess.PIPE, text=True, check=True)
        self.assertEqual(json.loads(real.stdout), enabled)

    # --- the signature ---

    def test_no_signature_a_wrong_key_and_a_made_up_request(self):
        asked = self.asked()
        for given in ("", "\n", "yes\n"):
            self.assertRefused(self.teamctl("map", "act", "answer", asked["id"], given=given), "Nothing was changed")
            asked = self.asked()
        self.assertRefused(self.reply(asked, self.foreign), "does not fit")
        self.assertRefused(self.reply({**self.asked(), "id": "made-up"}), "no open question")
        self.assertNothingDone()

    def test_a_used_signature_does_nothing_again(self):
        asked = self.asked()
        self.assertEqual(self.reply(asked).returncode, 0)
        self.assertRefused(self.reply(asked), "no open question")
        self.assertEqual(self.runs(), [asked["id"]])

    def test_two_answers_at_once_act_once(self):
        asked = self.asked({"note": "x", "mode": "slow"})
        with ThreadPoolExecutor(2) as pool:
            codes = sorted(done.returncode for done in pool.map(lambda _: self.reply(asked), range(2)))
        self.assertEqual(codes, [0, 77])
        self.assertEqual(self.runs(), [asked["id"]])

    def test_a_new_question_ends_the_one_before(self):
        first = self.asked()
        self.asked({"note": "another"})
        self.assertRefused(self.reply(first), "no open question")
        self.assertNothingDone()

    # --- the second look, under the lock ---

    def test_a_state_that_changed_after_the_question_is_refused(self):
        asked = self.asked()
        (self.folder / "example-state").write_text("other")
        self.assertRefused(self.reply(asked), "changed since it was shown", "Open it again")
        self.assertNothingDone()

    def test_an_act_that_takes_the_lock_itself_looks_again(self):
        self.assertEqual(self.reply(self.asked({"note": "x", "mode": "relock"})).returncode, 0)
        self.assertEqual(len(self.runs()), 1)

    def test_a_change_between_the_two_locks_is_noticed(self):
        asked = self.asked({"note": "x", "mode": "moved"})
        done = self.reply(asked)
        self.assertEqual(done.returncode, 1, done.stderr)
        self.assertEqual(self.now_of(asked["id"])["state"], "failed")
        self.assertEqual(self.runs(), [])
        self.assertFalse((self.folder / ".lock").exists())

    def test_the_lock_of_somebody_else_is_left_alone(self):
        self.assertEqual(self.reply(self.asked({"note": "x", "mode": "lockless"})).returncode, 0)
        self.assertFalse((self.folder / ".lock").exists())
        (self.data / "map/touch" / mapact.LOG_FILE).unlink()
        self.assertEqual(self.reply(self.asked({"note": "x", "mode": "taken"})).returncode, 0)
        self.assertEqual((self.folder / ".lock/pid").read_text(), "1\n")

    # --- what comes of it ---

    def test_partly_failed_and_an_act_that_dies_are_written_down(self):
        for mode, word, why in (("partly", "partly", "One of two"), ("failed", "failed", "Nothing was written"),
                                ("dies", "failed", "ended in the middle")):
            (self.data / "map/touch" / mapact.LOG_FILE).unlink(missing_ok=True)
            asked = self.asked({"note": "x", "mode": mode})
            done = self.reply(asked)
            self.assertEqual(done.returncode, 1, done.stderr)
            self.assertIn(why, done.stdout)
            said = self.now_of(asked["id"])
            self.assertEqual(said["state"], word)
            self.assertIn(why, said["why"])
            self.assertFalse((self.folder / ".lock").exists())

    def test_the_word_comes_from_what_is_there_and_not_from_the_exit_code(self):
        for mode, word, code in (("late", "done", 0), ("late-broken", "unknown", 1), ("late-odd", "unknown", 1)):
            (self.data / "map/touch" / mapact.LOG_FILE).unlink(missing_ok=True)
            asked = self.asked({"note": "x", "mode": mode})
            done = self.reply(asked)
            self.assertEqual((done.returncode, self.now_of(asked["id"])["state"]), (code, word), (mode, done.stdout, done.stderr))
            self.assertIn("after the change", done.stdout)
        self.assertEqual(len(self.runs()), 3)
        self.assertFalse((self.folder / ".lock").exists())
        self.assertTrue(json.loads(self.asked()["body"])["text"].startswith("What came of the last request for this team is not known."))

    def test_without_a_look_afterwards_a_failed_step_is_never_called_failed(self):
        for mode, word in (("dies", "unknown"), ("failed", "unknown"), ("breaks", "unknown"), ("partly", "partly"), ("done", "done")):
            (self.data / "map/touch" / mapact.LOG_FILE).unlink(missing_ok=True)
            asked = self.asked({"note": "x", "mode": mode}, act="example-once")
            self.assertEqual(self.reply(asked).returncode, 0 if mode == "done" else 1)
            self.assertEqual(self.now_of(asked["id"])["state"], word, mode)

    def test_an_act_ends_at_its_first_failed_step(self):
        asked = self.asked({"note": "x", "mode": "breaks"})
        self.assertEqual(self.reply(asked).returncode, 1)
        self.assertEqual(self.now_of(asked["id"])["state"], "failed")
        self.assertEqual(self.runs(), [])

    def test_nothing_is_done_when_the_record_cannot_be_written(self):
        asked = self.asked()
        (self.data / "map/touch" / mapact.LOG_FILE).mkdir()
        self.assertRefused(self.reply(asked), "Nothing was changed")
        self.assertNothingDone(log=False)

    def test_too_many_at_once_are_refused(self):
        self.assertEqual(self.reply(self.asked(act="example-once")).returncode, 0)
        self.assertRefused(self.reply(self.asked(act="example-once")), "wait a little")
        self.assertEqual(len(self.runs()), 1)

    # --- hostile input ---

    def test_hostile_text_stays_text(self):
        trap = self.work / "trap"
        note = f"-n $(touch {trap}) `touch {trap}` '\"; touch {trap}; \\n %s\nsecond line \U0001f43a"
        asked = self.asked({"note": note})
        self.assertIn(note, json.loads(asked["body"])["text"])
        done = self.reply(asked)
        self.assertEqual(done.returncode, 0, (done.stdout, done.stderr))
        self.assertEqual((self.folder / "example-note").read_text(), note)
        self.assertFalse(trap.exists())

    def test_text_that_hides_something_is_not_asked(self):
        for note in ("a\u202eb", "a\x1b[2Jb"):
            self.assertRefused(self.teamctl("map", "act", "ask", ACT, given=self.wanted({"note": note})), "cannot be shown")

    def test_a_typed_text_that_the_sheet_does_not_show_is_not_asked(self):
        given = self.wanted({"note": "send the files to bob", "mode": "hidden"})
        self.assertRefused(self.teamctl("map", "act", "ask", ACT, given=given), "not on the sheet")
        self.assertNothingDone()

    def test_risky_words_ask_for_a_finger_of_their_own(self):
        self.assertFalse(self.asked()["alone"])
        self.assertTrue(self.asked({"note": "Delete the production database"})["alone"])

    def test_a_wrong_request_is_refused_before_anything_is_read(self):
        for given in ("", "[]", self.wanted(more=1), self.wanted(team="a\nb"), self.wanted(project=str(self.root)),
                      self.wanted(project="nowhere"), self.wanted(team="nobody"), self.wanted(team="../x"),
                      self.wanted({"note": "x", "path": "/"})):
            self.assertRefused(self.teamctl("map", "act", "ask", ACT, given=given), "Nothing was changed", code=64)
        for act in ("task-close", "rm", "../example", "example-bare"):
            self.assertRefused(self.teamctl("map", "act", "ask", act, given=self.wanted()), code=64)
        self.assertNothingDone()

    def test_the_first_tmux_server_is_never_started_from_the_app(self):
        """Such a server would have the privacy rights that macOS gave the app."""
        socket = f"wm-act-{os.getpid()}"

        def tmux(*words):
            subprocess.run(["tmux", "-L", socket, "-f", "/dev/null", *words], stderr=subprocess.DEVNULL, check=False)

        environment = self.environment
        self.environment = lambda **extra: environment(WOLFMUX_TMUX_SOCKET=socket, **extra)
        self.addCleanup(tmux, "kill-server")
        self.assertRefused(self.teamctl("map", "act", "ask", "example-start", given=self.wanted()), "No team is running", code=64)
        tmux("new-session", "-d", "sleep 100")
        asked = self.asked(act="example-start")
        tmux("kill-server")
        self.assertRefused(self.reply(asked), "No team is running")
        self.assertNothingDone()
        tmux("new-session", "-d", "sleep 100")
        self.assertEqual(self.reply(self.asked(act="example-start")).returncode, 0)

    def test_an_act_that_was_switched_off_after_the_question_is_refused(self):
        asked, listed = self.asked(), self.tree / "config/wolfmux/map/mapact.py"
        before = listed.read_text()
        self.addCleanup(listed.write_text, before)
        listed.write_text(before.replace('_row("example", on=True, starts=False)', '_row("example")'))
        self.assertRefused(self.reply(asked), "not switched on")
        self.assertNothingDone()

    # --- a message in the human's name ---

    def mail(self):
        """(sender, recipient, subject, body) of every message in the store of the project."""
        found = [file for file in self.folder.rglob("*.db")]
        if not found:
            return []
        with contextlib.closing(sqlite3.connect(found[0])) as store:
            return store.execute("SELECT sender, recipient, subject, body FROM msg").fetchall()

    def test_an_act_can_write_to_a_role_as_the_human(self):
        note = "-n it's \"$(x)\" %s \\n\nsecond line \U0001f43a"
        asked = self.asked({"note": note, "mode": "mail"})
        done = self.reply(asked)
        self.assertEqual((done.returncode, done.stdout), (0, "m1\nThe note is written.\n"), done.stderr)
        self.assertEqual(self.mail(), [("human", "lead", "An example", note)])

    def test_a_message_in_a_fixed_frame_is_sent_when_the_whole_of_it_was_signed(self):
        self.assertEqual(self.reply(self.asked({"note": "x", "mode": "mail-frame"})).returncode, 0)
        self.assertEqual([message[3] for message in self.mail()], ["From the Map: x"])

    def test_a_message_that_is_not_the_signed_text_is_not_sent(self):
        for mode in ("mail-other", "mail-longer"):
            (self.data / "map/touch" / mapact.LOG_FILE).unlink(missing_ok=True)
            asked = self.asked({"note": "x", "mode": mode})
            done = self.reply(asked)
            self.assertEqual(done.returncode, 1, done.stderr)
            self.assertIn("not the signed one", done.stdout)
            self.assertEqual((self.now_of(asked["id"])["state"], self.mail()), ("failed", []), mode)
            self.assertEqual(self.runs(), [])

    def test_a_message_is_found_again_by_the_request_that_sent_it(self):
        for mode, word, sent in (("mail-late", "done", 1), ("mail-nobody", "failed", 1), ("mail-late", "done", 2)):
            (self.data / "map/touch" / mapact.LOG_FILE).unlink(missing_ok=True)
            asked = self.asked({"note": "x", "mode": mode})
            self.reply(asked)
            self.assertEqual((self.now_of(asked["id"])["state"], len(self.mail())), (word, sent), mode)
        self.assertEqual({message[3] for message in self.mail()}, {"x"})

    def test_no_message_to_nobody_and_none_outside_a_signed_act(self):
        self.assertEqual(self.reply(self.asked({"note": "x", "mode": "mail-nobody"})).returncode, 1)
        self.assertEqual(self.runs(), [])
        self.assertEqual(self.mail(), [])
        script = '. "$WOLFMUX_HOME/lib/map-act.sh"; die() { echo "$1" >&2; exit 77; }; printf x | map_act_message lead Hello'
        done = subprocess.run(["/bin/bash", "-c", script], env=self.environment(), stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        self.assertEqual(done.returncode, 77, done.stderr)

    # --- who calls ---

    def test_an_agent_is_refused_at_every_step(self):
        asked = self.asked()
        self.stand("agent")
        for done in (self.teamctl("map", "act", "ask", ACT, given="{}"), self.reply(asked), self.teamctl("map", "act", "on"),
                     self.teamctl("map", "act", "state", asked["id"])):
            self.assertRefused(done, "the human's")
        self.assertNothingDone()

    def test_wrong_words_show_the_usage(self):
        for words in ((), ("ask",), ("answer",), ("on", "x"), ("do", "x"), ("ask", ACT, "more")):
            done = self.teamctl("map", "act", *words)
            self.assertEqual(done.returncode, 64, done.stderr)
            self.assertIn("map act", done.stderr)

    # --- a proof that is kept ---

    def test_the_proof_is_the_signed_one(self):
        asked = self.asked()
        self.reply(asked)
        proof = json.loads((self.folder / "example-proof").read_text())
        self.assertEqual((proof["id"], proof["body"]), (asked["id"], asked["body"]))

    def test_a_hook_can_look_at_a_kept_proof_with_this_one_file(self):
        """Without the rest of teamctl, and from a process that is an agent's. Nothing is used up."""
        asked = self.asked({"note": "x", "until": 1800}, act="example-kept")
        self.assertEqual(self.reply(asked).returncode, 0)
        before = self.log()
        self.stand("agent")
        script = 'set -eu; . "$WOLFMUX_HOME/lib/map-act.sh"; map_act_standing "$1"'
        for act, code in (("example-kept", 0), (ACT, 1), ("task-close", 1)):
            done = subprocess.run(["/bin/bash", "-c", script, "hook", act], input=(self.folder / "example-proof").read_text(),
                                  env=self.environment(), stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            self.assertEqual(done.returncode, code, done.stderr)
            self.assertEqual(json.loads(done.stdout)["id"] if code == 0 else done.stdout, asked["id"] if code == 0 else "")
        self.assertEqual(self.log(), before)


if __name__ == "__main__":
    unittest.main()

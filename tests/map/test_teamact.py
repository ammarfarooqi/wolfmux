"""One signature, one act on one team. Software P-256 keys stand in for the Secure Enclave."""

import json
import os
import subprocess
import unittest

import teamact
import touch
from test_touch import NOW, Key, TouchCase

ROOT = "/made/up"


def found(purpose="Check every link.", team="garden", **extra):
    return teamact.found_body(ROOT, team, {"model": "opus", "model_name": "Opus", "model_from": "the default",
                                           "permissions": "skip", "worker_permissions": "skip", "purpose": purpose, **extra})


def end(*roles, people=(), team="garden", busy=0):
    return teamact.end_body(ROOT, team, {"team_id": "x", "steward": False, "busy": busy, "people": list(people), "roles": [
        {"role": role, "pid": "7", "started": "s", "person": person} for role, person in roles]})


def delete(team="garden"):
    return {"v": 1, "act": "delete", "root": ROOT, "team": team, "values": {}, "alone": True, "text": "Delete garden"}


def bytes_of(asked, act=None):
    return teamact.message(act or asked["act"], asked["data"], asked["id"], touch.digest(asked["body"]),
                           asked["number"], asked["ends"])


class TeamActTest(TouchCase):
    def setUp(self):
        super().setUp()
        self.place.store(self.key.public)

    def proof(self, body, now=NOW):
        asked = teamact.ask(self.data, body, now)
        return touch._canonical(teamact.take(self.data, asked["id"], self.key.sign(bytes_of(asked)), now))

    def refused(self, text, call, *arguments):
        with self.assertRaisesRegex(touch.Refused, text):
            call(*arguments)

    def log(self):
        file = self.folder / teamact.LOG_FILE
        return [json.loads(line) for line in file.read_text().split("\n") if line] if file.exists() else []

    def test_a_signed_act_is_written_down_before_it_is_done(self):
        good = teamact.begin(self.data, self.proof(found()), os.getpid(), NOW)
        self.assertEqual(good["body"]["values"]["purpose"], "Check every link.")
        self.assertEqual(teamact.state(self.data, good["id"]), {"state": "running"})
        teamact.finish(self.data, good["id"], "done", "", NOW + 1)
        self.assertEqual(teamact.state(self.data, good["id"])["state"], "done")
        self.assertEqual([line["state"] for line in self.log()], ["begun", "done"])

    def test_every_purpose_fits_only_its_own_act(self):
        for body in (found(), end(("lead", False)), delete()):
            for act in teamact.PURPOSES:
                asked = teamact.ask(self.data, body, NOW)
                call = (teamact.take, self.data, asked["id"], self.key.sign(bytes_of(asked, act)), NOW)
                if act == body["act"]:
                    call[0](*call[1:])
                else:
                    self.refused("does not fit", *call)
        asked = teamact.ask(self.data, found(), NOW)
        for other in (touch.message, touch.settings_message):
            signed = other(asked["data"], asked["id"], touch.digest(asked["body"]), asked["number"], asked["ends"])
            asked = teamact.ask(self.data, found(), NOW)
            self.refused("does not fit", teamact.take, self.data, asked["id"], self.key.sign(signed), NOW)
        self.assertEqual(self.log(), [])

    def test_a_wrong_key_an_old_touch_and_a_changed_byte_are_refused(self):
        other = Key(self.temp.name, "other")
        asked = teamact.ask(self.data, found(), NOW)
        self.refused("does not fit", teamact.take, self.data, asked["id"], other.sign(bytes_of(asked)), NOW)
        self.refused("no open question", teamact.take, self.data, asked["id"], self.key.sign(bytes_of(asked)), NOW)
        asked = teamact.ask(self.data, found(), NOW)
        self.refused("too old", teamact.take, self.data, asked["id"], self.key.sign(bytes_of(asked)), NOW + 121)
        proof = json.loads(self.proof(found()))
        for name, value in (("body", proof["body"].replace("garden", "gardem")), ("number", "0" * 64), ("id", "b" * 22)):
            self.refused("does not fit", teamact.begin, self.data, json.dumps({**proof, name: value}), 1, NOW)
        self.assertEqual(self.log(), [])

    def test_a_number_works_once(self):
        proof = self.proof(end(("lead", False)))
        teamact.begin(self.data, proof, os.getpid(), NOW)
        self.refused("used before", teamact.begin, self.data, proof, os.getpid(), NOW + 60)

    def test_a_new_question_ends_the_one_before(self):
        first = teamact.ask(self.data, found(), NOW)
        second = teamact.ask(self.data, found(team="other"), NOW)
        self.refused("no open question", teamact.take, self.data, first["id"], self.key.sign(bytes_of(first)), NOW)
        teamact.take(self.data, second["id"], self.key.sign(bytes_of(second)), NOW)

    def test_limits_count_accepted_acts_only(self):
        for _ in range(9):
            teamact.ask(self.data, found(), NOW)
        for n in range(5):
            good = teamact.begin(self.data, self.proof(found(team=f"t{n}"), NOW + 31 * n), os.getpid(), NOW + 31 * n)
            teamact.finish(self.data, good["id"], "done", "", NOW + 31 * n)
            if n == 0:
                self.refused("at most 1 in 30", teamact.begin, self.data, self.proof(found(team="x"), NOW + 5), 1, NOW + 5)
        self.refused("at most 5 in 3600", teamact.begin, self.data, self.proof(found(team="x"), NOW + 200), 1, NOW + 200)
        teamact.begin(self.data, self.proof(found(team="x"), NOW + 4000), 1, NOW + 4000)

    def test_one_act_at_a_time_in_a_project(self):
        teamact.begin(self.data, self.proof(found()), os.getpid(), NOW)
        self.refused("still being done", teamact.begin, self.data, self.proof(end(("lead", False))), os.getpid(), NOW)

    def test_begun_without_an_end_or_a_process_is_not_known_and_shown_first(self):
        dead = subprocess.Popen(["/usr/bin/true"])
        dead.wait()
        good = teamact.begin(self.data, self.proof(end(("lead", False))), dead.pid, NOW)
        self.assertEqual(teamact.state(self.data, good["id"]), {"state": "unknown"})
        text = json.loads(teamact.ask(self.data, end(("lead", False)), NOW)["body"])["text"]
        self.assertTrue(text.startswith("What came of the last request for this team is not known."))
        self.assertNotIn("not known", json.loads(teamact.ask(self.data, found(team="other"), NOW)["body"])["text"])

    def test_no_record_no_act(self):
        proof = self.proof(found())
        (self.folder / teamact.LOG_FILE).mkdir()
        self.refused("nothing was done", teamact.begin, self.data, proof, os.getpid(), NOW)

    def test_a_person_in_a_pane_needs_a_tick_in_the_signed_body(self):
        asked = teamact.ask(self.data, end(("lead", True), ("web", False)), NOW)
        self.assertEqual(asked["tick"], ["lead"])
        self.assertIn("Somebody may be typing in: lead.", json.loads(asked["body"])["text"])
        self.refused("tick that first", teamact.take, self.data, asked["id"], self.key.sign(bytes_of(asked)), NOW)
        self.proof(end(("lead", True), ("web", False), people=["lead"]))

    def test_the_purpose_is_shown_whole_or_refused(self):
        hard = "-x \"q\" 'q' $(touch /tmp/x) `id`\nsecond line"
        self.assertTrue(found(hard)["text"].endswith(hard))
        for bad in ("", "  ", "a\u202eb", "a\x1bb", "a\u200bb", "a" * 4001, "a\n\n\n\nb"):
            self.refused("", found, bad)

    def test_a_risky_purpose_and_every_delete_stand_alone(self):
        self.assertFalse(found()["alone"])
        self.assertTrue(found("Deploy to production.")["alone"])
        self.refused("finger of its own", teamact.ask, self.data, {**delete(), "alone": False}, NOW)

    def test_a_risky_team_or_role_name_stands_alone(self):
        self.assertTrue(found(team="production")["alone"])
        self.assertFalse(end(("lead", False))["alone"])
        self.assertTrue(end(("lead", False), team="production")["alone"])
        self.assertTrue(end(("lead", False), ("deploy", False))["alone"])

    def test_the_record_holds_no_typed_purpose(self):
        teamact.begin(self.data, self.proof(found("Water the roses.")), os.getpid(), NOW)
        self.assertNotIn("roses", (self.folder / teamact.LOG_FILE).read_text())
        values = self.log()[0]["values"]
        self.assertEqual(values["purpose"], {"length": 16, "sha256": touch.digest("Water the roses.")})
        self.assertEqual(values["model"], "opus")

    def test_ending_says_how_many_stop(self):
        self.assertIn("This stops 2 agents: lead, web", end(("lead", False), ("web", False), busy=1)["text"])
        self.assertIn("This stops 1 agent: lead", end(("lead", False))["text"])
        self.assertIn("could not be read", end(("lead", False), busy=None)["text"])

    def test_projects_are_proven_and_unreadable_is_not_none(self):
        self.assertEqual(teamact.projects(self.data), [])
        root = self.data / "code"
        root.mkdir()
        good = self.data / "state" / f"code-{touch.digest(str(root))[:6]}"
        fake = self.data / "state" / "code-000000"
        for folder in (good, fake):
            folder.mkdir(parents=True)
            (folder / "meta.json").write_text(json.dumps({"root": str(root)}))
        self.assertEqual(teamact.projects(self.data), [{"id": good.name, "root": str(root)}])
        (fake / "meta.json").write_text("{")
        self.refused("cannot be read", teamact.projects, self.data)


if __name__ == "__main__":
    unittest.main()

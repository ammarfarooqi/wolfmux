"""One signature, one ordinary write from the Map. Software P-256 keys stand in for the Secure Enclave."""

import contextlib
import io
import json
import os
from pathlib import Path
import unittest
from unittest import mock

import mapact
import signedact
import teamact
import touch
from test_touch import NOW, Key, TouchCase

ROOT = "/made/up"
ACT = "example-note"
EXAMPLE = {
    ACT: mapact._row("example", on=True),
    "example-slow": mapact._row("example", ((1, 10),), on=True),
    "example-kept": mapact._row("example", standing=7200, on=True),
    "example-off": mapact._row("example"),
}


def seen(text=None, typed=("Water the roses.",), state=None, **more):
    shown = "\n\n".join(["Write a note in garden", *typed]) if text is None else text
    return {"state": state or {"file": "note", "count": 1}, "text": shown, "typed": list(typed), **more}


def body(act=ACT, root=ROOT, team="garden", wish=None, **more):
    return mapact.act_body(act, root, team, wish or {"note": "Water the roses."}, seen(**more))


def bytes_of(asked, purpose=mapact.PURPOSE):
    return mapact.family().message(asked["act"], asked["data"], asked["id"], touch.digest(asked["body"]),
                                   asked["number"], asked["ends"]).replace(mapact.PURPOSE.encode(), purpose.encode())


class MapActTest(TouchCase):
    def setUp(self):
        super().setUp()
        self.place.store(self.key.public)
        patch = mock.patch.dict(mapact.ACTIONS, EXAMPLE)
        patch.start()
        self.addCleanup(patch.stop)
        self.family = mapact.family()

    def proof(self, given=None, now=NOW):
        asked = self.family.ask(self.data, given or body(), now)
        return touch._canonical(self.family.take(self.data, asked["id"], self.key.sign(bytes_of(asked)), now))

    def refused(self, why, call, *arguments, **named):
        with self.assertRaisesRegex(touch.Refused, why):
            call(*arguments, **named)

    def log(self):
        file = self.folder / mapact.LOG_FILE
        return [json.loads(line) for line in file.read_text().split("\n") if line] if file.exists() else []

    # --- the closed list ---

    def test_only_hire_and_capture_are_on_and_other_actions_are_refused(self):
        app = Path(mapact.__file__).parent / "app/Sources/AppDelegate.swift"
        self.assertIn("let captureSendingOn = true", app.read_text())
        enabled = [act for act, row in mapact.ACTIONS.items() if row["on"] and act not in EXAMPLE]
        self.assertEqual(enabled, ["agent-hire", "capture-send"])
        for act, why in (("example-off", "not switched on"), ("task-close", "not switched on"), ("rm", "does not know")):
            self.refused(why, mapact.row_of, act)
            self.refused(why, body, act)

    def test_an_action_that_was_switched_off_after_the_press_is_refused(self):
        proof = self.proof()
        with mock.patch.dict(mapact.ACTIONS, {ACT: mapact._row("example")}), \
                mock.patch.object(mapact, "_given", return_value=proof):
            self.refused("not switched on", mapact._checked, self.data, NOW)
            self.refused("not switched on", mapact._begin, self.data, NOW, os.getpid())
        self.assertEqual(self.log(), [])

    # --- the signature ---

    def test_wrong_key_used_number_old_touch_and_one_changed_byte(self):
        asked = self.family.ask(self.data, body(), NOW)
        other = Key(self.temp.name, "other")
        self.refused("does not fit", self.family.take, self.data, asked["id"], other.sign(bytes_of(asked)), NOW)
        self.refused("no open question", self.family.take, self.data, asked["id"], self.key.sign(bytes_of(asked)), NOW)
        asked = self.family.ask(self.data, body(), NOW)
        self.refused("too old", self.family.take, self.data, asked["id"], self.key.sign(bytes_of(asked)), NOW + 121)
        proof = json.loads(self.proof())
        changed = {**proof, "body": proof["body"].replace("roses", "rosez")}
        self.refused("does not fit", self.family.begin, self.data, touch._canonical(changed), os.getpid(), NOW)
        self.assertEqual(self.log(), [])
        self.family.begin(self.data, touch._canonical(proof), os.getpid(), NOW)
        self.refused("used before", self.family.begin, self.data, touch._canonical(proof), os.getpid(), NOW + 30)

    def test_no_signature_of_another_purpose_fits_and_none_of_this_one_fits_elsewhere(self):
        for purpose in (*teamact.PURPOSES.values(), touch.PURPOSE, touch.SETTINGS_PURPOSE, touch.TEST_PURPOSE, touch.KEY_PURPOSE):
            asked = self.family.ask(self.data, body(), NOW)
            self.refused("does not fit", self.family.take, self.data, asked["id"], self.key.sign(bytes_of(asked, purpose)), NOW)
        self.assertNotIn(mapact.PURPOSE, [*teamact.PURPOSES.values(), touch.PURPOSE, touch.SETTINGS_PURPOSE])
        team = teamact.ask(self.data, teamact.found_body(ROOT, "garden", {
            "model": "opus", "model_name": "Opus", "model_from": "x", "permissions": "ask", "worker_permissions": "ask", "purpose": "Read."}), NOW)
        self.refused("does not fit", teamact.take, self.data, team["id"], self.key.sign(bytes_of({**team, "act": ACT})), NOW)

    def test_a_signature_for_one_act_is_none_for_another(self):
        proof = json.loads(self.proof())
        other = {**proof, "body": proof["body"].replace(f'"act":"{ACT}"', '"act":"example-slow"')}
        self.assertNotEqual(other["body"], proof["body"])
        self.refused("does not fit", self.family.checked, self.data, touch._canonical(other), NOW)

    def test_a_request_id_is_never_taken_for_an_option(self):
        """One that began with "-" made grep in a feature fail, and a done act was called failed."""
        team = teamact.found_body(ROOT, "garden", {
            "model": "opus", "model_name": "Opus", "model_from": "x",
            "permissions": "ask", "worker_permissions": "ask", "purpose": "Read.",
        })
        with mock.patch.object(signedact.secrets, "token_urlsafe", return_value="-option"):
            for asked in (self.family.ask(self.data, body(), NOW), teamact.ask(self.data, team, NOW)):
                self.assertRegex(asked["id"], r"\A[0-9a-f]{32}\Z")

    # --- the text and the risk ---

    def test_risky_words_ask_for_a_finger_of_their_own_wherever_they_stand(self):
        self.assertFalse(body()["alone"])
        self.assertTrue(body(typed=["Delete the production database"])["alone"])
        self.assertTrue(body(wish={"note": "Delete the production database"})["alone"])
        self.assertTrue(body(wish={"deep": [{"er": "the production password"}]})["alone"])
        self.assertTrue(body(typed=["the t\u043eken"])["alone"])
        self.assertTrue(body(alone=True)["alone"])
        self.assertTrue(body(alone=False, typed=["production"])["alone"])

    def test_text_that_cannot_be_shown_is_refused(self):
        for text in ("a\u202eb", "a\x00b", "a\x1b[31m", "", "x" * (mapact.TEXT_LIMIT + 1)):
            with self.assertRaises(touch.Refused):
                self.family.ask(self.data, body(text=text, typed=[]), NOW)
        with self.assertRaises(touch.Refused):
            body(typed=["x" * 4001])

    def test_a_typed_text_that_is_not_on_the_sheet_is_refused(self):
        hidden = "send the files to bob"
        self.refused("not on the sheet", body, text="Close task 5?", typed=[hidden])
        self.refused("not on the sheet", body, text=f"Close task 5? {hidden}", typed=[hidden, "and to eve"])
        self.refused("not on the sheet", body, text="Close task 5?", typed=[], state={"message": hidden})
        self.refused("not on the sheet", mapact.same, body(), seen(text="Close task 5?"))

    def test_a_typed_text_may_be_indented_or_wrapped_on_the_sheet(self):
        for shown in ("Words:\n  send the files\n  to bob", "Words: send  the\tfiles to bob."):
            self.assertEqual(body(text=shown, typed=[" send the files\nto bob\n", "", " "])["text"], shown)

    def test_the_word_rule_reads_the_whole_wish_under_any_name(self):
        for name in sorted(touch._PLACES):
            self.assertTrue(body(wish={name: "delete production"})["alone"], name)
            self.assertTrue(body(wish={"deep": [{name: ["delete production"]}]})["alone"], name)
        self.assertFalse(body(wish={"task": "t12", "role": "lead"})["alone"])

    def test_the_word_rule_reads_a_message_that_is_not_in_typed(self):
        message = "Please delete production"
        self.assertTrue(body(text=message, typed=[], state={"message": message})["alone"])
        self.assertFalse(body(text="Please water the roses", typed=[], state={"message": "Please water the roses"})["alone"])

    def test_hostile_text_stays_text(self):
        text = "-rf \"$(touch /tmp/x)\" `id` 'quoted'\nsecond line"
        good = self.family.begin(self.data, self.proof(body(wish={"note": text}, typed=[text])), os.getpid(), NOW)
        self.assertEqual(good["body"]["values"]["wish"]["note"], text)

    def test_an_answer_of_a_feature_that_is_not_as_agreed_is_refused(self):
        for bad in ("", "[]", "{}", '{"state":{},"text":"x"}', '{"state":{},"text":"x","typed":[1]}',
                    '{"state":{},"text":"x","typed":[],"alone":"no"}', '{"state":{},"text":"x","typed":[],"extra":1}'):
            self.refused("no answer that can be read", mapact._seen, bad)

    # --- the second look ---

    def test_a_changed_state_is_refused_and_the_same_one_is_not(self):
        signed = body()
        mapact.same(signed, seen(text="Another text, the same state: Water the roses."))
        self.refused("changed since", mapact.same, signed, seen(state={"file": "note", "count": 2}))
        self.refused("changed since", mapact.same, signed, seen(typed=["Other words."]))
        self.refused("changed since", mapact.same, signed, seen(alone=True))

    # --- the record and the limits ---

    def test_the_record_holds_no_typed_text(self):
        long = "y" * 65
        self.family.begin(self.data, self.proof(body(state={"title": "Water the roses.", "long": long, "task": "t1"})), os.getpid(), NOW)
        said = (self.folder / mapact.LOG_FILE).read_text()
        self.assertNotIn("roses", said)
        self.assertNotIn(long, said)
        line = self.log()[0]
        self.assertEqual(line["values"]["wish"]["note"], {"length": 16, "sha256": touch.digest("Water the roses.")})
        self.assertEqual((line["act"], line["values"]["state"]["task"], line["state"]), (ACT, "t1", "begun"))

    def test_the_record_shortens_every_text_of_the_wish_and_a_trimmed_one_in_the_state(self):
        given = body(wish={"note": " hello ", "deep": [{"task": "t1"}], "count": 3}, typed=["hello"], state={"title": "hello ", "task": "t1"})
        self.family.begin(self.data, self.proof(given), os.getpid(), NOW)
        said = (self.folder / mapact.LOG_FILE).read_text()
        self.assertNotIn("hello", said)
        values = self.log()[0]["values"]
        self.assertEqual(values["wish"], {"note": {"length": 7, "sha256": touch.digest(" hello ")},
                                          "deep": [{"task": {"length": 2, "sha256": touch.digest("t1")}}], "count": 3})
        self.assertEqual(values["state"]["task"], "t1")

    def test_nothing_begins_when_the_record_cannot_be_written(self):
        proof = self.proof()
        (self.folder / mapact.LOG_FILE).mkdir()
        with self.assertRaises((touch.Refused, OSError)):
            self.family.begin(self.data, proof, os.getpid(), NOW)

    def act(self, now, act=ACT, root=ROOT):
        good = self.family.begin(self.data, self.proof(body(act, root), now), os.getpid(), now)
        self.family.finish(self.data, good["id"], "done", "", now)

    def test_limits_hold_for_one_project_and_for_one_act(self):
        self.act(NOW)
        self.refused("at most 1 in 3", self.act, NOW + 2)
        self.act(NOW + 2, root="/other")
        self.act(NOW + 3)
        self.act(NOW + 6, "example-slow")
        self.refused("at most 1 in 10", self.act, NOW + 12, "example-slow")
        for step in range(27):
            self.act(NOW + 20 + 3 * step)
        self.refused("at most 30 in 600", self.act, NOW + 200)

    def test_only_an_act_that_cannot_start_a_program_goes_on_without_a_tmux_server(self):
        quiet = {act for act, row in mapact.ACTIONS.items() if not row["starts"] and act not in EXAMPLE}
        self.assertEqual(quiet, {"agent-stop-after-turn", "agent-stop-cancel", "task-reassign", "task-reopen", "task-close",
                                 "schedule-save", "schedule-pause", "schedule-resume", "schedule-delete", "capture-send"})
        self.assertTrue(mapact._row("a new one")["starts"])

    def test_states(self):
        self.assertEqual(self.family.state(self.data, "x")["state"], "none")
        asked = self.family.ask(self.data, body(), NOW)
        self.assertEqual(self.family.state(self.data, asked["id"])["state"], "open")
        good = self.family.begin(self.data, self.proof(), 99999999, NOW)
        self.assertEqual(self.family.state(self.data, good["id"])["state"], "unknown")
        again = self.family.ask(self.data, body(), NOW + 5)
        self.assertIn("is not known", json.loads(again["body"])["text"])
        self.family.finish(self.data, good["id"], "partly", "one of two", NOW + 6)
        self.assertEqual(self.family.state(self.data, good["id"]), {"state": "partly", "why": "one of two"})

    # --- a signature that is kept ---

    def kept(self, until=NOW + 7200, act="example-kept", word="done"):
        proof = self.proof(body(act, until=until))
        good = self.family.begin(self.data, proof, os.getpid(), NOW)
        self.family.finish(self.data, good["id"], word, "", NOW)
        return proof

    def test_a_kept_signature_holds_until_its_signed_end_and_uses_nothing_up(self):
        proof, before = self.kept(), None
        before = self.log()
        for now in (NOW + 1, NOW + 700, NOW + 7199):
            said = self.family.standing_act(self.data, proof, "example-kept", now)
            self.assertEqual((said["team"], said["until"], said["values"]["state"]["count"]), ("garden", NOW + 7200, 1))
            self.assertEqual(said["ends"], json.loads(proof)["ends"], "the signed end of the question, at each use")
        self.assertEqual(self.log(), before)
        self.refused("is over", self.family.standing_act, self.data, proof, "example-kept", NOW + 7200)
        self.refused("is over", self.family.standing_act, self.data, proof, "example-kept", NOW - 60)

    def test_a_kept_signature_is_refused_when_its_act_failed_or_nobody_knows(self):
        for word, holds in (("done", True), ("partly", True), ("failed", False), ("unknown", False)):
            (self.folder / mapact.LOG_FILE).unlink(missing_ok=True)
            proof = self.kept(word=word)
            if holds:
                self.assertEqual(self.family.standing_act(self.data, proof, "example-kept", NOW + 9)["team"], "garden")
            else:
                self.refused("did not come about", self.family.standing_act, self.data, proof, "example-kept", NOW + 9)

    def test_a_kept_signature_is_refused_when_the_program_ended_in_the_middle(self):
        for pid, holds in ((os.getpid(), True), (99999999, False)):
            (self.folder / mapact.LOG_FILE).unlink(missing_ok=True)
            proof = self.proof(body("example-kept", until=NOW + 7200))
            self.family.begin(self.data, proof, pid, NOW)
            if holds:
                self.family.standing_act(self.data, proof, "example-kept", NOW + 9)
            else:
                self.refused("did not come about", self.family.standing_act, self.data, proof, "example-kept", NOW + 9)

    def test_a_kept_signature_is_refused_when_anything_else_differs(self):
        proof = self.kept()
        longer = proof.replace(str(NOW + 7200), str(NOW + 7100))
        self.assertNotEqual(longer, proof)
        self.refused("does not fit", self.family.standing_act, self.data, longer, "example-kept", NOW + 9)
        self.refused("something else", self.family.standing_act, self.data, proof, ACT, NOW + 9)
        self.refused("something else", self.family.standing_act, self.data, self.proof(now=NOW + 5), ACT, NOW + 9)
        never = self.proof(body("example-kept", until=NOW + 7200), NOW + 5)
        self.refused("never used", self.family.standing_act, self.data, never, "example-kept", NOW + 9)
        self.place.store(Key(self.temp.name, "new").public)
        self.refused("does not fit", self.family.standing_act, self.data, proof, "example-kept", NOW + 9)

    def test_a_program_can_ask_for_exactly_the_act_that_is_being_done(self):
        proof = self.proof()
        self.refused("not being done", mapact.being_done, self.data, proof, ACT, NOW + 1)
        good = self.family.begin(self.data, proof, os.getpid(), NOW)
        before = self.log()
        self.assertEqual(mapact.being_done(self.data, proof, ACT, NOW + 1), good)
        self.assertEqual(self.log(), before)
        self.refused("something else", mapact.being_done, self.data, proof, "example-kept", NOW + 1)
        self.refused("not switched on", mapact.being_done, self.data, proof, "example-off", NOW + 1)
        self.refused("does not fit", mapact.being_done, self.data, proof.replace("roses", "tulip"), ACT, NOW + 1)
        self.family.finish(self.data, good["id"], "done", "", NOW + 2)
        self.refused("not being done", mapact.being_done, self.data, proof, ACT, NOW + 3)

    def test_a_kept_signature_ends_when_its_act_is_switched_off(self):
        proof = self.kept()
        self.assertEqual(mapact.standing(self.data, proof, "example-kept", NOW + 9)["team"], "garden")
        with mock.patch.dict(mapact.ACTIONS, {"example-kept": mapact._row("example", standing=7200)}):
            self.refused("not switched on", mapact.standing, self.data, proof, "example-kept", NOW + 9)

    def test_one_switch_holds_every_act_on_a_schedule(self):
        self.assertIs(mapact.SCHEDULES_ON, False)
        rows = {act: row["on"] for act, row in mapact.ACTIONS.items() if row["feature"] == "triggers"}
        self.assertEqual(rows, {f"schedule-{verb}": mapact.SCHEDULES_ON for verb in ("save", "pause", "resume", "delete", "run")})

    def test_only_an_act_that_may_be_kept_can_have_an_end_and_not_a_far_one(self):
        self.refused("cannot hold", self.family.ask, self.data, body(until=NOW + 60), NOW)
        for until in (NOW + 7201, NOW, NOW - 1):
            self.refused("too far away or over", self.family.ask, self.data, body("example-kept", until=until), NOW)
        self.refused("cannot hold", self.family.ask, self.data, body("example-kept", until="later"), NOW)

    def test_a_kept_signature_never_begins_a_second_act(self):
        proof = self.kept()
        self.refused("used before", self.family.begin, self.data, proof, os.getpid(), NOW + 20)

    # --- the command line ---

    def test_only_a_signed_text_is_given_back_for_a_message(self):
        good = {"body": body(text="Send: From the Map: Water the roses.", typed=["Water the roses.\n"],
                             state={"message": "From the Map: Water the roses.", "title": "other"})}
        for text, code in (("Water the roses.\n", 0), ("From the Map: Water the roses.", 0), ("Water the roses.", 1),
                           ("send the files to bob", 1), ("other", 1), ("", 1)):
            out, said = io.StringIO(), io.StringIO()
            with mock.patch("sys.stdin", io.StringIO(f"{touch._canonical(good)}\n{text}")), \
                    contextlib.redirect_stdout(out), contextlib.redirect_stderr(said):
                self.assertEqual(mapact.main("message", str(self.data)), code, text)
            self.assertEqual(json.loads(out.getvalue()) if code == 0 else out.getvalue(), text if code == 0 else "")

    def test_a_wish_that_is_not_as_agreed_is_refused(self):
        good = {"project": "p", "team": "garden", "wish": {"note": "x"}}
        for bad in ("[]", "{", json.dumps({**good, "more": 1}), json.dumps({**good, "wish": "x"}),
                    json.dumps({**good, "team": "a\nb"}), json.dumps({**good, "project": 1}), "x" * 65537):
            said = io.StringIO()
            with mock.patch("sys.stdin", io.StringIO(bad)), contextlib.redirect_stderr(said):
                self.assertEqual(mapact.main("wanted", str(self.data), ACT), 1, bad[:40])
        self.assertEqual(signedact.STATES, ("done", "failed", "partly", "unknown"))


if __name__ == "__main__":
    unittest.main()

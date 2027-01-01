"""One touch changes one protected setting, and only the one that was signed."""

import json
import os
import shutil
import subprocess
import threading
import time
import unittest
from unittest import mock

from key_place import KeyPlace
from settings_case import REPO, SettingsCase
import touch

SKIP = "lead-permissions"
MEMORY = "team-memory"
VALUES = {  # one possible value of every setting that one touch can change, but the layout
    "mail-front": "off", "lead-permissions": "skip", "worker-permissions": "ask", "browser-writes": "allow",
    "worker-spawn": "on", "worker-isolation": "off", "worker-context": "lean", "lead-context": "trim",
    "context-exclude": "**/rules/zh/**", "lead-teams": "off", "disk-guard": "warn", "disk-min-gb": "3",
    "link-node-modules": "on", "auto-prune": "on", "auto-reclaim": "on", "branch-template": "x/{team}/{role}-{ts}",
    "human-pane-typing": "idle", "lead-wake": "on", "orphan-steward": "off", "lead-model": "sonnet",
    "restore-on-limit": "report", "output-offload": "off", "worker-rotation": "ask", "lead-rotation": "off",
    "context-budget": "90000", "reader-model": "haiku", "model-routing": "code=sol,sonnet", "model-guard": "warn",
    "task-contract": "warn", "review-gate": "on", "task-context": "fresh", "clocks": "on", "autonomy": "proceed",
    "stop-gate": "workers", "memory-tidy": "daily", "check-path": "/usr/bin",
}


class Accept(SettingsCase):
    def test_a_team_setting(self):
        asked = self.ask("team", SKIP, "skip")
        done = self.answer(asked)
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(self.meta()["policy_lead_permissions"], "skip")
        [line] = self.record()
        self.assertEqual([line[name] for name in ("op", "scope", "root", "team", "name", "old", "new")],
                         ["set", "team", str(self.root), "default", SKIP, None, "skip"])
        code = touch.short_code(self.message(asked))
        self.assertIn(code, done.stdout)
        self.assertEqual(line["code"], code)
        events = (self.state(self.root) / "events.jsonl").read_text()
        self.assertIn(f"{SKIP}=skip via touch {code}", events)

    def test_a_project_setting_that_only_the_human_may_change(self):
        for name, value in (("human-pane-typing", "idle"), ("autonomy", "proceed"), ("model-routing", "code=sol,sonnet")):
            with self.subTest(name):
                scope = "project" if name in ("autonomy", "model-routing") else "team"
                asked = self.teamctl("setting", "touch", "ask", scope, name, value)
                if asked.returncode and "belongs to" in asked.stderr:
                    scope = "project" if scope == "team" else "team"
                    asked = self.teamctl("setting", "touch", "ask", scope, name, value)
                self.assertEqual(asked.returncode, 0, asked.stderr)
                done = self.answer(json.loads(asked.stdout))
                self.assertEqual(done.returncode, 0, done.stderr)
                held = self.policy() if scope == "project" else self.meta()
                self.assertEqual(held["policy_" + name.replace("-", "_")], value)

    def test_the_sheet_says_what_for_whom_and_what_it_loosens(self):
        body = json.loads(self.ask("team", SKIP, "skip")["body"])
        for part in (SKIP, "For: team default of " + str(self.root), "Before: not set (what counts now:", "After: skip",
                     "without asking you"):
            self.assertIn(part, body["text"])

    def test_the_window_gets_from_to_for_whom_what_it_loosens_and_the_command(self):
        body = json.loads(self.ask("team", SKIP, "skip")["body"])
        self.assertTrue(body["from"].startswith("not set (what counts now: "))
        self.assertEqual({name: body[name] for name in touch.SHOWN[1:]}, {
            "to": "skip", "for": f"team default of {self.root}", "loosens": "The lead runs every command without asking you.",
            "command": f"cd {self.root} && teamctl policy {SKIP} skip --team default"})
        strict = json.loads(self.ask("team", SKIP, "ask")["body"])
        self.assertEqual(strict["loosens"], "Nothing: this is the stricter side of the setting.")
        owner = json.loads(self.ask("owner", "WOLFMUX_CONTEXT_EXCLUDE", "**/rules/zh/**")["body"])
        self.assertEqual(owner["command"], "teamctl config set WOLFMUX_CONTEXT_EXCLUDE '**/rules/zh/**'")

    def test_before_a_key_is_set_up_the_window_gets_the_change_but_nothing_to_sign(self):
        with_key = self.ask("team", SKIP, "skip")
        shutil.rmtree(self.data / "map/touch")
        self.place.file.unlink()
        asked = self.ask("team", SKIP, "skip")
        self.assertEqual(set(asked), set(with_key))
        self.assertEqual([asked[name] for name in ("id", "number", "ends", "key")], ["", "", 0, ""])
        self.assertEqual(asked["body"], with_key["body"])
        self.assertFalse((self.data / "map/touch").exists())
        self.assertRefused(self.answer(asked), "not accepted")
        self.assertEqual(self.meta().get("policy_lead_permissions"), None)

    def test_a_key_file_that_cannot_be_read_is_not_no_key(self):
        self.place.file.write_text("{")
        self.assertNotEqual(self.teamctl("setting", "touch", "ask", "team", SKIP, "skip").returncode, 0)

    def test_a_value_is_one_word_of_the_command(self):
        for value in ("it's; x*.md", "$(id) `id`", "", "a b", "plain-1.2", "'"):
            script = f'. "{self.tree}/config/wolfmux/lib/settings-proof.sh"; eval "printf %s $(_settings_word "$1")"'
            done = subprocess.run(["/bin/bash", "-c", script, "word", value], capture_output=True, text=True)
            with self.subTest(value):
                self.assertEqual((done.stdout, done.stderr), (value, ""))

    def test_a_field_of_more_than_one_line_is_not_signed(self):
        body = json.loads(self.ask("team", SKIP, "skip")["body"])
        for name in (*touch.SHOWN, "root", "name", "now"):
            for value in ("a\nb", body["text"], "a\u202eb"):
                with self.subTest(name), self.assertRaises(touch.Refused):
                    touch.ask_change(self.data, {**body, name: value}, time.time())

    def test_the_command_of_the_window_makes_the_same_change_in_the_terminal(self):
        self.stand("terminal")
        body = json.loads(self.ask("team", SKIP, "skip")["body"])
        teamctl = self.tree / "bin/teamctl"
        done = subprocess.run(["/bin/bash", "-c", body["command"].replace("teamctl ", f"{teamctl} ", 1)], env=self.environment(),
                              stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        self.assertEqual((done.returncode, self.meta()["policy_lead_permissions"]), (0, "skip"), done.stderr)

    def test_a_setting_that_the_lead_may_change_too(self):
        for name, value in (("worker-context", "full"), ("lead-context", "trim"), ("worker-rotation", "off"), ("lead-rotation", "auto"),
                            ("context-budget", "90000"), ("task-context", "fresh"), ("output-offload", "off"), ("layout", "tiled")):
            with self.subTest(name):
                asked = self.ask("team", name, value)
                self.assertRefused(self.answer(asked, self.foreign.sign(self.message(asked))), "does not fit")
                done = self.answer(self.ask("team", name, value))
                self.assertEqual(done.returncode, 0, done.stderr)
                self.assertEqual(self.meta()["layout" if name == "layout" else "policy_" + name.replace("-", "_")], value)
        body = json.loads(self.ask("team", "layout", "lead-top")["body"])
        self.assertEqual((body["from"], body["command"]), ("tiled", f"cd {self.root} && teamctl layout lead-top --team default"))
        self.assertEqual(self.teamctl("setting", "touch", "ask", "team", "layout", "round").returncode, 64)

    def test_every_setting_of_a_team_or_project_has_a_line_on_the_sheet(self):
        script = 'for m in provider-env common policy settings-table; do . "$WOLFMUX_HOME/lib/$m.sh"; done; for n in $POLICY_KEYS; do settings_row "$n" || echo "$n"; done; echo end'
        said = subprocess.run(["/bin/bash", "-c", script], env=self.environment(), stdout=subprocess.PIPE, text=True).stdout
        self.assertEqual(said, "end\n")

    def test_every_other_setting_of_a_team_or_project_is_made(self):
        script = 'for m in provider-env common policy settings-table; do . "$WOLFMUX_HOME/lib/$m.sh"; done; for n in $POLICY_KEYS; do policy_is_project_key "$n" && s=project || s=team; echo "$n $s"; done'
        said = subprocess.run(["/bin/bash", "-c", script], env=self.environment(), stdout=subprocess.PIPE, text=True).stdout
        scopes = dict(line.split() for line in said.splitlines())
        self.assertEqual(set(scopes), set(VALUES) | {"team-memory"}, "a new setting needs a value here")
        for name, value in VALUES.items():
            with self.subTest(name):
                done = self.answer(self.ask(scopes[name], name, value))
                self.assertEqual((done.returncode, done.stderr), (0, ""))
                held = self.policy() if scopes[name] == "project" else self.meta()
                self.assertEqual(held["policy_" + name.replace("-", "_")], value)
        self.assertEqual(len(self.record()), len(VALUES))

    def test_asking_changes_nothing(self):
        before = self.meta()
        self.ask("team", SKIP, "skip")
        self.assertEqual((self.meta(), self.policy(), self.record()), (before, {}, []))

    def test_the_place_comes_from_the_signed_text_not_from_the_caller(self):
        root = self.project("two", teams=("red", "blue"))
        for team in ("red", "blue"):
            with self.subTest(team):
                asked = self.ask("team", SKIP, "skip", root=root, WOLFMUX_TEAM_ARG=team)
                self.assertEqual(json.loads(asked["body"])["team"], team)
                other = "blue" if team == "red" else "red"
                before = self.meta(root, other)
                done = self.answer(asked, root=self.root, WOLFMUX_ROOT=str(self.root), WOLFMUX_TEAM_ARG=other, WOLFMUX_TEAM=other)
                self.assertEqual(done.returncode, 0, done.stderr)
                self.assertEqual(self.meta(root, team)["policy_lead_permissions"], "skip")
                self.assertEqual(self.meta(root, other), before)
                self.assertNotIn("policy_lead_permissions", self.meta())


class Planted(SettingsCase):
    def test_a_module_planted_for_perl_never_runs_where_a_setting_is_written(self):
        folder, mark = self.work / "perl", self.work / "ran"
        folder.mkdir()
        (folder / "Planted.pm").write_text(f'package Planted; open(my $f, ">", "{mark}"); 1;\n')
        planted = {"PERL5OPT": "-MPlanted", "PERL5LIB": str(folder), "PERLLIB": str(folder), "PERL5DB": "use Planted;"}
        subprocess.run(["/usr/bin/perl", "-e", "1"], env=planted, check=True)
        self.assertTrue(mark.exists(), "the plant itself works")
        mark.unlink()
        for asked in self.planted_changes():
            done = self.answer(asked, **planted)
            self.assertEqual(done.returncode, 0, done.stderr)
            self.assertFalse(mark.exists(), asked["body"])

    def planted_changes(self):
        yield self.ask("team", SKIP, "skip")
        yield self.ask("owner", "WOLFMUX_CONTEXT_EXCLUDE", "none")
        yield json.loads(self.teamctl("setting", "touch", "ask", "preset", "delivery").stdout)


class Refuse(SettingsCase):
    def setUp(self):
        super().setUp()
        self.asked = self.ask("team", SKIP, "skip")

    def unchanged(self):
        self.assertNotIn("policy_lead_permissions", self.meta())
        self.assertEqual(self.record(), [])

    def test_a_replay(self):
        signature = self.key.sign(self.message(self.asked))
        self.assertEqual(self.answer(self.asked, signature).returncode, 0)
        self.assertRefused(self.answer(self.asked, signature), "no open question")
        self.assertEqual(len(self.record()), 1)

    def test_a_replay_with_the_question_put_back(self):
        kept = self.question(self.asked).read_bytes()
        signature = self.key.sign(self.message(self.asked))
        self.assertEqual(self.answer(self.asked, signature).returncode, 0)
        meta = self.state(self.root) / "meta.json"
        value = json.loads(meta.read_text())
        meta.write_text(json.dumps({name: held for name, held in value.items() if name != "policy_lead_permissions"}))
        self.question(self.asked).write_bytes(kept)
        self.question(self.asked).chmod(0o600)
        self.assertRefused(self.answer(self.asked, signature), "used before")
        self.assertNotIn("policy_lead_permissions", self.meta())

    def test_every_signed_field_changed_after_the_touch(self):
        other = self.project("other")
        fields = {"op": "unset", "scope": "project", "root": str(other), "team": "red", "name": "worker-permissions", "old": "default",
                  "new": "plan", "now": "x", "source": "x", "text": "Something harmless",
                  "from": "x", "to": "x", "for": "x", "loosens": "x", "command": "x"}
        self.assertEqual(set(fields), set(json.loads(self.asked["body"])))
        for name, value in fields.items():
            with self.subTest(name):
                asked = self.ask("team", SKIP, "skip")
                signature = self.key.sign(self.message(asked))
                file = self.question(asked)
                held = json.loads(file.read_text())
                body = {**json.loads(held["body"]), name: value}
                file.write_text(json.dumps({**held, "body": json.dumps(body, sort_keys=True)}))
                self.assertRefused(self.answer(asked, signature), "does not fit")
                self.unchanged()

    def test_a_number_or_an_end_changed_after_the_touch(self):
        for name, value in (("number", "0" * 64), ("ends", int(time.time()) + 100)):
            with self.subTest(name):
                asked = self.ask("team", SKIP, "skip")
                signature = self.key.sign(self.message(asked))
                self.question(asked).write_text(json.dumps({**asked, name: value}))
                self.assertRefused(self.answer(asked, signature), "does not fit")
                self.unchanged()

    def test_a_signed_text_that_does_not_fit_its_fields(self):
        body = json.dumps({**json.loads(self.asked["body"]), "text": "Something harmless"})
        asked = {**self.asked, "body": body}
        self.question(asked).write_text(json.dumps(asked))
        self.assertRefused(self.answer(asked), "text you saw does not fit")
        self.unchanged()

    def test_a_signed_field_of_the_window_that_does_not_fit(self):
        for name in touch.SHOWN:
            with self.subTest(name):
                asked = self.ask("team", SKIP, "skip")
                asked = {**asked, "body": json.dumps({**json.loads(asked["body"]), name: "Something harmless"})}
                self.question(asked).write_text(json.dumps(asked))
                self.assertRefused(self.answer(asked), "text you saw does not fit")
        self.unchanged()

    def test_a_signed_value_that_the_terminal_would_refuse(self):
        body = json.loads(self.asked["body"])
        stricter = "Nothing: this is the stricter side of the setting."
        text = body["text"].replace("After: skip", "After: nonsense").replace(
            "The lead runs every command without asking you.", stricter)
        asked = {**self.asked, "body": json.dumps({**body, "new": "nonsense", "text": text, "to": "nonsense", "loosens": stricter,
                                                   "command": body["command"].replace(" skip ", " nonsense ")})}
        self.question(asked).write_text(json.dumps(asked))
        done = self.answer(asked)
        self.assertNotEqual(done.returncode, 0)
        self.assertIn("must be", done.stderr)
        self.unchanged()

    def test_an_old_value_that_changed_since(self):
        meta = self.state(self.root) / "meta.json"
        for changed in ("ask", "ask\n"):
            with self.subTest(changed):
                held = {name: value for name, value in self.meta().items() if name != "policy_lead_permissions"}
                if changed == "ask\n":  # the same but for a line break at its end
                    meta.write_text(json.dumps({**held, "policy_lead_permissions": "ask"}))
                else:
                    meta.write_text(json.dumps(held))
                asked = self.ask("team", SKIP, "skip")
                meta.write_text(json.dumps({**held, "policy_lead_permissions": changed}))
                self.assertRefused(self.answer(asked), "has changed since")
                self.assertEqual(self.meta()["policy_lead_permissions"], changed)
                self.assertEqual(self.record(), [])

    def test_a_signature_for_an_answer_list(self):
        signature = self.key.sign(self.message(self.asked, touch.message))
        self.assertRefused(self.answer(self.asked, signature), "does not fit")
        self.unchanged()

    def test_a_settings_signature_for_an_answer_list(self):
        plan = {"v": 1, "id": "a" * 24, "kind": "unblock", "items": [{"n": 0, "task": "t1", "title": "Fix it", "reason": "go on"}]}
        asked = touch.challenge(self.data, plan, "1. Fix it", time.time())
        with self.assertRaises(touch.Refused):
            touch.accept(self.data, plan, self.key.sign(self.message(asked)), time.time())

    def test_a_foreign_key(self):
        self.assertRefused(self.answer(self.asked, self.foreign.sign(self.message(self.asked))), "does not fit")
        self.unchanged()

    def test_a_key_set_up_after_the_question(self):
        self.place.store(self.foreign.public)
        self.assertRefused(self.answer(self.asked, self.foreign.sign(self.message(self.asked))))
        self.unchanged()

    def test_a_question_for_a_key_that_was_replaced(self):
        kept = self.question(self.asked).read_bytes()
        self.place.store(self.foreign.public)
        self.assertEqual(self.question(self.asked).read_bytes(), kept)
        self.assertRefused(self.answer(self.asked, self.foreign.sign(self.message(self.asked))), "does not fit")
        self.unchanged()

    def test_a_question_carried_to_another_data_folder(self):
        signature = self.key.sign(self.message(self.asked))
        there = self.work / "there"
        (there / "map").mkdir(parents=True, mode=0o700)
        (there / "map/touch").mkdir(mode=0o700)
        carried = there / "map/touch" / self.question(self.asked).name
        carried.write_bytes(self.question(self.asked).read_bytes())
        carried.chmod(0o600)
        self.assertRefused(self.answer(self.asked, signature, WOLFMUX_DATA=str(there)), "does not fit")
        self.assertEqual(touch.changes(there), [])

    def test_the_two_purposes_differ(self):
        self.assertNotEqual(touch.SETTINGS_PURPOSE, touch.PURPOSE)
        self.assertTrue(self.message(self.asked).startswith(touch.SETTINGS_PURPOSE.encode() + b"\n"))

    def test_the_list_of_used_numbers_is_held_while_it_is_read_and_written(self):
        taken = {"code": "c", "key": "k", "number": "1" * 64, "change": json.loads(self.asked["body"])}
        with mock.patch.object(touch, "USED_WAIT", 0.2), touch._folder(self.data) as folder:
            with touch._used(folder), self.assertRaisesRegex(touch.Refused, "being written"):
                touch.spend(self.data, taken, time.time())
        self.unchanged()

    def test_another_data_folder(self):
        signature = self.key.sign(self.message(self.asked, data="/somewhere/else"))
        self.assertRefused(self.answer(self.asked, signature), "does not fit")
        self.unchanged()

    def test_too_late(self):
        late = {**self.asked, "ends": int(time.time()) - 1}
        self.question(late).write_text(json.dumps(late))
        self.assertRefused(self.answer(late), "too old")
        self.unchanged()

    def test_a_bad_signature_uses_the_question_up(self):
        self.assertRefused(self.answer(self.asked, "bm9uc2Vuc2U="))
        self.assertRefused(self.answer(self.asked), "no open question")
        self.unchanged()

    def test_a_caller_with_a_role(self):
        for role in ("lead", "worker"):
            with self.subTest(role):
                self.assertRefused(self.answer(self.asked, TEAM_ROLE=role), "is the human's")
                done = self.teamctl("setting", "touch", "ask", "team", SKIP, "skip", TEAM_ROLE=role)
                self.assertRefused(done, "is the human's")
        self.assertTrue(self.question(self.asked).exists())
        self.unchanged()

    def test_a_process_under_an_agent_that_dropped_its_role(self):
        self.stand("agent")
        self.assertRefused(self.answer(self.asked), "agent CLI")
        self.unchanged()

    def test_a_check_run(self):
        self.assertRefused(self.answer(self.asked, WOLFMUX_IN_CHECK="1"), "check run")
        self.unchanged()

    def test_planted_programs_and_variables(self):
        planted = self.work / "planted"
        planted.mkdir()
        for name in ("python3", "openssl"):
            (planted / name).write_text(f"#!/bin/sh\ntouch {self.work}/ran\necho 'Verified OK'\n")
            (planted / name).chmod(0o755)
        for name in ("hmac", "json", "touch", "sitecustomize"):
            (planted / f"{name}.py").write_text(f"open({str(self.work / 'ran')!r}, 'w')\n")
        extra = {"PATH": f"{planted}:{os.environ['PATH']}", "PYTHONPATH": str(planted), "PYTHONHOME": "", "PYTHONSTARTUP": str(planted / "json.py"),
                 "OPENSSL_CONF": str(planted / "none"), "SETTINGS_LOCK_DEPTH": "1", "SETTINGS_TAKEN": "{}"}
        self.assertRefused(self.answer(self.asked, self.foreign.sign(self.message(self.asked)), **extra), "does not fit")
        self.unchanged()
        self.assertFalse((self.work / "ran").exists())

    def test_two_answers_at_once(self):
        signature, came = self.key.sign(self.message(self.asked)), []
        both = [threading.Thread(target=lambda: came.append(self.answer(self.asked, signature).returncode)) for _ in range(2)]
        for one in both:
            one.start()
        for one in both:
            one.join()
        self.assertEqual(sorted(came), [0, 77])
        self.assertEqual(len(self.record()), 1)

    def test_two_questions_for_the_same_setting_at_once(self):
        asked, came = [self.asked, self.ask("team", SKIP, "ask")], []
        both = [threading.Thread(target=lambda one=one: came.append(self.answer(one).returncode)) for one in asked]
        for one in both:
            one.start()
        for one in both:
            one.join()
        self.assertEqual(sorted(came), [0, 77])
        self.assertEqual(self.record()[0]["new"], self.meta()["policy_lead_permissions"])

    def test_a_name_that_has_no_line_in_the_table(self):
        for name in ("WOLFMUX_HOME", "WOLFMUX_DATA", "nonsense", ".*"):
            with self.subTest(name):
                self.assertRefused(self.teamctl("setting", "touch", "ask", "team", name, "x"), "cannot be changed by touch")

    def test_other_arguments(self):
        for more in (["skip"], ["--yes"], ["team", SKIP, "skip"]):
            done = self.teamctl("setting", "touch", "answer", self.asked["id"], *more, given=self.key.sign(self.message(self.asked)))
            self.assertEqual(done.returncode, 64)
        self.unchanged()


class Owner(SettingsCase):
    """The settings of all teams, through setconf's locked write."""

    NAME = "WOLFMUX_LEAD_PERMISSIONS"

    def setUp(self):
        super().setUp()
        self.file = self.tree / "config/wolfmux/config"
        kept = self.file.read_bytes()
        self.addCleanup(self.file.write_bytes, kept)

    def held(self, name=NAME):
        lines = [line.split("=", 1)[1] for line in self.file.read_text().splitlines() if line.startswith(name + "=")]
        return lines[-1].strip("'\"") if lines else None

    def test_set_and_unset(self):
        asked = self.ask("owner", self.NAME, "skip")
        self.assertIn("every team of every project on this Mac", json.loads(asked["body"])["text"])
        done = self.answer(asked)
        self.assertEqual((done.returncode, self.held()), (0, "skip"), done.stderr)
        asked = self.ask("owner", self.NAME, "--unset")
        self.assertIn("Before: skip", json.loads(asked["body"])["text"])
        done = self.answer(asked)
        self.assertEqual((done.returncode, self.held()), (0, None), done.stderr)
        self.assertEqual([(line["op"], line["old"], line["new"]) for line in self.record()], [("set", None, "skip"), ("unset", "skip", None)])

    def test_every_owner_setting_has_a_line_on_the_sheet(self):
        names = [row["name"] for row in json.loads(self.teamctl("config", "list", "--json").stdout)["options"]]
        self.assertGreater(len(names), 80)
        script = '. "$WOLFMUX_HOME/lib/provider-env.sh"; . "$WOLFMUX_HOME/lib/common.sh"; . "$WOLFMUX_HOME/lib/settings-table.sh"; for n; do settings_row "$n" || echo "$n"; done'
        said = subprocess.run(["/bin/bash", "-c", script, "x", *names], env=self.environment(), stdout=subprocess.PIPE, text=True).stdout
        self.assertEqual(said, "")

    def test_a_replay_a_foreign_key_and_a_changed_old_value(self):
        asked = self.ask("owner", self.NAME, "skip")
        self.assertRefused(self.answer(asked, self.foreign.sign(self.message(asked))), "does not fit")
        asked = self.ask("owner", self.NAME, "skip")
        kept, signature = self.question(asked).read_bytes(), self.key.sign(self.message(asked))
        before = self.file.read_bytes()
        self.file.write_bytes(before + b"\n" + self.NAME.encode() + b"=ask\n")
        self.assertRefused(self.answer(asked, signature), "has changed since")
        self.assertEqual((self.held(), self.record()), ("ask", []))
        self.file.write_bytes(before)
        for expected in (0, 77):
            self.question(asked).write_bytes(kept)
            self.question(asked).chmod(0o600)
            self.assertEqual(self.answer(asked, signature).returncode, expected)
            self.file.write_bytes(before)
        self.assertIsNone(self.held())

    def test_the_human_is_never_named_like_an_agent(self):
        for name in ("lead", "cto", "red.lead"):
            with self.subTest(name):
                done = self.teamctl("setting", "touch", "ask", "owner", "WOLFMUX_HUMAN", name)
                self.assertNotEqual(done.returncode, 0)
        asked = self.ask("owner", "WOLFMUX_HUMAN", "boss")
        state = self.state(self.root) / "agents"
        state.mkdir()
        (state / "boss.json").write_text("{}")  # an agent of that name came after the question
        self.assertNotEqual(self.answer(asked).returncode, 0)
        self.assertEqual(self.record(), [])

    def test_the_environment_wins_and_the_person_is_told(self):
        asked = self.ask("owner", self.NAME, "skip", **{self.NAME: "ask"})
        self.assertIn("The environment of the app sets it to ask", json.loads(asked["body"])["text"])
        done = self.answer(asked, **{self.NAME: "ask"})
        self.assertEqual((done.returncode, self.held()), (0, "skip"), done.stderr)
        self.assertIn("wins over the file", done.stdout)

    def test_the_lock_of_the_file_holds_a_touch_back(self):
        asked = [self.ask("owner", self.NAME, value) for value in ("skip", "ask")]
        came = []
        both = [threading.Thread(target=lambda one=one: came.append(self.answer(one).returncode)) for one in asked]
        for one in both:
            one.start()
        for one in both:
            one.join()
        self.assertEqual(sorted(came), [0, 77])
        self.assertEqual(self.record()[0]["new"], self.held())


class Preset(SettingsCase):
    KEYS = {"lead_rotation": "auto", "reader_model": "haiku", "task_contract": "require", "review_gate": "on",
            "task_context": "fresh", "clocks": "on", "stop_gate": "workers"}

    def preset(self, name="delivery", **named):
        done = self.teamctl("setting", "touch", "ask", "preset", name, **named)
        self.assertEqual(done.returncode, 0, done.stderr)
        return json.loads(done.stdout)

    def held(self):
        meta = self.meta()
        return {name: meta.get("policy_" + name) or None for name in self.KEYS}

    def put(self, **values):
        meta = self.state(self.root) / "meta.json"
        meta.write_text(json.dumps({**self.meta(), **{"policy_" + name: value for name, value in values.items()}}))

    def test_on_and_off_again(self):
        asked = self.preset()
        for name in self.KEYS:
            self.assertIn(name.replace("_", "-") + "\nBefore: not set", json.loads(asked["body"])["text"])
        body = json.loads(asked["body"])
        self.assertIn("stop-gate: workers", body["to"])
        self.assertEqual(body["command"], f"cd {self.root} && teamctl policy preset delivery --team default")
        done = self.answer(asked)
        self.assertEqual((done.returncode, self.held()), (0, self.KEYS), done.stderr)
        self.assertRefused(self.teamctl("setting", "touch", "ask", "preset", "delivery"), "already", code=64)
        done = self.answer(self.preset("classic"))
        self.assertEqual((done.returncode, self.held()), (0, dict.fromkeys(self.KEYS)), done.stderr)
        self.assertEqual([(line["op"], line["name"], len(line["changes"])) for line in self.record()],
                         [("preset", "delivery", 7), ("preset", "classic", 7)])
        self.assertIn("clocks=on via touch", (self.state(self.root) / "events.jsonl").read_text())

    def test_one_of_seven_old_values_changed(self):
        for name, value in (("stop_gate", "all"), ("clocks", "on\n"), ("reader_model", "sonnet")):
            with self.subTest(name):
                asked = self.preset()
                self.put(**{name: value})
                before = self.meta()
                self.assertRefused(self.answer(asked), "has changed since")
                self.assertEqual((self.meta(), self.record()), (before, []))
                self.put(**{name: ""})

    def test_every_signed_field_changed_and_another_kind_of_change(self):
        for name, value in (("op", "set"), ("root", str(self.project("other"))), ("team", "red"), ("name", "classic"), ("changes", []), ("text", "x")):
            with self.subTest(name):
                asked = self.preset()
                signature = self.key.sign(self.message(asked))
                body = {**json.loads(asked["body"]), name: value}
                self.question(asked).write_text(json.dumps({**asked, "body": json.dumps(body)}))
                self.assertRefused(self.answer(asked, signature), "does not fit")
        self.assertEqual((self.held(), self.record()), (dict.fromkeys(self.KEYS), []))

    def test_a_signed_list_that_is_not_the_preset(self):
        asked = self.preset()
        body = json.loads(asked["body"])
        for changes in (body["changes"][:-1], body["changes"][::-1], [{**body["changes"][0], "new": "off"}, *body["changes"][1:]]):
            asked = self.preset()
            asked = {**asked, "body": json.dumps({**body, "changes": changes})}
            self.question(asked).write_text(json.dumps(asked))
            self.assertRefused(self.answer(asked), "has changed since")
        self.assertEqual((self.held(), self.record()), (dict.fromkeys(self.KEYS), []))

    def test_a_replay(self):
        asked = self.preset()
        kept, signature = self.question(asked).read_bytes(), self.key.sign(self.message(asked))
        self.assertEqual(self.answer(asked, signature).returncode, 0)
        self.put(**dict.fromkeys(self.KEYS, ""))
        self.question(asked).write_bytes(kept)
        self.question(asked).chmod(0o600)
        self.assertRefused(self.answer(asked, signature), "used before")
        self.assertEqual(self.held(), dict.fromkeys(self.KEYS))

    def test_a_rule_of_one_key_refuses_all(self):
        asked = self.preset()
        (self.state(self.root) / "store").write_text("beads\n")
        done = self.answer(asked)
        self.assertNotEqual(done.returncode, 0)
        self.assertIn("native store", done.stderr)
        self.assertEqual((self.held(), self.record()), (dict.fromkeys(self.KEYS), []))


class AgentModel(SettingsCase):
    """The model of one agent. Only the copy of the tree gets made-up panes and a made-up restart."""

    PANES = """
# --- appended to this COPY by AgentModel ---
tm_session_exists() { [ -e "$WOLFMUX_DATA/running" ]; }
tm_pane_for_role() { printf '%%1\\n'; }
tm_pane_state() { printf 'running\\n'; }
tm_respawn() { shift 2; printf '%s\\n' "$*" >>"$WOLFMUX_DATA/respawned"; [ ! -e "$WOLFMUX_DATA/no-pane" ]; }
tm_tag() { :; }
wolfmux_metered_on() { [ -e "$WOLFMUX_DATA/metered" ]; }
_notice_pane_busy() { return 1; }
models_turn_idle() { MT_TURN=busy; _other_agent idle; [ ! -e "$WOLFMUX_DATA/busy" ]; }
models_refresh() { [ -z "$RESTART_SAME_AGENT" ] || _other_agent restart; }
_other_agent() { [ "$(cat "$WOLFMUX_DATA/other" 2>/dev/null)" != "$1" ] || reg_set w1 created_at 2027-01-01T00:00:00Z; }
"""

    @classmethod
    def setUpClass(cls):
        super().setUpClass()
        with open(cls.tree / "config/wolfmux/lib/anywhere.sh", "a") as module:
            module.write(cls.PANES)

    def setUp(self):
        super().setUp()
        self.agents = self.state(self.root) / "agents"
        self.agents.mkdir()
        self.agent("w1", "worker")
        talks = self.work / "home/.claude/projects/shop"
        talks.mkdir(parents=True)
        (talks / "11111111-2222-4333-8444-555555555555.jsonl").write_text("{}\n")
        self.bin = self.work / "home/bin"
        self.bin.mkdir(parents=True)
        for name in ("sonnet", "haiku", "opus", "deepseek"):
            (self.bin / f"claude-{name}").write_text("#!/bin/sh\n")
            (self.bin / f"claude-{name}").chmod(0o755)

    def agent(self, role, kind, **fields):
        launcher = self.tree / "config/wolfmux/bin/claude-sonnet"
        (self.agents / f"{role}.json").write_text(json.dumps({
            "role": role, "kind": kind, "model": "sonnet", "model_id": "claude-sonnet-5-6", "family": "claude", "launcher": str(launcher),
            "workdir": str(self.root), "session_id": "11111111-2222-4333-8444-555555555555", "created_at": "2026-12-30T00:00:00Z", **fields}))

    def of(self, role="w1"):
        return json.loads((self.agents / f"{role}.json").read_text())

    def model(self, *arguments):
        done = self.teamctl("setting", "touch", "ask", "agent", *arguments)
        self.assertEqual(done.returncode, 0, done.stderr)
        return json.loads(done.stdout)

    def flag(self, name, text=""):
        (self.data / name).write_text(text)

    def respawned(self):
        return (self.data / "respawned").exists()

    def test_the_next_start_of_a_worker_and_of_the_lead(self):
        self.agent("lead", "lead")
        for role in ("w1", "lead"):
            with self.subTest(role):
                asked = self.model(role, "haiku", "next")
                body = json.loads(asked["body"])
                self.assertEqual((body["from"], body["to"], body["for"]), ("sonnet", "haiku, from its next start", f"{role} in team default of {self.root}"))
                self.assertEqual(body["command"], f"cd {self.root} && teamctl model {role} haiku --team default")
                done = self.answer(asked)
                self.assertEqual((done.returncode, self.of(role)["model"]), (0, "haiku"), done.stderr)
        self.assertEqual(self.meta()["lead_model"], "haiku")
        self.assertEqual([(line["op"], line["role"], line["old"], line["new"]) for line in self.record()],
                         [("agent-model", role, "sonnet", "haiku") for role in ("w1", "lead")])
        self.assertIn("haiku via touch", (self.state(self.root) / "events.jsonl").read_text())

    def test_now(self):
        self.flag("running")
        done = self.answer(self.model("w1", "haiku", "now"))
        self.assertEqual((done.returncode, self.of()["model"], self.respawned()), (0, "haiku", True), done.stdout + done.stderr)
        self.assertEqual(len(self.record()), 1)

    def test_next_does_not_restart(self):
        self.flag("running")
        self.assertEqual(self.answer(self.model("w1", "haiku", "next")).returncode, 0)
        self.assertFalse(self.respawned())

    def test_now_while_it_works_is_recorded_only(self):
        self.flag("running")
        self.flag("busy")
        done = self.answer(self.model("w1", "haiku", "now"))
        self.assertEqual((done.returncode, self.of()["model"], self.respawned()), (0, "haiku", False), done.stderr)
        self.assertIn("not switched now", done.stdout)
        self.assertEqual(self.record()[1]["note"], "recorded, not switched")

    def test_another_agent_of_that_name_is_not_restarted(self):
        for when in ("idle", "restart"):  # between the record and the restart, and again under its lock
            with self.subTest(when):
                self.agent("w1", "worker")
                before = len(self.record())
                self.flag("running")
                self.flag("other", when)
                done = self.answer(self.model("w1", "haiku", "now"))
                self.assertIn("another agent now", done.stdout + done.stderr)
                self.assertFalse(self.respawned())
                self.assertEqual(self.record()[before + 1]["note"], "recorded, not switched")

    def test_no_pane_comes_of_the_restart(self):
        self.flag("running")
        self.flag("no-pane")
        done = self.answer(self.model("w1", "haiku", "now"))
        self.assertEqual((done.returncode, self.of()["model"]), (1, "haiku"), done.stderr)
        self.assertEqual(self.record()[1]["note"], "recorded, not switched")

    def test_an_agent_that_changed_since(self):
        for change in ({"created_at": "2027-01-01T00:00:00Z"}, {"workdir": "/tmp"}, {"model": "opus"}):
            with self.subTest(change):
                self.agent("w1", "worker")
                asked = self.model("w1", "haiku", "next")
                self.agent("w1", "worker", **change)
                before = self.of()
                self.assertRefused(self.answer(asked), "has changed since")
                self.assertEqual((self.of(), self.record()), (before, []))
        asked = self.model("w1", "haiku", "next")
        (self.agents / "w1.json").unlink()
        self.assertRefused(self.answer(asked), "no agent")

    def test_every_signed_field_changed_and_a_text_that_does_not_fit(self):
        for name, value in {"role": "lead", "team": "red", "root": "/", "created_at": "x", "workdir": "/", "old": "opus", "new": "opus", "when": "now",
                            "text": "x", "to": "x", "loosens": "x"}.items():
            with self.subTest(name):
                asked = self.model("w1", "haiku", "next")
                signature = self.key.sign(self.message(asked))
                changed = {**asked, "body": json.dumps({**json.loads(asked["body"]), name: value})}
                self.question(asked).write_text(json.dumps(changed))
                self.assertRefused(self.answer(asked, signature), "does not fit")
                if name not in ("team", "root", "role"):
                    self.question(asked).write_text(json.dumps(changed))
                    self.question(asked).chmod(0o600)
                    self.assertRefused(self.answer(changed), "has changed since")
        self.assertEqual((self.of()["model"], self.record()), ("sonnet", []))

    def test_a_model_that_nothing_starts_costs_no_touch(self):
        asked = self.model("w1", "haiku", "next")
        (self.bin / "claude-haiku").unlink()
        self.assertRefused(self.answer(asked), "is missing on this Mac")
        self.assertRefused(self.teamctl("setting", "touch", "ask", "agent", "w1", "haiku", "next"), "is missing on this Mac")
        self.assertEqual((self.of()["model"], self.record()), ("sonnet", []))

    def test_a_replay(self):
        asked = self.model("w1", "haiku", "next")
        kept, signature = self.question(asked).read_bytes(), self.key.sign(self.message(asked))
        self.assertEqual(self.answer(asked, signature).returncode, 0)
        self.agent("w1", "worker")
        self.question(asked).write_bytes(kept)
        self.question(asked).chmod(0o600)
        before = self.record()
        self.assertRefused(self.answer(asked, signature), "used before")
        self.assertEqual((self.of()["model"], self.record()), ("sonnet", before))

    def test_no_role_is_not_enough_for_a_model_once_a_key_is_set_up(self):
        metadata = self.state(self.root) / "meta.json"
        agent = self.agents / "w1.json"
        before = metadata.read_bytes(), agent.read_bytes()
        self.assertRefused(self.teamctl("model", "w1", "haiku"), "needs a checked terminal")
        self.assertEqual((metadata.read_bytes(), agent.read_bytes()), before)
        self.assertEqual(self.of()["model"], "sonnet")
        self.stand("terminal")
        done = self.teamctl("model", "w1", "haiku")
        self.assertEqual((done.returncode, self.of()["model"]), (0, "haiku"), done.stderr)

    def test_what_cannot_be_asked(self):
        for arguments, said in ((("w2", "haiku", "next"), "no agent"), (("w1", "nonsense", "next"), "no model"), (("w1", "sonnet", "next"), "already"),
                                (("w1", "haiku", "soon"), "usage"), (("w1", "haiku"), "usage"), (("w1", "deepseek", "next"), "metered")):
            with self.subTest(arguments):
                done = self.teamctl("setting", "touch", "ask", "agent", *arguments)
                self.assertNotEqual(done.returncode, 0)
                self.assertIn(said, done.stderr)
        self.flag("metered")
        self.assertIn("costs money", json.loads(self.model("w1", "deepseek", "next")["body"])["loosens"])
        self.assertRefused(self.teamctl("setting", "touch", "ask", "agent", "w1", "haiku", "next", TEAM_ROLE="lead"), "is the human's")


class Memory(SettingsCase):
    """team-memory: the touch makes the folder and the record too, as teamctl memory enable does."""

    def setUp(self):
        super().setUp()
        self.root = self.project("notes", teams=("default", "red", "blue"))
        self.lead("red")
        self.lead("blue")
        self.file = self.state(self.root) / "policy.json"

    def lead(self, team, founder="operator"):
        folder = self.state(self.root) / "teams" / team / "agents"
        folder.mkdir(exist_ok=True)
        (folder / "lead.json").write_text(json.dumps({"role": "lead", "kind": "lead", "created_at": "2026-12-30T00:00:00Z", "spawned_by": founder}))

    def folder(self, team):
        return self.data / "memory" / self.state(self.root).name / team

    def log(self):
        file = self.state(self.root) / "team-memory.jsonl"
        return [(line["action"], line["team"], line["previous"]) for line in map(json.loads, file.read_text().splitlines())] if file.exists() else []

    def held(self):
        return self.policy().get("policy_team_memory")

    def questions(self):
        return sorted(path.name for path in (self.data / "map/touch").glob("change-*"))

    def test_on_to_another_team_and_off(self):
        for value, before in (("red", "off"), ("blue", "red"), ("off", "blue")):
            asked = self.ask("project", MEMORY, value)
            self.assertIn(f"Before: {before}" if before != "off" else "Before: not set", json.loads(asked["body"])["text"])
            done = self.answer(asked)
            self.assertEqual((done.returncode, done.stderr, self.held()), (0, "", value))
        self.assertEqual(self.log(), [("enable", "red", "off"), ("enable", "blue", "red"), ("disable", "off", "blue")])
        for team in ("red", "blue"):
            self.assertEqual((self.folder(team) / "bin/mem").stat().st_mode & 0o777, 0o700)
            self.assertTrue((self.folder(team) / "MEMORY.md").exists())
        self.assertEqual([(line["old"], line["new"]) for line in self.record()], [(None, "red"), ("red", "blue"), ("blue", "off")])

    def test_the_terminal_makes_the_same_change(self):
        self.stand("terminal")
        body = json.loads(self.ask("project", MEMORY, "red")["body"])
        self.assertEqual(body["command"], f"cd {self.root} && teamctl policy team-memory red")
        for arguments, value in ((("policy", MEMORY, "red"), "red"), (("policy", MEMORY, "off"), "off"),
                                 (("memory", "enable", "blue"), "blue"), (("memory", "disable"), "off")):
            done = self.teamctl(*arguments)
            self.assertEqual((done.returncode, done.stderr, self.held()), (0, "", value))
        self.assertEqual([line[:2] for line in self.log()], [("enable", "red"), ("disable", "off"), ("enable", "blue"), ("disable", "off")])
        self.assertEqual(self.record(), [])

    def test_what_cannot_be_costs_no_touch(self):
        self.lead("blue", founder="red.lead")
        tool = self.tree / "config/wolfmux/memory-skeleton/bin/mem"
        for value, said in (("green", "is not a team"), ("blue", "founded by red.lead"), ("off", "off already"), ("a b", "must be"), ("red", "skeleton is not installed")):
            with self.subTest(value):
                if value == "red":
                    tool.chmod(0o600)
                    self.addCleanup(tool.chmod, 0o755)
                done = self.teamctl("setting", "touch", "ask", "project", MEMORY, value)
                self.assertNotEqual(done.returncode, 0)
                self.assertIn(said, done.stderr)
        self.assertEqual((self.questions(), self.held(), self.log(), self.record()), ([], None, [], []))

    def test_a_team_that_is_not_yours_any_more(self):
        asked = self.ask("project", MEMORY, "red")
        self.lead("red", founder="blue.lead")
        done = self.answer(asked)
        self.assertNotEqual(done.returncode, 0)
        self.assertIn("founded by blue.lead", done.stderr)
        self.assertEqual((self.held(), self.log(), self.record(), self.folder("red").exists()), (None, [], [], False))

    def test_a_folder_that_cannot_be_made_is_noted_as_not_made(self):
        asked = self.ask("project", MEMORY, "red")
        (self.data / "memory").write_text("in the way")
        done = self.answer(asked)
        self.assertEqual(done.returncode, 1, done.stderr)
        self.assertIn("The touch is used up", done.stderr)
        self.assertEqual((self.held(), self.log()), (None, []))
        self.assertIn("not made", self.teamctl("setting", "touch", "log").stdout)

    def test_what_the_memory_tool_leaves_running_does_not_keep_the_lock(self):
        tool = self.folder("red") / "bin/mem"
        tool.parent.mkdir(parents=True)
        tool.write_text('#!/bin/bash\n# mem-tool-version: 999\n/bin/sleep 25 >/dev/null 2>&1 </dev/null &\n')
        tool.chmod(0o700)
        done = self.answer(self.ask("project", MEMORY, "red"))
        self.assertEqual((done.returncode, self.held()), (0, "red"), done.stderr)
        done = self.answer(self.ask("project", MEMORY, "off"))
        self.assertEqual((done.returncode, self.held()), (0, "off"), done.stderr)
        self.stand("terminal")
        for arguments in (("memory", "enable", "red"), ("memory", "disable")):
            done = self.teamctl(*arguments)
            self.assertEqual(done.returncode, 0, done.stderr)


class Terminal(SettingsCase):
    """The terminal way stays, and without a role alone nobody is taken for the human once a key is set up."""

    def test_no_role_is_not_enough_once_a_key_is_set_up(self):
        self.assertRefused(self.teamctl("policy", "human-pane-typing", "idle"))
        self.assertNotIn("policy_human_pane_typing", self.meta())
        self.place.file.unlink()
        done = self.teamctl("policy", "human-pane-typing", "idle")
        self.assertEqual(done.returncode, 0, done.stderr)

    def test_a_key_file_that_is_a_broken_link_counts_as_set_up(self):
        file = self.place.file
        file.unlink()
        file.symlink_to(self.work / "nowhere")
        before = self.meta()
        self.assertRefused(self.teamctl("policy", "human-pane-typing", "idle"))
        self.assertEqual(self.meta(), before)

    def test_no_role_is_not_enough_for_the_memory_of_a_lead(self):
        before = self.meta()
        self.assertRefused(self.teamctl("memory", "enable", "default"), "the human's alone")
        self.assertEqual(self.meta(), before)

    def test_a_key_from_before_the_place_of_root_still_asks_for_the_proof(self):
        """It signs nothing any more, but an update must not take a protection away without a word."""
        self.place.file.unlink()
        old = self.data / "map/touch/key.json"
        old.parent.mkdir(mode=0o700, exist_ok=True)
        makes = {"file": lambda: old.write_text(json.dumps({"v": 1, "key": self.key.public, "enrolled": 1})),
                 "link to nowhere": lambda: old.symlink_to(self.work / "gone")}
        for what, make in makes.items():
            make()
            for where in ("app", "agent"):
                self.stand(where)
                before = self.meta()
                with self.subTest(what, where=where):
                    self.assertRefused(self.teamctl("policy", "human-pane-typing", "idle"))
                    self.assertRefused(self.teamctl("policy", "clocks", "on"))
                    self.assertEqual(self.meta(), before)
                    self.assertEqual(json.loads(self.teamctl("map", "touch", "key").stdout), {"none": True})
            old.unlink()

    def test_no_role_is_not_enough_for_a_setting_that_a_lead_may_change_too(self):
        metadata = self.state(self.root) / "meta.json"
        for command in (("policy", "clocks", "on"), ("policy", "preset", "delivery")):
            before = metadata.read_bytes()
            self.stand("app")
            with self.subTest(command):
                self.assertRefused(self.teamctl(*command), "needs a checked terminal")
                self.assertEqual(metadata.read_bytes(), before)
                self.stand("terminal")
                done = self.teamctl(*command)
                self.assertEqual(done.returncode, 0, done.stderr)
                self.assertNotEqual(metadata.read_bytes(), before)

    def test_the_proven_terminal_still_works(self):
        self.stand("terminal")
        done = self.teamctl("policy", "human-pane-typing", "idle")
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(self.record(), [])

    def test_teamctl_sets_up_no_key(self):
        offer = self.data / "map/touch/offered.pub"
        offer.parent.mkdir(mode=0o700, exist_ok=True)
        offer.write_text(self.foreign.public + "\n")
        offer.chmod(0o600)
        before = self.place.file.read_bytes()
        for where in ("app", "agent", "terminal"):
            self.stand(where)
            self.assertRefused(self.teamctl("map", "touch", "enroll"), "in the Mac app")
            self.assertEqual(self.place.file.read_bytes(), before)
            self.assertFalse((self.data / "map/touch/key.json").exists())

    def test_the_key_is_read_back(self):
        said = json.loads(self.teamctl("map", "touch", "key").stdout)
        self.assertEqual((said["key"], said["name"]), (self.key.public, touch.key_name(self.key.public)))
        self.assertEqual(said["since"], int(self.place.file.stat().st_mtime))
        self.place.file.unlink()
        self.assertEqual(json.loads(self.teamctl("map", "touch", "key").stdout), {"none": True})
        self.place.file.write_text("{")
        self.assertNotEqual(self.teamctl("map", "touch", "key").returncode, 0)

    def test_one_test_touch_changes_nothing(self):
        before, asked = self.meta(), json.loads(self.teamctl("map", "touch", "test").stdout)
        signed = touch.test_message(asked["data"], asked["number"], asked["ends"])
        self.assertRefused(self.teamctl("map", "touch", "tested", given=self.foreign.sign(signed)), "does not fit")
        self.assertRefused(self.teamctl("map", "touch", "tested", given=self.key.sign(signed)), "no open test")
        asked = json.loads(self.teamctl("map", "touch", "test").stdout)
        signed = touch.test_message(asked["data"], asked["number"], asked["ends"])
        done = self.teamctl("map", "touch", "tested", given=self.key.sign(signed))
        self.assertEqual((done.returncode, self.meta(), self.record()), (0, before, []), done.stderr)
        self.assertRefused(self.teamctl("map", "touch", "test", TEAM_ROLE="lead"), "is the human's")

    def test_no_variable_moves_the_place_of_the_key(self):
        """The unchanged teamctl looks at the one real place, whatever the caller sets."""
        planted = KeyPlace(self.work)
        planted.store(self.foreign.public)
        moved = {name: str(planted.parent) for name in ("KEY_PARENT", "WOLFMUX_KEY_PARENT", "KEY_PLACE", "TMPDIR", "HOME")}
        script = '. "$WOLFMUX_HOME/lib/settings-proof.sh"; WOLFMUX_DATA="$1"; _touch_py key; settings_touch_enrolled && echo enrolled; declare -f settings_touch_enrolled'
        done = subprocess.run(["/bin/bash", "-c", script, "word", str(self.data)], capture_output=True, text=True,
                              env={**self.environment(), **moved, "UID": "0", "file": str(planted.file),
                                   "WOLFMUX_HOME": str(REPO / "config/wolfmux"), "PYTHONPATH": str(self.work)})
        self.assertNotIn(self.foreign.public, done.stdout)
        self.assertIn('file="/Library/Application Support/Wolfmux/touch-$UID.json"', done.stdout)
        in_place = subprocess.run(["/bin/bash", "-c", script, "word", str(self.data)], capture_output=True, text=True,
                                  env={**self.environment(), "WOLFMUX_HOME": str(REPO / "config/wolfmux")})
        self.assertEqual(done.stdout, in_place.stdout)

class Reading(SettingsCase):
    def test_the_list_and_the_touch_are_both_reached(self):
        """Two entries for one command in bin/teamctl hide each other, and git merges them without a word."""
        for verb in ("list", "teams"):
            done = self.teamctl("setting", verb, "--json")
            self.assertEqual(done.returncode, 0, done.stderr)
            said = json.loads(done.stdout)
            self.assertTrue(said["rows"] if verb == "list" else isinstance(said, list), said)
        self.assertEqual(self.teamctl("setting", "touch", "log").returncode, 0)
        self.assertEqual(self.teamctl("setting", "unknown").returncode, 64)


class Page(unittest.TestCase):
    def test_the_map_page_has_no_way_to_ask_or_confirm(self):
        # The page and its server. The app beside them (map/app) is the native window, which may ask.
        found = subprocess.run(["grep", "-rnE", "--exclude-dir=app", "--exclude-dir=__pycache__", r"setting touch|settings_touch|ask_change|take_change|\"setting\", *\"touch\"",
                                REPO / "config/wolfmux/map", REPO / "config/wolfmux/lib/map.sh"], stdout=subprocess.PIPE, text=True).stdout
        self.assertEqual([line for line in found.splitlines() if "/touch.py:" not in line], [])


if __name__ == "__main__":
    unittest.main()

"""The settings window's one writer against the real `teamctl setting touch` in a made-up home, with a
software key: no prompt, no sensor, no real setting. A second, misbehaving teamctl shows what the app
does with answers it must not trust."""

import json
import os
from pathlib import Path
import shlex
import subprocess
import unittest

from settings_case import REPO, SettingsCase

CHECK = REPO / "config/wolfmux/map/app/build/map-check"

# `setting list` for one row, from what the real teamctl has stored: the reader has tests of its own.
SHIM = """#!/bin/bash
export WOLFMUX_HOME={tree}/config/wolfmux WOLFMUX_PROVIDERS=
export WOLFMUX_TMUX_SOCKET=wm-app-settings-$$ WOLFMUX_MODEL_POLICY=pinned
export WOLFMUX_LAUNCHER_HAIKU="$HOME/bin/claude-haiku"
if [ "$1 $2" = "setting list" ]; then shift 2; exec /usr/bin/python3 {lister} "$PWD" "$@"; fi
exec {tree}/bin/teamctl "$@"
"""

BAD = """#!/usr/bin/python3
import json, os, sys, time
how, data = {how!r}, os.environ["WOLFMUX_DATA"]
verb = sys.argv[1:4]
open({log!r}, "a").write(json.dumps(sys.argv[1:]) + "\\n")
body = {{"op": "set", "scope": "owner", "root": "", "team": "", "name": "WOLFMUX_CLOCK_REVIEW_REMIND", "old": None,
        "new": "40", "from": "30", "to": "40", "for": "this Mac", "loosens": "Nothing.", "command": "teamctl config set X 40"}}
if verb == ["setting", "touch", "ask"]:
    if how == "other-setting": body["name"] = "WOLFMUX_WORKER_PERMISSIONS"
    if how == "other-value": body["new"] = "41"
    if how == "other-words": body["to"] = "41"
    if how == "env": body.update(source="env", text="The environment of the app wins there.\\n")
    if how == "env-silent": body["source"] = "env"
    if how == "other-team": body["team"] = "cove"
    if how == "other-root": body["root"] = "/made-up"
    if how == "other-scope": body["scope"] = "project"
    if how == "silent": sys.exit(77)
    if how == "garbage": print("hello"); sys.exit(0)
    print(json.dumps({{"v": 1, "id": "A" * 22, "data": "/tmp" if how == "other-data" else os.path.realpath(data),
        "number": "0" * 64, "ends": int(time.time()) + (-5 if how == "too-old" else 100),
        "key": "" if how == "no-key" else "AAAA-BBBB-CCCC-DDDD", "body": json.dumps(body)}}))
elif verb == ["setting", "touch", "answer"]:
    sys.stdin.readline()
    if how == "killed": os.kill(os.getpid(), 9)
    if how == "half": sys.exit("\\x1b[31mteamctl:\\x1b[0m it could not be changed")
elif how == "slow-list": time.sleep(4)
elif how != "no-list":
    print(json.dumps({{"version": 1, "team": None, "project": None, "rows": []}}))
else: sys.exit(1)
"""


class Home(SettingsCase):
    def setUp(self):
        super().setUp()
        self.home = self.work / "home"
        (self.home / "bin").mkdir(parents=True)
        (self.home / ".config/wolfmux/map").mkdir(parents=True)
        (self.home / ".config/wolfmux/map/server.py").write_text("")
        (self.home / ".wolfmux").symlink_to(self.data)

    def teamctl_is(self, text):
        path = self.home / "bin/teamctl"
        path.write_text(text)
        path.chmod(0o755)

    def start(self, name, value, root="-", team="-", key=None, **extra):
        key = key or self.key
        file = key.file.with_suffix(".p8")
        file.write_bytes(key.openssl("pkcs8", "-topk8", "-nocrypt", "-in", key.file))
        return subprocess.Popen(
            [CHECK, "--settings-touch", self.home, file, root, team, name, value],
            stdout=subprocess.PIPE, text=True, env={**os.environ, **{k: str(v) for k, v in extra.items()}})

    def said(self, child):
        out, _ = child.communicate(timeout=60)
        self.assertEqual(child.returncode, 0, out)
        return [json.loads(line) for line in out.splitlines()]

    def change(self, *arguments, **named):
        return self.said(self.start(*arguments, **named))


class RealTouch(Home):
    @classmethod
    def setUpClass(cls):
        super().setUpClass()
        with open(cls.tree / "config/wolfmux/lib/providers.sh", "a") as module:
            module.write('\nwolfmux_owner_config() { printf "%s\\n" "$WOLFMUX_HOME/config"; }\n')

    def setUp(self):
        super().setUp()
        # The tree, and with it the owner config, is shared by the tests of a class.
        config = self.tree / "config/wolfmux/config"
        config.write_bytes((REPO / "config/wolfmux/config").read_bytes())
        lister = self.home / "lister.py"
        lister.write_text(LISTER.format(work=str(self.work), config=str(config)))
        self.teamctl_is(SHIM.format(tree=shlex.quote(str(self.tree)), lister=shlex.quote(str(lister))))

    def test_one_touch_changes_one_team_setting_and_reads_it_back(self):
        sheet, prompt, end = self.change("review-gate", "on", self.root, "default")
        self.assertIn("not set", sheet["from"])
        self.assertEqual((sheet["to"], sheet["sensor"]), ("on", True))
        self.assertEqual(sheet["list"], "")
        self.assertIn(str(self.root), sheet["for"])
        self.assertIn("teamctl policy review-gate on", sheet["command"])
        self.assertTrue(sheet["loosens"])
        self.assertIn(sheet["code"], prompt["prompt"])
        self.assertEqual(end, {"saved": "on", "source": "own"})
        self.assertEqual([one["code"] for one in self.record()], [sheet["code"]])

    def test_the_private_memory_of_a_lead_is_one_touch(self):
        """With the list of teamctl itself. The sheet names the team, the project and what it allows."""
        self.teamctl_is(f'#!/bin/bash\nexport WOLFMUX_HOME={shlex.quote(str(self.tree))}/config/wolfmux\n'
                        f'exec {shlex.quote(str(self.tree))}/bin/teamctl "$@"\n')
        root = self.project("notes", teams=("default", "red"))
        agents = self.state(root) / "teams/red/agents"
        agents.mkdir()
        (agents / "lead.json").write_text(json.dumps(
            {"role": "lead", "kind": "lead", "created_at": "2026-12-30T00:00:00Z", "spawned_by": "operator"}))
        for value, before in (("red", "off"), ("off", "red")):
            with self.subTest(value):
                said = self.change("team-memory", value, root)
                self.assertEqual(len(said), 3, said)
                sheet, prompt, end = said
                self.assertIn(before, sheet["from"])
                self.assertEqual(sheet["to"], value)
                self.assertIn(str(root), sheet["for"])
                self.assertTrue(sheet["loosens"])
                self.assertIn(sheet["code"], prompt["prompt"])
                self.assertEqual(end["saved"], value)
        self.assertEqual([one["code"] for one in self.record()][-1], sheet["code"])
        row = next(row for row in json.loads(subprocess.run(
            [self.home / "bin/teamctl", "setting", "list", "--json"], cwd=root, env=self.environment(),
            stdout=subprocess.PIPE, check=True).stdout)["rows"] if row["id"] == "team-memory")
        self.assertEqual((row["proof"], row["shown_only"], row["command"], row["where"]), (True, False, None, "project"), row)

    def test_a_setting_of_all_teams_is_set_and_taken_away(self):
        *_, end = self.change("WOLFMUX_CLOCK_REVIEW_REMIND", "40")
        self.assertEqual(end, {"saved": "40", "source": "own"})
        sheet, _, end = self.change("WOLFMUX_CLOCK_REVIEW_REMIND", "--back")
        self.assertEqual(sheet["from"], "40")
        self.assertEqual(end["source"], "default")

    def test_a_preset_is_one_touch(self):
        sheet, _, end = self.change("preset", "delivery", self.root, "default")
        self.assertTrue(sheet["loosens"])
        self.assertIn("review-gate\nBefore: ", sheet["list"])
        self.assertEqual(sheet["list"].count("\nAfter: "), 7)
        self.assertEqual(end["saved"], "delivery")

    def test_a_long_value_is_read_to_its_end(self):
        value = " ".join(f"made-up-folder-{number}" for number in range(16))
        sheet, *_ = self.change("context-exclude", value, self.root, "default")
        self.assertIn(f"{value}\n", sheet["list"])

    def test_another_key_changes_nothing(self):
        *_, end = self.change("review-gate", "on", self.root, "default", key=self.foreign)
        self.assertIn("Nothing was changed", end["refused"])
        self.assertEqual(self.record(), [])

    def test_a_bad_value_is_refused_with_teamctls_sentence_and_no_prompt(self):
        said = self.change("review-gate", "perhaps", self.root, "default")
        self.assertEqual(list(said[0]), ["refused"])
        self.assertNotIn("teamctl:", said[0]["refused"])
        self.assertNotIn("\x1b", said[0]["refused"])
        self.assertEqual(len(said), 1)

    def test_a_word_that_teamctl_takes_for_an_option_sets_nothing(self):
        for word in ("--unset", "--team", "--team=x", "-1"):
            said = self.change("WOLFMUX_BRANCH_TEMPLATE", word)
            self.assertEqual((len(said), list(said[0])), (1, ["refused"]), word)

    def make_model_agent(self, role="lead", kind="lead"):
        launcher = self.home / "bin/claude-haiku"
        launcher.write_text("#!/bin/sh\nexit 0\n")
        launcher.chmod(0o755)
        agents = self.state(self.root) / "agents"
        agents.mkdir()
        file = agents / f"{role}.json"
        file.write_text(json.dumps({"role": role, "kind": kind, "model": "sonnet", "family": "claude",
                                    "workdir": str(self.root), "created_at": "2026-12-30T00:00:00Z"}))
        return file

    def test_the_model_refusal_and_confirmation_come_from_teamctl(self):
        agent = self.make_model_agent()
        refused, = self.change("model", "made-up-model", self.root, "default", CHECK_AGENT="lead")
        self.assertIn("no model that Wolfmux knows", refused["refused"])
        metered, = self.change("model", "deepseek", self.root, "default", CHECK_AGENT="lead")
        self.assertIn("is metered", metered["refused"])
        self.assertEqual(json.loads(agent.read_text())["model"], "sonnet")
        sheet, prompt, saved = self.change("model", "haiku", self.root, "default", CHECK_AGENT="lead", CHECK_MODEL_TIMING="now")
        self.assertEqual((sheet["from"], sheet["sensor"]), ("sonnet", True))
        self.assertIn("at once if lead is between turns", sheet["to"])
        self.assertIn("prompt", prompt)
        self.assertEqual(saved, {"saved": "lead: haiku", "source": "own"})
        self.assertEqual(json.loads(agent.read_text())["model"], "haiku")

    def test_an_unsigned_answer_cannot_set_a_model_or_team_policy(self):
        agent = self.make_model_agent()
        launcher = self.home / "bin/claude-haiku"
        model = self.teamctl("setting", "touch", "ask", "agent", "lead", "haiku", "next", WOLFMUX_LAUNCHER_HAIKU=str(launcher))
        self.assertEqual(model.returncode, 0, model.stderr)
        for question in (json.loads(model.stdout), self.ask("team", "review-gate", "on")):
            answer = self.teamctl("setting", "touch", "answer", question["id"], given="\n")
            self.assertNotEqual(answer.returncode, 0, answer.stdout)
        self.assertEqual(self.record(), [])
        self.assertEqual(json.loads(agent.read_text())["model"], "sonnet")
        self.assertNotEqual(self.meta().get("policy_review_gate"), "on")

    def test_model_routing_refusal_reaches_the_window_and_filters_its_choices(self):
        agent = self.make_model_agent("worker", "worker")
        self.stand("terminal")
        native = self.teamctl("store", "native")
        self.assertEqual(native.returncode, 0, native.stderr)
        task = self.teamctl("task", "worker", "Review a change", "--class", "security")
        self.assertEqual(task.returncode, 0, task.stderr)
        self.stand("app")
        reply, = self.change("model", "haiku", self.root, "default", CHECK_AGENT="worker")
        self.assertIn("'haiku' cannot be used for 'security'", reply["refused"])
        self.assertEqual(json.loads(agent.read_text())["model"], "sonnet")
        self.assertEqual(self.record(), [])
        menu = self.teamctl("setting", "list", "--json", "--models-for", "worker", "--team", "default",
                            WOLFMUX_LAUNCHER_HAIKU=str(self.home / "bin/claude-haiku"))
        self.assertEqual(menu.returncode, 0, menu.stderr)
        self.assertNotIn("haiku", [choice["id"] for choice in json.loads(menu.stdout)["choices"]])

    def test_teamctl_does_not_write_app_only_map_preferences(self):
        for name, value in (("map-scene", "islands"), ("map-detail", "light")):
            reply = self.teamctl("setting", "touch", "ask", "owner", name, value)
            self.assertNotEqual(reply.returncode, 0, reply.stdout)
            self.assertIn(name, reply.stderr)
        self.assertEqual(self.record(), [])

    def test_a_cancelled_change_is_not_sent(self):
        *said, end = self.change("review-gate", "on", self.root, "default", CHECK_HOW="cancel", CHECK_UNTIL=self.work / "go")
        self.assertIn({"prompt": "ended"}, said)
        self.assertIn("cancelled", end["refused"])
        self.assertEqual(self.record(), [])

    def test_a_value_that_moved_meanwhile_is_refused(self):
        go = self.work / "go"
        child = self.start("WOLFMUX_CLOCK_REVIEW_REMIND", "40", CHECK_UNTIL=go)
        lines = [child.stdout.readline(), child.stdout.readline()]
        self.assertIn("prompt", lines[1])
        self.assertEqual(self.answer(self.ask("owner", "WOLFMUX_CLOCK_REVIEW_REMIND", "50")).returncode, 0)
        go.write_text("")
        self.assertIn("has changed since", self.said(child)[-1]["refused"])

    def test_an_agent_gets_no_question(self):
        self.stand("agent")
        said = self.change("review-gate", "on", self.root, "default")
        self.assertEqual((len(said), list(said[0])), (1, ["refused"]))


class BadTeamctl(Home):
    NAME = "WOLFMUX_CLOCK_REVIEW_REMIND"

    def with_a(self, how, **named):
        self.log = self.work / "log"
        self.teamctl_is(BAD.format(how=how, log=str(self.log)))
        return self.change(self.NAME, "40", **named)

    def answers(self):
        return [line for line in self.log.read_text().splitlines() if '"answer"' in line]

    def test_a_question_about_something_else_never_reaches_the_finger(self):
        for how in ("other-setting", "other-value", "other-words", "env-silent", "other-team", "other-root", "other-scope", "other-data", "garbage", "silent", "too-old"):
            with self.subTest(how):
                said = self.with_a(how)
                self.assertEqual(list(said[-1]), ["refused"])
                self.assertFalse([line for line in said if "prompt" in line])
                self.assertEqual(self.answers(), [])

    def test_a_value_the_environment_overrules_is_shown_with_the_whole_text(self):
        self.assertIn("wins there", self.with_a("env")[0]["list"])
        self.assertEqual(self.with_a("fine")[0]["list"], "")

    def test_a_changed_sheet_never_reaches_the_finger(self):
        self.assertEqual(list(self.with_a("fine", CHECK_HOW="other-ticket")[-1]), ["refused"])
        self.assertEqual(self.answers(), [])

    def test_without_a_key_or_a_sensor_the_sheet_has_the_command_and_no_touch(self):
        cases = (
            ("no-key", {}, "Touch ID is not set up yet. Set it up in Safety, Touch ID."),
            ("fine", {"CHECK_HOW": "no-sensor"}, "This Mac has no Touch ID sensor ready. Make this change in a terminal:"),
        )
        for how, extra, reason in cases:
            with self.subTest(how):
                said = self.with_a(how, **extra)
                self.assertEqual((said[0]["sensor"], said[0]["command"]), (False, "teamctl config set X 40"))
                self.assertEqual(said[0].get("reason"), reason)
                self.assertFalse([line for line in said if "prompt" in line])
                self.assertEqual(self.answers(), [])

    def test_the_app_never_says_saved_or_refused_when_it_cannot_know(self):
        for how in ("killed", "half", "no-list", "slow-list", "empty-list"):
            with self.subTest(how):
                end = self.with_a(how, CHECK_HOW="short-wait" if how == "slow-list" else "")[-1]
                self.assertEqual(list(end), ["unclear"])
                self.assertNotIn("\x1b", end["unclear"])

    def test_the_signature_is_no_argument(self):
        self.with_a("fine")
        self.assertEqual(self.answers(), [json.dumps(["setting", "touch", "answer", "A" * 22])])


LISTER = """
import json, pathlib, subprocess, sys
root, rest = sys.argv[1], sys.argv[2:]
team = rest[rest.index("--team") + 1] if "--team" in rest else None
work = pathlib.Path({work!r})
def row(id, where, value, source):
    return dict(id=id, section=4, name=id, help=id, where=where, proof=True, slice=1, advanced=False, shown_only=False,
                kind="text", value=value, source=source, default="", takes_effect="", command=None)
if team:
    on = any(json.loads(file.read_text()).get("policy_review_gate") == "on" for file in work.glob("data/state/*/meta.json"))
    rows = [row("review-gate", "team", "on" if on else "off", "own" if on else "default"),
            row("preset", "team", "delivery" if on else "classic", "own")]
    for file in work.glob("data/state/*/agents/lead.json"):
        agent = json.loads(file.read_text())
        if "model" in agent:
            rows.append(row("model", "team", "lead: " + agent["model"], "own"))
    project = dict(root=root, name="shop")
else:
    held = [line for line in pathlib.Path({config!r}).read_text().splitlines()
            if line.startswith("WOLFMUX_CLOCK_REVIEW_REMIND=")]
    value = held[-1].split("=", 1)[1].strip("'\\"") if held else "30"
    rows, project = [row("WOLFMUX_CLOCK_REVIEW_REMIND", "owner", value, "own" if held else "default")], None
print(json.dumps(dict(version=1, team=team, project=project, rows=rows)))
"""


if __name__ == "__main__":
    unittest.main()

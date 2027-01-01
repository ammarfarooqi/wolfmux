"""One signed hire from end to end: the real teamctl from a copied tree, a stand-in agent, a software key."""

import json
import os
import subprocess
import unittest

import settings_case
from settings_case import SettingsCase
import mapact
import touch

STUB = settings_case.REPO / "tests/stub-agent"


class HireEndToEnd(SettingsCase):
    @classmethod
    def setUpClass(cls):
        super().setUpClass()
        # In the copy only: the act is off until it is reviewed.
        rules = cls.tree / "config/wolfmux/map/mapact.py"
        text = rules.read_text()
        off = '"agent-hire": _row("hire", ((1, 10), (10, HOUR))),'
        on = '"agent-hire": _row("hire", ((1, 10), (10, HOUR)), on=True),'
        assert text.count(off) + text.count(on) == 1
        if off in text:
            rules.write_text(text.replace(off, on))

    def setUp(self):
        self.socket = f"wm-hire-{os.getpid()}"
        super().setUp()
        self.addCleanup(subprocess.run, ["tmux", "-L", self.socket, "kill-server"], stderr=subprocess.DEVNULL)
        (self.root / "file.txt").write_text("one\n")
        self.git("add", "-A")
        self.git("-c", "user.name=t", "-c", "user.email=t@example.invalid", "commit", "-qm", "one")
        started = self.teamctl("start", "opus", "--no-attach")
        self.assertEqual(started.returncode, 0, started.stdout + started.stderr)

    def git(self, *words):
        return subprocess.run(["git", "-C", self.root, *words], check=True, stdout=subprocess.PIPE, text=True).stdout

    def environment(self, **extra):
        return super().environment(**{"WOLFMUX_TMUX_SOCKET": self.socket, "WOLFMUX_LAUNCHER_OPUS": str(STUB),
                                      "WOLFMUX_CLAUDE_PROJECTS": str(self.work / "talks"), **extra})

    def hire(self, role):
        listed = subprocess.run(["/usr/bin/python3", "-I", "-B", self.tree / "config/wolfmux/map/teamact.py", "projects",
                                 self.data], stdout=subprocess.PIPE, text=True, check=True)
        project = next(one["id"] for one in json.loads(listed.stdout) if one["root"] == str(self.root))
        wish = {"role": role, "model": "opus", "about": "Lays stones", "briefing": "Build it well."}
        done = self.teamctl("map", "act", "ask", "agent-hire",
                            given=json.dumps({"project": project, "team": "default", "wish": wish}))
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
        asked = json.loads(done.stdout)
        signature = self.key.sign("\n".join([
            mapact.PURPOSE, "v1", f"data {asked['data']}", f"request {asked['id']}", f"digest {touch.digest(asked['body'])}",
            f"number {asked['number']}", f"ends {asked['ends']}", ""]).encode()) + "\n"
        answer = self.teamctl("map", "act", "answer", asked["id"], given=signature)
        told = self.teamctl("map", "act", "state", asked["id"])
        return json.loads(asked["body"]), answer, json.loads(told.stdout)["state"]

    def test_a_signed_hire_starts_the_agent(self):
        body, answer, state = self.hire("mason")
        self.assertIn(f"Project {self.root.name}, in {self.root}.", body["text"])
        self.assertEqual((answer.returncode, state), (0, "done"), answer.stdout + answer.stderr)
        self.assertIn("mason is running.", answer.stdout)

    def test_a_spawn_that_dies_after_the_worktree_is_partly_and_names_it(self):
        hook = self.root / ".git/hooks/post-checkout"
        hook.parent.mkdir(exist_ok=True)
        hook.write_text("#!/bin/sh\nexit 1\n")
        hook.chmod(0o755)
        _, answer, state = self.hire("mason")
        self.assertEqual(state, "partly", answer.stdout + answer.stderr)
        self.assertIn("Left behind: the folder ", answer.stdout)


if __name__ == "__main__":
    unittest.main(verbosity=2)

#!/usr/bin/env python3
"""The real map server and the real page: after a login change what the old login read leaves Activity, and the page
says in words what the server found out about the accounts.

github-login-page.cjs and github-accounts-page.cjs work the page; this side changes the settings and what GitHub "says". Only gh is a
stand-in, and a round of questions comes every second instead of every minute.
"""

import json
import os
from pathlib import Path
import select
import shutil
import subprocess
import sys
from time import time
import unittest

from test_github import DAY, FAKE_GH, OTHER_TOKEN, SHOP, TOKEN, Case, answer, pull, rollup

HERE = Path(__file__).resolve().parent
BROWSER = os.environ.get("WOLFMUX_PREVIEW_CHROMIUM") and shutil.which("node")
TITLES = {"one": "Old login title", "two": "New login title"}
NUMBERS = {"one": 11, "two": 22}
TOKENS = {"one": TOKEN, "two": OTHER_TOKEN}
# The real program, with the stand-in in place of the fixed gh path.
SERVER = """
import sys
import github
github._fixed_tool, github.ROUND_SECONDS = (lambda name: {gh!r}), 1
import server
sys.exit(server.main())
"""


@unittest.skipUnless(BROWSER, "set WOLFMUX_PREVIEW_CHROMIUM, and NODE_PATH to a folder with playwright")
class LoginPageTests(Case):
    def setUp(self):
        super().setUp()
        # Each login gets its own answer, as GitHub would give it.
        own_answer = '"answers" / os.environ["GH_TOKEN"] /'
        self.assertIn('"answers" /', FAKE_GH)
        self.gh.write_text(FAKE_GH.replace('"answers" /', own_answer).format(python=sys.executable, root=str(self.root)))
        self.logins(TOKENS)
        folder = self.clone()
        self.oid = self.commit(folder, at=int(time()) - DAY)
        agents = self.root / "data/state/demo-1/teams/web/agents"
        agents.mkdir(parents=True)
        (agents / "alpha.json").write_text(json.dumps({"role": "alpha", "kind": "worker", "workdir": str(folder)}))
        teamctl = self.root / "teamctl"
        teamctl.write_text("#!/bin/sh\nexit 1\n")
        teamctl.chmod(0o755)
        for login in TOKENS:
            self.github_says(login, "quiet")
        self.settings("one")

    def github_says(self, login, what):
        if what == "expired":
            return self.gives(login, json.dumps({"message": "Bad credentials", "status": "401"}), 1)
        if what == "none":
            return self.gives(login, json.dumps({"data": {"repository": None}, "errors": [{"type": "NOT_FOUND"}]}), 1)
        facts = {"quiet": {}, "failed": {"checks": rollup({"FAILURE": 1})},
                 "conflict": {"checks": rollup({"FAILURE": 1}), "mergeable": "CONFLICTING"}}[what]
        out = answer([pull(NUMBERS[login], self.oid, title=TITLES[login], **facts)], reset=int(time()) + 1800)
        self.gives(login, out, 0)

    def gives(self, login, out, code):
        path = self.root / "answers" / TOKENS[login] / SHOP.replace("/", "+")
        path.parent.mkdir(exist_ok=True)
        # In one step: the stand-in may be reading it.
        path.with_suffix(".new").write_text(json.dumps({"out": out, "code": code}))
        path.with_suffix(".new").replace(path)

    def settings(self, login):
        text = {"off": "WOLFMUX_MAP_GITHUB=off\n", "default": "#WOLFMUX_MAP_GITHUB=on\n",
                "broken": "WOLFMUX_MAP_GITHUB=yes\n"}.get(
                    login, f"WOLFMUX_MAP_GITHUB=on\nWOLFMUX_MAP_GITHUB_LOGINS={SHOP}={login}\n")
        new = self.root / "config.new"
        new.write_text(text)
        new.replace(self.config)

    def accounts(self, which):
        self.logins(TOKENS if which == "all" else {})

    def line(self, process, seconds):
        self.assertTrue(select.select([process.stdout], [], [], seconds)[0], "no answer in time")
        return process.stdout.readline().strip()

    def start(self, *words, **more):
        process = subprocess.Popen(words, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, **more)

        def end():
            if process.poll() is None:
                process.terminate()
            process.communicate(timeout=10)

        self.addCleanup(end)
        return process

    def trial(self, theme, script="github-login-page.cjs"):
        server = self.start(
            sys.executable, "-B", "-c", SERVER.format(gh=str(self.gh)), "--no-open", "--socket", "wolfmux-map-test-none",
            "--", str(self.root / "data"), str(self.root / "teamctl"),
            env={"PATH": os.environ["PATH"], "HOME": str(self.root), "WOLFMUX_HOME": str(self.root),
                 "PYTHONPATH": os.environ["PYTHONPATH"]})
        url = self.line(server, 20)
        self.assertTrue(url.startswith("http://127.0.0.1:"), url)
        page = self.start(BROWSER, str(HERE / script), url, theme, stdin=subprocess.PIPE)
        while (said := self.line(page, 60)).startswith("do "):
            _, what, *words = said.split()
            {"says": self.github_says, "settings": self.settings, "accounts": self.accounts}[what](*words)
            page.stdin.write("done\n")
            page.stdin.flush()
        self.assertEqual(said, "passed", "" if said else page.stderr.read())

    def test_archipelago(self):
        self.trial("archipelago")

    def test_islands(self):
        self.trial("islands")

    def accounts_trial(self, theme):
        self.github_says("one", "none")
        self.settings("default")
        self.trial(theme, "github-accounts-page.cjs")

    def test_accounts_archipelago(self):
        self.accounts_trial("archipelago")

    def test_accounts_islands(self):
        self.accounts_trial("islands")


if __name__ == "__main__":
    unittest.main()

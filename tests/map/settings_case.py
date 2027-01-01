"""The fixture for the settings tests: the real teamctl from a COPY of the tree, a made-up project and
software keys. Only the copy gets a made-up process table; the product has no such seam."""

import json
import os
from pathlib import Path
import shutil
import subprocess
from tempfile import mkdtemp
import unittest

from key_place import KeyPlace
from test_touch import Key
import touch

REPO = Path(__file__).resolve().parents[2]
APP = "@ME@ 60 {uid} ?? bash bash teamctl\n60 1 {uid} ?? Wolfmux /Applications/Wolfmux.app/Contents/MacOS/Wolfmux\n1 0 0 ?? launchd launchd\n"
AGENT = "@ME@ 60 {uid} ?? bash bash teamctl\n60 1 {uid} ?? claude /opt/claude\n1 0 0 ?? launchd launchd\n"
TERMINAL = "@ME@ 60 {uid} ttys009 bash bash teamctl\n60 1 0 ttys009 login /usr/bin/login -fpl me\n1 0 0 ?? launchd launchd\n"
SEAM = """
# --- appended to this COPY by tests/map/settings_case.py ---
_op_ps_table() { /usr/bin/sed "s/@ME@/$$/" "%(work)s/table"; }
_op_pane_pids() { :; }
_op_pane_ttys() { :; }
_op_agent_panes() { :; }
_op_ssh_loopback() { return 1; }
_op_tty() { printf '%%s\\n' "%(work)s/tty"; }
_op_stdin_is() { :; }
_op_word() { printf 'kqzvmx'; }
"""


class SettingsCase(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.base = Path(mkdtemp(prefix="wm-set.", dir="/tmp")).resolve()
        cls.addClassCleanup(shutil.rmtree, cls.base, ignore_errors=True)
        cls.tree = cls.base / "tree"
        for part in ("bin", "config"):
            shutil.copytree(REPO / part, cls.tree / part, symlinks=True)
        with open(cls.tree / "config/wolfmux/lib/operator.sh", "a") as module:
            module.write(SEAM % {"work": cls.base})
        cls.place = KeyPlace(cls.base).use().use_in(cls.tree)
        cls.key = Key(cls.base)
        cls.foreign = Key(cls.base, "foreign")

    def setUp(self):
        self.work = Path(mkdtemp(dir=self.base))
        self.data = self.work / "data"
        self.root = self.project("shop")
        self.stand("app")
        (self.base / "tty").write_text("kqzvmx\n")
        (self.data / "map").mkdir(mode=0o700)
        self.place.store(self.key.public)

    # --- the made-up machine ---
    def stand(self, where):
        table = {"app": APP, "agent": AGENT, "terminal": TERMINAL}[where]
        (self.base / "table").write_text(table.format(uid=os.getuid()))

    def project(self, name, teams=("default",)):
        root = self.work / name
        root.mkdir()
        subprocess.run(["git", "init", "-q", root], check=True)
        state = self.state(root)
        state.mkdir(parents=True)
        (state / "store").write_text("native\n")
        for team in teams:
            folder = state if team == "default" else state / "teams" / team
            folder.mkdir(parents=True, exist_ok=True)
            (folder / "meta.json").write_text(json.dumps({"root": str(root), "team": team}))
        return root

    def state(self, root):
        said = subprocess.run(["/bin/bash", "-c", '. "$WOLFMUX_HOME/lib/provider-env.sh"; . "$WOLFMUX_HOME/lib/common.sh"; project_key "$1"',
                               "key", root], env=self.environment(), stdout=subprocess.PIPE, text=True, check=True)
        return self.data / "state" / said.stdout.strip()

    def environment(self, **extra):
        home = self.work / "home"
        home.mkdir(exist_ok=True)
        return {"PATH": os.environ["PATH"], "HOME": str(home), "TMPDIR": str(self.work), "WOLFMUX_DATA": str(self.data),
                "WOLFMUX_HOME": str(self.tree / "config/wolfmux"), "WOLFMUX_PROVIDERS": "",
                "WOLFMUX_TMUX_SOCKET": f"wm-set-{os.getpid()}", **extra}

    # --- the app's part ---
    def teamctl(self, *arguments, given="", root=None, shell=(), **extra):
        return subprocess.run([*shell, self.tree / "bin/teamctl", *arguments], input=given, cwd=root or self.root, text=True,
                              env=self.environment(**extra), stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=120)

    def ask(self, scope, name, value, **named):
        done = self.teamctl("setting", "touch", "ask", scope, name, value, **named)
        self.assertEqual(done.returncode, 0, done.stderr)
        return json.loads(done.stdout)

    @staticmethod
    def message(asked, make=touch.settings_message, **changed):
        asked = {**asked, **changed}
        return make(asked["data"], asked["id"], touch.digest(asked["body"]), asked["number"], asked["ends"])

    def answer(self, asked, signature=None, **named):
        signature = signature or self.key.sign(self.message(asked))
        return self.teamctl("setting", "touch", "answer", asked["id"], given=signature + "\n", **named)

    def question(self, asked):
        return self.data / "map/touch" / f"change-{asked['id']}.json"

    # --- what came of it ---
    def meta(self, root=None, team="default"):
        state = self.state(root or self.root)
        folder = state if team == "default" else state / "teams" / team
        return json.loads((folder / "meta.json").read_text())

    def policy(self, root=None):
        file = self.state(root or self.root) / "policy.json"
        return json.loads(file.read_text()) if file.exists() else {}

    def record(self):
        return touch.changes(self.data)

    def assertRefused(self, done, *said, code=77):
        self.assertEqual(done.returncode, code, done.stdout + done.stderr)
        for part in said:
            self.assertIn(part, done.stderr)

import json
import os
import tempfile
import time
import unittest
from unittest import mock
from hashlib import sha256
from pathlib import Path

import hire as hire_module
from hire import MapHire

READ = {"models": [{"key": "sonnet", "id": "x", "label": "Sonnet"}], "routes": [], "roles": ["lead"],
        "permission": "skip", "lead_running": True}


class Feed:
    def __init__(self, data_dir, teamctl, records):
        self.data_dir, self.teamctl, self._records = data_dir, teamctl, records

    def project_stores(self):
        return self._records


class HireTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        base = Path(self.tmp.name)
        self.root = base / "work"
        self.root.mkdir()
        self.project = base / f"work-{sha256(str(self.root).encode()).hexdigest()[:6]}"
        (self.project / "teams" / "garden").mkdir(parents=True)
        (self.project / "teams" / "garden" / "meta.json").write_text(json.dumps({"root": str(self.root)}))
        # As the feed lists them: every project, with agents or without.
        self.records = {self.project.name: self.project / "store.db"}
        self.data = base / "data"
        self.log = base / "log"

    def hire(self, output=None, code=0):
        fake = Path(self.tmp.name) / "teamctl"
        fake.write_text(
            "#!/bin/sh\n"
            f'printf "%s|%s|%s\\n" "$*" "$WOLFMUX_ROOT" "$TEAM_ROLE" >> {self.log}\n'
            f"printf '%s' '{json.dumps(READ) if output is None else output}'\nexit {code}\n")
        fake.chmod(0o755)
        return MapHire(Feed(self.data, str(fake), self.records))

    def ask(self, hire, query):
        status, body = hire.response(query)
        return status, json.loads(body)

    def test_reads_the_team_and_adds_the_templates(self):
        os.environ["TEAM_ROLE"] = "lead"
        self.addCleanup(os.environ.pop, "TEAM_ROLE")
        status, body = self.ask(self.hire(), f"project={self.project.name}&team=garden")
        self.assertEqual(status, 200)
        self.assertEqual(body["roles"], ["lead"])
        self.assertEqual(body["templates"][0]["kind"], "builder")
        # The team is named, the project's folder is given, and no agent role leaks in.
        self.assertEqual(self.log.read_text(), f"--team garden _map-hire-read|{self.root}|\n")
        self.assertNotIn(str(self.root), json.dumps(body))

    def test_unknown_team_or_bad_query_never_runs_anything(self):
        hire = self.hire()
        for query in ["", "project=x&team=garden", f"project={self.project.name}&team=--x",
                      f"project={self.project.name}&team=garden&team=other"]:
            status, _ = self.ask(hire, query)
            self.assertIn(status, (400, 404), query)
        self.assertFalse(self.log.exists())

    def test_a_team_that_is_not_there_is_404_and_runs_nothing(self):
        status, _ = self.ask(self.hire(), f"project={self.project.name}&team=nobody")
        self.assertEqual(status, 404)
        self.assertFalse(self.log.exists())

    def test_a_timeout_leaves_no_process_behind_even_in_its_own_group(self):
        pid_file = Path(self.tmp.name) / "probe"
        hire = self.hire()
        # Like routing's sign-in probe (lib/checks.sh): a child in a process group of its own.
        Path(hire._feed.teamctl).write_text(
            "#!/bin/sh\n"
            f"/usr/bin/perl -e 'setpgrp(0,0); open F, \">\", \"{pid_file}\"; print F $$; close F; sleep 30' &\n"
            "wait\n")
        with mock.patch.object(hire_module, "READ_SECONDS", 2):
            status, _ = self.ask(hire, f"project={self.project.name}&team=garden")
        self.assertEqual(status, 502)
        pid = int(pid_file.read_text())
        for _ in range(100):
            try:
                os.kill(pid, 0)
            except ProcessLookupError:
                return
            time.sleep(0.05)
        os.kill(pid, 9)
        self.fail("the probe is still running")

    def test_a_read_that_fails_is_not_known(self):
        query = f"project={self.project.name}&team=garden"
        for hire in [self.hire(code=1), self.hire(output="not json"), self.hire(output="[]")]:
            status, body = self.ask(hire, query)
            self.assertEqual((status, body), (502, {"why": "not-known"}))


if __name__ == "__main__":
    unittest.main()

"""What the form "New team" can offer, through the real handler with a stand-in teamctl."""

import http.client
import json
import sys
import tempfile
import unittest
from pathlib import Path
from threading import Thread

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "config/wolfmux/map"))
import team_options
from server import KEY_HEADER, MapServer

GOOD = {
    "projects": [{"id": "p1", "name": "<b>shop</b>", "root": "/private/place"}],
    "models": [{"key": "opus", "name": "Opus"}],
    "default": "opus",
}


class Options(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory(prefix="wolfmux-options-test-")
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name)
        self.command = self.folder / "teamctl"
        self.command.write_text(
            '#!/bin/sh\nhere="$(dirname "$0")"\n'
            'echo "$WOLFMUX_DATA $*" >> "$here/calls"\ncat "$here/said"\nexit "$(cat "$here/code")"\n')
        self.command.chmod(0o755)
        self.says(json.dumps(GOOD))
        self.server = MapServer(0, None, {})
        self.server.team_options = team_options.TeamOptions("/data", str(self.command))
        thread = Thread(target=self.server.serve_forever)
        thread.start()
        self.addCleanup(self.server.server_close)
        self.addCleanup(thread.join)
        self.addCleanup(self.server.shutdown)

    def says(self, text, code=0):
        (self.folder / "said").write_text(text)
        (self.folder / "code").write_text(str(code))

    def calls(self):
        return (self.folder / "calls").read_text().splitlines()

    def get(self, key=True, method="GET"):
        connection = http.client.HTTPConnection("127.0.0.1", self.server.server_port, timeout=5)
        try:
            connection.request(method, "/api/team-options", headers={KEY_HEADER: self.server.key} if key else {})
            answer = connection.getresponse()
            return answer.status, answer.read()
        finally:
            connection.close()

    def test_gives_only_the_names_the_form_needs(self):
        status, body = self.get()
        self.assertEqual(status, 200)
        self.assertEqual(json.loads(body), {**GOOD, "projects": [{"id": "p1", "name": "<b>shop</b>"}]})
        self.assertEqual(self.calls(), ["/data map team options"])

    def test_needs_the_key_and_runs_nothing_without_it(self):
        self.assertEqual(self.get(key=False)[0], 403)
        self.assertFalse((self.folder / "calls").exists())

    def test_is_read_only(self):
        self.assertNotEqual(self.get(method="POST")[0], 200)
        self.assertFalse((self.folder / "calls").exists())

    def test_asks_teamctl_once_while_the_answer_is_fresh(self):
        self.get()
        self.get()
        self.assertEqual(len(self.calls()), 1)

    def test_an_answer_that_cannot_be_read_is_an_error_and_not_an_empty_list(self):
        for text, code in (("", 0), ("no json", 0), ("[]", 0), ("{}", 0), (json.dumps(GOOD), 1),
                           (json.dumps({**GOOD, "projects": None}), 0),
                           (json.dumps({**GOOD, "projects": [{"id": "p1", "name": 5}]}), 0),
                           (json.dumps({**GOOD, "models": ["opus"]}), 0)):
            with self.subTest(text=text, code=code):
                self.says(text, code)
                self.assertEqual(self.get()[0], 503)

    def test_an_old_answer_is_not_shown_after_a_failure(self):
        self.assertEqual(self.get()[0], 200)
        self.says("", 1)
        self.server.team_options._until = 0.0
        self.assertEqual(self.get()[0], 503)

    def test_no_project_is_a_good_answer(self):
        self.says(json.dumps({**GOOD, "projects": []}))
        self.assertEqual(json.loads(self.get()[1])["projects"], [])

    def test_a_default_that_is_not_offered_is_left_out(self):
        self.says(json.dumps({**GOOD, "default": "other"}))
        self.assertIsNone(json.loads(self.get()[1])["default"])

    def test_a_server_without_options_says_so(self):
        self.server.team_options = None
        self.assertEqual(self.get()[0], 503)


if __name__ == "__main__":
    unittest.main()

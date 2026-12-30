#!/bin/bash
# The live view of one agent's screen: whose screen it is, what is never shown, and what is left behind.
# Everything runs on a throwaway data folder and a private terminal server in a private socket folder.
set -eu

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
exec python3 -B - "$REPO/config/wolfmux/map" "$@" <<'PY'
import contextlib
import http.client
import io
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from threading import Thread
import time
import unittest
from unittest.mock import patch
from urllib.parse import urlencode

sys.path.insert(0, sys.argv.pop(1))
import live
from feed import Feed
from server import KEY_HEADER, MapServer

REAL_TMUX = live.TMUX or shutil.which("tmux")
STARTED = "Tue Dec 29 10:00:00 2026"
PROJECT = "harbor-0a1b2c"
MARKER = "SCREEN-MARKER-7391"
SOCKET = "map-live-test"
NOT_FOUND = (404, {"error": "Not Found"})
BUSY = (503, {"error": "Service Unavailable"})
PRIVATE = (403, {"why": "private"})


# macOS checks every new program at its first start, for half a second or more. So one program stands
# in for both tools in all tests, and each test gives it a text to run.
TOOLS = tempfile.TemporaryDirectory(prefix="map-live-tools.")
FAKE = os.path.join(TOOLS.name, "fake.sh")
Path(FAKE).write_text('''#!/bin/sh
case "$1" in
  warm) exit ;;
  -o) . "$TMUX_TMPDIR/ps" ;;
  *) . "$TMUX_TMPDIR/terminal" ;;
esac
''')
os.chmod(FAKE, 0o755)
subprocess.run([FAKE, "warm"], check=True)


class Case(unittest.TestCase):
    def setUp(self):
        self.root = Path(tempfile.mkdtemp(prefix="map-live.")).resolve()
        self.addCleanup(shutil.rmtree, self.root, ignore_errors=True)
        self.data = self.root / "data"
        self.project = self.data / "state" / PROJECT
        (self.project / "agents").mkdir(parents=True)
        # The private folder decides where -L looks, so no other server can be reached.
        self.patch(patch.dict(os.environ, {"TMUX_TMPDIR": str(self.root), "WOLFMUX_TMUX_SOCKET": SOCKET}))
        os.environ.pop("TMUX", None)

    def patch(self, patcher):
        patcher.start()
        self.addCleanup(patcher.stop)

    def record(self, role="reader", team="default", **fields):
        folder = self.project if team == "default" else self.project / "teams" / team
        (folder / "agents").mkdir(parents=True, exist_ok=True)
        record = {"role": role, "kind": "lead" if role == "lead" else "worker", "family": "opus",
                  "pane_id": "%1", "pane_pid": "4242", "pane_started": STARTED, "state": "running", **fields}
        (folder / "agents" / f"{role}.json").write_text(json.dumps(record))
        return f"{PROJECT}/{team}/{role}"

    def fakes(self, body="printf '4242|%%1\\nhello\\n'\n", started=STARTED):
        self.calls = self.root / "calls"
        (self.root / "terminal").write_text(f"printf '%s\\n' \"$@\" >> '{self.calls}'\n" + body)
        self.patch(patch.object(live, "TMUX", FAKE))
        self.fake_ps(started)

    def fake_ps(self, started):
        (self.root / "ps").write_text(f"echo \"$LC_ALL $*\" > '{self.root}/asked'\necho '{started}'\n")
        self.patch(patch.object(live, "PS", FAKE))

    def serve(self):
        self.feed = Feed(str(self.data), "/usr/bin/false")
        self.addCleanup(self.feed.close)
        self.httpd = MapServer(0, self.feed, {})
        self.addCleanup(self.httpd.server_close)
        thread = Thread(target=self.httpd.serve_forever, kwargs={"poll_interval": 0.05}, daemon=True)
        thread.start()
        self.addCleanup(self.httpd.shutdown)

    def raw(self, path, method="GET", key=True, headers=None):
        connection = http.client.HTTPConnection("127.0.0.1", self.httpd.server_port, timeout=10)
        try:
            sent = {KEY_HEADER: self.httpd.key} if key else {}
            connection.request(method, path, headers={**sent, **(headers or {})})
            response = connection.getresponse()
            return response.status, response.read(), response
        finally:
            connection.close()

    def view(self, agent_id):
        status, body, _ = self.raw("/api/live?" + urlencode({"agent": agent_id}))
        return status, json.loads(body)

    def one(self, **fields):
        agent_id = self.record(**fields)
        self.serve()
        return self.view(agent_id)


class Proof(Case):
    def test_an_answer_has_the_agreed_shape_and_the_exact_command(self):
        self.fakes()
        agent_id = self.record()
        self.serve()
        status, body, response = self.raw("/api/live?" + urlencode({"agent": agent_id}))
        answer = json.loads(body)
        self.assertEqual((status, set(answer)), (200, {"agent", "at", "lines", "cut"}))
        self.assertEqual((answer["agent"], answer["lines"], answer["cut"]), (agent_id, ["hello"], False))
        self.assertEqual(response.getheader("Cache-Control"), "no-store")
        self.assertEqual(self.calls.read_text().splitlines(), [
            "-L", SOCKET, "display-message", "-p", "-t", "%1", "#{pane_pid}|#{pane_id}",
            ";", "capture-pane", "-p", "-t", "%1"])
        self.assertEqual((self.root / "asked").read_text(), "C -o lstart= -p 4242\n")

    def test_the_guards_of_the_other_routes_hold(self):
        self.fakes()
        path = "/api/live?" + urlencode({"agent": self.record()})
        self.serve()
        self.assertEqual(self.raw(path, key=False)[0], 403)
        self.assertEqual(self.raw(path, headers={"Host": "foreign.example"})[0], 403)
        self.assertEqual(self.raw(path, headers={"Sec-Fetch-Site": "same-site"})[0], 403)
        self.assertEqual(self.raw(path, method="POST")[0], 405)
        for query in ("", "?agent=", path[path.index("?"):] + "&agent=b"):
            status, body, _ = self.raw("/api/live" + query)
            self.assertEqual((status, json.loads(body)), (400, {"error": "Bad Request"}))
        for absent in ("reader", f"{PROJECT}/default/READER", f"{PROJECT}/default/../default/reader"):
            self.assertEqual(self.view(absent), NOT_FOUND)
        self.assertFalse(self.calls.exists())

    def test_a_record_that_proves_nothing_starts_no_read(self):
        self.fakes()
        bad = [{"pane_id": value} for value in ("", "1", "%", "%1;x", "%1\n", "%1234567890", "=main", None)]
        bad += [{"pane_pid": value} for value in ("", "-1", "42 ", "1234567890", None, 4242)]
        bad += [{"pane_started": ""}, {"pane_started": None}, {"state": "stopped"}, {"state": None}]
        agents = [self.record(f"r{index}", **fields) for index, fields in enumerate(bad)]
        self.serve()
        for agent_id, fields in zip(agents, bad):
            with self.subTest(fields):
                self.assertEqual(self.view(agent_id), NOT_FOUND)
        self.assertFalse(self.calls.exists())

    def test_two_records_of_one_name_are_nobody(self):
        self.fakes()
        agent_id = self.record()
        shutil.copy(self.project / "agents/reader.json", self.project / "agents/other.json")
        self.serve()
        self.assertEqual(self.view(agent_id), NOT_FOUND)

    def test_a_failing_dashboard_does_not_keep_old_panes(self):
        self.fakes()
        agent_id = self.record(pane_pid="1111")
        self.serve()
        self.assertEqual(self.view(agent_id), NOT_FOUND)
        self.record()
        self.feed._last_good_snapshot = self.feed._cache
        self.feed._collect()
        self.assertEqual(self.view(agent_id)[0], 200)

    def test_wrong_process(self):
        self.fakes(f"printf '4243|%%1\\n{MARKER}\\n'\n")
        self.assertEqual(self.one(), NOT_FOUND)

    def test_wrong_pane(self):
        self.fakes(f"printf '4242|%%2\\n{MARKER}\\n'\n")
        self.assertEqual(self.one(), NOT_FOUND)

    def test_wrong_start_time(self):
        self.fakes(started="Tue Dec 29 10:00:01 2026")
        self.assertEqual(self.one(), NOT_FOUND)

    def test_ended_process(self):
        self.fakes(started="")
        self.assertEqual(self.one(), NOT_FOUND)

    def test_failed_read(self):
        self.fakes(f"printf '4242|%%1\\n{MARKER}\\n'\nexit 1\n")
        self.assertEqual(self.one(), NOT_FOUND)


class Memory(Case):
    """The memory lead's screen."""

    def allowed(self):
        (self.project / "settings").mkdir(exist_ok=True)
        (self.project / "settings/lead.json").write_text("{}")
        (self.project / "policy.json").write_text('{"policy_team_memory": "off"}')

    def check(self, expected, **fields):
        self.fakes()
        result = self.one(role="lead", **fields)
        if expected == 200:
            self.assertEqual(result[0], 200)
        else:
            self.assertEqual(result, expected)
            self.assertFalse(self.calls.exists(), "the terminal was asked")

    def test_a_lead_without_memory_is_shown(self):
        self.allowed()
        self.check(200)

    def test_a_lead_is_shown_when_another_team_has_the_memory(self):
        self.allowed()
        (self.project / "policy.json").write_text('{"policy_team_memory": "other"}')
        self.check(200)

    def test_policy_names_the_team(self):
        self.allowed()
        (self.project / "policy.json").write_text('{"policy_team_memory": "default"}')
        self.check(PRIVATE)

    def test_started_with_memory(self):
        self.allowed()
        (self.project / "settings/lead.json").write_text('{"autoMemoryDirectory": "/x"}')
        self.check(PRIVATE)

    def test_named_team(self):
        (self.project / "policy.json").write_text('{"policy_team_memory": "dock"}')
        self.fakes()
        lead, worker = self.record("lead", "dock", pane_pid="4243"), self.record("reader", "dock")
        self.serve()
        self.assertEqual(self.view(lead), PRIVATE)
        self.assertEqual(self.view(worker)[0], 200)

    def test_another_record_does_not_open_the_same_screen(self):
        self.fakes()
        self.allowed()
        (self.project / "policy.json").write_text('{"policy_team_memory": "default"}')
        self.record("lead")
        same, other = self.record("same"), self.record("other", pane_pid="4243")
        self.serve()
        self.assertEqual(self.view(same), PRIVATE)
        self.assertFalse(self.calls.exists())
        self.assertEqual(self.view(other), NOT_FOUND)
        self.assertTrue(self.calls.exists())

    def test_what_cannot_be_decided_is_private(self):
        self.allowed()
        self.fakes()
        lead = self.record("lead")
        self.serve()
        self.assertEqual(self.view(lead)[0], 200)
        self.calls.unlink()
        # The index still says "not private": the server looks again at each request.
        for name in ("policy.json", "settings/lead.json"):
            path = self.project / name
            good = path.read_text()
            for bad in ("", "{", "[]", "\udcff"):
                with self.subTest(name=name, bad=bad):
                    path.write_bytes(bad.encode("utf-8", "surrogateescape"))
                    self.assertEqual(self.view(lead), PRIVATE)
            path.unlink()
            path.symlink_to(self.root / "absent")
            self.assertEqual(self.view(lead), PRIVATE)
            path.unlink()
            path.write_text(good)
        (self.project / "policy.json").write_text('{"policy_team_memory": ["default"]}')
        self.assertEqual(self.view(lead), PRIVATE)
        (self.project / "policy.json").unlink()  # No policy file: the memory is off.
        self.assertEqual(self.view(lead)[0], 200)
        self.calls.unlink()
        (self.project / "settings/lead.json").unlink()
        self.assertEqual(self.view(lead), PRIVATE)
        self.assertFalse(self.calls.exists())

    def test_a_codex_lead_has_no_settings_file(self):
        self.check(200, family="codex")


class Text(Case):
    def test_only_plain_text_is_left(self):
        hostile = "a\x1b[31mb\x07\r\x00\x7f\x9b\u202ec\u2066\u200b\ufeff\ue000\U000e0041d é 港 🚢"
        lines, cut = live.clean_lines(hostile.encode() + b"\xff\n\nend\n")
        self.assertEqual((lines, cut), (["a[31mbcd é 港 🚢\ufffd", "", "end"], False))

    def test_tabs_become_spaces(self):
        lines, cut = live.clean_lines(b"a\tb\n\tc\x1b\x07\td\n")
        self.assertEqual((lines[0], cut), ("a       b", False))
        self.assertRegex(lines[1], r"^ {8}c +d$")
        began = time.monotonic()
        lines, cut = live.clean_lines(b"\t" * live.READ_BYTES)
        self.assertEqual((lines, cut), ([" " * 400], True))
        self.assertLess(time.monotonic() - began, 2)

    def test_limits(self):
        lines, cut = live.clean_lines("".join(f"{n}\n" for n in range(300)).encode())
        self.assertEqual((len(lines), lines[-1], cut), (200, "299", True))
        lines, cut = live.clean_lines(b"x" * 400 + b"\n" + b"y" * 401 + b"\n")
        self.assertEqual(([len(line) for line in lines], cut), ([400, 400], True))
        lines, cut = live.clean_lines(("港" * 400 + "\n").encode() * 200)
        size = sum(len(line.encode()) + 1 for line in lines)
        self.assertTrue(cut and 60 * 1024 < size <= 64 * 1024)
        self.assertEqual(live.clean_lines(b"")[0], [])

    def test_endless_output_is_stopped(self):
        self.fakes("printf '4242|%%1\\n'\nexec yes\n")
        began = time.monotonic()
        status, answer = self.one()
        self.assertEqual((status, answer["cut"], len(answer["lines"])), (200, True, 200))
        self.assertLess(time.monotonic() - began, 3)


class Limits(Case):
    def assert_gone(self, pid):
        for _ in range(50):
            try:
                os.kill(pid, 0)
            except ProcessLookupError:
                return
            time.sleep(0.02)
        self.fail("a child of a read is still running")

    def test_a_hung_read_ends_and_nobody_waits_for_it(self):
        child = self.root / "child"
        self.fakes(f"sleep 30 &\necho $! >> '{child}'\nwait\n")
        first, second, third = (self.record(role) for role in ("one", "two", "three"))
        self.serve()
        results = []
        began = time.monotonic()
        readers = [Thread(target=lambda name=name: results.append((self.view(name), time.monotonic() - began)))
                   for name in (first, second)]
        for reader in readers:
            reader.start()
        while len(self.httpd.live._reading) < 2 and time.monotonic() - began < 0.9:
            time.sleep(0.01)
        for name in (first, third):
            asked = time.monotonic()
            self.assertEqual(self.view(name), BUSY)
            self.assertLess(time.monotonic() - asked, 0.4, "a refused request waited")
        for reader in readers:
            reader.join()
        self.assertEqual([result for result, _ in results], [BUSY, BUSY])
        self.assertTrue(all(0.9 < seconds < 2.5 for _, seconds in results), results)
        self.assertFalse(self.httpd.live._reading or self.httpd.live._processes)
        for pid in child.read_text().split():
            self.assert_gone(int(pid))

    def test_one_agent_is_read_once_at_a_time(self):
        self.fakes("sleep 0.6\nprintf '4242|%%1\\nhello\\n'\n")
        agent_id = self.record()
        self.serve()
        results = []
        reader = Thread(target=lambda: results.append(self.view(agent_id)))
        reader.start()
        while not self.httpd.live._reading:
            time.sleep(0.01)
        self.assertEqual(self.view(agent_id), BUSY)
        reader.join()
        self.assertEqual(results[0][0], 200)
        self.assertEqual(self.view(agent_id)[0], 200)

    def test_the_end_of_the_server_ends_a_read(self):
        self.fakes("exec sleep 30\n")
        agent_id = self.record()
        self.serve()
        results = []
        with patch.object(live, "READ_SECONDS", 20):
            reader = Thread(target=lambda: results.append(self.view(agent_id)))
            reader.start()
            while not self.httpd.live._processes:
                time.sleep(0.01)
            self.httpd.live.close()
            reader.join(5)
        self.assertEqual(results, [NOT_FOUND])
        if self.calls.exists():  # The end may come before the stand-in wrote it.
            self.calls.unlink()
        self.assertEqual(self.view(agent_id), BUSY)
        self.assertFalse(self.calls.exists(), "a read began after the end")

    def test_a_process_that_exits_takes_its_read_along(self):
        child = self.root / "child"
        self.fakes(f"echo $$ > '{child}.new'\nmv '{child}.new' '{child}'\nexec sleep 30\n")
        self.record()
        program = """
import os, sys, time
from threading import Thread
sys.path.insert(0, sys.argv[1])
import live
from feed import Feed
live.TMUX, live.READ_SECONDS = sys.argv[2], 20
screens = live.LiveScreens(Feed(sys.argv[3], "/usr/bin/false"))
Thread(target=screens.request, args=(sys.argv[4],), daemon=True).start()
while not os.path.exists(sys.argv[5]):
    time.sleep(0.01)
"""
        subprocess.run([sys.executable, "-B", "-c", program, sys.path[0], FAKE, str(self.data),
                        f"{PROJECT}/default/reader", str(child)], check=True, timeout=10)
        self.assert_gone(int(child.read_text()))

    def test_one_limit_for_both_commands(self):
        self.fakes("sleep 0.6\nprintf '4242|%%1\\nhello\\n'\n")
        (self.root / "ps").write_text("exec sleep 30\n")
        began = time.monotonic()
        self.assertEqual(self.one(), BUSY)
        self.assertLess(time.monotonic() - began, 1.5)

    def test_a_view_does_not_extend_the_life_of_the_server(self):
        self.fakes()
        agent_id = self.record()
        self.serve()
        before = self.httpd._last_api
        self.assertEqual(self.view(agent_id)[0], 200)
        self.assertEqual(self.httpd._last_api, before)
        self.raw("/api/snapshot")
        self.assertGreater(self.httpd._last_api, before)

    def test_no_terminal_program(self):
        self.fakes()
        with patch.object(live, "TMUX", None):
            self.assertEqual(self.one(), BUSY)


@unittest.skipUnless(REAL_TMUX, "no terminal server is installed")
class PrivateServer(Case):
    def setUp(self):
        super().setUp()
        self.patch(patch.object(live, "TMUX", REAL_TMUX))
        painter = self.root / "painter"
        painter.write_text((
            f"printf '\\033[31m{MARKER}\\033[0m caf\\303\\251 \\346\\270\\257 x\\342\\200\\256y\\n'\n"
            "printf 'left\\tright\\n'\nexec sleep 60\n"))
        self.painter = f"/bin/sh '{painter}'"
        self.addCleanup(self.tmux, "kill-server", check=False)
        self.tmux("-f", "/dev/null", "new-session", "-d", "-x", "80", "-y", "10", "-s", "t", self.painter)
        self.assertTrue(list(self.root.glob(f"tmux-*/{SOCKET}")), "the server is not a private one")
        self.wait_for_marker()

    def tmux(self, *arguments, check=True):
        environment = {**os.environ, "LC_ALL": "en_US.UTF-8"}
        return subprocess.run([REAL_TMUX, "-L", SOCKET, *arguments], check=check, env=environment,
                              stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE).stdout

    def wait_for_marker(self):
        for _ in range(100):
            if b"right" in self.tmux("capture-pane", "-p", "-t", "t"):
                return
            time.sleep(0.05)
        self.fail("the private screen stayed empty")

    def identity(self):
        pid, pane = self.tmux("display-message", "-p", "-t", "t", "#{pane_pid}|#{pane_id}").decode().strip().split("|")
        try:
            born = subprocess.run([live.PS, "-o", "lstart=", "-p", pid], check=True, stdout=subprocess.PIPE,
                                  env={**os.environ, "LC_ALL": "C"}).stdout.decode()
        except PermissionError:
            print("        ps is not allowed in the contract sandbox: a stand-in answers")
            born = STARTED
            self.fake_ps(born)
        return {"pane_id": pane, "pane_pid": pid, "pane_started": " ".join(born.split())}

    def test_the_screen_is_read_and_left_nowhere(self):
        self.assertIn(b"\x1b[31m", self.tmux("capture-pane", "-e", "-p", "-t", "t"))  # Control: colors are there.
        identity = self.identity()
        agent_id = self.record(**identity)
        printed = io.StringIO()
        with contextlib.redirect_stdout(printed), contextlib.redirect_stderr(printed):
            self.serve()
            status, answer = self.view(agent_id)
            self.assertEqual((status, answer["cut"], len(answer["lines"])), (200, False, 10))
            self.assertEqual(answer["lines"][0], f"{MARKER} café 港 xy")
            self.assertEqual(answer["lines"][1], "left    right")
            others = b""
            for _ in range(2):
                for path in ("/api/snapshot", "/api/events", "/api/agent?" + urlencode({"agent": agent_id}), "/x"):
                    others += self.raw(path)[1]
                time.sleep(0.5)
        self.assertIn(b"harbor", others)
        secrets = [MARKER, identity["pane_started"], "pane_", '"memory"']
        for secret in secrets:
            self.assertNotIn(secret, others.decode())
            self.assertNotIn(secret, printed.getvalue())
        for path in self.data.rglob("*"):
            if path.is_file():
                self.assertNotIn(MARKER.encode(), path.read_bytes(), path)
        self.assertNotIn(MARKER, repr(vars(self.httpd.live)) + repr(vars(self.feed)))

    def test_a_reused_pane_is_not_shown(self):
        agent_id = self.record(**self.identity())
        self.serve()
        self.assertEqual(self.view(agent_id)[0], 200)
        self.tmux("respawn-pane", "-k", "-t", "t", self.painter)
        self.wait_for_marker()
        self.assertEqual(self.view(agent_id), NOT_FOUND)
        self.tmux("kill-server")
        self.assertEqual(self.view(agent_id), NOT_FOUND)


unittest.main(argv=["map-live", *sys.argv[1:]])
PY

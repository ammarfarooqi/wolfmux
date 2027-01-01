#!/bin/bash
# Live terminals on the map: who may open one, what reaches the pane, and how the window is left behind.
# Everything runs on a throwaway data folder and a private terminal server in a private socket folder.
set -eu

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
exec python3 -B - "$REPO/config/wolfmux" "$@" <<'PY'
import base64
import contextlib
import fcntl
import http.client
import io
import json
import os
from pathlib import Path
import pty
import select
import shutil
import signal
import socket
import struct
import subprocess
import sys
import tempfile
import termios
from threading import Condition, Event, Thread
import time
import unittest
from unittest.mock import patch

LIBRARY = Path(sys.argv.pop(1))
sys.path[:0] = [str(LIBRARY / "map"), str(LIBRARY.parent.parent / "tests/map")]
import live
import process_table
import server
import term
import term_grant
import term_session
import term_window
from confirm import project_key
from feed import Feed
from runtime import MapRuntime
from server import KEY_HEADER, MapHandler, MapServer
from term_standing import Standing
import term_touch
import touch
from key_place import KeyPlace
from test_touch import Key, message_of

BROWSER = os.environ.get("WOLFMUX_PREVIEW_CHROMIUM") and shutil.which("node")
REAL_TMUX = live.TMUX or shutil.which("tmux")
PROJECT = "harbor-0a1b2c"
SOCKET = "map-term-test"
SECONDS = 10
COMMAND_SECONDS = 20
NONE = {"state": "none", "open_until": None}

# Stands in for an agent: keeps every byte it is typed, and prints what the test puts into its folder.
AGENT = r'''
import os, select, sys, tty
folder = sys.argv[1]
tty.setraw(0)
os.write(1, sys.argv[2].encode())
keys = open(folder + "/keys", "ab", buffering=0)
show = os.open(folder + "/show", os.O_RDWR)
while True:
    for fd in select.select([0, show], [], [])[0]:
        data = os.read(fd, 65536)
        if fd == show:
            while data:
                data = data[os.write(1, data):]
        elif not data:
            sys.exit()
        else:
            keys.write(data)
'''


def wait_for(check, why, seconds=SECONDS):
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        found = check()
        if found:
            return found
        time.sleep(0.02)
    raise AssertionError(why)


class Output:
    """One reader of /out, as the page is one: frames, in a thread."""

    def __init__(self, port, number, headers):
        self.connection = http.client.HTTPConnection("127.0.0.1", port, timeout=30)
        self.connection.request("GET", f"/api/term/{number}/out", headers=headers)
        self.response = self.connection.getresponse()
        self.status = self.response.status
        self.frames = []
        self.done = False
        if self.status == 200:
            Thread(target=self._read, daemon=True).start()

    def _read(self):
        raw = b""
        with contextlib.suppress(OSError, ValueError, AttributeError, http.client.HTTPException):
            while chunk := self.response.read1(65536):
                raw += chunk
                while len(raw) >= 5 and len(raw) >= 5 + (size := struct.unpack(">I", raw[1:5])[0]):
                    self.frames.append((raw[0], raw[5:5 + size]))
                    raw = raw[5 + size:]
        with contextlib.suppress(OSError, ValueError, AttributeError):
            self.response.close()
        self.done = True

    def close(self):
        # The response holds the socket too, and its reader may wait on it.
        with contextlib.suppress(OSError, AttributeError):
            self.connection.sock and self.connection.sock.shutdown(socket.SHUT_RDWR)
        with contextlib.suppress(OSError, AttributeError):
            self.response.fp.raw._sock.shutdown(socket.SHUT_RDWR)

    def states(self):
        return [json.loads(data) for kind, data in list(self.frames) if kind == 2]

    def text(self):
        """The bytes since the last whole picture."""
        frames = list(self.frames)
        start = max((i for i, (kind, data) in enumerate(frames) if kind == 2 and json.loads(data)["reset"]), default=0)
        return b"".join(data for kind, data in frames[start:] if kind == 1)

    def end(self):
        wait_for(lambda: self.done, "the output did not end")
        kind, data = self.frames[-1]
        assert kind == 3, self.frames[-1]
        return json.loads(data)["reason"]


class Case(unittest.TestCase):
    person = False  # Whether the Mac app says that somebody acts in its window.

    def setUp(self):
        self.root = Path(tempfile.mkdtemp(prefix="mt.")).resolve()
        self.addCleanup(shutil.rmtree, self.root, ignore_errors=True)
        self.data = self.root / "data"
        self.project = self.data / "state" / PROJECT
        (self.project / "agents").mkdir(parents=True)
        os.chmod(self.data, 0o700)
        # The private folder decides where -L looks, so no other server can be reached.
        self.patch(patch.dict(os.environ, {
            "TMUX_TMPDIR": str(self.root), "WOLFMUX_TMUX_SOCKET": SOCKET, "HOME": str(self.root)}))
        for name in ("TMUX", "TMUX_PANE"):
            os.environ.pop(name, None)
        self.human = True
        self.proved = []
        self.notices = []

    def patch(self, patcher):
        patcher.start()
        self.addCleanup(patcher.stop)

    def prove(self, pid):
        self.proved.append(pid)
        return self.human

    def record(self, role="reader", team="default", **fields):
        folder = self.project if team == "default" else self.project / "teams" / team
        (folder / "agents").mkdir(parents=True, exist_ok=True)
        record = {"role": role, "kind": "lead" if role == "lead" else "worker", "family": "opus",
                  "pane_id": "%1", "pane_pid": "4242", "pane_started": "Tue Dec 29 10:00:00 2026",
                  "state": "running", **fields}
        path = folder / "agents" / f"{role}.json"
        path.write_text(json.dumps(record))
        return path

    def serve(self, assets=None):
        self.feed = Feed(str(self.data), "/usr/bin/false")
        self.addCleanup(self.feed.close)
        self.httpd = MapServer(0, self.feed, assets or {})
        self.httpd.register(MapRuntime(self.data))
        self.httpd.terminals.grant._prove = self.prove
        self.httpd.terminals.grant._notify = self.notices.append  # Never a real notice from a test.
        self.addCleanup(self.httpd.server_close)
        Thread(target=self.httpd.serve_forever, kwargs={"poll_interval": 0.05}, daemon=True).start()
        self.addCleanup(self.httpd.shutdown)
        self.secret = None

    def headers(self, **more):
        origin = f"http://127.0.0.1:{self.httpd.server_port}"
        sent = {KEY_HEADER: self.httpd.key, "Origin": origin,
                "Sec-Fetch-Site": "same-origin", "Content-Type": "application/json"}
        if self.secret:
            sent[term.RIGHT_HEADER] = self.secret
        if self.person:
            sent[term.PERSON_HEADER] = "1"
        return {**sent, **more}

    def call(self, path, body=None, headers=None, method=None):
        connection = http.client.HTTPConnection("127.0.0.1", self.httpd.server_port, timeout=20)
        try:
            raw = None if body is None else json.dumps(body).encode()
            connection.request(method or ("GET" if body is None else "POST"), f"/api/term/{path}", raw,
                               self.headers() if headers is None else headers)
            response = connection.getresponse()
            raw = response.read()
            try:
                return response.status, json.loads(raw)
            except ValueError:
                return response.status, raw
        finally:
            connection.close()

    def confirm(self, code, folder="map"):
        """What lib/map-terminal.sh starts in the human's terminal."""
        return subprocess.run([sys.executable, "-B", str(LIBRARY / "map/term_grant.py"), str(self.data), folder],
                              input=code.encode() + b"\n", timeout=SECONDS).returncode

    def unlock(self):
        self.secret = None
        status, asked = self.call("ask", {})
        self.assertEqual((status, asked["state"]), (200, "asked"), asked)
        self.assertEqual(self.confirm(asked["code"]), 0)
        status, now = self.call("state", headers=self.headers(**{term.TICKET_HEADER: asked["ticket"]}))
        self.assertEqual((status, now["state"]), (200, "open"))
        self.secret = now["secret"]
        return asked


    def switch(self):
        """The Mac app's switch on this server, set after a proof that is made up here."""
        self.standing = Standing(self.data / "map", self.data, None, self.httpd.terminals.grant, app=lambda _: "/Made up.app")
        self.httpd.terminals.standing = self.standing
        self.standing.restore()

    def new_page(self):
        self.secret = None
        status, answer = self.call("session", {})
        self.assertEqual((status, answer["until"], answer["standing"]), (200, None, True))
        self.secret = answer["secret"]

    def turn_the_switch_on(self):
        self.patch(patch.object(MapHandler, "says_person", lambda handler: handler.one_header(term.PERSON_HEADER) == "1"))
        self.switch()
        self.standing.turn_on()
        self.person = True
        self.new_page()


class Right(Case):
    def setUp(self):
        super().setUp()
        self.serve()

    def ticket(self, asked):
        return self.headers(**{term.TICKET_HEADER: asked["ticket"]})

    def test_the_code_of_the_page_gives_one_tab_the_right_once(self):
        _, asked = self.call("ask", {})
        self.assertNotIn(asked["code"], asked["command"])
        self.assertTrue(asked["command"].endswith("map terminal"), asked["command"])
        self.assertEqual(self.call("state", headers=self.ticket(asked)), (200, {"state": "asked", "open_until": None}))
        self.assertEqual(self.confirm(asked["code"]), 0)
        self.assertEqual(self.call("state"), (200, NONE))
        _, first = self.call("state", headers=self.ticket(asked))
        self.assertEqual(set(first), {"state", "until", "secret", "open_until"})
        self.assertNotIn("secret", self.call("state", headers=self.ticket(asked))[1])
        self.assertEqual(self.confirm(asked["code"]), term_grant.EXIT_UNKNOWN)
        self.secret = first["secret"]
        _, again = self.call("state")
        self.assertEqual(set(again), {"state", "until", "open_until"})
        self.assertAlmostEqual(again["until"], time.time() + term_grant.QUIET_SECONDS, delta=5)

    def test_the_command_for_the_trial_app_asks_only_that_apps_server(self):
        _, asked = self.call("ask", {})
        self.assertEqual(self.confirm(asked["code"], "map-trial"), term_grant.EXIT_NO_MAP)
        self.assertEqual(self.confirm(asked["code"], "../map"), term_grant.EXIT_NO_MAP)
        self.assertEqual(self.confirm(asked["code"]), 0)

    def test_the_server_proves_the_process_on_the_other_end_itself(self):
        self.assert_the_server_proves_the_process()

    def test_the_server_proves_it_with_the_switch_of_the_app_on_too(self):
        # A right from a code goes further than the switch, so the switch must not stand in for the proof.
        self.turn_the_switch_on()
        self.assertIsNotNone(self.secret)
        self.assert_the_server_proves_the_process(standing=True)
        self.assertEqual(self.call("state")[1]["state"], "open")

    def assert_the_server_proves_the_process(self, **more):
        _, asked = self.call("ask", {})
        ticket = {name: value for name, value in self.ticket(asked).items() if name != term.RIGHT_HEADER}
        self.human = False
        self.assertEqual(self.confirm(asked["code"]), term_grant.EXIT_NOT_HUMAN)
        self.assertEqual(self.call("state", headers=ticket), (200, {"state": "asked", "open_until": None, **more}))
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as own:
            own.connect(str(self.data / "map" / term_grant.SOCKET_NAME))
            own.sendall(asked["code"].encode() + b"\n")
            self.assertEqual(json.loads(own.recv(100)), {"answer": "not-human"})
        self.assertEqual(self.proved[-1], os.getpid())
        self.assertNotEqual(self.proved[0], os.getpid())

    def test_the_proof_says_no_to_a_process_that_is_gone(self):
        gone = subprocess.Popen(["/usr/bin/true"])
        gone.wait()
        self.assertFalse(term_grant.is_human(gone.pid))

    def test_five_wrong_codes_end_the_question(self):
        _, asked = self.call("ask", {})
        for _ in range(term_grant.MAX_WRONG_CODES):
            self.assertEqual(self.confirm("AAAA-2222"), term_grant.EXIT_UNKNOWN)
        self.assertEqual(self.confirm(asked["code"]), term_grant.EXIT_UNKNOWN)
        self.assertEqual(self.call("state", headers=self.ticket(asked)), (200, NONE))

    def test_the_human_is_told_once_for_each_right(self):
        self.unlock()
        for _ in range(3):
            self.call("state")
        self.assertEqual(len(self.notices), 1)
        self.assertAlmostEqual(self.notices[0], time.time() + term_grant.GRANT_SECONDS, delta=5)
        self.unlock()
        self.assertEqual(len(self.notices), 2)

    def test_no_notice_no_right(self):
        def refuse(_):
            raise term_grant.NoticeFailed

        self.httpd.terminals.grant._notify = refuse
        _, asked = self.call("ask", {})
        self.assertEqual(self.confirm(asked["code"]), 0)
        status, answer = self.call("state", headers=self.ticket(asked))
        self.assertEqual((status, answer["error"]), (503, "notice"))
        self.assertIn("notice", answer["text"])
        self.httpd.terminals.grant._notify = self.notices.append
        self.assertEqual(self.call("state", headers=self.ticket(asked)), (200, NONE))

    def test_the_notice_goes_to_the_system_and_a_failure_is_noticed(self):
        told = self.root / "told"
        tool = self.root / "osascript"
        tool.write_text(f"#!/bin/sh\nfor last; do :; done\nprintf %s \"$last\" > '{told}'\n")
        tool.chmod(0o755)
        with patch.object(term_grant, "OSASCRIPT", str(tool)), \
                patch.object(term_grant, "NOTICE_SECONDS", 60):  # A loaded Mac starts a new script slowly.
            term_grant.raise_notice(time.mktime((2026, 12, 29, 23, 5, 0, 0, 0, -1)))
        self.assertEqual(told.read_text(), "Map terminals are open until 23:05 at the latest. Not you? Press Lock.")
        for broken in ("/usr/bin/false", str(self.root / "missing")):
            with patch.object(term_grant, "OSASCRIPT", broken), self.assertRaises(term_grant.NoticeFailed):
                term_grant.raise_notice(0)

    def test_every_page_sees_the_end_and_can_lock(self):
        self.unlock()
        until = self.call("state")[1]["until"]
        mine, self.secret = self.secret, None
        status, seen = self.call("state")
        self.assertEqual((status, set(seen), seen["state"]), (200, {"state", "open_until"}, "none"))
        self.assertAlmostEqual(seen["open_until"], until, delta=1)
        headers = {name: value for name, value in self.headers().items() if name != KEY_HEADER}
        self.assertEqual(self.call("lock", {}, headers)[0], 403)
        self.assertEqual(self.call("lock", {}), (200, {"ok": True}))
        self.secret = mine
        self.assertEqual(self.call("state"), (200, NONE))

    def test_a_lock_while_the_notice_is_raised_wins(self):
        _, asked = self.call("ask", {})
        self.confirm(asked["code"])
        self.httpd.terminals.grant._notify = lambda _: self.httpd.terminals.grant.end()
        self.assertEqual(self.call("state", headers=self.ticket(asked)), (200, NONE))

    def command(self, library, typed, stdin=None):
        """teamctl map terminal on a terminal of its own: its exit code and what it showed."""
        program = str(LIBRARY.parent.parent / "bin/teamctl")
        environment = {**os.environ, "WOLFMUX_HOME": str(library), "WOLFMUX_DATA": str(self.data), "TERM": "xterm"}
        pid, fd = pty.fork()
        if pid == 0:
            signal.signal(signal.SIGPIPE, signal.SIG_DFL)
            if stdin is not None:
                os.dup2(stdin, 0)
            os.execve(program, [program, "map", "terminal"], environment)
        shown = b""
        with contextlib.suppress(OSError):  # macOS ends a terminal with an empty read, Linux with an error.
            while True:
                if not select.select([fd], [], [], COMMAND_SECONDS)[0]:
                    os.kill(pid, signal.SIGKILL)
                    os.waitpid(pid, 0)
                    self.fail(f"the command still waits: {shown.decode('utf-8', 'replace')}")
                if not (part := os.read(fd, 65536)):
                    break
                shown += part
                if typed and b"shows: " in shown:
                    os.write(fd, typed)
                    typed = b""
        os.close(fd)
        return os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1]), shown.decode("utf-8", "replace")

    def test_the_command_takes_the_code_typed_in_any_way(self):
        # A copy whose own check always says yes. The server makes its check by itself.
        library = self.library("operator_is_human() { return 0; }\n")
        _, asked = self.call("ask", {})
        typed = asked["code"].lower().replace("-", " ").encode() + b"\n"
        self.human = False
        code, shown = self.command(library, typed)
        self.assertEqual(code, 77, shown)
        self.assertIn("the map could not check this terminal", shown)
        self.assertNotIn(asked["code"], shown)
        self.human = True
        code, shown = self.command(library, typed)
        self.assertEqual(code, 0, shown)
        self.assertEqual(self.call("state", headers=self.ticket(asked))[1]["state"], "open")

    def library(self, more):
        library = self.root / "library"
        shutil.copytree(LIBRARY, library, ignore=shutil.ignore_patterns("web", "app", "__pycache__"))
        process_table.into(library, process_table.program(self.root))
        with open(library / "lib/operator.sh", "a") as file:
            file.write("\noperator_refuse_in_check() { return 0; }\n" + more)
        return library

    def test_the_command_reads_no_code_from_another_terminal(self):
        library = self.library("operator_is_human() { return 0; }\n")
        _, asked = self.call("ask", {})
        ours, other = pty.openpty()
        self.addCleanup(os.close, ours)
        self.addCleanup(os.close, other)
        os.write(ours, asked["code"].encode() + b"\n")
        code, shown = self.command(library, b"", stdin=other)
        self.assertEqual(code, 77, shown)
        self.assertIn("its standard input is not that terminal", shown)
        self.assertEqual(self.proved, [])

    def test_the_command_asks_for_nothing_when_its_own_check_says_no(self):
        code, shown = self.command(self.library("operator_is_human() { OPERATOR_WHY=test; return 1; }\n"), b"")
        self.assertEqual(code, 77, shown)
        self.assertNotIn("code that the map shows", shown)
        self.assertEqual(self.proved, [])

    def test_the_terminal_check_is_about_the_process_that_is_named(self):
        table = """1 0 0 ?? launchd /sbin/launchd
500 1 501 ?? Terminal /System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal
600 500 0 ttys901 login login -pf someone
700 600 501 ttys901 zsh -zsh
800 700 501 ttys901 bash /bin/bash /usr/local/bin/teamctl map terminal
810 800 501 ttys901 python3 python3 -B term_grant.py
900 700 501 ttys901 claude claude
910 900 501 ttys901 python3 python3 -B term_grant.py
950 1 501 ?? python3 python3 -B term_grant.py"""
        library = self.library(f"_op_ps_table() {{ cat <<'TABLE'\n{table}\nTABLE\n}}\n")
        with patch.object(term_grant, "PROOF", library / "map/proof.sh"):
            found = {pid: term_grant.is_human(pid) for pid in (810, 910, 950, 999)}
        self.assertEqual(found, {810: True, 910: False, 950: False, 999: False})

    def test_the_stand_in_for_ps_says_what_the_kernel_says(self):
        table = process_table.place(self.root)
        child = subprocess.Popen(["/bin/sleep", "60"])
        self.addCleanup(child.wait)
        self.addCleanup(child.kill)

        def ask(program, *arguments):
            done = subprocess.run([program, *arguments], stdout=subprocess.PIPE, env={**os.environ, "LC_ALL": "C"})
            return done.returncode, done.stdout.decode().split()

        pid = str(child.pid)
        born = time.mktime(time.strptime(" ".join(ask(table, "-o", "lstart=", "-p", pid)[1])))
        self.assertLess(abs(time.time() - born), 5)
        pairs = ask(table, "-axo", "pid=,ppid=")[1]
        self.assertIn((pid, str(os.getpid())), list(zip(pairs[::2], pairs[1::2])))
        if process_table.ps_starts():
            for question in [("-o", field, "-p", number) for field in ("lstart=", "tty=")
                             for number in (pid, str(os.getpid()), str(os.getppid()))]:
                self.assertEqual(ask(table, *question), ask(process_table.PS, *question), question)
        else:
            print("\nmap-term: /bin/ps cannot start here, so the stand-in was not compared with it", file=sys.stderr)
        child.kill()
        child.wait()
        self.assertEqual(ask(table, "-o", "lstart=", "-p", pid), (1, []))
        self.assertEqual(ask(table, "-axo", "pid=,args="), (64, []))

    def test_the_right_is_in_no_file(self):
        asked = self.unlock()
        self.assertEqual((self.data / "map" / term_grant.SOCKET_NAME).stat().st_mode & 0o777, 0o600)
        for path in self.data.rglob("*"):
            if path.is_file():
                raw = path.read_bytes()
                for word in (self.secret, asked["ticket"], asked["code"]):
                    self.assertNotIn(word.encode(), raw, path)

    def test_the_right_ends_by_quiet_by_age_by_sleep_and_by_lock(self):
        grant = self.httpd.terminals.grant
        for field, step in (("_last_key", term_grant.QUIET_SECONDS), ("_began", term_grant.GRANT_SECONDS),
                            ("_clock_step", term_grant.SLEEP_SECONDS + 1)):
            self.unlock()
            self.assertEqual(self.call("state")[1]["state"], "open")
            setattr(grant, field, getattr(grant, field) - step)
            self.assertEqual(self.call("state"), (200, NONE), field)
        self.unlock()
        self.assertEqual(self.call("lock", {}), (200, {"ok": True}))
        self.assertEqual(self.call("state"), (200, NONE))

    def test_no_key_no_origin_no_right(self):
        self.unlock()
        opening = {"project": PROJECT, "team": "default", "role": "reader", "cols": 80, "rows": 24}
        good = self.headers()
        for name in (KEY_HEADER, "Origin", "Sec-Fetch-Site"):
            self.assertEqual(self.call("open", opening, {k: v for k, v in good.items() if k != name})[0], 403, name)
        self.assertEqual(self.call("open", opening, {**good, "Origin": "http://evil.example"})[0], 403)
        for secret in (None, "", "x" * 43):
            headers = {k: v for k, v in good.items() if k != term.RIGHT_HEADER}
            headers = headers if secret is None else {**headers, term.RIGHT_HEADER: secret}
            for path, body in (("open", opening), ("0" * 16 + "/in", {"seq": 1, "data": "YQ=="}),
                               ("0" * 16 + "/out", None)):
                status, answer = self.call(path, body, headers)
                self.assertEqual((status, answer["error"]), (403, "grant"), path)

    def test_requests_that_are_not_valid(self):
        self.unlock()
        good = {"project": PROJECT, "team": "default", "role": "reader", "cols": 80, "rows": 24}
        for wrong in ({"cols": 10}, {"rows": 1000}, {"cols": True}, {"cols": "80"}, {"role": 7}, {"pane": "%1"}):
            self.assertEqual(self.call("open", {**good, **wrong})[0], 400, wrong)
        self.assertEqual(self.call("open", {**good, "role": "nobody"})[1]["error"], "agent")
        self.assertEqual(self.call("0" * 16 + "/in", {"seq": 1, "data": "YQ=="})[1]["error"], "not_found")
        self.assertEqual(self.call("0" * 16 + "/out")[1]["error"], "not_found")

    def test_the_socket_goes_with_the_server(self):
        self.unlock()
        self.httpd.terminals.close()
        self.assertFalse((self.data / "map" / term_grant.SOCKET_NAME).exists())
        self.assertEqual(self.call("ask", {})[0], 503)


@unittest.skipUnless(REAL_TMUX, "no terminal server is installed")
class Panes(Case):
    def setUp(self):
        super().setUp()
        self.patch(patch.object(live, "TMUX", REAL_TMUX))
        self.patch(patch.object(live, "PS", process_table.program(self.root)))
        self.patch(patch.object(term, "TICK_SECONDS", 0.3))
        (self.root / "agent.py").write_text(AGENT)
        self.clients = []
        self.addCleanup(self.tmux, "kill-server", check=False)
        for role in ("editor", "reader", "writer"):
            (self.root / role).mkdir()
            os.mkfifo(self.root / role / "show")
        self.tmux("-f", str(LIBRARY / "tmux.conf"), "new-session", "-d", "-x", "200", "-y", "50", "-s", "t",
                  *self.agent("editor"))
        self.assertTrue(list(self.root.glob(f"tmux-*/{SOCKET}")), "the server is not a private one")
        for name in ("status-left", "status-right"):  # They would start teamctl.
            self.tmux("set-option", "-g", name, "")
        self.tmux("split-window", "-h", "-d", "-t", "t", *self.agent("reader"))
        self.tmux("split-window", "-v", "-d", "-t", self.pane(1), *self.agent("writer"))
        self.tmux("new-window", "-d", "-n", "other", "-t", "t", "sleep 600")
        self.paths = {}
        for index, role in enumerate(("editor", "reader", "writer")):
            wait_for(lambda: b"ready" in self.tmux("capture-pane", "-p", "-t", self.pane(index)), "no agent")
            self.paths[role] = self.record(role, **self.identity(self.pane(index)))
        self.before = self.window()

    def agent(self, role):
        return [sys.executable, str(self.root / "agent.py"), str(self.root / role), f"{role} ready\r\n"]

    def tmux(self, *arguments, check=True):
        return subprocess.run([REAL_TMUX, "-L", SOCKET, *arguments], check=check, timeout=SECONDS,
                              stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE).stdout

    def pane(self, index):
        return self.tmux("list-panes", "-t", "t:0", "-F", "#{pane_id}").decode().split()[index]

    def pane_of(self, role):
        return json.loads(self.paths[role].read_text())["pane_id"]

    def identity(self, pane):
        pid = self.tmux("display-message", "-p", "-t", pane, "#{pane_pid}").decode().strip()
        born = subprocess.run([live.PS, "-o", "lstart=", "-p", pid], check=True, stdout=subprocess.PIPE,
                              env={**os.environ, "LC_ALL": "C"}).stdout.decode()
        return {"pane_id": pane, "pane_pid": pid, "pane_started": " ".join(born.split())}

    def window(self):
        shown = self.tmux("display-message", "-p", "-t", self.pane_of("editor"),
                          "#{window_width}x#{window_height} #{window_zoomed_flag} #{window_layout}")
        active = self.tmux("list-panes", "-t", "t:0", "-F", "#{pane_id} #{pane_active}")
        windows = self.tmux("list-windows", "-t", "t", "-F", "#{window_id} #{window_active}")
        options = self.tmux("show-options", "-w", "-t", "t:0")
        return shown, active, windows, options

    def keys(self, role="reader"):
        path = self.root / role / "keys"
        return path.read_bytes() if path.exists() else b""

    def show(self, data, role="reader"):
        with open(self.root / role / "show", "wb", buffering=0) as pipe:
            pipe.write(data)

    def start(self, role="reader", cols=100, rows=30):
        self.serve()
        self.unlock()
        return self.open(role, cols, rows)

    def open(self, role="reader", cols=100, rows=30):
        status, answer = self.call("open", {"project": PROJECT, "team": "default", "role": role,
                                            "cols": cols, "rows": rows})
        self.assertEqual(status, 200, answer)
        self.number = answer["id"]
        self.seq = 0
        return answer

    def read(self):
        output = Output(self.httpd.server_port, self.number, self.headers())
        self.addCleanup(output.close)
        self.assertEqual(output.status, 200)
        wait_for(lambda: output.frames, "no picture came")
        return output

    def type(self, data, seq=None):
        if seq is None:
            self.seq = seq = self.seq + 1
        return self.call(f"{self.number}/in", {"seq": seq, "data": base64.b64encode(data).decode()})

    def attach(self, cols=120, rows=40, session="t"):
        """The human's own tmux client, on a terminal of its own."""
        pid, fd = pty.fork()
        if pid == 0:
            os.environ["TERM"] = "xterm-256color"
            os.execv(REAL_TMUX, [REAL_TMUX, "-L", SOCKET, "attach-session", "-t", session])
        fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("4H", rows, cols, 0, 0))
        os.kill(pid, signal.SIGWINCH)

        def drain():
            with contextlib.suppress(OSError):
                while os.read(fd, 65536):
                    pass

        Thread(target=drain, daemon=True).start()
        gone = []

        def leave():
            if not gone:
                gone.append(True)
                os.kill(pid, signal.SIGHUP)
                os.waitpid(pid, 0)
                os.close(fd)

        self.addCleanup(leave)
        wait_for(lambda: b"client-" in self.tmux(
            "list-clients", "-F", "#{?client_control_mode,,client-#{client_name}}"), "no client")
        return leave

    def assert_as_before(self):
        wait_for(lambda: self.window() == self.before, f"the window was left changed:\n{self.before}\n{self.window()}", 5)

    # --- the switch of the Mac app -------------------------------------------------------------------

    def start_with_the_switch(self):
        self.serve()
        self.turn_the_switch_on()
        return self.open()

    def test_with_the_switch_typing_goes_on_after_reload_idle_sleep_and_restart(self):
        self.start_with_the_switch()
        self.assertEqual(self.type(b"a"), (200, {"ok": True}))
        old = self.read()
        self.new_page()
        self.assertEqual(old.end(), "locked")
        self.open()
        self.assertEqual(self.type(b"b"), (200, {"ok": True}))
        real, clock = time.monotonic, time.time
        for later, slept in ((term_grant.QUIET_SECONDS + 1, 0), (term_grant.GRANT_SECONDS + 1, 0), (0, 3600)):
            with patch.object(term_grant, "monotonic", lambda: real() + later), \
                    patch.object(term_grant, "time", lambda: clock() + later + slept):
                self.httpd.terminals.grant.check()
                self.assertEqual(self.type(b"c"), (200, {"ok": True}), (later, slept))
        self.httpd.shutdown()
        self.httpd.server_close()
        self.serve()
        self.switch()
        self.new_page()
        self.open()
        self.assertEqual(self.type(b"d"), (200, {"ok": True}))
        wait_for(lambda: self.keys() == b"abcccd", f"other keys came: {self.keys()!r}")
        self.assertEqual(self.notices, [])

    def test_with_the_switch_nothing_is_opened_or_typed_without_the_person(self):
        self.start_with_the_switch()
        self.person = False
        self.assertEqual(self.type(b"no", 1)[1]["error"], "person")
        body = {"project": PROJECT, "team": "default", "role": "editor", "cols": 100, "rows": 30}
        status, answer = self.call("open", body)
        self.assertEqual((status, answer["error"]), (403, "person"))
        self.person = True
        self.assertEqual(self.type(b"yes", 1), (200, {"ok": True}))  # The number was not used up.
        wait_for(lambda: self.keys() == b"yes", f"other keys came: {self.keys()!r}")

    def test_with_the_switch_the_page_closes_its_terminals_and_keeps_the_right(self):
        self.start_with_the_switch()
        output = self.read()
        self.assertEqual(self.call("close", {}), (200, {"ok": True}))
        self.assertEqual(output.end(), "closed")
        self.open()
        self.assertEqual(self.type(b"x"), (200, {"ok": True}))
        self.assertEqual(self.call("lock", {}), (200, {"ok": True}))
        self.assertEqual(self.type(b"x")[1]["error"], "grant")
        self.new_page()

    def test_switching_off_ends_a_terminal_at_once_and_for_good(self):
        self.start_with_the_switch()
        session = self.httpd.terminals._sessions[self.number]
        reader = session.attach_reader()
        while session.next(reader, 0.2):
            pass
        self.show(b"UNREAD")
        wait_for(lambda: b"UNREAD" in b"".join(session._frames), "no output")
        self.assertEqual(self.call("off", {}), (200, {"ok": True}))
        self.assertEqual(session.reason, "locked")
        left = session.next(reader, 0.2)
        self.assertEqual((left[0], json.loads(left[5:])["reason"]), (3, "locked"))  # The end mark and no more.
        self.assertIsNone(session.next(reader, 0.2))
        self.assertEqual(self.type(b"x")[1]["error"], "grant")
        self.assertEqual(self.call("session", {})[1]["error"], "grant")
        self.httpd.shutdown()
        self.httpd.server_close()
        self.serve()
        self.switch()
        self.assertEqual(self.call("session", {})[1]["error"], "grant")
        self.assertEqual(self.call("state"), (200, NONE))
        self.assertEqual(self.keys(), b"")

    def test_with_the_switch_a_private_lead_stays_closed(self):
        self.start_with_the_switch()
        with patch.object(self.httpd.live, "is_private_pane", lambda *_: True):
            status, answer = self.call("open", {"project": PROJECT, "team": "default", "role": "editor",
                                                "cols": 100, "rows": 30})
        self.assertEqual((status, answer["error"]), (403, "private"))

    def test_a_browser_map_knows_no_switch(self):
        self.start_with_the_switch()
        self.httpd.shutdown()
        self.httpd.server_close()
        self.assertTrue((self.data / "map/typing-right.json").exists())
        self.serve()  # A server with a port, as `teamctl map` starts it, with a good record beside it.
        self.assertEqual(self.call("state"), (200, NONE))
        for path in ("session", "off"):
            self.assertEqual(self.call(path, {})[1]["error"], "grant")
        self.assertTrue((self.data / "map/typing-right.json").exists())
        self.unlock()
        with patch.object(term_grant, "QUIET_SECONDS", 0):
            self.assertEqual(self.call("state"), (200, NONE))

    # --- keys ----------------------------------------------------------------------------------------

    def test_every_byte_reaches_the_agent_and_none_reaches_tmux(self):
        self.start()
        typed = [b"\x02", b"c", b"\x02d", b"\x03", b"\x1b[A", "é港".encode(), bytes(range(256)),
                 b"\x1b[200~one\rtwo\x1b[201~", b"#{pane_pid} '; kill-server ; '\n"]
        for part in typed:
            self.assertEqual(self.type(part), (200, {"ok": True}))
        wait_for(lambda: self.keys() == b"".join(typed), f"other keys came: {self.keys()!r}")
        self.assertEqual((self.keys("editor"), self.keys("writer")), (b"", b""))
        self.assertEqual(len(self.tmux("list-windows", "-t", "t").splitlines()), 2)

    def test_a_real_shell_answers_and_the_echo_is_quick(self):
        self.tmux("respawn-pane", "-k", "-t", self.pane_of("reader"), "PS1='ready> ' exec /bin/sh")
        pane = self.pane_of("reader")
        wait_for(lambda: b"ready>" in self.tmux("capture-pane", "-p", "-t", pane), "no shell")
        self.record("reader", **self.identity(pane))
        self.start()
        output = self.read()
        delays = []
        for letter in b"echo $((6*7))-from-the-real-shell":
            before = len(output.text())
            began = time.monotonic()
            self.assertEqual(self.type(bytes([letter]))[0], 200)
            while len(output.text()) == before and time.monotonic() - began < SECONDS:
                time.sleep(0.0005)
            delays.append(time.monotonic() - began)
        self.type(b"\r")
        wait_for(lambda: b"42-from-the-real-shell" in output.text(), "the shell did not answer")
        delays.sort()
        print(f"        key to echo: median {delays[len(delays) // 2] * 1000:.1f} ms, slowest {delays[-1] * 1000:.1f} ms")
        self.assertLess(delays[len(delays) // 2], 0.1)

    def test_the_largest_paste_arrives_whole(self):
        self.start()
        paste = os.urandom(term.MAX_KEYS)
        self.assertEqual(self.type(paste), (200, {"ok": True}))
        wait_for(lambda: len(self.keys()) >= len(paste), f"{len(self.keys())} bytes came")
        self.assertEqual(self.keys(), paste)
        status, answer = self.type(paste + b"x")
        self.assertEqual((status, answer["error"]), (400, "bad_request"))

    def test_a_number_is_typed_once_and_in_order(self):
        self.start()
        self.assertEqual(self.type(b"a", 1), (200, {"ok": True}))
        self.assertEqual(self.type(b"a", 1), (200, {"ok": True, "repeated": True}))
        status, answer = self.type(b"c", 3)
        self.assertEqual((status, answer["error"], answer["expected"]), (409, "order", 2))
        self.assertEqual(self.type(b"b", 2)[0], 200)
        wait_for(lambda: self.keys() == b"ab", self.keys())

    def test_a_refusal_uses_its_number_up_and_says_so_again(self):
        self.start()
        self.tmux("set-option", "-w", "-t", "t:0", "synchronize-panes", "on")
        status, first = self.type(b"x", 1)
        self.assertEqual((status, first["error"], first["typed"], first["expected"]), (409, "no_input", 0, 2))
        self.assertIn("Nothing was typed.", first["text"])
        self.tmux("set-option", "-w", "-t", "t:0", "synchronize-panes", "off")
        self.assertEqual(self.type(b"x", 1), (409, {**first, "repeated": True}))
        self.assertEqual(self.keys(), b"")
        self.assertEqual(self.type(b"y", 2), (200, {"ok": True}))
        wait_for(lambda: self.keys() == b"y", self.keys())

    def test_a_paste_that_is_refused_half_way_says_how_much_went_in(self):
        self.start()
        session = self.httpd.terminals._sessions[self.number]
        size = term_session.KEYS_PER_COMMAND
        paste = b"p" * (2 * size + 5)
        send, parts = session._try_keys, []

        def refuse_from_the_second(data):
            parts.append(data)
            if len(parts) == 2:
                self.tmux("set-option", "-w", "-t", "t:0", "synchronize-panes", "on")
            return send(data)

        with patch.object(session, "_try_keys", refuse_from_the_second):
            status, answer = self.type(paste, 1)
        self.assertEqual((status, answer["error"], answer["typed"], answer["expected"]), (409, "no_input", size, 2))
        self.assertIn("Only the first part was typed. Look at the pane before you go on.", answer["text"])
        self.assertNotIn("Nothing was typed", answer["text"])
        self.assertEqual(self.type(paste, 1), (409, {**answer, "repeated": True}))
        wait_for(lambda: len(self.keys()) >= size, "the first part did not come")
        time.sleep(0.3)
        self.assertEqual(self.keys(), paste[:size])

    def test_when_tmux_does_not_answer_nobody_says_that_nothing_was_typed(self):
        self.start()
        session = self.httpd.terminals._sessions[self.number]
        with patch.object(session, "_ask", lambda _: None):
            status, answer = self.type(b"x")
        self.assertEqual((status, answer["error"], answer["unsure"]), (409, "stopped", True))
        self.assertIn("Look at the pane", answer["text"])
        self.assertNotIn("Nothing was typed", answer["text"])

    def test_without_the_right_nothing_goes_in_and_nothing_comes_out(self):
        self.start()
        output = self.read()
        right, self.secret = self.secret, None
        self.assertEqual(self.type(b"no")[1]["error"], "grant")
        self.assertEqual(Output(self.httpd.server_port, self.number, self.headers()).status, 403)
        self.secret = right
        self.assertEqual(self.call("lock", {})[0], 200)
        self.assertEqual(output.end(), "locked")
        self.show(b"AFTER-THE-LOCK")
        self.assertEqual(self.type(b"no")[1]["error"], "grant")
        self.assertEqual(Output(self.httpd.server_port, self.number, self.headers()).status, 403)
        time.sleep(0.3)
        self.assertEqual(self.keys(), b"")
        self.assertNotIn(b"AFTER-THE-LOCK", b"".join(data for _, data in output.frames))
        self.assert_as_before()

    def test_the_right_that_runs_out_ends_the_terminal(self):
        self.start()
        output = self.read()
        self.httpd.terminals.grant._last_key -= term_grant.QUIET_SECONDS
        self.assertEqual(output.end(), "idle")
        self.assert_as_before()

    def test_a_pane_whose_agent_ended_takes_no_keys(self):
        self.start()
        output = self.read()
        self.tmux("respawn-pane", "-k", "-t", self.pane_of("reader"), *self.agent("reader"))
        status, answer = self.type(b"rm -rf\r")
        self.assertIn((status, answer["error"]), ((409, "stopped"), (404, "not_found")))
        self.assertEqual(output.end(), "agent_ended")
        time.sleep(0.3)
        self.assertEqual(self.keys(), b"")

    def test_a_dead_pane_that_tmux_keeps_takes_no_keys_and_is_not_opened(self):
        pane = self.pane_of("reader")
        self.tmux("set-option", "-p", "-t", pane, "remain-on-exit", "on")
        self.start()
        output = self.read()
        os.kill(int(json.loads(self.paths["reader"].read_text())["pane_pid"]), 9)
        wait_for(lambda: self.tmux("display-message", "-p", "-t", pane, "#{pane_dead}") == b"1\n", "not dead")
        status, answer = self.type(b"x")
        self.assertIn((status, answer["error"]), ((409, "stopped"), (404, "not_found")))
        self.assertEqual(output.end(), "agent_ended")
        self.assertEqual(self.keys(), b"")
        status, answer = self.call("open", {"project": PROJECT, "team": "default", "role": "reader",
                                            "cols": 100, "rows": 30})
        self.assertEqual((status, answer["error"]), (409, "not_running"))

    def test_a_record_that_changed_takes_no_keys(self):
        self.start()
        record = json.loads(self.paths["reader"].read_text())
        self.paths["reader"].write_text(json.dumps({**record, "state": "stopped"}))
        status, answer = self.type(b"x")
        self.assertIn((status, answer["error"]), ((409, "stopped"), (404, "not_found")))
        self.assertEqual(self.keys(), b"")
        self.assert_as_before()

    def test_a_pane_that_goes_away_ends_the_terminal(self):
        self.start()
        output = self.read()
        self.tmux("kill-pane", "-t", self.pane_of("reader"))
        self.assertIn(output.end(), ("pane_gone", "agent_ended"))

    def test_what_the_pane_asks_or_copies_sends_nothing_back(self):
        self.start()
        output = self.read()
        self.show(b"\x1b]52;c;aGVsbG8=\x07\x1b]0;title\x07DONE")
        wait_for(lambda: b"DONE" in output.text(), "no output")
        time.sleep(0.3)
        self.assertEqual(self.keys(), b"")
        self.show(b"\x1b[6nTWICE")  # tmux itself answers this one, once, as it does without the map.
        wait_for(lambda: b"TWICE" in output.text(), "no output")
        time.sleep(0.3)
        self.assertEqual(self.keys().count(b"R"), 1, self.keys())

    def test_a_pane_that_is_scrolled_by_nobody_takes_keys_again(self):
        self.start()
        self.tmux("copy-mode", "-t", self.pane_of("reader"))
        self.assertEqual(self.type(b"x"), (200, {"ok": True}))
        wait_for(lambda: self.keys() == b"x", self.keys())

    def test_a_pane_that_somebody_scrolls_is_left_alone(self):
        self.attach()
        self.start()
        self.tmux("copy-mode", "-t", self.pane_of("reader"))
        status, answer = self.type(b"q")
        self.assertEqual((status, answer["error"]), (409, "scrolling"))
        self.assertEqual(self.tmux("display-message", "-p", "-t", self.pane_of("reader"), "#{pane_in_mode}"), b"1\n")
        self.assertEqual(self.keys(), b"")

    def test_keys_go_to_this_pane_alone_or_not_at_all(self):
        self.start()
        self.tmux("set-option", "-w", "-t", "t:0", "synchronize-panes", "on")
        self.assertEqual(self.type(b"x")[1]["error"], "no_input")
        self.assertEqual((self.keys(), self.keys("editor"), self.keys("writer")), (b"", b"", b""))

    # --- the picture ---------------------------------------------------------------------------------

    def drawn(self, data, cols, rows):
        """What a terminal of this size shows after these bytes, scrollback too."""
        file = self.root / "stream"
        file.write_bytes(data)
        self.tmux("new-session", "-d", "-s", "look", "-x", str(cols), "-y", str(rows),
                  f"stty raw; until [ -e '{self.root}/go' ]; do sleep 0.02; done; cat '{file}'; printf READ > '{self.root}/read'; sleep 600")
        self.tmux("set-option", "-w", "-t", "look", "pane-border-status", "off")
        (self.root / "go").touch()  # Only now does it have its size.
        wait_for(lambda: (self.root / "read").exists(), "nothing was drawn")
        time.sleep(0.3)
        size = self.tmux("display-message", "-p", "-t", "look", "#{pane_width}x#{pane_height}").decode().strip()
        lines = self.tmux("capture-pane", "-p", "-e", "-S", "-", "-t", "look")
        self.tmux("kill-session", "-t", "look")
        (self.root / "read").unlink()
        (self.root / "go").unlink()
        return size, lines

    def test_the_first_picture_and_what_follows_have_no_gap_and_nothing_twice(self):
        def lines(first, last):
            return b"".join(b"\x1b[3%dmline %d\x1b[0m\r\n" % (n % 8, n) for n in range(first, last))

        self.show(lines(0, 500))
        self.start(cols=100, rows=30)
        writer = Thread(target=lambda: [(self.show(lines(n, n + 20)), time.sleep(0.005)) for n in range(500, 3000, 20)])
        writer.start()
        for _ in range(3):
            output = self.read()
            time.sleep(0.15)
        writer.join()
        wait_for(lambda: b"line 2999" in output.text(), "the last line did not come")
        state = output.states()[-1]
        self.assertEqual((state["cols"], state["rows"], state["shared"]), (100, 30, False))
        _, drawn = self.drawn(output.text(), 100, 30)
        numbers = [int(line.split(b"line ")[1].split(b"\x1b")[0]) for line in drawn.splitlines() if b"line " in line]
        self.assertEqual(numbers, list(range(numbers[0], 3000)))
        self.assertGreater(len(numbers), 500)

    def test_a_full_screen_program_is_drawn_as_it_is(self):
        self.show(b"before\r\n\x1b[?1049h\x1b[?2004h\x1b[?25l\x1b[2J\x1b[5;7H\x1b[44mbox\x1b[0m\x1b[9;3H")
        self.start(cols=90, rows=20)
        output = self.read()
        wait_for(lambda: b"box" in output.text(), "no picture")
        text = output.text()
        for mode in (b"\x1b[?1049h", b"\x1b[?2004h", b"\x1b[?25l", b"\x1b[9;3H"):
            self.assertIn(mode, text)
        want = self.tmux("capture-pane", "-p", "-e", "-t", self.pane_of("reader"))
        size, drawn = self.drawn(text, 90, 20)
        self.assertEqual(size, "90x20")
        self.assertEqual(drawn, want, text)

    def test_a_slow_reader_gets_a_new_picture_and_the_server_keeps_little(self):
        self.patch(patch.object(term_session, "MAX_BUFFER", 64 * 1024))
        self.start()
        session = self.httpd.terminals._sessions[self.number]
        reader = session.attach_reader()
        wait_for(lambda: session.next(reader, 1), "no picture")
        for n in range(60):
            self.show(b"%d " % n + b"x" * 8000 + b"\r\n")
        self.show(b"LAST")
        held = []
        wait_for(lambda: held.append(session._held) or b"LAST" in self.tmux(
            "capture-pane", "-p", "-t", self.pane_of("reader")), "the pane stopped")
        time.sleep(0.3)
        self.assertLess(max(held), 1024 * 1024)
        got = []
        wait_for(lambda: got.append(session.next(reader, 1)) or b"LAST" in b"".join(got), "no new picture")

    # --- the window ----------------------------------------------------------------------------------

    def test_the_pane_is_alone_at_the_size_of_the_page_and_the_window_comes_back(self):
        for role, cols, rows in (("reader", 100, 30), ("writer", 150, 60), ("editor", 80, 24)):
            with self.subTest(role):
                if role == "reader":
                    answer = self.start(role, cols, rows)
                else:
                    answer = self.open(role, cols, rows)
                output = self.read()
                self.assertEqual((answer["shared"], answer["cols"], answer["rows"]), (False, cols, rows))
                self.assertEqual(self.tmux("display-message", "-p", "-t", self.pane_of(role), "#{pane_active}#{window_zoomed_flag}"), b"11\n")
                self.assertEqual(self.call(f"{self.number}/resize", {"cols": 70, "rows": 22}), (200, {"ok": True}))
                wait_for(lambda: (output.states()[-1]["cols"], output.states()[-1]["rows"]) == (70, 22), output.states())
                self.assertEqual(self.call(f"{self.number}/close", {}), (200, {"ok": True}))
                self.assertEqual(output.end(), "closed")
                self.assert_as_before()

    def test_a_window_that_was_zoomed_stays_zoomed(self):
        self.tmux("select-window", "-t", "t:1")
        for zoomed in ("editor", "reader"):
            with self.subTest(zoomed):
                self.tmux("select-pane", "-t", self.pane_of(zoomed))
                self.tmux("resize-pane", "-Z", "-t", self.pane_of(zoomed))
                self.before = self.window()
                self.start() if zoomed == "editor" else self.open()
                self.call(f"{self.number}/close", {})
                self.assert_as_before()

    def test_somebody_else_at_the_window_decides_its_size(self):
        leave = self.attach(120, 40)
        wait_for(lambda: self.window()[0].startswith(b"120x"), self.window())
        before = self.window()
        answer = self.start(cols=60, rows=15)
        self.assertTrue(answer["shared"])
        self.assertNotEqual((answer["cols"], answer["rows"]), (60, 15))
        self.assertEqual((self.window()[0], self.window()[1]), (before[0], before[1]))
        output = self.read()
        self.assertEqual(self.call(f"{self.number}/resize", {"cols": 74, "rows": 18}), (200, {"ok": True}))
        self.assertEqual(self.window()[:2], before[:2])
        leave()
        wait_for(lambda: output.states()[-1]["shared"] is False and output.states()[-1]["cols"] == 74, output.states())
        self.attach(120, 40)
        wait_for(lambda: output.states()[-1]["shared"], output.states())
        wait_for(lambda: self.window()[0] == before[0], (before[0], self.window()[0]))
        self.call(f"{self.number}/close", {})
        self.assertEqual(self.window()[0], before[0])

    def test_nobody_reads_so_the_terminal_closes(self):
        self.patch(patch.object(term, "READER_SECONDS", 1))
        self.patch(patch.object(server, "READER_CHECK_SECONDS", 0.3))
        self.start()
        self.read().close()
        self.assert_as_before()
        wait_for(lambda: not self.httpd.terminals._sessions, "the terminal is still listed")
        self.assertEqual(self.type(b"x")[1]["error"], "not_found")

    def test_a_server_that_is_killed_leaves_the_window_as_it_was(self):
        record = json.loads(self.paths["reader"].read_text())
        code = ("import sys, json, time; sys.path.insert(0, sys.argv[1]); from term_session import Session\n"
                "from pathlib import Path\n"
                "Session([sys.argv[2], '-N', '-L', sys.argv[3]], 'ab' * 8, 'a', json.loads(sys.argv[4]), Path(sys.argv[5]), 100, 30)\n"
                "print('open', flush=True); time.sleep(60)")
        child = subprocess.Popen([sys.executable, "-B", "-c", code, str(LIBRARY / "map"), REAL_TMUX, SOCKET,
                                  json.dumps(record), str(self.paths["reader"])], stdout=subprocess.PIPE)
        self.addCleanup(child.stdout.close)
        self.addCleanup(child.wait)
        self.addCleanup(child.kill)
        self.assertEqual(child.stdout.readline(), b"open\n")
        self.assertNotEqual(self.window(), self.before)
        child.kill()
        self.assert_as_before()

    def other_map(self, role="writer", cols=70, rows=20):
        """A terminal of a second map server, in a process of its own. None when it was refused."""
        code = ("import sys, json; sys.path.insert(0, sys.argv[1])\n"
                "from term_session import Session\nfrom term_window import WindowTaken\nfrom pathlib import Path\n"
                "try: session = Session([sys.argv[2], '-N', '-L', sys.argv[3]], 'cd' * 8, 'b', json.loads(sys.argv[4]),"
                " Path(sys.argv[5]), int(sys.argv[6]), int(sys.argv[7]))\n"
                "except WindowTaken: print('taken', flush=True); sys.exit()\n"
                "print('open', flush=True); sys.stdin.readline(); session.end('closed')")
        child = subprocess.Popen([sys.executable, "-B", "-c", code, str(LIBRARY / "map"), REAL_TMUX, SOCKET,
                                  self.paths[role].read_text(), str(self.paths[role]), str(cols), str(rows)],
                                 stdin=subprocess.PIPE, stdout=subprocess.PIPE)
        for clean in (child.stdin.close, child.stdout.close, child.wait, child.kill):
            self.addCleanup(clean)
        word = child.stdout.readline()
        self.assertIn(word, (b"open\n", b"taken\n"))
        return child if word == b"open\n" else None

    def test_a_team_that_is_open_in_another_map_is_refused(self):
        self.serve()
        self.unlock()
        other = self.other_map()
        self.assertIsNotNone(other)
        taken = self.window()
        status, answer = self.call("open", {"project": PROJECT, "team": "default", "role": "reader",
                                            "cols": 100, "rows": 30})
        self.assertEqual((status, answer), (409, {"error": "other_map", "text": "This team is open in another map."}))
        self.assertEqual(self.window(), taken, "the refusal changed the window")
        other.stdin.write(b"\n")
        other.stdin.flush()
        other.wait(SECONDS)
        self.assert_as_before()
        self.open()
        self.assertIsNone(self.other_map(), "the other map opened it too")
        self.call(f"{self.number}/close", {})
        self.assert_as_before()

    def test_another_map_is_refused_while_a_person_looks_too(self):
        self.start()
        output = self.read()
        leave = self.attach(200, 51)
        wait_for(lambda: output.states()[-1]["shared"], output.states())
        self.assertIsNone(self.other_map(), "two maps at one window")
        leave()
        wait_for(lambda: output.states()[-1]["shared"] is False, output.states())
        self.call(f"{self.number}/close", {})
        self.assertNotIn(b"@wolfmux_map", self.window()[3])

    def test_two_maps_at_the_same_moment_do_not_both_get_the_window(self):
        base = [REAL_TMUX, "-N", "-L", SOCKET]
        look = term_window.is_shown

        def other_first(*arguments):
            shown = look(*arguments)
            with patch.object(term_window, "is_shown", look):
                term_window.take(base, self.pane_of("writer"), "cd" * 8)
            return shown

        with patch.object(term_window, "is_shown", other_first), self.assertRaises(term_window.WindowTaken):
            term_window.take(base, self.pane_of("reader"), "ab" * 8)
        window = self.tmux("display-message", "-p", "-t", "t:0", "#{window_id}").decode().strip()
        term_window.give_back(base, window, "cd" * 8)
        self.assert_as_before()

    def test_a_person_who_comes_and_goes_leaves_the_window_at_their_size(self):
        for cols, rows in ((200, 51), (120, 41)):
            with self.subTest(cols=cols):
                self.start() if cols == 200 else self.open()
                output = self.read()
                leave = self.attach(cols, rows)
                size = f"{cols}x{rows - 1} ".encode()
                wait_for(lambda: output.states()[-1]["shared"] and self.window()[0].startswith(size), self.window())
                time.sleep(0.5)
                there = self.window()
                leave()
                wait_for(lambda: output.states()[-1]["shared"] is False and output.states()[-1]["cols"] == 100,
                         output.states())
                self.call(f"{self.number}/close", {})
                self.assertEqual(self.window()[:3], there[:3])
                self.assertNotIn(b"@wolfmux_map", self.window()[3])

    def test_two_maps_at_the_same_moment_beside_a_person_do_not_both_stay(self):
        leave = self.attach(200, 51)
        real, others = term_session.take, []

        def other_first(*arguments):
            found = real(*arguments)
            if not others:
                others.append(self.other_map())
            return found

        self.serve()
        self.unlock()
        with patch.object(term_session, "take", other_first):
            status, answer = self.call("open", {"project": PROJECT, "team": "default", "role": "reader",
                                                "cols": 100, "rows": 30})
        self.assertIsNotNone(others[0])
        self.assertEqual((status, answer.get("error")), (409, "other_map"))
        self.assertIsNone(self.other_map(), "the refused map took the mark of the other one away")
        leave()
        wait_for(lambda: self.window()[0].startswith(b"70x"), self.window())
        others[0].stdin.write(b"\n")
        others[0].stdin.flush()
        others[0].wait(SECONDS)
        self.assert_as_before()

    def test_the_mark_of_a_client_that_was_killed_does_not_block(self):
        self.serve()
        self.unlock()
        for left in ("client-1", "of,no}client"):
            with self.subTest(left):
                self.tmux("set-option", "-w", "-t", "t:0", "@wolfmux_map_client", left)
                self.open()
                options = self.window()[3]
                self.assertIn(b"@wolfmux_map_client client-", options)
                self.assertNotIn(left.encode() + b"\n", options)
                self.call(f"{self.number}/close", {})
                self.assert_as_before()

    def test_an_open_that_fails_half_way_does_not_lock_the_team_out(self):
        self.serve()
        self.unlock()
        real = term_window.tmux
        for step in ("select-window", "if-shell"):
            with self.subTest(step):
                def fail(base, *arguments, **more):
                    if step in arguments:
                        raise term_window.WindowError
                    return real(base, *arguments, **more)

                with patch.object(term_window, "tmux", fail):
                    status, answer = self.call("open", {"project": PROJECT, "team": "default", "role": "reader",
                                                        "cols": 100, "rows": 30})
                self.assertEqual((status, answer["error"]), (503, "tmux"))
                self.assert_as_before()
                self.assertFalse(self.open()["shared"])
                self.call(f"{self.number}/close", {})
                self.assert_as_before()

    def test_the_mark_of_a_map_that_is_gone_does_not_block(self):
        base = [REAL_TMUX, "-N", "-L", SOCKET]
        gone = subprocess.Popen(["true"])
        gone.wait()
        with patch.object(term_window.os, "getpid", return_value=gone.pid):
            term_window.take(base, self.pane_of("writer"), "cd" * 8)
        self.tmux("set-option", "-w", "-t", "t:0", term_window.CLIENT_MARK, f"client-{gone.pid}")
        self.assertFalse(self.start()["shared"])
        self.call(f"{self.number}/close", {})
        self.assert_as_before()

    def test_a_person_who_leaves_as_the_terminal_closes_finds_the_window_as_it_was(self):
        leave = self.attach(200, 51)
        self.assertTrue(self.start()["shared"])
        session = self.httpd.terminals._sessions[self.number]
        answered, went_on = Event(), Event()
        clients = session._clients

        def late(blocks):
            # The answer that nobody else is there is handled only after the end has begun.
            if blocks is not None and len(blocks[-1]) == 1:
                answered.set()
                went_on.wait(SECONDS)
            clients(blocks)

        session._clients = late
        before = self.window()
        leave()
        self.assertTrue(answered.wait(SECONDS))
        end = Thread(target=session.end, args=("closed",))
        end.start()
        session._helper.wait(SECONDS)
        went_on.set()
        end.join(SECONDS)
        time.sleep(0.5)
        self.assertEqual(self.window()[:3], before[:3])
        self.assertNotIn(b"@wolfmux_map", self.window()[3])

    def test_the_end_waits_for_a_window_that_is_being_taken(self):
        leave = self.attach(200, 51)
        self.assertTrue(self.start()["shared"])
        session = self.httpd.terminals._sessions[self.number]
        before = self.window()
        real, ends = term_session.take, []

        def slow(*arguments):
            ends.append(Thread(target=session.end, args=("closed",)))
            ends[0].start()
            time.sleep(0.5)
            return real(*arguments)

        with patch.object(term_session, "take", slow):
            leave()
            wait_for(lambda: ends, "the window was not taken")
            ends[0].join(SECONDS)
            time.sleep(0.5)
        self.assertEqual(self.window()[:3], before[:3])
        self.assertNotIn(b"@wolfmux_map", self.window()[3])

    def test_the_end_of_the_server_ends_the_terminal(self):
        self.start()
        output = self.read()
        self.httpd.terminals.close()
        self.assertEqual(output.end(), "map_ended")
        self.assert_as_before()

    def test_one_terminal_in_a_team_and_a_new_reader_takes_over(self):
        self.start("reader")
        first = self.read()
        second = self.read()
        wait_for(lambda: first.done, "two readers at once")
        self.open("writer")
        self.assertEqual(second.end(), "closed")
        self.assertEqual(len(self.httpd.terminals._sessions), 1)
        self.call(f"{self.number}/close", {})
        self.assert_as_before()

    def test_a_fifth_terminal_is_refused(self):
        for number in range(term.MAX_SESSIONS + 1):
            name = f"team{number}"
            (self.root / name).mkdir()
            os.mkfifo(self.root / name / "show")
            pane = self.tmux("new-window", "-d", "-P", "-F", "#{pane_id}", "-n", name, "-t", "t:",
                             *self.agent(name)).decode().strip()
            self.record("reader", name, **self.identity(pane))
        self.serve()
        self.unlock()
        body = {"project": PROJECT, "role": "reader", "cols": 100, "rows": 30}
        opened = [self.call("open", {**body, "team": f"team{number}"}) for number in range(term.MAX_SESSIONS)]
        self.assertEqual([status for status, _ in opened], [200] * term.MAX_SESSIONS, opened)
        last = {**body, "team": f"team{term.MAX_SESSIONS}"}
        status, answer = self.call("open", last)
        self.assertEqual((status, answer["error"]), (429, "limit"))
        self.assertEqual(len(self.httpd.terminals._sessions), term.MAX_SESSIONS)
        self.assertEqual(self.call(f"{opened[0][1]['id']}/close", {})[0], 200)
        self.assertEqual(self.call("open", last)[0], 200)

    def test_a_lock_while_a_terminal_opens_ends_it(self):
        self.serve()
        self.unlock()
        real = term.Session

        def lock_first(*arguments):
            session = real(*arguments)
            self.httpd.terminals.grant.end()
            return session

        with patch.object(term, "Session", lock_first):
            status, answer = self.call("open", {"project": PROJECT, "team": "default", "role": "reader",
                                                "cols": 100, "rows": 30})
        self.assertEqual((status, answer["error"]), (403, "grant"))
        self.assertEqual(self.httpd.terminals._sessions, {})
        self.assert_as_before()

    def test_a_lead_with_private_memory_is_not_opened(self):
        self.record("lead", **self.identity(self.pane_of("editor")))
        self.serve()
        self.unlock()
        for role in ("lead", "editor"):  # The same pane under another name is the same pane.
            status, answer = self.call("open", {"project": PROJECT, "team": "default", "role": role, "cols": 80, "rows": 24})
            self.assertEqual((status, answer["error"]), (403, "private"))
        self.assertEqual(self.window(), self.before)

    def test_a_terminal_ends_when_its_pane_becomes_private(self):
        # A lead without private memory opens; then its team gets one.
        settings = self.project / "settings"
        settings.mkdir()
        (settings / "lead.json").write_text("{}")
        self.record("lead", **self.identity(self.pane_of("editor")))
        self.start("lead")
        output = self.read()
        time.sleep(3 * term.TICK_SECONDS)
        self.assertFalse(output.done)
        (settings / "lead.json").write_text('{"autoMemoryDirectory": "/made/up"}')
        self.assertEqual(output.end(), "private")
        status, answer = self.call("open", {"project": PROJECT, "team": "default", "role": "lead", "cols": 80, "rows": 24})
        self.assertEqual((status, answer["error"]), (403, "private"))
        self.assert_as_before()

    def test_a_terminal_ends_when_nobody_can_tell_whether_it_is_private(self):
        self.start()
        output = self.read()

        def fail(*_):
            raise RuntimeError

        with patch.object(self.httpd.terminals._screens, "is_private_pane", fail):
            self.assertEqual(output.end(), "private")

    def test_a_terminal_ends_when_the_map_loses_its_agent(self):
        # A failed walk of the state folder publishes an empty index: the old record proves nothing then.
        self.start()
        output = self.read()
        with patch.object(self.httpd.terminals._feed, "pane_records", lambda: {}):
            self.assertEqual(output.end(), "private")

    def test_no_unread_output_goes_out_after_the_right_ends(self):
        self.serve()
        for reason in ("locked", "idle", "expired"):
            with self.subTest(reason):
                self.unlock()
                self.open()
                session = self.httpd.terminals._sessions[self.number]
                reader = session.attach_reader()
                wait_for(lambda: session._is_live, "no picture came")
                session.next(reader, 0)
                self.show(b"UNREAD-" + reason.encode())
                wait_for(lambda: b"UNREAD-" + reason.encode() in b"".join(session._frames), "no output")
                grant = self.httpd.terminals.grant
                if reason == "locked":
                    grant.end()
                elif reason == "idle":
                    grant._last_key -= term_grant.QUIET_SECONDS + 1
                else:
                    grant._began -= term_grant.GRANT_SECONDS + 1
                grant.check()
                last = session.next(reader, 1)
                self.assertEqual((last[0], json.loads(last[5:])["reason"]), (term_session.END, reason))
                self.assertIsNone(session.next(reader, 0))

    def test_a_lock_reaches_the_reader_of_a_terminal_that_has_ended(self):
        # The last words of a program go out after its end, but not after the right has ended too.
        self.serve()
        for ended in ("agent_ended", "pane_gone"):
            with self.subTest(ended):
                self.unlock()
                self.open()
                terminals = self.httpd.terminals
                session, reader = terminals.read(f"/api/term/{self.number}/out", self.secret)
                wait_for(lambda: session._is_live, "no picture came")
                session.next(reader, 0)
                self.show(b"UNREAD")
                wait_for(lambda: b"UNREAD" in b"".join(session._frames), "no output")
                terminals._drop(session, ended)
                self.assertNotIn(self.number, terminals._sessions)
                self.assertIn(b"UNREAD", b"".join(session._frames))
                terminals.grant.end()
                last = session.next(reader, 1)
                self.assertEqual((last[0], json.loads(last[5:])["reason"]), (term_session.END, ended))
                self.assertIsNone(session.next(reader, 0))
                terminals.leave(session, reader)
                self.assertEqual(terminals._readers, {})

    def test_a_slow_reader_is_handed_little_at_a_time(self):
        # What is handed over can no longer be taken back when the right ends.
        self.start()
        session = self.httpd.terminals._sessions[self.number]
        reader = session.attach_reader()
        wait_for(lambda: session._is_live, "no picture came")
        session.next(reader, 0)
        sent = [term_session.frame(term_session.BYTES, bytes([65 + n]) * 10_000) for n in range(20)]
        session._push(*sent)
        first = session.next(reader, 0)
        self.assertLessEqual(len(first), term_session.HAND_OVER + len(sent[0]))
        got = first
        while part := session.next(reader, 0):
            got += part
        self.assertEqual(got, b"".join(sent))
        self.assertEqual(session._held, 0)
        session._push(*sent)
        session.next(reader, 0)
        self.httpd.terminals.grant.end()
        self.assertEqual(session.next(reader, 0)[0], term_session.END)
        self.assertIsNone(session.next(reader, 0))

    def test_another_process_in_the_pane_is_not_opened(self):
        self.record("reader", **{**self.identity(self.pane_of("reader")), "pane_started": "Mon Dec 28 10:00:00 2026"})
        self.serve()
        self.unlock()
        status, answer = self.call("open", {"project": PROJECT, "team": "default", "role": "reader", "cols": 80, "rows": 24})
        self.assertEqual((status, answer["error"]), (409, "not_running"))

    # --- the CTO lead's own screen ---------------------------------------------------------------------

    def cto(self, pane_of="reader"):
        """A made-up CTO home whose lead runs in the pane of one of the agents here."""
        home = self.data / "cto/home"
        home.mkdir(parents=True)
        self.home_key = project_key(str(home))
        self.cto_id = f"{self.home_key}/cto/lead"
        return self.lead(self.home_key, "cto", home, pane_of)

    def lead(self, project, team, root, pane_of, role="lead"):
        folder = self.data / "state" / project
        folder = folder if team == "default" else folder / "teams" / team
        (folder / "agents").mkdir(parents=True, exist_ok=True)
        (folder / "meta.json").write_text(json.dumps({"root": str(root)}))
        record = {"role": role, "kind": "lead", "family": "opus", "state": "running",
                  **self.identity(self.pane_of(pane_of))}
        (folder / "agents" / f"{role}.json").write_text(json.dumps(record))
        return folder

    def ask_open(self, agent):
        project, team, role = agent.split("/")
        return self.call("open", {"project": project, "team": team, "role": role, "cols": 100, "rows": 30})

    def assert_private(self, agent):
        status, answer = self.ask_open(agent)
        self.assertEqual((status, answer.get("error")), (403, "private"), agent)

    def ask_page(self, path):
        connection = http.client.HTTPConnection("127.0.0.1", self.httpd.server_port, timeout=20)
        try:
            connection.request("GET", path, headers=self.headers())
            response = connection.getresponse()
            return response.status, json.loads(response.read())
        finally:
            connection.close()

    def open_cto(self):
        status, answer = self.ask_open(self.cto_id)
        self.assertEqual(status, 200, answer)
        self.number, self.seq = answer["id"], 0
        return self.read()

    def test_the_cto_lead_is_refused_while_locked_and_by_the_other_routes_always(self):
        self.cto()
        self.serve()

        chat = self.ask_page(f"/api/chat?agent={self.cto_id}")  # Its notes with the map, never its screen.

        def assert_other_routes():
            self.assertEqual(self.ask_page(f"/api/live?agent={self.cto_id}"), (403, {"why": "private"}))
            self.assertEqual(self.ask_page(f"/api/chat?agent={self.cto_id}"), chat)

        self.assertEqual(self.ask_open(self.cto_id)[1]["error"], "grant")
        self.assertEqual(self.call("state")[1]["private_agent"], self.cto_id)
        assert_other_routes()
        self.unlock()
        assert_other_routes()
        output = self.open_cto()
        self.show(b"THE-CTO-SCREEN")
        wait_for(lambda: b"THE-CTO-SCREEN" in output.text(), "no output")
        assert_other_routes()

    def test_an_unlocked_tab_shows_the_cto_lead_and_types_into_it_and_no_other_tab_does(self):
        self.cto()
        self.serve()
        self.unlock()
        old = self.secret
        self.unlock()
        output = self.open_cto()
        self.show(b"THE-CTO-SCREEN")
        wait_for(lambda: b"THE-CTO-SCREEN" in output.text(), "no output")
        self.assertEqual(self.type(b"hello\r"), (200, {"ok": True}))
        wait_for(lambda: self.keys() == b"hello\r", "the keys did not come")
        time.sleep(3 * term.TICK_SECONDS)
        self.assertFalse(output.done, "the check that repeats ended it")
        mine = self.secret
        for other in (None, old, "made-up"):
            self.secret = other
            for status, answer in (self.ask_open(self.cto_id), self.call(f"{self.number}/out"), self.type(b"no", 2)):
                self.assertEqual((status, answer["error"]), (403, "grant"))
        self.secret = mine
        self.assertEqual(self.keys(), b"hello\r")
        self.assertFalse(output.done)
        self.httpd.terminals.grant.end()
        self.assertEqual(output.end(), "locked")
        self.assertEqual(self.ask_open(self.cto_id)[1]["error"], "grant")
        self.assert_as_before()

    def test_every_other_private_lead_stays_refused_while_unlocked(self):
        self.cto()
        home = self.data / "cto/home"
        other = self.root / "home"  # A folder of the same name in another place.
        other.mkdir()
        key = project_key(str(other))
        leads = [(key, "default", other, "lead"), (key, "cto", other, "lead"),
                 (self.home_key, "map", home, "lead"), (self.home_key, "default", home, "lead"),
                 (self.home_key, "cto", home, "deputy"),
                 ("home-000000", "cto", home, "lead")]  # Another project's folder that names the CTO home.
        for project, team, root, role in leads:
            self.lead(project, team, root, "writer", role)
        self.serve()
        self.unlock()
        for project, team, _, role in leads:
            self.assert_private(f"{project}/{team}/{role}")
        self.assertEqual(self.ask_open(self.cto_id)[0], 200)

    def test_the_cto_pane_is_refused_under_another_name(self):
        self.cto()  # The pane that the record of reader names too.
        self.serve()
        self.unlock()
        self.assert_private(f"{PROJECT}/default/reader")
        self.assertEqual(self.ask_open(self.cto_id)[0], 200)

    def test_the_cto_record_on_the_process_of_another_private_lead_is_refused(self):
        self.cto(pane_of="editor")
        self.record("lead", **self.identity(self.pane_of("editor")))
        self.serve()
        self.unlock()
        self.assert_private(self.cto_id)

    def test_an_unclear_cto_home_is_refused(self):
        folder = self.cto()
        home, away, meta = self.data / "cto/home", self.root / "away", folder / "meta.json"
        named = meta.read_text()
        self.serve()
        self.unlock()

        def link():
            home.rename(away)
            home.symlink_to(away)

        def unlink():
            home.unlink()
            away.rename(home)

        def name_again():
            meta.write_text(named)

        for why, change, back in (
            ("missing", lambda: home.rename(away), lambda: away.rename(home)),
            ("a link", link, unlink),
            ("unreadable", lambda: home.chmod(0), lambda: home.chmod(0o700)),
            ("another root", lambda: meta.write_text(json.dumps({"root": str(self.root)})), name_again),
            ("no root", lambda: meta.write_text("[]"), name_again),
            ("no record", meta.unlink, name_again),
            ("a pipe", lambda: (meta.unlink(), os.mkfifo(meta)), lambda: (meta.unlink(), name_again())),
        ):
            with self.subTest(why):
                change()
                try:
                    self.assert_private(self.cto_id)
                    self.assertNotIn("private_agent", self.call("state")[1])
                finally:
                    back()
        self.assertEqual(self.ask_open(self.cto_id)[0], 200)

    def test_the_cto_terminal_ends_when_its_home_or_its_pane_is_no_longer_clear(self):
        self.cto(pane_of="editor")
        self.serve()
        self.unlock()
        output = self.open_cto()
        home, away = self.data / "cto/home", self.root / "away"
        home.rename(away)
        self.assertEqual(output.end(), "private")
        away.rename(home)
        output = self.open_cto()
        self.record("lead", **self.identity(self.pane_of("editor")))  # Another private lead, the same process.
        self.feed._recorded_state()
        self.assertEqual(output.end(), "private")

    def start_cto_with_the_switch(self):
        self.cto()
        self.patch(patch.object(MapHandler, "says_person", lambda handler: handler.one_header(term.PERSON_HEADER) == "1"))
        self.serve()
        self.switch()
        self.standing.turn_on()
        self.person = True
        self.new_page()

    def test_with_the_switch_the_cto_lead_opens_on_a_press_and_no_other_private_lead_does(self):
        self.lead("other", "memory", self.data / "other", "editor")
        self.start_cto_with_the_switch()
        self.person = False
        self.assertEqual(self.ask_open(self.cto_id)[1]["error"], "person")
        self.person = True
        output = self.open_cto()
        self.assertEqual(self.type(b"a"), (200, {"ok": True}))
        wait_for(lambda: self.keys() == b"a", f"other keys came: {self.keys()!r}")
        self.new_page()  # A reload: the screen is gone, and needs a press again.
        self.assertEqual(output.end(), "locked")
        self.person = False
        self.assertEqual(self.ask_open(self.cto_id)[1]["error"], "person")
        self.person = True
        with patch.object(self.httpd.live, "is_private_pane", lambda *_: True):
            self.assert_private("other/memory/lead")

    def test_the_switch_is_not_enough_for_the_cto_lead_when_that_is_turned_around(self):
        self.start_cto_with_the_switch()
        with patch.object(term_grant, "CTO_LEAD_WITH_STANDING", False):
            status, answer = self.ask_open(self.cto_id)
            self.assertEqual((status, answer["error"]), (403, "unlock"))
            self.open("editor")  # Every other agent still opens.
            self.unlock()
            self.open_cto()

    def test_with_the_switch_the_cto_screen_closes_after_a_time_without_a_key_and_opens_again(self):
        self.start_cto_with_the_switch()
        self.patch(patch.object(term, "TICK_SECONDS", 0.1))
        real, clock = time.monotonic, time.time
        quiet = term_grant.QUIET_SECONDS
        now = {"awake": 0, "asleep": 0}
        self.patch(patch.object(term, "monotonic", lambda: real() + now["awake"]))
        self.patch(patch.object(term, "time", lambda: clock() + now["awake"] + now["asleep"]))
        output = self.open_cto()
        now["awake"] += quiet - 60
        self.assertEqual(self.type(b"a"), (200, {"ok": True}))
        now["awake"] += quiet - 60
        time.sleep(0.5)
        self.assertEqual(self.type(b"b"), (200, {"ok": True}))  # A key starts the time anew.
        now["awake"] += quiet + 1
        self.assertEqual(output.end(), "idle")
        output = self.open_cto()  # The right is still there: a press is enough.
        now["asleep"] += quiet + 1
        self.assertEqual(output.end(), "idle")
        wait_for(lambda: self.httpd.terminals._quiet == {}, "its clock is left behind")
        self.open("editor")
        now["awake"] += quiet + 1
        time.sleep(0.5)
        self.assertEqual(self.type(b"c"), (200, {"ok": True}))  # Only the CTO lead's screen closes.

    def ask_output(self):
        output = Output(self.httpd.server_port, self.number, self.headers())
        self.addCleanup(output.close)
        return output.status

    def test_with_the_switch_the_cto_screen_needs_a_press_after_its_output_was_cut(self):
        """The Mac app cuts the output at a screen lock, and the page asks for it again by itself."""
        self.start_cto_with_the_switch()
        output = self.open_cto()
        self.person = False
        output.close()
        wait_for(lambda: self.number not in self.httpd.terminals._sessions, "the terminal waits for a new reader")
        self.assertEqual(self.ask_output(), 404)
        self.assertEqual(self.ask_open(self.cto_id)[1]["error"], "person")
        self.person = True
        output = self.open_cto()
        # A short lock: the page asks again before the server knows that its first reader has gone.
        self.assertEqual(self.ask_output(), 404)
        self.assertEqual(output.end(), "closed")
        self.open_cto()

    def test_with_the_switch_any_other_agent_goes_on_after_its_output_was_cut(self):
        output = self.start_with_the_switch() and self.read()
        self.person = False
        output.close()
        time.sleep(2 * server.READER_CHECK_SECONDS)
        self.assertEqual(self.read().status, 200)

    def test_with_the_code_the_cto_screen_goes_on_after_its_output_was_cut(self):
        self.cto()
        self.serve()
        self.unlock()
        self.open_cto().close()
        time.sleep(2 * server.READER_CHECK_SECONDS)
        self.assertEqual(self.read().status, 200)

    def test_a_key_right_after_a_long_sleep_does_not_reach_the_cto_screen(self):
        self.start_cto_with_the_switch()
        self.patch(patch.object(term, "TICK_SECONDS", 3600))  # The Mac just woke: no tick has come yet.
        clock, asleep = time.time, {"seconds": 0}
        self.patch(patch.object(term, "time", lambda: clock() + asleep["seconds"]))
        output = self.open_cto()
        asleep["seconds"] = term_grant.QUIET_SECONDS + 1
        self.assertEqual(self.type(b"a")[0], 404)
        self.assertEqual(output.end(), "idle")
        self.assertEqual(self.keys(), b"")
        self.open_cto()  # The right is still there: a press is enough.

    def test_nothing_of_the_cto_screen_is_left_anywhere(self):
        self.cto()
        self.assert_nothing_left(self.open_cto)

    # --- use, load, traces ---------------------------------------------------------------------------

    def in_use(self, role="reader"):
        script = (f'. "{LIBRARY}/lib/tmuxctl.sh"; tmx() {{ "{REAL_TMUX}" -L {SOCKET} "$@"; }}\n'
                  'now_epoch() { date +%s; }; tm_pane_in_use "$1"; rc=$?; echo "$rc $TM_IN_USE_WHY"')
        done = subprocess.run(["/bin/bash", "-c", script, "x", self.pane_of(role)], stdout=subprocess.PIPE,
                              stderr=subprocess.PIPE, timeout=SECONDS)
        self.assertRegex(done.stdout, rb"^[01] ", done.stderr)
        return done.stdout.startswith(b"0")

    def test_the_pane_counts_as_used_only_while_the_human_uses_it(self):
        self.assertFalse(self.in_use())  # No client at all.
        self.start()
        self.read()
        self.assertFalse(self.in_use())
        self.assertEqual(self.call(f"{self.number}/focus", {"focused": True}), (200, {"ok": True}))
        wait_for(self.in_use, "focus did not count")
        self.assertFalse(self.in_use("writer"))
        self.call(f"{self.number}/focus", {"focused": False})
        self.tmux("set-option", "-p", "-t", self.pane_of("reader"), term_session.USE_MARK, str(int(time.time()) - 3600))
        self.assertFalse(self.in_use())
        self.type(b"x")
        wait_for(self.in_use, "a key did not count")

    def test_a_quiet_terminal_costs_nearly_nothing(self):
        self.patch(patch.object(term, "TICK_SECONDS", 5))
        self.start()
        self.read()
        time.sleep(0.5)
        began = time.process_time()
        time.sleep(3)
        self.assertLess(time.process_time() - began, 0.15)

    def test_nothing_typed_or_shown_is_left_anywhere(self):
        self.assert_nothing_left(lambda: self.open() and self.read())

    def assert_nothing_left(self, open_and_read):
        printed = io.StringIO()
        with contextlib.redirect_stdout(printed), contextlib.redirect_stderr(printed):
            self.serve()
            self.unlock()
            output = open_and_read()
            self.show(b"SHOWN-7391")
            self.type(b"TYPED-7391")
            wait_for(lambda: b"SHOWN-7391" in output.text(), "no output")
            self.call(f"{self.number}/close", {})
        self.assertNotIn("7391", printed.getvalue())
        for path in self.data.rglob("*"):
            if path.is_file():
                self.assertNotIn(b"7391", path.read_bytes(), path)

    # --- the real page in a real browser ---------------------------------------------------------------

    @unittest.skipUnless(BROWSER, "set WOLFMUX_PREVIEW_CHROMIUM, and NODE_PATH to a folder with playwright")
    def test_the_real_page_in_a_wide_window(self):
        self.use_the_page("1440")

    @unittest.skipUnless(BROWSER, "set WOLFMUX_PREVIEW_CHROMIUM, and NODE_PATH to a folder with playwright")
    def test_the_real_page_in_a_narrow_window(self):
        self.use_the_page("390")

    @unittest.skipUnless(BROWSER, "set WOLFMUX_PREVIEW_CHROMIUM, and NODE_PATH to a folder with playwright")
    def test_with_the_switch_the_real_page_types_with_no_code_until_it_is_off(self):
        self.patch(patch.object(MapHandler, "says_person", lambda _: True))  # The Mac app says this, never the page.
        self.serve(server.load_assets(LIBRARY / "map/web"))
        self.switch()
        self.standing.turn_on()
        page, reached, go = self.work_the_page("1440", "switch")
        reached("typed")
        wait_for(lambda: self.keys() == b"a", f"other keys came: {self.keys()!r}")
        go()
        reached("typed again")
        wait_for(lambda: self.keys() == b"ab", f"other keys came: {self.keys()!r}")
        self.standing.turn_off()
        go()
        reached("locked")
        self.assertEqual(self.keys(), b"ab", "a key came after the switch was off")
        self.assert_as_before()
        go()
        self.assertEqual(page.wait(SECONDS), 0)

    @unittest.skipUnless(BROWSER, "set WOLFMUX_PREVIEW_CHROMIUM, and NODE_PATH to a folder with playwright")
    def test_in_the_app_one_press_and_a_yes_open_the_cto_lead_and_the_page_can_only_ask(self):
        self.cto()
        self.patch(patch.object(MapHandler, "says_person", lambda _: True))  # The Mac app says this, never the page.
        self.serve(server.load_assets(LIBRARY / "map/web"))
        self.switch()
        page, reached, go = self.work_the_page("1440", "app")
        reached("turn on elsewhere")
        self.standing.turn_on()
        go()
        reached("turn off elsewhere")
        self.standing.turn_off()
        go()
        reached("moved on")
        self.standing.turn_on()  # What the app does after the proof.
        go()
        reached("nothing opened")
        self.standing.turn_off()
        go()
        reached("prompt")
        self.standing.turn_on()
        go()
        reached("typed")
        wait_for(lambda: self.keys() == b"a", f"other keys came: {self.keys()!r}")
        go()
        self.assertEqual(page.wait(SECONDS), 0)

    def work_the_page(self, width, *scenario):
        """tests/map/term-page.cjs works the page; the test is the human's terminal, the agent and tmux."""
        shots = Path(os.environ.get("MAP_TERM_SHOTS") or self.root)
        page = subprocess.Popen(
            ["node", str(LIBRARY.parents[1] / "tests/map/term-page.cjs"),
             f"http://127.0.0.1:{self.httpd.server_port}", self.httpd.key, width, str(shots), *scenario],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        self.addCleanup(page.communicate)
        self.addCleanup(page.kill)

        def reached(words):
            line = page.stdout.readline().strip()
            if not line.startswith(words):
                self.fail(f"wanted {words!r}, the page said {line!r}: {page.stderr.read()}")
            return line[len(words):].strip()

        def go():
            page.stdin.write("go\n")
            page.stdin.flush()

        return page, reached, go

    def use_the_page(self, width):
        self.serve(server.load_assets(LIBRARY / "map/web"))
        page, reached, go = self.work_the_page(width)
        self.assertEqual(self.confirm(reached("code")), 0)
        go()
        reached("typed")
        first = b"hello\r\x02\x1b[A"
        wait_for(lambda: self.keys() == first, "not the keys of the page")
        self.show(b"\r\nANSWER-42")
        # Only a real wheel turn, and only for a program that asked for the mouse in SGR, sends anything.
        for name, modes in (("off", b"\x1b[?1049h"), ("on without SGR", b"\x1b[?1003h"), ("on", b"\x1b[?1006h"),
                            ("on, no focus", b""), ("on, a script", b""), ("on, clicks", b"\x1b[6n\x1b[c"),
                            ("reset", b"\x1bc\x1b[?1003h")):
            go()
            reached("wheel " + name)
            had = self.keys()
            self.show(modes + b"\x1b[HMODE " + name.encode() + b".\x1b[K")
            go()
            reached("wheeled")
            time.sleep(.3)
            came = self.keys()[len(had):]
            if name == "on":
                self.assertRegex(came, rb"\A(\x1b\[<64;5;5M)+(\x1b\[<65;5;5M)+\Z")
            elif name == "on, clicks":  # tmux answers the program's two questions itself; the page adds nothing.
                self.assertRegex(came, rb"\A\x1b\[\d+;\d+R\x1b\[\?[\d;]+c\Z")
            else:
                self.assertEqual(came, b"", f"mouse mode {name}")
        first = self.keys()
        go()
        reached("refuse")
        self.tmux("set-option", "-w", "-t", "t:0", "synchronize-panes", "on")
        go()
        reached("refused")
        self.tmux("set-option", "-wu", "-t", "t:0", "synchronize-panes")
        go()
        reached("typed again")
        wait_for(lambda: self.keys() == first + b"y", "the refused key came, or the next one did not")
        self.show(b"\x1b[?1003h\x1b[?1006h")  # The wheel is turned once more after the lock.
        go()
        reached("locked")
        wait_for(lambda: not self.httpd.terminals._sessions, "the terminal outlived the lock")
        self.assert_as_before()
        self.assertEqual(self.keys(), first + b"y", "the wheel reached the program after the lock")
        go()
        reached("done")
        self.assertEqual(page.wait(SECONDS), 0)


class Touch(Panes):
    """One touch, one agent. The key is made of software, and the app's side is a request on the native path."""
    person = True

    def setUp(self):
        super().setUp()
        self.patch(patch.object(MapHandler, "says_person", lambda handler: handler.one_header(term.PERSON_HEADER) == "1"))
        self.key = Key(self.root)
        self.serve()
        self.switch()
        self.enroll()
        self.rights = self.httpd.terminals.touch

    def enroll(self):
        for name in ("KEY_PARENT", "KEY_OWNER"):  # Set back after the test.
            self.patch(patch.object(touch, name, getattr(touch, name)))
        self.place = KeyPlace(self.root).use()
        self.place.store(self.key.public)

    def native(self, path, body):
        ours, theirs = socket.socketpair()
        with ours, theirs:
            raw = json.dumps(body).encode()
            ours.sendall(f"POST {path} HTTP/1.1\r\nContent-Length: {len(raw)}\r\n\r\n".encode() + raw)
            server.NativeHandler(theirs, server.NATIVE_ADDRESS, self.httpd)
            theirs.close()
            answer = b"".join(iter(lambda: ours.recv(65536), b""))
        head, _, body = answer.partition(b"\r\n\r\n")
        return int(head.split()[1]), json.loads(body)

    def ask(self, access="read", role="reader", ticket="t" * 43, project=PROJECT, team="default"):
        return self.native("/terminal/ask", {"project": project, "team": team, "role": role, "access": access, "ticket": ticket})

    def answer(self, asked, key=None):
        return self.native("/terminal/answer", {"id": asked["id"], "signature": (key or self.key).sign(message_of(asked))})

    def collect(self, ticket="t" * 43):
        self.secret = None
        status, answer = self.call("collect", {}, self.headers(**{term.TICKET_HEADER: ticket}))
        if status == 200:
            self.secret = answer["secret"]
        return status, answer

    def touched(self, access="read", role="reader"):
        status, asked = self.ask(access, role)
        self.assertEqual(status, 200, asked)
        self.assertEqual(self.answer(asked), (200, {"state": "open"}))
        status, answer = self.collect()
        self.assertEqual(status, 200, answer)
        return answer

    def try_open(self, role="reader"):
        return self.call("open", {"project": PROJECT, "team": "default", "role": role, "cols": 100, "rows": 30})

    def assert_refused(self, answer, status, error):
        self.assertEqual((answer[0], answer[1].get("error")), (status, error), answer)

    def assert_closed(self):
        self.assert_refused(self.collect(), 403, "grant")
        self.assertIsNone(self.rights._right)

    def later(self, seconds):
        """The clock of the right goes on, and no other clock."""
        self.patch(patch.object(term_touch, "time", lambda: time.time() + seconds))

    def test_what_is_signed_names_the_agent_the_pane_and_the_right(self):
        _, asked = self.ask("type")
        body = json.loads(asked["body"])
        item, = body["list"]["items"]
        pane = self.identity(self.pane_of("reader"))
        self.assertEqual(item, {
            "agent": f"{PROJECT}/default/reader", "access": "type", "tmux": SOCKET, "pane": pane["pane_id"],
            "pid": pane["pane_pid"], "started": pane["pane_started"], "server": self.rights._server, "lasts": 3600})
        self.assertEqual(body["list"]["kind"], "terminal")
        for part in ("reader", PROJECT, "read this terminal and type into it", "1 hour"):
            self.assertIn(part, body["text"])
        self.assertIn("Nothing can be typed", json.loads(self.ask("read")[1]["body"])["text"])

    def test_a_touch_to_read_shows_the_screen_and_takes_no_key(self):
        answer = self.touched("read")
        self.assertEqual(answer["touch"], {"agent": f"{PROJECT}/default/reader", "access": "read"})
        self.assertAlmostEqual(answer["until"], time.time() + 3600, delta=5)
        self.open()
        output = self.read()
        self.assert_refused(self.type(b"x"), 403, "touch")
        self.assert_refused(self.call(f"{self.number}/focus", {"focused": True}), 403, "touch")
        self.assertEqual(self.call(f"{self.number}/resize", {"cols": 90, "rows": 20})[0], 200)
        self.assertEqual(self.keys(), b"")
        self.assertEqual(self.call("state")[1]["state"], "open")
        self.assertEqual(self.call(f"{self.number}/close", {})[0], 200)
        self.assertEqual(output.end(), "closed")
        self.assert_refused(self.try_open(), 403, "grant")
        text = touch.answers(str(self.data))[-1]["text"]
        self.assertIn("reader", text)
        self.assertIn("read this terminal", text)

    def test_a_touch_to_type_types_only_for_the_person(self):
        self.touched("type")
        self.person = False
        self.assert_refused(self.try_open(), 403, "person")
        self.person = True
        self.open()
        self.read()
        self.assertEqual(self.type(b"x")[0], 200)
        wait_for(lambda: self.keys() == b"x", "the key did not arrive")
        self.person = False
        self.assert_refused(self.type(b"y"), 403, "person")
        self.assertEqual(self.keys(), b"x")

    def test_the_right_is_for_one_agent_and_one_open(self):
        self.touched("type")
        self.assert_refused(self.try_open("writer"), 403, "touch")
        self.open()
        self.assert_refused(self.try_open(), 403, "touch")
        for path in (f"{'0' * 16}/resize", f"{'0' * 16}/in", f"{'0' * 16}/close"):
            self.assert_refused(self.call(path, {}), 403, "touch")
        self.assertEqual(Output(self.httpd.server_port, "0" * 16, self.headers()).status, 403)

    def test_of_two_opens_at_once_one_wins(self):
        self.touched()
        target = self.rights._right.target
        self.assertEqual([self.rights.start_open(self.secret, target) for _ in range(2)], [True, False])
        self.rights.end_open(self.secret, None)
        found = []
        threads = [Thread(target=lambda: found.append(self.try_open()[0])) for _ in range(4)]
        for thread in threads:
            thread.start()
        for thread in threads:
            thread.join()
        self.assertEqual(sorted(found), [200, 403, 403, 403])

    def test_only_the_ticket_of_the_press_collects_and_once(self):
        asked = self.ask()[1]
        self.assertEqual(self.collect()[0], 403)  # No touch yet.
        self.assertEqual(self.answer(asked)[0], 200)
        self.assertEqual([self.collect(ticket)[0] for ticket in ("u" * 43, "", "t" * 43, "t" * 43)], [403, 403, 200, 403])

    def test_of_two_collects_at_once_one_wins(self):
        self.answer(self.ask()[1])
        headers, found = self.headers(**{term.TICKET_HEADER: "t" * 43}), []
        threads = [Thread(target=lambda: found.append(self.call("collect", {}, headers)[0])) for _ in range(4)]
        for thread in threads:
            thread.start()
        for thread in threads:
            thread.join()
        self.assertEqual(sorted(found), [200, 403, 403, 403])

    def test_a_right_that_nobody_collects_or_opens_in_time_is_over(self):
        self.answer(self.ask()[1])
        self.later(31)
        self.assertEqual(self.collect()[0], 403)
        self.patch(patch.object(term_touch, "time", time.time))
        self.touched()
        self.later(31)
        self.assert_refused(self.try_open(), 403, "grant")

    def test_the_page_cannot_reach_the_native_path_and_a_browsers_server_gives_nothing(self):
        for path in server.NATIVE_TOUCH_PATHS:
            connection = http.client.HTTPConnection("127.0.0.1", self.httpd.server_port, timeout=20)
            self.addCleanup(connection.close)
            connection.request("POST", path, b"{}", self.headers())
            self.assertGreaterEqual(connection.getresponse().status, 400)
        self.answer(self.ask()[1])
        self.httpd.terminals.standing = None
        self.assertEqual(self.collect()[0], 403)
        self.assertEqual(self.ask()[0], 403)

    def test_a_signature_works_once_in_time_and_only_from_the_key(self):
        other = Key(self.root, "other")
        asked = self.ask()[1]
        self.assertEqual(self.answer(asked, other)[0], 409)
        self.assertEqual(self.answer(asked)[0], 409)  # The number is used up.
        self.assert_closed()
        asked = self.ask()[1]
        self.assertEqual(self.answer(asked)[0], 200)
        self.assertEqual(self.answer(asked)[0], 409)
        self.collect()
        asked = self.ask()[1]
        self.later(200)
        self.assertEqual(self.answer(asked)[0], 409)

    def test_a_newer_question_ends_the_older_one_and_not_the_right_that_runs(self):
        first = self.ask()[1]
        second = self.ask("type")[1]
        self.assertEqual(self.answer(first)[0], 409)
        self.assertEqual(self.answer(second)[0], 200)
        self.collect()
        self.open()
        self.ask()
        self.assertEqual(self.type(b"x")[0], 200)

    def test_an_accepted_touch_ends_the_terminal_before_it(self):
        self.touched("type")
        self.open()
        output = self.read()
        first = self.secret
        self.touched("read", "writer")
        self.assertEqual(output.end(), "locked")
        self.assertNotEqual(self.secret, first)
        self.open("writer")

    def test_an_answer_list_and_a_terminal_cannot_stand_in_for_each_other(self):
        asked = self.ask()[1]
        plan = {"v": 1, "id": asked["id"], "kind": "unblock", "items": [{"n": 0, "task": "t1", "title": "x", "reason": "y"}]}
        answers = touch.challenge(str(self.data), plan, "x", time.time())
        self.assertEqual(self.native("/terminal/answer", {
            "id": asked["id"], "signature": self.key.sign(message_of(answers))})[0], 409)
        self.assert_closed()
        asked = self.ask()[1]
        proof = touch.accept(str(self.data), json.loads(asked["body"])["list"], self.key.sign(message_of(asked)), time.time())
        tree = Path(self.root) / "tree"  # A copy, because teamctl has one fixed place for the key.
        for part in ("bin", "config"):
            shutil.copytree(LIBRARY.parent.parent / part, tree / part, symlinks=True,
                            ignore=shutil.ignore_patterns("build", "node_modules"))
        self.place.use_in(tree)
        teamctl = str(tree / "bin/teamctl")
        with open(tree / "config/wolfmux/lib/operator.sh", "a") as library:  # As if the Mac app called, not an agent.
            library.write("\noperator_under_agent() { return 1; }\noperator_refuse_in_check() { return 0; }\n")
        agent = ("TEAM_ROLE", "BEADS_ACTOR", "TMUX", "TMUX_PANE", "BEADS_DIR")
        environment = {name: value for name, value in os.environ.items()
                       if name not in agent and not name.startswith("WOLFMUX_")}
        environment |= {"WOLFMUX_HOME": str(tree / "config/wolfmux"), "WOLFMUX_DATA": str(self.data),
                        "WOLFMUX_TMUX_SOCKET": SOCKET}
        subprocess.run(["git", "init", "-q", str(tree)], check=True, timeout=COMMAND_SECONDS)  # teamctl wants a project.
        for words, given, reason in (
                (("item", "0"), json.dumps(proof), b"The project is not the one you confirmed."),
                (("answer", asked["id"]), proof["signature"], b"this list is no longer waiting")):
            done = subprocess.run([teamctl, "map", "touch", *words], input=given.encode(), env=environment, cwd=tree,
                                  capture_output=True, timeout=COMMAND_SECONDS)
            self.assertEqual((done.returncode, done.stdout), (77, b""), done)
            self.assertIn(reason, done.stderr)

    def test_a_changed_question_file_or_a_record_that_cannot_be_written_opens_nothing(self):
        asked = self.ask()[1]
        path = self.data / "map/touch" / f"open-{asked['id']}.json"
        path.write_text(json.dumps({**json.loads(path.read_text()), "number": "0" * 64}))
        self.assertEqual(self.answer(asked)[0], 409)
        self.assert_closed()
        asked = self.ask()[1]
        (self.data / "map/touch/answers.jsonl").unlink(missing_ok=True)
        (self.data / "map/touch/answers.jsonl").mkdir()
        self.assertEqual(self.answer(asked)[0], 409)
        self.assert_closed()

    def test_an_agent_started_again_during_the_touch_stays_closed(self):
        asked = self.ask()[1]
        self.record("reader", **self.identity(self.pane_of("writer")))
        self.feed._recorded_state()
        self.assert_refused(self.answer(asked), 409, "not_running")
        self.assert_closed()

    def test_the_process_is_compared_at_the_open_too(self):
        self.touched()
        self.record("reader", **self.identity(self.pane_of("writer")))
        self.feed._recorded_state()
        self.assert_refused(self.try_open(), 403, "touch")

    def test_a_right_that_ends_during_an_open_touches_no_pane(self):
        for role in ("reader", "writer"):
            self.touched("type")
            terminals, look = self.httpd.terminals, self.httpd.terminals._proven_record

            def look_and_lock(agent):
                record = look(agent)
                self.rights.end()
                return record

            with patch.object(terminals, "_proven_record", look_and_lock), patch.object(term, "Session") as session:
                self.assert_refused(self.try_open(role), 403, "grant")
            session.assert_not_called()

    def test_a_lock_or_the_switch_during_the_look_at_the_pane_cancels_the_question(self):
        terminals, look = self.httpd.terminals, self.httpd.terminals._proven_record

        def look_and_lock(agent):
            record = look(agent)
            terminals.end_touch()
            return record

        with patch.object(terminals, "_proven_record", look_and_lock):
            self.assert_refused(self.ask(), 409, "ended")
        self.assertIsNone(self.rights._plan)
        self.assertEqual(self.ask()[0], 200)

    def test_a_new_question_ends_the_older_one_also_when_it_is_refused(self):
        asked = self.ask()[1]
        self.assertEqual(self.ask(role="nobody")[0], 404)
        self.assertEqual(self.answer(asked)[0], 409)
        self.assert_closed()

    def test_a_private_screen_is_refused_before_and_after_the_touch_and_at_the_open(self):
        private = lambda: patch.object(self.httpd.live, "is_private_pane", lambda *_: True)
        with private():
            self.assert_refused(self.ask(), 403, "private")
        asked = self.ask()[1]
        with private():
            self.assert_refused(self.answer(asked), 403, "private")
        self.assert_closed()
        self.touched()
        with private():
            self.assert_refused(self.try_open(), 403, "private")
        self.open()
        output = self.read()
        with private():
            self.assertEqual(output.end(), "private")
        wait_for(lambda: self.rights._right is None, "the right outlived its terminal")
        self.assert_refused(self.try_open(), 403, "grant")

    def test_a_touch_never_opens_the_cto_leads_screen(self):
        with patch.object(term, "cto_lead", lambda _: f"{PROJECT}/default/reader"):
            answer = self.ask()
            self.assert_refused(answer, 403, "touch_private")
            self.assertIn("Settings", answer[1]["text"])
        asked = self.ask()[1]
        with patch.object(term, "cto_lead", lambda _: f"{PROJECT}/default/reader"):
            self.assert_refused(self.answer(asked), 403, "touch_private")
        self.touched()
        with patch.object(term, "cto_lead", lambda _: f"{PROJECT}/default/reader"):
            self.assert_refused(self.try_open(), 403, "touch_private")

    def test_lock_the_app_and_the_switch_end_the_right_and_the_question(self):
        ends = (lambda: self.call("lock", {}), lambda: self.native("/terminal/end", {}), lambda: self.standing.turn_on())
        for end in ends:
            asked = self.ask()[1]
            end()
            self.assertEqual(self.answer(asked)[0], 409)
            self.standing.turn_off()
            self.touched()
            self.open()
            output = self.read()
            end()
            self.assertEqual(output.end(), "locked")
            self.assert_refused(self.try_open(), 403, "grant")
            self.standing.turn_off()

    def test_with_the_switch_on_no_touch_is_asked(self):
        self.standing.turn_on()
        self.assert_refused(self.ask(), 409, "switch_on")

    def test_a_page_that_hides_ends_the_right_but_not_the_question_in_the_app(self):
        self.touched()
        self.open()
        output = self.read()
        asked = self.ask()[1]
        self.assertEqual(self.call("close", {})[0], 200)
        self.assertEqual(output.end(), "closed")
        self.assert_refused(self.try_open(), 403, "grant")
        self.assertEqual(self.answer(asked)[0], 200)

    def test_a_code_ends_the_right_by_touch(self):
        self.touched()
        self.open()
        output = self.read()
        self.unlock()
        self.assertEqual(output.end(), "locked")
        self.assertIsNone(self.rights._right)
        self.open("writer")

    def test_an_hour_ends_it_during_the_output_and_half_an_hour_without_a_key(self):
        self.patch(patch.object(term, "TICK_SECONDS", 0.1))
        for access, seconds, reason in (("read", 3601, "expired"), ("type", 1801, "idle")):
            self.touched(access)
            self.open()
            output = self.read()
            with patch.object(term_touch, "time", lambda: time.time() + seconds):
                self.assertEqual(output.end(), reason)
            self.assert_refused(self.try_open(), 403, "grant")
        self.touched("read")
        self.open()
        with patch.object(term_touch, "time", lambda: time.time() + 1801):
            self.assertEqual(self.call("state")[1]["state"], "open")  # Who only reads types no key.

    def test_other_pages_see_that_a_terminal_is_open(self):
        self.touched()
        self.secret = None
        status, seen = self.call("state")
        self.assertEqual((status, seen["state"]), (200, "none"))
        self.assertAlmostEqual(seen["open_until"], time.time() + 3600, delta=5)

    def test_bad_requests_and_names_are_refused(self):
        for fields in ({"access": "all"}, {"ticket": "short"}, {"access": ""}):
            self.assertEqual(self.ask(**fields)[0], 409, fields)
        self.assertEqual(self.ask(role="nobody")[0], 404)
        self.assertEqual(self.native("/terminal/ask", {"project": PROJECT})[0], 400)
        self.assertEqual(self.native("/terminal/answer", {"id": "x", "signature": 1})[0], 400)
        for name in ("a\nb", "a\u202eb", "a\u200bb", "a" * 101, " a", "a\u2028b", "",
                     "x Project: other", "a\u3164b", "a\u0301", "a" * 49):
            with self.assertRaises(term_touch.TouchRefused, msg=repr(name)):
                term_touch._shown_name(name)
        self.assertEqual(term_touch._shown_name("a" * 48), "a" * 48)

    @unittest.skipUnless(BROWSER, "set WOLFMUX_PREVIEW_CHROMIUM, and NODE_PATH to a folder with playwright")
    def test_in_the_app_the_real_page_reads_with_one_touch_and_types_with_another(self):
        self.patch(patch.object(MapHandler, "says_person", lambda _: True))  # The Mac app says this, never the page.
        self.serve(server.load_assets(LIBRARY / "map/web"))
        self.switch()
        self.rights = self.httpd.terminals.touch
        page, reached, go = self.work_the_page("1440", "touch")

        def touch_it(access):
            wish = json.loads(reached("touch"))
            self.assertEqual((wish["role"], wish["access"]), ("reader", access))
            status, asked = self.native("/terminal/ask", wish)
            self.assertEqual(status, 200, asked)
            self.assertEqual(self.answer(asked), (200, {"state": "open"}))
            go()

        touch_it("read")
        reached("reading")
        self.assertEqual(self.keys(), b"")
        go()
        touch_it("type")
        reached("typed")
        wait_for(lambda: self.keys() == b"a", f"other keys came: {self.keys()!r}")
        go()
        reached("left")
        over = lambda: not self.httpd.terminals._sessions and self.rights._right is None
        wait_for(over, "the right outlived the terminal")
        go()
        touch_it("type")
        reached("broke")
        wait_for(over, "the right outlived the terminal that broke")
        go()
        self.assertEqual(page.wait(SECONDS), 0, page.stderr.read())

    def test_without_a_key_the_app_hears_that_none_is_set_up(self):
        self.place.file.unlink()
        self.assert_refused(self.ask(), 409, "setup")


for name in dir(Panes):  # They run once, with the class they stand in.
    if name.startswith("test_"):
        setattr(Touch, name, None)

unittest.main(argv=["map-term", *sys.argv[1:]])
PY

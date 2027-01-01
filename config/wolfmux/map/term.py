"""Live terminals of the map: who may open one, on which pane, and when they end.

Nothing here logs, and no error text holds what was typed or shown.
"""

from __future__ import annotations

import base64
import binascii
import json
import os
from pathlib import Path
import re
import secrets
from threading import Event, Lock, Thread
from time import monotonic, time

from commands import confirm_command
import live
from term_grant import QUIET_SECONDS, Grant, NoticeFailed
from term_session import Session
from term_standing import StandingProblem
from term_touch import Target, TouchRights
from term_window import WindowError, WindowTaken

TERM_PREFIX = "/api/term/"
TERM_PATH = re.compile(r"/api/term/(?:(ask|open|lock|session|close|off|collect)|([0-9a-f]{16})/(in|resize|focus|close))")
OUT_PATH = re.compile(r"/api/term/([0-9a-f]{16})/out")
STATE_PATH = "/api/term/state"
RIGHT_HEADER = "X-Map-Term"
PERSON_HEADER = "X-Map-Person"
TICKET_HEADER = "X-Map-Ticket"
MAX_KEYS = 64 * 1024
MAX_TERM_BODY = 96 * 1024
MAX_SESSIONS = 4
READER_SECONDS = 30
TICK_SECONDS = 5
PROOF_SECONDS = 2
COLS = (20, 400)
ROWS = (5, 200)
CTO_TEAM = "cto"


class TermRefused(Exception):
    def __init__(self, status, code, text, **more):
        super().__init__(code)
        self.status = status
        self.body = {"error": code, "text": text, **more}


NOT_TYPED = {
    "stopped": "This agent's pane takes no more keys.",
    "scrolling": "Somebody scrolls in this pane in tmux.",
    "no_input": "This pane is set in tmux so that keys cannot go to it alone.",
    "order": "Keys came in the wrong order.",
}


def _not_typed(why, repeated):
    if why.unsure:
        what = "It is not known how much was typed. Look at the pane before you go on."
    elif why.typed:
        what = "Only the first part was typed. Look at the pane before you go on."
    else:
        what = "Nothing was typed."
    more = {**({"unsure": True} if why.unsure else {}), **({"repeated": True} if repeated else {})}
    return TermRefused(409, why.code, f"{NOT_TYPED[why.code]} {what}",
                       typed=why.typed, expected=why.expected, **more)


def _bad():
    return TermRefused(400, "bad_request", "The map sent a request that is not valid.")


def _no_terminal():
    return TermRefused(404, "not_found", "There is no such terminal.")


def _locked():
    return TermRefused(403, "grant", "Terminals are locked. Ask again.")


def _fields(body, *names):
    if not isinstance(body, dict) or body.keys() != set(names):
        raise _bad()
    return [body[name] for name in names]


def _whole(value, low, high):
    if type(value) is not int or not low <= value <= high:
        raise _bad()
    return value


def cto_lead(data_dir):
    """The id of the CTO team's lead, or None when anything about its home is unclear.

    The rule of cto_is_home (lib/cto-registry.sh), taken narrower: the home may not be a link, and
    the team's own record must name it. The name of a project or of a team alone proves nothing.
    """
    try:
        data = Path(data_dir).resolve(strict=True)
        home = data / "cto" / "home"
        if home.resolve(strict=True) != home:
            return None
        os.listdir(home)  # Raises unless it is a folder that can be read.
        from confirm import project_key

        project = project_key(str(home))
        meta = data / "state" / project / "teams" / CTO_TEAM / "meta.json"
        if meta.resolve(strict=True) != meta or not meta.is_file():  # A pipe would hold up the check.
            return None
        root = json.loads(meta.read_text(encoding="utf-8"))["root"]
        if not os.path.isabs(root) or Path(root).resolve(strict=True) != home:
            return None
        return f"{project}/{CTO_TEAM}/{live.LEAD_ROLE}"
    except (OSError, ValueError, KeyError, TypeError, RuntimeError):
        return None


class Terminals:
    def __init__(self, feed, screens):
        self._feed = feed
        self._screens = screens
        self._lock = Lock()
        self._opening = Lock()
        self._sessions = {}
        self._readers = {}  # Reader -> its session, also after that left the list: a lock must still reach it.
        self._stop = Event()
        self._ticking = False
        self._quiet = {}  # The last key of a CTO lead's screen under the app's switch, on both clocks.
        self.grant = Grant(self._end_all, on_new=self.end_touch)
        self.touch = TouchRights(lambda: feed.data_dir)  # The app's made-up map has no folder.
        self.standing = None  # The app's switch. Only the server that the app started has one.

    def request(self, method, path, body, ticket, secret, runtime, person=False):
        """The answer to one request, but for the output stream. `person`: the app says that the person acts
        in its window right now."""
        if method == "GET":
            if path != STATE_PATH:
                raise _no_terminal()
            return {**self._state(ticket, secret), **self._private_agent()}
        action, number, session_action = TERM_PATH.fullmatch(path).groups()
        if action == "ask":
            _fields(body)
            return self._ask(runtime)
        if action == "lock":  # From every page of this map: whoever sees that terminals are open can end it.
            _fields(body)
            self.grant.end()
            return {"ok": True}
        if action in ("session", "close", "off"):
            _fields(body)
            return getattr(self, f"_all_{action}")()
        if action == "collect":
            _fields(body)
            return self._collect(ticket)
        by_touch = self._need_right(secret, action or session_action, number)
        if action == "open" or session_action == "in":
            self._need_person(secret, person, by_touch)
        if action == "open":
            return self._open(secret, by_touch, *_fields(body, "project", "team", "role", "cols", "rows"))
        return getattr(self, f"_{session_action}")(self._session(number), body)

    def read(self, path, secret):
        """The session and a new reader for its output."""
        match = OUT_PATH.fullmatch(path)
        if match is None:
            raise _no_terminal()
        self._need_right(secret, "out", match[1])
        session = self._session(match[1])
        self._need_first_reader(session)
        reader = session.attach_reader()
        with self._lock:
            self._readers = {**self._readers, reader: session}
        try:
            self._need_right(secret, "out", match[1])  # Locked since the first question: that lock could not see this reader.
        except TermRefused:
            self.leave(session, reader)
            raise
        return session, reader

    def leave(self, session, reader):
        """The reader of read() has gone."""
        with self._lock:
            needs_press = session.number in self._quiet and session.reason is None
        if needs_press:  # Before the reader is forgotten: until then no other can take its place.
            self._drop(session, "closed")
        session.leave(reader)
        with self._lock:
            self._readers = {known: kept for known, kept in self._readers.items() if known is not reader}

    def _need_first_reader(self, session):
        """A CTO lead's screen under the app's switch comes back only after a press. The app cuts its output at a
        screen lock, and the page asks again by itself, maybe before leave() has seen the cut."""
        with self._lock:
            again = session.number in self._quiet and session in self._readers.values()
        if again:
            self._drop(session, "closed")
            raise _no_terminal()

    def close(self):
        self._stop.set()
        self.grant.close()
        self._end_all("map_ended")

    # --- requests ----------------------------------------------------------------------------------

    def _need_right(self, secret, action, number=None):
        """A code or the switch opens every agent. A touch opened one, and only for what it named.
        True for a touch: the caller keeps that answer, because the right can end while the request still runs."""
        self._check_touch()
        if self.touch.holds(secret):
            if not self.touch.allows(secret, action, number):
                raise TermRefused(403, "touch", "Your touch does not allow this. Ask for a new one.")
            return True
        if not self.grant.accepts(secret):
            raise _locked()
        return False

    def _need_person(self, secret, person, by_touch):
        """A right without an end types only for the person, not for a fault in the page."""
        if not person and (by_touch or self.grant.is_standing(secret)):
            raise TermRefused(403, "person", "Click the screen and type again.")

    def _all_session(self):
        answer = self.grant.session()
        if answer is None:
            raise _locked()
        return answer

    def _all_close(self):
        """The page hides or goes. The right stays, but not one by touch."""
        self._end_all("closed")
        return {"ok": True}

    def _all_off(self):
        """The page can turn the app's switch off. It has no way to turn it on."""
        if self.standing is None:
            raise _locked()
        try:
            self.standing.turn_off()
        except StandingProblem as problem:
            raise TermRefused(500, "off_unsure", str(problem)) from None
        return {"ok": True}

    def _session(self, number):
        with self._lock:
            session = self._sessions.get(number)
        if session is None:
            raise _no_terminal()
        return session

    def _state(self, ticket, secret):
        self._check_touch()
        by_touch = self.touch.state(secret)
        if by_touch is not None:
            return {**by_touch, "open_until": by_touch["until"]}
        try:
            answer = self.grant.state(ticket, secret)
            until = self.touch.until()
            return answer if until is None else {**answer, "open_until": until}
        except NoticeFailed:
            raise TermRefused(503, "notice", "This Mac could not show the notice that terminals are open, "
                                             "so they stay locked. Ask again.") from None

    def _ask(self, runtime):
        library = Path(__file__).resolve().parent.parent
        try:
            if runtime is None:
                raise OSError
            words = ("terminal", "--trial") if runtime.trial else ("terminal",)
            command = confirm_command(self._feed.teamctl, self._feed.data_dir, library, words)
            if command is None or live.TMUX is None:
                raise OSError
            return {**self.grant.ask(runtime.directory), "command": command}
        except OSError:
            raise TermRefused(503, "unavailable", "Terminals cannot be opened on this map.") from None

    def _open(self, secret, by_touch, project, team, role, cols, rows):
        cols, rows = _whole(cols, *COLS), _whole(rows, *ROWS)
        if not all(isinstance(name, str) and name for name in (project, team, role)):
            raise _bad()
        agent = f"{project}/{team}/{role}"
        with self._opening:
            record = self._proven_record(agent)
            is_cto = agent == cto_lead(self._feed.data_dir)
            if by_touch:
                self._need_touched(is_cto)
            if is_cto and not self.grant.may_open_cto_lead(secret):
                raise TermRefused(403, "unlock", "This screen needs an unlock of its own.")
            base = [live.TMUX, "-N", "-L", self._socket()]
            if by_touch and not self.touch.start_open(secret, self._target(agent, record)):
                if not self.touch.holds(secret):
                    raise _locked()
                raise TermRefused(403, "touch", "Your touch was for another terminal, or it is used up. Ask for a new one.")
            opened = None
            try:
                self._make_room(agent, project, team)
                number = secrets.token_hex(8)
                folder = Path(self._feed.data_dir) / "state" / project
                folder = folder if team == "default" else folder / "teams" / team
                try:
                    session = Session(base, number, agent, record, folder / "agents" / f"{role}.json", cols, rows)
                except WindowTaken:
                    raise TermRefused(409, "other_map", "This team is open in another map.") from None
                except (WindowError, OSError):
                    raise TermRefused(503, "tmux", "The terminal could not be opened. Try again.") from None
                opened = number
            finally:
                if by_touch:
                    self.touch.end_open(secret, opened)
            with self._lock:
                self._sessions = {**self._sessions, number: session}
                if is_cto and self.grant.is_standing(secret):
                    self._quiet = {**self._quiet, number: (monotonic(), time())}
                start = not self._ticking
                self._ticking = True
        if self._stop.is_set():
            session.end("map_ended")
        if start:
            Thread(target=self._tick, daemon=True).start()
        # Locked while this one opened: the lock could not see it yet.
        if not (self.touch.allows(secret, "out", number) if by_touch else self.grant.accepts(secret)):
            self._drop(session, "locked")
            raise _locked()
        if by_touch and session.reason is not None:
            self.touch.ended(number)
        size = session.size
        return {"id": number, "shared": session.shared, "cols": size[0], "rows": size[1]}

    # --- one touch for one agent ----------------------------------------------------------------------

    def ask_touch(self, project, team, role, access, ticket):
        """The app asks, on its own path: what its sheet shows and the finger signs."""
        turn = self.touch.drop_question()
        if not all(isinstance(name, str) and name and "/" not in name for name in (project, team, role)):
            raise _bad()
        if self.standing is None:
            raise _locked()
        if self.grant.is_switch_on():
            raise TermRefused(409, "switch_on", "Typing into agents is on, so this terminal opens without a touch.")
        agent = f"{project}/{team}/{role}"
        record = self._proven_record(agent)
        self._need_touched(agent == cto_lead(self._feed.data_dir))
        return self.touch.prepare(self._target(agent, record), access, ticket, turn)

    def answer_touch(self, number, signature):
        """The signature is good and the pane is still the one that was signed: the page may collect."""
        plan, turn = self.touch.take(number, signature)
        agent = plan.target.agent
        record = self._proven_record(agent)
        self._need_touched(agent == cto_lead(self._feed.data_dir))
        if self._target(agent, record) != plan.target:
            raise TermRefused(409, "not_running", "This agent was started again meanwhile. Press the button again.")
        self.grant.drop()
        self._end_sessions("locked")
        self.touch.give(plan, turn)
        return {"state": "open"}

    def end_touch(self):
        """Lock, the switch, another right, or the app: the Mac sleeps, its screen locks, or the app ends."""
        number = self.touch.end()
        with self._lock:
            session = self._sessions.get(number)
        if session is not None:
            self._drop(session, "locked")

    def _collect(self, ticket):
        answer = self.touch.collect(ticket) if self.standing is not None else None
        if answer is None:
            raise _locked()
        return answer

    @staticmethod
    def _need_touched(is_cto):
        if is_cto:
            raise TermRefused(403, "touch_private", "A touch does not open this lead's screen. Turn on \"Let me type into "
                                                    "agents\" in the app's Settings, or use the code.")

    def _socket(self):
        return live.socket_name(getattr(self._feed, "socket_path", None))

    def _target(self, agent, record):
        return Target(agent, self._socket(), *self._screens.recorded_pane(record))

    def _check_touch(self):
        over = self.touch.check()
        if over is None:
            return
        with self._lock:
            session = self._sessions.get(over[0])
        if session is not None:
            self._drop(session, over[1])

    def _proven_record(self, agent):
        try:
            index = self._feed.pane_records()
            record = index.get(agent)
            if record is None:
                raise TermRefused(404, "agent", "The map does not know this agent.")
            if self._is_refused(index, agent, record):
                raise TermRefused(403, "private", "This lead's pane can show the private team memory, so the map does not open it.")
            _, pid, started = self._screens.recorded_pane(record)
            self._screens.prove_start(pid, started, monotonic() + PROOF_SECONDS)
        except live.NotThisAgent:
            raise TermRefused(409, "not_running", "This agent has no running pane.") from None
        except (live.Unavailable, OSError, ValueError):
            raise TermRefused(503, "tmux", "The terminal could not be opened. Try again.") from None
        return record

    def _private_agent(self):
        """For the page: the id of the one agent whose private screen an unlocked tab may open, if any."""
        agent = cto_lead(self._feed.data_dir)
        return {"private_agent": agent} if agent in self._feed.pane_records() else {}

    def _is_refused(self, index, agent, record):
        return self._screens.is_private_pane(index, record) and not self._is_cto_lead_alone(index, agent, record)

    def _is_cto_lead_alone(self, index, agent, record):
        """The one exception: the CTO lead's own screen, which the human reads in an unlocked terminal.

        Only under its own name, and only when no other private record has the same process.
        /api/live does not ask this: it refuses this lead always.
        """
        if agent != cto_lead(self._feed.data_dir):
            return False
        others = {name: other for name, other in index.items() if name != agent}
        return not any(other["pane_pid"] == record["pane_pid"] and self._screens.is_private_pane(others, other)
                       for other in others.values())

    def _is_private_now(self, agent, record):
        """The question of the open again: a pane can become private while its terminal is open."""
        try:
            index = self._feed.pane_records()
            if agent not in index:  # The map lost it: the record of the open cannot answer for now.
                return True
            # The index is as old as the last refresh, and so is the record of the open: either counts.
            return any(self._is_refused(index, agent, known) for known in (record, index[agent]))
        except Exception:  # Nobody can tell, so nobody sees it; and the clock of the others goes on.
            return True

    def _make_room(self, agent, project, team):
        # A team is one window, and a window shows one pane alone: the older terminal there ends first.
        with self._lock:
            same = [session for session in self._sessions.values()
                    if session.agent.rpartition("/")[0] == f"{project}/{team}"]
        for session in same:
            self._drop(session, "closed")
        with self._lock:
            if len(self._sessions) >= MAX_SESSIONS:
                raise TermRefused(429, "limit", f"{MAX_SESSIONS} terminals are open. Close one first.")

    def _in(self, session, body):
        seq, data = _fields(body, "seq", "data")
        _whole(seq, 1, 2 ** 53)
        try:
            data = base64.b64decode(data.encode("ascii"), validate=True)
        except (AttributeError, UnicodeError, binascii.Error):
            raise _bad() from None
        if not 0 < len(data) <= MAX_KEYS:
            raise _bad()
        if self._is_quiet(session):  # Right after the Mac wakes, a key can come before the tick.
            self._drop(session, "idle")
            raise _no_terminal()
        repeated, refusal = session.type(seq, data)
        if not repeated and (refusal is None or refusal.typed):
            self.grant.key_typed()
            self.touch.key_typed(session.number)
            self._key_typed(session)
        if refusal is not None:
            raise _not_typed(refusal, repeated)
        return {"ok": True, "repeated": True} if repeated else {"ok": True}

    def _resize(self, session, body):
        cols, rows = _fields(body, "cols", "rows")
        self._tell(session.resize, _whole(cols, *COLS), _whole(rows, *ROWS))
        return {"ok": True}

    def _focus(self, session, body):
        focused, = _fields(body, "focused")
        if type(focused) is not bool:
            raise _bad()
        self._tell(session.focus, focused)
        return {"ok": True}

    def _close(self, session, body):
        _fields(body)
        self._drop(session, "closed")
        return {"ok": True}

    @staticmethod
    def _tell(call, *arguments):
        try:
            call(*arguments)
        except OSError:
            raise TermRefused(409, "stopped", NOT_TYPED["stopped"]) from None

    # --- ends --------------------------------------------------------------------------------------

    def _drop(self, session, reason):
        self.touch.ended(session.number)
        session.end(reason)
        with self._lock:
            self._sessions = {number: kept for number, kept in self._sessions.items() if kept is not session}
            self._quiet = {number: last for number, last in self._quiet.items() if number in self._sessions}

    def _end_all(self, reason):
        if reason == "closed":
            self.touch.end_right()
        else:
            self.touch.end()
        self._end_sessions(reason)

    def _end_sessions(self, reason):
        with self._lock:
            sessions = {*self._sessions.values(), *self._readers.values()}
        # Side by side: each waits for its window.
        threads = [Thread(target=self._drop, args=(session, reason), daemon=True) for session in sessions]
        for thread in threads:
            thread.start()
        for thread in threads:
            thread.join()

    def _key_typed(self, session):
        with self._lock:
            if session.number in self._quiet:
                self._quiet = {**self._quiet, session.number: (monotonic(), time())}

    def _is_quiet(self, session):
        """Nobody typed on the CTO lead's screen for a while. The right goes on: a press opens it again.
        monotonic() stands still while the Mac sleeps, and time() can be set back: the longer one counts."""
        last = self._quiet.get(session.number)
        return last is not None and max(monotonic() - last[0], time() - last[1]) >= QUIET_SECONDS

    def _tick(self):
        """Runs only while a terminal is open."""
        while not self._stop.wait(TICK_SECONDS):
            self.grant.check()
            self._check_touch()
            with self._lock:
                sessions = list(self._sessions.values())
                if not sessions:
                    self._ticking = False
                    return
            for session in sessions:
                if self._is_quiet(session):
                    self._drop(session, "idle")
                    continue
                session.tick(READER_SECONDS, self._is_private_now)
                if session.reason is not None:
                    self._drop(session, session.reason)

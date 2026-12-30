"""Serve the Map with made-up agents to the Mac app, over the app's private socket.

The page, the channel and every check come from the real server.py. Only the data is made
up: nothing here opens a data folder, a store or teamctl.
"""

from datetime import datetime, timedelta, timezone
from itertools import count
from pathlib import Path
import sys
from time import monotonic, sleep

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE / "wolfmux/config/wolfmux/map"))

from server import ChannelServer, MapStopped, exit_on_signals, load_assets, take_inherited_socket  # noqa: E402
from term import TermRefused  # noqa: E402

PROJECT = "harbor"
TEAMS = ("cto", "atlas", "beacon", "cove", "dune", "ember", "fjord", "grove", "haven", "inlet")
ROLES = ("lead", "builder", "reviewer", "designer", "reader")
CLASSES = {"builder": "code", "reviewer": "review", "designer": "design", "reader": "reading"}
STEPS = ("editing", "running", "testing", "reading", "searching", "messaging", "thinking")
TITLES = ("Chart the north channel", "Check the buoy index", "Paint the ferry signs",
          "Read the tide tables", "Mend the harbor light", "Sort the cargo list")
SECONDS_PER_EVENT = 1.5
SECONDS_PER_STEP = 6
MAX_EVENTS = 40


def stamp(moment):
    return moment.isoformat(timespec="milliseconds").replace("+00:00", "Z")


class MadeUpFeed:
    """Fifty agents that all work and keep sending each other tasks, reports and questions."""

    def __init__(self):
        self._started = monotonic()
        self._began = datetime.now(timezone.utc)

    def agent_records(self):
        return {}  # No agent has a real session behind it, so none can be read or written to.

    def snapshot(self):
        now = datetime.now(timezone.utc)
        step = int((monotonic() - self._started) / SECONDS_PER_STEP)
        numbers = count(1)
        teams = [self._team(name, now, step, numbers) for name in TEAMS]
        return {
            "at": stamp(now), "served_at": stamp(now), "stale_seconds": 0, "problems": [], "trouble": [],
            "blocked": [], "recent_events": [], "projects": [{"id": PROJECT, "teams": teams}],
        }

    def _team(self, name, now, step, numbers):
        agents = [self._agent(name, role, now, step, next(numbers)) for role in ROLES]
        focus = agents[1]["tasks"][0]
        return {
            "id": f"{PROJECT}/{name}", "name": name, "state": "running", "founder": None, "is_hub": name == "cto",
            "counts": {"open": 0, "in_progress": 4, "blocked": 0, "review": 0, "done_today": 2},
            "focus": {"id": focus["id"], "title": focus["title"], "agent": agents[1]["id"]}, "agents": agents,
        }

    def _agent(self, team, role, now, step, number):
        tasks = [] if role == "lead" else [{
            "id": f"t{number}", "title": TITLES[number % len(TITLES)], "status": "in_progress", "priority": 1,
            "since": stamp(self._began - timedelta(minutes=number)), "class": CLASSES[role],
        }]
        kind = STEPS[(step + number) % len(STEPS)]
        return {
            "id": f"{PROJECT}/{team}/{role}", "role": role, "kind": "lead" if role == "lead" else "worker",
            "state": "running", "model": "opus" if role == "lead" else "sonnet", "branch": f"made-up/{team}/{role}",
            "context_percent": 20 + number, "cpu_percent": 1.0, "rss_kb": 81920, "wrote_at": stamp(now),
            "tasks": tasks, "approval": None,
            "doing": {"kind": kind, "text": f"Made-up step: {kind}", "at": stamp(now), "result": None},
        }

    def events(self, after=None):
        latest = int((monotonic() - self._started) / SECONDS_PER_EVENT)
        if after is None:
            return {"cursor": str(latest), "events": []}
        if not after.isascii() or not after.isdigit() or len(after) > 12:
            raise ValueError("bad cursor")
        first = max(int(after), latest - MAX_EVENTS) + 1
        return {"cursor": str(latest), "events": [self._event(number) for number in range(first, latest + 1)]}

    def _event(self, number):
        team = TEAMS[number % len(TEAMS)]
        lead, worker = f"{PROJECT}/{team}/lead", f"{PROJECT}/{team}/{ROLES[1 + number % 4]}"
        hub = f"{PROJECT}/{TEAMS[0]}/lead"
        kind, sender, receiver, what = (
            ("task_assigned", lead, worker, "task"),
            ("message", worker, lead, "question"),
            ("message", lead, worker, "answer"),
            ("task_delivered", worker, lead, "report"),
            ("message", lead, hub, "report") if team != TEAMS[0] else ("message", worker, lead, "report"),
            ("task_accepted", lead, worker, "done"),
        )[number % 6]
        title = TITLES[number % len(TITLES)]
        at = self._began + timedelta(seconds=number * SECONDS_PER_EVENT)
        return {
            "key": f"{PROJECT}/event/{number}", "at": stamp(at), "kind": kind, "from": sender, "to": receiver,
            "ref": f"t{number}", "task": f"t{number}", "subject": title, "title": title, "what": what,
        }


class MadeUpTerminals:
    """One output that never ends by itself, silent for longer than the app waits for other answers."""

    SILENCE = 22

    def __init__(self):
        self._opened = None
        self._parts = []
        self.left = False

    def close(self):
        pass

    def read(self, path, secret):
        if path != "/api/term/made-up/out" or secret != "made-up-right":
            raise TermRefused(403, "right", "Made-up terminals need the made-up right.")
        self._opened, self._parts, self.left = monotonic(), [(0, b"first"), (self.SILENCE, b"second")], False
        return self, None

    def next(self, _reader, seconds):
        if self._parts and monotonic() - self._opened >= self._parts[0][0]:
            return self._parts.pop(0)[1]
        sleep(min(seconds, 0.2))
        return b""

    def leave(self, _session, _reader):
        self.left = True

    def request(self, _method, path, _body, ticket, _secret, _runtime, person=False):
        return {"left": self.left, "ticket": ticket, "path": path, "person": person}


class MadeUpSwitch:
    """The app's switch, in memory only."""

    since = None

    def state(self):
        return {"on": self.since is not None, "since": self.since, "problem": None}

    def turn_on(self):
        self.since = int(datetime.now().timestamp())

    def turn_off(self):
        self.since = None


class NoFolder:
    """Stands in for the runtime folder: there is none, so nothing can stop or replace us there."""

    def stop_requested(self):
        return False

    def read_coming(self):
        now = stamp(datetime.now(timezone.utc))
        return {"updated": now, "items": []}


def main():
    try:
        exit_on_signals()
        with take_inherited_socket() as channel:
            with ChannelServer(channel, MadeUpFeed(), load_assets(HERE / "wolfmux/config/wolfmux/map/web")) as server:
                server.terminals = MadeUpTerminals()
                server.terminals.standing = MadeUpSwitch()
                server.register(NoFolder())
                server.serve_forever()
    except (KeyboardInterrupt, MapStopped):
        return 0
    except OSError:
        print("made-up map: start this from the Mac app", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())

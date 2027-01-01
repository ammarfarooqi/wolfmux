"""One touch on the sensor opens the live terminal of ONE agent, in the Mac app only.

The app asks over its own mark on the channel, never the page. The server names what is asked: agent, pane, process,
"read" or "type", and this run of the server. touch.py turns that into a question, the enrolled key signs it, and
accept() of touch.py checks it. The page then collects the right with the ticket it made at the press.

This protects against faults in the page and against mistakes. It is no wall against a hostile program of the same
user: that one can type into an agent's pane with tmux, without the map. Such a program cannot hand in a signature
here, but it can raise a prompt of its own: never touch for a prompt you did not just ask for.
"""

from __future__ import annotations

from dataclasses import dataclass, replace
import hashlib
import hmac
import re
import secrets
from threading import Lock
from time import monotonic, time

import touch

KIND = "terminal"
LAST_SECONDS = 60 * 60
QUIET_SECONDS = 30 * 60
COLLECT_SECONDS = 30  # From the touch until the terminal is open.
# One line of the app's sheet (measured: 49 letters fit), with no space and no letter that looks like one.
SHOWN_NAME = re.compile(r"[A-Za-z0-9._@+-]{1,48}")
TICKET = re.compile(r"[A-Za-z0-9_-]{32,64}")
# Whatever is not named here is refused, so a new request is closed by itself.
ALLOWED = {
    "read": frozenset({"open", "out", "resize", "close"}),
    "type": frozenset({"open", "out", "resize", "close", "in", "focus"}),
}
WORDS = {"read": "read", "type": "read and type"}


class TouchRefused(Exception):
    """With a text for the person."""

    def __init__(self, text: str, code: str = "refused"):
        super().__init__(text)
        self.code = code


@dataclass(frozen=True)
class Target:
    """What was proven about the pane: the same values again after the touch and at the open."""
    agent: str
    tmux: str
    pane: str
    pid: str
    started: str


@dataclass(frozen=True)
class Plan:
    list: dict
    target: Target
    access: str
    ticket: str  # The digest.


@dataclass(frozen=True)
class Right:
    target: Target
    access: str
    ticket: str | None  # The digest, until the page has collected the right.
    began: tuple[float, float]
    last_key: tuple[float, float]
    secret: str | None = None  # The digest.
    opening: bool = False
    number: str | None = None  # The one terminal it opened.


def _digest(text: str) -> str:
    return hashlib.sha256(text.encode("utf-8", "replace")).hexdigest()


def _now() -> tuple[float, float]:
    return monotonic(), time()


def _since(then: tuple[float, float]) -> float:
    """monotonic() stands still while the Mac sleeps, and time() can be set back: the longer one counts."""
    return max(monotonic() - then[0], time() - then[1])


def _shown_name(name: str) -> str:
    """The name as it is, or a refusal: never a cut one, and none that can look like another line."""
    if not SHOWN_NAME.fullmatch(name):
        raise TouchRefused("This agent has a name that cannot be shown safely. Use the code instead.", "name")
    return name


def _text(agent: str, access: str) -> str:
    project, team, role = (_shown_name(name) for name in agent.split("/", 2))
    may = "read this terminal. Nothing can be typed." if access == "read" else "read this terminal and type into it."
    ends = "when you close it, and after 1 hour at the latest."
    quiet = "" if access == "read" else "\n         Also after 30 minutes without a key."
    return (f"Agent:   {role}\nTeam:    {team}\nProject: {project}\n\nYou can: {may}\nIt ends: {ends}{quiet}")


class TouchRights:
    """One question and one right at a time, in memory. The secret itself is only in the page."""

    def __init__(self, data_dir):
        self._data_dir = data_dir
        self._server = secrets.token_hex(16)
        self._lock = Lock()
        self._plan: Plan | None = None
        self._right: Right | None = None
        self._turn = 0  # Counts every end, so that a touch from before one opens nothing.

    # --- the app's side ----------------------------------------------------------------------------

    def drop_question(self) -> int:
        """A new request came: the older question is over, also when the new one is refused.

        The count of ends goes to prepare(), so that an end during the look at the pane cancels the new one."""
        with self._lock:
            self._plan = None
            return self._turn

    def prepare(self, target: Target, access: str, ticket: str, turn: int) -> dict:
        """The question for the app, unless something ended since drop_question() gave this turn."""
        if access not in ALLOWED or not isinstance(ticket, str) or not TICKET.fullmatch(ticket):
            raise TouchRefused("The app sent a request that is not valid.", "bad_request")
        item = {"agent": target.agent, "access": access, "tmux": target.tmux, "pane": target.pane, "pid": target.pid,
                "started": target.started, "server": self._server, "lasts": LAST_SECONDS}
        plan = Plan({"id": secrets.token_urlsafe(24), "kind": KIND, "items": [item]}, target, access, _digest(ticket))
        asked = self._touch(touch.challenge, plan.list, _text(target.agent, access), time())
        with self._lock:
            if turn != self._turn:
                raise TouchRefused("Terminals were locked meanwhile.", "ended")
            self._plan = plan
        return asked

    def take(self, number: str, signature: str) -> tuple[Plan, int]:
        """The question that this signature answers. It is used up, whatever comes out."""
        with self._lock:
            plan, turn = self._plan, self._turn
            if plan is None or not isinstance(number, str) or not hmac.compare_digest(
                    plan.list["id"].encode(), number.encode("utf-8", "replace")):
                raise TouchRefused("This question is no longer open. Press the button again.", "ended")
            self._plan = None
        if not isinstance(signature, str):
            raise TouchRefused("The app sent a request that is not valid.", "bad_request")
        self._touch(touch.accept, plan.list, signature, time())
        return plan, turn

    def give(self, plan: Plan, turn: int) -> None:
        """After accept() and a second look at the pane. The page has COLLECT_SECONDS to collect it."""
        with self._lock:
            if turn != self._turn:
                raise TouchRefused("Terminals were locked meanwhile. Press the button again.", "ended")
            now = _now()
            self._right = Right(plan.target, plan.access, plan.ticket, now, now)

    def _touch(self, call, *arguments):
        try:
            return call(str(self._data_dir()), *arguments)
        except (touch.Refused, OSError) as problem:
            text = str(problem) if isinstance(problem, touch.Refused) else "the Touch ID files cannot be used"
            raise TouchRefused(f"The terminal stays closed: {text}.",
                               "setup" if "not set up" in text else "refused") from None

    # --- the page's side ---------------------------------------------------------------------------

    def collect(self, ticket: str | None) -> dict | None:
        """The secret, once, for the page with the ticket."""
        with self._lock:
            right = self._right
            if right is None or right.ticket is None or self._is_late(right) or not hmac.compare_digest(
                    right.ticket, _digest(ticket or "")):
                return None
            secret = secrets.token_urlsafe(32)
            self._right = replace(right, ticket=None, secret=_digest(secret))
            return {**self._shown(self._right), "secret": secret}

    def state(self, secret: str | None) -> dict | None:
        with self._lock:
            return self._shown(self._right) if self._holds(secret) else None

    def until(self) -> int | None:
        with self._lock:
            return None if self._right is None or self._right.secret is None else self._until(self._right)

    def holds(self, secret: str | None) -> bool:
        with self._lock:
            return self._holds(secret)

    def allows(self, secret: str | None, action: str, number: str | None = None) -> bool:
        with self._lock:
            right = self._right
            if not self._holds(secret) or action not in ALLOWED[right.access]:
                return False
            return action == "open" or (number is not None and number == right.number)

    def start_open(self, secret: str | None, target: Target) -> bool:
        """Uses up the one open. Of two at once, one gets it."""
        with self._lock:
            right = self._right
            if (not self._holds(secret) or right.opening or right.number is not None
                    or right.target != target or self._is_late(right)):
                return False
            self._right = replace(right, opening=True)
            return True

    def end_open(self, secret: str | None, number: str | None) -> bool:
        """`number` is the terminal, or None when it did not open: then the rest of the time is still there."""
        with self._lock:
            if not self._holds(secret) or not self._right.opening:
                return False
            self._right = replace(self._right, opening=False, number=number)
            return True

    def key_typed(self, number: str) -> None:
        with self._lock:
            if self._right is not None and self._right.number == number:
                self._right = replace(self._right, last_key=_now())

    # --- ends --------------------------------------------------------------------------------------

    def check(self) -> tuple[str | None, str] | None:
        """End the right when its time is over: its terminal and the reason."""
        with self._lock:
            right = self._right
            if right is None:
                return None
            if _since(right.began) >= LAST_SECONDS:
                reason = "expired"
            elif right.access == "type" and _since(right.last_key) >= QUIET_SECONDS:
                reason = "idle"
            elif right.number is None and not right.opening and self._is_late(right):
                reason = "expired"
            else:
                return None
            self._right = None
            return right.number, reason

    def ended(self, number: str) -> None:
        """This terminal is over, and with it the right that opened it."""
        with self._lock:
            if self._right is not None and self._right.number == number:
                self._right = None

    def end_right(self) -> None:
        """The page hides or goes. A question that is on screen in the app is not the page's to end."""
        with self._lock:
            self._right = None

    def end(self) -> str | None:
        """The right and every question that could become one. Returns the terminal of the right."""
        with self._lock:
            number = self._right.number if self._right is not None else None
            self._turn += 1
            self._plan = self._right = None
            return number

    # --- under the lock ----------------------------------------------------------------------------

    def _holds(self, secret):
        right = self._right
        return (right is not None and right.secret is not None and bool(secret)
                and hmac.compare_digest(right.secret, _digest(secret)))

    @staticmethod
    def _is_late(right):
        return _since(right.began) >= COLLECT_SECONDS

    @staticmethod
    def _until(right):
        left = LAST_SECONDS - _since(right.began)
        if right.access == "type":
            left = min(left, QUIET_SECONDS - _since(right.last_key))
        return int(time() + left)

    def _shown(self, right):
        return {"state": "open", "until": self._until(right), "touch": {"agent": right.target.agent, "access": right.access}}

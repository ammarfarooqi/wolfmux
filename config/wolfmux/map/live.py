"""Read one agent's screen for the map, and prove first whose screen it is.

The text is private. It exists only in the one answer: no cache, no log, no error text.
"""

from __future__ import annotations

import atexit
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import re
import select
import signal
import subprocess
from threading import Lock
from time import monotonic
from unicodedata import category

LEAD_ROLE = "lead"
MAX_READS = 2
READ_SECONDS = 1
REAP_SECONDS = 0.2
READ_BYTES = 256 * 1024
TAB_COLUMNS = 8
PS_BYTES = 1024
MAX_LINES = 200
MAX_LINE_CHARS = 400
MAX_TEXT_BYTES = 64 * 1024
# Control, format (text direction too), surrogate and private-use characters.
DROPPED = frozenset(("Cc", "Cf", "Cs", "Co"))
PRIVATE_BODY = json.dumps({"why": "private"}).encode("utf-8")
PANE_FIELDS = ("pane_id", "pane_pid", "pane_started", "state")
_PANE_ID = re.compile(r"%[0-9]{1,9}")
_PANE_PID = re.compile(r"[0-9]{1,9}")
_SOCKET_NAME = re.compile(r"[A-Za-z0-9_][A-Za-z0-9_.-]{0,63}")
_KEPT_ENVIRONMENT = ("HOME", "TMUX_TMPDIR", "TZ")
_MISSING = object()


def _fixed_tool(name: str) -> str | None:
    # The list of lib/common.sh (WOLFMUX_FIXED_PATH), never the caller's PATH.
    for folder in ("/usr/bin", "/bin", "/usr/sbin", "/sbin", "/opt/homebrew/bin", "/usr/local/bin"):
        path = os.path.join(folder, name)
        if os.path.isfile(path) and os.access(path, os.X_OK):
            return path
    return None


TMUX = _fixed_tool("tmux")
PS = _fixed_tool("ps")


class NotThisAgent(Exception):
    """The record does not prove that the pane is this agent's."""


class Unavailable(Exception):
    """The screen could not be read now."""


def _settled_object(path: Path):
    """The JSON object in a file, or _MISSING. Anything else raises: nothing can be decided from it."""
    if not os.path.lexists(path):
        return _MISSING
    if path.is_symlink() or not path.is_file():
        raise ValueError
    data = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(data, dict):
        raise ValueError
    return data


def shows_private_memory(project_dir: Path, team_dir: Path, team: str, family) -> bool:
    """Whether the lead of this team may have the private team memory on its screen.

    The rule of cmd_capture (lib/views.sh): memory_lead_dir or memory_lead_started_with. The first is
    taken wider here, without its founder and folder conditions. What cannot be decided is private.
    """
    try:
        policy = _settled_object(project_dir / "policy.json")
        named = None if policy is _MISSING else policy.get("policy_team_memory")
        if named not in (None, "", "off") and (not isinstance(named, str) or named == team):
            return True
        settings = _settled_object(team_dir / "settings" / f"{LEAD_ROLE}.json")
        if settings is _MISSING:
            # Every lead but a Codex one gets this file at each start.
            return family != "codex"
        return bool(settings.get("autoMemoryDirectory"))
    except (OSError, ValueError, RecursionError):
        return True


def pane_record(record: dict, project_dir: Path, team_dir: Path, team: str) -> dict:
    """What the feed keeps of one registry record, for this route only."""
    is_lead = record.get("role") == LEAD_ROLE or record.get("kind") == LEAD_ROLE
    memory = (project_dir, team_dir, team, record.get("family")) if is_lead else None
    return {
        **{field: record.get(field) for field in PANE_FIELDS},
        "memory": memory,
        "private": memory is not None and shows_private_memory(*memory),
    }


def socket_name(socket_path: str | None) -> str:
    """The name for -L, as teamctl has it (WOLFMUX_TMUX_SOCKET)."""
    name = os.path.basename(socket_path) if socket_path else os.environ.get("WOLFMUX_TMUX_SOCKET")
    return name or "wolfmux"


def clean_lines(raw: bytes) -> tuple[list[str], bool]:
    """The text without characters that could act on a page, inside fixed limits. The end is kept."""
    # A terminal may hand over its tabs. As spaces they keep the columns, and the drop below takes none.
    text = "".join(
        character for character in raw.decode("utf-8", "replace").expandtabs(TAB_COLUMNS)
        if character == "\n" or category(character) not in DROPPED
    )
    found = text.split("\n")
    if found[-1] == "":
        found.pop()
    kept = []
    size = 0
    for line in reversed(found[-MAX_LINES:]):
        line = line[:MAX_LINE_CHARS]
        size += len(line.encode("utf-8")) + 1
        if size > MAX_TEXT_BYTES:
            break
        kept.append(line)
    kept.reverse()
    cut = len(kept) < len(found) or any(len(line) > MAX_LINE_CHARS for line in found)
    return kept, cut


class LiveScreens:
    """Answer for one agent's screen at once, or refuse at once."""

    def __init__(self, feed):
        self._read_index = getattr(feed, "pane_records", dict)
        self._socket = socket_name(getattr(feed, "socket_path", None))
        self._lock = Lock()
        self._reading = set()
        self._processes = set()
        self._closed = False
        atexit.register(self.close)

    def request(self, agent_id: str) -> tuple[int, bytes | None]:
        try:
            index = self._read_index()
            record = index.get(agent_id)
            if record is None:
                return 404, None
            # Any record of the same process counts, whatever role it claims.
            if self.is_private_pane(index, record):
                return 403, PRIVATE_BODY
        except Exception:
            return 503, None
        with self._lock:
            if agent_id in self._reading or len(self._reading) >= MAX_READS:
                return 503, None
            self._reading.add(agent_id)
        try:
            lines, cut = self._screen(record)
            return 200, json.dumps({
                "agent": agent_id, "at": datetime.now(timezone.utc).isoformat(),
                "lines": lines, "cut": cut,
            }, ensure_ascii=False).encode("utf-8")
        except NotThisAgent:
            return 404, None
        except Exception:
            return 503, None  # Whatever went wrong, its text could hold the screen.
        finally:
            with self._lock:
                self._reading.discard(agent_id)

    def close(self) -> None:
        """End the reads that still run when the server ends, and start no more."""
        with self._lock:
            self._closed = True
            for process in self._processes:
                self._kill_group(process)

    def is_private_pane(self, index, record):
        """Whether the private team memory may be on this pane."""
        return any(self._is_private(other) for other in index.values()
                   if other is record or other["pane_pid"] == record["pane_pid"])

    @staticmethod
    def _is_private(record):
        # The mark again, now: the index is as old as the last refresh.
        return record["private"] or (record["memory"] is not None and shows_private_memory(*record["memory"]))

    @staticmethod
    def recorded_pane(record):
        """Pane, process and start time as the record has them, or NotThisAgent."""
        pane, pid, started = (record[field] for field in ("pane_id", "pane_pid", "pane_started"))
        if (
            record["state"] != "running"
            or not isinstance(pane, str) or not _PANE_ID.fullmatch(pane)
            or not isinstance(pid, str) or not _PANE_PID.fullmatch(pid)
            or not isinstance(started, str) or not started
        ):
            raise NotThisAgent
        return pane, pid, started

    def _screen(self, record):
        pane, pid, started = self.recorded_pane(record)
        if TMUX is None or PS is None or not _SOCKET_NAME.fullmatch(self._socket):
            raise Unavailable
        deadline = monotonic() + READ_SECONDS  # For both commands together.
        # One process for the proof and the picture, so nothing can change between them.
        output, code = self.run([
            TMUX, "-L", self._socket, "display-message", "-p", "-t", pane, "#{pane_pid}|#{pane_id}",
            ";", "capture-pane", "-p", "-t", pane,
        ], "en_US.UTF-8", READ_BYTES, deadline)
        proof, newline, text = output.partition(b"\n")
        if code not in (0, None) or not newline or proof != f"{pid}|{pane}".encode("ascii"):
            raise NotThisAgent
        # After the read: a process that ended before it cannot have lent its number to another.
        self.prove_start(pid, started, deadline)
        lines, cut = clean_lines(text)
        return lines, cut or code is None

    def prove_start(self, pid, started, deadline):
        """NotThisAgent when the process with this number is not the one that was recorded."""
        born, _ = self.run([PS, "-o", "lstart=", "-p", pid], "C", PS_BYTES, deadline)
        if " ".join(born.decode("utf-8", "replace").split()) != started:
            raise NotThisAgent

    def run(self, command, locale, limit, deadline):
        """Output and exit code of a command. The code is None when the output reached the limit."""
        environment = {name: os.environ[name] for name in _KEPT_ENVIRONMENT if name in os.environ}
        with self._lock:
            if self._closed:
                raise Unavailable
            process = subprocess.Popen(
                command, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                env={**environment, "LC_ALL": locale}, start_new_session=True,
            )
            self._processes.add(process)
        output = b""
        try:
            while len(output) < limit:
                ready, _, _ = select.select([process.stdout], [], [], max(0, deadline - monotonic()))
                if not ready:
                    raise Unavailable
                chunk = os.read(process.stdout.fileno(), limit - len(output))
                if not chunk:
                    try:
                        return output, process.wait(max(0, deadline - monotonic()))
                    except subprocess.TimeoutExpired:
                        raise Unavailable from None
                output += chunk
            return output, None
        finally:
            with self._lock:
                self._kill_group(process)
                self._processes.discard(process)
            process.stdout.close()
            try:
                process.wait(REAP_SECONDS)
            except subprocess.TimeoutExpired:
                pass  # KILL is sent; a process stuck in the kernel must not hold the answer.

    @staticmethod
    def _kill_group(process):
        # An unreaped leader keeps its process ID from being used by another group.
        if process.returncode is None:
            try:
                os.killpg(process.pid, signal.SIGKILL)
            except (ProcessLookupError, PermissionError):
                pass  # The group is gone, or macOS found only exited processes.

"""One terminal of the map: the real pane of one agent, through a tmux control client."""

from __future__ import annotations

import contextlib
import json
import os
from pathlib import Path
import struct
import subprocess
import sys
from threading import Condition, Event, Lock
from time import monotonic, time

from live import PANE_FIELDS
from term_control import ControlClient
from term_picture import info_command, parse_info, picture, picture_commands
from term_window import CLIENT_MARK, MARK, WindowError, WindowTaken, environment, give_back, take

HELPER = Path(__file__).resolve().parent / "term_window.py"
# The notice code (lib/tmuxctl.sh, tm_pane_in_use) reads when the human last used the pane here.
USE_MARK = "@wolfmux_map_use"
USE_FRESH_SECONDS = 30
ANSWER_SECONDS = 5
CLOSE_SECONDS = 3
PAUSE_SECONDS = 2
MAX_BUFFER = 1024 * 1024
HAND_OVER = 64 * 1024  # What the reader was given cannot be taken back when the right ends.
KEYS_PER_COMMAND = 1024
BYTES, STATE, END = 1, 2, 3
CLIENT_NOTICES = ("%client-session-changed", "%client-detached", "%session-window-changed")
ENDINGS = {
    "closed": "The terminal was closed.",
    "agent_ended": "This agent has ended. Its pane takes no more keys.",
    "pane_gone": "This pane is no longer there.",
    "locked": "Terminals on the map are locked.",
    "idle": "No key was typed for 30 minutes, so terminals are locked.",
    "expired": "The time for terminals is over. Ask again.",
    "private": "This pane can now show the private team memory, so the terminal was closed.",
    "no_reader": "The page stopped reading, so the terminal was closed.",
    "map_ended": "The map has ended.",
}
LAST_WORDS = ("agent_ended", "pane_gone")  # Only after these does unread output still go out.


class NotTyped(Exception):
    """Not all keys went to the pane: why, how many bytes did, and the next number."""

    def __init__(self, code, unsure=False):
        super().__init__(code)
        self.code = code
        self.unsure = unsure  # tmux gave no answer, so more than `typed` may be in the pane.
        self.typed = 0
        self.expected = None


def frame(kind, payload):
    return struct.pack(">BI", kind, len(payload)) + payload


class Session:
    def __init__(self, base, number, agent, record, record_path, cols, rows):
        self.number = number
        self.agent = agent
        self._base = base
        self._record = record
        self._record_path = record_path
        self.pane = record["pane_id"]
        self._wanted = (cols, rows)
        self._fitted = None
        self._kept_size = None
        self._is_refused = False
        self._ready = Event()
        self._changed = Condition()
        self._frames = []
        self._held = 0
        self._reader = None
        self._reader_left = monotonic()
        self._is_live = False
        self._drawing = self._draw_again = self._behind = False
        self.reason = None
        self._end_lock = Lock()
        self._input_lock = Lock()
        self._last_seq = 0
        self._last_refusal = None
        self._focused = False
        self._last_mark = 0
        self.size = (0, 0)
        self._name = None

        found, alone = take(base, self.pane, number)
        self.shared = not alone
        self._before = found
        self.window, self._session = found["window"], found["session"]
        self._known_panes = set(found["panes"])
        flags = f"pause-after={PAUSE_SECONDS}" + ("" if alone else ",ignore-size")
        try:
            self._helper = subprocess.Popen(
                [sys.executable, "-I", "-B", str(HELPER), "attach", base[0], base[-1], number,
                 self.window, self._session, flags],
                stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                env=environment(), start_new_session=True,
            )
        except OSError:
            give_back(base, self.window, number)
            raise
        self._client = ControlClient(self._helper, self._output, self._notice, self._client_ended)
        try:
            others = [f"refresh-client -A '{pane}:pause'" for pane in found["panes"] if pane != self.pane]
            # -o sets it only when there is none: of two maps that both saw a person here, one stays.
            self._client.send([
                f"set-option -wqoF -t {self.window} {CLIENT_MARK} '#{{client_name}}'", *others,
                f"display-message -p -t {self.pane} '#{{==:#{{{CLIENT_MARK}}},#{{client_name}}}}'",
            ], self._marked)
            answered = self._ready.wait(ANSWER_SECONDS)
        except OSError:
            answered = False
        if not answered or self.reason is not None:
            self.end("pane_gone")
            raise WindowTaken if self._is_refused else WindowError

    # --- called by the page ------------------------------------------------------------------------

    def attach_reader(self):
        """One reader at a time; a new one takes over and gets the whole picture."""
        with self._changed:
            self._reader = reader = object()
            self._is_live, self._behind = False, False
            if self.reason is None:
                self._frames, self._held = [], 0
            self._changed.notify_all()
        self._draw()
        return reader

    def leave(self, reader):
        with self._changed:
            if self._reader is reader:
                self._reader = None
                self._reader_left = monotonic()
                self._frames, self._held = [], 0

    def next(self, reader, timeout):
        """Bytes for this reader, b"" when there are none in time, None after the last ones."""
        with self._changed:
            if self._reader is reader and not self._frames and self.reason is None and not self._behind:
                self._changed.wait(timeout)
            if self._reader is not reader:
                return None
            frames = self._take()
            behind, self._behind = self._behind, False
            if not frames and self.reason is not None:
                return None
        if behind:
            self._draw()
        return b"".join(frames)

    def _take(self):
        """The first unread frames, whole ones. Called with the lock."""
        count = size = 0
        while count < len(self._frames) and size < HAND_OVER:
            size += len(self._frames[count])
            count += 1
        frames, self._frames = self._frames[:count], self._frames[count:]
        self._held -= min(size, self._held)
        return frames

    def type(self, seq, data):
        """Type these bytes at most once: whether this number came before, and its refusal or None.

        A number is used up by its first try, whatever came of it. The same number again types
        nothing and gives the first outcome.
        """
        with self._input_lock:
            if seq == self._last_seq:
                return True, self._last_refusal
            if seq != self._last_seq + 1:
                refusal = NotTyped("order")
                refusal.expected = self._last_seq + 1
                return False, refusal
            self._last_seq = seq
            self._last_refusal = self._type_all(data)
            return False, self._last_refusal

    def _type_all(self, data):
        typed = 0
        try:
            for start in range(0, len(data), KEYS_PER_COMMAND):
                part = data[start:start + KEYS_PER_COMMAND]
                self._type_some(part)
                typed += len(part)
            refusal = None
        except NotTyped as why:
            refusal = why
        except (OSError, ValueError):
            refusal = NotTyped("stopped", unsure=True)
        if refusal is not None:
            refusal.typed = typed
            refusal.expected = self._last_seq + 1
        if typed:
            with contextlib.suppress(OSError):  # The keys are in: a lost mark does not change that.
                self._mark_use()
        return refusal

    def resize(self, cols, rows):
        self._wanted = (cols, rows)
        self._fitted = None
        if not self.shared:
            self._set_size(cols, rows)
            self._client.send([info_command(self.pane)], self._new_size)

    def focus(self, is_focused):
        self._focused = is_focused
        if is_focused:
            self._mark_use()

    def tick(self, reader_seconds, is_private):
        """Now and then: is the agent still there, may it be shown, and is somebody still reading?"""
        if self.reason is not None:
            return
        if self._reader is None and monotonic() - self._reader_left >= reader_seconds:
            self.end("no_reader")
            return
        if not self._record_holds():
            self.end("agent_ended")
            return
        if is_private(self.agent, self._record):
            self.end("private")
            return
        try:
            if self._focused and monotonic() - self._last_mark >= USE_FRESH_SECONDS:
                self._mark_use()
            self._client.send([info_command(self.pane)], self._still_there)
        except OSError:
            self.end("pane_gone")

    def end(self, reason):
        """Leave the pane, and come back only when the window is as it was."""
        self._mark_end(reason)
        self._ready.set()
        with self._end_lock:
            self._client.close()
            for stop in (self._helper.terminate, self._helper.kill):
                try:
                    self._helper.wait(CLOSE_SECONDS)
                    return
                except subprocess.TimeoutExpired:
                    stop()
            self._helper.wait()
            try:
                give_back(self._base, self.window, self.number)
            except WindowError:
                pass  # The tmux server is gone, and the window with it.

    def _mark_end(self, reason):
        with self._changed:
            if reason not in LAST_WORDS:  # Also when it had ended before: nobody may see the rest now.
                self._frames, self._held = [kept for kept in self._frames if kept[0] == END], 0
            if self.reason is None:
                self.reason = reason
                text = json.dumps({"reason": reason, "text": ENDINGS[reason]}).encode("ascii")
                self._frames.append(frame(END, text))
            self._changed.notify_all()

    # --- keys --------------------------------------------------------------------------------------

    def _record_holds(self):
        """Whether the record, read now, still gives this pane to this agent."""
        try:
            now = json.loads(self._record_path.read_text(encoding="utf-8"))
            return all(now.get(field) == self._record[field] for field in PANE_FIELDS)
        except (OSError, ValueError, AttributeError, RecursionError):
            return False

    def _type_some(self, data):
        info = self._try_keys(data)
        if info["pane_in_mode"] and not self.shared:
            # Nobody else sees the pane, so nobody is scrolling in it.
            self._client.send([f"copy-mode -q -t {self.pane}"])
            info = self._try_keys(data)
        if info["pane_in_mode"]:
            raise NotTyped("scrolling")
        if info["pane_synchronized"] or info["pane_input_off"]:
            raise NotTyped("no_input")

    def _try_keys(self, data):
        if self.reason is not None or not self._record_holds():
            self.end("agent_ended")
            raise NotTyped("stopped")
        pid = self._record["pane_pid"]
        checks = "|".join(f"#{{{name}}}" for name in (
            "pane_pid", "pane_dead", "pane_in_mode", "pane_synchronized", "pane_input_off"))
        # One step: the check and the keys, and the answer says what the check saw.
        found = self._ask([
            f"if-shell -F -t {self.pane} '#{{==:{checks},{pid}|0|0|0|0}}'"
            f" 'send-keys -H -t {self.pane} {data.hex(' ')}'",
            info_command(self.pane),
        ])
        if found is None or not self._is_agent(info := parse_info(found[-1])):
            self.end("agent_ended")
            raise NotTyped("stopped", unsure=found is None)
        return info

    def _ask(self, commands):
        """The answer, for a thread other than the client's own."""
        came = Event()
        box = []

        def answer(blocks):
            box.append(blocks)
            came.set()

        try:
            self._client.send(commands, answer)
        except OSError:
            return None
        return box[0] if came.wait(ANSWER_SECONDS) else None

    def _is_agent(self, info):
        return str(info["pane_pid"]) == self._record["pane_pid"] and not info["pane_dead"]

    def _mark_use(self):
        self._last_mark = monotonic()
        self._client.send([f"set-option -p -t {self.pane} {USE_MARK} {int(time())}"])

    # --- in the client's thread --------------------------------------------------------------------

    def _output(self, pane, data):
        if pane != self.pane:
            if pane not in self._known_panes:  # Made after the start.
                self._known_panes.add(pane)
                self._client.send([f"refresh-client -A '{pane}:pause'"])
            return
        self._push(frame(BYTES, data))

    def _push(self, *frames):
        """More for the reader. Before its picture there is nothing to add to."""
        with self._changed:
            if self._reader is None or self.reason is not None or not self._is_live:
                return
            if self._held > MAX_BUFFER:
                # Too slow. Drop what it has not read; it gets a new picture when it reads again.
                self._frames, self._held = [], 0
                self._behind, self._is_live = True, False
            else:
                self._frames.extend(frames)
                self._held += sum(map(len, frames))
            self._changed.notify_all()

    def _state(self, reset):
        cols, rows = self.size
        return frame(STATE, json.dumps(
            {"cols": cols, "rows": rows, "shared": self.shared, "reset": reset}).encode("ascii"))

    def _draw(self, first=()):
        with self._changed:
            if self._drawing:
                self._draw_again = True
                return
            self._drawing, self._draw_again, self._is_live = True, False, False
        try:
            self._client.send([*first, *picture_commands(self.pane)], self._drawn)
        except OSError:
            pass  # The end of the client is on its way.

    def _drawn(self, blocks):
        with self._changed:
            self._drawing = False
            again = self._draw_again
        if blocks is None:
            return
        info = parse_info(blocks[-4])
        self.size = (info["pane_width"], info["pane_height"])
        if again:
            self._draw()
            return
        with self._changed:
            if self._drawing or self.reason is not None:
                return
            self._frames, self._held, self._behind, self._is_live = [], 0, False, True
        self._push(self._state(reset=True), frame(BYTES, picture(info, *blocks[-3:])))

    def _notice(self, words):
        if words[0] in CLIENT_NOTICES:
            self._client.send(["list-clients -F '#{client_name} #{session_id} #{window_id}'"], self._clients)
        elif words[0] == "%layout-change" and words[1] == self.window:
            self._client.send([info_command(self.pane)], self._new_size)
        elif words[0] == "%pause" and words[1] == self.pane:
            self._draw([f"refresh-client -A '{self.pane}:continue'"])
        elif words[0] in ("%session-changed",) and words[1] != self._session:
            self._end_from_client("pane_gone")

    def _marked(self, blocks):
        if blocks is None or blocks[-1] != [b"1"]:
            self._is_refused = blocks is not None
            self._end_from_client("pane_gone")
            return
        if not self.shared:
            self._set_size(*self._wanted)
        self._client.send([info_command(self.pane)], self._first_info)

    def _first_info(self, blocks):
        if blocks is None:
            self._end_from_client("pane_gone")
            return
        self._new_size(blocks)
        self._client.send([info_command(self.pane)], self._settled)

    def _settled(self, blocks):
        if blocks is not None:
            info = parse_info(blocks[-1])
            self._name = info["client_name"]
            self.size = (info["pane_width"], info["pane_height"])
            self._ready.set()
            self._notice(CLIENT_NOTICES)  # Somebody may have come between the look and the start.

    def _new_size(self, blocks):
        if blocks is None:
            return
        info = parse_info(blocks[-1])
        size = (info["pane_width"], info["pane_height"])
        if self.shared:
            self._keep_window_size(info["window_width"], info["window_height"])
        if not self.shared and size != self._wanted and self._fitted != self._wanted:
            # Borders take a row. Ask once for that much more.
            self._fitted = self._wanted
            cols, rows = self._wanted
            self._set_size(2 * cols - size[0], 2 * rows - size[1])
            self._client.send([info_command(self.pane)], self._new_size)
        elif size != self.size:
            self.size = size
            self._draw()

    def _keep_window_size(self, cols, rows):
        """Give this client the size of the window while a person decides it.

        tmux does not look at it then. But when the person leaves, this is the only client, and tmux gives the
        window its size at once, before take() can note what the window was like.
        """
        if (cols, rows) != self._kept_size:
            self._set_size(cols, rows)
            self._kept_size = (cols, rows)

    def _set_size(self, cols, rows):
        self._kept_size = None
        if cols > 0 and rows > 0:
            self._client.send([f"refresh-client -C {cols},{rows}"])

    def _clients(self, blocks):
        if blocks is None or self._name is None:
            return
        rows = [line.decode("utf-8", "replace").rsplit(" ", 2) for line in blocks[-1]]
        shared = any(name != self._name and (session == self._session or window == self.window)
                     for name, session, window in rows)
        # end() sets the reason under this lock before it gives the window back, so it cannot come between.
        with self._changed:
            if self.reason is not None or shared == self.shared:
                return
            if shared:
                self._hand_over()
            else:
                try:
                    found, alone = take(self._base, self.pane, self.number, self._name)
                except WindowTaken:
                    return
                if not alone:
                    return
                self._before = found
                self._client.send(["refresh-client -f '!ignore-size'"])
            self.shared = shared
        self._fitted = None
        if not shared:
            self._set_size(*self._wanted)
        self._push(self._state(reset=False))
        self._client.send([info_command(self.pane)], self._new_size)

    def _hand_over(self):
        """The window is somebody else's now: undo what was done to it, and keep nothing to undo later."""
        before = self._before
        undo = [f"resize-pane -Z -t {self.pane}", f"select-pane -t {before['active']}"]
        if before["current"] != self.window:
            undo.append(f"select-window -t {before['session']}:{before['current']}")
        self._client.send([
            "refresh-client -f ignore-size",
            f"if-shell -F -t {self.pane} '#{{&&:#{{window_zoomed_flag}},#{{pane_active}}}}' '{' ; '.join(undo)}'",
            f"set-option -wu -t {self.window} {MARK}",
        ])
        # Alone, because it fails when a pane came or went. That is no harm.
        zoom = [f"resize-pane -Z -t {before['active']}"] if before["zoomed"] else []
        self._client.send([f"select-layout -t {self.window} '{before['layout']}'", *zoom])

    def _still_there(self, blocks):
        if blocks is None:
            self._end_from_client("pane_gone")
            return
        info = parse_info(blocks[-1])
        if not self._is_agent(info):
            self._end_from_client("agent_ended")
        elif info["window_id"] != self.window:
            self._end_from_client("pane_gone")

    def _client_ended(self):
        self._end_from_client("pane_gone")

    def _end_from_client(self, reason):
        # This thread must read on until the client has gone, so it does not wait here.
        self._mark_end(reason)
        self._ready.set()
        self._client.close()

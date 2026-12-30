"""One tmux control-mode client: fixed commands go in as lines, answers and pane output come back."""

from __future__ import annotations

from collections import deque
import re
import secrets
from threading import Lock, Thread

_OCTAL = re.compile(rb"\\([0-7]{3})")


def unescape(data: bytes) -> bytes:
    return _OCTAL.sub(lambda match: bytes((int(match[1], 8) & 0xFF,)), data)


class ControlClient:
    """Everything that arrives is handled in one thread, in the order in which tmux did it.

    on_output(pane, bytes), on_notice(words) and on_end() are called there, as are the answers to send().
    """

    def __init__(self, process, on_output, on_notice, on_end):
        self._process = process
        self._on_output = on_output
        self._on_notice = on_notice
        self._on_end = on_end
        self._lock = Lock()
        self._waiting = deque()
        self._token = secrets.token_hex(8)
        self._count = 0
        Thread(target=self._read, daemon=True).start()

    def send(self, commands, answer=None):
        """Run the commands as one step of tmux. `answer` gets their outputs, or None when one failed."""
        with self._lock:
            self._count += 1
            # Text on a screen cannot pass for the end of an answer: it does not know the token.
            mark = f"{self._token}.{self._count}"
            line = " ; ".join([*commands, f"display-message -p '{mark}'"]) + "\n"
            self._waiting.append(([mark.encode("ascii")], [], answer))
            try:
                self._process.stdin.write(line.encode("ascii"))
                self._process.stdin.flush()
            except (OSError, ValueError):
                self._waiting.pop()
                raise OSError("the terminal client is gone") from None

    def close(self):
        """No more input: the client leaves, and its helper gives the window back."""
        with self._lock:
            try:
                self._process.stdin.close()
            except OSError:
                pass

    def _read(self):
        header = None
        lines = []
        try:
            for raw in self._process.stdout:
                raw = raw[:-1] if raw.endswith(b"\n") else raw
                if header is not None:
                    if raw in (b"%end " + header, b"%error " + header):
                        if header.endswith(b" 1"):  # An answer to this client, not to its own start.
                            self._answered(lines, raw.startswith(b"%error "))
                        header, lines = None, []
                    else:
                        lines.append(raw)
                elif raw.startswith(b"%begin "):
                    header = raw[len(b"%begin "):]
                elif raw.startswith(b"%extended-output "):
                    head, _, data = raw.partition(b" : ")
                    self._on_output(head.split(b" ")[1].decode("ascii"), unescape(data))
                elif raw.startswith(b"%output "):
                    _, pane, data = raw.split(b" ", 2)
                    self._on_output(pane.decode("ascii"), unescape(data))
                elif raw.startswith(b"%"):
                    self._on_notice(raw.decode("utf-8", "replace").split(" "))
        except Exception:
            pass  # Never with its text: it could hold the screen. The end below says enough.
        finally:
            with self._lock:
                waiting, self._waiting = self._waiting, deque()
            for _, _, answer in waiting:
                if answer is not None:
                    answer(None)
            self._on_end()

    def _answered(self, lines, failed):
        with self._lock:
            if not self._waiting:
                return
            mark, blocks, answer = self._waiting[0]
            finished = failed or lines == mark
            if finished:
                self._waiting.popleft()
            else:
                blocks.append(lines)
        if finished and answer is not None:
            answer(None if failed else blocks)

"""Take a tmux window for one terminal of the map, and give it back as it was.

What the window looked like is kept in tmux itself, as an option of the window. This file is also the small
process between the map server and tmux (`attach`): when the server ends, in any way, the control client
loses its input and ends, and this process gives the window back.
"""

from __future__ import annotations

import contextlib
import json
import os
import re
import signal
import subprocess
import sys

MARK = "@wolfmux_map_term"
CLIENT_MARK = "@wolfmux_map_client"
TMUX_SECONDS = 3
_KEPT_ENVIRONMENT = ("HOME", "TMUX_TMPDIR", "TZ")
_WINDOW = "#{session_id} #{window_id} #{pane_id} #{window_zoomed_flag} #{window_width} #{window_height} #{window_layout}"


class WindowError(Exception):
    """tmux did not answer, or does not know the pane."""


class WindowTaken(WindowError):
    """Another map server that still runs has a terminal in this window."""


def environment():
    kept = {name: os.environ[name] for name in _KEPT_ENVIRONMENT if name in os.environ}
    return {**kept, "LC_ALL": "en_US.UTF-8", "TERM": "xterm-256color", "PATH": "/usr/bin:/bin"}


def tmux(base, *arguments, check=True):
    """The output of one tmux call. `base` is the program and its socket; -N never starts a server."""
    try:
        done = subprocess.run([*base, *arguments], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                              stderr=subprocess.DEVNULL, env=environment(), timeout=TMUX_SECONDS)
    except (OSError, subprocess.SubprocessError):
        raise WindowError from None
    if check and done.returncode:
        raise WindowError
    return done.stdout.decode("utf-8", "replace").rstrip("\n")


def _look(base, target):
    session, window, _, zoomed, width, height, layout = tmux(
        base, "display-message", "-p", "-t", target, _WINDOW).split(" ")
    active = tmux(base, "list-panes", "-t", window, "-f", "#{pane_active}", "-F", "#{pane_id}")
    current = tmux(base, "list-windows", "-t", session, "-f", "#{window_active}", "-F", "#{window_id}")
    return {
        "session": session, "window": window, "active": active, "current": current, "zoomed": zoomed == "1",
        "width": width, "height": height, "layout": layout,
        "panes": tmux(base, "list-panes", "-t", window, "-F", "#{pane_id}").split(),
    }


def is_shown(base, session, window, own_client=None):
    """Whether another client has this session, or this window through another one."""
    for line in tmux(base, "list-clients", "-F", "#{client_name} #{session_id} #{window_id}").splitlines():
        name, its_session, its_window = line.rsplit(" ", 2)
        if name != own_client and (its_session == session or its_window == window):
            return True
    return False


def _mark_of(base, window):
    try:
        mark = json.loads(tmux(base, "show-options", "-wqv", "-t", window, MARK) or "null")
    except ValueError:
        return None
    return mark if isinstance(mark, dict) else None


def _is_running(pid):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except OSError:
        pass
    return True


def _is_other_map_here(base, window, number, own_client):
    """Whether another map server has a terminal in this window, alone or beside a person."""
    mark = _mark_of(base, window)
    if mark is not None and mark.get("id") != number and _is_running(mark.get("server", 0)):
        return True
    # Beside a person there is no mark. The name of a client that is gone says nothing.
    client = tmux(base, "show-options", "-wqv", "-t", window, CLIENT_MARK)
    return client not in ("", own_client) and client in tmux(
        base, "list-clients", "-F", "#{client_name}").splitlines()


def _unset_client_mark(base, window, client):
    """Remove the mark of this client, in one step of tmux: another map may have set its own by now."""
    is_its = f"#{{==:#{{{CLIENT_MARK}}},{client}}}" if re.fullmatch(r"client-[0-9]+", client) else "1"
    tmux(base, "if-shell", "-F", "-t", window, is_its, f"set-option -wu -t {window} {CLIENT_MARK}", check=False)


def _forget_gone_client(base, window):
    """The mark of a client that was killed would keep the next one from setting its own."""
    client = tmux(base, "show-options", "-wqv", "-t", window, CLIENT_MARK)
    if client and client not in tmux(base, "list-clients", "-F", "#{client_name}").splitlines():
        _unset_client_mark(base, window, client)


def take(base, pane, number, own_client=None):
    """Show this pane alone in its window. False, and nothing changed, when somebody else looks at it.

    WindowTaken, and nothing changed, when that somebody is another map: each of the two would take the
    other for a person, and the size of the window would be lost.
    """
    now = _look(base, pane)
    old = _mark_of(base, now["window"])
    if old is not None and old.get("id") != number and not _is_running(old.get("server", 0)):
        give_back(base, now["window"], old["id"])  # Of a server and a helper that were both killed.
        now = _look(base, pane)
    shown = is_shown(base, now["session"], now["window"], own_client)
    # After the look at the clients: a map sets its mark before its client comes.
    if _is_other_map_here(base, now["window"], number, own_client):
        raise WindowTaken
    _forget_gone_client(base, now["window"])
    if shown:
        return now, False
    size_option = tmux(base, "show-options", "-wqv", "-t", now["window"], "window-size")
    mark = {**now, "id": number, "server": os.getpid(), "pane": pane, "size": size_option}
    try:
        # -o sets it only when there is none, in one step of tmux: of two maps at once, one gets the window.
        tmux(base, "set-option", "-wo", "-t", now["window"], MARK, json.dumps(mark))
    except WindowError:
        if _is_other_map_here(base, now["window"], number, own_client):
            raise WindowTaken from None
        raise
    try:
        tmux(base, "select-window", "-t", f"{now['session']}:{now['window']}", ";", "select-pane", "-t", pane)
        # select-pane ends a zoom, but not when this very pane was the zoomed one.
        tmux(base, "if-shell", "-F", "-t", pane, "#{window_zoomed_flag}", "", f"resize-pane -Z -t {pane}")
    except WindowError:
        # A mark left behind would refuse this team to every other terminal while this server runs.
        with contextlib.suppress(WindowError):
            give_back(base, now["window"], number, own_client)
        raise
    return now, True


def give_back(base, window, number, own_client=None):
    """Undo take(). Once somebody else looks at the window, only the zoom is undone."""
    mark = _mark_of(base, window)
    if mark is None or mark.get("id") != number:
        return
    pane = mark["pane"]
    try:
        now = _look(base, window)
        ours = now["active"] == pane
        if ours and now["zoomed"] and not (mark["zoomed"] and mark["active"] == pane):
            tmux(base, "resize-pane", "-Z", "-t", pane)
        if not is_shown(base, mark["session"], window, own_client):
            _restore(base, window, mark, now, ours)
    finally:
        tmux(base, "set-option", "-wu", "-t", window, MARK, check=False)


def _restore(base, window, mark, now, ours):
    # Each step alone: a pane or window that is gone by now must not stop the others.
    if (now["width"], now["height"]) != (mark["width"], mark["height"]):
        tmux(base, "resize-window", "-t", window, "-x", mark["width"], "-y", mark["height"], check=False)
        if mark["size"]:
            tmux(base, "set-option", "-w", "-t", window, "window-size", mark["size"], check=False)
        else:
            tmux(base, "set-option", "-wu", "-t", window, "window-size", check=False)
    keeps_zoom = mark["zoomed"] and mark["active"] == mark["pane"]
    if now["panes"] == mark["panes"]:
        # This ends a zoom, so a zoom that was there before is made again.
        tmux(base, "select-layout", "-t", window, mark["layout"], check=False)
        if ours and keeps_zoom:
            tmux(base, "if-shell", "-F", "-t", mark["pane"], "#{window_zoomed_flag}", "",
                 f"resize-pane -Z -t {mark['pane']}", check=False)
    if ours and mark["active"] != mark["pane"]:
        tmux(base, "select-pane", "-t", mark["active"], check=False)
        if mark["zoomed"]:
            tmux(base, "resize-pane", "-Z", "-t", mark["active"], check=False)
    if now["current"] == window and mark["current"] != window:
        tmux(base, "select-window", "-t", f"{mark['session']}:{mark['current']}", check=False)


def main(arguments):
    """attach <program> <socket name> <number> <window> <session> <client flags>"""
    _, program, name, number, window, session, flags = arguments
    base = [program, "-N", "-L", name]
    client = subprocess.Popen([*base, "-C", "attach-session", "-E", "-f", flags, "-t", session],
                              stderr=subprocess.DEVNULL, env=environment())
    # This process must outlive every end of the client: it is the one that cleans up.
    signal.signal(signal.SIGTERM, lambda _number, _frame: client.terminate())
    for number_of in (signal.SIGHUP, signal.SIGINT):
        signal.signal(number_of, lambda _number, _frame: None)
    os.close(0)
    os.close(1)
    client.wait()
    try:
        give_back(base, window, number)
        _unset_client_mark(base, window, f"client-{client.pid}")  # tmux names a client without a terminal so.
    except WindowError:
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

"""What tmux knows of a pane, and the bytes that draw it on an empty terminal."""

from __future__ import annotations

HISTORY_LINES = 2000
_NUMBERS = (
    "pane_pid", "pane_dead", "pane_in_mode", "pane_synchronized", "pane_input_off",
    "pane_width", "pane_height", "history_size", "alternate_on", "cursor_x", "cursor_y",
    "scroll_region_upper", "scroll_region_lower", "origin_flag", "wrap_flag", "insert_flag", "cursor_flag",
    "keypad_cursor_flag", "keypad_flag", "mouse_standard_flag", "mouse_button_flag", "mouse_all_flag",
    "mouse_utf8_flag", "mouse_sgr_flag", "bracket_paste_flag", "window_width", "window_height",
)
_WORDS = ("window_id", "session_id", "client_name")
INFO = "|".join(f"#{{{name}}}" for name in _NUMBERS + _WORDS)
# Terminal modes that are off on an empty terminal.
_MODES = (
    ("insert_flag", b"4"), ("keypad_cursor_flag", b"?1"), ("mouse_standard_flag", b"?1000"),
    ("mouse_button_flag", b"?1002"), ("mouse_all_flag", b"?1003"), ("mouse_utf8_flag", b"?1005"),
    ("mouse_sgr_flag", b"?1006"), ("bracket_paste_flag", b"?2004"),
)


def info_command(pane):
    return f"display-message -p -t {pane} '{INFO}'"


def parse_info(lines):
    """The answer to info_command, or ValueError. An older tmux leaves a flag it does not know empty."""
    parts = b"\n".join(lines).decode("utf-8", "replace").split("|")
    if len(parts) != len(_NUMBERS) + len(_WORDS):
        raise ValueError("unexpected answer")
    numbers = {name: int(part or 0) for name, part in zip(_NUMBERS, parts)}
    return {**numbers, **dict(zip(_WORDS, parts[len(_NUMBERS):]))}


def picture_commands(pane):
    """One step of tmux, so that nothing the pane prints can fall between the parts."""
    return [
        info_command(pane),
        f"capture-pane -p -e -t {pane} -S -{HISTORY_LINES} -E -1",
        f"capture-pane -p -e -t {pane}",
        f"capture-pane -p -e -a -q -t {pane}",
    ]


def picture(info, history, screen, saved):
    height = info["pane_height"]
    before = history if info["history_size"] else []  # Without history tmux hands out the first line.
    screen = (screen + [b""] * height)[:height]
    if info["alternate_on"]:
        saved = (saved + [b""] * height)[:height]
        parts = [b"\r\n".join(before + saved), b"\x1b[0m\x1b[?1049h\x1b[H", b"\r\n".join(screen)]
    else:
        parts = [b"\r\n".join(before + screen)]
    parts.append(b"\x1b[0m")
    parts.extend(b"\x1b[" + mode + b"h" for name, mode in _MODES if info[name])
    if info["keypad_flag"]:
        parts.append(b"\x1b=")
    if not info["wrap_flag"]:
        parts.append(b"\x1b[?7l")
    upper, lower = info["scroll_region_upper"], info["scroll_region_lower"]
    if (upper, lower) != (0, height - 1):
        parts.append(b"\x1b[%d;%dr" % (upper + 1, lower + 1))
    row = info["cursor_y"]
    if info["origin_flag"]:
        parts.append(b"\x1b[?6h")
        row -= upper
    parts.append(b"\x1b[%d;%dH" % (row + 1, info["cursor_x"] + 1))
    if not info["cursor_flag"]:
        parts.append(b"\x1b[?25l")
    return b"".join(parts)

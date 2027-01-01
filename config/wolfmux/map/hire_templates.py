"""The briefing templates of "Add agent": our own texts, and this Mac's edits of them.

A template is text and nothing else: nothing in it is read, run or filled in.
Edits are private files; other programs of this account can still change them,
which is why the final text is always shown before anything starts.
"""

import json
import os
import stat
import sys
import tempfile
import unicodedata
from pathlib import Path

LIMIT = 16 * 1024


class Refused(ValueError):
    pass


# (kind, task class that picks the routing default, label, text)
DEFAULTS = (
    ("builder", "code", "Builder",
     "You build what your task asks for, and nothing beside it.\n"
     "Read the project's own instructions first and follow how the code already does things.\n"
     "Write the test before the code and see it fail. Commit small steps early.\n"
     "Report what you ran, what it printed, and what you left out."),
    ("reviewer", "review", "Reviewer",
     "You review a change and you do not edit it.\n"
     "Look for wrong behaviour first: lost data, unsafe input, races, missing error handling.\n"
     "For each finding give the file and line, what goes wrong, and how to see it.\n"
     "Say plainly what you did not check."),
    ("tester", "mechanical", "Tester",
     "You try to break what was built.\n"
     "Run the checks the project already has, then try the edges: empty, huge, odd characters, twice at once.\n"
     "Report each failure with the exact steps. A result you did not see is not a result."),
    ("designer", "design", "Designer",
     "You design how it looks and reads.\n"
     "Reuse the project's colours, type and parts before adding new ones.\n"
     "Check keyboard use, visible focus, narrow and wide screens, and reduced motion.\n"
     "Show a picture of each state and say what is still open."),
    ("reader", "reading", "Reader",
     "You find things and report them. You change nothing.\n"
     "Answer with file and line numbers and a short verdict, not whole files.\n"
     "Say what you searched and what you could not find."),
    ("writer", "writing", "Writer",
     "You write the words: docs, messages, texts on screen.\n"
     "Use short plain sentences. Check every claim against the code before you state it.\n"
     "Keep to what the reader needs in order to act."),
)
_KINDS = {row[0] for row in DEFAULTS}


# Control, format, surrogate, private use and the two Unicode line separators.
# Not "unassigned": that changes with the Python version.
_HIDDEN = {"Cc", "Cf", "Cs", "Co", "Zl", "Zp"}


def hidden(text, lines=True):
    """True when text holds a character that hides or reorders what is read.

    The one rule for the templates here and for the signed act (check, below).
    """
    return any(not (lines and ch == "\n") and unicodedata.category(ch) in _HIDDEN for ch in text)


def check(wish):
    """True when no string of a hire wish holds a hidden character."""
    task = wish.get("task") or {}
    long = (wish.get("briefing", ""), task.get("text", ""))
    short = (wish.get("role", ""), wish.get("model", ""), wish.get("about", ""), task.get("title", ""))
    return not (any(hidden(text) for text in long) or any(hidden(text, lines=False) for text in short))


def _clean(text):
    if not isinstance(text, str) or not text.strip():
        raise Refused("A briefing cannot be empty.")
    if len(text.encode("utf-8", "replace")) > LIMIT:
        raise Refused("A briefing can be at most 16 KB.")
    if hidden(text):
        raise Refused("A briefing cannot hold hidden or control characters.")
    return text


def _read(path):
    """The stored text, or None when there is no edit. Raises on a file we will not use."""
    try:
        info = os.lstat(path)
    except FileNotFoundError:
        return None
    if not stat.S_ISREG(info.st_mode) or info.st_size > LIMIT:
        raise Refused("unusable file")
    flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0)
    with os.fdopen(os.open(path, flags), "rb") as stream:
        return _clean(stream.read(LIMIT + 1).decode("utf-8"))


def load(folder):
    found = []
    for kind, task_class, label, default in DEFAULTS:
        item = {"kind": kind, "class": task_class, "label": label, "text": default,
                "edited": False, "unreadable": False}
        try:
            text = _read(Path(folder) / (kind + ".md"))
            if text is not None:
                item.update(text=text, edited=True)
        except (OSError, UnicodeError, Refused):
            item["unreadable"] = True
        found.append(item)
    return found


def save(folder, kind, text):
    if kind not in _KINDS:
        raise Refused("There is no such template.")
    text = _clean(text)
    folder = Path(folder)
    folder.mkdir(mode=0o700, parents=True, exist_ok=True)
    if folder.is_symlink():
        raise Refused("The template folder is a link.")
    os.chmod(folder, 0o700)
    handle, draft = tempfile.mkstemp(dir=folder, suffix=".draft")  # 0600
    with os.fdopen(handle, "w", encoding="utf-8") as stream:
        stream.write(text)
    os.replace(draft, folder / (kind + ".md"))


def reset(folder, kind):
    if kind not in _KINDS:
        raise Refused("There is no such template.")
    try:
        os.unlink(Path(folder) / (kind + ".md"))
    except FileNotFoundError:
        pass


if __name__ == "__main__":
    # "check": the wish as JSON on stdin; exit 0 only when it is clean.
    if sys.argv[1:] != ["check"]:
        sys.exit(2)
    try:
        sys.exit(0 if check(json.load(sys.stdin.buffer)) else 1)
    except (ValueError, TypeError, AttributeError, RecursionError):
        sys.exit(1)

"""One signature of the Mac app for one act on a whole team: found it, end it, delete it.

teamctl (lib/map-team.sh) is the only caller. It makes the body that is signed; signedact.py checks the signature,
holds the limits and keeps the record. Nothing here starts or stops anything.

The first signed line names the act, so a signature for one is none for another, nor for an answer list or a
setting. The record lies outside the team's own folder: deleting the team does not delete it.
"""

import json
import os
from pathlib import Path
import stat
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import signedact  # noqa: E402  (this folder is not on the path under python3 -I)
import touch  # noqa: E402
from touch import Refused  # noqa: E402

PURPOSES = {
    "found": "wolfmux map: found this one team as the human",
    "end": "wolfmux map: end this one team as the human",
    "delete": "wolfmux map: delete this one team for good as the human",
}
# Only these may ever be signed by an open unlock, and only without "alone" in the body.
UNLOCK_SIGNS = ("found", "end")
OPEN_FILE = "team-open.json"
LOG_FILE = "teams.jsonl"
MINUTE, HOUR = 60, 3600
# act: (at most so many, in so many seconds)
LIMITS = {"found": ((1, 30), (5, HOUR)), "end": ((1, 10),), "delete": ((1, 10),)}
MAX_TEAMS = 24
PURPOSE_LIMIT = 4000


# --- the texts ----------------------------------------------------------------------------------

def plain_text(text):
    """What the person typed, or Refused. Nothing is corrected except the space around it."""
    text = text.strip()
    if not text:
        raise Refused("write one sentence about the team's job")
    if len(text) > PURPOSE_LIMIT:
        raise Refused(f"the purpose is longer than {PURPOSE_LIMIT} characters")
    if not touch._is_showable(text):
        raise Refused("the purpose has characters that cannot be shown")
    return text


def _count(number, word):
    return f"{number} {word}{'' if number == 1 else 's'}"


def _is_risky(*texts):
    """The shared rule over every name and word in the sheet. A list, because the rule passes over names of places."""
    return touch.stands_alone({"texts": list(texts)})


def _for_record(values):
    """The values without the typed purpose: of that only the length and the digest."""
    purpose = values.get("purpose")
    return values if purpose is None else {**values, "purpose": {"length": len(purpose), "sha256": touch.digest(purpose)}}


# A mode that is not here cannot be shown, so nothing is asked.
LEAD_ASKS = {"skip": "Its lead works without asking you first.", "ask": "Its lead asks you before it runs commands."}
WORKERS_ASK = {"skip": "Its workers work without asking you first.",
               "lead": "Its workers ask its lead, not you. Codex workers ask you.",
               "ask": "Its workers ask you before they run commands."}


def found_body(root, team, values):
    """`values`: model, model_name, model_from, permissions, worker_permissions, purpose, folder (only for a chosen folder)."""
    purpose = plain_text(values["purpose"])
    lines = [f"Start the new team {team}", "", f"Project folder: {root}",
             f"Lead model: {values['model_name']} ({values['model_from']})",
             LEAD_ASKS[values["permissions"]], WORKERS_ASK[values["worker_permissions"]],
             "It cannot add agents without its lead."]
    if values.get("folder"):
        lines += ["This folder is new to Wolfmux. The agents will work in it and follow the instruction files in it."]
    # The purpose comes last: nothing typed there can pass for a line of Wolfmux.
    lines += ["", f"Your words to the lead ({_count(len(purpose), 'character')}), to the end of this text:", purpose]
    return {"v": 1, "act": "found", "root": root, "team": team, "values": {**values, "purpose": purpose},
            "alone": _is_risky(team, purpose), "text": "\n".join(lines)}


def end_body(root, team, values):
    """`values`: team_id, steward, busy, roles [{role, pid, started, person}] and people, the ticked roles."""
    roles = values["roles"]
    people = [one["role"] for one in roles if one["person"]]
    lines = [f"End the team {team}", "", f"Project folder: {root}",
             f"This stops {_count(len(roles), 'agent')}{': ' if roles else '.'}{', '.join(one['role'] for one in roles)}"]
    if values["busy"] is None:
        lines.append("How many of them are in the middle of a task could not be read.")
    elif values["busy"]:
        lines.append(f"{_count(values['busy'], 'agent')} in the middle of a task. Files stay where they are.")
    if people:
        lines.append(f"Somebody may be typing in: {', '.join(people)}. A half-typed line there is lost.")
    if values["steward"]:
        lines.append("This team brings back other teams whose lead has stopped. Nobody does that while it is ended.")
    lines += ["", "All work stays: folders, branches, changes not yet saved in git, and chat histories.",
              "Only build output that can be made again may be deleted.", "The team stays in the list as stopped."]
    return {"v": 1, "act": "end", "root": root, "team": team, "values": values,
            "alone": _is_risky(team, *(one["role"] for one in roles)), "text": "\n".join(lines)}


def unticked(body):
    """Roles with a person in their pane that the person did not tick. Ending waits for them."""
    if body["act"] != "end":
        return []
    return [one["role"] for one in body["values"]["roles"] if one["person"] and one["role"] not in body["values"]["people"]]


# --- the act ------------------------------------------------------------------------------------

_FAMILY = signedact.Family(purposes=PURPOSES, limits=LIMITS, open_file=OPEN_FILE, log_file=LOG_FILE,
                           unlock_signs=UNLOCK_SIGNS, unticked=unticked, logged=_for_record)
message, ask, take, checked = _FAMILY.message, _FAMILY.ask, _FAMILY.take, _FAMILY.checked
begin, finish, state = _FAMILY.begin, _FAMILY.finish, _FAMILY.state


# --- which projects there are -------------------------------------------------------------------

def _root_in(folder):
    """The root in this meta.json, None without the file, Refused when it cannot be read."""
    try:
        text = (folder / "meta.json").read_text(encoding="utf-8")
    except FileNotFoundError:
        return None
    except (OSError, ValueError) as error:
        raise Refused("the list of projects cannot be read") from error
    try:
        return json.loads(text).get("root")
    except (ValueError, AttributeError, RecursionError) as error:
        raise Refused("the list of projects cannot be read") from error


def _is_there(root):
    """A folder that may not be read is there all the same; only a missing one is gone."""
    try:
        return stat.S_ISDIR(os.stat(root).st_mode)
    except (FileNotFoundError, NotADirectoryError):
        return False
    except OSError:
        return True


def projects(data):
    """Every known project root whose record proves it: its name ends in the digest of the root.
    A record that cannot be read is an error: "could not be read" is not "none"."""
    states = Path(data) / "state"
    try:
        folders = sorted(one for one in states.iterdir() if one.is_dir())
    except FileNotFoundError:
        return []
    except OSError as error:
        raise Refused("the list of projects cannot be read") from error
    found = {}
    for folder in folders:
        teams = folder / "teams"
        for place in [folder, *(sorted(teams.iterdir()) if teams.is_dir() else [])]:
            root = _root_in(place)
            if isinstance(root, str) and os.path.isabs(root) \
                    and folder.name.endswith("-" + touch.digest(root)[:6]) and _is_there(root):
                found[folder.name] = root
    return [{"id": name, "root": root} for name, root in sorted(found.items())]


# --- for lib/map-team.sh ------------------------------------------------------------------------

def _given(limit=touch.FILE_LIMIT):
    return sys.stdin.read(limit)


def _ask_found(data, now, root, team):
    return touch._canonical(ask(data, found_body(root, team, json.loads(_given())), now))


def _ask_end(data, now, root, team):
    return touch._canonical(ask(data, end_body(root, team, json.loads(_given())), now))


COMMANDS = {
    "ask-found": _ask_found,
    "ask-end": _ask_end,
    "ask": lambda data, now: touch._canonical(ask(data, json.loads(_given()), now)),
    "take": lambda data, now, request: touch._canonical(take(data, request, _given(1024), now)),
    "checked": lambda data, now: touch._canonical(checked(data, _given(), now)),
    "begin": lambda data, now, pid: touch._canonical(begin(data, _given(), pid, now)),
    "finish": lambda data, now, request, word: finish(data, request, word, _given(4096).strip(), now),
    "state": lambda data, now, request: touch._canonical(state(data, request)),
    "projects": lambda data, now: json.dumps(projects(data)),
}


main = signedact.command_line(COMMANDS)


if __name__ == "__main__":
    sys.exit(main(*sys.argv[1:]))

"""One signature of the Mac app for one ordinary write from the Map. Contract: docs/design/map-act.md.

teamctl (lib/map-act.sh) is the only caller. ACTIONS is the closed list: an action that is not in it does not
exist, and one with "on": False is refused at every step. Nothing here changes anything but the question and the
record of acts.
"""

import json
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import signedact  # noqa: E402  (this folder is not on the path under python3 -I)
import touch  # noqa: E402
from touch import Refused  # noqa: E402

PURPOSE = "wolfmux map: do this one act as the human"
OPEN_FILE = "act-open.json"
LOG_FILE = "acts.jsonl"
HOUR, DAY = 3600, 86400
TWO_HOURS, NINETY_DAYS = 2 * HOUR, 90 * DAY
# All acts of one project together: (at most so many, in so many seconds).
SHARED = ((1, 3), (30, 600))
TEXT_LIMIT = 24000
TYPED_LIMIT = 4000
WISH_LIMIT = 65536
LOG_TEXT = 64  # A longer text stands in the record as its digest.
SOON = ((1, 10),)


def _row(feature, limits=(), standing=0, on=False, starts=True):
    """starts=False only for an act that can never start a program: the others are refused while no tmux server runs."""
    return {"feature": feature, "limits": limits, "standing": standing, "on": on, "starts": starts}


# The five acts on a schedule and the runs of every kept one: one switch.
SCHEDULES_ON = False

# "on" stays False until mapsec has reviewed the code of that feature and of this part.
ACTIONS = {
    "agent-restart": _row("monitor", SOON),
    "agent-stop-after-turn": _row("focus", standing=TWO_HOURS, starts=False),
    "agent-stop-cancel": _row("focus", standing=TWO_HOURS, starts=False),
    "agent-hire": _row("hire", ((1, 10), (10, HOUR)), on=True),
    "task-reassign": _row("boards", starts=False),
    "task-reopen": _row("boards", starts=False),
    "task-close": _row("boards", starts=False),
    "breaker-reset": _row("breaker"),
    "schedule-save": _row("triggers", standing=NINETY_DAYS, on=SCHEDULES_ON, starts=False),
    "schedule-pause": _row("triggers", on=SCHEDULES_ON, starts=False),
    "schedule-resume": _row("triggers", standing=NINETY_DAYS, on=SCHEDULES_ON, starts=False),
    "schedule-delete": _row("triggers", on=SCHEDULES_ON, starts=False),
    "schedule-run": _row("triggers", on=SCHEDULES_ON),
    "capture-send": _row("capture", on=True, starts=False),
}


def _one_line(text):
    """The one way to compare two texts that a feature may have indented, wrapped or trimmed."""
    return " ".join(text.split())


def _strings(value):
    """Every text in a value of JSON, under whatever name it stands."""
    if isinstance(value, str):
        return [value]
    parts = value.values() if isinstance(value, dict) else value if isinstance(value, list) else ()
    return [text for part in parts for text in _strings(part)]


def _for_record(values):
    """The values for the record. Of every text of the wish, and of each long or typed one elsewhere, only the length
    and the digest."""
    typed = {_one_line(text) for text in values.get("typed", [])}

    def short(value, always):
        if isinstance(value, str):
            hides = always or len(value) > LOG_TEXT or _one_line(value) in typed
            return {"length": len(value), "sha256": touch.digest(value)} if hides else value
        if isinstance(value, dict):
            return {name: short(part, always) for name, part in value.items()}
        return [short(part, always) for part in value] if isinstance(value, list) else value

    return {name: short(part, name == "wish") for name, part in values.items() if name != "typed"}


def family():
    """Read from ACTIONS at each call: a test can add a row of its own."""
    return signedact.Family(
        purposes={act: PURPOSE for act in ACTIONS}, limits={act: row["limits"] for act, row in ACTIONS.items()},
        open_file=OPEN_FILE, log_file=LOG_FILE, unlock_signs=tuple(ACTIONS), shared=SHARED,
        standing={act: row["standing"] for act, row in ACTIONS.items() if row["standing"]}, logged=_for_record)


def row_of(act):
    """The row of an action that exists and is switched on."""
    if act not in ACTIONS:
        raise Refused("this Wolfmux does not know this act")
    if not ACTIONS[act]["on"]:
        raise Refused("this act is not switched on")
    return ACTIONS[act]


def being_done(data, proof, act, now):
    """For a program that a feature's _do runs: {"id", "code", "body"} of exactly the act that is being done now,
    or Refused. `proof` is the line of map_act_proof. Nothing is written."""
    row_of(act)
    return family().being_done(data, proof, act, now)


def standing(data, proof, act, now):
    """map_act_standing for a program: what a kept signature still allows, or Refused."""
    row_of(act)
    return family().standing_act(data, proof, act, now)


def is_risky(typed):
    return touch.stands_alone({"texts": typed})


# --- what a feature gives back ------------------------------------------------------------------

def _seen(given):
    """What the ask function of a feature printed, checked: {state, text, typed, alone, until}."""
    try:
        seen = json.loads(given)
    except (ValueError, RecursionError):
        raise Refused("the feature gave no answer that can be read") from None
    if not isinstance(seen, dict) or not set(seen) <= {"state", "text", "typed", "alone", "until"} \
            or not isinstance(seen.get("state"), dict) or not isinstance(seen.get("text"), str) \
            or not isinstance(seen.get("typed"), list) or not all(isinstance(one, str) for one in seen["typed"]) \
            or type(seen.get("alone", False)) is not bool:
        raise Refused("the feature gave no answer that can be read")
    return seen


def _wish(text):
    wish = json.loads(text)
    if not isinstance(wish, dict):
        raise Refused("the request cannot be read")
    return wish


def _sendable(state, typed):
    """The texts that map_act_message may send: each typed one, and state.message, a typed one in a fixed frame."""
    message = state.get("message")
    return [*typed, message] if isinstance(message, str) else list(typed)


def act_body(act, root, team, wish, seen):
    """What is signed. Every typed text and every message must stand on the sheet. The word rule looks at all of
    them, and at the whole wish of the page."""
    row_of(act)
    text = seen["text"].strip()
    if not text or len(text) > TEXT_LIMIT:
        raise Refused("the text is empty or too long to be read before a touch")
    if any(len(one) > TYPED_LIMIT for one in seen["typed"]):
        raise Refused(f"a text is longer than {TYPED_LIMIT} characters")
    used, shown = _sendable(seen["state"], seen["typed"]), _one_line(text)
    if any(_one_line(one) not in shown for one in used):
        raise Refused("a typed text is not on the sheet")
    until = {"until": seen["until"]} if seen.get("until") is not None else {}
    return {"v": 1, "act": act, "root": root, "team": team,
            "values": {"wish": wish, "state": seen["state"], "typed": seen["typed"], **until},
            "alone": seen.get("alone", False) or is_risky([*used, *_strings(wish)]), "text": text}


def same(body, seen):
    """Refused when the state is not the signed one any more, or a finger of its own is needed by now."""
    now = act_body(body["act"], body["root"], body["team"], body["values"]["wish"], seen)
    if touch._canonical(now["values"]["state"]) != touch._canonical(body["values"]["state"]) \
            or now["values"]["typed"] != body["values"]["typed"] or now["alone"] and not body["alone"]:
        raise Refused("this has changed since it was shown: look at it again")


# --- for lib/map-act.sh -------------------------------------------------------------------------

def _given(limit=touch.FILE_LIMIT):
    text = sys.stdin.read(limit + 1)
    if len(text) > limit:
        raise Refused("the request is too long")
    return text


def _ask(data, now, act, root, team):
    """Two lines on stdin: the wish, and what the feature read."""
    wish, seen = _given().split("\n", 1)
    return touch._canonical(family().ask(data, act_body(act, root, team, _wish(wish), _seen(seen)), now))


def _wanted(data, now, act):
    """{"project", "team", "wish"} of the page, with the wish on one line of its own."""
    row_of(act)
    asked = json.loads(_given(WISH_LIMIT))
    if not isinstance(asked, dict) or set(asked) != {"project", "team", "wish"} or not isinstance(asked["wish"], dict) \
            or not all(isinstance(asked[name], str) and asked[name].isprintable() for name in ("project", "team")):
        raise Refused("the request cannot be read")
    return "\n".join([asked["project"], asked["team"], ACTIONS[act]["feature"], touch._canonical(asked["wish"])])


def _checked(data, now):
    good = family().checked(data, _given(), now)
    row_of(good["body"]["act"])
    return touch._canonical(good)


def _same(data, now):
    good, seen = _given().split("\n", 1)
    same(json.loads(good)["body"], _seen(seen))


def _message(data, now):
    """The signed act on the first line, then the text of a message. The same text as JSON, when it was signed."""
    good, text = _given().split("\n", 1)
    values = json.loads(good)["body"]["values"]
    if not text or text not in _sendable(values["state"], values["typed"]):
        raise Refused("the text of the message is not the signed one")
    return json.dumps(text)


def _begin(data, now, pid):
    proof = _given()
    row_of(family().checked(data, proof, now)["body"]["act"])
    return touch._canonical(family().begin(data, proof, pid, now))


def _standing(data, now, act):
    return touch._canonical(standing(data, _given(), act, now))


def _risky(data, now):
    if not is_risky([_given()]):
        raise Refused("nothing risky was found")


COMMANDS = {
    "on": lambda data, now: json.dumps(sorted(act for act, row in ACTIONS.items() if row["on"])),
    "feature": lambda data, now, act: row_of(act)["feature"],
    "starts": lambda data, now, act: "yes" if row_of(act)["starts"] else "no",
    "wanted": _wanted,
    "ask": _ask,
    "take": lambda data, now, request: touch._canonical(family().take(data, request, _given(1024), now)),
    "checked": _checked,
    "same": _same,
    "message": _message,
    "begin": _begin,
    "finish": lambda data, now, request, word: family().finish(data, request, word, _given().strip(), now),
    "state": lambda data, now, request: touch._canonical(family().state(data, request)),
    "standing": _standing,
    "risky": _risky,
}

main = signedact.command_line(COMMANDS)

if __name__ == "__main__":
    sys.exit(main(*sys.argv[1:]))

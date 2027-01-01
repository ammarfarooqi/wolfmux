"""Stands in for `teamctl map act` and `teamctl map team` in the checks of the app: real signing code, made-up acts."""

import json
import os
from pathlib import Path
import sys
import time

import key_place
import mapact
import signedact
import teamact
import touch

data = Path(os.environ["WOLFMUX_DATA"])
key_place.KeyPlace(os.environ["TOUCH_TEST_PLACE"]).use()
mapact.ACTIONS["example-note"] = mapact._row("example", on=True)
mapact.ACTIONS["capture-send"] = mapact._row("capture", on=True, starts=False)
mode = json.loads((data / "mode.json").read_text())
area, verb, name = (sys.argv[1:] + [""])[1:4]
core = mapact.family() if area == "act" else teamact


def say(line):
    with open(data / "calls.jsonl", "a") as calls:
        calls.write(json.dumps(line) + "\n")


def asked(given):
    number = sum(json.loads(line)[1] == "ask" for line in (data / "calls.jsonl").read_text().splitlines())
    now = time.time() - (mode.get("late", 0) if number == 1 else 0)
    if area == "act":
        text = mode.get("text", "Write a note") + (f"\nchange {number}" if mode.get("changes") else "")
        seen = {"state": {}, "text": text, "typed": []}
        body = mapact.act_body(name, "/made/up", given["team"], given["wish"], seen)
    elif name == "found":
        body = teamact.found_body("/made/up", given["team"], {
            "model": "opus", "model_name": "Opus", "model_from": "your choice", "permissions": "ask", "worker_permissions": "ask", "purpose": given["purpose"]})
    else:
        roles = [{"role": role, "pid": 1, "started": "x", "person": role in mode["people"]} for role in ("lead", "builder", "docs")]
        body = teamact.end_body("/made/up", given["team"], {
            "team_id": "t", "created_at": "", "steward": False, "busy": 0, "roles": roles, "people": given["people"]})
    return {**core.ask(str(data), body, now), **mode.get("lies", {})}


def answered(request):
    if mode.get("refuses"):
        sys.exit("teamctl: bad word. Nothing was changed.") if mode["refuses"] == 1 else None
        print("teamctl: this has changed since it was shown. Nothing was changed.", file=sys.stderr)
        sys.exit(mode["refuses"])
    proof = touch._canonical(core.take(str(data), request, sys.stdin.read(1024).strip(), time.time()))
    core.begin(str(data), proof, os.getpid(), time.time())
    if mode.get("answer_delay"):
        time.sleep(mode["answer_delay"])
    if mode.get("dies"):
        sys.exit(1)
    word = mode.get("word", "done")
    core.finish(str(data), request, word, "", time.time())
    print(mode.get("done_text", "The note is written.") if word == "done" else "One of two is written.")
    sys.exit(0 if word == "done" else 1)


try:
    given = sys.stdin.read() if verb == "ask" else ""
    say([area, verb, name, json.loads(given) if given else None])
    if verb == "on":
        print(json.dumps([act for act, row in mapact.ACTIONS.items() if row["on"]]))
    elif verb == "ask":
        print(touch._canonical(asked(json.loads(given))))
    elif verb == "answer":
        answered(name)
    elif verb == "state":
        print(touch._canonical(core.state(str(data), name)))
    else:
        sys.exit(f"unknown: {sys.argv}")
except (touch.Refused, signedact.Refused) as problem:
    print(f"teamctl: {problem}", file=sys.stderr)
    sys.exit(77)

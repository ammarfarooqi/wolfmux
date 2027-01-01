"""Stands in for `teamctl map touch` until it is joined to the confirm step: the same answers to the app."""

import json
import os
from pathlib import Path
import sys
import time

import key_place
import touch

data = os.environ["WOLFMUX_DATA"]
lists = Path(data) / "waiting.json"
assert sys.argv[1:3] == ["map", "touch"], sys.argv
if "TOUCH_TEST_PLACE" in os.environ:
    key_place.KeyPlace(os.environ["TOUCH_TEST_PLACE"]).use()
waiting = json.loads(lists.read_text()) if lists.exists() else []
try:
    if sys.argv[3] in ("key", "test", "tested"):
        sys.exit(touch.main(sys.argv[3], data))
    elif sys.argv[3] == "list":
        if waiting:
            plan = waiting[0]
            text = "\n".join(f'{item["n"] + 1}. {item["title"]}' for item in plan["items"])
            asked = touch.challenge(data, plan, text, time.time())
            print(json.dumps(asked))
        else:
            print(json.dumps({"none": True}))
    else:
        assert sys.argv[3] == "answer" and sys.argv[4] == waiting[0]["id"], sys.argv
        if waiting[0].get("breaks"):
            print("1. done\n2. failed")
            sys.exit(1)
        touch.accept(data, waiting[0], sys.stdin.read(), time.time())
        lists.write_text(json.dumps(waiting[1:]))
        print(f'Sent {len(waiting[0]["items"])}.')
except touch.Refused as problem:
    print(f"teamctl: {problem}", file=sys.stderr)
    sys.exit(77)  # Refused: nothing was sent.

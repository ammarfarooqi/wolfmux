#!/bin/bash
# Two map servers on one data folder, the Mac trial app's and the browser's, prepare, discard and
# end lists at the same moment. Never two waiting lists, never a broken file, never an error.
set -eu

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
exec python3 -B - "$REPO" <<'PY'
from datetime import timedelta
import fcntl
import json
import multiprocessing
import os
from pathlib import Path
import sys
import tempfile
import threading
import time
from types import SimpleNamespace

sys.path.insert(0, str(Path(sys.argv[1]) / "config/wolfmux/map"))
import commands

ROUNDS = 40
ITEM = {"n": 0, "agent": "harbor/dock/qa", "root": "/harbor", "project": "harbor", "team": "dock", "role": "qa",
        "task": "t1", "mark": 1, "reason": "Use Inter.", "title": "Pick a font", "why": "which font?",
        "since": "2026-12-29T11:02:03Z", "agent_running": True}


class Commands(commands.MapCommands):
    """The real files and rules; only the look into a team's store is left out, and takes its time."""

    def _resolve(self, items):
        time.sleep(0.005)
        return [ITEM]

    def _count_start(self):
        pass


def body(name):
    return {"kind": "unblock", "id": name, "items": [{key: ITEM[key] for key in ("agent", "task", "since", "reason")}]}


def server(number, data, barrier, results):
    seen = {"saved": 0, "busy": 0, "ended": 0, "errors": []}
    try:
        lists = Commands(SimpleNamespace(data_dir=data, teamctl="teamctl"))
        for turn in range(ROUNDS):
            name = f"{number}{turn:021d}"
            barrier.wait(30)
            try:
                lists.request(body(name))
                mine = True
                seen["saved"] += 1
            except commands.CommandRefused as refused:
                mine = False
                if refused.body["error"]["code"] != "busy":
                    raise
                seen["busy"] += 1
            barrier.wait(30)
            waiting = [path.name for path in Path(data, "map/commands").glob("*.json") if "result" not in path.name]
            if len(waiting) != 1:
                seen["errors"].append(f"{len(waiting)} waiting lists")
            barrier.wait(30)
            if turn % 2:  # Both see the same list run out at the same moment.
                commands._now = lambda real=commands._now: real() + timedelta(hours=1)
                barrier.wait(30)
                ended = lists.lists()
                commands._now = commands._now.__defaults__[0]
                states = {plan["id"]: plan["state"] for plan in ended["recent"]}
                if ended["waiting"] is not None or states.get(waiting[0].partition(".")[0]) != "expired":
                    seen["errors"].append(f"{ended['waiting']} {states}")
                seen["ended"] += 1
            elif mine:
                barrier.wait(30)
                lists.request({"kind": "discard", "id": name})
            else:
                barrier.wait(30)
                lists.lists()
        barrier.wait(30)
    except BaseException as error:
        seen["errors"].append(repr(error))
        barrier.abort()
    results.put(seen)


if __name__ == "__main__":
    fork = multiprocessing.get_context("fork")
    with tempfile.TemporaryDirectory() as root:
        data = Path(root).resolve() / "data"
        data.mkdir(mode=0o700)
        barrier, results = fork.Barrier(2), fork.Queue()
        servers = [fork.Process(target=server, args=(number, str(data), barrier, results)) for number in (1, 2)]
        for process in servers:
            process.start()
        seen = [results.get(timeout=120) for _ in servers]
        for process in servers:
            process.join(30)
        assert not any(one["errors"] for one in seen), seen
        assert sum(one["saved"] for one in seen) == sum(one["busy"] for one in seen) == ROUNDS, seen
        assert all(one["ended"] == ROUNDS // 2 for one in seen), seen
        folder = data / "map/commands"
        assert not list(folder.glob(".*.tmp")), list(folder.iterdir())
        for path in folder.glob("*.json"):
            json.loads(path.read_text())
        # The other server is suspended while it holds the lock: every request gets an answer in time.
        held = os.open(folder, os.O_RDONLY)
        fcntl.flock(held, fcntl.LOCK_EX)
        lists = Commands(SimpleNamespace(data_dir=str(data), teamctl="teamctl"))
        answers = []

        def ask(work):
            begun = time.monotonic()
            try:
                work()
                answers.append(("answered", 0))
            except commands.CommandRefused as refused:
                answers.append((refused.body["error"]["code"], refused.status))
            assert time.monotonic() - begun < commands.LOCK_SECONDS + 2

        works = [lists.lists, lists.lists, lambda: lists.request(body("9" * 22)), lists.lists]
        askers = [threading.Thread(target=ask, args=(work,)) for work in works]
        for asker in askers:
            asker.start()
        for asker in askers:
            asker.join(30)
        assert answers == [("locked", 503)] * 4, answers
        os.close(held)
        lists.lists()
    print("  pass  while another server holds the lock, every request is told to try again within the limit")
    print(f"  pass  two servers at once: {ROUNDS} rounds, one waiting list each time, every file whole")
PY

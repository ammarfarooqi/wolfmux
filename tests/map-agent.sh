#!/bin/bash
# Exercise the authenticated detail route on an in-process loopback listener
# with synthetic records, steps and messages. No stores or transcripts are opened.
set -eu

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
python3 -B - "$REPO/config/wolfmux/map" <<'PY'
import http.client
import json
import sys
from threading import Event, Thread
from time import monotonic, sleep
from types import ModuleType
from urllib.parse import urlencode
from unittest.mock import patch

sys.path.insert(0, sys.argv[1])
from server import AgentDetails, DETAIL_MAX_AGE, DETAIL_TTL, KEY_HEADER, MapServer

prefix = "fixture/default/"
lead_id, first_id, second_id, error_id = [prefix + name for name in ("lead", "one", "two", "error")]
history = [
    {"kind": "editing", "text": f"Editing file{index}.py", "at": "2026-12-29T00:00:00Z", "result": None}
    for index in range(6)
]
waiting = {
    "kind": "waiting", "text": "Waiting for an answer",
    "at": "2026-12-29T00:01:00Z", "result": None,
}
produced = {
    "files": ["file0.py"], "files_count": 1, "commits_ahead": 1,
    "last_test": None, "uncommitted_only": False,
}
sent = {
    "what": "message", "title": "Synthetic", "who": "human", "at": "2026-12-29T00:01:00Z",
}
gates = {agent_id: Event() for agent_id in (lead_id, first_id, second_id)}
started = {agent_id: Event() for agent_id in (*gates, error_id)}


class FixtureFeed:
    def __init__(self):
        self.index = {agent_id: {"fixture_id": agent_id, "private": "PRIVATE_PATH"} for agent_id in started}
        self.index[lead_id]["waiting"] = waiting

    def agent_records(self):
        return self.index

    def agent_messages(self, record):
        assert self.index.get(record["fixture_id"]) == record
        return {"sent": sent, "received": None}

    def snapshot(self):
        return {"projects": []}


def read_history(record):
    agent_id = record["fixture_id"]
    started[agent_id].set()
    if agent_id == error_id:
        raise RuntimeError("PRIVATE_TRANSCRIPT")
    assert gates[agent_id].wait(15), "fixture worker was not released"
    return history


def request(httpd, path, authenticated=True, method="GET", **headers):
    if authenticated:
        headers[KEY_HEADER] = httpd.key
    connection = http.client.HTTPConnection("127.0.0.1", httpd.server_port, timeout=3)
    try:
        connection.request(method, path, headers=headers)
        response = connection.getresponse()
        raw = response.read()
        assert b"PRIVATE_" not in raw
        return response.status, json.loads(raw) if raw else None
    finally:
        connection.close()


def detail(httpd, agent_id):
    return request(httpd, "/api/agent?" + urlencode({"agent": agent_id}))


def wait_for(action, message):
    deadline = monotonic() + 3
    while monotonic() < deadline:
        if value := action():
            return value
        sleep(0.02)
    raise AssertionError(message)


steps = ModuleType("steps")
steps.history = read_history
steps.produced = lambda record: produced
feed = FixtureFeed()
with patch.dict(sys.modules, {"steps": steps}), MapServer(0, feed, {}) as httpd:
    server = Thread(target=httpd.serve_forever)
    server.start()
    try:
        path = "/api/agent?agent=" + lead_id
        assert request(httpd, path, authenticated=False)[0] == 403
        assert request(httpd, path, Host="foreign.example")[0] == 403
        assert request(httpd, path, **{"Sec-Fetch-Site": "cross-site"})[0] == 403
        for target in ("/api/agent", "/api/agent?agent=", "/api/agent?agent=a&agent=b"):
            assert request(httpd, target) == (400, {"error": "Bad Request"})
        for absent in ("../../PRIVATE_PATH", prefix + "duplicate", lead_id.upper()):
            assert detail(httpd, absent) == (404, {"error": "Not Found"})
        assert not any(event.is_set() for event in started.values())
        print("  pass  detail inherits HTTP guards and looks up only one exact, indexed ID")

        cold = (503, {"error": "Service Unavailable"})
        start = monotonic()
        assert detail(httpd, lead_id) == cold
        assert detail(httpd, first_id) == cold
        assert started[lead_id].wait(2) and started[first_id].wait(2)
        assert detail(httpd, lead_id) == cold
        assert detail(httpd, second_id) == cold
        assert monotonic() - start < 3, "an HTTP handler waited for a detail worker"
        assert not started[second_id].is_set()
        assert request(httpd, "/api/snapshot") == (200, {"projects": []})

        gates[lead_id].set()

        def lead_answer():
            status, answer = detail(httpd, lead_id)
            return answer if status == 200 else None

        answer = wait_for(lead_answer, "the first agent's answer was never published")
        assert answer["agent"] == lead_id and answer["doing"] == waiting
        assert answer["steps"] == history[:5] and answer["produced"] == produced
        assert answer["sent"] == sent and answer["received"] is None
        assert request(httpd, path, method="HEAD") == (200, None)

        assert detail(httpd, second_id) == cold and started[second_id].wait(2)
        assert DETAIL_TTL == 2
        sleep(DETAIL_TTL + 0.05)
        assert detail(httpd, lead_id) == (200, answer)
        print("  pass  two workers run at once and a busy route returns stale data or 503 immediately")

        original = feed.index
        feed.index = {agent_id: record for agent_id, record in original.items() if agent_id != lead_id}
        wait_for(lambda: lead_id not in httpd.agent_details.answers, "refresh did not prune the removed agent")
        assert detail(httpd, lead_id) == (404, {"error": "Not Found"})
        feed.index = original
        assert detail(httpd, lead_id) == cold
        gates[first_id].set()
        gates[second_id].set()
        wait_for(lambda: not httpd.agent_details.working, "fixture workers did not finish")

        status, first = detail(httpd, first_id)
        assert status == 200 and first["doing"] == history[0] and first["steps"] == history[1:]
        assert detail(httpd, error_id) == cold and started[error_id].wait(2)
        wait_for(lambda: error_id not in httpd.agent_details.working, "failed worker held its slot")
        assert detail(httpd, error_id) == cold
        print("  pass  removed agents lose cached answers and failed work yields only a fixed error")
    finally:
        for gate in gates.values():
            gate.set()
        httpd.shutdown()
        server.join()

clock = [100]
cache = AgentDetails(feed)
with patch.dict(sys.modules, {"steps": steps}), patch("server.monotonic", lambda: clock[0]):
    assert DETAIL_MAX_AGE == 30
    assert cache.request(lead_id) == (503, None)
    wait_for(lambda: not cache.working, "initial detail computation did not finish")
    status, good = cache.request(lead_id)
    assert status == 200 and good is not None

    def broken_history(_):
        raise RuntimeError("PRIVATE_TRANSCRIPT")

    steps.history = broken_history
    for clock[0] in (103, 112, 129):
        assert cache.request(lead_id) == (200, good)
        wait_for(lambda: not cache.working, "failed computation did not finish")
    clock[0] = 131
    assert cache.request(lead_id) == (503, None)
    wait_for(lambda: not cache.working, "expired computation did not finish")
    assert cache.answers[lead_id][2] is None
    assert cache.request(lead_id) == (503, None)
    print("  pass  repeated failures never renew a detail answer past thirty seconds")
PY

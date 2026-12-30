#!/bin/bash
# Read the Coming list from a throwaway Map runtime through its real handler.
set -eu

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
python3 -B - "$REPO/config/wolfmux/map" <<'PY'
import http.client
import json
import os
from pathlib import Path
import sys
import tempfile
from threading import Thread

sys.path.insert(0, sys.argv[1])
from runtime import COMING_MAX_BYTES, MapRuntime
from server import KEY_HEADER, MapServer


with tempfile.TemporaryDirectory(prefix="wolfmux-coming-test-") as temporary:
    root = Path(temporary)
    runtime = MapRuntime(root / "data")
    source = runtime.directory / "coming.json"
    with MapServer(0, None, {}) as server:
        server.register(runtime)
        thread = Thread(target=server.serve_forever)
        thread.start()

        def get(key=None, path="/api/coming", **headers):
            if key is not None:
                headers[KEY_HEADER] = key
            connection = http.client.HTTPConnection("127.0.0.1", server.server_port, timeout=3)
            try:
                connection.request("GET", path, headers=headers)
                response = connection.getresponse()
                assert response.getheader("Cache-Control") == "no-store"
                return response.status, json.load(response)
            finally:
                connection.close()

        try:
            denied = (403, {"error": "Forbidden"})
            assert get() == denied
            assert get(server.key, Host="example.invalid") == denied
            assert get(server.key, Origin="http://127.0.0.1:1") == denied
            assert get(server.key, **{"Sec-Fetch-Site": "cross-site"}) == denied
            assert get(server.key) == (200, {"updated": None, "items": []})

            entry = {"title": "<b>Fixture title</b>", "state": "building", "target": "18:00"}
            data = {"updated": "2026-12-29T17:30:00Z", "items": [entry]}
            source.write_text(json.dumps(data))
            origin = f"http://127.0.0.1:{server.server_port}"
            assert get(server.key, Origin=origin) == (200, data)
            job = {**entry, "state": "ready", "note": "Updated without restarting"}
            data["items"] = [job]
            source.write_text(json.dumps(data))
            assert get(server.key, "/api/coming?file=not-coming.json") == (200, data)
            print("  pass  Coming uses existing guards and rereads the fixed file as plain JSON")

            unavailable = (503, {"error": "Service Unavailable"})
            invalid = (
                {**data, "updated": "not a timestamp"},
                {**data, "items": [entry] * 21},
                {**data, "items": [{**entry, "state": "unknown"}]},
                {**data, "items": [{**entry, "title": "x" * 121}]},
                {**data, "items": [{**entry, "target": "x" * 41}]},
                {**data, "items": [{**entry, "note": "x" * 121}]},
                {**data, "items": [{**entry, "note": {"private": True}}]},
            )
            for bad in invalid:
                source.write_text(json.dumps(bad))
                assert get(server.key) == unavailable
            for raw in ("not JSON with a fixture secret", "x" * (COMING_MAX_BYTES + 1)):
                source.write_text(raw)
                assert get(server.key) == unavailable

            source.unlink()
            external = root / "external.json"
            external.write_text(json.dumps(data))
            source.symlink_to(external)
            assert get(server.key) == unavailable
            assert json.loads(external.read_text()) == data
            source.unlink()
            os.mkfifo(source)
            assert get(server.key) == unavailable
            print("  pass  invalid, oversized, symlink and FIFO inputs disclose only the fixed error")
        finally:
            server.shutdown()
            thread.join()
PY

#!/bin/bash
# The real rules handler, policy resolver and SQLite reader on a loopback
# listener. All policy files, protocol text and store rows are fixtures.
set -eu

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
python3 -B - "$REPO" <<'PY'
import http.client
import json
import os
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile
from threading import Thread
from unittest.mock import patch
from urllib.parse import unquote, urlsplit

repo = Path(sys.argv[1])
config = repo / "config/wolfmux"
sys.path.insert(0, str(config / "map"))
import rules
from server import KEY_HEADER, MapServer


def request(server, key=None, **headers):
    if key is not None:
        headers[KEY_HEADER] = key
    connection = http.client.HTTPConnection("127.0.0.1", server.server_port, timeout=60)
    try:
        connection.request("GET", "/api/rules", headers=headers)
        response = connection.getresponse()
        assert response.getheader("Cache-Control") == "no-store"
        assert response.getheader("Content-Type").startswith("application/json")
        return response.status, json.load(response)
    finally:
        connection.close()


with tempfile.TemporaryDirectory(prefix="wolfmux-rules-test-") as temporary:
    root = Path(temporary).resolve()
    home = root / "home"
    home.mkdir()
    data = root / "data"
    project = data / "state/harbor-test"
    named = project / "teams/crew"
    named.mkdir(parents=True)
    private = root / "fixture-private"
    private.mkdir()
    marker = "FIXTURE_PRIVATE_MARKER"
    (private / "card.md").write_text(marker)
    (project / "meta.json").write_text(json.dumps({
        "policy_worker_permissions": "invalid",
        "policy_task_contract": "warn",
        "policy_clocks": "on",
        "memory_lead_dir": str(private),
        "memory_lead_started_with": str(private / "card.md"),
    }))
    (named / "meta.json").write_text(json.dumps({
        "policy_worker_permissions": "lead", "policy_lead_wake": "on",
    }))
    (project / "policy.json").write_text(json.dumps({"policy_lead_model": "fable"}))
    (project / "store").write_text("native\n")
    protocol = root / "TEAM_PROTOCOL.md"
    protocol.write_text(
        "# Fixture protocol\n\nRoot text.\n\n"
        "## One manager\n\nOne lead.\n\n"
        "```bash\n# This is a shell comment\n```\n"
        "<!-- cto-only -->\n## Restricted fixture\n" + marker + "\n<!-- /cto-only -->\n"
        "## Final rule\n\nStay in the lane.\n"
    )
    html = '<img src=x onerror="fixture()">'
    database = project / "store.db"
    with sqlite3.connect(database) as db:
        db.executescript("""
            CREATE TABLE meta(schema_version INTEGER NOT NULL);
            INSERT INTO meta VALUES(3);
            CREATE TABLE memory(key TEXT PRIMARY KEY, text TEXT NOT NULL, author TEXT NOT NULL, updated_at TEXT);
        """)
        db.executemany("INSERT INTO memory VALUES (?, ?, ?, ?)", [
            ("fixture-note", html, "default.lead", "2026-12-29T10:00:00Z"),
            ("oversize", "x" * (rules.MAX_TEXT + 1), "", None),
        ])
    store_before = database.read_bytes()
    store_mtime = database.stat().st_mtime_ns

    # The API must not even open or enumerate the private directory.
    private_accesses = []

    def audit(event, args):
        if event in ("open", "os.listdir", "os.scandir", "os.chdir", "sqlite3.connect") and isinstance(
            args[0], (str, bytes),
        ):
            path = os.fsdecode(args[0])
            if path.startswith("file:"):
                path = unquote(urlsplit(path).path)
            if path == str(private) or path.startswith(str(private) + os.sep):
                private_accesses.append(event)
                raise AssertionError("the rules reader attempted to access private memory")

    sys.addaudithook(audit)
    env = {
        "HOME": str(home),
        "PATH": os.pathsep.join((os.environ["PATH"], "/opt/homebrew/bin", "/usr/local/bin")),
        "WOLFMUX_HOME": str(config),
        "WOLFMUX_DATA": str(data),
        "WOLFMUX_TMUX_SOCKET": f"wolfmux-rules-test-{os.getpid()}",
        "WOLFMUX_WORKER_SPAWN": "on",
    }
    reader = rules.Rules(data, str(repo / "bin/teamctl"), protocol)
    policies = reader._policies

    def fixture_policies(teams, timeout):
        # Exercise the real formatter without making a successful fixture depend on host load.
        return policies(teams, None)

    with patch.dict(os.environ, env, clear=True), \
            patch.object(rules, "POLICY_TOTAL_SECONDS", float("inf")), \
            patch.object(reader, "_policies", fixture_policies), MapServer(0, None, {}, reader) as server:
        worker = Thread(target=server.serve_forever)
        worker.start()
        try:
            assert request(server) == (403, {"error": "Forbidden"})
            assert request(server, "wrong") == (403, {"error": "Forbidden"})
            assert request(server, server.key, Host="example.invalid") == (403, {"error": "Forbidden"})
            assert request(server, server.key, **{"Sec-Fetch-Site": "cross-site"}) == (403, {"error": "Forbidden"})
            print("  pass  rules require the existing key, Host and fetch-site checks")

            status, body = request(server, server.key)
            assert status == 200, body
            declared = set(subprocess.check_output([
                "/bin/bash", "-c",
                '. "$1/breaker-policy.sh"; . "$1/policy.sh"; printf "%s\\n" "$POLICY_KEYS"',
                "rules", str(config / "lib"),
            ], text=True).split())
            settings_only = {"breaker-check", "breaker-token-limit", "breaker-agent-limits"}
            assert declared - set(rules.POLICIES) == settings_only
            assert set(rules.POLICIES) <= declared
            sections = {section["id"]: section["items"] for section in body["sections"]}
            assert list(sections) == ["protocol", "policies", "team-rules-memories"]
            assert [row["title"] for row in sections["protocol"]] == [
                "Fixture protocol", "One manager", "Final rule",
            ]
            assert "# This is a shell comment" in sections["protocol"][1]["body"]
            all_items = [row for entries in sections.values() for row in entries]
            assert all(set(row) == {"id", "title", "summary", "body", "source", "changed_at", "changed_by"}
                       for row in all_items)
            rows = {row["id"]: row for row in all_items}
            assert rows["policy/harbor-test/default/worker-permissions"]["summary"] == "ask"
            assert rows["policy/harbor-test/crew/worker-permissions"]["summary"] == "lead"
            assert rows["policy/harbor-test/default/worker-spawn"]["summary"] == "on"
            assert rows["policy/harbor-test/crew/lead-model"]["summary"] == "fable"
            assert "Only the human" in rows["policy/harbor-test/crew/lead-wake"]["body"]
            assert rows["policy/harbor-test/crew/lead-wake"]["changed_by"] is None
            assert rows["policy/harbor-test/crew/lead-wake"]["changed_at"] is None
            assert rows["written/harbor-test/crew/lead-wake"]["body"] == "on"
            start = rows["start/harbor-test/default"]
            assert start["source"] == "start text"
            assert "This team's policies" in start["body"] and "Authority: who decides" in start["body"]
            print("  pass  protocol headings, effective policies, written settings and start text use their sources")

            note = rows["memory/harbor-test/fixture-note"]
            assert note["body"] == html and note["changed_by"] == "default.lead"
            assert note["changed_at"] == "2026-12-29T10:00:00Z"
            oversize = rows["memory/harbor-test/oversize"]
            assert oversize["body"].endswith("[cut]") and oversize["changed_at"] is None
            rendered = json.dumps(body)
            assert marker not in rendered and str(private) not in rendered and not private_accesses
            print("  pass  shared memory is raw text with known attribution, and private memory is never opened")

            with patch.object(rules, "MAX_MEMORIES", 1):
                status, limited = request(server, server.key)
            assert status == 200
            assert limited["sections"][2]["items"][-1]["body"] == "[cut]"
            assert database.read_bytes() == store_before and database.stat().st_mtime_ns == store_mtime
            assert not (project / "events.jsonl").exists()

            ordering = root / "order-fixture"
            ordering.mkdir()
            (ordering / "000-invalid-file").touch()
            (ordering / "001-link").symlink_to(private, target_is_directory=True)
            for name in ("zulu", "bravo", "alpha", ".hidden"):
                (ordering / name).mkdir()
            selected, cut, unreadable = rules.directories(ordering, 2, rules.PROJECT_NAME)
            assert [path.name for path in selected] == ["alpha", "bravo"]
            assert cut and not unreadable

            broken = data / "state/first-broken"
            broken.mkdir()
            (broken / "meta.json").write_text("malformed fixture metadata")
            (broken / "teams").symlink_to(private, target_is_directory=True)
            (broken / "store").symlink_to(private / "card.md")
            formatter_failure = data / "state/formatter-fixture"
            formatter_failure.mkdir()
            (formatter_failure / "meta.json").write_text("{}")
            original_policies = reader._policies

            def one_bad_formatter(teams, timeout):
                if teams[0][0] == formatter_failure.name:
                    raise subprocess.TimeoutExpired("fixture formatter", timeout)
                return original_policies(teams, timeout)

            with patch.object(reader, "_policies", one_bad_formatter):
                status, partial = request(server, server.key)
            assert status == 200
            partial_rows = {row["id"]: row for section in partial["sections"] for row in section["items"]}
            assert {
                "metadata-unavailable/first-broken/default", "teams-unavailable/first-broken",
                "memory-unavailable/first-broken", "policies-unavailable/formatter-fixture",
                "policy/harbor-test/default/worker-spawn", "memory/harbor-test/fixture-note",
            } <= partial_rows.keys()
            assert "could not be read in time" in partial_rows["policies-unavailable/formatter-fixture"]["body"]
            assert not private_accesses
            print("  pass  caps sort eligible projects first and bad folders do not hide healthy projects")

            with patch.object(rules, "MEMORY_SECONDS", 0), patch.object(rules, "MEMORY_PROGRESS_OPS", 1):
                status, interrupted = request(server, server.key)
            assert status == 200
            assert any(row["id"] == "memory-unavailable/harbor-test"
                       for row in interrupted["sections"][2]["items"])
            assert request(server, server.key)[0] == 200
            assert database.read_bytes() == store_before
            print("  pass  SQLite interruption is scoped to shared memories and a fresh read still works")

            (project / "store").write_text("beads\n")
            status, beads = request(server, server.key)
            assert status == 200
            assert not any(row["id"].startswith("memory/") for row in beads["sections"][2]["items"])
            protocol.unlink()
            assert request(server, server.key) == (503, {"error": "Service Unavailable"})
            print("  pass  bounded output is marked, missing sources get a fixed error, and storage is untouched")
        finally:
            server.shutdown()
            worker.join()
PY

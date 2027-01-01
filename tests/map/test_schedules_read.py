"""Tests the Schedules page endpoint without loading a schedule writer."""

from concurrent.futures import ThreadPoolExecutor
from contextlib import closing
from http.client import HTTPConnection
import json
from pathlib import Path
import sqlite3
import sys
from tempfile import TemporaryDirectory
from types import SimpleNamespace
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "config/wolfmux/map"))
from schedules_read import read_schedules
from server import KEY_HEADER, MapServer


class ReadSchedules(unittest.TestCase):
    def setUp(self):
        temp = TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.directory = Path(temp.name)

    def test_absent_store_is_empty_and_read_only(self):
        self.assertEqual(read_schedules(self.directory, 1), {"at": 1, "schedules": []})
        self.assertEqual(list(self.directory.iterdir()), [])

    def test_map_endpoint_reads_only_public_schedule_fields(self):
        path = self.directory / "schedules.db"
        path.touch(mode=0o600)
        with closing(sqlite3.connect(path)) as db:
            db.executescript("""
                CREATE TABLE schedule (
                    id, project, team, role, action, title, time, zone, days, catch_up,
                    expires_at, paused, next_at, last_at, last_result, last_reason, body, proof
                );
                INSERT INTO schedule VALUES (
                    'sample', 'example', 'ops', 'lead', 'message', '<b>Morning</b>',
                    '09:00', 'Asia/Karachi', '01234', 0,
                    4102444800, 0, 4102440000, NULL, NULL, NULL, 'Private body', 'Private proof'
                );
            """)
        with MapServer(0, SimpleNamespace(), {}) as server:
            server.runtime = SimpleNamespace(shared=self.directory)
            headers = {KEY_HEADER: server.key}

            def request(method, headers):
                with ThreadPoolExecutor(1) as pool:
                    pending = pool.submit(server.handle_request)
                    connection = HTTPConnection("127.0.0.1", server.server_port, timeout=3)
                    try:
                        connection.request(method, "/api/schedules", headers=headers)
                        response = connection.getresponse()
                        return response.status, json.loads(response.read())
                    finally:
                        connection.close()
                        pending.result()

            self.assertEqual(request("GET", {})[0], 403)
            self.assertEqual(request("GET", {**headers, "Origin": "http://other.test"})[0], 403)
            status, payload = request("GET", headers)
            self.assertEqual(status, 200)
            item, = payload["schedules"]
            self.assertEqual(item["id"], "sample")
            self.assertEqual(item["title"], "<b>Morning</b>")
            self.assertEqual(item["days"], [0, 1, 2, 3, 4])
            self.assertEqual(item["next_at"], 4102440000)
            self.assertNotIn("body", item)
            self.assertNotIn("proof", item)
            self.assertEqual(request("POST", headers)[0], 405)
        self.assertEqual(read_schedules(self.directory, 4102444800)["schedules"][0]["next_at"], None)


if __name__ == "__main__":
    unittest.main()

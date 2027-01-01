"""GET /api/hire?project=&team= : what "Add agent" shows about one team. Reads only.

The act (starting an agent) is not here: it goes from the page to the Mac app,
which has it signed (docs/design/map-act.md).
"""

import json
import os
import re
import signal
import subprocess
from pathlib import Path
from urllib.parse import parse_qs

import hire_templates
from send import FIXED_PATH, project_root

_KEPT = ("HOME", "LANG", "TMPDIR", "USER", "TMUX_TMPDIR", "WOLFMUX_TMUX_SOCKET")
_TEAM = re.compile(r"[a-z0-9](?:[a-z0-9-]{0,48}[a-z0-9])?")
# Routing looks at local sign-ins, a few seconds each at worst.
READ_SECONDS = 20


def _answer(status, body):
    return status, json.dumps(body).encode("utf-8")


def _groups_below(pid):
    """The process groups of pid and everything under it, as they are now."""
    listing = subprocess.run(["/bin/ps", "-axo", "pid=,ppid=,pgid="], capture_output=True,
                             text=True, timeout=5).stdout
    rows = [tuple(map(int, line.split())) for line in listing.splitlines() if line.strip()]
    family, groups = {pid}, {pid}
    grew = True
    while grew:
        grew = False
        for child, parent, group in rows:
            if parent in family and child not in family:
                family.add(child)
                groups.add(group)
                grew = True
    return groups - {os.getpgrp()}


def _stop(process):
    """End the whole tree: routing's sign-in probes sit in process groups of their own."""
    try:
        groups = _groups_below(process.pid)
    except (OSError, ValueError, subprocess.SubprocessError):
        groups = {process.pid}
    for group in groups:
        try:
            os.killpg(group, signal.SIGKILL)
        except (ProcessLookupError, PermissionError):
            pass
    process.wait()


def _run(command, **options):
    process = subprocess.Popen(command, stdout=subprocess.PIPE, start_new_session=True, **options)
    try:
        output, _ = process.communicate(timeout=READ_SECONDS)
    except BaseException:
        _stop(process)
        process.stdout.close()
        raise
    if process.returncode:
        raise subprocess.CalledProcessError(process.returncode, command)
    return output


class MapHire:
    def __init__(self, feed):
        self._feed = feed

    def _root(self, project, team):
        # A team need not have an agent on record: look at the project's folder.
        store = self._feed.project_stores().get(project)
        if store is None:
            return None
        folder = store.parent
        if team != "default" and not (folder / "teams" / team).is_dir():
            return None
        return project_root(folder, team)

    def response(self, query):
        values = parse_qs(query, keep_blank_values=True)
        project, team = values.get("project", []), values.get("team", [])
        if len(project) != 1 or len(team) != 1 or not _TEAM.fullmatch(team[0]):
            return _answer(400, {"why": "request"})
        root = self._root(project[0], team[0])
        if root is None:
            return _answer(404, {"why": "team"})
        environment = {
            **{name: os.environ[name] for name in _KEPT if name in os.environ},
            "PATH": os.environ.get("PATH") or FIXED_PATH,
            "WOLFMUX_HOME": str(Path(__file__).resolve().parents[1]),
            "WOLFMUX_DATA": str(self._feed.data_dir),
            "WOLFMUX_ROOT": str(root),
        }
        try:
            body = json.loads(_run(
                [os.path.abspath(self._feed.teamctl), "--team", team[0], "_map-hire-read"],
                cwd=root, env=environment, stdin=subprocess.DEVNULL, stderr=subprocess.DEVNULL))
            if not isinstance(body, dict):
                raise ValueError("shape")
        except (OSError, ValueError, subprocess.SubprocessError, RecursionError):
            return _answer(502, {"why": "not-known"})
        body["templates"] = hire_templates.load(Path(self._feed.data_dir) / "map" / "hire-templates")
        return _answer(200, body)

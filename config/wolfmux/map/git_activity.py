"""Bounded, local branch activity for the Map. No remote calls or reflog text in the response."""

from datetime import datetime, timezone
from heapq import nlargest
import os
import re
import stat
import subprocess
from threading import Lock, Thread
from time import monotonic, time

from steps import GIT_PATH, _GitFailed, _git

_REFRESH_SECONDS = 3
_BATCH = 20
_REPO_SECONDS = 0.6
_HISTORY_SECONDS = 15 * 60
_LIMIT = 80
_REFLOG_LIMIT = 48
_BRANCH = re.compile(r"[A-Za-z0-9_][A-Za-z0-9_.\-/]{0,239}")
_HASH = re.compile(rb"[0-9a-f]{40}(?:[0-9a-f]{24})?")
_SECONDS = re.compile(rb"@\{([0-9]{1,11})\}$")
_COMMIT = re.compile(rb"^(?:commit(?::| \([a-z-]+\):)|cherry-pick:|revert:|merge .+: Merge made by )")
_GIT_ENV = {"GIT_CONFIG_GLOBAL": os.devnull, "GIT_CONFIG_NOSYSTEM": "1", "LC_ALL": "C"}
_GIT_ERRORS = (_GitFailed, OSError, subprocess.SubprocessError)


def _safe_git(tree, deadline, *args):
    try:
        return _git(tree, deadline, "-c", "color.ui=never", *args, env=_GIT_ENV)
    except subprocess.TimeoutExpired:
        raise
    except _GIT_ERRORS:
        return b""


def _reflog(tree, deadline, ref, matches, since, until):
    rows = _safe_git(tree, deadline, "reflog", "show", f"-n{_REFLOG_LIMIT}",
                     "--no-show-signature", "--no-notes", "--date=unix",
                     "--format=%H%x00%gD%x00%gs", ref, "--")
    for line in rows.splitlines():
        fields = line.split(b"\0", 2)
        if len(fields) != 3:
            continue
        commit, selector, action = fields
        stamp = _SECONDS.search(selector)
        if stamp and _HASH.fullmatch(commit) and matches(action):
            at = int(stamp[1])
            if since <= at <= until:
                yield commit.decode("ascii"), at


def branch_events(tree, branch, since, until, *, budget=_REPO_SECONDS):
    """Read commits on a recorded branch and pushes observed on matching tracking refs."""
    if (GIT_PATH is None or not isinstance(tree, str) or not os.path.isabs(tree)
            or not isinstance(branch, str) or not _BRANCH.fullmatch(branch)
            or any(part in ("", ".", "..") or part.startswith(".") or part.endswith(".lock")
                   for part in branch.split("/"))):
        return []
    try:
        if not stat.S_ISDIR(os.lstat(tree).st_mode):
            return []
    except OSError:
        return []
    deadline = monotonic() + budget
    commits = [("git_commit", commit, at) for commit, at in _reflog(
        tree, deadline, "refs/heads/" + branch, _COMMIT.match, since, until)]
    remote_refs = _safe_git(
        tree, deadline, "for-each-ref", "--format=%(refname)",
        "refs/remotes/*/" + branch,
    )
    pushes = []
    ref_pattern = re.compile(rb"refs/remotes/[A-Za-z0-9_.-]+/" + re.escape(branch.encode("ascii")))
    for ref in remote_refs.splitlines():
        if ref_pattern.fullmatch(ref):
            pushes.extend(("git_push", commit, at) for commit, at in _reflog(
                tree, deadline, ref.decode("ascii"), lambda action: action == b"update by push", since, until))
    return list(dict.fromkeys([*commits, *pushes]))


def _event(agents, kind, commit, at):
    agent = agents[0]
    stamp = datetime.fromtimestamp(at, timezone.utc).isoformat().replace("+00:00", "Z")
    title = "Commit " + commit[:12] if kind == "git_commit" else "Push recorded by Git · " + commit[:12]
    return {
        "key": f"{agent}/{kind}/{at}/{commit}", "kind": kind, "at": stamp,
        "agent": agent, "team": agent.rsplit("/", 1)[0], "subject": title,
        **({"agents": agents} if len(agents) > 1 else {}),
    }


class GitActivity:
    """Scan a fair slice off the request thread, and only while snapshots are requested."""

    def __init__(self):
        self._lock = Lock()
        self._closed = False
        self._running = False
        self._next = float("-inf")
        self._offset = 0
        self._retry = []
        self._rows = {}

    def view(self, records, panes):
        candidates = {}
        for agent, record in sorted(records.items()):
            tree, branch = record.get("workdir"), record.get("_activity_branch")
            if isinstance(tree, str) and isinstance(branch, str) and not panes.get(agent, {}).get("private"):
                candidates.setdefault((tree, branch), []).append(agent)
        now = int(time())
        since = now - _HISTORY_SECONDS
        with self._lock:
            # Drop records immediately when a lane is removed, changes branch, or goes private.
            self._rows = {place: rows for place, rows in self._rows.items() if place in candidates}
            if candidates and not self._running and not self._closed and monotonic() >= self._next:
                order = sorted(candidates)
                priority = [place for place in self._retry if place in candidates]
                offset = self._offset % len(order)
                regular = []
                for index, place in enumerate(order[offset:] + order[:offset], start=1):
                    if len(priority) + len(regular) >= _BATCH:
                        break
                    if place not in priority:
                        regular.append(place)
                        self._offset = (offset + index) % len(order)
                self._running = True
                Thread(target=self._scan, args=(priority, regular, since, now), daemon=True).start()
            recent = ((at, candidates[place], kind, commit) for place, rows in self._rows.items()
                      for kind, commit, at in rows if since <= at <= now)
            return [_event(agents, kind, commit, at)
                    for at, agents, kind, commit in reversed(nlargest(_LIMIT, recent))]

    def _scan(self, priority, regular, since, now):
        retry = []
        try:
            for place in [*priority, *regular]:
                with self._lock:
                    if self._closed:
                        break
                try:
                    rows = branch_events(*place, since, now)
                except subprocess.TimeoutExpired:
                    # Give each timed-out regular read one priority retry before
                    # it returns to rotation, so a slow lane cannot starve others.
                    if place in regular:
                        retry.append(place)
                    continue
                with self._lock:
                    previous = self._rows.get(place, ())
                    known = {row for row in (*previous, *rows) if row[2] >= since}
                    self._rows[place] = nlargest(_LIMIT, known, key=lambda row: (row[2], row[0], row[1]))
        finally:
            with self._lock:
                self._retry = retry
                self._running = False
                self._next = monotonic() + _REFRESH_SECONDS

    def close(self):
        with self._lock:
            self._closed = True

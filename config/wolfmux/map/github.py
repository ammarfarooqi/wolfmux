"""Read the pull requests of the agents from GitHub, and only read. Off until the person turns it on.

gh does the asking, one call at a time, on a thread of its own. The login's token lives in memory
and in the environment of one call; gh's error output is thrown away, because it can repeat one.
"""

from __future__ import annotations

from collections import deque
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import pwd
import re
import select
import signal
import stat
import subprocess
import sys
from threading import Event, Lock, Thread
from time import monotonic, time
from unicodedata import category
from urllib.parse import urlsplit

from live import _fixed_tool

ROUND_SECONDS = 60
WANTED_SECONDS = 30
CALL_SECONDS = 20
WAITS = (60, 120, 240, 480, 900)
POINTS_KEPT = 500
MAX_PAUSE_SECONDS = 3600 + 60
MAX_REPOS = 20
PUSHED_SECONDS = 7 * 86400
OUTPUT_LIMIT = 4 * 1024 * 1024
LOG_LIMIT = 8 * 1024 * 1024
PUSH_LOG_LIMIT = 256 * 1024
MAX_PUSH_LOGS = 20_000
MAX_TIME_DIGITS = 12
TITLE_LIMIT = 200
EVENT_LIMIT = 500
SETTING, LOGINS_SETTING = "WOLFMUX_MAP_GITHUB", "WOLFMUX_MAP_GITHUB_LOGINS"
# The folders of lib/common.sh (WOLFMUX_FIXED_PATH): gh starts the Keychain tool by name.
TOOL_PATH = "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"

# The only text ever sent to GitHub. Owner and name go in as variables. GitHub counts the checks
# itself, so there is no limit on their number and no name of one in the answer.
QUERY = """
query($owner: String!, $name: String!) {
  rateLimit { remaining resetAt }
  repository(owner: $owner, name: $name) {
    open: pullRequests(first: 50, states: OPEN, orderBy: {field: UPDATED_AT, direction: DESC}) {
      totalCount
      nodes {
        number title isDraft headRefName headRefOid isCrossRepository reviewDecision mergeable createdAt
        reviewRequests { totalCount }
        latestOpinionatedReviews(first: 100, writersOnly: true) { nodes { state } }
        commits(last: 1) { nodes { commit { statusCheckRollup { contexts {
          totalCount
          checkRunCountsByState { state count }
          statusContextCountsByState { state count }
        } } } } }
      }
    }
    merged: pullRequests(first: 20, states: MERGED, orderBy: {field: UPDATED_AT, direction: DESC}) {
      nodes { number title isDraft headRefName headRefOid isCrossRepository createdAt mergedAt }
    }
  }
}
"""

_OWNER = re.compile(r"[A-Za-z0-9][A-Za-z0-9_-]{0,38}")
_NAME = re.compile(r"[A-Za-z0-9._-]{1,100}")
_TOKEN = re.compile(r"[A-Za-z0-9_.-]{10,1000}")
_OID = re.compile(r"[0-9a-f]{40}(?:[0-9a-f]{24})?")
_CREATED = re.compile(rb"commit\b|(?:cherry-pick|revert|am|merge|pull|rebase)\b"
                      rb"(?! finished)(?!.*\((?:start|finish|abort)\))(?!.*: [Ff]ast-forward$)")
_FAILED = {"FAILURE", "ERROR", "TIMED_OUT", "STARTUP_FAILURE"}
_QUIET = {"NEUTRAL", "SKIPPED", "STALE"}
_CONFLICT = {"CONFLICTING": "yes", "MERGEABLE": "no", "UNKNOWN": "unknown"}
_BLANK = {"checks": {"state": "none"}, "review": "none", "requests": 0, "conflict": "no",
          "quiet": False, "state": "open", "oid": None}


# --- settings and names ----------------------------------------------------------------------------

def config_file() -> Path:
    """The file that `teamctl config` writes (config_file in lib/config-cmd.sh)."""
    return Path(os.environ.get("WOLFMUX_HOME") or os.path.join(_home(), ".config/wolfmux")) / "config"


def _home() -> str:
    return os.environ.get("HOME") or pwd.getpwuid(os.getuid()).pw_dir


def read_settings(path) -> tuple[bool, dict]:
    """(on, {repository in small letters: login}), by the rules of lib/config-read.sh: first line wins.

    Never from the environment: it is a copy from when the Map started, and an agent can set one.
    """
    found = {}
    # The shell reader follows a link too: this file is the person's own, and may live elsewhere.
    for line in (_read_file(os.path.realpath(path), 1024 * 1024) or b"").decode("utf-8", "replace").split("\n"):
        key, equals, value = line.partition("=")
        key = "".join(key.split())
        if equals and not line.startswith("#") and key in (SETTING, LOGINS_SETTING):
            found.setdefault(key, value.strip())
    logins = {}
    for pair in filter(None, found.get(LOGINS_SETTING, "").split(",")):
        repo, _, login = pair.partition("=")
        if not _split_repo(repo) or not _OWNER.fullmatch(login) or repo.lower() in logins:
            # Half a list could read a repository with a login the person did not pick for it.
            return False, {}
        logins[repo.lower()] = login
    return found.get(SETTING) == "on", logins


def _split_repo(repo):
    owner, slash, name = repo.partition("/")
    if slash and _OWNER.fullmatch(owner) and _NAME.fullmatch(name) and name not in (".", ".."):
        return owner, name
    return None


def repo_of(url) -> str | None:
    """owner/name of a remote on github.com, or None. User and password in it are dropped here."""
    if not isinstance(url, str) or len(url) > 1000 or not url.isascii() or not url.isprintable():
        return None
    if "://" in url:
        try:
            parts = urlsplit(url)
            host, port = parts.hostname, parts.port
        except ValueError:
            return None
        if parts.scheme not in ("https", "http", "ssh", "git") or port or parts.query or parts.fragment:
            return None
        path = parts.path[1:]
    else:
        match = re.fullmatch(r"(?:[^@/:]+@)?([^@/:]+):/?(.+)", url)
        if not match:
            return None
        host, path = match.groups()
    path = path[:-1] if path.endswith("/") else path
    path = path[:-4] if path.endswith(".git") else path
    return path if (host or "").lower() == "github.com" and _split_repo(path) else None


def pull_url(repo: str, number: int) -> str:
    return f"https://github.com/{repo}/pull/{number}"


# --- the local history -----------------------------------------------------------------------------

def _read_file(path, limit) -> bytes | None:
    """The last `limit` bytes of a plain file, or None. A link, a pipe or a folder is no file here."""
    try:
        handle = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    except (OSError, ValueError):
        return None
    try:
        info = os.fstat(handle)
        if not stat.S_ISREG(info.st_mode):
            return None
        with os.fdopen(handle, "rb", closefd=False) as file:
            file.seek(max(0, info.st_size - limit))
            return file.read(limit)
    except OSError:
        return None
    finally:
        os.close(handle)


def _git_folders(workdir) -> tuple[Path, Path] | None:
    """(the worktree's own git folder, the clone's shared one)."""
    if not isinstance(workdir, str) or not os.path.isabs(workdir) or not os.path.isdir(workdir):
        return None  # A removed worktree: the repository around its old place is not the agent's.
    start = Path(workdir)
    for folder in (start, *start.parents):
        dot = folder / ".git"
        if os.path.isdir(dot):
            return dot, dot
        if os.path.lexists(dot):
            text = (_read_file(dot, 4096) or b"").decode("utf-8", "replace").strip()
            if not text.startswith("gitdir: "):
                return None
            own = folder / text[len("gitdir: "):]
            shared = (_read_file(own / "commondir", 4096) or b"").decode("utf-8", "replace").strip()
            return own, Path(os.path.normpath(own / shared)) if shared else own
    return None


def origin_url(shared: Path) -> str | None:
    """remote.origin.url as written in the clone's own config file. No git process: it could run things."""
    inside = False
    for raw in (_read_file(shared / "config", 1024 * 1024) or b"").decode("utf-8", "replace").splitlines():
        line = raw.strip()
        if line.startswith("["):
            inside = re.match(r'\[\s*remote\s+"origin"\s*\]', line, re.IGNORECASE) is not None
            line = line[line.find("]") + 1:].strip()
        key, equals, value = line.partition("=")
        if inside and equals and key.strip().lower() == "url":
            value = value.strip()
            if value.startswith('"'):
                return value[1:].partition('"')[0]
            return re.split(r"[#;]", value, maxsplit=1)[0].strip()
    return None


def _log_lines(data):
    """(commit, seconds, message) for each line of a git history file."""
    for line in data.split(b"\n"):
        head, _, message = line.partition(b"\t")
        words = head.split(b" ")
        try:
            oid, at = words[1].decode("ascii"), words[-2]
        except (IndexError, ValueError):
            continue
        if at.isdigit() and len(at) <= MAX_TIME_DIGITS:
            yield oid, int(at), message


class _Place:
    """One agent's worktree."""

    def __init__(self, agent, team, project, own, shared):
        self.agent, self.team, self.project, self.shared = agent, team, project, shared
        self.log = own / "logs" / "HEAD"
        try:
            self.active = os.stat(self.log).st_mtime
        except OSError:
            self.active = 0.0

    def had(self, wanted) -> dict:
        """{commit: (created here, newest time)} for the wanted commits that this worktree was on."""
        data = _read_file(self.log, LOG_LIMIT) or b""
        present = {oid for oid in wanted if oid.encode() in data}
        found = {}
        for oid, at, message in _log_lines(data) if present else ():
            if oid in present:
                found[oid] = max(found.get(oid, (False, 0)), (_CREATED.match(message) is not None, at))
        return found


def _pushed(shared: Path, branches) -> dict:
    """{branch: time of the newest push from this clone}. The names come from the folder, never from GitHub."""
    root = shared / "logs" / "refs" / "remotes" / "origin"
    found, seen = {}, 0
    for folder, _, names in os.walk(root):
        for name in names:
            seen += 1
            if seen > MAX_PUSH_LOGS:
                return found
            path = os.path.join(folder, name)
            branch = os.path.relpath(path, root)
            if branch in branches:
                times = [at for _, at, message in _log_lines(_read_file(path, PUSH_LOG_LIMIT) or b"")
                         if message == b"update by push"]
                if times:
                    found[branch] = max(times)
    return found


# --- GitHub's answer -------------------------------------------------------------------------------

def _iso(seconds) -> str:
    return datetime.fromtimestamp(seconds, timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def _seconds(text) -> float:
    return datetime.strptime(text, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc).timestamp()


def clean_title(text, number) -> str:
    """One line without control, format and direction characters."""
    shown = "".join(" " if category(mark) in ("Cc", "Zl", "Zp") else mark for mark in text
                    if category(mark) not in ("Cf", "Cs", "Co", "Cn"))
    return " ".join(shown.split())[:TITLE_LIMIT] or f"Pull request #{number}"


def _whole(value) -> int:
    """A count, or ValueError: anything else could reach the page as no valid JSON."""
    if type(value) is not int or value < 0:
        raise ValueError
    return value


def _no_constant(name):
    raise ValueError(name)  # json.loads takes NaN and Infinity, a browser does not.


def checks_of(rollup) -> dict:
    counts = {}
    total = 0
    if rollup is not None:
        contexts = rollup["contexts"]
        total = _whole(contexts["totalCount"])
        for row in (*(contexts["checkRunCountsByState"] or ()), *(contexts["statusContextCountsByState"] or ())):
            counts[row["state"]] = counts.get(row["state"], 0) + _whole(row["count"])

    def count(states):
        return sum(counts.get(state, 0) for state in states)

    failed, passed = count(_FAILED), count({"SUCCESS"})
    waiting, cancelled = count({"ACTION_REQUIRED"}), count({"CANCELLED"})
    # Every other word, and a check without one, is not finished: it must never read as passed.
    running = max(total, sum(counts.values())) - failed - passed - waiting - cancelled - count(_QUIET)
    state = next((name for name, number in (
        ("failed", failed), ("running", running), ("waiting", waiting),
        ("cancelled", cancelled), ("passed", passed)) if number > 0), "none")
    return {"state": state, "failed": failed, "running": running, "passed": passed}


def review_of(node) -> str:
    decision = node["reviewDecision"]
    if decision is None:
        states = {review["state"] for review in node["latestOpinionatedReviews"]["nodes"]}
        decision = next((state for state in ("CHANGES_REQUESTED", "APPROVED") if state in states), None)
    if decision == "CHANGES_REQUESTED":
        return "changes"
    if decision == "APPROVED":
        return "approved"
    return "requested" if node["reviewRequests"]["totalCount"] > 0 else "none"


def _fact(node, state) -> dict | None:
    number, title, oid, branch = node["number"], node["title"], node["headRefOid"], node["headRefName"]
    if type(number) is not int or not 0 < number < 2**31 or not isinstance(title, str) \
            or not isinstance(branch, str) or not isinstance(oid, str) or not _OID.fullmatch(oid):
        raise ValueError
    if node["isCrossRepository"] is not False:
        return None
    fact = {"number": number, "title": clean_title(title, number), "draft": node["isDraft"] is True,
            "branch": branch, "oid": oid, "state": state, "created": _seconds(node["createdAt"]),
            "merged": None, "checks": None, "review": None, "requests": 0, "conflict": None, "quiet": False}
    if state == "merged":
        return {**fact, "merged": _seconds(node["mergedAt"])}
    commits = node["commits"]["nodes"]
    return {**fact, "checks": checks_of(commits[0]["commit"]["statusCheckRollup"] if commits else None),
            "review": review_of(node), "requests": _whole(node["reviewRequests"]["totalCount"]),
            "conflict": _CONFLICT.get(node["mergeable"], "unknown")}


class _Unread(Exception):
    """GitHub gave no facts. `state` is what the page is told."""

    def __init__(self, state):
        super().__init__(state)
        self.state = state


def read_answer(code, output) -> tuple[dict, bool, dict]:
    """({number: fact}, capped, rate limit), or _Unread. An answer with any error in it is no answer:
    GitHub leaves out what a login may not see, and a missing check must not read as a good one."""
    try:
        answer = json.loads(output, parse_constant=_no_constant)
        errors = answer.get("errors") or []
        said = " ".join([str(answer.get("message", "")), *(str(row.get("message", "")) for row in errors)]).lower()
        kinds = {row.get("type") for row in errors}
        status = str(answer.get("status", ""))
        if "RATE_LIMITED" in kinds or "RATE_LIMIT" in kinds or "rate limit" in said:
            raise _Unread("limited")
        if status in ("401", "403", "404") or kinds & {"NOT_FOUND", "FORBIDDEN", "INSUFFICIENT_SCOPES"}:
            raise _Unread("no_access")
        if code or errors:
            raise _Unread("unreachable")
        repository = answer["data"]["repository"]
        if repository is None:
            raise _Unread("no_access")
        facts = {}
        for state in ("merged", "open"):
            for node in repository[state]["nodes"]:
                fact = _fact(node, state)
                if fact is not None:
                    facts[fact["number"]] = fact
        rate = answer["data"]["rateLimit"]
        limit = {"remaining": _whole(rate["remaining"]), "reset": _seconds(rate["resetAt"])}
        return facts, _whole(repository["open"]["totalCount"]) > len(repository["open"]["nodes"]), limit
    except (ValueError, TypeError, KeyError, AttributeError, IndexError, OverflowError, RecursionError):
        raise _Unread("unreachable") from None


# --- one repository --------------------------------------------------------------------------------

class _Repo:
    """What the Map knows of one repository. Only the round's thread changes it."""

    def __init__(self, name):
        self.name = name
        self.state = "not_known_yet"
        self.capped = False
        self.checked = None
        self.start = None  # Nothing from before the first good read makes an Activity line.
        self.fails = 0
        self.wait_until = float("-inf")
        self.facts = {}
        self.seen = set()
        self.told = set()  # (number, "opened" or "merged")
        self.places = []
        self.links = {}

    def failed(self, state, now):
        self.state = state
        self.wait_until = now + WAITS[min(self.fails, len(WAITS) - 1)]
        self.fails += 1

    def link(self, now):
        """Set `links`: {number: (agent, team, project)} for the pull requests that belong to someone here."""
        wanted = {fact["oid"] for fact in self.facts.values()}
        best = {}
        for place in self.places:
            for oid, (created, at) in place.had(wanted).items():
                rank = (created, at, place.agent)
                if oid not in best or rank > best[oid][0]:
                    best[oid] = (rank, place)
        links = {number: (best[fact["oid"]][1].agent, best[fact["oid"]][1].team, best[fact["oid"]][1].project)
                 for number, fact in self.facts.items() if fact["oid"] in best}
        rest = {fact["branch"] for number, fact in self.facts.items() if number not in links}
        pushes = {}
        clones = {place.shared: place.project for place in reversed(self.places)}
        for shared, project in clones.items() if rest else ():
            for branch, at in _pushed(shared, rest).items():
                pushes[branch] = max(pushes.get(branch, (0, "")), (at, project))
        for number, fact in self.facts.items():
            at, project = pushes.get(fact["branch"], (0, None))
            if number not in links and now - at <= PUSHED_SECONDS:
                links[number] = (None, None, project)
        self.links = links

    def take(self, facts, asked_at):
        """Store the new facts. Returns (fact, what, GitHub's time or None) for each change to tell."""
        first, changes, kept = self.start is None, [], {}
        if first:
            self.start = asked_at
        for number, fact in facts.items():
            old = self.facts.get(number)
            is_new = number not in self.seen and not first and fact["created"] > self.start
            before = _BLANK if is_new else old
            if fact["state"] == "open":
                if fact["conflict"] == "unknown":
                    same = before is not None and before["oid"] == fact["oid"]
                    if same and before["conflict"] in ("yes", "no"):
                        fact = {**fact, "conflict": before["conflict"]}
                    else:
                        # What was in conflict, or never known, tells nothing new when it is known again.
                        fact = {**fact, "quiet": before is None or before["quiet"] or before["conflict"] == "yes"}
                if before is not None and before["state"] == "open":
                    changes.extend((fact, what, None) for what in _changes(before, fact))
            kept[number] = fact
        self.facts = kept
        self.seen.update(kept)
        for number, fact in kept.items():
            for what, at in (("opened", fact["created"]), ("merged", fact["merged"])):
                if at is not None and at > self.start:
                    changes.append((fact, what, at))
        return changes


def _changes(old, new):
    moved = old["oid"] != new["oid"]
    state = new["checks"]["state"]
    if state in ("failed", "passed") and (moved or old["checks"]["state"] != state):
        yield f"checks_{state}"
    if new["requests"] > old["requests"]:
        yield "review_asked"
    if new["review"] == "changes" and old["review"] != "changes":
        yield "changes_requested"
    if new["conflict"] == "yes" and old["conflict"] != "yes" and not old["quiet"]:
        yield "conflict"


# --- the reader ------------------------------------------------------------------------------------

class GitHub:
    """`places` gives (agent id, team id, project, worktree path) of each recorded agent."""

    def __init__(self, places, config=None, gh=None, now=monotonic, wall=time, threaded=True):
        self._places, self._config, self._gh = places, config, gh
        self._now, self._wall, self._threaded = now, wall, threaded
        self.boot = int(time() * 1000)
        self._lock = Lock()
        self._wake = Event()
        self._thread = None
        self._process = None
        self._closed = False
        self._settings = (False, {})
        self._wanted_at = float("-inf")
        self._sequence = 0
        self._clear()

    def _clear(self):
        self._generation = object()  # A round of an earlier one may not write any more.
        self._repos = {}
        self._paused = {}
        self._next_round = float("-inf")
        self._state = "ok"
        self._rows, self._prs, self._trouble = [], [], []
        self._events = deque(maxlen=EVENT_LIMIT)

    def _follow_settings(self):
        """Read the settings file; what changed counts from here on. For a caller that holds the lock,
        so that an older reading never replaces a newer one."""
        settings = read_settings(self._config or config_file())
        if settings == self._settings:
            return
        if settings[0] and self._settings[0]:
            self._generation, self._next_round = object(), float("-inf")
            for repo in self._repos.values():
                repo.fails, repo.wait_until = 0, float("-inf")
        else:
            self._clear()
        self._stop_call()
        self._settings = settings

    # The page's side: never waits for gh.

    def view(self) -> dict:
        """What the snapshot shows. Asking for it is also what keeps the reading going."""
        with self._lock:
            self._follow_settings()
            if not self._settings[0] or self._closed:
                return {"github": {"on": False, "state": "off", "checked_at": None, "repos": []},
                        "prs": [], "trouble": []}
            self._wanted_at = self._now()
            if self._threaded and self._thread is None:
                self._thread = Thread(target=self._loop, daemon=True)
                self._thread.start()
            checked = max((row["checked_at"] for row in self._rows if row["checked_at"]), default=None)
            return {"github": {"on": True, "state": self._state, "checked_at": checked, "repos": self._rows},
                    "prs": self._prs, "trouble": self._trouble}

    def events(self, after=0) -> list:
        """[(sequence, event)] later than `after`; nothing while it is off."""
        with self._lock:
            self._follow_settings()
            return [entry for entry in self._events if entry[0] > after]

    @property
    def is_on(self) -> bool:
        with self._lock:
            self._follow_settings()
            return self._settings[0]

    @property
    def tip(self) -> int:
        return self._sequence

    def close(self, timeout=1.5):
        with self._lock:
            self._closed = True
            self._stop_call()
            thread = self._thread
        self._wake.set()
        if thread is not None:
            thread.join(timeout)

    # The thread's side.

    def _loop(self):
        while True:
            with self._lock:
                if not self._is_wanted():
                    self._thread = None
                    return
            try:
                self.step()
            except Exception as error:  # A thread that dies would leave old facts that look current.
                print(f"wolfmux map github: {type(error).__name__}", file=sys.stderr)
            self._wake.wait(1)

    def _is_wanted(self):
        return not self._closed and self._settings[0] and self._now() - self._wanted_at <= WANTED_SECONDS

    def step(self):
        """One round, if one is due."""
        with self._lock:
            self._follow_settings()
            if not self._is_wanted() or self._now() < self._next_round:
                return
            generation, logins = self._generation, self._settings[1]
        try:
            self._round(generation, logins)
        except Exception:
            self._not_current(generation)
            raise
        finally:
            with self._lock:
                if generation is self._generation:
                    self._next_round = self._now() + ROUND_SECONDS

    def _not_current(self, generation, whole=None):
        """No round came through: the last facts stay, but no repository may still say "ok"."""
        with self._lock:
            if generation is self._generation:
                self._state = whole or self._state
                self._rows = [{**row, "state": "unreachable"} if row["state"] == "ok" else row for row in self._rows]

    def _round(self, generation, logins):
        gh = self._gh or _fixed_tool("gh")
        if gh is None:
            return self._not_current(generation, "no_gh")
        asked, skipped, rows = self._found(generation)
        tokens = {}
        for repo in (*asked, *skipped):
            repo.link(self._wall())
        self._publish(generation, asked, skipped, rows, self._state)
        whole = "ok"
        for repo in asked:
            with self._lock:
                if generation is not self._generation or not self._is_wanted():
                    return
            login = logins.get(repo.name.lower())
            changes = []
            if self._now() < self._paused.get(login, float("-inf")):
                repo.state = "limited"
            elif self._now() >= repo.wait_until:
                if login not in tokens:
                    tokens[login] = self._token(generation, gh, login)
                if generation is not self._generation:
                    return  # Stopped by a change of the settings: that says nothing about the login.
                if tokens[login] == "" and login is None:
                    whole = "no_login"
                    repo.state = "no_access" if repo.checked else repo.state
                    continue
                changes = self._ask(generation, gh, repo, login, tokens[login])
                repo.link(self._wall())
            self._publish(generation, asked, skipped, rows, whole, repo, changes)
        self._publish(generation, asked, skipped, rows, whole)

    def _found(self, generation):
        """(repositories to ask, the ones over the limit, rows of projects without one)."""
        repos, projects, origins = {}, {}, {}
        for agent, team, project, workdir in self._places():
            folders = _git_folders(workdir)
            projects.setdefault(project, False)
            if folders is None:
                continue
            own, shared = folders
            if shared not in origins:
                origins[shared] = repo_of(origin_url(shared))
            if origins[shared] is None:
                continue
            projects[project] = True
            repos.setdefault(origins[shared].lower(), (origins[shared], []))[1].append(
                _Place(agent, team, project, own, shared))
        with self._lock:
            known = self._repos if generation is self._generation else {}
            found = []
            for key, (name, places) in repos.items():
                repo = known.get(key) or _Repo(name)
                repo.places = sorted(places, key=lambda place: (-place.active, place.agent))
                found.append((key, repo))
            found.sort(key=lambda entry: (-entry[1].places[0].active, entry[0]))
            if generation is self._generation:
                self._repos = dict(found)
        order = [repo for _, repo in found]
        rows = [{"repo": None, "project": project, "state": "no_github", "capped": False, "checked_at": None}
                for project, has_one in sorted(projects.items()) if not has_one]
        return order[:MAX_REPOS], order[MAX_REPOS:], rows

    def _ask(self, generation, gh, repo, login, token):
        """Read one repository. Returns its changes; a failure keeps the last facts and their age."""
        asked_at = self._wall()
        try:
            if not token:
                raise _Unread("unreachable" if token is None else "no_access")
            owner, name = _split_repo(repo.name)
            result = self._call(generation, [gh, "api", "graphql", "--hostname", "github.com", "-f", "query=" + QUERY,
                                 "-f", "owner=" + owner, "-f", "name=" + name], {"GH_TOKEN": token})
            if generation is not self._generation:
                return []  # Stopped by a change of the settings: that says nothing about GitHub.
            if result is None:
                raise _Unread("unreachable")
            facts, capped, limit = read_answer(*result)
        except _Unread as unread:
            repo.failed(unread.state, self._now())
            if unread.state == "limited":  # The limit is the login's, not the repository's.
                self._paused = {**self._paused, login: repo.wait_until}
            return []
        repo.state, repo.fails, repo.wait_until = "ok", 0, float("-inf")
        repo.capped, repo.checked = capped, _iso(self._wall())
        if limit["remaining"] < POINTS_KEPT:
            pause = min(max(limit["reset"] - self._wall(), ROUND_SECONDS), MAX_PAUSE_SECONDS)
            self._paused = {**self._paused, login: self._now() + pause}
        return repo.take(facts, asked_at)

    def _token(self, generation, gh, login):
        """The login's token, "" when gh has none, None when gh did not answer."""
        result = self._call(generation, [gh, "auth", "token", "--hostname", "github.com",
                             *(("--user", login) if login else ())], {})
        if result is None:
            return None
        token = result[1].decode("ascii", "replace").strip()
        return token if result[0] == 0 and _TOKEN.fullmatch(token) else ""

    def _call(self, generation, command, more):
        """(exit code, output) of one gh call, or None: too slow, too long, or not started."""
        environment = {"HOME": _home(), "PATH": TOOL_PATH, "GH_PROMPT_DISABLED": "1", "NO_COLOR": "1",
                       "GH_NO_UPDATE_NOTIFIER": "1", "GH_NO_EXTENSION_UPDATE_NOTIFIER": "1", **more}
        end = monotonic() + CALL_SECONDS
        with self._lock:
            self._follow_settings()
            if self._closed or generation is not self._generation:
                return None
        try:  # Without the lock: macOS can take long to start a program, and the snapshot must not wait.
            process = subprocess.Popen(
                command, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                env=environment, cwd="/", start_new_session=True)
        except OSError:
            return None
        with self._lock:
            self._process = process
            if self._closed or generation is not self._generation:
                self._stop_call()
        try:
            parts, size = [], 0
            while size <= OUTPUT_LIMIT:
                if not select.select([process.stdout], [], [], max(0.0, end - monotonic()))[0]:
                    return None
                part = os.read(process.stdout.fileno(), 65536)
                if not part:
                    return process.wait(timeout=max(0.0, end - monotonic())), b"".join(parts)
                parts.append(part)
                size += len(part)
            return None
        except subprocess.TimeoutExpired:
            return None
        finally:
            with self._lock:
                self._stop_call()
                self._process = None
            process.wait()
            process.stdout.close()

    def _stop_call(self):
        # An unreaped leader keeps its process ID from being used by another group.
        if self._process is not None and self._process.returncode is None:
            try:
                os.killpg(self._process.pid, signal.SIGKILL)
            except (ProcessLookupError, PermissionError):
                pass

    def _publish(self, generation, asked, skipped, rows, state, changed=None, changes=()):
        """Make the page's lists new. Nothing that was handed out before is changed."""
        now = self._wall()
        shown_rows, prs = [], []
        for repo in (*asked, *skipped):
            shown_rows.extend({
                "repo": repo.name, "project": project, "capped": repo.capped, "checked_at": repo.checked,
                "state": "not_checked" if repo in skipped else repo.state,
            } for project in dict.fromkeys(place.project for place in repo.places))
            prs.extend(_shown(repo, fact, *repo.links[number])
                       for number, fact in sorted(repo.facts.items(), reverse=True) if number in repo.links)
        with self._lock:
            if generation is not self._generation:
                return
            self._state, self._rows, self._prs = state, [*shown_rows, *rows], prs
            self._trouble = [item for item in map(_alert, prs) if item is not None]
            for fact, what, at in sorted(changes, key=lambda change: change[2] or now):
                number = fact["number"]
                if number not in changed.links or (at is not None and (number, what) in changed.told):
                    continue
                if at is not None:
                    changed.told.add((number, what))
                self._sequence += 1
                self._events.append((self._sequence, _line(
                    _shown(changed, fact, *changed.links[number]), what, _iso(now if at is None else at),
                    at is None)))


def _shown(repo, fact, agent, team, project):
    return {"repo": repo.name, "number": fact["number"], "url": pull_url(repo.name, fact["number"]),
            "title": fact["title"], "draft": fact["draft"], "state": fact["state"], "checks": fact["checks"],
            "review": fact["review"], "review_requests": fact["requests"], "conflict": fact["conflict"],
            "agent": agent, "team": team, "project": project, "checked_at": repo.checked}


def _alert(pr):
    if pr["state"] != "open":
        return None
    reasons = [name for name, is_so in (("checks", pr["checks"]["state"] == "failed"),
                                        ("changes", pr["review"] == "changes"),
                                        ("conflict", pr["conflict"] == "yes")) if is_so]
    return {"kind": "github_pr", "text": pr["title"], "agent": pr["agent"], "team": pr["team"],
            "since": None, "count": None, "key": f'github/{pr["repo"]}#{pr["number"]}',
            "project": pr["project"], "repo": pr["repo"], "number": pr["number"], "url": pr["url"],
            "draft": pr["draft"], "reasons": reasons} if reasons else None


def _line(pr, what, at, seen):
    change = f"{what}/{at}" if seen else what
    return {"key": f'{pr["project"]}/github/{pr["repo"]}#{pr["number"]}/{change}', "at": at,
            "kind": "github_pr", "from": pr["agent"], "to": None, "ref": f'#{pr["number"]}', "task": None,
            "subject": pr["title"], "title": pr["title"], "what": what, "project": pr["project"],
            "repo": pr["repo"], "number": pr["number"], "url": pr["url"], "seen": seen}

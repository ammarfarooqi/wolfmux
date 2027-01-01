"""Read the pull requests of the agents from GitHub, and only read. On until the person turns it off.

gh does the asking, one call at a time, on a thread of its own. The login's token lives in memory
and in the environment of one call; gh's error output is thrown away, because it can repeat one.
Which signed-in account can read a repository is found by asking, and kept in memory only.
"""

from __future__ import annotations

from collections import deque
import os
from pathlib import Path
import pwd
import re
import secrets
import select
import signal
import stat
import subprocess
import sys
from threading import Event, Lock, Thread
from time import monotonic, time
from typing import NamedTuple
from urllib.parse import urlsplit

from github_answer import _Unread, _iso, read_answer
from live import _fixed_tool

ROUND_SECONDS = 60
EXPIRED_RECHECK_SECONDS = 15 * 60
WANTED_SECONDS = 30
CALL_SECONDS = 20
WAITS = (60, 120, 240, 480, 900)
POINTS_KEPT = 500
MAX_PAUSE_SECONDS = 3600 + 60
MAX_REPOS = 20
MAX_LOGINS = 10
PUSHED_SECONDS = 7 * 86400
OUTPUT_LIMIT = 4 * 1024 * 1024
LOG_LIMIT = 8 * 1024 * 1024
PUSH_LOG_LIMIT = 256 * 1024
CONFIG_LIMIT = 1024 * 1024
MAX_PUSH_LOGS = 20_000
MAX_TIME_DIGITS = 12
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
_HOSTS_LINE = re.compile(r"( *)[\"']?([A-Za-z0-9_.-]+)[\"']?:(?: +(?:\"\"|''|\{\}|[\"']?([A-Za-z0-9_-]+)[\"']?))? *")
_NAME = re.compile(r"[A-Za-z0-9._-]{1,100}")
_TOKEN = re.compile(r"[A-Za-z0-9_.-]{10,1000}")
_CREATED = re.compile(rb"commit\b|(?:cherry-pick|revert|am|merge|pull|rebase)\b"
                      rb"(?! finished)(?!.*\((?:start|finish|abort)\))(?!.*: [Ff]ast-forward$)")
_BLANK = {"checks": {"state": "none"}, "review": "none", "requests": 0, "conflict": "no",
          "quiet": False, "state": "open", "oid": None}


# --- settings and names ----------------------------------------------------------------------------

def config_file() -> Path:
    """The file that `teamctl config` writes (config_file in lib/config-cmd.sh)."""
    return Path(os.environ.get("WOLFMUX_HOME") or os.path.join(_home(), ".config/wolfmux")) / "config"


def _home() -> str:
    return os.environ.get("HOME") or pwd.getpwuid(os.getuid()).pw_dir


class Settings(NamedTuple):
    on: bool
    logins: dict  # {repository in small letters: login}
    bad: bool = False  # Off, because the file says something that cannot be followed.


def _is_missing(path) -> bool:
    """Surely no such file. A folder that cannot be entered says nothing about what is in it."""
    try:
        os.lstat(path)
    except FileNotFoundError:
        return True
    except (OSError, ValueError):
        return False
    return False


def read_settings(path) -> Settings:
    """The two settings, by the rules of lib/config-read.sh: first line wins.

    Never from the environment: it is a copy from when the Map started, and an agent can set one.
    """
    found = {}
    # The shell reader follows a link too: this file is the person's own, and may live elsewhere.
    data = _read_file(os.path.realpath(path), CONFIG_LIMIT + 1)
    if data is None and _is_missing(path):
        data = b""
    if data is None or len(data) > CONFIG_LIMIT:
        return Settings(False, {}, True)  # It may say "off": what cannot be read whole is not the default.
    for line in data.decode("utf-8", "replace").split("\n"):
        key, equals, value = line.partition("=")
        key = "".join(key.split())
        if equals and not line.startswith("#") and key in (SETTING, LOGINS_SETTING):
            found.setdefault(key, value.strip())
    switch = found.get(SETTING) or "on"
    if switch != "on":
        return Settings(False, {}, switch != "off")
    logins = {}
    for pair in filter(None, found.get(LOGINS_SETTING, "").split(",")):
        repo, _, login = pair.partition("=")
        if not _split_repo(repo) or not _OWNER.fullmatch(login) or repo.lower() in logins:
            # Half a list could read a repository with a login the person did not pick for it.
            return Settings(False, {}, True)
        logins[repo.lower()] = login
    return Settings(True, logins)


def signed_in() -> tuple:
    """The accounts signed in to gh for github.com, the active one first.

    From gh's own hosts file: `gh auth status` has no output for programs in 2.76, asks GitHub once for
    each account, and so also fails without a network. Only names are taken: a line with a token in it
    (gh writes one when there is no Keychain) is passed over. The path fits the calls: they get HOME only.
    """
    data = _read_file(os.path.realpath(os.path.join(_home(), ".config/gh/hosts.yml")), 1024 * 1024) or b""
    active, names = [], []
    host, inner, users, deeper = None, None, False, None
    for line in data.decode("utf-8", "replace").splitlines():
        match = _HOSTS_LINE.fullmatch(line)
        if not match or match[2] == "oauth_token":
            continue
        depth, key, value = len(match[1]), match[2], match[3]
        if depth == 0:
            host, inner, users, deeper = key, None, False, None
        elif host == "github.com":
            inner = inner or depth
            if depth == inner:
                users, deeper = key == "users", None
                if key == "user" and value:
                    active.append(value)
            elif users:
                deeper = deeper or depth
                if depth == deeper:
                    names.append(key)
    return tuple(name for name in dict.fromkeys((*active, *names)) if _OWNER.fullmatch(name))[:MAX_LOGINS]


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


# --- one repository --------------------------------------------------------------------------------

class _Repo:
    """What the Map knows of one repository. Only the round's thread changes it."""

    def __init__(self, name):
        self.name = name
        self.state = "not_known_yet"
        self.capped = False
        self.checked = None
        self.login = self.source = None  # What the last good answer came through, "detected" or "set".
        self.refused = {}  # Expired sign-ins and when each may be checked again beside a working reader.
        self.passed = frozenset()  # Accounts without a token when it was their turn.
        self.start = None  # Nothing from before the first good read makes an Activity line.
        self.fails = 0
        self.wait_until = float("-inf")
        self.facts = {}
        self.seen = set()
        self.told = set()  # (number, "opened" or "merged")
        self.places = []
        self.links = {}
        self.untold = []  # Changes that no published round has told yet.

    def forget(self):
        """Another login reads it from now on: nothing the one before it read may stay."""
        places = self.places
        self.__init__(self.name)
        self.places = places

    def candidates(self, accounts, afresh=False) -> list:
        """The accounts in the order to try: the one that could read it (not `afresh`), the owner's own, the
        active one, the rest."""
        owner = self.name.partition("/")[0].lower()
        return sorted(accounts, key=lambda login: (afresh or login != self.login, login.lower() != owner))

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
        """Store the new facts, and in `untold` (fact, what, GitHub's time or None) for each change to tell."""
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
        self.untold = [*self.untold, *changes]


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

class Lines(NamedTuple):
    """The Activity lines at one moment. All of it is read under one lock, so the id fits the entries."""
    on: bool
    events_id: str
    tip: int
    entries: list  # [(sequence, event)]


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
        self._settings = Settings(False, {})
        self._accounts = ()
        self._wanted_at = float("-inf")
        self._sequence = 0
        self._events = ()
        self._clear()

    def _clear(self):
        self._generation = object()  # A round of an earlier one may not write any more.
        self._repos = {}
        self._paused = {}
        self._tokenless = {}
        self._next_round = float("-inf")
        self._state = "ok"
        self._rows, self._prs, self._trouble = [], [], []
        self._drop_events(lambda event: False)

    def _drop_events(self, stays):
        """A page still shows what goes here. The new id tells it so, and says nothing else: it is random."""
        self._events = deque((entry for entry in self._events if stays(entry[1])), maxlen=EVENT_LIMIT)
        self._events_id = secrets.token_hex(8)

    def _follow_settings(self):
        """Read the settings file; what changed counts from here on. For a caller that holds the lock,
        so that an older reading never replaces a newer one."""
        settings = read_settings(self._config or config_file())
        if settings == self._settings:
            return
        if settings.on and self._settings.on:
            self._generation, self._next_round = object(), float("-inf")
            before, after = self._settings.logins, settings.logins
            self._forget({key for key in {*before, *after} if before.get(key) != after.get(key)})
            for repo in self._repos.values():
                repo.fails, repo.wait_until = 0, float("-inf")
        else:
            self._clear()
        self._stop_call()
        self._settings = settings

    def _forget(self, keys):
        """What another login read about these repositories goes. A round still at work has the old _Repo."""
        def stays(item):
            return (item["repo"] or "").lower() not in keys

        self._repos = {key: repo for key, repo in self._repos.items() if key not in keys}
        self._rows = [row if stays(row) else {
            **row, "capped": False, "checked_at": None, "login": None, "login_source": None, "refused_login": None,
            "state": "not_checked" if row["state"] == "not_checked" else "not_known_yet"} for row in self._rows]
        self._prs, self._trouble = [list(filter(stays, items)) for items in (self._prs, self._trouble)]
        self._drop_events(stays)

    # The page's side: never waits for gh.

    def view(self) -> dict:
        """What the snapshot shows. Asking for it is also what keeps the reading going."""
        with self._lock:
            self._follow_settings()
            if not self._settings.on or self._closed:
                state = "bad_settings" if self._settings.bad else "off"
                return {"github": {"on": False, "state": state, "checked_at": None, "repos": [],
                                   "events_id": self._events_id},
                        "prs": [], "trouble": [], "events": []}
            self._wanted_at = self._now()
            if self._threaded and self._thread is None:
                self._thread = Thread(target=self._loop, daemon=True)
                self._thread.start()
            checked = max((row["checked_at"] for row in self._rows if row["checked_at"]), default=None)
            return {"github": {"on": True, "state": self._state, "checked_at": checked, "repos": self._rows,
                               "events_id": self._events_id},
                    "prs": self._prs, "trouble": self._trouble, "events": [event for _, event in self._events]}

    def events(self, after=0) -> Lines:
        """The lines later than `after`; none while it is off."""
        with self._lock:
            self._follow_settings()
            return Lines(self._settings.on, self._events_id, self._sequence,
                         [entry for entry in self._events if entry[0] > after])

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
        return not self._closed and self._settings.on and self._now() - self._wanted_at <= WANTED_SECONDS

    def step(self):
        """One round, if one is due."""
        with self._lock:
            self._follow_settings()
            if not self._is_wanted() or self._now() < self._next_round:
                return
            generation, logins = self._generation, self._settings.logins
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
        accounts, tokens = self._signed_in(generation, logins), {}
        for repo in (*asked, *skipped):
            repo.link(self._wall())
        self._publish(generation, asked, skipped, rows, self._state)
        whole = "ok"
        for repo in asked:
            with self._lock:
                if generation is not self._generation or not self._is_wanted():
                    return
            override = logins.get(repo.name.lower())
            if override is None and not accounts:
                whole = "no_login"
                repo.state = "no_account" if repo.checked else repo.state
                repo.refused.clear()
                continue
            if not self._read(generation, gh, repo, override, accounts, tokens):
                return
            self._publish(generation, asked, skipped, rows, whole)
            if repo.state == "ok" and not self._recheck_expired(generation, gh, repo, tokens):
                return
        self._publish(generation, asked, skipped, rows, whole)

    def _signed_in(self, generation, logins):
        """The accounts now. Another list is another answer: who waits after a failure is asked again."""
        accounts = signed_in()
        with self._lock:
            if generation is self._generation and set(accounts) != set(self._accounts):
                for key, repo in self._repos.items():
                    if key not in logins:
                        repo.fails, repo.wait_until = 0, float("-inf")
            self._accounts = accounts
        return accounts

    def _read(self, generation, gh, repo, override, accounts, tokens) -> bool:
        """Read one repository, if it is due, through the first account that can. False: the settings changed.

        A denied repository, an expired sign-in or a skipped account without a token allows the next
        account. No answer or a limit ends the search until the next try. When an account without a
        token has one again, there is one search from the start.
        """
        order = [override] if override else repo.candidates(accounts)
        if self._is_paused(order[0]):
            repo.state = "limited"
            return True
        back = set()
        for login in () if override else repo.passed.intersection(accounts):
            if login not in tokens and self._now() >= self._tokenless.get(login, (0, float("-inf")))[1]:
                self._get_token(generation, gh, login, tokens)
            if generation is not self._generation:
                return False
            if tokens.get(login):
                back.add(login)
        if back:
            order = repo.candidates(accounts, afresh=True)
        elif self._now() < repo.wait_until:
            return True
        passed, state = repo.passed - back, "no_account"
        refused = {login: due for login, due in repo.refused.items() if login in order}
        expired = False
        for login in order:
            if self._is_paused(login):
                state = "limited"
                break
            if login not in tokens:
                self._get_token(generation, gh, login, tokens)
            if generation is not self._generation:
                return False  # Stopped by a change of the settings: that says nothing about the login.
            if tokens[login] == "" and not override:
                # gh gives none for an account it lists: a locked Keychain looks like this too.
                state = "unreachable"
                if login == repo.login:
                    break
                passed |= {login}
                continue
            answer = self._ask(generation, gh, repo, login, "set" if override else "detected", tokens[login])
            if answer is None:
                return False
            if answer == "expired":
                refused[login] = self._now() + EXPIRED_RECHECK_SECONDS
                expired = True
                continue
            if answer in ("ok", "no_access"):
                refused.pop(login, None)
            if answer != "no_access":
                state = answer
                break
            if override:
                state = answer
        else:
            if expired:
                state = "expired"
        with self._lock:
            self._follow_settings()
            if generation is not self._generation:
                return False
            repo.passed, repo.refused = passed, refused
            if state != "ok":
                repo.failed(state, self._now())
        repo.link(self._wall())
        return True

    def _recheck_expired(self, generation, gh, repo, tokens) -> bool:
        """Check whether a sign-in still needs attention without changing the working answer."""
        for login, due in list(repo.refused.items()):
            now = self._now()
            if now < due or self._is_paused(login):
                continue
            if login not in tokens:
                if now < self._tokenless.get(login, (0, float("-inf")))[1]:
                    continue
                self._get_token(generation, gh, login, tokens)
            if generation is not self._generation:
                return False
            token = tokens[login]
            answer = "unreachable"
            if token:
                answer = self._ask(generation, gh, repo, login, "detected", token, keep_answer=False)
            if answer is None:
                return False
            if answer in ("ok", "no_access"):
                del repo.refused[login]
            else:
                repo.refused[login] = self._now() + EXPIRED_RECHECK_SECONDS
        return True

    def _is_paused(self, login):
        return self._now() < self._paused.get(login, float("-inf"))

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
        rows = [{"repo": None, "project": project, "state": "no_github", "capped": False, "checked_at": None,
                 "login": None, "login_source": None, "refused_login": None}
                for project, has_one in sorted(projects.items()) if not has_one]
        return order[:MAX_REPOS], order[MAX_REPOS:], rows

    def _ask(self, generation, gh, repo, login, source, token, *, keep_answer=True) -> str | None:
        """Ask for one repository through one login. Store a good answer when requested.
        Return the state, or None if the settings changed."""
        asked_at, state = self._wall(), "ok"
        try:
            if not token:
                raise _Unread("unreachable" if token is None else "no_access")
            owner, name = _split_repo(repo.name)
            result = self._call(generation, [gh, "api", "graphql", "--hostname", "github.com", "-f", "query=" + QUERY,
                                             "-f", "owner=" + owner, "-f", "name=" + name], {"GH_TOKEN": token})
            if result is None:
                raise _Unread("unreachable")
            facts, capped, limit = read_answer(*result)
        except _Unread as unread:
            state = unread.state
        with self._lock:  # One lock for the look at the settings and the storing: nothing comes between them.
            self._follow_settings()
            if generation is not self._generation:
                return None  # An answer for the login of before, or a stopped call: it says nothing now.
            if state == "limited":  # The limit is the login's, not the repository's.
                self._pause(login, WAITS[min(repo.fails, len(WAITS) - 1)])
            if state != "ok":
                return state
            if limit["remaining"] < POINTS_KEPT:
                self._pause(login, min(max(limit["reset"] - self._wall(), ROUND_SECONDS), MAX_PAUSE_SECONDS))
            if not keep_answer:
                return state
            if repo.login not in (None, login):
                key = repo.name.lower()
                self._forget({key})
                repo.forget()
                self._repos = {**self._repos, key: repo}
            repo.state, repo.fails, repo.wait_until = "ok", 0, float("-inf")
            repo.capped, repo.checked = capped, _iso(self._wall())
            repo.login, repo.source = login, source
            repo.take(facts, asked_at)
            return state

    def _pause(self, login, seconds):
        self._paused = {**self._paused, login: self._now() + seconds}

    def _get_token(self, generation, gh, login, tokens):
        """Put the login's token into `tokens`. Each miss makes the next look for a skipped account wait
        longer: a look can touch the Keychain."""
        tokens[login] = self._token(generation, gh, login)
        misses = self._tokenless.get(login, (0, 0))[0]
        others = {name: entry for name, entry in self._tokenless.items() if name != login}
        self._tokenless = others if tokens[login] else {
            **others, login: (misses + 1, self._now() + WAITS[min(misses, len(WAITS) - 1)])}

    def _token(self, generation, gh, login):
        """The login's token, "" when gh has none, None when gh did not answer."""
        result = self._call(generation, [gh, "auth", "token", "--hostname", "github.com", "--user", login], {})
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
            self._follow_settings()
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

    def _publish(self, generation, asked, skipped, rows, state):
        """Make the page's lists new. Nothing that was handed out before is changed."""
        now = self._wall()
        shown_rows, prs = [], []
        for repo in (*asked, *skipped):
            shown_rows.extend({
                "repo": repo.name, "project": project, "capped": repo.capped, "checked_at": repo.checked,
                "state": "not_checked" if repo in skipped else repo.state,
                "login": repo.login, "login_source": repo.source,
                "refused_login": next(iter(repo.refused), None) if repo.state in ("ok", "expired") else None,
            } for project in dict.fromkeys(place.project for place in repo.places))
            prs.extend(_shown(repo, fact, *repo.links[number])
                       for number, fact in sorted(repo.facts.items(), reverse=True) if number in repo.links)
        with self._lock:
            self._follow_settings()
            if generation is not self._generation:
                return
            self._state, self._rows, self._prs = state, [*shown_rows, *rows], prs
            self._trouble = [item for item in map(_alert, prs) if item is not None]
            changes = [(repo, *change) for repo in asked for change in repo.untold]
            for repo, fact, what, at in sorted(changes, key=lambda change: change[3] or now):
                number = fact["number"]
                if number not in repo.links or (at is not None and (number, what) in repo.told):
                    continue
                if at is not None:
                    repo.told.add((number, what))
                self._sequence += 1
                self._events.append((self._sequence, _line(
                    _shown(repo, fact, *repo.links[number]), what, _iso(now if at is None else at), at is None)))
            for repo in asked:
                repo.untold = []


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

"""An agent's work as safe, short steps from its transcript, and what it produced from git.

Default deny. Every sentence is a constant in this file; a transcript only chooses one. The
single thing copied from a transcript is a file name that passes file_name(). A time is parsed
and written again. Nothing is logged, and no public function raises: a failure is "unknown".

An agent can write its own transcript, so a step is what the transcript says, not proof.
Do not use steps for an approval or a status.
"""

from __future__ import annotations

from collections import OrderedDict
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import re
import select
import shlex
import shutil
import signal
import stat
import subprocess
from tempfile import TemporaryDirectory
from threading import Lock
from time import monotonic, time

TAIL_BYTES = 256 * 1024
HISTORY = 6
MAX_FILES = 20
MAX_PATCH_FILES = 6
COMMAND_CHARS = 4096
CLOCK_SKEW = 60
CACHE_LIMIT = 256
SEARCH_AGAIN = 10
GIT_TIMEOUT = 3
GIT_OUTPUT = 1024 * 1024
A_FILE = "a file"

# The map's own 0700 folder. The server sets it once at start; until then no git is started.
# Never a shared temporary folder: a sandboxed agent may write there, and a config planted in
# our empty git folder would name a program for this server to run.
PRIVATE = None

EDITING = ("editing", "Editing ")
WRITING = ("editing", "Writing ")
READING = ("reading", "Reading ")
SEARCHING = ("searching", "Searching the code")
TESTS = ("testing", "Running tests")
BUILD = ("running", "Running a build")
GIT = ("running", "Running git")
COMMAND = ("running", "Running a command")
MAIL = ("messaging", "Reading its mail")
SEND = ("messaging", "Sending a message")
DONE = ("messaging", "Reporting its task done")
WEB = ("searching", "Looking something up on the web")
BROWSER = ("other", "Using a browser")
HELPER = ("other", "Started a helper")
ANSWER = ("thinking", "Writing an answer")
FINISHED = ("finished", "Finished its turn")
TOOL = ("other", "Using a tool")

# Claude's tools that name a file: the sentence, and the only field that is looked at.
CLAUDE_FILES = {
    "Edit": (EDITING, "file_path"), "Write": (WRITING, "file_path"),
    "Read": (READING, "file_path"), "NotebookEdit": (EDITING, "notebook_path"),
}
CLAUDE_TOOLS = {
    "Grep": SEARCHING, "Glob": SEARCHING, "WebSearch": WEB, "WebFetch": WEB,
    "Agent": HELPER, "Task": HELPER, "SendMessage": SEND,
}
BROWSER_PREFIXES = ("mcp__claude-in-chrome__", "mcp__playwright__")
CODEX_COMMANDS = ("exec", "exec_command", "shell", "shell_command")
CODEX_TOOLS = {"spawn_agent": HELPER, "web_search": WEB}
CODEX_ITEMS = {
    "AgentMessage": ANSWER, "WebSearch": WEB, "ImageView": (READING[0], READING[1] + A_FILE),
}
# Items that are not something the agent did with a tool.
CODEX_SILENT = (
    "UserMessage", "Reasoning", "SubAgentActivity", "ContextCompaction", "Plan", "HookPrompt",
)
PATCH_HEADERS = (
    ("*** Add File: ", WRITING), ("*** Update File: ", EDITING), ("*** Delete File: ", EDITING),
)

_RUNNERS = ("npm", "pnpm", "yarn", "bun")
COMMANDS = {
    ("pytest",): TESTS, ("python", "-m", "pytest"): TESTS, ("python3", "-m", "pytest"): TESTS,
    ("python", "-m", "unittest"): TESTS, ("python3", "-m", "unittest"): TESTS,
    ("uv", "run", "pytest"): TESTS, ("poetry", "run", "pytest"): TESTS,
    ("node", "--test"): TESTS, ("vitest",): TESTS, ("jest",): TESTS, ("bats",): TESTS,
    ("npx", "vitest"): TESTS, ("npx", "jest"): TESTS, ("npx", "playwright", "test"): TESTS,
    ("pnpm", "vitest"): TESTS, ("pnpm", "exec", "vitest"): TESTS,
    ("go", "test"): TESTS, ("cargo", "test"): TESTS, ("swift", "test"): TESTS,
    ("make", "test"): TESTS, ("make", "check"): TESTS,
    ("go", "build"): BUILD, ("cargo", "build"): BUILD, ("swift", "build"): BUILD,
    ("make", "build"): BUILD, ("tsc",): BUILD, ("npx", "tsc"): BUILD,
    ("docker", "build"): BUILD, ("next", "build"): BUILD, ("npx", "next", "build"): BUILD,
    ("git",): GIT,
    ("rg",): SEARCHING, ("grep",): SEARCHING, ("find",): SEARCHING, ("fd",): SEARCHING,
    ("teamctl", "mail"): MAIL, ("teamctl", "inbox"): MAIL, ("teamctl", "notices"): MAIL,
    ("teamctl", "send"): SEND, ("teamctl", "ask"): SEND, ("teamctl", "done"): DONE,
    **{(runner, "test"): TESTS for runner in _RUNNERS},
    **{(runner, "run", "test"): TESTS for runner in _RUNNERS},
    **{(runner, "build"): BUILD for runner in _RUNNERS if runner != "npm"},
    **{(runner, "run", "build"): BUILD for runner in _RUNNERS},
}
INTERPRETERS = ("bash", "sh", "zsh", "python", "python3")
TEST_FOLDERS = ("tests/", "./tests/", "test/", "./test/")
TEST_SUFFIXES = (".sh", ".py")
# With any of these in it, the recorded exit may belong to something other than the tests.
HIDES_EXIT = frozenset("|;&<>()$`\n\r")

_UUID = re.compile(r"[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}")
_COMMIT = re.compile(r"[0-9a-f]{40}|[0-9a-f]{64}")
_NAME = re.compile(r"[A-Za-z0-9._-]{1,60}")
_SECRET_WORDS = (
    "sk-", "ghp_", "gho_", "ghs_", "github_pat_", "glpat-", "xox", "akia", "aiza", "eyj",
)
_LONG_RUN = re.compile(r"[A-Za-z0-9]{20,}")
_DIGIT_RUN = re.compile(r"[0-9]{9,}")

_which_git = shutil.which("git")
GIT_PATH = os.path.abspath(_which_git) if _which_git else None

_lock = Lock()
_search_lock = Lock()
_empty_lock = Lock()
_empty = None                 # the empty git folder of _changed()
_transcripts = OrderedDict()  # (root, session id) -> (signature, steps)
_paths = OrderedDict()        # (root, session id) -> path
_searched = {}                # (root, session id), or root for Codex -> time of the last search


def latest(record: dict, deadline: float | None = None) -> dict | None:
    """The agent's current step, or None when no step is known."""
    steps = history(record, deadline)
    return steps[0] if steps else None


def history(record: dict, deadline: float | None = None) -> list[dict]:
    """The current step and the five before it, newest first."""
    try:
        return [dict(step) for step in reversed(_steps(record, deadline)[-HISTORY:])]
    except Exception:  # Silent on purpose: the text of an error can hold transcript content.
        return []


def produced(record: dict, deadline: float | None = None) -> dict:
    """What the agent changed, by name and count, and its last test run. None means unknown."""
    return {
        "files": None, "files_count": None, "commits_ahead": None,
        "last_test": _last_test(record, deadline),
        "uncommitted_only": isinstance(record, dict) and record.get("kind") == "lead",
        **_safe_git_work(record, deadline),
    }


def _last_test(record, deadline):
    try:
        for step in reversed(_steps(record, deadline)):
            if step["kind"] == TESTS[0]:
                return {"result": step["result"], "at": step["at"]}
    except Exception:  # As in history(): nothing about it may be told.
        pass
    return None


def _safe_git_work(record, deadline):
    try:
        return _git_work(record, deadline)
    except Exception:  # As in history(); an error here can hold a path.
        return {}


def file_name(path: object) -> str:
    """The last component of a path if it is harmless as a whole, else "a file"."""
    if not isinstance(path, str):
        return A_FILE
    name = path.rsplit("/", 1)[-1]
    if not _NAME.fullmatch(name) or name in (".", ".."):
        return A_FILE
    lowered = name.lower()
    if any(word in lowered for word in _SECRET_WORDS) or _DIGIT_RUN.search(name):
        return A_FILE
    if any(_has_both(run) for run in _LONG_RUN.findall(name)):
        return A_FILE
    joined = name.replace("-", "").replace("_", "").replace(".", "")
    if len(joined) >= 32 and sum(char.isdigit() for char in joined) >= 8:
        return A_FILE
    return name


def _has_both(run):
    return any(char.isdigit() for char in run) and any(char.isalpha() for char in run)


# --- commands ---------------------------------------------------------------------------------


def _sentence(command):
    """Choose a sentence for a command. No word of the command is returned."""
    if not isinstance(command, str):
        return COMMAND
    try:
        words = shlex.split(command[:COMMAND_CHARS])
    except ValueError:
        return COMMAND
    while words and _is_assignment(words[0]):
        words = words[1:]
    if words == ["make"]:
        return BUILD
    for count in (3, 2, 1):
        found = COMMANDS.get(tuple(words[:count])) if len(words) >= count else None
        if found:
            return found
    return TESTS if _runs_a_test_script(words) else COMMAND


def _is_assignment(word):
    name, sign, _ = word.partition("=")
    return bool(sign) and name.isascii() and name.isidentifier()


def _runs_a_test_script(words):
    if len(words) > 1 and words[0] in _RUNNERS:
        script = words[2] if words[1] == "run" and len(words) > 2 else words[1]
        return script.startswith("test:")
    script = words[1:2] if words and words[0] in INTERPRETERS else words[:1]
    return bool(script) and script[0].startswith(TEST_FOLDERS) and script[0].endswith(TEST_SUFFIXES)


def _exit_is_known(command):
    return not HIDES_EXIT.intersection(command)


def _argv_text(argv):
    """The command inside a recorded argument list, or None."""
    if not isinstance(argv, list) or not argv or not all(isinstance(word, str) for word in argv):
        return None
    if len(argv) == 3 and argv[1] in ("-c", "-lc"):
        return argv[2]
    return " ".join(argv)


# --- steps from rows --------------------------------------------------------------------------


def _at(value):
    """A recorded time, parsed and written again; None if it is not a believable time."""
    if not isinstance(value, str) or len(value) > 40:
        return None
    try:
        when = datetime.fromisoformat(value.replace("Z", "+00:00"))
        if when.tzinfo is None or when.timestamp() > time() + CLOCK_SKEW:
            return None
        when = when.astimezone(timezone.utc)
    except (ValueError, OverflowError, OSError):
        return None
    return when.isoformat(timespec="seconds").replace("+00:00", "Z")


def _with_file(sentence, path):
    return sentence[0], sentence[1] + file_name(path)


class _Steps:
    """Steps in the order of the transcript."""

    def __init__(self):
        self.rows = []
        self.items = 0   # Codex: how many completed items have been seen
        self.calls = {}  # Codex: call id -> (step, items seen when it started)

    def add(self, sentence, at, result=None):
        # Words between two tools are not an answer; only the last ones of a turn are.
        if self.rows and sentence != FINISHED and self.rows[-1]["text"] == ANSWER[1]:
            self.rows.pop()
        step = {"kind": sentence[0], "text": sentence[1], "at": at, "result": result}
        self.rows.append(step)
        return step

    def start_call(self, sentence, at, call):
        self.calls[call] = (self.add(sentence, at), self.items)

    def end_call(self, call):
        """The items a call completed say more than the call: they take its place."""
        step, items = self.calls.pop(call, (None, self.items))
        if self.items > items:
            self.rows = [row for row in self.rows if row is not step]

    def add_item(self, sentence, at, result=None):
        self.items += 1
        self.add(sentence, at, result)


def _claude_steps(rows):
    steps, tests = _Steps(), {}
    for row in rows:
        at = _at(row.get("timestamp"))
        if at is None or row.get("isSidechain", False) is not False:
            continue
        kind, message = row.get("type"), row.get("message")
        if kind == "system" and row.get("subtype") == "turn_duration":
            steps.add(FINISHED, at)
        content = message.get("content") if isinstance(message, dict) else None
        for block in content if isinstance(content, list) else ():
            if not isinstance(block, dict):
                continue
            if kind == "assistant" and block.get("type") == "text":
                steps.add(ANSWER, at)
            elif kind == "assistant" and block.get("type") == "tool_use":
                _claude_tool(steps, tests, block, at)
            elif kind == "user" and block.get("type") == "tool_result":
                _claude_result(tests, block, row)
    return steps.rows


def _claude_tool(steps, tests, block, at):
    name, given, call = block.get("name"), block.get("input"), block.get("id")
    if not isinstance(name, str) or not isinstance(given, dict):
        return
    if name in CLAUDE_FILES:
        sentence, field = CLAUDE_FILES[name]
        if isinstance(given.get(field), str):
            steps.add(_with_file(sentence, given[field]), at)
        return
    if name != "Bash":
        steps.add(BROWSER if name.startswith(BROWSER_PREFIXES) else CLAUDE_TOOLS.get(name, TOOL), at)
        return
    command = given.get("command")
    if not isinstance(command, str):
        return
    sentence = _sentence(command)
    step = steps.add(sentence, at)
    in_background = given.get("run_in_background", False) is not False
    if sentence == TESTS and _exit_is_known(command) and not in_background and isinstance(call, str):
        tests[call] = step


def _claude_result(tests, block, row):
    call, failed, outcome = block.get("tool_use_id"), block.get("is_error"), row.get("toolUseResult")
    step = tests.pop(call, None) if isinstance(call, str) else None
    # A refused call has is_error too, but its tests never ran.
    if step is None or not isinstance(failed, bool) or row.get("toolDenialKind"):
        return
    if isinstance(outcome, dict) and any(
            outcome.get(field) for field in ("backgroundTaskId", "interrupted", "hiddenRunFailure")):
        return
    step["result"] = "failed" if failed else "passed"


def _codex_steps(rows):
    steps = _Steps()
    for row in rows:
        payload, at = row.get("payload"), _at(row.get("timestamp"))
        if not isinstance(payload, dict) or at is None:
            continue
        source, kind = row.get("type"), payload.get("type")
        if source == "response_item" and kind in ("function_call", "custom_tool_call"):
            _codex_call(steps, payload, at)
        elif source == "response_item" and kind in ("function_call_output", "custom_tool_call_output"):
            if isinstance(payload.get("call_id"), str):
                steps.end_call(payload["call_id"])
        elif source == "event_msg" and kind == "task_complete":
            steps.add(FINISHED, at)
        elif source == "event_msg" and kind == "item_completed" and isinstance(payload.get("item"), dict):
            _codex_item(steps, payload["item"], at)
    return steps.rows


def _codex_call(steps, payload, at):
    name, call = payload.get("name"), payload.get("call_id")
    if not isinstance(name, str) or not isinstance(call, str):
        return
    if name == "apply_patch":
        sentence = _patch_sentence(payload.get("input"))
    elif name in CODEX_COMMANDS:
        sentence = _codex_command(payload.get("arguments"))
    else:
        sentence = CODEX_TOOLS.get(name, TOOL)
    steps.start_call(sentence, at, call)


def _patch_sentence(patch):
    """The last file a patch names."""
    for line in reversed(patch.split("\n") if isinstance(patch, str) else []):
        for header, sentence in PATCH_HEADERS:
            if line.startswith(header):
                return _with_file(sentence, line[len(header):])
    return EDITING[0], EDITING[1] + A_FILE


def _codex_command(arguments):
    try:
        given = json.loads(arguments) if isinstance(arguments, str) else None
    except (ValueError, RecursionError):
        return COMMAND
    if not isinstance(given, dict):
        return COMMAND
    command = given.get("cmd", given.get("command"))
    return _sentence(_argv_text(command) if isinstance(command, list) else command)


def _codex_item(steps, item, at):
    kind, status = item.get("type"), item.get("status")
    if not isinstance(kind, str) or kind in CODEX_SILENT:
        return
    if kind == "CommandExecution":
        command, code = _argv_text(item.get("command")), item.get("exit_code")
        if command is None or status == "declined":
            return
        sentence, result = _sentence(command), None
        if sentence == TESTS and _exit_is_known(command) and type(code) is int:
            result = "failed" if code else "passed"
        steps.add_item(sentence, at, result)
    elif kind == "FileChange":
        changes = item.get("changes")
        if not isinstance(changes, dict) or status in ("declined", "failed"):
            return
        for path, change in list(changes.items())[-MAX_PATCH_FILES:]:
            is_new = isinstance(change, dict) and change.get("type") == "add"
            steps.add_item(_with_file(WRITING if is_new else EDITING, path), at)
    else:
        steps.add_item(CODEX_ITEMS.get(kind, TOOL), at)


# --- the transcript file ----------------------------------------------------------------------


def _steps(record, deadline):
    """All steps in the last part of the agent's transcript, oldest first."""
    if deadline is not None and monotonic() >= deadline:
        return ()
    session, family = record.get("session_id"), record.get("family")
    if family not in ("claude", "codex") or not isinstance(session, str) or not _UUID.fullmatch(session):
        return ()
    key = (_root(family), session)
    with _lock:
        path = _paths.get(key)
    if path is not None:
        try:
            return _read_steps(key, path, family)
        except FileNotFoundError:
            with _lock:
                _paths.pop(key, None)
    path = _search(key, family)
    return () if path is None else _read_steps(key, path, family)


def _root(family):
    """The transcript folder, from the server's own environment, as lib/agents.sh and codex.sh do."""
    env = os.environ
    if family == "codex":
        return env.get("WOLFMUX_CODEX_SESSIONS") or os.path.join(
            env.get("CODEX_HOME") or str(Path.home() / ".codex"), "sessions")
    return env.get("WOLFMUX_CLAUDE_PROJECTS") or os.path.join(
        env.get("CLAUDE_CONFIG_DIR") or str(Path.home() / ".claude"), "projects")


def _search(key, family):
    """Find the file of a session id. A search is not repeated within SEARCH_AGAIN seconds."""
    root, session = key
    # One walk of the Codex folders answers for every Codex agent.
    searched = root if family == "codex" else key
    with _search_lock:
        with _lock:
            if key in _paths:
                return _paths[key]
        last = _searched.get(searched)
        if last is not None and monotonic() - last < SEARCH_AGAIN:
            return None
        found = _codex_files(root) if family == "codex" else _claude_file(root, session)
        if len(_searched) >= CACHE_LIMIT:
            _searched.clear()
        _searched[searched] = monotonic()
        newest = sorted(found, key=lambda one: os.path.basename(found[one]))[-CACHE_LIMIT:]
        for one in newest:
            _remember(_paths, (root, one), found[one])
        if session in found:
            _remember(_paths, key, found[session])
        return found.get(session)


def _claude_file(root, session):
    newest = None
    with os.scandir(root) as folders:
        for folder in folders:
            path = os.path.join(folder.path, session + ".jsonl")
            try:
                changed = os.lstat(path).st_mtime_ns
            except OSError:
                continue
            if newest is None or changed > newest[0]:
                newest = (changed, path)
    return {} if newest is None else {session: newest[1]}


def _codex_files(root):
    found = {}
    for folder, _, names in os.walk(root):
        for name in names:
            session = name[-42:-6]
            if not (name.startswith("rollout-") and name.endswith(".jsonl") and _UUID.fullmatch(session)):
                continue
            if session not in found or os.path.basename(found[session]) < name:
                found[session] = os.path.join(folder, name)
    return found


def _remember(cache, key, value):
    with _lock:
        cache[key] = value
        cache.move_to_end(key)
        while len(cache) > CACHE_LIMIT:
            cache.popitem(last=False)


def _transcript_signature(info):
    return info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns, info.st_ctime_ns


def _read_steps(key, path, family):
    with _lock:
        known = _transcripts.get(key)
    if known is not None:
        # A previously verified result can be reused without opening content.
        # Recheck the path and the complete signature, including metadata changes.
        info = os.lstat(path)
        if known[0] == _transcript_signature(info) and _is_own_file(info, key[0], path):
            return known[1]
    # O_NONBLOCK: a FIFO in the file's place must not hold the server.
    handle = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC)
    try:
        info = os.fstat(handle)
        if not _is_own_file(info, key[0], path):
            return ()
        signature = _transcript_signature(info)
        with _lock:
            known = _transcripts.get(key)
        if known is not None and known[0] == signature:
            return known[1]
        if family == "claude":
            steps = tuple(_claude_steps(_rows(_tail(handle, info.st_size))))
        elif _is_main_thread(os.pread(handle, TAIL_BYTES, 0)):
            steps = tuple(_codex_steps(_rows(_tail(handle, info.st_size))))
        else:
            steps = ()
    finally:
        os.close(handle)
    _remember(_transcripts, key, (signature, steps))
    return steps


def _is_own_file(info, root, path):
    """Match the inspected file to a regular file owned by this user under root."""
    if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid():
        return False
    real_root, real = os.path.realpath(root), os.path.realpath(path)
    if os.path.commonpath((real_root, real)) != real_root:
        return False
    there = os.lstat(real)
    return (there.st_dev, there.st_ino) == (info.st_dev, info.st_ino)


def _tail(handle, size):
    start = max(0, size - TAIL_BYTES)
    # What follows the last newline is not finished yet; what a cut left of the first is no row.
    lines = os.pread(handle, TAIL_BYTES, start).split(b"\n")[:-1]
    return lines[1:] if start else lines


def _rows(lines):
    for line in lines:
        try:
            row = json.loads(line)
        except (ValueError, RecursionError):
            continue
        if isinstance(row, dict):
            yield row


def _is_main_thread(head):
    """False for a helper's file, and for one whose first row does not say what it is."""
    line, newline, _ = head.partition(b"\n")
    row = json.loads(line) if newline else None
    if not isinstance(row, dict) or row.get("type") != "session_meta":
        return False
    payload = row.get("payload")
    if not isinstance(payload, dict) or payload.get("parent_thread_id"):
        return False
    source = payload.get("source")
    return not (isinstance(source, dict) and "subagent" in source)


# --- git --------------------------------------------------------------------------------------


class _GitFailed(Exception):
    """Git gave no usable answer. It carries no text on purpose."""


def _git_work(record, deadline):
    """Only commands that never run a program named in the worktree's own config.

    git status, diff, log, show and ls-files -m do run one (filter.<x>.clean), and so does
    diff-index while the index is as new as a file. Never use them on the worktree's git folder.
    """
    end = monotonic() + GIT_TIMEOUT
    end = end if deadline is None else min(end, deadline)
    tree, base, is_lead = record.get("workdir"), record.get("base_commit"), record.get("kind") == "lead"
    if PRIVATE is None or GIT_PATH is None or not isinstance(tree, str) or not os.path.isabs(tree):
        return {}
    if not stat.S_ISDIR(os.lstat(tree).st_mode):
        return {}
    if not is_lead and not (isinstance(base, str) and _COMMIT.fullmatch(base)):
        return {}
    uncommitted = _changed(tree, end) | _split(
        _git(tree, end, "ls-files", "-z", "--others", "--exclude-standard"))
    if is_lead:
        return {"files": [], "files_count": len(uncommitted)}
    paths = uncommitted | _split(_git(
        tree, end, "diff-tree", "-r", "-z", "--name-only", "--no-renames", "--no-ext-diff",
        base, "HEAD", "--"))
    ahead = int(_git(tree, end, "rev-list", "--count", base + "..HEAD", "--"))
    names = sorted({file_name(os.fsdecode(path)) for path in paths})
    return {"files": names[:MAX_FILES], "files_count": len(paths), "commits_ahead": ahead}


def _changed(tree, end):
    """Tracked files that differ from HEAD, compared through an empty git folder of our own.

    The comparison may read files through a filter. That folder has no config, and global and
    system config are off, so no filter has a program. (A global git-lfs filter would run the
    programs that the worktree's config names under lfs.extension.)
    """
    commit, index, objects = os.fsdecode(_git(
        tree, end, "rev-parse", "--path-format=absolute", "HEAD^{commit}",
        "--git-path", "index", "--git-path", "objects")).splitlines()
    if not _COMMIT.fullmatch(commit) or not os.path.isabs(index) or not os.path.isabs(objects):
        raise _GitFailed
    return _split(_git(
        tree, end, "diff-index", "-z", "--name-only", "--no-renames", "--no-ext-diff",
        "--ignore-submodules=all", commit, "--", git_dir=_empty_git_dir(), env={
            "GIT_INDEX_FILE": index, "GIT_OBJECT_DIRECTORY": objects,
            "GIT_CONFIG_GLOBAL": os.devnull, "GIT_CONFIG_NOSYSTEM": "1", "GIT_ATTR_NOSYSTEM": "1"}))


def _empty_git_dir():
    """A git folder with no config, made once and removed when the server ends."""
    global _empty
    with _empty_lock:
        if _empty is None or not os.path.isfile(os.path.join(_empty.name, "HEAD")):
            _empty = TemporaryDirectory(prefix="git-", dir=PRIVATE)
            for name in ("objects", "refs"):
                os.mkdir(os.path.join(_empty.name, name))
            Path(_empty.name, "HEAD").write_text("ref: refs/heads/none\n")
        return _empty.name


def _split(output):
    return {path for path in output.split(b"\0") if path}


def _git_env(more):
    return {
        **{name: value for name, value in os.environ.items() if not name.startswith("GIT_")},
        "GIT_OPTIONAL_LOCKS": "0", "GIT_NO_LAZY_FETCH": "1", "GIT_ALLOW_PROTOCOL": "",
        "GIT_TERMINAL_PROMPT": "0", **more,
    }


def _git(tree, end, *command, git_dir=None, env=None):
    if monotonic() >= end:
        raise subprocess.TimeoutExpired("git", 0)
    process = subprocess.Popen(
        [GIT_PATH, "--no-pager", "--git-dir=" + (git_dir or os.path.join(tree, ".git")), "--work-tree=" + tree,
         "-C", tree, "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null", *command],
        stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
        env=_git_env(env or {}), start_new_session=True)
    try:
        output = _read_all(process.stdout.fileno(), end)
        if process.wait(timeout=max(0.0, end - monotonic())) != 0:
            raise _GitFailed
        return output
    finally:
        if process.returncode is None:
            _kill_group(process)
        process.stdout.close()


def _kill_group(process):
    try:
        os.killpg(process.pid, signal.SIGKILL)
    except (ProcessLookupError, PermissionError):
        process.kill()
    process.wait()


def _read_all(handle, end):
    parts, size = [], 0
    while size <= GIT_OUTPUT:
        remaining = end - monotonic()
        if remaining <= 0 or not select.select([handle], [], [], remaining)[0]:
            raise subprocess.TimeoutExpired("git", max(0.0, remaining))
        part = os.read(handle, 65536)
        if not part:
            return b"".join(parts)
        parts.append(part)
        size += len(part)
    raise _GitFailed

"""Assemble the open rules sections from public, read-only sources."""

from heapq import nsmallest
import json
import os
from pathlib import Path
import re
import sqlite3
import stat
import subprocess
from threading import Lock
from time import monotonic


MAX_PROJECTS = 16
MAX_TEAMS = 24
MAX_MEMORIES = 64
MAX_TEXT = 4096
MAX_PROTOCOL = 256 * 1024
MAX_RECORD = 128 * 1024
MAX_SECTION = 128 * 1024
MAX_POLICY_VALUE = 8192
POLICY_PROJECT_SECONDS = 3
POLICY_TOTAL_SECONDS = 8
MEMORY_SECONDS = 0.1
MEMORY_PROGRESS_OPS = 1000
CUT = "[cut]"
PROJECT_NAME = re.compile(r"[a-zA-Z0-9_][a-zA-Z0-9_.-]{0,127}")
TEAM_NAME = re.compile(r"[a-z0-9][a-z0-9-]{0,47}[a-z0-9]|[a-z0-9]")
HEADING = re.compile(r"^ {0,3}#{1,6}[ \t]+(.+?)\s*$")
FENCE = re.compile(r"^ {0,3}(`{3,}|~{3,})(.*)$")

# The settings and descriptions mirror the policy listing. The human-only
# gates live in lib/policy.sh, lib/authority.sh and lib/memory.sh.
POLICIES = {
    "lead-permissions": "How new leads handle permission prompts",
    "worker-permissions": "How new workers handle permission prompts",
    "browser-writes": "Whether browser write tools need approval",
    "worker-spawn": "Whether workers may spawn helpers",
    "worker-isolation": "Whether worker tool calls must stay in their own worktree and branch",
    "worker-context": "How much of the user's Claude configuration a new worker receives",
    "lead-context": "How much of the user's Claude configuration a new lead receives",
    "context-exclude": "Which instruction files are omitted from trimmed or lean agent context",
    "lead-teams": "Whether a lead can found additional teams",
    "disk-guard": "How spawning responds when free disk falls below the configured minimum",
    "disk-min-gb": "Minimum free disk for spawning, in GB, with zero disabling the threshold",
    "link-node-modules": "Whether new worktrees link the repository's node_modules",
    "auto-prune": "Whether build output is swept when a lane is parked",
    "auto-reclaim": "Whether completed parked lanes are automatically removed",
    "output-offload": "Whether long Bash output is kept in a log",
    "worker-rotation": "What to do when a worker reaches its context limit",
    "lead-rotation": "Whether a lead rotates when it reaches its context budget",
    "context-budget": "The lead rotation threshold in tokens",
    "reader-model": "Which Claude model reads notes for the lead",
    "model-routing": "The project-wide model ladders for each task class",
    "model-guard": "How requests that differ from the routed model are handled",
    "task-contract": "Whether new native-store tasks require a contract",
    "review-gate": "Whether completed tasks enter review before acceptance",
    "task-context": "Whether workers keep their context when claiming a new task",
    "clocks": "Whether native-store waits have delivery clocks",
    "autonomy": "Whether agents may proceed on reversible choices within their authority",
    "stop-gate": "Which agent turns are gated by open tasks",
    "memory-tidy": "Whether the CTO team runs a daily tidy of its memory",
    "check-path": "Which directories are searched after the fixed PATH for contract checks",
    "branch-template": "How the team names new worker branches",
    "human-pane-typing": "Whether notices may be typed into an idle pane the human is watching",
    "lead-wake": "When an idle lead can wake itself for a notice",
    "mail-front": "Which teammate receives mail sent to the team's lead by other teams",
    "orphan-steward": "Which team may recover teams the human founded",
    "lead-model": "The project default model for new leads",
    "team-memory": "Which team has the separate lead-memory policy enabled",
    "restore-on-limit": "How restore handles a lead that reached a model limit",
}
HUMAN_ONLY = {
    "autonomy", "human-pane-typing", "lead-wake", "mail-front",
    "orphan-steward", "lead-model", "model-routing",
}
POLICY_FIELDS = {"policy_" + key.replace("-", "_") for key in POLICIES}
MEANINGS = {
    ("lead-permissions", "skip"): "New leads run without permission prompts",
    ("lead-permissions", "ask"): "New leads ask before actions that need permission",
    ("worker-permissions", "skip"): "New workers run without permission prompts",
    ("worker-permissions", "lead"): "New Claude workers ask their lead and Codex workers keep their own prompts",
    ("worker-permissions", "ask"): "New workers ask before actions that need permission",
    ("lead-wake", "off"): "Notices wait until the lead takes a turn",
    ("lead-wake", "unwatched"): "The lead may wake for notices when nobody is watching its pane",
    ("lead-wake", "on"): "The lead may wake for notices even while its pane is watched",
    ("autonomy", "ask"): "Agents follow the project's existing instructions about when to ask",
    ("autonomy", "proceed"): "Agents may make reversible choices within the task's authority",
    ("task-context", "fresh"): "A worker starts a fresh conversation when it claims a new task",
    ("task-context", "keep"): "A worker keeps its current conversation when it claims a new task",
}


def item(item_id, title, body, source, summary=None, changed_at=None, changed_by=None):
    return {
        "id": item_id, "title": title, "summary": summary, "body": body,
        "source": source, "changed_at": changed_at, "changed_by": changed_by,
    }


def clipped(text):
    return text if len(text) <= MAX_TEXT else text[:MAX_TEXT] + "\n\n" + CUT


def read_file(path, limit):
    # Read only bounded regular files. A FIFO or a symlink cannot become an
    # alternate source for public rules.
    flags = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK
    fd = os.open(path, flags)
    try:  # os.fdopen refuses a directory and leaves it open, so the check comes first.
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            raise OSError("rules source is not a regular file")
        with os.fdopen(fd, "rb", closefd=False) as handle:
            data = handle.read(limit + 1)
    finally:
        os.close(fd)
    return data[:limit], len(data) > limit


def read_record(path):
    try:
        data, cut = read_file(path, MAX_RECORD)
        if cut:
            return None, True, True
        record = json.loads(data)
        if not isinstance(record, dict):
            return None, False, True
        return {key: record[key] for key in POLICY_FIELDS if key in record}, False, False
    except FileNotFoundError:
        return None, False, False
    except (OSError, ValueError, RecursionError):
        return None, False, True


def directories(parent, limit, pattern, exclude=()):
    unreadable = False

    def matching(entries):
        nonlocal unreadable
        for entry in entries:
            if entry.name in exclude or not pattern.fullmatch(entry.name):
                continue
            try:
                if entry.is_dir(follow_symlinks=False):
                    yield parent / entry.name
            except OSError:
                unreadable = True

    try:
        fd = os.open(parent, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    except FileNotFoundError:
        return [], False, False
    except OSError:
        return [], False, True
    try:
        with os.scandir(fd) as entries:
            selected = nsmallest(limit + 1, matching(entries))
    except OSError:
        return [], False, True
    finally:
        os.close(fd)
    return selected[:limit], len(selected) > limit, unreadable


def protocol_items(text):
    items = []
    title = None
    lines = []
    fence = ""
    restricted = False

    def append():
        if title is not None:
            items.append(item(f"protocol-{len(items) + 1}", clipped(title),
                              clipped("\n".join(lines).strip()), "TEAM_PROTOCOL.md"))

    for line in text.splitlines():
        if not fence and line.strip() == "<!-- cto-only -->":
            restricted = True
            continue
        if restricted:
            if line.strip() == "<!-- /cto-only -->":
                restricted = False
            continue
        marker = FENCE.match(line)
        heading = HEADING.match(line) if not fence and not marker else None
        if heading:
            append()
            title = re.sub(r"[ \t]+#+[ \t]*$", "", heading[1])
            lines = []
            continue
        if marker:
            marker_text, tail = marker.groups()
            if not fence:
                fence = marker_text
            elif marker_text.startswith(fence) and not tail.strip():
                fence = ""
        lines.append(line)
    append()
    return items


def section(section_id, title, items, cut=False):
    marker = item(f"{section_id}-cut", "More items", CUT, None)
    budget = MAX_SECTION - len(json.dumps(marker)) - 256
    kept = []
    for row in items:
        budget -= len(json.dumps(row)) + 2
        if budget < 0:
            cut = True
            break
        kept.append(row)
    if cut:
        kept.append(marker)
    return {"id": section_id, "title": title, "items": kept}


def raw_policy(record, key):
    value = record.get("policy_" + key.replace("-", "_"))
    if value is False or value is None:
        return ""
    if not isinstance(value, str):
        value = json.dumps(value)
    if "\0" in value or len(value.encode("utf-8", "replace")) > MAX_POLICY_VALUE:
        return None
    return value


def store_backend(project):
    try:
        marker, cut = read_file(project / "store", 16)
    except FileNotFoundError:
        try:
            info = (project / "store.db").lstat()
        except FileNotFoundError:
            return "auto-beads"
        return "auto-native" if stat.S_ISREG(info.st_mode) else "auto-beads"
    if cut or marker.strip() not in (b"native", b"beads"):
        raise ValueError("unreadable store marker")
    return marker.strip().decode("ascii")


def policy_meaning(key, value):
    if key == "team-memory":
        authority = "Only the human can enable it. That team's lead can disable it."
    elif key in HUMAN_ONLY:
        authority = "Only the human can change it."
    else:
        authority = "The lead can change it."
    inline_value = " ".join(value.split())
    meaning = MEANINGS.get((key, value), f"{POLICIES[key]} ({inline_value})")
    return f"{meaning}. {authority}"


class Rules:
    def __init__(self, data_dir, teamctl, protocol):
        self.data_dir = Path(data_dir)
        self.teamctl = teamctl
        self.protocol = protocol
        self.lock = Lock()

    def response(self):
        if not self.lock.acquire(blocking=False):
            return None
        try:
            return json.dumps(self._collect(), allow_nan=False).encode("utf-8")
        finally:
            self.lock.release()

    def _collect(self):
        protocol, protocol_cut = read_file(self.protocol, MAX_PROTOCOL)
        projects, cut, unreadable = directories(self.data_dir / "state", MAX_PROJECTS, PROJECT_NAME)
        policies = []
        written = []
        memories = []
        teams = {}
        teams_remaining = MAX_TEAMS
        memories_cut = cut
        if unreadable:
            policies.append(item("policies-unavailable", "Some projects unavailable",
                                 "The project list could not be read completely.", "Policy"))
        for project in projects:
            try:
                backend = store_backend(project)
            except (OSError, ValueError):
                backend = None
            project_rules, record_cut, policy_unreadable = read_record(project / "policy.json")
            cut |= record_cut
            if policy_unreadable:
                policies.append(item(f"policy-source-unavailable/{project.name}",
                                     f"{project.name} · Project policies unavailable",
                                     "The project policy record could not be read.", f"Policy: {project.name}"))
            named, named_cut, team_list_unreadable = directories(
                project / "teams", MAX_TEAMS, TEAM_NAME, exclude=("default",),
            )
            cut |= named_cut
            if team_list_unreadable:
                policies.append(item(f"teams-unavailable/{project.name}", f"{project.name} · Teams unavailable",
                                     "The team list could not be read completely.", f"Policy: {project.name}"))
            for folder in [project, *named]:
                name = "default" if folder == project else folder.name
                label = f"{project.name} / {name}"
                record, record_cut, metadata_unreadable = read_record(folder / "meta.json")
                cut |= record_cut
                if metadata_unreadable or (record is None and folder != project):
                    policies.append(item(f"metadata-unavailable/{project.name}/{name}",
                                         f"{label} · Team metadata unavailable",
                                         "The team metadata could not be read.", f"Policy: {label}"))
                if record is None:
                    continue
                if not teams_remaining:
                    cut = True
                    break
                if not policy_unreadable:
                    teams.setdefault(project.name, []).append(
                        (project.name, name, project_rules or {}, record, backend)
                    )
                    teams_remaining -= 1
            if len(memories) < MAX_MEMORIES:
                rows, rows_cut = self._memories(project, MAX_MEMORIES - len(memories), backend)
                memories.extend(rows)
                memories_cut |= rows_cut
            else:
                memories_cut = True
        deadline = monotonic() + POLICY_TOTAL_SECONDS
        for project, group in teams.items():
            try:
                timeout = min(POLICY_PROJECT_SECONDS, deadline - monotonic())
                if timeout <= 0:
                    raise TimeoutError
                effective, overrides, values_cut = self._policies(group, timeout)
                policies.extend(effective)
                written.extend(overrides)
                cut |= values_cut
            except (OSError, ValueError, RecursionError, subprocess.SubprocessError) as error:
                message = "Effective policy values could not be read just now."
                if isinstance(error, (TimeoutError, subprocess.TimeoutExpired)):
                    message = "Effective policy values could not be read in time. Reopen Rules to try again."
                policies.append(item(f"policies-unavailable/{project}", f"{project} · Policies unavailable",
                                     message, f"Policy: {project}"))
        return {"sections": [
            section("protocol", "Wolfmux protocol", protocol_items(protocol.decode("utf-8", "replace")), protocol_cut),
            section("policies", "Policies", policies, cut),
            section("team-rules-memories", "Team rules and shared memories", written + memories, cut or memories_cut),
        ]}

    def _policies(self, teams, timeout):
        # Repeated defaults and identical overrides share a single resolution.
        lookups = {}
        fields = []
        cut = False
        start_requests = []
        start_teams = []
        for project, name, project_rules, team_rules, backend in teams:
            for key in POLICIES:
                project_value = raw_policy(project_rules, key)
                team_value = raw_policy(team_rules, key)
                if project_value is None or team_value is None:
                    cut = True
                    continue
                lookup = (key, project_value, team_value, name if key == "branch-template" else "default")
                lookups.setdefault(lookup, len(lookups))
                fields.append((project, name, lookup))
            values = tuple(raw_policy(team_rules, key)
                           for key in ("task-contract", "review-gate", "stop-gate", "clocks", "autonomy"))
            if backend is not None and None not in values:
                start_requests.append(("start", backend, *values))
                start_teams.append((project, name))
            elif None in values:
                cut = True
        if not teams:
            return [], [], cut
        requests = [("policy", *lookup) for lookup in lookups]
        requests.extend(start_requests)
        wire = "\0".join(field for row in requests for field in row) + "\0"
        result = subprocess.run(
            ["env", f"WOLFMUX_DATA={self.data_dir}", self.teamctl, "_map-rules-read"],
            input=wire.encode("utf-8", "replace"), stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL, timeout=timeout, check=True,
        )
        output = result.stdout.decode("utf-8", "replace").split("\0")
        if len(output) != 2 * len(requests) + 1 or output[-1]:
            raise ValueError("invalid rules formatter output")
        answers = list(zip(output[0:-1:2], output[1::2]))

        policies = []
        written = []
        written_ids = set()
        for project, name, lookup in fields:
            key, project_value, team_value, _ = lookup
            scope, value = answers[lookups[lookup]]
            label = f"{project} / {name}"
            policies.append(item(f"policy/{project}/{name}/{key}", f"{label} · {key}",
                                 policy_meaning(key, clipped(value)), f"Policy: {label}", clipped(value)))
            stored = project_value if scope == "project" else team_value
            owner = project if scope == "project" else f"{project}/{name}"
            item_id = f"written/{owner}/{key}"
            if stored and item_id not in written_ids:
                written_ids.add(item_id)
                scope_label = project if scope == "project" else label
                written.append(item(item_id, f"{scope_label} · {key}", clipped(stored),
                                    f"Written policy: {scope_label}"))
        for (project, name), (lead, worker) in zip(start_teams, answers[len(lookups):]):
            if lead or worker:
                body = lead if lead == worker else "\n\n".join(
                    f"{role}\n{text.strip()}" for role, text in (("Lead", lead), ("Worker", worker)) if text
                )
                written.append(item(f"start/{project}/{name}", f"{project} / {name} · Start text",
                                    clipped(body.strip()), "start text"))
        return policies, written, cut

    @staticmethod
    def _memories(project, limit, backend):
        from feed import StoreProblem, _store

        try:
            if backend in (None, "beads"):
                raise StoreProblem("The map reads native stores")
            with _store(project / "store.db") as (db, _):
                deadline = monotonic() + MEMORY_SECONDS
                db.set_progress_handler(lambda: monotonic() >= deadline, MEMORY_PROGRESS_OPS)
                try:
                    rows = db.execute(
                        "SELECT substr(key, 1, ?) AS note_key, substr(text, 1, ?) AS body, "
                        "CASE WHEN typeof(author) = 'text' THEN substr(author, 1, ?) END AS author, "
                        "CASE WHEN typeof(updated_at) = 'text' THEN substr(updated_at, 1, ?) END AS changed_at "
                        "FROM memory WHERE typeof(key) = 'text' AND typeof(text) = 'text' "
                        "ORDER BY updated_at DESC, key LIMIT ?",
                        (MAX_TEXT + 1, MAX_TEXT + 1, MAX_TEXT + 1, MAX_TEXT + 1, limit + 1),
                    ).fetchall()
                finally:
                    db.set_progress_handler(None, 0)
        except (OSError, sqlite3.Error, StoreProblem):
            return [item(f"memory-unavailable/{project.name}", f"{project.name} · Shared memories unavailable",
                         "The native store could not be read.", f"Shared memory: {project.name}")], False
        return [
            item(f"memory/{project.name}/{row['note_key']}", f"{project.name} · {clipped(row['note_key'])}",
                 clipped(row["body"]), f"Shared memory: {project.name}",
                 changed_at=clipped(row["changed_at"]) if row["changed_at"] else None,
                 changed_by=clipped(row["author"]) if row["author"] else None)
            for row in rows[:limit]
        ], len(rows) > limit

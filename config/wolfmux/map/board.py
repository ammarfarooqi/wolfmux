"""The authenticated Map's read-only task board projection."""

from contextlib import ExitStack, contextmanager
from datetime import datetime, timezone
from heapq import merge
from itertools import islice
import json
import re
import sqlite3
from threading import Lock
from urllib.parse import parse_qs

from asks import human_name
from request_card import utc_timestamp
from send import native_store_allowed

PATH = "/api/board"
PAGE_SIZE = 20
STATES = ("open", "in_progress", "blocked", "review", "closed")
_TASK = re.compile(r"t([1-9][0-9]{0,18})")
_QUERY_FIELDS = {"team", "agent", "search", "needs", "page", "task"}


class BoardReads:
    """Keep each data_version on its own read-only connection across HTTP threads."""
    def __init__(self):
        self.lock = Lock()
        self.stores = {}

    def request(self, feed, query):
        with self.lock:
            return _board_request(feed, query, self)

    def close(self):
        with self.lock:
            self.retain([])

    def retain(self, paths):
        for path in self.stores.keys() - set(paths):
            self.stores.pop(path).db.close()

    @contextmanager
    def transaction(self, path):
        from feed import StoreProblem, _require_store, _store_connection

        stat = _require_store(path)
        identity = (stat.st_dev, stat.st_ino)
        slot = self.stores.get(path)
        if slot is not None and slot.identity != identity:
            self.stores.pop(path).db.close()
            slot = None
        if slot is None:
            db = _store_connection(path, check_same_thread=False)
            db.text_factory = lambda raw: raw.decode("utf-8", "replace")
            slot = self.stores[path] = BoardStore(db, identity)
        db = slot.db
        db.execute("BEGIN")
        try:
            version = db.execute("SELECT schema_version FROM meta").fetchone()
            if not version or not isinstance(version[0], int) or version[0] < 1:
                raise StoreProblem("Older store schema")
            # The meta read pins the snapshot. SQLite reports its data version
            # here, even if another connection commits during this request.
            generation = db.execute("PRAGMA data_version").fetchone()[0]
            if slot.generation != generation:
                slot.generation = generation
                slot.counts.clear()
                slot.history = None
            yield slot
        finally:
            db.rollback()


class BoardStore:
    def __init__(self, db, identity):
        self.db = db
        self.identity = identity
        self.generation = None
        self.counts = {}
        self.history = None


def _filters(query):
    if len(query) > 2048:
        raise ValueError
    values = parse_qs(query, keep_blank_values=True, max_num_fields=len(_QUERY_FIELDS))
    if set(values) - _QUERY_FIELDS or any(len(items) != 1 for items in values.values()):
        raise ValueError
    filters = {key: values.get(key, [""])[0] for key in _QUERY_FIELDS}
    if "task" in values and (len(values) != 1 or not filters["task"]):
        raise ValueError
    page = filters["page"] or "1"
    if not re.fullmatch(r"[1-9][0-9]{0,7}", page) or filters["needs"] not in ("", "1"):
        raise ValueError
    if len(filters["search"]) > 100:
        raise ValueError
    filters["page"] = int(page)
    return filters


def _directory(snapshot):
    return [
        {"id": team["id"], "name": team["name"], "project": project["id"],
         "agents": [{"id": agent["id"], "role": agent["role"]} for agent in team["agents"]]}
        for project in snapshot["projects"] for team in project["teams"]
    ]


def _team_role(address):
    if not address:
        return None, None
    team, separator, role = address.partition(".")
    return (team, role) if separator else ("default", team)


def _since(value):
    utc = utc_timestamp(value)
    return value if utc else None


class ProjectBoard:
    def __init__(self, store, project, filters, blocked, observed_at):
        from feed import TEXT_LIMIT, _table_fields, _timestamp

        self.store = store
        db = self.db = store.db
        self.project = project["id"]
        self.teams = {team["name"]: team for team in project["teams"]}
        self.agents = {agent["id"]: agent for team in self.teams.values() for agent in team["agents"]}
        self.blocked = blocked
        self.filters = filters
        self.observed_at = _timestamp(observed_at)
        fields = _table_fields(db, "task")
        event_fields = _table_fields(db, "event")
        self.questions_known = {"msg_id", "task_id", "recipient", "state", "answer_msg_id"} <= _table_fields(db, "ask")
        self.dependencies_known = {"task_id", "blocker_id"} <= _table_fields(db, "task_dep")
        self.human = human_name()
        self.card_approvals = {}
        # Approval files identify an agent. Display its approval alongside its only
        # in-progress card, with agent-level wording. Ambiguous approvals stay at agent level.
        approvals = {key: _since(agent["approval"]["since"]) for key, agent in self.agents.items()
                     if agent.get("approval") and agent.get("state") == "running"}
        assigned = {}
        if approvals:
            active = db.execute("""
                SELECT assignee, MIN(id) AS id FROM task WHERE status = 'in_progress'
                GROUP BY assignee HAVING COUNT(*) = 1
            """)
            for row in active:
                team, role = _team_role(row["assignee"])
                agent = f"{self.project}/{team}/{role}"
                since = approvals.get(agent)
                if since:
                    self.card_approvals[row["id"]] = since
                    assigned[agent] = f'{self.project}/t{row["id"]}'
        self.agent_approvals = [
            {"agent": agent, "since": since, "task": assigned.get(agent)}
            for agent, since in approvals.items() if since and self._in_scope(agent.rsplit("/", 1)[0], agent)
        ]
        since_sql = "status_since" if "status_since" in fields else "NULL"
        failed_sql = "failed" if "failed" in fields else "NULL"
        class_sql = """(SELECT CASE WHEN json_valid(e.detail) THEN json_extract(e.detail, '$.class') END
                        FROM event e WHERE e.kind = 'task_create' AND e.ref = 't' || task.id LIMIT 1)"""
        if not {"kind", "ref", "detail"} <= event_fields:
            class_sql = "NULL"
        question_sql = """EXISTS (SELECT 1 FROM ask WHERE task_id = task.id AND recipient = ?
                             AND state = 'open' AND answer_msg_id IS NULL)""" if self.questions_known else "0"
        self.search = tuple(filters["search"].casefold().split())
        self.query_key = (filters["team"], filters["agent"], self.search, self.human,
                          tuple(sorted(self.card_approvals)))
        self.filter_sql = "board_search(assignee, id, title, priority)" if filters["team"] or filters["agent"] or self.search else "1"
        self.base = f"""
            WITH board_tasks AS (
                SELECT id, substr(title, 1, {TEXT_LIMIT}) AS title, length(title) > {TEXT_LIMIT} AS title_truncated,
                       status, priority, assignee, NULLIF({since_sql}, '') AS since,
                       {failed_sql} AS failed, {class_sql} AS task_class,
                       ({question_sql} OR board_approval(id)) AS needs_me
                FROM task WHERE status IN ('open', 'in_progress', 'blocked', 'review', 'closed')
            )
        """
        self.base_args = [self.human] if self.questions_known else []
        db.create_function("board_search", 4, self._matches, deterministic=True)
        db.create_function("board_approval", 1, lambda task: task in self.card_approvals, deterministic=True)

    def _in_scope(self, team, agent):
        return self.filters["team"] in ("", team) and self.filters["agent"] in ("", agent)

    def _matches(self, address, identifier, title, priority):
        team, role = _team_role(address)
        team_id = f"{self.project}/{team}"
        if not self._in_scope(team_id, f"{team_id}/{role}"):
            return False
        text = f"t{identifier} {title} {self.project} {team or ''} {role or ''} P{priority}".casefold()
        return all(word in text for word in self.search)

    def counts(self):
        key = self.query_key
        if key not in self.store.counts:
            if len(self.store.counts) >= 24:
                self.store.counts.pop(next(iter(self.store.counts)))
            self.store.counts[key] = self._count_rows()
        return self.store.counts[key]

    def _count_rows(self):
        return self.db.execute(self.base + f"""
            SELECT status, COUNT(*) AS total, SUM(needs_me) AS needs FROM board_tasks
            WHERE {self.filter_sql} GROUP BY status
        """, self.base_args).fetchall()

    def rows(self, status, limit=None):
        predicate = "status = 'closed'" if status == "done" else "status <> 'closed'"
        # The native status clock stores UTC seconds. It can be absent on
        # older stores. Do not convert timestamps inside the history sort.
        order = "since DESC NULLS LAST, id DESC" if status == "done" else "priority, id"
        limit_sql = "LIMIT ?" if limit is not None else ""
        limit_args = [limit] if limit is not None else []
        wanted = bool(self.filters["needs"])
        history_key = (self.query_key, wanted, limit)
        if status == "done" and self.store.history and self.store.history[0] == history_key:
            return self.store.history[1]
        rows = self.db.execute(self.base + f"""
            SELECT * FROM board_tasks WHERE {predicate}
                AND {self.filter_sql} AND (NOT ? OR needs_me)
            ORDER BY {order} {limit_sql}
        """, [*self.base_args, wanted, *limit_args]).fetchall()
        if status == "done" and limit is not None and limit <= PAGE_SIZE * 5:
            self.store.history = history_key, rows
        return rows

    def find(self, identifier):
        return self.db.execute(self.base + "SELECT * FROM board_tasks WHERE id = ?",
                               [*self.base_args, identifier]).fetchone()

    def relations(self, rows):
        identifiers = [row["id"] for row in rows]
        relations = {identifier: ([], []) for identifier in identifiers}
        sources = []
        args = [json.dumps(identifiers)]
        if self.dependencies_known:
            sources.append("""
                SELECT selected.task_id, 'blocker' AS kind, b.id AS id, NULL AS since
                FROM selected JOIN task_dep d USING(task_id) JOIN task b ON b.id = d.blocker_id
                WHERE b.status <> 'closed'
            """)
        if self.questions_known:
            sources.append("""
                SELECT selected.task_id, 'question' AS kind, ask.msg_id AS id, msg.created_at AS since
                FROM selected JOIN ask USING(task_id) LEFT JOIN msg ON msg.id = ask.msg_id
                WHERE ask.recipient = ? AND ask.state = 'open' AND ask.answer_msg_id IS NULL
            """)
            args.append(self.human)
        if not identifiers or not sources:
            return relations
        query = "WITH selected(task_id) AS (SELECT value FROM json_each(?)) " + " UNION ALL ".join(sources)
        for row in self.db.execute(query + " ORDER BY task_id, kind, id", args):
            blockers, questions = relations[row["task_id"]]
            if row["kind"] == "blocker":
                blockers.append(f't{row["id"]}')
            else:
                questions.append({"id": f'm{row["id"]}', "since": _since(row["since"])})
        return relations

    def card(self, row, relations):
        from feed import _timestamp

        identifier = row["id"]
        task_id = f"t{identifier}"
        team, role = _team_role(row["assignee"])
        team_id = f"{self.project}/{team}"
        agent_id = f"{team_id}/{role}"
        blockers, questions = relations[identifier]
        since = _since(row["since"])
        age = self.observed_at - _timestamp(since) if since else -1
        return {
            "key": f"{self.project}/{task_id}", "id": task_id, "project": self.project,
            "team": team_id if team in self.teams else None, "team_name": team,
            "agent": agent_id if agent_id in self.agents else None, "role": role,
            "title": row["title"], "title_truncated": bool(row["title_truncated"]),
            "status": row["status"], "since": since, "priority": row["priority"],
            "age_seconds": int(age) if age >= 0 else None,
            "class": row["task_class"][:200] if isinstance(row["task_class"], str) else None,
            "failed": bool(row["failed"]) if row["status"] == "closed" and row["failed"] is not None else None,
            "blockers": blockers if self.dependencies_known else None,
            "questions": questions if self.questions_known else None, "approval_since": self.card_approvals.get(identifier),
            "block_reason": self.blocked.get((self.project, task_id, row["since"])) if row["status"] == "blocked" else None,
        }

def _counts(projects, personal):
    counts = dict.fromkeys(STATES, 0)
    needs = 0
    for _, rows, _, _ in projects.values():
        for row in rows:
            counts[row["status"]] += row["needs"] if personal else row["total"]
            needs += row["needs"]
    return counts, needs


def _page(total, requested):
    pages = max(1, (total + PAGE_SIZE - 1) // PAGE_SIZE)
    return min(requested, pages), pages


def _ordered_done(key, rows):
    return ((row["since"] or "", key, row["id"], row) for row in rows)


def _read_board(reads, stores, snapshot, filters, directory, blocked, observed_at):
    from feed import StoreProblem

    projects = {}
    unavailable = []
    with ExitStack() as stack:
        for project in snapshot["projects"]:
            key = project["id"]
            if (filters["team"] or filters["agent"]) and key != (filters["team"] or filters["agent"]).split("/")[0]:
                continue
            try:
                path = stores.get(key)
                if path is None or not native_store_allowed(path.parent):
                    raise StoreProblem
                store = stack.enter_context(reads.transaction(path))
                board = ProjectBoard(store, project, filters, blocked, observed_at)
                rows = board.counts()
                active = board.rows("active")
            except (OSError, sqlite3.Error, StoreProblem, ValueError):
                unavailable.append(key)
                continue
            projects[key] = board, rows, active, []

        counts, _ = _counts(projects, filters["needs"])
        upper_page, _ = _page(counts["closed"], filters["page"])
        for key, (board, totals, active, _) in list(projects.items()):
            try:
                done = board.rows("done", upper_page * PAGE_SIZE)
            except (OSError, sqlite3.Error, ValueError):
                unavailable.append(key)
                del projects[key]
            else:
                projects[key] = board, totals, active, done

        while True:
            counts, needs = _counts(projects, filters["needs"])
            page, pages = _page(counts["closed"], filters["page"])
            offset = (page - 1) * PAGE_SIZE
            ordered = merge(*(_ordered_done(key, entry[3]) for key, entry in projects.items()),
                            reverse=True, key=lambda item: item[:3])
            done_page = list(islice(ordered, offset, offset + PAGE_SIZE))
            shown_done = {key: [] for key in projects}
            for _, key, _, row in done_page:
                shown_done[key].append(row)
            tasks = []
            history = {}
            approvals = []
            problems = []
            for key, (board, _, active, _) in projects.items():
                try:
                    relations = board.relations([*active, *shown_done[key]])
                    cards = [board.card(row, relations) for row in active]
                    closed = {row["id"]: board.card(row, relations) for row in shown_done[key]}
                except (OSError, sqlite3.Error, ValueError):
                    problems.append(key)
                    continue
                tasks.extend(cards)
                history[key] = closed
                approvals.extend(board.agent_approvals)
            if not problems:
                tasks.extend(history[key][identifier] for _, key, identifier, _ in done_page)
                break
            for key in problems:
                del projects[key]
            unavailable.extend(problems)
    return 200, {"tasks": tasks, "counts": counts, "needs_me": needs, "directory": directory,
                 "agent_approvals": approvals,
                 "done": {"page": page, "pages": pages, "size": PAGE_SIZE},
                 "unavailable": unavailable, "map_at": snapshot["at"],
                 "at": observed_at}


def _board_request(feed, query, reads):
    from feed import StoreProblem

    try:
        filters = _filters(query)
    except ValueError:
        return 400, {"error": "Invalid board request."}
    snapshot = feed.snapshot()
    stores = feed.project_stores()
    reads.retain(stores.values())
    observed_at = datetime.now(timezone.utc).isoformat(timespec="milliseconds")
    blocked = {(item["project"], item["task"], item["since"]): item["why"] or None
               for item in snapshot.get("blocked", []) if item["since"]}
    if filters["task"]:
        project_id, _, task = filters["task"].partition("/")
        task_id = _TASK.fullmatch(task)
        project = next((item for item in snapshot["projects"] if item["id"] == project_id), None)
        if not project or not task_id or int(task_id[1]) >= 2 ** 63:
            return 404, {"error": "Task unavailable."}
        try:
            path = stores.get(project_id)
            if path is None or not native_store_allowed(path.parent):
                raise StoreProblem
            with reads.transaction(path) as store:
                board = ProjectBoard(store, project, filters, blocked, observed_at)
                row = board.find(int(task_id[1]))
                if row is not None:
                    return 200, {"task": board.card(row, board.relations([row])),
                                 "at": observed_at, "map_at": snapshot["at"]}
        except (OSError, sqlite3.Error, StoreProblem, ValueError):
            return 503, {"error": "Task temporarily unavailable."}
        return 404, {"error": "Task unavailable."}
    directory = _directory(snapshot)
    team = filters["team"]
    if team and not any(entry["id"] == team for entry in directory):
        return 404, {"error": "Team unavailable."}
    agent = filters["agent"]
    if agent and not any(member["id"] == agent for entry in directory if not team or entry["id"] == team
                         for member in entry["agents"]):
        return 404, {"error": "Agent unavailable."}
    return _read_board(reads, stores, snapshot, filters, directory, blocked, observed_at)

#!/bin/bash
# map-confirm.sh — teamctl map confirm: a list prepared on the map runs only after a person typed the
# word on their own terminal. Everything here is made up: projects, stores, and a pseudo-terminal in
# place of the person. The proof itself says no in this suite, so a COPY of the tree says yes
# (as in tests/tasks.sh); the refusals use the real one.
set -u

# bash tests/map-confirm.sh [lists|answers|right|proof|split]: one part, or all side by side, each in its own folder.
REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
case "${1:-}" in
  lists | answers | right | proof | split) PART="$1" ;;
  "")
    logs="$(mktemp -d "${TMPDIR:-/tmp}/wolfmux-map-confirm-logs.XXXXXX")" || exit 1
    trap '/bin/rm -rf "$logs"' EXIT
    /bin/bash "$0" lists >"$logs/lists" 2>&1 &
    lists=$!
    /bin/bash "$0" answers >"$logs/answers" 2>&1 &
    answers=$!
    /bin/bash "$0" right >"$logs/right" 2>&1 &
    right=$!
    /bin/bash "$0" proof >"$logs/proof" 2>&1 &
    proof=$!
    /bin/bash "$0" split >"$logs/split" 2>&1 &
    split=$!
    rc=0
    wait "$lists" || rc=1
    wait "$answers" || rc=1
    wait "$right" || rc=1
    wait "$proof" || rc=1
    wait "$split" || rc=1
    /bin/cat "$logs/lists" "$logs/answers" "$logs/right" "$logs/proof" "$logs/split"
    exit "$rc"
    ;;
  *) echo "usage: map-confirm.sh [lists|answers|right|proof|split]" >&2; exit 64 ;;
esac
# A short path: the name of the map's socket has at most 103 characters.
WORK="$(mktemp -d /tmp/map-confirm.XXXXXX)" || exit 1
WORK="$(cd "$WORK" && pwd -P)"
trap '/bin/rm -rf "$WORK"' EXIT
export WOLFMUX_DATA="$WORK/data" WOLFMUX_PROVIDERS="" WOLFMUX_TMUX_SOCKET="wolfmux-map-confirm-$$"
unset WOLFMUX_ROOT TEAM_ROLE BEADS_ACTOR WOLFMUX_IDENTITY WOLFMUX_TEAM WOLFMUX_TEAM_ARG WOLFMUX_STORE \
  WOLFMUX_HUMAN WOLFMUX_IN_CHECK WOLFMUX_NOTIFY TMUX TMUX_PANE BASH_ENV ENV

TREE="$WORK/tree"
/bin/mkdir -p "$TREE"
# Without the Mac app's build folder: it is not in the repository and can be large.
tar -C "$REPO" --exclude config/wolfmux/map/app/build -cf - bin config | tar -C "$TREE" -xf - || exit 1
printf '\noperator_is_human() { return 0; }\noperator_is_human_reader() { return 0; }\noperator_refuse_in_check() { return 0; }\noperator_in_check_run() { return 1; }\n' >>"$TREE/config/wolfmux/lib/operator.sh"

# store-do <project> <function> <args...> — one store call on a made-up project
cat >"$WORK/store-do" <<'SH'
#!/bin/bash
set -u
for module in provider-env common registry tmuxctl worktree beads policy approvals agents store; do
  . "$WOLFMUX_HOME/lib/$module.sh"
done
ROOT="$1"
shift
PROJECT_KEY="$(project_key "$ROOT")"
PROJECT_STATE="$WOLFMUX_DATA/state/$PROJECT_KEY"
if [ "$1" = new ]; then
  /bin/mkdir -p "$ROOT" "$PROJECT_STATE"
  git -C "$ROOT" init -q -b main
  "$JQ_BIN" -n --arg r "$ROOT" '{root: $r}' >"$PROJECT_STATE/meta.json"
  store_set_kind native
  store_ensure
  printf '%s\n' "$PROJECT_KEY"
  exit
fi
"$@"
SH
/bin/chmod +x "$WORK/store-do"

cat >"$WORK/base.py" <<'PY'
from datetime import datetime, timedelta, timezone
import json
import os
from pathlib import Path
import pty
import re
import select
import shutil
import signal
import sqlite3
import subprocess
import sys
import time

repo, work, tree = map(Path, sys.argv[1:])
sys.path.insert(1, str(repo / "tests/map"))
import process_table

# The real ps, but for a sandbox where it cannot start: there the copy of the library asks the stand-in.
PS = process_table.program(work)
if PS != process_table.PS:
    process_table.into(tree / "config/wolfmux", PS)
    confirming = tree / "config/wolfmux/map/confirm.py"
    named = f'\nPS = "{process_table.PS}"\n'
    assert confirming.read_text().count(named) == 1
    confirming.write_text(confirming.read_text().replace(named, f"\nPS = {PS!r}\n"))
data = work / "data"
folder = data / "map/commands"
home = repo / "config/wolfmux"
failed = 0
serial = 0


def check(name, condition, detail=""):
    global failed
    print(f"  {'pass' if condition else 'FAIL'}  {name}")
    if not condition:
        failed += 1
        print(f"        {str(detail)[-1500:]}")


def store(root, *arguments):
    done = subprocess.run([work / "store-do", root, *arguments], env={**os.environ, "WOLFMUX_HOME": str(home)},
                          capture_output=True, text=True)
    assert done.returncode == 0, (arguments, done.stderr)
    return done.stdout.strip()


def rows(root, query, *values):
    db = sqlite3.connect(data / "state" / keys[root] / "store.db")
    try:
        return db.execute(query, values).fetchall()
    finally:
        db.close()


def dump(root):
    db = sqlite3.connect(data / "state" / keys[root] / "store.db")
    try:
        return "\n".join(db.iterdump())
    finally:
        db.close()


def block(root, task, why="which font?"):
    store(root, "store_task_status", task, "blocked")
    store(root, "store_task_note", task, "fe", why)


def blocked(root, title="Fix the login form", why="which font?", assignee="fe"):
    task = store(root, "store_task_create", "lead", assignee, "2", title, "x")
    block(root, task, why)
    return task


def status(root, task):
    return rows(root, "SELECT status FROM task WHERE id = ?", int(task[1:]))[0][0]


def item(root, task, reason="Use Inter.", team="default", role="fe", **other):
    mark = rows(root, "SELECT MAX(rowid) FROM event WHERE kind='status' AND ref=?"
                      " AND json_extract(detail,'$.to')='blocked'", task)[0][0]
    return {"agent": f"{keys[root]}/{team}/{role}", "root": str(root), "project": keys[root], "team": team,
            "role": role, "task": task, "mark": mark, "reason": reason, "title": "FROM THE FILE", "why": "",
            "since": "", "agent_running": True, **other}


def stamp(seconds=0):
    return (datetime.now(timezone.utc) + timedelta(seconds=seconds)).strftime("%Y-%m-%dT%H:%M:%SZ")


def prepare(*items, raw=None, mode=0o600, **other):
    global serial
    serial += 1
    list_id = f"list-{serial:020d}"
    content = {"v": 1, "id": list_id, "kind": "unblock", "check": "4821", "created": stamp(), "expires": stamp(600),
               "items": [{"n": n, **entry} for n, entry in enumerate(items)], **other}
    path = folder / f"{list_id}.json"
    path.write_text(json.dumps(content, ensure_ascii=other.get("kind") != "answer") if raw is None else raw, encoding="utf-8")
    path.chmod(mode)
    return list_id


def result(list_id):
    path = folder / f"{list_id}.result.json"
    return json.loads(path.read_text()) if path.exists() else None


def states(list_id):
    return [entry["state"] for entry in result(list_id)["items"]]


def environment(where=tree, **other):
    return {**os.environ, "WOLFMUX_HOME": str(where / "config/wolfmux"), "WOLFMUX_BIN_DIR": str(where / "bin"),
            "TERM": "xterm", **other}


class Terminal:
    """teamctl map confirm on a pseudo-terminal of its own."""

    def __init__(self, *, once=True, env=None):
        self.output = ""
        self.pid, self.fd = pty.fork()
        if self.pid == 0:
            # an exec keeps an ignored signal: Python ignores SIGPIPE, a background job SIGINT
            signal.signal(signal.SIGPIPE, signal.SIG_DFL)
            signal.signal(signal.SIGINT, signal.SIG_DFL)
            command = str(tree / "bin/teamctl")
            os.execve(command, [command, "map", "confirm", *(["--once"] if once else [])], env or environment())

    def read(self, pattern, seconds=30):
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            found = re.search(pattern, self.output)
            if found:
                return found
            if select.select([self.fd], [], [], 0.2)[0]:
                try:
                    part = os.read(self.fd, 65536)
                except OSError:
                    part = b""
                if not part:
                    return re.search(pattern, self.output)
                self.output += part.decode("utf-8", "replace").replace("\r\n", "\n")
        return None

    def write(self, text):
        os.write(self.fd, text.encode())

    def word(self):
        found = self.read(r"type this word: ([a-z]{6})\n> ")
        assert found, self.output
        return found[1]

    def end(self):
        self.read(r"(?!)")
        os.close(self.fd)
        return os.waitstatus_to_exitcode(os.waitpid(self.pid, 0)[1])


def confirm(answer=None):
    terminal = Terminal()
    word = terminal.word()
    terminal.write(f"{word if answer is None else answer}\n" if answer != "\x04" else answer)
    return terminal.end(), terminal.output


def refused():
    terminal = Terminal()
    return terminal.end(), terminal.output


web, api = work / "web", work / "api"
keys = {}
for project in (web, api):
    keys[project] = store(project, "new")
folder.mkdir(parents=True)
for private in (folder.parent, folder):  # As the map makes them.
    private.chmod(0o700)

PY

cat >"$WORK/lists.py" <<'PY'
print("== the proof")
task = blocked(web)
waiting = prepare(item(web, task))
before = dump(web)
for name, env in (
    ("no terminal at all", {}),
    ("the environment of an agent", {"TEAM_ROLE": "lead", "BEADS_ACTOR": "human", "TMUX_PANE": "%1"}),
):
    done = subprocess.run([repo / "bin/teamctl", "map", "confirm", "--once"], env=environment(repo, **env),
                          stdin=subprocess.DEVNULL, capture_output=True, text=True, start_new_session=True, timeout=60)
    check(f"{name}: 77, the list and the store are untouched",
          done.returncode == 77 and dump(web) == before and os.listdir(folder) == [f"{waiting}.json"], done)
done = subprocess.run([tree / "bin/teamctl", "map", "confirm", "--once"], env=environment(), input="abcdef\n",
                      capture_output=True, text=True, timeout=60)
check("a pipe on standard input: 77 before a list is read", done.returncode == 77 and
      os.listdir(folder) == [f"{waiting}.json"] and dump(web) == before, done)

print("== one list")
other = blocked(api, "Same number", "which API?")
check("two projects hold the same task id", other == task)
(folder / f"{waiting}.json").unlink()
listed = prepare(item(web, task, "-- `id` $(touch x) \"it's\"\nUse Inter."))
code, output = confirm()
check("the word runs it: exit 0, in_progress, the list is finished",
      code == 0 and status(web, task) == "in_progress" and result(listed)["state"] == "finished" and
      states(listed) == ["done"], output)
check("the terminal shows the check number, the title and the reason of the block from the store, not of the file",
      "check number 4821" in output and '"Fix the login form"' in output and '"which font?"' in output and
      "FROM THE FILE" not in output, output)
check("the reason arrives word for word, from human, by way of the map",
      rows(web, "SELECT actor, detail ->> '$.why', detail ->> '$.via' FROM event WHERE kind='task_unblock'") ==
      [("human", "-- `id` $(touch x) \"it's\"\nUse Inter.", "map")])
check("the same task id in the other project is untouched", status(api, other) == "blocked")
check("the taken file is gone, the result is private", not (folder / f"{listed}.taken").exists() and
      (folder / f"{listed}.result.json").stat().st_mode & 0o777 == 0o600)

print("== a project with a long name")
wide = work / ("u" * 58)
keys[wide] = store(wide, "new")
task = blocked(wide, "Long name")
listed = prepare(item(wide, task))
code, output = confirm()
check("a task of a project whose key has 65 characters is unblocked", len(keys[wide]) == 65 and code == 0 and
      status(wide, task) == "in_progress" and states(listed) == ["done"], output)

print("== no word, nothing runs")
task = blocked(web, "Second")
for name, answer in (("a wrong word", "yes"), ("an empty line", ""), ("end of input", "\x04")):
    before = dump(web)
    listed = prepare(item(web, task))
    code, output = confirm(answer=answer)
    check(f"{name}: exit 1, refused, not_run, the store unchanged", code == 1 and dump(web) == before and
          result(listed)["state"] == "refused" and states(listed) == ["not_run"] and
          not (folder / f"{listed}.taken").exists(), output)
listed = prepare(item(web, task))
terminal = Terminal()
terminal.word()
time.sleep(0.5)  # bash 3.2 misses a Ctrl-C in the instant between the question and its read
terminal.write("\x03")
code = terminal.end()
check("Ctrl-C at the word: exit 130, refused, the store unchanged", code == 130 and dump(web) == before and
      result(listed)["state"] == "refused", (code, terminal.output, result(listed)))

print("== a terminal that dies")
listed = prepare(item(web, task))
terminal = Terminal()
terminal.word()
seen = result(listed)
started = subprocess.run([PS, "-o", "lstart=", "-p", str(seen["pid"])], capture_output=True, text=True,
                         env={**os.environ, "LC_ALL": "C", "TZ": "UTC"}).stdout.strip()
check("before the word the result says taken, with the process and its start", seen["state"] == "taken" and
      seen["pid"] == terminal.pid and seen["pid_start"] == started and states(listed) == ["waiting"], seen)
second = Terminal()
check("a second terminal does not get the taken list", second.read("type this word", 4) is None, second.output)
os.kill(second.pid, signal.SIGKILL)
second.end()
os.kill(terminal.pid, signal.SIGKILL)
terminal.end()
check("killed before the word: taken stays, nothing ran", (folder / f"{listed}.taken").exists() and
      result(listed)["state"] == "taken" and dump(web) == before)
slow = work / "slow"
shutil.copytree(tree, slow)
(slow / "bin/teamctl").rename(slow / "bin/real")
(slow / "bin/teamctl").write_text('#!/bin/bash\n[ "$1" = unblock ] && { : >"$WOLFMUX_DATA/started"; sleep 20; }\nexit 1\n')
(slow / "bin/teamctl").chmod(0o755)
listed = prepare(item(web, task), item(api, other))
plan = subprocess.run(["python3", "-B", tree / "config/wolfmux/map/confirm.py", "take", data, listed, str(os.getpid())],
                      capture_output=True, text=True, check=True).stdout.split("\n", 1)
check("take prints how many will run", plan[0] == "2", plan)
runner = subprocess.Popen(["python3", "-B", tree / "config/wolfmux/map/confirm.py", "run", data, slow / "bin/teamctl"],
                          stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, start_new_session=True)
runner.stdin.write(plan[1].encode())
runner.stdin.close()
for _ in range(100):
    if (data / "started").exists():
        break
    time.sleep(0.1)
os.killpg(runner.pid, signal.SIGKILL)
runner.wait()
check("killed during an item: that one is unknown, the next still waiting, nothing says done",
      states(listed) == ["unknown", "waiting"] and result(listed)["state"] == "taken", result(listed))

print("== the store changed after Prepare")
closed, again, moved, fine = (blocked(web, name) for name in ("Closed", "Again", "Moved", "Fine"))
listed = prepare(*(item(web, name) for name in (closed, again, moved, fine)))
store(web, "store_task_close", closed, "done", "", "lead", "force")
store(web, "store_task_status", again, "in_progress")
block(web, again, "a new question")
db = sqlite3.connect(data / "state" / keys[web] / "store.db")
db.execute("UPDATE task SET assignee='qa' WHERE id=?", (int(moved[1:]),))
db.commit()
db.close()
code, output = confirm()
check("closed, blocked again, given to somebody else: skipped and said so; the good one runs", code == 0 and
      states(listed) == ["skipped"] * 3 + ["done"] and [e["code"] for e in result(listed)["items"]] == [64, 65, 64, 0] and
      [status(web, name) for name in (closed, again, moved, fine)] == ["closed", "blocked", "blocked", "in_progress"] and
      output.count("will be skipped") == 3 and "unblock 1 task as you" in output, output)
late, steady = blocked(web, "Late"), blocked(web, "Steady")
listed = prepare(item(web, late), item(web, steady))
terminal = Terminal()
word = terminal.word()
store(web, "store_task_close", late, "done", "", "lead", "force")
terminal.write(word + "\n")
code = terminal.end()
check("closed between the list and the word: stays closed, the next one runs", code == 0 and
      states(listed) == ["skipped", "done"] and status(web, late) == "closed", terminal.output)
listed = prepare(item(web, closed, mark=1), item(web, late, mark=1))
code, output = refused()
check("nothing left to run: no word is asked", code == 0 and "type this word" not in output and
      states(listed) == ["skipped", "skipped"] and result(listed)["state"] == "finished", output)

print("== one of three fails")
one, three = blocked(web, "One"), blocked(web, "Three")
db = sqlite3.connect(data / "state" / keys[api] / "store.db")
db.execute("CREATE TRIGGER broken BEFORE INSERT ON msg BEGIN SELECT RAISE(ABORT, 'no'); END")
db.commit()
db.close()
listed = prepare(item(web, one), item(api, other), item(web, three))
code, output = confirm()
check("the message cannot be stored: that task stays blocked and failed, the others are done", code == 1 and
      states(listed) == ["done", "failed", "done"] and status(api, other) == "blocked" and
      status(web, one) == status(web, three) == "in_progress", (output, result(listed)))

print("== text from agents")
nasty = blocked(web, "Login\x1b[2K\x1b[1A \u202eevil\r\u2028x", "line one\nline two \x9b31m" + " " * 200 + "2. fake")
listed = prepare(item(web, nasty, "First\nSecond"))
code, output = confirm()
shown = output.split("From the map", 1)[1].split("Confirm only", 1)[0]
check("escape codes and direction characters are visible, none reaches the terminal", code == 0 and
      not re.search(r"[\x00-\x09\x0b-\x1f\x7f-\x9f\u202e\u2028]", shown) and "\\u{1b}[2K" in shown and
      "\\u{202e}" in shown and "\\u{9b}" in shown, repr(shown))
check("a further line of such text stands behind a bar, so it cannot pass as one of ours",
      all(re.match(r"\s*\d+\. \S+ / |    (blocked since|unblock with:) |      \| ", line)
          for line in shown.strip().split("\n")[1:]) and not re.search(r"^ ?2\. fake", shown, re.M), shown)
check("the store keeps the title as it was",
      rows(web, "SELECT title FROM task WHERE id=?", int(nasty[1:]))[0][0].startswith("Login\x1b[2K"))

sys.path.insert(0, str(home / "map"))
import confirm as helper
marks = "\u302e\U00016ff0\u1baa\U0001d165\u0301"
lines = helper.wrapped("    ", marks * 60 + "2. fake", 80).split("\n")
check("marks that a terminal may draw wide cannot push text past the edge",
      len(lines) > 1 and all(line.startswith("      | ") for line in lines[1:]) and
      all(sum(2 if c in "\u302e\U00016ff0" else 1 for c in line) <= 80 for line in lines), lines)
notes = "fe 2026-01-01T10:00:00Z: old\nfe 2026-01-02T10:00:00Z: real\nfe 2026-01-01T09:00:00Z: fake\nqa 2026-01-03T10:00:00Z: later"
check("the reason starts at the block, and nothing after it is hidden",
      helper.blocked_reason(notes, "2026-01-02T10:00:00Z").startswith("real\nfe ") and
      helper.blocked_reason(notes, "2026-01-02T10:00:00Z").endswith("later") and
      helper.blocked_reason(notes, "2026-02-01T10:00:00Z") == "")

print("== a list file that is not one of ours")
task = blocked(web, "Guarded")
good = item(web, task)
before = dump(web)
unknown = work / "unknown"
unknown.mkdir()
cases = {
    "not JSON": lambda: prepare(raw="{"),
    "a key twice": lambda: prepare(raw='{"v":1,"v":1}'),
    "another field in the list": lambda: prepare(good, command="rm"),
    "another field in an item": lambda: prepare({**good, "sender": "lead"}),
    "a missing field": lambda: prepare({k: v for k, v in good.items() if k != "mark"}),
    "n out of order": lambda: prepare({**good, "n": 1}),
    "a mark that is true": lambda: prepare({**good, "mark": True}),
    "an id that is not its name": lambda: prepare(good, id="x" * 22),
    "a task id with an option": lambda: prepare({**good, "task": "--task"}),
    "the same task twice": lambda: prepare(good, good),
    "21 tasks": lambda: prepare(*[good] * 21),
    "no task": lambda: prepare(),
    "an empty reason": lambda: prepare({**good, "reason": " \n"}),
    "a reason of 1001 characters": lambda: prepare({**good, "reason": "x" * 1001}),
    "a reason with an escape code": lambda: prepare({**good, "reason": "a\x1b[2Kb"}),
    "a reason with a direction character": lambda: prepare({**good, "reason": "a\u202eb"}),
    "a life of an hour": lambda: prepare(good, expires=stamp(3600)),
    "a list from the future": lambda: prepare(good, created=stamp(3600), expires=stamp(3700)),
    "a list of the year 9999": lambda: prepare(good, created="9999-12-31T23:59:59Z", expires="9999-12-31T23:59:59Z"),
    "a project folder that is not text": lambda: prepare({**good, "root": "/\ud800"}),
    "a file of 1 MB": lambda: prepare(good, raw=" " * 1024 * 1024),
    "a file others may read": lambda: prepare(good, mode=0o644),
    "an agent id of another project": lambda: prepare({**good, "agent": f"{keys[api]}/default/fe"}),
}
for name, make in cases.items():
    listed = make()
    code, output = refused()
    check(f"{name}: refused, no word asked, the store unchanged", code == 1 and "cannot be used" in output and
          "type this word" not in output and dump(web) == before and
          not [n for n in os.listdir(folder) if n in (f"{listed}.json", f"{listed}.taken")], output)
for name, link in (("a symbolic link", os.symlink), ("a second hard link", os.link)):
    listed = prepare(good)
    (folder / f"{listed}.json").rename(work / "elsewhere.json")
    link(work / "elsewhere.json", folder / f"{listed}.json")
    code, output = refused()
    check(f"{name}: refused, the other file stays", code == 1 and "not a plain file" in output and
          (work / "elsewhere.json").exists() and dump(web) == before, output)
    (work / "elsewhere.json").unlink()
listed = prepare(good)
(folder / f"{listed}.json").unlink()
(folder / f"{listed}.json").mkdir(mode=0o600)
code, output = refused()
check("a directory: refused, not a broken command", code == 1 and "not a plain file" in output and
      "broke" not in output and dump(web) == before, output)
(folder / f"{listed}.taken").rmdir()
key = store(unknown, "eval", 'printf "%s" "$PROJECT_KEY"')
listed = prepare({**good, "root": str(unknown), "project": key, "agent": f"{key}/default/fe"})
code, output = refused()
check("a project this data folder does not know: refused", code == 1 and result(listed)["state"] == "refused" and
      states(listed) == ["not_run"] and "type this word" not in output, output)
listed = prepare(good, created=stamp(-700), expires=stamp(-100))
code, output = refused()
check("an old list: expired, no word asked", code == 1 and result(listed)["state"] == "expired" and
      "type this word" not in output, output)
listed = prepare(good, created=stamp(-596), expires=stamp(4))
terminal = Terminal()
word = terminal.word()
time.sleep(4.5)
terminal.write(word + "\n")
code = terminal.end()
check("the word after the 10 minutes: expired, nothing runs", code == 1 and result(listed)["state"] == "expired" and
      states(listed) == ["not_run"] and dump(web) == before, terminal.output)
folder.chmod(0o755)
listed = prepare(good)
code, output = refused()
check("a folder others may read: refused, the list is not taken", code == 1 and (folder / f"{listed}.json").exists() and
      dump(web) == before, output)
folder.chmod(0o700)
(folder / f"{listed}.json").unlink()

print("== the window stays open")
terminal = Terminal(once=False, env=environment(TEAM_ROLE="qa", BEADS_ACTOR="qa", TMUX_PANE="%9"))
words = []
for name in ("Open one", "Open two"):
    task = blocked(web, name)
    listed = prepare(item(web, task))
    terminal.output = ""
    words.append(terminal.word())
    terminal.output = ""
    terminal.write(words[-1] + "\n")
    terminal.read("Waiting for a list")
    check(f"{name}: done, from human whatever the environment says", states(listed) == ["done"] and rows(
        web, "SELECT actor FROM event WHERE kind='task_unblock' AND ref=?", task) == [("human",)], terminal.output)
check("each list asks for a new word", words[0] != words[1], words)
time.sleep(1.5)
terminal.write("\x03")
check("Ctrl-C ends the wait", terminal.end() in (-signal.SIGINT, 128 + signal.SIGINT))

listed = prepare(item(web, blocked(web, "Broken")))
before = dump(web)
terminal = Terminal(once=False)
word = terminal.word()
folder.chmod(0o500)
terminal.write(word + "\n")
code = terminal.end()
folder.chmod(0o700)
check("a result that cannot be written: nothing runs and the window ends", code == 1 and dump(web) == before and
      "broke at 'run'" in terminal.output and result(listed)["state"] == "taken", (code, terminal.output))

print("== old results")
for number in range(25):
    path = folder / f"old-{number:020d}.result.json"
    path.write_text("{}")
    os.utime(path, (time.time() - (90000 if number < 3 else 3600),) * 2)
listed = prepare(item(web, blocked(web, "Last")))
confirm()
left = [name for name in os.listdir(folder) if name.endswith(".result.json")]
check("the newest 20 stay, none older than a day", len(left) == 20 and f"{listed}.result.json" in left and
      not any(f"old-{number:020d}.result.json" in left for number in range(3)), left)
check("no temporary file is left", not [name for name in os.listdir(folder) if name.startswith(".")])

done = subprocess.run([tree / "bin/teamctl", "map", "confirm", "x"], env=environment(), capture_output=True, text=True)
check("an unknown word: 64", done.returncode == 64, done)
PY

# What the parts "answers", "proof" and "split" need
cat >"$WORK/questions.py" <<'PY'
sys.path.insert(0, str(tree / "config/wolfmux/map"))
import asks

for project in (web, api):
    agents = data / "state" / keys[project] / "agents"
    agents.mkdir(exist_ok=True)
    for role in ("fe", "be"):
        (agents / f"{role}.json").write_text(json.dumps(
            {"role": role, "kind": "worker", "family": "opus", "state": "running"}))


def question(root, text="Ship it?\nThe tests pass.", asker="fe", to="human"):
    if to != "human":
        return store(root, "store_ask_create", asker, to, text, "human", "", "")
    card = work / "request-card.json"
    card.write_text(json.dumps({
        "kind": "question", "action": "Answer the request", "why": "The team is waiting for your reply.",
        "context": ["The tests pass.", "The change is ready."], "reply_label": "Your reply", "body": text,
    }))
    return store(root, "store_ask_create", asker, to, text, "human", "", "", "", card)


def choice(root, action, effect, body="Which one do you want?"):
    card = work / "choice-card.json"
    card.write_text(json.dumps({
        "kind": "decision", "action": action, "why": "You own the release.",
        "context": ["The tests pass.", "The change is ready."], "body": body,
        "options": [{"label": "Option A", "effect": effect}, {"label": "Option B", "effect": "nothing changes"}],
    }))
    return store(root, "store_ask_create", "fe", "human", body, "human", "", "", "", card)


def legacy_question(root, text):
    # Old stores could contain control characters that a new card is required to reject.
    with sqlite3.connect(data / "state" / keys[root] / "store.db") as db:
        msg_id = db.execute(
            "INSERT INTO msg(sender, recipient, subject, body, created_at, updated_at)"
            " VALUES('fe', 'human', ?, ?, strftime('%Y-%m-%dT%H:%M:%SZ'), strftime('%Y-%m-%dT%H:%M:%SZ'))",
            (text.split("\n")[0][:120], text),
        ).lastrowid
        db.execute("INSERT INTO ask(msg_id, asker, recipient, tier) VALUES(?, 'fe', 'human', 'human')", (msg_id,))
    return f"m{msg_id}"


def answer(root, ask, text="Yes", **other):
    now = asks.read_asks(data / "state" / keys[root] / "store.db", [ask])[ask]
    return {"project": keys[root], "root": str(root), "id": ask, "asker": now["asker"], "tier": now["tier"],
            "subject": "FROM THE FILE", "task": now["task"], "asked_at": now["at"],
            "digest": asks.digest(keys[root], now), "answer": text, **other}


def asked(root, ask):
    return rows(root, "SELECT state, answered_by FROM ask WHERE msg_id=?", int(ask[1:]))[0]


def replies(root, ask):
    return rows(root, "SELECT sender, recipient, body FROM msg WHERE reply_to=?", int(ask[1:]))


def by_map(root, ask):
    return rows(root, "SELECT actor, detail ->> '$.via' FROM event WHERE kind='ask_answer' AND ref=?", ask)

PY

cat >"$WORK/answers.py" <<'PY'
print("== answers to questions")
# Every program that gets the answer writes down its arguments, and ps is asked all the time.
MARKER = "ANSWER-MARKER-5519"
shims, seen = work / "shims", work / "seen"
shims.mkdir()
for tool in ("jq", "sqlite3", "python3", "tmux", "git", "xxd", "cat"):
    real = shutil.which(tool)
    if real:
        (shims / tool).write_text(f'#!/bin/bash\nprintf "%s\\n" "{tool} $*" >>"{seen}"\nexec "{real}" "$@"\n')
        (shims / tool).chmod(0o755)
watcher = subprocess.Popen(
    ["/bin/bash", "-c", f'end=$((SECONDS + 60)); while [ -d "{work}" ] && [ "$SECONDS" -lt "$end" ]; do /bin/ps -axww -o command= >>"{work}/ps" 2>/dev/null || sleep 1; done'], start_new_session=True)

ask, no = question(web), question(api, "Delete the old table?")
text = f"{MARKER} -- `id` $(touch x) \"it's\" \\ 50%\nSecond line."
listed = prepare(answer(web, ask, text), answer(api, no, "No"), kind="answer")
terminal = Terminal(env=environment(PATH=f"{shims}:{os.environ['PATH']}", WOLFMUX_SQLITE_BIN=str(shims / "sqlite3")))
word = terminal.word()
check("nothing is sent before the word", asked(web, ask)[0] == "open" and not replies(web, ask))
terminal.write(word + "\n")
code, output = terminal.end(), terminal.output
os.killpg(watcher.pid, signal.SIGKILL)
watcher.wait()
check("the word answers both as the human: exit 0, both questions closed",
      code == 0 and asked(web, ask) == asked(api, no) == ("answered", "human") and
      states(listed) == ["done", "done"], output)
check("the answer arrives word for word", replies(web, ask) == [("human", "fe", text)] and
      replies(api, no) == [("human", "fe", "No")], replies(web, ask))
check("the record shows that it came by way of the map", by_map(web, ask) == [("human", "map")], by_map(web, ask))
check("the confirmed Map answer records that the shown question was checked",
      rows(web, "SELECT detail->>'shown' FROM event WHERE kind='ask_answer' AND ref=?", ask) == [(1,)])
check("the terminal shows project, asker, tier, the whole question from the store and the whole answer",
      all(part in output for part in (keys[web], ask, "from fe", "human", "Ship it?", "The tests pass.", MARKER,
                                      "Second line.", "answer 2 questions as you")) and
      "FROM THE FILE" not in output, output)
check("no program got the answer as an argument", seen.exists() and MARKER not in seen.read_text())
if PS == process_table.PS:
    check("ps never showed the answer", "teamctl" in (work / "ps").read_text(errors="replace") and
          MARKER not in (work / "ps").read_text(errors="replace"))
else:
    print("  (/bin/ps cannot start here, so it was not asked whether it shows the answer)")
(folder / f"{listed}.result.json").unlink()
again = prepare(answer(web, ask, "No"), kind="answer")
code, output = refused()
check("the same question again: skipped with a reason, no second message",
      code == 0 and states(again) == ["skipped"] and "answered already" in output and len(replies(web, ask)) == 1, output)

ask = question(web)
listed = prepare(answer(web, ask, "  Yes\nplease \n"), kind="answer")
code, output = confirm()
check("spaces and a newline around an answer: sent without them", code == 0 and states(listed) == ["done"] and
      [body for _, _, body in replies(web, ask)] == ["Yes\nplease"], output)

print("== answers: no word, and questions that moved on")
ask = question(web)
before = dump(web)
listed = prepare(answer(web, ask), kind="answer")
code, output = confirm(answer="yes")
check("a wrong word sends nothing", code == 1 and dump(web) == before and states(listed) == ["not_run"], output)

closed, changed, moved, lapsed, good = [question(web, f"{name}?") for name in ("a", "b", "c", "d", "e")]
listed = prepare(*(answer(web, each) for each in (closed, changed, moved, lapsed, good)), kind="answer")
terminal = Terminal()
word = terminal.word()
db = sqlite3.connect(data / "state" / keys[web] / "store.db")
db.execute("UPDATE ask SET state='answered' WHERE msg_id=?", (int(closed[1:]),))
db.execute("UPDATE event SET detail=json_set(detail, '$.card.action', 'Review the change')"
           " WHERE kind='ask_create' AND ref=?", (changed,))
db.execute("UPDATE ask SET recipient='lead' WHERE msg_id=?", (int(moved[1:]),))
db.execute("UPDATE ask SET state='defaulted' WHERE msg_id=?", (int(lapsed[1:]),))
db.commit()
db.close()
terminal.write(word + "\n")
code, output = terminal.end(), terminal.output
check("closed, changed, moved or lapsed after the list was shown: skipped and said why; the good one is sent",
      code == 0 and states(listed) == ["skipped"] * 4 + ["done"] and asked(web, good)[0] == "answered" and
      not any(replies(web, each) for each in (closed, changed, moved, lapsed)) and
      all(part in output for part in ("answered already", "not the question that you saw", "not a question to you",
                                      "went on with its default")), output)

ask = question(web, "Anybody there?")
listed = prepare(answer(web, ask), kind="answer")
agents = data / "state" / keys[web] / "agents"
parked = agents.with_name("temporarily-unregistered")
agents.rename(parked)
try:
    terminal = Terminal()
    # On old builds, finish the prompt to make the missing early refusal fail without hanging.
    prompt = terminal.read(r"type this word: ([a-z]{6})\n> ")
    if prompt:
        terminal.write(prompt[1] + "\n")
    code = terminal.end()
finally:
    parked.rename(agents)
check("if the asker vanishes after Prepare and no agents remain, confirm needs no word and stores nothing",
      code == 0 and prompt is None and states(listed) == ["skipped"] and asked(web, ask)[0] == "open"
      and not replies(web, ask) and "The asker cannot be reached any more." in terminal.output, terminal.output)

ask = question(web, "Anybody still there?")
listed = prepare(answer(web, ask), kind="answer")
terminal = Terminal()
word = terminal.word()
agents.rename(parked)
try:
    terminal.write(word + "\n")
    code = terminal.end()
finally:
    parked.rename(agents)
check("if the asker vanishes after review, recheck before the write and store nothing",
      code == 0 and states(listed) == ["skipped"] and asked(web, ask)[0] == "open"
      and not replies(web, ask) and "The asker cannot be reached any more." in terminal.output, terminal.output)

teams = data / "state" / keys[api] / "teams"
(teams / "dock/agents").mkdir(parents=True)
(teams / "dock/agents/qa.json").write_text(json.dumps(
    {"role": "qa", "kind": "worker", "family": "opus", "state": "running"}))
first, second = question(api, "From the first team?"), question(api, "From dock?", "dock.qa")
listed = prepare(answer(api, first), answer(api, second, "No"), kind="answer")
code, output = confirm()
check("a project with several teams: the asker of each team gets the answer",
      code == 0 and states(listed) == ["done", "done"] and replies(api, first) == [("human", "fe", "Yes")] and
      replies(api, second) == [("human", "dock.qa", "No")], output)
shutil.rmtree(teams)

print("== answers: a question that changes in the last moment")
# Stands before sqlite3: right before the script that stores a reply, it changes the question once.
late, real = work / "late-sqlite3", os.environ.get("WOLFMUX_SQLITE_BIN") or shutil.which("sqlite3")
late.write_text(f"""#!/bin/bash
case "${{!#}}" in */store.db) ;; *) exec "{real}" "$@" ;; esac
script="$(mktemp "{work}/script.XXXXXX")"
/bin/cat >"$script"
if grep -q "answer_msg_id AS id" "$script" && /bin/mv "{work}/change.sql" "{work}/changed.sql" 2>/dev/null; then
  "{real}" "${{!#}}" <"{work}/changed.sql"
fi
exec "{real}" "$@" <"$script"
""")
late.chmod(0o755)
for what, change in (("text", "UPDATE msg SET body=body||' And drop the backups?' WHERE id={}"),
                     ("subject", "UPDATE msg SET subject='Another one?' WHERE id={}"),
                     ("card", "UPDATE event SET detail=json_set(detail,'$.card.action','Review the release') "
                              "WHERE kind='ask_create' AND ref='m{}'")):
    ask, after = question(web, "Ship it now?"), question(web, "And this?")
    listed = prepare(answer(web, ask), answer(web, after), kind="answer")
    terminal = Terminal(env=environment(WOLFMUX_SQLITE_BIN=str(late)))
    word = terminal.word()
    (work / "change.sql").write_text(change.format(int(ask[1:])) + ";")
    terminal.write(word + "\n")
    code, output = terminal.end(), terminal.output
    check(f"another {what} between the check and the write: nothing stored, said why, the next one is sent",
          (work / "changed.sql").exists() and code == 0 and states(listed) == ["skipped", "done"] and
          asked(web, ask)[0] == "open" and not replies(web, ask) and by_map(web, ask) == [] and
          "not the question that you saw" in output, output)
    (work / "changed.sql").unlink(missing_ok=True)
ask = question(web, "Odd bytes?")
db = sqlite3.connect(data / "state" / keys[web] / "store.db")
db.execute("UPDATE msg SET body=CAST(x'4f6b00ff3f' AS TEXT) WHERE id=?", (int(ask[1:]),))
db.commit()
db.close()
long = legacy_question(web, "Long? " + "\U0001f43a" * 16000)
listed = prepare(answer(web, ask), answer(web, long), kind="answer")
code, output = confirm()
check("a question with broken bytes and one of the greatest length can still be answered",
      code == 0 and states(listed) == ["done", "done"], output[-1500:])

print("== answers: a project with a long name")
wide = work / ("n" * 58)
keys[wide] = store(wide, "new")
(data / "state" / keys[wide] / "agents").mkdir(exist_ok=True)
(data / "state" / keys[wide] / "agents/fe.json").write_text(json.dumps(
    {"role": "fe", "kind": "worker", "family": "opus", "state": "running"}))
ask = question(wide)
listed = prepare(answer(wide, ask), kind="answer")
terminal = Terminal()
found = terminal.read(r"type this word: ([a-z]{6})\n> ", 15)
if found:
    terminal.write(found[1] + "\n")
code, output = terminal.end(), terminal.output
check("the answer arrives", len(keys[wide]) == 65 and code == 0 and replies(wide, ask) == [("human", "fe", "Yes")], output)

print("== answers: what the terminal shows")
ask = legacy_question(web, "Plain\U000e0141\u3164\ufe0f text?")
listed = prepare(answer(web, ask, "Yes \u2764\ufe0f"), kind="answer")
code, output = confirm(answer="")
check("characters that draw nothing are visible too", "Plain\\u{e0141}\\u{3164}\\u{fe0f} text?" in output and
      "Yes \u2764\\u{fe0f}" in output, output)
listed = prepare(answer(web, ask, "Yes\U000e0141"), kind="answer")
code, output = refused()
check("an answer with a character that draws nothing: refused", code == 1 and "is not valid" in output, output)
shown = subprocess.run([sys.executable, "-B", "-c", """
import sys
sys.path.insert(0, sys.argv[1])
import confirm
ask = {"tier": "human", "task": "", "at": "2026-12-29T10:00:00Z", "body": "Ship it?"}
item = {"project": "p" * 60, "id": "m1", "asker": "a" * 60, "answer": "Yes", "state": "waiting", "text": ""}
items = [{**item, "n": n, "_task": ask} for n in range(4)]
confirm.show_answers({"check": "123", "items": items}, 40, int(sys.argv[2]))
""", str(tree / "config/wolfmux/map"), "28"], capture_output=True, text=True)
lines = shown.stdout.splitlines()
check("long names count as the lines that they take, and nothing is wider than the window",
      shown.returncode == 0 and "This list has 30 lines, more" in shown.stdout and max(map(len, lines)) <= 40, shown)
ask = legacy_question(web, "Hide \x1b[2J\u202e this?\n 9. fake    m9  from lead\n    answer with: \"No\"")
listed = prepare(answer(web, ask), kind="answer")
code, output = confirm(answer="")
check("control characters are visible and a question cannot draw a line of ours",
      "\\u{1b}[2J\\u{202e}" in output and "\x1b[2J" not in output and "\u202e" not in output and
      "\n 9. fake" not in output and "\n    answer with: \"No\"" not in output, output)
long, short = question(web, "\n".join(f"line {n}" for n in range(300))), question(web, "Short one?")
listed = prepare(answer(web, long, "Yes to the long one"), answer(web, short, "No to the short one"), kind="answer")
code, output = confirm(answer="")
tail = "\n".join(output.partition("To go ahead")[0].splitlines()[-12:])
check("a long question is whole, and at the end a sign and every item are in sight",
      "line 0\n" in output and "line 299" in output and "Scroll up" in tail and long in tail and short in tail and
      "Yes to the long one" in tail and "No to the short one" in tail, tail)
listed = prepare(answer(web, short), kind="answer")
code, output = confirm(answer="")
check("a list that fits has no such sign", "Scroll up" not in output, output)

print("== answers: lists that are not valid")
good = answer(web, short)
for name, wrong, kind in (
    ("an answer with a control character", {**good, "answer": "a\x1b[2J"}, "answer"),
    ("an answer that is too long", {**good, "answer": "x" * 2001}, "answer"),
    ("an item of the other kind", good, "unblock"),
    ("an asker that is an option", {**good, "asker": "--all"}, "answer"),
    ("another field", {**good, "team": "x"}, "answer"),
    ("an unknown kind", good, "send"),
):
    listed = prepare(wrong, kind=kind)
    code, output = refused()
    check(f"{name}: refused", code == 1 and "cannot be used" in output and not replies(web, short), output)

wolves = "\U0001f43a" * 2000
many = [question(web, f"{place}? " + "Why? " * 400) for place in range(20)]
listed = prepare(*(answer(web, each, wolves) for each in many), kind="answer")
code, output = confirm()
check("twenty answers of the greatest length arrive whole", code == 0 and states(listed) == ["done"] * 20 and
      all(replies(web, each) == [("human", "fe", wolves)] for each in many),
      (code, states(listed), [[len(body) for *_, body in replies(web, each)] for each in many], output[-2500:]))

print("== send --via map: the only way in, and only for the human")


def send(*arguments, where=tree, body="Yes", root=web, **env):
    return subprocess.run([where / "bin/teamctl", "send", *arguments], input=body, capture_output=True, text=True,
                          env=environment(where, WOLFMUX_ROOT=str(root), **env), cwd=root, start_new_session=True,
                          timeout=60)


to_map = ("Answer", "--body-file", "-", "--via", "map", "--re")
before = dump(web)
for name, env in (("no terminal", {}), ("an agent", {"TEAM_ROLE": "lead"}), ("a claimed name", {"BEADS_ACTOR": "human"})):
    unread_in, unread_out = os.pipe()
    done = subprocess.run([repo / "bin/teamctl", "send", "fe", *to_map, short], stdin=unread_in, capture_output=True,
                          text=True, env=environment(repo, WOLFMUX_ROOT=str(web), **env), cwd=web,
                          start_new_session=True, timeout=20)  # The pipe never ends: reading it would time out.
    os.close(unread_in)
    os.close(unread_out)
    check(f"{name}: 77 before the answer is read, nothing written", done.returncode == 77 and dump(web) == before, done)
done = send("fe", *to_map, short, TEAM_ROLE="be")
check("an agent stays refused where the proof says yes", done.returncode == 77 and dump(web) == before, done)
theirs = question(web, "For the lead?", "fe", "lead")
before = dump(web)
for name, arguments, codes in (
    ("already answered", ("fe", *to_map, closed), (65,)),
    ("not addressed to the human", ("fe", *to_map, theirs), (65, 77)),
    ("the wrong asker", ("be", *to_map, short), (65,)),
    ("no question", ("fe", *to_map, "m99999"), (65,)),
    ("no --re", ("fe", *to_map[:-1]), (64,)),
    ("the answer as an argument", ("fe", "Answer", "Yes", "--via", "map", "--re", short), (64,)),
    ("another way", ("fe", "Answer", "--body-file", "-", "--via", "mail", "--re", short), (64,)),
    ("everybody", ("--all", *to_map, short), (64,)),
):
    done = send(*arguments)
    check(f"{name}: refused, nothing written", done.returncode in codes and dump(web) == before, done)
rows(web, "CREATE TRIGGER broken BEFORE INSERT ON msg BEGIN SELECT RAISE(ABORT,'disk'); END")
done = send("fe", *to_map, short)
check("a store that fails is no closed question", done.returncode == 1 and "could not store the answer" in done.stderr
      and asked(web, short)[0] == "open", done)
rows(web, "DROP TRIGGER broken")
ask = question(web, "All of it?")
done = send("fe", *to_map, ask, body=wolves, PATH=f"/usr/bin:/bin:{os.environ['PATH']}")
check("the jq of macOS, too, stores a long answer whole", done.returncode == 0 and
      replies(web, ask) == [("human", "fe", wolves)], (done, len((replies(web, ask) or [("", "", "")])[0][2])))
check("hand-typed --via map does not claim the question was shown",
      by_map(web, ask) == [("human", "map")] and
      rows(web, "SELECT detail->>'shown' FROM event WHERE kind='ask_answer' AND ref=?", ask) == [(None,)])
both = [subprocess.Popen([tree / "bin/teamctl", "send", "fe", *to_map, short], stdin=subprocess.PIPE,
                         stdout=subprocess.PIPE, stderr=subprocess.PIPE, cwd=web, start_new_session=True,
                         env=environment(WOLFMUX_ROOT=str(web))) for _ in range(2)]
for process, text in zip(both, (b"Yes", b"No")):
    process.stdin.write(text)
    process.stdin.close()
codes = sorted(process.wait(timeout=60) for process in both)
check("two answers at once: one wins, the other is told and stores nothing",
      codes == [0, 65] and len(replies(web, short)) == 1 and asked(web, short)[0] == "answered", codes)
done = send("fe", "Hello", body="", root=web)
check("a normal message still goes", done.returncode == 0, done)
PY

cat >"$WORK/right.py" <<'PY'
from concurrent.futures import ThreadPoolExecutor
import socket

print("== the switch \"Let me type into agents\" of the Mac app is nobody's answer")

# The real server on the app's channel. Only the look at the app behind it is made up: no app started this one.
SERVER = """
import sys
sys.path.insert(0, sys.argv.pop(1))
import server, term_standing
term_standing.Standing.__init__.__defaults__ = (lambda channel: "/Made up.app",)
sys.exit(server.main())
"""


def switch(channel, method="GET", body=b""):
    """The app's own way to the switch: what the server says about it."""
    ours, theirs = socket.socketpair(socket.AF_UNIX, socket.SOCK_STREAM)
    with ours:
        ours.settimeout(20)
        with theirs:
            socket.send_fds(channel, [b"n"], [theirs.fileno()])
            ours.sendall(f"{method} /typing HTTP/1.0\r\nHost: wolfmux-map.app\r\nContent-Length: {len(body)}\r\n\r\n".encode()
                         + body)
            raw = ours.recv(65536)  # Only now has the server surely taken its end.
        while chunk := ours.recv(65536):
            raw += chunk
    assert raw, (server.poll(), (work / "server-errors").read_text()[-1500:])
    return json.loads(raw.partition(b"\r\n\r\n")[2])


def without_a_person(*command, where=repo, **env):
    """A program of the same account: no terminal, no role, and the same home and data folder as the map."""
    return subprocess.run(command, env=environment(where, WOLFMUX_ROOT=str(web), **env), cwd=web, stdin=subprocess.DEVNULL,
                          capture_output=True, text=True, start_new_session=True, timeout=60)


task = blocked(web)
waiting = prepare(item(web, task))
state = data / "state" / keys[web]
# With a delivery policy on, an approval by a caller without a role needs the proof of the person.
meta = json.loads((state / "meta.json").read_text())
(state / "meta.json").write_text(json.dumps({**meta, "policy_review_gate": "on"}))
asked = {"id": "A1", "role": "fe", "tool": "Bash", "summary": "ls", "cwd": str(web), "status": "pending",
         "created_at": stamp(), "created_epoch": int(time.time()), "decided_by": "", "reason": ""}
(state / "agents").mkdir(exist_ok=True)
(state / "agents/fe.json").write_text(json.dumps({"role": "fe", "cli": "claude", "model": "opus"}))
(state / "approvals").mkdir()
approval = state / "approvals/A1.json"
approval.write_text(json.dumps(asked))
bystander = subprocess.Popen(["/bin/sleep", "600"], stdin=subprocess.DEVNULL, start_new_session=True)
teamctl = repo / "bin/teamctl"
ways = {
    "map confirm": ((teamctl, "map", "confirm", "--once"), 77),
    "map terminal": ((teamctl, "map", "terminal"), 77),
    "approve": ((teamctl, "approve", "A1"), 77),
    "deny": ((teamctl, "deny", "A1", "no"), 77),
    "send": ((teamctl, "send", "fe", "Answer", "Yes"), 77),
    "the operator check itself": (("/bin/bash", repo / "config/wolfmux/map/proof.sh", str(bystander.pid)), 1),
}
before = dump(web)


def try_every_way():
    """Side by side: a refusal changes nothing that another one reads."""
    with ThreadPoolExecutor() as side_by_side:
        ran = dict(zip(ways, side_by_side.map(lambda way: without_a_person(*way[0]), ways.values())))
    return {name: (done.returncode, done.stdout, done.stderr) for name, done in ran.items()}


def nothing_happened():
    return (dump(web) == before and json.loads(approval.read_text()) == asked and (folder / f"{waiting}.json").exists()
            and result(waiting) is None)


right = data / "map/typing-right.json"
channel, theirs = socket.socketpair(socket.AF_UNIX, socket.SOCK_STREAM)
server = subprocess.Popen(
    [sys.executable, "-B", "-c", SERVER, repo / "config/wolfmux/map", "--inherited-socket", "--socket", work / "no-tmux",
     "--", data, teamctl], stdin=theirs, stdout=subprocess.DEVNULL, stderr=(work / "server-errors").open("w"), env=environment(repo))
theirs.close()
try:
    check("the switch is off at first", switch(channel)["on"] is False and not right.exists())
    off = try_every_way()
    check("off: every way refuses a program without a person, and nothing happened",
          all(off[name][0] == code for name, (_, code) in ways.items()) and nothing_happened(), off)
    switch(channel, "POST", b'{"on": true}')
    check("the switch is on at a running server, and saved", switch(channel)["on"] is True and right.exists())
    on = try_every_way()
    for name, (_, code) in ways.items():
        check(f"on: {name} refuses with the same words", on[name] == off[name] and on[name][0] == code, (off[name], on[name]))
    check("on: nothing happened, and the switch is still on", nothing_happened() and switch(channel)["on"] is True)
finally:
    channel.close()
    server.kill()
    server.wait()
    bystander.kill()
    bystander.wait()

# The same calls where the proof says yes, so that the refusals above are about the person and nothing else.
done = without_a_person(tree / "bin/teamctl", "approve", "A1", where=tree)
check("with the proof of the person the same approval goes through",
      done.returncode == 0 and json.loads(approval.read_text())["status"] == "approved", done)
done = without_a_person(tree / "bin/teamctl", "send", "fe", "Answer", "Yes", where=tree)
check("with the proof of the person the same message is sent", done.returncode == 0 and dump(web) != before, done)
PY

cat >"$WORK/touch-base.py" <<'PY'
print("== one touch in place of the word")
import base64
import threading

import test_touch
import touch

# Nothing here may lean on the proof of a terminal, and the refusals for agents are switched off too:
# they are no proof, so a call without a good signature must fail by itself.
with (tree / "config/wolfmux/lib/operator.sh").open("a") as library:
    library.write("\noperator_is_human() { OPERATOR_WHY=test; return 1; }\noperator_is_human_reader() { return 1; }\n"
                  "operator_under_agent() { return 1; }\n")
os.environ["TMPDIR"] = str(work / "tmp")
(work / "tmp").mkdir()
made = work / "keys"
made.mkdir()
key, foreign = test_touch.Key(made), test_touch.Key(made, "foreign")
touch.enroll(data, key.public, time.time())
CODE = r"[A-Z2-7]{3}-[A-Z2-7]{3}"


def teamctl(*arguments, given="", where=tree, **env):
    return subprocess.run([where / "bin/teamctl", "map", "touch", *arguments], input=given, env=environment(where, **env),
                          capture_output=True, text=True, start_new_session=True, timeout=120)


def ask_list():
    done = teamctl("list")
    assert done.returncode == 0, done
    return json.loads(done.stdout)


def sign(asked, by=key):
    return by.sign(test_touch.message_of(asked))


def send_list(asked, by=key, **env):
    return teamctl("answer", asked["id"], given=sign(asked, by), **env)


def proof_of(asked, by=key, **changes):
    return json.dumps({**{name: asked[name] for name in ("id", "body", "number", "ends", "key")},
                       "signature": sign(asked, by), **changes})


def send_item(proof, place="0", **env):
    return teamctl("item", place, given=proof, **env)


def events(root, kind, ref):
    return [json.loads(row[0]) for row in rows(root, "SELECT detail FROM event WHERE kind=? AND ref=?", kind, ref)]


def signed_text(**changes):
    """A list as "list" gives it, with fields of its signed text changed before the key signs it."""
    asked = ask_list()
    body = json.loads(asked["body"])
    return {**asked, "body": json.dumps(changes["change"](body) or body, ensure_ascii=False, sort_keys=True, separators=(",", ":"))}


def clear():
    for file in folder.iterdir():
        file.unlink()


PY

cat >"$WORK/proof.py" <<'PY'
check("nothing waits: the app hears it", ask_list() == {"none": True})

task, other = blocked(web, "Fix the form", "which font?\nInter or not"), blocked(api, "Fix the footer")
first = prepare(item(web, task, "Use Inter.\nBoth weights."), item(api, other, "Yes."))
asked = ask_list()
shown = json.loads(asked["body"])["text"]
check("the text has what the store says, not what the file says",
      "Fix the form" in shown and "FROM THE FILE" not in shown and "      | Inter or not" in shown, shown)
check("no line of it is wider than 60 columns", max(map(len, shown.split("\n"))) <= 60, shown)
before = dump(web), dump(api)
done = send_list(asked, foreign)
check("the signature of another key: 77, nothing changed", done.returncode == 77 and before == (dump(web), dump(api)), done)
check("and the number is used up", send_list(asked).returncode == 77 and before == (dump(web), dump(api)))
asked = ask_list()
done = send_list(asked)
check("one touch, two projects: both are unblocked", done.returncode == 0 and status(web, task) == status(api, other) == "in_progress",
      (done, result(first)))
check("the result file says done", result(first)["state"] == "finished" and states(first) == ["done", "done"], result(first))
event = events(web, "task_unblock", task)
code = touch.answers(data)[-1]["code"]
check("the event says via touch, the code and the signed reason",
      event == [{"why": "Use Inter.\nBoth weights.", "via": "touch", "touch": code}] and re.fullmatch(CODE, code), event)
check("teamctl lists what was confirmed", json.loads(teamctl("log").stdout.splitlines()[-1])["code"] == code)
check("the same touch again: 77", send_list(asked).returncode == 77)

print("== the proof of one answer")
proof = proof_of(asked)
before = dump(web)
done = send_item(proof)
check("a replay finds the task not blocked: 64", done.returncode == 64 and dump(web) == before, done)
block(web, task, "again")
before = dump(web)
done = send_item(proof)
check("a replay after a new block: 65", done.returncode == 65 and dump(web) == before, done)
clear()

task = blocked(web, "Fix the header")
prepare(item(web, task))
asked = ask_list()
good = json.loads(proof_of(asked))
body = json.loads(good["body"])


def changed(**fields):
    entry = {**body["list"]["items"][0], **fields}
    text = json.dumps({**body, "list": {**body["list"], "items": [entry]}}, ensure_ascii=False, sort_keys=True, separators=(",", ":"))
    return json.dumps({**good, "body": text})


second = blocked(web, "Another task")
mark = body["list"]["items"][0]["mark"]
before = dump(web), dump(api)
wrong = {
    "no proof": "", "not a proof": "{}", "no signature": json.dumps({**good, "signature": ""}),
    "another reason": changed(reason="Do something else."), "another task": changed(task=second),
    "another mark": changed(mark=mark + 1), "another project": changed(root=str(api), project=keys[api]),
    "another human": json.dumps({**good, "body": json.dumps({**body, "human": "lead"})}),
    "another end": json.dumps({**good, "ends": good["ends"] + 1}),
    "another number": json.dumps({**good, "number": "0" * 64}),
    "a foreign key": proof_of(asked, foreign), "a foreign key by name": proof_of(asked, foreign, key=touch.key_name(foreign.public)),
}
codes = {name: send_item(text).returncode for name, text in wrong.items()}
check("every changed proof: 77, both stores untouched", set(codes.values()) == {77} and before == (dump(web), dump(api)), codes)
check("a place that is not in the list: 77", all(send_item(json.dumps(good), place).returncode == 77 for place in ("1", "-1", "x", "00000")))
late = {**asked, "ends": int(time.time()) - 601}
check("later than 10 minutes after the signed end: 77", send_item(proof_of(late)).returncode == 77)
elsewhere = work / "data2"
(elsewhere / "map").mkdir(parents=True, mode=0o700)
touch.enroll(elsewhere, key.public, time.time())
check("another data folder: 77", send_item(json.dumps(good), WOLFMUX_DATA=str(elsewhere)).returncode == 77)
check("a caller with a role: 77", all(teamctl(*words, given=json.dumps(good), TEAM_ROLE="lead").returncode == 77
                                      for words in (["list"], ["answer", asked["id"]], ["item", "0"])))
check("the real tree under this test: 77", teamctl("item", "0", given=json.dumps(good), where=repo, WOLFMUX_IN_CHECK="1").returncode == 77)
plants = work / "plants"
plants.mkdir()
for name in ("python3", "openssl"):
    (plants / name).write_text('#!/bin/sh\necho "Verified OK"\nexit 0\n')
    (plants / name).chmod(0o755)
for name in ("json", "hashlib", "touch", "subprocess"):
    (plants / f"{name}.py").write_text("raise SystemExit(0)\n")
planted = {"PATH": f'{plants}:{os.environ["PATH"]}', "PYTHONPATH": str(plants), "PYTHONSTARTUP": str(plants / "json.py")}
check("a planted python3, PYTHONPATH and openssl change nothing: 77",
      send_item(proof_of(asked, foreign), **planted).returncode == 77 and before == (dump(web), dump(api)))
done = send_item(json.dumps(good), WOLFMUX_HUMAN="lead", **planted)
check("the good proof works, under the signed name and not the caller's",
      done.returncode == 0 and rows(web, "SELECT actor FROM event WHERE kind='task_unblock' AND ref=?", task) == [("human",)], done)
clear()

print("== answers to questions")
ask, plain = question(web, "Which font?\nInter or not?"), question(api, "Blue or green?")
first = prepare(answer(web, ask, "Inter.\nBoth weights."), answer(api, plain, "Green"), kind="answer")
asked = ask_list()
proof = proof_of(asked)
done = send_list(asked)
check("one touch answers both", done.returncode == 0 and states(first) == ["done", "done"], (done, result(first)))
check("the reply has the signed text", replies(web, ask) == [("human", "fe", "Inter.\nBoth weights.")], replies(web, ask))
event = events(web, "ask_answer", ask)[0]
check("its event has the code, and the page still knows it as the map's",
      (event["via"], event["shown"], event["touch"]) == ("map", 1, touch.answers(data)[-1]["code"]), event)
before = dump(web)
done = send_item(proof)
check("a replay finds the question not open: nothing is sent", done.returncode in (64, 65) and dump(web) == before, done)
clear()

for name, change in (
    ("the default", "UPDATE ask SET default_text='Take it', due_at='2030-01-01T00:00:00Z' WHERE msg_id=?"),
    ("the text", "UPDATE msg SET body='Which colour?' WHERE id=?"),
):
    ask = legacy_question(web, "Which font now?")
    prepare(answer(web, ask, "Inter"), kind="answer")
    asked = ask_list()
    with sqlite3.connect(data / "state" / keys[web] / "store.db") as db:
        db.execute(change, (int(ask[1:]),))
    done = send_item(proof_of(asked))
    check(f"{name} of the question changed after the touch: 65, nothing sent", done.returncode == 65 and replies(web, ask) == [], done)
    clear()

ask = question(web, "Which font then?")
prepare(answer(web, ask, "Inter"), kind="answer")
asked = signed_text(change=lambda body: {**body, "seen": [""]})
check("a signed list without the digest of the question: nothing sent",
      send_item(proof_of(asked)).returncode == 65 and replies(web, ask) == [])
clear()

ask = choice(web, "Merge the release to main", "push to main now")
prepare(answer(web, ask, "Option A"), kind="answer")
text = json.loads(ask_list()["body"])["text"]
check("the signed text has the action, the why and the effect of the chosen option", all(part in text for part in (
    'to decide: "Merge the release to main"', 'why: "You own the release."', 'this means: "push to main now"')) and
    text.index("to decide") < text.index("Which one do you want?") < text.index("Option A") < text.index("this means"), text)
clear()
prepare(answer(web, ask, "Option B, but tomorrow"), kind="answer")
check("an answer in own words has no effect of an option", "this means" not in json.loads(ask_list()["body"])["text"])
clear()
fake = 'x\n 9. fake    m9  from lead\n    answer with: "No"'
with sqlite3.connect(data / "state" / keys[web] / "store.db") as db:
    for place in ("action", "why", "options[0].effect"):
        db.execute(f"UPDATE event SET detail=json_set(detail, '$.card.{place}', ?) WHERE kind='ask_create' AND ref=?", (fake, ask))
prepare(answer(web, ask, "Option A"), kind="answer")
text = json.loads(ask_list()["body"])["text"]
check("a line break in the card draws no line of ours", text.count("fake") == 3 and
      not any(line.startswith((" 9. fake", '    answer with: "No"')) for line in text.splitlines()), text)
clear()
ask = legacy_question(web, "Shall I?")
prepare(answer(web, ask, "Yes"), kind="answer")
check("without a card the subject is shown", "    subject: " in json.loads(ask_list()["body"])["text"])
clear()

check("no question is left in a temporary file", not list((work / "tmp").glob("wolfmux-*")))
PY

cat >"$WORK/split.py" <<'PY'
print("== risky answers")
one, risky, two, money = (blocked(web, title) for title in ("Fix it", "Which key?", "Fix that", "Buy more?"))
store(web, "store_task_note", risky, "fe", "this goes to production")
first = prepare(*(item(web, name) for name in (one, risky, two, money)))
seen_items, texts, ids = [], [], []
while "none" not in (asked := ask_list()):
    listed = json.loads(asked["body"])["list"]["items"]
    seen_items.append([entry["task"] for entry in listed])
    ids.append(asked["id"])
    if len(ids) == 1:
        waits = [json.loads(path.read_text())["items"] for path in folder.glob("*.json")]
        check("every answer is in exactly one list, unchanged", sorted(entry["task"] for part in waits for entry in part)
              == sorted([one, risky, two, money]) and all(entry["reason"] == "Use Inter." for part in waits for entry in part), waits)
    done = send_list(asked)
    assert done.returncode == 0, done
check("the plain ones go together, each risky one by itself, the first list first",
      seen_items[0] == [one, two] and sorted(seen_items[1:]) == sorted([[risky], [money]]) and ids[0] == first
      and all(name.startswith(first) for name in ids), (seen_items, ids))
check("all are unblocked", {status(web, name) for name in (one, risky, two, money)} == {"in_progress"})
clear()

one, two = blocked(web, "Fix the form"), blocked(web, "Fix the list")
prepare(item(web, one), item(web, two))
asked = ask_list()
store(web, "store_task_note", two, "fe", "it deletes the database")
before = dump(web)
check("an answer that became risky after it was shown: 77, nothing sent", send_list(asked).returncode == 77 and dump(web) == before)
clear()

sys.path.insert(0, str(tree / "config/wolfmux/map"))
import touch_lists

one, two, three = blocked(web, "Fix it"), blocked(web, "Delete it"), blocked(web, "Pay it")
first = prepare(*(item(web, name) for name in (one, two, three)))
handle = touch_lists.confirm.open_folder(data)
raw = json.loads((folder / f"{first}.json").read_text())
swap = touch_lists._swap


def taken_before(*arguments):
    assert touch_lists.confirm.take_file(handle, first) is not None
    return swap(*arguments)


touch_lists._swap = taken_before
try:
    touch_lists._split(handle, raw, [False, True, True])
    outcome = "split"
except FileNotFoundError:
    outcome = "taken"
left = sorted(path.name for path in folder.iterdir())
check("map confirm takes the list while it is split: the list is not brought back, and no copy stays",
      outcome == "taken" and left == [f"{first}.taken"], (outcome, left))
clear()


def stopped(*_):
    raise KeyboardInterrupt


first = prepare(*(item(web, name) for name in (one, two, three)))
touch_lists._swap, removing = stopped, touch_lists.confirm.remove
touch_lists.confirm.remove = lambda *_: None  # As if the process was killed.
try:
    touch_lists._split(handle, raw | {"id": first}, [False, True, True])
except KeyboardInterrupt:
    pass
touch_lists._swap, touch_lists.confirm.remove = swap, removing
found = {entry["task"] for path in folder.glob("[!.]*.json") for entry in json.loads(path.read_text())["items"]}
check("a stop in the middle of it leaves every answer in a list", found == {one, two, three}, found)
while "none" not in (asked := ask_list()):
    assert send_list(asked).returncode == 0
check("and all of them can still be sent, once", all(len(events(web, "task_unblock", name)) == 1 for name in (one, two, three)))
clear()

print("== a list that stops half way, and two at once")
one, two = blocked(web, "Fix the form"), blocked(web, "Fix the list")
first = prepare(item(web, one), item(web, two))
asked = ask_list()
web_store = data / "state" / keys[web] / "store.db"
with sqlite3.connect(web_store) as db:
    db.execute(f"CREATE TRIGGER no_two BEFORE UPDATE OF status ON task WHEN NEW.id={int(one[1:])} AND NEW.status='in_progress'"
               " BEGIN SELECT RAISE(ABORT, 'no'); END")
done = send_list(asked)
with sqlite3.connect(web_store) as db:
    db.execute("DROP TRIGGER no_two")
check("one answer fails: exit 1, the other is sent, and the result names both",
      done.returncode == 1 and states(first) == ["failed", "done"] and status(web, two) == "in_progress", (done, result(first)))
clear()

for turn in range(4):
    task = blocked(web, "Fix it")
    first = prepare(item(web, task))
    asked = ask_list()
    got = []
    ways = [threading.Thread(target=lambda: got.append(send_list(asked).returncode)),
            threading.Thread(target=lambda: got.append("word" if touch_lists.confirm.take_file(handle, first) else "lost"))]
    for way in ways if turn % 2 else reversed(ways):
        way.start()
        time.sleep(0.1 * turn)
    for way in ways:
        way.join()
    check(f"map confirm and a touch at once, {turn + 1}: exactly one gets the list", sorted(map(str, got)) in (["0", "lost"], ["77", "word"]), got)
    clear()
os.close(handle)
PY

cat >"$WORK/end.py" <<'PY'
print(f"map-confirm: {failed} failed")
sys.exit(1 if failed else 0)
PY

before=()
case "$PART" in
  answers) before=("$WORK/questions.py") ;;
  proof | split) before=("$WORK/questions.py" "$WORK/touch-base.py") ;; # one touch in place of the word
esac
/bin/cat "$WORK/base.py" ${before[@]+"${before[@]}"} "$WORK/$PART.py" "$WORK/end.py" >"$WORK/$PART-run.py" || exit 1
python3 -B "$WORK/$PART-run.py" "$REPO" "$WORK" "$TREE"

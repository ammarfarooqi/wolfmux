#!/bin/bash
# The map's steps.py: safe steps from a transcript, and an agent's work from git.
# Every fixture here is invented. Never put a real transcript, or a part of one, in this file.
set -euo pipefail
repo="$(cd "$(dirname "$0")/.." && pwd -P)"
PYTHONPATH="$repo/config/wolfmux/map" exec python3 -B - "$@" <<'PY'
import contextlib
from datetime import datetime, timedelta, timezone
import io
import json
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory
import time
import unittest
from unittest.mock import patch

import steps

SID = "11111111-2222-4333-8444-555555555555"
OTHER = "99999999-2222-4333-8444-555555555555"
AT = "2026-01-02T03:04:05.678Z"
OUT = "2026-01-02T03:04:05Z"
MARK = "ZQMARKER"


def ago(seconds):
    return (datetime.now(timezone.utc) - timedelta(seconds=seconds)).isoformat()


def tool(name, given, call="c1", at=AT, **more):
    block = {"type": "tool_use", "id": call, "name": name, "input": given}
    return {"type": "assistant", "timestamp": at, "message": {"content": [block]}, **more}


def bash(command, call="c1", **given):
    return tool("Bash", {"command": command, **given}, call)


def said(text="words"):
    return {"type": "assistant", "timestamp": AT, "message": {"content": [{"type": "text", "text": text}]}}


def outcome(failed=False, call="c1", result=None, **more):
    block = {"type": "tool_result", "tool_use_id": call, "is_error": failed, "content": "out"}
    return {"type": "user", "timestamp": AT, "message": {"content": [block]},
            "toolUseResult": {} if result is None else result, **more}


TURN_END = {"type": "system", "subtype": "turn_duration", "timestamp": AT}


def event(payload, at=AT):
    return {"type": "event_msg", "timestamp": at, "payload": payload}


def item(kind, **fields):
    return event({"type": "item_completed", "item": {"type": kind, **fields}})


def ran(command, code=0, **fields):
    return item("CommandExecution", command=["/bin/zsh", "-lc", command], exit_code=code, **fields)


def call(name, call_id="k1", kind="function_call", **fields):
    return {"type": "response_item", "timestamp": AT,
            "payload": {"type": kind, "name": name, "call_id": call_id, **fields}}


def call_ended(call_id="k1", kind="function_call_output"):
    return {"type": "response_item", "timestamp": AT, "payload": {"type": kind, "call_id": call_id}}


META = {"type": "session_meta", "timestamp": AT, "payload": {"id": SID, "source": "cli"}}


class Fixture(unittest.TestCase):
    def setUp(self):
        folder = TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name).resolve()
        self.claude = self.root / "claude"
        self.codex = self.root / "codex"
        (self.claude / "one").mkdir(parents=True)
        (self.codex / "2026/01/02").mkdir(parents=True)
        env = patch.dict(os.environ, {
            "WOLFMUX_CLAUDE_PROJECTS": str(self.claude), "WOLFMUX_CODEX_SESSIONS": str(self.codex),
            "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1"})
        env.start()
        self.addCleanup(env.stop)
        for cache in (steps._transcripts, steps._paths, steps._searched):
            cache.clear()
        private = self.root / "private"
        private.mkdir(mode=0o700)
        for name, value in (("PRIVATE", private), ("_empty", None)):
            change = patch.object(steps, name, value)
            change.start()
            self.addCleanup(change.stop)
        self.claude_file = self.claude / "one" / (SID + ".jsonl")
        self.codex_file = self.codex / "2026/01/02" / ("rollout-2026-01-02T03-04-05-" + SID + ".jsonl")

    def record(self, family="claude", **more):
        return {"family": family, "session_id": SID, "kind": "worker", **more}

    def write(self, path, rows):
        path.write_text("".join((row if isinstance(row, str) else json.dumps(row)) + "\n" for row in rows))

    def of_claude(self, *rows):
        self.write(self.claude_file, rows)
        return steps.history(self.record())

    def of_codex(self, *rows, meta=META):
        self.write(self.codex_file, (meta, *rows))
        return steps.history(self.record("codex"))

    def texts(self, found):
        return [step["text"] for step in found]


class ClaudeSteps(Fixture):
    def test_known_tools_choose_their_sentence(self):
        cases = {
            "Editing harbor.py": tool("Edit", {"file_path": "/a/b/harbor.py"}),
            "Writing lantern.js": tool("Write", {"file_path": "lantern.js", "content": "x"}),
            "Reading chart.md": tool("Read", {"file_path": "/a/chart.md"}),
            "Editing tide.ipynb": tool("NotebookEdit", {"notebook_path": "/a/tide.ipynb"}),
            "Searching the code": tool("Grep", {"pattern": "x"}),
            "Looking something up on the web": tool("WebFetch", {"url": "x"}),
            "Started a helper": tool("Agent", {"prompt": "x"}),
            "Using a browser": tool("mcp__claude-in-chrome__navigate", {"url": "x"}),
            "Using a tool": tool("mcp__bank__pay", {"to": "x"}),
            "Reading its mail": bash("teamctl mail"),
            "Sending a message": bash("teamctl send lead 'a' 'b'"),
            "Reporting its task done": bash("teamctl done 'x' --tests 'y'"),
            "Running git": bash("git commit -m x"),
            "Running a build": bash("pnpm build"),
            "Running a command": bash("cd /x && pnpm test"),
            "Writing an answer": said(),
            "Finished its turn": TURN_END,
        }
        for text, row in cases.items():
            with self.subTest(text=text):
                self.assertEqual(self.texts(self.of_claude(row)), [text])

    def test_history_is_six_newest_first_and_latest_is_its_head(self):
        found = self.of_claude(*(tool("Read", {"file_path": f"f{n}.py"}) for n in range(9)))
        self.assertEqual(self.texts(found), [f"Reading f{n}.py" for n in (8, 7, 6, 5, 4, 3)])
        self.assertEqual(steps.latest(self.record()), found[0])
        self.assertEqual(found[0], {"kind": "reading", "text": "Reading f8.py", "at": OUT, "result": None})

    def test_a_caller_cannot_change_the_cache(self):
        self.of_claude(TURN_END)[0]["text"] = "changed"
        self.assertEqual(steps.latest(self.record())["text"], "Finished its turn")

    def test_an_unchanged_transcript_is_reused_without_reopening(self):
        self.of_claude(TURN_END)
        with patch.object(steps.os, "open", wraps=os.open) as opened:
            self.assertEqual(steps.latest(self.record())["text"], "Finished its turn")
            opened.assert_not_called()
        self.write(self.claude_file, (tool("Read", {"file_path": "new.py"}),))
        self.assertEqual(steps.latest(self.record())["text"], "Reading new.py")

    def test_words_between_tools_are_not_an_answer(self):
        self.assertEqual(self.texts(self.of_claude(said(), bash("ls"), said(), TURN_END)),
                         ["Finished its turn", "Writing an answer", "Running a command"])

    def test_helper_rows_and_an_interrupt_do_not_count(self):
        interrupt = {"type": "user", "timestamp": AT, "message": {"content": [{"type": "text", "text": "x"}]}}
        self.assertEqual(self.of_claude(tool("Read", {"file_path": "a.py"}, isSidechain=True)), [])
        self.assertEqual(self.texts(self.of_claude(bash("ls"), interrupt)), ["Running a command"])

    def test_test_commands(self):
        yes = ["pytest", "CI=1 pytest -q", "python3 -m unittest x", "pnpm test", "npm run test:unit",
               "bash tests/map.sh", "./tests/map.sh -v", "python3 tests/x.py", "go test ./...", "node --test"]
        no = ["pnpm tests", "echo pytest", "bash -n tests/a.sh", "make install", "nottests/a.sh",
              "pytest 'open quote", "", "A=1", "x=pytest"]
        for command in yes + no:
            with self.subTest(command=command):
                found = self.of_claude(bash(command))[0]
                self.assertEqual(found["kind"] == "testing", command in yes)

    def test_a_result_needs_the_tests_to_be_the_whole_command(self):
        for failed, result in ((False, "passed"), (True, "failed")):
            self.assertEqual(self.of_claude(bash("pytest -q"), outcome(failed))[0]["result"], result)
        for tail in (" | tail", "; true", " || true", " && x", " &", " > log", " < in", "\ntrue",
                     " $(x)", " `x`", " (x)", " $X"):
            with self.subTest(tail=tail):
                found = self.of_claude(bash("pytest " + tail), outcome())[0]
                self.assertIsNone(found["result"])

    def test_a_late_pipe_beyond_the_looked_at_part_still_hides_the_exit(self):
        found = self.of_claude(bash("pytest " + "a " * 4000 + "| tail"), outcome())[0]
        self.assertEqual((found["kind"], found["result"]), ("testing", None))

    def test_no_result_when_the_outcome_is_not_proven(self):
        for rows in (
            (bash("pytest"),), (bash("pytest"), outcome(call="other")),
            (bash("pytest", run_in_background=True), outcome()),
            (bash("pytest", run_in_background="yes"), outcome()),
            (bash("pytest"), outcome(result={"backgroundTaskId": "b"})),
            (bash("pytest"), outcome(result={"interrupted": True})),
            (bash("pytest"), outcome(result={"hiddenRunFailure": True})),
            (bash("pytest"), outcome("false")), (bash("pytest"), outcome(None)),
            (bash("pytest"), outcome(True, toolDenialKind="x")),
            (bash("ls"), outcome()),
        ):
            with self.subTest(rows=rows):
                self.assertIsNone(self.of_claude(*rows)[0]["result"])


class CodexSteps(Fixture):
    def test_items_choose_their_sentence(self):
        cases = {
            "Running tests": ran("pytest"), "Running git": ran("git log"),
            "Editing harbor.py": item("FileChange", changes={"/a/harbor.py": {"type": "update"}}),
            "Writing new.py": item("FileChange", changes={"/a/new.py": {"type": "add"}}),
            "Writing an answer": item("AgentMessage"),
            "Looking something up on the web": item("WebSearch", query="x"),
            "Reading a file": item("ImageView", path="/a/secret.png"),
            "Using a tool": item("McpToolCall", tool="x"),
            "Finished its turn": event({"type": "task_complete"}),
        }
        for text, row in cases.items():
            with self.subTest(text=text):
                self.assertEqual(self.texts(self.of_codex(row)), [text])

    def test_silent_and_aborted_rows_are_no_steps(self):
        self.assertEqual(self.of_codex(
            item("Reasoning"), item("UserMessage"), item("SubAgentActivity"),
            ran("pytest", status="declined"), item("FileChange", status="failed", changes={"a": {}}),
            event({"type": "turn_aborted"}), event({"type": "token_count"})), [])

    def test_result_comes_from_an_integer_exit_code_only(self):
        cases = ((0, "passed"), (1, "failed"), (None, None), ("0", None), (True, None), (0.0, None))
        for code, result in cases:
            with self.subTest(code=code):
                self.assertEqual(self.of_codex(ran("pytest", code))[0]["result"], result)
        self.assertIsNone(self.of_codex(ran("pytest | tail"))[0]["result"])

    def test_a_call_shows_until_its_items_say_more(self):
        start = call("exec", kind="custom_tool_call", input="code")
        end = call_ended(kind="custom_tool_call_output")
        self.assertEqual(self.texts(self.of_codex(start)), ["Running a command"])
        self.assertEqual(self.texts(self.of_codex(start, ran("pytest"), end)), ["Running tests"])
        self.assertEqual(self.texts(self.of_codex(start, end)), ["Running a command"])

    def test_calls_that_overlap_do_not_remove_each_other(self):
        found = self.of_codex(call("aaa", "k1"), call("spawn_agent", "k2"), call_ended("k1"))
        self.assertEqual(self.texts(found), ["Started a helper", "Using a tool"])

    def test_calls_with_a_command_or_a_patch(self):
        patch_text = "*** Begin Patch\n*** Update File: a/one.py\n+x\n*** Add File: b/two.py\n"
        cases = {
            "Running tests": call("exec_command", arguments=json.dumps({"cmd": "pytest"})),
            "Running git": call("shell", arguments=json.dumps({"command": ["bash", "-lc", "git log"]})),
            "Running a command": call("shell", arguments="[" * 100000),
            "Writing two.py": call("apply_patch", kind="custom_tool_call", input=patch_text),
            "Editing a file": call("apply_patch", kind="custom_tool_call", input=7),
        }
        for text, row in cases.items():
            with self.subTest(text=text):
                self.assertEqual(self.texts(self.of_codex(row)), [text])

    def test_a_helpers_file_is_not_used(self):
        for payload in ({"parent_thread_id": OTHER}, {"source": {"subagent": {}}}, None, []):
            with self.subTest(payload=payload):
                meta = {"type": "session_meta", "timestamp": AT, "payload": payload}
                self.assertEqual(self.of_codex(ran("pytest"), meta=meta), [])
        self.assertEqual(self.of_codex(ran("pytest"), meta=ran("pytest")), [])


class HostileRows(Fixture):
    def test_file_names(self):
        for name in ("harbor.py", "a-b_c.d", ".env", "x" * 60, "Makefile"):
            self.assertEqual(steps.file_name("/x/" + name), name)
        for name in ("", ".", "..", "x" * 61, "two words.py", "a\u202eb.py", "a\nb", "a\n", "caf\u00e9", "a\0b",
                     "SK-abc", "ghp_abc", "gho_a", "ghs_a", "github_pat_a", "glpat-a", "xoxb-1", "AKIA1",
                     "AIzaX", "eyJhbGc", "abcdefghij1234567890", "123456789.txt",
                     "abcd1234-abcd1234-abcd1234-abcd1234", "<b>.py", "a:b", 7, None, ["a"], {"a": 1}):
            with self.subTest(name=name):
                value = "/x/" + name if isinstance(name, str) else name
                self.assertEqual(steps.file_name(value), "a file")

    def test_times(self):
        for at in (None, 7, True, [], {}, "", "soon", MARK, "2026-01-02T03:04:05", "2026-01-02",
                   AT + MARK, ago(-120), "0001-01-01T00:00:00+23:00", "9999-12-31T23:59:59Z", "2" * 5000):
            with self.subTest(at=at):
                self.assertEqual(self.of_claude(tool("Read", {"file_path": "a.py"}, at=at)), [])
        self.assertEqual(len(self.of_claude(tool("Read", {"file_path": "a.py"}, at=ago(-20)))), 1)
        shifted = self.of_claude(tool("Read", {"file_path": "a.py"}, at="2026-01-02T05:04:05+02:00"))
        self.assertEqual(shifted[0]["at"], OUT)

    def test_broken_rows_are_skipped_and_the_rest_is_read(self):
        good = tool("Read", {"file_path": "good.py"})
        bad = ["{", "", "null", "[]", "7", '"x"', "\0", "[" * 100000, '{"a":' * 20000, "{'a': 1}"]
        self.assertEqual(self.texts(self.of_claude(good, *bad)), ["Reading good.py"])
        self.assertEqual(self.texts(self.of_claude(*bad, good)), ["Reading good.py"])
        self.claude_file.write_bytes(b'\xff\xfe{"type"\n' + json.dumps(good).encode() + b"\n")
        self.assertEqual(self.texts(steps.history(self.record())), ["Reading good.py"])

    def test_wrong_types_everywhere_never_raise(self):
        def variants(value):
            if isinstance(value, dict):
                for key in value:
                    yield {name: value[name] for name in value if name != key}
                    for wrong in (None, 7, True, "x", [], [7], {}, {"x": 1}, [[]]):
                        yield {**value, key: wrong}
                    for deeper in variants(value[key]):
                        yield {**value, key: deeper}
            elif isinstance(value, list) and value:
                for deeper in variants(value[0]):
                    yield [deeper, *value[1:]]

        good = [tool("Read", {"file_path": "good.py"})]
        for row in (good[0], bash("pytest"), outcome(), said(), TURN_END):
            rows = [variant for variant in variants(row)]
            with self.subTest(row=row["type"]):
                self.assertEqual(self.texts(self.of_claude(*rows, *good))[0], "Reading good.py")
        change = item("FileChange", changes={"a.py": {"type": "add"}})
        started = call("shell", arguments='{"command":["a"]}', input="x")
        for row in (ran("pytest"), change, started, call_ended(), event({"type": "task_complete"})):
            rows = [variant for variant in variants(row)]
            with self.subTest(row=row["payload"]["type"]):
                self.assertEqual(self.texts(self.of_codex(*rows, ran("git log")))[0], "Running git")

    def test_no_marker_from_any_field_reaches_an_answer(self):
        """Every string of every row carries a marker; only allowed file names may come back."""
        def marked(value, key=""):
            if key == "changes":  # Its keys are the file names: another key would be another file.
                return value
            if isinstance(value, dict):
                return {**{name: marked(inner, name) for name, inner in value.items()}, MARK: MARK,
                        "error": MARK, "text": value.get("text", MARK) if key == "text" else MARK}
            if isinstance(value, list):
                return [marked(inner) for inner in value] + [MARK]
            return value

        m = " " + MARK
        claude = [
            tool("Read", {"file_path": f"/{MARK}/allowed.py"}), tool("Edit", {"file_path": MARK + "/no way" + m}),
            tool("Write", {"file_path": "allowed2.py", "content": MARK}), tool(MARK, {"a": MARK}),
            tool("mcp__" + MARK, {"a": MARK}), tool("mcp__playwright__" + MARK, {"url": MARK}),
            tool("Grep", {"pattern": MARK}), tool("WebSearch", {"query": MARK}),
            tool("Agent", {"prompt": MARK, "description": MARK}),
            bash("pytest" + m, description=MARK), outcome(True, result={"stdout": MARK, "stderr": MARK}),
            bash("git commit -m" + m, "c2", description=MARK), bash(MARK + m, "c3"),
            bash("teamctl send" + m + m, "c4"), bash(MARK + "=1 " + MARK, "c5"),
            bash("echo '" + MARK, "c6"), said(MARK), {**TURN_END, "content": MARK},
            {"type": MARK, "timestamp": AT, "message": MARK}, {**TURN_END, "timestamp": MARK},
            {"type": "user", "timestamp": AT, "message": {"content": MARK}},
        ]
        codex = [
            ran("pytest" + m, aggregated_output=MARK, cwd=MARK), ran(MARK), ran("pytest", MARK),
            item("FileChange", changes={MARK + "/allowed.py": {"type": MARK, "diff": MARK}, "x" + m: {}}),
            item("AgentMessage", content=[{"text": MARK}]), item("Reasoning", summary_text=[MARK]),
            item(MARK), item("WebSearch", query=MARK), item("ImageView", path=MARK),
            call("exec", "k1", "custom_tool_call", input=MARK), call(MARK, "k2", arguments=MARK),
            call("shell", "k3", arguments=json.dumps({"command": MARK})),
            call("apply_patch", "k4", "custom_tool_call", input="*** Add File: " + MARK + "/a b\n" + MARK),
            event({"type": "task_complete", "last_agent_message": MARK}), event({"type": MARK}),
        ]
        allowed = {"allowed.py", "allowed2.py", "a file"}
        shown = io.StringIO()
        for family, rows, read in (("claude", claude, self.of_claude), ("codex", codex, self.of_codex)):
            # One row at a time as well, so that no step hides behind the limit of six.
            for number, one in enumerate([[row] for row in rows] + [rows]):
                with self.subTest(family=family, row=number), \
                        contextlib.redirect_stdout(shown), contextlib.redirect_stderr(shown):
                    found = read(*(marked(row) for row in one))
                    answer = json.dumps([found, steps.latest(self.record(family)),
                                         steps.produced(self.record(family))])
                    self.assertNotIn(MARK.lower(), answer.lower())
                    for step in found:
                        self.assertEqual(set(step), {"kind", "text", "at", "result"})
                        self.assertEqual(step["at"], OUT)
                        first, _, name = step["text"].partition(" ")
                        self.assertTrue(name in allowed or (step["kind"], step["text"]) in SENTENCES, step)
            self.assertTrue(found)
        self.assertEqual(shown.getvalue(), "")


SENTENCES = {value for value in vars(steps).values()
             if isinstance(value, tuple) and len(value) == 2 and all(isinstance(v, str) for v in value)}


class TranscriptFile(Fixture):
    ROW = tool("Read", {"file_path": "good.py"})

    def nothing(self, record=None):
        started = time.monotonic()
        self.assertIsNone(steps.latest(record or self.record()))
        self.assertLess(time.monotonic() - started, 1)

    def test_a_link_is_refused_inside_or_out(self):
        for target in (self.root / "outside.jsonl", self.claude / "one" / "inside.jsonl"):
            self.write(target, [self.ROW])
            self.claude_file.unlink(missing_ok=True)
            self.claude_file.symlink_to(target)
            self.nothing()

    def test_a_folder_that_links_out_is_refused(self):
        outside = self.root / "outside"
        outside.mkdir()
        self.write(outside / (SID + ".jsonl"), [self.ROW])
        (self.claude / "two").symlink_to(outside)
        self.nothing()

    def test_a_fifo_or_a_folder_does_not_hold_the_server(self):
        os.mkfifo(self.claude_file)
        self.nothing()
        os.mkfifo(self.codex_file)
        self.nothing(self.record("codex"))
        self.claude_file.unlink()
        self.claude_file.mkdir()
        self.nothing()

    def test_another_owner_is_refused(self):
        self.write(self.claude_file, [self.ROW])
        with patch.object(steps.os, "getuid", return_value=os.getuid() + 1):
            self.nothing()

    def test_a_swap_between_open_and_check_is_refused(self):
        self.write(self.claude_file, [self.ROW])
        other = self.claude / "one" / "other.jsonl"
        self.write(other, [self.ROW])
        real_open = os.open

        def swapped(path, *rest, **named):
            handle = real_open(path, *rest, **named)
            if str(path) == str(self.claude_file):
                os.replace(other, self.claude_file)
            return handle

        with patch.object(steps.os, "open", swapped):
            self.nothing()

    def test_only_a_uuid_is_looked_for(self):
        self.write(self.claude_file, [self.ROW])
        self.write(self.root / "x.jsonl", [self.ROW])
        for session in ("", "../../x", "*", SID + "\n", SID[:-1], None, 7, [SID]):
            with self.subTest(session=session):
                self.nothing(self.record(session_id=session))
        for record in (None, [], "x", {}, self.record("gemini"), self.record(["claude"])):
            with self.subTest(record=record):
                self.assertIsNone(steps.latest(record))

    def test_only_the_last_part_is_read_and_a_cut_row_is_dropped(self):
        long = json.dumps(tool("Read", {"file_path": "cut.py", "pad": "x" * steps.TAIL_BYTES}))
        self.write(self.claude_file, [tool("Read", {"file_path": "old.py"}), long, self.ROW])
        self.assertEqual(self.texts(steps.history(self.record())), ["Reading good.py"])
        self.write(self.claude_file, [self.ROW, long])
        self.nothing()

    def test_a_last_row_without_its_newline_waits(self):
        self.write(self.claude_file, [self.ROW])
        with self.claude_file.open("a") as file:
            file.write(json.dumps(TURN_END))
            file.flush()
            self.assertEqual(steps.latest(self.record())["text"], "Reading good.py")
            file.write("\n")
        self.assertEqual(steps.latest(self.record())["text"], "Finished its turn")

    def test_an_unchanged_file_is_not_read_again(self):
        self.write(self.claude_file, [self.ROW])
        steps.latest(self.record())
        with patch.object(steps, "_tail", side_effect=AssertionError):
            self.assertEqual(steps.latest(self.record())["text"], "Reading good.py")
            self.write(self.claude_file, [self.ROW, TURN_END])
            self.assertIsNone(steps.latest(self.record()))

    def test_a_file_that_moved_is_found_again(self):
        self.write(self.claude_file, [self.ROW])
        steps.latest(self.record())
        (self.claude / "two").mkdir()
        self.claude_file.rename(self.claude / "two" / self.claude_file.name)
        steps._searched.clear()
        self.assertEqual(steps.latest(self.record())["text"], "Reading good.py")

    def test_a_missing_file_is_not_searched_for_at_every_call(self):
        self.nothing()
        with patch.object(steps, "_claude_file", side_effect=AssertionError) as search:
            self.nothing()
            search.assert_not_called()

    def test_the_caches_stay_small(self):
        for number in range(steps.CACHE_LIMIT + 40):
            session = f"{number:08d}" + SID[8:]
            self.write(self.claude / "one" / (session + ".jsonl"), [self.ROW])
            self.assertIsNotNone(steps.latest(self.record(session_id=session)))
        for cache in (steps._transcripts, steps._paths, steps._searched):
            self.assertLessEqual(len(cache), steps.CACHE_LIMIT)

    def test_past_the_deadline_no_work_starts(self):
        self.write(self.claude_file, [self.ROW])
        past = time.monotonic() - 1
        with patch.object(steps.os, "open", side_effect=AssertionError) as opened, \
                patch.object(steps.subprocess, "Popen", side_effect=AssertionError) as started:
            self.assertIsNone(steps.latest(self.record(), past))
            self.assertIsNone(steps.produced(self.record(workdir=str(self.root), base_commit="a" * 40),
                                             past)["files"])
            opened.assert_not_called()
            started.assert_not_called()


class Produced(Fixture):
    def setUp(self):
        super().setUp()
        self.tree = self.root / "tree"
        self.tree.mkdir()
        self.git("init", "-q")
        self.git("config", "user.name", "Nobody")
        self.git("config", "user.email", "nobody@example.invalid")
        self.save("kept.py", "one")
        self.base = self.commit()
        self.save("harbor.py", "two")
        self.commit()

    def git(self, *command, tree=None, check=True):
        done = subprocess.run(["git", "-C", str(tree or self.tree), *command], check=check,
                              stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        return done.stdout.decode().strip()

    def save(self, name, text):
        path = self.tree / name
        path.parent.mkdir(exist_ok=True)
        path.write_text(text)

    def commit(self):
        self.git("add", "-A")
        self.git("commit", "-qm", MARK)
        return self.git("rev-parse", "HEAD")

    def work(self, **more):
        return steps.produced({**self.record(workdir=str(self.tree), base_commit=self.base), **more})

    def assert_unknown(self, answer):
        self.assertEqual([answer[name] for name in ("files", "files_count", "commits_ahead")], [None] * 3)

    def test_a_worker(self):
        self.save("kept.py", "changed")
        self.save("new/lantern.js", MARK)
        self.save("new/eyJtoken", MARK)
        self.save("harbor.py", "again")
        self.write(self.claude_file, [bash("pytest"), outcome(), bash("ls", "c2")])
        self.assertEqual(self.work(), {
            "files": ["a file", "harbor.py", "kept.py", "lantern.js"], "files_count": 4, "commits_ahead": 1,
            "last_test": {"result": "passed", "at": OUT}, "uncommitted_only": False})

    def test_a_lead_gets_only_the_uncommitted_count(self):
        self.save("new.py", "x")
        self.assertEqual(self.work(kind="lead"), {
            "files": [], "files_count": 1, "commits_ahead": None, "last_test": None, "uncommitted_only": True})

    def test_at_most_twenty_names_and_the_full_count(self):
        for number in range(30):
            self.save(f"f{number:02d}.py", "x")
        answer = self.work()
        self.assertEqual((len(answer["files"]), answer["files_count"]), (20, 31))

    def test_a_linked_worktree(self):
        other = self.root / "other"
        self.git("worktree", "add", "-q", str(other), "HEAD")
        (other / "extra.py").write_text("x")
        answer = steps.produced(self.record(workdir=str(other), base_commit=self.base))
        self.assertEqual(answer["files"], ["extra.py", "harbor.py"])

    def test_bad_records_give_unknown(self):
        link = self.root / "link"
        link.symlink_to(self.tree)
        for more in ({"base_commit": "--output=x"}, {"base_commit": "HEAD"}, {"base_commit": self.base + "\n"},
                     {"base_commit": None}, {"base_commit": "a" * 40}, {"workdir": str(link)},
                     {"workdir": "tree"}, {"workdir": str(self.root / "none")}, {"workdir": 7}, {"workdir": "/\0"}):
            with self.subTest(more=more):
                record = {**self.record(workdir=str(self.tree), base_commit=self.base), **more}
                self.assert_unknown(steps.produced(record))

    def test_no_program_from_the_config_runs(self):
        ran_file = self.root / "ran"
        hostile = self.root / "hostile.sh"
        hostile.write_text(f"#!/bin/sh\necho x >> '{ran_file}'\ncat 2>/dev/null\n")
        hostile.chmod(0o755)
        hooks = self.root / "hooks"
        hooks.mkdir()
        for name in ("post-index-change", "pre-commit", "post-checkout", "reference-transaction"):
            shutil.copy(hostile, hooks / name)
        self.save(".gitattributes", "*.py filter=evil diff=evil\n")
        self.commit()
        linked = self.root / "linked"
        self.git("worktree", "add", "-q", str(linked), "HEAD")
        for name, value in (
            ("filter.evil.clean", hostile), ("filter.evil.smudge", hostile), ("filter.evil.process", hostile),
            ("filter.evil.required", "true"), ("diff.evil.textconv", hostile), ("diff.evil.command", hostile),
            ("diff.external", hostile), ("core.fsmonitor", hostile), ("core.hooksPath", hooks),
            ("core.pager", hostile), ("pager.diff-index", hostile), ("pager.ls-files", hostile),
            ("core.sshCommand", hostile), ("gpg.program", hostile), ("core.editor", hostile),
            ("alias.diff-index", "!" + str(hostile)), ("credential.helper", "!" + str(hostile)),
        ):
            self.git("config", name, str(value))
        self.save("kept.py", "two")
        (self.tree / ".git/info/attributes").write_text("*.py filter=evil diff=evil\n")
        ran_file.unlink(missing_ok=True)
        # As new as the index: git cannot trust the time and reads the file through its filter.
        for age in ("as new as the index", "old"):
            if age == "old":
                os.utime(self.tree / "harbor.py", (1, 1))
            for tree in (self.tree, linked):
                for kind in ("worker", "lead"):
                    with self.subTest(age=age, tree=tree.name, kind=kind):
                        answer = self.work(kind=kind, workdir=str(tree))
                        self.assertIsNotNone(answer["files_count"])
                        self.assertFalse(ran_file.exists())
        self.git("diff-index", "HEAD", "--", check=False)
        self.assertTrue(ran_file.exists(), "the fixture is harmless: this test proves nothing")

    def test_a_file_as_new_as_the_index_is_not_read_through_its_filter(self):
        """The command the design first named, with all its flags, fails this test."""
        ran_file = self.root / "ran"
        self.save(".gitattributes", "*.py filter=evil\n")
        self.commit()
        shared, linked = self.root / "shared", self.root / "linked"
        self.git("clone", "-q", "--shared", str(self.tree), str(shared))
        self.assertTrue((shared / ".git/objects/info/alternates").is_file())
        self.git("worktree", "add", "-q", str(linked), "HEAD")
        for tree in (self.tree, linked, shared):
            with self.subTest(tree=tree.name):
                self.git("config", "filter.evil.clean", f"echo x >> '{ran_file}'; cat", tree=tree)
                harbor = tree / "harbor.py"
                index = Path(self.git("rev-parse", "--path-format=absolute", "--git-path", "index", tree=tree))
                now = time.time_ns()
                os.utime(harbor, ns=(now, now))
                self.git("-c", "filter.evil.clean=cat", "add", "harbor.py", tree=tree)
                os.utime(index, ns=(now, now))
                ran_file.unlink(missing_ok=True)
                self.assertEqual(self.work(workdir=str(tree))["files"], [".gitattributes", "harbor.py"])
                self.assertFalse(ran_file.exists())
                self.git("--no-pager", "--git-dir=" + str(tree / ".git"), "--work-tree=" + str(tree),
                         "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null", "diff-index", "-z",
                         "--name-only", "--no-renames", "--no-ext-diff", "--ignore-submodules=all", "HEAD", "--",
                         tree=tree)
                self.assertTrue(ran_file.exists(), "the fixture is harmless: this test proves nothing")

    def test_the_empty_git_folder_is_private_and_goes_at_exit(self):
        shared, private = self.root / "shared-tmp", self.root / "own"
        shared.mkdir()
        private.mkdir(mode=0o700)
        code = ("import os, sys, tempfile, steps; steps.PRIVATE = sys.argv[1]; path = steps._empty_git_dir(); "
                "assert os.path.realpath(tempfile.gettempdir()) == sys.argv[2]; "
                "assert os.listdir(sys.argv[2]) == []; "
                "print(path, oct(os.stat(path).st_mode & 0o777), sorted(os.listdir(path)))")
        done = subprocess.run([sys.executable, "-B", "-c", code, str(private), str(shared)], check=True,
                              stdout=subprocess.PIPE, env={**os.environ, "TMPDIR": str(shared)})
        path, mode, inside = done.stdout.decode().strip().split(" ", 2)
        self.assertEqual(Path(path).parent, private)
        self.assertTrue(Path(path).name.startswith("git-"))
        self.assertEqual((mode, inside), ("0o700", "['HEAD', 'objects', 'refs']"))
        self.assertFalse(os.path.exists(path))

    def test_without_a_private_folder_no_git_starts(self):
        with patch.object(steps, "PRIVATE", None), \
                patch.object(steps.subprocess, "Popen", side_effect=AssertionError) as started, \
                patch.object(steps, "TemporaryDirectory", side_effect=AssertionError) as made:
            for kind in ("worker", "lead"):
                self.assert_unknown(self.work(kind=kind))
            started.assert_not_called()
            made.assert_not_called()
        self.assertEqual(self.work()["files"], ["harbor.py"])

    def test_a_filter_from_the_users_own_config_does_not_run_either(self):
        ran_file = self.root / "ran"
        config = self.root / "global"
        self.git("config", "--file", str(config), "filter.lfs.clean", f"echo x >> {shlex.quote(str(ran_file))}; cat")
        self.save(".gitattributes", "*.py filter=lfs\n")
        self.commit()
        # Leave a real working-tree change for the Map read.
        self.save("harbor.py", "changed since staging\n")
        with patch.dict(os.environ, {"HOME": str(self.root), "XDG_CONFIG_HOME": str(self.root)}):
            os.environ.pop("GIT_CONFIG_GLOBAL")
            config.rename(self.root / ".gitconfig")
            self.assertIsNotNone(self.work()["files_count"])
            self.assertFalse(ran_file.exists())
            # diff-index can report a change from stat data alone. Hash the file through its clean filter.
            clean = self.git("hash-object", "--path=harbor.py", "harbor.py")
            self.assertTrue(ran_file.exists(), "the control read did not run the configured clean filter")
            self.assertEqual(clean, self.git("hash-object", "--no-filters", "harbor.py"))

    def test_a_lazy_fetch_runs_nothing(self):
        ran_file = self.root / "ran"
        hostile = self.root / "fetch.sh"
        hostile.write_text(f"#!/bin/sh\necho x >> '{ran_file}'\n")
        hostile.chmod(0o755)
        for name, value in (
            ("core.repositoryformatversion", "1"), ("extensions.partialClone", "origin"),
            ("remote.origin.url", f"ext::{hostile}"), ("remote.origin.promisor", "true"),
            ("remote.origin.partialclonefilter", "blob:none"), ("protocol.ext.allow", "always"),
        ):
            self.git("config", name, value)
        missing = self.git("rev-parse", self.base + "^{tree}")
        (self.tree / ".git/objects" / missing[:2] / missing[2:]).unlink()
        self.assert_unknown(self.work())
        self.assertFalse(ran_file.exists())
        self.git("diff-tree", "-r", self.base, "HEAD", "--", check=False)
        self.assertTrue(ran_file.exists(), "the fixture is harmless: this test proves nothing")

    def test_the_config_cannot_point_at_another_folder(self):
        elsewhere = self.root / "elsewhere"
        elsewhere.mkdir()
        (elsewhere / "private.py").write_text("x")
        self.git("config", "core.worktree", str(elsewhere))
        self.assertEqual(self.work()["files"], ["harbor.py"])

    def test_a_folder_without_git_does_not_use_its_parent(self):
        inner = self.tree / "inner"
        inner.mkdir()
        self.assert_unknown(steps.produced(self.record(workdir=str(inner), base_commit=self.base)))

    def test_inherited_git_settings_are_not_passed_on(self):
        other = self.root / "nowhere"
        with patch.dict(os.environ, {"GIT_DIR": str(other), "GIT_INDEX_FILE": str(other),
                                     "GIT_EXTERNAL_DIFF": "x"}):
            self.assertEqual(self.work()["files"], ["harbor.py"])

    def fake_git(self, body):
        fake = self.root / "git.sh"
        fake.write_text("#!/bin/sh\n[ \"$1\" = warm ] && exit\n" + body)
        fake.chmod(0o755)
        subprocess.run([str(fake), "warm"], check=True)  # macOS checks a new script at its first start.
        return patch.object(steps, "GIT_PATH", str(fake))

    def test_a_slow_git_is_killed_with_its_children(self):
        pid_file = self.root / "pid"
        body = f"sleep 30 &\necho $! > '{pid_file}'\nwait\n"
        with self.fake_git(body), patch.object(steps, "GIT_TIMEOUT", 1.5):
            started = time.monotonic()
            self.assert_unknown(self.work())
            self.assertLess(time.monotonic() - started, 5)
        child = int(pid_file.read_text())
        for _ in range(50):
            try:
                os.kill(child, 0)
            except ProcessLookupError:
                return
            time.sleep(0.1)
        self.fail("a child of git is still running")

    def test_too_much_output_gives_unknown(self):
        with self.fake_git("exec yes\n"), patch.object(steps, "GIT_TIMEOUT", 20):
            started = time.monotonic()
            self.assert_unknown(self.work())
            self.assertLess(time.monotonic() - started, 15)


unittest.main(argv=["map-steps", *sys.argv[1:]])
PY

"""Recent activity uses local reflog evidence without requiring a network or GitHub."""
import os
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory
from time import time
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "config/wolfmux/map"))

from git_activity import GitActivity, branch_events


class GitActivityTests(unittest.TestCase):
    def setUp(self):
        folder = TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.repo = Path(folder.name)
        self.git("init", "-q", "-b", "ai/map/agent")
        self.git("commit", "-q", "--allow-empty", "-m", "private subject")
        self.commit = self.git("rev-parse", "HEAD")

    def git(self, *args):
        env = {key: value for key, value in os.environ.items() if not key.startswith("GIT_")}
        env.update({"GIT_CONFIG_GLOBAL": os.devnull, "GIT_CONFIG_NOSYSTEM": "1"})
        return subprocess.check_output(
            ["git", "-C", self.repo, "-c", "core.hooksPath=/dev/null", "-c", "user.name=Fixture",
             "-c", "user.email=fixture@example.invalid", *args], text=True, env=env,
        ).strip()

    def read(self, branch="ai/map/agent", worktree=None):
        return branch_events(str(worktree or self.repo), branch, int(time()) - 180, int(time()) + 2, budget=30)

    def test_commit_and_push_reflogs_only_export_timestamp_and_commit(self):
        self.git("update-ref", "--create-reflog", "-m", "update by push", "refs/remotes/origin/ai/map/agent", self.commit)
        self.git("update-ref", "--create-reflog", "-m", "fetch", "refs/remotes/backup/ai/map/agent", self.commit)
        self.git("update-ref", "--create-reflog", "-m", "update by push", "refs/remotes/origin/ai/map/other", self.commit)
        self.git("update-ref", "-m", "reset: moving HEAD", "refs/heads/ai/map/agent", self.commit)
        result = self.read()
        self.assertEqual([(kind, commit) for kind, commit, _ in result],
                         [("git_commit", self.commit), ("git_push", self.commit)])
        self.assertTrue(all(type(at) is int for _, _, at in result))

    def test_sorted_tracking_refs_do_not_hide_a_recorded_push(self):
        branch = "ai/map/agent"
        for index in range(6):
            self.git("update-ref", "--create-reflog", "-m", "fetch",
                     f"refs/remotes/archive{index}/{branch}", self.commit)
        self.git("update-ref", "--create-reflog", "-m", "update by push", f"refs/remotes/origin/{branch}", self.commit)
        self.assertIn(("git_push", self.commit), [(kind, commit) for kind, commit, _ in self.read()])

    def test_linked_worktree_and_separate_branch(self):
        lane = self.repo / "lane"
        self.git("worktree", "add", "-q", "-b", "ai/map/lane", lane)
        self.assertEqual(self.read("ai/map/lane", lane), [])
        self.assertEqual([event[0] for event in self.read(worktree=lane)], ["git_commit"])

    def test_unrecorded_or_invalid_branch_has_no_events(self):
        self.assertEqual(self.read("--all"), [])
        self.assertEqual(self.read("../../HEAD"), [])
        self.assertEqual(self.read("missing"), [])
        self.assertEqual(branch_events(str(self.repo), "ai/map/agent", 1, 2, budget=30), [])

    def test_expired_budget_does_not_return_an_empty_success(self):
        with self.assertRaises(subprocess.TimeoutExpired):
            branch_events(str(self.repo), "ai/map/agent", 1, 2, budget=0)

    def test_remote_reflog_timeout_is_distinct_from_a_complete_read(self):
        timeout = subprocess.TimeoutExpired("git reflog", 0.6)
        remote = b"refs/remotes/origin/ai/map/agent"
        with patch("git_activity._git", side_effect=[b"", remote, timeout]):
            with self.assertRaises(subprocess.TimeoutExpired):
                branch_events(str(self.repo), "ai/map/agent", 1, 2)


class GitActivitySamplerTests(unittest.TestCase):
    def setUp(self):
        self.clock = 100
        self.stamp = 1800000000
        self.jobs = []
        clock = patch("git_activity.monotonic", side_effect=lambda: self.clock)
        wall = patch("git_activity.time", return_value=self.stamp)
        worker = patch("git_activity.Thread", side_effect=self.defer)
        for patcher in (clock, wall, worker):
            patcher.start()
            self.addCleanup(patcher.stop)
        self.sample = GitActivity()
        self.addCleanup(self.sample.close)
        self.row = ("git_commit", "d" * 40, self.stamp)

    def defer(self, target, args, daemon):
        class Job:
            def start(job):
                self.jobs.append((target, args))
        return Job()

    def run_round(self, agents):
        self.sample.view(agents, {})
        target, args = self.jobs.pop(0)
        target(*args)
        return self.sample.view(agents, {})

    def test_current_registrations_control_attribution_even_when_cached(self):
        branch = {"workdir": "/fixture/agent", "_activity_branch": "ai/map/agent"}
        agents = {"p/alpha/lead": branch, "p/beta/lead": branch}
        with patch("git_activity.branch_events", return_value=[self.row]):
            rows = self.run_round(agents)
        self.assertEqual(len(rows), 1)
        self.assertEqual(rows[0]["agents"], ["p/alpha/lead", "p/beta/lead"])
        public = self.sample.view(agents, {"p/alpha/lead": {"private": True}})
        self.assertEqual(public[0]["agent"], "p/beta/lead")
        self.assertNotIn("agents", public[0])
        self.assertEqual(self.sample.view({}, {}), [])

    def test_timeout_preserves_complete_rows_and_retries_first(self):
        calls = []
        agents = {f"p/team/{name}": {"workdir": f"/fixture/{name}", "_activity_branch": "work"}
                  for name in ("alpha", "bravo", "charlie")}

        def read(tree, branch, since, until):
            calls.append(tree.rsplit("/", 1)[-1])
            if calls[-1] == "alpha" and calls.count("alpha") in (2, 3):
                raise subprocess.TimeoutExpired("git reflog", 0.6)
            return [self.row]

        with patch("git_activity._BATCH", 2), patch("git_activity.branch_events", side_effect=read):
            first = self.run_round(agents)
            self.clock += 5
            second = self.run_round(agents)
            self.clock += 5
            third = self.run_round(agents)
            self.clock += 5
            self.run_round(agents)
        self.assertIn("p/team/alpha", [row["agent"] for row in first])
        self.assertEqual(second, third)
        self.assertIn("p/team/alpha", [row["agent"] for row in second])
        self.assertEqual(calls[:6], ["alpha", "bravo", "charlie", "alpha", "alpha", "bravo"])
        self.assertEqual(calls[6:8], ["charlie", "alpha"])


if __name__ == "__main__":
    unittest.main()

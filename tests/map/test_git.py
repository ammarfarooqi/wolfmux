"""Below whom git runs for an act of the Map (lib/map-git.sh): a real act, a real tmux server, real hooks."""

import os
import subprocess
import time
import unittest

from test_act import ActCase

# Writes its own process and every one above it, up to the first of the Mac.
CHAIN = """#!/bin/sh
p=$$
while [ "${p:-0}" -gt 1 ]; do
  echo "$p"
  p=$(ps -o ppid= -p "$p" | tr -d ' ')
done >"%s"
"""


class GitBelowTheServer(ActCase):
    def setUp(self):
        self.socket = f"wm-git-{os.getpid()}"
        super().setUp()
        self.addCleanup(self.tmux, "kill-server")
        self.tmux("new-session", "-d", "sleep 100")
        self.server = int(self.tmux("display-message", "-p", "#{pid}"))
        (self.root / "file.txt").write_text("one\n")
        self.git("add", "-A")
        self.git("-c", "user.name=t", "-c", "user.email=t@example.invalid", "commit", "-qm", "one")

    def environment(self, **extra):
        return super().environment(**{"WOLFMUX_TMUX_SOCKET": self.socket, **extra})

    def tmux(self, *words):
        return subprocess.run(["tmux", "-L", self.socket, "-f", "/dev/null", *words], stdout=subprocess.PIPE,
                              stderr=subprocess.DEVNULL, text=True, check=False).stdout

    def git(self, *words):
        return subprocess.run(["git", "-C", self.root, *words], check=True, stdout=subprocess.PIPE, text=True).stdout

    def program(self, text, name="hooks/post-checkout"):
        path = self.root / ".git" / name
        path.parent.mkdir(exist_ok=True)
        path.write_text(text)
        path.chmod(0o755)
        return path

    def chain(self):
        return [int(line) for line in (self.work / "chain").read_text().split()]

    def new_tree(self, branch="new"):
        """One signed act that makes a worktree, as adding an agent does."""
        return self.reply(self.asked({"note": branch, "mode": "tree"}, act="example-start"))

    def assertBelowTheServer(self, chain):
        act = int((self.folder / "example-pid").read_text())
        self.assertIn(self.server, chain)
        self.assertNotIn(act, chain, chain)
        self.assertNotIn(os.getpid(), chain, chain)

    def test_a_hook_runs_below_the_tmux_server_and_not_below_the_act(self):
        self.program(CHAIN % (self.work / "chain"))
        done = self.new_tree()
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
        self.assertEqual((self.folder / "tree/file.txt").read_text(), "one\n")
        self.assertBelowTheServer(self.chain())

    def test_a_filter_runs_there_too(self):
        filters = self.program((CHAIN % (self.work / "chain")) + "cat\n", "smudge")
        self.git("config", "filter.look.smudge", str(filters))
        (self.root / ".git/info").mkdir(exist_ok=True)
        (self.root / ".git/info/attributes").write_text("*.txt filter=look\n")
        done = self.new_tree()
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
        self.assertEqual((self.folder / "tree/file.txt").read_text(), "one\n")
        self.assertBelowTheServer(self.chain())

    def test_a_terminal_runs_git_itself(self):
        self.program(CHAIN % (self.work / "chain"), "look")
        self.git("config", "core.fsmonitor", str(self.root / ".git/look"))
        self.stand("terminal")
        done = subprocess.run(["/bin/bash", "-c", 'ROOT="$1"; for part in provider-env common registry tmuxctl worktree map-git; do '
                               '. "$WOLFMUX_HOME/lib/$part.sh"; done; gitr status --porcelain', "x", self.root],
                              env=self.environment(), stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, check=False)
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertIn(os.getpid(), self.chain())
        self.assertNotIn(self.server, self.chain())

    def test_the_words_of_git_reach_no_shell_and_no_tmux(self):
        mark = self.work / "ran"
        branch = f"a#(touch${{IFS}}{mark})'$(touch${{IFS}}{mark})"
        done = self.new_tree(branch)
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
        self.assertFalse(mark.exists())
        self.assertIn(branch, self.git("branch", "--list", "--format=%(refname:short)").splitlines())

    def run_git(self, script, **extra):
        """map_git as an act has it, in a shell of its own."""
        text = ('set -euo pipefail; for part in provider-env common registry tmuxctl worktree map-git; do '
                '. "$WOLFMUX_HOME/lib/$part.sh"; done; map_git_on; map_git_on; ROOT="$1"; ' + script)
        return subprocess.run(["/bin/bash", "-c", text, "x", self.root], env=self.environment(**extra), cwd=self.root,
                              input="given", stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, check=False, timeout=60)

    def test_output_exit_code_directory_and_environment_are_git_s_own(self):
        self.git("config", "alias.tell", '!printf "%s|%s|%s" "$1" "$SHOWN" "$(pwd)"; printf bad >&2; cat; exit 7 #')
        done = self.run_git('rc=0; "$GIT_BIN" tell "two  words" || rc=$?; exit "$rc"', SHOWN="a\nb")
        self.assertEqual((done.returncode, done.stderr), (7, "bad"))
        self.assertEqual(done.stdout.split("|")[1:], ["a\nb", str(self.root)])
        self.assertEqual(list(self.work.glob("wolfmux-map-git.*")), [])

    def test_a_hook_that_hangs_is_ended_with_everything_it_started(self):
        self.program(f"#!/bin/sh\nsleep 50 &\necho $! >{self.work}/child\nsleep 50\n")
        begun = time.monotonic()
        done = self.run_git('MAP_GIT_SECONDS=1; rc=0; gitr worktree add -q -b late "$ROOT/../late" || rc=$?; exit "$rc"')
        self.assertEqual(done.returncode, 124, done.stderr)
        self.assertIn("did not end within 1 seconds", done.stderr)
        self.assertLess(time.monotonic() - begun, 15)
        child = int((self.work / "child").read_text())
        self.assertNotEqual(subprocess.run(["ps", "-p", str(child)], stdout=subprocess.DEVNULL, check=False).returncode, 0)

    def test_without_a_server_git_is_not_run_at_all(self):
        self.program(CHAIN % (self.work / "chain"))
        self.tmux("kill-server")
        done = self.run_git('rc=0; gitr worktree add -q -b none "$ROOT/../none" || rc=$?; exit "$rc"')
        self.assertEqual(done.returncode, 125, done.stderr)
        self.assertIn("could not be run", done.stderr)
        self.assertFalse((self.work / "chain").exists())
        self.assertNotIn("none", self.git("branch", "--list"))
        self.assertEqual(self.tmux("list-sessions"), "")

    def test_no_answer_of_git_is_not_taken_for_a_clean_tree(self):
        script = ('. "$WOLFMUX_HOME/lib/disk.sh"; disk_confined() { :; }; fake() { case "$*" in *status*) return 125 ;; esac; map_git "$@"; }; '
                  'GIT_BIN=fake; if disk_cleanable "$ROOT" x "$ROOT"; then echo clean; else echo "$DISK_SKIP_REASON"; fi')
        self.assertIn("could not say", self.run_git(script).stdout)


if __name__ == "__main__":
    unittest.main()

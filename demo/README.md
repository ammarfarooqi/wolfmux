# Launch demo (t194)

Two versions. Read which one you have before you use it.

## Live (main): live agents, no script

A real lead and a real worker (both Claude Code, Sonnet) work in a tiny sample project.
The sentence the video shows (fixed by the CTO, word for word):

> Live agents. The sample project uses GitHub's standard Python .gitignore, unchanged. It ignores lib/, and our task asks for a file there, so this mistake is easy to make. Shown: run N of N.

(N of N is filled with the real numbers.) One prompt is typed into the lead pane, by `live.sh`, and nothing else. It does not tell
anyone to fail, and nothing in any prompt hints at a failure.

- `live.sh`: first checks that teamctl would accept this terminal as a human one (Terminal or iTerm, not tmux, VS Code or an agent; `--dry-run` prints the result too). Starts the team in its own tmux server, records, keeps at most 3 tries and at most 60 minutes in all (both fixed in the code), ends the team. Run it as `bash /tmp/demo/live.sh` (`--dry-run` prints every command and changes nothing).
- `viewer.sh`: what is recorded. It redraws the last lines of the lead pane and the worker pane (`tmux capture-pane`, plain text).
- `record.py`: writes the cast (asciicast v2). Text only.
- `leakcheck.py`: fails on the account name, real home path, host names, any email and a few words. It has a self-test that plants each kind of leak.
- Run count: `<launch folder>/out/live.runs` ("N of N": how many tries it took before one showed a true failed verify that was fixed and accepted).
- Stop it with Ctrl-C. Do not close the window. A closed window leaves the clean-up without a terminal: `teamctl` then refuses `destroy` (exit 77). The agents are stopped, but the worktree, branch and records stay. Remove them by hand from Terminal or iTerm: `cd <folder of the try> && WOLFMUX_TMUX_SOCKET=demo teamctl destroy --purge --yes --force`. The error is in `<launch folder>/out/signal.log`.
- The Mac is kept awake during the run (`caffeinate -i -w <script pid>`, started at Enter, ends with the script). The opening text shows a power line, and warns if the Mac is on battery (plug in the charger). It warns; it does not refuse. Keep the lid open: `caffeinate -i` does not stop sleep when the lid is closed.
- If no try works in 3 tries or 60 minutes, the result says "no live take, we use the scripted version".
- Deny file: the sample project carries `.claude/settings.json` (`sample/claude-settings.json`) that denies `teamctl spawn`, `start`, `policy`, `destroy`, and any `--spawn` or `--repo`, so the agents cannot start teams or point a worker at another repo. Deny rules also hold under `--dangerously-skip-permissions` (https://code.claude.com/docs/en/permission-modes) and apply before folder trust (https://code.claude.com/docs/en/settings). They match the command text only: `env teamctl spawn` or `bash -c` would pass (https://code.claude.com/docs/en/permissions). So they are a seatbelt. The real guard is the check before destroy: if any worker path is outside the sample folder or its own team's worktree folder, nothing is purged; only the demo tmux server is ended. No purge command is printed then; the script tells you to look first (`teamctl status` in that folder).
- No password, key or login is needed: the agents reuse this Mac's existing Claude login. The only prompt is the folder-trust question, which `live.sh` answers with Enter.

What was changed on screen, openly: the real home folder is shown as `/Users/demo`, `/private/tmp` as `/tmp`, the start lines are hidden, the screen is cut to 100x12 and wrapped lines are joined.
Blank lines are dropped by `viewer.sh` (it prints only the lines with text, so the recorded screen is shorter than the real pane). Waiting time is cut by the renderer (silences over 4 s become 1 s, and the video says
"waiting time cut" while it does). Nothing is reordered and no output is changed.

## Scripted fallback: real teamctl commands, driven by a script, no live agents

`setup.sh` and `run-demo.sh`. Real `teamctl` commands and their real output, typed by a script,
no live agents. The panes run `tests/stub-agent`, a stand-in for the agent program, only so that
each role has a real tmux pane (teamctl proves who is calling by the pane). The title card of
the video says this. It was recorded on a GitHub Actions macOS runner.

## Rendering

Only from the cast file, on the standard macOS runner (`.github/workflows/demo.yml`, branch
`demo/record`, never merged): `render.py` (pyte + Pillow) makes frames, `ffmpeg` makes `demo.mp4`
and `demo.gif`. No login, token or key is used. Nothing is rendered on a laptop.

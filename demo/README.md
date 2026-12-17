# Launch demo (t194)

Two versions. Read which one you have before you use it.

## Live (main): live agents, no script

A real lead and a real worker (both Claude Code, Sonnet) work in a tiny sample project.
The sentence the video shows (fixed by the CTO, word for word):

> Live agents. The sample project uses GitHub's standard Python .gitignore, unchanged. It ignores lib/, and our task asks for a file there, so this mistake is easy to make. Shown: run N of N.

(N of N is filled with the real numbers.) One prompt is typed into the lead pane, by `live.sh`, and nothing else. It does not tell
anyone to fail, and nothing in any prompt hints at a failure.

- `live.sh`: starts the team in its own tmux server, records, keeps at most 5 runs, ends the team. Run it as `bash /tmp/demo/live.sh` (`--dry-run` prints every command and changes nothing).
- `viewer.sh`: what is recorded. It redraws the last lines of the lead pane and the worker pane (`tmux capture-pane`, plain text).
- `record.py`: writes the cast (asciicast v2). Text only.
- `leakcheck.py`: fails on the account name, real home path, host names, any email and a few words. It has a self-test that plants each kind of leak.
- Run count: see `live.runs` (how many runs it took before one showed a true failed verify that was fixed and accepted).

What was changed on screen, openly: the real home folder is shown as `/Users/demo`.
Waiting time is cut by the renderer (silences over 4 s become 1 s, and the video says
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

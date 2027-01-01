---
title: "Disk cleanup: prune, reclaim, finish"
description: What a Wolfmux worktree costs on disk, and how stop, prune, reclaim, finish, keep, remove and destroy give it back without deleting work you have not saved.
order: 90
---

Every teammate works in its own git worktree, and a worktree holds a copy of your tracked files plus whatever the agent installs and builds. Left alone, that fills a disk. This page explains what a lane costs, which commands give the space back, the gates that stop Wolfmux from deleting work, and the record it keeps of every deletion.

## What a lane costs

A lane is one teammate's worktree and branch. The `.git` directory is shared, never copied. The lead costs nothing on disk, because it works in your own checkout.

| What | Disk |
|------|------|
| each teammate | a checkout of your tracked files, plus whatever it installs or builds inside (`node_modules`, `.venv`, build output) |
| the lead | nothing |
| teamctl's records | a few KB per team |
| the agents' Claude Code transcripts | some MB, under `~/.claude/projects/` |

One measured lane carried 2.3 GB of `node_modules`, 0.9 GB of `.next` and half a gigabyte of copied assets. 27 parked lanes of one project reached 65 GB, and the disk filled. Most of a lane is often tracked files, not build output, and those come back only when the lane is removed.

```bash
teamctl status                       # free disk, and what this team's lanes take
teamctl teams                        # measures it, team by team
```

`status` never measures, because a `du` over many lanes takes seconds. `teamctl teams` is the command that measures.

## Who takes what

| Command | Takes |
|---------|-------|
| `teamctl stop <role>` | the lane's build output, `node_modules` included (policy `auto-prune`, on by default). It also removes the whole lane when the lane is finished (policy `auto-reclaim`, on by default). |
| `teamctl prune` | the same build output, for every parked lane of the team. |
| `teamctl reclaim` | the whole lane (worktree, branch, record) of every parked lane that is finished, and nothing of a lane that is not. |
| `teamctl finish` | every finished lane, then the team itself. |
| `teamctl keep <role>` | nothing. It protects a lane from automatic sweeping and reclaiming. |
| `teamctl remove <role>` | everything of one stopped teammate: worktree, branch and record. |
| `teamctl destroy` | ends the session. It parks every lane, so it sweeps build output. |
| `teamctl destroy --worktrees` | also removes clean worktrees and fully merged branches. |
| `teamctl destroy --purge` | the whole team, after showing what would be lost. |

With `teamctl policy auto-prune off`, `stop` takes build caches such as `.next`, `dist` and `target` but keeps `node_modules`.

## Prune

```bash
teamctl prune --dry-run              # what the parked lanes hold, deleting nothing
teamctl prune                        # take it
teamctl prune --keep-node-modules    # build caches only, so a restart stays cheap
teamctl prune --all-teams --dry-run  # every team of every project on this machine
```

`prune --all-teams` is yours alone to run, from a terminal with no `TEAM_ROLE`. A lead is refused with exit 77. If a lane's record says it is running but tmux shows no pane for it, prune stops the whole sweep and touches nothing.

## Reclaim and its gates

`teamctl reclaim` removes a finished parked lane: its worktree, branch and record. Parking a lane asks the question by itself, and so does every other parked lane of the team at that moment. `teamctl reclaim --dry-run` shows the answer for every lane without deleting anything, and anyone may run it.

A lane goes only when all of these hold. They are asked cheapest first, and a check that cannot be answered keeps the lane.

| Gate | What it requires |
|------|------------------|
| 1. Parked | The lane is not running. |
| 2. Not kept | `teamctl keep` does not protect it. |
| 3. Nothing uncommitted | No change to a tracked file, and no untracked file that is not build output. |
| 4. HEAD on its branch | The worktree's `HEAD` is the tip of the lane's branch. A detached `HEAD` holds commits no branch leads back to. |
| 5. Content in main | The branch's content is in main, in `origin/main`, in the branch the lane was cut from, or in the branch checked out in your repository. Merged, cherry-picked and squashed all count. |
| 6. No stash | No stash entry was made on the lane's branch. |
| 7. Task closed | Under the lane's own name there is no task that is not closed, and at least one that is. A lane with no task at all stays. |
| 8. No open pull request | `gh pr list --head <branch> --state open` comes back empty. No `gh`, or no answer in 45 seconds, keeps the lane. |

A lane that stays says why. `teamctl status` prints a line under its row, such as `holding 1.9 GB: unmerged at 6c3143f`. A squash merge can be missed if main changed a line right next to the branch's change. That lane is kept as `unmerged`, which errs toward disk and never toward work. `teamctl remove <role>` is how it goes.

## Finish

`teamctl finish` is how a lead says the team is done. It parks every lane, asks each one the reclaim gates, and asks the store for every task of the team. If no lane is left and no task is open, the team goes: its records, its state directory and its session. If something still holds it, the session ends and the team stays, with the reason, and the next `reclaim --all-teams` finishes it. `finish --dry-run` deletes nothing. Transcripts are never deleted.

Only `finish` ever takes a team, because a crashed lead and a finished one look alike from outside.

## Keep, remove, destroy

```bash
teamctl keep sam                     # before stopping a teammate you will restart
teamctl keep                         # which lanes are protected right now
teamctl policy auto-reclaim off      # this team: nothing is removed unless you run reclaim
teamctl remove qa                    # one stopped teammate
teamctl remove research --force      # even though it holds work (lists it, asks once)
teamctl destroy --team review           # first: only a stopped team is deleted
teamctl destroy --team review --purge   # look, ask, then delete the whole team
```

`remove` refuses a lane that holds commits your branch does not have or files somebody wrote, and lists them. `destroy --purge` prints every teammate with its size, its uncommitted files and the commits your branch lacks, plus the total it frees, before touching anything. `--force` deletes anyway. It refuses a running team, and stops when the team changed since that report. Gone afterwards: every worktree, the team's `ai/…` branches, its records and its teammates' Claude Code transcripts (`--keep-transcripts` keeps those). `--memory` also deletes the lead's memory folder, for you alone.

`WOLFMUX_AUTO_RECLAIM=off` in `~/.config/wolfmux/config` sets the default for every team.

## The heavy lock

A build runs in whatever shell started it, not in the lane's pane, so `stop` cannot see it. The signal is the machine's heavy lock, `~/.wolfmux/machine-heavy.lock`. While it is held, the lane keeps its build output. Take the lock with `teamctl heavy`:

```bash
teamctl heavy --timeout 600 npm test         # hold the lock; give up after ten minutes (exit 75)
```

It returns the command's own exit status. If you take the lock by hand, write `lockf -k`: without `-k`, `lockf` deletes the file and the exclusion silently breaks.

## Spawn guard

`teamctl spawn` checks free disk first. Under `disk-min-gb` (default 20) it refuses and names the number. `teamctl policy disk-guard warn` makes it a warning, `off` removes the check, and `teamctl policy disk-min-gb <n>` moves the limit.

## The record: reclaimed.jsonl

Every sweep is appended to `~/.wolfmux/state/reclaimed.jsonl`, with the time, project, team, lane, kilobytes, trigger and directory names. A removed lane is a line marked `"event": "lane-removed"`, which carries its `branch` and `tip` sha. The line is written before anything is deleted. Before a branch goes, its sha is also printed. A removed lane comes back with `git branch <name> <sha>` for as long as git keeps the unreachable commits (two weeks by default).

```bash
jq -r 'select(.event == "lane-removed") | "\(.ts) \(.team)/\(.role) \(.trigger): git branch \(.branch) \(.tip)"' ~/.wolfmux/state/reclaimed.jsonl
```

## What is never deleted

- A name that is not on the build-output list, and any path git tracks.
- A worktree with uncommitted changes, or untracked files that are not build output.
- A running lane, your own checkout, or anything outside the worktree directory wolfmux made for that lane.
- Other branches, store data, other teams, and the lead's own conversations.

Removal never passes `--force` to git and never falls back to `rm -rf`. A worktree git will not remove is a lane that stays.

## Related pages

- [Teams, workspaces and git worktrees](/wiki/teams-and-worktrees/)
- [Restore teams after a reboot](/wiki/restore-after-reboot/)
- [Commands](/wiki/commands/)
- [Troubleshooting](/wiki/troubleshooting/)
- [Full usage reference: disk](/docs/usage/)

---
title: Restore teams after a reboot
description: How teamctl restore brings your Wolfmux leads back after a reboot or crash, what it restores and skips, its options, and how to restart a lead by hand.
order: 100
---

After a reboot or crash no team is running. `teamctl restore` brings back the teams that were running at the last status-bar snapshot, one lead at a time. This page covers what it does, its options, what it restores and what it leaves alone, and how to restart a lead by hand when restore skips it.

## Run it

Run it from your own terminal:

```bash
teamctl restore --dry-run     # show the plan, change nothing
teamctl restore               # show the plan, ask once, then restore
teamctl restore --yes         # skip the question
teamctl restore --no-tabs     # do not open iTerm2 tabs
```

| Option | Does |
|--------|------|
| `--dry-run` | Prints the plan and the reasons for skips. Changes nothing. Anyone may use it. |
| `--yes` | Skips the confirmation. Without it, Enter continues and anything else aborts. |
| `--no-tabs` | Skips opening iTerm2 tabs, so you attach yourself. |

Only you may run a real restore. With a CTO team, or a delivery policy on in the project, it has to be typed in Terminal, iTerm2, Ghostty or Alacritty, outside tmux; anywhere else it stops once, before anything starts, and says so. `teamctl start` asks for the same. The orphan steward may also run it, for teams you founded in its own project. Other agents get exit 77.

## What restore does

1. It reads the snapshot the status bar saved.
2. It prints the plan and asks once.
3. It restarts leads one at a time. Before each start it waits for at least 25% free memory and a load of 20 or less, giving up after ten minutes and reporting the teams it could not start. After each start it waits for the lead's session record, or 90 seconds with a live pane.
4. Each restored lead gets a message in the store and one nudge.
5. It opens iTerm2 tabs in the saved order, skipping sessions that are already attached.

The status bar writes the snapshot, `~/.wolfmux/state/running.json`, at most once a minute while a client is attached. After a tmux server change it keeps the previous view in `running.prev.json`, so attaching one team after a crash does not erase the others. Restore logs its actions in `~/.wolfmux/state/restore.log` and in each team's event log.

## What is restored, and what is not

| Restored | Skipped or left alone |
|----------|-----------------------|
| leads of teams that were running at the last snapshot | leads that are already up |
| a Claude lead, in its stored conversation, when its transcript exists | teams you ended on purpose since the snapshot, and removed teams |
| a Codex lead, with `--continue` | an orphaned team that is not in the snapshot (it stays down) |
| | a Claude lead with no stored conversation id |
| | every teammate: workers stay parked |

A Claude lead with no stored id is skipped because `--continue` could open another lead's conversation in the shared folder. The plan and the final report show how to bring it back by hand. A stored id with no transcript is reported, and the lead starts fresh under that same id.

If you run restore again after an interruption, it skips the leads already back. If iTerm2 is not running or macOS Automation is refused, the report prints the attach commands for you to run. Restore installs no login item. You choose when to run it.

## Restart a lead by hand

```bash
teamctl restart lead --team <name> --resume <session-id>
teamctl restart lead --continue          # the first team: its own last conversation
teamctl restart backend --continue       # then each teammate
```

`teamctl status --json` prints the stored conversation id per agent (`.agents[].session_id`).

## `--continue` and `--resume`

Every Claude-family agent is given its own conversation id when it starts. `--continue` reopens exactly that conversation, so with several teams in one project each lead comes back in its own. `--resume <session-id>` pins a different one, is stored, and wins over `--continue`.

| Case | What `--continue` does |
|------|------------------------|
| the agent never said a word (no transcript) | starts that conversation fresh, under the same id, and says so in the pane |
| no id on record | the newest conversation in that folder, with one warning line. In a shared folder that is a guess, so pin one with `--resume`. |
| a Claude lead after a Codex lead led the team | the last Claude lead's own conversation |
| a Codex-family agent (`astra`, `codex:<id>`) | `resume --last`. `--resume` is refused for it (exit 64). |

`--resume` of an id with no transcript anywhere is refused before anything restarts. So is an id that another agent of the project has on record, because two agents in one conversation write over each other.

## When a lead hit a usage limit

The policy `restore-on-limit` decides what happens when a restored lead's transcript reports a usage limit:

```bash
teamctl policy restore-on-limit report    # the default: the limit is reported, for you to handle
teamctl policy restore-on-limit opus      # restart that lead once on Opus, same conversation
```

`WOLFMUX_RESTORE_ON_LIMIT` in `~/.config/wolfmux/config` sets the default for teams that have not set the policy.

## Bring back one teammate

`teamctl start` with an exited lead puts it back in place and leaves the workers alone. After a reboot, restart a teammate with `teamctl restart <role> --continue`: it keeps the same worktree and branch, and `--continue` resumes its own conversation. Without either flag it starts a new conversation. To end a team on purpose, use `teamctl destroy`.

## Related pages

- [Teams, workspaces and git worktrees](/wiki/teams-and-worktrees/)
- [Mail, tasks and memory](/wiki/mail-tasks-and-memory/)
- [Commands](/wiki/commands/)
- [Troubleshooting](/wiki/troubleshooting/)
- [Full usage reference](/docs/usage/)

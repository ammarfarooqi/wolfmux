---
title: Teams, workspaces and git worktrees
description: How Wolfmux lays out a lead and its teammates in workspaces, gives each one a git branch and worktree, runs several teams per project, and reports status.
order: 35
---

A Wolfmux team is one lead agent and any number of teammates. Each one is a real CLI in its own pane, and each teammate works on its own git branch in its own worktree. This page covers how a team is laid out, how worktrees and branches are made and guarded, how several teams share a project, and how you keep track of them.

## The lead and the teammates

The lead is the wolf (🐺). Its pane is the large one on the left, with an amber border whether it has focus or not. Every teammate is a dog of the pack (🐶). Teammate panes are stacked on the right with grey borders (blue when focused).

Pane borders read `🐺 lead · <model>` and `🐶 <role> · <model>`. The status line starts with `🐺 WOLFMUX`, and the terminal tab is titled `🐺 <session>`.

The lead plans, delegates and reviews. Teammates implement. Any model can sit in any seat, and a team can mix them. Only the lead (and you, at your own terminal) may run `start`, `stop`, `restart`, `model`, `remove`, `destroy`, `approve`, `deny` and change the policy. A teammate that tries gets exit 77.

## One branch and one worktree per teammate

```bash
teamctl spawn backend glm53
teamctl spawn qa flash
```

Each `spawn` creates a branch and a git worktree, then a pane that runs the agent. By default the branch is `ai/<role>-<timestamp>` (or `ai/<team>/<role>-<timestamp>` in a named team), cut from the lead's current `HEAD` or from `--base <ref>`. The worktree lives outside your project, under `~/.wolfmux/worktrees/<project>/`, so nothing is nested in your repository.

Git refuses to check out one branch twice, and teamctl refuses a duplicate role, so two agents can never share a working tree. The lead is the exception: it works in your own checkout, on the branch that is checked out there.

The `.git` directory is shared, never copied. See [Disk cleanup](/wiki/disk-cleanup/) for what a worktree costs.

When a teammate finishes, the lead reviews and integrates in your project root:

```bash
teamctl diff backend --stat          # then: teamctl diff backend
git cherry-pick 4f2a9c1              # the lead integrates
```

## The worktree guard

With `worker-isolation` on (the default), a guard refuses tool calls from a teammate that reach outside its own worktree and branch. It refuses:

- changing your checkout
- reading another teammate's worktree, or teamctl's state
- switching or deleting branches
- pushing to main
- driving tmux

The refusal tells the teammate to ask its lead. Reading your checkout is still allowed.

This is a guard against mistakes, not a sandbox. It exists for Claude Code teammates only, because Codex has no such hook. `teamctl policy worker-isolation off` turns it off. See [Security and billing](/wiki/security-and-billing/).

## Several teams in one project

The first team is called `default`. Every further team is named by you and has its own lead, teammates and worktrees.

```bash
teamctl start astra                       # the first team ("default")
teamctl start --team review               # a second one, with its own lead; defaults to Opus
teamctl spawn fe-check sonnet --team review
teamctl status                            # every team: its 🐺 lead and its 🐶 teammates
teamctl teams                             # the short list
teamctl attach --team review              # each team opens in its own terminal tab
teamctl destroy --team review --worktrees
```

| Rule | Detail |
|------|--------|
| Names | lowercase letters, digits and `-`, 50 characters at most. `--team <name>` may stand before or after the command. |
| Which team a command means | Inside a pane: the agent's own team. At your terminal: the only team there is. With several, the command lists them and asks. |
| Roles | Per team. Two teams can each have a `backend`. |
| Store and mail | All teams share the project's store. The first team's agents are `lead`, `backend`; a named team's are `review.lead`, `review.backend`. Hand work over with `teamctl send review.lead …`. |
| Management | A lead manages its own team only. You manage all of them. |
| Your checkout | Teammates are apart in worktrees. Leads are not: every lead works in your checkout, so let one lead integrate at a time. |

## Founding a team with a handover

A lead can found a team and hand work over without you relaying anything. It writes the handover as a message, then starts the team:

```bash
teamctl send next.lead "Handover: payments" --body-file handover.md    # prints an id, e.g. shop-41
teamctl start fable --team next --no-attach --handover shop-41
```

The new lead starts by reading that message, and you get a notification. While the new team's lead runs, the founder does not manage it. A lead can never take over a team that already has a lead, and a worker can never found one. `teamctl policy lead-teams off` keeps founding teams to yourself.

## Orphaned teams

A founded team whose lead is gone (a session restart, a reboot, a finished lead) is marked `orphaned` by `teamctl teams`, with the names of who may act on it: you, and the lead that founded it.

```bash
teamctl teams                                            # review: orphaned; may act: you, lead (its founder)
teamctl restart lead --team review --continue            # bring the lead back in its last conversation
teamctl stop lead --team review                          # or park it
teamctl destroy --team review --yes                      # or delete the whole team: stop it,
teamctl destroy --team review --purge --force            # then delete the whole team
```

The founder may use `restart`, `model`, `stop`, `remove` and `destroy`, never `policy`, `approve` or `deny`. Its authority ends the moment that team's lead runs again, and you are told each time it acts. A team you started yourself has no founder, but you can name an orphan steward with `teamctl policy orphan-steward <team>`.

## Branch templates

A teammate's branch name comes from the team's branch template. The built-in template gives the names above. Set your own when your repository enforces a shape, for example a ticket key in every branch name.

```bash
teamctl policy branch-template 'feature-{ticket}-{role}-{ts}'
teamctl start fable --ticket AFD-1844          # the team's default ticket key
teamctl spawn sam glm53                        # feature-AFD-1844-sam-20260923-112233
teamctl spawn one glm53 --branch release-hotfix-one   # or name the branch outright
teamctl policy branch-template default         # back to the built-in shape
```

The placeholders are `{team}`, `{role}`, `{ts}` and `{ticket}`. `{ts}` is required, because it keeps two teammates of one role on two branches. A template without it is refused, and so is a `{ticket}` template when the spawn has no ticket key (exit 64). teamctl deletes a teammate's branch only when teamctl created it.

## A worker in another repository

```bash
teamctl spawn srv glm53 --repo ../api-server
teamctl spawn srv glm53 --repo ../api-server --base release/2026-09
```

The worktree and branch are created in that repository, under `~/.wolfmux/worktrees/<that repository>/teams/<team>/`. Isolation stays on: the teammate may change only its own worktree, and both your project's checkout and the other repository's checkout are read-only for it. `status` gains a `REPO` column, and `diff`, `worktrees`, `remove` and `destroy` run git in that repository. The teammate is still an ordinary member of this team, with this project's inbox.

## Handing over a built worktree

`teamctl spawn <role> <model> --from-worktree <role>` starts a fresh teammate in a stopped teammate's worktree, on a new branch. The old branch and commits stay. Build output survives only if that lane was protected with `teamctl keep <role>` before it was parked. It refuses a running teammate and a worktree with uncommitted changes. Only the lead or you may do it.

## Layouts

`lead-left` is the default: the lead is the large pane on the left and teammates are stacked on the right. `lead-top` and `tiled` are the others. `teamctl layout lead-top` changes it for this team. Inside the team session, `Ctrl-b Space` cycles tmux's own arrangements and `Ctrl-b T` puts the last one back.

## Dashboard, status and notifications

`teamctl status` shows each team's roles, models, state, branch, commits ahead, dirty files and context use. `teamctl teams` is the short list and the command that measures disk. `teamctl dashboard` is a read-only view of every team on the machine, and `prefix O` opens it as a popup. `teamctl bar --explain` names each field of the status-bar summary.

When an agent finishes a turn you get a desktop notification (`🐺 lead: …` or `🐶 backend: …`). Clicking it brings the team's tab forward, or opens a new terminal window attached to it. `WOLFMUX_NOTIFY=all` (default), `lead` or `off` sets the scope.

## Related pages

- [Quick start](/wiki/quick-start/)
- [Mail, tasks and memory](/wiki/mail-tasks-and-memory/)
- [Disk cleanup: prune, reclaim, finish](/wiki/disk-cleanup/)
- [Restore teams after a reboot](/wiki/restore-after-reboot/)
- [Commands](/wiki/commands/)
- [ADR 0018: several teams per project](/docs/adr/0018-several-teams-per-project/)
- [ADR 0016: worktree guard](/docs/adr/0016-worktree-guard/)

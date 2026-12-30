---
title: "Quick start: your first AI team"
description: "Run a first Wolfmux session: start a lead, spawn workers, hand out tasks, review a worker diff, cherry-pick the result and end the team."
order: 20
---

This page walks through one real session with `teamctl`, from starting a team to reviewing a worker's diff and ending the team. It assumes you have finished [installation](/wiki/installation/) and `teamctl doctor` shows no warnings. The example project is a shop app where you want a password reset feature.

## Before you start

To use the Mac app, [install Wolfmux first, then Wolfmux Map](/wiki/installation/#wolfmux-map-for-mac).

You need a git repository with at least one commit. Wolfmux gives each worker its own branch and git worktree, and a worktree needs a commit to branch from.

```bash
cd ~/code/shop
```

## Steps

1. **Start the team.**

   ```bash
   teamctl start
   ```

   You are now attached to your team, with one agent on screen: the lead. A new lead runs Opus. Name another model to change that, for example `teamctl start fable`. The first start in a project creates its store, native sqlite by default.

2. **Tell the lead what you want.** Type it in the lead pane, for example: "Add password reset. Backend and frontend in parallel, QA afterwards." The lead creates tasks, spawns workers and reviews their work. You can run every command it uses yourself.

3. **Plan the work.** The lead writes tasks with owners, priorities and dependencies:

   ```bash
   teamctl task backend "Reset API: POST /reset, POST /reset/confirm" -p 1 --body-file api-spec.md
   teamctl task frontend "Reset screens" -p 1 -d "Two screens, contract in the API task"
   teamctl task qa "E2E: reset flow" -p 2 -d "Happy path + expired token" --after <api-task> --after <ui-task>
   ```

   `--after` makes a task wait for another one to close.

4. **Spawn the workers.** Name the model every time. Pick the cheapest one that can do the job.

   ```bash
   teamctl spawn backend sonnet
   teamctl spawn frontend sonnet
   teamctl spawn qa haiku
   ```

   Each worker gets its own pane, git branch and worktree. It boots, reads its inbox, claims its task and starts. Models and providers are covered on [Models and providers](/wiki/models-and-providers/).

5. **Watch the team.** Open another terminal in the project, or use the lead pane:

   ```bash
   teamctl status
   ```

   It shows each agent's model, whether it is running, its branch, commits ahead, uncommitted files and how full its conversation is. `teamctl focus <role>` jumps to one pane. `Ctrl-b d` leaves the team running in the background, and `teamctl attach` brings you back.

6. **Let the workers talk to each other.** They message each other directly:

   ```bash
   # in the frontend pane
   teamctl send backend "Need expires_at in the confirm response" "ISO-8601, UTC"
   ```

   The backend pane shows the message at its next tool call. No extra command is needed.

7. **A worker finishes.** It commits, then reports and closes its task:

   ```bash
   git commit -am "feat: password reset API"
   teamctl done <api-task> "Reset API" --tests "pytest: 38 passed"
   ```

   `teamctl done` closes the task and sends the lead a short `Done:` notice. The full report goes to a file.

8. **Review the worker's diff.** The lead (or you) looks at what changed since the worker's base:

   ```bash
   teamctl diff backend --stat     # which files changed
   teamctl diff backend            # the full diff
   ```

   You can also use `--names`, `--commits` or `--working`. `teamctl worktrees` shows commits ahead and uncommitted files for every teammate.

9. **Integrate or send it back.** Only the lead integrates, from the project root:

   ```bash
   git cherry-pick 4f2a9c1
   teamctl send backend "Changes requested: rate-limit /reset"
   ```

   Use the first command to take a commit you approve. Use the second to ask for changes.

10. **End the team.**

    ```bash
    teamctl destroy
    ```

    This stops the panes. Branches, commits and the store stay. Later, `teamctl destroy --worktrees` removes clean worktrees and fully merged branches that teamctl created.

## Things you can do along the way

- **Run a second team in the same project:** `teamctl start --team review`. Add `--team <name>` to any command when a project has more than one team.
- **Mix models:** `teamctl spawn review kimi` starts a worker on a provider key you stored. Any model can join any team.
- **Check a worker that looks stuck:** `teamctl capture <role>` prints its recent terminal output.
- **Change a worker's model:** `teamctl model <role> <model>` records it for the next restart, and `--now` switches a Claude agent between turns.
- **Stop a worker you plan to bring back:** run `teamctl keep <role>` first, then `teamctl stop <role>`. Stopping a worker whose task is closed and whose work is merged can remove the lane entirely.

## If something goes wrong

Start with `teamctl doctor`, then `teamctl status`, then `teamctl capture <role>`. [Troubleshooting Wolfmux](/wiki/troubleshooting/) lists symptoms and fixes. After a reboot, run `teamctl restore` from your own terminal, as described in [Restore after reboot](/wiki/restore-after-reboot/).

## Related pages

- [Install Wolfmux on macOS](/wiki/installation/)
- [teamctl command reference](/wiki/commands/)
- [Teams and worktrees](/wiki/teams-and-worktrees/)
- [Mail, tasks and memory](/wiki/mail-tasks-and-memory/)
- [The delivery loop](/wiki/delivery-loop/)
- [Disk cleanup](/wiki/disk-cleanup/)
- [Full usage guide](/docs/usage/)

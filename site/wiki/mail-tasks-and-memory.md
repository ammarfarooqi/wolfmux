---
title: Mail, tasks and memory
description: How Wolfmux agents send messages, assign and close tasks, and keep shared notes and checkpoints with teamctl, and how mail reaches Claude Code and Codex agents.
order: 45
---

Agents in a Wolfmux team coordinate through one set of `teamctl` commands for messages, tasks and memory. The lead and the teammates use exactly the same commands, and teammates message each other directly. This page lists those commands, explains where the data is kept, and describes how a message reaches an agent.

## Messages

```bash
teamctl send backend "Need expires_at in the confirm response" "ISO-8601, UTC"
teamctl send backend "Subject" --body-file msg.md      # long or code-heavy body (- for stdin)
teamctl send --all "Subject" "body"                    # one message per role of this team
teamctl send human "Subject" "body"                    # you: status-bar number, prefix N
teamctl send frontend "Re: ..." "..." --re <id>        # a threaded reply
teamctl mail                                           # your unread mail and open tasks
teamctl mail --peek                                    # same, and leave it unread
teamctl show <id>                                      # one message, with its whole thread
```

`human` reaches your inbox. The status bar shows `📨 3` when three messages to you are unread, and `prefix N` (or a click on the number) opens them in a popup. In a named team, address another team's agent as `<team>.<role>`, for example `review.lead`.

## Tasks

A task has an owner, a priority and optional dependencies. A task that waits on an unclosed blocker is shown as `waiting`, and `teamctl claim` refuses it.

```bash
teamctl task backend "Reset API" -d "POST /reset, POST /reset/confirm" -p 1
teamctl task qa "E2E: reset flow" --after <api-task> --after <ui-task>
teamctl claim                         # your only open task, or: teamctl claim <id>
teamctl done <id> "commit 4f2a9c1" --tests "pytest: 38 passed"
teamctl blocked <id> "waiting on the frontend's contract for expires_at"
teamctl tasks                         # this team's open work (--all, --status, --json)
teamctl show <id> --report            # the full report of a done task
```

`teamctl done` closes the task, writes the full report (summary, tests, branch, commits, diff stat) to a file, and sends the lead a `Done:` notice of at most 600 characters that names the report. Only the task's assignee or the lead may close it. `teamctl blocked` marks a task blocked and tells the lead why.

The lead has three more commands:

```bash
teamctl reopen <id> "why it needs another pass"   # send a closed task back
teamctl close <id> -r "reason" --failed           # close or reject any task of this team
teamctl decide "workers use flash, not glm53"     # a dated decision that outlives a compaction
```

A decision is at most 300 characters, and the last 30 are kept. `teamctl decide --list` shows them and `--drop <n>` removes one. `teamctl note <id> "<text>"` adds a durable note to a task and notifies nobody.

`teamctl ledger` prints the team's table from the store: open and in-progress tasks, tasks done lately with their report paths, and the decisions. It is at most 4,000 characters, and the lead gets it by itself after a compaction or a resume.

Status names: pending is open without an owner, assigned is open with one, then in progress and blocked. Completed is closed. Failed is closed with the label `failed`.

## Shared notes and checkpoints

Two different questions get two different commands.

| Question | Command |
|----------|---------|
| What has this project's team already learned? | `teamctl remember "<fact>"`, `teamctl memories [<query>]`, `teamctl forget <key>` |
| Where did this role's last conversation leave off? | `teamctl checkpoint "<done / next / watch out>"` |

```bash
teamctl remember "the test suite needs REDIS_URL set, or 40 tests hang"
teamctl memories redis                    # search the shared notes
teamctl forget redis-url                  # a key defaults to a slug of the text
teamctl checkpoint "API done; next: wire the UI; watch out for the stale cache key"
teamctl checkpoint --show backend         # read a role's stored checkpoint
```

Shared team notes are shown to every new, resumed or compacted conversation. A note is at most 1,500 characters, and the block is capped at 4,000 characters. A checkpoint is kept in the agent's run directory with a generated header (time, branch, `HEAD`, uncommitted files) and shown again at the next session start. That is how a role picks up where it left off after a compaction, a resume or `teamctl restart <role>`.

## Context watch and rotation

Every tenth tool call, a hook checks how full the conversation is. At `WOLFMUX_CONTEXT_WARN` percent (default 60) the agent is told once to commit and write a checkpoint. At `WOLFMUX_CONTEXT_ROTATE` percent (default 80) it is told once to start nothing new, and at its next turn end it is rotated when the policy `worker-rotation` is `auto` (the default). `ask` messages the lead the command instead.

```bash
teamctl rotate backend            # a fresh conversation, same worktree and branch, with a hand-over
teamctl rotate backend --now      # do not wait for its turn to end
```

The hand-over is a file wolfmux writes: the task, the agent's own checkpoint text, commits, status, the uncommitted diff and its last five answers. The lead may rotate any worker. A worker may rotate only itself. See [ADR 0039](/docs/adr/0039-rotation/).

## Where it is stored

Tasks, messages and shared notes sit behind one `teamctl store` interface with two backends:

- **native**: a `sqlite3` file per project. It is the default for a project with nothing on disk yet.
- **Beads**: kept for a project already on it. A project that has agent state and no `store` file (started before v1.24.0) stays on Beads until you migrate it.

```bash
teamctl store                      # which backend this project uses, and its counts
teamctl store native               # switch a Beads project to native (no migration)
teamctl store native --migrate     # also move open tasks, unread messages and memories over
teamctl store beads                # switch back, if a Beads workspace exists here
```

`--migrate` deletes nothing from Beads. An agent started before a switch was taught the other store's commands, so restart it with `teamctl restart <role>`. Beads is optional: the native backend needs only `sqlite3`. On a Beads project the raw `bd` commands are available, but every `teamctl` verb above works on either backend.

## How a message reaches an agent

Delivery differs by CLI, not by backend.

- **Claude Code agents** get a message or task through their CLI's hooks, with the body, at their next tool call. There is no round trip through `teamctl show` or `teamctl mail` just to read it. The body never passes through tmux. See [ADR 0032](/docs/adr/0032-mail-through-the-clis-hooks/).
- **Codex agents** have no such hook. They get a one-line typed notice, and only where the typing rules allow it.

## Quiet notices

A notice is written to a file first, in `~/.wolfmux/state/<project>/[teams/<team>/]inbox/<role>`, and read from there. Nothing is typed into a pane you are using.

- The default policy `human-pane-typing` is `off`: a pane your client shows, with focus or a key in the last 2 minutes, is never typed into. `idle` is yours alone to set.
- An idle Claude lead wakes itself for a notice while you are not using its pane. A small waiter hook looks every 15 seconds, and the pane shows one line, `wolfmux: team notice`. `teamctl policy lead-wake off` turns it off.
- `teamctl inbox [<role>] [--all] [--json] [--keep]` shows the filed notices for debugging. They are not counted in the status bar.
- If an agent may be stuck, you get one desktop notification per role every two minutes, with the count.

## Team memory

One team's lead per project may keep a private memory folder at `~/.wolfmux/memory/<project>/<team>/`. Only you turn it on.

```bash
teamctl memory enable communication-management   # yours alone
teamctl memory status                            # anyone: which team, sizes, the lead's state
teamctl memory disable                           # you, or that lead: policy off, the folder stays
teamctl memory path                              # you, or that lead: the folder
teamctl memory check                             # you, or that lead: the folder's own lint
teamctl memory adopt <team>                      # yours alone: a team an agent founded becomes yours
```

The index is capped at 25,000 bytes. Changes reach a running lead at its next restart. `teamctl destroy --purge` keeps the folder, and `--memory` deletes it, for you alone.

## Related pages

- [Teams, workspaces and git worktrees](/wiki/teams-and-worktrees/)
- [Commands](/wiki/commands/)
- [The delivery loop](/wiki/delivery-loop/)
- [Saving tokens](/wiki/saving-tokens/)
- [Architecture](/wiki/architecture/)
- [ADR 0035: a store of our own](/docs/adr/0035-a-store-of-our-own/)
- [Full usage reference](/docs/usage/)

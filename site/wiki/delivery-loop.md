---
title: "The delivery loop: tasks that get finished"
description: "How the Wolfmux delivery loop works: task contracts, checks that run on done, verify, accept, reopen rounds, clocks, the stop gate, and who decides what."
order: 50
---

The delivery loop is for one thing: work gets finished, not talked about. A task says what done means, the tool runs the tests, somebody else accepts the result, and a wait does not go unnoticed. Everything here is off until you turn it on, so an existing team sees no change.

## Turn it on, turn it off

Two presets switch the whole loop for one team:

```bash
teamctl policy preset delivery    # turn it on, for this team
teamctl policy preset classic     # turn it off again
```

The lead of the team, or you, may run these. `delivery` sets `lead-rotation auto`, `reader-model haiku`, `task-contract require`, `review-gate on`, `task-context fresh`, `clocks on` and `stop-gate workers`. `classic` puts those back to their defaults. Neither touches `autonomy`.

`delivery` needs the native store, and most of the loop does. The `reader-model` setting takes effect for agents started or restarted from then on. You can also set each key by itself with `teamctl policy <key> <value>`.


## The task contract

A task says what done means: lines in words, and commands that must exit 0. Policy `task-contract` is `off`, `warn` (say what is missing) or `require` (refuse).

```bash
teamctl task api "Add paging" -d "Page the user list" \
  --done-when "the list is paged" --check "bash tests/api.sh"
teamctl contract t5 --check "make test"    # a manager changes it later
```

More options: `--evidence <text>` (for work with no command to run), `--authority act|propose|human`, `--review-within <minutes>`, `--rounds <n>` and `--budget-tokens <n>`. A task may carry at most 50 done-when lines and 50 checks. A worker cannot write the contract of its own task.

## `teamctl done` runs the checks

With `review-gate on`, `done` runs the task's checks first. A failed check keeps the task in progress and prints what failed. If all checks pass, the task goes to review, not to closed. The tree must be clean (commit first), because the checks must pass on the commit you report.

```bash
teamctl done "paging added" --tests "bash tests/api.sh: 12 passed"
```

A check runs with a clean environment and a fixed `PATH`. Each check has 600 seconds (`WOLFMUX_CHECK_TIMEOUT`). A timeout records exit 124.

## `teamctl verify`

`verify` runs the checks again on a clean copy of the reported commit, so a file that only exists on the worker's disk cannot make them pass. The lead, you, or the CTO's checker may run it. The worker itself may not.

```bash
teamctl verify t5
```

Exit 0 means pass, 1 means fail, 2 means the checks could not run. If a Claude worker fails verify twice on one task, the lead gets one message that suggests the next model up. Nothing changes the model by itself.

## `teamctl accept`

A manager closes a reviewed task with `accept`. A task with checks needs the newest verify on that commit to have passed. `--override "<why>"` accepts anyway, and the reason is kept. Nobody verifies or accepts their own task (exit 77).

```bash
teamctl accept t5
teamctl accept t5 --override "the check needs a server we do not have here"
```

## Reopen rounds

Send work back with a reason. Each time counts as one round. At the cap the tool refuses, so you decide: take it over, split it, or raise the cap. The cap is set by `--rounds` (1 to 20, default 3).

```bash
teamctl reopen t5 "page 2 is empty"
teamctl reopen t5 "one more try" --rounds 5
```

## `teamctl ask`

`ask` is a question that does not stop the work. With `--default` and `--within`, no answer in time means the default applies, and both sides are told. Without them it is a question for a human, and it stays open. It needs `clocks on`.

```bash
teamctl ask lead "Run the long checks now?" --default "after this build" --within 15 --task t12
teamctl send backend "Answer" "run them now" --re m42    # the answer; m42 is the question
```

## Clocks

With `clocks on`, the tool watches waits and sends reminders. There is no background daemon. The next `teamctl status`, dashboard, lead tool call or wake looks, so after downtime, overdue clocks fire at the next look. Turning clocks off pauses them and keeps the deadlines.

| What waits | Reminder (to whom) | Escalation (to whom) |
|---|---|---|
| a task in review | 30 min: the reviewer (the lead) | 60 min: you. With `--review-within <n>`: at half of n and at n |
| a blocked task | 20 min: the lead | 40 min: you |
| a worker went quiet with a task in progress | 20 min: the worker (not a Codex worker, and not a pane you are using) | 40 min: its lead |
| a task handed to a lead and not claimed | 20 min: that lead | 40 min: the sender |
| a `teamctl ask` with a default | at `--within`: the default applies; both sides are told | none |
| a `teamctl ask` with no default | 30 min: who was asked | none |

When the CTO team has the project, "you" means the CTO lead while it runs. The minutes are settings in the config file: `WOLFMUX_CLOCK_{REVIEW,BLOCKED,QUIET,HANDOFF}_{REMIND,ESCALATE}` and `WOLFMUX_CLOCK_HUMAN_REMIND`.

## The stop gate

A Claude worker that tries to end its turn with a task still in progress is told to go on, at most 3 times per task. Then the turn ends and the lead is told.

```bash
teamctl policy stop-gate workers    # or: all (the lead too), or: off
```

It says nothing in a pane you are using. It does nothing for Codex, which has no hooks, so the clocks cover it. The environment variable `WOLFMUX_STOP_GATE=off` switches it off for processes that see it. The config file does not read it.

## Who decides: act, propose, human

| Tier | Covers | What the agent does |
|---|---|---|
| `act` | reading, editing in its worktree, choosing an approach, tests, reversible choices | decide, note it, go on |
| `propose` | changes outside the task's files or team, shared branches, shared dev deploys, scope | `teamctl ask` one level up, with a default |
| `human` | production, spending, credentials, deleting data, force-push, messages outside the teams | a person decides |

A separate switch says whether agents may make the reversible `act` choices without asking. Only you can set it, from your own terminal. Wolfmux checks that it is you. No preset touches it, and it asks for no confirmation word.

```bash
teamctl policy autonomy proceed    # or: ask (the default)
```

## `teamctl metrics`

```bash
teamctl metrics [--since <YYYY-MM-DD>] [--team <name>]
```

It reports what happened to tasks and messages:

- **Tasks:** how many closed, how many were accepted (not reopened within 7 days), how many are still pending, and the reopen rate, by ISO week in UTC.
- **Messages to the human:** per closed task. Only messages that name a task (`--re t5`) can be tied to one.
- **Tokens per closed task:** an estimate of what the assignee used while the task was in progress. Tasks that cannot be measured are left out and not counted.
- **Token use, all work:** everything the agents used, by week, by lead or worker, and by model. Codex agents are left out and named.

It needs the native store. The numbers start at the upgrade to 1.28.0, with no older history.

## `teamctl doctor --prompts`

```bash
teamctl doctor --prompts
```

It reads the project's instruction files (`CLAUDE.md`, `AGENTS.md`, `.claude/commands`, `.claude/rules`, `.cursor`). It lists lines that tell an agent to always ask or never assume, paths in code marks that do not exist, and copies that differ. It changes nothing. It exits 0 when it finds nothing and 2 when it has findings. A finding is not an error: such a rule may be what you want.

## Related pages

- [Mail, tasks and memory](/wiki/mail-tasks-and-memory/)
- [Teams and worktrees](/wiki/teams-and-worktrees/)
- [The CTO team](/wiki/cto-team/)
- [Spend fewer tokens](/wiki/saving-tokens/)
- [Commands](/wiki/commands/)
- [Usage reference: the delivery loop](/docs/usage/)
- [ADR-0042: the delivery loop and the CTO team](/docs/adr/0042-the-delivery-loop-and-the-cto-team/)
- [ADR-0041: measure first](/docs/adr/0041-measure-first/)

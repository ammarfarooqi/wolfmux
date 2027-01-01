# ![Wolfmux for macOS. The operating system for AI engineering teams.](docs/assets/readme-banner.png)

Orchestrate Claude, Codex and more as one engineering team. A lead plans, delegates and reviews. Workers build in parallel, each in an isolated Git worktree.

**The Map and the Mac app are out.** [Download Wolfmux Map for Mac](https://ammarfarooqi.github.io/wolfmux/download/).

[Visit the Wolfmux site](https://ammarfarooqi.github.io/wolfmux/) · [Install Wolfmux](#install) · [Release notes](https://ammarfarooqi.github.io/wolfmux/release-notes/)

[![tests](https://github.com/ammarfarooqi/wolfmux/actions/workflows/tests.yml/badge.svg)](https://github.com/ammarfarooqi/wolfmux/actions/workflows/tests.yml)

## Install

Get the [latest macOS release](https://github.com/ammarfarooqi/wolfmux/releases/latest). See [Requirements](#requirements).

`get.sh` checks for macOS, git, tmux and jq, puts the newest release in `~/.wolfmux/src` and runs `install.sh` without sudo.

```bash
curl -fsSL https://raw.githubusercontent.com/ammarfarooqi/wolfmux/main/get.sh | bash
```

Or install with Homebrew and then run the `install.sh` line it prints.

```bash
brew install ammarfarooqi/wolfmux/wolfmux
```

Open a new shell after installing so `~/bin` is on your `PATH`. Run `teamctl doctor` and look for `result: all checks passed`. Start Wolfmux in a Git repo with at least one commit and tell the lead what to build.

```bash
teamctl doctor
cd ~/code/your-project && teamctl start
```

See the [Quick start](#quick-start) and [documentation](#documentation) for a full walkthrough.
Built by [Ammar Farooqi](https://github.com/ammarfarooqi).

## Direct work from the Map

Live state for every team. Follow tasks and messages across teams. Select an agent to open its live screen.

![Pip’s live screen open over the team Map while the agent checks the gift wrap tests](site/screenshots/agent.png)

Agents bring you the decisions that need a human. Choose an answer on the Map and confirm it in your terminal.

![The Map showing the Studio, Dispatch and Stockroom teams on three islands](site/screenshots/overview.png)

## Wolfmux for Mac

Keep the Map alongside your editor. Wolfmux for Mac puts it in its own window on the machine where your agents run.

![The Wolfmux Map open in its own macOS window, showing three team islands](site/screenshots/mac-app.png)

## Capabilities

- **Build with the models you already use.** Run Claude Code and Codex in one team on your existing plans. Add provider keys for other supported models.
- **Keep one lead accountable for the result.** The lead assigns tasks, reviews worker diffs and decides what to merge.
- **Work in parallel without sharing a checkout.** Each worker gets its own branch and Git worktree by default.
- **Control what agents can do.** Set permission modes for the lead and workers. The worktree guard uses Claude Code hooks to protect the lead’s checkout and other workers’ worktrees. The guard is on by default and can be turned off by policy.
- **Carry decisions into the next session.** Save shared team notes and session checkpoints. A Claude Code lead can keep a private memory folder.
- **Resume after a reboot.** Use `teamctl restore` to bring back team leads and reopen saved iTerm2 tabs.

[Explore Wolfmux capabilities](https://ammarfarooqi.github.io/wolfmux/capabilities/)

## Is it ready?

See what shipped in the [release history](https://github.com/ammarfarooqi/wolfmux/releases). The [CI runs](https://github.com/ammarfarooqi/wolfmux/actions/workflows/tests.yml) show test results for pull requests and pushes to `main` and `release/**`.

- **Releases:** From v1.14.0 (2026-10-09) to v1.30.1 (2026-12-30). [Releases](https://github.com/ammarfarooqi/wolfmux/releases).
- **History:** over 1,000 commits on main; the first is from 2026-09-20. [Commits](https://github.com/ammarfarooqi/wolfmux/commits/main).
- **Tests:** 57 of 83 test scripts run their checks on every pull request and on every push to main and release/**, on GitHub Actions ([workflow](.github/workflows/tests.yml)); together with the site build and its tests that is 58 jobs. In the [run of 17 Dec 2026](https://github.com/ammarfarooqi/wolfmux/actions/runs/50116109795) all 57 ran real checks: 4635 passed, 0 failed. The 83 are the 76 in [tests/](tests/) (`needs-detached.sh` there is a helper, not a test) and the 7 in [tests/research/](tests/research/). The other 26 do not run there. In tests/ (19): `dashboard.sh` (flaky on the runner), `mail.sh` and `tasks.sh` (exit 0 without checks, `bd` not installed), `cto-off.sh` and `integration-off.sh` (compare with release/v1.28.0 and fail on the runner), `credential-routing.sh` (real Claude CLI), `recall.sh` (needs `bd`), `stopgate.sh`, `stopgate-hook.sh` and `jobs.sh` (need a terminal; seen in the `stopgate-hook.sh` log, the other two assumed to fail the same way, not checked), `inbox.sh` (real tmux client), `operator.sh` (hangs), `context.sh` ("stall: the report arrives within 6 s of a wedged bd" took longer than its 6 s limit on the runner), `stall-wedged.sh` (a helper of `context.sh` with no checks of its own), `ledger.sh`, `memory.sh` and `memory-map.sh` (checks fail there, cause not found yet), `migration.sh` (needs an old commit) and `smoke.sh` (7 of 383 checks need live panes). In tests/research/ (7): `probe.sh`, `rotate-run.sh`, `rotate-auto-run.sh` and `rotate-self-run.sh` (real Claude CLI or API), `context-settings.sh` (reads the real `~/.claude`), `iso.sh` (a wrapper, not a test) and `run-suite.sh` (a manual runner of the other suites). Run those by hand. `tests/smoke.sh` is the lifecycle test with stand-in agents ([docs/SETUP.md](docs/SETUP.md)). The site has its own tests in [site/test](site/test).
- **Licence:** Apache-2.0 ([LICENSE](LICENSE), [NOTICE](NOTICE)).
- **Help:** [GitHub issues](https://github.com/ammarfarooqi/wolfmux/issues). Short answers are in the [FAQ](#frequently-asked-questions); fixes for known symptoms are in [docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md).

## Works with

Choose any supported model for the lead or a worker. Pay-per-use providers (`moonshot`, `deepseek`, `byteplus`, `openrouter`) require the owner to opt in. Claude Code leads support automatic team memory. Codex leads use a different wake mechanism, and Wolfmux warns if automatic team memory is configured for one. The [Models](#models) table lists all provider keys.

| Family | Keys | What you need |
|---|---|---|
| Claude | `fable`, `opus`, `sonnet`, `haiku` (and `claude:<id>`) | Claude Code signed in with a Claude plan |
| GPT | `sol`, `astra` (and `codex:<id>`) | Codex CLI signed in with ChatGPT |
| Z.ai GLM | `glm53`, `flash` | a Z.ai GLM Coding Plan key |
| Kimi | `kimi` | a Kimi for Coding plan key |
| MiniMax | `minimax` | a MiniMax Coding Plan key |
| Qwen | `qwen` | an Alibaba Model Studio coding plan key |
| Moonshot | `moonshot` | its own API key; billed per token, off until the owner turns it on with `WOLFMUX_METERED=on` |
| DeepSeek | `deepseek` | its own API key; billed per token, off until the owner turns it on |
| BytePlus | `byteplus` | its own ModelArk API key; billed per token, off until the owner turns it on |
| OpenRouter | `openrouter` | its own key and prepaid credits; billed per token, off until the owner turns it on |

Add a provider key when you want agents from that provider. Claude Code and Codex can run on your existing subscriptions.

## Overview

Inspect each agent while it works. The team runs locally on one Mac, with each agent’s CLI in a visible pane. In the default layout, the lead occupies the larger left pane with an amber border and wolf icon. Dog icons identify workers. The worktree guard runs as a Claude Code hook. Codex workers do not get guards that depend on those hooks.

Check the commit before accepting a task. `teamctl verify` reruns the task’s checks on a clean copy of the worker’s commit. If a check fails, the lead can send the task back. Accepting it requires a recorded override. To enable the review gate, run `teamctl policy preset delivery` and give each task a `--check`.

**Keep inference on the plans you already pay for.** Claude Code uses your Claude subscription and Codex uses your ChatGPT subscription.

Moonshot, DeepSeek, BytePlus and OpenRouter bill by usage. Wolfmux’s launchers configure Claude Code to use the selected provider’s API endpoint. Those launchers refuse to start until the owner stores the provider key in the Keychain and sets `WOLFMUX_METERED=on` in their Wolfmux config.

![Architecture: teamctl is the control plane, the store the data plane, one small step connects them](docs/diagrams/architecture.svg)

## Team operations

| | |
|---|---|
| **Any model in any seat** | Fable, Opus, Sonnet, Haiku, GPT-6.3 Astra, GPT-6.2 Sol, GLM-5.3 and GLM-5.3 Flash, plus the provider keys `kimi`, `moonshot`, `deepseek`, `byteplus`, `minimax`, `qwen`, `openrouter`, as lead or as teammate, mixed freely in one team ([models](#models)) |
| **Several teams per project** | the first is called `default`, every further one is named by you; each has its own session, lead and teammates; `teamctl status` shows them as a tree. Teams message each other through the project's store, and a lead can found a fresh team and hand work over to it, and recover or delete it if its lead dies ([diagram](docs/diagrams/teams.svg)) |
| **One worktree per teammate** | its own branch and checkout, outside your project. A guard refuses a teammate's tool calls that change your checkout, read another teammate's worktree, switch or delete branches, push to main or drive tmux (Claude Code teammates; Codex has no such hook) |
| **You always find the manager** | the 🐺 lead is the amber pane on the left, 🐶 teammates are stacked on the right. A desktop notification tells you when an agent finishes, and clicking it opens the team |
| **Nothing is lost by accident** | `stop` and `destroy` keep worktrees, branches and commits. `remove` refuses while a teammate holds uncommitted or unmerged work, and lists it. `destroy --purge` shows each worktree's size, that same list and the total it frees, and asks before it deletes. It deletes only a stopped team, and looks again right before it starts |
| **Subscriptions by default** | every launcher first removes inherited API keys and endpoint overrides from its own process, then starts its CLI; a provider's endpoint and model mapping exist only inside the launcher it belongs to, for that process only; every provider key lives in the Keychain, one service per provider; the four metered providers refuse to run until the owner sets `WOLFMUX_METERED=on` (`teamctl doctor` reports on all of it) |
| **Mail, tasks and memory are teamctl's** | `teamctl send`, `teamctl task`, `teamctl checkpoint` and the rest are the commands, kept in a fast native store (`teamctl store`; Beads is an [optional backend](docs/USAGE.md#optional-beads-backend)). A message or task reaches a Claude Code agent through its CLI's hooks, body included, at its next tool call; a Codex agent still gets the typed notice ([below](#mail-tasks-and-memory)) |
| **A worker's conversation starts lean** | `worker-context` (default `trim`) switches off every plugin in a worker's own `~/.claude`; `lean` drops the rest of it too. Nearing its window it is told once to commit and write a checkpoint, then once to start nothing new and end its turn; at that turn end it is rotated: `teamctl rotate <role>`, a fresh conversation with a hand-over wolfmux writes |

## The delivery loop

Make completion verifiable. A task contract defines the outcome and the checks it must pass. Wolfmux runs the checks, a reviewer decides whether to accept the result, and clocks flag work that stays blocked or in review.

**Delivery policies are opt-in. Existing teams keep their settings until you enable the policies for them.**

### From request to review

Ask for gift wrap at checkout. The lead splits the request into tasks and gives the form and the tests to separate workers.

The lead reads both diffs, requests changes or merges them.

### Enable delivery policies

```bash
teamctl policy preset delivery    # turn it on, for this team
teamctl policy preset classic     # turn it off again
```

The lead of the team, or you, may run these. `delivery` sets `lead-rotation auto`,
`reader-model haiku`, `task-contract require`, `review-gate on`, `task-context fresh`,
`clocks on` and `stop-gate workers`. `classic` puts those back to their defaults. Neither
touches `autonomy`. `delivery` needs the native store. `reader-model` takes effect for agents
started or restarted from then on. You can also set each key by itself with
`teamctl policy <key> <value>`. Most of the loop needs the native store.

### The task contract

Define acceptance before work starts. A task contract lists the outcomes to deliver and the commands that must exit 0.
Set `task-contract` to `off`, `warn` to report missing fields, or `require` to reject an incomplete contract.

```bash
teamctl task api "Add paging" -d "Page the user list" \
  --done-when "the list is paged" --check "bash tests/api.sh"
teamctl contract t5 --check "make test"    # a manager changes it later
```

Also `--evidence <text>` (for work with no command to run), `--authority act|propose|human`,
`--review-within <minutes>`, `--rounds <n>` and `--budget-tokens <n>`. A worker cannot write
the contract of its own task.

### `teamctl done` runs the checks

Catch a failed check before sending work for review. With `review-gate on`, `done` runs the task’s checks on the commit you report. Commit your changes so the worktree is clean. Wolfmux reports any failed check and keeps the task in progress. Passing checks move the task to **review**.

```bash
teamctl done "paging added" --tests "bash tests/api.sh: 12 passed"
```

A check runs with a clean environment and a fixed `PATH`. Each has 600 seconds
(`WOLFMUX_CHECK_TIMEOUT`).

### `teamctl verify`

Reproduce the result from the submitted commit. `teamctl verify` reruns the checks in a clean copy, independent of files on the worker’s disk. Verification is reserved for you, the lead or the CTO’s checker. Exit 0 means the checks passed, 1 means they failed, and 2 means they could not run.

```bash
teamctl verify t5
```

If a Claude worker fails verify twice on one task, the lead gets one message that suggests
the next model up. Nothing changes the model by itself.

### `teamctl accept`

Record the review decision with `teamctl accept`. When the task has checks, a manager can accept it after the latest verification passes on the submitted commit. `--override "<why>"` lets the manager accept with a recorded reason. For tasks in review, `teamctl close` is refused.

```bash
teamctl accept t5
teamctl accept t5 --override "the check needs a server we do not have here"
```

### Reopen rounds

Send work back with a reason. Each time counts as one round. At the cap (`--rounds`) the tool
refuses, so you decide: take it over, split it, or raise the cap.

```bash
teamctl reopen t5 "page 2 is empty"
teamctl reopen t5 "one more try" --rounds 5
```

### `teamctl ask`

A question that does not stop the work. With `--default` and `--within`, no answer in time
means the default applies. Without them it is a question for a human: it stays open. Needs
`clocks on`.

```bash
teamctl ask lead "Run the long checks now?" --default "after this build" --within 15 --task t12
teamctl send backend "Answer" "run them now" --re m42    # the answer; m42 is the question
```

### Clocks

With `clocks on`, the tool watches waits and sends reminders. There is no background daemon:
the next `teamctl status`, dashboard, lead tool call or wake looks, so after downtime overdue
clocks fire at the next look. Turning clocks off pauses them and keeps the deadlines.

| What waits | Reminder (to whom) | Escalation (to whom) |
|---|---|---|
| a task in review | 30 min: the reviewer (the lead) | 60 min: you. With `--review-within <n>`: at half of n and at n |
| a blocked task | 20 min: the lead | 40 min: you |
| a worker went quiet with a task in progress | 20 min: the worker (not a Codex worker, and not a pane you are using) | 40 min: its lead |
| a task handed to a lead and not claimed | 20 min: that lead | 40 min: the sender |
| a `teamctl ask` with a default | at `--within`: the default applies; both sides are told | none |
| a `teamctl ask` with no default | 30 min: who was asked | none |

When the CTO team has the project, "you" means the CTO lead while it runs. The minutes are
settings (`WOLFMUX_CLOCK_*`, see [docs/USAGE.md](docs/USAGE.md#clocks-and-questions)).

### The stop gate

A Claude worker that tries to end its turn with a task still in progress is told to go on.
At most 3 times per task; then the turn ends and the lead is told.

```bash
teamctl policy stop-gate workers    # or: all (the lead too), or: off
```

It says nothing in a pane you are using. It does nothing for Codex (Codex has no hooks; the
clocks cover it). The environment variable `WOLFMUX_STOP_GATE=off` switches it off for processes that see it.

### Who decides: act, propose, human

| Tier | Covers | What the agent does |
|---|---|---|
| `act` | reading, editing in its worktree, choosing an approach, tests, reversible choices | decide, note it, go on |
| `propose` | changes outside the task's files or team, shared branches, shared dev deploys, scope | `teamctl ask` one level up, with a default |
| `human` | production, spending, credentials, deleting data, force-push, messages outside the teams | a person decides |

A separate switch says whether agents may make the reversible `act` choices without asking.
**Only you can set it**, from your own terminal. Wolfmux checks that it is you and asks you to type
`yes`. No preset touches it.

```bash
teamctl policy autonomy proceed    # or: ask (the default)
```

### `teamctl metrics`

```
teamctl metrics [--since <YYYY-MM-DD>] [--team <name>]
```

A sample, from the throwaway project of `tests/measure.sh` (two tasks, one of them reopened):

```
wolfmux metrics · all teams · measured since 2026-12-05 · from 2026-12-05 (UTC)

Tasks
  closed:       3 (failed 0)
  accepted:     0   pending: 2   reopened within 7 days: 1
  reopen rate:  33% (1 of 3)

  week        closed  failed  accepted  pending  reopened
  2026-W49         3       0         0        2         1

  median blocked to answered:  3s (1 answered, 0 still waiting)

Messages to the human
  per closed task:        0.50 (1 messages, 2 closed tasks)
  closed tasks with none: 50% (1 of 2), of messages that name a task
  1 of 2 messages to the human name a task; 1 do not

Tokens per closed task (estimate: tokens the assignee used while the task was in progress)
  counted for 2 of 2 closed tasks

               median        total
  input             15           30
  output            30           60
  cache read        45           90
  cache write       60          120

  week of close        input       output   cache read  cache write
  2026-W49             30           60           90          120

Token use, all work
estimate, read from Claude Code transcripts; in-process subagents are counted
week 2026-W49: input 30, output 60, cache read 90, cache write 120
worker: 3 calls, 100 tokens per call on average
model claude-sonnet-5-5: 100% of calls
```

The output also has a **Lead rotations (Claude only)** part (rotations per week, ok and
failed, and refusals by reason) and a **Team memory card** part with the card's size. It ends with
lines marked `not measured yet` and a few notes.

How to read it:

- **Header**: which team, the day measuring started, and the day this report counts from.
- **closed**: every close counts, so a task closed twice counts twice. `failed` is closed as failed.
- **accepted / pending / reopened**: a close is accepted when it was not reopened within 7 days.
  A close younger than 7 days is still pending.
- **reopen rate**: the share of closes that were reopened within 7 days.
- **week table**: the same numbers per ISO week, in UTC.
- **median blocked to answered**: from `blocked` to the next status change, or to a message to
  the assignee that names the task. A reply without a task id is missed.
- **Messages to the human**: only messages that name a task (`--re t5`) can be tied to one.
  The last line says how many do not, so read the other two lines with that in mind.
- **Tokens per closed task**: an estimate, the tokens the assignee used while the task was in
  progress. A task is left out, and out of the count, when it cannot be measured: a Codex agent,
  two tasks of one agent in progress at once, a changed assignee, no transcript that covers the
  whole time, a provider that reports only zeros, or work started before the upgrade.
- **Token use, all work**: everything the agents used since the start day, by ISO week, by lead or
  worker, and by model. Codex agents are left out and named.

Limits: it needs the native store (a Beads project gets one line saying so). The numbers start
at the upgrade to 1.28.0; there is no older history. Messages moved in by
`teamctl store native --migrate` after the upgrade count as sent at the time of the move.

### `teamctl doctor --prompts`

It reads the project's instruction files (`CLAUDE.md`, `AGENTS.md`, `.claude/commands`,
`.claude/rules`, `.cursor`) and lists lines that tell an agent to always ask or never assume,
paths in code marks that do not exist, and copies that differ. It changes nothing. It exits 0
when it finds nothing and 2 when it has findings.

```
Lines to review (a rule may be intended)
CLAUDE.md:1: Always ask before you start.

prompt health: findings above (1 file(s) read; nothing was changed)
```

A finding is not an error. Such a rule may be what you want.

## Manage context and token use

- **Refresh the lead’s context.** With `lead-rotation auto`, a Claude lead that exceeds
  `context-budget` tokens (default 150000, at least 60000) starts a fresh conversation at the
  end of its turn. The new conversation reads team state from the store. Scroll up in the same
  pane to see the previous conversation, or read it as plain text using `teamctl history lead`
  or prefix `H`.
  `teamctl policy lead-rotation auto`
- **Use a smaller model for reading.** `teamctl policy reader-model haiku` selects the named
  model for Claude reading helpers. For Codex, any value other than `off` selects `gpt-6-luna`.
  Explicit helper models take precedence. The policy takes effect at the next start.
- **Start tasks with focused context.** With `teamctl policy task-context fresh`, a Claude
  worker starts a new conversation with a handover when it claims a new task.
- **Flag token overruns.** Set a budget with `teamctl task dev "Fix tags" --budget-tokens 200000 ...`.
  If the task exceeds it, the worker and lead get a single notice and work continues.
- **Measure token use.** `teamctl metrics` shows tokens per call, token use by model and lead
  rotations (Claude only).

## The CTO team

Coordinate work across the projects you grant to the CTO team. Create one team for the machine and restore it in later sessions. Its **lead** plans across projects. **Comms** is your point of contact. The **checker** runs `teamctl verify` for the CTO. Projects can also run their own teams independently.

```bash
teamctl cto start                          # you, once; later it brings the team back
teamctl cto grant ~/code/shop-fe           # you: let the CTO act on a project
teamctl cto grant --all --preset delivery  # every project, with the delivery loop on
teamctl cto revoke ~/code/shop-fe          # take it back
teamctl cto projects                       # what is granted
teamctl cto request ~/code/api "the bug spans fe and api"   # the CTO lead asks you
teamctl cto ledger                         # one line per team
teamctl cto digest --send                  # what happened, as one message to you
teamctl cto page shop-fe                   # a project's memory page
teamctl cto tidy --dry-run                 # what the daily memory tidy would move
```

- **Address.** `<project>:<team>.<role>` is an agent in another project, for example
  `teamctl task shop-fe:tagging.lead "Fix tags" -d "..."`. `--project <name>` runs a command
  there (CTO team only). Any agent of a granted project writes up to `cto`:
  `teamctl send cto "t12 done"`. `--parent <t-id>` links a task to the CTO's task.
- **One voice to you.** While the CTO lead runs, `teamctl send human` from an agent of a granted
  project is refused and told to send it to `cto`. If it does not run, messages reach you as before.
- **Memory in four layers.** A **card** (always read), a **ledger** (open work and one line per
  team, read at each start), one **page per project** (read when that project comes up) and an
  **archive** (searched, never read whole). A daily tidy pass moves old lines down. Nothing is deleted.
  Turn the CTO's memory folder on with `teamctl memory enable cto` (you only).

### Running the human-only commands

1. Open Terminal or iTerm. Not a tmux pane, and not the terminal inside an editor such as VS Code.
2. Run the command there, for example `teamctl cto grant ~/code/shop-fe`.
3. When asked, type back the word shown on the screen.

Not every command asks for a word. [What is not a hard lock](#what-is-not-a-hard-lock) lists which do.

## What is not a hard lock

Wolfmux’s guard rails reduce accidental changes. Agents still run under your macOS user.

- The human-only commands and the rule "a worker cannot accept its own task" are checked, so that
  a plain command or one environment variable is meant to be refused.
- **The human proof** asks one thing: is this your own terminal? It is used for `teamctl cto start`,
  `cto grant`, `cto grant --reseal`, `cto revoke` and `policy autonomy`. The other human-only
  commands use it once a CTO exists or a delivery policy is on (see below).
- **The confirmation** is a random word, new each time, shown on your terminal. You type it back.
  `yes` does not work, and a pipe or a script cannot answer it. It is asked by the first
  `cto start`, `cto grant` and `cto revoke`. Once a CTO exists, also by `policy human-pane-typing`,
  `lead-wake`, `orphan-steward` and `lead-model`. `policy autonomy` checks the terminal but asks for
  no word.
- **Which terminals work:** Terminal, iTerm2, Ghostty, Alacritty. **Refused:** VS Code, Warp,
  WezTerm, kitty, and any shell inside tmux or screen (your own too). The refusal says so and names
  the command to run again from Terminal or iTerm, outside tmux.
- **An agent's role** is proven from the record written when it was spawned (pane id, process id,
  start time), not from a pane option. An agent whose record is older than this must be restarted
  once (`teamctl restart <role> --continue`).
- **No role is not enough.** A delivery policy is `task-contract`, `review-gate`, `stop-gate` or
  `clocks` turned on, or `autonomy proceed`. When any team of a project has one, or a CTO exists, a
  caller with no agent role must pass the human proof for commands that change something. `send`
  is one of them.
- **Check commands** run under the macOS sandbox (`sandbox-exec`). They cannot write to the Wolfmux
  install, its config or `~/.wolfmux` (the check's own worktree stays writable), and cannot reach
  the tmux sockets. There is no opt-out. Where `sandbox-exec` is missing, the check runs without it
  and says so. They can still read everything and write elsewhere as your user.
- A hand change to the CTO registry that breaks its seal makes it fail closed (nothing is granted),
  and `teamctl doctor` and `teamctl cto projects` say so.

Known limits. An agent that sets out to tamper on purpose is **not** stopped. For example:

- it drives your Terminal app through automation (`osascript`);
- it forges the CTO registry, its checksum and its log together;
- it edits the installed library files, outside a check.

A real wall needs a separate macOS user for the agents. Wolfmux does not do that.

Not tried live: no real CTO team was started on the build machine, and the lead conversation swap
was not run against a real lead. Both were tested with stand-ins.

## Task model routing (v1.30.0)

Classify each task as `mechanical`, `code`, `review`, `writing`, `security`, `reading`, or `design`.
With `task-contract require`, add the class, `--done` and either `--check` or `--evidence`.

```bash
teamctl task backend "Add pagination" --class code -d "List endpoint accepts a cursor" --spawn
teamctl models
```

`--spawn` creates a worker when the role is new. To pick the model after assigning a task,
run `teamctl spawn <role>`. Use `teamctl restart <role>` for a parked worker.
Classless tasks outside require mode retain their explicit-model behavior. An explicit
request for a premium model such as Fable or Astra on classified work requires the owner.
For a classified assignment to a running worker, the guard checks the model that worker is using.
`teamctl task ... --why <reason>` records an assignment exception on the task.

Wolfmux chooses the first locally available model in each ladder. The default code route
starts with Sol and falls back to Sonnet. Mechanical work uses Luna, then Haiku.
`teamctl models` shows every ladder. Status and the dashboard count live workers by
provider and flag an all-Claude team when GPT is locally available. Local sign-in and
bounded quota records can support fallbacks when a limit is known. A timed-out or
inconclusive check is treated as unknown. An explicit choice can proceed with a
warning if it satisfies the guard. Codex checks recent local session evidence for
its plan and Claude checks recent tracked team sessions. Remote plan eligibility
can still be unknown.

A classified task can use a metered model only for mechanical work and with the owner’s billing setting.

The owner can configure the whole project with
`teamctl policy model-routing "mechanical=luna,haiku;code=sol,sonnet"`. Unlisted classes
keep their defaults. `teamctl policy model-routing default` restores all defaults.

Let a verified lead staff design tasks on Astra. The `design` ladder is empty by default.
If your project uses the default routing, run `teamctl policy model-routing design=astra`
from the owner’s terminal.

If you already use custom routing, save the literal `model-routing` value shown by
`teamctl policy` first. Each write replaces the full list of overrides. Add `;design=astra`
to the quoted list you pass to the setter, or update the existing `design` entry.

A verified lead can then run `teamctl task designer "Design the settings page" --class design --spawn`.
Wolfmux selects Astra when it verifies that the model is available locally. The policy
applies to automatic selection for design work.

To restore the previous routing, pass the saved value to the same setter. If the project
started from the defaults, use `teamctl policy model-routing default`. The change applies
to future policy-based launches and relaunches. Running panes keep their current model.

`teamctl policy model-guard refuse|warn|off` applies to one team. In the default
`refuse` mode an explicit choice that differs from the first available model needs a
recorded `--why <reason>`. Mixed ready classes also need an explicit model, or the
recorded model on restart, with `--why`. Each class's hard restrictions still apply.
Automatic context rotation and auth recovery can reuse an unchanged authorized
model even if the first available preference has moved.

Opus can build a security task directly. To use Sol, turn on the native review gate,
create the build task, then assign an independent worker with `--class review --review-of BUILD`.
Start that reviewer on Opus before starting the builder. When the build is submitted,
the reviewer reviews that commit and records it with
`teamctl done REVIEW "Review summary" --reviewed SHA`. Use the full build SHA and make
it available in the reviewer's repository. Wolfmux checks for a new Opus response after
the build submission. Accept the review before accepting the build. Each resubmission
requires fresh evidence even if the SHA is unchanged. Accepting the review attests
that the reviewer approved that submission. This requirement applies to
`accept --override` too. Linked Opus reviews work on Beads. Sol builds use the native store.

A lead can claim security work to delegate it. To report that task on a different
model, delegate to a same-team security worker using `--parent` and accept the
worker's result with the native review gate enabled. Wolfmux checks that exact
worker acceptance when the lead reports and again when the parent is accepted.
A lead reporting direct security work needs a recorded Opus launch.

## Quick start

Install Wolfmux, run `teamctl start` in your project and describe the goal. The lead takes it from there.

You need: a Mac, `tmux`, `git`, `jq`, and Claude Code signed in. Codex is checked too: with no Codex CLI, `teamctl doctor` prints a FAIL line
([Requirements](#requirements)). Time to first team: not measured.

1. Use the shell installer or Homebrew from [Install](#install). It is safe to run again, and `install.sh` backs up the files it edits.
2. Open a new terminal (install adds `~/bin` to your PATH in `.zshrc`), then run `teamctl doctor`. It checks locally that Claude Code and the Codex CLI are signed in and which keys are stored. A clean run ends with `result: all checks passed`. A missing Codex CLI is a FAIL line; a missing GLM key is a `!! WARNING !!` line; another missing provider key is only an info note. `teamctl doctor --probe` tries an auth check for the provider keys it recognises, and skips unreadable, empty or malformed values without sending a request.
3. In your project folder (a git repo with at least one commit), run `teamctl start`. That is your first team: talk to the lead. Tasks and mail go to the native store by default.

What you do not need to learn: `git worktree` commands (`teamctl spawn` makes each worker's branch and worktree) and any session setup (`teamctl start` makes the session and panes; the mouse works). A few keys help; the [FAQ](#frequently-asked-questions) lists the ones you may need. Use `prefix W` to open the map or return to a running map.

Task examples that use `--class` require v1.30.0.

```bash
security add-generic-password -U -s zai-coding-plan -a "$USER" -l "Z.ai Coding Plan API key" -w   # only for GLM workers

cd ~/code/your-project
teamctl start                                 # a new lead runs Opus; Fable only when asked: teamctl start fable
teamctl task backend "Add pagination" --class code -d "List endpoint accepts a cursor" --spawn
teamctl task qa "Check examples" --class mechanical -d "List broken examples" --spawn
teamctl start --team review                   # a further team in the same project, named by you; teamctl status shows them all
teamctl spawn fe-review sol                   # any model can join any team (fable · opus · sonnet · haiku · astra · claude:<id> · codex:<id>)
teamctl spawn review kimi                     # …and the provider keys: kimi · moonshot · deepseek · byteplus · minimax · qwen · openrouter
```

Then talk to the lead. It creates tasks and messages in the store, spawns workers,
reviews their diffs with `teamctl diff <role>` and integrates what it approves.

No provider key is needed to start. Claude Code and Codex, signed in with your plans, are
enough, so `opus`, `sonnet`, `haiku` and `sol` workers run as shown. A key is only for the
extra providers you choose to add, for example the Z.ai GLM Coding Plan (`glm53`, `flash`):

```bash
security add-generic-password -U -s zai-coding-plan -a "$USER" -l "Z.ai Coding Plan API key" -w
```

## Commands

One command, `teamctl`, run inside your project. `teamctl help` prints this list;
[docs/USAGE.md](docs/USAGE.md) walks through a full session. With several teams in one
project, add `--team <name>` to any command (before or after it); with one team you never
need it. Tasks, messages and shared team notes are also teamctl's: `teamctl send`, `teamctl task`
and the rest below, kept in a native sqlite store ([Mail, tasks and memory](#mail-tasks-and-memory); the optional
Beads backend: [docs/USAGE.md](docs/USAGE.md#optional-beads-backend)). Coming from v1.23.0, a running project stays on Beads and a new one is native: [Upgrading from v1.23.0](docs/USAGE.md#upgrading-from-v1230). A message or task reaches a Claude
Code agent through its CLI's hooks, with the body, at the agent's next tool call; a Codex
agent has no such hook and gets the one-line notice, typed only where the typing gates allow.

**Teams**

| Command | Does |
|---------|------|
| `teamctl start [<model>] [--team <name>] [--no-attach] [--continue] [--resume <session-id>]` | start a team and open it. With no model: an existing lead keeps its recorded model; a new lead gets policy `lead-model` (default Opus). Fable only when asked: `teamctl start fable`. `--team` names a further team in the same project; `--continue` resumes the lead's **own** conversation (the id stored with it), `--resume` reopens the one you name; after the lead quit, the same command brings it back |
| `teamctl start <model> [--team <name>] [--no-attach] [--continue] [--resume <session-id>]` | start a team with that model as its 🐺 lead, and open it. `--team` names a further team in the same project; `--continue` resumes the lead's **own** conversation (the id stored with it), `--resume` reopens the one you name; after the lead quit, the same command brings it back |
| `teamctl start … [--ticket <KEY>] [--init-beads\|--skip-beads] [--lead-permissions skip\|ask] [--worker-permissions skip\|lead\|ask] [--worker-spawn on\|off]` | `--ticket` is the team's default ticket key, used by a branch template that asks for one; a fresh project's first start creates its native store, the default; `--init-beads` on a fresh project picks the optional [Beads backend](docs/USAGE.md#optional-beads-backend) instead, and `--skip-beads` only matters on a project already on it; the other three set the team's policy, at any start |
| `teamctl start <model> --team <new> --handover <bead-id>` | found a fresh team whose lead starts by reading that bead. A lead may run this too; you are notified. While that lead runs, the founder does not manage the team; once it is not running the founder may `restart`, `stop`, `remove` or `destroy` it, and `start <model> --team <it> --continue`; you are told each time |
| `teamctl start <model> --team <new> --handover-file <path>` | the same, from a file: its text becomes a message from you to the new lead. Only for a team that does not exist yet. |
| `teamctl status [--json]` (alias `workers`) | every team as a tree (one team with `--team`, or from inside a pane): 🐺 lead, 🐶 teammates, model (the one the agent runs, the same answer `teamctl models` gives; a `*` after it means its last answer names that model and its record does not vouch for it), running or stopped (or `backgrounded`: the pane runs Claude's agent view, with a hint naming the background chat its conversation continued in), branch, commits ahead, uncommitted files, and CONTEXT: what each agent's conversation holds (tokens, and the share of the window when the model's window is known, from the transcript of its own conversation; a model whose window is not known shows the tokens with no percentage, never a guessed share). A team without a running lead says it is orphaned and who may act on it; `--json` has `founder`, `orphaned`, `session_id`, `context_tokens`, `context_window` and `requests`, and per agent `model_id` (the id it runs), `recorded_id` (the id on its record) and `known_from` (`record`, `transcript` or `unknown`) |
| `teamctl [--project <name\|path>] [-C <path>] <command>` | (v1.29.2) which project a command acts on, before or after the command: a registry name, `cto` for the CTO home, or a folder's repository. `teamctl teams` outside a repository lists every known project's teams; `--team cto` there means the CTO home. Only you and the CTO team may choose (an agent with another role is refused) |
| `teamctl teams [--json]` | the short list: state (`running`, or `orphaned` when its lead is not running), lead, number of agents, the disk its teammates' worktrees take, and who founded it. Under the table, each orphaned team says who may act on it: you, and the lead that founded it |
| `teamctl attach` (alias `open`) | open the team in this terminal (`Ctrl-b d` leaves it running) |
| `teamctl dashboard [--json] [--once] [--interval <seconds>] [--full] [--no-tick]` | EVERY team on this machine, across every project, in one read-only view, and `prefix O` opens it as a popup (`q` closes it). Per agent: state, the CPU and memory of its whole process tree, context use, when its transcript was last written, branch. Per team: totals, state, lead, and the cached lane disk. At the foot: the machine's load, free memory and free disk. `--once` prints it and exits, `--interval` sets the redraw (default 5 s), `--full` also reads context and the transcript time for agents that are not running (slower), and `--socket <path>` asks that tmux server rather than the default one (the key binding hands its own over; the socket is never guessed). It never runs `du`: lane totals are the number `teamctl teams` left behind, and the view says so when that number is stale |
| `teamctl map [--port <number>] [--no-open]` | open a local read-only 3D map of the teams and agents on this machine. Press `prefix W` in tmux to open or reuse the map. A map started by the key closes after 12 hours without an API request. Run `teamctl map --stop` to stop the map for this data folder. A new server started from the command line runs in the foreground and chooses a free loopback port unless you specify one. On macOS it opens the default browser; on other systems, or with `BROWSER` set, it only prints the address, so that the key never shows in the process list. Use `--no-open` to skip opening the browser and Ctrl-C to stop the server. The printed address holds an access key for this run: open that full address, and do not share it. The map makes no change to store content (SQLite may leave `-wal` and `-shm` files or change their time stamp) |
| `teamctl map confirm [--once]` | for you only, in your own terminal window outside tmux: wait for a list you ticked on the map, show every command in full, and run it after you type one word. A list is good for 10 minutes and runs once. It can unblock tasks |
| `teamctl map touch log` | every answer list you confirmed with Touch ID in the Mac app, with its code and text. The app itself uses `map touch list` and `map touch answer`; an agent is refused. One touch confirms one list, and an answer about production, money, deleting or credentials gets a list and a touch of its own |
| `teamctl map terminal` | for you only, in your own terminal window outside tmux: type the code that the map shows, so that this one browser tab can open live terminals on agents' panes. It ends after 30 minutes without a typed key, after 8 hours, when the Mac sleeps, when the map ends, and with Lock on any map page |
| `teamctl focus <role>` | jump to one pane |
| `teamctl layout [lead-left\|lead-top\|tiled]` | how the panes are arranged; `lead-left` is the default |

**Teammates**

In v1.29.7, use `teamctl spawn <role> <model>`. The model argument becomes optional for `spawn` in v1.30.0, which also adds `--why` to `spawn`, `restart` and `model`.

| Command | Does |
|---------|------|
| `teamctl spawn <role> [<model>] [--about "<line>"] [--why <reason>] [--base <ref>] [--branch <name>] [--ticket <KEY>] [--repo <path> \| --from-worktree <role>] [--no-kickoff] [--resume <session-id>] [--link-node-modules]` | Start a teammate in its own pane, branch and worktree. Classified work follows its model ladder. Refused when free disk is under `disk-min-gb` (policy `disk-guard`). `--branch` names the branch exactly; `--ticket` supplies the key a [branch template](#branch-names-and-other-repositories) asks for; `--repo` puts the worktree and the branch in **another** git repository, with the guard still on. `--from-worktree <role>` gives the fresh teammate the stopped worker's built worktree, on a new branch (its branch and commits stay), so node_modules and build output survive and no install or build is repeated — **provided that lane was protected before it was parked**: from v1.17.0 `teamctl stop` sweeps a lane's build output, so run `teamctl keep <role>` first for a lane you mean to hand over. The flag travels with the worktree to the new role, and the handover line says which of the two happened. The worktree must be clean; the work is refused and listed otherwise (`--repo` does not combine with it: the worktree stays in its own repository). Only the lead, or you, may hand a worktree over; a worker is refused (exit 77) even with worker-spawn on. `--resume <session-id>` puts it into an existing conversation instead of a new one, and sends no kickoff. `--link-node-modules` points a brand-new lane's `node_modules` at its repository's copy instead of installing 2+ GB of its own — one directory for every lane, so an install in any lane changes them all |
| `teamctl about <role> "<line>"` | Set the description shown in Map for a running or parked agent. The team lead or human can supply one plain line of up to 120 characters. |
| `teamctl stop <role>` | close its pane; worktree, branch and commits stay. Its build caches (`.next`, `dist`, …) are deleted, `node_modules` is kept, so `restart` stays cheap |
| `teamctl restart --auth-failed [--team <name>]` | after `codex login`: restart every agent of the team that shows `auth-failed` (a Codex pane whose login was refused), each on `--continue` |
| `teamctl restart <role> [--model <model>] [--continue] [--resume <session-id>] [--adopt <id>] [--why <reason>]` | start it again in the same worktree on its recorded model, or record and use `--model`. `--continue` keeps its own conversation, `--resume` reopens the one you name (`teamctl status --json` prints each agent's `session_id`); both require the same CLI family. When the team's tmux session is gone (a reboot), `restart lead` starts the team again |
| `teamctl model <role> <model> [--team <name>] [--now] [--why <reason>]` | record the model for the next start, restart or restore. `--now` also switches a Claude agent by a resume-restart, keeping its conversation, when it is between turns and nobody is at its pane; otherwise it records the choice and explains why the switch waits. It does not change `~/.claude/settings.json` |
| `teamctl policy lead-model <model>\|default` | the human's choice of default for new leads in this project (Opus unless `WOLFMUX_LEAD_MODEL` says otherwise). `default` returns to the config value. Existing teams keep their lead's model |
| `teamctl memory [status]` · `teamctl memory enable <team>` · `teamctl memory adopt <team>` · `teamctl memory disable` · `teamctl memory path` · `teamctl memory check` | **team memory**: ONE team's lead keeps a private memory folder, `~/.wolfmux/memory/<project>/<team>/`. `status` (anyone): which team, the folder's size, the `MEMORY.md` index against its 25,000-byte cap, whether the running lead was started with it; never what a note says, and the folder's path and the lead's conversation id only to the human and that lead. `path` and `check` (which writes the index and prints names) are the human's and that lead's only (exit 77 for anyone else). `enable` is the human's alone (an agent gets exit 77): it sets policy `team-memory`, creates the folder (mode 700) from the installed skeleton and runs `mem init`; an existing folder is kept. It refuses a team an agent founded: `adopt` (the human's alone) makes the human its founder first, logged. `disable` (the human or that team's own lead) only sets the policy off; nothing is deleted. Every change reaches a running lead at its next restart |
| `teamctl policy team-memory <team>\|off` | the same as `teamctl memory enable <team>` / `disable`. That lead gets the folder as Claude Code's `autoMemoryDirectory`, a short "Team memory" block in its system prompt (the folder and its rules, never the card: `ps` and `teamctl _prompt` show a prompt to anyone) and a first prompt that runs `mem boot` at every launch, which prints the card. Only a team the human founded, with a runnable `bin/mem`, gets it. While it is on, every lead's `--continue` needs a stored conversation id (all leads share one transcripts folder). Only the human captures that lead's pane, for as long as the running lead holds the memory. Workers are refused the folder by the worktree guard ([docs/SECURITY.md](docs/SECURITY.md#team-memory-who-can-read-a-leads-private-folder)) |
| `teamctl remove <role>… [--force] [--yes]` | take a stopped teammate off the books: worktree, branch, record, and the gigabytes they held. Refuses while it holds work that exists nowhere else, and lists it; `--force` discards it after one question |
| `teamctl nudge <role>\|--all [--id <bead-id>] [--quiet]` | re-send the one-line notification into a pane. A write to the store does this by itself. A pane somebody is typing in is left alone: the notice waits for it to go idle (`deferred: …`, exit 3). Your own lead pane is not typed into at all while you are watching the team: the notice is filed instead (`filed: …`, exit 4) |
| `teamctl inbox [<role>] [--all] [--json] [--keep]` (alias: `notices`) | for debugging: the pane notices filed for a role, newest last. Default: the lead of this team. Not counted in the status bar; reading them does not change whether the agent has had them. `--all`: every role of the team. `--keep`: leave them marked new. This is the short notices, NOT an agent's mail and tasks — those are `teamctl mail`. Your own messages are `prefix N`, or a click on the `📨` number |

**Reviewing work**

| Command | Does |
|---------|------|
| `teamctl diff <role> [--stat\|--names\|--commits\|--working]` | a teammate's changes since its base |
| `teamctl worktrees` | branch, commits ahead and uncommitted files per teammate |
| `teamctl capture <role> [-n\|--lines <count>] [--all]` | recent terminal output of a pane, for diagnosing a stuck agent |
| `teamctl log <role>` | its full scrollback |
| `teamctl history [<role>] [--list] [--pager] [<n>\|<session-id>]` | the earlier conversations of a lead that was rotated, as text (read only; prefix `H` opens the last one in a pager). The newest 30 are kept, none older than 30 days, the newest 3 always |
| `teamctl panes` | what tmux reports per pane: command, pid, directory |

**Policy and approvals**

| Command | Does |
|---------|------|
| `teamctl policy [<key> <value>]` | show or set, per team: `lead-permissions` skip\|ask · `worker-permissions` skip\|lead\|ask · `browser-writes` ask\|allow (DEFAULT ask; allow writes an explicit `permissions.allow` rule for `mcp__claude-in-chrome__*` into every agent's settings, lead and workers alike) · `worker-spawn` on\|off · `worker-isolation` on\|off (the worktree guard) · `lead-teams` on\|off (may the lead found teams) · `branch-template` (how this team names its workers' branches) · `human-pane-typing` off\|idle (type a notice into a pane you are watching? default off; yours alone to change) · `lead-wake` unwatched\|on\|off (may an idle lead wake itself for a notice while you are not using its pane? on = also while you watch, 30 s after your last key; default unwatched; yours alone to change) · `mail-front` <role>\|off (the teammate that gets the messages other teams send the lead; tasks stay with the lead; default off; yours alone) · `orphan-steward` <team>\|off (for the whole project: whose lead may restart or stop a team you founded while its lead is not running; default off; yours alone to change) · `disk-guard` refuse\|warn\|off · `disk-min-gb` a whole number of GB (0 = no limit) · `link-node-modules` on\|off · `auto-prune` on\|off (DEFAULT on: sweep a lane's build output as soon as the lane is parked; `teamctl keep <role>` protects one lane) · `auto-reclaim` on\|off (DEFAULT on: take a parked lane off the books by itself once its task is closed and its work is all in main; `teamctl keep <role>` protects one lane, and a value that is neither on nor off counts as off) · `output-offload` on\|off (DEFAULT on: a long Bash output goes to a log and the agent sees its first and last lines, the failure lines between and the path, lead and workers alike; [ADR-0036](docs/adr/0036-long-output-stays-out-of-the-context.md)) · `worker-rotation` off\|ask\|auto (DEFAULT auto: a worker with a task in progress that ends a turn past its rotate threshold, or thrashing, gets a fresh conversation with a hand-over; ask: you get the command; [ADR-0039](docs/adr/0039-rotation.md)) |
| `teamctl policy [<key> <value>]` | show or set, per team: `lead-permissions` skip\|ask · `worker-permissions` skip\|lead\|ask · `worker-spawn` on\|off · `worker-isolation` on\|off (the worktree guard) · `worker-context` full\|trim\|lean (what of `~/.claude` a worker's conversation starts with; default `trim`) · `lead-context` full\|trim (the same reductions for the lead; default `full`) · `context-exclude` (instruction files a trimmed agent does not load) · `lead-teams` on\|off (may the lead found teams) · `branch-template` (how this team names its workers' branches) |
| `teamctl approvals [--all]` | teammates' permission requests waiting for the lead (`worker-permissions lead`) |
| `teamctl approve <id>…\|--all` | allow them |
| `teamctl deny <id> "<reason>"` | refuse one, with the reason the teammate is shown |

**The delivery loop** (see [the delivery loop](#the-delivery-loop); off until turned on)

| Command | Does |
|---------|------|
| `teamctl task <role> "<title>" … [--done-when <text>]… [--check <command>]… [--evidence <text>] [--authority act\|propose\|human] [--review-within <minutes>] [--rounds <n>] [--budget-tokens <n>] [--parent <t-id>]` | assign work with a contract |
| `teamctl contract <id> [the same options]` | a manager changes a contract; with no option it prints it |
| `teamctl verify <id>` | run the checks on a clean copy of the reported commit (exit 0 pass, 1 fail, 2 could not run) |
| `teamctl accept <id> [--override "<reason>"]` | close a reviewed task |
| `teamctl reopen <id> "<why>" [--rounds <n>]` | send it back and count a round |
| `teamctl ask <role>\|<team>.<role> "<question>" [--default "<fallback>" --within <minutes>] [--task <id>]` | a question that does not stop the work |
| `teamctl policy preset delivery\|classic` | turn the delivery loop on or off for this team |

**The CTO team** (see [the CTO team](#the-cto-team))

| Command | Does |
|---------|------|
| `teamctl cto start [<model>]` | create the CTO team once, or bring it back (you only) |
| `teamctl cto grant <path>\|--all [--preset delivery]` · `teamctl cto grant --reseal` | let the CTO act on a project; `--reseal` accepts a registry that was changed by hand (you only) |
| `teamctl cto revoke [--force] <path>\|<name>` | take a project back (you only) |
| `teamctl cto request <path> "<why>"` | the CTO lead asks you for a project |
| `teamctl cto projects [--json]` · `teamctl cto ledger` | granted projects; one line per team |
| `teamctl cto digest [--send] [--since <YYYY-MM-DDTHH:MM:SSZ>]` | the digest for you; `--send` files it |
| `teamctl cto page <name> [--set <file>]` · `teamctl cto page [<name>] --find <words>` | a project's memory page |
| `teamctl cto tidy [--dry-run]` | run the memory tidy pass now |
| `teamctl cto attach` | attach to the CTO team's tmux session from any folder; with no CTO it says so |

**New policy keys** (the lead of the team or you set them, unless said)

| Key | Values (default first) | Does |
|-----|------------------------|------|
| `task-contract` | `off`, `warn`, `require` | whether a task needs a contract |
| `review-gate` | `off`, `on` | `done` goes to review, not closed |
| `task-context` | `keep`, `fresh` | a new worker conversation for each new task |
| `clocks` | `off`, `on` | reminders, escalations and `teamctl ask`; needs the native store |
| `autonomy` | `ask`, `proceed` | **you only**, from your own terminal |
| `stop-gate` | `off`, `workers`, `all` | do not end a turn that still owes work |
| `lead-rotation` | `off`, `auto` | a full Claude lead gets a fresh conversation |
| `context-budget` | `150000` (at least 60000) | the size, in tokens, that `lead-rotation auto` swaps at |
| `reader-model` | `off`, a Claude model (`haiku`, `sonnet`, `opus`, `fable`, `claude:<id>`) | cheaper model for reading helpers |
| `memory-tidy` | `off`, `daily` | the daily memory tidy pass (the CTO team sets `daily`) |
| `check-path` | none, or absolute folders joined by `:` | for the whole project: folders searched after the fixed PATH of every contract check (nvm's node, Homebrew); a lead sets it |
| `breaker-check` | `off`, `on` | Warn the lead when an agent reaches a runaway threshold. Set in the Mac app's Settings. |
| `breaker-token-limit` | `0` or a positive integer up to `1000000000000` | New tokens per agent session. Zero disables the token limit. Set in the Mac app's Settings. |
| `breaker-agent-limits` | `off` or comma-separated `role=limit` pairs | Override the team's token limit for individual agents. Zero disables it for that role. Set in the Mac app's Settings. |

**Disk**

A lane worktree is cheap to make and expensive to keep: on one project here each one
carried 2.3 GB of `node_modules`, 0.9 GB of `.next` and half a gigabyte of copied assets,
nothing ever removed any of it, 27 parked lanes reached 65 GB, and the machine filled its
disk and rebooted with every team's work in flight. So teamctl cleans up after its own
worktrees.

| Command | Does |
|---------|------|
| `teamctl prune [--team <name>] [--all-teams] [--dry-run] [--keep-node-modules]` | take the build output of every **parked** lane of the team: `node_modules`, `.next`, `dist`, `.turbo`, `build`, `coverage`, `.cache`, `.parcel-cache`, `.vite`, `.svelte-kit`, `.nuxt`, `target`. One line per lane and a total in GB. A **running** lane is never touched, nor is anything git tracks, nor a lane that holds other uncommitted or untracked files — that one is skipped and named. `--dry-run` reports and deletes nothing (anyone may run it; the real thing is the lead's). `--keep-node-modules` takes the build caches only. `--all-teams` does every team of every project on this machine, with a total per team and one for the machine — **yours alone to run**, from your own terminal: a lead has no standing outside its own team and is refused with exit 77 |
| `teamctl stop <role>` | parks the lane **and sweeps its build output**, the whole list above (policy `auto-prune`, on by default). The lane installs again before its tools run; `teamctl policy auto-prune off` keeps `node_modules` instead, which is what `stop` did up to v1.16.1 |
| `teamctl reclaim [--team <name>] [--all-teams] [--dry-run]` | take every **finished** parked lane of the team off the books: worktree, branch and record. A lane is finished when its task is closed in the store, its branch's content is in main or the integration branch (merged, cherry-picked or squashed), nothing in it is uncommitted or stashed, and `gh` shows no open pull request on its branch. A check that cannot be answered keeps the lane. One line per lane: `removed`, or `holding` with the reason. `--dry-run` deletes nothing and anyone may run it. `--all-teams` does it for every team of every project on this machine and is **yours alone to run**: a lead gets exit 77. Parking a lane does all of this by itself (policy `auto-reclaim`, on by default) |
| `teamctl finish [--team <name>] [--dry-run]` | the lead (or you) says the team is **done**. It parks every lane, takes every lane that passes the gates of `teamctl reclaim` (whatever `auto-reclaim` says; `teamctl keep` still protects), and when no lane is left and no task of the team is open in the store, it takes the team too: records, state directory, session. A line for it goes into `~/.wolfmux/state/reclaimed.jsonl`, with the lead's conversation id; transcripts are never deleted. If something still holds the team, the session ends anyway, the team stays, and `teamctl teams` says why; the next `teamctl reclaim --all-teams` finishes it once nothing holds it. **Only `finish` ever takes a team**: a lead that stopped, crashed or ran a plain `destroy` never counts. `--dry-run` deletes nothing and anyone may run it |
| `teamctl keep [<role> [on\|off]]` | never sweep or reclaim that lane automatically — for a checkout that is expensive to rebuild (a long install, a downloaded model, a seeded database), or a worker you mean to restart. `teamctl prune` and `teamctl reclaim` honour it too; `teamctl remove <role>` is still how the lane goes. With no role: what is protected right now |
| `teamctl remove <role>` · `teamctl destroy --worktrees` | all of it: the worktree is going away anyway |
| `teamctl destroy` (without `--worktrees`) | ends the session and keeps the worktrees, so it parks every lane — and therefore sweeps every lane, one line each, and asks every lane whether it is finished: a finished one is reclaimed, every other one says what it is holding |
| `teamctl status` | free disk, what this team's lanes take, the spawn guard, whether auto-prune and auto-reclaim are on, and under every parked lane that could not go: `holding <size>: <reason>` |
| `teamctl teams` | **measures** the lanes (a `du` per lane, seconds on a busy machine), the parked ones among them. `teamctl status` and the status bar's `held` field read the numbers this leaves behind and never measure, so both stay instant |
| `teamctl bar [--explain]` | the one line tmux shows in `status-right`, and with `--explain` a legend naming every field of it |
| `teamctl heavy [--timeout <seconds>] [--quiet] <command>...` | run something heavy — a test gate, a measurement, a long build — while holding the machine's heavy lock, so nothing else heavy runs beside it and no lane is swept while it does. It returns the **command's** exit status and says what it waited for. `--timeout` gives up after that many seconds (exit 75) instead of waiting; `--quiet` says nothing about waiting. Only one voice speaks about the lock: `lockf`'s own "already locked" line is silenced, the command's own output never is. **Use this instead of `lockf` by hand** — see the box below for what a bare `lockf` does to the lock |

Every sweep is written down in `~/.wolfmux/state/reclaimed.jsonl`, one JSON object per line:
when, which team of which project, which lane, how many kilobytes, what took them and what
it took. It is the answer to "where did that space go", long after the team is gone. A lane
that was taken off the books is a line there too (`"event": "lane-removed"`), with its
branch, the full sha that branch was at, why it was allowed to go and the commit that proved
its content is in main — whichever command took it.

A lane **mid-build** is never swept. A build runs in whatever shell started it, not in the
lane's pane, so `stop` cannot see it; the signal is the lock this machine's heavy runs
already hold. Take it with `teamctl heavy <command>` and nothing else is needed. While it is
held, parking a lane keeps its build output and says so. The file merely existing is not a
lock, so only trying to take it answers the question — which the sweep does read-only, with
`-k -n`, so that looking at the lock leaves the lock exactly as it was.

> **If you take it by hand, every holder must pass `-k`** (`lockf -k ~/.wolfmux/machine-heavy.lock <command>`),
> which is the whole reason `teamctl heavy` exists: it cannot be written the wrong way.
> `lockf`'s default is to DELETE the file when its command
> ends, and BSD locks live on the inode, not on the path. One holder that omits `-k` unlinks
> the file on exit, and from then on a holder still running sits on the old inode while every
> later holder and every probe gets a fresh one and succeeds — mutual exclusion is gone for
> everybody, silently. Measured here on 2026-10-13: a live holder had inode 240542083 open
> while the path resolved to 240709857, and a probe of the path answered "free". The hole is
> in the convention, not in the probe: nothing a single process can do recovers the lock once
> the file has been unlinked under it. `lockf`'s own manual recommends `-k` for this reason.

Most of a lane is not build output: measured on one machine, of 25 GB across 38 lane
worktrees only about 4 GB sat in a directory on that list — the rest is the checkout itself,
copied into every lane. `prune`'s "still held" line is that floor plus the whole of every
lane it skipped or left running, and says that `teamctl remove <role>` is what gives back
the part git tracks.

Up to v1.16.1 `stop` deliberately kept `node_modules`, so a lane parked for a week kept it
for the week unless somebody ran `prune` — and nobody did: 90.3 GB sat under
`~/.wolfmux/worktrees` on this machine, 50.9 GB of it build output (measured 2026-10-13).
A command nobody runs reclaims nothing, so from v1.17.0 **parking a lane sweeps it**.

**A finished lane takes itself off the books.** The sweep gives back build output; the
checkout itself is the bigger half (33.3 GB of the 52.6 GB left after a full sweep, measured
2026-10-13) and only `teamctl remove` gave that back. So when a lane is parked — `teamctl
stop`, or a plain `teamctl destroy` — every parked lane of the team is asked whether it is
finished, and a finished one goes: worktree, branch and record. All of these have to hold,
and **a check that cannot be answered keeps the lane**:

| Gate | What is asked | The lane stays, and says |
|------|---------------|--------------------------|
| parked | the session and the record: is it running? Not knowing counts as running | nothing: a running lane is working, not holding |
| not protected | `teamctl keep <role>` | `teamctl keep protects this lane` |
| nothing uncommitted | `git status`: no change to a tracked file, no untracked file that is not build output | `dirty: 2 uncommitted files` |
| HEAD on its branch | is the worktree's HEAD the tip of the lane's branch? A detached HEAD holds commits no branch leads back to | `its worktree is at 6c3143f, which is not the tip of its branch` |
| content in main | is everything on the branch in main, in `origin/main`, in the branch the lane was cut from, or in the branch checked out in your repository? Merged, cherry-picked and squashed all count | `unpushed at 6c3143f` when the tip is on no remote, `unmerged at 6c3143f` when it is |
| nothing stashed | was a stash entry made on this lane's branch? | `2 stash entries on its branch, newest 7be8ca3` |
| task closed | the store, by the lane's own name: no task that is not closed, and at least one that is | `task open (fp-12)` · `no task bead on record` · `cannot ask Beads (…)` |
| no open PR | `gh pr list --head <branch> --state open` | `open PR #41` · `cannot ask GitHub (…)` |

`teamctl status` prints that reason under the lane, with what the lane takes on disk:
`holding 1.9 GB: unmerged at 6c3143f`. Unreclaimable is acceptable; invisible is not.

Three things about it that are easy to get wrong:

- **A squash is seen, and plain `git cherry` would not see it.** `git cherry` compares commit
  by commit, so three commits squashed into one read as three commits that are nowhere
  (measured on git 2.50.1: three `+` lines, and `git branch --contains` says the same). So
  one throwaway commit is built that holds the branch's whole diff, and `git cherry` is asked
  about that. **The known limit:** if main changed a line next to one of the branch's hunks
  before the squash, the two patches differ in their context, nothing matches, and the lane
  is **kept** as unmerged. It errs toward disk, never toward work; `teamctl remove <role>` is
  how such a lane goes.
- **A stash does not die with its worktree**, so that is not why a stash keeps a lane.
  `refs/stash` is one list for the whole repository (measured: an entry made in a lane was
  still listed, and its commit still there, after the lane's worktree and branch were
  removed). A stash made on the lane's branch keeps the lane because it is work the "content
  in main" gate cannot see — a stash is not a commit on the branch — and once the branch is
  gone the entry names a branch that no longer exists, in a list nobody reads. Nothing is
  lost either way. A stash made on a detached HEAD belongs to no lane: it keeps none, and
  `teamctl reclaim --dry-run` names it once per repository.
- **Content that is only in a main you have not pushed still counts.** teamctl never deletes
  main, so that work is not at the risk a lane is. The line says so — `content in main
  (merged, at 1a2b3c4; main is not pushed)` — so that the record does not imply a safety that
  is not there.

Before the branch goes, where it was is printed and written down:
`sam: branch ai/review/sam-20261013-101500 was at <full sha>`. Every command that takes a
lane does that now — `reclaim`, `remove`, `destroy --worktrees` and `destroy --purge` —
because a sha in the record
is the difference between `git branch <name> <sha>` and an evening with `git fsck`.

**What changes for a lead:** `teamctl stop` on a worker whose task is closed and whose work is
merged removes that lane, record and all, so `teamctl restart` on it is gone. Run
`teamctl keep <role>` before stopping a worker you mean to bring back, or switch it off for
the team with `teamctl policy auto-reclaim off`. A team whose lead is gone has nobody left to
park a lane; `teamctl reclaim --all-teams`, from your own terminal, is what reaches those.

**A team whose lead is not running says why it is still here.** `teamctl teams` puts one
line under each orphaned team: what it holds, how its lead's last session ended (`lead
stopped itself 11:00Z`, or `no record of how the lead ended (crash, kill or reboot)`), how
many of its tasks are open, and which lanes hold and why. The status bar shows `orph N` when
there are any, and the dashboard shows `orphaned teams: N holding X`. Such a team is never
deleted for being quiet: a crashed lead and a finished one look the same from outside, so
only `teamctl finish` ends a team.

`teamctl remove` refuses a lane that holds commits or files somebody wrote, and build output
is not that: a `node_modules` (the `--link-node-modules` symlink included), the build caches
and wolfmux's own cleanup trash are swept without a question. `build`, `dist` and `target`
are the exception — when git neither tracks nor ignores one of them, remove asks, because a
handwritten `dist/deploy.sh` lives exactly there.

What is never deleted: a source file, a commit, git state, anything git tracks (a project
that commits its `dist` keeps it), a worktree with uncommitted changes, your own checkout.
A lane that lost its `node_modules` needs one `npm install` before its tools run again;
nothing else of it changes. Each directory is renamed inside its own worktree before it is
deleted, so a cleanup killed halfway leaves a `.wolfmux-removing-*` directory that the next
run clears, never a half-deleted `node_modules` that looks installed.
**Mail, tasks and memory** (`teamctl store` shows the backend; [below](#mail-tasks-and-memory))

| Command | Does |
|---------|------|
| `teamctl send <role>\|<team>.<role>\|--all "<subject>" ["<body>"] [--body-file <file>\|-] [--re <bead-id>]` | message an agent, every agent of this team, or reply to a bead |
| `teamctl mail [<role>] [--peek] [--json]` | your unread mail and open tasks; marks what it shows as read unless `--peek`. An agent reads only its own mail; a lead may look (read-only) at its own team's roles; the human reads anyone's |
| `teamctl wait [--from <addr>]… [--count <n>] [--timeout <dur>]` | wait for your new mail, print one header line per message and exit (0 mail, 124 timeout); marks nothing read, the body still comes by the hook. Also `teamctl mail --wait` |
| `teamctl task <role> "<title>" [-d "<text>"\|--body-file <file>\|-] [-p <0-4>] [--after <bead-id>]… [--spawn [<model>]] [--class <class>] [--why <reason>] [--review-of <id>]` | assign work; `--after` adds a dependency, `--spawn` starts a new lane only if the role is not on record; restart a parked lane. The `--class`, `--why` and `--review-of` options require v1.30.0. |
| `teamctl claim [<id>]` | claim your only open task, or the one you name; refuses one still waiting on an unclosed blocker |
| `teamctl done [<id>] "<summary>" [--task <id>] [--tests "<command: result>"] [--body-file <file>] [--allow-dirty] [--reviewed <sha>]` | report and close a task: the full report (summary, tests, commits, diff stat, `--body-file`) goes to a file, `<state>/reports/<id>.md`; the lead gets a notice of at most 600 characters, already marked read. With no id it takes the one task you have, if that one is claimed; with more than one open task it refuses and lists them (`--task <id>` names one) |
| `teamctl blocked [<id>] "<why>" [--task <id>]` | mark a task blocked and tell the lead why; the same rule picks the task when no id is given |
| `teamctl unblock [<id>] ["<why>"] [--task <id>] [--why-file <file>\|-] [--if-mark <n>]` | the task's assignee or the lead clears a blocked task back to in_progress; the other side gets one message; a task that is not blocked is refused (64), anyone else (77). You run it too, from your own terminal window outside tmux, for any task of the project: name the task and give a reason; the assignee and its lead are told. |
| `teamctl tasks [<role>\|--all] [--status <list>] [--json]` | a list of tasks; default is your own team, not closed |
| `teamctl show <id> [--json\|--report]` | one task (body, notes, blockers; a done task names its report file), or a message with its whole thread; `--report` prints the stored `teamctl done` report |
| `teamctl ledger` | the team's table from the store, at most 4,000 characters: open and in-progress tasks, tasks done lately with their report paths, the decisions. The lead gets it by itself after a compaction or a resume |
| `teamctl decide "<text>"\|--list\|--drop <n>` (lead adds and drops) | a dated decision that outlives a compaction, at most 300 characters; the last 30 are kept and shown in the ledger |
| `teamctl note <id> "<text>"` | a durable note on a task; notifies nobody |
| `teamctl reopen <id> "<why>"` (lead) | send a closed task back: open, the reason noted, the assignee told |
| `teamctl close <id> -r "<reason>" [--failed]` (lead) | close or reject any task of this team |
| `teamctl rotate <role> [--reason <text>] [--now]` | a worker's fresh conversation in the same worktree and branch, with a hand-over wolfmux writes (`run/<role>/memory/handover.md`: it opens with a line that session crons (`/loop`, `CronCreate`) do not survive, with their count when the last turn end reported one; then the task, the agent's own checkpoint text, commits, status and the uncommitted diff, its last five answers), shown once at its start. Waits for its turn to end (`WOLFMUX_ROTATE_WAIT`, 120 s); `--now` does not. The lead rotates any worker, a worker only itself (it gets "rotation started: end your turn", and a detached process rotates it once the turn has ended); policy `worker-rotation` does it by itself ([ADR-0039](docs/adr/0039-rotation.md)) |
| `teamctl checkpoint "<text>"\|--body-file <file>\|-\|--show [<role>]` | save where you left off, or print a role's stored checkpoint; shown again at the next `SessionStart` |
| `teamctl run -- <command> [args...]` | runs it; a long output goes to a log and you get its head, tail, failure lines and the path, with the command's own exit code. For Codex agents: a Claude Code agent gets the same for every Bash call by hook (policy `output-offload`) |
| `teamctl remember "<fact>" [--key <slug>]` | add to shared team notes, shown to every agent at session start |
| `teamctl memories [<query>] [--json]` | search shared team notes |
| `teamctl forget <key>` | remove one memory |
| `teamctl store [native\|beads [--migrate]]` | show, or switch, which backend holds this project's tasks, mail and memory (the unread count is the whole store's and names whose it is: `unread messages: 3 (lead 2, human 1)`); `--migrate` moves a Beads project's open work into the native store |

**Ending, deleting, checking**

| Command | Does |
|---------|------|
| `teamctl destroy [--worktrees] [--yes]` | end the team. Every worktree is kept; `--worktrees` also removes teammates that hold nothing, and takes the build output of all of them first |
| `teamctl destroy --purge [--force] [--keep-transcripts] [--memory] [--yes]` | the lead's memory folder (team memory) stays unless `--memory` is given. `--memory` is yours alone (the pane proof: an agent gets exit 77, even with a terminal), and asks you to type the team's name. Delete the whole team, once it is stopped (`teamctl destroy --team <name>` first; a running team is refused), and give its disk space back: shows sizes and any uncommitted or unmerged work, asks, then removes the session, worktrees, the branches teamctl created, records and its teammates' Claude Code transcripts. `--force` deletes that work too. Never touched: your checkout, other branches, Beads, other teams, the lead's own conversations |
| `teamctl metrics [--since <YYYY-MM-DD>] [--team <name>]` | what happened to tasks and messages: closed, accepted, reopened, blocked time, messages to the human, tokens (an estimate). Native store only; the numbers start at the upgrade ([the delivery loop](#the-delivery-loop)) |
| `teamctl doctor --prompts` | prompt health of the project's instruction files; report only, not together with `--probe` ([the delivery loop](#the-delivery-loop)) |
| `teamctl doctor [--probe]` | billing and credential isolation report: launchers, inherited keys, settings overrides, Keychain, logins. `--probe` also asks each provider whose key is set up whether its endpoint accepts it: one incomplete request each, nothing billed, only the HTTP status shown. Also the Beads store: its mode, journal and index size, whether it was ever compacted, and how long one bd call takes; past 1 GB of journal, 20 MB of index or 1.5 s a call it prints the compaction command (wolfmux never runs it). It warns about a `claude daemon run` process that carries an agent's identity (TEAM_ROLE, WOLFMUX_TEAM, BEADS_ACTOR; no other variable is printed), with the pid that started it and how to clear it; it never stops it |
| `teamctl models [--json] [--refresh]` | What `fable`, `opus`, `sonnet` and `haiku` mean today: alias, model id, label ("Opus 5.5") and where the id came from (a config pin, today's probe, the built-in id), then the model each running agent runs, where that is known from (`record`, or `transcript` when its record does not vouch for it) and the restart that moves it to a newer one. `--refresh` asks Claude Code again now. See [Always the newest model](#always-the-newest-model) |
| `teamctl version` · `teamctl help [<command> [<sub-command>]]` | since v1.29.4 `teamctl <command> --help` (or `teamctl help <command>`) prints that command's usage, options and what it does |

### Always the newest model

`fable`, `opus`, `sonnet` and `haiku` follow Claude Code's own aliases, which Claude Code
documents as "an alias for the latest model". With `WOLFMUX_MODEL_POLICY=latest` (the
default) teamctl asks Claude Code what an alias means for your account the first time an
agent starts on it each day: one tiny print-mode call, cached in `~/.wolfmux/models/`, never
made by `status`, the status bar or `doctor`. A new release (Opus 5.5 after Opus 5) reaches
new agents by itself. The id an agent starts on is written to its record, so its label is
right ("Opus 5.5"), and `teamctl doctor` and the status bar say when a running agent is on
an older model, with the `teamctl restart <role> --continue` that moves it. Nothing restarts
by itself. If the call fails, the built-in id is used and every spawn warns.

A pin wins: `WOLFMUX_OPUS_MODEL=<id>` in `~/.config/wolfmux/config` means that id until you
delete the line. `WOLFMUX_MODEL_POLICY=pinned` keeps the built-in ids of this release.

**One answer in every view.** Which model an agent runs is worked out in one place, and
`status`, `teams`, the dashboard, `models` and `doctor` all show that answer. It is the id
on the agent's record. When the record has no id (an agent started before v1.18.0), or the
agent's last answer names another model (Claude Code fell back to an earlier one at startup,
or `/model` changed it in the session), the answer is the model its transcript names, and
tables mark an unrecorded answer with a `*` (`known_from: transcript` in `--json`). A later
answer from another Claude family is adopted on the next `status`, `teams`, or `restart`
read, so restart and restore keep that model. Adoption needs an existing model id, an
answer newer than the last recorded model change, and the project lock; a busy lock leaves
it for the next read. Right after
`teamctl restart <role> --continue` the record is the newer word: the conversation still
ends with the old model's answer, and that answer says nothing about the new start. The
context share is of the window Claude Code declared for that very model. If nobody can
name the model (`Opus ?`), or nobody declared a window for it, you see the tokens and no
percentage: a share is never taken of another model's window. The status bar and shell
completion read the record only, for speed, and say `?` or `unknown` where it has no id.

`start`, `stop`, `restart`, `model`, `remove`, `destroy`, `approve`, `deny` and changing the `policy`
are for you and for the team's lead; a teammate that tries them is refused (exit 77).
From v1.21.1 an agent is who it says it is only inside its own pane: a chat that merely
inherited an agent's environment (for example a Claude background chat started from a lead's
pane) gets no notices, is told on every prompt that it is not that agent, and is refused
(exit 77) on every command that checks who may act. Every Claude agent also runs with Claude
Code's agent view off, so `/bg` cannot do this; a running agent gets that at its next restart.
The project-wide `lead-model` policy is for the human only. For example, the human chose
Fable for deployment-manager's lead: `teamctl model lead fable --team deployment-manager`.
That is a team choice, not a built-in exception. See the [manual](config/wolfmux/README.md#choosing-a-leads-model)
for switching models and the global settings side effect of typing `/model` in Claude.

### Tab completion

After `./install.sh`, a new zsh terminal completes `teamctl`: the commands with short
descriptions, the options of each command, and the values teamctl knows - roles,
teams, models, policy keys and their choices, layouts, pending approval ids, local
branch names.

```bash
teamctl <Tab>                 # the commands (teamctl re<Tab> offers remove and restart)
teamctl restart <Tab>         # the roles of your team (remove offers workers only)
teamctl spawn x <Tab>         # the models, with their labels
teamctl --team <Tab>          # the teams of this project
teamctl policy <Tab>          # the policy keys; teamctl policy worker-spawn <Tab> the choices
```

The knowledge lives in one backend inside teamctl (`teamctl _complete`); the zsh and
bash shims in `~/.config/wolfmux/completion/` are thin and only present what it
answers ([ADR-0026](docs/adr/0026-tab-completion.md)). The zsh shim registers only
when a completion system is loaded (compinit): it never switches one on by itself.
To try it without install.sh: `source <(teamctl completion zsh)`. In bash:
`eval "$(teamctl completion bash)"` (bash 3.2 cannot source a process substitution). Tab offers nothing? See
[TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md#tab-completion).

### Claude Code slash commands

`./install.sh` puts a Claude Code slash command per `teamctl` command you run by
hand into `~/.claude/commands/`, so they work in every project, not just this one:

```
/teamctl <args>         passthrough: runs teamctl $ARGUMENTS and prints the output
/team-status [--team X] /team-teams  /team-dashboard  /team-inbox  /team-approvals
/team-models [--refresh]          what fable/opus/sonnet/haiku mean today, and who runs an older model
/team-nudge <role> [--team X]
/team-spawn <role> <model> [...]
/team-prune [--dry-run]           asks before running without --dry-run
/team-destroy <team>              shows teamctl teams, asks, then stops the team and runs --purge --yes
```

Installed by content hash: a file already up to date is left alone, a stale copy of
wolfmux's own file is updated, and a file under the same name that you wrote yourself
is never touched — install.sh says so and names the file. Skip the whole step with
`./install.sh --no-claude-commands`.

### Branch names and other repositories

A teammate's branch is named by the team's **branch template**. The default reproduces the
names wolfmux has always used, `ai/<role>-<timestamp>` and `ai/<team>/<role>-<timestamp>`,
so nothing changes unless you change it:

```bash
teamctl policy branch-template 'feature-{ticket}-{role}-{ts}'   # this team, from now on
teamctl start fable --ticket AFD-1844                           # the team's default ticket key
teamctl spawn sam glm53 --ticket AFD-1844                       # feature-AFD-1844-sam-20260923-112233
teamctl spawn sam glm53 --branch feature-AFD-1844-sam           # or name the branch yourself
teamctl policy branch-template default                          # back to the built-in shape
```

Placeholders: `{team}` `{role}` `{ts}` `{ticket}`. `{ts}` is the timestamp and is required —
it is what keeps two teammates of the same role on two branches. A template with `{ticket}`
and a spawn with no ticket key is refused rather than guessed at (exit 64). Set this when
your repository's hooks require a shape, so teammates never have to commit with a skip
switch. `WOLFMUX_BRANCH_TEMPLATE` in `~/.config/wolfmux/config` is the default for every team.

teamctl deletes a teammate's branch (`teamctl remove`, `teamctl destroy --purge`) **only when
teamctl created it**, whatever it is called. A branch you made yourself is named and left alone.

A teammate can also work in a **different repository**:

```bash
teamctl spawn srv glm53 --repo ../fanpro-studio-server
```

Its worktree and branch are created there, from that repository's `HEAD` (or its `--base`),
under `~/.wolfmux/worktrees/<that repo>/teams/<team>/`. Worker isolation stays on and holds
that teammate to that worktree: both your project's checkout and the other repository's own
checkout are read-only for it. `teamctl status` (a `REPO` column, and `repo` in `--json`),
`diff`, `worktrees`, `remove` and `destroy` all run git in that repository, so what wolfmux
created there is also what wolfmux cleans up there.

### Models

For `teamctl start` and `teamctl spawn`:

| Key | Runs | Pays with |
|-----|------|-----------|
| `glm53` · `flash` | Claude Code + GLM-5.3 / GLM-5.3 Flash | Z.ai GLM Coding Plan |
| `kimi` | Claude Code + Kimi for Coding | Kimi for Coding subscription; the key is a Kimi Code membership key (Kimi Code console, starts `sk-kim`) |
| `minimax` | Claude Code + MiniMax M3 | MiniMax Coding Plan |
| `qwen` | Claude Code + Qwen 3.7 Plus | Alibaba Model Studio coding plan; the key starts `sk-sp-` |
| `moonshot` | Claude Code + Kimi K3 API | Moonshot platform API: metered, refuses to run until the owner sets `WOLFMUX_METERED=on`; the key comes from platform.kimi.ai |
| `deepseek` | Claude Code + DeepSeek V4 | DeepSeek API: metered, refuses to run until the owner sets `WOLFMUX_METERED=on` |
| `byteplus` | Claude Code + GLM 5.4 (fast tier DeepSeek 4.1 Flash) through BytePlus ModelArk | BytePlus ModelArk API: metered, same gate; Anthropic Messages endpoint `ark.ap-southeast.bytepluses.com/api/compatible`; Keychain item `wolfmux-byteplus`. Mechanical work only, never security, money, auth or customer data |
| `openrouter` | Claude Code + DeepSeek V4 through OpenRouter (default `deepseek/deepseek-v4-pro`) | OpenRouter prepaid credits: metered, same gate; the key comes from [openrouter.ai/settings/keys](https://openrouter.ai/settings/keys) and starts `sk-or-`. Any OpenRouter model: `openrouter:<vendor/model>` |
| `fable` · `opus` · `sonnet` · `haiku` | Claude Code + that Claude model | Claude subscription |
| `astra` | Codex CLI + GPT-6.3 Astra | ChatGPT subscription |
| `sol` | Codex CLI + GPT-6.2 Sol | ChatGPT subscription |
| `claude:<model-id>` · `codex:<model-id>` | any other model of those two subscriptions | the same subscription |
| `kimi:<id>` · `moonshot:<id>` · `deepseek:<id>` · `byteplus:<id>` · `minimax:<id>` · `qwen:<id>` · `openrouter:<id>` | any other model id of that provider (GLM is not pinnable: its plan covers exactly its two) | the same plan, or the same metered account |

Inspect the project’s effective model configuration with `teamctl models`. Use the provider catalog above to choose a model explicitly.

The provider facts (endpoint, model ids, context window, billing) live in one table,
`config/wolfmux/lib/providers.sh`; `teamctl`, the launchers, `doctor` and this page all
read it ([ADR-0020](docs/adr/0020-providers-beyond-the-three-subscriptions.md)). Each
provider's key lives in its own Keychain service (`wolfmux-kimi`, …; Z.ai keeps
`zai-coding-plan`); `WOLFMUX_<PROVIDER>_MODEL` / `_FAST_MODEL` pin a model id when a
vendor changes it. `teamctl status` marks a metered agent with `$` after its label.

The two Kimi keys are not interchangeable, and both say "Kimi" and start with `sk-`. A
**Kimi Code membership key** (from the Kimi Code console,
[kimi.com/code/console](https://www.kimi.com/code/console), starts `sk-kim`) belongs to `kimi`.
A key created at [platform.kimi.ai](https://platform.kimi.ai/console/api-keys) belongs to
`moonshot`. Put one in the other's slot and the endpoint answers 401 while everything on your
side looks right. `teamctl doctor --probe` finds that in a minute: it sends one incomplete
request per key you stored (nothing is generated, nothing is billed), shows only the HTTP
status, and says `the key in 'wolfmux-kimi' is rejected by <endpoint>`. It also warns when a
`kimi` key does not start with `sk-kim` or a `qwen` key with `sk-sp-`. Plain `teamctl doctor`
stays offline and never reads a key.

### Auth modes

A provider worker gets its key one of two ways (`WOLFMUX_<PROVIDER>_AUTH_MODE` in
`~/.config/wolfmux/config`):

- `helper` (the default): Claude Code is given a command that reads the Keychain on demand, so the
  key is never in an environment. Every provider worker also carries an inert
  `CLAUDE_CODE_OAUTH_TOKEN` (the login guard), so Claude Code prints
  `Both CLAUDE_CODE_OAUTH_TOKEN and apiKeyHelper set: auth may not work as expected`. That warning is
  expected and harmless (the helper's key is what is sent). It is not the cause of a 401 next to it.
- `env`: the vendor's own variable (`ANTHROPIC_API_KEY` for Kimi Code, `ANTHROPIC_AUTH_TOKEN` for the
  others). A last resort, for an endpoint that refuses helper-mode headers. It cannot fix a wrong key.
  With `ANTHROPIC_API_KEY` set, Claude Code's own documentation says it asks whether to use the key
  ("Do you want to use this API key?", default No) and remembers the answer, so an unattended worker
  waits at that prompt until a human answers it in the pane. Claude Code documents no setting that
  pre-approves the key, and Wolfmux does not edit your `~/.claude.json` to answer for you, so there
  is nothing to switch on.

A 401 means the key first: run `teamctl doctor --probe` before changing the mode.

### Mail, tasks and memory

Tasks, messages and shared team notes live behind one `teamctl store` interface, not inside
`teamctl` itself: a native `sqlite3` file per project (the default for a project with
nothing on disk yet), or the optional [Beads backend](docs/USAGE.md#optional-beads-backend). `teamctl store` with no
argument shows which; `teamctl store native --migrate` moves a Beads project's open
tasks, unread messages and memories into the native store and switches to it (nothing
is deleted from Beads). An agent started before the switch was taught the other
store's commands and should be restarted.

Delivery differs by CLI, not by backend: a message or task reaches a Claude Code agent
through its CLI's hooks, with the body, at the agent's next tool call — no round trip
through `teamctl show` or `teamctl mail` just to read it. A Codex agent has no such
hook, so it gets the one-line notice v1.23.0 gave it, typed only where the typing gates allow
([ADR-0032](docs/adr/0032-mail-through-the-clis-hooks.md)).

```bash
teamctl send backend "Need expires_at in the confirm response" "ISO-8601, UTC"
teamctl mail                                     # unread mail + your open tasks
teamctl task backend "Reset API" -d "POST /reset, POST /reset/confirm" -p 1
teamctl claim                                     # the one task assigned to you
teamctl done "feat: password reset API" --tests "pytest: 38 passed"
teamctl blocked "waiting on the frontend's contract for expires_at"
teamctl tasks                                     # this team's open work
teamctl close <id> -r "commit 4f2a9c1; 38 tests pass"       # the lead, on any task
```

Shared team notes and checkpoints answer two different questions: what has this project's
team already learned (`teamctl remember "<fact>"`, shown to every new, resumed or
compacted conversation; `teamctl memories [<query>]` searches it), and where did this
**role's own** last conversation leave off (`teamctl checkpoint "<done / next / watch
out>"`, shown again at the next `SessionStart`). An agent is told once at
`WOLFMUX_CONTEXT_WARN` percent of its conversation (default 60) to commit and write a
checkpoint, and once more at `WOLFMUX_CONTEXT_ROTATE` percent (default 80) to start
nothing new; the lead is messaged too, with the command that gives the task a fresh
conversation — `teamctl restart <role>`, which starts from that checkpoint, the inbox
and team memory ([ADR-0033](docs/adr/0033-shared-team-notes-context-watch-and-checkpoints.md)).

What a worker's own conversation starts with is a policy, `worker-context`
(`teamctl policy worker-context full|trim|lean`, `WOLFMUX_WORKER_CONTEXT`): `full` is
everything in `~/.claude`, as before; `trim` (the default) keeps your rules and
settings but switches off every plugin; `lean` also starts the worker with
`--setting-sources project,local`, so nothing from `~/.claude` is read at all — only
the project's own `CLAUDE.md` / `.claude/` and the per-agent hooks and guard. The lead
is never trimmed ([ADR-0034](docs/adr/0034-what-a-worker-starts-with.md)). A worker's
own CLI compacts its conversation about 33,000 tokens below `WOLFMUX_WORKER_COMPACT_WINDOW`
(default: made from the first request and the kept part measured in this team, plus
`WOLFMUX_CONTEXT_ROOM`); `off` leaves it to the CLI. CONTEXT in `teamctl status` is
used/limit against exactly that limit ([ADR-0038](docs/adr/0038-one-context-number.md)).

Behind the keys are launchers you can also run by hand: `claude-fable`, `claude-opus`,
`claude-sonnet`, `claude-haiku`, `codex-astra`, `claude-glm`, `claude-glm-flash`,
`claude-kimi`, `claude-moonshot`, `claude-deepseek`, `claude-byteplus`, `claude-minimax`, `claude-qwen`, `claude-openrouter`.
Each one first removes every inherited API key and endpoint override from its own
process; `claude-glm` then sets that provider's endpoint and model ids, for that
process only. Plain `claude` and `codex` keep their login, endpoint and model:
nothing global points anywhere.

## The memory map

Since v1.29.3, team memory (`teamctl memory`) keeps a map so the lead finds a note in one step. Each note may
carry a `hub:` (a project, a person, a theme). `mem map` writes `map/index.md` (one line per hub)
and `map/<hub>.md` (one line per note), both generated and capped in size. `mem link <a> <b>` links
two notes both ways. `mem map --suggest` proposes hubs and links from shared keywords and applies
nothing. `mem recall <words>` answers from a full-text index, `.meta/index.db`, and returns each hit
with its linked notes and its hub neighbours. `mem erase` and `purge` rebuild all of it in the same
run. To upgrade an existing folder: run `install.sh`, then `teamctl memory enable <team>` once for
each team that has a memory folder; it puts in the new `bin/mem` (the old one is backed up) and runs
`mem check`, which builds the map and the index. Whoever changes `bin/mem` must raise its
`# mem-tool-version:` line, or existing folders keep the old tool. Details: [docs/USAGE.md](docs/USAGE.md#the-memory-map).

## What is in this repository

| Path | What |
|------|------|
| `bin/` | `teamctl` and the three launchers (`claude-glm-flash`, `claude-opus`, `claude-sonnet`, `claude-haiku` and the provider names `claude-kimi`, `claude-moonshot`, `claude-deepseek`, `claude-byteplus`, `claude-minimax`, `claude-qwen`, `claude-openrouter` are symlinks the installer creates) |
| `config/wolfmux/notifier/` | source and icon of `Wolfmux.app`, the application `install.sh` builds so that clicking a notification opens the team |
| `config/wolfmux/` | everything installed to `~/.config/wolfmux/`: `lib/*.sh`, the notice hook, the team tmux config, the agent protocol, the user manual, launcher settings |
| `claude/permissions.json` | the narrow allow/ask rules merged into `~/.claude/settings.json` |
| `codex/wolfmux.rules.template` | Codex execpolicy rules so an Astra lead can run `teamctl` (and `bd` on the optional Beads backend) |
| `install.sh`, `uninstall.sh` | reversible installation |
| `migrate-from-ai-team.sh` | one-time move from v1.1 and earlier, when this was called "ai-team" ([why](docs/adr/0014-rename-to-wolfmux.md)) |
| `tests/` | `smoke.sh` (isolated lifecycle checks, no model calls), `disk.sh` (the worktree cleanup, the spawn guard and every safety rule that keeps them off your work), `reclaim.sh` (a finished lane is taken off the books and every lane with something still to lose stays, one gate at a time; stand-ins answer for `bd` and `gh`), `nudge-typing.sh` (a notice never lands in a half-typed line), `inbox.sh` (nothing is typed into the human's conversation while he is working in it, and the agent still learns about the bead even when it is idle), `dashboard.sh` (the read-only view of every team on the machine, and the status-bar segment), `human-inbox-keys.sh` (`prefix N` and `prefix O` really open their popups on tmux 3.7c, and the messages popup reads keys, not a terminal's focus reports and replies; v1.20.1), `providers.sh` (the provider table — every provider's facts, keys and settings — and the config file's allowlist), `docs.sh` (does the documentation name every command, option, policy key, model and setting the code has), `permissions.sh` (what the installer does to `~/.claude/settings.json`, in a throwaway `HOME`), `models.sh` (the newest model resolved at spawn, a pin that wins, one probe a day, the fallback warning, labels from the id, the drift check; a stand-in answers for Claude Code), `migration.sh` (the move from v1.1, same), `credential-routing.sh` (evidence for the billing/credential design). The check counts are in [docs/VERIFICATION.md](docs/VERIFICATION.md); `smoke.sh`'s figure is its clean shape (`HUP` and `INT` at their defaults — a detached launch skips one check per signal it leaves ignored), and `docs.sh` guards none of these numbers (see `docs/ROADMAP.md`) |
| `tools/` | `wolf-art.py` (the one pixel drawing behind the terminal wolf, the logo and the hero) and `flow-diagrams.py` (the sequence diagrams); only needed to change the artwork |
| `docs/` | the documentation below, and `docs/diagrams/` |

## After a reboot

After a reboot or crash, run `teamctl restore [--dry-run] [--yes] [--no-tabs]` from your
own terminal. It shows the teams it will restore and asks once (Enter continues). It
brings back their leads one at a time, sends each a team message and a nudge, then
opens their iTerm2 tabs in the saved order. `--dry-run` only shows the plan; `--yes`
skips confirmation; `--no-tabs` leaves attaching to you. Already running leads,
deliberately stopped teams and removed teams are skipped. Workers stay parked.
Claude leads without a stored conversation id are also skipped, with a command to
resume the right conversation by hand. Codex still uses `--continue`.

The status bar saves the running teams once a minute while a client is attached.
Restore waits for memory and load to settle before each start. If iTerm2 is unavailable
or Automation is refused, it prints the attach commands. Anyone may preview the plan;
only you, or the orphan steward for teams you founded in its project, may run it.
Policy `restore-on-limit` defaults to `report`: a lead blocked on a usage limit is
listed. Set `teamctl policy restore-on-limit opus` to restart it on that model instead.
The global default is `WOLFMUX_RESTORE_ON_LIMIT` in the config file. No login item is installed.

## Documentation

| Read this | To learn |
|-----------|----------|
| [the website](https://ammarfarooqi.github.io/wolfmux/) | the same documentation as a site, with a wiki of short guides; built from [site/](site/README.md) |
| [docs/GOALS.md](docs/GOALS.md) | what this is for, the hard constraints, the non-goals |
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) | components, process and environment model, data flows, file layout |
| [docs/diagrams/](docs/diagrams/README.md) | every diagram on one page: architecture, several teams, billing isolation, how work travels, approvals, notifications |
| [docs/SETUP.md](docs/SETUP.md) | installing on a machine, what gets touched, updating, uninstalling |
| [docs/USAGE.md](docs/USAGE.md) | a full working session, command reference, the optional Beads backend |
| [docs/SECURITY.md](docs/SECURITY.md) | how subscription-only billing and credential isolation are enforced, with evidence |
| [docs/VERIFICATION.md](docs/VERIFICATION.md) | what was tested, how, and the results |
| [docs/BUILD-LOG.md](docs/BUILD-LOG.md) | the steps this system was built in, including what went wrong |
| [docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md) | symptoms and fixes |
| [docs/demo-script.md](docs/demo-script.md) | the demo script: what to show and say, step by step |
| [docs/wording.md](docs/wording.md) | the tagline, GitHub description and opening, kept in one place |
| [docs/map-beast-petting.md](docs/map-beast-petting.md) | design note: how the Map's beasts move when you pet them |
| [docs/ROADMAP.md](docs/ROADMAP.md) | known limits and what a V2 could be |
| [docs/adr/](docs/adr/README.md) | the architecture decisions, each with alternatives and consequences |
| [config/wolfmux/TEAM_PROTOCOL.md](config/wolfmux/TEAM_PROTOCOL.md) | the rules every agent receives at launch |

## Requirements

macOS (uses the login Keychain and `/bin/bash` 3.2), `tmux`, `git`, `jq`,
`sqlite3` 3.38 or newer (ships with macOS), and
[Claude Code](https://code.claude.com/docs/en/setup) signed in with a Claude
subscription. The Codex CLI signed in with ChatGPT (the copy bundled in ChatGPT.app
works) is checked by `teamctl doctor` and counted as a failure when missing today,
so install it too. [Beads](https://github.com/gastownhall/beads) (`bd`) is optional:
it is needed only for the [optional Beads backend](docs/USAGE.md#optional-beads-backend). A Z.ai GLM Coding Plan key is needed only
for GLM workers (`doctor` warns without it). The other providers (Kimi, Moonshot,
DeepSeek, BytePlus, MiniMax, Qwen, OpenRouter) are optional:
add a key when you want their workers ([SETUP.md](docs/SETUP.md#3-the-keys)). No
Node, Docker, database server or daemon.

## Frequently asked questions

Short answers; the full set is in the [FAQ](site/wiki/faq.md).

- **Is it production ready?** 57 of 83 test scripts run their checks on every pull request and on every push to main and release/** (see [Is it ready?](#is-it-ready)). See [Is it ready?](#is-it-ready) and [the answer](site/wiki/faq.md#is-wolfmux-production-ready).
- **Do I need to know tmux?** Not to start. [Answer](site/wiki/faq.md#do-i-need-to-know-tmux).
- **Am I locked to certain models?** No. [Answer](site/wiki/faq.md#am-i-locked-to-certain-models).
- **How is it different from Claude Code alone, Claude Squad, Cursor or Aider?** [Answer](site/wiki/faq.md#how-is-wolfmux-different-from-claude-code-claude-squad-cursor-and-aider).
- **What if an agent gets stuck?** [Answer](site/wiki/faq.md#what-happens-when-an-agent-gets-stuck).
- **Where do I get help?** [GitHub issues](https://github.com/ammarfarooqi/wolfmux/issues) and [docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md).

## Changing it

The repository is the source of truth. Edit here, run `tests/smoke.sh` and
`tests/docs.sh`, then `./install.sh` to copy the change into place. `tests/docs.sh` reads
the code for what exists and fails, naming what is missing where, until `teamctl help`,
this page and [docs/USAGE.md](docs/USAGE.md) show every command, alias and option, those
three and the user manual name every policy key and model, and every setting is in the
config template and explained.

## License

Wolfmux is licensed under the Apache License, Version 2.0. See [LICENSE](LICENSE).

Copyright 2026 Ammar Farooqi.

If you redistribute Wolfmux, keep the LICENSE and NOTICE files with it.

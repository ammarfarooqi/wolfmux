---
title: Frequently asked questions
description: "Short answers about Wolfmux: what it is, what it runs on, which models and billing it uses, how teams and worktrees behave, and what its safety limits are."
order: 130
---

These are the questions people ask first about Wolfmux, each answered from the project's own documentation. Each answer links to the page that covers the topic in full.

## Basics

### What is Wolfmux?

Wolfmux is a local, multi-model AI development team on one Mac. One lead agent plans, delegates and reviews, and any number of worker agents implement in parallel. Every agent is a real CLI in its own visible pane, on its own git branch and worktree, and one command, `teamctl`, drives all of it. See [How Wolfmux works](/wiki/architecture/).

### Does Wolfmux work on Linux or Windows?

No. Wolfmux is macOS only. It uses the macOS login Keychain for provider keys and the `/bin/bash` 3.2 that ships with macOS. It is built and tested on macOS (arm64). See [Installation](/wiki/installation/).

### What do I need to install it?

You need macOS, `tmux`, `git` and `jq`, plus `sqlite3` 3.38 or newer (it ships with macOS). You also need Claude Code signed in with a Claude subscription. `teamctl doctor` reports a missing Codex CLI (signed in with ChatGPT) as a failure today, so install it too. A Z.ai GLM Coding Plan key is needed only for GLM workers; `doctor` warns without it. Beads and the other providers are optional. No Node, Docker, database server or daemon is needed. The steps are in [Installation](/wiki/installation/).

### Is Wolfmux production ready?

It is a young project. The first commit is from 2026-09-20. New versions come out often; the latest is v1.29.7 (2026-12-18). See the [releases](https://github.com/ammarfarooqi/wolfmux/releases) and the [commits](https://github.com/ammarfarooqi/wolfmux/commits/main). The test scripts are in the `tests/` folder, and `tests/smoke.sh` runs the whole lifecycle with stand-in agents. GitHub runs part of the test suite on every pull request and on every push to main; the rest needs a real terminal or a model login, so run it yourself before you rely on it. Wolfmux is not a sandbox either (see Safety below). The licence is Apache-2.0.

### Do I need to know tmux?

Not to start. `teamctl start` makes the session and panes, `teamctl spawn` makes each worker's pane, branch and worktree, and the mouse works. A few keys help: `d` to detach, `z` to zoom a pane, `N` for notices and `O` for the dashboard (after the tmux prefix key; the status bar lists the others). `teamctl attach` brings you back, and `teamctl focus <role>` jumps to an agent's pane. You never type `git worktree` commands. See [Teams, panes and git worktrees](/wiki/teams-and-worktrees/).

### Am I locked to certain models?

No. Any model can lead a team and any model can work in one, in any mix. The one exception: the metered providers (moonshot, deepseek, byteplus, openrouter) refuse to start until the owner turns them on in their config. A Codex lead gets no automatic team memory (Wolfmux warns about it) and is woken differently from a Claude lead. Wolfmux names no default worker: you pick the model each time you run `teamctl spawn`. The four metered providers (moonshot, deepseek, byteplus, openrouter) are billed per token and stay off until the owner turns them on with `WOLFMUX_METERED=on`. See [Models and providers](/wiki/models-and-providers/).

### How is Wolfmux different from Claude Code, Claude Squad, Cursor and Aider?

These facts come from each tool's own pages as read on 2026-12-13. Check them again before you decide.

- **Claude Code alone** is a coding agent for the terminal, editors and the web. Its [docs](https://code.claude.com/docs/en/overview) describe agent teams with a lead, a shared task list and messaging, and sub-agents that can run in a temporary git worktree. If Claude alone is enough, use it alone. Wolfmux adds many vendors in one team, a git worktree for every worker, optional review and accept gates, and a dashboard across projects.
- **[Claude Squad](https://github.com/smtg-ai/claude-squad)** is a terminal app that runs several agents (Claude Code, Codex, Gemini, Aider) in separate tmux sessions and git worktrees. If you want parallel sessions that you steer yourself, it fits. Wolfmux adds a lead agent that plans and reviews, tasks, mail, optional review gates and team memory.
- **Cursor** says on its features page that it can launch fleets of agents in parallel and offers models from several vendors. It is a different product with its own plans. If you want an editor-centred or cloud-agent workflow, use it. Wolfmux runs on your Mac, in the terminal, with the plans you already hold.
- **[Aider](https://github.com/Aider-AI/aider)** is terminal pair programming that commits its changes to git. Its architect mode can use two models in one turn (an architect and an editor). For one-on-one editing with almost any model, use it. Wolfmux is for several agents on one project.

### What happens when an agent gets stuck?

A worker can run `teamctl blocked "<why>"`, which tells the lead, or `teamctl ask` for a decision. If a Claude worker stops on an API error or a usage limit, the lead is told after about 5 minutes. This detection does not cover Codex agents, the lead itself, or every kind of stall, and Wolfmux never types into the pane for you. `teamctl nudge <role>` resends a notice, `teamctl restart <role> --continue` restarts it in the same worktree, and `teamctl rotate <role>` starts a fresh conversation with a hand-over. `teamctl capture <role>` shows what the agent's pane holds and `teamctl stop <role>` closes it. Timed reminders and escalation need `teamctl policy clocks on` (off by default) and the native store; `teamctl ask` itself needs the native store and clocks on to run at all. `teamctl stop` and `destroy` reclaim a finished lane automatically when auto-reclaim is on (the default). You can turn it off, and `teamctl keep <role>` protects a lane. See the [USAGE guide](https://github.com/ammarfarooqi/wolfmux/blob/main/docs/USAGE.md) and [Troubleshooting](https://github.com/ammarfarooqi/wolfmux/blob/main/docs/TROUBLESHOOTING.md).

### Where do I get help?

Open an issue at [GitHub issues](https://github.com/ammarfarooqi/wolfmux/issues). Known symptoms and fixes are in [Troubleshooting](https://github.com/ammarfarooqi/wolfmux/blob/main/docs/TROUBLESHOOTING.md). GitHub Discussions is not turned on.

### Do I need Beads?

No. Beads is optional. A new project stores tasks, messages and memory in a native `sqlite3` file, which needs no extra tool. A project that already uses Beads can stay on it, and you can switch with `teamctl store`. See [Optional: Beads backend](/docs/usage/#optional-beads-backend).

### How do I update Wolfmux?

Run the install line again: `curl -fsSL https://raw.githubusercontent.com/ammarfarooqi/wolfmux/main/get.sh | bash`. It installs the newest release. With Homebrew, run `brew upgrade ammarfarooqi/wolfmux/wolfmux`, then the `install.sh` line that `brew` prints. After either one, run `teamctl doctor`. Update Claude Code with `claude update`. Codex comes from the ChatGPT desktop app, so update that app. Some changes reach an agent only when it starts, so after an update run `teamctl restart <role> --continue`. See [Installation](/wiki/installation/).

### How do I install or update Wolfmux Map?

Install or update Wolfmux first, then the app. Use Homebrew or download the disk image from the [download page](/download/). See [Mac app installation and updates](/wiki/installation/#wolfmux-map-for-mac).

### Where do worktrees live?

Outside your project, under `~/.wolfmux/worktrees/<project>/`, so nothing is nested in your repository. A teammate's branch and worktree are made by `teamctl spawn`. The lead does not get a worktree: it works in your own checkout. See [Teams, workspaces and git worktrees](/wiki/teams-and-worktrees/).

## Models and cost

### Does Wolfmux use API billing?

Not by default. Inference runs on subscriptions: Claude, ChatGPT and the coding plans of Z.ai, Kimi, MiniMax and Alibaba. Four providers are pay-as-you-go APIs (Moonshot's platform, DeepSeek, BytePlus and OpenRouter). They refuse to run until you store their key and set `WOLFMUX_METERED=on` yourself. Wolfmux never uses Anthropic API billing, OpenAI API billing, LiteLLM or any metered proxy. See [Security and billing](/wiki/security-and-billing/).

### Which AI models can I use?

You can use Fable, Opus, Sonnet and Haiku (Claude Code), GPT-6.3 Astra and Sol (Codex CLI), GLM-5.3 and GLM-5.3 Flash, and the provider keys `kimi`, `moonshot`, `deepseek`, `byteplus`, `minimax`, `qwen` and `openrouter`. `claude:<model-id>` and `codex:<model-id>` reach any other model of those two subscriptions. See [Models and providers](/wiki/models-and-providers/).

### Can Claude and GPT work in the same team?

Yes. Any model can sit in any seat, as lead or as teammate, mixed freely in one team. A Claude lead can take a Codex teammate for one review, and a Codex lead can take a Sonnet teammate. The commands and the team protocol are the same whichever model leads. See [Models and providers](/wiki/models-and-providers/).

### How is it different from running several Claude Code windows?

Each agent gets its own git branch and worktree, so two agents never edit the same working tree. A guard keeps teammates inside their own worktree. Agents share one set of commands for messages and tasks, and a lead assigns work, reviews diffs and integrates. A desktop notification tells you when an agent finishes. It also mixes models from several providers in one team. See [Teams, workspaces and git worktrees](/wiki/teams-and-worktrees/).

## Working with teams

### What happens to my work when I stop a team?

`teamctl destroy` ends the tmux session and keeps worktrees, branches and commits. `teamctl destroy --worktrees` also removes worktrees that are clean and branches that are fully merged, and names any teammate that still holds work. `stop` and `destroy` do sweep build output such as `node_modules`, and a lane whose task is closed and whose work is in main is removed. Use `teamctl keep <role>` first to protect one. See [Disk cleanup](/wiki/disk-cleanup/).

### Can I run several teams in one project?

Yes. The first team is called `default`, and you name each further one with `teamctl start --team <name>`. Each has its own lead, teammates and worktrees, and all of them share the project's store, so teams can message each other. See [Teams, workspaces and git worktrees](/wiki/teams-and-worktrees/).

### What happens after a reboot?

No team is running. Run `teamctl restore` from your own terminal. It shows a plan, asks once, and restarts the leads that were running at the last snapshot, one at a time. Teammates stay parked, and you bring them back with `teamctl restart <role> --continue`. See [Restore teams after a reboot](/wiki/restore-after-reboot/).

### How do teammates' changes get into my branch?

The lead integrates, in your project root. It reviews a teammate's work with `teamctl diff <role>` and then cherry-picks or merges the commits. With the worktree guard on, a Claude Code teammate cannot push to main or change your checkout. See [Teams, workspaces and git worktrees](/wiki/teams-and-worktrees/).

### How do I get disk space back?

Run `teamctl prune --dry-run` to see what parked lanes hold, then `teamctl prune` to delete build output. `teamctl reclaim` removes finished lanes whole, and `teamctl finish` ends a finished team. Each one checks that nothing unsaved is lost before it deletes. See [Disk cleanup](/wiki/disk-cleanup/).

## Safety

### Is Wolfmux a sandbox?

No. Every agent runs as your macOS user, and the permission prompts of each CLI remain the safety boundary. The worktree guard is a guard against mistakes, not a sandbox, and Wolfmux wires it for Claude Code teammates only today. See [Security and billing](/wiki/security-and-billing/).

### Can a teammate change my checkout or push to main?

With the worktree guard on (the default), the guard refuses a Claude Code teammate's tool calls that change your checkout, read another teammate's worktree, switch or delete branches, push to main or drive tmux. The refusal tells the teammate to ask its lead. Wolfmux does not wire this guard for Codex teammates today. See [Teams, panes and git worktrees](/wiki/teams-and-worktrees/).

### Where are my provider keys stored?

In the macOS login Keychain, one service per provider (the Z.ai key is in `zai-coding-plan`, the others in `wolfmux-<provider>`). They are not kept in source files, shell history, git or logs. Any agent runs as your user, so it could read a key with the `security` command. A plan key's exposure is that plan's quota. See [Security and billing](/wiki/security-and-billing/).

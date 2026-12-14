---
title: Frequently asked questions
description: Short answers about Wolfmux: what it is, what it runs on, which models and billing it uses, how teams and worktrees behave, and what its safety limits are.
order: 130
---

These are the questions people ask first about Wolfmux, each answered from the project's own documentation. Each answer links to the page that covers the topic in full.

## Basics

### What is Wolfmux?

Wolfmux is a local, multi-model AI development team on one Mac. One lead agent plans, delegates and reviews, and any number of worker agents implement in parallel. Every agent is a real CLI in its own visible pane, on its own git branch and worktree, and one command, `teamctl`, drives all of it. See [How Wolfmux works](/wiki/architecture/).

### Does Wolfmux work on Linux or Windows?

No. Wolfmux is macOS only. It uses the macOS login Keychain for provider keys and the `/bin/bash` 3.2 that ships with macOS. It is built and tested on macOS (arm64). See [Installation](/wiki/installation/).

### What do I need to install it?

You need macOS, `tmux`, `git` and `jq`, plus `sqlite3` 3.38 or newer (it ships with macOS). You also need Claude Code signed in with a Claude subscription and the Codex CLI signed in with ChatGPT. Other providers, such as the Z.ai GLM Coding Plan, are optional, and metered billing is opt-in. No Node, Docker, database server or daemon is needed. The steps are in [Installation](/wiki/installation/).

### Do I need Beads?

No. Beads is optional. A new project stores tasks, messages and memory in a native `sqlite3` file, which needs no extra tool. A project that already uses Beads can stay on it, and you can switch with `teamctl store`. See [Optional: Beads backend](/docs/usage/#optional-beads-backend).

### How do I update Wolfmux?

From your clone of the repository, run `git pull && tests/smoke.sh && ./install.sh`, then `teamctl doctor`. Update Claude Code with `claude update`. Codex comes from the ChatGPT desktop app, so update that app. Some changes reach an agent only when it starts, so after an update run `teamctl restart <role> --continue`. See [Installation](/wiki/installation/).

### Where do worktrees live?

Outside your project, under `~/.wolfmux/worktrees/<project>/`, so nothing is nested in your repository. A teammate's branch and worktree are made by `teamctl spawn`. The lead does not get a worktree: it works in your own checkout. See [Teams, workspaces and git worktrees](/wiki/teams-and-worktrees/).

## Models and cost

### Does Wolfmux use API billing?

Not by default. Inference runs on subscriptions: Claude, ChatGPT and the coding plans of Z.ai, Kimi, MiniMax and Alibaba. Four providers are pay-as-you-go APIs (Moonshot's platform, DeepSeek, BytePlus and OpenRouter). They refuse to run until you store their key and set `WOLFMUX_METERED=on` yourself. Wolfmux never uses Anthropic API billing, OpenAI API billing, LiteLLM or any metered proxy. See [Security and billing](/wiki/security-and-billing/).

### Which AI models can I use?

You can use Fable, Opus, Sonnet and Haiku (Claude Code), GPT-6.2 Astra and Sol (Codex CLI), GLM-5.3 and GLM-5.3 Flash, and the provider keys `kimi`, `moonshot`, `deepseek`, `byteplus`, `minimax`, `qwen` and `openrouter`. `claude:<model-id>` and `codex:<model-id>` reach any other model of those two subscriptions. See [Models and providers](/wiki/models-and-providers/).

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

No. Every agent runs as your macOS user, and the permission prompts of each CLI remain the safety boundary. The worktree guard is a guard against mistakes, not a sandbox, and it exists for Claude Code teammates only because Codex has no such hook. See [Security and billing](/wiki/security-and-billing/).

### Can a teammate change my checkout or push to main?

With the worktree guard on (the default), the guard refuses a Claude Code teammate's tool calls that change your checkout, read another teammate's worktree, switch or delete branches, push to main or drive tmux. The refusal tells the teammate to ask its lead. A Codex teammate has no such guard. See [Teams, workspaces and git worktrees](/wiki/teams-and-worktrees/).

### Where are my provider keys stored?

In the macOS login Keychain, one service per provider (the Z.ai key is in `zai-coding-plan`, the others in `wolfmux-<provider>`). They are not kept in source files, shell history, git or logs. Any agent runs as your user, so it could read a key with the `security` command. A plan key's exposure is that plan's quota. See [Security and billing](/wiki/security-and-billing/).

---
title: How Wolfmux works
description: An overview of Wolfmux's design: teamctl and the store as two planes, agents as separate processes, launchers, where state lives, and the goals and non-goals.
order: 110
---

Wolfmux is a set of bash scripts that run a team of AI coding agents on one Mac. This page explains the parts and how they fit: what `teamctl` does, where tasks and messages live, how an agent process starts, where files are kept, and what the project sets out to do and not to do. The full reference is [the architecture document](/docs/architecture/).

## Two tools, two planes

![Architecture: teamctl is the control plane, the store is the data plane, and one hook connects them](/assets/diagrams/architecture.svg)

| Plane | Tool | Owns |
|-------|------|------|
| Control | `teamctl` | agent sessions, which model runs where, git worktrees and branches, start, stop, restart, destroy, diagnostics |
| Data | `teamctl`'s store interface | tasks, dependencies, messages, shared team notes, history, who did what |

`teamctl` runs processes. The store carries the work. The store is a native `sqlite3` file per project by default, or Beads for a project already on it ([ADR 0035](/docs/adr/0035-a-store-of-our-own/)). Every module above the store calls one interface, so neither the commands nor the agents differ by backend.

One hook connects the two planes. When a message or task is written, a hook calls `teamctl` to tell the recipient. In the other direction, `teamctl` reads the store in exactly one place: before a finished lane is taken off the books, it asks which tasks are closed. It reads only, once per run.

`teamctl` is about 8,600 lines of bash in small modules. It is written for the `/bin/bash` 3.2 that ships with macOS, and depends only on `tmux`, `git`, `jq` and, for the native store, `sqlite3` 3.38 or newer. There is no Node, Docker, database server or daemon.

## Agents are separate processes

Teams run on a dedicated tmux server, `tmux -L wolfmux`, with its own config file. Your default tmux server and your `~/.tmux.conf` are untouched. The team config reads your own config first if you have one.

A pane runs the agent directly: `teamctl _run-agent <root> <role>`, passed as separate arguments, with no `sh -c` and no quoting layer. That command sets the role, changes into the worktree, builds the protocol prompt and `exec`s the launcher. So the pane's process is the agent.

tmux is the source of truth for whether an agent is alive. Panes are found by a pane option, `@ai_role`, not by index or title. Task state never comes from parsing terminal output.

![Several teams in one project: each has its own session, lead and worktrees, and all share one store](/assets/diagrams/teams.svg)

Each team has its own session, state and worktrees. All teams of a project share its store, which is how teams message each other. See [Teams, workspaces and git worktrees](/wiki/teams-and-worktrees/).

## Launchers

Each launcher cleans its own process environment, then starts the real CLI. Your shell is never modified. The launchers are `claude-fable`, `claude-opus`, `claude-sonnet`, `claude-haiku`, `codex-astra`, `claude-glm`, `claude-glm-flash` and the provider launchers `claude-kimi`, `claude-moonshot`, `claude-deepseek`, `claude-minimax`, `claude-qwen` and `claude-openrouter`.

Every Claude launcher removes all `ANTHROPIC_*` and `CLAUDE_CODE_USE_*` variables first. `codex-astra` removes all `OPENAI_*`, `CODEX_API_KEY` and `CODEX_ACCESS_TOKEN`. A provider's endpoint and model ids exist only inside the launcher for that provider, for that process only. Plain `claude` and `codex` keep their own login, endpoint and model. `WOLFMUX_DRY_RUN=1 <launcher>` prints what would run, without secrets.

![Billing isolation: what each launcher removes from its own process, what it pins, and who gets paid](/assets/diagrams/billing-isolation.svg)

One model table in the code says which launcher serves which model key, and one provider table holds each provider's endpoint, Keychain service, billing and model ids. Nothing else in the code is model-specific, which is why any model can lead. See [Security and billing](/wiki/security-and-billing/) and [Models and providers](/wiki/models-and-providers/).

## How work travels

![Message flow: a task goes out through the store, the worker's hooks hand it over, and the result comes back the same way](/assets/diagrams/message-flow.svg)

1. The lead runs `teamctl send` or `teamctl task`. The item is durable in the store.
2. For a Claude Code agent whose pane runs, the item is spooled and flagged. Every agent also gets one notice line in its inbox file.
3. The agent's own hooks hand over the item with its body at its next tool call, or at the end of its turn.
4. The agent reads the body in its own conversation and acts on it.

The body never passes through tmux on the hook path, so there is nothing to quote, escape or truncate. A Codex agent has no such hooks and gets a typed one-line notice instead. See [Mail, tasks and memory](/wiki/mail-tasks-and-memory/).

When a worker asks permission for a tool, the lead can decide it, if you set `teamctl policy worker-permissions lead`. The default is `skip`.

![Approval flow: a worker's permission request goes to the lead, which approves or denies it](/assets/diagrams/approval-flow.svg)

When an agent finishes a turn, a hook sends a desktop notification through the terminal attached to the team, so a click brings that tab forward.

![Notification flow: a Stop hook, an OSC 9 notification to the attached window, and a click that returns to the team](/assets/diagrams/notification-flow.svg)

## State and file layout

```text
~/bin/                          teamctl and the launchers
~/.config/wolfmux/              code, tmux.conf, TEAM_PROTOCOL.md, README.md, config
~/.wolfmux/state/<project>/     meta.json (including policy), agents/<role>.json, approvals/,
                                events.jsonl, store (which backend), store.db (native store),
                                run/<role>/ (call counter, turn state, mail spool, checkpoint)
~/.wolfmux/worktrees/<project>/ one directory per teammate
<project>/.beads/               tasks and messages, for a project kept on Beads
macOS Keychain                  one service per provider
```

`<project>` is the directory name plus six hex characters of its path hash. Nothing of `teamctl`'s is written inside your repository. Persistent settings come from `~/.config/wolfmux/config`, read as `KEY=value` lines and never sourced. A file is needed because a pane's environment comes from the tmux server, not from the shell that ran `teamctl spawn`.

## How agents learn the rules

`_run-agent` builds a prompt from a short header (role, kind, model, worktree, branch, base) plus the team protocol, and injects it at launch: `--append-system-prompt` for Claude Code, `-c developer_instructions` for Codex. No `CLAUDE.md` or `AGENTS.md` is edited, and only team sessions see the protocol. Teammates also get a one-sentence kickoff telling them to read their inbox (`--no-kickoff` skips it). The lead gets none, because you drive it. See [ADR 0009](/docs/adr/0009-protocol-injected-at-launch/).

## Goals

Run a small AI development team locally, the way you would run a human one: a lead that acts as architect, coordinator and reviewer, and workers that implement, all visible at once in panes. Teammates can talk to each other directly. The hard constraints are:

- Metered inference is never reached by accident. Subscriptions are the default.
- Normal `claude` is never redirected.
- Credentials are never exposed in source, history, git, logs or chat.
- Your existing configuration is preserved, and anything edited is backed up first.
- Agents never share a working tree.
- State is structured. Terminal output is never parsed for task state.
- Orchestration is model-neutral.
- Everything is reversible and removable.
- No heavy infrastructure.

## Non-goals

- A web UI, a service, an MCP server, Redis or Docker.
- Unattended operation. A human can see and interrupt every agent.
- Sandboxing agents from your user account. Every agent runs as the macOS user, and each CLI's permission prompts remain the safety boundary.
- Cross-machine teams.

## Related pages

- [Teams, workspaces and git worktrees](/wiki/teams-and-worktrees/)
- [Mail, tasks and memory](/wiki/mail-tasks-and-memory/)
- [Security and billing](/wiki/security-and-billing/)
- [Frequently asked questions](/wiki/faq/)
- [Goals document](/docs/goals/) and [roadmap](/docs/roadmap/)
- [ADR 0008: agents as separate processes](/docs/adr/0008-agents-as-pane-processes/)

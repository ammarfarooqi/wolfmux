---
title: Spend fewer tokens
description: "The Wolfmux settings that cut token use: lead rotation, a cheap reader model, fresh worker conversations, output offload, context warnings and metrics."
order: 70
---

Every agent sends its whole conversation again with each request, so what an agent starts with and what it adds along the way decides the cost. This page lists the policies that keep conversations small, and how to see what they save.

## Policies that save tokens

- **A fresh lead conversation.** With `lead-rotation auto`, a Claude lead whose context is over `context-budget` tokens (default 150000, at least 60000) gets a new conversation at its turn end. The new one reads the team's state from the store. Claude only.
- **A cheaper model for reading.** `reader-model haiku` runs an agent's reading helpers on that model. For Claude it is the model named. For Codex, any value but `off` means `gpt-6-luna`. A helper that names its own model keeps it. It takes effect at the next start.
- **A fresh worker conversation per task.** With `task-context fresh`, a Claude worker that claims a new task starts a new conversation with a hand-over.
- **Cheap model first.** Spawn the cheapest model that can do the job. The lead is told to move up one model only after two failed verifies.
- **A token budget per task.** Over it, the worker and its lead are told once. Nothing is stopped.

```bash
teamctl policy lead-rotation auto
teamctl policy reader-model haiku
teamctl policy task-context fresh
teamctl task dev "Fix tags" --budget-tokens 200000 --done-when "tags save" --check "make test"
```

`teamctl policy preset delivery` turns on the first three together with the rest of the [delivery loop](/wiki/delivery-loop/).

## What an agent starts with

Everything in an agent's first request is sent again with every later request, and it decides how much room a compaction leaves. Measured on Claude Code 2.1.325 (2026-11-16, ADR-0037), with print-mode probes on the settings Wolfmux generates:

| First request | Worker | Lead |
|---|---|---|
| v1.24.0 (`worker-context trim`, lead untouched) | 74,171 tokens | 90,006 |
| v1.25.0 `trim`, and `lead-context trim` | 51,884 | 67,793 |
| the same with a second-language rules folder left out | 44,099 | 60,008 |

In real team runs a pane offers more tools, so the figures are larger: 81,024 to 54,289 for a worker and 115,652 to 70,017 for a lead.

### worker-context: full, trim, lean

```bash
teamctl policy worker-context full|trim|lean    # default trim
```

- `full`: everything in your `~/.claude`, as you have it.
- `trim` (the default): your rules and settings stay. Off for the worker: every plugin, the tools an agent in a pane cannot use, the claude.ai connectors of your account, and the files of `context-exclude`.
- `lean`: `trim`, and nothing from `~/.claude` is read at all. Only the project's own `CLAUDE.md` and `.claude/` and the per-agent hooks and guard remain.

`teamctl policy lead-context full|trim` (default `full`) gives the lead the same reductions, except that it keeps its way to ask you questions and your plugins. If you use a claude.ai connector such as Gmail or Slack from the lead's conversation, stay on `full`.

`teamctl policy context-exclude '<glob>'` names instruction files that a trimmed agent does not load. Nothing of yours is left out unless you name it. `teamctl doctor` finds a rules folder that repeats another one in a second language and prints the line to use, with an estimate of what it saves. A change applies to agents started or restarted from then on.

## Long output stays out of the context

Policy `output-offload` is on by default. A long Bash output goes to a log, and the agent sees the first and last lines, the failure lines between them, and the path. This applies to lead and workers alike. It exists because Bash output was 33% of what a worker added to its context and 40% of what the lead added, and a tool result stays in the conversation until a compaction ([ADR-0036](/docs/adr/0036-long-output-stays-out-of-the-context/)).

```bash
teamctl policy output-offload on|off
teamctl run -- npm test    # for Codex agents: a long output to a log; head, tail, failure lines, path
```

An output over 4000 characters (`WOLFMUX_OFFLOAD_MIN`) is shortened. `WOLFMUX_OFFLOAD=off` turns the feature off.

## Context warnings and rotation

Every tenth tool call, a hook checks how full the conversation is.

1. At `WOLFMUX_CONTEXT_WARN` percent (default 60), the agent is told once to commit and write a checkpoint.
2. At `WOLFMUX_CONTEXT_ROTATE` percent (default 80), it is told once to start nothing new, and the lead is messaged too.
3. At its next turn end it is rotated: a fresh conversation in the same worktree and branch that starts from a hand-over Wolfmux writes itself.

Policy `worker-rotation` is `off`, `ask` or `auto` (default `auto`). With `ask`, the lead gets the command by message. You can rotate by hand:

```bash
teamctl rotate backend           # --now: do not wait for its turn end
teamctl checkpoint "API done; next: wire the UI; watch out for the stale cache key"
```

`teamctl restart <role>` also starts a fresh conversation from the checkpoint, the inbox and the team memory. `CONTEXT` in `teamctl status` is used over limit against the worker's own compaction point, `WOLFMUX_WORKER_COMPACT_WINDOW`.

## See what it costs

```bash
teamctl metrics [--since <YYYY-MM-DD>] [--team <name>]
```

For tokens, `metrics` shows:

- Tokens per closed task, as an estimate of what the assignee used while the task was in progress.
- Token use for all work, by ISO week, by lead or worker, and by model, plus tokens per call.
- How many lead rotations happened (Claude only).

The numbers are estimates read from Claude Code transcripts. Codex agents are left out and named. It needs the native store, and counting starts at the upgrade to 1.28.0.

## Related pages

- [The delivery loop](/wiki/delivery-loop/)
- [Mail, tasks and memory](/wiki/mail-tasks-and-memory/)
- [Models and providers](/wiki/models-and-providers/)
- [Commands](/wiki/commands/)
- [Usage reference](/docs/usage/)
- [ADR-0037: what a trimmed agent starts with](/docs/adr/0037-what-a-trimmed-agent-starts-with/)
- [ADR-0039: rotation](/docs/adr/0039-rotation/)
- [ADR-0040: a lead that stays small](/docs/adr/0040-a-lead-that-stays-small/)

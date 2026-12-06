# ADR-0047: Work that belongs to a role: jobs, wait, per-role context

**Date**: 2026-12-06
**Status**: proposed (design only; tests/jobs.sh holds the failing checks)
**Deciders**: lead (t82), from GitHub issues #66, #62, #64

Line numbers are for tag v1.29.3. `LIB` is `config/wolfmux/lib`.

## Context

Three reports share one cause: something a ROLE needs lives in one conversation, or in a
team-wide setting, and is lost or too wide.

### What a Claude Code session keeps (Claude Code 2.1.337, checked 2026-12-06)

From https://code.claude.com/docs/en/scheduled-tasks.md:

- "When you resume with `--resume` or `--continue`, Claude Code restores tasks scheduled with
  `CronCreate`, except expired recurring tasks and one-shot tasks whose time has passed."
- "When you resume with `claude --resume` or `claude --continue`, Claude Code doesn't restart the
  background Bash commands and monitors that were running when the session ended."
- "Tasks only fire while Claude Code is running and idle."
- "Recurring tasks automatically expire 30 days after creation." The binary has
  `recurringMaxAgeMs:2592000000` and "Recurring tasks auto-expire after ${fxt} days".

From https://code.claude.com/docs/en/interactive-mode.md: "Background tasks are automatically
cleaned up when Claude Code exits." From context-window.md: background commands "Keep running"
across a compaction.

The binary also knows a project file `.claude/scheduled_tasks.json` for "durable" crons
(CronDelete: "Removes it from .claude/scheduled_tasks.json (durable jobs) or the in-memory session
store (session-only jobs)"). The docs tie it to a feature flag. It is not a contract we can build on.

So, in wolfmux terms:

| | session cron | background shell | Monitor |
|---|---|---|---|
| `restart --continue`, `model --now` (both `--resume <id>`) | kept | lost | lost |
| fresh `restart`, rotation (new `--session-id`) | lost | lost | lost |
| `restore` after a reboot (lead `--resume`) | kept, if under 30 days | lost | lost |

This matches issue #66 exactly: after `--continue` the crons came back and the shell watcher did not;
after a rotation everything was gone.

Codex CLI 0.174.0: `codex resume` continues a conversation ("Continue an interactive session by ID or
resume the most recent chat", learn.chatgpt.com developer-commands); `/stop` "stops all background
terminals for the current session". The CLI has no scheduled jobs; "automations" are a desktop app
feature ("Keep the computer on and the app running"). Nothing of a Codex session's background work
survives a restart.

### What wolfmux does today

- `cmd_restart` LIB/agents.sh:1513. A fresh restart writes a new session id (agents.sh:1605); the
  old process is killed by `respawn-pane -k` (agents.sh:1617, LIB/tmuxctl.sh:137). The only notice
  is `restart_wake` (agents.sh:1456-1462), for an in-progress task. Nothing reads what the old
  conversation had running.
- Rotation: `rotate_at_stop` LIB/rotate.sh:308 (80 %, rotate.sh:329) → `rotate_run` rotate.sh:554 →
  `_rotate_switch` rotate.sh:539-551: hand-over written (rotate_handover_write rotate.sh:95), then
  `cmd_restart` without `--resume` (rotate.sh:550). The new conversation is told by
  `rotate_session_handover` rotate.sh:117-128. No jobs in it.
- Swap: `cmd_model --now` ends in `cmd_restart "$role" --resume "$session_id"` (agents.sh:1735).
- Restore: `cmd_restore` LIB/restore.sh:557 restarts LEADS only (restore.sh:691).
- All of them launch through `cmd_run_agent` agents.sh:1209.
- Timers without an agent: none of its own. `clock_tick` LIB/clock.sh:347 runs from the lead's
  wake waiter (LIB/inbox.sh:1227-1231, every `WOLFMUX_WAKE_POLL`=15 s, stall look 60 s) and from
  the lead's 10th tool call (`_recall_stall_look` LIB/recall.sh:117-127).
- Mail: `teamctl mail --peek` exists already (LIB/mail.sh:729-782): it never marks read. It is
  missing from the protocol's command list, so agents do not know it. `teamctl inbox` marks the
  notices seen unless `--keep` (LIB/inbox.sh:1398-1399): the worker in #62 that polled `inbox`
  every 15 s was eating its own notices. There is no `teamctl wait`. The guard refuses agents the
  store file (LIB/guard.sh:1418, 1555, 1601), correctly.
- Context: `worker-context` is one value per team (LIB/policy.sh:133, stored by meta at 304).
  `trim` writes `ENABLE_CLAUDEAI_MCP_SERVERS=false`, the seven denied tools and plugins off into the
  worker's `--settings` file (policy.sh:884-908, 1055-1066; agents.sh:1263). `full` writes nothing
  (policy.sh:1056-1058): the worker gets the human's claude.ai connectors (Slack, Gmail, Drive,
  Jira ...), plugins and rules. Setting it needs only `require_manager` (policy.sh:1215), so any
  lead can hand the human's connectors to every worker of its team from its own pane. `cmd_spawn`
  (agents.sh:658) has no `--context`. Codex workers get no reduction at all (agents.sh:1262).
  `cto.sh:136` spawns the CTO's comms with the team default (trim).

## Decision

### 1. Role-owned jobs (#66): a wolfmux timer that files one message

`teamctl job add <role> --every <interval> --name <n> (--prompt <text> | --prompt-file <f>)`,
`teamctl job list [<role>] [--json]`, `teamctl job remove <role> <name>`.

- Stored per team in `$STATE_DIR/jobs.json` (next to `agents/`), written atomically with jq.
  The prompt is copied in at add time; a file is never followed later. Keyed by role, never by
  session id, so restart, rotation, swap and restore do not touch it. `teamctl remove <role>`
  deletes the role's jobs and says how many.
- Who may add: the human; the lead, for any role of its team; a worker only for its own role, and
  the lead is told (like a spawn with worker-spawn on). Exit 77 otherwise. At most 20 per role.
  Interval: 1m to 7d (`5m`, `2h`, `1d`); anything else exit 64.
- What runs it: `job_tick`, called from `clock_tick` (LIB/clock.sh:347), and from every agent's
  Stop hook so a team whose lead has `lead-wake off` still ticks. A due job files ONE message from
  `wolfmux` to the role, subject `job <name>`, body the prompt, through the normal send path. While
  the last message of that job is still unread, no new one is filed (no pile-up while a role is
  busy or stopped); `job list` shows "skipped N".
- Waking: the message goes through the same notice paths as any mail, so it never types into a pane a
  human is using (`tm_pane_human_busy` LIB/tmuxctl.sh:484), and a lead's waiter holds it while a
  human is attached and typing (ADR-0043 step 3). A job is "about every N while the team runs", not
  a precise cron; status says so.
- Cost: zero tokens while idle (a stat of a file in a hook that already runs). One fire costs one
  agent turn on its cached context.
- `teamctl status` shows `jobs: sweep every 10m, next 14:20` under the role row (LIB/views.sh:310-321),
  and `jobs` in the JSON row.

### 1b. What was dropped is reported

Before `tm_respawn` (agents.sh:1617) and in `_rotate_switch` (rotate.sh:539), while the OLD session
id is still in the registry, `jobs_dropped <role>` reads the old transcript under
`WOLFMUX_CLAUDE_PROJECTS` and counts `CronCreate` without a matching `CronDelete`, `Bash` with
`run_in_background`, and `Monitor`. A resume (`--continue`, swap, restore) counts only shells and
monitors, because crons come back. The count goes to the caller's output ("dropped: 1 cron, 1
background shell, 1 monitor"), into the hand-over (rotate.sh:95), and as one message to the role
that names each cron prompt and command, with the hint to make it a `teamctl job`. Codex: no
transcript format for this yet; say "not checked" instead of a count.

### 2. `teamctl wait` (#62), read-only, on top of ADR-0043

`teamctl wait [<message-id>|<task-id>] [--from <addr>]... [--count <n>] [--timeout <dur>]`, and
`teamctl mail --wait` as its alias.

- Snapshot the ids of the caller's unread mail at start (`store_inbox_json`, LIB/store.sh:805/1591).
  Then every 2 s stat the role's spool `run/<role>/mail/new/` (filed by the send path), and every 15 s
  read the store anyway. An id not in the snapshot that matches the filter ends the wait.
- `<message-id>`: a message whose thread or `--re` is that id. `<task-id>`: the task changes status.
  `--from`: the sender as `mail_address` stored it (ADR-0043 step 4 decides recipients at send time;
  wait reads what was stored).
- Prints each new item once with `_mail_render_bead` (mail.sh:255), exits 0. Timeout: exit 124,
  prints nothing. Default 10m, cap 60m (exit 64 above, the message names the cap).
- Never calls `_mail_inbox_mark_read` (mail.sh:788) or `inbox_mark_seen`. Agents never touch the
  store file; the guard stays as it is.
- Agents run it with `run_in_background`: zero tokens while it blocks, one notification at exit.
- The protocol command list gains `mail --peek` and `wait`; it says `inbox` consumes notices.

### 3. Context per role (#64)

- A `context` field in the role's registry record (LIB/registry.sh:22), set by
  `teamctl spawn <role> <model> --context full|trim|lean` and
  `teamctl policy worker-context <value> --role <role>`; `default` clears it. The team policy is
  the fallback. `agent_context_settings` (policy.sh:1068-1071) takes the role. `status` shows it.
- `full`, for a team or a role, needs the human's terminal (`require_operator`), because it hands
  over the human's connectors. `trim` and `lean` stay with the lead. `cto start` (cto.sh:136) asks
  the human once anyway; it spawns `comms` with `--context full` and says so.
- Warning: wolfmux cannot list a worker's connectors before its first request (policy.sh:854-856).
  So `cmd_task` (LIB/tasks.sh:125) matches the title and body against a word list
  (`WOLFMUX_CONNECTOR_WORDS`, default: slack gmail google drive calendar jira confluence notion
  linear figma datadog atlassian, plus `mcp__`). If the assignee's effective context is not
  `full`: a warning on the sender's terminal, a note on the task, and one line in the task as
  the worker sees it (`_mail_render_bead`, mail.sh:255): "this task names Slack; you have no
  connectors; say so with teamctl blocked". A Codex assignee gets the same line.

## Alternatives Considered

### Jobs A: re-create Claude crons from a role list (kickoff tells the agent to run CronCreate)
- **Pros**: no wolfmux timer; the prompt fires inside the session like today.
- **Cons**: costs a turn after every start; Claude only (Codex has no crons); the cron fires into the
  pane whether a human uses it or not; 30-day expiry; nothing checks that the agent obeyed.
- **Why not**: it is the hand-written JSON file of #66 with extra steps.

### Jobs B (chosen): wolfmux timer files one message

### Jobs C: wolfmux runs a shell command per job and messages only on change (watchers)
- **Pros**: zero agent tokens until something changes; covers "watch the deploy".
- **Cons**: wolfmux then runs arbitrary commands unattended, outside any agent's guard.
- **Why not now**: open question below; the message form covers the reported cases.

### Jobs D: launchd / cron entry per job
- **Why not**: installs global state outside the project; survives a destroyed team.

### Wait A: agents poll `mail --peek` in a loop
- **Why not**: every poll is a tool call; this is what #62 reports.

### Wait B (chosen): one blocking, read-only `teamctl wait`, run in the background

### Context A: per-team only, as today
- **Why not**: the whole team gets the human's connectors for one role's need (#64).

### Context B (chosen): per-role field, `full` only from the human

## Consequences

### Positive
- Jobs outlive conversations, models and CLIs; status lists them.
- A restart or rotation says what it dropped.
- Waiting costs no tool calls and consumes no mail.
- The human's connectors go to one named role, by the human.

### Negative
- Job timing is coarse (ticks come from hooks and the lead's waiter).
- A lead can no longer set `worker-context full` from its pane: a change for teams that rely on it.
- The connector warning is a word match: it will miss some and flag some.

### Risks
| Risk | Mitigation |
|---|---|
| A job fires into a busy role over and over | one unread message per job at most |
| `wait` and the Stop hook show the same message twice | wait prints; the hook still delivers (open question) |
| Transcript format changes | `jobs_dropped` says "not checked" when it finds no tool_use lines |

## Open questions for the lead

1. Should `wait` mark the inbox line delivered (not read) so the Stop hook does not show the same
   message again? That is a write; #62 asks for read-only.
2. Jobs C (shell watchers run by wolfmux): wanted, and under which authority?
3. Is "lead may not set full" acceptable for running teams, or keep it for the lead with a typed word?
4. Does ADR-0043's `mail-front` redirect job messages too, or only human-sent messages?

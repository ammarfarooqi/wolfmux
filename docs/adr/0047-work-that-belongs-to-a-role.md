# ADR-0047: Work that belongs to a role: jobs, wait, per-role context

**Date**: 2026-12-06
**Status**: #106 (`wait`, `mail --peek`, the mail read gate) built in t83. #110 and #108 revised
after the design review of t83, still design only (tests/jobs.sh holds the failing checks).
**Deciders**: lead (t82, t83), from GitHub issues #110, #106, #108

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

| | session cron (`CronCreate`, fixed `/loop`) | self-paced `/loop` (`ScheduleWakeup`) | background shell | Monitor |
|---|---|---|---|---|
| `restart --continue`, `model --now` (both `--resume <id>`) | kept | lost | lost | lost |
| fresh `restart`, rotation (new `--session-id`) | lost | lost | lost | lost |
| `restore` after a reboot (lead `--resume`) | kept, if under 30 days | lost | lost | lost |

The self-paced column (t83 review, checked in scheduled-tasks.md "Limitations", 2026-12-06): "After
you resume, rerun your earlier `/loop` command to restart a self-paced loop or another loop you
lost." The 30 days hold from Claude Code v2.1.330; crons made before that keep 7 days. A restored
recurring cron does not fire for the runs it missed.

This matches issue #110 exactly: after `--continue` the crons came back and the shell watcher did not;
after a rotation everything was gone.

Codex CLI 0.174.0: `codex resume` continues a conversation ("Continue an interactive session by ID or
resume the most recent chat", learn.chatgpt.com developer-commands); `/stop` "stops all background
terminals for the current session". UNPROVEN (t83 review): that the CLI has no scheduler of its own
and that nothing of a Codex session's background work survives a restart. Both are read from the
docs' silence, not measured. The design below does not depend on them: a job is filed by wolfmux,
so it reaches a Codex role whether or not Codex keeps anything.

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
  notices seen unless `--keep` (LIB/inbox.sh:1398-1399): the worker in #106 that polled `inbox`
  every 15 s was eating its own notices. There is no `teamctl wait`. The guard refuses agents the
  store file (LIB/guard.sh:1418, 1555, 1601), correctly.
- Mail read gap (found in the t83 review, v1.29.3): `cmd_mail` (mail.sh:740-765) had no permission
  check. Any agent could run `teamctl mail <role>` or `mail <team>.<role>` and read, and mark read,
  another role's or team's mail. The caller was taken from `BEADS_ACTOR`, which anyone can set. The
  siblings had the same hole: `show` of a message, and `inbox <role>` / `inbox --all`, which also
  marked another role's notices seen. `tasks` is not a sibling: tasks stay visible to the team.
- Context: `worker-context` is one value per team (LIB/policy.sh:133, stored by meta at 304).
  `trim` writes `ENABLE_CLAUDEAI_MCP_SERVERS=false`, the seven denied tools and plugins off into the
  worker's `--settings` file (policy.sh:884-908, 1055-1066; agents.sh:1263). `full` writes nothing
  (policy.sh:1056-1058): the worker gets the human's claude.ai connectors (Slack, Gmail, Drive,
  Jira ...), plugins and rules. Setting it needs only `require_manager` (policy.sh:1215), so any
  lead can hand the human's connectors to every worker of its team from its own pane. `cmd_spawn`
  (agents.sh:658) has no `--context`. Codex workers get no reduction at all (agents.sh:1262).
  `cto.sh:136` spawns the CTO's comms with the team default (trim).

## Decision

### 1. Role-owned jobs (#110): a wolfmux timer that files one message

`teamctl job add <role> --every <interval> --name <n> (--prompt <text> | --prompt-file <f>)`,
`teamctl job list [<role>] [--json]`, `teamctl job remove <role> <name>`.

Revised after the t83 review: the commands and "a timer files one message" stay; the tick, the
storage and the message's author change.

**Storage: the native store, one claim per fire.** Jobs are rows in the native store, beside the
clocks (a `jobs` table: team, role, name, interval, prompt, author, created, last_fire, fires,
skipped). Not a `jobs.json`: twenty Stop hooks reading one file fire a job twice, and two
`job add` at once lose one write. A fire is claimed the way a clock stage is
(`store_clock_dispatch`, LIB/clock.sh:8-10, store.sh:1374): ONE transaction checks that the job is
due and its last message is not still unread, moves `last_fire`, and writes the message. Two
tickers at the same second send one message. Native store only, as clocks are: on Beads a hook never
marks mail read (mail.sh:335-336), so "the last one is still unread" would hold forever and the job
would fire once and never again. On a Beads project `job add` exits 69 and says so.

- The prompt is copied in at add time; a file is never followed later. Keyed by role, never by
  session id, so restart, rotation, swap and restore do not touch it. `teamctl remove <role>`
  deletes the role's jobs and says how many.
- Interval: 1m to 7d (`5m`, `2h`, `1d`); anything else exit 64. At most 20 per role.

**Who.** The human may add for any role. A lead may add for a role of its own team; a worker only
for its own role, and the lead is told (like a spawn with worker-spawn on). A job for `human` is
refused (77): a timer must not page the human. A job for another team is refused (77) unless that
team granted it (the same grant as cross-team sends; none exists today, so: refused). Remove: the
job's author, the lead of the role's team, or the human. Everyone else 77.

**The message carries its author.** Sender: the author's identity, subject
`job <name> (added by <author>)`, body the prompt. Never `wolfmux`: system mail reads as authority,
and a worker could use a job to put words in the tool's mouth. The recipient is fixed at `job add`
(team and role, stored) and is never redirected by ADR-0043's `mail-front`: a job is addressed to a
role on purpose. Delivery is the normal path otherwise, so it never types into a pane a human is
using (`tm_pane_human_busy` LIB/tmuxctl.sh:484), and a lead's waiter holds it while a human is
attached and typing (ADR-0043 step 3).

**No pile-up, no catch-up.** While the last message of a job is still unread, it is not filed again;
`job list` shows "skipped N". Missed runs (a reboot, a stopped team, a stopped role): the first tick
after them fires ONCE, then the next run counts from now. Never one message per missed interval.
A job "is about every N while the team runs", not a precise cron; status says so.

**The tick (decision: a per-team ticker).** Today nothing ticks when everyone is idle:
`clock_tick` runs only from the lead's wake waiter (LIB/inbox.sh:1188-1191, 1227-1231) and from tool
calls (`_recall_stall_look` LIB/recall.sh:117-127). With `lead-wake off`, or a Codex lead (no
waiter), and all agents idle, a 10m job never fires. Two options were weighed:

1. Refuse `job add` and show "jobs do not fire" whenever nothing ticks. Honest, but the case it
   refuses (an idle team) is exactly the case a job is for: "check CI every 30m while I sleep".
2. **Chosen: a per-team ticker.** One small process per team that has at least one job. It is
   started by `job add`, by `teamctl start` and `restore` when the team has jobs, and re-started by
   any `clock_tick` or Stop hook that finds it gone (a `kill -0` on its pid file, no fork). It
   sleeps with `read -t 60` on a private pipe (a builtin, as `teamctl wait` does; no fork per minute),
   then runs `job_tick`, which costs one store read when a job could be due and nothing otherwise
   (the next due time is kept in memory and re-read only after a `job add` or `remove` bumps a stamp
   file). It ends itself when the team's tmux session is gone, so it dies with the session, and
   `restore` brings it back with the session. It is a detached process with a pid file under
   `$STATE_DIR/run/`, not a tmux pane: pane lists (`list-panes -a`, `@ai_role`) stay as they are and
   nothing new shows in the human's tabs. `teamctl status` shows `jobs: 2, ticker running` or, in
   red, `jobs: 2, ticker NOT running: they do not fire`. One process per team with jobs, none
   otherwise. `clock_tick` keeps its other callers; the ticker also runs `clock_tick`, so a team with
   jobs gets its clocks on time too.

**The real cost, said plainly.** A job costs nothing while it waits. Each fire is a full agent turn.
Claude's prompt cache lasts 5 minutes by default, so a job every 10 minutes finds the cache cold
every time: each fire re-reads the role's whole context, 144 times a day. `job add` with an interval
under 30m prints that warning with the numbers ("every 10m = 144 full-context turns a day") and adds
the job anyway; the lead decides.

- `teamctl status` shows `jobs: sweep every 10m, next 14:20, by lead` under the role row
  (LIB/views.sh:310-321), and `jobs` in the JSON row.
- Tests only: `teamctl _job-tick --now-plus <seconds>` moves the tick's clock; it is accepted only
  inside a check run (`operator_in_check_run`, LIB/operator.sh, the marker task checks already
  carry: `WOLFMUX_IN_CHECK`), refused (64) otherwise, so an agent cannot fire its jobs early.

**Out of scope, said plainly.** Deploy watchers and shell watchers ("tell me when the deploy is
green") are not jobs: wolfmux does not run a command per job (Jobs C below). A job only files a
message; the agent that reads it does the looking.

### 1b. What was dropped is reported

Once, inside `cmd_restart`, and only after the respawn worked. Rotation goes through `cmd_restart`
(rotate.sh:550), so it is covered there too, without a second call in `_rotate_switch`. The OLD
session id is read before it is replaced: `cmd_restart` already holds it in `$was_session`
(agents.sh:1599); the registry has the new id by agents.sh:1605, before `tm_respawn` (agents.sh:1617),
so the registry must not be read for it. `jobs_dropped <role> <was_session>` reads that transcript
under `WOLFMUX_CLAUDE_PROJECTS` and counts only what was STILL RUNNING when the session ended:

- a `CronCreate` with no later `CronDelete`, not a one-shot whose time has passed, not a recurring
  one past its expiry (30 days; 7 before Claude Code v2.1.330);
- a `ScheduleWakeup` (self-paced `/loop`) whose loop was not ended;
- a `Bash` with `run_in_background` and a `Monitor` that have no completion notice
  (`task-notification` with `completed`, `failed` or `stopped`) in the transcript. A finished shell
  is not counted.

A resume (`--continue`, swap, restore) does not count crons, because they come back; it counts
self-paced loops, shells and monitors. The count goes to the caller's output ("dropped: 1 cron,
1 self-paced loop, 1 background shell"), into the hand-over (rotate.sh:95), and as one message to
the role that names each cron prompt and command, with the hint to make it a `teamctl job`. A
respawn that failed (`restart_undone`) reports nothing: the old session may still be there. Codex:
no transcript format for this yet; say "not checked" instead of a count.

Tests (tests/jobs.sh, to rewrite to this design): tick twice in the same second, expect one message;
a transcript fixture with a finished shell, a deleted cron, a fired one-shot and a 31-day-old cron,
expect "dropped: nothing"; one with a live cron and a live loop, expect both; a fire for a lead with
a human attached (held, not typed), for a stopped role (filed, skipped after), after a reboot (one
fire, then counted from now); the message shows the author; a job for `human` and for another team
refused; remove by a worker who is not the author refused; a Beads project refused.

### 2. `teamctl wait` (#106), read-only, on top of ADR-0043

BUILT in t83 (LIB/mailwait.sh, tests/mailgate.sh). As built, after the review:

`teamctl wait [--from <addr>]... [--count <n>] [--timeout <dur>]`, and `teamctl mail --wait` as its
alias. The `<message-id>|<task-id>` argument of the first draft is dropped: not asked for, not built.

- **The read gate comes first** (the gap above). The caller is the PROVEN one
  (`caller_require_proven`: the pane it runs in), never `BEADS_ACTOR`. An agent reads only its own
  mail. A lead may name a role of its own team and LOOKS: read-only, nothing marked read or seen (the
  protocol has the lead review its workers; it never needed to consume their mail). Only the human
  reads anyone's. Everything else exits 77.
- **Who is the human, as a reader** (review round 1, #2): `operator_is_human_reader`
  (lib/operator.sh). A caller with no agent role is the human when it has a terminal of its own, no
  agent CLI (claude, codex) is among its parents, and it does not run in, or on the terminal of, a
  pane that a Wolfmux record names as an agent's. Any terminal app passes (VS Code, Warp, kitty), and
  so does a shell inside tmux: a plain pane with no role, and the `prefix N` popup. A Claude Code
  chat outside any team does not (an agent CLI is above it): `/team-inbox` there fails with exit 77
  and says why and what to run. Acting AS the human (send, grant, approve) still asks the stricter
  `operator_is_human` (a login anchor: Terminal, iTerm2, Ghostty, Alacritty).
- `show` of a message (review #1, the blocker): only the sender or addressee of THAT message, the
  lead of a team one of them is in, or the human. Being a party never comes from the rest of the
  thread: a reply someone attached, or sent you, makes you no party to the message it answers, and
  the printed thread keeps only the messages the caller passes the same rule for. "A team one of
  them is in" reads a plain name as the default team's, except two names that are in no team of
  this project (review round 2 #1): the bare `cto` the CTO lead writes as in a managed store, and
  any name with `:` (a party in another project). Before, the default lead passed for CTO mail to
  another team's roles and to the human. `mail <identity>` has the same exception (final pass #1):
  no lead may look at mail addressed to `cto` or to a name with `:`.
  `send --re <message-id>` is refused (77) before anything is written unless the caller passes that
  rule; a `<project>:<id>` or `cto:<id>` reply is checked the same way in the other store
  (`_cto_re_party`). `claim` refuses a message id (on Beads it printed the body). `inbox <role>`,
  `inbox --all` and `_human-inbox` (what `prefix N` opens; it had no check at all): the same rule,
  and another role's notices are never marked seen. `tasks` and `show` of a task stay open to the
  team. Fenced in tests/mailgate.sh (66 checks) and tests/cto-address.sh (one).
- `_popup` (review round 2 #2): the internal command the `prefix N` and `prefix O` bindings run to
  open a popup. The popup's command runs below the tmux server on a terminal of its own, so it
  passes the reader rule whoever asked for it: an agent with `$TMUX` set could open
  `_popup <socket> "" "" 70% mail human` (or `inbox lead`) and mark the human's mail read or use up
  the lead's notices, without seeing them itself. `_popup` therefore refuses (77, before tmux is
  asked) a caller with an agent role (`TEAM_ROLE` or `BEADS_ACTOR`; tmx_boot keeps both out of the
  tmux server, so a binding's run-shell has neither), in an agent's pane, or under an agent CLI
  (`operator_is_agent_caller`). This gate is cooperative too: a process that double-forks away
  from its agent CLI with the role variables unset passes it, and an agent can run
  `tmux display-popup` or `run-shell` itself and never call `_popup`. Not covered, filed apart: `_op_agent_panes` reads `WOLFMUX_DATA`
  and the socket names from the caller's environment, and `_human-inbox-hook` takes piped JSON
  from anyone.
- **What the gate is for, and what it is not.** It is cooperative. It stops accidental reads and
  reads by a mistaken identity: an agent that runs `teamctl mail lead`, a forged `BEADS_ACTOR`, a
  background chat that inherited another role's environment, a reply id guessed by counting up.
  It does not stop an agent set on reading. Agents run as the human's macOS user, so one that copies
  the tree and changes lib/operator.sh, or opens store.db by a path built at run time (the guard,
  guard.sh:231 and :1555, blocks only a literal path), reads everything. So does a process that
  double-forks to leave its agent CLI behind and then takes a terminal with `script`: the reader rule
  then sees a terminal and no agent above it. Mail is private by convention and by the tool's own
  paths, not by the operating system. Secrets do not belong in team mail.
- Snapshot of the caller's open items at start (store and spool): they are not new. Then once a
  second, builtins only: a glob of the spool (`run/<role>/mail/new`, `seen`), a `-nt` test of the
  role's notice file (`$STATE_DIR/inbox/<role>`), which every agent gets, Codex included (Codex has
  no spool, mail.sh:94); a store read only when that file changed (then twice more), plus a safety
  read every 300 s. Sleep is `read -t 1` on a private pipe. No fork per poll.
- `--from`: the sender as stored (ADR-0043 step 4 decides recipients at send time; wait reads what
  was stored). A bare role is of the caller's team.
- Prints HEADERS only, one line per item: `<id>  from <sender>: <subject>`. Never the body, never
  `_mail_render_bead`. Exit 0 new mail, 124 timeout (prints nothing; with `--count n`, fewer than n by the timeout is 124 too, after the headers of those that came), 64 usage (a timeout above 60m,
  a bad duration, an unknown option; the human, who has no agent mail to wait for), 69 the store
  could not be read. Default 10m, cap 60m.
- Never marks read, never moves a spool file, files no notice: the body still arrives ONCE, through
  the normal hook (mail.sh:347, 579). Agents never touch the store file; the guard stays as it is.
- `mail --peek` marks nothing read and files no notice (it existed; now fenced and in the protocol).
- **Measured** (t83, 20 waiters, 110 s, this Mac): the waiting loops used 0.9 % of one core for all
  20 together (0.045 % each). One store read costs about 0.3 s CPU, so the first build's 60 s rescan
  would have added about 10 % of a core for 20 waiters; with reads on activity and every 300 s it is
  about 2 % at most, and nothing while no mail comes.
- **UNPROVEN, not claimed in the docs:** "a background wait costs zero tokens and its exit wakes an
  idle agent". What is known: no model turn runs while it blocks. Claude Code's own Bash tool
  description says a `run_in_background` command "re-invokes you when it exits"; the published docs
  (interactive-mode, tools-reference) say only that a notification is emitted, not that an idle
  session starts a turn for it. Codex: nothing found. The wake turn itself is a full turn on a cache
  that may be cold (5 minutes). Measuring it end to end needs a real metered session: a decision for
  the human, asked through the lead. Until then the docs say only what `wait` does.
- The protocol command list gains `mail --peek` and `wait`; it says `mail` marks read and `inbox`
  marks notices seen.

### 3. Context per role (#108)

- A `context` field in the role's registry record (LIB/registry.sh:22), set by
  `teamctl spawn <role> <model> --context full|trim|lean` and
  `teamctl policy worker-context <value> --role <role>`; `default` clears it. The team policy is
  the fallback. `agent_context_settings` (policy.sh:1068-1071) takes the role. `status` shows it.
Revised after the t83 review. Step a (who may set `full`) waits for the owner's answer; the rest is
designed here and built after it.

- Who may set `full` (OPEN, for the owner): proposed: the human's terminal only
  (`require_operator`), because it hands over the human's claude.ai connectors. `trim` and `lean`
  stay with the lead.
- **What `trim` really turns off, said exactly.** Not "all connectors". `trim` turns off the
  claude.ai connectors (`ENABLE_CLAUDEAI_MCP_SERVERS=false`, policy.sh:888-889) and the plugins
  (`worker_context_plugins_off`), and denies seven tools. MCP servers in the user's own config
  (`~/.claude.json`, project `.mcp.json`) stay ON in a trimmed worker. So no message may say "you
  have no connectors"; it says which kind is off: "claude.ai connectors (Slack, Gmail, Drive ...)
  and plugins are off for you".
- **A declared need replaces the word list.** `teamctl task <role> ... --needs slack,gmail` stores
  the need on the task. tests/jobs.sh:159 encodes the old guess (a word match on the title and body);
  that check is rewritten. At `task` time, if the assignee's effective context does not have it
  (a claude.ai connector named while the role is `trim` or `lean`; anything for a Codex role):
  refused (exit 65, nothing stored) unless `--needs-anyway`, which stores the task, notes the gap on
  it, and shows the worker one line: "this task needs slack; claude.ai connectors are off for you;
  say so with teamctl blocked". A need wolfmux cannot judge (an MCP server name it does not know) is
  stored and passed on without a verdict. A task without `--needs` gets no check: no guessing.
- **Codex workers get no reduction at all** (agents.sh:1262 writes settings only for Claude): `status`
  shows `context: codex: not reduced` for them, and the `full` gate covers Codex spawns too: spawning
  a Codex worker is treated as `full` (it sees whatever the human's Codex config gives it), so it
  needs whoever may set `full`.
- **Set and running value.** `status` shows both: `context: trim (running: full until restart)` when
  the record changed after the agent started (the running value is stamped into the registry at
  launch by `cmd_run_agent`). The per-role `context` field lives in the role's registry record
  (LIB/registry.sh:22), so it survives `restart`, rotation (through `cmd_restart`) and
  `spawn --from-worktree` (which keeps the record); `remove` drops it.
- **The CTO's comms role.** `cto start` re-spawns `comms` (cto.sh:136) with the team default (trim)
  today. Under this design it asks the human once for `full` for `comms`, stores it on the role, and
  every later re-spawn keeps the stored value without asking again.
- **Teams that run `full` today**, set by a lead: they keep it. `status` and `teamctl teams` flag
  them for the human ("worker-context full set by lead on <date>, not by you") until the human sets
  it again or changes it. Nothing is turned off under a running team.
- **What the gate is, said plainly.** It stops accidents (a lead setting `full` for a whole team
  because one task needed Slack), not a determined lead: a lead runs as the human's macOS user and
  can edit its own registry records. The record of who set it, and the status flag, are what make a
  determined change visible.
- Tests (tests/jobs.sh, to rewrite): a refused `full` leaves the stored value unchanged (read it back);
  a role's value survives `restart`, rotation and `spawn --from-worktree`; a Codex worker shows
  "not reduced" and its spawn needs the `full` gate; `--needs slack` to a trimmed role is refused
  with nothing stored, and stored with `--needs-anyway`.

## Alternatives Considered

### Jobs A: re-create Claude crons from a role list (kickoff tells the agent to run CronCreate)
- **Pros**: no wolfmux timer; the prompt fires inside the session like today.
- **Cons**: costs a turn after every start; Claude only (Codex has no crons); the cron fires into the
  pane whether a human uses it or not; 30-day expiry; nothing checks that the agent obeyed.
- **Why not**: it is the hand-written JSON file of #110 with extra steps.

### Jobs B (chosen): wolfmux timer files one message

### Jobs B1: jobs in a `jobs.json` per team, ticked from hooks (the first draft)
- **Why not**: twenty Stop hooks reading one file fire a job twice; two `job add` at once lose one
  write; with lead-wake off or a Codex lead and every agent idle, nothing ticks at all (t83 review).

### Jobs B2: refuse `job add` when nothing ticks
- **Why not**: it refuses the very case a job is for (an idle team overnight). Kept as the fallback
  shown in status when the ticker cannot run.

### Jobs C: wolfmux runs a shell command per job and messages only on change (watchers)
- **Pros**: zero agent tokens until something changes; covers "watch the deploy".
- **Cons**: wolfmux then runs arbitrary commands unattended, outside any agent's guard.
- **Why not**: out of scope for this ADR (deploy and shell watchers stay with the agent, as a
  background command it starts itself, which `jobs_dropped` reports when it is lost).

### Jobs D: launchd / cron entry per job
- **Why not**: installs global state outside the project; survives a destroyed team.

### Wait A: agents poll `mail --peek` in a loop
- **Why not**: every poll is a tool call; this is what #106 reports.

### Wait B (chosen): one blocking, read-only `teamctl wait`, run in the background

### Context A: per-team only, as today
- **Why not**: the whole team gets the human's connectors for one role's need (#108).

### Context B (chosen): per-role field and a declared need (who may set `full`: open question 1)

### Context C: a word list over the task text (the first draft)
- **Why not**: a guess; it misses some needs and flags others, and "you have no connectors" was false
  (user MCP servers stay on under `trim`).

## Consequences

### Positive
- Jobs outlive conversations, models and CLIs; status lists them and who added them.
- A restart or rotation says what it dropped, counting only what was still running.
- Waiting costs no tool calls and consumes no mail.
- No agent reads another's mail any more, and `BEADS_ACTOR` no longer decides whose mail it is.
- The human's connectors go to one named role, and a task says what it needs.

### Negative
- One more process per team that has jobs (the ticker).
- Jobs need the native store; a Beads project gets none.
- Each fire of a short job is a full-context turn (cold cache under 5 minutes' reuse): costly
  below 30m, and the tool only warns.
- A lead can no longer read a worker's mail and mark it read, or eat its notices (it looks only).
- If the owner answers "human only" for `full`: a change for teams that rely on a lead setting it.

### Risks
| Risk | Mitigation |
|---|---|
| A job fires into a busy role over and over | one unread message per job at most; one claim per fire in the store |
| `wait` and the hook show the same message twice | wait prints headers only; the body comes once, by the hook |
| The ticker dies and jobs silently stop | any hook or `clock_tick` restarts it; status shows "NOT running: they do not fire" |
| Transcript format changes | `jobs_dropped` says "not checked" when it finds no tool_use lines |
| A determined lead edits its own records | out of reach by design (same macOS user); the record of who set it and the status flag show it |

## Open questions

1. For the owner (#108 step a): who may set `full`: the human only, or the lead too (with a typed
   word)? And may the CTO's `comms` keep `full` after one ask?
2. For the human, through the lead: may we spend one real metered Claude session (and one Codex) to
   measure whether a background `teamctl wait` that exits wakes an idle agent, and what that turn
   costs?

Answered in the t83 review: `wait` stays read-only (headers only, body by the hook); watchers are
out of scope; `mail-front` never redirects a job.

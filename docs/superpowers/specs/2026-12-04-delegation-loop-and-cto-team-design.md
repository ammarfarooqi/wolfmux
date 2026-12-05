# Delegation loop and CTO team: design

Date: 2026-12-04. Status: approved by the owner on 2026-12-04, with all nine calls of section 9 accepted. Base: Wolfmux v1.27.0 (HEAD 2930f20).
Research behind it is kept outside the repository.

Words used here. "Owner" and "human" mean the person who runs Wolfmux. "Lead's call" marks a choice the
designing lead made; the owner saw the main ones in chat and did not object, but did not state them himself.

## 1. Intent and why

Deliverables do not get delivered. Work stalls in routine chat between the human and an agent even when
everything is clear. The owner wants a delegation loop "in its truest and most efficient form", and an
optional but recommended team structure for new users: first one CTO team that manages all connected teams,
later departments.

The research found one root cause that Wolfmux can fix. The agent that does the work also decides that it is
done, and nothing outside the agent keeps a clock. Wolfmux delivers notices reliably. It has no layer that
makes sure a work item is finished, checked and accepted.

One more cause sits outside Wolfmux. A prompt audit of one of the owner's repositories found "NEVER make
assumptions. ALWAYS ask" in six command files. Every agent in that repository loads those lines. So an agent
can hold two opposite orders. The design has to say which one wins.

## 2. Goals, non-goals, anti-goals

Goals:

1. Every task can carry a contract: what done means, the commands that prove it, how much the agent may
   decide alone, and a clock.
2. "Done" is not "accepted". A check runs outside the worker's say-so before a task counts as delivered.
3. Every wait has a clock and an owner. A wait that runs out goes one step up, by itself.
4. An agent does not end its turn while it owes work and is not blocked.
5. One CTO team per machine routes work to teams, decides, and is the only voice to the human.
6. The gain is measured, starting before any behaviour changes.

Non-goals:

- Departments. Later. The registry only keeps room for them (a `parent` field).
- A daemon, a web UI, an MCP server (GOALS hard constraint 9, ROADMAP "Not planned").
- Replacing team leads. The CTO manages leads. Leads still manage their workers.
- The stop gate for Codex agents. They have no hooks. Clocks cover them.
- Editing a project's instruction files. Wolfmux only reports on them.

Anti-goals (a failure even if it works technically):

- More chat than before. A CTO that only passes opinions down adds a hop and adds rework.
- More "done" reports that are not true.
- A prompt to the human per action.
- Any change in behaviour for an existing team that did not turn the new parts on.
- A CTO lead that writes code.

## 3. Constraints

- Bash 3.2, macOS. No daemon: periodic work rides on the lookers that exist (the lead's wake waiter, every
  tenth tool call of the lead, `teamctl status`), the way `lib/stall.sh` does.
- State is structured, never scraped from a pane (hard constraint 6).
- Model-neutral: same commands whichever model leads (hard constraint 7).
- Native store is SQLite with `meta.schema_version=1`. New columns need a migration. The Beads backend must
  keep working.
- The protocol text is injected at launch. A change reaches an agent at its next start or restart.
- Every release needs an ADR and a BUILD-LOG entry. `tests/docs.sh` fails when a command, option or policy
  key is not named in the docs and completion.
- Identity checks are cooperative, not a security boundary. Every agent is the same macOS user.

## 4. Approaches

A. **Loop first, CTO second (picked; lead's call).** Ship the closing rules inside every team, then the CTO
   team on top. Stalls drop from the first releases. The CTO arrives later, and when it arrives it has real
   checks to act on.

B. CTO first. Build the team and cross-project reach, with the loop as written rules only. The structure
   shows up fast. Nothing enforces the loop, and the one controlled study found that a manager who can only
   give feedback makes output worse.

C. Rules only, no code. A normal team with new protocol text. Fastest. Wolfmux already has a comms rule
   that the code does not enforce, and the audit shows written rules drift.

Why A: the owner's problem is closing, not structure. B and C add structure without closing.

## 5. The design

All new behaviour is off for existing teams. Section 5.10 says how a new user gets it switched on.

### 5.1 The contract on a task

New task fields:

| Field | Meaning |
|---|---|
| `done_when` | A list of statements that are true when the task is finished. |
| `checks` | A list of shell commands. Exit 0 means pass. Run from the worktree root. |
| `evidence` | For work no command can prove: what the report must show. |
| `authority` | `act`, `propose` or `human` for the task as a whole (see 5.5). Default `act`. |
| `review_within` | Minutes the reviewer has after `done`. Default from policy. |
| `rounds_max` | How many times the task may be reopened before it goes up. Default 3. |
| `rounds` | Counter. Set by the tool. |
| `status_since` | When the current status began. Set by the tool. |
| `accepted_by`, `accepted_at` | Set by `teamctl accept`. |

Command:

```
teamctl task <role> "<title>" -d "<text>" \
  --done "<statement>" [--done ...] \
  --check "<command>" [--check ...] | --evidence "<what to show>" \
  [--authority act|propose|human] [--review-within <minutes>] [--rounds <n>]
```

Rules:

- Only a manager of the task (its team's lead, or the CTO for a task the CTO assigned) may set or change
  contract fields. A worker cannot. This is a command rule, like the rest of Wolfmux.
- Policy `task-contract off|warn|require` (team key, lead or human). `off`: as today. `warn`: `teamctl task`
  prints one line when `--done` and both `--check` and `--evidence` are missing. `require`: it refuses.
- `teamctl show <id>` prints the contract first.
- The contract is stored once. A brief passed down a level points at the task id and does not retell it.

Left to the builder: column names, the migration to schema version 2, and how the Beads backend stores the
fields (its own fields where Beads has them, otherwise one fenced block in the description that the tool
writes and parses).

### 5.2 Done, review, accepted

New status `review`, between `in_progress` and `closed`. Policy `review-gate off|on` (team key). With `off`
`teamctl done` behaves as today.

With `on`:

1. `teamctl done` runs every `checks` command itself, in the worker's worktree, each with a timeout
   (setting `WOLFMUX_CHECK_TIMEOUT`, default 600 seconds). It writes into the report, per command: the
   command, the exit code, the run time, and the last 40 lines of output. The worker does not type this.
2. A check fails: `done` refuses, prints the failing command and output tail, and leaves the task
   `in_progress`. The worker fixes it or runs `teamctl blocked`.
3. All checks pass, or the task has only `evidence`: status becomes `review`. The lead gets the DONE notice
   as today. `--tests` stays as free text for extra notes.
4. `teamctl verify <id>` runs the same checks again on a clean copy of the reported commit (a throwaway
   worktree of that sha, removed afterwards), and records the result on the task. Anyone but the task's
   worker may run it. This is the independent check.
5. `teamctl accept <id>` closes the task and records who accepted and when. It refuses when the task has
   checks and no passing `verify` on the reported commit. `--override "<reason>"` accepts anyway and
   records the reason.
6. `teamctl reopen <id> "<why>"` sends it back to `in_progress` and adds one to `rounds`. At `rounds_max`
   it refuses and tells the manager to escalate (5.3) or raise the cap with a reason.
7. A task with no contract goes to `review` too, and `accept` needs no verify.

`teamctl close` keeps working for the lead (cancelled or failed work).

Merging stays the lead's job as today. `accept` does not merge. The protocol tells the lead: verify, merge,
accept.

### 5.3 Clocks

New module `lib/clock.sh`, built like `lib/stall.sh`: called by the lookers that exist, a stamp file per
(task, clock, stage) so each stage fires once, and messages sent with the existing lead-message function.
Policy `clocks off|on` (team key). Times are settings with the defaults below.

| Clock | Starts | First stage | Second stage |
|---|---|---|---|
| review | task enters `review` | 30 min: remind the reviewer | 60 min: escalate one step up |
| blocked | task enters `blocked` | 20 min: remind the lead | 40 min: escalate one step up |
| quiet | worker's turn ended, its task still `in_progress` | 20 min: remind the worker | 40 min: report to the lead |
| question | `teamctl ask` sent (5.5) | at `--within`: apply the default, tell both sides | none |
| handoff | task assigned to another team's lead, not claimed | 20 min: remind that lead | 40 min: tell the sender |

"One step up" means: worker to its lead; lead to the CTO lead when the team is managed by a CTO (5.6);
otherwise, and for the CTO team itself, to the human inbox.

The quiet clock uses the turn-ended state the Stop hook already records. It widens the stalled-agent report
beyond API errors. It reads no pane output.

Who watches the watchers: a team's lookers run while its lead runs. The CTO's lookers also run the clocks
of the teams it manages. A managed team's lookers run the clocks of items waiting on the CTO. So each side
times the other. `teamctl status` and the dashboard run them for everyone when a human looks.

Each status change writes an event row with a timestamp. That gives time in status (5.8).

### 5.4 The stop gate

Policy `stop-gate off|workers|all` (team key). This reverses the v1.22.1 decision to never block a Stop
(`lib/inbox.sh:995-1010`). The ADR must say so and say why.

`workers`: the Stop hook of a Claude worker answers with a block when all of these hold:

- a task assigned to it is `in_progress` (not `blocked`, not `review`);
- it has no open `teamctl ask` on that task;
- the pane is not in use by a human (the existing "pane in use" test);
- it has been blocked fewer than 3 times in a row for this task (counter in its run directory, reset when
  the task changes status or the agent makes a tool call that changes files).

The reason text names the task, its failing or unrun checks, and the two ways out: `teamctl done` or
`teamctl blocked "<why>"`. After the cap the turn ends, and the quiet clock takes over. Claude Code's own
loop protections stay in force.

`all`: also the lead, when it has tasks in `review` waiting on it or unanswered `blocked` reports. Same cap.

Left to the builder: the exact hook answer. Read the current Claude Code hooks documentation first; do not
rely on memory for the JSON shape or the loop limits.

### 5.5 Who decides: act, propose, human

Three tiers. The protocol carries the table; a task can tighten it with `--authority`.

| Tier | What it covers | What the agent does |
|---|---|---|
| act | Reading the project. Edits in its own worktree. Choice of approach. Running tests. Any choice that can be undone inside the task. For a lead: merging accepted work into its checkout, staffing, model choice inside the model table. | Decides, goes on, and records the choice (`teamctl note` for a worker, `teamctl decide` for a lead). |
| propose | A change outside the task's files or team. A merge into a shared long-lived branch. A deploy to a shared dev environment. A change of scope. | `teamctl ask` one step up, with a default and a time limit. Goes on with other work meanwhile. |
| human | Production. Spending money or turning on metered providers. Credentials. Deleting data. Force-push. A message to a person outside the teams. Any policy only the human may set. | Asks the human through the CTO (or directly when no CTO exists). No default. Other work goes on. |

New command:

```
teamctl ask <to> "<question>" --default "<what I will do with no answer>" --within <minutes> [--task <id>]
```

It files a message with those fields and returns at once. When the time runs out the question clock applies
the default: it tells the asker "no answer, your default applies" and tells the asked side. A question for
the human tier is sent without `--default`, and then no timer applies it; the question clock only reminds.

The precedence rule (lead's call): policy `autonomy ask|proceed`, a key only the human may set, default
`ask`. With `proceed`, the protocol tells every agent of that team: for anything in the act tier, a general
"always ask" or "never assume" line in the project's instruction files does not apply; the human tier always
applies, and so does any project rule that names a specific action. With `ask`, nothing changes from today.
Putting the switch in the human's hands is the point: Wolfmux does not overrule a project's instructions on
its own.

### 5.6 The CTO team

One CTO team per machine. It manages the leads of the teams it was given, across repositories.

**Home.** `teamctl cto start [<model>]` creates a small git repository at `~/.wolfmux/cto/home` (so the
existing project loading works unchanged) and starts a team named `cto` in it. Only the human may run it.

**Persistent.** The CTO team is created once and never rebuilt. Where a CTO team already exists,
`teamctl cto start` resumes it and never makes a second one. Only its conversations are replaced (5.9.1).

**Reach.** A registry file `~/.wolfmux/cto/projects.json`: one entry per project the CTO may act on, with
its root path, a short name, who granted it and when, and a `parent` field (empty now; for departments).

```
teamctl cto grant <path>|--all      human only. --all: every project found under ~/.wolfmux/state
teamctl cto revoke <path>           human only
teamctl cto request <path> "<why>"  CTO lead: asks the human; lands in the human inbox
teamctl cto projects                list
```

This is the owner's "the whole machine, or whatever it has access to or asked to get access of".

**Address across projects.** `<project>:<team>.<role>`, for example `shop-fe:tagging.lead`. The project part
is the short name from the registry. Inside any managed project the word `cto` is an address for the CTO
lead, and `cto.<role>` for a CTO teammate. A message or task across projects is written into the target
project's store and carries the sender's full address so a reply finds its way back. Only CTO team members
may address another project; a managed team reaches other projects through the CTO.

**What the CTO lead may do in a granted project:**

- read: `teamctl tasks`, `status`, `show`, `metrics` with `--project <name>`;
- assign a task to a team's lead (`teamctl task <project>:<team>.lead ...`), with a contract;
- `verify`, `accept` and `reopen` tasks it assigned;
- found a team there (`teamctl start --project <name> --team <n> --handover <id>`); it then has the founder's
  powers over that team;
- on a team the human founded: what the orphan steward may do today (restart its lead, set its lead's
  model, stop a role), while that lead is not running.

**What it may not do:** spawn, stop or task a worker inside another team while that team's lead runs;
change another team's policy; answer permission requests of another team's workers; anything in the human
tier; `teamctl cto grant`.

**Teammates (a preset; the CTO lead may add more):**

| Role | Job | Default model |
|---|---|---|
| `lead` | The CTO. Takes the goal from the human, writes the contract, routes to teams, decides the propose tier, accepts. Never implements. | the project's lead model |
| `comms` | Every written message to the human and every draft for a person outside. One digest, not a stream. Keeps the record of planned and finished actions on shared environments. | sonnet |
| `checker` | Runs `teamctl verify` on deliverables the CTO assigned, in a fresh context, and reports pass or fail with the output. Judges against the contract, not style. | sonnet |

**One voice to the human, enforced.** In a project managed by a running CTO, `teamctl send human` from an
identity outside the CTO team is refused (exit 77) with the line to send instead (`teamctl send cto ...`).
Two exceptions: the tool's own clock escalations when the CTO lead is not running, and a project with no
CTO, which behaves as today. The protocol sentence at `TEAM_PROTOCOL.md:100-103` is rewritten to name the
CTO team. The human still talks to any pane directly.

**The human's inbox.** `comms` sends a digest: what was accepted, what is waiting on the human (each with
the question, and the date it was asked), what the CTO decided and why. A human-tier question is sent at
once, not held for the digest.

**Keeping the CTO small.** `teamctl cto ledger`: one line per managed team, generated from the stores (open,
in review, blocked, oldest wait, last accepted). The CTO reads detail only for a line that looks wrong. It
is woken by escalations and DONE notices, not by polling. Its plan lives in tasks and decisions, so a fresh
CTO conversation can resume.

**Intake.** The human gives the CTO a goal. The CTO asks its questions once, in one batch, writes the
contract, and from then on decides inside the tiers. This is the one planned round of talk.

**Span.** `teamctl cto grant` prints a warning past 5 managed teams. No measured number exists; this is a
caution, not a limit.

**Retiring the communication-management team.** In the repository it is only an example value and one
protocol sentence; both change to the CTO. The steward role for human-founded teams moves to the CTO through
the registry. The owner's private rule files are his to change. Until a CTO team runs, nothing changes for
that team (lead's reading of the owner's decision).

### 5.7 Prompt health

`teamctl doctor --prompts` reads the project's instruction files (`CLAUDE.md`, `AGENTS.md`,
`.claude/commands`, `.claude/rules`, `.cursor`) and reports, without editing anything:

- lines that tell an agent to always ask or never assume (a fixed list of patterns);
- file and folder paths in code marks that do not exist;
- two copies of the same command or rule file that differ.

`teamctl cto grant` runs it once for the project and shows the result.

One-off task, not a feature: audit `TEAM_PROTOCOL.md` the same way before the loop text is added.
The order of the per-agent header and the fixed protocol text is left alone unless a measurement of cached
tokens shows a real saving.

### 5.8 Measurement

Events written by the tool: every status change with its time, `ask` sent and answered or defaulted, stop
gate blocks, clock firings, verify results, accept, reopen, messages to the human with the task they
belong to.

`teamctl metrics [--since <date>] [--project <name>]` prints:

- tasks accepted per week;
- median time from `review` to accepted, and from `blocked` to answered;
- messages to the human per accepted task, and the share of accepted tasks with none;
- reopen rate;
- share of `done` reports whose `verify` failed (false completion);
- stop gate blocks and clock escalations per task;
- tokens per closed task;
- tokens per call, by role;
- share of calls by model;
- lead rotations per week;
- card size.

Measurement ships first and runs for at least a week before any gate is turned on. That week is the
baseline. Before that week, "accepted" is counted as "closed and not reopened within 7 days".

### 5.9 Token and memory management

**Why.** Measured by the lead on 2026-12-05, from 14 days of Claude transcripts on the owner's machine (613
files): about 26.6 billion tokens were cached context read again, and about 0.07 billion were new output.
Sessions that are not worker lanes (mostly leads) did 77% of the re-reading, at about 370k tokens per call.
Workers used about 130k per call. Workers made 41,961 calls on Opus and 3,904 on Sonnet. So the cost is the
size of the conversation times the number of calls, not the writing. The protocol text (about 6,700 tokens)
is not a lever.

**The owner's two requirements (2026-12-05):**

1. The CTO team is persistent. It is created once and never rebuilt. Token management must work for a team
   that runs for months.
2. Reading (code, logs, diffs, search) is done by the cheapest model.

#### 5.9.1 A persistent team with a swapped conversation

- The team, its name, panes, grants, inbox, tasks and memory stay. Only the lead's conversation is replaced.
  `teamctl cto start` on a machine that already has a CTO team resumes it and never makes a second one.
- New policy `lead-rotation off|auto` (default `off`; `auto` in the `delivery` preset and for the CTO team).
  New policy `context-budget <tokens>` (default 150000). At a turn end, when the lead's context is over the
  budget, the tool rotates it: fresh conversation, same role, same pane.
- Both are plain policies from release 1b and can be set directly. The preset of release 4 only sets them
  (lead's call, 2026-12-05).
- For a lead with `lead-rotation auto`, `context-budget` decides. The 80 percent threshold stays for workers
  and for leads without the policy (lead's call, 2026-12-05).
- Codex leads get no rotation (lead's call, 2026-12-05).
- A lead rotation is refused in the middle of a turn, while a permission request waits for that lead, or
  while a human is using its pane (`tm_pane_in_use`, `lib/tmuxctl.sh`). The rotation code has no test for
  the last two today, so this is new work in release 1b (lead's call, 2026-12-05).
- Before the swap the tool writes the state itself: open tasks, tasks in review, running clocks, unread mail,
  and pending questions with their defaults. The agent adds at most ten lines: what it was doing, what comes
  next, what to watch.
- After the swap the new conversation gets, in this order: the card, the ledger, the checkpoint, unread mail.
  Nothing else.
- The human sees one line in the digest: "CTO conversation swapped at <time>".

**What is reused, and what has to change.**

- Today `worker-rotation auto` works through `recall_hook` (`lib/recall.sh`), `rotate_at_stop` and
  `_rotate_auto_body` (`lib/rotate.sh`). It triggers at `WOLFMUX_CONTEXT_ROTATE` (80% of the compact limit)
  or on repeated compaction, and only with a task in progress. `teamctl rotate` is `cmd_rotate`; the swap is
  `_rotate_switch`, which calls `cmd_restart` for a fresh conversation. That swap is reused.
- `cmd_rotate` and `rotate_at_stop` refuse the lead today. Codex is refused too; lead rotation is for Claude
  leads.
- `rotate_handover_write` is built around one task and a worktree diff. A lead needs its own hand-over: it
  holds the plan, the approvals and the human channel, often with no task in progress.
- `rotate.sh` waits for the turn to end. No check for a waiting permission request or a human at the pane was
  found there. Both are new.
- `cmd_restart` already updates the stored lead conversation (`lead_session_remember`). The wake waiter and
  `mem boot` start again at launch.
- `teamctl checkpoint` (`cmd_checkpoint`, `lib/recall.sh`) stores up to 8,000 characters. The ten-line limit
  is new.
- `teamctl ledger` (`ledger_text`, `lib/ledger.sh`) holds open and recently done tasks and decisions, at most
  4,000 characters. It has no unread mail, no pending questions and no section for review. These are added.
- `ledger_session_start` gives the ledger to a lead only after a compaction or a resume. A rotated lead
  starts as `startup`, so this has to change to give it the ledger.

#### 5.9.2 Memory in four layers

Lives in the existing per-team memory folder and the CTO store. The CTO team is a team of the CTO home
project, so it uses that project's folder for its team. Nothing moves. Project pages are files inside that
folder (lead's call, 2026-12-05). It builds on the existing team memory (`lib/memory.sh`,
`config/wolfmux/memory-skeleton`, `bin/mem boot`). It is not a second system.

| Layer | Holds | When it is loaded | Limit |
|---|---|---|---|
| 1. Card | Identity, standing rules of the owner, goals now, open decisions | Always | 8000 bytes (about 2,000 tokens); over it the tool refuses the write and says so |
| 2. Ledger | Open tasks, decisions, one line of state per managed team | At every fresh start | one line per item |
| 3. Project page | One page per granted project: how to build and test, what broke and why, last digest | Only when that project comes up | about 1,500 tokens each |
| 4. Archive | Closed tasks, old digests, old checkpoints | Never whole; searched by word | none |

Today: `mem boot` prints `core/card.md`. The card is limited to 2,000 bytes (`CARD_MAX`) and a longer card
is cut, not refused. There is an `archive` folder and `mem recall --archive`. There are no project pages.
The folder is `~/.wolfmux/memory/<project>/<team>/` (`memory_dir_for`), for one team per project, and never
for a team an agent founded.

The 8000-byte limit, refusing a longer card, project pages and the tidy pass are all new code (lead's call,
2026-12-05). The card limit ships in release 1b.

Rules:

- A fact is written when it happens, not at the end of a conversation.
- Each fact once, with its date and its source (who said it, which task).
- Nothing is deleted. A fact that is replaced or old moves to the archive.
- A daily tidy pass on the cheapest model merges doubles and moves stale lines down a layer. It proposes; the
  tool applies only moves and merges, never a delete. The card is changed only by the CTO lead. The pass is a
  tool job (one model call started by a looker, only on a day with activity), so it needs no new teammate.
- The existing rule stays: nobody copies what the private memory holds into other stores, tickets or reports.
- An idle CTO costs no tokens. It does not poll. The clocks of 5.3 and the notice waiter wake it.

#### 5.9.3 Reading goes to the cheapest model

- Reading to find: search, opening files, logs, diffs, summaries. Always the cheapest model (Haiku today). It
  returns a short answer with file and line numbers.
- Reading to judge: a review, a security check, a design call. Done by the model the model table names for
  that job, on the exact lines the finder returned, not on whole files.
- New policy `reader-model <model>`. It is unset for existing teams, so nothing changes for them. It is
  `haiku` only in the `delivery` preset and for the CTO team (lead's call, 2026-12-05). When it is set, the
  tool sets it at launch so an agent's in-process helpers use it.
- Protocol text for every role, shown only when the policy is set: do not read whole files or whole diffs
  into your own conversation when a finder can return the lines.

What each CLI allows (from the official documentation on 2026-12-05; not yet tried here):

- **Claude Code.** `CLAUDE_CODE_SUBAGENT_MODEL` is a default only. A model on the call, or in the agent's own
  definition, wins over it. The built-in Explore agent follows its own rule; a user or project agent named
  `Explore` with `model: haiku` changes it. `CLAUDE_CODE_SUBAGENT_MODEL_FORCE=1` forces one model on every
  subagent. It is not used, because it would also move judging helpers to the cheapest model. So the tool
  sets the default and the Explore definition, and the protocol covers the rest.
- Today `wolfmux_scrub_claude_env` (`lib/provider-env.sh`) removes an inherited
  `CLAUDE_CODE_SUBAGENT_MODEL`, so the tool must set it after that, near `write_agent_settings` and
  `cmd_run_agent` (`lib/agents.sh`). `bin/claude-glm` sets it to the provider's main model; for those
  providers `haiku` means their fast model.
- **Codex.** It has subagents. `config.toml` has `agents.default_subagent_model`, and a role file can set
  `model`. A model chosen at spawn time can win. The documentation does not confirm that a `-c` flag on the
  command line works for this. Until that is tried, the rule is protocol text only for Codex.

#### 5.9.4 Workers and models

- One fresh worker conversation per task by default in the `delivery` preset. It starts from the task
  contract.
- `worker-context trim` is something else: it makes a conversation start smaller (some tools denied, plugins
  and claude.ai connectors off, chosen instruction files left out: `agent_context_settings`,
  `context_reductions`, `lib/policy.sh`). It does not start a new conversation per task. Nothing does that
  today; the lead chooses between restart and a new spawn.
- Cheapest model first. A task starts on the model the table names. After two failed `verify` runs the lead
  is told to move it one model up. Security, money and auth start on Opus as today.
- New contract field `budget_tokens` (optional). At the limit the worker is warned and the lead is told. It
  never stops the work. It is checked at a turn end, from a count of the live transcript. Claude only. For
  other agents it is not checked (lead's call, 2026-12-05).

#### 5.9.5 Measured

The numbers this section adds are listed in 5.8. Tokens per call by role, share of calls by model, card size
and lead rotations ship in release 1b (lead's call, 2026-12-05).

### 5.10 How a new user gets it

- `teamctl policy preset delivery` sets `task-contract require`, `review-gate on`, `clocks on`,
  `stop-gate workers` for a team, and also `lead-rotation auto` and `reader-model haiku` (5.9).
  `teamctl policy preset classic` sets them back.
- `autonomy` is never part of a preset. The human sets it.
- SETUP and README recommend, for a new user: `teamctl cto start`, then `teamctl cto grant <project>`.
  A team founded by the CTO gets the `delivery` preset.
- An existing install changes nothing until one of these commands is run.

### 5.11 Protocol text

- Lead: write the contract before assigning. Decide the act tier yourself and record it. Use `teamctl ask`
  with a default for the propose tier. Verify, merge, accept. Report upward (to the CTO when managed), not
  to the human.
- Worker: keep going until the checks pass. `blocked` is for a named missing thing, not for doubt. With
  doubt inside the act tier: choose, note the choice, go on.
- Everyone: a question never stops other work.
- Lines 273-275 ("report completion to the human") and 100-103 (the comms sentence) are rewritten.

## 6. Release order

Each is its own release with ADR, BUILD-LOG entry and tests.

1. **Measure.** Status-change events, `status_since`, `teamctl metrics`, `teamctl doctor --prompts`, the
   protocol audit. No behaviour change. Baseline week starts.

1b. **Spend less.** `lead-rotation`, `context-budget`, `reader-model`, the card size limit, and the new
numbers of 5.9.5. Right after Measure.

2. **Contract and review.** Contract fields and migration, `task-contract`, `review` status, checks run by
   `done`, `verify`, `accept`, rounds, `review-gate`. Also a fresh worker per task, the model ladder and
   `budget_tokens`.
3. **Clocks and asking.** `lib/clock.sh`, `clocks`, `teamctl ask`, the tier table in the protocol,
   `autonomy`.
4. **Stop gate.** `stop-gate`, the `delivery` preset.
5. **CTO team.** Home, registry, cross-project address, CTO powers, teammates preset, enforced human
   channel, `cto ledger`, digest, comms retirement, SETUP and README, and the four memory layers.
6. Later, its own design: departments.

Releases 1 to 4 work inside one project and are useful without a CTO.

## 7. Risks and their guards

| Risk | Guard in this design |
|---|---|
| False "done" | `done` runs the checks itself; `verify` reruns them on a clean copy; the worker cannot edit the contract; false completion is measured. |
| Review becomes the bottleneck | Machines check first; the checker teammate; the review clock; the human sees a digest. |
| A manager that only gives feedback | The CTO accepts on verify results; reopen rounds are capped. |
| Splitting work that is sequential | Protocol rule for the CTO: split only along separate files or repositories; otherwise one team. |
| Token cost | Tokens are measured from release 1; lead rotation; a reader model; a fresh worker per task; a model ladder; a token budget per task. |
| A swapped conversation loses the thread | The tool writes the state; card and ledger are loaded first; swaps are counted; never mid-turn. |
| An agent acts where it should have asked | The human tier never takes a default; `autonomy` is the human's switch; default is `ask`. |
| A blocked loop that never ends | Three blocks per task, then the turn ends and a clock reports it. |

## 8. Left to the builder

Column and file names. The schema migration. Beads mapping of the contract. The exact Stop hook answer.
Default times, as settings. The pattern list for `doctor --prompts`. How the throwaway verify worktree is
made and removed. Test layout. Completion and docs entries.

## 8a. Settled after the builder check

A reviewer read this design against the code. These points answer what it asked. All are the lead's calls
except where marked open.

1. **Store backend (decided by the owner, 2026-12-04: native store only).** The store accepts only open,
   in_progress, blocked and closed today (`lib/store.sh:118-119`), and Beads has its own fixed statuses. The new parts
   (contract fields, `review`, `ask`, status events, metrics) are built for the native store only. On a
   Beads project `review-gate`, `clocks` and `stop-gate` refuse to turn on and name the migration command.
   On this machine two projects use the native store and three have no native store file.
2. **One human inbox.** When a CTO runs, the human inbox is the CTO home project's store. The status-bar
   count reads it from every managed project's session. A `send human` in a managed project is refused or,
   for the tool's own escalations, forwarded there. Without a CTO each project keeps its own, as today.
3. **A task the CTO gives to a lead.** It is a normal task in the target project's store, assigned to that
   lead. The lead's own tasks for its workers carry a new `parent` field pointing at it. The lead runs
   `teamctl done` on it from the main checkout after merging; the checks run there. `verify` reruns them on
   a clean copy of that commit. "Anyone but the worker" means anyone but the task's assignee. This reorders
   `cmd_done` (checks first, then the status change) and adds statuses to the store; the ADR says so.
4. **Policy on teams the CTO did not found.** The CTO gets no policy right. `teamctl cto grant <path>
   [--preset delivery]` is the human's command, and it applies the preset to the teams of that project.
   A team the CTO founds gets the preset from the founding code. `task-contract` is checked against the
   target team's policy.
5. **The name `cto`.** It becomes a reserved team name: no project may found a team called `cto`. Replies
   to `cto` resolve through the registry, which gives every managed project the CTO home path.
6. **Orphan steward.** The key stays. The CTO is an extra path with the same three powers.
7. **A defaulted question.** The applied default is written onto the `ask` message in the store, so it
   holds across a restart or a rotation of the asker.
8. **Messages get a task link.** The `msg` table gains an optional task id. Needed for the metric
   "messages to the human per accepted task". Part of release 1's migration.
9. **Founding a team in another repository** reverses ADR-0022 ("Not covered, on purpose") and widens
   `start_permitted`. Release 5's ADR says so.
10. **CTO teammates and the worktree guard.** `comms` and `checker` act on other projects only through
    `teamctl` commands, which write the store. `checker` never edits files there; `verify` makes its own
    throwaway worktree. The builder confirms the guard allows this before planning release 5.
11. **Limits of the quiet clock.** Its reminder reaches a worker through hooks or the idle typed fallback.
    A Codex worker and a worker in a pane a human is using are not reminded; their second stage (the
    report to the lead) still fires.
12. **Token and memory management (asked by the owner, 2026-12-05).** Both requirements are the owner's: a
    persistent CTO team that is never rebuilt, and reading done by the cheapest model. Section 5.9.
13. **Team memory (lead's calls, 2026-12-05).** The card limit is 8000 bytes and a longer write is refused.
    The existing per-team folder stays; project pages are files inside it. Refusal, project pages and the
    tidy pass are new code.
14. **Rotation and reader model (lead's calls, 2026-12-05).** `lead-rotation` and `context-budget` are plain
    policies from release 1b. `context-budget` decides for a lead with rotation on; 80 percent stays for the
    rest. No rotation for Codex leads. No rotation while a permission request waits or the pane is in use.
    `reader-model` is unset for existing teams.
15. **Budgets and numbers (lead's calls, 2026-12-05).** `budget_tokens` is checked at a turn end, Claude
    only. The new numbers of 5.9.5 ship in release 1b.

## 9. Calls the lead made (for the owner to check)

1. Loop first, CTO last (approach A).
2. A `checker` teammate in the CTO team, besides `comms`.
3. The CTO manages leads only; it does not reach into another team's workers.
4. `teamctl send human` is refused by code for other teams when a CTO runs.
5. The "always ask" lines of a project lose to the act tier only when the human sets `autonomy proceed`.
6. Three tiers (act, propose, human) and the list in each.
7. Clock times: 20 to 30 minutes for a reminder, double for the escalation.
8. Only the human may start the CTO team and grant it projects.
9. Measurement ships first, with a baseline week before any gate.

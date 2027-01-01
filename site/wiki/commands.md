---
title: teamctl command reference
description: Every teamctl command and option for Wolfmux, grouped by teams, teammates, reviewing, policy, delivery loop, CTO team, disk, mail and ending a team.
order: 30
---

`teamctl` is the one command that runs a Wolfmux team. You run it inside your project, and `teamctl help` prints the same list. This page groups every command, keeps the full option syntax, and describes each in one sentence. With several teams in one project, add `--team <name>` to any command (before or after it). With one team you never need it.

Tasks, messages and shared team notes are also `teamctl` commands. They live in a native sqlite store. Beads is an [optional backend](/docs/usage/#optional-beads-backend).

## Teams

| Command | What it does |
|---------|--------------|
| `teamctl start [<model>] [--team <name>] [--no-attach] [--continue] [--resume <session-id>]` | Starts a team and opens it; a new lead runs Opus unless you name a model, and a lead that quit is brought back by the same command. |
| `teamctl start … [--ticket <KEY>] [--init-beads\|--skip-beads] [--lead-permissions skip\|ask] [--worker-permissions skip\|lead\|ask] [--worker-spawn on\|off]` | Sets the team's default ticket key, sets team policy; `--init-beads` and `--skip-beads` only matter for the optional Beads backend at any start. |
| `teamctl start <model> --team <new> --handover <bead-id>` | Founds a fresh team whose lead starts by reading that bead. |
| `teamctl status [--json]` (alias `workers`) | Shows every team as a tree with each agent's model, state, branch, commits ahead, uncommitted files and context use. |
| `teamctl teams [--json]` | Lists teams with state, lead, number of agents, worktree disk use and founder. |
| `teamctl attach` (alias `open`) | Opens the team in this terminal; `Ctrl-b d` leaves it running. |
| `teamctl dashboard [--json] [--once] [--interval <seconds>] [--full]` | Shows every team on the machine in one read-only view; `prefix O` opens it as a popup. |
| `teamctl focus <role>` | Jumps to one pane. |
| `teamctl layout [lead-left\|lead-top\|tiled]` | Sets how panes are arranged; `lead-left` is the default. |

`--continue` resumes the lead's own conversation, and `--resume` reopens the one you name. `--team` names a further team in the same project.

## Teammates

| Command | What it does |
|---------|--------------|
| `teamctl spawn <role> <model> [--about "<line>"] [--base <ref>] [--branch <name>] [--ticket <KEY>] [--repo <path> \| --from-worktree <role>] [--no-kickoff] [--resume <session-id>] [--link-node-modules]` | Creates a teammate with its own pane, branch and worktree. |
| `teamctl about <role> "<line>"` | Set the description shown in Map for a running or parked agent. The team lead or human can supply one plain line of up to 120 characters. For both `spawn --about` and `teamctl about`, the line cannot start with `--` or be exactly `-T`. |
| `teamctl stop <role>` | Closes its pane and sweeps build caches; the worktree, branch and commits stay. |
| `teamctl restart <role> [--model <model>] [--continue] [--resume <session-id>]` | Starts it again in the same worktree, optionally on a new model. |
| `teamctl model <role> <model> [--team <name>] [--now]` | Records the model for the next start; `--now` also switches a Claude agent between turns. |
| `teamctl policy lead-model <model>\|default` | Sets the default model for new leads in this project (Opus unless config says otherwise). |
| `teamctl memory [status]` · `teamctl memory enable <team>` · `teamctl memory adopt <team>` · `teamctl memory disable` · `teamctl memory path` · `teamctl memory check` | Manages one team's private lead memory folder, `~/.wolfmux/memory/<project>/<team>/`. |
| `teamctl policy team-memory <team>\|off` | Does the same as `memory enable` and `memory disable`. |
| `teamctl remove <role>… [--force] [--yes]` | Takes a stopped teammate off the books: worktree, branch and record; refuses while it holds unique work. |
| `teamctl nudge <role>\|--all [--id <bead-id>] [--quiet]` | Re-sends the one-line notification into a pane. |
| `teamctl inbox [<role>] [--all] [--json] [--keep]` (alias `notices`) | Prints the pane notices filed for a role, for debugging. |

Spawn refuses when free disk is under `disk-min-gb`. `--branch` names the branch exactly. `--repo` puts the worktree in another git repository with the guard still on. `--from-worktree <role>` gives the new teammate a stopped worker's built worktree on a new branch, so `node_modules` and build output survive (run `teamctl keep <role>` first). `--link-node-modules` points a new lane's `node_modules` at the repository's copy.

Models for `<model>`: `fable`, `opus`, `sonnet`, `haiku`, `astra`, `claude:<id>`, `codex:<id>`, and the provider names `glm53`, `flash`, `kimi`, `moonshot`, `deepseek`, `byteplus`, `minimax`, `qwen`, `openrouter`. See [Models and providers](/wiki/models-and-providers/).

`start`, `stop`, `restart`, `model`, `remove`, `destroy`, `approve`, `deny` and changing the `policy` are for you and the team's lead. A teammate that tries them is refused with exit 77.

## Reviewing work

| Command | What it does |
|---------|--------------|
| `teamctl diff <role> [--stat\|--names\|--commits\|--working]` | Shows a teammate's changes since its base. |
| `teamctl worktrees` | Lists branch, commits ahead and uncommitted files per teammate. |
| `teamctl capture <role> [-n\|--lines <count>] [--all]` | Prints recent terminal output of a pane, to diagnose a stuck agent. |
| `teamctl log <role>` | Prints its full scrollback. |
| `teamctl panes` | Shows what tmux reports per pane: command, pid, directory. |

## Policy and approvals

| Command | What it does |
|---------|--------------|
| `teamctl policy [<key> <value>]` | Shows or sets a per-team policy key. |
| `teamctl approvals [--all]` | Lists teammates' permission requests waiting for the lead. |
| `teamctl approve <id>…\|--all` | Allows them. |
| `teamctl deny <id> "<reason>"` | Refuses one, with the reason the teammate is shown. |

Policy keys you can set per team:

| Key | Values | What it controls |
|-----|--------|------------------|
| `lead-permissions` | `skip`, `ask` | Whether the lead asks before acting. |
| `worker-permissions` | `skip`, `lead`, `ask` | Who approves a worker's permission requests. |
| `browser-writes` | `ask`, `allow` | Whether agents may write through the Chrome tools (default `ask`). |
| `worker-spawn` | `on`, `off` | Whether workers may spawn. |
| `worker-isolation` | `on`, `off` | The worktree guard. |
| `worker-context` | `full`, `trim`, `lean` | What of `~/.claude` a worker starts with (default `trim`). |
| `lead-context` | `full`, `trim` | The same reductions for the lead (default `full`). |
| `context-exclude` | files | Instruction files a trimmed agent does not load. |
| `lead-teams` | `on`, `off` | Whether the lead may found teams. |
| `branch-template` | template or `default` | How the team names its workers' branches. |
| `human-pane-typing` | `off`, `idle` | Whether a notice is typed into a pane you are watching (default `off`; yours alone). |
| `lead-wake` | `unwatched`, `off` | Whether an idle lead wakes itself for a notice (default `unwatched`; yours alone). |
| `orphan-steward` | `<team>`, `off` | Whose lead may restart or stop a team you founded while its lead is not running (default `off`; yours alone). |
| `disk-guard` | `refuse`, `warn`, `off` | What spawn does when disk is low. |
| `disk-min-gb` | whole number | Free GB a spawn needs (`0` is no limit). |
| `link-node-modules` | `on`, `off` | New lanes share the project's `node_modules`. |
| `auto-prune` | `on`, `off` | Sweep a lane's build output when it is parked (default on). |
| `auto-reclaim` | `on`, `off` | Remove a finished parked lane by itself (default on). |
| `output-offload` | `on`, `off` | Send long Bash output to a log and show head and tail (default on). |
| `worker-rotation` | `off`, `ask`, `auto` | Give a worker a fresh conversation with a hand-over (default `auto`). |

The delivery-loop keys are listed under [The delivery loop](#the-delivery-loop) below. A branch template accepts the placeholders `{team}`, `{role}`, `{ts}` and `{ticket}`, and `{ts}` is required. Example:

```bash
teamctl policy branch-template 'feature-{ticket}-{role}-{ts}'
teamctl spawn sam glm53 --ticket AFD-1844
```

## The delivery loop

The delivery loop is off until you turn it on. See [The delivery loop](/wiki/delivery-loop/).

| Command | What it does |
|---------|--------------|
| `teamctl task <role> "<title>" … [--done-when <text>]… [--check <command>]… [--evidence <text>] [--authority act\|propose\|human] [--review-within <minutes>] [--rounds <n>] [--budget-tokens <n>] [--parent <t-id>]` | Assigns work with a contract. |
| `teamctl contract <id> [the same options]` | Changes a contract; with no option it prints it. |
| `teamctl verify <id>` | Runs the checks on a clean copy of the reported commit (exit 0 pass, 1 fail, 2 could not run). |
| `teamctl accept <id> [--override "<reason>"]` | Closes a reviewed task. |
| `teamctl reopen <id> "<why>" [--rounds <n>]` | Sends a task back and counts a round. |
| `teamctl ask <role>\|<team>.<role> "<question>" [--default "<fallback>" --within <minutes>] [--task <id>]` | Asks a question that does not stop the work. |
| `teamctl ask --withdraw <m-id> "<reason>"` | Closes your own open question and stops its clock. |
| `teamctl policy preset delivery\|classic` | Turns the delivery loop on or off for this team. |

Policy keys for the loop (the lead or you set them, unless noted):

| Key | Values (default first) | What it controls |
|-----|------------------------|------------------|
| `task-contract` | `off`, `warn`, `require` | Whether a task needs a contract. |
| `review-gate` | `off`, `on` | `done` goes to review instead of closing. |
| `task-context` | `keep`, `fresh` | A new worker conversation for each new task. |
| `clocks` | `off`, `on` | Reminders, escalations and `teamctl ask`; needs the native store. |
| `autonomy` | `ask`, `proceed` | You only, from your own terminal. |
| `stop-gate` | `off`, `workers`, `all` | Do not end a turn that still owes work. |
| `lead-rotation` | `off`, `auto` | A full Claude lead gets a fresh conversation. |
| `context-budget` | `150000` (at least 60000) | Token size at which `lead-rotation auto` swaps. |
| `reader-model` | `off`, a Claude model | A cheaper model for reading helpers. |
| `memory-tidy` | `off`, `daily` | The daily memory tidy pass. |

## The CTO team

See [The CTO team](/wiki/cto-team/).

| Command | What it does |
|---------|--------------|
| `teamctl cto start [<model>]` | Creates the CTO team once, or brings it back (you only). |
| `teamctl cto grant <path>\|--all [--preset delivery]` · `teamctl cto grant --reseal` | Lets the CTO act on a project; `--reseal` accepts a registry changed by hand (you only). |
| `teamctl cto revoke [--force] <path>\|<name>` | Takes a project back (you only). |
| `teamctl cto request <path> "<why>"` | The CTO lead asks you for a project. |
| `teamctl cto projects [--json]` · `teamctl cto ledger` | Lists granted projects; prints one line per team. |
| `teamctl cto digest [--send] [--since <YYYY-MM-DDTHH:MM:SSZ>]` | Prints the digest for you; `--send` files it. |
| `teamctl cto page <name> [--set <file>]` · `teamctl cto page [<name>] --find <words>` | Reads, sets or searches a project's memory page. |
| `teamctl cto tidy [--dry-run]` | Runs the memory tidy pass now. |

## Disk

Each worker lane carries its own checkout and build output, so teamctl cleans up after its own worktrees. More in [Disk cleanup](/wiki/disk-cleanup/).

| Command | What it does |
|---------|--------------|
| `teamctl prune [--team <name>] [--all-teams] [--dry-run] [--keep-node-modules]` | Deletes build output (`node_modules`, `.next`, `dist` and similar) of every parked lane; running lanes and tracked files are never touched. |
| `teamctl reclaim [--team <name>] [--all-teams] [--dry-run]` | Takes every finished parked lane off the books: worktree, branch and record. |
| `teamctl finish [--team <name>] [--dry-run]` | Declares the team done, reclaims passing lanes, and removes the team once nothing holds it. |
| `teamctl keep [<role> [on\|off]]` | Protects a lane from automatic sweeping and reclaiming; with no role it lists what is protected. |
| `teamctl heavy [--timeout <seconds>] [--quiet] <command>...` | Runs a heavy command while holding the machine's heavy lock, so no lane is swept meanwhile. |
| `teamctl bar [--explain]` | Prints the tmux status-right line; `--explain` names every field. |

`--all-teams` on `prune` and `reclaim` is yours alone to run, from your own terminal. A lead is refused with exit 77. `teamctl stop <role>` also sweeps build output, and `teamctl status` shows free disk and why a parked lane could not go. `teamctl teams` measures lane sizes.

## Mail, tasks and memory

See [Mail, tasks and memory](/wiki/mail-tasks-and-memory/). `teamctl store` shows which backend holds them.

| Command | What it does |
|---------|--------------|
| `teamctl send <role>\|<team>.<role>\|--all "<subject>" ["<body>"] [--body-file <file>\|-] [--re <bead-id>]` | Messages an agent or every agent of the team, or replies to a bead. |
| `teamctl mail [<role>] [--peek] [--json]` | Shows unread mail and open tasks; marks them read unless `--peek`. |
| `teamctl task <role> "<title>" [-d "<text>"\|--body-file <file>\|-] [-p <0-4>] [--after <bead-id>]… [--spawn <model>]` | Assigns work; `--after` adds a dependency and `--spawn` starts the role if needed. |
| `teamctl claim [<id>]` | Claims your only open task, or the one you name. |
| `teamctl done [<id>] "<summary>" [--tests "<command: result>"] [--body-file <file>] [--allow-dirty]` | Reports and closes a task; the full report goes to a file. |
| `teamctl blocked [<id>] "<why>"` | Marks a task blocked and tells the lead why. |
| `teamctl tasks [<role>\|--all] [--status <list>] [--json]` | Lists tasks; the default is your own team, not closed. |
| `teamctl show <id> [--json\|--report]` | Prints one task or a message thread; `--report` prints the stored report. |
| `teamctl ledger` | Prints the team's table: open tasks, recent done tasks and decisions. |
| `teamctl decide "<text>"\|--list\|--drop <n>` | Records a dated decision that outlives a compaction (300 characters at most). |
| `teamctl note <id> "<text>"` | Adds a durable note to a task; notifies nobody. |
| `teamctl reopen <id> "<why>"` (lead) | Sends a closed task back, with the reason noted. |
| `teamctl close <id> -r "<reason>" [--failed]` (lead) | Closes or rejects any task of this team. |
| `teamctl rotate <role> [--reason <text>] [--now]` | Gives a worker a fresh conversation in the same worktree, with a hand-over file. |
| `teamctl checkpoint "<text>"\|--body-file <file>\|-\|--show [<role>]` | Saves where you left off, or prints a role's stored checkpoint. |
| `teamctl run -- <command> [args...]` | Runs a command and returns the head, tail and failure lines of long output, with its own exit code. |
| `teamctl remember "<fact>" [--key <slug>]` | Adds a shared team note shown to every agent at session start. |
| `teamctl memories [<query>] [--json]` | Searches shared team notes. |
| `teamctl forget <key>` | Removes one memory. |
| `teamctl store [native\|beads [--migrate]]` | Shows or switches the backend; `--migrate` moves a Beads project's open work to native. |

## Ending, deleting, checking

| Command | What it does |
|---------|--------------|
| `teamctl destroy [--worktrees] [--yes]` | Ends the team and keeps worktrees that still hold work; build output is swept and a finished lane whose work is in main is reclaimed. `--worktrees` also removes teammates that hold nothing. |
| `teamctl destroy --purge [--force] [--keep-transcripts] [--memory] [--yes]` | Deletes the whole team, once it is stopped (`teamctl destroy` first), and returns its disk space, after showing sizes and unmerged work and asking. |
| `teamctl metrics [--since <YYYY-MM-DD>] [--team <name>]` | Reports closed, accepted, reopened and blocked tasks, messages to the human and estimated tokens (native store only). |
| `teamctl doctor --prompts` | Reports prompt health of the project's instruction files. |
| `teamctl doctor [--probe]` | Reports billing and credential isolation; `--probe` asks each provider whether it accepts its key, billing nothing. |
| `teamctl models [--json] [--refresh]` | Shows what `fable`, `opus`, `sonnet` and `haiku` mean today and which model each agent runs. |
| `teamctl version` · `teamctl help` | Print the version and the command list. |

`teamctl destroy --purge` never touches your checkout, other branches, the store, other teams or the lead's own conversations. The lead's memory folder stays unless you pass `--memory`, which is yours alone.

## Tab completion

After `./install.sh`, a new zsh terminal completes `teamctl`: commands with short descriptions, the options of each command, and values teamctl knows (roles, teams, models, policy keys and their choices, layouts, approval ids and local branch names).

```bash
teamctl <Tab>                 # the commands
teamctl restart <Tab>         # the roles of your team
teamctl spawn x <Tab>         # the models, with their labels
teamctl --team <Tab>          # the teams of this project
teamctl policy <Tab>          # the policy keys
```

To try it without `install.sh`, run `source <(teamctl completion zsh)`. In bash, run `eval "$(teamctl completion bash)"`. If Tab offers nothing, see [Troubleshooting Wolfmux](/wiki/troubleshooting/).

## Claude Code slash commands

`./install.sh` puts a slash command into `~/.claude/commands/` for the `teamctl` commands you run by hand, so they work in every project.

```text
/teamctl <args>         passthrough: runs teamctl $ARGUMENTS and prints the output
/team-status [--team X] /team-teams  /team-dashboard  /team-inbox  /team-approvals
/team-models [--refresh]
/team-nudge <role> [--team X]
/team-spawn <role> <model> [...]
/team-prune [--dry-run]           asks before running without --dry-run
/team-destroy <team>              shows teamctl teams, asks, then stops the team and runs --purge --yes
```

A file already up to date is left alone, and a file you wrote under the same name is never touched. Skip the step with `./install.sh --no-claude-commands`.

## Related pages

- [Quick start: your first AI team](/wiki/quick-start/)
- [The delivery loop](/wiki/delivery-loop/)
- [The CTO team](/wiki/cto-team/)
- [Disk cleanup](/wiki/disk-cleanup/)
- [Mail, tasks and memory](/wiki/mail-tasks-and-memory/)
- [Teams and worktrees](/wiki/teams-and-worktrees/)
- [Full usage guide](/docs/usage/)

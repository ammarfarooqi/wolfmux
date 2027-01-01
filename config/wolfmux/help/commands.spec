# The one source of every command's help (lib/helpspec.sh reads it). Lines: command:, usage:, summary:,
# option: "<flag>[, <flag>] [<value>] | description", text:. Every flag in a usage line has an option: line
# and the reverse (tests/helpcmd.sh checks it).
# Help is answered before --team and --project are checked, by design: a wrong --team with --help
# still prints the help, exit 0.

command: start
usage: teamctl start [<model>] [--no-attach|-d] [--continue] [--resume <session-id>] [--handover <bead-id>] [--handover-file <path>] [--ticket <KEY>] [--init-beads|--skip-beads] [--lead-permissions skip|ask] [--worker-permissions skip|lead|ask] [--worker-spawn on|off]
summary: start this project's team and its lead pane
option: --no-attach, -d | start the team without attaching your terminal
option: --continue | reopen this agent's own conversation (its stored id)
option: --handover <bead-id> | the new lead starts by reading it
option: --handover-file <path> | a new team only: the file becomes a message from you to its lead, which starts by reading it
option: --ticket <KEY> | the ticket key for the branch name
option: --init-beads | set up Beads in this project
option: --skip-beads | do not set up Beads
option: --lead-permissions skip|ask | skip: the lead runs without asking; ask: it asks you first
option: --worker-permissions skip|lead|ask | skip: workers run without prompts; lead: the lead decides each request; ask: you do
option: --worker-spawn on|off | on: a worker may spawn helpers; off: only the lead does
option: --resume <session-id> | reopen the conversation you name

command: spawn
usage: teamctl spawn <role> [<model>] [--about "<one plain line>"] [--why <reason>] [--base <ref>] [--branch <name>] [--ticket <KEY>] [--repo <path> | --from-worktree <role>] [--no-kickoff] [--resume <session-id>] [--link-node-modules]
summary: add a teammate in its own worktree
option: --about "<one plain line>" | what the agent is for, up to 120 characters, shown in Map
option: --why <reason> | record the reason for a manual model exception
option: --base <ref> | the base to branch from
option: --from-worktree <role> | reuse a stopped worker's built worktree
option: --branch <name> | that exact branch name
option: --ticket <KEY> | the ticket key for the branch name
option: --repo <path> | work in another git repository
option: --no-kickoff | do not send the first prompt
option: --resume <session-id> | reopen the conversation you name
option: --link-node-modules | share the repository's node_modules instead of installing one
text: Descriptions cannot start with -- or be exactly -T.

command: about
usage: teamctl about <role> "<one plain line>"
summary: set or change an agent's description in Map
text: The team's lead or the human can update a running or parked agent.
text: Give one plain line of up to 120 characters without control characters.
text: The description goes immediately after the role. It cannot start with -- or be exactly -T.

command: stop
usage: teamctl stop <role>
summary: close a pane; worktree, branch and record stay
text: close the pane; worktree, branch and record stay — unless the
text: lane's work is all in main, then it is reclaimed (see Disk)

command: remove
usage: teamctl remove <role>... [--force] [--yes|-y]
summary: take stopped workers off the books
option: --force | discard work that is nowhere else
option: --yes, -y | do not ask first
text: take a stopped worker off the books (worktree, branch,
text: record); --force discards work that is nowhere else

command: restart
usage: teamctl restart <role> [--why <reason>] [--continue] [--resume <session-id>] [--model <model>] [--adopt <session-id>] | --auth-failed [--team <name>]
summary: run an agent again, fresh or with --continue
option: --why <reason> | record the reason for a manual model exception
option: --continue | reopen this agent's own conversation (its stored id)
option: --resume <session-id> | reopen the conversation you name
option: --model <model> | record and use this model
option: --adopt <session-id> | Codex only: record the conversation this agent is in now; nothing is restarted (give it alone)
option: --auth-failed | after codex login: restart every auth-failed agent of the team, each on --continue (stands alone, no role)
option: --team <name> | with --auth-failed: that team only (the global --team also works)
text: its own conversation, or the one you name;
text: on its recorded model, or the one --model records
text: (ids: teamctl status --json | jq -r '.agents[].session_id')

command: model
usage: teamctl model <role> <model> [--why <reason>] [--now]
summary: what an agent starts on next; --now switches it when safe
option: --why <reason> | record the reason for a manual model exception
option: --now | do not wait for the turn to end
text: what <role> starts on from its next start, restart or restore.
text: --now: switch it at once by a resume-restart (same conversation),
text: only when it is between turns and nobody is at its pane; otherwise
text: recorded only. A /model typed into a pane is adopted as its record
text: too, but writes ~/.claude/settings.json for every new session
text: --ticket: the team's default ticket key, for a branch template that asks for one

command: destroy
usage: teamctl destroy [--worktrees] [--purge [--force] [--keep-transcripts] [--memory]] [--yes|-y]
summary: end the team; --purge deletes it from disk
option: --worktrees | also remove workers that hold nothing
option: --purge | delete a stopped team: worktrees, branches, records, transcripts
option: --force | with --purge: delete even uncommitted or unmerged work
option: --keep-transcripts | with --purge: keep the conversation transcripts
option: --memory | with --purge: also the lead's memory folder (yours alone; you type the team's name)
option: --yes, -y | do not ask first
text: end the team. A worker whose work is all in main goes with it
text: (policy auto-reclaim), every other worktree and branch stays;
text: --worktrees also removes workers that hold nothing

command: prune
usage: teamctl prune [--all-teams] [--dry-run] [--keep-node-modules]
summary: take the build output of every parked lane of the team
option: --dry-run | report what it would free, delete nothing
option: --keep-node-modules | take the build caches only
option: --all-teams | every team of every project on this machine (yours alone to run)
text: take the build output of every PARKED lane of
text: the team: node_modules, .next, dist, .turbo, build,
text: coverage and the cache directories. Running lanes and
text: anything git tracks are never touched; a lane that holds
text: other uncommitted files is skipped and named.
text: --dry-run reports and deletes nothing (anyone may run it)
text: --keep-node-modules takes the build caches only
text: --all-teams every team of every project on this machine,
text: with a total per team and one for the machine. Yours alone
text: to run, from your own terminal: a lead gets exit 77

command: reclaim
usage: teamctl reclaim [--all-teams] [--dry-run]
summary: take every finished parked lane off the books: worktree, branch, record
option: --dry-run | report what it would free, delete nothing
option: --all-teams | every team of every project on this machine (yours alone to run)
text: take every FINISHED parked lane of the team off the books:
text: worktree, branch and record. A lane goes only when its task
text: is closed in the task store, its branch's content is in main or the
text: integration branch (merged, cherry-picked or squashed),
text: nothing is uncommitted or stashed, and gh shows no open PR.
text: A check that cannot be answered keeps the lane. Parking a
text: lane (stop, destroy) does this by itself (policy
text: auto-reclaim, on by default), for every parked lane.
text: --dry-run says what would go and what holds the rest
text: (anyone may run it)
text: --all-teams every team of every project on this machine.
text: Yours alone to run: a lead gets exit 77

command: finish
usage: teamctl finish [--dry-run]
summary: the team is done: take every finished lane, then the team itself
option: --dry-run | report what it would free, delete nothing
text: (the lead, or you) the team is DONE: park every lane, take every lane that
text: passes the reclaim gates, and when no lane is left and no task of the team
text: is open, take the team too: records, state directory, session. Something
text: still holding it: the session ends, the team stays, teamctl teams says why,
text: and teamctl reclaim --all-teams finishes it once nothing holds it. Only
text: finish ever takes a team: a lead that stopped, crashed or was destroyed
text: never counts. Transcripts are never deleted. --dry-run: anyone may look

command: restore
usage: teamctl restore [--dry-run|-n] [--yes|-y] [--no-tabs]
summary: bring back running teams and their tabs after a reboot
option: --dry-run, -n | report what it would free, delete nothing
option: --yes, -y | do not ask before restoring
option: --no-tabs | do not reopen iTerm2 tabs
text: after a reboot: bring back the leads that were running, one at a time,
text: then their iTerm2 tabs. Skips deliberate stops. Enter confirms once;
text: --yes skips the question, --no-tabs skips tabs. Anyone may --dry-run;
text: otherwise the human, or the orphan steward for human-founded teams.

command: keep
usage: teamctl keep [<role> [on|off]]
summary: never sweep or reclaim that lane automatically
text: never sweep or reclaim that lane automatically (an expensive
text: checkout: a long install, a seeded database; a worker you
text: mean to restart). With no role: what is protected now.
text: teamctl prune and teamctl reclaim honour it too

command: bar
usage: teamctl bar [--explain]
summary: the status-bar line, and --explain names every field of it
option: --explain | a legend naming every field of the status bar
text: the one line tmux shows in status-right, and with --explain
text: a legend naming every field of it (teams run idle load mem
text: disk held). A terminal has no hover, so this is the legend

command: heavy
usage: teamctl heavy [--timeout <seconds>] [--quiet] <command>...
summary: run it holding the machine's heavy lock
option: --timeout <seconds> | give up waiting for the heavy lock (exit 75)
option: --quiet | say nothing about waiting
text: run it holding the machine's heavy lock, so nothing else
text: heavy runs beside it and no lane is swept while it does.
text: Returns the COMMAND's exit status, and says what it waited
text: for. --timeout gives up after that many seconds (exit 75)
text: instead of waiting; --quiet says nothing about waiting.
text: Use this rather than lockf by hand: bare 'lockf' DELETES
text: the lock file when the command ends, and the lock lives on
text: the inode, so one holder without -k silently disables the
text: lock for every team at once

command: nudge
usage: teamctl nudge <role>|--all [--id <bead-id>] [--quiet|-q]
summary: one fixed notification line in a pane
option: --quiet, -q | nobody to notify is not an error
option: --all | every agent of the team
option: --id <bead-id> | the bead this is about
text: one fixed notification line in a pane
text: (--quiet: nobody to notify is not an error; the Beads hook uses it)
text: If typing stays deferred, use teamctl inbox to see the filed notice.

command: inbox, notices
usage: teamctl inbox [<role>] [--all] [--json] [--keep]
summary: the pane notices filed for an agent (alias: notices)
option: --all | every role of the team
option: --json | print it as JSON
option: --keep | leave the notices marked new
text: 
text: for debugging: the PANE notices filed for a
text: role (default: the lead), newest last. Not
text: your messages, and not counted on the status
text: bar. --all: every role of the team.
text: --keep: leave them marked new

command: policy
usage: teamctl policy [<key> [<value>]]
summary: show or set what the team may do (permissions, spawning, isolation)
text: model-routing <class>=<model>,<model>;... | default · model-guard refuse|warn|off
text: lead-permissions · worker-permissions · browser-writes ask|allow
text: (DEFAULT ask; allow writes a Chrome-write ALLOW rule into every agent's
text: settings) · worker-spawn ·
text: worker-isolation (the worktree guard) · worker-context full|trim|lean
text: (what of ~/.claude a worker's conversation starts with; default trim) ·
text: lead-context full|trim (the same reductions for the lead; default full) ·
text: context-exclude '<glob>'...|none (instruction files a trimmed agent
text: does not load; teamctl doctor suggests one) ·
text: check-path <folder>:...|none (for the whole project: folders searched after
text: the fixed PATH of every contract check, e.g. nvm's node; the lead sets it) ·
text: lead-teams (may the lead found teams) ·
text: disk-guard refuse|warn|off · disk-min-gb <number> · link-node-modules on|off
text: auto-prune on|off (sweep a lane's build output as soon as it is parked)
text: auto-reclaim on|off (take a parked lane off the books once its work is all in main)
text: output-offload on|off (a long Bash output goes to a log; the agent sees its head,
text: tail, failure lines and the path; default on)
text: branch-template (how this team names workers' branches: {team} {role} {ts} {ticket})
text: human-pane-typing off|idle (type a notice into a pane you are watching?
text: default off = never; idle = once it is quiet. Yours alone: an agent gets 77)
text: lead-wake unwatched|off (may an idle lead wake itself for a notice while
text: you are not using its pane? default unwatched. Yours alone: 77)
text: orphan-steward <team>|off (for the whole project: whose lead may restart or
text: stop a team you founded while its lead is not running. Yours alone: 77)
text: lead-model <model>|default (for the whole project: what a NEW lead starts
text: on; default opus. Yours alone: 77)
text: team-memory <team>|off (for the whole project: the one team whose lead keeps
text: a private memory folder; teamctl memory below. Yours alone to turn on: 77)
text: restore-on-limit report|<model> (default report: name a model to restart
text: a restored lead on it when its transcript reports a usage limit)
text: lead-rotation off|auto (replace a full lead conversation; default off)
text: context-budget <tokens> (default 150000) · reader-model off|<Claude
text: model> (a cheaper model reads long output; default off)
text: task-contract off|warn|require · review-gate off|on · task-context
text: off|on (contracts, the review step, a task's fresh claim; default off)
text: clocks off|on (native wait clocks and ask; default off)
text: autonomy ask|proceed (human only; default ask)
text: stop-gate off|workers|all (a turn does not end without done, blocked
text: or ask; default off) · memory-tidy off|daily (default off)
text: teamctl policy preset <name> sets several of these at once

command: memory
usage: teamctl memory [status | enable <team> | disable | adopt <team> | path | check]
summary: team memory: status, enable <team>, disable, adopt <team>, path, check
text: anyone: which team has it, the folder's sizes, the MEMORY.md index against
text: its 25,000-byte cap, and whether the running lead was started with it. The
text: folder's path and the lead's conversation id: only to you or that lead

command: layout
usage: teamctl layout [lead-left|lead-top|tiled]
summary: how the panes are arranged (lead-left, lead-top, tiled)
text: how the panes are arranged (default: lead-left)

command: config
usage: teamctl config list [--json] | get <name> [--json] | set <name> <value> | unset <name>
summary: read and change the settings of this machine (~/.config/wolfmux/config)
option: --json | the same as JSON, with what each setting accepts and when a change counts
text: list and get are for anyone. set and unset are yours alone, for every setting.
text: A value is checked before it is written, and never run. Comments and other lines stay as they are.
text: An environment variable of the same name wins over the file; list says so.
text: unset puts a setting back to its default. Provider keys are not settings: they stay in the Keychain.

command: approvals
usage: teamctl approvals [--all]
summary: workers' permission requests waiting for the lead
option: --all | also the decided ones
text: workers' permission requests (worker-permissions=lead)

command: approve
usage: teamctl approve <id>...|--all
summary: allow a worker's permission request
option: --all | approve every pending request
text: teamctl deny <id> "<reason>"

command: deny
usage: teamctl deny <id> "<reason>"
summary: refuse it, with a reason the worker reads

command: status, workers
usage: teamctl status [--json]
summary: process + worktree state per role (alias: workers)
option: --json | print it as JSON
text: process + worktree state per role, team by team;
text: CONTEXT: used/limit and the share: what each agent's conversation holds against
text: the limit its CLI compacts at (its window minus 33,000); a worker's window is
text: first request + kept + 33,000 + WOLFMUX_CONTEXT_ROOM (ADR-0038).
text: A worker idle WOLFMUX_STALL_AFTER seconds (300) after a turn that ended on an
text: API error, with a task in progress, is told to the lead once (also by the
text: lead's own hooks); "stalled" lines under the table

command: teams
usage: teamctl teams [--json]
summary: the short list of this project's teams
option: --json | print it as JSON
text: the short list: state (running or orphaned), lead, agents, disk and founder per team

command: dashboard
usage: teamctl dashboard [--json] [--once] [--interval <seconds>] [--full] [--socket <path>] [--no-tick]
summary: every team on this machine, across every project (prefix O opens it)
option: --json | print it as JSON
option: --once | print once and exit
option: --interval <seconds> | redraw every that many seconds (default 5)
option: --full | also read teams whose session is not live (slower)
option: --socket <path> | ask that tmux server instead of the default one
option: --no-tick | skip delivery clocks and login probes
text: EVERY team on this machine, across every project, in one read-only view:
text: per agent its state, the cpu and memory of its process tree, context use and
text: when its transcript was last written; per team its totals, state and cached
text: lane disk; the machine's load, memory and free disk at the foot.
text: prefix O opens it in a popup (q closes it). --once prints it and exits,
text: --interval sets the redraw (default 5 s), --full reads context and the
text: transcript time for teams whose session is not live too (slower).
text: --socket asks that tmux server instead of the default one (the key binding
text: hands its own #{socket_path} over; the socket is never guessed).
text: It never runs du: lane totals are what teamctl teams left behind, and the
text: view says so when the number is stale.

command: map
usage: teamctl map [--port <number>] [--no-open] | teamctl map --stop | teamctl map confirm [--once] | teamctl map terminal | teamctl map touch log|key
summary: open the local read-only 3D map of teams and agents
option: --port <number> | listen on this loopback port (default: choose a free port)
option: --no-open | print the address without opening the default browser
option: --stop | stop the map for this Wolfmux data folder
option: --once | with confirm: end after one list
text: Watch the teams and agents on this machine in your browser.
text: Press prefix W in tmux to open the map in your browser and reuse a running map.
text: A map started by the key closes after 12 hours without an API request.
text: A new map started from the command line runs in the foreground. Press Ctrl-C
text: to stop it, or run teamctl map --stop from another terminal.
text: While the Mac app is serving the map, the command says so and exits with 3.
text: The address holds an access key for this run. Open the full address, and do
text: not share it.
text: On other systems than macOS, or with BROWSER set, the command line prints the
text: address for you to open. The key stays out of the process list.
text: The map makes no change to store content (SQLite may leave -wal and -shm files
text: or change their time stamp).
text: teamctl map confirm runs a list of commands that you ticked on the map, or
text: sends the answers that you wrote there to open questions. It
text: waits for a list, shows every command in full, and asks for one word. Nothing
text: runs without the word. Only you can run it, from your own terminal window
text: outside tmux (exit 77 otherwise). A list is good for 10 minutes, and once.
text: teamctl map terminal asks for the code that the map shows, and lets that one
text: browser tab open live terminals on agents' panes. Only you can run it, as
text: above. It ends after 30 minutes without a typed key, after 8 hours, when the
text: Mac sleeps, when the map ends, and with Lock on the map.
text: The Mac app sets up a Touch ID key (Settings, Safety, Touch ID), so that one touch
text: on the sensor confirms one answer list or one change of a setting. teamctl map
text: touch key shows that key; teamctl map touch log shows what it confirmed.

command: setting
usage: teamctl setting touch ask <team|project|owner> <name> <value>|--unset | teamctl setting touch ask preset <delivery|classic> | teamctl setting touch ask agent <role> <model> <next|now> | teamctl setting touch ask key <add|replace> <provider> <sum> | teamctl setting touch ask key remove <provider> | teamctl setting touch answer <id> | teamctl setting touch log
summary: the Mac app's way to change one setting with one touch on the sensor
option: --unset | with ask owner: take the value away, so that the default counts again
text: The settings window of the Mac app runs this. ask prints the change as you see
text: it and changes nothing. answer reads the signature on standard input, checks it
text: with the key that you set up in the Mac app, and makes that one
text: change: nothing in its arguments can choose another one. An agent cannot run ask
text: or answer (exit 77). log lists every change that was made this way.
text: ask key is for the key of a provider in your login Keychain. It takes a sum over
text: the key, never the key. answer reads the key after the signature, on standard
text: input only, and stores it only when it is the one that the sum was made of.
text: In your own terminal, use teamctl policy, teamctl config and teamctl model.

command: panes
usage: teamctl panes
summary: what tmux reports per pane
text: what tmux reports per pane

command: capture
usage: teamctl capture <role> [-n|--lines <count>] [--all]
summary: recent terminal output
option: --lines, -n <count> | how many lines
option: --all | the full scrollback
text: recent terminal output

command: log
usage: teamctl log <role>
summary: full scrollback (capture --all under another name)
text: full scrollback

command: history
usage: teamctl history [<role>] [--list] [--pager] [<n>|<session-id>]
summary: the earlier conversations of a rotated lead, as plain text
option: --list | the saved swaps: number, conversation, time, tokens, size
option: --pager | show it in a pager at its end (what prefix H opens; q closes)
text: Read only: marks no mail read and changes nothing. <n> is the n-th newest swap (1, the default, is the last one). The newest 30 swaps are kept, none older than 30 days, and the newest 3 never go. When the transcript is gone, the pane as it was saved is shown.

command: focus
usage: teamctl focus <role>
summary: focus a pane

command: attach, open
usage: teamctl attach
summary: attach your terminal to the team (alias: open)
text: teamctl focus <role>

command: worktrees
usage: teamctl worktrees
summary: list the team's worktrees

command: diff
usage: teamctl diff <role> [--stat|--names|--commits|--working]
summary: a worker's branch against its base
option: --stat | diffstat only
option: --names | names of changed files only
option: --commits | list commits only
option: --working | include uncommitted changes

command: doctor
usage: teamctl doctor [--probe | --prompts]
summary: provider and billing isolation report; --probe checks a key, --prompts the instruction files
option: --probe | ask each provider whether its endpoint accepts the key
option: --prompts | prompt health of the instruction files (report only)
text: prompt health of this project's instruction files (report only);
text: not together with --probe

command: metrics
usage: teamctl metrics [--since <YYYY-MM-DD>] [--team <name>]
summary: what happened to tasks and messages (native store only)
option: --since <YYYY-MM-DD> | count from that day
option: --team <name> | count that team only (the global --team also works)
text: what happened to tasks and messages: closed, accepted,
text: reopened, blocked time, messages to the human, tokens (an estimate).
text: Native store only; the numbers start at the upgrade to 1.28.0

command: models
usage: teamctl models [--json] [--refresh]
summary: what fable, opus, sonnet, haiku mean today, and who runs an older one
option: --json | print it as JSON
option: --refresh | ask again now (one tiny call per alias)
text: what fable, opus, sonnet and haiku mean today: alias, model id, label and
text: where the id came from (config pin, today's probe, built-in id), then
text: the model each running agent started on and whether a newer one exists.
text: WOLFMUX_MODEL_POLICY=latest (default) asks Claude Code at most once a day
text: per alias, when an agent starts; pinned keeps the built-in ids.
text: --refresh asks again now (one tiny call per alias, on your subscription)

command: completion
usage: teamctl completion <zsh|bash>
summary: print the tab-completion script of that shell
text: print the tab-completion script of that shell, so
text: source <(teamctl completion zsh) works, and in bash
text: eval "$(teamctl completion bash)"; install.sh
text: wires it into ~/.zshrc (then: teamctl <Tab>)

command: store
usage: teamctl store [native|beads [--migrate]]
summary: show, or switch, which backend holds tasks, mail and shared team notes
option: --migrate | with native|beads: bring the existing tasks, mail and notes along
text: which backend this project's tasks, mail
text: and memory live in; no argument shows it

command: send
usage: teamctl send <role>|<team>.<role>|human|--all "<subject>" ["<body>"] [--body-file <file>|-] [--re <bead-id>]
summary: message an agent
text: The recipient can read stored messages with teamctl mail while a pane notice waits.
option: --all | send to every agent
option: --body-file <file> | read the body from it (- for stdin)
option: --re <bead-id> | this message replies to it

command: ask
usage: teamctl ask <to> "<question>" [--card-file <json-path> | --default "<fallback>" --within <minutes>] [--task <id>] | teamctl ask --withdraw <m-id> "<reason>"
summary: file a question or withdraw one you asked
option: --card-file <json-path> | required for human recipients; supply a verb-led action, why, context and original note
option: --default "<fallback>" | fallback for an ask to a team
option: --within <minutes> | time limit for an ask to a team
option: --task <id> | the task it is about
option: --withdraw <m-id> "<reason>" | close your own open question and stop its clock
text: For a timed human request, put deadline_at and fallback in the card.
text: Example: teamctl ask human "Test email" --card-file request.json
text: The original question and your reason remain in teamctl show <m-id>.

command: cto
usage: teamctl cto <start|grant|revoke|request|projects|ledger|digest|page|tidy|attach> [<arguments>]
summary: start, grant, revoke, request, projects, ledger, digest, page, tidy, attach: the CTO team
text: yours alone: create the CTO team once, or bring it back

command: mail
usage: teamctl mail [<role>] [--peek] [--json] | teamctl mail --wait [<wait options>]
summary: unread mail and open tasks, with their bodies
option: --peek | do not mark messages read
option: --json | print it as JSON
option: --wait | the same as teamctl wait
text: unread mail + open tasks; marks messages
text: read for you, unless --peek. Your own
text: mail only; a lead may look at its own
text: team's roles (read-only), the human at all

command: wait
usage: teamctl wait [--from <addr>]... [--count <n>] [--timeout <dur>]
summary: wait for new mail; print its headers and exit
option: --from <addr> | only mail from this sender (repeatable)
option: --count <n> | wait for this many messages (default 1); fewer by the timeout exits 124, after the headers of those that came
option: --timeout <dur> | 30s, 10m or 1h; at most 60m (default 10m)
text: your own mail only; prints id, sender and
text: subject, marks nothing read. The body
text: still comes once, by the normal hook.
text: exit 0 new mail, 124 timeout, 64 usage,
text: 69 the store could not be read

command: task
usage: teamctl task <role> "<title>" [-d "<text>"|--body-file <file>|-] [-p <0-4>] [--after <bead-id>]... [--spawn [<model>]] [--class mechanical|code|review|writing|security|reading|design] [--review-of <id>] [--why <reason>] [--parent <id>] [--done "<text>"]... [--check "<command>"]... [--evidence "<text>"] [--authority act|propose|human] [--review-within <minutes>] [--rounds <n>] [--budget-tokens <n>]
summary: assign work
option: -d "<text>" | the body, inline
option: -p <0-4> | the task's priority (default 2)
option: --after <bead-id> | this task waits on it
option: --body-file <file> | read the body from it (- for stdin)
option: --spawn [<model>] | start a new lane if the role is not on record; restart a parked lane
option: --class <class> | classify and route this task
option: --review-of <id> | link a review to a same-team security task
option: --why <reason> | record a model route exception for a new or running worker
option: --done "<text>" | a done-when line (repeatable)
option: --check "<command>" | a check that must exit 0 (repeatable)
option: --evidence "<text>" | what proves it is done
option: --authority act|propose|human | who decides
option: --review-within <minutes> | the review is due in that time
option: --rounds <n> | allow that many review rounds
option: --budget-tokens <n> | token budget for the task
option: --parent <id> | link this task to a parent task
text: with policy task-contract warn|require, a contract: [--done "<s>"]... [--check "<cmd>"]... [--evidence "<s>"]
text: [--authority act|propose|human] [--review-within <minutes>] [--rounds <n>] [--budget-tokens <n>]

command: claim
usage: teamctl claim [<id>]
summary: claim your only open task, or the one you name
text: the caller's only open task, if none is named

command: done
usage: teamctl done [--task <id> | <id>] "<summary>" [--tests "<cmd: result>"] [--body-file <file>] [--allow-dirty] [--reviewed <sha>]
summary: close a task and report it
option: --task <id> | the task to close (same as giving the id; not both)
option: --tests | "<command: result>"
option: --body-file <file> | read the body from it (- for stdin)
option: --allow-dirty | report although the worktree has uncommitted changes
option: --reviewed <sha> | attest the full 40-character build SHA for the linked security review round

command: blocked
usage: teamctl blocked [--task <id> | <id>] "<why>"
summary: mark a task blocked
option: --task <id> | the task to mark (same as giving the id; not both)
text: marks it blocked, tells the lead

command: unblock
usage: teamctl unblock [--task <id> | <id>] ["<why>"]
summary: clear a blocked task back to in_progress
option: --task <id> | the task to clear (same as giving the id; not both)
text: the task's assignee or the lead; anyone else is refused (77). A task that is not blocked is refused (64). One word alone is the task id when it names a task, else the why; with --task it is always the why. The other side gets one message.

command: tasks
usage: teamctl tasks [<role>|--all] [--status <list>] [--json]
summary: a list of tasks
option: --all | every role's tasks
option: --status <list> | statuses to include
option: --json | print it as JSON
text: default status: open,in_progress,blocked

command: show
usage: teamctl show <id> [--json] [--report]
summary: one task or message, with its thread
option: --json | print it as JSON
option: --report | the whole report teamctl done stored
text: one task (body, notes, blockers), or a message with its thread

command: note
usage: teamctl note <id> "<text>"
summary: a durable note on a task
text: a durable note on a task; notifies nobody

command: reopen
usage: teamctl reopen <id> "<why>" [--rounds <n>]
summary: (lead) send a closed task back
option: --rounds <n> | allow that many review rounds
text: review-gate on a reviewed task's round counts (--rounds raises the cap)

command: close
usage: teamctl close <id> -r "<reason>" [--failed]
summary: (lead) close or reject a task
option: -r "<reason>" | why it is closed (needed)
option: --failed | mark the task failed, not done
text: close or reject any task of this team

command: verify
usage: teamctl verify <id>
summary: run a reviewed task's checks on a clean copy
text: review-gate on: run the task's checks on a clean copy of the reported commit

command: accept
usage: teamctl accept <id> [--override "<reason>"]
summary: (lead) close a reviewed task after a passing verify
option: --override "<reason>" | accept although verify did not pass

command: contract
usage: teamctl contract <id> [--done "<text>"]... [--check "<command>"]... [--evidence "<text>"] [--authority act|propose|human] [--review-within <minutes>] [--rounds <n>] [--budget-tokens <n>]
summary: (lead) change or print a task's contract
option: --done "<text>" | a done-when line (repeatable)
option: --check "<command>" | a check that must exit 0 (repeatable)
option: --evidence "<text>" | what proves it is done
option: --authority act|propose|human | who decides
option: --review-within <minutes> | the review is due in that time
option: --rounds <n> | allow that many review rounds
option: --budget-tokens <n> | token budget for the task

command: ledger
usage: teamctl ledger
summary: open work, recent reports, decisions: what the lead gets back after a compaction
text: open work, what was done lately, the decisions (at most 4000
text: characters); the lead gets it back after a compaction

command: decide
usage: teamctl decide "<text>" | --list | --drop <n>
summary: (lead) record a decision that outlives a compaction
option: --list | list the decisions
option: --drop <n> | drop decision number n
text: a decision that must outlive a compaction (300 characters, 30 kept)

command: checkpoint
usage: teamctl checkpoint "<text>"|--body-file <file>|-|--show [<role>]
summary: save where you left off
option: --body-file <file> | read the body from it (- for stdin)
option: --show [<role>] | print a role's stored checkpoint
text: save, or print a role's
text: stored checkpoint

command: rotate
usage: teamctl rotate <role> [--reason <text>] [--now]
summary: a fresh conversation with a hand-over
option: --reason <text> | why
option: --now | do not wait for the turn to end
text: a worker's fresh conversation in the same worktree and branch,
text: with a hand-over wolfmux writes (run/<role>/memory/handover.md);
text: waits for its turn end up to WOLFMUX_ROTATE_WAIT s (--now: not).
text: A worker may rotate itself. Policy worker-rotation (ADR-0039)

command: run
usage: teamctl run -- <command> [args...]
summary: a long output to a log, you get the short form
text: runs it; a long output goes to a log and you get its head, tail,
text: failure lines and the path (Codex agents; Claude agents get this by hook)

command: remember
usage: teamctl remember "<fact>" [--key <slug>]
summary: add to the shared team notes
option: --key <slug> | this note's key (shared team notes)
text: a shared team note, any agent; default key: a slug of the text

command: memories
usage: teamctl memories [<query>] [--json]
summary: search the shared team notes
option: --json | print it as JSON
text: search the shared team notes

command: forget
usage: teamctl forget <key>
summary: remove one shared team note

command: help
usage: teamctl help [<command> [<sub-command>]]
summary: the full help, or the help of one command
text: teamctl <command> --help and teamctl help <command> print the same text: only that command.
text: Sub-commands too: teamctl help cto grant. -h is --help.

command: version
usage: teamctl version
summary: the version line
text: also --version and -V

command: cto start
usage: teamctl cto start [<model>]
summary: create the CTO team once, or bring it back (yours alone)

command: cto grant
usage: teamctl cto grant <path>|--all [--preset <name>] [--reseal]
summary: let the CTO team manage a project (yours alone)
option: --all | every known project
option: --preset <name> | apply a policy preset to it (delivery)
option: --reseal | re-seal the registry after a broken read

command: cto revoke
usage: teamctl cto revoke [--force] <path>|<name>
summary: take a project back from the CTO team (yours alone)
option: --force | break the CTO registry lock (human only)

command: cto request
usage: teamctl cto request <path> "<why>"
summary: the CTO lead asks you for a project

command: cto projects
usage: teamctl cto projects [--json]
summary: granted projects, one line per team
option: --json | print it as JSON

command: cto ledger
usage: teamctl cto ledger
summary: the CTO team's ledger across granted projects

command: cto digest
usage: teamctl cto digest [--send] [--since <time>]
summary: the digest of granted projects
option: --send | send it (only cto.comms or the human; without it you can read it)
option: --since <YYYY-MM-DDTHH:MM:SSZ> | count from that time

command: cto page
usage: teamctl cto page <name> [--set <file>] [--find <words>]
summary: a project's memory page
option: --set <file> | replace the page with that file
option: --find <words> | search the pages

command: cto tidy
usage: teamctl cto tidy [--dry-run]
summary: the tidy pass over the CTO memory
option: --dry-run | report only

command: cto attach
usage: teamctl cto attach
summary: the CTO team's session, from any folder (none: it says so)

command: policy lead-permissions
usage: teamctl policy lead-permissions [skip|ask]
summary: what the lead's conversation may do without asking

command: policy worker-permissions
usage: teamctl policy worker-permissions [skip|lead|ask]
summary: skip: workers run without prompts; lead: the lead decides each request; ask: the human

command: policy browser-writes
usage: teamctl policy browser-writes [ask|allow]
summary: default ask; allow writes a Chrome-write ALLOW rule into every agent's settings

command: policy worker-spawn
usage: teamctl policy worker-spawn [on|off]
summary: may a worker spawn helpers

command: policy worker-isolation
usage: teamctl policy worker-isolation [on|off]
summary: the worktree guard: a worker stays in its own worktree

command: policy worker-context
usage: teamctl policy worker-context [full|trim|lean]
summary: what of ~/.claude a worker's conversation starts with (default trim)

command: policy lead-context
usage: teamctl policy lead-context [full|trim]
summary: the same reductions for the lead (default full)

command: policy context-exclude
usage: teamctl policy context-exclude ['<glob>'...|none]
summary: instruction files a trimmed agent does not load; teamctl doctor suggests one

command: policy check-path
usage: teamctl policy check-path [<folder>:...|none]
summary: folders searched after the fixed PATH of every contract check of the project

command: policy lead-teams
usage: teamctl policy lead-teams [on|off]
summary: may the lead found teams

command: policy disk-guard
usage: teamctl policy disk-guard [refuse|warn|off]
summary: what a spawn does when free disk is under disk-min-gb

command: policy disk-min-gb
usage: teamctl policy disk-min-gb [<number>]
summary: free disk a spawn needs, in GB

command: policy link-node-modules
usage: teamctl policy link-node-modules [on|off]
summary: a new lane shares its repository's node_modules

command: policy auto-prune
usage: teamctl policy auto-prune [on|off]
summary: sweep a lane's build output as soon as it is parked

command: policy auto-reclaim
usage: teamctl policy auto-reclaim [on|off]
summary: take a parked lane off the books once its work is all in main

command: policy output-offload
usage: teamctl policy output-offload [on|off]
summary: a long Bash output goes to a log; the agent sees its head, tail, failure lines and the path (default on)

command: policy branch-template
usage: teamctl policy branch-template [<template>]
summary: how this team names workers' branches: {team} {role} {ts} {ticket}

command: policy human-pane-typing
usage: teamctl policy human-pane-typing [off|idle]
summary: type a notice into a pane you are watching? default off; idle = once it is quiet. Yours alone: an agent gets 77

command: policy mail-front
usage: teamctl policy mail-front [<role>|off]
summary: which teammate receives the mail other teams send this team's lead; a role of this team other than the lead, or off (default off: the lead gets it). Yours alone: 77

command: policy lead-wake
usage: teamctl policy lead-wake [unwatched|off]
summary: may an idle lead wake itself for a notice while you are not using its pane? default unwatched. Yours alone: 77

command: policy orphan-steward
usage: teamctl policy orphan-steward [<team>|off]
summary: for the whole project: whose lead may restart or stop a team you founded while its lead is not running. Yours alone: 77

command: policy lead-model
usage: teamctl policy lead-model [<model>|default]
summary: for the whole project: what a NEW lead starts on; default opus. Yours alone: 77

command: policy team-memory
usage: teamctl policy team-memory [<team>|off]
summary: for the whole project: the one team whose lead keeps a private memory folder. Yours alone to turn on: 77

command: policy restore-on-limit
usage: teamctl policy restore-on-limit [report|<model>]
summary: default report: name a model to restart a restored lead on it when its transcript reports a usage limit

command: policy worker-rotation
usage: teamctl policy worker-rotation [on|off]
summary: a worker may rotate itself (teamctl rotate; ADR-0039)

command: policy lead-rotation
usage: teamctl policy lead-rotation [off|auto]
summary: replace a full lead conversation; default off

command: policy context-budget
usage: teamctl policy context-budget [<tokens>]
summary: default 150000

command: policy reader-model
usage: teamctl policy reader-model [off|<model>]
summary: a cheaper Claude model reads long output; default off

command: policy task-contract
usage: teamctl policy task-contract [off|warn|require]
summary: tasks carry a contract; default off

command: policy review-gate
usage: teamctl policy review-gate [off|on]
summary: the review step: verify, then accept; default off

command: policy task-context
usage: teamctl policy task-context [off|on]
summary: a task's fresh claim; default off

command: policy clocks
usage: teamctl policy clocks [off|on]
summary: native wait clocks and ask; default off

command: policy autonomy
usage: teamctl policy autonomy [ask|proceed]
summary: human only; default ask

command: policy stop-gate
usage: teamctl policy stop-gate [off|workers|all]
summary: a turn does not end without done, blocked or ask; default off

command: policy memory-tidy
usage: teamctl policy memory-tidy [off|daily]
summary: default off

command: policy breaker-check
usage: teamctl policy breaker-check [off|on]
summary: warn the team lead when an agent reaches a runaway threshold (default off)
text: Change this through the signed team setting in Wolfmux Settings.
text: The policy command exits 77 for this key.

command: policy breaker-token-limit
usage: teamctl policy breaker-token-limit [<tokens>]
summary: default new-token limit per agent session (0 through 1000000000000)
text: The default is 0, which turns the token limit off.
text: Change this through the signed team setting in Wolfmux Settings.
text: The policy command exits 77 for this key.

command: policy breaker-agent-limits
usage: teamctl policy breaker-agent-limits [off|<role>=<limit>,...]
summary: override the team's new-token limit for individual agents (default off)
text: Use comma-separated role=limit pairs. A limit of 0 turns it off for that role.
text: Use off to clear all overrides. Change this through the signed team setting
text: in Wolfmux Settings. The policy command exits 77 for this key.

command: policy preset
usage: teamctl policy preset [delivery|classic]
summary: set the delivery keys at once, or back to classic

command: memory status
usage: teamctl memory [status]
summary: anyone: which team has team memory, the folder's sizes, the MEMORY.md index against its cap

command: memory enable
usage: teamctl memory enable <team>
summary: yours alone (77 for an agent): sets policy team-memory and creates the folder
text: An existing folder is kept. Refused for a team an agent founded: its lead would never get it.

command: memory adopt
usage: teamctl memory adopt <team>
summary: yours alone (77 for an agent): the team's founder becomes you; then enable may give its lead the memory

command: memory disable
usage: teamctl memory disable
summary: you, or that team's own lead: policy off. Nothing is deleted

command: memory path
usage: teamctl memory path
summary: the folder's path (exit 1 when off); yours or that team's own lead's (77 for anyone else)

command: memory check
usage: teamctl memory check
summary: the folder's own lint (mem check); yours or that team's own lead's (77 for anyone else)

command: policy model-routing
usage: teamctl policy model-routing <class>=<model>,<model>;...|default
summary: owner only, replaces all project routing overrides. design=astra enables automatic Astra staffing for design tasks

command: policy model-guard
usage: teamctl policy model-guard [refuse|warn|off]
summary: handle choices differing from the first locally available class model; default refuse

#!/bin/bash
# settings-table.sh — what the sheet of the Mac app says about each setting that the app can change. One line each:
#
#   <name>|<what it is>|<values that loosen it>|<what changes then>
#
# The text is fixed: it is chosen by name and direction and never holds a value. "*" stands for every
# value. A name without a line cannot be changed by touch (lib/settings-proof.sh), so a new
# option needs one line here. <P> stands for the name of a provider (WOLFMUX_KIMI_MODEL).

SETTINGS_TABLE='lead-permissions|How the lead asks before it runs a command|skip|The lead runs every command without asking you.
worker-permissions|How workers ask before they run a command|skip lead|Workers run commands without asking you: all of them, or those their lead allows.
worker-isolation|Workers stay inside their own folder|off|Workers can read and change files outside their own folder and branch.
worker-spawn|Workers may start helpers|on|Workers can start more agents by themselves, which uses more of your plan.
lead-teams|The lead may found more teams|on|The lead can found teams and start agents in them.
browser-writes|Agents may act in Chrome|allow|Agents click, type and send in Chrome without asking you.
autonomy|Agents make choices that can be undone|proceed|Agents make such choices without asking first.
orphan-steward|A team that looks after teams without a running lead|*|The lead of that team can restart the leads and stop the agents of teams you founded, while their lead is not running.
mail-front|A teammate who gets the mail of other teams|*|That teammate reads what other teams send to the lead of this team.
check-path|More folders whose programs a task check may run|*|Task checks run programs from these folders.
model-routing|The models for each kind of task|*|Which models work on your tasks, and how much of your plan they use, can change in every team of the project.
model-guard|A model other than the one for the task|warn off|Agents can start on a model that the task does not name.
lead-model|The model of new leads|*|New leads start on this model. It can use more of your plan.
reader-model|A cheaper model for reading helpers|*|The model of reading helpers changes. It can use more of your plan.
restore-on-limit|A lead at its usage limit after a restore|*|Wolfmux can move such a lead to another model without asking.
task-contract|A task must say when it is done|off warn|Tasks can be given without saying when they are done.
review-gate|Finished work waits for review|off|Work counts as done without checks and review.
stop-gate|A turn cannot end with a task left open|off workers|Agents that are not held can stop in the middle of a task.
clocks|Reminders for work that waits too long|*|Whether you and the leads are reminded of waiting work changes.
context-exclude|Instruction files that agents skip|*|Agents do not read the instruction files that match, your rules among them.
disk-guard|New agents and free disk space|warn off|New agents can start when the disk is almost full.
disk-min-gb|Free disk space that a new agent needs|*|A lower number lets new agents start with less free space.
link-node-modules|New folders share node_modules|on|An agent in its own folder can change packages that other folders use too.
auto-prune|Delete build output of finished agents|on|Wolfmux deletes build output of parked folders without asking.
auto-reclaim|Remove finished agents and their folders|on|Wolfmux removes parked agents and their folders without asking.
team-memory|The team whose lead has a private memory|*|That lead keeps notes that no other team can see. Turning it off deletes nothing.
lead-wake|An idle lead may wake itself|on unwatched|An idle lead can start a turn by itself, which uses your plan.
worker-context|How much of your Claude setup workers load|*|Workers load more or less of your rules and tools from their next start.
lead-context|How much of your Claude setup the lead loads|*|The lead loads more or less of your tools from its next start.
worker-rotation|A fresh conversation for a worker whose own is full|*|Whether a worker with a full conversation goes on in a fresh one changes.
lead-rotation|A fresh conversation for a lead whose own is full|*|Whether a lead with a full conversation goes on in a fresh one changes.
context-budget|The size at which a lead gets a fresh conversation|*|The lead gets a fresh conversation earlier or later.
task-context|A fresh conversation for each new task|*|Whether a worker starts each task in a fresh conversation changes.
memory-tidy|A daily clean-up of the memory of the CTO team|*|Whether the memory of the CTO team is tidied each day changes.
output-offload|Long command output goes to a log|*|How much of a long output agents see changes.
branch-template|Names of new branches|*|New branches get other names.
layout|How the panes of the team are arranged|*|The panes of the team are arranged in another way at once.
breaker-token-limit|New tokens per agent session|*|Sets the default session limit for this team. Zero turns it off.
breaker-agent-limits|New tokens for individual agents|*|Use comma-separated role=limit pairs. Zero turns the limit off for that role. Use off to clear all overrides.
breaker-check|Send runaway warnings to the team lead|on|Wolfmux reads agent transcripts in the background and warns the team lead when a threshold is reached.
human-pane-typing|Notices in a screen that you use|idle|Wolfmux can type a notice into a screen that you are using.
WOLFMUX_LEAD_MODEL|The model of new leads, for all teams|*|New leads start on this model. It can use more of your plan.
WOLFMUX_LEAD_PERMISSIONS|How leads ask, for all teams|skip|Leads run every command without asking you.
WOLFMUX_WORKER_PERMISSIONS|How workers ask, for all teams|skip lead|Workers run commands without asking you: all of them, or those their lead allows.
WOLFMUX_WORKER_ISOLATION|Workers stay in their own folder, for all teams|off|Workers can read and change files outside their own folder and branch.
WOLFMUX_WORKER_SPAWN|Workers may start helpers, for all teams|on|Workers can start more agents by themselves, which uses more of your plan.
WOLFMUX_LEAD_TEAMS|Leads may found more teams, for all teams|on|Leads can found teams and start agents in them.
WOLFMUX_BROWSER_WRITES|Agents may act in Chrome, for all teams|allow|Agents click, type and send in Chrome without asking you.
WOLFMUX_ORPHAN_STEWARD|A team that looks after teams without a running lead|*|The lead of that team can restart the leads and stop the agents of teams you founded, while their lead is not running.
WOLFMUX_DISK_GUARD|New agents and free disk space, for all teams|warn off|New agents can start when the disk is almost full.
WOLFMUX_DISK_MIN_GB|Free disk space that a new agent needs, for all teams|*|A lower number lets new agents start with less free space.
WOLFMUX_LINK_NODE_MODULES|New folders share node_modules, for all teams|on|An agent in its own folder can change packages that other folders use too.
WOLFMUX_AUTO_PRUNE|Delete build output of finished agents, for all teams|on|Wolfmux deletes build output of parked folders without asking.
WOLFMUX_AUTO_RECLAIM|Remove finished agents, for all teams|on|Wolfmux removes parked agents and their folders without asking.
WOLFMUX_RESTORE_ON_LIMIT|A lead at its usage limit after a restore, for all teams|*|Wolfmux can move such a lead to another model without asking.
WOLFMUX_WORKER_CONTEXT|How much of your Claude setup workers load, for all teams|*|Workers can start without some of your rules and tools.
WOLFMUX_LEAD_CONTEXT|How much of your Claude setup leads load, for all teams|*|Leads can start without some of your tools.
WOLFMUX_CONTEXT_EXCLUDE|Instruction files that agents skip, for all teams|*|Agents do not read the instruction files that match, your rules among them.
WOLFMUX_BRANCH_TEMPLATE|Names of new branches, for all teams|*|New branches get other names.
WOLFMUX_HUMAN_PANE_TYPING|Notices in a screen that you use, for all teams|idle|Wolfmux can type a notice into a screen that you are using.
WOLFMUX_LEAD_WAKE|An idle lead may wake itself, for all teams|on unwatched|An idle lead can start a turn by itself, which uses your plan.
WOLFMUX_MAP_GITHUB|The Map asks GitHub about pull requests|on|The Map asks GitHub about once a minute, with the accounts signed in to gh on this Mac.
WOLFMUX_MAP_GITHUB_LOGINS|The GitHub login for a repository|*|The Map reads the repositories in this list with the logins you name there.
WOLFMUX_OFFLOAD|Long command output goes to a log, for all teams|*|How much of a long output agents see changes.
WOLFMUX_METERED|Providers that bill for each use|on|Agents can use providers that cost money for each use.
WOLFMUX_LAYOUT|How the panes of a team are arranged, for all teams|*|The panes of a team are arranged in another way.
WOLFMUX_WAKE_FAIL_BACKOFF|Pause after a lead could not be woken|*|A lead that could not be woken is tried again sooner or later.
WOLFMUX_STALL_AFTER|When a quiet agent counts as stuck|*|You hear of a stuck agent sooner or later.
WOLFMUX_<P>_AUTH_MODE|How an agent gets the key of this provider|env|The key stands in the environment of the agent, where every program it starts can read it.
WOLFMUX_<P>_MODEL|The main model of this provider|*|Agents of this provider use this model. It can cost more.
WOLFMUX_<P>_FAST_MODEL|The fast model of this provider|*|Agents of this provider use this model for small steps. It can cost more.
WOLFMUX_<P>_CONTEXT|The context size of this provider|*|A larger context can cost more for each request.
WOLFMUX_MODEL_POLICY|Follow the newest models|*|The model names of all teams can stand for other models.
WOLFMUX_FABLE_MODEL|The exact model behind the name fable|*|Every agent on this name starts on this model. It can use more of your plan.
WOLFMUX_OPUS_MODEL|The exact model behind the name opus|*|Every agent on this name starts on this model. It can use more of your plan.
WOLFMUX_SONNET_MODEL|The exact model behind the name sonnet|*|Every agent on this name starts on this model. It can use more of your plan.
WOLFMUX_HAIKU_MODEL|The exact model behind the name haiku|*|Every agent on this name starts on this model. It can use more of your plan.
WOLFMUX_ASTRA_MODEL|The exact model behind the name astra|*|Every agent on this name starts on this model. It can use more of your plan.
WOLFMUX_APPROVAL_TIMEOUT|How long a worker waits for an answer of its lead|*|After this time the request of the worker ends without the answer of its lead.
WOLFMUX_CLOCK_<N>|A time after which Wolfmux reminds or asks further up|*|A longer time means that you and the leads hear later of waiting work.
WOLFMUX_CONTEXT_ROOM|Working room before an agent sums up|*|Agents sum up their conversation at another size. It can use more of your plan.
WOLFMUX_WORKER_COMPACT_WINDOW|The window size of a worker|*|Workers sum up their conversation at another size. It can use more of your plan.
WOLFMUX_NOTIFY|Which agents notify you|*|You can miss notifications of agents that are left out.
WOLFMUX_TERMINAL|The app that a notification opens|*|A click on a notification opens this app.
WOLFMUX_INBOX_STALL_NOTIFY|A notification when an agent is stuck|*|You can miss that an agent is stuck.
WOLFMUX_NUDGE_TYPE|Which screens Wolfmux may type into|*|Wolfmux can type notices into more screens.
WOLFMUX_NUDGE_COLLISION_CHECK|The check for a half-typed line|*|Without it a notice can be typed into a line that you have not finished.
WOLFMUX_INBOX_APPROVAL_TYPE|Notices of approvals in a screen|*|Wolfmux can type such a notice into a screen.
WOLFMUX_NUDGE_LEAD_IDLE|How long a lead must be quiet before a notice is typed|*|A shorter time means that a notice can come while you type.
WOLFMUX_INBOX_APPROVAL_GRACE|How long an approval waits before a notice|*|You hear of waiting approvals earlier or later.
WOLFMUX_WATCH_FOCUS_MAX|How long a screen in front counts as used|*|A shorter time means that a notice can come while you read.
WOLFMUX_WAKE_KEY_QUIET|How long after your last key a lead may wake|*|A shorter time means that a lead can wake while you type.
WOLFMUX_WATCH_QUIET|How long after your last key a screen counts as used|*|A shorter time means that a notice can come while you read.
WOLFMUX_HUMAN|Your name in the store|*|Mail to you goes to the new name. Mail to the old name is not shown to you.
WOLFMUX_SPLASH|The wolf when a team opens|*|Only what you see changes.
WOLFMUX_SPLASH_SECONDS|How long the wolf stays|*|Only what you see changes.
WOLFMUX_HISTORY_KEEP|How many old records stay|*|Older records are deleted.
WOLFMUX_HISTORY_DAYS|How long old records stay|*|Older records are deleted.
WOLFMUX_CONTEXT_WARN|When an agent is warned of a full conversation|*|Agents are warned earlier or later.
WOLFMUX_CONTEXT_ROTATE|When an agent gets a fresh conversation|*|Agents get a fresh conversation earlier or later.
WOLFMUX_OFFLOAD_MIN|The size from which an output goes to a log|*|How much of a long output agents see changes.
WOLFMUX_OFFLOAD_LOG_MAX|The largest log of an output|*|Longer output is cut off in the log.
WOLFMUX_RESTORE_MAX_LOAD|The load at which a restore waits|*|A higher number lets a restore start agents on a busy Mac.
WOLFMUX_RESTORE_MIN_FREE|The free memory that a restore needs|*|A lower number lets a restore start agents with little free memory.
WOLFMUX_INBOX_STALL_NOTIFY_DEBOUNCE|The time between two notifications of a stuck agent|*|You can hear of a stuck agent later.'

# settings_row <name> — sets SETTINGS_WHAT, SETTINGS_LOOSENING and SETTINGS_EFFECT; 1 when there is no line
settings_row() {
  local name="$1" row
  row="$(_settings_line "$name")"
  if [ -z "$row" ]; then
    case "$name" in
      WOLFMUX_CLOCK_*) row="$(_settings_line 'WOLFMUX_CLOCK_<N>')" ;;
      *) row="$(_settings_provider_line "$name")" ;;
    esac
  fi
  [ -n "$row" ] || return 1
  IFS='|' read -r _ SETTINGS_WHAT SETTINGS_LOOSENING SETTINGS_EFFECT <<EOF
$row
EOF
}

_settings_line() { printf '%s\n' "$SETTINGS_TABLE" | /usr/bin/awk -F'|' -v name="$1" '$1 == name'; }

_settings_provider_line() {
  local provider part
  for provider in ZAI GLM KIMI MOONSHOT DEEPSEEK BYTEPLUS MINIMAX QWEN OPENROUTER; do
    part="${1#WOLFMUX_"${provider}"_}"
    [ "$part" = "$1" ] || { _settings_line "WOLFMUX_<P>_$part"; return; }
  done
}

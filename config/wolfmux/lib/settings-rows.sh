#!/bin/bash
# Settings row catalog, in display order. Each row has one line.
# id | scope | reader | slice | flags | title | help | takes effect | reader argument
# Slice 2 rows require proof except the two Map appearance controls. "shown" marks a read-only row.
settings_catalog() {
  /bin/cat <<'ROWS'
1|claude|login|installed|1|shown|Claude Code|Shows whether Claude Code is installed. Sign in with Claude Code.|-|
1|codex|login|installed|1|shown|Codex|Shows whether Codex is installed. Sign in with Codex.|-|
1|glm-key|keychain|key|1|shown|GLM key|Shows whether a key is stored.|-|glm
1|glm-key-change|keychain|key|2||Change GLM key|Add, replace or remove the stored key.|Agent restart|glm
1|WOLFMUX_GLM_AUTH_MODE|owner|config|2||GLM key handling|Read the key at launch with a helper, or pass it in the environment.|Agent restart|
1|WOLFMUX_GLM_CONTEXT|owner|config|2|advanced|GLM context size|The provider's context window.|Agent restart|
1|kimi-key|keychain|key|1|shown|Kimi key|Shows whether a key is stored.|-|kimi
1|kimi-key-change|keychain|key|2||Change Kimi key|Add, replace or remove the stored key.|Agent restart|kimi
1|WOLFMUX_KIMI_AUTH_MODE|owner|config|2||Kimi key handling|Read the key at launch with a helper, or pass it in the environment.|Agent restart|
1|WOLFMUX_KIMI_MODEL|owner|config|2||Kimi main model|Fix the main model.|Agent restart|
1|WOLFMUX_KIMI_FAST_MODEL|owner|config|2||Kimi fast model|Fix the fast model.|Agent restart|
1|WOLFMUX_KIMI_CONTEXT|owner|config|2|advanced|Kimi context size|The provider's context window.|Agent restart|
1|moonshot-key|keychain|key|1|shown|Moonshot key|Shows whether a key is stored.|-|moonshot
1|moonshot-key-change|keychain|key|2||Change Moonshot key|Add, replace or remove the stored key.|Agent restart|moonshot
1|WOLFMUX_MOONSHOT_AUTH_MODE|owner|config|2||Moonshot key handling|Read the key at launch with a helper, or pass it in the environment.|Agent restart|
1|WOLFMUX_MOONSHOT_MODEL|owner|config|2||Moonshot main model|Fix the main model.|Agent restart|
1|WOLFMUX_MOONSHOT_FAST_MODEL|owner|config|2||Moonshot fast model|Fix the fast model.|Agent restart|
1|WOLFMUX_MOONSHOT_CONTEXT|owner|config|2|advanced|Moonshot context size|The provider's context window.|Agent restart|
1|deepseek-key|keychain|key|1|shown|DeepSeek key|Shows whether a key is stored.|-|deepseek
1|deepseek-key-change|keychain|key|2||Change DeepSeek key|Add, replace or remove the stored key.|Agent restart|deepseek
1|WOLFMUX_DEEPSEEK_AUTH_MODE|owner|config|2||DeepSeek key handling|Read the key at launch with a helper, or pass it in the environment.|Agent restart|
1|WOLFMUX_DEEPSEEK_MODEL|owner|config|2||DeepSeek main model|Fix the main model.|Agent restart|
1|WOLFMUX_DEEPSEEK_FAST_MODEL|owner|config|2||DeepSeek fast model|Fix the fast model.|Agent restart|
1|WOLFMUX_DEEPSEEK_CONTEXT|owner|config|2|advanced|DeepSeek context size|The provider's context window.|Agent restart|
1|byteplus-key|keychain|key|1|shown|BytePlus key|Shows whether a key is stored.|-|byteplus
1|byteplus-key-change|keychain|key|2||Change BytePlus key|Add, replace or remove the stored key.|Agent restart|byteplus
1|WOLFMUX_BYTEPLUS_AUTH_MODE|owner|config|2||BytePlus key handling|Read the key at launch with a helper, or pass it in the environment.|Agent restart|
1|WOLFMUX_BYTEPLUS_MODEL|owner|config|2||BytePlus main model|Fix the main model.|Agent restart|
1|WOLFMUX_BYTEPLUS_FAST_MODEL|owner|config|2||BytePlus fast model|Fix the fast model.|Agent restart|
1|WOLFMUX_BYTEPLUS_CONTEXT|owner|config|2|advanced|BytePlus context size|The provider's context window.|Agent restart|
1|minimax-key|keychain|key|1|shown|MiniMax key|Shows whether a key is stored.|-|minimax
1|minimax-key-change|keychain|key|2||Change MiniMax key|Add, replace or remove the stored key.|Agent restart|minimax
1|WOLFMUX_MINIMAX_AUTH_MODE|owner|config|2||MiniMax key handling|Read the key at launch with a helper, or pass it in the environment.|Agent restart|
1|WOLFMUX_MINIMAX_MODEL|owner|config|2||MiniMax main model|Fix the main model.|Agent restart|
1|WOLFMUX_MINIMAX_FAST_MODEL|owner|config|2||MiniMax fast model|Fix the fast model.|Agent restart|
1|WOLFMUX_MINIMAX_CONTEXT|owner|config|2|advanced|MiniMax context size|The provider's context window.|Agent restart|
1|qwen-key|keychain|key|1|shown|Qwen key|Shows whether a key is stored.|-|qwen
1|qwen-key-change|keychain|key|2||Change Qwen key|Add, replace or remove the stored key.|Agent restart|qwen
1|WOLFMUX_QWEN_AUTH_MODE|owner|config|2||Qwen key handling|Read the key at launch with a helper, or pass it in the environment.|Agent restart|
1|WOLFMUX_QWEN_MODEL|owner|config|2||Qwen main model|Fix the main model.|Agent restart|
1|WOLFMUX_QWEN_FAST_MODEL|owner|config|2||Qwen fast model|Fix the fast model.|Agent restart|
1|WOLFMUX_QWEN_CONTEXT|owner|config|2|advanced|Qwen context size|The provider's context window.|Agent restart|
1|openrouter-key|keychain|key|1|shown|OpenRouter key|Shows whether a key is stored.|-|openrouter
1|openrouter-key-change|keychain|key|2||Change OpenRouter key|Add, replace or remove the stored key.|Agent restart|openrouter
1|WOLFMUX_OPENROUTER_AUTH_MODE|owner|config|2||OpenRouter key handling|Read the key at launch with a helper, or pass it in the environment.|Agent restart|
1|WOLFMUX_OPENROUTER_MODEL|owner|config|2||OpenRouter main model|Fix the main model.|Agent restart|
1|WOLFMUX_OPENROUTER_FAST_MODEL|owner|config|2||OpenRouter fast model|Fix the fast model.|Agent restart|
1|WOLFMUX_OPENROUTER_CONTEXT|owner|config|2|advanced|OpenRouter context size|The provider's context window.|Agent restart|
1|WOLFMUX_METERED|owner|config|2||Paid providers|Allow providers that bill per token.|Next command; a running agent: agent restart|
2|lead-model|project|policy|2||Model for new leads|Choose the model new leads start on.|New agents|
2|WOLFMUX_LEAD_MODEL|owner|config|2||Default model for new leads|Choose the machine-wide model for new leads.|New agents|
2|model-routing|project|policy|2||Models by task class|Choose models for mechanical, code, review, writing, security and reading tasks.|New agents|
2|model-guard|team|policy|2||Model choice rule|Refuse, warn about or allow a different model than the task class specifies.|New agents|
2|reader-model|team|policy|2||Reading helper model|Choose the model used for reading helpers.|Agent restart|
2|restore-on-limit|team|policy|2||Restore at usage limit|Report the limit or use another model when restoring a lead.|Next command|
2|WOLFMUX_RESTORE_ON_LIMIT|owner|config|2||Default restore at usage limit|Choose what to do when restoring a lead at its usage limit.|Next command|
2|model|team|agent-model|2||Agent models|Choose the model an agent starts with.|Agent restart, or sooner if you choose to switch now|
2|WOLFMUX_MODEL_POLICY|owner|config|2||Model versions|Follow the newest models or use the built-in versions.|New agents|
2|WOLFMUX_FABLE_MODEL|owner|config|2|advanced|Fable model ID|Fix the alias to an exact model ID.|New agents|
2|WOLFMUX_OPUS_MODEL|owner|config|2|advanced|Opus model ID|Fix the alias to an exact model ID.|New agents|
2|WOLFMUX_SONNET_MODEL|owner|config|2|advanced|Sonnet model ID|Fix the alias to an exact model ID.|New agents|
2|WOLFMUX_HAIKU_MODEL|owner|config|2|advanced|Haiku model ID|Fix the alias to an exact model ID.|New agents|
2|WOLFMUX_ASTRA_MODEL|owner|config|2|advanced|Astra model ID|Fix the alias to an exact model ID.|New agents|
3|let-me-type|app|app-bool|2||Let me type into agents|Allow typing into an agent's screen.|At once|
3|lead-permissions|team|policy|2||Lead permissions|Allow leads to work without asking, or require them to ask.|Agent restart|
3|WOLFMUX_LEAD_PERMISSIONS|owner|config|2||Default lead permissions|Choose how leads ask for permission.|Agent restart|
3|worker-permissions|team|policy|2||Worker permissions|Choose whether workers ask and who decides.|Agent restart|
3|WOLFMUX_WORKER_PERMISSIONS|owner|config|2||Default worker permissions|Choose how workers ask for permission.|Agent restart|
3|worker-isolation|team|policy|2||Worker worktree isolation|Keep workers inside their own folder.|Agent restart|
3|WOLFMUX_WORKER_ISOLATION|owner|config|2||Default worker worktree isolation|Keep workers inside their own folder.|Agent restart|
3|worker-spawn|team|policy|2||Workers can start helpers|Allow workers to start helpers.|Next command; the agent's instructions: agent restart|
3|WOLFMUX_WORKER_SPAWN|owner|config|2||Default for worker helpers|Allow workers to start helpers.|Next command; the agent's instructions: agent restart|
3|lead-teams|team|policy|2||Leads can found teams|Allow leads to found teams.|Next command; the agent's instructions: agent restart|
3|WOLFMUX_LEAD_TEAMS|owner|config|2||Default for leads founding teams|Allow leads to found teams.|Next command; the agent's instructions: agent restart|
3|browser-writes|team|policy|2||Browser changes|Allow agents to act in Chrome without asking.|Agent restart|
3|autonomy|team|policy|2||Reversible choices|Allow agents to make reversible choices without asking.|Agent restart|
3|orphan-steward|project|policy|2||Team that can restore another team|Choose the team that may restart a team without a running lead.|Next command|
3|WOLFMUX_ORPHAN_STEWARD|owner|config|2||Default team that can restore another team|Choose the team that may restart a team without a running lead.|Next command|
3|mail-front|team|policy|2||Recipient for other teams' mail|Choose the teammate who receives mail from other teams.|Next command; the agent's own settings: agent restart|
3|check-path|project|policy|2||Extra folders for checks|Choose additional folders whose programs task checks may run.|Next command|
3|WOLFMUX_APPROVAL_TIMEOUT|owner|config|2|advanced|Approval timeout|How long a worker waits for the lead's answer.|Next command; a longer time for a running agent: agent restart|
4|preset|team|preset|2||Delivery preset|Set the delivery rules together or return to classic.|Next command; each rule it sets follows its own row|
4|task-contract|team|policy|2||Task contract|Require tasks to say when they are done.|Next command|
4|review-gate|team|policy|2||Review completed work|Finished work waits for review.|Next command|
4|stop-gate|team|policy|2||Block ending a turn with work open|Keep agents from ending a turn with a task left open.|Next command; the hook of a running agent: agent restart|
4|clocks|team|policy|2||Reminders|Send reminders for work that waits too long.|Next command|
4|branch-template|team|policy|1||Branch names|Choose the template used to name new worker branches.|New agents|
4|WOLFMUX_BRANCH_TEMPLATE|owner|config|2||Default branch names|Choose the template used to name new worker branches.|New agents|
4|WOLFMUX_CLOCK_REVIEW_REMIND|owner|config|2|advanced|Review reminder|Minutes before a review reminder.|Next command|
4|WOLFMUX_CLOCK_REVIEW_ESCALATE|owner|config|2|advanced|Review escalation|Minutes before a review escalation.|Next command|
4|WOLFMUX_CLOCK_BLOCKED_REMIND|owner|config|2|advanced|Blocked reminder|Minutes before a blocked reminder.|Next command|
4|WOLFMUX_CLOCK_BLOCKED_ESCALATE|owner|config|2|advanced|Blocked escalation|Minutes before a blocked escalation.|Next command|
4|WOLFMUX_CLOCK_QUIET_REMIND|owner|config|2|advanced|Quiet reminder|Minutes before a quiet reminder.|Next command|
4|WOLFMUX_CLOCK_QUIET_ESCALATE|owner|config|2|advanced|Quiet escalation|Minutes before a quiet escalation.|Next command|
4|WOLFMUX_CLOCK_HANDOFF_REMIND|owner|config|2|advanced|Handoff reminder|Minutes before a handoff reminder.|Next command|
4|WOLFMUX_CLOCK_HANDOFF_ESCALATE|owner|config|2|advanced|Handoff escalation|Minutes before a handoff escalation.|Next command|
4|WOLFMUX_CLOCK_HUMAN_REMIND|owner|config|2|advanced|Human reminder|Minutes before a human reminder.|Next command|
5|worker-context|team|policy|1||Worker context|Choose how much of the Claude setup workers load.|Agent restart|
5|WOLFMUX_WORKER_CONTEXT|owner|config|2||Default worker context|Choose how much of the Claude setup workers load.|Agent restart|
5|lead-context|team|policy|1||Lead context|Choose how much of the Claude setup leads load.|Agent restart|
5|WOLFMUX_LEAD_CONTEXT|owner|config|2||Default lead context|Choose how much of the Claude setup leads load.|Agent restart|
5|context-exclude|team|policy|2||Instruction files to skip|Choose the instruction files agents skip.|Agent restart|
5|WOLFMUX_CONTEXT_EXCLUDE|owner|config|2||Default instruction files to skip|Choose the instruction files agents skip.|Agent restart|
5|worker-rotation|team|policy|1||Worker conversation rotation|Start a fresh conversation when a worker's old one is full.|Next command|
5|lead-rotation|team|policy|1||Lead conversation rotation|Start a fresh conversation when a lead's old one is full.|Next command|
5|context-budget|team|policy|1||Lead context budget|Size at which a lead gets a fresh conversation.|Next command|
5|breaker-token-limit|team|policy|1||Runaway check token limit|Set the default new-token limit for each agent session. Set zero to turn the limit off.|Next reading|
5|breaker-agent-limits|team|policy|1||Runaway check limits by agent|Use role=limit pairs separated by commas. Use zero for a role with no limit or off to clear the overrides.|Next reading|
5|breaker-check|team|policy|1||Runaway warnings to the lead|Read agent transcripts in the background and warn the lead when a threshold is reached.|Next agent hook|
5|task-context|team|policy|1||Conversation per task|Start a fresh conversation for each task.|Next command|
5|output-offload|team|policy|1||Long command logs|Write long command output to a log.|Off: next command. On: agent restart|
5|WOLFMUX_OFFLOAD|owner|config|2||Default long command logs|Write long command output to a log.|Off: next command. On: agent restart|
5|memory-tidy|team|policy|1||Daily memory clean-up|Clean up the CTO team's memory daily.|Next command|
5|team-memory|project|policy|2||Private team memory|Choose which team's lead has a private memory.|Next command; the lead's memory folder: agent restart|
5|WOLFMUX_CONTEXT_ROOM|owner|config|2|advanced|Context room|Reserve room between two context compactions.|Agent restart|
5|WOLFMUX_WORKER_COMPACT_WINDOW|owner|config|2|advanced|Worker compact window|Choose the context window size for workers.|Agent restart|
6|WOLFMUX_NOTIFY|owner|config|2||Notifications|Notify for all agents, leads only, or none.|Off: next command. On: agent restart|
6|WOLFMUX_TERMINAL|owner|config|2||Notification terminal|Choose the app that opens when a notification is clicked.|Next command|
6|WOLFMUX_INBOX_STALL_NOTIFY|owner|config|2||Stall notifications|Send a notification when an agent is stuck.|Next command|
6|lead-wake|team|policy|2||Wake idle leads|Allow an idle lead to wake itself.|At once; the owner default: next command|
6|WOLFMUX_LEAD_WAKE|owner|config|2||Default for waking idle leads|Allow an idle lead to wake itself.|At once; the owner default: next command|
6|human-pane-typing|team|policy|2||Type notices into occupied panes|Allow notices to be typed into a pane the owner uses.|Next command|
6|WOLFMUX_HUMAN_PANE_TYPING|owner|config|2||Default for typing notices into occupied panes|Allow notices to be typed into a pane the owner uses.|Next command|
6|WOLFMUX_NUDGE_TYPE|owner|config|2|advanced|Panes that receive notices|Choose which panes Wolfmux may type notices into.|Next command|
6|WOLFMUX_NUDGE_COLLISION_CHECK|owner|config|2|advanced|Check for half-typed input|Check for a line already being typed before entering a notice.|Next command|
6|WOLFMUX_INBOX_APPROVAL_TYPE|owner|config|2|advanced|Type approval notices|Choose when Wolfmux types an approval notice into a pane.|Next command|
6|WOLFMUX_NUDGE_LEAD_IDLE|owner|config|2|advanced|Lead idle time|Set the wait in seconds.|Next command; for a lead that is idle now: after its next turn|
6|WOLFMUX_INBOX_APPROVAL_GRACE|owner|config|2|advanced|Approval notice grace period|Set the wait in seconds.|Next command; for a lead that is idle now: after its next turn|
6|WOLFMUX_WATCH_FOCUS_MAX|owner|config|2|advanced|Terminal focus limit|Set the wait in seconds.|Next command; for a lead that is idle now: after its next turn|
6|WOLFMUX_WAKE_KEY_QUIET|owner|config|2|advanced|Quiet time after a keypress|Set the wait in seconds.|Next command; for a lead that is idle now: after its next turn|
6|WOLFMUX_WAKE_FAIL_BACKOFF|owner|config|2|advanced|Wake retry delay|Set the wait in seconds.|Next command; for a lead that is idle now: after its next turn|
6|WOLFMUX_STALL_AFTER|owner|config|2|advanced|Time before reporting a stall|Set the wait in seconds.|Next command; for a lead that is idle now: after its next turn|
6|WOLFMUX_HUMAN|owner|config|2|advanced|Owner's name in the store|Changing the name can separate the owner from older mail.|Next command|
7|layout|team|layout|1||Pane layout|Arrange a team's terminal panes.|At once; the owner default: next command|
7|WOLFMUX_LAYOUT|owner|config|2||Default pane layout|Arrange a team's terminal panes.|At once; the owner default: next command|
7|WOLFMUX_SPLASH|owner|config|2||Wolf splash picture|Show the wolf when a team opens.|Next command|
7|map-scene|app|app-scene|2||Map scene|Choose the world the Map shows.|At once|
7|map-detail|app|app-detail|2||Map detail|Choose automatic, light or full detail for Archipelago.|At once|
7|WOLFMUX_MAP_GITHUB|owner|config|2||GitHub alerts on the Map|Checks pull requests using a GitHub account found on this Mac.|At once|
7|WOLFMUX_MAP_GITHUB_LOGINS|owner|config|2|advanced|GitHub accounts|The Map finds an account for each repository. An override is optional.|At once|
7|appearance|app|app-info|1|shown|Light or dark|Follows macOS appearance.|-|
8|disk-min-gb|team|policy|2||Minimum free disk space|Set the free space needed to start an agent.|New agents|
8|WOLFMUX_DISK_MIN_GB|owner|config|2||Default minimum free disk space|Set the free space needed to start an agent.|New agents|
8|disk-guard|team|policy|2||Low disk space rule|Refuse, warn or do nothing when disk space is low.|New agents|
8|WOLFMUX_DISK_GUARD|owner|config|2||Default low disk space rule|Refuse, warn or do nothing when disk space is low.|New agents|
8|auto-prune|team|policy|2||Prune build output|Delete the build output of parked agents.|Next command|
8|WOLFMUX_AUTO_PRUNE|owner|config|2||Default for pruning build output|Delete the build output of parked agents.|Next command|
8|auto-reclaim|team|policy|2||Reclaim merged worktrees|Remove a parked agent's folder once its work is merged.|Next command|
8|WOLFMUX_AUTO_RECLAIM|owner|config|2||Default for reclaiming merged worktrees|Remove a parked agent's folder once its work is merged.|Next command|
8|link-node-modules|team|policy|2||Share installed packages|Agents share installed Node packages with the project.|New agents|
8|WOLFMUX_LINK_NODE_MODULES|owner|config|2||Default for sharing installed packages|Agents share installed Node packages with the project.|New agents|
9|WOLFMUX_HISTORY_KEEP|owner|config|2|advanced|History count|How many conversations to retain.|Next command|
9|WOLFMUX_HISTORY_DAYS|owner|config|2|advanced|History age|How many days to retain a conversation.|Next command|
9|WOLFMUX_CONTEXT_WARN|owner|config|2|advanced|Context warning|When to warn about context use.|Next command|
9|WOLFMUX_CONTEXT_ROTATE|owner|config|2|advanced|Context rotation|When to rotate the conversation based on context use.|Next command|
9|WOLFMUX_OFFLOAD_MIN|owner|config|2|advanced|Log output threshold|Minimum output size to save to a log.|Next command|
9|WOLFMUX_OFFLOAD_LOG_MAX|owner|config|2|advanced|Log size limit|Maximum size of command output logs.|Next command|
9|WOLFMUX_RESTORE_MAX_LOAD|owner|config|2|advanced|Restore load limit|Maximum machine load for restore.|Next command|
9|WOLFMUX_RESTORE_MIN_FREE|owner|config|2|advanced|Restore memory reserve|Minimum free memory percentage for restore.|Next command|
9|WOLFMUX_SPLASH_SECONDS|owner|config|2|advanced|Splash duration|How long the wolf picture stays visible.|Next command|
9|WOLFMUX_WATCH_QUIET|owner|config|2|advanced|Notice quiet period|How long to wait before watching for notices.|Next command|
9|WOLFMUX_INBOX_STALL_NOTIFY_DEBOUNCE|owner|config|2|advanced|Stall notification interval|How soon a stall notification may repeat.|Next command|
10|WOLFMUX_STORE|project|store|1|shown|Task store|Switching stores moves tasks and mail.|-|
10|runtime-paths|none|note|1|shown|Folders, sockets and program paths|These are set in the shell.|-|
10|internal-tuning|none|note|1|shown|Internal timings and limits|These are used for rotation, restore, mail, nudging, probing and logs.|-|
10|built-in-values|none|note|1|shown|Built-in values|Built-in models, provider addresses, build folder names and fixed limits are set in code.|-|
10|terminal-shortcuts|none|note|1|shown|Terminal shortcuts and appearance|See the binding list in tmux or the user's tmux configuration.|-|
10|install-flags|none|note|1|shown|Install flags|These apply during installation.|-|
10|terminal-code|none|note|1|shown|One-time terminal code|This action lives in the Map server.|-|
10|WOLFMUX_SOL_MODEL|none|note|1|shown|Sol model pin|There is no setting for this alias.|-|
10|developer-settings|none|note|1|shown|Test and developer settings|These support tests and development.|-|
ROWS
}

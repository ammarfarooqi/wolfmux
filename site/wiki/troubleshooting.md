---
title: Troubleshooting Wolfmux
description: "Fix common Wolfmux problems: teamctl not found, 401 key errors, missing notifications, stuck workers, lost sessions after reboot, full disks and completion."
order: 120
---

This page lists symptoms of common Wolfmux problems with the cause and the fix for each. Start with `teamctl doctor`, then `teamctl status`, then `teamctl capture <role>`. They answer most questions before you read further.

## Install and setup

### macOS blocks Wolfmux Map

The app is not notarized by Apple. If macOS blocks it when you first open it or after an update, follow the [first-open steps](/wiki/installation/#first-open-on-macos).

### A click in the Map panel does nothing

In 1.30.1, a click on a button in the Map panel can be lost if the Map updates at that moment. Click again, or update to 1.31.0, which fixes this.

### Wolfmux Map asks for a compatible Wolfmux

Install or update Wolfmux, then reopen the app. If the app says Wolfmux is too new, update Wolfmux Map and reopen it. See [Mac app installation and updates](/wiki/installation/#wolfmux-map-for-mac).

### teamctl: command not found

**Cause:** the `~/bin` PATH block is not loaded in this terminal yet.

**Fix:** open a new terminal. Check that `~/.zshrc` contains the `>>> wolfmux >>>` block.

### No Keychain item for service zai-coding-plan (exited 78)

**Cause:** the Z.ai key was never stored. A provider worker shows the same message with a `wolfmux-…` service name.

**Fix:** run the `security add-generic-password …` command the pane shows, then `teamctl restart <role>`. `teamctl doctor` says which providers are set up. All seven commands are on the [installation page](/wiki/installation/).

### Codex asks for approval on every teamctl command

**Cause:** the Codex rule file is missing.

**Fix:** run `./install.sh`, then restart Codex.

### uninstall.sh refuses to run

**Cause:** a team is still up.

**Fix:** run `teamctl destroy` in that project first.

## Keys and authentication

### A GLM worker answers with 401 or authentication errors

**Cause:** the key is wrong or expired (the usual case), or the endpoint rejected helper-mode headers.

**Fix:** run `teamctl doctor --probe`. A FAIL line names the Keychain slot. Store the key again with the same command (`-U` overwrites), then `teamctl restart <role>`. Only if the probe accepts the key, set `WOLFMUX_GLM_AUTH_MODE=env` in `~/.config/wolfmux/config` as a last resort.

### A GLM worker reports 1113 Insufficient Balance

**Cause:** the call fell outside the Coding Plan, through a wrong endpoint or a non-plan model id.

**Fix:** `WOLFMUX_DRY_RUN=1 claude-glm` must show `https://api.z.ai/api/anthropic` and a `glm-5.3*` model. Check that the plan is active on the account that issued the key.

### A Kimi worker gets 401 although teamctl doctor said ok

**Cause:** the key in `wolfmux-kimi` is a Moonshot platform key. The `kimi` endpoint accepts only a Kimi Code membership key (starts `sk-kim`). Plain `doctor` only checks that the item exists.

**Fix:** `teamctl doctor --probe` shows the failure. Store a Kimi Code membership key in `wolfmux-kimi`, or keep the platform key and use the `moonshot` provider (metered). Then `teamctl restart <role>`.

### A Moonshot, DeepSeek, MiniMax or Qwen worker answers 401

**Cause:** the key is wrong, expired, or of the wrong kind for that endpoint. A Qwen key must be a Coding Plan key (`sk-sp-`).

**Fix:** run `teamctl doctor --probe`. It names the slot and the endpoint that rejected the key. Store the right key, then `teamctl restart <role>`. Changing the auth mode does not help against a rejected key.

### teamctl spawn refuses moonshot, deepseek, byteplus or openrouter, or the launcher exits 78 naming WOLFMUX_METERED

**Cause:** the metered gate. These providers bill per request, so they start only when the key is stored and `WOLFMUX_METERED=on` is in `~/.config/wolfmux/config`.

**Fix:** decide at your own terminal whether per-request billing is what you want, add the line yourself, then `teamctl restart <role>`. An agent that asks you to flip the switch should be refused.

### Both CLAUDE_CODE_OAUTH_TOKEN and apiKeyHelper set

**Cause:** that variable is an inert login guard. It keeps a provider worker from falling back to your claude.ai login.

**Fix:** none. It is expected and harmless, and the provider's key is what gets sent. It does not cause a 401. Do not unset either one.

### A worker's banner says API Usage Billing

**Cause:** that is Claude Code's label for any key-based login.

**Fix:** none for GLM workers. The key is the Z.ai Coding Plan key and the endpoint is Z.ai's. Check `/status` in the pane.

## Notifications

### No notification when an agent finishes

**Cause:** macOS has not been told to allow notifications from Wolfmux, `WOLFMUX_NOTIFY` is `off` or `lead`, or the tab is in front of you.

**Fix:** System Settings, Notifications, Wolfmux, allow. Check `~/.config/wolfmux/config`. To test: `cd <project> && echo '{}' | TEAM_ROLE=lead teamctl _notify`.

### Clicking a notification opens Script Editor or does nothing

**Cause:** the notification came from `osascript` (an agent started before 1.3, or `Wolfmux.app` was never built), or Wolfmux.app may not send Apple events to your terminal.

**Fix:** run `./install.sh` to build `~/.config/wolfmux/Wolfmux.app`, then `teamctl restart <role> --continue`. In System Settings, Privacy & Security, Automation, enable your terminal under Wolfmux.

### A message was marked read but the agent never acted on it

**Cause:** in v1.24.0, an in-process subagent made a tool call while the mail was queued, and the hook handed the mail to the subagent.

**Fix:** fixed in 1.24.1. On 1.24.0 the message is still in the store: `teamctl show <id>` prints it.

### A worker never reacts to a message

**Cause:** its CLI was showing a dialog, the mail hook never ran (an agent started before the hooks were installed), or it is a Codex agent that missed the typed notice.

**Fix:** `teamctl mail <role>` shows the mail anyway. `teamctl nudge <role>` re-sends the notice. `teamctl doctor` must say the pane-notification hooks are installed. `teamctl restart <role>` reinstalls them.

### teamctl nudge said deferred or filed

**Cause:** this is not a fault. `deferred` means the pane's input line is not empty, it is in copy mode, or you typed a moment ago. The notice arrives by itself. `filed` means you are watching the team, so the notice is filed instead of typed into your conversation.

**Fix:** clear the input line and the notice arrives within seconds. `teamctl inbox` shows filed notices, and `prefix N` opens them in a popup.

## Teams and sessions

### this project has several teams; say which one

**Cause:** a command typed at your terminal cannot guess which team you mean.

**Fix:** add `--team <name>`, before or after the command. `teamctl status` and `teamctl teams` show them all.

### After a reboot, restart says the team has no session

**Cause:** the tmux session is gone. The records, worktrees and conversations are not.

**Fix:** `teamctl restart lead --continue --team <name>` starts the team again in the lead's last conversation. Then run `teamctl restart <role> --continue` for each teammate. See [Restore after reboot](/wiki/restore-after-reboot/).

### Restart after a reboot stops with Beads (bd) is not installed

**Cause:** this project's store is Beads (`teamctl store`) and `bd` is not on that shell's PATH.

**Fix:** install or expose `bd`. A project on the native store never needs it. Switch one with `teamctl store native --migrate`.

### A worker stalls on a permission prompt

**Cause:** it runs in `ask` mode, or a lead-mode request timed out.

**Fix:** `teamctl status` shows the PERM column. Run `teamctl policy worker-permissions skip` (or `lead`), then `teamctl restart <role> --continue`.

### 'teamctl …' is reserved for the lead (exit 77)

**Cause:** a worker tried a manager command, or tried to spawn while `worker-spawn` is off.

**Fix:** this is intended. The worker should message the lead. You can allow spawning with `teamctl policy worker-spawn on`.

### A worker reports a path is outside your worktree

**Cause:** the worktree guard. Teammates may not change anything outside their own worktree and branch.

**Fix:** this is intended, and the worker should ask the lead. If a legitimate command keeps being refused, run `teamctl policy worker-isolation off` then `teamctl restart <role> --continue`. For work in another repository, use `teamctl spawn <role> <model> --repo ../other-repo` instead.

### A worker sits idle with its last line API Error 529 or Autocompact is thrashing

**Cause:** its turn ended on an error row, and no hook runs in an agent after that.

**Fix:** since v1.25.0 the lead gets a "stalled on an error" message after 300 seconds. Run `teamctl restart <role> --continue`, then `teamctl send <role> "go on with <task>"`. For the thrash stop, give it a larger window first with `WOLFMUX_WORKER_COMPACT_WINDOW=<tokens> teamctl restart <role>`.

### The team layout is wrong for my screen

**Cause:** the default is the lead on the left at 55 percent.

**Fix:** `teamctl layout lead-top` or `teamctl layout tiled`. `Ctrl-b Space` cycles layouts and `Ctrl-b z` zooms one pane.

### teamctl attach says you are already inside another session

**Cause:** nesting tmux servers is blocked on purpose.

**Fix:** open a new terminal tab and run `teamctl attach` there.

### another teamctl operation holds the project lock

**Cause:** a `teamctl` command was killed mid-operation.

**Fix:** wait 30 seconds. Dead holders are reclaimed automatically. Otherwise run `rmdir ~/.wolfmux/state/<project>/.lock`.

## Branches

### Every worker commit fails a branch-name rule

**Cause:** worker branches are `ai/<role>-<timestamp>`, which carries no ticket key.

**Fix:** `teamctl policy branch-template 'feature-{ticket}-{role}-{ts}'`, then `teamctl spawn <role> <model> --ticket <KEY>`. For one worker, use `--branch <name>`. Existing workers keep their branch.

### The branch template needs a ticket key (exit 64)

**Cause:** the template contains `{ticket}` and neither the spawn nor the team supplied one.

**Fix:** add `--ticket <KEY>` to the spawn, or run `teamctl start <model> --ticket <KEY>`. `{ts}` is required, and the known placeholders are `{team}`, `{role}`, `{ts}` and `{ticket}`.

## Disk

### teamctl spawn refuses because of free disk

**Cause:** the disk guard. Free space is under `disk-min-gb` (default 20 GB).

**Fix:** `teamctl prune --dry-run`, then `teamctl prune`. If that is not enough, use `teamctl remove <role>` for lanes you are done with, or `teamctl destroy --team <name>` and then the same with `--purge`. To spawn anyway: `teamctl policy disk-guard warn`.

### A package is missing right after prune or stop

**Cause:** `prune` takes `node_modules` and `stop` takes build caches.

**Fix:** run `npm install` (or the project's install command) in that worktree. Nothing else changed.

### The disk is full

```bash
df -h /                                  # how bad it is
du -sk ~/.wolfmux/worktrees/* | sort -n  # which project's lanes are the problem
teamctl prune --dry-run                  # in that project: what the parked lanes hold
teamctl prune                            # take build output
teamctl teams                            # what each team still takes
teamctl destroy --team <name>            # stop a team you are finished with, then
teamctl destroy --team <name> --purge    # a team you are finished with
```

Each lane carries its own `node_modules` and build output, so 2 to 3 GB is normal for a Next.js project. `teamctl policy link-node-modules on` makes new lanes share the project's copy. See [Disk cleanup](/wiki/disk-cleanup/).

## Tab completion

### teamctl Tab offers nothing

**Cause:** the terminal was opened before the `~/.zshrc` block existed, or zsh loads `compinit` late (oh-my-zsh does this).

**Fix:** open a new terminal. A shell that never runs compinit needs `autoload -Uz compinit && compinit` above the wolfmux block. In bash, add `eval "$(teamctl completion bash)"` to `~/.bashrc`. Tab offers commands but no roles? `cd` into the project first.

## Status line and dashboard

### The messages count or the overview segment is blank right after attaching

**Cause:** tmux draws the status line before the job behind it has produced output.

**Fix:** none needed. It appears within the `status-interval` of 5 seconds. For a team started before an upgrade, apply the new config without restarting the team: `tmux -L wolfmux source-file ~/.config/wolfmux/tmux.conf`.

## Useful one-liners

```bash
tmux -L wolfmux ls                                   # every team session on this machine
tmux -L wolfmux kill-server                          # stop all teams at once
tail -20 ~/.wolfmux/state/*/events.jsonl | jq -c .   # lifecycle log
jq . ~/.wolfmux/state/<project>/agents/<role>.json   # what teamctl knows about one agent
git worktree list && git branch --list 'ai/*'        # what git knows
```

## Related pages

- [Install Wolfmux on macOS](/wiki/installation/)
- [teamctl command reference](/wiki/commands/)
- [Restore after reboot](/wiki/restore-after-reboot/)
- [Disk cleanup](/wiki/disk-cleanup/)
- [Security and billing](/wiki/security-and-billing/)
- [FAQ](/wiki/faq/)
- [Full troubleshooting table](/docs/troubleshooting/)

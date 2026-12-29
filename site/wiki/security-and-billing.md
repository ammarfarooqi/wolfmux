---
title: Security and billing isolation
description: "How Wolfmux keeps each model call on the right bill: stripped API keys, Keychain storage, the metered gate, doctor checks, and what is not protected."
order: 80
---

Wolfmux has one billing rule: every model call is paid for deliberately. The three subscriptions pay by default, and a metered provider runs only after you, the owner, turn it on. This page says what enforces that, what the checks cover, and where the protection ends. Every agent runs as your macOS user, so most of the guards here stop mistakes, not a determined agent.

## The three rules

1. **Nothing global.** No provider variable in a shell profile and no provider entry in `~/.claude/settings.json`. `teamctl doctor` checks both. Plain `claude` and `codex` keep their login, endpoint and model, so they behave as they did before Wolfmux.
2. **Every launcher scrubs, then execs.** Whatever environment a launcher inherits (your shell, an agent's shell, a tmux server), it removes every variable that can redirect, re-authenticate or re-bill the CLI before it starts. The list is one file, `lib/provider-env.sh`: explicit names plus prefix sweeps (`ANTHROPIC_`, `CLAUDE_CODE_USE_`, `OPENAI_`), so a variable added by a future CLI release is still removed.
3. **Provider configuration lives only inside the process that needs it.** A provider's endpoint and model mapping are exported inside its launcher, for that process only.

## What each launcher keeps

| Launcher | Credential that remains | Enforcement |
|----------|-------------------------|-------------|
| `claude-fable` | the claude.ai `/login` | nothing else survives the scrub; `teamctl doctor` asks Claude Code itself and `claude-fable auth status --json` must report `authMethod: claude.ai` |
| `codex-astra` | the ChatGPT login | `-c forced_login_method="chatgpt"` makes Codex refuse API-key auth; `-c model_provider="openai"` neutralises a redirected provider in `config.toml` |
| `claude-glm` (any provider name) | that provider's key | the endpoint comes from one table and is pinned per provider; every alias Claude Code can resolve is mapped to that provider's own ids, so only ids the plan or account covers can be requested |

## Keys live in the Keychain

Every provider key is in the macOS Keychain, one service per provider (`zai-coding-plan`, `wolfmux-kimi`, `wolfmux-moonshot`, `wolfmux-deepseek`, `wolfmux-byteplus`, `wolfmux-minimax`, `wolfmux-qwen`, `wolfmux-openrouter`). Never in a file or a profile. See [models and providers](/wiki/models-and-providers/) for setup.

By default (`helper` mode), Claude Code is given a command that reads the Keychain when it needs the key. The key is never in the environment, so nothing the agent spawns can see it, and an `env` dump cannot put it in a transcript. Only the command line, which holds no secret, is visible in `ps`. The `env` mode exports the key as a variable and so exposes it to the worker's subprocesses. It is a last resort.

### The login guard

Claude Code falls through to your stored claude.ai login when it has an endpoint but no credential. A test against a local mock showed the hazard: a process that inherits only a provider's base URL would present your Claude subscription token to that third party. So every provider worker carries an inert placeholder `CLAUDE_CODE_OAUTH_TOKEN`. The worker itself still uses the provider key. Anything it spawns that lacks the key fails closed with a 401. `claude-fable` removes the placeholder again.

## The metered gate

Moonshot's platform, DeepSeek, BytePlus and OpenRouter bill per request. They run only when the key is in the Keychain and `WOLFMUX_METERED=on` is in `~/.config/wolfmux/config`. While either is missing, `teamctl spawn` and `teamctl start` refuse (exit 77) and the launcher refuses (exit 78).

The gate reads your real config file, found through the system's passwd database. Exporting `WOLFMUX_METERED` or redirecting `HOME` or `WOLFMUX_HOME` does not open it. It is still a guard against accident, not a sandbox: a process that edits the config file or a launcher can open it. The worktree guard refuses a worker's `Edit` and `Write` on that file, but not a shell command the worker runs, and a lead is not guarded at all. Wolfmux has no spending limit: a metered run costs what the vendor's prices make it cost, for as long as your balance lasts.

## What `teamctl doctor` checks

```bash
teamctl doctor
teamctl doctor --probe
```

`doctor` checks launchers, provider variables inherited by the current shell (names only), `env` overrides and `apiKeyHelper` in user and project Claude settings, provider exports in shell profiles, which credential `claude-fable` would really use, `codex login status`, the Keychain items (existence only), key delivery mode, the guard and overlay, `CLAUDE_CONFIG_DIR` and `CODEX_HOME` relocations, and the optional Beads backend. It prints names and paths, never values. Exit 0 is clean, 2 is billing or routing warnings, 1 is a missing requirement.

`--probe` is the one mode that reads a key value, and only for providers whose Keychain item exists. It sends one incomplete request per provider (`POST /v1/messages`, body `{}`), so nothing is generated or billed, to the endpoint in the provider table, over https only. It prints only the HTTP status. The key goes to curl on its stdin, never in an argument, environment variable, file or the screen. It follows no redirect.

Some things cannot be proven from the machine. `doctor` prints them as reminders:

- claude.ai, Usage, extra usage: if on, overage beyond the plan is metered.
- ChatGPT, Codex usage: purchased credits are consumed after plan limits.
- z.ai, Billing: keep the cash balance at zero, because calls outside the plan's two models or endpoint can draw on a balance.

## Permission modes are a policy, not a sandbox

The default policy runs the lead and the workers in their CLI's bypass mode, so no agent stalls on a prompt. In that mode an agent can run any command as your macOS user. Still in force: Claude Code `deny` rules in every mode, explicit `ask` rules (the installer adds one for `teamctl destroy`), `teamctl`'s own confirmation before `destroy`, and the protocol's conduct rules. In practice the blast radius is limited because each worker sits in its own worktree on its own branch, and only the lead integrates.

For a stricter team, `teamctl policy worker-permissions lead` routes every worker request to the lead, and `ask` hands them to a human. Both are per project and apply at the next start of an agent.

## The worktree guard

A `PreToolUse` hook (`teamctl _guard`) refuses a worker's tool calls that change files outside its worktree, read a teammate's worktree or teamctl's state, write into the lead's checkout, switch, move or delete branches, touch `git worktree`, push to main, or run `tmux`. File tools are checked exactly. Shell commands are checked as the shell reads the text, so a script or a path built at run time can get past it. It stops mistakes and drift, not an agent that sets out to break it. `teamctl policy worker-isolation off` removes it. Codex has no such hook.

## Trust model and stated limits

- Any agent can run `security find-generic-password -s <service> -w` for any provider's service. The Keychain protects keys from files, history and other users, not from processes you launch yourself. A plan key's blast radius is that plan's quota. A metered key's is the balance loaded on it.
- The manager check is cooperative. It reads the pane a command runs in, so a confused agent cannot stop, approve or spawn by accident. An agent that deliberately unset its environment or called `tmux` directly could get around it.
- The owner-only commands for team memory count a caller without a role as you only in a checked terminal: your own terminal window, outside tmux, with no agent among its parent processes. If that cannot be checked, the answer is no. It holds back an agent that follows its protocol and catches slips. It is not a sandbox.
- Team memory is private by file modes and by what the prompt carries, but every agent is your macOS user, so modes stop other accounts, not other agents.
- Teams of different projects share nothing but your user account: separate tmux sessions, state and worktree directories, and databases.
- An agent that sets out to tamper on purpose is not stopped. A real wall needs a separate macOS user for the agents. Wolfmux does not do that.

## Related pages

- [Models and providers](/wiki/models-and-providers/)
- [The CTO team](/wiki/cto-team/)
- [Teams and worktrees](/wiki/teams-and-worktrees/)
- [Troubleshooting](/wiki/troubleshooting/)
- [Security reference](/docs/security/)
- [ADR-0001: subscription-only launchers](/docs/adr/0001-subscription-only-launchers/)
- [ADR-0016: the worktree guard](/docs/adr/0016-worktree-guard/)
- [ADR-0024: doctor probe and key sources](/docs/adr/0024-doctor-probe-and-key-sources/)

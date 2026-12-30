---
title: Install Wolfmux on macOS
description: "Install Wolfmux on macOS: prerequisites, the install script, storing provider keys in the Keychain, checking with teamctl doctor, updating and uninstalling."
order: 10
---

Wolfmux runs on macOS only. This page covers what you need first, what `install.sh` changes on your machine, how to store your API keys in the login Keychain, how to check the result with `teamctl doctor`, and how to update or remove it. Plan on about 10 minutes if Claude Code and Codex are already signed in. No provider key is needed for a first run.

## Prerequisites

| Need | Check | Notes |
|------|-------|-------|
| macOS | `sw_vers` | Built and tested on macOS 26.6 (arm64). It uses the login Keychain and `/bin/bash` 3.2. |
| tmux, git, jq | `tmux -V; git --version; jq --version` | Tested with tmux 3.7c, git 2.50 and jq 1.7.1. |
| sqlite3 3.38 or newer | `sqlite3 -version` | Holds tasks, mail and memory in the default (native) store. It ships with macOS. `teamctl doctor` checks it. |
| Claude Code, signed in with a Claude subscription | `claude auth status` | Must show `"authMethod": "claude.ai"`. Tested with 2.1.278. |
| Codex CLI, signed in with ChatGPT | `codex login status` | Must show `Logged in using ChatGPT`. The copy inside ChatGPT.app is enough. |
| Z.ai GLM Coding Plan and an API key (optional; needed only when a lead or worker uses glm53 or flash) | [z.ai/manage-apikey](https://z.ai/manage-apikey/apikey-list) | The key goes into the Keychain in the keys step below. |
| Beads (optional) | `bd version` | Only for the [optional Beads backend](/docs/usage/#optional-beads-backend). Tested with 1.3.0. |
| Other providers (optional) | see the keys step | Kimi, Moonshot, DeepSeek, BytePlus, MiniMax, Qwen and OpenRouter: add a key only for the ones you want. |

No Node, Docker, database server or daemon is needed.

## Install

```bash
curl -fsSL https://raw.githubusercontent.com/ammarfarooqi/wolfmux/main/get.sh | bash
```

This one line checks for macOS, git, tmux and jq, puts the newest release in `~/.wolfmux/src` and runs `install.sh` from it. It never uses `sudo`.

Or install with Homebrew, then run the `install.sh` line that `brew` prints:

```bash
brew install ammarfarooqi/wolfmux/wolfmux
```

The installer is idempotent. Every file it edits gets a `<file>.backup-YYYYMMDD-HHMMSS` copy first, and running it again changes nothing. This is everything it does:

- Copies `bin/*` to `~/bin/` (`teamctl`, `claude-fable`, `codex-astra`, `claude-glm`) and `config/wolfmux/*` to `~/.config/wolfmux/`.
- Creates eleven symlinks in `~/bin`. The provider names (`claude-glm-flash`, `claude-kimi`, `claude-moonshot`, `claude-deepseek`, `claude-byteplus`, `claude-minimax`, `claude-qwen`, `claude-openrouter`) point at `claude-glm`. The names `claude-opus`, `claude-sonnet` and `claude-haiku` point at `claude-fable`.
- Adds a `~/bin/codex` wrapper, only when no `codex` is on your PATH.
- Builds `~/.config/wolfmux/Wolfmux.app`, which owns notifications for a team that is not open in front of you. It needs no network and no login item, and puts nothing in `/Applications`.
- Appends one marked block to `~/.zshrc`. It adds `~/bin` to the end of `PATH` and sources the tab-completion shim.
- Merges permission rules into `~/.claude/settings.json`: allow `teamctl`, `git status` and `git worktree list`, and ask before `teamctl destroy`.
- Writes `~/.codex/rules/wolfmux.rules`, a separate file, so `default.rules` is not touched.
- Installs the Claude Code slash commands into `~/.claude/commands/`.

It never creates `~/.tmux.conf`, never edits CLAUDE.md or AGENTS.md, and never reads, asks for or writes a credential. Skip parts with `--no-path`, `--no-completion`, `--no-claude-permissions`, `--no-codex-rules`, `--no-notifier-app` or `--no-claude-commands`.

### Installing Beads without Homebrew

Beads is optional. A verified release binary goes into a user-owned directory:

```bash
V=1.3.0; A="beads_${V}_darwin_arm64.tar.gz"
base="https://github.com/gastownhall/beads/releases/download/v${V}"
cd "$(mktemp -d)" && curl -fsSLO "$base/$A" && curl -fsSLO "$base/checksums.txt"
[ "$(grep " $A\$" checksums.txt | cut -d' ' -f1)" = "$(shasum -a 256 "$A" | cut -d' ' -f1)" ] && echo CHECKSUM OK
tar -xzf "$A" && install -m 0755 bd ~/.local/bin/bd
bd metrics off
```

`bd metrics off` turns off the anonymous command names Beads sends by default.

## Wolfmux Map for Mac

Wolfmux Map needs macOS Sonoma (14) or later. Install or update Wolfmux before the app. Use the same release for both when possible. If the app asks for a newer Wolfmux, update Wolfmux and reopen the app. If it says Wolfmux is too new, update the app and reopen it.

### Homebrew

For a fresh install, first run:

```bash
brew install ammarfarooqi/wolfmux/wolfmux
```

Run the `install.sh` command Homebrew prints, then install the app:

```bash
brew install --cask ammarfarooqi/wolfmux/wolfmux-map
```

To update, first upgrade Wolfmux:

```bash
brew upgrade ammarfarooqi/wolfmux/wolfmux
```

Run the `install.sh` command Homebrew prints, then update the app:

```bash
brew upgrade --cask ammarfarooqi/wolfmux/wolfmux-map
```

### Disk image

1. Install or update Wolfmux using the Homebrew steps above for Wolfmux itself.
2. Download the Wolfmux Map disk image (`.dmg`) from the [latest Wolfmux release on GitHub](https://github.com/ammarfarooqi/wolfmux/releases/latest).
3. Open the disk image and drag **Wolfmux Map** into **Applications**. For an update, quit the app first and choose **Replace** when prompted. Eject the disk image and open Wolfmux Map from Applications.

### First open on macOS

Wolfmux Map is signed ad hoc, without a paid Apple Developer ID certificate. On first open, macOS may warn that Apple cannot check the app and block it. If you trust the download, dismiss the alert, open **System Settings**, choose **Privacy & Security**, and click **Open Anyway** under **Security**. Confirm and authenticate if prompted. macOS may ask again after an update. [Apple’s instructions for opening an unnotarized app](https://support.apple.com/en-us/102445)

## Verify with teamctl doctor

Open a new terminal so the `PATH` change takes effect, then run:

```bash
teamctl doctor                  # expect no "!! WARNING !!" and no FAIL lines
teamctl doctor --probe          # optional: asks each endpoint whether it accepts its key (nothing is billed)
WOLFMUX_DRY_RUN=1 claude-glm    # shows endpoint, model and auth mode; starts nothing
WOLFMUX_DRY_RUN=1 claude-kimi   # any provider name works; also shows billing and the metered gate
~/.wolfmux/src/tests/smoke.sh   # the whole lifecycle with stub agents, no model calls, 2 to 4 minutes
```

`--probe` reads your keys and sends each provider one incomplete request. Only the HTTP status is shown.

macOS asks two things, once each. Allow notifications from **Wolfmux**, which appears the first time an agent finishes while its team is not in front of you. Then let Wolfmux control your terminal, which appears the first time you click a notification. Allow both.

A few account-side switches no local tool can see are worth checking once:

- claude.ai, Settings, Usage: keep **extra usage** off.
- ChatGPT, Settings, Codex usage: do not buy or auto-refill credits.
- z.ai, only if you added it: keep the cash balance at zero, so pay-as-you-go cannot run.
- Moonshot, DeepSeek, BytePlus or OpenRouter: metered billing is opt-in. Only if you turned `WOLFMUX_METERED` on, they bill per request until your balance runs out.

## Start a first team

```bash
cd ~/code/your-project        # any git repository with at least one commit
teamctl start                 # first use creates the store: native sqlite by default
teamctl spawn backend sonnet  # a worker on your Claude plan
```

If a worker on a provider key reports 401 or an authentication error, run `teamctl doctor --probe` first. A rejected key is the usual cause. The next page, [Quick start](/wiki/quick-start/), walks through a whole session.

## Optional: store provider keys in the Keychain

You can skip this for a first run. Your Claude and ChatGPT plans are enough. Come back here when you want models from another provider.

Run these commands yourself. Each one prompts for the value, echoes nothing and leaves nothing in shell history. There is one Keychain service per provider, so a key can never be sent to another provider's endpoint.

```bash
# Z.ai GLM Coding Plan: optional, only if you want GLM workers
security add-generic-password -U -s zai-coding-plan -a "$USER" -l "Z.ai Coding Plan API key" -w

# the other providers: one line each, only for the ones you want
security add-generic-password -U -s wolfmux-kimi       -a "$USER" -l "Kimi for Coding API key"      -w
security add-generic-password -U -s wolfmux-moonshot   -a "$USER" -l "Moonshot platform API key"    -w
security add-generic-password -U -s wolfmux-deepseek   -a "$USER" -l "DeepSeek API key"             -w
security add-generic-password -U -s wolfmux-byteplus   -a "$USER" -l "BytePlus ModelArk API key"     -w
security add-generic-password -U -s wolfmux-minimax    -a "$USER" -l "MiniMax Coding Plan API key"  -w
security add-generic-password -U -s wolfmux-qwen       -a "$USER" -l "Alibaba Model Studio API key" -w
security add-generic-password -U -s wolfmux-openrouter -a "$USER" -l "OpenRouter key"               -w
```

Some points about keys:

- Moonshot, DeepSeek, BytePlus and OpenRouter are metered (billed per request). Their workers refuse to start until you set `WOLFMUX_METERED=on` in `~/.config/wolfmux/config` yourself. An agent cannot do this for you.
- The two Kimi keys are not interchangeable. A Kimi Code console key (starts `sk-kim`) works only with the `kimi` provider. A key from platform.kimi.ai works only with `moonshot`. Store each in its own slot.
- A Qwen key must be a Coding Plan key, which starts `sk-sp-`.
- Never put a key in `~/.zshrc`, `~/.claude/settings.json`, a `.env` file or a chat.
- To replace a key, run the same command again (`-U` updates it). To remove one, run `security delete-generic-password -s <service>`.

For where each provider issues its key, see [Models and providers](/wiki/models-and-providers/) and [Security and billing](/wiki/security-and-billing/).

## Update

| What | How |
|------|-----|
| Wolfmux | Run the install line again: `curl -fsSL https://raw.githubusercontent.com/ammarfarooqi/wolfmux/main/get.sh \| bash` |
| Wolfmux from Homebrew | `brew upgrade ammarfarooqi/wolfmux/wolfmux`, then run the `install.sh` line that `brew` prints. |
| Wolfmux Map | Update Wolfmux first, then [update the app using Homebrew or a fresh disk image](#wolfmux-map-for-mac). |
| Claude Code | `claude update` |
| Codex | Update the ChatGPT desktop app. |
| Beads (optional backend only) | `bd export --all > backup.jsonl`, replace `~/.local/bin/bd` with a verified release, then follow the Beads upgrade guide. |
| After any update | `teamctl doctor` |

**Already have a clone from before 2026-12-08?** The repository history was rewritten on that day, so `git pull` reports divergent branches. Do not merge. Run `git fetch origin && git reset --hard origin/<your branch>` (this drops local commits and uncommitted changes, so keep a copy of any you want), or clone again. Then run `./install.sh`. `install.sh` refuses such a tree (an open merge, a conflict marker, or the old history) and prints these steps.

Do not run `codex login --with-api-key`. Do not export `ANTHROPIC_API_KEY` or `OPENAI_API_KEY` globally. Do not paste a Z.ai block into `~/.claude/settings.json`.

## Uninstall

```bash
teamctl destroy --worktrees     # in each project that has a team
bash ~/.wolfmux/src/uninstall.sh   # add --purge to also remove an empty ~/.wolfmux
security delete-generic-password -s zai-coding-plan     # optional, and the same for
security delete-generic-password -s wolfmux-kimi        # every provider key you added
```

If you installed from your own clone, run `uninstall.sh` in that folder instead. `uninstall.sh` refuses to run while a team is up. It removes only what `install.sh` created, restores `~/.zshrc` byte for byte, and removes exactly the permission rules it added. Claude Code, Codex, Beads, your Keychain and your repositories are left alone. With `--purge`, a lead's notes in `~/.wolfmux/memory` block the removal unless you also pass `--purge-memory`.

## Related pages

- [Quick start: your first AI team](/wiki/quick-start/)
- [teamctl command reference](/wiki/commands/)
- [Models and providers](/wiki/models-and-providers/)
- [Security and billing](/wiki/security-and-billing/)
- [Troubleshooting Wolfmux](/wiki/troubleshooting/)
- [Full setup guide](/docs/setup/)

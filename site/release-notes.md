---
draft: false
---
# Release notes

## v1.31.0 · December 30, 2026

### Settings

The Mac app has a Settings window for choosing a project and team, and changing policies, provider options, models and context size. Confirm a protected change with one Touch ID touch. On a Mac without a Touch ID sensor, a protected change needs a terminal. After a failed touch, the app offers the terminal as another way.

### Map

The Map toolbar, **Activity**, and **Approvals and alerts** buttons now stay in place while the Map updates, so a click is no longer lost.

### Known in this version

Some steps in the Mac app still take you to a terminal: setting up Touch ID, using the confirm word instead of touch, and changing locked settings when the app offers a command to copy. On a Mac without a Touch ID sensor, a protected change needs a terminal. After a failed touch, the app offers the terminal as another way. Work to bring these steps into the app is planned for a later version.

[Release v1.31.0 on GitHub](https://github.com/ammarfarooqi/wolfmux/releases/tag/v1.31.0)

## v1.30.1 · December 30, 2026

- **The Map.** See projects, teams and agents in a live 3D view on your Mac. Run `teamctl map` or open Wolfmux Map. **What needs me** shows the questions and alerts that wait for you. Draft answers to confirm in your terminal, chat with agents and open their terminals. The Map reports project folders it cannot read.
- **Wolfmux Map for Mac.** Install or update Wolfmux first, then install the app. The app tells you which component to update when the installed versions are incompatible. The typing switch controls typing into terminals in the Mac app. See [Mac app installation and updates](/wiki/installation/#wolfmux-map-for-mac). The app is not notarized by Apple; see [the first time you open it](/wiki/installation/#first-open-on-macos).
- **Task model routing.** Project owners can set the model order for each task class. Owners can opt in to Astra for design tasks when it is available locally.
- **Idle Claude leads.** An idle Claude lead can wake for new team notices when nobody is using its pane. The `lead-wake` policy controls this behavior.
- **Shared dependencies.** The worktree guard blocks dependency commands that would write to a linked `node_modules` outside the worktree.
- **Owner commands.** With a CTO team on this Mac, or a delivery policy, start and restore teams from Terminal, iTerm2, Ghostty or Alacritty, outside tmux. The owner-only team memory commands always need this. Anywhere else, they stop and tell you how to continue.

**Known issue.** A click on a button in the Map panel can be lost if the Map updates at that moment. Click again. Version 1.31.0 fixes this.

[Release v1.30.1 on GitHub](https://github.com/ammarfarooqi/wolfmux/releases/tag/v1.30.1)

## v1.29.7 · December 18, 2026

- **Homebrew installation.** On macOS Sonoma or later, run `brew install ammarfarooqi/wolfmux/wolfmux`, then run the `install.sh` command Homebrew prints. The installer uses the same config and state as a `get.sh` install.
- **SQLite 3.54 support.** The store preserves nested JSON fields when using Homebrew's SQLite 3.54. The default installation continues to use the system SQLite when available.
- **GPT-6.3 Astra.** The `astra` spawn key now starts GPT-6.3 Astra. The previous model is available as `codex:gpt-6.2-astra` on request.

[Release v1.29.7 on GitHub](https://github.com/ammarfarooqi/wolfmux/releases/tag/v1.29.7)

---
draft: false
---
# Release notes

## Unreleased

## v1.30.1 · December 30, 2026

### Map

The Map is a live 3D view of your projects, teams and agents on your own Mac. Open it with `teamctl map` or the Mac app. It runs locally, and **What needs me** shows the questions and alerts that wait for you. Draft answers in the Map, then confirm in your terminal to send them. Chat with agents and open terminals from the Map. The typing switch controls typing into terminals in the Mac app. The Map also reports project folders it cannot read.

### Mac app

Open the Map in the Wolfmux Mac app. It needs Wolfmux installed. If Wolfmux is too old, the app asks you to update it; if Wolfmux is too new, it asks you to update Wolfmux Map. Install Wolfmux first, then the app; see the installation steps.

### Teams and tasks

Task model routing adds policy controls for model choice. An idle lead can wake when team notices arrive, subject to the lead-wake policy. After the owner enables it, design work can be given to Astra when it is available locally. A guard protects linked `node_modules` directories from writes.

### Proof of the human

When a caller has no team role, starting a team asks for proof that the caller is a person. If proof is unavailable, the command explains how to continue from a terminal.

## v1.29.7 · December 18, 2026

- **Homebrew installation.** On macOS Sonoma or later, run `brew install ammarfarooqi/wolfmux/wolfmux`, then run the `install.sh` command Homebrew prints. The installer uses the same config and state as a `get.sh` install.
- **SQLite 3.54 support.** The store preserves nested JSON fields when using Homebrew's SQLite 3.54. The default installation continues to use the system SQLite when available.
- **GPT-6.3 Astra.** The `astra` spawn key now starts GPT-6.3 Astra. The previous model is available as `codex:gpt-6.2-astra` on request.

[Release v1.29.7 on GitHub](https://github.com/ammarfarooqi/wolfmux/releases/tag/v1.29.7)

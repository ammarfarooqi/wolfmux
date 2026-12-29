---
draft: false
---
# Release notes

## Unreleased

- **Astra design routing.** Owner-granted Astra design workers can start from multi-model ladders and take additional design assignments while the grant is active. Revocation applies across model changes, and staffing reports when local Codex sign-in needs attention.

## v1.29.7 · December 18, 2026

- **Homebrew installation.** On macOS Sonoma or later, run `brew install ammarfarooqi/wolfmux/wolfmux`, then run the `install.sh` command Homebrew prints. The installer uses the same config and state as a `get.sh` install.
- **SQLite 3.54 support.** The store preserves nested JSON fields when using Homebrew's SQLite 3.54. The default installation continues to use the system SQLite when available.
- **GPT-6.3 Astra.** The `astra` spawn key now starts GPT-6.3 Astra. The previous model is available as `codex:gpt-6.2-astra` on request.

[Release v1.29.7 on GitHub](https://github.com/ammarfarooqi/wolfmux/releases/tag/v1.29.7)
